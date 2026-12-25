#!/bin/sh
# smoke-grep.sh — behavioural test for `kriya grep`.
#
# Compares kriya grep against GNU grep cell-by-cell across every
# shipped flag and engine (BRE default, -E ERE, -F fixed). See
# docs/adr/0005-regex-engine-niyama.md for the engine map.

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

# Compare kriya grep against GNU grep on the same args+input, exit status included.
# `mode` is the engine selector; LC_ALL=C keeps GNU's locale-independent
# behaviour aligned with ours.
compare() {
    name=$1
    input=$2
    args=$3
    mine=$(printf '%s' "$input" | LC_ALL=C eval "$BIN grep $args" 2>&1) || mine="$mine|exit $?"
    gnu=$(printf  '%s' "$input" | LC_ALL=C eval "grep $args"      2>&1) || gnu="$gnu|exit $?"
    expect_eq "$name" "$gnu" "$mine"
}

# --- fixtures ---
printf 'foo\nbar\nFOO BAR\nfoo bar baz\nbaz\nthe foo of bar\n' > basic
printf 'apple\nbanana\ncherry\nApple\nBanana\n'                > fruit
printf 'line1\nline2\nline3\nline4\nline5\n'                   > lines
printf 'aaa\naaaa\naaab\nbaaa\nb\n'                            > a_seq
printf 'foo123\nfoo\n123foo\nfoo bar\n'                        > mixed
printf 'a-b-c\nx-y-z\na b c\n'                                 > dashed
printf ''                                                       > empty
printf 'one line no newline'                                    > nonewline

# Files for multi-file mode.
printf 'red\nblue\ngreen\n' > colors_a
printf 'red\nyellow\n'      > colors_b

# --- BRE default — basic match ---
compare 'BRE literal'              "$(cat basic)"   "foo basic"
compare 'BRE no match'             "$(cat basic)"   "xyz basic"
compare 'BRE anchored ^'           "$(cat basic)"   "'^foo' basic"
compare 'BRE anchored $'           "$(cat basic)"   "'bar$' basic"
compare 'BRE bracket class'        "$(cat basic)"   "'[Ff]oo' basic"
compare 'BRE star'                 "$(cat a_seq)"   "'a*b' a_seq"
compare 'BRE escaped group'        "$(cat basic)"   "'\\(foo\\)' basic"
compare 'BRE dot'                  "$(cat basic)"   "'f.o' basic"

# --- -E (ERE / niyama_re2) ---
compare 'ERE plus'                 "$(cat a_seq)"   "-E 'a+b'"
compare 'ERE bare group'           "$(cat basic)"   "-E '(foo|bar)' basic"
compare 'ERE alternation'          "$(cat fruit)"   "-E 'apple|cherry' fruit"
compare 'ERE quantifier'           "$(cat a_seq)"   "-E 'a{2,3}b' a_seq"

# --- -F (fixed-string) ---
compare 'F literal regex chars'    "$(cat basic)"   "-F 'foo' basic"
compare 'F dot is literal'         "$(cat basic)"   "-F '.' basic"
compare 'F multi-byte string'      "$(cat basic)"   "-F 'foo bar baz' basic"

# --- -i (case-insensitive) ---
compare 'BRE -i'                   "$(cat basic)"   "-i FOO basic"
compare 'ERE -i'                   "$(cat basic)"   "-i -E 'foo' basic"
compare 'F -i'                     "$(cat fruit)"   "-i -F 'APPLE' fruit"
compare '-i mixed case input'      "$(cat fruit)"   "-i banana fruit"

# --- -v invert ---
compare '-v basic'                 "$(cat basic)"   "-v foo basic"
compare '-v no match (all in)'     "$(cat basic)"   "-v xyz basic"

# --- -c count ---
compare '-c basic'                 "$(cat basic)"   "-c foo basic"
compare '-c zero'                  "$(cat basic)"   "-c xyz basic"
compare '-c with -i'               "$(cat basic)"   "-c -i FOO basic"
compare '-c with -v'               "$(cat basic)"   "-c -v foo basic"

# --- -n line numbers ---
compare '-n basic'                 "$(cat basic)"   "-n foo basic"
compare '-n with -v'               "$(cat lines)"   "-n -v line3 lines"

# --- -l / -L files-with/without-matches ---
compare '-l multi-file'            ''               "-l red colors_a colors_b"
compare '-L multi-file'            ''               "-L red colors_a colors_b"
compare '-l no-match'              ''               "-l zzz colors_a colors_b"
compare '-L all-match'             ''               "-L red colors_a"

# --- -w word boundary ---
compare '-w on/off'                "$(cat mixed)"   "-w foo mixed"
compare '-w with embedded'         "$(cat mixed)"   "-w 'foo' mixed"

# --- -x whole-line ---
compare '-x match'                 "$(cat basic)"   "-x foo basic"
compare '-x no'                    "$(cat basic)"   "-x bar basic"

# --- -o only-matching ---
compare '-o single'                "$(cat basic)"   "-o foo basic"
compare '-o with -E plus'          "$(cat a_seq)"   "-o -E 'a+' a_seq"

# --- -h / -H ---
compare '-h multi-file'            ''               "-h foo basic mixed"
compare '-H single-file'           ''               "-H foo basic"

# --- -s suppress fs errors ---
mine=$($BIN grep -s foo /no/such/file 2>&1 || true)
gnu=$(grep -s foo /no/such/file 2>&1 || true)
expect_eq '-s suppress'            "$gnu"           "$mine"

# --- multi-file ---
compare 'multi-file no flags'      ''               "red colors_a colors_b"
compare 'multi-file -n'            ''               "-n red colors_a colors_b"
compare 'multi-file -c'            ''               "-c red colors_a colors_b"

# --- stdin (- operand and piped) ---
compare 'stdin via pipe'           "$(cat basic)"   "foo"
compare 'stdin via dash'           "$(cat basic)"   "foo -"

# --- -e pattern ---
compare '-e basic'                 "$(cat basic)"   "-e foo basic"
compare '-e empty operand'         "$(cat basic)"   "-e '' basic"

# --- -f patterns from file ---
printf 'foo\nbaz\n' > patfile
compare '-f multi-pattern'         "$(cat basic)"   "-f patfile basic"
compare '-f -i'                    "$(cat basic)"   "-f patfile -i basic"

# --- edge cases ---
compare 'empty input'              ""               "foo"
compare 'no trailing newline'      "$(cat nonewline)" "line nonewline"
compare 'empty pattern via -e'     "$(cat basic)"   "-e '' basic"

# --- -z NUL-separated ---
# Use printf since `compare`'s eval-quoting is fine for -z too.
printf 'foo\0bar\0baz\0' > nul_in
mine=$(LC_ALL=C $BIN grep -z foo < nul_in | od -An -tx1 | tr -s ' ' | sed 's/^ //')
gnu=$( LC_ALL=C grep    -z foo < nul_in | od -An -tx1 | tr -s ' ' | sed 's/^ //')
expect_eq '-z NUL output'          "$gnu"           "$mine"

# --- -r recursive ---
mkdir -p tree/sub
printf 'top-foo\n'   > tree/top
printf 'deep-foo\n'  > tree/sub/deep
printf 'no-match\n'  > tree/sub/skip
# Sort to make order independent of dirent iteration order.
mine=$($BIN grep -r foo tree | sort)
gnu=$(grep    -r foo tree | sort)
expect_eq '-r recursive'           "$gnu"           "$mine"

# -r with -l listing.
mine=$($BIN grep -r -l foo tree | sort)
gnu=$(grep    -r -l foo tree | sort)
expect_eq '-r -l listing'          "$gnu"           "$mine"

# --- Exit codes ---
expect_exit 'no match exit 1'      1 "$BIN" grep zzz basic
expect_exit 'match exit 0'         0 "$BIN" grep foo basic
expect_exit '-P rejected'          2 "$BIN" grep -P foo basic
expect_exit '-E and -F clash'      2 "$BIN" grep -E -F foo basic
expect_exit 'no pattern'           2 "$BIN" grep
# `-r` with no operand searches `.` since 1.6.16, as GNU's does — the `g16`
# block below compares it; it used to be refused here.
expect_exit 'missing file'         2 "$BIN" grep foo no_such_file
expect_exit 'directory no -r'      2 "$BIN" grep foo tree
expect_exit '-q match exit 0'      0 "$BIN" grep -q foo basic
expect_exit '-q no match exit 1'   1 "$BIN" grep -q zzz basic
# ⛔ This asserted 1 until 1.8.6 — kriya's own answer, never GNU's, which is 2: `-s` silences the
# message, not the error. The cases under "1.8.6" below ask GNU.
expect_exit '-s missing file'      2 "$BIN" grep -s foo no_such_file

# --- every -e, not just the last (v1.2.1) ---
# ⛔ `grep -e alpha -e gamma` matched only `gamma`. The spec has ONE value slot,
# so earlier patterns were overwritten during parsing — no diagnostic, exit 0,
# and a filter that silently dropped half its patterns. grep's matcher was
# always multi-pattern (that is how -f works); only the collection was lossy.
printf 'alpha\nbeta\ngamma\ndelta\n' > multi.txt
for form in "-e alpha -e gamma" "--regexp=alpha --regexp=gamma" "-ealpha -egamma"; do
    expect_eq "multi -e [$form]" "$(grep $form multi.txt | tr '\n' ' ')" "$($BIN grep $form multi.txt | tr '\n' ' ')"
done
expect_eq "multi -e with -i"  "$(grep -i -e ALPHA -e GAMMA multi.txt | tr '\n' ' ')" "$($BIN grep -i -e ALPHA -e GAMMA multi.txt | tr '\n' ' ')"
expect_eq "multi -e with -v"  "$(grep -v -e alpha -e gamma multi.txt | tr '\n' ' ')" "$($BIN grep -v -e alpha -e gamma multi.txt | tr '\n' ' ')"
expect_eq "multi -e with -c"  "$(grep -c -e alpha -e gamma multi.txt)" "$($BIN grep -c -e alpha -e gamma multi.txt)"
expect_eq "single -e unchanged" "$(grep -e alpha multi.txt)" "$($BIN grep -e alpha multi.txt)"

