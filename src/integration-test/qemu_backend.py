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
        "machine": ["-M", "q35"],
    },
}

DRIVE_DICT = {
    "arm64.8gb": {"size_gigabyte": 8},
    "arm64.12gb": {"size_gigabyte": 12},
    "arm64.10gb": {"size_gigabyte": 10},
}

MACHINE_DICT = {
    "Rescuezilla.arm64.8gb.EFI": {
        "hd_list": ["arm64.8gb"],
        "arch": "arm64",
        "ip": "127.60.0.120",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.12gb.EFI": {
        "hd_list": ["arm64.12gb"],
        "arch": "arm64",
        "ip": "127.60.0.121",
        "smp": 4,
        "memory_mb": 3072,
    },
    "Rescuezilla.arm64.10gb.EFI": {
        "hd_list": ["arm64.10gb"],
        "arch": "arm64",
        "ip": "127.60.0.122",
        "smp": 4,
        "memory_mb": 3072,
    },
}

# Pre-configured OS images in QEMU_DEPLOY_FOLDER (see qemu/prepare-cloud-image-guest.sh)
DEPLOY_DICT = {
    "arm64.8gb": "arm64.8gb.Ubuntu.2404.EFI.qcow2",
    # Rocky Linux 9 GenericCloud-LVM: GPT, ESP + /boot (xfs) + LVM volume group with an xfs root
    "arm64.12gb": "arm64.12gb.Rocky.9.LVM.EFI.qcow2",
    # Fedora 45 Cloud Base Generic: GPT, ESP + /boot + btrfs (with subvolumes)
    "arm64.10gb": "arm64.10gb.Fedora.45.BTRFS.EFI.qcow2",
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
}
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


def create_hd(hd_key):
    Path(QEMU_DRIVE_FOLDER).mkdir(parents=True, exist_ok=True)
    size = str(DRIVE_DICT[hd_key]["size_gigabyte"]) + "G"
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
        arch = MACHINE_DICT[vm_name]["arch"]
        vars_path = os.path.join(vm_dir, "efivars.fd")
        if not os.path.exists(vars_path):
            shutil.copyfile(FIRMWARE[arch]["vars"], vars_path)
    return is_success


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
        base = os.path.join(QEMU_DEPLOY_FOLDER, DEPLOY_DICT[hd_key])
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
                "qcow2",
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
        base = os.path.join(QEMU_DEPLOY_FOLDER, DEPLOY_DICT[hd_key])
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
    arch = machine["arch"]
    fw = FIRMWARE[arch]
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
        "-drive",
        "if=pflash,format=raw,readonly=on,file=" + fw["code"],
        "-drive",
        "if=pflash,format=raw,file=" + os.path.join(vm_dir, "efivars.fd"),
        "-device",
        "virtio-scsi-pci,id=scsi0",
        "-netdev",
        f"user,id=n0,hostfwd=tcp:{ip}:22-:22,hostfwd=tcp:{ip}:{CHECK_SOCKET}-:{CHECK_SOCKET}",
        "-device",
        "virtio-net-pci,netdev=n0",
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
    for index, hd_key in enumerate(machine["hd_list"]):
        cmd += [
            "-drive",
            f"file={_drive_path(hd_key)},if=none,id=hd{index},format=qcow2,cache=unsafe,discard=unmap",
            "-device",
            f"scsi-hd,drive=hd{index},bootindex={index + 1}",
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
        print(GUEST_DICT[args.name][args.field])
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
