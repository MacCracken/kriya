#!/bin/sh
# smoke-find.sh — behavioural test for `kriya find`.
#
# Compares kriya find against GNU find cell-by-cell across the shipped
# predicate set + operators + actions.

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
        printf 'FAIL %s:\nexpected: %s\ngot:      %s\n' "$1" "$2" "$3" >&2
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

# Sort outputs before compare — find's traversal order is not specified.
compare_sorted() {
    name=$1
    args=$2
    mine=$(eval "$BIN find $args" | sort)
    gnu=$( eval "find $args" | sort)
    expect_eq "$name" "$gnu" "$mine"
}

# --- fixture tree ---
mkdir -p tree/a tree/b tree/a/deep
echo small   > tree/small.txt
echo medium  > tree/a/medium.log
:            > tree/a/empty.txt
seq 1 100    > tree/a/deep/big.txt
mkdir tree/empty_dir
ln -s small.txt tree/a/lnk
touch -d '2 days ago' tree/old.txt
touch -d '1 minute ago' tree/recent.txt

# --- default action: print tree ---
compare_sorted 'default print'       'tree'
compare_sorted 'subdir start'        'tree/a'

# --- -type ---
compare_sorted '-type f'             'tree -type f'
compare_sorted '-type d'             'tree -type d'
compare_sorted '-type l'             'tree -type l'

# --- -name (glob) ---
compare_sorted '-name *.txt'         "tree -name '*.txt'"
compare_sorted '-name *.log'         "tree -name '*.log'"
compare_sorted '-name [se]*'         "tree -name '[se]*'"
compare_sorted '-name ?ig.txt'       "tree -name '?ig.txt'"
compare_sorted '-name no-match'      "tree -name 'zzzzz'"

# --- size ---
compare_sorted '-size 0c'            'tree -size 0c'
compare_sorted '-size +5c'           'tree -size +5c'
compare_sorted '-size -10c'          'tree -size -10c'
compare_sorted '-size +1c default block' 'tree -size +0'

# --- -empty ---
compare_sorted '-empty'              'tree -empty'

# --- -newer ---
compare_sorted '-newer ref'          'tree -newer tree/old.txt'

# --- -mtime ---
compare_sorted '-mtime +1'           'tree -mtime +1'
compare_sorted '-mtime -1'           'tree -mtime -1'

# --- depth limits ---
compare_sorted '-maxdepth 1'         'tree -maxdepth 1'
compare_sorted '-maxdepth 0'         'tree -maxdepth 0'
compare_sorted '-mindepth 2'         'tree -mindepth 2'
compare_sorted '-maxdepth 2 -type f' 'tree -maxdepth 2 -type f'

# --- operators ---
compare_sorted 'AND implicit'        "tree -type f -name '*.txt'"
compare_sorted '-a explicit'         "tree -type f -a -name '*.txt'"
compare_sorted '-o alternation'      "tree -name '*.log' -o -name '*.txt'"
compare_sorted '! invert'            "tree ! -type f"
compare_sorted '-not invert'         "tree -not -type d"
compare_sorted 'parens'              "tree '(' -type f -o -type l ')'"

# --- actions ---
compare_sorted '-print explicit'     'tree -type f -print'

# -print0: compare via od since the separator is NUL.
mine=$($BIN find tree -type f -print0 | od -An -c | tr -s ' ')
gnu=$( find tree -type f -print0 | od -An -c | tr -s ' ')
expect_eq '-print0' "$gnu" "$mine"

# -exec — `echo hit {}` via PATH-resolved echo, sorted output.
mine=$($BIN find tree -type f -exec echo hit {} \; | sort)
gnu=$( find tree -type f -exec echo hit {} \; | sort)
expect_eq '-exec echo {}' "$gnu" "$mine"

mine=$($BIN find tree -name '*.txt' -exec wc -l {} \; | sort)
gnu=$( find tree -name '*.txt' -exec wc -l {} \; | sort)
expect_eq '-exec wc -l' "$gnu" "$mine"

# -L follow symlinks: lnk → small.txt (regular file).
mine=$($BIN find -L tree -type f | sort)
gnu=$(  find -L tree -type f | sort)
expect_eq '-L type f follows' "$gnu" "$mine"

# Multiple start paths.
compare_sorted 'multi-start'         'tree/a tree/empty_dir'

# --- error / exit codes ---
expect_exit 'no operand defaults to .' 0 "$BIN" find -maxdepth 0
expect_exit 'unknown predicate'        2 "$BIN" find tree -frobnicate
expect_exit 'bad -size'                2 "$BIN" find tree -size abc
expect_exit 'missing -exec ;'          2 sh -c "$BIN find tree -exec echo"
expect_exit 'missing start path'       1 "$BIN" find /no/such/path
expect_exit '-H accepted (1.7.1)'      0 "$BIN" find -H tree

# --- -exec {} expansion is sized exactly (v1.1.11) ----------------------
# ⛔ The rebuild buffer was `tlen + plen * 4`, silently assuming at most four
# `{}` in one token. A fifth ran the loop past the allocation: kriya emitted four
# copies of the path, a truncated fifth, then bytes from the ADJACENT HEAP OBJECT
# (its own cached PATH) — a heap disclosure straight into the child's argv.
# Compared against GNU, which is the oracle for the expected text.
mkdir -p brace/a_reasonably_long_directory_name
touch brace/a_reasonably_long_directory_name/target_file.txt

for n in 1 2 4 5 8 20; do
    tok=$(awk -v n="$n" 'BEGIN{s="{}"; for(i=1;i<n;i++) s=s "-{}"; print s}')
    k=$("$BIN" find brace -name 'target*' -exec echo "$tok" \; 2>&1)
    g=$(find      brace -name 'target*' -exec echo "$tok" \; 2>&1)
    expect_eq "-exec with $n {} matches GNU" "$g" "$k"
done

# plen < 2 makes the per-occurrence delta NEGATIVE (the result is shorter than
# the token) — the arithmetic has to stay correct there too.
mkdir -p br2
touch br2/x
k=$(cd br2 && "$BIN" find . -name x -exec echo 'A{}B{}C{}D{}E{}F' \; 2>&1)
g=$(cd br2 && find      . -name x -exec echo 'A{}B{}C{}D{}E{}F' \; 2>&1)
expect_eq "-exec with a short path matches GNU" "$g" "$k"

