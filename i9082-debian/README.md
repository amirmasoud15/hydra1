# GT-I9082 Debian ARMhf artifact set

Target: **Samsung GT-I9082 (not GT-I9082L)**  
Status: **artifact preparation and static/mock verification completed; installation and hardware boot validation are not completed.**

The supplied identifier/layout is `410a989a94421100`; it has not been independently verified on a physical device. No flashing, partition write, or hardware boot test has been performed by this artifact preparation.

## Files

- `debian-12.15-arm32v7-i9082-rootfs.tar.gz` — Debian 12.15 ARM32v7/armhf root filesystem with a generic rescue init, ARM kmod tools, the kernel modules, and versioned boot files. Its boot files were refreshed with the rebuilt kernel and DTB.
- `zImage-6.12.121-i9082-zhaf-ge369d2554802-dirty` — rebuilt ARM zImage.
- `zImage-dtb` — the zImage above followed by the complete GT-I9082 DTB. This combined file is for downstream packaging/testing only and is **not** a separately validated flashable image.
- `bcm28155-samsung-i9082.dtb` — rebuilt GT-I9082 device tree blob with the clean command line in `/chosen/bootargs`.
- `initramfs-i9082.cpio.gz` — minimal static ARM BusyBox rescue initramfs with a 480×800 black PPM canvas and centered Debian swirl. Its `/dev/fb0` renderer handles 16/24/32-bpp pixels, framebuffer stride, offsets, and bounds checks. It logs boot status to kmsg. Built on the `boot-anim-v4.img` template, it boots the internal p19 Debian root (mount read-write, then a light Debian-identity + executable-init check before `switch_root` to the rootfs PID 1 script); microSD is never used; no clean-extraction marker is required for booting p19. In bootloader charger mode (`androidboot.mode=charger`/`lpcharge=1`, or — because this bootloader does not pass those params to our kernel image — when the battery reports `Charging`) `init` instead runs the ramdisk `/charge-mode` loop and never mounts p19; holding POWER for 3 s in that loop continues into the OS, charger removal powers off.
- `boot-i9082-debian-6.12.121.img` — Android boot image v0 containing `zImage-dtb` and the initramfs, packed with the exact SBL offsets and clean cmdline. Size: **7,450,624 bytes**, below the **8,388,608-byte** KERNEL limit. Its kernel payload, header addresses and cmdline are identical to `boot-anim-v4.img`; the ramdisk differs only by a charger-mode gate in `init` plus the static `/charge-mode` binary, giving offline charging straight after the kernel (see "Offline charging" below), and a systemd `switch_root` branch: since out48 systemd is preinstalled on the rootfs, so the first boot already switches to systemd as PID 1 (see "Fuller rootfs, no busybox (out48)" below); the manual PID 1 remains available via the `/root/.i9082-manual-init` marker. The ramdisk manual script no longer starts udevd by hand (systemd mode runs it as a service; manual mode keeps explicit module loads). The tracked `boot-anim-v4.img` file itself is unchanged.
- `GT-I9082-Debian-12.15-Kernel-6.12.121-TWRP.zip` — TWRP shell installer containing the boot image and rootfs archive. It checks device identity and both embedded SHA-256 hashes before writing, preserves/creates the stock KERNEL backup, stages and validates rootfs extraction, and writes only `/dev/block/mmcblk0p5` as the boot target.
- `GT-I9082-Restore-Stock-Boot-TWRP.zip` — TWRP shell rollback containing only the recovery backend. It verifies `/sdcard/stock_boot_backup_before_debian.img` and its `.sha256` sidecar before restoring that backup to p5, then verifies the restored partition hash.
- `GT-I9082-Debian-Boot-Only-TWRP.zip` — boot-only TWRP installer containing only `boot-i9082-debian-6.12.121.img`; it flashes only `/dev/block/mmcblk0p5` (with the stock-backup guard) and verifies the written partition by SHA-256 readback; it does not touch p19/rootfs.
- `kernel.config` — configuration used for the rebuild.
- `los23.2-local.patch` — local source changes used for this build, including the clean DTB bootargs.
- `KERNEL_CONFIG_AUDIT.md` — requested option audit and command-line configuration notes.
- `FLASH_INSTRUCTIONS.md` — TWRP and manual flashing/rollback instructions, including mandatory stock-boot backup and protected-partition warnings.
- `SHA256SUMS` — checksums for all other files in this directory.

