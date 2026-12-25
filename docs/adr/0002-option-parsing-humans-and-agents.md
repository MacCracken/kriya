# 0002 — Option parsing for humans and agents

**Status**: Accepted
**Date**: 2026-05-17

## Context

Every kriya utility takes options on the command line: `cp -r -f src dst`, `wc -l file`, `grep -i -v pattern file`. The dispatcher hands an `argc` and `argv` window to `cmd_<util>(start)`; everything after that is the utility's responsibility.

Two distinct callers exercise this surface:

- **Humans** — shells, scripts, muscle memory. Want short flags (`-r`), clustering (`-rfv`), `--long-form` for readability in scripts, both `--key value` and `--key=value`, friendly error messages, completion-friendly long names.
- **Agents** — LLMs, schedulers, build systems, package managers. Want one canonical form per concept, no silent ambiguity, no prefix matching, no interactive hangs, machine-readable help, stable flag sets across versions, exit codes that distinguish "usage" from "operation failure".

A single utility cannot ship two parsers. The question is which behaviors survive in the one parser, and which we explicitly refuse.

POSIX gives a floor: short flags, `--` terminator, exit 2 on usage error. GNU adds: long flags, `--key=value`, prefix matching, optional values, abbreviations. Neither standard considers agents directly.

## Decision

**One parser, in `src/lib/args.cyr`, supporting POSIX-short + GNU-long with hard restrictions chosen for agent safety. The same parser serves both audiences; agent-friendly choices win where they conflict with GNU permissiveness.**

### Hard rules (No-Gos)

1. **No prefix matching — of names OR of their values.** `--ver` does not match `--version`.
   ⚠ Extended explicitly at 1.4.3: an option's **VALUE** is matched in full too. GNU's `argmatch`
   accepts any unambiguous prefix (`uniq --group=sep`, `--group=b`), and kriya does not — a prefix
   that is unambiguous today becomes ambiguous the day a method is added, which is the same
   silent-drift argument that rules out prefix names. ⛔ An **empty** value (`--group=`) is an error
   rather than the default, as it is in GNU: the caller wrote `=` and meant something.
   ⚠ `sort --sort=`, `sort --check=` and `tail --follow=` broke this rule from 1.9.1 to 1.9.4, taking
   prefixes as GNU does; since 1.9.5 one matcher, `kriya_argmatch`, serves them and compares whole words.
   A short form worth having is a word of its own, listed as such: `date -Is`, `-Im`, `-Ih`.
   Long names are spelled in full or the parse fails with exit 2. (GNU getopt-long permits abbreviation; we reject it: silent drift across releases.)
2. **No libc-style `getopt` reordering.** `kriya cp src -r dst` is parsed left-to-right with `-r` as a flag and `src`/`dst` as positionals — flags can interleave with positionals — but the relative order of positionals is preserved as written. No silent re-shuffle.
3. **No optional flag values.** `--color` with no value is a boolean; `--color=auto` carries a value. A flag is either a boolean or it requires a value — never both. (Ambiguity here is the single biggest source of agent miscalls.)
   ⚠ Amended at 1.9.5, for what had shipped since: **a GNU option whose value is optional may have
   one, attached only.** `cp --preserve`, `ls --color`, `uniq --group` and `--all-repeated`, `sort
   --check`, `tail --follow`, `--backup` and `date --iso-8601` take `=VALUE` or none, and `date` has
   `-I` and `-IFMT`. Nothing takes the next argument for an optional value, so no command line reads
   two ways. `xargs --replace`, `--max-lines` and `--eof` and `tee --output-error` are optional-value options in
   GNU and require theirs here ([ADR 0016](0016-tee-signal-dispositions.md),
   [ADR 0026](0026-batched-exec-counts-a-command-line-as-gnu-does.md)).
