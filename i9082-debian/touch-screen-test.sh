#!/bin/sh
# touch-screen-test.sh - GT-I9082 touch/display interference diagnostic.
#
# Run as root on the phone, once per phase, e.g.:
#   ./touch-screen-test.sh 20 console-backlight-max
#   ./touch-screen-test.sh 20 dex-local
#   ./touch-screen-test.sh 20 dex-vnc
#
# During each capture window, touch the corners/center/edges slowly.
# Compare summary.txt between phases: ghost touches, missing/corrupt
# coordinates, or huge event-rate changes point at display/touch coupling.
#
# Env overrides:
#   DEVICE=/dev/input/eventX
#   METHOD=auto|evtest|python|libinput|x11
#   OUT=/root/some-dir
# Missing tools are recorded in the output, not fatal.
# The python fallback reads the raw evdev node (no evtest needed) and
# writes evtest.txt in evtest-like text format, so summaries are identical.

set -u

SECS=${1:-20}
PHASE=${2:-phase1}
METHOD=${METHOD:-auto}
DEVICE=${DEVICE:-}
TS=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf manual)
OUT=${OUT:-/root/touch-test-${TS}-${PHASE}}
SUMMARY="$OUT/summary.txt"

mkdir -p "$OUT" || exit 1

log() {
    printf '%s\n' "$*" | tee -a "$SUMMARY"
}

have() {
    command -v "$1" >/dev/null 2>&1
}

count_pat() {
    # $1=file $2=extended regex; prints count (0 when no match/file)
    if [ -f "$1" ]; then
        grep -E -c "$2" "$1" 2>/dev/null || true
    else
        printf '0\n'
    fi
}

evtest_range() {
    # $1=evtest file $2=code name (ABS_X, ABS_MT_POSITION_X, ...)
    if [ ! -f "$1" ]; then
        printf -- '-'
        return
    fi
    awk -v code="$2" '
        index($0, code) {
            v = ""
            for (i = 1; i <= NF; i++)
                if ($i == "value") v = $(i + 1)
            if (v != "") {
                if (n == 0 || v < min) min = v
                if (n == 0 || v > max) max = v
                n++
            }
        }
        END {
            if (n) printf "%d..%d (n=%d)", min, max, n
            else printf "%s", "-"
        }' "$1"
}

evtest_btn() {
    # $1=evtest file $2=value (0 or 1) for BTN_TOUCH
    if [ ! -f "$1" ]; then
        printf '0'
        return
    fi
    awk -v want="$2" '
        index($0, "BTN_TOUCH") {
            v = ""
            for (i = 1; i <= NF; i++)
                if ($i == "value") v = $(i + 1)
            if (v == want) n++
        }
        END { printf "%d", n }' "$1"
}

