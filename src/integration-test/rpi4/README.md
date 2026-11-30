# Raspberry Pi 4 hardware integration test

`../tests/test-rpi4-netboot-sd.sh` runs the arm64 Rescuezilla ISO on a real Raspberry Pi 4. It does the same backup → restore → boot-restored check as `backup_restore_test()` in `../tests/utility-fn.sh`, but on hardware instead of a VirtualBox VM. The disk under test is the Pi's own SD card.

The Pi never boots the ISO image itself. Instead:

```
Pi EEPROM (BOOT_ORDER=0xf12: network, then SD card)
  └─ proxy-DHCP + TFTP from the runner host:  start4.elf, config.txt, cmdline.txt, bcm2711-rpi-4-b.dtb,
     vmlinuz + initrd.lz       ← the ISO's /casper/raspi/  (linux-image-raspi, no UEFI)
       └─ casper netboot=nfs   ← the ISO's /casper/filesystem.squashfs, NFS-exported read-only
            └─ Rescuezilla live session: sshd (ubuntu@, key auth) + :9999 query server
```

The runner host switches boots without touching the Pi. If `/srv/rz-netboot/tftp/<prefix>/` exists, the Pi netboots. If that folder is renamed to `<prefix>.off`, TFTP fails and the Pi boots its SD card about 40 s later. `<prefix>` is the last 8 hex digits of the Pi's serial number (`grep Serial /proc/cpuinfo`).

## One-time setup

1. **Pi:** Raspberry Pi OS Lite (64-bit) on the SD card, with an SSH key for the runner user, passwordless sudo and a stable wired IP (a DHCP reservation). Add an ssh alias for it on the runner.
2. **Pi EEPROM:** network boot first, then SD, with short timeouts:
   ```
   sudo rpi-eeprom-config > /tmp/boot.conf
   printf 'BOOT_ORDER=0xf12\nDHCP_TIMEOUT=5000\nDHCP_REQ_TIMEOUT=500\nTFTP_FILE_TIMEOUT=5000\n' >> /tmp/boot.conf
   sudo rpi-eeprom-config --apply /tmp/boot.conf && sudo reboot
   ```
   Keep the SD card in the boot order. The Pi then always falls back to it, so no display or remote power switch is needed.
3. **Runner host** (on the same LAN as the Pi, reached over ethernet; Wi-Fi with client isolation will not work):
   ```
   sudo PI_MAC=e4:5f:01:xx:xx:xx PI_IP=192.168.1.50 IFACE=eth0 LAN=192.168.1.0 RPI_TFTP_PREFIX=xxxxxxxx \
        bash setup-host.sh install
   ```
   This installs a separate dnsmasq instance (`rz-netboot-dnsmasq.service`), which does proxy-DHCP and TFTP for the Pi's MAC only. The router keeps handing out addresses, and DNS is disabled. It also installs `nfs-kernel-server`, with `/srv/rz-netboot/root` (ro) and `/srv/rz-netboot/backups` (rw) exported only to the Pi's IP. `sudo bash setup-host.sh remove` undoes it.
4. **ISO:** an `IS_INTEGRATION_TEST=true` arm64 build whose `src/livecd/chroot/home/ubuntu/.ssh/authorized_keys` holds the runner's public key (`RZ_SSH_KEY`, default `~/.ssh/id_rsa`), and which has `/casper/raspi/` (linux-image-raspi + the Pi boot firmware). In CI, `.github/workflows/run-rpi4-hardware-test.yml` builds it on a GitHub-hosted arm64 runner (`build-iso.yml` with `integration-test: true`), using the `INTEGRATION_TEST_SSH_PUBKEY` repository variable, and the Pi job downloads it.

5. **Private settings:** the test reads the rig's addresses from environment variables, and has no defaults for them. On the runner host, add them to `~/.bashrc`:
   ```
   export RPI_SD_HOST=my-pi             # ssh alias for the Pi's SD card OS
   export RPI_IP=192.168.1.50           # the Pi's wired IP
   export RPI_TFTP_PREFIX=xxxxxxxx      # last 8 hex digits of the Pi's serial number
   export NFS_SERVER_IP=192.168.1.10    # the runner host's IP on the Pi's LAN
   export RPI_MAC=e4:5f:01:xx:xx:xx     # optional: only used to hide it in GitHub Actions logs
   ```
   A GitHub Actions runner doesn't read `~/.bashrc`. Put the same lines, without `export` and the comments, in the `.env` file in the runner's own folder, then restart the runner.

   Never commit these values, and don't use GitHub repository variables for them: a public repository's workflow logs are public, and variables are printed there. In GitHub Actions the test hides each of these values in its log.

## Running

```
cd src/integration-test
./tests/test-rpi4-netboot-sd.sh ../../build/rescuezilla.arm64.stonking.iso "Ubuntu 26.10"
```

A run takes about 15 minutes for a 7.4 GB card with about 5 GB in use:
- netboot: about 2 min
- backup: about 4 min
- verify: about 1 min
- restore: about 4.5 min
- boot from the restored card: under 1 min

**It destroys the SD card's contents and restores them from the backup it just made.** The destructive steps run only inside a casper NFS netboot from `NFS_SERVER_IP`, and only on `RPI_DISK` (default `mmcblk0`) up to `RPI_MAX_DISK_BYTES` (default 32 GiB).

## When it fails

There is no display, so a boot is debugged from the runner:
- `/srv/rz-netboot/log/dnsmasq.log` shows which TFTP files the firmware fetched. Lines saying "failed sending … Early terminate" are normal: the firmware asks for each file's size first and then cancels that transfer.
- `ss -tn | grep <PI_IP>` shows whether casper has reached NFS.
- `nc <PI_IP> 9999` shows whether the live session is up.

If it hangs before SSH, power-cycle the Pi. If the SD card was wiped but not restored, the script leaves netboot ON, so after a power cycle the Pi boots Rescuezilla again. You can then restore the image left in `/srv/rz-netboot/backups/rpi4-ci-*` by hand. The newest previous run's image is always kept.
