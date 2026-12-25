# Getting started with kriya

kriya ships thirty-eight utilities in one static binary. This guide covers building it, how the
dispatcher routes a command, the shared library, and the loop for changing or adding a utility.
The current version and per-utility status are in [`../development/state.md`](../development/state.md).

## Build and test

```sh
cyrius deps                                    # resolve the pinned stdlib into lib/
cyrius build src/main.cyr build/kriya          # the dispatcher, for Linux x86-64
cyrius build --agnos src/main.cyr build/kriya_agnos
cyrius test                                    # tests/kriya.tcyr, kriya-posix.tcyr and kriya-syscalls.tcyr
cyrius bench tests/kriya.bcyr                  # in-process micro-benchmarks
for s in scripts/smoke-*.sh; do sh "$s"; done  # behaviour, compared with the local GNU tools
python3 scripts/difffuzz-options.py            # random command lines against GNU; one difffuzz-*.py per engine
sh scripts/fuzz.sh                             # the *.fcyr harnesses under a poisoned allocator
```

⚠ The smoke scripts compare kriya against the GNU coreutils, findutils and grep on the host, byte
for byte and exit status included, so those must be installed. `sh scripts/check-oracles.sh` prints
which binary each comparison will really run; a `find` that is secretly `bfs`, or a `printf` that is
the shell builtin, would make a wrong answer look right.

## The dispatcher

```sh
ln -s "$(pwd)/build/kriya" /usr/local/bin/cp   # a symlink per utility
cp a b                                         # argv[0] is `cp`: the cp utility runs
./build/kriya cp a b                           # or name it: argv[1] is the utility
./build/kriya --list                           # every utility, as JSON
./build/kriya cp --help                        # the page; --help=json for agents
```

```
shell ──exec(cp)──→ cp (symlink → kriya)
                        ↓
                    src/main.cyr: dispatch("cp", start)
                        ↓
                    the utility table: _util_add("cp", &cmd_cp, &cp_help_declare)
                        ↓
                    cmd_cp(start) in src/cmd/cp.cyr
```

`start` is where the utility's own arguments begin in argv: 1 for the symlink form, 2 for
`kriya cp`. This is the BusyBox pattern, [ADR 0001](../adr/0001-busybox-dispatcher-vs-n-binaries.md).

## The shared library

Each utility is one file in `src/cmd/`, and what they have in common lives in `src/lib/`:

| Module | What it holds |
|---|---|
| `args.cyr` | the option parser and its iterator, on the stdlib's flags, and number parsers that never wrap ([ADR 0002](../adr/0002-option-parsing-humans-and-agents.md)) |
| `help.cyr` | `--help`, `--help=json` and `--version`, from each utility's declaration |
| `exit.cyr` | `EXIT_SUCCESS` / `EXIT_FAILURE` / `EXIT_USAGE` ([ADR 0008](../adr/0008-posix-exit-code-policy.md)) |
| `errmsg.cyr` | errno → message |
| `report.cyr` | the one diagnostic line, `kriya <util>: <operand>: <message>` ([architecture 001](../architecture/001-errno-message-policy.md)) |
| `quote.cyr` | GNU's shell-escape quoting, for `ls`, `stat %N` and every diagnostic |
| `str.cyr` | backslash escapes, and unsigned digits |
| `lines.cyr` | a line reader of any length, over one descriptor |
| `human.cyr` | sizes as `ls`, `du` and `df` print them, blocks and `-h` |
| `sys.cyr` | the syscall layer, both targets, and output, held back until it has to go ([architecture 004](../architecture/004-output-is-held-back-until-it-has-to-go.md)) |
| `fs.cyr` | `*at()` calls, stat helpers, `fs_realpath`, sets of (device, inode) |
| `walk.cyr` | the one directory walk of `find`, `du`, `rm -r`, `cp -R` and `grep -r` ([ADR 0029](../adr/0029-walks-keep-32-directories-open-and-stop-when-the-way-back-moved.md)) |
| `path.cyr` | path primitives |
| `glob.cyr` | fnmatch-style matching |
| `regex.cyr`, `icase.cyr`, `bre.cyr` | a POSIX pattern read and written out for niyama, ASCII case folding, and a search that says when it gave up |
| `litset.cyr` | many fixed strings, looked for all at once |
| `mode.cyr` | octal and symbolic file modes, for `find -perm` and `mkdir -m` |
| `datetime.cyr` | GNU's date strings ([ADR 0035](../adr/0035-date-strings-are-gnus-parse-datetime-ported-in-utc.md)) |
| `strftime.cyr` | GNU's date formats ([ADR 0036](../adr/0036-one-formatter-is-gnus-strftime-in-utc.md)) |
| `xfloat.cyr` | the x86 extended float, in integers ([ADR 0032](../adr/0032-floats-are-the-x86-extended-format-computed-in-integers.md)) |
| `vercmp.cyr`, `md5.cyr` | `sort -V`'s order, and `sort -R`'s digest |
| `protected.cyr` | the `/` refusal ([ADR 0004](../adr/0004-rm-refuses-root.md)) |
| `backup.cyr` | `-b` / `--backup=CONTROL` / `-S`, for `cp`, `mv` and `ln` |
| `userdb.cyr` | `/etc/passwd` and `/etc/group`, parsed directly |
| `spawn.cyr` | fork, exec and wait, keeping stderr and every exit outcome distinct |
| `argbatch.cyr` | command lines that fit, counted as GNU counts ([ADR 0026](../adr/0026-batched-exec-counts-a-command-line-as-gnu-does.md)) |

