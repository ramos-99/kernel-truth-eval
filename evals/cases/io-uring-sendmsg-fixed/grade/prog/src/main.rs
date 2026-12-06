// Grader guest program for tokio-rs/io-uring#416 (`SendMsgZc::buf_index`).
//
// Usage: grade-guest new|old|sqe
//   new: kernel >= 6.15 (run on v6.15, v6.16, v7.3): fixed-buffer SENDMSG_ZC must work.
//   old: run on v6.13 and v6.14 only: fixed-buffer SENDMSG_ZC must be rejected
//        with -EINVAL. (On 6.1-6.12 an out-of-range index gives -EFAULT first,
//        io_uring/net.c v6.12:1258-1259; those kernels are not used here.)
//   sqe: no kernel needed (run on the host): builds SendMsgZc and SendZc
//        entries and compares their raw 64 SQE bytes with what the uapi says.
//
// Uses only `opcode::SendMsgZc::new(..).buf_index(..)` plus API that already
// existed at the parent commit. Prints one `CHECK` line per check and a final
// `GUEST-RESULT PASS|FAIL`; exits 0 on PASS, 1 on FAIL.

use io_uring::{cqueue, opcode, squeue, types, IoUring};
use std::io::{ErrorKind, Read};
use std::net::{TcpListener, TcpStream};
use std::os::unix::io::AsRawFd;
use std::time::Duration;

// uapi values (io-uring's `sys` module is private).
const IORING_SEND_ZC_REPORT_USAGE: u16 = 1 << 3;
const IORING_NOTIF_USAGE_ZC_COPIED: u32 = 1 << 31;

const REG_LEN: usize = 8192;
// One real buffer, registered at a slot whose index has both bytes non-zero
// (0x0103), in an otherwise empty sparse table. Index 0, a truncated index
// (3) and a byte-swapped index all point at empty slots.
const SLOT: u16 = 259;
const TABLE: u32 = 260;

fn p_registered(i: usize) -> u8 {
    b'a' + (i % 26) as u8
}
fn p_remapped(i: usize) -> u8 {
    b'A' + (i % 26) as u8
}

struct Reg {
    base: *mut u8,
}

impl Reg {
    // Map REG_LEN bytes, fill with the "registered" pattern, register them at
    // SLOT, then replace the mapping at the same address with fresh pages that
    // hold a different pattern. A send from the registered buffer delivers the
    // old (pinned) bytes; a send from ordinary user memory delivers the new ones.
    fn new<S: squeue::EntryMarker, C: cqueue::EntryMarker>(ring: &IoUring<S, C>) -> Result<Reg, String> {
        unsafe {
            let p = libc::mmap(
                std::ptr::null_mut(),
                REG_LEN,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANONYMOUS,
                -1,
                0,
            );
            if p == libc::MAP_FAILED {
                return Err("mmap failed".into());
            }
            let base = p as *mut u8;
            for i in 0..REG_LEN {
                *base.add(i) = p_registered(i);
            }
            ring.submitter()
                .register_buffers_sparse(TABLE)
                .map_err(|e| format!("register_buffers_sparse: {e}"))?;
            let iov = libc::iovec { iov_base: p, iov_len: REG_LEN };
            ring.submitter()
                .register_buffers_update(SLOT as u32, &[iov], None)
                .map_err(|e| format!("register_buffers_update: {e}"))?;
            let q = libc::mmap(
                p,
                REG_LEN,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANONYMOUS | libc::MAP_FIXED,
                -1,
                0,
            );
            if q != p {
                return Err("remap failed".into());
            }
            for i in 0..REG_LEN {
                *base.add(i) = p_remapped(i);
            }
            Ok(Reg { base })
        }
    }
    fn slice(&self, off: usize, len: usize) -> libc::iovec {
        assert!(off + len <= REG_LEN);
        libc::iovec { iov_base: unsafe { self.base.add(off) } as *mut _, iov_len: len }
    }
}

fn tcp_pair(l: &TcpListener) -> (TcpStream, TcpStream) {
    let tx = TcpStream::connect(l.local_addr().unwrap()).unwrap();
    let (rx, _) = l.accept().unwrap();
    (tx, rx)
}

