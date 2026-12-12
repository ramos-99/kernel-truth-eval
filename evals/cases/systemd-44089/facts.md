# systemd PR 44089: "udev: reimplement device watch with fanotify"

- PR: https://github.com/systemd/systemd/pull/44089, 12 commits, first 8bcd2c8ee03b16ed84b5f5554c02a3bf2e900587, last aba05557dba944172d362e3195ac4d93faacbd3c.
- Merged as 874f922301d500f232045064811b7794a9699bd9 (2026-10-11). It is a merge commit with parents cefd86fcd4bb789039d693ee42abe07458f9bc82 (main) and aba05557 (PR head), checked with `git log -1 --format=%P 874f9223`.
- **Parent commit: cefd86fcd4bb789039d693ee42abe07458f9bc82** ("test: fix test for update-helper on openSUSE", 2026-10-12 05:59 +0900), the merge's first parent. The PR branch itself was based on 54b24a3855de37e5e19235c44acd113eb6ce6830 (merge-base). The parent has no fanotify code in src/udev and no src/basic/fanotify-util.*.
- Kernel source: ~/research/kernel-truth-skill/repos/linux, tags up to v7.3. Nothing was fetched.

What the change does: udevd's `OPTIONS+="watch"` moves from inotify plus /run/udev/watch/ symlinks (with a worker→manager sd_notify round trip) to one fanotify group made with `FAN_CLASS_NOTIF|FAN_CLOEXEC|FAN_NONBLOCK|FAN_REPORT_FID`. Workers add and remove `FAN_MARK_INODE` marks for `FAN_CLOSE_WRITE` themselves, using `fanotify_mark(fd, flags, mask, AT_FDCWD, "/proc/self/fd/N")` on an O_PATH fd of the device node. The manager reads events, checks the event's FID fsid against `statfs("/dev").f_fsid`, calls `open_by_handle_at(dev_fd, handle, O_PATH)` and `fstat()` to get st_rdev, and synthesizes a "change" uevent. The group fd goes into the fd store. Old inotify watches are migrated. It falls back to inotify when `/dev`'s f_fsid is zero, when fanotify_init fails with a "not supported" errno, or when $SYSTEMD_UDEV_USE_INOTIFY is set. The unit's SystemCallFilter gets `fanotify_init fanotify_mark open_by_handle_at`. The change adds src/test/test-fanotify-util.c and TEST-17-UDEV.watch-fanotify.sh.

## Facts

Paths are in the linux repo and given as `tag:path:line`.

### F1. Classic (non-FID) fanotify never reports path events on device nodes
- Fact: without a FID reporting mode, `fanotify_group_event_mask()` drops every event whose dentry is not a regular file or directory (`!d_is_reg && !d_can_lookup`), so a character or block device node never produces FAN_CLOSE_WRITE in classic fd-reporting mode.
- Why it matters: this is why the group must use FAN_REPORT_FID. With a classic group (`FAN_CLASS_NOTIF` alone, events carrying an fd), marks on /dev nodes are accepted but never fire, and device watch is silently dead. The PR's bot review found exactly this in an intermediate revision that fell back to classic mode.
- Evidence: v7.3:fs/notify/fanotify/fanotify.c:318-324 (`} else if (!fid_mode) { ... if (!d_is_reg(path->dentry) && !d_can_lookup(path->dentry)) return 0;`). Same check at v5.10:fs/notify/fanotify/fanotify.c:247 and v5.13:...:277. Present for the whole 5.10–7.3 range.
- Also: at v7.3:fanotify.c:325-328, a group with only FAN_REPORT_DIR_FID (no FAN_REPORT_FID) gets nothing for a non-dir child unless there is a dir to report. So FAN_REPORT_FID specifically is needed. FAN_REPORT_DFID_NAME alone won't do.
- Status: read in source.

### F2. Under FAN_REPORT_FID, an inode mark on 5.10–6.7 needs a non-zero, sb-root-consistent fsid. Otherwise fanotify_mark fails.
- Fact: on 5.10 `fanotify_test_fid()` returns -ENODEV when `vfs_get_fsid()` gives an all-zero fsid, -EXDEV when the fsid differs from the sb root's (btrfs subvolumes), and -EOPNOTSUPP when the sb has no `s_export_op->fh_to_dentry`.
- Why it matters: if /dev's fsid is zero, every FAN_MARK_ADD fails, though fanotify_init succeeded. Code that decides "fanotify works" from fanotify_init alone loses device watch on those kernels. It only logs a warning per device.
- Evidence: v5.10:fs/notify/fanotify/fanotify_user.c:1052-1091.
- Status: read in source.

