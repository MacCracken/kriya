#!/bin/sh
# smoke-cut.sh — behavioural test for `kriya cut`.
#
# Compares output cell-by-cell against GNU `cut` for every shipped
# mode (-b/-c/-f) + LIST grammar form (N, N-, -M, N-M, N,M, mixed).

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
        printf "FAIL %s:\nexpected: %s\ngot:      %s\n" "$1" "$2" "$3" >&2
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

# Compare $BIN cut against GNU cut for the same args+input.
compare() {
    name=$1
    input=$2
    args=$3
    mine=$(printf '%s' "$input" | eval "$BIN cut $args")
    gnu=$(printf '%s' "$input" | eval "cut $args")
    expect_eq "$name" "$gnu" "$mine"
}

# --- fixtures ---
printf "a,b,c,d,e\nf,g,h,i,j\nk,l,m,n,o\n" > csv
printf "abcdef\nghijkl\n123456\n"           > raw
printf "a:b:c\nnocolon\nd:e:f\n"            > mixed
printf "field1\tfield2\tfield3\n"           > tabs

# --- -f field mode ---
compare "-f 1 -d ,"           "$(cat csv)"   "-f 1 -d ','"
compare "-f 2 -d ,"           "$(cat csv)"   "-f 2 -d ','"
compare "-f 1,3 -d ,"         "$(cat csv)"   "-f 1,3 -d ','"
compare "-f 1-3 -d ,"         "$(cat csv)"   "-f 1-3 -d ','"
compare "-f 3- -d ,"          "$(cat csv)"   "-f 3- -d ','"
compare "-f -3 -d ,"          "$(cat csv)"   "-f -3 -d ','"
compare "-f 1,3,5 -d ,"       "$(cat csv)"   "-f 1,3,5 -d ','"
compare "-f 2-4 -d ,"         "$(cat csv)"   "-f 2-4 -d ','"
compare "-f 99 -d ,"          "$(cat csv)"   "-f 99 -d ','"

# --- default TAB delimiter ---
compare "-f 2 default delim"  "$(cat tabs)"  "-f 2"

# --- -s only-delimited ---
compare "-f 1 -s with no-delim line" "$(cat mixed)" "-f 1 -d ':' -s"
compare "-f 1 default (no -s)"       "$(cat mixed)" "-f 1 -d ':'"

# --- -b byte mode ---
compare "-b 1 raw"            "$(cat raw)"   "-b 1"
compare "-b 1-3 raw"          "$(cat raw)"   "-b 1-3"
compare "-b 3- raw"           "$(cat raw)"   "-b 3-"
compare "-b -3 raw"           "$(cat raw)"   "-b -3"
compare "-b 1,3,5 raw"        "$(cat raw)"   "-b 1,3,5"

# --- -c char mode (ASCII-only — same as -b for our smoke) ---
compare "-c 1-3 raw"          "$(cat raw)"   "-c 1-3"
compare "-c 2-4 raw"          "$(cat raw)"   "-c 2-4"

# --- --complement ---
compare "-f --complement"     "$(cat csv)"   "-f 1 -d ',' --complement"
compare "-c --complement"     "$(cat raw)"   "-c 1-3 --complement"

# --- --output-delimiter ---
compare "-f w/ output-delim"  "$(cat csv)"   "-f 1,3,5 -d ',' --output-delimiter='|'"

# --- stdin ---
compare "stdin -f"            "$(cat csv)"   "-f 2 -d ','"

# --- empty / partial inputs ---
compare "empty input"         ""             "-f 1 -d ','"
compare "single line"         "a,b,c"        "-f 2 -d ','"
compare "no trailing newline" "a,b,c"        "-f 1 -d ','"

# --- errors ---
expect_exit "no mode"         2 "$BIN" cut /dev/null
expect_exit "two modes"       2 "$BIN" cut -c 1 -f 1 /dev/null
expect_exit "-s without -f"   2 "$BIN" cut -c 1 -s /dev/null
expect_exit "multibyte delim" 2 "$BIN" cut -f 1 -d ',,' /dev/null
expect_exit "missing file"    1 "$BIN" cut -f 1 ghost_file

