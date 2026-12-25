#!/bin/sh
# smoke-faults.sh — what each utility does when a system call fails (1.9.5).
#
# scripts/fault-run.py answers one system call with an error in the kernel's place, so a full disk at
# close(2), a directory that stops being readable half way and a process limit are each one line
# here. ⛔ The 1.9.5 audit found every one of these exiting 0, or worse: `mv` across file systems
# removed its source after the copy's close had failed.
#
# A fault that never fires is exit 125, so a case cannot pass by missing its call. The expected
# statuses are GNU's, measured with the same tool where the dynamic loader leaves room for it.
# x86-64 Linux with ptrace; elsewhere it skips.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${KRIYA_BIN:-$ROOT/build/kriya}"
F="python3 $ROOT/scripts/fault-run.py"
[ -x "$BIN" ] || { echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2; exit 1; }
if [ "$(uname -m)" != x86_64 ] || ! $F write=4 -- true 2>&1 | grep -q 'never fired'; then
    echo "SKIP: no ptrace here, or not x86-64"; exit 0
fi

WORK=$(mktemp -d)
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
PASS=0
FAIL=0
OUT=''
ERR=''

# t NAME STATUS MESSAGE FAULT... -- UTIL ARG... : the status, and MESSAGE somewhere on stderr ('' for none).
t() {
    name=$1 want=$2 msg=$3
    shift 3
    faults=''
    while [ "$1" != -- ]; do faults="$faults $1"; shift; done
    shift
    timeout 30 $F $faults -- "$BIN" "$@" > "$WORK/.o" 2> "$WORK/.e" < "${IN:-/dev/null}"
    rc=$?
    OUT=$(cat "$WORK/.o"); ERR=$(cat "$WORK/.e")
    if [ "$msg" = '' ]; then ok=$([ "$ERR" = '' ] && echo 1); else ok=$(printf '%s' "$ERR" | grep -cF -- "$msg"); fi
    if [ "$rc" = "$want" ] && [ "${ok:-0}" -ge 1 ]; then PASS=$((PASS + 1)); return; fi
    FAIL=$((FAIL + 1))
    printf 'FAIL %s: exit %s (want %s), stderr: %s (want: %s)\n' "$name" "$rc" "$want" "$ERR" "$msg" >&2
}
# is NAME WANT GOT
is() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); return; fi
    FAIL=$((FAIL + 1)); printf "FAIL %s: expected '%s', got '%s'\n" "$1" "$2" "$3" >&2
}

FULL='no space left on device'
IO='input/output error'
printf 'b\na\nc\n' > s

# --- standard output, lost at close(2) ---
t 'echo'    1   "write error: $FULL" close/fd=1=28 -- echo hi
t 'seq'     1   "write error: $FULL" close/fd=1=28 -- seq 3
t 'wc'      1   "write error: $FULL" close/fd=1=28 -- wc s
t 'ls'      1   "write error: $FULL" close/fd=1=28 -- ls s
t 'find'    1   "write error: $FULL" close/fd=1=28 -- find s
t 'sort'    2   "write error: $FULL" close/fd=1=28 -- sort s
t 'grep'    2   "write error: $FULL" close/fd=1=28 -- grep a s
t 'grep, no match' 2 "write error: $FULL" close/fd=1=28 -- grep z s
t 'env'     125 "write error: $FULL" close/fd=1=28 -- env -i A=1
t 'stdout was closed already' 0 '' close/fd=1=9 -- echo hi

# --- a signal in the middle of a write or a read ---
t 'write, EINTR' 0 '' write@1-3=4 -- echo hi;   is 'write, EINTR: the text' hi "$OUT"
IN=s; t 'read, EINTR' 0 '' read@1-2=4 -- sort;  is 'read, EINTR: the text' "$(sort s)" "$OUT"; IN=''

# --- an output file, lost at close(2) ---
t 'sort -o'     2 "$FULL" close=28 -- sort -o so s
IN=s; t 'tee'   1 "$FULL" close=28 -- tee t1; IN=''
t 'uniq OUTPUT' 1 "$FULL" close=28 -- uniq s u1
t 'touch'       1 "$FULL" close=28 -- touch n1
t 'cp'          1 "$FULL" close/fd=4=28 -- cp s c1

# --- mv across file systems: the source stays until the copy is whole ---
mvx() {       # mvx NAME MESSAGE FAULT...
    n=$1 m=$2; shift 2
    rm -f m1 m2; echo data > m1
    t "mv, $n" 1 "$m" rename=18 "$@" -- mv m1 m2
    is "mv, $n: the source" data "$(cat m1 2>/dev/null)"
}
mvx 'close fails'  "$FULL" close/fd=4=28
mvx 'no space' "$FULL" write/fd=4=28
rm -f m1 m2; echo data > m1
t 'mv, rename says EXDEV' 0 '' rename=18 -- mv m1 m2
is 'mv, rename says EXDEV: moved' 'data gone' "$(cat m2) $([ -e m1 ] || echo gone)"
rm -rf d1 d2; mkdir -p d1/sub; echo x > d1/sub/f; echo y > d1/g
t 'mv of a directory, no space' 1 "$FULL" rename=18 write@1=28 -- mv d1 d2
is 'mv of a directory, no space: the source' 'x y' "$(cat d1/sub/f d1/g | tr '\n' ' ' | sed 's/ $//')"

# --- a backup survives a copy that failed ---
echo old > b1
t 'cp -b, no space' 1 "$FULL" write/fd=4=28 -- cp -b s b1
is 'cp -b, no space: the old file is somewhere' old "$(cat b1~ 2>/dev/null || cat b1)"

