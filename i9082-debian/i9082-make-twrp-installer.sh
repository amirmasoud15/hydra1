#!/bin/sh
# CRLF bootstrap: a copy downloaded/checked out on Windows may have CRLF
# line endings, which breaks plain shell scripts (blank "\r" lines are
# "not found", "exit 1\r" is an illegal number). Strip CRs into a temp
# copy and re-exec it (guarded by I9082_CLEAN). The trailing "#" on each
# bootstrap line puts any CR inside a comment.
if [ -z "${I9082_CLEAN:-}" ]; then #
    _clean="/tmp/.i9082-maketwrp.$$.sh" #
    if tr -d '\r' < "$0" > "$_clean" 2>/dev/null; then #
        I9082_CLEAN=1; export I9082_CLEAN #
        exec sh "$_clean" "$@" #
    fi #
fi #
# GT-I9082 Debian: build a TWRP-installable ZIP from the CURRENT system.
#
# Takes a snapshot of the filesystem that is installed right now
# (the Debian rootfs on p19) and the current boot image (from p5)
# and packs them into a flashable installer ZIP:
#   META-INF/com/google/android/update-binary   (shell installer)
#   META-INF/com/google/android/updater-script
#   boot-i9082-debian-6.12.121.img              (current boot, trimmed)
#   debian-12.15-arm32v7-i9082-rootfs.tar.gz    (current rootfs)
#   SHA256SUMS
# Flashing that ZIP in TWRP restores exactly this system + boot
# (same p19/boot safety rules as the shipped installer: identity
# check, hash checks, boot backup, wipe sentinel for non-empty p19).
#
# Run it as root, inside the booted Debian system:
#   sudo sh i9082-make-twrp-installer.sh
#   -> creates i9082-current-twrp-installer.zip in the invoking
#      user's home (e.g. /home/sam via sudo; else $HOME, else /root).
#      There is normally no /sdcard in Debian - do not look there.
# Optional arguments:
#   sh i9082-make-twrp-installer.sh [rootfs_dir] [output_zip]
#   I9082_OUT=/path/to/out.zip sh i9082-make-twrp-installer.sh
# It can also run in TWRP (adb shell): there it auto-mounts p19
# read-only and writes /sdcard/i9082-current-twrp-installer.zip
# if internal storage is mounted, else /tmp/.... ZIP creation
# uses python3 if present, else the zip command.
# BOOT_SRC env overrides the boot source (default
# /dev/block/mmcblk0p5); used for tests with a regular file.

set -f
OUT_DEFAULT_NAME="i9082-current-twrp-installer.zip"
BOOT_NAME="boot-i9082-debian-6.12.121.img"
ROOTFS_NAME="debian-12.15-arm32v7-i9082-rootfs.tar.gz"
WORK=""
MOUNTED_BY_SCRIPT=0
MOUNT_POINT=""
ROOT=""
LIVE=0

die() {
    echo "ERROR: $*" >&2
    exit 1
}

note() { echo "== $*"; }

cleanup() {
    rc=$?
    if [ "$rc" = 0 ] && [ -n "$WORK" ] && [ -d "$WORK" ]; then
        rm -rf "$WORK"
    elif [ -n "$WORK" ] && [ -d "$WORK" ]; then
        echo "Staging kept for inspection at: $WORK"
    fi
    if [ "$MOUNTED_BY_SCRIPT" = 1 ] && [ -n "$MOUNT_POINT" ]; then
        umount "$MOUNT_POINT" >/dev/null 2>&1
    fi
    return 0
}
trap cleanup 0

[ "$(id -u 2>/dev/null)" = 0 ] || die "must run as root"

command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
command -v tar >/dev/null 2>&1 || die "tar not found"
command -v dd >/dev/null 2>&1 || die "dd not found"

BOOT_SRC=${BOOT_SRC:-/dev/block/mmcblk0p5}
[ -e "$BOOT_SRC" ] || die "boot source not found: $BOOT_SRC"

# --- locate the current rootfs --------------------------------------------
if [ -n "${1:-}" ]; then
    ROOT=$1
elif [ -f /etc/debian_version ]; then
    # Inside the booted Debian system: snapshot the live root.
    ROOT=/
    LIVE=1
