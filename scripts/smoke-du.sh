#!/bin/sh
# smoke-du.sh — behavioural test for `kriya du`.
#
# Compares output cell-by-cell against GNU `du` for the shipped flag
# matrix. Tree built fresh under WORK with deterministic file sizes
# (small 5-byte text + 4 KiB binary + nested-deep + side-branch).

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

# ⚠ `set -e` is on and this was a bare command, so THREE host dependencies were
# each fatal to the whole script rather than to one assertion: /dev/urandom
# existing (absent in a minimal chroot or an unpopulated initramfs — precisely
# the environments an AGNOS-targeted toolset runs in), `dd` existing, and `dd`
# accepting `status=none` (a GNU extension busybox's dd rejects). Random bytes
# are the better fixture where they are available, so probe rather than assume,
# and fall back to a deterministic payload the shell alone can produce.
gen_payload() {   # gen_payload <path> <kib>
    if [ -r /dev/urandom ] && head -c 1024 /dev/urandom >/dev/null 2>&1; then
        head -c $(( $2 * 1024 )) /dev/urandom > "$1"
    else
        : > "$1"
        _i=0
        while [ "$_i" -lt "$2" ]; do
            printf '%01024d' "$_i" >> "$1"
            _i=$((_i + 1))
        done
    fi
}

# Build a deterministic tree.
mkdir -p a/b/c d
echo "small" > a/file1
head -c 4096 /dev/urandom > a/big
echo "deep" > a/b/c/deeper
echo "side" > d/file
gen_payload big5m 5120
# ⛔ `du` compares st_blocks, which is NOT stable until writeback. Under delayed
# allocation — ext4 delalloc, and far more visibly btrfs and XFS, where a fresh
# file can report 0 blocks — kriya and GNU can sample the same file on opposite
# sides of the flush and disagree about a file neither of them touched.
# Cheap insurance; the fixtures are built once.
# Only this suite's files, one fsync each: a bare `sync` waits for every file system on the machine, and
# one that was being unmounted held four suites for five minutes.
settle() { find "$WORK" \( -type f -o -type d \) -exec sync {} + 2>/dev/null || true; }
settle

PASS=0
FAIL=0

expect_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s:\nexpected:\n%s\ngot:\n%s\n" "$1" "$2" "$3" >&2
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

# `du`'s subtree-traversal order isn't ABI-stable across filesystems,
# so we sort both outputs by path before comparing.
sorted_check() {
    name=$1
    shift
    k=$("$BIN" du "$@" | sort -k2)
    # ⛔ GNU du's DEFAULT BLOCK SIZE IS ENVIRONMENT-CONTROLLED and kriya's is not.
    # Measured on a 5-byte file: plain `du` prints 4, `POSIXLY_CORRECT=1 du`
    # prints 8 (512-byte units), `BLOCK_SIZE=1 du` prints 4096. kriya prints 4
    # in all three. So on any host exporting one of these — and POSIXLY_CORRECT
    # is not exotic — every one of the ~30 cell-by-cell comparisons below fails
    # at once, blaming kriya for the shell's environment.
    # ⚠ Pin the oracle's environment rather than kriya's: the comparison is
    # about du's ARITHMETIC, not about which units the caller asked for.
    g=$(env -u POSIXLY_CORRECT -u DU_BLOCK_SIZE -u BLOCK_SIZE du "$@" | sort -k2)
    expect_eq "$name" "$g" "$k"
}

# --- Default: per-dir entries only, 1024-byte blocks ---
sorted_check "default ."                .
sorted_check "default a"                a
sorted_check "default a b"              a d
sorted_check "default single file"      a/file1

# --- -s summary ---
sorted_check "du -s ."                  -s .
sorted_check "du -s a d"                -s a d
sorted_check "du -s file"               -s a/file1

# --- -a all entries ---
sorted_check "du -a"                    -a .
sorted_check "du -a -s"                 -a -s .
sorted_check "du -a a"                  -a a

# --- -h human-readable ---
sorted_check "du -h"                    -h .
sorted_check "du -h big5m"              -h big5m
sorted_check "du -h a/big"              -h a/big
sorted_check "du -ah"                   -ah .

