#!/bin/bash
# _lib-detect-bash-write.sh — detect whether a Bash command writes to a file.

# KAN-178 L5b: for a plain absolute path, ${BASH_SOURCE[0]%/*} is the
# directory that `cd "$(dirname ...)" && pwd` prints, so no subshell or
# dirname runs. Any other path, and physical mode (set -P), takes the old
# command.
_bdw_src="${BASH_SOURCE[0]}"
case "$_bdw_src" in
  */|*//*|*/./*|*/../*|*/.|*/..|*$'\n'*) _bdw_lib_dir="" ;;
  /*/*) _bdw_lib_dir=${_bdw_src%/*} ;;
  *) _bdw_lib_dir="" ;;
esac
case "$-" in *P*) _bdw_lib_dir="" ;; esac
if [ -z "$_bdw_lib_dir" ] || [ ! -d "$_bdw_lib_dir" ] || [ ! -x "$_bdw_lib_dir" ]; then
  _bdw_lib_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi
unset _bdw_src
if [ -r "$_bdw_lib_dir/_lib-command-scrub.sh" ]; then
  # shellcheck source=/dev/null
  . "$_bdw_lib_dir/_lib-command-scrub.sh"
fi
# KAN-178 L1: the literal pre-check. Without this file the detector runs
# every matcher, as before.
if [ -r "$_bdw_lib_dir/_lib-gate-prefilter.sh" ]; then
  # shellcheck source=/dev/null
  . "$_bdw_lib_dir/_lib-gate-prefilter.sh"
fi
unset _bdw_lib_dir

# --- KAN-266: work per command, not per piece --------------------------------
# A long command splits into hundreds of pieces (segments), and the per-piece
# greps and seds cost about half a second each on Git for Windows. The
# helpers below let a function skip a grep that cannot match, and run one
# grep or sed over all pieces at once. Each one keeps the old answer:
#
#   - A literal guard skips a grep only when a literal that every match of
#     that grep needs is not a substring of the text. echo with xpg_echo on
#     can turn escapes into new bytes, so no guard skips anything then.
#   - The guards and the batched passes run only on text that is pure ASCII
#     or valid UTF-8 (_bdw_batch_ok). On such text grep reads each line on
#     its own, so one grep over all pieces gives each piece's matches. An
#     older GNU grep can treat a whole buffer as binary when one line holds
#     an invalid byte. Text like that takes the old per-piece path.
#   - A batched pass that fails returns 1 with no output, and the caller then
#     runs the old per-piece code.
#
# _BDW_VALID is a dynamic-scope local that a public entry point sets once
# for its raw command. A piece or a view of that command (the views only
# blank or mask bytes, and never split a UTF-8 sequence) is valid when the
# command is. Without it the helpers skip nothing.

# The bytes 0x80 to 0xFF, listed one by one, so no range depends on the
# locale's collation.
_bdw_hi_bytes=""
_bdw_i=128
while [ "$_bdw_i" -lt 256 ]; do
  printf -v _bdw_o '%o' "$_bdw_i"
  # shellcheck disable=SC2059  # the format is the octal escape itself
  printf -v _bdw_c "\\$_bdw_o"
  _bdw_hi_bytes="$_bdw_hi_bytes$_bdw_c"
  _bdw_i=$((_bdw_i + 1))
done
unset _bdw_i _bdw_o _bdw_c

# _bdw_text_is_ascii TEXT: 0 when TEXT holds no byte of 0x80 or above.
_bdw_text_is_ascii() {
  local LC_ALL=C
  case "$1" in
    *["$_bdw_hi_bytes"]*) return 1 ;;
  esac
  return 0
}

# _bdw_locale_is_c_or_utf8: 0 when LC_ALL, LC_CTYPE and LANG are each unset,
# C, POSIX, or a UTF-8 locale, so grep reads text in C or UTF-8.
_bdw_locale_is_c_or_utf8() {
  local v
  for v in "${LC_ALL:-}" "${LC_CTYPE:-}" "${LANG:-}"; do
    case "$v" in
      ''|C|POSIX|*.[Uu][Tt][Ff]-8|*.[Uu][Tt][Ff]8|*.[Uu][Tt][Ff]-8@*|*.[Uu][Tt][Ff]8@*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# _bdw_iconv_rejects_bad: 0 when iconv rejects the byte 0xFF, which is never
# valid UTF-8. musl's iconv (Alpine) exits 0 on it (Local CI r2 of PR #10).
# An iconv like that proves nothing, so non-ASCII text then takes the
# per-piece path, as it does with no iconv. The probe runs once per shell,
# and only after iconv has accepted a text. The answer starts unknown when
# the library loads, so the environment cannot set it.
_BDW_ICONV_TRUST=""
_bdw_iconv_rejects_bad() {
  if [ -z "$_BDW_ICONV_TRUST" ]; then
    if printf '\377' | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
      _BDW_ICONV_TRUST=0
    else
      _BDW_ICONV_TRUST=1
    fi
  fi
  [ "$_BDW_ICONV_TRUST" = 1 ]
}

# _bdw_batch_ok TEXT: 0 when the guards and batched passes may run on TEXT.
# Non-ASCII text needs one iconv check, and the first accepted text one
# probe (_bdw_iconv_rejects_bad). The last answer is cached.
_BDW_OK_KEY=""
_BDW_OK_RC=1
_BDW_OK_SET=0
_bdw_batch_ok() {
  shopt -q xpg_echo && return 1
  [ ${#_bdw_hi_bytes} -eq 128 ] || return 1
  _bdw_text_is_ascii "$1" && return 0
  if [ "$_BDW_OK_SET" = 1 ] && [ "$_BDW_OK_KEY" = "$1" ]; then
    return "$_BDW_OK_RC"
  fi
  local rc=1
  if [ "$_BDW_ICONV_TRUST" != 0 ] && _bdw_locale_is_c_or_utf8 \
     && command -v iconv >/dev/null 2>&1 \
     && printf '%s' "$1" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 \
     && _bdw_iconv_rejects_bad; then
    rc=0
  fi
  _BDW_OK_KEY=$1
  _BDW_OK_RC=$rc
  _BDW_OK_SET=1
  return "$rc"
}

# _BDW_VALID starts empty when the library loads, as the caches above do.
# An entry point copies it into its own local, so a value from the
# environment would otherwise turn on the guards and batches for text that
# was never checked (review of PR #10).
_BDW_VALID=""

# _bdw_valid_for TEXT: set _BDW_VALID (a local of the caller) for TEXT,
# unless a caller further up already set it.
# Usage: local _BDW_VALID="${_BDW_VALID:-}"; _bdw_valid_for "$raw"
_bdw_valid_for() {
  [ -n "${_BDW_VALID:-}" ] && return 0
  if _bdw_batch_ok "$1"; then _BDW_VALID=1; else _BDW_VALID=0; fi
}

# _bdw_lits_absent TEXT LIT...: 0 when a grep that needs one of the LITs
# may be skipped: the text is valid (_BDW_VALID=1), xpg_echo is off, and no
# LIT is a substring of TEXT.
_bdw_lits_absent() {
  [ "${_BDW_VALID:-0}" = 1 ] || return 1
  shopt -q xpg_echo && return 1
  local t="$1" l
  shift
  for l in "$@"; do
    case "$t" in
      *"$l"*) return 1 ;;
    esac
  done
  return 0
}

_bdw_syntax() {
  if declare -F scrub_bash_command >/dev/null 2>&1; then
    scrub_bash_command "$1"
  else
    printf '%s' "$1"
  fi
}

_bdw_operators() {
  if declare -F mask_bash_command_operators >/dev/null 2>&1; then
    mask_bash_command_operators "$1"
  else
    printf '%s' "$1"
  fi
}

# KAN-266: a gate calls four of the public functions below on the same
# command, and each one scrubbed it again, so a long command ran the two
# scrub awks about ten times per gate. _bdw_scrub_to VAR MODE RAW gives VAR
# the value that VAR=$(_bdw_MODE "$RAW") gives (MODE is syntax or
# operators), and keeps the last value of each mode. The scrub reads RAW,
# the scrub function (or none) and awk, so the key holds RAW, whether the
# scrub function is defined, and the locale, POSIXLY_CORRECT and PATH that
# awk sees. An empty value is never kept: the scrub of non-empty text is
# never empty, so an empty value means that the subshell failed, and the
# next call runs it again, as before. A subshell inherits the kept values.
_BDW_SCRUB_SYNTAX_KEY=""
_BDW_SCRUB_SYNTAX_VAL=""
_BDW_SCRUB_OPERATORS_KEY=""
_BDW_SCRUB_OPERATORS_VAL=""
_bdw_scrub_to() {
  local __bsc_var="$1" __bsc_mode="$2" __bsc_raw="$3" __bsc_key __bsc_val __bsc_rc=0 __bsc_def=0
  case "$__bsc_mode" in
    syntax) declare -F scrub_bash_command >/dev/null 2>&1 && __bsc_def=1 ;;
    *) declare -F mask_bash_command_operators >/dev/null 2>&1 && __bsc_def=1 ;;
  esac
  __bsc_key="$__bsc_def|${LC_ALL-}|${LC_CTYPE-}|${LC_COLLATE-}|${LANG-}|${POSIXLY_CORRECT-}|${PATH-}|$__bsc_raw"
  if [ "$__bsc_mode" = syntax ]; then
    if [ -n "${_BDW_SCRUB_SYNTAX_VAL:-}" ] && [ "${_BDW_SCRUB_SYNTAX_KEY:-}" = "$__bsc_key" ]; then
      printf -v "$__bsc_var" '%s' "$_BDW_SCRUB_SYNTAX_VAL"
      return 0
    fi
    __bsc_val=$(_bdw_syntax "$__bsc_raw") || __bsc_rc=$?
    if [ -n "$__bsc_val" ]; then
      _BDW_SCRUB_SYNTAX_KEY=$__bsc_key
      _BDW_SCRUB_SYNTAX_VAL=$__bsc_val
    fi
  else
    if [ -n "${_BDW_SCRUB_OPERATORS_VAL:-}" ] && [ "${_BDW_SCRUB_OPERATORS_KEY:-}" = "$__bsc_key" ]; then
      printf -v "$__bsc_var" '%s' "$_BDW_SCRUB_OPERATORS_VAL"
      return 0
    fi
    __bsc_val=$(_bdw_operators "$__bsc_raw") || __bsc_rc=$?
    if [ -n "$__bsc_val" ]; then
      _BDW_SCRUB_OPERATORS_KEY=$__bsc_key
      _BDW_SCRUB_OPERATORS_VAL=$__bsc_val
    fi
  fi
  printf -v "$__bsc_var" '%s' "$__bsc_val"
  return "$__bsc_rc"
}
#
# Closes the bypass surface where Bash file-writes routed around hooks
# scoped to Edit|Write|MultiEdit only. See me2resh/apexyard#151.
#
# Design choice: false-negatives PREFERRED over false-positives.
# Blocking a legitimate read-only command on a fresh-adopter test is
# worse than missing one obscure write pattern. We catch the common
# cases (~95%) and treat the long tail as a known-limitation that
# extends as new patterns are discovered.
#
# AgDR-0011 frames the matcher table as a LIVING LIST — extended on
# observation. me2resh/apexyard#153 extended the first-version coverage
# (#152) with file-moving builtins, archive/network writes, additional
# interpreters, and python-helper / heredoc shapes.
#
# Usage:
#   source "$(git rev-parse --show-toplevel)/.claude/hooks/_lib-detect-bash-write.sh"
#   if bash_command_appears_to_write "$COMMAND"; then
#     targets=$(bash_extract_write_targets "$COMMAND")
#     # ... apply gate to EVERY line of $targets — see #886. Judging only
#     # the first target lets a command that ALSO writes an out-of-repo
#     # path first (`echo x > /tmp/a; echo y > src/app.ts`) slip its
#     # second, in-repo target past a gate that only looked at target #1.
#   fi
#
# Exposed functions:
#   bash_command_appears_to_write COMMAND
#       returns 0 if the command appears to write to a file, 1 otherwise
#
#   bash_extract_write_target COMMAND
#       echoes the FIRST target path if extractable, empty string
#       otherwise. Best-effort — only handles the simple cases (echo >
#       file, tee file, sed -i ... file, cp src dst, curl -o file).
#       Embedded interpreters (python -c, node -e, ruby -e, perl -e,
#       php -r, go run, deno, bun) return empty.
#
#       Kept for backward compatibility with existing single-target
#       call sites and tests. New gate consumers should prefer
#       bash_extract_write_targets (plural, below) — a command can name
#       more than one write target, and judging only the first is a
#       gate-bypass surface (#886).
#
#   bash_extract_write_targets COMMAND
#       echoes EVERY extractable write target, one per line, deduplicated.
#       Splits the command on top-level separators (&&, ||, ;, |) so each
#       chained command is considered independently, and within a segment
#       captures every redirection (`cmd > a; cmd2 > b` inside one
#       segment, e.g. from a heredoc) and every tee operand (`tee a b c`
#       names three targets). Same misses as bash_extract_write_target —
#       an unparseable segment contributes nothing, never a fabricated
#       target.

# ------------------------------------------------------------------------------
# Public: bash_command_appears_to_write COMMAND
#
# Detects (matcher families):
#
#   Redirection / pipes-to-disk
#     - cmd > file, cmd >> file, cmd 2> file
#     - cmd &> file, cmd >| file (force-clobber), cmd <> file (read-write
#       open, #931)
#     - cmd >& file, cmd 1>& file (the second both-streams form, #1414)
#     - tee
#
#   NOT matched as a write (deliberate exclusion, #931):
#     - cmd >(subshell), cmd <(subshell) — process substitution. Looks
#       adjacent to a redirect but is a command, not a file target.
#     - cmd >&2, cmd 2>&1, cmd >&- — descriptor copies and closes (#1414
#       keeps them out of the new `>&word` form).
#
#   In-place text editors
#     - sed -i (in-place edit, GNU + BSD `''` form), including grouped
#       short flags (-Ei, -ni, -ie) and --in-place (#1414)
#     - sed w / W command and the s///w flag, narrow form (#1414)
#     - awk -i inplace
#
#   File-moving builtins (#153)
#     - cp, mv, rm, dd, install — anchored at command start, --help/--version
#       excluded, `git rm`/`git mv` excluded (those are subcommands)
#
#   Archive / network writes (#153)
#     - tar -x, tar --extract
#     - curl -o / --output
#     - wget -O / --output-document
#
#   Tool output / in-place writers (#1480)
#     - git log|diff --output / --output=
#     - sort -o / -uo / -oFILE / --output
#     - yq -i / -Pi / --inplace
#
#   Embedded interpreters with inline source (-c / -e / -r)
#     - python / python3 / python3.12 -c / -Bc '…' with write keywords
#       (also conservatively gates -cB, which Python reads as -c with
#       program text B — not as -c plus a bundled B flag). Option
#       arguments that contain the letter c before -c still match (#1502).
#     - python <<EOF / python - <<EOF (heredoc-fed), including versioned
#       binaries (#1502)
#     - node -e '…' with writeFile/appendFile/write keywords
#     - node <<EOF (heredoc-fed, #153)
#     - ruby -e '…' with File.write/open keywords
#     - ruby <<EOF (heredoc-fed, #153)
#     - perl -e '…' with print-to-handle / open / unlink keywords (#153)
#     - php -r '…' with file_put_contents / fwrite / fopen keywords (#153)
#
#   Script runners — categorical (#153)
#     - go run <file>
#     - deno run / deno <script.{ts,js,mjs}>
#     - bun / bun run <script.{ts,js,mjs}>
#
# Misses (intentionally — long tail):
#   - xargs that constructs a write command
#   - find -exec sed/awk/etc.
#   - Custom scripts that wrap writes (could be anything)
#   - Bash builtins like `read VAR < file` (that's a read, anyway)
#   - sed scripts read from a file (`sed -f`), and the sed `w` forms listed
#     at _bdw_match_sed_write (#1414)
#
# Returns 0 (write detected), 1 (no write detected).
# ------------------------------------------------------------------------------

# Helper: returns 0 if $1 (a command string) is a "help / version" invocation
# that should be treated as read-only — used by file-moving-builtin matchers.
_bdw_is_help_or_version() {
  local cmd="$1"
  echo "$cmd" | grep -qE '(^|[[:space:]])(--help|--version|-h|-V)([[:space:]]|$)'
}

# Helper: returns 0 if the bare command (first word, possibly after pipe/&&/;/|/()
# is `git`. Used to skip `git rm`, `git mv` — those are subcommands, not the
# coreutils. We check at every command-start position.
_bdw_starts_with_git_subcommand() {
  local cmd="$1" sub="$2"
  # Match `git <sub>` at command-start positions only.
  echo "$cmd" | grep -qE "(^|[;&|(]|&&|\|\|)[[:space:]]*git[[:space:]]+${sub}\b"
}

# ------------------------------------------------------------------------------
# Matcher families
# ------------------------------------------------------------------------------

# 1. Redirection.
#
# The leading-context class `[^|<&]` excludes a `>` that's part of `2>&1`
# fd-dup or immediately follows a pipe/heredoc marker. But `[^|<&]` REQUIRES
# a character before `>` to exist at all — a command (or, after #886's
# segment split, a SEGMENT) that BEGINS with `>` has no preceding character,
# so the original pattern silently failed to match at position 0. That's
# the exact shape a no-space chained write produces: splitting
# `echo a > /tmp/ok;> .gitignore` on `;` yields a second segment of
# `> .gitignore` — starting with `>` — and the un-anchored pattern dropped
# it entirely (apexyard#886 Hakim security-review finding, PR #926).
# `(^|[^|<&])` adds "start of string/segment" as an equally-valid leading
# context, closing that hole while leaving the `2>&1` / `<<EOF` exclusions
# intact (neither of those ever begins a segment with a bare `>`).
#
# COMPLETE operator alternation (apexyard#886/#926 round 3 — Hakim's
# adversarial re-hunt): the pattern above only modelled `>` / `>>` (and,
# via the leading-context class, `n>` / `n>>` for an fd number). It missed
# two more real, destructive write operators:
#   - `&>` / `&>>`  — redirect BOTH stdout and stderr to a file (a write).
#     Matched by a dedicated `&>>?` alternative: `&` immediately followed
#     by `>` is unambiguous — it never appears in `2>&1` or `>&2` (there
#     the `&` comes AFTER the `>`, not before), so this can't collide with
#     the fd-dup exclusion the leading-context class protects.
#   - `>|` / `>>|`  — force-clobber (override `set -o noclobber`), also a
#     write. Modelled by an optional trailing `\|?` on the existing `>>?`.
# Both are added as alternatives / suffixes to the SAME anchored pattern,
# not new logic — `2>&1`, `>&2`, `<`, `<<EOF`, `<<<` are all still excluded
# by the same mechanisms as before (whitespace after the operator is now
# OPTIONAL — see the #886/#926 round-4 note below — but the exclusions
# don't rely on mandatory whitespace; they rely on `&` only being
# recognised when it precedes `>`, never follows).
#
# Whitespace after the operator is OPTIONAL (apexyard#886/#926 round 4 —
# Hakim's adversarial re-hunt): bash accepts ZERO whitespace between a
# redirect operator and its target (`echo hi>file`, `echo b 2>file`,
# `echo b>>file`, `echo b>|file`, `echo b&>file` are all valid, real
# writes) — the mandatory `[[:space:]]+` here silently dropped every one
# of them. Relaxed to `[[:space:]]*` (zero-or-more). This does NOT open a
# new false-positive surface for `2>&1`/`>&2`/`1>&2` (fd-dup): after the
# operator matches, the target class `[^[:space:]&|;]+` still EXCLUDES
# `&` — so when the very next character is `&` (as in all three fd-dup
# forms), the target can't start there regardless of how much whitespace
# came before it. The whitespace requirement was never what excluded
# fd-dup; the target character class was and still is.
#
# `<>` READ-WRITE OPEN (apexyard#886/#931 round 6, closing one of the two
# residuals #926 documented-and-deferred): `[n]<>word` opens `word` for
# BOTH reading and writing on descriptor `n` (or fd 0 if `n` is omitted) —
# `exec 3<> some/file`, `cmd <>file` are real, non-truncating writes that
# every prior round's operator alternation missed entirely (the `<`
# leading character was always excluded by the OTHER operators' own
# leading-context class, `[^|<&]`, so `<>` was structurally invisible to
# this pattern, not just an uncovered edge case). The new `[0-9]*<>`
# alternative is unambiguous against every existing operator: `<>` is two
# literal characters (`<` immediately followed by `>`), which never
# occurs inside `<<` (heredoc), `<<<` (herestring), or any of the
# fd-dup/`>`-based forms above (those all have `>` preceding `&`, never
# `<` immediately preceding `>`). Chosen to DETECT rather than
# document-as-accepted (per #931's own framing: "a write is a write") —
# the non-truncating risk profile differs from `>`/`>>`, but the ticket
# gate cares about "was tracked content touched", not "was it truncated".
#
# `>(…)` / `<(…)` PROCESS SUBSTITUTION now EXCLUDED from the target class
# (apexyard#886/#931 round 6, closing the second #926-deferred residual):
# `diff a >(sort)` is not a file write — `>(sort)` is process substitution,
# a subshell whose stdin bash wires to a fifo/fd path, syntactically
# adjacent to `>` but semantically a command, not a redirect target. The
# prior target class `[^[:space:]&|;]+` allowed a leading `(` and so
# happily consumed `(sort)` as if it were a filename — a fail-closed
# (over-blocking) false positive, not a bypass, but still worth tightening
# per #931. Splitting the target class into a first-char exclusion,
# `[^[:space:]&|;(]`, plus the unchanged `[^[:space:]&|;]*` for the rest,
# means the match FAILS whenever the character immediately after the
# operator (past any optional whitespace) is `(` — process substitution
# always starts there with zero space (`> (foo)` is not valid bash
# redirect-to-subshell syntax; a space there is a syntax error, so
# excluding the immediately-adjacent case costs nothing on real commands).
# A legitimate filename that merely CONTAINS a paren not in the leading
# position (`file(1).txt`) is untouched — only a LEADING `(` is excluded.
# `<(…)` (process substitution on the read side) was never matched here
# to begin with (`<` alone isn't a write operator in this file), so no
# change was needed for that half.
#
# `>&word` REDIRECT-BOTH-STREAMS, second form (me2resh/apexyard#1414).
# Bash documents two spellings for "send stdout and stderr to a file":
# `&>word` and `>&word`. The first was covered in round 3. The second was
# not, because the target class above rejects a leading `&`. That
# rejection is what keeps the descriptor copies `2>&1` and `>&2` out, so
# it cannot simply be relaxed. A second alternative handles `>&` instead.
# It matches only when the word after `>&` is a file name:
#   - `>&file`, `>& file`, `1>&file`, and `x2>&file` write `file`.
#   - `>&9f1` writes a file named `9f1`, because the word is not all digits.
#   - `>&2`, `1>&2`, `2>&1`, and `>&12` copy a descriptor. The word is all
#     digits, so the `[0-9]*` prefix must be followed by a non-digit.
#   - That non-digit cannot be `)`, a backtick, a quote, or a backslash.
#     Those end the word in `out=$(cmd 2>&1)`, `` `cmd 2>&1` ``,
#     `bash -c "cmd 2>&1"`, `bash -c "sh -c \"cmd 2>&1\""`, and
#     `grep '>&2' f`. Without this rule, each read-only command reported
#     a write to `1)`, `1\"`, or `2`, and the gate blocked it.
#   - One opening quote is allowed, so `>&"out.txt"` still writes
#     `out.txt`, and `>&"2"` stays a descriptor copy. Two evasive shapes
#     are missed and accepted as residue: `>&2"q.ts"` writes `2q.ts`, and
#     `>&\src/app.ts` writes `src/app.ts`.
#   - `}` stays allowed: bash writes a file named `2}` for `>&2}`.
#   - `>&-` and `>&3-` close or move a descriptor. A word that starts with
#     `-` is rejected.
#   - `2>&file` makes bash stop with "ambiguous redirect", and it writes
#     nothing. It still matches here. That only costs a ticket check on a
#     command that fails anyway.
#   - `>>&` is a bash syntax error, so `>` is excluded before `>&`.
#   - `>&$fd` matches with the target `$fd`. The descriptor number is not
#     knowable from the text, so the gate treats it like `> $fd`.
#
# All three users of the redirect pattern (this matcher, the single-target
# extractor, and the per-segment extractor) read these two constants. The
# pattern used to be copied into each function. #886/#926 round 5 showed
# that copies drift apart, and a drift is a bypass.
_BDW_REDIRECT_RE='(&>>?|>>?\|?|[0-9]*<>)[[:space:]]*[^[:space:]&|;(<>][^[:space:]&|;<>]*|(^|[^|<&>])>&[[:space:]]*['"'"'"]?[0-9]*[^0-9[:space:]&|;()<>'"'"'"`\-][^[:space:]&|;<>]*'
# The ordinary > form has no leading-context byte: grep -o cannot reuse the
# final byte of a previous target in `>/tmp/x>src/app.ts` (#1439).
# Strips the operator from a matched redirect, leaving the target. `[^>]*`
# swallows a leading fd digit, `&`, or `<`. The group then removes the rest
# of the operator: a second `>`, a `|`, or the `&` of `>&`.
_BDW_REDIRECT_STRIP='s/^[^>]*>(&|>?\|?)[[:space:]]*//'

