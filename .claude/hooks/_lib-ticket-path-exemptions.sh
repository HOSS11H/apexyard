#!/bin/bash
# Shared meta / docs path exemptions for the ticket-first gates.
#
# require-active-ticket.sh and require-migration-ticket.sh must agree on
# which paths skip the ticket marker. Match exemptions against the edited
# file's OWN git toplevel (linked worktree top), not the main-clone root
# that AgDR-0141 keeps for ops-root / marker resolution (AgDR-0219 / #1531).
#
# Usage:
#   . "$(dirname "$0")/_lib-ticket-path-exemptions.sh"
#   ticket_path_is_meta_exempt "$FILE_PATH"            # active-ticket shape
#   ticket_path_is_meta_exempt "$FILE_PATH" migration # also *.example
#
# Returns 0 when the path is meta/docs-exempt (no ticket required).
# Returns 1 when the caller must continue through the ticket gate.

# _ticket_path_dirname_to VAR PATH: VAR gets $(dirname "$PATH"). It uses
# _path_dirname_to from _lib-path-resolve.sh when a gate loaded it, which
# starts no process for a plain path (KAN-178 L8c), and dirname otherwise.
_ticket_path_dirname_to() {
  if declare -F _path_dirname_to >/dev/null 2>&1; then
    _path_dirname_to "$1" "$2"
  else
    printf -v "$1" '%s' "$(dirname "$2")"
  fi
}

# Nearest existing ancestor of a path (handles not-yet-created files).
_ticket_path_existing_dir() {
  local dir="$1" up
  while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
    # Git for Windows dirname returns `C:` unchanged; stop there as at `/`.
    _ticket_path_dirname_to up "$dir"; [ "$up" = "$dir" ] && break; dir="$up"
  done
  [ -d "$dir" ] && printf '%s' "$dir"
}

# Collapse "." and ".." segments of an absolute path lexically. Callers pass
# a path whose existing part is already physically resolved, so any ".."
# left belongs to directories that do not exist yet; collapsing gives the
# path the write will land on (docs/new/../../src/a.ts → src/a.ts).
_ticket_path_collapse_dots() {
  local p="$1" out="" seg rest
  case "$p" in
    /*) ;;
    *) printf '%s' "$p"; return 0 ;;
  esac
  rest="${p#/}"
  while [ -n "$rest" ]; do
    case "$rest" in
      */*) seg="${rest%%/*}"; rest="${rest#*/}" ;;
      *) seg="$rest"; rest="" ;;
    esac
    case "$seg" in
      ''|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$seg" ;;
    esac
  done
  printf '%s' "${out:-/}"
}

