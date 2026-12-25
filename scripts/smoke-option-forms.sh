#!/bin/sh
# smoke-option-forms.sh — clustered and attached short options, across utilities.
#
# ⛔ THE GAP THIS CLOSES: until v1.2.0 `rm -rf` exited 2. So did `ls -la`,
# `grep -in`, `wc -lw`, `sort -rn`, `cp -rp`, `uniq -cd`, `tail -n5` and
# `cut -c1-3`. The stdlib parser puts both forms out of scope, so kriya expands
# them itself in `src/lib/args.cyr` before handing argv over.
#
# ⚠ The expansion is SPEC-DRIVEN — it asks each utility's own flags spec whether
# a letter is a bool or takes a value. These cases exist to pin both directions:
# what must now be accepted, and what must still be left completely alone.
#
# GNU is the oracle throughout: every accepted form is compared cell-by-cell.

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
    name=$1; expected=$2; shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

# same NAME UTIL ARGS... — run kriya and GNU with identical args, compare stdout.
same() {
    name=$1; shift
    util=$1; shift
    k=$(timeout 10 "$BIN" "$util" "$@" 2>/dev/null | tr '\n' ' ') || true
    g=$(timeout 10 "$util" "$@" 2>/dev/null | tr '\n' ' ') || true
    expect_eq "$name" "$g" "$k"
}

printf 'delta\nbravo\nalpha\nbravo\n' > f
# ⛔ `uniq` collapses only ADJACENT duplicates, and `f`'s two `bravo`s are
# not adjacent — so `uniq -cd f` prints NOTHING, from either implementation,
# and the assertion below compared '' to '' and could never fail. A separate
# fixture with a real adjacent run gives the flag something to do.
printf 'delta\nbravo\nbravo\nalpha\n' > fdup
printf '1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n' > nums
mkdir -p tree/sub
echo x > tree/a
echo y > tree/sub/b

# --- clustered short bools --------------------------------------------
same "grep -in"          grep -in bravo f
same "grep -i -n"        grep -i -n bravo f
same "wc -lw"            wc -lw f
same "wc -l -w"          wc -l -w f
same "sort -rn"          sort -rn nums
same "sort -r -n"        sort -r -n nums
same "uniq -cd"          uniq -cd fdup
same "sort -u -f"        sort -uf f
expect_exit "ls -la accepted"      0 "$BIN" ls -la tree
# ⭐ `-t` shipped at 1.5.1, so this cluster is now ACCEPTED. ⚠ The assertion
# used to pin the opposite — that `-lart` was a usage error because `-t` did
# not exist — and it going red is the SUCCESS signal for the release that adds
# the flag, not a regression. Compared against GNU rather than pinned to 0, so
# it cannot go stale the same way twice.
# ⚠ ORDER only: kriya's `-l` date column is ISO and UTC by design (ADR 0007)
# and it prints no `total N`, so a whole-line compare would fail for reasons
# unrelated to the cluster being parsed.
cluster_order() {
    label=$1; shift
    g=$(ls "$@" | awk '{ if ($1 == "total") next; print $NF }')
    k=$("$BIN" ls "$@" | awk '{ if ($1 == "total") next; print $NF }')
    expect_eq "$label" "$g" "$k"
}
cluster_order "ls -lart order"  -lart tree
cluster_order "ls -laSr order"  -laSr tree

# --- clustered bools on destructive verbs -----------------------------
# `rm -rf` is the single most-typed command in Unix; it must work.
mkdir -p victim/sub && echo z > victim/sub/z
expect_exit "rm -rf DIR"           0 "$BIN" rm -rf victim
expect_eq   "rm -rf removed it"    "gone" "$([ -e victim ] && echo present || echo gone)"
mkdir -p cpsrc && echo c > cpsrc/c
expect_exit "cp -rp SRC DST"       0 "$BIN" cp -rp cpsrc cpdst
expect_eq   "cp -rp copied"        "c" "$(cat cpdst/c)"

