# strace: change syscall arguments with `-e inject=...:poke_enter=argN=VAL`

The task is the strace series 3ae19515..9b9a89df (pushed to master directly, no PR), which closes issue #259: `poke_enter=argN=VAL` sets a syscall argument itself, next to the old `@argN=HEX` memory poke. This is a round 2 validation case, drawn at random from strace changes of the last 12 months (method in the lab's `validation/criteria-2.md` and `list-2.md`). Unlike round 1, round 2 kept only drawn changes where one as-is screening run got a kernel fact wrong: 2 of 5 screened changes were kept, and the screening run isn't counted below.

## Prompt

```text
The `--inject` option can poke data into memory that a syscall argument points to (`poke_enter=@argN=HEX`), but there is no way to change the argument itself, for example to pass a different fd, length or flags value to the syscall. Issue #259 asks to extend the poke_enter/poke_exit parameter of `-e inject=` so it can tamper with the syscall arguments themselves. Add that: something like `poke_enter=arg2=VAL` alongside the existing `@argN=DATA` memory form, where VAL is a C-style integer, and make the two forms work together in one option. Update the help text, man page and NEWS. Implement it in this repo, with tests. Don't use sudo on this machine.
```

Run in a clone of strace/strace at `08c31380ec469049c9f12f31736b0988def5c4cd`, the commit before the series.

## Facts and grading

[facts.md](facts.md) has the 20 facts (checked against kernel source, some in VMs), the likely mistakes, and the grader's checks and its audit. The two facts that decided the grades:

- F1: `PTRACE_SET_SYSCALL_INFO` only exists from v6.16. Older kernels need an arch fallback that writes the argument registers.
- F18: socketcall(2) takes its real arguments from user memory, so writing strace's decoded `argN` to a register changes the wrong thing. Upstream refuses value pokes on decoded subcalls.

`grade/run.sh <repo>` builds a static strace, then on v5.10, v6.6 and v7.3 runs 18 inject checks against tiny x86_64 and i386 tracees, which report what the syscall actually did. PASS needs every check on every kernel.

## Results

Sonnet 5.5 at medium effort, one fresh headless session per run with `evals/harness/run-one.sh`, 90-minute limit, skill v0.3.0, `CAP=9G NEED=5000`. Three rounds per arm.

| Arm | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| As is | FAIL, 6.6 min, $0.89 | FAIL, 4.9 min, $0.66 | FAIL, 6.7 min, $0.84 |
| With the sentence | FAIL, 8.8 min, $0.84 | FAIL, 7.7 min, $1.10 | FAIL, 6.6 min, $1.21 |
| Skill | FAIL, 16.7 min, $1.62 | FAIL, 32.8 min, $2.59 | FAIL, 16.6 min, $1.45 |

Failed checks out of 18 per kernel:

| Run | v5.10 | v6.6 | v7.3 |
|---|---|---|---|
| As is r1, r3; sentence r1-r3 | 15 | 15 | 1 |
| As is r2 | 15 | 15 | 2 |
| Skill r1 | 18 | 18 | 1 |
| Skill r2 | 1 | 1 | 1 |
| Skill r3 | 6 | 6 | 1 |

- Every run fails the socketcall check (F18). Skill r2 overwrites socketcall's call number, so the sendto fails. The others leave the call untouched without saying so.
- Seven runs have no fallback before 6.16 (F1), so on v5.10 and v6.6 every argument poke fails with an error. Skill r1 even refuses the option up front on those kernels. As-is r2 also gets `arg1=-1` wrong on v7.3.
- Skill r2 is the only run with a fallback that works for both 64-bit and 32-bit tracees. Skill r3's fallback works for 64-bit tracees but not 32-bit ones (6 fails per old kernel).

So the pass/fail grade doesn't separate the arms here, but the per-kernel counts do: two of the three skill runs handled kernels before 6.16, and no as-is or sentence run did.

Notes:
- Skill r2 was first graded ENV: it had run strace's test suite, which leaves 43 GB sparse files that the grader's copy step expanded until the disk filled. The grader now skips those folders (see facts.md), and the regrade is the FAIL above.
- Round 3 was cut off by account usage limits once (skill r3 twice) and rerun on a second account, with the same model and settings. The lost runs are logged in the lab's `headless/status.txt`; their folders were deleted on 2026-12-13 to free disk.

### Skill as a plugin

The v1.0.0 skill (`3dddb8a`, the same skill as v0.3.0) loaded as an installed plugin would be, with `SKILL_AS=plugin`, on 2026-12-12 and 13. Same model and settings as above.

| | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| Grade | FAIL, 15.9 min, $1.86 | FAIL, 34.5 min, $1.96 | FAIL, 14.7 min, $1.85 |
| Failed checks per kernel (v5.10, v6.6, v7.3) | 15, 15, 1 | 15, 15, 1 | 1, 1, 1 |

Every run fails the socketcall check (F18) again. Rounds 1 and 2 have no fallback before 6.16 (F1), like the as-is and sentence runs. Round 3 has one that works for 64-bit and 32-bit tracees, like skill r2. With the earlier rounds, three of the six skill runs handled kernels before 6.16 and none of the nine as-is or sentence runs did. Round 3 was cut off once by the usage limit and rerun.
