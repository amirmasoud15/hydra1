# Help needed: black panel right after adding a kernel R/B swap-copy for scanout (GT-I9082, Linux 6.12, BCM28155 VC4)

## TL;DR

Samsung GT-I9082 (BCM28155, VideoCore IV) running a custom Linux 6.12.121 kernel + Debian 12 armhf, LXDE via Xorg modesetting on a custom DRM driver (`vc_kona_drm.c`) that speaks the KHST/KHRN protocol (v15) to the stock VideoCore firmware over VCHIQ. GPU works and is wedge-stable since build gcc12. The remaining display bug was an R/B channel swap on the phone panel only (VNC always correct). Three experiments changing the firmware image-format sent in `KHRN_REQ_TASK_SHOW` all failed — the firmware scanout stream reads byte0 as R no matter what format value we send. So gcc18 instead R/B-swaps XRGB8888/ARGB8888 scanout BOs into a shadow buffer in-kernel before `task_show`. On gcc18 (build #19) the panel is now completely black while Xorg and x11vnc keep running and dmesg shows the new swap path executed successfully once. Need help deciding: plain backlight=0/DPMS, or did the swap-copy break scanout?

## Hardware / firmware

- Samsung GT-I9082 (Galaxy Grand Duos, "capri"), BCM28155 SoC, VideoCore IV GPU (V3D 2.1), panel 480x800.
- GPU firmware is the **stock Android VideoCore firmware, KHST interface v15**. It cannot be changed. On stock Android there is no KHST client in the kernel; ours is re-implemented in-kernel from RE of `libGLES_vc4.so`.
- Software rendering is explicitly rejected by the owner; GPU direct rendering only (`glxinfo -B`: Broadcom VC4 V3D 2.1, direct rendering Yes).

## Display path (ours)

DRM atomic planes → `vc_kona_flush_wfc()` (under `wfc_mutex`) → per-BO WFCI streams → `vc_khrn_task_show(stream, khrn_fmt, w, h, pitch, umem_hdl, offset)` → WFC scene commit sent to firmware (`vc_wfc_commit_scene`). A legacy mailbox-FBUF double-buffer path exists as fallback but is disabled when WFC init succeeds (our case; `fb_ready=false`).

`task_show` payload (32 bytes): `{u32 stream; u32 format; u16 width; u16 height; u32 stride; u32 umem_hdl; u32 offset; u32 flags0; u32 flags1}` with `flags1=1`, `flags0` = invert-Y module param (0).

V3D-tiled scanout BOs already had a "detile shadow" path: CPU-detile into a coherent shadow (`detile_shadow[z]` in `vc_kona_drm.c`), `vc_khrn_umem_wrap()` the DMA address, `task_show` the shadow. gcc18 reuses the same per-plane shadow for the new linear swap-copy.

## Proven facts (please do not re-litigate)

1. **gcc12 is device-proven stable** for the KHST wedge: full glmark2 run, Score 189, no wedge. (Root cause there was an interruptible vchiq bulk wait returning `-EAGAIN` mid-bulk; fixed by a non-interruptible completion wait in `vchiq_core.c`. Do not reintroduce interruptible waits in the bulk path.)
2. Xorg primary FB fourcc is **XRGB8888 (`XR24`)**, 480x800, pitch 1920, LINEAR (dmesg `fb_create ok fmt=XR24 ... mod=0x0 pitch=1920`). Its bytes for red are `[00 00 FF 00]` i.e. `[B,G,R,X]`.
3. VNC always showed correct colors; the phone panel showed red as blue. → BO data is honest; the swap is purely the firmware's scanout interpretation.
4. Raw `/dev/fb0` test proved khrn fmt `0x0000e428` reads **byte0 as R** (bytes `FF 00 00 00` → red on panel) in the fbcon path on build #14.
5. XR24 shown with khrn `0x0000e428` (gcc15/#16), `0x00008428` (gcc16/#17), `0x0000f428` (gcc17/#18): panel blue every time, VNC red. → Firmware scanout stream ignores channel order from the task_show fmt (always byte0=R). Mapping-only fixes are exhausted. (Values copied from stock gralloc/`libGLES_vc4.so`: `KHRN_FMT_XBGR_8888_RSO=0x8428`, `XRGB=0xe428`, `ABGR=0x9428`, `ARGB=0xf428`, `RGB565=0x1a418`; in `libGLES_vc4.so`, `GL_BGRA_EXT→0x8428`, `GL_BGRA→0xb428`.)
6. fbcon colors are correct via **colorfix6**: `drm_format_from_depth(24)` returns XBGR8888 (bytes `[R,G,B,X]`) plus swapped fbdev var red/blue offsets in `drm_fb_helper.c`. Cursor FB is XBGR8888 16x16 and looks right. Neither goes through the swap path.
7. Rotation / touch direction are already fixed in userspace (xrandr rotate + touch transform) and are not part of this problem.

## The gcc18 change (main suspect)

In `vc_kona_flush_wfc()` (`drivers/gpu/drm/broadcom/vc_kona_drm.c`):

- After `vc_drm_fmt_to_khrn()`, compute `swap_rb` for `DRM_FORMAT_XRGB8888`/`ARGB8888` and `show_fmt` = `0x0000e428` (XR24) / `0x0000f428` (ARGB) — the proven byte0=R values.
- **Tiled path:** after the existing `vc_kona_detile_copy()` into the shadow, swap R/B in-place over the shadow (u32 loop: keep `0xff00ff00`, swap bits 16-23 ↔ 0-7), then `task_show(..., show_fmt, ...)`.
- **Linear path (new block, when `!use_shadow && swap_rb`):** lazily `dma_alloc_coherent()` the per-plane shadow (reuse `detile_shadow[z]`, grow-only, never freed); cache-sync the BO for CPU exactly like the detile path (`dma_sync_single_for_cpu` + `dmac_flush_range` on `gem->vaddr+offsets[0]` for `src_avail` bytes — comment in code: "V3D writes bypass L1, our coherent mapping may hold stale lines"); copy row-by-row honoring `fb->pitches[0]`, swapping byte0↔byte2 per pixel; flush shadow (`dmac_flush_range` + `dma_sync_single_for_device`); `vc_khrn_umem_acquire()`; `task_show(stream, show_fmt, w, h, width*4, shadow_umem, 0)`; set `use_shadow` so the direct `task_show` is skipped; update `bo->wfc_shown_*` with `show_fmt`. Full frame copied on **every** commit (the cached shown-* skip was already removed in gcc13 because it caused icon-hover damage; commits are flip-rate).
- XBGR8888/ABGR8888/RGB565 unchanged (direct `task_show`).

## Current symptom on gcc18 / build #19

Device booted build **#19**. From the root shell on the phone:

```
$ uname -a
Linux i9082-debian 6.12.121-i9082-zhaf-ge369d2554802-dirty #19 SMP PREEMPT Fri Jan  1 13:30:56 UTC 2027 armv7l GNU/Linux

$ pgrep -a Xorg; pgrep -a x11vnc
537 /usr/lib/xorg/Xorg :0 vt1 -keeptty -auth /tmp/serverauth.MVXGa6G0Zj
631 x11vnc -display :0 -auth /root/.Xauthority -noshm -forever -shared -rfbport 5900 -nopw -bg -cursor -ncache 10 -o /tmp/x11vnc.log

$ cat /sys/class/backlight/*/brightness
0

$ dmesg | grep -E "rswap|showfmt|fb_create|WARNING|BUG" | tail -30
[    0.588378] vc-kona-drm: fb_create ok fmt=XB24 480x800 mod=0x0 pitch=1920
[    0.589141] vc-kona-drm: showfmt fmt=XB24 khrn=0xe428 480x800 pitch=1920 mod=0x0
[    0.599304] WARNING: CPU: 1 PID: 42 at drivers/gpu/drm/drm_vblank.c:1247 drm_vblank_put+0x160/0x16c
[   21.901367] vc-kona-drm: fb_create ok fmt=XB24 16x16 mod=0x0 pitch=64
[   24.562561] vc-kona-drm: fb_create ok fmt=XR24 480x800 mod=0x0 pitch=1920
[   24.681884] vc-kona-drm: rswap show: fmt=XR24 khrn=0xe428 umem=0xc0000006 480x800 pitch=1920
```

Panel is completely black. No BUG/oops in the tail. Xorg and x11vnc alive. The `rswap show` line is `dev_info_once`, so it proves the first swapped `task_show` returned success; it does not tell us commit rate or later errors.

Note: `brightness=0` has been seen before on this device as a DPMS-blank symptom that mimics a freeze (stale frame, backlight 0; `dex stop; dex` recovered it then). The `dex` launcher already runs `xset s off -dpms` at start, but its failure is swallowed (`|| true`) and X auth paths differ (`/root/.Xauthority` vs startx's `/tmp/serverauth.*`), so DPMS-off may silently not have applied.

## Already advised, result pending

Raise backlight to max and force DPMS on, then test colors:

```sh
export DISPLAY=:0 XAUTHORITY=/tmp/serverauth.MVXGa6G0Zj
for d in /sys/class/backlight/*; do echo $(cat $d/max_brightness) > $d/brightness; done
xset s off -dpms; xset dpms force on
pkill pcmanfm; sleep 1
xsetroot -solid red    # phone panel red or blue? VNC as control
```

We have **not yet received** the result of this test.

## Questions

1. If brightness=max + DPMS force-on does **not** restore the panel while VNC shows a live desktop, what in the gcc18 swap path is most likely wrong? Please rank these and suggest the single most discriminating next test:
   a. Shadow content is zeros/stale due to cache coherence (V3D writes bypass L1; our flush pattern is copied from the detile path — sufficient for a CPU-written modesetting BO whose GEM mapping may be write-combine/aliasing differently?).
   b. Stream binding: WFCI streams are per-BO — does the first `task_show` bind umem/format in firmware so that pointing the same stream at a different umem (shadow) is ignored until stream recreation? (The detile path does same-stream shadow shows, but was it ever actually exercised with this Debian/Mesa combo?)
   c. `vc_khrn_umem_wrap()` of the coherent DMA address: any alignment/block-size rounding (cf. `VC_KHRN_FIX_BLOCK_SIZE 0x208`, FMEM pool) that could make firmware read zeros from our shadow while BO umems work?
   d. Timing: copying 1.5 MB under `wfc_mutex` every commit delays scene commits/vblank events (pending-event timer) enough to blank the panel or stall presentation?
2. Is sysfs `brightness==0` driven by DPMS via this DRM driver, or does the panel driver default to 0 at boot until something raises it? Where is the correct place to raise it (driver connector DPMS hook, `dex`, udev) so a modeset cannot leave it 0?
3. Cheapest on-device discriminators without rebuild: brightness test above; is the VNC framebuffer black or a live desktop? `dmesg | grep -E "flush_wfc|commit" | tail` commit rate after boot; A/B flash gcc17 (panel visible, blue) vs gcc18 to isolate swap-copy vs backlight.
4. If swap-copy is fragile here, what is a correct-by-construction alternative? E.g. force modesetting to scan out XBGR8888 (visual masks / DDX format choice), remap in `vc_kona_fb_create` + copy on dirty-fb, a firmware element-level format field we might be missing (our `wfc_element` has no format field — format only comes from `task_show`), or patching Mesa's format selection.
5. Any known BCM28155/KHRN `TASK_SHOW` quirks: must a stream be recreated when its umem changes? Does `flags1` contain a "linear/shadow source" bit? Does the firmware cache the first format/umem per stream?

## Artifacts

- Repo branch (all code, patch, flash log): https://github.com/amirmasoud15/hydra1/tree/arena/e1732665-hydra1
- Combined kernel patch (6 files): `i9082-debian/vc-kona-gpu-modesetting-bulkfix.patch`
- Build/flash history: `i9082-debian/FLASH_INSTRUCTIONS.md`
- Boot images (pattern `https://raw.githubusercontent.com/amirmasoud15/hydra1/arena/e1732665-hydra1/i9082-debian/boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgccNN.img`):
  - gcc12 known-good rollback — SHA-256 `1f0fa86fd9623dc193e278220d95fc8a1fce57a8f5f89886f1649dfebfcfddd6`
  - gcc17 (panel visible, still blue) — SHA-256 `a162188799bb66008df9d10cb66c9f7d243df2b2c1569c8777e370fac3bcd4a7`
  - gcc18 (black panel) — SHA-256 `2ca8b33b5a315805ec10155109a4cf9f31cca6884ae63ce33320fa319babd958`

## Constraints / preferences

- GPU rendering only; software rendering rejected.
- Stock firmware must stay; changes are kernel-side (or `dex` userspace).
- Owner can run shell commands or flash one boot image per round — please propose the cheapest decisive test first, and say exactly which log lines to collect.
