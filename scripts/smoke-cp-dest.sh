#!/bin/sh
# smoke-cp-dest.sh — every way a destination can be there already, for `cp` and `mv` (1.9.5).
#
# ⛔ THE SOURCE IS LOOKED AT TOO. The other scripts look at the destination, and through it `cp -Rf`
# emptied its own source, `cp -b f~ f` lost both files and `mv a/f b/f d` lost the first, for as long
# as each had existed. Every case here compares the exit status and EVERYTHING in the directory:
# names, types, contents, link text and hard-link counts.
#
# `same` runs a command line with GNU's `cp` and `mv` and with kriya's in two equal directories.
# `gives` states kriya's answer, where GNU's is different, on purpose or by its version (CI's is 9.7).
# $X is a directory on another file system; without one its cases are skipped, and counted.
# `scripts/difffuzz-cp.py` draws thousands more of these and is run by hand.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

WORK=$(mktemp -d)
X=/dev/shm/kriya-dest-$$
export X
umask 022
tidy() { chmod -R u+rwx "$WORK" "$X" 2>/dev/null; rm -rf "$WORK" "$X"; }
trap tidy EXIT
cd "$WORK" || exit 1
mkdir k g "$X" 2>/dev/null
for _u in cp mv; do ln -s "$BIN" "k/$_u"; ln -s "$(command -v $_u)" "g/$_u"; done
HAVE_X=0
if [ -d "$X" ]; then
    if [ "$(stat -c %d "$X")" != "$(stat -c %d .)" ]; then HAVE_X=1; fi
fi

PASS=0
FAIL=0
SKIP=0

# What is in the directory $1, on one line: `name/` a directory, `name->text` a symlink, `name|` a FIFO
# or a socket, `name=first line`, and `*N` after a file with N names.
show() {
    find "$1" -mindepth 1 -printf '%P %y%n %l\n' 2>/dev/null | sort | while read -r _p _y _l; do
        case $_y in
            d*) printf ' %s/' "$2$_p" ;;
            l1) printf ' %s->%s' "$2$_p" "$_l" ;;
            l*) printf ' %s->%s*%s' "$2$_p" "$_l" "${_y#l}" ;;
            f*) _c=
                if [ -r "$1/$_p" ]; then read -r _c < "$1/$_p"; else _c='?'; fi
                printf ' %s=%s' "$2$_p" "$_c"
                [ "$_y" = f1 ] || printf '*%s' "${_y#f}" ;;
            *)  printf ' %s|' "$2$_p" ;;
        esac
    done
}

# run WHOSE SETUP COMMAND: the exit status and what is there afterwards.
run() {
    chmod -R u+rwx "$WORK/t" "$X" 2>/dev/null
    rm -rf "$WORK/t" "$X"
    mkdir "$WORK/t"
    [ "$HAVE_X" = 1 ] && mkdir "$X"
    ( cd "$WORK/t" && eval "$2" ) 2>/dev/null
    _rc=0
    # ⚠ A copy into itself has no end.
    ( cd "$WORK/t" && PATH="$WORK/$1:$PATH" LC_ALL=C timeout 10 sh -c "$3" </dev/null >/dev/null 2>"$WORK/err" ) ||
        _rc=$?
    printf 'rc=%s%s%s' "$_rc" "$(show "$WORK/t" '')" "$(show "$X" X/)"
}

check() {   # check LABEL COMMAND EXPECTED GOT
    if [ "$3" = "$4" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: %s\n  expected: %s\n  got:      %s\n  stderr:   %s\n' "$1" "$2" "$3" "$4" \
          "$(head -3 "$WORK/err")" >&2
    fi
}

needs_x() {
    case "$1" in *'$X'*) [ "$HAVE_X" = 1 ] || { SKIP=$((SKIP + 1)); return 0; } ;; esac
    return 1
}