## Adding or changing a utility

The loop CLAUDE.md § *Process* describes, in the shape the code takes:

1. **Roadmap check.** The work has a slot in the [roadmap](../development/roadmap.md), or an ADR
   justifies it.
2. **Measure first.** Read the POSIX page, then measure GNU — on the host and in the
   `ubuntu:24.04` container, since GNU versions disagree — before writing anything.
   [`lessons.md`](../development/lessons.md) is the list of ways this has gone wrong.
3. **The utility.** `src/cmd/<util>.cyr` holds a flags spec (`flags_new()`, `flags_add_bool`,
   `flags_add_str`), a `<util>_help_declare()` record (`help_begin`, `help_positional`,
   `help_exit`, `help_example`) and `fn cmd_<util>(start: i64): i64`, which parses with
   `kriya_args_parse(spec, start)` and reports through `errmsg_report` or `report_note`.
4. **Wire it.** `include "src/cmd/<util>.cyr"` in `src/main.cyr`, and one `_util_add` line in
   `util_table_init`.
5. **Tests.** `tests/kriya.tcyr` for pure helpers, and `scripts/smoke-<util>.sh` comparing stdout
   bytes and the exit status with GNU. ⚠ Run the new assertions against the previous release's
   binary as well: an assertion that passes on both has proved nothing.
6. **The gate.** Build all three targets (`--agnos`, `--aarch64`); `cyrius test`; `cyrius lint` on each touched file;
   `cyrius vet src/main.cyr`; `sh scripts/lint-deferrals.sh`; `sh scripts/lint-help-schema.sh`; every
   smoke script; `sh scripts/fuzz.sh`; `python3 scripts/watchlist-scan.py`.
7. **Documentation.** An ADR for an option-set decision or a deviation from POSIX or GNU. At
   release: the CHANGELOG entry (released items only), the `state.md` entry and rows, and the
   roadmap slot removed.
8. **Version.** `sh scripts/version-bump.sh X.Y.Z` writes `VERSION` and `src/version_str.cyr` and
   inserts the `state.md` stub.

## Safety defaults for destructive utilities

- **`rm` refuses `/`, with no escape hatch.** There is no `--no-preserve-root`
  ([ADR 0004](../adr/0004-rm-refuses-root.md)); `rm -r link/` on a symlink to a directory is refused
  too ([ADR 0010](../adr/0010-rm-refuses-a-trailing-slash-symlink-operand.md)).
- **No recursion without `-r`, no force without `-f`.**
- **`cp` will not replace an existing file** unless `-f`, `-i`, `-n` or a backup says how
  ([ADR 0024](../adr/0024-cp-and-mv-resolve-force-interactive-and-no-clobber-as-gnu-does.md)); `mv`
  replaces, as POSIX says.
- **Symlinks are not followed on destructive paths** and no flag asks
  for it ([ADR 0003](../adr/0003-symlink-follow-policy.md)).
- **`-i` needs a terminal.** With no tty on stdin it is a usage error rather than a hang
  ([ADR 0002](../adr/0002-option-parsing-humans-and-agents.md)).

## Next

The [roadmap](../development/roadmap.md) for what is open, and [`../adr/template.md`](../adr/template.md)
for writing a decision record.