# --- attributes that could not be kept ---
t 'cp -p, chmod refused' 1 'operation not permitted' chmod=1 -- cp -p s p1
t 'cp -p, times refused' 1 'operation not permitted' utimensat=1 -- cp -p s p2

# --- a directory that cannot be read to its end ---
mkdir -p tree/a tree/b; echo 1 > tree/a/x; echo 2 > tree/b/y; mkdir empty
t 'ls'          1 "$IO" getdents64=5 -- ls tree
t 'ls -R'       1 "$IO" getdents64@3=5 -- ls -R tree
t 'find'        1 "$IO" getdents64=5 -- find tree
t 'find -empty' 1 "$IO" getdents64=5 -- find empty -maxdepth 0 -empty
is 'find -empty: nothing said' '' "$OUT"
t 'du'          1 "$IO" getdents64=5 -- du tree
t 'grep -r'     2 "$IO" getdents64=5 -- grep -r 1 tree
t 'cp -R'       1 "$IO" getdents64=5 -- cp -R tree tree2
t 'rm -r'       1 "$IO" getdents64=5 -- rm -r tree
is 'rm -r: what it could not read' '1 2' "$(cat tree/a/x tree/b/y | tr '\n' ' ' | sed 's/ $//')"
t 'find, a directory removed while it is read' 0 '' getdents64=2 -- find empty

# --- processes ---
t 'xargs, no fork' 1 'cannot fork' fork=11 -- xargs echo
t 'find -exec, no fork' 1 'cannot fork' fork=11 -- find s -exec echo '{}' ';'
t 'find -exec +, no fork' 1 'cannot fork' fork=11 -- find s -exec echo '{}' +
# ⛔ A status that never came is not the 0 that lets `-delete` go on.
t 'find -exec, a lost status' 1 "no exit status from 'true': no child processes" wait4=10 -- find s -exec true '{}' ';' -print
is '...is not a true one' '' "$OUT"

# --- names ---
ln -s target link
t 'ls -l, readlink' 1 "$IO" readlink=5 -- ls -l link
t 'stat, readlink'  1 "$IO" readlink=5 -- stat link
t 'mkdir'    1 "$FULL" mkdir=28 -- mkdir nd
t 'mkdir -p' 1 "$FULL" mkdir=28 -- mkdir -p nd/e
t 'rm'       1 "$IO" unlink=5 -- rm s
t 'rm -f'    1 "$IO" unlink=5 -- rm -f s
t 'ln'       1 "$FULL" link=28 -- ln s hard
t 'ln -s'    1 "$FULL" symlink=28 -- ln -s s soft

# --- a file that cannot be read ---
for u in 'wc s' 'head s' 'tail s' 'nl s' 'uniq s' 'cut -c1 s' 'cp s r1'; do
    t "$u, read" 1 "$IO" read=5 -- $u
done
t 'sort, read' 2 "$IO" read=5 -- sort s
t 'grep, read' 2 "$IO" read=5 -- grep a s
IN=s; t 'tr, read' 1 "$IO" read=5 -- tr a b; t 'tee, read' 1 "$IO" read=5 -- tee; IN=''

# --- a seek that fails in a file with holes ---
# ⛔ `mv` across file systems wrote data at the wrong place or left it out, said 0 and removed the source (1.9.5).
truncate -s 400000 sp; printf HEAD | dd of=sp conv=notrunc 2> /dev/null; printf TAIL | dd of=sp bs=1 seek=300000 conv=notrunc 2> /dev/null
_sum=$(cksum < sp); _bad=''; _hit=0
for _to in . /dev/shm; do
    [ -d $_to ] && [ -w $_to ] || continue
    _n=0
    while [ $_n -lt 16 ]; do
        _n=$((_n + 1)); _d=$_to/kriya-sp-$$
        for _c in "cp -a" mv; do
            cp --sparse=always sp sq; rm -f "$_d"; rc=0; timeout 30 $F lseek@$_n=5 -- "$BIN" $_c sq "$_d" > /dev/null 2> .e || rc=$?
            grep -q 'never fired' .e || _hit=$((_hit + 1))
            _at=$_d; case $rc in 0|125) ;; *) _at=sq ;; esac      # 125: the fault never fired
            [ "$(cksum < "$_at" 2>&1)" = "$_sum" ] || _bad="$_bad $_to:$_c:$_n:$rc"
        done
        rm -f "$_d"
    done
done
is "every seek failed once: the copy is whole, or the source is there" "" "$_bad"
is "...and some were reached" yes "$([ $_hit -gt 8 ] && echo yes || echo "$_hit")"

# --- a stat that fails, where the name decides what a backup replaces ---
# ⛔ "Cannot say" was taken for "not there", and the backup went over the file just moved.
_bad=''; _n=0
while [ $_n -lt 24 ]; do
    _n=$((_n + 1)); rm -rf ba; mkdir -p ba/a ba/d; echo AX2 > ba/a/x~; echo AX > ba/a/x; echo DX > ba/d/x
    (cd ba && timeout 30 $F stat@$_n=5 -- "$BIN" mv -b a/x~ a/x d) > /dev/null 2>&1
    _all=$(cat ba/*/* ba/*/.x* 2> /dev/null | sort | paste -sd' ' -)
    [ "$_all" = "AX AX2 DX" ] || _bad="$_bad $_n:$_all"
done
is "every stat of mv -b failed once: nothing is lost" "" "$_bad"

echo "smoke-faults: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
