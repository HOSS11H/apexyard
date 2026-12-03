#!/usr/bin/env bash
# KAN-178, operator decision after review round 2 ("keep the old verdict,
# and track the rest under KAN-213"), widened for Hakim's review round 3
# (R3-A1): a drive-letter path that native Windows can read as another path
# keeps its base verdict. L8b does not map it, in the ticket gate or in the
# migration gate, for a Bash target or for an Edit or Write path. Such a
# path has one of these:
#   - a `..` segment. On Windows `C:/missing/../x` reaches x, but its /c/...
#     form hides x behind a missing directory (Hakim, review round 2).
#   - a segment that ends in a dot, other than `.`. Windows drops the dot,
#     so `<repo>./src/app.ts` writes <repo>/src/app.ts, and Git Bash finds
#     no <repo>. directory. A native program such as curl writes there.
#   - a colon after the drive colon. That is NTFS stream syntax:
#     `<repo>::$INDEX_ALLOCATION/src/app.ts` also names <repo>/src/app.ts.
# The mapped path got a weaker verdict than base. KAN-213 tracks the same
# spellings in the POSIX form, which the base allows too.
#
# Part 1: _drive_path_is_ambiguous on each spelling and on look-alikes.
#   Builtins only.
# Part 2: each gate, base against current, in an ops fork with no ticket
#   marker of any kind, run from inside it. On Git for Windows the paths
#   use the real drive-letter path of the fork; elsewhere a made-up
#   C:/Users/x/fork stands in.
#   - Each ambiguous case must give the base exit code and the base block
#     line: "Target:" for the ticket gate, "Path matched migration
#     pattern:" for the migration gate. The unfixed code maps the path and
#     prints its /c/... form there, or allows it and prints no line, so
#     removing the rule fails this test on every system, not only on
#     Windows.
#   - The posixdot case is the POSIX form of a dot segment. The rule does
#     not touch it, so it gives the base verdict too (KAN-213).
#   - Each control has a dot only inside a name, or a `.` segment, so it
#     must still map: the current gate prints its /c/... form.
#   Each case marked "block" must exit 2.
# On a slow host part 2 stops at a time budget, and on macOS it runs a fixed
# sample (see _kan178-reference.sh).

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

# --- Part 1. Ambiguous spellings and look-alikes ----------------------------
# shellcheck disable=SC1091
. "$HOOKS/_lib-path-resolve.sh"
if ! declare -F _drive_path_is_ambiguous >/dev/null 2>&1; then
  echo "FAIL: _lib-path-resolve.sh has no _drive_path_is_ambiguous" >&2
  bad=$((bad + 1))
