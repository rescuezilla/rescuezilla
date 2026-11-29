#!/bin/bash
#
# Commands that occur within the chroot. That is, modifying what will become the root filesystem of the live CD
# using the commands present within the live CD.

set -x

APT_SOURCES_CHECKSUM=$(mktemp --suffix .apt.sources.checksum)

# Prepare the chroot environment
mount none -t proc /proc
# Hide the build host's disks, so that mdadm can't add its RAID arrays to the ISO image
mount --bind /dev/null /proc/partitions
mount none -t sysfs /sys
mount none -t devpts /dev/pts

export HOME=/root
export LC_ALL=C

# By default, Ubuntu puts a laptop to sleep whenever the lid is closed.
# Users have requested the Rescuezilla operation continue even if a laptop is closed
update_logind_conf_to_ignore_laptop_lid_switch() {
    sed --in-place 's/^[#]HandleLidSwitch=.*/HandleLidSwitch=ignore/g' /etc/systemd/logind.conf
    sed --in-place 's/^[#]HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/g' /etc/systemd/logind.conf
    sed --in-place 's/^[#]HandleLidSwitchDocked=.*/HandleLidSwitchDocked=ignore/g' /etc/systemd/logind.conf
}

# Ensure all Dockerfile package installation operations are non-interactive, DEBIAN_FRONTEND=noninteractive is insufficient [1]
# [1] https://github.com/phusion/baseimage-docker/issues/58
echo 'debconf debconf/frontend select Noninteractive' | debconf-set-selections

