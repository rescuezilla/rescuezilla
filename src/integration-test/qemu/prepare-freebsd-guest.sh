#!/bin/bash
#
# Prepare a FreeBSD guest OS disk for the QEMU backend of the integration test suite from FreeBSD's arm64
# BASIC-CLOUDINIT VM image (UFS or ZFS), with a FreeBSD equivalent of Rescuezilla's TCP query server (port 9999,
# answering eg "FreeBSD 14.5-RELEASE").
#
# Run inside the rz-qemu-it container (see README.md). Boots the image once with a NoCloud seed, whose user-data is
# a shell script that nuageinit(7) runs: it installs the query server as an rc.d service, disables nuageinit (so the
# restored disk boots the same way without the seed) and powers off.
#
# Usage: prepare-freebsd-guest.sh <FreeBSD-...-BASIC-CLOUDINIT-{ufs,zfs}.qcow2[.xz]> <output.qcow2> [size]
set -euo pipefail

IMG="${1:?FreeBSD BASIC-CLOUDINIT image}"
OUT="${2:?output qcow2}"
SIZE="${3:-8G}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ "$IMG" == *.xz ]]; then
    xz -dc "$IMG" > "$WORK/image.qcow2"
    IMG="$WORK/image.qcow2"
fi
qemu-img convert -O qcow2 "$IMG" "$OUT.tmp"
qemu-img resize "$OUT.tmp" "$SIZE"

cat > "$WORK/meta-data" <<EOF
instance-id: rescuezilla-it-$(basename "$OUT" .qcow2)
local-hostname: rescuezilla-it-guest
EOF
cat > "$WORK/user-data" <<'EOF'
#!/bin/sh
mkdir -p /usr/local/bin
cat > /usr/local/bin/rescuezilla-integration-test-server.sh <<'SERVER'
#!/bin/sh
# Answer each connection on TCP port 9999 with the OS name and version, then close it
MESSAGE="$(uname -s) $(freebsd-version)"
while true; do
    echo "$MESSAGE" | nc -N -l 9999
    sleep 1
done
SERVER
chmod 755 /usr/local/bin/rescuezilla-integration-test-server.sh
mkdir -p /usr/local/etc/rc.d
cat > /usr/local/etc/rc.d/rescuezilla_test_server <<'RCD'
#!/bin/sh
# PROVIDE: rescuezilla_test_server
# REQUIRE: NETWORKING
# KEYWORD: shutdown
. /etc/rc.subr
name=rescuezilla_test_server
rcvar=rescuezilla_test_server_enable
pidfile="/var/run/${name}.pid"
command=/usr/sbin/daemon
command_args="-f -P ${pidfile} -r /usr/local/bin/rescuezilla-integration-test-server.sh"
load_rc_config $name
run_rc_command "$1"
RCD
chmod 755 /usr/local/etc/rc.d/rescuezilla_test_server
sysrc rescuezilla_test_server_enable=YES
sysrc ifconfig_DEFAULT=DHCP
service rescuezilla_test_server start
sleep 3
echo "QUERY-SERVER-CHECK: $(nc -N 127.0.0.1 9999 </dev/null)" > /dev/console
sysrc nuageinit_enable=NO
sync
shutdown -p now
EOF
cloud-localds "$WORK/seed.iso" "$WORK/user-data" "$WORK/meta-data"

cp /usr/share/AAVMF/AAVMF_VARS.fd "$WORK/vars.fd"
ACCEL="tcg,thread=multi"
[ "$(uname -m)" = aarch64 ] && [ -e /dev/kvm ] && ACCEL=kvm
echo "Booting the FreeBSD image once to install the query server (emulated: a few minutes)"
timeout 1800 qemu-system-aarch64 -M virt -cpu max -smp 4 -m 2048 -accel "$ACCEL" \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd \
    -drive if=pflash,format=raw,file="$WORK/vars.fd" \
    -device virtio-scsi-pci,id=scsi0 \
    -drive file="$OUT.tmp",if=none,id=hd0,format=qcow2 -device scsi-hd,drive=hd0,bootindex=1 \
    -drive file="$WORK/seed.iso",if=none,id=seed,format=raw,media=cdrom,readonly=on -device scsi-cd,drive=seed \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 -device virtio-rng-pci \
    -display none -serial file:"$OUT.prepare-serial.log" -no-reboot

if ! grep -a -q 'QUERY-SERVER-CHECK: FreeBSD' "$OUT.prepare-serial.log"; then
    echo "The query server did not answer in the prepared guest; see $OUT.prepare-serial.log" >&2
    rm -f "$OUT.tmp"
    exit 1
fi
grep -a 'QUERY-SERVER-CHECK:' "$OUT.prepare-serial.log" | tr -d '\r' | tail -1
mv "$OUT.tmp" "$OUT"
echo "Prepared: $OUT"
