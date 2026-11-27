#!/bin/bash
#
# Run within a booted Rescuezilla environment to confirm that the custom-compiled binaries (partclone, partclone-nbd,
# sfdisk etc) and other key binaries Rescuezilla depends on are present, can resolve all of their shared libraries, and
# can actually be executed.
#
# This catches eg, binaries compiled against a different Ubuntu release's library sonames, which otherwise only fails
# deep within a backup operation:
#
#   partclone.ntfs: error while loading shared libraries: libntfs-3g.so.89: cannot open shared object file
#
# Exits with a non-zero exit code if any check fails.

FAILED_CHECKS=()

fail() {
    echo "FAIL: $1"
    FAILED_CHECKS+=("$1")
}

# Binaries which must be present on the PATH
REQUIRED_BINARIES=(
    # partclone (custom-compiled)
    partclone.apfs partclone.btrfs partclone.chkimg partclone.dd partclone.exfat partclone.extfs partclone.f2fs
    partclone.fat partclone.hfsp partclone.imager partclone.info partclone.minix partclone.nilfs2 partclone.ntfs
    partclone.restore
    # partclone.xfs (from the Ubuntu repository, see #367)
    partclone.xfs
    # Image Explorer's underlying app (custom-compiled)
    partclone-nbd
    # Old sfdisk (custom-compiled)
    sfdisk.v2.20.1.64bit
    # Rescuezilla itself
    rescuezilla rescuezillapy
    # Other key binaries used by backup/restore pipelines
    sfdisk sgdisk partprobe blkid lsblk parted dd ntfsclone ntfsfix partimage split cat
    # (De)compression commands, as used by Utility.get_compression_cmd_list() and get_decompression_command_list()
    pigz pbzip2 lzop unlzma unxz plzip lrzip unlz4 zstd
)

# Directories (and globs) of custom-installed binaries. Every ELF executable found here is checked, so that newly
# added binaries are covered without having to update this script.
CUSTOM_BINARY_GLOBS=(
    "/usr/local/bin/*"
    "/usr/local/sbin/*"
    "/usr/sbin/partclone.*"
    "/usr/sbin/sfdisk.v*"
)

declare -A BINARIES_TO_CHECK

# TEMPORARY: Binaries which only produce a warning when missing, rather than failing the check, until ISO images with
# the xz-utils and lz4 packages installed are in use. Remove entries from this list once no longer needed.
TEMPORARILY_SKIPPED_BINARIES=(unxz unlz4)

echo "* Checking required binaries are present"
for name in "${REQUIRED_BINARIES[@]}"; do
    path=$(command -v "$name")
    if [[ -z "$path" ]] && [[ " ${TEMPORARILY_SKIPPED_BINARIES[*]} " == *" $name "* ]]; then
        echo "WARN: $name: not found on PATH (temporarily skipped, see TEMPORARILY_SKIPPED_BINARIES)"
    elif [[ -z "$path" ]]; then
        fail "$name: not found on PATH"
    else
        BINARIES_TO_CHECK["$(readlink -f "$path")"]=1
    fi
done

for glob in "${CUSTOM_BINARY_GLOBS[@]}"; do
    for path in $glob; do
        [[ -f "$path" ]] && BINARIES_TO_CHECK["$(readlink -f "$path")"]=1
    done
done

NATIVE_ELF_CLASS=$(file --brief --dereference /bin/sh | grep -o "ELF [0-9]*-bit")

echo "* Checking shared libraries and execution of ${#BINARIES_TO_CHECK[@]} binaries"
for path in $(printf "%s\n" "${!BINARIES_TO_CHECK[@]}" | sort); do
    file_info=$(file --brief "$path")
    if [[ "$file_info" != *ELF* ]]; then
        # Scripts (eg, the Rescuezilla Python launcher) only need to exist
        echo "OK:   $path (not an ELF binary)"
        continue
    fi
    if [[ "$file_info" != *"$NATIVE_ELF_CLASS"* ]]; then
        # Eg, the 32-bit partclone.restore.v0.2.43 binary on 64-bit systems, which is only used on 32-bit systems
        echo "SKIP: $path (not $NATIVE_ELF_CLASS: $(echo "$file_info" | grep -o "ELF [0-9]*-bit"))"
        continue
    fi

    missing_libs=$(ldd "$path" 2>&1 | grep "not found")
    if [[ -n "$missing_libs" ]]; then
        fail "$path: missing shared libraries: $(echo "$missing_libs" | awk '{print $1}' | tr '\n' ' ')"
        continue
    fi

    # Actually execute the binary, as ldd doesn't catch everything (eg, missing symbol versions). The exit code of
    # --version/--help is not consistent across tools, so only detect failures of the dynamic loader itself.
    output=$(timeout 10 "$path" --version < /dev/null 2>&1)
    rc=$?
    if [[ $rc -eq 126 || $rc -eq 127 ]] || echo "$output" | grep -qE "error while loading shared libraries|version .* not found|symbol lookup error"; then
        fail "$path: failed to execute (exit code $rc): $(echo "$output" | head -1)"
        continue
    fi
    echo "OK:   $path"
done

echo ""
if [[ ${#FAILED_CHECKS[@]} -ne 0 ]]; then
    echo "** ${#FAILED_CHECKS[@]} binary check(s) failed:"
    printf "  %s\n" "${FAILED_CHECKS[@]}"
    exit 1
fi
echo "** All binary checks passed"
exit 0
