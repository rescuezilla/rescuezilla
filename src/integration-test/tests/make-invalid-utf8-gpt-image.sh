#!/bin/bash
# Reproduces the UnicodeDecodeError family (#673 #402 #412 #454 #596 #668).
#
# GPT partition names are UTF-16, and Windows/OEM tools sometimes leave lone surrogates in them. lshw and
# "sfdisk --json" print those as invalid UTF-8 (blkid, parted and "sfdisk --dump" escape them). EFI boot entry
# descriptions can be invalid the same way, and efibootmgr prints them raw.
#
# 1. Disk image (no root needed, writes only to the given file):
#      make-invalid-utf8-gpt-image.sh invalid-utf8-gpt.img
#    Builds a 1 GiB Windows-like GPT disk (ESP, MSR, NTFS, WinRE) whose partition names hold the #673 PARTLABEL
#    bytes. Attach it to a live-ISO VM as an extra disk (eg, QEMU: -drive file=invalid-utf8-gpt.img,format=raw;
#    VirtualBox: VBoxManage convertfromraw), or inside the VM: sudo losetup -P --show -f invalid-utf8-gpt.img
#    Then back it up:
#      sudo rescuezillapy backup --source /dev/sdX --destination <dir> --compression-format zstd
#    Stock 2.6.2-era code fails at "Saving Info-lshw.txt" with "can't decode byte 0xed ... invalid continuation
#    byte" (#673).
#
# 2. EFI boot entries (optional, inside a throwaway live-ISO EFI VM only: they go in the VM's NVRAM):
#      I_UNDERSTAND_NVRAM_IS_CHANGED=yes make-invalid-utf8-gpt-image.sh --efi-boot-entries
#    Adds Boot00A1..Boot00A4 with invalid descriptions. A clone then fails at "Saving EFI NVRAM info" (#402/#412).
set -e
export PATH="$PATH:/usr/sbin:/sbin"

check_output() {
    for c in "$@"; do
        printf '%-28s ' "$c"
        $c 2>&1 | python3 -c 'import sys
try: sys.stdin.buffer.read().decode(); print("valid UTF-8")
except UnicodeDecodeError as e: print("INVALID UTF-8:", e)'
    done
}

if [ "${1:-}" = "--efi-boot-entries" ]; then
    if ! grep -q "boot=casper" /proc/cmdline || [ "${I_UNDERSTAND_NVRAM_IS_CHANGED:-}" != yes ]; then
        echo "Refusing: run only inside a scratch live-ISO EFI VM, with I_UNDERSTAND_NVRAM_IS_CHANGED=yes" >&2
        exit 1
    fi
    # Invalid descriptions, and binary optional data like vendor (Dell/HP) entries carry.
    sudo python3 - <<'PY'
import struct
G = "8be4df61-93ca-11d2-aa0d-00e098032b8c"
def load_option(units):
    desc = b"".join(struct.pack("<H", u) for u in units) + b"\0\0"
    device_path_end = bytes([0x7F, 0xFF, 0x04, 0x00])
    optional_data = bytes([0xFF, 0xA6, 0xED, 0xBD, 0x00, 0x81])
    return struct.pack("<IH", 1, len(device_path_end)) + desc + device_path_end + optional_data
entries = {
    "Boot00A1": [0xD866, 0x4691, 0x0041],
    "Boot00A2": [0x00FF, 0x00A6, 0x0042],
    "Boot00A3": [0xFFFF, 0xFFFE, 0x0043],
    "Boot00A4": [0xDC00, 0x0044],
}
for name, units in entries.items():
    with open(f"/sys/firmware/efi/efivars/{name}-{G}", "wb") as f:
        f.write(struct.pack("<I", 7) + load_option(units))
PY
    check_output "sudo efibootmgr --verbose"
    exit 0
fi

IMG="${1:?usage: $0 <output.img> | --efi-boot-entries}"
if [ -e "$IMG" ]; then
    echo "Refusing to overwrite existing $IMG" >&2
    exit 1
fi
truncate -s 1G "$IMG"
sgdisk -n1:2048:+100M -t1:ef00 -c1:SYSTEM -n2:0:+16M -t2:0c01 -c2:MSR -n3:0:+600M -t3:0700 -c3:Windows \
    -n4:0:+200M -t4:2700 -c4:WinRE "$IMG" >/dev/null

# Filesystems, made inside the file at each partition's offset.
start() { sgdisk -i "$1" "$IMG" | awk '/^First sector/ {print $3}'; }
sectors() { sgdisk -i "$1" "$IMG" | awk '/^Partition size/ {print $3}'; }
mkfs.vfat -F 32 -s 1 --offset="$(start 1)" -n SYSTEM "$IMG" $(($(sectors 1) / 2)) >/dev/null 2>&1
for p in 3 4; do
    label=Windows; [ $p = 4 ] && label=WinRE_DRV
    tmp="$(mktemp "$IMG.part$p.XXXXXX")"
    truncate -s $(($(sectors $p) * 512)) "$tmp"
    mkntfs -F -Q -q -L $label -p "$(start $p)" -H 0 -S 0 "$tmp" 2>/dev/null
    dd if="$tmp" of="$IMG" bs=512 seek="$(start $p)" conv=notrunc,sparse status=none
    rm -f "$tmp"
done

# Overwrite the partition names with lone UTF-16 surrogates (the #673 PARTLABEL bytes) and U+FFFD runs.
python3 - "$IMG" <<'PY'
import struct, sys, zlib
f = open(sys.argv[1], "r+b")
f.seek(512)
hdr = bytearray(f.read(92))
ent_lba = struct.unpack("<Q", hdr[72:80])[0]
n = struct.unpack("<I", hdr[80:84])[0]
sz = struct.unpack("<I", hdr[84:88])[0]
def name(units):
    return b"".join(struct.pack("<H", u) for u in units).ljust(72, b"\0")
names = {
    0: [0xD866, 0x4691, 0xC993, 0x0514, 0x0108],
    1: [0xFFFD] * 4 + [0x004A],
    2: [0xFFFD] * 4 + [0x007B],
    3: [0xDC00, 0x00AB],
}
f.seek(ent_lba * 512)
arr = bytearray(f.read(n * sz))
for i, units in names.items():
    arr[i * sz + 56 : i * sz + 128] = name(units)
f.seek(ent_lba * 512)
f.write(arr)
hdr[88:92] = struct.pack("<I", zlib.crc32(bytes(arr)))
hdr[16:20] = b"\0" * 4
hdr[16:20] = struct.pack("<I", zlib.crc32(bytes(hdr)))
f.seek(512)
f.write(hdr)
PY
sgdisk -e "$IMG" >/dev/null 2>&1 # rewrite the backup GPT from the primary
sgdisk -v "$IMG" | grep -m1 -i "problem"
check_output "sfdisk --json $IMG" "sfdisk --dump $IMG"
echo "Wrote $IMG"
