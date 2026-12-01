#!/bin/bash
#
# Prepare a guest OS disk for the QEMU backend of the integration test suite from a distribution's arm64 cloud
# or amd64 image (any that runs cloud-init with the NoCloud datasource: Ubuntu, Rocky/Alma, Fedora, Debian), with
# Rescuezilla's TCP query server (port 9999) installed.
#
# Run inside the rz-qemu-it container (see README.md). Boots the cloud image once with a NoCloud seed that
# installs the query server, disables cloud-init (so the restored disk boots the same way without the seed), and
# powers off. The result is the pre-configured OS image that the 'deploy' command layers a drive over.
#
# Usage: [ARCH=arm64|amd64] [PACKAGES="nmap-ncat ..."] prepare-cloud-image-guest.sh <cloud-image> <output.qcow2> [size]
#   ARCH: the cloud image's architecture (default arm64)
#   PACKAGES: extra packages the query server needs (it uses bash, nc, systemd and lsb_release or /etc/os-release),
#             installed over the network on first boot, e.g. nmap-ncat for Rocky/Fedora cloud images.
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
instance-id: rescuezilla-it-$(basename "$OUT" .qcow2)
local-hostname: rescuezilla-it-guest
EOF
{
    cat <<'EOF'
#cloud-config
# No users, passwords or SSH keys: the integration test only needs the query server.
ssh_pwauth: false
package_update: false
package_upgrade: false
EOF
    if [ -n "${PACKAGES:-}" ]; then
        echo "packages:"
        for p in $PACKAGES; do echo "  - $p"; done
    fi
    cat <<'EOF'
write_files:
  - path: /root/install-linux-query-tcp-server.sh
    permissions: '0755'
    encoding: b64
EOF
    echo "    content: $(base64 -w0 "$HERE/../scripts/install-linux-query-tcp-server.sh")"
    cat <<'EOF'
runcmd:
  - [bash, /root/install-linux-query-tcp-server.sh]
  # SELinux (Rocky, Fedora): a file cloud-init creates in / is labelled root_t, which systemd may not execute
  - [sh, -c, 'if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -t bin_t /rescuezilla.integration.test.server.sh && systemctl restart rescuezilla.test.server.service; fi']
  # Confirm the query server answers before the image is used; if not, show why on the serial console
  # (to the serial port too: some images, eg openSUSE, put /dev/console on the display only)
  - [sh, -c, 'sleep 3; R=$(timeout 5 nc 127.0.0.1 9999 </dev/null); for T in /dev/console /dev/ttyAMA0 /dev/ttyS0; do [ -c $T ] || continue; { echo "QUERY-SERVER-CHECK: $R"; [ -n "$R" ] || { cat /rescuezilla.integration.test.server.sh; journalctl -u rescuezilla.test.server.service --no-pager | tail -20; }; } > $T 2>&1; done']
  - [touch, /etc/cloud/cloud-init.disabled]
  - [sync]
power_state:
  mode: poweroff
  delay: now
  timeout: 60
EOF
} > "$WORK/user-data"
cloud-localds "$WORK/seed.iso" "$WORK/user-data" "$WORK/meta-data"

case "${ARCH:-arm64}" in
    arm64)
        QEMU=(qemu-system-aarch64 -M virt -cpu max)
        FW_CODE=/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd
        FW_VARS=/usr/share/AAVMF/AAVMF_VARS.fd
        [ "$(uname -m)" = aarch64 ] && [ -e /dev/kvm ] && ACCEL=kvm
        ;;
    amd64)
        QEMU=(qemu-system-x86_64 -M q35 -cpu max)
        FW_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
        FW_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
        [ "$(uname -m)" = x86_64 ] && [ -e /dev/kvm ] && ACCEL=kvm
        ;;
    *) echo "Unknown ARCH: $ARCH" >&2; exit 1 ;;
esac
cp "$FW_VARS" "$WORK/vars.fd"
echo "Booting the cloud image once to install the query server (emulated: a few minutes)"
timeout 1800 "${QEMU[@]}" -smp 4 -m 2048 -accel "${ACCEL:-tcg,thread=multi}" \
    -drive if=pflash,format=raw,readonly=on,file="$FW_CODE" \
    -drive if=pflash,format=raw,file="$WORK/vars.fd" \
    -device virtio-scsi-pci,id=scsi0 \
    -drive file="$OUT.tmp",if=none,id=hd0,format=qcow2 -device scsi-hd,drive=hd0,bootindex=1 \
    -drive file="$WORK/seed.iso",if=none,id=seed,format=raw,media=cdrom,readonly=on -device scsi-cd,drive=seed \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
    -display none -serial file:"$OUT.prepare-serial.log" -no-reboot

if ! grep -a -q 'QUERY-SERVER-CHECK: [A-Za-z]' "$OUT.prepare-serial.log"; then
    echo "The query server did not answer in the prepared guest; see $OUT.prepare-serial.log" >&2
    rm -f "$OUT.tmp"
    exit 1
fi
grep -a 'QUERY-SERVER-CHECK:' "$OUT.prepare-serial.log" | tr -d '\r' | tail -1
mv "$OUT.tmp" "$OUT"
echo "Prepared: $OUT"
