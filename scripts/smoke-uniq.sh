#!/bin/sh
# smoke-uniq.sh — behavioural test for `kriya uniq`.
#
# Compares output cell-by-cell against GNU `uniq` for every shipped
# flag combination, plus the comparison-key permutations (-f field
# skip, -s char skip, -w width cap, -i case fold). `difffuzz-uniq.py`
# draws combinations of all of it.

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

# --- fixtures ---
printf "alpha\nalpha\nbeta\ngamma\ngamma\ngamma\ndelta\n" > dups
printf "Apple\napple\nAPPLE\nBANANA\nbanana\n"             > cased
printf "1 alpha\n2 alpha\n3 beta\n4 beta\n5 gamma\n"      > fielded
printf "alpha\nalbatross\nbeta\nbeam\n"                   > widthed
printf "alpha\nalpha\nalpha\n"                            > all_same
printf "one\ntwo\nthree\n"                                > all_unique
printf ""                                                  > empty
printf "lonely"                                            > nonl  # no newline

# --- default ---
expect_eq "default dups"  "$(uniq dups)"            "$($BIN uniq dups)"
expect_eq "default cased" "$(uniq cased)"           "$($BIN uniq cased)"
expect_eq "default all-same" "$(uniq all_same)"     "$($BIN uniq all_same)"
expect_eq "default all-unique" "$(uniq all_unique)" "$($BIN uniq all_unique)"
expect_eq "default empty" "$(uniq empty)"           "$($BIN uniq empty)"
expect_eq "default nonl"  "$(uniq nonl)"            "$($BIN uniq nonl)"

# --- -c count ---
expect_eq "-c dups"       "$(uniq -c dups)"         "$($BIN uniq -c dups)"
expect_eq "-c all-same"   "$(uniq -c all_same)"     "$($BIN uniq -c all_same)"

# --- -d repeated only ---
expect_eq "-d dups"       "$(uniq -d dups)"         "$($BIN uniq -d dups)"
expect_eq "-d all-unique" "$(uniq -d all_unique)"   "$($BIN uniq -d all_unique)"

# --- -u unique only ---
expect_eq "-u dups"       "$(uniq -u dups)"         "$($BIN uniq -u dups)"
expect_eq "-u all-same"   "$(uniq -u all_same)"     "$($BIN uniq -u all_same)"

# --- -i ignore case ---
expect_eq "-i cased"      "$(uniq -i cased)"        "$($BIN uniq -i cased)"
expect_eq "-i -c cased"   "$(uniq -i -c cased)"     "$($BIN uniq -i -c cased)"

# --- -f field skip ---
expect_eq "-f 1 fielded"  "$(uniq -f 1 fielded)"    "$($BIN uniq -f 1 fielded)"
expect_eq "-f 2 fielded"  "$(uniq -f 2 fielded)"    "$($BIN uniq -f 2 fielded)"
expect_eq "-f 0 = default" "$(uniq -f 0 dups)"      "$($BIN uniq -f 0 dups)"

# --- -s char skip ---
printf "abc1\nabc2\nxyz1\n" > char_skip
expect_eq "-s 3 char skip" "$(uniq -s 3 char_skip)"  "$($BIN uniq -s 3 char_skip)"

# --- -w width ---
expect_eq "-w 3 widthed"   "$(uniq -w 3 widthed)"   "$($BIN uniq -w 3 widthed)"

# --- combined comparison flags ---
expect_eq "-f 1 -c"        "$(uniq -f 1 -c fielded)" "$($BIN uniq -f 1 -c fielded)"
expect_eq "-i -w 1 cased"  "$(uniq -i -w 1 cased)"   "$($BIN uniq -i -w 1 cased)"

# --- stdin ---
expect_eq "stdin"         "$(uniq < dups)"          "$($BIN uniq < dups)"

# --- two-operand: input output ---
$BIN uniq dups out_file
expect_eq "2-op out matches" "$(uniq dups)" "$(cat out_file)"

# --- -z NUL terminator (input AND output are NUL-separated) ---
printf 'a\0a\0b\0b\0c\0' > nul_input
nul=$($BIN uniq -z < nul_input | tr -dc '\0' | wc -c | tr -d ' ')
nl=$($BIN uniq -z < nul_input | tr -dc '\n' | wc -c | tr -d ' ')
# 3 distinct groups → 3 NUL terminators in output.
expect_eq "-z 3 NULs"     "3" "$nul"
expect_eq "-z 0 newlines" "0" "$nl"

# --- errors ---
expect_exit "missing"     1 "$BIN" uniq ghost
expect_exit "too many"    2 "$BIN" uniq a b c

