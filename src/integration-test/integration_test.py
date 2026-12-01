#!/usr/bin/python3
# ----------------------------------------------------------------------
#   Rescuezilla Integration Test Suite
#   For an introduction, see src/integration-test/README.md
# ----------------------------------------------------------------------
#   Copyright (C) 2021 Patrick Rouleau <pfrouleau@gmail.com>
#   Copyright (C) 2021-2025 Rescuezilla.com <rescuezilla@gmail.com>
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
import os
import shutil
import socket
import subprocess
import argparse
import sys
from pathlib import Path
from time import sleep

from constants import (
    DRIVE_DICT,
    MACHINE_DICT,
    VIRTUAL_BOX_FOLDER,
    DEPLOY_DICT,
    VIRTUAL_BOX_HOSTONLYIFS,
    CHECK_SOCKET,
    HOST_SHARED_FOLDER,
    VIRTUAL_BOX_VM_GROUP,
    VIRTUAL_BOX_VM_GROUP_FOLDER,
    VIRTUAL_BOX_VM_DESCRIPTION,
    GUEST_DICT,
)


def run_command(command, **kwargs):
    print("Running: " + " ".join(map(str, command)))
    process = subprocess.run(command, stderr=subprocess.STDOUT, **kwargs)
    # Flush buffer to prevent stderr errors from confusingly being printed very separate from the command being run.
    sys.stdout.flush()
    sys.stderr.flush()
    print(f"Exit code: {process.returncode}")
    return process


def kill_orphaned_dhcp_server():
    # VBoxSVC launches a VBoxNetDHCP process for the host-only interface. If VBoxSVC loses track of it (eg, the
    # GitHub Actions runner killing a timed-out step's process tree), 'dhcpserver remove' no longer stops it, and one
    # leaked process accumulates on the build server per run. Kill any process still serving the interface.
    print("Killing any leftover DHCP server process on: " + VIRTUAL_BOX_HOSTONLYIFS)
    # Ignore return code as it's OK if there's no such process
    run_command(
        [
            "pkill",
            "--full",
            "--exact",
            "^/usr/lib/virtualbox/VBoxNetDHCP --comment HostInterfaceNetworking-"
            + VIRTUAL_BOX_HOSTONLYIFS
            + " .*",
        ],
        encoding="utf-8",
    )


def perform_vdi_sync(src, dst):
    """
    Attempt to sync VDI files using blocksync-fast first, because if the files are almost the same, it will be much
    faster. Falls back to rsync if blocksync-fast is not available, or if it fails.

    Returns True if successful, False otherwise.
    """
    print(f"Attempting to sync {src} to {dst}")

    # Try blocksync-fast if it's available.
    process = run_command(["which", "blocksync-fast"])
    if process.returncode == 0:
        process = run_command(["blocksync-fast", "--src", src, "--dst", dst, "--force"])
        if process.returncode == 0:
            return True
        print(
            "blocksync-fast failed to sync "
            + src
            + " to "
            + dst
            + ", falling back to rsync"
        )
    process = run_command(["rsync", "-aP", src, dst])
    if process.returncode == 0:
        return True
    print("Failed to sync " + src + " to " + dst)
    return False


