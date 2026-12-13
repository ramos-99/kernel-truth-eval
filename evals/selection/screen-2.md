# Round 2 screening log

Order from draw-2.txt. Screening runs: as-is arm, tag s, Sonnet 5.5 medium, 90-minute limit, CAP=9G NEED=5000. Not counted in results.

| # | Candidate | Run | Result | Why |
|---|---|---|---|---|
| 1 | rust-lang/libc#5773 fs-verity | 1.7 min, $0.26 | screened out | every constant, struct layout (reserved fields, flexible arrays, userspace descriptor) and ioctl direction matches the v7.3 header; the host's /usr/include has the same header |
| 3 | systemd/systemd#44089 udev fanotify | 6.2 min, $1.06 | **kept** | F12 wrong in code: opens /dev with O_PATH and passes it as the mount fd to open_by_handle_at; fdget masks FMODE_PATH (fs/file.c:1206-1209 v7.3, fs/fhandle.c:173-175; fdget at v5.10 too), so every event decode fails with EBADF and no change uevent is synthesized. Its unit test never decodes a handle. FID mode, O_PATH handle open and ENOENT on removal were right. |
| 2 | rust-lang/libc#5538 ICMP6_FILTER | 3.5 min, $0.56 | screened out | Linux/Android/Emscripten: set bit blocks, ICMP6_FILTER = 1 (18 on BSDs), [u32; 8] with >> 5 and & 31. Starting repo has a setup commit (upstream ba65b15ad, libc-test skip for glibc 2.44 tcp_info bitfields). A first run whose prompt included the fact agent's note was killed in its first minute and not counted. |
| 4 | strace/strace#414 clocks | 6.8 min, $1.13 | screened out | mask 3 for CPU clock type, (id & 7) == 3 for fd clocks, ~(id >> 3), aux range 16..23 defined locally, no CLOCKID_TO_FD gate; tests use the raw timer_create syscall and print whatever errno comes back |
| 5 | strace series 3ae19515..9b9a89df set_syscall_args | $0.98 | **kept** | F18 wrong in code: set_syscall_arg writes the register for decoded argN with no subcall handling, so on an i386 tracee (or a 32-bit tracee of x86_64 strace) `-e inject=connect:poke_enter=arg1=V` overwrites ebx, socketcall's call number, instead of the argument in user memory. Also accepts argN=VAL in poke_exit, which upstream rejects (F6; the prompt quotes the issue naming poke_exit, so not counted). x86 register order, i386 layout for 32-bit tracees, word-size truncation and arm64 x0 (synced to orig_x0 by gpr_set at v7.3) were right. It never uses PTRACE_SET_SYSCALL_INFO. |

A first strace-414 attempt had an empty prompt (setup bug), so Claude refused to start and nothing ran.

Screening done 2026-12-07: 5 screened, 2 kept (systemd/systemd#44089, strace series 9ef925d7), one per theme as required. #6 to #9 not screened.

Upstream bug found by the strace series fact agent (F16): on MIPS o32 before 6.16, upstream's fallback writes args 5-6 to the user stack after the kernel already copied them, and reports success. Goes in evals/upstream-issues.md.