same() {    # same LABEL SETUP COMMAND
    needs_x "$2$3" && return
    _want=$(run g "$2" "$3")
    check "$1" "$3" "$_want" "$(run k "$2" "$3")"
}

gives() {   # gives LABEL SETUP COMMAND EXPECTED
    needs_x "$2$3" && return
    check "$1" "$3" "$4" "$(run k "$2" "$3")"
}

# asked LABEL SETUP COMMAND ANSWERS: like `same`, on a terminal where ANSWERS (printf's format) is typed.
HAVE_TTY=0
if script -qec true /dev/null >/dev/null 2>&1; then HAVE_TTY=1; fi
tty_run() {
    run "$1" "$2" "printf '$4' | script -qec '$3; echo \$? >rc' /dev/null"
}
asked() {
    if [ "$HAVE_TTY" = 0 ]; then SKIP=$((SKIP + 1)); return; fi
    needs_x "$2$3" && return
    _want=$(tty_run g "$2" "$3" "$4")
    check "$1" "$3 (typing $4)" "$_want" "$(tty_run k "$2" "$3" "$4")"
}

# --- the destination IS the source -------------------------------------------
HL='mkdir s d; echo data >s/f; ln s/f d/f'
same  "a hard link of the source"                 "$HL" 'cp -Rf s/. d'
same  "...backed up first"                        "$HL" 'cp -Rfb s/. d'
same  "...of one operand"                         "$HL" 'cp -f s/f d'
same  "...of one operand, with -b"                "$HL" 'cp -b s/f d'
same  "the source directory by a symlink"         'mkdir s; echo data >s/f; ln -s s d' 'cp -Rf s/. d'
same  "the source directory itself"               'mkdir s; echo data >s/f' 'cp -Rf s/. s'
gives "...under -n there is nothing to do"        'mkdir s; echo data >s/f' 'cp -Rn s/. s' 'rc=0 s/ s/f=data'
ONE='echo data >a; ln a h; ln -s a s'
same  "cp -f of a file onto itself"               "$ONE" 'cp -f a a'
same  "...onto a hard link of it"                 "$ONE" 'cp -f a h'
same  "...onto a symlink to it"                   "$ONE" 'cp -f a s'
TL='echo text >t; ln -s t l'
same  "a symlink over the file it leads to"       "$TL" 'cp -Pf l t'
same  "...with -a"                                "$TL" 'cp -af l t'
same  "...backed up first"                        "$TL" 'cp -Pb l t'
same  "...by mv"                                  "$TL" 'mv l t'
same  "...by mv -b"                               "$TL" 'mv -b l t'
same  "...by mv, over another name of the file"   "$TL; ln t u" 'mv l u'
same  "...by mv, over the name it leads to"       "$TL; ln t u" 'mv l t'
same  "a followed symlink over its target"        "$TL" 'cp -b l t'
same  "the target over a symlink to it, -b"       "$TL" 'cp -b t l'
same  "mv onto itself"                            'echo t >t' 'mv t t'
gives "mv -n onto itself"                         'echo t >t' 'mv -n t t' 'rc=0 t=t'
same  "mv onto a hard link"                       'echo t >t; ln t u' 'mv t u'
same  "mv -b onto a hard link"                    'echo t >t; ln t u' 'mv -b t u'
same  "cp -fb f f copies f to its backup"         'echo t >t' 'cp -fb t t'
same  "...numbered"                               'echo t >t; echo o >t.~3~' 'cp -f --backup=numbered t t'
same  "cp -b f f does not"                        'echo t >t' 'cp -b t t'

# --- a directory into itself -------------------------------------------------
IN='mkdir -p a/sub; echo x >a/f; ln -s a/sub l'
AS='rc=1 a/ a/f=x a/sub/ l->a/sub'
gives "into itself, through a symlink"            "$IN" 'cp -R a l' "$AS"
gives "...under a new name"                       "$IN" 'cp -R a l/new' "$AS"
gives "...by its own path"                        "$IN" 'cp -R a a/sub/new' "$AS"
gives "...by mv"                                  "$IN" 'mv a a/sub' "$AS"
same  "dir/.. goes into the target, not beside it" \
      'mkdir -p p/s/in p/d/z; echo 1 >p/s/f' 'cp -R p/s/in/.. p/d/z'
