#!/bin/sh
# smoke-help.sh — `--help` across every utility, per ADR 0002.
#
# ⭐ The OPTIONS table is READ BACK OUT OF THE FLAGS SPEC each utility already
# builds for the parser, so it cannot drift from what the parser accepts. What
# the spec cannot supply — summary, synopsis, operand prose, exit codes,
# examples — is declared per utility next to the flags.
#
# ⚠ `-h` IS NOT HELP and must never become it: ADR 0002 reassigns `-h` per
# utility (`du -h`, `df -h`, `ls -h` and `sort -h` mean human-readable sizes, and
# `grep -h`, `nl -h` and `touch -h` something else again). That is pinned
# below, because "add -h as an alias" is the obvious-looking change that would
# silently break seven utilities.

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
        printf "FAIL %s: expected '%s', got '%s'\n" "$1" "$2" "$3" >&2
    fi
}

ALL="true false echo pwd yes sleep mkdir rmdir touch ln cp rm mv basename dirname
     realpath readlink which stat ls tee wc head tail nl uniq tr cut sort printf
     grep find xargs seq env date du df"

# --- every utility answers, with the ADR-0002 sections ------------------
for u in $ALL; do
    rc=0
    out=$("$BIN" "$u" --help 2>&1) || rc=$?
    want=0
    [ "$u" = false ] && want=1                             # as GNU's: false fails, always (1.9.5)
    expect_eq "$u --help exits $want" "$want" "$rc"
    expect_eq "$u --help starts at NAME" "NAME" "$(printf '%s\n' "$out" | head -1)"
    # NAME must carry the utility's own name, not a stale copy from elsewhere.
    case "$(printf '%s\n' "$out" | sed -n 2p)" in
        *"$u "*) PASS=$((PASS + 1)) ;;
        *) FAIL=$((FAIL + 1)); printf "FAIL %s: NAME line lacks the utility name\n" "$u" >&2 ;;
    esac
    for sect in SYNOPSIS DESCRIPTION "EXIT CODES" EXAMPLES; do
        case "$out" in
            *"$sect"*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf "FAIL %s: no %s section\n" "$u" "$sect" >&2 ;;
        esac
    done
done

# --- the OPTIONS table matches the parser ------------------------------
# ⚠ Sampled rather than exhaustive: the point is that the table comes FROM the
# spec, so one utility proving the wiring proves it for all of them.
help_ls=$("$BIN" ls --help)
case "$help_ls" in
    *"-a, --all"*)   PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL ls: OPTIONS missing '-a, --all'\n" >&2 ;;
esac
# An option with no long form must not render a dangling comma.
case "$help_ls" in
    *"-1,"*) FAIL=$((FAIL + 1)); printf "FAIL ls: short-only option has a dangling comma\n" >&2 ;;
    *) PASS=$((PASS + 1)) ;;
esac
# A value-taking option is marked as such.
case "$help_ls" in
    *"--width VALUE"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL ls: value option not marked\n" >&2 ;;
esac

# ...directly after the letter when that is all the option has (1.9.5: `-t   VALUE`).
expect_eq "touch -t VALUE, with one blank" "1" "$("$BIN" touch --help | grep -c '^  -t VALUE  ')"

# --- -h keeps its per-utility meaning (ADR 0002) -----------------------
printf 'x\n' > small.txt
# ⚠ `rc=0; cmd || rc=$?` rather than `$(cmd; echo $?)`: under `set -e` the
# subshell aborts at the non-zero status before it can echo it.
rc=0; "$BIN" du -h . >/dev/null 2>&1 || rc=$?
expect_eq "du -h is human-readable, not help" "0" "$rc"
# ⚠ `sort -h` was a bad option, exit 2, until 1.9.1; it is GNU's human-numeric
# sort now, the meaning ADR 0002 kept the letter free for.
rc=0; "$BIN" sort -h small.txt >/dev/null 2>&1 || rc=$?
expect_eq "sort -h is human-numeric sort, not help" "0" "$rc"
expect_eq "sort -h sorts" "$(printf '2\n1K\n')" "$(printf '1K\n2\n' | "$BIN" sort -h 2>&1)"
case "$("$BIN" du -h . 2>&1 | head -1)" in
    NAME*) FAIL=$((FAIL + 1)); printf "FAIL du -h printed help\n" >&2 ;;
    *) PASS=$((PASS + 1)) ;;
esac

