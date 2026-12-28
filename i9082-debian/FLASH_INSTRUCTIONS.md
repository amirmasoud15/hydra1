# GT-I9082 Debian rescue boot image — flash and rollback instructions

**These instructions have not been executed on hardware. The boot image and TWRP ZIPs have not been boot-tested on a physical phone.**

Target only the Samsung **GT-I9082**, not the GT-I9082L. The supplied identifier/layout is `410a989a94421100`; it remains not independently device-verified. Confirm the actual device and recovery layout before using any command.

The only internal partition that may receive a boot image is:

```text
KERNEL (/boot): /dev/block/mmcblk0p5
maximum size: 8,388,608 bytes (8 MiB)
```

Never write p1/p4 (cal/RF_CAL), p6 (RECOVERY), p7 (modem), p9/p10 (SBL1/SBL2), p11 (PARAM), p17 (efs), p18 (cache/CSC), p20 (HIDDEN), or p21 (userdata). p19 (system) is not a boot target. The new installer permits p19 **only** as a guarded rootfs destination when it is unmounted and empty, or when it is a previously validated marked installation. A normal nonempty Android system partition is refused.

No stock boot backup is included in the repository. A verified full backup is mandatory before proceeding. The installer uses `/sdcard/stock_boot_backup_before_debian.img` and `/sdcard/stock_boot_backup_before_debian.img.sha256`; it never overwrites an invalid existing backup.

## 1. Verify the downloaded artifacts on the host

```sh
cd i9082-debian
sha256sum -c SHA256SUMS
unzip -t GT-I9082-Debian-12.15-Kernel-6.12.121-TWRP.zip
unzip -t GT-I9082-Restore-Stock-Boot-TWRP.zip
python3 - <<'PY'
from pathlib import Path
p = Path('boot-i9082-debian-6.12.121.img')
data = p.read_bytes()
assert data[:8] == b'ANDROID!', 'not an Android boot image'
assert len(data) == 5_738_496, 'unexpected boot image size'
assert len(data) <= 8_388_608, 'boot image exceeds KERNEL partition'
assert data[64:64+512].split(b'\0', 1)[0] == b'console=ttyS0,115200n8 earlycon rootwait quiet loglevel=0 vt.global_cursor_default=0 logo.nologo'
print('ANDROID! header, size, and cmdline: OK', len(data), 'bytes')
PY
```

The image is Android boot image v0, page size `4096`, with cmdline exactly:

```text
console=ttyS0,115200n8 earlycon rootwait quiet loglevel=0 vt.global_cursor_default=0 logo.nologo
```

Do not add legacy Samsung 3.0.x arguments such as `vc-cma-mem`, `mem=832M@...`, `androidboot.*`, or `buildvariant`.

## 2. Prepare the microSD root target

The recommended TWRP workflow lets the installer extract the rootfs into an **empty ext4 microSD p2**. An optional filesystem label must be exactly `DEBIAN_ROOT`, and the label is accepted only for `/dev/block/mmcblk1p2` or `/dev/mmcblk1p2` on the phone. Do not use a label on p1 or another partition as an implicit target.

**Warning:** formatting or partitioning can destroy the selected microSD. Identify the correct removable disk with `lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS`, unplug other disks if possible, and verify the phone's actual device names. Never use `/dev/mmcblk0` or an internal eMMC partition for this preparation step. Use a verified partitioning workflow to create the **second** partition first; a generic one-partition example is not sufficient. After confirming that `PART` is exactly the intended microSD p2 and that formatting it is acceptable, the format command is:

```sh
PART=/dev/sdX2       # placeholder only; verify before use
sudo mkfs.ext4 -L DEBIAN_ROOT "$PART"
```

If the phone names the removable disk `mmcblk1`, its corresponding partition is `mmcblk1p2`; do not confuse host names with the phone's `/dev/mmcblk1p*` names after boot. The installer requires at least 512 MiB free on the target and 192 MiB free in recovery `/tmp` for staging.

An advanced manual extraction is possible only after verifying the rootfs archive hash. For TWRP reuse, also create the provenance marker after extraction:

```sh
printf '%s\n' '5f66959e92da248b51f2878961e0b4e22f5ad584b878cb195c35dac1d363dde6' \
  > /mnt/i9082-root/etc/i9082-debian-rootfs.sha256
```

Do not manually extract into a nonempty p19. If p19 is intentionally used as the guarded fallback, it must be unmounted and empty before the installer extracts, or already contain the same valid marker and an executable init.

## 3. Install with the supplied TWRP ZIP

