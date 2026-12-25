#!/usr/bin/env python3
"""Differential fuzz: kriya vs GNU over date strings, in UTC.

Usage:  python3 scripts/difffuzz-date.py build/kriya [cases] [seed]

Each case is a random date string built from GNU's vocabulary (gnulib's
parse-datetime.y): ISO 8601 dates and times, `MM/DD/YY`, `DD.MM.YYYY`, month
and weekday names in every spelling the tables take, units singular and
plural, ordinals, `ago`/`hence`, `yesterday`/`now`, zone names and offsets,
military letters, `am`/`pm`, `@` seconds, decimals, comments, noise, and numbers at the edges of
GNU's int and intmax_t arithmetic. Both
run under `TZ=UTC LC_ALL=C` with `+%Y-%m-%d %H:%M:%S.%N %s`.

⭐ The strings go through `date -f FILE`, 1,000 to a process (1.9.5; one process each before, which
is how the overflows that show in one string of 30,000 were missed). A line with a time that is no
answer to any of them stands after each string, so what each one printed can be told: a line, an
empty line (a time out of range), or nothing (no date).

⚠ An answer can depend on the moment it is asked (`5 days`, `10:30`), so GNU
runs twice, before and after kriya. When its two answers agree the string does
not depend on now, and kriya's must match exactly; when they differ, kriya's
must lie between them, to the second.

⚠ A string starting `TZ="` is not generated: GNU loads that zone, and kriya,
which keeps no zone data, refuses it (ADR 0007).

NOT part of `cyrius test` or `scripts/fuzz.sh`; run it by hand when
`src/lib/datetime.cyr` changes, and in the containers. Two differences are ADR 0035's, and are
counted apart: GNU before 9.11 has no `DD.MM.YYYY` dates, which kriya reads; and GNU keeps a minute
or a second of 2^31 and more modulo 2^32 (`10:4294967326` is 10:30), which kriya refuses.
"""
import os, random, re, subprocess, sys, tempfile

KRIYA = sys.argv[1]
N     = int(sys.argv[2]) if len(sys.argv) > 2 else 100000
SEED  = int(sys.argv[3]) if len(sys.argv) > 3 else 1
ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "TZ": "UTC"}
FMT = "+%Y-%m-%d %H:%M:%S.%N %s"
rnd = random.Random(SEED)

MONTHS = ["jan", "January", "FEB", "feb.", "March", "apr", "May", "june", "Jul", "aug", "sept", "Sep",
          "september", "oct", "Nov", "december", "Dec."]
DAYS = ["mon", "Monday", "tue", "tues", "Wednesday", "wednes", "thu", "thur", "thurs", "Friday",
        "sat", "Sunday", "sun"]
UNITS = ["year", "years", "month", "months", "fortnight", "fortnights", "week", "weeks", "day", "days",
         "hour", "hours", "minute", "minutes", "min", "mins", "second", "seconds", "sec", "secs"]
ORDS = ["last", "this", "next", "first", "third", "fourth", "fifth", "twelfth"]
ZONES = ["UTC", "GMT", "UT", "Z", "EST", "EDT", "PST", "PDT", "CET", "CEST", "IST", "JST", "NZDT",
         "MSK", "A", "M", "N", "Y", "J", "T", "WET", "BST", "EST DST", "e.s.t", "u.t.c"]
SHIFTS = ["now", "today", "yesterday", "tomorrow"]

def n(lo, hi, pad=0):
    v = rnd.randint(lo, hi)
    return ("%0*d" % (pad, v)) if pad else str(v)

def year():
    return rnd.choice([n(1970, 2037), n(1900, 2100), n(0, 99, 2), n(1, 9999, 4), n(10000, 99999)])

def iso_date():
    return "%s-%s-%s" % (year(), n(1, 12, rnd.choice([1, 2])), n(1, 31, rnd.choice([1, 2])))