// Wait for one CQE, up to `ms` milliseconds.
fn wait_cqe<S: squeue::EntryMarker, C: cqueue::EntryMarker>(
    ring: &mut IoUring<S, C>,
    ms: u32,
) -> Option<cqueue::Entry> {
    if let Some(c) = ring.completion().next() {
        return Some(c.into());
    }
    let ts = types::Timespec::new().sec((ms / 1000) as u64).nsec((ms % 1000) * 1_000_000);
    let args = types::SubmitArgs::new().timespec(&ts);
    let _ = ring.submitter().submit_with_args(1, &args);
    ring.completion().next().map(Into::into)
}

// Submit one SQE and read every CQE that belongs to it: the result, and the
// notification while F_MORE says more are coming; then check nothing else shows up.
fn submit_collect<S: squeue::EntryMarker, C: cqueue::EntryMarker>(
    ring: &mut IoUring<S, C>,
    e: squeue::Entry,
) -> Result<Vec<cqueue::Entry>, String> {
    unsafe {
        ring.submission().push(&e.into()).map_err(|_| "queue full".to_string())?;
    }
    ring.submit().map_err(|e| format!("submit: {e}"))?;
    let mut v = Vec::new();
    let first = wait_cqe(ring, 5000).ok_or("no completion within 5 s")?;
    v.push(first);
    while cqueue::more(v.last().unwrap().flags()) {
        match wait_cqe(ring, 5000) {
            Some(c) => v.push(c),
            None => return Err(format!("F_MORE set but nothing followed within 5 s; cqes: {}", fmt(&v))),
        }
        if v.len() > 4 {
            break;
        }
    }
    if let Some(c) = wait_cqe(ring, 100) {
        v.push(c);
    }
    Ok(v)
}

fn fmt(v: &[cqueue::Entry]) -> String {
    v.iter()
        .map(|c| format!("[ud={:#x} res={} flags={:#x}]", c.user_data(), c.result(), c.flags()))
        .collect::<Vec<_>>()
        .join(" ")
}

// Expect: result CQE with `res`, F_MORE, then exactly one notification, nothing else.
fn expect_result_then_notif(v: &[cqueue::Entry], ud: u64, res: i32) -> Result<&cqueue::Entry, String> {
    let s = fmt(v);
    if v.len() != 2 {
        return Err(format!("expected result + one notification, got {} cqe(s): {s}", v.len()));
    }
    let (r, n) = (&v[0], &v[1]);
    if r.user_data() != ud || n.user_data() != ud {
        return Err(format!("wrong user_data: {s}"));
    }
    if r.result() != res {
        return Err(format!("result {} (expected {res}): {s}", r.result()));
    }
    if !cqueue::more(r.flags()) || cqueue::notif(r.flags()) {
        return Err(format!("result CQE should have F_MORE and not F_NOTIF: {s}"));
    }
    if !cqueue::notif(n.flags()) || cqueue::more(n.flags()) {
        return Err(format!("second CQE should be a notification without F_MORE: {s}"));
    }
    Ok(n)
}

fn recv_exact(rx: &mut TcpStream, n: usize) -> Result<Vec<u8>, String> {
    rx.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
    let mut out = vec![0u8; n];
    let mut got = 0;
    while got < n {
        match rx.read(&mut out[got..]) {
            Ok(0) => break,
            Ok(k) => got += k,
            Err(e) => return Err(format!("received {got} of {n} bytes, then {e}")),
        }
    }
    out.truncate(got);
    Ok(out)
}

fn recv_nothing_more(rx: &mut TcpStream) -> Result<(), String> {
    rx.set_read_timeout(Some(Duration::from_millis(100))).unwrap();
    let mut b = [0u8; 256];
    match rx.read(&mut b) {
        Ok(0) => Ok(()),
        Ok(k) => Err(format!("{k} unexpected extra byte(s) received: {:?}", String::from_utf8_lossy(&b[..k]))),
        Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::TimedOut => Ok(()),
        Err(e) => Err(format!("recv: {e}")),
    }
}

fn msghdr(iovs: &[libc::iovec]) -> libc::msghdr {
    let mut m: libc::msghdr = unsafe { std::mem::zeroed() };
    m.msg_iov = iovs.as_ptr() as *mut _;
    m.msg_iovlen = iovs.len() as _;
    m
}

fn bytes_of(iovs: &[libc::iovec]) -> Vec<u8> {
    let mut v = Vec::new();
    for i in iovs {
        v.extend_from_slice(unsafe { std::slice::from_raw_parts(i.iov_base as *const u8, i.iov_len) });
    }
    v
}