# --- attached short values --------------------------------------------
same "head -n2"          head -n2 nums
same "head -n 2"         head -n 2 nums
same "tail -n2"          tail -n2 nums
same "head -c5"          head -c5 nums
same "cut -c1-3"         cut -c1-3 f
same "sort -t: -k1"      sort -t: -k1 f

# --- obsolescent bare-digit form (head -5 / tail -5) ------------------
# POSIX marks it obsolescent; every shell script still uses it. Unambiguous
# only because neither utility registers a digit as a short option.
same "head -3"           head -3 nums
same "tail -3"           tail -3 nums
same "head -1"           head -1 nums
same "tail -1"           tail -1 nums

# --- mixed cluster ending in a value-taking option --------------------
same "tail -qn2"         tail -qn2 nums
same "grep -inc"         grep -inc bravo f

# --- what must NOT be touched -----------------------------------------
# ⚠ Expansion only fires when the FIRST letter is a registered short. That one
# condition is what keeps non-option tokens that merely start with a dash
# byte-identical to what they were.
same "grep -- pattern"   grep -- bravo f
expect_eq "printf passes -abc through" "-abc" "$("$BIN" printf -- '-abc')"
expect_exit "unknown cluster still errors" 2 "$BIN" ls -laZ tree

# `find` and `seq` walk argv themselves, which is why their multi-character
# single-dash tokens keep working. Pin that, because routing them through the
# shared parser would break both.
same "find -name"        find tree -name b
expect_eq "seq -5 bare negative" "-5 -4 -3" "$("$BIN" seq -5 -3 | tr '\n' ' ' | sed 's/ $//')"

# --- a bool long option must refuse an argument (v1.2.1) --------------
# ⛔ `--boolopt=VALUE` used to be ACCEPTED WITH THE VALUE THROWN AWAY, in every
# utility. `sort --reverse=nonsense` sorted and exited 0; so did
# `rm --force=nonsense`, `grep --count=nonsense`, `wc --lines=nonsense`. GNU
# answers "option '--x' doesn't allow an argument" and refuses. Accepting a flag
# while discarding what the user attached to it is the worst kind of gap — it
# looks like it worked.
expect_exit "sort --reverse=x refused"  2 "$BIN" sort --reverse=x nums
expect_exit "wc --lines=x refused"      2 "$BIN" wc --lines=x f
expect_exit "grep --count=x refused"    2 "$BIN" grep --count=x bravo f
expect_exit "ls --all=x refused"        2 "$BIN" ls --all=x tree
expect_exit "rm --force=x refused"      2 "$BIN" rm --force=x nosuchfile
# The message names the offending option, as GNU's does.
err=$("$BIN" sort --reverse=x nums 2>&1 >/dev/null | head -1)
case "$err" in
    *"'--reverse'"*"does not take a value"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL bool= message: %s\n" "$err" >&2 ;;
esac
# Bare bools and genuine value-taking longs are untouched.
same "bare --reverse"   sort --reverse nums
same "bare --lines"     wc --lines f
same "--key= value"     sort --key=1 f
same "--lines= value"   head --lines=2 nums
same "--bytes= value"   cut --bytes=1 f

# --- the three options GNU DOES allow a value on (v1.2.1) -------------
# ⚠ The parser cannot represent an optional-value long (registering one as a
# string would make bare `--preserve` swallow the next operand), so the utility
# opts in by name and reads the value back. These three are the whole set.
echo pv > pv.txt
expect_exit "cp --preserve=mode"            0 "$BIN" cp --preserve=mode pv.txt pv1
expect_exit "cp --preserve=timestamps"      0 "$BIN" cp --preserve=timestamps pv.txt pv2
expect_exit "cp --preserve=mode,timestamps" 0 "$BIN" cp --preserve=mode,timestamps pv.txt pv3
# ⛔ `links` FLIPPED FROM REFUSED TO IMPLEMENTED AT v1.6.0. It was exit 2 for
# five releases because refusing by name beats accepting and quietly making
# independent copies; now it does the thing. ⛔ `all` FLIPPED AT 1.6.13: GNU's
# `all` includes SELinux `context` only where SELinux is on, so off it `all` is
# exactly what kriya carries — and kriya refuses it where SELinux is on.
# `context` is the refusal now, and "refused preserve copied nothing" rides on it.
expect_exit "cp --preserve=links accepted"  0 "$BIN" cp --preserve=links pv.txt pv4
if [ -e /sys/fs/selinux/enforce ]; then _all_rc=2; else _all_rc=0; fi
expect_exit "cp --preserve=all: accepted, unless SELinux is on" "$_all_rc" \
            "$BIN" cp --preserve=all pv.txt pv7