_bdw_match_redirection() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" '>' && return 1
  echo "$1" | grep -qE "$_BDW_REDIRECT_RE"
}

# ------------------------------------------------------------------------------
# Internal: _bdw_split_top_level COMMAND
#
# Splits COMMAND into top-level segments on &&, ||, ;, | — echoed one per
# line via stdout. THE canonical segmentation for this whole library:
# both DETECTION (_bdw_match_redirection_any_segment, below) and
# EXTRACTION (bash_extract_write_targets) call this SAME function, so
# they cannot disagree about where one command ends and the next begins
# (apexyard#886/#926 round 5 — Hakim security review; see that helper's
# comment for why divergence was the actual structural bug behind rounds
# 1-5 of this operator class, not "yet another missed operator").
#
# Protects the force-clobber operators (`>|`, `>>|`) from being torn
# apart by the bare-`|` split — a real bash tokenizer lexes them as ONE
# operator, never as `>` followed by a separate pipe — via a
# placeholder-and-restore step. The fast path is one awk pass (literal
# newlines in replacement text on BSD and GNU; LC_ALL=C accepts invalid
# UTF-8). On awk failure the correct-but-slow legacy path below runs.
# ------------------------------------------------------------------------------

# Correct-but-slow legacy path: bash parameter-expansion substitutions.
# Used only when the awk splitter fails (tool exit non-zero). Same
# algorithm as pre-#1555. Slow on huge input under bash 3.2, but preserves
# real write targets — a synthetic `> .` rewrite would make every extracted
# target `.` and let a migration-path write slip past
# require-migration-ticket.sh (Rex, PR #1557).
_bdw_split_top_level_legacy() {
  local cmd="$1"
  [ -z "$cmd" ] && return 0

  local split="$cmd"
  # Longest-match-first: protect >>| before >| so >>| isn't half-eaten by
  # the >| substitution (>>| contains >| as a substring).
  split="${split//>>|/@@APEXYARD_CLOBBER_APPEND@@}"
  split="${split//>|/@@APEXYARD_CLOBBER@@}"

  # Two-character separators BEFORE single-character ones, so && / ||
  # aren't first flattened into two lone & / | splits.
  split="${split//&&/$'\n'}"
  split="${split//||/$'\n'}"
  split="${split//;/$'\n'}"
  split="${split//|/$'\n'}"

  split="${split//@@APEXYARD_CLOBBER_APPEND@@/>>|}"
  split="${split//@@APEXYARD_CLOBBER@@/>|}"

  printf '%s\n' "$split"
}

