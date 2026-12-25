#!/bin/sh
# smoke-df.sh — behavioural test for `kriya df`.
#
# ⭐ Since 1.9.5 the table is GNU's byte for byte, which the last section compares, in a mount
# namespace of its own where one can be had. The structural checks before it need none, and hold
# whatever this GNU's version decides about the pseudo file systems:
#   - kriya never OMITS a filesystem GNU shows, and any extra is a known
#     pseudo-FS type (GNU's dummy list is version-dependent — see below)
#   - Numeric values match GNU's for a specific filesystem
#   - Headers carry the right column names
#   - `-h` produces human suffixes (K/M/G/T)
#   - `-T` adds Type column; `-i` switches to inode columns
#   - Operand-filter narrows output to a single row

set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

# ⛔ GNU df's OUTPUT UNITS ARE ENVIRONMENT-CONTROLLED and kriya's are not:
# `BLOCK_SIZE=1 df` reports bytes, `POSIXLY_CORRECT=1 df` reports 512-byte
# blocks, kriya reports 1K throughout. Every comparison below would fail at once
# on a host exporting any of them, blaming kriya for the caller's shell.
# ⚠ ONE wrapper, used by every oracle call — the same fix in smoke-du.sh had to
# be applied twice because one invocation bypassed the helper.
gnu_df() {
    env -u POSIXLY_CORRECT -u DF_BLOCK_SIZE -u BLOCK_SIZE df "$@"
}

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

# ⛔ EXACT SET EQUALITY WITH GNU IS THE WRONG ASSERTION HERE, and it went red on
# CI for a benign reason. kriya's default skip is a fixed list of pseudo-FS type
# names (see the header of src/cmd/df.cyr) plus "zero blocks"; GNU's is a
# different algorithm whose dummy-type list has changed across coreutils
# releases. On the dev box (coreutils 9.11) GNU df SHOWS devtmpfs at /dev, so
# the sets matched; on the CI runner GNU df does not, so kriya had one extra
# row and the whole suite failed.
#
# ⚠ This is the same trap the `find -exec` argv[0] bug hid behind: a GNU-parity
# test can pass or fail because of the LOCAL GNU's version rather than anything
# about kriya. Pin the property that is version-stable instead.
#
# The two directions are not equally serious:
#   ⛔ kriya OMITTING something GNU shows is a real defect — a filesystem missing
#      from df is the failure a user notices. Always a failure here.
#   ⚠ kriya SHOWING an extra virtual filesystem is a difference of opinion about
#      the pseudo list. Allowed only for types named below, and the type is
#      printed, so a NEW divergence still fails loudly and is diagnosable from
#      the CI log alone rather than needing another round-trip.
# ⭐ THE TOLERANCE IS NOW EVIDENCE-BASED, NOT A NAME LIST. It used to be a
# hardcoded `KNOWN_EXTRA_TYPES="devtmpfs"`, parked until a CI run could answer
# whether 1.3.2's duplicate-device filter had removed the need for it. Waiting on
# an observation nobody was going to write down is how an allowlist becomes
# permanent, so the question is asked at runtime instead, on whatever host runs.
#
# The open question was: when GNU hides `/dev` and kriya shows it, is dedup the
# explanation? kriya implements GNU's rule — one entry per `st_dev` — so:
#   ⛔ if the extra mount SHARES a device with something kriya already listed,
#      dedup should have removed it and did not. That is a kriya bug, and it
#      fails here.
#   ⚠ if its device is UNIQUE, no dedup rule could have hidden it, and this GNU
#      is applying something kriya does not have. Tolerated, named, and printed.
#
# ⚠ The name list is gone. A filesystem TYPE is not evidence of anything; a
# duplicate device number is.
dev_of_mount() {
    stat -c %d "$1" 2>/dev/null || echo ""
}

fstype_of() {
    awk -v mp="$1" '$2 == mp { print $3; exit }' /proc/self/mounts
}

# The mount points kriya and GNU list, into $WORK/k.set and $WORK/g.set.
# ⚠ Measured again where they differ (1.9.5): a container that starts or ends on the machine between
# the two runs is a mount only one of them saw.
measure_sets() {
    for _i in 1 2 3 4 5; do
        "$BIN" df "$@" 2>/dev/null | tail -n +2 | awk '{print $NF}' | sort -u > "$WORK/k.set"
        gnu_df    "$@" 2>/dev/null | tail -n +2 | awk '{print $NF}' | sort -u > "$WORK/g.set"
        if cmp -s "$WORK/k.set" "$WORK/g.set"; then return 0; fi
    done
}

