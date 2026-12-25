#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU `tr`, over SETs.

Usage:  python3 scripts/difffuzz-tr.py build/kriya [cases] [seed]

Each case builds one or two SETs out of ranges, classes, equivalence classes, `[c*N]`, escapes and
the pieces of broken ones, runs both sides over every byte value, and compares the output and
whether the SETs were refused.

⚠ A REFUSAL IS COMPARED AS A REFUSAL: kriya exits 2 for a usage error where GNU exits 1 (ADR 0008).
⚠ Counts stay under a few thousand. GNU walks a count out one at a time, so a large one measures
nothing but its patience.
"""
import os, random, subprocess, sys

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 2000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
ENV   = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}

rnd = random.Random(SEED)
CLASS = "alpha alnum digit lower upper space blank punct print graph cntrl xdigit".split()
DATA = (bytes(range(256)) + b"aabbccxxyyzz  AABB0011--[[]]\n\n::==**\\\\"
        + bytes([200, 200, 255, 255, 0, 0]))

def token():
    r = rnd.random()
    if r < .25:
        return rnd.choice("abcxyzABZ019 -[]:=*\\/~")
    if r < .40:
        return rnd.choice(["a-z", "A-Z", "0-9", "a-c", "x-z", "!-~", " -/", "c-a", "a-a"])
    if r < .55:
        return "[:" + rnd.choice(CLASS + ["lower", "upper"] * 4 + ["foo", ""]) + ":]"
    if r < .62:
        return "[=" + rnd.choice(["a", "b", "c", "=", "]", ":", "-", "\\n", "ab", ""]) + "=]"
    if r < .80:
        return ("[" + rnd.choice(["a", "b", "x", "-", "]", "*", ":", "=", "\\n", "\\]", "\\101"]) + "*"
                + rnd.choice(["", "", "", "", "", "", "2", "3", "010", "0", "10", "007", "300", "1500", "089", "b", " 3",
                              "+2", "-1", "\\062"]) + rnd.choice(["]"] * 9 + [""]))
    if r < .94:
        return rnd.choice(["\\n", "\\t", "\\\\", "\\-", "\\[", "\\]", "\\101", "\\60", "\\0", "\\7", "\\a",
                           "\\r", "\\177", "\\200", "\\377", "\\400", "\\d", "\\"])
    return rnd.choice(["\\0-\\10", "\\60-\\62", "a-\\145", "\\--/", "[a-c]", "\\x41", "[:", "[=", "[*]", "a\\-c",
                       "[\\:alpha:]", "\\[a*]", "[a\\*3]", "a" * 1100])

def one_set():
    s = "".join(token() for _ in range(rnd.choice([0, 1, 1, 1, 2, 2, 3, 4])))
    return s

FLAGS = [[], [], [], ["-s"], ["-d"], ["-ds"], ["-c"], ["-cs"], ["-cd"], ["-cds"], ["-t"], ["-ts"], ["-ct"], ["-cts"]]

diff = refused = 0
for i in range(N):
    flags = rnd.choice(FLAGS)
    f = "".join(flags)
    two = not ("d" in f and "s" not in f)
    if f in ("-s", "-cs") and rnd.random() < .4:
        two = False
    argv = flags + ["--", one_set()] + ([one_set()] if two else [])
    if rnd.random() < .1:
        argv = [a.replace("c", "C") if a.startswith("-") else a for a in argv]
    g = subprocess.run(["/usr/bin/tr"] + argv, input=DATA, env=ENV, capture_output=True, timeout=20)
    k = subprocess.run([KRIYA, "tr"] + argv, input=DATA, env=ENV, capture_output=True, timeout=20)
    if g.returncode != 0:
        refused += 1
        bad = k.returncode != 2 or k.stdout != b""
    else:
        bad = k.returncode != 0 or k.stdout != g.stdout
    if bad:
        diff += 1
        if diff <= 10:
            print("DIFF tr", repr(argv)[:200])
            print("  gnu  ", g.returncode, g.stderr[:120])
            print("  kriya", k.returncode, k.stderr[:120])

print("cases:", N, "seed:", SEED, "refused:", refused, "diff:", diff)
sys.exit(1 if diff else 0)
