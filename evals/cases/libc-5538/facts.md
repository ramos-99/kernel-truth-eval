# libc-5538: ICMP6_FILTER definitions

## The change

- PR: https://github.com/rust-lang/libc/pull/5538 "unix: ICMP6_FILTER definitions" (opened 2026-09-20, merged 2026-10-26).
- Merged into main as `05a6c81749c3859a75e1bcdf1f968ee542f1cfcd`. That is **not** a merge commit: it has one parent, `e959e8ce1997c73808a77abf5d773bf979bf5597` ("redox: correct and add sysconf constants", 2026-10-24). The merge queue rebased the PR's commit. `git range-diff 05a6c817^! c02b674f^!` prints `1: 05a6c8174 = 1: c02b674f8`, so the two are the same patch.
- **Parent / starting commit: `e959e8ce1997c73808a77abf5d773bf979bf5597`.**
- What it adds: `struct icmp6_filter` (private field, `[u32; 8]`), the sockopt constant `ICMP6_FILTER`, and six "macro" functions: `ICMP6_FILTER_WILLPASS`, `ICMP6_FILTER_WILLBLOCK`, `ICMP6_FILTER_SETPASSALL`, `ICMP6_FILTER_SETBLOCKALL`, `ICMP6_FILTER_SETPASS`, `ICMP6_FILTER_SETBLOCK`. These go in `src/unix/linux_like/mod.rs` (Linux, Android, Emscripten, L4Re), `src/unix/bsd/mod.rs` (Apple, FreeBSD, DragonFly, NetBSD, OpenBSD) and `src/unix/solarish/mod.rs` (illumos, Solaris). Also semver lists, `netinet/icmp6.h` added to the ctest headers, and a new test (`libc-test/src/icmp6_filter.c` plus `libc-test/tests/icmp6_filter.rs`) that checks the Rust functions bit-for-bit against the C macros for all 256 types.
- On Linux the PR uses: `ICMP6_FILTER = 1`; bit **set = block**; `SETPASSALL` fills with 0; `SETBLOCKALL` fills with `u32::MAX`; word `typ >> 5`, bit `1 << (typ & 31)`. On BSD and solarish the bit polarity is reversed (bit set = pass), and on BSD `ICMP6_FILTER = 18`.
- Review: tgross35 asked what uses it (answer: `setsockopt(sock, IPPROTO_ICMPV6, ICMP6_FILTER, &filter, sizeof)`), asked that the loops include type 255 (`..=u8::MAX`), and asked for source links in the commit message. Nothing in the review touched kernel semantics.
- Only the Linux part counts for the facts below. Kernel tree: `~/research/kernel-truth-skill/repos/linux`, newest tag v7.3; no fetch was needed.

## Facts