# Create VMs
def initialize_vms(hd_key_list, machine_key_list):
    if not os.path.isdir(HOST_SHARED_FOLDER):
        print("Cannot find: " + HOST_SHARED_FOLDER)
        print("First create it with: sudo mkdir " + HOST_SHARED_FOLDER)
        exit()

    kill_orphaned_dhcp_server()

    print("Removing host-only interface: " + VIRTUAL_BOX_HOSTONLYIFS)
    remove_hostonlyif_cmd_list = [
        "VBoxManage",
        "hostonlyif",
        "remove",
        VIRTUAL_BOX_HOSTONLYIFS,
    ]
    # Ignore return code as it's OK if interface doesn't exist and therefore removal fails
    run_command(remove_hostonlyif_cmd_list, encoding="utf-8")

    print(
        "Add new host-only interface, which will automatically populate lowest free interface, ie "
        + VIRTUAL_BOX_HOSTONLYIFS
    )
    hostonlyif_create_cmd_list = ["VBoxManage", "hostonlyif", "create"]
    process = run_command(hostonlyif_create_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    print("Set IP address on VirtualBox DHCP server" + VIRTUAL_BOX_HOSTONLYIFS)
    hostonlyif_create_cmd_list = [
        "VBoxManage",
        "hostonlyif",
        "ipconfig",
        VIRTUAL_BOX_HOSTONLYIFS,
        "--ip",
        "192.168.60.1",
        "--netmask",
        "255.255.255.0",
    ]
    process = run_command(hostonlyif_create_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    print("Add dhcp server on interface: " + VIRTUAL_BOX_HOSTONLYIFS)
    add_dhcp_server_cmd_list = [
        "VBoxManage",
        "dhcpserver",
        "add",
        "--interface",
        VIRTUAL_BOX_HOSTONLYIFS,
        "--server-ip",
        "192.168.60.1",
        "--netmask",
        "255.255.255.0",
        "--lower-ip",
        "192.168.60.2",
        "--upper-ip",
        "192.168.60.200",
        "--enable",
    ]
    process = run_command(add_dhcp_server_cmd_list, encoding="utf-8")
    # Ignore returncode 2, because 'already exists' upon adding DHCP server is ok
    if process.returncode != 0 and process.returncode != 2:
        return False

    for hd_prefix in hd_key_list:
        # Create HDs and return if failed
        if not create_hd(hd_prefix, DRIVE_DICT[hd_prefix]["size_gigabyte"]):
            return False

    for vm_name in machine_key_list:
        is_success = create_vm(vm_name, hd_key_list)
        if not is_success:
            return False
    return True


def detach_hds(vm_name, hd_to_detach, replace_with="none"):
    sata_port = 0
    if len(hd_to_detach) == 0:
        hd_to_detach = MACHINE_DICT[vm_name]["hd_list"]
    for hd_prefix in MACHINE_DICT[vm_name]["hd_list"]:
        if hd_prefix in hd_to_detach:
            print(" Detaching " + hd_prefix + ".vdi")
            # Detach drive by inserting 'none' device
            detach_storage_cmd_list = [
                "VBoxManage",
                "storageattach",
                vm_name,
                "--storagectl",
                "SATA Controller",
                "--port",
                str(sata_port),
                "--device",
                "0",
                "--hotpluggable",
                "on",
                "--type",
                "hdd",
                "--medium",
                replace_with,
            ]
            run_command(detach_storage_cmd_list, encoding="utf-8")
            sata_port += 1
            # Remove
            # remove_hdd_cmd_list = ["VBoxManage", "storagectl", vm_name, "--name", hd_prefix + ".vdi", "--remove"]
            # run_command(remove_hdd_cmd_list, encoding='utf-8')
        else:
            sata_port += 1
            continue


def get_vm_uuids(vm_name):
    """Returns the UUIDs of all registered VirtualBox VMs with the given name (there may be more than one)."""
    process = subprocess.run(
        ["VBoxManage", "list", "vms"], capture_output=True, encoding="utf-8"
    )
    uuids = []
    # Each line has the format: "VM name" {uuid}
    for line in process.stdout.splitlines():
        name, _, uuid = line.rpartition(" ")
        if name == '"' + vm_name + '"':
            uuids.append(uuid.strip("{}"))
    return uuids


def remove_orphaned_vm_folder(vm_name) -> bool:
    """Deletes the settings folder of one of the test suite's own VMs, when the VM is no longer registered.

    Deletion is deliberately conservative. The folder is only deleted if every check below passes, otherwise it's left
    alone and the reason is printed. Returns True only if the folder was deleted.
    """
    # Only ever consider the test suite's own VMs, with a name that can't be used to escape the group folder.
    if vm_name not in MACHINE_DICT.keys():
        print("Not removing folder for " + vm_name + ": not a test suite VM")
        return False
    if vm_name in ("", ".", "..") or "/" in vm_name or "\0" in vm_name:
        print("Not removing folder for " + vm_name + ": unsafe VM name")
        return False

    group_folder = os.path.realpath(VIRTUAL_BOX_VM_GROUP_FOLDER)
    vm_folder = os.path.join(VIRTUAL_BOX_VM_GROUP_FOLDER, vm_name)
    if not os.path.lexists(vm_folder):
        return False
    # The folder must be a real directory (not a symlink) located directly within the group folder.
    if os.path.islink(vm_folder) or not os.path.isdir(vm_folder):
        print("Not removing " + vm_folder + ": not a regular directory")
        return False
    if os.path.dirname(os.path.realpath(vm_folder)) != group_folder:
        print("Not removing " + vm_folder + ": not directly within " + group_folder)
        return False

    # Never delete the folder of a VM that's still registered with VirtualBox.
    if len(get_vm_uuids(vm_name)) > 0:
        print("Not removing " + vm_folder + ": VM is still registered with VirtualBox")
        return False

    # The settings file must exist and have been written by this script, as confirmed by the VM's description.
    vbox_file = os.path.join(vm_folder, vm_name + ".vbox")
    if os.path.islink(vbox_file) or not os.path.isfile(vbox_file):
        print("Not removing " + vm_folder + ": missing settings file " + vbox_file)
        return False
    with open(vbox_file, encoding="utf-8", errors="replace") as f:
        if VIRTUAL_BOX_VM_DESCRIPTION not in f.read():
            print(
                "Not removing "
                + vm_folder
                + ": settings file wasn't created by the integration test suite"
            )
            return False

    # The folder must only contain files VirtualBox itself creates for a VM (notably, no disk images or snapshots).
    allowed_files = {
        vm_name + ".vbox",
        vm_name + ".vbox-prev",
        vm_name + ".vbox-tmp",
        vm_name + ".nvram",
    }
    for entry in os.scandir(vm_folder):
        if entry.is_symlink():
            print("Not removing " + vm_folder + ": contains symlink " + entry.path)
            return False
        if entry.is_file() and entry.name in allowed_files:
            continue
        if entry.is_dir() and entry.name == "Logs":
            for log_entry in os.scandir(entry.path):
                if (
                    log_entry.is_symlink()
                    or not log_entry.is_file()
                    or not log_entry.name.startswith("VBox")
                ):
                    print(
                        "Not removing "
                        + vm_folder
                        + ": unexpected entry in Logs "
                        + log_entry.path
                    )
                    return False
            continue
        print("Not removing " + vm_folder + ": unexpected entry " + entry.path)
        return False

    print("Removing leftover settings folder of unregistered VM: " + vm_folder)
    shutil.rmtree(vm_folder)
    return True


def deinitialize_vms(hd_key_list, machine_key_list):
    print(
        "Remove DHCP server associated with host-only interface "
        + VIRTUAL_BOX_HOSTONLYIFS
    )
    remove_dhcpserver_cmd_list = [
        "VBoxManage",
        "dhcpserver",
        "remove",
        "--interface",
        VIRTUAL_BOX_HOSTONLYIFS,
    ]
    run_command(remove_dhcpserver_cmd_list, encoding="utf-8")
    kill_orphaned_dhcp_server()

    print("Remove host-only interface: " + VIRTUAL_BOX_HOSTONLYIFS)
    remove_hostonlyif_cmd_list = [
        "VBoxManage",
        "hostonlyif",
        "remove",
        VIRTUAL_BOX_HOSTONLYIFS,
    ]
    run_command(remove_hostonlyif_cmd_list, encoding="utf-8")

    for vm_name in machine_key_list:
        print("Removing " + vm_name)
        detach_hds(vm_name, hd_key_list)

        # Delete VM. Unregister by UUID, as there may be multiple VMs registered with the same name (eg, leftovers from
        # a failed init run), in which case unregistering by name only removes one of them.
        for vm_uuid in get_vm_uuids(vm_name):
            # Unregistering fails for a running VM, so power off first (ignoring errors if already powered off)
            run_command(
                ["VBoxManage", "controlvm", vm_uuid, "poweroff"], encoding="utf-8"
            )
            delete_vm_cmd_list = ["VBoxManage", "unregistervm", vm_uuid, "--delete"]
            run_command(delete_vm_cmd_list, encoding="utf-8")

        # A VM's settings folder can outlive its registration (eg, a failed init run), which 'unregistervm' above can't
        # find. A leftover folder causes the next init's 'createvm' to fail with VERR_ALREADY_EXISTS.
        remove_orphaned_vm_folder(vm_name)

        for hd_prefix in MACHINE_DICT[vm_name]["hd_list"]:
            if hd_prefix not in hd_key_list:
                continue
            # Attempt to delete drive if it's not attached to any other VMs
            delete_hdd_cmd_list = [
                "VBoxManage",
                "closemedium",
                "disk",
                hd_prefix + ".vdi",
                "--delete",
            ]
            run_command(delete_hdd_cmd_list, encoding="utf-8")

            original_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".vdi")
            zeroed_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".zeroed.vdi")
            if (not os.path.isfile(original_hd)) and os.path.isfile(zeroed_hd):
                print("Removing " + zeroed_hd)
                os.remove(zeroed_hd)


