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
    # KAN-266: dirname reads only its argument, so under bash its answer
    # is cached per path (_path_memo, below). A long command can name the
    # same such path many times. An argument that starts with `-` makes
    # dirname print an error on each call, so it is not cached: with one
    # operand that does not, dirname writes nothing to stderr.
    case "$__pdn_p" in
      -*) __pdn_s=$(dirname "$__pdn_p") ;;
      *)
        if [ -n "${BASH_VERSION:-}" ]; then
          _path_memo __pdn_s "dn|$__pdn_p" dirname "$__pdn_p"
        else
          __pdn_s=$(dirname "$__pdn_p")
        fi
        ;;
    esac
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
    # KAN-266: cached per path under bash, as in _path_dirname_to, and
    # not for an argument that starts with `-`.
    case "$__pbn_p" in
      -*) __pbn_s=$(basename "$__pbn_p") ;;
      *)
        if [ -n "${BASH_VERSION:-}" ]; then
          _path_memo __pbn_s "bn|$__pbn_p" basename "$__pbn_p"
        else
          __pbn_s=$(basename "$__pbn_p")
        fi
        ;;
    esac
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

# _windows_path_to_posix PATH and _windows_path_to_posix_to VAR PATH
# (KAN-178 L8b, AgDR-9002). Map a Windows drive-letter path to the Git Bash
# form: C:/Users/a b/repo and C:\Users\a b\repo both become /c/Users/a b/repo.
# A POSIX path is unchanged. A drive-relative path such as C:foo is
# unchanged: it is not absolute. It is the string transform of
# _portfolio_canonicalize (me2resh/apexyard#1018), the same one upstream
# me2resh/apexyard#1740 adds here. It does not touch the filesystem.
#
# Claude Code sends Edit and Write paths as C:\... on Windows. Without this
# map the gates take that absolute path as relative, join it onto $PWD, and
# the .claude/, docs/ and *.md exemptions never match.
#
# The _to form starts no process for an ASCII drive letter and a path that
# does not end in a newline or carriage return. Any other path runs the
# same tr commands as _portfolio_canonicalize.
_windows_path_to_posix_to() {
  local __wpp_p="$2" __wpp_drive __wpp_rest
  case "$__wpp_p" in
    [A-Za-z]:/*|[A-Za-z]:\\*) ;;
    *) printf -v "$1" '%s' "$__wpp_p"; return 0 ;;
  esac
  __wpp_drive=${__wpp_p%%:*}
  __wpp_rest=${__wpp_p#*:}
  case "$__wpp_drive" in
    A) __wpp_drive=a ;; B) __wpp_drive=b ;; C) __wpp_drive=c ;; D) __wpp_drive=d ;;
    E) __wpp_drive=e ;; F) __wpp_drive=f ;; G) __wpp_drive=g ;; H) __wpp_drive=h ;;
    I) __wpp_drive=i ;; J) __wpp_drive=j ;; K) __wpp_drive=k ;; L) __wpp_drive=l ;;
    M) __wpp_drive=m ;; N) __wpp_drive=n ;; O) __wpp_drive=o ;; P) __wpp_drive=p ;;
    Q) __wpp_drive=q ;; R) __wpp_drive=r ;; S) __wpp_drive=s ;; T) __wpp_drive=t ;;
    U) __wpp_drive=u ;; V) __wpp_drive=v ;; W) __wpp_drive=w ;; X) __wpp_drive=x ;;
    Y) __wpp_drive=y ;; Z) __wpp_drive=z ;;
    [abcdefghijklmnopqrstuvwxyz]) ;;
    *) __wpp_drive="$(printf '%s' "$__wpp_drive" | tr '[:upper:]' '[:lower:]')" ;;
  esac
  case "$__wpp_rest" in
    *$'\n'|*$'\r')
      # The command substitution around tr removes trailing newlines (and,
      # on Git for Windows, a carriage return before one). Keep that.
      __wpp_rest="$(printf '%s' "$__wpp_rest" | tr '\\' '/')"
      ;;
    *)
      local LC_ALL=C
      __wpp_rest=${__wpp_rest//\\//}
      ;;
  esac
  printf -v "$1" '/%s%s' "$__wpp_drive" "$__wpp_rest"
}

_windows_path_to_posix() {
  local __wpp_out=""
  [ -n "$1" ] || return 0
  _windows_path_to_posix_to __wpp_out "$1"
  printf '%s' "$__wpp_out"
}

# _drive_path_is_ambiguous PATH (KAN-178, operator decision after review
# round 2, widened for Hakim's review round 3, R3-A1). 0 when native Windows
# can read PATH as a different path than its /c/... form names. The gates
# do not map such a drive-letter path, for any tool, so it keeps its base
# verdict. The separator is / or \. PATH is ambiguous when:
#   - a segment ends in a dot and is not `.` itself. This covers `..`: on
#     Windows `C:/missing/../x` reaches x, but its /c/... form hides x
#     behind a missing directory. Windows also drops a trailing dot, so
#     `C:/repo./src/a.ts` writes C:/repo/src/a.ts, and Git Bash finds no
#     /c/repo. directory.
#   - it holds a colon after the drive colon. That is NTFS stream syntax:
#     `C:/repo::$INDEX_ALLOCATION/src/a.ts` also writes C:/repo/src/a.ts.
# A name such as a.b, a..b or .github and a `.` segment are not ambiguous.
# KAN-213 tracks the same spellings in the POSIX form, which the base
# allows too.
_drive_path_is_ambiguous() {
  local __dpa_p="/${1//\\//}/"
  case "$__dpa_p" in
    *[!/]./*) return 0 ;;
  esac
  case "${1:2}" in
    *:*) return 0 ;;
  esac
  return 1
}

# _bash_drive_word_is_plain WORD COMMAND (KAN-178, Hakim review round 2,
# R2-A1). 0 when the Bash write target WORD, as the target extractor took it
# from COMMAND, is the path that Bash writes. Only then may a gate judge a
# drive-letter WORD as its /c/... form (L8b).
#
# Bash removes quotes, and expands variables, command substitutions, globs
# and braces, before it opens the file. The extractor returns the word as
# typed, without one quote at each end, and it stops at a space. So WORD is
# plain only when both of these hold:
#   - each byte is a letter, a digit, one of . _ / : @ % + = , ~ -, or a
#     byte of 0x80 or above (bash syntax uses no such byte);
#   - COMMAND has no quote right before or right after WORD.
# The safe bytes are listed by name, with no range, so no locale collation
# can change the list. A gate keeps its base handling for any other word.
_bash_drive_word_is_plain() {
  local LC_ALL=C __pbw_w="$1" __pbw_rest
  local __pbw_safe='[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/:@%+=,~-]'
  __pbw_rest=${__pbw_w//$__pbw_safe/}
  case "$__pbw_rest" in
    *[[:print:][:cntrl:]]*) return 1 ;;
  esac
  case "${2-}" in
    *[\"\']"$__pbw_w"*|*"$__pbw_w"[\"\']*) return 1 ;;
  esac
  return 0
}

# KAN-266: lookup cache and in-shell forms for the per-target path work.
#
# A long Bash command can name dozens of write targets. The ticket and
# migration gates judge each one, and each judgment resolves paths through
# several nested $(...) calls and the same few lookups: the physical form of
# a directory (`cd D && pwd -P`) and its git top level. On Git for Windows
# each subshell and each program costs a process start.
#
# _path_memo VAR KEY FUNC ARG... stores in VAR the value of $(FUNC ARG...)
# and returns FUNC's status. A later call with the same KEY reuses both. The
# KEY must hold every input the lookup reads: its arguments, and $PWD when
# it reads the file system (dirname and basename read only the path). The
# directories and repositories a lookup reads do not change while a hook
# runs, and the hooks write none of them. A subshell inherits the table, so
# a nested $(...) call also reuses what the calling shell found. The tables
# are indexed arrays, because bash 3.2 has no associative arrays. Bash only.
_PATH_MEMO_K=()
_PATH_MEMO_V=()
_PATH_MEMO_R=()
_path_memo() {
  local __pm_var="$1" __pm_key="$2" __pm_i=0 __pm_out __pm_rc
  shift 2
  while [ "$__pm_i" -lt "${#_PATH_MEMO_K[@]}" ]; do
    if [ "${_PATH_MEMO_K[$__pm_i]}" = "$__pm_key" ]; then
      printf -v "$__pm_var" '%s' "${_PATH_MEMO_V[$__pm_i]}"
      return "${_PATH_MEMO_R[$__pm_i]}"
    fi
    __pm_i=$((__pm_i + 1))
  done
  __pm_out=$("$@")
  __pm_rc=$?
  _PATH_MEMO_K[__pm_i]=$__pm_key
  _PATH_MEMO_V[__pm_i]=$__pm_out
  _PATH_MEMO_R[__pm_i]=$__pm_rc
  printf -v "$__pm_var" '%s' "$__pm_out"
  return "$__pm_rc"
}

# The lookups, exactly as the callers ran them inside $(...). Keys:
# pwdP|$PWD|DIR, pwdP.|$PWD, top|$PWD|DIR, top.|$PWD, gd|$PWD|DIR,
# gcd|$PWD|DIR and br|$PWD|DIR. _path_dirname_to and _path_basename_to use
# dn|PATH and bn|PATH.
_path_physical_dir() { cd "$1" 2>/dev/null && pwd -P; }
_path_pwd_physical() { pwd -P 2>/dev/null; }
_path_git_toplevel() { git -C "$1" rev-parse --show-toplevel 2>/dev/null; }
_path_git_toplevel_here() { git rev-parse --show-toplevel 2>/dev/null; }
_path_git_dir_abs() { git -C "$1" rev-parse --absolute-git-dir 2>/dev/null; }
_path_git_common_dir_abs() { git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null; }
_path_git_branch() { git -C "$1" branch --show-current 2>/dev/null; }

# _path_cs_to VAR: give VAR the value that $(printf '%s' "$VAR") has. A _to
# form sets VAR to what its printing form prints. A caller that read the
# printing form through $(...) lost the trailing newlines (and, on Git for
# Windows, a carriage return before them). Only a value that ends in a
# newline changes, so only then does this start a subshell.
_path_cs_to() {
  local __pcs_v
  case "${!1}" in
    *$'\n')
      __pcs_v=$(printf '%s' "${!1}")
      printf -v "$1" '%s' "$__pcs_v"
      ;;
  esac
}

# _resolve_real_path_to VAR PATH: VAR gets what _resolve_real_path prints.
# The same steps, with the physical-directory lookups cached.
_resolve_real_path_to() {
  local __rrp_var="$1" __rrp_p="$2" __rrp_dir __rrp_tail="" __rrp_up __rrp_base __rrp_parent
  printf -v "$__rrp_var" '%s' ''
  [ -n "$__rrp_p" ] || return 0
  __rrp_dir="$__rrp_p"
  while [ -n "$__rrp_dir" ] && [ "$__rrp_dir" != "/" ] && [ ! -e "$__rrp_dir" ]; do
    _path_basename_to __rrp_base "$__rrp_dir"
    if [ -z "$__rrp_tail" ]; then
      __rrp_tail="$__rrp_base"
    else
      __rrp_tail="$__rrp_base/$__rrp_tail"
    fi
    _path_dirname_to __rrp_up "$__rrp_dir"; [ "$__rrp_up" = "$__rrp_dir" ] && break; __rrp_dir="$__rrp_up"
  done
  if [ ! -e "$__rrp_dir" ]; then
    return 0
  fi
  if [ -d "$__rrp_dir" ]; then
    _path_memo __rrp_dir "pwdP|$PWD|$__rrp_dir" _path_physical_dir "$__rrp_dir"
  else
    _path_dirname_to __rrp_up "$__rrp_dir"
    _path_memo __rrp_parent "pwdP|$PWD|$__rrp_up" _path_physical_dir "$__rrp_up"
    if [ -n "$__rrp_parent" ]; then
      _path_basename_to __rrp_base "$__rrp_dir"
      __rrp_dir="$__rrp_parent/$__rrp_base"
    else
      __rrp_dir=""
    fi
  fi
  [ -n "$__rrp_dir" ] || return 0
  if [ -n "$__rrp_tail" ]; then
    case "$__rrp_dir" in
      /) printf -v "$__rrp_var" '/%s' "$__rrp_tail" ;;
      *) printf -v "$__rrp_var" '%s/%s' "$__rrp_dir" "$__rrp_tail" ;;
    esac
  else
    printf -v "$__rrp_var" '%s' "$__rrp_dir"
  fi
  return 0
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
  # KAN-266: under bash, run the in-shell form above, which caches the
  # physical-directory lookups. Other shells (zsh sources this file through
  # _lib-git-hooks-path.sh) keep the steps below.
  if [ -n "${BASH_VERSION:-}" ]; then
    local __rrp_out=""
    _resolve_real_path_to __rrp_out "$1"
    printf '%s' "$__rrp_out"
    return 0
  fi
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
