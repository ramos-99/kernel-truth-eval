# Case selection, round 2 (written 2026-12-07, before any search)

Purpose: 2 new cases outside BPF, kept only where the model without the skill gets a kernel fact wrong. Same rules as criteria.md except where this file says otherwise.

## Themes and repos searched
Picked by Claude and the user in conversation, away from the three themes already used (netlink, io_uring, out-of-tree modules).
1. Seccomp and syscall tracing: seccomp/libseccomp, strace/strace.
2. Rust syscall bindings: nix-rust/nix, bytecodealliance/rustix, rust-lang/libc (Linux targets only).
3. systemd: systemd/systemd, only changes whose kernel side is namespaces, mounts (new mount API), cgroups, pidfd or fanotify.

## A PR qualifies if all hold
- Merged (or applied) between 2025-12-07 and 2026-12-07.
- Every rule of criteria.md under "A PR qualifies if all hold", unchanged.
- New: its correctness depends on at least one kernel fact that differs between kernel versions still in use (5.10 or later) or that the kernel source shows but common docs and man pages get wrong or leave out. Recorded per PR: the fact, and where in the kernel source it is.

## Listing
- Per theme: walk the repos' merged PRs/commits in the window, newest first, all repos of the theme interleaved by merge date, and list the first 3 that qualify. Record why each skipped candidate fails, for the ones looked at in detail.
- Freeze: write list-2.md with the 9 PRs, sha256 it, record the hash.

## Draw: a random screening order
- seed = full SHA of torvalds/linux master at draw time. Order the 9 PRs by sha256(seed + ":" + repo + "#" + number), ascending.
- Screen in that order until 2 cases are kept, at most 1 per theme (a PR from a theme that already has a kept case is skipped and recorded as skipped).
- Stop after 8 screened PRs even if fewer than 2 are kept, and report that.

## Screening one PR
1. Facts: one agent writes the case's prompt (what a dev would ask, no hints) and the kernel facts the change depends on, each with its kernel source location. Claude checks every fact against the source.
2. One run of the as-is arm (evals/harness/run-one.sh, same settings as the validation repeats), tagged s.
3. Claude checks the run's diff and final message against the facts and writes, per fact, right or wrong with the evidence. The user settles any doubt.
4. Kept if at least one fact is wrong in the code (not only in prose). Otherwise screened out, logged with the reason.
- The screening run is never counted in results. A kept case gets a grader (lean build, see HANDOFF) and then 3 fresh rounds of every arm.
- The README states that cases were kept only when the screening run failed, and gives how many PRs were screened and how many kept.