# --- -exec no longer swallows the child's stderr (v1.2.2) ---
# ⛔ `find rot -name '*.tmp' -exec rm {} \;` on an unwritable directory printed
# NOTHING and exited 0 while deleting nothing — a cleanup job reporting complete
# success having done nothing at all. stdlib `exec_env` dup2s /dev/null onto
# fd 2; kriya now forks and execs itself with fds 0/1/2 inherited.
mkdir -p gag && touch gag/x.tmp gag/y.tmp && chmod 555 gag
kerr=$("$BIN" find gag -name '*.tmp' -exec rm {} \; 2>&1 | sort | tr '\n' '|')
chmod 755 gag && rm -f gag/*.tmp && touch gag/x.tmp gag/y.tmp && chmod 555 gag
gerr=$(find      gag -name '*.tmp' -exec rm {} \; 2>&1 | sort | tr '\n' '|')
chmod 755 gag
expect_eq "-exec child stderr matches GNU" "$gerr" "$kerr"
case "$kerr" in
    *"Permission denied"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL -exec stderr was swallowed: [%s]\n" "$kerr" >&2 ;;
esac

# A command that cannot be executed is reported, not silently treated as false.
expect_exit "-exec missing command -> 1" 1 "$BIN" find gag -name '*.tmp' -exec ./nosuchcmd {} \;

# --- ⭐ -regex / -iregex / -regextype, against GNU ------------------------
#
# ⛔ kriya's DEFAULT DIALECT IS POSIX BRE; GNU's is EMACS. They disagree on the
# characters people actually reach for — `-regex '.*a+b'` is one-or-more under
# GNU and a LITERAL PLUS here — so the cases below use patterns valid in BOTH,
# and the dialect divergence is asserted separately as a named refusal rather
# than pretended away. See ADR 0005.
#
# ⭐ The pattern matches the WHOLE PATH AS WRITTEN, anchored both ends: `find .`
# yields `./aab.c` with the leading `./` included, so `-regex 'aab'` finds
# nothing. That is GNU's behaviour, verified.
mkdir -p rx/sub
: > rx/aab.c; : > rx/sub/x.c

rx_same() {
    label=$1; shift
    g=$(cd rx && find "$@" 2>&1 | sort); k=$(cd rx && "$BIN" find "$@" 2>&1 | sort)
    expect_eq "regex: $label" "$g" "$k"
}
rx_same "whole path"              . -regex '.*aab.*'
rx_same "substring does not match" . -regex 'aab'
rx_same "anchored literal"        . -regex '\./aab\.c'
rx_same "leading ./ is part of it" . -regex 'aab\.c'
rx_same "-iregex folds"           . -iregex '.*AAB.*'
rx_same "posix-basic explicit"    . -regextype posix-basic -regex '.*aab.*'
rx_same "posix-extended"          . -regextype posix-extended -regex '.*aab.*'
rx_same "ERE + quantifier"        . -regextype posix-extended -regex '\./a+b\.c'
rx_same "ERE longest alternative" . -regextype posix-extended -regex '\./(a|aab|s)(\.c|ub/x\.c)?'
rx_same "BRE \\+ and \\|"         . -regextype posix-basic -regex '\./\(a\+b\|sub\)\(\.c\)\?'
rx_same "BRE backreference"       . -regextype posix-basic -regex '\./\(.\)\1.*'
rx_same "BRE \\w"                 . -regextype posix-basic -regex '\./\w*'
rx_same "combined with -type"     . -regex '.*\.c' -type f
rx_same "negated"                 . -type f ! -regex '.*aab.*'

# ⛔ `-iregex` WITH A BRACKET EXPRESSION — the 1.4.5 bug. `-iregex` folds the
# SUBJECT to lower case, and the pattern was folded alongside it. That is right
# for literal bytes and wrong for a bracket expression, which is a SET rather
# than a byte: lower-casing the text `[[:upper:]]` leaves it unchanged, so
# against a lower-cased subject it matched NOTHING where GNU matches every
# path. ⚠ `grep -i` had the identical bug; the fix is shared in
# `src/lib/icase.cyr` precisely so the two cannot drift apart again.
: > rx/MiXeD.c

# ⛔ `-regextype posix-basic` IS PINNED ON EVERY CASE BELOW, and it is not
# decoration. GNU's DEFAULT dialect is `findutils-default` (emacs-flavoured) and
# its support for POSIX character classes changed between the two findutils
# releases kriya must satisfy:
#
#   findutils 4.9.0 (ubuntu-24.04, what CI runs):
#       find . -regex '.*[[:alpha:]].*'                       -> nothing
#       find . -regextype posix-basic -regex '.*[[:alpha:]].*' -> every path
#   findutils 4.11.0 (this box): both forms match every path.
#
# ⚠ So the class is not implemented at all in 4.9's default dialect — with or
# without `-i`, which is what proves this is a DIALECT gap and not a
# case-folding difference. An earlier version of this block compared kriya's
# default (POSIX BRE, per ADR 0005) against GNU's default (emacs) and passed
# here while failing on CI. ⭐ Pinning costs no kriya coverage: kriya's default
# IS posix-basic, so `-regextype posix-basic` exercises the identical path.
RXB="-regextype posix-basic"
rx_same "-iregex [[:upper:]]"     . $RXB -iregex '.*[[:upper:]].*'
rx_same "-iregex [[:lower:]]"     . $RXB -iregex '.*[[:lower:]].*'
rx_same "-iregex range lower"     . $RXB -iregex '.*[a-c].*'
rx_same "-iregex range upper"     . $RXB -iregex '.*[A-C].*'
rx_same "-iregex negated class"   . $RXB -iregex '.*[^[:upper:]].*'
rx_same "-iregex ERE class"       . -regextype posix-extended -iregex '.*[[:upper:]].*'
# ⚠ The control: plain `-regex` must be unaffected, or a bug there would hide
# behind the `-iregex` assertions above.
rx_same "-regex [[:upper:]] control" . $RXB -regex '.*[[:upper:]].*'

# ⛔ REGRESSION GUARD — GNU `find` IS NOT GNU `grep`, and 1.4.5 briefly assumed
# it was. `find -iregex` goes through glibc `regcomp` with `RE_ICASE`; `grep`
# uses its own bundled matcher; the two implement DIFFERENT range rules, so
# sharing one rewriter without a mode bit silently broke four mixed-case cases
# that had agreed with GNU since the predicate shipped:
#
#   grep -i '[b-B]'           matches NOTHING
#   find  -iregex '.*[b-B].*' matches `b` AND `B`
#   grep -i '[Z-a]'           is an ERROR, exit 2
#   find  -iregex '.*[Z-a].*' is silently empty, exit 0 — find has NO error
#                             path for a bracket expression at all
#
# glibc's rule, verified exact over all 7,744 printable-endpoint ranges: a byte
# `c` is in `[x-y]` iff `toupper(x) <= toupper(c) <= toupper(y)`. ⚠ None of
# these cases involves a character class, so the class assertions above cannot
# catch a regression here — they need their own block.
: > rx/bB.c
rx_same "-iregex [b-B] mixed range"  . $RXB -iregex '.*[b-B].*'
rx_same "-iregex [a-B] mixed range"  . $RXB -iregex '.*[a-B].*'
rx_same "-iregex [A-c] mixed range"  . $RXB -iregex '.*[A-c].*'
rx_same "-iregex [B-{] translation"  . $RXB -iregex '.*[B-{].*'
rx_same "-iregex [=b=] (1.9.5)"      . $RXB -iregex '.*[[=b=]].*'
rx_same "-iregex [.b.]-c (1.9.5)"    . -regextype posix-extended -iregex '.*[[.b.]-c].*'

# ⚠ Compared by EXIT CLASS, not by output: both refuse these, but the wording
# differs ("find: failed to compile ..." vs "kriya find: -iregex has an invalid
# range end") and the message is not the thing under test.
# ⛔ These two are the cases that separate the DIALECTS: under `posix-basic`
# GNU refuses them, and under its emacs default GNU accepts them and matches
# nothing. kriya's default dialect is POSIX BRE, so posix-basic is the honest
# comparison — measuring against the emacs default is what made an earlier
# reading of this call it a regression.
# ⚠ Compared as REFUSED-or-NOT, never as a raw exit code. GNU `find` uses 1 for
# a fatal error and kriya uses 2 for a usage error (ADR 0008), a deliberate
# pre-existing divergence — and `find` returns 0 when it simply matches nothing,
# so any non-zero status here IS the refusal.
rx_rc() {
    label=$1; shift
    grc=0; (cd rx && find "$@") >/dev/null 2>&1 || grc=$?
    krc=0; (cd rx && "$BIN" find "$@") >/dev/null 2>&1 || krc=$?
    [ "$grc" -ne 0 ] && grc=refused || grc=ok
    [ "$krc" -ne 0 ] && krc=refused || krc=ok
    expect_eq "regex: $label" "$grc" "$krc"
}
rx_rc "-iregex [Z-a] refused" . $RXB -iregex '.*[Z-a].*'
rx_rc "-iregex [W-b] refused" . $RXB -iregex '.*[W-b].*'
rx_rc "-iregex [b-B] accepted" . $RXB -iregex '.*[b-B].*'
rx_same "no match at all"         . -regex '.*zzz.*'

# ⛔ `-regextype emacs` is REFUSED BY NAME. GNU's default and its emacs type
# read `a+` as one-or-more; kriya's engines are POSIX (ADR 0005), where an
# unescaped `+` is a literal. Silently aliasing emacs to BRE would return
# different files with no diagnostic.
rc=0; "$BIN" find rx -regextype emacs -regex 'x' >/dev/null 2>&1 || rc=$?
expect_eq "regex: -regextype emacs refused" "2" "$rc"
err=$("$BIN" find rx -regextype emacs -regex 'x' 2>&1 >/dev/null || true)
case "$err" in
    *"posix-basic"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL regex: refusal does not name what IS supported: %s\n" "$err" >&2 ;;
esac
rc=0; "$BIN" find rx -regex >/dev/null 2>&1 || rc=$?
expect_eq "regex: missing argument is a usage error" "2" "$rc"

# --- -user / -group / -uid / -gid / -nouser / -nogroup (1.5.0) ----------
#
# ⛔ Runtime comparisons against GNU, never literals: the test user's name and
# uid differ between this box and CI. ⚠ `rx_same` already compares kriya's and
# GNU's output for the same argv, which is exactly the shape needed.
mkdir -p ownerdir && : > ownerdir/f1 && : > ownerdir/f2
ME_U=$(id -un); ME_G=$(id -gn); ME_UI=$(id -u); ME_GI=$(id -g)
own_same() {
    label=$1; shift
    g=$(cd ownerdir && find "$@" 2>&1 | sort)
    k=$(cd ownerdir && "$BIN" find "$@" 2>&1 | sort)
    expect_eq "owner: $label" "$g" "$k"
}
own_same "-user NAME"        . -user "$ME_U"
own_same "-group NAME"       . -group "$ME_G"
own_same "-uid N"            . -uid "$ME_UI"
own_same "-gid N"            . -gid "$ME_GI"
# ⚠ `-user` accepts a NUMBER too, and resolves it as a NAME first when both
# readings are possible — with a user literally named `4242` at uid 7777,
# `find -user 4242` matches the uid-7777 files. That fixture needs privileges,
# so the container run covers it; this only pins the numeric fallback.
own_same "-user accepts a UID"  . -user "$ME_UI"
own_same "-group accepts a GID" . -group "$ME_GI"
own_same "-nouser"           . -nouser
own_same "-nogroup"          . -nogroup
own_same "-user with -type"  . -user "$ME_U" -type f
own_same "negated -user"     . ! -user "$ME_U"

# ⚠ Refusal compared as refused-or-not: GNU exits 1 and kriya exits 2 for a
# usage error (ADR 0008), a deliberate pre-existing divergence.
for badarg in nosuchuser___x; do
    grc=0; (cd ownerdir && find . -user "$badarg") >/dev/null 2>&1 || grc=$?
    krc=0; (cd ownerdir && "$BIN" find . -user "$badarg") >/dev/null 2>&1 || krc=$?
    [ "$grc" -ne 0 ] && grc=refused || grc=ok
    [ "$krc" -ne 0 ] && krc=refused || krc=ok
    expect_eq "owner: -user $badarg refused" "$grc" "$krc"
done
rc=0; (cd ownerdir && "$BIN" find . -user) >/dev/null 2>&1 || rc=$?
expect_eq "owner: -user with no argument is a usage error" "2" "$rc"

# --- 1.6.16: no number wraps, and -size counts in its unit -------------------
#
# ⛔ `-maxdepth`, `-mindepth`, `-uid`, `-gid`, `-mmin`, `-mtime` and `-size` all
# WRAPPED past 2^64 — `-mmin -18446744073709551617` asked for "under a minute".
# ⛔ And `-size` compared BYTES for `k`, `M` and `G`, so `-size -1M` matched every
# file under a megabyte. GNU rounds the file's size up to the unit: `-size -1M` is
# only the empty files, and `-size 1k` includes a one-byte file.
mkdir -p d16s d16d/a/b
# ⚠ OLD mtimes, or the time cases cannot tell a huge `-mmin -N` from the
# wrapped "under one minute": a file made a moment ago is under a minute old.
touch -t 202001010000 d16d d16d/a d16d/a/b
: > d16s/s0
head -c 1 /dev/zero > d16s/s1
head -c 1024 /dev/zero > d16s/s1024
head -c 1025 /dev/zero > d16s/s1025
head -c 2048 /dev/zero > d16s/s2048
head -c 1048577 /dev/zero > d16s/s1m1
for _a in "-size -1M" "-size 1M" "-size +1M" "-size -1k" "-size 1k" "-size 2k" "-size -2k" \
          "-size 1" "-size 2" "-size -3" "-size 1025c" "-size +1024c" "-size -1G" "-size 1G" \
          "-size 0" "-size +0" "-size 0c" "-size -1"; do
    # shellcheck disable=SC2086
    compare_sorted "find $_a" "d16s -type f $_a"
done
for _a in "-mmin -18446744073709551617" "-mmin +18446744073709551617" "-mtime -99999999999999999999" \
          "-mtime +9223372036854775808" "-maxdepth 2147483647" "-mindepth 2147483647" "-maxdepth 1"; do
    # shellcheck disable=SC2086
    compare_sorted "find $_a" "d16d $_a"
done
for _a in "-maxdepth 2147483648" "-mindepth 2147483648" "-maxdepth 18446744073709551617" \
          "-mindepth 18446744073709551617" "-uid 18446744073709551617" "-gid 18446744073709551617" \
          "-user 4294967296" "-group 4294967296" "-user 18446744073709551617" \
          "-size -18446744073709551617c" "-size 99999999999999999999k"; do
    # shellcheck disable=SC2086
    expect_exit "find $_a refused" 2 "$BIN" find d16d $_a
    _grc=0
    # shellcheck disable=SC2086
    find d16d $_a >/dev/null 2>&1 || _grc=$?
    expect_eq "...and by GNU" "yes" "$([ "$_grc" != 0 ] && echo yes || echo no)"
done

# --- 1.7.0: -exec … {} + ---------------------------------------------------
#
# ⭐ ONE COMMAND PER BATCH, counted as GNU's `buildcmd` counts: strlen + 1 per
# argument, the command's own words included, up to 131,072 bytes. It was
# refused ("missing ';'") until 1.7.0. `xp_same` compares the SORTED output and
# the exit status: the order of paths inside a batch is the walk's.
xp_same() {
    _n=$1; shift
    _k=0; timeout 60 "$BIN" find "$@" 2>/dev/null | sort > xp_k.out || true
    timeout 60 "$BIN" find "$@" >/dev/null 2>&1 || _k=$?
    _g=0; find "$@" 2>/dev/null | sort > xp_g.out || true
    find "$@" >/dev/null 2>&1 || _g=$?
    if cmp -s xp_k.out xp_g.out && [ "$_k" = "$_g" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: GNU exit %s, kriya exit %s, output %s\n' "$_n" "$_g" "$_k" \
            "$(cmp -s xp_k.out xp_g.out && echo same || echo differs)" >&2
    fi
}
mkdir -p x17/sub && touch x17/a x17/b x17/sub/c
xp_same "-exec echo {} +"              x17 -exec echo {} +
xp_same "initial arguments"            x17 -exec echo X {} +
xp_same "with a test before it"        x17 -name a -exec echo {} +
xp_same "nothing matches: no command"  x17 -name zzz -exec echo {} +
xp_same "{} + then another test"       x17 -exec echo {} + -name a
xp_same "two batches"                  x17 -exec echo A {} + -exec echo B {} +
xp_same "; and + together"             x17 -exec echo {} ';' -exec echo {} +
xp_same "{} + -o -print"               x17 -exec echo {} + -o -print
# The predicate is TRUE whatever the command does; its failure is the exit status.
xp_same "a failing command, exit 1"    x17 -exec false {} +
xp_same "...and -print still prints"   x17 -exec false {} + -print
xp_same "exit 3 is a failure"          x17 -exec sh -c 'exit 3' sh {} +
xp_same "killed by a signal"           x17 -exec sh -c 'kill -9 $$' sh {} +
xp_same "not found"                    x17 -exec nosuch-cmd-1-7-0 {} +
xp_same "no command word: {} runs"     x17 -exec {} +
# ⚠ `+` ends the command ONLY straight after a bare `{}` (GNU 4.10's rule);
# otherwise it is an argument and a `;` is still owed.
xp_same "a + that is data"             x17 -name a -exec echo + ';'
for _a in "-exec echo {} Y +" "-exec echo {}x +" "-exec echo x{} +" "-exec echo +" \
          "-exec +" "-exec echo {} {} +" "-exec sh -c 'echo {}' sh {} +"; do
    # shellcheck disable=SC2086
    eval "expect_exit \"find $_a refused\" 2 \"$BIN\" find x17 $_a"
    _grc=0
    eval "find x17 $_a" >/dev/null 2>&1 || _grc=$?
    expect_eq "...and by GNU" "yes" "$([ "$_grc" != 0 ] && echo yes || echo no)"
done
# Order: a batch runs when it fills, and whatever is left after the walk, in
# expression order — after `-print`'s lines.
expect_eq "batches after -print" "$(find x17 -exec echo {} + -print | tail -1 | wc -w)" \
    "$("$BIN" find x17 -exec echo {} + -print | tail -1 | wc -w)"
expect_eq "A before B" "$(find x17 -exec echo A {} + -exec echo B {} + | cut -c1)" \
    "$("$BIN" find x17 -exec echo A {} + -exec echo B {} + | cut -c1)"
# ⭐ THE BATCH SIZES ARE GNU's: 25,000 same-length paths, in a pinned environment
# (the environment is part of the ceiling).
mkdir -p x17b && (cd x17b && seq -f 'f%08g' 1 25000 | xargs touch)
for _v0 in sh sh-with-a-long-argv0-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; do
    expect_eq "batch sizes, argv0 $_v0" \
        "$(env -i PATH=/usr/bin:/bin find x17b -type f -exec sh -c 'echo $#' $_v0 {} + | tr '\n' ' ')" \
        "$(env -i PATH=/usr/bin:/bin "$BIN" find x17b -type f -exec sh -c 'echo $#' $_v0 {} + | tr '\n' ' ')"
done
expect_eq "two -exec + batches interleave" \
    "$(env -i PATH=/usr/bin:/bin find x17b -type f -exec sh -c 'echo A$#' sh {} + -exec sh -c 'echo B$#' sh {} + | tr '\n' ' ')" \
    "$(env -i PATH=/usr/bin:/bin "$BIN" find x17b -type f -exec sh -c 'echo A$#' sh {} + -exec sh -c 'echo B$#' sh {} + | tr '\n' ' ')"
# Every path arrives, once.
expect_eq "25,000 paths, each once" "25000" \
    "$("$BIN" find x17b -type f -exec sh -c 'for f; do echo "$f"; done' sh {} + | sort -u | wc -l)"

# --- 1.7.1: -prune, -depth, -perm, -H, `,`, -uid/-gid ±N, -size Nw -------------
#
# Every case runs the SAME argv through GNU and kriya. `f17_same` compares stdout
# BYTES UNSORTED and the exit status — ⛔ order is the point of -depth, and both
# walks visit entries in readdir order, so an unsorted comparison is sound here.
# `f17_err` adds the number of stderr lines: the wording differs (architecture
# 001), the count must not. `f17_refused`: GNU exits 1 on a bad argument, kriya 2
# (ADR 0008), and neither prints anything.
f17_same() {
    _n=$1; shift
    _g=0; find "$@" > f17_g.out 2>/dev/null </dev/null || _g=$?
    _k=0; timeout 30 "$BIN" find "$@" > f17_k.out 2>/dev/null </dev/null || _k=$?
    if cmp -s f17_g.out f17_k.out && [ "$_g" = "$_k" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: GNU exit %s, kriya exit %s, stdout %s\n' "$_n" "$_g" "$_k" \
            "$(cmp -s f17_g.out f17_k.out && echo same || echo differs)" >&2
    fi
}
f17_err() {
    _n=$1; shift
    f17_same "$_n" "$@"
    _ge=$(find "$@" 2>&1 >/dev/null </dev/null | wc -l || true)
    _ke=$(timeout 30 "$BIN" find "$@" 2>&1 >/dev/null </dev/null | wc -l || true)
    expect_eq "$_n (stderr lines)" "$_ge" "$_ke"
}
f17_refused() {
    _n=$1; shift
    _k=0; _ko=$(timeout 30 "$BIN" find "$@" 2>/dev/null </dev/null) || _k=$?
    _g=0; _go=$(find "$@" 2>/dev/null </dev/null) || _g=$?
    expect_eq "$_n: kriya refuses, exit 2, prints nothing" "2|" "$_k|$_ko"
    expect_eq "$_n: ...and GNU refuses" "yes|" "$([ "$_g" != 0 ] && echo yes || echo no)|$_go"
}

mkdir -p p17/a/b p17/c p17/skip/deep
for _m in 644 755 600 4755 2755 1777 000 666 640 711 6750 700; do
    : > "p17/f$_m"; chmod "$_m" "p17/f$_m"
done
: > p17/a/x; : > p17/a/b/y; : > p17/skip/deep/z; : > p17/c/w
chmod 755 p17/a; chmod 700 p17/c; chmod 1777 p17/skip
printf 'abc' > p17/s3; printf 'abcd' > p17/s4; printf 'abcde' > p17/s5; printf 'a' > p17/s1
ln -s a p17/la; ln -s nowhere p17/ldang; ln -s f644 p17/lf
ln -s p17 p17l; ln -s p17/a p17la

# ⭐ -prune: true, and a directory it matches is not entered. The implicit
# -print still applies (GNU: "no actions other than -prune or -print").
f17_same "-prune: the classic exclusion"      p17 -name a -prune -o -print
f17_same "-prune: implicit -print"            p17 -name a -prune
f17_same "-prune on a file is only true"      p17 -name f644 -prune
f17_same "-prune on the starting point"       p17 -prune -o -print
f17_same "-prune -print"                      p17 -maxdepth 2 -name skip -prune -print
f17_same "-prune in a group"                  p17 '(' -name a -o -name c ')' -prune -o -type f -print
f17_same "-prune under -L, on a followed link" -L p17 -name la -prune -o -print
# ⛔ The prune flag outlived its entry: cleared only on the way into the
# expression, it was still set when the NEXT starting point, above -mindepth,
# came to be entered — so `b` was never walked, at exit 0.
mkdir -p p17m/a/x p17m/b/y
f17_same "-prune does not reach the next starting point" p17m/a p17m/b -mindepth 1 -name x -prune -o -print
f17_same "...nor a sibling directory above -mindepth"   p17m -mindepth 2 -name x -prune -o -print
# ⛔ POSIX: "If the -depth primary is specified, the -prune primary shall have no
# effect." Everything under p17/a is listed; p17/a itself is what -o skips.
f17_same "-prune is inert under -depth"       p17 -depth -name a -prune -o -print

# ⭐ -depth / -d: a directory after its entries, in the walk's own order.
f17_same "-depth post-order"                  p17 -depth
f17_same "-d is -depth"                       p17 -d
f17_same "-depth with -maxdepth 1"            p17 -maxdepth 1 -depth
f17_same "-depth with -mindepth"              p17 -mindepth 2 -depth
f17_same "-depth after a test (global)"       p17 -name a -depth
f17_same "-depth is true where it stands"     p17 -depth -o -print
f17_same "-depth -type d"                     p17 -depth -type d

# ⛔ -mindepth and -maxdepth are GLOBAL. -mindepth was a test evaluated where it
# stood, so `-print -mindepth 2` printed every entry and `-mindepth 2 -o -print`
# the shallow ones, both at exit 0; -maxdepth was first-wins, GNU's is last.
f17_same "-mindepth is global"                p17 -print -mindepth 2
f17_same "-mindepth -o -print"                p17 -mindepth 2 -o -print
f17_same "-mindepth hides a -prune above it"  p17 -mindepth 2 -name a -prune -o -print
f17_same "-maxdepth: the last wins"           p17 -maxdepth 2 -maxdepth 1
f17_same "-maxdepth: the last wins, reversed" p17 -maxdepth 1 -maxdepth 2
f17_same "-mindepth: the last wins"           p17 -mindepth 1 -mindepth 3

# ⭐ -perm: exact, -all-of, /any-of, octal and symbolic (`src/lib/mode.cyr`, a
# port of gnulib's modechange.c). `scripts/difffuzz-find-perm.py` covers every
# mode; these pin the forms people write.
for _p in 644 0644 00644 -644 /111 -4000 /6000 -2000 /u+s,g+s -u=rw u=rw,go=r /o+w -o+w \
          +w a+x -g+s -+t /+t /u=X -a=X -u=x,g=u =644 -ug+w -o= -u+w-x 0 000 -000 /000 /u= \
          -+222 /+222 u=rwx,g=rx,o=rx u=rwxs,g=rxs -a+st -o+s 7777 6750; do
    f17_same "-perm $_p" p17 -maxdepth 1 -perm "$_p"
done
f17_same "-perm on directories: X"            p17 -type d -perm -u=X
f17_same "-perm on symlinks (-P: 0777)"       p17 -maxdepth 1 -type l -perm 777
f17_same "-perm on followed links (-L)"       -L p17 -maxdepth 1 -name 'l*' -perm 644
# ⛔ `+` before an octal digit was GNU's old "any of", removed in 2005 because
# `chmod` reads it as "add": refused rather than guessed.
for _p in +222 +0 10000 8 u+z '' - / u ,u+w u+w, u+w,,g+w u=644 644,u+s =644+w; do
    f17_refused "-perm '$_p'" p17 -perm "$_p"
done
f17_refused "-perm with no argument" p17 -perm

# ⭐ -H: a starting point that is a symlink is followed, nothing below it is.
f17_same "-H follows the starting point"      -H p17l
f17_same "-H: the start is a directory"       -H p17l -maxdepth 0 -type d
f17_same "-H: the start is not a link"        -H p17l -maxdepth 0 -type l
f17_same "-H: links below are not followed"   -H p17 -name 'l*' -type l
f17_same "-H: a link below is not entered"    -H p17l -name la -type d
f17_same "-H: a dangling start is the link"   -H p17/ldang -type l
f17_same "-H: a start link to a file"         -H p17/lf -type f
f17_same "-H -empty follows the start"        -H p17la -empty
f17_same "-H -prune on the start"             -H p17l -prune
f17_same "-H then -P: the last wins"          -H -P p17l
f17_same "-P then -H: the last wins"          -P -H p17l
f17_same "-L then -H: the last wins"          -L -H p17l -name la -type d
f17_same "-H then -L: the last wins"          -H -L p17l -name la -type d
f17_refused "-H after a starting point is a test GNU does not have" p17 -H
f17_refused "-HL is not a cluster"            -HL p17

# ⛔ -newer's reference is FOLLOWED under -H and -L, as a starting point is; it
# was always lstat'ed. And it compares NANOSECONDS: whole seconds missed
# everything written in the reference's own second.
mkdir -p n17
touch -d '2020-01-01 00:00:00' n17/old
touch -d '2023-01-01 00:00:00' n17/mid
ln -s old n17/lnew; touch -h -d '2025-01-01 00:00:00' n17/lnew
for _o in -P -H -L; do
    f17_same "-newer a link under $_o" "$_o" n17 -newer n17/lnew
done
touch -d '2024-05-05 05:05:05.100000000' n17/ns1
touch -d '2024-05-05 05:05:05.600000000' n17/ns2
f17_same "-newer within one second"           n17 -newer n17/ns1
f17_same "-newer within one second, reversed" n17 -newer n17/ns2

# ⭐ GNU's `,`: both sides always run, the value is the right one's, and it binds
# looser than -o.
f17_same ", keeps the right side's value"     p17 -maxdepth 1 -name 'f6*' , -name 's*'
f17_same ", runs the left side's action"      p17 -maxdepth 1 -name 'f6*' -print , -name 's*'
f17_same ", with actions on both sides"       p17 -maxdepth 1 -name 'f6*' -print , -name 's*' -print
f17_same ", is looser than -o (left)"         p17 -maxdepth 1 -name 'f6*' -o -name s3 , -name 's*'
f17_same ", is looser than -o (right)"        p17 -maxdepth 1 -name 'f6*' , -name s3 -o -name 'f7*'
f17_same ", inside parentheses"               p17 -maxdepth 1 '(' -name 'f6*' , -name s3 ')' -print
f17_same ", after a global option"            p17 -maxdepth 1 , -print
f17_same ", with -exec {} + on both sides"    p17 -maxdepth 0 -exec echo A {} + , -exec echo B {} +
f17_same ", with -prune"                      p17 -name a -prune , -name x -print
f17_refused ", with nothing after it"         p17 -maxdepth 1 -print ,
f17_refused ", , with nothing between"        p17 -maxdepth 1 -print , , -print

# ⭐ -uid / -gid take +N and -N, and GNU's number shape.
_u=$(id -u); _gi=$(id -g)
for _a in "$_u" "+$((_u - 1))" "-$((_u + 1))" "+$_u" "-$_u" "++$((_u - 1))" "-+$((_u + 1))" \
          " $_u" "+ $((_u - 1))" -0 +0 18446744073709551615 -18446744073709551615 \
          +18446744073709551615 4294967296 -4294967296 +4294967295; do
    f17_same "-uid '$_a'" p17 -maxdepth 1 -uid "$_a"
done
for _a in "$_gi" "+$((_gi - 1))" "-$((_gi + 1))" "-$_gi" "+$_gi"; do
    f17_same "-gid '$_a'" p17 -maxdepth 1 -gid "$_a"
done
for _a in +-1 --1 18446744073709551616 -18446744073709551616 0x10 '' + 12a; do
    f17_refused "-uid '$_a'" p17 -uid "$_a"
    f17_refused "-gid '$_a'" p17 -gid "$_a"
done

# ⭐ -size Nw — two-byte words — and GNU's number shape for -size.
for _a in 0w 1w 2w 3w -2w +1w -3w +2w "++1c" " 3c" "-+4c" "+ 2c" 18446744073709551615c \
          -18446744073709551615c; do
    f17_same "-size '$_a'" p17 -maxdepth 1 -type f -size "$_a"
done
for _a in w 2ww 2W 2x +c -c '' 18446744073709551616c; do
    f17_refused "-size '$_a'" p17 -size "$_a"
done

# ⛔ -L: a directory the walk is already inside is a LOOP — reported, not
# entered, exit 1. It went forty levels deep, listing the tree forty times —
# and on THIS fixture, where `self` and two `up`s compose, it branches at every
# level: 1.7.0 grew past 25 GB before it was killed. ⚠ Every call has `timeout`.
mkdir -p l17/a/b && ln -s .. l17/a/up && ln -s . l17/self && ln -s ../.. l17/a/b/up
f17_err "-L names a loop and does not enter it" -L l17
f17_err "-L loop under -depth"                  -L l17 -depth
f17_err "-L loop with -prune"                   -L l17 -name up -prune -o -print
f17_err "-P never follows, so never loops"      l17
expect_eq "-L loop: no path goes round" "0" \
    "$(timeout 30 "$BIN" find -L l17 2>/dev/null | grep -c 'up/' || true)"

# ⛔ A link through a non-directory (ENOTDIR): reported, exit 1, and below a
# starting point still listed as the link — GNU's `fallback_stat`. At a starting
# point it is not listed.
ln -s f644/x p17/lnotdir
f17_err "-L: a link through a file"             -L p17 -name lnotdir
f17_err "-L: ...is the link itself"             -L p17 -name lnotdir -type l
f17_err "-H: as a starting point"               -H p17/lnotdir
rm -f p17/lnotdir

# ⭐ An unreadable directory: its error, and under -depth still the directory
# itself, after its error — GNU's FTS_DNR handling.
mkdir -p u17/ok u17/no/in && : > u17/ok/g && : > u17/no/in/f && chmod 000 u17/no
f17_err "an unreadable directory"               u17
f17_err "an unreadable directory under -depth"  u17 -depth
f17_err "...and -depth -name"                   u17 -depth -name no
f17_same "...pruned, it is never opened"        u17 -name no -prune -o -print
chmod 755 u17/no

# --- 1.7.1: what the adversarial review found ---------------------------------
#
# ⛔ An entry below a starting point that cannot be stat'd is still EVALUATED, as
# GNU does: reported once, exit 1, its name tested, and a test that needs its
# metadata false. -L used to skip a link into an unsearchable directory.
mkdir -p r17/t r17/locked/in && : > r17/locked/in/z
ln -s ../locked/in r17/t/lin && ln -s ../locked/in/z r17/t/linz && chmod 000 r17/locked
f17_err "-L: an unsearchable target is still listed"   -L r17/t
f17_err "-L: ...and its name tested"                   -L r17/t -name 'lin*'
f17_err "-L: ...but not a test that needs its stat"    -L r17/t -type l
f17_err "-L: ...either side of -o"                     -L r17/t -name 'lin*' -o -type l
f17_err "-L: ...-size, -perm, -newer, -empty"          -L r17/t -size -1 -o -perm -000 -o -empty
f17_err "-H: an unsearchable starting point is not"    -H r17/t/lin
chmod 755 r17/locked
# ⚠ A readable directory that cannot be searched (chmod 600): the listing is
# GNU's; the ERRORS are not — GNU stats only what a test needs (`d_type`), so it
# reports the subdirectory alone where kriya reports every entry.
mkdir -p r17/dnx/in && : > r17/dnx/q && chmod 600 r17/dnx
f17_same "an unsearchable directory's entries are listed" r17/dnx
chmod 755 r17/dnx

# ⛔ -empty reports a directory it cannot open, and the exit is 1. It was
# silently "not empty" at exit 0.
mkdir -p r17/e/d000 r17/e/d300 r17/e/ok && chmod 000 r17/e/d000 && chmod 300 r17/e/d300
f17_err "-empty on directories it cannot open"         r17/e -maxdepth 1 -empty
f17_err "...as starting points"                        r17/e/d000 r17/e/d300 r17/e/ok -maxdepth 0 -empty
chmod 755 r17/e/d000 r17/e/d300

# ⛔ -name sees a starting point without its trailing slashes, as GNU's
# base_name does: `find dir/ -name dir -prune` listed the tree it was told to prune.
mkdir -p r17/s/sub && ln -s s r17/sl
f17_same "-name on 'dir/'"                             r17/s/ -maxdepth 0 -name s
f17_same "-name on 'dir//'"                            r17/s// -maxdepth 0 -name s
f17_same "-name on './'"                               ./ -maxdepth 0 -name .
f17_same "-name on '//'"                               // -maxdepth 0 -name /
f17_same "-prune on 'link/'"                           r17/sl/ -name sl -prune -o -print
f17_same "-regex still sees the path as written"       r17/s/ -maxdepth 0 -regex '.*/s/'

