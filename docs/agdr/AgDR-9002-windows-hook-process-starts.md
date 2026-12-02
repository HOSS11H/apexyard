---
id: AgDR-9002
timestamp: 2026-11-27T19:30:00Z
agent: platform-engineer
model: claude-opus-5-5
trigger: user-prompt
status: executed
category: patterns
---

# Cut process starts in the always-run hooks on Windows

> In the context of KAN-178, facing Bash calls that spend 170 to 220 s in hooks on Git for Windows, I decided to remove process starts from the always-run hook paths with pre-checks and shell builtins, each proven against the KAN-178 base by a differential test, to achieve hook times inside the ticket's limits, accepting more code in the shared libraries and a later port onto upstream's files.

## Context

- On Git for Windows each process start costs about 0.4 s, and 0.7 s with an exec under load. Defender is on.
- The phase 1 profile counted about 700 process starts in the Bash dispatcher for a plain `git status`. The largest parts were the write detector (run by three gates), the merge parser, and config-root lookups.
- An Edit of a code file spent about 86 s in hooks. A drive-letter path was treated as relative, which added dirname and basename climbs.
- The hooks are the security trust chain. A speed fix must not change any verdict, except the two that the operator approved: L8b and the migration-gate mapping (below).
- The operator chose plan (c) on KAN-178 (comment 13147). The upstream sync is KAN-212. The PowerShell tool gap is KAN-216. Quote-split merge and write gaps are KAN-213. Review-marker pruning is KAN-214. The Defender exclusion review is KAN-215.
- This record uses the fork-local number 9002 (see AgDR-9001).

## Options Considered

| Option | Pros | Cons |
|--------|------|------|
| (a) Sync upstream first, then fix what is left | One code base to change. | Upstream's hook-cost commits save little on this path. The sync is large, and the hooks stay slow until it lands. |
| (b) Bring in only upstream's hook-cost commits | Small. #1615 removes repeated config-root lookups. | Saves about 15 to 30 s of the 170 to 220 s. Other commits touch large files and leave fork-only copies. |
| (c) Local fixes first, sync later | Targets the measured costs. Each fix is small and mostly in shared libraries. | The later sync must port the fixes onto upstream's larger files. |

## Decision

Chosen: **(c) local fixes first, with #1615 ported by hand**. There are two reasons. Only the local fixes reach the measured costs. A differential test can prove that each fix keeps its verdicts.

The rules for every fix:

- A pre-check returns "cannot act" only when a literal that every matching path needs is absent from the raw command. The scans see the raw text or a view that only blanks bytes. So a literal missing from the raw text is missing from every view. A backslash disables a word rule, because a scrub can blank an escaped byte.
- A builtin replaces a process only where it gives the same value. Where that is not certain, the code runs the old command. The uncertain cases are:
  - a carriage return before a removed newline
  - a NUL byte
  - a payload longer than one read chunk
  - echo with `xpg_echo` on
- Each fix has a test that compares its answers with the files at the KAN-178 base commit (`e5e9fef2`), extracted with `git archive`. Mutation checks remove each pre-check literal in turn and expect an answer to change.

## Consequences

