#!/usr/bin/env python3
"""Random command lines: how kriya's utilities read their options, against the local GNU (1.9.5).

usage: difffuzz-options.py [--cases N] [--seed S] [--bin PATH] [--only UTIL,...] [--show N]

⭐ The options come from each utility's own `--help=json`, so one that is added is drawn without a
change here. What an option with a value may be given, and the operands, are the tables below; a
value option that is in neither is not drawn. Each case is up to four options, in every spelling
there is (clustered, attached, apart, `--name VALUE`, `--name=VALUE`), repeated or against each
other, among operands that include `-`, a name that is missing and names that look like options.

Compared: standard output byte for byte, and success against failure (a usage error is 2 in kriya
and 1 in most of GNU, ADR 0008). Exits 1 when a difference is not one of the KNOWN ones, each
counted under its reason. Everything runs in a directory of its own, and no option or operand drawn
names a file to write.
"""
import argparse, json, os, random, re, subprocess, sys, tempfile

ap = argparse.ArgumentParser()
ap.add_argument('--cases', type=int, default=6000)
ap.add_argument('--seed', type=int, default=1)
ap.add_argument('--bin', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'build', 'kriya'))
ap.add_argument('--only', default='')
ap.add_argument('--show', type=int, default=8, help='differences shown for each utility')
a = ap.parse_args()
KRIYA = os.path.abspath(a.bin)
rnd = random.Random(a.seed)
ENV = {'LC_ALL': 'C', 'TZ': 'UTC', 'PATH': '/usr/bin:/bin'}
STDIN = b'a s1\nzz\nb x:2\n\n10 q\n'
# Where a utility runs, when not in the fixture itself, with $PWD naming that place. ⚠ `pwd -L` and
# `pwd -P` differ only below a symbolic link: anywhere else this saw nothing of the order they are in.
WHERE = {'pwd': 'dl/e'}

NUM = ['0', '1', '2', '3', '5', '+2', ' 1', '007', 'x', '']
FILES = ['a', 'b', 'd/f', '-', 'nope', 'd']
PATHS = ['a', 'l', 'dl', 'dang', 'dl/../a', 'nope/x', '.', 'd/', 'd//f']
# utility: (operands, least, most, {long name, or short letter: values})
UTIL = {
    'basename': (['x/ab', 'ab', '/', 'a/', 'x.c', 'd//b', '-b', '--help', ''], 1, 3, {'suffix': ['b', '.c', '-b', '', 'ab']}),
    'cut': (['a', 'b', '-', 'nope'], 0, 2, {
        'bytes': ['1', '2-', '-3', '1,3', '3-1', '2-3,5'], 'characters': ['1', '2-'], 'fields': ['1', '2-', '-1', '1,2'],
        'delimiter': [':', ' ', 'x', '', 'xy'], 'output-delimiter': ['-', '--', 'ab', '', '--help']}),
    'date': (['+%F', '+%s', '+', 'x'], 0, 2, {'date': ['@5', '2024-01-15', 'x', '--help'], 'reference': ['a', 'nope'],
             'rfc-3339': ['date', 'ns', 's', 'x'], 'file': ['dates'], 'iso-8601': ['date', 'h', 'ns', 'x']}),
    'dirname': (['x/ab', 'ab', '/', 'a/', 'd//b', '//', '///a', '-b'], 1, 3, {}),
    'du': (['a', 'd', 'dl', 'nope'], 1, 3, {'max-depth': ['0', '1', '2', 'x'], 'exclude': ['a', 'e', '*'],
           'block-size': ['1', '1K', 'M', 'x'], 'threshold': ['1', '-1', '5K']}),
    'grep': (['a', 'b', '-', 'nope', 'd', 'z', 'q', ''], 1, 3, {
        'regexp': ['a', 'z', '-r', '--', 'q', '', '--help'], 'file': ['pats', 'empty'], 'after-context': ['0', '1', '2'],
        'before-context': ['0', '1'], 'context': ['0', '1'], 'max-count': ['0', '1', '2'], 'include': ['a', '*'], 'exclude': ['b']}),
    'head': (FILES, 0, 3, {'lines': NUM + ['-1', '-3', '1K'], 'bytes': NUM + ['-2', '2b']}),
    'ls': (['a', 'b', 'd', 'dl', '.', 'dang'], 0, 3, {
        'width': ['0', '10', '40', '80', 'x'], 'tabsize': ['0', '4', '8'], 'format': ['across', 'commas', 'single-column', 'vertical', 'x'],
        'quoting-style': ['c', 'shell', 'literal', 'escape'], 'color': ['never', 'always', 'x'], 'sort': ['size', 'name', 'time', 'none'],
        'time': ['mtime', 'mod'], 'ignore': ['a', '*'], 'hide': ['b']}),
    'nl': (['a', 'b', '-'], 0, 2, {
        'body-numbering': ['a', 't', 'n', 'pa', 'x'], 'line-increment': ['1', '2', '-1', '0'], 'join-blank-lines': ['1', '2'],
        'number-format': ['ln', 'rn', 'rz', 'x'], 'number-separator': ['-', ':', '--', ''], 'starting-line-number': ['5', '-2'],
        'number-width': ['1', '3', '0']}),
    'pwd': (['x'], 0, 0, {}),
    'readlink': (PATHS, 1, 3, {}),
    'realpath': (PATHS, 1, 3, {'relative-to': ['d', '/', 'nope'], 'relative-base': ['.', '/', 'd']}),
    'seq': (['1', '3', '-2', '0.5', '5', 'x'], 1, 3, {'separator': [',', '', '--help', '-'], 'format': ['%g', '%03.0f', '%', 'x']}),
    'sort': (['a', 'b', '-', 'nope'], 0, 2, {
        'field-separator': [':', ' ', '\\0', 'xy'], 'key': ['1', '2', '2n', '1,1', '2,2r', '1.2', '0', '3b,3'], 'check': ['quiet', 'silent', 'x'],
        'sort': ['numeric', 'month', 'x'], 'parallel': ['1'], 'buffer-size': ['1M']}),
    'tail': (FILES, 0, 3, {'lines': NUM + ['-1', '+3'], 'bytes': NUM + ['+0', '-2']}),
    'tr': (['a', 'a-c', 'z', '[:upper:]', '[:lower:]', 'xy', '\\n', '-d', '--'], 1, 3, {}),
    'uniq': (['a', '-', 'nope'], 0, 1, {'skip-fields': NUM, 'skip-chars': NUM, 'check-chars': NUM,
             'group': ['separate', 'both', 'x'], 'all-repeated': ['none', 'prepend', 'x']}),
    'wc': (['a', 'b', '-', 'nope', 'd'], 0, 3, {'files0-from': ['names0'], 'total': ['auto', 'only', 'never', 'x']}),
}
# Not drawn: what waits or is random, and what prints the moment or the machine.
SKIP = {'sort': {'random-sort', 'debug', 'version-sort'}, 'tail': {'follow', 'F', 'retry'},
        'ls': {'l', 'inode', 'g', 'o', 'numeric-uid-gid', 'full-time', 'context', 'author', 'size'}}

