#!/bin/bash
# Checks that a backup goes on when the hardware-info commands fail.
#
# lshw, dmidecode, lspci and efibootmgr only save reference info (Info-*.txt, efi-nvram.dat), so their failure
# must not abort a backup. Two real cases: lspci exits 1 on a board with no PCI bus ("Cannot open
# /sys/bus/pci/devices", eg a Raspberry Pi 3), and efibootmgr exits 2 when the EFI variables can't be read.
#
# Run it in any booted Rescuezilla live ISO (VM or USB stick), as the live user:
#   ./hardware-info-failure-backup.sh
# It touches no disk: it backs up a 64 MiB disk image on a loop device to /tmp. The backup runs in a private
# mount namespace with empty tmpfs mounts over /sys/bus/pci and /sys/firmware/efi/efivars, so those failures
# happen there only, and end with it. Prints PASS (exit 0) or FAIL (exit 1). Stock 2.6.2-era code FAILs: the
# backup stops at "Saving Info-lspci.txt" before any partition is saved.
set -u
export PATH="$PATH:/usr/sbin:/sbin"
if ! grep -q "boot=casper" /proc/cmdline; then
    echo "Refusing: run inside a Rescuezilla live ISO" >&2
    exit 1
fi

WORK="$(mktemp -d /tmp/hardware-info-failure.XXXXXX)"
LOG=/tmp/hardware-info-failure-backup.log
LOOP=""
cleanup() {
    [ -n "$LOOP" ] && sudo losetup -d "$LOOP"
    sudo rm -rf "$WORK"
}
trap cleanup EXIT

truncate -s 64M "$WORK/disk.img"
sfdisk -q "$WORK/disk.img" <<'EOF'
label: gpt
size=24MiB, name=one
name=two
EOF
LOOP="$(sudo losetup -P --show -f "$WORK/disk.img")"
sudo mkfs.ext4 -q "${LOOP}p1"
sudo mkfs.vfat "${LOOP}p2" >/dev/null

DEST="$WORK/image"
echo "* Backing up $LOOP to $DEST with lspci and efibootmgr failing (log: $LOG)"
sudo unshare -m --propagation private sh -c '
    mount -t tmpfs none /sys/bus/pci
    if [ -d /sys/firmware/efi/efivars ]; then mount -t tmpfs none /sys/firmware/efi/efivars; fi
    lspci >/dev/null 2>&1; echo "lspci exit code $?"
    efibootmgr >/dev/null 2>&1; echo "efibootmgr exit code $?"
    exec rescuezillapy backup --source "$1" --destination "$2" --compression-format zstd
' sh "$LOOP" "$DEST" >"$LOG" 2>&1
grep "exit code" "$LOG" | head -2

ok=1
short="$(basename "$LOOP")"
for p in 1 2; do
    if ls "$DEST" 2>/dev/null | grep -qE "^${short}p${p}\..*(-ptcl-img|dd-img)"; then
        echo "  partition ${p} saved"
    else
        echo "  partition ${p} NOT saved"
        ok=0
    fi
done
if grep -q "Could not save some hardware information" "$LOG"; then
    echo "  summary notes the hardware-info failure"
else
    echo "  summary does NOT note the hardware-info failure"
    ok=0
fi
if [ $ok = 1 ]; then
    echo PASS
    exit 0
fi
echo "FAIL (see $LOG)"
exit 1