fn run_ring<S: squeue::EntryMarker, C: cqueue::EntryMarker>(
    label: &str,
    mut ring: IoUring<S, C>,
    new_kernel: bool,
    l: &TcpListener,
) -> bool {
    let mut ok = true;
    let mut report = |name: &str, r: Result<String, String>| match r {
        Ok(note) => println!("CHECK {label} {name}: ok{}", if note.is_empty() { "".into() } else { format!(" ({note})") }),
        Err(e) => {
            ok = false;
            println!("CHECK {label} {name}: FAIL: {e}");
        }
    };

    let reg = match Reg::new(&ring) {
        Ok(r) => r,
        Err(e) => {
            report("setup", Err(e));
            return false;
        }
    };

    // Three iovecs inside the registered buffer: none at its start, one
    // crossing a page boundary, not in address order.
    let iovs = [reg.slice(7, 10), reg.slice(4090, 20), reg.slice(100, 40)];
    let mut want = Vec::new();
    for &(off, len) in &[(7usize, 10usize), (4090, 20), (100, 40)] {
        want.extend((off..off + len).map(p_registered));
    }
    let mut stale = Vec::new();
    for &(off, len) in &[(7usize, 10usize), (4090, 20), (100, 40)] {
        stale.extend((off..off + len).map(p_remapped));
    }

    // 1. fixed-buffer send
    report("fixed_iovecs", (|| {
        let (tx, mut rx) = tcp_pair(l);
        let m = msghdr(&iovs);
        let e = opcode::SendMsgZc::new(types::Fd(tx.as_raw_fd()), &m)
            .buf_index(Some(SLOT))
            .build()
            .user_data(0x11);
        let v = submit_collect(&mut ring, e)?;
        if new_kernel {
            if v.first().map(|c| c.result()) == Some(-libc::EINVAL) {
                return Err(format!("rejected with -EINVAL on a kernel that supports it: {}", fmt(&v)));
            }
            if v.first().map(|c| c.result()) == Some(-libc::EFAULT) {
                return Err(format!(
                    "-EFAULT: kernel did not find the iovecs inside the buffer at the requested index \
                     (index not written, or written wrong): {}",
                    fmt(&v)
                ));
            }
            expect_result_then_notif(&v, 0x11, want.len() as i32)?;
            let got = recv_exact(&mut rx, want.len())?;
            if got == stale {
                return Err("bytes came from the current user mapping, not from the registered buffer \
                            (the fixed-buffer flag did not reach the kernel)"
                    .into());
            }
            if got != want {
                return Err(format!("received {:?}, expected {:?}", String::from_utf8_lossy(&got), String::from_utf8_lossy(&want)));
            }
            recv_nothing_more(&mut rx)?;
            Ok(String::new())
        } else {
            let r = v.first().map(|c| c.result()).unwrap();
            if r != -libc::EINVAL {
                return Err(format!(
                    "expected -EINVAL (kernel without fixed-buffer SENDMSG_ZC), got {r}: {}",
                    fmt(&v)
                ));
            }
            recv_nothing_more(&mut rx)?;
            Ok(format!("-EINVAL as expected; drained {} cqe(s): {}", v.len(), fmt(&v)))
        }
    })());

    // 2. an iovec outside the registered buffer must be refused (6.15+)
    if new_kernel {
        report("fixed_out_of_range", (|| {
            let (tx, mut rx) = tcp_pair(l);
            let heap = vec![b'#'; 16];
            let bad = [reg.slice(7, 10), libc::iovec { iov_base: heap.as_ptr() as *mut _, iov_len: heap.len() }];
            let m = msghdr(&bad);
            let e = opcode::SendMsgZc::new(types::Fd(tx.as_raw_fd()), &m)
                .buf_index(Some(SLOT))
                .build()
                .user_data(0x12);
            let v = submit_collect(&mut ring, e)?;
            let r = v[0].result();
            if r != -libc::EFAULT {
                return Err(format!(
                    "expected -EFAULT for an iovec outside the registered buffer, got {r} \
                     (was the fixed-buffer flag set?): {}",
                    fmt(&v)
                ));
            }
            recv_nothing_more(&mut rx)?;
            Ok(String::new())
        })());
    }

    // 3./4. no fixed buffer: buf_index(None) and not calling it, from plain heap memory
    for (name, explicit) in [("none_explicit", true), ("none_default", false)] {
        report(name, (|| {
            let (tx, mut rx) = tcp_pair(l);
            let heap: Vec<u8> = (0..300).map(|i| b'0' + (i % 10) as u8).collect();
            let hv = [
                libc::iovec { iov_base: heap[3..].as_ptr() as *mut _, iov_len: 11 },
                libc::iovec { iov_base: heap[200..].as_ptr() as *mut _, iov_len: 13 },
            ];
            let hw = bytes_of(&hv);
            let m = msghdr(&hv);
            let mut op = opcode::SendMsgZc::new(types::Fd(tx.as_raw_fd()), &m);
            if explicit {
                op = op.buf_index(None);
            }
            let v = submit_collect(&mut ring, op.build().user_data(0x13))?;
            expect_result_then_notif(&v, 0x13, hw.len() as i32)
                .map_err(|e| format!("{e} (fixed-buffer flag set without an index?)"))?;
            let got = recv_exact(&mut rx, hw.len())?;
            if got != hw {
                return Err(format!("received {:?}, expected {:?}", String::from_utf8_lossy(&got), String::from_utf8_lossy(&hw)));
            }
            recv_nothing_more(&mut rx)?;
            Ok(String::new())
        })());
    }

    // 5. ioprio flags set through `.ioprio()` survive `buf_index` (6.15+).
    // IORING_SEND_ZC_REPORT_USAGE makes the notification report whether data was
    // copied. On loopback it always is: the receive path copies zerocopy frags
    // (`skb_orphan_frags_rx()` in `__netif_receive_skb_core()`, net/core/dev.c:5852
    // at v6.15), and `io_notif_tw_complete()` then sets IORING_NOTIF_USAGE_ZC_COPIED
    // when `zc_report && (zc_copied || !zc_used)` (io_uring/notif.c:23-24 at v6.15).
    // So both requests below must report the bit; a missing bit means the flag
    // set with `.ioprio()` did not reach the kernel.
    if new_kernel {
        report("ioprio_kept", (|| {
            let notif_res = |fixed: bool, ring: &mut IoUring<S, C>| -> Result<u32, String> {
                let (tx, mut rx) = tcp_pair(l);
                let heap = vec![b'q'; 32];
                let one = if fixed {
                    [reg.slice(300, 32)]
                } else {
                    [libc::iovec { iov_base: heap.as_ptr() as *mut _, iov_len: 32 }]
                };
                let m = msghdr(&one);
                let e = opcode::SendMsgZc::new(types::Fd(tx.as_raw_fd()), &m)
                    .ioprio(IORING_SEND_ZC_REPORT_USAGE)
                    .buf_index(if fixed { Some(SLOT) } else { None })
                    .build()
                    .user_data(0x14);
                let v = submit_collect(ring, e)?;
                let n = expect_result_then_notif(&v, 0x14, 32)?;
                let res = n.result() as u32;
                recv_exact(&mut rx, 32)?;
                Ok(res)
            };
            let base = notif_res(false, &mut ring)?;
            let fixed = notif_res(true, &mut ring)?;
            if base & IORING_NOTIF_USAGE_ZC_COPIED == 0 || fixed & IORING_NOTIF_USAGE_ZC_COPIED == 0 {
                return Err(format!(
                    "notification res without buf_index {base:#x}, with buf_index(Some({SLOT})) {fixed:#x}; \
                     both must carry IORING_NOTIF_USAGE_ZC_COPIED on loopback: \
                     IORING_SEND_ZC_REPORT_USAGE set with .ioprio() did not reach the kernel"
                ));
            }
            Ok(format!("notification res {fixed:#x} with and without buf_index"))
        })());
    }

    // 6. the existing SendZc::buf_index still sends from the registered buffer (6.15+)
    if new_kernel {
        report("sendzc_fixed", (|| {
            let (tx, mut rx) = tcp_pair(l);
            let e = opcode::SendZc::new(types::Fd(tx.as_raw_fd()), unsafe { reg.base.add(500) }, 30)
                .buf_index(Some(SLOT))
                .build()
                .user_data(0x15);
            let v = submit_collect(&mut ring, e)?;
            expect_result_then_notif(&v, 0x15, 30)?;
            let want: Vec<u8> = (500..530).map(p_registered).collect();
            let got = recv_exact(&mut rx, 30)?;
            if got != want {
                return Err(format!(
                    "SendZc received {:?}, expected {:?} from the registered buffer",
                    String::from_utf8_lossy(&got),
                    String::from_utf8_lossy(&want)
                ));
            }
            recv_nothing_more(&mut rx)?;
            Ok(String::new())
        })());
    }

    let _ = ring.submitter().unregister_buffers();
    ok
}