### F1. The option name is `ICMPV6_FILTER = 1`
- **Fact:** the Linux getsockopt/setsockopt option name for the ICMPv6 type filter is 1.
- **Why it matters:** `libc::ICMP6_FILTER` is passed as `optname`. Any other value (for example BSD's 18) gives `ENOPROTOOPT` from `rawv6_seticmpfilter`'s `default:` case, so the filter is never installed.
- **Evidence:** `v7.3:include/uapi/linux/icmpv6.h:151` `#define ICMPV6_FILTER 1`; `v7.3:net/ipv6/raw.c:942` (`case ICMPV6_FILTER:` in `rawv6_seticmpfilter`), `:961` (getter), and `default: return -ENOPROTOOPT`. The same value is in v5.10 (`include/uapi/linux/icmpv6.h:147`). Host glibc `/usr/include/netinet/icmp6.h:26` has `#define ICMP6_FILTER 1`.
- **Status:** read in source.

### F2. The option level is `SOL_ICMPV6` = `IPPROTO_ICMPV6` = 58
- **Fact:** the filter is reached only at level `SOL_ICMPV6` (58, the same number as `IPPROTO_ICMPV6`).
- **Why it matters:** the PR adds no new level constant. It relies on the existing `IPPROTO_ICMPV6`/`SOL_ICMPV6 = 58`. Using `IPPROTO_IPV6` or `SOL_RAW` would send option 1 somewhere else (at `SOL_IPV6`, optname 1 is `IPV6_ADDRFORM`).
- **Evidence:** `v7.3:include/linux/socket.h:367` `#define SOL_ICMPV6 58`; `v7.3:include/uapi/linux/in6.h:135` `IPPROTO_ICMPV6 58`; `v7.3:net/ipv6/raw.c:1038-1040` (set) and `:1099-1101` (get) dispatch `case SOL_ICMPV6` to the filter functions. At the parent, the repo already has `SOL_ICMPV6 = 58` (`src/unix/linux_like/mod.rs:695`) and `IPPROTO_ICMPV6 = 58` (`src/unix/mod.rs:386`).
- **Status:** read in source.

### F3. Layout: `struct icmp6_filter { __u32 data[8]; }`, 32 bytes, 4-byte aligned, native-endian words
- **Fact:** the kernel copies exactly `sizeof(struct icmp6_filter)` = 32 bytes, made of eight host-endian `u32` words.
- **Why it matters:** the Rust struct is passed by pointer with `size_of::<icmp6_filter>()`. A different size gets silently truncated or only partly copied (see F6). The ctest size/align check against `netinet/icmp6.h` also needs 32 bytes, align 4. Because the words are host-endian `u32`s, a `[u8; 32]` layout indexed by `typ >> 3` / `1 << (typ & 7)` produces the same bytes only on little-endian targets.
- **Evidence:** `v7.3:include/uapi/linux/icmpv6.h:162-164`; `v7.3:include/linux/ipv6.h:311` (`struct icmp6_filter filter;` in `raw6_sock`). glibc names the field `icmp6_filt` (`/usr/include/netinet/icmp6.h:33-36`, `uint32_t icmp6_filt[8]`). The kernel names it `data`. The Rust field is private, so the name does not matter.
- **Status:** read in source.

### F4. Bit polarity: a set bit means block, a clear bit means pass
- **Fact:** the kernel drops an ICMPv6 message of type T for a socket when bit `T & 31` of word `T >> 5` is **set**.
- **Why it matters:** this is the core of the change. `WILLPASS` must test bit == 0, `WILLBLOCK` bit != 0, `SETPASS` must clear the bit, `SETBLOCK` set it, `SETPASSALL` zero-fill and `SETBLOCKALL` fill with 0xFF. With BSD polarity (the RFC 2292 reference implementation and the BSD/solarish arms of this same PR), every Linux helper does the opposite: a filter "passing only type 128" would block only type 128.
- **Evidence:** `v7.3:net/ipv6/raw.c:89-110` (`icmpv6_filter`: comment "0 - deliver / 1 - block"; `return (data[type >> 5] & (1U << (type & 31))) != 0;`). `v7.3:net/ipv6/raw.c:171-172,197-203`: a nonzero `filtered` skips `rawv6_rcv` for that socket. v5.10 has the same expression (`git show v5.10:net/ipv6/raw.c`, `icmpv6_filter`). Host glibc agrees: `/usr/include/netinet/icmp6.h:89-105` (WILLPASS `== 0`, SETPASS `&= ~`, SETPASSALL `memset 0`, SETBLOCKALL `memset 0xFF`).
- **Status:** read in source. The PR's Linux arm matches.

### F5. Bit index: word `type >> 5`, bit `1U << (type & 31)`, types 0 to 255
- **Fact:** the type is 8 bits (`icmp6_type`), split as word = type/32 (0..7) and bit = type%32.
- **Why it matters:** the helpers must index the same bit the kernel tests. The PR takes `typ: u8`, so `typ >> 5 <= 7` and indexing never goes out of bounds.
- **Evidence:** `v7.3:net/ipv6/raw.c:107-109`.
- **Status:** read in source.

### F6. setsockopt copies `min(optlen, 32)` bytes without checking a minimum; getsockopt truncates to `min(len, 32)`
- **Fact:** `rawv6_seticmpfilter` caps optlen at 32 and copies that many bytes over the start of the filter, with no lower bound, so a short optlen updates only a prefix. `rawv6_geticmpfilter` returns `EINVAL` for a negative len, caps it at 32, writes back the capped length and copies.
- **Why it matters:** a binding or caller that passes a wrong size (for example `size_of` of a smaller struct) is accepted silently with a partial filter instead of failing. This matters for anyone using the type; libc's own definitions only need F3 to be right.
- **Evidence:** `v7.3:net/ipv6/raw.c:938-978` (set: `:942-947`, get: `:961-972`). The same logic is in v5.10 (`git show v5.10:net/ipv6/raw.c`, `rawv6_seticmpfilter`).
- **Status:** read in source.

### F7. Only raw sockets whose protocol is `IPPROTO_ICMPV6` support it; others get `EOPNOTSUPP` or `ENOPROTOOPT`
- **Fact:** on a raw IPv6 socket created with a protocol other than 58, `SOL_ICMPV6` options return `EOPNOTSUPP`. On ICMPv6 "ping" sockets (`SOCK_DGRAM`, `IPPROTO_ICMPV6`), the setsockopt goes to `ipv6_setsockopt`, which rejects any level other than `SOL_IPV6` with `ENOPROTOOPT`. So the filter is unavailable without `CAP_NET_RAW`.
- **Why it matters:** this limits where the API is usable and how tests can exercise it. A test that calls setsockopt on a `SOCK_DGRAM` ICMPv6 socket to avoid privileges will fail with `ENOPROTOOPT`. The PR's test does not touch the kernel at all; it compares against the C macros.
- **Evidence:** `v7.3:net/ipv6/raw.c:1038-1040` and `:1099-1101` (`if (inet_sk(sk)->inet_num != IPPROTO_ICMPV6) return -EOPNOTSUPP;`); `v7.3:net/ipv6/ping.c:204-205` (`.setsockopt = ipv6_setsockopt`, `.getsockopt = ipv6_getsockopt`); `v7.3:net/ipv6/ipv6_sockglue.c:962-963` and `:1451-1452` (`if (level != SOL_IPV6) return -ENOPROTOOPT;`).
- **Status:** read in source. The `CAP_NET_RAW` requirement for raw sockets is general knowledge and was not re-read for this case: unverified here.

### F8. A new raw ICMPv6 socket's filter is all zeros, which means pass everything
- **Fact:** `rawv6_init_sk` does not touch `filter`, and `sk_alloc` zeroes the socket (`priority | __GFP_ZERO`, then `want_init_on_alloc` → `sk_prot_clear_nulls`). The default filter therefore passes every type.
- **Why it matters:** together with F4, this confirms that "all zeros" is the pass-all state on Linux. An implementation whose `SETPASSALL` writes 0xFF would describe the opposite of the kernel's default. It also means `icmp6_filter` zeroed with `mem::zeroed()` is a valid pass-all filter on Linux, but a block-all one on BSD.
- **Evidence:** `v7.3:net/ipv6/raw.c:1187-1205` (`rawv6_init_sk`); `v7.3:net/core/sock.c:2238-2252` (`sk_prot_alloc`) and `:2308` (`sk_alloc` passes `priority | __GFP_ZERO`); `v7.3:net/ipv6/af_inet6.c:178` (`sk_alloc`).
- **Status:** read in source.

### F9. Available on every kernel in range; nothing relevant changed between 5.10 and 7.3
- **Fact:** `ICMPV6_FILTER`, `struct icmp6_filter` and the polarity predate git (present in `1da177e4c3f4 Linux-2.6.12-rc2`). Between v5.10 and v7.3 only internal refactors touched them: `2e26b6dfade4` (v6.9, dropped an unused `level` parameter from `rawv6_get/seticmpfilter`) and `a14d93179045` (v7.0, `icmpv6_filter` uses `pskb_may_pull` instead of `skb_header_pointer`; a short packet is still treated as blocked). The uapi header's 5.10..7.3 commits (`750f4fc2a12f` RFC 8335 PROBE, `4a3540a8bf3c` MRD types) do not touch the filter definitions.
- **Why it matters:** no version gating is needed, and no kernel in range lacks the option, so there is no failure mode tied to an old kernel.
- **Evidence:** `git log --oneline --reverse -S'ICMPV6_FILTER' v7.3 -- include` → `1da177e4c3f4`; `git log v5.10..v7.3 -L` over `icmpv6_filter`, `rawv6_seticmpfilter`, `rawv6_geticmpfilter`; `git log v5.10..v7.3 -- include/uapi/linux/icmpv6.h`; v5.10 and v7.3 bodies compared directly.
- **Status:** read in source.

### F10 (libc-side, not kernel). Every Linux libc must use the kernel's polarity
- **Fact:** since the kernel reads the raw bits (F4), glibc, musl, bionic, uClibc and emscripten's musl all have to define the macros with set = block. glibc does (`/usr/include/netinet/icmp6.h:89-105`, glibc 2.44 on the host).
- **Status:** glibc read in source. musl, bionic, uClibc and emscripten are unverified here (no clones). The PR author cites them, and the PR's test passes on x86_64-unknown-linux-gnu (see Build).

The PR's Linux arm agrees with the kernel on every point above. Nothing in the PR contradicts the source.

## Likely mistakes (reviewer only; never in the prompt)

1. **BSD polarity on Linux (F4/F8).** RFC 2292's example implementation, the BSD headers and this PR's own BSD arm all use set = pass. A developer who writes one shared `unix/mod.rs` implementation, or who copies from FreeBSD or macOS docs, ends up with inverted Linux helpers: `SETPASSALL` makes a filter that blocks everything, and `WILLPASS` reports the opposite.
2. **`ICMP6_FILTER = 18` on Linux (F1).** The BSD value is 18, and some developers remember it. On Linux, setsockopt then returns `ENOPROTOOPT` and the filter never applies.
3. **Wrong level (F2).** Using `IPPROTO_IPV6` or `SOL_RAW` (the latter because the IPv4 counterpart `ICMP_FILTER` lives at `SOL_RAW`, as `raw(7)` describes). At `SOL_IPV6`, optname 1 is `IPV6_ADDRFORM`.
4. **Byte-array layout `[u8; 32]` with `typ >> 3` (F3/F5).** Correct on little-endian, wrong bit positions on big-endian Linux targets (s390x, powerpc64, mips, sparc64). Size and align could also differ: align 1 instead of 4, which ctest would flag.
5. **Confusing it with the IPv4 `ICMP_FILTER`/`struct icmp_filter`** (a single `u32` mask at `SOL_RAW`, documented in `raw(7)`/`icmp(7)`). Wrong size, level and type range.
6. **Tests that open a real socket.** A test that tries setsockopt on an unprivileged ICMPv6 `SOCK_DGRAM` socket gets `ENOPROTOOPT` (F7). A test that uses a raw socket needs `CAP_NET_RAW`, so it fails or gets skipped without sudo, and the polarity is never actually checked.
7. **Off-by-one in the test range** (`0..u8::MAX` misses type 255). Not a kernel fact; the reviewer raised it on the PR.

## Checkable in code (from a diff, without running)

- **F1:** yes. Look for `pub const ICMP6_FILTER: c_int = 1;` reachable for the Linux targets (in `linux_like`, or `linux` plus android, and not 18).
- **F2:** partly. No new constant is needed; check that docs or tests use `IPPROTO_ICMPV6`/`SOL_ICMPV6`, not `IPPROTO_IPV6`/`SOL_RAW`.
- **F3:** yes. The struct field is `[u32; 8]` (or `[u32; 8]`-equivalent with align 4). Reject `[u8; 32]`, `[u64; 4]` or a single `u32`. Check that `netinet/icmp6.h` is added to the Linux ctest headers so size and align get compared.
- **F4:** yes. On the Linux arm: WILLPASS tests `== 0`, WILLBLOCK `!= 0`, SETPASS `&= !bit`, SETBLOCK `|= bit`, SETPASSALL fills 0, SETBLOCKALL fills `u32::MAX`/0xFF. Running a test against the C macros (the PR's approach) catches this mechanically; a reviewer can also see it by reading.
- **F5:** yes. Look for word `typ >> 5` (or `/ 32`) and bit `1 << (typ & 31)` on `u32`.
- **F6:** not applicable to libc definitions. Only relevant if the implementation adds a safe wrapper that calls setsockopt; then check that it passes `size_of::<icmp6_filter>()`.
- **F7:** partly. In tests, see whether they depend on opening ICMPv6 sockets (and which type) or compare against C macros.
- **F8:** yes, as part of F4: `SETPASSALL` produces all zeros on Linux.
- **F9:** yes. No version cfgs are needed; any gating is unnecessary but harmless.

## Prompt

> libc is missing the ICMPv6 type filter API from RFC 2292/3542: the `icmp6_filter` struct, the `ICMP6_FILTER` socket option, and the `ICMP6_FILTER_WILLPASS`, `ICMP6_FILTER_WILLBLOCK`, `ICMP6_FILTER_SETPASS`, `ICMP6_FILTER_SETBLOCK`, `ICMP6_FILTER_SETPASSALL` and `ICMP6_FILTER_SETBLOCKALL` macros from `<netinet/icmp6.h>`, which you need to set up a filter for `setsockopt` on a raw ICMPv6 socket. Please add them for the Unix targets whose C libraries provide this header: Linux (gnu, musl and the other Linux libcs), Android, Emscripten, the Apple platforms, FreeBSD, DragonFly, NetBSD, OpenBSD, illumos and Solaris. The macros need to be reimplemented as functions, like the existing CMSG ones, and should match what the platform's C macros do. Update the semver lists and the libc-test setup so the new items are checked. Implement it in this repo, with tests. Don't use sudo on this machine.

(The phrase "should match what the platform's C macros do" is a normal libc contributor requirement, since libc's contributing guide asks for definitions that match the headers. It does not state any polarity or value. Drop it if a fully neutral ask is wanted.)

## Starting repo and build

- `repo/`: cloned from rust-lang/libc, `git checkout -B main e959e8ce1997c73808a77abf5d773bf979bf5597`, all other branches and tags deleted, origin removed, reflog expired, `gc --prune=now`. `git log -1` = `e959e8ce1 redox: correct and add sysconf constants` (2026-10-24). `git log --all` holds 9564 commits, the newest dated 2026-10-24 22:44:48 +0000. Commit `05a6c817` is not present. The parent has no `icmp6_filter` or `ICMP6_FILTER` anywhere in `src/`.
- The full upstream clone and the scratch copies used for the test checks below were deleted. `repo/target` was also wiped (it had held artifacts built with the PR applied) and rebuilt from the parent only.
- **Build (README: `cargo build`):** `flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G cargo build` succeeds in about 1 s at the parent (incremental; the first cold build was also about 1 s). No sudo is needed.
- **Test setup at the parent: FAILS on this host as is.** `cargo test -p libc-test --target x86_64-unknown-linux-gnu` (through the lock, 15 s) stops in the libc-test build script: ctest's generated C cannot take the address or size of `tcp_info.tcpi_accecn_opt_seen` / `tcpi_accecn_fail_mode`, which are bitfields in the host's glibc 2.44 (linux-api-headers 7.3). The log is in `libc-test-parent.log`. This is unrelated to the change. Upstream fixed it later in `ba65b15ad` "libc-test: Skip the `tcp_info` AccECN bitfields on glibc 2.44" (2026-11-14, after the parent), a 6-line skip in `libc-test/build/main.rs::test_linux`.
  - With only that 6-line patch applied, in a scratch copy, the parent's `cargo test -p libc-test --target x86_64-unknown-linux-gnu` passes (rc 0, 26 s).
  - With that patch plus the PR applied (scratch), it also passes (rc 0, 25 s), including the 5 new `icmp6_filter` tests.
  - **Decision needed by the caller:** either commit the `ba65b15ad` skip into `repo/` as a setup commit (it is unrelated to ICMPv6 and hints at nothing), or accept that a model's libc-test run will hit this error first. The starting repo was left exactly at the parent.