def time_():
    t = "%s:%s" % (n(0, 23, rnd.choice([1, 2])), n(0, 59, 2))
    r = rnd.random()
    if r < 0.5:
        t += ":" + n(0, 60, 2)
        if rnd.random() < 0.3:
            t += rnd.choice([".", ","]) + "".join(rnd.choice("0123456789") for _ in range(rnd.randint(1, 11)))
    if rnd.random() < 0.15:
        t += rnd.choice([" am", " pm", "pm", " a.m.", " P.M."])
    elif rnd.random() < 0.25:
        t += rnd.choice(["Z", "+05:30", "-0800", " +01", "-12", "+1400", " -05:00", "+99"])
    return t

def rel():
    r = rnd.random()
    if r < 0.4:
        s = "%s%s %s" % (rnd.choice(["", "", "+", "-", "+ ", "- "]), n(0, 400), rnd.choice(UNITS))
    elif r < 0.55:
        s = "%s %s" % (rnd.choice(ORDS), rnd.choice(UNITS))
    elif r < 0.65:
        s = rnd.choice(UNITS)
    elif r < 0.75:
        s = "%s.%s seconds" % (n(-5, 5), n(0, 999))
    else:
        s = rnd.choice(SHIFTS)
    if rnd.random() < 0.25:
        s += rnd.choice([" ago", " hence"])
    return s

# Numbers at the edges of GNU's arithmetic: an int (`tm_mday`, the relative nanoseconds) and an
# intmax_t (every other relative field), where its `ckd_add` / `ckd_sub` checks refuse a string.
EDGES = ["2147483647", "2147483648", "306783377", "306783378", "153391689", "9223372036854775807",
         "9223372036854775808", "-9223372036854775808", "-9223372036854775807", "1317624576693539401",
         "2562047788015215", "153722867280912930", "4294967296", "-2147483648", "2147483650",
         "-2147483649", "-2147483650", "-9223372036854775809"]

def frac():
    return "." + "".join(rnd.choice("0059") for _ in range(rnd.randint(1, 11)))

def edge():
    r = rnd.random()
    if r < 0.3:
        return "%s %s%s" % (rnd.choice(EDGES), rnd.choice(UNITS + DAYS), rnd.choice(["", "", " ago"]))
    if r < 0.4:
        return "%s%s sec%s" % (rnd.choice(EDGES), frac(), rnd.choice(["", " ago"]))
    if r < 0.5:                        # an offset: hours and minutes, each at an edge
        return "10:00 %s%s:%s" % (rnd.choice("+-"), rnd.choice(EDGES + ["5"]).lstrip("-"),
                                  rnd.choice(EDGES + ["30"]).lstrip("-"))
    if r < 0.65:
        return " ".join("%s.%s sec%s" % (n(0, 3), n(1, 999999999, 9), rnd.choice(["", " ago"]))
                        for _ in range(rnd.randint(2, 4)))
    if r < 0.8:
        return "%s %s %s" % (n(1, 28), rnd.choice(MONTHS), rnd.choice(EDGES))
    return "%s-%s-%s" % (n(1970, 2037), rnd.choice(EDGES).lstrip("-"), n(1, 28, 2))

def fragment():
    r = rnd.random()
    if r < 0.04: return edge()
    if r < 0.18: return iso_date()
    if r < 0.24: return iso_date() + "T" + time_()
    if r < 0.38: return time_()
    if r < 0.55: return rel()
    if r < 0.60: return "%s/%s/%s" % (n(1, 12), n(1, 31), year())
    if r < 0.63: return "%s/%s" % (n(1, 12), n(1, 31))
    if r < 0.66: return "%s.%s.%s" % (n(1, 31, 2), n(1, 12, 2), year())
    if r < 0.67: return "%s.%s." % (n(1, 31), n(1, 12))
    if r < 0.72: return "%s %s %s" % (n(1, 31), rnd.choice(MONTHS), year())
    if r < 0.75: return "%s %s, %s" % (rnd.choice(MONTHS), n(1, 31), year())
    if r < 0.78: return "%s-%s-%s" % (n(1, 31), rnd.choice(MONTHS), year())
    if r < 0.80: return "%s %s" % (rnd.choice(MONTHS), n(1, 31))
    if r < 0.85: return rnd.choice(["", "", "next ", "last ", "2 ", "this "]) + rnd.choice(DAYS) + rnd.choice(["", ","])
    if r < 0.90: return rnd.choice(ZONES)
    if r < 0.93: return n(0, 99999999)
    if r < 0.95: return "(%s)" % rnd.choice(["x", "a (b) c", "unclosed"])
    if r < 0.97: return rnd.choice(["x", "bogus", "dst", "ago", "pm", ":", ",", "-", "+", "/", "1e3", "."])
    return n(0, 2400)