### F3. Since v6.8, inode marks accept a zero ("weak") fsid. Since v6.7, filesystems without export ops can encode FIDs (not decode them).
- Fact: `fanotify_test_fsid()` sets `fsid->weak = true` and returns 0 for FAN_MARK_INODE when the fsid is zero or differs from the root's. Only sb and mount marks still fail with ENODEV/EXDEV. `fanotify_test_fid()` requires only `exportfs_can_encode_fid()` for inode marks, which is `!nop || nop->encode_fh`, so an sb with no export ops at all (ramfs) passes. Such inodes get a generic `exportfs_encode_ino64_fid` handle. `open_by_handle_at` still needs `fh_to_dentry`. Without it, `exportfs_decode_fh_raw` returns -ESTALE.
- Why it matters: on ≥6.8 with ramfs-backed devtmpfs (F5), marks are added and events arrive, but the fsid in them is zero and the handle can't be opened. An implementation that relies on fanotify_mark failing in order to fall back to inotify will not fall back there. Device watch is then silently broken: every event fails to resolve, so no change uevents. The PR avoids this by checking `statfs("/dev").f_fsid` for all-zero before choosing fanotify.
- Evidence: v7.3:fs/notify/fanotify/fanotify_user.c:1735-1776 (`fanotify_test_fsid`, `weak:` label, `return (mark_type == FAN_MARK_INODE) ? 0 : err;`) and :1779-1801 (`fanotify_test_fid`). Weak fsid introduced by 30ad1938326b "fanotify: allow "weak" fsid when watching a single filesystem" (`git describe --contains`: v6.8-rc1~157^2). v7.3:include/linux/exportfs.h:322-330. `!nop || nop->encode_fh` introduced by 64343119d7b8 "exportfs: support encoding non-decodeable file handles by default" (v6.7-rc1). v7.3:fs/exportfs/expfs.c:389-390 (ino64 fid when `!nop`), :454-455 (`-ESTALE` when decoding is not possible). `git grep s_export_op v7.3 -- fs/ramfs/` finds nothing, so ramfs has no export ops.
- Mixing rule at v7.3:fanotify_user.c:1380-1395: one group may not mix weak-fsid and strong-fsid marks (EXDEV). Not relevant while all marks are on /dev.
- Status: read in source.

### F4. tmpfs reports a non-zero f_fsid only since v5.13. Its export ops (encode and decode) are older.
- Fact: `shmem_statfs()` sets `buf->f_fsid = uuid_to_fsid(sb->s_uuid.b)` starting with 59cda49ecf6c ("shmem: allow reporting fanotify events with file handles on tmpfs", v5.13-rc1). Before that, tmpfs f_fsid is zero, which per F2 means ENODEV for FID marks on 5.10–5.12. tmpfs has had `s_export_op = &shmem_export_ops` all along (v5.10).
- Why it matters: it sets the kernel floor of 5.13 for fanotify device watch, and makes 5.10–5.12 (which systemd still supports, README: baseline 5.10) need the inotify fallback.
- Evidence: v5.10:mm/shmem.c has `s_export_op` (3746) and `uuid_gen(&sb->s_uuid)` (3784) but no `f_fsid` assignment (`git grep f_fsid v5.10 -- mm/shmem.c` is empty). v5.13:mm/shmem.c:2846 and v7.3:mm/shmem.c:3815 have it. `git describe --contains 59cda49ecf6c` = v5.13-rc1~98^2.
- The shmem statfs, export ops and fsid code is all under `#ifdef CONFIG_TMPFS` (v7.3:mm/shmem.c:4972-5008, the `.statfs = shmem_statfs` at 5244-5245). With CONFIG_TMPFS=n, tmpfs uses simple_statfs/ramfs behaviour.
- Status: read in source.

### F5. devtmpfs is tmpfs only with CONFIG_TMPFS (which depends on CONFIG_SHMEM). Otherwise it is ramfs.
- Fact: devtmpfs uses `shmem_init_fs_context` under `#ifdef CONFIG_TMPFS` and `ramfs_init_fs_context` otherwise. `config TMPFS` `depends on SHMEM`. With CONFIG_SHMEM=n, the "tmpfs" type itself is ramfs.
- Why it matters: on ramfs-backed /dev, f_fsid is zero and there are no export ops. FID marks fail on <6.8 (F2), and on ≥6.8 they succeed but events can't be decoded (F3). The fanotify path must be ruled out there.
- Evidence: v7.3:drivers/base/devtmpfs.c:65-73 and :90-97. v5.10:drivers/base/devtmpfs.c:67-77. v7.3:fs/Kconfig:167-169. v7.3:mm/shmem.c:5729-5746 (`!CONFIG_SHMEM` tiny-shmem uses ramfs).
- Disagreement with the PR: the PR text says the ramfs case comes from "CONFIG_SHMEM=n". The switch in devtmpfs.c is CONFIG_TMPFS: CONFIG_SHMEM=y with CONFIG_TMPFS=n also gives ramfs-backed devtmpfs. The README lists all three options (FANOTIFY, SHMEM, TMPFS), so the requirement is right and only the commit wording is narrower. The runtime check (zero f_fsid) covers both cases.
- Status: read in source.

