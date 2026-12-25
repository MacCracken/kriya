#!/usr/bin/env python3
"""bench-cpu.py: the CPU time of kriya's utilities beside GNU's, over fixed workloads.

    python3 scripts/bench-cpu.py [-n RUNS] [--old KRIYA] [--only TEXT] [--markdown]

CPU time, user and system together, and the least of RUNS: it moves by a few percent on a busy machine where
wall clock doubles. --old adds the column of an earlier build, which is how docs/benchmarks.md compares a release
with the one before. The corpus is made once, from a fixed seed, in /dev/shm when it is there, and removed.
A workload whose exit status is not GNU's is marked, since a fast wrong answer is not a result.
Memory is not here: a child's ru_maxrss starts at this script's own.
"""
import argparse, os, random, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument('-n', type=int, default=5, metavar='RUNS')
ap.add_argument('--bin', default=os.environ.get('KRIYA_BIN', HERE + '/build/kriya'))
ap.add_argument('--old')
ap.add_argument('--only', default='')
ap.add_argument('--markdown', action='store_true')
a = ap.parse_args()
a.bin, a.old = os.path.abspath(a.bin), a.old and os.path.abspath(a.old)

# F 100,000 lines of 42 bytes; W 60,000 lines of six short words; B 9.2 MB of short lines; N 100,000 lines of two numbers and a word;
# P 200 words; T 100 directories of 100 files. `<X` is standard input; what follows `|` is run, untimed, before each run.
WORK = r"""wc -l B
wc B
wc -m B
wc -L B
grep fixture F
grep -c 00005 F
grep -c line.*005 F
grep -cE [0-9][0-9]5(,|x) F
grep -cw 005 F
grep -o [a-c][a-c]* W
grep -ow a[a-j]* W
grep -ci ABC W
grep -c -F -f P W
grep -C3 -c 0005 F
grep -rl x5 T
sort W
sort N
sort -n N
sort -k2,2g N
sort -k3,3 -k1,1n N
sort -u W
sort -h N
sort -V W
sort -R W
uniq F
uniq -c W
cut -c2-9 F
cut -d\x20 -f2,4 W
tr a-j A-J <F
tr -d a-c <F
tr -s a-z <F
head -n 90000 F
head -n -5 F
tail -n 100 B
tail -n 100 <B
nl -ba F
ls -l T/d00
ls -lR T
ls -R T
find T
find T -type f -size +0
find T -type f -exec true {} +
du T
seq 1000000
seq 0 0.01 3000
cp -R T T2|rm -rf T2
rm -rf T2|rm -rf T2; cp -r T T2
cp B B2|rm -f B2
true"""


def corpus():
    random.seed(5)
    with open('F', 'w') as f:
        f.writelines('fixture line %07d of 100000, some text\n' % i for i in range(100000))
    words = [''.join(random.choice('abcdefghij') for _ in range(random.randint(2, 8))) for _ in range(500)]
    with open('W', 'w') as f:
        f.writelines(' '.join(random.choice(words) for _ in range(6)) + '\n' for _ in range(60000))
    with open('B', 'w') as f:
        f.write(''.join('abcdefghij %04d\n' % i for i in range(8000)) * 80)
    with open('N', 'w') as f:
        f.writelines('%d %d.%d %s\n' % (random.randint(-10**6, 10**6), random.randint(0, 999), random.randint(0, 999),
                                        random.choice(words)) for _ in range(100000))
    with open('P', 'w') as f:
        f.write('\n'.join(words[:200]) + '\n')
    for d in range(100):
        os.makedirs('T/d%02d' % d)
        for n in range(100):
            with open('T/d%02d/f%02d.%s' % (d, n, 'ab'[n % 2]), 'w') as f:
                f.write('x%d\n' % n)


def run(cmd, stdin, before):
    """(least CPU ms, exit status)"""
    best, rc = None, 0
    for _ in range(a.n):
        if before:
            subprocess.run(['sh', '-c', before], check=True)
        with open(stdin or '/dev/null') as i, open('out', 'w') as o:
            p = subprocess.Popen(cmd, env={'LC_ALL': 'C', 'TZ': 'UTC', 'PATH': '/usr/bin:/bin'}, stdin=i, stdout=o,
                                 stderr=subprocess.DEVNULL)
            _, status, use = os.wait4(p.pid, 0)
        rc = p.returncode = os.waitstatus_to_exitcode(status)
        ms = (use.ru_utime + use.ru_stime) * 1000
        best = ms if best is None else min(best, ms)
        if best > 1500:
            break
    return best, rc


names = (['before'] if a.old else []) + ['kriya', 'GNU']
rows = 0
d = tempfile.mkdtemp(prefix='kriya-bench-', dir='/dev/shm' if os.access('/dev/shm', os.W_OK) else None)
try:
    os.chdir(d)
    corpus()
    if a.markdown:
        print('| Workload | %s |\n|---|%s' % (' | '.join(names), '---:|' * len(names)))
    else:
        print('%-34s %s' % ('CPU ms, least of %d' % a.n, ' '.join('%8s' % n for n in names)))
    for line in WORK.split('\n'):
        if a.only not in line:
            continue
        cmd, _, before = line.partition('|') if '(,|' not in line else (line, '', '')
        args = [w.replace('\\x20', ' ') for w in cmd.split(' ')]
        stdin = args.pop()[1:] if args[-1][0] == '<' else None
        got = [run([b] + args, stdin, before) for b in ([a.old] if a.old else []) + [a.bin]] + [run(args, stdin, before)]
        flag = '' if got[-2][1] == got[-1][1] else '  exit %d, GNU %d' % (got[-2][1], got[-1][1])
        ms = ['%.0f' % g[0] if g[0] >= 10 else '%.1f' % g[0] for g in got]
        shown = cmd.replace('\\x20', "' '")
        if a.markdown:
            print('| `%s` | %s |%s' % (shown.replace('|', '\\|'), ' | '.join(ms), flag), flush=True)
        else:
            print('%-34s %s%s' % (shown, ' '.join('%8s' % m for m in ms), flag), flush=True)
        rows += 1
finally:
    os.chdir('/')
    shutil.rmtree(d, ignore_errors=True)
sys.exit(0 if rows else 2)
