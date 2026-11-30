#!/bin/bash
#
# Prepare the arm64 guest OS disk for the QEMU backend of the integration test suite: an Ubuntu 24.04 arm64 cloud
# image (GPT: EFI System Partition + ext4 root) with Rescuezilla's TCP query server (port 9999) installed.
#
# Run inside the rz-qemu-it container (see README.md). Boots the cloud image once with a NoCloud seed that
# installs the query server, disables cloud-init (so the restored disk boots the same way without the seed), and
# powers off. The result is the pre-configured OS image that the 'deploy' command layers a drive over.
#
# Usage: prepare-ubuntu-arm64-guest.sh <ubuntu-24.04-server-cloudimg-arm64.img> <output.qcow2> [size]
set -euo pipefail

CLOUD_IMG="${1:?cloud image}"
OUT="${2:?output qcow2}"
SIZE="${3:-8G}"
HERE="$(dirname "$(readlink -f "$0")")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

qemu-img convert -O qcow2 "$CLOUD_IMG" "$OUT.tmp"
qemu-img resize "$OUT.tmp" "$SIZE"

cat > "$WORK/meta-data" <<EOF
instance-id: rescuezilla-it-ubuntu-2404-arm64
local-hostname: ubuntu-2404-arm64
EOF
{
    cat <<'EOF'
#cloud-config
# No users, passwords or SSH keys: the integration test only needs the query server.
ssh_pwauth: false
package_update: false
package_upgrade: false
write_files:
  - path: /root/install-linux-query-tcp-server.sh
    permissions: '0755'
    encoding: b64
EOF
    echo "    content: $(base64 -w0 "$HERE/../scripts/install-linux-query-tcp-server.sh")"
    cat <<'EOF'
runcmd:
  - [bash, /root/install-linux-query-tcp-server.sh]
  - [touch, /etc/cloud/cloud-init.disabled]
  - [sync]
power_state:
  mode: poweroff
  delay: now
  timeout: 60
EOF
} > "$WORK/user-data"
cloud-localds "$WORK/seed.iso" "$WORK/user-data" "$WORK/meta-data"

cp /usr/share/AAVMF/AAVMF_VARS.fd "$WORK/vars.fd"
echo "Booting the cloud image once to install the query server (emulated: about 5-10 minutes)"
timeout 1800 qemu-system-aarch64 -M virt -cpu max -smp 4 -m 2048 -accel tcg,thread=multi \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd \
    -drive if=pflash,format=raw,file="$WORK/vars.fd" \
    -device virtio-scsi-pci,id=scsi0 \
    -drive file="$OUT.tmp",if=none,id=hd0,format=qcow2 -device scsi-hd,drive=hd0,bootindex=1 \
    -drive file="$WORK/seed.iso",if=none,id=seed,format=raw,media=cdrom,readonly=on -device scsi-cd,drive=seed \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
    -display none -serial file:"$OUT.prepare-serial.log" -no-reboot

grep -q 'rescuezilla.test.server.service' "$OUT.prepare-serial.log" 2>/dev/null \
    || echo "Warning: query server install not seen in $OUT.prepare-serial.log; check it"
mv "$OUT.tmp" "$OUT"
echo "Prepared: $OUT"
