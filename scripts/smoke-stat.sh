#!/bin/sh
# smoke-stat.sh — behavioural test for `kriya stat`.
#
# Covers the format-string engine: every specifier we ship, the
# escape-handling differences between `-c` and `--printf`, `-L`
# dereference, `-t` terse column order, and the per-operand
# partial-failure exit.

set -e

# ⛔ GNU's `ls` and `stat` honour QUOTING_STYLE and kriya does not, so a host
# exporting it fails every quoted comparison below at once — blaming kriya for
# the shell's environment. ⚠ Same shape as du/df's BLOCK_SIZE and echo's
# POSIXLY_CORRECT: if kriya ignores a variable, the ORACLE must ignore it too.
# ⭐ Caught by the hostile-environment matrix run, not by CI.
unset QUOTING_STYLE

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
        printf "FAIL %s: expected '%s', got '%s'\n" "$1" "$2" "$3" >&2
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
echo "hello!" > regfile           # 7 bytes
chmod 0640 regfile
mkdir adir
chmod 0755 adir
ln -s regfile alink

# --- %n, %s, %a, %A, %f, %F ---
expect_eq "%n"        "regfile"               "$("$BIN" stat -c "%n" regfile)"
expect_eq "%s"        "7"                     "$("$BIN" stat -c "%s" regfile)"
expect_eq "%a regfile" "640"                  "$("$BIN" stat -c "%a" regfile)"
expect_eq "%a adir"    "755"                  "$("$BIN" stat -c "%a" adir)"
expect_eq "%A regfile" "-rw-r-----"           "$("$BIN" stat -c "%A" regfile)"
expect_eq "%A adir"    "drwxr-xr-x"           "$("$BIN" stat -c "%A" adir)"
expect_eq "%A alink"   "lrwxrwxrwx"           "$("$BIN" stat -c "%A" alink)"
expect_eq "%F regfile" "regular file"         "$("$BIN" stat -c "%F" regfile)"
expect_eq "%F adir"    "directory"            "$("$BIN" stat -c "%F" adir)"
expect_eq "%F alink"   "symbolic link"        "$("$BIN" stat -c "%F" alink)"

# %f hex raw mode — compare against GNU.
gnu_f=$(stat -c "%f" regfile)
my_f=$("$BIN" stat -c "%f" regfile)
expect_eq "%f matches GNU" "$gnu_f" "$my_f"

# --- numeric fields ---
gnu_uid=$(stat -c "%u" regfile)
gnu_gid=$(stat -c "%g" regfile)
gnu_ino=$(stat -c "%i" regfile)
gnu_h=$(stat -c "%h" regfile)
expect_eq "%u" "$gnu_uid" "$("$BIN" stat -c "%u" regfile)"
expect_eq "%g" "$gnu_gid" "$("$BIN" stat -c "%g" regfile)"
expect_eq "%i" "$gnu_ino" "$("$BIN" stat -c "%i" regfile)"
expect_eq "%h" "$gnu_h"   "$("$BIN" stat -c "%h" regfile)"

# --- epoch times ---
gnu_X=$(stat -c "%X" regfile)
gnu_Y=$(stat -c "%Y" regfile)
gnu_Z=$(stat -c "%Z" regfile)
expect_eq "%X" "$gnu_X" "$("$BIN" stat -c "%X" regfile)"
expect_eq "%Y" "$gnu_Y" "$("$BIN" stat -c "%Y" regfile)"
expect_eq "%Z" "$gnu_Z" "$("$BIN" stat -c "%Z" regfile)"

# --- %B always 512 on Linux ---
expect_eq "%B" "512" "$("$BIN" stat -c "%B" regfile)"

# %o (st_blksize) — compare to GNU.
gnu_o=$(stat -c "%o" regfile)
expect_eq "%o" "$gnu_o" "$("$BIN" stat -c "%o" regfile)"

# %b blocks — compare to GNU.
gnu_b=$(stat -c "%b" regfile)
expect_eq "%b" "$gnu_b" "$("$BIN" stat -c "%b" regfile)"

# --- %% literal ---
expect_eq "%%" "100% done" "$("$BIN" stat -c "100%% done" regfile)"

# --- literal text in format ---
expect_eq "literal mix" "size=7 mode=640" "$("$BIN" stat -c "size=%s mode=%a" regfile)"

# --- -c auto-newline ---
nl=$("$BIN" stat -c "%n" regfile alink | tr -dc '\n' | wc -c | tr -d ' ')
expect_eq "-c auto-newlines (2)" "2" "$nl"

# --- --printf interprets escapes, no auto-newline ---
out=$("$BIN" stat --printf="%n=%s\n" regfile)
expect_eq "--printf \\n"    "regfile=7"     "$out"

