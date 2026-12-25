#!/bin/sh
# smoke-mkdir.sh — behavioural test for `kriya mkdir`.
#
# Unit tests in tests/kriya.tcyr cover the mode arithmetic (kmode_*).
# End-to-end mkdir behaviour — actually creating directories, mode
# bits, error-path exit codes — needs a real filesystem, so it lives
# here. Modeled on bench-coldstart.sh.
#
# Exit 0 on full pass, non-zero on first failure.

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

# expect_eq <name> <expected> <actual>
expect_eq() {
    name=$1
    expected=$2
    actual=$3
    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: expected '%s', got '%s'\n" "$name" "$expected" "$actual" >&2
    fi
}

# expect_exit <name> <expected_exit> <command...>
expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

# expect_dir <name> <path>
expect_dir() {
    if [ -d "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' is not a directory\n" "$1" "$2" >&2
    fi
}

# expect_mode <name> <expected_octal> <path>
expect_mode() {
    actual=$(stat -c %a "$3" 2>/dev/null || stat -f %Lp "$3" 2>/dev/null || echo none)
    # Strip leading zeros from comparator
    exp="$2"
    while [ "${exp#0}" != "$exp" ] && [ -n "${exp#0}" ]; do exp="${exp#0}"; done
    [ -z "$exp" ] && exp=0
    while [ "${actual#0}" != "$actual" ] && [ -n "${actual#0}" ]; do actual="${actual#0}"; done
    [ -z "$actual" ] && actual=0
    expect_eq "$1" "$exp" "$actual"
}

# --- happy paths ---
expect_exit "mkdir foo"           0 "$BIN" mkdir foo
expect_dir  "foo exists"          foo

expect_exit "mkdir -p a/b/c"      0 "$BIN" mkdir -p a/b/c
expect_dir  "a/b/c exists"        a/b/c

expect_exit "mkdir -p existing"   0 "$BIN" mkdir -p foo
expect_exit "mkdir -p /"          0 "$BIN" mkdir -p /

# Multiple operands; all succeed.
expect_exit "mkdir m1 m2"         0 "$BIN" mkdir m1 m2
expect_dir  "m1 exists"           m1
expect_dir  "m2 exists"           m2

# --- error paths ---
# Existing directory without -p is a failure (exit 1).
expect_exit "mkdir existing"      1 "$BIN" mkdir foo

# Missing parent without -p (exit 1).
expect_exit "mkdir missing parent" 1 "$BIN" mkdir nope/deep

# No operands (exit 2 — usage error).
expect_exit "no operands"         2 "$BIN" mkdir

# Bad octal mode (exit 2 — usage error).
expect_exit "bad mode"            2 "$BIN" mkdir -m bogus q1
expect_exit "octal 8 rejected"    2 "$BIN" mkdir -m 0888 q2

# Existing non-directory at intermediate component (exit 1).
: > afile
expect_exit "mkdir -p over file"  1 "$BIN" mkdir -p afile/sub

# Multiple operands, one fails — exit 1 but the other still created.
expect_exit "partial failure"     1 "$BIN" mkdir afile good1
expect_dir  "good1 created anyway" good1

# --- mode (-m) ---
expect_exit "mkdir -m 700 sec"    0 "$BIN" mkdir -m 700 sec
expect_mode "sec is 0700"         700 sec

expect_exit "mkdir -m 0755 pub"   0 "$BIN" mkdir -m 0755 pub
expect_mode "pub is 0755"         755 pub

# --p- only applies to the named (final) component, not intermediates.
# Intermediate dirs inherit the umask default; we don't assert their
# exact bits (depends on caller umask) — just that the final is right.
expect_exit "mkdir -p -m 700"     0 "$BIN" mkdir -p -m 700 inter/leaf
expect_mode "leaf is 0700"        700 inter/leaf

# --- verbose ---
out=$("$BIN" mkdir -v vdir 2>&1)
expect_eq "verbose output" "kriya mkdir: created directory 'vdir'" "$out"

# --- -m, all of it (1.9.5) -----------------------------------------------------
# `<exit status> <all it wrote>` of one command.
said() { _rc=0; _said=$("$@" 2>&1) || _rc=$?; printf "%s %s\n" "$_rc" "$_said"; }

expect_exit "symbolic modes"          0 "$BIN" mkdir -m u=rwx,go= sym1
for _m in =0750 =07 +0700 =0700,u-w; do                     # digits after an operator
    rm -rf op_g op_k; _g=0; (umask 022; mkdir -m $_m op_g) 2>/dev/null || _g=$?
    _k=0; (umask 022; "$BIN" mkdir -m $_m op_k) 2>/dev/null || _k=$?
    expect_eq "mkdir -m $_m" "$_g $(stat -c %a op_g 2>&1 | sed 's/op_g/D/')" "$_k $(stat -c %a op_k 2>&1 | sed 's/op_k/D/')"
done
for _m in =8 =08 =78; do expect_exit "mkdir -m $_m: 8 is no octal digit" 2 "$BIN" mkdir -m $_m op_8; done
expect_mode "u=rwx,go= is 0700"       700 sym1
expect_exit "...from a=rwx"           0 sh -c "umask 077; '$BIN' mkdir -m o-w sym2"
expect_mode "o-w is 0775, whatever the umask" 775 sym2
expect_exit "...a clause that names nobody" 0 sh -c "umask 022; '$BIN' mkdir -m =rwx sym3"
expect_mode "=rwx goes through the umask" 755 sym3
expect_exit "leading zeros"           0 "$BIN" mkdir -m 0000750 zeros
expect_mode "0000750 is 0750"         750 zeros
expect_exit "a sticky directory"      0 "$BIN" mkdir -m 1777 sticky
expect_mode "1777"                    1777 sticky
# ⚠ GNU's answers, off the straight line: the write bits an `+t` leaves out stay out.
for mm in "+t 1755" "g+s 2777" "+t,g+w 1777" "= 0" "+w 777" "=rwx 755" "o-rx 772"; do
    expect_exit "mkdir -m ${mm% *}"   0 sh -c "umask 022; '$BIN' mkdir -m '${mm% *}' 'm${mm% *}'"
    expect_mode "...is ${mm#* }"      "${mm#* }" "m${mm% *}"
done
# ⛔ `mkdir -m "$unset" d` made `d` with the umask's mode, exit 0.
expect_exit "an empty mode"           2 "$BIN" mkdir -m '' nomode
expect_exit "...and as --mode="       2 "$BIN" mkdir --mode= nomode
expect_eq   "...makes nothing"        "no" "$([ -e nomode ] && echo yes || echo no)"

# ⛔ THE MODE IS THE ONE mkdir(2) MADE IT WITH. It used to be made with the umask's and changed by
# name afterwards, so a `-m 700` directory stood open to others in between. A later chmod shows as a
# change time after the birth time, in some of a few thousand if not in each.
mkdir many
i=0
while [ "$i" -lt 3000 ]; do echo "many/$i"; i=$((i + 1)); done > names
if [ "$(stat -c %W many 2>/dev/null || echo 0)" != 0 ] && [ "$(stat -c %W many)" != - ]; then
    # shellcheck disable=SC2046
    expect_exit "3,000 directories at -m 700" 0 "$BIN" mkdir -m 700 $(cat names)
    expect_eq "none was changed after it was made" "0" \
        "$(find many -mindepth 1 -printf '%p\n' | xargs stat -c '%.W %.Z' | awk '$1 != $2' | wc -l | tr -d ' ')"
else
    echo "SKIP the mode at birth: no birth times here" >&2
fi

# The set-group-ID bit a directory takes from its parent stays, unless the mode has a digit for it.
mkdir sgid
if chmod g+s sgid 2>/dev/null && [ "$(stat -c %a sgid)" -ge 2000 ]; then
    expect_exit "under a set-group-ID parent" 0 "$BIN" mkdir -m 700 sgid/a
    expect_mode "...the bit stays"            2700 sgid/a
    expect_exit "...with five digits"         0 "$BIN" mkdir -m 00700 sgid/b
    expect_mode "...it goes"                  700 sgid/b
fi
# A default ACL of the parent takes bits away inside mkdir(2); -m still gives what it says.
mkdir acl
if command -v setfacl >/dev/null 2>&1 && setfacl -d -m u::rwx,g::r-x,o::--- acl 2>/dev/null; then
    expect_exit "under a default ACL" 0 "$BIN" mkdir -m 777 acl/a
    expect_mode "...-m 777 is 0777"   777 acl/a
fi

# --- -p, as it was typed (1.9.5) -------------------------------------------------
# ⛔ `link/..` IS THE PARENT OF WHAT THE LINK POINTS AT. The operand was normalised as text first,
# where it is nothing, and `new` was made here instead, exit 0.
mkdir -p far/dir; ln -s far/dir lk
expect_exit "mkdir -p link/../new"    0 "$BIN" mkdir -p lk/../new/x
expect_dir  "...is made beside the link's target" far/new/x
expect_eq   "...and not here"         "no" "$([ -e new ] && echo yes || echo no)"
expect_exit "mkdir -p missing/../y makes both" 0 "$BIN" mkdir -p mis/../y
expect_dir  "...the one on the way too" mis
expect_dir  "...and y"                y
# A directory made on the way is one its owner can use, whatever the umask says.
expect_exit "mkdir -p under umask 0377" 0 sh -c "umask 0377; '$BIN' mkdir -p um/a/b"
expect_mode "...the way there"        700 um
expect_mode "...and the last one keeps to the umask" 400 um/a/b
chmod -R u+rwx um
seg=$(printf '%0200d' 0); long=deep
i=0
while [ "$i" -lt 30 ]; do long="$long/$seg"; i=$((i + 1)); done
expect_exit "mkdir -p past PATH_MAX"  0 "$BIN" mkdir -p "$long"
expect_exit "...and again"            0 "$BIN" mkdir -p "$long/"
expect_eq "mkdir -p over a file" "1 kriya mkdir: afile: file exists" "$(said "$BIN" mkdir -p afile)"
ln -s nowhere dangle
expect_eq "...and through a dangling link" "1 kriya mkdir: dangle: file exists" "$(said "$BIN" mkdir -p dangle/x)"

esc=$(printf 'e\033[2Jx')
expect_eq "-v quotes the name" "0 kriya mkdir: created directory 'e'\$'\\033''[2Jx'" "$(said "$BIN" mkdir -v "$esc")"

# --- what it cannot make, and what is there already ---
if [ "$(id -u)" != 0 ]; then
    mkdir ro; chmod 555 ro
    expect_eq "mkdir -p where it may not" "1 kriya mkdir: ro/x: permission denied" "$(said "$BIN" mkdir -p ro/x)"
    chmod 755 ro
fi
"$BIN" mkdir -m 700 there
expect_exit "mkdir -p -m on one that exists" 0 "$BIN" mkdir -p -m 755 there
expect_mode "...leaves its mode alone" 700 there
expect_exit "-m is for the last one"  0 sh -c "umask 027; '$BIN' mkdir -p -m 700 mp/a/b"
expect_mode "...the first"            750 mp
expect_mode "...the second"           750 mp/a
expect_mode "...and the last"         700 mp/a/b
# ⛔ The mode is made under umask 0, and the operand after it must have the caller's again.
expect_exit "-m and two operands"     0 sh -c "umask 027; '$BIN' mkdir -p -m 711 mq/a mr/b"
expect_mode "...the second one's parent" 750 mr
expect_mode "...and itself"           711 mr/b

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