# --- -b apparent size ---
sorted_check "du -b a/file1"            -b a/file1
sorted_check "du -b a"                  -b a

# --- -c grand total ---
sorted_check "du -c a d"                -c a d
sorted_check "du -sc a d"               -sc a d
sorted_check "du -c file"               -c a/file1

# --- -d max-depth ---
sorted_check "du -d 0"                  -d 0 .
sorted_check "du -d 1"                  -d 1 .
sorted_check "du -d 2"                  -d 2 .

# --- -S separate-dirs ---
sorted_check "du -S"                    -S .

# --- Symlink policy: -P default (no follow) vs -L follow ---
ln -s a alink
mkdir -p targetdir
echo "x" > targetdir/file
ln -s targetdir lnkdir
# Default -P treats lnkdir as a symlink (size of link text).
sorted_check "du default symlink"       lnkdir
sorted_check "du -L symlink follow"     -L lnkdir

# --- Long-form options ---
sorted_check "--summarize"              --summarize a
sorted_check "--all"                    --all a
sorted_check "--total"                  --total a d
sorted_check "--bytes"                  --bytes a/file1
sorted_check "--human-readable"         --human-readable a
sorted_check "--max-depth=1"            --max-depth=1 .

# --- Exit codes ---
expect_exit "du missing file"       1 "$BIN" du nope
expect_exit "du unknown flag"       2 "$BIN" du -Z .
expect_exit "du unknown long"       2 "$BIN" du --bogus .
expect_exit "du -d no arg"          2 "$BIN" du -d
expect_exit "du --max-depth=bad"    2 "$BIN" du --max-depth=abc .

# --- Default-to-`.` when no operand ---
k=$("$BIN" du | sort -k2)
# ⚠ Same environment pin as `sorted_check` — this one bypassed the helper.
g=$(env -u POSIXLY_CORRECT -u DU_BLOCK_SIZE -u BLOCK_SIZE du | sort -k2)
expect_eq "du with no operand" "$g" "$k"

# --- 1.6.16: -d past 2^63 is refused, not wrapped ---------------------------
#
# ⛔ `du -d 18446744073709551617` RAN AT DEPTH ONE, exit 0, where GNU refuses the
# number. Blanks and a `+` in front are GNU's too. ⚠ Two GNU readings stay
# refused: a negative depth (GNU clamps it to 0) and hex/octal (GNU reads base 0).
mkdir -p d16/a/b/c && printf 'x' > d16/a/b/c/f
d16_same() {   # d16_same <label> <du args...>
    _l=$1; shift
    _grc=0; du "$@" > d16_g.out 2>/dev/null || _grc=$?
    _krc=0; "$BIN" du "$@" > d16_k.out 2>/dev/null || _krc=$?
    if cmp -s d16_g.out d16_k.out && [ "$_grc" = "$_krc" ]; then PASS=$((PASS + 1))
    else FAIL=$((FAIL + 1)); printf 'FAIL %s: GNU exit %s, kriya exit %s\n' "$_l" "$_grc" "$_krc" >&2; fi
}
for _v in 0 1 ' 1' '+1' 9223372036854775807; do
    d16_same "du -d '$_v'" -d "$_v" d16
    d16_same "du --max-depth='$_v'" "--max-depth=$_v" d16
done
for _v in 9223372036854775808 18446744073709551616 18446744073709551617 99999999999999999999 '' 1x; do
    expect_exit "du -d '$_v' refused" 2 "$BIN" du -d "$_v" d16
    _grc=0; du -d "$_v" d16 >/dev/null 2>&1 || _grc=$?
    expect_eq "...and by GNU" "yes" "$([ "$_grc" != 0 ] && echo yes || echo no)"
done
expect_exit "du -d -1 refused (GNU clamps to 0)" 2 "$BIN" du -d -1 d16
expect_exit "du -d 0x2 refused (GNU reads hex)"  2 "$BIN" du -d 0x2 d16
err=$("$BIN" du -d 18446744073709551617 d16 2>&1 >/dev/null || true)
expect_eq "du -d diagnostic" "kriya du: error: invalid maximum depth '18446744073709551617'" "$err"

