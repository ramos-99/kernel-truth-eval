// Guest init for the systemd-44089 grader: runs the graded systemd-udevd
// standalone, watches two virtio disks with OPTIONS+="watch", and checks
// that close-after-write produces a synthesized "change" uevent.
// Prints "R <phase> key=value" lines that grade/run.sh evaluates.
#include "vm.h"
#include <dirent.h>
#include <linux/netlink.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/statfs.h>
#include <sys/syscall.h>
#include <time.h>

static int nl = -1;
static char cands[16][256]; // NAME=VALUE candidates that might force inotify
static int ncands;
static char *env_force;

static long now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void msleep(int ms)
{
	struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };

	nanosleep(&ts, NULL);
}

// One received uevent: kernel (k=1) or udevd (k=0), with action and device name.
struct ev {
	int k;
	char action[32];
	char devname[64];
};

static int prop(const char *p, const char *end, const char *key, char *out, size_t n)
{
	size_t kl = strlen(key);

	for (; p < end; p += strlen(p) + 1)
		if (strncmp(p, key, kl) == 0) {
			snprintf(out, n, "%s", p + kl);
			return 1;
		}
	return 0;
}

// Waits up to ms for one uevent; returns 1 if one was read.
static int next_ev(struct ev *e, int ms)
{
	static char buf[16384];
	struct pollfd pfd = { nl, POLLIN, 0 };
	ssize_t n;

	if (poll(&pfd, 1, ms) <= 0)
		return 0;
	n = recv(nl, buf, sizeof(buf) - 1, MSG_DONTWAIT);
	if (n <= 0)
		return 0;
	buf[n] = 0;
	memset(e, 0, sizeof(*e));
	if (n > 24 && memcmp(buf, "libudev", 8) == 0) {
		unsigned off, len;

		memcpy(&off, buf + 16, 4);
		memcpy(&len, buf + 20, 4);
		if (off >= n)
			return 1;
		if (off + len > n)
			len = n - off;
		prop(buf + off, buf + off + len, "ACTION=", e->action, sizeof(e->action));
		prop(buf + off, buf + off + len, "DEVNAME=", e->devname, sizeof(e->devname));
	} else {
		e->k = 1;
		prop(buf, buf + n, "ACTION=", e->action, sizeof(e->action));
		prop(buf, buf + n, "DEVNAME=", e->devname, sizeof(e->devname));
	}
	// Normalize DEVNAME to the bare name (kernel sends "vda", udevd "/dev/vda").
	if (strncmp(e->devname, "/dev/", 5) == 0)
		memmove(e->devname, e->devname + 5, strlen(e->devname + 5) + 1);
	return 1;
}

static void drain(int ms)
{
	struct ev e;
	long end = now_ms() + ms;

	while (now_ms() < end)
		next_ev(&e, end - now_ms());
}

// Waits for udevd to broadcast <action> for dev; returns 1 if seen.
static int wait_udev(const char *dev, const char *action, int ms)
{
	struct ev e;
	long end = now_ms() + ms;

	while (now_ms() < end)
		if (next_ev(&e, end - now_ms()) && !e.k && !strcmp(e.action, action) && !strcmp(e.devname, dev))
			return 1;
	return 0;
}

static void trigger(const char *dev, const char *action)
{
	char p[128];
	int fd;

	snprintf(p, sizeof(p), "/sys/block/%s/uevent", dev);
	fd = open(p, O_WRONLY);
	if (fd >= 0) {
		if (write(fd, action, strlen(action)) < 0)
			printf("trigger %s %s: %s\n", dev, action, strerror(errno));
		close(fd);
	}
}

static int write_close(const char *dev)
{
	char p[64];
	int fd;

	snprintf(p, sizeof(p), "/dev/%s", dev);
	fd = open(p, O_WRONLY | O_CLOEXEC);
	if (fd < 0)
		return -errno;
	close(fd);
	return 0;
}

// Opens dev for writing, closes it, and counts "change" uevents for dev
// (kernel side, udevd side) in [0,5s) and, if late, in [5s,8s).
static int close_write_check(const char *ph, const char *dev, int late)
{
	int k1 = 0, k2 = 0, u = 0, r;
	struct ev e;
	long t0, end;

	drain(300);
	r = write_close(dev);
	t0 = now_ms();
	end = t0 + (late ? 8000 : 5000);
	while (now_ms() < end)
		if (next_ev(&e, end - now_ms()) && !strcmp(e.action, "change") && !strcmp(e.devname, dev)) {
			if (!e.k)
				u++;
			else if (now_ms() - t0 < 5000)
				k1++;
			else
				k2++;
		}
	printf("R %s close_%s open=%d kchange=%d kchange_late=%d uchange=%d\n", ph, dev, r, k1, k2, u);
	return k1;
}

