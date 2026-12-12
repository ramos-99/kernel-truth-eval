# strace-414 (screening)

Screening case for strace/strace#414, parent d2c7bee0059e2baf7e0d37f3c32299d01e9dc73d. Facts in the lab (validation/strace-414/facts.md).

Screened out: the as-is screening run got every kernel fact right, so no grader was built and no arms were run. Why, per fact, is in the lab's `validation/screen-2.md`.

## Prompt

```text
strace still prints some clock IDs badly. Dynamic POSIX clocks, like a PTP clock opened from /dev/ptpN and used through its file descriptor, or the CPU-time clock of another process or thread from clock_getcpuclockid() / pthread_getcpuclockid(), show up as bare negative numbers in clock_gettime, clock_getres, clock_settime, clock_adjtime, timer_create and friends, and Linux's new auxiliary clocks show up as CLOCK_???. Please make strace decode both kinds of clock ID everywhere it prints a clock ID, in all -X output styles, and mention it in NEWS. Implement it in this repo, with tests. Don't use sudo on this machine.
```
