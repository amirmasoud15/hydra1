#!/bin/sh
# CRLF bootstrap: a copy downloaded/checked out on Windows may have CRLF
# line endings, which breaks plain shell scripts (blank "\r" lines are
# "not found", "exit 1\r" is an illegal number, DEV paths gain a \r).
# Strip CRs into a temp copy and re-exec it (guarded by I9082_CLEAN).
# The trailing "#" on each bootstrap line puts any CR inside a comment.
if [ -z "${I9082_CLEAN:-}" ]; then #
    _clean="/tmp/.i9082-banner.$$.sh" #
    if tr -d '\r' < "$0" > "$_clean" 2>/dev/null; then #
        I9082_CLEAN=1; export I9082_CLEAN #
        exec sh "$_clean" "$@" #
    fi #
fi #
# GT-I9082 Debian: remove the default login banner, keep Sambian intact.
#
# Run this in TWRP (adb shell), nothing is reflashed and p19 data is kept:
#   adb push i9082-remove-login-banner-twrp.sh /tmp/
#   adb shell sh /tmp/i9082-remove-login-banner-twrp.sh
# Reboot into Debian afterwards. The script auto-mounts /dev/block/mmcblk0p19
# (the Debian rootfs), patches it, syncs and unmounts again.
# It can also be run inside the booted Debian system:  sh script.sh /
# Optional argument: sh script.sh <mountpoint-of-p19>  (already mounted)
#
# What it changes (and nothing else):
#   1. creates /root/.hushlogin            (login/sshd then stay quiet)
#   2. truncates /etc/motd to empty        (drops the warranty block)
#   3. comments pam_motd.so + pam_lastlog.so in /etc/pam.d/login and
#      /etc/pam.d/sshd                     (drops the uname/dynamic MOTD
#                                           line and the "Last login:" line)
# The Sambian logo/dashboard hook in /etc/bash.bashrc (-> i9082-info) is
# not touched; its checksum is verified before/after and the script aborts
# if it changed. Originals are backed up next to each patched file as
# *.bak-i9082-banner (only created once, on first run).
#
# BusyBox 1.21 (TWRP) compatible POSIX sh only. Idempotent.

DEV=/dev/block/mmcblk0p19
MNT=/tmp/i9082-p19
ROOT=
EXTERNAL=0
MOUNTED_BY_SCRIPT=0

die() {
    echo "ERROR: $*" >&2
    exit 1
}

cleanup() {
    if [ "$MOUNTED_BY_SCRIPT" = 1 ]; then
        umount "$MNT" >/dev/null 2>&1
    fi
    return 0
}
trap cleanup 0

# --- locate the Debian rootfs -------------------------------------------
if [ -n "${1:-}" ]; then
    ROOT=$1
    EXTERNAL=1
else
    # Already mounted somewhere (e.g. TWRP mounted the system partition)?
    ROOT=$(awk '$1 == "/dev/block/mmcblk0p19" || $1 == "/dev/mmcblk0p19" { print $2; exit }' /proc/mounts 2>/dev/null)
    if [ -n "$ROOT" ]; then
        EXTERNAL=1
        mount -o remount,rw "$ROOT" >/dev/null 2>&1 || true
    else
        mkdir -p "$MNT" || die "cannot create $MNT"
        mount "$DEV" "$MNT" >/dev/null 2>&1 || \
            mount -t ext4 "$DEV" "$MNT" >/dev/null 2>&1 || \
            die "cannot mount $DEV - boot TWRP, enable adb, and retry"
        MOUNTED_BY_SCRIPT=1
        ROOT=$MNT
    fi
fi
[ -d "$ROOT" ] || die "rootfs directory not found: $ROOT"
echo "Patching Debian rootfs at: $ROOT"

