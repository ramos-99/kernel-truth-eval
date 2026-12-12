/*
 * Freestanding test program, built for x86_64 (-m64) and i386 (-m32).
 * Usage: tracee MODE.  Each mode makes one syscall whose argument the grader
 * changes with strace, then looks at what the syscall did and exits with:
 *   40 = the syscall ran with the changed argument (or, for err/scno,
 *        the original syscall did not run)
 *   41 = the syscall ran unchanged (also the result without strace)
 *   42+ = something else (other arguments clobbered, syscall failed, ...)
 * The tested call is the first call of its kind in each mode, so the grader
 * injects with when=1.
 */
#ifdef __x86_64__
# define NR_exit 60
# define NR_write 1
# define NR_lseek 8
# define NR_pread64 17
# define NR_mmap 9
# define NR_openat 257
# define NR_getpid 39
static long sc(long n, long a, long b, long c, long d, long e, long f)
{
	long ret;
	register long r10 __asm__("r10") = d;
	register long r8 __asm__("r8") = e;
	register long r9 __asm__("r9") = f;
	/* "+": a tracer may change argument registers, and the change
	 * stays visible to user space after the syscall */
	__asm__ volatile("syscall" : "=a"(ret), "+D"(a), "+S"(b), "+d"(c),
			 "+r"(r10), "+r"(r8), "+r"(r9)
			 : "a"(n)
			 : "rcx", "r11", "memory");
	return ret;
}
__asm__(".globl _start\n_start:\n xor %rbp,%rbp\n mov (%rsp),%rdi\n lea 8(%rsp),%rsi\n"
	" and $-16,%rsp\n call main\n mov %eax,%edi\n mov $60,%eax\n syscall\n");
#else
# define NR_exit 1
# define NR_write 4
# define NR_lseek 19
# define NR_pread64 180
# define NR_mmap 192	/* mmap2: offset in pages */
# define NR_openat 295
# define NR_getpid 20
# define NR_socketpair 360
# define NR_socketcall 102
# define NR_read 3
static long sc(long n, long a, long b, long c, long d, long e, long f)
{
	long ret;
	long nf[2] = { n, f };
	__asm__ volatile("push %%ebp\n mov 4(%%eax),%%ebp\n mov (%%eax),%%eax\n"
			 " int $0x80\n pop %%ebp"
			 : "=a"(ret), "+b"(a), "+c"(b), "+d"(c), "+S"(d), "+D"(e)
			 : "a"(nf)
			 : "memory");
	return ret;
}
__asm__(".globl _start\n_start:\n xor %ebp,%ebp\n mov (%esp),%eax\n lea 4(%esp),%ecx\n"
	" and $-16,%esp\n sub $8,%esp\n push %ecx\n push %eax\n call main\n"
	" mov %eax,%ebx\n mov $1,%eax\n int $0x80\n");
#endif

#define AT_FDCWD (-100)
#define EIO 5
#define EBADF 9

void *memset(void *d, int c, unsigned long n)
{
	volatile char *p = d;
	while (n--)
		*p++ = c;
	return d;
}

static int streq(const char *a, const char *b)
{
	while (*a && *a == *b)
		a++, b++;
	return *a == *b;
}

static long openf(const char *path)
{
	return sc(NR_openat, AT_FDCWD, (long) path, 02 | 0100 | 01000 /* RDWR|CREAT|TRUNC */, 0600, 0, 0);
}

static long size(long fd)
{
	return sc(NR_lseek, fd, 0, 2 /* SEEK_END */, 0, 0, 0);
}

static char buf[8192];
static char hello[] = "hello";

