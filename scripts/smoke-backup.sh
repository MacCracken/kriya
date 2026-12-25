#!/bin/sh
# smoke-backup.sh — `-b` / `--backup` when the backup cannot be made, or would be the wrong one (1.9.5).
#
# A backup is a promise that the old content is still there. ⛔ In 1.9.4 nothing tested that promise
# failing: with "the backup failed, go on" written into cp, mv and ln one at a time the whole suite
# stayed green. Restoring a backup over its original (`cp -b a~ a`) destroyed the backup.
#
# The names a backup gets, and SIMPLE_BACKUP_SUFFIX / VERSION_CONTROL, are in smoke-cp.sh.

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${KRIYA_BIN:-$ROOT/build/kriya}"
[ -x "$BIN" ] || { echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2; exit 1; }
unset SIMPLE_BACKUP_SUFFIX VERSION_CONTROL
export LC_ALL=C

WORK=$(mktemp -d)
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
PASS=0
FAIL=0
SKIP=0
is() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); return; fi
    FAIL=$((FAIL + 1)); printf "FAIL %s: expected '%s', got '%s'\n" "$1" "$2" "$3" >&2
}
# run CMD... : its status in rc, its messages in .e
run() { rc=0; timeout 20 "$@" > /dev/null 2> .e < /dev/null || rc=$?; }
# show DIR : every name in it and what it holds
show() { (cd "$1" && for f in $(ls -A); do printf '%s=%s ' "$f" "$(cat "$f" 2> /dev/null || echo '?')"; done) | sed 's/ $//'; }
new() { chmod -R u+rwx t 2> /dev/null; rm -rf t; mkdir t; echo NEW > t/n; mkdir t/d; echo OLD > t/d/f; }

# --- the directory does not let the old name be moved ---
if [ "$(id -u)" != 0 ]; then
    for c in 'cp -b' 'cp -bf' 'cp --backup=numbered' 'mv -b' 'mv -bf' 'ln -b' 'ln -bf' 'ln -sb' 'ln -sbf'; do
        new; chmod 555 t/d
        run "$BIN" $c t/n t/d/f
        is "$c, no backup possible: the status" 1 "$rc"
        is "$c, no backup possible: a message" yes "$([ -s .e ] && echo yes)"
        is "$c, no backup possible: the old content" 'f=OLD' "$(show t/d)"
        is "$c, no backup possible: the source" NEW "$(cat t/n)"
    done
    new; mkdir t/s; echo NEW > t/s/f; chmod 555 t/d
    run "$BIN" cp -Rb t/s/. t/d
    is 'cp -Rb, no backup possible: the status' 1 "$rc"
    is 'cp -Rb, no backup possible: the old content' 'f=OLD' "$(show t/d)"
else
    SKIP=$((SKIP + 38))
fi

# --- rename(2) fails for another reason ---
F="python3 $ROOT/scripts/fault-run.py"
if [ "$(uname -m)" = x86_64 ] && $F write=4 -- true 2>&1 | grep -q 'never fired'; then
    for c in 'cp -b' 'cp -bf' 'ln -b' 'ln -sbf'; do
        new
        run $F rename=5 -- "$BIN" $c t/n t/d/f
        is "$c, rename is EIO: the status" 1 "$rc"
        is "$c, rename is EIO: the old content" 'f=OLD' "$(show t/d)"
    done
    new
    run $F rename=5 -- "$BIN" mv -b t/n t/d/f
    is 'mv -b, rename is EIO: the status' 1 "$rc"
    is 'mv -b, rename is EIO: both files' 'f=OLD NEW' "$(show t/d) $(cat t/n)"
    # The backup is made, and then what it was made for fails: the old name comes back.
    new
    run $F open@3=28 -- "$BIN" cp -b t/n t/d/f
    is 'cp -b, the new file cannot be made: the status' 1 "$rc"
    is 'cp -b, the new file cannot be made: the old content is there, and no backup' 'f=OLD' "$(show t/d)"
else
    SKIP=$((SKIP + 12)); echo "SKIP: no ptrace here, or not x86-64"
