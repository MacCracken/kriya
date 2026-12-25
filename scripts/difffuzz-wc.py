#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU `wc`, over counts, layout and operands.

Usage:  python3 scripts/difffuzz-wc.py build/kriya [cases] [seed]

Each case writes one to three files of words, white space, control characters and valid UTF-8, picks
counts and operands (files, `-`, a missing file, a directory, a FIFO's worth of standard input) and
compares the output, columns included, and the exit status.

⚠ The locale is C.UTF-8, since kriya reads UTF-8 whatever the locale. Only characters one column wide
are drawn, and no invalid UTF-8: kriya counts both its own way (see the header of `src/cmd/wc.cyr`).
⚠ GNU before 9.5 does not take a control character for part of a word: run it against a newer one.
"""
import os, random, shutil, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 2000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
ENV   = {"PATH": "/usr/bin:/bin", "LC_ALL": "C.UTF-8", "POSIXLY_CORRECT": "1"}

rnd = random.Random(SEED)
BITS = [b"a", b"word", b" ", b"\n", b"\t", b"\r", b"\f", b"\v", b"x y", b"\n\n", b"\n\v", b"\t\t"]
CTRL = [b"\0", b"\1", b"\x7f", b"\x1f", b"\x08", b"\x0e", b"\xc3\xa9", b"\xe2\x86\x92"]

def data():
    pool = BITS + (CTRL if rnd.random() < .5 else [])
    b = b"".join(rnd.choice(pool) for _ in range(rnd.randint(0, 40)))
    # ⚠ Longer than a read, and out of step with a word: the counts carry across both. Or with a read
    # ending somewhere in it.
    if rnd.random() < .15: return b"x" * (65536 - rnd.randint(0, len(b))) + b
    return b * rnd.choice([1, 1, 1, 40, 3000 if rnd.random() < .3 else 1])

d = tempfile.mkdtemp()
diff = 0
try:
    os.mkdir(d + "/dir")
    for i in range(N):
        ops = []
        for j in range(rnd.choice([0, 1, 1, 2, 3])):
            open(d + "/f%d" % j, "wb").write(data())
            ops.append("f%d" % j)
        if rnd.random() < .15: ops.append("missing")
        if rnd.random() < .10: ops.append("dir")
        if rnd.random() < .20: ops.append("-")
        if rnd.random() < .05: ops.append("-")
        rnd.shuffle(ops)
        argv = [o for o in ("-l", "-w", "-c", "-m", "-L") if rnd.random() < .35] + ops
        inp = data()
        open(d + "/in", "wb").write(inp)
        out = []
        piped = rnd.random() < .5
        skip = rnd.choice([0, 0, 5])
        if len(inp) % 4096 == 0:
            skip = 0            # GNU 9.12 subtracts the offset twice from such a size: `wc -c` says 65,526 for 65,531
        for cmd in (["/usr/bin/wc"], [KRIYA, "wc"]):
            if piped:
                out.append(subprocess.run(cmd + argv, cwd=d, env=ENV, input=inp, capture_output=True, timeout=20))
            else:
                with open(d + "/in", "rb") as fh:
                    os.lseek(fh.fileno(), skip, 0)
                    out.append(subprocess.run(cmd + argv, cwd=d, env=ENV, stdin=fh, capture_output=True, timeout=20))
        g, k = out
        if g.returncode != k.returncode or g.stdout != k.stdout:
            diff += 1
            if diff <= 10:
                print("DIFF wc", argv, "piped" if piped else "file")
                print("  gnu  ", g.returncode, g.stdout[:200])
                print("  kriya", k.returncode, k.stdout[:200])
finally:
    shutil.rmtree(d)

print("cases:", N, "seed:", SEED, "diff:", diff)
sys.exit(1 if diff else 0)