# --- -r descends from a parent fd, not by path (v1.2.3) ----------------
# ⛔ Every level used to re-open the ACCUMULATED PATH with openat(AT_FDCWD, …),
# re-resolving every ancestor component. Swap a directory for a symlink to /etc
# mid-walk and the walk follows it out of the tree, reporting /etc's contents
# under the original path. `O_NOFOLLOW` on the file open was no defence — it
# guards the final component only. `rm`, `cp` and `find` have descended from a
# parent fd since M2 (ADR 0003); grep -r was the last path-based walk.
#
# ⭐ A tree DEEPER THAN PATH_MAX is the deterministic discriminator, and it needs
# no race: a path-based descent physically cannot open a 6 KB path, while an
# fd-relative one only ever sees one short component at a time. Measured on the
# pre-fix binary: "file name too long" at depth 14, nothing found.
deep_built=0
if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import os, sys
root = sys.argv[1]
os.makedirs(root, exist_ok=True); os.chdir(root)
for i in range(500):
    d = "dddddddddd%02d" % (i % 100)
    os.mkdir(d); os.chdir(d)
open("needle.txt","w").write("FOUND-AT-DEPTH\n")
' "$WORK/deep" 2>/dev/null && deep_built=1
fi
if [ "$deep_built" = 1 ]; then
    expect_eq "-r walks past PATH_MAX" \
        "$(cd "$WORK" && grep -r FOUND-AT-DEPTH deep 2>/dev/null | wc -l | tr -d ' ')" \
        "$(cd "$WORK" && "$BIN" grep -r FOUND-AT-DEPTH deep 2>/dev/null | wc -l | tr -d ' ')"
    expect_eq "-r deep exit status" "0" "$(cd "$WORK" && "$BIN" grep -r FOUND-AT-DEPTH deep >/dev/null 2>&1 && echo 0 || echo $?)"
    find "$WORK/deep" -delete 2>/dev/null || true
else
    echo "skip: could not build the deep tree — PATH_MAX descent case not exercised"
fi

# A symlinked directory inside the tree is SKIPPED, not descended (ADR 0003).
mkdir -p slt/real/sub slt/other
echo SECRET > slt/real/sub/s
echo DECOY  > slt/other/d
ln -s real slt/aslink
expect_eq "-r skips a symlinked dir" "slt/real/sub/s:SECRET" "$("$BIN" grep -r SECRET slt 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')"

# --- a literal pattern skips the NFA (M17h, v1.2.6) --------------------
# ⛔ A plain word compiled to an NFA that retained ~320 bytes per INPUT byte:
# `grep -c "line 000005"` over 13.6 MB SEGFAULTED under `ulimit -v 1048576`
# while GNU answered in constant memory. Routing metacharacter-free patterns to
# the already-present fixed engine is behaviour-preserving — `-F` was always a
# full citizen of the match path.
#
# ⚠ The regression this introduced is the interesting part: `fold_active` was
# keyed off the INVOCATION flag (`-E`/`-F`/`-G`) rather than the engine each
# pattern actually compiled to, so `grep -i -E foo` folded the pattern but not
# the input and silently stopped matching `FOO BAR`. These cases pin both halves.
printf 'foo\nFOO BAR\nfoo bar baz\n' > litfold
for form in "-i -E foo" "-i foo" "-i -F foo" "-E foo" "foo" "-F foo" "-i -E -o foo" "-i -E -c foo"; do
    expect_eq "literal/fold [$form]" \
        "$(grep $form litfold 2>&1 | tr '\n' '|')" "$($BIN grep $form litfold 2>&1 | tr '\n' '|')"
done
# Mixed literal + regex under -i: the literal takes the fixed engine, the regex
# stays on RE2, and folding the input must be safe for both.
expect_eq "mixed -e literal + regex" \
    "$(grep -i -e foo -e 'b.r' litfold | tr '\n' '|')" "$($BIN grep -i -e foo -e 'b.r' litfold | tr '\n' '|')"

# The memory fix itself, bounded so a regression fails rather than hangs.
if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import sys
f = open(sys.argv[1], "w")
for i in range(400000):
    f.write("line %06d abcdefghij klmnopqrst\n" % i)
f.close()' bigmem 2>/dev/null || true
    if [ -f bigmem ]; then
        rc=0
        ( ulimit -v 1048576 2>/dev/null; timeout 120 "$BIN" grep -c 'line 000005' bigmem >/dev/null 2>&1 ) || rc=$?
        expect_eq "M17h: literal scan under a 1GiB cap" "0" "$rc"
        # A regex over the same input. Quadratic per line until cyrius 6.7.24's niyama; the
        # time limit is what a return to that would hit.
        rc=0
        ( ulimit -v 1048576 2>/dev/null; timeout 20 "$BIN" grep -c 'line.*000005' bigmem >/dev/null 2>&1 ) || rc=$?
        expect_eq "1.9.4: regex scan under a 1GiB cap" "0" "$rc"
        rm -f bigmem
    fi
fi

# --- ⭐ context: -A / -B / -C, compared cell-by-cell against GNU ---------
#
# ⛔ The subtleties, each verified against GNU before being encoded here:
#   * a CONTEXT line's field separator is `-`, a MATCHING line's is `:` — that
#     is the only thing telling a reader which lines in a block actually matched;
#   * `--` goes between NON-CONTIGUOUS groups, and appears between FILES too;
#   * `grep -C 0` still separates while a plain `grep` never does, so the
#     trigger is "the option was supplied", not "the value is nonzero";
#   * overlapping windows MERGE into one block with no separator;
#   * an explicit -A or -B overrides the -C that set both;
#   * -c / -l / -L / -q / -o ignore context rather than erroring.
printf 'a1\na2\nMATCH1\na4\na5\na6\na7\nMATCH2\na9\na10\n' > ctx.txt
cp ctx.txt ctx2.txt
printf 'x\nMATCH\ny\n' > ctxv.txt

ctx_same() {           # ctx_same <label> <args...>  — kriya must equal GNU
    label=$1; shift
    # ⚠ `rc=0; cmd || rc=$?` is load-bearing under `set -e`. A no-match case is
    # EXPECTED to exit 1, and `g=$(grep ...)` takes the substitution's status as
    # the assignment's, so a bare form aborts the whole script mid-suite — which
    # it did, silently, on the first run of this block.
    grc=0
    g=$(grep "$@" 2>&1) || grc=$?
    krc=0
    k=$("$BIN" grep "$@" 2>&1) || krc=$?
    expect_eq "context: $label" "$g" "$k"
    expect_eq "context: $label (exit)" "$grc" "$krc"
}
ctx_same "-A 1"                  -A 1 MATCH ctx.txt
ctx_same "-B 1"                  -B 1 MATCH ctx.txt
ctx_same "-C 1"                  -C 1 MATCH ctx.txt
ctx_same "-C 1 -n separators"    -C 1 -n MATCH ctx.txt
ctx_same "-C 3 windows merge"    -C 3 -n MATCH ctx.txt
ctx_same "-C 0 still separates"  -C 0 -n MATCH ctx.txt
ctx_same "no context, no --"     -n MATCH ctx.txt
ctx_same "-C 5 -A 1 precedence"  -C 5 -A 1 -n MATCH ctx.txt
ctx_same "-A 1 -B 2 independent" -A 1 -B 2 -n MATCH ctx.txt
ctx_same "two files"             -C 1 -n MATCH ctx.txt ctx2.txt
ctx_same "-v context"            -v -C 1 -n MATCH ctxv.txt
ctx_same "-c ignores context"    -c -C 2 MATCH ctx.txt
ctx_same "-l ignores context"    -l -C 2 MATCH ctx.txt
ctx_same "no match at all"       -C 1 -n ZZZ ctx.txt
ctx_same "window clipped at BOF" -C 2 -n a1 ctx.txt
ctx_same "window clipped at EOF" -C 2 -n a10 ctx.txt
ctx_same "-i with context"       -i -C 1 -n match ctx.txt
ctx_same "-w with context"       -w -C 1 -n MATCH1 ctx.txt

# stdin, where there is no filename to prefix
sg=$(grep -C1 -n MATCH < ctxv.txt) || true
sk=$("$BIN" grep -C1 -n MATCH < ctxv.txt) || true
expect_eq "context: stdin" "$sg" "$sk"

# ⚠ A context window larger than the file must not fabricate lines.
ctx_same "-C 999 over-large"     -C 999 -n MATCH1 ctx.txt

# --- ⭐ -Z: NUL after the FILE NAME only ---------------------------------
#
# ⛔ Two different rules, both verified against GNU: with -l the NUL REPLACES
# the line terminator (`f\0f2\0`, no newline at all), while with -c it replaces
# the `:` separator and the trailing newline stays (`f\0 2 \n`). And the line
# number keeps its own `:`/`-`, so `grep -HnZ` is `f\0 3 : line`.
z_same() {
    label=$1; shift
    g=$(grep "$@" 2>&1 | od -An -c) || true
    k=$("$BIN" grep "$@" 2>&1 | od -An -c) || true
    expect_eq "-Z: $label" "$g" "$k"
}
z_same "-lZ"            -lZ MATCH ctx.txt ctx2.txt
z_same "-LZ"            -LZ MATCH ctx.txt ctxv.txt
z_same "-Z -c"          -Z -c MATCH ctx.txt ctx2.txt
z_same "-HZ"            -HZ MATCH ctx.txt
z_same "-HnZ keeps :"   -HnZ MATCH ctx.txt
z_same "-HZ with -C1"   -HZ -C1 MATCH ctx.txt

