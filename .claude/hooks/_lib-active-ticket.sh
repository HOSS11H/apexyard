#!/bin/bash
# Shared active-ticket marker resolver.
#
# Both require-active-ticket.sh and require-migration-ticket.sh must ask the
# same question: which marker governs this target? Keeping the path, project,
# and tier-0 worktree rules here prevents the migration gate from drifting from
# the ordinary ticket gate.
# shellcheck disable=SC2088

_at_resolve_path() {
  local target="$1" base lexical resolved
  [ -n "$target" ] || return 0

  case "$target" in
    '~')    target="$HOME" ;;
    '~/'*)  target="$HOME/${target#\~/}" ;;
    '~'*)   return 0 ;;
  esac

  case "$target" in
    /*) ;;
    *)
      base=$(pwd -P 2>/dev/null) || return 0
      target="$base/$target"
      ;;
  esac

  # Collapse dot segments before the realpath-style pass. The latter must
  # preserve an absent tail verbatim, so lexical cleanup belongs first.
  lexical=$(printf '%s' "$target" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; continue }
      out[++n] = $i
    }
    s = ""
    for (i = 1; i <= n; i++) s = s "/" out[i]
    print (s == "" ? "/" : s)
  }')

  if command -v _resolve_real_path >/dev/null 2>&1; then
    resolved=$(_resolve_real_path "$lexical")
  else
    resolved="$lexical"
  fi
  [ -n "$resolved" ] || resolved="$lexical"
  case "$resolved" in
    //*) resolved="/${resolved#//}" ;;
  esac
  printf '%s' "$resolved"
}

_at_anchor() {
  local raw="$1" resolved=""
  [ -n "$raw" ] || return 0
  if command -v _resolve_real_path >/dev/null 2>&1; then
    resolved=$(_resolve_real_path "$raw")
  fi
  [ -n "$resolved" ] || resolved="$raw"
  printf '%s' "$resolved"
}

_at_project_for_resolved_path() {
  local path="$1" project="" tail ws ops
  ws=$(_at_anchor "${WORKSPACE_DIR:-}")
  ops=$(_at_anchor "${OPS_ROOT:-}")
  if [ -n "$ws" ]; then
    case "$path" in
      "$ws"/*) tail="${path#"$ws"/}"; project="${tail%%/*}" ;;
    esac
  fi
  if [ -z "$project" ] && [ -n "$ops" ]; then
    case "$path" in
      "$ops"/workspace/*) tail="${path#"$ops"/workspace/}"; project="${tail%%/*}" ;;
    esac
  fi
  printf '%s' "$project"
}

active_ticket_resolve_path() {
  _at_resolve_path "$1"
}

active_ticket_project_for_path() {
  local resolved
  resolved=$(_at_resolve_path "$1")
  [ -n "$resolved" ] || return 0
  _at_project_for_resolved_path "$resolved"
}

_at_existing_dir() {
  local dir="$1" up
  while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
    # Git for Windows dirname returns `C:` unchanged; stop there as at `/`.
    up=$(dirname "$dir"); [ "$up" = "$dir" ] && break; dir="$up"
  done
  [ -d "$dir" ] && printf '%s' "$dir"
}

active_ticket_marker_for_path() {
  local raw="$1" resolved project="" marker="" wt safe dir gd gcd
  resolved=$(_at_resolve_path "$raw")
  local home="${MARKER_HOME:-${OPS_ROOT:-${REPO_ROOT:-.}}}"
  # #1396: an empty $resolved has two distinct causes, and they must NOT
  # reach the ops-level fallback the same way.
  #
  #   1. $raw was ALSO empty. The caller passed an unextractable Bash write
  #      target (bash_extract_write_targets couldn't parse it, or the tool
  #      call carried no file_path at all). There is no path anywhere to
  #      gate on, so the ops-level current-ticket fallback below still
  #      runs and an active session ticket gates the write (the #1396 fix).
  #   2. $raw was NON-empty but still failed to resolve -- a `~user/`,
  #      `~+/` or `~-/` target. `_at_resolve_path` refuses those on
  #      purpose: their expansion depends on the caller shell or the
  #      passwd database, neither of which this hook can observe safely.
  #      This target names a SPECIFIC, real path this hook just can't
  #      read; it must return an EMPTY marker here, exactly like it did
  #      before the #1396 fix, so the migration gate still refuses it
  #      instead of falling through to whichever ticket happens to be
  #      active for a DIFFERENT project (H1 on PR #1404, restores #1159's
  #      fail-closed guarantee for this spelling).
  #
  # The project and per-worktree tiers below both depend on a resolved
  # path (there is no project to look up otherwise), so they are
  # naturally skipped whenever `project` stays empty.
  if [ -n "$resolved" ]; then
    project=$(_at_project_for_resolved_path "$resolved")
  fi

  if [ -n "$project" ]; then
    wt="${CLAUDE_WORKTREE_BRANCH:-}"
    if [ -z "$wt" ]; then
      dir=$(_at_existing_dir "$(dirname "$resolved")")
      gd=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null)
      gcd=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
      if [ -n "$gd" ] && [ "$gd" != "$gcd" ]; then
        wt=$(git -C "$dir" branch --show-current 2>/dev/null)
      fi
    fi
    if [ -n "$wt" ]; then
      safe="${wt//\//__}"
      marker="$home/.claude/session/tickets/$project/$safe"
      [ -f "$marker" ] || marker=""
    fi
  fi

  if [ -z "$marker" ] && [ -n "$project" ] && [ -f "$home/.claude/session/tickets/$project" ]; then
    marker="$home/.claude/session/tickets/$project"
  # Cause 2 above (a non-empty $raw that failed to resolve) must NOT reach
  # this fallback -- that is the H1 fix. The guard is "resolved is
  # non-empty" (an ordinary path with no matching project, dev's existing
  # behavior) OR "$raw was empty" (cause 1, the #1396 fix).
  elif [ -z "$marker" ] && { [ -n "$resolved" ] || [ -z "$raw" ]; } \
    && [ -f "$home/.claude/session/current-ticket" ]; then
    marker="$home/.claude/session/current-ticket"
  fi
  printf '%s' "$marker"
}

# KAN-266: in-shell (_to) forms of the functions above. Each sets VAR to
# what its printing form prints, with the same steps, and caches the
# directory and git lookups (_path_memo in _lib-path-resolve.sh). The gates
# resolve a marker for every write target, and on Git for Windows each
# nested $(...) of the printing forms costs a process start. Callers use
# them only when active_ticket_to_ok says the helpers are loaded. Bash only.
active_ticket_to_ok() {
  declare -F _path_cs_to >/dev/null 2>&1 && declare -F _path_memo >/dev/null 2>&1 \
    && declare -F _path_dirname_to >/dev/null 2>&1
}

# _at_lexical_to VAR PATH: the value of the awk dot-collapse in
# _at_resolve_path. awk reads each line on its own, and its byte handling
# depends on the locale, so the builtin steps run only for a path of
# printable ASCII bytes. Any other path runs the awk as before.
_at_lexical_plain() {
  local LC_ALL=C
  case "$1" in
    *[![:print:]]*) return 1 ;;
  esac
  return 0
}
_at_lexical_to() {
  local __atl_p="$2" __atl_s __atl_seg __atl_more __atl_k=0 __atl_i=0 __atl_out=""
  local -a __atl_st=()
  if ! _at_lexical_plain "$__atl_p"; then
      # The caller's locale, as before.
      __atl_out=$(printf '%s' "$__atl_p" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; continue }
      out[++n] = $i
    }
    s = ""
    for (i = 1; i <= n; i++) s = s "/" out[i]
    print (s == "" ? "/" : s)
  }')
      printf -v "$1" '%s' "$__atl_out"
      return 0
  fi
  __atl_s="$__atl_p"
  while :; do
    case "$__atl_s" in
      */*) __atl_seg="${__atl_s%%/*}"; __atl_s="${__atl_s#*/}"; __atl_more=1 ;;
      *) __atl_seg="$__atl_s"; __atl_more=0 ;;
    esac
    case "$__atl_seg" in
      ''|.) ;;
      ..) if [ "$__atl_k" -gt 0 ]; then __atl_k=$((__atl_k - 1)); fi ;;
      *) __atl_st[__atl_k]="$__atl_seg"; __atl_k=$((__atl_k + 1)) ;;
    esac
    [ "$__atl_more" = 1 ] || break
  done
  while [ "$__atl_i" -lt "$__atl_k" ]; do
    __atl_out="$__atl_out/${__atl_st[__atl_i]}"
    __atl_i=$((__atl_i + 1))
  done
  printf -v "$1" '%s' "${__atl_out:-/}"
}