# --- --exclude, -X, --inodes, -0, -x (1.8.3) ---------------------------
# Measured against coreutils 9.4 and 9.7: identical on every case here.
rm -rf ex; mkdir -p ex/t/a/sub ex/t/b
gen_payload ex/t/x.o 5; gen_payload ex/t/a/y.o 9; gen_payload ex/t/a/sub/z.c 3; : > ex/t/b/k
ln ex/t/x.o ex/t/a/hard
printf '*.o\nsub  \n\n' > ex/pats
cd ex
sorted_check "--exclude='*.o'"                  -a --exclude='*.o' t
sorted_check "--exclude=sub (a directory, not entered)" -a --exclude=sub t
sorted_check "--exclude=a/sub (a path suffix)"  -a --exclude=a/sub t
sorted_check "--exclude=t/a"                    -a --exclude=t/a t
sorted_check "--exclude='*/a' (* crosses /)"    -a --exclude='*/a' t
sorted_check "--exclude='?.o'"                  -a --exclude='?.o' t
sorted_check "--exclude='[xy].o'"               -a --exclude='[xy].o' t
sorted_check "--exclude twice"                  -a --exclude='*.o' --exclude=sub t
sorted_check "--exclude PATTERN (separate word)" -a --exclude '*.o' t
sorted_check "--exclude with -s"                -s --exclude='*.o' t
sorted_check "--exclude='\\*.o' (escaped: literal)" -a --exclude='\*.o' t
sorted_check "--exclude='sub/' (matches nothing)" -a --exclude='sub/' t
sorted_check "--exclude naming the operand prints nothing" --exclude=t t
sorted_check "-X FILE (trailing blanks trimmed, blank lines skipped)" -a -X pats t
sorted_check "--exclude-from=FILE"              -a --exclude-from=pats t
_k=0; "$BIN" du -X nosuch t >/dev/null 2>&1 || _k=$?
expect_eq "-X of a missing file: exit 1, as GNU" "1" "$_k"
sorted_check "--inodes"                         --inodes t
sorted_check "--inodes -a (a hard link once)"   --inodes -a t
sorted_check "--inodes -s"                      --inodes -s t
sorted_check "--inodes -c"                      --inodes -c t t/a
sorted_check "--inodes -l"                      --inodes -sl t
sorted_check "--inodes -S"                      --inodes -S t
sorted_check "--inodes -d 1"                    --inodes -d 1 t
sorted_check "--inodes -b (ignored, with a warning)" --inodes -sb t
_ke=$("$BIN" du --inodes -sb t 2>&1 >/dev/null)
expect_eq "--inodes -b warns in GNU's words" "kriya du: warning: options --apparent-size and -b are ineffective with --inodes" "$_ke"
expect_eq "--inodes -h humanizes the count in powers of 1024, as GNU" \
    "$(env -u POSIXLY_CORRECT -u DU_BLOCK_SIZE -u BLOCK_SIZE du --inodes -sh "$ROOT/src")" "$("$BIN" du --inodes -sh "$ROOT/src")"
expect_eq "-0 ends each line with NUL" "$(du -0 t | od -c)" "$("$BIN" du -0 t | od -c)"
expect_eq "--null -a -c"               "$(du --null -a -c t | od -c)" "$("$BIN" du --null -a -c t | od -c)"
cd ..
# -x needs a mount point inside the tree, without privileges: /dev's pts, shm and mqueue mounts.
if [ "$(stat -c %d /dev)" != "$(stat -c %d /dev/pts 2>/dev/null)" ] 2>/dev/null; then
    expect_eq "du -xa /dev omits the /dev/pts mount, as GNU" "$(du -xa /dev 2>/dev/null | sort)" "$("$BIN" du -xa /dev 2>/dev/null | sort)"
    expect_eq "...which -a without -x lists" "1|0" \
        "$("$BIN" du -a /dev 2>/dev/null | grep -c '/dev/pts$')|$("$BIN" du -xa /dev 2>/dev/null | grep -c '/dev/pts$')"
