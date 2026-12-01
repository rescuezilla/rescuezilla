#!/bin/bash
#
# Run an integration test command with the QEMU backend, inside the rz-qemu-it container. No root on the host:
# QEMU, its VMs' loopback addresses (127.60.0.x) and their forwarded ports all live in the container.
#
#   qemu/run-in-container.sh ./tests/test-10-arm64-ubuntu-efi.sh /home/rescuezilla/build/rescuezilla.arm64.stonking.iso
#   qemu/run-in-container.sh ./integration_test.py listguest
#
# Environment: QEMU_BASE_FOLDER (host folder for drives, VMs, pre-configured OS images and the shared folder;
# default ~/QEMU VMs/Rescuezilla.Integration.Test.Suite), RZ_SSH_KEY (default ~/.ssh/id_rsa, whose public half the
# IS_INTEGRATION_TEST=true ISO authorizes), QEMU_IT_IMAGE (default rz-qemu-it.image).
set -euo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
GIT_ROOT="$(git -C "$HERE" rev-parse --show-toplevel)"
QEMU_BASE_FOLDER="${QEMU_BASE_FOLDER:-$HOME/QEMU VMs/Rescuezilla.Integration.Test.Suite}"
RZ_SSH_KEY="${RZ_SSH_KEY:-$HOME/.ssh/id_rsa}"
IMAGE="${QEMU_IT_IMAGE:-rz-qemu-it.image}"

mkdir -p "$QEMU_BASE_FOLDER"
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker build --tag "$IMAGE" "$HERE"

# The VirtualBox test suite's VDIs, which the QEMU backend can use as backing files (read-only)
QEMU_VDI_FOLDER="${QEMU_VDI_FOLDER:-/mnt/vdi}"
VDI_ARGS=()
[ -d "$QEMU_VDI_FOLDER" ] && VDI_ARGS=(-v "$QEMU_VDI_FOLDER":/mnt/vdi:ro)

KVM_ARGS=()
[ -e /dev/kvm ] && KVM_ARGS=(--device /dev/kvm)
TTY_ARGS=()
[ -t 0 ] && TTY_ARGS=(-it)

exec docker run --rm "${TTY_ARGS[@]}" "${KVM_ARGS[@]}" --name "rz-qemu-it.$$" \
    -e INTEGRATION_TEST_BACKEND=qemu -e QEMU_BASE_FOLDER=/qemu \
    -e RUN_CMD_TIMEOUT_SECONDS -e QEMU_CHECK_TIMEOUT -e QEMU_ACCEL \
    -v "$QEMU_BASE_FOLDER":/qemu "${VDI_ARGS[@]}" \
    -v "$GIT_ROOT":/home/rescuezilla \
    -v "$RZ_SSH_KEY":/root/.ssh/id_rsa:ro \
    --workdir /home/rescuezilla/src/integration-test \
    "$IMAGE" "$@"