# --- ⭐ -c counts CODEPOINTS, -b counts bytes ---------------------------
#
# ⛔ These shared one emitter until 1.4.2, so `-c` was byte-based and
# `cut -c2` on `aébc` returned the LEAD BYTE of é — a broken UTF-8 sequence
# rather than a character. That is the whole difference the two flags exist to
# express.
#
# ⚠ The oracle is GNU under LC_ALL=C.UTF-8. Under LC_ALL=C GNU's `-c` collapses
# to `-b`, and kriya has no locale to switch on — it decodes UTF-8
# unconditionally, exactly as `wc -m` already does.
printf 'aébc\n'        > mb.txt
printf 'a\377bc\n'     > mbbad.txt
printf 'ae\314\201b\n' > mbcomb.txt
printf '日本語x\n'      > mbcjk.txt
printf 'x\300\200y\n'         > mbover2.txt
printf 'x\340\200\200y\n'     > mbover3.txt
printf 'x\355\240\200y\n'     > mbsurr.txt
printf 'x\364\220\200\200y\n' > mbrange.txt
printf 'x\370\200\200\200\200y\n' > mbfive.txt
printf 'x\346\227y\n'         > mbtrunc.txt

# ⛔ GNU IS ONLY AN ORACLE HERE IF IT CAN COUNT CHARACTERS AT ALL. `cut -c`
# gained multibyte support in coreutils 9.5; 9.4 — which Ubuntu 24.04 ships, and
# which CI runs — is byte-based no matter the locale, and an unavailable locale
# degrades to the same thing silently. This suite went red on CI for exactly
# that reason while being correct locally: the same shape as the `find -exec`
# argv[0] incident, where the LOCAL GNU's version decided whether a test passed.
#
# ⭐ So the oracle is PROBED, not assumed — and, more importantly, kriya's
# behaviour is asserted against POSIX rather than against whichever GNU is
# installed. POSIX says `-c` selects CHARACTERS; that is a specification, and
# `cut -c2` on `aébc` must yield the two-byte é on every host. The absolute
# assertions below therefore keep their teeth on an old-GNU runner, and the
# GNU comparison is an extra check where it can be had.
MB_ORACLE=no
if [ "$(printf 'aé\n' | LC_ALL=C.UTF-8 cut -c2 2>/dev/null | od -An -tx1 | tr -d ' ')" = "c3a90a" ]; then
    MB_ORACLE=yes
fi
[ "$MB_ORACLE" = "yes" ] || echo "note: this GNU cut is byte-based (pre-9.5 or no UTF-8 locale) — comparing kriya against POSIX only"

# Assert kriya's own bytes, always. `want` is an `od -An -tx1` hex string.
mb_is() {
    label=$1; want=$2; shift 2
    got=$("$BIN" cut "$@" 2>&1 | od -An -tx1 | tr -s ' ' | sed 's/^ //;s/ $//')
    expect_eq "multibyte: $label" "$want" "$got"
}

# Compare against GNU too, but only where GNU can actually do the job.
mb_same() {
    label=$1; shift
    [ "$MB_ORACLE" = "yes" ] || return 0
    g=$(LC_ALL=C.UTF-8 cut "$@" 2>&1 | od -An -c) || true
    k=$("$BIN" cut "$@" 2>&1 | od -An -c) || true
    expect_eq "multibyte vs GNU: $label" "$g" "$k"
}
# ⭐ POSIX absolutes — these hold on ANY host, old GNU or none at all.
mb_is "-c2 is the whole é"        "61 c3 a9 62 63 0a" -c1-5 mb.txt
mb_is "-c2 alone"                 "c3 a9 0a"          -c2 mb.txt
mb_is "-b2 is one byte"           "c3 0a"             -b2 mb.txt
mb_is "-c1,3 skips the é"         "61 62 0a"          -c1,3 mb.txt
mb_is "-c CJK second char"        "e6 9c ac 0a"       -c2 mbcjk.txt
mb_is "-c invalid byte passes"    "ff 0a"             -c2 mbbad.txt
mb_is "-c combining mark alone"   "cc 81 0a"          -c3 mbcomb.txt
mb_is "-c overlong is 2 chars"    "c0 0a"             -c2 mbover2.txt
mb_is "-c surrogate is 3 chars"   "ed 0a"             -c2 mbsurr.txt

