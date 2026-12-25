# 0036 — One formatter: GNU's `strftime`, ported, in UTC

**Status**: Accepted
**Date**: 2026-12-24

## Context

Until 1.9.5 kriya wrote dates in three places, each with a renderer of its own:
- `date` knew a set of bare specifiers. A flag, a width, `E`/`O` or a colon was refused, exit 1, and
  so were `%C %k %l %U %W %V %G %g`.
- `ls -l` had its four styles written out by hand. `--time-style=+FORMAT` was refused, and
  `TIME_STYLE` was not read.
- `stat` wrote four digits of the year, so a file dated 10000-01-01 was printed as `0000-01-01`.

GNU has one: gnulib's `nstrftime`, which `date`, `ls`, `stat` and `du --time` all call. Its flags are
`_ - 0 ^ # +`, then a width, then `E` or `O`, then colons for `%z`. Many of its answers are not what
the manual page suggests:
- `%+4Y` puts a sign only on a year past 9999, and `%+5Y` puts one on every year.
- `%#Z` is lower case and `%#a` upper case.
- `%3N` truncates rather than rounds, and `%-N` keeps its trailing zeros.
- A directive GNU does not know is written back as typed, padded to its width.

GNU 9.12 changed two of them. `O` is no longer passed to the C library, so `%-Od` is `3` (it was
`03`) and `%Oq` a number (it was text). `%D` no longer hands `_` and `-` to its year (`%_D` was
`02/03/ 1`).

## Decision

**kriya formats a time with gnulib's `__strftime_internal`, as coreutils 9.12 builds it, ported rule
for rule into `src/lib/strftime.cyr`, in the C locale and in UTC.** `date`, `ls -l` and `stat` all
use it, and no utility writes a date any other way.

What rides on it, all at 1.9.5:
- `date +FORMAT` takes every GNU conversion, flag, width and modifier.
- `date -I[FMT]`, `-R` and `--rfc-3339=FMT` are fixed formats of it, as in GNU.
- `date -f FILE` formats one `-d` string a line ([ADR 0035](0035-date-strings-are-gnus-parse-datetime-ported-in-utc.md)),
  and `date -r FILE` a file's modification time.
- `ls --time-style=+FORMAT`, with GNU's two-line form for older and recent files.
- `$TIME_STYLE`, which changes nothing without `-l` and so passes
  [ADR 0017](0017-environment-variables-configure-features-the-caller-turned-on.md)'s test.

Four choices differ from some GNU, and the smoke tests assert each:

- **The zone is UTC** ([ADR 0007](0007-date-utc-only-at-v0-7-0.md)): `%z` is `+0000` and `%Z` is `UTC`.
  Under `TZ=UTC`, which every test sets, the two agree.
- **9.12's answers are given on every host.** On a system whose GNU is older, `%-Od`, `%Oq`, `%OY`
  and `%_D` differ from the local `date`.
- **The words of `-I`, `--rfc-3339` and `--time-style` are spelled in full**
  ([ADR 0002](0002-option-parsing-humans-and-agents.md), rule 1). GNU takes any unambiguous prefix.
  `h`, `m` and `s` are words of their own for `-I`, and `s` for `--rfc-3339`, because `date -Is` is
  how scripts write it.
- **A bad style or format word exits 2**, kriya's usage error
  ([ADR 0008](0008-posix-exit-code-policy.md)). GNU's `date` exits 1.

## Consequences

- **Positive**
  - A date reads the same in all three utilities, and a fix to one is a fix to all.
  - `scripts/difffuzz-strftime.py` compares random directives, at random times, with the local GNU
    `date`. It knows the two 9.12 changes by name and counts them apart.
  - Every directive `date` refused before 1.9.5 is now rendered, so no script written for GNU's
    `date` stops at a format kriya does not know.
- **Negative**
  - About 520 lines of formatter, where a table of the common specifiers would be about 100.
  - An unknown directive is echoed at exit 0, as in GNU. Until 1.9.5 kriya refused it. The port
    follows GNU here because the set of known ones is now GNU's own.
- **Neutral**
  - Local time (roadmap 1.9.7) plugs in at the zone's offset and its name.

## Alternatives considered

- **Extend `date`'s own renderer and leave the other two.** Rejected: `stat`'s four-digit year came
  from exactly that arrangement.
- **chrono's formatter from the Cyrius stdlib.** It has no flags, widths or modifiers, and its
  unknown-directive rule is not GNU's.
- **glibc's `strftime` rather than gnulib's.** It has no `%N` and no `%:z`, and GNU's `date` does not
  use it.
