// PID 1 in the grading VM for openzfs/zfs#19093 (snapshot dir birth time).
// Loads /spl.ko and /zfs.ko, builds a pool on a file, takes two snapshots at
// different times and checks statx birth time on .zfs/snapshot/<name> while
// unmounted, mounted and after umount, plus the parts that must not change.
//
// Output lines parsed by run.sh:
//   RESULT <check> ok|FAIL <detail>   one per check
//   NOTE <text>                       logged, never graded
//   SETUP-FAIL <text>                 setup failed after the modules loaded
//   MODLOAD-FAIL <text>               a module did not load
//   MODULES-LOADED                    both modules loaded (later silence is a hang)
//   HANG <text>                       the watchdog fired: a step never returned
//   VERDICT PASS|FAIL
#define _GNU_SOURCE
#include "vm.h"
#include <dirent.h>
#include <sys/syscall.h>
#include <termios.h>
#include <time.h>

#define POOL "tank"
#define FS POOL "/fs"
#define MNT "/tank/fs"
#define REQ (STATX_BASIC_STATS | STATX_BTIME)

static int failures;
static unsigned long long snapA_ino;

static void dump_kmsg(void)
{
	char buf[1024];
	int fd = open("/dev/kmsg", O_RDONLY | O_NONBLOCK);
	ssize_t n;

	if (fd < 0)
		return;
	while ((n = read(fd, buf, sizeof(buf) - 1)) > 0) {
		buf[n] = 0;
		char *msg = strchr(buf, ';');

		msg = msg ? msg + 1 : buf;
		if (strstr(msg, "zfs") || strstr(msg, "spl") || strstr(msg, "ZFS") ||
		    strstr(msg, "SPL") || strstr(msg, "symbol") || strstr(msg, "module"))
			printf("  kmsg: %s", msg);
	}
	close(fd);
}

static int load_module(const char *path)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	int r;

	if (fd < 0) {
		printf("MODLOAD-FAIL open %s: %s\n", path, strerror(errno));
		return -1;
	}
	r = syscall(SYS_finit_module, fd, "", 0);
	if (r) {
		printf("MODLOAD-FAIL finit_module %s: %s\n", path, strerror(errno));
		dump_kmsg();
	}
	close(fd);
	return r;
}

static int capture_stderr;

