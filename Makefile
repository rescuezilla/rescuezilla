.DEFAULT_GOAL := plucky
.PHONY: all \
	focal \
	jammy \
	oracular \
	plucky \
	questing \
	resolute \
	stonking \
	noble \
	noble-arm64 \
	stonking-arm64 \
	bionic-i386 \
	deb \
	sfdisk.v2.20.1.amd64 \
	partclone.restore.v0.2.43.amd64 \
	partclone-latest \
	partclone-utils \
	partclone-nbd \
	build-chroot-compile \
	install \
	test integration-test \
	clean-build-dir \
	clean \
	clean-all \
	docker-bash \
	docker-shell

# Include Python tooling makefile
include src/scripts/mk/python.mk

# FIXME: Properly specify the build artifacts to allow the GNU make to actually be smart about what gets built and when.
# FIXME: This lack of specifying dependency graph means requires eg, `make focal` and `make lunar` has to be done as separate invocations
#        and things get recompiled when they don't need to be etc.
# TODO:  Read the GNU make manual: https://www.gnu.org/software/make/manual/html_node/index.html and update this Makefile accordingly.
#
# FIXME: Somewhat related -- Improve build environment's ability to compile software (https://github.com/rescuezilla/rescuezilla/issues/150)

BASE_BUILD_DIRECTORY ?= $(shell pwd)/build
ARCH ?= amd64

# Set shell to bash, so can use 'pipefail' to cause Make to exit when certain commands below (that pipe into tee) fails
SHELL=/bin/bash

all: focal

buildscripts = src/scripts/build.sh src/scripts/chroot-steps-part-1.sh src/scripts/chroot-steps-part-2.sh

# ISO image based on Ubuntu 20.04 Focal LTS (Long Term Support) 64bit
focal: CODENAME=focal
export ARCH CODENAME
focal: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh

jammy: CODENAME=jammy
export ARCH CODENAME
jammy: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh	

oracular: CODENAME=oracular
export ARCH CODENAME
oracular: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh	

plucky: CODENAME=plucky
export ARCH CODENAME
plucky: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh	

questing: ARCH=amd64
questing: CODENAME=questing
export ARCH CODENAME
questing: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh

resolute: ARCH=amd64
resolute: CODENAME=resolute
export ARCH CODENAME
resolute: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh

stonking: ARCH=amd64
stonking: CODENAME=stonking
stonking: BUILD_CHROOT_TARGETS=sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd
export ARCH CODENAME
# Compiles sfdisk, partclone and partclone-nbd within a build chroot of Ubuntu 26.10 (Stonking) itself rather than the
# Docker container, so they link against Stonking's shared libraries (#150). See src/scripts/build-chroot.sh.
# Also copies the boot loader files (GRUB, shim, memtest86+) from that build chroot rather than the Docker container (#59)
stonking: deb build-chroot-compile $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) BOOTLOADER_ROOT=$(abspath $(BASE_BUILD_DIRECTORY))/$(CODENAME).$(ARCH).build-chroot/chroot /usr/bin/time ./src/scripts/build.sh

# Ubuntu 26.10 (Stonking) for ARM64, also compiled within (and taking its boot loader files from) a Stonking build chroot,
# but of ARM64. On an AMD64 build host, the ARM64 build chroot needs the host kernel to run ARM64 executables through
# QEMU user-mode emulation (eg, Debian/Ubuntu's 'qemu-user-static' package registers the binfmt_misc handler). The
# old sfdisk v2.20.1 is AMD64 only, as for noble-arm64.
stonking-arm64: ARCH=arm64
stonking-arm64: CODENAME=stonking
stonking-arm64: BUILD_CHROOT_TARGETS=partclone-latest partclone-nbd
export ARCH CODENAME
stonking-arm64: deb build-chroot-compile $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) BOOTLOADER_ROOT=$(abspath $(BASE_BUILD_DIRECTORY))/$(CODENAME).$(ARCH).build-chroot/chroot /usr/bin/time ./src/scripts/build.sh

# Runs the third-party compile targets (BUILD_CHROOT_TARGETS) within a build chroot of the ISO image's Ubuntu release
# and CPU architecture (CODENAME, ARCH and BUILD_CHROOT_TARGETS are set by the ISO image's target, eg 'stonking')
build-chroot-compile:
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) ./src/scripts/build-chroot.sh $(BUILD_CHROOT_TARGETS)

# Note: Ubuntu 24.04 (Long Term Support) won't be released until around April 2024, as per the version string
# Kept here as the unreleased version can be built and used as a kind of pre-alpha release
noble: CODENAME=noble
export ARCH CODENAME
noble: deb sfdisk.v2.20.1.amd64 partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh	

