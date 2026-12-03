#!/usr/bin/env bash
# KAN-178, operator decision of KAN-178 comment 13150: the migration gate
# maps drive-letter paths (C:\..., C:/...) to /c/... as L8b does, so its
# patterns, which need `/`, see them. A migration-path Edit or Write with no
# migration ticket must then block on Windows, as it does on Linux. A Bash
# target maps only when Bash writes it as typed (_bash_drive_word_is_plain).
# A target with a backslash, a quote, a `$`, a glob or backticks keeps its
# base handling (review rounds 1 and 2).
#
# An ops fork with no ticket marker of any kind runs the base gate and the
# current gate on the same payloads. The test prints each verdict that
# changed and checks the verdicts the decision asks for. On Git for Windows
# the paths are the real drive-letter spelling of the fork; elsewhere a
# made-up C:\ path stands in. On a slow host the cases stop at a time
# budget, and on macOS they run a fixed sample.
#
# A blocked case prints "Path matched migration pattern: <path>". For each
# Bash case that must keep its base handling, the current gate must print
# the base line, word for word. The unfixed code prints the /c/... form
# there, so a revert fails this test on every system (Hakim, R2-A2). For the
# plain Bash case the current gate must print the /c/... form.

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
kan178_budget_init
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
# shellcheck disable=SC1091
. "$HOOKS/_lib-path-resolve.sh"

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
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1

drive_of() { # DIR: git's C:/ spelling, or a made-up one off Windows
  local g
  g=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)
  case "$g" in
    [A-Za-z]:/*) printf '%s' "$g" ;;
    *) printf 'C:/Users/x/%s' "${1##*/}" ;;
  esac
}
# run_of SB KIND PATH-OR-COMMAND: set RC, and LINE to the "Path matched"
# line of the block message, with the sandbox name written as SIDE.
run_of() {
  local payload l
  case "$2" in
    edit) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg f "$3" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"a",new_string:"b"}}') ;;
    bash) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}') ;;
  esac
  (
    cd "$1" || exit 99
    PATH="$1/bin:$PATH" "$1/.claude/hooks/require-migration-ticket.sh" <<<"$payload" >/dev/null 2>"$WORK/err"
  )
  RC=$?
  LINE=""
  while IFS= read -r l || [ -n "$l" ]; do
    l=${l%$'\r'}
    case "$l" in
      'Path matched migration pattern: '*) LINE=${l#Path matched migration pattern: }; break ;;
    esac
  done < "$WORK/err"
  LINE=$(side_free "$LINE")
}
# side_free TEXT: TEXT with the sandbox names /old/ and /new/ written /SIDE/.
side_free() {
  local s="$1" a="/old/" b="/new/" n="/SIDE/"
  s=${s//"$a"/"$n"}
  s=${s//"$b"/"$n"}
  printf '%s' "$s"
}
bs() { printf '%s' "$1" | tr '/' '\\'; }

bad=0
compared=0
check() { # LABEL WANT GOT
  [ "$2" = "$3" ] || { echo "FAIL [$1]: want $2, got $3" >&2; bad=$((bad + 1)); }
}
D_OLD=$(drive_of "$WORK/old")
D_NEW=$(drive_of "$WORK/new")
# LABEL|KIND|SPELLING|REL|WANT  (WANT "base" means the base verdict)
CASES=(
  'Edit, drive slashes, migration|edit|slash|/migrations/001.sql|2'
  'Edit, drive backslashes, migration|edit|back|/migrations/002.sql|2'
  'Edit, drive slashes, source|edit|slash|/src/app.ts|base'
  'Edit, drive backslashes, source|edit|back|/src/app.ts|base'
  'Edit, POSIX, migration|edit|posix|/migrations/003.sql|base'
  'Bash, drive slashes, migration|bash|slash|/migrations/004.sql|2'
  'Bash, drive with a backslash, migration|bash|escape|/migrations/005.sql|base'
  'Bash, drive with empty double quotes, migration|bash|dquote|/migrations/006.sql|base'
  'Bash, drive with empty single quotes, migration|bash|squote|/migrations/007.sql|base'
  'Bash, drive with an unset variable, migration|bash|emptyvar|/migrations/008.sql|base'
  'Bash, drive with a glob, migration|bash|glob|/migrations/009.sql|base'
  'Bash, drive with a command substitution, migration|bash|cmdsub|/migrations/010.sql|base'
  'Bash, drive with backticks, migration|bash|backtick|/migrations/011.sql|base'
)
j=-1
for c in "${CASES[@]}"; do
  j=$((j + 1))
  kan178_take "$j" || continue
  [ "$compared" -eq 0 ] || kan178_budget_ok || { echo "NOTE: stopped at the time budget."; break; }
  IFS='|' read -r label kind spell rel want <<<"$c"
  rc_old=""
  rc_new=""
  line_old=""
  line_new=""
  for side in old new; do
    d=$D_OLD; [ "$side" = new ] && d=$D_NEW
    case "$spell" in
      slash) p="$d$rel" ;;
      back) p="$(bs "$d$rel")" ;;
      posix) p="$WORK/$side$rel" ;;
      escape) p="${d:0:6}\\${d:6}$rel" ;;
      dquote) p="${d:0:6}\"\"${d:6}$rel" ;;
      squote) p="${d:0:6}''${d:6}$rel" ;;
      emptyvar) p="${d:0:6}\${KAN178_UNSET_X}${d:6}$rel" ;;
      glob) p="${d:0:5}?${d:6}$rel" ;;
      cmdsub) p="${d:0:6}\$(true)${d:6}$rel" ;;
      backtick) p="${d:0:6}\`true\`${d:6}$rel" ;;
    esac
    case "$kind" in
      edit) arg=$p ;;
      bash) arg="echo x > $p" ;;
    esac
    run_of "$WORK/$side" "$kind" "$arg"
    if [ "$side" = old ]; then rc_old=$RC; line_old=$LINE; else rc_new=$RC; line_new=$LINE; fi
  done
  [ "$want" = base ] && want=$rc_old
  check "$label" "exit $want" "exit $rc_new"
  if [ "$kind" = bash ]; then
    if [ "$spell" = slash ]; then
      # The plain word maps: the block message names its /c/... form.
      check "$label: Path matched line" "$(side_free "$(_windows_path_to_posix "$D_NEW$rel")")" "$line_new"
    else
      check "$label: Path matched line" "'$line_old'" "'$line_new'"
    fi
  fi
  [ "$rc_old" != "$rc_new" ] && echo "CHANGED [$label]: base=$rc_old current=$rc_new"
  compared=$((compared + 1))
done
kan178_report "migration gate on drive-letter paths" "$compared" "${#CASES[@]}" "$bad" || exit 1
