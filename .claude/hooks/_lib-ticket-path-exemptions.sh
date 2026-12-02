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

# Match meta / docs exemptions for one write target.
ticket_path_is_meta_exempt() {
  local file_path="$1"
  local mode="${2:-}"
  local canon="" own_root="" rel="" stripped=0

  [ -n "$file_path" ] || return 1

  canon=$(_ticket_path_canonicalize "$file_path")
  [ -n "$canon" ] || return 1
  own_root=$(ticket_path_own_toplevel "$canon" canonical)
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
