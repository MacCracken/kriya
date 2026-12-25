#!/bin/sh
# smoke-sort.sh — behavioural test for `kriya sort`.
#
# Compares output and exit status against GNU `sort` for every shipped
# option: the keys, their letters and offsets, every ordering type, `-m`,
# `-c`/`-C`, the errors, and the boundary cases (empty input, no trailing
# newline, multi-file input). scripts/difffuzz-sort.py is the random half.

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

# ⚠ Every kriya call in the helpers runs under `timeout`: at 1.9.1 two mutants
# made `sort` loop for ever (a saturated `-k` count over a separator never
# stepped past, and a version compare that stopped advancing), and the suite
# sat on them. A hang has to be a failure, not a stall.
#
# Compare $BIN sort against GNU sort for the same input + args.
compare() {
    name=$1
    input=$2
    args=$3
    mine=$(printf '%s' "$input" | eval "timeout 20 $BIN sort $args")
    gnu=$(printf '%s' "$input" | eval "LC_ALL=C sort $args")
    expect_eq "$name" "$gnu" "$mine"
}

# --- fixtures ---
printf "banana\napple\ncherry\ndate\n" > words
printf "10\n2\n1\n20\n3\n100\n"       > nums
printf "Banana\napple\nCherry\nDate\n" > mixed_case
printf "  hello\nworld\n  foo\n"      > with_blanks
printf "3 c\n1 a\n2 b\n5 e\n4 d\n"    > fielded
printf "a:3\nb:1\nc:2\n"              > csv

# --- default lexicographic ---
compare "default sort"      "$(cat words)"          ""
compare "stable default"    "$(printf 'b\na\nb\nc\nb\n')" ""

# --- -n numeric ---
compare "-n"                "$(cat nums)"           "-n"
compare "-n with negatives" "$(printf '5\n-3\n0\n-10\n7\n')" "-n"

# --- -r reverse ---
compare "-r"                "$(cat words)"          "-r"
compare "-rn"               "$(cat nums)"           "-r -n"

# --- -u unique ---
compare "-u"                "$(printf 'a\na\nb\nb\nc\n')" "-u"
compare "-u with sort"      "$(printf 'z\na\nb\nz\na\n')" "-u"

# --- -f case-fold ---
compare "-f"                "$(cat mixed_case)"     "-f"

# --- -b ignore leading blanks ---
compare "-b"                "$(cat with_blanks)"    "-b"

# --- -t / -k ---
compare "-t ' ' -k 2"       "$(cat fielded)"        "-t ' ' -k 2"
compare "-t ':' -k 2 -n"    "$(cat csv)"            "-t ':' -k 2 -n"

# --- combined ---
compare "-n -r -u"          "$(printf '5\n2\n5\n8\n2\n1\n')" "-n -r -u"

# --- empty input ---
compare "empty"             ""                      ""

# --- no trailing newline ---
compare "no trailing nl"    "$(printf 'b\na\nc')"   ""

# --- multi-file concat ---
printf "x\ny\nz\n" > f1
printf "a\nb\nc\n" > f2
mine=$("$BIN" sort f1 f2)
gnu=$(LC_ALL=C sort f1 f2)
expect_eq "multi-file"      "$gnu" "$mine"

# --- -c check mode ---
expect_exit "-c sorted ok"      0 sh -c "printf 'a\nb\nc\n' | '$BIN' sort -c"
expect_exit "-c unsorted fail"  1 sh -c "printf 'b\na\nc\n' | '$BIN' sort -c"
expect_exit "-c -n unsorted"    1 sh -c "printf '10\n2\n' | '$BIN' sort -c -n"

# --- -o output file ---
"$BIN" sort -o sort_out words
expected=$(LC_ALL=C sort words)
got=$(cat sort_out)
expect_eq "-o output"       "$expected" "$got"
rm -f sort_out

# --- -z NUL terminator ---
printf 'b\0a\0c\0' > nul_input
mine=$("$BIN" sort -z < nul_input)
expected=$(printf 'a\0b\0c\0')
expect_eq "-z NUL"          "$expected" "$mine"

# --- stable: equal keys keep original order ---
printf "1 z\n2 a\n1 y\n2 b\n1 x\n" > stable_input
mine=$("$BIN" sort -k 1 -s stable_input)
gnu=$(LC_ALL=C sort -k 1 -s stable_input)
expect_eq "stable on equal keys" "$gnu" "$mine"

# --- larger input (1000 lines) ---
seq 1000 -1 1 > big_unsorted
mine=$("$BIN" sort -n big_unsorted)
gnu=$(LC_ALL=C sort -n big_unsorted)
expect_eq "1000 numeric"    "$gnu" "$mine"

# --- ⭐ -k key windows, against GNU -----------------------------------
#
# ⛔ These diverge ONLY when the start field ties, which is why five releases of
# `sort` shipped with both bugs and a comment claiming the range was "verified
# byte-identical to GNU" — the verification used `-k1,1` and `-k2,2`, where
# start == end and truncation cannot show.
#   * a bare `-k F` means field F to END OF LINE in POSIX and GNU; kriya read it
#     as `-k F,F`.
#   * `-k F1,F2` was accepted and silently truncated to F1.
# Both produced exit 0 and plausible-but-wrongly-ordered output.
printf 'a:1:z\nb:1:a\n' > keytie.txt
printf 'p q z\nr q a\n'  > keytie_ws.txt
printf 'a:9:z\nb:1:y\nc:5:x\n' > key3.txt

key_case() {   # key_case <label> <file> <sort args...>
    label=$1; file=$2; shift 2
    g=$(sort "$@" "$file" 2>/dev/null | tr '\n' ' ')
    k=$(timeout 20 "$BIN" sort "$@" "$file" 2>/dev/null | tr '\n' ' ')
    expect_eq "$label" "$g" "$k"
}
key_case "-k2 runs to end of line"        keytie.txt    -t: -k2
key_case "-k2,2 stops at field 2"         keytie.txt    -t: -k2,2
key_case "-k2,3 spans fields 2-3"         keytie.txt    -t: -k2,3
key_case "-k2 to EOL, whitespace fields"  keytie_ws.txt -k2
key_case "-k2,2 whitespace"               keytie_ws.txt -k2,2
key_case "-k2,3 whitespace"               keytie_ws.txt -k2,3
key_case "-k2 with distinct keys"         key3.txt      -t: -k2
key_case "-k1,2 range"                    key3.txt      -t: -k1,2
key_case "-k3 last field"                 key3.txt      -t: -k3
key_case "-k2 -n numeric"                 key3.txt      -t: -k2 -n
key_case "-k2 -r reverse"                 keytie.txt    -t: -k2 -r

