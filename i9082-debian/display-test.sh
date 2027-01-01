#!/bin/sh
# display-test.sh - GT-I9082 display path diagnostic.
#
# Run as root on the phone with dex UP, e.g.:
#   ./display-test.sh          # full sequence (about 1 minute)
#   ./display-test.sh snap     # only collect current state
#   ./display-test.sh colors   # only color-swap test
#   ./display-test.sh rotate   # only rotation + touch direction test
#   ./display-test.sh icons    # only hover/icon repaint test
#
# It drives xrandr/xsetroot/xrefresh, saves XWD screenshots per phase,
# parses the screenshot center pixel (what X *thinks* it displayed),
# captures raw touch coordinates during the rotation test, and counts
# changed pixels across an xrefresh (icon damage/repaint detection).
# Comparing "screenshot says red" vs "panel shows blue" localizes the
# R/B swap to either the X pixmap or the WFC scanout format mapping.
#
# Needs: xrandr, xsetroot, xrefresh, xwd (x11-xserver-utils, x11-apps),
# python3. Missing tools are logged, not fatal.

set -u

PHASE=${1:-all}
TS=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf manual)
OUT=${OUT:-/root/display-test-${TS}-${PHASE}}
SUMMARY="$OUT/summary.txt"
mkdir -p "$OUT" || exit 1

log() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
have() { command -v "$1" >/dev/null 2>&1; }

export DISPLAY=${DISPLAY:-:0}
[ -z "${XAUTHORITY:-}" ] && [ -f /root/.Xauthority ] && XAUTHORITY=/root/.Xauthority
[ -n "${XAUTHORITY:-}" ] && export XAUTHORITY

say() {
    # $1=seconds $2=message : print countdown instructions to terminal
    printf '\n>>> %s (%ss)\n' "$2" "$1"
    sleep "$1"
}

xwd_center() {
    # $1=xwd file : print center pixel as #RRGGBB from the XWD image
    have python3 || { printf 'nopython3'; return; }
    python3 - "$1" <<'PYEOF' 2>/dev/null || printf 'parse-error'
import struct, sys
try:
    d = open(sys.argv[1], 'rb').read()
    fields = struct.unpack_from('<25I', d, 0)
    (hdr_size, _ver, _fmt, depth, w, h, _xoff, _bo, _unit, _bito,
     _pad, bpp, bpl, _vc, rmask, gmask, bmask, _rgb, _cme, ncolors,
     _ww, _wh, _wx, _wy, _wb) = fields
    if hdr_size < 100 or hdr_size > len(d):
        raise ValueError("bad header size")
    off = hdr_size + ncolors * 12  # color table entries follow header
    cx, cy = w // 2, h // 2
    bppb = bpp // 8
    if bppb == 0 or bpl == 0:
        raise ValueError("bad geometry")
    pos = off + cy * bpl + cx * bppb
    px = int.from_bytes(d[pos:pos + bppb], 'little')
    def chan(mask):
        if not mask:
            return 0
        shift = (mask & -mask).bit_length() - 1
        bits = bin(mask).count('1')
        v = (px & mask) >> shift
        return (v * 255) // ((1 << bits) - 1)
    print("#%02x%02x%02x" % (chan(rmask), chan(gmask), chan(bmask)))
except Exception:
    print("parse-error")
PYEOF
}

