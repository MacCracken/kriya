#!/bin/sh
# smoke-basename-dirname.sh — paired behavioural test for the two
# text-only path utilities. Both wrap primitives already in
# `src/lib/path.cyr` (tested at the unit level by `tests/kriya.tcyr`);
# this script covers the CLI surface and POSIX/GNU edges.

set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/kriya"

if [ ! -x "$BIN" ]; then
    echo "error: $BIN not built. Run: cyrius build src/main.cyr build/kriya" >&2
    exit 1
fi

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
    "$@" >/dev/null 2>&1 || rc=$?
    expect_eq "$name" "$expected" "$rc"
}

run_capture() {
    "$@" 2>/dev/null
}

# --- basename POSIX single-pair ---
expect_eq "basename /usr/bin/cp"     "cp"  "$(run_capture "$BIN" basename /usr/bin/cp)"
expect_eq "basename cp"              "cp"  "$(run_capture "$BIN" basename cp)"
expect_eq "basename /"               "/"   "$(run_capture "$BIN" basename /)"
expect_eq "basename ./cp"            "cp"  "$(run_capture "$BIN" basename ./cp)"
expect_eq "basename /a/b/"           "b"   "$(run_capture "$BIN" basename /a/b/)"
expect_eq "basename empty"           ""    "$(run_capture "$BIN" basename "")"

# --- basename with suffix ---
expect_eq "basename cp.exe .exe"     "cp"  "$(run_capture "$BIN" basename /usr/bin/cp.exe .exe)"
expect_eq "basename foo.log .log"    "foo" "$(run_capture "$BIN" basename foo.log .log)"
# Suffix only stripped if result has at least one byte (POSIX).
expect_eq "basename whole-suffix"    ".log" "$(run_capture "$BIN" basename .log .log)"
# Non-matching suffix is a no-op.
expect_eq "basename non-matching"    "foo.txt" "$(run_capture "$BIN" basename foo.txt .log)"

# --- basename -a (multiple) ---
out=$(run_capture "$BIN" basename -a /usr/bin/cp /var/log/foo /home/x)
expected="cp
foo
x"
expect_eq "basename -a multi" "$expected" "$out"

# --- basename -s SUFFIX (multiple + suffix) ---
out=$(run_capture "$BIN" basename -s .log /var/log/foo.log /var/log/bar.log)
expected="foo
bar"
expect_eq "basename -s" "$expected" "$out"

# --- basename -z (NUL terminator) ---
# ⚠ Compare BYTES, not `od`'s rendering. This asserted a string that encodes
# GNU od's three-column layout, its leading blank, and its spelling of NUL as
# `\0` — none of which are kriya's output. busybox od and BSD od pad and
# escape differently, so the test measured which od was installed.
out=$("$BIN" basename -z /usr/bin/cp | tr '\0' '@')
expect_eq "basename -z NUL-terminated" "cp@" "$out"

# --- an EMPTY -s still implies -a (1.9.5) ---
# ⛔ `basename -s "$ext" "$@"` with no $ext took the second file for a suffix, and dropped it.
for o in "-s" "--suffix"; do
    expect_eq "basename $o '' x.txt .txt" "x.txt
.txt" "$(run_capture "$BIN" basename "$o" "" x.txt .txt)"
done
expect_eq "basename -as '' with three operands" "b
d
e" "$(run_capture "$BIN" basename -as "" a/b c/d e)"
expect_eq "basename --suffix= with three operands" "b
d
e" "$(run_capture "$BIN" basename --suffix= a/b c/d e)"

# --- options end at the first operand, so a suffix may start with a dash ---
expect_eq "basename foo-bar -bar"    "foo"    "$(run_capture "$BIN" basename foo-bar -bar)"
expect_eq "basename foo-z -z"        "foo"    "$(run_capture "$BIN" basename foo-z -z)"
expect_eq "basename foo-a -a"        "foo"    "$(run_capture "$BIN" basename foo-a -a)"
expect_eq "basename x--help --help"  "x"      "$(run_capture "$BIN" basename x--help --help)"
expect_eq "basename -- -a/-b"        "-b"     "$(run_capture "$BIN" basename -- -a/-b)"
expect_eq "basename -z foo-z -z"     "foo@"   "$("$BIN" basename -z foo-z -z | tr '\0' '@')"

