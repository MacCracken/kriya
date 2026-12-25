#!/bin/sh
# smoke-agnos.sh — the agnos build of kriya, run on Linux by scripts/agnos-run.py (1.9.5).
#
# CI compiled this target from 1.3 on and never ran it. The first run found `rm -r`, `cp -R` and `du`
# refusing every directory with something in it, `ls` and `pwd` answering about `/` whatever the
# working directory, `tee -a` writing over the start of the file, `rm -f missing` failing, and
# `find -delete` going through a symlink and emptying what it named.
#
# What is under test is kriya's agnos arm, against the agnos calls as the runner answers them. It is
# not the agnos kernel, which has its own run of kriya in QEMU.
#
# ⛔ Nothing here names `/` or a system path: this arm runs on the machine's own files. The refusals
# of `rm` and `find -delete` are unit tests, on both targets the same code.
#
# Usage: sh scripts/smoke-agnos.sh
#   exit 0 — all pass;  exit 1 — a failure;  exit 0 with a message where it cannot run (not x86-64)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya_agnos"
RUN="$ROOT/scripts/agnos-run.py"
if [ "$(uname -m)" != x86_64 ] || ! command -v python3 > /dev/null; then
    echo "smoke-agnos: SKIPPED — needs x86-64 and python3"
    exit 0
fi
if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build --agnos src/main.cyr build/kriya_agnos" >&2
    exit 1
fi
WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
WORK=$(pwd -P)
LC_ALL=C; TZ=UTC; export LC_ALL TZ
umask 022

PASS=0; FAIL=0
ag() { python3 "$RUN" "$BIN" "$@"; }
# is NAME EXPECTED ACTUAL
is() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1))
    else FAIL=$((FAIL + 1)); printf 'FAIL %s\nexpected:\n%s\ngot:\n%s\n' "$1" "$2" "$3" >&2; fi
}
# run NAME STATUS OUTPUT COMMAND... — standard output and standard error together, and the status.
run() {
    _n=$1; _s=$2; _o=$3; shift 3
    _got=$(ag "$@" 2>&1 < /dev/null); _rc=$?
    is "$_n" "$_s: $_o" "$_rc: $_got"
}

# --- the working directory ---------------------------------------------------------------------
mkdir -p c/etc; echo z > c/z
cd c || exit 1
run "pwd"                          0 "$WORK/c"         pwd
run "realpath of a relative name"  0 "$WORK/c/etc"     realpath etc
run "readlink -f"                  0 "$WORK/c/z"       readlink -f z
run "realpath -s of a file as a directory" 1 "kriya realpath: z/: not a directory" realpath -s z/
run "ls of a file as a directory"  1 "kriya ls: z//: not a directory" ls z//
run "ls lists where it is"         0 "etc
z" ls -1
cd .. || exit 1

# --- names that are not there, or are -----------------------------------------------------------
run "rm -f of a missing file is silent" 0 ""                                          rm -f none
run "rm of a missing file"         1 "kriya rm: none: no such file or directory"      rm none
run "wc of a missing file"         1 "kriya wc: none: no such file or directory"      wc none
run "mkdir of what exists"         1 "kriya mkdir: c: file exists"                    mkdir c
run "mkdir -p of what exists"      0 ""                                               mkdir -p c/etc/a/b
run "mkdir without a parent"       1 "kriya mkdir: no/such: no such file or directory" mkdir no/such
run "cp to a missing directory"    1 "kriya cp: no/z: no such file or directory"      cp c/z no/z
mkdir -p q/z; echo 1 > q/k
run "rmdir of a full directory"    1 "kriya rmdir: q: directory not empty"            rmdir q
run "rmdir -p --ignore-fail-on-non-empty" 0 "" rmdir -p --ignore-fail-on-non-empty q/z
is  "...and it removed the inner one" "k" "$(ls q)"
run "rmdir of a file"              1 "kriya rmdir: q/k: not a directory"              rmdir q/k