def bare_label(out):
    return out.replace(b"==> 'standard input' <==", b'==> standard input <==')


# (utilities, what is true of (arguments, one of them given twice, GNU's run, kriya's), why it is meant)
FOLLOW = re.compile(rb'(^|\0)(-[A-Za-z0-9]*R|--dereference-recursive)')
KNOWN = [
    (None, lambda c, twice, g, k: g.out.startswith(b'Usage: ') and k.out.startswith(b'NAME\n'), 'each has its own --help'),
    (None, lambda c, twice, g, k: g.rc != 0 and k.out.startswith(b'NAME\n') and '--help' in c,
     'kriya answers --help after a bad option too'),
    ({'seq'}, lambda c, twice, g, k: re.search(rb"(extra operand|invalid floating point argument:) '", g.err) and k.rc == 0,
     'seq takes options among its operands, as every kriya utility does (ADR 0002)'),
    ({'seq'}, lambda c, twice, g, k: g.rc != 0 and b'seq: format ' in g.err and k.rc == 0 and twice,
     'seq: GNU stops reading options at the first operand, so its -f is the earlier, bad one'),
    (None, lambda c, twice, g, k: g.rc != 0 and b'invalid' in g.err and k.rc == 0 and twice,
     'GNU reads the value of an option that a later one overrides, and refuses a bad one'),
    ({'head', 'tail'}, lambda c, twice, g, k: bare_label(g.out) == k.out and g.kind() == k.kind(),
     "9.12 quotes the `standard input` header (ADR 0030)"),
    ({'grep'}, lambda c, twice, g, k: b'-P (PCRE) is not supported' in k.err, 'grep -P is refused'),
    ({'ls'}, lambda c, twice, g, k: by_access(['ls'] + c) and sorted(g.out.split()) == sorted(k.out.split()),
     'ls -u: listing one operand moves the access times that the next one shows'),
    ({'grep'}, lambda c, twice, g, k: FOLLOW.search(b'\0'.join(w.encode() for w in c)),
     "grep -R is -r here and follows no link below an operand (roadmap 1.9.10)"),
    ({'tail'}, lambda c, twice, g, k: b'error reading' in g.err and g.rc == k.rc == 1 and bare_label(k.out).startswith(bare_label(g.out)),
     'GNU tail quits at a directory under +N; kriya goes on to the next operand, as POSIX says'),
]


def by_access(c):
    return bool({'/usr/bin/ls', 'ls'} & set(c[:2])) and any(re.fullmatch(r'-[A-Za-z0-9]*u[A-Za-z0-9]*', w) for w in c)


def same_times():
    """Reading moves an access time, and `ls -u` shows it: both runs start from the same ones."""
    for i, n in enumerate(['.', 'd', 'd/e', 'd/f'] + sorted(os.listdir('.'))):
        os.utime(n, (1700000100 + i, 1700000000 + i % 3), follow_symlinks=False)