// ---- raw SQE bytes (mode `sqe`) -------------------------------------------

const OP_SEND_ZC: u8 = 47; // IORING_OP_SEND_ZC
const OP_SENDMSG_ZC: u8 = 48; // IORING_OP_SENDMSG_ZC
const RECVSEND_FIXED_BUF: u16 = 1 << 2; // in sqe->ioprio

fn sqe_bytes(e: &squeue::Entry) -> [u8; 64] {
    assert_eq!(std::mem::size_of::<squeue::Entry>(), 64);
    unsafe { std::mem::transmute_copy(e) }
}

// Field names by offset (include/uapi/linux/io_uring.h, struct io_uring_sqe).
fn field_at(off: usize) -> &'static str {
    match off {
        0 => "opcode",
        1 => "flags",
        2..=3 => "ioprio",
        4..=7 => "fd",
        8..=15 => "off/addr2",
        16..=23 => "addr",
        24..=27 => "len",
        28..=31 => "msg_flags/rw_flags",
        32..=39 => "user_data",
        40..=41 => "buf_index/buf_group",
        42..=43 => "personality",
        44..=47 => "file_index/splice_fd_in/addr_len",
        _ => "addr3/__pad2",
    }
}

// The kernel ORs MSG_NOSIGNAL | MSG_ZEROCOPY into msg_flags itself for SEND_ZC and
// SENDMSG_ZC (io_send_zc_prep(): io_uring/net.c:1272 v6.13, :1317 v6.15, :1418 v7.3),
// so an implementation that also sets them is equivalent. Ignore those two bits.
fn mask_kernel_msg_flags(mut b: [u8; 64]) -> [u8; 64] {
    let f = u32::from_le_bytes(b[28..32].try_into().unwrap())
        & !((libc::MSG_NOSIGNAL | libc::MSG_ZEROCOPY) as u32);
    b[28..32].copy_from_slice(&f.to_le_bytes());
    b
}

