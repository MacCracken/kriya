#!/usr/bin/env python3
"""fusefs.py MNT MODE — mount a small made-up file system on MNT, and serve it from the background.

For what no real file system here can be made to do (1.9.5). Needs the right to mount: run it in
`unshare -m -r`. The server ends with the unmount, or with the process that called this. The tree is `d1/f0` to `d1/f9`, 500 bytes each. MODE:
  odd      every file takes one 512-byte block, as on ZFS
  rderr    reading `d1` gives three names and then fails with EIO
  dead     nobody serves it: every call but the mount table's fails with ENOTCONN
  neg, huge, over   statfs counts: available below zero, 2^52 blocks, more free than there are
"""
import ctypes, os, select, stat, struct, sys

NFILES = 10
STATFS = {'huge': (2**52, 2**51, 2**51, 4096), 'over': (1000, 2000, 2000, 4096),
          'neg': (1000, 100, 2**64 - 50, 4096)}      # blocks, free, available, block size

def attr(ino):
    d = ino in (1, 2)
    return struct.pack('<QQQQQQIIIIIIIIII', ino, 100 if d else 500, 1, 0, 0, 0, 0, 0, 0,
                       stat.S_IFDIR | 0o755 if d else stat.S_IFREG | 0o644, 2 if d else 1,
                       0, 0, 0, 512, 0)

def entries(ino):
    if ino == 1:
        return [(1, b'.', 4), (1, b'..', 4), (2, b'd1', 4)]
    return [(2, b'.', 4), (1, b'..', 4)] + [(10 + i, b'f%d' % i, 8) for i in range(NFILES)]

def main():
    mnt, mode = sys.argv[1], sys.argv[2]
    caller = os.getppid()
    libc = ctypes.CDLL(None, use_errno=True)
    fd = os.open('/dev/fuse', os.O_RDWR)
    opt = b'fd=%d,rootmode=40000,user_id=0,group_id=0' % fd
    if libc.mount(b'fz' + mode.encode(), mnt.encode(), b'fuse.fz', 0, opt):
        sys.exit('fusefs: ' + os.strerror(ctypes.get_errno()))
    if mode == 'dead' or os.fork():
        sys.exit(0)
    # ⚠ Nothing of the caller's may stay open: a `$(...)` around it would wait for this process.
    null = os.open('/dev/null', os.O_RDWR)
    for i in (0, 1, 2):
        os.dup2(null, i)
    while True:
        try:
            while not select.select([fd], [], [], 1)[0]:
                os.kill(caller, 0)
            b = os.read(fd, 1 << 20)
        except OSError:
            sys.exit(0)                                    # unmounted, or nobody left to serve
        _, op, uniq, ino = struct.unpack_from('<IIQQ', b)
        body = b[40:]

        def reply(data, err=0):
            try:
                os.write(fd, struct.pack('<IiQ', 16 + len(data), -err, uniq) + data)
            except OSError:
                pass                                       # the caller has gone

        if op == 26:                                       # INIT
            reply(struct.pack('<IIIIHHIIHH', 7, 31, 65536, 0, 12, 10, 65536, 1, 0, 0) + b'\0' * 32)
        elif op == 3:                                      # GETATTR
            reply(struct.pack('<QII', 0, 0, 0) + attr(ino))
        elif op == 1:                                      # LOOKUP
            name = body.split(b'\0')[0]
            hit = [i for i, n, _ in entries(ino) if n == name]
            if hit:
                reply(struct.pack('<QQQQII', hit[0], 0, 0, 0, 0, 0) + attr(hit[0]))
            else:
                reply(b'', 2)
        elif op in (14, 27):                               # OPEN, OPENDIR
            reply(struct.pack('<QII', 0, 0, 0))
        elif op == 28:                                     # READDIR
            _, off, size = struct.unpack_from('<QQI', body)
            names = entries(ino)
            if mode == 'rderr' and ino == 2:
                names = names[:5]
                if off >= 5:
                    reply(b'', 5)
                    continue
            out = b''
            for k, (i, n, t) in enumerate(names):
                e = struct.pack('<QQII', i, k + 1, len(n), t) + n
                e += b'\0' * (-len(e) % 8)
                if k >= off and len(out) + len(e) <= size:
                    out += e
            reply(out)
        elif op == 17:                                     # STATFS
            v = STATFS.get(mode, (1000, 500, 400, 1024))
            reply(struct.pack('<QQQQQIIII', *v[:3], 100, 50, 512, 255, v[3], 0) + b'\0' * 24)
        elif op in (18, 25, 29):                           # RELEASE, FLUSH, RELEASEDIR
            reply(b'')
        elif op not in (2, 36, 42):                        # FORGET, INTERRUPT, BATCH_FORGET: no reply
            reply(b'', 38)

main()
