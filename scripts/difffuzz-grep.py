#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over `grep`'s BRE and ERE.

Usage:  python3 scripts/difffuzz-grep.py build/kriya [cases] [seed]

Patterns are drawn from the grammar GNU's BRE takes — atoms, brackets and
classes, groups, `*`, intervals, the GNU operators (`\\+ \\? \\| \\w \\W \\s \\S \\b
\\B \\< \\>`), anchors in every position, and backreferences — or the ERE
equivalent without backreferences. Each runs over one fixture of short lines
from a small alphabet, so most patterns select some lines and not others, with
a random mix of `-x -w -i -o -v -c`. stdout and the exit status are compared,
always with `-n`, so a wrong line shows as itself. ⚠ `-x -w -o` is not drawn:
GNU 3.11 and 3.12 end its output with an empty line that no input line made.

Differences counted by name rather than failed:
  * refused   — kriya exits 2 where GNU answers: an ERE operator that repeats
                nothing or a repetition (ADR 0022), `\\{` with nothing to repeat,
                and a pattern niyama has no room for. Loud, never wrong lines.
  * gave up   — a backreference search that ran out of steps, exit 2.
  * ERE \\< \\> — niyama's RE2 reads them as a literal `<` `>` (roadmap M11).
  * GNU -wo   — GNU stops looking for words after some misses: `-woE 'A|\\S*.'` on
                `Ac ab a-c` prints `a-c` and not `ab`. Counted only when GNU's
                lines are all in kriya's, in order, or when at the first
                difference kriya's word starts further left in the same line,
                or at the same place and is longer: `-wo '.\\W*'` on `a*a* b`
                prints `a`, `a`, `b`, and on `*a* b` GNU itself prints `a*`.
  * asserted  — an anchor, `\\b` or `\\B` inside a REPEATED group, or a backreference
                under `-o` / `-w`. GNU's two matchers disagree there: `-oE
                '(\\bc)+'` on `cc` prints `cc`.
  * groups    — `-w` around eight groups or more: niyama has nine, and the check
                falls back to the one match it finds.
SHOW=1 prints each of these but the refusals; SHOW=2 prints those too.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as the
other `difffuzz-*.py`: it measures kriya against whatever grep is installed.
Run it by hand when `src/cmd/grep.cyr` changes, and at every pin bump that
moves niyama.
"""
import collections, os, random, re, subprocess, sys, tempfile

KRIYA = os.path.abspath(sys.argv[1])
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1

ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
rnd = random.Random(SEED)

def interval(b):
    lo = rnd.randint(0, 3)
    s = rnd.choice(["%d" % lo, "%d," % lo, "%d,%d" % (lo, lo + rnd.randint(0, 2))])
    return "\\{%s\\}" % s if b else "{%s}" % s

def atom(b, st, depth):
    r = rnd.random()
    if r < 0.45:
        return rnd.choice("abcA-_ ")
    if r < 0.52:
        return "."
    if r < 0.62:
        return rnd.choice(["[ab]", "[^a]", "[a-c]", "[[:alpha:]]", "[^[:alnum:]_]", "[*a]", "[]a]", "[-a]"])
    if r < 0.72:
        return rnd.choice(["\\w", "\\W", "\\s", "\\S"])
    if r < 0.76:
        return rnd.choice(["\\*", "\\.", "\\^"])
    if r < 0.90 and depth < 3:
        st["open"] += 1
        me = st["open"]
        body = alt(b, st, depth + 1)
        st["closed"].append(me)
        return ("\\(%s\\)" if b else "(%s)") % body
    if b and st["closed"] and st["refs"]:
        k = rnd.choice(st["closed"])
        if k <= 9:
            st["used"] = True
            return "\\%d" % k
    return rnd.choice("abc")

def piece(b, st, depth):
    a = atom(b, st, depth)
    r = rnd.random()
    if r < 0.60:
        return a
    if r < 0.78:
        return a + "*"
    if r < 0.86:
        return a + ("\\+" if b else "+")
    if r < 0.93:
        return a + ("\\?" if b else "?")
    return a + interval(b)

def branch(b, st, depth):
    out = ""
    if rnd.random() < 0.15:
        out += "^"
    if b and rnd.random() < 0.04:
        out += "*"                                    # a literal there, in a BRE
    for _ in range(rnd.choice([1, 1, 2, 2, 3])):
        if rnd.random() < 0.08:
            out += rnd.choice(["\\b", "\\B", "\\<", "\\>"])
        out += piece(b, st, depth)
    if rnd.random() < 0.15:
        out += "$"
    return out

def alt(b, st, depth):
    n = rnd.choice([1, 1, 1, 2, 2, 3]) if depth else rnd.choice([1, 1, 1, 1, 2])
    # ⚠ A backreference names a group closed EARLIER IN ITS BRANCH: glibc accepts
    # one from another branch, where the group can never have matched.
    outs = []
    keep = list(st["closed"])
    for _ in range(n):
        st["closed"] = list(keep)
        outs.append(branch(b, st, depth))
    st["closed"] = keep
    return ("\\|" if b else "|").join(outs)

def pattern():
    b = rnd.random() < 0.65
    st = {"open": 0, "closed": [], "refs": rnd.random() < 0.35, "used": False}
    return b, alt(b, st, 0), st["used"]

LINES = ["", "a", "ab", "aab", "abab", "a-b", "a-bc", "foo_a", "*a", "^a", "a$", "aa aa", "A", "aA", "- -", "_"]
while len(LINES) < 170:
    LINES.append("".join(rnd.choice("aaabbbcA-_ *^") for _ in range(rnd.randint(1, 9))))

def run(cmd):
    try:
        p = subprocess.run(cmd, env=ENV, capture_output=True, timeout=20)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return "timeout", b"", b""

# A repeated group, in a pattern that also asserts a position.
ASSERTED = re.compile(r"(?=.*(\^|\$|\\[bB<>])).*\)(\*|\\?[+?{])")

def within(few, many):
    """Are all of `few`'s lines in `many`, in order?"""
    it = iter(many.splitlines())
    return all(x in it for x in few.splitlines())

def better_word(g, k):
    """At the first difference of two `-no` outputs, is `k`'s match the one that starts
    first, or the longer of two that start together?"""
    g, k = g.splitlines(), k.splitlines()
    n = next((n for n in range(min(len(g), len(k))) if g[n] != k[n]), -1)
    if n < 0:
        return False
    (gn, gw), (kn, kw) = g[n].split(b":", 1), k[n].split(b":", 1)
    if gn != kn:
        return int(kn) < int(gn)
    line, at = LINES[int(gn) - 1].encode(), 0
    for x in k[:n]:
        if x.startswith(gn + b":"):
            word = x.split(b":", 1)[1]
            at = line.index(word, at) + len(word)
    ka, ga = line.find(kw, at), line.find(gw, at)
    return 0 <= ka < ga or (ka == ga and len(kw) > len(gw))

named = collections.Counter()
def known(why, level, opts, pat):
    named[why] += 1
    if int(os.environ.get("SHOW", 0)) >= level:
        print("%s: grep %s -e %r" % (why, " ".join(opts), pat))

bad = 0
with tempfile.TemporaryDirectory(prefix="kriya-grep-") as d:
    f = os.path.join(d, "lines")
    with open(f, "w") as h:
        h.write("\n".join(LINES) + "\n")
    for i in range(N):
        b, pat, refs = pattern()
        opts = ["-n"]
        for o, p in (("-x", 0.2), ("-w", 0.25), ("-i", 0.2), ("-o", 0.35), ("-v", 0.08), ("-c", 0.08)):
            if rnd.random() < p:
                opts.append(o)
        if "-x" in opts and "-w" in opts and "-o" in opts:
            opts.remove("-w")
        if not b:
            opts.append("-E")
        args = opts + ["-e", pat, f]
        g = run(["/usr/bin/grep"] + args)
        k = run([KRIYA, "grep"] + args)
        if g[:2] == k[:2]:
            named["same, matching" if g[1] else "same, empty"] += 1
            continue
        if "timeout" in (g[0], k[0]) and k[0] != "timeout":
            named["GNU timed out"] += 1
            continue
        if k[0] == 2 and b"too many steps" in k[2]:
            named["gave up"] += 1
            continue
        if k[0] == 2 and not k[1]:
            known("refused", 2, opts, pat)
            continue
        why = ""
        if not b and ("\\<" in pat or "\\>" in pat):
            why = "ERE \\< \\>"
        elif "-w" in opts and "-o" in opts and "-c" not in opts and (
                within(g[1], k[1]) or better_word(g[1], k[1])):
            why = "GNU -wo"
        elif (refs and ("-o" in opts or "-w" in opts)) or ASSERTED.search(pat):
            why = "asserted"
        elif "-w" in opts and pat.count("\\(" if b else "(") >= 8:
            why = "groups"
        if why:
            known(why, 1, opts, pat)
            continue
        bad += 1
        if bad <= 12:
            gl, kl = g[1].splitlines(), k[1].splitlines()
            first = next((n for n in range(max(len(gl), len(kl))) if gl[n:n+1] != kl[n:n+1]), 0)
            at = [int(x[0].split(b":")[0]) for x in (gl[first:], kl[first:]) if x and b":" in x[0]]
            print("DIFF grep %s -e %r: GNU exit %s %r, kriya exit %s %r%s" % (
                " ".join(opts), pat, g[0], gl[first:first+2], k[0], kl[first:first+2],
                ", line %r" % LINES[min(at) - 1] if at else ""))

print("%d cases, seed %d: %d unexplained; %s" % (
    N, SEED, bad, ", ".join("%s %d" % (k, v) for k, v in sorted(named.items()))))
sys.exit(1 if bad else 0)