def deploy_hd(hd_prefix_list) -> bool:
    for hd_prefix in hd_prefix_list:
        if hd_prefix in DEPLOY_DICT.keys():
            original_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".vdi")
            deploy_hd = os.path.join(DEPLOY_DICT["deploy_repo"], DEPLOY_DICT[hd_prefix])

            if not os.path.isfile(deploy_hd):
                print("Could not find " + deploy_hd)
                return False
            else:
                # Copy in hard drive
                print(
                    "Copying "
                    + deploy_hd
                    + " to "
                    + original_hd
                    + ". This may take some time..."
                )
                if not perform_vdi_sync(deploy_hd, original_hd):
                    return False

            # Update VirtualBox UUID of newly copied in hard drive
            set_uuid_cmd_list = [
                "VBoxManage",
                "internalcommands",
                "sethduuid",
                original_hd,
                DRIVE_DICT[hd_prefix]["uuid"],
            ]
            process = run_command(set_uuid_cmd_list, encoding="utf-8")
            if process.returncode != 0:
                return False
    return True


def reset_hd(hd_prefix_list):
    for hd_prefix in hd_prefix_list:
        original_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".vdi")
        zeroed_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".zeroed.vdi")
        if not os.path.exists(zeroed_hd):
            print("Does not exist " + zeroed_hd, file=sys.stderr)
        else:
            print("Restoring " + zeroed_hd + " to " + original_hd)
            shutil.copyfile(zeroed_hd, original_hd)