# Test
noble-arm64: CODENAME=noble
noble-arm64: ARCH=arm64
export ARCH CODENAME
noble-arm64: deb partclone-latest partclone-nbd $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh	

# ISO image based on Ubuntu 18.04 Bionic LTS (Long Term Support) 32bit (the last 32bit/i386 Ubuntu LTS release)
bionic-i386: ARCH=i386
bionic-i386: CODENAME=bionic
export ARCH CODENAME
bionic-i386: deb $(buildscripts)
	BASE_BUILD_DIRECTORY=$(BASE_BUILD_DIRECTORY) /usr/bin/time ./src/scripts/build.sh

deb: DEB_BUILD_DIR=$(abspath $(BASE_BUILD_DIRECTORY))/deb
deb:
	mkdir --parents $(DEB_BUILD_DIR)
	cd src/apps/rescuezilla/ && DEB_BUILD_DIR=$(DEB_BUILD_DIR) $(MAKE) && mv $(DEB_BUILD_DIR)/rescuezilla_*.deb  $(DEB_BUILD_DIR)/../
	cd src/apps/graphical-shutdown/ && DEB_BUILD_DIR=$(DEB_BUILD_DIR) $(MAKE) && mv $(DEB_BUILD_DIR)/graphical-shutdown_*.deb  $(DEB_BUILD_DIR)/../

# Build AMD64 binaries for the version of 'sfdisk' and 'partclone' used on Redo Backup v1.0.4, to maximize backwards compatibility
# when restoring backups created with Redo Backup v1.0.4, because both those applications appear to have broken backwards compatibility. [1]
#
# Note: For Rescuezilla i386, simply version controlling the exact binary used by Redo Backup v1.0.4 (originally from Ubuntu 12.04) has been
# sufficient to achieve working backwards compatibility in all test cases so far.
#
# [1] For full details, see: https://github.com/rescuezilla/rescuezilla/issues/77

sfdisk.v2.20.1.amd64: SRC_DIR=$(shell pwd)/src/third-party/util-linux
sfdisk.v2.20.1.amd64: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
sfdisk.v2.20.1.amd64: UTIL_LINUX_BUILD_DIR=$(AMD64_BUILD_DIR)/util-linux
sfdisk.v2.20.1.amd64:
	mkdir --parents $(UTIL_LINUX_BUILD_DIR) $(AMD64_BUILD_DIR)/chroot/usr/sbin/
	cd $(UTIL_LINUX_BUILD_DIR) && $(SRC_DIR)/autogen.sh
	cd $(UTIL_LINUX_BUILD_DIR) && $(SRC_DIR)/configure --without-ncurses
	# Only build sfdisk (and the internal library it links against), not all of util-linux. Unrelated parts of this old
	# util-linux fail to compile with newer toolchains (eg, sys-utils/dmesg.c on Ubuntu 26.10 Stonking's GCC 15).
	cd $(UTIL_LINUX_BUILD_DIR) && make -C lib && make -C fdisk sfdisk
	mv $(UTIL_LINUX_BUILD_DIR)/fdisk/sfdisk $(AMD64_BUILD_DIR)/chroot/usr/sbin/sfdisk.v2.20.1.64bit

partclone.restore.v0.2.43.amd64: SRC_DIR=$(shell pwd)/src/third-party/partclone.v0.2.43
partclone.restore.v0.2.43.amd64: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
partclone.restore.v0.2.43.amd64: PARTCLONE_BUILD_DIR=$(AMD64_BUILD_DIR)/partclone.v0.2.43
partclone.restore.v0.2.43.amd64:
	mkdir --parents $(PARTCLONE_BUILD_DIR) $(AMD64_BUILD_DIR)/chroot/usr/sbin/
	# Builds partclone v0.2.43, but disables support for the following filesystems: XFS, reiserfs, UFS, VMFS and JFS.
	# Building with these filesystems fails, apparently because partclone uses patched versions of: xfsprogs,
	# progsreiserfs, reiser4progs, ufsutils, vmfs-tools and jfsutils [1].
	#
	# Fortunately, Redo Backup v1.0.4 does not contain the partclone binaries for these filesystems,
	# /usr/sbin/partclone.{xfs,reiserfs,ufs,vmfs,jfs}, so the inability for the partclone.restore.v0.2.43 executable
	# being built to restore those filesystems does not adversely affect Rescuezilla providing complete backwards
	# compatibility. Notably, Redo Backup v1.0.4 supports reiser4 (not to be confused with reiserfs), and
	# reiser4 / reiser4progs *is* part of the list of dependencies which partclone patches. However, a minor fix to
	# some broken build script logic was all that was needed for partclone v0.2.43 to build with reiser4 support.
	#
	# Thus, the partclone.restore v0.2.43 appears to able to provide full backwards compatibility on AMD64 builds for
	# backups made with Redo Backup v1.0.4. [2]
	#
	# [1] https://free.nchc.org.tw/drbl-core/pool/drbl/dev/
	# [2] For complete details, see: https://github.com/rescuezilla/rescuezilla/issues/77
	cd $(PARTCLONE_BUILD_DIR) && $(SRC_DIR)/configure --enable-static --enable-extfs --enable-reiser4 --enable-hfsp --enable-fat --enable-ntfs --enable-btrfs
	cd $(PARTCLONE_BUILD_DIR) && make
	mv $(PARTCLONE_BUILD_DIR)/src/partclone.restore $(AMD64_BUILD_DIR)/chroot/usr/sbin/partclone.restore.v0.2.43.64bit
	# FIXME: Building out-of-tree modifies two files in the source directory during the TravisCI docker build (but works fine on a local build)
	cd $(SRC_DIR) && git checkout -- config.h.in configure