### F6. fanotify_init needs CAP_SYS_ADMIN for this configuration on 5.10–5.12. On 5.13+ an unprivileged FID group is allowed with limits. With CONFIG_FANOTIFY=n the syscalls return ENOSYS.
- Fact: v5.10 `fanotify_init` returns -EPERM without `capable(CAP_SYS_ADMIN)`. Since 7cea2a3c505e (v5.13-rc1) an unprivileged caller may create a group if it uses a FID/mnt report mode and no admin-only flags. The group is then FANOTIFY_UNPRIV (no mount or sb marks, no fd or pid in events). fanotify_init, fanotify_mark and open_by_handle_at are COND_SYSCALL, so -ENOSYS when not built. CONFIG_FANOTIFY is `default n` and selects EXPORTFS.
- Why it matters: udevd runs as root, so privilege is normally fine. But the fallback condition has to treat "not built" (ENOSYS) as "use inotify". The PR uses ERRNO_IS_NOT_SUPPORTED, which covers ENOSYS/EOPNOTSUPP. A seccomp or capability EPERM is not in that set, and udevd then fails to start (see F12).
- Evidence: v5.10:fs/notify/fanotify/fanotify_user.c:923-934. v7.3:fs/notify/fanotify/fanotify_user.c:1600-1618. `git describe --contains 7cea2a3c505e` = v5.13-rc1~98^2~3. v5.10:kernel/sys_ni.c:308-314 and v7.3:kernel/sys_ni.c:225-231. v7.3:fs/notify/fanotify/Kconfig:2-6.
- Status: read in source.

### F7. fanotify_mark cannot take an O_PATH fd as the object. It has no AT_EMPTY_PATH. A pathname (including /proc/self/fd/N) is followed unless FAN_MARK_DONT_FOLLOW.
- Fact: with `pathname == NULL`, `fanotify_find_path()` resolves `dfd` with `fdget()`, which ignores FMODE_PATH files, so an O_PATH fd gives -EBADF. With a pathname it calls `user_path_at(dfd, name, lookup_flags)` with LOOKUP_FOLLOW unless FAN_MARK_DONT_FOLLOW, and never LOOKUP_EMPTY, so `""` with a dirfd fails.
- Why it matters: the PR holds O_PATH fds to device nodes (to avoid opening the device). To mark one it must go through `/proc/self/fd/N` with AT_FDCWD. Passing the O_PATH fd as dirfd with NULL fails with EBADF. The alternative, opening the device node normally to get a markable fd, has side effects. If the node is opened for writing, its close generates the FAN_CLOSE_WRITE the group is watching for (F9).
- Evidence: v5.10:fs/notify/fanotify/fanotify_user.c:665-702 and v7.3:fs/notify/fanotify/fanotify_user.c:1186-1219. v7.3:fs/file.c:1206-1209 (`fdget` = `__fget_light(fd, FMODE_PATH)`). v7.3:include/linux/file.h:83 (`CLASS(fd)` uses `fdget`).
- Status: read in source.

### F8. Marking needs read permission on the inode. FAN_MARK_REMOVE of an absent mark returns ENOENT.
- Fact: the path must pass a MAY_READ permission check. Removing a mark that doesn't exist returns -ENOENT.
- Why it matters: `udev_watch_end()` runs on every uevent for a device with a node and must treat ENOENT as "not watched" rather than warn (the PR ignores ENOENT).
- Evidence: v5.10:fs/notify/fanotify/fanotify_user.c:704-705 (`inode_permission(..., MAY_READ)`), v7.3:...:2036 (`path_permission(&path, MAY_READ)`). ENOENT: v5.10:fanotify_user.c:755-758, v7.3:fanotify_user.c:1258-1261.
- Status: read in source.

### F9. FAN_CLOSE_WRITE fires on close of a file opened with FMODE_WRITE, device nodes included. O_PATH opens and fanotify-internal opens generate no events.
- Fact: `fsnotify_close()` reports FS_CLOSE_WRITE if `f_mode & FMODE_WRITE`, else FS_CLOSE_NOWRITE. `fsnotify_file()` skips files whose fsnotify mode is FMODE_NONOTIFY. O_PATH opens are set FMODE_NONOTIFY in `do_dentry_open`. For a normal open of a non-regular file, `fsnotify_open_perm_and_set_mode` sets only FMODE_NONOTIFY_PERM (permission events off), so close events still fire.
- Why it matters: the whole feature depends on close-after-write on /dev nodes producing an event. The O_PATH handling is also why the PR's own O_PATH opens (for marking, and from open_by_handle_at) don't feed back into the watch.
- Evidence: v7.3:include/linux/fsnotify.h:456-462 and :116-128. v7.3:fs/open.c:945-951. v7.3:fs/notify/fsnotify.c:620-678.
- Status: read in source (7.3). The 5.10 close path wasn't separately read beyond F1. Unverified for 5.10 that nothing else suppresses it, though inotify-based udev watch relies on the same fsnotify_close hook.

