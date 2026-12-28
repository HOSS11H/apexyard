---
id: AgDR-9003
timestamp: 2026-12-25T20:30:00Z
agent: platform-engineer
model: claude-opus-5-5
trigger: user-prompt
status: executed
category: patterns
---

# Cut the per-piece and per-target cost of the Bash gates for long commands

> In the context of KAN-266, facing long Bash commands that reach the 600 s hook limit on Git for Windows, I decided to batch the write detector's per-piece greps and cache its scrubbed command, to cache the per-target path lookups of the gates and run their helpers without subshells, and to batch the tracker gate's per-segment grep, each with the same programs and patterns as before and a fallback to the old code, to achieve under 60 s for all Bash gates on every command of the long-command set, accepting second code paths in the shared libraries that tests compare with the base.

## Context

- On 2026-12-21, 348 Bash calls were cancelled at the 600 s hook limit. 193 of the 346 distinct cancelled commands had 20 or more top-level pieces (split at `&&`, `||`, `;`, `|` and newlines). 118 were heredocs.
- A process start, or a bash subshell, costs about 0.06 s on this PC when it is idle. Under load it costs 0.2 to 0.95 s (AgDR-9002).
- The profile found three costs:
  - Per piece, in `_lib-detect-bash-write.sh`. `bash_extract_write_targets` ran about 25 programs per piece (an `echo | grep` for each matcher, then `sed`). On a 36-piece one-liner with one target (`/dev/null`), extraction took 105 s. The three write gates (`require-migration-ticket.sh`, `require-active-ticket.sh`, `warn-review-marker-write.sh`) took 85, 105 and 98 s.
  - Per write target, in the gates. The detector reports a `>` inside heredoc code as a target, so one command can name 73 targets (fixture 03). Each target cost about 35 forks in `require-active-ticket.sh`, 17 in `require-migration-ticket.sh` and 6 in `warn-review-marker-write.sh`. Most of them repeat the same lookups. The workspace dir is found again for each target, because the library is sourced again and that clears its cache. The ops root, the git top level and the physical form of the same directory repeat too. Each path resolution adds four nested `$(...)`.
  - Per segment, in `block-ambient-tracker-repo.sh`. A command that names `gh pr` or `gh issue` is split at `;|&()` and newlines, and every segment ran `sed` and two greps. Fixture 04 has hundreds of heredoc lines, and this gate took 105 s on it.
- The hooks are the security trust chain. No verdict may change (no block to allow, no allow to block). The hook timeout, removing a gate, and the fail-closed timeouts of KAN-212 are out of scope.
- This record uses the fork-local number 9003 (see AgDR-9001).

## Options Considered

| Option | Pros | Cons |
|--------|------|------|
| (a) Raise the hook timeout | One line. | Out of scope. The call still waits minutes, and work goes on after a cancel. |
| (b) Rewrite the matchers and lookups in pure bash (`[[ =~ ]]`, own path logic) | Fewest processes. | Bash ERE and GNU `grep -E` differ (locale, `\b`, back-references, bracket classes). New path logic would need its own proof for symlinks, worktrees and drive letters. |
| (c) Keep the programs and patterns. Batch where a program reads lines on its own, cache lookups whose inputs do not change, and run helpers in the calling shell | The same programs see the same input, so the proof is about which input each one sees. Cost per command, not per piece or target. | Second code paths. Each needs exact preconditions and a fallback. |

## Decision

Chosen: **(c)**. It keeps every pattern and the program that runs it.

The rules for every change:

