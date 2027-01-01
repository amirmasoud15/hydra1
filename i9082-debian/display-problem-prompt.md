# Help needed: vc_kona DRM display-path issues (rotation, R/B swap, icon damage) on BCM28155

## Context / current state (what already works)

- Samsung GT-I9082 (BCM28155, VideoCore IV "V3D 2.1", stock Android KHST v15 firmware), custom kernel 6.12.121 (GCC 14.4.1), a `vc_kona` DRM modesetting driver based on the Raspberry Pi vc4/khrn stack, Mesa 22.3.6 glamor, LXDE on Xorg (modesetting), x11vnc.
- GPU stability is **solved**: direct rendering works, a full glmark2 run completes (Score 189, texture scenes 136-146 FPS), 258k+ submits without the old bulk-channel wedge (fixed by making the vchiq bulk-waiter wait non-interruptible so a signal can't return -EAGAIN mid-bulk and desync the firmware stream).
- Panel: DSI, native **480x800 portrait**. The desktop is rendered in portrait; the user wants a **landscape 800x480** desktop (phone held sideways).
- Display path: the driver commits planes by building WFC scenes/elements and sending KHST "task show" requests (`vc_khrn_task_show(stream, khrn_fmt, w, h, ...)`), one cached WFC stream per BO (`bo->wfc_stream`), plus a per-BO cached umem handle. `scene.rotation` is hardcoded to `WFC_ROTATION_0` (0x7081; 90=0x7082, 180=0x7083, 270=0x7084). Plane rotation property **is** exposed (`drm_plane_create_rotation_property`) and `vc_kona_flush_wfc()` maps `drm_rotation_simplify(ps->rotation)` to element rotation 90/180/270/0 and swaps src/dst dims for 90/270 (`rot_90_270`).
- Reported format list for the primary plane starts with `DRM_FORMAT_XBGR8888`, then `DRM_FORMAT_XRGB8888` (flush logs show `mod=0x0`, i.e. linear).
- Format mapping to KHST (`vc_drm_fmt_to_khrn`): `DRM_FORMAT_XBGR8888 -> KHRN_FMT_XBGR_8888_RSO (0x00008428)`, `DRM_FORMAT_XRGB8888 -> KHRN_FMT_XRGB_8888_RSO (0x0000e428)`, ABGR->0x9428, ARGB->0xf428.
- No hardware cursor plane; the cursor is a software sprite rendered into the framebuffer by Xorg/modesetting.
- Touch: Cypress cyttsp4_mt, evdev `ABS_MT_POSITION_X 0..479`, `ABS_MT_POSITION_Y 0..799` (matches portrait panel), read by Xorg's input driver.

## Remaining symptoms

1. **Cursor reversed**: the mouse pointer appears reversed (arrow orientation and/or movement direction feel inverted relative to how the user holds the phone, which is landscape).
2. **Wrong orientation/dimensions**: the desktop renders portrait 480x800; the user wants landscape 800x480.
3. **Icon hover colour sticks**: when the pointer hovers a desktop icon and then leaves, the icon's colour stays changed/wrong instead of repainting to its normal state (a damage/repaint bug confined to the desktop/root window area, visible after the hover region is restored).
4. **Red/blue swapped on the desktop**: LXDE desktop colours have R and B exchanged. (To be confirmed whether GL clients such as glmark2 are affected the same way or only the 2D desktop.)

## Diagnostics already written (results pending)

A test script (`display-test.sh`, needs xrandr/xsetroot/xrefresh/xwd/python3, run under dex) is about to be executed on-device. It:
- fills the root window with solid red/green/blue/white/black (xsetroot), screenshots each (xwd) and parses the centre pixel from the screenshot, so "screenshot says #ff0000 but panel looks blue" pinpoints whether the swap is in the X pixmap or in the WFC scanout format;
- runs `xrandr --rotate right`, screenshots, and captures raw touch coordinates while the user drags left->right then bottom->top, to measure cursor/touch mapping under rotation;
- screenshots before hover, after hover-leave, and after `xrefresh -root`, and counts differing pixels between the shots (quantifies the icon repaint failure).

## Questions

1. **Rotation**: with this driver (plane rotation property + element rotation in `vc_kona_flush_wfc`, `scene.rotation` fixed 0), should `xrandr --rotate right` produce a correct 800x480 landscape scanout from the 480x800 framebuffer, or is rotation expected at scene level / must the connector mode itself be 800x480? Is there anything in the WFC element setup (src/dst rects, pitch, `rot_90_270` handling) that breaks at 90 degrees — e.g. detile shadow, stride, or the `tiled` path?
2. **Cursor**: since the cursor is a software sprite in the framebuffer, rotating via plane rotation should rotate the sprite with the image. If the arrow still appears reversed after rotation, what else flips it (cursor pixmap orientation in modesetting vs. WFC element rotation direction, CW vs CCW convention mismatch between DRM `DRM_ROTATE_RIGHT` and `WFC_ROTATION_90`)?
3. **Touch transform**: for cyttsp4 raw axes (X:0..479, Y:0..799 portrait) driving an 800x480 landscape framebuffer, what is the correct transformation matrix (per direction: rotate right = 90° CW) for xf86-input-evdev/libinput (`TransformationMatrix`), and how do the inverted/flipped variants map? We can measure cursor direction empirically after rotation and then set the matrix.
4. **R/B swap**: is the Broadcom KHST format naming inverted relative to DRM fourcc memory layout — i.e. should `DRM_FORMAT_XBGR8888` map to `KHRN_FMT_XRGB_8888_RSO` and vice versa? Or is the cleaner fix to drop/reorder `DRM_FORMAT_XBGR8888` in the driver's format list so Xorg picks the other format? How does Mesa's vc4 driver map these formats for `vc_khrn_task_show`, and does the stock Android firmware expect XBGR or XRGB in the show request for a modesetting primary?
5. **Icon hover damage**: after hover-leave, the restored icon region shows wrong colours. With a linear primary (mod=0) and glamor damage tracking, what could cause only the restored region to be wrong — e.g. the shadow/detile copy using a stale damage rect, a pitch/stride mismatch in the dirty-region copy, or the cached per-BO WFC stream/umem handle serving a stale source? Would `xrefresh -root` (full repaint) fixing it confirm a damage-rect bug vs a format bug?
6. Order of operations: should we fix R/B and rotation in the kernel driver (`vc_kona`), or are there pure Xorg config fixes (`xrandr --rotate`, `Option "Rotation"`/transform matrix, visual/format selection) that achieve the same without a rebuild?

We can share full dmesg (`flush_wfc commit/plane ... mod=... tiled=... stream=...` lines — note these are `dev_info_ratelimited`, so they may be sparse), the modified `vc_kona_drm.c`, and the diagnostic script/outputs on request.
