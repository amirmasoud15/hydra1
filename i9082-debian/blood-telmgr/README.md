# telmgr (Blood port)

A line-by-line Blood port of [`../telmgr.c`](../telmgr.c) - the read-only
SIM query tool (Milestone 1) that talks Broadcom CAPI2 RPC over
`/dev/bcm_irpc` on the GT-I9082.

| File | What it is |
|---|---|
| `main.blood` | The whole program: CLI, XDR build/decode, ioctl transport, queries, report |
| `telmgr_sys.c` | 40-line C shim for the two ioctls that embed a user pointer (`READ_BUFFER`, `TX_BUFFER`); Blood std has no buffer-address operation |
| `package.blood` | Blood package manifest with the FFI symbol list |

## Status: source-complete, not compile-verified, and not runnable on the phone

- **Written against Blood v0.0.28** (the pre-alpha snapshot current when
  this was written, Dec 2026) from the official skill file and examples
  in `anomalyco/blood`. The compiler could not be run in the sandbox
  that produced this file: release downloads are served from
  `release-assets.githubusercontent.com`, which the sandbox proxy
  blocks. Expect small fixes on first compile (exact `needs` sets,
  `eprintln` failure surface, `u64.to_u32()` conversions).
- **It cannot run on the GT-I9082.** Blood's supported targets are
  64-bit only (`x86_64`/`aarch64` Linux, macOS, Windows, Wasm,
  `android-arm64`); there is no 32-bit ARM (armv7/armhf) target, and
  the phone is a 32-bit Cortex-A9. The C binary in `../telmgr` remains
  the one to run on the phone.
- The ioctl numbers and struct layouts are hard-coded as the phone's
  32-bit ABI, so the logic is a faithful port; on a 64-bit host the
  embedded buffer pointers are truncated to 32 bits by the shim,
  which only matches a 32-bit kernel.

## Build (x86-64 or arm64 Linux host with Clang 16+)

```
curl -fsSL https://blood-lang.org/install.sh | sh
export PATH="$HOME/.blood/bin:$PATH"
cd i9082-debian/blood-telmgr
blood check
blood build . -o telmgr-blood
./telmgr-blood --dry-run   # prints the same request bytes as ../telmgr --dry-run
```

Behaviour matches `telmgr.c`: read-only queries (SIM_PRESENT,
SIM_PIN_REQUIRED, SIM_PIN_STATUS, SIM_ICCID, SIM_IMSI), no PIN is ever
sent, and every send is preceded by the same write-into-mmap /
read-back verification. Timestamps use the monotonic clock; the report
goes to stderr together with the logs.
