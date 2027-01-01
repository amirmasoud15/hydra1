# GT-I9082 Debian rescue boot image — flash and rollback instructions

**Boot images listed under 'Device-verified boot images' below have been flashed and boot-tested on a physical GT-I9082. The TWRP ZIP install/restore flows have not yet been executed on hardware; treat sections 3 and 6 as not yet verified.**

Target only the Samsung **GT-I9082**, not the GT-I9082L. The supplied identifier/layout is `410a989a94421100`; it remains not independently device-verified. Confirm the actual device and recovery layout before using any command.

The only internal partition that may receive a boot image is:

```text
KERNEL (/boot): /dev/block/mmcblk0p5
maximum size: 8,388,608 bytes (8 MiB)
```

Never write p1/p4 (cal/RF_CAL), p6 (RECOVERY), p7 (modem), p9/p10 (SBL1/SBL2), p11 (PARAM), p17 (efs), p18 (cache/CSC), p20 (HIDDEN), or p21 (userdata). p19 (system) is not a boot target. The installer uses p19 as the **only** rootfs destination, guarded: p19 must be unmounted; an empty p19 installs fresh, an already-current marked root is reused as-is, and any other non-empty p19 is **never erased automatically**: the installer aborts and preserves the data unless the explicit-confirmation sentinel file `/sdcard/i9082-wipe-p19` exists (it is removed after use), or p19 was wiped empty in TWRP beforehand (an empty p19 installs fresh). microSD rootfs targets are not supported.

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
assert len(data) == 7_430_144, 'unexpected boot image size'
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

## 2. Prepare the internal p19 root target

The installer installs the rootfs **only** on internal p19 (`/dev/block/mmcblk0p19`); microSD is never used. For a fresh installation p19 must be an **empty ext4** filesystem (apart from `lost+found`). To reuse an existing installation, p19 must already contain a marked clean Debian root for this exact archive. Any other non-empty p19 is **automatically formatted** by the installer: every top-level entry, including `lost+found`, is cleared before the staged rootfs is copied. (Formatting destroys previous p19 contents, including a stock Android system, so confirm p19 holds nothing you need first.)

**Warning:** making p19 empty destroys whatever is on the Android `system` partition. Confirm `/dev/block/mmcblk0p19` is the intended target, unmount it, and only then wipe/format it. Never format any other internal partition. From the phone's TWRP terminal, for example:

```sh
umount /dev/block/mmcblk0p19 2>/dev/null || true
mkfs.ext4 /dev/block/mmcblk0p19
```

The installer requires at least 512 MiB free on the target and 192 MiB free in recovery `/tmp` for staging.

## 3. Install with the supplied TWRP ZIP

1. Copy `GT-I9082-Debian-12.15-Kernel-6.12.121-TWRP.zip` to storage accessible by TWRP.
2. Boot TWRP on the verified GT-I9082. The shell `update-binary` checks `ro.product.device`, `ro.product.model`, and `ro.hardware`. It accepts exact case-insensitive identifiers `i9082`, `gt-i9082`, `baffin`, `capri`, or `capri_ss_baffin`; any present mismatch, including GT-I9082L, aborts. Missing properties produce warnings, and no recognizable identity aborts.
3. Choose **Install** and select the installer ZIP. Its minimal dummy `updater-script` is intentional; the shell backend uses `ui_print` on the recovery output descriptor.
4. Before any partition write, the script lists the ZIP (BusyBox 1.21 `unzip` has no `-t` test mode) and verifies the embedded boot-image and rootfs SHA-256 hashes by streaming both payloads. It then ensures the stock KERNEL backup exists and is valid.
5. The boot script (built on the `boot-anim-v4.img` template) boots p19 (the internal Debian root) — animation, splash, mount read-write, a light Debian-identity + executable-init check, then `switch_root` to the rootfs PID 1 script — microSD is never used. No clean-extraction marker is required to boot p19.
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