# GNU's target for it is `dir/.`. Without the dot a symlink was refused, and `..` was taken for the
# directory the target is in.
same  "...a target that is a symlink"             'mkdir -p s/x o; echo 1 >s/f; ln -s o l' 'cp -R s/x/.. l'
same  "...the target \`..\`"                      'mkdir -p p/s/x; echo 1 >p/s/f' 'cd p/s; cp -R x/.. ..'
gives "...a target that leads into the source"    'mkdir -p s/x s/sub; echo 1 >s/f; ln -s s/sub l' 'cp -R s/x/.. l/' \
      'rc=1 l->s/sub s/ s/f=1 s/sub/ s/x/'
same  "...by mv"                                  'mkdir -p s/x d; echo 1 >s/f' 'mv s/x/.. d'
same  "...by mv -b"                               'mkdir -p s/x d; echo 1 >s/f' 'mv -b s/x/.. d'
same  "a trailing slash on the source"            'mkdir -p s/in d; echo 1 >s/f' 'cp -R s/ d'
same  "...and a symlink of its name there"        'mkdir -p s d o; echo 1 >s/f; ln -s ../o d/s' 'cp -R s/ d'

# --- backups -----------------------------------------------------------------
BK='echo new >f; echo old >f~'
same  "cp from the backup's own name"             "$BK" 'cp -b f~ f'
same  "mv from the backup's own name"             "$BK" 'mv -b f~ f'
same  "...with a suffix"                          'echo new >f; echo old >f.bak' 'cp -S .bak f.bak f'
same  "...numbered, where they differ"            "$BK" 'cp --backup=numbered f~ f'
same  "...into a directory"                       'mkdir d; echo new >d/f; echo old >f~' 'cp -b f~ d/f'
same  "a symlink operand, -b"                     'ln -s t l; echo d >d' 'cp -Pb l d'
same  "a symlink in a walk, -b"                   'mkdir s d; ln -s t s/l; echo d >d/l' 'cp -Rb s/. d'
same  "a source that cannot be read"              'echo a >a; echo b >b; chmod 000 a' 'cp -b a b'
same  "...by mv, across file systems"             'echo a >a; echo b >$X/a; chmod 000 a' 'mv -b a $X/'
same  "a file does not move a directory aside"    'echo z >z; mkdir -p d/z; echo k >d/z/k' 'cp -b z d'
same  "...in a walk"                              'mkdir -p s d/z; echo z >s/z; echo k >d/z/k' 'cp -Rfb s/. d'
same  "...but mv -b does"                         'echo z >z; mkdir -p d/z; echo k >d/z/k' 'mv -b z d'
gives "a directory moves a file aside"            'mkdir s; echo x >s/f; echo old >d' 'cp -Rb s d' \
      'rc=0 d/ d/f=x d~=old s/ s/f=x'
gives "...from \`s/.\` too, where GNU deletes it"  'mkdir s; echo x >s/f; echo old >d' 'cp -Rb s/. d' \
      'rc=0 d/ d/f=x d~=old s/ s/f=x'
same  "a dangling symlink moves aside"            'echo a >a; ln -s nowhere b' 'cp -b a b'
same  "a gap of over 1,000 in the numbers"        'echo a >a; echo b >b; echo c >b.~7~; echo d >b.~1500~' 'cp -b a b'
same  "a suffix with a slash is not a path"       'echo a >a; echo b >b; mkdir x' 'cp -S x/y a b'
same  "...from the environment"                   'echo a >a; echo b >b; mkdir x' 'SIMPLE_BACKUP_SUFFIX=x/y cp -b a b'
same  "a backup that cannot be made"              'mkdir -p s d/f~; echo 1 >s/f; echo 2 >d/f' 'cp -b s/f d'
same  "-v names the backup"                       'echo a >a; echo b >b; mkdir d; echo c >d/c; echo c >c' \
      'cp -vb a b >o1; mv -vb a b >o2; cp -Rvb c d >o3'

