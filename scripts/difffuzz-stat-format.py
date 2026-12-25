#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over `stat`'s formats: directives, and --printf's escapes.

Usage:  python3 scripts/difffuzz-stat-format.py build/kriya [formats] [seed]

Random formats of one to four `%[flags][width][.precision][H|L]C` directives
are rendered for a regular file, an empty file, a directory, a symlink,
`/dev/null`, standard input (`-`) and files dated before 1970, under
`TZ=UTC LC_ALL=C`, and the stdout bytes, the exit status's zero-ness and the
number of lines on stderr are compared against the GNU binary on the host.
Half of them go to `--printf`, with a backslash escape after each directive.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as
`difffuzz-ls-format.py`: it measures kriya against whatever coreutils is
installed. Run it by hand when `src/cmd/stat.cyr`'s engine changes, and again
in the `ubuntu:24.04` container.

⚠ TWO KNOWN, DELIBERATE DIFFERENCES are skipped rather than counted:
  - atime on the SYMLINK. Printing ` -> target` reads the link, which bumps its
    atime on a strictatime mount, so whichever binary runs second sees the
    other's read. A format with `%x` / `%X` on the link is not comparable.
  - GNU's stray `s` after `%N` on a symlink under the `0`, `#`, `+`, space, `'` or `I`
    flag (`%0N` prints `'l' -> 'f's`). kriya does not reproduce it: the byte is
    GNU appending its own conversion character to a format it built.
"""
import os, random, shutil, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1

ENV   = {"PATH": "/usr/bin:/bin", "TZ": "UTC", "LC_ALL": "C"}
CONVS = "nNAFUGmxyzwsbBohiugdrafDRtTXYZW"

# After a backslash: every escape GNU knows, octal and hex of every length, and some it does not know.
ESCS  = ["a", "b", "e", "f", "n", "r", "t", "v", '"', "\\", "'", "c", "q", "0", "7", "12", "101",
         "0101", "777", "8", "x", "x4", "x41", "x412", "xg", "x4g", ""]

rnd = random.Random(SEED)

def rand_fmt(escapes):
    parts = []
    for _ in range(rnd.randint(1, 4)):
        d = "%" + "".join(rnd.choice("-0+ #'") for _ in range(rnd.randint(0, 2)))
        if rnd.random() < 0.6:
            d += str(rnd.randint(0, 25))
        if rnd.random() < 0.5:
            d += "." + (str(rnd.randint(0, 13)) if rnd.random() < 0.8 else "")
        c = rnd.choice(CONVS)
        # `H` / `L` split a device number, so they only mean something before d/r.
        if c in "dr" and rnd.random() < 0.4:
            d += rnd.choice("HL")
        parts.append(d + c + rnd.choice(["|", " ", ""]))
        if escapes:
            parts.append("\\" + rnd.choice(ESCS))
    return "".join(parts)

# Is `k` exactly `g` with at most `limit` of GNU's stray `s` bytes removed? The
# byte follows the padded target, so it can land anywhere in the line.
def stray_s_only(g, k, limit):
    i = j = dropped = 0
    while i < len(g):
        if j < len(k) and g[i] == k[j]:
            i += 1; j += 1
        elif g[i:i + 1] == b"s" and dropped < limit:
            i += 1; dropped += 1
        else:
            return False
    return j == len(k) and dropped > 0

d = tempfile.mkdtemp()
try:
    with open(os.path.join(d, "f"), "w") as fh:
        fh.write("hello!\n")
    os.chmod(os.path.join(d, "f"), 0o640)
    open(os.path.join(d, "empty"), "w").close()
    os.mkdir(os.path.join(d, "dir"))
    os.symlink("f", os.path.join(d, "ln"))
    ops = ["f", "empty", "dir", "ln", "/dev/null", "-"]
    # ⚠ Before 1970 a time is its second rounded DOWN and a fraction, and `%.3Y` has to put them
    # together: -1 and 500000000 is -0.500.
    for sec in (-1, -2, -302486400):
        for nsec in (0, 1, 123456789, 500000000, 999999999):
            old = "old%d.%d" % (sec, nsec)
            open(os.path.join(d, old), "w").close()
            t = sec * 10**9 + nsec
            os.utime(os.path.join(d, old), ns=(t, t))
            ops.append(old)
    bad = skipped = 0
    for _ in range(N):
        esc = rnd.random() < 0.5
        fmt, op = rand_fmt(esc), rnd.choice(ops)
        opt = "--printf=" if esc else "--format="
        if op == "-" and "m" in fmt:           # there is no path to walk up from: GNU says so too
            continue
        if op == "ln" and ("x" in fmt or "X" in fmt):
            skipped += 1
            continue
        res = []
        for cmd in (["/usr/bin/stat"], [KRIYA, "stat"]):
            with open(os.path.join(d, "f")) as fh:
                res.append(subprocess.run(cmd + [opt + fmt, op], cwd=d, env=ENV, stdin=fh,
                                          capture_output=True, timeout=20))
        g, k = res
        if g.stdout == k.stdout and (g.returncode == 0) == (k.returncode == 0) \
                and g.stderr.count(b"\n") == k.stderr.count(b"\n"):
            continue
        if op == "ln" and "N" in fmt and stray_s_only(g.stdout, k.stdout, fmt.count("N")):
            skipped += 1
            continue
        bad += 1
        if bad <= 10:
            print("DIFF %r %s\n   gnu %r %r rc=%d\n   kri %r %r rc=%d" % (
                opt + fmt, op, g.stdout[:120], g.stderr[:120], g.returncode,
                k.stdout[:120], k.stderr[:120], k.returncode))
finally:
    shutil.rmtree(d, ignore_errors=True)
print("%d formats, %d differ, %d skipped (known, see the header)" % (N, bad, skipped))
sys.exit(1 if bad else 0)
