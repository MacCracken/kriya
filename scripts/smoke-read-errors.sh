#!/bin/sh
# smoke-read-errors.sh — an operand that cannot be read, in every utility that reads (1.9.5).
#
# The counterpart of smoke-write-errors.sh. ⭐ The bad operand always comes with a good one, in both
# orders: a utility that reports only its last operand's status passes when the bad one is alone or
# last. ⛔ The 1.9.5 audit deleted the failure status after a read or open error in twelve utilities,
# one at a time, and the whole suite stayed green.
#
# Each case runs GNU too: the same standard output, and both fail. The status is kriya's own (ADR 0008:
# 1, and 2 where sort and grep give it a meaning).

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${KRIYA_BIN:-$ROOT/build/kriya}"
[ -x "$BIN" ] || { echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2; exit 1; }
export LC_ALL=C TZ=UTC

WORK=$(mktemp -d)
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
PASS=0
FAIL=0
SKIP=0
# Address 0 of this shell's own memory: a descriptor whose read(2) is EIO. ⚠ Opened here, by the shell
# that stays: `cmd < /proc/self/mem` names the memory exec(2) then throws away, and reads as empty.
exec 9< /proc/self/mem
mkdir d
printf 'x 1\ny 2\n' > ok
printf 'x 9\n' > no
chmod 000 no

bad() { FAIL=$((FAIL + 1)); echo "FAIL $1" >&2; }
is() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else bad "$1: expected '$2', got '$3'"; fi; }

# t STATUS STDIN UTIL ARG... : kriya exits STATUS with a message, GNU fails too, and both print the same.
# (`readlink` says nothing without -v, in GNU either.)
t() {
    want=$1 in=$2
    shift 2
    if [ "$in" = EIO ]; then in=/dev/fd/9; fi
    grc=0; rc=0
    if [ "$in" = /dev/fd/9 ]; then
        timeout 20 "$@" <&9 > .g 2> /dev/null || grc=$?
        timeout 20 "$BIN" "$@" <&9 > .o 2> .e || rc=$?
    else
        timeout 20 "$@" < "$in" > .g 2> /dev/null || grc=$?
        timeout 20 "$BIN" "$@" < "$in" > .o 2> .e || rc=$?
    fi
    if [ "$rc" != "$want" ]; then bad "$* < $in: exit $rc (want $want)"; return; fi
    if [ "$grc" = 0 ]; then bad "$* < $in: GNU exits 0 here"; return; fi
    if [ ! -s .e ] && [ "$1" != readlink ]; then bad "$* < $in: no message"; return; fi
    if ! cmp -s .g .o; then bad "$* < $in: output differs from GNU's"; return; fi
    PASS=$((PASS + 1))
}

# --- what reads its operands in turn ---
for c in 'cut -c1' 'head -n 1' 'nl' 'tail -n 1' 'wc -l' 'sort' 'sort -m' 'grep x'; do
    e=1
    case $c in sort* | grep*) e=2 ;; esac
    set -f
    t $e /dev/null $c missing ok
    t $e /dev/null $c ok missing
    if [ "$(id -u)" != 0 ]; then
        t $e /dev/null $c no ok
        t $e /dev/null $c ok no
    else
        SKIP=$((SKIP + 2))                      # root reads it
    fi
    case $c in
        grep*) ;;                               # a directory is "Is a directory" and not always a failure: smoke-grep.sh
        *)
            t $e /dev/null $c d ok
            t $e /dev/null $c ok d
            t $e d $c
            ;;
    esac
    t $e /dev/null $c /proc/self/mem ok         # EIO from read(2)
    t $e /dev/null $c ok /proc/self/mem
    t $e EIO $c
    set +f
done

# --- one input ---
t 1 /dev/null uniq missing
t 1 /dev/null uniq d
t 1 d uniq
t 1 EIO uniq
t 1 /dev/null uniq ok d/none/out                # the output that cannot be opened
t 1 d tr a b
t 1 EIO tr a b
t 1 d tee t1
t 1 EIO tee t1
t 1 d xargs echo
t 1 EIO xargs echo
t 2 /dev/null sort -c missing
t 2 /dev/null sort -c d

# --- an operand that cannot be looked at ---
for c in 'stat -c %n' 'ls -d' 'readlink' 'realpath -e' 'du -s --apparent-size'; do
    ln -sf ok l
    good=l
    e=1
    t $e /dev/null $c missing $good
    t $e /dev/null $c $good missing
done
rc=0; "$BIN" df missing . > .o 2> .e || rc=$?
is 'df missing .: the status' 1 "$rc"
is 'df missing .: the good operand is still shown' 2 "$(wc -l < .o)"
rc=0; "$BIN" which no-such-command-zz sh > .o 2> .e || rc=$?
is 'which: one name of two is not found' 1 "$rc"
is '...and the other is shown' 1 "$(wc -l < .o)"

# --- a tree with a part that cannot be read ---
if [ "$(id -u)" != 0 ]; then
    mkdir -p tree/shut tree/z
    echo x > tree/z/f
    chmod 000 tree/shut
    t 1 /dev/null du --apparent-size tree
    t 1 /dev/null find tree -name f
    t 2 /dev/null grep -r x tree
    rc=0; "$BIN" ls -R tree > .o 2> .e || rc=$?
    is 'ls -R: the status' 1 "$rc"
    is 'ls -R: what comes after is listed' 1 "$(grep -c '^f$' .o)"
else
    SKIP=$((SKIP + 5))
fi

# --- a file sorted onto itself survives an operand that cannot be read ---
printf 'b\na\n' > so
rc=0; "$BIN" sort -o so so missing 2> /dev/null || rc=$?
is 'sort -o onto its input, with a bad operand' '2 b a' "$rc $(tr '\n' ' ' < so | sed 's/ $//')"

echo "smoke-read-errors: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" = 0 ]
