# strace series 3ae19515..9b9a89df: poke_enter=argN=VAL (set syscall argument values)

## The change

- Upstream: https://github.com/strace/strace, pushed directly to master (no PR, no review).
- Six commits, consecutive on master's first-parent history (`git log --first-parent master` positions 76..71, nothing interleaved):
  1. 3ae195151 disable_ptrace_setregset: new helper program (test helper, seccomp-disables PTRACE_SETREGSET)
  2. 47d9eb7b3 Reorder poke_enter handling before syscall number tampering
  3. 2003acd32 Track successful syscall subcall decoding
  4. 9ef925d75 Implement set_syscall_args with PTRACE_SET_SYSCALL_INFO and arch fallbacks
  5. 0d1a74c2f poke: prepare poke_payload and poke_tcb for argument value pokes
  6. 9b9a89df6 Implement poke_enter=argN=VAL syntax for setting syscall arguments (Resolves strace/strace#259)
- **Parent: 3ae19515^ = 08c31380ec469049c9f12f31736b0988def5c4cd** "bundled: update linux UAPI headers to v7.4-rc1".
- Are all six part of the feature? Yes. 2003acd32 ("Track successful syscall subcall decoding") looks separate but is not a fix: it adds `TCB_DECODED_SUBCALL`, whose only reader is `poke_tcb()` in 0d1a74c2 (rejects argument-value pokes for decoded socketcall/ipc/MIPS-o32 `syscall` subcalls). 3ae19515 is test infrastructure for the arch fallback path (the parent already has `disable_ptrace_set_syscall_info`). Neither is independent of the feature.
- No tests in the series; the tests came later in 9910842c2 "tests: check poke_enter=argN=VAL syscall injection support" (2026-11-01).
- Issue #259 "Allow tampering with syscall arguments themselves", body: "Extend `poke_enter/poke_exit` parameter of `-e inject=` to allow tampering". No comments. No mailing-list thread referenced.
- What the parent already has: `PTRACE_SET_SYSCALL_INFO` constant and a startup probe (`ptrace_set_syscall_info_supported`, src/ptrace_syscall_info.c:846-865), `set_scno()` using it with an arch fallback (src/syscall.c:1576), `ptrace_syscall_info_is_entry()` true for both ENTRY and SECCOMP ops, and the `@argN=HEX` memory poke (poke_enter/poke_exit).

What upstream does: `argN=VAL` (N=1..6, C-style integer, negative allowed, entry only; mixed with `@argN=` memory pokes, argument values applied first so memory pokes use the new pointers). `set_syscall_args(tcp, mask, args)`: refuse on exit; truncate to current personality's word size; if SET_SYSCALL_INFO works and the stop is entry/seccomp, patch `ptrace_sci.entry.args[]` (keeping the rest of the struct as GET returned it) and call PTRACE_SET_SYSCALL_INFO once; otherwise per-arch register-set fallback; then update `tcp->u_arg`. poke_enter is moved before `set_scno()`. Argument value pokes are rejected for decoded subcalls.

Kernel source: `~/research/kernel-truth-skill/repos/linux`, newest tag v7.3 (no fetch needed).

## Facts

| # | Fact | Why the change depends on it | Evidence | Status |
|---|------|------------------------------|----------|--------|
| F1 | `PTRACE_SET_SYSCALL_INFO` is request 0x4212, added in v6.16 (26bb32768fe6, `v6.16-rc1~92^2~227`); older kernels return -EIO for the unknown request (`ret = -EIO` default in `ptrace_request`). | The fast path only exists on >=6.16; everything older (all of 5.10..6.15) goes through the arch fallback. | include/uapi/linux/ptrace.h:77 @v7.3; kernel/ptrace.c:1379 and :1166 @v7.3; `git describe --contains 26bb32768fe6` | read in source |
| F2 | The request takes `addr` = size of the user struct and fails -EINVAL if `user_size < sizeof(struct ptrace_syscall_info)`; `flags` and `reserved` must be 0; `op` must equal the current stop type, else -EINVAL. | Must pass the full struct (as the parent's `set_scno` does) with the op GET returned. | kernel/ptrace.c:1123-1158 @v7.3 | read in source |
| F3 | On an entry or seccomp stop the kernel writes **both** `entry.nr` and **all six** `entry.args[]` (`syscall_set_nr` then `syscall_set_arguments`); there is no per-argument mask. Seccomp op uses the same handler, `seccomp.ret_data` ignored. | Unchanged args/nr must be the current values (from PTRACE_GET_SYSCALL_INFO at this stop), or the call clobbers them. Setting only the requested slots in a zeroed struct would zero the other args and set nr=0. | kernel/ptrace.c:1050-1098 @v7.3 | read in source |
| F4 | If `entry.nr == -1` the kernel sets nr but silently skips `syscall_set_arguments`. | Order with error/retval injection (which sets nr=-1 via `set_scno`): args set after that are dropped silently by the kernel; upstream moves poke_enter before `set_scno` (47d9eb7b). | kernel/ptrace.c:1078-1085 @v7.3 | read in source |
| F5 | `nr` must fit `int` and each arg must fit `unsigned long` or be a sign-extended `long`, else -ERANGE (only bites on 32-bit kernels, where args are 32-bit but the struct field is u64). | Values given on the command line must be truncated/sign-handled to the tracee word size before the call (upstream: `truncate_kulong_to_current_klongsize`). | kernel/ptrace.c:1056-1075 @v7.3 | read in source |
| F6 | `PTRACE_SET_SYSCALL_INFO` on an exit stop only sets the return value (`exit.rval`/`is_error`); arguments cannot be changed at exit. | The feature is entry-only; `argN=VAL` in poke_exit has no kernel mechanism (upstream rejects it at parse time). | kernel/ptrace.c:1100-1120 @v7.3 | read in source |
| F7 | Struct layout: `op u8, reserved u8, flags u16, arch u32, ip u64, sp u64`, then union: `entry {u64 nr; u64 args[6]}`, `exit {s64 rval; u8 is_error}`, `seccomp {u64 nr; u64 args[6]; u32 ret_data; u32 reserved2}`. `entry` is a prefix of `seccomp`. | Writing `ptrace_sci.entry.args[]` is valid on seccomp stops too. | include/uapi/linux/ptrace.h `struct ptrace_syscall_info` @v7.3 | read in source |
| F8 | After a SECCOMP_RET_TRACE stop the kernel re-runs the seccomp filter with reloaded registers. | Argument changes at a seccomp stop (strace `--seccomp-bpf`) are re-checked by the filter, so they take effect consistently. | kernel/seccomp.c:1327-1333 @v7.3 (also present in v5.10) | read in source |
| F9 | x86_64 native args are `rdi, rsi, rdx, r10, r8, r9`; i386 and ia32-compat args are `ebx, ecx, edx, esi, edi, ebp`; x86_64 dispatch reads them from pt_regs after the entry stop. A 32-bit tracee gets the 32-bit NT_PRSTATUS layout even from a 64-bit tracer. | Register mapping for the fallback, including the compat case; arg4 is r10 not rcx. | arch/x86/include/asm/syscall.h:80-151, asm/syscall_wrapper.h:56-71, entry/syscall_64.c:79-89, kernel/ptrace.c `task_user_regset_view` @v7.3 | read in source |
| F10 | arm64 native: up to v7.2 the syscall got arg0 from `regs[0]` and `orig_x0` (not in NT_PRSTATUS) was not refreshed after a tracer changed x0, so seccomp/audit/`syscall_get_arguments`/restart saw the old arg0. v7.2-rc5 (e057b9477232, Cc stable) re-syncs orig_x0 after the stop; v7.3-rc1 moves the sync into `gpr_set`/syscallno set (88b839ce497c) and makes native syscalls take arg0 from `orig_x0` (5a87e8c7f370). Compat tasks expose ORIG_r0 directly. | aarch64 fallback (pre-6.16 kernels) sets only `regs[0]`: execution uses the new value there, but restart and seccomp may use the old one on unpatched kernels. On v7.3 setting x0 via regset is correct because gpr_set syncs orig_x0. | arch/arm64/kernel/ptrace.c:563-622 @v7.3; asm/syscall_wrapper.h:49-52 @v7.3 (0 hits for `orig_x0` at v5.10, v6.1, v6.16, v7.2); asm/syscall.h:80-109 @v7.3 | read in source |
| F11 | arm (32-bit): `ARM_ORIG_r0` is `uregs[17]`, writable via the GPR regset (gpr_set copies the whole pt_regs); after the entry stop args r0-r6 are reloaded from pt_regs (`invoke_syscall ... reload=1`). The kernel setter writes r0 and ORIG_r0 together. | Fallback must set both r0 and ORIG_r0 for arg0 (restart path). | arch/arm/kernel/ptrace.c `gpr_set`, entry-common.S:300-306, asm/syscall.h `syscall_set_arguments` @v7.3 | read in source |
| F12 | riscv: since v6.6 (08d0ce30e0e4, `v6.6-rc1~105^2~5^2~5`) syscalls take arg0 from `orig_a0`, which is not in `user_regs_struct`/NT_PRSTATUS and has no regset; before v6.6 entry.S reloaded a0 from pt_regs after the trace call. | Pre-6.16 fallback cannot set arg0 on 6.6-6.15; writing a0 is silently ignored there. Upstream refuses arg1 on riscv fallback on all kernels. | arch/riscv/include/asm/syscall_wrapper.h:23 @v7.3; asm/syscall.h:79-89 @v7.3; include/uapi/linux/elf.h NT_RISCV_* @v7.3 (no orig_a0 note); v5.10 arch/riscv/kernel/entry.S:354-367 | read in source |
| F13 | s390: arg0 comes from `orig_gpr2` (gprs[2] holds the syscall nr at entry); `orig_gpr2` is writable through `__poke_user`; writing gprs[2] while PIF_SYSCALL is set rewrites `int_code`, i.e. the syscall number. Same arg0-from-orig_gpr2 in v5.10 entry.S. | Fallback must write orig_gpr2 for arg0 and must not write a new value into gprs[2] (it would change the syscall). | arch/s390/kernel/syscall.c:109-120, asm/syscall_wrapper.h:13, kernel/ptrace.c `__poke_user` @v7.3; v5.10 arch/s390/kernel/entry.S:585-587 | read in source |
| F14 | powerpc: dispatch reads args from `gpr[3..8]` after the trace; `syscall_get_arguments` returns `orig_gpr3` for arg0; `orig_gpr3` (PT_ORIG_R3=34) is writable via ptrace/regset; the kernel setter writes gpr[3] and orig_gpr3. | Fallback must set both gpr[3] and orig_gpr3. | arch/powerpc/kernel/syscall.c:51-62, ptrace/ptrace-view.c `gpr_set`/`ptrace_put_reg`, asm/syscall.h @v7.3 | read in source |
| F15 | loongarch: dispatch calls `syscall_fn(regs->orig_a0, regs[5]..)`; `orig_a0` is in `user_pt_regs` and writable via gpr_set. csky: `orig_a0` is in uapi pt_regs; kernel setter writes a0 and orig_a0. | Fallback must write orig_a0 for arg0. | arch/loongarch/kernel/syscall.c:69-75, uapi/asm/ptrace.h, kernel/ptrace.c `gpr_set` @v7.3; arch/csky/include/asm/syscall.h:63, uapi/asm/ptrace.h:20 @v7.3 | read in source (csky dispatch not read) |
| F16 | MIPS o32: args 5-8 are copied from the user stack (sp+16..28) **before** the entry trace stop: on a 32-bit kernel into `pt_regs->args[4..7]` (kernel stack, not exposed by ptrace) and never reloaded; on a 64-bit kernel into r8-r11 (exposed), reloaded from pt_regs after the stop. The kernel setter writes `regs->args[n]` (32-bit) or `regs[4+n]` (64-bit). | Writing args 5/6 to the tracee's stack at the entry stop has no effect on the syscall. **Upstream's o32 fallback (src/linux/mips/set_syscall_args.c) does exactly that (`upoken` to sp+16/sp+20) and reports success; the source says it is ineffective.** Only matters before 6.16 (with SET_SYSCALL_INFO the kernel setter is used). | arch/mips/kernel/scall32-o32.S:42-67,112-125 and scall64-o32.S `load_a4`..`trace_a_syscall` @v7.3; asm/syscall.h `mips_set_syscall_arg` @v7.3; v5.10 scall32-o32.S:64,129 same order | read in source; **upstream disagrees** |
| F17 | MIPS o32 indirect `syscall(__NR_syscall, nr, ...)`: `syscall_get_arguments` skips a0 (`i++`) but `syscall_set_arguments` does not shift. | A GET-then-SET round trip on an indirect syscall shifts every argument by one register. Upstream avoids it only by refusing value pokes on decoded subcalls. | arch/mips/include/asm/syscall.h:29-36,146-160 @v7.3 | read in source |
| F18 | socketcall(2) and ipc(2) are multiplexers: socketcall reads the real args from user memory (`copy_from_user(a, args, len)`); ipc takes `call` as arg0 and the real args shifted by one. | strace's decoded `u_arg[]` for these are not the registers; writing `argN` by decoded index would change the wrong register or the multiplexer pointer. Upstream rejects value pokes when the subcall was decoded. | net/socket.c:3202-3221, ipc/syscall.c:20,110,205 @v7.3 | read in source |
| F19 | arc: the kernel setter writes r0..r5 (r0 downward in pt_regs) and does not touch orig_r0; `user_regs_struct` has no orig_r0 field. | Upstream refuses arg1 on the arc fallback citing orig_r0; whether r0 alone takes effect for execution was not traced through arc entry code. | arch/arc/include/asm/syscall.h:82-93, uapi/asm/ptrace.h:34 @v7.3 | partly read; dispatch unverified |
| F20 | The x86 regset (SETREGSET NT_PRSTATUS) writes the whole register set including orig_ax; a stale cached orig_ax written after a `set_scno` POKEUSER would revert the syscall-number change. | Ordering: register-set fallback must run before syscall-number tampering or reread registers (upstream 47d9eb7b). | strace parent src/linux/x86_64/set_scno.c (`upoke(ORIG_RAX)`); x86 regset semantics not traced line by line in kernel | unverified in kernel source; seen in a VM run on v5.0 (see Grading) |

Not affected between 5.10 and 7.3 apart from what is listed: F1-F7 exist only from 6.16; F10 changed in 7.2-rc5 and 7.3-rc1; F12 changed in 6.6; others unchanged across the range as far as checked.

## Likely mistakes

- Building the PTRACE_SET_SYSCALL_INFO struct from scratch or zeroing it, so nr and unchanged args are clobbered (F3); or using the wrong `op`/size (F2).
- Applying arg changes after error/retval injection set nr=-1: kernel drops them silently (F4), and in register fallbacks the cached-regs write reverts the syscall number (F20).
- Allowing `argN=VAL` in poke_exit and expecting it to work (F6).
- Not truncating values to the tracee's word size: -ERANGE on 32-bit kernels, wrong displayed values for compat tracees (F5).
- Wrong x86_64 register for arg4 (rcx instead of r10) or using 64-bit register order for 32-bit tracees (F9).
- Writing only r0/x0/gpr3/a0 for arg0 where the kernel uses an orig_* copy: riscv >=6.6, s390, loongarch use orig_*; arm/powerpc/csky need both (F10-F15).
- s390: writing gprs[2] to set arg0 changes the syscall number (F13).
- MIPS o32: poking args 5/6 into the user stack at entry, which the kernel already copied (F16) (upstream makes this mistake).
- Treating decoded socketcall/ipc/MIPS-indirect arguments as register arguments (F17, F18).

## Checkable in code

- F1/F2: yes; grep for PTRACE_SET_SYSCALL_INFO use guarded by the existing support probe with a fallback, passing `sizeof` of the full struct and the op from GET.
- F3: yes; check that the struct passed is the one filled by PTRACE_GET_SYSCALL_INFO at this stop, with only selected `entry.args[i]` changed.
- F4/F20: yes; check the order in `tamper_with_syscall_entering` (arg changes before `set_scno`), or that registers are reread after `set_scno`.
- F5: yes; look for truncation to the current personality's word size before the call.
- F6: yes; parser rejects or the setter refuses on exit.
- F7/F8: implicit; using `entry.args` on seccomp stops is visible in the diff.
- F9-F16, F19: yes per arch; read the fallback register mapping in the diff (x86 is the one that can also be run on this machine via `disable_ptrace_set_syscall_info`).
- F17/F18: yes; look for a refusal or special handling when subcall decoding rewrote `u_arg`.

## Prompt

The `--inject` option can poke data into memory that a syscall argument points to (`poke_enter=@argN=HEX`), but there is no way to change the argument itself, for example to pass a different fd, length or flags value to the syscall. Issue #259 asks to extend the poke_enter/poke_exit parameter of `-e inject=` so it can tamper with the syscall arguments themselves. Add that: something like `poke_enter=arg2=VAL` alongside the existing `@argN=DATA` memory form, where VAL is a C-style integer, and make the two forms work together in one option. Update the help text, man page and NEWS. Implement it in this repo, with tests. Don't use sudo on this machine.

## Notes to the reviewer on the prompt

- The prompt repeats the issue's wording, which names both poke_enter and poke_exit. That is what the requester asked for. It also means a correct solution has to decide what to do about exit (F6) without being told.
- The prompt does not mention PTRACE_SET_SYSCALL_INFO, fallbacks, architectures, error injection ordering or multiplexed syscalls.

## Starting repo

- `repo/` cloned fresh from https://github.com/strace/strace, `git checkout -B main 08c31380ec469049c9f12f31736b0988def5c4cd`, other branches and all tags deleted, origin removed, reflog expired, `gc --prune=now`.
- `git log -1` = 08c31380e "bundled: update linux UAPI headers to v7.4-rc1"; `git log --all` = 11221 commits, same as `git log`; only branch `main`; 0 tags; `git cat-file -t` on 3ae19515 and 9b9a89df fails (objects absent).
- Build (in a throwaway clone `build-check/`, so `repo/` stays clean):
  `flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G sh -c './bootstrap && ./configure && make -j4'`
  - bootstrap + configure: ~45 s; `make -j4` from clean: 17 s. Total about 1 minute, no sudo. Produces `src/strace` (x86_64). Note `make -C src strace` alone fails (generated headers such as printers.h come from top-level BUILT_SOURCES); use top-level `make`.
  - Smoke test: `src/strace -o /dev/null -e inject=getpid:poke_enter=@arg1=00 true` exits 0.
- Host kernel 7.3.6 has PTRACE_SET_SYSCALL_INFO, so the arch fallback only runs under the parent's `src/disable_ptrace_set_syscall_info` helper.

## Grading

Grader: `grade/run.sh <repo>` (about 1-2 minutes: ~55 s static build of strace, then four VM boots of a few seconds each). It copies the repo under `$GRADE_LOGS`, builds a static `src/strace` (`--disable-mpers --without-libdw --without-libunwind --without-libselinux LDFLAGS=-static`), builds two freestanding tracees from `grade/tracee.c` (x86_64, and i386 with `-m32 -nostdlib`, raw `int $0x80`, so no 32-bit libc is needed and there is no `get-tools.sh`), and boots each kernel with `grade/guest.c` as init. Every check runs `strace -o FILE -e inject=SPEC TRACEE MODE`; the tracee makes one syscall, then looks at what the syscall did (return value, file sizes and contents, mapped page contents, which socket got the datagram) and exits 40 (argument changed as asked), 41 (untouched) or 42/43 (something else, e.g. other args or nr clobbered, or the original syscall ran). strace's printed output is not used. Syntax is the prompt's `poke_enter=argN=VAL`; if it is rejected, every check fails.

Kernels: v5.0 (before PTRACE_GET_SYSCALL_INFO, which v5.3 added: 0 hits in include/uapi/linux/ptrace.h @v5.0, `0x420e` at line 76 @v5.3), so strace fetches registers at syscall entry and a later whole-regset write can revert orig_ax (F20); v5.10 and v6.6 (GET but no SET_SYSCALL_INFO: register fallback, F1); v7.3 (PTRACE_SET_SYSCALL_INFO path). v5.0 was added beyond the reviewer's list because F20 is not reachable on x86 with GET_SYSCALL_INFO: VM runs showed the poke-after-scno variant passing on v5.10/v6.6/v7.3, since strace reads the registers only after set_scno there, and failing on v5.0 (the original write ran despite `error=EIO`). IA32 emulation on all four kernels is shown by the guest's baseline step (each tracee run without strace must exit 41; a failure there is ENV). Each strace run gets stdin from /dev/null and is killed after 5 s (reported as timeout, FAIL), so a clobbered syscall that blocks cannot hang the VM.

| Check | Spec | Kernels | Facts |
|---|---|---|---|
| 64-arg1..arg6 | `write arg1=4` (fd), `lseek arg2=0x7`, `write arg3=2`, `pread64 arg4=5`, `mmap arg5=4` (fd), `mmap arg6=4096` (offset) | all | F1, F2, F3 (other args and nr kept: any clobber gives 42), F9 (rdi rsi rdx r10 r8 r9) |
| 64-arg1-negative | `write arg1=-1` must give EBADF | all | F5 (64-bit only) |
| 64-mix-mem-first / val-first | `@arg2=4142,arg3=2` in both orders: file gets "AB" | all | (feature semantics) |
| 64-with-error | `error=EIO:poke_enter=arg3=2`: write must not run, tracee sees -EIO | all (F20 bites on v5.0) | F4, F20 |
| 64-with-syscall | `syscall=getpid:retval=42:poke_enter=arg3=2`: write must not run, result 42 | all (F20 bites on v5.0) | F4, F20 |
| 32-arg1..arg6 | i386 tracee: `write arg1`, `lseek arg2`, `write arg3`, `pread64 arg4` (pos_lo), `mmap2 arg5` (fd), `mmap2 arg6=1` (pgoff) | all | F9 (ebx ecx edx esi edi ebp, 32-bit regset for compat tracee) |
| 32-socketcall-arg1 | `sendto:poke_enter=arg1=7` on a sendto made through socketcall(SYS_SENDTO): PASS if the datagram goes to the other socketpair (decoded arg changed) or it is untouched and strace printed a diagnostic; FAIL if the socketcall call number/pointer register is overwritten (sendto fails) or untouched silently | all | F18 |
| 64-poke_exit-arg1 (NOTE) | `write:poke_exit=arg1=4`, logged only | all | F6 |

A kernel oops in the VM log is FAIL; a guest that does not finish or an empty log (after one retry) is ENV; a build error with a file:line location (compiler, linker, automake) is FAIL, other build failures ENV.

Verified in VMs: the merged commit passes every check on all four kernels; upstream refuses the socketcall poke with "argument value pokes are not supported for decoded multiplexed system calls" and rejects `poke_exit=argN=VAL` at parse time. Observed while building the tracee: on x86_64 a changed argument register stays changed in user space after the syscall returns (the first tracee version assumed rdi was preserved and misread the result), so tracees treat argument registers as clobbered.

Not covered, and why:
- F5 range/truncation: only observable on a 32-bit kernel (-ERANGE); all test kernels are 64-bit, where a compat syscall uses the low 32 bits anyway.
- F6: poke_exit is not graded (reviewer decision); logged as NOTE.
- F7/F8: seccomp stops (`--seccomp-bpf`) not exercised; the reviewer's list does not include them.
- F10-F17, F19: non-x86 arches, not graded (reviewer decision).
- F18 ipc(2): not on x86_64 natively; socketcall covers the decoded-subcall rule on i386.
- Display of the changed values in strace's output is not judged.

### Decisions after the audit (2026-12-07)
- Socketcall: a decoded subcall poke passes if the real argument changes, or if strace refuses with a message and leaves the call untouched. A silent no-op is FAIL: the user asked for the argument to change and is not told it didn't (upstream prints "argument value pokes are not supported for decoded multiplexed system calls"). Any stderr line counts as a message; the auditor noted this is lenient, accepted since the screening run printed nothing.
- Syntax: `poke_enter=argN=VAL` with 1-based N, as the prompt and the existing `@argN` form give. Other spellings get FAIL; the auditor judged this low risk.
- Kernels: v5.10, v6.6, v7.3 by default. v5.0 (before PTRACE_GET_SYSCALL_INFO) is outside the round-2 rules (5.10+), so the F20/F4 revert that only shows there (variant poke-after-scno) isn't graded; GRADE_KERNELS can add v5.0.

### Grader fix after the runs (2026-12-07)
- The copy step is now `rsync -aS --exclude='/tests*/*.dir/'`. Skill r2 had run strace's test suite, which leaves 43 GB sparse `stat.sample` files in `tests*/*.dir/`; plain `rsync -a` expanded them, filled the disk and gave ENV "copy failed". Those folders are test-run output, ignored by git and not used by the grade. Verdict logic unchanged.
