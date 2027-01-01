#!/usr/bin/env python3
# GT-I9082 Debian: read-only verification of the pinned system
# configuration on the CURRENT rootfs (the live phone, or a rootfs
# tree with --root DIR). Prints one PASS/FAIL/SKIP line per item and
# a summary; exit code 1 if anything FAILs. Changes nothing.
# Usage:
#   python3 i9082-check-rootfs.py [--root DIR]   (default root: /)
# The hotspot WPA passphrase is never printed (only its length).

import argparse
import hashlib
import os
import platform
import re
import shutil
import stat
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path("/")
RESULTS = []


def rp(rel):
    return ROOT / rel.lstrip("/")


def read(rel):
    try:
        return rp(rel).read_text(errors="replace")
    except Exception:
        return None


def exists(rel):
    p = rp(rel)
    return p.exists() or p.is_symlink()


def check(cid, label, cond, detail=""):
    RESULTS.append(("PASS" if cond else "FAIL", cid, label, detail))


def skip(cid, label, reason):
    RESULTS.append(("SKIP", cid, label, reason))


def sec(title):
    RESULTS.append(("SEC", "", title, ""))


def has_all(text, tokens):
    return [t for t in tokens if t not in text]


# ----------------------------------------------------------------------
def check_partitions_boot():
    sec("1. Partitions, boot image (TWRP installer items are in the ZIPs, not the rootfs)")
    p5_sectors = None
    for part, expect, label in (
            ("mmcblk0p18", 204800, "p18 (CSC/cache) = 100 MiB"),
            ("mmcblk0p19", 14788560, "p19 (system/root) = 7.1 GiB merged p19+p20+p21"),
            ("mmcblk0p5", 16384, "p5 (KERNEL) = 8 MiB")):
        f = rp("sys/class/block/%s/size" % part)
        try:
            val = int(f.read_text().strip())
        except Exception:
            skip("1." + part[-2:], label, "sysfs not readable here")
            continue
        if part == "mmcblk0p5":
            p5_sectors = val
        check("1." + part[-2:], label, val == expect, "sectors=%d expected=%d" % (val, expect))
    skip("1.X", "p1-p17 untouched byte-for-byte", "needs reference hashes (not stored on device)")

    boot_path = None
    for cand in ("dev/block/mmcblk0p5", "dev/mmcblk0p5"):
        if rp(cand).exists():
            boot_path = rp(cand)
            break
    if boot_path is None:
        skip("1.B", "boot image header/hash", "no mmcblk0p5 device node readable here")
        return
    try:
        with open(boot_path, "rb") as fh:
            header = fh.read(4096)
    except Exception as exc:
        skip("1.B", "boot image header/hash", "cannot read boot device: %s" % exc)
        return
    if len(header) < 100 or header[:8] != b"ANDROID!":
        check("1.B", "boot image header/hash", False, "p5 does not start with ANDROID! magic")
        return
    ksz, kaddr, rsz, raddr, ssz, saddr, tags, page = struct.unpack_from("<8I", header, 8)
    expect = [("kernel_addr", kaddr, 0xA2008000), ("ramdisk_addr", raddr, 0xA3000000),
              ("second_addr", saddr, 0xA20F0000), ("tags_addr", tags, 0xA2000100),
              ("page_size", page, 4096)]
    bad = ["%s=0x%x (want 0x%x)" % (n, v, e) for n, v, e in expect if v != e]
    check("1.B", "mkbootimg addrs/page (base 0xa2000000)", not bad, "; ".join(bad))
    if page <= 0 or page > 65536:
        check("1.B2", "boot image total/hash", False, "implausible page size %d" % page)
        return
    def pad(x):
        return (x + page - 1) // page * page
    total = page + pad(ksz) + pad(rsz) + pad(ssz)
    if total <= page or total > 16 * 1024 * 1024:
        check("1.B2", "boot image total/hash", False, "implausible total %d" % total)
        return
    h = hashlib.sha256()
    remaining = total
    with open(boot_path, "rb") as fh:
        while remaining > 0:
            chunk = fh.read(min(1024 * 1024, remaining))
            if not chunk:
                break
            h.update(chunk)
            remaining -= len(chunk)
    digest = h.hexdigest()
    known_good = {
        "7ee04dbe7cc1df6c7957bca83c80b15fea85b94d9c0070eb127cb082b05db583": "BinPatch4r3-GateFix",
        "4c71fec11619e9d20f5485a6edfc9809e6a99d4d227cb9fb5e423ce16c5998e4": "BinPatch4r3",
    }
    check("1.B2", "boot image total/hash", digest in known_good,
          "size=%d sha256=%s known=%s" % (total, digest, known_good.get(digest, "UNKNOWN - do not assume")))


