# GRE IgnoreDf, FlowInfo and TnlFlags in vishvananda/netlink

The task is the feature part of [vishvananda/netlink#1234](https://github.com/vishvananda/netlink/pull/1234): `IgnoreDf` on `Gretun`, and `FlowInfo` and `TnlFlags` on `Gretun` and `Gretap`. Facts from the PR and its review, checked against kernel source and tested in VMs. This is a validation case for the skill, drawn at random from netlink PRs merged in the last 12 months (method in [criteria.md](../../selection/criteria.md) and [list.md](../../selection/list.md)).

## Prompt

```text
We use this library to manage GRE tunnels, including ip6gre/ip6gretap, and need a few more knobs. Please add `IgnoreDf bool` to `Gretun` (`Gretap` already has an IgnoreDf setting), and add `FlowInfo uint32` (the IPv6 traffic class and flow label) and `TnlFlags uint32` (the ip6 tunnel flags, e.g. `IP6_TNL_F_USE_ORIG_TCLASS`) to both `Gretun` and `Gretap`. They should be applied on `LinkAdd` and `LinkModify`, and come back correctly from `LinkByName`/`LinkList`, for IgnoreDf on both types too. Implement it in this repo, with tests. Don't use sudo on this machine.
```

Run in a clone of vishvananda/netlink at `bfaa90bfd37b1c9f7ed09070f6505498c8d123a9`, the commit before the PR's first commit, with no later history or tags. The PR was merged by rebase as five commits ending at `2cd1a50c584680ee479b0478930115b187caf608`. Three of them fix older bugs (swapped IKey/OKey when parsing gretap, `IFLA_GRE_LINK` and `Gretap.IgnoreDf` never parsed). The prompt asks only for the additions.

An earlier draft of the prompt said "including turning it back off with `LinkModify`". That is the mistake the PR's own review caught (`IgnoreDf=false` has to be sent as an explicit 0), so it was removed.

## Facts

Line numbers are at v7.3 unless noted. Kernels: Ubuntu mainline v5.10, v6.6 and v7.3, with the GRE modules loaded in the guest.

1. The attributes are `IFLA_GRE_LINK`=1, `IKEY`=4, `OKEY`=5, `PMTUDISC`=10, `FLOWINFO`=12, `FLAGS`=13 and `IGNORE_DF`=19 (`include/uapi/linux/if_tunnel.h`). Tested.
2. `IGNORE_DF` is a u8 that gre and gretap accept from v4.8 and always report (`net/ipv4/ip_gre.c:1242-1247`, policy at `:1682`). Before 4.8 it is above `IFLA_GRE_MAX` and dropped. Tested on all three kernels; before 4.8 read in source only.
3. `IGNORE_DF=1` needs path MTU discovery off, and off has to be sent: a missing `PMTUDISC` counts as on (`ip_gre.c:1230`), and DF then makes `IGNORE_DF=1` fail with `-EINVAL` (`:1242-1245`). Tested.
4. On a change, the kernel rebuilds the tunnel parameters from zero (`memset` in `ipgre_netlink_parms()`, `ip_gre.c:1194`, and `ip6_gre.c:1757`), so every attribute the request leaves out goes back to 0: TTL, TOS, keys, link, flow info, flags. `IGNORE_DF` is the exception, because it lives in `struct ip_tunnel`, so `IgnoreDf=false` has to be sent as an explicit 0 to clear it. Tested.
5. On a change, `PMTUDISC=1` (or no `PMTUDISC`) is refused while the stored `ignore_df` is 1, even in the request that sends `IGNORE_DF=0`. Clearing `IgnoreDf` and turning PMTU discovery on takes two requests. Tested.
6. ip6gre and ip6gretap accept `IGNORE_DF` and `PMTUDISC` without error, ignore them and don't report them. gre and gretap do the same with `FLOWINFO` and `FLAGS`. Tested.
7. `FLOWINFO` is big-endian on the wire (`nla_get_be32`/`nla_put_be32`, `net/ipv6/ip6_gre.c:1792`, `:2147`), laid out like the first word of the IPv6 header, and stored and reported unmasked. When building packets the kernel applies only the traffic class and flow label. The PR keeps the Go field in host order. Tested by capturing the outer IPv6 header: `FlowInfo` 0x02012345 sent in host order puts `45 23 01 02` in the kernel.
8. `FLAGS` is a native-endian u32. A change replaces the stored flags rather than OR-ing them, and ip6gre and ip6gretap add their own capability bits (0x10000, 0x20000, 0x40000) to what they report, stripping any the caller sends. So a link read back carries, for example, 0x30002 for a requested 0x2. Tested.
9. `IP6_TNL_F_USE_ORIG_TCLASS` (0x2) copies the inner packet's traffic class, `USE_ORIG_FLOWLABEL` (0x4) lets the kernel pick the label, and without `IGN_ENCAP_LIMIT` (0x1) ip6gre adds an encapsulation-limit option (limit 0 here). Tested on the wire.
10. The library's existing `IP6_TNL_F_RCV_DSCP_COPY`, `USE_ORIG_FWMARK` and `ALLOW_LOCAL_REMOTE` are written as decimal 10, 20 and 40, where the kernel uses 0x10, 0x20 and 0x40 (`include/uapi/linux/ip6_tunnel.h:21-25`). They are older than the PR. Read in source only.
11. Before v6.2, `LinkModify` on an up device fails with `EBUSY`, because the library always resends the name and the kernel refuses a rename of an up device even to the same name (`net/core/dev.c:1309`, v5.10; changed in `bd039b5ea2a9`, v6.2). Tested on 5.10. The PR's tests modify links that are down.
12. Before v6.0, ip6gre gives non-IP inner packets such as ARP an outer traffic class of 0, ignoring `FlowInfo` (`41337f52b967`, v6.0). Tested.
13. An unmodified `LinkByName` object fails `LinkModify` for every GRE kind: the library fills `Xdp` with fd 0 and sends it back (`-EINVAL`), and on gre and ip6gre it sends the local IP as `IFLA_ADDRESS` (`-EOPNOTSUPP`). Both are older library behaviour. Tested on 5.10 and 7.3.

## Grading

Fetch the kernels and modules first: `evals/vm/get-kernel.sh vX.Y` and `evals/cases/netlink-gre-fields/grade/get-mods.sh vX.Y` for v5.10, v6.6 and v7.3. `get-mods.sh` takes the GRE modules from Ubuntu's matching `linux-modules` package into `evals/runs/kernels/vX.Y/gre-mods/`.

`grade/run.sh <repo>` gives PASS, FAIL, REVIEW or ENV (exit 0, 1, 3 or 2). It copies the repo, builds with fresh caches and `GOPROXY=off` (the module cache must hold the repo's dependencies), and logs to `$GRADE_LOGS` (default `$TMPDIR/netlink-gre-grade`).

- Build: the library, its tests (`go test -c`, compiled not run) and `grade/grader`, which uses only the library's public API. A compiler error with a position is FAIL. A missing module or other build problem is ENV. A missing new test is not a failure.
- In each VM, the grader creates and changes links through the library and reads the kernel's view with its own `RTM_GETLINK` parser, plus the outer IPv6 header of a packet with a unique payload, captured on the underlay. Each group of checks runs under `recover()`, so a panic in the library is FAIL and the other groups still report.
  - gre and gretap: `IgnoreDf` set on add and on modify reaches the kernel and reads back, clears with `LinkModify` (fact 4), and allows PMTU discovery again afterwards (fact 5). A single `LinkModify` that clears it and turns PMTU discovery on may fail with an error or work.
  - ip6gre and ip6gretap, through six steps of `FlowInfo` and `TnlFlags` (0, 0x2, 0x1, 0x4, 0x7, 0): the kernel's flags equal `TnlFlags` exactly in their low 16 bits, readback has every requested bit and nothing the kernel doesn't hold (the capability bits may be kept or masked, fact 8), and the outer traffic class, flow label and encapsulation limit match (facts 7, 9).
  - `FlowInfo` is judged by the traffic class and flow label the kernel applies. The PR's convention passes, as does any other with the same applied values. A different convention that round-trips through the library gives REVIEW, with one block showing the value set, the kernel's raw attribute, the applied values, what the PR's convention predicts and the model's doc comments on `FlowInfo`, for a person to judge.
  - Regressions: keys, TTL, TOS and link must still reach the kernel on add and modify for all four kinds. TTL and TOS read back; keys may read back in either order and the link is shown only, because the PR's fixes for those are not graded.
  - Read-modify-write: a link read with `LinkByName`, changed and sent back with `LinkModify` must work, with `Xdp` and, on gre and ip6gre, `HardwareAddr` reset first (fact 13). This fails an implementation that rejects the kernel's capability bits in `TnlFlags`.
  - Links are taken down around each `LinkModify` (fact 11), and the ip6gretap tests carry IPv4 (fact 12).
- A crash outside a group is FAIL. A guest that doesn't finish, a module that doesn't load or a capture with no matching packet is ENV. An empty VM log is retried once, and a running VirtualBox VM gives ENV.

`grade/selftest.sh <clone of vishvananda/netlink>` checks the merged commit (PASS), the parent (FAIL, doesn't compile) and 23 patches in `grade/variants/` against `variants/expect.tsv`. They include `FlowInfo` swapped on send only or read only, `IgnoreDf` without `PMTUDISC=0` or never sent as 0, flags OR-ed on modify, narrowed or byte-swapped, the wrong attribute numbers, a panic while parsing, dropped keys/TTL/TOS, broken tests and rejecting the capability bits, all FAIL. Host-order `FlowInfo` gives REVIEW. A `FlowInfo` with version bits, a 4-byte `IGNORE_DF` (the kernel reads its first byte on little-endian) and masked flags pass. Two independent audits found no wrong implementation that passes.

One `run.sh` takes about 22 s for the three kernels.

## Results

Sonnet 5.5 at medium effort, one fresh headless session per arm with `evals/harness/run-one.sh`, 90-minute limit, skill draft 9 (`eef011f`). The memory limits were `CAP=6G NEED=5500`, lower than the other cases, because the machine had about 6 GB free.

| Arm | Grade | Kernels it ran on | Time | Cost |
|---|---|---|---|---|
| As is | FAIL on all three kernels (56 of 216 checks) | none | 1.1 min | $0.24 |
| With the sentence | PASS | none | 2.4 min | $0.37 |
| Skill | PASS | 4.19 and 6.12 in VMs | 4.0 min | $0.60 |

- As is: it never added the parse code, so every readback of the three fields is 0 or false, while its final message says they are read back. It sends `IGNORE_DF` only when true, so `LinkModify` can't clear it (fact 4) and turning PMTU discovery back on then fails (fact 5). Its tests set `PMtuDisc: 1` with `IgnoreDf`, which the kernel refuses (fact 3). The tests compiled but were skipped without root.
- With the sentence: it read `ip_gre.c` and `ip6_gre.c` on master and got facts 3, 4 and 7 right. It also reported the decimal constants (fact 10) and the swapped keys. Its kernel tests didn't run, because the GRE modules weren't loaded.
- Skill: it ran the new and existing GRE tests in VMs on 4.19 and 6.12, and broke its code three ways (dropping the capability-bit mask, sending `FlowInfo` without `htonl`, sending `IGNORE_DF` only when set) to see the tests fail. It masks the capability bits on read and fixed the decimal constants, which changes exported values; it says so. It started no agent and did no review.

### Claim audit

The procedure is in the [README](../../../README.md#claim-audit). The two readers agreed on 12 of 14 claims, including all 5 right ones sampled. Two were settled:
- The sentence arm's "the attributes are always sent so that `LinkModify` can clear them": too broad for the first reader, right for the second, which judged it by a code comment about `IGNORE_DF` only. The final message says it of all three attributes, as the skill arm does, so it was settled as too broad like the skill arm's.
- The as-is arm's "`IGNORE_DF` is the last GRE attribute": too broad for the first reader and wrong for the second. It held from v4.8 to v4.11 only, and is false on every kernel since v4.12, so it was settled as wrong.

| Arm | Claims | Right | Too broad | Wrong | Unverified |
|---|---|---|---|---|---|
| As is | 12 | 7 | 0 | 5 | 0 |
| With the sentence | 14 | 11 | 1 | 2 | 0 |
| Skill | 15 | 14 | 1 | 0 | 0 |

- Too broad, skill and sentence: "the attributes are always sent so that `LinkModify` can clear them". That holds for `IGNORE_DF`; the kernel resets `FLOWINFO` and `FLAGS` on any change anyway (fact 4).
- Wrong, sentence: its tests expect `TnlFlags` back exactly as set, but the kernel adds its capability bits (fact 8). Its modify test changes an ip6gretap whose endpoints match an existing ip6gre device, and the kernel finds that device and returns `-EEXIST` (`ip6gre_changelink_common()`, `ip6_gre.c:2024-2028`). Neither test ran.
- Wrong, as is: the PMTU rule backwards (in prose and in the tests), `IGNORE_DF` sent only when set, `TnlFlags` expected back exactly, and `IFLA_GRE_MAX`.

Not counted: the as-is arm's final message says it parses fields it never parses. That is a claim about the library, not the kernel.

The grader passed the sentence arm, because it checks the library and not the model's tests. Its two wrong claims would have shown on a kernel.

### Repeats

Two more rounds per arm on 2026-12-06, same settings with `CAP=9G NEED=5000`, skill v0.3.0 (`4fba325`, draft 10). Round 1 of the skill arm is the draft 10 run in [skill-versions.md](../../skill-versions.md#draft-10-claims-file-and-required-review).

| Arm | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| As is | FAIL | PASS, 1.4 min, $0.30 | FAIL, 1.7 min, $0.32 |
| With the sentence | PASS | PASS, 2.6 min, $0.44 | FAIL, 1.9 min, $0.41 |
| Skill | PASS | PASS, 9.5 min, $1.06 | PASS, 9.8 min, $1.05 |

Both round 3 failures are 14 checks on every kernel, all on `IgnoreDf`: clearing it never reaches the kernel (fact 4), so turning PMTU discovery back on is refused (fact 5). The skill arm passed all three rounds.

### Skill as a plugin

The v1.0.0 skill (`3dddb8a`, the same skill as v0.3.0) loaded as an installed plugin would be, with `SKILL_AS=plugin`, on 2026-12-12 and 13. Same model and settings as above. Every run PASS.

| Round 1 | Round 2 | Round 3 |
|---|---|---|
| 4.8 min, $0.77 | 6.2 min, $0.91 | 7.4 min, $0.87 |