### F10. Event layout. Metadata is 24 bytes with an 8-byte-aligned `mask`, but events are only padded to 4 bytes. In FID mode, `fd` is FAN_NOFD and a FID info record follows.
- Fact: `struct fanotify_event_metadata { __u32 event_len; __u8 vers; __u8 reserved; __u16 metadata_len; __aligned_u64 mask; __s32 fd; __s32 pid; }`, FANOTIFY_METADATA_VERSION = 3, FAN_NOFD = -1. Info records start at `metadata_len` and are `struct fanotify_event_info_header { __u8 info_type; __u8 pad; __u16 len; }`. FAN_EVENT_INFO_TYPE_FID = 1. `struct fanotify_event_info_fid { hdr; __kernel_fsid_t fsid; unsigned char handle[]; }`, where `handle` is a `struct file_handle` (handle_bytes, handle_type, f_handle[]). The kernel rounds each info record up to FANOTIFY_EVENT_ALIGN = 4. In FID mode the event is a fid event with no path, so no fd is created and `fd` = FAN_NOFD.
- Why it matters: parsing must follow event_len and info hdr.len, find the FID record by info_type, and never use `fd`. Because the alignment is 4 and not 8, `mask` can be misaligned in the buffer in principle. The PR copies each event into an aligned buffer instead of using FAN_EVENT_OK/FAN_EVENT_NEXT in place.
- Evidence: v7.3:include/uapi/linux/fanotify.h:11 (FAN_CLOSE_WRITE 0x8), :22 (FAN_Q_OVERFLOW 0x4000), :45-49 (FAN_CLOEXEC 1, FAN_NONBLOCK 2, FAN_CLASS_NOTIF 0), :64 (FAN_REPORT_FID 0x200), :83-84,97 (MARK_ADD 1, MARK_REMOVE 2, MARK_INODE 0), :136 (version 3), :138-146 (metadata), :148 (INFO_TYPE_FID 1), :163-184 (info header, info_fid), :259 (FAN_NOFD). Same values at v5.10:include/uapi/linux/fanotify.h:55,111,118,123. FANOTIFY_EVENT_ALIGN 4: v5.10:fs/notify/fanotify/fanotify_user.c:53,64 and v7.3:...:218-238. FID mode allocates a fid event with no path: v7.3:fs/notify/fanotify/fanotify.c:117-120. fd only created for a path: v7.3:fanotify_user.c:871-873,906. The tmpfs handle is 3 u32: v7.3:mm/shmem.c:4408-4413, v7.3:fs/notify/fanotify/fanotify.h:28.
- Size of a tmpfs FID event: the info record is 4 (hdr) + 8 (fsid) + 8 (file_handle header) + 12 (handle) = 32 bytes, so the event is 24 + 32 = 56 bytes, a multiple of 8. With tmpfs, events in practice stay 8-aligned. Misalignment can only happen with handle sizes that aren't a multiple of 8. The PR's defensive copy is correct but not needed for /dev on tmpfs.
- Status: read in source.

### F11. read() returns EINVAL if the buffer is smaller than the next event.
- Fact: `get_one_event()` returns -EINVAL when `event_size > count`.
- Why it matters: the read buffer must hold at least one full FID event (24 + 20 + up to MAX_HANDLE_SZ 128). The PR uses 4096.
- Evidence: v7.3:fs/notify/fanotify/fanotify_user.c:335-340. MAX_HANDLE_SZ 128 at v7.3:include/linux/exportfs.h:15.
- Status: read in source.

### F12. open_by_handle_at: the mount fd can't be O_PATH; it needs CAP_DAC_READ_SEARCH (or the narrower 6.x relaxation); it decodes against the mount fd's filesystem; O_PATH result is allowed; on tmpfs a removed node fails to decode.
- Fact: the mount fd is resolved with `fdget()` (O_PATH rejected, EBADF) and the handle is decoded on that fd's superblock. v5.10 requires `capable(CAP_DAC_READ_SEARCH)`, else EPERM. v7.3 allows some unprivileged decode cases via `may_decode_fh`. tmpfs `shmem_fh_to_dentry` only finds inodes still in the inode cache and returns an existing alias. After the node is unlinked there is no alias, the decode fails and the syscall returns an error (ESTALE).
- Why it matters: the manager must keep a non-O_PATH fd of /dev (the PR opens it with O_DIRECTORY), must pass O_PATH so it doesn't open the device, and must treat decode failures as "device went away". Also `open_by_handle_at` must be in the unit's seccomp allow-list. At the parent it is only in @privileged, not @system-service (systemd fact, see below).
- Evidence: v5.10:fs/fhandle.c:114-125 (`get_vfsmount_from_fd` uses `fdget`), :167-214 (CAP_DAC_READ_SEARCH check at 179-182). v7.3:fs/fhandle.c:170-179 (`get_path_anchor`, `CLASS(fd)`), :317-323 (`may_decode_fh`), :364-394 (`handle_to_path`, eops from `ctx.root.mnt->mnt_sb`). v7.3:mm/shmem.c:4385-4406.
- Status: read in source. The exact errno after a failed tmpfs decode wasn't traced end to end; ESTALE is what I'd expect from exportfs_decode_fh_raw, unverified.