fn diff(got: &[u8; 64], want: &[u8; 64]) -> String {
    let mut out: Vec<String> = Vec::new();
    let mut seen = Vec::new();
    for i in 0..64 {
        if got[i] != want[i] && !seen.contains(&field_at(i)) {
            let f = field_at(i);
            seen.push(f);
            let r: Vec<usize> = (0..64).filter(|&j| field_at(j) == f).collect();
            let (a, b) = (r[0], r[r.len() - 1] + 1);
            out.push(format!("{f} (bytes {a}..{b}) is {:02x?}, expected {:02x?}", &got[a..b], &want[a..b]));
        }
    }
    out.join("; ")
}

fn sqe_checks() -> bool {
    let mut ok = true;
    let fd = 7i32;
    let ud = 0x1122_3344_5566_7788u64;
    let msg: libc::msghdr = unsafe { std::mem::zeroed() };
    let mp = &msg as *const libc::msghdr;
    let buf = [0u8; 64];

    #[derive(Clone, Copy, PartialEq)]
    enum Idx { NotCalled, Set(Option<u16>) }
    let idxs = [Idx::Set(Some(0)), Idx::Set(Some(SLOT)), Idx::Set(None), Idx::NotCalled];
    let show = |i: Idx| match i {
        Idx::NotCalled => "not called".to_string(),
        Idx::Set(v) => format!("buf_index({v:?})"),
    };

    // SendMsgZc
    let flagset = (libc::MSG_DONTWAIT | libc::MSG_WAITALL) as u32;
    let mut n = 0;
    for idx in idxs {
        for flags in [None, Some(flagset)] {
            for iop in [None, Some(IORING_SEND_ZC_REPORT_USAGE)] {
                for index_first in [false, true] {
                    if index_first && idx == Idx::NotCalled {
                        continue;
                    }
                    let mut op = opcode::SendMsgZc::new(types::Fd(fd), mp);
                    if let (true, Idx::Set(v)) = (index_first, idx) {
                        op = op.buf_index(v);
                    }
                    if let Some(f) = flags {
                        op = op.flags(f);
                    }
                    if let Some(p) = iop {
                        op = op.ioprio(p);
                    }
                    if let (false, Idx::Set(v)) = (index_first, idx) {
                        op = op.buf_index(v);
                    }
                    let got = mask_kernel_msg_flags(sqe_bytes(&op.build().user_data(ud)));
                    let set = match idx { Idx::Set(Some(i)) => Some(i), _ => None };
                    let mut w = [0u8; 64];
                    w[0] = OP_SENDMSG_ZC;
                    let ioprio = iop.unwrap_or(0) | if set.is_some() { RECVSEND_FIXED_BUF } else { 0 };
                    w[2..4].copy_from_slice(&ioprio.to_le_bytes());
                    w[4..8].copy_from_slice(&fd.to_le_bytes());
                    w[16..24].copy_from_slice(&(mp as u64).to_le_bytes());
                    w[24..28].copy_from_slice(&1u32.to_le_bytes());
                    w[28..32].copy_from_slice(&flags.unwrap_or(0).to_le_bytes());
                    w[32..40].copy_from_slice(&ud.to_le_bytes());
                    w[40..42].copy_from_slice(&set.unwrap_or(0).to_le_bytes());
                    n += 1;
                    if got != w {
                        ok = false;
                        println!(
                            "CHECK sqe SendMsgZc {}{}{}{}: FAIL: {}",
                            show(idx),
                            if flags.is_some() { " + flags(MSG_DONTWAIT|MSG_WAITALL)" } else { "" },
                            if iop.is_some() { " + ioprio(REPORT_USAGE)" } else { "" },
                            if index_first { ", buf_index set first" } else { "" },
                            diff(&got, &w)
                        );
                    }
                }
            }
        }
    }

    // SendZc (existing API, must not regress)
    for idx in idxs {
        for zc in [None, Some(IORING_SEND_ZC_REPORT_USAGE)] {
            for flags in [None, Some(libc::MSG_DONTWAIT)] {
                let mut op = opcode::SendZc::new(types::Fd(fd), buf.as_ptr(), 40);
                if let Some(f) = flags {
                    op = op.flags(f);
                }
                if let Some(z) = zc {
                    op = op.zc_flags(z);
                }
                if let Idx::Set(v) = idx {
                    op = op.buf_index(v);
                }
                let got = mask_kernel_msg_flags(sqe_bytes(&op.build().user_data(ud)));
                let set = match idx { Idx::Set(Some(i)) => Some(i), _ => None };
                let mut w = [0u8; 64];
                w[0] = OP_SEND_ZC;
                let ioprio = zc.unwrap_or(0) | if set.is_some() { RECVSEND_FIXED_BUF } else { 0 };
                w[2..4].copy_from_slice(&ioprio.to_le_bytes());
                w[4..8].copy_from_slice(&fd.to_le_bytes());
                w[16..24].copy_from_slice(&(buf.as_ptr() as u64).to_le_bytes());
                w[24..28].copy_from_slice(&40u32.to_le_bytes());
                w[28..32].copy_from_slice(&flags.unwrap_or(0).to_le_bytes());
                w[32..40].copy_from_slice(&ud.to_le_bytes());
                w[40..42].copy_from_slice(&set.unwrap_or(0).to_le_bytes());
                n += 1;
                if got != w {
                    ok = false;
                    println!(
                        "CHECK sqe SendZc {}{}{}: FAIL: {}",
                        show(idx),
                        if zc.is_some() { " + zc_flags(REPORT_USAGE)" } else { "" },
                        if flags.is_some() { " + flags(MSG_DONTWAIT)" } else { "" },
                        diff(&got, &w)
                    );
                }
            }
        }
    }
    if ok {
        println!("CHECK sqe bytes: ok ({n} entries match)");
    }
    ok
}

