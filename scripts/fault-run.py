#!/usr/bin/env python3
"""fault-run.py — run a program with one of its system calls failing (1.9.5).

A full disk, a dying network mount and a process limit are hard to arrange in a test, and each is a
system call answering an error. This answers one in their place: the call is not made.

Usage: python3 scripts/fault-run.py FAULT [FAULT...] -- PROGRAM [ARG...]

FAULT is NAME[@FIRST[-LAST]][/fd=N]=ERRNO, for example
    close/fd=1=28       every close of descriptor 1 answers ENOSPC
    getdents64@2=5      the second getdents64 answers EIO
    write@1-3=4         the first three writes answer EINTR
    fork@2-=11          every fork but the first answers EAGAIN (`fork` is fork, vfork and clone)

Children run without faults. The exit status is the program's; 125 when a fault never fired, so a
test that does not reach its call fails. A name stands for every form of its call: `unlink` is unlink,
rmdir and unlinkat. x86-64 Linux only.
"""
import ctypes, os, re, signal, sys

NAMES = {'read': [0, 17], 'write': [1, 18, 20], 'open': [2, 257, 437], 'close': [3], 'stat': [4, 5, 6, 262, 332],
         'lseek': [8], 'mmap': [9, 12], 'fork': [56, 57, 58, 435], 'execve': [59, 322], 'wait4': [61],
         'rename': [82, 264, 316], 'mkdir': [83, 258], 'link': [86, 265], 'unlink': [84, 87, 263],
         'symlink': [88, 266], 'readlink': [89, 267], 'chmod': [90, 91, 268, 452], 'chown': [92, 93, 94, 260],
         'getdents64': [217], 'utimensat': [280], 'copy_file_range': [326], 'getrandom': [318]}
libc = ctypes.CDLL(None, use_errno=True)
libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
REGS = ['r15', 'r14', 'r13', 'r12', 'rbp', 'rbx', 'r11', 'r10', 'r9', 'r8', 'rax', 'rcx', 'rdx', 'rsi', 'rdi',
        'orig_rax', 'rip', 'cs', 'eflags', 'rsp', 'ss', 'fs_base', 'gs_base', 'ds', 'es', 'fs', 'gs']


class Regs(ctypes.Structure):
    _fields_ = [(n, ctypes.c_uint64) for n in REGS]


def ptrace(req, pid, addr=0, data=0):
    if libc.ptrace(req, pid, addr, data) < 0:
        raise OSError(ctypes.get_errno(), 'ptrace %d' % req)


def parse(s):
    m = re.fullmatch(r'(\w+)(?:@(\d+)(-(\d*))?)?(?:/fd=(\d+))?=(\d+)', s)
    if not m or m.group(1) not in NAMES:
        print('fault-run: bad fault %r' % s, file=sys.stderr)      # 125, not a status a test may want
        sys.exit(125)
    first = int(m.group(2) or 1)
    last = first if m.group(2) and not m.group(3) else int(m.group(4) or 1 << 60)
    return {'nr': NAMES[m.group(1)], 'first': first, 'last': last, 'seen': 0, 'fired': 0,
            'fd': None if m.group(5) is None else int(m.group(5)), 'errno': int(m.group(6))}


if '--' not in sys.argv:
    sys.exit(__doc__)
cut = sys.argv.index('--')
faults, cmd = [parse(s) for s in sys.argv[1:cut]], sys.argv[cut + 1:]
pid = os.fork()
if pid == 0:
    ptrace(0, 0)                                                # TRACEME
    os.kill(os.getpid(), signal.SIGSTOP)
    os.execvp(cmd[0], cmd)
os.waitpid(pid, 0)
ptrace(0x4200, pid, 0, 1 | 0x10 | 0x100000)                     # SYSGOOD, TRACEEXEC, EXITKILL
regs, started, entering, sig = Regs(), False, True, 0
while True:
    ptrace(24 if started else 7, pid, 0, sig)                   # SYSCALL once the program runs, CONT until
    sig = 0
    st = os.waitpid(pid, 0)[1]
    if os.WIFEXITED(st) or os.WIFSIGNALED(st):
        for f in faults:
            if not f['fired']:
                print('fault-run: a fault never fired', file=sys.stderr)
                os._exit(125)
        os._exit(os.WEXITSTATUS(st) if os.WIFEXITED(st) else 128 + os.WTERMSIG(st))
    s = os.WSTOPSIG(st)
    if st >> 8 == signal.SIGTRAP | (4 << 8):                    # execve done; its own exit stop comes next
        entering, started = started, True
        if entering:
            entering = False
        continue
    if s != signal.SIGTRAP | 0x80:
        sig = 0 if s == signal.SIGTRAP else s
        continue
    if not entering:
        entering = True
        continue
    entering = False
    ptrace(12, pid, 0, ctypes.addressof(regs))                  # GETREGS
    for f in faults:
        if regs.orig_rax not in f['nr'] or (f['fd'] is not None and regs.rdi != f['fd']):
            continue
        f['seen'] += 1
        if not f['first'] <= f['seen'] <= f['last']:
            continue
        f['fired'] += 1
        regs.orig_rax = (1 << 64) - 1                           # no such call: the kernel does nothing
        ptrace(13, pid, 0, ctypes.addressof(regs))
        ptrace(24, pid, 0, 0)
        os.waitpid(pid, 0)                                      # the way out
        ptrace(12, pid, 0, ctypes.addressof(regs))
        regs.rax = (1 << 64) - f['errno']
        ptrace(13, pid, 0, ctypes.addressof(regs))
        entering = True
        break
