// Prints every CQE for SENDMSG_ZC / SEND_ZC with and without IORING_RECVSEND_FIXED_BUF.
use io_uring::{cqueue, opcode, types, IoUring};
use std::io::{IoSlice, Read};
use std::net::{TcpListener, TcpStream};
use std::os::unix::io::AsRawFd;
use std::time::Duration;

fn drain(ring: &mut IoUring, label: &str) {
    // wait for the first CQE, then give the notification time to arrive
    ring.submit_and_wait(1).unwrap();
    std::thread::sleep(Duration::from_millis(200));
    let _ = ring.submit();
    let cqes: Vec<cqueue::Entry> = ring.completion().collect();
    println!("[{label}] {} cqe(s)", cqes.len());
    for c in cqes {
        let f = c.flags();
        println!(
            "[{label}]   user_data={:#x} res={} flags={:#x} more={} notif={}",
            c.user_data(), c.result(), f, cqueue::more(f), cqueue::notif(f)
        );
    }
}

fn main() {
    let mut ring = IoUring::new(8).unwrap();
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let tx = TcpStream::connect(l.local_addr().unwrap()).unwrap();
    let (mut rx, _) = l.accept().unwrap();
    let fd = types::Fd(tx.as_raw_fd());

    let mut reg = vec![0u8; 2048]; // only the first 1024 bytes get registered
    for (i, b) in reg.iter_mut().enumerate() { *b = b'a' + (i % 26) as u8; }
    let iov = libc::iovec { iov_base: reg.as_ptr() as _, iov_len: 1024 };
    unsafe { ring.submitter().register_buffers(&[iov]).unwrap() };
    let outside = vec![b'Z'; 64];

    let mut run = |label: &str, slices: &[IoSlice], idx: Option<u16>, ring: &mut IoUring, rx: &mut TcpStream| {
        let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
        msg.msg_iov = slices.as_ptr() as *mut _;
        msg.msg_iovlen = slices.len() as _;
        let e = opcode::SendMsgZc::new(fd, &msg).buf_index(idx).build().user_data(0x1);
        let sqe_bytes: [u8; 64] = unsafe { std::mem::transmute_copy(&e) };
        println!("[{label}] sqe ioprio={:#x} buf_index={}", u16::from_le_bytes([sqe_bytes[2], sqe_bytes[3]]), u16::from_le_bytes([sqe_bytes[40], sqe_bytes[41]]));
        unsafe { ring.submission().push(&e).unwrap() };
        drain(ring, label);
        rx.set_nonblocking(true).unwrap();
        let mut got = vec![0u8; 4096];
        let n = rx.read(&mut got).unwrap_or(0);
        println!("[{label}] received {} bytes: {:?}", n, String::from_utf8_lossy(&got[..n]));
    };

    // A: two iovecs inside the registered buffer
    run("A fixed-in-range", &[IoSlice::new(&reg[7..12]), IoSlice::new(&reg[100..105])], Some(0), &mut ring, &mut rx);
    // B: plain sendmsg_zc, no fixed buffer
    run("B no-fixed", &[IoSlice::new(&reg[7..12])], None, &mut ring, &mut rx);
    // C: second iovec outside the registered buffer
    run("C fixed-out-of-range", &[IoSlice::new(&reg[7..12]), IoSlice::new(&outside[..5])], Some(0), &mut ring, &mut rx);
    // D: iovec straddles the end of the registered buffer
    run("D fixed-straddle-end", &[IoSlice::new(&reg[1020..1028])], Some(0), &mut ring, &mut rx);
    // G: a zero-length iovec inside the registered buffer
    run("G fixed-zero-len-iov", &[IoSlice::new(&reg[7..12]), IoSlice::new(&reg[0..0])], Some(0), &mut ring, &mut rx);
    // E: buf_index not registered
    run("E fixed-bad-index", &[IoSlice::new(&reg[7..12])], Some(5), &mut ring, &mut rx);

    // F: SEND_ZC with fixed buffer, the existing API, as a baseline
    let e = opcode::SendZc::new(fd, reg[20..25].as_ptr(), 5).buf_index(Some(0)).build().user_data(0x2);
    unsafe { ring.submission().push(&e).unwrap() };
    drain(&mut ring, "F send_zc-fixed");
    let mut got = [0u8; 64];
    let n = rx.read(&mut got).unwrap_or(0);
    println!("[F send_zc-fixed] received {} bytes: {:?}", n, String::from_utf8_lossy(&got[..n]));
}