same  "a name with a newline and an escape in it" \
      'mkdir d; n=$(printf "a\\033[31m\\nb"); echo 1 >"$n"; echo o >"d/$n"; mkdir "s$n"; echo 1 >"s$n/$n"' \
      'cp -vb a* d >o1; mv -v a* s* d >o2; cat -v o1 | tr "\\n" "#" >p1; cat -v o2 | tr "\\n" "#" >p2; rm -r o? d'

# --- a symlink source meets the same questions -------------------------------
same  "a symlink operand, -n"                     'ln -s t l; echo d >d' 'cp -Pn l d'
same  "...-f"                                     'ln -s t l; echo d >d' 'cp -Pf l d'
gives "...and neither"                            'ln -s t l; echo d >d' 'cp -P l d' 'rc=1 d=d l->t'
same  "a dangling destination, -n"                'echo a >a; ln -s nowhere b' 'cp -n a b'
same  "a self-looping destination, -f"            'echo a >a; ln -s b b' 'cp -f a b'

# ⛔ And -i: a symlink operand was put in place unasked, and one in a walk was asked about and then
# opened, which failed on the link.
for _a in y n; do
    asked "a symlink operand, -i"                 'ln -s t l; echo d >d' 'cp -Pi l d' "$_a\\n"
    asked "...with -f and -v"                     'ln -s t l; echo d >d' 'cp -Pfi l d' "$_a\\n"
    asked "a symlink in a walk, -i"               'mkdir s d; ln -s t s/l; ln -s u d/l' 'cp -Ri s/. d' "$_a\\n"
    asked "a FIFO in a walk, -i"                  'mkdir s d; mkfifo s/l; ln -s u d/l' 'cp -Ri s/. d' "$_a\\n"
    asked "-ib"                                   'echo a >a; echo b >b' 'cp -ib a b' "$_a\\n"
    asked "mv -ib"                                'echo a >a; echo b >b' 'mv -ib a b' "$_a\\n"
    asked "mv -i across file systems"             'echo a >a; echo b >$X/a' 'mv -i a $X' "$_a\\n"
    # ⛔ POSIX: without -f, a terminal is asked about a file that may not be written.
    asked "mv onto a read-only file"              'echo a >a; echo b >b; chmod 444 b' 'mv a b' "$_a\\n"
done
# Nothing is typed where nothing is asked: a question would be answered with the end of the input.
asked "...-f does not ask"                        'echo a >a; echo b >b; chmod 444 b' 'mv -f a b' ''
asked "...nor is a symlink asked about"           'echo a >a; ln -s b l; echo b >b; chmod 444 b' 'mv a l' ''
asked "the end of the input is not a yes"         'echo a >a; echo b >b' 'mv -i a b' ''
asked "...nor to cp"                              'echo a >a; echo b >b' 'cp -i a b' ''
asked "the end of a long answer is not the next one" \
      'mkdir d; echo 1 >a; echo 2 >b; echo x >d/a; echo y >d/b' 'cp -i a b d' 'nnnnnnny\nn\n'
asked "...to mv" 'mkdir d; echo 1 >a; echo 2 >b; echo x >d/a; echo y >d/b' 'mv -i a b d' 'nnnnnnny\nn\n'
same  "mv onto a read-only file, no terminal"     'echo a >a; echo b >b; chmod 444 b' 'mv a b'

same  "cp -Rn does not look at what it skips"     'mkdir s d; echo a >s/a; chmod 0 s/a; echo k >d/a' 'cp -Rn s/. d'
asked "a yes is not -f"                           'mkdir s d; echo a >s/a; echo k >d/a; chmod 400 d/a' \
      'cp -Ri s/. d' 'y\n'

