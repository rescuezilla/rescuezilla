#!/bin/bash
#
# Rescuezilla hardware integration test: Raspberry Pi 4 (arm64), netbooted.
#
# The real-hardware counterpart of backup_restore_test() in utility-fn.sh. Instead of a VirtualBox VM with a
# virtual DVD, it uses a Raspberry Pi 4 whose EEPROM tries network boot first and then its SD card, and a runner
# host that serves the netboot files (see ../rpi4/README.md). The runner host decides which one boots:
#   $NETBOOT_BASE/tftp/$RPI_TFTP_PREFIX/       present -> the Pi netboots Rescuezilla from the ISO under test
#   $NETBOOT_BASE/tftp/$RPI_TFTP_PREFIX.off/   renamed -> TFTP fails and the Pi boots its own SD card
#
# Flow:
#   1. Stage the ISO: /casper -> NFS root, /casper/raspi -> TFTP folder, plus config.txt and cmdline.txt
#   2. Reboot the Pi (from its SD OS) into netbooted Rescuezilla and wait for the :9999 query server
#   3. Write a random token to the SD card's boot partition, so the boot check below proves restored data
#   4. Rescuezilla CLI: backup the SD card to NFS, verify the image
#   5. Wipe the partition table and the start of every partition, then restore with --overwrite-partition-table
#   6. fsck the restored partitions, switch netboot off, reboot into the restored SD OS, and check the token
#
# DANGER: step 5 destroys the Pi's SD card contents. Two guards protect against running it on the wrong machine:
# the destructive commands run only when /proc/cmdline shows a casper NFS netboot from $NFS_SERVER_IP, and the
# target disk must be $RPI_DISK and smaller than $RPI_MAX_DISK_BYTES. If the restore fails, the Pi still
# keeps netbooting (the trap leaves netboot on when the card was wiped but not restored), so the image in
# $NETBOOT_BASE/backups can be restored by hand. The newest previous run's image is also kept.
#
# Usage: test-rpi4-netboot-sd.sh <path-to-arm64-iso> [iso-check-match]
# The ISO must be an IS_INTEGRATION_TEST=true build whose authorized_keys holds the public half of $RZ_SSH_KEY.

set -u -o pipefail

ISO_PATH="${1:?Usage: $0 <path-to-arm64-iso> [iso-check-match]}"
ISO_CHECK_MATCH="${2:-Ubuntu 26.10}"

# The rig's addresses are private, so they have no defaults and must be set in the environment (see ../rpi4/README.md).
# The logs of a public repository's workflows are public, so have GitHub Actions replace each value with ***
if [ "${GITHUB_ACTIONS:-}" = true ]; then
    for v in RPI_SD_HOST RPI_IP RPI_TFTP_PREFIX NFS_SERVER_IP RPI_MAC; do
        [ -z "${!v:-}" ] || echo "::add-mask::${!v}"
    done
fi
for v in RPI_SD_HOST RPI_IP RPI_TFTP_PREFIX NFS_SERVER_IP; do
    [ -n "${!v:-}" ] || { echo "Environment variable $v is not set (see rpi4/README.md)" >&2; exit 1; }
done
RPI_DISK="${RPI_DISK:-mmcblk0}"
RPI_MAX_DISK_BYTES="${RPI_MAX_DISK_BYTES:-34359738368}"  # 32 GiB: refuse to wipe anything larger
NETBOOT_BASE="${NETBOOT_BASE:-/srv/rz-netboot}"
RZ_SSH_KEY="${RZ_SSH_KEY:-$HOME/.ssh/id_rsa}"
BOOT_TIMEOUT_SECONDS="${BOOT_TIMEOUT_SECONDS:-420}"

RPI4_DIR="$(dirname "$(readlink -f "$0")")/../rpi4"
TFTP_ON="$NETBOOT_BASE/tftp/$RPI_TFTP_PREFIX"
TFTP_OFF="$TFTP_ON.off"
IMAGE_NAME="rpi4-ci-$(date +%Y%m%d-%H%M%S)"
RZ_MNT_BACKUPS=/mnt/rz-ci-backups
RZ_SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
        -o LogLevel=ERROR -o IdentitiesOnly=yes -i "$RZ_SSH_KEY" "ubuntu@$RPI_IP")