- New libraries: `_lib-gate-prefilter.sh` (pre-checks) and `_lib-hook-input.sh` (stdin and JSON fields). A hook that cannot read them behaves as before.
- The Git for Windows build of bash also removes a carriage return before a removed newline in `$(...)`. `_lib-hook-input.sh` gives the value that the running bash gives, so the helpers match the old commands on Linux, macOS and Windows.
- One known text difference stays: when a payload holds a NUL byte, bash's warning names a line in `_lib-hook-input.sh` instead of the hook's line. A Claude Code payload is JSON and holds no raw NUL.
- The dispatcher skips an always-run gate only when `gate_may_act` shows it would exit 0 with no output (L6). The ticket-create gate always runs, because its patterns come from config. The reviewer gate is skipped only when no review lock is armed.
- `dirname`, `basename` and ASCII case folding run as parameter expansion only for input whose answer does not depend on the platform (L8c, L9). Anything else, and any locale outside C, POSIX and English, runs the old command. A Turkic locale folds `I` differently.
- Self-location without a subshell (L5b) applies only to a plain absolute path to a searchable directory, outside physical mode (`set -P`).
- L8b changes verdicts on purpose. Drive-letter paths (`C:\...`, `C:/...`) map to `/c/...` with the transform that `_portfolio_canonicalize` uses (#1018), so the `.md`, `docs/` and `.claude/` exemptions apply on Windows as on Linux. A code path outside the exemptions and a symlink into the repo (#883) stay gated. L8b is its own commit with its own tests, and Hakim reviews it separately.
- A drive-letter path that Windows can read as another path is not mapped, so it keeps its base verdict (see the rule below). A `..` escape is one such path. It stays gated when the hook runs inside a repo. From a working directory outside every repo, the base allows it, and so does this change (Rex, review round 3, cases A and B). KAN-213 tracks that gap.
- L8b differs from upstream #1740 in two places. The KAN-212 port must keep both:
  1. The missing-drive-root rule applies only to a path that came in with a drive letter (`require-active-ticket.sh:687-694`). Under that rule, a mapped path whose drive root does not exist cannot get the out-of-repository exemption. Upstream applies the rule to every `/x/...` path, which would also change verdicts for POSIX paths.
  2. For a drive-letter target, `require-active-ticket.sh:442-444` rewrites `REPO_ROOT` from git's `C:/...` form to `/c/...`. Upstream #1740 does not rewrite `REPO_ROOT`. The rewrite lets the marker lookups use the spelling of the target. No exemption depends on the spelling of `REPO_ROOT`, because the ops and workspace bounds go through `pwd -P`.
- L8b maps a Bash drive-letter target only when Bash writes it as typed (`_bash_drive_word_is_plain` in `_lib-path-resolve.sh`). The operator chose this rule on KAN-178 in review rounds 1 and 2 (comment 13151).
  - Bash removes quotes, and expands variables, command substitutions, globs and braces, before it opens the file. The target extractor returns the word as typed.
  - So `C:/Use\rs/...`, `C:/Use""rs/...` and `C:/Users/$USERNAME/...` all write `C:/Users/...`. The mapping would judge a path in no repository instead.
  - A word maps only when each byte is a letter, a digit, one of `. _ / : @ % + = , ~ -`, or a byte of 0x80 or above. No quote may sit next to the word in the command, because the extractor drops one quote at each end and stops at a space.
  - Any other Bash target keeps its base verdict, in the path exemptions too (`TICKET_PATH_MAP_DRIVE=0`). Both gates apply the rule. Edit and Write paths keep the mapping.
  - The tests compare the target that the gate prints with the base. The unfixed code prints the `/c/...` form, so a revert fails on Linux and macOS too.
- L8b does not map a drive-letter path that native Windows can read as another path, for any tool, in either gate (`_drive_path_is_ambiguous` in `_lib-path-resolve.sh`). The operator decided this for `..` after review round 2: keep the old verdict, and track the rest under KAN-213. Hakim's review round 3 (R3-A1) found two more such spellings, and the same rule now covers them.
  - A `..` segment. On Windows `C:/missing/../x` reaches `x`. Its `/c/...` form hides `x` behind a missing directory.
  - A segment that ends in a dot and is not `.` itself. Windows drops the dot, so `<repo>./src/app.ts` writes `<repo>/src/app.ts`. Git Bash finds no `<repo>.` directory. A native program such as curl writes through this spelling.
  - A colon after the drive colon. That is NTFS stream syntax: `<repo>::$INDEX_ALLOCATION/src/app.ts` also names `<repo>/src/app.ts`.
  - When such a segment names the repo or a directory above it, the mapped path's nearest existing ancestor lies outside every repo. So the mapped path got a weaker verdict than the base.
  - The separator is `/` or `\`. A `.` segment and names such as `a.b`, `a..b` and `.github` still map.
  - Such a path keeps its base verdict, in the path exemptions too. The POSIX spellings (`/c/missing/../x`, `/c/<repo>./...`) have the same gap at the base. KAN-213 tracks them.
- The migration gate is the second approved verdict change (comment 13150). `require-migration-ticket.sh` maps a drive-letter Edit or Write path, and each plain Bash target, with the L8b transform before its path checks. When it maps a target, it also maps `REPO_ROOT`, as the ticket gate does. Before this change, an Edit of a `C:\...` migration path with no migration ticket was allowed. It now blocks, unless Windows can read the path as another path (the rule above). The `C:/...` form was already blocked at the base.
- Git for Windows rewrites a `/tmp/...` argument to a native program such as `jq.exe` into `C:/...`. Tests that build payloads with `jq --arg` set `MSYS_NO_PATHCONV=1`, so they test the POSIX paths they name.
- The `jq.exe` from winget writes CRLF line endings, also inside multi-line values. The merge gates then do not find the end of a heredoc and block a heredoc command on Windows. That false block predates KAN-178 and is not fixed here.
- The equivalence tests have three run modes (operator decision on KAN-178: all cases on Linux, a sample on macOS):
  - On the Linux legs (`CI` or `GITHUB_ACTIONS` set, not macOS), every case runs, with no time budget. A part that ran fewer cases than its total fails.
  - On macOS, bash's `OSTYPE` starts with `darwin`. There each part runs a fixed sample: its first 4 cases and every 8th case. The gate-skip shards take every 16th case. A part that ran fewer cases than its sample fails. This keeps the macOS leg inside its 30-minute job limit. No workflow file changes.
  - A local run on Windows stops each part at a time budget, after at least one case. The budget keeps each test near the 120 s cap of `bin/run-hook-tests.sh`.
  - Every test prints how many cases ran. A comparison that compared no case fails in every mode.
- The gate-skip test takes about 145 s on Linux, over the 120 s cap per file. It runs as four shard files over one shared body (`_kan178-gate-skip.sh`). The shards together compare the same 138 commands as the single file did.
- `gate_may_act` and the write pre-checks copy literals from other files. Each gate with a literal list repeats it on a `gate_may_act literals:` line beside its first test. `test_kan178_prefilter_drift.sh` fails when such a line and `gate_may_act` differ. It also fails when a matcher in `bash_command_appears_to_write` has no case that the pre-checks let through.
- The drift test also pins the exact text of every gate in the `gate_may_act` case list, of `_lib-detect-bash-write.sh` and of `_lib-command-scrub.sh` (Rex, review round 2). It also pins `_lib-gate-prefilter.sh` and `dispatch-bash.sh` (Hakim, review round 3). Any edit to one of these files fails the test. A maintainer then reviews the pre-check lists and updates the pin, which is the git blob id of the file. The KAN-212 port will change some of these files, so it must do this review for each one.
  - A pin makes a silent gate skip visible in review. It does not make one impossible. The test prints the new pin, so a maintainer can paste it without the review. The reviewer of that change must check the pre-check lists before the pin update is accepted.
- Report the fixes upstream after the sync (KAN-212), as the ticket's acceptance criteria ask.

## Artifacts

- Jira KAN-178, branch `perf/KAN-178-windows-hook-speed`.
