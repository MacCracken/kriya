# kriya — Benchmarks

**Last sampled**: 2026-09-23 (v1.7.0); cold start and regex 2026-12-24 (v1.9.4)
**Hardware**: x86_64, Linux
**Comparison baseline**: the host's GNU tools — coreutils 9.11, findutils 4.11, grep 3.12

This document is **descriptive, not promissory**. kriya's bias is "correctness over cleverness"; the
numbers show where that trade-off is visible and where it is not. Every open gap has a roadmap slot,
named below.

## Cold start

End-to-end process spawn cost for `./build/kriya true`: ELF startup, `args_init()`, the heap bootstrap, the kernel's `execve`, and dispatch through the
`argv[0]` match.

| What | Time |
|---|---|
| `kriya true`, per spawn (100 runs, batch-timed) | **0.549 ms** |
| `kriya --list`, all 38 utilities as JSON | 1.335 ms |

Since 1.9.4 the stdlib takes argv from the initial stack instead of reading `/proc/self/cmdline`. On a busier
box than the table's, two runs each of 500 spawns: 1.9.3 took 0.781 and 0.699 ms, 1.9.4 took **0.594 and
0.592 ms**.

**v1.0 target**: under 2 ms. **Status**: met, with about 70% of the budget to spare.

⚠ **Earlier figures (about 1.2 ms, v0.2.0 to v0.8.0) measured something else.** They timed each run
between two `date` calls, so every sample included a whole `date` process — measured at about
0.57 ms. `scripts/bench-coldstart.sh` now times a batch of runs and subtracts the loop's own cost;
its header records the mistake.

Rerun: `RUNS=100 sh scripts/bench-coldstart.sh`.

## Throughput against GNU (v1.7.0)

Best of three, wall clock. Corpus: 65,536 lines of 16-byte text scaled to 1, 10 and 100 MiB, and a
10,000-entry tree (100 directories × 100 files).

| Utility | Workload | kriya | GNU | Ratio | Roadmap |
|---|---|---|---|---|---|
| `wc -l` | 100 MiB | 0.391 s | 0.014 s | 27.9× slower | — |
| `wc -c` | 100 MiB | 0.397 s | 0.002 s | 198× slower | 1.10.0 |
| `wc -w` | 100 MiB | 0.397 s | 0.099 s | 4.0× slower | — |
| `grep` literal | 10 MiB | 0.091 s | 0.002 s | 45.5× slower | 1.10.2 |
| `grep` regex | 10 MiB | 3.051 s (fixed at 1.9.4, below) | 0.002 s | 1,526× slower | — |
| `grep -F` | 10 MiB | 0.089 s | 0.002 s | 44.5× slower | 1.10.2 |
| `grep -A 3` / `-B 3` / `-C 3` | 10 MiB | 0.091–0.112 s | 0.002 s | 46–56× slower | 1.10.2 |
| `sort` | 1 MiB | 0.095 s | 0.007 s | 13.6× slower | — |
| `find` | 10K tree | 0.029 s | 0.006 s | 4.8× slower | 1.10.4 |
| `cp` | 10 MiB file | 0.002 s | 0.008 s | 4× **faster** | 1.10.3 |
| `head -n 100` | 10 MiB | 0.002 s | 0.002 s | equal | — |
| `tail -n 100` | 10 MiB | 0.020 s | 0.002 s | 10× slower | 1.10.1 |

⚠ The Roadmap column was renumbered after 1.8.1, when the performance arc moved from 1.9.x to
1.10.x; the slots are the same ones.

## Floating point (1.9.0)

GNU's `long double` emulated in integers (ADR 0032), against GNU 9.12 on the same box:

