#!/bin/sh
# smoke-ln.sh — behavioural test for `kriya ln`.
#
# Covers symbolic + hard link creation, -f overwrite, -n no-dereference
# (the ln -s -f -n deploy-retarget idiom in ADR 0003), -P hard-link
# the symlink itself, multi-into-dir, and the verbose form.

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

# The exit status of a command. ⛔ NOT `$(cmd; echo $?)`: under `set -e` that ends at a failing `cmd`,
# before the echo, so both sides of a comparison were empty and equal whatever the statuses were.
rc_of() { _r=0; "$@" >/dev/null 2>&1 || _r=$?; echo "$_r"; }

expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

expect_symlink() {
    if [ -L "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' is not a symlink\n" "$1" "$2" >&2
    fi
}

expect_target() {
    actual=$(readlink "$2")
    expect_eq "$1" "$3" "$actual"
}

# --- symbolic links ---
echo "src content" > src.txt

expect_exit "ln -s create"           0 "$BIN" ln -s src.txt link1
expect_symlink "link1 is a symlink"  link1
expect_target "link1 -> src.txt"     link1 src.txt

# Existing dest without -f — error.
expect_exit "ln -s clobber w/o -f"   1 "$BIN" ln -s src.txt link1

# Existing dest with -f — overwrites.
expect_exit "ln -s -f overwrite"     0 "$BIN" ln -s -f src.txt link1
expect_symlink "link1 still symlink" link1

# --- single-arg form (link name = basename of target) ---
mkdir other && echo "data" > other/payload
expect_exit "ln -s single-arg"       0 "$BIN" ln -s other/payload
expect_symlink "payload created"     payload
expect_target "payload -> other/payload"  payload other/payload

# --- hard links ---
expect_exit "ln (hard)"              0 "$BIN" ln src.txt hardlink1
src_inode=$(stat -c %i src.txt)
hard_inode=$(stat -c %i hardlink1)
expect_eq "hard inode matches src"   "$src_inode" "$hard_inode"

# Hard link to a symlink without -P: follows the symlink — hardlink
# points at src.txt's inode, NOT link1's symlink inode.
expect_exit "ln (hard, follow)"      0 "$BIN" ln link1 hardThroughLink
through_inode=$(stat -c %i hardThroughLink)
expect_eq "follow: same inode as src"  "$src_inode" "$through_inode"

# Hard link to a symlink WITH -P: link the symlink itself.
link1_inode=$(stat -c %i link1)
expect_exit "ln -P (no follow)"      0 "$BIN" ln -P link1 hardOfLink
of_link_inode=$(stat -c %i hardOfLink)
expect_eq "-P: hardlink to symlink"  "$link1_inode" "$of_link_inode"

# --- ADR 0003 deploy-retarget idiom: ln -s -f -n NEW LINK ---
mkdir current.v1 current.v2
expect_exit "first deploy"           0 "$BIN" ln -s current.v1 current
expect_target "current -> v1"        current current.v1

# Without -n, ln -s -f NEW LINK would create current/current.v2 inside
# the symlinked dir. With -n, it replaces the symlink.
expect_exit "retarget with -n"       0 "$BIN" ln -s -f -n current.v2 current
expect_target "current -> v2"        current current.v2
expect_symlink "current still link"  current
# current.v1 must still exist (we didn't traverse into it).
if [ -d current.v1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL current.v1 vanished" >&2; fi

# --- multi-source-into-dir ---
mkdir bindir
echo a > a.bin && echo b > b.bin
expect_exit "ln -s a b bindir/"      0 "$BIN" ln -s ../a.bin ../b.bin bindir/
expect_symlink "bindir/a.bin"        bindir/a.bin
expect_symlink "bindir/b.bin"        bindir/b.bin

# Multi-source with non-directory final arg — usage error.
expect_exit "multi non-dir final"    2 "$BIN" ln -s ../a.bin ../b.bin notadir

# --- errors ---
expect_exit "no operands"            2 "$BIN" ln

# Hard link to a non-existent target without -s: ENOENT (kernel-level).
expect_exit "hard to missing"        1 "$BIN" ln nope deadhard

# Symbolic link to a non-existent target is FINE (POSIX) — the target
# is just text.
expect_exit "symlink to missing"     0 "$BIN" ln -s nope dangling
expect_symlink "dangling exists"     dangling

# --- verbose ---
out=$("$BIN" ln -s -v src.txt vlink 2>&1)
expected="kriya ln: 'vlink' -> 'src.txt'"
expect_eq "verbose -s output" "$expected" "$out"

# --- -f must not destroy the destination on failure (v1.1.11) -----------
# ⛔ `-f` used to unlink the destination and THEN attempt the link, so any
# failure afterwards left nothing behind. Measured: `ln -f /nonexistent-src
# keep.txt` reported "no such file or directory" and DELETED keep.txt. Now the
# link is made under a temp name in the same directory and renamed over the
# target, so the destination is only replaced once a replacement exists.
#
# ⚠ The obvious shortcut — unlink only on EEXIST, since that "proves" the source
# is linkable — is NOT enough: the kernel reports EEXIST before EXDEV, so a
# cross-device link onto an existing path still answered 17 and still deleted.
mkdir -p ffail
echo IMPORTANT > ffail/keep.txt
echo SRC       > ffail/src.txt

expect_exit "ln -f missing src fails"    1 "$BIN" ln -f /nonexistent-src ffail/keep.txt
expect_eq   "destination survives"       "IMPORTANT" "$(cat ffail/keep.txt)"
expect_exit "ln -f valid src replaces"   0 "$BIN" ln -f ffail/src.txt ffail/keep.txt
expect_eq   "destination replaced"       "SRC" "$(cat ffail/keep.txt)"
# No temp file is left behind on either path.
expect_eq   "no stray temp files"        "0" "$(ls -A ffail | grep -c 'kriya-ln-tmp')"

# =====================================================================
# -r / --relative, -T / --no-target-directory, -t / --target-directory
# =====================================================================

# ⭐ EVERY `-r` CASE IS DIFFERENTIAL AGAINST GNU, because the rule is not
# guessable: `-r` does NOT count `..` on the strings you typed. It canonicalises
# BOTH operands — the target and the link's directory — and only then computes
# the relative form. Asserting a hand-written expected string would be asserting
# whatever the author assumed.
same_rel() {   # same_rel <name> <target> <link-basename> [subdir]
    name=$1; tgt=$2; lnk=$3; sub=$4
    rm -rf rel; mkdir -p rel/k rel/g
    [ -n "$sub" ] && mkdir -p "rel/k/$sub" "rel/g/$sub"
    ( cd rel/k && mkdir -p a/b real/sub ldir && echo t > a/b/target && echo o > other.txt \
        && echo x > real/sub/f && ln -s real slink && ln -s ldir lslink \
        && ln -s real/sub/f finalsym && ln -s /nowhere dangling
      "$BIN" ln -sr "$tgt" "${sub:+$sub/}$lnk" 2>/dev/null || true )
    ( cd rel/g && mkdir -p a/b real/sub ldir && echo t > a/b/target && echo o > other.txt \
        && echo x > real/sub/f && ln -s real slink && ln -s ldir lslink \
        && ln -s real/sub/f finalsym && ln -s /nowhere dangling
      ln -sr "$tgt" "${sub:+$sub/}$lnk" 2>/dev/null || true )
    expect_eq "$name" "$(readlink "rel/g/${sub:+$sub/}$lnk" 2>/dev/null)" \
                      "$(readlink "rel/k/${sub:+$sub/}$lnk" 2>/dev/null)"
}
same_rel "-r same directory"           a/b/target l
same_rel "-r plain name"               other.txt  l
same_rel "-r into a subdirectory"      a/b/target l  c/d
same_rel "-r from deeper up"           other.txt  l  a/b
# ⛔ THE CASES THAT DECIDE THE ALGORITHM. A symlinked directory in the TARGET's
# path, the target being a symlink ITSELF, and a DANGLING target — all three
# resolve, and a textual implementation gets all three wrong.
same_rel "-r through a symlinked dir"  slink/sub/f l
same_rel "-r target IS a symlink"      finalsym    l
same_rel "-r dangling target"          dangling    l
same_rel "-r link inside a symlinked dir" real/sub/f l lslink
# ⚠ A target that does not exist at all still produces a link — GNU exits 0.
same_rel "-r nonexistent target"       nonexistent l

# An ABSOLUTE target comes back relative.
rm -rf abs; mkdir -p abs/k abs/g
echo o > abs/k/t; echo o > abs/g/t
( cd abs/k && "$BIN" ln -sr "$PWD/t" l )
( cd abs/g && ln -sr "$PWD/t" l )
expect_eq "-r absolute target becomes relative" "$(readlink abs/g/l)" "$(readlink abs/k/l)"
expect_eq "...and it really is relative"        "t" "$(readlink abs/k/l)"

# ⚠ `-r` has nothing to say about a hard link, and GNU refuses rather than
# ignoring the flag. ⛔ kriya exits 2 where GNU exits 1 — the ADR-0008 usage-error
# convention this file already asserts for the multi-source error below.
rm -rf rr; mkdir rr; echo x > rr/t
expect_exit "-r without -s is refused"      2 "$BIN" ln -r rr/t rr/h
expect_eq "...with GNU's wording"           "1" \
          "$("$BIN" ln -r rr/t rr/h2 2>&1 | grep -c 'cannot do --relative without --symbolic')"
expect_eq "...and no link was made"         "no" "$([ -e rr/h ] && echo yes || echo no)"

# --- -T: the destination is a NAME, never a directory to descend into -------
# ⛔ `-T` IS NOT `-n`. `-n` asks "is the destination a symlink TO a directory";
# `-T` refuses to descend into a REAL directory too. The pair below is the whole
# difference, and it is the reason the two cannot share an implementation.
rm -rf tt; mkdir -p tt/dd; echo o > tt/other
expect_exit "no -T descends into a real dir" 0 "$BIN" ln -s ../other tt/dd
expect_eq "...creating a link inside it"     "other" "$(ls tt/dd)"
rm -rf tt; mkdir -p tt/dd; echo o > tt/other
expect_exit "-T refuses to descend"          1 "$BIN" ln -sT ../other tt/dd
expect_eq "...leaving the directory alone"   "yes" "$([ -d tt/dd ] && echo yes || echo no)"
expect_eq "...and matching GNU's exit"       "$(rc_of ln -sT ../other tt/dd)" \
                                             "$(rc_of "$BIN" ln -sT ../other tt/dd)"
# With -f a symlink-to-directory IS replaced, which is the deploy-retarget idiom.
rm -rf tt; mkdir -p tt/e; echo o > tt/other
( cd tt && ln -s e sdd && "$BIN" ln -sfT other sdd )
expect_eq "-sfT replaces a symlink-to-dir"   "other" "$(readlink tt/sdd)"
expect_eq "...and it is still a symlink"     "symbolic link" "$(stat -c %F tt/sdd)"

# --- -t DIR: every operand is a source --------------------------------------
# ⭐ The flag exists so a command built from a variable that might expand to one
# name — or to none — cannot silently reinterpret the last one as a destination.
rm -rf td; mkdir -p td/dir; echo a > td/a; echo b > td/b
expect_exit "-t links every operand"         0 "$BIN" ln -s -t td/dir ../a ../b
expect_eq "...into the target directory"     "a b" "$(ls td/dir | tr '\n' ' ' | sed 's/ $//')"
rm -rf td2; mkdir -p td2/dir; echo a > td2/a
expect_exit "--target-directory= long form"  0 "$BIN" ln -s --target-directory=td2/dir ../a
expect_eq "...also works"                    "a" "$(ls td2/dir)"
# ⚠ ONE operand only — the shape that is ambiguous without `-t` and is not with it.
rm -rf td3; mkdir -p td3/dir; echo a > td3/a
expect_exit "-t with a single source"        0 "$BIN" ln -s -t td3/dir ../a
expect_eq "...still links into the dir"      "a" "$(ls td3/dir)"

# Error shapes, matching GNU's wording.
rm -rf te; mkdir te; echo x > te/f
expect_exit "-t on a missing directory"      1 "$BIN" ln -s -t te/nodir te/f
expect_exit "-t on a non-directory"          1 "$BIN" ln -s -t te/f te/f
expect_eq "...with GNU's wording"            "1" \
          "$("$BIN" ln -s -t te/f te/f 2>&1 | grep -c "is not a directory")"
# ⛔ -n SAYS THAT A SYMLINK IS NO DIRECTORY, AND -t DID NOT HEAR IT (1.9.5): the link was made in there.
mkdir te/d; ln -s d te/l
expect_exit "-n -t on a symlink to a directory" 1 "$BIN" ln -s -n -t te/l te/f
expect_eq "...makes nothing in it"           "" "$(ls te/d)"
expect_exit "...a slash after it asks for the directory" 0 "$BIN" ln -s -n -t te/l/ te/f
expect_exit "...and so does the lack of -n"  0 "$BIN" ln -s -f -t te/l te/f
expect_exit "-n -t on a real directory"      0 "$BIN" ln -s -f -n -t te/d te/f
expect_exit "-t and -T together are refused" 2 "$BIN" ln -s -t te -T te/f
expect_eq "...with GNU's wording"            "1" \
          "$("$BIN" ln -s -t te -T te/f 2>&1 | grep -c 'cannot combine --target-directory and --no-target-directory')"

# =====================================================================
# What an adversarial review pass found in the first cut of these flags
# =====================================================================

# ⛔ `-T` MEANS "THE DESTINATION IS A NAME", which only makes sense for a PAIR.
# It was checked in the two-or-more arm alone, so `ln -sT f` fell into the
# ONE-operand form and tried to link `f` to itself.
rm -rf ta; mkdir ta; echo x > ta/f
expect_exit "-T with one operand is refused"   2 "$BIN" ln -sT ta/f
expect_eq "...with GNU's wording"              "1" \
          "$("$BIN" ln -sT ta/f 2>&1 | grep -c "missing operand (LINK_NAME)")"
expect_eq "...and creates nothing"             "f" "$(ls ta)"
expect_exit "-T with three operands is refused" 2 "$BIN" ln -sT ta/f ta/f ta
expect_eq "...by name" "kriya ln: error: extra operand 'ta'" "$("$BIN" ln -sT ta/f ta/f ta 2>&1 | head -1)"
expect_eq "...with GNU's wording"              "1" \
          "$("$BIN" ln -sT ta/f ta/f ta 2>&1 | grep -c "extra operand")"

# ⛔ A REPEATED `-t` IS FATAL, not last-one-wins. The flag table keeps only the
# last value, so taking it would silently link into a directory the user also
# named something else for.
rm -rf tb; mkdir -p tb/one tb/two; echo x > tb/f
expect_exit "-t twice is refused"              2 "$BIN" ln -s -t tb/one -t tb/two tb/f
expect_eq "...with GNU's wording"              "1" \
          "$("$BIN" ln -s -t tb/one -t tb/two tb/f 2>&1 | grep -c 'multiple target directories specified')"
# ⚠ `ls DIR1 DIR2` prints HEADERS, so an empty pair is not the empty string —
# count the entries instead.
expect_eq "...and neither directory was used"  "0" \
          "$(find tb/one tb/two -mindepth 1 | wc -l | tr -d ' ')"

# ⛔ A TRAILING SLASH ON A SOURCE OPERAND. `path_basename_ptr` is a pointer-only
# fast path whose own header says "caller must trim trailing slashes", and
# `cmd_ln` handed it raw operand text — so `ln -s f/ dir/` failed with
# `dir/f/: no such file or directory` where GNU creates `dir/f`.
# ⚠ PRE-EXISTING in the multi-into-directory arm, which is why both forms are
# asserted here and not just the new one.
rm -rf tc; mkdir -p tc/dir; echo x > tc/f
expect_exit "-t with a trailing-slash source"  0 "$BIN" ln -s -t tc/dir ../f/
expect_eq "...creates the trimmed name"        "f" "$(ls tc/dir)"
rm -rf td4; mkdir -p td4/dir; echo x > td4/f
expect_exit "multi-into-dir, trailing slash"   0 sh -c "cd '$WORK/td4' && '$BIN' ln -s f/ dir/"
expect_eq "...also creates the trimmed name"   "f" "$(ls td4/dir)"

# ⚠ `/` HAS NO BASENAME, and `path_join(dir, "/")` yields `/` — so the first cut
# tried to create a link at the filesystem ROOT and reported `/: file exists`.
rm -rf te2; mkdir -p te2/dir
expect_exit "a / source operand is refused"    1 "$BIN" ln -s -t te2/dir /
expect_eq "...and nothing lands in the dir"    "" "$(ls te2/dir)"

# ⛔ `-r` USED TO WRITE A WRONG LINK, SILENTLY, WHENEVER CANONICALISATION FAILED.
# The fallback returned the operand text — which is resolved against the CWD,
# while a symlink's text is resolved against the LINK's own directory — so any
# link not in the cwd pointed somewhere else, with exit 0 and no diagnostic.
# ⛔ The ELOOP case is the damaging one: it resolved to a DIFFERENT REAL FILE,
# which is the exact failure `-r` exists to prevent. Root cause was in
# `fs_realpath`'s ALLOW_MISSING mode (see smoke-realpath.sh), so `realpath -m`
# had it too.
rm -rf fb; mkdir -p fb/out fb/priv/sub
echo WRONG > fb/out/loopa
( cd fb && ln -s loopb loopa && ln -s loopa loopb && echo x > plain && echo REAL > priv/sub/f )
# ⚠ Two trees, not two names in one: the link goes in a SUBDIRECTORY (that is
# the whole point — the fallback is only wrong when the link is not in the cwd),
# so a `g_` prefix on the path would name a directory that does not exist. The
# first version of this helper did exactly that and compared nothing to
# something.
same_fb() {   # same_fb <name> <target> <link>
    rm -rf fbk fbg
    cp -a fb fbk 2>/dev/null; cp -a fb fbg 2>/dev/null
    ( cd fbk && "$BIN" ln -sr "$2" "$3" 2>/dev/null ) || true
    ( cd fbg && ln -sr "$2" "$3" 2>/dev/null ) || true
    expect_eq "$1" "$(readlink "fbg/$3" 2>/dev/null)" "$(readlink "fbk/$3" 2>/dev/null)"
}
same_fb "-r through a symlink LOOP"     loopa      out/m
same_fb "-r through a plain file"       plain/sub  out/l
# ⚠ `cp -a` of an unsearchable directory fails, and the copy leaves one behind
# that the trap cannot remove — so the EACCES case chmods inside the two copies
# rather than in the source tree.
rm -rf fbk fbg
cp -a fb fbk; cp -a fb fbg
chmod 000 fbk/priv fbg/priv
( cd fbk && "$BIN" ln -sr priv/sub/f out/p 2>/dev/null ) || true
( cd fbg && ln -sr priv/sub/f out/p 2>/dev/null ) || true
chmod 755 fbk/priv fbg/priv
expect_eq "-r through an unsearchable dir" "$(readlink fbg/out/p 2>/dev/null)" "$(readlink fbk/out/p 2>/dev/null)"
# ⭐ And the ELOOP link must not resolve to the unrelated file beside it.
same_fb "-r through a symlink LOOP again" loopa out/m
expect_eq "...and the loop link does not read as another file" "no" \
          "$([ "$(cat fbk/out/m 2>/dev/null)" = "WRONG" ] && echo yes || echo no)"

# ⚠ The REAL errno, not a hardcoded ENOENT: `-t f/sub` where `f` is a file is
# ENOTDIR, and "no such file or directory" sends the reader looking for
# something that is right there.
rm -rf tf; mkdir tf; echo x > tf/f
expect_eq "-t reports ENOTDIR as itself"       "1" \
          "$("$BIN" ln -s -t tf/f/sub tf/f 2>&1 | grep -c 'not a directory')"

# The introspection interface knows about all three.
expect_eq "--help names --relative"          "1" "$("$BIN" ln --help 2>&1 | grep -c -- '--relative')"
expect_eq "--help names --target-directory"  "1" "$("$BIN" ln --help 2>&1 | grep -c -- '--target-directory')"
expect_eq "--help names --no-target-directory" "1" \
          "$("$BIN" ln --help 2>&1 | grep -c -- '--no-target-directory')"

# --- 1.6.5: the backup trio, same helper as cp (ADR 0017) -----------------
# ⚠ THE SAME MATRIX, DELIBERATELY RE-ASSERTED HERE. `src/lib/backup.cyr` serves
# all three utilities, and a hook wired into only one of them is exactly the
# failure this catches — `cp` needed TWO hooks because it has two copy paths,
# and neither of them is ln's.
BK="env -u VERSION_CONTROL -u SIMPLE_BACKUP_SUFFIX"
ubk_mk() { rm -rf ubk; mkdir ubk; echo NEW > ubk/src; echo OLD > ubk/dst; for _f in "$@"; do echo B > "ubk/$_f"; done; }
ubk_show() { ls ubk | tr '\n' ' '; }
ubk() {   # ubk <name> <expected> <flag...>
    _n=$1; _want=$2; shift 2
    ubk_mk
    ( cd ubk && $BK "$BIN" ln "$@" src dst 2>/dev/null ) || true
    expect_eq "$_n" "$_want" "$(ubk_show)"
}
ubk "-b makes a simple backup"     "dst dst~ src "     -b
ubk "--backup=numbered"            "dst dst.~1~ src "   --backup=numbered
ubk "--backup=simple"              "dst dst~ src "     --backup=simple
ubk "-S .bak"                      "dst dst.bak src "   -S .bak
ubk_mk "dst.~1~"
( cd ubk && $BK "$BIN" ln -b src dst 2>/dev/null ) || true
expect_eq "existing goes numbered when one exists" "dst dst.~1~ dst.~2~ src " "$(ubk_show)"
# ⭐ The variables reach ln too — the helper reads them, not the utility.
ubk_mk; ( cd ubk && env -u SIMPLE_BACKUP_SUFFIX VERSION_CONTROL=numbered "$BIN" ln -b src dst 2>/dev/null ) || true
expect_eq "\$VERSION_CONTROL reaches ln"    "dst dst.~1~ src " "$(ubk_show)"
# ⛔ ...and is INERT without the flag, which is the ADR 0017 property.
ubk_mk; ( cd ubk && env -u SIMPLE_BACKUP_SUFFIX VERSION_CONTROL=numbered "$BIN" ln -f src dst 2>/dev/null ) || true
expect_eq "...and makes no backup on its own" "dst src " "$(ubk_show)"
expect_exit "a bad control is a usage error"  2 "$BIN" ln --backup=bogus src dst

# --- 1.9.5: a link never takes the place of what it links to ----------------
# `<exit status> <all it wrote>` of one command.
said() { _rc=0; _said=$("$@" 2>&1) || _rc=$?; printf "%s %s\n" "$_rc" "$_said"; }

# ⛔ `ln -sf a a` LEFT `a -> a` AND NO FILE, exit 0. So did a target that comes to the same name.
eat() {   # eat <label> <arguments, in a directory holding a, l -> a and d/a>
    rm -rf eat; mkdir -p eat/d; echo A > eat/a; echo D > eat/d/a; ln -s a eat/l
    expect_exit "$1: refused" 1 sh -c "cd eat && '$BIN' ln $2"
    expect_eq "$1: nothing is lost" "A D a" "$(cat eat/a 2>/dev/null) $(cat eat/d/a 2>/dev/null) $(readlink eat/l)"
}
eat "ln -sf a a"             "-sf a a"
eat "ln -sf a (here)"        "-sf a"
eat "ln -sf ./a a"           "-sf ./a a"
eat "ln -sf l a, l -> a"     "-sf l a"
eat "ln -srf d/a d/a"        "-srf d/a d/a"
eat "ln -srf d/a d"          "-srf d/a d"
eat "ln -sf a d/a"           "-sf a d/a"
eat "ln -f a a"              "-f a a"
rm -rf eat; mkdir eat; echo A > eat/a; echo B > eat/b
expect_exit "ln -sf b a still replaces" 0 sh -c "cd eat && '$BIN' ln -sf b a"
expect_eq "...a with a link to b" "b" "$(readlink eat/a)"

# ⛔ `ln -f a b` WHERE b IS a LEFT ITS TEMPORARY LINK BEHIND, and the eleventh such run failed.
rm -rf tw; mkdir tw; echo A > tw/a; ln tw/a tw/b
i=0; bad=0
while [ "$i" -lt 12 ]; do "$BIN" ln -f tw/a tw/b 2>/dev/null || bad=$((bad + 1)); i=$((i + 1)); done
expect_eq "ln -f onto the same file, 12 times: none fails" "0" "$bad"
expect_eq "...and nothing is left behind" "a b " "$(ls -A tw | tr '\n' ' ')"

# ⛔ THE BACKUP CAME FIRST, so a link that could not be made left nothing under the name.
rm -rf bu; mkdir -p bu/dir; echo KEEP > bu/dst
expect_exit "ln -b missing dst"       1 "$BIN" ln -b bu/nope bu/dst
expect_exit "ln -b directory dst"     1 "$BIN" ln -b bu/dir bu/dst
expect_eq "...dst is where it was"    "KEEP dir dst " "$(cat bu/dst 2>/dev/null) $(ls bu | tr '\n' ' ')"
rm -rf bu; mkdir bu; echo OLD > bu/a; echo NEW > bu/a~
expect_exit "ln -b a~ a would back a up over a~" 1 sh -c "cd bu && '$BIN' ln -b a~ a"
expect_eq "...and does not"           "OLD NEW" "$(cat bu/a) $(cat bu/a~)"
expect_exit "ln -sb a a keeps the file as a~" 0 sh -c "cd bu && '$BIN' ln -sb a a"
expect_eq "...with its contents"      "OLD" "$(cat bu/a~)"

# ⛔ `ln -sbT t d` MOVED THE DIRECTORY ASIDE and put a link in its place.
mkdir bu/d; : > bu/d/f
expect_exit "a directory is not backed up"  1 "$BIN" ln -sbT x bu/d
expect_eq "...and stays"              "f no" "$(ls bu/d 2>/dev/null) $([ -e bu/d~ ] && echo yes || echo no)"

# ⛔ `ln -f a/f b/f d` KEPT ONE LINK OF THE TWO, exit 0.
rm -rf jc; mkdir -p jc/a jc/b jc/d; echo A > jc/a/f; echo B > jc/b/f
expect_exit "two targets of one name under -f" 1 "$BIN" ln -f jc/a/f jc/b/f jc/d
expect_eq "...the first link stays"   "A" "$(cat jc/d/f)"
expect_exit "...a numbered backup keeps both" 0 "$BIN" ln -f --backup=numbered jc/a/f jc/b/f jc/d
expect_eq "...the last under the name" "B" "$(cat jc/d/f)"

# --- 1.9.5: what it says, and which options it takes --------------------------
expect_eq "a missing target is the one it names" "1 kriya ln: nope: no such file or directory" "$(said "$BIN" ln nope new)"
esc=$(printf 'e\033[2Jx')
expect_eq "-v quotes the names" "0 kriya ln: 'e'\$'\\033''[2Jx' -> 'x'" "$(said "$BIN" ln -sv x "$esc")"
: > lp; ln -s lp lpl
"$BIN" ln -P -L lpl lp1 || true
"$BIN" ln -L -P lpl lp2 || true
expect_eq "the last of -L and -P wins" "file link" \
    "$([ -L lp1 ] && echo link || echo file) $([ -L lp2 ] && echo link || echo file)"
# ⛔ -t WAS READ AS "given twice" when its value was attached or held a `t`.
mkdir tdir; : > tsrc
expect_exit "-tDIR"                   0 "$BIN" ln -s -ttdir tsrc
expect_eq "...links into it"          "tsrc" "$(readlink tdir/tsrc || true)"
expect_exit "-sfttdir in one word"    0 "$BIN" ln -sfttdir tsrc
expect_exit "a t inside -S's value"   0 "$BIN" ln -sf -S.txt -t tdir tsrc
expect_exit "...and two -t are two"   2 "$BIN" ln -sf -t tdir -ttdir tsrc
if [ "$(id -u)" != 0 ]; then
    mkdir -p shut/d; chmod 000 shut
    expect_eq "a directory it cannot look at is no usage error" "1 kriya ln: shut/d: permission denied" \
        "$(said "$BIN" ln -s a b shut/d)"
    chmod 755 shut
fi
# ⛔ -r FELL BACK ON THE TEXT IT WAS GIVEN when a path passed 4,096 bytes, and that is relative to the
# wrong directory: `f`, for a link in s/, exit 0.
if command -v python3 >/dev/null 2>&1; then
    expect_eq "ln -sr in a directory past PATH_MAX" "0 ../f" "$(python3 -I - "$BIN" <<'PY'
import os, subprocess, sys
for i in range(24):
    os.mkdir("d" * 200); os.chdir("d" * 200)
open("f", "w").close(); os.mkdir("s")
print(subprocess.run([sys.argv[1], "ln", "-sr", "f", "s/l"]).returncode, os.readlink("s/l"))
PY
)"
fi

# One failure among the operands is exit 1, wherever it stands.
mkdir -p of; echo o > of/g; echo g > g; echo n > n
expect_exit "the first of two fails"  1 "$BIN" ln g n of
expect_eq "...and the last is linked" "n" "$(cat of/n)"
rm of/n
expect_exit "...the same with -t"     1 "$BIN" ln -t of g n
expect_eq "...and is linked"          "n" "$(cat of/n)"
mkdir -p dd/f/x
expect_exit "a full directory is not replaced" 1 "$BIN" ln -sfT n dd/f
expect_eq "...and stays"              "x" "$(ls -A dd/f)"
# ⭐ /proc is always another file system, and only the kernel can find that out: by then the backup is
# made, so it must go back.
if [ -f /proc/version ]; then
    rm -rf un; mkdir un; echo KEEP > un/dst
    expect_exit "ln -b across file systems" 1 "$BIN" ln -b /proc/version un/dst
    expect_eq "...puts dst back"      "dst KEEP" "$(ls -A un | tr '\n' ' ')$(cat un/dst 2>/dev/null)"
fi
# ⛔ A DIRECTORY THAT CAN BE WRITTEN AND NOT READ takes a backup like any other. ⚠ And there too none that
# exists is replaced: GNU 9.12 writes over the `.~1~` or the `~` that these two find.
if [ "$(id -u)" != 0 ]; then
    for c in -b --backup=numbered; do
        rm -rf wo; mkdir wo; echo A > wo/a; chmod 300 wo
        expect_exit "ln -f $c in a directory it cannot read" 0 "$BIN" ln -sf $c x wo/a
        chmod 700 wo
        case $c in -b) b='a~' ;; *) b='a.~1~' ;; esac
        expect_eq "...keeps the old file"     "a $b x A" "$(ls wo | tr '\n' ' ')$(readlink wo/a) $(cat "wo/$b" 2>/dev/null)"
    done
    for c in -b --backup=numbered; do
        rm -rf wo; mkdir wo; echo A > wo/a; echo 1 > 'wo/a.~1~'; echo 2 > 'wo/a.~2~'; echo S > 'wo/a~'; chmod 300 wo
        expect_exit "...and $c with others there" 0 "$BIN" ln -sf $c x wo/a
        chmod 700 wo
        expect_eq "...takes the next number"  "a a.~1~ a.~2~ a.~3~ a~ 1 2 A S" \
            "$(ls wo | tr '\n' ' ')$(cat 'wo/a.~1~' 'wo/a.~2~' 'wo/a.~3~' 'wo/a~' 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
    done
fi
# The backup may be another name of the same file already, and then dst does not move at all.
rm -rf same; mkdir same; echo A > same/a; ln same/a same/b; ln same/a 'same/b~'
expect_exit "ln -bf, all three one file" 0 "$BIN" ln -bf same/a same/b
expect_eq "...and three names stay"   "a b b~ " "$(ls -A same | tr '\n' ' ')"
# ⚠ Of everything above: whatever happened, no temporary name is left.
expect_eq "no temporary name is left anywhere" "" "$(find . -name '.kriya-ln-tmp-*' 2>/dev/null)"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