partclone-latest: SRC_DIR=$(shell pwd)/src/third-party/partclone-latest
partclone-latest: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
partclone-latest: PARTCLONE_LATEST_BUILD_DIR=$(AMD64_BUILD_DIR)/partclone-latest
partclone-latest: PARTCLONE_PKG_VERSION=0.3.55
partclone-latest:
	# DANGER: Deletes build folder recursively. This can end very badly if a variable is not defined correctly.
	# TODO: FIX THIS
	rm -rf $(PARTCLONE_LATEST_BUILD_DIR)
	mkdir --parents $(PARTCLONE_LATEST_BUILD_DIR) $(AMD64_BUILD_DIR)/chroot/
	# TODO: Remove need to copy the source folder to destination
	rsync -rP "$(SRC_DIR)/" "$(PARTCLONE_LATEST_BUILD_DIR)/"
	# Since it's a cloned folder of a git repository, it's also needs git safe.directory
	git config --global --add safe.directory "$(PARTCLONE_LATEST_BUILD_DIR)"
	cd $(PARTCLONE_LATEST_BUILD_DIR) && autoreconf -i
	cd $(PARTCLONE_LATEST_BUILD_DIR) && ./configure --enable-ncursesw --enable-static --enable-extfs --enable-reiser4 --enable-ntfs --enable-fat --enable-exfat --enable-hfsp --enable-apfs --enable-btrfs --enable-minix --enable-f2fs --enable-nilfs2 --with-bashcompdir=no
	cd $(PARTCLONE_LATEST_BUILD_DIR) && make
	# Create deb package from a standard Makefile's `make install` using the checkinstall tool (for cleaner uninstall)
	cd $(PARTCLONE_LATEST_BUILD_DIR) && checkinstall --install=no --pkgname partclone --pkgversion $(PARTCLONE_PKG_VERSION) --pkgrelease 1 --maintainer 'rescuezilla@gmail.com' -D --default  make install
	mv $(PARTCLONE_LATEST_BUILD_DIR)/partclone_$(PARTCLONE_PKG_VERSION)-1_$(ARCH).deb $(AMD64_BUILD_DIR)/chroot/

