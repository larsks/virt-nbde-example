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
# No trailing newline on the file: autopart gets the passphrase via
# $(cat ...), which would strip one anyway, but clevis later reads this
# same file as a raw keyfile (no stripping), so without -n here the two
# consumers would see different bytes and clevis's bind would never match
# the passphrase actually set on the LUKS header.
openssl rand -base64 32 | tr -d '\n' > /tmp/luks-passphrase.txt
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

# clevis-luks and clevis-dracut aren't in the install source Anaconda uses
# for %packages (its internal payload resolver can't find them there even
# with an updates repo added -- likely mirror metadata lag right after a
# release, not anything wrong with our kickstart), so install them here
# instead with a plain dnf run against the target's own repo config, which
# works fine. This has to run before the Tang-binding section below, which
# needs the clevis binary to already be in place.
%post
dnf install -y clevis-luks clevis-dracut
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

shred -u /tmp/part-include.cfg
%end

# Bind every LUKS volume to the Tang server so the root filesystem unlocks
# automatically on boot whenever the Tang server is reachable, without dropping
# the asymmetric escrow above -- that stays as the recovery path if Tang is
# ever unavailable. This has to run before /tmp/luks-passphrase.txt gets
# shredded below, and clevis needs to run against the target's own clevis
# binary but operate on the raw LUKS device, which is only possible by
# chrooting into /mnt/sysimage from the installer environment.
%post --nochroot
cp /tmp/luks-passphrase.txt /mnt/sysimage/tmp/luks-passphrase.txt

for LUKS_DEV in $(blkid -t TYPE=crypto_LUKS -o device); do
  chroot /mnt/sysimage clevis luks bind -f -y \
    -k /tmp/luks-passphrase.txt -d "$LUKS_DEV" \
    tang '{"url":"http://192.168.124.152"}' \
    || echo "warning: clevis tang binding failed for $LUKS_DEV" >&2
done

# clevis's dracut module (50clevis/module-setup.sh) never requests network
# itself for any pin type -- it has no way to know in advance whether a
# given LUKS token needs it (tang does, tpm2/sss don't), so admins have to
# ask for it explicitly. Bake rd.neednet=1/ip=dhcp into the initramfs via
# the standard dracut.conf.d mechanism, then rebuild so it takes effect;
# without this the initrd never brings up networking, so
# clevis-luks-askpass just retries against Tang forever with nothing to
# retry over.
cat > /mnt/sysimage/etc/dracut.conf.d/clevis-net.conf <<'EOF'
kernel_cmdline="rd.neednet=1 ip=dhcp"
EOF
chroot /mnt/sysimage dracut -f --regenerate-all

shred -u /tmp/luks-passphrase.txt /mnt/sysimage/tmp/luks-passphrase.txt
%end