_bdw_split_top_level() {
  local cmd="$1"
  [ -z "$cmd" ] && return 0

  local split
  # One external pass preserves the original substitution order, including
  # collisions with literal placeholder text in the command. An added input
  # newline and the output sentinel preserve every original trailing newline
  # across both awk's records and Bash command substitution.
  if split=$(printf '%s\n' "$cmd" | LC_ALL=C awk '
      {
        gsub(/>>\|/, "@@APEXYARD_CLOBBER_APPEND@@")
        gsub(/>\|/, "@@APEXYARD_CLOBBER@@")
        gsub(/&&/, "\n")
        gsub(/\|\|/, "\n")
        gsub(/;/, "\n")
        gsub(/\|/, "\n")
        gsub(/@@APEXYARD_CLOBBER_APPEND@@/, ">>|")
        gsub(/@@APEXYARD_CLOBBER@@/, ">|")
        printf "%s\n", $0
      }
    ' && printf '\001'); then
    printf '%s' "${split%?}"
  else
    # Correct-but-slow legacy path, used only on tool failure.
    _bdw_split_top_level_legacy "$cmd"
  fi
}

# ------------------------------------------------------------------------------
# Internal: _bdw_match_redirection_any_segment COMMAND
#
# THE STRUCTURAL FIX for apexyard#886/#926 round 5 (Hakim security
# review). Runs _bdw_match_redirection on EACH top-level segment of
# COMMAND (via _bdw_split_top_level) instead of on the whole, unsplit
# command.
#
# Why this was the actual bug, not another missed operator: DETECTION
# (bash_command_appears_to_write, via this helper's predecessor) used to
# call _bdw_match_redirection on the WHOLE command. EXTRACTION
# (bash_extract_write_targets) already split into segments FIRST, then
# anchored `^` per segment. For `false ||> src/app.ts` — a real,
# truncating write — the `>` is immediately preceded by `|` (from `||`).
# On the whole, unsplit string, `[^|<&]` (needed to exclude `2>&1`/`>&2`
# fd-dup) EXCLUDES that `|`-preceded `>` from matching, and it isn't at
# `^` either (it's preceded by `|`), so detection said "not a write" —
# false negative, exit 0, no ticket. Extraction, meanwhile, split on `||`
# first, leaving `> src/app.ts` as its own segment where the `>` sits at
# `^` — which the anchor DOES match — so extraction correctly found the
# target. Detection and extraction disagreed; that disagreement, not the
# `|`/`||` operator itself, was the root cause across rounds 1-5 (`;>`
# survived only because `;` isn't excluded by the leading-context class;
# `&&>` survived only by coincidentally containing the substring `&>`;
# `|>`/`||>`/`||>|` had no such rescue). Splitting BEFORE matching, with
# the SAME segmentation function extraction already uses, means the two
# paths can't diverge again — this is the fix, not one more operator
# added to the alternation.
# ------------------------------------------------------------------------------
_bdw_match_redirection_any_segment() {
  local cmd="$1" seg _bdw_seg_read=0 batch=0 rc=0
  local -a gt=()
  [ -z "$cmd" ] && return 1
  # KAN-266: on valid text, collect the segments that hold a `>` (every
  # redirect match needs one) and ask one grep about all of them. grep
  # reads each line on its own, so it matches when some segment matches.
  # A grep error runs the old per-segment loop.
  [ "${_BDW_VALID:-0}" = 1 ] && ! shopt -q xpg_echo && batch=1
  # Bash 3.2 materialises a here-doc as a temp file. If that write fails
  # (full disk, ulimit -f 0), the loop sees no segments and would report
  # "no write" — a fail-open. Track whether read ran; if it never did,
  # fail closed. Redirect the here-doc setup error so the success path
  # stays silent on stderr (me2resh/apexyard#1502 Hakim A1 / PR #1496).
  while IFS= read -r seg; do
    _bdw_seg_read=1
    [ -z "$seg" ] && continue
    if [ "$batch" -eq 1 ]; then
      case "$seg" in
        *'>'*) gt[${#gt[@]}]=$seg ;;
      esac
      continue
    fi
    _bdw_match_redirection "$seg" && return 0
  done 2>/dev/null <<BDW_SEGMENTS
$(_bdw_split_top_level "$cmd")
BDW_SEGMENTS
  [ "$_bdw_seg_read" -eq 0 ] && return 0
  if [ "$batch" -eq 1 ] && [ "${#gt[@]}" -gt 0 ]; then
    # No -q: grep reads all its input, so printf never meets a closed pipe.
    printf '%s\n' "${gt[@]}" | grep -E "$_BDW_REDIRECT_RE" >/dev/null || rc=$?
    [ "$rc" -eq 0 ] && return 0
    if [ "$rc" -ne 1 ]; then
      for seg in "${gt[@]}"; do
        _bdw_match_redirection "$seg" && return 0
      done
    fi
  fi
  return 1
}

# 2. tee.
_bdw_match_tee() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" tee && return 1
  echo "$1" | grep -qE '\btee\b'
}

# 3. sed -i, in the GNU spellings tested here (me2resh/apexyard#1414).
#
# The first version matched only `-i` as a flag of its own, with a word
# boundary after it. GNU sed also takes `-i` inside a group of short
# flags, and as the long option `--in-place`. Each form below edits the
# file with GNU sed 4.9, and each one used to pass the gate:
#   - `-Ei`, `-ni`, `-si`: `-i` after other short flags.
#   - `-ie`, `-iE`: `-i` with an attached backup suffix (`e`, `E`).
#   - `--in-place`, `--in-place=.bak`: the long option.
#   - `--i`, `--in`, `--in-pl`: getopt_long accepts any unique prefix of a
#     long option, and no other GNU sed long option starts with `--i`.
# BSD sed documents `-I` as an in-place flag as well, so `-I` counts too.
# GNU sed rejects `-I`, so this adds no GNU false positive. The BSD form
# was not tested here.
# Only letters that are real sed short flags may come before `i`: `a`,
# `b`, `n`, `r`, `s`, `u`, `z`, and `E`. `e`, `f`, and `l` are left out,
# because in GNU sed they take the rest of the group as an argument. So
# `-ei` means "run the script `i`", not in-place. The narrow class also
# keeps later dash-words such as `find ... -print` from matching.
# Known false positives, accepted: a later dash-word that starts with `i`
# or is built only from those letters plus `i`, such as `find ... +
# -iname x` or `find ... + -size +1k` after a sed command. The same text
# inside a quoted sed script also matches.
_BDW_SED_INPLACE_RE='\bsed[[:space:]]+([^|;&]*[[:space:]])?(-[abnrsuzE]*[iI]|--i(n(-(p(l(a(ce?)?)?)?)?)?)?([=[:space:]]|$))'

_bdw_match_sed_inplace() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" sed && return 1
  echo "$1" | grep -qE "$_BDW_SED_INPLACE_RE"
}

# 3b. sed `w` / `W` command and the `s///w` flag (me2resh/apexyard#1414).
#
# GNU sed writes to the file named after `w` (all lines) or `W` (the
# first line of the pattern space). The `s` command takes `w` as a flag
# too. None of these needs `-i`, so the in-place matcher above never sees
# them.
#
# Telling a `w` command from a `w` inside a regex, such as
# `sed -n '/warning/p'`, needs a real sed parser. This file prefers a
# missed write to a blocked read (see the header), so the pattern is
# narrow on purpose. It matches a `w` or `W` that:
#   - comes after `sed` in the same region. A region runs from `sed` to the
#     end of the line, or to the first ` | `, ` && `, or ` || `.
#   - sits at a command position: at the start of a quoted script (spaces
#     allowed), after `;` or `{`, or right after an address or `s`
#     delimiter with optional `s` flags (`/re/w`, `/re/Iw`, `1w`, `$w`,
#     `1!w`, `s/a/b/gw`, `s|a|b|w`, `s#a#b#w`, `s,a,b,w`, `\,re,w`)
#   - is followed by whitespace and then a file name
# Known misses, accepted as residue:
#   - `wfile` with no space. GNU accepts it, but `/warning/` looks the same.
#   - A space between an address and `w`, such as `/re/ w file`.
#   - `_` or another uncommon `s` delimiter, such as `s_a_b_w file`.
#   - A spaced ` | `, ` && `, or ` || ` inside the quoted script, before
#     the `w`, such as `sed -n '/a | b/w file'`. The region ends there.
#   - An unquoted script, such as `sed -n w\ file in.txt`.
#   - A script spread over several lines, where `w` is not on the `sed` line.
#   - A script read from a file with `sed -f`.
#   - The `e` command and the `s///e` flag, which run the pattern space as
#     a shell command. They are shell escapes, like the interpreters above.
# Known false positives, accepted:
#   - A regex or replacement that begins with the word `w` and a space,
#     such as `sed -n '/w x/p'` or `sed 's/foo/w bar/'`.
#   - Text after `;` in the same region, such as `sed -n 1p f; echo "5W on"`.
_BDW_SED_WRITE_POS='([;{][[:space:]]*|['"'"'"][[:space:]]*|[/|#!$0-9,:@%][gpiIeMm0-9]*)[wW][[:space:]]+'

# Echoes each sed region of COMMAND, one per line.
# It splits only on separators with a space on each side, because sed
# scripts hold bare `;` and `|` (`p;w f`, `s|a|b|w f`).
_bdw_sed_regions() {
  local s="$1"
  local regions
  if regions=$(printf '%s\n' "$s" | LC_ALL=C awk '
      {
        gsub(/ && /, "\n")
        gsub(/ \|\| /, "\n")
        gsub(/ \| /, "\n")
        printf "%s\n", $0
      }
    ' && printf '\001'); then
    printf '%s' "${regions%?}" | grep -oE '\bsed\b.*'
  else
    # Keeping the unsplit text exposes every sed region to the matcher;
    # it may match more text, but cannot discard a later sed write.
    printf '%s\n' "$s" | grep -oE '\bsed\b.*'
  fi
}

_bdw_match_sed_write() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" sed && return 1
  _bdw_sed_regions "$1" | grep -qE "${_BDW_SED_WRITE_POS}[^[:space:]'\"]"
}