1. Copy `GT-I9082-Debian-12.15-Kernel-6.12.121-TWRP.zip` to storage accessible by TWRP.
2. Boot TWRP on the verified GT-I9082. The shell `update-binary` checks `ro.product.device`, `ro.product.model`, and `ro.hardware`. It accepts exact case-insensitive identifiers `i9082`, `gt-i9082`, `baffin`, `capri`, or `capri_ss_baffin`; any present mismatch, including GT-I9082L, aborts. Missing properties produce warnings, and no recognizable identity aborts.
3. Choose **Install** and select the installer ZIP. Its minimal dummy `updater-script` is intentional; the shell backend uses `ui_print` on the recovery output descriptor.
4. Before any partition write, the script lists the ZIP (BusyBox 1.21 `unzip` has no `-t` test mode) and verifies the embedded boot-image and rootfs SHA-256 hashes by streaming both payloads. It then ensures the stock KERNEL backup exists and is valid.
5. The boot script boots p19 (the internal Debian root) first \u2014 inspection-mounted read-only, validated by Debian identity + executable init, then mounted read-write \u2014 and falls back to microSD p2 by exact path or accepted label. No clean-extraction marker is required to boot p19. Initial target inspection uses `ro,noload` to avoid ext4 journal replay. A mounted or nonempty unmarked target aborts.
6. The rootfs is extracted into temporary staging, checked for an executable init and unsafe paths, copied to the empty target, marked, synced, and unmounted. Only after that succeeds does it write the boot image to `/dev/block/mmcblk0p5` and run `sync`.
7. Reboot only after the installer reports completion. Keep the stock backup and its sidecar safe, and make additional copies off the phone.

If installation stops with an error, do not retry blindly. Read the `ui_print` message, preserve the backup, and inspect the selected target. A failed staged copy can leave a partial target; the installer will refuse to overwrite it on a later attempt and will not write p5.

## 4. Manual stock KERNEL backup (required for manual flashing)

Run these commands only from a known working GT-I9082 recovery/root shell with root privileges. `/sdcard` must be writable. Do not proceed if KERNEL is mounted.

```sh
BOOT_DEV=/dev/block/mmcblk0p5
BACKUP=/sdcard/stock_boot_backup_before_debian.img
BACKUP_HASH=$BACKUP.sha256

test -d /sdcard
test -b "$BOOT_DEV"
dd if="$BOOT_DEV" of="$BACKUP" bs=1M
sync

test "$(wc -c < "$BACKUP")" -eq 8388608
sha256sum "$BACKUP" > "$BACKUP_HASH"
sha256sum -c "$BACKUP_HASH"
```

The backup must be exactly `8,388,608` bytes and have a valid `ANDROID!` header. Copy it and the sidecar to a host and verify them there. Keep at least two copies in safe locations. If the backup cannot be verified, stop. The installer will retain an existing backup only when its size and sidecar hash verify; it will not overwrite a bad one.

## 5. Manual flash of only KERNEL (advanced)

Use this only after completing the backup above and preparing a validated root target. The following is documentation, not a command that has been run:

```sh
BOOT_DEV=/dev/block/mmcblk0p5
BOOT_IMG=/verified/external/path/boot-i9082-debian-6.12.121.img

test -b "$BOOT_DEV"
test -f "$BOOT_IMG"
test "$(wc -c < "$BOOT_IMG")" -le 8388608
test "$(dd if="$BOOT_IMG" bs=8 count=1 2>/dev/null)" = 'ANDROID!'
sha256sum "$BOOT_IMG"       # compare with SHA256SUMS

dd if="$BOOT_IMG" of="$BOOT_DEV" bs=1M conv=fsync
sync
```

Power off and boot the GT-I9082 with the prepared microSD inserted. Watch the serial console. If it does not boot, use the rollback procedure below immediately.

## 6. Restore with the supplied TWRP ZIP

Boot TWRP on the verified GT-I9082 and install `GT-I9082-Restore-Stock-Boot-TWRP.zip`. The restore backend requires:

- the exact `/sdcard/stock_boot_backup_before_debian.img` regular file;
- its `.sha256` sidecar;
- an exactly 8 MiB backup with a valid `ANDROID!` header and matching SHA-256;
- an unmounted `/dev/block/mmcblk0p5` and accepted GT-I9082 identity.

It verifies everything before writing, restores only p5, runs `sync`, and hashes the restored partition again. A missing or invalid backup aborts without a restore write.

## 7. Manual rollback

The supplied restore ZIP is preferred. The equivalent manual procedure is:

```sh
BOOT_DEV=/dev/block/mmcblk0p5
BACKUP=/sdcard/stock_boot_backup_before_debian.img
BACKUP_HASH=$BACKUP.sha256

test -b "$BOOT_DEV"
test -f "$BACKUP"
test -f "$BACKUP_HASH"
test "$(wc -c < "$BACKUP")" -eq 8388608
sha256sum -c "$BACKUP_HASH"

dd if="$BACKUP" of="$BOOT_DEV" bs=1M conv=fsync
sync

# Both hashes must match; this reads the complete 8 MiB partition.
sha256sum "$BACKUP"
dd if="$BOOT_DEV" bs=1M 2>/dev/null | sha256sum
```

Do not flash recovery, efs, modem, SBL, PARAM, cache/CSC, system, HIDDEN, or userdata during rollback.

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
