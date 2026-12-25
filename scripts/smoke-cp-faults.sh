#!/bin/sh
# smoke-cp-faults.sh — `cp` and `mv` when something else happens in the middle (1.9.5).
#
# Another process puts a file, a link or a directory in the way between two of their system calls, a
# disk fills, a `close` reports what the writes did not. `scripts/interfere.py` makes each happen every
# time, at the one call where it matters. What is asserted is what a user would look at afterwards:
# the exit status and every file. ⛔ The rule behind all of them: a source is removed only once its copy
# is complete, and nothing is taken away that this command did not make.
#
# kriya's own answers. GNU 9.12 was given the same faults, and where it does worse the case says so.
# ⚠ The hook needs x86_64 and ptrace, and a few cases a second file system; skipped cases are counted.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"
HOOK="$ROOT/scripts/interfere.py"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

WORK=$(mktemp -d)
X=/dev/shm/kriya-faults-$$
export X
umask 022
trap 'chmod -R u+rwx "$WORK" "$X" 2>/dev/null; rm -rf "$WORK" "$X"' EXIT
cd "$WORK" || exit 1
mkdir bin "$X" 2>/dev/null
for _u in cp mv; do ln -s "$BIN" "bin/$_u"; done
CP="$WORK/bin/cp"
MV="$WORK/bin/mv"

PASS=0
FAIL=0
SKIP=0

HAVE_HOOK=0
if [ "$(uname -m)" = x86_64 ] && command -v python3 >/dev/null 2>&1; then
    if python3 "$HOOK" -- /bin/true >/dev/null 2>&1; then HAVE_HOOK=1; fi
fi
HAVE_X=0
if [ -d "$X" ]; then
    if [ "$(stat -c %d "$X")" != "$(stat -c %d .)" ]; then HAVE_X=1; fi
fi

# What is in the directory $1: `name/`, `name->text`, `name=first line`.
show() {
    find "$1" -mindepth 1 -printf '%P %y %l\n' 2>/dev/null | sort | while read -r _p _y _l; do
        case $_y in
            d) printf ' %s/' "$2$_p" ;;
            l) printf ' %s->%s' "$2$_p" "$_l" ;;
            *) _c=; read -r _c < "$1/$_p"; printf ' %s=%s' "$2$_p" "$_c" ;;
        esac
    done
}

# case_ LABEL SETUP HOOKS COMMAND EXPECTED — COMMAND under HOOKS, and what is there afterwards. EXPECTED may
# end in ` : TEXT`, which the diagnostics then have to contain.
case_() {
    if [ "$HAVE_HOOK" = 0 ]; then SKIP=$((SKIP + 1)); return; fi
    case "$2$3$4" in *'$X'*) [ "$HAVE_X" = 1 ] || { SKIP=$((SKIP + 1)); return; } ;; esac
    rm -rf t "$X"; mkdir t "$X"
    _rc=0
    ( cd t && eval "$2" && eval "timeout 20 python3 '$HOOK' $3 -- $4" </dev/null >/dev/null 2>"$WORK/err" ) || _rc=$?
    _want=${5%% : *}
    _got="rc=$_rc$(show t '')$(show "$X" X/)"
    _said=yes
    case "$5" in *' : '*) grep -qF -- "${5#* : }" err || _said=no ;; esac
    if grep -q 'never fired' err; then _said="the hook missed"; fi
    if [ "$_got" = "$_want" ] && [ "$_said" = yes ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s\n  expected: %s\n  got:      %s\n  stderr:   %s\n' "$1" "$5" "$_got" "$(head -3 err)" >&2
    fi
}

# --- a copy that is not complete ---------------------------------------------
case_ "mv: the copy's close fails"             'echo a >f' 'fail close f 5' '"$MV" f $X/' \
      'rc=1 f=a : input/output error'
case_ "...in a tree"                           'mkdir s; echo a >s/f' 'fail close f 5' '"$MV" s $X/' 'rc=1 s/ s/f=a'
case_ "cp: the copy's close fails"             'echo a >f; echo k >g' 'fail close g 28' '"$CP" -f f g' \
      'rc=1 f=a g=a : no space left'
case_ "mv: the disk fills"                     'echo a >f; echo k >$X/f' 'fail write "*" 28' \
      '"$MV" f $X/' 'rc=1 f=a X/f=k'
case_ "...in a tree, over an empty directory"  'mkdir s; echo a >s/f; mkdir $X/s' 'fail write f 28' '"$MV" s $X/' \
      'rc=1 s/ s/f=a X/s/ : no space left'
case_ "cp: a new file that failed goes"        'echo a >f' 'fail write g 28' '"$CP" f g' 'rc=1 f=a'
# ⛔ An overwrite that failed unlinked the name, whoever had made it. The file is empty now, as GNU leaves
# it; the name, what it leads to and the other names of the file stay.
case_ "...an old one stays"                    'echo a >f; echo k >g' 'fail write g 28' '"$CP" -f f g' 'rc=1 f=a g='
case_ "...and a symlink written through"       'echo a >f; echo k >t; ln -s t g' 'fail write t 28' '"$CP" -f f g' \
      'rc=1 f=a g->t t='
