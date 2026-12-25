#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over name quoting, in every style.

Usage:  python3 scripts/difffuzz-quote.py build/kriya [names] [seed]

A directory of random names is listed in each of GNU's nine quoting styles, plain, under `-F` (which
quotes its own indicators), `-p`, `-m` (which quotes its separator) and `-q`, and rendered by `stat`'s
`%N`; under `LC_ALL=C`, and compared name by name with the GNU binaries on the host.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as
`difffuzz-ls-format.py`: it measures kriya against whatever coreutils is
installed. Run it by hand when `src/lib/quote.cyr` changes. ⚠ Against 9.12: an
older one does not quote the comma under `-m`, quotes every name of `%N`, and
(9.4) writes a name that starts with a newline and holds a `'` as another one.

⭐ It found two defects at 1.6.12 that 286 hand-derived cases and a 3,000-name
`%N` fuzz had not: a name that is exactly `{` or `}` is shell syntax and GNU
quotes it, and a leading `-` is NOT quoted — the 1.5.3 table said it was.
⭐ And two at 1.9.5: `~` before a `'`, and the whole of `-F`'s rule. Half the names are drawn from a
few bytes since then: a rule about two of them meets both only that way.

⛔ EVERY NAME GOES AFTER `--`, on both sides. The leading-`-` defect was born
from a harness that handed GNU `ls` a `-X` name without it: GNU parsed an
option, printed something else, and the difference was recorded as a quoting
rule. A name that parses as an option measures the option parser, not quoting.
"""
import os, random, shutil, subprocess, sys, tempfile

# ⚠ ABSOLUTE. Every comparison runs with cwd set to a throwaway directory.
KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 1000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1

ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
STYLES = ("literal", "shell", "shell-always", "shell-escape", "shell-escape-always",
          "c", "escape", "locale", "clocale")
# ⚠ `ls` writes a newline in a name as `?` off a tty, GNU from 9.12 and kriya from 1.8.11 (ADR 0031),
# and 9.4–9.11 write the byte. `--show-control-chars` turns the rule off on every version, and so does
# `--zero`, so the comparison measures the quoting alone; `smoke-ls.sh` tests the rule. `-q` hides the
# newline everywhere.
FORMS = (["-1", "--zero"], ["-1F", "--zero"], ["-1p", "--zero"],
         ["-m", "-w0", "--show-control-chars"], ["-1", "-q"])
# ⚠ Weighted toward the bytes the quoting rules are ABOUT. A uniform draw over
# 1-255 almost never produces a one-byte `{` or a `'` next to a control byte.
SPECIAL = [ord(c) for c in "'\"\\$`!#~ =[]{}*?;&|<>()\t\n-^%:,@"]
FEW     = [ord(c) for c in "'~#@=:,|{ a\n\\"]

rnd = random.Random(SEED)
names = set()
while len(names) < N:
    # ⚠ ONE-BYTE NAMES ON PURPOSE: whether a byte is special can depend on it
    # being the whole name (`{`), which a length drawn from 1-12 rarely tests.
    length = 1 if rnd.random() < 0.2 else rnd.randint(1, 12)
    few = rnd.random() < 0.5
    b = bytearray()
    for _ in range(length):
        r = rnd.random()
        if few:
            b.append(rnd.choice(FEW))
        elif r < 0.35:
            b.append(rnd.choice(SPECIAL))
        elif r < 0.6:
            b.append(rnd.randint(97, 122))
        else:
            c = rnd.randint(1, 255)
            while c == 47:
                c = rnd.randint(1, 255)
            b.append(c)
    if bytes(b) not in (b".", b".."):
        names.add(bytes(b))

d = tempfile.mkdtemp()
files = sorted(names)
diff = cases = 0

def compare(cmd, args, sep):
    """One run of each side; the names that differ. Both list in byte order, so they pair up."""
    global diff, cases
    g = subprocess.run([b"/usr/bin/" + cmd] + args, cwd=d, env=ENV, capture_output=True, timeout=60)
    k = subprocess.run([KRIYA.encode(), cmd] + args, cwd=d, env=ENV, capture_output=True, timeout=60)
    cases += 1
    if g.stdout == k.stdout and g.returncode == k.returncode:
        return
    gl, kl = g.stdout.split(sep), k.stdout.split(sep)
    if b"-1F" in args:
        # ⚠ The one deliberate difference (`_q_ind` in quote.cyr): GNU's `"a'\\@b"` is another name to a
        # shell, and kriya writes `"a'@b"`.
        gl = [x.replace(b"\\", b"") if x[:1] == b'"' and b"always" in args[-1] else x for x in gl]
    bad = [(x, y) for x, y in zip(gl, kl) if x != y]
    if len(gl) != len(kl) or g.returncode != k.returncode:
        bad.append((b"%d fields, exit %d" % (len(gl), g.returncode), b"%d fields, exit %d" % (len(kl), k.returncode)))
    diff += len(bad)
    if bad:
        print("DIFF", len(bad), "in", b" ".join([cmd] + (args if cmd == b"ls" else args[:1])).decode())
        for x, y in bad[:5]:
            print("   gnu %r" % x)
            print("   kri %r" % y)

try:
    for nm in files:
        open(os.path.join(d.encode(), nm), "wb").close()
    for style in STYLES:
        for form in FORMS:
            sep = b"\0" if "--zero" in form else (b", " if "-m" in form else b"\n")
            # The style after `--zero`, which sets it to literal.
            compare(b"ls", [b"-A"] + [a.encode() for a in form] + [b"--quoting-style=" + style.encode()], sep)
    for at in range(0, len(files), 500):
        compare(b"stat", [b"--printf=%N\\0", b"--"] + files[at:at + 500], b"\0")
finally:
    shutil.rmtree(d, ignore_errors=True)
print("%d names in %d renderings, %d differ" % (len(files), cases, diff))
sys.exit(1 if diff else 0)
