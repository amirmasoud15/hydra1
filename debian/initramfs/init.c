/*
 * Minimal Debian initramfs init for Samsung Galaxy Grand Duos (GT-I9082 / BCM28155)
 *
 * Boots the Debian armhf rootfs: mounts the essential filesystems, parses
 * root=/rootfstype= from the kernel command line, mounts the root device and
 * switch_roots into the real Debian userspace (/sbin/init, fallback /bin/sh).
 *
 * Built statically: arm-linux-gnueabihf-gcc -static -O2 -s init.c -o init
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/reboot.h>

#define NEWROOT "/newroot"

static void die(const char *msg)
{
	fprintf(stderr, "initramfs: %s: %s\n", msg, strerror(errno));
	_exit(1);
}

static void mount_fs(const char *type, const char *src, const char *dst,
		     const char *opts)
{
	if (mount(src, dst, type, 0, opts) != 0)
		die(dst);
}

/* Read /proc/cmdline and return the value for the given key, or NULL. */
static char *cmdline_value(const char *key)
{
	FILE *f;
	char line[4096];
	char *val = NULL;
	size_t klen = strlen(key);

	f = fopen("/proc/cmdline", "r");
	if (!f)
		return NULL;

	while (fgets(line, sizeof(line), f)) {
		char *p = line;
		while (*p && !isspace((unsigned char)*p))
			p++;
		if (*p)
			*p++ = '\0';
		/* skip to value */
		while (*p && !isspace((unsigned char)*p))
			p++;
		if (*p)
			*p++ = '\0';

		if (strncmp(line, key, klen) == 0 && line[klen] == '=') {
			val = strdup(p);
			break;
		}
	}
	fclose(f);
	return val;
}

/* Wait for a device node to appear (eMMC can take a moment after boot). */
static void wait_for_node(const char *path)
{
	int i;
	for (i = 0; i < 50; i++) {
		if (access(path, F_OK) == 0)
			return;
		usleep(100 * 1000);
	}
}

int main(int argc, char **argv)
{
	char *root = cmdline_value("root");
	char *rootfstype = cmdline_value("rootfstype");
	const char *fstype = rootfstype ? rootfstype : "ext4";
	int ret;

	/* Core filesystems for the initramfs */
	mount_fs("proc", "proc", "/proc", NULL);
	mount_fs("sysfs", "sysfs", "/sys", NULL);
	mount_fs("devtmpfs", "/dev", "devtmpfs", "mode=0755");

	if (!root) {
		/* No root= given: drop to a shell for debugging. */
		fprintf(stderr, "initramfs: no root= on cmdline, starting shell\n");
		(void)execl("/bin/sh", "sh", NULL);
		die("execl(/bin/sh)");
	}

	wait_for_node(root);

	/* Mount the real root filesystem */
	mkdir(NEWROOT, 0755);
	if (mount(root, NEWROOT, fstype, 0, NULL) != 0) {
		fprintf(stderr, "initramfs: failed to mount %s (%s) on %s: %s\n",
			root, fstype, NEWROOT, strerror(errno));
		free(root);
		free(rootfstype);
		_exit(1);
	}

	/* Move into the new root and bring up its filesystems */
	if (chdir(NEWROOT) != 0)
		die("chdir(newroot)");

	mount_fs("proc", "proc", "/proc", NULL);
	mount_fs("sysfs", "sysfs", "/sys", NULL);
	mount_fs("devtmpfs", "/dev", "devtmpfs", "mode=0755");
	mount_fs("tmpfs", "tmpfs", "/run", "mode=0755");

	/* Switch root: drop the initramfs and exec the real init */
	if (chroot(".") != 0)
		die("chroot");

	if (access("/sbin/init", F_OK) == 0) {
		(void)execl("/sbin/init", "init", NULL);
	} else if (access("/bin/init", F_OK) == 0) {
		(void)execl("/bin/init", "init", NULL);
	} else {
		fprintf(stderr, "initramfs: no init found, starting shell\n");
		(void)execl("/bin/sh", "sh", NULL);
	}
	die("exec init");
}