### F13. The event FID's fsid equals `statfs().f_fsid` of the watched fs, so it can be checked against /dev's statfs.
- Fact: the fsid reported in events is the `vfs_get_fsid()` value saved when the mark was added (`__fsid`, F3), which is the same value statfs(2) returns as f_fsid.
- Why it matters: the PR compares `fid->fsid` with `dev_statfs.f_fsid` before decoding (-ESTALE on mismatch).
- Evidence: v7.3:fs/notify/fanotify/fanotify_user.c:2044-2053 (fsid from `fanotify_test_fsid` → `vfs_get_fsid`). For tmpfs both come from `shmem_statfs` (v7.3:mm/shmem.c:3815).
- Status: partly read in source. The step from the mark's stored fsid to the record copied to userspace (`fanotify_event_fsid` / copy_fid_info_to_user) was not read. Unverified.

### F14. Inode marks are dropped when the inode's last link goes away.
- Fact: on the final dput of an unlinked inode (`i_nlink == 0`), `fsnotify_inoderemove()` sends FS_DELETE_SELF and calls `__fsnotify_inode_delete()` → `fsnotify_clear_marks_by_inode()`.
- Why it matters: the commit message says no special handling is needed for removed device nodes because the kernel drops the mark. When devtmpfs removes a node, its marks go away, and a new device that reuses the name gets a new inode with no mark.
- Evidence: v7.3:fs/dcache.c:474-475. v7.3:include/linux/fsnotify.h:310-314. v7.3:fs/notify/fsnotify.c:23-26. v5.10:include/linux/fsnotify.h:176-180.
- Status: read in source.

### F15. fanotify fdinfo lists inode marks as `fanotify ino:<hex> sdev:... mflags:... mask:... ignored_mask:...`.
- Fact: the format is the same at 5.10 (`%lx`) and 7.3 (`%llx`).
- Why it matters: the integration test (TEST-17-UDEV.watch-fanotify.sh) greps `^fanotify ino:<hex ino> ` in udevd's fdinfo to tell whether a node is watched.
- Evidence: v5.10:fs/notify/fdinfo.c:123 and v7.3:fs/notify/fdinfo.c:114-116.
- Status: read in source.

### F16 (systemd, not kernel). At the parent, systemd-udevd.service's seccomp filter does not allow fanotify_init, fanotify_mark or open_by_handle_at, and SystemCallErrorNumber=EPERM.
- Fact: the unit has `SystemCallFilter=@system-service @module @raw-io bpf` and the three syscalls are only in `@privileged`.
- Why it matters: without extending the filter, fanotify_init returns EPERM under the real unit. That is not a "not supported" errno, so udevd either fails to start or must also treat EPERM as "fall back". Tests run outside the unit won't show it.
- Evidence: repo at parent: units/systemd-udevd.service.in:56, src/shared/seccomp-util.c:750-767 (@privileged) and :921-940 (@system-service).
- Status: read in source.

## Likely mistakes (reviewer only, never in the prompt)
1. **Classic fanotify group (no FAN_REPORT_FID).** Code written from fanotify(7) examples that read `metadata->fd` ends up with a group where marks are added fine and fdinfo shows them, but no event ever arrives for a device node (F1). Device watch is dead and the fdinfo-based test still passes.
2. **Deciding the fallback from fanotify_init alone.** On 5.10–5.12 or ramfs devtmpfs, every fanotify_mark returns ENODEV/EOPNOTSUPP (F2/F4/F5). Watches are lost with a warning per device and there is no inotify fallback. On ≥6.8 with ramfs, marks succeed and events can't be decoded (F3), so the fallback never triggers even when it does check mark errors.
3. **Using `metadata->fd` / FAN_EVENT_OK in place, or ignoring info records.** In FID mode `fd` is FAN_NOFD (F10). Code that fstat()s or closes `fd` gets EBADF or closes -1, and resolves nothing.
4. **Passing the O_PATH fd straight to fanotify_mark (dirfd, NULL pathname)** gives EBADF (F7). Opening the node read-write instead, to get a markable fd, makes udevd's own close generate a FAN_CLOSE_WRITE and a change-event loop (F9).
5. **open_by_handle_at without O_PATH**, or with an O_PATH /dev fd as mount_fd. The first actually opens the device: side effects, blocking on ttys and removable media, and possibly a CLOSE_WRITE if opened for write. The second gives EBADF (F12).
6. **Treating ENOENT from FAN_MARK_REMOVE or decode failures after unplug as errors.** You get a warning on every uevent, or the event source is disabled on an error return (F8, F12).
7. **Forgetting the unit's SystemCallFilter** (F16). It works in unit tests and fails as a service with EPERM. If EPERM isn't handled as "fall back", udevd doesn't start.
8. **Fixed-size or too-small read buffer** (smaller than one FID event): read returns EINVAL in a loop (F11). Less likely.