mount_set_check() {
    name=$1
    shift
    measure_sets "$@"

    # `comm` needs both inputs sorted; they are. Process substitution is a
    # bashism and this runs under dash on CI, hence the temp files.
    missing=$(comm -23 "$WORK/g.set" "$WORK/k.set" | tr '\n' ' ')
    extra=$(comm -13 "$WORK/g.set" "$WORK/k.set")

    if [ -z "$missing" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: kriya OMITS filesystems GNU shows: %s\n" "$name" "$missing" >&2
    fi

    # Device numbers of everything kriya listed, so an extra can be checked for
    # a duplicate-device explanation.
    : > "$WORK/k.devs"
    while read -r m; do
        d=$(dev_of_mount "$m")
        [ -n "$d" ] && echo "$d $m" >> "$WORK/k.devs"
    done < "$WORK/k.set"

    bad=""
    : > "$WORK/tol.last"
    for mp in $extra; do
        ft=$(fstype_of "$mp")
        d=$(dev_of_mount "$mp")
        # Does any OTHER listed mount share this device? If so kriya's dedup
        # should have collapsed them and did not.
        dup=""
        if [ -n "$d" ]; then
            dup=$(awk -v d="$d" -v me="$mp" '$1 == d && $2 != me { print $2; exit }' "$WORK/k.devs")
        fi
        if [ -n "$dup" ]; then
            bad="$bad $mp($ft, duplicates $dup — dedup should have hidden it)"
        else
            printf "note: %s: kriya additionally shows %s (%s, device %s is unique — no dedup rule applies;\n" \
                "$name" "$mp" "$ft" "${d:-?}"
            printf "      this GNU hides it by a rule kriya does not implement)\n"
            echo "$mp" >> "$WORK/tol.last"
        fi
    done
    if [ -z "$bad" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s: kriya shows unexpected extra filesystems:%s\n" "$name" "$bad" >&2
    fi
}

# --- Default mount-point set matches GNU ---
mount_set_check "default mount set"
# What the default listing tolerated is the ONLY extra the -t/-x checks below may forgive.
cp "$WORK/tol.last" "$WORK/tol.default"

# --- hugetlbfs: the case the old name-based skip got wrong ---------------
#
# ⛔ kriya used to name `hugetlbfs` in its pseudo-FS skip list. GNU does not —
# it hides /dev/hugepages via the ZERO-BLOCKS rule, and hugetlbfs reports
# f_blocks = the number of RESERVED hugepages. So on a host with
# `vm.nr_hugepages > 0`, GNU listed it and kriya hid it: kriya omitting a
# filesystem GNU shows, the direction a user notices.
#
# ⚠ Not exercisable on a host with no hugepages reserved (f_blocks == 0 there,
# so both hide it for the same reason and the bug is invisible) — which is
# exactly how it survived five releases. This asserts it where it CAN be
# asserted, and says so plainly where it cannot.
hp_total=$(awk '/HugePages_Total/{print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [ "${hp_total:-0}" -gt 0 ]; then
    k_hp=$("$BIN" df 2>/dev/null | awk '$NF=="/dev/hugepages"{print "yes"}' | head -1)
    g_hp=$(gnu_df        2>/dev/null | awk '$NF=="/dev/hugepages"{print "yes"}' | head -1)
    expect_eq "hugetlbfs with reserved pages: same as GNU" "${g_hp:-no}" "${k_hp:-no}"
else
    echo "skip: no hugepages reserved — hugetlbfs zero-blocks path not discriminating"
fi

# --- ⭐ duplicate-device filter, against REAL bind mounts -----------------
#
# GNU's `filter_mount_list` stats every mount point, groups by st_dev and keeps
# one entry per device. kriya had no equivalent until 1.3.2, so a bind mount, a
# Docker overlay, or any second mount of the same filesystem appeared twice —
# invisible on a dev box with no bind mounts, and the most likely reason a CI
# runner's GNU hid /dev where kriya showed it.
#
# ⚠ Needs an unprivileged mount namespace; skips honestly where that is denied
# (some hardened kernels and container runtimes disallow it) rather than
# pretending to have proved something.
cat > "$WORK/bindcheck.sh" <<'BINDEOF'
#!/bin/sh
B="$1"
mkdir -p /tmp/b1 /tmp/b2
mount --bind /home /tmp/b1 2>/dev/null || exit 3
mount --bind /home /tmp/b2 2>/dev/null
# ⚠ Assert ONLY what this check is about: the duplicate's fate, in kriya and in
# GNU, under each flag. An earlier version diffed the whole mount set here and
# so re-ran the main assertion inside a namespace, inheriting every unrelated
# GNU-version difference — it went red the moment the surrounding environment's
# GNU disagreed about something else entirely.
"$B" df    2>/dev/null | tail -n +2 | awk '{print $NF}' | sort > /tmp/k.def
"$B" df -a 2>/dev/null | tail -n +2 | awk '{print $NF}' | sort > /tmp/k.all
df         2>/dev/null | tail -n +2 | awk '{print $NF}' | sort > /tmp/g.def
df      -a 2>/dev/null | tail -n +2 | awk '{print $NF}' | sort > /tmp/g.all
grep -qx /tmp/b1 /tmp/k.def && echo "K_DEF_KEEPS" || echo "K_DEF_DROPS"
grep -qx /tmp/b1 /tmp/k.all && echo "K_ALL_KEEPS" || echo "K_ALL_DROPS"
grep -qx /tmp/b1 /tmp/g.def && echo "G_DEF_KEEPS" || echo "G_DEF_DROPS"
grep -qx /tmp/b1 /tmp/g.all && echo "G_ALL_KEEPS" || echo "G_ALL_DROPS"
BINDEOF
chmod +x "$WORK/bindcheck.sh"

bind_out=""
if unshare -m -r true 2>/dev/null; then
    bind_out=$(unshare -m -r "$WORK/bindcheck.sh" "$BIN" 2>/dev/null || true)
fi
if [ -z "$bind_out" ]; then
    echo "skip: no unprivileged mount namespace — duplicate-device filter unverified"
else
    # The duplicate must be DROPPED by default and KEPT under -a — dedup is a
    # default-listing convenience, not a filter on the truth — and kriya must
    # agree with GNU on both, whatever this GNU decides.
    k_def=$(echo "$bind_out" | grep -c K_DEF_DROPS)
    g_def=$(echo "$bind_out" | grep -c G_DEF_DROPS)
    k_all=$(echo "$bind_out" | grep -c K_ALL_KEEPS)
    g_all=$(echo "$bind_out" | grep -c G_ALL_KEEPS)
    expect_eq "bind mount: dropped by default, same as GNU" "$g_def" "$k_def"
    expect_eq "bind mount: kept under -a, same as GNU"      "$g_all" "$k_all"
    # ⚠ These were assertions on GNU's ABSOLUTE behaviour, three lines after the
    # same property was already compared against GNU at runtime. GNU's
    # duplicate-device filtering is a tie-break, not a fixed rule — which of two
    # entries survives depends on devname shape and mount order, so a GNU change
    # here would fail a test about KRIYA. Demoted to an observation: the
    # runtime comparisons above are the assertions.
    if [ "$g_def" != "1" ]; then
        echo "note: this GNU df does NOT drop the bind-mount duplicate by default — the"
        echo "      parity assertions above still hold, but the dedup path is unexercised"
    fi
fi

# --- -a shows more mounts than default (includes pseudo-FS) ---
n_default=$("$BIN" df | tail -n +2 | wc -l)
n_all=$("$BIN" df -a | tail -n +2 | wc -l)
if [ "$n_all" -gt "$n_default" ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL -a should include MORE rows: default=$n_default -a=$n_all" >&2
fi

# --- -h size formatting includes a K/M/G/T suffix on at least one row ---
human_out=$("$BIN" df -h | tail -n +2 | awk '{print $2}')
if echo "$human_out" | grep -Eq '[0-9](\.[0-9])?[KMGT]'; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL -h should produce K/M/G/T suffixes; got: $human_out" >&2
fi

# --- -T adds a Type column ---
hdr=$("$BIN" df -T | head -1)
case "$hdr" in
    *Type*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL -T header: $hdr" >&2 ;;
esac

# --- -i switches to inode columns ---
hdr_i=$("$BIN" df -i | head -1)
case "$hdr_i" in
    *Inodes*IUsed*IFree*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL -i header: $hdr_i" >&2 ;;
esac

# --- Operand filter: shows ONLY the requested mount (matched by mp).
#     v0.7.0 caveat: filter is exact-mp-match, not stat-dev-walk.
# ⚠ The probe path is DISCOVERED, not hardcoded. This used `/home`, which is
# not guaranteed to exist (containers, minimal images, single-user systems) and
# on this box is not even a separate filesystem. Take a mount point GNU itself
# reports, so the operand under test is one that certainly exists and certainly
# has a row.
PROBE=$(gnu_df 2>/dev/null | tail -n +2 | awk '{print $NF}' | grep '^/' | head -1)
[ -n "$PROBE" ] || PROBE=/
nrows=$("$BIN" df "$PROBE" | tail -n +2 | wc -l)
expect_eq "df $PROBE one row" "1" "$nrows"

# --- Numeric parity: for /home, kriya's 1K-blocks / Used / Available
#     match GNU's exactly. ---
# ⚠ Compare the SIZE column only. Used and Available are live on a filesystem
# the test run is itself writing to (build output, temp files, the log this very
# suite produces), so a write landing between the two invocations moves them and
# fails the assertion for a reason that has nothing to do with kriya. Total
# size does not move.
k_vals=$("$BIN" df "$PROBE" | tail -n +2 | awk '{print $2}')
g_vals=$(gnu_df "$PROBE" | tail -n +2 | awk '{print $2}')
expect_eq "df $PROBE size matches GNU" "$g_vals" "$k_vals"

# --- Headers under different flags ---
hdr_default=$("$BIN" df | head -1)
case "$hdr_default" in
    *Filesystem*1K-blocks*Used*Available*Use%*Mounted*on*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL default header: $hdr_default" >&2 ;;
esac

hdr_human=$("$BIN" df -h | head -1)
case "$hdr_human" in
    *Filesystem*Size*Used*Avail*Use%*Mounted*on*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL -h header: $hdr_human" >&2 ;;
esac

# --- Long-form options ---
hdr_long=$("$BIN" df --human-readable --print-type | head -1)
case "$hdr_long" in
    *Filesystem*Type*Size*Used*Avail*Use%*Mounted*on*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL --human-readable --print-type header: $hdr_long" >&2 ;;
esac

# --- Exit codes ---
expect_exit "df exit 0"             0 "$BIN" df
expect_exit "df -h exit 0"          0 "$BIN" df -h
expect_exit "df unknown short"      2 "$BIN" df -Z
expect_exit "df unknown long"       2 "$BIN" df --bogus

# --- Multi-operand: each operand listed (or stays empty when no match) ---
nrows_multi=$("$BIN" df / /home | tail -n +2 | wc -l)
# Each operand path that maps to a mount point yields a row.
if [ "$nrows_multi" -ge 1 ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL df / /home should yield >=1 row; got $nrows_multi" >&2
fi

# --- 1.6.3: df resolves through fs_realpath, so it shared its defect ------
# ⛔ `df f/` and `df f/..` for a REGULAR FILE both reported a filesystem with
# exit 0 until 1.6.3 — a trailing slash and a `..` are directory assertions, and
# the shared canonicalizer was not making them. GNU errors on both.
# ⚠ IN $WORK, NOT THE CWD. `smoke-df.sh` never `cd`s — its other cases probe
# real mount points by absolute path — so a fixture built with a relative name
# lands in whatever directory the runner happened to be in, and the trap that
# cleans `$WORK` never sees it. The first version of this block left a `df163/`
# directory in the repo.
mkdir -p "$WORK/df163/d"
echo x > "$WORK/df163/f"
expect_exit "a trailing slash on a regular file" 1 "$BIN" df "$WORK/df163/f/"
# ⛔ THE REAL ERRNO, NOT A HARDCODED ENOENT. `df somefile/` is ENOTDIR and the
# file is right there; reporting "no such file or directory" sends the reader
# looking for something that exists.
expect_eq "...reported as ENOTDIR, not ENOENT" "1" \
          "$("$BIN" df "$WORK/df163/f/" 2>&1 >/dev/null | grep -c 'not a directory')"
expect_eq "...and a genuinely missing path still says so" "1" \
          "$("$BIN" df "$WORK/df163/nosuch" 2>&1 >/dev/null | grep -c 'no such file or directory')"
expect_exit ".. through a regular file"          1 "$BIN" df "$WORK/df163/f/.."
expect_exit "...while the file itself is fine"   0 "$BIN" df "$WORK/df163/f"
expect_exit "...and so is a real directory"      0 "$BIN" df "$WORK/df163/d/"

# --- -t / --type, -x / --exclude-type (1.8.3, ADR 0028) ------------------
# ⚠ EXACT sets here, with ONE allowance. `mount_set_check` forgives any extra on a device of its
# own, which is right for the plain listing and wrong for a type filter: a -t that did nothing
# would pass it (measured: the no-filter mutant did). So a filtered set must equal GNU's, except
# that a mount the DEFAULT listing tolerated may appear, and only when its own type passes the
# filter under test, read from /proc/self/mounts rather than from kriya.
# ⛔ 1.8.3's first cut had no allowance, and it went red on the GitHub runner alone: GNU 9.7 there
# hides the devtmpfs /dev, kriya lists it, and every `-x ROOTTYPE` case failed. The dev box's GNU
# 9.11 lists /dev, and docker's /dev is a tmpfs that both list, so no local run had that shape.
# Usage: strict_set_check NAME "SELECTED TYPES" "EXCLUDED TYPES" DF-ARGS...  ("" = none)
type_passes() {
    for _t in $3; do
        if [ "$_t" = "$1" ]; then return 1; fi
    done
    if [ -z "$2" ]; then return 0; fi
    for _t in $2; do
        if [ "$_t" = "$1" ]; then return 0; fi
    done
    return 1
}
strict_set_check() {
    name=$1
    _sel=$2
    _xcl=$3
    shift 3
    measure_sets "$@"
    _miss=$(comm -23 "$WORK/g.set" "$WORK/k.set" | tr '\n' ' ')
    _bad=""
    for mp in $(comm -13 "$WORK/g.set" "$WORK/k.set"); do
        ft=$(fstype_of "$mp")
        if grep -qxF "$mp" "$WORK/tol.default" && type_passes "$ft" "$_sel" "$_xcl"; then
            printf "note: %s: kriya additionally shows %s (%s), as in the default listing\n" "$name" "$mp" "$ft"
        else
            _bad="$_bad $mp($ft)"
        fi
    done
    if [ -z "$_miss$_bad" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL %s (the exact mount set):\nGNU:   '%s'\nkriya: '%s'\nmissing: '%s'  unexpected:'%s'\n" \
            "$name" "$(tr '\n' ' ' < "$WORK/g.set")" "$(tr '\n' ' ' < "$WORK/k.set")" "$_miss" "$_bad" >&2
    fi
}
# GNU's -t TYPE, not XSI's argument-less -t. Measured against coreutils 9.4 and 9.7. The types
# are whichever this host has: the root's, and tmpfs where something mounts one.
_rt=$(fstype_of /)
strict_set_check "-t ROOTTYPE ($_rt)"          "$_rt" "" -t "$_rt"
strict_set_check "--type=ROOTTYPE"            "$_rt" "" --type="$_rt"
strict_set_check "--type ROOTTYPE (separate word)" "$_rt" "" --type "$_rt"
strict_set_check "-tROOTTYPE (attached)"      "$_rt" "" "-t$_rt"
strict_set_check "-x ROOTTYPE"                "" "$_rt" -x "$_rt"
strict_set_check "--exclude-type=ROOTTYPE"    "" "$_rt" --exclude-type="$_rt"
strict_set_check "-i -t ROOTTYPE"             "$_rt" "" -i -t "$_rt"
if awk '$3 == "tmpfs" { f = 1 } END { exit !f }' /proc/self/mounts; then
    strict_set_check "-t tmpfs"                   tmpfs "" -t tmpfs
    strict_set_check "-t tmpfs -t ROOTTYPE (repeated, either)" "tmpfs $_rt" "" -t tmpfs -t "$_rt"
    strict_set_check "-x tmpfs -x ROOTTYPE"       "" "tmpfs $_rt" -x tmpfs -x "$_rt"
    expect_eq "-T -t tmpfs: every Type cell is tmpfs" "tmpfs" \
        "$("$BIN" df -T -t tmpfs | tail -n +2 | awk '{print $2}' | sort -u)"
fi
# A filter that leaves nothing: GNU's message, exit 1, and NO header.
_k=0; _ko=$("$BIN" df -t no-such-fs-type 2>/dev/null) || _k=$?
expect_eq "-t NOSUCH: exit 1 and no output" "1|" "$_k|$_ko"
expect_eq "...with GNU's message" "kriya df: no file systems processed" "$("$BIN" df -t no-such-fs-type 2>&1 >/dev/null)"
_g=0; gnu_df -t no-such-fs-type >/dev/null 2>&1 || _g=$?
expect_eq "...and GNU exits 1 too" "1" "$_g"
# ⚠ `|| _r=$?`, not `$(cmd; echo $?)`: under `set -e` dash leaves the substitution at the
# failing command, so both sides came back empty and compared EQUAL.
_g=0; gnu_df -t no-such-fs-type / >/dev/null 2>&1 || _g=$?
_k=0; "$BIN" df -t no-such-fs-type / >/dev/null 2>&1 || _k=$?
expect_eq "-t TYPE filters an operand's file system too (GNU: exit 1)" "1|1" "$_g|$_k"
strict_set_check "-t ROOTTYPE with the operand /" "$_rt" "" -t "$_rt" /
_k=0; "$BIN" df -t "$(printf '%s' "$_rt" | tr a-z A-Z)" >/dev/null 2>&1 || _k=$?
expect_eq "-t is case-sensitive (GNU)" "1" "$_k"
expect_exit "-t X -x X: refused (GNU too; usage exit 2)" 2 "$BIN" df -t "$_rt" -x "$_rt"
expect_eq "...in GNU's words" "kriya df: file system type '$_rt' both selected and excluded" \
    "$("$BIN" df -t "$_rt" -x "$_rt" 2>&1 >/dev/null)"
expect_eq "...the type quoted" "kriya df: file system type 'a'\$'\\n''b' both selected and excluded" \
    "$("$BIN" df -t "$(printf 'a\nb')" -x "$(printf 'a\nb')" 2>&1 >/dev/null)"
expect_eq "...and an operand too" "kriya df: 'no such'\$'\\n''file': no such file or directory" \
    "$("$BIN" df "$(printf 'no such\nfile')" 2>&1 >/dev/null)"
expect_exit "-t with no TYPE: usage error" 2 "$BIN" df -t
# ⚠ The pseudo-FS filter still applies, as GNU's: proc is listed under -t proc only with -a.
mount_set_check "-t proc (still hidden without -a)" -t proc
mount_set_check "-a -t proc"                 -a -t proc

# --- 1.9.5: the table itself, against GNU ---
# Used and Available move under the comparison, so their digits are masked and a line that still
# differs is measured again; the sizes, names, widths, order and rows have to agree.
same_table() {   # same_table NAME ARG...
    _n=$1; shift; _i=0
    while :; do
        LC_ALL=C gnu_df "$@" > "$WORK/g.tab" 2>/dev/null || true
        "$BIN" df "$@" > "$WORK/k.tab" 2>/dev/null || true
        _g=$(sed 's/[0-9]/0/g' "$WORK/g.tab"); _k=$(sed 's/[0-9]/0/g' "$WORK/k.tab")
        _i=$((_i + 1))
        if [ "$_g" = "$_k" ] || [ "$_i" -ge 5 ]; then break; fi
    done
    expect_eq "the table: df $_n" "$_g" "$_k"
}
# ⚠ Over operands: which mounts a bare `df` lists is this GNU's own (see the set checks above).
for _f in -k -h -i -P -T -a -hi -Pi -TP -hk -kh -hP -Ph; do
    same_table "$_f, five operands" "$_f" / "$WORK" / /proc /dev/null
done
# ⛔ POSIX's header for -P, which was the default one until 1.9.5.
expect_eq "df -P's header is POSIX's" "Filesystem 1024-blocks Used Available Capacity Mounted on" \
    "$("$BIN" df -P / | head -1 | tr -s ' ')"
# ⛔ ONE ROW FOR EACH OPERAND: two on one file system were one row until 1.9.5.
expect_eq "df / / is two rows" "2" "$("$BIN" df / / | tail -n +2 | wc -l)"
# ⛔ THE OPERANDS WENT INTO A 64-ENTRY ARRAY WITH NO BOUND: 200 printed nothing, 600 crashed.
expect_eq "700 operands are 700 rows" "700" "$("$BIN" df $(yes / | head -700) | tail -n +2 | wc -l)"
# ⛔ `--` DID NOT END THE OPTIONS.
expect_exit "df -- -h names a file" 1 "$BIN" df -- -h
expect_eq "the last of -h and -k: -hk" "1K-blocks" "$("$BIN" df -hk / | awk 'NR == 1 { print $2 }')"

# ⛔ THE MOUNT TABLE HOLDS NAMES OTHER USERS CHOSE (`fusermount` lets anyone mount and name a
# FUSE file system). A newline in one made a line of its own in the table, which read like any
# other row; a mount point over 1023 bytes was decoded past the end of its buffer.
cat > "$WORK/names.sh" <<'NSEOF'
set -e
cd "$2"
export LC_ALL=C
mkdir a b c d e "sp ace"
mount -t tmpfs -o size=1m,nr_inodes=77 one a || exit 3
mkdir a/sub; mount --bind a/sub b                              # one device twice
mount -t tmpfs -o size=3m two c; mount -t tmpfs -o size=5m three/x c      # one mount over another
mount -t tmpfs "$(printf 'x\nfake 1 1 1 1%% /etc')" d
mount -t tmpfs "$(printf 'hi\351')" e
mount -t tmpfs 'sp ace\b' "sp ace"
: > a/f; ln -s ../c/. a/l
# A device that is mounted, and one whose name in the table is a relative one.
mkdir z r; ln -s /dev/zero dz; ln -s /dev/full rel
mount -t tmpfs -o size=7m /dev/zero z; mount -t tmpfs -o size=9m rel r
p=$(printf '%200s' '' | tr ' ' p); p=$p/$p/$p/$p/$p/$p
mkdir -p "$p"; mount -t tmpfs deep "$p"
# ⚠ A name that is no text has no width, and no padding, only since about GNU 9.7: 9.4 pads it.
case $(df --version | head -1) in *" "9.[0-6]*) e= ;; *) e=e ;; esac
for f in -k -h -i -P -T -a -aT; do
    df $f a b c d $e "sp ace" a/f a/f a/l dz ./dz "$PWD/dz" /dev/zero rel "$p" > g.out 2>&1 || true
    "$1" df $f a b c d $e "sp ace" a/f a/f a/l dz ./dz "$PWD/dz" /dev/zero rel "$p" > k.out 2>&1 || true
    if cmp -s g.out k.out; then echo "same $f"; else echo "differ $f"; diff g.out k.out | cut -c1-200; fi
done
echo "rows for the newline name: $("$1" df d | wc -l)"
echo "deep: $("$1" df | grep -c '^deep ')"
(cd /dev; echo "in /dev: $("$1" df zero | awk 'NR == 2 { print $1 }')")
# ⛔ No table at all, as in a chroot without /proc: an operand can be measured all the same, and GNU
# only warns. A bare `df`, and what picks from the table, fail.
mkdir a/sub/x; mount -t tmpfs none /proc
i=0
for f in -k -T -i -hP -a "-t tmpfs" "-x ext4"; do
    for x in "a/sub/x a/f" "a/sub nosuch /dev/zero" nosuch ""; do
        gr=0; df $f $x > g.out 2>/dev/null || gr=$?
        kr=0; "$1" df $f $x > k.out 2>/dev/null || kr=$?
        i=$((i + 1))
        cmp -s g.out k.out && [ $gr = $kr ] || { echo "without a table: df $f $x: $gr $kr"; diff g.out k.out || true; }
    done
done
echo "without a table: $i"
# ⚠ GNU answers for the directory a symlink is in here, not for the file.
"$1" df dz 2>&1 | sed -n '1p; $s/.* //p'
"$1" df 2>&1 || echo "a bare df: $?"
NSEOF
mkdir "$WORK/ns"
_ns=
if unshare -m -r true 2>/dev/null; then
    # ⚠ Exit 3 is "may not mount here"; any other failure is one, and not a skip.
    _r=0; _ns=$(unshare -m -r sh "$WORK/names.sh" "$BIN" "$WORK/ns" 2>/dev/null) || _r=$?
    case $_r in 0) ;; 3) _ns= ;; *) _ns="$_ns
ended early: $_r" ;; esac
fi
if [ -z "$_ns" ]; then
    echo "skip: no unprivileged mount namespace — mount names compared nowhere"
else
    expect_eq "names, binds and covered mounts, under seven flags" "same -k
same -h
same -i
same -P
same -T
same -a
same -aT
rows for the newline name: 2
deep: 1
in /dev: /dev/zero
without a table: 28
kriya df: warning: cannot read '/proc/self/mountinfo': no such file or directory
/dev
kriya df: /proc/self/mountinfo: no such file or directory
a bare df: 1" "$_ns"
fi

# What needs a file system made for it (1.9.5): sizes, a server that is gone, covered mounts, binds.
# Nothing writes to these, so the rows are compared exactly; of the whole listing only the rows below
# this directory are, squeezed, for the rest is the machine's.
cat > "$WORK/mounts.sh" <<'NSEOF'
K=$1; F=$2; cd "$3"
export LC_ALL=C
run() {   # run OUT PROGRAM... : rows, exit status, messages in lower case without the program's name
    _o=$1; shift; _r=0
    "$@" > out 2> err || _r=$?
    { if [ -n "$_list" ]; then grep " $PWD/" out | tr -s ' '; grep "$PWD/" err; else cat out err; fi; echo "$_r"; } |
        sed 's/^kriya df: //; s/^df: //' | tr A-Z a-z > "$_o"
}
same() {
    run g.out df "$@"; run k.out "$K" df "$@"
    cmp -s g.out k.out || { echo "differ: df $* $_list"; diff g.out k.out | cut -c1-200; }
}
_list=
mkdir neg huge over dead big small cover m deep far
for x in neg huge over dead; do python3 -I "$F" $x $x || exit 3; done
mount -t tmpfs -o size=20T,nr_inodes=99999999999 big big || exit 3
mount -t tmpfs -o size=1k tiny small
for f in -k -h -i -hi -P -T -a; do
    for x in neg huge over dead big small; do same $f $x; done
    same $f neg huge big nosuch small dead over
done
# One directory mounted over twice; a file system whose copy has the shorter path; 560 of one device.
mount -t tmpfs lower cover; mount -t tmpfs upper cover
mkdir -p long/er/path near; mount -t tmpfs srcfs long/er/path; mkdir long/er/path/sub
mount --bind long/er/path/sub near
mount -t tmpfs one m; mkdir m/a; i=0
while [ $i -lt 560 ]; do mkdir m/$i; mount --bind m/a m/$i; i=$((i + 1)); done
for x in cover near long/er/path m/500 m; do same $x; same -a $x; done
_list=listing
for f in -k -h -i -a "-t tmpfs" "-x tmpfs" "-a -t tmpfs" "-t fuse.fz" "-x fuse.fz"; do same $f; done
echo "rows of the 560: $("$K" df | grep -c "^one ")"
echo "the covered one: $("$K" df | grep -c "^lower ")"
_list=
# A source of 3,000 bytes, and a working directory outside the root.
python3 -I -c '
import ctypes
ctypes.CDLL(None).mount(b"/" + b"n" * 3000, b"far", b"tmpfs", 0, None)'
same far; same -h far small
mount -t tmpfs gone deep; mkdir deep/in; : > deep/in/f; cd deep/in; umount -l "$3/deep"
for x in . f; do
    "$K" df $x > "$3/k.out" 2>&1; echo "no name for the directory, $x: $? $(grep -c unreachable "$3/k.out")"
done
cd "$3"; umount neg huge over dead
echo done
NSEOF
mkdir "$WORK/mnt"
_ns=
if command -v python3 >/dev/null 2>&1 && unshare -m -r true 2>/dev/null; then
    _ns=$(unshare -m -r sh "$WORK/mounts.sh" "$BIN" "$ROOT/scripts/fusefs.py" "$WORK/mnt" 2>/dev/null) || _ns=
fi
if [ -z "$_ns" ]; then
    echo "skip: no unprivileged FUSE mount — sizes, dead servers and covered mounts compared nowhere"
else
    expect_eq "made-up file systems against GNU" "rows of the 560: 1
the covered one: 0
no name for the directory, .: 1 0
no name for the directory, f: 1 0
done" "$_ns"
fi

# --- 1.9.5: a device stands for the file system on it ---
# ⛔ `df /dev/sda1` answered for /dev, at exit 0.
_dev=$(awk '$1 ~ /^\/dev\// { print $1 }' /proc/self/mounts | while read -r _d; do
    if [ -b "$_d" ]; then echo "$_d"; break; fi; done)
if [ -n "$_dev" ]; then
    same_table "a mounted device" "$_dev"
    ln -s "$_dev" "$WORK/devlink"
    same_table "...through a symlink" "$WORK/devlink"
    expect_eq "...is not /dev's row" "$_dev" "$("$BIN" df "$WORK/devlink" | awk 'NR == 2 { print $1 }')"
    # ⛔ A relative name was looked for in the table as it stood, and never found.
    _was=$PWD
    cd "$WORK"; same_table "...through a symlink with a relative name" devlink
    cd /dev; same_table "...by its name in /dev" "${_dev#/dev/}"
    cd "$_was"
else
    echo "skip: no mounted block device to name"
fi
same_table "a device that is not mounted" /dev/null

# --- 1.9.5: a working directory whose name is longer than the kernel takes ---
if command -v python3 >/dev/null 2>&1; then
    mkdir "$WORK/deepcwd"
    expect_eq "df . and df FILE past 4,096 bytes" "0 2
0 2" "$(cd "$WORK/deepcwd" && python3 -I -c '
import os, subprocess, sys
for _ in range(20):
    os.mkdir("n" * 250); os.chdir("n" * 250)
open("f", "w").close()
for a in (".", "f"):
    r = subprocess.run([sys.argv[1], "df", a], capture_output=True)
    print(r.returncode, r.stdout.count(b"\n"))' "$BIN" 2>&1)"
fi

# --- 1.9.5: --help and --version anywhere among the options ---
# ⛔ They counted only as the first word: `df -h --help` was an unknown option.
expect_eq "df -h --help" "$("$BIN" df --help)" "$("$BIN" df -h --help 2>&1)"
expect_eq "df -h --version" "$("$BIN" df --version)" "$("$BIN" df -h --version 2>&1)"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
