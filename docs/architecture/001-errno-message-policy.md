# 001 — errno → message policy

Every kriya utility that surfaces a kernel error to the user does so via the same shape. This note pins the shape so output stays predictable for both human readers and agents pattern-matching stderr.

## Invariants

1. **One source of truth for the table.** Errno → message mapping lives in `src/lib/errmsg.cyr` (`errmsg_for(errno) -> cstring`, static, no alloc). No utility opens its own table.

2. **Coverage is errnos 1..40, the POSIX core, and the higher ones a utility can meet**: 61, 71, 75, 95, 107, 110 to 113, 116, 117 and 122 (since 1.9.5). The Linux ABI fixes these numbers across all syscalls; a libc-free caller can compare numerically without translation. Others land when a utility actually needs them. Unmapped errnos do NOT fall back to a wildcard message: they print as `errno N` so the user can grep them and we can grow the table later without losing fidelity.

3. **The framing is fixed.** Every kriya error line, written to **stderr**, follows:

   ```
   kriya <util>: <operand>: <message>
   ```

   With `<operand>` optional (omitted with the following `: ` when no path/argument context is relevant). Examples:

   ```
   kriya cp: /no/such/file: no such file or directory
   kriya rm: /etc/passwd: permission denied
   kriya sleep: invalid argument
   kriya wc: /weird/fs/path: errno 87
   ```

   ⚠ **THIS NOTE HAD THE TWO FIELDS THE WRONG WAY ROUND until 1.6.6**, and every one of the four examples was written in the reversed order. The code has always emitted operand-then-message — GNU's shape — across all 38 utilities, so the note was describing something that never shipped. Corrected against the implementation rather than the other way round, because the implementation is what agents and scripts already match on. ⭐ It survived because there was no single implementation to compare it against; see rule 5.

   The leading `kriya ` is literal — not the utility's argv[0] — so symlink-form invocation (`./cp`) and dispatcher-form invocation (`kriya cp`) produce identical output. Agents pattern-match on this prefix.

4. **Trailing newline is mandatory.** One write per error line: `k_write` holds descriptor 2 back until the newline and writes the line whole ([note 004](004-output-is-held-back-until-it-has-to-go.md), 1.9.5). Until then a line was up to seven writes, so two processes on one log could mix theirs. Utility code may write multiple error lines per invocation when iterating (`cp` over many sources, `rm -r` walking a tree); each ends with `\n`.

   ⛔ **AND THE OPERAND IS SHELL-QUOTED WHEN IT NEEDS IT, which is what makes rule 4 true rather than aspirational.** Writing the operand raw let a filename containing a newline split one diagnostic across two lines — measured at 1.6.5, `kriya realpath: a` / `b: no such file or directory`. ⚠ It also made `kriya rm: a b: no such file or directory` unreadable: one operand, or two?

   The style is `QUOTE_DIAGNOSTIC` in `src/lib/quote.cyr`, which is GNU's `quotearg_style_colon` and differs from `ls`'s shell-escape in exactly two bytes: `:` is quoted (the message itself is colon-delimited, so `a:b` would be unparseable) and `/` is bare (every path has one; `ls` names never do, which is why `/` was never in the measured set). Measured against GNU across ten shapes — plain, spaces, quotes, tabs, newlines, `=`, `:`, paths and the empty string — all ten match.

5. **One implementation, not one per utility.** `errmsg_report(util, operand, errno)` in `src/lib/report.cyr` is the only place the shape above is written. ⛔ There were **twenty-four byte-identical copies** of it in `src/cmd/`, differing solely in the utility name — so the shape could not be changed without twenty-four edits, and therefore never was. Collapsing them removed 401 lines and is what let the quoting rule land in one place. Beside it, `report_what(util, what, operand, errno)` writes the longer frame, `kriya ls: cannot read directory 'X': permission denied`, for a message that has to say which step failed (1.9.5).

6. **No localisation.** Messages are ASCII, lowercase except for proper nouns, no terminating period. This matches GNU coreutils style and keeps grep patterns short.

7. **`<message>` is exactly what `errmsg_for(errno)` returns.** Utilities do not paraphrase. If a utility wants extra context (e.g. "while reading from"), it goes in the operand slot, not the message slot.

8. **A warning that has no errno uses the same frame** (1.6.12), through `report_note(util, context, message)` in `src/lib/report.cyr`. The context goes in the operand slot, quoted exactly as rule 4 quotes an operand; the message is a fixed phrase at the call site — ASCII, lowercase, no period, GNU's wording where GNU has one:

   ```
   kriya ls: abc: ignoring invalid width in environment variable COLUMNS
   kriya ls: x: ignoring invalid tab size in environment variable TABSIZE
   kriya ls: zz: unrecognized prefix in environment variable LS_COLORS
   kriya ls: LS_COLORS: unparsable value, colour disabled
   kriya stat: %5: invalid directive
   ```

   ⚠ **This deliberately reorders GNU**, which puts the value LAST — `ls: ignoring invalid width in environment variable COLUMNS: 'abc'`. The value is the thing a reader acts on, and a second shape with the fields swapped is exactly what rule 3's single frame exists to prevent. The words match GNU's so a human searching for the message finds it.

   ⛔ **The context is quoted for the same reason the operand is.** It is usually a value the user put in the environment, which is precisely the text that can hold a newline: `COLUMNS=$'a\nb'` is `kriya ls: 'a'$'\n''b': ignoring invalid width …` — one line.

   A note does not decide the exit status; its caller does. `ls`'s warnings leave it alone, as GNU's do, while `stat`'s invalid directive is fatal and exits 1, as GNU's is.

## Where this binds

- `src/lib/errmsg.cyr` — the table, plus `errmsg_is_known(errno)` for the "named vs `errno N`" pick.
- Utilities call `errmsg_report`, `report_note` or `report_usage` (`src/lib/report.cyr`), which write the prefix. ⚠ About thirty messages made of several parts, or with nothing to name, write it themselves, in the same shape.

## Out of scope

- Translating signal numbers to messages — that's `signal_for(signo)` and lives in a sibling note when M2 lands. Different surface, different table.
- Multi-line error explanations (e.g. "this happened because…"). kriya errors are single-line. Long explanations belong in `--help` output or man pages.
- Coloured stderr. Errors go to stderr unstyled. ANSI is reserved for stdout payloads on a tty (M3 `ls`).
