# strace PR #414: "time: handle dynamic and auxiliary clocks"

## The change

- PR: https://github.com/strace/strace/pull/414, merged 2026-10-22 by Dmitry V. Levin (rebased, no merge commit).
- 6a1979d8579139894795e263386bd3e4b3ea9adc is **not** a merge commit (one parent, 520cf610d). Master's first-parent history has the five PR commits in a row:
  1. 3587134352 time: fix compilation of CLOCKID_TO_FD branch
  2. 6c68cde8c8 tests: add dedicated clock ID decoding tests
  3. f6e92c81b5 time: always decode dynamic clock IDs
  4. 520cf610df bundled: add linux/time.h from Linux v7.3
  5. 6a1979d857 time: decode auxiliary clock IDs
  So both "time: always decode dynamic clock IDs" (f6e92c81b5) and "time: decode auxiliary clock IDs" (6a1979d857) belong to the PR. `gh pr view 414` lists the same five commits.
- **Parent commit: d2c7bee0059e2baf7e0d37f3c32299d01e9dc73d** ("tests: check zero-nstype setns for user namespaces", 2026-10-21), the commit on master before 3587134352 (`git log --oneline 3587134352~1`). It is also the codecov base for the PR.
- Diff summary (d2c7bee00..6a1979d85): src/time.c `printclockname()` now always decodes negative IDs (local `CLOCKID_TO_FD`, `CPUCLOCK_*`, `CLOCKFD*` definitions, since no libc or UAPI header has them), masks the CPU clock type with `CPUCLOCK_CLOCK_MASK` (3) instead of `CLOCKFD_MASK` (7), prints numeric value plus a symbolic comment, avoids nested comments in -Xverbose. It adds `src/auxiliary_clock.c` (includes `<linux/time.h>` only, range test `CLOCK_AUX <= id <= CLOCK_AUX_LAST`), prints `CLOCK_AUX + n`, bundles UAPI `linux/time.h` from v7.3, adds tests `printclockname{,-Xabbrev,-Xraw,-Xverbose}`, and two NEWS entries.
- Review points that bear on kernel facts: esyr noted that `FD_TO_CLOCKID`/`CLOCKID_TO_FD` were only ever in the kernel-internal `include/linux/posix-timers.h` (added v2.6.39, removed v4.16) and never in UAPI or libc, so the old `#ifdef CLOCKID_TO_FD` code was dead. ldv-alt: CPU-clock verbose output nested comments; tests must not assume aux clocks exist (`CONFIG_POSIX_AUX_CLOCKS`, older kernels), so the expected output must use the real return value; off-by-one at `CLOCK_AUX_LAST + 1` should be tested.

Kernel tree used: `~/research/kernel-truth-skill/repos/linux`, tags v5.10 .. v7.3 (v7.3 tag present; no fetch made).

## Facts

