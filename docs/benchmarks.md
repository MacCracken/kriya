# kriya — Benchmarks

**Last sampled**: 2026-12-24 (v1.9.5), except where a section names another release
**Hardware**: x86_64, Linux
**Comparison baseline**: the host's GNU tools: coreutils 9.12, findutils 4.11, grep 3.12

This page **describes, it does not promise**. kriya's rule is "correctness over cleverness", and the numbers show
where that costs something. Every gap still open names its roadmap slot.

## Cold start

What it costs to start `./build/kriya true`: the kernel's `execve`, the ELF startup, `args_init()`, the first heap and the
dispatch on `argv[0]`.

| 3,000 starts of each, taken in turn | least | median |
|---|---:|---:|
| `kriya true`, 1.9.5 | **0.30 ms** | 1.35 ms |
| `kriya true`, 1.9.4 | 0.31 ms | 1.39 ms |
| GNU `true` | 0.55 ms | 2.02 ms |

⚠ The medians are those of a machine with three times as much work as it has cores. The least is what the start itself costs.

**v1.0 target**: under 2 ms. Met.

Rerun: `RUNS=500 sh scripts/bench-coldstart.sh`, which gives the mean. Figures before 0.9.0 (about 1.2 ms) included a `date` process in every
sample.

## CPU time against 1.9.4 and GNU

Milliseconds of CPU, user and system together, the least of five runs, `LC_ALL=C`, everything in memory. ⚠ The machine was
busy with other work. CPU time stands that much better than wall clock, but a difference of a tenth means nothing.

`F` is 100,000 lines of 42 bytes, `W` 60,000 lines of six short words, `B` 9 MB of short lines, `N` 100,000 lines of two numbers
and a word, `P` 200 words, `T` 100 directories of 100 files.

| Workload | 1.9.4 | 1.9.5 | GNU |
|---|---:|---:|---:|
| `wc -l B` | 57 | 7.8 | 2.6 |
| `wc B` | 59 | 15 | 24 |
| `wc -m B` | 57 | 5.7 | 1.0 |
| `wc -L B` | 53 | 37 | 24 |
| `grep fixture F` | 293 | 30 | 15 |
| `grep -c 00005 F` | 68 | 19 | 4.0 |
| `grep -c line.*005 F` | 127 | 118 | 14 |
| `grep -cE [0-9][0-9]5(,\|x) F` | 328 | 267 | 6.7 |
| `grep -cw 005 F` | 67 | 19 | 5.0 |
| `grep -o [a-c][a-c]* W` | 1703 | 421 | 84 |
| `grep -ow a[a-j]* W` | 732 | 498 | 41 |
| `grep -ci ABC W` | 62 | 23 | 5.1 |
| `grep -c -F -f P W` | 415 | 33 | 8.5 |
| `grep -C3 -c 0005 F` | 72 | 21 | 4.4 |
| `grep -rl x5 T` | 95 | 103 | 79 |
| `sort W` | 103 | 52 | 30 |
| `sort N` | 191 | 74 | 45 |
| `sort -n N` | 356 | 73 | 92 |
| `sort -k2,2g N` | 358 | 202 | 505 |
| `sort -k3,3 -k1,1n N` | 460 | 323 | 105 |
| `sort -u W` | 138 | 54 | 32 |
| `sort -h N` | 705 | 99 | 170 |
| `sort -V W` | 647 | 316 | 182 |
| `sort -R W` | 179 | 161 | 287 |
| `uniq F` | 310 | 26 | 17 |
| `uniq -c W` | 807 | 20 | 12 |
| `cut -c2-9 F` | 1245 | 19 | 6.1 |
| `cut -d' ' -f2,4 W` | 342 | 28 | 10 |
| `tr a-j A-J <F` | 36 | 12 | 8.7 |
| `tr -d a-c <F` | 32 | 25 | 10 |
| `tr -s a-z <F` | 38 | 24 | 43 |
| `head -n 90000 F` | 16 | 5.6 | 7.0 |
| `head -n -5 F` | 28 | 3.9 | 5.5 |
| `tail -n 100 B` | 6.2 | 0.5 | 0.7 |
| `tail -n 100 <B` | 5.9 | 0.5 | 0.8 |
| `nl -ba F` | 695 | 42 | 33 |
| `ls -l T/d00` | 2.5 | 1.1 | 3.0 |
| `ls -lR T` | 213 | 76 | 53 |
| `ls -R T` | 55 | 9.8 | 7.6 |
| `find T` | 53 | 7.4 | 8.3 |
| `find T -type f -size +0` | 54 | 28 | 27 |
| `find T -type f -exec true {} +` | 31 | 12 | 11 |
| `du T` | 29 | 27 | 27 |
| `seq 1000000` | 66 | 22 | 17 |
| `seq 0 0.01 3000` | 543 | 341 | 147 |
| `cp -R T T2` | 284 | 261 | 259 |
| `rm -rf T2` | 99 | 81 | 86 |
| `cp B B2` | 8.2 | 8.0 | 8.1 |
| `true` | 0.3 | 0.3 | 0.7 |

