#!/usr/bin/env bash
# KAN-178, review round 1 (Rex A2): a hook that finds its directory with
# ${0%/*} must end with the value of $(cd "$(dirname "$0")" && pwd). For
# /a/b//x.sh, ${0%/*} is /a/b/ where dirname gives /a/b, so a trailing slash
# must take the old command.
#
# Each hook runs under bash -x through several spellings of its own path,
# and the last value it assigns to its directory variable must equal the
# old command's value for that spelling.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/h"
cp "$HOOKS"/*.sh "$WORK/h/"
H="$WORK/h"
bad=0
total=0
# HOOK|VARIABLE
for entry in require-active-ticket.sh:_RATC_HOOK_DIR require-migration-ticket.sh:HOOK_DIR \
             warn-review-marker-write.sh:HOOK_DIR block-reviewer-repo-mutation.sh:HOOK_DIR \
             warn-unqualified-review-marker.sh:HOOK_DIR; do
  hook=${entry%%:*}; var=${entry#*:}
  for p in "$H/$hook" "$H//$hook" "$H/./$hook" "$WORK//h/$hook"; do
    want=$(cd "$(dirname "$p")" && pwd)
    got=$(cd "$WORK" && printf '{"tool_input":{"command":"ls x.approved"}}' | PS4='+ ' bash -x "$p" 2>&1 >/dev/null \
      | sed -n "s/^+* $var=//p" | tail -n 1)
    # bash -x quotes a value that needs it.
    got=${got#\'}; got=${got%\'}
    total=$((total + 1))
    if [ "$got" != "$want" ]; then
      echo "FAIL [$hook via $p]: $var=$got, dirname gives $want" >&2
      bad=$((bad + 1))
    fi
  done
done
if [ "$bad" -ne 0 ]; then
  echo "FAIL: hook dir found $bad mismatch(es) in $total case(s)" >&2
  exit 1
fi
echo "PASS: hook dir matched the dirname command in $total of $total case(s)"