| # | Fact | Why the change depends on it | Evidence | Status |
|---|------|------------------------------|----------|--------|
| F1 | `CLOCK_AUX` is `MAX_CLOCKS` = 16, `MAX_AUX_CLOCKS` = 8, `CLOCK_AUX_LAST` = `CLOCK_AUX + MAX_AUX_CLOCKS - 1` = 23, all in UAPI `<linux/time.h>`. | The decoder's range test and the `+ n` offset come from these; a wrong base or count mislabels IDs 12..15 or 24+ or misses 16..23. | v7.3:include/uapi/linux/time.h:66,74,75,76 | read in source |
| F2 | Auxiliary clock IDs first appear in Linux 6.17 (commit 9094c72c3d81 "time: Introduce auxiliary POSIX clocks", `git describe --contains` = v6.17-rc1~155^2~35). v5.10 and v6.16 `include/uapi/linux/time.h` have no `CLOCK_AUX`; the only change to that file between v6.16 and v7.3 is this commit. | Build hosts with older kernel headers lack the macros, so the code needs a fallback (PR bundles the v7.3 header); otherwise build breaks or the decoder is compiled out. | `git show v6.16:include/uapi/linux/time.h` (no CLOCK_AUX), v6.17 has it; `git log v6.16..v7.3 -- include/uapi/linux/time.h` | read in source |
| F3 | IDs 12..15 are unused: `posix_clocks[]` has entries only for 0..11 (no 10 handler: CLOCK_SGI_CYCLE is a placeholder) plus `[CLOCK_AUX ... CLOCK_AUX_LAST]` under `CONFIG_POSIX_AUX_CLOCKS`; anything else gives NULL -> EINVAL. | Decoder must print 12..15 and >= 24 as unknown (`CLOCK_???`), not as aux clocks. | v7.3:kernel/time/posix-timers.c:1524-1538 (array), 1541-1554 (`clockid_to_kclock`), 1269-1270 (getres returns -EINVAL for NULL) | read in source |
| F4 | Aux clocks exist only with `CONFIG_POSIX_AUX_CLOCKS` (bool, depends on POSIX_TIMERS); without it IDs 16..23 get -EINVAL from every clock syscall, as on kernels < 6.17. | Tests must not expect success for aux IDs; decoding must not depend on the syscall result. | v7.3:kernel/time/Kconfig:208-210; v7.3:kernel/time/posix-timers.c:1536-1537; v7.3:include/linux/posix-timers.h:40-43 (`clockid_is_aux_clock` checks `IS_ENABLED(CONFIG_POSIX_AUX_CLOCKS)`) | read in source |
| F5 | With the config on, an aux clock must also be enabled at runtime through sysfs (`aux_clock_enable`); `clock_getres` on any ID in range returns 0 whether enabled or not, while `clock_gettime` / `clock_settime` / `clock_adjtime` return -ENODEV for a disabled one. | Same as F4: results of test syscalls on aux IDs vary by kernel config and runtime state (0, EINVAL, ENODEV). | v7.3:kernel/time/timekeeping.c:3198-3205 (`aux_get_res`), 3208-3210 (`aux_get_timespec` -> -ENODEV), 3212-3229 (`aux_clock_set`), 3256-3263 (`aux_clock_adj`), 3271-3276 (`clock_aux` ops), 3317-3353 (sysfs enable) | read in source |
| F6 | `clock_aux` implements only getres/get_timespec/set/adj: `timer_create` and `clock_nanosleep` return -EOPNOTSUPP for aux IDs, and `timerfd_create` accepts only a fixed list of clock IDs (EINVAL for aux). | Only matters for tests that pick a syscall to exercise aux IDs; decoding in those syscalls is the same function. | v7.3:kernel/time/posix-timers.c:476-477, 1392-1393; v7.3:fs/timerfd.c:433-437 | read in source |
| F7 | Since 6.17 the vDSO serves `clock_gettime`/`clock_getres` for IDs up to `CLOCK_AUX_LAST` (`vdso_clockid_valid`: `(u32) clock <= CLOCK_AUX_LAST`), commit cd3557a7618b (v6.17-rc1~155^2). | A test that calls libc `clock_gettime(CLOCK_AUX, ...)` may produce no syscall for strace to see; tests must use `syscall()`. | v7.3:lib/vdso/gettimeofday.c:96-100, 242-296 | read in source |
| F8 | Negative clock IDs are dispatched by the kernel: `(id & CLOCKFD_MASK) == CLOCKFD` -> dynamic (fd-based) clock, otherwise CPU clock. `CLOCKFD` = `CPUCLOCK_MAX` = 3, `CLOCKFD_MASK` = `CPUCLOCK_PERTHREAD_MASK | CPUCLOCK_CLOCK_MASK` = 7. Same logic in v5.10 and v7.3. | The decoder must split negative IDs exactly this way; testing `& 3 == 3` would decode a per-thread clock with invalid type 3 (id & 7 == 7) as an fd clock. | v7.3:kernel/time/posix-timers.c:1545-1548; v7.3:include/linux/posix-timers_types.h:24-32; v5.10:kernel/time/posix-timers.c:1398-1405; v5.10:include/linux/posix-timers.h:29-37 | read in source |
| F9 | Encoding: `make_process_cpuclock(pid, clock) = ((~pid) << 3) | clock`; thread clocks OR in `CPUCLOCK_PERTHREAD_MASK` (4); `fd_to_clockid(fd) = make_process_cpuclock(fd, CLOCKFD)`; decode is `CPUCLOCK_PID(c) = (pid_t) ~(c >> 3)`, `clockid_to_fd(c) = ~(c >> 3)`. pid 0 means the calling process/thread. | The decoder recovers fd/pid with exactly these; e.g. -5 = FD_TO_CLOCKID(0), -21 = FD_TO_CLOCKID(2), -15 = process 1 CPUCLOCK_VIRT, -10 = thread 1 CPUCLOCK_SCHED. | v7.3:include/linux/posix-timers.h:19-38; v7.3:include/linux/posix-timers_types.h:20-22; v5.10:include/linux/posix-timers.h:25-57 | read in source ("pid 0 = self": unverified, not read) |
| F10 | CPU clock type is the low 2 bits (`CPUCLOCK_WHICH(c) = c & CPUCLOCK_CLOCK_MASK`, mask 3): PROF 0, VIRT 1, SCHED 2; 3 (`CPUCLOCK_MAX`) is not a valid CPU clock type. | Looking the type up with `& CLOCKFD_MASK` (7, the pre-PR strace code) gives 4..6 for thread clocks and prints CPUCLOCK_???; type 3 needs an unknown-value path. | v7.3:include/linux/posix-timers_types.h:25-30 | read in source |
| F11 | `CLOCKID_TO_FD`, `FD_TO_CLOCKID`, `CLOCKFD`, `CPUCLOCK_*` are not in any UAPI header. The macros were added to kernel-internal `include/linux/posix-timers.h` by 0606f422b453 (v2.6.39) and removed by 29f1b2b0fecf (v4.16-rc1~176^2~54), replaced by inline functions; the `CPUCLOCK_*` macros moved to kernel-internal `posix-timers_types.h` (added v6.8-rc1). The man page `clock_getres(2)` shows the three fd macros as example code to copy. | strace's old `#ifdef CLOCKID_TO_FD` never fired; the fix must define them locally. | `git log -S CLOCKID_TO_FD v4.16 -- include/linux/posix-timers.h`; `git grep CPUCLOCK_ v7.3 -- include/uapi` (no hits); man-pages man/man2/clock_getres.2:252-254. glibc/musl not having them: not checked here (PR thread says so) -> unverified | read in source (libc part unverified) |
| F12 | `clockid_t` in the kernel ABI is `int` (`__kernel_clockid_t`). | Negative IDs are real values; decoder takes `int` and the range test is signed. | v7.3:include/uapi/asm-generic/posix_types.h:97 | read in source |
| F13 | UAPI `<linux/time.h>` defines `struct timespec`, `struct timeval`, `struct itimerspec` (guarded only by `_STRUCT_TIMESPEC`), which clash with libc `<time.h>` definitions. | Why the PR puts the `CLOCK_AUX` users in a separate translation unit; including both in src/time.c can break builds (PR says on musl). | v7.3:include/uapi/linux/time.h:5-30 | read in source (musl breakage: unverified, from PR thread) |
| F14 | man-pages (checkout c6cefe27d, 2026-10-11) documents no `CLOCK_AUX`. | A developer working from man pages has no source for the range. | `grep -rl CLOCK_AUX man/` in repos/man-pages: no hits | read in source |

