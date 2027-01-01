# Help needed: VideoCore KHST bulk channel permanently wedges in a custom vc_kona DRM driver

## Hardware / firmware

- Samsung GT-I9082 (Galaxy Grand Duos), BCM28155 SoC, VideoCore IV GPU (V3D 2.1: IDENT0 `0x02443356`, IDENT1 `0x00101411`, IDENT2 `0x00000101`).
- The GPU firmware running is the **stock Android VideoCore firmware, KHST interface v15**, loaded from the stock boot image. It cannot be changed; the host side talks to it over the VCHIQ bulk/RPC channel (KHST = Khronos Standard Test? the Broadcom `khrn` RPC protocol used by Mesa's VC4 stack on Raspberry Pi).
- On stock Android (kernel 3.x) there is **no KHST client in the kernel**: the KHST client lives in userspace, in `/system/lib/egl/libGLES_vc4.so`. The stock kernel only provides the vchiq transport.

## Software stack we built

- Mainline-based kernel **6.12.121** (GCC 14.4.1 cross), with a ported `vc_kona` DRM modesetting driver (based on the Raspberry Pi vc4/khrn stack) + Mesa 22.3.6 glamor on V3D, LXDE desktop, x11vnc.
- Direct rendering works: `glxinfo -B` → Broadcom VC4 V3D 2.1, `direct rendering: Yes`, `Accelerated: yes`. We explicitly reject software rendering; the GPU submit path is the problem, not the goal.
- The driver implements the KHST client in-kernel:
  - `vc_khrn_unmem_transmit_locked()`: uploads ("unmem") via a **blocking bulk transfer** (30 s timeout). It sets `khrn_last_bulk_id = deps_id` *before* blocking on the bulk, and the wire header's dep0 is the *previous* bulk id.
  - bin/render jobs are fire-and-forget RPC messages (no replies); `send_wire_locked()` builds a 140-byte header: dep0, dep1 (skipped if equal to dep0), up to 13 extra deps, deps_id (fast sequence from `khrn_deps_seq++` starting at 1), an "xp_dep0" field, request id, payload.
  - Job completion: the retire path calls `vc_khrn_wait(render_id)` which sends a WAIT op (32) with dep0 = `id | (1ULL<<63)`. It ignores the reply status. 8 exec slots; slot reuse waits for the previous job's `retired` completion (3 s).
  - Retire order is load-bearing (proven by two regressions): signal the BO fence **first** (BO frees wait on `bo->last_fence`), then WAIT for the render id.
  - vchiq transport fixes already in: bounded waits (10 s → 30 s), interruptible waits, unconditional spinlock detach on waiter reuse (fixed a double-complete that killed the vchiq slot), `VCHIQ_NUM_SERVICE_BULKS 16`.

## Symptom

After a variable number of submits (from **48** to **3174** depending on kernel iteration/workload), the firmware **never completes one specific unmem bulk transfer**. The host blocks 30 s → `-ETIMEDOUT` ("vchiq bulk transmit timed out (handle 4096, size 384)" → "khst unmem bulk transmit failed (-110)"). From then on every new submit fails instantly with `kh=-110, bin=0, ren=0`, Xorg is stuck in **D state** inside the kernel, the desktop and VNC freeze, and only a full reboot recovers. Presentation stops (`shows=` stops increasing, matching completed flips) while submit attempts keep coming.

Log excerpt from the latest wedge (submit-flood of a few hundred jobs, but note `submits=53`):

```
SUBMIT HIST DUMP: uptime_s=324 deps_seq=222 submits=53 wait_ok=47 wait_fail=0
  shows=22 polls=0 timeouts=5 v3d=1 lastbulk=221 lastbin=213 lastrender=214
hist seq=47 id=212 bin=213 ren=214 dseq=215 kh=0    front=288 back=544 tiles=8x13
hist seq=48 id=216 bin=0   ren=0   dseq=217 kh=-110 front=224 back=544 tiles=8x1
hist seq=49 id=217 bin=0   ren=0   dseq=218 kh=-110 front=416 ...
...
hist seq=53 id=221 bin=0   ren=0   dseq=222 kh=-110 front=384 ...
V3D KHST submit failed (-110, bcl=263 rcl=48 tiles=8x1)
khst xmit dep0=221 id=222 front=1088 back=1056
vchiq bulk transmit timed out (handle 4096, size 384)
khst unmem bulk transmit failed (-110, front=384 back=544)
```

And from an earlier VNC-flood wedge: seq 3174 `kh=-110`, next line `khst xmit dep0=12714 id=12715` never completes. Wedging jobs' parameters are identical to earlier *successful* jobs, so it is not one bad job; it looks like cumulative flow-control exhaustion or a firmware dep-queue stall.

## What we already tried (all ruled out)

1. **Stock-style dependency chains** (gcc10): bin depends on (upload, previous bulk); render depends on (bin, upload, previous bulk, plus deduped per-BO `last_render_id` merged into extra_deps, ≤13). This matches the stock `libGLES_vc4.so` RE (sender merges (lo,hi) dep pairs into 15 entries, bit62 = slow dep, bit63 = wait dep, max sequence wins). Short local use became fine, but the flood wedge remained (submit 3174).
2. **WAIT-status polling** (gcc11): poll the WAIT reply every 1 ms until `status==0`, up to ~1 s. Result: `polls=0` in the entire boot — the firmware always replies `status=0` immediately. Wedge unchanged (submit 48). **Conclusion: WAIT op32 always succeeding tells us nothing; the stall is in bulk completion, not job completion signalling.**
3. Retire-order variants: waiting *before* signalling the fence black-screens or freezes at submit ~9 (two regressions, reverted).
4. Bounded/interruptible vchiq waits and the waiter-reuse double-complete fix: necessary (Xorg used to hang in uninterruptible D on the first submits) but not sufficient.
5. `shows=` (flips/UMEM_ACQUIRE) leak theory: disproven — `shows` total matches completed flips; presentation stops early while submits flood.

## Stock client behaviour (from disassembling stock `libGLES_vc4.so`)

- bin (op26), render (op27), show (op31), release (op7): all fire-and-forget, no replies.
- `hw_common_wait` (op32): sends WAIT, **ignores the reply value, no polling** — same as our original code.
- `umem_wait_acquire` (op6): returns a **nonzero reply** — a real synchronous round-trip our driver does not use anywhere.
- `transfer_write`: uploads user memory (the unmem bulk equivalent) with dep merging (lo,hi) pairs.
- Stock flush caller: bin gets only the upload transfer dep; render gets only the bin transfer dep — no `last_bin`/`last_render` chain like ours (we added per-BO render deps in gcc10; that helped locally but not the wedge).

## Questions

1. In the stock client, after `transfer_write` queues an upload bulk, does anything wait for its completion (e.g. `umem_wait_acquire` op6) before dependent bin/render RPCs referencing that dep id are sent? Our driver sends bin/render immediately after queueing the async bulk (the bulk transfer itself is synchronous at the vchiq level, but firmware-side processing may lag). Could the firmware dep queue deadlock if dep0 of bulk N+1 references bulk N whose completion was never signalled back?
2. Is there a maximum number of outstanding KHST jobs/deps the firmware tracks, requiring the client to throttle (e.g. WAIT per job before submitting more, or WAIT every N jobs)? We submit with 8 exec slots in flight and only WAIT at retire/slot-reuse.
3. The wedged bulk is always the unmem upload with `dep0 = previous_bulk_id`. If that previous bulk *timed out at the host* (30 s) but the firmware later processed it, could the dep IDs desynchronise permanently? Should a host-side bulk timeout be treated as fatal-for-channel (stop submitting) rather than continuing?
4. Bulk handle reuse: we reuse the same vchiq bulk handle (4096) for all unmem transfers, serialised by a mutex. Does stock use multiple bulk handles / a pool (e.g. 16 service bulks) and submit uploads ahead of bin/render on *different* handles?
5. Our `send_wire_locked` assigns fast dep IDs from a per-boot sequence starting at 1, and slow IDs ORed with `0x4000000000000001`. Any chance the firmware's dep tracker overflows/wraps a smaller counter (e.g. 8-bit or 12-bit) and treats a wrapped/unseen dep as never-completing? The wedge IDs seen: 221 (gcc11), 12715 (gcc10), ~11672 (gcc8), ~4916 (gcc5) — no fixed cap.
6. Is there any required "sync" message (e.g. a periodic WAIT on the last bulk id, or waiting on the *upload* id rather than the render id at retire) that stock does implicitly via `umem_wait_acquire` after each submit, which we are missing?
7. Known issues: has anyone run the mainline vc4/KHRN stack against the old Android KHST v15 firmware on BCM28155/BCM2835-family parts? Any firmware-side flow-control bug or required quirk (e.g. never send render with >N extra deps, dep0 must be ≤ last completed - K)?

Any pointers to stock `khrn_client` sources, firmware dep-tracking behaviour, or flow-control requirements would be greatly appreciated. We can provide full kernel logs (ring-buffer submit history with ids/deps per job) for the wedging sequence.