The kernel release is `6.12.121-i9082-zhaf-ge369d2554802-dirty`; the `dirty` suffix reflects the local source edits recorded in the patch.

## Distribution

These artifacts are distributed through the `arena/e1732665-hydra1` branch in `amirmasoud15/hydra1`. The GitHub draft release is not used for distribution of these branch-pushed files and has not been modified.

## Root filesystem contents and limitations

The foundation is the official `debuerreotype/docker-debian-artifacts` Bookworm `dist-arm32v7` rootfs (`bookworm/oci/blobs/rootfs.tar.gz`, Git blob `6a6c99c160eceaa175f78d82d1178508a3cc3de9`). The downloaded base archive was 44,241,637 bytes with SHA-256 `766fc48bba9e646f0893b8fb21c8c4ca716cc5619338ad7c38029678c716ec16`.

The staged rootfs adds:

- `/init` and `/usr/sbin/init`: a generic rescue-shell init that mounts proc, sysfs, devtmpfs, and tmpfs.
- Hostname `i9082-debian` and static console/device nodes.
- A static ARMv7 hard-float `/usr/bin/kmod`, with `depmod`, `insmod`, `lsmod`, `modinfo`, `modprobe`, and `rmmod` links in `/usr/sbin`.
- 53 compiled modules and depmod-generated indexes under `/usr/lib/modules/6.12.121-i9082-zhaf-ge369d2554802-dirty` (also accessible through `/lib/modules`).
- Versioned `zImage` and DTB files under `/boot`, refreshed with the clean-cmdline rebuild.

Since out48 this is a **fuller rootfs**: the minimal Bookworm base (88 packages) plus a cleanly merged set of 68 Debian 11 armhf packages (156 packages total, ~43 MB more installed) — systemd + systemd-sysv, udev, dbus, libpam-systemd, kmod, procps, iproute2, iputils-ping, OpenSSH client/server/sftp, curl, wget, nano, vim-tiny (with `vi`/`ex`/`editor` alternatives), less, isc-dhcp-client and unzip, with properly merged dpkg status, accounts and alternatives. It is **busybox-free** (the rootfs `/usr/local/sbin/busybox` was removed; the Wi-Fi/config/boot scripts were rewritten to iproute2, dhclient, kmod and procps, NTP is the small Python helper `i9082-ntp`, and poweroff/reboot go through `i9082-poweroff`). The Bullseye binaries run against the Bookworm libraries (one version-name shim was needed for libtinfo, see out48 notes); run `i9082-essential` once online to upgrade everything to clean Bookworm versions and add htop/rsync/git/xz-utils/file/dosfstools. No desktop is included. SSH host keys are generated on the phone at first systemd-modules boot — no donor keys are shipped.

## Integrated Sambian addon (wizard only; no desktop)