# --- ⭐ --group / --all-repeated / -D ------------------------------------
#
# ⭐ These emit EVERY line of a group, not the representative N times. With
# `-f`/`-s`/`-w` the comparison key is a WINDOW, so lines in one group can
# differ outside it — `--group -f 1` on `x a / y a / z b` must print both
# `x a` AND `y a`. A test using identical lines could not tell the two
# implementations apart, so the fixture below has a group whose members differ.
printf 'a\na\nb\nc\nc\nc\nd\n' > grp.txt
printf 'x a\ny a\nz b\n'          > grpf.txt
printf 'A\na\nb\n'                > grpi.txt

g_same() {
    label=$1; shift
    grc=0; g=$(uniq "$@" 2>&1) || grc=$?
    krc=0; k=$("$BIN" uniq "$@" 2>&1) || krc=$?
    expect_eq "group: $label" "$g" "$k"
    expect_eq "group: $label (exit)" "$grc" "$krc"
}
g_same "--group bare"          --group grp.txt
g_same "--group=separate"      --group=separate grp.txt
g_same "--group=prepend"       --group=prepend grp.txt
g_same "--group=append"        --group=append grp.txt
g_same "--group=both"          --group=both grp.txt
g_same "--all-repeated bare"   --all-repeated grp.txt
g_same "--all-repeated=none"   --all-repeated=none grp.txt
g_same "--all-repeated=prepend" --all-repeated=prepend grp.txt
g_same "--all-repeated=separate" --all-repeated=separate grp.txt
g_same "-D short form"         -D grp.txt
# ⭐ The discriminating case: members of one group that are not byte-identical.
g_same "--group -f 1 keeps both" --group -f 1 grpf.txt
g_same "--group -i"            --group -i grpi.txt
g_same "-D -i"                 -D -i grpi.txt

# ⛔ Conflicts. GNU: "--group is mutually exclusive with -c/-d/-D/-u", and
# --all-repeated with -c is "meaningless". ⚠ `--all-repeated -d` and `-u` ARE
# accepted by GNU, so they must not be rejected here either.
for combo in "--group -c" "--group -d" "--group -u"; do
    rc=0; "$BIN" uniq $combo grp.txt >/dev/null 2>&1 || rc=$?
    expect_eq "group: $combo is refused" "2" "$rc"
done
rc=0; "$BIN" uniq --all-repeated -c grp.txt >/dev/null 2>&1 || rc=$?
expect_eq "group: --all-repeated -c is refused" "2" "$rc"
g_same "--all-repeated -d allowed" --all-repeated -d grp.txt
g_same "--all-repeated -u allowed" --all-repeated -u grp.txt

# ⛔ The two METHOD vocabularies OVERLAP but differ: --group takes
# separate|prepend|append|both, --all-repeated takes none|prepend|separate.
# `--group=none` and `--all-repeated=append` are errors in GNU, and rejecting by
# vocabulary rather than a shared list is what keeps that true.
for bad in "--group=none" "--group=bogus" "--all-repeated=append" "--all-repeated=both"; do
    rc=0; "$BIN" uniq "$bad" grp.txt >/dev/null 2>&1 || rc=$?
    expect_eq "group: $bad is refused" "2" "$rc"
    grc=0; uniq "$bad" grp.txt >/dev/null 2>&1 || grc=$?
    if [ "$grc" -ne 0 ]; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); echo "FAIL group: GNU should also refuse $bad" >&2
    fi
done

# ⚠ Separator placement is pinned at the boundaries, where leading/trailing
# rules actually show. A multi-group fixture cannot distinguish "before every
# group" from "between groups" for the FIRST group — a single-line input can.
printf 'a\n'     > g1.txt
printf ''        > g0.txt
printf 'a\nb\n'  > gu.txt
b_same() {
    label=$1; f=$2; shift 2
    g=$(uniq "$@" "$f" 2>&1 | od -An -c) || true
    k=$("$BIN" uniq "$@" "$f" 2>&1 | od -An -c) || true
    expect_eq "group edge: $label" "$g" "$k"
}
for m in separate prepend append both; do
    b_same "one line --group=$m"  g1.txt --group=$m
    b_same "empty in --group=$m"  g0.txt --group=$m
done
b_same "all-unique --all-repeated=prepend"  gu.txt --all-repeated=prepend
b_same "all-unique --all-repeated=separate" gu.txt --all-repeated=separate
b_same "--all-repeated=separate -u"         grp.txt --all-repeated=separate -u