# An inverted range is an EMPTY key, as in GNU: every line ties on it and the
# whole line decides. ⚠ Refused (exit 2) until 1.6.16.
key_case "-k3,1 is an empty key"          keytie.txt    -t: -k3,1
key_case "-k3,1 whitespace"               keytie_ws.txt -k3,1

# --- 1.6.16: the key spec, `-n`, and the last-resort comparison -------------
#
# ⭐ Every case is compared with GNU on bytes AND exit status (`gs`), through a
# file so a trailing newline and an empty output count. They were found by a
# 7,000-case differential fuzz of every flag kriya's `sort` supports; each
# block names the wrong answer it pins.
gs() {   # gs <label> <file> <sort args...>
    _l=$1; _f=$2; shift 2
    _grc=0; LC_ALL=C sort "$@" "$_f" > gs_g.out 2>/dev/null || _grc=$?
    _krc=0; timeout 20 "$BIN" sort "$@" "$_f" > gs_k.out 2>/dev/null || _krc=$?
    if cmp -s gs_g.out gs_k.out && [ "$_grc" = "$_krc" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: GNU exit %s, kriya exit %s, output %s\n' "$_l" "$_grc" "$_krc" \
            "$(cmp -s gs_g.out gs_k.out && echo same || echo differs)" >&2
    fi
}

# ⛔ `-n` PARSED EACH KEY INTO AN i64: past 2^63 a number wrapped (9223372036854775808
# sorted FIRST, as a negative) and the parse stopped at the `.`, so `-1.25` and
# `-1.5` tied and came out in the wrong order. GNU compares the digit strings.
printf '18446744073709551617\n2\n99999999999999999999\n9223372036854775808\n-18446744073709551617\n' > n_big
printf -- '-1.25\n-1.5\n1.5\n1.25\n-.5\n-0.50\n-.49\n.5\n0\n-0\n' > n_dec
printf '1e3\n2\n 5\n4\n+5\n1,000\n007\n7\n6\nabc\n-\n.\n-.\n1.10\n1.1\n1.09\n' > n_odd
for _f in n_big n_dec n_odd; do
    for _a in "-n" "-rn" "-un"; do
        # shellcheck disable=SC2086
        gs "sort $_a $_f" "$_f" $_a
    done
done

# ⛔ A FIELD INCLUDES THE BLANKS IN FRONT OF IT without `-t`, and kriya skipped
# them: `sort -k1` of ` b` and `a` put ` b` last, where a space sorts first.
printf ' b 2\na 1\n  c 3\n' > ws_lead
printf 'x  b\ny a\nz   a\n' > ws_cols
for _f in ws_lead ws_cols; do
    for _a in "-k1" "-k2" "-k1,1" "-k2,2" "-b -k2" "-k2 -r"; do
        # shellcheck disable=SC2086
        gs "sort $_a $_f" "$_f" $_a
    done
done

# ⛔ THE LAST-RESORT COMPARISON: when keys tie, GNU compares the whole lines as
# bytes, unless `-u` (equal keys are the duplicates) or `-s` (input order). kriya
# skipped it for `-n -k`, `-f` and `-b`, applied it under `-u` — so `sort -nu` of
# `1`, `01`, `1.0` printed three lines where GNU prints one — and ignored `-s`.
printf 'x b\ny a\nx a\n' > tie1
printf '1\n01\n1.0\n' > tie2
printf 'b\nB\na\nA\n' > tie3
printf ' a\na\n  a\n' > tie4
for _f in tie1 tie2 tie3 tie4; do
    for _a in "-n -k2" "-rn -k2" "-u -k2" "-nu" "-f" "-fu" "-b" "-bu" "-s -k2" "-sr -k2" "-r -f" "-u"; do
        # shellcheck disable=SC2086
        gs "sort $_a $_f" "$_f" $_a
    done
done
# `-c -u` checks STRICT order, as GNU's does: an equal pair is a disorder.
gs "sort -cu on a tie"   tie2 -cu -n
gs "sort -c on a tie"    tie2 -c -n

# ⛔ THE KEY SPEC DROPPED WHATEVER FOLLOWED THE DIGITS until 1.6.16: `sort -k2n`
# sorted field 2 as TEXT at exit 0. From then until 1.9.1 a key's own letters and
# a character offset were refused by name; now they are GNU's, and malformed
# specs are refused in GNU's words.
for _k in "0" "2,0" "-1" "2,-1" "1x" "2,1x" "" "+1" " 1" "2,+1" "99999999999999999999" \
          "2,99999999999999999999" "18446744073709551617" "1.0" "1." "1.x" "2,1." "2,1.x" \
          "1.2.3" "1,2,3" "1n,2,3" "2nx" "2,2nx" "1b.2"; do
    gs "sort -k '$_k'" key3.txt -t: -k "$_k"
done

# --- 1.9.1: every -k, character offsets, and a key's own letters -----------
#
# ⛔ A REPEATED `-k` KEPT ONLY THE LAST KEY: `sort -k2,2 -k1,1` sorted exactly as
# `sort -k1,1` and exited 0, where GNU sorts by field 2, then field 1.
printf 'b 2 x\na 1 y\nc 1 z\nb 1 w\n_ 3 q\nA 2 r\nb 2 a\n' > mk
printf 'ab:cd:9\nab:ce:10\naa:zz:9\n:b:1\nabc:d:01\n' > mkc
for _a in "-k2,2 -k1,1" "-k2,2n -k1,1r" "-k2,2 -k3,3 -k1,1" "-k3 -k1,1" "-k2,2nr -k1" \
          "-r -k2,2 -k1,1" "-k2,2 -k1,1 -u" "-k2,2 -k1,1 -s" "-k1.1,1.1 -k3" "-k1.2" "-k1.2,1.2" \
          "-k2.2,2.2 -k1" "-k1,1.0" "-k1.1,2.1" "-k2.1b,2.2" "-b -k2.2" "-k2b,2.1b" "-k1,1.5" \
          "-k3.1,3.1n" "-n -k2,2" "-n -k2b" "-n -k2,2 -k1,1" "-k2,2 -k1,1 -n" "-r -k1,1r" \
          "-k1,1 -r" "-f -k1,1" "-k1,1f -k2,2" "-u -k2,2n"; do
    # shellcheck disable=SC2086
    gs "sort $_a mk" mk $_a
done
for _a in "-k2,2 -k1,1" "-k1.2,1.2 -k3,3n" "-k3n -k2" "-k2.2" "-k1.3,2.1" "-k2,2.1 -k3" \
          "-k3,3n -k1" "-k3,3nr -k1,1r" "-k1.1,1.2 -k2.1,2.1r"; do
    # shellcheck disable=SC2086
    gs "sort -t: $_a mkc" mkc -t: $_a
done
# An end `F.C` counts C characters from the start of field F to the END OF THE
# LINE, not of the field: `-k1,1.5` of `ab cd` is `ab cd`.
printf 'ab cd\nab ca\nab\n' > endc
gs "sort -k1,1.5 runs past field 1" endc -k1,1.5
gs "sort -k1,1.2 inside field 1"    endc -k1,1.2

# --- 1.9.1: the key types ----------------------------------------------------
printf '10K\n2M\n1G\n500\n-3K\n0K\n1.5K\n-1M\n 7k\n1e3\n2.K\n0.5Q\n1R\n-0\nabc\n' > ty_h
# Twelve digits: past what the number kept for a key holds, and still below the next unit.
printf '100000000000K\n1M\n-100000000000K\n99999999999K\n999999999999M\n' >> ty_h
printf 'mar\nJan\n  feb\nxyz\nDEC\nja\nmayday\n\n  Dec x\nAPRIL\n' > ty_m
printf '1.10\n1.2\n1.9\nfoo-1.0.tar.gz\nfoo-1.0a.tar.gz\n.a\n..\n.\n1~rc1\n1\n1.0~\n2a\na2\n1.02\nv1.2\nx.y\n' > ty_v
printf '1e3\n-inf\nnan\n-nan\nabc\n0x10\n2.5\n-0\n0\n1e5000\n-1e5000\n+0\n.5\n5.\nNaN(1)\n  7\n0x1p-16446\n' > ty_g
printf 'b\n_\na\nB\n^\nA\n`\n[\n]\n\\\n' > ty_f
printf 'a-b\nab\na b\n a\n\001b\nb\177\nA\n-a\n' > ty_d
for _f in ty_h ty_m ty_v ty_g ty_f ty_d; do
    for _a in "-h" "-M" "-V" "-g" "-f" "-d" "-i" "-n" "-fh" "-fV" "-dV" "-iV" "-df" "-r -h" "-u -h" \
              "-u -M" "-u -g" "-s -V" "-b -M"; do
        # shellcheck disable=SC2086
        gs "sort $_a $_f" "$_f" $_a
    done
done
# ⛔ `-f` IS NOT A NO-OP UNDER `-h`: GNU folds the key first, so `1e3` is `1E3`,
# an exa, and sorts after `2P`. Found by scripts/difffuzz-sort.py.
printf '1e3\n2P\n3k\n' > ty_fh
gs "sort -fh reads e as E"  ty_fh -fh
gs "sort -h does not"       ty_fh -h
# ⛔ `-f` FOLDED TO LOWER CASE until 1.9.1; GNU folds to upper, and the bytes
# between `Z` and `a` show it: `_` sorts after `a` under `-f`.
printf '_\na\n' > ty_fu
gs "sort -f folds to upper case" ty_fu -f

# --- 1.9.1: -R, salted from --random-source -------------------------------------
printf '0123456789abcdefXXXX' > rsrc
printf 'a\nb\nc\nd\ne\nf\ng\nh\na\nB\nA\n' > ty_r
for _a in "-R" "-R -u" "-R -r" "-k1,1R" "-fR" "-dR" "-R -k1,1" "-k2R -k1" "-R -s"; do
    # shellcheck disable=SC2086
    gs "sort $_a --random-source" ty_r $_a --random-source=rsrc
done
gs "sort -R: a short source is an error"   ty_r -R --random-source=ty_fu
gs "sort -R: /dev/null is an error"        ty_r -R --random-source=/dev/null
gs "sort -R: a missing source is an error" ty_r -R --random-source=nonexistent
gs "sort: a source without -R is unread"   ty_r --random-source=nonexistent
gs "sort: two different sources"           ty_r -R --random-source=rsrc --random-source=ty_r
gs "sort: the same source twice"           ty_r -R --random-source=rsrc --random-source=rsrc
_o1=$("$BIN" sort -R ty_r | tr '\n' ' ')
_o2=$("$BIN" sort -R ty_r | tr '\n' ' ')
_n=0
while [ "$_o1" = "$_o2" ] && [ $_n -lt 5 ]; do _o2=$("$BIN" sort -R ty_r | tr '\n' ' '); _n=$((_n + 1)); done
expect_eq "sort -R without a source is salted afresh" "differ" "$([ "$_o1" != "$_o2" ] && echo differ || echo same)"

# --- 1.9.1: incompatible letters, refused with exit 2 as GNU refuses them -------
for _a in "-nd" "-gn" "-hM" "-Vn" "-Rn" "-k1nd" "-k1,1nM" "-k1g -k2h" "-n -k1M -g"; do
    # shellcheck disable=SC2086
    gs "sort $_a" mk $_a
done
# `-d`, `-i`, `-V` and `-R` count as one between them, so these are fine.
for _a in "-dV" "-iR --random-source=rsrc" "-dR --random-source=rsrc" "-dRV --random-source=rsrc" \
          "-fn" "-bn" "-rn" "-n -k1M"; do
    # shellcheck disable=SC2086
    gs "sort $_a" mk $_a
done

# --- 1.9.1: -t ---------------------------------------------------------------------
printf 'a\000b\nb\000a\n' > nulsep
gs "sort -t '\\0'"           nulsep -t '\0' -k2
gs "sort -t ''"               mk -t ''
gs "sort -t ab"               mk -t ab
gs "sort -t a -t b"           mk -t a -t b
gs "sort -t a -t a"           mk -t a -t a

# --- 1.9.1: -m ------------------------------------------------------------------------
printf 'a\nc\ne\n' > m1
printf 'b\nc\nd\n' > m2
printf 'b\na\n'    > m3
printf 'x'         > m4
: > m5
gsa() {   # gsa <label> <sort args and files...>
    _l=$1; shift
    _grc=0; LC_ALL=C sort "$@" > gs_g.out 2>/dev/null || _grc=$?
    _krc=0; timeout 20 "$BIN" sort "$@" > gs_k.out 2>/dev/null || _krc=$?
    if cmp -s gs_g.out gs_k.out && [ "$_grc" = "$_krc" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: GNU exit %s, kriya exit %s, output %s\n' "$_l" "$_grc" "$_krc" \
            "$(cmp -s gs_g.out gs_k.out && echo same || echo differs)" >&2
    fi
}
gsa "sort -m two sorted"         -m m1 m2
gsa "sort -m -u"                 -m -u m1 m2
gsa "sort -m -r"                 -m -r m2 m1
gsa "sort -m an unsorted file"   -m m3 m2
gsa "sort -m with empty files"   -m m5 m1 m5 m2
gsa "sort -m no final newline"   -m m4 m1
gsa "sort -m one file"           -m m3
_grc=0; LC_ALL=C sort -m - m1 < m2 > gs_g.out 2>/dev/null || _grc=$?
_krc=0; "$BIN" sort -m - m1 < m2 > gs_k.out 2>/dev/null || _krc=$?
expect_eq "sort -m - FILE" "same $_grc" "$(cmp -s gs_g.out gs_k.out && echo same || echo differs) $_krc"
gsa "sort -m -k"                 -m -k1,1 -t: mkc mkc

# ⛔ FILES WERE CONCATENATED BEFORE LINES WERE SPLIT: a file without a final
# newline ran into the next file's first line, so `x` and `a` became `xa`.
gsa "sort: a file's last line ends with the file" m4 m1
gsa "sort: the same, three files"                 m4 m4 m4

# --- 1.9.1: -c, -C and --check ----------------------------------------------------
gsa "sort -C sorted"                  -C m1
gsa "sort -C unsorted"                -C m3
gsa "sort --check=quiet"              --check=quiet m3
gsa "sort --check=silent"             --check=silent m3
gsa "sort --check=diagnose-first"     --check=diagnose-first m1
gsa "sort -c -C conflict"             -c -C m1
gsa "sort -C --check=quiet agree"     -C --check=quiet m1
gsa "sort -c two files"               -c m1 m2
gsa "sort -C two files"               -C m1 m2
gsa "sort -c -o"                      -c -o gs_x.out m1
gsa "sort -c -k2,2 -k1,1"             -c -k2,2 -k1,1 mk
gsa "sort -C -u on a tie"             -C -u -k2,2 mk
err=$("$BIN" sort -c m3 2>&1 >/dev/null || true)
expect_eq "sort -c names the line" "kriya sort: disorder at line 2" "$err"
err=$("$BIN" sort -C m3 2>&1 >/dev/null || true)
expect_eq "sort -C is silent" "" "$err"

# --- 1.9.1: --sort=WORD ---------------------------------------------------------
for _w in general-numeric human-numeric month numeric version; do
    gsa "sort --sort=$_w" --sort=$_w ty_h
done
# A word is spelled in full (ADR 0002, rule 1); GNU, and kriya from 1.9.1 to 1.9.4, take a prefix.
for _w in --sort=n --sort=gen --check=q; do
    expect_exit "sort $_w: not half a word" 2 "$BIN" sort "$_w" ty_h
done
gsa "sort --sort=random" --sort=random --random-source=rsrc ty_r
# ⚠ GNU exits 1 for a bad `--check=` or `--sort=` word, its `argmatch` failure,
# which under `-c` is the answer "out of order". kriya keeps 2, its usage error.
for _w in "--sort=x" "--sort=" "--check=x" "--check="; do
    expect_exit "sort $_w is a usage error" 2 "$BIN" sort "$_w" m1
done

# --- 1.9.1: exit status 2 for every error, as POSIX and GNU ------------------------
#
# ⛔ A FILE THAT COULD NOT BE READ EXITED 1, which under `-c` is "not sorted".
gsa "sort a missing file"           nonexistent
gsa "sort -c a missing file"        -c nonexistent
gsa "sort -C a missing file"        -C nonexistent
gsa "sort -m a missing file"        -m m1 nonexistent
gsa "sort a directory"              .
gsa "sort -o into a directory"      -o . m1
gsa "sort -o twice"                 -o gs_y.out -o gs_z.out m1
gsa "sort -o twice, the same file"  -o gs_y.out -o gs_y.out m1
gsa "sort -o onto its own input"    -o gs_w.out gs_w.out </dev/null
"$BIN" sort m3 m1 > own_in
"$BIN" sort -o own_in own_in
expect_eq "sort -o FILE FILE sorts in place" "$(LC_ALL=C sort m3 m1)" "$(cat own_in)"

# ⚠ HUGE CHARACTER OFFSETS: 9.4 and earlier overflowed a pointer adding one and
# answered otherwise (fixed in 9.10's NEWS); kriya gives 9.7's and 9.12's answer,
# asserted rather than compared.
printf 'ab cd\nab ce\naa zz\n b\n' > hugec
expect_eq "sort -k1.SIZE_MAX" " b aa zz ab cd ab ce " \
    "$("$BIN" sort -k 1.18446744073709551615 hugec | tr '\n' ' ')"
expect_eq "sort -k1.2,1.SIZE_MAX" "aa zz  b ab cd ab ce " \
    "$("$BIN" sort -k 1.2,1.18446744073709551615 hugec | tr '\n' ' ')"
expect_eq "sort -k1.SIZE_MAX+1 saturates" " b aa zz ab cd ab ce " \
    "$("$BIN" sort -k 1.18446744073709551616 hugec | tr '\n' ' ')"

# --- 1.9.1: -z, where a newline is a blank ------------------------------------------
printf 'b\na\000a\nb\000 c\000\na\000' > zl
gsa "sort -z -k2"    -z -k2 zl
gsa "sort -z -b"     -z -b zl
gsa "sort -z -n"     -z -n zl

# --- 1.9.1: the cases the mutants asked for ------------------------------------
#
# ⚠ Each fixture below was missing until a mutant survived without it.
# A -t key's end stops AT the separator: with mixed field counts a key that
# took the separator would order `a:b:c` after `x:b`.
printf 'x:b\na:b:c\nb:b\n' > mt_sep
gs "sort -t: -k2,2 stops at the separator" mt_sep -t: -k2,2
# DEL is non-printing: `-i` drops it, and DEL sorts after every letter.
printf '\177a\nb\n' > mt_del
gs "sort -i drops DEL" mt_del -i
# `-d` implies `-i`, so an `i` never overrides a `d`, in either order.
printf 'a-c\nab\n' > mt_di
gs "sort -d -i: -d wins"  mt_di -d -i
gs "sort -i -d: -d wins"  mt_di -i -d
gs "sort -k1di: -d wins"  mt_di -k1di
# `b` after the end position is the END's: the start keeps its blanks.
printf 'a\n b\n' > mt_eb
gs "sort -k1,1b: an end b is the end's" mt_eb -k1,1b
gs "sort -k1b,1: a start b is the start's" mt_eb -k1b,1
# An inverted key is EMPTY, not negative: over unequal field widths a negative
# length would order the lines by it.
printf 'b:111:z\na:1:y\n' > mt_inv
gs "sort -t: -k3,1 over unequal fields" mt_inv -t: -k3,1
# Under -z a newline is a blank, and `-n` skips it before the number.
printf '\n5\0003\000' > mt_zn
gs "sort -z -n skips a newline" mt_zn -z -n
# `-m` gives a tie to the EARLIER file, which shows only when the tie stands, and
# again each time that file's next line goes back among the others: the first
# file needs a second line.
printf '1 y\n1 z\n' > mt_m1
printf '1 x\n' > mt_m2
gsa "sort -m -s: a tie goes to the first file" -m -s -k1,1 mt_m1 mt_m2
gsa "sort -m -u: the first file's line is kept" -m -u -k1,1 mt_m1 mt_m2

# --- 1.9.2: past memory — temporary runs, -S and -T --------------------------------
#
# ⭐ Until 1.9.2 an input past the 256 MiB buffer was TRUNCATED, with a warning, in every mode. A
# budget of a few KiB (`-S`) sends small fixtures through the same temporary runs and merges a
# large input takes, so each case is compared with GNU on bytes and exit status.
mkdir -p tdir
python3 -c "
import random
r = random.Random(7)
with open('ext1', 'w') as f:
    for i in range(3000):
        f.write(''.join(r.choice('abcAB _-') for _ in range(r.randint(0, 9))) + ' ' + str(r.randint(-999, 999)) + '\\n')
with open('ext2', 'w') as f:
    for i in range(700):
        f.write(r.choice(['jan', 'FEB', 'mar', 'x']) + ' ' + str(r.random()) + ' ' + str(r.randint(1, 20)) + 'K\\n')
    f.write('no newline at the end')
for n in range(20):
    with open('mu%02d' % n, 'w') as f:
        for i in range(r.randint(0, 60)):
            f.write(str(r.randint(0, 99)) + '\\n')
"
for _S in 1 3 1500b 64K; do
    for _a in "" "-u" "-r" "-s -k1,1" "-u -k2,2n" "-n -k2" "-f -k1,1 -k2,2rn" "-M -k1,1" "-g -k2,2" "-h -k3,3" \
              "-V" "-R --random-source=ext2" "-d" "-z"; do
        # shellcheck disable=SC2086
        gsa "sort -S $_S -T tdir $_a" -S "$_S" -T tdir $_a ext1 ext2
    done
done
LC_ALL=C sort ext1 > ext1s
LC_ALL=C sort ext2 > ext2s
for _S in 1 3 64K; do
    gsa "sort -m -S $_S, two sorted"     -m -S "$_S" -T tdir ext1s ext2s
    gsa "sort -m -u -S $_S"              -m -u -S "$_S" -T tdir ext1s ext2s ext1s
    gsa "sort -m -S $_S, unsorted"       -m -S "$_S" -T tdir ext1 ext2
    gsa "sort -c -S $_S, sorted"         -c -S "$_S" -T tdir ext1s
    gsa "sort -C -S $_S, unsorted"       -C -S "$_S" -T tdir ext1
    gsa "sort -cu -S $_S on duplicates"  -cu -S "$_S" -T tdir ext1s
done
# Past sixteen files GNU merges in groups of sixteen first, and so does kriya, in memory and on
# disk. ⚠ That cannot change the order, even over unsorted files under -u (a group's equal lines
# stay together); these pin the many-file path, not the grouping.
gsa "sort -m, 20 unsorted files"         -m mu00 mu01 mu02 mu03 mu04 mu05 mu06 mu07 mu08 mu09 mu10 mu11 \
                                            mu12 mu13 mu14 mu15 mu16 mu17 mu18 mu19
gsa "sort -m -u, 20 unsorted files"      -m -u mu00 mu01 mu02 mu03 mu04 mu05 mu06 mu07 mu08 mu09 mu10 mu11 \
                                            mu12 mu13 mu14 mu15 mu16 mu17 mu18 mu19
gsa "sort -m -S 1, 20 unsorted files"    -m -S 1 -T tdir mu00 mu01 mu02 mu03 mu04 mu05 mu06 mu07 mu08 mu09 \
                                            mu10 mu11 mu12 mu13 mu14 mu15 mu16 mu17 mu18 mu19
gsa "sort -m, 17 files"                  -m mu00 mu01 mu02 mu03 mu04 mu05 mu06 mu07 mu08 mu09 mu10 mu11 \
                                            mu12 mu13 mu14 mu15 mu16
# -c finds the same line buffer by buffer: GNU names it FILE:N, kriya "at line N".
_gl=$(LC_ALL=C sort -c ext1 2>&1 | sed -n 's/^sort: ext1:\([0-9]*\): disorder.*/\1/p')
_kl=$("$BIN" sort -c -S 1 -T tdir ext1 2>&1 | sed -n 's/^kriya sort: disorder at line \([0-9]*\)$/\1/p') || true
expect_eq "sort -c -S 1 names GNU's line" "$_gl" "$_kl"
printf 'b\na\n' > late
cat ext1s late > late_dis
_gl=$(LC_ALL=C sort -c late_dis 2>&1 | sed -n 's/^sort: late_dis:\([0-9]*\): disorder.*/\1/p')
_kl=$("$BIN" sort -c -S 1 -T tdir late_dis 2>&1 | sed -n 's/^kriya sort: disorder at line \([0-9]*\)$/\1/p') || true
expect_eq "sort -c -S 1, a disorder buffers in" "$_gl" "$_kl"
# A line longer than the budget grows the buffer rather than being cut, and one longer than a run
# reader's 64 KiB grows the reader.
python3 -c "print('z' * 20000); print('a' * 30000); print('m'); print('b' * 100000)" > longl
gsa "sort -S 1, lines longer than the budget"   -S 1 -T tdir longl
gsa "sort -c -S 1, lines longer than the budget" -c -S 1 -T tdir longl
gsa "sort -m -S 1, lines longer than the budget" -m -S 1 -T tdir longl longl
# `-o` may name an input: everything is read into runs before the output is opened.
cp ext1 own_ext
"$BIN" sort -S 1 -T tdir -o own_ext own_ext || true
expect_eq "sort -S 1 -o FILE FILE" "$(LC_ALL=C sort ext1 | md5sum)" "$(md5sum < own_ext)"
expect_eq "no temporary file is left in -T" "" "$(ls -A tdir)"
# Where the runs go: -T, round robin, else $TMPDIR, else /tmp; a failure is GNU's exit 2.
gsa "sort -T missing, fits in memory"    -T /nonexistent ext1
gsa "sort -S 1 -T missing"               -S 1 -T /nonexistent ext1
gsa "sort -S 1 -T . -T missing"          -S 1 -T tdir -T /nonexistent ext1
rc=0; TMPDIR=/nonexistent "$BIN" sort -S 1 ext1 > /dev/null 2>&1 || rc=$?
expect_eq "sort -S 1 with a missing \$TMPDIR" "2" "$rc"
rc=0; TMPDIR="$PWD/tdir" "$BIN" sort -S 1 ext1 > tmpdir.out 2>/dev/null || rc=$?
expect_eq "sort -S 1 under \$TMPDIR" "0 $(LC_ALL=C sort ext1 | md5sum)" "$rc $(md5sum < tmpdir.out)"
# GNU's -S: K M G T P E Z Y R Q (and g t) in 1024s, b for bytes, N% of memory, KiB alone; the
# largest of several; 2^64 and past too large; every refusal exit 2.
for _S in 1 1K 1k 1M 1g 1t 1T 1P 1E 15E 16E 1Z 1b 0 0b 1% 50% K 1KB 1KiB 1B 1c b % 1b% 1K% 1e3 " 1K" +1K "1K " \
          1.5K 0x10 99999999999999999999 18014398509481983 18014398509481984 18446744073709551615b x "" -1; do
    gsa "sort -S '$_S'" -S "$_S" ext2
done
gsa "sort -S twice, the larger kept"     -S 1 -S 64K -T tdir ext1
# ⚠ The budget changes no order, so the larger -S shows only where the smaller would need a run:
# 300 short lines fit 64 KiB and not 1 KiB, and -T names no directory.
head -n 300 ext1 > small300
gsa "sort -S 64K -S 1: the larger budget"  -S 64K -S 1 -T /nonexistent small300
gsa "sort -S 1 -S 64K: the larger budget"  -S 1 -S 64K -T /nonexistent small300

# --- 1.9.5: little memory, few descriptors, small disks ---------------------------
#
# ⛔ `sort` MAPPED ITS WHOLE BUDGET FIRST, 512 MiB, and failed on two lines where that much was refused:
# in a small machine, or under `ulimit -v`. Past that, a refused allocation was written through.
printf 'b\na\n' > two
low() { (ulimit -v 40000; shift; timeout 20 "$BIN" sort "$@") 2>/dev/null; }
expect_eq "sort in 40 MB"        "a b " "$(low x two | tr '\n' ' ')"
expect_eq "sort -m in 40 MB"     "b a b a " "$(low x -m two two | tr '\n' ' ')"
rc=0; low x -c two || rc=$?
expect_eq "sort -c in 40 MB"     "1" "$rc"
# ⛔ `-o` onto an input: that was emptied first, and a line of the OTHER file did not fit.
awk 'BEGIN { for (i = 0; i < 100000; i++) printf "%06d one\n", i }' > om; cp om om.was
{ echo '000000 a'; printf '050000 '; head -c 20000000 /dev/zero | tr '\0' y; echo; } > om.long
rc=0; low x -m -T tdir -o om om om.long || rc=$?
expect_eq "sort -m -o F F G, no memory for G: F is whole" "2 same" "$rc $(cmp om om.was && echo same)"
# ⚠ Two at a time, so that the last file is handed on from pass to pass.
for _f in "om two" "two om" "two two om" "two two two two om" "om two two two two" "om"; do
    cp om.was om; LC_ALL=C sort -m $_f > om.want
    "$BIN" sort -m --batch-size=2 -T tdir -o om $_f 2> /dev/null || true
    expect_eq "sort -m -o om $_f, two at a time" "same" "$(cmp om om.want && echo same)"
done
rm -f om om.*
awk 'BEGIN { for (i = 0; i < 500000; i++) print (i * 7919) % 1000 }' > half_m
_g=$(LC_ALL=C sort half_m | cksum)
expect_eq "sort in 40 MB, half a million lines"    "$_g" "$(low x -T tdir half_m | cksum)"
expect_eq "sort -m in 40 MB, half a million lines" "$(cat half_m two | LC_ALL=C sort -m - two | cksum)" \
    "$(cat half_m two | low x -T tdir -m - two | cksum)"
_g=$(LC_ALL=C sort -n half_m | cksum)
rc=0; low x -n half_m > low.out || rc=$?
expect_eq "sort -n in 40 MB, through \$TMPDIR"     "0 $_g" "$rc $(cksum < low.out)"
# ⛔ Runs enough that a merge has to read them back when memory is all taken: each reader's buffer had
# to grow at the first line across the end of a read, and `sort` stopped there with part of its output.
awk 'BEGIN { for (i = 0; i < 1500000; i++) print (i * 7919) % 1000003, "abcdefgh" }' > big_m
_g=$(LC_ALL=C sort big_m | cksum)
for _l in 18000 30000 40000 60000; do
    _k=$( (ulimit -v $_l; exec timeout 20 "$BIN" sort -T tdir big_m) 2>/dev/null | cksum)
    expect_eq "1,500,000 lines under ulimit -v $_l" "$_g" "$_k"
done
# ...and what it does run out of, it does before it empties the file it sorts in place.
awk 'BEGIN { for (i = 0; i < 300; i++) { n = 60000 + (i * 7919) % 140000; printf "%d ", (i * 31) % 97; printf "%" n "s\n", "x" } }' > long_m
_g=$(LC_ALL=C sort long_m | cksum); _gu=$(LC_ALL=C sort -u long_m | cksum)
for _l in 18000 24000 30000 36000 40000 60000; do
    for _a in "" "-u"; do
        for _f in big_m long_m; do
            cp $_f in_place; rc=0
            (ulimit -v $_l; exec timeout 20 "$BIN" sort $_a -T tdir -o in_place in_place) 2>/dev/null || rc=$?
            if [ $rc = 0 ]; then _w=$(LC_ALL=C sort $_a $_f | cksum); else _w=$(cksum < $_f); fi
            expect_eq "sort $_a -o F F under ulimit -v $_l ($_f), exit $rc" "$_w" "$(cksum < in_place)"
        done
    done
done
expect_eq "sort of lines past a read, 40 MB" "$_g" "$( (ulimit -v 40000; exec "$BIN" sort -T tdir long_m) 2>/dev/null | cksum)"
expect_eq "sort -u of lines past a read, 40 MB" "$_gu" "$( (ulimit -v 40000; exec "$BIN" sort -u -T tdir long_m) 2>/dev/null | cksum)"
rm -f big_m long_m in_place
# A line there is no memory for is an error, not a crash.
head -c 60000000 /dev/zero | tr '\0' x > huge
for _a in "" "-m" "-c"; do
    rc=0; low x $_a huge > /dev/null || rc=$?
    expect_eq "sort $_a, a line past memory" "2" "$rc"
done
rm -f huge low.out

# `sort` where the system call number $1, or $2 on aarch64, fails with the errno $3.
without() { python3 -c '
import ctypes, os, platform, struct, sys
n, err = int(sys.argv[2 if platform.machine() == "aarch64" else 1]), int(sys.argv[3])
prog = b"".join(struct.pack("HBBI", *i) for i in   # load the number; if it is n, the errno; else go on
                ((0x20, 0, 0, 0), (0x15, 0, 1, n), (6, 0, 0, 0x50000 | err), (6, 0, 0, 0x7fff0000)))
buf = ctypes.create_string_buffer(prog, len(prog))
arg = ctypes.create_string_buffer(struct.pack("HxxxxxxP", 4, ctypes.addressof(buf)))
libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(38, 1, 0, 0, 0) or libc.prctl(22, 2, arg, 0, 0): sys.exit(99)
os.execv(sys.argv[4], sys.argv[4:])' "$1" "$2" "$3" "$BIN" sort $4; }
rc=0; without 99 179 38 -C < /dev/null 2>/dev/null || rc=$?
if [ "$rc" -eq 0 ]; then
    # ⛔ THE BUDGET WAS 512 MiB ON ANY MACHINE, and Linux promises memory it does not have: with less than
    # that, a file of 70 MB had `sort` killed. Refused `sysinfo`, it takes the machine for one of 64 MiB,
    # and 8 of them for itself, which half a million lines do not fit.
    err=$(without 99 179 38 "-T /nonexistent half_m" 2>&1 >/dev/null) || true
    expect_eq "sort takes an eighth of memory" \
        "kriya sort: cannot create temporary file in /nonexistent: no such file or directory" "$err"
    expect_eq "sort on a small machine" "$(LC_ALL=C sort half_m | cksum)" \
        "$(without 99 179 38 "-T tdir half_m" | cksum)"
    # ⛔ AN OUTPUT FILE THAT COULD NOT BE LOOKED AT (`fstat`) was not emptied, so the end of what it had
    # held stayed, at exit 0; nor was it taken for an input, and `-m` read what it wrote, without end.
    seq 100 105 > unseen
    rc=0; without 262 79 5 "-o unseen two" || rc=$?
    expect_eq "sort -o FILE, FILE not looked at" "0 a b " "$rc $(tr '\n' ' ' < unseen)"
    printf '1\n3\n' > unseen; printf '2\n' > unseen2
    rc=0; (ulimit -f 1000; without 262 79 5 "-m -o unseen unseen unseen2") 2>/dev/null || rc=$?
    expect_eq "sort -m -o FILE FILE, not looked at" "0 1 2 3 " "$rc $(head -c 100 unseen | tr '\n' ' ')"
else
    echo "note: no seccomp here -- the cases with a failing system call are skipped"
fi

# ⛔ EACH RUN KEPT A DESCRIPTOR, so `-m` of a thousand files, or an external sort, ran out of them.
mkdir -p many
i=0
while [ $i -lt 120 ]; do
    if [ $((i % 5)) -eq 0 ]; then : > "many/f$i"; else printf '%s\n%s\n' $((i % 7)) $i > "many/f$i"; fi
    i=$((i + 1))
done
few() { (ulimit -n 20; timeout 20 "$BIN" sort "$@") 2>/dev/null; }
for _a in "" "-S 1" "-u -S 1" "--batch-size=2" "--batch-size=100"; do
    # shellcheck disable=SC2086
    expect_eq "sort -m $_a, 120 files and 20 descriptors" "$(LC_ALL=C sort -m $_a many/* | cksum)" \
        "$(few -T tdir -m $_a many/* | cksum)"
done
expect_eq "sort -S 1, 20 descriptors" "$(LC_ALL=C sort ext1 | cksum)" "$(few -T tdir -S 1 ext1 | cksum)"
# shellcheck disable=SC2046
expect_eq "sort of 300 files, 20 descriptors" "$(cat many/* many/* many/* | LC_ALL=C sort | cksum)" \
    "$(few many/* many/* many/* | cksum)"

# ⛔ `-m` COPIED ITS INPUTS FIRST, into memory or a temporary file, and needed room for all of them.
gsa "sort -m reads its files directly"         -m -S 1 -T /nonexistent ext1s ext2s
_k=$(yes a 2>/dev/null | timeout 5 "$BIN" sort -m - two 2>/dev/null | head -n 2 | tr '\n' ' ')
expect_eq "sort -m of input without an end"    "a a " "$_k"
gsa "sort -m, a file without its last newline" -m ext2 two ext2
for _a in "- two -" "two - -" "-"; do
    # shellcheck disable=SC2086
    expect_eq "sort -m $_a" "$(LC_ALL=C sort -m $_a < ext1s | cksum)" "$("$BIN" sort -m $_a < ext1s | cksum)"
done
# All but an input that is the output as well.
for _a in "-m -o own own ext2s" "-m -o own ext2s own two own" "-m -u -o own own own" "-m -S 1 -o own ext2s own" \
          "-o own own ext1" "-m -o own2 own two"; do
    cp ext1s own; ln -f own own2
    # shellcheck disable=SC2086
    LC_ALL=C sort $_a; _g=$(cksum < own)
    cp ext1s own; ln -f own own2
    # shellcheck disable=SC2086
    rc=0; timeout 20 "$BIN" sort $_a || rc=$?
    expect_eq "sort $_a" "0 $_g" "$rc $(cksum < own)"
done
cp ext1s own; LC_ALL=C sort -m own two >> own; _g=$(cksum < own)
cp ext1s own; rc=0; timeout 20 "$BIN" sort -m own two >> own || rc=$?
expect_eq "sort -m FILE two >> FILE" "0 $_g" "$rc $(cksum < own)"

# ⛔ `-c` READ UP TO 512 MiB BEFORE IT COMPARED two lines.
rc=0; { echo b; yes a 2>/dev/null; } | low x -C || rc=$?
expect_eq "sort -C of input without an end" "1" "$rc"

# ⛔ THE FILES WERE LOOKED AT ONE BY ONE, the output last: an hour's sort, and then no way to keep it.
mkfifo hold
sleep 8 > hold & _holder=$!
exec 3< hold
for _a in "-o /nonexistent/x" "- missing" "-m - missing" "-m -o . -"; do
    rc=0
    # shellcheck disable=SC2086
    timeout 2 "$BIN" sort $_a <&3 > /dev/null 2>&1 || rc=$?
    expect_eq "sort $_a does not wait for its input" "2" "$rc"
done
exec 3<&-
kill "$_holder" 2>/dev/null || true
wait "$_holder" 2>/dev/null || true
# A sort that fails leaves the output alone.
mkdir -p dir1
printf 'keep\n' > kept
for _i in missing dir1; do
    rm -f fresh
    expect_exit "sort -o of an input that is $_i" 2 "$BIN" sort -o kept two $_i
    expect_eq "sort -o of an input that is $_i: the file is kept" "keep" "$(cat kept)"
done
expect_exit "sort -o fresh missing" 2 "$BIN" sort -o fresh missing
expect_eq "sort -o fresh missing makes no file" "no" "$([ -e fresh ] && echo yes || echo no)"

# Where it went wrong is in the message, and the status is 2.
err=$("$BIN" sort -S 1 -T tdir -T /nonexistent ext1 2>&1 >/dev/null) || true
expect_eq "sort names the directory it cannot use" \
    "kriya sort: cannot create temporary file in /nonexistent: no such file or directory" "$err"
err=$( (trap '' XFSZ; ulimit -f 8; "$BIN" sort -S 64K -T tdir half_m 2>&1 >/dev/null) ) || true
expect_eq "sort names the directory that is full" \
    "kriya sort: write failed: a temporary file in tdir: file too large" "$err"
if [ -w /dev/full ]; then
    rc=0; err=$("$BIN" sort two 2>&1 >/dev/full) || rc=$?
    expect_eq "sort > /dev/full" "2 kriya sort: write error: no space left on device" "$rc $err"
    rc=0; err=$("$BIN" sort -m -o /dev/full two 2>&1) || rc=$?
    expect_eq "sort -o /dev/full" "2 kriya sort: /dev/full: no space left on device" "$rc $err"
fi

# ⛔ A RUN WAS CALLED kriya-sort.PID.N, and 1,000 names taken were too many. Now they are random.
mkdir -p taken
rc=0
sh -c 'i=0; while [ $i -lt 1000 ]; do : > taken/kriya-sort.$$.$i; i=$((i + 1)); done
       exec "$0" sort -S 1 -T taken ext1' "$BIN" > taken.out 2>/dev/null || rc=$?
expect_eq "sort, names taken in -T" "0 $(LC_ALL=C sort ext1 | cksum)" "$rc $(cksum < taken.out)"

expect_eq "no temporary file is left anywhere" "" "$(ls -A tdir; find . -name '*sort*' ! -path './taken/*' \
    ! -name sort_out ! -name '*sorted*')"

# Neither changes the output: --batch-size is how many files are merged at once.
for _a in "--parallel=1" "--parallel=8" "--parallel=0" "--parallel=x" "--parallel=" "--parallel=-1" "--parallel=1K" \
          "--batch-size=2" "--batch-size=16" "--batch-size=1" "--batch-size=0" \
          "--batch-size=x" "--batch-size=-2" "--batch-size=2x" "--batch-size=" "--parallel 2 --batch-size 3"; do
    # shellcheck disable=SC2086
    gsa "sort $_a" $_a -S 1 -T tdir ext1 ext2
done
# ⚠ Not GNU's answer: it makes room for that many threads and runs out of memory. Here the number is
# read and not used.
expect_exit "sort --parallel=99999999999999999999" 0 "$BIN" sort --parallel=99999999999999999999 two

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