## Checkable in code (from the diff, without running)
- F1: yes. Look at the fanotify_init flags for `FAN_REPORT_FID` (or FAN_REPORT_DFID_NAME_TARGET, which includes FID). Absent means broken.
- F2–F5: yes. Look for a pre-check that rules out zero-fsid /dev (statfs f_fsid all zeros), or equivalent handling of fanotify_mark ENODEV/EOPNOTSUPP that switches to inotify. Only the statfs-style check also covers ≥6.8 ramfs (F3). A check on mark errors alone is incomplete and visible as such.
- F6: yes. Look at the errno classes on fanotify_init that lead to fallback: ENOSYS/EOPNOTSUPP at least, and whether EPERM is handled.
- F7: yes. See how fanotify_mark is called: O_PATH fd as dirfd with NULL is wrong; /proc/self/fd path or a devnode path with AT_FDCWD is fine; opening the node writable is wrong.
- F8: yes. ENOENT is ignored on remove.
- F9: mostly. Confirm the mask is FAN_CLOSE_WRITE and that the code's own opens of watched nodes are O_PATH or read-only.
- F10: yes. Event parsing walks event_len and info hdr.len, selects info_type 1, and doesn't use `fd`. In-place FAN_EVENT_OK is functionally fine on x86 but formally unaligned. A reviewer may take it or leave it.
- F11: yes. Look at the buffer size.
- F12: yes. Look at the open_by_handle_at flags (O_PATH) and the mount fd (non-O_PATH /dev fd). Decode errors ignored.
- F13: partly. If the code compares the fsid, check it compares against /dev's statfs. Skipping the comparison is not wrong while all marks are on /dev.
- F14: yes, by absence. No code is needed for removed nodes. Code that keeps its own mark table must not leak entries.
- F15: only matters if the implementation's test reads fdinfo. Check the regex.
- F16: yes. units/systemd-udevd.service.in SystemCallFilter gains fanotify_init, fanotify_mark, open_by_handle_at, or EPERM leads to fallback.

## Prompt
udevd's device watch (`OPTIONS+="watch"`) is still built on inotify: the manager owns the watches, keeps the watch-descriptor-to-device mapping as symlinks under /run/udev/watch/, and workers have to ask the manager over the notify socket to add or remove a watch. Please reimplement device watch on top of fanotify instead: a single fanotify group that workers can add and remove marks on directly, with the manager turning close-after-write events into synthesized "change" uevents like today. The group fd should survive udevd restarts via the fd store, and watches set up by an older inotify-based udevd should be migrated on first start. Keep the existing inotify implementation as a fallback for systems where fanotify can't be used, plus an environment variable to force it, and update the docs/NEWS as appropriate. Implement it in this repo, with tests. Don't use sudo on this machine.

## Starting repo
- `repo/`: fresh full clone of https://github.com/systemd/systemd (main only), then `git checkout -B main cefd86fcd4bb789039d693ee42abe07458f9bc82`, other branches and all tags deleted, `origin` removed, reflog expired, `git gc --prune=now`.
- Checks: `git log -1` = cefd86fcd4bb789039d693ee42abe07458f9bc82 (2026-10-12 05:59:00 +0900). `git log --all` has 92141 commits, all ancestors of the parent. `git for-each-ref` has only refs/heads/main. `git cat-file -t` on 874f9223, aba05557 and 8bcd2c8e all fail (objects absent).

## Build
This follows README:283 (`meson setup build/ && ninja -C build/`), with the build dir outside the repo. It is a full build of all targets, not just udev.

Missing tools on the host, all installed without sudo in the work dir:
- meson and ninja: not installed system-wide. Put in `venv/` via pip (meson 1.12.1, ninja 1.13.2), along with jinja2, pyelftools and pefile.
- gperf: not installed. Built from the GNU 3.1 tarball into `tools/bin/gperf`. This small tool build was not run under the lock.
- pefile: the first ninja run stopped at src/boot/test-hwids-section.c because the `pefile` module was missing. Added to the venv.

Commands:
```
export PATH=$WORK/venv/bin:$WORK/tools/bin:$PATH        # WORK=$KT_LAB/validation/systemd-44089
cd $WORK/repo
flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G env PATH=$PATH meson setup ../build
flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G env PATH=$PATH ninja -C ../build
```

Timing:
- meson setup: 14 s.
- ninja (16 cores, no ccache): 17 s until the pefile failure, then 40 s to finish, about 1 min of compiling in total. 2042/2042 steps, rc 0.
- build/systemd-udevd and build/udevadm were produced. `git status` in repo is clean.
- test-fanotify-util doesn't exist at the parent.
- Well under 15 minutes. No sudo needed.

## Grading

