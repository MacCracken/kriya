#!/bin/sh
# smoke-shared.sh — what src/lib/ does for every utility, seen from one or two of them (1.9.5).
#
# Each case is a defect that a review of the shared code found, and that no utility's own script would
# have looked for: the option reader, the command starter, the standard descriptors.

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${KRIYA_BIN:-$ROOT/build/kriya}"
[ -x "$BIN" ] || { echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2; exit 1; }
export LC_ALL=C TZ=UTC

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
PASS=0
FAIL=0
SKIP=0
is() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL $1: expected '$2', got '$3'" >&2; fi
}
# run CMD...: its output on one line, then its status.
run() { _o=$("$@" 2>&1); _r=$?; printf '%s|%s' "$(printf '%s' "$_o" | tr '\n' ' ')" "$_r"; }

# --- the option reader ---
printf 'a\na\nb\n' > in
is "an optional value: the last one counts" "$(uniq --group=prepend --group in | od -c)" \
    "$("$BIN" uniq --group=prepend --group in | od -c)"
is "--=x is not --" "kriya wc: error: unknown option '--=x'|2" "$(run "$BIN" wc --=x)"
is "--help=X, X quoted" "kriya wc: error: unknown --help format 'j'$'\\n''x'; valid formats: json|2" \
    "$(run "$BIN" wc "--help=j
