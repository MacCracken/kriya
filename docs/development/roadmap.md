# kriya — Roadmap

> **Open work only, and forward-facing.** Anything shipped is removed from this file — what landed
> and why lives in [`CHANGELOG.md`](../../CHANGELOG.md), the current snapshot in
> [`state.md`](state.md), and what it taught in [`lessons.md`](lessons.md). This file answers one
> question: *what next, in what order, against what gate.*
>
> ⚠ **Every open item names the release it can land in**, and source comments cite that slot as
> `roadmap X.Y.Z`. `scripts/lint-deferrals.sh` fails on a citation with no entry, so renumbering a
> slot means moving its citations in the same change.

## How this file is organised

| Section | Answers | Use it when |
|---|---|---|
| **Arcs** (1.9.x → 1.10.x) | *What ships next?* | Picking up work |
| **Non-goals** | *Why will this never ship?* | Before re-adding something that looks missing |
| **Gated** | *Why isn't this moving?* | Asking why an item is not in an arc |
| **Standing** | *What must I re-check every time?* | Bumping the toolchain pin |

The **Enabler map**, **Out of scope** and **Splitting policy** at the end are reference.

Two rules hold across the arcs:

- **An arc is defined by its enabler, not by its utility.** Most open work is blocked on a small
  number of shared capabilities (§ Enabler map). Shipping the enabler *is* the release; the features
  riding on it are the release notes, and one round of test work serves the whole batch.
- **⚠ Re-check a gate before planning around it — it has been wrong in both directions**
  ([`lessons.md`](lessons.md)). Every gate below was re-verified at pin 6.7.24 (1.9.4).

**M-numbers** (`M0`–`M17`) are the milestone identifiers `CHANGELOG.md` entries use. Two are open,
**M10** and **M11**, both under § Gated, and **M15** is the compiler watchlist in
[`lessons.md`](lessons.md).

## Arc sequence

| Arc | Theme | Open enabler | Next up |
|---|---|---|---|
| **1.9.x** | Parsers & numerics | none (both shipped) | **1.9.7** — local time |
| **1.10.x** | Performance | none | **1.10.2** — regex constant factors |

**1.8.x closed at 1.8.11**, when the 9.12 review's two decisions shipped. No arc depends on
another; they can be resequenced by consumer demand, and the M10 boot-burn
(§ Gated) is the signal most likely to do it. ⚠ Every arc is **new capability**: it changes what
kriya *does*, so expect an ADR and GNU-comparison work per item.

