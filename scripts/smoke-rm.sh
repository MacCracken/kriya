#!/bin/sh
# smoke-rm.sh — behavioural test for `kriya rm`.
#
# Exhaustively verifies the load-bearing safety properties:
#   - ADR 0004 root refusal across every canonicalization escape
#     (`rm /`, `rm /.`, `rm /tmp/..`, `rm ////`, multi-op with `/`).
#   - No `--no-preserve-root` flag exists (rejected as unknown option).
#   - No env-var bypass (`KRIYA_ALLOW_ROOT_DELETE=1` still refused).
#   - ADR 0003 never-follow on symlinks (rm of symlink-to-dir removes
#     only the link; rm -r of a tree containing a symlink-to-dir
#     never descends into the target).
#
# Plus the standard surface: file/symlink rm, -f silences ENOENT, -r
# recursive, -d empty-only, -v verbose, -i invocation-wide non-tty
# refusal per ADR 0002, and the prompts themselves, through script(1).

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

expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    # ⛔ stdin FROM /dev/null, not inherited. Without this the three `-i on
    # pipe` assertions below tested whatever stdin the SUITE was launched
    # with: run from an interactive terminal, `-i` sees a tty, PROMPTS, and
    # hangs forever — the worst failure shape in CI, because it burns the
    # whole job timeout instead of failing. Verified by running this script
    # under a pty: it blocked until killed.
    "$@" </dev/null >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

expect_present() {
    if [ -e "$2" ] || [ -L "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' missing\n" "$1" "$2" >&2
    fi
}

expect_absent() {
    if [ ! -e "$2" ] && [ ! -L "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' should not exist\n" "$1" "$2" >&2
    fi
}

# The exit status of a command. ⛔ NOT `$(cmd; echo $?)`: under `set -e` that ends at a failing `cmd`,
# before the echo, so both sides of a comparison were empty and equal whatever the statuses were.
rc_of() { _r=0; "$@" >/dev/null 2>&1 || _r=$?; echo "$_r"; }

# ⛔ NO -r ON THE REAL `/`, ANYWHERE IN THIS SCRIPT. It runs on the developer's own machine, and the
# very fault it looks for would empty that. Without -r a broken guard can do no more than say "is a
# directory"; the -r spellings run on a `/` made for the purpose, further down. The script ends here
# if the plain ones are not refused.
for o in / /. //// /tmp/..; do
    for f in "" -f; do
        rc=0
        # shellcheck disable=SC2086
        out=$("$BIN" rm $f "$o" </dev/null 2>&1) || rc=$?
        case "$rc $out" in
            "2 kriya rm: refusing to operate on "*) PASS=$((PASS + 1)) ;;
            *) echo "FAIL rm $f $o is not refused: exit $rc: $out. Stopping: the root guard is broken" >&2; exit 1 ;;
        esac
    done
done

# --- ADR 0004 root refusal — every canonicalization route ---
expect_exit "rm /"                       2 "$BIN" rm /
expect_exit "rm /."                      2 "$BIN" rm /.
expect_exit "rm /tmp/.."                 2 "$BIN" rm /tmp/..
expect_exit "rm ////"                    2 "$BIN" rm ////
expect_exit "rm /../../../../"           2 "$BIN" rm /../../../../

# Relative canonicalization: a path whose `..` chain resolves to `/` must be
# refused exactly like a literal `/`.
#
# ⛔ THE DEPTH IS COMPUTED, NOT ASSUMED. This used to hardcode `../../` with a
# comment reasoning "$WORK is /tmp/tmp.XXXXXXXX so depth is 2". `mktemp -d`
# honours $TMPDIR, so on a host that sets it to anything but a top-level
# directory — /var/tmp/build, ~/tmp, a container's scratch mount — `../../`
# lands somewhere that is NOT `/`, kriya correctly declines for a different
# reason, and the assertion fails while claiming the root guard is broken.
# Counting the components makes the test say what it means on any host.
depth=$(printf '%s\n' "$PWD" | awk -F/ '{n=0; for (i=1; i<=NF; i++) if ($i != "") n++; print n}')
rel=""
d=0
while [ "$d" -lt "$depth" ]; do
    rel="../$rel"
    d=$((d + 1))
done
expect_exit "rm relative $rel resolves to /" 2 "$BIN" rm "$rel"

# Output message check.
out=$("$BIN" rm / 2>&1 || true)
expected="kriya rm: refusing to operate on '/'"
expect_eq "refusal message"              "$expected" "$out"