| What | kriya | GNU |
|---|---|---|
| `printf '%.2f\n'` over 100,000 arguments | 302 ms | 125 ms |
| `printf '%s\n'` over the same, for the per-call cost | 187 ms | — |
| `printf '%f\n' 1e4932` (4,933 digits) | 3 ms | 5 ms |
| `printf '%.10000000f\n' 1` | 17 ms | 132 ms |
| `seq 0 0.001 1000` (a million values) | 1.15 s | 0.19 s |
| `seq 1000000` (integers, `seq_fast`'s case) | 40 ms | 9 ms |

The `seq` float path is roadmap 1.10.7.

## Sort (1.9.1)

GNU's key model ported (ADR 0033), against 1.9.0 and GNU 9.12 on the same box, best of five.
100,000 lines per fixture unless named; `LC_ALL=C` on both sides.

| What | kriya 1.9.1 | kriya 1.9.0 | GNU |
|---|---|---|---|
| `sort`, the 1 MiB corpus above (already sorted) | 27 ms | 95 ms | 6 ms |
| `sort`, words and numbers | 68 ms | 158 ms | 21 ms |
| `sort -k2,2n -k1,1` | 232 ms | (one key only) | 41 ms |
| `sort -n`, signed decimals | 256 ms | 325 ms | 37 ms |
| `sort -f` | 88 ms | 206 ms | 26 ms |
| `sort -u`, many duplicates | 59 ms | 85 ms | 17 ms |
| `sort -g` | 145 ms | refused | 202 ms |
| `sort -h` | 288 ms | refused | 56 ms |
| `sort -V`, package names | 618 ms | refused | 86 ms |
| `sort -M` | 145 ms | refused | 53 ms |
| `sort -R --random-source=FILE` | 193 ms | refused | 297 ms |

- ⭐ Most of the gain over 1.9.0 is the output: it wrote each line and its newline in two system
  calls, and 1.9.1 buffers 64 KiB.
- `-g` and `-R` are faster than GNU's because kriya reads the first key's value, or takes its
  digest, once per line; GNU does both again in every comparison.
- `-n`, `-h` and `-V` read the key again in every comparison, as GNU does, at five to seven times
  GNU's cost: roadmap 1.10.8.

### Past memory (1.9.2)

4,000,000 lines of 4 to 16 letters (44 MB); best of two, wall clock, and peak memory:

| What | kriya 1.9.2 | GNU 9.12 |
|---|---|---|
| `sort`, in memory | 8.79 s, 261 MB | 0.63 s, 535 MB (threads) |
| `sort -S 10M -T .`, through temporary runs | 5.97 s, 33 MB | 1.39 s, 12 MB |
| `sort -S 1M -T .` | 5.00 s, 19 MB | — |
| kriya 1.9.1, which held it all | 8.71 s, 261 MB | — |

- ⭐ The runs are FASTER than one in-memory sort: a 1 MiB buffer's merge sort works in cache, and
  merging the runs is linear. The in-memory path is the one to fix (roadmap 1.10.8).
- `-S` bounds kriya's memory to within a few MB of it; the rest is sixteen 64 KiB run readers.

## Date strings (1.9.3)

GNU's `parse_datetime` ported (ADR 0035). Per process, best of three batches of 2,000 runs, against
GNU 9.12 on the same box, `TZ=UTC LC_ALL=C`:

| What | kriya | GNU |
|---|---|---|
| `date +%s` (no `-d`) | 0.541 ms | 0.715 ms |
| `date -d now +%s` | 0.544 ms | 0.723 ms |
| `date -d '2024-01-15 10:30:45 +0530' +%s` | 0.544 ms | 0.723 ms |
| `date -d 'next friday 2 hours ago' +%s` | 0.562 ms | 0.728 ms |

In process (`cyrius bench tests/kriya.bcyr`), one parse takes **5.35 µs** for the ISO stamp
`2024-01-15T10:30:45.123456789+05:30` and **14.7 µs** for `next friday 2 hours ago`. Each word is
looked up in GNU's tables in order, linearly, as GNU's `lookup_word` does. At one parse per process
that is under 3% of the run. Nothing reads date strings in bulk yet: `date -f FILE` is roadmap
1.9.5.

## Regular expressions (1.9.4)

niyama 1.2's search is linear in the line's length, where 1.1's was quadratic. Wall clock, best of three
(1.9.3 once), `LC_ALL=C`, GNU grep 3.12 on the same box, with other work running. `F` is 100,000 lines of
42 bytes, `W` 30,000 lines of six words, `A` one line of 4,000 `a`s:

| What | kriya 1.9.3 | kriya 1.9.4 | GNU |
|---|---|---|---|
| `grep -c 'line.*005' F` | 2,262 ms | 74 ms | 11.5 ms |
| `grep -cE 'line.*005' F` | 2,512 ms | 72 ms | 11.4 ms |
| `grep -c '[0-9][0-9]5 of' F` | 1,413 ms | 52 ms | 7.1 ms |
| `grep -cx 'fixture line 0.*5 of .*' F` | 2,222 ms | 122 ms | 18.5 ms |
| `grep -c 'a.*b' A` | 2,529 ms | 1 ms | 1.0 ms |
| `grep -o '[a-c][a-c]*' W` | 867 ms | 419 ms | 46.4 ms |
| `grep -ow 'a[a-j]*' W` | 774 ms | 298 ms | 12.7 ms |
| `grep -cwE 'ab\|cd' W` | 379 ms | 138 ms | 4.2 ms |
| `grep -c '\(.\)\1' W` | refused | 49 ms | 45.4 ms |
| `grep -c fixture F` (a literal, no engine) | 63 ms | 44 ms | 7.2 ms |
| `nl -b 'pline.*005' F` | 2,558 ms | 340 ms | — |
| `find /usr/share -regextype posix-basic -regex '.*a.*b.*c'` | 39.9 s | 0.6 s | 0.27 s |

What is left is a constant factor, roadmap 1.10.2.

A backreference search may take 100,000,000 steps before kriya gives up and says so. On one line of
1,000 to 10,000 characters that is 0.2 to 3.6 s, and at most 128 MB. `\(.\{20,\}\)\1` over 10,000 characters
is one that gives up; GNU takes 4.3 s over it.

## Exec and argument handling

Measured at 1.6.17 and 1.7.0, against GNU on the same box:

| What | kriya | GNU |
|---|---|---|
| `rm -f` of 20,000 missing names (the argument table) | 67 ms | 73 ms |
| `find` over 25,000 files, `-exec true {} +` | 48 ms | 20 ms |
| the same, `-exec true {} ;` (one process per file) | 12,472 ms | — |
| `xargs -n1 true` over 80,000 items: time / peak memory | 42.6 s / 18.4 MB | 52.8 s / 18.3 MB |
| `printf '%100000000d'` through a pipe | 84 ms | 98 ms |

## Where kriya wins, where it loses, and why

**Close to GNU or better:**
- `cp` — a straight read/write loop with 64 KiB buffers; the kernel's copy offload would only matter
  on larger files.
- `head -n N` — both stop at the Nth line.
- process-heavy work — spawning, batching and argument handling now track GNU closely.

**Measurably slower:**
- `wc -c` (198×) — GNU answers a regular file from `stat`; kriya reads every byte (roadmap 1.10.0).
- `grep` — literal, `-F` and context searches take kriya's own byte scanner; regular expressions go
  through niyama's Pike VM, linear-time since 1.9.4 but without GNU's DFA and Boyer-Moore: 6 to 7 times
  GNU when lines are only selected, 9 to 33 times under `-o` and `-w` (roadmap 1.10.2).
- `tail -n N` (10×) — kriya reads the input forward, where GNU seeks from the end (roadmap 1.10.1).
- `sort` (13.6× at 1.7.0, 4.6× at 1.9.1 after buffering its output) and `find` (4.8×) — per-record
  overhead in kriya's comparison and predicate code.
- Line-at-a-time output — `nl`, `printf` and `stat` write each piece in its own system call:
  `nl` over 500,000 lines takes 776 ms against GNU's 42 ms (roadmap 1.10.5).

**Why the design favours correctness:** `grep` uses niyama because regex correctness on adversarial
input matters more than literal-scan speed, and the alternative is a second, hand-written engine —
more code, more attack surface, and a path that diverges from the niyama other Cyrius consumers use.
A consumer that needs `grep` throughput on a hot path today should use GNU `grep`; kriya targets the
correctness-and-policy lane: no `-P` regex denial of service, no symlink-follow surprises,
deterministic exit codes.

## Reproducing

```sh
cyrius build src/main.cyr build/kriya
RUNS=100 sh scripts/bench-coldstart.sh
sh scripts/bench-throughput.sh
```

The throughput script builds its corpus deterministically in a temporary directory; results repeat
within about 5% from run to run, the variance coming from page-cache warmth and scheduler noise.

## What this isn't

- **Not a microbenchmark.** Steady-state, in-process costs live in `tests/kriya.bcyr`
  (`cyrius bench tests/kriya.bcyr`), without process spawn or I/O; they help when optimising one
  helper.
- **Not a regression gate.** Builds do not fail when these numbers move within reason. The cold-start
  target is the only hard gate.
- **Not marketing.** kriya is slower than GNU at hot loops over big inputs, and this page says so,
  so that consumers can choose.
