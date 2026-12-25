#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over `ls`'s format x width matrix, and over whole listings.

Usage:  python3 scripts/difffuzz-ls-format.py build/kriya [dirs] [seed]

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh` — those run kriya against
itself under the poisoned allocator; this runs kriya against the GNU binary on
the host, so it needs coreutils present and it is only as authoritative as the
version installed. Run it by hand when `ls`'s layout changes, and re-run it in
the `ubuntu:24.04` container as well, because the two coreutils differ. ⚠ kriya's widths and its
newline are 9.12's, so an older one differs wherever a line is exactly full.

Each directory of plain files is listed in every format and width. Then a TREE of everything a file
can be (links that dangle or loop, sockets, setuid bits, hard links, dates and sizes from end to end,
names of any bytes) is listed under any options, $LS_COLORS, $TERM and widths, on a pipe and on a
terminal, and the bytes, the number of diagnostics and success or failure are compared (1.9.5).

⭐ It has earned its keep twice: it derived GNU's column separator rule (three
plausible models passed every hand-written case and only this separated them),
and it caught the column-fit model on the pass that widened its entry counts.
⭐ The trees are where 1.9.5 found what was wrong between colour, width and quoting.

⛔ COMPARES BYTES, NOT LINES. The column POSITIONS were already identical before
1.6.8 while the separators were not — GNU tabs between columns and kriya used
spaces — so a comparison that strips whitespace passes over the exact defect
this release fixes. Everything goes through `cat -A`.
"""
import fcntl, os, pty, random, select, shutil, socket, struct, subprocess, sys, tempfile, termios, time

# ⚠ ABSOLUTE. Every comparison runs with cwd set to a throwaway fixture
# directory, so a relative `build/kriya` resolves to nothing there.
KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 40
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1

FMT = ["-C", "-x", "-m", "-1", "", "--format=vertical", "--format=across",
       "--format=commas", "--format=single-column", "-C -1", "-1 -C", "-x -m", "-m -x"]
WID = ["-w 1", "-w 5", "-w 7", "-w 8", "-w 9", "-w 16", "-w 17", "-w 20", "-w 33",
       "-w 40", "-w 79", "-w 80", "-w 81", "-w 200", "-w 0", ""]
EXTRA = ["", "-i", "-F", "-a", "-r", "-t", "-i -F"]

def run(argv, cwd):
    env = dict(os.environ); env.pop("COLUMNS", None)
    p = subprocess.run(argv, cwd=cwd, capture_output=True, env=env, timeout=20)
    return p.returncode, p.stdout

diff = total = 0
examples = []
for i in range(N):
    rnd = random.Random(SEED * 7919 + i)
    d = tempfile.mkdtemp()
    # ⚠ Name LENGTHS are the variable that moves column boundaries on and off a
    # tab stop, so they are drawn per-entry rather than fixed.
    #
    # ⛔ AND THE COUNT MATTERS AS MUCH AS THE LENGTH. This capped at 26 entries and
    # missed a whole-column divergence: GNU seeds every column at 3 and re-tests the
    # fit only when one GROWS, so a directory of UNIFORMLY SHORT names gets one more
    # column than an arithmetic fit test allows — visible first at 52 one-character
    # names. Both knobs are widened: up to 120 entries, and a uniform-length mode
    # that keeps every column inside the 3-wide seed.
    if rnd.random() < 0.35:
        L = rnd.choice([1, 1, 2, 3])
        pool = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        want = rnd.randint(20, 120)
        seen = set()
        while len(seen) < want:
            nm = "".join(rnd.choice(pool) for _ in range(L))
            if nm in seen or len(seen) >= 62 ** L: break
            seen.add(nm)
        for nm in seen:
            try: open(os.path.join(d, nm), "w").close()
            except OSError: pass
    else:
        for k in range(rnd.randint(1, 120)):
            L = rnd.choice([1, 2, 3, 5, 6, 7, 8, 9, 13, 21])
            nm = "".join(rnd.choice("abcdefghijklmnopqrstuvwxyz0123456789_-.") for _ in range(L))
            if nm in (".", ".."): continue
            try: open(os.path.join(d, nm), "w").close()
            except OSError: pass
    for _ in range(14):
        args = (rnd.choice(FMT) + " " + rnd.choice(WID) + " " + rnd.choice(EXTRA)).split()
        total += 1
        gr, go = run(["ls"] + args, d)
        kr, ko = run([KRIYA, "ls"] + args, d)
        if (gr, go) == (kr, ko):
            continue
        diff += 1
        if len(examples) < 6:
            examples.append((args, gr, kr, go[:120], ko[:120]))
    shutil.rmtree(d)

print("ls format matrix: %d/%d differ (%.2f%%)" % (diff, total, 100.0 * diff / max(total, 1)))
for e in examples: print("DIFF:", e)

# --- trees ---

NOW   = time.time()
STYLE = "literal shell shell-always shell-escape shell-escape-always c escape locale clocale".split()
# ⚠ Not `-u`: a listing reads directories and links, and the second one would see the first one's
# access times.
OPTS  = """-a -A -d -R -r -t -S -F -i -s -k -c -f -p -H -L -1 -C -x -m -l -n -g -o -h -q -D --full-time --zero
           --show-control-chars --format=commas --format=across --format=long --format=vertical
           --format=single-column --time-style=iso --time-style=long-iso --time-style=full-iso
           --time-style=locale --time-style=+%s --color=always --color=always --color=never
           --color=auto""".split() + ["--quoting-style=" + q for q in STYLE]
WIDTH = "-w0 -w1 -w20 -w33 -w80 -w121 -w500 -T0 -T1 -T3 -T4 -T16".split()
KEYS  = "no fi rs di ln mh pi so do bd cd or mi su sg ca tw ow st ex lc rc ec cl".split()
SIZES = [0, 1, 10, 999, 1000, 1023, 1024, 1025, 4096, 10239, 10240, 10241, 1048575, 1048576, 5 << 30, (1 << 40) + 1]
# An access control list with one named user, as the kernel stores it: (tag, permissions, id) each.
ACL   = struct.pack("<I", 2) + b"".join(struct.pack("<HHI", *e) for e in
        ((1, 6, 0xffffffff), (2, 4, 1), (4, 4, 0xffffffff), (16, 4, 0xffffffff), (32, 4, 0xffffffff)))
MODES = [0o644, 0o755, 0o600, 0o4755, 0o2755, 0o2644, 0o4644, 0o1644, 0, 0o777]

def a_name(rnd):
    x = rnd.random()
    if x < 0.55:
        n = "".join(rnd.choice("abcdefghXYZ019._-") for _ in range(rnd.choice([1, 1, 2, 3, 5, 8, 13, 21])))
    elif x < 0.85:
        n = "".join(rnd.choice("abcXYZ019._-,: '\"$\\#~=*{}[]@|") for _ in range(rnd.randint(1, 10)))
    else:
        n = "".join(rnd.choice("\udcc3\udca9\udcffab \t\n\x07\x1b\x7f\x01'\"") for _ in range(rnd.randint(1, 7)))
    return n + rnd.choice(["", "", "", ".tar", ".TAR", ".Tar", ".gz", ".tar.gz", ".c", ".C"])

def a_tree(rnd, d, depth=0):
    made = []
    for _ in range(rnd.choice([0, 1, 2, 3, 5, 8, 14, 30])):
        n = a_name(rnd)
        p = os.path.join(d, n)
        if os.path.lexists(p): continue
        kind = rnd.random()
        try:
            if kind < 0.4:
                with open(p, "w") as f: f.truncate(rnd.choice(SIZES + [rnd.randint(0, 20000)] * 8))
                os.chmod(p, rnd.choice(MODES))
            elif kind < 0.55 and depth < 3:
                os.mkdir(p)
                a_tree(rnd, p, depth + 1)
                os.chmod(p, rnd.choice([0o755, 0o755, 0o777, 0o1777, 0o1755, 0o2755, 0o700]))
            elif kind < 0.75: os.symlink(rnd.choice(made + ["nowhere", ".", "..", n, " sp", "t\nx"]), p)
            elif kind < 0.85 and made: os.link(os.path.join(d, rnd.choice(made)), p, follow_symlinks=False)
            elif kind < 0.9: os.mkfifo(p)
            elif kind < 0.93: socket.socket(socket.AF_UNIX).bind(p)
            else: open(p, "w").close()
            s = int(rnd.choice([NOW - 10, NOW - 86400 * rnd.randint(0, 400), NOW + 86400 * rnd.randint(1, 400),
                                rnd.randint(0, 2**31), -rnd.randint(1, 2**33), rnd.randint(2**32, 2**36),
                                NOW - 15778476 + rnd.choice([-60, 60])]))
            os.utime(p, ns=(s * 10**9, s * 10**9 + rnd.choice([0, 1, 999999999])), follow_symlinks=False)
            if rnd.random() < 0.03: os.setxattr(p, "system.posix_acl_access", ACL, follow_symlinks=False)
            if rnd.random() < 0.03: os.setxattr(p, "system.posix_acl_default", ACL, follow_symlinks=False)
        except OSError: pass
        if os.path.lexists(p): made.append(n)
    return made

def some_colors(rnd):
    items = [k + "=" + rnd.choice(["0", "00", "", "1", "31", "01;32", "7"]) for k in KEYS[:-4] if rnd.random() < 0.25]
    if rnd.random() < 0.2: items.append("ln=target")
    if rnd.random() < 0.1: items.append(rnd.choice(["lc=\\e[", "rc=m", "ec=<\\_>", "cl=^[[K"]))
    # ⚠ Patterns of one text in several cases, and of several lengths over each other: which one wins is
    # a rule about both (`_ls_ext_settle`).
    items += [x + rnd.choice(["0", "33", "35", ""]) for x in
              ("*.tar=", "*.TAR=", "*.Tar=", "*AR=", "*ar=", "*.gz=", "*.TAR.GZ=", "*.tar.gz=", "*.c=", "*.C=", "*a=")
              if rnd.random() < 0.35]
    rnd.shuffle(items)
    return ":".join(items)

def on_pipe(argv, d, env):
    p = subprocess.run(argv, cwd=d, env=env, capture_output=True, timeout=20)
    return p.stdout, p.returncode != 0, p.stderr.count(b"\n")

def on_terminal(argv, d, env, cols):
    m, t = pty.openpty()
    fcntl.ioctl(t, termios.TIOCSWINSZ, struct.pack("HHHH", 24, cols, 0, 0))
    a = termios.tcgetattr(t); a[1] &= ~termios.OPOST; termios.tcsetattr(t, termios.TCSANOW, a)
    p = subprocess.Popen(argv, cwd=d, env=env, stdin=t, stdout=t, stderr=subprocess.PIPE)
    os.close(t)
    out = b""
    while select.select([m], [], [], 10)[0]:
        try: b = os.read(m, 65536)
        except OSError: break                              # the other end is closed
        if not b: break
        out += b
    err = p.stderr.read()
    os.close(m)
    return out, p.wait(timeout=20) != 0, err.count(b"\n")

diff2 = total2 = 0
os.umask(0o022)
for i in range(N):
    rnd = random.Random(SEED * 100003 + i)
    d = tempfile.mkdtemp()
    top = os.path.join(d, "t")                             # `..` is then the same on both sides
    os.mkdir(top)
    made = a_tree(rnd, top)
    for _ in range(25):
        args = rnd.sample(OPTS, rnd.choice([0, 1, 1, 2, 2, 3, 4, 5]))
        if rnd.random() < 0.4: args.append(rnd.choice(WIDTH))
        rnd.shuffle(args)
        if made and rnd.random() < 0.35: args += ["--"] + [rnd.choice(made + [""]) for _ in range(rnd.randint(1, 4))]
        env = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "TZ": "UTC"}
        if rnd.random() < 0.75: env["LS_COLORS"] = some_colors(rnd)
        if rnd.random() < 0.5: env["TERM"] = rnd.choice(["xterm", "dumb", "linux", "vt100"])
        if rnd.random() < 0.2: env["COLUMNS"] = rnd.choice(["40", "0", "100"])
        if rnd.random() < 0.1: env["TABSIZE"] = rnd.choice(["4", "0", "1"])
        cols = rnd.choice([0, 0, 0, 1, 20, 40, 80, 132])
        def run_it(argv):
            if cols: return on_terminal(argv, top, env, cols)
            return on_pipe(argv, top, env)
        g, k = run_it(["ls"] + args), run_it([KRIYA, "ls"] + args)
        total2 += 1
        if g == k: continue
        diff2 += 1
        if diff2 <= 5:
            print("DIFF: seed %d tree %d, %s %s, a terminal of %d" % (SEED, i, args, env, cols))
            gl, kl = g[0].split(b"\n"), k[0].split(b"\n")
            for x, y in [(x, y) for x, y in zip(gl, kl) if x != y][:3]: print("   gnu %r\n   kri %r" % (x, y))
            print("   lines %d, %d; failed %s, %s; diagnostics %d, %d" % (len(gl), len(kl), g[1], k[1], g[2], k[2]))
    subprocess.run(["chmod", "-R", "u+rwx", d], stderr=subprocess.DEVNULL)
    shutil.rmtree(d)
print("ls trees: %d/%d differ (%.2f%%)" % (diff2, total2, 100.0 * diff2 / max(total2, 1)))
sys.exit(1 if diff or diff2 else 0)
