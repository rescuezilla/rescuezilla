# ----------------------------------------------------------------------
#   Copyright (C) 2019-2026 Rescuezilla.com <rescuezilla@gmail.com>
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
"""Drive query results for real guest OS disks (MBR, GPT, LVM, LUKS, btrfs, UFS, ZFS, NTFS; arm64 and amd64).

Each folder in fixtures/guest_disk_layouts/ holds what Rescuezilla's drive query (drive_query.py) saw of one
integration test guest's disk, captured from inside the Rescuezilla live environment by
src/integration-test/scripts/capture-disk-layout.sh: lsblk.json, blkid.txt, os-prober.txt, parted.txt (with
parted.stderr.txt) and sfdisk.txt. It also holds:

* expectations.json: hand-checked facts about the disk (partition table type, and each partition's filesystem as
  Rescuezilla must see it to back it up correctly).
* expected-drive-state.json: a snapshot of the combined drive state, regenerated with
  test/scripts/update_guest_disk_layouts.py when a parser change is intended.
"""

import json
import os
import unittest

from parser.blkid import Blkid
from parser.combined_drive_state import CombinedDriveState
from parser.os_prober import OsProber
from parser.parted import Parted
from parser.sfdisk import Sfdisk

FIXTURE_DIR = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "fixtures", "guest_disk_layouts"
)


# Fixture files that may be absent (a missing one is read as empty output); every other one must be present
OPTIONAL_FILES = ("os-prober.txt", "parted.stderr.txt", "sfdisk.stderr.txt")


def _read(folder, name):
    path = os.path.join(folder, name)
    if not os.path.exists(path) and name in OPTIONAL_FILES:
        return ""
    with open(path, encoding="utf-8") as f:
        return f.read()


def combined_drive_state(folder):
    """Run the drive query's parsers over a fixture folder, as DriveQuery does over the commands' output."""
    lsblk_json_dict = json.loads(_read(folder, "lsblk.json"))
    blkid_dict = Blkid.parse_blkid_output(_read(folder, "blkid.txt"))
    osprober_dict = OsProber.parse_os_prober_output(_read(folder, "os-prober.txt"))
    disk = lsblk_json_dict["blockdevices"][0]["name"]
    parted_dict_dict = {}
    if "unrecognized disk label" not in _read(folder, "parted.stderr.txt"):
        parted_dict_dict[disk] = Parted.parse_parted_output(_read(folder, "parted.txt"))
    sfdisk_dict_dict = {
        disk: Sfdisk.parse_sfdisk_dump_output(_read(folder, "sfdisk.txt"))
    }
    return CombinedDriveState.construct_combined_drive_state_dict(
        lsblk_json_dict, blkid_dict, osprober_dict, parted_dict_dict, sfdisk_dict_dict
    )


def guest_folders():
    if not os.path.isdir(FIXTURE_DIR):
        return []
    return sorted(
        os.path.join(FIXTURE_DIR, name)
        for name in os.listdir(FIXTURE_DIR)
        if os.path.isfile(os.path.join(FIXTURE_DIR, name, "lsblk.json"))
    )


class GuestDiskLayoutTest(unittest.TestCase):
    def test_fixtures_present(self):
        self.assertTrue(
            guest_folders(), "No guest disk layout fixtures in " + FIXTURE_DIR
        )

    def test_expectations(self):
        for folder in guest_folders():
            guest = os.path.basename(folder)
            with self.subTest(guest=guest):
                # {drive: {"partition_table": ..., "filesystems": {partition: filesystem}}}, for every drive the
                # drive query reports (an LVM logical volume is reported as a drive of its own)
                expectations = json.loads(_read(folder, "expectations.json"))
                drive_state = combined_drive_state(folder)
                actual = {
                    drive_key: {
                        "partition_table": drive["partition_table"],
                        "filesystems": {
                            partition_key: partition.get("filesystem", "")
                            for partition_key, partition in drive["partitions"].items()
                        },
                    }
                    for drive_key, drive in drive_state.items()
                }
                self.assertEqual(actual, expectations)

    def test_snapshot(self):
        for folder in guest_folders():
            guest = os.path.basename(folder)
            with self.subTest(guest=guest):
                expected = json.loads(_read(folder, "expected-drive-state.json"))
                actual = json.loads(json.dumps(combined_drive_state(folder)))
                self.assertEqual(
                    actual,
                    expected,
                    "If the parser change is intended, run test/scripts/update_guest_disk_layouts.py",
                )


if __name__ == "__main__":
    unittest.main()