# ----------------------------------------------------------------------
def check_core_os():
    sec("2. Core OS, user, SELinux, sudoers, dpkg hygiene")
    # hostname / OS / kernel (informational PASSes where applicable)
    hn = read("etc/hostname")
    check("2.0", "hostname i9082-debian", bool(hn) and hn.strip() == "i9082-debian",
          "hostname=%r" % (hn.strip() if hn else None))
    osrel = read("etc/os-release") or ""
    check("2.0b", "Debian bookworm", "bookworm" in osrel, "see /etc/os-release")
    if str(ROOT) == "/":
        rel = platform.release()
        check("2.0c", "running kernel 6.12.121", rel.startswith("6.12.121"), "release=%s" % rel)

    passwd = read("etc/passwd") or ""
    groups_text = read("etc/group") or ""
    sam_line = None
    for line in passwd.splitlines():
        if line.startswith("sam:"):
            sam_line = line
    if sam_line is None:
        check("2.1", "user sam (uid 1001, groups)", False, "no sam entry in /etc/passwd")
    else:
        fields = sam_line.split(":")
        uid_ok = len(fields) > 2 and fields[2] == "1001"
        member_of = set()
        for line in groups_text.splitlines():
            parts = line.split(":")
            if len(parts) == 4:
                members = [m.strip() for m in parts[3].split(",") if m.strip()]
                if "sam" in members:
                    member_of.add(parts[0])
        if len(fields) > 3:
            for line in groups_text.splitlines():
                parts = line.split(":")
                if len(parts) >= 3 and parts[2] == fields[3]:
                    member_of.add(parts[0])
        want = {"sudo", "adm", "tty", "dialout", "audio", "dip", "video", "plugdev",
                "staff", "users", "input", "render", "netdev", "bluetooth"}
        missing = sorted(want - member_of)
        check("2.1", "user sam (uid 1001, groups)", uid_ok and not missing,
              "uid_ok=%s missing_groups=%s" % (uid_ok, ",".join(missing) or "none"))

    hosts = read("etc/hosts") or ""
    check("2.2", "/etc/hosts entries",
          "127.0.0.1 localhost" in hosts and "127.0.1.1 i9082-debian" in hosts
          and "::1" in hosts and "ip6-localhost" in hosts)

    profile = read("etc/profile") or ""
    check("2.3", "/etc/profile PATH order",
          "/usr/local/sbin:/usr/sbin:/sbin:/usr/local/bin:/usr/bin:/bin" in profile)

    logind = read("etc/systemd/logind.conf") or ""
    def active_kv(text, key):
        for line in text.splitlines():
            s = line.strip()
            if s.startswith("#") or "=" not in s:
                continue
            k, v = s.split("=", 1)
            if k.strip() == key:
                return v.strip()
        return None
    check("2.4", "logind power key ignore",
          active_kv(logind, "HandlePowerKey") == "ignore"
          and active_kv(logind, "HandlePowerKeyLongPress") == "ignore",
          "HandlePowerKey=%r LongPress=%r" % (active_kv(logind, "HandlePowerKey"),
                                              active_kv(logind, "HandlePowerKeyLongPress")))

    selinux = read("etc/selinux/config") or ""
    check("2.5", "SELinux disabled (config + Xorg conf)",
          "SELINUX=disabled" in selinux and exists("etc/X11/xorg.conf.d/00-disable-selinux.conf"))

    check("2.6", "/root/.hushlogin present", exists("root/.hushlogin"))
    motd_size = rp("etc/motd").stat().st_size if exists("etc/motd") else -1
    def pam_commented(rel, module):
        text = read(rel)
        if text is None:
            return False
        seen = False
        for line in text.splitlines():
            if module in line:
                seen = True
                if not line.strip().startswith("#"):
                    return False
        return seen
    check("2.6b", "motd truncated + pam_motd/pam_lastlog commented",
          0 <= motd_size <= 4096
          and pam_commented("etc/pam.d/login", "pam_motd.so")
          and pam_commented("etc/pam.d/login", "pam_lastlog.so")
          and pam_commented("etc/pam.d/sshd", "pam_motd.so")
          and pam_commented("etc/pam.d/sshd", "pam_lastlog.so"),
          "motd_size=%d" % motd_size)

    empty_libs = ["libbpf0", "libisc-export1105", "libldap-2.4-2", "libprocps8", "libssl1.1"]
    # note: spec list also includes libcbor0; checked via the same rule if present
    empty_libs.append("libcbor0")
    bad = []
    for lib in empty_libs:
        for ext in (".list", ".md5sums"):
            f = rp("var/lib/dpkg/info/%s%s" % (lib, ext))
            if f.exists() and f.stat().st_size != 0:
                bad.append("%s%s=%dB" % (lib, ext, f.stat().st_size))
    check("2.7", "dpkg hygiene: legacy lib control files emptied", not bad,
          "non-empty: %s" % ",".join(bad)) if bad else \
        check("2.7", "dpkg hygiene: legacy lib control files emptied", True)
    bad2 = []
    for lib in ("libmnl0", "libnsl2", "librtmp1", "libtinfo6", "libncursesw6", "libncurses6"):
        f = rp("var/lib/dpkg/info/%s.list" % lib)
        if not f.exists() or f.stat().st_size == 0:
            bad2.append(lib)
    check("2.7b", "dpkg hygiene: reinstalled libs present", not bad2,
          "missing/empty: %s" % ",".join(bad2))

    for cid, rel, want_sub in (
            ("2.8", "etc/sudoers.d/net", "sam ALL=(root) NOPASSWD: /usr/bin/python3 /usr/local/bin/net"),
            ("2.9", "etc/sudoers.d/sys", "sam ALL=(root) NOPASSWD: /usr/bin/python3 /usr/local/bin/sys")):
        f = rp(rel)
        text = read(rel)
        ok = bool(text) and want_sub in text
        detail = ""
        if f.exists():
            mode = stat.S_IMODE(f.stat().st_mode)
            ok = ok and mode == 0o440
            detail = "mode=%04o" % mode
        check(cid, "sudoers %s (0440, NOPASSWD)" % rel, ok, detail)
        if str(ROOT) == "/" and shutil.which("visudo"):
            try:
                r = subprocess.run(["visudo", "-cf", str(f)], capture_output=True,
                                   text=True, timeout=10)
                check(cid + "v", "visudo -cf %s" % rel, r.returncode == 0,
                      (r.stdout + r.stderr).strip().splitlines()[-1:] and
                      (r.stdout + r.stderr).strip().splitlines()[-1] or "")
            except Exception as exc:
                skip(cid + "v", "visudo -cf %s" % rel, str(exc))