4. **No interactive prompts when stdin is not a tty.** Destructive `-i` (interactive) on a pipe is a usage error, not a hang. Detected via `isatty(STDIN_FILENO)` before any prompt.
5. **No prompts in `--dry-run` mode under any circumstance.** Dry-run prints what would happen, exits 0, touches nothing.
6. **No silent option deprecation.** A flag that's been retired must either still parse (with a one-line stderr deprecation note) or fail loudly. Never silently mean something else.
7. **No C, no libc, no `getopt(3)`.** The parser is pure Cyrius, on top of stdlib `lib/args.cyr` (`argc()` / `argv(n)`). Matches kriya's "static, zero-dep" line in `CLAUDE.md`.

### Allowed forms

| Form | Example | Notes |
|---|---|---|
| Short boolean | `-r` | |
| Short cluster | `-rfv` | All but the last must be boolean. |
| Short with value (separate) | `-n 10` | |
| Short with value (attached) | `-n10` | Last in cluster: `-rfvn10`. |
| Long boolean | `--recursive` | |
| Long with value (separate) | `--count 10` | |
| Long with value (attached) | `--count=10` | **Canonical agent form.** |
| Positional terminator | `--` | Everything after is positional, even `-x`. |
| Negative-number positional | `cmd -- -5` | Use the terminator. Raw `-5` is rejected as an unknown short flag. ⚠ Two exemptions, each owning its reason: `seq` takes `-5` and `-.5` anywhere, and `-inf` and `-nan` after its first operand (through the shared parser since 1.9.5), and `printf` has no options at all ([ADR 0025](0025-printf-takes-every-argument-as-data.md)). |

### Help and capability discovery

Every utility supports two help forms with the same content, different shape:

- **`--help`** — human form. ⚠ **Not `-h`**: see the `-h` note under *Consequences → Neutral*. `-h` is reassigned per utility (`du -h`, `df -h`, `ls -h` and `sort -h` mean human-readable; `grep -h`, `nl -h` and `touch -h` something else again) and `--help` carries help duty alone. Sections in fixed order: `NAME`, `SYNOPSIS`, `DESCRIPTION`, `OPTIONS`, `EXIT CODES`, `EXAMPLES`. Prose is wrapped at 80 columns; an option's description stays on its line, and may be longer. ANSI styling only on a terminal.
- **`--version`** — `NAME (kriya) VERSION` for a utility, bare `kriya VERSION` for the dispatcher.
  Accepted by every utility, as GNU does, so a caller need not know whether the thing it is talking to
  is a symlink or the dispatcher. ⚠ **Not `-V`**: GNU gives that to `sort`'s version-string sort and
  kriya reserves it for the same, so claiming it would force `sort` to be the one utility where a
  short letter means something else — the same reasoning that keeps `-h` out of help duty.
  ⛔ Like `--help`, it is *intercepted* rather than declared in any flags spec, so any code that scans
  argv for an operand boundary must know about it; `xargs --version` printed nothing and hung on
  arrival for exactly that reason.
