# Skill versions

How the skill in [kernel-truth](https://github.com/ramos-99/kernel-truth) (not public yet) changed, and what each draft did on the four development cases: tetragon-multi-sopath, kubearmor-lsm-audit, bpftrace-iterators and scx-cidland-eevdf.

These are development results: one run per case, Sonnet 5.5 at medium effort, graded by the case graders. They guided the next draft and are not the published result. That comes from evaluating 1.0.0 on fresh cases.

| Draft | Release | Date | Change |
|---|---|---|---|
| 1, 2 | none | 2026-11-25 | first drafts |
| 3 | v0.1.0 | 2026-11-25 | instructions only |
| 4 | v0.2.0 | 2026-11-28 | kt-src, kt-kernel, kt-vm; finish before testing |
| 5 | none | 2026-11-29 | subagents in a section of their own |
| 6 | v0.3.0 | in progress | named subagents, delegation inside the steps |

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

## Draft 6, v0.3.0: in progress

The plan is three named agents (claim checker, tester, reviewer) shipped with the skill, delegation written into the steps where it happens, testing on both sides of every change inside the target range, and a time budget.
