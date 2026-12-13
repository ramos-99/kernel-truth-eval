# Frozen candidate list, round 2 (2026-12-07)

Criteria: criteria-2.md, sha256 d7532adf00f209ab1d9123e90fca43454541d7fe68f4afe681ddb84f5454ceb9

## 1. Seccomp and syscall tracing (libseccomp, strace)
- strace/strace#432 "Show network interface name for /dev/net/tun when -yy is given" (merged 2026-11-04). Facts: tun misc minor 200; the `iff:` line in /proc/<pid>/fdinfo/<fd> for tun (drivers/net/tun.c tun_chr_show_fdinfo), not in proc(5).
- strace/strace@9ef925d75e series "Implement set_syscall_args with PTRACE_SET_SYSCALL_INFO and arch fallbacks" + "Implement poke_enter=argN=VAL syntax" (pushed 2026-11-02, no PR). Facts: PTRACE_SET_SYSCALL_INFO from 6.16 (kernel/ptrace.c); which args it can change at entry; per-arch register fallbacks.
- strace/strace#414 "time: handle dynamic and auxiliary clocks" (merged 2026-10-22). Facts: auxiliary clocks CLOCK_AUX..CLOCK_AUX_LAST from 6.17 (include/uapi/linux/time.h, kernel/time/timekeeping.c); dynamic clock ID encoding from an fd (kernel/time/posix-clock.c).

Skipped, newest first: strace#442 (fix); #437 (fix); #434 SO_ORIGINAL_DST (two separate option layouts that don't chain, nothing version-dependent); strace 563abd39b7 CLONE_UNTRACED (fix); libseccomp's features (notify addfd 2026-04-08, SCMP_ACT_TRAPX 2026-04-09) come after the three above in date order.

## 2. Rust syscall bindings (nix, rustix, libc)
- rust-lang/libc#5773 "Linux: add fs-verity uapi bindings" (merged 2026-12-05). Facts: FS_IOC_* numbers encode struct sizes (include/uapi/linux/fsverity.h); FS_IOC_READ_VERITY_METADATA from 5.12.
- rust-lang/libc#5538 "unix: ICMP6_FILTER definitions" (merged 2026-10-26). Facts: Linux's icmp6_filter bit set means block, opposite of RFC 3542/BSD (net/ipv6/raw.c icmpv6_filter); option at SOL_ICMPV6.
- rust-lang/libc#5564 "glibc: FD-based mount API" (merged 2026-10-18). Facts: fsopen/fsconfig/fsmount/move_mount/open_tree from 5.2, mount_setattr from 5.12 (fs/namespace.c, fs/fsopen.c); flag and command values in include/uapi/linux/mount.h.

Skipped, newest first: libc#5792 tzset (no kernel side); libc#5775 (macro change); libc#5762 MMC ioctls (needs MMC hardware); nix#2717, rustix#1737 (fixes); every other nix and rustix PR in the window is a fix, docs, MSRV or a non-Linux port.

## 3. systemd (namespaces, mounts, cgroups, pidfd, fanotify)
- systemd/systemd#44914 "seccomp-util: block all ways of creating mount namespaces" (merged 2026-11-21). Facts: UNSHARE_EMPTY_MNTNS (7.4), OPEN_TREE_CLONE / OPEN_TREE_NAMESPACE on open_tree and open_tree_attr (6.15), fsmount creating a mount namespace; seccomp runs before the kernel's flag checks.
- systemd/systemd#44089 "udev: reimplement device watch with fanotify" (merged 2026-10-11). Facts: fanotify mark and event semantics on device nodes, required init flags by version (fs/notify/fanotify).
- systemd/systemd#42378 "udev: run workers in sibling cgroup and use cgroup.kill" (merged 2026-06-19). Facts: cgroup.kill from 5.14 (kernel/cgroup/cgroup.c); cgroup v2 no-internal-processes rule.

Skipped, newest first: #45065, #45033, #44283, #44851, #44657, #44583, #44330, #44263, #44139, #43773 (fixes); #45004 (one sysctl line); #44918, #44749, #43762 (not features or no chained kernel facts); #44288 vmspawn, #43728 journal tags, #42921 varlink (no kernel facts); #44254 (cgroup path helpers, one fact); #43509 (fixes #41603); #43298 (helper not used yet); #42388 (pids.max, one fact).

## Draw
seed = torvalds/linux master SHA at draw time; order by sha256(seed + ":" + id) ascending, id as written above (repo#number or repo@sha).
