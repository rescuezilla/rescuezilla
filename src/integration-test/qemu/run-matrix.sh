#!/bin/bash
#
# Run tests/test-qemu-guest.sh for many guests, a few at a time, each in its own rz-qemu-it container. Run on the
# host (not in the container). Picks each guest's ISO by the architecture that backs it up and restores it: the
# guest's own, or <arch> for a cross-architecture guest "<guest>.via.<arch>".
#
# Usage: qemu/run-matrix.sh <amd64 ISO> <arm64 ISO> <guest>...   (or "all": every guest from 'listguest')
#   PARALLEL: guests at a time (default 4). LOG_DIR: per-guest logs (default ./matrix-logs).
#   ISO paths are as seen in the container, eg /home/rescuezilla/build/rescuezilla.arm64.stonking.iso
#
# Each guest's backup images are deleted from the shared folder, and its drive reset to a blank one, after its test
# (its disk layout capture is kept),
# so the matrix does not need room for every guest's images at once.
set -u
HERE="$(dirname "$(readlink -f "$0")")"
AMD64_ISO="${1:?amd64 ISO}"
ARM64_ISO="${2:?arm64 ISO}"
shift 2
LOG_DIR="${LOG_DIR:-$PWD/matrix-logs}"
mkdir -p "$LOG_DIR"
cd "$HERE/.."

if [ "${1:-}" = all ]; then
    # No TTY (docker run -it would end every line with CRLF)
    set -- $(qemu/run-in-container.sh ./integration_test.py listguest </dev/null | tr -d '\r')
fi
if [ $# -eq 0 ]; then
    echo "No guests to run" >&2
    exit 1
fi
mkdir -p "$LOG_DIR/locks"

run_one() {
    local guest="$1" arch iso log
    case "$guest" in
        *.via.amd64) arch=amd64 ;;
        *.via.arm64) arch=arm64 ;;
        *.amd64.*) arch=amd64 ;;
        *) arch=arm64 ;;
    esac
    [ "$arch" = amd64 ] && iso="$AMD64_ISO" || iso="$ARM64_ISO"
    log="$LOG_DIR/$guest.log"
    # A guest and its cross-architecture variant ("<guest>.via.<arch>") share a VM and its drive, which the separate
    # containers cannot see each other using: hold a lock per base guest for the test and its cleanup
    exec {lock}> "$LOG_DIR/locks/${guest%.via.*}.lock"
    flock "$lock"
    echo "START $guest ($arch ISO)"
    qemu/run-in-container.sh ./tests/test-qemu-guest.sh "$guest" "$iso" "Ubuntu 26.10" > "$log" 2>&1 </dev/null
    local rc=$?
    # Free the space: the guest's backup images, and its drive (the restored disk, often as large as the guest's disk)
    qemu/run-in-container.sh sh -c "rm -rf /qemu/shared/Rescuezilla.$guest.Image /qemu/shared/Clonezilla.$guest.Image; \
        vm=\$(./integration_test.py guest --name $guest --field vm) && ./integration_test.py reset --vm \$vm >/dev/null" </dev/null
    exec {lock}>&-
    local passed failed
    passed=$(grep -ac '^::notice Test success' "$log")
    failed=$(grep -ac '^::error Test failed' "$log")
    if [ $rc -eq 0 ] && [ "$failed" -eq 0 ]; then
        echo "PASS $guest ($passed checks)"
    else
        echo "FAIL $guest (exit $rc, $passed passed, $failed failed): $log"
        return 1
    fi
}
export -f run_one
export AMD64_ISO ARM64_ISO LOG_DIR

# Exits 123 (from xargs) if any guest failed
printf '%s\n' "$@" | xargs -P "${PARALLEL:-4}" -I{} bash -c 'run_one "$@"' _ {}
