#!/bin/bash

# Echo each command
set -x

# Flag to enable integration test mode [1]. Disabled by default.
#
# Images built with this flag include an SSH server, a simple netcat TCP query server,
# and other changes to support Rescuezilla's automated end-to-end integration test suite [1].
#
# The flag is very useful for development and debugging too.  The SSH server is handy, as is
# the lower compression ratio on the squashfs root filesystem (for faster builds during development).
#
# This flag is obviously never enabled in production builds, and users are able to easily
# audit that no SSH server or netcat TCP query server is ever installed.
#
# [1] See src/integration-test/README.md for more information.
#
IS_INTEGRATION_TEST="${IS_INTEGRATION_TEST=:false}"

# Set the default base operating system, using the Ubuntu release's shortened code name [1].
# [1] https://wiki.ubuntu.com/Releases
CODENAME="${CODENAME:-INVALID}"

# Sets CPU architecture using Ubuntu designation [1]
# [1] https://help.ubuntu.com/lts/installation-guide/armhf/ch02s01.html
ARCH="${ARCH:-INVALID}"

# Apt sources URL
URL="INVALID"

# One-higher than directory containing this build script
BASEDIR="$(git rev-parse --show-toplevel)"

RESCUEZILLA_ISO_FILENAME=rescuezilla.$ARCH.$CODENAME.iso
# The base build directory is "build/", unless overridden by an environment variable
BASE_BUILD_DIRECTORY=${BASE_BUILD_DIRECTORY:-build/${BASE_BUILD_DIRECTORY}}
BUILD_DIRECTORY=${BUILD_DIRECTORY:-${BASE_BUILD_DIRECTORY}/${CODENAME}.${ARCH}}
mkdir -p "$BUILD_DIRECTORY/chroot"
# Ensure the build directory is an absolute path
BUILD_DIRECTORY=$( readlink -f "$BUILD_DIRECTORY" )
PKG_CACHE_DIRECTORY=${PKG_CACHE_DIRECTORY:-pkg.cache}
# Use a recent version of debootstrap from git
DEBOOTSTRAP_SCRIPT_DIRECTORY=${BASEDIR}/src/third-party/debootstrap
DEBOOTSTRAP_CACHE_DIRECTORY=debootstrap.$CODENAME.$ARCH
# Root filesystem that the boot loader files (GRUB, shim, memtest86+) come from (#59). By default it's the build host
# (eg, the Docker container), but a build chroot of the ISO image's own release can be given instead (see
# src/scripts/build-chroot.sh), so that the ISO image boots with its own release's GRUB and shim.
BOOTLOADER_ROOT=${BOOTLOADER_ROOT:-}
if [ -n "$BOOTLOADER_ROOT" ]; then
    BOOTLOADER_ROOT=$( readlink -f "$BOOTLOADER_ROOT" )
    if [ ! -d "$BOOTLOADER_ROOT/usr/lib/grub" ]; then
        echo "Error: BOOTLOADER_ROOT=$BOOTLOADER_ROOT has no /usr/lib/grub folder."
        exit 1
    fi
fi

# Prints the path of the given boot loader file within BOOTLOADER_ROOT. Symlinks are resolved within BOOTLOADER_ROOT
# itself: for example /usr/lib/shim/shimx64.efi.signed is an absolute symlink to /etc/alternatives/shimx64.efi.signed,
# which 'cp' would otherwise resolve against the build host, silently copying the build host's shim.
# Prints nothing and returns non-zero if the file doesn't exist within BOOTLOADER_ROOT (rather than printing
# BOOTLOADER_ROOT itself).
function bootloader_file() {
    if [ -n "$BOOTLOADER_ROOT" ]; then
        local resolved_path
        resolved_path="$(chroot "$BOOTLOADER_ROOT" readlink --canonicalize-existing "$1")" || return 1
        echo "$BOOTLOADER_ROOT$resolved_path"
    else
        echo "$1"
    fi
}

# Copies a boot loader file (see bootloader_file) or directory, exiting the build on failure, so an ISO image is never
# built without (eg) its EFI boot loader.
function copy_bootloader_file() {
    local source_path
    source_path="$(bootloader_file "$1")"
    if [ -z "$source_path" ] || [ ! -e "$source_path" ] || ! cp -r "$source_path" "$2"; then
        echo "Error: Failed to copy boot loader file $1 (from '$source_path') to $2."
        exit 1
    fi
}
APT_PKG_CACHE_DIRECTORY=var.cache.apt.archives.$CODENAME.$ARCH
APT_INDEX_CACHE_DIRECTORY=var.lib.apt.lists.$CODENAME.$ARCH

# If the current commit is not tagged, the version number from `git
# describe--tags` is X.Y.Z-abc-gGITSHA-dirty, where X.Y.Z is the previous tag,
# 'abc' is the number of commits since that tag, gGITSHA is the git sha
# prepended by a 'g', and -dirty is present if the working tree has been
# modified.
#
# Note: the --match is a glob, not a regex.
VERSION_STRING=$(git describe --tags --match="[0-9].[0-9]*" --dirty)