- **Literal guards.** A guard returns "no match" only when the text that the grep reads lacks every literal that a match needs. The guards are `_bdw_lits_absent`, `_rmw_may_hold`, and the `$` check in `require-active-ticket.sh`. A guard is off when `xpg_echo` is on, because `echo` can then make bytes that are not in the text. A case-insensitive grep gets a guard only on a byte that no case folding produces (`$`).
- **Batching.** `grep` reads each line on its own. So one `grep` over all pieces or segments, joined by newlines, gives the same per-line answer as one `grep` per line. That holds only when each line holds the bytes that the old grep read. Two things can change those bytes:
  - **Invalid text.** GNU grep before 3.5 can treat a whole buffer as binary when one line holds bytes that are not valid UTF-8. The detector therefore batches only ASCII text, or text that `iconv` accepts as UTF-8, in the C or a UTF-8 locale (`_bdw_batch_ok`). musl's `iconv` (the Alpine bash 3.2 image) exits 0 on the byte 0xFF, so its answer proves nothing (Local CI r2 of PR #10). The library therefore probes `iconv` once per shell with 0xFF, after `iconv` first accepts a text. It trusts `iconv` only when it rejects that byte. Otherwise non-ASCII text takes the old per-piece path, as with no `iconv`. Each entry point keeps that answer in `_BDW_VALID` for its nested calls. The library sets `_BDW_VALID` to empty when it loads, so an exported value cannot turn the batches on. The tracker gate's grep runs with `LC_ALL=C`, where every byte is valid, and a bash string holds no NUL.
  - **A carriage return (CR) before a newline.** Git for Windows grep drops the CRs that come just before a newline. It keeps a CR anywhere else, also a CR at the end of input with no newline. Its `sed` drops one such CR. With the winget `jq.exe`, each line of a multi-line command except the last ends in a CR. So a batch may add a newline only where the old code also gave its program one, or where `grep -U` keeps the CR before it.
  - The detector's old code gave each piece to grep through `echo` or `printf '%s\n'`. So the old grep and the batched grep drop the same CRs. The last byte of every redirect match is not white space, so no match ends in a CR. The batched `sed` and `$(...)` therefore meet no CR before a newline.
  - The tracker gate's old code gave each segment to grep with `printf '%s'`, with no newline. Its grep saw a final CR as the white space at the end of `TRACKER_PATTERN`. The batched grep runs with `-U` ("do not strip CR characters at EOL"), so it reads the same bytes. A grep that rejects `-U` exits 2, and the old loop runs. The batched grep's stderr goes to `/dev/null`, so that fallback prints nothing, as the base printed nothing. The first version of this change lacked `-U`. It allowed a continued `gh pr` that the base blocked (reviews of PR #10).
  - The tracker gate checks each hit of the batch again with the old per-segment check. So an extra hit cannot block, and only a lost hit can change a verdict.
  - The write gates batch nothing. Their changes are guards, caches and strings that bash builds.
- **Caching.** `_path_memo` (`_lib-path-resolve.sh`) stores the output and exit status of one lookup per key. The cached lookups are `cd D && pwd -P`, `pwd -P`, and the git top level, git dir, common dir and branch of a directory. The ops root of a repo root and the workspace dir are cached too. Under bash, `dirname` and `basename` of a path that the KAN-178 builtins leave to the real command are cached too, because they read only their argument. An argument that starts with `-` is not cached, because then they print an error on each call. The key holds every input the lookup reads: its arguments, and `$PWD` for a lookup that reads the file system. The directories and repositories it reads do not change while a hook runs, and the hooks write none of them. A subshell inherits the table, so nested `$(...)` calls reuse what the calling shell found. The tables are indexed arrays, because bash 3.2 has no associative arrays.
- **The scrubbed command.** A write gate calls four detector functions on the same command, and each one ran the two scrub awks again. `_bdw_scrub_to` keeps the last syntax and operators form of a command. Its key holds the full command text, whether the scrub function is defined, and the locale, `POSIXLY_CORRECT` and `PATH` that awk sees. It never keeps an empty value, because the scrub of non-empty text is never empty.
- **In-shell forms.** Each new `_to` function runs the steps of its printing form. It sets a variable to what the printing form prints. The `_to` functions are `_resolve_real_path_to`, `_ticket_path_canonicalize_to`, `ticket_path_own_toplevel_to`, `active_ticket_marker_for_path_to` and their helpers. A caller that read the printing form through `$(...)` lost trailing newlines (and, on Git for Windows, a carriage return before them). `_path_cs_to` gives the same value: only a value that ends in a newline changes, and then it runs the real `$(...)`. The awk dot-collapse in `_at_resolve_path` runs in bash only for a path of printable ASCII bytes. Any other path runs the awk, in the caller's locale.
- **Temp-file reads.** `grep -q` is not used in a pipe (SIGPIPE under `pipefail`). Bash 3.2 writes a here-string or heredoc to a temp file, and a failed write would read as "no match". One new path reads a heredoc: `_bdw_targets_all_segments` reads the pieces as the old loop does. If the write fails, it reads no piece and returns 1. The old loop then runs and reads the same heredoc, as on the base. No other new path reads a here-string or heredoc.
- **Fallbacks.** When a batched program fails (status above 1), or a count does not add up, the code runs the old loop. When a library that a `_to` form needs is missing, the caller runs the printing form.
- **Order.** The order of targets and the dedupe (`awk '!seen[$0]++'`, first wins) stay the same. The single-target matcher of a piece runs only when the piece's first redirect gave no target, because only then can it add a new line. The tracker gate checks the matching segments in their order and stops at the first one with no `--repo`.

## Consequences

- Per target, all three write gates now start no process and no subshell for a plain path. A command with 1 and with 10 relative targets gives the same fork count.
- The two counted long commands start 116 and 155 programs in the dispatcher. The base started 1925 and 3463 (`test_kan266_process_count.sh`). Timings per command are in the PR body.
- `_resolve_real_path` runs `_resolve_real_path_to` under bash. Other shells keep the old steps: zsh sources `_lib-path-resolve.sh` through `_lib-git-hooks-path.sh`.
- One fail-closed path is new: if a `grep -n` output line in the tracker gate has no line number, the gate treats the command as unqualified. grep always prints the number, so no verdict changes.
- Tests compare with the base commit `1a2f60a9`, extracted with `git archive`:
  - `test_kan266_equivalence_shard_{1..16}.sh`: the detector functions and the dispatcher. The inputs are the long set and edge cases that reach each fallback. Three edge cases came from the reviews of PR #10: a `tee` with two operands, CRs at line ends, and a continued `gh pr`. The dispatcher runs with no ticket marker and with one. Each case is three units: the detector, and the two dispatcher runs. The 16 shards share out the units. Under bash 3.2, each file then takes under half of the runner's 120 s cap.
  - `test_kan266_path_helpers_equivalence.sh`: the path helpers, printing and `_to` forms, cached and uncached, on 43 paths from 3 working directories.
  - On Windows the tests stop at a time budget, and the long commands run only with `KAN266_LONG_ON_HOST=1`, because the base code takes minutes per command. On the Linux runs every case runs.
- Three tests check fixed verdicts:
  - `test_kan266_tracker_cr_segments.sh` runs the continued tracker forms, with `pr` and `issue` and with `--repo` and `-R`, and CRs with and without a space before them. It fails on `67f32c36` on Git for Windows. On Linux, jq writes LF and grep keeps a CR. There it checks that the gate blocks the forms with a CR in the JSON, as the base does.
  - `test_kan266_bdw_valid_env.sh` checks that an exported `_BDW_VALID=1` is cleared when the library loads and changes no detector answer.
  - `test_kan266_iconv_fail_safe.sh` puts a stub `iconv` that exits 0 for any input first on PATH, in place of musl's. Invalid text is then not taken as valid, and the detector answers equal the answers with no `iconv`. With the host's own `iconv`, it checks that valid non-ASCII text keeps the fast path when that `iconv` rejects 0xFF, and that one shell probes once. It fails on `dfa0c049`.
- The KAN-178 equivalence tests still compare against `e5e9fef2` and pass. `test_kan178_prefilter_drift.sh` pins five changed files: `_lib-detect-bash-write.sh` and four gates. No matcher word, union part or `gate_may_act` literal changed. Every change only skips work or reuses a value, so no gate can now act on a command that lacks its literals.
- The fixtures keep LF line endings on every checkout (`.gitattributes` in their directory). The CRLF that a trace shows inside a payload value comes from the winget `jq.exe`, as AgDR-9002 records. The old code and the new code get the same CRs. The batching rule above keeps the bytes that grep reads the same.
- Child processes on a cancel. On Windows, Claude Code ends a hook by ending its top process. Git's `bin/bash.exe` is a launcher for `usr/bin/bash.exe`, so the shells below it go on. Two tests ended the launcher:
  - `taskkill /F` (TerminateProcess) on the top `bash.exe` of a running gate. No TERM, HUP or INT arrived, and no trap ran. `kill -0 $PPID` still succeeded, and `/proc/$$/ppid` did not change. The gate ran to its end, and its EXIT trap ran then.
  - A node harness that started the launcher with piped stdout and stderr, then killed it. While the harness kept reading, every write to stdout and stderr succeeded. When it closed its read ends, each write got SIGPIPE and failed. So a gate that writes would end at its next write. The gates write only at their end. Whether Claude Code closes the pipes on a cancel was not tested.
  - In the same harness, the launcher's Windows process ID left `tasklist` within a second of the kill. A gate can find that ID with one PowerShell call, because `ps -W` shows no Windows parent. Each poll then starts a process.
- So no signal arrives, and the parent ID does not change. A gate could see a cancel only by polling the launcher's ID, at one process start per poll. No change was made for this. The bound on leftover work is now the gate's own run time, which this change cuts. The QA step in the PR body checks for leftover processes.
- The KAN-212 sync must carry these changes onto upstream's rewritten files, and redo the pin review for each pinned file.
- Not in this change, because each fix would change a base verdict:
  - KAN-382: on Git for Windows the base also allows the continued tracker form when the command holds no other tracker text. The whole-command grep drops the CR too.
  - For KAN-213: the base misses upper-case `CP`, `TEE` and `SED`, and the spellings `'t'ee`, `\tee` and `$'\x74ee'` (review of PR #10).

## Artifacts

- Jira KAN-266, branch `perf/KAN-266-long-command-gates`.
- PR: https://github.com/HOSS11H/apexyard/pull/10
- Long-command set: `.claude/hooks/tests/fixtures/kan266-long-commands/`.
- Follow-up: Jira KAN-382.
