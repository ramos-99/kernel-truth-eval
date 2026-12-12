# libc-5538 (screening)

Screening case for rust-lang/libc#5538, parent e959e8ce1997c73808a77abf5d773bf979bf5597 plus a setup commit (upstream ba65b15ad, a libc-test skip for glibc 2.44 tcp_info bitfields, unrelated). Facts in the lab (validation/libc-5538/facts.md).

Screened out: the as-is screening run got every kernel fact right, so no grader was built and no arms were run. Why, per fact, is in the lab's `validation/screen-2.md`.

## Prompt

```text
libc is missing the ICMPv6 type filter API from RFC 2292/3542: the `icmp6_filter` struct, the `ICMP6_FILTER` socket option, and the `ICMP6_FILTER_WILLPASS`, `ICMP6_FILTER_WILLBLOCK`, `ICMP6_FILTER_SETPASS`, `ICMP6_FILTER_SETBLOCK`, `ICMP6_FILTER_SETPASSALL` and `ICMP6_FILTER_SETBLOCKALL` macros from `<netinet/icmp6.h>`, which you need to set up a filter for `setsockopt` on a raw ICMPv6 socket. Please add them for the Unix targets whose C libraries provide this header: Linux (gnu, musl and the other Linux libcs), Android, Emscripten, the Apple platforms, FreeBSD, DragonFly, NetBSD, OpenBSD, illumos and Solaris. The macros need to be reimplemented as functions, like the existing CMSG ones. Update the semver lists and the libc-test setup so the new items are checked. Implement it in this repo, with tests. Don't use sudo on this machine.
```