class Ran:
    def __init__(self, cmd, where):
        if by_access(cmd): same_times()
        cwd = os.path.join(d, where) if where else None
        env = dict(ENV, PWD=cwd) if where else ENV
        try:
            p = subprocess.run(cmd, input=STDIN, capture_output=True, timeout=10, env=env, cwd=cwd)
            self.rc, self.out, self.err = p.returncode, p.stdout, p.stderr
        except subprocess.TimeoutExpired:
            self.rc, self.out, self.err = 'timeout', b'', b''

    def kind(self):
        if self.rc == 0: return 'success'
        if self.rc == 'timeout': return 'timeout'
        return 'failure' if self.rc > 0 else 'killed by signal %d' % -self.rc


def table(u):
    """The options to draw: (short or None, long or None, values or None, value is optional)."""
    vals, skip, out = UTIL[u][3], SKIP.get(u, set()), []
    for o in json.loads(subprocess.run([KRIYA, u, '--help=json'], capture_output=True).stdout)['options']:
        s, l = o['short'], o['long']
        if s in skip or l in skip:
            continue
        v = vals.get(l, vals.get(s))
        if o['value'] == 'none':
            out.append((s, l, None, False))
        elif v is not None:
            out.append((s, l, v, o['value'] == 'optional'))
    return out


def draw(u, opts):
    """A command line's arguments, and whether one option is in it twice."""
    ops, lo, hi, _ = UTIL[u]
    groups, cluster = [], ''
    chosen = [rnd.choice(opts) for _ in range(rnd.randint(0, 4))]
    if u == 'cut' and not any(o[1] in ('bytes', 'characters', 'fields') for o in chosen):
        chosen.append(rnd.choice([o for o in opts if o[1] in ('bytes', 'fields')]))
    if u == 'date' and not any(o[1] in ('date', 'reference', 'file') for o in chosen):
        chosen.append(next(o for o in opts if o[1] == 'date'))         # never the moment
    for s, l, v, optional in chosen:
        if v is None or (optional and rnd.random() < .4):
            if s and (not l or rnd.random() < .7):
                if cluster and rnd.random() < .4:
                    groups.append(['-' + cluster]); cluster = ''
                cluster += s
            else:
                groups.append(['--' + l])
            continue
        val = rnd.choice(v)
        if s and not optional and (not l or rnd.random() < .5):
            groups.append(['-' + cluster + s + val] if val and rnd.random() < .5 else ['-' + cluster + s, val])
            cluster = ''
        elif optional or rnd.random() < .5:
            groups.append(['--%s=%s' % (l, val)])
        else:
            groups.append(['--' + l, val])
    if cluster:
        groups.append(['-' + cluster])
    operands = [[rnd.choice(ops)] for _ in range(rnd.randint(lo, hi))]
    if rnd.random() < .3:
        for o in operands:
            groups.insert(rnd.randint(0, len(groups)), o)
    else:
        groups += ([['--']] if rnd.random() < .15 else []) + operands
    names = [o[:2] for o in chosen]
    return [w for g in groups for w in g], len(set(names)) < len(names)


def fixture():
    def put(name, text):
        with open(name, 'w') as f:
            f.write(text)
        os.utime(name, (1700000000, 1700000000))
    os.makedirs('d/e')
    put('a', 'b x:1\na y:2\n\na y:2\na  z\nc z:3\n10 q\n9 q\nB x\n')
    put('b', 'zz\nzz\n\n\nq\n')
    put('d/f', 'q\na y\n')
    put('-r', 'dash a\n')
    put('pats', 'a\nz\n')
    put('empty', '')
    put('dates', '@5\nx\n2024-01-15\n')
    put('names0', 'a\0b\0')
    os.symlink('a', 'l'); os.symlink('d', 'dl'); os.symlink('nope', 'dang')


seen, bad, shown = {}, 0, {}
with tempfile.TemporaryDirectory() as d:
    os.chdir(d)
    fixture()
    utils = [u for u in (a.only.split(',') if a.only else sorted(UTIL)) if os.path.exists('/usr/bin/' + u)]
    tables = {u: table(u) for u in utils}
    for _ in range(a.cases):
        u = rnd.choice(utils)
        c, twice = draw(u, tables[u])
        g, k = Ran(['/usr/bin/' + u] + c, WHERE.get(u)), Ran([KRIYA, u] + c, WHERE.get(u))
        if g.out == k.out and g.kind() == k.kind():
            continue
        why = next((w for us, t, w in KNOWN if (us is None or u in us) and t(c, twice, g, k)), None)
        if why:
            seen[why] = seen.get(why, 0) + 1
            continue
        bad += 1
        shown[u] = shown.get(u, 0) + 1
        if shown[u] <= a.show:
            print('DIFF %s %s\n  gnu   %s %r %r\n  kriya %s %r %r' % (u, ' '.join(w if re.fullmatch(r'[\w./:,=+%-]+', w) else repr(w) for w in c),
                  g.rc, g.out[:100], g.err[:90], k.rc, k.out[:100], k.err[:90]))
    os.chdir('/')
for w, n in sorted(seen.items()):
    print('known: %d  %s' % (n, w))
print('%d command lines, seed %d: %d unexplained %s' % (a.cases, a.seed, bad, shown or ''))
sys.exit(1 if bad else 0)