def commit_hd(hd_prefix_list, do_overwrite):
    if not do_overwrite:
        print(
            "Warning: committing means overwriting the saved images in "
            + DEPLOY_DICT["deploy_repo"]
            + " with the files in "
            + VIRTUAL_BOX_FOLDER
        )
        print(
            "This is a potentially a dangerous operation as the files in "
            + VIRTUAL_BOX_FOLDER
            + " may be empty.)"
        )
        print("Provide --force to confirm that you want to overwrite.")

    for hd_prefix in hd_prefix_list:
        if hd_prefix in DEPLOY_DICT.keys():
            deploy_hd = os.path.join(DEPLOY_DICT["deploy_repo"], DEPLOY_DICT[hd_prefix])
            original_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".vdi")
            if not os.path.exists(original_hd):
                print("Does not exist " + original_hd, file=sys.stderr)
            else:
                print(
                    "Copying "
                    + original_hd
                    + " to "
                    + deploy_hd
                    + ". This may take a while..."
                )
                if do_overwrite:
                    perform_vdi_sync(original_hd, deploy_hd)
                else:
                    print("  Skipping because --force not provided.")


def create_hd(hd_prefix, size_gigabyte) -> bool:
    size_byte = size_gigabyte * 1024 * 1024 * 1024
    original_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".vdi")
    zeroed_hd = os.path.join(VIRTUAL_BOX_FOLDER, hd_prefix + ".zeroed.vdi")
    if os.path.isfile(original_hd):
        print("File exists: " + original_hd)
    else:
        print("Creating drive " + original_hd)
        create_hd_cmd_list = [
            "VBoxManage",
            "createhd",
            "--filename",
            hd_prefix + ".vdi",
            "--sizebyte",
            str(size_byte),
            "--format",
            "VDI",
        ]
        create_hd_process = run_command(create_hd_cmd_list, encoding="utf-8")
        if create_hd_process.returncode != 0:
            return False

        print(
            "Removing "
            + original_hd
            + " from VirtualBox media registry so UUID can be changed"
        )
        closemedium_cmd_list = ["VBoxManage", "closemedium", "disk", hd_prefix + ".vdi"]
        closemedium_process = run_command(closemedium_cmd_list, encoding="utf-8")
        if closemedium_process.returncode != 0:
            return False

        # Update VirtualBox UUID of newly copied in hard drive
        set_uuid_cmd_list = [
            "VBoxManage",
            "internalcommands",
            "sethduuid",
            original_hd,
            DRIVE_DICT[hd_prefix]["uuid"],
        ]
        sethduuid_process = run_command(set_uuid_cmd_list, encoding="utf-8")
        if sethduuid_process.returncode != 0:
            return False
        print("Backup of " + original_hd + " to " + zeroed_hd)
        shutil.copyfile(original_hd, zeroed_hd)
    return True


def attach_hds(vm_name, hd_to_attach) -> bool:
    sata_port = 0
    if len(hd_to_attach) == 0:
        hd_to_attach = MACHINE_DICT[vm_name]["hd_list"]
    for hd_prefix in MACHINE_DICT[vm_name]["hd_list"]:
        if hd_prefix in hd_to_attach:
            attach_storage_cmd_list = [
                "VBoxManage",
                "storageattach",
                vm_name,
                "--storagectl",
                "SATA Controller",
                "--port",
                str(sata_port),
                "--device",
                "0",
                "--hotpluggable",
                "on",
                "--type",
                "hdd",
                "--medium",
                hd_prefix + ".vdi",
            ]
            process = run_command(attach_storage_cmd_list, encoding="utf-8")
            if process.returncode != 0:
                return False

        sata_port += 1
    return True