# --- links --------------------------------------------------------------------------------------
ln -s old cur
run "ln -s over a name"            1 "kriya ln: cur: file exists"                     ln -s new cur
run "ln -sf replaces a link"       0 ""                                               ln -sf new cur
is  "...with the new target" "new" "$(readlink cur)"
echo x > f1; echo y > f2
run "ln -f replaces a file"        0 ""                                               ln -f f1 f2
is  "...by a hard link" "x" "$(cat f2)"
run "rm removes a dangling link"   0 ""                                               rm cur
mkdir -p out/keep; echo precious > out/keep/f; mkdir tree; ln -s ../out tree/link; echo t > tree/t
run "find -delete does not follow a link" 0 ""                                        find tree -delete
is  "...the link's target is whole" "precious" "$(cat out/keep/f)"
is  "...and the tree is gone" "" "$(ls -d tree 2> /dev/null)"

# --- trees --------------------------------------------------------------------------------------
mkdir -p big/s1/deep big/s2; echo one > big/s1/f; echo two > big/s1/deep/g; ln -s f big/s1/l
run "cp -R"                        0 ""                                               cp -R big copy
is  "...copies every entry" "$(cd big && find . | sort)" "$(cd copy && find . | sort)"
is  "...with the contents" "one two" "$(cat copy/s1/f copy/s1/deep/g | paste -sd' ' -)"
# There is no chmod for the bits the umask took (1.9.5: it was reported, exit 1, for each such directory).
mkdir open775; echo 1 > open775/f; chmod 775 open775
run "cp -R of a directory of mode 775" 0 ""                                           cp -R open775 copy775
is  "du" "$(du -k big | sort -k2)" "$(ag du -k big | sort -k2)"
mkdir -p out2; echo keep > out2/k; ln -s "$WORK/out2" copy/s1/away
run "rm -r"                        0 ""                                               rm -r copy
is  "...removes the tree" "" "$(ls -d copy 2> /dev/null)"
is  "...and not what a link in it names" "keep" "$(cat out2/k)"
mkdir -p up/a; ln -s .. up/a/back; ln -s a up/two
is  "ls -RL stops at a link back up" "$(cd up && ls -RL 2> /dev/null)" "$(cd up && ag ls -RL 2> /dev/null)"
is  "...and says so" "2" "$(cd up && ag ls -RL 2>&1 > /dev/null | grep -c 'not listing already-listed directory')"
rm -r up
run "ls -R" 0 "big:
s1
s2

big/s1:
deep
f
l

big/s1/deep:
g

big/s2:" ls -R1 big
run "grep -r" 0 "big/s1/deep/g:two" grep -r two big
# ⛔ A walk keeps 12 directories open here, and going back up to a closed one it noted `P/child/..` as that one's
# path: with `child` removed nothing under it could be reached, and `rm -r` stopped half done (1.9.5).
p=chain; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do p=$p/$i; done
for u in "rm -r chain" "find chain -delete"; do
    mkdir -p "$p"; for i in "$p" "${p%/*}" "${p%/1[0-9]/*}" chain; do echo x > "$i/f"; done
    run "cp -R of 20 levels" 0 "" cp -R chain chain2
    is  "...is whole" "$(cd chain && find . | sort)" "$(cd chain2 && find . | sort)"
    rm -rf chain2
    # shellcheck disable=SC2086
    run "$u, 20 levels" 0 "" $u
    is  "...and nothing is left" "gone" "$([ -e chain ] || echo gone)"
done
# ⛔ `link/` is the directory the link names. The kernel's lstat answers for the link there: `find link/ -delete`
# removed it, and every other walk saw one entry. And going back up to it must follow it again (1.9.5).
mkdir -p "$p"; for i in "$p" "${p%/1[0-9]/*}" chain; do echo x > "$i/f"; done; ln -s chain lk
run "find link/ -delete is refused" 1 "kriya find: lk/: names a directory through a symlink: -delete refuses it (ADR 0010)" \
    find lk/ -delete
is  "...and the link is there" "chain" "$(readlink lk)"
run "cp -R link/, 20 levels" 0 "" cp -R lk/ lc
is  "...is whole" "$(cd chain && find . | sort)" "$(cd lc && find . | sort)"
is  "find link/" "$(find lk/ | sort)" "$(ag find lk/ | sort)"
is  "find -H link" "$(find -H lk | sort)" "$(ag find -H lk | sort)"
is  "find -L link" "$(find -L lk | sort)" "$(ag find -L lk | sort)"
is  "grep -r link/" "$(grep -r x lk/ | sort)" "$(ag grep -r x lk/ | sort)"
is  "du -a link/" "$(du -ka lk/ | sort)" "$(ag du -ka lk/ | sort)"
rm -rf chain lk lc

