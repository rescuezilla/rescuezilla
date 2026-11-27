#!/bin/bash
#
# Rescuezilla integration test: Quick sanity check that partclone, partclone-nbd and other key binaries within the
# Rescuezilla environment can load their shared libraries and execute. Named so that it runs before the (much slower)
# backup/restore tests, as a broken binary would cause those to fail anyway.

# Source in utility function
. $(dirname $(readlink -f "$0"))/utility-fn.sh

ISO_PATH="${1:-$INTEGRATION_TEST_FOLDER/../../build/rescuezilla.amd64.jammy.iso}"
ISO_CHECK_MATCH="${2:-Ubuntu 22.04}"

# Any VM can be used, as the test only boots the Rescuezilla ISO and doesn't touch the disk
VM_NAME="Rescuezilla.16gb.BIOS"
VM_INFO="\"$VM_NAME\" binary check of $ISO_PATH"
TARGET_IP=`./integration_test.py listip --vm $VM_NAME`

echo "* Boot into Rescuezilla DVD to check binaries"
boot_dvd "$VM_NAME" "$ISO_PATH" "$ISO_CHECK_MATCH"

ssh-keygen -R $TARGET_IP
scp -o "CheckHostIP=no" -o "StrictHostKeyChecking=no" "scripts/check-rescuezilla-binaries.sh" "ubuntu@$TARGET_IP:/tmp/"
# Exits on failure
run_cmd_in_rescuezilla_vm "$TARGET_IP" "bash /tmp/check-rescuezilla-binaries.sh"
_print_summary $? "$VM_INFO" "partclone, partclone-nbd and other key binaries load and execute" true
