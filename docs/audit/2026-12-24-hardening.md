# kriya — 1.9.5 hardening audit

**Date**: 2026-12-24
**Version audited**: 1.9.4 (38 utilities, cyrius 6.7.24)
**Result**: the fixes, in 1.9.5
**Reference**: GNU coreutils 9.12, findutils 4.11 and grep 3.12 on the host; coreutils 9.7 and 9.4 in containers

## Method

Twenty-two auditors read the frozen 1.9.4 tree, each blind to the others: eleven an area of the utilities
(`cp`/`mv`, dates, `find`, `grep`, `head`/`tail`/`cut`, `ls`, numbers, `sort`, `stat`/`df`/`du`, text filters, running
commands), the rest one question across all of them (destructive operations, error paths, memory, security, targets,
performance, refactoring, the shared library, comments, infrastructure, tests). Every finding was then given to two
others: one to reproduce it, one to look for the decision that makes it intended.

| | findings | critical | high | medium | low | info |
|---|---|---|---|---|---|---|
| as reported | 657 | 47 | 114 | 223 | 197 | 76 |

None was refuted by both readers; fourteen were by one, and were settled by hand. ⚠ The numbers count reports, not
defects: what matters most was found by several auditors, from different sides. The tables below fold them. A name such
as `cp#4` is the auditor and the finding's number.

The tests were audited by breaking the code: 275 mutants, one error path or guard removed in each, against the unit tests
and the smoke suites. 136 survived; for 85 of those an assertion was written that passes on the original and fails on the
mutant, and the other 51 are equivalent, or need a race or a privilege.

## Critical: data lost or written in the wrong place, at exit 0

| Defect in 1.9.4 | Found as |
|---|---|
| `cp -Rf` onto a tree that shares inodes with the source (a `cp -al` snapshot, a link to the source directory) emptied every file | cp#0 tests#0 |
| `cp -R` into itself through a symlink copied until the disk was full | cp#1 destructive#13 tests#10 |
| `cp -R DIR/.. DST/` wrote into the parent of DST | cp#2 |
| `cp -b a~ a` and `mv -b a~ a`, which restore a backup, destroyed it | cp#3 destructive#7 security#1 tests#7 |
| `cp -P`, `-d`, `-a` and `-R` of a symbolic link ignored `-n`, `-i` and `-b`, and replaced the link's own target with a link to itself | cp#4 cp#5 errors#0 tests#1 tests#5 tests#6 |
| `mv` across file systems merged into a directory it could not read, overwriting, and removed it on failure | destructive#0 errors#3 fslib#0 tests#11 |
| `mv` across file systems wrote THROUGH a symbolic or hard link at the destination, and into a device or FIFO | destructive#1 errors#1 errors#2 errors#7 security#0 tests#8 |
| `cp -a` onto a file with other names changed those too | cp#10 tests#9 |
| `mv x/f y/f DIR` destroyed the first `f` | destructive#2 tests#4 |
| `mv LINK TARGET` replaced the data with a link to itself | destructive#3 tests#2 |
| `ln -sf a a`, `ln -sf a .` did the same | destructive#4 tests#3 |
| `ln -b` left the file under its backup's name, the older backup gone, when the link could not be made | tests#12 destructive#11 security#13 |
| an answer longer than 8 bytes to an `-i` prompt answered the next prompt too (`rm`, `mv`, `cp`) | destructive#6 memory#0 refactor#0 |
| a full disk reported by `close(2)` was not looked at, and `mv` then removed the source | errors#4 cp#6 |
| `rm -rf` of a bind mount of `/`, and `find LINK/.. -delete`, got past the protected-directory check | destructive#5 security#21 find#0 |
| `[^x]` in a glob was a literal `^`, so `find -name '[^k]*' -delete` deleted what it was told to keep | find#1 grep#0 statlike#0 statlike#7 |
| with standard output or error closed, output and messages went into the user's file | headtail#1 errors#12 infra#5 security#15 |
| agnos: `tee -a` overwrote the start of the file, and `sort`'s temporary file followed a planted link | fslib#1 headtail#0 targets#1 targets#2 sort#1 |
| agnos: `lstat` followed links, so `find -delete` left the tree and `rm` could not remove a link | fslib#2 targets#0 |
| agnos: programs run by `xargs` and `find -exec … +` got no arguments | targets#3 |

