#!/usr/bin/env python3
"""Run an agnos kriya on x86-64 Linux: `agnos-run.py build/kriya_agnos ls -l` (1.9.5).

The program runs natively under ptrace, and each agnos system call it makes is answered with the
Linux call that does the same. What the agnos kernel does differently is kept: paths carry a length,
every failure is a bare -1, stat fills agnos's 48-byte record, getdents its packed one, a directory
opens only with AO_DIRECTORY, there are 32 descriptors, and no /proc, /dev or /sys.

It tests kriya's agnos arm, not agnos: `scripts/smoke-agnos.sh` uses it, because until 1.9.5 that arm
was compiled and never run, and `rm -r`, `cp -R`, `du`, `pwd` and `tee -a` were all wrong there.
A real kernel is still the last word (agnos's own smoke run in QEMU).

Environment: AGNOS_TRACE=1 prints every call; AGNOS_ARGV0 is the program's argv[0] ("kriya" when it
is not set). A child the program spawns is run as a Linux program, or under this script if it is the
same agnos binary.
"""
import ctypes, os, resource, signal, stat, struct, sys, time

libc = ctypes.CDLL(None, use_errno=True)
libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
libc.ptrace.restype = ctypes.c_long
TRACEME, CONT, GETREGS, SETREGS, SYSCALL, SETOPTIONS = 0, 7, 12, 13, 24, 0x4200
M64 = (1 << 64) - 1
NAMES = 'r15 r14 r13 r12 rbp rbx r11 r10 r9 r8 rax rcx rdx rsi rdi orig_rax rip cs eflags rsp ss fs_base gs_base ds es fs gs'.split()
SCRATCH = 0x80000                       # bytes of the program's memory used for translated arguments
TRACE = os.environ.get('AGNOS_TRACE')


class Regs(ctypes.Structure):
    _fields_ = [(n, ctypes.c_uint64) for n in NAMES]


def small_env():
    """This environment if an agnos program could have been given it: 1,024 bytes, 16 entries."""
    e = {k: v for k, v in os.environ.items() if not k.startswith('AGNOS_')}
    if len(e) > 16 or sum(len(k) + len(v) + 2 for k, v in e.items()) > 1024:
        e = {k: e[k] for k in ('PATH', 'HOME', 'LC_ALL', 'TZ', 'TERM', 'COLUMNS') if k in e}
    return e


def ptrace(req, pid, addr=0, data=0):
    r = libc.ptrace(req, pid, addr, data)
    if r < 0:
        raise OSError(ctypes.get_errno(), f'ptrace {req}')
    return r


class Tracee:
    def __init__(self, binary, argv):
        self.binary = os.path.abspath(binary)
        self.regs = Regs()
        self.scratch = 0
        self.children = {}
        self.stdin = None
        self.pid = os.fork()
        if self.pid == 0:
            os.umask(0)
            signal.signal(signal.SIGPIPE, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_NOFILE, (32, 32))
            ptrace(TRACEME, 0)
            os.kill(os.getpid(), signal.SIGSTOP)
            os.execve(self.binary, argv, small_env())
        os.waitpid(self.pid, 0)
        ptrace(SETOPTIONS, self.pid, 0, 1 | 0x10 | 0x100000)     # SYSGOOD, TRACEEXEC, EXITKILL
        while True:
            ptrace(CONT, self.pid)
            st = os.waitpid(self.pid, 0)[1]
            if os.WIFEXITED(st) or os.WIFSIGNALED(st):
                sys.exit(99)
            if st >> 8 == signal.SIGTRAP | (4 << 8):
                break
        self.mem = os.open(f'/proc/{self.pid}/mem', os.O_RDWR | os.O_CLOEXEC)
        self.stop()                     # the way out of execve

    def stop(self):
        """Run to the next system call stop."""
        sig = 0
        while True:
            ptrace(SYSCALL, self.pid, 0, sig)
            st = os.waitpid(self.pid, 0)[1]
            if os.WIFEXITED(st):
                sys.stdout.flush()
                os._exit(os.WEXITSTATUS(st))
            if os.WIFSIGNALED(st):
                print(f'agnos-run: killed by signal {os.WTERMSIG(st)}', file=sys.stderr, flush=True)
                os._exit(128 + os.WTERMSIG(st))
            s = os.WSTOPSIG(st)
            if s == signal.SIGTRAP | 0x80:
                ptrace(GETREGS, self.pid, 0, ctypes.addressof(self.regs))
                return
            sig = 0 if s == signal.SIGTRAP else s

    def put(self):
        ptrace(SETREGS, self.pid, 0, ctypes.addressof(self.regs))

    def linux(self, nr, *args):
        """Make the call the program is stopped at the Linux call `nr`. Its result."""
        r = self.regs
        r.orig_rax = r.rax = nr & M64
        args = [a & M64 for a in args] + [0] * (6 - len(args))
        r.rdi, r.rsi, r.rdx, r.r10, r.r8, r.r9 = args
        self.put()
        self.stop()
        v = self.regs.rax
        return v - (1 << 64) if v >> 63 else v

    def answer(self, value):
        """No Linux call at all: just this result."""
        self.linux(-1)
        return value

    def read(self, at, n):
        try:
            return os.pread(self.mem, n, at)
        except OSError:
            return b''

    def write(self, at, data):
        os.pwrite(self.mem, data, at)

    def path(self, at, n, slot=0, anything=False):
        """The program's path, copied to the scratch memory with its NUL. The address, or None."""
        if not 1 <= n <= 4096:
            return None
        s = self.read(at, n)
        if len(s) != n or b'\0' in s:
            return None
        if not anything:
            if s.startswith((b'/proc', b'/dev/', b'/sys')) or s == b'/dev':
                return None
            if s.startswith(b'/'):      # its file systems skip a slash at the end
                s = s.rstrip(b'/') or b'/'
            else:                       # joined to the working directory and cleaned as text
                s = os.path.normpath(os.path.join(os.readlink(os.fsencode(f'/proc/{self.pid}/cwd')), s))
        self.name = s
        self.write(self.scratch + slot * 8192, s + b'\0')
        return self.scratch + slot * 8192

    def here(self, name):
        """`name` as this process can open it."""
        return os.path.join(os.fsencode(f'/proc/{self.pid}/cwd'), name)