# No escape-hatch flag.
expect_exit "no --no-preserve-root"      2 "$BIN" rm --no-preserve-root /
expect_exit "no --preserve-root"         2 "$BIN" rm --preserve-root /

# No env-var bypass.
rc=0
KRIYA_ALLOW_ROOT_DELETE=1 "$BIN" rm / >/dev/null 2>&1 || rc=$?
expect_eq "no env bypass"                "2" "$rc"

# Multi-operand atomicity: if any operand is `/`, the whole invocation
# refuses and OTHER operands are not touched.
echo "data" > survivor
expect_exit "multi-op refuses all"       2 "$BIN" rm survivor /
expect_present "survivor untouched"      survivor

# --- ADR 0003 symlink never-follow ---
mkdir target_dir
echo "do-not-touch" > target_dir/important
ln -s target_dir symdir

# rm of the symlink: removes the link, NOT the contents.
expect_exit "rm symlink-to-dir"          0 "$BIN" rm symdir
expect_absent "symlink unlinked"         symdir
expect_present "target dir intact"       target_dir
expect_present "important file intact"   target_dir/important
content=$(cat target_dir/important)
expect_eq "important content"            "do-not-touch" "$content"

# rm -r of a directory CONTAINING a symlink-to-dir: never descends.
mkdir -p container
echo "still here" > target_dir/witness
ln -s ../target_dir container/symlink_in
expect_exit "rm -r preserves linkees"    0 "$BIN" rm -r container
expect_absent "container gone"           container
expect_present "target_dir still here"   target_dir
expect_present "witness preserved"       target_dir/witness
content=$(cat target_dir/witness)
expect_eq "witness content"              "still here" "$content"

# rm of a dangling symlink: removes the link.
ln -s nonexistent_target dangling
expect_exit "rm dangling symlink"        0 "$BIN" rm dangling
expect_absent "dangling unlinked"        dangling

# --- basic file removal ---
echo "x" > file1
expect_exit "rm file"                    0 "$BIN" rm file1
expect_absent "file gone"                file1

# Multi-operand.
echo a > a; echo b > b; echo c > c
expect_exit "rm a b c"                   0 "$BIN" rm a b c
expect_absent "a"                        a
expect_absent "b"                        b
expect_absent "c"                        c

# --- error paths ---
expect_exit "no operands"                2 "$BIN" rm
expect_exit "missing source"             1 "$BIN" rm gone
# -f silences missing (POSIX).
expect_exit "rm -f missing"              0 "$BIN" rm -f gone
# -f with no operands is exit 0 (POSIX: rm -f with no args is OK).
expect_exit "rm -f no operands"          0 "$BIN" rm -f

# -i on non-tty is invocation-wide usage error.
expect_exit "-i on pipe"                 2 "$BIN" rm -i file1

# Directory without -r or -d: EISDIR.
mkdir somedir
expect_exit "dir w/o -r"                 1 "$BIN" rm somedir
expect_present "somedir kept"            somedir

# -d on empty dir: success.
expect_exit "rm -d empty"                0 "$BIN" rm -d somedir
expect_absent "somedir removed"          somedir

# -d on non-empty dir: ENOTEMPTY.
mkdir notempty && touch notempty/inside
expect_exit "rm -d nonempty"             1 "$BIN" rm -d notempty
expect_present "notempty kept"           notempty

# --- recursive ---
mkdir -p tree/sub/deep
touch tree/a tree/sub/b tree/sub/deep/c
ln -s a tree/sub/innerlink
expect_exit "rm -r tree"                 0 "$BIN" rm -r tree
expect_absent "tree gone"                tree

# -R alias.
mkdir -p tree2/sub && touch tree2/sub/x
expect_exit "rm -R alias"                0 "$BIN" rm -R tree2
expect_absent "tree2 gone"               tree2

# --- partial failure: one good + one bad → exit 1, good still removed ---
echo p > present
expect_exit "partial failure"            1 "$BIN" rm present nonexistent
expect_absent "present removed"          present

# --- -v verbose ---
echo v > vfile
out=$("$BIN" rm -v vfile 2>&1)
expect_eq "verbose file"                 "removed 'vfile'" "$out"