## High: crashes, hangs, silent wrong answers

| Area | Defects in 1.9.4 |
|---|---|
| `cp`, `mv` | a failed copy removed a destination it had not made (cp#7 errors#5 security#3); the source was opened by name after it was examined (cp#8 security#4), the destination without `O_EXCL` (cp#9 errors#6 security#5); hard links and backups of a walk by full path (security#6); `cp -af` onto its own last copy refused (cp#11) |
| `rm`, `ln`, `mkdir`, `touch` | `rm -f -i` did not ask (destructive#9 comments#0); `touch` failed on every existing directory and blocked on a FIFO (datetime#0 datetime#1 destructive#8 errors#10), and stamped 30 February (refactor#4); `mkdir -m` was open to others first and followed a link (security#7); `ln -f` left temporary names behind (destructive#10) |
| `find`, `xargs`, `env` | with SIGCHLD ignored, `find -exec` was always false and `xargs` stopped (exec#0 errors#8); `xargs -P` counted children it had not started and left zombies (exec#1 exec#2); without `/proc` the environment was empty (exec#4 errors#11); `-type` took any letter (find#2) |
| `grep` | output into its own input grew without end (grep#1); lines cut at 64 KiB (grep#2); `-f EMPTY` took the file for the pattern, only the last `-f` counted (grep#3 grep#4 infra#3 infra#4 comments#2); a newline did not separate patterns (grep#5) |
| option reader | `grep -e --version f` printed a version (infra#0); operands after `--` were read as options (grep#6 infra#1) |
| `sort`, `tr`, `uniq`, `wc` | `sort` failed wherever 512 MiB could not be mapped (sort#0); `tr` wrote past two buffers (text#3 memory#3 comments#1), and read escapes and class names wrongly (text#0 text#6); `uniq` merged lines that differ after 64 KiB (text#1 memory#2 refactor#2 comments#3) and emptied OUTPUT before it refused its options (text#2); `wc -` and `-L` (text#4 text#5) |
| `head`, `tail`, `cut` | `tail` past 16 MiB took minutes and then answered wrongly (headtail#3), at 16 MiB an operand (headtail#4); `cut` never stopped after a write error (headtail#7), made a call for each byte (headtail#8), and ignored `--output-delimiter` (headtail#5 infra#6 memory#6) |
| `df`, `du` | `df` crashed with 65 operands (fslib#3 infra#2 memory#1 refactor#1 security#2 statlike#1), overran fixed buffers (memory#4), ran columns together (statlike#3) and hid mounts it could not ask (statlike#5 statlike#6); `du` rounded every entry up, to twice the size (statlike#2), and hid read errors (errors#9 fslib#4) |
| `ls` | bare `--color` refused (ls#0); raw names on the terminal (ls#1); no inode number past 2^63 (refactor#3) |
| `seq`, `printf` | `seq inf` went on after its output failed (numeric#0); `\u` printed as text (numeric#1) |
| agnos | trees could not be walked at all (targets#4 fslib#5); `getcwd` was always `/` (targets#5); errors were not recognised (targets#6); `ls` wrote columns into a pipe (targets#7) |

## What became of them

- **Critical and high**: all fixed, each with a test that fails on 1.9.4 or on the code without the fix. ⚠ The agnos ones are
  tested under an emulator of its system calls, and the commands of a smoke list were run on kernel 1.58.2 in QEMU.
- **Medium, low and info**: fixed, except those that ask for options kriya refuses today (roadmap 1.9.10), for `--dry-run`
  (1.9.9), and those listed under *Not done*.

The repairs were made in ten areas side by side, on one tree. Then ten other reviewers attacked each repair, and four attacked the
shared library, dates and the option reader, with no knowledge of the reasoning behind the code. They reported 94 problems, some
twenty of them regressions that the repairs themselves had made; each was reproduced before it was fixed. All are fixed. What they show about
such a pass is in [`lessons.md`](../development/lessons.md).

**The merged tree was then reviewed twice more**, by eight readers, each with a second who reproduced what was found and looked for what was
missed. Together they reported 81 more problems, most of them small, some of them made by the repairs. Three would have lost data:

- `sort -u -o F F` emptied F when memory ran out half way.
- A backup name cut to 255 bytes could be the destination itself, the source or a stranger's file, and replaced it.
- `tail -F` on agnos wrote a rotated log out again without end, and the first repair of that would have dropped the lines written just before
  the rotation.

**What those corrections had changed was reviewed a third time**, by three readers: 22 findings, five of them sentences of the CHANGELOG that said
more than was true. The one that mattered most is in 1.9.4 too, and nobody had met it: `cp -Rf a/k b/k DIR`, with `a/k` a symlink, wrote `b/k`
through the link it had just made, into a file outside DIR. All are fixed but one, which is agnos's design: it reads a relative `link/../x` as text
([ADR 0010](../adr/0010-rm-refuses-a-trailing-slash-symlink-operand.md)). After that, each change was tested and read once more, and not reviewed again.

**The tests were audited again** at the end: 620 mutants of the finished code, one line changed in each. 492 were caught. Of the others, most change
nothing a user can see (a return value nobody reads, a buffer's reserve); the rest have a case now.

One test had tested nothing: it named a system call the fault tool does not know, and the tool's exit status was the one the case expected. The tool
exits 125 for that now.

## The 2026-05-18 security audit, corrected

Its table compares kriya with the uutils advisories CVE-2026-35338 to 35381. These rows were wrong, some when they were written and
some since. The others stand.

| CVE | It said | True |
|---|---|---|
| 35343 `cut`, newline as delimiter | not exposed | was exposed: `-d` with a newline returned every line. GNU's answer since 1.9.5 |
| 35345 `tail`, name replaced by a link | not exposed | `tail -F` followed the link from 1.9.2 to 1.9.4. It refuses it now |
| 35349 `rm`, `/` checked as text | not exposed | was exposed: `/` through a bind mount passed. Checked by device and inode now |
| 35350 `cp`, mode kept when chown failed | chown not implemented | implemented at 1.6.1. Set-id bits are dropped when the owner cannot be kept |
| 35351 `mv` across file systems, owner | deferred | kept since 1.6.1 |
| 35353 `mkdir -m`, open before chmod | no chmod step | was exposed, and the chmod followed a link. The directory is private from the first call now |
| 35354 `mv`, attributes by path | not implemented | implemented at 1.6.1, by descriptor |
| 35357 `cp`, open before the last chmod | conformant | was exposed for `-p` and `-a`. Private until the owner is right now |
| 35358 `cp`, devices read as streams | documented gap | devices, FIFOs and sockets are copied as what they are since 1.9.5 |
| 35359 `cp`, link checked and then opened | mitigated by F1 | F1 covered `-R` only. The opened source is compared with the examined one now |
| 35360 `touch`, link put in place while it creates | `O_NOFOLLOW`, verified | it was not set. An existing file is no longer opened, and a new one is made with it |
| 35364 `mv`, destination removed first | replaced in place | it wrote THROUGH the destination. A new name beside it is renamed into place now |
| 35377 `env -S` | not shipped | shipped at 1.8.3, compared with GNU |
| 35380, 35381 `cut -d ''` | refused | it was taken for TAB. It is NUL since 1.9.5, as in GNU |

F3 of that audit (*same as GNU mv*) is wrong for the same reason as 35364.

## Not done, and why

- **Options that scripts use and kriya refuses** (`find -path`, `-xdev`, `grep -m`, `ls -U` and others): roadmap 1.9.10. They exit 2, so nothing goes
  wrong in silence.
- **`--dry-run`**, which ADR 0002 promises for every utility that changes files: roadmap 1.9.9.
- **`find -regex`** still hands its pattern to niyama unread; `grep` has a reader of its own now. Roadmap 1.9.10 and M11.
- **POSIX ACLs** are not kept by `cp -p`: the copy gives the owning group the mask's permissions (ADR 0013).
- **A race that needs a second user** was forced with a tracer, never won live. NFS, SELinux and a real FAT or 9p mount were not
  available. aarch64 was run under qemu, not on hardware.
- **`rm -r /*`** is not refused, because the shell expands it (architecture 003).
- Four gaps belong upstream and are filed: cyrius `env_block`, `renameat2` and `umask`; agnos's stat without a device number, and its bare −1;
  niyama's limit of nine groups.