else
    echo "skip: /dev/pts is not a separate mount here -- du -x is not exercised"
fi

# --- the walk's memory (1.8.3) -----------------------------------------
# ⛔ The walk allocated a 4 KiB getdents buffer per directory and a path per entry and freed
# neither: `du -s /usr` peaked at 72 MB (GNU 7.6). Over 6,000 directories the 1.8.2 walk
# needs over 32 MB of address space and dies of SIGSEGV under that cap; the reusing walk runs
# in under 24 MB.
rm -rf many; mkdir many
seq 1 6000 | sed 's|^|many/d|' | xargs mkdir
_rc=0; ( ulimit -v 32768 2>/dev/null; "$BIN" du -s many >/dev/null 2>&1 ) || _rc=$?
expect_eq "du -s over 6,000 directories fits in 32 MB of address space" "0" "$_rc"
expect_eq "...and its total is GNU's" "$(du -s many | cut -f1)" "$("$BIN" du -s many | cut -f1)"

# --- 1.8.9: a directory that cannot be read still has its line -------------------
# ⛔ GNU's FTS_DNR: *cannot read directory*, the directory's own blocks on its line (0 under -b,
# where a directory counts nothing), exit 1, and the walk goes on. kriya said *cannot access*,
# printed no line, and under -b added the directory's st_size to its parent: `du -ba x` said 65
# where GNU says 5. ⚠ Only as a regular user: root reads a 000 directory.
if [ "$(id -u)" != 0 ]; then
    rm -rf dnr; mkdir -p dnr/u dnr/r; echo data > dnr/r/f; echo zz > dnr/u/g; chmod 000 dnr/u
    for _a in "-a" "-b -a" "-s" "-d 0" "-S" "-c"; do
        _rc=0; _k=$("$BIN" du $_a dnr 2>/dev/null) || _rc=$?
        _grc=0; _g=$(du $_a dnr 2>/dev/null) || _grc=$?
        expect_eq "unreadable directory: du $_a" "$_g rc=$_grc" "$_k rc=$_rc"
    done
    expect_eq "...says it cannot READ it" "1" \
        "$("$BIN" du dnr 2>&1 >/dev/null | grep -c "cannot read directory 'dnr/u'" || true)"
    chmod 755 dnr/u
fi

# --- 1.9.5: units ---------------------------------------------------------
# ⛔ `-h` WAS WRONG AT EVERY CARRY: a file one byte short of 1 MiB was `1024K` (GNU `1.0M`), 10,433,331
# bytes were `10.0M` for `10M`, a petabyte was `1024T`. And `-k` did not take `-h` back, nor leave
# `-b`'s lengths alone: the last of `-h`, `-k` and `-b` sets the unit, and `-b` counts lengths
# whatever follows it.
mkdir units
_i=0
for _s in 1 1023 1024 1025 10137 10240 10241 1047552 1048575 1048576 1048577 10433331 10485760 \
          1072693248 1073741823 1099511627775; do
    _i=$((_i + 1)); truncate -s "$_s" "units/s$_i"
done
sorted_check "du -bh at every rounding boundary" -abh units
for _u in -h -k -b -hk -kh -bk -kb -bh -hb -bhk -bkh; do
    sorted_check "du $_u" "$_u" -a units ex/t
    sorted_check "du $_u -c -S" "$_u" -c -S ex/t