Rerun: `python3 scripts/bench-cpu.py -n 5 --markdown`, with `--old KRIYA` for the column of an earlier build.

What made the difference at 1.9.5:

- **One output buffer.** Standard output is held until it is full, or until something has to see it
  ([architecture 004](architecture/004-output-is-held-back-until-it-has-to-go.md)). `nl`, `cut -c`, `uniq` and `printf` made a
  system call for each piece of a line.
- **Eight bytes at a time.** `wc`, the line reader, `cut -c` and `tr` count and look for bytes a word at a time.
- **Asking only for what is shown.** `ls` and `find` ask the kernel about an entry when the output or a test needs it, not before.
- **`tail` from the end**, and `sort` with its keys read once.

## Where it loses

- **Regular expressions with no fixed text in them.** `grep` runs niyama's simulation of the automaton, which is linear in the line and
  never gives a wrong answer for speed, at several times the cost of GNU's DFA. Where a pattern holds a fixed string, kriya looks for that first.
  Roadmap 1.10.2.
- **`sort -V`** compares two versions afresh each time, as GNU does. Roadmap 1.10.8.
- **`seq` with fractions** counts in GNU's 80-bit floating point, done in integers
  ([ADR 0032](adr/0032-floats-are-the-x86-extended-format-computed-in-integers.md)). Roadmap 1.10.7.

A consumer that needs `grep`'s throughput on a hot path should use GNU `grep`.

## Memory

Peak resident memory, by GNU `time` in a container with GNU 9.4:

| What | 1.9.4 | 1.9.5 | GNU |
|---|---:|---:|---:|
| `true`: what a process costs | 2.5 MB | 2.7 MB | 1.8 MB |
| `sort N` | 12.5 MB | 12.7 MB | 11.2 MB |
| `ls -lR T` | 4.5 MB | 2.8 MB | 2.5 MB |
| `tail -n 100 <B` | 12.5 MB | 2.7 MB | 1.8 MB |
| `cut -c2` of one line of 100 MB | 2.5 MB | 2.7 MB | 1.8 MB |
| `grep -c some`, the same line | 2.5 MB, cut at 64 KiB | 223 MB | 168 MB |
| `rm -f` of 20,000 missing names | 13.1 MB | 3.2 MB | 7.4 MB |
| `realpath -m` of 20,000 names | 631 MB | 3.2 MB | 2.4 MB |

A reader that shows whole lines holds the longest one. `sort` keeps what it reads up to an eighth of memory, 512 MB at most, and
goes to disk after that (`-S`, [ADR 0033](adr/0033-sort-compares-keys-as-gnus-keycompare-in-the-c-locale.md)).

## Regular expressions (1.9.4)

A backreference search may take 100,000,000 steps before kriya gives up and says so. On one line of
1,000 to 10,000 characters that is 0.2 to 3.6 s, and at most 128 MB. `\(.\{20,\}\)\1` over 10,000 characters
is one that gives up; GNU takes 4.3 s over it.

niyama 1.2's search is linear in the line's length, where 1.1's was quadratic: `grep -c 'line.*005'` over `F` went from 2,262 ms
at 1.9.3 to 74.

## Exec and argument handling (1.7.0)

| What | kriya | GNU |
|---|---|---|
| `rm -f` of 20,000 missing names (the argument table) | 67 ms | 73 ms |
| `find` over 25,000 files, `-exec true {} +` | 48 ms | 20 ms |
| the same, `-exec true {} ;` (one process per file) | 12,472 ms | — |
| `xargs -n1 true` over 80,000 items: time / peak memory | 42.6 s / 18.4 MB | 52.8 s / 18.3 MB |
| `printf '%100000000d'` through a pipe | 84 ms | 98 ms |

## What this isn't

- **Not a microbenchmark.** What a helper costs inside the process is in `tests/kriya.bcyr`
  (`cyrius bench tests/kriya.bcyr`): one date string parsed in about 2 µs, one regular expression searched in half of one.
- **Not a gate.** A build does not fail when these numbers move. The cold start is the only target.
