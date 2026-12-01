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
# test_kan178_prefilter_drift.sh checks that a test case of each matcher
# passes this pre-check by a word, not by a `>` or a backslash. It also pins
# _lib-detect-bash-write.sh, so a new word in a matcher fails it too.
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

# --- Always-run Bash gates (dispatch-bash.sh, KAN-178 L6) -------------------
# gate_may_act GATE COMMAND HOOK_DIR REVIEW_ROOT
#   1 when GATE is certain to exit 0 with no output for a Bash payload whose
#   command is COMMAND, so the dispatcher can skip it. 0 ("may act") for
#   every other case, including a gate that is not listed here.
#
#   The dispatcher asks only when it parsed a non-empty command and the tool
#   name Bash from the payload. Each gate reads those same two values. A gate
#   that the dispatcher skips must find nothing to do on every path that can
#   print or block. Each case below names the literal that every such path
#   needs:
#     block-privileged-escalation.sh     sudo, --admin, push, --no-verify,
#                                        assume-role, activate-service-account
#     warn-isolated-build-risk.sh        /tmp, /var/folders, reset, clean,
#                                        checkout
#     block-ambient-tracker-repo.sh      issue or pr
#     require-orbit-slice-for-ticket.sh  create or `api repos/` (the gate's
#                                        own first test)
#     require-active-ticket.sh, require-migration-ticket.sh,
#     warn-review-marker-write.sh        a write literal
#                                        (gate_bash_write_may_act), with
#                                        _lib-detect-bash-write.sh in place
#     block-reviewer-repo-mutation.sh    git, and an armed review lock
#   Each gate with a literal list repeats it on a "gate_may_act literals:"
#   line beside its first test. test_kan178_prefilter_drift.sh checks that
#   the two lists match, and that a gate added to the case below is either
#   one of those gates or one of the three write gates. It also pins the
#   text of every gate listed below, so any edit to a gate fails it until
#   someone checks this case and updates the pin.
#   A backslash anywhere means "may act": a scan view can join a line
#   continuation, and echo can expand an escape when xpg_echo is on.
gate_may_act() {
  local gate="$1" s="$2" dir="$3" root="${4:-}" active legacy
  case "$s" in
    *'\'*) return 0 ;;
  esac
  case "$gate" in
    block-privileged-escalation.sh)
      case "$s" in
        *sudo*|*--admin*|*push*|*--no-verify*|*assume-role*|*activate-service-account*) return 0 ;;
      esac
      ;;
    warn-isolated-build-risk.sh)
      case "$s" in
        */tmp*|*/var/folders*|*reset*|*clean*|*checkout*) return 0 ;;
      esac
      ;;
    block-ambient-tracker-repo.sh)
      case "$s" in
        *issue*|*pr*) return 0 ;;
      esac
      ;;
    require-orbit-slice-for-ticket.sh)
      case "$s" in
        *create*|*'api repos/'*) return 0 ;;
      esac
      ;;
    require-active-ticket.sh|require-migration-ticket.sh|warn-review-marker-write.sh)
      # Without the detector library each gate takes another path.
      [ -f "$dir/_lib-detect-bash-write.sh" ] && [ -r "$dir/_lib-detect-bash-write.sh" ] || return 0
      gate_bash_write_may_act "$s" && return 0
      ;;
    block-reviewer-repo-mutation.sh)
      case "$s" in
        *git*) ;;
        *) return 1 ;;
      esac
      # The gate exits 0 with no output when neither its session marker nor
      # the legacy shared marker exists. It reads them under REVIEW_ROOT
      # only when REVIEW_ROOT/.claude/session is a directory.
      [ -n "$root" ] && [ -d "$root/.claude/session" ] || return 0
      legacy="$root/.claude/session/active-reviewer"
      if [ -f "$dir/_lib-review-markers.sh" ]; then
        [ -r "$dir/_lib-review-markers.sh" ] || return 0
        # shellcheck source=/dev/null
        . "$dir/_lib-review-markers.sh" || return 0
        command -v active_reviewer_marker_path >/dev/null 2>&1 || return 0
        if command -v active_reviewer_marker_path_to >/dev/null 2>&1; then
          active_reviewer_marker_path_to active "$root"
        else
          active=$(active_reviewer_marker_path "$root")
        fi
      else
        active=$legacy
      fi
      if [ -f "$active" ] || [ -f "$legacy" ]; then
        return 0
      fi
      ;;
    *) return 0 ;;
  esac
  return 1
}
