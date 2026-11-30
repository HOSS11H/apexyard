#!/usr/bin/env bash
# KAN-178, review round 1 (Hakim A2, Rex A3): a preset
# _LIB_HOOK_INPUT_SOURCED flag must not leave the Bash dispatcher or a gate
# without its payload reader. Before the fix the library returned early, the
# dispatcher called a missing function and exited 127, and no gate ran.
#
#   1. With the flag preset, the library still defines both functions.
#   2. With the flag preset, a payload the gates block is still blocked:
#      a force push through the dispatcher, and an Edit of a source file
#      with no ticket through require-active-ticket.sh.
#   3. A library that loads without the functions makes the dispatcher and
#      the gate fail closed: exit 2 with a message.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
bad=0
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }

# 1.
got=$(_LIB_HOOK_INPUT_SOURCED=1 bash -c '. "$1"; declare -F hook_read_stdin hook_json_fields | wc -l | tr -d " "' _ "$HOOKS/_lib-hook-input.sh")
[ "$got" = 2 ] || fail "with the flag preset the library defined $got of 2 functions"

make_fork() { # DIR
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
  cp -R "$HOOKS" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
SB="$WORK/fork"
make_fork "$SB" || exit 1
run() { # HOOK PAYLOAD [ENV=VALUE]: print the exit status, keep stderr
  (
    cd "$SB" || exit 99
    printf '%s' "$2" | env ${3:+"$3"} "$SB/.claude/hooks/$1" >/dev/null 2>"$WORK/err"
  )
  printf '%s' "$?"
}
PUSH=$(jq -nc '{tool_name:"Bash",tool_input:{command:"git push --force origin feature"}}')
EDIT=$(MSYS_NO_PATHCONV=1 jq -nc --arg f "$SB/src/app.ts" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"x",new_string:"y"}}')

# 2.
rc=$(run dispatch-bash.sh "$PUSH" _LIB_HOOK_INPUT_SOURCED=1)
[ "$rc" = 2 ] || fail "dispatcher with the flag preset gave exit $rc for a force push, want 2 ($(head -c 200 "$WORK/err"))"
rc=$(run require-active-ticket.sh "$EDIT" _LIB_HOOK_INPUT_SOURCED=1)
[ "$rc" = 2 ] || fail "ticket gate with the flag preset gave exit $rc for an Edit with no ticket, want 2"

# 3. A library file that defines nothing.
cp "$SB/.claude/hooks/_lib-hook-input.sh" "$WORK/lib.bak"
printf '%s\n' '# defines nothing' > "$SB/.claude/hooks/_lib-hook-input.sh"
rc=$(run dispatch-bash.sh "$(jq -nc '{tool_name:"Bash",tool_input:{command:"git status"}}')")
{ [ "$rc" = 2 ] && grep -q 'fails closed' "$WORK/err"; } || fail "dispatcher with an empty library gave exit $rc, want 2 with a message"
rc=$(run require-active-ticket.sh "$EDIT")
{ [ "$rc" = 2 ] && grep -q 'fails closed' "$WORK/err"; } || fail "ticket gate with an empty library gave exit $rc, want 2 with a message"
cp "$WORK/lib.bak" "$SB/.claude/hooks/_lib-hook-input.sh"

if [ "$bad" -ne 0 ]; then
  echo "FAIL: input library guard found $bad problem(s)" >&2
  exit 1
fi
echo "PASS: input library guard (preset flag and empty library both fail closed or still block)"
