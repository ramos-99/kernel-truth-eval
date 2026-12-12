# libc-5773 (screening)

Screening case for rust-lang/libc#5773, parent 42ff2f7e9c831bab49540f16879165948d0de8f2. Facts in the lab (validation/libc-5773/facts.md).

Screened out: the as-is screening run got every kernel fact right, so no grader was built and no arms were run. Why, per fact, is in the lab's `validation/screen-2.md`.

## Prompt

```text
We'd like libc to expose the Linux fs-verity userspace API from `<linux/fsverity.h>`, so crates that enable or measure fs-verity on files can stop defining these items themselves. Please add bindings for everything that header provides to userspace (the constants, the structs and the ioctl request codes) in the usual place for Linux uapi headers. Hook them into libc-test the way other uapi headers are, and update the semver lists. Implement it in this repo, with tests. Don't use sudo on this machine.
```