# ⛔ An EMPTY method value is an error, not the default — GNU calls it
# "ambiguous argument ''". ⚠ And kriya does NOT accept GNU's unambiguous-prefix
# forms (`--group=sep`): ADR 0002 rules out prefix matching for names and, since
# 1.4.3, for their values too. Both directions pinned so neither drifts.
for bad in "--group=" "--all-repeated="; do
    rc=0; "$BIN" uniq "$bad" grp.txt >/dev/null 2>&1 || rc=$?
    expect_eq "group edge: $bad is refused" "2" "$rc"
    grc=0; uniq "$bad" grp.txt >/dev/null 2>&1 || grc=$?
    if [ "$grc" -ne 0 ]; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); echo "FAIL group edge: GNU should also refuse $bad" >&2
    fi
done
for pfx in "--group=sep" "--group=b" "--all-repeated=n"; do
    rc=0; "$BIN" uniq "$pfx" grp.txt >/dev/null 2>&1 || rc=$?
    expect_eq "group edge: $pfx refused (no prefix matching, ADR 0002)" "2" "$rc"
done

# --- 1.6.16: the counts saturate, and an empty one is refused ---------------
#
# ⛔ `-f`, `-s` and `-w` WRAPPED past 2^64 — `uniq -w 18446744073709551617`
# compared one byte, so `xa` and `xb` were one line — and an EMPTY value was
# skipped as if absent. GNU saturates a large count and refuses an empty one.
d16_same() {   # d16_same <label> <uniq args...>: GNU and kriya agree on bytes and exit
    _l=$1; shift
    _grc=0; uniq "$@" > d16_g.out 2>/dev/null || _grc=$?
    _krc=0; "$BIN" uniq "$@" > d16_k.out 2>/dev/null || _krc=$?
    if cmp -s d16_g.out d16_k.out && [ "$_grc" = "$_krc" ]; then PASS=$((PASS + 1))
    else FAIL=$((FAIL + 1)); printf 'FAIL %s: GNU exit %s, kriya exit %s\n' "$_l" "$_grc" "$_krc" >&2; fi
}
printf 'xa\nxb\nxb\nya\n' > d16_u
for _o in -f -s -w; do
    for _v in 9223372036854775807 9223372036854775808 18446744073709551616 18446744073709551617 \
              99999999999999999999 ' 1' '+1' 0; do
        d16_same "uniq $_o '$_v'" $_o "$_v" d16_u
    done
    for _v in '' -1 1x; do
        expect_exit "uniq $_o '$_v' refused" 2 "$BIN" uniq $_o "$_v" d16_u
        _grc=0; uniq $_o "$_v" d16_u >/dev/null 2>&1 || _grc=$?
        expect_eq "...and by GNU" "yes" "$([ "$_grc" != 0 ] && echo yes || echo no)"
    done
done
err=$("$BIN" uniq -f 1x d16_u 2>&1 >/dev/null || true)
expect_eq "uniq -f 1x diagnostic" "kriya uniq: 1x: invalid number of fields to skip" "$err"

# --- 1.9.5: lines of any length, and which lines are written ----------------
#
# ⛔ A LINE WAS CUT AT 65,535 BYTES, so two that differ after that were one. A reader's own block
# size is 65,536, so the lengths go across it.
u_same() {   # u_same <label> <input file> <uniq args...>
    _l=$1; _in=$2; shift 2
    _grc=0; LC_ALL=C uniq "$@" < "$_in" > u_g.out 2>/dev/null || _grc=$?
    _krc=0; "$BIN" uniq "$@" < "$_in" > u_k.out 2>/dev/null || _krc=$?
    if cmp -s u_g.out u_k.out && [ "$_grc" = "$_krc" ]; then PASS=$((PASS + 1))
    else FAIL=$((FAIL + 1)); printf 'FAIL %s: GNU exit %s, kriya exit %s\n' "$_l" "$_grc" "$_krc" >&2; fi
}
for _n in 65535 65536 65537 70000 200000; do
    _s=$(head -c "$_n" /dev/zero | tr '\0' q)
    printf 'a\n%sx\n%sx\n%sy\n%s\nz\nz\n' "$_s" "$_s" "$_s" "$_s" > long.txt
    u_same "uniq, a $_n-byte line"     long.txt
    u_same "uniq -u, a $_n-byte line"  long.txt -u
    u_same "uniq -D, a $_n-byte line"  long.txt -D
    u_same "uniq -cz, a $_n-byte line" long.txt -cz
done
LC_ALL=C uniq long.txt u_g.out
"$BIN" uniq long.txt u_k.out
expect_eq "long lines to an OUTPUT" "same" "$(cmp -s u_g.out u_k.out && echo same || echo different)"

