#!/usr/bin/env bash
# KAN-178 L8b, review round 1 (Hakim A1): in a Bash write target a
# backslash is a shell escape, not a path separator. `C:/Use\rs/...` writes
# C:/Users/.... L8b must not map such a target to /c/Use/rs/..., which sits
# in no repo and would be exempt. The base needs a ticket for it.
#
# The sandbox is an ops fork with no ticket marker of any kind, and the
# gate runs from inside it. Each case must give the base verdict, and the
# source writes must block on both sides. On Git for Windows the target is
# the real drive-letter path of the sandbox; elsewhere a made-up C:/ path
# stands in. On a slow host the cases stop at a time budget.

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

make_fork() { # DIR HOOKSRC
  mkdir -p "$1/src" "$1/.claude/session"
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
}
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1

# with_backslash DIR: the drive-letter spelling of DIR with a backslash put
# inside its first component after the drive (C:/Users -> C:/Use\rs).
with_backslash() {
  local g
  g=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)
  case "$g" in
    [A-Za-z]:/??*) printf '%s' "${g:0:6}\\${g:6}" ;;
    *) printf 'C:/Use\\rs/x/%s' "${1##*/}" ;;
  esac
}
rc_bash() { # SB COMMAND
  (
    cd "$1" || exit 99
    MSYS_NO_PATHCONV=1 jq -nc --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | "$1/.claude/hooks/require-active-ticket.sh" >/dev/null 2>&1
  )
  printf '%s' "$?"
}

bad=0
total=0
compared=0
for rel in /src/app.ts /src/new.ts /.claude/x.json /docs/x.md; do
  kan178_budget_ok || { echo "NOTE: stopped at the time budget."; break; }
  t_old="$(with_backslash "$WORK/old")$rel"
  t_new="$(with_backslash "$WORK/new")$rel"
  old=$(rc_bash "$WORK/old" "echo x > $t_old")
  new=$(rc_bash "$WORK/new" "echo x > $t_new")
  total=$((total + 1)); compared=$((compared + 1))
  if [ "$old" != "$new" ]; then
    echo "FAIL [$rel]: base exit $old, current exit $new for a Bash target with a backslash" >&2
    bad=$((bad + 1))
  fi
  case "$rel" in
    /src/*)
      if [ "$new" != 2 ]; then
        echo "FAIL [$rel]: a source write with no ticket must block (exit $new)" >&2
        bad=$((bad + 1))
      fi
      ;;
  esac
done
kan178_report "Bash targets with a backslash" "$compared" 4 "$bad" || exit 1