else
    # TWRP recovery: mount p19 (find existing mount first).
    ROOT=$(awk '$1 == "/dev/block/mmcblk0p19" || $1 == "/dev/mmcblk0p19" { print $2; exit }' /proc/mounts 2>/dev/null)
    if [ -n "$ROOT" ]; then
        mount -o remount,ro "$ROOT" >/dev/null 2>&1 || true
    else
        MOUNT_POINT=/tmp/i9082-src
        mkdir -p "$MOUNT_POINT" || die "cannot create $MOUNT_POINT"
        mount -o ro /dev/block/mmcblk0p19 "$MOUNT_POINT" >/dev/null 2>&1 || \
            mount -t ext4 -o ro /dev/block/mmcblk0p19 "$MOUNT_POINT" >/dev/null 2>&1 || \
            die "cannot mount /dev/block/mmcblk0p19 - run this in TWRP or in Debian"
        MOUNTED_BY_SCRIPT=1
        ROOT=$MOUNT_POINT
    fi
fi
[ -d "$ROOT" ] || die "rootfs directory not found: $ROOT"
[ -f "$ROOT/etc/debian_version" ] || die "$ROOT is not a Debian rootfs (no etc/debian_version) - refusing"
note "rootfs snapshot source: $ROOT"

# --- output path ------------------------------------------------------------
# Debian has no /sdcard: default to the invoking user's home
# (/home/sam when run via sudo), then $HOME, then /root. In TWRP,
# /sdcard is the emulated internal storage: use it only if mounted.
if [ -n "${I9082_OUT:-}" ]; then
    OUT=$I9082_OUT
elif [ -n "${2:-}" ]; then
    OUT=$2