# --- what the same command wrote ---------------------------------------------
TWO='mkdir a b d; echo 1 >a/f; echo 2 >b/f'
same  "mv of two files with one name"             "$TWO" 'mv a/f b/f d'
same  "...-f"                                     "$TWO" 'mv -f a/f b/f d'
same  "...-b"                                     "$TWO" 'mv -b a/f b/f d'
same  "...numbered"                               "$TWO" 'mv --backup=numbered a/f b/f d'
same  "...across file systems"                    'mkdir a b; echo 1 >a/f; echo 2 >b/f' 'mv a/f b/f $X'
same  "cp of two files with one name"             "$TWO" 'cp -f a/f b/f d'
gives "...inside trees that merge"                'mkdir -p a/k b/k d; echo 1 >a/k/f; echo 2 >b/k/f; echo 3 >b/k/g' \
      'cp -Rf a/k b/k d' \
      'rc=1 a/ a/k/ a/k/f=1 b/ b/k/ b/k/f=2 b/k/g=3 d/ d/k/ d/k/f=1 d/k/g=3'
same  "...of symlinks"                            'mkdir a b d; ln -s x a/l; ln -s y b/l' 'cp -Pf a/l b/l d'
gives "...in one tree"                            'mkdir a b d; ln -s x a/l; ln -s y b/l' 'cp -Rf a/. b/. d' \
      'rc=1 a/ a/l->x b/ b/l->y d/ d/l->x'
same  "one operand twice"                         'mkdir d; echo a >a' 'cp a a d'
same  "...a directory"                            'mkdir s d; echo a >s/a' 'cp -R s s d'
same  "...a directory, with numbered backups"     'mkdir s d; echo a >s/a' 'cp -R --backup=numbered s s/ d'
same  "...with a backup"                          'mkdir d; echo a >a' 'cp -b a a d'
same  "...with numbered backups"                  'mkdir d; echo a >a' 'cp --backup=numbered a a d'
# Two destinations that are one file: GNU writes the second into it, and the first is lost.
gives "two names of one destination file"         'mkdir s d; echo 1 >s/a; echo 2 >s/b; echo old >d/a; ln d/a d/b' \
      'cp -f s/a s/b d' 'rc=0 d/ d/a=1 d/b=2 s/ s/a=1 s/b=2'
# ⛔ In one tree too, without a word: 1.9.4 refused the second, with the first one's name in the message.
gives "...of one tree"                            'mkdir s d; echo 1 >s/a; echo 2 >s/b; echo old >d/a; ln d/a d/b' \
      'cp -Rf s/. d' 'rc=0 d/ d/a=1 d/b=2 s/ s/a=1 s/b=2'
gives "...in two of its directories, with -p"     \
      'mkdir -p s/x s/y d/s/x d/s/y; echo 1 >s/x/f; echo 2 >s/y/f; echo old >d/s/x/f; ln d/s/x/f d/s/y/f' \
      'cp -Rpf s d' 'rc=0 d/ d/s/ d/s/x/ d/s/x/f=1 d/s/y/ d/s/y/f=2 s/ s/x/ s/x/f=1 s/y/ s/y/f=2'
same  "cp -af over its own last copy"             'mkdir s d; echo a >s/a; ln s/a s/b' 'cp -a s/. d; cp -af s/. d'
same  "...after the files were unlinked"          'mkdir s d; echo a >s/a; ln s/a s/b; echo 1 >d/a; echo 2 >d/b' \
      'cp -af s/. d'
same  "a snapshot that shares the old file"       'mkdir n c; echo new >n/f; echo old >c/f; ln c/f snap' 'cp -af n/. c'
same  "...of one operand"                         'echo new >n; echo old >c; ln c snap' 'cp -f --preserve=links n c'
same  "...which a plain cp -f writes into"        'echo new >n; echo old >c; ln c snap' 'cp -f n c'
same  "a full device, through a symlink"          'echo a >a; ln -s /dev/full l' 'cp -f a l'
gives "a symlink in a walk's way is replaced"     'mkdir s d; echo 1 >s/f; echo v >v; ln -s ../v d/f' 'cp -Rf s/. d' \
      'rc=0 d/ d/f=1 s/ s/f=1 v=v'

