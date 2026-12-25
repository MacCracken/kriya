#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over `cut`.

Usage:  python3 scripts/difffuzz-cut.py build/kriya [cases] [seed]

Draws a LIST of up to six ranges (overlapping, touching, open, out of order), a mode (`-b`, `-b -n`,
`-c`, `-f`), and the options that go with it: `-d`, NUL and newline included, `-s`, `-z`,
`--complement` and `--output-delimiter`, the empty one included. The input, on a pipe or as one or two
files, is made of a small alphabet of delimiters, valid and broken UTF-8, NULs and line ends, with now
and then a line longer than one 64 KiB read. stdout and the exit status are compared.

⭐ kriya reads standard input a few bytes at a time: `cut` works on what a read brought, so every place
in a line has to be one where a read can end. A SOCK_SEQPACKET socket gives each read one packet.

⚠ GNU coreutils 9.12 is what it was written against. An older `cut` has no characters under `-c`
(they were bytes), so expect those to differ. Run it by hand when `src/cmd/cut.cyr` or
`src/lib/lines.cyr` changes.

Two differences are chosen, and not drawn. `--complement` of a LIST that selects every field leaves nothing to print,
and GNU then stops looking for the delimiter, so a line without one, which `-f` prints whole, becomes
an empty line. kriya prints it whole, as with any other LIST. And under `-b -n` GNU loses a character
of three bytes or more that begins in one range and ends in another with a gap between them: `-b3,5`
drops what `-b5` prints. kriya prints it, as POSIX says, so `-n` gets characters of two bytes here.
"""
import os, random, shutil, socket, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 1000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1

ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C.UTF-8"}
rnd = random.Random(SEED)

ATOMS = [b"a", b"b", b"c", b"dd", b":", b":", b":", b"\n", b"\n", b"\0", b"\t", b" ",
         "\u00e9".encode(), "\u20ac".encode(), "\U0001d11e".encode(), "e\u0301".encode(),
         b"\xff", b"\xe2\x82", b"\xc3", b"\xa9", b"\xed\xa0\x80", b"\xf4\x90\x80\x80", b"abcdefghijklmnop"]
SHORT = [a for a in ATOMS if a not in ("\u20ac".encode(), "\U0001d11e".encode(), b"\xe2\x82")]


def data(atoms):
    out = b"".join(rnd.choice(atoms) for _ in range(rnd.choice([0, 1, 3, 10, 40, 200])))
    if rnd.random() < 0.03:
        big = rnd.choice([65534, 65535, 65536, 65537, 131072, 200000])
        unit = rnd.choice([b"x", b"ab:", "\u00e9".encode(), b"a:"])
        out += (unit * (big // len(unit) + 1))[:big] + rnd.choice([b"", b"\n", b"\nend:x\n"])
    return out


def pos():
    return str(rnd.choice([1, 1, 2, 2, 3, 4, 5, 6, 8, 9, 16, 17, 40, 65535, 65536, 65537, 9999999]))


def lst():
    items = []
    for _ in range(rnd.choice([1, 1, 2, 3, 6])):
        a, b = sorted([int(pos()), int(pos())])
        items.append(rnd.choice([str(a), str(a), "%d-%d" % (a, b), "%d-%d" % (a, a + 1), "%d-" % a, "-%d" % b]))
    return ",".join(items)


def everything(l):
    """1 when the LIST covers every position."""
    at = 0
    for lo, hi in sorted((int(r.split("-")[0] or 1), r) for r in l.split(",")):
        if lo > at + 1:
            return False
        end = hi.split("-")[-1] if "-" in hi else hi
        if end == "":
            return True
        at = max(at, int(end))
    return False


def run(argv, cwd, inp):
    try:
        p = subprocess.run(argv, cwd=cwd, env=ENV, input=inp, capture_output=True, timeout=20)
        return p.stdout, p.returncode
    except subprocess.TimeoutExpired:
        return b"<timeout>", -1


def run_in_parts(argv, cwd, inp):
    """As `run`, with `inp` a packet at a time."""
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    ours.settimeout(20)
    most = rnd.choice([1, 2, 5, 20]) if len(inp) < 3000 else rnd.choice([30000, 65536])
    parts, at = [], 0
    while at < len(inp):
        parts.append(inp[at:at + rnd.randint(1, most)])
        at += len(parts[-1])
    with tempfile.TemporaryFile() as out:
        p = subprocess.Popen(argv, cwd=cwd, env=ENV, stdin=theirs, stdout=out, stderr=subprocess.DEVNULL)
        theirs.close()
        try:
            for part in parts:
                ours.send(part)
        except ConnectionError:
            pass                                    # it did not want the rest
        ours.close()
        try:
            rc = p.wait(20)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
            rc = -1
        out.seek(0)
        return out.read(), rc


d = tempfile.mkdtemp()
bad = 0
try:
    for _ in range(N):
        l = lst()
        mode = rnd.choice(["b", "n", "c", "f", "f", "f"])
        argv = [{"b": "-b", "n": "-nb", "c": "-c", "f": "-f"}[mode] + l]
        if mode == "f":
            if rnd.random() < 0.85:
                argv.append("-d" + rnd.choice([":", ":", ":", "a", " ", "\n"]))
            elif rnd.random() < 0.5:
                argv.append("--delimiter=")
            if rnd.random() < 0.3:
                argv.append("-s")
        if rnd.random() < 0.2:
            argv.append("-z")
        if rnd.random() < 0.3 and not (mode == "f" and everything(l)):
            argv.append("--complement")
        if rnd.random() < 0.35:
            argv.append("--output-delimiter=" + rnd.choice([":", "", "--", "\n", "a"]))
        atoms = SHORT if mode == "n" else ATOMS
        inp = data(atoms)
        r = rnd.random()
        if r < 0.3:
            for name in ("one", "two"):
                with open(os.path.join(d, name), "wb") as f:
                    f.write(data(atoms))
            argv += rnd.choice([["one"], ["one", "two"], ["one", "-", "two"], ["one", "missing", "two"]])
        g = run(["/usr/bin/cut"] + argv, d, inp)
        k = run_in_parts([KRIYA, "cut"] + argv, d, inp)
        if g != k:
            bad += 1
            if bad <= 10:
                print("DIFF cut %r < %r\n  GNU   %r\n  kriya %r" % (argv, inp[:200], (g[0][:200], g[1]), (k[0][:200], k[1])))
finally:
    shutil.rmtree(d, ignore_errors=True)

print("%d cases, %d unexplained differences" % (N, bad))
sys.exit(1 if bad else 0)