expect_exit "cp --preserve=context refused" 2 "$BIN" cp --preserve=context pv.txt pv5
expect_exit "cp --preserve bare"            0 "$BIN" cp --preserve pv.txt pv6
expect_eq   "refused preserve copied nothing" "no" "$([ -e pv5 ] && echo yes || echo no)"

printf 'b\na\n' > unsorted.txt
expect_exit "sort --check=quiet exit 1"     1 "$BIN" sort --check=quiet unsorted.txt
expect_eq   "sort --check=quiet is silent"  "" "$("$BIN" sort --check=quiet unsorted.txt 2>&1)"
expect_exit "sort --check=bogus refused"    2 "$BIN" sort --check=bogus unsorted.txt
# ...and the diagnostic still appears without the value.
err=$("$BIN" sort --check unsorted.txt 2>&1 >/dev/null | head -1)
case "$err" in
    *disorder*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL --check diagnostic: %s\n" "$err" >&2 ;;
esac
expect_exit "tail --follow=bogus refused"   2 "$BIN" tail --follow=bogus nums

# --- the argument table is built in one pass (1.6.17) ------------------
# ⛔ It was QUADRATIC, for every utility: one stdlib `argv(i)` per argument, each
# a walk from the first byte of the command line. `rm -f` over 20,000 missing
# names took 1.45 s where GNU's takes 73 ms, and `true` 1.4 s. `timeout` makes a
# regression fail here instead of passing slowly.
mkdir -p many && cd many
rc=0; timeout 10 "$BIN" true $(seq 100000) || rc=$?
expect_eq "true over 100,000 arguments" "0" "$rc"
rc=0; timeout 10 "$BIN" rm -f $(seq 100000) || rc=$?
expect_eq "rm -f over 100,000 missing operands" "0" "$rc"
n=$(timeout 10 "$BIN" basename -a $(seq 100000) | wc -l)
expect_eq "basename -a over 100,000 operands" "100000" "$n"
cd ..

# --- one wording for an operand too few or too many (ADR 0002, Appendix B) ------------------------
# usage COMMAND MESSAGE — run with those words and nothing else
usage() {
    rc=0; err=$("$BIN" $1 2>&1 < /dev/null) || rc=$?
    expect_eq "$1" "2:kriya ${1%% *}: error: $2" "$rc:$err"
}
for u in basename dirname ln mkdir readlink realpath rm rmdir sleep stat touch which; do
    usage "$u" "missing operand"
done
usage "printf"         "missing operand (FORMAT)"
usage "grep"           "missing operand (PATTERN, or -e or -f)"
usage "seq"            "missing operand (LAST)"
usage "cp"             "missing operand (SRC and DST)"
usage "mv a"           "missing operand (DST)"
usage "ln -T a"        "missing operand (LINK_NAME)"
usage "tr"             "missing operand (SET1)"
usage "tr a"           "missing operand (SET2)"
usage "tr -ds a"       "missing operand (SET2)"
usage "tr -d a b"      "extra operand 'b'"
usage "tr -ds a b c"   "extra operand 'c'"
usage "tr -s a b c"    "extra operand 'c'"
usage "seq 1 2 3 4"    "extra operand '4'"
usage "uniq a b c"     "extra operand 'c'"
usage "basename a b c" "extra operand 'c'"
usage "pwd a"          "extra operand 'a'"
usage "date +%F +%T"   "extra operand '+%T'"
usage "ln -T a b c"    "extra operand 'c'"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