# Date of current git commit in colon-less ISO 8601 format (2013-04-01T130102)
GIT_COMMIT_DATE=$(date +"%Y-%m-%dT%H%M%S" --date=@$(git show --no-patch --format=%ct HEAD))

if [[ $EUID -ne 0 ]]; then
   echo "This script must be run as root. Please consult build instructions." 
   exit 1
fi

source "$BASEDIR/src/scripts/lib.sh"
identify_sources_url_old_release_or_port

debootstrap_rootfs "$BUILD_DIRECTORY/chroot"

# Ensures tmp directory has correct mode, including sticky-bit
chmod 1777 "$BUILD_DIRECTORY/chroot/tmp/"

# Copy cached apt packages, if present, to reduce need to download packages from internet
if [ -d "$PKG_CACHE_DIRECTORY/$APT_PKG_CACHE_DIRECTORY/" ] ; then
    mkdir -p "$BUILD_DIRECTORY/chroot/var/cache/apt/archives/"
    echo "Copy apt package cache"
    rsync --archive "$PKG_CACHE_DIRECTORY/$APT_PKG_CACHE_DIRECTORY/" "$BUILD_DIRECTORY/chroot/var/cache/apt/archives"
    RET=$?
    if [[ $RET -ne 0 ]]; then
        echo "Failed to copy"
        exit 1
    fi
fi

# Copy cached apt indexes, if present, to a temporary directory, to reduce need to download packages from internet.
if [ -d "$PKG_CACHE_DIRECTORY/$APT_INDEX_CACHE_DIRECTORY/" ] ; then
    mkdir -p "$BUILD_DIRECTORY/chroot/var/lib/apt/"
    echo "Copy apt index cache"
    rsync --archive "$PKG_CACHE_DIRECTORY/$APT_INDEX_CACHE_DIRECTORY/" "$BUILD_DIRECTORY/chroot/var/lib/apt/lists.cache"
    RET=$?
    if [[ $RET -ne 0 ]]; then
        echo "Failed to copy"
        exit 1
    fi
fi

cd "$BUILD_DIRECTORY"
# Enter chroot, and launch next stage of script
mount --bind /dev chroot/dev

# Copy files related to network connectivity
cp /etc/hosts chroot/etc/hosts
cp /etc/resolv.conf chroot/etc/resolv.conf

# Copy the CHANGELOG
rsync --archive "$BASEDIR/CHANGELOG" "$BUILD_DIRECTORY/chroot/usr/share/rescuezilla/"
RET=$?
if [[ $RET -ne 0 ]]; then
    echo "Failed to copy"
    exit 1
fi

# Synchronize apt package manager configuration files
rsync --archive --chown=root:root "$BASEDIR/src/livecd/chroot/etc/apt/" "$BUILD_DIRECTORY/chroot/etc/apt"
RET=$?
if [[ $RET -ne 0 ]]; then
    echo "Failed to copy"
    exit 1
fi

if  [ "$IS_INTEGRATION_TEST" == "true" ]; then
    LINUX_QUERY_SERVER_INSTALLER="$BASEDIR/src/integration-test/scripts/install-linux-query-tcp-server.sh"
    rsync --archive "$LINUX_QUERY_SERVER_INSTALLER" "$BUILD_DIRECTORY/chroot/"
    RET=$?
    if [[ $RET -ne 0 ]]; then
        echo "Failed to copy"
        exit 1
    fi
fi

# Renames the apt-preferences file to ensure backports and proposed
# repositories for the desired code name are never automatically selected.
pushd "chroot/etc/apt/preferences.d/"
mv "89_CODENAME_SUBSTITUTE-backports_default" "89_$CODENAME-backports_default"
mv "90_CODENAME_SUBSTITUTE-proposed_default" "90_$CODENAME-proposed_default"
popd

APT_CONFIG_FILES=(
    "chroot/etc/apt/preferences.d/89_$CODENAME-backports_default"
    "chroot/etc/apt/preferences.d/90_$CODENAME-proposed_default"
    "chroot/etc/apt/sources.list"
)
# Substitute Ubuntu code name into relevant apt configuration files
for apt_config_file in "${APT_CONFIG_FILES[@]}"; do
  sed --in-place s/CODENAME_SUBSTITUTE/$CODENAME/g $apt_config_file
  sed --in-place "s|URL_SUBSTITUTE|$URL|g" $apt_config_file
done

cp "$BASEDIR/src/scripts/chroot-steps-part-1.sh" "$BASEDIR/src/scripts/chroot-steps-part-2.sh" chroot
# Launch first stage chroot. In other words, run commands within the root filesystem
# that is being constructed using binaries from within that root filesystem.
chroot chroot/ /bin/bash -c "IS_INTEGRATION_TEST=$IS_INTEGRATION_TEST ARCH=$ARCH CODENAME=$CODENAME /chroot-steps-part-1.sh"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to execute chroot steps part 1."
    exit 1
fi

rm "$BUILD_DIRECTORY/chroot/install-linux-query-tcp-server.sh"