collect_static() {
    {
        printf 'date: '; date -Is 2>/dev/null || date
        printf 'phase: %s\nsecs: %s\nmethod: %s\nout: %s\n\n' "$PHASE" "$SECS" "$METHOD" "$OUT"
        printf '== uname ==\n'; uname -a 2>/dev/null
        printf '\n== cmdline ==\n'; cat /proc/cmdline 2>/dev/null
        printf '\n'
    } >> "$SUMMARY" 2>&1

    uname -a > "$OUT/uname.txt" 2>&1 || true
    cat /proc/cmdline > "$OUT/cmdline.txt" 2>/dev/null || true
    cat /proc/bus/input/devices > "$OUT/input-devices.txt" 2>/dev/null || true

    : > "$OUT/devices.txt"
    for d in /sys/class/input/event[0-9]*; do
        [ -d "$d/device" ] || continue
        ev=${d##*/}
        {
            printf '%s  node=/dev/input/%s\n' "$ev" "$ev"
            printf '  name: '; cat "$d/device/name" 2>/dev/null
            printf '  phys: '; cat "$d/device/phys" 2>/dev/null
            printf '  abs:  '; cat "$d/device/capabilities/abs" 2>/dev/null
            printf '\n'
        } >> "$OUT/devices.txt" 2>&1
    done

    : > "$OUT/backlight.txt"
    for b in /sys/class/backlight/*; do
        [ -d "$b" ] || continue
        {
            printf '%s brightness=' "$b"; cat "$b/brightness" 2>/dev/null
            printf ' actual='; cat "$b/actual_brightness" 2>/dev/null
            printf ' max='; cat "$b/max_brightness" 2>/dev/null
            printf '\n'
        } >> "$OUT/backlight.txt" 2>&1
    done

    : > "$OUT/fb-blank.txt"
    for f in /sys/class/graphics/fb[0-9]*; do
        [ -d "$f" ] || continue
        if [ -e "$f/blank" ]; then
            printf '%s blank=' "$f" >> "$OUT/fb-blank.txt"
            cat "$f/blank" >> "$OUT/fb-blank.txt" 2>/dev/null
        fi
    done

    if have dmesg; then
        dmesg 2>/dev/null | grep -Ei \
          'input|touch|synaptics|atmel|focal|goodix|ft[0-9]|melfas|cyttsp|msg|himax|nvt|backlight|graphics|fb0|vc-kona|vchiq|khst' \
          | tail -n 150 > "$OUT/dmesg-input-display.txt" 2>&1 || true
    fi

    if have ps; then
        ps aux > "$OUT/ps.txt" 2>&1 || true
    fi
}

pick_device() {
    if [ -n "$DEVICE" ] && [ -e "$DEVICE" ]; then
        printf '%s' "$DEVICE"
        return
    fi

    if have evtest; then
        for e in /dev/input/event*; do
            [ -e "$e" ] || continue
            info=$(evtest --info "$e" 2>/dev/null || true)
            case "$info" in
                *ABS_MT_POSITION_X*|*ABS_MT_POSITION_Y*)
                    printf '%s' "$e"
                    return
                    ;;
            esac
        done
    fi

    for d in /sys/class/input/event[0-9]*; do
        [ -d "$d/device" ] || continue
        name=$(cat "$d/device/name" 2>/dev/null || true)
        lname=$(printf '%s' "$name" | tr 'A-Z' 'a-z' 2>/dev/null || printf '%s' "$name")
        case "$lname" in
            *touch*|*synaptics*|*atmel*|*focal*|*goodix*|*ft5*|*melfas*|*cyttsp*|*himax*|*nvt*|*zet*|*msg*)
                printf '/dev/input/%s' "${d##*/}"
                return
                ;;
        esac
    done

    if [ -e /dev/input/event0 ]; then
        printf '/dev/input/event0'
    fi
}

