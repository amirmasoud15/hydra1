#!/usr/bin/env python3
# GT-I9082 Debian: build a clean, light rootfs from a backup of the
# phone's system partition (p19), guided by a diff against the raw
# (stock) rootfs tarball shipped in this repository.
#
# What it does:
#   1. Indexes both tarballs (path, type, size, SHA-256 of contents,
#      link target, mode) in one streaming pass each.
#   2. Reports the differences: added / modified / deleted /
#      type-or-link-or-mode changes, plus device-identity files
#      (ssh host keys, machine-id) that differ from the raw rootfs.
#   3. Builds a NEW tarball from YOUR (custom) rootfs with the
#      runtime junk stripped (journal, apt caches/lists, temp files,
#      caches, __pycache__, the backup staging dir itself, swapfile,
#      lost+found contents). Everything else - your packages, config
#      edits, scripts in /usr/local/sbin, home directory files - is
#      kept byte-identical, and deletions relative to the raw rootfs
#      are honoured (they are simply absent from your tarball).
#      The result is an exact, lighter, clean ("raw") copy of your
#      running system, ready to pack with i9082-build-restore-zip.py.
#
# Usage (Windows/macOS/Linux, standard library only):
#   python3 i9082-diff-rootfs.py ORIG_ROOTFS.tar.gz CUSTOM_ROOTFS.tar [-o OUT.tar.gz]
#       [--report REPORT.txt] [--report-only] [--no-gzip] [--keep-all]
# Defaults: out=rootfs-clean.tar.gz (or .tar with --no-gzip),
#           report=rootfs-diff-report.txt.
#   --keep-all     build an exact copy of the custom tarball (no junk removal)
#   --report-only  only print/write the diff report, do not build output
#
# Inputs: ORIG is the raw rootfs tarball from this repo
# (debian-12.15-arm32v7-i9082-rootfs.tar.gz). CUSTOM is a backup tarball
# of the phone's p19 rootfs (tar or tar.gz), produced e.g. in Debian or
# streamed out of TWRP.

import argparse
import fnmatch
import hashlib
import io
import sys
import tarfile
from pathlib import Path

# Paths (normalised: no leading ./) whose CONTENTS are runtime junk and
# are stripped from the clean build. Directories themselves are kept.
# fnmatch '*' also matches '/', so patterns cover subdirectories too.
JUNK_PATTERNS = [
    "*/backup-now/*",            # backup staging dirs (incl. the tar being built from)
    "swapfile", "swapfile.*",    # generated swap files (recreated at boot)
    "lost+found/*",
    "var/log/journal/*",         # systemd journal (regenerated, bulky)
    "var/log/*.log",             # plain log files (clean/raw build)
    "var/cache/apt/archives/*.deb",
    "var/cache/apt/archives/partial/*",
    "var/cache/man/*",
    "var/cache/fontconfig/*",
    "var/lib/apt/lists/*",       # apt package lists (refreshed by apt-get update)
    "tmp/*",
    "var/tmp/*",
    "run/*",                     # on-disk copies are empty dirs; runtime content is recreated
    "*/.cache/*",                # per-user caches (root, sam, ...)
    "*/.local/share/Trash/*",
    "*/__pycache__/*",
    "*.pyc",
    "*.pyo",
]

IDENTITY_PATTERNS = [
    "etc/ssh/ssh_host_*",
    "etc/machine-id",
    "var/lib/dbus/machine-id",
]


def die(msg):
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(1)


def norm(name):
    while name.startswith("./"):
        name = name[2:]
    if name == ".":
        return ""
    return name.rstrip("/") if name != "/" else name


def is_junk(path):
    return any(fnmatch.fnmatch(path, pat) for pat in JUNK_PATTERNS)


def is_identity(path):
    return any(fnmatch.fnmatch(path, pat) for pat in IDENTITY_PATTERNS)


def entry_kind(m):
    if m.isdir():
        return "dir"
    if m.issym():
        return "symlink"
    if m.islnk():
        return "hardlink"
    if m.isfile():
        return "file"      # REGTYPE/AREGTYPE/sparse regular files
    return "other"


def copy_fileobj(src, dst, buf=1024 * 1024):
    while True:
        chunk = src.read(buf)
        if not chunk:
            return
        dst.write(chunk)