# Echoes each file named by a sed `w` command or `s///w` flag, one per
# line. It reads whole regions, not segments, because the segment split
# below is not quote-aware: `sed -n 'p;w out' f` splits at the `;` inside
# the script. GNU sed reads the file name to the end of the script line,
# so the name runs to the closing quote. Trailing whitespace is cut.
_bdw_sed_write_targets() {
  local cmd="$1"
  [ -z "$cmd" ] && return 0
  _bdw_match_sed_write "$cmd" || return 0
  _bdw_sed_regions "$cmd" \
    | grep -oE "${_BDW_SED_WRITE_POS}[^'\"]+" \
    | sed -E 's/^[^wW]*[wW][[:space:]]+//; s/[[:space:]]+$//'
}

# 4. awk -i inplace.
_bdw_match_awk_inplace() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" awk && return 1
  echo "$1" | grep -qE '\bawk[[:space:]]+[^|;&]*-i[[:space:]]+inplace\b'
}

# 5. File-moving builtins (cp, mv, rm, dd, install). Anchored at command-start.
#    `git rm`, `git mv`, `cp --help`, `rm --version` etc. are excluded.
_bdw_match_file_movers() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" cp mv rm dd install && return 1
  local cmd="$1"
  # Must contain one of the builtins as the first token of a command segment.
  # Segment delimiters: start-of-line, `;`, `&&`, `||`, `|`, `(`.
  if echo "$cmd" | grep -qE '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv|rm|dd|install)([[:space:]]|$)'; then
    # Exclude help/version forms.
    _bdw_is_help_or_version "$cmd" && return 1
    # Exclude `git rm` / `git mv` — those are git subcommands.
    if _bdw_starts_with_git_subcommand "$cmd" "rm" \
       || _bdw_starts_with_git_subcommand "$cmd" "mv"; then
      # If the ONLY match in the command is the git-subcommand, treat as read.
      # If there's *also* a real cp/rm/mv/dd/install elsewhere, fall through.
      # Approximation: if the command contains another fresh segment with one
      # of the builtins not preceded by `git `, it's still a write.
      if ! echo "$cmd" | grep -qE '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv|rm|dd|install)([[:space:]]|$)' \
           | grep -vE 'git[[:space:]]+(rm|mv)'; then
        # Fast path: if the entire command starts with `git rm` / `git mv` and
        # has no further command segments, treat as read-only.
        if echo "$cmd" | grep -qE '^[[:space:]]*git[[:space:]]+(rm|mv)\b' \
           && ! echo "$cmd" | grep -qE '[;&|]'; then
          return 1
        fi
      fi
    fi
    return 0
  fi
  return 1
}

# 6. tar -x / tar --extract.
_bdw_match_tar_extract() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" tar && return 1
  local cmd="$1"
  # Fast reject — must contain `tar`.
  echo "$cmd" | grep -qE '\btar\b' || return 1
  # `tar --extract` long form.
  if echo "$cmd" | grep -qE '\btar\b[^|;&]*--extract\b'; then
    return 0
  fi
  # `tar -x` / `tar -xf` / `tar xf` (short bundled form, common).
  # Look for tar followed by an option token containing `x`. Avoid matching
  # the `x` inside `--exclude` etc. by requiring a single-dash short-flag form.
  if echo "$cmd" | grep -qE '\btar\b[[:space:]]+(-[A-Za-z]*x[A-Za-z]*|x[A-Za-z]*)\b'; then
    return 0
  fi
  return 1
}

# 7. curl -o / --output.
_bdw_match_curl_output() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" curl && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bcurl\b' || return 1
  # `--output FILE` or `-o FILE`. Exclude `--output-dir` (separate flag) by
  # requiring `--output` to be followed by whitespace and a non-flag token.
  if echo "$cmd" | grep -qE '\bcurl\b[^|;&]*(--output\b|-o\b)'; then
    # Avoid matching `--output-dir` alone (rare flag — still a write surface
    # but conservative match keeps this branch tight).
    if echo "$cmd" | grep -qE '\bcurl\b[^|;&]*--output-dir\b' \
       && ! echo "$cmd" | grep -qE '\bcurl\b[^|;&]*(--output[[:space:]]|-o[[:space:]])'; then
      return 1
    fi
    return 0
  fi
  return 1
}

# 8. wget -O / --output-document.
_bdw_match_wget_output() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" wget && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bwget\b' || return 1
  if echo "$cmd" | grep -qE '\bwget\b[^|;&]*(--output-document\b|-O\b)'; then
    return 0
  fi
  return 1
}

# 8b. git log|diff --output / --output= (#1480).
#     git archive -o is gated elsewhere. Only log and diff are named here.
#     Avoid --output-directory and other --output-* long options by requiring
#     `--output` to end the flag token before `=` or whitespace.
_bdw_match_git_log_diff_output() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" git && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bgit[[:space:]]' || return 1
  echo "$cmd" | grep -qE '\bgit[[:space:]]+([^|;&]*[[:space:]])?(log|diff)[[:space:]][^|;&]*--output(=|[[:space:]]|$)'
}

# 8c. sort -o FILE / sort --output=FILE (#1480).
#     GNU and BSD sort write the result to -o/--output. Also catch `sort -uo`
#     (o bundled with other shorts) and `sort -oFILE` (attached argument).
#     Do not match a bare `-o` glued into an unrelated long option: require a
#     following path token, an attached path, or an equals form. `sort -u file`
#     stays a read. `sort` must be a command word, so the `--sort` option of
#     another tool (`ps --sort -rss -o pid`) stays a read.
_bdw_match_sort_output() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" sort && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bsort\b' || return 1
  echo "$cmd" | grep -qE '(^|[^-[:alnum:]_.])sort[[:space:]][^|;&]*(-[A-Za-z0-9]*o[A-Za-z0-9]*[[:space:]]+|-o[^[:space:]=][^[:space:]]*|--output(=|[[:space:]]+))'
}

# 8d. yq -i / yq --inplace (#1480).
#     In-place edit of a YAML/JSON file. Same role as sed -i / awk -i inplace.
#     Also catch `yq -Pi` / `yq -iP` (i bundled with other shorts). The short
#     flag must be its own token so `yq '.a' my-i.yaml` and `yq -P '.a' file`
#     stay reads.
_bdw_match_yq_inplace() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" yq && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\byq\b' || return 1
  echo "$cmd" | grep -qE '\byq[[:space:]]+([^|;&]*[[:space:]])?(-[A-Za-z0-9]*i[A-Za-z0-9]*\b|--inplace\b)'
}

# Python write-keyword set, shared by the -c and heredoc matchers below.
#
# The `open(` clause matches a quoted MODE token after a comma (#1372). The
# earlier form `open\([^)]*[wa+]` accepted a w / a / + anywhere inside the
# parentheses, so it matched the FILENAME: `open('data.txt')` and
# `open('.claude/x.json')` were read as writes, while `open('b.yml')` was not —
# the verdict depended on which letters the path happened to contain.
#
# Matching a quoted run of mode characters instead means a path cannot be
# mistaken for a mode: `'data.txt'` contains `.` and so is not a mode token,
# while `'w'`, `'wb'`, `'x'` and `'r+'` are. `[^)]*` was rejected because it
# cannot cross a nested `)`, which would have missed `open(str(p), 'w')` —
# a form `dev` misses too. `dev` catches the `os.path.join(...)` and
# `pathlib.Path(...)` shapes only by accident, via the `a` in "path"/"Path",
# so that coverage disappears the moment the variable is renamed.
#
# The mode class also gains `x` (exclusive creation), which the previous form
# missed entirely.
#
# `pathlib.Path(p).open('w')` needs its own clause. `Path.open()` takes the
# MODE as its first positional argument, so the comma the builtin clause
# requires never appears — `Path('f').open('w')` truncates a real file and
# would otherwise read as a read. The `\.open\(` form is matched directly
# against a mode token. A bare `.open()` or `.open('r')` stays a read.
#
# `open(*args)` is treated as a write: the mode is unknowable from the call
# site, and this clause exists to gate writes.
#
# A mode held in a VARIABLE (`open(path, mode)`) is matched by its own clause:
# a second argument that is a bare identifier — no quotes, no `=` — could be
# any mode, so it is treated as a write. `dev` caught these only because a
# realistic identifier like `path` contains an `a`; that is an accident, and
# the accident disappears the moment the variable is renamed.
#
# `os.open()` takes integer flags rather than a mode string, so it needs its
# own clause keyed on the write flags.
#
# The leading `.*` is intentionally greedy: over-matching this clause only
# costs an unnecessary ticket check.
#
# The optional `\\?` before each quote absorbs a backslash-escaped quote. A
# command can reach a hook still carrying its escapes — `python3 -c
# "open(\"f\", \"w\")"` — so the mode token is delimited by `\"`, not `"`.
# The optional `([:|]...)` tail carries tarfile's compression suffixes —
# `'w:gz'`, `'w|bz2'`, `'x:xz'`. Those are write modes whose `:` or `|` would
# otherwise terminate the token early and read as a read. `'r:gz'` stays a
# read, because the leading `[wax+]` still has to match.
_BDW_PY_MODE="\\\\?['\"][rbtU]*[wax+][rwxabt+U]*([:|][a-z0-9*]*)?\\\\?['\"]"

# python -c presence (#1480, tightened in #1502).
#
# Interpreter token: `python`, `python3`, `python3.12`, `python2.7`, and the
# same with a trailing patch segment (`python3.12.1`). The prior `python3?`
# form matched only `python` / `python3` and missed every versioned binary
# (me2resh/apexyard#1502 case 1, review of PR #1485).
_BDW_PYTHON_BIN='\bpython[0-9]*(\.[0-9]+)*'

# -c / -Bc / -cB after the interpreter. Intervening options AND their
# arguments may contain the letter c — `python3 -W error::ResourceWarning -c`
# and `python3 -X pycache_prefix=/x -c` are real writes that the #1480
# `[^c]*` / `[^c[:space:]]*` skippers missed (me2resh/apexyard#1502 case 2).
# `[^|;&]*` may span those arguments freely. The optional group ends on a
# space so the final `-[A-Za-z0-9]*c…` still sees a flag token.
#
# This form covers the #1480 cases (`-W ignore -c`, `-Bc`, `-B -c`,
# bare `-c`, `-cB`) and the #1502 cases. Long options such as `--check` do not
# match the final short-flag class. `-cB` stays gated: Python reads it as
# `-c` with program text `B`.
_BDW_PYTHON_DASH_C_NEW_RE="${_BDW_PYTHON_BIN}[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z0-9]*c[A-Za-z0-9]*\b"

# The two #1480 forms stay in the alternation unchanged. The legacy `[^c]*`
# skipper can span `|`, `;` and `&`, which the new form does not, so the
# union keeps this detector from matching less than dev for any input.
_BDW_PYTHON_DASH_C_LEGACY_RE='\bpython3?[[:space:]]+(-[^c]*[[:space:]]+)?-c\b'
_BDW_PYTHON_DASH_C_BUNDLED_RE='\bpython3?[[:space:]]+(-[^c[:space:]]*[[:space:]]+)*-[A-Za-z0-9]*c[A-Za-z0-9]*\b'
_BDW_PYTHON_DASH_C_RE="(${_BDW_PYTHON_DASH_C_NEW_RE}|${_BDW_PYTHON_DASH_C_LEGACY_RE}|${_BDW_PYTHON_DASH_C_BUNDLED_RE})"

# A call whose arguments after the first comma contain NO quote at all has no
# literal mode to read, so the mode is unknown and the call counts as a write.
# That covers a mode in a variable, in a keyword, or behind an attribute or a
# method call — `open(p, m)`, `open(p, mode=m)`, `open(p, self.mode)`,
# `open(p, mode.lower())`. A call with a quoted argument is left to the mode
# clause above, so `open(p, encoding='utf-8')` stays a read.
#
# `.*` rather than `[^,)]*` for the first argument: the latter cannot cross a
# nested `)`, so `open(str(path), mode)` and `open(os.path.join(d,'f'), m)`
# escaped it. Both are ordinary shapes, and both were caught on `dev` only by
# the letter `a` in `path` or `args`. That accident is not coverage.
# `os.open` is deliberately excluded here — its flags are integers and never
# quoted, so this clause would match every call including a read-only
# `os.open(p, os.O_RDONLY)`. That is the same false positive on a read-only
# command that #1372 reports. os.open has its own flag clause below.
_BDW_PY_VARMODE="(^|[^.])open\(.*,[^'\"]*\)|\b(io|tarfile|gzip|bz2|lzma|shelve)\.open\(.*,[^'\"]*\)"