elif [ "$ROOT" = "/" ]; then
    INVOKER_HOME=""
    if [ -n "${SUDO_USER:-}" ]; then
        INVOKER_HOME=$(awk -F: -v u="$SUDO_USER" '$1 == u { print $6; exit }' /etc/passwd 2>/dev/null)
    fi
    if [ -z "$INVOKER_HOME" ] && [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
        INVOKER_HOME=$HOME
    fi
    if [ -n "$INVOKER_HOME" ] && [ -d "$INVOKER_HOME" ]; then
        OUT=$INVOKER_HOME/$OUT_DEFAULT_NAME
    else
        OUT=/root/$OUT_DEFAULT_NAME
    fi
elif [ -d /sdcard ] && [ -w /sdcard ] && awk '$2 == "/sdcard" { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
    OUT=/sdcard/$OUT_DEFAULT_NAME
else
    OUT=/tmp/$OUT_DEFAULT_NAME
fi
case "$OUT" in
    /*) ;;
    *) OUT=$(pwd)/$OUT ;;
esac
OUT_DIR=$(dirname "$OUT")
[ -d "$OUT_DIR" ] || die "output directory does not exist: $OUT_DIR"
[ -w "$OUT_DIR" ] || die "output directory is not writable: $OUT_DIR"
WORK="$OUT_DIR/.i9082-twrp-pkg-work.$$"
mkdir -p "$WORK/META-INF/com/google/android" || die "cannot create work dir $WORK"
note "output ZIP: $OUT"

# --- tar the current rootfs ---------------------------------------------------
# Runtime-only content is excluded (contents, not the directories
# themselves, so restored systems keep the standard mountpoints).
EXCLUDES="--exclude=./proc/* --exclude=./sys/* --exclude=./dev/* --exclude=./run/* --exclude=./tmp/* --exclude=./mnt/* --exclude=./media/* --exclude=./lost+found --exclude=./lost+found/* --exclude=./var/log/journal --exclude=./var/log/journal/* --exclude=./swapfile --exclude=./swapfile.* --exclude=./home/*/$OUT_DEFAULT_NAME --exclude=./root/$OUT_DEFAULT_NAME"
# If the output ZIP / work dir live inside the rootfs being tarred,
# exclude them explicitly so the tar cannot contain itself.
ROOT_PREFIX=$ROOT
if [ "$ROOT_PREFIX" = "/" ]; then
    ROOT_PREFIX=
fi
case "$OUT" in
    "$ROOT_PREFIX"/*)
        REL_OUT=${OUT#$ROOT_PREFIX}
        REL_WORK=${WORK#$ROOT_PREFIX}
        EXCLUDES="$EXCLUDES --exclude=.$REL_OUT --exclude=.$REL_WORK --exclude=.$REL_WORK/*"
        ;;
esac
note "tarring current rootfs (this can take a few minutes)..."
# shellcheck disable=SC2086
tar -czf "$WORK/$ROOTFS_NAME" $EXCLUDES -C "$ROOT" . 2>"$WORK/tar.log"
TAR_RC=$?
if [ "$TAR_RC" -gt 1 ]; then
    if [ "$LIVE" = 1 ]; then
        cat "$WORK/tar.log" >&2
        die "tar failed (rc=$TAR_RC) - see log above"
    fi
    # BusyBox tar in TWRP may not support --exclude: retry plain.
    # Safe there because a freshly mounted (not live) p19 has empty
    # proc/sys/dev/run directories on disk.
    note "tar with excludes failed (rc=$TAR_RC), retrying plain tar..."
    tar -czf "$WORK/$ROOTFS_NAME" -C "$ROOT" . 2>>"$WORK/tar.log"
    TAR_RC=$?
    [ "$TAR_RC" -gt 1 ] && die "tar failed (rc=$TAR_RC) - see $WORK/tar.log"
fi
note "rootfs tarball: $(wc -c < "$WORK/$ROOTFS_NAME" | awk '{print $1}') bytes"

# --- copy + trim the current boot image ---------------------------------------
MAGIC=$(dd if="$BOOT_SRC" bs=1 count=8 2>/dev/null)
if [ "$MAGIC" = "ANDROID!" ]; then
    read_u32() { dd if="$BOOT_SRC" bs=1 skip="$1" count=4 2>/dev/null | od -An -tu4 | tr -d ' '; }
    PAGE=$(read_u32 36); KSZ=$(read_u32 8); RSZ=$(read_u32 16)
    case "$PAGE" in 2048|4096) ;; *) PAGE=0 ;; esac
    if [ "$PAGE" != 0 ] && [ -n "$KSZ" ] && [ -n "$RSZ" ]; then
        TOTAL=$((PAGE + (KSZ + PAGE - 1) / PAGE * PAGE + (RSZ + PAGE - 1) / PAGE * PAGE))
        if [ "$TOTAL" -gt "$PAGE" ] && [ "$TOTAL" -le 16777216 ]; then
            head -c "$TOTAL" "$BOOT_SRC" > "$WORK/$BOOT_NAME" || die "cannot read boot image"
            note "boot image trimmed to $TOTAL bytes (Android header)"
        else
            cat "$BOOT_SRC" > "$WORK/$BOOT_NAME" || die "cannot read boot image"
            note "boot image copied whole (header parse out of range)"
        fi
    else
        cat "$BOOT_SRC" > "$WORK/$BOOT_NAME" || die "cannot read boot image"
        note "boot image copied whole (header parse failed)"
    fi
else
    echo "WARNING: boot source does not start with ANDROID! magic - copying whole source" >&2
    cat "$BOOT_SRC" > "$WORK/$BOOT_NAME" || die "cannot read boot image"
fi

# --- hashes ---------------------------------------------------------------------
BOOT_SHA=$(sha256sum "$WORK/$BOOT_NAME" | awk '{print $1}')
ROOTFS_SHA=$(sha256sum "$WORK/$ROOTFS_NAME" | awk '{print $1}')
[ -n "$BOOT_SHA" ] && [ -n "$ROOTFS_SHA" ] || die "sha256sum failed"
printf '%s  %s\n%s  %s\n' "$BOOT_SHA" "$BOOT_NAME" "$ROOTFS_SHA" "$ROOTFS_NAME" > "$WORK/SHA256SUMS"

# --- installer update-binary (shell script for TWRP) -----------------------------
cat > "$WORK/META-INF/com/google/android/update-binary" <<'UPD_EOF'
#!/sbin/sh
# GT-I9082 Debian TWRP installer (generated by i9082-make-twrp-installer.sh).
# Restores the Debian rootfs snapshot (p19) and boot image (p5) in this ZIP.
EXPECTED_BOOT_SHA256="__EXPECTED_BOOT_SHA256__"
EXPECTED_ROOTFS_SHA256="__EXPECTED_ROOTFS_SHA256__"
BOOT_NAME="boot-i9082-debian-6.12.121.img"
ROOTFS_NAME="debian-12.15-arm32v7-i9082-rootfs.tar.gz"
KERNEL_DEV=/dev/block/mmcblk0p5
P19_DEV=/dev/block/mmcblk0p19
BACKUP_DIR=/tmp
if [ -d /sdcard ] && [ -w /sdcard ]; then
    BACKUP_DIR=/sdcard
fi
BACKUP=$BACKUP_DIR/stock_boot_backup_before_debian.img
WIPE_SENTINELS="/sdcard/i9082-wipe-p19 /tmp/i9082-wipe-p19"
TARGET_MNT=/tmp/i9082-target
TARGET_MOUNTED=0

OUTFD=/proc/self/fd/1
if [ -n "${1:-}" ] && [ -e "/proc/self/fd/$1" ]; then
    OUTFD="/proc/self/fd/$1"
fi
ZIPFILE=${3:-}
for ARG in "$@"; do
    case "$ARG" in
        *.zip) ZIPFILE=$ARG ;;
    esac
done
if [ -z "$ZIPFILE" ] || [ ! -f "$ZIPFILE" ]; then
    echo "usage: update-binary <fd> <api> <zip>" >&2
    exit 1
fi

ui_print() {
    UI_TEXT=$*
    if [ -n "${OUTFD:-}" ]; then
        printf 'ui_print %s\nui_print\n' "$UI_TEXT" >> "$OUTFD" 2>/dev/null || \
            printf '%s\n' "$UI_TEXT" >&2
    else
        printf '%s\n' "$UI_TEXT" >&2
    fi
}
abort() {
    ui_print "ERROR: $*"
    exit 1
}
cleanup() {
    if [ "$TARGET_MOUNTED" = 1 ]; then
        umount "$TARGET_MNT" >/dev/null 2>&1
        TARGET_MOUNTED=0
    fi
    return 0
}
trap cleanup 0

ui_print "GT-I9082 Debian TWRP installer (snapshot restore)"
ui_print "ZIP boot.img and rootfs.tar.gz SHA-256 checks running"

# Device identity (exact match; look-alike models are refused).
if command -v getprop >/dev/null 2>&1; then
    IDENTITY_COUNT=0
    for PROP in ro.product.device ro.product.model ro.hardware; do
        VALUE=$(getprop "$PROP" 2>/dev/null)
        [ -n "$VALUE" ] || continue
        IDENTITY_COUNT=$((IDENTITY_COUNT + 1))
        NORMALIZED=$(printf '%s' "$VALUE" | tr 'A-Z' 'a-z')
        case "$NORMALIZED" in
            i9082|gt-i9082|baffin|capri|capri_ss_baffin) ;;
            *) abort "device identity mismatch: $PROP=$VALUE" ;;
        esac
    done
    [ "$IDENTITY_COUNT" -gt 0 ] || abort "could not verify GT-I9082 device identity"
fi

hash_entry() {
    unzip -p "$ZIPFILE" "$1" 2>/dev/null | sha256sum | awk '{print $1}'
}
BOOT_HASH=$(hash_entry "$BOOT_NAME")
[ "$BOOT_HASH" = "$EXPECTED_BOOT_SHA256" ] || abort "boot image hash mismatch (got $BOOT_HASH)"
ROOTFS_HASH=$(hash_entry "$ROOTFS_NAME")
[ "$ROOTFS_HASH" = "$EXPECTED_ROOTFS_SHA256" ] || abort "rootfs hash mismatch (got $ROOTFS_HASH)"
ui_print "ZIP boot.img and rootfs.tar.gz SHA-256 checks passed"

# Back up the current boot partition once, like the shipped installer.
if [ ! -e "$BACKUP" ]; then
    if [ -w "$BACKUP_DIR" ] && [ -b "$KERNEL_DEV" ]; then
        ui_print "Backing up current KERNEL partition to $BACKUP"
        dd if="$KERNEL_DEV" of="$BACKUP.tmp" bs=4M count=2 >/dev/null 2>&1 || \
            abort "boot backup failed"
        sha256sum "$BACKUP.tmp" | awk '{print $1}' > "$BACKUP.sha256.tmp"
        mv "$BACKUP.tmp" "$BACKUP" || abort "boot backup rename failed"
        mv "$BACKUP.sha256.tmp" "$BACKUP.sha256" || abort "boot backup sidecar rename failed"
    else
        ui_print "WARNING: backup dir $BACKUP_DIR unavailable, skipping boot backup"
    fi
fi

[ -b "$P19_DEV" ] || abort "p19 device $P19_DEV missing"
[ -b "$KERNEL_DEV" ] || abort "kernel device $KERNEL_DEV missing"

mkdir -p "$TARGET_MNT" || abort "cannot create $TARGET_MNT"
ZIP_REL=""
MP=$(awk -v d="$P19_DEV" '$1 == d { print $2; exit }' /proc/mounts 2>/dev/null)
if [ -n "$MP" ]; then
    case "$ZIPFILE" in
        "$MP"/*) ZIP_REL=${ZIPFILE#$MP} ;;
    esac
    umount "$MP" >/dev/null 2>&1 || abort "cannot unmount $P19_DEV from $MP"
fi
mount "$P19_DEV" "$TARGET_MNT" >/dev/null 2>&1 || \
    mount -t ext4 "$P19_DEV" "$TARGET_MNT" >/dev/null 2>&1 || \
    abort "cannot mount $P19_DEV"
TARGET_MOUNTED=1
STAGE="$TARGET_MNT/.i9082-stage"
if [ -n "$ZIP_REL" ] && [ -f "$TARGET_MNT$ZIP_REL" ]; then
    ZIPFILE="$TARGET_MNT$ZIP_REL"
fi

MARKER="$TARGET_MNT/etc/i9082-debian-rootfs.sha256"
REUSE=0
if [ -f "$MARKER" ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$EXPECTED_ROOTFS_SHA256" ]; then
    REUSE=1
fi

if [ "$REUSE" = 1 ]; then
    ui_print "Verified snapshot root already on p19; reusing it"
else
    ENTRIES=$(ls -a "$TARGET_MNT" 2>/dev/null | grep -v -E '^(\.|\.\.|lost\+found)$' | wc -l | tr -d ' ')
    WIPED=0
    if [ "$ENTRIES" != 0 ] && [ "$ENTRIES" != "" ]; then
        for SENTINEL in $WIPE_SENTINELS; do
            [ -e "$SENTINEL" ] && WIPED=1
        done
        if [ "$WIPED" != 1 ]; then
            abort "existing p19 data preserved, nothing erased. To restore this snapshot over it: create the wipe sentinel in TWRP (adb shell touch /tmp/i9082-wipe-p19), then flash again"
        fi
    fi
    # If the ZIP itself lives on p19 (e.g. pushed to /root/restore.zip and
    # run manually via adb - this recovery may have no mounted /sdcard or
    # microSD), park it first so the wipe below cannot delete it mid-install.
    ZIP_MOVED=""
    case "$ZIPFILE" in
        "$TARGET_MNT"/*)
            if [ "$ZIPFILE" != "$TARGET_MNT/.i9082-restore.zip" ]; then
                mv "$ZIPFILE" "$TARGET_MNT/.i9082-restore.zip" || abort "cannot set ZIP aside on p19"
                ZIPFILE="$TARGET_MNT/.i9082-restore.zip"
            fi
            ZIP_MOVED=1 ;;
    esac
    # Stage on p19 itself, streamed straight from the ZIP: recovery /tmp
    # is only a few hundred MiB tmpfs, far too small for tarball + tree.
    ui_print "Extracting snapshot rootfs into staging on p19"
    rm -rf "$STAGE"
    mkdir -p "$STAGE" || abort "cannot create staging dir"
    unzip -p "$ZIPFILE" "$ROOTFS_NAME" | tar -xzf - -C "$STAGE" || abort "rootfs tarball extraction failed"
    [ -f "$STAGE/etc/debian_version" ] || abort "staged rootfs has no etc/debian_version"
    if [ ! -x "$STAGE/init" ] && [ ! -x "$STAGE/usr/lib/systemd/systemd" ]; then
        abort "staged rootfs has no executable init"
    fi
    if [ "$WIPED" = 1 ]; then
        ui_print "Clearing existing p19 contents (wipe sentinel found)"
        cd "$TARGET_MNT" || abort "cannot enter target mount"
        rm -rf -- * 2>/dev/null
        for D in .[!.]*; do
            case "$D" in
                .i9082-stage|.i9082-restore.zip) ;;
                *) [ -e "$D" ] && rm -rf "$D" ;;
            esac
        done
        cd /tmp || abort "cannot leave target mount"
        for SENTINEL in $WIPE_SENTINELS; do
            rm -f "$SENTINEL"
        done
    fi
    ui_print "Copying snapshot rootfs into p19"
    cp -a "$STAGE"/. "$TARGET_MNT"/ || abort "copying rootfs into p19 failed"
    mkdir -p "$TARGET_MNT/run" "$TARGET_MNT/dev" "$TARGET_MNT/proc" "$TARGET_MNT/sys"
    printf '%s\n' "$EXPECTED_ROOTFS_SHA256" > "$MARKER" || abort "cannot write rootfs marker"
    rm -rf "$STAGE"
fi
sync

ui_print "Writing boot image to $KERNEL_DEV"
unzip -p "$ZIPFILE" "$BOOT_NAME" > /tmp/i9082-boot.img || abort "cannot extract boot entry"
dd if=/tmp/i9082-boot.img of="$KERNEL_DEV" bs=4M >/dev/null 2>&1 || abort "boot write failed"
sync
BSIZE=$(wc -c < /tmp/i9082-boot.img | awk '{print $1}')
READBACK=$(head -c "$BSIZE" "$KERNEL_DEV" 2>/dev/null | sha256sum | awk '{print $1}')
[ "$READBACK" = "$EXPECTED_BOOT_SHA256" ] || abort "boot readback hash mismatch"
rm -f /tmp/i9082-boot.img
if [ -n "${ZIP_MOVED:-}" ]; then rm -f "$ZIPFILE"; fi
sync
ui_print "Snapshot restore completed; reboot to test. Keep the boot backup safe."
UPD_EOF

sed -i "s/__EXPECTED_BOOT_SHA256__/$BOOT_SHA/" "$WORK/META-INF/com/google/android/update-binary" || die "cannot stamp boot hash into installer"
sed -i "s/__EXPECTED_ROOTFS_SHA256__/$ROOTFS_SHA/" "$WORK/META-INF/com/google/android/update-binary" || die "cannot stamp rootfs hash into installer"
chmod +x "$WORK/META-INF/com/google/android/update-binary" || die "cannot chmod installer"

cat > "$WORK/META-INF/com/google/android/updater-script" <<'EOF'
# update-binary is a POSIX shell installer generated by i9082-make-twrp-installer.sh
# It restores the p19 Debian rootfs snapshot and the p5 boot image in this ZIP.
EOF

# --- assemble the ZIP ------------------------------------------------------------
rm -f "$OUT"
if command -v python3 >/dev/null 2>&1; then
    note "assembling ZIP with python3..."
    python3 - "$WORK" "$OUT" <<'PYEOF'
import os, sys, zipfile
work, out = sys.argv[1], sys.argv[2]
entries = [
    ("META-INF/", None, 0o40755),
    ("META-INF/com/", None, 0o40755),
    ("META-INF/com/google/", None, 0o40755),
    ("META-INF/com/google/android/", None, 0o40755),
    ("META-INF/com/google/android/update-binary", "META-INF/com/google/android/update-binary", 0o100755),
    ("META-INF/com/google/android/updater-script", "META-INF/com/google/android/updater-script", 0o100644),
    ("boot-i9082-debian-6.12.121.img", "boot-i9082-debian-6.12.121.img", 0o100644),
    ("debian-12.15-arm32v7-i9082-rootfs.tar.gz", "debian-12.15-arm32v7-i9082-rootfs.tar.gz", 0o100644),
    ("SHA256SUMS", "SHA256SUMS", 0o100644),
]
zf = zipfile.ZipFile(out, "w", zipfile.ZIP_STORED)
for arc, src, mode in entries:
    info = zipfile.ZipInfo(arc, date_time=(2026, 1, 1, 0, 0, 0))
    info.external_attr = mode << 16
    info.compress_type = zipfile.ZIP_STORED
    if src is None:
        zf.writestr(info, b"")
    else:
        with open(os.path.join(work, src), "rb") as fh:
            zf.writestr(info, fh.read())
zf.close()
PYEOF
    [ "$?" = 0 ] || die "python3 ZIP assembly failed (staging kept at $WORK)"
elif command -v zip >/dev/null 2>&1; then
    note "assembling ZIP with zip command..."
    ( cd "$WORK" && zip -q -0 -r "$OUT" META-INF "$BOOT_NAME" "$ROOTFS_NAME" SHA256SUMS ) || \
        die "zip assembly failed (staging kept at $WORK)"
else
    die "no ZIP creator found (need python3 or zip) - run this in Debian"
fi

# --- verify the produced ZIP ------------------------------------------------------
if command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -t "$OUT" >/dev/null 2>&1 || die "ZIP integrity check failed"
elif command -v unzip >/dev/null 2>&1; then
    unzip -t "$OUT" >/dev/null 2>&1 || die "ZIP integrity check failed"
fi
OUT_SHA=$(sha256sum "$OUT" | awk '{print $1}')
note "PASS: $OUT"
note "size: $(wc -c < "$OUT" | awk '{print $1}') bytes  sha256: $OUT_SHA"
note "Flash it in TWRP (Install). Transfer it off-device first (scp from Debian, or adb pull in TWRP)."
exit 0
