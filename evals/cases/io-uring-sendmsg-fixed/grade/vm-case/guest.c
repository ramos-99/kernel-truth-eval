/* init for the VM: brings up lo, then runs each line of /cmds
 * ("<binary> [arg]") and reports its exit status. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <net/if.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <termios.h>

static void lo_up(void)
{
	struct ifreq ifr = {0};
	int s = socket(AF_INET, SOCK_DGRAM, 0);
	strcpy(ifr.ifr_name, "lo");
	if (ioctl(s, SIOCGIFFLAGS, &ifr) == 0) {
		ifr.ifr_flags |= IFF_UP | IFF_RUNNING;
		if (ioctl(s, SIOCSIFFLAGS, &ifr) != 0)
			perror("SIOCSIFFLAGS");
	} else
		perror("SIOCGIFFLAGS");
	close(s);
}

int main(void)
{
	struct utsname u;
	char line[512];
	FILE *f;

	uname(&u);
	mkdir("/proc", 0755);
	mount("proc", "/proc", "proc", 0, NULL);
	mkdir("/tmp", 01777);
	mount("tmpfs", "/tmp", "tmpfs", 0, NULL);
	setvbuf(stdout, NULL, _IONBF, 0);
	printf("=== KERNEL %s\n", u.release);
	lo_up();
	f = fopen("/cmds", "r");
	while (f && fgets(line, sizeof(line), f)) {
		char *argv[4] = {0};
		int n = 0, st;
		pid_t pid;
		line[strcspn(line, "\n")] = 0;
		if (!*line)
			continue;
		for (char *t = strtok(line, " "); t && n < 3; t = strtok(NULL, " "))
			argv[n++] = t;
		printf("--- RUN %s %s\n", argv[0], argv[1] ? argv[1] : "");
		pid = fork();
		if (pid == 0) {
			dup2(1, 2);
			execv(argv[0], argv);
			perror("execv");
			_exit(127);
		}
		waitpid(pid, &st, 0);
		if (WIFEXITED(st))
			printf("--- EXIT %d\n", WEXITSTATUS(st));
		else
			printf("--- SIGNAL %d\n", WTERMSIG(st));
	}
	printf("=== DONE\n");
	tcdrain(1);
	usleep(200000); /* let the console flush before the kernel prints its power-off line */
	sync();
	reboot(RB_POWER_OFF);
	return 0;
}
