#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over `find` expressions.

Usage:  python3 scripts/difffuzz-find.py build/kriya [cases] [seed] [read|delete|soup]

Each case is a random tree (files of telling sizes, ages and modes, links up, down and nowhere,
FIFOs, names with blanks and a newline, at times a directory without r or x) and a random command
line:

  read    an expression from find's grammar: tests, !, -a, -o, `,`, parentheses, -exec and
          -execdir in both forms, -prune, -depth, -maxdepth, -mindepth, under -P, -H and -L
  delete  the same with -delete, on two copies of the tree, which must end up equal
  soup    tokens in any order: accepted by both, or refused by both

Compared: standard output as a sorted list, the exit status, and the number of lines on standard
error (the texts differ). kriya exits 2 for a usage error where GNU exits 1 (ADR 0008).

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as the other `difffuzz-*.py`:
it measures kriya against whatever findutils is installed. Run it when `src/cmd/find.cyr`,
`src/lib/walk.cyr` or `src/lib/spawn.cyr` changes.

⚠ GNU's optimiser may put the cheaper side of an `-o` first, and an action or a -prune on the other
side is then never run: `-prune -mtime 5 -name '*' -o -name '[!a]*'` goes into every directory. So a
case that differs is asked again with each `A -o B` as `! ( ! ( A ) ! ( B ) )`, which it leaves as
written, and counts only if that differs too.