# Tab escape.
out=$("$BIN" stat --printf="%n\t%s" regfile)
expect_eq "--printf \\t"    "$(printf 'regfile\t7')" "$out"

# No auto-newline: count newlines emitted = the format's own.
nl=$("$BIN" stat --printf="%n" regfile alink | tr -dc '\n' | wc -c | tr -d ' ')
expect_eq "--printf no newlines" "0" "$nl"

# --- -L dereferences symlinks ---
expect_eq "-L on alink"     "regular file"   "$("$BIN" stat -L -c "%F" alink)"
expect_eq "no -L on alink"  "symbolic link"  "$("$BIN" stat -c "%F" alink)"

# Size differs under -L (link size is target-path-length; target file is 7).
expect_eq "-L size"         "7"              "$("$BIN" stat -L -c "%s" alink)"

# --- -t terse: 16 space-separated columns, GNU layout ---
cols=$("$BIN" stat -t regfile | awk '{print NF}')
expect_eq "terse 16 columns" "16" "$cols"

# ⭐ ALL SIXTEEN columns since 1.6.12. The 15th is %W, the birth time, which
# stat(2) does not carry — kriya printed 0 there and this compared only 1-14.
# It comes from statx(2) now, as GNU's does.
expect_eq "terse matches GNU, all 16 columns" "$(stat -t regfile)" "$("$BIN" stat -t regfile)"

# --- missing file ---
expect_exit "missing"      1 "$BIN" stat ghost
expect_exit "no operands"  2 "$BIN" stat

# --- multi-operand partial failure ---
rc=0
out=$("$BIN" stat -c "%n" regfile ghost alink 2>/dev/null) || rc=$?
expect_eq "partial-failure rc" "1" "$rc"
expected="regfile
alink"
expect_eq "partial-failure out" "$expected" "$out"

# --- unknown vs unimplemented specifiers (v1.2.1) ---
out=$("$BIN" stat -c "%q" regfile)
# ⚠ GNU prints '?' for an unknown specifier, NOT the source bytes — verified
# with `stat -c '%q'`. This case asserted "%q" until v1.2.1 and was wrong; the
# source comment it was written from claimed the literal echo was "GNU
# behaviour". A test that pins the wrong oracle is worse than no test.
# ⚠ Ask GNU rather than freezing its answer. The literal '?' is a parity claim
# about a default branch in GNU's stat.c — exactly the shape that let the
# `find -exec` argv[0] bug hide for two releases, where the local GNU's version
# decided whether the test passed. Comparing at runtime cannot go stale.
expect_eq "unknown %q matches GNU" "$(stat --format="%q" regfile 2>/dev/null)" "$out"

# ⛔ A specifier GNU DEFINES that kriya cannot render must not be echoed back as
# its own source text. `stat -c %y` printed the two bytes "%y" where a timestamp
# belonged and exited 0 — a script substituting that into a filename or a
# comparison got literal garbage with every sign of success.
# ⭐ THE LIST IS EMPTY as of 1.6.12. It shrank a release at a time — %x/%y/%z at
# v1.2.5, %U/%G at 1.5.0, %N at 1.5.3 — and %w, the last, went red here exactly
# as this block promised when statx(2) arrived. What replaced it is the 1.6.12
# block's GNU comparison of %w and %W.

# --- %U / %G: owner and group NAMES (1.5.0) ---
#
# ⛔ COMPARED AT RUNTIME, NEVER ASSERTED AS A LITERAL. The right answer here is
# a property of the MACHINE's /etc/passwd — this box's uid 1000 is `macro` and
# CI's runner is somebody else — so `expect_eq "%U" "macro"` would be asserting
# the laptop it was written on. Every case below asks GNU.
expect_eq "%U matches GNU" "$(stat -c '%U' regfile)" "$("$BIN" stat -c '%U' regfile)"
expect_eq "%G matches GNU" "$(stat -c '%G' regfile)" "$("$BIN" stat -c '%G' regfile)"
expect_eq "%U %G %u %g together" \
    "$(stat -c '%U|%G|%u|%g' regfile)" "$("$BIN" stat -c '%U|%G|%u|%g' regfile)"
# A root-owned path exercises a DIFFERENT entry than the test user's own.
expect_eq "%U of a root-owned path" "$(stat -c '%U|%G' /)" "$("$BIN" stat -c '%U|%G' /)"
# ⚠ An id with no passwd entry renders as the literal string `UNKNOWN`, not as
# the number and not as an empty field. It cannot be produced without chown
# privileges, so it is asserted in the unit tests and in the container run
# instead of here — noted so the gap is deliberate rather than forgotten.
rc=0; "$BIN" stat -c '%U' regfile >/dev/null 2>&1 || rc=$?
expect_eq "%U now exits 0" "0" "$rc"