# --- basename errors ---
expect_exit "basename no args"       2 "$BIN" basename
expect_exit "basename too many"      2 "$BIN" basename a b c
expect_eq "basename names the operand too many" \
    "kriya basename: error: extra operand 'c'" "$("$BIN" basename a b c 2>&1 || true)"
expect_eq "basename without operands" "kriya basename: error: missing operand" "$("$BIN" basename 2>&1 || true)"

# --- dirname POSIX ---
expect_eq "dirname /a/b/c"           "/a/b" "$(run_capture "$BIN" dirname /a/b/c)"
expect_eq "dirname a/b"              "a"    "$(run_capture "$BIN" dirname a/b)"
expect_eq "dirname a"                "."    "$(run_capture "$BIN" dirname a)"
expect_eq "dirname /a"               "/"    "$(run_capture "$BIN" dirname /a)"
expect_eq "dirname /"                "/"    "$(run_capture "$BIN" dirname /)"
expect_eq "dirname empty"            "."    "$(run_capture "$BIN" dirname "")"
expect_eq "dirname /a/b/"            "/a"   "$(run_capture "$BIN" dirname /a/b/)"

# ⛔ The slashes before the last component go as well as the ones after it (1.9.5): `$(dirname
# "$dir/$file")` with a $dir that ends in a slash gave `$dir/`, which compares unequal to `$dir`.
expect_eq "dirname a//b"             "a"    "$(run_capture "$BIN" dirname a//b)"
expect_eq "dirname /tmp//foo"        "/tmp" "$(run_capture "$BIN" dirname /tmp//foo)"
expect_eq "dirname a///b//"          "a"    "$(run_capture "$BIN" dirname a///b//)"
expect_eq "dirname //a//b"           "//a"  "$(run_capture "$BIN" dirname //a//b)"
expect_eq "dirname ///a"             "/"    "$(run_capture "$BIN" dirname ///a)"
expect_eq "dirname //"               "/"    "$(run_capture "$BIN" dirname //)"
expect_eq "dirname a//"              "."    "$(run_capture "$BIN" dirname a//)"

# --- every short path of these five bytes, against the local GNU ---
if command -v python3 >/dev/null && [ -x /usr/bin/basename ] && [ -x /usr/bin/dirname ]; then
    out=$(BIN="$BIN" python3 - <<'PY'
import itertools, os, subprocess
paths = ["".join(p) for n in range(6) for p in itertools.product("/a.b", repeat=n)]
paths = [p for p in paths if "aa" not in p and "bb" not in p and "ab" not in p and "ba" not in p]
bad = 0
for u, o in (("dirname", ["-z"]), ("basename", ["-az"]), ("basename", ["-z", "-s", "b"]),
             ("basename", ["-z", "-s", ".a"])):
    for i in range(0, len(paths), 200):
        part = paths[i:i + 200]
        g = subprocess.run(["/usr/bin/" + u] + o + ["--"] + part, capture_output=True).stdout.split(b"\0")
        k = subprocess.run([os.environ["BIN"], u] + o + ["--"] + part, capture_output=True).stdout.split(b"\0")
        bad += sum(1 for a, b in zip(g, k) if a != b) + abs(len(g) - len(k))
print("%d paths, %d differences" % (len(paths) * 4, bad) if len(paths) > 500 else "too few paths")
PY
)
    expect_eq "short paths against GNU" "0 differences" "${out#*, }"
fi

# --- dirname multiple operands (GNU) ---
out=$(run_capture "$BIN" dirname /usr/bin /var/log /home/x)
expected="/usr
/var
/home"
expect_eq "dirname multi" "$expected" "$out"

# --- dirname -z ---
out=$("$BIN" dirname -z /usr/bin/cp | od -An -c | head -1 | tr -s ' ')
expect_eq "dirname -z" " / u s r / b i n \\0" "$out"

# --- dirname errors ---
expect_exit "dirname no args"        2 "$BIN" dirname

# --- pipe-friendly composition ---
out=$(printf '%s\n' /a/b/c | "$BIN" basename - 2>/dev/null || true)
# `-` is treated as a literal path, not stdin; result is "-".
expect_eq "basename dash literal"    "-" "$(run_capture "$BIN" basename -)"

# --- summary ---
TOTAL=$((PASS + FAIL))
printf "%d passed, %d failed (%d total)\n" "$PASS" "$FAIL" "$TOTAL"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