# --- modes and appending -------------------------------------------------------------------------
echo t > tool; chmod 755 tool; echo s > sec; chmod 600 sec
ag cp tool tool2; ag cp sec sec2
is "cp keeps the mode of a new file" "755 600" "$(stat -c %a tool2 sec2 | paste -sd' ' -)"
printf 'a\nb\n' > log
is "tee -a prints"  "c" "$(echo c | ag tee -a log)"
is "...and appends" "a b c" "$(paste -sd' ' log)"

# --- file systems: the emulator has an ext2 root and a FAT disk at $AGNOS_FAT ----------------------
mkdir -p fat/d; echo x > fat/f
export AGNOS_FAT="$WORK/fat"
is "df lists what is mounted" "ext2 / vfat $WORK/fat" "$(ag df | awk 'NR > 1 { printf "%s %s ", $1, $6 }' | sed 's/ $//')"
is "...with the file system's size" "$(df -P / | awk 'NR == 2 { print $2 }')" "$(ag df | awk 'NR == 2 { print $2 }')"
is "df of a file, and of a directory" "$WORK/fat /" "$(ag df fat/f . | awk 'NR > 1 { print $6 }' | paste -sd' ' -)"
run "df of a missing file" 1 "kriya df: fat/none: no such file or directory" df fat/none
unset AGNOS_FAT

# --- input and output ---------------------------------------------------------------------------
seq 1 30000 > n
run "tail of a file"               0 "29999
30000" tail -n 2 n
run "tail -c"                      0 "0000"                                           tail -c 5 n
is "tail of a pipe" "30000" "$(cat n | ag tail -n 1)"
is "head leaves the rest"  "a|b" "$( (ag head -n 1; cat) < log | sed -n '1p;2p' | paste -sd'|' -)"
is "sort"  "$(sort n | cksum)" "$(ag sort n | cksum)"
is "sort -o onto its input" "$(sort -r n | cksum)" "$(ag sort -r -o n n; cksum < n)"
# The memory there is decides when `sort` writes to its -T, which is missing here.
awk 'BEGIN { for (i = 0; i < 60000; i++) print (i * 7919) % 60000, "some more of the line" }' > nn
is "sort -S 20% of 1 GiB" "0 $(sort nn | cksum)" \
    "$(o=$(AGNOS_RAM=1073741824 ag sort -S 20% -T nosuch nn 2>&1 > nn.out); echo "$?$o $(cksum < nn.out)")"
is "sort -S 20% of 4 MiB" "2" "$(AGNOS_RAM=4194304 ag sort -S 20% -T nosuch nn > nn.out 2>&1; echo $?)"
is "wc"    "$(wc n log)" "$(ag wc n log)"
# ⚠ No fstat there, so the size of the input is not known and the columns are as wide as for a pipe.
is "wc of the standard input" "$(cat n | wc)" "$(ag wc < n)"

# --- tail -f, and a log that is rotated ----------------------------------------------------------
# rotate NAME EXPECTED OPTION NEW-TEXT — a line, and at once `log` is moved away and NEW-TEXT put in its place
# (`-`: nothing is); then a line in the old one, and one in the new when tail has had time to see it.
# ⛔ The first two are the ones a rotation loses: `last` is written just before the rename, and `old` after it,
# by a program that has yet to reopen its log.
rotate() {
    printf 'one\ntwo\n' > lg
    timeout 20 python3 "$RUN" "$BIN" tail -s 0.1 "$3" -n1 lg > lg.out 2>&1 < /dev/null & _tp=$!
    sleep 0.7; echo last >> lg; mv lg lg.1; [ "$4" = - ] || printf "$4" > lg
    sleep 0.2; echo old >> lg.1; sleep 1.6; echo after >> lg; sleep 1.2
    kill $_tp 2> /dev/null; wait $_tp 2> /dev/null
    is "$1" "$2" "$(head -c 400 lg.out | tr '\n' ';')"
    rm -f lg lg.1
}
_new='kriya tail: lg has been replaced;  following new file;'
rotate "tail -F goes to the new file" "two;last;old;${_new}after;" -F ''
rotate "tail -F, and a longer one"    "two;last;old;${_new}n1;n2;n3;after;" -F 'n1\nn2\nn3\n'
rotate "tail -f stays with the old"   "two;last;old;" -f ''
rotate "tail -f, and nothing in its place" "two;last;old;" -f -
rotate "tail -F, and nothing at first" \
    "two;last;old;kriya tail: lg has become inaccessible: no such file or directory;kriya tail: lg has appeared;  following new file;after;" -F -