# --- a copy that fails -------------------------------------------------------
# /proc/self/mem opens and cannot be read; a file of 100 KB is over the limit on what may be written.
BIG='head -c 100000 /dev/zero | tr "\\0" x >f; echo >>f'
gives "a new file does not stay"                  : 'cp /proc/self/mem x' 'rc=1'
gives "...in a walk"                              'mkdir s; echo a >s/a; ln -s /proc/self/mem s/m' 'cp -RL s d' \
      'rc=1 d/ d/a=a s/ s/a=a s/m->/proc/self/mem'
same  "one that was there does"                   'echo k >k' 'cp -f /proc/self/mem k'
same  "...or its backup comes back"               'echo k >k' 'cp -b /proc/self/mem k'
gives "nothing of a file that is too big"         "$BIG" \
      "trap '' XFSZ; ulimit -f 8; cp f g; r=\$?; cmp f g 2>&1; wc -c <f >n; rm f; exit \$r" 'rc=1 n=100001'
gives "mv keeps the source of a copy that failed" "$BIG" \
      "trap '' XFSZ; ulimit -f 8; mv f \$X/g; r=\$?; wc -c <f >n; rm f; exit \$r" 'rc=1 n=100001'
gives "...and a whole tree"                       "mkdir s; echo a >s/a; $BIG; mv f s/f; echo z >s/z" \
      "trap '' XFSZ; ulimit -f 8; mv s \$X/t; r=\$?; wc -c <s/f >n; rm s/f; exit \$r" 'rc=1 n=100001 s/ s/a=a s/z=z'

# --- mv across file systems, which replaces what rename(2) would -------------
same  "over a symlink, not through it"            'echo f >f; echo v >$X/v; ln -s v $X/f' 'mv f $X/f'
same  "...a dangling one"                         'echo f >f; ln -s nowhere $X/f' 'mv f $X/f'
same  "over one name of a file"                   'echo f >f; echo v >$X/v; ln $X/v $X/f' 'mv f $X/f'
same  "over a FIFO"                               'echo f >f; mkfifo $X/f' 'mv f $X/f'
same  "a symlink"                                 'ln -s t l; echo k >$X/l' 'mv l $X'
same  "a symlink onto the file it leads to"       'echo t >$X/t; ln -s $X/t l' 'mv l $X/t'
same  "a FIFO, a socket, and a tree with one"     'mkdir s; mkfifo p s/p; echo x >s/x
      python3 -c "import socket; socket.socket(socket.AF_UNIX).bind(\"sk\")"' 'mv p $X; mv sk $X; mv s $X'
same  "hard links stay together"                  'mkdir -p s/a; echo 1 >s/a/f; ln s/a/f s/g; ln s/a/f h; ln s/a/f o' \
      'mv s h $X'
same  "a directory over an empty one"             'mkdir s $X/s; echo 1 >s/f' 'mv s $X'
same  "...that may not be listed"                 'mkdir s $X/s; echo 1 >s/f; chmod 300 $X/s' 'mv s $X'
same  "a directory over one that is not empty"    'mkdir s $X/s; echo 1 >s/f; echo k >$X/s/k' 'mv s $X'
same  "...and may not be listed"                  'mkdir s $X/s; echo 1 >s/f; echo k >$X/s/f; chmod 300 $X/s' 'mv s $X'
same  "a directory over a file"                   'mkdir s; echo 1 >s/f; echo k >$X/s' 'mv s $X'
same  "...-b"                                     'mkdir s; echo 1 >s/f; echo k >$X/s' 'mv -b s $X'
same  "...-b and -v"                              'mkdir s; echo 1 >s/f; echo k >$X/s' \
      'mv -vb s $X >o; sed "s,/dev/shm/[^/]*,X," o >p; rm o'