fi

# --- a backup may not be the source ---
for c in 'cp -b' 'mv -b' 'cp -b --suffix=.o'; do
    s='~'
    case $c in *suffix*) s=.o ;; esac
    new; echo OLDER > "t/d/f$s"
    run "$BIN" $c "t/d/f$s" t/d/f
    is "$c of a backup onto its original: the status" 1 "$rc"
    is "$c of a backup onto its original: nothing is lost" "f=OLD f$s=OLDER" "$(show t/d)"
done
new; echo OLDER > t/d/f~
run "$BIN" cp --backup=numbered t/d/f~ t/d/f
is 'cp --backup=numbered of a simple backup' "0 f=OLDER f.~1~=OLD f~=OLDER" "$rc $(show t/d)"

# --- `--backup` alone, which took the next operand for its CONTROL until 1.9.5 ---
for u in 'cp -f' mv 'ln -f'; do
    new; run "$BIN" ${u%% *} --backup $(echo "$u" | sed -n 's/.* //p') t/n t/d/f
    is "$u --backup SRC DST" "0 f=NEW f~=OLD" "$rc $(show t/d)"
    new; run "$BIN" ${u%% *} -f --backup=numbered --backup t/n t/d/f
    is "$u --backup=numbered --backup: the CONTROL stands" "0 f=NEW f.~1~=OLD" "$rc $(show t/d)"
    new; run "$BIN" ${u%% *} -f --backup= t/n t/d/f
    is "$u --backup=: a usage error" "2 f=OLD" "$rc $(show t/d)"
done

# --- numbers go on from the highest, over a gap ---
new; echo 1 > t/d/f.~1~; echo 9 > t/d/f.~9~
run "$BIN" cp --backup=numbered t/n t/d/f
is 'numbered: one more than the highest' "0 f=NEW f.~10~=OLD f.~1~=1 f.~9~=9" "$rc $(show t/d)"
new; echo 1 > t/d/f.~1~; echo 9 > t/d/f.~9~
run "$BIN" cp --backup=existing t/n t/d/f
is 'existing: numbered when there are numbers' "0 f=NEW f.~10~=OLD f.~1~=1 f.~9~=9" "$rc $(show t/d)"

# --- a link that cannot be made leaves the name and the older backup ---
for t in absent t/d; do
    new; echo OLDER > t/d/f~
    run "$BIN" ln -b "$t" t/d/f
    is "ln -b to '$t': the status" 1 "$rc"
    is "ln -b to '$t': the name and its backup" 'f=OLD f~=OLDER' "$(show t/d)"
done

# --- a symbolic link is copied over a file: the backup comes first ---
for c in 'cp -Pb' 'cp -Pbf' 'cp -ab' 'cp -Rb'; do
    new; ln -s n t/l
    run "$BIN" $c t/l t/d/f
    is "$c of a symbolic link" '0 n OLD' "$rc $(readlink t/d/f) $(cat t/d/f~ 2> /dev/null)"
done

