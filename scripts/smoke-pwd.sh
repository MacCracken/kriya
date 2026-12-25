#!/bin/sh
# smoke-pwd.sh — behavioural test for `kriya pwd`.
#
# ⛔ The oracle is `/usr/bin/pwd`, NEVER the shell builtin. `pwd` is a builtin in
# every POSIX shell, so a bare `pwd` in this script measures the shell — and the
# builtin's default is `-L` while GNU's binary defaults to `-P`, which is
# precisely the distinction under test.

set -e

# ⛔ POSIXLY_CORRECT FLIPS GNU `pwd` FROM -P TO -L, which is the exact axis under
# test — a host exporting it turns every default-mode comparison below into a
# comparison of two different modes. kriya matches GNU's DEFAULT and declines
# the variable (ADR 0011's reasoning: an environment variable set for some
# unrelated tool should not silently change what this one prints), so the oracle
# has to decline it too.
unset POSIXLY_CORRECT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"
GNU=/usr/bin/pwd

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi
if [ ! -x "$GNU" ]; then
    echo "skip: no /usr/bin/pwd to compare against"
    echo "0 passed, 0 failed (0 total)"
    exit 0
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

mkdir -p real
ln -s real sym

# Compare kriya against GNU with an explicitly controlled environment.
same() {
    label=$1; shift
    g=$(cd "$WORK/sym" && env "$@" "$GNU" 2>&1)
    k=$(cd "$WORK/sym" && env "$@" "$BIN" pwd 2>&1)
    expect_eq "pwd: $label" "$g" "$k"
}

# ⛔ THE DEFAULT IS PHYSICAL. POSIX says `pwd` defaults to `-L`; GNU deliberately
# does not, and kriya follows GNU — from inside a symlinked directory the
# default prints the RESOLVED path. ⚠ kriya defaulted to LOGICAL before 1.5.3.
same "default from a symlinked dir"  PWD="$WORK/sym"
same "default, PWD unset"            -u PWD
# ⛔ ...and the logical form VALIDATES \$PWD rather than trusting it. All three
# of these must fall back to the physical path: kriya used to echo \$PWD back
# whenever it merely began with a `/`, so `PWD=/etc pwd` printed `/etc` from a
# completely different directory.
same "default, PWD names another dir" PWD=/etc
same "default, PWD relative"          PWD=relative
same "default, PWD contains .."       PWD="$WORK/real/../real"

lsame() {
    label=$1; shift
    g=$(cd "$WORK/sym" && env "$@" "$GNU" -L 2>&1)
    k=$(cd "$WORK/sym" && env "$@" "$BIN" pwd -L 2>&1)
    expect_eq "pwd -L: $label" "$g" "$k"
}
lsame "valid \$PWD is used"      PWD="$WORK/sym"
lsame "\$PWD naming another dir" PWD=/etc
lsame "\$PWD relative"           PWD=relative
lsame "\$PWD with .."            PWD="$WORK/real/../real"
lsame "\$PWD unset"              -u PWD

psame() {
    label=$1; shift
    g=$(cd "$WORK/sym" && env "$@" "$GNU" -P 2>&1)
    k=$(cd "$WORK/sym" && env "$@" "$BIN" pwd -P 2>&1)
    expect_eq "pwd -P: $label" "$g" "$k"
}
psame "ignores a valid \$PWD"    PWD="$WORK/sym"

# ⛔ GIVEN BOTH, THE LAST ONE APPLIES (POSIX; 1.9.5). -P won wherever it stood, so `alias pwd='pwd -P'`
# could not be undone by a -L after it.
for o in "-P -L" "-L -P" "-PL" "-LP" "-L -P -L" "-P -L -P" "--physical --logical" "--logical --physical"; do
    # shellcheck disable=SC2086
    g=$(cd "$WORK/sym" && env PWD="$WORK/sym" "$GNU" $o 2>&1)
    # shellcheck disable=SC2086
    k=$(cd "$WORK/sym" && env PWD="$WORK/sym" "$BIN" pwd $o 2>&1)
    expect_eq "pwd $o" "$g" "$k"
done

# $PWD spellings that name the directory and are, or are not, a plain path of it.
for v in "$WORK/sym/." "$WORK/./sym" "$WORK/sym/.." "$WORK//sym" "$WORK/sym/" "$WORK/sym/..." "/../$WORK/sym" ""; do
    lsame "\$PWD=$v" PWD="$v"
done

# The page names the default it has.
expect_eq "pwd --help: -P is the default" "1" "$("$BIN" pwd --help | grep -c -- '-P, --physical .*(default)')"
expect_eq "pwd --help: and only -P" "1" "$("$BIN" pwd --help | grep -c '(default)')"

# ⛔ A DIRECTORY WHOSE PATH IS PAST 4,096 BYTES, which the kernel will not print (1.9.5: `pwd` failed).
if command -v python3 >/dev/null; then
    out=$(BIN="$BIN" GNU="$GNU" python3 - 2>&1 <<'PY'
import os, subprocess
top = os.getcwd()
os.mkdir("deep"); os.chdir("deep")
for _ in range(20):
    os.mkdir("d" * 250); os.chdir("d" * 250)
g = subprocess.run([os.environ["GNU"]], capture_output=True)
k = subprocess.run([os.environ["BIN"], "pwd"], capture_output=True)
print(g.returncode, k.returncode, g.stdout == k.stdout, len(k.stdout) > 5000, k.stderr.decode())
for _ in range(20):
    os.chdir(".."); os.rmdir("d" * 250)
os.chdir(top); os.rmdir("deep")
PY
)
    expect_eq "pwd below 4096 bytes of path" "0 0 True True " "$out"
fi

# ⛔ A DIRECTORY THE ROOT DOES NOT REACH: the kernel answers `(unreachable)/a`, which is no path, and
# `pwd` printed it at exit 0 (1.9.5; glibc's CVE-2018-1000001). It takes a user namespace.
cat > unreach.sh <<'SH'
mkdir m && mount -t tmpfs none m && mkdir m/a && cd m/a && umount -l ../../m || exit 77
"$BIN" pwd; echo "rc $?"
"$BIN" pwd -L; echo "rc $?"
SH
rc=0
out=$(BIN="$BIN" unshare -Urm sh "$WORK/unreach.sh" 2>/dev/null) || rc=$?
if [ "$rc" = "0" ]; then
    expect_eq "pwd in an unreachable directory" "rc 1
rc 1" "$out"
else
    echo "skip: no user namespace for the unreachable directory"
fi

# ⚠ -L and -P must actually DIFFER here, or every assertion above would pass for
# an implementation that ignored both flags.
lv=$(cd "$WORK/sym" && PWD="$WORK/sym" "$BIN" pwd -L)
pv=$(cd "$WORK/sym" && PWD="$WORK/sym" "$BIN" pwd -P)
if [ "$lv" = "$pv" ]; then
    FAIL=$((FAIL + 1)); printf 'FAIL pwd: -L and -P produced the same path\n' >&2
else
    PASS=$((PASS + 1))
fi

# Operands are a usage error.
rc=0; "$BIN" pwd extra >/dev/null 2>&1 || rc=$?
expect_eq "pwd: an operand is a usage error" "2" "$rc"
expect_eq "pwd: and is named" "kriya pwd: error: extra operand 'extra'" "$("$BIN" pwd extra 2>&1 || true)"

TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
