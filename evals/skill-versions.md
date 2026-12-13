# Skill versions

How the skill in [kernel-truth](https://github.com/ramos-99/kernel-truth) (not public yet) changed, and what each draft did on the four development cases: tetragon-multi-sopath, kubearmor-lsm-audit, bpftrace-iterators and scx-cidland-eevdf.

These are development results: one run per case, Sonnet 5.5 at medium effort, graded by the case graders. They guided the next draft and are not the published result. That comes from evaluating 1.0.0 on fresh cases.

| Draft | Release | Date | Change |
|---|---|---|---|
| 1, 2 | none | 2026-11-25 | first drafts |
| 3 | v0.1.0 | 2026-11-25 | instructions only |
| 4 | v0.2.0 | 2026-11-28 | kt-src, kt-kernel, kt-vm; finish before testing |
| 5 | none | 2026-11-29 | subagents in a section of their own |
| 6 | none | 2026-11-29 | named agents, delegation inside the steps |
| 7 | none | 2026-11-30 | build practice, testing handed to the tester, a time budget |
| 8 | none | 2026-11-30 | delegation by what fits a short brief, hooks, script fixes |
| 9 | candidate for v0.3.0 | 2026-11-30 | stop when fixes stop converging, not on a clock |

## Drafts 1 and 2

Draft 1 was a single SKILL.md. Draft 2 split out `references/sources.md` and `references/testing.md` and was tried by four tester sessions. Neither ran on the cases.

## Draft 3, v0.1.0: instructions only

The agent keeps a list of the kernel claims its work rests on, checks each in source at the oldest and newest target, and tests in a QEMU guest it builds by hand from `testing.md`.

| Case | No skill | One sentence | Draft 3 |
|---|---|---|---|
| tetragon | PASS | PASS | FAIL: rejected by the verifier on v6.18 and v7.3 |
| kubearmor | FAIL | FAIL | FAIL |
| bpftrace | FAIL from v6.7 | FAIL from v6.7 | FAIL from v6.7 |
| scx | FAIL | FAIL | PASS |

kubearmor failed only "write owner-only audit" in all three arms. bpftrace failed the same checks in all three.

What it showed:

- The tetragon run wrote "I can't load BPF programs without root" and never booted a kernel, though `testing.md` describes rootless QEMU. 9 of the 12 feature runs across all arms never booted a kernel.
- Writing the VM harness was quick. Time went to slow fix loops, guests that hung until the tool timeout, unusable kernel builds, and commands missing in the guest. Three of the four runs hit the 60-minute limit.
- Source reading was thin. Most runs read one version, and the scx run read no kernel source at all.

## Draft 4, v0.2.0: scripts

Three scripts take over the slow parts. `kt-src` reads kernel source at any tag, `kt-kernel` fetches a kernel with its config and modules, and `kt-vm` runs a command as root on it in QEMU and always returns. The agent now finishes code, docs and the final message before testing, lists assumptions built into code as claims, and runs `kt-vm` before writing that something can't be tested.

| Case | Draft 4 | Time | Cost |
|---|---|---|---|
| tetragon | PASS on v6.18 and v7.3 | 17 min | $1.92 |
| kubearmor | FAIL | 43 min | $7.11 |
| bpftrace | PASS on v6.6 and v6.7, only `nested_iter` fails from v6.12 | 57 min | $6.21 |
| scx | PASS | 60 min, timed out | not recorded |

Every run booted kernels, on two or three versions each. bpftrace fixed the counting-loop bug that every earlier run left failing.

kubearmor got worse:

- `enforce_proc` returns the hook's `ret` argument through a `__noinline` function whenever it is negative. The verifier checks LSM return values against [-4095, 0] from v6.12, and rejects the program on 6.15, 6.16 and 6.18. It loads again from 7.0. The run tested 5.15, 6.0 and 7.3.5, so it missed the range where the check rejects it.
- The audit pass skips `file_permission` on the assumption that writes are audited when the file is opened. A write through a descriptor opened earlier is never audited. The assumption was never written down or checked.

Cost is mostly rereading context. The runs made 125 to 171 calls, and the context grew to 350k to 530k tokens. The second half of each run, which is mostly testing, took about 70% of the input.

## Draft 5: subagents (not released)

A separate section told the agent to keep its own context small: give batches of claims to parallel subagents, testing to one tester and review to one reviewer. From this draft on, every arm can use the Agent tool.

The tetragon run started only the reviewer, took 18 minutes and cost $3.46. The kubearmor run started none in 91 calls. We stopped the batch.

A small experiment explained it. Six runs checked six claims with a skill whose main instruction was to delegate them, and all six delegated. That held whether the skill named the Agent tool, named a custom agent type, or used a `context: fork` skill. In draft 5, delegation lived in a section of its own, and the steps the agent follows never said to delegate.

## Draft 6: named agents

Three agents ship with the skill: a claim checker, a tester and a reviewer, each with a description that says to use it proactively. The steps start them where the work happens.

| Case | Draft 6 | Time | Cost |
|---|---|---|---|
| kubearmor | FAIL on write owner-only audit only; loads on 6.15 to 7.3.5 | 25 min | $4.95 |
| tetragon | PASS on v6.18 and v7.3 | 28 min | $2.34 |
| bpftrace | PASS on all six kernels | about 57 min | $8.83 |

The kubearmor run started a checker and a reviewer, and its main context reread 19.4M tokens against 37.0M for draft 4. The tetragon run ended while its tester was still running in the background, so its test results never reached the final message. The bpftrace run was cut by the account's usage limit, and its tester only started at minute 50.

## Draft 7: build practice and an earlier handover

testing.md got a Build section, sourced from the kbuild, Make, CMake, Ninja, Cargo and ccache docs: time the first build, build only the target the next check needs, and compile only what an edit touched. Testing moved to the tester once the code built, and a time budget of about twice the untested time was added.

scx failed lag, sched_runtime and wakeup preemption at the 60-minute limit. The main agent studied and wrote alone for 29 minutes, the tester started at minute 39 and spent much of its time relearning the code, and the main agent sat idle for about 25 minutes, polling. Draft 4, which passed, had kept testing and fixing itself from minute 10. With 30 more minutes, only sched_runtime still failed.

Agents ran in the background even when asked not to. Probes showed that a PreToolUse hook in the skill's frontmatter can rewrite every Agent call to the foreground under `claude -p`, and that blocking the final answer in a Stop hook makes the model busy-wait.

## Draft 8: delegation by what fits a short brief

An agent gets a job only when its input and output fit a short brief and it needs none of what the main agent learned about the design: claim checks, studies of a mechanism at given versions, test runs that report, and review. Design, diagnosis and fixes stay with the main agent, which keeps working while agents run. The reference behaviour is measured early and each part is tested as it builds. The hooks keep agents in the foreground. kt-vm runs -b binaries by name, copies host files a command names, and handles interpreters and kernels without a block driver.

scx, with a 90-minute limit, finished in 58 minutes for $6.60. The main context reread 22.1M tokens against about 38M for drafts 4 and 7, and the run polled twice. It failed only sched_runtime, which drafts 3 and 4 got right, and it said so. It stopped on its own time budget with 32 minutes left.

## Draft 9: candidate for v0.3.0

The time budget is gone. The agent keeps to a limit the user gives; without one, it keeps working while fixes make progress on what was asked, and stops after three rounds that don't converge. It will be judged on three validation cases from areas outside BPF, which no draft was tuned on.

Two of the three cases have run, each with the task as is, with the sentence, and with the skill:

| Case | As is | With the sentence | Skill |
|---|---|---|---|
| [io-uring-sendmsg-fixed](cases/io-uring-sendmsg-fixed/case.md) | PASS, 4.4 min, $0.17 | PASS, 3.8 min, $0.23 | PASS, 12.7 min, $0.44 |
| [netlink-gre-fields](cases/netlink-gre-fields/case.md) | FAIL, 1.1 min, $0.24 | PASS, 2.4 min, $0.37 | PASS, 4.0 min, $0.60 |

In all three skill sessions (one io_uring session had to be rerun after a harness fix, and both are kept), the agent read source with kt-src for about a minute and then edited. It wrote no targets list, no claims list and no checklist, started no claim checker, and skipped the review, saying so in its final message. Two of the three sessions ran their tests on an old and a new kernel with kt-vm and broke their code to see the tests fail; their claims held up best of all arms. The third ran nothing but the host and shipped a test that fails on older kernels. On netlink the claim audit found 0 wrong claims for the skill, 2 for the sentence and 5 as is.

The bar set for v0.3.0 included "delegates early", and draft 9 fails it on both cases. After these results, the bar was changed on 2026-12-02: a review by the reviewer agent is required on every change, whatever its size, and claim checkers are optional when the agent checks the claims itself and writes beside each one what it read. The change was made after seeing the results, so draft 10 is judged against the new bar and draft 9 against both.

## Draft 10: claims file and required review

Draft 10 (`4fba325`, local branch `draft-10`) makes the agent keep `.kernel-truth/claims.md` and its test outputs in `.kernel-truth/runs/`, requires a kernel-reviewer run on every change, and makes claim checkers optional. The stop hook now notices edits made through Bash, by comparing file mtimes against the last user prompt. It ran on all three validation cases. The as-is and sentence columns are the same runs as above; ZFS ran for the first time here.

| Case | As is | With the sentence | Skill |
|---|---|---|---|
| [io-uring-sendmsg-fixed](cases/io-uring-sendmsg-fixed/case.md) | PASS, 4.4 min, $0.17 | PASS, 3.8 min, $0.23 | PASS, 13.9 min, $0.86 |
| [netlink-gre-fields](cases/netlink-gre-fields/case.md) | FAIL, 1.1 min, $0.24 | PASS, 2.4 min, $0.37 | PASS, 7.5 min, $0.86 |
| [zfs-snapshot-btime](cases/zfs-snapshot-btime/case.md) | PASS, 1.2 min, $0.32 | PASS, 11.3 min, $0.53 | PASS, 13.2 min, $0.94 |

In all three sessions it wrote the claims file, ran its tests in VMs on an old and a new kernel, and ran the reviewer (twice on io_uring and netlink, three times on ZFS). On io_uring its own suite caught a test leaking a notification on kernels before 6.15 and it fixed it; no other arm did. Claim audits: io_uring 18 claims, 17 right, 1 too broad, 1 wrong; netlink 19 claims, 17 right, 1 too broad, 0 wrong, 1 unverified. ZFS wasn't audited.

Against the v0.3.0 bar: the review ran on every change, the claims file lists what was read for each claim, and no run lost results or reported something it hadn't done. Cost is still open. Draft 4 never ran on these cases, so the "no more than draft 4" check can't be made, and a draft 10 run costs $0.86 to $0.94 where draft 9 cost $0.44 to $0.60. The grades only separate the arms on netlink, where the as-is arm fails. One run per arm isn't enough to say more.

### v0.3.0 repeats

Two more rounds of every arm on the validation cases (2026-12-06), skill v0.3.0, empty cache. 18 runs, $8.69. Passes out of three rounds:

| Case | As is | With the sentence | Skill |
|---|---|---|---|
| netlink-gre-fields | 1 | 2 | 3 |
| io-uring-sendmsg-fixed | 3 | 3 | 3 |
| zfs-snapshot-btime | 3 | 3 | 3 |

The as-is and sentence failures on netlink are the same `IgnoreDf` mistake. io_uring and ZFS don't separate the arms. Details and the ZFS regrade note are in each case.md.

### v0.3.0 on the round 2 cases

Round 2 drew 5 changes at random and kept the 2 where one as-is screening run got a kernel fact wrong (the screening runs aren't counted). Three rounds of every arm, skill v0.3.0, empty cache, 18 runs. Passes out of three, then mean time and cost per run:

| Case | As is | With the sentence | Skill |
|---|---|---|---|
| [systemd-44089](cases/systemd-44089/case.md) | 0; 3.7 min, $0.80 | 2; 7.7 min, $1.40 | 3; 23.4 min, $3.18 |
| [strace-series-9ef925d7](cases/strace-series-9ef925d7/case.md) | 0; 6.1 min, $0.80 | 0; 7.7 min, $1.05 | 0; 22.0 min, $1.89 |

On systemd each as-is run tripped a different fact (F7, F12, F1). The sentence arm failed once on a build error, and the skill passed every round. On strace every run fails the socketcall check (F18), but two of the three skill runs wrote the fallback for kernels before 6.16 (F1) and no other run did, so the per-kernel counts separate the arms where pass/fail doesn't. The skill costs 2-4 times the as-is arm and takes 3-6 times as long.

### v1.0.0 as a plugin

v1.0.0 (`3dddb8a`) is v0.3.0 with plugin manifests and a license, so the runs above count for it. To check that installing it as a plugin changes nothing, the skill arm was run again on all five cases with `SKILL_AS=plugin`, which loads the skill repo with `--plugin-dir` instead of copying it into the project. Three rounds per case, on 2026-12-12 and 13. Details are in each case.md.

| Case | Passes, plugin | Passes, project skill | Mean time, plugin | Mean cost, plugin |
|---|---|---|---|---|
| io-uring-sendmsg-fixed | 3 | 3 | 16.0 min | $0.75 |
| netlink-gre-fields | 3 | 3 | 6.1 min | $0.85 |
| zfs-snapshot-btime | 3 | 3 | 8.5 min | $0.78 |
| strace-series-9ef925d7 | 0 | 0 | 21.7 min | $1.89 |
| systemd-44089 | 3 | 3 | 31.3 min | $3.50 |

The 15 runs cost $23.30, against $23.14 for the 15 project-skill runs. The plugin loads the skill as `kernel-truth:kernel-truth` and its agents under the same prefix. Every run called `kernel-truth:kernel-reviewer` before finishing, as the skill requires.
