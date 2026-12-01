#!/usr/bin/python3
"""Import captured guest disk layouts as unit test fixtures, and regenerate their drive state snapshots.

    update_guest_disk_layouts.py [<shared folder>/layouts]

With a folder argument (the integration test's shared folder 'layouts' subfolder, written by
src/integration-test/scripts/capture-disk-layout.sh), copy each guest's captured files into
test/fixtures/guest_disk_layouts/<guest>/. Cross-architecture guests ("<guest>.via.<arch>") capture the same disk as
their guest, so they are skipped. Then (re)write every fixture's expected-drive-state.json from the current parsers.

expectations.json is never written: check the new fixture's partition table and filesystems by hand and write it.
"""

import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(os.path.dirname(HERE)))

from test.test_guest_disk_layouts import (  # noqa: E402
    FIXTURE_DIR,
    combined_drive_state,
    guest_folders,
)

FIXTURE_FILES = [
    "lsblk.json",
    "blkid.txt",
    "os-prober.txt",
    "parted.txt",
    "parted.stderr.txt",
    "sfdisk.txt",
    "sfdisk.stderr.txt",
    "captured-on-arch.txt",
]

if len(sys.argv) > 1:
    for guest in sorted(os.listdir(sys.argv[1])):
        if ".via." in guest:
            continue
        source = os.path.join(sys.argv[1], guest)
        destination = os.path.join(FIXTURE_DIR, guest)
        os.makedirs(destination, exist_ok=True)
        for name in FIXTURE_FILES:
            if os.path.exists(os.path.join(source, name)):
                shutil.copyfile(
                    os.path.join(source, name), os.path.join(destination, name)
                )
        print("Imported " + guest)

for folder in guest_folders():
    with open(
        os.path.join(folder, "expected-drive-state.json"), "w", encoding="utf-8"
    ) as f:
        json.dump(combined_drive_state(folder), f, indent=2)
        f.write("\n")
    if not os.path.exists(os.path.join(folder, "expectations.json")):
        print("Needs a hand-checked expectations.json: " + folder)