capture_python() {
    # $1=device $2=secs $3=outfile ; returns 0 when python3 capture ran
    have python3 || return 1
    [ -n "$1" ] && [ -e "$1" ] || return 1
    python3 - "$1" "$2" "$3" <<'PYEOF' 2>>"$3.err"
import os, select, struct, sys, time

dev, secs, outpath = sys.argv[1], float(sys.argv[2]), sys.argv[3]
fmt = "<llHHi"
size = struct.calcsize(fmt)
if size != 16:  # 32-bit arm input_event is 16 bytes; be permissive
    fmt = "<qqHHi"
    size = struct.calcsize(fmt)

names = {
    (0, 0): "SYN_REPORT", (0, 1): "SYN_CONFIG",
    (1, 330): "BTN_TOUCH", (1, 325): "BTN_TOOL_FINGER",
    (1, 332): "BTN_TOOL_QUINTTAP", (1, 57): "BTN_LEFT",
    (3, 0): "ABS_X", (3, 1): "ABS_Y", (3, 2): "ABS_Z",
    (3, 24): "ABS_PRESSURE", (3, 32): "ABS_DISTANCE",
    (3, 47): "ABS_MT_SLOT", (3, 48): "ABS_MT_TOUCH_MAJOR",
    (3, 49): "ABS_MT_TOUCH_MINOR", (3, 50): "ABS_MT_WIDTH_MAJOR",
    (3, 51): "ABS_MT_WIDTH_MINOR", (3, 52): "ABS_MT_ORIENTATION",
    (3, 53): "ABS_MT_POSITION_X", (3, 54): "ABS_MT_POSITION_Y",
    (3, 55): "ABS_MT_TOOL_TYPE", (3, 56): "ABS_MT_BLOB_ID",
    (3, 57): "ABS_MT_TRACKING_ID", (3, 58): "ABS_MT_PRESSURE",
    (3, 59): "ABS_MT_DISTANCE", (3, 62): "ABS_MT_PIVOT",
}
evnames = {0: "EV_SYN", 1: "EV_KEY", 2: "EV_REL", 3: "EV_ABS", 4: "EV_MSC"}

fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)
deadline = time.time() + secs
buf = b""
with open(outpath, "w") as out:
    out.write("python-evdev capture dev=%s fmt=%s size=%d secs=%s\n"
              % (dev, fmt, size, secs))
    out.flush()
    while True:
        left = deadline - time.time()
        if left <= 0:
            break
        r, _, _ = select.select([fd], [], [], min(left, 0.5))
        if not r:
            continue
        try:
            chunk = os.read(fd, 65536)
        except BlockingIOError:
            continue
        if not chunk:
            break
        buf += chunk
        while len(buf) >= size:
            sec, usec, typ, code, val = struct.unpack_from(fmt, buf, 0)
            buf = buf[size:]
            cname = names.get((typ, code), str(code))
            ename = evnames.get(typ, str(typ))
            out.write("Event: time %.6f.%06d, type %d (%s), code %d (%s), value %d\n"
                      % (sec, usec, typ, ename, code, cname, val))
        out.flush()
os.close(fd)
PYEOF
}

detect_x() {
    if [ -z "${DISPLAY:-}" ] && [ -e /tmp/.X11-unix/X0 ]; then
        DISPLAY=:0
        export DISPLAY
    fi
    if [ -z "${XAUTHORITY:-}" ]; then
        a=$(ls -t /tmp/serverauth.* 2>/dev/null | head -n 1)
        if [ -n "$a" ] && [ -f "$a" ]; then
            XAUTHORITY=$a
        elif [ -f /root/.Xauthority ]; then
            XAUTHORITY=/root/.Xauthority
        elif [ -n "${HOME:-}" ] && [ -f "$HOME/.Xauthority" ]; then
            XAUTHORITY="$HOME/.Xauthority"
        fi
        [ -n "${XAUTHORITY:-}" ] && export XAUTHORITY
    fi
}

collect_static

DEV=$(pick_device)
detect_x

XID=
if have xinput && [ -n "${DISPLAY:-}" ]; then
    xinput list > "$OUT/xinput-list.txt" 2>&1 || true
    line=$(grep -Ei 'touch|synaptics|atmel|focal|goodix|ft5|melfas|cyttsp|msg|himax|zet|nvt' \
        "$OUT/xinput-list.txt" 2>/dev/null | head -n 1 || true)
    if [ -n "$line" ]; then
        XID=$(printf '%s' "$line" | sed -n 's/.*id=\([0-9][0-9]*\).*/\1/p')
    fi
fi

log "== touch/screen test =="
log "phase=$PHASE secs=$SECS method=$METHOD device=${DEV:-none} x11_id=${XID:-none} display=${DISPLAY:-none}"
log "tools: evtest=$(command -v evtest 2>/dev/null || echo missing) python3=$(command -v python3 2>/dev/null || echo missing) libinput=$(command -v libinput 2>/dev/null || echo missing) xinput=$(command -v xinput 2>/dev/null || echo missing)"

