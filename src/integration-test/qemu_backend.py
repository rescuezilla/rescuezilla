#!/usr/bin/python3
# ----------------------------------------------------------------------
#   Rescuezilla Integration Test Suite: QEMU backend
# ----------------------------------------------------------------------
#   Copyright (C) 2021-2026 Rescuezilla.com <rescuezilla@gmail.com>
# ----------------------------------------------------------------------
#   This program is free software: you can redistribute it and/or modify
#   it under the terms of the GNU General Public License as published by
#   the Free Software Foundation, either version 3 of the License, or
#   (at your option) any later version.
#
#   This program is distributed in the hope that it will be useful,
#   but WITHOUT ANY WARRANTY; without even the implied warranty of
#   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#   GNU General Public License for more details.
#
#   You should have received a copy of the GNU General Public License
#   along with this program.  If not, see <http://www.gnu.org/licenses/>.
# ----------------------------------------------------------------------
"""QEMU implementation of the integration_test.py commands.

Selected with INTEGRATION_TEST_BACKEND=qemu, so the tests/*.sh scripts run unchanged against QEMU VMs, including
arm64 guests on an amd64 host (emulated with TCG, or with KVM on an arm64 host). Designed to run inside the
rz-qemu-it container (qemu/Dockerfile); see qemu/README.md.

Differences from the VirtualBox backend:
* Drives are qcow2 files. 'deploy' creates an overlay on the pre-configured OS image (no copy), 'reset' replaces
  the drive with a blank one, and 'commit' writes the drive back into the pre-configured OS image.
* The DVD is a virtio-scsi CD-ROM with a higher boot priority than the drive, so 'detachhd'/'attachhd' (the
  VirtualBox EFI boot order workaround) are no-ops.
* Networking is QEMU user-mode networking. Each VM gets its own loopback address (127.60.0.x) where its guest ports
  22 and 9999 are forwarded, so 'listip' and 'ssh ubuntu@<ip>' work as with the VirtualBox host-only network.
* The shared folder is a 9p export with mount tag 'rescuezilla.shared.folder' (see scripts/configure-qemu-vm.sh).
"""

import json
import os
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

CHECK_SOCKET = 9999
QEMU_BASE_FOLDER = os.environ.get(
    "QEMU_BASE_FOLDER",
    os.path.join(Path.home(), "QEMU VMs", "Rescuezilla.Integration.Test.Suite"),
)
QEMU_VM_FOLDER = os.path.join(QEMU_BASE_FOLDER, "vms")
QEMU_DRIVE_FOLDER = os.path.join(QEMU_BASE_FOLDER, "drives")
QEMU_DEPLOY_FOLDER = os.path.join(QEMU_BASE_FOLDER, "base")
QEMU_SHARED_FOLDER = os.environ.get(
    "QEMU_SHARED_FOLDER", os.path.join(QEMU_BASE_FOLDER, "shared")
)

QEMU_VDI_FOLDER = os.environ.get("QEMU_VDI_FOLDER", "/mnt/vdi")

FIRMWARE = {
    "arm64": {
        "binary": "qemu-system-aarch64",
        "code": "/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd",
        "vars": "/usr/share/AAVMF/AAVMF_VARS.fd",
        "machine": ["-M", "virt", "-cpu", "max"],
    },
    "amd64": {
        "binary": "qemu-system-x86_64",
        "code": "/usr/share/OVMF/OVMF_CODE_4M.fd",
        "vars": "/usr/share/OVMF/OVMF_VARS_4M.fd",
        # '-cpu max', as QEMU's default x86 CPU model is x86-64-v1, which eg RHEL 9 and its rebuilds refuse to run on
        "machine": ["-M", "q35", "-cpu", "max"],
    },
    # Legacy BIOS (SeaBIOS): no EFI variables
    "amd64-bios": {
        "binary": "qemu-system-x86_64",
        "machine": ["-M", "q35", "-cpu", "max"],
    },
}
ARCH_OF_FIRMWARE = {"arm64": "arm64", "amd64": "amd64", "amd64-bios": "amd64"}

