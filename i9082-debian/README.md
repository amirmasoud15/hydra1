# GT-I9082 Debian ARMhf artifact set

Target: **Samsung GT-I9082 (not GT-I9082L)**  
Status: **artifact preparation and static verification completed; installation and hardware boot validation are not completed.**

## Files

- `debian-12.15-arm32v7-i9082-rootfs.tar.gz` — Debian 12.15 ARM32v7/armhf root filesystem with a generic rescue init, ARM kmod tools, the kernel modules, and versioned boot files. Its boot files were refreshed with the rebuilt kernel and DTB.
- `zImage-6.12.121-i9082-zhaf-ge369d2554802-dirty` — rebuilt ARM zImage.
- `zImage-dtb` — the zImage above followed by the complete GT-I9082 DTB. This combined file is for downstream packaging/testing only and is **not** a validated flashable image.
- `bcm28155-samsung-i9082.dtb` — rebuilt GT-I9082 device tree blob with the clean command line in `/chosen/bootargs`.
- `initramfs-i9082.cpio.gz` — minimal static ARM BusyBox rescue initramfs. It mounts proc, sysfs, devtmpfs and tmpfs run, logs to kmsg/tty0/console, searches only microSD for an ext4 Debian root, and falls back to a rescue shell. It never formats or writes internal eMMC.
- `boot-i9082-debian-6.12.121.img` — Android boot image v0 containing `zImage-dtb` and the initramfs, packed with the exact SBL offsets and clean cmdline. Size: `5,222,400` bytes, below the `8,388,608`-byte KERNEL limit.
- `kernel.config` — configuration used for the rebuild.
- `los23.2-local.patch` — local source changes used for this build, including the clean DTB bootargs.
- `KERNEL_CONFIG_AUDIT.md` — requested option audit and command-line configuration notes.
- `FLASH_INSTRUCTIONS.md` — mandatory stock-boot backup, microSD preparation, KERNEL-only flashing and rollback instructions. No flashing command has been executed.
- `SHA256SUMS` — checksums for all other files in this directory.

The kernel release is `6.12.121-i9082-zhaf-ge369d2554802-dirty`; the `dirty` suffix reflects the local source edits recorded in the patch.

## Distribution

These artifacts are distributed through the `arena/e1732665-hydra1` branch in `amirmasoud15/hydra1`. The GitHub draft release is not used for distribution of these branch-pushed files.

## Root filesystem contents and limitations

The foundation is the official `debuerreotype/docker-debian-artifacts` Bookworm `dist-arm32v7` rootfs (`bookworm/oci/blobs/rootfs.tar.gz`, Git blob `6a6c99c160eceaa175f78d82d1178508a3cc3de9`). The downloaded base archive was 44,241,637 bytes with SHA-256 `766fc48bba9e646f0893b8fb21c8c4ca716cc5619338ad7c38029678c716ec16`.

The staged rootfs adds:

- `/init` and `/usr/sbin/init`: a generic rescue-shell init that mounts proc, sysfs, devtmpfs, and tmpfs.
- Hostname `i9082-debian` and static console/device nodes.
- A static ARMv7 hard-float `/usr/bin/kmod`, with `depmod`, `insmod`, `lsmod`, `modinfo`, `modprobe`, and `rmmod` links in `/usr/sbin`.
- 53 compiled modules and depmod-generated indexes under `/usr/lib/modules/6.12.121-i9082-zhaf-ge369d2554802-dirty` (also accessible through `/lib/modules`).
- Versioned `zImage` and DTB files under `/boot`, refreshed with the clean-cmdline rebuild.

This is a **minimal rescue rootfs**, not a full systemd/desktop installation. The base has 88 packages and does not include systemd, ifupdown, NetworkManager, or a full network configuration. Those can be added after a working boot or by using a fuller Debian rootfs. No Android partition has been modified by these artifacts.

## Kernel and device-tree notes

- Source: `los23.2`, commit `e369d2554802f99ec357a4e8c9f68615c0ba8852`.
- Toolchain: GCC 14.2.0 and GNU binutils 2.40; Zig 0.14.1/musl was used for the static ARM kmod and minimal BusyBox utilities.
- `CONFIG_ARCH_MULTIPLATFORM=y` was retained as requested.
- `CONFIG_CMDLINE=""`; no root partition or legacy memory argument was guessed.
- The final configuration uses `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_FROM_BOOTLOADER=y`, with `CMDLINE_EXTEND` disabled, so bootloader arguments take precedence instead of being appended to the DTB arguments.
- The GT-I9082 DTB `/chosen/bootargs` and the boot image cmdline are both exactly `console=ttyS0,115200n8 earlycon rootwait`.
- The DTB identifies `Samsung Galaxy Grand Duos (GT-I9082)` and retains `stdout-path = "serial0:115200n8"`.
- Legacy `vc-cma-mem`, `mem=832M@...`, `androidboot.*`, and `buildvariant` arguments are not used. The DTB does **not** contain a Debian root-device argument; the initramfs discovers the microSD root instead.

## Verification performed

- Base and final gzip archives passed integrity checks and were extracted again.
- The base contained 694 ELF files; all were ARM and hard-float ABI.
- The final rootfs archive preserved numeric ownership and its symlink set matched the staging rootfs; no host-specific symlink target was introduced.
- The ARM kmod utility is a static, non-PIE ELF32 ARM hard-float executable with no dynamic interpreter.
- The minimal BusyBox is a static, non-PIE ELF32 ARM hard-float executable with no dynamic section; the initramfs contains root-owned device nodes and the required applet links.
- All 53 modules and depmod indexes were installed; `modules.dep`, aliases, symbols, and binary indexes are present.
- The DTB was decompiled and checked for the exact GT-I9082 model and clean bootargs.
- `vmlinux`, `Image`, and `zImage` linked successfully with GNU binutils.
- `zImage-dtb` was checked byte-for-byte as zImage followed by DTB.
- The boot image passed an independent header/payload check: `ANDROID!` magic, header v0, exact SBL addresses/offsets, clean cmdline, exact kernel/ramdisk payloads, and size below 8 MiB.

## Required before installation

No hardware boot test or validated installer is included. Before replacing Android, read `FLASH_INSTRUCTIONS.md` and:

1. Obtain and verify a full `stock_boot.img` backup of `/dev/block/mmcblk0p5`; keep safe copies off the device.
2. Prepare the microSD ext4 root and verify the actual GT-I9082 recovery/root-shell access.
3. Flash only `/dev/block/mmcblk0p5`, never recovery, efs, system, cache, HIDDEN, or userdata.
4. Perform a boot test on the GT-I9082 and use the documented rollback if it fails. Do not infer a boot partition from the GT-I9082L or flash these files blindly.