# --- %N: the quoted name (1.5.3) ---
#
# ⭐ These CAN be absolutes, unlike the %U/%G cases above: quoting output is a
# pure function of the bytes in the name, not of the machine. ⚠ Compared
# against GNU as well, so a rule change upstream still shows up.
# ⛔ GNU 9.12 QUOTES `%N` ONLY WHEN NEEDED (shell-escape), where 9.4–9.11 always
# quoted (shell-escape-always), and kriya follows since 1.8.8: `plain`, not
# `'plain'` (docs/audit/2026-11-03-gnu-9.12-parity.md § 5). GNU reads QUOTING_STYLE
# for `%N` on every version, so `shell-escape` gives 9.12's rule on all four: it is
# 9.12's default, and 9.4–9.11 read it for a format that CONTAINS `%N`. ⚠ Only
# there: before 9.12 the variable is read only then, so `%-8N|` alone, `%Qn`, the
# default format and `-t` are probed below instead. kriya itself never reads it
# (ADR 0017).
GNU_QS_N="QUOTING_STYLE=shell-escape"
qn_same() {
    label=$1; name=$2
    : > "$name" 2>/dev/null || return 0
    g=$(env $GNU_QS_N stat -c '%N' "$name" | od -An -c)
    k=$("$BIN" stat -c '%N' "$name" | od -An -c)
    expect_eq "%N $label" "$g" "$k"
    rm -f "$name"
}
qn_same "plain stays bare"       'plain'
qn_same "space"                  'a b'
qn_same "single quote"           "it's"
qn_same "double quote"           'has"quote'
qn_same "both quotes"            'a'"'"'b"c'
qn_same "tab"                    "$(printf 'tab\there')"
qn_same "newline"                "$(printf 'new\nline')"
qn_same "leading tab"            "$(printf '\tlead')"
qn_same "shell metachars"        'a$b`c;d&e'
qn_same "tilde and dash"         '~x-y'
# ⛔ ABSOLUTES, both ways: a plain name bare and a spaced one quoted. Comparing only
# against GNU would pass an implementation that quoted nothing, or everything.
: > plainname; : > 'spaced name'
expect_eq "%N quotes only where needed: plain" "plainname"     "$("$BIN" stat -c '%N' plainname)"
expect_eq "%N quotes only where needed: space" "'spaced name'" "$("$BIN" stat -c '%N' 'spaced name')"
expect_eq "%n never quotes"  "spaced name"   "$("$BIN" stat -c '%n' 'spaced name')"
rm -f plainname 'spaced name'
# Symlink form.
: > tgt; ln -sf tgt 'link name' 2>/dev/null
if [ -L 'link name' ]; then
    expect_eq "%N symlink form" "$(env $GNU_QS_N stat -c '%N' 'link name')" \
                                "$("$BIN" stat -c '%N' 'link name')"
    expect_eq "%N symlink absolute" "'link name' -> tgt" "$("$BIN" stat -c '%N' 'link name')"
fi
rm -f tgt 'link name'
# --- %x / %y / %z render (v1.2.5) ---
# ⚠ Compared under TZ=UTC on the GNU side: kriya is UTC-only until tzfile
# parsing lands (ADR 0007) and prints a literal +0000 offset. Under TZ=UTC the
# two are byte-identical; without it GNU renders local time and they differ by
# design, not by defect.
"$BIN" touch -t 202503151030.45 timespec_ref
for spec in %x %y %z; do
    expect_eq "stat $spec matches GNU (UTC)" \
        "$(TZ=UTC stat -c "$spec" timespec_ref)" "$("$BIN" stat -c "$spec" timespec_ref)"
done
expect_eq "combined format with %y" \
    "$(TZ=UTC stat -c '%n %s %y' timespec_ref)" "$("$BIN" stat -c '%n %s %y' timespec_ref)"
# Epoch zero, where the nanosecond padding is most likely to be wrong.
"$BIN" touch -t 197001010000 epoch_zero
# ⛔ THE YEAR WAS CUT TO FOUR DIGITS until 1.9.5: 10000-01-01 was printed as 0000-01-01. Only a
# tmpfs keeps such times; elsewhere the file system clamps them and this compares less.
if [ -w /dev/shm ]; then
    _far=$(mktemp /dev/shm/kriya-stat.XXXXXX)
    for _t in 253402300800 -99999999999.5 -62167219201 67768036191676799 67768036191676800 -67768040609740801.25; do
        touch -d "@$_t" "$_far"
        expect_eq "stat %x %y at @$_t" "$(TZ=UTC stat -c '%x|%y|%-50y|' "$_far")" "$("$BIN" stat -c '%x|%y|%-50y|' "$_far")"
    done
    rm "$_far"