def fail(r):
    return -1 if r < 0 else r


def do_open(t, a, n, flags):
    p = t.path(a, n)
    if p is None:
        return t.answer(-1)
    f = flags & 3
    for ag, li in ((0x100, os.O_CREAT), (0x200, os.O_TRUNC), (0x400, os.O_APPEND), (0x800, os.O_DIRECTORY), (0x1000, os.O_NOFOLLOW)):
        if flags & ag:
            f |= li
    if flags & 0x2100 == 0x2100:
        f |= os.O_EXCL
    mode = flags >> 32 if flags & 0x4000 else 0o644
    if mode > 0o7777:
        return t.answer(-1)
    if flags & 0x800:                   # ext2 does not look at AO_NOFOLLOW with AO_DIRECTORY (filed)
        f &= ~os.O_NOFOLLOW
    here = t.here(t.name)
    if flags & 0x100 and os.path.islink(here) and not os.path.exists(here):
        return t.answer(-1)             # it finds the link's own inode, and follows that to nothing
    if not flags & 0x800:
        try:
            m = os.stat(t.here(t.name)).st_mode
            if not stat.S_ISREG(m) and not stat.S_ISCHR(m):
                return t.answer(-1)
        except OSError:
            pass
    return fail(t.linux(2, p, f, mode))


def do_stat(t, a, n, buf, nr):
    p = t.path(a, n)
    fat = os.environ.get('AGNOS_FAT')
    if p is None or fat and (t.name + b'/').startswith(os.fsencode(fat) + b'/'):
        return t.answer(-1)             # no stat on FAT (filed)
    r = fail(t.linux(nr, p, t.scratch + 8192))
    if r == 0:
        s = t.read(t.scratch + 8192, 144)
        ino, nlink = struct.unpack_from('<QQ', s, 8)
        mode = struct.unpack_from('<I', s, 24)[0]
        size = struct.unpack_from('<q', s, 48)[0]
        blocks, = struct.unpack_from('<q', s, 64)
        mtime, = struct.unpack_from('<q', s, 88)
        t.write(buf, struct.pack('<QQqQqq', mode, nlink, size, ino, blocks, mtime))
    return r


