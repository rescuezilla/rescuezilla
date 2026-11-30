# QEMU backend for the integration test suite

`INTEGRATION_TEST_BACKEND=qemu` makes `integration_test.py` run its commands (`init`, `deploy`, `start`, `stop`, `check`, `insertdvd`, ...) against QEMU VMs instead of VirtualBox. The `tests/*.sh` scripts (`backup_restore_test()` in `tests/utility-fn.sh`) then run unchanged. This allows arm64 guests on an amd64 host, emulated with TCG, which VirtualBox cannot do on Linux. On an arm64 host with `/dev/kvm`, the same guests run under KVM.

The implementation is `../qemu_backend.py`. It differs from the VirtualBox backend in these ways:

| | VirtualBox backend | QEMU backend |
|---|---|---|
| Drives | VDI copies | qcow2: `deploy` = overlay on the pre-configured OS image, `reset` = blank drive |
| DVD | IDE DVD + `detachhd`/`attachhd` EFI boot-order workaround | virtio-scsi CD-ROM with boot priority; `detachhd`/`attachhd` are no-ops |
| Network | host-only `vboxnet0`, 192.168.60.x | user-mode networking; each VM's ports 22 and 9999 forwarded on its own 127.60.0.x |
| Shared folder | vboxsf | 9p, tag `rescuezilla.shared.folder` (`../scripts/configure-qemu-vm.sh`) |
| Safety check in the guest | dmidecode product `VirtualBox` | dmidecode product `QEMU` and serial number `Rescuezilla.*` |

## Running

Everything runs in a container, so no root is needed on the host. That includes QEMU, its 127.60.0.x addresses (where the VMs' ports 22 and 9999 are forwarded) and the test scripts:

```
cd src/integration-test
docker build --tag rz-qemu-it.image qemu/          # once (run-in-container.sh also builds it if missing)

# One-time: the pre-configured arm64 guest OS image (Ubuntu 24.04 cloud image + the query server)
curl -fLO https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img   # check SHA256SUMS
mkdir -p "$HOME/QEMU VMs/Rescuezilla.Integration.Test.Suite/download"
mv ubuntu-24.04-server-cloudimg-arm64.img "$HOME/QEMU VMs/Rescuezilla.Integration.Test.Suite/download/noble-server-cloudimg-arm64.img"
qemu/run-in-container.sh qemu/prepare-cloud-image-guest.sh \
    /qemu/download/noble-server-cloudimg-arm64.img /qemu/base/arm64.8gb.Ubuntu.2404.EFI.qcow2 8G

# The arm64 test: backup with the Rescuezilla and Clonezilla CLIs, four restores, boot check after each
qemu/run-in-container.sh ./tests/test-10-arm64-ubuntu-efi.sh /home/rescuezilla/build/rescuezilla.arm64.stonking.iso "Ubuntu 26.10"
```

Inside the container, the git root is mounted at `/home/rescuezilla`, and `$QEMU_BASE_FOLDER` (default `~/QEMU VMs/Rescuezilla.Integration.Test.Suite`) at `/qemu`:
- `/qemu/base/`: pre-configured OS images
- `/qemu/drives/`: the VMs' drives
- `/qemu/vms/<vm>/`: per-VM state: EFI variables, `serial.log`, the QMP socket
- `/qemu/shared/`: the image repository

The ISO must be an `IS_INTEGRATION_TEST=true` build that authorizes the public half of `RZ_SSH_KEY` (default `~/.ssh/id_rsa`).

When a test fails, the guest's serial console is in `/qemu/vms/<vm>/serial.log`.

## Adding a guest

Add the guest's entries to `DRIVE_DICT`, `MACHINE_DICT` (with a unique 127.60.0.x address), `DEPLOY_DICT` and `GUEST_DICT` in `../qemu_backend.py`. Create its pre-configured OS image with `qemu/prepare-cloud-image-guest.sh` (set `PACKAGES` if the image lacks `nc`), and add a `tests/test-*.sh` calling `backup_restore_test "<guest>"`.
