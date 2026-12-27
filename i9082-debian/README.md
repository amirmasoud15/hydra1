# GT-I9082 Debian ARMhf artifact set

Target: **Samsung GT-I9082 (not GT-I9082L)**  
Status: **artifact preparation and static verification completed; installation and hardware boot validation are not completed.**

## Files

- `debian-12.15-arm32v7-i9082-rootfs.tar.gz` — Debian 12.15 ARM32v7/armhf root filesystem with a generic rescue init, ARM kmod tools, the kernel modules, and versioned boot files.
- `zImage-6.12.121-i9082-zhaf-ge369d2554802-dirty` — built ARM zImage.
- `zImage-dtb` — the zImage above followed by the complete GT-I9082 DTB. This combined file is for downstream packaging/testing only and is **not** a validated flashable image.
- `bcm28155-samsung-i9082.dtb` — GT-I9082 device tree blob.
- `kernel.config` — configuration used for the build.
- `los23.2-local.patch` — local source changes used for this build.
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
- Versioned `zImage` and DTB files under `/boot`.

This is a **minimal rescue rootfs**, not a full systemd/desktop installation. The base has 88 packages and does not include systemd, ifupdown, NetworkManager, or a full network configuration. Those can be added after a working boot or by using a fuller Debian rootfs. No Android partition has been modified by these artifacts.

## Kernel and device-tree notes

- Source: `los23.2`, commit `e369d2554802f99ec357a4e8c9f68615c0ba8852`.
- Toolchain: GCC 14.2.0 and GNU binutils 2.40; Zig 0.14.1/musl was used for the static ARM kmod utility.
- `CONFIG_ARCH_MULTIPLATFORM=y` was retained as requested.
- `CONFIG_CMDLINE=""`; no root partition was guessed.
- The DTB identifies `Samsung Galaxy Grand Duos (GT-I9082)` and retains the generic inherited console argument `console=ttyS0,115200n8` plus `stdout-path = "serial0:115200n8"`.
- Android-specific boot arguments were removed from the GT-I9082 DTS. The DTB does **not** contain a Debian root-device argument.

## Verification performed

- Base and final gzip archives passed integrity checks and were extracted again.
- The base contained 694 ELF files; all were ARM and hard-float ABI.
- The final archive preserved numeric ownership and contained no host absolute symlinks.
- The ARM kmod utility is a static, non-PIE ELF32 ARM hard-float executable with no dynamic interpreter.
- All 53 modules and depmod indexes were installed; `modules.dep`, aliases, symbols, and binary indexes are present.
- The DTB was decompiled and checked for the exact GT-I9082 model and absence of Android boot arguments.
- `vmlinux`, `Image`, and `zImage` linked successfully with GNU binutils.

## Required before installation

No installer, flashing command, partition table, recovery layout, boot test, or hardware validation is included. Before replacing Android:

1. Obtain the actual GT-I9082 partition table and bootloader/recovery details from the device.
2. Back up the existing Android/boot data and verify the target partitions.
3. Supply the real root partition in the bootloader command line (for example, a `root=/dev/...` argument appropriate to the actual device), and configure networking/services as needed.
4. Perform a boot test on the GT-I9082. Do not infer a boot partition from the GT-I9082L or flash these files blindly.
