#!/bin/sh
# smoke-tr.sh — behavioural test for `kriya tr`.
#
# Compares output cell-by-cell against GNU `tr` for every shipped
# mode + set-grammar feature: literal chars, ranges, backslash
# escapes (named + octal), POSIX character classes, complement,
# delete, squeeze, and the combined `-d -s` mode. `difffuzz-tr.py` draws
# the SETs this does not think of.

set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

PASS=0
FAIL=0

# Compare stdout between kriya and GNU for the same input.
# Args: name input "kriya_args" "gnu_args" [optional: pass quoted set strings]
compare() {
    name=$1
    input=$2
    args=$3
    mine=$(printf '%s' "$input" | eval "$BIN tr $args")
    gnu=$(printf '%s' "$input" | eval "tr $args")
    if [ "$mine" = "$gnu" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s:\nargs:     tr %s\ninput:    %s\nexpected: %s\ngot:      %s\n" "$name" "$args" "$input" "$gnu" "$mine" >&2
    fi
}

expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    if [ "$expected" = "$rc" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $name: expected $expected, got $rc" >&2
    fi
}

# --- translate, literal sets ---
compare "literal pair"      "hello"          "'h' 'H'"
compare "lowercase→upper"   "hello world"    "'a-z' 'A-Z'"
compare "uppercase→lower"   "HELLO World"    "'A-Z' 'a-z'"
compare "rot13"             "Hello, World!"  "'A-Za-z' 'N-ZA-Mn-za-m'"

# --- delete ---
compare "-d vowels"         "hello world"    "-d 'aeiou'"
compare "-d digits"         "abc123def456"   "-d '0-9'"
compare "-d space+tab"      "a b\tc"         "-d ' \t'"

# --- squeeze ---
compare "-s letters"        "heeellloooo"    "-s 'a-z'"
compare "-s space"          "a  b   c"       "-s ' '"
compare "-s all"            "aabbccdd"       "-s 'a-z'"

# --- complement ---
compare "-c -d non-alpha"   "abc 123 def!"   "-c -d '[:alpha:]'"
compare "-c -d non-digit"   "abc 123 def"    "-c -d '[:digit:]'"
compare "-c translate"      "abc 123"        "-c '[:alpha:]' ' '"

# --- POSIX character classes ---
compare "-d [:digit:]"      "abc123def"      "-d '[:digit:]'"
compare "-d [:space:]"      "a b\tc\nd"      "-d '[:space:]'"
compare "-d [:alpha:]"      "abc123"         "-d '[:alpha:]'"
compare "-d [:punct:]"      "hi!world,go."   "-d '[:punct:]'"
compare "[:lower:]→[:upper:]" "Hello"        "'[:lower:]' '[:upper:]'"
compare "-d [:alnum:]"      "ab1c2!#"        "-d '[:alnum:]'"
compare "-d [:cntrl:]"      "$(printf 'a\x01b\x02c')" "-d '[:cntrl:]'"
compare "-d [:xdigit:]"     "1ag2bz"         "-d '[:xdigit:]'"

# --- backslash escapes ---
compare "\\n→space"         "$(printf 'a\nb\nc')" "'\n' ' '"
compare "\\t→pipe"          "$(printf 'a\tb\tc')" "'\t' '|'"
compare "\\\\ literal"      "a\\b"           "'\\\\' '/'"

# --- octal escape ---
compare "octal \\011"       "$(printf 'a\tb')" "'\011' '_'"

# --- -d -s combined (flags before positionals) ---
compare "-d -s SET1 SET2"   "heeellloo  world" "-d -s 'aeiou' ' '"

# --- shorter SET2 padded (GNU behaviour) ---
compare "SET2 shorter pads" "abcdef"         "'a-f' 'X'"

# --- -t truncate ---
compare "-t shorter SET2"   "abcdef"         "-t 'a-f' 'XY'"

# --- errors ---
expect_exit "no args"        2 "$BIN" tr
expect_exit "translate needs 2"  2 sh -c "echo hi | '$BIN' tr 'a-z'"
expect_exit "-d takes one set" 2 sh -c "echo hi | '$BIN' tr -d 'a' 'b'"

# --- empty input ---
compare "empty input"       ""               "'a-z' 'A-Z'"

# --- ⭐ [=c=] equivalence classes and [c*N] repetition -------------------
#
# ⛔ `[=e=]` used to fall through to the LITERAL branch, so it was read as the
# set {'[', '=', 'e', ']'} — `tr '[=e=]' X` on `a[b=c]de` produced `aXbXcXdX`
# where GNU produces `a[b=c]dX`. ⚠ Invisible on any input without a bracket or
# equals sign in it, which is most input, so the fixture below deliberately
# contains both.
#
# ⚠ In the C and C.UTF-8 locales an equivalence class holds only the character
# itself — measured: `tr '[=e=]' x` leaves é and è untouched.
# ⚠ This script's `compare` helper builds its command with `eval`, which cannot
# carry a set containing `[`, `*` or `=` safely. These pass argv directly and
# diff the bytes, so a set is never re-parsed by a shell.
eq_bytes() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s:\nexpected: %s\ngot:      %s\n" "$1" "$2" "$3" >&2
    fi
}
tr_same() {
    label=$1; inp=$2; shift 2
    g=$(printf '%s' "$inp" | tr "$@" 2>&1 | od -An -c) || true
    k=$(printf '%s' "$inp" | "$BIN" tr "$@" 2>&1 | od -An -c) || true
    eq_bytes "set-syntax: $label" "$g" "$k"
}
tr_same "[=e=] with brackets in input" 'a[b=c]de' '[=e=]' X
tr_same "[=e=] plain"                  'eee'      '[=e=]' X
tr_same "[=e=] leaves é and è"         'eéè'      '[=e=]' X
tr_same "[x*3] explicit count"         'abc'        abc '[x*3]'
tr_same "[x*] pads to SET1 length"     'abc'        abc '[x*]'
tr_same "[x*2] shorter than SET1"      'abc'        abc '[x*2]'
tr_same "[a*3] under -d"               'aaabbb'   -d '[a*3]'
tr_same "classes still work"           'abc'      '[:lower:]' '[:upper:]'
tr_same "ranges still work"            'abc'      a-c x-z
tr_same "a literal bracket set"        'a[b]c'    '[]' X