> **Renumbered 2026-11-03, after 1.8.1.** Versions 1.7.2–1.8.1 shipped out of plan (aarch64 ABI fixes
> and three cyrius pin moves), so every open slot moved up one minor to continue from 1.8.2: the old
> **1.7.2–1.7.4 are 1.8.2–1.8.4**, the old **1.8.0–1.8.5 are 1.9.0–1.9.5**, and the old **1.9.0–1.9.6
> are 1.10.0–1.10.6**. A `CHANGELOG.md` entry from before then cites the old number.
>
> **And again after 1.8.4, for the 1.8.x arc only.** Version 1.8.5 shipped out of plan: the GNU 9.12
> parity review and `date`'s refusal of decorated directives. So the open 1.8.x slots moved up one:
> deep trees **1.8.5 is 1.8.6**. The two slots the review added are **1.8.7** (vanishing entries) and
> **1.8.8** (9.12's output rules). The 1.9.x and 1.10.x numbers did not move.
>
> **And after 1.9.3, for the 1.9.x arc only.** Version 1.9.4 shipped out of plan: the cyrius 6.7.24 pin
> move, which cleared every upstream gate filed at 1.8.1. `date` output **1.9.4 is 1.9.5** and symbolic
> modes **1.9.5 is 1.9.6** (it shipped early, in 1.9.5's hardening pass). Two slots are new, for what the pin unblocked: **1.9.7** (local time) and
> **1.9.8** (the last raw syscalls).

---

## 1.9.x — Parsers & numerics

**Both enablers have shipped:** float formatting at 1.9.0, as `src/lib/xfloat.cyr`
([ADR 0032](../adr/0032-floats-are-the-x86-extended-format-computed-in-integers.md)), and the
byte-suffix parser at 1.9.2, as `kriya_xstrtou` in `src/lib/args.cyr`. `sort`'s keys shipped at 1.9.1
([ADR 0033](../adr/0033-sort-compares-keys-as-gnus-keycompare-in-the-c-locale.md)), and its
temporary runs and `tail`'s follow modes at 1.9.2
([ADR 0034](../adr/0034-tail-follows-by-polling-as-gnus-disable-inotify-loop.md)). Date input
shipped at 1.9.3, as GNU's whole `parse_datetime` grammar in UTC, not the subset this slot proposed
([ADR 0035](../adr/0035-date-strings-are-gnus-parse-datetime-ported-in-utc.md)), and date output at 1.9.5, as
GNU's `strftime` ([ADR 0036](../adr/0036-one-formatter-is-gnus-strftime-in-utc.md)). The rest of the arc is utility work.


- **1.9.7 — Local time.** ⭐ **Unblocked at 1.9.4**: cyrius 6.7.23 answered the 2026-11-03 filing
  ([resolved](https://github.com/MacCracken/cyrius/blob/main/docs/development/issues/archived/2026-11-03-chrono-has-no-local-time.md))
  with `lib/chrono_tz.cyr`: `tz_load`, `tz_offset_at`, `tz_date_at` and `tz_epoch_from_local`, over
  `TZ`, `/etc/localtime`, TZif files and POSIX strings. Every kriya time is still UTC.
  - **What moves**: `date`'s output and `%z` / `%Z`, the dates of `ls -l` and `stat`, `touch -t`, and
    date strings, where a string without a zone is local and a leading `TZ="ZONE"` is honoured.
    `src/lib/datetime.cyr` asks for the local zone in the same places GNU's parser does
    ([ADR 0035](../adr/0035-date-strings-are-gnus-parse-datetime-ported-in-utc.md)).
  - ⛔ **It changes the default output of three utilities**, so it needs an ADR that supersedes
    [ADR 0007](../adr/0007-date-utc-only-at-v0-7-0.md), a **Breaking** section, and `date -u` made
    real: today it is accepted and does nothing.
  - ⚠ The module is opt-in, and the smoke suite compares under `TZ=UTC` almost everywhere. The
    acceptance test is `scripts/difffuzz-date.py` and `smoke-ls.sh` / `smoke-stat.sh` over several
    zones, a skipped hour and a repeated one among them (`tz_epoch_from_local` refuses the first, as
    GNU's `touch -t` does, and takes the earlier of the second).
- **1.9.8 — The last raw syscalls.** ⭐ **Unblocked at 1.9.4**: `sys_fchdir` came at cyrius 6.7.20
  and `symlinkat`, `readlinkat` and `fchmodat2` at 6.7.22
  ([filing](https://github.com/MacCracken/cyrius/blob/main/docs/development/issues/archived/2026-11-03-stdlib-has-no-symlinkat-readlinkat-getcwd-fchmodat2.md)).
  They replace `_k_fchdir`, `fs_symlinkat`, `fs_readlinkat` and `k_fchmodat2`, four of the six numeric
  `syscall(N, …)` literals left. The others are `renameat2`, which 1.9.5 added for renames that must not replace,
  and `umask`; their wrappers are filed ([2026-12-24](https://github.com/MacCracken/cyrius/blob/main/docs/development/issues/2026-12-24-kriya-env-block-is-empty-on-agnos-and-linux-has-no-renameat2.md)),
  with `env_block`'s missing agnos arm, which would retire kriya's own walk of the entry stack. (`df` moved to the
  `Statfs` names at 1.9.5.)
  - ⚠ `tests/kriya-syscalls.tcyr` pins each of the four on x86-64 and aarch64, and has to pass
    unchanged on both. No behaviour should move.
- **1.9.9 — `--dry-run` for the utilities that change files.** [ADR 0002](../adr/0002-option-parsing-humans-and-agents.md)
  promised it to agents for every one of them and none has it: `rm`, `cp`, `mv`, `ln`, `mkdir`, `rmdir`, `touch`,
  `tee`, `sort -o`, `uniq IN OUT` and `find -delete` all refuse the word.
  - ⚠ A preview that differs from the run is worse than none. Each utility has to take the same path up to the
    system call that would change something, prompts and refusals included, and stop there. `src/lib/walk.cyr` is
    where `rm -r`, `cp -R` and `find -delete` make most of those calls.
  - ⚠ It cannot know what only the kernel does (a full disk, a permission found at `unlinkat`), and has to say so
    in `--help`. Otherwise withdraw it from the ADR, in an amendment.
- **1.9.10 — Options scripts use and kriya refuses.** Found by the 1.9.5 audit; none was on record. All of them exit
  2 today, so nothing goes wrong in silence.
  - ⭐ **POSIX asks for these**: `find -path`, `-xdev`, `-links`, `-atime`, `-ctime`. Small on what is there:
    `glob_match` on the path, `st_dev` against the start's, `_f_cmp_num` on `st_nlink`, and `-mtime`'s code on the
    other two times. Then `-iname`, `-ipath`, `-wholename` and GNU's `-type f,d`.
  - GNU's, by how often scripts use them: `grep -m`, `--color`, `-b`, `--line-buffered`, `--label`,
    `--exclude-from`, `--silent`, `--no-ignore-case`, `-T`, `-U`, `-d` and `-D` and the separator options, and a `-R`
    that follows symlinks (it is `-r`'s alias, and says so); `ls -U`, `-v`, `-X`, `-B`, `-I`, `-G`, `-Q`, `-N`,
    `--sort=`, `--time=`, `--group-directories-first`; `cp` and `mv` `-t`, `-T`, `-u`; `cp -l`, `-s`, `-x`, `--parents`, `--sparse=`,
    `--remove-destination`, `--attributes-only`, `--reflink`; `rm -I`, `--one-file-system`; `ln -i`;
    `head -z`, `tail -z`; `cut -w`, `-F` and `-O`, new in 9.12, and a delimiter of several bytes; `env -v`, `--argv0` and its signal options; `wc --files0-from`, `--total`;
    `sort --files0-from`, `--compress-program`, `--debug`.
  - ⚠ `grep -m` on a pipe must leave the input after the last selected line to the next reader
    ([`lessons.md`](lessons.md)).
  - `find -regex` still hands its pattern to niyama as it is. `src/lib/regex.cyr` (1.9.5) reads POSIX's two
    languages for `grep`; with `find` on it, three gaps of M11 close and `icase.cyr`'s rewriting can go.
  - The reporting utilities': `df --output[=LIST]`, `--total`, `-l`, `-B SIZE`, `-H`, `--sync` (the rows are cells
    already; `-B` needs `human_size` with a unit that is no power of two); `stat -f` with its own directives, and
    `--cached` (it reads the stdlib's `Statfs` names); `du -t SIZE`, `-B SIZE`, `-m`, `--si`, `--time`,
    `--files0-from`; `ls --block-size=`, `--si`, `--hide=`, `--author`, `--hyperlink`, `-Z`, with the `.` GNU puts
    after the mode of a file that has a security context.
  - ⚠ POSIX ACLs under `cp --preserve=mode` and `-p`: the copy gives the owning group the mask's permissions
    ([ADR 0013](../adr/0013-ownership-and-extended-attributes.md)). Wants an ADR of its own.
  - `date -s` and the XSI `MMDDhhmm` operand (they set the clock, and are refused saying so), `--debug`,
    `--resolution`.

---

## 1.10.x — Performance

Gaps measured against GNU. The first three were re-measured at 1.6.11 on the release box; the
v0.8.0 table in [`docs/benchmarks.md`](../benchmarks.md) is older.

- **1.10.2 — Regex and literal constant factors.** ⭐ **The quadratic search is gone** (niyama 1.2.0,
  in at 1.9.4; [filing](https://github.com/MacCracken/niyama/blob/main/docs/development/issues/archive/2026-11-03-niyama-search-quadratic-in-line-length.md)):
  `line.*005` over 100,000 lines went from 2,262 ms to 74, and `a.*b` over one line of 4,000 `a`s from
  2,529 ms to 1. What is left is a factor, measured at 1.9.4 against GNU grep 3.12:
  - **Regex**: 6 to 7 times GNU when lines are only selected, 9 to 33 times under `-o` and `-w`.
    ⚠ Upstream, and in niyama's own roadmap: a lazily built DFA for patterns without captures. `-w`
    compiles a capture. What it costs shows where no literal is required: `-cE '(ab|cd)e'` 1.7 s over 11 MB.
  - The literal half is done (1.9.5): a pattern with no operator, or a required literal in one that has some,
    is found by its rarest byte. `grep -c foo` over 11 MB takes 24 ms against GNU's 16.
- **1.10.3 — `cp` `copy_file_range(2)`** — accelerated copy with reflink where the filesystem
  supports it. Speculative; check AGNOS kernel availability before committing.
  ⚠ Sparse files keep their holes since 1.9.5, so it may be asked between holes only, and the check of `close` stays.
- **1.10.7 — Extended-precision arithmetic.** `src/lib/xfloat.cyr` is exact and slow where it does
  arithmetic, measured at 1.9.0:
  - `seq 0 0.001 1000`, a million values, takes **1.15 s against GNU's 0.19 s**. The time is the
    add and the multiply of `first + i * step` in big integers; `seq -f %a`, which formats almost
    nothing, takes as long. Two 64-bit significands fit a 128-bit product and sum in four i64
    halves, rounded in place, with the big-integer path kept for the exponent edges.
  - Any `%e` or `%g` builds the value's whole expansion: about 5 ms near 1e-4900 against GNU's 0.02, and
    0.04 at 1e-300. A short precision could scale by a power of ten and keep the full expansion for ties.
  - `xf_parse` is quadratic in the number of digits: 0.13 s for one `sort -g` key of 20,000. ⚠ Not by cutting
    digits off, since a halfway case can need thousands; take 9 or 18 of them a multiplication.
  - ⚠ The differential fuzz, `scripts/difffuzz-float.py`, is the acceptance test: every fast path
    must leave it at 0 differences.
- **1.10.8 — the later keys of `sort`.** The first key's value is kept with each line since 1.9.5, and memory is
  sorted in cache-sized pieces. Left: a value for each LATER `-g` key, which is parsed again in every comparison
  (300,000 lines under `-k1,1 -k3,3g`: 17.4 s of CPU against GNU's 3.2).
  ⚠ `scripts/difffuzz-sort.py` is the acceptance test, at 0 differences on 9.4, 9.7 and 9.12.

---

## Non-goals — settled, do not re-open as unfinished work

⚠ These are not deferrals. Each was measured or decided; re-adding one to an arc means re-opening a
decision, which needs an ADR rather than a roadmap line.

- ⛔ **Multibyte `tr` and `uniq -i`.** `tr` is byte-based in every GNU locale (`tr 'é' 'e'` on
  `café` yields `cafee`, because SET1 is two bytes) and `uniq -i` does not fold non-ASCII. kriya
  matches both. Changing either would **diverge from GNU and silently alter existing scripts**, so
  it is sovereign design needing its own ADR — not a gap.
- **Users who exist only in LDAP / SSSD / systemd-homed.** They have no line in `/etc/passwd` and
  resolve to numeric ids. Closing that means NSS, which means dynamic linking — a **No-Go** for a
  static tool.
- **UTF-8-locale quoting.** kriya is byte-oriented and escapes every high byte, matching GNU under
  `LC_ALL=C`; GNU under a UTF-8 locale renders valid multi-byte bare. More verbose, never wrong —
  the escaped form round-trips identically. Changing it means decoding UTF-8 in the quoter (the
  `cut` / `wc` precedent exists) and wants an ADR. (`src/lib/quote.cyr` points here.) The same goes for `ls -l`,
  which pads an owner's name of non-ASCII letters by bytes.
- **`QUOTING_STYLE`, and `POSIXLY_CORRECT` as a switch.**
  [ADR 0017](../adr/0017-environment-variables-configure-features-the-caller-turned-on.md): an
  environment variable may configure a feature the caller turned on and may never turn one on. GNU
  lets `QUOTING_STYLE` override the tty/pipe default and `POSIXLY_CORRECT` change behaviour with no
  flag — `echo`'s escapes, `du`'s 512-byte blocks — and kriya declines both. Revisit only with an
  ADR.
- **GNU `stat`'s stray `s` after a flagged `%N` on a symlink.** With a `0`, `#`, `+`, space, `'`
  or `I` flag, GNU prints `%0N` of a link as `ln -> fs` — its own conversion character, appended to a
  format it assembled. kriya prints `ln -> f`. Measured on 9.4 and 9.11; `scripts/difffuzz-stat-format.py`
  tolerates exactly that byte and nothing else. ⛔ Do not "fix" this toward GNU.
- **GNU's backslash inside double quotes under `ls -F`.** With `--quoting-style=shell-always` or
  `shell-escape-always`, GNU 9.12 writes the file `a'@b` as `"a'\@b"`, and a shell reads that back as another
  name, `a'\@b`. kriya writes `"a'@b"`, which names the file. The same for `=`, `>` and `|`. The other seven styles
  agree byte for byte. `scripts/difffuzz-quote.py` drops exactly that backslash from GNU's answer.
  (`src/lib/quote.cyr` points here.) ⛔ Do not "fix" this toward GNU.
- **Base-0 and saturating parses of `COLUMNS` and `TABSIZE`.** GNU reads both as C integers, so
  `TABSIZE=010` is 8 and `COLUMNS=0x50` is 80; kriya reads decimal, as
  [ADR 0019](../adr/0019-the-line-width-is-a-number-not-a-format.md) decided for `-w`, and warns on
  the rest.
- **`which`'s shell-state flags** — `--read-alias`, `--read-functions`, `--show-dot`,
  `--show-tilde`, `--skip-tilde`, `--skip-dot`, `--skip-functions`. Shell state belongs to agnoshi
  (CLAUDE.md scope boundaries), decided when `which` shipped (CHANGELOG `[0.4.0]`).

---

## Gated — not on the arc sequence

These are open, but their trigger is outside kriya. Each was re-verified at pin 6.7.24 (1.9.4).

⛔ **An upstream gate that is not FILED upstream is a gate nobody is working on.** Until 1.8.1 every
upstream gate here was recorded in this file alone. cyrius fixes what is filed, and niyama extends
"only if a consumer asks". niyama ADR 0009 even closed BRE backreferences because it had "no identified
bre consumer", twelve days before kriya's POSIX `grep` shipped. **Every upstream gate names its filing,
in the repo that owns the code.** cyrius's own stdlib (chrono, the syscall peers, the compiler) is filed
in cyrius `docs/development/issues/`. A FOLDED stdlib (niyama, sankoch, patra, sigil and the rest) is
filed in its own repo's `docs/development/issues/`: it is fixed and tagged there, and cyrius re-vendors
the fold byte-identical from the tag. A new upstream gate is filed in the same change that records it
here. ⭐ It works: all nine gates filed on 2026-11-03 were resolved upstream by 2026-12-19, and came in
with 1.9.4's pin.

### M10 — Consumer-burn (closes the last v1.0 criterion)

The only unchecked v1.0 criterion: one downstream consumer green. **Trigger sequence:**

1. AGNOS USB-keyboard-on-boot resolves (tracked at agnos, out of kriya scope).
2. AGNOS coreutils integration — kriya symlinks in the init userland, agnoshi `$PATH` resolving to
   them.
3. First green boot-burn with kriya in init.
4. Incident log at `docs/audit/<date>-consumer-burn.md`.
5. Release checkboxing the criterion.

⭐ **Boot-burn is a parallel signal, not a blocking gate.** It will tell us which utilities early
boot actually hits, whether the [ADR-0003](../adr/0003-symlink-follow-policy.md)/0004/0005 policies
hold up in practice, whether cold start matters in aggregate over a real init sequence, and **which
features to promote** based on real script usage — which may resequence every arc above. CI builds
the agnos target on every push; what is gated is the consumer.

### agnos kernel gaps (upstream)

Found by the 1.9.5 audit and filed at agnos 2026-12-24. Each has a safe answer in kriya today.

- **`stat` names no filesystem, and fails on FAT and exFAT**
  ([filing](https://github.com/MacCracken/agnos/blob/main/docs/development/issues/2026-12-24-kriya-stat-names-no-filesystem-and-fails-on-fat.md)).
  Two files on two mounts whose inode numbers agree are "the same file" to `cp`, `mv` and `ln`, which then refuse.
- **A failed call does not say why**
  ([filing](https://github.com/MacCracken/agnos/blob/main/docs/development/issues/2026-12-24-kriya-every-failure-is-minus-one.md)).
  kriya looks for the likely reason with a second question (`_k_why` in `src/lib/sys.cyr`). Where it finds none the message is
  "operation not permitted", whatever happened.
- **A directory open follows a link on ext2**
  ([filing](https://github.com/MacCracken/agnos/blob/main/docs/development/issues/2026-12-24-kriya-a-directory-open-follows-a-link.md)).
  AO_NOFOLLOW is not looked at with AO_DIRECTORY, so a directory swapped for a link between the walk's look and its
  open is entered. kriya looks first, which leaves that moment.

### M11 — niyama regex gaps (upstream)

Regex-surface gaps whose fix belongs to niyama rather than kriya. niyama is a fold, fixed and tagged in its
own repo and re-vendored by cyrius from the tag. The five gaps this entry used to carry (the GNU BRE
operators, leftmost-longest, the POSIX-literal `*`, `\(^`, and backreferences) were fixed in niyama 1.2.0
and shipped here at 1.9.4. Five are left:

⭐ **`grep` is out of this since 1.9.5**: it translates its pattern itself (`src/lib/regex.cyr`, ADR 0005), so
only the last two items below still concern it. The first three are `find -regex`'s, and moving `find` to that
translator closes them here (1.9.10).

- ⛔ **`\<` and `\>` in niyama's RE2 are the characters `<` and `>`** — filed 2026-12-24:
  [`2026-12-24-niyama-re2-word-anchors-read-as-literals.md`](https://github.com/MacCracken/niyama/blob/main/docs/development/issues/2026-12-24-niyama-re2-word-anchors-read-as-literals.md).
  `find -regextype posix-extended` gives a WRONG ANSWER, not an error, and always has.
- **`[[=a=]]` and `[[.a.]]`** are refused by `find -regex`, because niyama does not have them. In niyama's 1.3.0
  plan, item 3.
- **A backslash inside a bracket is an escape in niyama and a literal in POSIX.** `[\]` is refused, and
  `[\.]` does not match a backslash. In niyama's 1.3.0 plan, item 2.
- **`grep`'s: ten groups that count, a repeat above 1,000 and `x\{0\}*` in a BRE are refused** — filed 2026-12-24:
  [`2026-12-24-niyama-bre-group-and-repeat-limits.md`](https://github.com/MacCracken/niyama/blob/main/docs/development/issues/2026-12-24-niyama-bre-group-and-repeat-limits.md).
  Ten groups work through RE2 unless the pattern also needs `\1`, `\<` or a byte that is not ASCII.
- **A backreference search can run out of steps** — filed 2026-12-24:
  [`2026-12-24-niyama-bre-budget-charges-compares-not-made.md`](https://github.com/MacCracken/niyama/blob/main/docs/development/issues/2026-12-24-niyama-bre-budget-charges-compares-not-made.md).
  kriya says so and exits non-zero; the filing is about how soon. `\(.\{20,\}\)\1` over one 3,000-byte
  line gives up in 0.3 s, where GNU answers.

`scripts/difffuzz-grep.py` is the measure for all of it: random patterns against the local GNU `grep`, with
each known difference counted under its name.

---

## Standing

### The toolchain pin-bump checklist

⛔ **Run these, do not recall them** — a status established by reading has been wrong before
([`lessons.md`](lessons.md)).

1. `cyrius.cyml` `[package].cyrius` — the source of truth, never the CI YAML.
2. **`cyrius lib sync --full`**, not `cyrius deps`, and ⛔ **right after editing the pin, before any
   `deps` or `build`** — those re-stamp the lock with the new pin but keep the old pin's rows for
   files they do not vendor, and `lib sync` then refuses those rows by name (`--relock` accepts the
   new snapshot explicitly). Since 6.6.17 `lib sync --full` re-locks every file it writes; check with
   `cyrius deps --verify` (all entries, 124 at 6.7.24). ⚠ `deps` resolves without re-vendoring, and
   the build then warns that bundled libs are behind the pin. ⚠ `cyrius build` re-copies the modules
   `[deps].stdlib` DECLARES on every build and never the rest, so the undeclared bundled libs drift
   silently without `--full`.
3. `python3 scripts/watchlist-scan.py` — M15a / M15c / M15d / M15i, exits non-zero on a hit.
4. Re-measure M15a's premise: a two-local probe must still give `|&b - &a|` = 8 / 32 / 144.
5. Build **both** targets, plus every `tests/*.tcyr` and `tests/*.fcyr` subset (M15e). ⛔ **Read the
   build output**: a `duplicate symbol` / `duplicate fn` warning is a collision with the stdlib (M15i),
   not noise — and since 6.6.20 every call binds the LAST definition, so a duplicate changes what
   runs. ⭐ Then the aarch64 build: `cyrius build --aarch64 src/main.cyr` and
   `tests/kriya-syscalls.tcyr` under `qemu-aarch64`, plus `ls` on a pty (`script -qec`). It is the
   only run where that test discriminates; on x86_64 it passes the old layer too.
6. Full smoke suite, `scripts/difffuzz-grep.py` (the regex engine is a fold, and moves with the pin),
   both lints, `vet`, fuzz under poison (since 6.6.18 it covers `alloc()` and an
   overwrite exits 86). ⚠ Compare the smoke total against the OLD binary in the same container, not
   against the last release's figure: the skip set moves with the environment.
7. **Re-verify every gate in this file** (§ Gated, and each arc item citing upstream) — a pin bump
   is when an upstream blocker quietly disappears. ⛔ **And check that each upstream gate names its
   filing** in the owning repo's `docs/development/issues/`: cyrius for cyrius's own stdlib, the fold's
   own repo for a folded one (niyama, sankoch, …), or `archived/` once resolved. One that names none
   is filed in the same change: at 1.8.1 none of the six had ever been filed, so for up to six months
   nothing upstream was moving on any of them.

### The compiler watchlist

Lives in [`lessons.md`](lessons.md) § The compiler watchlist — the standing list of ways the Cyrius
compiler and kriya interact badly, M15a–M15i. ⚠ **Re-run every detection in it at each toolchain pin
bump**; a pin move is exactly when a latent instance stops being latent.

---

## Enabler map

What still gates the arcs. Ship the enabler and everything under it becomes small.

| Enabler | Home | Unblocks | Slot |
|---|---|---|---|
| `lib/chrono_tz.cyr` | **shipped upstream** (cyrius 6.7.23) | local time in `date`, `date -d` / `touch -d`, `ls -l`, `stat`, `touch -t` | 1.9.7 |
| niyama word anchors in RE2, bracket backslash, `[=a=]` | **upstream, filed or planned** | `grep -E`, `find -regextype posix-extended` | M11, gated |
| niyama lazy DFA | **upstream, planned** | `grep` regex speed | 1.10.2 |

---

## Out of scope

Fixed boundaries. A new utility that passes the [ADR-0006](../adr/0006-utility-scope-non-posix.md)
four-criteria gate can land as a 1.x.y, but the list below does not move.

- **Anything with a sovereign home** — `cat` (owl), `vim` (cyim), `git` (sit), `htop` (chakshu),
  shell builtins (agnoshi).
- **Archive** (`tar`, `gzip`, `unzip`) — goes wherever sankoch extracts a sovereign archive CLI.
- **Networking** (`ping`, `curl`, `ssh`, `nc`, `wget`) — separate domain repos.
- **GPU / display / window management** — wrong layer.
- **Compiler tooling** — `awk` and `sed` are big enough to deserve their own repos; `make` is a build
  system.
- **Per-utility binaries** — explicit choice via ADR 0001; revisit only if dispatcher overhead
  exceeds budget.
- **Windows / non-Linux** — AGNOS-targeted. ⚠ If that ever changes, the pin floor is **6.6.6**:
  before it, a PE `O_APPEND` overwrote from offset 0 and `O_TRUNC` left the old tail behind, which
  is `tee -a` and `tee` (`src/cmd/tee.cyr`) failing at the only two things they do.

## Splitting policy

If a single utility crosses **~400 lines of code** or grows a non-trivial dependency surface,
propose extracting it into its own repo. ⚠ **Seventeen exceed it** (non-blank, non-comment lines,
measured at 1.7.0); the largest are `ls` (**2,201**), `grep` (1,475), `cp` (1,332) and `find`
(1,006), and none has been split. The threshold is a **prompt to decide**, not an
automatic trigger: the multi-tool is the right home while they share `src/lib/`, and the question is
whether a given utility has stopped sharing.

⛔ **Decided 2026-09-22: no split-outs until AGNOS is running fully, and then only as time permits.**
Until then the threshold is recorded, not acted on — measure the figures at each arc boundary so the
eventual decision starts from numbers, but do not propose an extraction in a release. `ls` will be
first in line when it comes: its GNU output surface (dates, `--dired`, tab stops, nine quoting
styles, the full colour table) makes it half again the next utility, and most of that is rendering
`src/lib/` does not share.

## Adopting cmdit (CLI parsing)

⛔ **Not a candidate today.** This is recorded so nobody has to re-derive it. It is demand-gated, not a forced
sweep, and has no slot on the arc sequence. cmdit's roadmap lists kriya as its `argv[0]` multiplexer case
(`cmdit_basename` + `cmdit_raw_argv`). This note was read against cmdit 1.2.6 source on 2026-10-14. Nothing was
built or run. ⚠ The lines it cites are 1.9.4's: 1.9.5 rewrote the expander and the option walk of `src/lib/args.cyr`.

**The multiplexer half already has cmdit's caller-side shape.**

- `src/main.cyr:277-288` selects the utility from `path_basename_ptr(argv(0))` and falls back to `kriya <util>`
  with `start = 2`. `:289-318` adds `--list`/`--version`/`--help`, recognised only in that `kriya <util>` form.
  `:93-153` is the one table that both routes and feeds `--list`.
- cmdit would only swap `path_basename_ptr` → `cmdit_basename`. That is one call, and the two differ only on a
  trailing `/`: `src/lib/path.cyr:35` trims it, cmdit returns the empty tail.
- A `cmdit_verb` row has no place for the `*_help_declare` pointer that `--list` needs. Nothing is gained here.

**The per-utility half is a full option grammar ([ADR 0002](../adr/0002-option-parsing-humans-and-agents.md)) that
cmdit lacks.** `src/lib/args.cyr` (1,535 lines) wraps stdlib `flags`. It serves 242 `flags_add_*` registrations
across 38 utilities. 26 of them call `kriya_args_parse*` by grep, although the note at `args.cyr:235` still says
28. Each item below is something kriya ships and cmdit 1.2.6 does not:

- **Clusters and attached values** (`-rf`, `-n5`, `-rfvn10`): ADR 0002 *Allowed forms*, with the expander at
  `args.cyr:216-240` and `:385`. cmdit returns `CMDIT_ERR_BUNDLED` for these. They are on cmdit's v2 backlog, and
  kriya is a second consumer for that item, against the "only darshini needs bundling" line in cmdit's roadmap.
- **Optional-value longs:** `cp --preserve=LIST`, `sort --check=quiet`, `tail --follow=name`, and
  `uniq --group`/`--all-repeated` (`args.cyr:24-30`, `:82-89`, `:800-817`). Also on the v2 backlog.
- **`--bool=VALUE` refused:** `args.cyr:17-22` records that `sort --reverse=nonsense` used to exit 0. cmdit's
  `_cmdit_apply` sets the bool and drops the value, which is the same defect.
- **Option recognition stops at the first operand**, which `xargs`/`env` command lines need (`kriya_args_parse_lead`
  in `args.cyr`). cmdit keeps recognising options after an operand until `--`, and `cmdit_verb_trailing_after`
  only applies to a verb.
- **No positional cap:** `args.cyr:953-957` records that `kriya rm *` over 200 files deleted 128 and exited 0, until
  stdlib 6.6.5 grew the table. cmdit still drops anything past `CMDIT_POS_MAX` (128) silently.
  ⛔ **Adopting cmdit today would bring that back.**
- **Linear argv:** `kriya_argv_flat` (`args.cyr:174-203`) walks `/proc/self/cmdline` once. At 1.6.17 this took
  `rm -f` over 20,000 names from 1,451 ms to 67 ms. `cmdit_argv` calls stdlib `argv(i)` once per argument, which is
  the quadratic form.
- **Flag-table introspection:** two parts of kriya read the stdlib `flags` entry layout directly:
  - the spec-driven expander (`kriya_short_type` and `_kriya_flag_type` in `args.cyr`);
  - the help and `--help=json` renderer (`src/lib/help.cyr:197-232`, `:466-484`).
  cmdit's layout is not API, and cmdit exposes verb accessors only (1.2.0), with no flag accessors.
- **Kept in kriya's own code whatever the parser:** grep `-NUM` (`args.cyr:45-54`), head/tail obsolescent counts
  (ADR 0023), order-sensitive queries (`kriya_opt_seq`, `args.cyr:995-1083`), the `--help=json` pre-scan
  (`args.cyr:869`), and GNU-shaped diagnostics.

**What does fit:**

- `-h` and `-V` are deliberately unclaimed (ADR 0002; `ls -h`, `sort -V`).
  `cmdit_help_short(h, 0)`/`cmdit_version_short(h, 0)` free them and keep `--help`/`--version`.
- `cmdit_repeat` covers `kriya_argv_collect` (`args.cyr:1099`).
- Exact-name matching and interleaved operands agree with ADR 0002.

- [ ] **Re-check when cmdit grows positionals and makes `cmdit_argv` linear.** Both are internal fixes. Flag
  introspection and the grammar items would be append-only additions. Gated, no slot. Then:
  - Add the block below. Keep `"args"` and `"io"`, and keep `"flags"` until the last utility leaves it.
  - Migrate one utility at a time behind the expander. `1.3.0` is not tagged yet as of 2026-10-14.
  - The identity bar is the GNU-oracle smoke suite: 41 `scripts/smoke-*.sh`, notably `smoke-option-forms.sh`,
    `smoke-help.sh`, `smoke-help-json.sh` and `smoke-list.sh`.
  - Also run `scripts/lint-help-schema.sh`, plus `tests/kriya.tcyr` (about 120 lines on the parse layer) and
    `tests/kriya.bcyr`. `tests/kriya-posix.tcyr`, `tests/kriya-syscalls.tcyr` and the three `.fcyr` harnesses do
    not touch parsing (checked).

```
[deps.cmdit]
git = "https://github.com/MacCracken/cmdit.git"
tag = "1.3.0"
modules = ["dist/cmdit.cyr"]
```

References: cmdit's [`README.md`](https://github.com/MacCracken/cmdit/blob/main/README.md) (API reference) and
[`docs/development/roadmap.md`](https://github.com/MacCracken/cmdit/blob/main/docs/development/roadmap.md)
(v2 backlog, out of scope). Worked migrations: kii `src/cli.cyr` and anuenue `src/main.cyr`.

**Update — cmdit 1.3.0 / 1.3.1 (2026-10-14).** Three items in the list above are now fixed in cmdit:

- **No positional cap (1.3.1):** the positional array doubles instead of dropping past 128, and a refused growth is
  `CMDIT_ERR_NOMEM`. Adopting cmdit no longer brings back the `rm *` truncation.
- **`--bool=VALUE` refused (1.3.1):** `CMDIT_ERR_UNEXPECTED_VALUE`, so `sort --reverse=nonsense` fails, as GNU's does.
- **Linear argv (1.3.0):** `cmdit_argv` walks `/proc/self/cmdline` once on Linux, the same fix as `kriya_argv_flat`.

The verdict stands. Clusters and attached values, optional-value longs, stopping at the first operand, and
flag-table introspection are still missing, so kriya is not a candidate yet.

**Update — cmdit 1.3.x / 1.4.0 (2026-10-14).** Two more items in the list above are now covered:

- **Option recognition stops at the first operand (1.3.4):** `cmdit_stop_at_positional(h, 1)`. The first operand,
  a lone `-` included, ends the options, and every later token is an operand, flag-shaped or not. A `--` after it
  stays data, unlike `cmdit_verb_trailing_after`, which consumes one; that is the `ls -1 | xargs rm --` case.
- **Flag-table introspection (1.3.7):** `cmdit_flag_count` and `cmdit_flag_short_at` / `_long_at` / `_type_at` /
  `_help_at`, plus `_long_alias_at`, `_default_at`, `_choices_at`, `_metavar_at`, `cmdit_flag_is_required` and
  `cmdit_flag_is_repeat`. They cover what `src/lib/help.cyr:197-232` and `:466-484` read from the stdlib entry
  layout. `cmdit_flag_find_short(h, ch)` and `cmdit_flag_find_long(h, name, len)` return the parser's own `-x` /
  `--name` lookup as an index or -1, span-based, so the `--name=value` bytes up to the `=` need no copy. With
  `cmdit_flag_type_at` they answer the expander's question (`_kriya_flag_type` in `args.cyr`) without reading cmdit's layout.

Also since the 1.3.1 update: `cmdit_err_token` / `cmdit_err_value` (1.3.3) give the offending token and value
for GNU-shaped diagnostics, and `cmdit_help_fd(h, 1)` (1.3.5) prints help on stdout. 1.4.0 changes no API or
output; it makes a parse about 2× faster and `--help` over 10× faster.

Still missing, both on cmdit's v2 backlog: **clusters and attached values**, which can stay in kriya's
pre-parse expander now that it can query cmdit's table, and **optional-value longs** (`--preserve[=LIST]`,
`--check[=quiet]`, `--follow[=name]`), which cmdit has no form for. The verdict stands on the second. If the
re-check above happens, pin `tag = "1.4.0"` instead of `"1.3.0"`.