The rootfs ships the `i9082-desktop.zip` addon pre-installed (SHA-256 `3f8d1bf17de35c724c7bad29514a992fa9d7529b7a6a290df172a2cb2c815753`): static ARM `wpa_supplicant`/`wpa_cli` and the `wifi`, `deb`, `i9082-info`, `i9082-setup`, `i9082-config`, `i9082-services`, `i9082-boost` scripts in `/usr/local/sbin` (out48 removed the addon's static `busybox` from the rootfs and rewired the scripts to real Debian tools) (with `/usr/bin` symlinks for `i9082-info`, `i9082-setup`, `i9082-config`, `deb`, `wifi`), the login status hook appended to `/etc/bash.bashrc`, and that addon's `brcmfmac4334-sdio.bin`/`.txt` firmware in `/usr/lib/firmware/brcm` (the Bluetooth `.hcd` patch is unchanged). No desktop is included or offered (LXDE is not bundled and cannot be installed from the wizard); SSH is not installed automatically; the Sambian setup wizard (manual only: run `deb` at the shell; it no longer auto-starts at login) only collects root password, user, timezone and hostname (plus optional Wi-Fi) and then leaves a shell, and the login status screen is Sambian-branded. `i9082-setup server` remains available manually for the SSH server only. One TWRP flash of the installer ZIP therefore produces a ready-to-configure Debian system on p19.

## Clean-extraction and target rules

The installer writes a rootfs provenance file, `/etc/i9082-debian-rootfs.sha256`, after a successful staged extraction and init check. Its value is the rootfs archive SHA-256:

```text
711f7820e482b4ffa8617624e2998e1da275dca40586a51b1cca05f48c851201
```

An existing root is reused only when that marker (SHA-256 equal to this archive) and an executable init are present, and it is then reused as-is. An empty ext4 p19 (apart from `lost+found`) installs fresh. Any other non-empty p19 is automatically formatted by the installer: after a successful read-only listing, every top-level entry (including `lost+found` and dotfiles) is cleared, and emptiness and free space are rechecked before the staged rootfs is copied. Emptiness and the pre-format listing use `ls -a` (the BusyBox 1.21 `ls` in TWRP 2.8.6 has no `-A` option); a failing `ls` aborts before anything is deleted. New installations require at least 512 MiB free on the target after formatting and at least 192 MiB free in recovery `/tmp` for staging.

The boot initramfs follows the `boot-anim-v4.img` template: it plays the animation frames, mounts `/dev/mmcblk0p19` read-write, verifies `/etc/debian_version` and an executable init, refreshes `usb-serial.sh`/`osk.py` into `/root`, and `switch_root -c /dev/tty0` to `/bin/sh /root/i9082-usb-serial.sh` as PID 1 (no clean-extraction marker is required to boot p19). If p19 cannot be mounted or fails validation, it logs to kmsg and waits; microSD is never used for the root filesystem. p19 is **never** a boot-image target. The boot writer accepts only `/dev/block/mmcblk0p5`.

The protected internal partitions are p1/p4 (cal/RF_CAL), p6 (RECOVERY), p7 (modem), p9/p10 (SBL1/SBL2), p11 (PARAM), p17 (efs), p18 (cache/CSC), p20 (HIDDEN), and p21 (userdata). They are never boot targets.

## Kernel and device-tree notes

- Source: `los23.2`, commit `e369d2554802f99ec357a4e8c9f68615c0ba8852`.
- Toolchain: GCC 14.2.0 and GNU binutils 2.40; Zig 0.14.1/musl was used for the static ARM utilities.
- `CONFIG_ARCH_MULTIPLATFORM=y` was retained as requested.
- `CONFIG_CMDLINE=""`; no root partition or legacy memory argument was guessed.
- The final configuration uses `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_FROM_BOOTLOADER=y`, with `CMDLINE_EXTEND` disabled, so bootloader arguments take precedence instead of being appended to the DTB arguments.
- The GT-I9082 DTB `/chosen/bootargs` is `console=ttyS0,115200n8 earlycon rootwait`; the boot image cmdline (taken from `boot-anim-v4.img`) is `console=ttyS0,115200n8 earlycon rootwait quiet loglevel=0 vt.global_cursor_default=0 logo.nologo`.
- The DTB identifies `Samsung Galaxy Grand Duos (GT-I9082)` and retains `stdout-path = "serial0:115200n8"`.
- Legacy `vc-cma-mem`, `mem=832M@...`, `androidboot.*`, and `buildvariant` arguments are not used. The DTB does **not** contain a Debian root-device argument; the initramfs discovers the root instead.

## Verification performed

- Base and final gzip archives passed integrity checks and were extracted again.
- The base contained 694 ELF files; all were ARM and hard-float ABI.
- The final rootfs archive preserved numeric ownership and its symlink set matched the staging rootfs; no host-specific symlink target was introduced.
- The ARM kmod utility is a static, non-PIE ELF32 ARM hard-float executable with no dynamic interpreter.
- The minimal BusyBox includes `uname` and is a static, non-PIE ELF32 ARM hard-float executable with no dynamic section; the initramfs contains root-owned device nodes and the required applet links.
- The splash renderer is a static ARM hard-float executable without an interpreter. The embedded PPM is binary P6, 480×800, with a black background and centered swirl; framebuffer arithmetic and pixel bounds are checked in source.
- All 53 modules and depmod indexes were installed; `modules.dep`, aliases, symbols, and binary indexes are present.
- The DTB was decompiled and checked for the exact GT-I9082 model and clean bootargs.
- The final kernel was rebuilt from `los23.2` at `e369d2554802f99ec357a4e8c9f68615c0ba8852` plus `los23.2-local.patch` with GCC 14.2.0 and GNU binutils 2.40 (the `vmlinux` banner records both). Its configuration is the tracked baseline with `CONFIG_FB=y`/`CONFIG_FB_DEVICE=y` enabled (DRM/Kona and `CONFIG_INIT_STACK_ALL_ZERO=y` retained) plus the USB gadget/network set enabled as built-ins — `CONFIG_USB_GADGET=y`, `CONFIG_USB_DWC2=y` with `CONFIG_USB_DWC2_DUAL_ROLE=y`, `CONFIG_CONFIGFS_FS=y`, `CONFIG_USB_CONFIGFS=y` with `SERIAL`/`ACM`/`NCM`/`ECM`/`RNDIS` all `=y`, `CONFIG_NET=y`, `CONFIG_INET=y`, `CONFIG_UNIX=y`, `CONFIG_PACKET=y`, `CONFIG_TTY=y`, `CONFIG_UNIX98_PTYS=y`, `CONFIG_DEVTMPFS=y` and `CONFIG_DEVTMPFS_MOUNT=y` — each verified still `=y` after `olddefconfig` with the cross GCC 14.2.0; the rootfs was repacked by streaming the previous archive and replacing only the `/boot` payloads and module tree (plus `modprobe` lines in the rescue `/init` loading the touchscreen (`CONFIG_TOUCHSCREEN_CYTTSP4_BAFFIN=m`), WiFi (`brcmfmac`), Bluetooth (`hci_uart`/`btbcm`), USB HID/storage, thermal, sensors, headset/haptics, audio (`bcm-capri-caph`), FM radio, GPS and rfkill modules at boot — the rescue init has no udev/systemd module autoloading — and the BCM4334 firmware/NVRAM/Bluetooth patch files under `/usr/lib/firmware/brcm`, preserving every other entry's metadata and contents, including the static device nodes.
- `vmlinux`, `Image`, and `zImage` linked successfully with GNU binutils.
- `zImage-dtb` was checked byte-for-byte as zImage followed by DTB.
- The boot image passed an independent header/payload check: `ANDROID!` magic, header v0, exact SBL addresses/offsets, clean cmdline, exact kernel/ramdisk payloads, and size below 8 MiB. `unpackbootimg` payload comparisons also passed.
- Both TWRP ZIPs passed `unzip -t`; their extracted shell backends and dummy `updater-script` passed `sh -n`. ZIP payload hashes match the standalone boot image and rootfs archive.
- Isolated mock recovery tests passed for valid installation and restore, marked-root reuse, empty p19 installation, mounted-p19 refusal, GT-I9082L identity rejection, and embedded-hash mismatch refusal; the `ls -a` emptiness/format decision was additionally logic-tested in isolation with a mock `ls` that rejects `-A` (empty, `lost+found`-only, hidden-file, normal-file, `ls`-failure, reusable, and old-marker cases; the format loop removed all top-level entries including `lost+found`, and an `ls` failure aborted before any deletion with contents verified untouched). These are not hardware tests.
- Mock initramfs control-flow tests (fake root, mocked mounts, forced `switch_root` failure) passed for absent devices with bounded framebuffer/root waits, p19 read-write boot, p19 mount failure staying in rescue, and missing-framebuffer handling, for the earlier inspection-mount init; the current anim-template initramfs init and PID 1 script are syntax-checked and statically reviewed, with the installer/boot/ZIP hashes re-verified. TWRP free-space helper tests for old BusyBox `df`/`stat` variants also passed. These are static/mock validations, not ARM runtime or hardware tests.

## boot-anim-v4 provenance and animated boot

`boot-anim-v4.img` (SHA-256 `25b30074d9bffe06707edc9d5920688830ab9c4ef9bee4270b4395908cd45f39`) is the user-supplied boot image this set is now built from: its kernel payload is byte-identical to the tracked `zImage-dtb` (SHA-256 `163db446070b2a27c22ce22ffd53e88f9d0670e04831ee16b308c3b900515db7`), so the kernel itself is unchanged. The shipped `boot-i9082-debian-6.12.121.img` reuses that exact kernel payload and cmdline (note `quiet loglevel=0` hides kernel messages on the console; the ring buffer/`dmesg` and `/dev/kmsg` still work). The initramfs keeps the 19-frame `anim/f00.raw`..`f18.raw` sequence from `boot-anim-v4.img` and plays it on `/dev/fb0` before the static Debian splash; `usb-serial.sh` and `osk.py` ship in the initramfs and are refreshed into `/root` at boot. After `switch_root`, the refreshed `/root/i9082-usb-serial.sh` runs as PID 1 (updated from the anim original for the minimal rootfs: explicit module autoload instead of udevd, supervised Perl keyboard instead of the python one). It brings up a USB CDC-ACM serial gadget shell in the background when the gadget core binds, and starts the on-screen keyboard + tty1 login shell. The keyboard is the default `/usr/local/sbin/i9082-osk` (pure Perl, `perl-base` from the minimal base — works on a fresh install with no package installation; the legacy `/root/i9082-osk.py` is only a fallback when `python3` is present) and is supervised by the PID 1 script (restarted automatically if it exits; it waits for `/dev/uinput` instead of dying, probes the touchscreen via `EVIOCGABS` as a fallback to sysfs capability parsing, and logs its startup stages to `/root/osk.log`), so it is present at the login prompt and throughout the first-boot wizard. Bluetooth still needs the Debian `bluez` userspace (`btattach`/`bluetoothctl`) for full protocol use; the kernel drivers and the BCM4334 patch firmware are in place.

## Offline charging (ramdisk, straight after the kernel)

The bootloader always loads the kernel in charger mode on this phone (stock LPM does the same); what matters is that no OS comes up afterwards. With the phone off and a charger plugged in, the bootloader passes `androidboot.mode=charger` / `lpcharge=1`, and the initramfs `init` now branches immediately after mounting proc/sys/devtmpfs: it runs the static ARM `/charge-mode` binary (supervised by `init`) and never plays the boot animation, mounts p19, or enters the rootfs. The screen shows a small `CHARGING` line and the battery percentage, blanks after about 8 seconds, and a power-button press only re-shows it — it never boots the OS. Unplugging the charger powers the phone off. A normal (unplugged or power-button) boot is unaffected: `init` continues through the original anim-template flow verbatim, and the rootfs Python charge loop from out45 remains only as a second line of defence. This ramdisk behaviour is host-verified (kernel/header/cmdline byte-identical to `boot-anim-v4.img`, ramdisk delta limited to `init` + `/charge-mode`); on-device confirmation is still pending. Flashing the out45 boot image (or `boot-anim-v4.img`) restores the previous behaviour.

## Optional systemd mode (out47)

By default the phone still boots the manual PID 1 script (no systemd), exactly as before. systemd support is prepared as an opt-in second step, because the systemd/udev/dbus packages cannot be baked into the rootfs from the build environment and must be fetched on the device itself:

1. Flash the full out47 ZIP (rootfs additions: `i9082-modules`, `i9082-usb-serial`, `i9082-systemd` scripts plus their unit files; nothing existing changed). Boot once — behaviour is identical to out46 because systemd is not installed yet.
2. Connect Wi-Fi (`wifi "HYDRAS" "33159986"`) and run `i9082-systemd`. It runs `apt-get update` and installs `systemd systemd-sysv udev dbus procps`, then enables `i9082-modules`, `i9082-osk`, `i9082-usb-serial` and `getty@tty1`. This needs network and a few tens of MB free on p19.
3. Reboot (`i9082-poweroff reboot`; on out47 installations `sync; /usr/local/sbin/busybox reboot -f`). Since out48 systemd is already preinstalled and this on-device install step is unnecessary — see "Fuller rootfs, no busybox (out48)" below. The ramdisk init now finds `/lib/systemd/systemd` on the rootfs and switches to it as PID 1: modules load via `i9082-modules` (udev modalias autoload also runs), the edited keyboard runs as the `i9082-osk` service (systemd-supervised), the USB serial shell is the `i9082-usb-serial` service, and tty1 auto-logs in root (same straight-to-shell behaviour as the manual init). Offline charging is unaffected — the ramdisk gate runs before the `switch_root`. `poweroff`/`reboot`/`systemctl` then work normally.

Rollback is built in and does not need a reflash of the rootfs: create `/root/.i9082-manual-init` (from any shell) and reboot to return to the manual PID 1, or flash the out46/out45 boot-only ZIP — the manual boot resumes even with systemd installed on p19. The kernel already carries the cgroup/namespace/seccomp options systemd needs, and all boot/rootfs deltas are host-verified (ramdisk: `init` tail only; rootfs: 12 added files, zero changed); the first on-device systemd boot is still pending user testing.

## Fuller rootfs, no busybox (out48)

out48 (installer v39) makes the out47 systemd flow the default and removes busybox from the rootfs:

- **First boot is already systemd.** The rootfs ships systemd/udev/dbus preinstalled (merged from a fresh Debian 11 armhf download, `nascs/debian11_armhf_rootfs`, into the Bookworm base with a regenerated dpkg database — no desktop, no donor SSH host keys, no donor kernel modules; our 53 modules and BCM4334 firmware remain authoritative). The unchanged ramdisk gate finds `/lib/systemd/systemd` and execs it as PID 1; `i9082-modules`, `i9082-osk` and `i9082-usb-serial` run as services exactly as in out47, and tty1 auto-logs in root. A udev override (`80-net-setup-link.rules` → `/dev/null`) keeps kernel names (`wlan0`) instead of predictable interface names.
- **Manual PID 1 fallback unchanged.** `touch /root/.i9082-manual-init` + reboot returns to the manual init script; flashing the out45/out46/out47 boot-only ZIP also restores the previous behaviour. The ramdisk charger gate ahead of any rootfs boot is untouched, and offline charging still never boots the OS.
- **No busybox in the rootfs.** `/usr/local/sbin/busybox` and `udhcpc.script` are gone. `wifi`, `i9082-config`, `i9082-services` and `i9082-info` now use iproute2 (`ip`), `dhclient`, coreutils `timeout`, kmod `modprobe`, procps `pidof` and a tiny pidof+kill helper; clock sync is `/usr/local/sbin/i9082-ntp` (a small Python NTP client); `i9082-poweroff` handles shutdown/reboot under both PID 1s (`systemctl`, or `systemctl --force --force`/SysRq in manual mode). The static busybox inside the rescue initramfs is unchanged (it is the bootloader-side recovery shell, not part of the installed system).
- **Extras:** run `i9082-essential` once Wi-Fi is up to upgrade the shipped Bullseye packages to Bookworm and install xz-utils, file, dosfstools, htop, rsync and git, then reboot.
- **Sizes/hashes (out48):** rootfs `d53282437311b1012b5ca3da2405a1babad7a9a668dbc1b1e67e9fd065ce834d` (89,346,188 bytes), boot `e15265a6b9c4cec8515a303b430c8e524f755f09cd8ecb3c1ad71df1644f33f7`, full ZIP `1ec516485e7765f8c1f42c34c6d1861138bb0f119aeea174f9db4e55669a588e` (96,825,098 bytes; the ZIP is installed-size ~43 MB over out47 and compresses poorly because the installer stores files uncompressed). Host verification: kernel/header/cmdline byte-identical to `boot-anim-v4.img`; ramdisk delta vs out47 limited to `usb-serial.sh` (manual udevd start removed); dpkg `Depends:` audit over all 156 packages clean; ELF soname and symbol-version closure over the whole rootfs clean (including the libtinfo version-name shim: bookworm `NCURSES6_TINFO_6.2.20211010` renamed to `NCURSES6_TINFO_6.2.current` in libtinfo/libtic and the six bookworm consumers, with their md5sums regenerated); installer script passes `sh -n`. First on-device boot of the merged rootfs is still pending user testing — if systemd mode misbehaves, the manual-init marker or an older boot-only ZIP restores the previous behaviour without reflashing the rootfs.

### out49 fixes (charger detection, systemd networking)

Device testing of out48 showed the charger gate never fired (this bootloader does not pass `androidboot.mode=charger`/`lpcharge=1` to our kernel image, so charger boots fell through to a full OS boot) and that the `bash.bashrc` login hook still launched `i9082-services` under systemd, starting a second `wpa_supplicant` and a manual `sshd` that collided with `ssh.service` on port 22. out49 (installer v40) fixes both:

- The ramdisk gate now also triggers when `/sys/class/power_supply/battery/status` is `Charging` (checked after the cmdline patterns). `/charge-mode` was rebuilt: short power presses only re-show the charging screen (as before), holding POWER for 3 s exits with code 42 and `init` continues into the OS, and a full battery counts as charger-present. When the phone is unplugged at boot (status `Discharging`) there is no gate and no delay. The kernel/header/cmdline are still byte-identical to `boot-anim-v4.img`; the ramdisk delta vs out48 is `init` (gate block) + `/charge-mode` only.
- The login hook now runs `i9082-services` only when systemd is not PID 1 (`/run/systemd/system` absent). Under systemd, the new `i9082-netboot.service` does the boot-time network bring-up (p19 resize once, saved-config Wi-Fi via `wpa_supplicant` + `/usr/local/sbin/i9082-dhcp`, NTP) and `ssh.service` is the only sshd. The ssh drop-in additionally runs `ssh-keygen -A` and creates `/run/sshd` in `ExecStartPre`, and `etc/tmpfiles.d/i9082-sshd.conf` covers the privsep directory.
- `i9082-dhcp` (new) is the shared DHCP path for `wifi`, `i9082-config` and `i9082-netboot`: stale pidfile cleanup, three `dhclient` attempts, resolv.conf repair from the lease, and a verbose diagnostic attempt appended to `/root/wifi-diag.log` on failure.

Hashes (out49): rootfs `82814947bfd5143520cc95581d864b42aa27f486ca686ce199bd761685b4b76b`, boot `ea0e3800a962da3f644d1490093fc78d442fde442c200aeec3191f4f24587959`, full ZIP `234b435093ff01172c93890f2d1c69b4b7ca9a7cfe072bd437ef5667ef92c7b0`, boot-only ZIP `c577cacc3c8f7317869a69e90cfc326a7c7b8dd890f3843a2b30e3da76e91e03`.

**out50 fix:** the out48 merge deduplication dropped the merged-usr compatibility symlinks `./bin`, `./lib`, `./sbin` (they canonically collide with `./usr/bin` etc.), so `switch_root` could not exec `/bin/sh`, systemd units using `/bin/sh` or `/sbin/agetty` could not run, and the ELF interpreter path `/lib/ld-linux-armhf.so.3` was dangling — symptom: `switch_root: can't execute '/bin/sh'`. out50 restores the three symlinks exactly as in out47 (rootfs delta vs out49 is only those additions) and the ramdisk now execs the canonical `/usr/lib/systemd/systemd` / `/usr/bin/sh` paths. Hashes (out50, installer v41): rootfs `24ba5255887329bdd3b3c562facf6c0e595c52eb8d5ef483f48b6867a3a970ae`, boot `54a5a9795cea081f2ad9348a4f66383623ab431da7709f74963123a09cda2225`, full ZIP `2e9340d9a0311d33f549dde5b03839a9099962feb915087ddfa46144e149d340`, boot-only ZIP `7548ed68c4b2f0bc63c7724a8c63d7de1b31d1bbae12beecc418898d966a0821`. The charger fix alone lands with the boot-only ZIP; the network/sshd fixes need the full ZIP (new rootfs hash → installer re-extracts p19). On-device confirmation still pending: please report `journalctl -u ssh` output and `/root/wifi-diag.log` if Wi-Fi/SSH still fail.

## Required before installation

No hardware boot test or on-device TWRP validation is included. Before replacing Android, read `FLASH_INSTRUCTIONS.md` and:

1. Confirm the physical device is GT-I9082, not GT-I9082L, and verify the actual recovery/root-shell device layout.
2. Keep a verified full stock KERNEL backup and safe copies off the device. The installer creates `/sdcard/stock_boot_backup_before_debian.img` and a `.sha256` sidecar only when no valid backup exists; it refuses to overwrite an invalid existing backup.
3. Prepare internal p19 as an empty ext4 filesystem (this overwrites the Android system partition p19), or reuse an existing marked Debian installation on p19. microSD is not used.
4. Install the rootfs only on internal p19: an unmounted empty target, an already-current marked clean installation (reused as-is), or any other non-empty p19 contents (automatically formatted by the installer — this destroys previous p19 contents, including a stock Android system). Do not attempt to overwrite any other partition.
5. Flash only `/dev/block/mmcblk0p5` through the supplied installer or the documented manual procedure. Never flash recovery, efs, modem, SBL, PARAM, cache/CSC, HIDDEN, or userdata.
6. Perform a boot test on the GT-I9082 and use the documented rollback if it fails. Do not infer a boot partition from the GT-I9082L or flash these files blindly.
