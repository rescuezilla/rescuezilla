#!/bin/bash
#
# QEMU counterpart of configure-virtualbox-vm.sh (INTEGRATION_TEST_BACKEND=qemu): refuse to run outside a QEMU VM
# created by the integration test suite's QEMU backend, then mount its 9p shared folder as the image repository.

set -x

# Exit with failure if this script is run outside a QEMU VM created by qemu_backend.py, which sets the SMBIOS
# product name and puts the VM name (Rescuezilla.*) in the SMBIOS serial number
if [[ -z "$(sudo dmidecode -s system-product-name | grep -i "QEMU")" ]] \
    || [[ -z "$(sudo dmidecode -s system-serial-number | grep "^Rescuezilla\.")" ]]
then
    echo "WARNING: No QEMU VM created by the integration test suite detected!"
    echo "Refusing to run to avoid potentially overwriting partitions."
    exit 1
fi >&2

VM_SHARED_FOLDER=/mnt/rescuezilla.shared.folder
sudo mkdir -p "$VM_SHARED_FOLDER"
if ! mountpoint -q "$VM_SHARED_FOLDER"; then
    sudo modprobe 9pnet_virtio 2>/dev/null
    sudo mount -t 9p -o trans=virtio,version=9p2000.L,msize=1048576 rescuezilla.shared.folder "$VM_SHARED_FOLDER" \
        || { echo "Failed to mount $VM_SHARED_FOLDER"; exit 1; }
fi

sudo unlink /home/partimag
# Symlink the shared folder as the Clonezilla image repository
sudo ln -s "$VM_SHARED_FOLDER" /home/partimag || { echo "Failed to link $VM_SHARED_FOLDER to /home/partimag"; exit 1; }
exit 0