SD_SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5 "$RPI_SD_HOST")

WIPED=false
RESTORE_DONE=false

log() { echo "** [$(date +%H:%M:%S)] $*"; }
fail() { echo "** TEST FAILED: $*" >&2; exit 1; }

netboot_on() { [ -d "$TFTP_ON" ] || mv "$TFTP_OFF" "$TFTP_ON"; }
netboot_off() { [ -d "$TFTP_OFF" ] || mv "$TFTP_ON" "$TFTP_OFF"; }

# Run a command in netbooted Rescuezilla
rz() { "${RZ_SSH[@]}" "$@"; }

# Run a DESTRUCTIVE command in netbooted Rescuezilla, after checking it really is the netbooted live environment
rz_danger() {
    "${RZ_SSH[@]}" "grep -q 'boot=casper' /proc/cmdline && grep -q 'netboot=nfs' /proc/cmdline \
        && grep -q 'nfsroot=$NFS_SERVER_IP:' /proc/cmdline && [ \"\$(findmnt -no FSTYPE /)\" = overlay ] \
        || { echo 'REFUSING: not a netbooted Rescuezilla live environment' >&2; exit 99; }
        B=\$(sudo blockdev --getsize64 /dev/$RPI_DISK) && [ \"\$B\" -gt 0 ] && [ \"\$B\" -le $RPI_MAX_DISK_BYTES ] \
        || { echo \"REFUSING: /dev/$RPI_DISK missing or larger than $RPI_MAX_DISK_BYTES bytes\" >&2; exit 99; }
        $*"
}

# Poll until a command succeeds, or fail after a timeout
wait_for() {
    local description="$1" timeout="$2"; shift 2
    local start=$SECONDS
    log "Waiting up to ${timeout}s for: $description"
    until "$@" >/dev/null 2>&1; do
        [ $((SECONDS - start)) -ge "$timeout" ] && return 1
        sleep 5
    done
    log "Ready after $((SECONDS - start))s: $description"
}

rz_query_server_matches() { nc -w 3 "$RPI_IP" 9999 </dev/null | grep -q "$ISO_CHECK_MATCH"; }
rz_ssh_up() { rz true; }
sd_ssh_up() { "${SD_SSH[@]}" "! grep -q boot=casper /proc/cmdline"; }

cleanup() {
    local rc=$?
    if [ "$WIPED" = true ] && [ "$RESTORE_DONE" = false ]; then
        log "SD card was wiped but not restored: leaving netboot ON so a manual restore can repair it from $NETBOOT_BASE/backups"
    else
        netboot_off 2>/dev/null || true
        # If the failure left the Pi in Rescuezilla, send it back to its (intact) SD card
        if [ $rc -ne 0 ] && rz_ssh_up 2>/dev/null; then
            log "Rebooting the Pi back into its SD card"
            rz "sudo systemctl reboot" >/dev/null 2>&1 || true
        fi
    fi
    exit $rc
}
trap cleanup EXIT

# ---- 0. Preflight ----
log "Preflight checks"
[ -f "$ISO_PATH" ] || fail "ISO not found: $ISO_PATH"
[ -f "$RZ_SSH_KEY" ] || fail "SSH key not found: $RZ_SSH_KEY"
for d in "$NETBOOT_BASE/root" "$NETBOOT_BASE/backups" "$NETBOOT_BASE/tftp"; do
    [ -d "$d" ] && [ -w "$d" ] || fail "$d missing or not writable; run rpi4/setup-host.sh install"
done
command -v xorriso >/dev/null || fail "xorriso not installed on the runner host"
systemctl is-active --quiet rz-netboot-dnsmasq.service || fail "rz-netboot-dnsmasq.service is not running"
systemctl is-active --quiet nfs-server.service || fail "nfs-server.service is not running"
if [ -d "$TFTP_ON" ] && [ -d "$TFTP_OFF" ]; then fail "Both $TFTP_ON and $TFTP_OFF exist; remove one"; fi
[ -d "$TFTP_ON" ] || [ -d "$TFTP_OFF" ] || mkdir -p "$TFTP_OFF"

# ---- 1. Stage the ISO ----
log "Staging $ISO_PATH"
STAGE="$NETBOOT_BASE/stage.$$"
rm -rf "$STAGE"; mkdir -p "$STAGE"
xorriso -osirrox on -indev "$ISO_PATH" -extract /casper "$STAGE/casper" >/dev/null 2>&1 \
    || fail "Could not extract /casper from the ISO"
chmod -R u+w "$STAGE"
[ -f "$STAGE/casper/raspi/start4.elf" ] && [ -f "$STAGE/casper/raspi/vmlinuz" ] \
    || fail "ISO has no /casper/raspi/ (start4.elf, vmlinuz): not a Raspberry Pi capable arm64 ISO"
TFTP_DIR="$TFTP_OFF"; [ -d "$TFTP_ON" ] && TFTP_DIR="$TFTP_ON"
rm -rf "${TFTP_DIR:?}"/*
mv "$STAGE/casper/raspi/"* "$TFTP_DIR/"
rmdir "$STAGE/casper/raspi"
cp "$RPI4_DIR/config.txt" "$TFTP_DIR/config.txt"
sed "s|@NFS_SERVER_IP@|$NFS_SERVER_IP|g; s|@NFS_ROOT@|$NETBOOT_BASE/root|g" "$RPI4_DIR/cmdline.txt.in" > "$TFTP_DIR/cmdline.txt"
rm -rf "$NETBOOT_BASE/root/casper"
mv "$STAGE/casper" "$NETBOOT_BASE/root/casper"
rmdir "$STAGE"
log "Kernel cmdline: $(cat "$TFTP_DIR/cmdline.txt")"

# ---- 2. Boot Rescuezilla ----
netboot_on
# Reboot into netbooted Rescuezilla. The Pi's bootloader occasionally skips the network boot and boots its SD OS
# (no PXE request in dnsmasq.log): when the SD OS answers again, reboot again (at most 2 retries).
boot_rescuezilla() {
    local attempt start
    for attempt in 1 2 3; do
        if sd_ssh_up; then
            log "Rebooting the Pi from its SD OS into netbooted Rescuezilla (attempt $attempt)"
            "${SD_SSH[@]}" "sudo systemctl reboot" || true
        elif rz_ssh_up; then
            log "Pi is already in a Rescuezilla session; rebooting it so it boots the freshly staged ISO"
            rz "sudo systemctl reboot" || true
        else
            fail "Pi is unreachable (neither its SD OS nor Rescuezilla answers). Power-cycle it and re-run."
        fi
        sleep 15
        start=$SECONDS
        log "Waiting up to ${BOOT_TIMEOUT_SECONDS}s for: Rescuezilla query server on $RPI_IP:9999 to report '$ISO_CHECK_MATCH'"
        while [ $((SECONDS - start)) -lt "$BOOT_TIMEOUT_SECONDS" ]; do
            if rz_query_server_matches >/dev/null 2>&1; then
                log "Ready after $((SECONDS - start))s: Rescuezilla query server"
                return 0
            fi
            if [ $((SECONDS - start)) -gt 20 ] && sd_ssh_up >/dev/null 2>&1; then
                log "WARNING: the Pi skipped the network boot and booted its SD OS (attempt $attempt)"
                continue 2
            fi
            sleep 5
        done
        return 1
    done
    return 1
}
boot_rescuezilla \
    || fail "Rescuezilla did not come up. Check $NETBOOT_BASE/log/dnsmasq.log for TFTP progress; power-cycle the Pi."
wait_for "SSH as ubuntu@$RPI_IP" 120 rz_ssh_up || fail "Query server is up but SSH is not"
rz "uname -r; lsblk -o NAME,SIZE,FSTYPE,LABEL /dev/$RPI_DISK"

# ---- 3. Token ----
TOKEN="rz-ci-$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
log "Writing token $TOKEN to the SD card's boot partition"
BOOT_PART=$(rz "lsblk -lnpo NAME,FSTYPE /dev/$RPI_DISK | awk '\$2==\"vfat\"{print \$1; exit}'")
[ -n "$BOOT_PART" ] || fail "No vfat boot partition found on /dev/$RPI_DISK"
rz_danger "sudo mkdir -p /mnt/rz-ci-boot && sudo mount $BOOT_PART /mnt/rz-ci-boot \
    && echo $TOKEN | sudo tee /mnt/rz-ci-boot/rz-ci-token >/dev/null && sudo umount /mnt/rz-ci-boot" \
    || fail "Could not write the token"

# ---- 4. Backup + verify ----
rz "sudo mkdir -p $RZ_MNT_BACKUPS && (mountpoint -q $RZ_MNT_BACKUPS || sudo mount -t nfs $NFS_SERVER_IP:$NETBOOT_BASE/backups $RZ_MNT_BACKUPS)" \
    || fail "Could not mount the NFS backup share"
# Images are root-owned (no_root_squash), so prune them from here: keep only the newest previous run's image
rz "cd $RZ_MNT_BACKUPS && ls -1d rpi4-ci-* 2>/dev/null | sort | head -n -1 | xargs -r sudo rm -rf" || true
log "Backup /dev/$RPI_DISK -> $NETBOOT_BASE/backups/$IMAGE_NAME"
rz "time sudo rescuezillapy backup --source /dev/$RPI_DISK --destination $RZ_MNT_BACKUPS/$IMAGE_NAME \
    --compression-format zstd --post-operation-action none" || fail "Backup failed"
rz "sudo rescuezillapy verify --source $RZ_MNT_BACKUPS/$IMAGE_NAME" || fail "Verify failed"

# ---- 5. Wipe + restore ----
log "Wiping the partition table and the first 64 MiB of each partition on /dev/$RPI_DISK"
rz_danger "for p in \$(lsblk -lnpo NAME,TYPE /dev/$RPI_DISK | awk '\$2==\"part\"{print \$1}'); do \
        sudo dd if=/dev/zero of=\$p bs=1M count=64 conv=fsync status=none; done; \
    sudo dd if=/dev/zero of=/dev/$RPI_DISK bs=1M count=1 conv=fsync status=none; \
    sudo blockdev --rereadpt /dev/$RPI_DISK; sleep 1; \
    ! sudo sfdisk -d /dev/$RPI_DISK >/dev/null 2>&1" || fail "Wipe failed"
WIPED=true
log "Restore $IMAGE_NAME -> /dev/$RPI_DISK"
rz_danger "time sudo rescuezillapy restore --source $RZ_MNT_BACKUPS/$IMAGE_NAME --destination /dev/$RPI_DISK \
    --overwrite-partition-table" || fail "Restore failed"
RESTORE_DONE=true
rz "set -e; for p in \$(lsblk -lnpo NAME,FSTYPE /dev/$RPI_DISK | awk '\$2==\"vfat\"{print \$1}'); do sudo fsck.vfat -n \$p; done; \
    for p in \$(lsblk -lnpo NAME,FSTYPE /dev/$RPI_DISK | awk '\$2 ~ /^ext[234]\$/{print \$1}'); do sudo e2fsck -fn \$p; done" \
    || fail "fsck of the restored partitions failed"
rz "sudo umount $RZ_MNT_BACKUPS" || true

# ---- 6. Boot the restored SD card ----
log "Switching netboot off and rebooting into the restored SD card"
netboot_off
rz "sudo systemctl reboot" || true
sleep 15
wait_for "the restored SD OS ($RPI_SD_HOST) to answer SSH" "$BOOT_TIMEOUT_SECONDS" sd_ssh_up \
    || fail "The restored SD card did not boot (netboot is off; to retry, rename $TFTP_OFF back and restore $IMAGE_NAME)"
GOT=$("${SD_SSH[@]}" "cat /boot/firmware/rz-ci-token 2>/dev/null || cat /boot/rz-ci-token")
[ "$GOT" = "$TOKEN" ] || fail "Token mismatch after restore: expected $TOKEN, got '$GOT'"
"${SD_SSH[@]}" "sudo rm -f /boot/firmware/rz-ci-token /boot/rz-ci-token" || true

log "TEST PASSED: Raspberry Pi 4 netboot, backup, verify, wipe, restore and boot-restored with $(basename "$ISO_PATH")"