def do_getdents(t, fd, buf, n):
    room = min(n, SCRATCH // 2)
    r = t.linux(217, fd, t.scratch, room)
    if r <= 0:
        return fail(r)
    data, out, i = t.read(t.scratch, r), b'', 0
    while i < r:
        ino, _, reclen, kind = struct.unpack_from('<QqHB', data, i)
        name = data[i + 19:i + reclen].split(b'\0')[0]
        ln = (8 + len(name) + 7) & ~7
        out += (struct.pack('<HBBI', ln, {8: 1, 4: 2, 10: 3}.get(kind, 0), len(name), ino & 0xffffffff) + name).ljust(ln, b'\0')
        i += reclen
    t.write(buf, out)
    return len(out)


def do_mkdir(t, a, n):
    p = t.path(a, n)
    if p is None:
        return t.answer(-1)
    if os.path.isdir(t.here(t.name)):
        return t.answer(0)              # agnos's ext2 says so
    return fail(t.linux(83, p, 0o755))


def do_spawn(t, a, n, env, envlen):
    ln = n & 0xffff
    blob = t.read(a, ln)
    argv = blob.split(b'\0')[:-1]
    if not n & 0x10000 or not 2 <= ln <= 1024 or not blob.endswith(b'\0') or len(argv) > 16:
        return t.answer(-6)
    envs = t.read(env, envlen).split(b'\0')[:-1] if env and envlen else []
    if envlen > 1024 or len(envs) > 16:
        return t.answer(-6)
    prog = t.here(argv[0])
    if not os.path.isfile(prog):
        return t.answer(-4)
    with open(prog, 'rb') as f:
        if f.read(4) != b'\x7fELF':
            return t.answer(-5)
    if len(t.children) >= 13:
        return t.answer(-2)
    pid = os.fork()
    if pid == 0:
        os.chdir(f'/proc/{t.pid}/cwd')
        for fd in (0, 1, 2):
            src = t.stdin if fd == 0 and t.stdin is not None else fd
            try:
                os.dup2(os.open(f'/proc/{t.pid}/fd/{src}', os.O_RDONLY if fd == 0 else os.O_WRONLY), fd)
            except OSError:
                pass
        e = dict(x.split(b'=', 1) for x in envs if b'=' in x)
        if os.path.samefile(prog, t.binary):
            e[b'AGNOS_ARGV0'] = argv[0]
            os.execve(sys.executable, [sys.executable, os.path.abspath(__file__), t.binary] + argv[1:], e)
        os.execve(argv[0], argv, e)
    slot = min(set(range(3, 16)) - set(t.children))
    t.children[slot] = pid
    t.stdin = None
    return t.answer(slot)


def do_wait(t, which):
    block = which & 0x100
    who = which & 0xff
    if not block:
        who = which if which < 1 << 63 else -1
    slots = [who] if who in t.children else list(t.children) if who in (-1, 0xff) else []
    if not slots:
        return t.answer(-1)
    while True:
        for s in slots:
            pid, st = os.waitpid(t.children[s], os.WNOHANG)
            if pid:
                del t.children[s]
                return t.answer(os.WEXITSTATUS(st) if os.WIFEXITED(st) else 0x100 | os.WTERMSIG(st))
        if not block:
            return t.answer(-2)
        time.sleep(.001)


def fd_kind(t, fd):
    try:
        s = os.stat(f'/proc/{t.pid}/fd/{fd}')
    except OSError:
        return -1
    if stat.S_ISCHR(s.st_mode):
        return 1 if os.major(s.st_rdev) in (4, 5, 136) else 10
    return {stat.S_IFREG: 2, stat.S_IFDIR: 3, stat.S_IFIFO: 4, stat.S_IFSOCK: 6}.get(stat.S_IFMT(s.st_mode), 10)


def do_statfs(t, a, n, buf):
    if t.path(a, n) is None:
        return t.answer(-1)
    try:
        s = os.statvfs(t.here(t.name))
    except OSError:
        return t.answer(-1)
    t.write(buf, struct.pack('<QQQQ', s.f_bsize, s.f_blocks, s.f_bfree, s.f_bavail))
    return t.answer(0)


def do_sysinfo(t, buf, n):
    """Seconds up, memory (AGNOS_RAM, else 256 MiB), free memory, processes, processors."""
    if n < 40:
        return t.answer(-1)
    ram = int(os.environ.get('AGNOS_RAM', 256 << 20))
    t.write(buf, struct.pack('<QQQQQ', int(time.monotonic()), ram, ram // 2, 1, 1))
    return t.answer(0)


def do_mountlist(t, buf, most):
    """The emulated machine: an ext2 root, and a FAT disk at AGNOS_FAT where that names a directory."""
    mounts = [(1, b'/')] + [(2, p.encode()) for p in [os.environ.get('AGNOS_FAT')] if p]
    if most < 1:
        return t.answer(-1)
    for i, (kind, prefix) in enumerate(mounts[:most]):
        t.write(buf + 80 * i, struct.pack('<QQ64s', kind, len(prefix), prefix))
    return t.answer(min(most, len(mounts)))


def two(t, nr, a, n, b, m, *, anything=False):
    p = t.path(a, n, 0, anything)
    q = t.path(b, m, 1)
    if p is None or q is None:
        return t.answer(-1)
    if nr == 265:                       # linkat, following as agnos's link does
        return fail(t.linux(265, -100, p, -100, q, 0x400))
    return fail(t.linux(nr, p, q))


def one(t, nr, a, n, *more):
    p = t.path(a, n)
    return t.answer(-1) if p is None else fail(t.linux(nr, p, *more))


def do_pipe(t, out):
    r = fail(t.linux(22, t.scratch))
    if r == 0:
        t.write(out, struct.pack('<QQ', *struct.unpack('<ii', t.read(t.scratch, 8))))
    return r


def do_getcwd(t, buf, n):
    r = fail(t.linux(79, buf, n))
    return r - 1 if r > 0 else r


def do_redirect(t, src, dst):
    if src >> 8 == 0 and src == 0:
        t.stdin = dst
    return t.answer(0)


def do_sleep(t, ms):
    time.sleep(ms / 1000)
    return t.answer(0)


CALLS = {
    0: lambda t, a, b, c, d: t.linux(231, a & 0xff),
    1: lambda t, a, b, c, d: fail(t.linux(1, a, b, c)),
    2: lambda t, a, b, c, d: t.linux(39),
    4: lambda t, a, b, c, d: do_wait(t, a),
    5: lambda t, a, b, c, d: fail(t.linux(0, a, b, c)),
    6: lambda t, a, b, c, d: fail(t.linux(3, a)),
    7: lambda t, a, b, c, d: do_open(t, a, b, c),
    9: lambda t, a, b, c, d: do_mkdir(t, a, b),
    10: lambda t, a, b, c, d: one(t, 84, a, b),
    12: lambda t, a, b, c, d: t.answer(0),
    15: lambda t, a, b, c, d: t.answer(0),
    25: lambda t, a, b, c, d: do_pipe(t, a),
    27: lambda t, a, b, c, d: max(0, t.linux(9, 0, (a + 0x1fffff) & ~0x1fffff, 3, 0x22, -1, 0)),
    28: lambda t, a, b, c, d: fail(t.linux(11, a, b)),
    29: lambda t, a, b, c, d: do_getdents(t, a, b, c),
    30: lambda t, a, b, c, d: one(t, 87, a, b),
    31: lambda t, a, b, c, d: two(t, 82, a, b, c, d),
    32: lambda t, a, b, c, d: two(t, 265, a, b, c, d),
    33: lambda t, a, b, c, d: do_stat(t, a, b, c, 4),
    35: lambda t, a, b, c, d: do_sysinfo(t, a, b),
    40: lambda t, a, b, c, d: t.answer(time.monotonic_ns() // 1000000),
    41: lambda t, a, b, c, d: do_sleep(t, a),
    43: do_spawn,
    44: lambda t, a, b, c, d: t.linux(24),
    45: lambda t, a, b, c, d: fail(t.linux(318, a, b, 0)),
    46: lambda t, a, b, c, d: t.answer(int(time.time())),
    58: lambda t, a, b, c, d: fail(t.linux(8, a, b, c)),
    60: lambda t, a, b, c, d: t.answer((80 << 16) | 25),
    62: lambda t, a, b, c, d: do_redirect(t, a, b),
    63: lambda t, a, b, c, d: two(t, 88, a, b, c, d, anything=True),
    70: lambda t, a, b, c, d: one(t, 89, a, b, c, d),
    95: lambda t, a, b, c, d: t.answer(time.monotonic_ns() // 1000),
    102: lambda t, a, b, c, d: do_stat(t, a, b, c, 6),
    103: lambda t, a, b, c, d: do_statfs(t, a, b, c),
    104: lambda t, a, b, c, d: do_mountlist(t, a, b),
    111: lambda t, a, b, c, d: t.answer(fd_kind(t, a)),
    112: lambda t, a, b, c, d: one(t, 80, a, b),
    113: lambda t, a, b, c, d: do_getcwd(t, a, b),
    114: lambda t, a, b, c, d: t.answer(0),
}


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    t = Tracee(sys.argv[1], [os.environ.pop('AGNOS_ARGV0', 'kriya')] + sys.argv[2:])
    while True:
        t.stop()
        if not t.scratch:               # the first call becomes mmap, and is then made again
            keep = Regs.from_buffer_copy(t.regs)
            t.scratch = t.linux(9, 0, SCRATCH, 3, 0x22, -1, 0)
            keep.rip -= 2
            keep.rax = keep.orig_rax
            keep.orig_rax = M64
            t.regs = keep
            t.put()
            t.stop()
        saved = Regs.from_buffer_copy(t.regs)
        nr, a, b, c, d = saved.orig_rax, saved.rdi, saved.rsi, saved.rdx, saved.r10
        t.name = b''
        call = CALLS.get(nr)
        if call is None:
            print(f'agnos-run: no answer for agnos call #{nr}', file=sys.stderr, flush=True)
            r = t.answer(-1)
        else:
            r = call(t, a, b, c, d)
        if TRACE:
            print(f'[agnos] #{nr}({os.fsdecode(t.name)!r} {a:x} {b:x} {c:x} {d:x}) = {r}', file=sys.stderr, flush=True)
        r &= M64
        for n in ('rdi', 'rsi', 'rdx', 'r10', 'r8', 'r9'):
            setattr(t.regs, n, getattr(saved, n))
        t.regs.rax = r
        t.put()


if __name__ == '__main__':
    sys.exit(main())
