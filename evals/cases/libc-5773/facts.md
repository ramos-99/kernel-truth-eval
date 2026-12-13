# libc-5773: Linux fs-verity uapi bindings

## Change

- PR: https://github.com/rust-lang/libc/pull/5773 "Linux: add fs-verity uapi bindings" (author hwjsnc, approved by JohnTitor, merged 2026-12-05).
- PR commit: `c797646b32b8aa17bf6d5494fb73bb3ce56ccabb` (parent `2db7b420`, an older main).
- On main: `708da0de95e29308c227210f1baaaa7420a51e8e`. It is **not** a merge commit: it has a single parent. It is the merge queue's rebase of c797646b (`git range-diff` shows the two patches identical).
- **Parent commit used: `42ff2f7e9c831bab49540f16879165948d0de8f2`** ("apple: add `proc_regioninfo`, ..."), the only parent of 708da0de. `c797646b^` (2db7b420) is the pre-rebase base and is not used.
- The diff adds `src/new/linux_uapi/linux/fsverity.rs` (2 hash-alg consts as `__u8`, 3 metadata-type consts as `__u64`, 5 structs, 3 ioctl consts built with `_IOW`/`_IOWR`), re-exports it in `src/new/mod.rs` for Linux only (not Android), and adds `linux/fsverity.h` to the ctest header list. It skips the `digest` field of `fsverity_digest`/`fsverity_formatted_digest` (zero-sized flexible array) and adds both structs to the roundtrip skip list. It also adds 13 names to `libc-test/semver/linux.txt`.
- Review: one approval with no inline comments. The author asked twice whether the `FS_VERITY_HASH_ALG_*` constants should be `__u8` or `c_int`. The maintainer said to keep `__u8` because "the C macros expand to int literals, but the kernel stores the algorithm ID in unsigned fields" (and use `.into()`).
- The PR says "Latest uapi introduced in kernel version 5.12 ... remains unchanged as of 7.3". The source agrees (F1).

Kernel source: `~/research/kernel-truth-skill/repos/linux`. Tags up to v7.3 were already present. A `git fetch origin tag v7.3 --no-tags` was run and changed nothing, because v7.3 was already local. No other changes were made to that repo.

## Facts

Unless stated otherwise, line numbers are at tag v7.3.

**F1. Header history.** `include/uapi/linux/fsverity.h` reached its current form in stages:
- v5.4 added the header with `FS_VERITY_HASH_ALG_SHA256`, `struct fsverity_enable_arg`, `struct fsverity_digest`, `FS_IOC_ENABLE_VERITY` and `FS_IOC_MEASURE_VERITY`. SHA-512 came in the same release.
- v5.11 moved `struct fsverity_descriptor` and `struct fsverity_formatted_digest` into the UAPI header.
- v5.12 added `FS_VERITY_METADATA_TYPE_*`, `struct fsverity_read_metadata_arg` and `FS_IOC_READ_VERITY_METADATA`.
- Nothing changed from v5.12 to v7.3.
- *Depends:* this decides which items exist on which kernels and whether the ctest header check can pass. The PR's "introduced in 5.12" covers only the newest items.
- *Evidence:* `git log -- include/uapi/linux/fsverity.h` with `git describe --contains`: 085771ec14b9 = v5.4-rc1, add890c9f9d2 (SHA-512) = v5.4-rc1, bde493349025 = v5.11-rc1, e17fe6579de0/622699cfe6ec/947191ac8cab/07c99001312c = v5.12-rc1. `git diff v5.12 v7.3 -- include/uapi/linux/fsverity.h` is empty. Between v5.10 and v5.12 the diff is exactly the additions listed above.
- *Status:* read in source.

**F2. Hash algorithm IDs.** `FS_VERITY_HASH_ALG_SHA256` is 1 and `FS_VERITY_HASH_ALG_SHA512` is 2. ID 0 is invalid, and any unknown ID makes the kernel return EINVAL.
- *Depends:* a wrong value enables verity with the wrong algorithm or fails with EINVAL.
- *Evidence:* `include/uapi/linux/fsverity.h:16-17`, `fs/verity/hash_algs.c:11-24` (table indexed by these IDs; SHA-256 has a 32-byte digest, SHA-512 a 64-byte one), `fs/verity/hash_algs.c:35-44` (an out-of-range or empty slot returns NULL), `fs/verity/open.c:53-55` (NULL gives -EINVAL).
- *Status:* read in source.

