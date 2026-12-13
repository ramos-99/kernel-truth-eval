# Frozen candidate list (2026-12-01)

Criteria: criteria.md, sha256 cf03379e99111a25538fbd24a419c617386291d022bfeaf196151de2fe397da7

## 1. netlink/iproute2
- index 0: vishvananda/netlink#1230 "conntrack: add table listing by zone" (merged 2026-11-13)
- index 1: vishvananda/netlink#1234 "Extend GRE support" (merged 2026-11-02)

Skipped, newest first: rtnetlink#205 (API refactor, one fact); vishvananda#1241 (test fix); vishvananda#1222 (one load-bearing fact: netlink autobind on send); iproute2 dpll name additions 11-30 (one fact each, needs DPLL hardware); iproute2 11-23 bpf loader series (BPF); iproute2 a5930249 netconf force_forwarding and b378afb5 xfrm CPU_ACQUIRE (one fact each); iproute2 90647543 dump helper (fix); pyroute2#1505 (fix, #1248); pyroute2#1504 (fix); netlink-packet-route 11-03..11-15 (releases, API breaks, refactors); iproute2 11-09..11-12 ss/libnetlink/netlink commits (fixes and hardening); vishvananda#1216, #1214 (fixes); netlink-packet-route#354 (fix).

## 2. io_uring
- index 0: tokio-rs/io-uring#423 "Add total_len to RecvMulti and RecvMultiBundle" (merged 2026-11-27)
- index 1: tokio-rs/io-uring#416 "Add buf_index to SendMsgZc" (merged 2026-11-07)

Skipped, newest first: tokio#427 (one setter); tokio#425 (release); tokio#424 (four independent thin wrappers, facts don't chain); tokio#421 (fix); liburing#1650 (test fix); tokio#420 (release).

## 3. Out-of-tree module (openzfs/zfs module/, v4l2loopback; the >=500-star search found no other repo)
- index 0: openzfs/zfs#19638 "Linux: free the range on a zvol write-zeroes request" (merged 2026-11-03)
- index 1: openzfs/zfs#19093 "zfs_ctldir: make .zfs/snapshot/<name> btime the snapshot creation time" (merged 2026-09-15)

Skipped, newest first: zfs#19935 (perf fix); v4l2loopback c3fa7183..480d12b1 (build knobs, codespell); zfs#19706, #19745, #19713 (fixes/opt); zfs#19546 (arm64 NEON compat, not bootable in evals/vm); zfs#19656 (fix); v4l2loopback 442d7202 (one fact: kobject_uevent_env); zfs#19589, #19536, #19500, #19276 (fixes/cleanup/perf); zfs#19194 (kernel crypto backend: no effect on stock kernels, needs a patched kernel); zfs#19377 (fix, #19371); zfs#19406, #19398, #19221, #19167, #19131, #19115, #19114 (fixes/perf).

## Draw
seed = torvalds/linux master SHA at draw time; theme t picks int(sha256(seed + ":" + t), 16) % 2.
