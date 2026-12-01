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

## Guests

`./integration_test.py listguest` lists them. Run any of them with `tests/test-qemu-guest.sh <guest> <iso> [iso check]`.

| Guest | Disk | Pre-configured OS image made by |
|---|---|---|
| `Ubuntu.2404.arm64.EFI`, `Ubuntu.2404.amd64.EFI` | GPT, ext4 | `prepare-cloud-image-guest.sh` (`ARCH=amd64` for amd64) |
| `Rocky.9.LVM.arm64.EFI`, `Rocky.9.LVM.amd64.EFI` | GPT, LVM, xfs | `prepare-cloud-image-guest.sh`, `PACKAGES=nmap-ncat` |
| `Fedora.45.BTRFS.arm64.EFI`, `Fedora.45.BTRFS.amd64.EFI` | GPT, btrfs | `prepare-cloud-image-guest.sh`, `PACKAGES=nmap-ncat` |
| `openSUSE.Tumbleweed.XFS.arm64.EFI` | GPT, XFS, SELinux enforcing | `prepare-cloud-image-guest.sh`, `PACKAGES=netcat-openbsd` |
| `Debian.13.MBR.arm64.EFI` | **MBR**, ESP (type 0xEF) + ext4, booted with UEFI | `prepare-installer-guest.sh debian` with `guests/debian-13-mbr.preseed` |
| `Ubuntu.2404.LUKS.arm64.EFI` | GPT, **LUKS2** + LVM + ext4 (unlocked at boot by a keyfile in the initramfs) | `prepare-installer-guest.sh ubuntu` with `guests/ubuntu-2404-luks.user-data` |
| `FreeBSD.14.UFS.arm64.EFI`, `FreeBSD.14.ZFS.arm64.EFI` | GPT, **UFS** / **ZFS** (no partclone support: dd), FreeBSD's loader.efi | `prepare-freebsd-guest.sh` |
| `CentOS.MBR.amd64.BIOS` | MBR, LVM, GRUB in the MBR, **BIOS** | the VirtualBox suite's `16gb.CentOS.MBR.vdi` |
| `Windows.10.MBR.amd64.BIOS` | MBR, **NTFS**, BIOS | the VirtualBox suite's `2tb.MBR.Windows.By.Itself.vdi` |
| `Ubuntu.Windows.Dualboot.MBR.amd64.BIOS` | MBR, ext4 + NTFS, GRUB chainloading Windows, BIOS | the VirtualBox suite's `2tb.MBR.Windows.Ubuntu.DualBoot.vdi` |

The VirtualBox VDIs are used directly as read-only backing files from `$QEMU_VDI_FOLDER` (default `/mnt/vdi`, mounted into the container by `run-in-container.sh`), on q35's SATA controller with an e1000 network card, as the guests were installed under VirtualBox without virtio drivers.

### Cross-architecture guests

Every guest also exists as `<guest>.via.<other arch>`, eg `Ubuntu.2404.amd64.EFI.via.arm64`. The disk is backed up and restored by the other architecture's Rescuezilla ISO, on a VM of that architecture with the same drive (`<vm>.Rescue.<arch>`). The restored disk is then booted on the guest's own VM with its EFI variables reset (`integration_test.py resetnvram`), as for a disk restored on one machine and moved to another. Pass the other architecture's ISO:

```
qemu/run-in-container.sh ./tests/test-qemu-guest.sh CentOS.MBR.amd64.BIOS.via.arm64 /home/rescuezilla/build/rescuezilla.arm64.stonking.iso
qemu/run-in-container.sh ./tests/test-qemu-guest.sh Debian.13.MBR.arm64.EFI.via.amd64 /home/rescuezilla/build/rescuezilla.amd64.stonking.iso
```

### Disk layout fixtures

Each backup/restore test also saves what Rescuezilla's drive query sees of the guest's disk (`scripts/capture-disk-layout.sh`) to `/qemu/shared/layouts/<guest>/`. `test/scripts/update_guest_disk_layouts.py /qemu/shared/layouts` (in the Rescuezilla app's source) imports them as fixtures for the unit test `test_guest_disk_layouts.py`.

## Adding a guest

Add the guest's entries to `DRIVE_DICT`, `MACHINE_DICT` (with a unique 127.60.0.x address), `DEPLOY_DICT` and `GUEST_DICT` in `../qemu_backend.py`; its cross-architecture variant is added automatically. Create its pre-configured OS image with one of the `qemu/prepare-*-guest.sh` scripts (set `PACKAGES` if a cloud image lacks `nc`), then run it with `tests/test-qemu-guest.sh`.