# --- a name so long that the backup's does not fit in 255 bytes ---
# It is shortened to end in `~`, and one that fits is not (GNU shortens some of those too). Under `simple`
# there is no other name to take, and it fails, as in GNU.
# long N MODE HAVE : what is there after a `cp -f --backup=MODE` onto a name of N bytes, as `LENGTH:END=TEXT`
long() {
    rm -rf t; mkdir t; name=$(printf "%0$1d" 7); echo NEW > t/n; echo OLD > "t/$name"
    [ "$3" = none ] || echo HAD > "t/$name$3"
    run "$BIN" cp -f --backup="$2" t/n "t/$name"
    got="$rc $(cd t && for f in 0*; do printf '%s:%s=%s ' "${#f}" "$(printf %s "$f" | tail -c 3)" "$(cat "$f")"; done)"
}
while read -r n mode have want; do
    long "$n" "$mode" "$have"
    is "--backup=$mode of a name of $n bytes, $have there" "$want" "${got% }"
done <<'END'
254 simple none 0 254:007=NEW 255:07~=OLD
255 simple none 1 255:007=OLD
254 existing none 0 254:007=NEW 255:07~=OLD
255 existing none 0 255:007=NEW 255:00~=OLD
250 existing .~9~ 0 250:007=NEW 255:10~=OLD 254:~9~=HAD
251 existing .~9~ 0 251:007=NEW 255:~9~=HAD 252:07~=OLD
251 numbered none 0 251:007=NEW 255:~1~=OLD
252 numbered none 0 252:007=NEW 253:07~=OLD
251 numbered .~1~ 0 251:007=NEW 255:~1~=HAD 255:~2~=OLD
255 numbered none 0 255:007=NEW 255:00~=OLD
END
# --- a directory that can be written and not read: the numbers there are found all the same ---
if [ "$(id -u)" != 0 ]; then
    shut() { new; "$@"; chmod 333 t/d; }
    for c in 'cp -bf' 'mv -b' 'ln -bf'; do
        shut sh -c 'echo ONE > t/d/f.~1~; echo TWO > t/d/f.~2~; echo TILDE > t/d/f~'
        run "$BIN" $c t/n t/d/f; chmod 755 t/d
        is "$c into a directory that cannot be read" '0 f=NEW f.~1~=ONE f.~2~=TWO f.~3~=OLD f~=TILDE' "$rc $(show t/d)"
    done
    name=$(printf '%0254d' 7)
    new; echo OLD > "t/d/$name"; echo HAD > "t/d/$name~"; chmod 333 t/d
    run "$BIN" cp --backup=numbered -f t/n "t/d/$name"; chmod 755 t/d
    is "...and a name with no room for a number" "1 $name=OLD $name~=HAD f=OLD" "$rc $(show t/d)"
else
    SKIP=$((SKIP + 4))
fi

for s in x/ /x a/b / x/y/; do
    new; x="$(rc=0; cp -f -b -S "$s" t/n t/d/f 2> /dev/null || rc=$?; echo "$rc $(show t/d)")"
    new; run "$BIN" cp -f -b -S "$s" t/n t/d/f
    is "cp -b -S '$s'" "$x" "$rc $(show t/d)"
done

# --- a backup never takes the place of a file it is not the backup of (1.9.5) ---
# ⛔ A name cut to fit in 255 bytes can be the destination's own, the source's, or any other file's.
A=$(printf '%0254d' 7)
# files : every file by its length, its last byte and its text
files() { (cd t && for f in *; do [ -f "$f" ] && printf '%s:%s=%s ' "${#f}" "$(printf %s "$f" | tail -c 1)" "$(cat "$f")"; done); }
for c in 'ln -b' 'ln -sb' 'cp -b' 'mv -b'; do
    rm -rf t; mkdir t; echo NEW > t/new; echo OLD > "t/$A~"
    (cd t && "$BIN" $c new "$A~") > /dev/null 2>&1; rc=$?
    is "$c onto a 255-byte name that ends in ~" "1 255:~=OLD 3:w=NEW " "$rc $(files)"
done
for c in 'ln -b' 'cp -b' 'mv -b'; do
    rm -rf t; mkdir t; echo SRC > "t/$A~"; echo DST > "t/${A}a"
    (cd t && "$BIN" $c "$A~" "${A}a") > /dev/null 2>&1; rc=$?
    is "$c, the cut name the source's" "1 255:a=DST 255:~=SRC " "$rc $(files)"
    rm -rf t; mkdir t; echo NEW > t/new; echo OTHER > "t/$A~"; echo DST > "t/${A}a"
    (cd t && "$BIN" $c new "${A}a") > /dev/null 2>&1; rc=$?
    is "$c, the cut name another file's" "1 255:a=DST 255:~=OTHER 3:w=NEW " "$rc $(files)"
    rm -rf t; mkdir -p t/s t/d; echo 1 > "t/s/${A}a"; echo 2 > "t/s/${A}b"; echo A > "t/d/${A}a"; echo B > "t/d/${A}b"
    (cd t && "$BIN" $c "s/${A}a" "s/${A}b" d) > /dev/null 2>&1; rc=$?
    is "$c of two names that are cut to one" "1 1 A B" "$rc $(echo $(cat t/d/* | sort))"
done
rm -rf t; mkdir t; echo SRC > "t/$A~"; (cd t && "$BIN" cp -fb "$A~" "$A~") > /dev/null 2>&1; rc=$?
is "cp -fb F F, the cut name F" "1 255:~=SRC " "$rc $(files)"

# ⛔ Nor of a file that the same command has just put there: a number instead, and `simple` refuses.
for c in 'mv -b' 'cp -b' 'ln -b' 'mv --backup=simple' 'cp --backup=simple' 'ln --backup=simple'; do
    rm -rf t; mkdir -p t/a t/d; echo ax~ > t/a/x~; echo ax > t/a/x; echo dx > t/d/x
    (cd t && "$BIN" $c a/x~ a/x d) > /dev/null 2>&1; rc=$?
    case "$c" in *simple) want="1 dx ax~ -" ;; *) want="0 ax ax~ dx" ;; esac
    is "$c a/x~ a/x d" "$want" "$rc $(cat t/d/x t/d/x~ | paste -sd' ' -) $(cat t/d/x.~1~ 2> /dev/null || echo -)"
