#!/usr/bin/env bash
# KAN-178 L8b: drive-letter paths (C:\..., C:/...) map to /c/... before the
# ticket gate and the path exemptions judge them. This is the one verdict
# change the operator approved for KAN-178 (comment 13147).
#
#   A. The transform: fixed cases, and _windows_path_to_posix_to against the
#      tr-based transform of _portfolio_canonicalize on a path corpus.
#   B. The exemption on drive-letter strings (as upstream
#      me2resh/apexyard#1740): .claude/, docs/ and *.md are exempt; source,
#      worktree source, a `..` escape and a drive-relative path are not.
#   C. require-active-ticket.sh, base against current, in sandbox forks.
#      With a real drive form of the sandbox (Git for Windows), the test
#      prints every changed verdict and checks that each change is an
#      approved one: a drive-letter path that is now exempt as its POSIX
#      spelling already was. Source, a `..` escape and a symlink into the
#      repo (#883) stay blocked. Every POSIX payload keeps its verdict.
#      Run from the repo, the base gate often got the drive-letter path
#      right by accident, so the test also runs from a directory outside
#      every repo and for a file outside every repo, where it did not.
#      Without a drive form (Linux, macOS), a made-up C:\ path runs instead:
#      its .claude/ write is allowed, and its source write stays blocked
#      because the /c drive root does not exist.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
bad=0
# Every part stops at the time budget, so the test stays under the suite's
# 120 s cap on a slow host (see _kan178-reference.sh).
: "${KAN178_EQ_BUDGET:=60}"
kan178_budget_init
total=0
check() { # LABEL WANT GOT
  total=$((total + 1))
  if [ "$2" != "$3" ]; then
    bad=$((bad + 1))
    echo "FAIL [$1]: want $(printf '%q' "$2") got $(printf '%q' "$3")" >&2
  fi
}

# shellcheck disable=SC1091
. "$HOOKS/_lib-path-resolve.sh"
# shellcheck disable=SC1091
. "$HOOKS/_lib-ticket-path-exemptions.sh"

# --- A. the transform -----------------------------------------------------------
check "drive slash" "/c/Users/a b/repo" "$(_windows_path_to_posix 'C:/Users/a b/repo')"
check "drive backslash" "/c/Users/x/repo/.claude/project-config.json" \
  "$(_windows_path_to_posix 'C:\Users\x\repo\.claude\project-config.json')"
check "lower drive" "/d/Projs/fork" "$(_windows_path_to_posix 'd:/Projs/fork')"
check "posix unchanged" "/Users/x/repo" "$(_windows_path_to_posix '/Users/x/repo')"
check "drive-relative unchanged" 'C:foo' "$(_windows_path_to_posix 'C:foo')"
check "relative unchanged" 'src/a.ts' "$(_windows_path_to_posix 'src/a.ts')"

