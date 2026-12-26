# Debian port for GT-I9082 (Samsung Galaxy Grand Duos / Broadcom BCM28155)

This directory contains everything needed to build a **Debian armhf** kernel
for the GT-I9082 from the Android ACK 6.12 kernel source
(`i9082-6-12/android_kernel_samsung_BCM28155`, branch `los23.2`).

## What was done

1. **`i9082_debian_defconfig`** — a Debian-oriented kernel config derived from
   the Android `i9082_defconfig`:
   - Stripped Android-only subsystems: binder, SELinux, dm-verity, fs-verity,
     Android version/kernel spoofing, Android USB configfs uevent.
   - Kept **all** Broadcom Kona hardware drivers (WiFi `brcmfmac`, Bluetooth
     `hci_bcm`, DRM/VC4 display, touchscreen, sensors, audio, USB gadget,
     eMMC/SD, PMIC, battery) so the hardware keeps working.
   - Added Debian essentials: `CONFIG_DEVTMPFS`, `CONFIG_DEVTMPFS_MOUNT`,
     `CONFIG_CMDLINE_DEFAULT` with `console=ttyS0,115200` and `root=/dev/mmcblk0p2`.
   - Added USB networking gadgets (RNDIS/ECM/NCM/EEM) for tethering.
   - Kept zRAM + swap for the 832 MiB RAM device.
2. **DTS bootargs** — replaced the Android `androidboot.*` command line with a
   Debian one (`console=ttyS0,115200 root=/dev/mmcblk0p2 rootfstype=ext4 rw`),
   keeping ramoops/pstore settings.
3. **`initramfs/init.c`** — a minimal static initramfs init that mounts
   proc/sys/dev, reads `root=`/`rootfstype=` from the kernel command line,
   mounts the Debian root filesystem and `switch_root`s into `/sbin/init`.

## Build with GitHub Actions

The workflow `.github/workflows/debian-kernel.yml` builds everything on
`ubuntu-22.04` runners:

- installs `gcc-arm-linux-gnueabihf`, `bison`, `flex`, `dtc`, `cpio`
- clones the kernel, applies the Debian defconfig + DTS patch
- builds `zImage`, DTB and modules
- builds the initramfs
- uploads `zImage`, `.dtb`, `initramfs.cpio.gz` and modules as artifacts

Trigger it manually from the Actions tab, or push to this branch.

## Build locally

```bash
sudo apt-get install gcc-arm-linux-gnueabihf bison flex dtc cpio gzip xz-utils

git clone https://github.com/i9082-6-12/android_kernel_samsung_BCM28155.git kernel
cd kernel
git checkout los23.2

cp ../debian/i9082_debian_defconfig arch/arm/configs/i9082_debian_defconfig
# patch bootargs (see the workflow's sed command)

make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- i9082_debian_defconfig
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- olddefconfig
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- -j$(nproc) zImage dtbs modules

cd ../debian/initramfs
arm-linux-gnueabihf-gcc -static -O2 -s init.c -o init
mkdir -p root && cp init root/init && chmod 755 root/init
(cd root && find . | cpio -o -H newc | gzip > ../initramfs.cpio.gz)
```

## Flashing (on the device)

1. Flash `zImage` (with the appended DTB) and `initramfs.cpio.gz` via a custom
   boot/recovery chain, or boot with the kernel + initramfs + a Debian rootfs
   on `/dev/mmcblk0p2` (ext4).
2. The kernel command line must contain:
   `console=ttyS0,115200 root=/dev/mmcblk0p2 rootfstype=ext4 rw`
3. Serial console is on `/dev/ttyS0` at 115200 baud — connect via USB/serial
   or adb-over-USB gadget for a keyboard-driven install.

## Notes

- The referenced upstream commit `b03f040d...` does not exist in the upstream
  repo; the actual branch is `los23.2` (kernel 6.12.121). This port is based
  on that branch.
- Debian armhf (32-bit ARMv7) is still supported by Debian 12/13, which fits
  this 32-bit BCM28155 device.