case_ "...and with -b the old file is back"    'echo a >f; echo k >g' 'fail write g 28' '"$CP" -b f g' 'rc=1 f=a g=k'
case_ "...in a walk"                           'mkdir s d; echo a >s/g; echo k >d/g' 'fail write g 28' \
      '"$CP" -Rb s/. d' \
      'rc=1 d/ d/g=k s/ s/g=a'
case_ "...or a symlink that cannot be made"    'ln -s t l; echo k >g' 'fail symlinkat g 28' \
      '"$CP" -Pb l g' 'rc=1 g=k l->t'
case_ "mv -b: nothing can be renamed any more"                'echo a >f; echo k >g' 'fail renameat2 g 1' \
      '"$MV" -b f g' \
      'rc=1 f=a g~=k'
case_ "...once, and the backup comes back"     'echo a >f; mkdir d; echo k >d/f' 'before renameat2 f "mv f z"' \
      '"$MV" -b f d' \
      'rc=1 d/ d/f=k z=a'
# ⛔ The walk over the entries of a directory forgot the backup of the directory itself.
case_ "mv -b of a tree: the disk fills"        'mkdir s $X/s; echo a >s/f; echo k >$X/s/k' 'fail write f 28' \
      '"$MV" -b s $X/' 'rc=1 s/ s/f=a X/s/ X/s/k=k : no space left'
case_ "...or the directory cannot be made"     'mkdir s; echo a >s/f; echo k >$X/s' 'fail mkdirat s 28' \
      '"$MV" -b s $X/' 'rc=1 s/ s/f=a X/s=k : no space left'
case_ "a mode taken off for the copy is put back" 'echo a >f; echo k >g; chmod 644 g' 'fail write g 28' \
      '"$CP" -pf f g; r=$?; stat -c %a g >m; (exit $r)' 'rc=1 f=a g= m=644'

# --- an attribute that was asked for -----------------------------------------
case_ "cp -p: the mode"                        'echo a >f' 'fail fchmod g 1' '"$CP" -p f g' \
      'rc=1 f=a g=a : preserving permissions for'
case_ "cp -p: the times"                       'echo a >f' 'fail futimens "*" 1' '"$CP" -p f g' \
      'rc=1 f=a g=a : preserving times for'
case_ "cp -a: a symlink's times"               'ln -s t f' 'fail utimensat g 1' '"$CP" -a f g' \
      'rc=1 f->t g->t : preserving times for'
case_ "mv: reported, and the file is moved"    'echo a >f' 'fail futimens "*" 1' '"$MV" f $X/' \
      'rc=0 X/f=a : preserving times for'

case_ "mv: a source that cannot be removed"    'mkdir s; echo a >s/f' 'fail unlinkat f 1' '"$MV" s $X/' \
      'rc=1 s/ s/f=a X/s/ X/s/f=a : kriya mv: '

# --- who can read it meanwhile -----------------------------------------------
# ⛔ With an owner to preserve the file belongs to the copier's group until the chown. Taking the bits off
# with an fchmod after the open was too late: whoever opened it in between reads all that is written.
case_ "a file is private until it is finished" 'echo a >f' 'before fchmod g "stat -c %a g >m"' '"$CP" -p f g' \
      'rc=0 f=a g=a m=600'
case_ "...and a directory"                     'mkdir s; echo a >s/f' 'before fchmod d "stat -c %a d >m"' \
      '"$CP" -pR s d' 'rc=0 d/ d/f=a m=700 s/ s/f=a'
case_ "nobody else writes into a new directory" 'umask 0; mkdir s; echo a >s/f' 'before fchmod d "stat -c %a d >m"' \
      '"$CP" -R --preserve=mode s d; stat -c %a d >n' 'rc=0 d/ d/f=a m=755 n=777 s/ s/f=a'

# --- another process ---------------------------------------------------------
case_ "the source is replaced"                 'echo a >f; echo secret >q' 'before openat f "mv q f"' '"$CP" f g' \
      'rc=1 f=secret : replaced while being copied'
case_ "...by a symlink, under mv"              'echo a >f; echo secret >q' 'before openat f "rm f; ln -s q f"' \
      '"$MV" f $X/' \
      'rc=1 f->q q=secret'
case_ "...in a walk"                           'mkdir s; echo a >s/f; echo secret >q' 'before openat f "mv q s/f"' \
      '"$CP" -R s d' 'rc=1 d/ s/ s/f=secret'
case_ "...a directory"                         'mkdir -p s/k o; echo a >s/k/f; echo v >o/v' \
      'before openat:2 k "mv s/k z; mv o s/k"' \
      '"$CP" -R s d' 'rc=1 d/ d/k/ s/ s/k/ s/k/v=v z/ z/f=a'