x")"
# 1.5 MB of patterns, each in the same word as its option, are thirty tokens and not three million.
big=$(printf '%0100000d' 0)
set --
while [ $# -lt 15 ]; do set -- "$@" "-e$big"; done
(ulimit -v 60000; exec "$BIN" grep -c "$@" in > o1 2>&1)
is "long attached values in 60 MB" "1|0" "$?|$(cat o1)"
big=$(printf '%s' "$big" | tr 0 l)
set --
while [ $# -lt 15 ]; do set -- "$@" "-$big"; done
(ulimit -v 40000; exec "$BIN" wc "$@" in > o1 2>&1)
is "no memory for the options is an error and not a crash" "1" "$([ $? -lt 126 ] && echo 1)"

# --- the command starter ---
printf 'echo script "$@"\n' > noshebang
chmod +x noshebang
is "env: a script without #!"        "script a b|0" "$(run "$BIN" env ./noshebang a b)"
is "xargs: a script without #!"      "script a b|0" "$(echo a b | run "$BIN" xargs ./noshebang)"
is "find -exec: a script without #!" "script in|0"  "$(run "$BIN" find in -exec ./noshebang {} \;)"
long=$(printf '%0300d' 0)
is "a PATH entry with a name too long" "0" "$(PATH="/$long:$PATH" "$BIN" env true; echo $?)"
is "a PATH entry past PATH_MAX" "0" "$(PATH="/$(printf '%05000d' 0):$PATH" "$BIN" env true; echo $?)"
is "SIGCHLD ignored by the parent" "123" "$( (trap '' CHLD; seq 3 | "$BIN" xargs -n1 sh -c 'exit 3'; echo $?) )"

# A walk holds directories open; the command starter needs two descriptors more.
mkdir -p t/a/b/c/d/e/f/g/h/i/j/k/l
for n in 7 8 9; do
    for how in '-exec true ;' '-execdir true ;' '-exec true {} +'; do
        # ⚠ The files first: dash keeps a copy of each descriptor it redirects at 10 or above.
        # shellcheck disable=SC2086
        (exec > o1 2> o2 < /dev/null; ulimit -n $n; exec "$BIN" find t $how -print)
        is "find $how with $n descriptors" "0 13 0" "$? $(wc -l < o1) $(wc -c < o2)"
    done
done

# --- the standard descriptors ---
is "tee, standard output closed" "x" "$(echo x | "$BIN" tee o1 >&- 2> /dev/null; cat o1)"
# Without a /dev there is no /dev/null to hold the place. An unprivileged user namespace gives a root of one's own.
mkdir root
cp "$BIN" root/kriya
if unshare -r chroot root /kriya true 2> /dev/null; then
    is "tee, standard output closed, no /dev" "x" \
        "$(echo x | unshare -r chroot root /kriya tee o >&- 2> /dev/null; cat root/o)"
    is "tee, standard error closed, no /dev" "x" \
        "$(echo x | unshare -r chroot root /kriya tee o /none/o 2>&- > /dev/null; cat root/o)"
    is "wc, standard input closed, no /dev" "1" "$(unshare -r chroot root /kriya wc -l <&- > /dev/null 2>&1; echo $?)"
else
    SKIP=$((SKIP + 3))
    echo "SKIP a root without /dev: no user namespaces here"
fi

# --- a backup where the directory cannot be read ---
# ⛔ The numbers in use were read from it, and a directory that may be written and not listed failed the whole
# command. It counts as one without numbered backups, as in GNU. (Root reads everything.)
if [ "$(id -u)" != 0 ]; then
    for how in 'cp -b s bd/f' 'cp --backup=numbered s bd/f' 'mv -b s bd/f' 'ln -b s bd/f' 'ln -sb s bd/f'; do
        rm -rf bd; mkdir bd; echo F > bd/f; echo S > s; chmod 300 bd
        # shellcheck disable=SC2086
        "$BIN" $how > o1 2>&1; r=$?; chmod 700 bd
        is "$how, an unreadable directory" "0 F" "$r $(cat bd/f~ bd/f.~1~ 2> /dev/null)"
    done
fi
echo F > hf; echo G > hg; ln hg hf~
is "ln -b of a file that is also the old backup" "0 G F" "$("$BIN" ln -b hg hf > o1 2>&1; echo $?) $(cat hf) $(cat hf~)"
rm -rf bt bu; mkdir -p bt bu; p=bt; q=bu/bt; mkdir -p $q; i=0
while [ $i -lt 45 ]; do echo S > $p/f; echo F > $q/f; p=$p/d; q=$q/d; mkdir $p $q; i=$((i + 1)); done
sh -c 'exec > o1 2>&1; ulimit -n 40; exec "$1" cp -Rb bt bu' sh "$BIN"
is "cp -Rb, 40 descriptors, 45 levels" "0 45" "$? $(find bu -name 'f~' | wc -l | tr -d ' ')"

# --- `-delete` through a link in the middle of its operand (ADR 0010 is about one at the end) ---
for o in link/../x link/../x/y link/../sub/ ./link/../x/; do
    rm -rf mid; mkdir -p mid/other/sub mid/other/x/y mid/x/keep; ln -s other/sub mid/link
    (cd mid && "$BIN" find "$o" -delete > ../o1 2>&1); r=$?
    is "find $o -delete" "0 gone kept" "$r $([ -e "mid/$o" ] || echo gone) $([ -d mid/x/keep ] && echo kept)"
done
for o in link/ link/. link/.. ./link/../ link//; do
    rm -rf mid; mkdir -p mid/other/sub/z mid/x/keep; ln -s other/sub mid/link
    (cd mid && "$BIN" find "$o" -delete > ../o1 2>&1); r=$?
    is "find $o -delete is refused" "1 kept" "$r $([ -d mid/other/sub/z ] && [ -L mid/link ] && echo kept)"
done

# --- `find . -delete` where the way to it cannot be looked up ---
if [ "$(id -u)" != 0 ]; then
    mkdir -p shut/a/b/c; : > shut/a/b/f
    (cd shut/a/b && chmod 0 "$WORK/shut" && "$BIN" find . -mindepth 1 -delete > "$WORK/o1" 2>&1); r=$?; chmod 700 shut
    is "find . -delete below a directory that is shut" "0 " "$r $(ls shut/a/b)"
fi
(p=1; mkdir far; cd far; while [ $p -le 22 ]; do n=$(printf "%0200d" $p); mkdir "$n"; cd -P "./$n" 2> /dev/null || exit 1; p=$((p + 1)); done
 : > f; mkdir "$(printf '%0200d' 0)"; "$BIN" find . -mindepth 1 -delete) > o1 2>&1
is "find . -delete near PATH_MAX" "0 " "$? $(cat o1)"

# --- `/` mounted below what is deleted ---
# ⛔ `find a -delete` went into it and emptied it, as `rm -r a` did (smoke-rm.sh has that half). Here `/` is a
# directory of this test, in a chroot in a namespace of its own.
if unshare -Urm ./root/kriya true 2> /dev/null; then
    for how in 'find /a -delete' 'find /a -depth -name * -delete' 'rm -r /a' 'mv /a /other/a'; do
        rm -rf fake; mkdir -p fake/a/b fake/a/c fake/other fake/tmp
        : > fake/precious; : > fake/a/c/f; cp "$BIN" fake/kriya
        # shellcheck disable=SC2016
        unshare -Urm sh -c 'mount --bind "$1" "$1/a/b" && mount -t tmpfs none "$1/other" || exit 99
            r=$1; shift; set -f; exec chroot "$r" /kriya $1' sh "$WORK/fake" "$how" < /dev/null > o1 2>&1
        is "$how, / mounted at /a/b: fails, and / is whole" "1 kept" "$? $([ -e fake/precious ] && [ -e fake/kriya ] && echo kept)"
    done
    # ⛔ `mv` copied all of `/` and then would not remove it (1.9.5). Refused first, the source is whole.
    is "mv /a, / mounted at /a/b: said, and nothing moved" "kriya mv: refusing to operate on '/a/b' f" \
        "$(head -n 1 o1) $(ls fake/a/c)"
else
    SKIP=$((SKIP + 5))
    echo "SKIP / mounted below an operand: no user namespaces here"
fi

echo
echo "smoke-shared: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