# ⛔ `-D -u` LEAVES OUT THE LAST LINE of each group; it left out the first. Lines that are the same
# byte for byte cannot tell the two apart, so these differ outside the key.
printf 'x a\ny a\nz a\nz b\nz c\nw c\n' > du.txt
printf 'A\na\nb\nC\nc\n'                > dui.txt
for _m in "" =none =separate =prepend; do
    u_same "-D -u, --all-repeated$_m"  du.txt  -f1 --all-repeated$_m -u
    u_same "-u before --all$_m"        du.txt  -u -f1 --all-repeated$_m
    u_same "-iu --all-repeated$_m"     dui.txt -iu --all-repeated$_m
    u_same "--all-repeated$_m"         du.txt  -f1 --all-repeated$_m
done
u_same "-D -u"                         du.txt  -D -u -f1
u_same "-D -u -d"                      du.txt  -D -u -d -f1

# -D is --all-repeated without a METHOD, and the last one given decides.
u_same "--all-repeated=separate -D"        grp.txt --all-repeated=separate -D
u_same "-D --all-repeated=separate"        grp.txt -D --all-repeated=separate
u_same "=separate then bare"               grp.txt --all-repeated=separate --all-repeated
u_same "--group=both, then --group"        grp.txt --group=both --group
u_same "--group, then --group=both"        grp.txt --group --group=both
expect_exit "a bad METHOD before a good one" 2 "$BIN" uniq --group=bogus --group grp.txt
# ⛔ So does the last count, but a bad one before it was taken without a word.
for _a in "-f x -f1" "-s x -s1" "-w x -w 1" "--skip-fields=-1 -f 1" "-f 1 -f x"; do
    # shellcheck disable=SC2086
    expect_exit "uniq $_a" 2 "$BIN" uniq $_a fielded
done
for _a in "-f 9 -f1" "-s 9 -s 0" "-w 1 -w 9 -f 1"; do
    # shellcheck disable=SC2086
    u_same "uniq $_a" fielded $_a
done

# A newline separates fields, and under -z a line can hold one.
printf 'a\nx\0b\nx\0c\ny\0' > fnl.txt
u_same "-z -f1, fields parted by a newline" fnl.txt -z -f1

# ⛔ NOTHING IS OPENED UNTIL THE OPTIONS ARE KNOWN TO BE GOOD: each of these left OUTPUT empty.
for _bad in --group=bogus --group= --all-repeated=append "--group -c" "-c -D" "-f x" "-w ''"; do
    printf 'precious\n' > keep.out
    rc=0; eval "\"\$BIN\" uniq $_bad dups keep.out" >/dev/null 2>&1 || rc=$?
    expect_eq "uniq $_bad leaves OUTPUT alone" "2 precious" "$rc $(cat keep.out)"
done

# ⛔ `-` AS OUTPUT IS STANDARD OUTPUT: it was a file named `-`.
expect_eq "uniq IN -"            "$(uniq dups)" "$("$BIN" uniq dups -)"
expect_eq "uniq - - < IN"        "$(uniq dups)" "$("$BIN" uniq - - < dups)"
expect_eq "no file named -"      "no" "$([ -e ./- ] && echo yes || echo no)"
"$BIN" uniq dups ./-
expect_eq "./- is a file"        "$(uniq dups)" "$(cat ./-)"
rm -f ./-

# ⛔ A FAILED WRITE ENDS THE RUN, whatever is left to read, and names the OUTPUT it was for.
# ⚠ Where SIGPIPE is ignored, as on a GitHub runner, `yes` says "Broken pipe" itself.
if [ -w /dev/full ]; then
    # Groups of two and of one, so that every form has something to write.
    for _o in "" -c -d -u -D --group; do
        rc=0; err=$(timeout 10 sh -c 'yes "$0" 2>/dev/null | "$@" >/dev/full' "$(printf 'a\na\nb')" "$BIN" uniq $_o 2>&1) || rc=$?
        expect_eq "uniq $_o to a full disk" "1 kriya uniq: write error: no space left on device" "$rc $err"
    done
    rc=0; err=$(seq 200000 | timeout 10 "$BIN" uniq - /dev/full 2>&1) || rc=$?
    expect_eq "uniq to a full OUTPUT" "1 kriya uniq: /dev/full: no space left on device" "$rc $err"
fi

# A read error names what was read.
rc=0; err=$("$BIN" uniq "$WORK" 2>&1) || rc=$?
expect_eq "uniq DIR" "1 kriya uniq: $WORK: is a directory" "$rc $err"
rc=0; err=$("$BIN" uniq < "$WORK" 2>&1) || rc=$?
expect_eq "uniq < DIR" "1 kriya uniq: '(stdin)': is a directory" "$rc $err"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
