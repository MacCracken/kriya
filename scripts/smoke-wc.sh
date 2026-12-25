#!/bin/sh
# smoke-wc.sh — behavioural test for `kriya wc`.
#
# Compares output cell-by-cell against GNU `wc` for each shipped
# flag combination, plus edge cases (empty file, no trailing newline,
# UTF-8 multi-byte sequences, stdin, multi-file total, partial fail).

set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

PASS=0
FAIL=0

expect_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s:\nexpected: '%s'\ngot:      '%s'\n" "$1" "$2" "$3" >&2
    fi
}

expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

# --- fixture ---
printf "one two three\nfour five\nsix\n" > simple        # 3 lines 6 words 28 bytes
printf "alpha beta\ngamma\n"             > short          # 2 lines 3 words 17 bytes
printf ""                                > empty
printf "no newline"                      > nonl           # 1 partial line
printf "héllo wörld\n"                  > utf8           # 12 codepoints, 14 bytes

# --- default (-l -w -c) matches GNU ---
# ⚠ AUDITED AND DELIBERATELY LEFT AS A FULL-LINE COMPARISON. The 1.3.3 parity
# audit flagged these as encoding GNU's column PADDING, which POSIX does not
# specify. Checked: kriya reproduces GNU's padding exactly, including the
# multi-file case where the width is set by the `total` row. Comparing the whole
# line is the strongest parity assertion available here, and if a future GNU
# changes its padding that is something worth being told about rather than
# something to be insulated from.
expect_eq "default simple" "$(wc simple)"       "$($BIN wc simple)"
expect_eq "default short"  "$(wc short)"        "$($BIN wc short)"
expect_eq "default empty"  "$(wc empty)"        "$($BIN wc empty)"
expect_eq "default nonl"   "$(wc nonl)"         "$($BIN wc nonl)"

# --- individual flags ---
expect_eq "-l"             "$(wc -l simple)"    "$($BIN wc -l simple)"
expect_eq "-w"             "$(wc -w simple)"    "$($BIN wc -w simple)"
expect_eq "-c"             "$(wc -c simple)"    "$($BIN wc -c simple)"
# ⚠ The oracle MUST name a UTF-8 locale. GNU `wc -m` counts CHARACTERS only when the locale is
# multibyte; with LANG/LC_ALL unset it silently degrades to counting BYTES, so this line compared
# kriya's (correct) 12 against GNU's byte count of 14 and reported kriya as broken. kriya decodes
# UTF-8 unconditionally and has no locale to degrade to — the test was wrong, not the code.
# ⚠ Same oracle-capability guard as smoke-cut.sh. `wc -m` has counted
# characters for far longer than `cut -c` has, so this has never fired — but an
# unusable UTF-8 locale degrades it to a BYTE count with no diagnostic, and then
# this assertion blames kriya for the host. ⭐ kriya's own answer is asserted
# unconditionally below: POSIX defines it, so it holds with or without an oracle.
expect_eq "-m counts characters (POSIX)" "12 utf8" "$($BIN wc -m utf8)"
if [ "$(printf 'a\303\251\n' | LC_ALL=C.UTF-8 wc -m 2>/dev/null | tr -d ' ')" = "3" ]; then
    expect_eq "-m UTF-8 vs GNU" "$(LC_ALL=C.UTF-8 wc -m utf8)" "$($BIN wc -m utf8)"
else
    echo "note: this GNU wc -m counts bytes here — character comparison skipped"
fi
expect_eq "-c UTF-8"       "$(wc -c utf8)"      "$($BIN wc -c utf8)"
expect_eq "-L max-line"    "$(wc -L simple)"    "$($BIN wc -L simple)"

# --- combined flags ---
expect_eq "-l -w"          "$(wc -l -w simple)" "$($BIN wc -l -w simple)"
expect_eq "-l -c"          "$(wc -l -c simple)" "$($BIN wc -l -c simple)"
expect_eq "-c -L"          "$(wc -c -L simple)" "$($BIN wc -c -L simple)"

# --- multi-file with total ---
expect_eq "multi default"  "$(wc simple short)" "$($BIN wc simple short)"
expect_eq "multi -l"       "$(wc -l simple short)" "$($BIN wc -l simple short)"

# --- stdin (no operands) ---
expect_eq "stdin default" \
    "$(wc < simple)" \
    "$($BIN wc < simple)"
expect_eq "stdin -l" \
    "$(wc -l < simple)" \
    "$($BIN wc -l < simple)"

# --- large file (exercises multi-read loop) ---
dd if=/dev/zero bs=1024 count=200 2>/dev/null | tr '\0' 'a' > big.txt
echo "" >> big.txt   # 1 line
expect_eq "200KB" "$(wc big.txt)" "$($BIN wc big.txt)"

# --- many lines (sanity on lines+max-line-length) ---
seq 1 1000 > seq.txt
expect_eq "1000 lines"    "$(wc seq.txt)"        "$($BIN wc seq.txt)"
expect_eq "1000 max-line" "$(wc -L seq.txt)"     "$($BIN wc -L seq.txt)"

# --- partial failure: existing + missing ---
rc=0
out=$($BIN wc simple ghost 2>/dev/null) || rc=$?
expect_eq "partial-fail rc" "1" "$rc"
expect_eq "partial-fail stdout, the total included" "$(wc simple ghost 2>/dev/null || true)" "$out"

# --- no operands stdin error path: not applicable here (no error path
#     on empty stdin), but verify with a closed stdin.
expect_exit "no operands ok"    0 sh -c "$BIN wc < /dev/null"