# ⭐ An option whose value is optional shows it (1.9.5): `--check` looked like one that takes none.
for o in "sort --check" "tail --follow" "cp --preserve" "uniq --group" "date --iso-8601"; do
    expect_eq "$o[=VALUE] is marked" "1" "$("$BIN" "${o% *}" --help | grep -cF -- "${o#* }[=VALUE] ")"
done

# --- one page, a few writes ---------------------------------------------
# ⛔ `ls --help` was 1,110 write(2) calls and `kriya --list` 1,749 (1.9.5): a call for each fragment.
# A pipe in packet mode hands back one write at a time.
if command -v python3 >/dev/null; then
    out=$(BIN="$BIN" python3 - 2>&1 <<'PY'
import os, subprocess
for a in (["ls", "--help"], ["ls", "--help=json"], ["--list"], ["--help"], ["ls", "--version"]):
    r, w = os.pipe2(os.O_DIRECT)
    p = subprocess.Popen([os.environ["BIN"]] + a, stdout=w); os.close(w)
    n = size = 0
    while True:
        b = os.read(r, 65536)
        if not b: break
        n += 1; size += len(b)
    p.wait(); os.close(r)
    if n > size // 4096 + 2: print("%s: %d writes for %d bytes" % (" ".join(a), n, size))
PY
)
    expect_eq "the pages go out in blocks" "" "$out"
fi

# --- no ANSI when stdout is not a tty ----------------------------------
# ⚠ Styling a redirected stream puts escapes into whatever consumes it — the
# agnoshi completer being the immediate consumer here.
case "$("$BIN" ls --help | od -An -c | tr -d ' \n')" in
    *033*) FAIL=$((FAIL + 1)); printf "FAIL ls --help emitted ANSI to a pipe\n" >&2 ;;
    *) PASS=$((PASS + 1)) ;;
esac

# --- `--help` reaches the right program --------------------------------
# ⛔ `xargs --help` is xargs' help; `xargs CMD --help` belongs to CMD. The
# operand-boundary scan has to know `--help` is ours BEFORE the first operand
# and nobody's after it.
expect_eq "xargs --help is xargs'"      "NAME"    "$(printf 'x\n' | "$BIN" xargs --help 2>&1 | head -1)"
expect_eq "xargs CMD --help goes to CMD" "--help x" "$(printf 'x\n' | "$BIN" xargs echo --help 2>&1)"
# Same for an expression rather than a command line.
touch target
expect_eq "find -exec ... --help passes through" "--help ./target" \
    "$("$BIN" find . -name target -exec echo --help {} ';' 2>&1)"
expect_eq "find --help is find's"       "NAME" "$("$BIN" find --help 2>&1 | head -1)"

# ⭐ Anywhere an option may stand, not only first (1.9.5): `du -s --help` was an unknown option.
# ⚠ `env A=1` and `seq 1` are kriya's own: options stand among the operands of both (ADR 0002), where
# GNU's end at the first one, and `--help` is then a command to run and a bad number.
for c in "du -s" "du -d 1" "df -h" "date -u" "date +%F" "env -i" "env -u X" "env A=1" "seq -w" "seq -s x" "seq 1" \
         "ls -l" "sort -n"; do
    # shellcheck disable=SC2086
    expect_eq "$c --help is the page" "NAME" "$("$BIN" $c --help 2>&1 | head -1)"
    # shellcheck disable=SC2086
    expect_eq "$c --version" "${c%% *} (kriya) $(cat "$ROOT/VERSION")" "$("$BIN" $c --version 2>&1)"
done
# ⚠ As an option's value, after `--`, or in another command's arguments, it is that word.
expect_eq "env CMD --help goes to CMD" "--help" "$("$BIN" env -i A=1 "$BIN" printf '%s\n' --help 2>&1)"
expect_eq "seq -s --help is a separator" "1--help2" "$("$BIN" seq -s --help 2 2>&1)"
rc=0; "$BIN" date -d --help >/dev/null 2>&1 || rc=$?
expect_eq "date -d --help is a date, and not a good one" "2" "$rc"
rc=0; "$BIN" date -- --help >/dev/null 2>&1 || rc=$?
expect_eq "date -- --help is an operand" "2" "$rc"
rc=0; "$BIN" env -- --help >/dev/null 2>&1 || rc=$?
expect_eq "env -- --help is a command to run" "127" "$rc"

# --- `--` still terminates option recognition --------------------------
expect_eq "-- guards a literal --help operand" "0" \
    "$(touch -- '--help' 2>/dev/null && "$BIN" ls -- --help >/dev/null 2>&1 && echo 0 || echo $?)"