case_ "...once mv has copied it"               'echo a >f; echo late >q' 'before close f "mv q f"' '"$MV" f $X/' \
      'rc=1 f=late X/f=a : replaced while being copied'
case_ "...a directory, before mv removes it"   'mkdir s new; echo a >s/f; echo v >new/v' \
      'before fchmod s "mv s z; mv new s"' '"$MV" s $X/' \
      'rc=1 s/ s/v=v z/ z/f=a X/s/ X/s/f=a : replaced while being copied'
# ⛔ A file that is new on the source's disk gets the inode number of one `mv` has removed, on ext4 at once.
# It was linked to that one's copy, as another name of it, and removed. GNU loses it.
# ⚠ Where numbers are not given out again, these pass by themselves: `tests/kriya.tcyr` has the rule.
case_ "a removed file's number: two operands"  'echo a >f; ln f g; echo k >c' 'before fstatat c "echo new >n; mv n c"' \
      '"$MV" f g c $X/' 'rc=0 X/c=new X/f=a X/g=a'
case_ "...a tree"                              'mkdir s; echo a >s/f; ln s/f s/g; echo k >c' \
      'before fstatat c "echo x >l; echo new >n; mv n c"' '"$MV" s c $X/' 'rc=0 l=x X/c=new X/s/ X/s/f=a X/s/g=a'
case_ "...with the size and the time of the old one" \
      'mkdir s; echo a >s/f; ln s/f s/g; touch -r s/f r; echo k >c' \
      'before fstatat c "echo x >l; echo b >n; touch -r r n; mv n c"' '"$MV" s c $X/' \
      'rc=0 l=x r= X/c=b X/s/ X/s/f=a X/s/g=a'
case_ "...a name of it that something else removed" 'mkdir s; echo a >s/f; ln s/f s/g; ln s/f o; echo k >c' \
      'before fstatat c "rm o; echo x >l; echo new >n; mv n c"' '"$MV" s c $X/' \
      'rc=0 l=x X/c=new X/s/ X/s/f=a X/s/g=a'
case_ "a file written to after its first name" 'mkdir s; echo a >s/f; ln s/f h' 'before fstatat h "echo late >h"' \
      '"$MV" s h $X/' 'rc=0 X/h=late X/s/ X/s/f=a'
# GNU truncates what the link leads to.
case_ "a link appears at a new destination"    'echo a >f; echo v >v' 'before openat g "ln -s v g"' '"$CP" f g' \
      'rc=1 f=a g->v v=v'
case_ "...a file"                              'echo a >f' 'before openat g "echo late >g"' \
      '"$CP" f g' 'rc=1 f=a g=late'
case_ "...in a new directory"                  'mkdir s; echo a >s/f; echo v >v' 'before openat f "ln -s ../v d/f"' \
      '"$CP" -R s d' 'rc=1 d/ d/f->../v s/ s/f=a v=v'
case_ "...a link, at a file that is overwritten in a walk" 'mkdir s d; echo a >s/f; echo k >d/f; echo v >v' \
      'before openat:2 f "ln -sf ../v d/f"' '"$CP" -Rf s/. d' 'rc=0 d/ d/f=a s/ s/f=a v=v'
# ⛔ It was moved to the backup's name, over the backup.
case_ "mv -b: a file appears where the old one was" 'mkdir s; echo a >s/f; echo k >$X/s' \
      'before fstatat:5 s "echo late >$X/s"' '"$MV" -b s $X/' 'rc=1 s/ s/f=a X/s=late X/s~=k : file exists'
case_ "mv -n: a file appears"                  'echo a >f; mkdir d' 'before renameat2 f "echo late >d/f"' \
      '"$MV" -n f d' \
      'rc=0 d/ d/f=late f=a'
# ⛔ The hard link and the backup of a walk were made by full path name, outside the tree once a
# directory above had been swapped. GNU follows the swapped one.
# ⚠ Both names are in `o`: which one is copied and which one linked is the file system's order.
case_ "a directory is swapped before a link"   'mkdir -p s/k o; echo a >s/k/f; ln s/k/f s/k/h; echo v | tee o/f >o/h' \
      'before linkat "*" "mv d/k d/z; ln -s ../o d/k"' '"$CP" -a s d; rm -r s' \
      'rc=0 d/ d/k->../o d/z/ d/z/f=a d/z/h=a o/ o/f=v o/h=v'
case_ "...before a backup"                     'mkdir -p s/k d/k o; echo a >s/k/f; echo k >d/k/f; echo v >o/f' \
      'before renameat f~ "mv d/k d/z; ln -s ../o d/k"' '"$CP" -Rb s/. d; rm -r s' \
      'rc=0 d/ d/k->../o d/z/ d/z/f=a d/z/f~=k o/ o/f=v'

printf '%d passed, %d failed, %d skipped (%d total)\n' "$PASS" "$FAIL" "$SKIP" "$((PASS + FAIL))"
[ "$FAIL" -eq 0 ]