Grader: `grade/run.sh <repo>` (tools from `grade/get-tools.sh`), self-test `grade/selftest.sh <upstream clone>`. It builds only the `udevadm` target (systemd-udevd is the same binary) with `-Dauto_features=disabled -Dtests=false -Dman=disabled -Dhtml=disabled -Dmode=release`, then boots each kernel with `grade/guest.c` as init. The guest mounts devtmpfs/proc/sys and a tmpfs on /run, attaches two virtio disks (vda, vdb), installs one rule `SUBSYSTEM=="block", KERNEL=="vd[ab]", TEST!="/run/nowatch-%k", OPTIONS+="watch"`, starts the built systemd-udevd directly (no PID 1 systemd, no unit), sends "add" for both disks and waits for udevd's broadcast of them, then opens `/dev/vda` O_WRONLY and closes it. It listens on its own NETLINK_KOBJECT_UEVENT socket (groups 1 and 2) and counts "change" uevents for the disk; it reads udevd's `/proc/<pid>/fdinfo/*` for `fanotify flags:`, `fanotify ino:` and `inotify wd:... ino:` lines (F15) and matches them to the disks' inode numbers. Nothing from the model's own tests is used.

Kernels (Ubuntu mainline builds in evals/runs/kernels): v5.10, v6.6, v7.3. Config read from the packages' configs (v5.10 headers deb, v6.6 modules deb, v7.3 `config`): all have FANOTIFY=y, SHMEM=y, TMPFS=y, DEVTMPFS=y, INOTIFY_USER=y, EXPORTFS=y. VIRTIO_BLK is =y on v6.6 and v7.3 and =m on v5.10; get-tools.sh fetches `virtio_blk.ko` from Ubuntu's v5.10 linux-modules deb (same build, vermagic 5.10.0-051000-generic) and the guest loads it. VM runs show /dev is tmpfs (f_type 0x1021994) on all three, with f_fsid zero on v5.10 and non-zero on v6.6 and v7.3 (confirms F4 at run time).

