# 0008 — POSIX exit-code policy: three-tier convention + per-utility specifics

**Status**: Accepted; amended at 1.8.11 (`ls` keeps the baseline's 1 where GNU exits 2) at 1.9.1 (`sort` exits 2 for every error) and at 1.9.5 (three rows of the table corrected; output that is lost)
**Date**: 2026-05-18

## Context

Exit codes are part of POSIX's API surface — a shell pipeline's behavior depends on what `if`, `&&`, `||`, and `$?` see. kriya's 38 shipped utilities each emit exit codes through `src/lib/exit.cyr`'s three-value enum:

```
EXIT_SUCCESS = 0      # successful invocation
EXIT_FAILURE = 1      # general failure
EXIT_USAGE   = 2      # usage error
```

This three-tier convention is consistent across every utility — `kriya cp /missing /tmp` exits 1, `kriya cp --bogus` exits 2, `kriya cp valid valid2` exits 0. The convention is good but **POSIX defines per-utility codes that override the generic 1**:

- `grep`: 0 (any match), 1 (no match), 2 (error). 1-on-no-match means "no match" is *not* an error.
- `find`: 0 (all ops succeeded), >0 (any error).
- `xargs`: 0, 123 (any child non-zero), 124 (child exit 255), 125 (a child killed by a signal), 126 (child cannot execute), 127 (child not found).
- `env`: child's exit on success, 126 (cannot execute), 127 (not found).
- `test`/`[`: 0 (true), 1 (false), 2 (error).
- `diff`: 0 (no diff), 1 (diff), 2 (trouble).

Without a written policy, future utilities risk emitting the generic 1 where POSIX names a specific code, or worse — emitting `EXIT_FAILURE` where the POSIX code is *not* failure (grep's "no match" is the canonical trap).

The M7 audit catalogs the shipped utilities as conformant for exit codes, but the policy itself is unwritten. This ADR fixes that.

## Decision

**kriya follows POSIX exit codes everywhere POSIX names them, and uses the three-tier `EXIT_SUCCESS` / `EXIT_FAILURE` / `EXIT_USAGE` convention as the default fallback.**

**Three-tier baseline (applies to every utility unless POSIX overrides):**

| Code | Constant | Meaning |
|---|---|---|
| 0 | `EXIT_SUCCESS` | Successful invocation: every operand processed, no errors. |
| 1 | `EXIT_FAILURE` | General failure: per-operand error (missing file, permission denied) or invocation-wide failure. Multi-operand operations propagate `EXIT_FAILURE` if *any* operand failed. |
| 2 | `EXIT_USAGE` | Usage error: unknown option, missing required argument, invalid value, mutually-exclusive option conflict. **Distinguishable from `EXIT_FAILURE` so scripts can tell "I called it wrong" from "the operation failed."** |

**Per-utility overrides** — when POSIX names specific codes, those win:

| Utility | Code | Meaning |
|---|---|---|
| `grep` | 0 | A line was selected, in any input. Under `-L` too: 0 does not mean that a name was printed (1.9.5). |
|  | 1 | No line was selected (NOT an error — pipeline tools depend on this). |
|  | 2 | Filesystem error, regex compile failure, invalid options. `-s` hides the message and keeps the 2. |
| `find` | 0 | All operations succeeded. |
|  | 1 | Any operation failed: an entry or `-newer`'s FILE could not be read, an entry could not be deleted, a command could not be run or was killed, or a command of `-exec … {} +` returned non-zero. A non-zero return under `-exec … ;` only makes the primary false. |
|  | 2 | Usage error (unknown predicate, bad `-size` suffix, missing `-exec ;`). |
| `xargs` | 0 | All child invocations succeeded. |
|  | 1 | Unusable input (an unmatched quote, a line too long, a read error), or no process to run a command in, when no command had failed before it. |
|  | 123 | Any child exited non-zero. |
|  | 124 | Any child exited with status 255 (xargs convention for "stop processing"). |
|  | 125 | A child was killed by a signal. It wins over 124, and both over 123. |
|  | 126 | A child command was found but could not be executed (permission, etc.). |
|  | 127 | A child command was not found. |
|  | 2 | xargs usage error. |
| `env` | child's exit | Successful exec: env returns the child's exit code unchanged. |
|  | 126 | Command found but cannot execute (EACCES, ENOTDIR). A file with no `#!` line is run by `/bin/sh` (1.9.5). |
|  | 127 | Command not found (ENOENT). |
|  | 2 | env usage error. |
| `diff` (future) | 0 | No differences. |
|  | 1 | Differences found. |
|  | 2 | Trouble (file not found, invalid options). |
| `test` / `[` (if shipped) | 0 | Expression evaluates to true. |
|  | 1 | Expression evaluates to false (not an error). |
|  | 2 | Syntax error in expression. |
| `sort` | 0 | Output written, or `-c` / `-C` found the input in order. |
|  | 1 | `-c` or `-C` found the input out of order (NOT an error). |
|  | 2 | Any error: an input it cannot read, an output it cannot write, a usage error (amended at 1.9.1). |

**Amended at 1.8.11: `ls` exits 1 for an operand it cannot reach, where GNU's exits 2.** GNU's `ls`
has its own three tiers: 0, 1 for "minor problems" such as a subdirectory it cannot open, and 2 for
"serious trouble", which includes any command-line operand it cannot access. Measured against 9.12,
GNU exits 2 for `ls missing`, an operand directory it cannot open, a dangling operand under `-H` or
`-L`, and a directory `-R` refuses as already listed; kriya exits 1 for each. POSIX says only ">0".
kriya keeps the baseline, so that 2 means "you called it wrong" in every utility, `ls` included: a
script that tests for 2 separates a usage error from a failed operand without knowing which utility
it ran. The smoke tests compare `ls`'s output with GNU's in these cases and assert kriya's 1.

**Amended at 1.9.1: `sort` exits 2 for every error.** POSIX names `sort`'s statuses: 0, 1 when `-c`
or `-C` finds the input out of order, and ">1" when an error occurs; GNU's is 2. kriya's `sort` exited
1 for an input it could not read, so `sort -c missing` gave the answer "not sorted", and `-C`, whose
only output is its status, could not tell a missing file from a disorder. Every error is 2 now. ⚠ One
GNU status is not followed: a bad `--check=WORD` or `--sort=WORD` is GNU's `argmatch` failure, exit 1,
which for `--check` is the disorder status; kriya keeps 2, its usage error, and `smoke-sort.sh`
asserts it ([ADR 0033](0033-sort-compares-keys-as-gnus-keycompare-in-the-c-locale.md)).

**Amended at 1.9.5: output that is lost has a status.** When standard output cannot be written, or
closing it fails, an otherwise successful run ends with `write error: <reason>` and GNU's status for
it: 1, but 2 for `grep` and `sort`, where 1 is an answer, and 125 for `env`. `ls` keeps 1, as above.
The same release corrected this table: `grep -s` has kept the 2 since 1.8.6, `xargs`'s 125 is about a
child, and a command under a path that is not a directory is 126, as in GNU's `env` and `xargs`.

**Multi-operand atomicity policy:** for utilities that take multiple operands (`cp foo bar dst/`, `rm a b c`, `wc a b c`), each operand is attempted independently. The invocation exits 1 if *any* operand failed; the others still get processed. Exception: `rm`'s protected-paths refusal (ADR 0004) is invocation-atomic — if any operand matches a protected path, *no* operand is touched and exit is 2.

**Implementation guidance:**

- Every `cmd_X` returns through one of the `EXIT_*` constants (or a per-utility specific code).
- Use `EXIT_FAILURE` (1), not raw `1`, in source. Same for `EXIT_USAGE`.
- Per-utility specific codes get named constants in the utility's own file (e.g. `_xargs_exit_child_failed = 123`) — don't hardcode magic numbers.
- The three-tier convention is the FLOOR. POSIX-named codes are the CEILING (utility-specific exits the script ecosystem depends on).

## Consequences

**Positive:**

- New utilities have a clear written rule to follow when they ship — read this ADR, find the per-utility table or fall back to the three-tier baseline.
- Scripts that depend on POSIX exit-code distinctions (`grep`'s no-match 1, `xargs`'s 123 vs 124) work against kriya identically to GNU. Pipeline compatibility holds.
- The `EXIT_USAGE` (2) vs. `EXIT_FAILURE` (1) split lets script authors write `if ! foo; then ...; elif [ $? -eq 2 ]; then echo "I called it wrong"; fi` without ambiguity.

**Negative:**

- The per-utility override table needs to grow when new utilities ship. M7 catalogs the current state; future audits (annual or on major-version cuts) must keep it current.
- A junior contributor writing a new utility might miss the per-utility table and ship generic-1 where a specific code applies. Mitigation: the `cyrius lint` rule list could grow a "POSIX exit-code check" for known utilities — deferred work.

**Neutral:**

- The three-tier baseline matches BSD coreutils convention. No conflict with the de facto Unix ecosystem.

## Alternatives considered

- **Generic-1-everywhere, ignore POSIX specifics.** Considered and rejected: would break `grep`-in-pipeline behavior, which is critical-path for thousands of common scripts. Non-starter.
- **Per-utility ADR for each exit-code table** (one ADR per `grep`, `xargs`, `env`, etc.). Considered and rejected: too much ADR surface for what's a single policy decision. The override table belongs in one place where future utilities can find it.
- **No three-tier baseline — just per-utility codes.** Considered: the three-tier `0/1/2` convention is "default unless overridden." Removing it would mean every new utility has to define its own exits. The baseline saves work without conflicting with POSIX overrides.