# The clause above asks whether a quote appears anywhere after the first comma,
# so any quoted argument hides a variable mode sitting next to it:
# `open(p, mode, encoding='utf-8')` and `codecs.open(p, mode, 'utf-8')` are
# writes, but the `'utf-8'` makes them read as reads. This clause looks at the
# argument itself instead of at the rest of the call.
#
# It matches a second positional argument that is a bare name — optionally
# dotted, optionally called — followed by a `,` or a `)`, whatever comes after
# it; and separately a `mode=` whose value starts with a letter or underscore
# rather than a quote. The first argument is `[^,()]` or one nested `(...)`
# group, so `open(os.path.join(d,'f'), m)` still matches while the leading
# `open(` is not confused by a comma inside that first argument.
#
# `os.open` is excluded from the positional half for the same reason as above.
# A literal `os.open(p, flags, mode=perm)` can still reach the `mode=` half and
# read as a write; that direction is safe, and the form is rare.
_BDW_PY_VARMODE2="((^|[^.A-Za-z0-9_])|\b(io|tarfile|gzip|bz2|lzma|codecs)\.)open\(([^,()]|\([^()]*\))*,[[:space:]]*[A-Za-z_][A-Za-z0-9_.]*(\([^()]*\))?[[:space:]]*[,)]|\bopen\(.*\bmode[[:space:]]*=[[:space:]]*[A-Za-z_]"

# `os.open()` takes integer flags, not a mode string. These are its write
# flags. `.*` for the same nested-call reason as above.
_BDW_PY_OSOPEN="\bos\.open\(.*O_(WRONLY|RDWR|CREAT|APPEND|TRUNC)"

# `shelve.open()` has its own mode alphabet: 'c' creates if absent, 'n' always
# creates new, 'w' opens for writing. Only 'r' is read-only, and none of the
# write letters appear in the file-mode class above.
_BDW_PY_SHELVE="\bshelve\.open\(.*\\\\?['\"][cnw]"

# `.extractall(` covers tarfile and zipfile extraction, both of which write
# files. `dev` caught the tarfile form only because every `.tar` path contains
# the letter `a`; it never caught the zipfile form at all. Matching the
# extraction call itself is what the shell-side `tar -x` matcher already does.
_BDW_PYTHON_WRITE_RE="\.write_text\b|\.write\b|\bopen\(.*,.*${_BDW_PY_MODE}|\.open\(.*${_BDW_PY_MODE}|${_BDW_PY_VARMODE}|${_BDW_PY_VARMODE2}|${_BDW_PY_OSOPEN}|${_BDW_PY_SHELVE}|\bopen\(\*|\.touch\(|\.extractall\(|\bshutil\.(copy|copyfile|copy2|copytree|move)\b|\bos\.rename\b"

# 9. Embedded Python (-c) with write keywords. Extended in #153 to include
#    pathlib touch, shutil copy*/move, os.rename.
_bdw_match_python_dash_c() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" python && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE "$_BDW_PYTHON_DASH_C_RE" || return 1
  echo "$cmd" | grep -qE "$_BDW_PYTHON_WRITE_RE"
}

# 10. Heredoc-fed Python. Extended in #153 for the same keyword list.
#     Versioned binaries (#1502) share _BDW_PYTHON_BIN with the -c matcher.
_bdw_match_python_heredoc() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" python && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE "${_BDW_PYTHON_BIN}[[:space:]]+(-[[:space:]]+)?<<" || return 1
  echo "$cmd" | grep -qE "$_BDW_PYTHON_WRITE_RE"
}

# 11. Embedded Node (-e) with write keywords.
_bdw_match_node_dash_e() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" node && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bnode[[:space:]]+(-[^e]*[[:space:]]+)?-e\b' || return 1
  echo "$cmd" | grep -qE '\bwriteFile(Sync)?\b|\.write\b|\bappendFile(Sync)?\b|\bcopyFile(Sync)?\b|\brename(Sync)?\b'
}

# 12. Heredoc-fed Node (#153).
_bdw_match_node_heredoc() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" node && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bnode\b[[:space:]]*<<' || return 1
  echo "$cmd" | grep -qE '\bwriteFile(Sync)?\b|\.write\b|\bappendFile(Sync)?\b|\bcopyFile(Sync)?\b|\brename(Sync)?\b'
}

# 13. Embedded Ruby (-e).
_bdw_match_ruby_dash_e() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" ruby && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bruby[[:space:]]+(-[^e]*[[:space:]]+)?-e\b' || return 1
  echo "$cmd" | grep -qE '\bFile\.write\b|\.write\b|\bFile\.open\([^)]*[wa+]|\bFileUtils\.(cp|mv|rm)\b'
}

# 14. Heredoc-fed Ruby (#153).
_bdw_match_ruby_heredoc() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" ruby && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bruby\b[[:space:]]*<<' || return 1
  echo "$cmd" | grep -qE '\bFile\.write\b|\.write\b|\bFile\.open\([^)]*[wa+]|\bFileUtils\.(cp|mv|rm)\b'
}

# 15. Embedded Perl (-e) (#153).
_bdw_match_perl_dash_e() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" perl && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bperl[[:space:]]+(-[^e]*[[:space:]]+)?-e\b' || return 1
  # Common perl write idioms: print FH, open(…, ">"), open my $fh, ">", unlink, rename.
  echo "$cmd" | grep -qE '\bprint[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]|\bopen\b[^|;&]*[">]|>>?["[:space:]]|\bunlink\b|\brename\b|\bsysopen\b'
}

# 16. Embedded PHP (-r) (#153).
_bdw_match_php_dash_r() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" php && return 1
  local cmd="$1"
  echo "$cmd" | grep -qE '\bphp[[:space:]]+(-[^r]*[[:space:]]+)?-r\b' || return 1
  echo "$cmd" | grep -qE '\bfile_put_contents\b|\bfwrite\b|\bfopen\([^)]*["'\'']\s*[wa+]|\bunlink\b|\brename\b|\bcopy\b'
}

# 17. Script runners — categorical (#153).
#     `go run <file>`, `deno run <file>` / `deno <file.{ts,js,mjs}>`,
#     `bun <file>` / `bun run <file>`.
_bdw_match_script_runner() {
  # KAN-266 guard: every match needs one of these literals.
  _bdw_lits_absent "$1" go deno bun && return 1
  local cmd="$1"
  # `go run` followed by anything.
  if echo "$cmd" | grep -qE '\bgo[[:space:]]+run\b'; then
    return 0
  fi
  # `deno run …` (categorical — `deno run` is "execute script").
  if echo "$cmd" | grep -qE '\bdeno[[:space:]]+run\b'; then
    return 0
  fi
  # `deno <script.{ts,js,mjs}>` — bare `deno foo.ts` shorthand.
  if echo "$cmd" | grep -qE '\bdeno[[:space:]]+[^-][^[:space:]]*\.(ts|js|mjs|tsx|jsx)\b'; then
    return 0
  fi
  # `bun run …` or `bun <script.{ts,js,mjs}>`.
  if echo "$cmd" | grep -qE '\bbun[[:space:]]+run\b'; then
    return 0
  fi
  if echo "$cmd" | grep -qE '\bbun[[:space:]]+[^-][^[:space:]]*\.(ts|js|mjs|tsx|jsx)\b'; then
    return 0
  fi
  return 1
}

# KAN-178 L1b: one grep for every matcher below the redirect check.
#
# Each part is a regex that its matcher needs to match before it can return
# 0: the matcher's first grep, or a stronger grep that the matcher also
# needs. `\bsed\b` stands for the sed in-place, sed `w` and quoted-source sed
# checks, which all need it. When no part matches the syntax view, no matcher
# and no quoted-source check can match, so the answer is "no write". Any
# other grep status, including an error, runs the full chain as before.
# test_kan178_write_detector_equivalence.sh removes each part in turn and
# expects some corpus answer to change, so no part is dead.
_BDW_ANY_MATCHER_PARTS=(
  '\btee\b'
  '\bsed\b'
  '\bawk[[:space:]]+[^|;&]*-i[[:space:]]+inplace\b'
  '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv|rm|dd|install)([[:space:]]|$)'
  '\btar\b[^|;&]*--extract\b'
  '\btar\b[[:space:]]+(-[A-Za-z]*x[A-Za-z]*|x[A-Za-z]*)\b'
  '\bcurl\b[^|;&]*(--output\b|-o\b)'
  '\bwget\b[^|;&]*(--output-document\b|-O\b)'
  '\bgit[[:space:]]+([^|;&]*[[:space:]])?(log|diff)[[:space:]][^|;&]*--output(=|[[:space:]]|$)'
  '(^|[^-[:alnum:]_.])sort[[:space:]][^|;&]*(-[A-Za-z0-9]*o[A-Za-z0-9]*[[:space:]]+|-o[^[:space:]=][^[:space:]]*|--output(=|[[:space:]]+))'
  '\byq[[:space:]]+([^|;&]*[[:space:]])?(-[A-Za-z0-9]*i[A-Za-z0-9]*\b|--inplace\b)'
  "$_BDW_PYTHON_DASH_C_RE"
  "${_BDW_PYTHON_BIN}[[:space:]]+(-[[:space:]]+)?<<"
  '\bnode[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'
  '\bnode\b[[:space:]]*<<'
  '\bruby[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'
  '\bruby\b[[:space:]]*<<'
  '\bperl[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'
  '\bphp[[:space:]]+(-[^r]*[[:space:]]+)?-r\b'
  '\bgo[[:space:]]+run\b'
  '\bdeno[[:space:]]+run\b'
  '\bdeno[[:space:]]+[^-][^[:space:]]*\.(ts|js|mjs|tsx|jsx)\b'
  '\bbun[[:space:]]+run\b'
  '\bbun[[:space:]]+[^-][^[:space:]]*\.(ts|js|mjs|tsx|jsx)\b'
)

_bdw_join_any_matcher_parts() {
  local part re=""
  for part in "${_BDW_ANY_MATCHER_PARTS[@]}"; do
    re="${re:+$re|}($part)"
  done
  _BDW_ANY_MATCHER_RE=$re
}
_bdw_join_any_matcher_parts

# _bdw_any_matcher_may_match SYNTAX: 1 only when grep reports no match.
_bdw_any_matcher_may_match() {
  local rc=0
  echo "$1" | grep -qE "$_BDW_ANY_MATCHER_RE" || rc=$?
  [ "$rc" -ne 1 ]
}

bash_command_appears_to_write() {
  local raw="$1" cmd operators
  [ -z "$raw" ] && return 1
  # KAN-178 L1: without one of the pre-check literals no matcher below can
  # match, so answer without starting a process (_lib-gate-prefilter.sh).
  if declare -F gate_bash_write_may_act >/dev/null 2>&1; then
    gate_bash_write_may_act "$raw" || return 1
  fi
  local _BDW_VALID="${_BDW_VALID:-}"
  _bdw_valid_for "$raw"
  _bdw_scrub_to cmd syntax "$raw"
  _bdw_scrub_to operators operators "$raw"

  # Segment-aware (apexyard#886/#926 round 5) — see
  # _bdw_match_redirection_any_segment for why matching the WHOLE, unsplit
  # command here (as this used to) missed `|`/`||`-adjacent redirects
  # (`false ||> file`, `echo x |> file`).
  #
  # Keep this list in step with _bdw_detects_other_write (#1414). A family
  # added here and not there reopens the sed `w` decoy gap for it.
  _bdw_match_redirection_any_segment "$operators" && return 0
  # KAN-178 L1b: no part of the union matches, so no matcher below can.
  # Keep _BDW_ANY_MATCHER_PARTS, and _GP_WRITE_WORDS in _lib-gate-prefilter.sh,
  # in step with this list. test_kan178_prefilter_drift.sh fails when a
  # matcher here has no test case that it matches and both pre-checks pass.
  # It also pins this file: any edit here fails it until someone checks the
  # pre-check lists and updates the pin.
  _bdw_any_matcher_may_match "$cmd" || return 1
  _bdw_match_tee             "$cmd" && return 0
  _bdw_match_sed_inplace     "$cmd" && return 0
  _bdw_match_sed_write       "$cmd" && return 0
  _bdw_match_awk_inplace     "$cmd" && return 0
  _bdw_match_file_movers     "$cmd" && return 0
  _bdw_match_tar_extract     "$cmd" && return 0
  _bdw_match_curl_output     "$cmd" && return 0
  _bdw_match_wget_output     "$cmd" && return 0
  _bdw_match_git_log_diff_output "$cmd" && return 0
  _bdw_match_sort_output     "$cmd" && return 0
  _bdw_match_yq_inplace      "$cmd" && return 0
  _bdw_match_python_dash_c   "$cmd" && return 0
  _bdw_match_python_heredoc  "$cmd" && return 0
  _bdw_match_node_dash_e     "$cmd" && return 0
  _bdw_match_node_heredoc    "$cmd" && return 0
  _bdw_match_ruby_dash_e     "$cmd" && return 0
  _bdw_match_ruby_heredoc    "$cmd" && return 0
  _bdw_match_perl_dash_e     "$cmd" && return 0
  _bdw_match_php_dash_r      "$cmd" && return 0
  _bdw_match_script_runner   "$cmd" && return 0

  # sed scripts and inline interpreter programs are executed by their own
  # tools. Their source is quoted shell data, so inspect it only after the
  # scrubbed command identifies the actual executable and option.
  if [ "$cmd" != "$raw" ]; then
    _bdw_quoted_source_write "$cmd" "$raw" && return 0
  fi

  return 1
}