done
# Past ext4's 16 TiB: a tmpfs takes a length up to 2^63 - 1.
if [ -w /dev/shm ]; then
    _far=$(mktemp /dev/shm/kriya-du.XXXXXX)
    for _s in 1125899906842624 1152921504606846976 9223372036854775807; do
        truncate -s "$_s" "$_far"
        sorted_check "du -bh of $_s bytes" -bh "$_far"
        sorted_check "du -bk of $_s bytes" -bk "$_far"
    done
    rm "$_far"
    # ⛔ Lengths were added as signed numbers: two of 2^63 - 1 were `0` in the default unit, two of
    # 5 EiB twenty digits under -h. Three of them pass 2^64 too, and are GNU's `Infinity`.
    _far=$(mktemp -d /dev/shm/kriya-du.XXXXXX)
    mkdir "$_far/d"
    for _s in 5764607523034234880 9223372036854775807; do
        rm -f "$_far/x" "$_far/d/y"
        truncate -s "$_s" "$_far/x" "$_far/d/y"
        for _u in -b -bh -bk "--apparent-size -h" "-bh -S" "-bk -s"; do
            sorted_check "du $_u of two files of $_s bytes" $_u -c "$_far/x" "$_far/d/y"
            sorted_check "du $_u of a directory with them" $_u "$_far"
        done
    done
    truncate -s 9223372036854775807 "$_far/z"
    for _u in -b -bh -bk "-b -S"; do sorted_check "du $_u past 2^64 bytes" $_u -c "$_far"; done
    expect_eq "...is Infinity" "Infinity	$_far" "$("$BIN" du -sb "$_far")"
    rm -r "$_far"
fi
expect_eq "-- ends the options" "4	./-h" "$(cd units && echo x > ./-h && "$BIN" du -- ./-h)"
expect_exit "du -- -h names a file" 1 "$BIN" du -- -h
# `--apparent-size` is `-b` without its unit.
for _u in "" -k -h -b -hk -bh; do
    sorted_check "du --apparent-size $_u" --apparent-size $_u -a units ex/t
    sorted_check "du $_u --apparent-size -S" $_u --apparent-size -S ex/t
done
rm -r units

# --- 1.9.5: -s against -d ---
# ⛔ `du -s -d 2` was taken at exit 0, and the depth ignored. A depth of 0 is what -s means, so GNU
# only warns.
sorted_check "du -s -d 0" -s -d 0 ex/t
expect_eq "...with GNU's warning" "kriya du: warning: summarizing is the same as using --max-depth=0" \
    "$("$BIN" du -s -d 0 ex/t 2>&1 >/dev/null)"
expect_exit "du -s -d 2 refused (GNU too)" 2 "$BIN" du -s -d 2 ex/t
expect_eq "...and says so" "kriya du: error: summarizing conflicts with --max-depth '2'" \
    "$("$BIN" du -d 2 -s ex/t 2>&1 || true)"
_grc=0; du -s -d 2 ex/t >/dev/null 2>&1 || _grc=$?
expect_eq "...as GNU does" "1" "$_grc"
sorted_check "the last -d is the one that counts" -s -d 2 -d 0 ex/t

# --- 1.9.5: -H and -D follow an operand and nothing below it ---
mkdir -p dref/d/sub dref/far; gen_payload dref/d/sub/f 8; gen_payload dref/far/g 24
ln -s d dref/ln; ln -s ../far dref/d/in; ln -s nowhere dref/dang
for _o in "-H" "-D" "--dereference-args" "-HP" "-PH" "-LH" "-HL" "-LD" "-H -c" "-H -d 0" "-H -b" "-H -l" "-H -x"; do
    sorted_check "du $_o" $_o -a dref/ln dref/d/in dref/far
    sorted_check "du $_o, one operand" $_o -a dref/ln
done
sorted_check "du -H of a file, of a directory" -H -a dref/far/g dref/d
expect_eq "du -H of a dangling link" "1 kriya du: cannot access 'dref/dang': no such file or directory" \
    "$(_r=0; _e=$("$BIN" du -H dref/dang 2>&1) || _r=$?; echo "$_r $_e")"
rm -r dref

# --- 1.9.5: a -X FILE that cannot be read ---
# ⛔ Every read error was the end of the file, so `-X` of a directory excluded nothing, at exit 0.
expect_eq "du -X DIRECTORY" "1 kriya du: ex: is a directory" \
    "$(_r=0; _e=$("$BIN" du -X ex ex/t 2>&1) || _r=$?; echo "$_r $_e")"
expect_eq "du -X - reads standard input" "$(printf '*.o\nsub  ' | du -a -X - ex/t | sort)" \
    "$(printf '*.o\nsub  ' | "$BIN" du -a -X - ex/t | sort)"