mb_same "-c2 takes the whole é"   -c2 mb.txt
mb_same "-b2 still takes a byte"  -b2 mb.txt
mb_same "-c1-2 range"             -c1-2 mb.txt
mb_same "-c2- open range"         -c2- mb.txt
mb_same "-c-2 open start"         -c-2 mb.txt
mb_same "-c1,3 list"              -c1,3 mb.txt
mb_same "-c CJK 3-byte"           -c2 mbcjk.txt
mb_same "-c CJK range"            -c1-3 mbcjk.txt
mb_same "--complement -c2"        --complement -c2 mb.txt
# ⚠ An invalid byte counts as ONE character and passes through UNCHANGED —
# `cut` selects text, it does not repair it. Never the decoder's U+FFFD.
mb_same "-c over an invalid byte" -c2 mbbad.txt
mb_same "-c range spanning it"    -c1-3 mbbad.txt
# ⛔ CODEPOINTS, NOT GRAPHEME CLUSTERS: for a + e + U+0301 + b, GNU puts the
# combining acute at position 3 in its own right.
mb_same "-c combining mark alone" -c3 mbcomb.txt
mb_same "-c after a combiner"     -c4 mbcomb.txt

# ⛔ MALFORMED-BUT-WELL-SHAPED sequences: overlong forms, UTF-16 surrogates, and
# values above U+10FFFF. GNU rejects all three; a decoder that checks only the
# SHAPE of the continuation bytes takes them. `cut -c2` on `x\xC0\x80y` once
# emitted TWO bytes here and one under GNU: the pair counted as one character.
# ⚠ And a character cut short counts a BYTE at a time, as GNU has it, though the
# stdlib's decoder answers for the whole of it (1.9.4).
# ⚠ These sequences are structurally valid UTF-8; only their VALUE is illegal,
# which is why shape-checking alone let them through and why a fixture of
# ordinary text can never catch it.
mb_same "overlong 2-byte C0 80"   -c2 mbover2.txt
mb_same "overlong 3-byte E0 80"   -c2 mbover3.txt
mb_same "UTF-16 surrogate ED A0"  -c2 mbsurr.txt
mb_same "above U+10FFFF F4 90"    -c2 mbrange.txt
mb_same "5-byte lead F8"          -c2 mbfive.txt
mb_same "truncated 3-byte"        -c2 mbtrunc.txt
mb_same "range over a bad seq"    -c1-3 mbsurr.txt

# --- 1.6.16: the LIST is GNU's, and no number in it wraps --------------------
#
# ⛔ FIVE LISTS GNU REFUSES WERE READ AS SOMETHING ELSE, at exit 0: `0` and `00`
# as field 1, `2-1` as nothing, `1-0` and `-0` as everything, a trailing `1,` as
# `1` — and `-f 1-18446744073709551616` WRAPPED to everything. ⭐ GNU's blank
# separator (`-f '1 3'`) is taken now, where kriya refused it.
printf 'a\tb\tc\td\n' > d16_tabs
printf 'abcdef\n' > d16_bytes
d16_same() {   # d16_same <label> <cut args...>
    _l=$1; shift
    _grc=0; cut "$@" > d16_g.out 2>/dev/null || _grc=$?
    _krc=0; "$BIN" cut "$@" > d16_k.out 2>/dev/null || _krc=$?
    if [ "$_grc" = 0 ]; then
        if cmp -s d16_g.out d16_k.out && [ "$_krc" = 0 ]; then PASS=$((PASS + 1))
        else FAIL=$((FAIL + 1)); printf 'FAIL %s: GNU exit 0, kriya exit %s\n' "$_l" "$_krc" >&2; fi
    else
        # Both refuse: GNU with 1, kriya with 2 (ADR 0008).
        if [ "$_krc" = 2 ]; then PASS=$((PASS + 1))
        else FAIL=$((FAIL + 1)); printf 'FAIL %s: GNU refuses (%s), kriya exit %s\n' "$_l" "$_grc" "$_krc" >&2; fi
    fi
}
for _l in 0 0-2 -0 2-1 1-0 3- - 1,,2 1-2-3 ,1 1, '1 3' '1	3' 2,1 1-3,2 -2,4- 00 01 1-1 4-2 2--3 \
          +1 1x 9223372036854775807 9223372036854775806- 18446744073709551615 1-18446744073709551616 \
          '1  3' '1, 3' ' 1' '1 ' 3,1-2 2-,1 1-3,-2 1- -1; do
    d16_same "cut -f '$_l'" -f "$_l" d16_tabs
    d16_same "cut -b '$_l'" -b "$_l" d16_bytes
    d16_same "cut -c '$_l'" -c "$_l" d16_bytes
