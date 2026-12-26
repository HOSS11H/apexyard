#!/bin/bash
# KAN-266, reviews of PR #10: the batched segment grep of
# block-ambient-tracker-repo.sh gives the verdict of the old per-segment grep
# when a segment ends in a carriage return (CR). It now runs grep -U, so it
# reads the same bytes as the old grep.
#
# On Git for Windows, the winget jq.exe writes CRLF for each newline of the
# command, so each line except the last reaches the gate with a CR at its
# end. Git for Windows grep drops the CRs that come just before a newline.
# The base gate (1a2f60a9) gave grep each segment with printf '%s', with no
# newline, so its grep saw the CR as the white space at the end of
# TRACKER_PATTERN and blocked. The first KAN-266 batch printed each segment
# with a newline, lost that hit, and allowed `gh pr\` + newline + ` list`
# after a qualified call (exit 0, base 2).
#
# Every case below has the same verdict on the base and on every host:
#   - Git for Windows with jq.exe: the LF cases reach the gate with CRLF line
#     ends, and the cases with a CR in the JSON get CR CR LF or a CR before
#     `;`. All of them fail on a batch that drops the CR.
#   - Linux: jq writes LF and grep keeps a CR. The LF cases are joined at the
#     backslash and blocked as one unqualified call. The cases with a CR in
#     the JSON put a CR at the end of a segment, and the test checks that the
#     gate still blocks them. A batch that drops the CR passes on Linux.
# The two cases with a space before the CR pass with or without the bug, so
# they show that the other cases test the CR. The controls show that a plain
# unqualified call is still blocked, and that qualified calls and a final
# `pr` with no white space after it still pass. The gate checks each hit of
# the batch again with the old per-segment check, so an extra hit cannot
# block. Only a lost hit can change a verdict, and the CR cases test that.
#
# HOOKS_OVERRIDE runs the cases against another hooks directory, for
# example an extracted base.

set -u

# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_test-session-isolation.sh"

SRC_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HOOKS="${HOOKS_OVERRIDE:-$SRC_ROOT/.claude/hooks}"
HOOK="$HOOKS/block-ambient-tracker-repo.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export APEXYARD_OPS_DISABLE_PIN=1
unset CLAUDE_CODE_SESSION_ID || true
PASS=0
FAIL=0

# run_case NAME EXPECTED COMMAND: feed COMMAND to the gate as the dispatcher
# does, as JSON on stdin, and compare the exit status.
run_case() {
  local name="$1" expected="$2" command="$3" rc=0
  (cd "$ROOT" && jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | "$HOOK" > "$TMP/out" 2>&1) || rc=$?
  if [ "$rc" -eq "$expected" ] && { [ "$expected" -ne 0 ] || [ ! -s "$TMP/out" ]; }; then
    echo "PASS: $name"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $name (expected $expected, got $rc)" >&2
    cat "$TMP/out" >&2
    FAIL=$((FAIL + 1))
  fi
}

# The sandbox of test_block_ambient_tracker_repo.sh: the ticket targets
# owner/project, and the checkout's origin is owner/framework.
ROOT="$TMP/different"
mkdir -p "$ROOT/.claude/session/tickets"
: > "$ROOT/.apexyard-fork"
git init -q --template= "$ROOT"
git -C "$ROOT" remote add origin "git@github.com:owner/framework.git"
printf '%s\n' 'repo=owner/project' > "$ROOT/.claude/session/tickets/demo"

run_case 'continued pr list after a --repo call is blocked' 2 \
  $'gh pr view 1 --repo owner/project\ngh pr\\\n list'
run_case 'continued issue list after a --repo call is blocked' 2 \
  $'gh issue view 1 --repo owner/project\ngh issue\\\n list'
run_case 'continued pr list after a -R call is blocked' 2 \
  $'gh pr view 1 -R owner/project\ngh pr\\\n list'
run_case 'continued issue list after a -R call is blocked' 2 \
  $'gh issue view 1 -R owner/project\ngh issue\\\n list'
run_case 'CRLF in the command: continued pr list is blocked' 2 \
  $'gh pr view 1 --repo owner/project\r\ngh pr\\\r\n list'
run_case 'CRLF in the command: continued issue list is blocked' 2 \
  $'gh issue view 1 -R owner/project\r\ngh issue\\\r\n list'
run_case 'CR before a semicolon after pr is blocked' 2 \
  $'gh pr view 1 --repo owner/project; gh pr\r; true'
run_case 'CR before a semicolon after issue is blocked' 2 \
  $'gh issue view 1 -R owner/project; gh issue\r; true'
# With a space before the CR, the space alone ends the match, so these
# pass with or without the CR. They show that the cases above test the CR.
run_case 'space before the CR: continued pr list is blocked' 2 \
  $'gh pr view 1 --repo owner/project\ngh pr \\\n list'
run_case 'space before the CR: CR before a semicolon is blocked' 2 \
  $'gh pr view 1 --repo owner/project; gh pr \r; true'
run_case 'control: plain unqualified list after a --repo call is blocked' 2 \
  $'gh pr view 1 --repo owner/project\ngh pr list'
run_case 'control: two qualified calls on two lines are allowed' 0 \
  $'gh pr view 1 --repo owner/project\ngh issue view 2 -R owner/project'
# A segment that ends in `pr` with no white space after it does not match.
run_case 'control: pr at the end of the command is allowed' 0 \
  $'gh pr view 1 --repo owner/project; echo gh pr'
run_case 'control: pr at the end of the last line is allowed' 0 \
  $'gh pr view 1 --repo owner/project\necho gh pr'

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
