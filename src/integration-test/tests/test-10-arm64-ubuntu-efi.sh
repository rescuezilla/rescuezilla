#!/bin/bash
#
# Rescuezilla integration test (arm64, QEMU backend): Ubuntu 24.04 arm64 on a GPT disk (EFI System Partition + ext4)
# Run with INTEGRATION_TEST_BACKEND=qemu inside the rz-qemu-it container; see ../qemu/README.md

# Source in utility function
. $(dirname $(readlink -f "$0"))/utility-fn.sh

ISO_PATH="${1:-$INTEGRATION_TEST_FOLDER/../../build/rescuezilla.arm64.stonking.iso}"
ISO_CHECK_MATCH="${2:-Ubuntu 26.10}"

if [ "${INTEGRATION_TEST_BACKEND:-virtualbox}" != "qemu" ]; then
    echo "** This arm64 test needs INTEGRATION_TEST_BACKEND=qemu"
    exit 1
fi

backup_restore_test "Ubuntu.2404.arm64.EFI" "$ISO_PATH" "$ISO_CHECK_MATCH"