# size_gigabyte is the size of a blank drive ('reset'). A drive with a pre-configured OS image is created with the
# image's own size instead, so a restore target is never smaller than the disk that was backed up.
DRIVE_DICT = {
    "arm64.8gb": {"size_gigabyte": 8},
    "arm64.12gb": {"size_gigabyte": 12},
    "arm64.10gb": {"size_gigabyte": 10},
    "arm64.debian.mbr": {"size_gigabyte": 8},
    "arm64.ubuntu.luks": {"size_gigabyte": 10},
    "arm64.opensuse": {"size_gigabyte": 10},
    "arm64.freebsd.ufs": {"size_gigabyte": 8},
    "arm64.freebsd.zfs": {"size_gigabyte": 8},
    "amd64.8gb": {"size_gigabyte": 8},
    "amd64.12gb": {"size_gigabyte": 12},
    "amd64.10gb": {"size_gigabyte": 10},
    # The VirtualBox test suite's VDIs (see constants.py), used directly as backing files
    "vdi.16gb": {"size_gigabyte": 16},
    "vdi.2tb.primary": {"size_gigabyte": 2048},
    "vdi.2tb.secondary": {"size_gigabyte": 2048},
}

# firmware: a FIRMWARE key. bus: "scsi" (virtio-scsi) or "sata" (q35's AHCI controller, for VirtualBox-installed
# guests without virtio drivers). nic: QEMU network device; e1000 for the same reason.
MACHINE_DICT = {
    "Rescuezilla.arm64.8gb.EFI": {
        "hd_list": ["arm64.8gb"],
        "firmware": "arm64",
        "ip": "127.60.0.120",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.12gb.EFI": {
        "hd_list": ["arm64.12gb"],
        "firmware": "arm64",
        "ip": "127.60.0.121",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.10gb.EFI": {
        "hd_list": ["arm64.10gb"],
        "firmware": "arm64",
        "ip": "127.60.0.122",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.Debian.MBR.EFI": {
        "hd_list": ["arm64.debian.mbr"],
        "firmware": "arm64",
        "ip": "127.60.0.123",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.Ubuntu.LUKS.EFI": {
        "hd_list": ["arm64.ubuntu.luks"],
        "firmware": "arm64",
        "ip": "127.60.0.124",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.openSUSE.EFI": {
        "hd_list": ["arm64.opensuse"],
        "firmware": "arm64",
        "ip": "127.60.0.125",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.FreeBSD.UFS.EFI": {
        "hd_list": ["arm64.freebsd.ufs"],
        "firmware": "arm64",
        "ip": "127.60.0.126",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.FreeBSD.ZFS.EFI": {
        "hd_list": ["arm64.freebsd.zfs"],
        "firmware": "arm64",
        "ip": "127.60.0.127",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.amd64.8gb.EFI": {
        "hd_list": ["amd64.8gb"],
        "firmware": "amd64",
        "ip": "127.60.0.130",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.amd64.12gb.EFI": {
        "hd_list": ["amd64.12gb"],
        "firmware": "amd64",
        "ip": "127.60.0.131",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.amd64.10gb.EFI": {
        "hd_list": ["amd64.10gb"],
        "firmware": "amd64",
        "ip": "127.60.0.132",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.amd64.16gb.BIOS": {
        "hd_list": ["vdi.16gb"],
        "firmware": "amd64-bios",
        "bus": "sata",
        "nic": "e1000",
        "ip": "127.60.0.140",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.amd64.2tb.Primary.BIOS": {
        "hd_list": ["vdi.2tb.primary"],
        "firmware": "amd64-bios",
        "bus": "sata",
        "nic": "e1000",
        "ip": "127.60.0.141",
        "smp": 4,
        "memory_mb": 4096,
    },
    "Rescuezilla.amd64.2tb.Secondary.BIOS": {
        "hd_list": ["vdi.2tb.secondary"],
        "firmware": "amd64-bios",
        "bus": "sata",
        "nic": "e1000",
        "ip": "127.60.0.142",
        "smp": 4,
        "memory_mb": 4096,
    },
}

