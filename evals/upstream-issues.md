# Upstream issues found while building cases

Bugs in merged upstream code that turned up while checking a case's facts. Each one rests on a kernel fact that the PR's author, its review and its CI all missed, which is the kind of mistake this eval measures. Status says whether it has been reported upstream.

## tokio-rs/io-uring: `SendMsgZc` fixed-buffer test leaks a notification on kernels before 6.15

- PR: [tokio-rs/io-uring#416](https://github.com/tokio-rs/io-uring/pull/416), merged as `22027cdf64ff`. Still present on master at `407099553d42`.
- Found while building a validation case from that PR (in progress).
- Status: not reported.

The PR adds `SendMsgZc::buf_index`, which sets `IORING_RECVSEND_FIXED_BUF`. Kernels before 6.15 don't support that flag for `IORING_OP_SENDMSG_ZC` (it came with `23371eac7d9a`, first in v6.15-rc1), and the PR's test skips when the request fails with `-EINVAL`.

That failure isn't the request's last completion. `io_send_zc_prep()` allocates the notification before it checks the flag (`io_uring/net.c:1245`, then `-EINVAL` at `net.c:1269`, v6.14), and `io_sendrecv_fail()` (`net.c:1511`) sets `IORING_CQE_F_MORE` on a failed zero-copy send that has one. So the `-EINVAL` completion carries `F_MORE`, and a `IORING_CQE_F_NOTIF` completion follows. v6.13 is the same (`net.c:1243`, `1267`, `1507`).

The test returns without reading that notification (`io-uring-test/src/tests/net.rs:388-393`), so it stays in the ring, and the next test reads it as one of its own completions.

Tested in VMs on Ubuntu mainline builds:
- v6.13 and v6.14: the request completes with `res=-22` and `F_MORE`, then a notification with `res=0`. Running the PR's test and then `test_tcp_sendmsg_recvmsg` fails the second with `left: 3, right: 2` (exit 101). The parent commit passes the same run, since it has no such test.
- v6.15 and v7.3: the send succeeds, and the merged commit's `tcp_zero_copy_sendmsg` tests pass on all four ring types. These runs were filtered to the zero-copy `sendmsg` tests, not the whole suite, which takes longer than the VM's 120 s timeout.
- With the notification read after the `-EINVAL` (6 lines), the same filtered run passes on v6.13 and v6.15.

## openzfs/zfs: a recreated snapshot's `.zfs/snapshot` entry keeps the old one's timestamps

- Found while building a validation case from [openzfs/zfs#19093](https://github.com/openzfs/zfs/pull/19093) (merged as `f5b2fc8e29e7`), which makes the birth time of `.zfs/snapshot/<name>` the snapshot's creation time. Present before that PR too (parent `fa4bc4dec733`).
- Status: not reported.

After `zfs destroy pool/fs@snap` and a new `zfs snapshot pool/fs@snap`, the new snapshot reuses the old one's dataset object number, so its unmounted placeholder in `.zfs/snapshot` gets the same inode number. `zfsctl_inode_lookup()` finds the old inode with `ilookup()` and keeps it, with its a/m/ctime and, after #19093, its `z_btime`. So until the new snapshot is mounted, `stat` on `.zfs/snapshot/snap` shows the destroyed snapshot's times. Once it is automounted, the times are the new snapshot's.

Tested in VMs on Ubuntu mainline 5.10, 6.1 and 7.2: destroy, wait 2 s, recreate, then `statx` with `AT_NO_AUTOMOUNT` on the entry gives the old creation time and the same inode number (for example `281474976710385` before and after on 7.2). The parent commit shows the same stale mtime.

## openzfs/zfs: a lookup through a mounted snapshot leaves it marked to be mounted again

- Found while building the same case. Present in the parent and the merged commit.
- Status: not reported.

ZFS decides in its own `d_manage` (`zpl_snapdir_manage()`) whether a walk into `.zfs/snapshot/<name>` mounts the snapshot, using an `SE_WANT_MOUNT` flag set during lookup. A walk with a trailing slash (`statx(".../snap/", AT_NO_AUTOMOUNT)`), or into a file inside the snapshot, while it is mounted leaves that flag set. After `umount`, the next lookup that should not mount, such as an `O_PATH` `statx`, mounts the snapshot again.

Tested in VMs on Ubuntu mainline 5.10, 6.1 and 7.2. Source read: `module/os/linux/zfs/zpl_ctldir.c` and `zfs_ctldir.c` at the parent commit.

## strace: on MIPS o32 before 6.16, `poke_enter=arg5=`/`arg6=` reports success but doesn't change the argument

- Series 3ae19515..9b9a89df (pushed to master directly), which adds `poke_enter=argN=VAL`. Checked at upstream `3cc750c50`.
- Found while building the [strace-series-9ef925d7](cases/strace-series-9ef925d7/case.md) case (fact F16 in its facts.md).
- Status: not reported. Read in source only, not run on MIPS.

On kernels without `PTRACE_SET_SYSCALL_INFO` (before v6.16), strace falls back to `arch_set_syscall_args()`. For o32, `src/linux/mips/set_syscall_args.c` writes args 1-4 to a0-a3 and args 5-6 into the tracee's user stack at `sp+16` and `sp+20` with `upoken()`, then returns 0.

The kernel has already read those stack slots by then. `arch/mips/kernel/scall32-o32.S` (v7.3, lines 44-70) copies arguments 5-8 from the user stack into `PT_ARG4..7` on the kernel stack before it checks for syscall tracing, and after `syscall_trace_enter` it reloads only a0-a3 from pt_regs (lines 130-136). So the value poked into user memory is never used, and strace reports nothing wrong. The facts file says v5.10 has the same order.