# ⛔ -regextype is an option, true where it stands, and each -regex keeps the
# dialect it was compiled in: a second -regextype ran an ERE through the BRE
# engine, and `-regextype X -not …` and a trailing -regextype were usage errors.
f17_same "a later -regextype leaves an earlier -regex"  r17/s -maxdepth 1 -regextype posix-extended -regex '.*/(sub|x)' -regextype posix-basic -name '*'
f17_same "-regextype before -not"                       r17/s -maxdepth 1 -regextype posix-extended -not -regex '.*/sub'
f17_same "a trailing -regextype"                        r17/s -maxdepth 0 -regextype posix-extended
f17_same "-regextype is true where it stands"           r17/s -maxdepth 1 -regextype posix-extended -o -print

# ⛔ Starting points GNU takes that kriya refused: `--` ends -H/-L/-P, and a bare
# `-` or a leading `)` is a file.
( cd r17 && : > ./- && mkdir -p ')' )
f17_same "-- ends the options"                          -- r17/s -maxdepth 0
f17_same "-L -- ..."                                    -L -- r17/sl -maxdepth 0
( cd r17 && f17_same "'-' is a file"                    - -maxdepth 0 )
( cd r17 && f17_same "')' is a starting point"          ')' -maxdepth 0 )
( cd r17 && f17_same "...among others"                  s ')' -maxdepth 0 )

