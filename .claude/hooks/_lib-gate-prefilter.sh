#!/bin/bash
# _lib-gate-prefilter.sh: command-shape pre-checks that start no process
# (KAN-178, AgDR-9002).
#
# On Git for Windows each process start costs about half a second, and the
# always-run Bash gates used to start hundreds of processes for a plain
# `git status`. A pre-check answers one question from the raw command text
# with shell pattern matching only: can this check act on this command?
#
#   return 0  "may act": run the full check, exactly as before.
#   return 1  "cannot act": the full check is certain to find nothing.
#
# A pre-check returns 1 only when a literal that every matching path needs is
# absent from the raw command. The checks scan the raw text or a view that
# only blanks or masks bytes of it, so a literal missing from the raw text is
# missing from every view too. When in doubt a pre-check returns 0.
#
# Word literals are case-sensitive, as the greps they stand for are. A word
# must start the text or follow a byte that is not a word byte. The word-byte
# class is spelled out, so no locale collation can change it. A backslash
# anywhere disables the word rule, because the scrubbed view blanks an
# escaped byte, which can put a word boundary where the raw text has none.
#
# The arrays are assigned here on every source, so the environment cannot
# preset them.

[ -n "${_LIB_GATE_PREFILTER_SOURCED:-}" ] && return 0
_LIB_GATE_PREFILTER_SOURCED=1

# _gp_has_word TEXT WORD: 0 when WORD starts TEXT or follows a byte that is
# not a word byte. The end of WORD is not checked, which keeps it a superset.
# The bracket lists every word byte by name: no range, so no locale collation.
_gp_has_word() {
  case "$1" in
    "$2"*) return 0 ;;
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]"$2"*) return 0 ;;
  esac
  return 1
}

# _gp_heredoc_probe TEXT: 0 when bash can make a here-document that holds
# TEXT. _bdw_match_redirection_any_segment reports a write when it cannot
# (a full disk with a temp-file here-document, #1502). A pre-check must not
# answer for it then, so a failed probe means "may act".
_gp_heredoc_probe() {
  local _gp_line="" _gp_read=0
  while IFS= read -r _gp_line; do
    _gp_read=1
    break
  done 2>/dev/null <<GP_HEREDOC_PROBE
$1
GP_HEREDOC_PROBE
  [ "$_gp_read" -eq 1 ]
}

# --- Write detector (_lib-detect-bash-write.sh) -----------------------------
# Every matcher in bash_command_appears_to_write needs one of these: a `>`
# (every redirect form, including `<>` and `&>`), `--output` (git log/diff),
# or one of the command words below. A backslash also counts, see the header.
_GP_WRITE_ANYWHERE=('>' '\' '--output')
_GP_WRITE_WORDS=(tee sed awk cp mv rm dd install tar curl wget sort yq python node ruby perl php go deno bun)

# gate_bash_write_may_act COMMAND
gate_bash_write_may_act() {
  local s="$1" x
  for x in "${_GP_WRITE_ANYWHERE[@]}"; do
    case "$s" in
      *"$x"*) return 0 ;;
    esac
  done
  for x in "${_GP_WRITE_WORDS[@]}"; do
    _gp_has_word "$s" "$x" && return 0
  done
  _gp_heredoc_probe "$s" || return 0
  return 1
}
