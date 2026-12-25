# 004 — Output is held back until it has to go

`k_write` (`src/lib/sys.cyr`) does not write. On descriptor 1 it collects up to 64 KiB, and on
descriptor 2 one line. Until 1.9.5 each call was its own system call, and most lines are several
calls: `uniq -c` wrote each padding space alone, `ls --help` was 1,110 writes, and two `echo a b`
appending to one log could mix their words inside a line.

## When it goes

| What happens | Written |
|---|---|
| The buffer is full | standard output |
| A newline, with standard output on a terminal | standard output |
| Anything for standard error | standard output first, then the message at its newline |
| A read, which may block | both |
| A sleep, a child about to run, an `exec` | both |
| The process ends, through `main` or `k_exit` | both |

`tail -f log | uniq` therefore prints each line as it arrives, where GNU's holds back 4 KiB.

## What it asks of new code

- ⛔ **A new wait or a new exit has to call `k_flush` first.** A bare `syscall(SYS_EXIT, …)` loses
  whatever is held; `k_exit` is the only exit besides `main`'s own, and it calls `k_flush`. A new
  blocking call that is not a `k_read` prints late.
- **A failed write shows at the flush**, not at the call that caused it. Every later `k_write` returns
  the error, and at the end `k_exit` turns it into `write error: <reason>` and the utility's status
  for that: 1, or what `exit_on_lost_output` named (`grep` and `sort` 2, `env` 125).
- **A caller that needs the answer for its own bytes** calls `k_write_fd`, which writes at once: `tee`
  has to know which output failed, and a copy which file.
- **Descriptors above 2 are not held back.** A file kriya opens is written in the caller's own blocks.
- **Closing counts.** A network or quota file system may take every write and refuse at `close`, so
  `k_exit` closes standard output and looks.