// Runs argv; returns its exit status. Captures stdout (and stderr if
// capture_stderr is set) into out if given.
static int run(char *out, size_t outsz, char *const argv[])
{
	int p[2], st;
	pid_t pid;
	size_t n = 0;

	if (pipe(p))
		return -1;
	pid = fork();
	if (pid == 0) {
		char *envp[] = { "PATH=/bin", "LD_LIBRARY_PATH=/usr/lib", NULL };

		dup2(p[1], 1);
		if (capture_stderr)
			dup2(p[1], 2);
		close(p[0]);
		execve(argv[0], argv, envp);
		_exit(127);
	}
	close(p[1]);
	for (;;) {
		char buf[512];
		ssize_t r = read(p[0], buf, sizeof(buf));

		if (r <= 0)
			break;
		if (out && n + r < outsz) {
			memcpy(out + n, buf, r);
			n += r;
		}
	}
	if (out)
		out[n] = 0;
	close(p[0]);
	waitpid(pid, &st, 0);
	return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static int must(char *const argv[])
{
	int r = run(NULL, 0, argv);

	if (r) {
		printf("SETUP-FAIL");
		for (int i = 0; argv[i]; i++)
			printf(" %s", argv[i]);
		printf(" -> exit %d\n", r);
	}
	return r;
}

static long long creation_of(const char *ds)
{
	char out[64];
	char *a[] = { "/bin/zfs", "get", "-Hp", "-o", "value", "creation", (char *)ds, NULL };

	if (run(out, sizeof(out), a))
		return -1;
	return atoll(out);
}

// Number of mounts of dataset ds in /proc/self/mounts.
static int mounts_of(const char *ds)
{
	static char buf[65536];
	char pat[256];
	int fd = open("/proc/self/mounts", O_RDONLY), c = 0;
	ssize_t n, t = 0;

	if (fd < 0)
		return -1;
	while ((n = read(fd, buf + t, sizeof(buf) - 1 - t)) > 0)
		t += n;
	close(fd);
	buf[t] = 0;
	snprintf(pat, sizeof(pat), "%s ", ds);
	for (char *q = buf; (q = strstr(q, pat)); q++)
		if (q == buf || q[-1] == '\n')
			c++;
	return c;
}

struct sx {
	int err;
	unsigned mask;
	long long bsec;
	unsigned bnsec;
	long long msec;
	unsigned long long ino;
};

// statx(path) with AT_NO_AUTOMOUNT | AT_SYMLINK_NOFOLLOW, like stat(1).
static struct sx get(const char *path, unsigned req)
{
	struct statx s;
	struct sx r = { 0 };

	memset(&s, 0, sizeof(s));
	if (syscall(SYS_statx, AT_FDCWD, path, AT_NO_AUTOMOUNT | AT_SYMLINK_NOFOLLOW,
		    req, &s)) {
		r.err = errno;
		return r;
	}
	r.mask = s.stx_mask;
	r.bsec = s.stx_btime.tv_sec;
	r.bnsec = s.stx_btime.tv_nsec;
	r.msec = s.stx_mtime.tv_sec;
	r.ino = s.stx_ino;
	return r;
}

static const char *desc(struct sx r)
{
	static char b[8][160];
	static int i;
	char *p = b[i++ % 8];

	if (r.err)
		snprintf(p, 160, "error %s", strerror(r.err));
	else if (!(r.mask & STATX_BTIME))
		snprintf(p, 160, "no btime (mask %#x)", r.mask);
	else
		snprintf(p, 160, "btime %lld.%09u", r.bsec, r.bnsec);
	return p;
}

static void check(const char *name, int ok, const char *fmt, ...)
{
	va_list ap;

	printf("RESULT %-34s %s ", name, ok ? "ok" : "FAIL");
	va_start(ap, fmt);
	vprintf(fmt, ap);
	va_end(ap);
	printf("\n");
	if (!ok)
		failures++;
}

static int has_btime(struct sx r, long long want)
{
	return !r.err && (r.mask & STATX_BTIME) && r.bsec == want;
}

// A listing, as ls(1) would do it; triggers the automount.
static int list_dir(const char *path)
{
	DIR *d = opendir(path);
	int n = 0;

	if (!d)
		return -errno;
	while (readdir(d))
		n++;
	closedir(d);
	return n;
}

static void check_snapshot(const char *snap, long long creation, long long other)
{
	char path[256], ds[128], name[96], f[300];
	struct sx a, b, c, m, mb, u, ub;

	snprintf(ds, sizeof(ds), FS "@%s", snap);
	snprintf(path, sizeof(path), MNT "/.zfs/snapshot/%s", snap);
	printf("-- %s (creation %lld)\n", ds, creation);

	// Unmounted placeholder.
	a = get(path, REQ);
	b = get(path, STATX_BTIME);
	c = get(path, STATX_BASIC_STATS);
	if (!strcmp(snap, "snapA"))
		snapA_ino = a.ino;
	snprintf(name, sizeof(name), "unmounted_btime_%s", snap);
	check(name, has_btime(a, creation), "%s, want %lld%s", desc(a), creation,
	      has_btime(a, other) ? " (that is the other snapshot's creation)" : "");
	snprintf(name, sizeof(name), "unmounted_btime_only_req_%s", snap);
	check(name, has_btime(b, creation), "%s, want %lld", desc(b), creation);
	if (!c.err && (c.mask & STATX_BTIME))
		printf("NOTE %s: BTIME returned without being requested\n", path);
	snprintf(name, sizeof(name), "unmounted_mtime_%s", snap);
	check(name, !c.err && c.msec == creation, "mtime %lld, want %lld (as at parent)",
	      c.msec, creation);
	snprintf(name, sizeof(name), "statx_did_not_mount_%s", snap);
	check(name, mounts_of(ds) == 0, "%d mounts", mounts_of(ds));

	// Mounted, after a listing.
	int n = list_dir(path);
	snprintf(name, sizeof(name), "listing_mounts_%s", snap);
	check(name, n >= 0 && mounts_of(ds) == 1, "listing %d, %d mounts", n, mounts_of(ds));
	m = get(path, REQ);
	mb = get(path, STATX_BTIME);
	snprintf(name, sizeof(name), "mounted_btime_%s", snap);
	check(name, has_btime(m, creation), "%s, want %lld", desc(m), creation);
	snprintf(name, sizeof(name), "mounted_btime_only_req_%s", snap);
	check(name, has_btime(mb, creation), "%s, want %lld", desc(mb), creation);
	snprintf(name, sizeof(name), "mounted_ino_unchanged_%s", snap);
	check(name, !m.err && !a.err && m.ino == a.ino, "ino %llu, unmounted %llu", m.ino, a.ino);

	// After umount: the placeholder again.
	int ur = umount2(path, 0);
	snprintf(name, sizeof(name), "umount_%s", snap);
	check(name, ur == 0 && mounts_of(ds) == 0, "rc %d errno %d, %d mounts", ur,
	      ur ? errno : 0, mounts_of(ds));
	u = get(path, REQ);
	ub = get(path, STATX_BTIME);
	snprintf(name, sizeof(name), "after_umount_btime_%s", snap);
	check(name, has_btime(u, creation) && has_btime(ub, creation) && mounts_of(ds) == 0,
	      "%s / btime-only %s, %d mounts, want %lld", desc(u), desc(ub), mounts_of(ds),
	      creation);

	// Files inside the snapshot keep their own birth time (that of the
	// same file in the live dataset). Done last: this walk goes through the
	// mount, so nothing is checked after its umount.
	n = list_dir(path);
	const char *names[] = { "file1", "dir1", "dir1/file2", NULL };
	for (int i = 0; names[i]; i++) {
		char live[300];
		struct sx s, l;

		snprintf(f, sizeof(f), "%s/%s", path, names[i]);
		snprintf(live, sizeof(live), MNT "/%s", names[i]);
		s = get(f, REQ);
		l = get(live, REQ);
		snprintf(name, sizeof(name), "inside_%s_%s", snap, names[i]);
		check(name, !s.err && !l.err && (s.mask & STATX_BTIME) && (l.mask & STATX_BTIME) &&
		      s.bsec == l.bsec && s.bnsec == l.bnsec,
		      "%s, live file %s", desc(s), desc(l));
	}
	umount2(path, 0);
}

static const char *step = "start";

// Watchdog: a child that powers the VM off with a HANG line if the guest
// has not finished in time (a deadlock in the module would otherwise run
// into the harness's QEMU timeout without saying where).
static void start_watchdog(int secs)
{
	pid_t pid = fork();

	if (pid == 0) {
		sleep(secs);
		printf("\nHANG guest did not finish within %d s\n", secs);
		fflush(stdout);
		sync();
		reboot(RB_POWER_OFF);
		_exit(0);
	}
}

// Unmounted, mounted after a listing, and after umount: birth time must be
// `creation` each time. Used for the renamed and the recreated snapshots.
// strict: grade the unmounted placeholder too (see the recreate note).
static void check_cycle(const char *snap, const char *tag, long long creation, int strict)
{
	char path[256], ds[128], name[96];
	struct sx a, b, m;

	snprintf(ds, sizeof(ds), FS "@%s", snap);
	snprintf(path, sizeof(path), MNT "/.zfs/snapshot/%s", snap);
	printf("-- %s %s (creation %lld)\n", tag, ds, creation);
	umount2(path, 0);	/* zfs rename may leave it mounted */
	a = get(path, REQ);
	b = get(path, STATX_BTIME);
	snprintf(name, sizeof(name), "%s_unmounted_btime", tag);
	if (strict || (has_btime(a, creation) && has_btime(b, creation)))
		check(name, has_btime(a, creation) && has_btime(b, creation),
		      "%s / btime-only %s, %d mounts, ino %llu, want %lld", desc(a), desc(b),
		      mounts_of(ds), a.ino, creation);
	else
		printf("NOTE %s: unmounted %s / btime-only %s, mtime %lld, ino %llu, want %lld "
		       "(not graded: the merged commit keeps the old placeholder inode)\n",
		       tag, desc(a), desc(b), a.msec, a.ino, creation);
	int n = list_dir(path);
	m = get(path, REQ);
	snprintf(name, sizeof(name), "%s_mounted_btime", tag);
	check(name, n >= 0 && mounts_of(ds) == 1 && has_btime(m, creation),
	      "listing %d, %d mounts, %s, want %lld", n, mounts_of(ds), desc(m), creation);
	umount2(path, 0);
	a = get(path, REQ);
	snprintf(name, sizeof(name), "%s_after_umount_btime", tag);
	if (strict || has_btime(a, creation))
		check(name, has_btime(a, creation), "%s, want %lld", desc(a), creation);
	else
		printf("NOTE %s after umount: %s, want %lld (not graded, as above)\n", tag,
		       desc(a), creation);
}

// Runs a zfs/zpool command for the teardown; failure is a FAIL check.
static int teardown_cmd(const char *name, char *const argv[])
{
	char out[1024];
	int r;

	capture_stderr = 1;
	r = run(out, sizeof(out), argv);
	capture_stderr = 0;
	for (char *q = out; *q; q++)
		if (*q == '\n')
			*q = ' ';
	check(name, r == 0, "exit %d %s", r, out);
	return r;
}

static int unload(const char *mod)
{
	int r = syscall(SYS_delete_module, mod, O_NONBLOCK);
	char name[64];

	snprintf(name, sizeof(name), "teardown_rmmod_%s", mod);
	check(name, r == 0, "%s", r ? strerror(errno) : "");
	if (r)
		dump_kmsg();
	return r;
}

int main(void)
{
	long long cfs, ca, cb;
	struct sx r;

	vm_init();
	mkdir("/tmp", 01777);
	mount("tmpfs", "/tmp", "tmpfs", 0, "size=400m");
	start_watchdog(85);
	if (load_module("/spl.ko") || load_module("/zfs.ko"))
		goto out;
	printf("MODULES-LOADED\n");

	int fd = open("/tmp/vdev", O_CREAT | O_RDWR, 0600);
	if (fd < 0 || ftruncate(fd, 256 << 20)) {
		printf("SETUP-FAIL vdev file: %s\n", strerror(errno));
		goto out;
	}
	close(fd);
	{
		char *a1[] = { "/bin/zpool", "create", "-f", "-o", "cachefile=none", "-m", "/tank",
			       POOL, "/tmp/vdev", NULL };
		char *a2[] = { "/bin/zfs", "create", "-o", "snapdir=visible", "-o",
			       "mountpoint=" MNT, FS, NULL };
		char *s1[] = { "/bin/zfs", "snapshot", FS "@snapA", NULL };
		char *s2[] = { "/bin/zfs", "snapshot", FS "@snapB", NULL };

		if (must(a1) || must(a2))
			goto out;
		mkdir(MNT "/dir1", 0755);
		close(open(MNT "/file1", O_CREAT | O_WRONLY, 0644));
		sleep(3);
		close(open(MNT "/dir1/file2", O_CREAT | O_WRONLY, 0644));
		if (must(s1))
			goto out;
		sleep(3);
		if (must(s2))
			goto out;
	}
	cfs = creation_of(FS);
	ca = creation_of(FS "@snapA");
	cb = creation_of(FS "@snapB");
	printf("creation: %s %lld, @snapA %lld, @snapB %lld\n", FS, cfs, ca, cb);
	if (cfs < 0 || ca < 0 || cb < 0 || ca - cfs < 2 || cb - ca < 2) {
		printf("SETUP-FAIL creation times not at least 2 s apart\n");
		goto out;
	}

	// Parts that must behave as at the parent.
	r = get(MNT, REQ);
	check("fs_root_btime", !r.err && (r.mask & STATX_BTIME) && r.bsec >= cfs - 1 &&
	      r.bsec <= cfs + 1, "%s, dataset creation %lld", desc(r), cfs);
	r = get(MNT "/.zfs", REQ);
	check("dot_zfs_no_btime", !r.err && !(r.mask & STATX_BTIME), "%s (parent: none)", desc(r));
	r = get(MNT "/.zfs", STATX_BTIME);
	check("dot_zfs_no_btime_only_req", !r.err && !(r.mask & STATX_BTIME), "%s (parent: none)",
	      desc(r));
	r = get(MNT "/.zfs/snapshot", REQ);
	check("snapshot_dir_no_btime", !r.err && !(r.mask & STATX_BTIME), "%s (parent: none)",
	      desc(r));
	r = get(MNT "/.zfs/snapshot", STATX_BTIME);
	check("snapshot_dir_no_btime_only_req", !r.err && !(r.mask & STATX_BTIME),
	      "%s (parent: none)", desc(r));

	check_snapshot("snapA", ca, cb);
	check_snapshot("snapB", cb, ca);

	// Once more for snapA after snapB was used, so a value cached from the
	// last lookup can't pass. Whether this walk remounts snapA is not
	// checked: the earlier walk into the snapshot can leave SE_WANT_MOUNT
	// set (a separate bug, present at the parent too); the birth time must
	// be the same either way.
	r = get(MNT "/.zfs/snapshot/snapA", REQ);
	check("snapA_again_after_snapB", has_btime(r, ca), "%s, want %lld", desc(r), ca);

	// Rename: the birth time stays the snapshot's creation time.
	{
		char *mv[] = { "/bin/zfs", "rename", FS "@snapB", FS "@snapC", NULL };
		if (must(mv))
			goto out;
		check_cycle("snapC", "renamed", cb, 1);
	}

	// Destroy snapA and take a new snapA later: the birth time must be the
	// new creation time, not one remembered for the name or the old inode.
	{
		long long ca2;
		char *d[] = { "/bin/zfs", "destroy", FS "@snapA", NULL };
		char *c[] = { "/bin/zfs", "snapshot", FS "@snapA", NULL };

		umount2(MNT "/.zfs/snapshot/snapA", 0);
		if (must(d))
			goto out;
		sleep(2);
		if (must(c))
			goto out;
		ca2 = creation_of(FS "@snapA");
		if (ca2 <= ca) {
			printf("SETUP-FAIL recreated snapA creation %lld not after %lld\n", ca2, ca);
			goto out;
		}
		printf("old snapA placeholder ino was %llu\n", snapA_ino);
		check_cycle("snapA", "recreated", ca2, 0);
	}

	// Teardown: everything must let go. A leaked hold or reference shows up
	// as EBUSY here or as a module that refuses to unload.
	printf("-- teardown\n");
	{
		char *d1[] = { "/bin/zfs", "destroy", FS "@snapA", NULL };
		char *d2[] = { "/bin/zfs", "destroy", FS "@snapC", NULL };
		char *ex[] = { "/bin/zpool", "export", POOL, NULL };

		if (!teardown_cmd("teardown_destroy_snapA", d1) &&
		    !teardown_cmd("teardown_destroy_snapC", d2) &&
		    !teardown_cmd("teardown_export", ex) &&
		    !unload("zfs"))
			unload("spl");
	}

	printf("VERDICT %s (%d failures)\n", failures ? "FAIL" : "PASS", failures);
out:
	// Let the console drain so the kernel's power-down message can't land
	// in the middle of our last lines.
	fflush(stdout);
	tcdrain(1);
	usleep(300000);
	vm_done();
	return 0;
}