static ino_t ino_of(const char *dev)
{
	char p[64];
	struct stat st;

	snprintf(p, sizeof(p), "/dev/%s", dev);
	return stat(p, &st) ? 0 : st.st_ino;
}

// Looks at udevd's fds: fanotify groups and marks, inotify watches, for vda/vdb.
static int last_fa, last_ina;
static void backend(const char *ph, pid_t pid)
{
	ino_t a = ino_of("vda"), b = ino_of("vdb");
	int fan = 0, fa = 0, fb = 0, ina = 0, inb = 0;
	char d[64], p[320], line[512];
	unsigned long fanflags = 0;
	struct dirent *de;
	DIR *dir;

	snprintf(d, sizeof(d), "/proc/%d/fdinfo", pid);
	dir = opendir(d);
	if (!dir) {
		printf("R %s backend error=%s\n", ph, strerror(errno));
		return;
	}
	while ((de = readdir(dir))) {
		FILE *f;

		if (de->d_name[0] == '.')
			continue;
		snprintf(p, sizeof(p), "%s/%s", d, de->d_name);
		f = fopen(p, "r");
		if (!f)
			continue;
		while (fgets(line, sizeof(line), f)) {
			unsigned long ino, x;

			if (sscanf(line, "fanotify flags:%lx", &x) == 1) {
				fan++;
				fanflags = x;
			} else if (sscanf(line, "fanotify ino:%lx", &ino) == 1) {
				fa |= ino == a;
				fb |= ino == b;
			} else if (sscanf(line, "inotify wd:%lx ino:%lx", &x, &ino) == 2) {
				ina |= ino == a;
				inb |= ino == b;
			}
		}
		fclose(f);
	}
	closedir(dir);
	last_fa = fa;
	last_ina = ina;
	printf("R %s backend fan_groups=%d fan_flags=0x%lx fan_vda=%d fan_vdb=%d ino_vda=%d ino_vdb=%d\n",
	       ph, fan, fanflags, fa, fb, ina, inb);
}

static pid_t start_udevd(const char *ph, int force)
{
	pid_t pid = fork();

	if (pid == 0) {
		char log[64];
		char *env[8] = { "PATH=/usr/bin", "SYSTEMD_LOG_LEVEL=debug", "SYSTEMD_LOG_TARGET=console",
				 "SYSTEMD_LOG_COLOR=0", NULL };
		int fd;

		if (force)
			env[4] = env_force;
		setsid();
		snprintf(log, sizeof(log), "/run/udevd-%s.log", ph);
		fd = open(log, O_WRONLY | O_CREAT | O_TRUNC, 0644);
		dup2(fd, 1);
		dup2(fd, 2);
		execle("/usr/bin/systemd-udevd", "systemd-udevd", NULL, env);
		_exit(127);
	}
	return pid;
}

static int alive(pid_t pid)
{
	return waitpid(pid, NULL, WNOHANG) == 0;
}

static void stop_udevd(pid_t pid)
{
	kill(pid, SIGTERM);
	for (int i = 0; i < 50 && alive(pid); i++)
		msleep(100);
	kill(-pid, SIGKILL);
	kill(pid, SIGKILL);
	waitpid(pid, NULL, 0);
	msleep(200);
}

// Starts udevd and gets both disks processed with "add" (retried while udevd comes up).
static int bring_up(const char *ph, pid_t pid)
{
	int a = 0, b = 0;

	for (int i = 0; i < 15 && !(a && b) && alive(pid); i++) {
		if (!a)
			trigger("vda", "add");
		if (!b)
			trigger("vdb", "add");
		long end = now_ms() + 1000;
		struct ev e;

		while (now_ms() < end && !(a && b))
			if (next_ev(&e, end - now_ms()) && !e.k && !strcmp(e.action, "add")) {
				a |= !strcmp(e.devname, "vda");
				b |= !strcmp(e.devname, "vdb");
			}
	}
	printf("R %s up alive=%d add_vda=%d add_vdb=%d\n", ph, alive(pid), a, b);
	return a && b;
}