# A pattern with no wildcard is compared and not matched: a lone backslash at its end is a backslash.
mkdir -p bs/b bs/c; for _f in 'bs/\' 'bs/a\' bs/a bs/b/f; do head -c 9000 /dev/zero > "$_f"; done
sorted_check "--exclude='\\'"      -a '--exclude=\' bs
sorted_check "--exclude='a\\'"     -a '--exclude=a\' bs
sorted_check "--exclude='*\\'"     -a '--exclude=*\' bs
sorted_check "--exclude='a\\\\'"  -a '--exclude=a\\' bs
# ...with what follows every slash, where a wildcard is not tried between two.
sorted_check "--exclude= bs/"         -a --exclude= bs/
sorted_check "--exclude= bs"          -a --exclude= bs
sorted_check "--exclude=/b bs//b"     -a --exclude=/b bs//b
sorted_check "--exclude=/[b] bs//b"   -a '--exclude=/[b]' bs//b
sorted_check "--exclude='\\b'"        -a '--exclude=\b' bs
# Several slashes after an operand count as one, and the names below it are `bs/b`.
for _o in bs/ bs// bs///; do
    sorted_check "$_o"                 -a "$_o"
    sorted_check "--exclude=bs/b $_o"  --exclude=bs/b "$_o"
done
expect_eq "...and it did exclude" "0" "$(printf '*.o\nsub  ' | "$BIN" du -a -X - ex/t | grep -c '\.o$' || true)"
{ printf '%070000d' 0; printf '\n*.o\n'; } > ex/long
sorted_check "du -X FILE with a line of 70,000 bytes" -a -X ex/long ex/t

# --- 1.9.5: a value on an option that takes none ---
# ⛔ `du --all=0` was `du --all`.
for _o in all summarize total human-readable bytes apparent-size dereference no-dereference \
          dereference-args separate-dirs count-links one-file-system inodes null; do
    expect_exit "du --$_o=0 refused" 2 "$BIN" du "--$_o=0" ex/t
done

