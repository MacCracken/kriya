#!/usr/bin/env python3
r"""Differential fuzz: kriya vs GNU over `grep`: patterns, then options.

Usage:  python3 scripts/difffuzz-grep.py build/kriya [cases] [seed]

Three cases in four are PATTERNS, drawn from the grammar GNU's BRE and ERE take: atoms, brackets
with classes, collating symbols and backslashes in them, groups up to a score, `*`, intervals, the
GNU operators (`\+ \? \| \w \W \s \S \b \B \< \>`), anchors in every position, back-references, `]`,
`}` and `{` as themselves, stray backslashes, and bytes that are not ASCII. Each runs over one
fixture of short lines from a small alphabet, so most patterns select some lines and not others,
with a random mix of `-x -w -i -o -v -c`, under -z over records that hold newlines, and with a
second pattern. stdout and the exit status are compared, always with `-n`, so a wrong line shows as
itself. The fourth is OPTIONS: simple patterns, by -e, -f and as the operand, over a small tree with
binary files in it, with every option that changes what is printed or read, in any order.
⚠ `-x -w -o` is not drawn: GNU 3.11 and 3.12 end its output with an empty line that no input line
made.

Differences counted by name rather than failed:
  * refused   — kriya exits 2 where GNU answers, and says why: an operator that repeats an anchor, or
                in an ERE nothing or a repetition (ADR 0022), or a limit of niyama's. Any other
                refusal is a failure.
  * gave up   — a backreference search that ran out of steps, exit 2.
  * GNU -wo   — GNU stops looking for words after some misses: `-woE 'A|\S*.'` on
                `Ac ab a-c` prints `a-c` and not `ab`. Counted only when GNU's
                lines are all in kriya's, in order, or when at the first
                difference kriya's word starts further left in the same line,
                or at the same place and is longer: `-wo '.\W*'` on `a*a* b`
                prints `a`, `a`, `b`, and on `*a* b` GNU itself prints `a*`.
  * asserted  — an anchor, `\b` or `\B` inside a REPEATED group, or a backreference
                under `-o` / `-w`, or a collating symbol or equivalence class under `-w`, or
                a stray backslash under `-i`. GNU's two matchers disagree there: `-oE
                '(\bc)+'` on `cc` prints `cc`, and `-io '\t'` prints nothing for the lines it selects.
SHOW=1 prints each of these but the refusals; SHOW=2 prints those too.

⚠ NOT part of `cyrius test` or `scripts/fuzz.sh`, for the same reason as the
other `difffuzz-*.py`: it measures kriya against whatever grep is installed.
Run it by hand when `src/cmd/grep.cyr` or `src/lib/regex.cyr` changes, and at every pin bump that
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
    s = rnd.choice(["%d" % lo, "%d," % lo, "%d,%d" % (lo, lo + rnd.randint(0, 2)), ",%d" % lo])
    return "\\{%s\\}" % s if b else "{%s}" % s

BRACKETS = ["[ab]", "[^a]", "[a-c]", "[[:alpha:]]", "[^[:alnum:]_]", "[*a]", "[]a]", "[-a]", "[\\t]", "[\\a]", "[^\\]",
            "[a\\-c]", "[[=a=]]", "[[.a.]-c]", "[^[.-.]b]", "[a[]", "[[:upper:]]", "[^]a]", "[\xe9a]", "[\x80-\xff]"]

def atom(b, st, depth):
    r = rnd.random()
    if r < 0.44:
        return rnd.choice("abcA-_ ")
    if r < 0.45:
        return rnd.choice("\xe9\xc3")
    if r < 0.52:
        return "."
    if r < 0.62:
        return rnd.choice(BRACKETS)
    if r < 0.70:
        return rnd.choice(["\\w", "\\W", "\\s", "\\S"])
    if r < 0.73:
        return rnd.choice(["\\t", "\\d", "\\/", "\\a", "\\n"])
    if r < 0.76:
        return rnd.choice(["\\*", "\\.", "\\^", "\\]", "\\}", "]", "}"] + (["+", "?", "{", "(", ")", "|"] if b else
                                                                         ["\\+", "\\?", "\\{", "\\(", "\\|"]))
    if r < 0.90 and depth < 3:
        st["open"] += 1
        me = st["open"]
        body = alt(b, st, depth + 1)
        st["closed"].append(me)
        return ("\\(%s\\)" if b else "(%s)") % body
    if st["closed"] and st["refs"]:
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
            if b and rnd.random() < 0.1:
                out += rnd.choice(["*", "*", "\\{1,2\\}"])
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

def many(b, st):
    """More groups than niyama has, most of which can match nothing."""
    out = ""
    for _ in range(rnd.randint(8, 13)):
        st["open"] += 1
        me = st["open"]
        out += ("\\(%s\\)" if b else "(%s)") % alt(b, st, 2)
        st["closed"].append(me)
        out += rnd.choice(["", "*", "\\?" if b else "?", "\\{0,2\\}" if b else "{0,2}"])
    return out + (piece(b, st, 2) if rnd.random() < 0.5 else "")

def pattern():
    b = rnd.random() < 0.5
    st = {"open": 0, "closed": [], "refs": rnd.random() < 0.35, "used": False}
    pat = many(b, st) if rnd.random() < 0.06 else alt(b, st, 0)
    return b, pat, st["used"]

LINES = ["", "a", "ab", "aab", "abab", "a-b", "a-bc", "foo_a", "*a", "^a", "a$", "aa aa", "A", "aA", "- -", "_",
         "\\", "t", "\t", "]", "a}", "{b", "+?|()", "\xe9", "\xc3\xa9", "\xff\x80a", "d", "/"]
while len(LINES) < 60:
    LINES.append("".join(rnd.choice("aabc-_\xe9\xc3\xa9\xff") for _ in range(rnd.randint(1, 9))))
while len(LINES) < 200:
    LINES.append("".join(rnd.choice("aaabbbcA-_ *^") for _ in range(rnd.randint(1, 9))))
RECORDS = ["a\nb", "\n", "ab\na", "^\n", "a\n\nb"] + LINES[:120]

def run(cmd, inp=b""):
    cmd = [x.encode("latin-1") if isinstance(x, str) else x for x in cmd]
    try:
        p = subprocess.run(cmd, env=ENV, input=inp, capture_output=True, timeout=20)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return "timeout", b"", b""

# A repeated group, in a pattern that also asserts a position.
ASSERTED = re.compile(r"(?=.*(\^|\$|\\[bB<>])).*\)(\*|\\?[+?{])")

def within(few, many):
    """Are all of `few`'s lines in `many`, in order?"""
    cut = b"\0" if b"\0" in many else b"\n"
    it = iter(many.split(cut))
    return all(x in it for x in few.split(cut))

