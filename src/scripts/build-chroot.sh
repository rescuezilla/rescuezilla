#!/bin/bash
#
# Compiles third-party software (eg, sfdisk, partclone, partclone-nbd) within a "build chroot": a minimal root
# filesystem of the same Ubuntu release and CPU architecture as the ISO image being built, rather than within the
# build host (eg, the Docker container). The compiled binaries then link against exactly the shared libraries the ISO
# image provides (task #150). For example, binaries compiled within an Ubuntu 24.04 (Noble) container link against
# libntfs-3g.so.89, which Ubuntu 26.10 (Stonking) doesn't provide (it has libntfs-3g.so.90).
#
# The build chroot is created once (debootstrap plus the packages listed in src/scripts/build-chroot-deps/$CODENAME,
# and in src/scripts/build-chroot-deps/$CODENAME.$ARCH if it exists) and reused by later builds, until the build
# directory is deleted (eg, 'make clean-build-dir').
#
# The build chroot's CPU architecture may differ from the build host's (eg, ARCH=arm64 on an AMD64 host). The host
# kernel then runs the build chroot's executables through QEMU user-mode emulation, which requires a binfmt_misc
# handler registered with the 'F' (fix binary) flag, so the emulator works within the chroot without being copied in.
# On Debian/Ubuntu hosts, the 'qemu-user-static' package registers it. A recent QEMU is needed: QEMU 7.2 (Debian 12
# Bookworm) cannot run Ubuntu 26.10 (Stonking)'s ARM64 'tar' ("Cannot open: Function not implemented"), whereas QEMU
# 10.0 (Debian 13 Trixie, or bookworm-backports) works.
#
# Usage (as root, normally via the Makefile): CODENAME=stonking ARCH=amd64 build-chroot.sh <make target>...
#
# The given Makefile targets are run within the build chroot, and the files they produce in the ISO image's chroot
# folder (eg, partclone_*.deb) are copied into the real ISO image's chroot folder.

set -x

CODENAME="${CODENAME:-INVALID}"
ARCH="${ARCH:-INVALID}"
URL="INVALID"
MAKE_TARGETS=("$@")

BASEDIR="$(git rev-parse --show-toplevel)"
BASE_BUILD_DIRECTORY=$(readlink -f "${BASE_BUILD_DIRECTORY:-$BASEDIR/build}")
BUILD_CHROOT_DIRECTORY="$BASE_BUILD_DIRECTORY/$CODENAME.$ARCH.build-chroot"
# Named 'chroot' so that 'make clean-build-dir' unmounts its bind mounts, as it does for the ISO image's chroot
BUILD_CHROOT="$BUILD_CHROOT_DIRECTORY/chroot"
ISO_CHROOT="$BASE_BUILD_DIRECTORY/$CODENAME.$ARCH/chroot"
DEPS_FILE="$BASEDIR/src/scripts/build-chroot-deps/$CODENAME"
# Optional CPU architecture specific packages (eg, boot loader packages)
ARCH_DEPS_FILE="$BASEDIR/src/scripts/build-chroot-deps/$CODENAME.$ARCH"
# Folder within the build chroot the sources are copied into
CHROOT_SRC_DIR="/rescuezilla"

# Same package cache as build.sh, so the build chroot reuses the ISO image's cached debootstrap packages
PKG_CACHE_DIRECTORY=${PKG_CACHE_DIRECTORY:-pkg.cache}
DEBOOTSTRAP_SCRIPT_DIRECTORY=${BASEDIR}/src/third-party/debootstrap
DEBOOTSTRAP_CACHE_DIRECTORY=debootstrap.$CODENAME.$ARCH

if [[ $EUID -ne 0 ]]; then
   echo "This script must be run as root. Please consult build instructions."
   exit 1