# ⛔ Deep expressions died of SIGSEGV. A chain of any length is walked in a loop;
# parentheses nest to half the stack, and deeper is a usage error — never a
# signal. The chain is built in a file (a shell variable of 50,000 words is slow)
# and compared with GNU at 2,000 terms; at 50,000 — past where 1.7.0 crashed —
# kriya's answer is asserted directly, because GNU takes 33 s over it.
for _n in 2000 50000; do
    awk -v n="$_n" 'BEGIN { print "r17/s"; print "-maxdepth"; print "0"; print "-name"; print "x0";
        for (i = 1; i < n; i++) { print "-o"; print "-name"; print "x" i } print "-o"; print "-print" }' \
        > r17/chain.args
    _k=0; _ko=$(tr '\n' '\0' < r17/chain.args | timeout 60 xargs -0 -x -s 2000000 "$BIN" find 2>/dev/null) || _k=$?
    if [ "$_n" = 2000 ]; then
        _g=0; _go=$(tr '\n' '\0' < r17/chain.args | timeout 60 xargs -0 -x -s 2000000 find 2>/dev/null) || _g=$?
        expect_eq "a $_n-term -o chain, against GNU" "$_g|$_go" "$_k|$_ko"
    else
        expect_eq "a $_n-term -o chain runs (it died of SIGSEGV)" "0|r17/s" "$_k|$_ko"
    fi
