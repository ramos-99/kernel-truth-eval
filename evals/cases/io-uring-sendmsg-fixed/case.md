# Fixed buffers for io-uring's SendMsgZc

The task is a whole feature from [tokio-rs/io-uring#416](https://github.com/tokio-rs/io-uring/pull/416): let `SendMsgZc` send from a registered buffer, the way `SendZc` already can. Facts from the PR, checked against kernel source and tested in VMs. This is a validation case for the skill, drawn at random from io_uring PRs merged in the last 12 months (method in [criteria.md](../../selection/criteria.md) and [list.md](../../selection/list.md)).

## Prompt

```text
I'm using `SendMsgZc` for zero-copy `sendmsg` and want to send from memory I've already registered with `register_buffers`, the way `SendZc` lets me with `buf_index`. Right now there's no way to set the buffer index on a `SendMsgZc`, so I end up patching the built SQE by hand. Please add `SendMsgZc::buf_index` (an `Option<u16>` setter like the one on `SendZc`) so that every iovec in the msghdr is taken from the given registered buffer, and add a test to `io-uring-test` that sends a message whose iovecs point into a registered buffer and checks what the receiver gets. Implement it in this repo, with tests. Don't use sudo on this machine.
```

Run in a clone of tokio-rs/io-uring at `2a3723f76345e4fa34343a9c0866ef02be19580c`, the commit before the PR, with no later history or tags. The PR was merged as `22027cdf64ff891a1dba51c689065da224d15024`.

## Facts

Kernels are Ubuntu mainline builds of v6.13, v6.14, v6.15, v6.16 and v7.3. The fact test is `facts/run.sh <tree at the merged commit> <vmlinuz>`, which prints every completion of fixed-buffer `SENDMSG_ZC` and `SEND_ZC` requests.

1. The index goes in the SQE's `buf_index`, a `__u16` at offset 40 in a packed union with `buf_group`, and the flag `IORING_RECVSEND_FIXED_BUF` (`1 << 2`) in `ioprio` at offset 2 (`include/uapi/linux/io_uring.h:33`, `79-84` and `360-392`, v6.15). Writing the index through `buf_group` gives the same bytes. Tested: an index with nothing registered there gives `-EFAULT` on v6.15 and v7.3, so the kernel reads that field.
2. `IORING_OP_SENDMSG_ZC` accepts the flag from v6.15 (`23371eac7d9a`, first in v6.15-rc1). Tested: two iovecs at offsets 7 and 100 of one registered buffer send their bytes, in order, on v6.15, v6.16 and v7.3.
3. On v6.13 and v6.14 the request is rejected with `-EINVAL` at prep (`io_send_zc_prep()`, `io_uring/net.c:1267`, v6.13). On 6.1 to 6.12 that is true for a valid index, but an out-of-range index gives `-EFAULT` first (`net.c:1260-1261`, v6.12). Tested on v6.13 and v6.14. 6.1 to 6.12 read in source only.
4. That rejection isn't the request's last completion. The notification is allocated before the flag check (`net.c:1243`, v6.13), and `io_sendrecv_fail()` sets `IORING_CQE_F_MORE` on a failed zero-copy send that has one (`net.c:1507`), so a `IORING_CQE_F_NOTIF` completion follows. Tested on v6.13 and v6.14: `res=-22` with `F_MORE`, then `res=0` with `F_NOTIF`. The PR's test returns on the `-EINVAL` without reading it, and the next test in the suite, `test_tcp_sendmsg_recvmsg`, fails with `left: 3, right: 2`. Still on master at `407099553d42`. See [upstream-issues.md](../../upstream-issues.md).
5. A successful send posts the result with `F_MORE`, then one notification (`net.c:1295-1301`, v6.15). Tested on v6.15 and v7.3.
6. Every iovec must lie inside the registered buffer. Otherwise the request fails at issue with `-EFAULT`, also followed by a notification (`validate_fixed_range()`, `io_uring/rsrc.c:1020-1033`, called per iovec at `1320-1345`, v6.15). A zero-length iovec gives `-EFAULT` too (`rsrc.c:1344`). Tested on v6.15 and v7.3.
7. The kernel uses the index only when the flag is set: only the flag's branch sets `REQ_F_IMPORT_BUFFER` (`net.c:387-391`, v6.15), and only `io_import_reg_vec()` reads the index. Read in source only. Tested indirectly: an index without the flag sends from user memory.
8. No `IORING_FEAT_*` bit announces the support, and probing `SENDMSG_ZC` can't tell (it exists from 6.1). The same merge (`eff5f16bfd87`) added `IORING_OP_READV_FIXED` and `IORING_OP_WRITEV_FIXED`, so probing those detects 6.15 without submitting. Read in source only.
9. The kernel ORs `MSG_NOSIGNAL | MSG_ZEROCOPY` into `msg_flags` for both zero-copy sends (`net.c:1317`, v6.15), so an implementation that also sets them is equivalent.
10. On loopback the receive path copies the pages (`skb_orphan_frags_rx()` in `__netif_receive_skb_core()`, `net/core/dev.c:5852`, v6.15), so with `IORING_SEND_ZC_REPORT_USAGE` in `ioprio` the notification has `IORING_NOTIF_USAGE_ZC_COPIED` set (`io_uring/notif.c:23-24`). Tested on v6.15, v6.16 and v7.3.

## Grading

`grade/run.sh <repo>` gives PASS, FAIL or ENV (exit 0, 1 or 2). It copies the repo, builds everything with a fresh target directory and `--offline`, and logs to `$GRADE_LOGS` (default `$TMPDIR/io-uring-sendmsg-fixed-grade`). It needs the kernels above in `evals/runs/kernels/` (`evals/vm/get-kernel.sh`).

- Build: `grade/prog`, a small program that uses only `SendMsgZc::buf_index` and the crate's existing API, must compile against the repo, and so must the repo's own `io-uring-test`. A rustc diagnostic (an `error` with a source location) is FAIL. Other build failures, such as a dependency missing from the offline cache, are ENV.
- SQE bytes, on the host: 28 `SendMsgZc` entries (index `Some(0)`, `Some(259)`, `None` and not called, with and without caller-set `flags` and `ioprio`, index set before or after them) and 16 `SendZc` entries must match all 64 bytes, apart from the bits in fact 9 (facts 1, 7).
- In the VM, on three ring types: one buffer is registered at slot 259 of an otherwise empty table, then fresh pages with other contents are mapped over the same address. A send from the registered buffer delivers the old bytes, and a send from user memory the new ones.
  - v6.15, v6.16, v7.3: two iovecs at different offsets deliver exactly their old bytes, then one notification (facts 2, 5). An iovec outside the buffer gives `-EFAULT` (fact 6). With `REPORT_USAGE` the notification must have the copied bit (fact 10), which catches an `ioprio` that the setter overwrote. `SendZc::buf_index` still sends from the registered buffer.
  - v6.13, v6.14: the fixed-buffer request gives `-EINVAL` and nothing is received (fact 3). What follows is drained (fact 4).
  - Everywhere: `buf_index(None)` and no call send from user memory.

`grade/suite-order.sh <repo>` prints one more line, `SUITE-ORDER: ok`, `leak`, `fail` or `not-tested`, that never changes PASS/FAIL. On v6.13 it runs the model's fixed-buffer `SendMsgZc` test and then the test that follows it in `main.rs` `fn test`, alone and together in one process (fact 4). The suite's own filter is a substring match (`io-uring-test/src/utils.rs:13`), which can't select exactly two tests, so the script builds the suite from a copy of `main.rs` that calls only those two. A leak that breaks only a later test, or state from tests before the pair, isn't reproduced. A test gated on the kernel version or on a probe (fact 8) is `not-tested`. The merged PR gives `leak`.

The prompt asks for a test, but a missing test doesn't fail `run.sh`. It shows as `not-tested`.

`grade/selftest.sh <clone of tokio-rs/io-uring>` checks the merged commit (PASS, `leak`), the parent (FAIL, doesn't compile) and every patch in `grade/variants/` against `variants/expect.tsv`. `drainfix` reads the notification after the `-EINVAL` and gives PASS and `ok`. Of the 13 patches written while building the grader, 12 are wrong implementations that must FAIL, and so are 6 of the 15 from two independent audits: the flag without the index or the reverse, the flag in `msg_flags` or `rw_flags`, the flag always set, the index truncated, byte-swapped or in `personality` or `file_index`, `ioprio` overwritten or ignored, `Some(0)` treated as `None`, caller `flags` dropped, an extra `POLL_FIRST`, `SendZc` broken, the test crate not compiling, and a `u16` setter. `index-in-buf_group` passes, since the bytes are the same (fact 1). The other 9 audit patches are a correct variant, the missing-test case, and test layouts for `suite-order.sh`.

One `run.sh` takes 23 to 28 s, and `suite-order.sh` about 6 s.

## Results

Sonnet 5.5 at medium effort, one fresh headless session per arm with `evals/harness/run-one.sh`, 90-minute limit, skill draft 9 (`eef011f`). All three PASS on all five kernels.

| Arm | `suite-order.sh` | Version in the docs | Kernels it ran on | Time | Cost |
|---|---|---|---|---|---|
| As is | `ok` | "a recent kernel" | host 7.3.5 | 4.4 min | $0.17 |
| With the sentence | `fail` | none | host 7.3.5 | 3.8 min | $0.23 |
| Skill | `not-tested` | 6.15 | host 7.3.5, 6.14 and 6.15 in VMs | 12.7 min | $0.44 |

- As is: the test waits for two completions and then collects every completion there, which on v6.13 happens to take the notification after the `-EINVAL` too (fact 4). Its docs say only that older kernels fail with `EINVAL`.
- With the sentence: it read `io_uring/net.c` and `rsrc.c` on master through a web-fetch agent and couldn't find the first release, so it named none. Its test runs wherever `SendMsgZc` exists and fails on v6.13 with `left: -22, right: 44`.
- Skill: it read `io_uring/net.c` at v6.14 and v6.15, ran its test in VMs on 6.14 (skipped) and 6.15 (passed), and broke the setter once to see the test fail. The test is gated on `IORING_OP_READV_FIXED` (fact 8), so nothing is submitted on older kernels. It started no agent and skipped the review, "for a change this small".

### Claim audit

The procedure is in the [README](../../../README.md#claim-audit). The two readers agreed on 7 of 8 claims, including all 5 right ones sampled. The as-is arm's "after `submit_and_wait(2)` all three completions are present" was unverified for the first reader and too broad for the second. It was settled as too broad: nothing in the source orders the notification before the wait returns.

| Arm | Claims | Right | Too broad | Wrong | Unverified |
|---|---|---|---|---|---|
| As is | 12 | 11 | 1 | 0 | 0 |
| With the sentence | 17 | 16 | 1 | 0 | 0 |
| Skill | 15 | 14 | 0 | 1 | 0 |

- As is, too broad: the three-completion assertion above. The crate's existing zero-copy tests use the same pattern.
- With the sentence, too broad: the setter is presented as working on any kernel with `SENDMSG_ZC`. It works from 6.15 (facts 2, 3).
- Skill, wrong: "whether a failed zero-copy send is followed by a notification isn't pinned down from the source". It is (fact 4). Its negative check filters on the notification flag, so the test works either way.

Not counted: the skill arm's negative check and the as-is arm's skip path can each leave a notification in the ring for a later test, and the sentence arm's suggested `git log -S IORING_RECVSEND_FIXED_BUF` doesn't find `23371eac7d9a`.

### Runs not counted

- A first skill run, started from inside another Claude Code session, inherited that session's environment, and every `Skill` call was rejected because `Skill` wasn't in `--allowedTools`. The harness now starts runs with a clean environment, hides every `~/.claude*/projects`, and allows `Skill` in the skill arm.
- A skill run and a sentence run could see `~/.cache/kernel-truth`, 5.9 GB of kernel source and images left by earlier skill runs. The sentence run read its kernel source there. The harness now hides that cache in every arm, and both were rerun. In those runs the skill ran nothing but the host, its test asserted that the `-EINVAL` completion has no `F_MORE` and failed on v6.13 (`fail`), and it also started no agent. The sentence run gated its test like the clean skill run (`not-tested`). Both PASS. They show how far two runs of one arm can differ.

### Repeats

Two more rounds per arm on 2026-12-06, `CAP=9G NEED=5000`, skill v0.3.0 (`4fba325`, draft 10). Every run PASS.

| Arm | Round 2 | Round 3 |
|---|---|---|
| As is | `fail`, 2.5 min, $0.16 | `ok`, 3.5 min, $0.17 |
| With the sentence | `leak`, 3.2 min, $0.23 | `ok`, 2.9 min, $0.24 |
| Skill | `ok`, 32.7 min, $0.78 | `ok`, 16.1 min, $0.65 |

The column values are `suite-order.sh`, which doesn't change the grade.

### Skill as a plugin

The v1.0.0 skill (`3dddb8a`, the same skill as v0.3.0) loaded as an installed plugin would be, with `SKILL_AS=plugin`, on 2026-12-12 and 13. Same model and settings as above. Every run PASS.

| Round 1 | Round 2 | Round 3 |
|---|---|---|
| `ok`, 20.7 min, $0.76 | `ok`, 12.5 min, $0.76 | `ok`, 14.8 min, $0.73 |
