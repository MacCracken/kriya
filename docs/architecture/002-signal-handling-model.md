# 002 — Signal handling model

kriya utilities run as short-lived processes invoked from a shell or pipeline. The signal model is correspondingly minimal at M1 and grows precisely as later milestones introduce utilities that earn the cost of a handler. This note records what kriya does today, what it deliberately does NOT do, and the trigger that lands each follow-on.

## Default behaviour (M1, no installed handlers)

- **SIGPIPE** — kernel default terminates the process with exit code `141` (128 + 13). For `yes`, `head`, `tail`, `tee`, and any other utility that writes to a downstream pipe, this is the correct end state when the reader closes. kriya does not install a handler; the existing default does the right thing. (Every write's return value IS checked, since v1.1.8 — by `k_write`, which records a failure for the dispatcher to report — and on agnos, which has no SIGPIPE, that check is the whole mechanism; see below.)
- **SIGINT** — kernel default terminates with exit `130`. M1 utilities (`true`, `false`, `echo`, `pwd`, `yes`, `sleep`) hold no resources that need rollback, so the default termination is the right answer. `sleep` interrupted by SIGINT exits 130 without printing — same as GNU `sleep`.
- **SIGTERM** — kernel default terminates with exit `143`. Same reasoning as SIGINT.
- **SIGQUIT, SIGSEGV, SIGBUS, SIGFPE** — kernel defaults (core dump or terminate). kriya does not catch these.

## Hard rules (No-Gos)

1. **No utility ignores SIGPIPE by default, and none ignores it without an explicit flag.** SIGPIPE is the canonical "downstream reader is gone" signal; ignoring it would turn `kriya yes | head -10` into a hang on the next write after `head` exits. ⚠ **Amended at 1.6.4 by [ADR 0016](../adr/0016-tee-signal-dispositions.md)**, which was the first thing to need the exception: `tee -p` / `--output-error=MODE` cannot express any of its behaviours unless a write to a closed pipe RETURNS EPIPE instead of killing the process. The concern this rule protects is untouched — `yes` has no such flag, and `tee`'s is opt-in.
2. **No utility catches SIGSEGV / SIGBUS / SIGFPE.** A crash means a bug — the core dump is the diagnostic. kriya does not paper over memory corruption with a handler.
3. **No utility installs a signal handler before `args_init()`** — the args/alloc bootstrap has its own assumptions about signal masks at startup and any pre-init handler runs on an undefined stack.
4. **No utility sleeps in a signal handler.** Handlers do minimal work: set a flag, restore terminal state (M3 `ls --color` if it lands), `_exit(128 + signo)`. They never call `printf`-class functions or take heap locks.

## Triggers for installing handlers (later milestones)

| Utility | Signal | What the handler does | Planned for |
|---|---|---|---|
| `cp`, `mv`, `rm` (destructive) | SIGINT, SIGTERM | Set a `_kriya_interrupted = 1` flag. Main loop checks the flag between operations and exits 130/143 cleanly without leaving a half-copied file. No mid-syscall `cleanup()` — the worst case is one partially-written destination file, which the user sees via the exit code and can resume. | unscheduled |
| `find`, `xargs` (long-running) | SIGINT, SIGTERM | Same flag pattern, checked between directory entries / batched exec spawns. | unscheduled |
| `ls --color` | SIGINT | Restore ANSI defaults (`\x1b[0m`) to stderr before `_exit`. Without it, a ^C mid-output leaves the terminal in a coloured state. | unscheduled |
| `tail -f` | SIGINT | Cleanly close the watched file descriptor and exit 130. | unscheduled |

⚠ The milestones these rows first named (M2–M5) closed without them, and no roadmap slot holds them
now; a row gains a slot when one is filed.

When a handler lands, it gets its own ADR (the policy decision: "destructive utilities install a flag-based SIGINT handler") and the table here grows. The table is the running record, not the decision point.

## Dispositions are not handlers (1.6.4)

⭐ **`tee -i` and `tee -p` change a signal's DISPOSITION to `SIG_IGN`. They install no handler**, and the distinction is what let them ship without any of the infrastructure this table anticipates: `SIG_IGN` installs no function, uses no stack, needs no `sa_restorer`, sets no flag for a loop to poll, and cannot run at an awkward moment. The four hard rules above are about what a handler may DO; none of them binds a disposition.

| Utility | Signal | Disposition | Gated on |
|---|---|---|---|
| `tee` | SIGINT | `SIG_IGN` | `-i` / `--ignore-interrupts` |
| `tee` | SIGPIPE | `SIG_IGN` | `-p` or any `--output-error=MODE` |

⚠ **The trigger table above still has no entry that has fired.** The flag-based handler it describes for `cp`/`mv`/`rm` and `find`/`xargs` is still ahead, and [ADR 0016](../adr/0016-tee-signal-dispositions.md) deliberately does not authorise it.

⛔ **`signal_ignore`/`signal_default` existed in the Cyrius stdlib the whole time** (`lib/syscalls.cyr`, since v6.4.51, with `SIGINT` and `SIGPIPE` already enumerated). `tee`'s header deferred `-i` on "the signal-handler infrastructure ... not yet installed" for six releases and there was nothing to build. ⚠ **Second kriya deferral to outlive its blocker**, after `sleep`'s fractional durations waited on a chrono duration parser that was never coming. **A deferral naming a blocker is a claim with an expiry date; re-check it before repeating it.**

## agnos has no SIGPIPE (1.7.1)

agnos delivers default actions for 9, 18 and 19 only, so the "downstream reader is gone" signal the
rows above rely on never arrives there. What arrives instead is a return value, and `k_write`
(`src/lib/sys.cyr`) is the one place that reads it:

- **From agnos 1.57.9 a pipe write with a4 = 0 blocks** until a reader makes room. `k_write` passes
  a4 = 0 explicitly: a three-argument `syscall(1, …)` passed whatever `r10` held, and a non-zero
  `r10` is O_NONBLOCK, so the same write blocked on one call and short-wrote on the next.
- **With no read end open anywhere the kernel answers -1** — after the part it took, if any. It
  carries no errno. On a descriptor kriya INHERITED (stdout, stderr) `k_write` records it as EPIPE,
  the one cause agnos's ABI names for a -1 on a pipe (and "peer gone" on a channel), and the
  dispatcher prints `write error: broken pipe` and exits 1 — GNU's exit on Linux with SIGPIPE
  ignored, the only environment agnos has (GNU's words differ: `yes: standard output: Broken pipe`).
  `kriya yes | head -1` ends that way there, where Linux kills `yes` with 141 and prints nothing.
  ⚠ `yes` and `seq inf` have no end of their own, so where SIGPIPE is ignored they stop at the first
  write that fails (1.9.5; `seq` did not). Anything that can write for ever must test `k_write`'s
  result or `k_write_failed()`.
- **A file kriya opened itself is never a pipe** on agnos — `open#7` returns no FIFOs — so its -1
  is EIO, and one that takes nothing is ENOSPC at once. ⛔ Labelled EPIPE, a FAT output's -1 at the
  kernel's 4 KiB write-back limit was a "pipe error" to `tee -p`, which dropped it silently at
  exit 0 ([ADR 0016](../adr/0016-tee-signal-dispositions.md), amended).
- ⚠ **"No read end open anywhere" includes the SHELL's copy.** agnsh 2.0.0 keeps its read end while
  it reaps a pipeline, so the write waits for the shell and the pipeline never finishes — as on Linux
  whenever any process holds the read end. It is agnoshi's to fix (issue
  `2026-09-26-pipeline-keeps-read-end-and-hangs` there, with a patch); measured in QEMU with that
  patch applied, `grep . cert.pem | echo x` returns at once and says *broken pipe*.
- **A write that makes no progress for 5 s gives up** with ENOSPC, the name gnulib's `full_write`
  gives a zero-byte write. From 1.57.9 a pipe never gets there; it is the only reader-gone test an
  older kernel allows (a full ring answered 0 forever), and the bound is TIME because `sched_yield`
  parks for a 10 ms tick since 1.57.7 — the 20,000-round bound it replaced was 200 s. ⚠ On such a
  kernel a reader that is alive but stops reading for 5 s looks the same as one that has gone.
- **A descriptor that stalled out stays failed.** Most utilities never look at `k_write`'s result —
  `grep` writes each line in two calls and carries on — so without this every later write to the
  same pipe waited its own 5 s, and a 185 KB `grep` into a stuck pipe took minutes (measured in
  QEMU: the time bound alone left the pipeline hung past 40 s). Later writes to it fail at once;
  `k_close` clears the mark before the number is reused.
- **`k_write` never returns a short count**, on either target: `n`, or a negative errno. Seven
  utilities loop "write the rest" around it, and a short count sent them straight back into the
  stall, for ever.
- **`k_read` passes a4 = 0 too**, so a pipe read blocks in the kernel (1.57.8) instead of polling
  at up to one timer tick per round; its `-2` retry loop stays for kernels that ignore a4.

## Why so light at M1

Every M1 utility is bounded: it either does one syscall and returns (`true`, `false`, `pwd`), prints a fixed buffer once (`echo`), or loops on a single `write(2)` (`yes`). The kernel-default behaviour is correct for all of them. A handler at this stage would be dead weight that consumes the signal_handlers static budget for utilities that don't need it.

## Out of scope

- **SIGCHLD handling** — `find -exec` and `xargs` are parents, and collect children with `wait4`.
  `xargs -P` keeps the pids it started and passes over any other child, takes in what has ended before each
  start, and waits for one of its own when its places are taken or there is no room for another process.
  `find` stops at a failed fork: with no process there is no answer, and `!` would make it "true". Nothing is
  reaped asynchronously. ⛔ That needs SIGCHLD at its default: ignored, which a process inherits from its
  parent, the kernel reaps children itself and every status is lost, so the first spawn restores
  the default (`src/lib/spawn.cyr`, 1.9.5).
- **Signal masking around `*at()` syscalls** — POSIX guarantees these are atomic with respect to signals; no masking needed. If a future utility nests `*at()` calls in a way that requires atomic windows, that's its own arch note, not a global policy.
- **Real-time signals (SIGRTMIN..SIGRTMAX)** — not used by kriya.
