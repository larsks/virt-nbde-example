#!/bin/bash
set -eu

VM_NAME=$1
if [[ -z "$VM_NAME" ]]; then
  echo "ERROR: vm name is required" >&2
  exit 1
fi

# S3 endpoint/bucket for the off-box LUKS passphrase escrow blob.
# AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (or an AWS_PROFILE) must be set
# in the environment to a write-only key scoped to this bucket.
# Nothing here, or in fedora45.ks, holds a long-lived credential: only a
# single-object, time-limited presigned URL is generated per run and handed to
# the VM on the kernel cmdline.
S3_ENDPOINT=https://s3.garage.keg.house
S3_BUCKET=escrow
OBJECT_KEY="${VM_NAME}-$(date +%Y%m%dT%H%M%S)-$(openssl rand -hex 4).enc"
BACKUP_OBJECT_KEY="${VM_NAME}-$(date +%Y%m%dT%H%M%S)-$(openssl rand -hex 4)-backup.enc"

# `aws s3 presign` only ever signs a GET request -- there's no way to make
# it sign a PUT, so a client doing `curl -X PUT` against that URL gets an
# "Invalid signature" error (the HTTP method is part of what's signed).
# boto3's generate_presigned_url supports put_object directly instead.
ESCROW_URL=$(python3 -c "
import boto3
s3 = boto3.client('s3', endpoint_url='${S3_ENDPOINT}', region_name='garage')
print(s3.generate_presigned_url('put_object', Params={'Bucket': '${S3_BUCKET}', 'Key': '${OBJECT_KEY}'}, ExpiresIn=3600))
")
ESCROW_BACKUP_URL=$(python3 -c "
import boto3
s3 = boto3.client('s3', endpoint_url='${S3_ENDPOINT}', region_name='garage')
print(s3.generate_presigned_url('put_object', Params={'Bucket': '${S3_BUCKET}', 'Key': '${BACKUP_OBJECT_KEY}'}, ExpiresIn=3600))
")

virt-install \
  --name "$VM_NAME" \
  --memory 4096 \
  --vcpus 2 \
  --disk size=10 \
  --location https://download.fedoraproject.org/pub/fedora/linux/releases/45/Server/x86_64/os/ \
  --os-variant fedora43 \
  --initrd-inject fedora45.ks \
  --extra-args "inst.ks=file:/fedora45.ks console=ttyS0,115200 escrow.url=${ESCROW_URL} escrow.backup.url=${ESCROW_BACKUP_URL} sys.hostname=$VM_NAME" \
  --graphics none \
  --network network=default