fi
if [[ ${#MAKE_TARGETS[@]} -eq 0 ]]; then
   echo "Usage: CODENAME=<codename> ARCH=<arch> $0 <make target>..."
   exit 1
fi
if [ ! -f "$DEPS_FILE" ]; then
   echo "Missing build chroot package list: $DEPS_FILE"
   exit 1
fi

# The full package list: the release's packages, plus the architecture-specific ones if any
function list_packages() {
    cat "$DEPS_FILE"
    if [ -f "$ARCH_DEPS_FILE" ]; then
        cat "$ARCH_DEPS_FILE"
    fi
}

# A build chroot of a different CPU architecture can only run if the host kernel can run its executables
HOST_ARCH=$(dpkg --print-architecture)
if [ "$ARCH" != "$HOST_ARCH" ] && ! { [ "$ARCH" == "i386" ] && [ "$HOST_ARCH" == "amd64" ]; }; then
    QEMU_ARCH="$ARCH"
    if [ "$ARCH" == "arm64" ]; then
        QEMU_ARCH="aarch64"
    fi
    BINFMT_HANDLER="/proc/sys/fs/binfmt_misc/qemu-$QEMU_ARCH"
    # Within a Docker container the binfmt_misc filesystem usually isn't mounted, although the kernel still uses the
    # host's handlers. Mount it (read-only use: only to check the handler) so the check below sees them.
    if ! mountpoint --quiet /proc/sys/fs/binfmt_misc; then
        mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
    fi
    if [ ! -f "$BINFMT_HANDLER" ] || ! grep --quiet "^enabled" "$BINFMT_HANDLER" || ! grep --quiet "^flags:.*F" "$BINFMT_HANDLER"; then
        echo "Error: Building an $ARCH build chroot on this $HOST_ARCH host requires an enabled binfmt_misc handler"
        echo "($BINFMT_HANDLER) with the F flag, so the kernel runs $ARCH executables through QEMU user-mode emulation."
        echo "On a Debian/Ubuntu host, install the 'qemu-user-static' package (on the host, not within a container)."
        exit 1
    fi
    echo "Building an $ARCH build chroot on a $HOST_ARCH host, using QEMU user-mode emulation ($BINFMT_HANDLER)"
fi

source "$BASEDIR/src/scripts/lib.sh"
identify_sources_url_old_release_or_port

# Run from the repository root, as build.sh does, since PKG_CACHE_DIRECTORY is a relative path
cd "$BASEDIR"

function unmount_build_chroot() {
    for mount_point in dev/pts dev proc sys; do
        if mountpoint --quiet "$BUILD_CHROOT/$mount_point"; then
            umount "$BUILD_CHROOT/$mount_point"
        fi
    done
}

function mount_build_chroot() {
    mount --bind /dev "$BUILD_CHROOT/dev"
    mount --bind /dev/pts "$BUILD_CHROOT/dev/pts"
    mount -t proc proc "$BUILD_CHROOT/proc"
    mount -t sysfs sysfs "$BUILD_CHROOT/sys"
}
trap unmount_build_chroot EXIT

# Create the build chroot, unless a previous build already completed it
if [ ! -f "$BUILD_CHROOT_DIRECTORY/complete" ]; then
    unmount_build_chroot
    # Never delete anything while something is still mounted within the folder
    if findmnt --raw --noheadings --output TARGET | grep --quiet "^$BUILD_CHROOT_DIRECTORY/"; then
        echo "Error: $BUILD_CHROOT_DIRECTORY still has mounts within it, not deleting it."
        exit 1
    fi
    rm -rf "$BUILD_CHROOT_DIRECTORY"
    mkdir -p "$BUILD_CHROOT"

    debootstrap_rootfs "$BUILD_CHROOT"
    chmod 1777 "$BUILD_CHROOT/tmp/"

    # Apt sources: the same as the ISO image's, without backports and proposed (only stable packages are needed)
    grep -v -E 'backports|proposed' "$BASEDIR/src/livecd/chroot/etc/apt/sources.list" \
        | sed -e "s/CODENAME_SUBSTITUTE/$CODENAME/g" -e "s|URL_SUBSTITUTE|$URL|g" > "$BUILD_CHROOT/etc/apt/sources.list"
    touch "$BUILD_CHROOT_DIRECTORY/complete"
fi

# Install the build chroot's packages, again whenever the package list has changed since they were last installed
INSTALLED_DEPS_FILE="$BUILD_CHROOT_DIRECTORY/installed-packages"
if ! list_packages | cmp --silent - "$INSTALLED_DEPS_FILE"; then
    cp /etc/resolv.conf "$BUILD_CHROOT/etc/resolv.conf"
    mount_build_chroot
    PACKAGES=$(list_packages | grep -v -E '^\s*(#|$)' | tr '\n' ' ')
    chroot "$BUILD_CHROOT" /bin/bash -c "apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends $PACKAGES"
    if [[ $? -ne 0 ]]; then
        echo "Error: Failed to install the build chroot's packages."
        exit 1
    fi
    unmount_build_chroot
    list_packages > "$INSTALLED_DEPS_FILE"
fi

# Copy (rather than bind-mount) the sources into the build chroot, so that deleting the build directory can never
# delete the repository itself through a leftover bind mount. The sources are small (tens of MB).
rm -rf "${BUILD_CHROOT:?}${CHROOT_SRC_DIR}"
mkdir -p "$BUILD_CHROOT$CHROOT_SRC_DIR/src/scripts/mk" "$BUILD_CHROOT$CHROOT_SRC_DIR/src/third-party"
cp "$BASEDIR/Makefile" "$BUILD_CHROOT$CHROOT_SRC_DIR/"
cp "$BASEDIR"/src/scripts/mk/*.mk "$BUILD_CHROOT$CHROOT_SRC_DIR/src/scripts/mk/"
for source in util-linux partclone-latest partclone-nbd; do
    rsync --archive --exclude=.git "$BASEDIR/src/third-party/$source" "$BUILD_CHROOT$CHROOT_SRC_DIR/src/third-party/"
    if [[ $? -ne 0 ]]; then
        echo "Error: Failed to copy $source into the build chroot."
        exit 1
    fi
done
# util-linux derives its version string from git, which isn't copied, so record the version the same way it would.
(cd "$BASEDIR/src/third-party/util-linux" && ./tools/git-version-gen .tarball-version) \
    > "$BUILD_CHROOT$CHROOT_SRC_DIR/src/third-party/util-linux/.tarball-version"

mount_build_chroot
chroot "$BUILD_CHROOT" /bin/bash -c "cd $CHROOT_SRC_DIR && make ${MAKE_TARGETS[*]} CODENAME=$CODENAME ARCH=$ARCH BASE_BUILD_DIRECTORY=$CHROOT_SRC_DIR/build"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to compile ${MAKE_TARGETS[*]} within the build chroot."
    exit 1
fi
unmount_build_chroot

# Copy what the targets produced for the ISO image's chroot (eg, partclone_*.deb, sfdisk) into the real one
mkdir -p "$ISO_CHROOT"
rsync --archive "$BUILD_CHROOT$CHROOT_SRC_DIR/build/$CODENAME.$ARCH/chroot/" "$ISO_CHROOT/"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to copy the compiled files into $ISO_CHROOT."
    exit 1
fi
echo "Compiled within the $CODENAME build chroot:"
find "$BUILD_CHROOT$CHROOT_SRC_DIR/build/$CODENAME.$ARCH/chroot/" -type f