done
_p=""; _q=""; _i=0
while [ "$_i" -lt 1000 ]; do _p="$_p ("; _q="$_q )"; _i=$((_i + 1)); done
# shellcheck disable=SC2086
f17_same "1,000 nested parentheses"                     r17/s -maxdepth 0 $_p -print $_q
_i=0
while [ "$_i" -lt 5000 ]; do _p="$_p ( ( ( ("; _q="$_q ) ) ) )"; _i=$((_i + 1)); done
_k=0
# shellcheck disable=SC2086
timeout 60 "$BIN" find r17/s -maxdepth 0 $_p -print $_q >/dev/null 2>&1 || _k=$?
expect_eq "21,000 nested parentheses: refused, not a signal" "2" "$_k"
_n=""; _i=0
while [ "$_i" -lt 5001 ]; do _n="$_n !"; _i=$((_i + 1)); done
# shellcheck disable=SC2086
f17_same "5,001 negations are one"                     r17/s -maxdepth 0 $_n -name zz

# --- -delete (1.8.2, ADR 0027) --------------------------------------------
# Each case runs on twin fresh fixtures, GNU in one and kriya in the other, and compares
# the exit status, stdout, the NUMBER of diagnostics (the wording is kriya's own) and the
# tree left behind. `real/` sits beside `t/`, reached only through the symlink `t/lnk`.
_del_mk() {
    [ -d "$1/t/a" ] && chmod -R u+w "$1" 2>/dev/null
    rm -rf "$1"
    mkdir -p "$1/t/a/b" "$1/t/c" "$1/real"
    echo x > "$1/t/f"; echo y > "$1/t/a/g"; echo z > "$1/t/a/b/h"
    : > "$1/t/c/e.tmp"; : > "$1/t/k.tmp"; ln -s ../real "$1/t/lnk"; echo r > "$1/real/keep"
}
_del_tree() { (cd "$1" && find . | sort | tr '\n' ' '); }
del_same() {
    name=$1; shift
    _del_mk dg; _del_mk dk
    _g=0; _go=$(cd dg && find "$@" 2>../dg.err) || _g=$?
    _k=0; _ko=$(cd dk && "$BIN" find "$@" 2>../dk.err) || _k=$?
    expect_eq "-delete $name (exit|stdout|diagnostics|tree)" \
        "$_g|$_go|$(wc -l < dg.err)|$(_del_tree dg)" "$_k|$_ko|$(wc -l < dk.err)|$(_del_tree dk)"
}
del_same "everything"                    t -delete
del_same "by name"                       t -name '*.tmp' -delete
del_same "non-empty dirs fail, post-order" t -type d -delete
del_same "-mindepth 1 keeps the start"   t -mindepth 1 -delete
del_same "is true, then -print"          t -name '*.tmp' -delete -print
del_same "-print first, same order"      t -name '*.tmp' -print -delete
del_same "-prune with an explicit -depth" t -depth -name a -prune -o -delete
del_same "-H, a directory start"         -H t -name '*.tmp' -delete
del_same "-maxdepth 0 on a non-empty dir" t -maxdepth 0 -delete
del_same "true, so the next test runs"   t -name f -delete -name f -print
del_same "a second -delete fails ENOENT" t -name f -delete -delete
del_same "t/a/.. reaches the kernel"     t/a/.. -maxdepth 0 -delete
del_same "a symlink start is unlinked, not followed" t/lnk -delete
del_same "the link inside is unlinked"   t -name lnk -delete
del_same "'t/.' is EINVAL, as GNU"       t/. -delete
_del_mk dg; _del_mk dk
_g=0; (cd dg/t && find . -delete 2>/dev/null) || _g=$?
_k=0; (cd dk/t && "$BIN" find . -delete 2>/dev/null) || _k=$?
mkdir -p dk/t/z
expect_eq "...and -delete is true of it" "./z ." "$(cd dk/t && echo $("$BIN" find . -delete -print))"
rmdir dk/t/z 2>/dev/null || true
expect_eq "-delete: a start of exactly '.' is emptied and kept" "$_g|$(_del_tree dg)" "$_k|$(_del_tree dk)"
_del_mk dg; _del_mk dk; chmod 555 dg/t/a dk/t/a
_g=0; _go=$(cd dg && find t -delete 2>&1 | wc -l) || _g=$?
_k=0; _ko=$(cd dk && "$BIN" find t -delete 2>&1 | wc -l) || _k=$?
chmod 755 dg/t/a dk/t/a
expect_eq "-delete: an unwritable directory (exit|diagnostics|tree)" \
    "$_g|$_go|$(_del_tree dg)" "$_k|$_ko|$(_del_tree dk)"