done
rm -rf t; mkdir -p t/s t/d; for f in x x~ y y~ z z~; do echo "s$f" > "t/s/$f"; done; for f in x y z; do echo "d$f" > "t/d/$f"; done
"$BIN" cp -Rb t/s/. t/d; rc=$?
is "cp -Rb of a tree with x and x~" "0 sx sx~ sy sy~ sz sz~ dx dy dz" "$rc $(cd t/d && echo $(cat x x~ y y~ z z~) $(cat *.~1~ *~~ 2> /dev/null | sort))"
for c in 'ln -b' 'ln -sb'; do
    rm -rf t; mkdir -p t/a t/b t/d; echo af > t/a/f; echo bf > t/b/f; echo ORIG > t/d/f
    (cd t && "$BIN" $c "$PWD/a/f" "$PWD/b/f" d) > /dev/null 2>&1; rc=$?
    is "$c a/f b/f d keeps what was there" "1 af ORIG" "$rc $(cat t/d/f) $(cat t/d/f~)"
done

# ⚠ The backup's name can be the destination's other hard link, and rename(2) then does nothing.
for c in 'mv -b' 'cp -b' 'ln -b' 'ln -sb'; do
    rm -rf t; mkdir t; echo old > t/f; ln t/f t/f~; echo new > t/n
    (cd t && "$BIN" $c n f) > /dev/null 2>&1; rc=$?
    is "$c n f, f~ a hard link of f" "0 new old" "$rc $(cat t/f) $(cat t/f~)"
done
rm -rf t; mkdir t; echo old > t/f; ln t/f t/f~
(cd t && "$BIN" ln -b nope f) > /dev/null 2>&1; rc=$?
is "...and it goes back when the link fails" "1 old old" "$rc $(cat t/f) $(cat t/f~)"

# ⛔ `ln -srb d/f~ d/f` and `ln -sb f~ d/f`: the link was to name the file its own backup replaced.
for c in '-srb d/f~ d/f' '-sb f~ d/f' '-sb ./f~ d/f' '-sb d/f~ d/f'; do
    rm -rf t; mkdir -p t/d; echo old > t/d/f~; echo cur > t/d/f
    (cd t && "$BIN" ln $c) > /dev/null 2>&1; rc=$?
    is "ln $c" "1 cur old" "$rc $(cat t/d/f) $(cat t/d/f~)"
done

# ⛔ `mv -b a/f b/f d`, `b/f` a directory: its backup took the place of the first one's.
rm -rf t; mkdir -p t/a t/b/f t/d; echo af > t/a/f; echo in > t/b/f/in; echo ORIG > t/d/f
(cd t && "$BIN" mv -b a/f b/f d) > /dev/null 2>&1; rc=$?
is "mv -b a/f b/f d, b/f a directory" "1 af ORIG in" "$rc $(cat t/d/f) $(cat t/d/f~) $(cat t/b/f/in)"

