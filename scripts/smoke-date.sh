#!/bin/sh
# smoke-date.sh — behavioural test for `kriya date`.
#
# Compares output cell-by-cell against GNU `date` for each shipped
# strftime specifier and convenience format, under TZ=UTC + LC_ALL=C
# (kriya date defaults to UTC at v0.7.0; local tzfile parsing defers).
# Stamps are sampled in-process so kriya and GNU agree on the second
# they print — we capture epoch seconds once and feed both via -d
# (GNU) / +%s comparison (kriya) where possible.

set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

# Force deterministic locale + UTC for GNU `date`.
export LC_ALL=C
export TZ=UTC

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

expect_exit() {
    name=$1
    expected=$2
    shift 2
    rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

# For each format, run kriya AND GNU back-to-back twice. Accept if the
# 1st kriya output equals the 1st GNU output OR the 2nd (handles the
# second-boundary race).
check_parity() {
    name=$1
    fmt=$2
    # ⛔ THE ORDER IS LOAD-BEARING AND USED TO BE WRONG. This ran kriya first,
    # then GNU twice, and accepted `k == g1 || k == g2`. Time only moves
    # forward: if k differs from g1 then g1 is already at or past kriya's
    # second, and g2 >= g1 — so `k == g2` was unreachable and the "handles the
    # second-boundary race" fallback never once fired. Bracketing kriya BETWEEN
    # two GNU readings is the mitigation that actually works: if the second
    # ticks during the run, kriya's value matches whichever side of the
    # boundary it landed on.
    # ⚠ kriya's status is CAUGHT: under `set -e` a refusal (exit 1) here
    # aborted the whole script with no summary line, which a mutant found.
    g1=$(date "+$fmt")
    k1=$("$BIN" date "+$fmt" 2>/dev/null) || k1="(kriya exit $?)"
    g2=$(date "+$fmt")
    if [ "$k1" = "$g1" ]; then
        PASS=$((PASS + 1))
    else
        if [ "$k1" = "$g2" ]; then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            printf "FAIL %s:\nfmt:      '%s'\nkriya:    '%s'\nGNU(1):   '%s'\nGNU(2):   '%s'\n" "$name" "$fmt" "$k1" "$g1" "$g2" >&2
        fi
    fi
}

# --- Default output (no operand) ---
check_parity "default" "%a %b %e %H:%M:%S %Z %Y"

# --- Date-component specifiers ---
check_parity "%Y year-4"        "%Y"
check_parity "%y year-2"        "%y"
check_parity "%m month-2"       "%m"
check_parity "%d day-2"         "%d"
check_parity "%e day-sp"        "%e"
check_parity "%j day-of-year"   "%j"
check_parity "%u weekday-mon"   "%u"
check_parity "%w weekday-sun"   "%w"

# --- Time-component specifiers ---
check_parity "%H hour-24"       "%H"
check_parity "%I hour-12"       "%I"
check_parity "%M minute"        "%M"
check_parity "%S second"        "%S"
check_parity "%p AM/PM"         "%p"
check_parity "%P am/pm"         "%P"

# --- Name specifiers ---
check_parity "%a short wkday"   "%a"
check_parity "%A full wkday"    "%A"
check_parity "%b short month"   "%b"
check_parity "%h alias %b"      "%h"
check_parity "%B full month"    "%B"

# --- Timezone specifiers ---
check_parity "%Z tz name"       "%Z"
check_parity "%z tz offset"     "%z"

# --- Composite specifiers ---
check_parity "%T H:M:S"         "%T"
check_parity "%R H:M"           "%R"
check_parity "%D US date"       "%D"
check_parity "%F ISO date"      "%F"

# --- Mixed format strings ---
check_parity "ISO datetime"     "%Y-%m-%dT%H:%M:%SZ"
check_parity "wkday H:M:S YYYY" "%a %b %e %H:%M:%S %Y"
check_parity "intermixed"       "Today is %A %B %e, %Y. Time: %T"

# --- Escape specifiers ---
check_parity "%n newline"       "before%nafter"
check_parity "%t tab"           "before%tafter"
check_parity "%% literal"       "100%%done"

# --- Unknown specifiers: both kriya and GNU emit as-is. ---
check_parity "%@ unknown"       "%@"
check_parity "%! unknown"       "%!"

# --- %s epoch (parity within 1 second) ---
k_s=$("$BIN" date +%s)
g_s=$(date +%s)
diff=$((g_s - k_s))
# ⚠ ABSOLUTE difference. This was `diff >= 0 && diff <= 1`, i.e. one second wide
# in ONE direction only, which goes red without any kriya defect if the clock
# steps backwards between the two invocations (chronyd/systemd-timesyncd do step
# on a CI runner that has just booted) or if kriya is descheduled across a
# second boundary. Neither says anything about `date`.
d=$((g_s - k_s))
if [ "$d" -lt 0 ]; then d=$((0 - d)); fi
if [ "$d" -le 2 ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL %s epoch parity: kriya=$k_s GNU=$g_s diff=$diff" >&2
fi

# --- %N ns: nine digits of the clock since 1.9.3 (nine zeros before) ---
_n=$("$BIN" date +%N)
case "$_n" in
    [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL %N is nine digits: '$_n'" >&2 ;;
esac
_n2=$("$BIN" date +%N)
if [ "$_n" != "$_n2" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL %N moves: $_n twice" >&2; fi

# --- -u no-op (default IS UTC) ---
out1=$("$BIN" date -u +%Z)
out2=$("$BIN" date +%Z)
expect_eq "-u no-op (kriya default UTC)" "$out1" "$out2"
expect_eq "-u prints UTC" "UTC" "$out1"

# --- --utc / --universal long forms ---
expect_exit "--utc accepted"        0 "$BIN" date --utc
expect_exit "--universal accepted"  0 "$BIN" date --universal

# --- Exit codes / usage ---
expect_exit "stray operand"         2 "$BIN" date hello
expect_exit "unknown short"         2 "$BIN" date -X
expect_exit "unknown long"          2 "$BIN" date --bogus
expect_exit "lone dash"             2 "$BIN" date -

# --- the format language (1.9.5) ---
# ⭐ src/lib/strftime.cyr is GNU's formatter, so every directive is compared BYTE FOR BYTE: every
# letter and some marks, under every flag, widths, modifiers and colons, at instants round a new
# year, before year 0 and past 9999. Until 1.8.5 `date +%-d` printed `%-d` at exit 0, and until
# 1.9.5 it was refused; scripts/difffuzz-strftime.py is the random half.
_gv=$(date --version | sed -n '1s/.* \([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
_new=1
if [ "${_gv% *}" -eq 9 ] && [ "${_gv#* }" -lt 12 ]; then _new=0; fi
# ⚠ GNU 9.12 CHANGED TWO THINGS: `O` stopped being the C library's (`%-Od` was `03`, `%Oq` was
# text), and `%D` stopped handing `_` and `-` to its year (`02/03/ 1`). kriya answers as 9.12
# does, so on an older GNU those lines are left out here and asserted outright below.
_convs='a b c d e f g h i j k l m n o p q r s t u v w x y z A B C D E F G H I J K L M N O P Q R S T U V W X Y Z + @ ! : ; , . ?'
_table() {   # _table TIME PREFIX COMMAND...: one line per directive, `%DIRECTIVE<tab>output|`
    _t=$1; _p=$2; shift 2
    set -f
    _f=
    for _c in $_convs; do _f="$_f%$_p$_c	%$_p$_c|
"; done
    # The first copy is named with its `%` doubled, so that it prints as text.
    _f=$(printf '%s' "$_f" | sed 's/^%/%%/')
    set +f
    "$@" -d "@$_t" "+$_f" 2>&1 || echo "exit $?"
}
_older() { if [ "$_new" = 1 ]; then cat; else grep -avE '^%[^	]*O[A-Za-z]	|^%[^	]*[_-][^	]*D	'; fi; }
_sweeps=0
for _t in 981173106.120000000 1230768000 1262304000.000000001 -99999999999.5 -62200000000 253402300800; do
    for _p in '' _ - 0 '^' '#' + 10 _10 -10 010 '^10' '#10' +10 +5 +6 3 _3 +3 1 00 E O _E -O 10E 10O '^E' \
              '#O' '^#' '#^' _- -_ 0_ +^ :: : ::: 10: _10:: -::: +10::; do
        _g=$(_table "$_t" "$_p" date | _older)
        _k=$(_table "$_t" "$_p" "$BIN" date | _older)
        expect_eq "every directive under '%$_p' at @$_t" "$_g" "$_k"
        _sweeps=$((_sweeps + 1))
    done
done
expect_eq "the sweep covered what it claims" "252" "$_sweeps"
# kriya's answers where the versions differ, at one instant.
_at() { "$BIN" date -d @981173106.12 "+$1"; }
expect_eq "%_D: the year keeps its zero (9.12)"  "02/03/01"   "$(_at %_D)"
expect_eq "%-D: likewise"                        "02/03/01"   "$(_at %-D)"
expect_eq "%-Od is %-d (9.12)"                   "3"          "$(_at %-Od)"
expect_eq "%10Od pads with zeros (9.12)"         "0000000003" "$(_at %10Od)"
expect_eq "%Oq %OY are numbers (9.12)"           "1 2001"     "$(_at '%Oq %OY')"
# The answers a reader can check by eye, so that a sweep that compared nothing would not hide them.
expect_eq "flags"         "3| 3|03|SAT|am|+0"         "$(_at '%-d|%_d|%0e|%^a|%#p|%-z')"
expect_eq "widths"        "0003|   3|  2001-02-03|    AM" "$(_at '%4d|%4e|%_12F|%6p')"
expect_eq "weeks"         "05|2001|01|04|05|6"        "$(_at '%V|%G|%g|%U|%W|%u')"
expect_eq "colons"        "+00:00|+00:00:00|+00|%::d" "$(_at '%:z|%::z|%:::z|%::d')"
expect_eq "nanoseconds"   "120000000|120|12       |120000000" "$(_at '%N|%3N|%_N|%-N')"
expect_eq "locale forms"  "Sat Feb  3 04:05:06 2001|02/03/01|04:05:06|04:05:06 AM" "$(_at '%c|%x|%X|%r')"
expect_eq "an ISO week in the year after" "2009-W01-1|2008" "$("$BIN" date -d 2008-12-29 '+%G-W%V-%u|%Y')"
expect_eq "...and in the year before"     "2009-W53-5|2010" "$("$BIN" date -d 2010-01-01 '+%G-W%V-%u|%Y')"
# A directive cut short by the end of the format. ⛔ `%_` AT THE END READ PAST THE FORMAT until
# 1.8.5: `date '+a%_' -u` printed `a%_`, a NUL, then `-u`. So the `-u` goes AFTER the format here:
# with nothing behind it the bytes past the NUL were NUL too, and the overrun did not show.
for _f in % a%- a%_ a%E a%: a%^ a%10 a%_10 a%010 a%5% a%5%d %%%d %%-N %; do
    expect_eq "cut short: '$_f'" "$(date -d @5 "+$_f" -u | od -An -c)" "$("$BIN" date -d @5 "+$_f" -u | od -An -c)"
done
# Wider than the 4,096 bytes padding is written in, either side of the 64 that a short one is, and a
# field that starts near the end of a buffer.
_long=$(printf '%4090s' '' | tr ' ' x)
for _f in '%66d|%67d|%_66d|%_67d' %5000d %_9000F "$_long%F" "$_long%5000Y|" "$_long$_long"; do
    expect_eq "wide output ($(printf %.12s "$_f")...)" "$(date -d @5 "+$_f" | cksum)" "$("$BIN" date -d @5 "+$_f" | cksum)"
done
# ⚠ A width that does not fit is GNU's `fprintftime error`: what came before it, a newline, exit 1.
rc=0; out=$("$BIN" date -d @5 '+a%99999999999999999999d' 2>/dev/null) || rc=$?
expect_eq "a width past 2^63 exits 1" "1 a" "$rc $out"
# ...and one that fits, but not on the disk, ends at the first write that fails.
rc=0; timeout 5 "$BIN" date -d @5 '+%9999999999999d' > /dev/full 2>/dev/null || rc=$?
expect_eq "a ten-terabyte field stops with the disk" "1" "$rc"

# --- 1.9.5: -I, -R, --rfc-3339 ---
D195="2024-01-15 10:30:45.123456789"
for _o in -I -Idate -Ihours -Iminutes -Iseconds -Ins -Is -Im --iso-8601 --iso-8601=ns --iso-8601=h -R \
          --rfc-email --rfc-2822 --rfc-822 --uct --rfc-3339=date --rfc-3339=seconds --rfc-3339=ns --rfc-3339=s; do
    expect_eq "date $_o" "$(date -d "$D195" "$_o")" "$("$BIN" date -d "$D195" "$_o")"
done
expect_eq "-uIseconds: a cluster ends at -I's value" "2024-01-15T10:30:45+00:00" "$("$BIN" date -uIseconds -d "$D195")"
# ⚠ GNU through 9.7 refuses two ("multiple output formats specified"); 9.12 takes the last.
expect_eq "the last of them wins"  "$(date -d "$D195" -Ih)" "$("$BIN" date -d "$D195" -R -Ih)"
expect_eq "...whichever it is"     "$(date -d "$D195" -R)" "$("$BIN" date -d "$D195" -Ih -R)"
# ⚠ -I's value is only ever attached: the next argument is its own.
expect_eq "-I does not take the next argument" "2024-01-15" "$("$BIN" date -I -d "$D195")"
expect_exit "-I with a bad FMT"            2 "$BIN" date -Ibogus
# GNU takes any prefix; ADR 0002 wants the word, and `h`, `m`, `s` are words of their own here.
expect_exit "-I with half a word"          2 "$BIN" date -Isec
expect_exit "...even when a later one wins" 2 "$BIN" date -Ibogus -Idate
expect_exit "--rfc-3339 with a bad FMT"    2 "$BIN" date --rfc-3339=hours
expect_exit "--rfc-3339 needs one"         2 "$BIN" date --rfc-3339
expect_exit "a named format and a +FORMAT" 2 "$BIN" date -R +%F
expect_exit "two +FORMATs"                 2 "$BIN" date +%F +%T
expect_eq "...and the second is named" "kriya date: error: extra operand '+%T'" "$("$BIN" date +%F +%T 2>&1 || true)"

# --- 1.9.5: -r FILE ---
DT195=$(mktemp -d)
trap 'rm -rf "$DT195"' EXIT
touch -d '1999-12-31 23:59:59.987654321' "$DT195/ref"
ln -s ref "$DT195/link"
for _o in "-r" "--reference"; do
    expect_eq "date $_o FILE" "$(date $_o "$DT195/ref" +%F_%T.%N)" "$("$BIN" date $_o "$DT195/ref" +%F_%T.%N)"
done
expect_eq "-r follows a link" "1999" "$("$BIN" date -r "$DT195/link" +%Y)"
expect_eq "-r with -R"        "$(date -Rr "$DT195/ref")" "$("$BIN" date -Rr "$DT195/ref")"
expect_exit "-r of nothing"   1 "$BIN" date -r "$DT195/absent"
expect_exit "-r and -d"       2 "$BIN" date -r "$DT195/ref" -d now
expect_exit "-r and -f"       2 "$BIN" date -r "$DT195/ref" -f "$DT195/ref"

# --- 1.9.5: -f FILE ---
printf '2024-01-15\n\n@86400\nbogus\n1 Jan 2000 10:00\n@99999999999999999\n@7' > "$DT195/dates"
_g=$(date -f "$DT195/dates" '+%F %T' 2>/dev/null) || true
rc=0; _k=$("$BIN" date -f "$DT195/dates" '+%F %T' 2>/dev/null) || rc=$?
# ⚠ GNU 9.4 writes no line for a time that is out of range; 9.6 and later end it.
if [ "${_gv% *}" -gt 9 ] || [ "${_gv#* }" -ge 6 ]; then
    expect_eq "-f: every line, bad ones apart, the last without a newline" "$_g" "$_k"
else
    expect_eq "-f: every line, bad ones apart, the last without a newline" "$_g" "$(printf '%s\n' "$_k" | sed '/^$/d')"
fi
expect_eq "-f: a bad line is exit 1" "1" "$rc"
expect_eq "...and is named" "kriya date: bogus: invalid date" \
    "$("$BIN" date -f "$DT195/dates" 2>&1 >/dev/null | head -1)"
expect_eq "-f -" "1970-01-02" "$(echo @86400 | "$BIN" date -f - +%F)"
expect_eq "-f of an empty file prints nothing" "0" "$("$BIN" date -f /dev/null | wc -c)"
expect_exit "-f of an empty file"  0 "$BIN" date -f /dev/null
expect_exit "-f of nothing"        1 "$BIN" date -f "$DT195/absent"
expect_exit "-f of a directory"    1 "$BIN" date -f "$DT195"
# A line longer than the 64 KiB read buffer, and lines that straddle it.
{ printf '2024-01-15 ('; printf '%70000s' '' | tr ' ' c; printf ')\n@1\n'; } > "$DT195/long"
expect_eq "-f: a 70,000-byte line" "$(date -f "$DT195/long" +%s)" "$("$BIN" date -f "$DT195/long" +%s)"
awk 'BEGIN { for (i = 0; i < 20000; i++) printf "@%d\n", i * 86400 }' > "$DT195/many"
expect_eq "-f: 20,000 lines" "$(date -f "$DT195/many" +%F | cksum)" "$("$BIN" date -f "$DT195/many" +%F | cksum)"
# ⭐ An answer comes before more input is waited for, so a program can write a line and read one.
mkfifo "$DT195/in" "$DT195/out"
timeout 10 "$BIN" date -f "$DT195/in" +%F > "$DT195/out" &
exec 8< "$DT195/out" 7> "$DT195/in"       # in this order: each open waits for the other side
echo @86400 >&7
_a1=; read -r _a1 <&8 || true
echo @172800 >&7
_a2=; read -r _a2 <&8 || true
exec 7>&- 8<&-
wait
expect_eq "-f: line by line through a pipe" "1970-01-02 1970-01-03" "$_a1 $_a2"

# --- 1.9.3: -d STRING, GNU's free-form dates -------------------------------------
#
# ⭐ src/lib/datetime.cyr ports gnulib's parse_datetime rule for rule. Every string below has an
# answer that does not depend on the moment it is asked, so it is compared byte for byte, with
# its nanoseconds, against GNU under TZ=UTC. A refusal is GNU's 1 and kriya's 2 (ADR 0008).
# scripts/difffuzz-date.py is the random half, including the strings that depend on now.
dcmp() {   # dcmp STRING
    _g=$(date -d "$1" '+%Y-%m-%d %H:%M:%S.%N %a %j %s' 2>/dev/null) || _g="refused"
    _k=$("$BIN" date -d "$1" '+%Y-%m-%d %H:%M:%S.%N %a %j %s' 2>/dev/null) || _k="refused"
    expect_eq "date -d '$1'" "$_g" "$_k"
}
while IFS= read -r _s; do dcmp "$_s"; done <<'DATES'
@0
@-1
@1700000000.5
@-1.5
@ 5
@+5
@-1.000000001
@1e3
2024-01-15
2024-1-5
2024-01-15 10:30
2024-01-15 10:30:45
2024-01-15T10:30:45
2024-01-15T10:30:45Z
2024-01-15T10:30:45.123456789Z
2024-01-15 10:30:45,5
2024-01-15 10:30:45.123456789123
2024-01-15 10:30:45 +0530
2024-01-15 10:30:45+05:30
2024-01-15 10:30:45 -08
2024-01-15 10:30:45 +1400
2024-01-15 10:30 UTC
2024-01-15 10:30 EST
2024-01-15 10:30 EDT
2024-01-15 10:30 CEST
2024-01-15 10:30 EST DST
2024-01-15 10:30 e.s.t
2024-01-15 10:30 Z
2024-01-15 10:30 A
2024-01-15 10:30 T
2024-01-15 10:30 J
2024-01-15 10:30 UTC+1
2024-01-15 10:30 UTC+1 hour
2024-01-15 10:30 UTC-0530
2024-01-15 10:30 UTC+05:30
2024-02-30
2024-02-29
2023-02-29
438367852 wed
2024-01-01 1.9 sec 1.9 sec 1.9 sec
2024-01-01 0.9 sec 0.9 sec 0.347483647 sec
2024-01-01 0.9 sec 0.9 sec 0.347483648 sec
2024-01-01 0.9 sec ago 0.9 sec ago 0.347483648 sec ago
2024-01-01 0.9 sec ago 0.9 sec ago 0.347483649 sec ago
15 Jan -9223372036854775808
Jan -15 -9223372036854775808
2024-01--9223372036854775808
2024-01-15 -1 sec -9223372036854775808 seconds ago
2024-01-15 1 sec -9223372036854775808 seconds ago
2024-01-15 -1 sec -9223372036854775808 seconds ago -9223372036854775807 sec
2024-01-15 1 sec -9223372036854775808 seconds ago -9223372036854775807 sec
2024-01-15 -9223372036854775807 sec 1 sec ago
2024-01-15 -9223372036854775807 sec 2 sec ago
@-9223372036854775808
@-9223372036854775808.0
@-9223372036854775808.5
@-9223372036854775807.5
2024-01-15 -9223372036854775808.5 sec
2024-01-15 -9223372036854775807.5 sec
2024-01-15 10:00 +153722867280912930:7
2024-01-15 10:00 +153722867280912930:8
2024-01-15 10:00 -153722867280912930:8
2024-01-15 10:00 -153722867280912930:9
2024-01-15 10:00 +153722867280912930:9223372036854775807
2024-01-15 10:00 -153722867280912930:9223372036854775807
2024-01-15 -2147483650 days
2024-01-15 -2147483649 days
2024-01-15 +2147483647 days
1960-01-01 +2147483649 days
2024-01-15 2147483650 days ago
2024-01-15 9223372036854775807 days
2024-01-15 -4294967296 months
2000-02-29
1900-02-29
2100-02-29
2024-13-01
2024-01-15 24:00
2024-01-15 23:59:60
2024-01-15 25:00
2024-01-15 10
2024-01-15 10:30:45 pm
2024-01-15 12:00 am
2024-01-15 12:00 pm
2024-01-15 13:00 pm
1/15/2024
01/15/24
2024/01/15
Jan 15 2024
January 15, 2024
15 Jan 2024
15-Jan-2024
15-Jan-24
15 Jan +24
Jan-15-2024
3 sept 2024
3 SEPT. 2024
Mon Jan 15 10:30:00 UTC 2024
Mon, 15 Jan 2024 10:30:00 +0000
Monday, January 15, 2024 10:30
20240115
20240115 1030
20240115 +3 days
20240115 +3 days ago
2024-01-15 +1 day
2024-01-15 1 day ago
2024-01-15 2 days hence
2024-01-31 +1 month
2024-02-29 +1 year
2024-01-15 -2 weeks
2024-01-15 fortnight
2024-01-15 next month
2024-01-15 last year
2024-01-15 this week
2024-01-15 tomorrow
2024-01-15 yesterday
2024-01-15 next monday
2024-01-15 10:00 1.5 seconds
2024-01-15 10:00 -1.5 seconds
2024-01-15 10:00 2 hours hence
2024-01-15 10:00 +90 minutes
2024-01-15 10:30 + 1 day
2024-01-15 10:00 hence
2024-01-15 (a (nested) comment) 10:30
2024-01-15 (unclosed
2024-01-15T
2024-01-15 T
2024-01-15 sept
2024-01-15 tues.
1969-12-31 23:59:59
1969-12-31 23:59:59.999999999
1900-01-01
0001-01-01
9999-12-31
10000-01-01
69-01-01
68-01-01
2147485547-01-01
2147485548-01-01
Jan
-5
99
x
bogus
2024-01-15 10:30 +5 +6
2024-01-15 2024-01-16
10:30 11:30
mon tue
DATES
# ⚠ Deliberately not GNU's: it keeps a minute or a second modulo 2^32, and reads this as 10:30 (ADR 0035).
expect_exit "-d with a minute past 2^31" 2 "$BIN" date -d "10:4294967326 2024-01-15"
expect_exit "-d with a second past 2^31" 2 "$BIN" date -d "10:30:4294967326 2024-01-15"
# ⚠ GNU 9.11 began reading DD.MM.YYYY and DD.MM. dates (its NEWS); kriya follows it, and an
# older GNU, which refuses them, has kriya's answer asserted instead.
if date -d 15.01.2024 >/dev/null 2>&1; then
    dcmp "15.01.2024"
    dcmp "15.1.2024 10:30"
    dcmp "7.6.24"
else
    expect_eq "date -d 15.01.2024 (9.11's dotted date)" "2024-01-15" "$("$BIN" date -d 15.01.2024 +%F)"
    expect_eq "date -d 7.6.24 (9.11's dotted date)"     "2024-06-07" "$("$BIN" date -d 7.6.24 +%F)"
    PASS=$((PASS + 1))
fi
# The strings that depend on now: compared to the day, the moment of asking aside.
for _s in now today yesterday tomorrow "1 day ago" "+2 weeks" "next friday" "last monday" "10:30" \
          "noon" "3 months ago" "" "0" "2024" "1 year" "306783000 wed"; do
    _g=$(date -d "$_s" +%F 2>/dev/null) || _g="refused"
    _k=$("$BIN" date -d "$_s" +%F 2>/dev/null) || _k="refused"
    expect_eq "date -d '$_s' (to the day)" "$_g" "$_k"
done
# ...and the relative ones keep now's time of day: within two seconds of GNU's.
for _s in "5 days" "1 day ago" "+2 weeks" "1 year" "3 hours ago" "fortnight"; do
    _g=$(date -d "$_s" +%s 2>/dev/null) || _g=0
    _k=$("$BIN" date -d "$_s" +%s 2>/dev/null) || _k=0
    _d=$((_k - _g))
    if [ "$_d" -lt 0 ]; then _d=$((0 - _d)); fi
    if [ "$_k" != 0 ] && [ "$_d" -le 2 ]; then _ok=yes; else _ok="gnu $_g, kriya $_k"; fi
    expect_eq "date -d '$_s' (to the second)" "yes" "$_ok"
done
# Years outside 1000-9999: glibc's %Y counts a minus sign among its four, %F adds a + past 9999,
# and a year a struct tm cannot hold is out of range (exit 1, as in GNU).
for _e in -62167219200 -62198755200 -62135596801 -99999999999 253402300800 99999999999999 \
          67767976233532799 -67768040609740800; do
    expect_eq "date -d @$_e years" "$(date -d "@$_e" '+%Y|%y|%F|%D|%a|%j|%s')" \
        "$("$BIN" date -d "@$_e" '+%Y|%y|%F|%D|%a|%j|%s')"
done
for _e in 67767976233532800 -67768040609740801 99999999999999999; do
    rc=0; "$BIN" date -d "@$_e" > /dev/null 2>&1 || rc=$?
    _grc=0; date -d "@$_e" > /dev/null 2>&1 || _grc=$?
    expect_eq "date -d @$_e out of range" "$_grc" "$rc"
done
# ...and still ends the output line, as GNU 9.6 and later do (`show_date_helper`); 9.4 wrote nothing.
_out=$("$BIN" date -d @99999999999999999 +%s 2>/dev/null | od -An -c | tr -d ' ') || true
expect_eq "out of range writes a newline (9.6+)" '\n' "$_out"
if [ "${_gv% *}" -gt 9 ] || [ "${_gv#* }" -ge 6 ]; then
    _gout=$(date -d @99999999999999999 +%s 2>/dev/null | od -An -c | tr -d ' ') || true
    expect_eq "...as this GNU does" "$_gout" "$_out"
fi
# The option's spellings, and the last -d winning, as in GNU.
expect_eq "--date=STRING"        "2024-03-03" "$("$BIN" date --date=2024-03-03 +%F)"
expect_eq "--date STRING"        "2024-03-03" "$("$BIN" date --date 2024-03-03 +%F)"
expect_eq "-dSTRING"             "2024-03-03" "$("$BIN" date -d2024-03-03 +%F)"
expect_eq "-ud STRING"           "2024-03-03" "$("$BIN" date -ud 2024-03-03 +%F)"
expect_eq "the last -d wins"     "2025-02-02" "$("$BIN" date -d 2024-01-01 -d 2025-02-02 +%F)"
expect_eq "+FORMAT before -d"    "2024-05-05" "$("$BIN" date +%F -d 2024-05-05)"
expect_eq "+FORMAT before -u"    "2024" "$("$BIN" date -d 2024-05-05 +%Y -u)"
expect_eq "+FORMAT after --"     "2024" "$("$BIN" date -d 2024-05-05 -- +%Y)"
expect_eq "-d with the default format" "$(date -d '2024-01-15 10:30:45')" "$("$BIN" date -d '2024-01-15 10:30:45')"
# ⚠ Refusals are 2 here, where GNU exits 1: an invalid date is an invalid option value.
expect_exit "-d invalid date"    2 "$BIN" date -d bogus
expect_exit "-d with no STRING"  2 "$BIN" date -d
expect_exit "-d and a non-+ operand" 2 "$BIN" date -d 2024-01-15 2024
expect_eq "an option after -- is an operand" \
    "kriya date: error: the operand must be a +FORMAT (the clock is never set), not '-u'" "$("$BIN" date -- -u 2>&1 || true)"
# ⛔ Half a second before the least i64 wrapped to the greatest one, the LATEST time there is, and
# `touch -d` wrote it (1.9.5). No date is exit 2; a time out of range is 1.
expect_exit "-d half a second too early"  2 "$BIN" date -d @-9223372036854775808.5
expect_exit "...and the last that is a time" 1 "$BIN" date -d @-9223372036854775807.5
# ⛔ The least i64 stays negative when it is negated: its digits were bytes below `0` (1.9.5).
expect_eq "the first second there is, in full" "kriya date: -9223372036854775808: time is out of range" \
    "$("$BIN" date -d @-9223372036854775808 2>&1 >/dev/null || true)"
# ⚠ A leading TZ="..." needs zone data, which kriya does not keep (ADR 0007): refused, exit 2.
expect_exit "-d TZ=... refused"  2 "$BIN" date -d 'TZ="Europe/Paris" 2024-01-15 10:00'
err=$("$BIN" date -d 'TZ="UTC" 2024-01-15' 2>&1 >/dev/null) || true
case "$err" in
    *"time zone data"*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL TZ= refusal says why: '$err'" >&2 ;;
esac

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