def case():
    if rnd.random() < 0.02:
        return "@" + rnd.choice(EDGES) + rnd.choice(["", frac(), frac()])
    if rnd.random() < 0.06:
        s = "@" + rnd.choice(["", " ", "+", "-"]) + n(0, 4000000000)
        if rnd.random() < 0.4:
            s += "." + "".join(rnd.choice("0123456789") for _ in range(rnd.randint(1, 12)))
        if rnd.random() < 0.1:
            s += " " + fragment()
        return s
    parts = [fragment() for _ in range(rnd.choice([1, 1, 2, 2, 2, 3, 3, 4]))]
    return " ".join(parts) if rnd.random() < 0.9 else "".join(parts)

BATCH = 1000
MARK  = 7000000000000000          # `@MARK` + i follows case i: a year no case reaches

def run(cmd):
    p = subprocess.run(cmd, env=ENV, capture_output=True, timeout=60)
    return p.stdout.decode("latin-1").strip(), p.returncode

# What each string of the file printed: [] when it was refused, [""] when its time is out of range.
def answers(cmd, f, n):
    p = subprocess.run(cmd + ["-f", f, FMT], env=ENV, capture_output=True, timeout=60)
    out, cur = [], []
    for l in p.stdout.decode("latin-1").split("\n"):
        if l.endswith(" %d" % (MARK + len(out))):
            out.append(cur)
            cur = []
        else:
            cur.append(l)
    if len(out) != n or cur != [""]:
        sys.exit("%s: %d answers for %d strings (exit %d)" % (cmd[0], len(out), n, p.returncode))
    return out

GNU = "/usr/bin/date"
# GNU 9.11 began reading DD.MM.YYYY and DD.MM. dates (its NEWS); before that it refuses them.
DOTTED = run([GNU, "-d", "15.01.2024", FMT])[1] == 0
DOTRE = re.compile(r"(^|[^0-9.])[0-9]+[.,][0-9]+[.]")
# GNU before 9.6 writes nothing at all for a time that is out of range.
ENDED = subprocess.run([GNU, "-d", "@9223372036854775807"], env=ENV, capture_output=True).stdout == b"\n"
WRAPRE = re.compile(r"[:][0-9]{10,}")

def epoch(a):
    return int(a[0].split()[-1]) if a and a[0] else None

documented = {}
diff = dep = done = 0
with tempfile.TemporaryDirectory() as d:
    f = os.path.join(d, "strings")
    while done < N:
        cases = [case() for _ in range(min(BATCH, N - done))]
        done += len(cases)
        with open(f, "w") as o:
            o.write("".join("%s\n@%d\n" % (c, MARK + i) for i, c in enumerate(cases)))
        g1 = answers([GNU], f, len(cases))
        k = answers([KRIYA, "date"], f, len(cases))
        g2 = answers([GNU], f, len(cases))
        for c, a, m, b in zip(cases, g1, k, g2):
            if not ENDED and m == [""]:
                m = []
            if a == b:
                ok = m == a
            else:
                dep += 1
                ok = None not in (epoch(a), epoch(m), epoch(b)) and epoch(a) <= epoch(m) <= epoch(b)
            if ok:
                continue
            why = None
            if not DOTTED and not a and m and DOTRE.search(c):
                why = "a DD.MM. date this GNU predates (9.11 reads them)"
            elif a and not m and WRAPRE.search(c):
                why = "a minute or second past 2^31, which GNU takes modulo 2^32"
            if why:
                documented[why] = documented.get(why, 0) + 1
                continue
            diff += 1
            if diff <= 25:
                print("DIFF %r\n  gnu %r\n  kri %r" % (c, a, m))
print("date strings: %d cases, seed %d (%d depend on now), %d differ" % (N, SEED, dep, diff))
for w, c in sorted(documented.items()):
    print("%d documented: %s" % (c, w))
sys.exit(1 if diff else 0)