Power off and boot the GT-I9082. Watch the serial console. If it does not boot, use the rollback procedure below immediately.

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

## Firmware-only update without reinstalling

If a Debian rootfs is already installed on p19, do **not** reflash the full ZIP just for firmware changes: the installer will refuse to erase your data (see above) and abort. Instead, on the booted system (manual or systemd shell), copy the firmware files out of the ZIP and reboot:

```sh
mkdir -p /tmp/u
unzip -p /sdcard/GT-I9082-Debian-12.15-Kernel-6.12.121-TWRP.zip debian-12.15-arm32v7-i9082-rootfs.tar.gz | tar -xzf - -C /tmp/u ./usr/lib/firmware
cp /tmp/u/usr/lib/firmware/brcm/brcmfmac4334-sdio.bin /tmp/u/usr/lib/firmware/brcm/brcmfmac4334-sdio.txt /usr/lib/firmware/brcm/
cp /tmp/u/usr/lib/firmware/regulatory.db /tmp/u/usr/lib/firmware/regulatory.db.p7s /usr/lib/firmware/
ln -sf brcmfmac4334-sdio.bin /usr/lib/firmware/brcm/brcmfmac4334-sdio.samsung,baffin.bin
ln -sf brcmfmac4334-sdio.txt /usr/lib/firmware/brcm/brcmfmac4334-sdio.samsung,baffin.txt
sync
```

Then reboot (`i9082-poweroff reboot` in manual mode, `systemctl reboot` under systemd). Saved Wi-Fi configuration and all other data are preserved. For a completely fresh install instead, wipe p19 in TWRP (or create `/sdcard/i9082-wipe-p19`) and flash the ZIP.

## Boot image status (updated 2027-01-01, corrected)

> **Correction:** an earlier revision of this section called `gpuallgcc11` "device-verified known-good" and "VNC stable". That was wrong: the `glxinfo -B` success (Broadcom VC4 V3D 2.1, `direct rendering: Yes`, `Accelerated: yes`) was captured on a **gpuallgcc10** boot. Proof: gcc11 `KHSTWAIT` log lines always carry a `polls=%d` field; every device log captured so far lacks it, so the running kernel has always been gcc10. `gpuallgcc11` has **not yet been flashed/booted on hardware** — treat it as untested.

Device-flashed and boot-tested on GT-I9082:

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc10.img` — 7,491,584 B, SHA-256 `9a1ab5fe4ffd49811b85983d005594641e0a86e02f6e3f19df0591ece86141ee`. Direct rendering confirmed (`glxinfo -B`: VC4 V3D 2.1, Mesa 22.3.6). **Known wedge:** under submit flood (heavy local clicking/dragging or VNC) Xorg eventually blocks in D state on the firmware bulk channel after ~1200-3200 submits and the desktop/VNC freeze; recovery requires a full reboot (`dex stop` cannot kill a D-state Xorg). Latest reproduction: 2027-01-01, Xorg D-state during a dex-local touch/drag capture. Not a daily-stable image.

Tested on hardware 2027-01-01 — **unstable, do not use**:

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc11.img` — 7,487,488 B, SHA-256 `e8fda83f213da36ef121c5b204a9fbf9d58b9cba6fe1dd059426e9890dc601ea`. gcc10 plus WAIT-status polling in `vc_khrn_wait`. Device result: Xorg wedged in D state at submit seq 48 (uptime 294 s, Xorg PID D-state); the unmem bulk `id=221` never completed (30 s bulk timeout, then `-ETIMEDOUT` cascade). Dump header: `submits=53 wait_ok=47 shows=22 polls=0 timeouts=5` — WAIT replies always returned `status=0` on the first try, so the polling loop never engaged and changed nothing. Same wedge signature as gcc10 (one bulk never completes), reached far earlier. Roll back to gcc10 below.