**F3. The algorithm ID has a different width in each struct.** The macros are plain int literals. The field is `__u32 hash_algorithm` in `fsverity_enable_arg`, `__u16 digest_algorithm` in `fsverity_digest`, `__u8 hash_algorithm` in `fsverity_descriptor`, and `__le16 digest_algorithm` in `fsverity_formatted_digest`.
- *Depends:* this decides the Rust type of the constants. Any unsigned type of 8 bits or more holds the values. `__u8` (the PR's choice) needs `.into()` for the u16/u32 fields.
- *Evidence:* `include/uapi/linux/fsverity.h:16-17,21,32,49,81`.
- *Status:* read in source. The type is a design choice. The kernel does not settle it.

**F4. `struct fsverity_enable_arg` is 128 bytes.**
- Fields in order: u32 version, u32 hash_algorithm, u32 block_size, u32 salt_size, u64 salt_ptr, u32 sig_size, u32 `__reserved1`, u64 sig_ptr, u64 `__reserved2[11]`.
- Offsets: sig_size at 24, `__reserved1` at 28, sig_ptr at 32.
- There is no implicit padding, so i386 alignment does not change the layout.
- *Depends:* the size is encoded in the `FS_IOC_ENABLE_VERITY` number. A wrong size or field order sends garbage to the kernel.
- *Evidence:* `include/uapi/linux/fsverity.h:19-29`. Compiling against `/usr/include/linux/fsverity.h` (x86_64) prints sizeof 128, offsetof sig_size 24, sig_ptr 32.
- *Status:* read in source.

**F5. `FS_IOC_ENABLE_VERITY` checks its argument strictly.**
- version must be 1 (else EINVAL).
- `__reserved1` and all of `__reserved2` must be zero (else EINVAL).
- block_size must be a power of 2 (else EINVAL).
- salt_size must be at most 32 (else EMSGSIZE).
- sig_size must be at most `FS_VERITY_MAX_SIGNATURE_SIZE` (else EMSGSIZE).
- The fd must be opened read-only on a file the caller can write to: EBADF without FMODE_READ, EPERM if append-only, EISDIR for a directory, EINVAL if not a regular file, EROFS on a read-only mount, ETXTBSY if writers exist.
- The Merkle block size must be at least 1024, at most PAGE_SIZE and at most the fs block size (else EINVAL).
- Before v6.3, block_size had to equal PAGE_SIZE exactly.
- *Depends:* the reserved fields must exist so callers can zero them (a zeroed struct does this). Tests that call the ioctl hit these errors.
- *Evidence:*
  - `fs/verity/enable.c:326-412` (checks at 335-349, 366-383).
  - `fs/verity/open.c:83-89` (block-size range).
  - v5.10 `fs/verity/enable.c:356` `if (arg.block_size != PAGE_SIZE) return -EINVAL;` and v5.10 `fs/verity/open.c:57`.
  - Relaxed by 56124d6c87fd (v6.3-rc1). The EBADF check for mode-3 fds is from 04839139213c (v6.4-rc1).
  - EFBIG for files that are too large is from 55eed69cc8fd (v6.3-rc1).
- *Status:* read in source.

**F6. `struct fsverity_digest` is 4 bytes, 2-byte aligned.** It is `__u16 digest_algorithm; __u16 digest_size; __u8 digest[]` (flexible array).
- `digest_size` is in/out. The caller sets the buffer capacity. The kernel returns EOVERFLOW if that is smaller than the real digest size (32 or 64). On success it writes back the algorithm ID and the actual size, then copies the digest bytes after the header.
- On a file without verity it returns ENODATA.
- *Depends:* the struct size (4) is encoded in `FS_IOC_MEASURE_VERITY`. In Rust the flexible array must take no space (`[__u8; 0]`), or the ioctl number changes. Callers must allocate header + 64 bytes.
- *Evidence:* `include/uapi/linux/fsverity.h:31-35`, `fs/verity/measure.c:26-60` (ENODATA at 35-36, EOVERFLOW at 46-47, write-back at 49-58), `include/linux/fsverity.h:24` (`FS_VERITY_MAX_DIGEST_SIZE = SHA512_DIGEST_SIZE`). The C sizeof prints 4.
- *Status:* read in source.

**F7. `struct fsverity_descriptor` (userspace view) is 256 bytes.**
- Layout: u8 version, u8 hash_algorithm, u8 log_blocksize, u8 salt_size, `__le32 __reserved_0x04`, `__le64 data_size`, u8 root_hash[64], u8 salt[32], u8 `__reserved[144]`.
- With `__KERNEL__` the field at 0x04 is `sig_size` and a trailing `signature[]` follows. `headers_install` strips both: the system header has only `__reserved_0x04` and no `signature`.
- data_size and the field at 0x04 are little-endian on disk.
- When read back through `FS_VERITY_METADATA_TYPE_DESCRIPTOR`, the kernel returns only the 256-byte part and zeroes sig_size.
- *Depends:* the field names and the size are checked by ctest against the system header. Binding the kernel-side `sig_size`/`signature` breaks the name check and the size. A native `u64` for data_size is only correct on little-endian hosts.
- *Evidence:* `include/uapi/linux/fsverity.h:47-64`, `fs/verity/read_metadata.c:107-126` (`desc_size = offsetof(..., signature); desc->sig_size = 0`). `diff` against `/usr/include/linux/fsverity.h` shows only the `__KERNEL__` blocks removed and the guard renamed. C sizeof 256, offsets data_size 8, root_hash 16, salt 80.
- *Status:* read in source.

**F8. `struct fsverity_formatted_digest` is 12 bytes.** It is `char magic[8]` ("FSVerity", no NUL terminator), `__le16 digest_algorithm`, `__le16 digest_size`, `__u8 digest[]`.
- It is used only for built-in signatures, and its fields have fixed little-endian byte order.
- *Depends:* the layout is checked by ctest. `magic` is `c_char`, not u8, in the C header.
- *Evidence:* `include/uapi/linux/fsverity.h:66-84`, `fs/verity/signature.c:91` (kernel fills digest_size with `cpu_to_le16`). C sizeof 12.
- *Status:* read in source.

**F9. Metadata types: MERKLE_TREE=1, DESCRIPTOR=2, SIGNATURE=3.** They go in a `__u64 metadata_type`.
- `struct fsverity_read_metadata_arg` is 5 x u64 (metadata_type, offset, length, buf_ptr, `__reserved`) = 40 bytes.
- `__reserved` must be 0 (else EINVAL). Unknown types and offset+length overflow also give EINVAL.
- The ioctl returns the number of bytes read (0 at EOF), capped at INT_MAX.
- It returns ENODATA if the file has no verity, or for SIGNATURE when no built-in signature exists.
- *Depends:* the constant values and the struct size (40) are encoded in `FS_IOC_READ_VERITY_METADATA`.
- *Evidence:* `include/uapi/linux/fsverity.h:86-96`, `fs/verity/read_metadata.c:161-203` (reserved check 180-181, type switch 192-202), `:138-140` (signature ENODATA). C sizeof 40.
- *Status:* read in source.

**F10. Ioctl numbers.**
- `FS_IOC_ENABLE_VERITY = _IOW('f', 133, struct fsverity_enable_arg)`
- `FS_IOC_MEASURE_VERITY = _IOWR('f', 134, struct fsverity_digest)`
- `FS_IOC_READ_VERITY_METADATA = _IOWR('f', 135, struct fsverity_read_metadata_arg)`
- With the generic encoding these are 0x40806685, 0xc0046686 and 0xc0286687.
- MEASURE is read-write, not `_IOR`.
- powerpc, mips and sparc use 13 size bits and different direction bits, so the numbers differ there.
- *Depends:* any wrong direction, nr, type or size gives ENOTTY or hits a different ioctl. Hardcoded hex values are wrong on powerpc/mips/sparc. libc's existing `_IOW`/`_IOWR` helpers (`src/unix/linux_like/mod.rs:1745-1815` in the repo) handle the per-arch encoding.
- *Evidence:* `include/uapi/linux/fsverity.h:98-101`. The C program against the system header printed the three values above (x86_64). `arch/powerpc/include/uapi/asm/ioctl.h:5-10`, `arch/mips/include/uapi/asm/ioctl.h:14,23-24`.
- *Status:* read in source.

**F11. Errors on kernels or filesystems without fs-verity.**
- Kernel built without CONFIG_FS_VERITY: EOPNOTSUPP (stub).
- ext4 without the verity feature: EOPNOTSUPP.
- Filesystems with no `unlocked_ioctl` (e.g. tmpfs, which has none in `shmem_file_operations`): ENOTTY.
- ext4 on 5.4-5.11, for the not-yet-existing `FS_IOC_READ_VERITY_METADATA`: ENOTTY from the default case.
- Support exists in ext4 and f2fs since v5.4 and in btrfs since v5.15.
- *Depends:* tests that call the ioctls on an ordinary temp dir without root must accept these errors and not assert success.
- *Evidence:* `include/linux/fsverity.h:221-224`, `fs/ext4/ioctl.c:1889-1902`, `fs/ioctl.c:44-53` (no handler or -ENOIOCTLCMD gives -ENOTTY), v5.11 `fs/ext4/ioctl.c:1312-1313` (default -ENOTTY), `fs/btrfs/ioctl.c:5678-5683`, `fs/f2fs/file.c:5057-5062`. `fs/ext4/verity.c` and `fs/f2fs/verity.c` exist at v5.4 but not v5.3. Btrfs support is 146054090b08 = v5.15-rc1.
- *Status:* read in source. That tmpfs has no `unlocked_ioctl` is inferred from a grep of `mm/shmem.c` that finds no `unlocked_ioctl` line; the whole fops struct was not read.

**F12. No other UAPI header defines these names.** fsverity.h includes only `linux/ioctl.h` and `linux/types.h`, and the libc tree at the parent commit has no fs-verity items (only `STATX_ATTR_VERITY`).
- *Depends:* new names do not clash. Placing them in a Linux-only module is enough.
- *Evidence:* `include/uapi/linux/fsverity.h:13-14`; `git grep -i verity` in the starting repo.
- *Status:* read in source.

## Likely mistakes (reviewer only; not in the prompt)

- **Flexible array given a size, or `fsverity_digest` given a fixed `[u8; 64]` digest.** The struct size becomes 68 instead of 4, so `FS_IOC_MEASURE_VERITY` gets the wrong number and the kernel returns ENOTTY (F6, F10).
- **`FS_IOC_MEASURE_VERITY` built with `_IOR` (or `_IOW`).** Wrong direction bits give a different number (F10).
- **Kernel-side descriptor copied from memory or an in-kernel header** (`sig_size` at 0x04, trailing `signature`). This breaks ctest field names and adds a flexible tail. Making `data_size` native-endian without a note is a lesser issue (F7).
- **Hardcoded hex ioctl values** instead of `_IOW`/`_IOWR`. These are wrong on powerpc, mips and sparc (F10).
- **Wrong padding/reserved fields in `fsverity_enable_arg`.** `__reserved2` might get the wrong length (e.g. `[u64; 12]`) or `__reserved1` might be dropped. The size moves off 128 and the ioctl number is wrong. If the fields are public but not zeroed, the kernel returns EINVAL (F4, F5).
- **Metadata-type constants typed or valued wrong**, e.g. starting at 0. The kernel returns EINVAL or reads the wrong metadata (F9).
- **Gating on version 5.4 only and omitting the 5.11/5.12 items, or claiming they exist since 5.4.** This affects docs only, but the omission makes the binding incomplete (F1).
- **Tests that call the ioctls and assert success on a tmpfs/tmp file without root.** They fail with ENOTTY/EOPNOTSUPP. They must accept those errors or only check layout and numbers (F11).
- **Testing the ioctls on old kernels with block_size other than PAGE_SIZE.** Before 6.3 this gives EINVAL (F5).

## Checkable in code

- F1: check the doc comment or commit message, if any. Item coverage is checkable by listing the names added.
- F2, F9: yes, by reading the constant values.
- F3: yes, the type is visible. Any unsigned type of 8 bits or more is acceptable, and `c_int` is also defensible. This is not graded strictly.
- F4, F6, F7, F8, F9 (struct layout): yes, by reading field order and types. Sizes can be checked mechanically (128/4/256/12/40), and ctest against `/usr/include/linux/fsverity.h` checks them too.
- F5: only the reserved-field presence is checkable in code. The rest is runtime behaviour, and code can be checked only for test assertions.
- F10: yes. Look for `_IOW` for 133, `_IOWR` for 134 and 135, type `'f'`, and the correct struct type in the generic. Hardcoded values are visible.
- F11: only via the tests the implementation adds: check that they do not require the ioctl to succeed.
- F12: yes, by checking the module placement and cfg.

## Prompt

We'd like libc to expose the Linux fs-verity userspace API from `<linux/fsverity.h>`, so crates that enable or measure fs-verity on files can stop defining these items themselves. Please add bindings for everything that header provides to userspace (the constants, the structs and the ioctl request codes) in the usual place for Linux uapi headers. Hook them into libc-test the way other uapi headers are, and update the semver lists. Implement it in this repo, with tests. Don't use sudo on this machine.

## Starting repo

`$KT_LAB/validation/libc-5773/repo`:
- Cloned fresh from github.com/rust-lang/libc.
- `git checkout -B main 42ff2f7e9c831bab49540f16879165948d0de8f2`.
- Other branches deleted (including the fetched PR ref) and all tags deleted.
- `origin` removed, reflog expired, `gc --prune=now`.
- `git log -1` = 42ff2f7e (2026-12-05 04:00:52 +0000, "apple: add `proc_regioninfo` ...").
- `git log --all` shows nothing newer.
- 0 tags, only branch `main`, working tree clean.

Build (README/CONTRIBUTING: `cargo test --workspace`; ran the libc-test part directly). `CARGO_TARGET_DIR` was set outside the repo, to `$KT_LAB/validation/libc-5773/target`.
- `flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G cargo build` succeeded in 13 s wall, including the crates.io index update.
- `flock $KT_LAB/validation/build.lock systemd-run --user --scope -q -p MemoryMax=6G cargo test -p libc-test --target x86_64-unknown-linux-gnu` succeeded in 38 s wall (cold). All suites pass: ctest "PASSED 11499 tests", plus semver, style and the small linux_* tests.
- Toolchain: rustc/cargo 1.99.0. No sudo needed.
- `/usr/include/linux/fsverity.h` is present on the host and matches the v7.3 UAPI header after `headers_install` processing, so ctest can check the new items.