# The transform of _portfolio_canonicalize, as a reference.
ref_transform() {
  local p="$1" drive rest
  case "$p" in
    [A-Za-z]:/*|[A-Za-z]:\\*)
      drive="${p%%:*}"
      rest="${p#*:}"
      rest="$(printf '%s' "$rest" | tr '\\' '/')"
      drive="$(printf '%s' "$drive" | tr '[:upper:]' '[:lower:]')"
      p="/${drive}${rest}"
      ;;
  esac
  printf '%s' "$p"
}
for p in 'C:\' 'C:/' 'Z:\a\b\c.txt' 'z:/a' 'C:\a/b\c' 'C:\a b\c d' 'C:/caf'$'\xc3\xa9''/x' \
         $'C:\\a\\b\n' $'C:/a\r\n' $'C:/a\r' 'C:\a\\b' 'C::/x' '1:/x' 'CC:/x' '/c/x' ''; do
  got=""
  _windows_path_to_posix_to got "$p"
  check "transform $(printf '%q' "$p")" "$(ref_transform "$p")" "$got"
done

# --- B. exemptions on drive-letter strings ----------------------------------------
exempt_rc() { if ticket_path_is_meta_exempt "$1"; then echo 0; else echo 1; fi; }
check "exempt windows .claude json" 0 "$(exempt_rc 'C:\Users\x\apexyard\.claude\project-config.json')"
check "exempt windows docs" 0 "$(exempt_rc 'C:/Users/x/apexyard/docs/guide.md')"
check "exempt windows readme" 0 "$(exempt_rc 'C:/Users/x/apexyard/README.md')"
check "gated windows source" 1 "$(exempt_rc 'C:\Users\x\apexyard\src\app.ts')"
check "gated windows worktree source" 1 "$(exempt_rc 'C:\Users\x\apexyard\.claude\worktrees\feat\src\a.ts')"
check "gated windows dot-dot escape" 1 "$(exempt_rc 'C:\Users\x\apexyard\docs\..\src\a.ts')"
check "gated drive-relative source" 1 "$(exempt_rc 'C:src\app.ts')"

# --- C. the gate, base against current ---------------------------------------------
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
make_fork() { # DIR HOOKSRC
  mkdir -p "$1"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    mkdir -p src docs .claude/session
    printf 'x\n' > src/app.ts
    git add -A
    git commit -q -m fixture
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1
mkdir -p "$WORK/outside-old" "$WORK/outside-new"
link_ok=0
if ln -s "$WORK/old/src" "$WORK/outside-old/srclink" 2>/dev/null \
   && ln -s "$WORK/new/src" "$WORK/outside-new/srclink" 2>/dev/null \
   && [ -L "$WORK/outside-new/srclink" ]; then
  link_ok=1
fi

rc_of() { # SB PATH: the gate's exit status for an Edit of PATH, run from SB
  (
    cd "$1" || exit 99
    MSYS_NO_PATHCONV=1 jq -nc --arg f "$2" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"x",new_string:"y"}}' \
      | "$1/.claude/hooks/require-active-ticket.sh" >/dev/null 2>&1
  )
  printf '%s' "$?"
}
# drive_form DIR: git's C:/ spelling of DIR, or nothing when it has none.
drive_form() {
  local g
  g=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 0
  case "$g" in [A-Za-z]:/*) printf '%s' "$g" ;; esac
}
backslash() { printf '%s' "$1" | tr '/' '\\'; }

DF_OLD=$(drive_form "$WORK/old")
DF_NEW=$(drive_form "$WORK/new")
if [ -n "$DF_NEW" ]; then
  # Each case: LABEL|REL|BLOCKED. REL is a path under the sandbox, written
  # with / or \ separators. The drive-letter spelling must now get the
  # verdict that the POSIX spelling got at the base. BLOCKED 1 also
  # requires exit 2: source, a `..` escape and worktree source stay gated.
  CASES=(
    'claude json, backslashes|\.claude\project-config.json|0'
    'claude json, slashes|/.claude/project-config.json|0'
    'docs guide|/docs/guide.md|0'
    'readme|/README.md|0'
    'source, backslashes|\src\app.ts|1'
    'source, slashes|/src/app.ts|1'
    'new source dir|/src/new/a.ts|1'
    'dot-dot escape from docs|/docs/../src/app.ts|1'
    'dot-dot escape, backslashes|\docs\..\src\app.ts|1'
    'worktree source|/.claude/worktrees/feat/src/a.ts|0'
  )
  for c in "${CASES[@]}"; do
    [ "${n_c:-0}" -eq 0 ] || kan178_budget_ok || { echo "NOTE: part C stopped at the time budget."; break; }; n_c=$(( ${n_c:-0} + 1 ))
    label=${c%%|*}; rest=${c#*|}; rel=${rest%|*}; blocked=${rest##*|}
    case "$rel" in
      '\'*) d_old="$(backslash "$DF_OLD")$rel"; d_new="$(backslash "$DF_NEW")$rel"; posix_rel=$(printf '%s' "$rel" | tr '\\' '/') ;;
      *) d_old="$DF_OLD$rel"; d_new="$DF_NEW$rel"; posix_rel=$rel ;;
    esac
    posix_base=$(rc_of "$WORK/old" "$WORK/old$posix_rel")
    drive_base=$(rc_of "$WORK/old" "$d_old")
    drive_now=$(rc_of "$WORK/new" "$d_new")
    check "drive spelling gets the POSIX verdict: $label" "$posix_base" "$drive_now"
    [ "$blocked" = 1 ] && check "stays blocked: $label" 2 "$drive_now"
    [ "$drive_base" != "$drive_now" ] && echo "CHANGED [$label]: base=$drive_base current=$drive_now (POSIX spelling: $posix_base)"
  done
  # The base gate joined a drive-letter path onto $PWD. Run from the repo,
  # that often landed back inside the repo by accident. Run from a
  # directory outside every repo, and for a file outside every repo, it did
  # not. These are the cases where L8b changes a verdict.
  NONGIT="$WORK/nongit"
  mkdir -p "$NONGIT" "$WORK/outfile-old" "$WORK/outfile-new"
  rc_from() { # CWD SB PATH
    (
      cd "$1" || exit 99
      MSYS_NO_PATHCONV=1 jq -nc --arg f "$3" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"x",new_string:"y"}}' \
        | env -u CLAUDE_CODE_SESSION_ID "$2/.claude/hooks/require-active-ticket.sh" >/dev/null 2>&1
    )
    printf '%s' "$?"
  }
  for rel in /src/app.ts /.claude/project-config.json /docs/guide.md; do
    kan178_budget_ok || break
    posix_base=$(rc_from "$NONGIT" "$WORK/old" "$WORK/old$rel")
    drive_base=$(rc_from "$NONGIT" "$WORK/old" "$DF_OLD$rel")
    drive_now=$(rc_from "$NONGIT" "$WORK/new" "$DF_NEW$rel")
    check "from outside any repo, drive spelling gets the POSIX verdict: $rel" "$posix_base" "$drive_now"
    case "$rel" in /src/*) check "from outside any repo, source stays blocked: $rel" 2 "$drive_now" ;; esac
    [ "$drive_base" != "$drive_now" ] && echo "CHANGED [from outside any repo: $rel]: base=$drive_base current=$drive_now (POSIX spelling: $posix_base)"
  done
  if kan178_budget_ok; then
    DF_OUT_OLD=$(cd "$WORK/outfile-old" && pwd -W 2>/dev/null) || DF_OUT_OLD=""
    DF_OUT_NEW=$(cd "$WORK/outfile-new" && pwd -W 2>/dev/null) || DF_OUT_NEW=""
    if [ -n "$DF_OUT_NEW" ]; then
      posix_base=$(rc_of "$WORK/old" "$WORK/outfile-old/notes.txt")
      drive_base=$(rc_of "$WORK/old" "$DF_OUT_OLD/notes.txt")
      drive_now=$(rc_of "$WORK/new" "$DF_OUT_NEW/notes.txt")
      check "file outside every repo, drive spelling gets the POSIX verdict" "$posix_base" "$drive_now"
      [ "$drive_base" != "$drive_now" ] && echo "CHANGED [file outside every repo]: base=$drive_base current=$drive_now (POSIX spelling: $posix_base)"
    fi
  fi
  if [ "$link_ok" -eq 1 ]; then
    # #883: a symlink outside the repo that points into it stays gated.
    check "stays blocked: drive-letter symlink into the repo" 2 \
      "$(rc_of "$WORK/new" "${DF_NEW%/new}/outside-new/srclink/app.ts")"
  else
    echo "NOTE: this host cannot make symlinks; the #883 symlink case did not run."
  fi
else
  check "gate made-up drive .claude write" 0 "$(rc_of "$WORK/new" 'C:\Users\x\apexyard\.claude\project-config.json')"
  check "gate made-up drive source write" 2 "$(rc_of "$WORK/new" 'C:\Users\x\apexyard\src\app.ts')"
  if [ "$link_ok" -eq 1 ]; then
    check "gate posix symlink into the repo" 2 "$(rc_of "$WORK/new" "$WORK/outside-new/srclink/app.ts")"
  fi
fi

# Every POSIX payload keeps its verdict.
for rel in /.claude/project-config.json /docs/guide.md /README.md /src/app.ts /src/new/a.ts \
           /docs/../src/app.ts /.claude/worktrees/feat/src/a.ts; do
  [ "${n_p:-0}" -eq 0 ] || kan178_budget_ok || { echo "NOTE: the POSIX control cases stopped at the time budget."; break; }; n_p=$(( ${n_p:-0} + 1 ))
  check "gate posix unchanged: $rel" "$(rc_of "$WORK/old" "$WORK/old$rel")" "$(rc_of "$WORK/new" "$WORK/new$rel")"
done

if [ "$bad" -ne 0 ]; then
  echo "FAIL: drive-letter verdicts found $bad problem(s) in $total check(s)" >&2
  exit 1
fi
echo "PASS: drive-letter verdicts ($total checks)"