else
  # PATH|WANT (0: ambiguous)
  SEGS=(
    'C:/a/../b|0' 'C:\a\..\b|0' 'C:/a\..\b|0' 'C:/..|0' 'C:\..|0' 'C:/../x|0'
    '..|0' '../x|0' 'x/..|0' '/c/a/../b|0' 'C:/a//..//b|0'
    'C:/a./b|0' 'C:\a.\b|0' 'C:/a/b.|0' 'C:/a.|0' 'C:/a../b|0' 'C:/.../x|0'
    'C:/a/b..|0' 'C:/a/x.y./z|0'
    'C:/a::$INDEX_ALLOCATION/b|0' 'C:\a::$INDEX_ALLOCATION\b|0'
    'C:/a:$I30:$INDEX_ALLOCATION/b|0' 'C:/x/a.ts:s|0' 'C:/a:/b|0'
    'C:/a..b|1' 'C:/a/..b|1' 'C:/a/./b|1' 'C:\a\.\b|1' 'C:/./a|1' 'C:/a/.|1'
    'C:/a.b/x|1' 'C:/.github/x|1' 'C:/a/x.y.z|1' 'C:/a/.hidden.b.ts|1'
    'C:/a/b|1' 'c:\a\b|1' '/c/a/b|1' '|1'
  )
  for s in "${SEGS[@]}"; do
    p=${s%|*}; want=${s##*|}
    _drive_path_is_ambiguous "$p"
    got=$?
    if [ "$got" -ne "$want" ]; then
      echo "FAIL [$p]: _drive_path_is_ambiguous gave $got, want $want" >&2
      bad=$((bad + 1))
    fi
  done
  echo "part 1: checked ${#SEGS[@]} paths"
fi

# --- Part 2. The gates, base against current --------------------------------
kan178_budget_init
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1

# Both forks are named fork, so a made-up drive path is the same on both
# sides. On Windows the real paths differ only in /base/ or /now/.
make_fork() { # DIR HOOKSRC
  mkdir -p "$1/src" "$1/migrations" "$1/.claude/session" "$1/bin"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    printf 'x\n' > src/app.ts
    git add -A
    git commit -q -m fixture
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
  printf '#!/bin/bash\nexit 99\n' > "$1/bin/gh"
  chmod +x "$1/bin/gh"
}
make_fork "$WORK/base/fork" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/now/fork" "$HOOKS" || exit 1

# drive_of DIR: git's C:/ spelling of DIR, or a made-up one off Windows.
drive_of() {
  local g
  g=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)
  case "$g" in
    [A-Za-z]:/?*) printf '%s' "$g" ;;
    *) printf 'C:/Users/x/fork' ;;
  esac
}
# side_free TEXT: TEXT with the fork's side name written SIDE, in the / and
# the \ spellings: /base/fork and /now/fork become /SIDE/fork.
side_free() {
  local s="$1" a="/base/fork" b="/now/fork" n="/SIDE/fork"
  local ab='\base\fork' bb='\now\fork' nb='\SIDE\fork'
  s=${s//"$a"/"$n"}
  s=${s//"$b"/"$n"}
  s=${s//"$ab"/"$nb"}
  s=${s//"$bb"/"$nb"}
  printf '%s' "$s"
}
# spell KIND DRIVEPATH REL: set P to the path.
spell() {
  local g="$2" sl='/' bs='\'
  case "$1" in
    missing) P="${g:0:2}/zzq_nonexist/..${g:2}$3" ;;
    missing_bs) P="${g:0:2}/zzq_nonexist/..${g:2}$3"; P=${P//"$sl"/"$bs"} ;;
    lead) P="${g:0:2}/..${g:2}$3" ;;
    dotseg) P="$g.$3" ;;
    dotseg_bs) P="$g.$3"; P=${P//"$sl"/"$bs"} ;;
    ads) P="$g::\$INDEX_ALLOCATION$3" ;;
    ads_i30) P="$g:\$I30:\$INDEX_ALLOCATION$3" ;;
    posixdot) P="$(_windows_path_to_posix "$g").$3" ;;
    inside|control) P="$g$3" ;;
  esac
}
# run_gate GATE TOOL FORK PATH: set RC and LINE, the block line of GATE.
run_gate() {
  local hook prefix payload l
  case "$1" in
    ticket) hook=require-active-ticket.sh; prefix='Target: ' ;;
    mig) hook=require-migration-ticket.sh; prefix='Path matched migration pattern: ' ;;
  esac
  case "$2" in
    bash) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg c "echo x > $4" '{tool_name:"Bash",tool_input:{command:$c}}') ;;
    curl) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg c "curl -s -o $4 https://example.invalid/x" '{tool_name:"Bash",tool_input:{command:$c}}') ;;
    edit) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg f "$4" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"a",new_string:"b"}}') ;;
  esac
  (
    cd "$3" || exit 99
    PATH="$3/bin:$PATH" "$3/.claude/hooks/$hook" <<<"$payload" >/dev/null 2>"$WORK/err"
  )
  RC=$?
  LINE=""
  while IFS= read -r l || [ -n "$l" ]; do
    l=${l%$'\r'}
    case "$l" in
      "$prefix"*) LINE=${l#"$prefix"}; break ;;
    esac
  done < "$WORK/err"
  LINE=$(side_free "$LINE")
}