_at_resolve_path_to() {
  local __atr_var="$1" __atr_t="$2" __atr_base="" __atr_lex="" __atr_res=""
  printf -v "$__atr_var" '%s' ''
  [ -n "$__atr_t" ] || return 0

  case "$__atr_t" in
    '~')    __atr_t="$HOME" ;;
    '~/'*)  __atr_t="$HOME/${__atr_t#\~/}" ;;
    '~'*)   return 0 ;;
  esac

  case "$__atr_t" in
    /*) ;;
    *)
      _path_memo __atr_base "pwdP.|$PWD" _path_pwd_physical || return 0
      __atr_t="$__atr_base/$__atr_t"
      ;;
  esac

  _at_lexical_to __atr_lex "$__atr_t"
  _path_cs_to __atr_lex

  if command -v _resolve_real_path >/dev/null 2>&1; then
    if declare -F _resolve_real_path_to >/dev/null 2>&1; then
      _resolve_real_path_to __atr_res "$__atr_lex"
      _path_cs_to __atr_res
    else
      __atr_res=$(_resolve_real_path "$__atr_lex")
    fi
  else
    __atr_res="$__atr_lex"
  fi
  [ -n "$__atr_res" ] || __atr_res="$__atr_lex"
  case "$__atr_res" in
    //*) __atr_res="/${__atr_res#//}" ;;
  esac
  printf -v "$__atr_var" '%s' "$__atr_res"
}

_at_anchor_to() {
  local __ata_res=""
  printf -v "$1" '%s' ''
  [ -n "$2" ] || return 0
  if command -v _resolve_real_path >/dev/null 2>&1; then
    if declare -F _resolve_real_path_to >/dev/null 2>&1; then
      _resolve_real_path_to __ata_res "$2"
      _path_cs_to __ata_res
    else
      __ata_res=$(_resolve_real_path "$2")
    fi
  fi
  [ -n "$__ata_res" ] || __ata_res="$2"
  printf -v "$1" '%s' "$__ata_res"
}

_at_project_for_resolved_path_to() {
  local __atp_path="$2" __atp_project="" __atp_tail __atp_ws __atp_ops
  _at_anchor_to __atp_ws "${WORKSPACE_DIR:-}"
  _path_cs_to __atp_ws
  _at_anchor_to __atp_ops "${OPS_ROOT:-}"
  _path_cs_to __atp_ops
  if [ -n "$__atp_ws" ]; then
    case "$__atp_path" in
      "$__atp_ws"/*) __atp_tail="${__atp_path#"$__atp_ws"/}"; __atp_project="${__atp_tail%%/*}" ;;
    esac
  fi
  if [ -z "$__atp_project" ] && [ -n "$__atp_ops" ]; then
    case "$__atp_path" in
      "$__atp_ops"/workspace/*) __atp_tail="${__atp_path#"$__atp_ops"/workspace/}"; __atp_project="${__atp_tail%%/*}" ;;
    esac
  fi
  printf -v "$1" '%s' "$__atp_project"
}

_at_existing_dir_to() {
  local __ate_dir="$2" __ate_up
  while [ -n "$__ate_dir" ] && [ "$__ate_dir" != "/" ] && [ ! -d "$__ate_dir" ]; do
    _path_dirname_to __ate_up "$__ate_dir"; [ "$__ate_up" = "$__ate_dir" ] && break; __ate_dir="$__ate_up"
  done
  if [ -d "$__ate_dir" ]; then
    printf -v "$1" '%s' "$__ate_dir"
  else
    printf -v "$1" '%s' ''
  fi
}

# active_ticket_marker_for_path_to VAR RAW: VAR gets what
# active_ticket_marker_for_path prints. See that function for the rules.
active_ticket_marker_for_path_to() {
  local __atm_var="$1" __atm_raw="$2" __atm_resolved="" __atm_project="" __atm_marker=""
  local __atm_wt __atm_safe __atm_dir="" __atm_pdir="" __atm_gd="" __atm_gcd=""
  _at_resolve_path_to __atm_resolved "$__atm_raw"
  _path_cs_to __atm_resolved
  local __atm_home="${MARKER_HOME:-${OPS_ROOT:-${REPO_ROOT:-.}}}"
  if [ -n "$__atm_resolved" ]; then
    _at_project_for_resolved_path_to __atm_project "$__atm_resolved"
    _path_cs_to __atm_project
  fi

  if [ -n "$__atm_project" ]; then
    __atm_wt="${CLAUDE_WORKTREE_BRANCH:-}"
    if [ -z "$__atm_wt" ]; then
      _path_dirname_to __atm_pdir "$__atm_resolved"
      _at_existing_dir_to __atm_dir "$__atm_pdir"
      _path_cs_to __atm_dir
      _path_memo __atm_gd "gd|$PWD|$__atm_dir" _path_git_dir_abs "$__atm_dir"
      _path_memo __atm_gcd "gcd|$PWD|$__atm_dir" _path_git_common_dir_abs "$__atm_dir"
      if [ -n "$__atm_gd" ] && [ "$__atm_gd" != "$__atm_gcd" ]; then
        _path_memo __atm_wt "br|$PWD|$__atm_dir" _path_git_branch "$__atm_dir"
      fi
    fi
    if [ -n "$__atm_wt" ]; then
      __atm_safe="${__atm_wt//\//__}"
      __atm_marker="$__atm_home/.claude/session/tickets/$__atm_project/$__atm_safe"
      [ -f "$__atm_marker" ] || __atm_marker=""
    fi
  fi

  if [ -z "$__atm_marker" ] && [ -n "$__atm_project" ] && [ -f "$__atm_home/.claude/session/tickets/$__atm_project" ]; then
    __atm_marker="$__atm_home/.claude/session/tickets/$__atm_project"
  elif [ -z "$__atm_marker" ] && { [ -n "$__atm_resolved" ] || [ -z "$__atm_raw" ]; } \
    && [ -f "$__atm_home/.claude/session/current-ticket" ]; then
    __atm_marker="$__atm_home/.claude/session/current-ticket"
  fi
  printf -v "$__atm_var" '%s' "$__atm_marker"
}