⚠ The trees are made four levels down in a directory of the script's own, and no link in them goes
up more than two, so a walk or a -delete that followed one would stay inside it.
"""
import os, random, shutil, subprocess, sys, tempfile, time

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 500
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
MODE  = sys.argv[4] if len(sys.argv) > 4 else "read"
GNU   = "/usr/bin/find"

ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "TZ": "UTC"}
R = random.Random(SEED)
NOW = time.time()
NAMES = ["a", "b", "ab", "abc", ".h", "d1", "x.c", "y.c", "A", "z z", "-n", "1", "22", "c.d", "n\nl"]


def plan():
    """A tree as a list of things to make, so that it can be made twice."""
    rec, dirs, seen = [("d", "t")], ["t"], {"t"}
    for _ in range(R.randint(3, 16)):
        p = R.choice(dirs)
        if p.count("/") > 5:
            p = "t"
        q = p + "/" + R.choice(NAMES)
        if q in seen:
            continue
        seen.add(q)
        k = R.choice("ddddffffflp")
        if k == "d":
            dirs.append(q)
            rec.append((k, q))
        elif k == "f":
            size = R.choice([0, 0, 1, 511, 512, 513, 1024, 1025, 2048, 1048576, 1048577])
            age = R.choice([0, 5, 59, 61, 3600, 86399, 86401, 172800, 90000]) + R.random()
            rec.append((k, q, size, age, R.choice([0o644, 0o755, 0o600, 0o4755, 0o444, 0])))
        elif k == "l":
            up = "../.." if p.count("/") > 1 else ".."
            rec.append((k, q, R.choice([".", "..", "nowhere", "a", "../a", "b", "ab", up, "a/b", "x.c/q"])))
        else:
            rec.append((k, q))
    if R.random() < 0.3 and len(dirs) > 1:
        rec.append(("mode", R.choice(dirs[1:]), R.choice([0, 0o500, 0o400, 0o300, 0o100])))
    return rec


def make(rec, base):
    os.makedirs(base)
    for r in rec:
        q = base + "/" + r[1]
        if r[0] == "d":
            os.mkdir(q)
        elif r[0] == "f":
            with open(q, "wb") as f:
                f.truncate(r[2])
            os.chmod(q, r[4])
            os.utime(q, (NOW - r[3], NOW - r[3]))
        elif r[0] == "l":
            os.symlink(r[2], q)
        elif r[0] == "p":
            os.mkfifo(q)
    open(base + "/ref", "w").close()
    os.utime(base + "/ref", (NOW - 3600, NOW - 3600))
    # Two copies of a tree must have the same times.
    for r in rec:
        if r[0] == "d":
            os.utime(base + "/" + r[1], (NOW - 7200 - len(r[1]), NOW - 7200 - len(r[1])))
    for r in rec:
        if r[0] == "mode":
            os.chmod(base + "/" + r[1], r[2])


def wipe(base):
    for d, ds, _ in os.walk(base):
        for x in ds:
            p = os.path.join(d, x)
            if not os.path.islink(p):
                os.chmod(p, 0o700)
    shutil.rmtree(base)


def num():
    return R.choice(["", "+", "-"]) + str(R.choice([0, 1, 2, 3, 5, 10]))


def sign():
    return R.choice(["", "+", "-"])


def test():
    k = R.randint(0, 18)
    if k <= 2:
        return ["-name", R.choice(["a", "*", "?", "*.c", "a*", ".*", "[ab]*", "[!a]*", "*b", "\\a",
                                   "x.[ch]", "-n", "* *", "[0-9]*"])]
    if k <= 4:
        return ["-type", R.choice("ffdddlps")]
    if k == 5:
        return ["-size", num() + R.choice(["", "b", "c", "k", "w", "M", "G"])]
    if k == 6:
        return ["-mtime", sign() + R.choice(["0", "1", "2", "0.5", "1.5"])]
    if k == 7:
        return ["-mmin", sign() + R.choice(["1", "2", "60", "0", "1440", "1.01"])]
    if k == 8:
        return ["-empty"]
    if k == 9:
        return ["-newer", R.choice(["t", "t/a", "ref"])]
    if k == 10:
        return ["-perm", R.choice(["", "-", "/"]) + R.choice(
            ["644", "755", "0", "111", "u=rw", "u+x", "g=u", "a+r", "4000", "u=rwX", "+s"])]
    if k == 11:
        return R.choice([["-uid", str(os.getuid())], ["-gid", "+1"], ["-nouser"], ["-user", "root"]])
    if k == 12:
        return ["-prune"]
    if k == 13:
        return R.choice([["-print"], ["-print0"], ["-print"]])
    if k == 14:
        return ["-maxdepth", str(R.randint(0, 4))]
    if k == 15:
        return R.choice([["-mindepth", str(R.randint(0, 3))], ["-depth"]])
    if k == 16:
        return R.choice([["-exec", "echo", "E", "{}", ";"], ["-exec", "echo", "P", "{}", "+"],
                         ["-execdir", "echo", "D", "{}", ";"], ["-execdir", "echo", "DP", "{}", "+"],
                         ["-exec", "test", "-f", "{}", ";"], ["-exec", "echo", "{}+{}", ";"]])
    if k == 17:
        return ["-regextype", "posix-basic", R.choice(["-regex", "-iregex"]),
                R.choice(["t/a.*", ".*/a", ".*", "t/[ab]*", ".*b.*", ".*/n.l"])]
    return ["-regextype", "posix-extended", R.choice(["-regex", "-iregex"]),
            R.choice(["t/(a|b).*", ".*/a+", "t(/[^/]+){2}", ".*/n.l", ".*[^x]l"])]


def expr(d=0):
    r = R.random()
    if d > 3 or r < 0.4:
        return test()
    if r < 0.5:
        return [R.choice(["!", "-not"])] + (test() if R.random() < 0.6 else ["("] + expr(d + 1) + [")"])
    if r < 0.65:
        return ["("] + expr(d + 1) + [")"]
    op = R.choice([[], [], ["-a"], ["-o"], ["-o"], ["-or"], ["-and"], [","]])
    return expr(d + 1) + op + expr(d + 1)


def command():
    pre = R.choice([[], [], [], ["-L"], ["-H"], ["-P"]])
    start = R.choice([["t"], ["t"], ["t"], ["t/"], ["t", "t/a"], ["t/a", "t/b"], ["./t"], ["t//"], ["t/."]])
    e = expr() if R.random() < 0.95 else []
    if MODE == "delete":
        # -L with -delete, and a start through a link, are kriya's own refusals (ADR 0010, 0027).
        pre = R.choice([[], ["-P"]])
        # ⚠ A test that needs a stat fails after the -delete, and GNU may look at a -name behind it
        # first, so those come before it only.
        stat = {"-size", "-mtime", "-mmin", "-empty", "-newer", "-perm", "-uid", "-gid", "-nouser", "-user"}
        if R.random() < 0.7 or stat & set(e):
            e = (["("] + e + [")"] if e else []) + ["-delete"]
        else:
            e = ["-delete"] + e
        if "-prune" in e and R.random() < 0.5:
            e = ["-depth"] + e
    elif MODE == "soup":
        parts = [test(), ["("], [")"], ["!"], ["-o"], ["-a"], [","], ["-o"], ["x"], [";"], ["+"],
                 ["-type", R.choice(["F", "z", "", "ff"])], ["-bogus"], ["-name"]]
        e = [x for _ in range(R.randint(1, 4)) for x in R.choice(parts)]
    return pre + start, e


def run(argv, cwd):
    try:
        p = subprocess.run(argv, cwd=cwd, env=ENV, capture_output=True, timeout=20, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "timeout", b"", b""
    return p.returncode, p.stdout, p.stderr


def listing(base):
    out = []
    for d, ds, fs in os.walk(base):
        for x in ds + fs:
            out.append(os.path.join(d, x)[len(base):])
    return sorted(out)


def lines(args, out):
    # Which entries share a batch is not specified, so with `+` it is the words that are compared.
    if "+" in args:
        return sorted(set(out.replace(b"\0", b"\n").split()))
    return sorted(out.replace(b"\0", b"\0\n").split(b"\n"))


def in_order(e):
    """The expression `e` with every `-o` written with `!` (see above)."""
    pos = 0

    def peek():
        return e[pos] if pos < len(e) else None

    def take():
        nonlocal pos
        pos += 1
        return e[pos - 1]

    def one():
        t = take()
        if t in ("!", "-not"):
            return [t] + one()
        if t == "(":
            return [t] + comma() + [take()]
        if t.startswith("-exec"):
            out = [t]
            while out[-1] not in (";", "+"):
                out.append(take())
            return out
        if t in ("-empty", "-nouser", "-prune", "-print", "-print0", "-depth", "-delete"):
            return [t]
        return [t, take()]

    def both():
        out = one()
        while peek() not in (None, ")", ",", "-o", "-or"):
            out += [take()] if peek() in ("-a", "-and") else one()
        return out

    def either():
        arms = [both()]
        while peek() in ("-o", "-or"):
            take()
            arms.append(both())
        if len(arms) == 1:
            return arms[0]
        return ["!", "("] + sum((["!", "("] + a + [")"] for a in arms), []) + [")"]

    def comma():
        out = either()
        while peek() == ",":
            out += [take()] + either()
        return out

    return comma()


def differs(args, k, g, trees):
    if k[0] == 2:
        return None if g[0] == 1 and g[1] == b"" else "kriya refuses, GNU does not"
    if g[0] == 1 and b"\n" not in g[2].rstrip(b"\n") and b"No such" not in g[2] and k[0] == 0:
        return "GNU refuses, kriya does not"
    if lines(args, k[1]) != lines(args, g[1]):
        return "standard output"
    # ⚠ In a directory without x every stat fails, and GNU asks what needs none before a test that does.
    unseen = [x for x in k[2].splitlines() if x.endswith(b": permission denied")]
    free = {"-name", "-regex", "-iregex"} & set(args)
    if free and k[0] == 1 and len(unseen) == k[2].count(b"\n") > g[2].count(b"\n"):
        return None
    if k[0] != g[0]:
        return "exit status"
    # ⚠ As a set, since GNU may never get to an -empty that would repeat one. And not with a batch,
    # nor with -delete where a directory cannot be searched: GNU then tries what it could not see too.
    if "+" not in args and b"arning" not in g[2] and not (trees and b"Permission denied" in g[2]):
        if len(set(k[2].splitlines())) != len(set(g[2].splitlines())):
            return "lines on standard error"
    if trees and listing(trees[0]) != listing(trees[1]):
        return "what is left of the tree"
    return None


def ask(top, rec, args, expression, gnus):
    """One case: what differs, or None, with both results. `gnus` is GNU's form of the expression."""
    one, two = top + "/1/2/3/k", top + "/1/2/3/g"
    make(rec, one)
    if MODE == "delete":
        make(rec, two)
    k = run([KRIYA, "find"] + args + expression, one)
    g = run([GNU] + args + gnus, two if MODE == "delete" else one)
    why = differs(args + expression, k, g, (one, two) if MODE == "delete" else None)
    wipe(one)
    if MODE == "delete":
        wipe(two)
    return why, k, g


top = tempfile.mkdtemp(prefix="kriya-find-")
bad = refused = moved = 0
try:
    for i in range(N):
        rec, (args, e) = plan(), command()
        if "-execdir" in e:
            # GNU ends at a directory it cannot enter; kriya names it and goes on.
            rec = [r for r in rec if r[0] != "mode"]
        why, k, g = ask(top, rec, args, e, e)
        refused += k[0] == 2
        if why and k[0] != 2 and {"-o", "-or"} & set(e):
            again, k, g = ask(top, rec, args, e, in_order(e))
            moved += again is None
            why = again
        if why:
            bad += 1
            if bad <= 10:
                print("DIFF #%d, %s: find %s\n  tree  %s" % (i, why, " ".join(map(repr, args + e)), rec))
                for who, r in (("kriya", k), ("GNU", g)):
                    print("  %-5s exit %s %r %r" % (who, r[0], r[1][:300], r[2][:300]))
    print("%d cases (%s, seed %d), %d differ, %d refused by both, %d where GNU ran an -o out of order"
          % (N, MODE, SEED, bad, refused, moved))
finally:
    if os.path.isdir(top):
        wipe(top)
sys.exit(1 if bad else 0)