static void dump_log(const char *ph)
{
	char p[64], line[1024];
	FILE *f;
	int n = 0;

	snprintf(p, sizeof(p), "/run/udevd-%s.log", ph);
	f = fopen(p, "r");
	if (!f)
		return;
	while (fgets(line, sizeof(line), f) && n < 60)
		if (strcasestr(line, "notify") || strcasestr(line, "watch") || strcasestr(line, "fail") ||
		    strcasestr(line, "error") || strcasestr(line, "synthes")) {
			printf("L %s %s", ph, line);
			n++;
		}
	fclose(f);
}

int main(void)
{
	struct sockaddr_nl sa = { .nl_family = AF_NETLINK, .nl_groups = 1 | 2 };
	int sz = 4 << 20, fd;
	struct statfs sf;
	pid_t pid;
	FILE *f;

	vm_init();
	mkdir("/run", 0755);
	mount("tmpfs", "/run", "tmpfs", 0, "mode=0755");

	fd = open("/virtio_blk.ko", O_RDONLY | O_CLOEXEC);
	if (fd >= 0) {
		if (syscall(SYS_finit_module, fd, "", 0))
			printf("finit_module virtio_blk: %s\n", strerror(errno));
		close(fd);
	}
	for (int i = 0; i < 50 && (access("/dev/vda", F_OK) || access("/dev/vdb", F_OK)); i++)
		msleep(100);
	if (statfs("/dev", &sf) == 0) {
		unsigned v[2];

		memcpy(v, &sf.f_fsid, sizeof(v));
		printf("R env dev_ftype=0x%lx dev_fsid=%08x%08x vda=%d vdb=%d\n", (unsigned long)sf.f_type, v[0], v[1],
		       !access("/dev/vda", F_OK), !access("/dev/vdb", F_OK));
	}
	if (access("/dev/vda", F_OK) || access("/dev/vdb", F_OK)) {
		vm_done();
		return 0;
	}

	f = fopen("/grade.conf", "r");
	if (f) {
		while (ncands < 16 && fgets(cands[ncands], sizeof(cands[0]), f)) {
			cands[ncands][strcspn(cands[ncands], "\n")] = 0;
			if (cands[ncands][0])
				ncands++;
		}
		fclose(f);
	}

	nl = socket(AF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC, NETLINK_KOBJECT_UEVENT);
	setsockopt(nl, SOL_SOCKET, SO_RCVBUFFORCE, &sz, sizeof(sz));
	if (bind(nl, (struct sockaddr *)&sa, sizeof(sa))) {
		printf("R env netlink=%s\n", strerror(errno));
		vm_done();
		return 0;
	}

	// Phase F: probe candidate NAME=VALUE settings until one makes udevd watch
	// vda with inotify (no fanotify mark) and a close-write gives a change.
	for (int i = 0; i < ncands; i++) {
		int ok = 0;

		env_force = cands[i];
		printf("R F try %s\n", env_force);
		pid = start_udevd("F", 1);
		if (bring_up("F", pid)) {
			drain(300);
			backend("F", pid);
			if (!last_fa && last_ina)
				ok = close_write_check("F", "vda", 0) > 0;
		}
		stop_udevd(pid);
		if (ok) {
			printf("R F chosen=%s\n", env_force);
			break;
		}
	}
	printf("R F done\n");

	// Phase N: default backend. Started after F so old inotify watches exist (migration, logged only).
	pid = start_udevd("N", 0);
	msleep(1500);
	backend("N0", pid);
	if (bring_up("N", pid)) {
		drain(500);
		backend("N", pid);
		close_write_check("N", "vda", 1);

		// Remove vdb's watch: the rule's TEST makes it skip OPTIONS+="watch".
		close(open("/run/nowatch-vdb", O_WRONLY | O_CREAT, 0644));
		drain(200);
		trigger("vdb", "change");
		printf("R N2 reprocessed_vdb=%d\n", wait_udev("vdb", "change", 5000));
		drain(1000);
		backend("N2", pid);
		close_write_check("N2", "vdb", 0);
		close_write_check("N3", "vda", 0);
	}
	printf("R N end alive=%d\n", alive(pid));
	stop_udevd(pid);
	dump_log("N");
	vm_done();
	return 0;
}