mkdir -p vtree/sub
touch vtree/a vtree/sub/b
out=$("$BIN" rm -r -v vtree 2>&1 | sort)
echo "$out" | grep -q "^removed 'vtree/a'" && PASS=$((PASS + 1)) || { FAIL=$((FAIL + 1)); echo "FAIL verbose missing vtree/a" >&2; }
echo "$out" | grep -q "^removed 'vtree/sub/b'" && PASS=$((PASS + 1)) || { FAIL=$((FAIL + 1)); echo "FAIL verbose missing vtree/sub/b" >&2; }
echo "$out" | grep -q "^removed directory 'vtree/sub'" && PASS=$((PASS + 1)) || { FAIL=$((FAIL + 1)); echo "FAIL verbose missing vtree/sub dir" >&2; }
echo "$out" | grep -q "^removed directory 'vtree'" && PASS=$((PASS + 1)) || { FAIL=$((FAIL + 1)); echo "FAIL verbose missing vtree dir" >&2; }

# --- POSIX "." / ".." operand refusal (v1.1.11) -------------------------
# ⛔ `rm -r dir/sub/..` resolved to the PARENT and emptied it: measured on a
# parent/{keep.txt,sub/} tree, BOTH were deleted and rm then reported "no such
# file or directory" — an error for an operation that had already destroyed the
# wrong directory. POSIX requires the refusal; GNU refuses even under -f.
# The refusal is PER-OPERAND (exit 1, other operands still run), unlike the
# ADR-0004 protected-path check which is invocation-wide.
mkdir -p dot/d/sub dot/sub
echo KEEP > dot/keep.txt
echo DF   > dot/d/f
mkdir -p dot/... dot/a.. dot/..x

expect_exit "rm -r -f .        refused" 1 sh -c "cd dot && '$BIN' rm -r -f ."
expect_exit "rm -r -f ..       refused" 1 sh -c "cd dot && '$BIN' rm -r -f .."
expect_exit "rm -r -f sub/..   refused" 1 sh -c "cd dot && '$BIN' rm -r -f sub/.."
expect_exit "rm -r -f d/.      refused" 1 sh -c "cd dot && '$BIN' rm -r -f d/."
expect_exit "rm -r -f d/./     refused" 1 sh -c "cd dot && '$BIN' rm -r -f d/./"
# Nothing was touched by any of the above.
expect_present "keep.txt survives the refusals" dot/keep.txt
expect_present "d/f survives the refusals"      dot/d/f
expect_present "sub/ survives the refusals"     dot/sub
# ...and names that merely CONTAIN dots are still ordinary, removable names.
expect_exit "rm -r ... removes"  0 "$BIN" rm -r dot/...
expect_exit "rm -r a.. removes"  0 "$BIN" rm -r dot/a..
expect_exit "rm -r ..x removes"  0 "$BIN" rm -r dot/..x
expect_absent "... gone" dot/...
expect_absent "a.. gone" dot/a..
expect_absent "..x gone" dot/..x

# --- ADR 0010: a symlink operand with a trailing slash is refused -------
# ⛔ `rm -r link/` USED TO EMPTY THE TARGET AND THEN REPORT FAILURE. A trailing
# slash is POSIX-defined to resolve to the linked-to directory, so the walk
# descends and deletes everything, then fails to unlink `link` itself because
# `link/` is not a directory to unlinkat(AT_REMOVEDIR). GNU does the same. The
# user sees an error, sees the link still there, and reasonably concludes nothing
# happened — while the data is gone. ADR 0010 refuses instead.
mkdir -p adr10/real/sub
echo IMPORTANT > adr10/real/data.txt
echo MORE      > adr10/real/sub/x.txt
ln -s real adr10/link

expect_exit   "ADR 0010: link/ refused"        1 sh -c "cd adr10 && '$BIN' rm -r link/"
expect_present "ADR 0010: target file intact"   adr10/real/data.txt
expect_present "ADR 0010: nested file intact"   adr10/real/sub/x.txt
expect_present "ADR 0010: link itself intact"   adr10/link
# ⚠ -f must NOT bypass it. Same stance as ADR 0004's root refusal: an escape
# hatch on a destructive verb propagates by copy-paste.
expect_exit   "ADR 0010: -f does not bypass"   1 sh -c "cd adr10 && '$BIN' rm -r -f link/"
expect_present "ADR 0010: still intact under -f" adr10/real/data.txt

# Forms that must be UNAFFECTED.
expect_exit   "no slash: unlinks the link"     0 sh -c "cd adr10 && '$BIN' rm -r link"
expect_absent  "…link gone"                     adr10/link
expect_present "…target survives"               adr10/real/data.txt
# A REAL directory with a trailing slash is still removable.
expect_exit   "real dir with trailing slash"   0 "$BIN" rm -r adr10/real/
expect_absent  "…real dir removed"              adr10/real

