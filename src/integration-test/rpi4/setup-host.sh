#!/bin/bash
# Host-side netboot services for a Raspberry Pi 4 (Rescuezilla ARM testing; see README.md).
#
#   sudo PI_MAC=.. PI_IP=.. IFACE=.. LAN=.. RPI_TFTP_PREFIX=.. bash setup-host.sh install
#   sudo bash setup-host.sh remove    # stop + uninstall config (keeps /srv/rz-netboot data)
#
# What it sets up:
#   * rz-netboot-dnsmasq.service: a private dnsmasq instance (dnsmasq-base, already installed),
#     in proxy-DHCP mode + TFTP. It answers ONLY the Pi's ethernet MAC; the LAN router
#     still hands out the IP address. No DNS (port=0). Runs as $OWNER (the test user), so
#     the TFTP tree and log are writable without sudo.
#   * nfs-kernel-server with two exports, readable/writable only by the Pi's wired IP:
#       /srv/rz-netboot/root     ro  - extracted ISO contents (casper/filesystem.squashfs) for netboot=nfs
#       /srv/rz-netboot/backups  rw  - Rescuezilla backup destination
#
# Boot selection is then controlled from the host without sudo:
#   /srv/rz-netboot/tftp/<prefix>/       present -> Pi netboots Rescuezilla
#   /srv/rz-netboot/tftp/<prefix>.off/   (renamed) -> TFTP fails, Pi falls back to its SD card
# (The Pi's EEPROM BOOT_ORDER is changed separately, from the Pi, to network-first then SD.)
set -euo pipefail

PI_MAC="${PI_MAC:-}"
PI_IP="${PI_IP:-}"
IFACE="${IFACE:-}"
LAN="${LAN:-}"
OWNER="${OWNER:-${SUDO_USER:-}}"
RPI_TFTP_PREFIX="${RPI_TFTP_PREFIX:-}"
BASE=/srv/rz-netboot
CONF_DIR=/etc/rz-netboot
UNIT=/etc/systemd/system/rz-netboot-dnsmasq.service
EXPORTS=/etc/exports.d/rz-netboot.exports

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo"; exit 1; }

case "${1:-}" in
install)
    for v in PI_MAC PI_IP IFACE LAN OWNER RPI_TFTP_PREFIX; do
        [ -n "${!v}" ] || { echo "Set $v (see README.md)"; exit 1; }
    done
    apt-get install -y nfs-kernel-server dnsmasq-base

    install -d -o "$OWNER" -g "$OWNER" "$BASE" "$BASE/tftp" "$BASE/tftp/$RPI_TFTP_PREFIX.off" \
        "$BASE/root" "$BASE/backups" "$BASE/log"
    install -d "$CONF_DIR" /etc/exports.d

    cat > "$CONF_DIR/dnsmasq.conf" <<EOF
# Managed by src/integration-test/rpi4/setup-host.sh
port=0
interface=$IFACE
bind-dynamic
user=$OWNER
group=$OWNER
pid-file=
log-dhcp
log-facility=$BASE/log/dnsmasq.log
# Proxy DHCP: never hands out addresses, only adds boot info to the router's offer.
dhcp-range=$LAN,proxy
dhcp-mac=set:rpi4,$PI_MAC
dhcp-ignore=tag:!rpi4
pxe-service=tag:rpi4,0,"Raspberry Pi Boot"
enable-tftp
tftp-root=$BASE/tftp
EOF

    cat > "$UNIT" <<EOF
[Unit]
Description=Proxy-DHCP + TFTP for Raspberry Pi 4 netboot (Rescuezilla ARM testing; see README.md)
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/sbin/dnsmasq --keep-in-foreground --conf-file=$CONF_DIR/dnsmasq.conf
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

    cat > "$EXPORTS" <<EOF
# Managed by src/integration-test/rpi4/setup-host.sh
$BASE/root     $PI_IP(ro,no_subtree_check,no_root_squash,insecure)
$BASE/backups  $PI_IP(rw,no_subtree_check,no_root_squash,insecure)
EOF

    systemctl daemon-reload
    systemctl enable --now nfs-kernel-server rz-netboot-dnsmasq.service
    exportfs -ra
    exportfs -v
    systemctl --no-pager status rz-netboot-dnsmasq.service | head -5
    ;;
remove)
    systemctl disable --now rz-netboot-dnsmasq.service || true
    rm -f "$UNIT" "$EXPORTS"
    rm -rf "$CONF_DIR"
    systemctl daemon-reload
    exportfs -ra || true
    echo "Removed. nfs-kernel-server is still installed; data in $BASE is kept."
    echo "To uninstall it too: apt-get remove nfs-kernel-server"
    ;;
*)
    echo "Usage: sudo bash $0 install|remove"; exit 1 ;;
esac