def better_word(g, k):
    """At the first difference of two `-no` outputs, is `k`'s match the one that starts
    first, or the longer of two that start together?"""
    g, k = g.splitlines(), k.splitlines()
    n = next((n for n in range(min(len(g), len(k))) if g[n] != k[n]), -1)
    if n < 0:
        return False
    (gn, gw), (kn, kw) = g[n].split(b":", 1), k[n].split(b":", 1)
    whole = LINES[int(gn) - 1].encode("latin-1")
    if not re.search(rb"(?<![A-Za-z0-9_])%s(?![A-Za-z0-9_])" % re.escape(gw), whole):
        return True                                       # GNU's is not a word
    if gn != kn:
        return int(kn) < int(gn)
    line, at = whole, 0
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

def refused(k):
    """Is kriya's exit 2 one it owns up to: ADR 0022, or a limit of the engine?"""
    return k[0] == 2 and not k[1] and (b"a repetition operator repeats" in k[2] or b"niyama" in k[2])

bad = 0
def differ(opts, g, k, what):
    global bad
    bad += 1
    if bad <= 12:
        print("DIFF grep %s: GNU exit %s %r %r, kriya exit %s %r %r" % (
            " ".join(map(repr, opts)), g[0], g[1][:160], g[2][:80], k[0], k[1][:160], k[2][:80]))
        if what:
            print("     " + what)

