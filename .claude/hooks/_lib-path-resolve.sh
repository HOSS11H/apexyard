#!/bin/bash
# _lib-path-resolve.sh — shared nearest-existing-ancestor path helper used
# across the trust chain. It does not fully resolve final-component links.
#
# Sourced by:
#   - require-active-ticket.sh (the ticket gate's symlink-safe path check)
#   - _lib-git-hooks-path.sh (used by bin/install-git-hooks.sh and
#     .claude/hooks/check-git-hooks-installed.sh)
#
# Why this file exists (PR #1087 review, Rex finding #4): the installer
# PR originally shipped its OWN copy of this function with a comment
# claiming it was "copied verbatim ... rather than sourcing it directly."
# That is exactly the AgDR-0113 pattern the #1086 arc exists to retire —
# an agreement asserted in a comment instead of enforced by one shared
# definition, in the very PR whose stated purpose is replacing
# command-text-matching duplication with structured ground truth. There
# is now exactly ONE _resolve_real_path in the codebase; every caller
# sources this file rather than embedding its own copy.
#
# NOT the same thing as _lib-portfolio-paths.sh's `_portfolio_canonicalize`.
# That function solves a related but distinct problem (portfolio-path
# resolution across split-portfolio mode) and has deliberately different
# semantics — it carries Windows drive-letter normalisation (#1018) and
# fails SOFT (echoes the input unchanged when unresolvable), where this
# function fails EMPTY (echoes nothing). Do not fold the two together;
# `_portfolio_canonicalize`'s callers rely on its fail-soft behaviour.

# _path_dirname_to VAR PATH and _path_basename_to VAR PATH (KAN-178 L8c)
# Store in VAR the value of $(dirname "$PATH") or $(basename "$PATH"),
# without a process for a plain path. On Git for Windows each dirname or
# basename call costs about half a second, and the ancestor climbs below
# make one per path level. Bash only (printf -v).
#
# A plain path is non-empty, does not start with `-`, and holds no `//`,
# backslash, newline or carriage return. Its only colon, if any, is the one
# in a leading drive letter followed by `/` and at least one more byte
# (C:/a). For such a path POSIX dirname and basename only remove characters
# at `/` boundaries, which the expansions below do byte by byte (LC_ALL=C).
# Git for Windows gives the same answers for it (dirname C:/a/b is C:/a,
# dirname C:/a is C:). Any other path runs the real command: Git for Windows
# dirname treats `\`, `C:` and `C:/` specially, `-x` is an option, and `//`
# is implementation-defined.
_path_plain() {
  case "$1" in
    ''|-*|*'\'*|*//*|*$'\n'*|*$'\r'*) return 1 ;;
  esac
  case "$1" in
    *:*)
      case "$1" in
        [A-Za-z]:/?*)
          case "${1#?:}" in
            *:*) return 1 ;;
          esac
          ;;
        *) return 1 ;;
      esac
      ;;
  esac
  return 0
}

_path_dirname_to() {
  local __pdn_p="$2" __pdn_s
  if ! _path_plain "$__pdn_p"; then
    __pdn_s=$(dirname "$__pdn_p")
    printf -v "$1" '%s' "$__pdn_s"
    return 0
  fi
  local LC_ALL=C
  # With no `//`, at most one trailing slash.
  __pdn_s=${__pdn_p%/}
  case "$__pdn_s" in
    '') __pdn_s=/ ;;
    */*)
      __pdn_s=${__pdn_s%/*}
      [ -n "$__pdn_s" ] || __pdn_s=/
      ;;
    *) __pdn_s=. ;;
  esac
  printf -v "$1" '%s' "$__pdn_s"
}

_path_basename_to() {
  local __pbn_p="$2" __pbn_s
  if ! _path_plain "$__pbn_p"; then
    __pbn_s=$(basename "$__pbn_p")
    printf -v "$1" '%s' "$__pbn_s"
    return 0
  fi
  local LC_ALL=C
  if [ "$__pbn_p" = / ]; then
    __pbn_s=/
  else
    __pbn_s=${__pbn_p%/}
    __pbn_s=${__pbn_s##*/}
  fi
  printf -v "$1" '%s' "$__pbn_s"
}

# Resolve directory links in PATH without depending on GNU coreutils.
# Walk up to the nearest existing ancestor, physically resolve its directory
# (`pwd -P` follows links), then append the remaining tail literally.
# A final file symlink or dangling link can remain unresolved. Callers that
# grant a path-based exemption must check the target for symlinks separately.
# Echo the resulting path, or nothing when no existing ancestor is found:
# even "/" cannot be stat'd, or the climb stops at a missing path that
# dirname returns unchanged (Git for Windows `C:`).
#
# Why this matters (#883): without resolving symlinks first, a symlink
# living under $HOME that POINTS INTO a governed tree (e.g.
# ~/link-into-repo → the ops fork) would compare as "outside" the repo
# under a naive string-prefix check, silently bypassing the gate.
_resolve_real_path() {
  local p="$1" dir tail="" up base
  [ -n "$p" ] || return 0
  dir="$p"
  while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -e "$dir" ]; do
    _path_basename_to base "$dir"
    if [ -z "$tail" ]; then
      tail="$base"
    else
      tail="$base/$tail"
    fi
    # Git for Windows dirname returns `C:` unchanged; stop there as at `/`.
    _path_dirname_to up "$dir"; [ "$up" = "$dir" ] && break; dir="$up"
  done
  if [ ! -e "$dir" ]; then
    return 0
  fi
  if [ -d "$dir" ]; then
    dir="$(cd "$dir" 2>/dev/null && pwd -P)"
  else
    local parent
    _path_dirname_to up "$dir"
    parent="$(cd "$up" 2>/dev/null && pwd -P)"
    if [ -n "$parent" ]; then
      _path_basename_to base "$dir"
      dir="$parent/$base"
    else
      dir=""
    fi
  fi
  [ -n "$dir" ] || return 0
  if [ -n "$tail" ]; then
    # When the nearest existing ancestor is the filesystem root, it already
    # ends in `/`; do not add a second separator. This keeps every resolved
    # absolute path in canonical single-slash form.
    case "$dir" in
      /) printf '/%s' "$tail" ;;
      *) printf '%s/%s' "$dir" "$tail" ;;
    esac
  else
    printf '%s' "$dir"
  fi
}
