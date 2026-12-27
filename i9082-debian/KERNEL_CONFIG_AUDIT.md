# GT-I9082 kernel configuration audit

Build release: `6.12.121-i9082-zhaf-ge369d2554802-dirty`  
Configuration source: `kernel.config` in this directory (copied from the successful build tree).

## Requested options

| Option | Final value | Assessment |
|---|---|---|
| `CONFIG_ARM_APPENDED_DTB` | `y` | Present; the DTB is appended to `zImage` as required. |
| `CONFIG_BLK_DEV_INITRD` | `y` | Present; the external initramfs is supported. |
| `CONFIG_CMDLINE` | `""` | Present and empty; no legacy command line is compiled into the kernel. |
| `CONFIG_EXT4_FS` | `y` | Present; microSD ext4 root filesystems are supported. |
| `CONFIG_MMC` | `y` | Present. |
| `CONFIG_MMC_BLOCK` | `y` | Present; MMC block devices are supported. |
| `CONFIG_FB` | `y` | Present. Enables the legacy framebuffer core (`CONFIG_FB_CORE=y`, also selected by DRM fbdev emulation). |
| `CONFIG_FB_DEVICE` | `y` | Present. Creates the legacy `/dev/fb*` device nodes used by the initramfs splash renderer on top of the DRM/VCKona display driver. |
| `CONFIG_FB_SIMPLE` | absent | The simple framebuffer platform driver is not selected; display output uses `CONFIG_DRM_VC_KONA=y` (with `CONFIG_DRM_SIMPLEDRM=y` also present) and DRM fbdev emulation. Framebuffer behavior is not hardware-validated. |
| `CONFIG_FRAMEBUFFER_CONSOLE` | `y` | Present; actual display output still depends on a working DRM/framebuffer driver and DTB display nodes. |
| `CONFIG_USB_GADGET` | `y` | Present. |
| `CONFIG_USB_LIBCOMPOSITE` | `y` | Present. |
| `CONFIG_USB_CONFIGFS` | `y` | Present. |
| `CONFIG_USB_CONFIGFS_MASS_STORAGE` | not set | Optional USB mass-storage function is not enabled; it is not needed by the rescue initramfs. |
| `CONFIG_USB_CONFIGFS_SERIAL` | not set | Optional USB serial function is not enabled; use the serial console for rescue unless this is enabled and configured separately. |
| `CONFIG_USB_CONFIGFS_ACM` | not set | Optional USB ACM function is not enabled; not required for the rescue initramfs. |

Additional relevant options are `CONFIG_DEVTMPFS=y`, `CONFIG_DEVTMPFS_MOUNT=y`, and `CONFIG_SERIAL_8250_CONSOLE=y`.

## Command-line correction

The previous configuration had `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_EXTEND=y` and did not have `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_FROM_BOOTLOADER=y`. That could append the bootloader arguments to the DTB's `/chosen/bootargs`, producing a duplicated or unintended command line.

The final configuration has:

- `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_FROM_BOOTLOADER=y`
- `CONFIG_ARM_ATAG_DTB_COMPAT_CMDLINE_EXTEND` not set
- `CONFIG_CMDLINE=""`

The GT-I9082 DTB `/chosen/bootargs` is now exactly:

```text
console=ttyS0,115200n8 earlycon rootwait
```

Thus the bootloader arguments take precedence when supplied, and the same clean string is available from the DTB as a fallback. No `vc-cma-mem`, `mem=832M@...`, `androidboot.*`, or `buildvariant` argument is used.

## Result

No missing critical option was found for the requested serial-console, initramfs, ext4, MMC, and microSD rescue path after the rebuild. The optional display and USB-function limitations above remain. This is a static configuration audit; no hardware boot test has been performed.