done
err=$("$BIN" cut -f 0 d16_tabs 2>&1 >/dev/null || true)
expect_eq "cut -f 0 diagnostic" "kriya cut: 0: fields are numbered from 1" "$err"
err=$("$BIN" cut -b 2-1 d16_bytes 2>&1 >/dev/null || true)
expect_eq "cut -b 2-1 diagnostic" "kriya cut: 2-1: invalid decreasing range" "$err"
# ⚠ GNU goes to 2^64 - 2; kriya holds 2^63 - 1 and refuses the band between.
expect_exit "cut -f 9223372036854775808 refused (GNU takes it)" 2 "$BIN" cut -f 9223372036854775808 d16_tabs

# --- 1.9.5: lines of any length, every option used, an end to it -----------------
# c_is LABEL EXPECTED INPUT ARGS...: both texts are printf formats, compared byte for byte. The
# expected ones are GNU 9.12's; an older `cut` answers some of them differently.
c_is() {
    _l=$1; _e=$(printf "$2" | od -An -c); _i=$3; shift 3
    expect_eq "$_l" "$_e" "$(printf "$_i" | "$BIN" cut "$@" 2>&1 | od -An -c)"
}

# ⛔ A LINE WAS CUT SHORT AT 65,535 BYTES, with a warning and exit 0: field 2 of a long record was
# half of itself, and every field after it was missing.
head -c 200000 /dev/zero | tr '\0' x > long
printf ',end,%s\nshort,2\n' "$(cat long)" >> long
expect_eq "a 200 KB field, and what follows it" "end short:2" \
    "$("$BIN" cut -d, -f2 long | head -1) $("$BIN" cut -d, -f1- --output-delimiter=: long | tail -1)"
for _a in "-d, -f1" "-d, -f3" "-d, -f2-" "-b65530-65540,199999-" "-c200001-200005" "-b1-" "--complement -b2-400000"; do
    expect_eq "a long line, cut $_a" "$(cut $_a long | cksum)" "$("$BIN" cut $_a long 2>&1 | cksum)"
done

# ⛔ AND NO MODE HOLDS THE LINE: 1.9.5 did at first, and a line of 60 MB did not fit in 40.
x60() { head -c 60000000 /dev/zero | tr '\0' x; printf '%s\nab,cd\n' "$1"; }
c_60() {
    expect_eq "60 MB in one line, cut $1" "$2" "$(x60 "$3" | (ulimit -v 40000; "$BIN" cut $1 2>&1) | tr '\n' ' ')"
}
c_60 "-b1-3"        "xxx ab, "
c_60 "-b2,60000002-" "xz b "        ,z
c_60 "-c1-3"        "xxx ab, "
c_60 "-c2,60000002-" "xz b "        ',z'
c_60 "-n -b1,3"     "xx a, "
c_60 "-d, -s -f2"   "z cd "           ,z
c_60 "-d, -s -f3"   "zz  "            ,z,zz
expect_eq "60 MB in one line, cut -f1" "$(x60 '' | cksum)" "$(x60 '' | (ulimit -v 40000; "$BIN" cut -f1 2>&1) | cksum)"
# ⚠ But for a first field that is printed only when no other follows it, or only when one does. ⛔ To say
# there is no memory for that took memory: `kriya cut: ` and SIGSEGV.
_n=$(printf '%5000s' '' | tr ' ' n)
for _v in 36000 40000 44000 48000; do
    for _a in "-f2" "-s -f1"; do
        rc=0; err=$(x60 '' | (ulimit -v $_v; "$BIN" cut $_a - 2>&1 >/dev/null) || echo "rc $?")
        expect_eq "cut $_a in $_v kB" "kriya cut: '(stdin)': cannot allocate memory