cd "$BASEDIR"
# Copy the source FHS filesystem tree onto the build's chroot FHS tree, overwriting the base files where conflicts occur.
# The only exception the apt package manager configuration files which have already been copied above.
# Force root ownership: the source tree is owned by the developer's (non-root) user, and preserving that ownership
# leaves eg, /, /etc and /usr owned by uid 1000 in the live environment. sudo-rs (the default sudo since Ubuntu 25.10)
# refuses to run with "sudo: invalid configuration: /etc must be owned by root".
rsync --archive --chown=root:root --exclude "chroot/etc/apt" src/livecd/ "$BUILD_DIRECTORY"
RET=$?
if [[ $RET -ne 0 ]]; then
    echo "Failed to copy"
    exit 1
fi
# The live session user ('ubuntu') is created by casper at boot with uid/gid 1000 (see casper-bottom/25adduser),
# so its home directory must be owned by 1000:1000, not root.
chown -R 1000:1000 "$BUILD_DIRECTORY/chroot/home/ubuntu"

cp --archive $BUILD_DIRECTORY/../*.deb "$BUILD_DIRECTORY/chroot/"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy Rescuezilla deb packages."
    exit 1
fi

# Create desktop icon shortcuts
ln -s /usr/share/applications/rescuezilla.desktop "$BUILD_DIRECTORY/chroot/home/ubuntu/Desktop/rescuezilla.desktop"
ln -s /usr/share/applications/org.xfce.mousepad.desktop "$BUILD_DIRECTORY/chroot/home/ubuntu/Desktop/mousepad.desktop"
ln -s /usr/share/applications/gparted.desktop "$BUILD_DIRECTORY/chroot/home/ubuntu/Desktop/gparted.desktop"

# Include the AI-drafted translations
"$BASEDIR/src/scripts/manage-translations/include-ai-translations.sh" "$BUILD_DIRECTORY/image/boot/grub"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to include AI-drafted translations."
    exit 1
fi

# Process GRUB locale files
pushd "$BUILD_DIRECTORY/image/boot/grub/locale/"
for grub_po_file in *.po; do
        if [[ ! -f "$grub_po_file" ]]; then
                echo "Warning: $grub_po_file translation does not exist. Skipping."
        else
                # Remove .po extension from filename
                lang=$(echo "$grub_po_file" | cut -f 1 -d '.')
                echo "Converting language translation file: $BUILD_DIRECTORY/image/boot/grub/locale/$grub_po_file to $lang.mo" 
                msgfmt --output-file="$lang.mo" "$grub_po_file"
                if [[ $? -ne 0 ]]; then
                        echo "Error: Unable to convert GRUB bootloader configuration $lang translation from text-based po format to binary mo format."
                        exit 1
                fi
                # Remove unused *.po file
                rm "$grub_po_file"
        fi
done
popd

# Most end-users will not understand the terms i386 and AMD64.
MEMORY_BUS_WIDTH=""
if  [ "$ARCH" == "i386" ]; then
  MEMORY_BUS_WIDTH="32bit"
elif  [ "$ARCH" == "amd64" ]; then
  MEMORY_BUS_WIDTH="64bit"
else
    echo "Warning: unknown register width $ARCH"
fi

SUBSTITUTIONS=(
    # GRUB boot menu 
    "$BUILD_DIRECTORY/image/boot/grub/theme/theme.txt"
    # Firefox browser homepage query-string, to be able to provide a "You are using an old version. Please update."
    # message when users open the web browser with a (inevitably) decades old version.
    "$BUILD_DIRECTORY/chroot/usr/lib/firefox/distribution/policies.json"
)
for file in "${SUBSTITUTIONS[@]}"; do
    # Substitute version into file
    sed --in-place s/VERSION-SUBSTITUTED-BY-BUILD-SCRIPT/${VERSION_STRING}/g $file
    # Substitute CPU architecture description into file
    sed --in-place s/ARCH-SUBSTITUTED-BY-BUILD-SCRIPT/${ARCH}/g $file
    # Substitute CPU human-readable CPU architecture into file
    sed --in-place s/MEMORY-BUS-WIDTH-SUBSTITUTED-BY-BUILD-SCRIPT/${MEMORY_BUS_WIDTH}/g $file
    # Substitute date
    sed --in-place s/GIT-COMMIT-DATE-SUBSTITUTED-BY-BUILD-SCRIPT/${GIT_COMMIT_DATE}/g $file
done

# Enter chroot again
cd "$BUILD_DIRECTORY"
chroot chroot/ /bin/bash /chroot-steps-part-2.sh
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to execute chroot steps part 2."
    exit 1
fi

rsync --archive chroot/var.cache.apt.archives/ "$BASEDIR/$PKG_CACHE_DIRECTORY/$APT_PKG_CACHE_DIRECTORY"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy."
    exit 1
fi

rm -rf chroot/var.cache.apt.archives
rsync --archive chroot/var.lib.apt.lists/ "$BASEDIR/$PKG_CACHE_DIRECTORY/$APT_INDEX_CACHE_DIRECTORY"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy."
    exit 1
fi
rm -rf chroot/var.lib.apt.lists

umount -lf chroot/dev/
rm chroot/root/.bash_history
rm chroot/chroot-steps-part-1.sh chroot/chroot-steps-part-2.sh

mkdir -p image/casper
# Copy the generic kernel by its exact version. The /boot/vmlinuz and /boot/initrd.img symlinks point to the newest
# kernel installed, which isn't the generic kernel when ARM64 also has the Raspberry Pi kernel: dpkg orders
# 7.3.0-1003-raspi as newer than 7.3.0-11-generic.
GENERIC_KERNEL_VERSION=$(ls chroot/boot/ | sed -n 's/^vmlinuz-\(.*-generic\)$/\1/p' | sort --version-sort | tail -1)
if [ -z "$GENERIC_KERNEL_VERSION" ]; then
    echo "Error: Failed to find the generic kernel in chroot/boot/."
    exit 1
fi
echo "Using generic kernel $GENERIC_KERNEL_VERSION for /casper/vmlinuz"
cp "chroot/boot/vmlinuz-$GENERIC_KERNEL_VERSION" image/casper/vmlinuz
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy vmlinuz image."
    exit 1
fi
chmod 644 image/casper/vmlinuz

cp "chroot/boot/initrd.img-$GENERIC_KERNEL_VERSION" image/casper/initrd.lz
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy initrd image."
    exit 1
fi

# On ARM64, export the Raspberry Pi kernel, its initrd, its device trees (and overlays) and the Raspberry Pi boot
# firmware to /casper/raspi/, laid out as a Raspberry Pi boot partition, so that the directory can be used to boot a
# Raspberry Pi directly (eg, served over TFTP for a Raspberry Pi 4 network boot)
RASPI_KERNEL_VERSION=$(ls chroot/boot/ | sed -n 's/^vmlinuz-\(.*-raspi\)$/\1/p' | sort --version-sort | tail -1)
if [ "$ARCH" == "arm64" ]; then
    if [ -z "$RASPI_KERNEL_VERSION" ] || [ ! -d chroot/var/tmp/raspi-boot-firmware ]; then
        echo "Error: Failed to find the Raspberry Pi kernel or boot firmware in the chroot."
        exit 1
    fi
    echo "Exporting Raspberry Pi kernel $RASPI_KERNEL_VERSION to /casper/raspi/"
    RASPI_DIR=image/casper/raspi
    RASPI_DEVICE_TREE_DIR="chroot/usr/lib/firmware/$RASPI_KERNEL_VERSION/device-tree"
    mkdir -p "$RASPI_DIR" \
      && cp "chroot/boot/vmlinuz-$RASPI_KERNEL_VERSION" "$RASPI_DIR/vmlinuz" \
      && cp "chroot/boot/initrd.img-$RASPI_KERNEL_VERSION" "$RASPI_DIR/initrd.lz" \
      && cp "$RASPI_DEVICE_TREE_DIR"/broadcom/*.dtb "$RASPI_DIR/" \
      && cp -r "$RASPI_DEVICE_TREE_DIR/overlays" "$RASPI_DIR/" \
      && cp chroot/var/tmp/raspi-boot-firmware/* "$RASPI_DIR/" \
      && chmod -R u=rwX,go=rX "$RASPI_DIR"
    if [[ $? -ne 0 ]]; then
        echo "Error: Failed to export the Raspberry Pi boot files."
        exit 1
    fi
fi
# The boot firmware was extracted only to be exported above, so keep it out of the squashfs
rm -rf chroot/var/tmp/raspi-boot-firmware

# The memtest binaries are copied in from BOOTLOADER_ROOT (by default the build host, ie the Docker build container)
# TODO(#540): Support 64-bit and EFI memtest packages
if [ "$ARCH" == "amd64" ] || [ "$ARCH" == "i386" ]; then
    mkdir -p image/memtest
    # memtest86+ v8+ (eg, Ubuntu 26.10 Stonking) renamed /boot/memtest86+ia32.bin to /boot/mt86+ia32. Copy whichever
    # exists to the filename referenced by grub.cfg.
    MEMTEST_BIN="$(bootloader_file /boot/memtest86+ia32.bin)"
    if [ ! -f "$MEMTEST_BIN" ]; then
        MEMTEST_BIN="$(bootloader_file /boot/mt86+ia32)"
    fi
    cp "$MEMTEST_BIN" image/memtest/memtest86+ia32.bin
    if [[ $? -ne 0 ]]; then
        echo "Error: Failed to copy memtest86+ binary from $MEMTEST_BIN."
        exit 1
    fi
fi

# Create manifest
chroot chroot dpkg-query -W --showformat='${Package} ${Version}\n' > image/casper/filesystem.manifest
cp -v image/casper/filesystem.manifest image/casper/filesystem.manifest-desktop
REMOVE=("ubiquity"
        "ubiquity-frontend-gtk"
        "ubiquity-frontend-kde"
        "casper"
        "live-initramfs"
        "user-setup"
        "discover"
        "xresprobe"
        "os-prober"
        "libdebian-installer4"
)
for remove in "${REMOVE[@]}"
do
     sed -i "/${remove}/d" image/casper/filesystem.manifest-desktop
done

cat << EOF > image/README.diskdefines
#define DISKNAME Rescuezilla
#define TYPE binary
#define TYPEbinary 1
#define ARCH $ARCH
#define ARCH$ARCH 1
#define DISKNUM 1
#define DISKNUM1 1
#define TOTALNUM 0
#define TOTALNUM0 1
EOF

touch image/ubuntu
mkdir image/.disk
cd image/.disk
touch base_installable
echo "full_cd/single" > cd_type
echo "Ubuntu Remix" > info
echo "https://rescuezilla.com" > release_notes_url
cd ../..

# Never ship information about the machine that built the ISO image. The build host's /dev is bind-mounted into the
# chroot during the build, so package scripts can see the build host's disks: lvm2's postinst writes metadata backups of
# the build host's LVM volume groups (names, sizes, PV UUIDs) to /etc/lvm/backup/ and /etc/lvm/archive/, and mdadm's
# mkconf can add the build host's RAID arrays to mdadm.conf. (chroot-steps-part-2.sh also removes the LVM metadata
# before generating the initramfs, which copies /etc/lvm/.) The official release builds were unaffected only because
# the GitHub-hosted runners have no LVM volume groups.
rm -rf chroot/etc/lvm/backup/* chroot/etc/lvm/archive/*
if [ -f chroot/etc/mdadm/mdadm.conf ]; then
    sed --in-place '/^ARRAY /d' chroot/etc/mdadm/mdadm.conf
fi
if [ -n "$(find chroot/etc/lvm/backup chroot/etc/lvm/archive -mindepth 1 2>/dev/null)" ]; then
    echo "Error: The build host's LVM metadata is still in chroot/etc/lvm/."
    exit 1
fi
for initrd in chroot/boot/initrd.img-*; do
    # The initrd copied to image/casper/ is one of these
    INITRD_FILE_LIST="$(chroot chroot lsinitramfs "/boot/$(basename "$initrd")")"
    if [[ $? -ne 0 ]] || [ -z "$INITRD_FILE_LIST" ]; then
        echo "Error: Failed to list the files in $initrd."
        exit 1
    fi
    if echo "$INITRD_FILE_LIST" | grep -E "etc/lvm/(backup|archive)/."; then
        echo "Error: The build host's LVM metadata is in $initrd."
        exit 1
    fi
    # The initramfs mdadm hook copies mdadm.conf, and if it has no ARRAY lines it runs mkconf to add every RAID array it
    # can find, which within the chroot are the build host's arrays. Removing ARRAY lines from mdadm.conf can't prevent
    # that, so check the initrd's copy instead (a build host with RAID arrays fails here rather than leaking them).
    INITRD_MDADM_CONF="$(chroot chroot /bin/bash -c 'EXTRACT_DIR=$(mktemp -d) && unmkinitramfs "$1" "$EXTRACT_DIR" && cat "$EXTRACT_DIR"/etc/mdadm/mdadm.conf "$EXTRACT_DIR"/main/etc/mdadm/mdadm.conf 2>/dev/null; rm -rf "$EXTRACT_DIR"' -- "/boot/$(basename "$initrd")")"
    if echo "$INITRD_MDADM_CONF" | grep "^ARRAY"; then
        echo "Error: The build host's RAID arrays are in the mdadm.conf of $initrd."
        exit 1
    fi
done

rm -rf image/casper/filesystem.squashfs "$RESCUEZILLA_ISO_FILENAME"

echo "Compressing squashfs using zstandard (rather than default gzip)."
if  [ "$IS_INTEGRATION_TEST" == "true" ]; then
    echo "Using lowest possible compression level of 1 to speed up compression for debug builds."
    COMPRESSION_LEVEL=1
else
    echo "Using max compression level of 19. The compression time is greatly increased, but the decompression time "
    echo "is the same as gzip (though uses more memory). The benefit is the compression ratio is improved over gzip."
    COMPRESSION_LEVEL=19
fi

mksquashfs chroot image/casper/filesystem.squashfs -comp zstd -b 1M -Xcompression-level "${COMPRESSION_LEVEL}" -e boot -e /sys
printf $(sudo du -sx --block-size=1 chroot | cut -f1) > image/casper/filesystem.size
cd image

# Create unpacked EFI directory
mkdir --parents "$BUILD_DIRECTORY/image/EFI/BOOT/"
# Add the Microsoft-signed EFI Secure Boot shim for AMD64 to the EFI System Partition (ESP). Also renames the shim to be the default bootloader
# so is automatically launched when the UEFI firmware launches this device. Given the target Linux kernel is Canonical-signed, for Secure Boot
# to work the shim needs to be from Ubuntu's `shim-signed` package (which trusts Canonical keys), see below.
if [ "$ARCH" == "amd64" ] || [ "$ARCH" == "i386" ]; then
    copy_bootloader_file /usr/lib/shim/shimx64.efi.signed "$BUILD_DIRECTORY/image/EFI/BOOT/BOOTx64.EFI"
    # Add the Canonical-signed GRUB EFI loader executable for AMD64 to the ESP. This is a small EFI executable which is launched by the shim. It reads
    # the nearby grub.cfg and uses it to access the squashfs-compressed filesystem to read another grub.cfg access other GRUB modules etc.
    #
    # Given the target Linux kernel is Canonical-signed, for Secure Boot to work the shim needs to be from Ubuntu's `grub-efi-amd64-signed package`
    # (which trusts Canonical keys), it will not verify with Debian's `grub-efi-amd64-signed` package (as it trusts Debian's keys, so cannot verify
    # a Canonical-signed kernel)
    copy_bootloader_file /usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed "$BUILD_DIRECTORY/image/EFI/BOOT/grubx64.efi"
    # Deploy the GRUB AMD64 support files, including loadable modules
    copy_bootloader_file /usr/lib/grub/x86_64-efi "$BUILD_DIRECTORY/image/boot/grub/"
elif [[ "$ARCH" == "arm64" ]]; then
    copy_bootloader_file /usr/lib/shim/shimaa64.efi.signed "$BUILD_DIRECTORY/image/EFI/BOOT/BOOTAA64.EFI"
    copy_bootloader_file /usr/lib/grub/arm64-efi-signed/grubaa64.efi.signed "$BUILD_DIRECTORY/image/EFI/BOOT/grubaa64.efi"
    copy_bootloader_file /usr/lib/grub/arm64-efi "$BUILD_DIRECTORY/image/boot/grub/"
else
    echo "Unsupported ARCH for EFI bootloader packaging: $ARCH"
    exit 1
fi

mkdir "$BUILD_DIRECTORY/image/boot/grub/fonts"
# Deploy unicode font
copy_bootloader_file /usr/share/grub/unicode.pf2 "$BUILD_DIRECTORY/image/boot/grub/fonts"

# Copy the GRUB EFI loader executable for i386 (there is no signed GRUB EFI versions available for i386). Multiple EFI bootloaders for different
# CPU architectures can safely co-exist (given the different filenames), with the EFI firmware launching the correctly named executable.
# Also, Bay Trail Intel Atom CPUs apparently have 64-bit CPUs with 32-bit UEFI, so having both i386 and amd64 executable on an amd64 ISO seems good.
if [[ "$ARCH" == "amd64" ]]; then
    copy_bootloader_file /usr/lib/grub/i386-efi/monolithic/grubia32.efi "$BUILD_DIRECTORY/image/EFI/BOOT/BOOTIA32.EFI"
    # Deploy i386 GRUB EFI support files, including loadable modules
    copy_bootloader_file /usr/lib/grub/i386-efi "$BUILD_DIRECTORY/image/boot/grub/"
    # Deploy i386 GRUB non-EFI support files to support El Torito optical disk boot on both i386 and amd64 systems using either ISO architecture variant
    copy_bootloader_file /usr/lib/grub/i386-pc "$BUILD_DIRECTORY/image/boot/grub/"
fi

# Create an EFI System Partition (ESP), by first creating a small blank file then formatting a file as a FAT16 filesystem.
#
# Background: The UEFI firmware on a computer accesses the EFI System Partition, which is a small partition, which is immediately
# after the MBR (on non-removable drives) and launches an executable bootloader (in this case GRUB), which contains the filesystem drivers
# requires to to launch the next stage (in this case accessing the squashfs-compressed root filesystem to the display GRUB menu.
#
# More information on EFI bootloaders available in [1]
#
# [1] https://www.rodsbooks.com/efi-bootloaders/index.html
ESP_FAT_IMAGE="$BUILD_DIRECTORY/image/boot/esp.img"
rm "$ESP_FAT_IMAGE"
# Create an zeroed 6MiB file
dd if=/dev/zero of="$ESP_FAT_IMAGE" count=6 bs=1M
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to create blank file for EFI System Partition."
    exit 1
fi
# Creates a FAT16 filesystem, from the UEFI specification: "The EFI firmware must support the FAT32, FAT16, and FAT12 variants of the EFI
# file system. What variant of EFI FAT to use is defined by the size of the media." and "EFI encompasses the use of FAT32 for a system
# partition, and FAT12 or FAT16 for removable media." (from https://uefi.org/sites/default/files/resources/UEFI_Spec_2_8_final.pdf)
mkfs.msdos "$ESP_FAT_IMAGE"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to create MSDOS filesystem for EFI System Partition (ESP)."
    exit 1
fi

# Pack the EFI subdirectory in the "unpacked" EFI System Partition (ESP) temporary directory *into* [1] the FAT16 filesystem image to form the
# completed ESP (EFI System Partition) image.
# [1] See https://en.wikipedia.org/wiki/Mtools#Usage for more information.
mcopy -s -i "$ESP_FAT_IMAGE" "$BUILD_DIRECTORY/image/EFI" ::
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to pack EFI System Partition directory structure into FAT filesystem."
    exit 1
fi
# TODO: Delete the unpacked EFI/ directory. Currently it's still required because while EFI System Partition is correctly accessed and launched by
# all EFI firmware that has been tested, for some reason GRUB still tries to load (cd0)/EFI/ubuntu/grub.cfg from the ISO9660 filesystem, rather
# than loading the same file from the within the EFI system partition. Keeping the directory has no negative impact on the enduser except a
# few wasted megabytes.

# Generate the i386 CD-ROM/USB drive El Torito boot image (used for both AMD64/i386 CD-ROM boot) and save it in the ISO image filesystem
# TODO: Reduce number of GRUB modules to the absolute bare minimum.
if [ "$ARCH" == "amd64" ] || [ "$ARCH" == "i386" ]; then
    # Run within BOOTLOADER_ROOT (when given), so the grub-mkimage tool is the same GRUB version as the modules it reads
    if [ -n "$BOOTLOADER_ROOT" ]; then
        GRUB_MKIMAGE=(chroot "$BOOTLOADER_ROOT" grub-mkimage)
        ELTORITO_IMG_OUTPUT="/tmp/grub.eltorito.bootstrap.img"
    else
        GRUB_MKIMAGE=(grub-mkimage)
        ELTORITO_IMG_OUTPUT="$BUILD_DIRECTORY/image/boot/grub/grub.eltorito.bootstrap.img"
    fi
    "${GRUB_MKIMAGE[@]}" --format i386-pc-eltorito --output "$ELTORITO_IMG_OUTPUT" --compression auto --prefix /boot/grub boot linux search normal configfile part_gpt fat iso9660 biosdisk test keystatus gfxmenu regexp probe efiemu all_video gfxterm font echo read ls cat png jpeg halt reboot part_msdos biosdisk
    RET=$?
    if [[ $RET -eq 0 ]] && [ -n "$BOOTLOADER_ROOT" ]; then
        mv "$BOOTLOADER_ROOT$ELTORITO_IMG_OUTPUT" "$BUILD_DIRECTORY/image/boot/grub/grub.eltorito.bootstrap.img"
        RET=$?
    fi
    if [[ $RET -ne 0 ]]; then
        echo "Error: Failed to create the GRUB bootstrap image required for El Torito CD-ROM boot."
        exit 1
    fi
fi

# Pack the 'image' subdirectory to become a bootable ISO 9660 image using xorrisofs (which is "xorriso" but using the mkisofs/genisoimage
# compatibility mode).
#
# Constructing bootable ISO 9660 images is likely to be very esoteric knowledge for most developers reading this, so to better understand
# how it works, here is a quick reference/glossary:
#
# * ISO9660 is a filesystem commonly used on DVDs/CDs (though the filesystem UDF is also widely used on DVDs, and also used with Blu-Ray).
# * The goal here is to create a bootable ISO9660 image that works as a USB stick on legacy BIOS (MBR partition table), EFI (including Secure Boot),
#   and CD boot (El Torito boot catalog).
# * "EFI systems normally boot from optical discs by reading a FAT image file in El Torito format and treating that file as an ESP". This is in
#   contrast to the typical hard drive where the EFI partition resides on the disk rather than as an filesystem image file.
# * Historically, ISO9660 images were commonly created by mkisofs. mkisofs is no longer maintained. Debian repositories contain a fork of mkisofs named
#   genisoimage (forked in 2006), but it too is no longer developed (no bug fixes or features). Fortunately, xorriso is a command-line utility which is
#   maintained, widely available, and provides a compatibility mode for mkisofs' much clearer and higher-level command-line usage. While this
#   compatibility mode is accessible by launching xorriso with the "-as mkisofs" argument, the alternate executable xorrisofs achieves the same goal
#   more conveniently and with its own manpage.
# * The ISO9660 specification has had a number of extensions over the years. They are important to better understand xorrisofs command-line arguments:
#   * Rock Ridge added POSIX-style attributes (eg, ownership) and was developed in the early 1990s (named after a fictional town from a 1974 movie)
#   * Joliet reduced filename restrictions and was released by Microsoft in the mid-1990s
#   * El Torito is the CD-ROM boot record specification, which was released in 1995 (named after the restaurant it was supposedly defined in)
#   * An ISO 9660 filesystem can contain an MBR (Master Boot Record), ESP (EFI System Partition) and GPT (GUID Partition Table) without hampering the
#     (up-to 63) El Torito boot records. The MBR/GPT is stored in the first 32KiB of the filesystem. For developers familiar to hard drive layouts,
#     it may seem like a strange concept to have the MBR partition table stored within filesystem, rather than before the filesystem definition.
#
# Note: `man xorriso` is not at all relevant here. Instead, use `man xorrisofs` for more information on the arguments below. Also please note xorrisofs
#       specifies long-options sometimes with single-dash but other times with two dashes.
xorrisofs_args=(
               # Output image path
               --output "$BUILD_DIRECTORY/$RESCUEZILLA_ISO_FILENAME"
               # Set filesystem volume ID
               --volid "Rescuezilla"
               # "Enable Rock Ridge and set user and group id of all files in the ISO image to 0." (prevents files in the ISO image using uid/gid of
               # the user running the build. Also "Grant r-permissions to all. Deny all w-permissions. If any x-permission is set, grant x-permission to all.
               # Remove s-bit and t-bit". This does not affect the Linux root filesystem as it is squashfs-compressed so carries its own file attributes.
               -rational-rock
               # "Enable the production of an additional Joliet directory tree along with the ISO 9660 Rock Ridge tree".
               -joliet
               # "Allow up to 31 characters in ISO file names"
               -full-iso9660-filenames
               # Use contents of the specified directory as the ISO filesystem root
               "$BUILD_DIRECTORY/image/"
             )
if [ "$ARCH" == "amd64" ] || [ "$ARCH" == "i386" ]; then
    xorrisofs_args+=(
                     # Installs GRUB2 into the Master Boot Record (MBR) present within the ISO9660 "System Area", in order to support for disk boot
                     # via legacy BIOS (eg, bootable USB sticks), while maintaining CD-ROM boot
                     --grub2-mbr "$(bootloader_file /usr/lib/grub/i386-pc/boot_hybrid.img)"
                     # Specifies a boot image (using path relative to the ISO filesystem root) in the current entry of the El Torito catalog, and mark it
                     # as bootable on legacy BIOS. This executable is 32-bit, but can load 64-bit systems.
                     -eltorito-boot boot/grub/grub.eltorito.bootstrap.img
                     # "Overwrite bytes 2548 to 2555 in the current boot image by the address" of the above boot image
                     --grub2-boot-info
                     # Don't emulate floppy disk when loading this El Torito boot image (to avoid requiring image exactly "1.2, 1.44or 2.88 Mb" in size)
                     -no-emul-boot
                     # Publishes El Torito boot catalog as datafile on the ISO. This file "is not significant for the booting PC-BIOS or EFI,
                     # but it may later be read by other programs in order to learn about the available boot images"
                     -eltorito-catalog boot/boot.cat
                     # "Specifies the number of "virtual" (512-byte) sectors to load in no-emulation mode. The default is to load the entire boot file."
                     -boot-load-size 4
                     # Patches the legacy BIOS boot image (specified above with -b above) with a 56-byte "boot information table". This is supposedly
                     # important for MBR legacy boot, and is used in examples across the internet. It populates the "Block address of the Primary Volume
                     # Descriptor, block address of the boot image file, size of the boot image file"
                     -boot-info-table
                     # Specifies a boot image file (using path relative to the ISO filesystem root) to be mentioned in the current entry of the El Torito
                     # boot catalog and mark suitable as EFI.
                     --efi-boot "boot/esp.img"
                     # Exposes the EFI System Partition (ESP) image (specified above) in the GPT (GUID Partition Table) the ESP. In other words, exposes
                     # the FAT partition that a computer's EFI firmware reads when booting from a USB stick (as opposed to the optical media case which boots
                     # using EFI by reading the ESP from an image file)
                     -efi-boot-part --efi-boot-image
                    )

    # Create ISO image (part 1/4), with --boot-info-table argument modifying the El Torito boot image used for legacy BIOS booting (see comment above)
    xorrisofs "${xorrisofs_args[@]}"

    # Extract from the ISO image the El Torito boot image used for legacy BIOS booting, as it has been modified by --boot-info-table (part 2/4)
    TEMP_MOUNT_DIR=$(mktemp --directory --suffix $RESCUEZILLA_ISO_FILENAME.temp.mount.dir)
    mount "$BUILD_DIRECTORY/$RESCUEZILLA_ISO_FILENAME" "$TEMP_MOUNT_DIR"
    cp "$TEMP_MOUNT_DIR/boot/grub/grub.eltorito.bootstrap.img" "$BUILD_DIRECTORY/image/boot/grub/grub.eltorito.bootstrap.img"
    umount $TEMP_MOUNT_DIR
    rmdir $TEMP_MOUNT_DIR

elif [[ "$ARCH" == "arm64" ]]; then
    xorrisofs_args+=(
                     # UEFI boot support from the EFI System Partition image.
                     --efi-boot "boot/esp.img"
                     -efi-boot-part --efi-boot-image
                    )
else
    echo "Unsupported ARCH for xorrisofs build: $ARCH"
    exit 1
fi

# Generate an md5sum of all files, including the MBR boot image now modified by --boot-info-table. (part 3/4)
find . -type f -print0 | xargs -0 md5sum | grep -v "./md5sum.txt" > md5sum.txt

# Create ISO image (part 4/4), the --boot-info-table modification already having been made to the MBR boot image, and md5sum capturing this correctly
xorrisofs "${xorrisofs_args[@]}"

cd "$BUILD_DIRECTORY"
mv "$BUILD_DIRECTORY/$RESCUEZILLA_ISO_FILENAME" ../