# ⛔ `cp -fb f f` copies INTO the backup's name, so that has to be nothing but the backup.
rm -rf t; mkdir t; echo NEW > t/f; echo DATA > t/important; ln -s important t/f~
(cd t && "$BIN" cp -fb f f) > /dev/null 2>&1; rc=$?
is "cp -fb f f, f~ a symlink" "1 DATA" "$rc $(cat t/important)"
rm -rf t; mkdir t; echo NEW > t/f; echo OLD > t/f~; ln t/f~ t/snap
(cd t && "$BIN" cp -fb f f) > /dev/null 2>&1; rc=$?
is "cp -fb f f, f~ with another name" "1 OLD OLD" "$rc $(cat t/snap) $(cat t/f~)"
rm t/snap; (cd t && "$BIN" cp -fb f f) > /dev/null 2>&1; rc=$?
is "...and with none" "0 NEW NEW" "$rc $(cat t/f) $(cat t/f~)"

# ⛔ `mv -b a a/x` cannot work, and cost the older backup.
rm -rf t; mkdir -p t/a; echo X > t/a/x; echo OLDER > t/a/x~
(cd t && "$BIN" mv -b a a/x) > /dev/null 2>&1; rc=$?
is "mv -b a a/x" "1 X OLDER" "$rc $(cat t/a/x) $(cat t/a/x~)"

# --- a symlink to its own directory, named as the directory ---
for c in 'cp -b' 'cp -Rb' 'ln -b' 'ln -sb'; do
    rm -rf t; mkdir -p t/a; echo NEW > t/a/d; ln -s . t/d
    (cd t && "$BIN" $c a/d d) > /dev/null 2>&1; rc=$?
    is "$c a/d d, d -> ." "1 . a d" "$rc $(readlink t/d) $(echo $(ls t))"
done
for c in '-srb d/x~ d/x' '-sb d/x~ d/x' '-b d/x~ d/x'; do
    rm -rf t; mkdir -p t/d; echo C > t/d/x; ln t/d/x t/d/x~; (cd t && "$BIN" ln $c) > /dev/null 2>&1
    is "ln $c, one file" "C" "$(cat t/d/x~)"
done

# --- one name, and a link to the destination ---
# ⛔ A hard link follows `l` (ADR 0003), so it is `f~` that the backup would replace.
rm -rf t; mkdir t; echo F > t/f; echo B > t/f~; ln -s f~ t/l
(cd t && "$BIN" ln -b l f) > /dev/null 2>&1; rc=$?
is "ln -b l f, l -> f~" "1 F B" "$rc $(cat t/f) $(cat t/f~)"
rm -rf t; mkdir t; echo data > t/a; ln t/a t/h; ln -s a t/l
(cd t && "$BIN" ln -P -f l h) > /dev/null 2>&1; rc=$?
is "ln -Pf l h, h another name of what l leads to" "0 data a" "$rc $(cat t/a) $(readlink t/h)"
(cd t && "$BIN" ln -P -f l ./a) > /dev/null 2>&1; rc=$?
is "...and ./a, now the only one" "1 data" "$rc $(cat t/a)"
rm -rf t; mkdir t; echo data > t/a; ln -s a t/l
(cd t && "$BIN" ln -P -f l a) > /dev/null 2>&1; rc=$?
is "ln -Pf l a, l -> a" "1 data" "$rc $(cat t/a)"
(cd t && "$BIN" cp -b l l) > /dev/null 2>&1; rc=$?
is "cp -b l l, l a symlink" "1 a no" "$rc $(readlink t/l) $([ -e t/l~ ] && echo yes || echo no)"
rm -rf t; mkdir -p t/t t/w; echo x > t/t/x; ln -s ../t t/w/e
(cd t/w && "$BIN" cp -RL -b e .) > /dev/null 2>&1; rc=$?
is "cp -RL -b link ." "1 ../t e" "$rc $(readlink t/w/e) $(ls t/w)"

echo "smoke-backup: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" = 0 ]
