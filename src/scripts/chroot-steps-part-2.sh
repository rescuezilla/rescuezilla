#!/bin/bash

set -x

# Non-interactive apt operations
DEBIAN_FRONTEND=noninteractive

cd /

# Install other rescuezilla frontend and all dependencies.
# gdebi installs deb files and resolves dependencies from the apt repositories.
gdebi --non-interactive /rescuezilla*deb
RET=$?
if [[ $RET -ne 0 ]]; then
  echo "Error: gdebi failed (exit code $RET) to install the Rescuezilla frontend package: $(ls /rescuezilla*deb)"
  echo "See the gdebi output above for the reason (eg, unresolvable dependency, or a later version already installed)."
  exit 1
fi
rm /rescuezilla.*deb
# HACK(Ref:#367): Backup Ubuntu repository's "partclone.xfs"
echo "Making backup of Ubuntu repository partclone.xfs binary before installing newer partclone. See #367"
cp -r /usr/sbin/partclone.xfs /

# Install other rescuezilla packages and all dependencies.
DEB_PACKAGES=/*.deb
for f in $DEB_PACKAGES
do
  # gdebi installs deb files and resolves dependencies from the apt repositories.
  gdebi --non-interactive $f
  RET=$?
  if [[ $RET -ne 0 ]]; then
    PKG_NAME=$(dpkg-deb --field "$f" Package)
    PKG_VERSION=$(dpkg-deb --field "$f" Version)
    echo "Error: gdebi failed (exit code $RET) to install $f (package '$PKG_NAME', version '$PKG_VERSION')."
    INSTALLED_VERSION=$(dpkg-query --showformat='${Version}' --show "$PKG_NAME" 2>/dev/null)
    if [[ -n "$INSTALLED_VERSION" ]]; then
      echo "Note: '$PKG_NAME' version '$INSTALLED_VERSION' is already installed in the chroot (eg, from the Ubuntu archive)."
      if dpkg --compare-versions "$INSTALLED_VERSION" gt "$PKG_VERSION"; then
        echo "The installed version is newer, so gdebi refuses to downgrade. Bump the Rescuezilla package version above '$INSTALLED_VERSION'."
      fi
    fi
    exit 1
  fi
  dpkg -c $f
done

# Extra validation for the Image Explorer (beta)'s underlying app, in case
# something went wrong in its relatively complex build environment.
if [[ ! -f "/usr/local/bin/partclone-nbd" ]]; then
    echo "Error: failed to find partclone-nbd binary in expected location"
fi

# Delete the now-installed deb files from the chroot filesystem
rm /*.deb

echo "Deploying Ubuntu repository partclone.xfs binary after installing newer partclone. See #367"
mv /partclone.xfs /usr/sbin/

# Add reasonable xdg-open MIME associations based on Ubuntu user file
mkdir --parents /root/.local/share/applications/
rsync -aP /home/ubuntu/.local/share/applications/mimeapps.list /root/.local/share/applications/

# Set the default xdg-open MIME association for root user on folder paths
# to use PCManFM file manager, rather that baobab (GNOME disks)
# Required for Image Explorer, as it uses 'xdg-open' on a folder path
xdg-mime default pcmanfm.desktop inode/directory

update-alternatives --set x-terminal-emulator /usr/bin/xfce4-terminal
update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth /usr/share/plymouth/themes/rescuezilla-logo/rescuezilla-logo.plymouth 100
update-alternatives --set default.plymouth /usr/share/plymouth/themes/rescuezilla-logo/rescuezilla-logo.plymouth

# Update the initramfs of every installed kernel, not only the newest, as ARM64 has both the generic and the Raspberry Pi
# kernel (and dpkg orders 7.3.0-1003-raspi as newer than 7.3.0-11-generic)
update-initramfs -u -k all

# Remove unused packages (such as old linux kernels, if present)
# 
# From `man apt-get`: autoremove is used to remove packages that were
# automatically installed to satisfy dependencies for other packages and are
# now no longer needed.
sudo apt-get --yes autoremove

rm /var/lib/dbus/machine-id
rm /sbin/initctl
dpkg-divert --rename --remove /sbin/initctl

# Move downloaded apt packages and indexes to top-level chroot directory, to be
# extracted out of chroot and saved for subsequent builds.
mv /var/cache/apt/archives /var.cache.apt.archives
mv /var/lib/apt/lists /var.lib.apt.lists
# From `man apt-get`: "clears out the local repository of retrieved package
# files. It removes everything but the lock file from /var/cache/apt/archives/
# and /var/cache/apt/archives/partial/."
apt-get clean

# Disable systemd's built-in NTP time synchronization service by manually masking it (`systemctl mask`)
# using a symlink. This timesyncd service always modifies the hardware clock, and there
# does not appear to be a way to prevent this service from modifying the hardware clock.
# See [1] for more discussion.
# [1] https://github.com/rescuezilla/rescuezilla/issues/107
rm /etc/systemd/system/systemd-timesyncd.service
ln -s /dev/null /etc/systemd/system/systemd-timesyncd.service
# Ubuntu 25.10+ (questing, resolute, stonking) ships chrony instead, and its default config has "rtcsync", which makes
# the kernel write the system time (UTC) to the hardware clock every 11 minutes. On a PC whose RTC holds local time
# (Windows' default) the Windows clock is then hours off after using Rescuezilla.
# Without rtcsync chrony still keeps the system time correct but never touches the hardware clock.
if [ -f /etc/chrony/chrony.conf ]; then
  sed --in-place 's/^rtcsync/# Disabled by Rescuezilla: rtcsync/' /etc/chrony/chrony.conf
fi

# Replace host system's resolv.conf with Google DNS
cat << EOF > /etc/resolv.conf
nameserver 8.8.8.8
nameserver 8.8.4.4
EOF

# Mark /etc and /var as up to date with /usr. Without /etc/.updated and /var/.updated, systemd's
# ConditionNeedsUpdate= is true on every boot of the read-only live image, so ldconfig.service and
# systemd-update-done.service run each time (and ldconfig.service can hang at boot).
# Must run after the last change to /usr.
if [ -x /usr/lib/systemd/systemd-update-done ]; then
  /usr/lib/systemd/systemd-update-done || touch /etc/.updated /var/.updated
else
  touch /etc/.updated /var/.updated
fi

rm -rf /tmp/*
rm -rf /var/lib/apt/lists/????????*
umount -lf /proc
umount -lf /sys
umount -lf /dev/pts

exit 0