# --- 1.9.5: against GNU, output and exit status ------------------------------
#
# kriya reads UTF-8 whatever the locale, so the oracle is given a UTF-8 one. ⚠ The fixtures below stay
# where every GNU release agrees: `difffuzz-wc.py` goes further, against a recent one.
same() {   # same <label> <wc args...>, standard input from `in`
    _l=$1; shift
    _grc=0; _g=$(LC_ALL=C.UTF-8 wc "$@" < in 2>/dev/null) || _grc=$?
    _krc=0; _k=$("$BIN" wc "$@" < in 2>/dev/null) || _krc=$?
    expect_eq "wc $_l" "$_grc $_g" "$_krc $_k"
}
cp simple in

# ⛔ `-` IS STANDARD INPUT; it was a file of that name. Twice reads it once.
same "-"                       -
same "-l -"                    -l -
same "FILE - FILE"             simple - short
same "- -"                     - -
printf 'x\n' > ./-
same "./- is a file"           ./-
rm -f ./-
expect_eq "wc - of what is left" "$( (head -c 5 >/dev/null; wc -) < in)" \
    "$( (head -c 5 >/dev/null; "$BIN" wc -) < in)"

# ⛔ A TOTAL FOR SEVERAL OPERANDS, however many could be read: `wc -l * | tail -1` was some file's
# own count when only one could.
same "one of two missing"      -l simple ghost
same "the first missing"       ghost simple
same "both missing"            ghost phantom
same "one missing, alone"      ghost
same "a directory"             "$WORK"
same "a directory and a file"  "$WORK" simple

# The column width comes from the sizes, and is 7 at least with an input that is not a regular file.
printf '%2000s\n' '' > wide
same "one count of several"    -l simple wide
same "two counts of one"       -lw wide
same "zero counts"             empty empty
same "-l of an empty file"     -l empty
expect_eq "from a pipe"        "$(cat simple | wc)"          "$(cat simple | "$BIN" wc)"
expect_eq "from a pipe, -l"    "$(cat simple | wc -l)"       "$(cat simple | "$BIN" wc -l)"
expect_eq "from a pipe, -lw"   "$(cat simple | wc -lw)"      "$(cat simple | "$BIN" wc -lw)"
expect_eq "a pipe and a file"  "$(cat simple | wc -l - simple)" "$(cat simple | "$BIN" wc -l - simple)"
printf 'a\tb\n' > tab
same "a count wider than that" -mL tab

# ⛔ THE ORDER IS lines, words, characters, bytes; the last two were the other way round.
same "-cm"                     -cm utf8
same "-mc and all"             -clmLw utf8

# A word is parted by POSIX's white space and nothing else: a control character is part of one.
printf 'a\037b c\n' > unit
same "a\\037b is one word"     -w unit
printf '\001\n \000 \n\177 x\n' > ctl
expect_eq "control characters are words" "4 ctl" "$("$BIN" wc -w ctl)"
printf 'a\vb\fc\rd\te f\ng' > white
same "every white space"       -w white

# ⛔ -L IS A WIDTH, not a number of characters: a tab goes to the next multiple of 8, and a carriage
# return and a form feed start the line again.
printf 'a\tb\n'                > w1
printf '12345678\t9\n1234567\t8\n' > w2
printf 'abc\rde\nabcdef\fgh\n' > w3
printf 'a\vb\001\177c\n'       > w4
printf 'one\ntwo and a half'   > w5
printf 'h\303\251llo \342\206\222\n' > w6
for _f in w1 w2 w3 w4 w5 w6; do
    same "-L $_f"              -L $_f
    same "-lL $_f"             -lL $_f
done
same "-L of several"           -L w1 w2 w3

# Eight bytes are looked at together, so every count has to be right at every offset in a word, and
# across the end of a read.
_i=0
while [ $_i -lt 9 ]; do
    { head -c $_i /dev/zero | tr '\0' x; printf '\n\v\n\n\013\012a b\t\303\251 \n\n'; } > off
    same "offset $_i"          -lwmcL off
    { head -c $((65530 + _i)) /dev/zero | tr '\0' x; printf '\n\v a\303\251\303\251 \n\nb'; } > cross
    same "a read's end + $_i"  -lwmcL cross
    { head -c $((65530 + _i)) /dev/zero | tr '\0' ' '; printf 'word word\n'; } > cross
    same "a word there + $_i"  -w cross
    _i=$((_i + 1))
done
# A word that begins a read, after each white space that can end the one before.
for _c in '\t' '\n' '\v' '\f' '\r' ' '; do
    { head -c 65535 /dev/zero | tr '\0' x; printf "${_c}word"; } > cross
    same "a read ends in '$_c'" -lwmcL cross
done
seq 1 100000 > many
same "600 KB of lines"         many
head -c 100000 /dev/zero | tr '\0' '\n' > allnl
same "nothing but newlines"    -lwm allnl

# The bytes of a regular file come from its size, less what standard input has had read already.
for _n in 0 1 65535 65536 65537 131072 200000; do
    head -c $_n /dev/zero > sized
    same "-c of $_n bytes"     -c sized
done
expect_eq "-c of what is left" "$( (head -c 5 >/dev/null; wc -c) < sized)" \
    "$( (head -c 5 >/dev/null; "$BIN" wc -c) < sized)"
if [ -r /proc/self/status ]; then
    n=$("$BIN" wc -c < /proc/self/status)
    expect_eq "-c of a /proc file" "yes" "$([ "$n" -gt 100 ] && echo yes || echo "no: $n")"
fi
truncate -s 1T huge 2>/dev/null || true
if [ -s huge ]; then
    expect_eq "-c does not read a terabyte" "1099511627776 huge" "$(timeout 10 "$BIN" wc -c huge)"
fi

# A name with a newline in it would read as another line of counts.
_nl=$(printf 'nl\nx')
printf 'x\n' > "$_nl"
same "a newline in the name"   "$_nl"
same "a space in the name"     "$WORK/simple" simple

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