# --- ⭐ --include / --exclude, against GNU -------------------------------
#
# ⛔ THREE RULES HERE ARE NOT WHAT A CAREFUL READING WOULD GUESS. The first
# implementation of this filter got all three wrong AND passed a nine-case
# test — because none of those cases discriminated them. Every case below is
# chosen to fail if a rule is dropped.
#
#  1. PRECEDENCE IS RIGHTMOST-WINS, not "exclude beats include".
#  2. THE DEFAULT FOR AN UNMATCHED NAME comes from the FIRST option's type, so
#     `--exclude=zzz --include='*.c'` searches EVERYTHING while the same two
#     options in the other order search only .c files.
#  3. THE SUBJECT DIFFERS BY HOW THE FILE WAS REACHED: base name under -r
#     descent, operand-as-typed plus every '/'-suffix on the command line.
mkdir -p inc/sub
printf 'hit\n' > inc/a.c; printf 'hit\n' > inc/b.h
printf 'hit\n' > inc/sub/c.c; printf 'hit\n' > inc/sub/d.h

inc_same() {
    label=$1; shift
    grc=0; g=$(cd inc && grep "$@" 2>&1 | sort) || grc=$?
    krc=0; k=$(cd inc && "$BIN" grep "$@" 2>&1 | sort) || krc=$?
    expect_eq "include: $label" "$g" "$k"
    expect_eq "include: $label (exit)" "$grc" "$krc"
}
# 1 — rightmost wins. ⚠ The third case is the one that fails under an
# "exclude always wins" implementation.
inc_same "rightmost: inc exc inc"      -rl --include=*.h --exclude=a.c --include=*.c hit .
inc_same "rightmost: inc then exc"     -rl --include=*.c --exclude=a.c hit .
inc_same "rightmost: exc inc same glob" -rl --exclude=*.c --include=*.c hit .
inc_same "rightmost: inc exc same glob" -rl --include=*.c --exclude=*.c hit .

# 2 — default set by the FIRST option. ⚠ These two differ ONLY in order and
# must produce different output; an implementation that ignores order passes
# one and fails the other.
inc_same "default from first: inc,exc" -rl --include=*.c --exclude=zzz hit .
inc_same "default from first: exc,inc" -rl --exclude=zzz --include=*.c hit .

