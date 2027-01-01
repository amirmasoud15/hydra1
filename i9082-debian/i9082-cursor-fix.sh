#!/bin/sh
# i9082-cursor-fix.sh - apply the hardware-cursor fix from inside Debian.
#
# The cursor fix itself is in the gcc21 kernel (real DRM cursor plane);
# this script just flashes that boot image to p5 from Debian (no TWRP):
# download -> SHA-256 verify -> backup current boot -> dd -> readback verify.
# Run as root:  sh i9082-cursor-fix.sh
# After it prints FLASH OK:  reboot   (then: dex, and test the pointer)
set -e

IMG=/root/boot-gcc21.img
SHA=ae49fc62cc5a21303868ba77049791b919a1bb45d1fea303083709d837225c65
FILE=boot-i9082-debian-6.12.121-bcm59056-gatefix-colorfix6-1150-gpuallgcc21.img
COMMIT=2ad9f3585d7d23ed316a1fd0627454a1199bedd2

# Prefer an image already copied to /root (e.g. via scp) - the phone's
# DNS is broken, so downloading on-device may fail entirely.
if [ -f "$IMG" ] && echo "$SHA  $IMG" | sha256sum -c - >/dev/null 2>&1; then
  echo "using existing $IMG (hash OK)"
else
  echo "downloading gcc21 boot image..."
  curl -fsSL -o "$IMG" "https://cdn.jsdelivr.net/gh/amirmasoud15/hydra1@$COMMIT/i9082-debian/$FILE" \
    || curl -fsSL -o "$IMG" "https://raw.githubusercontent.com/amirmasoud15/hydra1/arena/e1732665-hydra1/i9082-debian/$FILE"
fi

echo "$SHA  $IMG" | sha256sum -c -

SIZE=$(stat -c %s "$IMG")
if [ "$SIZE" -gt 8388608 ]; then
  echo "image too big ($SIZE bytes), refusing to flash"
  exit 1
fi

mknod /tmp/p5 b 179 5 2>/dev/null || true
[ -b /tmp/p5 ] || { echo "p5 block node missing"; exit 1; }

echo "backing up current boot partition to /root/boot-backup.img ..."
dd if=/tmp/p5 of=/root/boot-backup.img bs=1048576 count=8 2>/dev/null

echo "flashing gcc21 to p5 ($SIZE bytes) ..."
dd if="$IMG" of=/tmp/p5 bs=1048576 conv=fsync
sync

dd if=/tmp/p5 of=/tmp/readback.img bs=1048576 count=8 2>/dev/null
if cmp -n "$SIZE" "$IMG" /tmp/readback.img; then
  echo "FLASH OK - now run: reboot"
else
  echo "READBACK MISMATCH - do not reboot; restore with:"
  echo "  dd if=/root/boot-backup.img of=/tmp/p5 bs=1048576 conv=fsync; sync"
  exit 1
fi
