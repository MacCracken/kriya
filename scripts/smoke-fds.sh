#!/bin/sh
# smoke-fds.sh — utilities started with standard input, output or error closed (1.9.5).
#
# ⛔ A FILE OPENED BY A PROCESS WITHOUT A STANDARD OUTPUT BECOMES ITS STANDARD OUTPUT. The kernel
# gives out the lowest free number, so in `cp in out >&- 2>&-` the destination was descriptor 1 or
# 2, and the next message was written into the user's file. `k_fd_high` moves every new one above 2.
#
# Exit statuses are GNU's except where a comment says so; files are compared byte for byte.
#
# Usage: sh scripts/smoke-fds.sh
#   exit 0 — all pass;  exit 1 — a failure

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"
if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi
WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
LC_ALL=C; export LC_ALL

PASS=0; FAIL=0
ok() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1))
    else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3" >&2; fi
}
# How a directory looks: every name with a checksum of what it holds.
state() { find . -type f -exec cksum {} + | sort -k3; find . ! -type f | sort; }
fresh() { rm -rf ./g ./k; for _d in g k; do mkdir $_d; printf 'b\na\n' > $_d/in; echo old > $_d/old; done; }
# same NAME REDIRECTIONS UTILITY ARGS... — GNU and kriya each in a fresh directory: the same status and
# the same files. Standard input is /dev/null unless the redirections close it.
same() {
    _n=$1; _r=$2; _u=$3; shift 3
    fresh
    (cd g && eval "timeout 10 $_u \"\$@\" < /dev/null > /dev/null 2> /dev/null $_r"); _g=$?
    (cd k && eval "timeout 10 \"\$BIN\" $_u \"\$@\" < /dev/null > /dev/null 2> /dev/null $_r"); _k=$?
    ok "$_n $_r" "$_g $(cd g && state)" "$_k $(cd k && state)"
}

# --- nothing of a message ends up in a file ------------------------------------------------------
for _r in '>&-' '2>&-' '>&- 2>&-' '<&- >&- 2>&-' '<&-'; do
    same "cp"                    "$_r" cp in out
    same "cp of two, one missing" "$_r" cp in none old .
    same "mv"                    "$_r" mv in out
    same "mv of a missing file"  "$_r" mv none out
    same "tee"                   "$_r" tee out
    same "sort -o"               "$_r" sort -o out in
    same "sort -o, one missing"  "$_r" sort -o out in none
    same "touch"                 "$_r" touch new none/x
    same "rm"                    "$_r" rm in none
    same "mkdir"                 "$_r" mkdir d in
    same "ln -s"                 "$_r" ln -s in l
    same "uniq INPUT OUTPUT"     "$_r" uniq in out
done

# ⛔ The pair that does it: a file opened where standard error was, and then a message (1.9.5).
for _r in '>&-' '2>&-' '>&- 2>&-'; do
    fresh; (cd k && eval "echo x | \"\$BIN\" tee out none/x > /dev/null 2> /dev/null $_r")
    ok "tee with a file that cannot be opened, $_r" "x" "$(cat k/out)"
done

# --- output that has nowhere to go is a failure ----------------------------------------------------
for _u in "echo hi" "wc -l in" "head in" "tail in" "cut -c1 in" "nl in" "uniq in" "seq 3" "date" "pwd" \
          "basename a/b" "dirname a/b" "readlink -f in" "realpath in" "stat in" "printf hi" "env" \
          "du in" "sort in" "grep a in" "grep -c x in" "grep --help" "env --help" "sort --help"; do
    # shellcheck disable=SC2086 # the words of the command
    same "$_u" '>&-' $_u
done
# ⚠ GNU's `ls` exits 2 here; kriya's 2 is a usage error in every utility (ADR 0008).
fresh; "$BIN" ls k >&- 2> /dev/null; ok "ls >&-" 1 "$?"
ok "the reason is given" "kriya wc: write error: bad file descriptor" "$("$BIN" wc -l k/in 2>&1 >&-)"
for _u in "true" "echo -n" "rm -f none" "cp in out"; do
    # shellcheck disable=SC2086
    same "nothing to write: $_u" '>&-' $_u
done

# --- a closed standard input is an error, not an empty one -----------------------------------------
for _u in "wc -l" "head" "tail" "cut -c1" "nl" "uniq" "sort" "tr a b" "tee"; do
    # shellcheck disable=SC2086
    same "$_u" '<&-' $_u
done

# --- its name, which then names nothing (1.9.5) ----------------------------------------------------
# ⛔ The closed ones were opened on /dev/null while 1.9.5 was made, and /dev/stdin was an empty file:
# `cp -f /dev/stdin old <&-` emptied `old` at exit 0.
if [ -L /dev/stdin ]; then
    for _u in "cp -f /dev/stdin old" "sort -o old /dev/stdin" "uniq /dev/stdin old" "grep a /dev/stdin" \
              "grep -vf /dev/stdin in" "wc -c /dev/stdin" "head /dev/stdin" "tail /dev/stdin" "cut -c1 /dev/stdin" \
              "nl /dev/stdin" "touch -r /dev/stdin new" "date -r /dev/stdin" "stat -" \
              "stat -L /dev/stdin" "du -L /dev/stdin" "xargs -a /dev/stdin echo" "readlink -e /dev/stdin" \
              "sort --files0-from=/dev/stdin" "mv -f /dev/fd/0 old"; do
        # shellcheck disable=SC2086
        same "$_u" '<&-' $_u
    done
    if [ "$(id -u)" != 0 ]; then                           # root could replace /dev/stdout itself
        for _u in "sort -o /dev/stdout in" "cp -f in /dev/stdout" "uniq in /dev/stdout" "tee /dev/stdout"; do
            # shellcheck disable=SC2086
            same "$_u" '>&-' $_u
        done
        same "tee /dev/stderr" '2>&-' tee /dev/stderr
    fi
fi
same "touch -" '>&-' touch -

# ⛔ With few descriptors the file is made first, and there may be none above 2 for it. The second try, after
# something was closed, then met it: an empty file in the copy, and forgotten temporary files.
rm -rf lim; mkdir lim; (cd lim && _p=deep; _i=0; while [ $_i -lt 40 ]; do mkdir "$_p"; echo x > "$_p/f"; _p=$_p/d; _i=$((_i + 1)); done)
for _l in 12 20 40 64; do
    rm -rf lim/to; (cd lim && ulimit -n $_l && "$BIN" cp -R deep to <&-) 2> /dev/null; _r=$?
    ok "cp -R, ulimit -n $_l, no standard input" "0 40" "$_r $(find lim/to -type f -size +0 | wc -l)"
done
awk 'BEGIN { for (i = 0; i < 100000; i++) print (i * 7919) % 100003 }' > lim/in
for _l in 12 16 20; do   # ⚠ the shell needs 11 itself
    rm -rf lim/t; mkdir lim/t; (cd lim && ulimit -n $_l && "$BIN" sort -S 100K -T t -o out in <&-) 2> /dev/null; _r=$?
    ok "sort, ulimit -n $_l, leaves nothing behind" "0 0 same" \
        "$_r $(ls lim/t | wc -l) $(sort lim/in | cmp -s - lim/out && echo same)"
done
rm -rf lim

if [ "$FAIL" != 0 ]; then echo "$PASS passed, $FAIL failed ($((PASS + FAIL)) total)"; exit 1; fi
echo "$PASS passed, 0 failed ($PASS total)"
