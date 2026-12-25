#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU `uniq`, over options and input.

Usage:  python3 scripts/difffuzz-uniq.py build/kriya [cases] [seed]

Each case draws options, a METHOD for `--group` and `--all-repeated` among them, and a file whose
lines repeat, differ only in case, in a field, in their last byte, or by white space, sometimes
NUL-separated and sometimes longer than a read. It compares the output and the exit status.

⚠ A REFUSAL IS COMPARED AS A REFUSAL: kriya exits 2 for a usage error where GNU exits 1 (ADR 0008).
⚠ METHOD prefixes (`--group=sep`) are not drawn: kriya refuses them, on purpose (ADR 0002).
"""
import os, random, subprocess, sys

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 2000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
ENV   = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}

rnd = random.Random(SEED)
BITS = [b"a", b"A", b"b", b" ", b"  ", b"\t", b"x y", b"\v", b"\r", b"\xc3\xa9", b"\xff", b"[", b"{", b"@", b"`",
        b"Z", b"z"]

def data(z):
    term, other = (b"\0", b"\n") if z else (b"\n", b"\0")
    out = []
    long = rnd.random() < .04
    for _ in range(rnd.randint(0, 12)):
        r = rnd.random()
        if out and r < .4:
            line = out[-1]
        elif out and r < .5:
            line = out[-1].swapcase()
        elif out and r < .6:
            line = out[-1][:-1] + rnd.choice(BITS)
        else:
            line = b"".join(rnd.choice(BITS + [other]) for _ in range(rnd.randint(0, 6)))
            if long:
                line += b"q" * rnd.choice([65534, 65535, 65536, 65537, 131072]) + rnd.choice(BITS)
        out.append(line)
    d = term.join(out)
    return d + term if rnd.random() < .8 else d

def number():
    return rnd.choice(["0", "1", "2", "3", "5", "99999999999999999999", " 1", "+2", "65536", "", "x"])

def options():
    a = [o for o, p in (("-c", .2), ("-d", .2), ("-u", .25), ("-i", .3), ("-D", .2)) if rnd.random() < p]
    if rnd.random() < .15:
        a.append("--group" + rnd.choice(["", "=separate", "=prepend", "=append", "=both", "=none", "="]))
    if rnd.random() < .25:
        a.append("--all-repeated" + rnd.choice(["", "=separate", "=prepend", "=none", "=append"]))
    for o in ("-f", "-s", "-w"):
        if rnd.random() < .3:
            v = number()
            a += [o, v] if rnd.random() < .5 or v == "" else [o + v]
    z = rnd.random() < .3
    if z:
        a.append("-z")
    # The order matters for the METHODs. An option and its separate value stay together.
    groups, i = [], 0
    while i < len(a):
        n = 2 if a[i] in ("-f", "-s", "-w") else 1
        groups.append(a[i:i + n])
        i += n
    rnd.shuffle(groups)
    return [x for g in groups for x in g], data(z)

diff = refused = 0
for i in range(N):
    argv, inp = options()
    g = subprocess.run(["/usr/bin/uniq"] + argv, input=inp, env=ENV, capture_output=True, timeout=20)
    k = subprocess.run([KRIYA, "uniq"] + argv, input=inp, env=ENV, capture_output=True, timeout=20)
    if g.returncode != 0:
        refused += 1
        bad = k.returncode != 2 or k.stdout != b""
    else:
        bad = k.returncode != 0 or k.stdout != g.stdout
    if bad:
        diff += 1
        if diff <= 10:
            print("DIFF uniq", argv, inp[:120])
            print("  gnu  ", g.returncode, g.stdout[:120], g.stderr[:80])
            print("  kriya", k.returncode, k.stdout[:120], k.stderr[:80])

print("cases:", N, "seed:", SEED, "refused:", refused, "diff:", diff)
sys.exit(1 if diff else 0)
