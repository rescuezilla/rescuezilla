#!/bin/bash
#
# Rescuezilla integration test: Ubuntu/Windows dualboot BIOS

# Source in utility function
. $(dirname $(readlink -f "$0"))/utility-fn.sh

ISO_PATH="${1:-$INTEGRATION_TEST_FOLDER/../../build/rescuezilla.amd64.jammy.iso}"
ISO_CHECK_MATCH="${2:-Ubuntu 22.04}"

backup_restore_test "Ubuntu.Windows.Dualboot.MBR" "$ISO_PATH" "$ISO_CHECK_MATCH"