Current known-good (device-tested 2027-01-01):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc12.img` — 7,487,488 B, SHA-256 `1f0fa86fd9623dc193e278220d95fc8a1fce57a8f5f89886f1649dfebfcfddd6`. Identical to gcc11 plus `vchiq-no-requeue-on-signal.patch`: the bulk-waiter loop in `vchiq_bulk_transmit` now uses non-interruptible `wait_for_completion_timeout`, so a signal can no longer make it return `-EAGAIN` after the bulk is already on the wire (which abandons the back chunk and desyncs the firmware bulk stream). **This was the wedge root cause.** Device proof: full `glmark2` run completed (Score 189; texture scenes 136-146 FPS, build 120-133 FPS) — tens of thousands of submits under flood with no D-state wedge, where gcc10 died at submit 3174 and gcc11 at submit 48. Local display and VNC both work; minor VNC lag remains (x11vnc framebuffer read ~21 MB/s; use `-ncache`). Flash only p5; verify via build `#13` in `uname` and/or `polls=` in `KHSTWAIT` lines.

Untested candidate (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc13.img` — 7,487,488 B, SHA-256 `22087aabd2a6ab6c6306df3162a6f175efa804bcd7d4e6f15be0cbf4becd1b12`. gcc12 plus two display fixes: (1) R/B swap — `vc_drm_fmt_to_khrn()` now returns the inverted KHST format values (`XRGB8888->0x00008428`, `XBGR8888->0x0000e428`, `ARGB8888->0x00009428`, `ABGR8888->0x0000f428`) and `DRM_FORMAT_XRGB8888` is first in the plane format list so Xorg picks a standard XRGB8888 primary; (2) icon-hover damage — `vc_kona_flush_wfc()` now always re-shows the full plane on every commit (dropped the cached `wfc_shown_*` skip) so restored regions can't stay on a stale WFC stream source. Rotation/touch direction are userspace (`xrandr --rotate` + touch matrix), not kernel. Verify via build `#14`; test: desktop colours correct (`xsetroot -solid red` shows red), icon colour restored after hover, and glmark2 still renders correct colours. Roll back to gcc12 if colours invert the wrong way.

Diagnostic build (built 2027-01-01, logging only, no behaviour change):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc14.img` — 7,487,488 B, SHA-256 `0b03dc8237d05a27ff8e36d78ad7907f8e5b694cbb94e306e2c0a1c6297f3c7c`. gcc13 plus per-change logging: `fb_create ok fmt=%p4cc ...` for every new FB and `showfmt fmt=%p4cc khrn=0x%x ...` whenever a BO's shown KHST format changes. Purpose: on kernel #14 the LXDE desktop was still R/B-swapped although the `#14` fbcon boot show used `fmt=0xe428` (fbcon FB is `XBGR8888` because colorfix6 `drm_format_from_depth(24)` returns `XBGR8888`; raw-byte test proved `0xe428` expects `[R,G,B,X]`). The Xorg primary FB fourcc on #14 is therefore still unknown; this build logs it. Verify via build `#15`.

Format-mapping direction test (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc15.img` — 7,487,488 B, SHA-256 `a54a0bd0803334efbaaeff4c8b7c831aedc621cc6b1563be3600991bcac1b66a`. gcc14 (logging included) with the khrn format mapping **reverted to the original direction** (`XRGB8888->0x0000e428`, `XBGR8888->0x00008428`, `ARGB8888->0x0000f428`, `ABGR8888->0x00009428`), format list still XRGB-first. Rationale: gcc14 logs proved the Xorg primary FB is `XR24` yet still showed swapped colours under `0x8428`, while the raw-byte test only proved `0x0000e428` expects `[R,G,B,X]` — the `0x8428` half of the "proven" table was inferred, never measured. This build measures it two ways: LXDE under `XR24->0xe428`, and a `/dev/fb0` raw-byte test under `XB24->0x8428` (dex stopped). Verify via build `#16`; expect log lines `showfmt fmt=XR24 ... khrn=0xe428` (dex) and `showfmt fmt=XB24 ... khrn=0x8428` (fbcon).

Direction re-test (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc16.img` — 7,483,392 B, SHA-256 `1521047936064f220b9a610dc4940a71d54c2073465620da027f72998309bca8`. gcc15 (logging included) with mapping back to the gcc13 direction (`XRGB8888->0x00008428`, `XBGR8888->0x0000e428`, `ARGB8888->0x00009428`, `ABGR8888->0x0000f428`). Device evidence forcing this: on #16, `xsetroot -solid red` showed **red in VNC but blue on the panel** — the BO data is honest XRGB8888, so the swap is purely the firmware's interpretation of the khrn fmt value; `0x0000e428` is proven to read byte0 as R, so XR24 needs the byte0=B value. The earlier "still swapped on #14" claim was inferred from the fbcon boot log, never visually checked on LXDE. Verify via build `#17` and `showfmt fmt=XR24 ... khrn=0x8428`; panel must show red for `xsetroot -solid red`. If still swapped, next candidate is `0x00009428` for XR24.

ARGB-family candidate (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc17.img` — 7,487,488 B, SHA-256 `a162188799bb66008df9d10cb66c9f7d243df2b2c1569c8777e370fac3bcd4a7`. gcc16 with only the `DRM_FORMAT_XRGB8888` case changed to `KHRN_FMT_ARGB_8888_RSO (0x0000f428)` (logging retained; expect `showfmt fmt=XR24 ... khrn=0xf428`). Evidence: on #17 (gcc16, XR24->0x00008428) the panel still showed blue for `xsetroot -solid red` while VNC showed red — BO data is honest XRGB8888, and both X-family values (0x00008428 tested on LXDE, 0x0000e428 proven on fbcon) read byte0 as R. The byte0=B value must be in the ARGB family; 0x0000f428 is tried first, 0x00009428 is the fallback. Verify via build `#18`: panel must show red for solid red (VNC red as control).

Kernel R/B swap-copy (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc18.img` — 7,487,488 B, SHA-256 `2ca8b33b5a315805ec10155109a4cf9f31cca6884ae63ce33320fa319babd958`. Mapping experiments exhausted: XR24 shown with khrn 0x0000e428 (#16), 0x00008428 (#17) and 0x0000f428 (#18) all rendered red as blue on the panel while VNC showed red correctly — the firmware scanout stream reads byte0 as R regardless of the task_show fmt value (the panel is driven by the WFCI/task_show path; the FBUF fallback is disabled when WFC init succeeds). gcc18 therefore stops relying on fmt semantics: in `vc_kona_flush_wfc`, XRGB8888/ARGB8888 scanout BOs are copied into the per-plane shadow with R/B bytes swapped (same shadow mechanism as the detile path; full frame each commit, after the BO retire wait and with the same cache sync) and shown with the proven byte0=R fmt (0x0000e428 for XR24, 0x0000f428 for ARGB8888). XBGR/ABGR/RGB565 BOs (fbcon, cursor) go direct unchanged. Verify via build `#19`: `dmesg | grep rswap` should show `rswap show: fmt=XR24 khrn=0xe428 ...`; panel must show red for `xsetroot -solid red`. Watch for added lag from the full-frame copy.

Black-panel follow-up fixes (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc19.img` — 7,487,488 B, SHA-256 `282ebbaa88f607838017cf1c42e2fc8f53652ed816f8271ecb6d530910b25760`. On #19 (gcc18) the panel was black while Xorg/x11vnc stayed alive and `brightness=0`. gcc19 applies the external review fixes in order: (1) backlight sanity — `vc_kona_crtc_atomic_enable` now forces the backlight class device on at max brightness (`FB_BLANK_UNBLANK`, borrowed pointer from `backlight_device_get_by_type`, no ref taken), and `dex` extracts the real `XAUTHORITY` from the running Xorg `-auth` cmdline (so `xset s off -dpms` + `dpms force on` cannot silently fail on a stale `/root/.Xauthority`) and forces `bl_power=0` + max brightness via sysfs; NOTE the updated `dex` (SHA-256 `ab8e1c729361abd403c7ad15b52e0fce64b089088568bbff5f9e78cc8430f461`) must be copied to `/usr/local/bin/dex` on the device separately — flashing the boot image does not update it. (2) Dedicated per-plane `shadow_stream` for shadow scanout (detile + linear swap): task_show and the scene element now use a stream created strictly for the shadow umem instead of re-pointing the BO's stream (firmware may ignore umem changes on an existing stream); the shadow stream is destroyed/recreated when the shadow backing store grows. (3) `rswap pix` ratelimited logging of source vs swapped sample pixels (src0/dst0/srcmid/dstmid) right before task_show. (4) Linear shadow allocation/umem_wrap size is `PAGE_ALIGN(need)`. The linear copy was already a u32 loop in gcc18. Verify via build `#20`: after `dex`, `cat /sys/class/backlight/*/brightness` must be max (panel lit); `dmesg | grep "rswap pix"` must show dst = src with bytes 0/2 swapped and non-zero where src is non-zero; then `pkill pcmanfm` + `xsetroot -solid red` must show red on the panel (VNC as control).

Live shadow refresh (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc20.img` — 7,487,488 B, SHA-256 `77f3dea3f6a7ea56516d5d62a721f396b9ab0f8b5868debcc752936317505ec4`. Root cause of the black panel found and proven on #19: the rswap colors are correct (forcing commits with a rotate showed the correctly-colored desktop), but Xorg modesetting logs `Disabling kernel dirty updates, not required.` for single-buffered drawing and stops issuing commits — in the direct-BO path the firmware reads live BO memory so this was invisible, but a commit-time shadow copy stays frozen on the first (black) frame. gcc20 therefore refreshes the shadow automatically: whenever a swap_rb plane shows its shadow, a delayed work (`vc_kona_rswap_work`, 16 ms period, under `wfc_mutex`, fence-gated) re-copies BO->shadow with R/B swap using the NEON blit (`vc_kona_rswap_copy`, pitch-aware so rotated FBs copy in source orientation) and cache flushes — no RPC needed since the firmware stream already points at the shadow umem. A `dirtyfb` hook (custom `vc_kona_fb_funcs` via `drm_gem_fb_create_with_funcs`) also schedules an immediate refresh. Refresh deactivates when the plane is shown direct again or on CRTC atomic_disable (work cancelled, FB refs dropped). Verify via build `#21`: after `dex` the desktop must appear and update live **without** any xrandr rotate; colors correct on the panel; check lag (16 ms refresh copies 1.5 MB/frame) and icon hover behaviour.

Hardware cursor plane (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc21.img` — 7,487,488 B, SHA-256 `ae49fc62cc5a21303868ba77049791b919a1bb45d1fea303083709d837225c65`. The driver exposed only PRIMARY + OVERLAY planes (no `DRM_PLANE_TYPE_CURSOR`), so the desktop pointer was broken (modesetting fell back to overlay-as-cursor heuristics / software rendering into the primary). gcc21 makes plane 1 a real CURSOR plane (default zpos topmost); the legacy cursor ioctl path needs no driver code in 6.12 (`drm_mode_cursor_universal` handles it via the CURSOR plane; `.cursor_set = NULL` left explicit). Cursor ARGB BOs go through the existing swap_rb shadow+refresh machinery like the primary. Verify via build `#22`: reboot, `dex`, desktop pointer must be a proper hardware cursor (correct shape/transparency, hotspot at the click point, correct under the rotated 800x480 display); also confirmed via `dmesg | grep fb_create` showing the cursor-sized FB on the cursor plane.

Hardware cursor rotation/hotspot + dex auto-rotate (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc22.img` — 7,487,488 B, SHA-256 `35f43678bf23ffdd95119cb9b99f155b915ab582200e99ea7301bceea8bf4e15`. Device evidence on #22 (gcc21): kernel flashed/booted, but `xrandr` showed portrait normal (480x800 — dex never rotates), the cursor plane had `fb=0` in the debugfs dri state (hardware cursor unused: the legacy SetCursor ioctl fails because gcc21 passed NULL as the CRTC cursor plane, so Xorg falls back to a software cursor), and touch motion comes from the on-device `i9082-touchpad.py` daemon (cyttsp4 absolute -> uinput relative with mapping `dx=+raw_y, dy=-raw_x`, i.e. tuned for rotate-left landscape). On the portrait screen that mapping moves the cursor reversed relative to the finger. gcc22 fixes the kernel side: (1) the real cursor plane is passed to `drm_crtc_init_with_planes` so the legacy cursor ioctl works via `drm_mode_cursor_universal`; (2) `DRIVER_CURSOR_HOTSPOT` is set, so `HOTSPOT_X/Y` properties exist on the cursor plane and the core stores legacy hot_x/hot_y; (3) `vc_kona_flush_wfc` gives the cursor element the primary plane's rotation (cursor clients never set cursor rotation — it stayed ROTATE_0, so the bitmap would show sideways/reversed on a rotated screen) and subtracts the hotspot rotated into display space (DRM ROTATE_90 = 90 deg CCW, ROTATE_270 = 90 deg CW, y-down image coords). The updated `dex` (SHA-256 `6618da4efb9d1841fcb31ec85e9e090acf715627e120513ed3c560a9f27d623b`) additionally applies `xrandr --rotate left` on every start (override `DEX_ROTATE=right|normal`; right would also need the touchpad daemon signs flipped) so screen and daemon mapping agree; the daemon itself is unchanged. NOTE the updated `dex` must be copied to `/usr/local/bin/dex` on the device separately — flashing the boot image does not update it. Verify via build `#23`: flash, copy the new dex, reboot, `dex` must print the rotate line and show 800x480 landscape; the cursor must follow the finger, and while the pointer is visible the debugfs dri state should show a non-zero fb on plane-1 (hardware cursor in use) with the arrow upright and its tip at the touch point.

Lag/icon-jump follow-up + corrected install (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc23.img` — 7,487,488 B, SHA-256 `0d6d0bbc09bfbc7567b003a384a470333aa1e6f7e0fb7af965a9800dfaa873da`. Device diag after gcc22 was published: the phone was still running `#22` — the gcc22 image and new dex had never reached the device (no `/root/dex`; `/usr/local/bin/dex` still the old SHA-256 `ab8e1c72...f461`), the screen was portrait normal, and `/var/log/Xorg.0.log` showed an on-device config forcing `SWcursor true`, which keeps the hardware cursor off regardless of kernel. The reported lag/jumping icons on #22 traced to the shadow-refresh workqueue itself: `top` showed the kworker at ~39% CPU (full 1.5 MB copy + cache flushes every 16 ms) racing the software-cursor draws into the primary (torn frames). gcc23 includes all gcc22 changes plus: (1) `vc_kona_flush_wfc` reuses an already-live shadow for the same fb/fmt/dims in the current WFC epoch instead of re-copying the full frame + re-issuing task_show on every commit (hardware-cursor moves no longer duplicate the workqueue copy; the tiled path is likewise guarded by `!use_shadow`); (2) the rswap workqueue skips a BO whose seqno has not finished yet (no torn GPU frames, retried next tick); (3) refresh period 16 ms -> 33 ms (halves workqueue CPU on the Cortex-A9; dirtyfb still kicks an immediate refresh). Install path corrected after the missed gcc22 install: the on-device installer downloads image + dex over IP-pinned jsDelivr (phone DNS is dead), verifies SHA-256 of both, backs up p5, flashes with readback verify, installs dex to `/usr/local/bin/dex`, flips `SWcursor` true->false under `/etc/X11/xorg.conf.d`, and reboots only after every step succeeded. Verify via build `#24`: `uname` shows #24, `dex` prints the rotate line, `xrandr` shows 800x480, the debugfs dri state shows a non-zero fb on plane-1 while the pointer is visible, `top` kworker share is well below the #22 ~39%, icons are stable, and the cursor follows the finger upright.

Black-screen rollback of gcc23 experiments (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc24.img` — 7,487,488 B, SHA-256 `1e1d937f3fc6c696a064132d4a73519f0a93defa0f635529a258f3f6d06437a6`. Device outcome: after install23 (gcc23 flashed, new dex installed, `SWcursor` flipped to false, reboot), the panel went black. gcc24 therefore reverts the two gcc23-only experiments — the live-shadow reuse skip in `vc_kona_flush_wfc` and the `finished_seqno` gate in `vc_kona_rswap_work` — back to the proven gcc20-gcc22 behaviour (full copy + task_show on every commit; fence-gated periodic workqueue refresh). Code audit: `finished_seqno` only advances on slot-retire and WAIT paths, so the gate could starve the refresh and freeze the shadow on its first (black) frame, and the reuse skip removed exactly the commit-time copies that used to mask a stalled refresh. The 33 ms refresh period is kept. The gcc24 installer additionally restores `SWcursor` true in `/etc/X11/xorg.conf.d` (the proven-live #22 configuration; hardware-cursor enablement is deferred to an isolated re-test, since gcc23 was also the first build to actually drive the cursor plane after `SWcursor=false`). Verify via build `#25`: panel lit at boot (fbcon text), `dex` rotates left, desktop live, cursor follows the finger, lag below #22. Rollback from a black-screen gcc23 system with ssh access: flash gcc24 (or `/root/boot-backup-gcc21.img` written by install23) via the same dd+readback-verify flow; the installer reboots only after full success.

Unbounded fence wait hang fix (built 2027-01-01, not yet flashed):

- `boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc25.img` — 7,487,488 B, SHA-256 `afb9481f5fe8b0f76dafd5338ebf661d580119a68f0ed3ed1d62851de36245fa`. Device-diagnosed on #25 (gcc24): the panel went black a few seconds after Xorg start and the session hung — `ps` showed Xorg in state `D` with `wchan=vc_kona_gem_free_object`, backlight read 0. Audit: no timed blanking exists in the kernel (no `consoleblank` in either cmdline, no timer in the KTD253 backlight driver; the only kernel display-off path is CRTC disable). The hang chain is userspace-triggered: `vc_kona_gem_free_object()` did an unbounded `dma_fence_wait()` on `bo->last_fence`, which signals from the ordered retire queue; retire blocks in `vc_khrn_wait()` whose pending-poll loop was bounded only by poll count (1000 rounds of up to 2 s RPCs), so under LXDE-startup submit flood the retire queue could stall fence signalling for a very long time and the Xorg main thread slept forever in D state inside GEM free (no commits -> black panel; backlight later dropped via session blanking). gcc25 bounds both waits at 3 s, matching the driver's other timeouts: (1) gem free uses `dma_fence_wait_timeout(..., 3000ms)` and proceeds with a ratelimited warning on timeout (seqno logged); (2) `vc_khrn_wait()`'s pending-poll loop also breaks on a 3 s wall-clock deadline. Everything else is gcc24. Verify via build `#26`: `dex` rotates left, desktop comes up and stays up (no black-after-seconds, Xorg never enters D state in gem free; `dmesg | grep "BO free"` should stay silent in normal operation).

Earlier `gpuallgcc5`-`gpuallgcc9` images render the desktop but wedge earlier or black-screen (gcc6/gcc9); do not use. The 1150 template image (SHA-256 `7817c839...cc5`) remains the assembly template and last-resort rollback base. Zig-built kernels do not boot on this device; only GCC-built zImages are usable.

