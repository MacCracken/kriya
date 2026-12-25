# 0037 — `cut`, `nl` and `tail` keep POSIX's rule where GNU leaves it

**Status**: Accepted
**Date**: 2026-12-24

## Context

The 1.9.5 audit compared the three over random options and input. Five answers differ from GNU 9.12's and are not
mistakes of kriya's. Four were only comments in the source, and the fourth one line in the CHANGELOG of 1.6.15.

## Decision

1. **`cut -f` passes on a line without a delimiter whatever the list leaves**, `--complement` of every field included.
   POSIX: *"Lines with no field delimiters shall be passed through intact, unless -s is specified."* GNU did the same up
   to 9.7 at least. 9.12 prints an empty line for each, and none under `-s`.
2. **`cut -b -n` prints a character when its last byte is selected.** POSIX moves the start of each element down to the
   first byte of its character, and its end to the last byte of a whole one, so `-n -b1,3` of `€` is `€`: the 3 becomes
   1-3. GNU 9.12 in a UTF-8 locale prints nothing.
3. **`nl -d` with one character makes `:` the second**, after an earlier `-d ab` too. POSIX: *"If only one character is
   entered, the second character shall remain the default character ':'."* GNU keeps the `b`.
4. **`tail` refuses a negative zero**, `-n --0` and `-c ' -0MiB'`. GNU's `tail` takes it, and its `head` does not.
5. **`nl -d ''` finds no section delimiter**, so an empty line is text like any other. GNU did the same up to 9.7 at least.
   9.12 takes an empty line for the delimiter of a header, and numbers nothing in one.

Beside them, one that is not about POSIX: **`printf '\u00e9'` writes UTF-8 whatever the locale.** GNU writes the
locale's encoding, and in the C locale the text `\u00E9` back. `cut -c` and `wc -m` read UTF-8 without asking the
locale already, and what a script writes should not depend on whether `LANG` reached it. **And a `.` in `nl -b pBRE` matches a
NUL**, as in `grep`, where GNU's `nl` leaves a line of nothing but NULs without a number.

## Consequences

- `smoke-cut.sh`, `smoke-nl.sh`, `smoke-head-tail.sh` and `smoke-printf.sh` pin all of them. `difffuzz-head-tail.py` counts
  the fourth under its own name, `difffuzz-cut.py` does not draw its two, and `difffuzz-printf.py` runs GNU in C.UTF-8
  where a `\u` is in play. All three fail on any other difference.
- A script written for GNU 9.12's `cut --complement` of every field gets the lines without a delimiter, as from every
  earlier GNU. `-s` drops them in both.