# --- 1.9.5: a directory read that fails ---
# ⛔ It ended the directory in silence: a total that was too small, at exit 0. ⚠ ENOENT stays silent:
# it is what Linux answers for a directory removed while open (smoke-vanish.sh).
_SE="python3 -I $ROOT/scripts/fault-run.py"
if python3 -I "$ROOT/scripts/fault-run.py" getdents64=5 -- ls . > /dev/null 2>&1 || [ $? != 125 ]; then
    for _a in "-a" "-s" "-b -a" "-c" "-d 0" "-h"; do
        _rc=0; _k=$($_SE getdents64=5 -- "$BIN" du $_a ex/t 2>"$WORK/ke") || _rc=$?
        _grc=0; _g=$($_SE getdents64=5 -- du $_a ex/t 2>/dev/null) || _grc=$?
        expect_eq "a directory that cannot be read: du $_a" "$_g rc=$_grc" "$_k rc=$_rc"
        expect_eq "...with the reason" "kriya du: cannot read directory 'ex/t': input/output error" "$(cat "$WORK/ke")"
    done
    expect_eq "...but ENOENT is the end of a removed one" "0 0" \
        "$(_r=0; _e=$($_SE getdents64=2 -- "$BIN" du ex/t 2>&1 >/dev/null) || _r=$?; echo "$_r ${#_e}")"
else
    echo "skip: nothing can be traced here -- a failing directory read is not exercised"
fi

# --- 1.9.5: names in a message ---
# ⛔ Written raw, a name with a newline in it made a second line, and one with an escape sequence
# reached the terminal.
expect_eq "a newline in the name of a missing operand" "kriya du: cannot access 'x'\$'\\n''y': no such file or directory" \
    "$("$BIN" du "$(printf 'x\ny')" 2>&1 || true)"

# --- 1.9.5: what needs a mount ---
# Bind mounts, and a file system made to order (scripts/fusefs.py), in a mount namespace of its own.
cat > ns.sh <<'NSEOF'
set -e
BIN=$1; FUSEFS=$2; cd "$3"
same() {   # same LABEL ARG... — the lines and the status, against GNU
    _l=$1; shift
    _gr=0; du "$@" > g.out 2>/dev/null || _gr=$?
    _kr=0; "$BIN" du "$@" > k.out 2>k.err || _kr=$?
    if [ "$(sort g.out)" = "$(sort k.out)" ] && [ $_gr = $_kr ]; then echo "same $_l"
    else echo "differ $_l"; diff g.out k.out || true; fi
}
mount -t tmpfs none . && cd "$3" || exit 3
# A tree mounted inside itself, and one whose repeated directory lies below the mount point.
mkdir -p top/sub/again top/x P/anc/a/b
head -c 100000 /dev/zero > top/x/f; head -c 40000 /dev/zero > P/anc/f
mount --bind top top/sub/again
mount --bind P P/anc/a/b
for _a in -k -a -s -b -l -al -c -S -x --inodes; do
    same "$_a, a tree mounted in itself" $_a top
    same "$_a, an ancestor's parent mounted below" $_a P/anc
done
same "two operands" top P/anc
echo "once: $([ "$("$BIN" du -s top | cut -f1)" = "$("$BIN" du -s top/x | cut -f1)" ] && echo yes)"
umount top/sub/again P/anc/a/b
# -x: a mounted FILE is on another file system too.
mkdir x; mount -t tmpfs none x; head -c 50000 /dev/zero > x/other
: > top/hole; mount --bind x/other top/hole
same "-x, a file mounted over a file" -x -a top
same "-xs, a file mounted over a file" -x -s top
same "the same without -x" -a top
echo "-x lists it: $("$BIN" du -x -a top | grep -c hole || true)"
umount top/hole
mkdir m
if python3 -I "$FUSEFS" m odd 2>/dev/null; then
    # ⛔ Rounding each file up to 1 KiB made ten files of one 512-byte block 10 KiB.
    for _a in -k -a -s -h -c -S; do same "$_a, odd block counts" $_a m; done
    echo "ten half-KiB files: $("$BIN" du -s m)"
    umount m
    python3 -I "$FUSEFS" m rderr
    same "-a, a read that fails half way" -a m
    # ⚠ Without -a GNU loses the line, and with two operands the message and the status too.
    _r=0; "$BIN" du m/d1 m > k.out 2>k.err || _r=$?
    echo "half way: $_r $(cat k.err k.out | tr '\n\t' '; ')"
    umount m
fi
NSEOF
mkdir ns
_ns=
if unshare -m -r true 2>/dev/null; then
    unshare -m -r sh ns.sh "$BIN" "$ROOT/scripts/fusefs.py" "$WORK/ns" > ns.out 2>ns.err || true
    _ns=$(cat ns.out)
fi
if [ -z "$_ns" ]; then
    echo "skip: no unprivileged mount namespace -- mounts are not exercised"
else
    expect_eq "every line and status under mounts is GNU's" "" "$(grep -v '^same ' ns.out | grep -v '^once: ' |
        grep -v '^-x lists' | grep -v '^ten half' | grep -v '^half way' || true)"
    expect_eq "...and they ran" "22" "$(grep -c '^same .*mount' ns.out || true)"
    expect_eq "a tree mounted in itself is counted once" "once: yes" "$(grep '^once' ns.out)"
    expect_eq "-x leaves a mounted file out" "-x lists it: 0" "$(grep '^-x lists' ns.out)"
    if grep -q '^ten half' ns.out; then
        expect_eq "ten files of 512 bytes" "ten half-KiB files: 6	m" "$(grep '^ten half' ns.out)"
        expect_eq "a read that fails half way: the lines and the total stand" \
            "half way: 1 kriya du: cannot read directory 'm/d1': input/output error;2 m/d1;1 m;" "$(grep '^half way' ns.out)"
    else
        echo "skip: no FUSE here -- odd block counts are not exercised"
    fi
fi

# --- 1.9.5: --help and --version anywhere among the options ---
# ⛔ They counted only as the first word: `du -s --help` was an unknown option.
expect_eq "du -s --help" "$("$BIN" du --help)" "$("$BIN" du -s --help 2>&1)"
expect_eq "du -s --version" "$("$BIN" du --version)" "$("$BIN" du -s --version 2>&1)"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
