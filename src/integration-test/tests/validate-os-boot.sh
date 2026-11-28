#!/bin/bash
#
# Rescuezilla integration test environment validation: Deploys each guest OS (pre-configured OS VDI image) and confirms
# it boots, without using a Rescuezilla ISO image. Run after 'init' to confirm the environment is ready for the tests.
#
# Usage (from src/integration-test): tests/validate-os-boot.sh [guest ...]
# Validates all guests listed by './integration_test.py listguest' unless specific guests are given.
#
# Unlike the tests, continues after a failure so every guest's status is reported. Exits non-zero if any guest failed.

# Source in utility function
. $(dirname $(readlink -f "$0"))/utility-fn.sh

if [ $# -gt 0 ]; then
    GUEST_LIST=("$@")
else
    GUEST_LIST=(`./integration_test.py listguest`)
fi

FAILED_GUEST_LIST=()
for GUEST in "${GUEST_LIST[@]}"; do
    _lookup_guest "$GUEST"
    VM_INFO="\"$VM_NAME\" ($GUEST) with boot check: \"$PRIMARY_OS_CHECK_MATCH\""
    echo "* Deploy and boot primary OS for $VM_INFO"

    ./integration_test.py stop --vm $VM_NAME
    sleep 1
    ./integration_test.py reset --vm $VM_NAME
    if ./integration_test.py deploy --vm $VM_NAME; then
        check_primary_os_boots "$VM_NAME" "$PRIMARY_OS_CHECK_MATCH"
        STATUS=$?
    else
        echo "** Failed to deploy primary OS for $VM_INFO"
        STATUS=1
    fi

    _print_summary $STATUS "$VM_INFO" "Primary OS deploys and boots" false
    if [ $STATUS -ne 0 ]; then
        FAILED_GUEST_LIST+=("$GUEST")
    fi
done

echo "* Validated ${#GUEST_LIST[@]} guest(s), ${#FAILED_GUEST_LIST[@]} failed: ${FAILED_GUEST_LIST[*]}"
if [ ${#FAILED_GUEST_LIST[@]} -ne 0 ]; then
    exit 1
fi