fi
expect_eq "stat %y at epoch zero" \
    "$(TZ=UTC stat -c %y epoch_zero)" "$("$BIN" stat -c %y epoch_zero)"

# ...while implemented ones are untouched.
expect_eq "%s still works" "$(stat -c %s regfile)" "$("$BIN" stat -c %s regfile)"
expect_eq "%n still works" "$(stat -c %n regfile)" "$("$BIN" stat -c %n regfile)"

# --- 1.6.12: the printf engine, birth time, and the default format ----------
#
# ⛔ EVERY CASE ASKS GNU, under `TZ=UTC LC_ALL=C`: UTC because kriya is UTC-only
# (ADR 0007), C because GNU groups digits for `'` in other locales and kriya
# has no locale. The oracle ignores what kriya ignores.
# ⚠ GNU's directive is `%[flags][width][.precision]` and the flags it KEEPS
# depend on the kind — strings take only `-`, unsigned numbers `'-0`, octal and
# hex `-#0`, signed `'-+ 0` — so a flag that is valid on one specifier is
# silently dropped on another. kriya ignored every modifier before 1.6.12 and
# printed `%10s` as a bare size.
mkdir -p d612 && cd d612
echo "hello!" > f; chmod 0640 f; : > empty; mkdir dd; ln -s f ln
cd ..
ST_GNU_ENV=   # words for GNU's side only; see qn_same
st_same() {   # st_same <format> <operand...>
    _f=$1; shift
    expect_eq "stat -c '$_f' $*" \
        "$(cd d612 && env TZ=UTC LC_ALL=C $ST_GNU_ENV stat -c "$_f" "$@" 2>&1)" \
        "$(cd d612 && TZ=UTC LC_ALL=C "$BIN" stat -c "$_f" "$@" 2>&1)"
}
for _fmt in '%10s|' '%-10s|' '%010s' '%+s' '%#a' '%05a' '%-5a|' '%#f' '%#o' \
            '%.3Y' '%12.4Y' '%.0Y' '%.9X' '%.30Y' "%'s" '% d' '%+i' '%-#15x' \
            '%-7n|' '%.2n' '%-12U|%8G|'; do
    st_same "$_fmt" f dd
