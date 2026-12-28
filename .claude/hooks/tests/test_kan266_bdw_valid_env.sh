#!/bin/bash
# KAN-266, review of PR #10: an exported _BDW_VALID changes nothing in
# _lib-detect-bash-write.sh.
#
# Each public entry point copies _BDW_VALID into its own local, so that a
# nested call reuses the answer of its caller. The library sets the variable
# to empty when it loads. Without that, an exported _BDW_VALID=1 would turn
# on the literal guards and the batches for text that the library never
# checked, such as text that is not valid UTF-8.
#
# Part 1 checks the reset. After the library loads with _BDW_VALID=1 in the
# environment, the variable is empty, and _bdw_valid_for gives 0 for a
# command with an invalid byte. This part fails on 67f32c36.
# Part 2 checks the answers. The five detector functions give the same
# output with and without the exported value.
#
# HOOKS_OVERRIDE runs the test against another hooks directory.

set -u

# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_test-session-isolation.sh"

SRC_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HOOKS="${HOOKS_OVERRIDE:-$SRC_ROOT/.claude/hooks}"
LIB="$HOOKS/_lib-detect-bash-write.sh"
bad=0
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }

INVALID=$'echo hi > a\xff.txt'

# --- Part 1: the reset -------------------------------------------------------
probe=$(_BDW_VALID=1 bash -c '
  . "$1"
  printf "%s|" "${_BDW_VALID-unset}"
  f() { local _BDW_VALID="${_BDW_VALID:-}"; _bdw_valid_for "$1"; printf "%s" "$_BDW_VALID"; }
  f "$2"
' _ "$LIB" "$INVALID")
if [ "$probe" = "|0" ]; then
  echo "PASS: the library clears an exported _BDW_VALID and checks the text itself"
else
  fail "after loading with _BDW_VALID=1 exported, expected '|0' (empty, then 0 for an invalid byte), got '$probe'"
fi

# --- Part 2: the answers -----------------------------------------------------
# answers CMD...: the five detector answers for each CMD, in one shell.
answers() {
  bash -c '
    . "$1"
    shift
    for c in "$@"; do
      bash_command_appears_to_write "$c"; echo "appears=$?"
      bash_command_is_deletion_only "$c"; echo "deletion_only=$?"
      echo "-- targets"; bash_extract_write_targets "$c"; echo "rc=$?"
      echo "-- targets all"; bash_extract_write_targets "$c" all; echo "rc=$?"
      bash_command_has_unextractable_write "$c"; echo "unextractable=$?"
    done 2>&1
  ' _ "$LIB" "$@"
}
CASES=("$INVALID" $'echo \xff; cp a b' 'echo x | tee a b')
plain=$(unset _BDW_VALID; answers "${CASES[@]}")
exported=$(export _BDW_VALID=1; answers "${CASES[@]}")
if [ -n "$plain" ] && [ "$plain" = "$exported" ]; then
  echo "PASS: the detector answers are the same with an exported _BDW_VALID=1 (${#CASES[@]} commands)"
else
  fail "the detector answers differ with an exported _BDW_VALID=1"
  diff <(printf '%s\n' "$plain") <(printf '%s\n' "$exported") | head -n 20 >&2
fi

if [ "$bad" -ne 0 ]; then
  echo "FAIL: $bad problem(s)" >&2
  exit 1
fi
echo "PASS: an exported _BDW_VALID changes nothing"