same  "a file over a directory"                   'echo s >s; mkdir $X/s; echo k >$X/s/k' 'mv s $X'
same  "...-b"                                     'echo s >s; mkdir $X/s; echo k >$X/s/k' 'mv -b s $X'
same  "\`.\`"                                       'mkdir s; echo 1 >s/f' 'cd s; mv . $X'
same  "\`s/.\`"                                     'mkdir s; echo 1 >s/f' 'mv s/. $X'
same  "\`s/t/..\`"                                  'mkdir -p s/t; echo 1 >s/f' 'mv s/t/.. $X'
if [ "$(id -u)" != 0 ]; then
    # Nothing of a move that failed stays, and an empty directory it had replaced comes back.
    gives "a tree that cannot all be read"        'mkdir s; echo 1 >s/f; echo 2 >s/g; chmod 000 s/f' 'mv s $X' \
          'rc=1 s/ s/f=? s/g=2'
    gives "...over an empty directory"            'mkdir s $X/s; echo 1 >s/f; chmod 000 s/f; chmod 710 $X/s' \
          'mv s $X; r=$?; stat -c %a $X/s >m; exit $r' 'rc=1 m=710 s/ s/f=? X/s/'
    # ⛔ GNU leaves the fragment and the old directory under its other name. So did kriya, without the fragment.
    gives "...and with -b the old directory is back" \
          'mkdir s $X/s; echo 1 >s/f; echo 2 >s/g; chmod 000 s/f; echo k >$X/s/k' 'mv -b s $X' \
          'rc=1 s/ s/f=? s/g=2 X/s/ X/s/k=k'
    same  "a symlink that cannot be removed"      'mkdir s; ln -s t s/l; chmod 555 s' 'mv s/l $X'
    same  "a source that cannot be removed"       'mkdir s; echo 1 >s/f; echo old >$X/f; chmod 555 s' 'mv -b s/f $X'
    same  "...a directory"                        'mkdir -p s/d; echo 1 >s/d/f; chmod 555 s' 'mv s/d $X'
fi

gives "a symlink to a directory is not replaced"  'mkdir d o; ln -s ../o d/x; echo x >x' 'mv -f x d' \
      'rc=1 d/ d/x->../o o/ x=x'
gives "...nor when it is the operand"             'mkdir o; ln -s o l; echo x >x' 'mv -f x l' 'rc=1 l->o o/ x=x'
gives "...and -n has nothing to say about one"    'mkdir d o; ln -s ../o d/x; echo x >x' 'mv -n x d' \
      'rc=0 d/ d/x->../o o/ x=x'

# --- special files, by -R ----------------------------------------------------
same  "cp -R of a FIFO"                           'mkfifo p; mkdir d' 'cp -R p d'
same  "cp -a of a tree with one"                  'mkdir s; mkfifo -m 640 s/p; echo x >s/x' \
      'cp -a s d; stat -c %a d/p >m'
same  "cp -Rf of a FIFO over a file"              'mkfifo p; echo x >x' 'cp -Rf p x'
same  "cp -Rn of a FIFO over a file"              'mkfifo p; echo x >x' 'cp -Rn p x'

# --- what the umask and the modes leave --------------------------------------
MODES='mkdir -m 2770 s; echo a >s/a; chmod 4751 s/a; mkdir -m 1777 s/t; mkdir -m 500 s/u; mkfifo -m 666 s/p'
for _o in '' '-p' '--preserve=ownership' '--no-preserve=mode'; do
    for _m in 022 077 0; do
        same "modes under umask $_m, cp -R $_o"   "$MODES" "umask $_m; cp -R $_o s d; stat -c %a d d/* | tr '\n' ' ' >m"
    done