# Pre-configured OS images: qcow2 files in QEMU_DEPLOY_FOLDER (see qemu/prepare-cloud-image-guest.sh), or
# VirtualBox VDIs in QEMU_VDI_FOLDER. 'deploy' layers a qcow2 overlay over either, so neither is modified.
DEPLOY_DICT = {
    "arm64.8gb": "arm64.8gb.Ubuntu.2404.EFI.qcow2",
    # Rocky Linux 9 GenericCloud-LVM: GPT, ESP + /boot (xfs) + LVM volume group with an xfs root
    "arm64.12gb": "arm64.12gb.Rocky.9.LVM.EFI.qcow2",
    # Fedora 45 Cloud Base Generic: GPT, ESP + /boot + btrfs (with subvolumes)
    "arm64.10gb": "arm64.10gb.Fedora.45.BTRFS.EFI.qcow2",
    # Debian 13 installed by the Debian installer (qemu/guests/debian-13-mbr.preseed): MBR partition table, with an
    # EFI System Partition (type 0xEF) and an ext4 root, booted with UEFI
    "arm64.debian.mbr": "arm64.8gb.Debian.13.MBR.EFI.qcow2",
    # Ubuntu 24.04 installed by Subiquity (qemu/guests/ubuntu-2404-luks.user-data): GPT, ESP + /boot + LUKS2 holding
    # an LVM volume group with the ext4 root
    "arm64.ubuntu.luks": "arm64.10gb.Ubuntu.2404.LUKS.EFI.qcow2",
    # openSUSE Tumbleweed Minimal-VM (Cloud): GPT, ESP + XFS root, SELinux enforcing
    "arm64.opensuse": "arm64.10gb.openSUSE.Tumbleweed.XFS.EFI.qcow2",
    # FreeBSD 14.5 BASIC-CLOUDINIT (qemu/prepare-freebsd-guest.sh): GPT, ESP + UFS root (no GRUB: loader.efi)
    "arm64.freebsd.ufs": "arm64.8gb.FreeBSD.14.UFS.EFI.qcow2",
    # The same with a ZFS root pool
    "arm64.freebsd.zfs": "arm64.8gb.FreeBSD.14.ZFS.EFI.qcow2",
    # The same three distributions' amd64 cloud images, for the cross-architecture tests
    "amd64.8gb": "amd64.8gb.Ubuntu.2404.EFI.qcow2",
    "amd64.12gb": "amd64.12gb.Rocky.9.LVM.EFI.qcow2",
    "amd64.10gb": "amd64.10gb.Fedora.45.BTRFS.EFI.qcow2",
    # CentOS 8 on MBR with LVM, GRUB in the MBR (BIOS)
    "vdi.16gb": "16gb.CentOS.MBR.vdi",
    # Windows 10 by itself on MBR (BIOS)
    "vdi.2tb.primary": "2tb.MBR.Windows.By.Itself.vdi",
    # Ubuntu 20.04 and Windows 10 on MBR, GRUB in the MBR chainloading Windows (BIOS)
    "vdi.2tb.secondary": "2tb.MBR.Windows.Ubuntu.DualBoot.vdi",
}

GUEST_DICT = {
    "Ubuntu.2404.arm64.EFI": {
        "vm": "Rescuezilla.arm64.8gb.EFI",
        "boot_check": "Ubuntu 24.04",
    },
    "Rocky.9.LVM.arm64.EFI": {
        "vm": "Rescuezilla.arm64.12gb.EFI",
        "boot_check": "Rocky Linux 9",
    },
    "Fedora.45.BTRFS.arm64.EFI": {
        "vm": "Rescuezilla.arm64.10gb.EFI",
        "boot_check": "Fedora Linux 45",
    },
    "Debian.13.MBR.arm64.EFI": {
        "vm": "Rescuezilla.arm64.Debian.MBR.EFI",
        "boot_check": "Debian GNU/Linux 13",
    },
    "Ubuntu.2404.LUKS.arm64.EFI": {
        "vm": "Rescuezilla.arm64.Ubuntu.LUKS.EFI",
        "boot_check": "Ubuntu 24.04",
    },
    "openSUSE.Tumbleweed.XFS.arm64.EFI": {
        "vm": "Rescuezilla.arm64.openSUSE.EFI",
        "boot_check": "openSUSE Tumbleweed",
    },
    "FreeBSD.14.UFS.arm64.EFI": {
        "vm": "Rescuezilla.arm64.FreeBSD.UFS.EFI",
        "boot_check": "FreeBSD 14.5",
    },
    "FreeBSD.14.ZFS.arm64.EFI": {
        "vm": "Rescuezilla.arm64.FreeBSD.ZFS.EFI",
        "boot_check": "FreeBSD 14.5",
    },
    "Ubuntu.2404.amd64.EFI": {
        "vm": "Rescuezilla.amd64.8gb.EFI",
        "boot_check": "Ubuntu 24.04",
    },
    "Rocky.9.LVM.amd64.EFI": {
        "vm": "Rescuezilla.amd64.12gb.EFI",
        "boot_check": "Rocky Linux 9",
    },
    "Fedora.45.BTRFS.amd64.EFI": {
        "vm": "Rescuezilla.amd64.10gb.EFI",
        "boot_check": "Fedora Linux 45",
    },
    "CentOS.MBR.amd64.BIOS": {
        "vm": "Rescuezilla.amd64.16gb.BIOS",
        "boot_check": "CentOS Linux 8",
    },
    "Windows.10.MBR.amd64.BIOS": {
        "vm": "Rescuezilla.amd64.2tb.Primary.BIOS",
        "boot_check": "Windows 10",
    },
    "Ubuntu.Windows.Dualboot.MBR.amd64.BIOS": {
        "vm": "Rescuezilla.amd64.2tb.Secondary.BIOS",
        "boot_check": "Ubuntu 20.04",
    },
}