def index_tarball(path, label):
    """One streaming pass: path -> (kind, size, sha256, linkname, mode)."""
    idx = {}
    total = 0
    count = 0
    try:
        tf = tarfile.open(str(path), "r|*")
    except Exception as exc:
        die("cannot open %s tarball %s (%s)" % (label, path, exc))
    with tf:
        for m in tf:
            count += 1
            if count % 10000 == 0:
                print("  %s: indexed %d entries..." % (label, count))
            p = norm(m.name)
            if p == "":
                continue
            kind = entry_kind(m)
            if kind == "file":
                h = hashlib.sha256()
                fobj = tf.extractfile(m)
                if fobj is not None:
                    while True:
                        chunk = fobj.read(1024 * 1024)
                        if not chunk:
                            break
                        h.update(chunk)
                idx[p] = (kind, m.size, h.hexdigest(), "", m.mode)
                total += m.size
            elif kind in ("symlink", "hardlink"):
                link = norm(m.linkname) if kind == "hardlink" else m.linkname
                idx[p] = (kind, 0, "", link, m.mode)
            elif kind == "dir":
                idx[p] = (kind, 0, "", "", m.mode)
            else:
                idx[p] = (kind, m.size, "", m.linkname, m.mode)
    print("  %s: %d entries, %d bytes of regular files" % (label, len(idx), total))
    return idx, total


def diff_indexes(orig, custom):
    added, deleted, modified, type_changed, link_changed, mode_changed = [], [], [], [], [], []
    for p in sorted(set(custom) - set(orig)):
        added.append(p)
    for p in sorted(set(orig) - set(custom)):
        deleted.append(p)
    for p in sorted(set(orig) & set(custom)):
        o, c = orig[p], custom[p]
        if o[0] != c[0]:
            type_changed.append(p)
        elif c[0] == "file" and (o[1] != c[1] or o[2] != c[2]):
            modified.append(p)
        elif c[0] in ("symlink", "hardlink") and o[3] != c[3]:
            link_changed.append(p)
        elif o[4] != c[4]:
            mode_changed.append(p)
    return added, deleted, modified, type_changed, link_changed, mode_changed


def build_clean(custom_path, orig_idx, custom_idx, out_path, gzip_out, keep_all, level=6):
    """Second streaming pass over the custom tarball: copy kept entries."""
    # Hardlink targets that are junk-stripped but still needed by kept links.
    needed_targets = set()
    for p, (kind, _size, _sha, link, _mode) in custom_idx.items():
        if kind == "hardlink" and not (keep_all or is_junk(p)) and is_junk(link):
            needed_targets.add(link)
    target_cache = {}

    kept = set()
    kept_bytes = 0
    dropped = 0
    built_count = 0
    mode_out = "w:gz" if gzip_out else "w"
    with tarfile.open(str(custom_path), "r|*") as tf, \
            tarfile.open(str(out_path), mode_out, compresslevel=level) as out:
        for m in tf:
            built_count += 1
            if built_count % 10000 == 0:
                print("  building: %d entries..." % built_count)
            p = norm(m.name)
            if p == "":
                out.addfile(m)
                continue
            kind = entry_kind(m)
            if not keep_all and is_junk(p):
                dropped += 1
                if p in needed_targets and kind == "file":
                    fobj = tf.extractfile(m)
                    target_cache[p] = fobj.read() if fobj is not None else b""
                continue
            if kind == "hardlink":
                target = norm(m.linkname)
                if target not in kept and target in target_cache:
                    data = target_cache[target]
                    m2 = tarfile.TarInfo(m.name)
                    m2.type = tarfile.REGTYPE
                    m2.mode = m.mode
                    m2.mtime = m.mtime
                    m2.uid, m2.gid = m.uid, m.gid
                    m2.uname, m2.gname = m.uname, m.gname
                    m2.size = len(data)
                    out.addfile(m2, io.BytesIO(data))
                    kept_bytes += len(data)
                    print("  note: hardlink %s -> junk-stripped %s materialised as copy" % (p, target))
                else:
                    out.addfile(m)
            elif kind == "file":
                fobj = tf.extractfile(m)
                out.addfile(m, fobj)
                kept_bytes += m.size
            else:
                out.addfile(m)
            kept.add(p)
    return kept, kept_bytes, dropped


