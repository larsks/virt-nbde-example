text
reboot

lang en_US.UTF-8
keyboard us
timezone America/New_York --utc

# Pull the hostname out of the sys.hostname kernel parameter (set by
# install.sh) so it ends up on the network command below.
%pre
HOSTNAME=$(sed -n 's/.*\bsys\.hostname=\([^ ]*\).*/\1/p' /proc/cmdline)
cat > /tmp/network-include.cfg <<CFGEOF
network --bootproto=dhcp --activate --hostname=${HOSTNAME}
CFGEOF
%end

%include /tmp/network-include.cfg

# Trust the house CA so the installer can fetch the escrow cert over HTTPS
%certificate --filename=house-ca.crt --dir=/etc/pki/ca-trust/source/anchors
-----BEGIN CERTIFICATE-----
MIIBmzCCAUGgAwIBAgIQa/xQKh6jHElpZXY5o5xCgTAKBggqhkjOPQQDAjAsMRAw
DgYDVQQKEwdPZGQgQml0MRgwFgYDVQQDEw9PZGQgQml0IFJvb3QgQ0EwHhcNMjYx
MTA2MjA1MTEwWhcNMzYxMTAzMjA1MTEwWjAsMRAwDgYDVQQKEwdPZGQgQml0MRgw
FgYDVQQDEw9PZGQgQml0IFJvb3QgQ0EwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
AARJv+WDNUSv6maP95x5sPUHCnKiwM9TvYINhTeIBG5jwshNbENrG5gXoECpBMx6
D1P4nJnR9RZZ8Ej89VIqKlGco0UwQzAOBgNVHQ8BAf8EBAMCAQYwEgYDVR0TAQH/
BAgwBgEB/wIBATAdBgNVHQ4EFgQU7jZpVQirElI7382g4ec/hLgkVjswCgYIKoZI
zj0EAwIDSAAwRQIgZgvb2nuEZAKbw96+TmnT9gaqY3Zk5usCxvApmp8GsRECIQCQ
6oAIW+oK8bUOTxbh1EgzwfKJoWVpEJgp1V0MqF68Qw==
-----END CERTIFICATE-----
%end

# Belt-and-suspenders: %certificate installs the CA for the installed system,
# but the escrowcert fetch happens in the installer environment itself, so
# make sure the live runtime trusts it too, before storage setup runs.
%pre
cat > /etc/pki/ca-trust/source/anchors/house-ca.crt <<'EOF'
-----BEGIN CERTIFICATE-----
MIIBmzCCAUGgAwIBAgIQa/xQKh6jHElpZXY5o5xCgTAKBggqhkjOPQQDAjAsMRAw
DgYDVQQKEwdPZGQgQml0MRgwFgYDVQQDEw9PZGQgQml0IFJvb3QgQ0EwHhcNMjYx
MTA2MjA1MTEwWhcNMzYxMTAzMjA1MTEwWjAsMRAwDgYDVQQKEwdPZGQgQml0MRgw
FgYDVQQDEw9PZGQgQml0IFJvb3QgQ0EwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
AARJv+WDNUSv6maP95x5sPUHCnKiwM9TvYINhTeIBG5jwshNbENrG5gXoECpBMx6
D1P4nJnR9RZZ8Ej89VIqKlGco0UwQzAOBgNVHQ8BAf8EBAMCAQYwEgYDVR0TAQH/
BAgwBgEB/wIBATAdBgNVHQ4EFgQU7jZpVQirElI7382g4ec/hLgkVjswCgYIKoZI
zj0EAwIDSAAwRQIgZgvb2nuEZAKbw96+TmnT9gaqY3Zk5usCxvApmp8GsRECIQCQ
6oAIW+oK8bUOTxbh1EgzwfKJoWVpEJgp1V0MqF68Qw==
-----END CERTIFICATE-----
EOF
update-ca-trust extract

# Generate a random LUKS passphrase -- autopart has no "generate this for
# me" mode, so %pre builds the actual autopart line and the main kickstart
# pulls it in via %include. --escrowcert handles asymmetrically encrypting
# the real LUKS volume key with lars.crt and stashing it in /root on its
# own; we don't need to touch that ourselves.
openssl rand -base64 32 > /tmp/luks-passphrase.txt
chmod 600 /tmp/luks-passphrase.txt