# --- a directory above a link ---------------------------------------------------------------------
# ⛔ `link/..` is above what the link names, and same-named files were taken from beside the link.
mkdir -p up/w/tgt up/far/tgt; ln -s ../far/tgt up/w/link
echo FAR > up/far/same; echo NEAR > up/w/same; echo FARIN > up/far/tgt/t; echo NEARIN > up/w/tgt/t
is "cp -R link/.." "tgt/t:FARIN same:FAR" \
    "$(ag cp -R "$WORK/up/w/link/.." "$WORK/up/dst" 2>&1; cd up/dst && echo "tgt/t:$(cat tgt/t) same:$(cat same)")"
is "grep -r in link/.." "$(grep -rh . up/w/link/.. | sort)" "$(ag grep -rh . "$WORK/up/w/link/.." | sort)"
is "du -a link/.." "$(du -a "$WORK/up/w/link/.." | sort)" "$(ag du -a "$WORK/up/w/link/.." | sort)"
run "mkdir -p link/../new" 0 "" mkdir -p "$WORK/up/w/link/../new"
is "...is made where the link leads" "up/far/new" "$(ls -d up/*/new)"
is "touch - is not a file named -" "1 no" "$(ag touch - > /dev/null 2>&1; echo "$? $([ -e ./- ] && echo yes || echo no)")"

# ⚠ A relative name is cleaned as text by the kernel, so `link/../same` is the one beside the link, for every
# program there. ⛔ `realpath` and `ln -r` named the other.
(cd up/w && ag ln -sr same link/../new2)
is "a relative link/../x is one file for all" "NEAR $WORK/up/w/same NEAR" \
    "$(cd up/w && echo "$(ag head link/../same) $(ag realpath link/../same) $(cat new2)")"
for _d in e/.. e/../ e/..// e/../.; do
    rm -rf dn; mkdir -p dn/a dn/d/y dn/e; : > dn/z; ag find "$WORK/dn/$_d" -delete > /dev/null 2>&1
    is "find -delete of ABS/$_d" "" "$(ls -A dn 2> /dev/null)"
done
rm -rf dn; mkdir -p dn/full/x; : > dn/f
is "...the reasons" "1 not a directory;1 not a directory;1 not a directory;0;1 not a directory;1 file exists;" \
    "$(cd dn && for _c in 'touch -c f/' 'readlink -v f/x' 'df f/' 'rmdir --ignore-fail-on-non-empty full/x/..' 'rmdir f/.' 'mkdir f/'; do
        _o=$(ag $_c 2>&1); echo "$? $_o" | sed 's/^\([0-9]*\) .*: /\1 /; s/ $//'; done | tr '\n' ';')"

rm -rf cpp; mkdir -p cpp/d; echo x > cpp/f
for _c in 'cp -p f g' 'cp -a d e' 'cp --preserve=timestamps f h' 'cp -R d i' 'cp f j'; do
    (cd cpp && ag $_c) > cpp.out 2>&1; _r=$?
    echo "$_r $(sed 's/^[^:]*: //' cpp.out)"
done > cpp.all
is "cp -p, -a: what cannot be kept is said once" \
    "1 preserving permissions and times: function not implemented|1 preserving permissions and times: function not implemented|1 preserving times: function not implemented|0 |0 " \
    "$(paste -sd'|' cpp.all)"