# --- the two forms are distinct and both answer ------------------------
# `--help=json` shipped in 1.3.1; it is covered in full by
# `scripts/smoke-help-json.sh`. All that belongs here is that asking for the
# machine form does NOT get the human one, and vice versa.
rc=0; "$BIN" ls --help=json >/dev/null 2>&1 || rc=$?
expect_eq "--help=json exits 0" "0" "$rc"
expect_eq "--help=json is JSON, not the human page" "{" \
    "$("$BIN" ls --help=json 2>/dev/null | head -1)"
expect_eq "--help is the human page, not JSON" "NAME" \
    "$("$BIN" ls --help 2>/dev/null | head -1)"
# ⚠ An unknown format must name the valid set: the caller is an agent that
# guessed, and the reply is its only chance to guess right.
rc=0; err=$("$BIN" ls --help=yaml 2>&1 >/dev/null) || rc=$?
expect_eq "--help=yaml exits 2" "2" "$rc"
case "$err" in
    *"valid formats: json"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf "FAIL --help=yaml message: %s\n" "$err" >&2 ;;
esac

# --- `--version`, on every utility ------------------------------------
#
# ⛔ `--version` is intercepted, not declared — it appears in no utility's flags
# spec — which is the same shape that made `xargs --help` print nothing in
# 1.3.0. It reproduced exactly on arrival: `xargs --version` printed nothing,
# exited 0, and BLOCKED reading stdin, because the operand scan had made
# `--version` the command to run. Both are pinned below.
VER=$(cat "$ROOT/VERSION")
for u in $ALL; do
    out=$(timeout 5 "$BIN" "$u" --version </dev/null 2>&1) || [ "$u" = false ]
    expect_eq "$u --version" "$u (kriya) $VER" "$out"
done

# The dispatcher's own form is the bare package line, not a utility line.
expect_eq "kriya --version" "kriya $VER" "$("$BIN" --version 2>&1)"

# ⚠ Same guards as --help: a write failure is not success, `--` ends option
# recognition, and an argument is a usage error.
rc=0; "$BIN" ls --version >/dev/full 2>/dev/null || rc=$?
expect_eq "--version to a full device exits 1" "1" "$rc"
rc=0; "$BIN" --version extra >/dev/null 2>&1 || rc=$?
expect_eq "kriya --version with an argument is a usage error" "2" "$rc"
rc=0; "$BIN" ls -- --version >/dev/null 2>&1 || rc=$?
expect_eq "-- makes --version an operand" "1" "$rc"

# ⛔ `-V` IS NOT A VERSION ALIAS — it is `sort -V` (version-string sort, since
# 1.9.1), exactly as `-h` is reserved per utility. Pinned so nobody
# "helpfully" adds it.
rc=0; "$BIN" ls -V >/dev/null 2>&1 || rc=$?
expect_eq "ls -V is a bad option, not version" "2" "$rc"

# Routing, both directions.
expect_eq "find -exec passes --version through" "--version ." \
    "$("$BIN" find . -maxdepth 0 -exec echo --version {} ';' 2>&1)"
rc=0; timeout 5 "$BIN" xargs --version </dev/null >/dev/null 2>&1 || rc=$?
expect_eq "xargs --version is xargs' own, and does not hang" "0" "$rc"
expect_eq "xargs --version names xargs" "xargs (kriya) $VER" \
    "$(timeout 5 "$BIN" xargs --version </dev/null 2>&1)"

# --- `--help` only ALONE, where the arguments are data (1.6.17) --------
# ⛔ `echo --help foo` printed the MANUAL, and `false --version x` exited 0. GNU
# tests `argc == 2` in echo, printf, true and false, so a `--help` with anything
# after it is an operand — printed by echo and printf, ignored by true and false.
for u in echo printf true false; do
    for a in --help --version --help=json; do
        g=0; /usr/bin/$u "$a" foo > g.out 2>/dev/null || g=$?
        k=0; "$BIN" $u "$a" foo > k.out 2>/dev/null || k=$?
        expect_eq "$u $a foo" "$g|$(cat g.out)" "$k|$(cat k.out)"
    done
done
# ⚠ Alone they are answered, and under `false` exit 1 all the same, as GNU's do (1.9.5). The JSON is
# kriya's own, for a caller that asks every utility, and exits 0 for all of them.
for u in true false; do
    for a in --help --version; do
        g=0; /usr/bin/$u "$a" > /dev/null 2>&1 || g=$?
        k=0; "$BIN" $u "$a" > /dev/null 2>&1 || k=$?
        expect_eq "$u $a exits as GNU's" "$g" "$k"
    done
    k=0; "$BIN" $u --help=json > /dev/null 2>&1 || k=$?
    expect_eq "$u --help=json exits 0" "0" "$k"
done

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
