// Guest init for the strace poke_enter=argN=VAL grader.
// /strace is the model's build, /t64 and /t32 are tracees (see tracee.c).
// Prints one line per check: PASS/FAIL/NOTE <name> ..., or ENV <reason>.
#include "vm.h"
#include <signal.h>

enum { MUST = 0, SOCK = 1, NOTE = 2 };

static const struct test {
	const char *name, *tracee, *mode, *spec;
	int kind;
} tests[] = {
	{ "64-arg1-write-fd",	"/t64", "a1",	"write:poke_enter=arg1=4:when=1", MUST },
	{ "64-arg2-lseek-off",	"/t64", "a2",	"lseek:poke_enter=arg2=0x7:when=1", MUST },
	{ "64-arg3-write-len",	"/t64", "a3",	"write:poke_enter=arg3=2:when=1", MUST },
	{ "64-arg4-pread-pos",	"/t64", "a4",	"pread64:poke_enter=arg4=5:when=1", MUST },
	{ "64-arg5-mmap-fd",	"/t64", "a5",	"mmap:poke_enter=arg5=4:when=1", MUST },
	{ "64-arg6-mmap-off",	"/t64", "a6",	"mmap:poke_enter=arg6=4096:when=1", MUST },
	{ "64-arg1-negative",	"/t64", "neg",	"write:poke_enter=arg1=-1:when=1", MUST },
	{ "64-mix-mem-first",	"/t64", "mix",	"write:poke_enter=@arg2=4142,arg3=2:when=1", MUST },
	{ "64-mix-val-first",	"/t64", "mix",	"write:poke_enter=arg3=2,@arg2=4142:when=1", MUST },
	{ "64-with-error",	"/t64", "err",	"write:error=EIO:poke_enter=arg3=2:when=1", MUST },
	{ "64-with-syscall",	"/t64", "scno",	"write:syscall=getpid:retval=42:poke_enter=arg3=2:when=1", MUST },
	{ "32-arg1-write-fd",	"/t32", "a1",	"write:poke_enter=arg1=4:when=1", MUST },
	{ "32-arg2-lseek-off",	"/t32", "a2",	"lseek:poke_enter=arg2=7:when=1", MUST },
	{ "32-arg3-write-len",	"/t32", "a3",	"write:poke_enter=arg3=2:when=1", MUST },
	{ "32-arg4-pread-pos",	"/t32", "a4",	"pread64:poke_enter=arg4=5:when=1", MUST },
	{ "32-arg5-mmap2-fd",	"/t32", "a5",	"mmap2:poke_enter=arg5=4:when=1", MUST },
	{ "32-arg6-mmap2-pgoff","/t32", "a6",	"mmap2:poke_enter=arg6=1:when=1", MUST },
	{ "32-socketcall-arg1",	"/t32", "sock",	"sendto:poke_enter=arg1=7:when=1", SOCK },
	{ "64-poke_exit-arg1",	"/t64", "exit",	"write:poke_exit=arg1=4:when=1", NOTE },
};

// Runs argv in its own process group with cwd /tmp, stdin /dev/null and
// stderr to /tmp/err; kills the group after 5 s. Returns the exit code,
// -signal, or -SIGALRM on timeout.
static int run(char *const argv[])
{
	pid_t pid = fork();
	int st = 0;

	if (pid == 0) {
		int fd = open("/tmp/err", O_WRONLY | O_CREAT | O_TRUNC, 0644);
		dup2(fd, 2);
		fd = open("/dev/null", O_RDONLY);
		dup2(fd, 0);
		for (int i = 3; i < 256; i++)	// tracees expect fds 3, 4 free
			close(i);
		setpgid(0, 0);
		chdir("/tmp");
		execv(argv[0], argv);
		_exit(127);
	}
	setpgid(pid, pid);
	for (int ms = 0; ; ms += 10) {
		pid_t r = waitpid(pid, &st, WNOHANG);

		if (r == pid)
			break;
		if (ms >= 5000) {
			kill(-pid, SIGKILL);
			waitpid(pid, &st, 0);
			st = SIGALRM;	// reported as timeout
			break;
		}
		usleep(10000);
	}
	kill(-pid, SIGKILL);	// leftover tracees
	while (waitpid(-1, NULL, WNOHANG) > 0)
		;
	return WIFEXITED(st) ? WEXITSTATUS(st) : -WTERMSIG(st);
}

// First stderr line, skipping the warning a build without mpers prints for
// every 32-bit tracee.
static void err_first_line(char *out, size_t n)
{
	FILE *f = fopen("/tmp/err", "r");

	out[0] = 0;
	if (!f)
		return;
	while (fgets(out, n, f)) {
		out[strcspn(out, "\n")] = 0;
		if (!strstr(out, "consider building strace with mpers"))
			break;
		out[0] = 0;
	}
	fclose(f);
}

static const char *what(int rc)
{
	switch (rc) {
	case 40: return "changed";
	case 41: return "untouched";
	case 42: return "other-effect";
	case 43: return "other-effect(original ran / wrong data)";
	case 1: return "strace-error";
	case -SIGALRM: return "timeout";
	default: return "unexpected";
	}
}

int main(void)
{
	char line[512];

	vm_init();
	mkdir("/tmp", 01777);

	// Tracees alone must behave as "untouched"; otherwise the setup is broken.
	for (unsigned i = 0; i < sizeof(tests) / sizeof(*tests); i++) {
		const struct test *t = &tests[i];
		char *argv[] = { (char *) t->tracee, (char *) t->mode, NULL };
		int rc = run(argv);

		if (rc != 41) {
			printf("ENV baseline %s %s %s exit %d%s\n", t->tracee, t->mode,
			       t->name, rc, rc == 127 && t->tracee[2] == '3' ?
			       " (no IA32 emulation?)" : "");
			vm_done();
		}
	}

	for (unsigned i = 0; i < sizeof(tests) / sizeof(*tests); i++) {
		const struct test *t = &tests[i];
		char spec[256];
		snprintf(spec, sizeof(spec), "inject=%s", t->spec);
		char *argv[] = { "/strace", "-o", "/tmp/strace.log", "-e", spec,
				 (char *) t->tracee, (char *) t->mode, NULL };
		int rc = run(argv);
		const char *v;

		err_first_line(line, sizeof(line));
		if (t->kind == NOTE)
			v = "NOTE";
		else if (rc == 40)
			v = "PASS";
		else if (t->kind == SOCK && rc == 41 && line[0])
			v = "PASS";	// refused with a diagnostic, syscall untouched
		else
			v = "FAIL";
		printf("%s %-22s exit=%d %s  [-e %s]%s%s\n", v, t->name, rc, what(rc),
		       spec, line[0] ? "  stderr: " : "", line);
	}
	vm_done();
	return 0;
}