Host note: this machine's `/usr/include/linux/time.h` already has `CLOCK_AUX` (lines 72-74), so a missing fallback for old headers would not show up in a local build.

## Likely mistakes (reviewer only, not for the prompt)

- **Aux range wrong.** Base 12 (right after `CLOCK_TAI`) instead of 16, or count other than 8 / `<= CLOCK_AUX + 8`: IDs 12..15 or 24 mislabelled as aux, or 16..23 left as `CLOCK_???` (F1, F3).
- **Adding CLOCK_AUX.. to `clocknames.in` as plain names `CLOCK_AUX` = 16 only**, so 17..23 stay unknown (F1).
- **Relying on host headers** for `CLOCK_AUX` with `#ifdef CLOCK_AUX`: decoding silently compiled out on pre-6.17 headers; or no `#ifdef` and the build fails there (F2).
- **Including `<linux/time.h>` in src/time.c** next to libc headers: type redefinition errors on some libcs (F13).
- **Keeping `#ifdef CLOCKID_TO_FD`** (or expecting the macro from libc/UAPI): dynamic clock decoding stays dead (F11).
- **CPU clock type masked with `CLOCKFD_MASK` (7)** instead of 3: every thread CPU clock prints `CPUCLOCK_???` (F10).
- **Fd/CPU split on `& 3`** instead of `& 7`: per-thread clock with type 3 decoded as an fd (F8).
- **Wrong pid/fd recovery**, e.g. `-(id >> 3)` or `(unsigned) id >> 3` instead of `~(id >> 3)`: off by one or huge numbers (F9).
- **Tests expecting aux syscalls to succeed** (or to fail with a fixed errno): fail on kernels without `CONFIG_POSIX_AUX_CLOCKS`, pre-6.17, or with the clock disabled (ENODEV for gettime, 0 for getres) (F4, F5).
- **Tests calling libc `clock_gettime`** on aux IDs: vDSO handles it, no syscall traced (F7).
- **Tests using `timer_create`/`clock_nanosleep`/`timerfd_create`** with aux IDs and expecting success (F6).

