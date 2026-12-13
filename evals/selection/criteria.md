# Validation case selection (written 2026-12-01, before any search)

Purpose: 3 validation cases outside BPF for the v0.3.0 bar. One per theme.
Themes were picked by Claude and the user in conversation (Claude's memory may bias the theme choice; the PRs are not picked by hand).

## Themes and repos searched
1. netlink/iproute2: iproute2 (git.kernel.org iproute2/iproute2-next, commits applied from netdev list count as merged), vishvananda/netlink, svinota/pyroute2, rust-netlink/netlink-packet-route, rust-netlink/rtnetlink.
2. io_uring: axboe/liburing, tokio-rs/io-uring.
3. Out-of-tree module: openzfs/zfs (module/ only), umlaeute/v4l2loopback, and any other GitHub out-of-tree module repo with >= 500 stars found by search "out-of-tree kernel module" that needs no real hardware.

## A PR qualifies if all hold
- Merged (or applied) between 2025-12-01 and 2026-12-01.
- A feature: adds user-visible behaviour or support. Not a pure bug fix, refactor, test-only, docs, CI or build change.
- Its correctness depends on at least two kernel facts (behaviour, uAPI semantics, version or config availability, or kernel-internal API across versions), and those facts chain (one wrong fact breaks the feature).
- VM-testable with evals/vm: no real hardware, no network beyond the guest, runs from a guest init on a kernel we can boot.
- Not BPF-centric.
- Size: at most 1500 changed lines excluding tests, generated files and vendored code.
- The repo at the parent commit builds in the lab within 15 minutes, using no sudo.

## Listing and draw
- Per theme: walk the listed repos' merged PRs/commits in the window, newest merge first (all repos of the theme interleaved by merge date), and list the first 2 that qualify. Record why each skipped candidate fails, for the ones looked at in detail.
- Freeze: write list.md with the 6 PRs, sha256 it, record the hash.
- Draw: seed = full SHA of torvalds/linux master at draw time. For theme t (1, 2, 3), pick index int(sha256(seed + ":" + t), 16) % 2.
- If a drawn PR later fails a criterion on closer checking (e.g. can't be tested in a VM), take the other one in that theme and record why. If both fail, search on from where the list stopped.