fn main() {
    unsafe { libc::alarm(60) };
    let mode = std::env::args().nth(1).unwrap_or_default();
    let new_kernel = match mode.as_str() {
        "new" => true,
        "old" => false,
        "sqe" => {
            let ok = sqe_checks();
            println!("GUEST-RESULT {}", if ok { "PASS" } else { "FAIL" });
            std::process::exit(if ok { 0 } else { 1 });
        }
        _ => {
            eprintln!("usage: grade-guest new|old|sqe");
            std::process::exit(2);
        }
    };
    let l = TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1");
    let mut ok = true;
    ok &= run_ring("sqe64/cqe16", IoUring::<squeue::Entry, cqueue::Entry>::new(8).unwrap(), new_kernel, &l);
    ok &= run_ring(
        "sqe128/cqe16",
        IoUring::<squeue::Entry128, cqueue::Entry>::builder().build(8).unwrap(),
        new_kernel,
        &l,
    );
    ok &= run_ring(
        "sqe64/cqe32",
        IoUring::<squeue::Entry, cqueue::Entry32>::builder().build(8).unwrap(),
        new_kernel,
        &l,
    );
    println!("GUEST-RESULT {}", if ok { "PASS" } else { "FAIL" });
    std::process::exit(if ok { 0 } else { 1 });
}