def main(argv):
    ap = argparse.ArgumentParser(description="Diff a custom rootfs backup against the raw rootfs and build a clean, light copy.")
    ap.add_argument("orig", help="raw (stock) rootfs tarball from this repo")
    ap.add_argument("custom", help="your p19 rootfs backup tarball (.tar or .tar.gz)")
    ap.add_argument("-o", "--out", default=None, help="output tarball (default: rootfs-clean.tar.gz / .tar)")
    ap.add_argument("--report", default="rootfs-diff-report.txt", help="diff report text file")
    ap.add_argument("--report-only", action="store_true", help="only write the diff report")
    ap.add_argument("--no-gzip", action="store_true", help="write uncompressed .tar output")
    ap.add_argument("--keep-all", action="store_true", help="do not strip junk (exact copy)")
    ap.add_argument("--level", type=int, default=6, help="gzip level 1-9 for output (1 = fastest/lightest, for on-phone runs)")
    args = ap.parse_args(argv)

    if not 1 <= args.level <= 9:
        die("--level must be 1..9")
    orig_path = Path(args.orig)
    custom_path = Path(args.custom)
    if not orig_path.is_file():
        die("orig (raw) rootfs tarball not found: %s" % orig_path)
    if not custom_path.is_file():
        die("custom rootfs backup not found: %s" % custom_path)
    out_path = Path(args.out) if args.out else Path(
        "rootfs-clean.tar" if args.no_gzip else "rootfs-clean.tar.gz")
    if not args.report_only:
        for other in (orig_path, custom_path):
            if out_path.resolve() == other.resolve():
                die("output would overwrite input: %s" % out_path)

    print("indexing raw rootfs...")
    orig_idx, orig_total = index_tarball(orig_path, "orig")
    print("indexing custom rootfs...")
    custom_idx, custom_total = index_tarball(custom_path, "custom")
    for label, idx in (("orig", orig_idx), ("custom", custom_idx)):
        if "etc/debian_version" not in idx:
            die("%s tarball has no etc/debian_version - not a Debian rootfs" % label)

    added, deleted, modified, type_changed, link_changed, mode_changed = \
        diff_indexes(orig_idx, custom_idx)
    added_junk = [p for p in added if is_junk(p)]
    added_real = [p for p in added if not is_junk(p)]
    identity = sorted(p for p in added_real + modified if is_identity(p))

    lines = []
    def section(title, items):
        lines.append("")
        lines.append("%s (%d)" % (title, len(items)))
        lines.append("-" * len(title) + " " + "-" * max(0, len(str(len(items))) - 1))
        for it in items:
            lines.append("  " + it)
    lines.append("rootfs diff report")
    lines.append("orig (raw):   %s" % orig_path)
    lines.append("custom:       %s" % custom_path)
    lines.append("extracted regular-file bytes: orig=%d custom=%d" % (orig_total, custom_total))
    section("ADDED in custom (kept in clean build)", added_real)
    section("ADDED in custom but junk (stripped in clean build)", added_junk)
    section("MODIFIED in custom", modified)
    section("TYPE CHANGED in custom", type_changed)
    section("LINK TARGET CHANGED in custom", link_changed)
    section("MODE-ONLY CHANGED in custom", mode_changed)
    section("DELETED from custom (absent vs raw)", deleted)
    section("DEVICE IDENTITY files (kept; differ from raw)", identity)
    report_text = "\n".join(lines) + "\n"

    summary = ("orig %d entries / %d bytes; custom %d entries / %d bytes\n"
               "added %d (junk %d), modified %d, deleted %d, type-changed %d, "
               "link-changed %d, mode-only %d"
               % (len(orig_idx), orig_total, len(custom_idx), custom_total,
                  len(added), len(added_junk), len(modified), len(deleted),
                  len(type_changed), len(link_changed), len(mode_changed)))
    print(summary)

    kept = kept_bytes = dropped = None
    if not args.report_only:
        print("building clean rootfs (%s)..." % ("keep-all" if args.keep_all else "junk-stripped"))
        kept, kept_bytes, dropped = build_clean(
            custom_path, orig_idx, custom_idx, out_path,
            gzip_out=not args.no_gzip, keep_all=args.keep_all, level=args.level)
        saved = custom_total - kept_bytes
        print("PASS: %s" % out_path)
        print("  entries kept: %d, junk-stripped: %d" % (len(kept), dropped))
        print("  regular-file bytes: custom=%d clean=%d (saved %d, %.1f%%)"
              % (custom_total, kept_bytes, saved,
                 100.0 * saved / custom_total if custom_total else 0.0))
        print("  archive file size: %d bytes" % out_path.stat().st_size)
        report_text += ("\nclean build: %s\nentries kept: %d, junk-stripped: %d\n"
                        "regular-file bytes: custom=%d clean=%d (saved %d)\n"
                        % (out_path, len(kept), dropped, custom_total, kept_bytes, saved))

    report_path = Path(args.report)
    report_path.write_text(report_text, encoding="utf-8")
    print("report: %s" % report_path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