done
# Birth time: from statx(2), or `-` / `0` on a filesystem without one — both
# sides make the same call, so the comparison holds either way.
for _fmt in '%w' '%W' '%.3W'; do st_same "$_fmt" f; done
# The device specifiers: %H/%L split a device number, %r/%R are the raw rdev.
st_same '%Hd,%Ld' f
st_same '%Hr,%Lr|%r|%R|%t|%T' /dev/null
st_same '%m' f
st_same '%F' empty
# ⛔ BEFORE 9.12, `%N` WAS QUOTED ONLY IF THE FORMAT CONTAINED THE BYTES `%N`, so
# `%-20N` alone printed the name BARE. 9.12, and kriya since 1.8.8, quote it where
# needed whatever the format. `f` needs nothing, so `%-20N|` compares on every version.
st_same '%-20N|' f
ST_GNU_ENV=$GNU_QS_N   # both formats contain `%N`; see qn_same
st_same '%-20N|%N' f
st_same '%N' ln
ST_GNU_ENV=
# ⭐ 9.12's other quoting (1.8.8): `%N` with a modifier and nothing else, `%Qn`, the
# default format's `File:` line and `-t`'s first field. No variable makes 9.4–9.11
# do these, so PROBE: an oracle that knows `%Qn` is 9.12-style, and is compared
# against; on an older one kriya's answer is asserted directly.
: > 'd612/a b'; ln -s 'a b' 'd612/l b'
GNU_STQ=0
[ "$(cd d612 && LC_ALL=C stat -c '%Qn' 'a b' 2>/dev/null)" = "'a b'" ] && GNU_STQ=1
# What of the output is asked: all of it, the default format's first line, or -t's first field.
# ⚠ Named functions, not "cut -d' ' -f1" in a variable: splitting that mangles the quoted space.
_st_all() { cat; }
_st_line1() { head -n 1; }
# ⚠ Not `cut -f1`: a quoted name can hold a space. Fifteen fields follow the name.
_st_field1() { awk '{ s = $1; for (i = 2; i <= NF - 15; i++) s = s " " $i; print s }'; }
ST_Q_CUT=_st_all
st_q() {   # st_q <name> <kriya's answer> <stat-args...>
    _n=$1; _x=$2; shift 2
    _k=$(cd d612 && TZ=UTC LC_ALL=C "$BIN" stat "$@" 2>&1 | $ST_Q_CUT)
    if [ "$GNU_STQ" = 1 ]; then
        expect_eq "$_n" "$(cd d612 && env -u QUOTING_STYLE TZ=UTC LC_ALL=C stat "$@" 2>&1 | $ST_Q_CUT)" "$_k"
    else
        expect_eq "$_n" "$_x" "$_k"
    fi
}
st_q "%-8N| quotes a name with a space"       "'a b'   |"               -c '%-8N|' 'a b'
st_q "%-12N| pads name and target apart"      "'l b'        -> 'a b'       |" -c '%-12N|' 'l b'
st_q "%Qn quotes where needed"                "'a b'"                   -c '%Qn' 'a b'
st_q "%Qn leaves a plain name bare"           "f"                       -c '%Qn' f
st_q "%Qn has no target"                      "ln"                      -c '%Qn' ln
st_q "%-8Qn| pads the quoted name"            "'a b'   |"               -c '%-8Qn|' 'a b'
st_q "%n beside %Qn"                          "a b|'a b'"               -c '%n|%Qn' 'a b'
st_q "%QN is an unknown directive"            "?N"                      -c '%QN' 'a b'
ST_Q_CUT=_st_line1   # the other lines are compared above, on plain names
st_q "the default format quotes File:"        "  File: 'a b'"           'a b'
st_q "...and a symlink's target"              "  File: 'l b' -> 'a b'"  'l b'
ST_Q_CUT=_st_field1
st_q "-t quotes its first field"              "'a b'"                   -t 'a b'
ST_Q_CUT=_st_all
rm -f 'd612/a b' 'd612/l b'
# ⛔ `%%` with modifiers, and a directive the format ENDS inside, are fatal: GNU
# exits 1 before printing anything. A lone trailing `%` is a literal.
for _fmt in '%5%' '%5' '%-.3'; do
    expect_exit "stat -c '$_fmt' exits 1" 1 "$BIN" stat -c "$_fmt" d612/f
    expect_exit "...and GNU agrees"       1 stat -c "$_fmt" d612/f
    expect_eq "...printing nothing" "" "$("$BIN" stat -c "$_fmt" d612/f 2>/dev/null)"
    case "$("$BIN" stat -c "$_fmt" d612/f 2>&1)" in
        *"invalid directive"*) PASS=$((PASS + 1)) ;;
        *) FAIL=$((FAIL + 1)); printf "FAIL stat -c '%s': no 'invalid directive'\n" "$_fmt" >&2 ;;
    esac
done
st_same '100%' f
# ⭐ THE DEFAULT FORMAT, byte for byte — including the Birth line, and GNU's
# separate layout for a device file (`Device type:` in place of `Links:`'s pad).
for _o in f empty dd /dev/null; do
    expect_eq "stat $_o (default format)" \
        "$(cd d612 && TZ=UTC LC_ALL=C stat "$_o")" "$(cd d612 && "$BIN" stat "$_o")"
done
# ⚠ A symlink's ATIME LINE IS DROPPED, and only its. Printing ` -> f` reads the
# link, and on a strictatime mount (this box's /tmp) every read bumps the atime
# — so whichever of the two runs second sees the first one's read. The line is
# covered by the operands above; everything else about the symlink is compared.
expect_eq "stat ln (default format, atime line aside)" \
    "$(cd d612 && TZ=UTC LC_ALL=C stat ln | sed '/^Access: [0-9]/d')" \
    "$(cd d612 && "$BIN" stat ln | sed '/^Access: [0-9]/d')"
expect_eq "stat -t on a device and a directory" \
    "$(cd d612 && stat -t /dev/null dd)" "$(cd d612 && "$BIN" stat -t /dev/null dd)"

# --- 1.6.16: %C is the SELinux context, or `?` and exit 1 ---------------------
#
# ⛔ `%C` PRINTED `?` AND EXITED 0, as an unknown directive does, so a script could
# not tell "no context" from "not implemented". GNU reads `security.selinux` and,
# where there is none, prints `?` too — and exits 1, *failed to get security
# context*. ⚠ Its reason depends on the build: CI's libselinux GNU says *No data
# available*, a GNU without libselinux says *Operation not supported*. Bytes and
# exit status are compared; the reason is not.
printf 'x\n' > c16f
ln -sf c16f c16l
for _a in "-c %C c16f" "-c %C c16l" "-L -c %C c16l" "--printf %C\n c16f" "-c [%-5C] c16f" "-c %n:%C c16f c16f"; do
    _grc=0; stat $_a > c16_g.out 2>/dev/null || _grc=$?
    _krc=0; "$BIN" stat $_a > c16_k.out 2>/dev/null || _krc=$?
    expect_eq "stat $_a" "$_grc|$(cat c16_g.out)" "$_krc|$(cat c16_k.out)"
