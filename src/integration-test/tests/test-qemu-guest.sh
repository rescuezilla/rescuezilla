#!/bin/bash
#
# Rescuezilla integration test (QEMU backend): backup with the Rescuezilla and Clonezilla CLIs, then four restores
# with a boot check after each, for any guest listed by 'integration_test.py listguest'.
#
# A guest named "<guest>.via.<arch>" is a cross-architecture test: its disk is backed up and restored by the <arch>
# Rescuezilla ISO (on a <arch> VM with the same drive), and then booted on the guest's own architecture, so pass the
# <arch> ISO. Eg,
#
#   qemu/run-in-container.sh ./tests/test-qemu-guest.sh Ubuntu.2404.amd64.EFI.via.arm64 \
#       /home/rescuezilla/build/rescuezilla.arm64.stonking.iso "Ubuntu 26.10"
#   qemu/run-in-container.sh ./tests/test-qemu-guest.sh CentOS.MBR.amd64.BIOS \
#       /home/rescuezilla/build/rescuezilla.amd64.stonking.iso "Ubuntu 26.10"
#
# Run with INTEGRATION_TEST_BACKEND=qemu inside the rz-qemu-it container; see ../qemu/README.md

# Source in utility function
. $(dirname $(readlink -f "$0"))/utility-fn.sh

GUEST="${1:?guest (see: integration_test.py listguest)}"
ISO_PATH="${2:?Rescuezilla ISO}"
ISO_CHECK_MATCH="${3:-Ubuntu 26.10}"

if [ "${INTEGRATION_TEST_BACKEND:-virtualbox}" != "qemu" ]; then
    echo "** This test needs INTEGRATION_TEST_BACKEND=qemu"
    exit 1
fi

backup_restore_test "$GUEST" "$ISO_PATH" "$ISO_CHECK_MATCH"