cat > /tmp/part-include.cfg <<CFGEOF
autopart --encrypted --passphrase="$(cat /tmp/luks-passphrase.txt)" --escrowcert=https://files.keg.house/lars.crt --backuppassphrase
CFGEOF
%end

# Disk configuration: wipe the disk and let anaconda autopartition it
zerombr
clearpart --all --initlabel
%include /tmp/part-include.cfg

# Allow root login with SSH keys
sshkey --username=root "sk-ecdsa-sha2-nistp256@openssh.com AAAAInNrLWVjZHNhLXNoYTItbmlzdHAyNTZAb3BlbnNzaC5jb20AAAAIbmlzdHAyNTYAAABBBBiQ/+LjjUvVFUhRqqF9WcplvSyCIkMSerf1E/At1XQFEr2yRMbYP8yuwKIwj/h3E3TeQTbIKGwUnK0AsOkznBQAAAAEc3NoOg== ssh:"
rootpw --lock

%packages
@^custom-environment
%end

%post
cat > /etc/ssh/sshd_config.d/00-local-policy.conf <<EOF
PermitRootLogin prohibit-password
EOF
systemctl enable sshd
%end

# agetty expands \4 to the host's IPv4 address at login-prompt time, so this
# stays current across DHCP lease changes without needing a boot-time script.
%post
cat >> /etc/issue <<END_BANNER
IP address: \4

END_BANNER
%end

# --escrowcert already wrote the asymmetrically-encrypted LUKS volume key to
# /root/<uuid>-escrow on the target during storage setup, and --backuppassphrase
# made it also write the random backup passphrase, encrypted the same way, to
# /root/<uuid>-escrow-backup-passphrase. Push copies of both off-box to an s3
# bucket via presigned PUT URLs passed in on the kernel cmdline (escrow.url=...
# and escrow.backup.url=...) by install.sh -- each scoped to a single
# write-only object, generated fresh per install, so nothing long-lived ends
# up in this file.
# --nochroot: runs in the installer environment, with /mnt/sysimage as the
# installed system's root, so we can see both /tmp (from %pre) and the
# target filesystem at once.
%post --nochroot
ESCROW_URL=$(sed -n 's/.*\bescrow\.url=\([^ ]*\).*/\1/p' /proc/cmdline)
ESCROW_BACKUP_URL=$(sed -n 's/.*\bescrow\.backup\.url=\([^ ]*\).*/\1/p' /proc/cmdline)
ESCROW_FILE=$(ls /mnt/sysimage/root/*-escrow 2>/dev/null | head -n1)
ESCROW_BACKUP_FILE=$(ls /mnt/sysimage/root/*-escrow-backup-passphrase 2>/dev/null | head -n1)

if [ -z "$ESCROW_FILE" ]; then
  echo "warning: no escrow file found under /root, skipping off-box upload" >&2
elif [ -z "$ESCROW_URL" ]; then
  echo "warning: no escrow.url on kernel cmdline, skipping off-box upload" >&2
else
  curl -sSL --fail -X PUT -T "$ESCROW_FILE" "$ESCROW_URL" \
    || echo "warning: failed to upload escrow blob to $ESCROW_URL" >&2
fi

if [ -z "$ESCROW_BACKUP_FILE" ]; then
  echo "warning: no escrow backup-passphrase file found under /root, skipping off-box upload" >&2
elif [ -z "$ESCROW_BACKUP_URL" ]; then
  echo "warning: no escrow.backup.url on kernel cmdline, skipping off-box upload" >&2
else
  curl -sSL --fail -X PUT -T "$ESCROW_BACKUP_FILE" "$ESCROW_BACKUP_URL" \
    || echo "warning: failed to upload escrow backup-passphrase blob to $ESCROW_BACKUP_URL" >&2
fi

shred -u /tmp/luks-passphrase.txt /tmp/part-include.cfg
%end