is "...and the copies are made" "d e f g h i j" "$(echo $(ls cpp))"

# --- running commands ---------------------------------------------------------------------------
is "xargs passes each argument whole" "[a b][c]" "$(printf 'a b\nc\n' | ag xargs -d '\n' printf '[%s]')"
is "xargs reads on after a command has run" "a b" "$( (echo a; sleep 0.3; echo b) | ag xargs -n1 echo | paste -sd' ' -)"
is "xargs's commands read nothing of it" "done" "$(printf 'a\nb\n' | timeout 20 python3 "$ROOT/scripts/agnos-run.py" "$BIN" xargs sh -c 'cat; echo done')"
is "xargs -I with as many words as fit" "0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 a;1 2 3 4 5 6 7 8 9 10 11 12 13 14 b;" \
    "$(o=$(printf 'a\nb\n' | ag xargs -I{} echo 1 2 3 4 5 6 7 8 9 10 11 12 13 14 {} 2> /dev/null); echo "$? $o" | tr '\n' ';')"
is "xargs -I with one more does not run its input" "1 " \
    "$(o=$(echo id | ag xargs -I{} echo 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 {} 2> /dev/null); echo "$? $o")"
is "xargs with more words than fit runs nothing" "1 " \
    "$(o=$(echo x | ag xargs echo 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 2> /dev/null); echo "$? $o")"
run "mkdir under a file" 1 "kriya mkdir: log/x: not a directory" mkdir log/x
is "xargs waits, and says how it went" "123" "$(echo x | ag xargs false > /dev/null 2>&1; echo $?)"
is "find -exec" "$(find big -type f | sort)" "$(ag find big -type f -exec echo '{}' ';' | sort)"
is "find -exec +" "3" "$(ag find big ! -type d -exec echo '{}' + | wc -w)"
is "env gives the command its environment" "A=1 2" "$(ag env -i 'A=1 2' /usr/bin/env)"
run "env of a missing command"     127 "kriya env: nosuch: no such file or directory" env nosuch

# --- a file named as a directory ----------------------------------------------------------------
# ⛔ The kernel takes `f/` and `f/.` for `f` (scripts/agnos-run.py does as it does): `rm f/` removed the
# file, `mv s f/` replaced it, and `rmdir d/.` removed `d`. Every one is an error on Linux.
_left=''; _ok=''
while read -r _c; do
    rm -rf sl; mkdir -p sl/d sl/e; echo keep > sl/b; echo s > sl/s; ln -s d sl/ld
    (cd sl && ag $_c > /dev/null 2>&1 < /dev/null) && _ok="$_ok, $_c"
    _now=$(cd sl && echo $(find . | sort) "$(cat b)" "$(readlink ld)")
    [ "$_now" = ". ./b ./d ./e ./ld ./s keep d" ] || _left="$_left, $_c: $_now"
done <<'END'
rm b/
rm -r b/.
rm ld/
rmdir d/.
rmdir ld/
find b/ -delete
mv s b/
mv -f s b/
mv s new/
mv b/ new
mv ld/ new
mv d/. new
cp -f s b/
cp s new/
cp b/ new
ln -f s b/
ln b/ new
ln s new/
ln -s s new/
ln -sf s b/
mkdir b/
mkdir -p b/x
mkdir new/.
touch b/
touch new/
tee b/
tee new/
sort -o b/ s
sort -o new/ s
uniq s b/
uniq s new/
sort b/
realpath -s b/x
END
is "a file named as a directory: nothing is made, replaced or removed" "" "$_left"
is "...and every command fails" "" "$_ok"
rm -rf sl; mkdir -p sl/d sl/e; echo q > sl/d/q; ln -s d sl/ld
is "...and a directory may be named so" "0 1 x" \
    "$(cd sl && ag mv d/ new/ && ag mkdir n/ && ag cp -R new/. e/ && ag rm -r new/ && echo "$(ag cat e/q 2> /dev/null; ls | grep -c new) $(ls -d n | wc -l) x")"

if [ "$FAIL" != 0 ]; then echo "$PASS passed, $FAIL failed ($((PASS + FAIL)) total)"; exit 1; fi
echo "$PASS passed, 0 failed ($PASS total)"
