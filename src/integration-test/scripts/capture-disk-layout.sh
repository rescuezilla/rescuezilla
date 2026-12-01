#!/bin/bash
#
# Capture what Rescuezilla's drive query (drive_query.py) sees of a guest's disk, from inside the Rescuezilla live
# environment, as fixtures for the unit tests (test_guest_disk_layouts.py): the same lsblk, blkid, os-prober,
# parted and sfdisk commands, run on /dev/sda only.
#
# Usage (as root, in the Rescuezilla VM): capture-disk-layout.sh <output folder>
set -u
OUT="${1:?output folder}"
DISK=/dev/sda
mkdir -p "$OUT"
export LC_ALL=C
lsblk -o KNAME,NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,SERIAL --paths --bytes --json --merge "$DISK" > "$OUT/lsblk.json"
# blkid of the disk and its partitions only (the live environment's own loop and optical devices are not fixtures)
blkid $(lsblk -nlpo NAME "$DISK") > "$OUT/blkid.txt"
os-prober 2>/dev/null | grep "^$DISK" > "$OUT/os-prober.txt"
parted -s "$DISK" unit B print > "$OUT/parted.txt" 2> "$OUT/parted.stderr.txt"
sfdisk --dump "$DISK" > "$OUT/sfdisk.txt" 2> "$OUT/sfdisk.stderr.txt"
uname -m > "$OUT/captured-on-arch.txt"
ls -la "$OUT"