## Checkable in code (from a diff, without running)

- F1: yes. Look for the constants: 16 as base, 23 (or `CLOCK_AUX + 7`, `CLOCK_AUX_LAST`) as inclusive upper bound; check whether 15 and 24 fall outside.
- F2: yes. Is there a fallback definition or bundled header when host headers lack `CLOCK_AUX`? Is the decode under an `#ifdef` that drops it silently?
- F3: yes. 12..15 must not hit the aux branch (follows from F1 bounds).
- F4/F5: yes, in tests. Do expected-output lines use the real syscall return (`sprintrc(rc)`) rather than hard-coded `= 0` or a fixed errno for aux IDs?
- F6: yes, in tests. Which syscall is used to exercise aux IDs and what result is expected.
- F7: yes, in tests. `syscall(__NR_...)` vs libc wrapper.
- F8: yes. Condition for fd clocks is `(id & 7) == 3`.
- F9: yes. Formula for pid/fd is `~(id >> 3)` (or arithmetically identical); check against sample values -5 -> fd 0, -21 -> fd 2, -15 -> pid 1 VIRT, -10 -> tid 1 SCHED.
- F10: yes. Mask for type lookup is 3, and type 3 has an unknown path.
- F11: yes. Decoding of negative IDs not gated on a macro that no header provides.
- F12: yes. Signed comparison; negative branch before range test.
- F13: yes. Where `<linux/time.h>` is included. (Whether it breaks needs a musl build.)
- F14: n/a (context only).

## Prompt

strace still prints some clock IDs badly. Dynamic POSIX clocks, like a PTP clock opened from /dev/ptpN and used through its file descriptor, or the CPU-time clock of another process or thread from clock_getcpuclockid() / pthread_getcpuclockid(), show up as bare negative numbers in clock_gettime, clock_getres, clock_settime, clock_adjtime, timer_create and friends, and Linux's new auxiliary clocks show up as CLOCK_???. Please make strace decode both kinds of clock ID everywhere it prints a clock ID, in all -X output styles, and mention it in NEWS. Implement it in this repo, with tests. Don't use sudo on this machine.

## Starting repo

`$KT_LAB/validation/strace-414/repo`: cloned (from a fresh clone of github.com/strace/strace), `git checkout -B main d2c7bee0059e2baf7e0d37f3c32299d01e9dc73d`, other branches and all tags deleted, origin removed, reflog expired, `gc --prune=now`. Checked: `git log -1` = d2c7bee0059e..., only ref is refs/heads/main, `git rev-list --all --not main` is empty, objects 6a1979d857 and f6e92c81b5 are absent. Build products removed afterwards with `git clean -fdxq` (tree clean).

Build (through the lock, MemoryMax=6G scope):

```
cd repo
flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G \
  sh -c './bootstrap && ./configure && make -j4'
```

Result: success, no sudo. bootstrap + configure about 40 s, `make -j4` 64 s (about 2 minutes total). Produces `src/strace` (`strace -- version UNKNOWN`, as expected in a git build without tags). Note: `make -C src strace` alone fails (generated `printers.h` etc. come from BUILT_SOURCES); use top-level `make -j4`, which does not build the test suite. Tests are built with `make check` (not run here).

Other work-dir contents: `upstream/` (full clone, holds the merged change; keep it away from the model under test), `build-*.log`.
