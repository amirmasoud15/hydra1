# GT-I9082 Debian rescue boot image — flash and rollback instructions

**These instructions have not been executed. The boot image has not been boot-tested on hardware.**

Target only the Samsung GT-I9082 (`410a989a94421100`), not the GT-I9082L. The only internal partition that may be written is:

```text
KERNEL (/boot): /dev/block/mmcblk0p5
maximum size: 8,388,608 bytes (8 MiB)
```

Do **not** write `/dev/block/mmcblk0p6` (recovery), `/dev/block/mmcblk0p17` (efs), `mmcblk0p18` (cache/CSC), `mmcblk0p19` (system), `mmcblk0p20` (HIDDEN), or `mmcblk0p21` (userdata). The initramfs never formats or writes internal eMMC; it only considers microSD `/dev/mmcblk1p*` devices for its root filesystem.

No `stock_boot.img` backup is included. A verified full backup of the existing KERNEL partition is mandatory before proceeding. If you cannot make and verify that backup, stop.

## 1. Verify the downloaded artifacts on the host

```sh
cd i9082-debian
sha256sum -c SHA256SUMS
python3 - <<'PY'
from pathlib import Path
p = Path('boot-i9082-debian-6.12.121.img')
data = p.read_bytes()
assert data[:8] == b'ANDROID!', 'not an Android boot image'
assert len(data) <= 8_388_608, 'boot image exceeds KERNEL partition'
print('ANDROID! header and size: OK', len(data), 'bytes')
PY
```

The expected image size is `5,222,400` bytes. Its header is Android boot image v0, page size `4096`, with cmdline exactly:

```text
console=ttyS0,115200n8 earlycon rootwait
```

Do not add legacy Samsung 3.0.x arguments such as `vc-cma-mem`, `mem=832M@...`, `androidboot.*`, or `buildvariant`.

## 2. Prepare the microSD root filesystem

**Warning:** the following example destroys the selected microSD. Identify the correct removable disk with `lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS`, unplug other disks if possible, and replace the example `/dev/sdX` and `/dev/sdX1` with the actual devices. Never use `/dev/mmcblk0` or an internal eMMC partition for this step.

The simplest layout is one ext4 partition labeled `DEBIAN_ROOT`; the initramfs finds it by label. It also accepts an ext4 filesystem at exactly `/dev/mmcblk1p2`.

```sh
# Example only: SD is the whole microSD disk and PART is its first partition.
SD=/dev/sdX
PART=/dev/sdX1

sudo parted -s "$SD" mklabel msdos
sudo parted -s "$SD" mkpart primary 1MiB 100%
sudo mkfs.ext4 -L DEBIAN_ROOT "$PART"
sudo mkdir -p /mnt/i9082-root
sudo mount "$PART" /mnt/i9082-root
sudo tar -xzf debian-12.15-arm32v7-i9082-rootfs.tar.gz \
    -C /mnt/i9082-root --numeric-owner
sudo umount /mnt/i9082-root
```

If the host names the disk `/dev/mmcblk1`, use the corresponding partition name such as `/dev/mmcblk1p1`; do not confuse host naming with the phone's `/dev/mmcblk1p*` naming after boot.

## 3. Back up the stock KERNEL partition safely

Run these commands only from a known working GT-I9082 recovery/root shell with root privileges. `SAFE_DIR` must be a verified writable location on external storage (the prepared microSD or another external mount), **not** internal eMMC. The image and backup should also be copied off the phone before continuing.

```sh
BOOT_DEV=/dev/block/mmcblk0p5
SAFE_DIR=/verified/external/path

test -d "$SAFE_DIR"
# Do not proceed if KERNEL is mounted.
dd if="$BOOT_DEV" of="$SAFE_DIR/stock_boot.img" bs=1M status=progress
sync

# A full-partition backup is required for a complete rollback.
test "$(stat -c %s "$SAFE_DIR/stock_boot.img")" -eq 8388608
sha256sum "$SAFE_DIR/stock_boot.img"
```

Copy `stock_boot.img` to the host and verify that its hash matches. Keep at least two copies in safe locations. If the backup is not exactly `8,388,608` bytes, or its hash cannot be verified, do not flash.

## 4. Flash only the KERNEL partition

With the prepared microSD inserted and the verified image available at `SAFE_DIR` in the recovery shell:

```sh
BOOT_DEV=/dev/block/mmcblk0p5
BOOT_IMG="$SAFE_DIR/boot-i9082-debian-6.12.121.img"

test -f "$BOOT_IMG"
test "$(stat -c %s "$BOOT_IMG")" -le 8388608
sha256sum "$BOOT_IMG"       # compare with SHA256SUMS

dd if="$BOOT_IMG" of="$BOOT_DEV" bs=1M conv=fsync
sync
```

Power off and boot the GT-I9082 with the prepared microSD inserted. Watch the serial console. If it does not boot, use the rollback procedure below immediately.

## 5. Rollback to the stock boot image

Boot a known working recovery/root shell again. Restore the verified backup to the same external location if necessary, then run:

```sh
BOOT_DEV=/dev/block/mmcblk0p5
SAFE_DIR=/verified/external/path

dd if="$SAFE_DIR/stock_boot.img" of="$BOOT_DEV" bs=1M conv=fsync
sync

# Both hashes must match; this reads the complete 8 MiB partition.
sha256sum "$SAFE_DIR/stock_boot.img"
dd if="$BOOT_DEV" bs=1M status=none | sha256sum
```

Do not flash recovery, efs, system, cache, HIDDEN, or userdata during rollback. The backup and hash comparison are required before declaring the device restored.

## SBL header values used for this image

| Field | Value |
|---|---|
| `--base` | `0xa2000000` |
| `--kernel_offset` | `0x00008000` |
| `--ramdisk_offset` | `0x01000000` |
| `--second_offset` | `0x00f00000` |
| `--tags_offset` | `0x00000100` |
| `--pagesize` | `4096` |
| header version | `0` |

Resulting load addresses are kernel `0xa2008000`, ramdisk `0xa3000000`, second stage `0xa2f00000`, and tags `0xa2000100`. The DTB is appended to the kernel; no separate DTB section is supplied to `mkbootimg`.