done
err=$("$BIN" stat -c %C c16f 2>&1 >/dev/null || true)
case "$err" in
    *"failed to get security context"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL stat %%C diagnostic:\ngot: '%s'\n" "$err" >&2 ;;
esac
# ⚠ An UNKNOWN directive is still `?` at exit 0, as GNU's is.
expect_eq "stat %@ stays ? at exit 0" "0|?" "$(r=0; o=$("$BIN" stat -c %@ c16f) || r=$?; echo "$r|$o")"

# --- 1.6.17: a width or precision past INT_MAX ------------------------------
#
# ⛔ THEY WRAPPED: `%18446744073709551617n` was a width of 1 and printed the name
# at exit 0 — and below the wrap a large one HUNG, the padding one `write(2)` per
# byte. GNU hands the field to glibc, which refuses one past INT_MAX, and prints
# NOTHING in its place, the rest of the format going on. ⚠ And GNU EXITS 0: it
# never checks. kriya prints GNU's bytes and exits 1, deliberately — a field
# that was asked for and not printed is a failure — so the bytes are compared
# and kriya's exit status is asserted.
st17() {   # st17 <label> <stat args...>
    _l=$1; shift
    _grc=0; (cd d612 && stat "$@") > st17_g.out 2>/dev/null || _grc=$?
    _krc=0; (cd d612 && timeout 10 "$BIN" stat "$@") > st17_k.out 2>/dev/null || _krc=$?
    if cmp -s st17_g.out st17_k.out && [ "$_grc:$_krc" = "0:1" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL stat %s: GNU exit %s, kriya exit %s (want 0, 1), bytes %s\n' "$_l" \
            "$_grc" "$_krc" "$(cmp -s st17_g.out st17_k.out && echo same || echo differ)" >&2
    fi
}
for _f in '%18446744073709551617n' '%2147483648n' 'a%2147483648nb' '%9223372036854775807s' \
          '%.2147483648n' '%.18446744073709551617s' '%2147483648s' '%-2147483648a|' \
          '%2147483648Y' '%2147483648.0Y' '%2147483648X|%n' '%.2147483648i|%i'; do
    st17 "-c '$_f'" -c "$_f" f
done
st17 "--printf, two files" --printf '%2147483648n|%n\n' f f
# ⚠ `timeout`: a regression here pads two gigabytes a byte at a time.
err=$(cd d612 && timeout 10 "$BIN" stat -c '%2147483648n' f 2>&1 >/dev/null || true)
expect_eq "the field is named" "kriya stat: %2147483648n: invalid field width" "$err"
err=$(cd d612 && timeout 10 "$BIN" stat -c '%.2147483648n' f 2>&1 >/dev/null || true)
expect_eq "the precision is named" "kriya stat: %.2147483648n: invalid precision" "$err"
# ⚠ Up to INT_MAX a field prints, a buffer at a time: 100,000,000 columns took
# 50 s. Each is summed on both sides rather than held.
for _f in '%100000000n|' '%-100000000n|' '%.100000000i|' '%100000000Y|' \
          '%-100000000.3Y|' '%100000000.3Y|' '%.100000000Y|'; do
    expect_eq "stat -c '$_f', fast" \
        "$(cd d612 && stat -c "$_f" f | cksum)" \
        "$(cd d612 && timeout 10 "$BIN" stat -c "$_f" f | cksum)"
done

# --- 1.9.5: the mount point, from a directory deeper than a path may be long ---
( mkdir far && cd far && _i=0
  while [ $_i -lt 25 ]; do _d=$(printf '%0200d' $_i); mkdir "$_d"; cd -P "./$_d" 2>/dev/null || exit 1; _i=$((_i + 1)); done
  : > f; mkdir s
  for _a in . ./; do                                       # GNU has no answer for a name in it
      [ "$(stat -c %m $_a)" = "$("$BIN" stat -c %m $_a)" ] || echo "stat -c %m $_a"
  done
) > far.out 2>&1
expect_eq "stat -c %m, 5,000 bytes deep" "" "$(cat far.out)"

# --- 1.9.5: a format given is a format used, and the last one counts ---------
# ⛔ `--printf` won over a later `-c`, and an empty format counted as none, so `stat -c "$FMT"` with
# FMT unset printed the eight-line report.
st195() {   # st195 <label> <stat args...> — bytes, status and lines on stderr, against GNU
    _l=$1; shift
    _grc=0; (cd d612 && env TZ=UTC LC_ALL=C $ST_GNU_ENV stat "$@") > s195_g.out 2>s195_g.err || _grc=$?
    _krc=0; (cd d612 && TZ=UTC LC_ALL=C "$BIN" stat "$@") > s195_k.out 2>s195_k.err || _krc=$?
    expect_eq "$_l" "rc=$_grc stderr=$(wc -l < s195_g.err) $(od -c s195_g.out)" \
        "rc=$_krc stderr=$(wc -l < s195_k.err) $(od -c s195_k.out)"
}
st195 "--printf then -c"      --printf='%s\n' -c '%n' f
st195 "-c then --printf"      -c '%n' --printf='%s\n' f
st195 "-c twice"              -c '%n' -c '%s' f
st195 "--printf then --format" --printf='%s\n' --format='%n\n' f
st195 "-c ''"                 -c '' f f
st195 "--printf ''"           --printf= f f
st195 "-c '' -t"              -c '' -t f
st195 "-t --printf ''"        -t --printf= f
st195 "--printf %s, -c ''"    --printf=%s -c '' f
st195 "-t -c %n"              -t -c %n f

# --- 1.9.5: --printf's escapes ---
# ⛔ stat decoded six by itself and wrote the others out as text: `\012` was a NUL and `12`, `\x41`
# itself. ⚠ An unknown one loses its backslash, with a warning, at exit 0.
for _e in '\n' '\t' '\r' '\a' '\b' '\e' '\f' '\v' '\"' '\\' "\\'" '\0' '\7' '\12' '\012' '\0101' '\101' '\1012' \
          '\377' '\777' '\8' '\x4' '\x41' '\x412' '\xg' '\x' '\c' '\q' '\%s' '\'; do
    st195 "--printf '$_e'"        --printf="$_e" f
    st195 "--printf 'a%s${_e}b'"  --printf="a%s${_e}b" f
done
expect_eq "an unknown escape is named" "kriya stat: warning: unrecognized escape '\q'" \
    "$("$BIN" stat --printf='\q' d612/f 2>&1 >/dev/null)"
expect_eq "a backslash at the end" "kriya stat: warning: backslash at end of format" \
    "$("$BIN" stat --printf='\' d612/f 2>&1 >/dev/null)"
st195 "-c leaves escapes alone" -c '\n\101%n\' f

# --- 1.9.5: seconds with a fraction before 1970 ---
# ⛔ A file time is its second rounded down and a fraction, and `%.3Y` put the two side by side: half a
# second before 1970 was `-1.500`, another instant. It is `-0.500`, minus zero included.
for _t in '1969-12-31 23:59:59' '1969-12-31 23:59:59.000000001' '1969-12-31 23:59:59.5' \
          '1969-12-31 23:59:59.999999999' '1969-12-31 23:59:58.25' '1960-06-01 00:00:00.123456789' \
          '1970-01-01 00:00:00' '1970-01-01 00:00:00.5'; do
    touch -d "$_t UTC" d612/old
    for _f in '%Y|%.Y|%.0Y' '%.1Y|%.3Y|%.6Y|%.9Y|%.12Y' '%15.2Y|%-15.2Y|%015.2Y' '%+.2Y|% .2Y|%5Y|%05Y'; do
        st195 "%Y of $_t: $_f" -c "$_f" old
    done
done

# --- 1.9.5: a symlink that cannot be read ---
# ⛔ The target was left out in silence, at exit 0, as if the file were no link.
_SE="python3 -I $ROOT/scripts/fault-run.py readlink=13 --"
if $_SE readlink d612/ln > /dev/null 2>&1 || [ $? != 125 ]; then
    for _f in '%N|%s' '[%-9N]' '%n'; do
        expect_eq "stat -c '$_f' of an unreadable link" \
            "$(cd d612; r=0; o=$(env $GNU_QS_N $_SE stat -c "$_f" ln 2>/dev/null) || r=$?; echo "$r $o")" \
            "$(cd d612; r=0; o=$($_SE "$BIN" stat -c "$_f" ln 2>/dev/null) || r=$?; echo "$r $o")"
    done
    expect_eq "...with the reason" "kriya stat: cannot read symbolic link 'd612/ln': permission denied" \
        "$($_SE "$BIN" stat d612/ln 2>&1 >/dev/null || true)"
    expect_eq "...and the rest of the report" "1 8" \
        "$(r=0; $_SE "$BIN" stat d612/ln >s195_k.out 2>/dev/null || r=$?; echo "$r $(wc -l < s195_k.out)")"
else
    echo "skip: nothing can be traced here -- an unreadable symlink is not exercised"
fi

# --- 1.9.5: `-` is standard input ---
# ⛔ It was looked up as a file called `-`, which `./-` names.
_qn='%N|%n'; if [ "$GNU_STQ" = 1 ]; then _qn='%N|%n|%Qn'; fi
for _f in '%F %s %i' "$_qn" '%a %U %h' '%y %w %.3W'; do
    expect_eq "stat -c '$_f' -, a file" "$(env TZ=UTC LC_ALL=C $GNU_QS_N stat -c "$_f" - < d612/f)" \
        "$("$BIN" stat -c "$_f" - < d612/f)"
    expect_eq "stat -L -c '$_f' - f"    "$(env TZ=UTC LC_ALL=C $GNU_QS_N stat -L -c "$_f" - d612/f < d612/f)" \
        "$("$BIN" stat -L -c "$_f" - d612/f < d612/f)"
done
expect_eq "stat -, the report"  "$(TZ=UTC LC_ALL=C $ST_GNU_ENV stat - < d612/f)" "$("$BIN" stat - < d612/f)"
expect_eq "stat -t -"           "$(LC_ALL=C stat -t - < d612/f)" "$("$BIN" stat -t - < d612/f)"
expect_eq "stat -, a pipe"      "fifo" "$(: | "$BIN" stat -c %F -)"
expect_eq "stat -, a directory" "directory" "$("$BIN" stat -c %F - < d612)"
expect_exit "stat ./- names a file" 1 "$BIN" stat ./-
_rc=0; _k=$("$BIN" stat -c '[%m]%F' - < d612/f 2>/dev/null) || _rc=$?
expect_eq "%m of standard input: ? and exit 1, as GNU" "1 [?]regular file" "$_rc $_k"

# --- 1.9.5: %m starts from the directory's own device ---
# ⛔ It compared with the FILE's, so for a link followed to another file system, or a file mounted over
# another, the first comparison failed and the directory itself was printed, a mount point or not.
ln -sf /dev/null d612/tonull; ln -sf /proc d612/toproc; mkdir -p d612/sub/deep; : > d612/sub/deep/f
st195 "-L %m of a link to /dev/null"  -L -c '%m' tonull
st195 "%m of a link to /dev/null"     -c '%m' tonull
st195 "-L %m of a link to /proc"      -L -c '%m' toproc
st195 "%m of nested files"            -c '%m' sub/deep/f sub/deep sub/deep/ . .. / /dev /dev/null //proc/1
cat > ns195.sh <<'NSEOF'
set -e
cd "$2"; mount -t tmpfs none /mnt 2>/dev/null || exit 3
: > /mnt/src; : > target; mount --bind /mnt/src target; mkdir -p /mnt/a/b /mnt/a/back/in
# ⚠ The first change of device going up is the end: above it `/` is the same device again.
mount --bind "$2" /mnt/a/back
for f in target /mnt/src /mnt/a/b "$2/target" /mnt/a/back /mnt/a/back/target; do
    [ "$(stat -c %m "$f")" = "$("$1" stat -c %m "$f")" ] && echo same || echo "differ $f: $("$1" stat -c %m "$f")"
done
NSEOF
if unshare -m -r true 2>/dev/null; then
    expect_eq "%m of a file mounted over another" "same same same same same same" \
        "$(echo $(unshare -m -r sh ns195.sh "$BIN" "$WORK/d612" 2>&1))"
else
    echo "skip: no unprivileged mount namespace -- %m of a mounted file is not exercised"
fi

# --- 1.9.5: a long format ---
# ⛔ Every escape measured the rest of the format, so the time grew with the square of its length: these
# took 25 s. ⚠ `timeout` is the check; 128 KiB is the most one argument can be.
_nl=$(awk 'BEGIN { while (i++ < 60000) printf "\\n" }')
expect_eq "--printf of 60,000 escapes, 20 operands" "1200000" \
    "$(timeout 10 "$BIN" stat --printf="$_nl" . . . . . . . . . . . . . . . . . . . . | wc -l)"

# --- 1.9.5: memory does not grow with the operands ---
# ⛔ `%N` took 32 KiB for each file and gave none of it back: 20,000 operands were 650 MB.
rm -rf m195; mkdir m195; (cd m195 && seq 1 20000 | sed 's/^/f/' | xargs touch && ln -s f1 l)
for _f in '%N' '%m' '%n %y %A %X' ''; do
    _rc=0
    (ulimit -v 65536 2>/dev/null; cd m195 && "$BIN" stat ${_f:+-c "$_f"} l f*) > s195_k.out 2>&1 || _rc=$?
    _want=20001; if [ -z "$_f" ]; then _want=160008; fi
    expect_eq "20,000 operands in 64 MB: stat -c '$_f'" "0 $_want" "$_rc $(wc -l < s195_k.out)"
done
rm -r m195

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