if [ "$SECS" -gt 0 ] 2>/dev/null; then
    did_capture=0

    if { [ "$METHOD" = auto ] || [ "$METHOD" = evtest ]; } && have evtest && [ -n "$DEV" ]; then
        log "CAPTURE evtest on $DEV for ${SECS}s: touch corners/center/edges slowly now..."
        timeout "$SECS" evtest "$DEV" > "$OUT/evtest.txt" 2>&1 || true
        did_capture=1
    fi

    if [ "$did_capture" -eq 0 ] && { [ "$METHOD" = auto ] || [ "$METHOD" = python ]; } && [ -n "$DEV" ]; then
        log "CAPTURE python-evdev on $DEV for ${SECS}s: touch corners/center/edges slowly now..."
        if capture_python "$DEV" "$SECS" "$OUT/evtest.txt"; then
            did_capture=1
        fi
    fi

    if { [ "$METHOD" = auto ] || [ "$METHOD" = x11 ]; } && have xinput && [ -n "$XID" ]; then
        log "CAPTURE x11 xinput test-xi2 id=$XID for ${SECS}s: touch corners/center/edges slowly now..."
        timeout "$SECS" xinput test-xi2 "$XID" > "$OUT/x11-xinput.txt" 2>&1 || true
        did_capture=1
    fi

    if [ "$did_capture" -eq 0 ] && { [ "$METHOD" = auto ] || [ "$METHOD" = libinput ]; } && have libinput; then
        log "CAPTURE libinput for ${SECS}s: touch corners/center/edges slowly now..."
        timeout "$SECS" libinput debug-events > "$OUT/libinput.txt" 2>&1 || true
        did_capture=1
    fi

    if [ "$did_capture" -eq 0 ]; then
        log "ERROR: no capture method worked (need evtest, or python3 for raw evdev, or xinput+touch in X, or libinput). See devices.txt and install evtest/python3, or set DEVICE=/dev/input/eventN."
    fi
else
    log "snapshot only (secs=0); no capture performed"
fi

log "== summary =="
if [ -f "$OUT/backlight.txt" ]; then
    log "backlight: $(tr '\n' ' ' < "$OUT/backlight.txt")"
fi

if [ -f "$OUT/evtest.txt" ]; then
    log "evtest lines=$(wc -l < "$OUT/evtest.txt" 2>/dev/null || echo 0) BTN_TOUCH down=$(evtest_btn "$OUT/evtest.txt" 1) up=$(evtest_btn "$OUT/evtest.txt" 0) SYN_REPORT=$(count_pat "$OUT/evtest.txt" 'SYN_REPORT')"
    log "evtest ABS_MT_POSITION_X=$(evtest_range "$OUT/evtest.txt" ABS_MT_POSITION_X) ABS_MT_POSITION_Y=$(evtest_range "$OUT/evtest.txt" ABS_MT_POSITION_Y)"
    log "evtest ABS_X=$(evtest_range "$OUT/evtest.txt" ABS_X) ABS_Y=$(evtest_range "$OUT/evtest.txt" ABS_Y) ABS_MT_TRACKING_ID=$(evtest_range "$OUT/evtest.txt" ABS_MT_TRACKING_ID)"
fi

if [ -f "$OUT/libinput.txt" ]; then
    log "libinput lines=$(wc -l < "$OUT/libinput.txt" 2>/dev/null || echo 0) TOUCH_DOWN=$(count_pat "$OUT/libinput.txt" 'TOUCH_DOWN') TOUCH_UP=$(count_pat "$OUT/libinput.txt" 'TOUCH_UP') TOUCH_MOTION=$(count_pat "$OUT/libinput.txt" 'TOUCH_MOTION') GESTURE=$(count_pat "$OUT/libinput.txt" 'GESTURE')"
fi

if [ -f "$OUT/x11-xinput.txt" ]; then
    log "x11 lines=$(wc -l < "$OUT/x11-xinput.txt" 2>/dev/null || echo 0) ButtonPress=$(count_pat "$OUT/x11-xinput.txt" 'ButtonPress') ButtonRelease=$(count_pat "$OUT/x11-xinput.txt" 'ButtonRelease') Motion=$(count_pat "$OUT/x11-xinput.txt" 'Motion') Touch=$(count_pat "$OUT/x11-xinput.txt" '[Tt]ouch')"
fi

log "out_dir=$OUT"
log "Repeat with same script for: console, dex-local, dex+VNC, backlight low, backlight high; compare this summary."
