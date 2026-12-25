#!/bin/sh
# smoke-touch.sh — behavioural test for `kriya touch`.
#
# Covers create, update-existing, -a / -m selectivity, -c (no-create)
# semantics, multi-operand exit codes, -t, -r and (since 1.9.3) -d.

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

expect_present() {
    if [ -e "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' missing\n" "$1" "$2" >&2
    fi
}

expect_absent() {
    if [ ! -e "$2" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: '%s' should not exist\n" "$1" "$2" >&2
    fi
}

# --- create ---
expect_exit "touch new"             0 "$BIN" touch new1
expect_present "new1 created"       new1

# Multi-operand create.
expect_exit "touch a b c"           0 "$BIN" touch a b c
expect_present "a"                  a
expect_present "b"                  b
expect_present "c"                  c

# --- update existing (both atime + mtime by default) ---
# Set a known-old time so we can observe the bump.
touch -t 202001010000.00 oldfile
OLD_A=$(stat -c %X oldfile)
OLD_M=$(stat -c %Y oldfile)
expect_exit "touch oldfile"         0 "$BIN" touch oldfile
NEW_A=$(stat -c %X oldfile)
NEW_M=$(stat -c %Y oldfile)
if [ "$NEW_A" -gt "$OLD_A" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL atime did not advance ($OLD_A -> $NEW_A)" >&2; fi
if [ "$NEW_M" -gt "$OLD_M" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL mtime did not advance ($OLD_M -> $NEW_M)" >&2; fi

# --- -a updates atime only ---
touch -t 202001010000.00 afile
OA=$(stat -c %X afile); OM=$(stat -c %Y afile)
expect_exit "touch -a"              0 "$BIN" touch -a afile
NA=$(stat -c %X afile); NM=$(stat -c %Y afile)
if [ "$NA" -gt "$OA" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL -a did not advance atime" >&2; fi
expect_eq "-a left mtime alone"     "$OM" "$NM"

# --- -m updates mtime only ---
touch -t 202001010000.00 mfile
OA=$(stat -c %X mfile); OM=$(stat -c %Y mfile)
expect_exit "touch -m"              0 "$BIN" touch -m mfile
NA=$(stat -c %X mfile); NM=$(stat -c %Y mfile)
expect_eq "-m left atime alone"     "$OA" "$NA"
if [ "$NM" -gt "$OM" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL -m did not advance mtime" >&2; fi

# --- -a -m together updates both (same as default) ---
touch -t 202001010000.00 bothfile
OA=$(stat -c %X bothfile); OM=$(stat -c %Y bothfile)
expect_exit "touch -a -m"           0 "$BIN" touch -a -m bothfile
NA=$(stat -c %X bothfile); NM=$(stat -c %Y bothfile)
if [ "$NA" -gt "$OA" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL -a -m did not advance atime" >&2; fi
if [ "$NM" -gt "$OM" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL -a -m did not advance mtime" >&2; fi

# --- -c (--no-create) ---
# ⛔ THIS ASSERTION WAS WRONG, and so was the comment defending it: it said
# "exit 1 (POSIX says still an error)". POSIX says the opposite —
# "Do not create a specified file if it does not exist. Do not write any
# diagnostic messages concerning this condition." — and GNU exits 0 in silence.
# kriya exited 1 with a diagnostic, against both. Measured, then fixed.
# ⚠ The differential below is the part that keeps it fixed: asserting a bare 0
# would have been just as assertable as the bare 1 that was wrong for years.
expect_exit "touch -c missing exits 0"   0 "$BIN" touch -c gone
expect_eq "...as GNU does"               "$(rc_of touch -c gone2)" \
                                         "$(rc_of "$BIN" touch -c gone3)"
expect_eq "...and says nothing"          "" "$("$BIN" touch -c gone4 2>&1)"
expect_eq "...and creates nothing"       "no" "$([ -e gone ] && echo yes || echo no)"
# ⚠ ONLY THE ABSENCE IS EXCUSED — the condition POSIX forgives is the missing
# file, not a failure to set the times. ⛔ The first attempt at this case used a
# missing file in a read-only directory, which is still ENOENT and so was
# excused exactly as it should be: it asserted the opposite of what it meant and
# failed. An UNSEARCHABLE directory gives EACCES on a file that does exist,
# which is the distinction under test.
if [ "$(id -u)" != 0 ]; then                    # root is refused nothing
    mkdir -p nox && echo x > nox/f && chmod 000 nox
    expect_exit "touch -c does NOT excuse EACCES"  1 "$BIN" touch -c -t 202001010000 nox/f
    expect_eq "...as GNU does"                     "$(rc_of touch -c -t 202001010000 nox/f)" \
                                                   "$(rc_of "$BIN" touch -c -t 202001010000 nox/f)"
    expect_eq "...and says so"                     "1" \
                                                   "$("$BIN" touch -c -t 202001010000 nox/f 2>&1 | grep -c 'permission denied')"
    chmod 700 nox
fi
expect_absent "gone not created"    gone

# Existing file: -c works normally, bumps times.
touch -t 202001010000.00 keeper
OM=$(stat -c %Y keeper)
expect_exit "touch -c existing"     0 "$BIN" touch -c keeper
NM=$(stat -c %Y keeper)
if [ "$NM" -gt "$OM" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL -c on existing did not advance mtime" >&2; fi

# --- errors ---
expect_exit "no operands"           2 "$BIN" touch

# Touch in a non-existent directory fails (ENOENT).
expect_exit "missing parent dir"    1 "$BIN" touch nope/here

# Partial failure: one good, one bad — exit 1, the good one is still
# created. Use a missing-parent case for the bad operand so the
# failure is isolated to that operand (using -c would suppress
# creation invocation-wide).
expect_exit "partial fail"          1 "$BIN" touch nope/parent/bad good1
expect_present "good1 created"      good1

# --- -t STAMP and -r REF (v1.2.5) ---------------------------------------
# ⚠ Both were deferred "until the wider duration/date parser lands in
# lib/chrono.cyr". Checked at pin 6.5.35: chrono has `dt_strptime` but no POSIX
# stamp parser, and `-r` needs no parser at all — just a stat. There was nothing
# upstream to wait for.
#
# ⚠ Compared under TZ=UTC: kriya interprets the stamp as UTC (ADR 0007), so an
# untagged GNU comparison would differ by the local offset, by design.
for st in 202601011200 202601011200.30 2601011200 01011200 197001010000; do
    # ⚠ `|| true` on both: these are bare simple commands under `set -e` with
    # stderr discarded, so a host where either refuses a stamp would abort the
    # whole script silently at this line rather than failing one assertion.
    "$BIN" touch -t "$st" tstamp_k 2>/dev/null || true
    TZ=UTC touch  -t "$st" tstamp_g 2>/dev/null || true
    expect_eq "-t $st matches GNU" \
        "$(TZ=UTC stat -c %y tstamp_g | cut -c1-19)" "$(TZ=UTC stat -c %y tstamp_k | cut -c1-19)"
done
# The century rule: 69-99 -> 19xx, 00-68 -> 20xx (POSIX).
# ⚠ 69 -> 1969 is a PRE-EPOCH (negative time_t) stamp, so this asserts the
# filesystem under $TMPDIR can store and return one. Most can; some cannot
# (several network filesystems clamp at the epoch, and so do a few FUSE
# layers). Probe with GNU first — if GNU cannot store it here either, the
# limitation is the filesystem's and the century rule is untestable, not broken.
"$BIN" touch -t 6901011200 cent_k 2>/dev/null
TZ=UTC touch -t 6901011200 cent_g 2>/dev/null || true
cent_g_year=$(TZ=UTC stat -c %y cent_g 2>/dev/null | cut -c1-10)
if [ "$cent_g_year" = "1969-01-01" ]; then
    expect_eq "-t century rule (69 -> 1969)" "1969-01-01" "$(TZ=UTC stat -c %y cent_k | cut -c1-10)"
else
    echo "skip: this filesystem cannot store a pre-epoch stamp (GNU got '$cent_g_year')"
fi

# Malformed stamps are refused, not silently coerced.
for bad in 202001010000.A0 202001010000.0A 202001010000./0 "" abc 20260101120 202613011200 202601321200 202601012500 202601011260 202601011200.6a; do
    expect_exit "-t rejects [$bad]" 2 "$BIN" touch -t "$bad" tbad
done

# -r REF copies the reference's mtime.
"$BIN" touch -t 202503151030 tref 2>/dev/null
expect_exit "-r REF"              0 "$BIN" touch -r tref tcopy
expect_eq   "-r copied the time"  "$(TZ=UTC stat -c %y tref)" "$(TZ=UTC stat -c %y tcopy)"
expect_exit "-r missing REF -> 1" 1 "$BIN" touch -r no_such_ref tz1
# ⚠ -r and -t together are REFUSED rather than last-one-wins. Silently picking a
# winner between two explicit time sources is the "accepts and lies" shape the
# v1.2.1 sweep removed.
expect_exit "-r with -t refused"  2 "$BIN" touch -r tref -t 202601011200 tz2

# -a / -m stay selective when an explicit time is given.
"$BIN" touch -t 202001010000 tsel 2>/dev/null
"$BIN" touch -m -t 202101010000 tsel 2>/dev/null
expect_eq "-m -t leaves atime alone" "2020-01-01" "$(TZ=UTC stat -c %x tsel | cut -c1-10)"
expect_eq "-m -t sets mtime"         "2021-01-01" "$(TZ=UTC stat -c %y tsel | cut -c1-10)"

# =====================================================================
# -h / --no-dereference — stamp the LINK, not what it points at
# =====================================================================

# ⛔ SKIPPING THE CREATE STEP IS THE WHOLE POINT, not an optimisation. The create
# is `open(O_WRONLY|O_CREAT)`, which FOLLOWS a symlink — so without the skip,
# `touch -h danglinglink` would create the missing TARGET and then stamp it.
rm -rf hh; mkdir hh; cd hh
ln -s missing dang
expect_exit "touch -h on a dangling link"   0 "$BIN" touch -h -t 202001010000 dang
expect_eq "...stamps the LINK"              "1577836800" "$(stat -c %Y dang)"
expect_eq "...and does NOT create the target" "no" "$([ -e missing ] && echo yes || echo no)"
# ⚠ The control: WITHOUT -h the same command creates the target, which is the
# behaviour -h exists to avoid.
rm -f missing
expect_exit "touch (no -h) on a dangling link" 0 "$BIN" touch dang
expect_eq "...DOES create the target"        "yes" "$([ -e missing ] && echo yes || echo no)"
rm -f missing

# A link to an existing file: the link moves, the target does not.
echo x > real
ln -s real good
BEFORE=$(stat -c %Y real)
expect_exit "touch -h on a live link"       0 "$BIN" touch -h -t 201901010000 good
expect_eq "...stamps the link"              "1546300800" "$(stat -c %Y good)"
expect_eq "...and leaves the target alone"  "$BEFORE" "$(stat -c %Y real)"

# ⚠ `-h` NEVER CREATES. GNU errors on a path that is not there at all, and stays
# silent only when `-c` is also given — measured on both.
expect_exit "touch -h on a missing path fails" 1 "$BIN" touch -h -t 202001010000 brandnew
expect_eq "...and creates nothing"           "no" "$([ -e brandnew ] && echo yes || echo no)"
expect_eq "...matching GNU's exit"           "$(rc_of touch -h -t 202001010000 gnew)" \
                                             "$(rc_of "$BIN" touch -h -t 202001010000 knew)"
expect_exit "touch -h -c on a missing path"  0 "$BIN" touch -h -c brandnew2
expect_eq "...and still creates nothing"     "no" "$([ -e brandnew2 ] && echo yes || echo no)"
cd ..

# ⛔ EVERY `-h` CASE ABOVE PASSES `-t`, so the plain form — the one that stamps
# with "now" — was untested, and a mutant breaking only that path would have
# gone unnoticed. ⚠ The fixture stamps the link and the target at DIFFERENT past
# times, so "moved" and "did not move" are distinguishable; with both at "now"
# the assertion holds whatever the code does.
rm -rf hp; mkdir hp; cd hp
echo x > f
touch -t 201001010000 f
ln -s f flink
touch -h -t 200501010000 flink
BL=$(stat -c %Y flink); BT=$(stat -c %Y f)
expect_exit "plain touch -h (no -t)"        0 "$BIN" touch -h flink
expect_eq "...moves the LINK"               "no"  "$([ "$(stat -c %Y flink)" = "$BL" ] && echo yes || echo no)"
expect_eq "...and leaves the target alone"  "$BT" "$(stat -c %Y f)"
# ...and the same for the -a / -m halves, which take a different code path.
touch -h -t 200501010000 flink; touch -t 201001010000 f
expect_exit "touch -h -m"                   0 "$BIN" touch -h -m flink
expect_eq "...still leaves the target"      "$BT" "$(stat -c %Y f)"
cd ..

# ⛔ `-h` REACHES THE REFERENCE TOO. With `-h`, GNU reads the reference LINK's
# own times rather than its target's — and that also makes a DANGLING reference
# legal, which a plain `stat` cannot survive.
rm -rf hr; mkdir hr; cd hr
echo r > ref
touch -t 201501010000 ref
ln -s ref reflink
touch -h -t 200001010000 reflink
echo x > f; ln -s f flink
expect_exit "touch -h -r on a symlink reference" 0 "$BIN" touch -h -r reflink flink
expect_eq "...uses the LINK's own time"          "$(stat -c %Y reflink)" "$(stat -c %Y flink)"
# ⚠ The GNU side gets its own link, stamped from the same reference — the first
# version of this line built two links inside one command substitution and the
# value came back empty, which compares nothing to something.
ln -s f gflink
touch -h -r reflink gflink
expect_eq "...matching GNU"                      "$(stat -c %Y gflink)" "$(stat -c %Y flink)"
ln -s nowhere dangref
ln -s f flink4
expect_exit "touch -h -r with a DANGLING reference" 0 "$BIN" touch -h -r dangref flink4
expect_eq "...matching GNU's exit"               "$(ln -s f flink5; rc_of touch -h -r dangref flink5)" "0"
cd ..

# ⛔ `-r` COPIES BOTH TIMES, and it copied the mtime into both. A single stamp
# value gave the destination an ACCESS time it had never had. Pre-existing, in
# the function this release edits.
rm -rf ra; mkdir ra; cd ra
echo r > ref
touch -a -t 201101010000 ref
touch -m -t 201202020000 ref
echo x > f
expect_exit "touch -r"                      0 "$BIN" touch -r ref f
expect_eq "...copies the reference ATIME"   "$(stat -c %X ref)" "$(stat -c %X f)"
expect_eq "...and the reference MTIME"      "$(stat -c %Y ref)" "$(stat -c %Y f)"
expect_eq "...and the two really differ"    "no" \
          "$([ "$(stat -c %X ref)" = "$(stat -c %Y ref)" ] && echo yes || echo no)"
cd ..

# The introspection interface knows about it.
expect_eq "--help names --no-dereference"   "1" "$("$BIN" touch --help 2>&1 | grep -c -- '--no-dereference')"

# --- 1.9.3: -d STRING, and -r's nanoseconds --------------------------------------
#
# ⭐ GNU's free-form dates (src/lib/datetime.cyr), compared under TZ=UTC with GNU's `stat`, to
# the nanosecond, on files each side stamps. With -r, -d is read relative to the reference's
# times, each of atime and mtime on its own, as GNU's touch reads it.
TZ=UTC touch -d '2020-05-05 05:05:05.123456789' dref
TZ=UTC touch -a -d '2019-01-01 00:00:00.5' dref
tcmp() {   # tcmp LABEL STAT-FORMAT TOUCH-ARGS... (the format names the sides the case sets)
    _l=$1; _f=$2; shift 2
    rm -f dt_g dt_k
    _grc=0; TZ=UTC touch "$@" dt_g 2>/dev/null || _grc=$?
    _krc=0; "$BIN" touch "$@" dt_k 2>/dev/null || _krc=$?
    if [ "$_krc" = 2 ]; then _krc=1; fi
    _gs=$(TZ=UTC stat -c "$_f" dt_g 2>/dev/null) || _gs=""
    _ks=$(TZ=UTC stat -c "$_f" dt_k 2>/dev/null) || _ks=""
    expect_eq "$_l" "$_gs $_grc" "$_ks $_krc"
}
tcmp "touch -d ISO with nanoseconds" '%x|%y'  -d '2024-01-15 10:30:45.987654321'
tcmp "touch -d @0" '%x|%y'                    -d @0
tcmp "touch -d before 1970" '%x|%y'           -d '1969-07-20 20:17'
tcmp "touch -d with a zone" '%x|%y'           -d '2024-01-15 10:30 PST'
tcmp "touch -d relative to a date" '%x|%y'    -d '2024-01-31 +1 month'
tcmp "touch -r copies nanoseconds" '%x|%y'    -r dref
tcmp "touch -r -d '+1 day'" '%x|%y'           -r dref -d '+1 day'
tcmp "touch -r -d '-2 hours'" '%x|%y'         -r dref -d '-2 hours 30 minutes'
tcmp "touch -r -a -d" '%x'            -r dref -a -d '1 day ago'
tcmp "touch -r -m -d" '%y'            -r dref -m -d '1 day ago'
tcmp "touch -r -d absolute" '%x|%y'           -r dref -d 2001-01-01
tcmp "touch -d invalid" '%x|%y'               -d bogus
# ⚠ GNU exits 1 for "times from more than one source"; kriya's usage error is 2.
expect_exit "touch -t with -d refused"     2 "$BIN" touch -t 202401010000 -d 2024-01-01 dt_x
expect_exit "touch -r with -t refused"     2 "$BIN" touch -r dref -t 202401010000 dt_x
expect_exit "touch -d invalid is 2"        2 "$BIN" touch -d bogus dt_x
expect_exit "touch -d TZ=... refused"      2 "$BIN" touch -d 'TZ="UTC" 2024-01-01' dt_x
# -a and -m with -d: the side not named keeps "now"; only the named one is compared.
rm -f dt_a
"$BIN" touch -a -d '2024-01-15 10:00' dt_a || true
expect_eq "touch -a -d sets the atime" "2024-01-15 10:00:00.000000000 +0000" "$(TZ=UTC stat -c %x dt_a 2>/dev/null || true)"
rm -f dt_m
"$BIN" touch -m -d '2024-01-15 10:00' dt_m || true
expect_eq "touch -m -d sets the mtime" "2024-01-15 10:00:00.000000000 +0000" "$(TZ=UTC stat -c %y dt_m 2>/dev/null || true)"
# `-d now` with neither -a nor -m is no date at all, GNU's rule: the times are the kernel's now.
rm -f dt_now
"$BIN" touch -d now dt_now || true
_y=$(TZ=UTC stat -c %Y dt_now 2>/dev/null) || _y=0
_n=$(date +%s)
_d=$((_n - _y))
if [ "$_d" -ge 0 ] && [ "$_d" -le 2 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL touch -d now: $_y vs $_n" >&2; fi

# --- 1.9.5: what is there is stamped, and not opened ----------------------------
# `<exit status> <all it wrote>` of one command.
said() { _rc=0; _said=$("$@" 2>&1) || _rc=$?; printf "%s %s\n" "$_rc" "$_said"; }

# ⛔ EVERY OPERAND WAS OPENED FOR WRITING FIRST, which fails for a directory, a read-only file and a
# program that is running, and waits for ever for a reader on a FIFO.
mkdir adir; mkfifo pipe; echo x > ronly; chmod 444 ronly
for f in adir pipe ronly; do
    expect_eq "touch $f" "0 " "$(said timeout 10 "$BIN" touch -t 200001010000 "$f")"
    expect_eq "...stamps it" "946684800 946684800" "$(stat -c '%X %Y' "$f")"
    expect_eq "...and again, with the time now" "0 " "$(said timeout 10 "$BIN" touch "$f")"
    expect_eq "...which it gets" "yes" "$([ "$(stat -c %Y "$f")" -gt 946684800 ] && echo yes || echo no)"
done
cp "$BIN" kriya
if ./kriya touch -c kriya 2>/dev/null; then
    ./kriya sleep 20 & sleeper=$!
    expect_eq "touch of a running program" "0 " "$(said "$BIN" touch kriya)"
    kill "$sleeper"
fi
echo keep > full; "$BIN" touch full
expect_eq "nothing is truncated" "keep" "$(cat full)"
ln -s made_by_touch dl
expect_exit "touch through a dangling link" 0 "$BIN" touch dl
expect_present "...makes what it names" made_by_touch
expect_eq "a missing name/ is not made" "1 kriya touch: absent/: no such file or directory" "$(said "$BIN" touch absent/)"
if [ "$(id -u)" != 0 ]; then
    mkdir shut; chmod 555 shut
    expect_eq "a directory it may not write to is what it says" "1 kriya touch: shut/x: permission denied" \
        "$(said "$BIN" touch shut/x)"
fi

# --- 1.9.5: `-` is standard output, as in GNU --------------------------------------
"$BIN" touch -t 200001010000 - > onstdout || true
expect_eq "touch - stamps standard output" "946684800" "$(stat -c %Y onstdout)"
expect_absent "...and makes no file of that name" ./-
expect_exit "...closed, it is an error"     1 sh -c "'$BIN' touch - >&-"
expect_exit "...and not with -c"            0 sh -c "'$BIN' touch -c - >&-"
expect_exit "touch ./- is a file"           0 "$BIN" touch ./-
expect_present "...named -"                 ./-
expect_exit "touch ''"                      1 "$BIN" touch ''
expect_exit "touch -c '' is a missing file" 0 "$BIN" touch -c ''

# --- 1.9.5: a -t date that does not exist ---------------------------------------------
# ⛔ THE 30TH OF FEBRUARY WAS THE 2ND OF MARCH, exit 0.
for t in 202302300000 202302290000 210002290000 202404310000 202400100000 202401000000; do
    expect_exit "touch -t $t is refused"    2 "$BIN" touch -t "$t" nodate
done
expect_exit "...before a good one too"      2 "$BIN" touch -t 202302300000 -t 202301010000 nodate
expect_absent "...and makes nothing"        nodate
"$BIN" touch -t 202402291200 leap; "$BIN" touch -t 200002291200 leap2
expect_eq "the 29th of February, in leap years" "1709208000 951825600" "$(stat -c %Y leap leap2 | tr '\n' ' ' | sed 's/ $//')"

# --- 1.9.5: GNU's -f and --time ---------------------------------------------------------
expect_exit "touch -f"                      0 "$BIN" touch -f adir
for w in atime access use; do
    "$BIN" touch -t 200001010000 tw; "$BIN" touch -t 201001010000 --time=$w tw || true
    expect_eq "--time=$w is the access time" "1262304000 946684800" "$(stat -c '%X %Y' tw)"
done
for w in mtime modify; do
    "$BIN" touch -t 200001010000 tw; "$BIN" touch -t 201001010000 --time=$w tw || true
    expect_eq "--time=$w is the modification time" "946684800 1262304000" "$(stat -c '%X %Y' tw)"
done
expect_exit "--time=bogus"                  2 "$BIN" touch --time=bogus tw
expect_exit "a prefix is no word (ADR 0002)" 2 "$BIN" touch --time=acc tw
expect_exit "-t has no empty long name"     2 "$BIN" touch --=200001010000 tw

expect_exit "the first operand fails, the last does not" 1 "$BIN" touch absent/x lastone
expect_present "...and the last is made"    lastone

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