D_BASE=$(drive_of "$WORK/base/fork")
D_NOW=$(drive_of "$WORK/now/fork")
# GATE|TOOL|KIND|REL|BLOCK. BLOCK 1: the case must exit 2. The first four
# cases and every eighth one form the macOS sample.
CASES=(
  'ticket|edit|missing|/src/app.ts|1'
  'ticket|curl|dotseg|/src/app.ts|1'
  'ticket|edit|ads|/src/app.ts|1'
  'mig|bash|missing|/migrations/001.sql|1'
  'ticket|bash|missing|/src/app.ts|1'
  'ticket|edit|control|/src/a..b.ts|1'
  'mig|edit|missing|/migrations/002.sql|1'
  'ticket|edit|missing_bs|/src/app.ts|0'
  'ticket|edit|dotseg|/src/app.ts|1'
  'ticket|curl|control|/src/app.ts|1'
  'ticket|curl|posixdot|/src/app.ts|0'
  'ticket|edit|inside|/docs/../src/app.ts|1'
  'ticket|bash|inside|/docs/../src/app.ts|1'
  'ticket|edit|lead|/src/app.ts|0'
  'ticket|bash|control|/src/a..b.ts|1'
  'mig|edit|missing_bs|/migrations/003.sql|0'
  'mig|edit|inside|/src/../migrations/004.sql|1'
  'mig|edit|control|/migrations/a..b.sql|1'
  'ticket|edit|ads_i30|/src/app.ts|1'
  'ticket|edit|dotseg_bs|/src/app.ts|0'
  'mig|curl|dotseg|/migrations/005.sql|1'
  'mig|edit|ads|/migrations/006.sql|1'
  'ticket|edit|control|/src/.hidden.b.ts|1'
  'ticket|edit|control|/src/./app.ts|1'
  'mig|edit|dotseg_bs|/migrations/007.sql|0'
)
compared=0
j=-1
for c in "${CASES[@]}"; do
  j=$((j + 1))
  kan178_take "$j" || continue
  [ "$compared" -eq 0 ] || kan178_budget_ok || { echo "NOTE: part 2 stopped at the time budget."; break; }
  IFS='|' read -r gate tool kind rel block <<<"$c"
  label="$gate $tool $kind $rel"
  spell "$kind" "$D_BASE" "$rel"
  run_gate "$gate" "$tool" "$WORK/base/fork" "$P"
  rc_base=$RC; line_base=$LINE
  spell "$kind" "$D_NOW" "$rel"
  run_gate "$gate" "$tool" "$WORK/now/fork" "$P"
  rc_now=$RC; line_now=$LINE
  compared=$((compared + 1))
  if [ "$kind" = control ]; then
    want=$(side_free "$(_windows_path_to_posix "$P")")
    if [ "$line_now" != "$want" ]; then
      echo "FAIL [$label]: current line '$line_now', want the mapped '$want'" >&2
      bad=$((bad + 1))
    fi
  else
    if [ "$rc_base" != "$rc_now" ]; then
      echo "FAIL [$label]: base exit $rc_base, current exit $rc_now for: $P" >&2
      bad=$((bad + 1))
    fi
    if [ "$line_base" != "$line_now" ]; then
      echo "FAIL [$label]: base line '$line_base', current line '$line_now'" >&2
      bad=$((bad + 1))
    fi
  fi
  if [ "$block" = 1 ] && [ "$rc_now" != 2 ]; then
    echo "FAIL [$label]: a write with no ticket and no exemption must block (exit $rc_now)" >&2
    bad=$((bad + 1))
  fi
  [ -z "${KAN178_TRACE:-}" ] || echo "TRACE [$label]: base $rc_base '$line_base' | now $rc_now '$line_now'"
done
kan178_report "drive-letter paths that Windows reads as another path" "$compared" "${#CASES[@]}" "$bad" || exit 1