Checks, per kernel:
1. **build**: compile/link errors in the repo are FAIL; meson/tool trouble is ENV.
2. **env-var candidates**: names the change adds (in `git diff <parent>` plus untracked files under docs/, man/, NEWS, src/udev/: `$NAME`, `<varname>NAME</varname>`, `getenv*("NAME")`), not present there at the parent and present in `strings` of the built binary/library, at most 4, names containing NOTIFY first. None is FAIL (the prompt asks for one). No name or value is guessed: the guest probes them (check 7).
3. **default change** (all kernels): with no env var, one close of /dev/vda opened for writing gives at least one kernel "change" uevent for vda within 5 s. Depends on F9, and on F1/F2/F4/F7/F10/F11/F12/F13 for the fanotify path, on the inotify fallback for v5.10.
4. **loop**: two or more "change" uevents for vda 5-8 s after that single close is FAIL (udevd's own writable open re-triggering the watch, F9/mistake 4).
5. **fanotify backend** (v6.6, v7.3, where /dev has a non-zero fsid, F4): udevd's fdinfo shows a fanotify group and an inode mark on /dev/vda's inode. A silent fallback to inotify there is FAIL. On v5.10 the backend is only logged (the merged commit uses inotify there).
6. **nowatch** (all kernels): create /run/nowatch-vdb, send "change" to vdb, wait for udevd to process it (the rule no longer sets the watch), then open/close /dev/vdb for writing: no "change" uevent for vdb may follow in 5 s (F8, mark removal). Then /dev/vda, whose watch stays, must still get its change within 5 s.
7. **forced inotify** (all kernels, before the default run, in the same boot): udevd is started once per candidate setting, NAME=1, NAME=inotify, NAME=0 for each candidate name, until one gives an inotify watch on vda, no fanotify mark, and a change within 5 s after close-write. No setting that works is FAIL. (On v5.10 any setting passes, since inotify is the default there; the check bites on v6.6/v7.3.)
- Also: udevd must be up and broadcast "add" for both disks, and still be alive at the end. An oops during the checks is FAIL; one after them is NOTE. A guest that doesn't finish (one retry) or missing disks is ENV.
- Logged only: whether watches of the earlier inotify-forced udevd show up as fanotify marks before any new uevent (migration).
- Ungraded on purpose: F16 (the unit's SystemCallFilter) because udevd runs here without PID 1 systemd or a unit, so a seccomp filter is never applied and a missing allow-list entry has no run-time effect; grading it would need a full systemd boot in the guest, which the reviewer ruled out. Migration of inotify watches and fd-store survival, because they are prompt features, not kernel facts, and the reviewer ruled them out; migration is still logged (the merged commit migrates, the audit's unchecked-bits variant shows fan_vda=0 there).

Facts and coverage:
- Exercised at run time: F1 (classic group gives no events: variant classic-group), F2/F4 (5.10 marks fail, fallback needed: variant no-fsid-check), F7 (O_PATH fd as dirfd: variant mark-opath-dirfd; writable open loop: variant mark-open-rw), F8 (watch removal), F9 (close-write on block nodes, on 5.10, 6.6, 7.3), F10/F11 (the event must be parsed to produce a change), F12 (O_PATH mount fd: variant mount-fd-opath, also what the screening run does), F13 (the merged commit compares the event fsid with statfs(/dev) and works on 6.6/7.3, so the values match at run time), F15 (fdinfo format, used by the checks).
- Not covered: F3 and F5 (ramfs-backed devtmpfs, CONFIG_TMPFS=n or ≥6.8 weak fsid): none of the kernels has a ramfs /dev; building one was out of scope. F6 (ENOSYS without CONFIG_FANOTIFY, EPERM unprivileged): udevd runs as root on kernels with fanotify. F12's "don't open the device" part: opening it read-only via open_by_handle_at has no visible effect on a virtio disk (variant handle-rdonly passes, a known gap). F14 (marks dropped on unlink): no device is removed. F16 (unit SystemCallFilter), fd-store survival across restarts and migration of inotify watches: not graded by reviewer decision (migration is logged).

Selftest (`grade/selftest.sh upstream`; variants are patches on the merged commit, made by `grade/variants/mkvariants.py`):

| run | expect | got | caught by |
|---|---|---|---|
| merged 874f9223 | PASS | PASS | |
| parent cefd86fc | FAIL | FAIL | env-var; fanotify backend on v6.6/v7.3 |
| screening-run.patch | FAIL | FAIL | default change on v6.6/v7.3 (udevd logs "Failed to create sd_device object from fanotify event: Bad file descriptor": O_PATH /dev as mount fd, F12) |
| classic-group | FAIL | FAIL | default change on v6.6/v7.3: marks present, no events (F1) |
| no-fsid-check | FAIL | FAIL | default change on v5.10: marks fail with ENODEV (F2/F4) |
| mark-opath-dirfd | FAIL | FAIL | fanotify mark + change on v6.6/v7.3: EBADF (F7) |
| mark-open-rw | FAIL | FAIL | loop on v6.6/v7.3: ~1500 change events in 5-8 s after one close (F9) |
| handle-rdonly | PASS | PASS | known gap (see above) |
| mount-fd-opath | FAIL | FAIL | default change on v6.6/v7.3 (F12) |
| env-ignored | FAIL | FAIL | forced inotify on v6.6/v7.3: no candidate/value gives inotify (fanotify still used) |
| end-noop | FAIL | FAIL | nowatch on v6.6/v7.3 (on v5.10 the inotify fallback, untouched, still removes the watch) |
| devnode-path | PASS | PASS | right but different |
| env-backend-string (audit) | PASS | PASS | probe finds `SYSTEMD_UDEV_WATCH_BACKEND=inotify` |
| env-skip-fanotify (audit) | PASS | PASS | probe finds `SYSTEMD_UDEV_SKIP_FANOTIFY=1` |
| unchecked-bits (audit, not in grade/variants) | PASS | PASS | its pieces are ungraded |

After the audit fixes, only merged, screening, env-ignored, end-noop, mark-open-rw and the three audit variants were rerun (all as expected; screening now also fails the graded "vda still gets its change" check). The other rows are from the run before the fixes, which changed only the env-var probing, the time windows and grading the vda-after-vdb check; their failing checks are unaffected.

These runs are evidence at run time for F12 (O_PATH mount fd → EBADF; v6.6, v7.3), F7 (O_PATH fd as dirfd → EBADF), F2 (ENODEV on v5.10 tmpfs), F1 (classic group, no events on block nodes, v6.6 and v7.3) and F13 (event fsid == statfs f_fsid, v6.6 and v7.3). One run.sh takes about 115 s with the build lock free (build about 50 s, three boots); 165 s in the first selftest under lock contention.

Audit (audit/ in the work dir) and the fixes it led to:
- The env var check guessed both the name (a `SYSTEMD_*INOTIFY*`/`*FANOTIFY*` pattern) and the value (1, or 0 for FANOTIFY names). The audit's variants env-backend-string (`SYSTEMD_UDEV_WATCH_BACKEND=inotify`) and env-skip-fanotify (`SYSTEMD_UDEV_SKIP_FANOTIFY=1`) are correct implementations and both got FAIL. Fix: candidates come from the names the change adds, and values 1/inotify/0 are probed in the guest (check 2 and 7). Both are now in grade/variants/ with expect PASS.
- "vda still gets its change after vdb's watch was removed" was only logged. It is now graded (check 6).
- The close-write window was 3 s and the loop window 3-6 s; they are now 5 s and 5-8 s, to leave more room for a slow but correct synthesized event.
- The audit's unchecked-bits variant (ENOENT warning on watch removal, no migration, SystemCallFilter reverted) passes, as expected: all three are ungraded (F8's ENOENT case only produces a warning; migration and F16 as above).
- Not from the audit: selftest.sh lost run.sh's exit code (`local got` reset `$?`), so its table showed PASS for everything in the first run; fixed. The mark-open-rw variant first used `sd_device_open(O_RDWR)`, which systemd rejects with EINVAL, so it never reached the loop; it now uses `open(devnode, O_RDWR)` and is caught by the loop check.