# Builds partclone-utils, which contains some very useful utilities for working with partclone images.
partclone-utils: SRC_DIR=$(shell pwd)/src/third-party/partclone-utils
partclone-utils: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
partclone-utils: PARTCLONE_UTILS_BUILD_DIR=$(AMD64_BUILD_DIR)/partclone-utils
partclone-utils:
	mkdir --parents $(PARTCLONE_UTILS_BUILD_DIR) $(AMD64_BUILD_DIR)/chroot/
	# FIXME: Want to build out-of-tree (in a build folder), but autotools doesn't make this easy like CMake, so copy the entire source folder to be the build folder.
	cp -r $(SRC_DIR)/* $(PARTCLONE_UTILS_BUILD_DIR)
	cd $(PARTCLONE_UTILS_BUILD_DIR) && autoreconf -i
	cd $(PARTCLONE_UTILS_BUILD_DIR) && ./configure
	# Create deb package from a standard Makefile's `make install` using the checkinstall tool (for cleaner uninstall)
	cd $(PARTCLONE_UTILS_BUILD_DIR) && checkinstall --install=no --pkgname partclone-utils --pkgversion 0.4.2 --pkgrelease 1 --maintainer 'rescuezilla@gmail.com' -D --default  make install
	mv $(PARTCLONE_UTILS_BUILD_DIR)/partclone-utils_0.4.2-1_$(ARCH).deb $(AMD64_BUILD_DIR)/chroot/

# Builds partclone-nbd, a competitor project to partclone-utils that's also able to mount partclone images.
partclone-nbd: SRC_DIR=$(shell pwd)/src/third-party/partclone-nbd
partclone-nbd: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
# Built per-release, as the binary links against the release's shared libraries
partclone-nbd: PARTCLONE_NBD_BUILD_DIR=$(AMD64_BUILD_DIR)/partclone-nbd
partclone-nbd:
	mkdir --parents $(PARTCLONE_NBD_BUILD_DIR) $(AMD64_BUILD_DIR)/chroot/
	# Create build scripts with cmake
	# CMAKE_POLICY_VERSION_MINIMUM is required by CMake 4+ (eg, Ubuntu 26.10 Stonking), which removed compatibility
	# with partclone-nbd's cmake_minimum_required(VERSION 3.1). It's ignored by older CMake versions.
	cd $(PARTCLONE_NBD_BUILD_DIR) && cmake -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ${SRC_DIR}
	# Compile and package DEB. Override the user-managed /opt target installation directory with /usr/local since
	# build scripts constitutes the system administrator of the operating system being constructed so /opt is less appropriate
	cd $(PARTCLONE_NBD_BUILD_DIR) && cpack -D CPACK_PACKAGING_INSTALL_PREFIX="/usr/local" -G DEB
	mv $(PARTCLONE_NBD_BUILD_DIR)/_packages/partclone-nbd_0.0.4_$(ARCH).deb $(AMD64_BUILD_DIR)/chroot/

clean-build-dir:
	$(info * Unmounting chroot bind mounts)
	for dir in "$(BASE_BUILD_DIRECTORY)"/*; do \
          umount $$dir/chroot/dev/pts || true ; \
          umount $$dir/chroot/dev/    || true ; \
          umount $$dir/chroot/proc/partitions || true ; \
          umount $$dir/chroot/proc/   || true ; \
          umount $$dir/chroot/sys/firmware/efi/efivars || true ; \
          umount $$dir/chroot/sys/    || true ; \
        done
	$(info * Deleting $(BASE_BUILD_DIRECTORY)/ directory)
	# Never delete the build directory while anything is still mounted within it, as 'rm' would delete through the mount
	if findmnt --raw --noheadings --output TARGET | grep --quiet "^$(abspath $(BASE_BUILD_DIRECTORY))/"; then \
          echo "Error: Still mounted within $(BASE_BUILD_DIRECTORY), not deleting it:" ; \
          findmnt --raw --noheadings --output TARGET | grep "^$(abspath $(BASE_BUILD_DIRECTORY))/" ; \
          exit 1 ; \
        fi
	rm -rf "$(BASE_BUILD_DIRECTORY)"

# Print git status for all git submodules, to help debug when the working directory is non-pristine.
status: UTIL_LINUX_SRC_DIR=$(shell pwd)/src/third-party/util-linux
status: PARTCLONE_SRC_DIR=$(shell pwd)/src/third-party/partclone-latest
status:
	$(info * Top level Rescuezilla git status.)
	git status
	$(info * util-linux git submodule status.)
	cd $(UTIL_LINUX_SRC_DIR) && git status
	$(info * partclone git submodule status.)
	cd $(PARTCLONE_SRC_DIR) && git status

install: AMD64_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/$(CODENAME).$(ARCH)
install: PARTCLONE_NBD_BUILD_DIR=$(AMD64_BUILD_DIR)/partclone-nbd
install: DEB_BUILD_DIR=$(BASE_BUILD_DIRECTORY)/deb
install: partclone-nbd deb
	DEBIAN_FRONTEND=noninteractive gdebi --non-interactive $(AMD64_BUILD_DIR)/chroot/partclone-nbd_0.0.3-1_$(ARCH).deb
	DEBIAN_FRONTEND=noninteractive gdebi --non-interactive $(DEB_BUILD_DIR)/../rescuezilla_*.deb

test: RESCUEZILLA_TEST_DIR=$(shell pwd)/src/apps/rescuezilla/rescuezilla/usr/lib/python3/dist-packages/rescuezilla
test:
	python3 -m unittest discover -s $(RESCUEZILLA_TEST_DIR) -p 'test_*.py'

# Launch Rescuezilla's Integration Test Suite for end-to-end testing of Rescuezilla using VirtualBox and preprepared test images.
# Read the README file in the integration test folder for more information about how this works.
#
# Note: This command creates a large number of VirtualBox VMs as the current user.
# Note: Also the Rescuezilla ISO image to be built using `IS_INTEGRATION_TEST=true make`
integration-test: RESCUEZILLA_INTEGRATION_TEST_DIR=$(shell pwd)/src/integration-test
integration-test: INTEGRATION_TEST_LOG_DIR=$(BASE_BUILD_DIRECTORY)/integration-test-log-files/$(shell date +"%Y_%m_%d_%I_%M_%p")/
integration-test: INIT_LOG=$(INTEGRATION_TEST_LOG_DIR)/init.txt
# Number of threads with GNU Parallel (Consider setting to 1 when debugging). From man page:
# -P N     Number of jobslots on each machine. Run up to N jobs in parallel.  0 means as many as possible. Default is 100% which will run one job per CPU core on each machine.
# Currently keeping number of threads to 1 until an apparent problem with the interaction of GNU Parallel/TTYs and partclone is resolved.
integration-test: THREADS=1
integration-test:
	mkdir --parents $(INTEGRATION_TEST_LOG_DIR)
	# Reset and reinitialize the entire integration test VirtualBox VM environments
	set -o pipefail; $(RESCUEZILLA_INTEGRATION_TEST_DIR)/integration_test.py stop 2>&1 | tee $(INIT_LOG)
	set -o pipefail; $(RESCUEZILLA_INTEGRATION_TEST_DIR)/integration_test.py deinit 2>&1 | tee $(INIT_LOG)
	set -o pipefail; $(RESCUEZILLA_INTEGRATION_TEST_DIR)/integration_test.py init 2>&1 | tee $(INIT_LOG)
	# Execute all integration tests
	cd "$(RESCUEZILLA_INTEGRATION_TEST_DIR)/tests/" && ./run-all.sh "$(BASE_BUILD_DIRECTORY)" "$(INTEGRATION_TEST_LOG_DIR)"

clean: clean-build-dir
	$(info )
	$(info * Deleting cached apt-get indexes, but KEEPING cached deb packages.)
	$(info * This forces an `apt-get update` next build. The cached deb packages)
	$(info * remain so only new packages will need to be downloaded.)
	rm -rf pkg.cache/var.lib.apt.lists.*

clean-all: clean-build-dir
	$(info )
	$(info * Deleting cached apt-get indexes AND cached deb packages)
	rm -rf pkg.cache/

fix-permissions: clean
  chown -R $(id -u):$(id -g) pkg.cache

### Helper targets to simplify running in Docker

# The Ubuntu release the builder container is based on. Custom-compiled binaries (eg, partclone) link against the
# container's shared libraries, so the container should match the ISO's release when their library sonames differ
# (eg, Ubuntu 26.10 Stonking ships libcrypto.so.4 and libntfs-3g.so.90 rather than Noble's .so.3 and .so.89).
# Usage: make docker-stop docker-build docker-run DOCKER_CODENAME=stonking
DOCKER_CODENAME ?= noble
docker-build:
	docker build --no-cache=true --build-arg CODENAME=$(DOCKER_CODENAME) --tag builder.image .

docker-run:
	docker run --rm --detach --privileged --name=builder.container --volume=$(shell pwd):/home/rescuezilla/ builder.image sleep infinity
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container ./src/scripts/git-add-safe-directory.sh

docker-stop:
	docker stop builder.container || true
	# Stop the containing with an alternative name. It's not immediately clear where leading forward slash is occurring.
	docker stop /builder.container || true

docker-add-safe-directory:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container ./src/scripts/git-add-safe-directory.sh

docker-test:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make test

docker-check:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container bash -c ". /root/.local/bin/env && make check"

docker-lint:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container bash -c ". /root/.local/bin/env && make lint"

docker-fmt:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container bash -c ". /root/.local/bin/env && make fmt"

docker-status:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make status

# Start an interactive bash session for live debugging
docker-bash:
	docker exec --interactive --tty --workdir=/home/rescuezilla/ builder.container /bin/bash

docker-shell: docker-bash

docker-deb:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make deb

# Target for partclone-nbd in Docker, since it's been having permission problems on GitHub Actions
docker-partclone-nbd:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make partclone-nbd

docker-lunar:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make lunar

docker-oracular:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make oracular

docker-plucky:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make plucky

docker-questing:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make questing

docker-resolute:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make resolute

docker-stonking:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make stonking

docker-stonking-arm64:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make stonking-arm64

docker-noble:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make noble

docker-jammy:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make jammy

docker-focal:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make focal

docker-bionic-i386:
	docker exec --interactive --workdir=/home/rescuezilla/ builder.container make bionic-i386