_bdw_quoted_source_write() {
  local syntax="$1" raw="$2"
  if printf '%s' "$syntax" | grep -qE '(^|[;&|()[:space:]])sed[[:space:]]'; then
    _bdw_match_sed_write "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE "$_BDW_PYTHON_DASH_C_RE"; then
    _bdw_match_python_dash_c "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE "${_BDW_PYTHON_BIN}[[:space:]]+(-[[:space:]]+)?<<"; then
    _bdw_match_python_heredoc "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bnode[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'; then
    _bdw_match_node_dash_e "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bnode[[:space:]]*<<'; then
    _bdw_match_node_heredoc "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bruby[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'; then
    _bdw_match_ruby_dash_e "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bruby[[:space:]]*<<'; then
    _bdw_match_ruby_heredoc "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bperl[[:space:]]+(-[^e]*[[:space:]]+)?-e\b'; then
    _bdw_match_perl_dash_e "$raw" && return 0
  fi
  if printf '%s' "$syntax" | grep -qE '\bphp[[:space:]]+(-[^r]*[[:space:]]+)?-r\b'; then
    _bdw_match_php_dash_r "$raw" && return 0
  fi
  return 1
}

# ------------------------------------------------------------------------------
# Public: bash_command_is_deletion_only COMMAND
#
# Returns 0 when the ONLY write-like pattern in the command is `rm` — i.e. the
# command removes files but does NOT add or mutate tracked content via redirect,
# tee, cp/mv, sed -i, interpreters, archive extraction, network writes, etc.
#
# Used by require-active-ticket.sh to exempt bare `rm` calls from the ticket
# gate: deleting a file does not add source content to the repo, so requiring a
# ticket for it is over-blocking.
#
# Returns 0 (deletion only), 1 (content-writing detected or not an rm command).
# ------------------------------------------------------------------------------
bash_command_is_deletion_only() {
  local raw="$1" cmd operators
  [ -z "$raw" ] && return 1
  local _BDW_VALID="${_BDW_VALID:-}"
  _bdw_valid_for "$raw"
  _bdw_scrub_to cmd syntax "$raw"
  _bdw_scrub_to operators operators "$raw"

  # Must match _bdw_match_file_movers (covers rm / cp / mv / dd / install).
  _bdw_match_file_movers "$cmd" || return 1

  # cp, mv, dd, install all write content — not deletion-only.
  if echo "$cmd" | grep -qE '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv|dd|install)([[:space:]]|$)'; then
    return 1
  fi

  # Any other content-writing pattern alongside rm → not deletion-only.
  # Segment-aware (apexyard#886/#926 round 5) — same reasoning as
  # bash_command_appears_to_write: matching the whole, unsplit command
  # here would miss `rm x; false ||> src/app.ts` (a real write hiding
  # behind a `|`/`||`-adjacent redirect), wrongly classifying it as
  # deletion-only and exempting it from the ticket gate.
  _bdw_match_redirection_any_segment "$operators" && return 1
  _bdw_match_tee            "$cmd" && return 1
  _bdw_match_sed_inplace    "$cmd" && return 1
  _bdw_match_sed_write      "$cmd" && return 1
  _bdw_match_awk_inplace    "$cmd" && return 1
  _bdw_match_tar_extract    "$cmd" && return 1
  _bdw_match_curl_output    "$cmd" && return 1
  _bdw_match_wget_output    "$cmd" && return 1
  _bdw_match_git_log_diff_output "$cmd" && return 1
  _bdw_match_sort_output    "$cmd" && return 1
  _bdw_match_yq_inplace     "$cmd" && return 1
  _bdw_match_python_dash_c  "$cmd" && return 1
  _bdw_match_python_heredoc "$cmd" && return 1
  _bdw_match_node_dash_e    "$cmd" && return 1
  _bdw_match_node_heredoc   "$cmd" && return 1
  _bdw_match_ruby_dash_e    "$cmd" && return 1
  _bdw_match_ruby_heredoc   "$cmd" && return 1
  _bdw_match_perl_dash_e    "$cmd" && return 1
  _bdw_match_php_dash_r     "$cmd" && return 1
  _bdw_match_script_runner  "$cmd" && return 1
  if [ "$cmd" != "$raw" ]; then
    _bdw_quoted_source_write "$cmd" "$raw" && return 1
  fi

  # Only rm matched — deletion-only operation.
  return 0
}

# ------------------------------------------------------------------------------
# Public: bash_extract_write_target COMMAND
#
# Best-effort extraction of the target path from a write command.
# Echoes the target path on success, empty string on failure.
#
# Handles:
#   - cmd > /path/to/file        → /path/to/file
#   - cmd >> /path/to/file       → /path/to/file
#   - tee /path/to/file          → /path/to/file
#   - sed -i 's/.../.../' /path  → /path
#   - cp src /path/to/dst        → /path/to/dst (#153)
#   - mv src /path/to/dst        → /path/to/dst (#153)
#   - curl -o /path URL          → /path        (#153)
#   - wget -O /path URL          → /path        (#153)
#   - cmd <> /path/to/file       → /path/to/file (read-write open, #931)
#   - cmd >& /path/to/file       → /path/to/file (#1414)
#
# Does NOT handle (returns empty):
#   - sed `w` / `W` targets (#1414). bash_extract_write_targets reads
#     them from the whole command, and only when no sed -i edit is present.
#   - python/node/ruby/perl/php with embedded path
#   - go run / deno / bun (script-runner categorical)
#   - cmd with multiple redirects
#   - paths constructed from variables
#   - tar -x (target is a directory, often implicit)
#   - `cmd >(subshell)` / `cmd <(subshell)` process substitution: NOT a
#     target at all (correctly excluded, #931 — see the leading-`(`
#     exclusion note on _bdw_match_redirection above), so this returns
#     empty for `diff a >(sort)` rather than fabricating `(sort)`.
# ------------------------------------------------------------------------------
bash_extract_write_target() {
  local cmd="$1" syntax="${2:-$1}"
  [ -z "$cmd" ] && return 0
  local _BDW_VALID="${_BDW_VALID:-}"
  _bdw_valid_for "$cmd"$'\n'"$syntax"

  # Output redirection: capture the first target after >, >>, &>, &>>, >|,
  # >>|, or <>. Strip leading number/ampersand for cases like `2> file` /
  # `&> file`.
  #
  # (^|[^|<&]) — see the identical note on _bdw_match_redirection above
  # (apexyard#886/#926): a command that BEGINS with `>` (e.g. the second
  # half of `echo a > /tmp/ok;> .gitignore` once split on `;`) has no
  # character before the `>`, so the un-anchored `[^|<&]>...` silently
  # failed to match at position 0. Anchoring on start-of-string closes
  # that hole without loosening the `2>&1` / heredoc exclusions.
  #
  # `&>>?` and the trailing `\|?` (apexyard#886/#926 round 3) extend the
  # same anchored pattern to the full write-redirect operator set — see
  # the comment on _bdw_match_redirection for why `&>` can't collide with
  # `2>&1`/`>&2` fd-dup exclusion. The strip sed's `[^>]*` prefix already
  # swallows a leading `&` the same way it swallows a leading digit or
  # space, so no separate strip pattern is needed for `&>`/`&>>`; the
  # trailing `\|?` addition handles `>|`/`>>|`.
  #
  # `[[:space:]]*` (apexyard#886/#926 round 4): whitespace between the
  # operator and the target is optional in real bash (`echo hi>file`,
  # `2>file`, `>>file`, `>|file`, `&>file` are all valid writes) — see the
  # matching note on _bdw_match_redirection for why this doesn't loosen
  # the fd-dup exclusion (the target class still rejects a leading `&`).
  #
  # `[0-9]*<>` (apexyard#886/#931 round 6): the new read-write-open
  # alternative. The strip sed below (`^[^>]*>>?\|?[[:space:]]*`) already
  # handles it correctly with NO changes — `[^>]*` greedily consumes the
  # leading `<` (and any fd digit) up to the FIRST `>`, exactly the same
  # way it already consumes a leading `&` or digit for `&>`/`2>`, so
  # `<>file` strips down to `file` for free. The leading-`(` exclusion on
  # the target class (apexyard#931, same round) also applies here,
  # unchanged, for `diff a >(sort)` → no target.
  #
  # The pattern and the strip now come from _BDW_REDIRECT_RE and
  # _BDW_REDIRECT_STRIP, shared with the matcher and the per-segment
  # extractor (#1414, which also adds the `>&word` form).
  local target=""
  # KAN-266: each branch below is guarded by a literal that its first grep
  # needs, so a branch that cannot match starts no process.
  _bdw_lits_absent "$cmd" '>' || target=$(echo "$cmd" | grep -oE "$_BDW_REDIRECT_RE" \
                | head -n 1 \
                | sed -E "$_BDW_REDIRECT_STRIP")
  if [ -n "$target" ]; then
    target="${target%\"}"; target="${target#\"}"
    target="${target%\'}"; target="${target#\'}"
    echo "$target"
    return 0
  fi

  # tee: capture the first non-flag argument after `tee`.
  if ! _bdw_lits_absent "$syntax" tee && echo "$syntax" | grep -qE '\btee\b'; then
    target=$(echo "$cmd" | grep -oE '\btee\b[[:space:]]+(-[^[:space:]]+[[:space:]]+)*[^[:space:]&|;]+' \
                  | head -n 1 \
                  | sed -E 's/^tee[[:space:]]+(-[^[:space:]]+[[:space:]]+)*//')
    if [ -n "$target" ]; then
      target="${target%\"}"; target="${target#\"}"
      target="${target%\'}"; target="${target#\'}"
      echo "$target"
      return 0
    fi
  fi

  # sed -i: capture the file argument (last positional after the script).
  # The trigger shares _BDW_SED_INPLACE_RE with the matcher, so the
  # grouped and long spellings (#1414) reach this extraction too.
  if ! _bdw_lits_absent "$cmd" sed && echo "$cmd" | grep -qE "$_BDW_SED_INPLACE_RE"; then
    target=$(echo "$cmd" | sed -E "s/.*'[^']*'[[:space:]]+([^[:space:]&|;]+).*/\1/")
    if echo "$target" | grep -qE '^[A-Za-z0-9./_~-]+$'; then
      echo "$target"
      return 0
    fi
  fi

  # curl -o / --output: capture the path argument (#153).
  if ! _bdw_lits_absent "$cmd" curl && echo "$cmd" | grep -qE '\bcurl\b[^|;&]*(--output\b|-o\b)'; then
    target=$(echo "$cmd" | grep -oE '(--output|-o)[[:space:]]+[^[:space:]&|;]+' \
                  | head -n 1 \
                  | sed -E 's/^(--output|-o)[[:space:]]+//')
    if [ -n "$target" ]; then
      target="${target%\"}"; target="${target#\"}"
      target="${target%\'}"; target="${target#\'}"
      echo "$target"
      return 0
    fi
  fi

  # wget -O / --output-document: same idea (#153).
  if ! _bdw_lits_absent "$cmd" wget && echo "$cmd" | grep -qE '\bwget\b[^|;&]*(--output-document\b|-O\b)'; then
    target=$(echo "$cmd" | grep -oE '(--output-document|-O)[[:space:]]+[^[:space:]&|;]+' \
                  | head -n 1 \
                  | sed -E 's/^(--output-document|-O)[[:space:]]+//')
    if [ -n "$target" ]; then
      target="${target%\"}"; target="${target#\"}"
      target="${target%\'}"; target="${target#\'}"
      echo "$target"
      return 0
    fi
  fi

  # git log|diff --output / --output= (#1480).
  # Pass the pattern with -e so BSD grep does not eat `--output=…` as a flag.
  if _bdw_match_git_log_diff_output "$cmd"; then
    target=$(echo "$cmd" | grep -oE -e '--output=[^[:space:]&|;]+' -e '--output[[:space:]]+[^[:space:]&|;]+' \
                  | head -n 1 \
                  | sed -E 's/^--output(=|[[:space:]]+)//')
    if [ -n "$target" ]; then
      target=$(_bdw_strip_quotes "$target")
      echo "$target"
      return 0
    fi
  fi

  # sort -o / -uo / -oFILE / --output (#1480).
  if _bdw_match_sort_output "$cmd"; then
    target=$(echo "$cmd" | grep -oE \
                  -e '-[A-Za-z0-9]*o[A-Za-z0-9]*[[:space:]]+[^[:space:]&|;]+' \
                  -e '-o[^[:space:]=][^[:space:]&|;]*' \
                  -e '--output=[^[:space:]&|;]+' \
                  -e '--output[[:space:]]+[^[:space:]&|;]+' \
                  | head -n 1 \
                  | sed -E 's/^(-[A-Za-z0-9]*o[A-Za-z0-9]*[[:space:]]+|-o|--output(=|[[:space:]]+))//')
    if [ -n "$target" ]; then
      target=$(_bdw_strip_quotes "$target")
      echo "$target"
      return 0
    fi
  fi

  # yq -i / --inplace: last path-like positional (#1480).
  if _bdw_match_yq_inplace "$cmd"; then
    local seg
    seg=$(echo "$cmd" | sed -E 's/[[:space:]]*[|;&].*$//')
    target=$(echo "$seg" | awk '{print $NF}')
    if [ -n "$target" ] && ! echo "$target" | grep -qE '^-'; then
      target=$(_bdw_strip_quotes "$target")
      if echo "$target" | grep -qE '^[A-Za-z0-9./_~-]+$'; then
        echo "$target"
        return 0
      fi
    fi
  fi

  # cp / mv: target is the LAST positional argument (#153).
  # Approximate: tokenise on whitespace, strip pipeline tail, take the last
  # non-flag token. Skip this for `git rm`/`git mv` (subcommands).
  if ! _bdw_lits_absent "$cmd" cp mv \
     && echo "$cmd" | grep -qE '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv)([[:space:]]|$)' \
     && ! echo "$cmd" | grep -qE '^[[:space:]]*git[[:space:]]+(rm|mv)\b'; then
    # Strip everything after a pipeline / list separator to focus on this segment.
    local seg
    seg=$(echo "$cmd" | sed -E 's/[[:space:]]*[|;&].*$//')
    # Take the last whitespace-delimited token of the segment.
    target=$(echo "$seg" | awk '{print $NF}')
    # Reject if it looks like a flag.
    if [ -n "$target" ] && ! echo "$target" | grep -qE '^-'; then
      target="${target%\"}"; target="${target#\"}"
      target="${target%\'}"; target="${target#\'}"
      echo "$target"
      return 0
    fi
  fi

  # No target extractable.
  return 0
}