# Physically resolve PATH for prefix compares (/var vs /private/var on macOS).
# Prefer shared _resolve_real_path when already sourced; else a local fallback.
_ticket_path_canonicalize_raw() {
  local p="$1" joined="" dir=""
  [ -n "$p" ] || return 0

  # KAN-178 L8b (as upstream me2resh/apexyard#1740): Claude Code sends Edit
  # and Write paths as C:\... on Windows. That form is absolute, but the /*
  # test below does not see it, so the old code joined it onto $PWD and
  # .claude/ and docs/ never matched. _windows_path_to_posix_to lives in
  # _lib-path-resolve.sh, which both gates source first.
  # A caller sets TICKET_PATH_MAP_DRIVE=0 for a Bash target that Bash would
  # change before the write, such as one with a backslash or a quote. A path
  # that Windows can read as another path, such as one with a `..` segment,
  # is never mapped (_drive_path_is_ambiguous): it keeps its base handling,
  # whoever calls.
  if [ "${TICKET_PATH_MAP_DRIVE:-1}" = 1 ] && declare -F _windows_path_to_posix_to >/dev/null 2>&1 \
     && declare -F _drive_path_is_ambiguous >/dev/null 2>&1 && ! _drive_path_is_ambiguous "$p"; then
    _windows_path_to_posix_to p "$p"
  fi

  case "$p" in
    /*) joined="$p" ;;
    *) joined="${PWD%/}/$p" ;;
  esac

  # Prefer the shared resolver. It can be a stub that prints nothing (the
  # gates define one when _lib-path-resolve.sh is missing), so an empty
  # answer falls through to the local fallback below instead of dropping
  # every exemption.
  if command -v _resolve_real_path >/dev/null 2>&1; then
    local resolved=""
    resolved=$(_resolve_real_path "$joined")
    if [ -n "$resolved" ]; then
      printf '%s' "$resolved"
      return 0
    fi
  fi
  # Local fallback: resolve the deepest existing directory physically and
  # keep every component below it, including directories that do not exist
  # yet. Dropping them would collapse .claude/worktrees/<new>/src/a.ts to
  # .claude/a.ts and make it exempt.
  local anc="" rest="" real_anc="" jdir=""
  _ticket_path_dirname_to jdir "$joined"
  anc=$(_ticket_path_existing_dir "$jdir")
  if [ -n "$anc" ]; then
    real_anc=$(cd "$anc" 2>/dev/null && pwd -P) || real_anc=""
  fi
  if [ -z "$real_anc" ]; then
    printf '%s' "$joined"
    return 0
  fi
  rest="${joined#"$anc"}"
  rest="${rest#/}"
  if [ "$real_anc" = "/" ]; then
    printf '/%s' "$rest"
  else
    printf '%s/%s' "$real_anc" "$rest"
  fi
}

# Canonical form used for every exemption decision: physical resolution of
# the existing part, then lexical collapse of the rest.
_ticket_path_canonicalize() {
  local raw=""
  raw=$(_ticket_path_canonicalize_raw "$1")
  [ -n "$raw" ] || return 0
  _ticket_path_collapse_dots "$raw"
}

# Own worktree top for FILE_PATH. Does NOT rewrite linked worktrees to the
# main clone (that rewrite stays in the ops-root path only — AgDR-0141).
# Pass "canonical" as the second argument when FILE_PATH is already
# canonicalized, to skip a second resolution.
ticket_path_own_toplevel() {
  local file_path="$1" canon="" fp_dir="" own_root=""
  [ -n "$file_path" ] || return 0

  if [ "${2:-}" = "canonical" ]; then
    canon="$file_path"
  else
    canon=$(_ticket_path_canonicalize "$file_path")
  fi
  [ -n "$canon" ] || return 0
  local cdir=""
  _ticket_path_dirname_to cdir "$canon"
  fp_dir=$(_ticket_path_existing_dir "$cdir")
  if [ -n "$fp_dir" ]; then
    own_root=$(git -C "$fp_dir" rev-parse --show-toplevel 2>/dev/null) || own_root=""
  fi
  if [ -n "$own_root" ] && [ -d "$own_root" ]; then
    own_root=$(cd "$own_root" 2>/dev/null && pwd -P) || true
  fi
  printf '%s' "$own_root"
}

# KAN-266: in-shell (_to) forms of the functions above. Each sets VAR to
# what its printing form prints, with the steps unchanged, and caches the
# directory lookups (_path_memo in _lib-path-resolve.sh). A gate judges every
# write target of a command, and on Git for Windows each nested $(...) of
# the printing forms costs a process start. They need _path_cs_to and
# _path_memo, so callers use them only when _lib-path-resolve.sh is loaded
# (_ticket_path_to_ok). Bash only.
_ticket_path_to_ok() {
  declare -F _path_cs_to >/dev/null 2>&1 && declare -F _path_memo >/dev/null 2>&1
}

_ticket_path_existing_dir_to() {
  local __tpe_dir="$2" __tpe_up
  while [ -n "$__tpe_dir" ] && [ "$__tpe_dir" != "/" ] && [ ! -d "$__tpe_dir" ]; do
    _ticket_path_dirname_to __tpe_up "$__tpe_dir"; [ "$__tpe_up" = "$__tpe_dir" ] && break; __tpe_dir="$__tpe_up"
  done
  if [ -d "$__tpe_dir" ]; then
    printf -v "$1" '%s' "$__tpe_dir"
  else
    printf -v "$1" '%s' ''
  fi
}

_ticket_path_collapse_dots_to() {
  local __tpd_p="$2" __tpd_out="" __tpd_seg __tpd_rest
  case "$__tpd_p" in
    /*) ;;
    *) printf -v "$1" '%s' "$__tpd_p"; return 0 ;;
  esac
  __tpd_rest="${__tpd_p#/}"
  while [ -n "$__tpd_rest" ]; do
    case "$__tpd_rest" in
      */*) __tpd_seg="${__tpd_rest%%/*}"; __tpd_rest="${__tpd_rest#*/}" ;;
      *) __tpd_seg="$__tpd_rest"; __tpd_rest="" ;;
    esac
    case "$__tpd_seg" in
      ''|.) ;;
      ..) __tpd_out="${__tpd_out%/*}" ;;
      *) __tpd_out="$__tpd_out/$__tpd_seg" ;;
    esac
  done
  printf -v "$1" '%s' "${__tpd_out:-/}"
}