# ⛔ A LEADING ZERO IS OCTAL, as in GNU: `[x*010]` is eight, not ten.
tr_same "[x*010] is octal (8)"         'abcdefghij' abcdefghij '[x*010]'

# ⛔ `[c*]` is refused in SET1 — GNU: "the [c*] repeat construct may not appear
# in string1". ⚠ kriya exits 2 (ADR 0008 usage error) where GNU exits 1; that
# policy is pre-existing, `tr abc` with a missing SET2 already differs the same
# way, so only the REFUSAL is compared here, not the status.
rc=0; printf 'aaa' | "$BIN" tr -s '[a*]' >/dev/null 2>&1 || rc=$?
eq_bytes "set-syntax: [c*] refused in SET1" "2" "$rc"
grc=0; printf 'aaa' | tr -s '[a*]' >/dev/null 2>&1 || grc=$?
if [ "$grc" -ne 0 ]; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL set-syntax: GNU should also refuse [c*] in SET1" >&2
fi

# --- how a SET is read, and what is refused (1.9.5) ---------------------------
#
# Output and refusal against GNU, over every byte value. ⚠ kriya refuses with 2 where GNU has 1
# (ADR 0008), and a refusal writes nothing.
ALL=$(mktemp)
trap 'rm -f "$ALL"' EXIT
awk 'BEGIN { for (i = 0; i < 256; i++) printf "%c", i }' </dev/null >"$ALL"
printf 'aabbccxxyyzz  AABB0011--[[]]\n\n::==**\\\\' >>"$ALL"
gnu_same() {
    label=$1; shift
    grc=0; g=$(LC_ALL=C timeout 20 tr "$@" <"$ALL" 2>/dev/null | od -An -c; exit 0)
    LC_ALL=C timeout 20 tr "$@" <"$ALL" >/dev/null 2>&1 || grc=$?
    krc=0; k=$(timeout 20 "$BIN" tr "$@" <"$ALL" 2>/dev/null | od -An -c; exit 0)
    timeout 20 "$BIN" tr "$@" <"$ALL" >/dev/null 2>&1 || krc=$?
    if [ "$grc" -ne 0 ]; then grc=2; fi
    eq_bytes "tr $label" "$grc $g" "$krc $k"
}