# ------------------------------------------------------------------------------
# Internal: _bdw_strip_quotes ARG — trim one layer of matching quotes.
# ------------------------------------------------------------------------------
_bdw_strip_quotes() {
  local t="$1"
  t="${t%\"}"; t="${t#\"}"
  t="${t%\'}"; t="${t#\'}"
  printf '%s\n' "$t"
}

# Recover a cp/mv destination before an output redirect. The ordinary
# single-target extractor sees the redirect first and would return only its
# exempt target (#1416). Return empty when the destination is uncertain.
_bdw_cp_mv_target_before_redirect() {
  local seg="$1" syntax="$2" prefix target
  # KAN-266: both tests below must pass, and neither has a side effect, so
  # the `>` test runs first. The grep needs `cp` or `mv` in SYNTAX.
  case "$seg" in *'>'*) ;; *) return 0 ;; esac
  _bdw_lits_absent "$syntax" cp mv && return 0
  printf '%s' "$syntax" | grep -qE '(^|[;&|()[:space:]])(cp|mv)[[:space:]]' || return 0
  prefix="${seg%%>*}"
  prefix="${prefix%&}"
  prefix=$(printf '%s' "$prefix" | sed -E 's/[[:space:]]+[0-9]+$//')
  target=$(bash_extract_write_target "$prefix" "$syntax")
  printf '%s' "$target" | grep -qE '^[A-Za-z0-9./_~-]+$' || return 0
  printf '%s\n' "$target"
}

# ------------------------------------------------------------------------------
# Internal: _bdw_targets_from_segment SEGMENT
#
# Extracts ALL write targets from a single command segment (a segment is
# one command with no top-level &&, ||, ;, | separators — see
# bash_extract_write_targets below for how segments are produced).
#
# Unlike bash_extract_write_target's single-shot "first match wins" walk,
# this captures EVERY redirection and EVERY tee operand in the segment
# (both families support naming more than one target: `cmd > a 2> b`,
# `tee a b c`), then falls back to bash_extract_write_target for the
# remaining single-target families (sed -i, cp/mv, curl -o, wget -O) —
# correct here because a segment is one command invocation, so "first
# match" and "only match" coincide for those families.
# ------------------------------------------------------------------------------
_bdw_targets_from_segment() {
  local seg="$1" syntax="${2:-$1}"
  local line target tee_tail

  # ALL redirection targets in this segment (not just the first) — covers
  # every write-redirect operator: >, >>, >|, >>|, &>, &>>, and n>/n>> (an
  # fd-numbered redirect, e.g. `2> err.log`, IS a write to err.log).
  #
  # (^|[^|<&]) — apexyard#886/#926 (Hakim security review, PR #926): a
  # segment produced by bash_extract_write_targets' top-level split can
  # itself BEGIN with `>` — e.g. splitting `echo a > /tmp/ok;> .gitignore`
  # on `;` yields a second segment of `> .gitignore`. The un-anchored
  # `[^|<&]>...` requires a character before `>` to exist, so it silently
  # dropped every no-space-after-separator redirection (`;>`, `&&>`, `|>`,
  # `||>`). Anchoring on start-of-segment closes that hole while leaving
  # the `2>&1` / heredoc exclusions untouched (neither begins a segment
  # with a bare `>`).
  #
  # `&>>?` and the trailing `\|?` (apexyard#886/#926 round 3): Hakim's
  # adversarial re-hunt found this pattern still missed `&>`/`&>>`
  # (redirect-both-streams) and `>|`/`>>|` (force-clobber) — both real
  # destructive writes. `&>` is unambiguous against `2>&1`/`>&2` fd-dup
  # because the `&` precedes the `>` here, never follows it. `>|`/`>>|`
  # need the SEGMENT to still contain the literal `|` — see
  # bash_extract_write_targets' clobber-protection step, which shields
  # these operators from the later bare-`|` (pipe) split.
  #
  # `[[:space:]]*` (apexyard#886/#926 round 4): a FOURTH re-hunt found the
  # mandatory whitespace after the operator was itself a bypass — bash
  # accepts zero whitespace (`echo hi>file`, `2>file`, `&>file`, `>|file`
  # are all real writes). Relaxed to optional; the target class
  # `[^[:space:]&|;]+` still rejects a leading `&`, so `2>&1`/`>&2`
  # (fd-dup) stay correctly unmatched regardless of spacing.
  #
  # `[0-9]*<>` and the leading-`(` target exclusion (apexyard#886/#931
  # round 6): same two additions as _bdw_match_redirection and
  # bash_extract_write_target above — `<>` (read-write open) is now a
  # recognised operator (the unchanged strip-sed already handles it, since
  # `[^>]*` swallows the leading `<`/digit the same way it swallows a
  # leading `&`), and a leading `(` after the operator is excluded so
  # `diff a >(sort)` (process substitution) no longer contributes the
  # bogus target `(sort)`.
  #
  # `>&word` (#1414): the shared _BDW_REDIRECT_RE / _BDW_REDIRECT_STRIP
  # pair now carries this form for all three users of the pattern.
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    target=$(printf '%s\n' "$line" | sed -E "$_BDW_REDIRECT_STRIP")
    [ -n "$target" ] && _bdw_strip_quotes "$target"
  done 2>/dev/null <<BDW_REDIRECTS
$(printf '%s\n' "$seg" | grep -oE "$_BDW_REDIRECT_RE")
BDW_REDIRECTS

  _bdw_cp_mv_target_before_redirect "$seg" "$syntax"

  _bdw_tee_operands "$seg" "$syntax"

  # sed -i / cp / mv / curl -o / wget -O: single-target families. Reusing
  # the existing single-shot extractor on just THIS segment is correct —
  # a segment is one command, so "first match in the segment" IS "the
  # match". (This may re-emit a redirection/tee target already captured
  # above; bash_extract_write_targets dedupes the combined output.)
  target=$(bash_extract_write_target "$seg" "$syntax")
  [ -n "$target" ] && printf '%s\n' "$target"
}

# _bdw_tee_operands SEGMENT SYNTAX: echo every tee operand of SEGMENT, one
# per line. Moved out of _bdw_targets_from_segment unchanged (KAN-266), so
# the batched pass below runs the same code.
_bdw_tee_operands() {
  local seg="$1" syntax="${2:-$1}" target tee_tail
  # KAN-266: the grep below needs `tee` in SYNTAX.
  _bdw_lits_absent "$syntax" tee && return 0
  # ALL tee operands in this segment — `tee a b c` names three targets, not
  # one; the original single-target extractor only ever returned "a".
  #
  # NOTE: extraction deliberately uses grep (not sed) for the `\btee\b`
  # word-boundary match. BSD sed (macOS's default, non-GNU) silently does
  # NOT support `\b` in its regex engine — a `sed -E 's/^.*\btee\b.../'`
  # here would no-op on a stock Mac and this bug would ship invisible on
  # this exact platform. grep's `\b` support is fine (BSD grep is
  # GNU-compatible on this point); the strip-the-"tee"-token step below
  # uses plain anchored parameter expansion instead of sed, sidestepping
  # the incompatibility entirely.
  if printf '%s\n' "$syntax" | grep -qE '\btee\b'; then
    tee_tail=$(printf '%s\n' "$seg" | grep -oE '\btee\b[[:space:]].*' | head -n 1)
    tee_tail="${tee_tail#tee}"
    local skip_flags=1
    for target in $tee_tail; do
      if [ "$skip_flags" = "1" ] && printf '%s' "$target" | grep -qE '^-'; then
        continue
      fi
      skip_flags=0
      # Stop consuming tee's operand list once a redirection operator
      # token appears (Rex review, PR #926): `tee a b 2> err.log` — the
      # `2>` starts a shell redirect of tee's OWN stdout/stderr, not
      # another tee file argument. Without this, naive whitespace
      # word-splitting would emit the operator token itself (e.g. the
      # literal string "2>") as a spurious "target". Not a bypass either
      # way — the real redirect target ("err.log") is still independently
      # captured by the redirection-matching loop above, so this only
      # tightens the gate (fail-closed on a garbage path) rather than
      # missing anything.
      printf '%s' "$target" | grep -qE '^[0-9]*(>>?|<<?)' && break
      [ -n "$target" ] && _bdw_strip_quotes "$target"
    done
  fi
  return 0
}

# _bdw_lines_to ARRAY TEXT: split TEXT at newlines into ARRAY, with builtins
# only. A trailing newline ends the last line and adds no empty one.
_bdw_lines_to() {
  local __bl_t="$2" __bl_line
  eval "$1=()"
  while [ -n "$__bl_t" ]; do
    case "$__bl_t" in
      *$'\n'*)
        __bl_line=${__bl_t%%$'\n'*}
        __bl_t=${__bl_t#*$'\n'}
        ;;
      *)
        __bl_line=$__bl_t
        __bl_t=""
        ;;
    esac
    eval "$1[\${#$1[@]}]=\$__bl_line"
  done
}