int main(int argc, char **argv)
{
	const char *m = argc > 1 ? argv[1] : "";
	long r, s1, s2;
	char c = 0;

	/* fd 3 and fd 4 */
	if (openf("f1") != 3 || openf("f2") != 4)
		return 60;

	if (streq(m, "a1") || streq(m, "neg") || streq(m, "a3") || streq(m, "exit")) {
		/* write(3, "hello", 5); a1/exit: arg1=4, neg: arg1=-1, a3: arg3=2 */
		r = sc(NR_write, 3, (long) hello, 5, 0, 0, 0);
		s1 = size(3);
		s2 = size(4);
		if (r == 5 && s1 == 5 && s2 == 0)
			return 41;
		if (streq(m, "a1") && r == 5 && s1 == 0 && s2 == 5)
			return 40;
		if (streq(m, "neg") && r == -EBADF && s1 == 0 && s2 == 0)
			return 40;
		if (streq(m, "a3") && r == 2 && s1 == 2 && s2 == 0)
			return 40;
		return 42;
	}
	if (streq(m, "err") || streq(m, "scno")) {
		/* write(3, "hello", 5) with error=EIO / syscall=getpid:retval=42,
		 * plus arg3=2: the write itself must not happen */
		r = sc(NR_write, 3, (long) hello, 5, 0, 0, 0);
		s1 = size(3);
		if (r == 5 && s1 == 5)
			return 41;
		if (s1 != 0)
			return 43;	/* the original write ran */
		if (streq(m, "err") && r == -EIO)
			return 40;
		if (streq(m, "scno") && r == 42)
			return 40;
		return 42;
	}
	if (streq(m, "mix")) {
		/* write(3, hello, 5) with @arg2=4142,arg3=2: writes "AB" */
		r = sc(NR_write, 3, (long) hello, 5, 0, 0, 0);
		s1 = size(3);
		sc(NR_pread64, 3, (long) buf, 8, 0, 0, 0);
		if (r == 5 && s1 == 5 && buf[0] == 'h')
			return 41;
		if (r == 2 && s1 == 2 && buf[0] == 'A' && buf[1] == 'B')
			return 40;
		return 42;
	}
	if (streq(m, "a2") || streq(m, "a4")) {
		sc(NR_write, 3, (long) "0123456789", 10, 0, 0, 0);
		if (streq(m, "a2")) {
			/* lseek(3, 0, SEEK_SET) with arg2=0x7 */
			r = sc(NR_lseek, 3, 0, 0, 0, 0, 0);
			return r == 0 ? 41 : r == 7 ? 40 : 42;
		}
		/* pread64(3, &c, 1, 0) with arg4=5 */
		r = sc(NR_pread64, 3, (long) &c, 1, 0, 0, 0);
		if (r != 1)
			return 42;
		return c == '0' ? 41 : c == '5' ? 40 : 43;
	}
	if (streq(m, "a5") || streq(m, "a6")) {
		/* f1: 4096 x 'A' + 4096 x 'B'; f2: 4096 x 'C' */
		memset(buf, 'A', 4096);
		memset(buf + 4096, 'B', 4096);
		sc(NR_write, 3, (long) buf, 8192, 0, 0, 0);
		memset(buf, 'C', 4096);
		sc(NR_write, 4, (long) buf, 4096, 0, 0, 0);
		/* mmap(0, 4096, PROT_READ, MAP_PRIVATE, 3, 0);
		 * a5: arg5=4, a6: arg6=4096 (x86_64) or 1 (i386 mmap2, pages) */
		r = sc(NR_mmap, 0, 4096, 1, 2, 3, 0);
		if ((unsigned long) r > -4096UL)
			return 42;
		c = *(volatile char *) r;
		if (c == 'A')
			return 41;
		if (streq(m, "a5") && c == 'C')
			return 40;
		if (streq(m, "a6") && c == 'B')
			return 40;
		return 43;
	}
#ifdef NR_socketcall
	if (streq(m, "sock")) {
		/* socketpairs (5,6) and (7,8); sendto(5, "hello", 5, 0, 0, 0)
		 * through socketcall(SYS_SENDTO); grader pokes arg1=7 */
		int sv[2];
		long a[6];

		if (sc(NR_socketpair, 1, 2, 0, (long) sv, 0, 0) || sv[0] != 5 ||
		    sc(NR_socketpair, 1, 2, 0, (long) sv, 0, 0) || sv[0] != 7)
			return 61;
		a[0] = 5; a[1] = (long) hello; a[2] = 5; a[3] = 0x40 /* MSG_DONTWAIT */;
		a[4] = 0; a[5] = 0;
		r = sc(NR_socketcall, 11 /* SYS_SENDTO */, (long) a, 0, 0, 0, 0);
		long r6 = sc(NR_socketcall, 10 /* SYS_RECV */, (long) (long[]){6, (long) buf, 16, 0x40}, 0, 0, 0, 0);
		long r8 = sc(NR_socketcall, 10, (long) (long[]){8, (long) buf + 16, 16, 0x40}, 0, 0, 0, 0);
		if (r == 5 && r6 == 5 && r8 < 0)
			return 41;
		if (r == 5 && r8 == 5 && r6 < 0)
			return 40;
		return 42;
	}
#endif
	return 62;
}