# ⛔ A SET WAS WRITTEN OUT INTO 1,024 BYTES WITH NO BOUND, and one longer than that wrote past the
# end of it: a crash, or a wrong table.
AZ100=$(awk 'BEGIN { for (i = 0; i < 100; i++) printf "a-z" }' </dev/null)
A3000=$(awk 'BEGIN { for (i = 0; i < 3000; i++) printf "a" }' </dev/null)
gnu_same "a hundred ranges"             "$AZ100" "$AZ100"
gnu_same "a hundred ranges, one byte"   "$AZ100" X
gnu_same "3,000 bytes"                  "$A3000" "${A3000}b"
gnu_same "3,000 bytes, then one"        "${A3000}b" "${A3000}X"
gnu_same "[a*1100]b"                    '[a*1100]b' '[x*1100]y'
gnu_same "[a*300]b under -d"            -d '[a*300]b'
gnu_same "counts pair by position"      '[a*300]b' '[x*300]y'
gnu_same "counts, one short"            '[a*300]b' '[x*299]yz'
gnu_same "x*2000 after a byte"          ab 'y[x*2000]'
gnu_same "a control byte repeated"      ab '[\001*1300]'
gnu_same "a*1500 after two"             -s abc 'xy[a*1500]'
# GNU counts a repeat out one by one where kriya does not, so these two are checked by value.
eq_bytes "tr [x*500000000]" "xxxx" "$(printf 'abcd' | timeout 5 "$BIN" tr abcd '[x*500000000]')"
eq_bytes "tr a huge count in both SETs" "zxy" \
    "$(printf 'abc' | timeout 5 "$BIN" tr 'a[b*9000000000000000000]c' 'z[x*9000000000000000000]y')"
eq_bytes "tr a count past 2^63" "xxx" "$(printf 'abc' | timeout 5 "$BIN" tr abc '[x*9223372036854775808]')"

# ⛔ ESCAPES ARE READ BEFORE THE CONSTRUCTS. `[\n*]`, POSIX's own example, was four bytes.
gnu_same "POSIX's word list"            -cs '[:alpha:]' '[\n*]'
gnu_same "[\\n*2]x"                     abc '[\n*2]x'
gnu_same "[\\012*]"                     abc '[\012*]'
gnu_same "[=\\n=]"                      '[=\n=]' X
gnu_same "[\\]*2]"                      abc '[\]*2]y'
gnu_same "[=]=]"                        '[=]=]' X
gnu_same "a range between escapes"      '\101-\103' x
gnu_same "\\0-\\10"                     '\0-\10' x
gnu_same "\\400 is two bytes"           '\400' xy
gnu_same "a backslash at the end"       'ab\' xyz
# An escaped byte is only itself.
gnu_same "a\\-c is three bytes"         'a\-c' xyz
gnu_same "\\[a*]"                       '\[a*]' vwxyz
gnu_same "[a\\*3]"                      '[a\*3]' vwxyz
gnu_same "[\\:alpha:]"                  '[\:alpha:]' X
gnu_same "[:alpha\\:]"                  '[:alpha\:]' X

# ⛔ WHAT NAMES NOTHING IS REFUSED: `[:foo:]` was the bytes it is written with.
gnu_same "[:foo:]"                      -d '[:foo:]'
gnu_same "[::]"                         -d '[::]'
gnu_same "[==]"                         -d '[==]'
gnu_same "[=ab=]"                       -d '[=ab=]'
gnu_same "[:*3] is a repeat"            -d '[:*3]'
gnu_same "[=*2] is a repeat"            -d '[=*2]'
gnu_same "[:*] in SET2"                 abc '[:*]'
gnu_same "[:*3][:digit:]"               -d '[:*3][:digit:]'
gnu_same "[:alpha, not closed"          -d '[:alpha'
gnu_same "[:"                           -d '[:'
gnu_same "[*]"                          -d '[*]'
gnu_same "[x-"                          -d '[x-'
gnu_same "[a-c]"                        '[a-c]' vwxyz
gnu_same "z-a runs backwards"           z-a x
gnu_same "\\102-\\101 runs backwards"   '\102-\101' x
gnu_same "z\\-a does not"               'z\-a' xyz
gnu_same "a-a"                          a-a x
gnu_same "a-"                           a- xy
gnu_same "[x*089]"                      abc '[x*089]'
gnu_same "[x*b]"                        abc '[x*b]'
gnu_same "[x*-1]"                       abc '[x*-1]'
gnu_same "[x* 2]y"                      abc '[x* 2]y'
gnu_same "[x*18446744073709551617]"     abc '[x*18446744073709551617]'
gnu_same "[x*0] is [x*]"                abc '[x*0]y'
gnu_same "[x*3, not closed"             abcdef '[x*3'
gnu_same "[x*, not closed"              abcdef '[x*'