def pattern_case(d):
    b, pat, refs = pattern()
    zero = rnd.random() < 0.1
    opts = ["-n"]
    for o, p in (("-x", 0.2), ("-w", 0.25), ("-i", 0.2), ("-o", 0.35), ("-v", 0.08), ("-c", 0.08)):
        if rnd.random() < p:
            opts.append(o)
    if "-x" in opts and "-w" in opts and "-o" in opts:
        opts.remove("-w")
    if not b:
        opts.append("-E")
    if zero:
        opts.append("-z")
    pats = ["-e", pat]
    if rnd.random() < 0.15:
        pats += ["-e", rnd.choice(["b", "aa", "zz", "", "c-", "_"])]
    f = os.path.join(d, "records" if zero else "lines")
    g = run(["/usr/bin/grep"] + opts + pats + [f])
    k = run([KRIYA, "grep"] + opts + pats + [f])
    if g[:2] == k[:2]:
        named["same, matching" if g[1] else "same, empty"] += 1
        return
    if "timeout" in (g[0], k[0]) and k[0] != "timeout":
        named["GNU timed out"] += 1
        return
    if k[0] == 2 and b"too many steps" in k[2]:
        named["gave up"] += 1
        return
    if refused(k):
        known("refused", 2, opts, pat)
        return
    why = ""
    if "-w" in opts and "-o" in opts and "-c" not in opts and (
            within(g[1], k[1]) or (not zero and better_word(g[1], k[1]))):
        why = "GNU -wo"
    elif (refs and ("-o" in opts or "-w" in opts)) or ASSERTED.search(pat):
        why = "asserted"
    elif ("-w" in opts and re.search(r"\[[.=]", pat)) or ("-i" in opts and re.search(r"\\[tadn/]", pat)):
        why = "asserted"
    if why:
        known(why, 1, opts, pat)
        return
    gl, kl = g[1].splitlines(), k[1].splitlines()
    first = next((n for n in range(max(len(gl), len(kl))) if gl[n:n+1] != kl[n:n+1]), 0)
    at = [int(x[0].split(b":")[0]) for x in (gl[first:], kl[first:]) if x and re.match(rb"\d+:", x[0])]
    differ(opts + pats, g, k, "line %r" % LINES[min(at) - 1] if at and not zero else "")

FILES = ["f1", "f2", "f3", "t/x.c", "t/y.h", "t/sub/z.c", "t/sub/f1", "bin1", "t/bin2"]
def fixture(d, zero):
    for n in FILES:
        os.makedirs(os.path.dirname(os.path.join(d, n)), exist_ok=True)
        lines = ["".join(rnd.choice("aabbcAB-_ .*") for _ in range(rnd.choice([0, 1, 2, 3, 5, 9])))
                 for _ in range(rnd.choice([0, 1, 2, 3, 5, 8, 14, 20]))]
        s = ("\0" if zero else "\n").join(lines)
        if lines and rnd.random() < 0.7:
            s += "\0" if zero else "\n"
        if "bin" in n and s and not zero:
            at = rnd.randrange(len(s))
            s = s[:at] + "\0" + s[at:]
        with open(os.path.join(d, n), "w") as h:
            h.write(s)

SIMPLE = {
    "": ["a", "b", "ab", "A", "aa", "-", "_", "", "a.b", "a*b", "^a", "b$", "^$", "a\\|b", "[ab]c", "[^a]",
         "\\(a\\)\\1", "a\\{2\\}", ".", "\\bab", "ab\\b", "\\w\\w*", "c", "zz", "B-", "*", ".*", "\\.", "\\*", "a\nb", "a\n"],
    "-E": ["a", "b", "ab", "", "a.b", "a+b", "^a", "b$", "^$", "a|b", "[ab]c", "[^a]", "a{2}", ".", "\\w+", "zz",
           "(a|b)c", "(ab)+", "a?b", ".*", "\\bab", "a|ab|abc", "\\.", "(^a|b$)", "ab.*c", "\\<a", "(a)b\\1"],
    "-F": ["a", "b", "ab", "A", "", "a.b", "*", ".", "aa", "zz", "- ", "B", "c", "ab_", "a\nb", "aab", "abc"],
}
FILTERS = [["--include=*.c"], ["--exclude=*.c"], ["--exclude-dir=sub"], ["--include=*.c", "--exclude=z*"],
           ["--exclude=z*", "--include=*.h"], ["--include=[^f]*"], ["--exclude=[[:alpha:]]*.[ch]"]]