def create_vm(vm_name, hd_to_attach) -> bool:
    print("Creating virtual machine " + vm_name)
    create_vm_cmd_list = [
        "VBoxManage",
        "createvm",
        "--name",
        vm_name,
        "--ostype",
        "Windows10_64",
        # Create the VM directly within the group (and therefore its folder). Previously the VM was created at the top
        # level then moved into the group with `modifyvm --groups`, but if the move failed (eg, VERR_ALREADY_EXISTS
        # due to a leftover folder) the VM remained registered at the top level outside the group, and accumulated
        # duplicate same-named VMs over repeated init runs.
        "--groups",
        "/" + VIRTUAL_BOX_VM_GROUP,
        "--register",
    ]
    process = run_command(create_vm_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        print(
            "ERROR: Failed to create virtual machine "
            + vm_name
            + ". If the error above is VERR_ALREADY_EXISTS, a leftover settings folder from a previous run likely"
            " exists in "
            + VIRTUAL_BOX_VM_GROUP_FOLDER
            + " (running 'deinit' removes it). Not creating any further VMs."
        )
        return False

    # Set memory and network
    memory_network_cmd_list = [
        "VBoxManage",
        "modifyvm",
        vm_name,
        "--ioapic",
        "on",
        # Configure with 3 virtual CPUs, as the self-hosted CI system has four physical CPUs
        # Increasing from 1 CPU appears to offer a substantial speedup to the compression operation
        # but note only some operations within Rescuezilla are multi-threaded (largely decompression)
        # TODO: Revisit this, especially when balanced with GitHub Actions job-level parallelism
        "--cpus",
        "3",
        "--memory",
        "2048",
        "--vram",
        "128",
        "--nic1",
        "nat",
        "--description",
        VIRTUAL_BOX_VM_DESCRIPTION,
    ]
    process = run_command(memory_network_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Add DVD drive
    add_ide_cmd_list = [
        "VBoxManage",
        "storagectl",
        vm_name,
        "--name",
        "IDE Controller",
        "--add",
        "ide",
        "--controller",
        "PIIX4",
    ]
    process = run_command(add_ide_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False
    add_dvd_drive_cmd_list = [
        "VBoxManage",
        "storageattach",
        vm_name,
        "--storagectl",
        "IDE Controller",
        "--port",
        "1",
        "--device",
        "0",
        "--type",
        "dvddrive",
        "--medium",
        "emptydrive",
    ]
    process = run_command(add_dvd_drive_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Add SATA drives
    sata_controller_cmd_list = [
        "VBoxManage",
        "storagectl",
        vm_name,
        "--name",
        "SATA Controller",
        "--add",
        "sata",
        "--controller",
        "IntelAhci",
    ]
    process = run_command(sata_controller_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    if not attach_hds(vm_name, hd_to_attach):
        return False

    # Set firmware
    boot_order_cmd_list = [
        "VBoxManage",
        "modifyvm",
        vm_name,
        "--firmware",
        MACHINE_DICT[vm_name]["firmware"],
    ]
    process = run_command(boot_order_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Configure boot order
    boot_order_cmd_list = [
        "VBoxManage",
        "modifyvm",
        vm_name,
        "--boot1",
        "dvd",
        "--boot2",
        "disk",
        "--boot3",
        "none",
        "--boot4",
        "none",
    ]
    process = run_command(boot_order_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Configure a VirtualBox Shared Folder so the VM can read/write to the host machine
    # To mount, within the VM run: mkdir shared; mount -t vboxsf shared shared
    shared_folder_cmd_list = [
        "VBoxManage",
        "sharedfolder",
        "add",
        vm_name,
        "--name",
        "rescuezilla.shared.folder",
        "--hostpath",
        HOST_SHARED_FOLDER,
        "--automount",
    ]
    process = run_command(shared_folder_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Disable VM audio to stop a weird PulseAudio static issue on testing host Linux environment
    disable_audio_cmd_list = [
        "VBoxManage",
        "modifyvm",
        vm_name,
        "--audio-driver",
        "none",
    ]
    process = run_command(disable_audio_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    # Configure first network interface to use host-only adapter
    print(
        "Configure first network interface to use host-only NIC: "
        + VIRTUAL_BOX_HOSTONLYIFS
    )
    hostonly_nic_cmd_list = [
        "VBoxManage",
        "modifyvm",
        vm_name,
        "--nic1",
        "hostonly",
        "--hostonlyadapter1",
        VIRTUAL_BOX_HOSTONLYIFS,
    ]
    process = run_command(hostonly_nic_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False

    print(
        "Configure DHCP server on "
        + VIRTUAL_BOX_HOSTONLYIFS
        + " with a static lease (reserved IP address) of "
        + MACHINE_DICT[vm_name]["ip"]
        + " associated with the MAC address of the first "
        "interface of the VM."
    )
    reserve_ip_address_cmd_list = [
        "VBoxManage",
        "dhcpserver",
        "modify",
        "--interface",
        VIRTUAL_BOX_HOSTONLYIFS,
        "--vm",
        vm_name,
        "--nic",
        "1",
        "--fixed-address",
        MACHINE_DICT[vm_name]["ip"],
    ]
    process = run_command(reserve_ip_address_cmd_list, encoding="utf-8")
    if process.returncode != 0:
        return False
    return True


def start_vms(machine_key_list) -> bool:
    all_success = True
    for vm_name in machine_key_list:
        print("Run " + vm_name)
        run_vm_cmd_list = ["VBoxManage", "startvm", vm_name, "--type", "headless"]
        process = run_command(run_vm_cmd_list, encoding="utf-8")
        if process.returncode != 0:
            all_success = False
    return all_success


def _is_shutdown_aborted(vm_name):
    showinfo_vm_cmd_list = ["VBoxManage", "showvminfo", vm_name, "--machinereadable"]
    process = subprocess.run(
        showinfo_vm_cmd_list, encoding="utf-8", capture_output=True
    )
    return (
        'VMState="poweroff"' in process.stdout
        or 'VMState="aborted"' in process.stdout
        or process.returncode != 0
    )


def stop_vms(machine_key_list) -> bool:
    all_success = True
    for vm_name in machine_key_list:
        print("Sending ACPI shutdown " + vm_name)
        shutdown_vm_cmd_list = ["VBoxManage", "controlvm", vm_name, "acpipowerbutton"]
        run_command(shutdown_vm_cmd_list, encoding="utf-8")
        has_shutdown = False
        # Number of 1 second ticks waiting for the ACPI shutdown to take effect before hard poweroff.
        timeout_ticks = 180
        # Windows ignores the ACPI power button until it has finished booting, which can be long after its query
        # server responds to 'check' (as that's a service started early during boot). So repeat the power button
        # press periodically rather than hard powering off a VM that only missed a press sent too early. The
        # interval is long enough to avoid being interpreted as rapid repeated presses.
        resend_interval_ticks = 15
        print(
            "Waiting for ACPI shutdown to complete. Will forcing VM to power off in: ",
            end="",
        )
        sys.stdout.flush()
        elapsed_ticks = 0
        while timeout_ticks > 0:
            print(str(timeout_ticks) + " ", end="")
            sys.stdout.flush()
            if _is_shutdown_aborted(vm_name):
                has_shutdown = True
                break
            else:
                timeout_ticks = timeout_ticks - 1
                elapsed_ticks = elapsed_ticks + 1
                sleep(1)
                if elapsed_ticks % resend_interval_ticks == 0 and timeout_ticks > 0:
                    print("(resending ACPI shutdown) ", end="")
                    sys.stdout.flush()
                    subprocess.run(
                        shutdown_vm_cmd_list,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
        print()
        if not has_shutdown:
            print("\nSending poweroff to " + vm_name + "\n")
            poweroff_vm_cmd_list = ["VBoxManage", "controlvm", vm_name, "poweroff"]
            process = run_command(poweroff_vm_cmd_list, encoding="utf-8")
            if process.returncode != 0:
                all_success = False
    print()
    return all_success


def check_vm(vm_name, contains):
    timeout_ticks = 60
    print("Waiting for VM to confirm successful boot: ", end="")
    while timeout_ticks > 0:
        print(str(timeout_ticks) + " ", end="")
        if _is_shutdown_aborted(vm_name):
            print("\nNot running: " + vm_name)
            return False
        else:
            try:
                print(
                    "\nConnecting to: " + vm_name + " on " + MACHINE_DICT[vm_name]["ip"]
                )
                s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                s.settimeout(5)
                s.connect((MACHINE_DICT[vm_name]["ip"], CHECK_SOCKET))
                print("Connected: ", s)

                # Read from socket until EOF
                data = bytearray()
                # Read a max of 100 times, just to bound things
                num_recv_ticks = 100
                while num_recv_ticks > 0:
                    message = s.recv(100)
                    if not message:
                        break
                    data.extend(message)
                    num_recv_ticks = num_recv_ticks - 1
                s.close()
                string = data.decode("utf8").strip()

                print("received data: ", string)
                if contains in string:
                    print("Found " + contains + " within received data " + string)
                    return True
                else:
                    print(
                        "Did not find " + contains + " within received data " + string
                    )
                    return False
            except (ConnectionRefusedError, OSError, TimeoutError):
                print("Unable to connect.")
        timeout_ticks = timeout_ticks - 1
        sleep(1)
    return False


def ping_vm(vm_name):
    timeout_ticks = 60
    print("Waiting for VM to reply to ping: ", end="")
    while timeout_ticks > 0:
        print(str(timeout_ticks) + " ", end="")
        if _is_shutdown_aborted(vm_name):
            print("\nNot running: " + vm_name)
            return False
        else:
            print("\nPinging: " + vm_name + " on " + MACHINE_DICT[vm_name]["ip"])
            response = os.system(
                "ping -c 1 -w2 " + MACHINE_DICT[vm_name]["ip"] + " > /dev/null 2>&1"
            )
            # and then check the response...
            if response == 0:
                print("Successfully pinged!")
                return True
        timeout_ticks = timeout_ticks - 1
        sleep(1)
    return False


def insertdvd_vm(vm_name, path_to_dvd):
    abs_path_to_dvd = os.path.abspath(path_to_dvd)
    print("Inserting DVD " + abs_path_to_dvd + " into " + vm_name)
    insert_dvd_cmd_list = [
        "VBoxManage",
        "storageattach",
        vm_name,
        "--storagectl",
        "IDE Controller",
        "--port",
        "1",
        "--device",
        "0",
        "--type",
        "dvddrive",
        "--medium",
        abs_path_to_dvd,
    ]
    process = run_command(insert_dvd_cmd_list, encoding="utf-8")
    return process.returncode == 0


def removedvd_vm(vm_name):
    print("Removing DVD from " + vm_name)
    insert_dvd_cmd_list = [
        "VBoxManage",
        "storageattach",
        vm_name,
        "--storagectl",
        "IDE Controller",
        "--port",
        "1",
        "--device",
        "0",
        "--type",
        "dvddrive",
        "--medium",
        "emptydrive",
    ]
    process = run_command(insert_dvd_cmd_list, encoding="utf-8")
    return process.returncode == 0


def _exit(is_success):
    if is_success:
        exit(0)
    else:
        exit(1)


def handle_command(args):
    args_dict = vars(args)
    if "vm" not in args_dict.keys():
        args.vm = []
    if "hd" not in args_dict.keys():
        args.hd = []

    if args.vm == "all":
        # If no list of VMs is specified, simply consider all VMs
        machine_key_list = MACHINE_DICT.keys()
        if args.hd == "all":
            # If no list of HDs is specified, simply consider all HDs associated with all VMs
            hd_key_list = DRIVE_DICT.keys()
        else:
            # Otherwise consider the specific HDs given
            hd_key_list = args.hd
    else:
        machine_key_list = args.vm
        if args.hd == "all":
            # If a list of VMs has been specified, carefully gather all hard drives associated with those machines
            hd_set = set()
            for vm_key in machine_key_list:
                for hd_key in MACHINE_DICT[vm_key]["hd_list"]:
                    hd_set.add(hd_key)
            hd_key_list = list(hd_set)
        else:
            hd_key_list = args.hd

    if args.command == "init":
        is_success = initialize_vms(hd_key_list, machine_key_list)
        _exit(is_success)
    elif args.command == "listvm":
        for vm_key in machine_key_list:
            if set(MACHINE_DICT[vm_key]["hd_list"]).intersection(set(hd_key_list)):
                print(vm_key)
    elif args.command == "listhd":
        hd_set = set()
        for vm_key in machine_key_list:
            hd_set.update(set(MACHINE_DICT[vm_key]["hd_list"]))
        for hd_key in hd_set:
            print(hd_key)
    elif args.command == "listip":
        for vm_key in machine_key_list:
            print(MACHINE_DICT[vm_key]["ip"])
    elif args.command == "listguest":
        for guest_key in GUEST_DICT.keys():
            print(guest_key)
    elif args.command == "guest":
        if args.name not in GUEST_DICT.keys():
            print("Unknown guest: " + args.name, file=sys.stderr)
            print("Known guests: " + ", ".join(GUEST_DICT.keys()), file=sys.stderr)
            _exit(False)
        guest = GUEST_DICT[args.name]
        # A guest's Rescuezilla VM defaults to the VM it boots on (cross-architecture guests set rescue_vm)
        print(
            guest.get(args.field, guest["vm"])
            if args.field == "rescue_vm"
            else guest[args.field]
        )
    elif args.command == "deinit":
        deinitialize_vms(hd_key_list, machine_key_list)
    elif args.command == "reset":
        reset_hd(hd_key_list)
    elif args.command == "deploy":
        is_success = deploy_hd(hd_key_list)
        _exit(is_success)
    elif args.command == "attachhd":
        for vm_key in machine_key_list:
            attach_hds(vm_key, hd_key_list)
    elif args.command == "detachhd":
        for vm_key in machine_key_list:
            # HACK: Hotswap with 1gb HDD to allow hot swapping back in (removing entirely doesn't allow hotswap)
            detach_hds(vm_key, hd_key_list, replace_with="1gb.vdi")
    elif args.command == "commit":
        commit_hd(hd_key_list, args.force)
    elif args.command == "start":
        ret_code = start_vms(machine_key_list)
        _exit(ret_code)
    elif args.command == "stop":
        ret_code = stop_vms(machine_key_list)
        _exit(ret_code)
    elif args.command == "check":
        all_success = True
        for vm_name in machine_key_list:
            is_check = check_vm(vm_name, args.contains)
            if not is_check:
                print(
                    f"Failed to verify that {vm_name} is online running the expected OS."
                )
                print(
                    "Please confirm the VM is booted, and ping the IP address to confirm network settings are correct"
                )
                print(
                    "If this is a Rescuezilla ISO image, ensure it was built using 'IS_INTEGRATION_TEST=true' option."
                )
                print(
                    "For other environments, ensure the 'install-linux-query-tcp-server.sh' or 'install_windows_query_tcp_server.bat' were installed"
                )
                print("")
            all_success = all_success and is_check
        _exit(all_success)
    elif args.command == "ping":
        all_success = True
        for vm_name in machine_key_list:
            all_success = all_success and ping_vm(vm_name)
        _exit(all_success)
    elif args.command == "insertdvd":
        all_success = True
        for vm_name in machine_key_list:
            all_success = all_success and insertdvd_vm(vm_name, args.path_to_dvd)
        _exit(all_success)
    elif args.command == "removedvd":
        all_success = True
        for vm_name in machine_key_list:
            removedvd_vm(vm_name)
        _exit(all_success)
    pass


def main():
    # INTEGRATION_TEST_BACKEND=qemu runs the same commands against QEMU VMs instead (see qemu_backend.py)
    use_qemu = os.environ.get("INTEGRATION_TEST_BACKEND", "virtualbox") == "qemu"
    if not use_qemu:
        Path(VIRTUAL_BOX_FOLDER).mkdir(parents=True, exist_ok=True)
        os.chdir(VIRTUAL_BOX_FOLDER)

    parser = argparse.ArgumentParser(
        prog="test_suite.py", description="Rescuezilla's Integration Test Suite"
    )
    subparser = parser.add_subparsers(
        title="Rescuezilla's Integration Test Suite is controlled by a variety of commands:",
        metavar="command",
        dest="command",
    )

    command_dict = {
        "listvm": {
            "help": "List VirtualBox VMs",
            "vm_help": "List specific machine(s)",
            "hd_help": "Filter to only VMs containing specific drive(s)",
        },
        "listhd": {
            "help": "List VirtualBox HDs",
            "vm_help": "List HDs associated with specific machine(s)",
        },
        "listip": {
            "help": "List IP addresses configured for VirtualBox HDs",
            "vm_help": "List IP addresses associated with specific machine(s)",
        },
        "listguest": {
            "help": "List the guest operating systems (pre-configured OS VDI images) that the tests boot, backup and restore",
        },
        "guest": {
            "help": "Print a property of a guest operating system listed by 'listguest'",
        },
        "init": {
            "help": "Create a large number of VirtualBox VMs and blank drives. Note: this replaces network interface vboxnet0",
            "vm_help": "Initialize specific machine(s)",
            "hd_help": "Initialize specific drive(s)",
        },
        "deinit": {
            "help": "Remove the test suite's VirtualBox VMs and drives created by the 'init' command. Note: this deletes network interface vboxnet0",
            "vm_help": "Remove specific machine(s)",
            "hd_help": "Remove specific drive(s)",
        },
        "reset": {
            "help": "Overwrite test suite's VirtualBox drives with blank drive",
            "vm_help": "Resets drives in specific machine(s) (note drives may be shared with other machines)",
            "hd_help": "Reset a specific drive(s)",
        },
        "deploy": {
            "help": "Overwrites test suite's VirtualBox drives with the pre-configured OS VDI images",
            "vm_help": "Deploy drives in specific machine(s) (note drives may be shared with other machines)",
            "hd_help": "Deploy a specific drive(s)",
        },
        "attachhd": {
            "help": "Enable (by 'attaching') the hotpluggable HD from a VirtualBox VM",
            "vm_help": "Enable (by 'attaching') drive in specific machine (note drives may be shared with other machines)",
            "hd_help": "Enable (by 'attaching') a specific drive",
        },
        "detachhd": {
            "help": "Disable (by 'detaching') the hotpluggable HD from a VirtualBox VM",
            "vm_help": "Disable (by 'detaching') drive in specific machine (note drives may be shared with other machines)",
            "hd_help": "Disable (by 'detaching') a specific drive",
        },
        "insertdvd": {
            "help": "Insert a DVD into VirtualBox VM",
            "vm_help": "Machine(s) to which insert DVD",
        },
        "removedvd": {
            "help": "Remove DVD from VirtualBox VM",
            "vm_help": "Machine(s) to remove DVD",
        },
        "commit": {
            "help": "Replaces the pre-configured OS repository with the contents of the test suite's VirtualBox drives",
            "vm_help": " Replace drives in specific machine (note drives may be shared with other machines)",
            "hd_help": "Replace a specific drive",
        },
        "resetnvram": {
            "help": "Reset a VM's EFI variables to the firmware defaults, as on a machine the disk has never been in (QEMU backend only)",
            "vm_help": "Machine(s) whose EFI variables to reset",
        },
        "start": {"help": "Start VM", "vm_help": "Start machine(s)"},
        "stop": {"help": "Stop a VirtualBox VM", "vm_help": "Stop machine(s)"},
        "check": {
            "help": "Connect to an open port to see if the OS booted as expected, and receives preconfigured string. Requires server installed on machine.",
            "vm_help": "",
        },
        "ping": {
            "help": "Ping VM to see if the OS booted as expected. Similar to 'check' but doesn't require a configured server. UNlike 'check', cannot distinguish between different operating systems",
            "vm_help": "",
        },
        "run": {
            "help": "Run end-to-end integration test to test backup, restore and boot",
            "vm_help": "Run test on machine(s)",
        },
    }

    parser_dict = {}
    for command_key in command_dict.keys():
        parser_dict[command_key] = subparser.add_parser(
            command_key, help=command_dict[command_key]["help"]
        )
        parser_dict[command_key].set_defaults(func=handle_command)
        if "vm_help" in command_dict[command_key].keys():
            parser_dict[command_key].add_argument(
                "--vm",
                nargs="*",
                help=command_dict[command_key]["vm_help"],
                default="all",
            )
        if "hd_help" in command_dict[command_key].keys():
            parser_dict[command_key].add_argument(
                "--hd",
                nargs="*",
                help=command_dict[command_key]["hd_help"],
                default="all",
            )
    parser_dict["guest"].add_argument(
        "--name",
        help="Guest name, as listed by 'listguest'",
        type=str,
        required=True,
    )
    parser_dict["guest"].add_argument(
        "--field",
        help="Property to print: the VM the guest boots on, the VM that boots the Rescuezilla ISO to back it up and restore it (the same VM unless the guest is a cross-architecture one), or the string its query server returns once booted",
        choices=["vm", "rescue_vm", "boot_check"],
        required=True,
    )
    parser_dict["commit"].add_argument(
        "--force",
        help="Confirm overwrite the pre-configured OS VDI image(s)",
        action="store_true",
    )
    parser_dict["insertdvd"].add_argument(
        "--path-to-dvd",
        help="DVD to insert",
        metavar="path_to_dvd",
        type=str,
        required=True,
    )
    parser_dict["check"].add_argument(
        "--contains",
        help="Return success if the provided string is within the received string",
        metavar="contains",
        type=str,
        default="",
    )

    args = parser.parse_args()
    if use_qemu and hasattr(args, "func"):
        import qemu_backend

        args.func = qemu_backend.handle_command
    if hasattr(args, "func"):
        args.func(args)


if __name__ == "__main__":
    main()
