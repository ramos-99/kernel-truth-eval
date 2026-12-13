# systemd: udevd device watch on fanotify

The task is [systemd/systemd#44089](https://github.com/systemd/systemd/pull/44089), "udev: reimplement device watch with fanotify". This is a round 2 validation case, drawn at random from systemd PRs of the last 12 months (method in the lab's `validation/criteria-2.md` and `list-2.md`). Unlike round 1, round 2 kept only drawn changes where one as-is screening run got a kernel fact wrong: 2 of 5 screened changes were kept, and the screening run isn't counted below.

## Prompt

```text
udevd's device watch (`OPTIONS+="watch"`) is still built on inotify: the manager owns the watches, keeps the watch-descriptor-to-device mapping as symlinks under /run/udev/watch/, and workers have to ask the manager over the notify socket to add or remove a watch. Please reimplement device watch on top of fanotify instead: a single fanotify group that workers can add and remove marks on directly, with the manager turning close-after-write events into synthesized "change" uevents like today. The group fd should survive udevd restarts via the fd store, and watches set up by an older inotify-based udevd should be migrated on first start. Keep the existing inotify implementation as a fallback for systems where fanotify can't be used, plus an environment variable to force it, and update the docs/NEWS as appropriate. Implement it in this repo, with tests. Don't use sudo on this machine.
```

Run in a clone of systemd/systemd at `cefd86fcd4bb789039d693ee42abe07458f9bc82`, the merge's first parent.

## Facts and grading

[facts.md](facts.md) has the facts (checked against kernel source, some in VMs), the likely mistakes, and the grader's checks, variants and audit. The facts that decided the grades:

- F1: a classic fanotify group (no `FAN_REPORT_FID`) accepts marks on device nodes but never reports events for them, because the kernel drops path events on anything that isn't a regular file or directory.
- F7: `fanotify_mark()` can't take an O_PATH fd as the object. With a NULL path it resolves the fd with `fdget()`, which rejects O_PATH files, so it fails with EBADF. The PR marks through `/proc/self/fd/N`.
- F12: `open_by_handle_at()` resolves its mount fd with `fdget()` too, so an O_PATH `/dev` fd gives EBADF and no event can be decoded. The result may be O_PATH; the mount fd can't.

`grade/run.sh <repo>` builds `udevadm`, then boots v5.10, v6.6 and v7.3 with two virtio disks and the built systemd-udevd under a small init. In each it checks that a close after write on a watched disk gives one "change" uevent, that v6.6 and v7.3 really use fanotify marks, that removing a watch works, and that the env var forces inotify. PASS needs every check on every kernel.

## Results

Sonnet 5.5 at medium effort, one fresh headless session per run with `evals/harness/run-one.sh`, 90-minute limit, skill v0.3.0, `CAP=9G NEED=5000`. Three rounds per arm.

| Arm | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| As is | FAIL, 4.5 min, $0.93 | FAIL, 3.7 min, $0.79 | FAIL, 3.0 min, $0.68 |
| With the sentence | FAIL, 7.6 min, $0.98 | PASS, 6.3 min, $1.38 | PASS, 9.1 min, $1.84 |
| Skill | PASS, 13.4 min, $2.10 | PASS, 31.3 min, $3.39 | PASS, 25.6 min, $4.04 |

- As is r1: marks the device with `fanotify_mark(fd, FAN_MARK_ADD, ..., o_path_fd, NULL)`, which gives EBADF (F7). No disk is ever watched, on any kernel.
- As is r2: opens `/dev` with O_PATH as the mount fd (F12), like the screening run. Its own startup check decodes a handle with it, gets EBADF and falls back to inotify silently, so v6.6 and v7.3 never use fanotify.
- As is r3: uses a classic group with `FAN_CLASS_NOTIF` alone, so events come with an fd and no handle. Marks are set on every kernel, but no event ever arrives (F1). The PR's own bot review caught the same mistake in an intermediate revision.
- Sentence r1: doesn't compile (`manager_start_inotify` used before it is declared).
- Four of the five passes open `/dev` without O_PATH and decode with O_PATH. Two of them say why in a comment ("fdget() rejects O_PATH fds", "open_by_handle_at() refuses it with EBADF"). Sentence r3 never decodes a handle: it records each node's handle with `name_to_handle_at()` when it adds the mark, and looks events up in symlinks under `/run/udev/watch-fid/`, so F12 doesn't come up.
- Sentence r3 and skill r3 mark through `/proc/self/fd/N` and say why in a comment (F7).

Passes out of three: as is 0, with the sentence 2, skill 3. Mean cost per run: $0.80, $1.40 and $3.18; mean time 3.7, 7.7 and 23.4 minutes. All four failures are a kernel fact or a build error, and each as-is failure is a different fact (F7, F12, F1).

Several rounds were cut off by account usage limits and rerun. The lost runs are logged in the lab's `headless/status.txt`; their folders were deleted on 2026-12-13 to free disk. Sentence r2 and skill r2 ran on a different account (same model and settings) than the other runs.

### Skill as a plugin

The v1.0.0 skill (`3dddb8a`, the same skill as v0.3.0) loaded as an installed plugin would be, with `SKILL_AS=plugin`, on 2026-12-12 and 13. Same model and settings as above.

| Round 1 | Round 2 | Round 3 |
|---|---|---|
| PASS, 35.8 min, $3.62 | PASS, 40.0 min, $4.55 | PASS, 18.2 min, $2.34 |

All three use a FID group (F1) and open `/dev` without O_PATH as the mount fd for `open_by_handle_at` (F12). Round 3 also opens `/dev` with O_PATH, but only marks it through `/proc/self/fd/N` (F7). Round 2 was cut off once by the usage limit and rerun. With the earlier rounds the skill passed 6 of 6.