# ⛔ The deliberate differences. Each would delete OUTSIDE the named tree under GNU.
_del_mk dk; _before=$(_del_tree dk)
_k=0; (cd dk && "$BIN" find t -name a -prune -o -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete with -prune and no -depth: refused, nothing touched" "2|$_before" "$_k|$(_del_tree dk)"
_k=0; (cd dk && "$BIN" find -L t -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete -L: refused, real/keep survives (GNU deletes it)" "2|$_before" "$_k|$(_del_tree dk)"
ln -s real dk/rl
_k=0; _ke=$(cd dk && "$BIN" find rl/ -delete 2>&1) || _k=$?
expect_eq "-delete 'rl/' (a slashed symlink): refused, the target keeps its file" \
    "1|keep" "$_k|$(ls dk/real)"
case "$_ke" in *"ADR 0010"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); echo "FAIL -delete rl/: no ADR 0010 note: $_ke" >&2 ;; esac
_k=0; (cd dk && "$BIN" find -H rl -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete -H on a symlink start: refused, the target keeps its file" "1|keep" "$_k|$(ls dk/real)"
_k=0; (cd dk && "$BIN" find rl -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete on a symlink start under -P: the link goes, the target stays" \
    "0|keep|absent" "$_k|$(ls dk/real)|$( [ -L dk/rl ] && echo present || echo absent)"
# ⛔ 1.9.5: EVERY SPELLING THAT GOES THROUGH A SYMLINK, not only a trailing slash. The kernel
# follows `link` in `link/.` and in `link/..`, so the tree emptied is not the one the name shows:
# with conf -> /etc, `find conf/.. -delete` emptied `/`.
mkdir -p dk/other/deep; echo x > dk/other/precious; ln -s other/deep dk/dl; ln -s real dk/rl
for _s in rl/. rl/./ rl/./. rl//. dl/.. dl/../ dl/../. dl/../deep/..; do
    _k=0; _ke=$(cd dk && "$BIN" find "$_s" -delete 2>&1) || _k=$?
    expect_eq "-delete '$_s' (through a symlink): refused, the targets keep their files" \
        "1|kriya find: $_s: names a directory through a symlink: -delete refuses it (ADR 0010)|keep|deep precious" \
        "$_k|$_ke|$(ls dk/real)|$(ls dk/other | tr '\n' ' ' | sed 's/ $//')"
done
_k=0; (cd dk && "$BIN" find -H dl/.. -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete -H 'dl/..': refused too" "1|deep precious" "$_k|$(ls dk/other | tr '\n' ' ' | sed 's/ $//')"
# ...and only through a symlink. `..` out of a real directory names what it shows.
mkdir -p dk/ok/a/b; : > dk/ok/f
_k=0; (cd dk && "$BIN" find ok/a/.. -mindepth 1 -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete 'ok/a/..' of real directories is taken" "0|" "$_k|$(ls dk/ok)"
# ADR 0004, with -maxdepth 0 as a seatbelt: a regression could at most try rmdir("/").
_k=0; "$BIN" find / -maxdepth 0 -delete >/dev/null 2>&1 || _k=$?
expect_eq "-delete refuses '/' (ADR 0004)" "2" "$_k"
_k=0; (cd / && "$BIN" find . -maxdepth 0 -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete refuses '.' when the cwd is '/'" "2" "$_k"
if [ -d /proc/self/root/. ]; then                          # by its identity: no text says it is `/`
    _k=0; "$BIN" find /proc/self/root/. -maxdepth 0 -delete >/dev/null 2>&1 || _k=$?
    expect_eq "-delete refuses '/' by another name" "2" "$_k"
fi
_del_mk dk
_k=0; (cd dk && "$BIN" find t / -maxdepth 0 -delete >/dev/null 2>&1) || _k=$?
expect_eq "-delete with a protected start refuses the WHOLE invocation" "2|present" \
    "$_k|$( [ -d dk/t ] && echo present || echo absent)"

# ⛔ The race the fd-relative walk exists for. On the first entry it reaches, an -exec moves
# t/a away and puts a symlink to ../outside in its place. Every later removal must still land
# in the directory the walk opened (now a.moved/), never in outside/, which a full-path unlink
# would resolve to. The swap runs once, on whichever entry comes first, so the case does not
# depend on readdir order.
rm -rf race; mkdir -p race/t/a/b race/outside/b
for _i in 1 2 3 4 5 6 7 8; do echo "$_i" > "race/t/a/b/y$_i"; echo "$_i" > "race/outside/b/y$_i"; done
# shellcheck disable=SC2016
(cd race && "$BIN" find t -exec sh -c '[ -e .swapped ] || { mv t/a a.moved; ln -s ../outside t/a; : > .swapped; }' \; -delete >/dev/null 2>&1) || true
expect_eq "-delete under a mid-walk symlink swap leaves outside/ intact" "8" "$(ls race/outside/b | wc -l | tr -d ' ')"
expect_eq "-delete under a mid-walk swap removed the moved tree's files" "0" "$(ls race/a.moved/b 2>/dev/null | wc -l | tr -d ' ')"

# --- -execdir, -ok, -okdir (1.8.2) ----------------------------------------
# Measured against findutils 4.9, 4.10 and 4.11: identical on every case below.
rm -rf xd; mkdir -p xd/t/a/b; : > xd/t/f; : > xd/t/a/g; : > xd/t/a/b/h
xd_same() {
    name=$1; shift
    _g=0; _go=$(cd xd && find "$@" 2>&1 | sort) || _g=$?
    _k=0; _ko=$(cd xd && "$BIN" find "$@" 2>&1 | sort) || _k=$?
    expect_eq "-execdir $name" "$_g|$_go" "$_k|$_ko"
}
# shellcheck disable=SC2016
xd_same "runs in the entry's directory, {} is ./NAME" t -execdir sh -c 'echo "$(basename "$PWD") $1"' sh {} \;
# shellcheck disable=SC2016
xd_same "a starting point runs in its directory part" t/a/b -maxdepth 0 -execdir sh -c 'echo "$(basename "$PWD") $1"' sh {} \;
for _sp in . .. ./t t/ t//; do
    # shellcheck disable=SC2016
    xd_same "starting point '$_sp'" "$_sp" -maxdepth 0 -execdir sh -c 'echo "$(basename "$PWD") $1"' sh {} \;
done
xd_same "'/' stays '/'"                    / -maxdepth 0 -execdir echo {} \;
xd_same "{} inside a word"                 t -name f -execdir echo a{}b \;
xd_same "+ batches per directory"          t -execdir echo {} +
xd_same "+ after a test"                   t -name '[fgh]' -execdir echo X {} +
xd_same "+ of two starting points"         t t/a -maxdepth 0 -execdir echo {} +
# ⛔ A batch has run by the time its directory is tested under -depth (1.9.5): the directories were kept.
for _x in '-exec rmdir {} ;' '-empty -print -delete' '-print'; do
    for _b in "$BIN find" find; do
        rm -rf xd2; mkdir -p xd2/t/x/y xd2/t/z; touch xd2/t/x/1 xd2/t/x/2 xd2/t/x/y/3 xd2/t/z/4
        # shellcheck disable=SC2086
        _o=$(cd xd2 && set -f && $_b t -depth -type f -execdir rm {} + -o -type d $_x 2>&1; echo "rc $?")
        if [ "$_b" = find ]; then expect_eq "-execdir rm {} + -o -type d $_x" "$_o|$(ls -R xd2)" "$_ko"
        else _ko="$_o|$(ls -R xd2)"; fi
    done
done
rm -rf xd2
# GNU refuses a PATH that would let the tree choose the command; kriya too, at its usage code.
for _c in dot trailing relative doubled; do
    case $_c in
        dot) _p=".:$PATH" ;; trailing) _p="$PATH:" ;; relative) _p="relbin:$PATH" ;; doubled) _p="$PATH::/bin" ;;
    esac
    _g=0; (cd xd && PATH="$_p" find t -maxdepth 0 -execdir echo {} \; >/dev/null 2>&1) || _g=$?
    _k=0; _ke=$(cd xd && PATH="$_p" "$BIN" find t -maxdepth 0 -execdir echo {} \; 2>&1) || _k=$?
    expect_eq "-execdir refuses a PATH with a $_c entry (GNU refuses too)" "refused|2" \
        "$( [ "$_g" -ne 0 ] && echo refused || echo ran)|$_k"
    case "$_ke" in *"insecure in combination with the -execdir"*) PASS=$((PASS + 1)) ;;
        *) FAIL=$((FAIL + 1)); echo "FAIL -execdir PATH refusal: GNU's message missing: $_ke" >&2 ;; esac