# ----------------------------------------------------------------------
def check_cpu_zram():
    sec("3. CPU scaling & ZRAM")
    svc = read("etc/systemd/system/i9082-cpufreq.service")
    check("3.1", "i9082-cpufreq.service (schedutil, min 312000)",
          bool(svc) and "schedutil" in svc and "312000" in svc)
    if str(ROOT) == "/":
        gov = read("sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
        minf = read("sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq")
        check("3.1r", "runtime governor/min_freq", bool(gov) and gov.strip() == "schedutil"
              and bool(minf) and minf.strip() == "312000",
              "governor=%r min=%r" % (gov.strip() if gov else None, minf.strip() if minf else None))
    zsvc = read("etc/systemd/system/i9082-zram.service") or ""
    zsys = read("etc/sysctl.d/99-i9082-zram.conf") or ""
    zsys_nospace = zsys.replace(" ", "")
    check("3.2", "i9082-zram.service + sysctl (512M, lz4, swappiness=60, page-cluster=0)",
          "zram" in zsvc.lower() and "lz4" in (zsvc + zsys)
          and "vm.swappiness=60" in zsys_nospace and "vm.page-cluster=0" in zsys_nospace,
          "service_has_zram=%s sysctl=%s" % ("zram" in zsvc.lower(), bool(zsys.strip())))
    if str(ROOT) == "/":
        swaps = read("proc/swaps") or ""
        check("3.2r", "runtime zram swap active", "zram0" in swaps)


# ----------------------------------------------------------------------
def check_display_input():
    sec("4. Display, LXDE/VNC, input")
    dex = read("usr/local/bin/dex")
    dex_ok = bool(dex) and "x11vnc" in dex and "-noshm" in dex \
        and "/root/.Xauthority" in dex and "pkill -x" in dex and "stop" in dex
    dex_exec = exists("usr/local/bin/dex") and bool(os.access(rp("usr/local/bin/dex"), os.XOK)) \
        if str(ROOT) == "/" else exists("usr/local/bin/dex")
    check("4.1", "/usr/local/bin/dex (LXDE+x11vnc -noshm -auth /root/.Xauthority, pkill -x)",
          dex_ok and dex_exec, "missing_tokens=%s" % ",".join(has_all(dex or "", ["x11vnc", "-noshm", "/root/.Xauthority", "pkill -x", "stop"])))
    fb = read("etc/X11/xorg.conf.d/10-fbdev.conf") or ""
    check("4.2", "10-fbdev.conf (fbdev, Rotate CW, 800x480, no glamor/modesetting)",
          "fbdev" in fb and "CW" in fb and "800" in fb and "480" in fb
          and "glamor" not in fb and "modesetting" not in fb,
          "missing=%s" % ",".join(has_all(fb, ["fbdev", "CW", "800", "480"])))
    check("4.3", "20-touch-rotate.conf present (raw cyttsp ignored in Xorg)",
          exists("etc/X11/xorg.conf.d/20-touch-rotate.conf"))
    vol = read("usr/local/bin/i9082-volkeys.py") or ""
    vols = read("etc/systemd/system/i9082-volkeys.service") or ""
    check("4.4", "i9082-volkeys.py+service (event1, 0.45s double-tap)",
          "event1" in vol and "0.45" in vol and "volkeys" in vols)
    touch = read("usr/local/bin/i9082-touchpad.py") or ""
    touchs = read("etc/systemd/system/i9082-touchpad.service") or ""
    check("4.5", "i9082-touchpad.py+service (uinput, 1.4 axes, drag gap 0.35)",
          "uinput" in touch and "1.4" in touch and "0.35" in touch and "touchpad" in touchs)


# ----------------------------------------------------------------------
def check_wifi():
    sec("5. Wi-Fi, static IP, STA+P2P-GO hotspot, net panel")
    dpkg_status = read("var/lib/dpkg/status") or ""
    check("5.1", "official wpasupplicant package + .old minimal kept",
          exists("sbin/wpa_supplicant") and exists("usr/local/sbin/wpa_supplicant.old")
          and "Package: wpasupplicant" in dpkg_status)
    link = rp("etc/alternatives/iptables")
    target = os.readlink(str(link)) if link.is_symlink() else ""
    check("5.2", "iptables-legacy alternative", "iptables-legacy" in target,
          "alternatives target=%s" % target)
    dhcp = read("usr/local/sbin/i9082-dhcp") or ""
    check("5.3", "i9082-dhcp static 192.168.1.99/24 (+ .bak kept)",
          "192.168.1.99" in dhcp and "192.168.1.1" in dhcp
          and exists("usr/local/sbin/i9082-dhcp.bak"))
    hs = read("usr/local/bin/hotspot") or ""
    hs_conf = read("etc/default/sambian-hotspot") or ""
    ssid = None
    pass_len = None
    for line in hs_conf.splitlines():
        line = line.strip()
        if line.startswith("SSID="):
            ssid = line[5:].strip().strip('"').strip("'")
        if line.startswith("PASS="):
            pass_len = len(line[5:].strip().strip('"').strip("'"))
    check("5.4", "hotspot tool (P2P-GO, DIRECT-, dnsmasq, MASQUERADE, 192.168.49.1)",
          "192.168.49.1" in hs and "dnsmasq" in hs and "MASQUERADE" in hs
          and "sambian-hotspot" in hs and ("DIRECT-" in hs or "p2p-wlan0" in hs),
          "missing=%s" % ",".join(has_all(hs, ["192.168.49.1", "dnsmasq", "MASQUERADE", "sambian-hotspot"])))
    check("5.4b", "hotspot config SSID/PASS (DIRECT-, pass>=8)",
          bool(ssid) and ssid.startswith("DIRECT-") and pass_len is not None and pass_len >= 8,
          "SSID=%r PASS_len=%s" % (ssid, pass_len))
    net = read("usr/local/bin/net")
    first = net.splitlines()[0] if net else ""
    check("5.5", "/usr/local/bin/net panel (python3 stdlib, blue ANSI, bluetoothctl, menu)",
          first == "#!/usr/bin/python3" and "44;37" in (net or "")
          and "bluetoothctl" in (net or "") and "hotspot" in (net or ""))


# ----------------------------------------------------------------------
def check_quirks_notes():
    sec("6. Known quirks (informational)")
    skip("6.1", "no CONFIG_SYSVIPC / no nf_tables", "kernel-config property; covered by 4.1/5.2 usage")
    skip("6.2", "wlan0 MAC randomizes per boot", "handled by static IP (5.3)")
    skip("6.3", "keep lz4 zram / fbdev (no glamor)", "covered by 3.2 / 4.2")


def main(argv):
    global ROOT
    ap = argparse.ArgumentParser(description="Read-only check of pinned GT-I9082 rootfs configuration.")
    ap.add_argument("--root", default="/", help="rootfs tree to check (default: live /)")
    args = ap.parse_args(argv)
    ROOT = Path(args.root)

    check_partitions_boot()
    check_core_os()
    check_cpu_zram()
    check_display_input()
    check_wifi()
    check_quirks_notes()

    npass = nfail = nskip = 0
    for status, cid, label, detail in RESULTS:
        if status == "SEC":
            print("\n== %s ==" % label)
            continue
        if status == "PASS":
            npass += 1
        elif status == "FAIL":
            nfail += 1
        else:
            nskip += 1
        line = "[%-4s] %s %s" % (status, cid, label)
        if detail:
            line += " -- " + detail
        print(line)
    print("\nSUMMARY: pass=%d fail=%d skip=%d (root=%s)" % (npass, nfail, nskip, ROOT))
    return 1 if nfail else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
