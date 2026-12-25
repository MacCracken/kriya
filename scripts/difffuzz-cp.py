#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over what `cp` and `mv` do to a tree.

Usage:  python3 scripts/difffuzz-cp.py build/kriya [cases] [seed]

Each case builds one small tree twice: a source and a destination directory with files, hard links
(some of them ACROSS the two), symlinks into and out of both, FIFOs and subdirectories under a few
shared names, so that most operands meet something. `cp` or `mv` then runs over it with drawn options
and operands, and the WHOLE tree is compared afterwards, the source included: types, permissions,
link text, contents and which names are one file, and the exit status with them. With a second file
system at /dev/shm half of the `mv` cases cross to it.

⛔ THE SOURCE IS HALF OF WHAT IS COMPARED. Every case in the smoke tests looked at the destination, and
`cp -Rf` emptied its own source, through a hard link, for as long as `-f` has existed.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as `difffuzz-ls-format.py`: it
measures kriya against whatever coreutils is installed. Run it by hand when `src/cmd/cp.cyr`,
`src/cmd/mv.cyr` or `src/lib/backup.cyr` changes. Built for GNU 9.12.

Every `cp` case has one of -f, -b, -n or a numbered backup, because without one kriya refuses an
existing destination and GNU does not (CLAUDE.md). Each remaining difference is put in a documented
class, or counted as unexplained; the exit status is 1 when any are.
"""
import collections, os, random, shutil, stat, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 500
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
NAMES = ["a", "b", "c"]
os.umask(0o022)

WORK = tempfile.mkdtemp(prefix="difffuzz-cp-")
OTHER = None
if os.path.isdir("/dev/shm") and os.stat("/dev/shm").st_dev != os.stat(WORK).st_dev:
    OTHER = tempfile.mkdtemp(prefix="difffuzz-cp-", dir="/dev/shm")
BINS = {}
for who, target in (("kriya", KRIYA), ("gnu", None)):
    d = os.path.join(WORK, "bin-" + who)
    os.mkdir(d)
    for u in ("cp", "mv"):
        os.symlink(target or shutil.which(u), os.path.join(d, u))
    BINS[who] = d


def plant(rnd, top, tag, others, fifos):
    """Fill the directory `top`; `others` collects the files that may be linked to."""
    def fill(d, depth):
        for n in NAMES:
            p, r = os.path.join(d, n), rnd.random()
            if r < 0.25:
                continue
            if r < 0.40 and others:
                try:
                    os.link(rnd.choice(others), p, follow_symlinks=False)
                    continue
                except OSError:
                    pass
            if r < 0.62 or depth == 2:
                with open(p, "w") as f:
                    f.write(tag + os.path.relpath(p, top) + "\n")
                os.chmod(p, rnd.choice([0o644, 0o600, 0o755, 0o444, 0o4755]))
                others.append(p)
            elif r < 0.76:
                os.symlink(rnd.choice(["a", "b", "c", "nowhere", "../s/a", "../d/b", "../a", "."]), p)
                others.append(p)
            elif r < 0.80:
                if fifos:
                    os.mkfifo(p)
            else:
                os.mkdir(p)
                fill(p, depth + 1)
                os.chmod(p, rnd.choice([0o755, 0o700, 0o2775]))
    fill(top, 0)


def build(rnd, root, far, fifos):
    os.mkdir(root)
    os.mkdir(root + "/s")
    d = far or root + "/d"
    os.mkdir(d)
    files = []
    plant(rnd, root + "/s", "S:", files, fifos)
    plant(rnd, d, "D:", [] if far else files, fifos)
    if far:
        os.symlink(far, root + "/d")


def snap(tops):
    """The tree as {name: description}. Hard links are numbered in order of name."""
    out, seen = {}, {}
    for tag, top in tops:
        for dp, dirs, files in os.walk(top):
            if len(dp) - len(top) > 200:                   # a copy that went into itself
                out["ENDLESS"] = "yes"
                dirs.clear()
                continue
            dirs.sort()
            for n in sorted(dirs + files):
                p = os.path.join(dp, n)
                st = os.lstat(p)
                what = "%s %04o" % (stat.filemode(st.st_mode)[0], stat.S_IMODE(st.st_mode))
                if stat.S_ISLNK(st.st_mode):
                    if tag == "" and p == top + "/d":
                        continue
                    what = "l " + os.readlink(p)
                elif stat.S_ISREG(st.st_mode):
                    with open(p, "rb") as f:
                        what += " " + repr(f.read())
                if not stat.S_ISDIR(st.st_mode) and st.st_nlink > 1:
                    what += " =%d" % seen.setdefault((st.st_dev, st.st_ino), len(seen))
                out[tag + os.path.relpath(p, top)] = what
    return out


def draw(rnd):
    util = rnd.choice(["cp", "cp", "mv"])
    over = rnd.choice([["-f"], ["-f"], ["-b"], ["-n"], ["--backup=numbered"], ["-f", "-b"]])
    opts = list(over)
    if util == "cp":
        opts += rnd.choice([["-R"], ["-R"], ["-a"], ["-a"], ["-R", "-L"], ["-R", "-H"], ["-Rp"], [], ["-P"], ["-d"],
                            ["-R", "--preserve=links"], ["-p"], ["-R", "-L", "--preserve=links"]])
    srcs = [rnd.choice(["s/a", "s/b", "s/c", "s/./a", "s/a/", "s/b/.", "d/a", "d/b", "s/a/b", "s"])
            for _ in range(rnd.choice([1, 1, 2, 3]))]
    dst = rnd.choice(["d", "d", "d/", "d/a", "d/b", "d/new", "s/b", "d/a/b"])
    if len(srcs) > 1 and rnd.random() < 0.9:
        dst = rnd.choice(["d", "d", "s", "d/."])
    return [util] + opts + srcs + [dst]


def why(argv, tree, k, g, err_k, err_g):
    """The documented class of a difference, or None."""
    util, opts = argv[0], argv[1:]
    if k[0] == 2 and g[0] == 1 and k[1] == tree == g[1]:
        return "a usage error is exit 2 (ADR 0008)"
    if "into itself" in err_k + err_g or "subdirectory of itself" in err_k + err_g:
        return "a directory into itself: refused before anything is made"
    if util == "mv" and "refusing to overwrite symbolic link to directory" in err_k:
        return "mv onto a symlink to a directory (ADR 0003)"
    if "cannot open" in err_g and "No such file" in err_g and "b" in "".join(opts):
        return "GNU moves the destination aside before it has opened the source"
    if "ENDLESS" in g[1] and "ENDLESS" not in k[1]:
        return "GNU copies the directory into itself without end"
    if any(a.endswith("/.") for a in argv[1:-1]) and "b" in "".join(opts):
        return "GNU deletes the file it should back up when the source ends in `/.`"
    if "cannot create fifo" in err_g and "-f" in opts:
        return "GNU's -RLf cannot put a FIFO in place of a file"
    if "will not create hard link" in err_g and "to directory" in err_g:
        return "GNU copies a source directory only once"
    if util == "mv" and any(a.endswith("/") for a in argv[1:-1]) and k[1] == g[1]:
        return "`mv x/`: the exit status only"
    onto_itself = any(os.path.normpath(os.path.join(argv[-1], os.path.basename(a.rstrip("/")))) == os.path.normpath(a)
                      for a in argv[1:-1])
    if onto_itself and "-n" in opts and k[1] == tree == g[1] and "cannot stat" in err_g:
        return "-n of a directory onto itself: there is nothing to do, so nothing is read"
    if onto_itself and "b" in "".join(opts) and "are the same file" in err_k and k[1] == tree:
        return "GNU moves its source aside as the backup, and copies the empty directory it made (ADR 0012)"
    if util == "mv" and k[0] and g[0]:
        return "a cross-device move that failed leaves nothing behind (ADR 0009)"
    if "will not overwrite just-created" in err_k:
        return "the just-created guard inside merged trees (ADR 0012)"
    if "not descending into the destination" in err_k:
        return "a walk that leads into the destination (ADR 0012)"
    if any("R" in o or o == "-a" for o in opts if not o.startswith("--")):
        if any(v.startswith("l ") for n, v in tree.items() if n.startswith("d") or n.startswith("X/")):
            return "a symlink at the destination of a -R walk is replaced (ADR 0003)"
    return None


def main():
    classes, bad = collections.Counter(), 0
    for i in range(N):
        seed = SEED * 1000003 + i
        rnd = random.Random(seed)
        argv, cross = draw(rnd), rnd.random() < 0.5
        far = OTHER + "/d" if OTHER and argv[0] == "mv" and cross else None
        state, res, err = rnd.getstate(), {}, {}
        for who in BINS:
            root = os.path.join(WORK, "t")
            subprocess.run(["chmod", "-R", "u+rwx", root], stderr=subprocess.DEVNULL)
            subprocess.run(["rm", "-rf", root] + ([far] if far else []))
            rnd.setstate(state)
            # ⚠ Reading or writing a FIFO waits for the other end, and without -R that is what `cp` does.
            build(rnd, root, far, argv[0] == "mv" or "-a" in argv or any("R" in o for o in argv))
            tops = [("", root)] + ([("X/", far)] if far else [])
            before = snap(tops)
            env = {"PATH": BINS[who] + ":/usr/bin:/bin", "LC_ALL": "C"}
            try:
                p = subprocess.run([BINS[who] + "/" + argv[0]] + argv[1:], cwd=root, env=env, timeout=3,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
                rc, err[who] = p.returncode, p.stderr.decode("latin-1")
            except subprocess.TimeoutExpired:
                rc, err[who] = "timeout", ""
            res[who] = (rc, snap(tops))
        k, g = res["kriya"], res["gnu"]
        if k == g:
            classes["the same"] += 1
            continue
        c = why(argv, before, k, g, err["kriya"], err["gnu"])
        if c:
            classes[c] += 1
            continue
        bad += 1
        if bad <= 10:
            print("--- case %d (seed %d): %s%s" % (i, SEED, " ".join(argv), "  [d on another fs]" if far else ""))
            print("    exit: kriya %s, gnu %s" % (k[0], g[0]))
            for n in sorted(set(k[1]) | set(g[1])):
                if k[1].get(n) != g[1].get(n):
                    print("    %-10s was %s\n      kriya    %s\n      gnu      %s"
                          % (n, before.get(n), k[1].get(n), g[1].get(n)))
            print("    kriya says: %s    gnu says:   %s" % (err["kriya"] or "nothing\n", err["gnu"] or "nothing\n"))
    for c, n in classes.most_common():
        print("%6d  %s" % (n, c))
    print("%6d  UNEXPLAINED of %d" % (bad, N))
    return 1 if bad else 0


try:
    rc = main()
finally:
    subprocess.run(["chmod", "-R", "u+rwx", WORK])
    for d in [WORK] + ([OTHER] if OTHER else []):
        shutil.rmtree(d, ignore_errors=True)
sys.exit(rc)