done
same  "a file overwritten keeps its own mode"     'echo a >a; chmod 751 a; echo b >b; chmod 640 b' \
      'cp -f a b; stat -c %a b >m; cp -fp a b; stat -c %a b >n'
# ⛔ The chown takes set-id bits off, and they were put back: a set-id file of the new owner. ⚠ Only root can
# give a file away, so only a run as root, in a container, can fail here.
same  "set-id bits are not put back" \
      'echo a >a; echo b >b; mkdir s d; cp a s/b; cp b d; chown 1:1 a s/b; chmod 4755 b d/b' \
      'cp -f --preserve=ownership a b; cp -Rf --preserve=ownership s/. d; stat -c %a b d/b | tr "\\n" " " >m'
# ⛔ A final mode without search permission was given to a directory before the walk had left it, and
# past 32 levels, where the walk leaves by `..`, the copy stopped there.
DEEP='p=s; for i in 1 2 3 4 5 6 7 8 9 10; do p=$p/d/d/d/d; done; mkdir -p $p; echo x >$p/f'
gives "40 levels under a umask without x"         "$DEEP" \
      'umask 177; cp -R s t; r=$?; chmod -R u+rwx t; find t -type f | wc -l >n; rm -rf s t; exit $r' 'rc=0 n=1'

# --- holes -------------------------------------------------------------------
HOLE='truncate -s 3M h; printf x | dd of=h bs=1 seek=1M conv=notrunc 2>/dev/null'
for _h in "$HOLE" 'truncate -s 3M h' 'truncate -s 3M h; echo x >>h' 'echo x >h; truncate -s 3M h' \
          'truncate -s 1M h; head -c 300000 /dev/urandom >>h; truncate -s 2M h; echo x >>h'; do
    same "a file with holes ($(echo "$_h" | tail -c 22))" "$_h" \
         'cp h g; stat -c "%s %b" g >m; cmp h g && echo ok >o; rm h g'
    same "...by mv, across file systems"          "$_h" 'mv h $X; stat -c "%s %b" $X/h >m; rm $X/h'
done
same  "...over a longer file"                     "$HOLE; head -c 4000000 /dev/zero >g" \
      'cp -f h g; stat -c %s g >m; cmp h g && echo ok >o; rm h g'

# --- a link this command has just made -----------------------------------------
# ⛔ The second `k` was written through the first one's link, into `z`.
_t='mkdir a b d; echo KEEP >z; ln -s ../z a/k; echo B >b/k'
for _o in -Rf -Pf -df -af; do same "cp $_o a/k b/k d, a/k a link" "$_t" "cp $_o a/k b/k d"; done
same "...a link that was there before"        "$_t; ln -s ../z d/k" 'cp -f b/k d'
same "...one that leads nowhere"              'mkdir a b d; ln -s ../z a/k; echo B >b/k' 'cp -Rf a/k b/k d'

# --- the target ---------------------------------------------------------------
same  "several sources, a target that loops"      'echo a >a; echo b >b; ln -s l l' 'cp a b l'
if [ "$(id -u)" != 0 ]; then
    same "a directory that cannot be made"        'mkdir s ro; echo a >s/a; chmod 555 ro' 'cp -R s ro'
    same "an entry that cannot be examined"       'mkdir -p s/n; echo a >s/a; ln -s n/x s/l; chmod 0 s/n' 'cp -RL s d'
    same "...or cannot be examined"               'echo a >a; echo b >b; mkdir -m 0 n' 'cp a b n/d'
    same "...by mv"                               'echo a >a; echo b >b; mkdir -m 0 n' 'mv a b n/d'
    gives "one, and it cannot be examined"        'echo a >a; mkdir -m 0 n' 'cp -f a n/d; mv a n/d' 'rc=1 a=a n/'
fi

printf '%d passed, %d failed, %d skipped (%d total)\n' "$PASS" "$FAIL" "$SKIP" "$((PASS + FAIL))"
[ "$FAIL" -eq 0 ]