# --- sanity checks: right partition, Sambian must be present ------------
[ -f "$ROOT/etc/debian_version" ] || die "$ROOT is not a Debian rootfs (no etc/debian_version) - refusing to touch it"
[ -f "$ROOT/etc/pam.d/login" ] || die "missing $ROOT/etc/pam.d/login - refusing"
[ -f "$ROOT/etc/pam.d/sshd" ] || die "missing $ROOT/etc/pam.d/sshd - refusing"
[ -f "$ROOT/etc/bash.bashrc" ] || die "missing $ROOT/etc/bash.bashrc - refusing"
grep -q "i9082-info" "$ROOT/etc/bash.bashrc" || die "Sambian login hook (i9082-info) not found in bash.bashrc - refusing, nothing changed"
[ -f "$ROOT/usr/local/sbin/i9082-info" ] || die "missing $ROOT/usr/local/sbin/i9082-info - refusing, nothing changed"
[ -w "$ROOT/etc" ] || die "$ROOT/etc is not writable (mounted read-only?) - unmount p19 and rerun, nothing changed"

# Sambian checksum before (must be identical after)
SAMBIAN_BEFORE=$(md5sum "$ROOT/etc/bash.bashrc" "$ROOT/usr/local/sbin/i9082-info" 2>/dev/null | awk '{print $1}')
[ -n "$SAMBIAN_BEFORE" ] || die "md5sum unavailable - refusing"

backup_once() {
    # $1 = file to back up as <file>.bak-i9082-banner (first run only)
    if [ -f "$1" ] && [ ! -e "$1.bak-i9082-banner" ]; then
        cp -p "$1" "$1.bak-i9082-banner" || die "cannot back up $1"
    fi
}

# --- 1. /root/.hushlogin --------------------------------------------------
: > "$ROOT/root/.hushlogin" || die "cannot create $ROOT/root/.hushlogin"
echo "OK  created root/.hushlogin"

# --- 2. truncate /etc/motd -----------------------------------------------
if [ -f "$ROOT/etc/motd" ]; then
    backup_once "$ROOT/etc/motd"
    : > "$ROOT/etc/motd" || die "cannot truncate $ROOT/etc/motd"
else
    : > "$ROOT/etc/motd" || die "cannot create $ROOT/etc/motd"
fi
echo "OK  truncated etc/motd"

# --- 3. comment pam_motd.so / pam_lastlog.so in login + sshd --------------
for PAMFILE in "$ROOT/etc/pam.d/login" "$ROOT/etc/pam.d/sshd"; do
    backup_once "$PAMFILE"
    sed -i '/^session.*pam_motd\.so/s/^/#/' "$PAMFILE" || die "sed failed on $PAMFILE"
    sed -i '/^session.*pam_lastlog\.so/s/^/#/' "$PAMFILE" || die "sed failed on $PAMFILE"
    echo "OK  commented pam_motd/pam_lastlog in ${PAMFILE##*/}"
done

sync

# --- verification ----------------------------------------------------------
[ -e "$ROOT/root/.hushlogin" ] || die "verify failed: .hushlogin missing"
[ ! -s "$ROOT/etc/motd" ] || die "verify failed: etc/motd not empty"
for PAMFILE in "$ROOT/etc/pam.d/login" "$ROOT/etc/pam.d/sshd"; do
    if grep '^session' "$PAMFILE" | grep -q 'pam_motd\.so'; then
        die "verify failed: pam_motd.so still active in $PAMFILE"
    fi
    if grep '^session' "$PAMFILE" | grep -q 'pam_lastlog\.so'; then
        die "verify failed: pam_lastlog.so still active in $PAMFILE"
    fi
done
SAMBIAN_AFTER=$(md5sum "$ROOT/etc/bash.bashrc" "$ROOT/usr/local/sbin/i9082-info" 2>/dev/null | awk '{print $1}')
[ "$SAMBIAN_BEFORE" = "$SAMBIAN_AFTER" ] || die "verify failed: Sambian files changed (aborting at verification stage)"

echo "PASS  banner removed; Sambian logo/dashboard hook unchanged"
echo "Backups saved as *.bak-i9082-banner next to the patched files."
echo "Reboot into Debian: adb reboot   (or TWRP > Reboot > System)"
exit 0