done
# -ok / -okdir: ADR 0002, a prompt is never read from a pipe.
_k=0; _ke=$(cd xd && printf 'y\n' | "$BIN" find t -name f -ok echo RAN {} \; 2>&1) || _k=$?
expect_eq "-ok with stdin not a terminal: usage error, nothing runs" "2|kriya find: error: -ok requires stdin to be a terminal" "$_k|$_ke"
_k=0; (cd xd && "$BIN" find t -name f -okdir echo {} \; < /dev/null >/dev/null 2>&1) || _k=$?
expect_eq "-okdir with stdin not a terminal: usage error" "2" "$_k"
_k=0; (cd xd && "$BIN" find t -ok echo {} + >/dev/null 2>&1) || _k=$?
expect_eq "-ok takes ';' alone, as GNU's ('+' is no terminator)" "2" "$_k"
if script -qec true /dev/null >/dev/null 2>&1; then
    # ⚠ A prompt ends in `? `, not a newline, so a declined one runs on into the next: count
    # occurrences, not lines.
    _o=$(cd xd && printf 'y\nn\nyes\n' | script -qec "'$BIN' find t -type f -ok echo RAN {} \\;" /dev/null 2>&1 | tr -d '\r' | grep -o '< echo \.\.\. [^>]*> ? ' | wc -l | tr -d ' ')
    expect_eq "-ok on a terminal prompts once per entry, GNU's '< CMD ... PATH > ? '" "3" "$_o"
    _o=$(cd xd && printf 'y\nn\nyes\n' | script -qec "'$BIN' find t -type f -ok echo RAN {} \\;" /dev/null 2>&1 | tr -d '\r' | grep -o 'RAN [^ ]*' | wc -l | tr -d ' ')
    expect_eq "-ok runs exactly the entries answered y/yes" "2" "$_o"
    # One line is one answer, however long: the `yet` of `no, not yet` is not the next one.
    _o=$(cd xd && printf 'no, not yet\nn\nn\n' | script -qec "'$BIN' find t -type f -ok echo RAN {} \\;" /dev/null 2>&1 | tr -d '\r' | grep -c '^RAN\|? RAN' || true)
    expect_eq "-ok: the end of a long answer does not answer the next prompt" "0" "$_o"
    # ⚠ What the child READ goes to a file: the terminal echoes everything typed, so SECRET is in
    # script's transcript whatever the child does.
    rm -f xd/got
    (cd xd && printf 'y\nSECRET\n' | timeout 10 script -qec "'$BIN' find t -name f -ok sh -c 'cat > got' \\;" /dev/null >/dev/null 2>&1) || true
    expect_eq "-ok's child reads /dev/null, not the answers find is reading" "present|0" \
        "$( [ -e xd/got ] && echo present || echo absent)|$(wc -c < xd/got 2>/dev/null | tr -d ' ')"
    # shellcheck disable=SC2016
    _o=$(cd xd && printf 'y\n' | script -qec "'$BIN' find t -name h -okdir sh -c 'echo \"RAN \$(basename \$PWD) \$1\"' sh {} \\;" /dev/null 2>&1 | tr -d '\r' | grep -o 'RAN .*')
    expect_eq "-okdir runs in the entry's directory" "RAN b ./h" "$_o"
    _o=$(cd xd && script -qec "'$BIN' find t -name f -ok echo RAN {} \\; ; echo rc=\$?" /dev/null < /dev/null 2>&1 | tr -d '\r' | grep -o 'RAN\|rc=[0-9]*' | tr '\n' ' ')
    expect_eq "-ok: end of input is no" "rc=0 " "$_o"
else
    echo "skip: no usable script(1) -- the -ok terminal cases are not exercised"
fi
# ⛔ The walk's directories are CLOEXEC (1.8.2): an -exec child inherited one per level.
# ⚠ The shell lists its own, in one process: with `ls` in a pipeline the shell's pipe was at times
# still open, in either list.
if [ -d /proc/self/fd ]; then
    # shellcheck disable=SC2016
    _g=$(cd xd && find t/a/b -name h -exec sh -c 'cd /proc/$$/fd && echo *' \;)
    # shellcheck disable=SC2016
    _k=$(cd xd && "$BIN" find t/a/b -name h -exec sh -c 'cd /proc/$$/fd && echo *' \;)
    expect_eq "-exec's child inherits no walk descriptor (GNU's set)" "$_g" "$_k"
fi

# --- 1.9.0: -mtime and -mmin are findutils' arithmetic ------------------------
#
# ⭐ N is a binary64 `double`, fractions, exponents and hex included, and a match compares the
# file's (sec, nsec) with origin - N * unit, as findutils' `get_relative_timestamp` and
# `pred_timewindow` do. The ages here are an hour or more from every boundary the cases test, so
# the seconds between GNU's run and kriya's cannot move a file across one. ⛔ A file dated in the
# future was age 0 to kriya and matched `-mtime 0`; GNU's window leaves it out.
mkdir -p d19t
_now=$(date +%s)
for _m in 12 360 660 780 1380 1500 1800 2100 2820 2940 3600 4260 4380 6000; do
    : > "d19t/m$_m"
    touch -d "@$((_now - _m * 60))" "d19t/m$_m"
done
: > d19t/future
touch -d "@$((_now + 7200))" d19t/future
for _a in "-mtime 0.5" "-mtime -0.5" "-mtime +0.5" "-mtime 1.5" "-mtime -1.5" "-mtime +1.5" \
          "-mtime 0" "-mtime -1" "-mtime +1" "-mtime 1" "-mtime 2" "-mmin -30" "-mmin -1.5" \
          "-mmin +700.25" "-mmin 1e3" "-mtime 1e1" "-mtime 0x1p0" "-mtime ' 1'" "-mtime --1" \
          "-mtime +-1" "-mtime -+1" "-mtime inf" "-mtime -inf" "-mtime +inf" "-mtime 1e300" \
          "-mtime 1e-400" "-mmin 0.0001" "-mtime 0.0000001" "-mmin -60.5" "-mmin +5999.5"; do
    compare_sorted "find $_a" "d19t -type f $_a"
done
# Refused, at kriya's usage status (GNU exits 1): not a number, junk after it, NaN, overflow.
for _a in "-mtime '1 '" "-mtime x" "-mtime ''" "-mtime nan" "-mmin -nan" "-mtime --1e300"; do
    _krc=0; eval "$BIN find d19t $_a" > /dev/null 2>&1 || _krc=$?
    expect_eq "find $_a refused" "2" "$_krc"
done
expect_eq "the overflow is named" "1" "$("$BIN" find d19t -mtime --1e300 2>&1 | grep -c "arithmetic overflow: too many days '-1e300'" || true)"

# ⛔ 1.9.4: A -regex THAT GIVES UP DECIDES NOTHING. A backreference can run out of steps, and
# read as "no match" that is TRUE under `!`: this -delete would have removed a file never tested.
mkdir -p rxg
_n=$(printf '%240s' '' | tr ' ' a)
: > "rxg/$_n"; : > rxg/b
_rx='.*\(a*\)\(a*\).*\1.*\2zz'
rc=0; "$BIN" find rxg -type f ! -regex "$_rx" -delete 2> rxg.err || rc=$?
expect_eq "find: -regex gives up: exit 1" "1" "$rc"
expect_eq "find: -regex gives up: named" "1" "$(grep -c 'too many steps' rxg.err || true)"
expect_eq "find: -regex gives up: the file is kept, the decided one goes" "$_n" "$(ls rxg)"

# --- 1.9.5 ------------------------------------------------------------------

# A command that cannot be started because there is no room for a process says so, and find
# stops: every command after it would fail the same way, and under -delete each failure was a
# "no" for the file. `ulimit -n 4` leaves no descriptor for the pipe the fork needs.
mkdir -p x195/sub; echo a > x195/a; echo b > x195/b; echo c > x195/sub/c
_try() { _k=0; _ke=$("$@" 2>&1 >/dev/null) || _k=$?; }
for _a in "-exec echo {} ;" "-exec echo {} +" "! -exec false ; -delete"; do
    # shellcheck disable=SC2086
    _try sh -c 'ulimit -n 4; exec "$@"' sh "$BIN" find x195/a x195/b $_a
    expect_eq "find $_a with no room for a process" \
        "1|kriya find: cannot fork: too many open files|a b sub" "$_k|$_ke|$(ls x195 | tr '\n' ' ' | sed 's/ $//')"
done

# ⚠ The status of a command is lost when SIGCHLD is ignored, as under `trap '' CHLD` and some
# service managers. ⛔ Every command then counted as failed, so `! -exec grep -q KEEP {} \; -delete`
# took the files it was written to keep.
# ⚠ `env --ignore-signal`, not `trap '' CHLD` in a shell: dash keeps SIGCHLD for itself, and a program
# it starts then gets the default. The first case is that the signal really is ignored.
_chld() { env --ignore-signal=CHLD "$@"; }
expect_eq "SIGCHLD ignored: it is" "yes" \
    "$(case $(_chld grep SigIgn /proc/self/status) in *[13579bdf]????) echo yes ;; esac)"
rm -rf ch; mkdir ch; echo KEEP > ch/keep; echo no > ch/drop
_k=0; _chld "$BIN" find ch -type f ! -exec grep -q KEEP {} \; -delete || _k=$?
expect_eq "SIGCHLD ignored: -exec's status still decides what -delete takes" "0|keep" "$_k|$(ls ch)"
expect_eq "SIGCHLD ignored: a -exec ; that succeeds is true" "ch/keep" "$(_chld "$BIN" find ch -type f -exec true {} \; -print)"
_k=0; _ko=$(_chld "$BIN" find ch -type f -exec false {} \; -print) || _k=$?
expect_eq "SIGCHLD ignored: a failing -exec ; is false" "0|" "$_k|$_ko"
_k=0; _chld "$BIN" find ch -type f -exec false {} + || _k=$?
expect_eq "SIGCHLD ignored: a failing -exec + is exit 1" "1" "$_k"

# -type takes one letter and says which it was given. ⛔ Any other value was accepted and matched
# as if it were some type: `-type z` was `false`, and `! -type F` true of every file.
for _t in z F fd '' 'f '; do
    _try "$BIN" find x195 -type "$_t"
    expect_eq "-type '$_t' is refused" "2|kriya find: error: invalid argument to -type '$_t'" "$_k|$_ke"
    _g=0; find x195 -type "$_t" >/dev/null 2>&1 || _g=$?
    expect_eq "-type '$_t': GNU refuses it too" "1" "$_g"
done

# Usage errors have the shape of every other utility's (ADR 0002) and name the token.
_try "$BIN" find x195 -bogus
expect_eq "an unknown primary is named" "2|kriya find: error: unknown test, action or operator '-bogus'" "$_k|$_ke"
_try "$BIN" find x195 -maxdepth x
expect_eq "a bad argument is named" "2|kriya find: error: invalid argument to -maxdepth 'x'" "$_k|$_ke"
_try "$BIN" find x195 -name
expect_eq "a missing argument names the primary" "2|kriya find: error: missing argument to '-name'" "$_k|$_ke"
_try "$BIN" find x195 -newer nope195
expect_eq "-newer FILE that is not there: its name, and exit 1 as in GNU" \
    "1|kriya find: nope195: no such file or directory" "$_k|$_ke"