xwd_diff_pct() {
    # $1=xwdA $2=xwdB : print % of pixels differing (5px step sample)
    have python3 || { printf 'nopython3'; return; }
    python3 - "$1" "$2" <<'PYEOF' 2>/dev/null || printf 'parse-error'
import struct, sys
def load(p):
    d = open(p, 'rb').read()
    f = struct.unpack_from('<25I', d, 0)
    hdr, _v, _fmt, _dep, w, h, _x, _bo, _u, _bito, _pad, bpp, bpl, _vc, _r, _g, _b, _rgb, _c, nc = f[:20]
    off = hdr + nc * 12
    return d, off, w, h, max(bpp // 8, 1), bpl
try:
    d1, o1, w, h, b1, l1 = load(sys.argv[1])
    d2, o2, w2, h2, b2, l2 = load(sys.argv[2])
    if (w, h) != (w2, h2):
        print("size-mismatch"); sys.exit(0)
    diff = tot = 0
    for y in range(0, h, 5):
        for x in range(0, w, 5):
            p1 = d1[o1 + y * l1 + x * b1:o1 + y * l1 + x * b1 + b1]
            p2 = d2[o2 + y * l2 + x * b2:o2 + y * l2 + x * b2 + b2]
            tot += 1
            if p1 != p2:
                diff += 1
    print("%.2f" % (100.0 * diff / tot) if tot else "0")
except Exception:
    print("parse-error")
PYEOF
}

shoot() {
    # $1=tag : xwd screenshot to $OUT/xwd-$1.xwd, log center pixel
    f="$OUT/xwd-$1.xwd"
    if have xwd; then
        xwd -root -silent -out "$f" >/dev/null 2>&1 || true
        if [ -s "$f" ]; then
            log "shot $1: center=$(xwd_center "$f") file=$f"
            return
        fi
    fi
    log "shot $1: FAILED (xwd missing or error)"
}

touch_capture() {
    # $1=secs : raw evdev capture of cyttsp4_mt, prints axis summary
    have python3 || { log "touch: no python3"; return; }
    dev=/dev/input/event3
    [ -e "$dev" ] || dev=$(grep -l cyttsp /sys/class/input/event*/device/name 2>/dev/null | head -1 | sed 's|/sys/class/input/||;s|/device/name||' | sed 's|^|/dev/input/|')
    [ -e "$dev" ] || { log "touch: no evdev node found"; return; }
    python3 - "$dev" "$1" <<'PYEOF' 2>/dev/null
import os, select, struct, sys, time
dev, secs = sys.argv[1], float(sys.argv[2])
fmt, size = "<llHHi", struct.calcsize("<llHHi")
if size != 16:
    fmt, size = "<qqHHi", struct.calcsize("<qqHHi")
fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)
deadline = time.time() + secs
buf = b""
xs, ys, btn = [], [], 0
while time.time() < deadline:
    left = deadline - time.time()
    if left <= 0: break
    r, _, _ = select.select([fd], [], [], min(left, 0.5))
    if not r: continue
    try: chunk = os.read(fd, 65536)
    except BlockingIOError: continue
    if not chunk: break
    buf += chunk
    while len(buf) >= size:
        _s, _u, t, c, v = struct.unpack_from(fmt, buf, 0)
        buf = buf[size:]
        if t == 3 and c in (53, 0): xs.append(v)
        elif t == 3 and c in (54, 1): ys.append(v)
        elif t == 1 and c == 330 and v == 1: btn += 1
os.close(fd)
def rng(a):
    return "n=%d %d..%d first=%s last=%s" % (len(a), min(a), max(a), a[0], a[-1]) if a else "none"
print("TOUCHCAP dev=%s btn_down=%d X[%s] Y[%s]" % (dev, btn, rng(xs), rng(ys)))
PYEOF
}