# --- operands past 128: EVERY ONE is processed ------------------------------
# ⛔ THE WORST FAILURE THIS PROJECT CAN HAVE, and it shipped for eleven releases.
# The stdlib parser kept 128 positionals and DISCARDED the rest, returning
# success — so `kriya rm *` on 200 files deleted 128, left 72, and exited 0.
# 1.6.3 made it a refusal (exit 2); cyrius v6.6.5 made the table grow, and 1.6.11
# retired the refusal, so `rm *` on 200 files now does what GNU does.
# ⚠ The property asserted here survives both fixes: 200 operands must never
# silently become 128. A regression to the old cap leaves 72 files behind.
mkdir -p capdir
i=0
while [ "$i" -lt 200 ]; do : > "capdir/f$i"; i=$((i + 1)); done
rc=0
( cd capdir && "$BIN" rm ./* >/dev/null 2>&1 ) || rc=$?
expect_eq "200 operands: every one is deleted" "0" "$(find capdir -type f | wc -l)"
expect_eq "...and it is a success"             "0" "$rc"

# ⚠ Across SEVERAL doublings of the table (128 → 256 → 512 → 1024 → 2048), not
# just the first one — a grow step that copied the old array short would pass
# at 200 and lose files at the next boundary.
mkdir -p capbig
i=0
while [ "$i" -lt 1500 ]; do : > "capbig/h$i"; i=$((i + 1)); done
rc=0
err=$( cd capbig && "$BIN" rm ./* 2>&1 >/dev/null ) || rc=$?
expect_eq "1500 operands: every one is deleted" "0" "$(find capbig -type f | wc -l)"
expect_eq "...and it is a success"              "0" "$rc"
expect_eq "...with nothing on stderr"           ""  "$err"

# ⚠ AND EXACTLY 128 STILL WORKS — the old cap's own boundary.
mkdir -p capok
i=0
while [ "$i" -lt 128 ]; do : > "capok/g$i"; i=$((i + 1)); done
( cd capok && "$BIN" rm ./* ) 2>/dev/null
expect_eq "exactly 128 operands still deletes them" "0" "$(find capok -type f | wc -l)"

# --- architecture 003: the bulk-root gap is a DECISION, and these pin it ----
# ⚠ A note that decides "build nothing" still needs tests, or the next
# well-meaning patch adds an aggregate rule and nothing turns red. These assert
# the two halves of that decision: the per-operand check still fires on every
# spelling of the root, and the things the note deliberately does NOT catch stay
# uncaught — so a change of policy is visible as a test edit, not a silent drift.
mkdir -p a003
i=0
while [ "$i" -lt 6 ]; do mkdir -p "a003/d$i"; : > "a003/d$i/f"; i=$((i + 1)); done
: > a003/.hidden

# ⛔ NOT CAUGHT, ON PURPOSE. The aggregate is unguarded; architecture 003's Hard
# rule 1 says adding a rule here needs a successor note.
# shellcheck disable=SC2086
expect_exit "a full glob expansion is NOT refused" 0 "$BIN" rm -rf a003/d0 a003/d1 a003/d2 a003/d3 a003/d4 a003/d5
expect_eq "...and it really removed them" "0" "$(find a003 -mindepth 1 -type d | wc -l)"

# ⭐ THE REFUSAL WOULD TEACH A WORSE COMMAND, and this is the measurement that
# decided it: `find -exec` enumerates the dotfiles a glob never matches.
mkdir -p a003b/x; : > a003b/x/f; : > a003b/.dot
"$BIN" rm -rf a003b/* 2>/dev/null
expect_eq "a glob leaves the dotfiles behind"  "1" "$(ls -A a003b | wc -l)"
mkdir -p a003c/x; : > a003c/x/f; : > a003c/.dot
find a003c -mindepth 1 -maxdepth 1 -exec "$BIN" rm -rf {} ';' 2>/dev/null
expect_eq "find -exec takes it to zero"        "0" "$(ls -A a003c | wc -l)"

# ⛔ HARD RULE 2: a table entry must never be added for a path that can be
# absent, because it turns `rm -f` on a nonexistent path from a POSIX no-op into
# a usage error. This assertion is what would go red.
expect_exit "rm -f on an absent top-level path is a no-op" 0 "$BIN" rm -f /absent-toplevel-xyz-003
expect_eq "...and GNU agrees" "0" "$(rc_of rm -f /absent-toplevel-xyz-003)"
# ⚠ While the ONE entry that is in the table still refuses, under -f and all.
expect_exit "...while / itself still refuses under -f" 2 "$BIN" rm -f /

# ⛔ HARD RULE 1's other half: the per-operand check is the whole policy, so it
# must still fire on every spelling — including from a cwd that IS the root
# reached through a symlink, which `getcwd` resolves.
expect_exit "the root is refused as a bare operand"  2 "$BIN" rm -f /
expect_exit "...and through a .. chain"              2 "$BIN" rm -f /tmp/..
expect_exit "...and with redundant slashes"          2 "$BIN" rm -f ////

# --- `/` under another name (1.9.5) ------------------------------------------
# ⛔ THE CHECK COMPARED TEXT ONLY, and `/` can be mounted a second time: `rm -rf /mnt` then emptied
# it. Here `/` is a directory of this test, inside a chroot in a namespace of its own.
cp "$BIN" ./kriya
if unshare -Urm ./kriya rm -f 2>/dev/null; then
    root_case() {   # root_case <label> <expected rc> <operand>
        rm -rf fakeroot; mkdir -p fakeroot/mnt fakeroot/a/b fakeroot/a/c fakeroot/tmp
        : > fakeroot/precious; : > fakeroot/a/c/f; cp "$BIN" fakeroot/kriya
        rc=0
        unshare -Urm sh -c 'mount --bind "$1" "$1/mnt" && mount --bind "$1" "$1/a/b" || exit 99
            exec chroot "$1" /kriya rm -rf "$2"' sh "$WORK/fakeroot" "$3" </dev/null >/dev/null 2>&1 || rc=$?
        expect_eq "$1: exit status" "$2" "$rc"
        expect_present "$1: / is untouched" fakeroot/precious
    }
    for o in / /. //// /tmp/.. /../../ .; do root_case "rm -rf $o" 2 "$o"; done
    root_case "/ mounted on the operand"     2 /mnt
    root_case "...with a trailing slash"     2 /mnt/
    # ⚠ Below the operand it can only be met on the way: that directory is refused, the rest goes.
    root_case "/ mounted below the operand"  1 /a
    expect_absent "...and the rest of the operand is gone" fakeroot/a/c
else
    echo "SKIP rm -r of a / made here: no user namespaces, or nothing runs from here" >&2
fi
expect_exit "/ through /proc/self/root/"     2 "$BIN" rm /proc/self/root/

# --- the last of -f and -i wins, whole (1.9.5) --------------------------------
# ⛔ `-f` BEAT `-i` WHEREVER IT STOOD, so `rm -f -i x` deleted without a word. Off a terminal, `-i`
# is a usage error (ADR 0002), and that is how it shows here.
: > keep1
expect_exit "rm -f -i asks: refused off a terminal"  2 "$BIN" rm -f -i keep1
expect_exit "rm -fi too"                             2 "$BIN" rm -fi keep1
expect_exit "...and with no operand -i leaves an error" 2 "$BIN" rm -f -i
expect_present "...and nothing went"                 keep1
expect_exit "rm -i -f does not ask"                  0 "$BIN" rm -i -f keep1
expect_absent "...and removes"                       keep1

# `<exit status> <all it wrote>` of one command.
said() { _rc=0; _said=$("$@" 2>&1) || _rc=$?; printf "%s %s\n" "$_rc" "$_said"; }

# --- -f and what does not exist (1.9.5) ----------------------------------------
# A path through a regular file names nothing either, and the refusal of `..` is for what is there.
: > plain
for o in plain/x plain/ plain/.. nope/.. nope/. nope/x ''; do
    expect_eq "rm -rf '$o' is a silent success" "0 " "$(said "$BIN" rm -rf "$o")"
done
expect_exit "...and an error without -f" 1 "$BIN" rm plain/x
expect_present "...and the file is still there" plain
expect_exit "a loop of symlinks is still an error" 1 sh -c "ln -s l1 l1; '$BIN' rm -f l1/x"

# --- a directory it cannot read (1.9.5) ----------------------------------------
# Removing an EMPTY directory takes no permission on it, and one of these kept the whole tree.
if [ "$(id -u)" != 0 ]; then
    for m in 000 100 300; do
        mkdir -p "un/$m" "un$m"; chmod "$m" "un/$m" "un$m"
        expect_eq "an empty $m directory goes" "0 removed directory 'un$m'" "$(said "$BIN" rm -rv "un$m")"
        expect_absent "...and is gone" "un$m"
    done
    expect_exit "a tree holding three of them goes" 0 "$BIN" rm -r un
    expect_absent "...all of it" un
    mkdir -p un2/x; : > un2/x/f; chmod 300 un2/x
    expect_eq "a full one says why it stays" "1 kriya rm: un2/x: permission denied" "$(said "$BIN" rm -rf un2)"
    chmod 700 un2/x; expect_present "...and nothing in it went" un2/x/f
fi

# --- what it may not remove -------------------------------------------------------
# -f is silent about what does not exist and about nothing else, and one failure anywhere is exit 1.
if [ "$(id -u)" != 0 ]; then
    mkdir -p ro tr/s; : > ro/f; : > tr/s/f; : > tr/g; chmod 555 ro tr/s
    for f in "" -f; do
        # shellcheck disable=SC2086
        expect_eq "rm $f in a directory it may not write to" "1 kriya rm: ro/f: permission denied" \
            "$(said "$BIN" rm $f ro/f)"
    done
    expect_present "...the file stays"            ro/f
    expect_eq "...and the same below an operand"  "1 kriya rm: tr/s/f: permission denied" "$(said "$BIN" rm -rf tr)"
    expect_present "...it stays"                  tr/s/f
    expect_absent "...and its neighbour goes"     tr/g
    mkdir -p full; : > full/f; chmod 000 full
    expect_eq "a full directory it cannot open"   "1 kriya rm: full: permission denied" "$(said "$BIN" rm -rf full)"
    chmod 755 ro tr/s full
    expect_present "...stays"                     full/f
fi
: > last
expect_exit "the first operand fails, the last does not" 1 "$BIN" rm missing last
expect_absent "...and the last is removed"        last
mkdir tgt; echo K > tgt/f; ln -s tgt lnk
expect_exit "rm -rf link// is refused"            1 "$BIN" rm -rf lnk//
expect_present "...and the target keeps its file" tgt/f
expect_present "...as does the link its name"     lnk

# --- a working directory with no name, or one past PATH_MAX (1.9.5) -------------
# Refused as if they were `/` until then.
mkdir gone_cwd
expect_eq "rm -f in a deleted directory" "0 " "$(cd gone_cwd && rmdir ../gone_cwd && said "$BIN" rm -f x ../x)"
if command -v python3 >/dev/null 2>&1; then
    expect_eq "rm in a directory past PATH_MAX" "0 0 []" "$(python3 -I - "$BIN" <<'PY'
import os, subprocess, sys
for i in range(24):
    os.mkdir("d" * 200); os.chdir("d" * 200)
open("a", "w").close(); os.makedirs("t/u"); open("b", "w").close()
r = [subprocess.run([sys.argv[1], "rm", *a], stderr=subprocess.DEVNULL).returncode for a in (["a", "./t/../b"], ["-r", "t"])]
print(*r, os.listdir("."))
PY
)"
fi

# --- names that would write to the terminal (1.9.5) -----------------------------
esc=$(printf 'e\033[2Jx')
: > "$esc"
expect_eq "rm -v quotes the name" "removed 'e'\$'\\033''[2Jx'" "$("$BIN" rm -v "$esc")"
mkdir "$esc"; ln -s "$esc" "l$esc"
expect_eq "...and so do the refusals" "0" "$("$BIN" rm -r "$esc/." "l$esc/" 2>&1 | grep -c "$(printf '\033')" || true)"
rm -rf "$esc" "l$esc"

# ⛔ In a deep tree those names are long, and quoting them byte by byte made -v 10 times slower than GNU's.
seg=$(printf '%020d' 0); deep=dv; i=0
while [ "$i" -lt 2500 ]; do deep="$deep/$seg"; i=$((i + 1)); done
"$BIN" mkdir -p "$deep"
expect_exit "rm -rv of 2,500 levels, in a second of processor time" 0 sh -c "ulimit -t 1; exec '$BIN' rm -rv dv"
expect_absent "...and they are gone" dv
rm -rf dv

expect_exit "-R has no empty long name" 2 "$BIN" rm --=x plain

# --- the prompts, on a terminal --------------------------------------------------
# ask_case <label> <setup> <answers, printf style> <rm's arguments> <rc> <what is left> <questions>
# The questions, without `kriya rm: `, each followed by `?`. ⚠ With a time limit: script(1) passes the end
# of the answers on once, so a question too many would wait for ever.
ask_case() {
    chmod -R u+rwx ask 2>/dev/null || true; rm -rf ask; mkdir ask
    ( cd ask && eval "$2" )
    _out=$(cd ask && printf "$3" | timeout 20 script -qec "'$BIN' rm $4; echo RC=\$?" /dev/null 2>&1 | tr -d '\r' || true)
    _q=$(printf '%s\n' "$_out" | grep -o 'kriya rm: [^?]*?' | sed 's/^kriya rm: //' | tr -d '\n' || true)
    expect_eq "$1: exit status" "RC=$5" "$(printf '%s\n' "$_out" | grep -o 'RC=[0-9]*' | tail -1)"
    chmod -R u+rwx ask 2>/dev/null || true
    expect_eq "$1: what is left" "$6" "$(cd ask && find . -mindepth 1 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')"
    expect_eq "$1: the questions" "$7" "$_q"
}
if command -v script >/dev/null 2>&1; then
    ask_case "-f -i asks" ': > a' 'n\n' '-f -i a' 0 "./a" "remove regular empty file 'a'?"
    ask_case "-i -f does not" ': > a' 'n\n' '-i -f a' 0 "" ""
    ask_case "Y is yes" ': > a' 'Y\n' '-i a' 0 "" "remove regular empty file 'a'?"
    ask_case "no answer at all is no" ': > a' '' '-i a' 0 "./a" "remove regular empty file 'a'?"
    ask_case "...nor is an empty line yes" ': > a' '\n' '-i a' 0 "./a" "remove regular empty file 'a'?"
    ask_case "...or an answer that has a y in it" ': > a' 'any\n' '-i a' 0 "./a" "remove regular empty file 'a'?"
    ask_case "no at the directory leaves it whole" 'mkdir d; : > d/a' 'n\n' '-ri d' 0 "./d ./d/a" \
        "descend into directory 'd'?"
    ask_case "...and so does no answer" 'mkdir d; : > d/a' '' '-ri d' 0 "./d ./d/a" "descend into directory 'd'?"
    ask_case "-di: no" 'mkdir d' 'n\n' '-di d' 0 "./d" "remove directory 'd'?"
    ask_case "-f -i reports what is missing" ':' '' '-f -i a' 1 "" ""

    # ⛔ THE REST OF A LONG ANSWER ANSWERED THE NEXT QUESTION: `no, not yet` was read 8 bytes at a
    # time, and `yet` begins with a y.
    ask_case "a long no is one answer" 'echo 1 > a; echo 2 > b' 'no, not yet\nn\n' '-i a b' 0 "./a ./b" \
        "remove regular file 'a'?remove regular file 'b'?"

    # ⛔ A DIRECTORY IS ASKED ABOUT TWICE, as POSIX says: before going into it and before removing it.
    ask_case "-ri: the directory itself is asked about" 'mkdir d; echo 1 > d/a' 'y\ny\nn\n' '-ri d' 0 "./d" \
        "descend into directory 'd'?remove regular file 'd/a'?remove directory 'd'?"
    ask_case "-ri: yes to all" 'mkdir d; ln -s x d/a' 'y\ny\ny\n' '-ri d' 0 "" \
        "descend into directory 'd'?remove symbolic link 'd/a'?remove directory 'd'?"
    ask_case "-ri: an empty directory is asked about once" 'mkdir d; mkfifo f' 'y\ny\n' '-ri d f' 0 "" \
        "remove directory 'd'?remove fifo 'f'?"
    ask_case "-ri: a kept file is no error" 'mkdir d; echo 1 > d/a' 'y\nn\nn\n' '-ri d' 0 "./d ./d/a" \
        "descend into directory 'd'?remove regular file 'd/a'?remove directory 'd'?"
    # The directories above one that was declined stay, and there is nothing to ask about them.
    ask_case "-ri: a declined directory keeps its parents" 'mkdir -p d/e/f' 'y\ny\nn\n' '-ri d' 0 "./d ./d/e ./d/e/f" \
        "descend into directory 'd'?descend into directory 'd/e'?remove directory 'd/e/f'?"
    ask_case "-di: nothing to ask about a full one" 'mkdir d e; : > e/f' 'y\n' '-di d e' 1 "./e ./e/f" \
        "remove directory 'd'?"

    if [ "$(id -u)" != 0 ]; then
        # ⛔ POSIX step 3: without -f, on a terminal, what the user may not write to is asked about.
        ask_case "a write-protected file is asked about" 'echo 1 > a; chmod 444 a; echo 2 > b; ln -s a l' 'n\n' \
            'a b l' 0 "./a" "remove write-protected regular file 'a'?"
        ask_case "...and not under -f" 'echo 1 > a; chmod 444 a' '' '-f a' 0 "" ""
        ask_case "...in a tree" 'mkdir d; echo 1 > d/a; chmod 444 d/a' 'y\n' '-r d' 0 "" \
            "remove write-protected regular file 'd/a'?"
        ask_case "...and a directory" 'mkdir d; chmod 555 d' 'n\n' '-r d' 0 "./d" \
            "remove write-protected directory 'd'?"
        # A directory that cannot be read: nobody knows what a yes would remove. -d asks in so many words,
        # without it there is no question and no removal, and with nothing to ask rm just tries.
        for m in 300 000; do
            for f in "" 'mkdir d/full;'; do
                ask_case "-ri: one it cannot read, $m $f" "mkdir d; $f chmod $m d" 'y\n' '-ri d' 1 "./d${f:+ ./d/full}" ""
            done
        done
        ask_case "...by -d: no" 'mkdir d; chmod 300 d' 'n\n' '-di d' 0 "./d" \
            "attempt removal of inaccessible directory 'd'?"
        ask_case "...by -d: yes" 'mkdir d; chmod 300 d' 'y\n' '-di d' 0 "" \
            "attempt removal of inaccessible directory 'd'?"
        ask_case "...by -r -d, below the operand" 'mkdir -p d/e; chmod 300 d/e' 'y\ny\ny\n' '-rdi d' 0 "" \
            "descend into directory 'd'?attempt removal of inaccessible directory 'd/e'?remove directory 'd'?"
        ask_case "...without -i, one it may write to" 'mkdir d; chmod 300 d' '' '-r d' 0 "" ""
        ask_case "...and one it may not" 'mkdir d; chmod 000 d' 'y\n' '-r d' 1 "./d" ""
    fi

    # ⛔ A DIRECTORY SWAPPED FOR A SYMLINK AFTER IT WAS LOOKED AT IS NOT GONE INTO: what the link names is
    # outside the operand. The question holds rm between the look and the open, so this needs no luck.
    # swap_case <operand> <what is swapped> <the answers before that question, printf style>
    swap_case() {
        rm -rf sw; mkdir -p sw/safe sw/p/d; : > sw/safe/keep; : > sw/p/d/f
        # shellcheck disable=SC2016
        ( cd sw && {
            printf "$3"; _i=0
            until grep -q "descend into directory '$2'" log 2>/dev/null || [ "$_i" -ge 200 ]; do
                sleep 0.05; _i=$((_i + 1))
            done
            mv "$2" away; ln -s "$PWD/safe" "$2"
            printf 'y\ny\ny\ny\n'
        } | timeout 20 script -qefc "'$BIN' rm -ri $1; echo RC=\$?" log >/dev/null 2>&1 ) || true
        expect_eq "$2 swapped for a symlink: rm fails" "RC=1" "$(grep -o 'RC=[0-9]*' sw/log | tail -1)"
        expect_eq "...and says why" "1" "$(grep -c "kriya rm: $2: not a directory" sw/log || true)"
        expect_present "...and what the symlink names is whole" sw/safe/keep
        expect_present "...so the swap took place" sw/away/
    }
    swap_case p p ''
    swap_case p p/d 'y\n'
else
    echo "SKIP the prompts: no script(1) for a terminal" >&2
fi

# --- several slashes at an operand's end (1.9.5): the names are GNU's, with one ---------------
mkdir -p sl/d; : > sl/d/f
expect_eq "rm -rv sl//" "removed 'sl/d/f' removed directory 'sl/d' removed directory 'sl/' " \
    "$("$BIN" rm -rv sl// | tr '\n' ' ')"
expect_eq "rm nope//" "kriya rm: nope/: no such file or directory" "$("$BIN" rm nope// 2>&1 || true)"

# --- mv's own name on a source it cannot remove (1.9.5) ----------------------------
# Across file systems `mv` copies and then removes with rm's walk, which signed its errors `kriya rm`.
if [ "$(id -u)" != 0 ] && [ -w /dev/shm ] && [ "$(stat -c %d /dev/shm)" != "$(stat -c %d .)" ]; then
    shm=$(mktemp -d /dev/shm/kriya-rm.XXXXXX)
    mkdir -p mvs/d; : > mvs/d/f; chmod 555 mvs/d
    out=$("$BIN" mv mvs "$shm/new" 2>&1) || true
    expect_eq "mv signs its own error" "kriya mv: mvs/d/f: permission denied" "$out"
    expect_present "...and keeps the copy" "$shm/new/d/f"
    chmod -R u+rwx mvs "$shm"; rm -rf mvs "$shm"
fi

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