def option_case(d, zero):
    kind = rnd.choice(["", "", "-E", "-F"])
    opts = [kind] if kind else []
    for o, p in (("-n", .35), ("-i", .25), ("-v", .25), ("-w", .2), ("-x", .15), ("-c", .12), ("-o", .2), ("-l", .06),
                 ("-L", .06), ("-q", .04), ("-s", .1), ("-H", .15), ("-h", .1), ("-Z", .1), ("-a", .1), ("-I", .1)):
        if rnd.random() < p:
            opts.append(o)
    if rnd.random() < .3:
        for c in rnd.sample(["-A", "-B", "-C"], rnd.choice([1, 1, 2])):
            opts.append(c + str(rnd.choice([0, 1, 1, 2, 3, 30])))
    if "-o" in opts and "-w" in opts:
        opts.remove("-w")
    if zero:
        opts.append("-z")
    rnd.shuffle(opts)
    pats = [rnd.choice(SIMPLE[kind]) for _ in range(rnd.choice([1, 1, 1, 2, 3]))]
    if len(pats) == 1 and rnd.random() < .5 and not pats[0].startswith("-"):
        args = opts + pats
    elif rnd.random() < .3:
        with open(os.path.join(d, "pf"), "w") as h:
            h.write("\n".join(pats) + rnd.choice(["", "\n"]))
        args = opts + ["-f", os.path.join(d, "pf")]
    else:
        args = opts + [x for p in pats for x in ("-e", p)]
    rec = rnd.random() < .25
    if rec:
        args += ["-r"]
    if rnd.random() < .2:
        args += rnd.choice(FILTERS)
    files = rnd.sample(["f1", "f2", "f3", "./f1", "t/x.c", "bin1", "-", "missing"] + (["t", "t/", "t/sub", "."] if rec
                                                                                     else ["t"]),
                       rnd.choice([0, 1, 1, 1, 2, 3]))
    with open(os.path.join(d, "f2"), "rb") as h:
        inp = h.read()
    here = os.getcwd()
    os.chdir(os.path.join(d, "tree"))
    g = run(["/usr/bin/grep"] + args + files, inp)
    k = run([KRIYA, "grep"] + args + files, inp)
    os.chdir(here)
    notes = [x[2].count(b"binary file matches") for x in (g, k)]
    if g[:2] == k[:2] and notes[0] == notes[1]:
        named["options, same" if g[1] else "options, same, empty"] += 1
        return
    if refused(k):
        known("refused", 2, args, "")
        return
    differ(args + files, g, k, "")

with tempfile.TemporaryDirectory(prefix="kriya-grep-") as d:
    with open(os.path.join(d, "lines"), "wb") as h:
        h.write(("\n".join(LINES) + "\n").encode("latin-1"))
    with open(os.path.join(d, "records"), "wb") as h:
        h.write(("\0".join(RECORDS) + "\0").encode("latin-1"))
    tree = os.path.join(d, "tree")
    zero = False
    for i in range(N):
        if i % 4 != 3:
            pattern_case(d)
            continue
        if zero or i % 40 == 3:
            zero = rnd.random() < .12
            fixture(tree, zero)
            with open(os.path.join(tree, "f2"), "rb") as h, open(os.path.join(d, "f2"), "wb") as c:
                c.write(h.read())
        option_case(d, zero)

print("%d cases, seed %d: %d unexplained; %s" % (
    N, SEED, bad, ", ".join("%s %d" % (k, v) for k, v in sorted(named.items()))))
sys.exit(1 if bad else 0)
