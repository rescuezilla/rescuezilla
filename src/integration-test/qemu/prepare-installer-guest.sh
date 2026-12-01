#!/bin/bash
#
# Prepare a guest OS disk for the QEMU backend of the integration test suite by running a distribution's own
# installer unattended, for layouts that no cloud image has (an MBR partition table, full-disk encryption). The
# installed OS has Rescuezilla's TCP query server (port 9999). Then boot the installed disk once to confirm the
# query server answers.
#
# Run inside the rz-qemu-it container (see README.md). arm64 only for now.
#
# Usage: prepare-installer-guest.sh <debian|ubuntu> <installer.iso> <answers-file> <output.qcow2> <size>
#   debian: Debian installer netinst ISO, with a preseed file (eg, guests/debian-13-mbr.preseed)
#   ubuntu: Ubuntu live-server ISO, with an autoinstall user-data file (eg, guests/ubuntu-2404-luks.user-data)
set -euo pipefail

KIND="${1:?debian|ubuntu}"
ISO="${2:?installer ISO}"
ANSWERS="${3:?preseed or autoinstall user-data}"
OUT="${4:?output qcow2}"
SIZE="${5:?size, eg 8G}"
HERE="$(dirname "$(readlink -f "$0")")"
QUERY_SERVER="$HERE/../scripts/install-linux-query-tcp-server.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"; [ -n "${CHECK_PID:-}" ] && kill "$CHECK_PID" 2>/dev/null || true' EXIT

QEMU=(qemu-system-aarch64 -M virt -cpu max -smp 4 -m 4096)
ACCEL="tcg,thread=multi"
[ "$(uname -m)" = aarch64 ] && [ -e /dev/kvm ] && ACCEL=kvm
cp /usr/share/AAVMF/AAVMF_VARS.fd "$WORK/vars.fd"
FIRMWARE=(-drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd
          -drive if=pflash,format=raw,file="$WORK/vars.fd")
DISK=(-device virtio-scsi-pci,id=scsi0
      -drive file="$OUT.tmp",if=none,id=hd0,format=qcow2 -device scsi-hd,drive=hd0,bootindex=1)

rm -f "$OUT.tmp"
qemu-img create -q -f qcow2 "$OUT.tmp" "$SIZE"

case "$KIND" in
    debian)
        # The installer reads /preseed.cfg from its initrd: append a cpio archive with it and the query server
        # installer (a gzip stream of concatenated members is a valid initrd)
        xorriso -osirrox on -indev "$ISO" -extract /install.a64/vmlinuz "$WORK/vmlinuz" \
            -extract /install.a64/initrd.gz "$WORK/initrd.gz" >/dev/null 2>&1
        mkdir "$WORK/extra"
        cp "$ANSWERS" "$WORK/extra/preseed.cfg"
        cp "$QUERY_SERVER" "$WORK/extra/install-linux-query-tcp-server.sh"
        (cd "$WORK/extra" && find . | cpio --quiet -o -H newc | gzip) > "$WORK/extra.gz"
        cat "$WORK/initrd.gz" "$WORK/extra.gz" > "$WORK/initrd"
        APPEND="auto=true priority=critical console=ttyAMA0"
        EXTRA_MEDIA=()
        ;;
    ubuntu)
        xorriso -osirrox on -indev "$ISO" -extract /casper/vmlinuz "$WORK/vmlinuz" \
            -extract /casper/initrd "$WORK/initrd" >/dev/null 2>&1
        sed "s|@QUERY_SERVER_B64@|$(base64 -w0 "$QUERY_SERVER")|" "$ANSWERS" > "$WORK/user-data"
        echo "instance-id: rescuezilla-it-installer" > "$WORK/meta-data"
        cloud-localds "$WORK/seed.iso" "$WORK/user-data" "$WORK/meta-data"
        APPEND="autoinstall console=ttyAMA0 ---"
        EXTRA_MEDIA=(-drive file="$WORK/seed.iso",if=none,id=seed,format=raw,media=cdrom,readonly=on
                     -device scsi-cd,drive=seed)
        ;;
    *) echo "Unknown installer kind: $KIND" >&2; exit 1 ;;
esac

chmod a+r "$WORK"/*
echo "Running the $KIND installer unattended (emulated: this can take an hour or more)"
timeout 14400 "${QEMU[@]}" -accel "$ACCEL" "${FIRMWARE[@]}" "${DISK[@]}" \
    -kernel "$WORK/vmlinuz" -initrd "$WORK/initrd" -append "$APPEND" \
    -drive file="$ISO",if=none,id=cd0,format=raw,media=cdrom,readonly=on -device scsi-cd,drive=cd0 \
    "${EXTRA_MEDIA[@]}" \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 -device virtio-rng-pci \
    -display none -serial file:"$OUT.install-serial.log" -no-reboot

echo "Booting the installed disk once to confirm the query server answers"
"${QEMU[@]}" -accel "$ACCEL" "${FIRMWARE[@]}" "${DISK[@]}" \
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:19999-:9999 -device virtio-net-pci,netdev=n0 -device virtio-rng-pci \
    -display none -serial file:"$OUT.prepare-serial.log" -qmp unix:"$WORK/qmp.sock",server=on,wait=off &
CHECK_PID=$!
REPLY=""
for _ in $(seq 1 180); do
    REPLY="$(timeout 5 nc 127.0.0.1 19999 </dev/null 2>/dev/null | tr -d '\r' || true)"
    [ -n "$REPLY" ] && break
    kill -0 "$CHECK_PID" 2>/dev/null || break
    sleep 10
done
echo '{"execute":"qmp_capabilities"}{"execute":"system_powerdown"}' | nc -U -q 1 "$WORK/qmp.sock" >/dev/null 2>&1 || true
for _ in $(seq 1 60); do kill -0 "$CHECK_PID" 2>/dev/null || break; sleep 2; done
kill "$CHECK_PID" 2>/dev/null || true
wait "$CHECK_PID" 2>/dev/null || true
CHECK_PID=""

if [ -z "$REPLY" ]; then
    echo "The query server did not answer in the installed guest; see $OUT.install-serial.log and $OUT.prepare-serial.log" >&2
    rm -f "$OUT.tmp"
    exit 1
fi
echo "QUERY-SERVER-CHECK: $REPLY"
mv "$OUT.tmp" "$OUT"
echo "Prepared: $OUT"