_g=0; find x195 -newer nope195 >/dev/null 2>&1 || _g=$?
expect_eq "-newer FILE that is not there: GNU's exit" "1" "$_g"
# --help and --version are taken where a primary could stand, as in GNU.
expect_eq "find DIR --version" "$("$BIN" find --version)" "$("$BIN" find x195 --version 2>&1 || true)"
expect_eq "find DIR --help" "$("$BIN" find --help)" "$("$BIN" find x195 -name a --help 2>&1 || true)"
# ...and nowhere a primary's argument stands.
expect_eq "-name --help is a pattern" "" "$("$BIN" find x195 -name --help 2>&1)"
expect_eq "-exec's --version is the command's" "--version" "$("$BIN" find x195 -name a -exec printf '%s\n' --version \; 2>&1)"

# A name on a diagnostic is quoted: a newline in it would forge a second line.
_nl=$(printf 'no\nsuch')
_try "$BIN" find "$_nl"
expect_eq "a missing start with a newline is one line" "1|1" "$_k|$(printf '%s\n' "$_ke" | wc -l | tr -d ' ')"

# A -regextype posix-extended `.` matches a newline, as GNU's does. ⛔ It did not, so
# `! -regex '.*keep.*'` was true of a file whose name has one, with -delete behind it.
mkdir rxn; _nlk=$(printf 'keep\nme'); : > "rxn/$_nlk"; : > rxn/other
for _rx in '.*keep.*' 'rxn/keep.me' '.*[^x]me' 'rxn/other'; do
    for _t in posix-extended posix-basic; do for _q in -regex -iregex; do
        expect_eq "$_t $_q '$_rx' over a name with a newline" \
            "$(find rxn -regextype $_t $_q "$_rx" -print0 | sort -z | od -c)" \
            "$("$BIN" find rxn -regextype $_t $_q "$_rx" -print0 | sort -z | od -c)"
    done; done
done

# -execdir in a directory that cannot be entered: the directory is what is named, not the command,
# and nothing runs.
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p xdn/ro; : > xdn/ro/f; chmod 400 xdn/ro
    _k=0; _ko=$("$BIN" find xdn -name f -execdir echo RAN {} \; 2>xdn.err) || _k=$?
    expect_eq "-execdir: no entry to the directory" "1||kriya find: xdn/ro: permission denied" "$_k|$_ko|$(cat xdn.err)"
    # ⛔ A failed -delete is false: what follows it is not run for a file that is still there.
    mkdir -p xdn/del; : > xdn/del/f; chmod 500 xdn/del
    for _a in "-name f -delete -print" "-name f ! -delete -print" "-name f -delete -o -print"; do
        # shellcheck disable=SC2086
        _g=0; _go=$(find xdn/del $_a 2>/dev/null) || _g=$?
        # shellcheck disable=SC2086
        _k=0; _ko=$("$BIN" find xdn/del $_a 2>/dev/null) || _k=$?
        expect_eq "find $_a where nothing can be deleted (exit|output)" "$_g|$_go" "$_k|$_ko"
    done
    chmod 700 xdn/del; rm -r xdn/del
    # ⭐ THE TYPE COMES FROM THE DIRECTORY. One that can be read and not searched has names and types
    # and no stats, and GNU answers -type there. ⛔ `-type f` was false of every file, and
    # `! -type f` true, with an error for each entry.
    mkdir xdn/ro2; chmod 700 xdn/ro; ln -s f xdn/ro/l; mkdir xdn/ro/s; chmod 400 xdn/ro
    for _a in "" "-type f" "-type l" "! -type f" "-type d" "-name f" "-name s -prune -o -print" \
              "-size 0" "-empty" "-perm 644 -o -print" "-newer xdn -o -print" "-type f -size 0" \
              "-maxdepth 1 -type d" "-depth -name s" "-prune" "-mindepth 2 -prune" "-mindepth 2 -prune -o -print" \
              "-mindepth 2 ! -prune" "-name f -prune -o -print" "-depth -mindepth 2 -prune"; do
        # shellcheck disable=SC2086
        _g=0; _go=$(find xdn $_a 2>xg.err | sort | tr '\n' ' ') || _g=$?
        # shellcheck disable=SC2086
        _k=0; _ko=$("$BIN" find xdn $_a 2>xk.err | sort | tr '\n' ' ') || _k=$?
        expect_eq "a directory without x: find $_a (output|errors)" \
            "$_go|$(wc -l < xg.err | tr -d ' ')" "$_ko|$(wc -l < xk.err | tr -d ' ')"
    done
    chmod 700 xdn/ro
fi

# A command that cannot run is a "no" for -exec, and what is said is why. ⚠ It also makes find exit 1:
# a kriya decision for the `;` form, where GNU says so and exits 0.
printf 'echo "script $*"\n' > x195/nohash; chmod +x x195/nohash; : > x195/noex
for _c in x195/noex x195/noex/x x195/sub x195/nosuch x195/nohash; do
    for _e in "{} ;" "{} +"; do
        # shellcheck disable=SC2086
        _g=1; _go=$(find x195/a -exec "$_c" $_e -print 2>xg.err) || true
        case $_c in */nohash) _g=0 ;; esac
        # shellcheck disable=SC2086
        _k=0; _ko=$("$BIN" find x195/a -exec "$_c" $_e -print 2>xk.err) || _k=$?
        expect_eq "-exec $_c $_e (exit|output|errors)" "$_g|$_go|$(wc -l < xg.err | tr -d ' ')" \
            "$_k|$_ko|$(wc -l < xk.err | tr -d ' ')"
    done
done
_try "$BIN" find x195/a -exec x195/noex \;
expect_eq "-exec of a file that is not executable: why" "kriya find: x195/noex: permission denied" "$_ke"

# A directory removed under the walk has ended. ⛔ It was an error, for find and all who read one.
mkdir gone195; _o=$(cd gone195 && rmdir ../gone195 && { _k=0; "$BIN" find . -print || _k=$?; echo "rc=$_k"; } 2>&1)
expect_eq "find in a directory that has been removed" ".
rc=0" "$_o"

# -empty is not true of a directory that could not be read. /proc/PID/net of a zombie opens and
# then fails to read.
if [ -d /proc/self/net ] && command -v python3 >/dev/null 2>&1; then
    _o=$(python3 -I - "$BIN" <<'X'
import os, subprocess, sys
p = os.fork()
if p == 0: os._exit(0)
os.waitid(os.P_PID, p, os.WEXITED | os.WNOWAIT)
d = '/proc/%d/net' % p
r = subprocess.run([sys.argv[1], 'find', d, '-maxdepth', '0', '-empty'], capture_output=True, text=True)
print(r.returncode, r.stdout, r.stderr.replace(d, 'NET').strip(), sep='|')
X
)
    expect_eq "-empty of a directory that cannot be read" "1||kriya find: NET: invalid argument" "$_o"
fi

# ⛔ A NAME CANNOT DRIVE THE TERMINAL. -print shows a control byte as `?` there, as GNU does, and
# as itself everywhere else; -print0 is for programs and never changes one.
mkdir tty195; for _n in 'esc\033[31mred' 'nl\nx' 'del\177' 'tab\tx' 'bel\007' plain 'a b'; do
    : > "tty195/$(printf "$_n")"
done
if script -qec true /dev/null >/dev/null 2>&1; then
    for _a in -print "" "-print -name nope" "-print0 -name nope"; do
        expect_eq "find $_a to a terminal" \
            "$(LC_ALL=C script -qec "find tty195 -type f $_a" /dev/null </dev/null | tr -d '\r' | sort | od -c)" \
            "$(LC_ALL=C script -qec "'$BIN' find tty195 -type f $_a" /dev/null </dev/null | tr -d '\r' | sort | od -c)"
    done
    # Letters that are not ASCII are shown whatever the locale; half of one is not.
    : > "tty195/$(printf 'u\303\251')"; : > "tty195/$(printf 'half\303')"
    expect_eq "UTF-8 is shown, a broken sequence is not" "$(printf 'tty195/half?\ntty195/u\303\251')" \
        "$(script -qec "'$BIN' find tty195 -name 'u*' -o -name 'half*'" /dev/null </dev/null | tr -d '\r' | sort)"
fi
expect_eq "find to a pipe changes nothing" "$(find tty195 | sort | od -c)" "$("$BIN" find tty195 | sort | od -c)"

# ⛔ A path and its terminator are ONE write. They were two, so the output of another find on the same
# pipe could land between them, and `-print0 | xargs -0 rm` was handed two names as one. A pipe in
# packet mode keeps each write apart: every one must end with a whole record. ⚠ Not by running three
# finds and looking for a torn name: a write longer than PIPE_BUF may be split by the kernel.
if command -v python3 >/dev/null 2>&1; then
    for _a in -print -print0; do
        _o=$(python3 -I - "$BIN" $_a <<'X'
import os, subprocess, sys
r, w = os.pipe2(os.O_DIRECT)
p = subprocess.Popen([sys.argv[1], 'find', 'x195', sys.argv[2]], stdout=w)
os.close(w)
end = b'\0' if sys.argv[2] == '-print0' else b'\n'
torn = n = 0
while True:
    b = os.read(r, 65536)
    if not b: break
    n += b.count(end)
    torn += not b.endswith(end)
print(n, torn, p.wait())
X
)
        expect_eq "$_a: no write ends inside a record (records|torn|exit)" "$(find x195 | wc -l | tr -d ' ') 0 0" "$_o"
    done
fi

# --- summary ---
TOTAL=$((PASS + FAIL))
printf '%d passed, %d failed (%d total)\n' "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
