#!/usr/bin/env python3
"""interfere.py [before SYSCALL NAME SHELL | fail SYSCALL NAME ERRNO]... -- CMD...

What another process, or a full disk, does to a command at the worst moment, EVERY time (1.9.5).
Runs CMD under ptrace (x86_64 Linux only).

  before SYSCALL NAME SHELL   run `sh -c SHELL` just before the first such call on NAME
  fail   SYSCALL NAME ERRNO   have every such call on NAME answer -ERRNO without being made
                              (a `close` is made: Linux closes the descriptor and reports as well)

NAME is the last component of the call's path, or of the file its descriptor is open on; `*` is any
of them. SYSCALL takes an occurrence, `openat:2`, and `before` waits for that one. Exits with CMD's
status, and says `interfere: never fired: ...` on stderr, so a case can tell a hook that missed from a
rule that held. `vanish.py` is the older, narrower form of this, for one removal.
"""
import ctypes, os, signal, subprocess, sys

# Syscall -> number and the register holding its path, or `fd` for one that works on a descriptor.
CALLS = {'openat': (257, 'rsi'), 'fstatat': (262, 'rsi'), 'mkdirat': (258, 'rsi'), 'unlinkat': (263, 'rsi'),
         'unlink': (87, 'rdi'), 'rename': (82, 'rsi'), 'renameat': (264, 'r10'), 'renameat2': (316, 'r10'),
         'linkat': (265, 'r10'), 'symlinkat': (266, 'rdx'), 'utimensat': (280, 'rsi'),
         'fchownat': (260, 'rsi'), 'write': (1, 'fd'), 'read': (0, 'fd'), 'close': (3, 'fd'),
         'fchown': (93, 'fd'), 'fchmod': (91, 'fd'), 'futimens': (280, 'fd')}

class Regs(ctypes.Structure):
    _fields_ = [(n, ctypes.c_ulonglong) for n in (
        'r15 r14 r13 r12 rbp rbx r11 r10 r9 r8 rax rcx rdx rsi rdi orig_rax rip cs eflags '
        'rsp ss fs_base gs_base ds es fs gs').split()]

def text(pid, addr):
    """The string at `addr`, page by page: a read that crosses into an unmapped page is empty."""
    out = b''
    with open('/proc/%d/mem' % pid, 'rb', buffering=0) as mem:
        while addr >= 4096 and len(out) < 8192:
            try:
                mem.seek(addr)
                part = mem.read(4096 - addr % 4096)
            except OSError:
                break
            if not part:
                break
            out += part
            if b'\0' in part:
                break
            addr += len(part)
    return os.fsdecode(out.split(b'\0')[0])

def names(pid, regs, where):
    if where == 'fd':
        try:
            return os.path.basename(os.readlink('/proc/%d/fd/%d' % (pid, regs.rdi & 0xffffffff)))
        except OSError:
            return ''
    return os.path.basename(text(pid, getattr(regs, where)).rstrip('/'))

def main():
    argv, hooks = sys.argv[1:], []
    while argv[0] != '--':
        what, call, name, arg = argv[:4]
        call, _, nth = call.partition(':')
        hooks.append([what, call, name, arg, int(nth or 1), False])
        argv = argv[4:]
    cmd = argv[1:]
    libc = ctypes.CDLL(None, use_errno=True)
    libc.ptrace.restype = ctypes.c_long
    libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
    pid = os.fork()
    if pid == 0:
        libc.ptrace(0, 0, None, None)                      # PTRACE_TRACEME
        os.kill(os.getpid(), signal.SIGSTOP)
        os.execv(cmd[0], cmd)
    os.waitpid(pid, 0)
    libc.ptrace(0x4200, pid, None, ctypes.c_void_p(0x1 | 0x100000))   # TRACESYSGOOD | EXITKILL
    entering, answer, sig = True, None, 0
    while True:
        libc.ptrace(24, pid, None, ctypes.c_void_p(sig))   # PTRACE_SYSCALL
        sig = 0
        _, st = os.waitpid(pid, 0)
        if os.WIFEXITED(st) or os.WIFSIGNALED(st):
            break
        s = os.WSTOPSIG(st)
        if s != (signal.SIGTRAP | 0x80):
            if s != signal.SIGTRAP:
                sig = s                                    # deliver real signals
            continue
        r = Regs()
        libc.ptrace(12, pid, None, ctypes.byref(r))        # PTRACE_GETREGS
        if entering:
            for h in hooks:
                what, call, name, arg, nth, fired = h
                number, where = CALLS[call]
                if r.orig_rax != number or (what == 'before' and fired):
                    continue
                if name != '*' and names(pid, r, where) != name:
                    continue
                if what == 'before':
                    h[4] -= 1
                    if h[4] == 0:
                        h[5] = True
                        subprocess.run(['sh', '-c', arg], stdin=subprocess.DEVNULL)
                else:
                    h[5] = True
                    answer = -int(arg)
                    if call != 'close':
                        r.orig_rax = 2 ** 64 - 1           # no such call: nothing is done
                        libc.ptrace(13, pid, None, ctypes.byref(r))
        elif answer is not None:
            r.rax = answer & (2 ** 64 - 1)
            libc.ptrace(13, pid, None, ctypes.byref(r))    # PTRACE_SETREGS
            answer = None
        entering = not entering
    for h in hooks:
        if not h[5]:
            print('interfere: never fired: %s %s %s' % tuple(h[:3]), file=sys.stderr)
    sys.exit(os.WEXITSTATUS(st) if os.WIFEXITED(st) else 128 + os.WTERMSIG(st))

main()