# Cross-architecture guests: every guest above also exists as "<guest>.via.<other arch>". Its disk is backed up and
# restored by the other architecture's Rescuezilla ISO, booted on a VM of that architecture with the same drive
# ("<vm>.Rescue.<other arch>"), and the restored disk is then booted on the guest's own VM with its EFI variables
# reset, as when a disk restored on one machine is moved to another.
_OTHER_ARCH = {"arm64": "amd64", "amd64": "arm64"}
for _guest_name, _guest in list(GUEST_DICT.items()):
    _machine = MACHINE_DICT[_guest["vm"]]
    _other = _OTHER_ARCH[ARCH_OF_FIRMWARE[_machine["firmware"]]]
    _rescue_vm = _guest["vm"] + ".Rescue." + _other
    MACHINE_DICT[_rescue_vm] = {
        "hd_list": list(_machine["hd_list"]),
        "firmware": _other,
        "ip": "127.61." + _machine["ip"].split(".", 2)[2],
        "smp": 4,
        "memory_mb": 3072,
    }
    GUEST_DICT[_guest_name + ".via." + _other] = dict(_guest, rescue_vm=_rescue_vm)

assert len({m["ip"] for m in MACHINE_DICT.values()}) == len(MACHINE_DICT)
for _guest in GUEST_DICT.values():
    assert len(MACHINE_DICT[_guest["vm"]]["hd_list"]) == 1
    assert MACHINE_DICT[_guest["vm"]]["hd_list"][0] in DEPLOY_DICT


def _run(cmd_list):
    print("Running: " + " ".join(cmd_list))
    return subprocess.run(cmd_list, encoding="utf-8")


def _vm_dir(vm_name):
    return os.path.join(QEMU_VM_FOLDER, vm_name)


def _drive_path(hd_key):
    return os.path.join(QEMU_DRIVE_FOLDER, hd_key + ".qcow2")


def _pid(vm_name):
    try:
        pid = int(Path(_vm_dir(vm_name), "qemu.pid").read_text().strip())
        os.kill(pid, 0)
        return pid
    except (FileNotFoundError, ValueError, ProcessLookupError, PermissionError):
        return None


def _qmp(vm_name, command):
    """Send one QMP command; returns the response dict, or None if the VM's QMP socket is not reachable."""
    path = os.path.join(_vm_dir(vm_name), "qmp.sock")
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(10)
            s.connect(path)
            f = s.makefile("rw")
            f.readline()  # greeting
            for msg in ({"execute": "qmp_capabilities"}, {"execute": command}):
                f.write(json.dumps(msg) + "\n")
                f.flush()
                while True:
                    reply = json.loads(f.readline())
                    if "event" not in reply:
                        break
            return reply
    except (OSError, ValueError):
        return None


def _deploy_base(hd_key):
    """The pre-configured OS image of a drive, and its qemu-img format."""
    name = DEPLOY_DICT[hd_key]
    if name.endswith(".vdi"):
        return os.path.join(QEMU_VDI_FOLDER, name), "vdi"
    return os.path.join(QEMU_DEPLOY_FOLDER, name), "qcow2"


def _virtual_size(path):
    info = subprocess.run(
        ["qemu-img", "info", "--output=json", path],
        capture_output=True,
        encoding="utf-8",
    )
    return json.loads(info.stdout)["virtual-size"] if info.returncode == 0 else None