collect_snap() {
    log "== uname == $(uname -a 2>/dev/null)"
    if have xrandr; then
        xrandr > "$OUT/xrandr.txt" 2>&1 || true
        log "== xrandr == $(head -n 20 "$OUT/xrandr.txt" | tr '\n' ' ')"
    else
        log "== xrandr MISSING =="
    fi
    if have xdpyinfo; then
        xdpyinfo > "$OUT/xdpyinfo.txt" 2>&1 || true
        log "== xdpyinfo == $(grep -E 'dimensions|depth|visual|red mask|green mask|blue mask' "$OUT/xdpyinfo.txt" 2>/dev/null | head -8 | tr '\n' ' ')"
    fi
    : > "$OUT/backlight.txt"
    for b in /sys/class/backlight/*; do
        [ -d "$b" ] || continue
        printf '%s brightness=' "$b" >> "$OUT/backlight.txt"; cat "$b/brightness" 2>/dev/null >> "$OUT/backlight.txt"
        printf ' max=' >> "$OUT/backlight.txt"; cat "$b/max_brightness" 2>/dev/null >> "$OUT/backlight.txt"
    done
    log "backlight: $(tr '\n' ' ' < "$OUT/backlight.txt")"
    if have dmesg; then
        dmesg 2>/dev/null | grep -E "flush_wfc|retire wait|vblank event" | tail -10 > "$OUT/dmesg-flush.txt" 2>&1 || true
    fi
}

OUT_NAME=""
if have xrandr; then
    OUT_NAME=$(xrandr 2>/dev/null | awk '/ connected/{print $1; exit}')
fi

log "display-test phase=$PHASE out=$OUT output=${OUT_NAME:-unknown}"
log "tools: xrandr=$(command -v xrandr 2>/dev/null || echo missing) xsetroot=$(command -v xsetroot 2>/dev/null || echo missing) xrefresh=$(command -v xrefresh 2>/dev/null || echo missing) xwd=$(command -v xwd 2>/dev/null || echo missing) python3=$(command -v python3 2>/dev/null || echo missing)"
collect_snap

if [ "$PHASE" = all ] || [ "$PHASE" = colors ]; then
    log "== COLORS: panel color vs screenshot center =="
    for c in red green blue white black; do
        if have xsetroot; then xsetroot -solid "$c" >/dev/null 2>&1 || true; fi
        say 4 "LOOK AT PANEL: solid $c now. Is the panel really $c?"
        shoot "color-$c"
    done
    if have xrefresh; then xrefresh -root >/dev/null 2>&1 || true; fi
fi

if [ "$PHASE" = all ] || [ "$PHASE" = rotate ]; then
    log "== ROTATE right: landscape + cursor direction + touch axes =="
    if have xrandr && [ -n "$OUT_NAME" ]; then
        xrandr --output "$OUT_NAME" --rotate right >/dev/null 2>&1 || log "rotate right FAILED"
        say 3 "LOOK: is image landscape now? Is cursor arrow pointing correctly?"
        shoot "rotated-right"
        printf '>>> Now drag finger LEFT->RIGHT across the screen, then BOTTOM->TOP, slowly.\n'
        touch_capture 15 | tee -a "$SUMMARY"
        say 2 "LOOK: when you drag right, does cursor go right? Drag up: cursor up?"
        xrandr --output "$OUT_NAME" --rotate normal >/dev/null 2>&1 || true
        sleep 1
        if have xrefresh; then xrefresh -root >/dev/null 2>&1 || true; fi
        shoot "back-to-normal"
    else
        log "rotate SKIPPED (no xrandr/output)"
    fi
fi

if [ "$PHASE" = all ] || [ "$PHASE" = icons ]; then
    log "== ICONS: hover color-change and xrefresh repair =="
    if have xwd; then
        shoot "icons-before"
        say 12 "HOVER a desktop icon for 3s, then move cursor AWAY and watch its color."
        shoot "icons-after-hover"
        if have xrefresh; then xrefresh -root >/dev/null 2>&1 || true; fi
        sleep 1
        shoot "icons-after-xrefresh"
        log "icon pixel-diff hover-vs-before: $(xwd_diff_pct "$OUT/xwd-icons-before.xwd" "$OUT/xwd-icons-after-hover.xwd")%"
        log "icon pixel-diff xrefresh-vs-hover: $(xwd_diff_pct "$OUT/xwd-icons-after-hover.xwd" "$OUT/xwd-icons-after-xrefresh.xwd")%"
        log "NOTE: script cannot judge icon color by eye - report what YOU saw happen to the icon."
    else
        log "icons SKIPPED (no xwd)"
    fi
fi

collect_snap
log "out_dir=$OUT"
log "Send summary.txt plus your answers: panel colors match screenshots? landscape ok? cursor direction? touch direction? icon color before/after hover and after xrefresh?"