rc 1" "$err"
    done
    # ⚠ And of a name longer than any path, whose quoting has to ask for memory.
    err=$(x60 '' | (ulimit -v $_v; "$BIN" cut -f2 - "$_n" 2>&1 >/dev/null) || echo "rc $?")
    expect_eq "...and a name of 5,000 bytes" "kriya cut: '(stdin)': cannot allocate memory
kriya cut: memory exhausted
rc 1" "$err"
done

# What a failed read cut short is cut all the same, as in GNU: a terminal that hangs up in the line.
if command -v python3 >/dev/null 2>&1; then
    cat > hangup.py <<'PY'
import os, pty, subprocess, sys, tty
m, s = pty.openpty()
tty.setraw(s)
os.write(s, b"abc:def\nxyz:uvw")
os.close(s)
p = subprocess.run(sys.argv[1:], stdin=m, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
print(p.returncode, p.stdout.decode().replace("\n", "|"))
PY
    for _a in "-b2-" "-c2-4" "-d: -f1" "-d: -f2" "-d, -f2" "-n -b1-2"; do
        expect_eq "a line cut short, cut $_a" "$(cut_hup=$(printf 'abc:def\nxyz:uvw' | cut $_a | tr '\n' '|'); \
            echo "1 ${cut_hup}kriya cut: '(stdin)': input/output error|")" \
            "$(timeout 10 python3 -I hangup.py "$BIN" cut $_a)"
    done
fi

# ⛔ `--output-delimiter` WAS DROPPED UNDER -b AND -c, at exit 0. ⚠ It goes between two ranges, and
# ranges that only touch are two, which is what the date idiom is made of; overlapping ones are one.
c_is "-c with an output delimiter"        '2026-12-24\n'  '20261224\n' -c1-4,5-6,7-8 --output-delimiter=-
c_is "-b with one"                        'a:b:c\n'       'abcdef\n'   -b1,2,3 --output-delimiter=:
c_is "overlapping ranges are one"         'abcd:f\n'      'abcdef\n'   -b1-3,2-4,6 --output-delimiter=:
c_is "between the ranges --complement makes" 'a:d\n'      'abcd\n'     --complement -b2-3 --output-delimiter=:
c_is "only between two that are there"    'a\n'           'a\n'        -b1,2,3 --output-delimiter=:
c_is "a long output delimiter"            'a<-->c\n'      'abc\n'      -c1,3 '--output-delimiter=<-->'
c_is "without one, nothing goes between"  'abc\n'         'abcdef\n'   -b1,2,3

# ⛔ AN EMPTY VALUE WAS TAKEN FOR NO OPTION. To GNU each of these is a NUL.
c_is "an empty --output-delimiter is a NUL" 'a\0c\n'      'a:b:c\n'    -d: -f1,3 --output-delimiter=
c_is "an empty -d is a NUL"               'b\n'           'a\0b\0c\n'  -d '' -f2
c_is "...and goes out as one"             'a\0c\n'        'a\0b\0c\n'  -d '' -f1,3
expect_exit "an empty LIST is refused"    2 "$BIN" cut -f '' d16_tabs
expect_exit "...with another list as well" 2 "$BIN" cut -b '' -f1 d16_tabs

# One list, and `-d` belongs to fields.
expect_exit "-f1 -f2 is two lists"        2 "$BIN" cut -f1 -f2 d16_tabs
expect_exit "-b1 -b3 is two lists"        2 "$BIN" cut -b1 -b3 d16_bytes
expect_exit "-d with -b"                  2 "$BIN" cut -d: -b1 d16_bytes
expect_exit "-d with -c"                  2 "$BIN" cut -d: -c1 d16_bytes
c_is "-d twice: the last"                 'b,c\n'         'a:b,c\n'    -d, -d: -f2 -s
c_is "a two-byte -d is refused"           "kriya cut: error: --delimiter must be a single byte, not 'ab'\n" '' -d ab -f1

# `-b -n`: whole characters, each when its LAST byte is selected (POSIX).
c_is "-n -b2: not half of a character"    '\n'            'a\303\251b\n' -n -b2
c_is "-n -b3: the whole of it"            '\303\251\n'    'a\303\251b\n' -n -b3
c_is "-n -b1,3 with a delimiter"          'a:\303\251\n'  'a\303\251b\n' -n -b1,3 --output-delimiter=:
c_is "-n: nothing inside a character"     'a\303\251b\n'  'a\303\251b\n' -n -b1-2,3-4 --output-delimiter=:
c_is "-n --complement"                    'ab\n'          'a\303\251b\n' -n --complement -b3
c_is "-n over a gap in a character"       '\342\202\254\n' '\342\202\254\n' -n -b1,3
c_is "-n: a broken character is bytes"    '\303\n'        'a\303b\n'   -n -b2
c_is "-n has nothing to do under -c"      '\303\251\n'    'a\303\251b\n' -n -c2

# `-d` naming the line end: the lines are the fields.
NL='
'
c_is "-d newline: line two"               '1:2\n'         'a:b\n1:2\nzz\n' -d "$NL" -f2
c_is "...lines one and three"             'a:b\nzz\n'     'a:b\n1:2\nzz\n' -d "$NL" -f1,3
c_is "...joined"                          'a:b+zz\n'      'a:b\n1:2\nzz\n' -d "$NL" -f1,3 --output-delimiter=+
c_is "...a line there is not"             '\n'            'a\nb\n'     -d "$NL" -f9
c_is "...one line, under -s"              ''              'a\n'        -d "$NL" -s -f2
c_is "...no line end at all"              'a\n'           'a'          -d "$NL" -f2
c_is "...which -s drops"                  ''              'a'          -d "$NL" -s -f1
c_is "...by NULs"                         'b\0'           'a\0b\0c\0'  -z -d '' -f2
c_is "...none of several, under -s"       '\n'            'a\nb\n'     -d "$NL" -s -f9
c_is "...the --complement of them all"    '\n'            'a\nb\n'     -d "$NL" --complement -f1-
c_is "...and under -s"                    ''              'a\nb\n'     -d "$NL" -s --complement -f1-

# ⚠ With no field left to print, a line without a delimiter is still one that `-f` passes on, as POSIX has it and
# GNU did until 9.12, whose `cut` prints an empty line for it, and nothing at all under -s.
c_is "the --complement of every field"    '\nnone\n\n'   'a:b\nnone\nx:y\n' -d: --complement -f1-
c_is "...under -s"                        '\n\n'          'a:b\nnone\nx:y\n' -d: -s --complement -f1-
# ⚠ And GNU loses a character of three bytes with a gap in its selection, though its last byte is selected.
c_is "-n: the last byte decides"          '\342\202\254\n' '\342\202\254x\n' -n -b1,3

# A delimiter that a later one overrides must be one all the same.
expect_exit "-d ab -d : is refused" 2 "$BIN" cut -d ab -d : -f1 d16_bytes

# ⛔ AN INPUT WITH NO END WAS READ FOR EVER once standard output had failed.
if [ -e /dev/full ]; then
    rc=0; err=$(yes a:b | timeout 10 "$BIN" cut -d: -f1 2>&1 >/dev/full) || rc=$?
    expect_eq "yes | cut >/dev/full ends" "1 kriya cut: write error: no space left on device" "$rc $err"
    # ⚠ And only standard output: with standard error closed, the next operand is still read.
    expect_eq "a missing operand and no stderr" "abcdef" "$("$BIN" cut -b1- nope d16_bytes 2>&- || true)"
fi
# The memory of one buffer, however many operands (it was another 64 KiB for each).
set --
_i=0
while [ "$_i" -lt 2000 ]; do set -- "$@" d16_bytes; _i=$((_i + 1)); done
expect_eq "2,000 operands in 40 MB" "2000" "$( (ulimit -v 40000; "$BIN" cut -b1 "$@") 2>/dev/null | wc -l | tr -d ' ')"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