def create_hd(hd_key):
    Path(QEMU_DRIVE_FOLDER).mkdir(parents=True, exist_ok=True)
    size = str(DRIVE_DICT[hd_key]["size_gigabyte"]) + "G"
    if hd_key in DEPLOY_DICT:
        base_size = _virtual_size(_deploy_base(hd_key)[0])
        if base_size:
            size = str(base_size)
    return (
        _run(
            ["qemu-img", "create", "-q", "-f", "qcow2", _drive_path(hd_key), size]
        ).returncode
        == 0
    )


def initialize_vms(hd_key_list, machine_key_list):
    for path in (
        QEMU_VM_FOLDER,
        QEMU_DRIVE_FOLDER,
        QEMU_DEPLOY_FOLDER,
        QEMU_SHARED_FOLDER,
    ):
        Path(path).mkdir(parents=True, exist_ok=True)
    is_success = True
    for hd_key in hd_key_list:
        if not os.path.exists(_drive_path(hd_key)):
            is_success = create_hd(hd_key) and is_success
    for vm_name in machine_key_list:
        vm_dir = _vm_dir(vm_name)
        Path(vm_dir).mkdir(parents=True, exist_ok=True)
        fw = FIRMWARE[MACHINE_DICT[vm_name]["firmware"]]
        vars_path = os.path.join(vm_dir, "efivars.fd")
        if "vars" in fw and not os.path.exists(vars_path):
            shutil.copyfile(fw["vars"], vars_path)
    return is_success


def reset_nvram(machine_key_list):
    """Replace a VM's EFI variables with the firmware's defaults (no boot entries)."""
    for vm_name in machine_key_list:
        if _pid(vm_name):
            print("Refusing to reset the EFI variables of running VM " + vm_name)
            return False
        Path(_vm_dir(vm_name), "efivars.fd").unlink(missing_ok=True)
    initialize_vms([], machine_key_list)
    return True


def deinitialize_vms(hd_key_list, machine_key_list):
    stop_vms(machine_key_list)
    for vm_name in machine_key_list:
        shutil.rmtree(_vm_dir(vm_name), ignore_errors=True)
    for hd_key in hd_key_list:
        Path(_drive_path(hd_key)).unlink(missing_ok=True)


def reset_hd(hd_key_list):
    for hd_key in hd_key_list:
        Path(_drive_path(hd_key)).unlink(missing_ok=True)
        create_hd(hd_key)


def deploy_hd(hd_key_list):
    is_success = True
    for hd_key in hd_key_list:
        if hd_key not in DEPLOY_DICT:
            print("No pre-configured OS image for drive " + hd_key)
            continue
        base, base_format = _deploy_base(hd_key)
        if not os.path.exists(base):
            print("Missing pre-configured OS image: " + base, file=sys.stderr)
            is_success = False
            continue
        Path(_drive_path(hd_key)).unlink(missing_ok=True)
        rc = _run(
            [
                "qemu-img",
                "create",
                "-q",
                "-f",
                "qcow2",
                "-b",
                base,
                "-F",
                base_format,
                _drive_path(hd_key),
            ]
        ).returncode
        is_success = is_success and rc == 0
    return is_success


def commit_hd(hd_key_list, do_overwrite):
    if not do_overwrite:
        print("Refusing to overwrite the pre-configured OS image(s) without --force")
        return False
    for hd_key in hd_key_list:
        base, base_format = _deploy_base(hd_key)
        if base_format != "qcow2":
            print("Refusing to commit into a VirtualBox VDI: " + base)
            return False
        tmp = base + ".commit.tmp"
        if (
            _run(
                ["qemu-img", "convert", "-O", "qcow2", _drive_path(hd_key), tmp]
            ).returncode
            != 0
        ):
            return False
        os.replace(tmp, base)
        deploy_hd([hd_key])
    return True


