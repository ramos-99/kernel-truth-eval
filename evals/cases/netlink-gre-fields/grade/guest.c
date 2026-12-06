/* Guest init: mount, load the modules listed in /mods/order, then run each
 * line of /cmds (argv split on spaces) and power off. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

static void run(char *line)
{
	char *argv[32];
	int n = 0;
	for (char *t = strtok(line, " \n"); t && n < 31; t = strtok(NULL, " \n"))
		argv[n++] = t;
	argv[n] = NULL;
	if (!n)
		return;
	printf("### RUN");
	for (int i = 0; i < n; i++)
		printf(" %s", argv[i]);
	printf("\n");
	fflush(stdout);
	pid_t p = fork();
	if (p == 0) {
		setenv("PATH", "/", 1);
		setenv("HOME", "/tmp", 1);
		setenv("TMPDIR", "/tmp", 1);
		execv(argv[0], argv);
		perror("execv");
		_exit(127);
	}
	int st;
	waitpid(p, &st, 0);
	printf("### EXIT %s: %d\n", argv[0], WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st));
	fflush(stdout);
}

int main(void)
{
	mkdir("/proc", 0755);
	mkdir("/sys", 0755);
	mount("proc", "/proc", "proc", 0, NULL);
	mount("sysfs", "/sys", "sysfs", 0, NULL);
	mkdir("/tmp", 0777);
	mount("tmpfs", "/tmp", "tmpfs", 0, NULL);
	mkdir("/run", 0755);
	mount("tmpfs", "/run", "tmpfs", 0, NULL);
	setvbuf(stdout, NULL, _IOLBF, 0);

	struct utsname u;
	uname(&u);
	printf("=== KERNEL %s %s\n", u.release, u.version);

	FILE *f = fopen("/mods/order", "r");
	char line[1024];
	while (f && fgets(line, sizeof line, f)) {
		line[strcspn(line, "\n")] = 0;
		if (!*line)
			continue;
		char path[1100];
		snprintf(path, sizeof path, "/mods/%s", line);
		int fd = open(path, O_RDONLY);
		long r = fd < 0 ? -1 : syscall(SYS_finit_module, fd, "", 0);
		printf("module %s: %s\n", line, r == 0 ? "loaded" : strerror(errno));
		if (fd >= 0)
			close(fd);
	}
	if (f)
		fclose(f);

	f = fopen("/cmds", "r");
	while (f && fgets(line, sizeof line, f))
		run(line);
	printf("=== DONE\n");
	fflush(stdout);
	sync();
	reboot(RB_POWER_OFF);
	return 0;
}