sha1sum /etc/apt/sources.list /etc/apt/sources.list.d/* > $APT_SOURCES_CHECKSUM
if [ ! -d "/var/lib/apt/lists.cache" ] ; then
    # Must update apt package indexes if there is nothing cached.
    apt-get update
else
    # Even with a cache, still need to update if sources.list has changed
    diff $APT_SOURCES_CHECKSUM /var/lib/apt/lists.cache/apt.sources.checksum.txt
    if [ $? -ne 0 ]; then
        apt-get update
    else 
        rm -rf /var/lib/apt/lists
        mv /var/lib/apt/lists.cache /var/lib/apt/lists
    fi
fi
mv $APT_SOURCES_CHECKSUM /var/lib/apt/lists/apt.sources.checksum.txt

# Clean out local repository of retrieved packages which "no longer be downloaded, and are largely useless."
# "This allows a cache to be maintained over a long period without it growing out of control."
apt-get autoclean

mkdir /var/lib/dbus
apt-get install --yes --no-install-recommends dbus
dbus-uuidgen > /var/lib/dbus/machine-id

dpkg-divert --local --rename --add /sbin/initctl
ln -s /bin/true /sbin/initctl

perl -p -i -e 's/^set compatible$/set nocompatible/g' /etc/vim/vimrc.tiny

apt-get upgrade --yes

# Ensure initramfs configuration file matches package maintainer's version during
# rebuild on ISO image, so that the build is fully unattended while avoiding
# another use of Dpkg::Options. See the other sed command below for original
# modification of initramfs.conf and the reason for the modification.
sed --in-place s/COMPRESS=gzip/COMPRESS=lz4/g /etc/initramfs-tools/initramfs.conf

# Packages specific to Rescuezilla 32-bit build (currently based Ubuntu 18.04 Bionic)
# Hardware Enablement (HWE, also called LTS Enablement Stack) [1] [2]
# https://wiki.ubuntu.com/Kernel/LTSEnablementStack
# https://ubuntu.com/about/release-cycle
pkgs_specific_to_ubuntu1804_bionic_32bit=("linux-generic-hwe-18.04"
                        "xserver-xorg-hwe-18.04"
                        "xserver-xorg-video-all-hwe-18.04"
                        "xserver-xorg-video-intel-hwe-18.04"
                        "xserver-xorg-video-qxl-hwe-18.04"
                        # Python3.7 as Rescuezilla uses subprocess's "capture_output" parameter
                        "python3.7"
                        # Explicitly install dmidecode as it appears to have been pulled in on other distros by a dependency
                        "dmidecode"
                        # Add support for crypto volumes mount (luks, bitlocker, crypt)
                        "libblockdev-crypto2"
                        "ibus-anthy"
                        "reiser4progs"
                        "reiserfsprogs"
                        "python3-whichcraft"
                        "volumeicon-alsa"
                        # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                        "nouveau-firmware"
)

# Packages specific to Rescuezilla 64-bit build (currently based Ubuntu 20.04 Focal)
# TODO: Switch to Hardware Enablement (HWE, also called LTS Enablement Stack) [1] [2]
#       when it is released.
# https://wiki.ubuntu.com/Kernel/LTSEnablementStack
# https://ubuntu.com/about/release-cycle
pkgs_specific_to_ubuntu2004_focal=("linux-generic-hwe-18.04"
                       "xserver-xorg-hwe-18.04"
                       "xserver-xorg-video-all-hwe-18.04"
                       "xserver-xorg-video-intel-hwe-18.04"
                       "xserver-xorg-video-qxl-hwe-18.04"
                       "xserver-xorg-input-libinput"
                       # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       "lupin-casper"
                       # Replaced by exfatprogs
                       "exfat-utils"
                       # Removed since 22.10 Kinetic
                       "plymouth-theme-ubuntu-logo"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto2"
                       "ibus-anthy"
                       "reiser4progs"
                       "reiserfsprogs"
                       "python3-whichcraft"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

pkgs_specific_to_ubuntu2204_jammy=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Removed since 22.10 Kinetic
                       "plymouth-theme-ubuntu-logo"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto2"
                       "ibus-anthy"
                       "reiser4progs"
                       "reiserfsprogs"
                       "python3-whichcraft"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

pkgs_specific_to_ubuntu2410_oracular=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       # "Legacy "local authority" (.pkla) backend for polkitd" required so polkit works on Mantic
                       # FIXME: Can probably remove with the recent introduction of new Javascript-based rules file
                       "polkitd-pkla"
                       "ibus-anthy"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "reiserfsprogs"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

pkgs_specific_to_ubuntu2504_plucky=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       # "Legacy "local authority" (.pkla) backend for polkitd" required so polkit works on Mantic
                       #"polkitd-pkla"
                       "ibus-anthy"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "reiserfsprogs"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

pkgs_specific_to_ubuntu2510_questing=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       # "Legacy "local authority" (.pkla) backend for polkitd" required so polkit works on Mantic
                       #"polkitd-pkla"
                       "ibus-anthy"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
                       # Intel Intelligent Storage Acceleration Library
                       "libisal2"
)

# Since Ubuntu 26.04 ("Resolute") released in April 2026, the 'linux-firmware' package has been split into granular packages [1]
# Let's include everything that sounds like it would be useful in a Rescuezilla environment for maximum support for graphics,
# wifi, ethernet, audio etc across a wide variety of hardware platforms.
# 
# [1] https://hintnal.com/ubuntu-26-04-lts-firmware-split-what-developers-need-to-know/
pkgs_granular_linux_firmware_all_arch_resolute=(
                       # Metapackage pulling in all firmware subpackages
                       "linux-firmware"
                       # AMD/ATI graphics firmware
                       "linux-firmware-amd-graphics"
                       # AMD NPU accelerator firmware (including as it's name is generic enough)
                       "linux-firmware-amd-misc"
                       # Broadcom and Cypress Wi-Fi and Bluetooth firmware
                       "linux-firmware-broadcom-wireless"
                       # Intel graphics, IPU, and VSC processor firmware
                       "linux-firmware-intel-graphics"
                       # Miscellaneous Intel device firmware
                       "linux-firmware-intel-misc"
                       # Intel Wi-Fi and Bluetooth firmware
                       "linux-firmware-intel-wireless"
                       # Marvell and NXP Wi-Fi adapter firmware
                       "linux-firmware-marvell-wireless"
                       # Mediatek Wi-Fi, Bluetooth, Ethernet, and SoC firmware
                       "linux-firmware-mediatek"
                       # Firmware for miscellaneous devices and adapters
                       "linux-firmware-misc"
                       # Nvidia graphics firmware
                       "linux-firmware-nvidia-graphics"
                       # QLogic SCSI, FC, IB, and Ethernet adapter firmware
                       "linux-firmware-qlogic"
                       # Qualcomm graphics and video processor firmware
                       "linux-firmware-qualcomm-graphics"
                       # Miscellaneous Qualcomm device firmware
                       "linux-firmware-qualcomm-misc"
                       # Qualcomm and Atheros Wi-Fi and Bluetooth firmware
                       "linux-firmware-qualcomm-wireless"
                       # Realtek Wi-Fi, Bluetooth, Ethernet, and audio firmware
                       "linux-firmware-realtek"

                       # Deliberately not selecting some firmware that seems unlikely to be used in Rescuezilla environments (unless a user requests it)
                       # * Marvell Prestera ASIC device firmware: "linux-firmware-marvell-prestera"
                       # * Mellanox Spectrum switch firmware: "linux-firmware-mellanox-spectrum"
                       # * Netronome Ethernet adapter firmware: "linux-firmware-netronome"
                       # * Xilinx AP1302 ISP firmware [multiverse]: "linux-firmware-xilinx-ap1302"
                       # * Xilinx VCU firmware [multiverse]: "linux-firmware-xilinx-vcu"
)

# There are a set of ARM64-only firmware packages that we will want to install when we have an ARM64 build ready
_pkgs_granular_linux_firmware_arm64_resolute=(
                       # Mediatek Genio board firmware [multiverse]
                       "linux-firmware-mediatek-genio"
                       # NVIDIA Tegra device firmware [multiverse]
                       "linux-firmware-nvidia-tegra"
                       # Raspberry Pi 2/3/4 GPU firmware and bootloaders [restricted]
                       "linux-firmware-raspi"
                       # Qualcomm Snapdragon / DragonBoard410c Wi-Fi firmware [multiverse]
                       "linux-firmware-snapdragon"
)

pkgs_specific_to_ubuntu2604_resolute=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       "ibus-anthy"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "${pkgs_granular_linux_firmware_all_arch_resolute[@]}"
                       # Intel Intelligent Storage Acceleration Library
                       "libisal2"
                       # volumeicon-alsa not available for resolute
                       "pnmixer"
)

pkgs_specific_to_ubuntu2610_stonking=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       "ibus-anthy"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "${pkgs_granular_linux_firmware_all_arch_resolute[@]}"
                       # Intel Intelligent Storage Acceleration Library
                       "libisal2"
                       # volumeicon-alsa not available for stonking
                       "pnmixer"
)

pkgs_specific_to_ubuntu2404_noble=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-intel"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       "grub-efi-amd64-signed"
                       "grub-efi-amd64-bin"
                       "grub-efi-ia32-bin"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       # "Legacy "local authority" (.pkla) backend for polkitd" required so polkit works on Mantic
                       # FIXME: Can probably remove with the recent introduction of new Javascript-based rules file
                       "polkitd-pkla"
                       "reiser4progs"
                       "reiserfsprogs"
                       "python3-whichcraft"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

pkgs_specific_to_ubuntu2404_noble_arm64=(
                       "linux-generic"
                       "xserver-xorg"
                       "xserver-xorg-video-all"
                       "xserver-xorg-video-qxl"
                       "xserver-xorg-video-mga"
                       "xserver-xorg-input-libinput"
                        # Packages which may assist users needing to do a GRUB repair (64-bit EFI)
                       "shim-signed"
                       # Dependency for Rescuezilla Image Explorer
                       "nbdkit"
                       # Replaces exfat-utils
                       "exfatprogs"
                       # Add support for crypto volumes mount (luks, bitlocker, crypt)
                       "libblockdev-crypto3"
                       # "Legacy "local authority" (.pkla) backend for polkitd" required so polkit works on Mantic
                       # FIXME: Can probably remove with the recent introduction of new Javascript-based rules file
                       "polkitd-pkla"
                       "reiser4progs"
                       "reiserfsprogs"
                       "python3-whichcraft"
                       # Needed for 'hwclock' package used by "rc-local.service", moved from base "util-linux" since Ubuntu 23.10 (Mantic)
                       "util-linux-extra"
                       "volumeicon-alsa"
                       # Firmware package for NVidia cards from ~2009 (newer cards have firmware in the kernel)
                       "nouveau-firmware"
)

# Languages on the system
lang_codes=(
             "ar"
             "bn"
             "ca"
             "cs"
             "da"
             "de"
             "el"
             "fa"
             "fi"
             "ta"
             "gl"
             "fr"
             "ko"
             "id"
             "it"
             "he"
             "lt"
             "hu"
             "nl"
             "ja"
             "pl"
             "ro"
             "ru"
             "sk"
             "sq"
             "th"
             "tr"
             "uk"
             "vi"
)

lang_codes_g=(
             "es"
             "hi"
             "nb"
             "pt"
             "sv"
             "zh-hans"
             "zh-hant"
)

lang_codes_f=(
             "es-es"
             "hi-in"
             "nb-no"
             "pt-br"
             "sv-se"
             "ur"
             "zh-cn"
             "zh-tw"
)

# Prepare list of language packs to install
language_pack_gnome_base_pkgs=()
firefox_locale_pkgs=()
for lang in "${lang_codes[@]}"
do
     firefox_locale_pkgs+=("firefox-esr-l10n-$lang")
     language_pack_gnome_base_pkg+=("language-pack-gnome-$lang-base")
done

for lang in "${lang_codes_g[@]}"
do
     language_pack_gnome_base_pkg+=("language-pack-gnome-$lang-base")
done

for lang in "${lang_codes_f[@]}"
do
     firefox_locale_pkgs+=("firefox-esr-l10n-$lang")
done

# Packages common to both  32-bit and 64-bit build
# TODO: Documentation each package with why these particular packages are present,
# TODO: and what they do.
common_pkgs=("discover"
             "laptop-detect"
             "casper"
             "openbox"
             "lightdm"
             # lightdm complains on arm64 when this is missing
	     "accountsservice"
             "x11-xserver-utils"
             "xterm"
             "network-manager-gnome"
             "plymouth-x11"
             "plymouth-label"
             "pcmanfm"
             # PCManFM recommended packages to resolve paths like eg, smb://fileserver/johnsmith
             # TODO: Re-enable GVFS packages -- seems to cause issues around preventing refreshing partition
             # tables due to  busy disks. See Rescuezilla launch script for more information.
             #"gvfs-backends"
             #"gvfs-fuse"
             "firefox-esr"
             "${firefox_locale_pkgs[@]}"
              # Japanese font
             "fonts-takao-mincho"
             # Chinese font
             "fonts-wqy-zenhei"
             # Korean font
             "fonts-unfonts-core"
             # Thai font
             "fonts-thai-tlwg"
             # Tamil font
             "fonts-taml"
             # Font for symbols like "❌"
             "fonts-symbola"
             "arc-theme"
             "gnome-icon-theme"
             "gnome-brave-icon-theme"
             "dmz-cursor-theme"
             "gpicview"
             "mousepad"
             "lxmenu-data"
             "arandr"
             "xfce4-terminal"
             "lxpanel"
             "fonts-ubuntu"
             "alsamixergui"
             "pm-utils"
             "notify-osd"
             "notify-osd-icons"
             "time"
             "psmisc"
             "openssh-client"
             "beep"
             "rsync"
             "smartmontools"
             # For the backup's Info-dmi.txt. Explicitly installed, as on ARM64 no other package pulls it in
             "dmidecode"
             # Thunderbolt device authorization: without boltd some Thunderbolt/USB4 enclosures are never authorized
             # so the drive does not appear
             "bolt"
             "gnome-disk-utility"
             "policykit-1-gnome"
             "policykit-desktop-privileges"
             "baobab"
             "gsettings-desktop-schemas"
             "gparted"
             "mdadm"
             "lshw-gtk"
             "ecryptfs-utils"
             "partimage"
             "clonezilla"
             # Needed by Clonezilla's ocs-get-dev-info (Clonezilla 5.15.6 and newer), but not a dependency of its package
             "jq"
             "testdisk"
             "gddrescue"
             "usb-creator-gtk"
             "wodim"
             # CLI tool to install *.deb files while resolving dependencies
             "gdebi-core"
             "cryptsetup"
             "dosfstools"
             "mtools"
             "ntfs-3g"
             # Provides libnilfs.so.0, needed by partclone.nilfs2
             "nilfs-tools"
             # Provides unxz and unlz4, used to decompress xz and lz4 compressed (eg, Clonezilla) images
             "xz-utils"
             "lz4"
             "hfsutils"
             "jfsutils"
             "wget"
             "exfat-fuse"
             "btrfs-progs"
             "udisks2-btrfs"
             # Add support to ext4/f2fs kernel FBE
             "fscrypt"
             "libpam-fscrypt"
             "hfsplus"
             "hfsprogs"
             "f2fs-tools"
             "lvm2"
             "xfsdump"
             "xfsprogs"
             "udftools"
             "grub2-common"
             "${language_pack_gnome_base_pkg[@]}"
             "qemu-utils"
             "xfce4-screenshooter"
             "wpasupplicant"
             "lxappearance"
             "flashrom"
             "hashdeep"
             "zstd"
             "libxxhash0"
)

# Install openssh-server only if the IS_INTEGRATION_TEST variable is enable
if  [ "$IS_INTEGRATION_TEST" == "true" ]; then
    common_pkgs=("${common_pkgs[@]}" "openssh-server")
fi

# grub-pc-bin is x86-only (BIOS boot support), not applicable on ARM64
if  [ "$ARCH" == "amd64" ] || [ "$ARCH" == "i386" ]; then
    common_pkgs=("${common_pkgs[@]}" "grub-pc-bin")
fi

# Fonts for writing systems the fonts above do not cover: Arabic, Hebrew, Devanagari, Bengali, Telugu and many others.
# Which of these fonts get used is limited by /etc/fonts/conf.d/99-rescuezilla-noto-fallback.conf
# These packages do not exist on Ubuntu 18.04 (Bionic).
if  [ "$CODENAME" != "bionic" ]; then
    common_pkgs=("${common_pkgs[@]}" "fonts-noto-core" "fonts-noto-ui-core")
fi

if    [ "$CODENAME" == "noble" ] && [ "$ARCH" == "arm64" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2404_noble_arm64[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "bionic" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu1804_bionic_32bit[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "focal" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2004_focal[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "jammy" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2204_jammy[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "oracular" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2410_oracular[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "plucky" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2504_plucky[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "questing" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2510_questing[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "resolute" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2604_resolute[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "stonking" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2610_stonking[@]}" "${common_pkgs[@]}")
elif  [ "$CODENAME" == "noble" ]; then
  apt_pkg_list=("${pkgs_specific_to_ubuntu2404_noble[@]}" "${common_pkgs[@]}")
else
  echo "Warning: Unknown release codename $CODENAME"
  exit 1
fi

# The release package lists above (other than noble's ARM64 list) are for x86, so drop the x86-only packages from them
# when building for ARM64 (eg, 'make stonking-arm64')
if [ "$ARCH" == "arm64" ]; then
  x86_only_pkgs=("grub-efi-amd64-signed" "grub-efi-amd64-bin" "grub-efi-ia32-bin" "grub-pc-bin" "xserver-xorg-video-intel")
  arm64_pkg_list=()
  for pkg in "${apt_pkg_list[@]}"; do
    if [[ " ${x86_only_pkgs[*]} " == *" $pkg "* ]]; then
      echo "Not installing x86-only package $pkg on $ARCH"
    else
      arm64_pkg_list+=("$pkg")
    fi
  done
  # Also install the Raspberry Pi kernel alongside linux-generic: the generic kernel lacks the Raspberry Pi 4's SD card
  # and PCIe drivers (sdhci-iproc, pcie-brcmstb), which the Raspberry Pi kernel has built in. The ISO image still boots
  # the generic kernel through UEFI, and build.sh exports the Raspberry Pi kernel, its initrd and device trees to
  # /casper/raspi/ in the ISO image, for booting a Raspberry Pi directly (eg, network booting it over TFTP).
  # The linux-image-raspi metapackage rather than linux-raspi, to avoid pulling in the kernel headers.
  arm64_pkg_list+=("linux-image-raspi")
  apt_pkg_list=("${arm64_pkg_list[@]}")
fi

apt-get install --yes --no-install-recommends "${apt_pkg_list[@]}"
if [[ $? -ne 0 ]]; then
    echo "Error: Failed to install packages."
    exit 1
fi

if [ "$ARCH" == "arm64" ]; then
  # Extract the Raspberry Pi boot firmware (start4.elf, fixup4.dat, etc) for build.sh to copy to /casper/raspi/ in the
  # ISO image. The linux-firmware-raspi package isn't installed, because 15 of its Wi-Fi firmware files are also in
  # linux-firmware-broadcom-wireless (and neither package declares Replaces on the other).
  # The package is in the 'restricted' component, which the ISO image's apt sources don't enable, so download it using
  # a temporary apt sources list and package lists (apt still verifies the archive's signature).
  mkdir -p /var/tmp/linux-firmware-raspi.deb/lists/partial
  pushd /var/tmp/linux-firmware-raspi.deb
  MIRROR_URL=$(grep --max-count=1 "^deb " /etc/apt/sources.list | awk '{print $2}')
  echo "deb $MIRROR_URL $CODENAME restricted" > restricted.list
  echo "deb $MIRROR_URL $CODENAME-updates restricted" >> restricted.list
  RESTRICTED_APT_OPTS=(-o Dir::Etc::SourceList=/var/tmp/linux-firmware-raspi.deb/restricted.list -o Dir::Etc::SourceParts=/dev/null -o Dir::State::Lists=/var/tmp/linux-firmware-raspi.deb/lists)
  apt-get "${RESTRICTED_APT_OPTS[@]}" update \
    && apt-get "${RESTRICTED_APT_OPTS[@]}" download linux-firmware-raspi \
    && dpkg-deb --extract linux-firmware-raspi_*.deb extracted
  if [[ $? -ne 0 ]]; then
      echo "Error: Failed to download and extract linux-firmware-raspi."
      exit 1
  fi
  popd
  mv /var/tmp/linux-firmware-raspi.deb/extracted/usr/lib/linux-firmware-raspi /var/tmp/raspi-boot-firmware
  rm -rf /var/tmp/linux-firmware-raspi.deb
fi

if  [ "$CODENAME" == "bionic" ]; then
  # Ensure the Python3 symlink points to Python 3.7 on Ubuntu 18.04 Bionic, as it uses Python 3.6 by default
  # and Rescuezilla relies on a few Python 3.7 features, such as subprocess module's capture_output parameter
  update-alternatives --install /usr/bin/python3 python3 /usr/bin/python3.7 1
  # HACK: Ensure Python GObject Introspection library doesn't fail using Python 3. [1]
  # [1] https://stackoverflow.com/a/62672285/4745097
  ln -s /usr/lib/python3/dist-packages/gi/_gi.cpython-{36m,37m}-i386-linux-gnu.so
  # HACK: Similar issue with python-apt and python 3.7 [1]
  # [1] https://stackoverflow.com/a/57147858/4745097
  ln -s /usr/lib/python3/dist-packages/apt_pkg.cpython-{36m,37m}-${ARCH}-linux-gnu.so
  ln -s /usr/lib/python3/dist-packages/apt_inst.cpython-{36m,37m}-${ARCH}-linux-gnu.so
fi

if  [ "$IS_INTEGRATION_TEST" == "true" ]; then
    bash /install-linux-query-tcp-server.sh
fi

# Lowers systemd timeout if a service cannot start, as a 90 second delay in boot/shutdown
# provides a very poor user experience.
sed --in-place 's/#DefaultTimeoutStartSec=90s/DefaultTimeoutStartSec=10s/g' /etc/systemd/system.conf
sed --in-place 's/#DefaultTimeoutStopSec=90s/DefaultTimeoutStopSec=10s/g' /etc/systemd/system.conf

# Prevent "initramfs unpacking failed: Decoding failed" message on Ubuntu 19.10
# and Ubuntu 20.04 systems [1] [2]. Using gzip means supposedly slower boot
# than lz4 compression, but it's a worthwhile trade-off to prevent any 
# non-technical end-users from seeing an error message.
# [1] https://bugs.launchpad.net/ubuntu/+source/ubuntu-meta/+bug/1870260
# [2] https://bugs.launchpad.net/ubuntu/+source/linux/+bug/1835660
sed --in-place s/COMPRESS=lz4/COMPRESS=gzip/g /etc/initramfs-tools/initramfs.conf

# Create empty config file for the network-manager service to manage all
# network devices. This is required for nm-applet to display network devices,
# and avoid it displaying a "device not managed" error. [1]
#
# [1] https://askubuntu.com/a/893614/394984
touch /etc/NetworkManager/conf.d/10-globally-managed-devices.conf

update_logind_conf_to_ignore_laptop_lid_switch

# Prevent GParted from launching if there is an instance of Rescuezilla running.
#
cat << EOF > /tmp/gparted.rescuezilla.check.sh
#!/bin/sh
#
# Cannot launch GParted if Rescuezilla is running.
#
if test "z\`ps -e | grep rescuezillapy\`" != "z"; then
        MESSAGE="Cannot launch GParted because the process rescuezillapy is running.\n\nClose Rescuezilla then try again."
        printf "\$MESSAGE"
        yad --center --width 300 --title="\$TITLE." --button="OK:0" --text "\$MESSAGE"
        exit 1
fi
EOF
cp /usr/sbin/gparted /usr/sbin/gparted.copy
# Remove #!/bin/sh shebang from the GParted launcher script
sed --in-place '1d' /usr/sbin/gparted.copy
# Prepend the Rescuezilla check to the GParted launcher script.
cat /tmp/gparted.rescuezilla.check.sh /usr/sbin/gparted.copy > /usr/sbin/gparted
rm /usr/sbin/gparted.copy

ln -s /usr/bin/pcmanfm /usr/bin/nautilus
rm /usr/bin/{rpcclient,smbcacls,smbclient,smbcquotas,smbget,smbspool,smbtar}
rm /usr/share/icons/*/icon-theme.cache
rm -rf /usr/share/doc
rm -rf /usr/share/man
rm -rf /etc/network/if-up.d/ntpdate