- **`--help=json`** — machine form. Schema in [Appendix A](#appendix-a-help-schema). Stable per major version. An agent that has not seen kriya before can `kriya <util> --help=json` and parse the flag table without prior knowledge.

Top-level `kriya --list` returns the full utility table as JSON: one entry per utility, with `name`, `summary`, `exit_codes`. This is the agent's entry point for discovering what kriya can do without grepping docs.

### Destructive-operation rules (cross-utility)

Every utility that modifies persistent state (file content, file metadata, filesystem structure) supports:

- `--dry-run` — print intended actions to stdout, exit 0, mutate nothing.
- Exit 2 on usage error, exit 1 on operation failure. (`grep`-style "no match → 1" is utility-specific and documented in that utility's `--help`.)
- Refusal of `-i` (interactive) when stdin is not a tty — usage error.

### API surface (sketch — full impl lands in a separate commit)

```cyrius
# Spec built once per utility, at the top of src/cmd/<util>.cyr
var spec = spec_new("cp");
spec_add_short(spec, 'r', ARG_BOOL, "recursive");
spec_add_short(spec, 'f', ARG_BOOL, "force");
spec_add_short(spec, 'i', ARG_BOOL, "interactive");
spec_add_long(spec, "dry-run", ARG_BOOL);
spec_set_positional(spec, 2, 0);   # min 2, max unbounded (cp src... dst)

# In cmd_cp(start)
fn cmd_cp(start: i64): i64 {
    if (args_parse(spec, start) != 0) { return EXIT_USAGE; }
    if (args_has("dry-run") == 1) { ... }
    if (args_has("interactive") == 1 && isatty(0) == 0) {
        return usage_error("cp: -i requires stdin to be a terminal");
    }
    ...
}
```

The spec is built at startup (gvar bump-allocated, no `gvar_toks` cost — the spec is heap-resident, pointed to by one global per utility); the parse result lives in a thread-local-style global owned by the parser. `cmd_<util>` reads it through `args_has` / `args_get_*`.

## Consequences

- **Positive**
  - **One parser to audit.** All utilities share the same option grammar; a parser bug fixes propagate to every utility. Per-utility code is tiny — declare a spec, call `args_parse`, read results.
  - **Agents can introspect.** `--help=json` + `kriya --list` give an LLM enough to call any utility correctly without baked-in knowledge of the kriya API.
  - **No silent ambiguity.** Prefix matching, optional values, and silent option reordering — the three GNU features most likely to bite agents — are off.
  - **Interactive correctness.** `cp -i < /dev/null` fails fast instead of hanging in a non-interactive pipeline.
  - **Dry-run is universal**, once it is there (*Implementation status*): every destructive utility has the same dry-run behavior, and agents can preview without per-utility logic.
  - **Stable across releases.** The "no silent deprecation" rule means agents written against v0.5 still parse correctly under v1.0, or fail loudly enough to notice.

- **Negative**
  - **No prefix matching costs human ergonomics.** Heavy GNU users will notice that `--ver` no longer works. Mitigation: long names are explicit and tab-completion in the shell handles abbreviation. ADR-worthy tradeoff; we take the agent side.
  - **Help-schema discipline.** Every utility now owes a `--help=json` schema that conforms to Appendix A. Missing entries fail CI (lint rule lands with `src/lib/args.cyr`).
  - **`--help=json` output is a public interface.** Schema changes go through deprecation. Locked behind a `KRIYA_HELP_SCHEMA_VERSION` constant in `src/lib/args.cyr`; major-version bumps require an ADR.
  - **Cyrius gvar limit pressure.** Each utility's spec is one heap pointer in a global — fits in budget — but ~40 utilities means ~40 gvars dedicated to specs. Plenty of headroom (256 limit), counted in `state.md` once M1 lands all six utilities.

- **Neutral**
  - **POSIX vs GNU labeling.** kriya does not claim POSIX-strict on flag handling: `--key=value` is GNU, not POSIX. Each utility's `--help` lists its non-POSIX flags so a strict POSIX consumer sees the boundary.
  - **`-h` collides with `du -h`, `df -h` and `ls -h` (human sizes) and with `sort -h`.** Per-utility, `-h` is reassigned to the utility's meaning and `--help` carries help duty alone. Documented in each utility's `--help`. ADR captures the principle; per-utility deviations don't need separate ADRs.

## Alternatives considered

- **POSIX-only (no long flags).** Maximizes portability and minimizes parser size; rejected — long flags are the agent-friendly form. Without `--recursive`, an agent has to ship a short-flag table per utility.
- **GNU permissive (prefix matching, optional values, getopt reordering).** Familiar to users of GNU coreutils; rejected — the three permissive features are exactly the ones that cause agent miscalls in production. Prefix matching alone has bitten dozens of CI pipelines on GNU coreutils version bumps.
- **Subcommand grammar (`kriya cp --recursive=true src dst`).** Cleanest agent form; rejected — breaks POSIX shape (`cp foo bar` must work as-is from any shell script that exists today).
- **JSON-only input (`kriya call '{"util":"cp","flags":{"recursive":true},"args":["src","dst"]}'`).** Best possible agent form; rejected — humans would revolt. Kept as a possible future addition under a different binary entry, not a replacement.
- **Per-utility custom parsers.** Each `cmd_<util>` owns its own argv walk; rejected — guaranteed inconsistency across the multi-tool, defeats the "one binary, one audit surface" win from ADR 0001.

## Appendix A — `--help=json` schema (v1)

> **Amended 2026-08-25 (kriya 1.3.1), schema version 1 — additive only.** The
> original sketch shipped with three changes, all forward-additive and therefore
> *not* a version bump: `destructive` and `notes` were added, and `options`
> gained a `null` form. Consumers written against the original sketch keep
> working; they ignore fields they do not know, which v1 already required.

```json
{
  "schema": "kriya-help/v1",
  "name": "cp",
  "summary": "Copy files and directory trees.",
  "synopsis": "cp [OPTIONS] SOURCE... DEST",
  "notes": "⚠ cp under -R does not follow symlinks unless -L or -H says so (ADR 0003).",
  "destructive": true,
  "options": [
    { "long": "recursive", "short": "r", "kind": "bool", "value": "none", "description": "Copy directories recursively." },
    { "long": "force", "short": "f", "kind": "bool", "value": "none", "description": "Overwrite destination without prompting." },
    { "long": "dry-run", "short": null, "kind": "bool", "value": "none", "description": "Print actions; do not modify the filesystem." }
  ],
  "positional": { "min": 2, "max": null, "names": ["SOURCE", "DEST"] },
  "exit_codes": {
    "0": "success",
    "1": "a copy failed, or a destination existed without -f",
    "2": "usage error"
  },
  "examples": [
    "cp notes.txt backup.txt",
    "cp -r src/ dest/"
  ]
}
```

Fields are required unless explicitly nullable. Unknown fields are reserved
(agents must tolerate forward-additive changes within v1).

### Field semantics

- **`schema`** — `"kriya-help/v" + KRIYA_HELP_SCHEMA_VERSION`. The renderer
  builds this from the constant rather than writing a literal, so the tag cannot
  drift from the version it claims.

- **`options[].value`** — `none`, `optional` or `required` (since 1.9.5, additive): whether the option takes a
  value. An optional one is attached only, `--color=always` (rule 3). `kind` keeps its first meaning, and an
  option whose value is optional is a `bool` there.

- **`notes`** — nullable. The second DESCRIPTION paragraph: per-utility operand
  semantics and safety caveats, with ADR references. ⛔ **This is where the
  refusals live** — `rm`'s "refuses `/` with no escape hatch (ADR 0004)",
  `grep`'s "PATTERN is an operand only when neither `-e` nor `-f` supplies it".
  An agent reading only the machine form would otherwise never see the part of
  the page written specifically to stop it doing damage.

- **`destructive`** — true when running the utility can modify persistent state
  (file content, file metadata, or filesystem structure), **either directly or
  by executing a command the caller supplies**. Writing to stdout is not
  destructive. ⚠ Delegation counts: `xargs`, `env` and `find` (via `-exec`)
  mutate nothing themselves, but `xargs rm` is exactly the invocation a completer
  should warn about. As of 1.3.1 the true set is `cp`, `mv`, `rm`, `ln`, `mkdir`,
  `rmdir`, `touch`, `sort` (`-o`), `tee`, `uniq` (`OUTPUT`), `env`, `xargs`,
  `find`.

- **`options`** — **three-way, not two.** ⚠ The invariant a completer depends on
  is that **an advertised option can be typed**: `scripts/smoke-help-json.sh`
  runs every advertised boolean short against the binary and fails if it comes
  back as a usage error, and checks the converse — that an unadvertised letter is
  refused — so "everything is accepted" cannot satisfy it. The one deliberate
  exception is an option that is *named but refused*, like `find -H`, whose
  description must say `NOT IMPLEMENTED`.
  - an array — the option table, read back out of the same `flags_new()` spec the
    parser uses, so it cannot drift from what is actually accepted;
  - `[]` — the utility genuinely accepts no options;
  - `null` — the utility's options are **not machine-declared**. ⛔ Collapsing
    `null` into `[]` would tell an agent that `du` has no `-h`, which would be
    false. `null` means "read the human form".
    ⭐ **As of 1.3.7 no utility renders `null`.** The seven that did — `find`,
    `date`, `du`, `df`, `env`, `echo`, `seq` — hand-rolled their argv walks then,
    because their operand grammars are irregular (`+FORMAT`, a bare `-DIGIT`
    negative operand, POSIX echo's passthrough, find's expression). But each now
    declares a spec that **its own parser consults as the acceptance gate**: the
    walk asks the spec whether an option exists before dispatching on it, and
    refuses anything the spec does not carry. ⛔ That is the distinction that
    matters — a spec the parser never reads is a second source of truth, and
    `find` carried one for five releases that was built, never read, and never
    even called. The encoding stays for a future utility that cannot do this.

- **`positional.min`** — the smallest operand count **any valid invocation** may
  have. ⚠ An option that supplies the operand's role (`grep -e PATTERN`) or
  waives the requirement (`rm -f`) lowers it. The rule: a validator using this
  field must never reject a correct invocation. The conditions themselves are
  spelled out in `notes`.

- **`positional.max`** — `null` when unbounded. An integer only where the code
  actually rejects a higher count.

- **`positional.names`** — the placeholders used in `synopsis`, in order, so the
  two forms agree. A repeated operand contributes its name once
  (`cp [OPTIONS] SOURCE... DEST` gives `["SOURCE", "DEST"]`).

- **`exit_codes`** — JSON object keys are strings, so codes are quoted. ADR 0008's
  0/1/2 are the floor; a utility overrides or extends.

### Stability

⚠ **This output is a public interface.** Adding a field is allowed within a major
and needs no bump. Removing or retyping one is a break: bump
`KRIYA_HELP_SCHEMA_VERSION` in `src/lib/args.cyr` and write an ADR.
`scripts/smoke-help-json.sh` pins every field above, and — the load-bearing part
— **feeds the advertised `positional` bounds back to the real binary to confirm
they are enforced.** A schema that lies about operand counts is worse than no
schema, because an agent trusts it.

## Implementation status (as of 1.9.5)

One parser, `src/lib/args.cyr`, reads every utility's options against its spec, clusters and attached
values included. It has one iterator, `kriya_opt_next`, and every utility whose options depend on
their order uses it; until 1.9.5 nine of them walked `argv` again by hand, and five parsed long
options themselves. `find`'s expression, `printf` and `echo` have grammars of their own.

`--help`, `--help=json` and `kriya --list` come from the same specs, and `scripts/lint-help-schema.sh`
keeps them complete.

**Not implemented: `--dry-run`.** No utility has it, so rule 5 and *Destructive-operation rules*
describe an intention. It is roadmap 1.9.9.

## Appendix B — error message shape

Every parser error follows:

```
kriya <util>: error: <message>
```

`<message>` is one of a fixed set:

- `unknown option '--<long>'`
- `unknown option '-<c>'`
- `option '--<long>' requires a value`
- `option '-<c>' requires a value`
- `option '--<long>' does not take a value`
- `option '--<long>' value '<v>' is not a valid <kind>`
- `missing operand`, followed by ` (<WHAT>)` where which one is not plain
- `extra operand '<operand>'`
- `-i requires stdin to be a terminal`

Agents can pattern-match these without parsing free-form prose. Mistakes that only one utility can make have
messages of their own, and a value that cannot be used is reported by name, `kriya <util>: <value>: <message>`
([architecture 001](../architecture/001-errno-message-policy.md)). Exit status 2 is what they all share.