def _qemu_command(vm_name):
    machine = MACHINE_DICT[vm_name]
    fw = FIRMWARE[machine["firmware"]]
    arch = ARCH_OF_FIRMWARE[machine["firmware"]]
    vm_dir = _vm_dir(vm_name)
    ip = machine["ip"]
    accel = os.environ.get("QEMU_ACCEL") or (
        "kvm"
        if os.path.exists("/dev/kvm")
        and os.uname().machine == {"arm64": "aarch64", "amd64": "x86_64"}[arch]
        else "tcg,thread=multi"
    )
    # '-cpu max' is the host CPU under KVM and every emulated feature under TCG
    cmd = [fw["binary"], *fw["machine"], "-accel", accel]
    cmd += [
        "-name",
        vm_name,
        "-smp",
        str(machine["smp"]),
        "-m",
        str(machine["memory_mb"]),
        "-smbios",
        "type=1,manufacturer=QEMU,product=QEMU Virtual Machine,serial=" + vm_name,
        "-device",
        "virtio-scsi-pci,id=scsi0",
        "-netdev",
        f"user,id=n0,hostfwd=tcp:{ip}:22-:22,hostfwd=tcp:{ip}:{CHECK_SOCKET}-:{CHECK_SOCKET}",
        "-device",
        machine.get("nic", "virtio-net-pci") + ",netdev=n0",
        "-virtfs",
        f"local,path={QEMU_SHARED_FOLDER},mount_tag=rescuezilla.shared.folder,security_model=passthrough,id=fs0",
        "-device",
        "virtio-rng-pci",
        "-display",
        "none",
        "-serial",
        "file:" + os.path.join(vm_dir, "serial.log"),
        "-qmp",
        "unix:" + os.path.join(vm_dir, "qmp.sock") + ",server=on,wait=off",
        "-pidfile",
        os.path.join(vm_dir, "qemu.pid"),
        "-daemonize",
    ]
    if "code" in fw:
        cmd += [
            "-drive",
            "if=pflash,format=raw,readonly=on,file=" + fw["code"],
            "-drive",
            "if=pflash,format=raw,file=" + os.path.join(vm_dir, "efivars.fd"),
        ]
    for index, hd_key in enumerate(machine["hd_list"]):
        if machine.get("bus", "scsi") == "sata":
            device = f"ide-hd,bus=ide.{index}"
        else:
            device = "scsi-hd"
        cmd += [
            "-drive",
            f"file={_drive_path(hd_key)},if=none,id=hd{index},format=qcow2,cache=unsafe,discard=unmap",
            "-device",
            f"{device},drive=hd{index},bootindex={index + 1}",
        ]
    dvd_file = os.path.join(vm_dir, "dvd")
    if os.path.exists(dvd_file):
        iso = Path(dvd_file).read_text().strip()
        cmd += [
            "-drive",
            f"file={iso},if=none,id=cd0,format=raw,media=cdrom,readonly=on",
            "-device",
            "scsi-cd,drive=cd0,bootindex=0",
        ]
    return cmd


def start_vms(machine_key_list):
    is_success = True
    for vm_name in machine_key_list:
        if _pid(vm_name):
            print(vm_name + " is already running")
            continue
        Path(QEMU_SHARED_FOLDER).mkdir(parents=True, exist_ok=True)
        initialize_vms([], [vm_name])
        is_success = _run(_qemu_command(vm_name)).returncode == 0 and is_success
        # Let the (non-root) host user read the serial console log written by the container's root QEMU
        try:
            os.chmod(os.path.join(_vm_dir(vm_name), "serial.log"), 0o644)
        except OSError:
            pass
    return is_success


def stop_vms(machine_key_list):
    is_success = True
    for vm_name in machine_key_list:
        pid = _pid(vm_name)
        if not pid:
            continue
        print("Sending ACPI shutdown to " + vm_name)
        deadline = time.time() + 180
        next_powerdown = 0
        while _pid(vm_name) and time.time() < deadline:
            # Resend the ACPI shutdown, as an early one can be ignored while the guest is still booting
            if time.time() >= next_powerdown:
                _qmp(vm_name, "system_powerdown")
                next_powerdown = time.time() + 30
            time.sleep(2)
        if _pid(vm_name):
            print("ACPI shutdown timed out, powering off " + vm_name)
            _qmp(vm_name, "quit")
            time.sleep(2)
            if _pid(vm_name):
                os.kill(pid, 9)
        is_success = is_success and _pid(vm_name) is None
    return is_success