_ticket_path_canonicalize_raw_to() {
  local __tpr_var="$1" __tpr_p="$2" __tpr_joined="" __tpr_res=""
  printf -v "$__tpr_var" '%s' ''
  [ -n "$__tpr_p" ] || return 0
  if [ "${TICKET_PATH_MAP_DRIVE:-1}" = 1 ] && declare -F _windows_path_to_posix_to >/dev/null 2>&1 \
     && declare -F _drive_path_is_ambiguous >/dev/null 2>&1 && ! _drive_path_is_ambiguous "$__tpr_p"; then
    _windows_path_to_posix_to __tpr_p "$__tpr_p"
  fi
  case "$__tpr_p" in
    /*) __tpr_joined="$__tpr_p" ;;
    *) __tpr_joined="${PWD%/}/$__tpr_p" ;;
  esac
  if command -v _resolve_real_path >/dev/null 2>&1; then
    if declare -F _resolve_real_path_to >/dev/null 2>&1; then
      _resolve_real_path_to __tpr_res "$__tpr_joined"
      _path_cs_to __tpr_res
    else
      __tpr_res=$(_resolve_real_path "$__tpr_joined")
    fi
    if [ -n "$__tpr_res" ]; then
      printf -v "$__tpr_var" '%s' "$__tpr_res"
      return 0
    fi
  fi
  # The rare local fallback: run the printing form's steps as before.
  __tpr_res=$(_ticket_path_canonicalize_raw "$2")
  printf -v "$__tpr_var" '%s' "$__tpr_res"
}

_ticket_path_canonicalize_to() {
  local __tpk_raw=""
  printf -v "$1" '%s' ''
  _ticket_path_canonicalize_raw_to __tpk_raw "$2"
  _path_cs_to __tpk_raw
  [ -n "$__tpk_raw" ] || return 0
  _ticket_path_collapse_dots_to "$1" "$__tpk_raw"
}

ticket_path_own_toplevel_to() {
  local __tpo_var="$1" __tpo_canon="" __tpo_cdir="" __tpo_dir="" __tpo_root=""
  printf -v "$__tpo_var" '%s' ''
  [ -n "$2" ] || return 0
  if [ "${3:-}" = "canonical" ]; then
    __tpo_canon="$2"
  else
    _ticket_path_canonicalize_to __tpo_canon "$2"
    _path_cs_to __tpo_canon
  fi
  [ -n "$__tpo_canon" ] || return 0
  _ticket_path_dirname_to __tpo_cdir "$__tpo_canon"
  _ticket_path_existing_dir_to __tpo_dir "$__tpo_cdir"
  _path_cs_to __tpo_dir
  if [ -n "$__tpo_dir" ]; then
    _path_memo __tpo_root "top|$PWD|$__tpo_dir" _path_git_toplevel "$__tpo_dir" || __tpo_root=""
  fi
  if [ -n "$__tpo_root" ] && [ -d "$__tpo_root" ]; then
    _path_memo __tpo_root "pwdP|$PWD|$__tpo_root" _path_physical_dir "$__tpo_root" || true
  fi
  printf -v "$__tpo_var" '%s' "$__tpo_root"
}

# Match meta / docs exemptions for one write target.
ticket_path_is_meta_exempt() {
  local file_path="$1"
  local mode="${2:-}"
  local canon="" own_root="" rel="" stripped=0

  [ -n "$file_path" ] || return 1

  if _ticket_path_to_ok; then
    # KAN-266: the same values, without the nested subshells.
    _ticket_path_canonicalize_to canon "$file_path"
    _path_cs_to canon
    [ -n "$canon" ] || return 1
    ticket_path_own_toplevel_to own_root "$canon" canonical
    _path_cs_to own_root
  else
    canon=$(_ticket_path_canonicalize "$file_path")
    [ -n "$canon" ] || return 1
    own_root=$(ticket_path_own_toplevel "$canon" canonical)
  fi
  rel="$canon"

  if [ -n "$own_root" ]; then
    case "$canon" in
      "$own_root"/*)
        rel="${canon#"$own_root"/}"
        stripped=1
        ;;
      "$own_root")
        rel="."
        stripped=1
        ;;
    esac
  fi

  if [ "$stripped" = "1" ]; then
    # Path is relative to the file's OWN tree. Do not use absolute
    # */.claude/* arms — those would re-exempt `.claude/worktrees/.../src`.
    # Nothing under .claude/worktrees/ is exempt as .claude/ content: a
    # path there that still strips against this tree is a worktree that
    # does not exist yet, is broken, or was cut short by target extraction
    # (a space in the path). Only *.md files there stay exempt.
    case "$rel" in
      .claude/worktrees/*|*/.claude/worktrees/*)
        case "$rel" in
          *.md) return 0 ;;
        esac
        return 1
        ;;
    esac
    case "$rel" in
      .claude/*|.claude|*/.claude/*|*/.claude) return 0 ;;
      docs/*|docs|*/docs/*|*/docs) return 0 ;;
      TODO.md|README.md|MEMORY.md|CLAUDE.md) return 0 ;;
    esac
    case "$rel" in
      *.md) return 0 ;;
    esac
    if [ "$mode" = "migration" ]; then
      case "$rel" in
        *.example) return 0 ;;
      esac
    fi
    return 1
  fi

  # Not stripped: keep today's absolute arms for out-of-repo paths and
  # any absolute spelling that never got a tree root (projects/*/docs under
  # a non-git tree is covered here via */docs/*).
  case "$canon" in
    */.claude/worktrees/*)
      case "$canon" in
        *.md) return 0 ;;
      esac
      return 1
      ;;
  esac
  case "$canon" in
    */.claude/*|*/.claude|*/docs/*|*/docs) return 0 ;;
    TODO.md|README.md|MEMORY.md|CLAUDE.md) return 0 ;;
    *.md) return 0 ;;
  esac
  if [ "$mode" = "migration" ]; then
    case "$canon" in
      *.example) return 0 ;;
    esac
  fi
  return 1
}