# 3 — subject depends on how the file was reached.
inc_same "operand: full path suffix"   --exclude=sub/c.c hit sub/c.c
inc_same "operand: bare basename"      --exclude=c.c hit sub/c.c
inc_same "operand: glob with slash"    --exclude=*/c.c hit sub/c.c
inc_same "operand: non-suffix misses"  --exclude=sub hit sub/c.c
inc_same "descent: slash never matches" -rl --include=sub/*.c hit .

# Directories are exempt entirely — never pruned, always descended.
inc_same "dirs exempt from --exclude"  -rl --exclude=sub hit .
inc_same "dir operand still descended" -rl --include=*.c hit sub

inc_same "repeatable includes OR"      -rl --include=*.c --include=*.h hit .
inc_same "no filters"                  -rl hit .
inc_same "all filtered out"            -rl --include=*.nomatch hit .

# ⚠ stdin is never filtered, however aggressive the pattern.
sg=$(echo hit | grep --exclude='*' hit) || true
sk=$(echo hit | "$BIN" grep --exclude='*' hit) || true
expect_eq "include: stdin is never filtered" "$sg" "$sk"

# ⚠ Filtering happens AFTER the open attempt, so an excluded operand that
# cannot be opened still reports and exits 2.
grc=0; (cd inc && grep --exclude='nosuch.c' hit nosuch.c) >/dev/null 2>&1 || grc=$?
krc=0; (cd inc && "$BIN" grep --exclude='nosuch.c' hit nosuch.c) >/dev/null 2>&1 || krc=$?
expect_eq "include: excluded-but-missing operand still errors" "$grc" "$krc"

# --- `-i` and bracket expressions (1.4.5) ------------------------------
#
# ⛔ LC_ALL=C IS LOAD-BEARING HERE, not hygiene. A bracket RANGE walks COLLATION
# order, so `grep -i '[>-a]'` gives three different answers under `C`,
# `C.UTF-8` and `en_US.UTF-8`. kriya is byte-ordered and ASCII-only by design
# (ADR 0005), so it implements the C-locale rule and the oracle must be pinned
# to it. `compare` already exports LC_ALL=C; the raw calls below do so too.
#
# ⛔ `-o` IS DELIBERATELY NOT COMPARED for a range spanning the case gap.
# GNU CONTRADICTS ITSELF there: on a line holding just `_`, `grep -i "[A-z]"`
# matches (exit 0, and `-c` says 1) while `grep -i -o "[A-z]"` exits 0 and
# prints NOTHING. Verified identical on grep 3.11 and 3.12. kriya follows the
# LINE MATCHER — the documented semantics, and the half GNU is self-consistent
# about — so its `-o` prints what actually matched.
printf 'lower\nUPPER\nMiXeD\n12345\n!@#$%%\n_\n' > icase_mix

# The headline bug: this returned NOTHING before 1.4.5.
compare 'i: [[:upper:]] is [[:alpha:]]'  "$(cat icase_mix)" "-i '[[:upper:]]' icase_mix"
compare 'i: [[:lower:]] is [[:alpha:]]'  "$(cat icase_mix)" "-i '[[:lower:]]' icase_mix"
compare 'i: [[:alpha:]] unchanged'       "$(cat icase_mix)" "-i '[[:alpha:]]' icase_mix"
# ⚠ Digits and punctuation must still NOT match — the rule is "both cases",
# not "everything". A fixture without them cannot tell those two apart.
compare 'i: [[:digit:]] unaffected'      "$(cat icase_mix)" "-i '[[:digit:]]' icase_mix"
compare 'i: [[:punct:]] unaffected'      "$(cat icase_mix)" "-i '[[:punct:]]' icase_mix"
compare 'i: negated class'               "$(cat icase_mix)" "-i '[^[:upper:]]' icase_mix"
compare 'i: class + digits'              "$(cat icase_mix)" "-i '[[:upper:]0-9]' icase_mix"
compare 'i: ranges both cases'           "$(cat icase_mix)" "-i '[a-c]' icase_mix"
compare 'i: ranges both cases (upper)'   "$(cat icase_mix)" "-i '[A-C]' icase_mix"
compare 'i: negated literal'             "$(cat icase_mix)" "-i '[^a]' icase_mix"
# The same rules under the ERE engine, which reaches them by a different path:
# niyama'''s inline `(?i)` case-closes a RANGE but not a NAMED CLASS.
compare 'i -E: [[:upper:]]'              "$(cat icase_mix)" "-i -E '[[:upper:]]' icase_mix"
compare 'i -E: ranges'                   "$(cat icase_mix)" "-i -E '[A-C]' icase_mix"
compare 'i -E: negated class'            "$(cat icase_mix)" "-i -E '[^[:upper:]]' icase_mix"

# Range validity. ⚠ The gate is the UPPER-case fold: `[A-_]` is ACCEPTED and
# `[B-a]` is REFUSED, though both have a reversed lower-case fold.
icase_rc() {
    grc=0; LC_ALL=C grep -i "$2" icase_mix >/dev/null 2>&1 || grc=$?
    krc=0; LC_ALL=C "$BIN" grep -i "$2" icase_mix >/dev/null 2>&1 || krc=$?
    # Collapse to match / no-match / error so the two diagnostics need not agree.
    [ "$grc" -ge 2 ] && grc=2
    [ "$krc" -ge 2 ] && krc=2
    expect_eq "$1" "$grc" "$krc"
}
icase_rc 'i: [Z-a] refused'        '[Z-a]'
icase_rc 'i: [W-d] refused'        '[W-d]'
icase_rc 'i: [B-a] refused'        '[B-a]'
icase_rc 'i: [A-_] accepted'       '[A-_]'
icase_rc 'i: [A-z] accepted'       '[A-z]'
# ⚠ A raw-reversed range that clears the gate matches NOTHING and is NOT an
# error — so `-i` turns what is a hard error without it into silence.
icase_rc 'i: [b-B] is empty not an error' '[b-B]'
icase_rc 'i: [a-B] is empty not an error' '[a-B]'
icase_rc 'i: [a-c-e] refused'      '[a-c-e]'
icase_rc 'i: [a-c-] accepted'      '[a-c-]'
icase_rc 'i: [[-m] refused'        '[[-m]'
icase_rc 'i: [Z-[] accepted'       '[Z-[]'
icase_rc 'i: class cannot end a range' '[a-[:digit:]]'

# `[=c=]` and `[.c.]` name one character each in the C locale (1.9.5). They were refused, because
# niyama has neither; kriya reads the bracket itself now.
for icp in '[[=a=]]' '[[.a.]]' '[[=a=]b]' '[[.a.]-c]' '[a-[.c.]]' '[[=a=]-c]' '[[.ab.]]' '[[.-.]]'; do
    icase_rc "i: $icp" "$icp"
done
# ⚠ And must NOT fire on an ordinary bracket that merely contains `.` or `[`.
for icp in '[.]' '[a.b]' '[[:alpha:]x]' '[]a]'; do
    rc=0; LC_ALL=C "$BIN" grep -c "$icp" icase_mix >/dev/null 2>&1 || rc=$?
    grc=0; LC_ALL=C grep -c "$icp" icase_mix >/dev/null 2>&1 || grc=$?
    [ "$rc" -ge 2 ] && rc=2
    [ "$grc" -ge 2 ] && grc=2
    expect_eq "i: $icp is an ordinary bracket" "$grc" "$rc"
done

# ⛔ Bracket RANGES are validated on the no-`-i` path too. Nothing checked them
# before 1.4.5: kriya diverged from GNU on 4,095 of 8,281 ranges, and two were
# SILENT WRONG ANSWERS rather than mere silence — `grep '[a-c-e]'` matched five
# lines and `grep '[[:digit:]-a]'` matched twelve, where GNU exits 2.
# ⚠ The gate here is the RAW comparison, NOT the upper-case fold that `-i` uses,
# and the two give OPPOSITE answers on the same input: plain `[Z-a]` is valid
# while `-i '[Z-a]'` is an error, and plain `[b-B]` is an error while
# `-i '[b-B]'` is silently empty. Asserting both is what pins them apart.
plain_rc() {
    grc=0; LC_ALL=C grep "$2" icase_mix >/dev/null 2>&1 || grc=$?
    krc=0; LC_ALL=C "$BIN" grep "$2" icase_mix >/dev/null 2>&1 || krc=$?
    [ "$grc" -ge 2 ] && grc=2
    [ "$krc" -ge 2 ] && krc=2
    expect_eq "$1" "$grc" "$krc"
}
plain_rc 'plain: [a-c-e] refused'       '[a-c-e]'
plain_rc 'plain: [[:digit:]-a] refused' '[[:digit:]-a]'
plain_rc 'plain: [b-B] refused'         '[b-B]'
plain_rc 'plain: [a-Z] refused'         '[a-Z]'
plain_rc 'plain: [Z-a] ACCEPTED'        '[Z-a]'
plain_rc 'plain: [A-z] accepted'        '[A-z]'
plain_rc 'plain: [a-c] accepted'        '[a-c]'
plain_rc 'plain: [a-] accepted'         '[a-]'

# ⚠ Without `-i` nothing above changes: the control matters, because a bug that
# broke plain bracket matching would otherwise hide behind the -i assertions.
compare 'plain [[:upper:]] control'  "$(cat icase_mix)" "'[[:upper:]]' icase_mix"
compare 'plain [[:lower:]] control'  "$(cat icase_mix)" "'[[:lower:]]' icase_mix"
compare 'plain [A-C] control'        "$(cat icase_mix)" "'[A-C]' icase_mix"

# --- 1.6.14: -NUM, --exclude-dir, and what measuring them found -------------
#
# ⭐ EVERY CASE ASKS GNU, with stdin closed: a case that lost its file operand to
# a misparse would otherwise sit reading the terminal. `g14` compares stdout and
# the exit status; stderr is dropped, since GNU's frame is `grep:` and kriya's
# `kriya grep:`.
g14() {   # g14 <label> <args...>
    _l=$1; shift
    _grc=0; _g=$(cd g14 && LC_ALL=C grep "$@" < /dev/null 2>/dev/null | sort) || _grc=$?
    _krc=0; _k=$(cd g14 && LC_ALL=C "$BIN" grep "$@" < /dev/null 2>/dev/null | sort) || _krc=$?
    expect_eq "1.6.14: $_l" "$_grc|$_g" "$_krc|$_k"
}
mkdir -p g14/t/sub/deep g14/t/keep/sub g14/t/.git g14/t/sub2
for _p in t/a t/sub/b t/sub/deep/c t/keep/d t/keep/sub/e t/.git/g t/sub2/h; do
    printf 'hit\n' > "g14/$_p"
done
seq 1 30 | sed 's/^/line /' > g14/f

# ⛔ `-NUM` IS `-C NUM`, and it was a usage error. The shared parser expands it
# (`kriya_set_digit_option`): digits accumulate within a run, a new run
# restarts, it permutes like any option, and -A / -B still override it.
for _o in "-2" "-12" "-0" "-21" "-2i" "-i2" "-in2" "-n2" "-2n" "-1i2" "-2c"; do
    g14 "grep $_o" $_o 'line 15' f
done
g14 "-1 -2: the later run wins"       -1 -2 'line 15' f
g14 "-2 -1"                           -2 -1 'line 15' f
g14 "-2 -A 0: -A overrides"           -2 -A 0 'line 15' f
g14 "-A 0 -2: in either order"        -A 0 -2 'line 15' f
g14 "-C 1 -3: last of -C/-NUM wins"   -C 1 -3 'line 15' f
g14 "-3 -C 1"                         -3 -C 1 'line 15' f
g14 "-1e: the e still takes a value"  -1e 'line 15' f
g14 "-e -2: a value, not an option"   -e -2 f
g14 "-- -2: an operand"               -- -2 f
g14 "after the operands"              'line 15' f -2
g14 "leading zeros"                   -0000000000000000000000002 'line 15' f

# ⛔ A HUGE CONTEXT SEGFAULTED. The ring was sized to -B up front, so
# `-C 2147483648` asked for 64 GiB. ⚠ GNU 3.12 HANGS from about INTMAX_MAX, so
# past that the answer is asserted as the equivalent finite request.
g14 "-C 2147483648 (was a segfault)"  -C 2147483648 'line 15' f
g14 "-2147483648"                     -2147483648 'line 15' f
expect_eq "1.6.14: -C past i64 is everything, not a wrap" \
  "$(cd g14 && LC_ALL=C grep -C 1000 'line 15' f)" \
  "$(cd g14 && "$BIN" grep -C 18446744073709551617 'line 15' f < /dev/null)"
expect_eq "1.6.14: -B past i64 likewise" \
  "$(cd g14 && LC_ALL=C grep -B 1000 'line 15' f)" \
  "$(cd g14 && "$BIN" grep -B 99999999999999999999 'line 15' f < /dev/null)"
# ⛔ `-C -1` WAS THE FLAG'S OWN "NOT GIVEN" DEFAULT, and silently ignored.
for _v in -1 -3; do
    expect_exit "1.6.14: -C $_v is refused" 2 "$BIN" grep -C "$_v" x g14/f
    expect_exit "1.6.14: ...and GNU agrees"  2 grep -C "$_v" x g14/f
done
case "$("$BIN" grep -A -1 x g14/f 2>&1)" in
    *"invalid context length argument"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf 'FAIL 1.6.14: -A -1 names the rule\n' >&2 ;;
esac

# ⭐ --exclude-dir: the base name under -r, the path or any `/`-suffix for an
# operand, silently, and never an --include/--exclude side effect.
g14 "-r (control)"                        -r hit t
for _x in sub 'sub*' deep .git t 's?b' '[s]ub' sub/ '' a '*'; do
    g14 "-r --exclude-dir='$_x'"          -r "--exclude-dir=$_x" hit t
done
# ⚠ A pattern without a wildcard is a text (1.9.5): a lone backslash at its end is one, and it is compared
# with what follows every slash, where a wildcard is not tried between two.
mkdir -p 't/bs\'; echo hit > 't/bs\/f'; echo hit > 't/e\'
g14 "--exclude='e\\'"                     -r '--exclude=e\' hit t
g14 "--include='e\\'"                     -r '--include=e\' hit t
g14 "--exclude='*\\'"                     -r '--exclude=*\' hit t
g14 "--exclude-dir='bs\\'"                -r '--exclude-dir=bs\' hit t
g14 "--exclude-dir=/sub t//sub"           -r --exclude-dir=/sub hit t//sub
g14 "--exclude-dir=/[s]ub t//sub"         -r '--exclude-dir=/[s]ub' hit t//sub
g14 "--exclude=/a t//a"                   -r --exclude=/a hit t//a
g14 "--exclude=/[a] t//a"                 -r '--exclude=/[a]' hit t//a
rm -r 't/bs\' 't/e\'
for _o in t// t/// ./t//; do g14 "-r hit $_o" -r hit $_o; done
g14 "-r --exclude-dir=t t//"              -r --exclude-dir=t hit t//
g14 "operand t/ keeps its slash"          -r --exclude-dir=t hit t/
g14 "a / never matches a base name"       -r --exclude-dir=t/sub hit t
g14 "operand: t/sub by its suffix"        -r --exclude-dir=sub hit t/sub
g14 "operand: t/sub/ not"                 -r --exclude-dir=sub hit t/sub/
g14 "operand: keep/sub"                   -r --exclude-dir=keep/sub hit t/keep/sub
g14 "operand: eep/sub is not a suffix"    -r --exclude-dir=eep/sub hit t/keep/sub
g14 "operand: * crosses / there"          -r '--exclude-dir=t*' hit t/keep/sub
g14 "operand: ."                          -r --exclude-dir=. hit .
g14 "--exclude never prunes a directory"  -r --exclude=sub hit t
g14 "two of them"                         -r --exclude-dir=sub --exclude-dir=keep hit t
g14 "separated value"                     -r --exclude-dir sub hit t
g14 "with --include"                      -r --exclude-dir=sub --include=b hit t
g14 "without -r: silent, not Is a dir"    --exclude-dir=t hit t
g14 "...beside a file"                    --exclude-dir=t hit t t/a
g14 "-c"                                  -c -r --exclude-dir=t hit t
g14 "-l"                                  -l -r --exclude-dir=sub hit t
g14 "-L"                                  -L -r --exclude-dir=sub hit t
# ⛔ THE FILTER WALK READ `-e`'S VALUE AS AN OPTION. `grep -e --exclude=x x`
# excluded the file `x` and exited 1; GNU searches it.
printf -- '--exclude=x\n' > g14/x
g14 "-e --exclude=x is a pattern"         -e --exclude=x x
g14 "-e --exclude-dir=sub likewise"       -r -e --exclude-dir=sub t

# ⛔ -r WITH ONE OPERAND NAMES ONLY WHAT IT FINDS INSIDE A DIRECTORY.
g14 "-r one file: no prefix"              -r hit t/a
g14 "-rc one file"                        -rc hit t/a
g14 "-r two files"                        -r hit t/a t/keep/d
g14 "-rH one file"                        -rH hit t/a

# ⛔ -x AND -w HOLD FOR EVERY ALTERNATIVE. niyama was leftmost-first until 1.9.4, and the
# check ran on the one alternative it tried: `-xE 'a|ab'` rejected the line
# `ab` and `-wE 'a|ab'` selected nothing — silently.
printf 'ab\nab cd\nabc\nx ab y\n' > g14/xw
for _o in "-xE a|ab" "-xE ab|a" "-wE a|ab" "-wE ab|a" "-xE (a|ab)(c|)" "-wE a|abc" \
          "-cxE a|ab" "-cwE a|ab" "-owE a|ab" "-oxE a|ab"; do
    _flags=${_o%% *}; _pat=${_o#* }
    g14 "grep $_o" "$_flags" "$_pat" xw
done
g14 "-x -e a -e ab"                       -x -e a -e ab xw
g14 "-w -e a -e ab"                       -w -e a -e ab xw

# ⛔ -o: NO EMPTY MATCHES, NOTHING UNDER -v, LEFTMOST-LONGEST ACROSS -e.
printf 'abc\nbaaac\nxyz\n\naa\n' > g14/o
for _pat in 'x*' 'a*' '^' '$' ''; do
    g14 "-o '$_pat'"                      -o "$_pat" o
done
g14 "-on 'a*'"                            -on 'a*' o
g14 "-o -v 'x*'"                          -o -v 'x*' o
g14 "-o -v zzz"                           -o -v zzz o
g14 "-oE 'a?'"                            -oE 'a?' o
g14 "-o -e 'x*' -e a"                     -o -e 'x*' -e a o
g14 "-o -e a -e ab"                       -o -e a -e ab xw
g14 "-o -e b -e abc"                      -o -e b -e abc xw
g14 "-oF -e a -e ab"                      -oF -e a -e ab xw
# Inside ONE pattern too, since 1.9.4: the longest match, not the first alternative.
g14 "-oE 'a|ab'"                          -oE 'a|ab' xw
g14 "-o 'a\\|ab'"                         -o 'a\|ab' xw
g14 "-oE '(a|ab)(c|bcd)?'"                -oE '(a|ab)(c|bcd)?' xw

# ⛔ A POSIX-LITERAL `*` IN A BRE: after a leading `^`, and first in a group.
printf '*a\nb*c\nxa\n**\n^*a\n' > g14/st
for _pat in '^*' '^*a' '\(*a\)' '\(^*a\)' '\(\(^*a\)\)' 'b\(*c\)' '^\(*a\)' '*' '**' '[*]a'; do
    g14 "BRE '$_pat'"                     "$_pat" st
done
# ⛔ 1.9.4: a caret in ONE branch of a group anchors that branch alone, and `^` past the
# first is a character under -x as well.
printf 'a\nxa\nb\nxb\n^a\n' > g14/br
g14 "'\\(^a\\|b\\)'"                      '\(^a\|b\)' br
g14 "-x '\\(^a\\|b\\)'"                   -x '\(^a\|b\)' br
g14 "-x '^^a'"                            -x '^^a' br
expect_eq "1.6.14: nl -b 'p^*' numbers only the * line" \
  "$(cd g14 && nl -b 'p^*' st)" "$(cd g14 && "$BIN" nl -b 'p^*' st)"
mkdir -p g14/fr && : > 'g14/fr/*a' && : > g14/fr/xa
expect_eq "1.6.14: find -regex 'fr/\(*a\)'" \
  "$(cd g14 && find fr -regex 'fr/\(*a\)')" "$(cd g14 && "$BIN" find fr -regex 'fr/\(*a\)')"

# ⛔ ADR 0022: an ERE repetition operator with nothing to repeat is REFUSED,
# where GNU warns and drops it. Asserted as kriya's own answer, with the rule
# named rather than a bare "bad pattern".
for _pat in '*' '*a' 'x|*' '(*a)' '+' '?' '{2}'; do
    expect_exit "1.6.14: grep -E '$_pat' is refused" 2 "$BIN" grep -E "$_pat" g14/o
done
case "$("$BIN" grep -E '*a' g14/o 2>&1)" in
    *"repeats nothing"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf 'FAIL 1.6.14: the refusal names the rule\n' >&2 ;;
esac
case "$("$BIN" grep -E 'a**' g14/o 2>&1)" in
    *"repeats a repetition"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf 'FAIL 1.6.14: a** names its rule too\n' >&2 ;;
esac
# ...and a literal is one backslash away, as the message says.
g14 "ERE '\\*a' is the literal"           -E '\*a' st

# --- 1.6.16: `grep -r` with no operand searches `.` --------------------------
#
# ⛔ IT WAS REFUSED, "-r requires file operands". GNU (since 2.11) searches the
# working directory and names what it finds WITHOUT a `./` — `sub/b:hit` — and
# exempts that implied `.` from `--exclude-dir`: `--exclude-dir=.` still
# searches, and `--exclude-dir='*'` still reads the top level's files.
# ⚠ Exit statuses are compared too, which the `g14` helper above cannot do: its
# `$(… | sort)` reports sort's status, not grep's.
g16() {   # g16 <label> <args...>: in g14/t, no operand; GNU and kriya agree
    _l=$1; shift
    _grc=0; (cd g14/t && LC_ALL=C grep "$@" < /dev/null > ../../g16_g.raw 2>/dev/null) || _grc=$?
    _krc=0; (cd g14/t && LC_ALL=C "$BIN" grep "$@" < /dev/null > ../../g16_k.raw 2>/dev/null) || _krc=$?
    expect_eq "1.6.16: $_l" "$_grc|$(tr '\0' '\n' < g16_g.raw | sort)" "$_krc|$(tr '\0' '\n' < g16_k.raw | sort)"
}
printf 'miss\n' > g14/t/m
g16 "-r PAT"                     -r hit
g16 "-rl"                        -rl hit
g16 "-rL"                        -rL hit
g16 "-rc"                        -rc hit
g16 "-rh"                        -rh hit
g16 "-rH"                        -rH hit
g16 "-rn"                        -rn hit
g16 "-rZl"                       -rZl hit
g16 "-rv"                        -rv hit
g16 "-rq"                        -rq hit
g16 "-r, no match"               -r nomatch
g16 "--exclude-dir=. keeps ."    -r --exclude-dir=. hit
g16 "--exclude-dir='*'"          -r "--exclude-dir=*" hit
g16 "--exclude-dir=sub"          -r --exclude-dir=sub hit
g16 "--exclude-dir=.git"         -r --exclude-dir=.git hit
g16 "--include"                  -r "--include=a" hit
g16 "-r -e"                      -r -e hit
g16 "-r PAT . keeps ./"          -r hit .
# `-` is still standard input, operand or not.
expect_eq "1.6.16: -r PAT - reads stdin" "$(echo hit | grep -r hit -)" "$(echo hit | "$BIN" grep -r hit -)"

# --- 1.8.6: the exit status, against GNU ------------------------------------
# ⛔ Three rules kriya had wrong, measured against GNU grep 3.12: `-s` silences the message and
# not the error (exit 2, was 0 or 1); `-q` with a selected line is 0 EVEN AFTER AN ERROR, POSIX's
# words (was 2); and an error inside a `-r` walk counts at all (was 0 or 1 — the diagnostic was
# printed and the status never heard of it).
rc_same() {   # rc_same <label> <args...>: kriya's exit status equals GNU's
    name=$1; shift
    grc=0; LC_ALL=C grep "$@" </dev/null >/dev/null 2>&1 || grc=$?
    krc=0; LC_ALL=C "$BIN" grep "$@" </dev/null >/dev/null 2>&1 || krc=$?
    expect_eq "$name" "$grc" "$krc"
}
printf 'x\n' > rc_one
rc_same '1.8.6: -s missing'                -s x no_such_file
rc_same '1.8.6: -s match, then missing'    -s x rc_one no_such_file
rc_same '1.8.6: -sc match, then missing'   -sc x rc_one no_such_file
rc_same '1.8.6: -q missing, then match'    -q x no_such_file rc_one
rc_same '1.8.6: -qs missing, then match'   -qs x no_such_file rc_one
rc_same '1.8.6: -q missing, no match'      -q y no_such_file rc_one
rc_same '1.8.6: missing, then match'       x no_such_file rc_one
# ⚠ Only as a regular user: root reads a 000 directory, so nothing would fail.
if [ "$(id -u)" != 0 ]; then
    mkdir -p rcw/sub; echo hit > rcw/a; echo hit > rcw/sub/b; chmod 000 rcw/sub
    rc_same '1.8.6: -r unreadable subdir, match'     -r hit rcw
    rc_same '1.8.6: -r unreadable subdir, no match'  -r nomatch rcw
    rc_same '1.8.6: -rq unreadable subdir, match'    -rq hit rcw
    rc_same '1.8.6: -rs unreadable subdir, match'    -rs hit rcw
    rc_same '1.8.6: -rl unreadable subdir, match'    -rl hit rcw
    chmod 755 rcw/sub
    # ⛔ 1.8.9: a directory that can be READ and not searched (0600) lists its names, and every
    # stat below it fails with EACCES. kriya skipped those entries in silence, at exit 0.
    chmod 600 rcw/sub
    rc_same '1.8.9: -r readable, unsearchable subdir'    -r hit rcw
    expect_eq '1.8.9: ...and says so' "$(LC_ALL=C grep -r hit rcw 2>&1 >/dev/null | wc -l)" \
        "$(LC_ALL=C "$BIN" grep -r hit rcw 2>&1 >/dev/null | wc -l)"
    chmod 755 rcw/sub
fi

# --- 1.9.4: the regex engines are GNU's in what they match -------------------
# niyama 1.2 gave BRE the GNU operators, backreferences and the longest match. Every one of
# these was refused or answered differently before.
mkdir -p g19
printf '%s\n' 'aab' 'ab ab' 'foo' 'xfoo' 'foo_bar foo' 'a-b' 'a' '- -' 'abba' 'ABBA' 'aa' 'a+b' \
    'word wordy' 'b a-b' '' > g19/l
g19() {   # g19 <grep args...> — stdout and the exit status, both GNU's
    _grc=0; _g=$(cd g19 && LC_ALL=C grep "$@" l 2>/dev/null) || _grc=$?
    _krc=0; _k=$(cd g19 && LC_ALL=C "$BIN" grep "$@" l 2>/dev/null) || _krc=$?
    expect_eq "1.9.4: $*" "$_grc|$_g" "$_krc|$_k"
}
for _p in 'a\+b' 'a\?b' 'foo\|abba' '\bfoo\b' 'foo\B' '^\w*$' '\W' '\s' '^\S*$' '[\+]' 'a\{2\}' \
    '\(.\)\1' '\(ab\) \1' '^\(.\)\(.\)\2\1$' '\(a\|b\)\1' 'a\|a-b' '\(a*\)*b'; do
    g19 "$_p"; g19 -x "$_p"; g19 -w "$_p"; g19 -i "$_p"; g19 -c -v "$_p"
done
for _p in 'a\+' 'a\|a-b' '\<.' '.*b' 'fo*' '\(.\)\1'; do g19 -o "$_p"; done
for _p in 'a|a-b' 'foo|foo_bar' '(a|ab)(b|ba)?' 'a|ab|abba' 'word|wordy' '.'; do
    g19 -oE "$_p"; g19 -owE "$_p"; g19 -xE "$_p"; g19 -wE "$_p"
done
g19 -ow '.'                       # a word may open the line, close it, or both
g19 '\(a'                         # refused by both
g19 '\1'
# ⛔ GIVING UP IS EXIT 2 AND A MESSAGE, never "no match" — and the other files are searched.
{ printf 'ab\n'; printf '%20000sb\n' '' | tr ' ' a; } > g19/hard
echo aba1 > g19/easy
rc=0; out=$(cd g19 && "$BIN" grep '\(a*\)b\1[c1]' hard easy 2>err) || rc=$?
expect_eq '1.9.4: gives up: exit 2'       2 "$rc"
expect_eq '1.9.4: gives up: the rest is still searched' 'easy:aba1' "$out"
expect_eq '1.9.4: gives up: named once'   1 "$(grep -c 'hard: .*too many steps' g19/err || true)"
# ⛔ Nor is it "does not match": -v prints the other line only, and -L cannot vouch for the file.
rc=0; out=$(cd g19 && "$BIN" grep -v '\(a*\)b\1[c1]' hard 2>/dev/null) || rc=$?
expect_eq '1.9.4: gives up: -v leaves the line out' '2|ab' "$rc|$out"
rc=0; out=$(cd g19 && "$BIN" grep -L '\(a*\)b\1[c1]' hard easy 2>/dev/null) || rc=$?
expect_eq '1.9.4: gives up: -L does not list it' '2|' "$rc|$out"
# A second pattern that matches settles the line, and no error is left over.
rc=0; out=$(cd g19 && "$BIN" grep -c -e '\(a*\)b\1[c1]' -e '^aa' hard easy 2>&1) || rc=$?
expect_eq '1.9.4: gives up: another pattern settles it' '0|hard:1 easy:1' "$rc|$(echo $out)"

# --- 1.9.5: `--` ends the patterns too ---
# ⛔ `grep alpha -- -e bar` TOOK `-e bar` FOR A PATTERN: the walk that gathers every `-e` did not
# know `--`, so it searched `alpha` and `bar` as patterns over the wrong files.
mkdir dd195
printf 'alpha\nbar\n' > dd195/bar
printf 'alpha\n' > dd195/-e
expect_eq "grep PATTERN -- -e FILE" "$(cd dd195 && grep alpha -- -e bar)" "$(cd dd195 && "$BIN" grep alpha -- -e bar 2>&1)"
expect_eq "a value spelled -e is a value" "$(cd dd195 && grep -f ./-e -e bar bar)" "$(cd dd195 && "$BIN" grep -f -e -e bar bar 2>&1)"
rm -r dd195

# --- 1.9.5 ------------------------------------------------------------------
mkdir g95
cd g95
# Output is compared byte for byte (a NUL is not a newline) with the exit status, and stderr is only
# asked whether there was any: the wording is each program's own.
STRAY=0
g95_run() {   # g95_run <outfile> <program...> — stdin is ./in
    _o=$1; shift
    _rc=0; LC_ALL=C timeout 20 "$@" < in > "../$_o" 2> "../$_o.err" || _rc=$?
    _said=quiet; if [ -s "../$_o.err" ]; then _said=said; fi
    if [ "$STRAY" = 1 ]; then _said=; fi      # Debian and Ubuntu build GNU's without that warning
    echo "$_rc $_said"
}
g95() {   # g95 <grep args...>
    _g=$(g95_run gnu grep "$@")
    _k=$(g95_run mine "$BIN" grep "$@")
    if cmp -s ../gnu ../mine; then _d=same
    else _d=$(od -An -c ../mine | head -20); _g="$_g $(od -An -c ../gnu | head -20)"; fi
    expect_eq "1.9.5: grep $*" "$_g same" "$_k $_d"
}
g95k() {   # g95k <want> <grep args...> — kriya's own answer: "STATUS|stdout"
    _w=$1; shift
    _rc=0; _k=$(LC_ALL=C timeout 20 "$BIN" grep "$@" < in 2>../mine.err) || _rc=$?
    expect_eq "1.9.5: grep $*" "$_w" "$_rc|$_k"
}
printf 'from stdin\nalpha\n' > in
printf 'alpha\nbeta\nab\nalpha beta\n\ngamma\n' > f
printf 'beta\ndelta\n' > f2
printf 'zzz\n' > none
: > nothing

# ⛔ -f EMPTY IS NO PATTERN, and it took the FILE for one and read the standard input.
g95 -f nothing f
g95 -c -f nothing f
g95 -v -f nothing f f2
g95 -L -f nothing f f2
g95 -f nothing -e beta f
g95 -f nothing missing
# ⛔ EVERY -f COUNTS, and only the last one did.
echo alpha > p1; echo delta > p2; printf 'gamma' > p3; printf 'beta\n\n' > p4
g95 -f p1 -f p2 f f2
g95 -f p1 -f p2 -f p3 -e ab f f2
g95 -f p4 f                                   # an empty line in the file is an empty pattern
printf 'alpha\n' > in; g95 -f - f; printf 'from stdin\nalpha\n' > in
g95 -f '' f
g95 -s -f missing f
printf 'a\0b\nzz\n' > pnul; printf 'a\nxa\0by\n' > fnul
g95 -af pnul fnul; g95 -aFf pnul fnul
# ⛔ A NEWLINE IN A PATTERN ENDS IT.
NL='
'
for _f in '' -E -F; do
    g95 $_f "beta${NL}gamma" f
    g95 $_f -n -e "ab${NL}delta" -e gamma f f2
    g95 $_f "beta${NL}" f                     # ...and the second one here is empty
    g95 $_f -x "ab${NL}alpha" f
done
# A pattern that is the whole of another option's text.
printf 'one --help two\nthree --version\nplain\n' > opts
for _p in --help --version; do
    g95 -e "$_p" opts; g95 -qe "$_p" nothing; g95 -ce "$_p" opts; g95 --regexp "$_p" opts
done
expect_eq '1.9.5: grep -e x --help is still help' 0 \
    "$("$BIN" grep -e x --help f 2>/dev/null | grep -c alpha || true)"

# ⛔ A LINE HAS NO LENGTH LIMIT. Past 65,535 bytes it was cut, in the search and in the output, at
# exit 0 or 1.
{ printf '%200000s' '' | tr ' ' x; printf 'needle end\nshort needle\n'; } > long
{ printf '%70000s' '' | tr ' ' y; echo; } >> long
g95 needle long; g95 'needle end$' long; g95 -c '^x*needle end$' long; g95 -o 'needle.*' long
g95 -v short long; g95 -vn needle long; g95 -B1 short long; g95 -i NEEDLE long; g95 -E 'e+nd' long
g95 -x 'y*' long; g95 -F -e 'end' -e 'yy' -c long; g95 -z needle long
{ printf 'a'; printf '%70000s' '' | tr ' ' b; } > longpat
{ cat longpat; echo; echo ab; } > longf
# ...nor a pattern in a file. GNU takes minutes to compile these.
g95k '0|1' -cf longpat longf; g95k '0|1' -cFf longpat longf; g95k '0|1' -cxFf longpat longf

# ⛔ A MESSAGE THAT CANNOT BE WRITTEN IS NOT LOST OUTPUT: with standard error closed or full, the search
# ended at the line after the first message, and `-q` with a line selected said 2.
mkdir se; printf 'hit1\nx\nhit2\nhit3\n' > se/hf; printf 'hit\0\nhit\n' > se/bf
for _r in '2>&-' '2>/dev/full'; do
    [ -c /dev/full ] || continue
    for _a in 'hit none hf' '-c hit none hf hf' '-l hit none hf hf' '-q hit none hf' '-q zzz none hf' 'hit bf hf' '-r hit none .'; do
        _g=0; _go=$(cd se && eval "grep $_a $_r" | sort) || _g=$?
        _k=0; _ko=$(cd se && eval "\"\$BIN\" grep $_a $_r" | sort) || _k=$?
        expect_eq "1.9.5: grep $_a $_r" "$_go" "$_ko"
        _g=0; (cd se && eval "grep $_a $_r" > /dev/null) || _g=$?
        # ⚠ GNU 3.11 says 0 here, for a line it did not find and a file it could not open; 3.12 says 2.
        case $_a in '-q zzz'*) _g=2 ;; esac
        _k=0; (cd se && eval "\"\$BIN\" grep $_a $_r" > ../se.out) || _k=$?
        case $_a in 'hit bf'*) _g=2 ;; esac         # GNU stops at the first match for /dev/null
        expect_eq "1.9.5: grep $_a $_r: status" "$_g" "$_k"
    done
done
# ⛔ More than nine groups under -o were searched in a copy of the line made for each match.
yes 'foo bar ' | head -n 25000 | tr -d '\n' > longo; echo >> longo
expect_eq "1.9.5: -o with ten groups over 200 KB" "$(grep -oE 'foo|bar' longo | cksum)" \
    "$(timeout 5 "$BIN" grep -oE '(foo|bar)(|z)(|y)(|x)(|w)(|v)(|u)(|t)(|s)(|r)' longo | cksum)"

# ⛔ THE FILE IT WRITES TO IS NOT AN INPUT: this grew until the disk was full.
same_file() {   # same_file <what it is told to do, with $G for the program>
    for G in grep "$BIN grep"; do
        rm -rf sf; mkdir -p sf/d; printf 'hit a\nmiss\nhit b\n' > sf/f; echo 'hit d' > sf/d/x
        _rc=0; (cd sf && ulimit -f 200 && eval "timeout 10 $1") 2>/dev/null || _rc=$?
        _r=$(cd sf && cat f o d/x 2>/dev/null | sort)
        case $G in grep) _g="$_rc $_r";; *) expect_eq "1.9.5: $1" "$_g" "$_rc $_r";; esac
    done
}
same_file '$G hit f >> f'
same_file '$G -r hit . >> o'
same_file '$G -r hit . > o'
same_file '$G -r hit d f >> d/x'
same_file '$G -s hit f >> f'
same_file '$G -c hit f >> f'
same_file '$G -l hit f >> f'
same_file '$G hit < f >> f'
same_file '$G hit < f >> o'
rm -rf sf

# ⛔ -L IS NO EXCEPTION TO THE EXIT STATUS: 0 when a line was selected, whatever was listed.
g95 -L zzz f f2; g95 -L beta f f2; g95 -L alpha f f2; g95 -L alpha f missing; g95 -Lv . none
# The last of -h and -H, and of -l and -L, is the one meant, and either list goes before -c.
g95 -hH beta f; g95 -Hh beta f f2; g95 -h -H -c beta f; g95 -l -L alpha f f2; g95 -L -l alpha f f2
g95 -cl alpha f f2; g95 -cL alpha f f2; g95 -lc zzz f; g95 -c -L -x alpha f; g95 -c -H -l beta f none
g95 -E -E 'a|b' f; g95 -F -G alpha f; g95 -E -G alpha f; g95 -EF alpha f

# ⛔ LOST OUTPUT IS 2. 1 is "no line was selected".
if [ -w /dev/full ]; then
    for _a in 'alpha f' '-c zzz f' '-c alpha f' '-L zzz f' '-l alpha f' '-o a f'; do
        rc=0; "$BIN" grep $_a > /dev/full 2>../err || rc=$?
        expect_eq "1.9.5: grep $_a > /dev/full" "2 1" "$rc $(grep -c 'write error' ../err || true)"
    done
    # ...and an endless input is not read to its end for it.
    rc=0; yes | timeout 10 "$BIN" grep y > /dev/full 2>/dev/null || rc=$?
    expect_eq '1.9.5: yes | grep y > /dev/full ends' 2 "$rc"
fi

# ⛔ -q IS DONE AT THE FIRST MATCH: no later file is opened, waited for or complained about.
mkfifo ff
g95 -q alpha f ff; g95 -q alpha f missing; g95 -q alpha missing f; g95 -q zzz f missing
rm ff
mkdir -p qt/a; echo hit > qt/a/x
g95 -rq hit qt missing

# ⛔ --exclude and --include: before the open under -r, after it for an operand.
mkdir -p un/s; echo hit > un/a; echo hit > un/s/x; echo hit > un/no
if [ "$(id -u)" != 0 ]; then
    chmod 000 un/no
    g95 -r --exclude=no hit un; g95 -rq --exclude=no zzz un; g95 --exclude=no hit un/no; g95 -r hit un
    chmod 644 un/no
fi
g95 --exclude=missing hit missing
# The globs are fnmatch's: `^` negates, a class is one, a `[` that opens nothing is itself.
mkdir gl
for _n in a b c ^ 1 '[a' x.c x.h; do echo hit > "gl/$_n"; done
for _i in '[^a]' '[!a]' '[[:digit:]]' '[^[:alpha:]]' '[a' '\[a' '*.[ch]' '[a-c]' '[]^]' 'x[.]c' '[[.a.]]'; do
    # ⚠ In no order: a walk goes as the directory lies.
    for _o in "--include=$_i" "--exclude=$_i"; do
        expect_eq "1.9.5: -rl $_o" "$(LC_ALL=C grep -rl "$_o" hit gl | sort)" "$(LC_ALL=C "$BIN" grep -rl "$_o" hit gl | sort)"
    done
done
# A symlink given as the operand is followed; one met on the way is not.
ln -s qt lnk; mkdir hl; ln -s ../f hl/l; echo hit > hl/r
g95 -r hit lnk; g95 -r hit lnk/; g95 -r . hl; g95 -r hit hl; g95 hit lnk

# ⛔ A BACKSLASH IN A BRACKET IS A MEMBER; niyama read an escape there.
printf '%s\n' 'back\slash' 'tab	here' 'tee' 'nnn' 'x.y' 'x-y' 'x]y' 'a}b' 'a{b' '{' '+' 'a{1' '1 2' ')' > br
for _f in '' -E; do
    for _p in '[\t]' '[\n]' '[\.]' 'x[\]' '[^\]*$' '[a\]' '[\\]' '[\d]' '[]]' '[^]]*' '[\]]' '[a-\]' \
        '[[=t=]]' '[[.-.]]' '[[.t.]-z]' '[[=ab=]]' '[[.space.]]' '[[:foo:]]' '[:space:]' '[:alpha:]*' '[:a]' '[[:alpha:]' \
        'a]' '[a' 'x.y' 'a}b' '}' ']'; do
        g95 $_f "$_p" br; g95 $_f -i "$_p" br
    done
done
# A stray backslash is dropped, and said to be.
STRAY=1
for _p in '\t' '\d' '\/' '\a' '\n' 'x\-y'; do g95 "$_p" br; g95 -E "$_p" br; done
STRAY=0
expect_eq '1.9.5: a stray backslash is said to be' "kriya grep: warning: stray \\ before 't'" \
    "$("$BIN" grep '\t' br 2>&1 >/dev/null)"
expect_eq '1.9.5: ...and one that means something is not' '' "$("$BIN" grep '\.\w\|a\{2\}\]' br 2>&1 >/dev/null)"

# ⛔ `grep -E` READS POSIX'S EREs, not RE2's.
printf '%s\n' ab abab 'a.b' 'a}b' 'x]' 'foo bar' foobar 'aXb' aaa '(a' 'a)' abcdefghij jihgfedcba '^a' aba abba > er
for _p in '}' ']' 'a}b' 'a{1' 'a{,2}b' 'a{2,}' 'a{1,2}b' '(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)' '(a)(b)\2\1' '(.)(.).?\1$' \
    '\<foo\>' '\<bar' 'foo\>' '\bfoo\b' '\Bbar' '\w+\W' '^(ab)+$' 'a|b|' '(|a)b' '()' 'a)' '(a' 'a^b' '\^a' 'x$y' \
    '^^a' 'a$$' '\(a' 'a\|b' 'a\{1\}' '.{3}' '[ab]{4}' '(a|b){3}' '\1(a)' '(a)\2' 'a\' '[b-a]' 'a{2,1}' 'a{1,2'; do
    g95 -nE "$_p" er; g95 -xE "$_p" er; g95 -wE "$_p" er; g95 -oiE "$_p" er
done
g95 -E '\(' er; g95 -E 'a)|(b' er; g95 -xE 'a)|(b' er; g95 -wE 'a)|(b' er; g95 -xE 'ab|a' er
# ⛔ (ADR 0022) A repetition of nothing or of a repetition is refused: GNU takes `ba+?` as `(ba+)?`, and
# in half the world's regexes it is lazy.
for _p in 'ba+?' 'a**' 'a{1}{2}' '(?i)a' '(?:a)' '*a' '+a' 'a|*b' '^*' '{1}'; do g95k '2|' -E "$_p" er; done
g95 '\(?:a\)' er; g95 'a**' er; g95 '*a' er; g95 '^*' er; g95 'a\|*b' er
# ...and a letter after a backslash is no RE2 class.
STRAY=1
for _p in '\Aab' '\pL' '\Qa.b\E' '\C' '\z' '\x41'; do g95 -cE "$_p" er; done
STRAY=0
# ⛔ A BYTE IS A BYTE. Each one that is no UTF-8 matched every other.
printf 'caf\351\nx\377y\n\303\251\nplain\n' > hb
E9=$(printf '\351'); C3=$(printf '\303')
for _f in '' -E -F; do g95 $_f -a "$E9" hb; g95 $_f -ac "$C3" hb; g95 $_f -aw "caf$E9" hb; done
g95 -aE "[$E9]" hb; g95 -aE 'x.y' hb; g95 -aoE '.' hb; g95 -aE "$C3.\$" hb; g95 -aE "^[^$C3]*\$" hb

# ⛔ ...WITH MORE GROUPS THAN NIYAMA HAS TOO. The first ten need not be groups, and the second ten do.
{ printf 'abcdefghij%b\n' '\0350' '\0351' '\0303\0251' '\0303\0251z' '\0377' 'z' '-' ''; echo xxxxxxxxxx; } > mg
T9='(a)(b)(c)(d)(e)(f)(g)(h)(i)'; T10="$T9(j)"
A8='(a|x)(b|x)(c|x)(d|x)(e|x)(f|x)(g|x)(h|x)'; A10="$A8(i|x)(j|x)"
for _p in "$T10$E9" "$T10$C3" "$T10.\$" "$T10[^z]\$" "$T10[$E9]" "$T10\\>" "${T9}j$E9" '((((((((((a))))))))))b' \
    "$A10" "$A10.\$" "$A10..\$" "$A10[^z]\$" "$A10\\W+" "$A10[^[:alpha:]]*\$" "$A10\\b" "$A10()"; do
    g95 -naE "$_p" mg; g95 -nxaE "$_p" mg; g95 -naoE "$_p" mg; g95 -naE "$_p|z" mg; g95 -nawE "$_p" mg
done
# ...and what RE2 cannot say is refused: it told no byte that is not ASCII from another.
for _p in "$A10$E9" "$A10[$E9]" "$A10[^$C3]" "$A10\\>" "$A10\\1"; do g95k '2|' -E "$_p" mg; done
expect_eq '1.9.5: ...by name' 1 "$("$BIN" grep -E "$A10$E9" mg 2>&1 | grep -c 'niyama has 9 groups' || true)"
B10=$(printf %s "$A10" | sed 's/[(|)]/\\&/g')
g95 -na "$B10.\$" mg; g95 -na "$B10\\S\\?" mg; g95k '2|' "$B10.\\+\\?" mg; g95k '2|' "$B10.**" mg
# An address in a log: fifteen groups that are repeated or hold a `|`.
H='[0-9a-fA-F]{1,4}'
V6="(($H:){7}$H|($H:){1,7}:|($H:){1,6}:$H|($H:){1,5}(:$H){1,2}|($H:){1,4}(:$H){1,3}|($H:){1,3}(:$H){1,4}"
V6="$V6|($H:){1,2}(:$H){1,5}|$H:((:$H){1,6})|:((:$H){1,7}|:))"
printf '%s\n' 'from ::1 port 22' 'fe80::1:2 ok' 'none here' '1:2:3:4:5:6:7:8' '12:30:45' "caf$E9 ::ffff:7" > ips
for _o in -nE -oE -cE -vE; do g95 -a $_o "$V6" ips; done
# ⛔ -w with a back-reference and eight groups took the longest match for the only one, exit 1.
echo abcdefgha-xy > wr
g95 -nwE '(a)(b)(c)(d)(e)(f)(g)(h)\1(|-x)' wr; g95 -owE '(a)(b)(c)(d)(e)(f)(g)(h)\1(|-x)' wr
g95 -E '(a)(b)(c)(d)(e)(f)(g)((h)\9)?' wr; g95 -oE '(z)?((((((((b)c)d)e)f)g)h)a)-\2' wr
g95k '2|' -wE "$A8\\1" wr

# ⛔ IN A BRE A `*` AFTER AN ANCHOR IS A `*` ONLY AT THE START. After `x\>` GNU has two answers, one for
# the lines it selects and one for -o, and it was read as a `*` without a word.
printf '%s\n' foo 'foo*' foobar '*foo' 'a *foo' '+foo' 'foo{1}' > anc
for _p in '\B*foo' '\(\B*foo\)' 'x\|\B*foo' '^\B*foo' '\`*foo' '\<*foo' '^*foo' 'foo\(\>\)*' 'foo$*'; do
    g95 -n "$_p" anc; g95 -on "$_p" anc
done
for _p in 'foo\>*' 'foo\b*' 'foo\B*b' "foo\\'*" 'foo\>\+' 'foo\>\?' 'foo\b\{0,1\}$' 'x*\>*'; do
    g95k '2|' "$_p" anc
done
expect_eq '1.9.5: ...by name' 1 "$("$BIN" grep 'foo\>*' anc 2>&1 | grep -c 'repeats nothing' || true)"

# ⛔ -z: A RECORD MAY HOLD NEWLINES, and they are bytes like any other in it.
printf 'a\nb\0c\0\nab\0' > z
for _p in 'a$' '^b' '^a' 'a.b' '^a.b$' 'b$' '^$' '^' '.' 'a[^x]b' 'c\|zz'; do
    g95 -z "$_p" z; g95 -zc "$_p" z; g95 -zo "$_p" z; g95 -zv "$_p" z; g95 -zx "$_p" z
done
for _p in 'a$' '^b' 'a.b' '^a.b$' '(a)(.)(b)'; do g95 -zE "$_p" z; done
# ...and a count, a name and a `--` still end in a newline, whatever ends a line.
g95 -zc a z; g95 -zl a z f; g95 -zL q z f; g95 -z -A0 a z z; g95 -zH a z; g95 -zZH a z; g95 -zlZ a z; g95 -zcZ a z f
g95 -ZoH a f; g95 -Zon a f f2; g95 -Zc a f f2; g95 -oHn beta f
# -o with a context option prints no context line, and the groups are still told apart.
g95 -o -A1 beta f; g95 -on -C0 a f; g95 -ov -A1 beta f; g95 -on -B9 beta f f2

# ⛔ A FILE WITH A NUL IS NOT TEXT.
printf 'text hit\nb\0in hit\nhit again\n' > bin1
{ printf 'hit 1\n'; printf '%300000s\n' ''; printf 'x\0hit 2\nhit 3\n'; } > bin2
printf 'hit\nno nul\n' > txt
printf 'a\0b' > bin3
for _f in '' -a -I --binary-files=text --binary-files=without-match --binary-files=binary; do
    g95 $_f hit bin1 txt; g95 $_f -c hit bin1; g95 $_f -l hit bin1 txt; g95 $_f -L hit bin1 txt
    g95 $_f -q hit bin1; g95 $_f -v hit bin1; g95 $_f -o hit bin1; g95 $_f -c hit bin2; g95 $_f zz bin1
    g95 $_f -A1 hit bin1 txt; g95 $_f '^b$' bin3; g95 $_f -z hit bin1
done
g95 -n hit bin2; g95 -an hit bin2; g95 -vn hit bin2
# ⚠ A line that was printed was selected. GNU exits 1 here, and 0 when the output is /dev/null.
g95k '0|1:hit 1' -In hit bin2
g95 -aI hit bin1; g95 -Ia hit bin1; g95 -I --binary-files=text hit bin1; g95 --binary-files=x hit bin1
expect_eq '1.9.5: a binary file is said to match' 'kriya grep: bin1: binary file matches' \
    "$("$BIN" grep hit bin1 2>&1 >/dev/null)"
expect_eq '1.9.5: ...and so is the standard input, which has no name to quote' \
    'kriya grep: (standard input): binary file matches' "$("$BIN" grep hit < bin1 2>&1 >/dev/null)"
expect_eq '1.9.5: ...and an error on it' 'kriya grep: (standard input): bad file descriptor' \
    "$("$BIN" grep hit 2>&1 <&-)"
for _o in -c -L -l; do
    expect_eq "1.9.5: ...and nothing else, $_o" \
        "$(LC_ALL=C grep $_o hit 2>/dev/null <&-)" "$("$BIN" grep $_o hit 2>/dev/null <&-)"
done
expect_eq '1.9.5: ...but a file of that name is quoted' \
    "kriya grep: '(standard input)': no such file or directory" \
    "$("$BIN" grep hit '(standard input)' 2>&1)"
# A NUL ends a line in every block after the first one that had one, too.
{ printf '\0\n'; seq 100000 119999; printf 'hit\0hit\0hit'; } > bin4
g95 -c hit bin4; g95 -c 11999 bin4

# A fixed string beside a pattern: a block without one of them can still hold the other.
printf 'zz\nfoo\nbaar\nzz\n' > mix
for _o in '' -n -c -o -v; do g95 $_o -e foo -e 'ba*r' mix; g95 $_o -e 'ba*r' -e 'z\+' -e foo mix; done
# Nothing but the empty pattern selects no line under -v, unless -x or -w is there.
for _o in -vx -vw -v -x -w -cvx -Lvx; do g95 $_o '' f; done
# The longest word at the end of a line, where no byte follows it.
printf 'x a*\na*\na* \n' > tie
for _p in 'a\|a\*' 'a\*\|a' 'a\**'; do g95 -now "$_p" tie; done

# ⛔ -o GIVES UP ON A LINE THAT MATCHED, after its first match, and the next line that matched hid it:
# exit 0, with matches missing.
K30=$(printf '%30000s' '' | tr ' ' k)
printf 'a=a; %s\nb=b;\n' "$K30" > gu
g95k "2|a=a;${NL}b=b;" -o '\([a-z]*\)=\1;' gu
expect_eq '1.9.5: ...and says so' 1 "$(grep -c 'gu: .*too many steps' ../mine.err || true)"
printf 'zz\na=a; %s\nzz\n' "$K30" > gu
g95k '2|2-a=a;' -onv -A1 '\([a-z]*\)=\1;' gu
# ...nor does a match further on, in the part that is binary, settle a line that was text.
{ printf '%s\n' "$K30"; seq 100000 119999; printf 'b=b;\0\n'; } > gu
g95k '2|' '\([a-z]*\)=\1;' gu
expect_eq '1.9.5: ...both are said' 2 "$(grep -c 'gu: .*too many steps\|gu: binary file matches' ../mine.err || true)"

# ⛔ -o ASKS EACH PATTERN ONCE. Two patterns over one line of 64 KB took 14 seconds.
{ printf '%64000s' '' | tr ' ' a; echo; } > dense
rc=0; timeout 5 "$BIN" grep -o -e a -e 'z.z' dense > ../mine || rc=$?
expect_eq '1.9.5: -o with a pattern that is nowhere' '0 64000' "$rc $(wc -l < ../mine | tr -d ' ')"
rc=0; timeout 5 "$BIN" grep -oE -e 'a' -e 'aa+z' -e zz dense > ../mine || rc=$?
expect_eq '1.9.5: ...and three' '0 64000' "$rc $(wc -l < ../mine | tr -d ' ')"
# ⛔ A LIST OF WORDS IS ONE SEARCH, not one for each word.
seq 100000 107999 > words; seq 100000 5 199999 > nums
for _o in -Fxf -Fwf -Fof -Ff; do
    rc=0; timeout 5 "$BIN" grep $_o words nums > ../mine || rc=$?
    expect_eq "1.9.5: grep $_o of 8,000 words" "0 1600" "$rc $(wc -l < ../mine | tr -d ' ')"
done
# One name on stderr, one line: a newline in it does not make two.
expect_eq '1.9.5: a missing file with a newline in its name' 1 \
    "$("$BIN" grep x "no${NL}such" 2>&1 | wc -l | tr -d ' ')"
cd ..
rm -rf g95

# --- summary ---
TOTAL=$((PASS + FAIL))
printf '%d passed, %d failed (%d total)\n' "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