def check_vm(vm_name, contains, timeout_seconds=None):
    timeout_seconds = timeout_seconds or int(
        os.environ.get("QEMU_CHECK_TIMEOUT", "900")
    )
    ip = MACHINE_DICT[vm_name]["ip"]
    deadline = time.time() + timeout_seconds
    print(
        f"Waiting up to {timeout_seconds}s for {vm_name} ({ip}:{CHECK_SOCKET}) to report '{contains}'"
    )
    while time.time() < deadline:
        if not _pid(vm_name):
            print("\nNot running: " + vm_name)
            return False
        try:
            with socket.create_connection((ip, CHECK_SOCKET), timeout=5) as s:
                data = bytearray()
                for _ in range(100):
                    try:
                        message = s.recv(100)
                    except socket.timeout:
                        # Some netcat variants (eg, Rocky/Fedora's ncat) send the message but never close the
                        # connection: a pause after data has arrived is the end of the message
                        if data:
                            break
                        raise
                    if not message:
                        break
                    data.extend(message)
            string = data.decode("utf8").strip()
            # QEMU's user-mode network accepts the forwarded connection before the guest listens, and then closes it
            if string:
                print("received data: ", string)
                return contains in string
        except OSError:
            pass
        time.sleep(5)
    print("Timed out waiting for " + vm_name)
    return False


def insertdvd_vm(vm_name, path_to_dvd):
    Path(_vm_dir(vm_name)).mkdir(parents=True, exist_ok=True)
    Path(_vm_dir(vm_name), "dvd").write_text(os.path.abspath(path_to_dvd) + "\n")
    print(f"DVD {path_to_dvd} will be attached to {vm_name} at its next start")
    return True


def removedvd_vm(vm_name):
    Path(_vm_dir(vm_name), "dvd").unlink(missing_ok=True)
    return True


def handle_command(args):
    args_dict = vars(args)
    vm_arg = args_dict.get("vm", [])
    hd_arg = args_dict.get("hd", [])
    machine_key_list = list(MACHINE_DICT.keys()) if vm_arg == "all" else list(vm_arg)
    if hd_arg == "all":
        hd_set = []
        for vm_key in machine_key_list:
            hd_set += [h for h in MACHINE_DICT[vm_key]["hd_list"] if h not in hd_set]
        hd_key_list = hd_set
    else:
        hd_key_list = list(hd_arg)
    for vm_key in machine_key_list:
        if vm_key not in MACHINE_DICT:
            print("Unknown QEMU VM: " + vm_key, file=sys.stderr)
            sys.exit(1)

    command = args.command
    ok = True
    if command == "init":
        ok = initialize_vms(hd_key_list, machine_key_list)
    elif command == "deinit":
        deinitialize_vms(hd_key_list, machine_key_list)
    elif command == "listvm":
        for vm_key in machine_key_list:
            print(vm_key)
    elif command == "listhd":
        for hd_key in hd_key_list:
            print(hd_key)
    elif command == "listip":
        for vm_key in machine_key_list:
            print(MACHINE_DICT[vm_key]["ip"])
    elif command == "listguest":
        for guest_key in GUEST_DICT:
            print(guest_key)
    elif command == "guest":
        if args.name not in GUEST_DICT:
            print("Unknown guest: " + args.name, file=sys.stderr)
            print("Known guests: " + ", ".join(GUEST_DICT), file=sys.stderr)
            sys.exit(1)
        guest = GUEST_DICT[args.name]
        print(
            guest.get(args.field, guest["vm"])
            if args.field == "rescue_vm"
            else guest[args.field]
        )
    elif command == "reset":
        reset_hd(hd_key_list)
    elif command == "deploy":
        ok = deploy_hd(hd_key_list)
    elif command in ("attachhd", "detachhd"):
        print(
            f"'{command}' is not needed with QEMU (the DVD has boot priority); ignoring"
        )
    elif command == "commit":
        ok = commit_hd(hd_key_list, args.force)
    elif command == "resetnvram":
        ok = reset_nvram(machine_key_list)
    elif command == "start":
        ok = start_vms(machine_key_list)
    elif command == "stop":
        ok = stop_vms(machine_key_list)
    elif command == "check":
        ok = all([check_vm(vm, args.contains) for vm in machine_key_list])
    elif command == "ping":
        ok = all([check_vm(vm, "") for vm in machine_key_list])
    elif command == "insertdvd":
        ok = all([insertdvd_vm(vm, args.path_to_dvd) for vm in machine_key_list])
    elif command == "removedvd":
        ok = all([removedvd_vm(vm) for vm in machine_key_list])
    else:
        print("Command not supported by the QEMU backend: " + command, file=sys.stderr)
        ok = False
    sys.exit(0 if ok else 1)
