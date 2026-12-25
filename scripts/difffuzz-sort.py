#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over sort's keys, orderings and modes.

Usage:  python3 scripts/difffuzz-sort.py build/kriya [cases] [seed]

Each case is a random input and a random command line. The input is of one KIND: mixed fields
(numbers, floats, unit suffixes, month names, versions, punctuation, control and high bytes, with
blanks in front), or one of those at its edges: any bytes, bytes at class borders, keys of 40 to 120
bytes that differ late, versions, long digit strings, floats at the ends of `long double`. The
command line: the global letters (`-b -d -f -g -h -i -M -n -r -R -V`), up to three `-k` keys with
character offsets and letters of their own, `-t` with any separator, `-s`, `-u`, `-z`,
`--sort=WORD`, the modes `-c`, `-C` and `-m` (of up to 40 files, past the sixteen merged at once),
`-o`, often over one of the inputs, and a budget of a few KiB (`-S`) that sends it all through
temporary runs. One case in five has few descriptors to do it with.

Each side runs under `LC_ALL=C` in its own copy of the files. Compared are stdout, the exit status,
`-o`'s file and the line `-c` names, never the rest of stderr, whose framing is kriya's own; and no
temporary file may be left. Every case carries `--random-source=FILE`, which makes GNU's shuffle
reproducible wherever `R` is. Incompatible letter sets (`-nd`, `-k1gM`) are generated on purpose now
and then: both sides must refuse them with exit 2.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`: it measures kriya against whatever coreutils is
installed. Run it by hand when `src/cmd/sort.cyr`, `src/lib/md5.cyr` or `src/lib/vercmp.cyr` changes,
and again in the `ubuntu:24.04` container. Character offsets stay small: GNU before 9.10 read a byte
out of bounds for offsets near SIZE_MAX, which `smoke-sort.sh` pins against the local GNU instead. GNU
9.4's `-h` also takes the byte 0x80 for a thousands separator: a difference there is not kriya's.
"""
import os, random, re, resource, shutil, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
GNU   = os.environ.get("GNU_SORT", "/usr/bin/sort")
ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
rnd = random.Random(SEED)

def digits(lo, hi):
    return "".join(rnd.choice("0123456789") for _ in range(rnd.randint(lo, hi)))

def mixed():
    r = rnd.random()
    if r < 0.14:     # integers, with signs and leading zeros
        s = rnd.choice(["", "", "-", "+", "0", "00"]) + digits(1, 4)
    elif r < 0.24:   # decimals
        s = rnd.choice(["", "-"]) + digits(0, 3) + "." + digits(0, 3)
    elif r < 0.32:   # floats for -g
        s = rnd.choice(["1e3", "-2.5e-3", "0x1p4", "0X1A", "inf", "-inf", "INF", "nan", "-nan",
                        "NaN(12)", "1e5000", "-0", "+0", ".5", "5.", "e5", "0x", "1e", "1e+"])
    elif r < 0.42:   # human sizes
        s = rnd.choice(["", "-"]) + digits(1, 3) + rnd.choice(["", ".5", ".0"]) + \
            rnd.choice("KkMGTPEZYRQxb ")
        s = s.rstrip()
    elif r < 0.52:   # months
        m = rnd.choice(["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct",
                        "nov", "dec", "ja", "mayday", "xyz", "j"])
        s = "".join(c.upper() if rnd.random() < 0.5 else c for c in m)
    elif r < 0.62:   # versions
        s = rnd.choice(["1.2", "1.10", "1.9", "1.2.3", "1.02", "1~rc1", "1.0~", "2a", "a2",
                        "foo-1.0.tar.gz", "foo-1.0a.tar.gz", "foo-1.10.tar.xz", ".a", "..", ".",
                        ".b1", "v1.2", "1.2-3", "1.2.3~beta", "x.y", "a.~b"])
    elif r < 0.85:   # short words, to make ties
        s = "".join(rnd.choice("aAbB_z-.,") for _ in range(rnd.randint(0, 3)))
    elif r < 0.92:   # control and high bytes, for -i and -d
        s = "".join(rnd.choice(["a", "\x01", "\x7f", "\xe9", "\x1b", "b", "!", "~"])
                    for _ in range(rnd.randint(1, 3)))
    else:
        s = ""
    return s

def num():
    return (rnd.choice(["", "-", "--", "+", " -"]) + rnd.choice(["", "0", "000"]) + digits(0, 22) +
            rnd.choice(["", ".", ".0", ".00", ".5", ".50", "." + digits(0, 22)]) +
            rnd.choice(["", "K", "k", "M", "e3", ",5", "Ki", "R", "Q", "m", "g", " K"]))

def general():
    return rnd.choice(["", "-", "+", " "]) + rnd.choice([
        "0x" + rnd.choice(["1.8p3", "f", ".8", "p1", "1p-16445", "1p-16446", "1p16383", "1p16384",
                           "0p5", "1.ffffffffffffffffp0", "1.ffffffffffffffff8p0"]),
        digits(0, 25) + "." + digits(0, 25),
        digits(1, 3) + "e" + rnd.choice(["", "+", "-"]) + digits(0, 5),
        rnd.choice(["inf", "INFINITY", "infinit", "nan", "nan(", "nan(x)", "nan(0x7)", "NAN", "na"]),
        rnd.choice(["1e4932", "1e4933", "1.18973149535723176502e4932", "1.18973149535723176503e4932",
                    "3.6e-4951", "1e-4951", "1e-4950", "18446744073709551615",
                    "18446744073709551616", "18446744073709551617", "0.1",
                    "0.10000000000000000000001"])])

def long():
    base = rnd.choice(["a" * 50, "0" * 60, "x1" * 30, " " * 20 + "q" * 40])
    cut = rnd.choice([7, 8, 9, 15, 16, 38, 39, 40, 41, 47, 48, 49, 55, 56])
    return base[:cut] + rnd.choice(["", "a", "b", "0", "1", ".", "~"]) + base[:rnd.randint(0, 60)]

def some(alphabet, most):
    return "".join(rnd.choice(alphabet) for _ in range(rnd.randint(0, most)))

ANY = [chr(c) for c in range(256)]
EDGE = [chr(c) for c in (0, 1, 9, 11, 12, 13, 32, 45, 46, 48, 49, 65, 97, 126, 127, 128, 255)]
# How each kind of field is made, and the ordering letters worth trying on it.
KINDS = {
    "mixed":   (mixed, "nghMVR"),
    "any":     (lambda: some(ANY, 6), "nghMVR"),
    "edge":    (lambda: some(EDGE, 5), "nghMVR"),
    "long":    (long, "nghMVR"),
    "version": (lambda: some("..~~-0019aA_z+:\xff ", 9), "V"),
    "number":  (num, "nh"),
    "general": (general, "g"),
}

def make_input(kind, seps, term, most):
    lines = []
    for _ in range(rnd.randint(0, most)):
        if lines and rnd.random() < 0.2:
            lines.append(rnd.choice(lines))
            continue
        out = rnd.choice(["", "", "", " ", "  ", "\t"])
        for i in range(rnd.randint(1, 4)):
            if i:
                out += rnd.choice(seps)
            out += KINDS[kind][0]()
        lines.append(out)
    if term == "\0" and rnd.random() < 0.3:      # under -z a newline is a blank
        lines = [l.replace(" ", "\n", 1) for l in lines]
    s = term.join(lines)
    if lines and rnd.random() < 0.8:
        s += term
    return s.encode("latin-1")

def letters(kind):
    s = ""
    t = ""
    if rnd.random() < 0.55:
        t = rnd.choice(KINDS[kind][1])
        s += t
        if rnd.random() < 0.03:                 # incompatible on purpose
            s += rnd.choice("nghMVRdi")
    for c in "bdfir":
        if c in "di" and t in "nghM" and t:     # -d and -i do not combine with these
            continue
        if rnd.random() < 0.12:
            s += c
    return "".join(rnd.sample(s, len(s)))

def pos(end):
    f = str(rnd.choice([1, 1, 2, 2, 3, 4, 5, 9]))
    if rnd.random() < 0.3:
        f += "." + str(rnd.choice([0 if end else 1, 1, 2, 3, 5, 8, 17, 60]))
    return f

def keyspec(kind):
    s = pos(False)
    if rnd.random() < 0.35:
        s += letters(kind)
    if rnd.random() < 0.72:
        s += "," + pos(True)
        if rnd.random() < 0.35:
            s += letters(kind)
    return s

# The arguments, the operands and `-o`'s file, with the inputs written in `d`.
def case(d):
    kind = rnd.choice(["mixed", "mixed", "mixed", "any", "edge", "long", "version", "number", "general"])
    args = []
    seps = [" ", "  ", "\t", ":", ","]
    if rnd.random() < 0.4:
        t = rnd.choice([":", " ", ",", "\t", "a", "0", "-", ".", "\n", "\\", "\\0"])
        sep = "\0" if t == "\\0" else t
        seps = [sep, sep, " ", sep + sep]
        args += rnd.choice([["-t", t], ["-t" + t], ["--field-separator", t], ["--field-separator=" + t]])
    g = letters(kind)
    if g and rnd.random() < 0.3:
        args.append("-" + g)
    else:
        args += ["-" + c for c in g]
    if rnd.random() < 0.05:
        # Whole words: kriya takes no prefix of one (ADR 0002).
        args.append("--sort=" + rnd.choice(["general-numeric", "human-numeric", "month", "numeric", "random", "version"]))
    for _ in range(rnd.choice([0, 0, 1, 1, 1, 2, 2, 3])):
        k = keyspec(kind)
        args += rnd.choice([["-k", k], ["-k" + k], ["--key=" + k], ["--key", k], ["-sk" + k], ["-uk", k]])
    if rnd.random() < 0.15:
        args.append("-s")
    if rnd.random() < 0.2:
        args.append("-u")
    term = "\n"
    if rnd.random() < 0.15:
        args.append("-z")
        term = "\0"
    # Always: GNU reads the file only when some key is random, `-k2R` included.
    args.append("--random-source=rs")
    most = 25
    if rnd.random() < 0.4:
        # Memory for a few lines only.
        args += rnd.choice([["-S", "1"], ["-S1b"], ["-S", "1500b"], ["-S2K"], ["-S", "9000b"], ["-S", "4K"]])
        args += ["-T", "tdir"]
        most = rnd.choice([25, 150, 400])
    if rnd.random() < 0.1:
        args.append("--batch-size=" + rnd.choice(["2", "3", "7", "30"]))
    if rnd.random() < 0.05:
        args.append("--parallel=" + rnd.choice(["1", "4"]))
    mode = rnd.random()
    n = rnd.choice([1, 1, 1, 2, 3])
    if mode < 0.14:
        args.append(rnd.choice(["-c", "--check", "--check=diagnose-first", "-C", "--check=quiet",
                                "--check=silent"]))
        n = 1
    elif mode < 0.35:
        args.append("-m")
        n = rnd.choice([1, 2, 3, 4, 15, 16, 17, 18, 31, 32, 33, 40])
        most = min(most, 60)
    files = ["f%d" % i for i in range(n)]
    for f in files:
        with open(os.path.join(d, f), "wb") as fh:
            fh.write(make_input(kind, seps, term, most))
    if mode < 0.35 and rnd.random() < 0.6:
        # Mostly check and merge what is sorted: by GNU, under the same options.
        pre = [a for a in args if a != "-m" and a != "-C" and a[:2] != "-c" and a[:7] != "--check"]
        for f in files:
            subprocess.run([GNU] + pre + ["-o", f, f], cwd=d, env=ENV, capture_output=True)
    if rnd.random() < 0.1:
        files.append(rnd.choice(files))
    out = None
    if mode >= 0.14 and rnd.random() < 0.15:
        out = rnd.choice(files + ["new"])
        args += ["-o", out]
    if out is None and rnd.random() < 0.15:
        files[rnd.randrange(len(files))] = "-"
    return args, files, out

def slurp(name):
    if not os.path.exists(name):
        return None
    with open(name, "rb") as fh:
        return fh.read()

def few():
    resource.setrlimit(resource.RLIMIT_NOFILE, (20, 20))

def run(cmd, d, out, limit=None):
    with open(os.path.join(d, "f0"), "rb") as stdin:
        p = subprocess.run(cmd, cwd=d, env=ENV, stdin=stdin, capture_output=True, timeout=60,
                           preexec_fn=limit)
    written = slurp(os.path.join(d, out)) if out else None
    line = None
    if p.returncode == 1:
        line = re.search(rb"(?::|line )(\d+)(?:: disorder|$)", p.stderr.split(b"\n")[0])
        line = line and line.group(1)
    return p.returncode, line, p.stdout, written

tmp = tempfile.mkdtemp(prefix="dfsort.")
gdir = os.path.join(tmp, "gnu")
kdir = os.path.join(tmp, "kriya")
salt = bytes(rnd.randrange(256) for _ in range(64))
diff = 0
refused = 0
for i in range(N):
    shutil.rmtree(gdir, ignore_errors=True)
    shutil.rmtree(kdir, ignore_errors=True)
    os.makedirs(os.path.join(gdir, "tdir"))
    with open(os.path.join(gdir, "rs"), "wb") as fh:
        fh.write(salt)
    args, operands, out = case(gdir)
    shutil.copytree(gdir, kdir)
    g = run([GNU] + args + operands, gdir, out)
    k = run([KRIYA, "sort"] + args + operands, kdir, out, few if rnd.random() < 0.2 else None)
    if g[0] == 2:
        refused += 1
    left = os.listdir(os.path.join(kdir, "tdir"))
    if g != k or left:
        diff += 1
        keep = os.path.join(tmp, "fail%d" % diff)
        shutil.copytree(kdir, keep)
        with open(os.path.join(keep, "args"), "w") as fh:
            fh.write(repr(args + operands) + "\n")
        if diff <= 12:
            print("DIFF %r" % (args + operands))
            print("  gnu rc=%d line %r %r %r" % (g[0], g[1], g[2][:300], g[3] and g[3][:300]))
            print("  kri rc=%d line %r %r %r" % (k[0], k[1], k[2][:300], k[3] and k[3][:300]))
            if left:
                print("  left behind:", left[:5])
print("sort: %d cases, %d refused by both, %d differ" % (N, refused, diff))
if diff:
    print("the files, as they were after kriya, are in", tmp)
else:
    shutil.rmtree(tmp)
sys.exit(1 if diff else 0)
