#!/bin/bash
#
# Authorize an extra SSH public key in an IS_INTEGRATION_TEST=true Rescuezilla ISO, without rebuilding it: repack
# /casper/filesystem.squashfs with the key appended to /home/ubuntu/.ssh/authorized_keys, and write a new ISO that
# keeps the original's boot setup (xorriso -boot_image any replay).
#
# Used by CI so a throwaway key generated for the run can control the VMs, so no private key has to be stored as a
# secret. Needs root (unsquashfs must preserve ownership), squashfs-tools and xorriso.
#
# Usage: sudo inject-ssh-key.sh <in.iso> <key.pub> <out.iso>
set -euo pipefail

IN_ISO="${1:?input ISO}"
PUBKEY="${2:?public key file}"
OUT_ISO="${3:?output ISO}"
[ "$(id -u)" -eq 0 ] || { echo "Run as root"; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rz-inject.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

xorriso -osirrox on -indev "$IN_ISO" -extract /casper/filesystem.squashfs "$WORK/in.squashfs" >/dev/null 2>&1
unsquashfs -no-progress -d "$WORK/root" "$WORK/in.squashfs" >/dev/null
rm "$WORK/in.squashfs"

SSH_DIR="$WORK/root/home/ubuntu/.ssh"
[ -d "$SSH_DIR" ] || { echo "No /home/ubuntu/.ssh in the squashfs: not an IS_INTEGRATION_TEST=true ISO?"; exit 1; }
OWNER="$(stat -c %u:%g "$SSH_DIR")"
cat "$PUBKEY" >> "$SSH_DIR/authorized_keys"
chown "$OWNER" "$SSH_DIR/authorized_keys"
chmod 600 "$SSH_DIR/authorized_keys"

# Same settings as build.sh's IS_INTEGRATION_TEST=true squashfs (fastest zstd level)
mksquashfs "$WORK/root" "$WORK/filesystem.squashfs" -noappend -no-progress -comp zstd -b 1M -Xcompression-level 1 >/dev/null
rm -rf "$WORK/root"

xorriso -indev "$IN_ISO" -outdev "$OUT_ISO" -map "$WORK/filesystem.squashfs" /casper/filesystem.squashfs \
    -boot_image any replay >/dev/null 2>&1
echo "Wrote $OUT_ISO (authorized: $(cut -d' ' -f1,3 "$PUBKEY"))"
