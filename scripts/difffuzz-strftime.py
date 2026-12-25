#!/usr/bin/env python3
"""Random date formats: kriya's formatter against the local GNU `date` (1.9.5, ADR 0036).

usage: difffuzz-strftime.py [--cases N] [--seed S] [--bin PATH] [--show N]

Each case is a time and a format of random directives: flags, a width, E or O, colons and a
conversion, mixed with text. `date` reads hundreds of formats a second, so cases are packed many to
a process: every format is one line of a single +FORMAT, and a differing batch is bisected line by
line. Exits 1 when a difference is not one of the KNOWN ones below, each counted under its name.
"""
import argparse, os, random, re, subprocess, sys

CONV = 'abcdeghjklmnpqrstuwxyzABCDFGHIMNPRSTUVWXYZ'
OTHER = 'fivoEJKLOQ@!;,.?&~\x01'
ENV = {'LC_ALL': 'C', 'TZ': 'UTC', 'PATH': '/usr/bin:/bin'}
ap = argparse.ArgumentParser()
ap.add_argument('--cases', type=int, default=20000)
ap.add_argument('--seed', type=int, default=1)
ap.add_argument('--bin', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'build', 'kriya'))
ap.add_argument('--show', type=int, default=20)
a = ap.parse_args()
rnd = random.Random(a.seed)
ver = tuple(int(x) for x in re.search(r'(\d+)\.(\d+)', subprocess.run(['date', '--version'], env=ENV, capture_output=True, text=True).stdout).groups())


def directive():
    s = '%' + ''.join(rnd.choice('_-0^#+') for _ in range(rnd.choice((0, 0, 0, 1, 1, 2, 3))))
    if rnd.random() < .35:
        s += str(rnd.choice((0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 15, 20, 40, 66, 67, 300)))
    s += rnd.choice(('',) * 8 + ('E', 'O'))
    r = rnd.random()
    if r < .08:
        return s + ':' * rnd.randint(1, 4) + rnd.choice('zzzd')
    if r < .16:
        return s + rnd.choice(OTHER)
    if r < .19:
        return s                                  # nothing, or what follows, is the conversion
    if r < .22:
        return s + '%'
    return s + rnd.choice(CONV)


def when():
    r = rnd.random()
    if r < .4:
        t = rnd.randint(-2**33, 2**34)
    elif r < .7:                                  # round a new year, where the week years turn
        y = rnd.randint(1, 4000)
        t = (y - 1970) * 31556952 + rnd.randint(-900000, 900000)
    elif r < .85:
        t = rnd.randint(-99999999999, -61000000000)     # round year 0 and before
    else:
        t = rnd.randint(-67768040609740800, 67767976233532799)
    return '@%d.%09d' % (t, rnd.choice((0, 1, 120000000, 123456789, 999999999, 100, rnd.randint(0, 999999999))))


def run(cmd, t, fmts):
    p = subprocess.run(cmd + ['-d', t, '+' + '\n'.join(fmts)], env=ENV, capture_output=True)
    return p.stdout, p.returncode


def known(f):
    """Differences by version, not by mistake: GNU before 9.12 on `O` and on `%D`'s flags."""
    if ver < (9, 12):
        for d in re.findall(r'%[_\-0^#+]*[0-9]*(?:O:*[A-Za-z]|D)', f):
            if d.endswith('D'):
                if re.search(r'[_\-]', d):
                    return 'before 9.12, %D handed its flag to the year'
            else:
                return 'before 9.12, O was the C library\'s'
    return None


bad = 0
seen = {}
done = 0
while done < a.cases:
    t = when()
    fmts = [''.join(rnd.choice((directive(), directive(), directive(), ' ', 'x', '|')) for _ in range(rnd.randint(1, 3))) for _ in range(100)]
    done += len(fmts)
    g = run(['date'], t, fmts)
    k = run([a.bin, 'date'], t, fmts)
    if g == k:
        continue
    for f in fmts:
        g, k = run(['date'], t, [f]), run([a.bin, 'date'], t, [f])
        if g != k:
            why = known(f)
            if why:
                seen[why] = seen.get(why, 0) + 1
                continue
            bad += 1
            if bad <= a.show:
                print('DIFF -d %s %r\n  gnu   %r rc %d\n  kriya %r rc %d' % (t, f, g[0], g[1], k[0], k[1]))
for w, n in sorted(seen.items()):
    print('known: %d  %s' % (n, w))
print('%d cases against GNU %d.%d, seed %d: %d unexplained' % (done, ver[0], ver[1], a.seed, bad))
sys.exit(1 if bad else 0)