# _bdw_targets_all_segments CMD (KAN-266)
#
# Prints what the old loop in bash_extract_write_targets printed, which ran
# _bdw_targets_from_segment on each segment of CMD with its syntax segment
# (syntax_segments, a local of the caller). It reads the same segments, and
# prints the same lines in the same order, with fewer processes:
#   - one grep finds every redirect match in every segment that holds a `>`.
#     grep -n numbers them by segment. grep reads each line on its own, so
#     the matches are those that the per-segment grep found.
#   - one sed strips every match. sed edits each line on its own.
#   - a segment whose first redirect match strips to a non-empty word skips
#     bash_extract_write_target. That call would take its redirect branch
#     and print the same word, which the caller's dedupe drops.
#   - the cp/mv, tee and single-target steps keep their code, behind the
#     literal guards.
# It returns 1 when a batched step fails or the counts disagree. The caller
# then runs the old loop.
_bdw_targets_all_segments() {
  local cmd="$1" seg syn line t first i j n nm out rc=0
  local -a segs=() gt=() gtix=() mseg=() matches=() strips=()
  [ "${_BDW_VALID:-0}" = 1 ] && ! shopt -q xpg_echo || return 1
  while IFS= read -r seg; do
    segs[${#segs[@]}]=$seg
  done <<BDW_COMMAND_SEGMENTS
$(_bdw_split_top_level "$cmd")
BDW_COMMAND_SEGMENTS
  n=${#segs[@]}
  [ "$n" -gt 0 ] || return 1
  i=0
  while [ "$i" -lt "$n" ]; do
    case "${segs[i]}" in
      *'>'*)
        gt[${#gt[@]}]=${segs[i]}
        gtix[${#gtix[@]}]=$i
        ;;
    esac
    i=$((i + 1))
  done
  if [ "${#gt[@]}" -gt 0 ]; then
    out=$(printf '%s\n' "${gt[@]}" | grep -noE "$_BDW_REDIRECT_RE") || rc=$?
    [ "$rc" -le 1 ] || return 1
    _bdw_lines_to matches "$out"
    nm=${#matches[@]}
    j=0
    while [ "$j" -lt "$nm" ]; do
      line=${matches[j]}
      case "$line" in
        [0-9]*:*) ;;
        *) return 1 ;;
      esac
      i=${line%%:*}
      case "$i" in
        *[!0-9]*) return 1 ;;
      esac
      [ "$i" -ge 1 ] && [ "$i" -le "${#gt[@]}" ] || return 1
      mseg[j]=${gtix[i - 1]}
      matches[j]=${line#*:}
      j=$((j + 1))
    done
    if [ "$nm" -gt 0 ]; then
      out=$(printf '%s\n' "${matches[@]}" | sed -E "$_BDW_REDIRECT_STRIP") || return 1
      _bdw_lines_to strips "$out"
      [ "${#strips[@]}" -eq "$nm" ] || return 1
    fi
  fi
  nm=${#mseg[@]}
  j=0
  i=0
  while [ "$i" -lt "$n" ]; do
    seg=${segs[i]}
    # _bdw_targets_from_segment read an empty syntax segment as SEGMENT.
    syn="${syntax_segments[i]:-}"
    [ -n "$syn" ] || syn=$seg
    if [ -n "$seg" ]; then
      first=""
      while [ "$j" -lt "$nm" ] && [ "${mseg[j]}" -eq "$i" ]; do
        t=${strips[j]}
        [ "$j" -eq 0 ] || [ "${mseg[j - 1]}" -ne "$i" ] && first=$t
        [ -n "$t" ] && _bdw_strip_quotes "$t"
        j=$((j + 1))
      done
      _bdw_cp_mv_target_before_redirect "$seg" "$syn"
      _bdw_tee_operands "$seg" "$syn"
      # With no non-empty first match, the redirect branch of that call
      # prints nothing, and each other branch needs one of these literals.
      if [ -z "$first" ] \
         && ! _bdw_lits_absent "$seg"$'\n'"$syn" tee sed curl wget --output sort yq cp mv; then
        t=$(bash_extract_write_target "$seg" "$syn")
        [ -n "$t" ] && printf '%s\n' "$t"
      fi
    fi
    i=$((i + 1))
  done
  return 0
}

# ------------------------------------------------------------------------------
# Public: bash_extract_write_targets COMMAND
#
# See the header comment block at the top of this file for the contract.
# Returns via stdout (one target per line); no meaningful exit-code
# contract beyond "ran".  An empty COMMAND or a command with zero
# extractable targets produces no output at all — callers must treat
# "nothing on stdout" as the same fail-closed/categorical case that empty
# bash_extract_write_target output signals today.
#
# Segmentation is delegated to _bdw_split_top_level (apexyard#886/#926
# round 5) — the SAME function bash_command_appears_to_write's
# _bdw_match_redirection_any_segment uses, so detection and extraction
# share one source of truth for "where does one command end and the next
# begin" and can't drift apart again.
# ------------------------------------------------------------------------------
bash_extract_write_targets() {
  # $2 = "all": always emit sed `w` targets, never hold them back. The
  # migration gate passes it, because it exits 0 on an empty list and so
  # needs every named target (#1502, review of PR #1516).
  local raw="$1" mode="${2:-}" cmd sed_cmd syntax
  local -a syntax_segments=()
  [ -z "$raw" ] && return 0
  local _BDW_VALID="${_BDW_VALID:-}"
  _bdw_valid_for "$raw"
  bash_command_appears_to_write "$raw" || return 0
  _bdw_scrub_to cmd operators "$raw"
  _bdw_scrub_to syntax syntax "$raw"
  sed_cmd="$cmd"
  if printf '%s' "$syntax" | grep -qE '(^|[;&|()[:space:]])sed[[:space:]]'; then
    sed_cmd="$raw"
  fi

  local seg _bdw_syn_read=0
  while IFS= read -r seg; do
    _bdw_syn_read=1
    syntax_segments+=("$seg")
  # 2>/dev/null silences only the here-doc setup error on this loop; the
  # loop body only appends to an array and writes nothing to stderr.
  done 2>/dev/null <<BDW_SYNTAX_SEGMENTS
$(_bdw_split_top_level "$syntax")
BDW_SYNTAX_SEGMENTS
  # Here-doc failed: the segment pass cannot name targets. Skip it, but
  # still reach the sed `w` block below, which reads no here-doc. A caller
  # that already saw a write fails closed on the list it gets (#1502).
  local seg_targets=""
  [ "$_bdw_syn_read" -eq 1 ] && seg_targets=$(
    # KAN-266: the batched pass prints what the loop below prints. It
    # returns 1 before it prints anything when it cannot run.
    _bdw_targets_all_segments "$cmd" 2>/dev/null && exit 0
    local index=0
    while IFS= read -r seg; do
      local syntax_seg="${syntax_segments[index]:-}"
      index=$((index + 1))
      [ -z "$seg" ] && continue
      _bdw_targets_from_segment "$seg" "$syntax_seg"
    done 2>/dev/null <<BDW_COMMAND_SEGMENTS
$(_bdw_split_top_level "$cmd")
BDW_COMMAND_SEGMENTS
  )
  {
    [ -n "$seg_targets" ] && printf '%s\n' "$seg_targets"
    # sed `w` targets come from the WHOLE command (#1414). The segment
    # split above breaks `sed -n 'p;w out' f` at the `;` inside the
    # script, so no single segment holds both `sed` and `w out`.
    #
    # They are held back in one case: the segment pass found no target,
    # and another write family fired. Then require-active-ticket.sh sees
    # an empty list and fails closed, as it did before #1414. A lone `w`
    # target such as `/dev/stdout` is exempt, and it would turn that closed
    # gate into a pass. require-migration-ticket.sh passes "all", so it
    # always judges the `w` files (#1502). Examples
    # that stay blocked by the ticket gate this way:
    #   sed -i "s/a/b/w /dev/stdout" src/app.ts
    #   awk -i inplace 1 src/app.ts; sed -n 'w /tmp/x' in.txt
    #   python3 -c '...' ; sed -n 'w /dev/null' in.txt
    # When the list is not empty, the `w` targets are added. An extra
    # target can only add a reason to block, because the gate requires
    # every target to pass.
    if [ "$mode" = all ] || [ -n "$seg_targets" ] || ! _bdw_detects_other_write "$cmd"; then
      _bdw_sed_write_targets "$sed_cmd"
    fi
  } | awk '!seen[$0]++' | {
    if declare -F unmask_bash_command_operators >/dev/null 2>&1; then
      unmask_bash_command_operators
    else
      cat
    fi
  }
}

# Public: report a write family whose destination cannot be named. This is
# independent of the extracted redirect list: an exempt redirect must not
# hide a sibling inline edit or interpreter write (#1416).
bash_command_has_unextractable_write() {
  local raw="$1" syntax operators sed_target yq_target segment index
  local -a syntax_segments=() operator_segments=()
  [ -n "$raw" ] || return 1
  local _BDW_VALID="${_BDW_VALID:-}"
  _bdw_valid_for "$raw"
  _bdw_scrub_to syntax syntax "$raw"
  _bdw_scrub_to operators operators "$raw"

  _bdw_match_awk_inplace "$syntax" && return 0
  _bdw_match_tar_extract "$syntax" && return 0
  _bdw_match_script_runner "$syntax" && return 0
  # The presence matchers accept these equals forms, but the target
  # extractors accept only a separate path word.
  if printf '%s' "$syntax" | grep -qE '\b(curl[[:space:]][^|;&]*--output=|wget[[:space:]][^|;&]*--output-document=)'; then
    return 0
  fi
  if printf '%s' "$syntax" | grep -qE '(^|[;&|()[:space:]])(dd|install)[[:space:]]'; then
    return 0
  fi
  # yq -i with no extractable file path is unextractable (#1480).
  if _bdw_match_yq_inplace "$syntax"; then
    yq_target=$(bash_extract_write_target "$syntax")
    printf '%s' "$yq_target" | grep -qE '^[A-Za-z0-9./_~-]+$' || return 0
  fi
  local _bdw_syn_read=0 _bdw_op_read=0
  while IFS= read -r segment; do
    _bdw_syn_read=1
    syntax_segments+=("$segment")
  done 2>/dev/null <<BDW_SYNTAX_SEGMENTS
$(_bdw_split_top_level "$syntax")
BDW_SYNTAX_SEGMENTS
  # Here-doc failed: cannot decide extractability. Fail closed (#1502).
  [ "$_bdw_syn_read" -eq 0 ] && return 0
  while IFS= read -r segment; do
    _bdw_op_read=1
    operator_segments+=("$segment")
  done 2>/dev/null <<BDW_OPERATOR_SEGMENTS
$(_bdw_split_top_level "$operators")
BDW_OPERATOR_SEGMENTS
  [ "$_bdw_op_read" -eq 0 ] && return 0
  [ "${#syntax_segments[@]}" -eq "${#operator_segments[@]}" ] || return 0
  for ((index=0; index<${#syntax_segments[@]}; index++)); do
    # KAN-266: the two greps need `cp` or `mv`, and `>`.
    if ! _bdw_lits_absent "${syntax_segments[index]}" cp mv \
        && ! _bdw_lits_absent "${operator_segments[index]}" '>' \
        && printf '%s' "${syntax_segments[index]}" | grep -qE '(^|[;&|()[:space:]])(cp|mv)[[:space:]]' \
        && printf '%s' "${operator_segments[index]}" | grep -q '>'; then
      [ -n "$(_bdw_cp_mv_target_before_redirect "${operator_segments[index]}" "${syntax_segments[index]}")" ] || return 0
    fi
    if _bdw_match_sed_inplace "${syntax_segments[index]}"; then
      # A redirect target or a quoted argument in a sibling command is not
      # evidence that this sed edit has an extractable file operand.
      sed_target=$(printf '%s' "${operator_segments[index]}" \
        | sed -nE "s/.*'[^']*'[[:space:]]+([^[:space:]&|;<>]+).*/\1/p" | head -1)
      printf '%s' "$sed_target" | grep -qE '^[A-Za-z0-9./_~-]+$' || return 0
    fi
  done
  if printf '%s' "$syntax" | grep -qE '(^|[;&|()[:space:]])sed[[:space:]]' \
      && _bdw_match_sed_write "$raw"; then
    [ -n "$(_bdw_sed_write_targets "$operators")" ] || return 0
  fi
  _bdw_quoted_source_write "$syntax" "$raw" || return 1
  # sed w with a named target is handled above; the remaining matches are
  # inline programs and heredoc-fed interpreters with unknown destinations.
  if printf '%s' "$syntax" | grep -qE "${_BDW_PYTHON_BIN}[[:space:]]|\b(node|ruby|perl|php)[[:space:]]"; then
    return 0
  fi
  return 1
}

# ------------------------------------------------------------------------------
# Internal: _bdw_detects_other_write COMMAND
#
# Returns 0 when any write family other than the sed `w` matcher fires on
# COMMAND (#1414). It mirrors bash_command_appears_to_write, with two
# differences. It leaves out _bdw_match_sed_write. It counts rm only when
# a content-writing mover (cp, mv, dd, install) is also present, the same
# rule bash_command_is_deletion_only uses. So `rm x; sed -n 'w /tmp/y' f`
# still gets its `w` target and passes, as `rm x` alone does.
# ------------------------------------------------------------------------------
_bdw_detects_other_write() {
  local c="$1"
  _bdw_match_redirection_any_segment "$c" && return 0
  _bdw_match_tee             "$c" && return 0
  _bdw_match_sed_inplace     "$c" && return 0
  _bdw_match_awk_inplace     "$c" && return 0
  if _bdw_match_file_movers "$c" \
     && echo "$c" | grep -qE '(^|[;&|(]|&&|\|\|)[[:space:]]*(cp|mv|dd|install)([[:space:]]|$)'; then
    return 0
  fi
  _bdw_match_tar_extract     "$c" && return 0
  _bdw_match_curl_output     "$c" && return 0
  _bdw_match_wget_output     "$c" && return 0
  _bdw_match_git_log_diff_output "$c" && return 0
  _bdw_match_sort_output     "$c" && return 0
  _bdw_match_yq_inplace      "$c" && return 0
  _bdw_match_python_dash_c   "$c" && return 0
  _bdw_match_python_heredoc  "$c" && return 0
  _bdw_match_node_dash_e     "$c" && return 0
  _bdw_match_node_heredoc    "$c" && return 0
  _bdw_match_ruby_dash_e     "$c" && return 0
  _bdw_match_ruby_heredoc    "$c" && return 0
  _bdw_match_perl_dash_e     "$c" && return 0
  _bdw_match_php_dash_r      "$c" && return 0
  _bdw_match_script_runner   "$c" && return 0
  return 1
}