# `[c*]` takes what SET1 has left over once the rest of SET2 is counted.
gnu_same "[x*]y"                        abc '[x*]y'
gnu_same "y[x*]z"                       a-j 'y[x*]z'
gnu_same "[x*]yz, SET1 shorter"         a '[x*]yz'
gnu_same "-c and [x*]y"                 -c abc '[x*]y'
gnu_same "two of them"                  abc '[x*][y*]'
gnu_same "in SET1"                      '[x*]' abc
gnu_same "under -d -s"                  -ds abc '[x*]'
gnu_same "[z*] of nothing left, -s"     -s ab 'xy[z*]'

# The pairs GNU refuses, and only when it translates.
gnu_same "an empty SET2"                abc ''
gnu_same "an empty SET2 under -t"       -t abc ''
gnu_same "both empty"                   '' ''
gnu_same "[=x=] in SET2"                abc '[=x=]'
gnu_same "[=x=] in SET2 under -d -s"    -ds abc '[=x=]'
gnu_same "[:digit:] in SET2"            abc '[:digit:]'
gnu_same "[:digit:] under -d -s"        -ds abc '[:digit:]'
gnu_same "a class opposite no class"    a-z '[:upper:]'
gnu_same "a class one byte out"         'a[:lower:]' '[:upper:]b'
gnu_same "SET2 ends in a class"         '[:lower:]0-9' '[:upper:]'
gnu_same "the same under -t"            -t '[:lower:]0-9' '[:upper:]'
gnu_same "two classes and a tail"       '[:lower:][:upper:]0-9' '[:upper:][:lower:]x'
gnu_same "a class opposite itself"      'c[:lower:]' '~[:lower:]'
gnu_same "...and its own first byte"    'a[:lower:]' '~[:lower:]'
gnu_same "upper opposite itself"        '[:upper:]A' '[:upper:]x'
gnu_same "-c of a class to two bytes"   -c '[:alpha:]' xy
gnu_same "-c of a class to one"         -c '[:alpha:]' 'x[x*]'
gnu_same "-c of a class to too many"    -c '[:alpha:]' '[x*300]'
gnu_same "-ct of a class"               -ct '[:alpha:]' x
gnu_same "-c to a class"                -c a-c '[:upper:]x'

# -C is POSIX's other letter for the complement.
gnu_same "-Cd"                          -Cd a-z
gnu_same "-C SET1 SET2"                 -C a-z X
gnu_same "-Cs"                          -Cs a-z
gnu_same "-c -C"                        -c -C -d a-z

# Options end at SET1.
gnu_same "'_ ' '--'"                    '_ ' '--'
gnu_same "a -d is two SETs"             ab -d
gnu_same "a b -d is three"              a b -d
gnu_same "-- before a SET"              -- -a xy

# ⛔ A FAILED WRITE ENDS THE RUN: it was called a failure of "(stdin)".
# ⚠ Where SIGPIPE is ignored, as on a GitHub runner, `yes` says "Broken pipe" itself.
if [ -w /dev/full ]; then
    rc=0; err=$(timeout 10 sh -c 'yes 2>/dev/null | "$1" tr y n >/dev/full' sh "$BIN" 2>&1) || rc=$?
    eq_bytes "tr to a full disk" "1 kriya tr: write error: no space left on device" "$rc $err"
fi
rc=0; err=$("$BIN" tr a b <"$ROOT" 2>&1) || rc=$?
eq_bytes "tr reading a directory" "1 kriya tr: '(stdin)': is a directory" "$rc $err"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
