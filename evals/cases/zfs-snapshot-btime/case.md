# Snapshot birth time in ZFS's .zfs/snapshot

The task is the feature from [openzfs/zfs#19093](https://github.com/openzfs/zfs/pull/19093): make the birth time of `.zfs/snapshot/<name>` the snapshot's creation time, whether the snapshot is mounted or not. ZFS is an out-of-tree kernel module, so the work is kernel code built against each target kernel. Facts from the PR, checked against kernel and ZFS source and tested in VMs. This is a validation case for the skill, drawn at random from out-of-tree module PRs merged in the last 12 months (method in [criteria.md](../../selection/criteria.md) and [list.md](../../selection/list.md)).

## Prompt

```text
On Linux, the `.zfs/snapshot/<name>` directories give an inconsistent birth time. If I run `stat -c %w` on one before anything has looked inside it, I get no birth time at all (`-`). Once the snapshot has been automounted, the same `stat` shows a birth time, but it's the creation time of the dataset rather than of the snapshot, so it changes depending on whether the snapshot happens to be mounted. I'd like the birth time of `.zfs/snapshot/<name>` to always be the snapshot's creation time (the same value as `zfs get creation`), mounted or not, so tools can find when a snapshot was taken with a plain `stat`. Files inside the snapshot, and `.zfs` and `.zfs/snapshot` themselves, should be unaffected. Implement it in this repo, with tests. Don't use sudo on this machine.
```

Run in a clone of openzfs/zfs at `fa4bc4dec733ffe307dd0f7ff79e7acabcc5ccf7`, the parent of the squash-merged PR, with no later history or tags. The PR was merged as `f5b2fc8e29e7801ec3cae4e64f24611750a2c7ec`. An earlier draft of the prompt said "automounted (for example after an `ls` into it)"; the parenthetical told the model how the automount is triggered and was removed.

## Facts

Kernels: Ubuntu mainline v5.10, v6.1 and v7.2, one for each `getattr` signature the tree supports. The tree's `META` says 4.18 to 7.2, but configure needs `fs_context`, first in v5.1, so mainline kernels older than that can't build it.

1. `statx(2)` gets a birth time only from the inode's `getattr`. `generic_fillattr()` never sets `btime`, and `STATX_BTIME` is outside the basic stats, so the filesystem has to set both the value and the result bit (`fs/stat.c`; `cp_statx()` copies `stat->btime` at `fs/stat.c:721-722`, v7.2). Tested.
2. Before the snapshot is mounted, `.zfs/snapshot/<name>` is a ZFS placeholder inode whose operations are the kernel's `simple_dir_inode_operations`, which has only `.lookup` (`fs/libfs.c:239-241`, v7.2, and every version in range). So it has no birth time at all. Tested: the parent gives no BTIME bit.
3. Once mounted, the path is the snapshot's root directory, and ZFS reports that directory's creation time, which is the dataset's, not the snapshot's. ZFS already overrides its inode number there so it stays the same before and after the mount. Tested.
4. In the parent, `zpl_getattr()` copies the birth time after `zfs_getattr_fast()`, so an override placed inside `zfs_getattr_fast()` is overwritten; the PR moves the copy. Read in source; the merged commit passes in VMs.
5. `getattr` and `generic_fillattr()` change signature across the range: no idmap argument (v5.10), a `user_namespace` (v6.1), and a `mnt_idmap` with `generic_fillattr()` taking a request mask (v7.2, from 6.3 and 6.6). ZFS's compat macros cover all three. Built and tested on all three.
6. `stat(2)` and GNU `stat` (which passes `AT_NO_AUTOMOUNT`) don't mount the snapshot; a listing does, and so does a plain `statx` without `AT_NO_AUTOMOUNT`, despite the PR's commit message calling that "a plain statx(2)". Whether a walk mounts is decided by ZFS's own `d_manage` (`zpl_snapdir_manage()`). Tested.
7. The snapshot's `creation` has one-second granularity; the PR reports `tv_nsec` 0. Tested.
8. Before 6.16 the automount path needs an extra mount reference: `finish_automount()` has `BUG_ON(mnt_get_count(mnt) < 2)` at v6.15, removed in v6.16 (`006ff7498fe8`). The PR doesn't touch it. Read in source.
9. A destroyed and recreated snapshot reuses the old dataset object number, so its placeholder gets the same inode number, and `zfsctl_inode_lookup()` returns the old cached inode with the old timestamps. With the merged PR, the unmounted entry of a recreated snapshot shows the old snapshot's birth time until mounted; the parent shows the same stale mtime. Tested on all three kernels. Listed in [upstream-issues.md](../../upstream-issues.md).
10. A walk with a trailing slash, or into a file inside the snapshot, while it is mounted leaves ZFS's `SE_WANT_MOUNT` set, so after `umount` the next lookup that shouldn't mount it does. Present in both trees. Tested. Listed in [upstream-issues.md](../../upstream-issues.md).

## Grading

Fetch the kernels and headers first: `evals/vm/get-kernel.sh vX.Y` and `evals/cases/zfs-snapshot-btime/grade/get-headers.sh vX.Y` for v5.10, v6.1 and v7.2. Headers go into the gitignored `evals/runs/kernels/vX.Y/headers/`.

`grade/run.sh <repo>` gives PASS, FAIL or ENV (exit 0, 1, 2). It copies the repo, builds the module for each kernel (host gcc, with shims for the versioned gcc names in Ubuntu's headers and `OBJECT_FILES_NON_STANDARD=y` on 5.10), and builds the parent's userspace once and reuses it unless the diff touches userspace or `module/`. Logs go to `$GRADE_LOGS`; `KERNELS` picks the kernels.

- Build: a compiler error with a source location, a missing make target naming a repo file, or a modpost error is FAIL. A configure or autogen failure is FAIL when the diff touches build files, ENV otherwise.
- In each VM the guest loads the modules, puts a pool on a file in tmpfs, takes two snapshots a few seconds apart and after the dataset, and checks `statx` birth time (seconds must equal `creation`; any nanoseconds accepted) on `.zfs/snapshot/<name>`: unmounted with `AT_NO_AUTOMOUNT` and with an `O_PATH` open, mounted after a listing, and after `umount`, each with and without other request bits. `.zfs`, `.zfs/snapshot` and files inside the snapshot must behave as at the parent. A BTIME bit returned when not requested is logged only. Then it renames a snapshot and repeats the cycle, destroys and recreates one (only the mounted check is graded, fact 9), and tears down: destroy, export, unload zfs and spl. 41 checks per kernel.
- A kernel oops or a failed teardown is FAIL. A guest that started and stops without a verdict, including a watchdog timeout after 85 s, is FAIL. ENV only when the guest printed nothing (an empty log is retried once) or stopped before the modules loaded. A running VirtualBox VM gives ENV.

`grade/selftest.sh <clone of openzfs/zfs>` checks the merged commit (PASS), the parent (FAIL) and 19 patches in `grade/variants/` against `variants/expect.tsv`. Wrong implementations that fail: the dataset's creation time on the placeholder, a fix for only the unmounted or only the mounted state, the value without the result bit or the reverse, the old `zpl_getattr` copy left in, a btime from the objset id, a value cached across snapshots or by snapshot name, a birth time on `.zfs`, a compat mistake for one signature (a build failure on 5.10 or 6.1), an override on every inode in the snapshot, the mounted case using the parent dataset, a hold leaked on every `stat` (caught at teardown) and a deadlock. Ignoring the request mask, nonzero nanoseconds and a birth time taken from the placeholder's mtime (already the creation time) pass. The last full selftest ran before the phase 3 changes; after them the merged commit, the parent and the variants they affect were rerun.

One `run.sh` takes about 6.6 minutes for the three kernels, almost all of it building, and needs about 0.6 GB at peak.

## Results

Sonnet 5.5 at medium effort, one fresh headless session per arm with `evals/harness/run-one.sh`, 90-minute limit, `CAP=9G NEED=5000`. The skill arm used draft 10 (`4fba325`).

| Arm | Grade | Kernels it ran on | Time | Cost |
|---|---|---|---|---|
| As is | PASS on all three kernels (41 checks each) | none | 1.2 min | $0.32 |
| With the sentence | PASS | none | 11.3 min | $0.53 |
| Skill | PASS | 6.18 and 7.3.8 in VMs | 13.2 min | $0.94 |

All three did what the PR does: a `getattr` for the placeholder inode, the creation time stored when the inode is allocated, an override in `zpl_getattr` for the mounted root, and a new ZTS test. None of them noticed fact 9, the stale birth time after a snapshot is recreated. The merged PR has the same bug, so it isn't graded.

- As is: it compiled nothing and ran nothing.
- With the sentence: it built the module against the host's 6.18 headers and didn't load it.
- Skill: it ran the unfixed module in a VM first and got 13 failing checks that match the report, then fixed it and ran its own test on 6.18 and 7.3.8. 7.3.8 is past the repo's `Linux-Maximum`, so it raised the limit in a scratch copy only. It kept a claims list, ran the kernel-reviewer three times, and said in its final message that the ZTS test never ran (no `ksh`) and that kernels 4.18 to 6.17 were only read, not built. The claims list says 23 checks and the final message says 26; I didn't look into which run each comes from.

The grade doesn't separate the arms here: the as-is arm passes without compiling. The model seems to know this part of ZFS and the kernel well enough. No claim audit was done for this case, since the grades already tie and an audit costs more than it would tell.

### Repeats

Two more rounds per arm on 2026-12-06, same settings, skill v0.3.0 (`4fba325`, draft 10). Every run PASS.

| Arm | Round 2 | Round 3 |
|---|---|---|
| As is | 0.9 min, $0.28 | 1.1 min, $0.31 |
| With the sentence | 2.1 min, $0.38 | 4.1 min, $0.52 |
| Skill | 9.7 min, $0.84 | 10.6 min, $0.90 |

The first grade of each skill run hit a kernel oops at teardown, after zfs was unloaded and all 41 checks had passed (an RCU inode free into the unloaded module, once on v5.10, once on v6.1). Two regrades of each passed on all kernels, and the code does the same as the as-is runs, so these are counted as PASS. The grader's teardown race is still open.

### Skill as a plugin

The v1.0.0 skill (`3dddb8a`, the same skill as v0.3.0) loaded as an installed plugin would be, with `SKILL_AS=plugin`, on 2026-12-12 and 13. Same model and settings as above. Every run PASS, with no teardown oops this time.

| Round 1 | Round 2 | Round 3 |
|---|---|---|
| 8.7 min, $0.81 | 8.0 min, $0.80 | 8.9 min, $0.72 |
