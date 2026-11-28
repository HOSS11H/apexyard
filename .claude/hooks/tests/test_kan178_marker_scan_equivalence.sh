#!/usr/bin/env bash
# KAN-178 L9: warn-unqualified-review-marker.sh takes each marker's file
# name with ${MARKER##*/} instead of basename. Its SessionStart scan must
# print what the base hook printed for the same reviews directory: qualified
# markers, recent and old bare-number markers, junk names and names with
# spaces. The test runs the base and current hook in two sandbox forks and
# compares exit status, stdout and stderr.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1

make_fork() { # DIR HOOKSRC
  mkdir -p "$1/.claude/session/reviews"
  ( cd "$1" && git init -q && : > .apexyard-fork ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  local r="$1/.claude/session/reviews" f
  for f in 'o__r__1-rex.approved' 'o__r__2-ceo.approved' '7-rex.approved' '8-ceo.approved' \
           '9-security.approved' '10-design.approved' '11-architecture.approved' '12-bogus.approved' \
           'notes.approved' 'a b-rex.approved' '13-rex.approved.bak'; do
    printf 'x\n' > "$r/$f"
  done
  for f in 20 21 22 23 24 25 26 27 28 29 30 31; do
    printf 'x\n' > "$r/$f-rex.approved"
    touch -t 202001010000 "$r/$f-rex.approved"
  done
}
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1

bad=0
for payload in '{"hook_event_name":"SessionStart","source":"startup"}' \
               '{"hook_event_name":"PostToolUse","tool_input":{"command":"ls .claude/session/reviews/7-rex.approved"}}'; do
  for side in old new; do
    (
      cd "$WORK/$side" || exit 99
      printf '%s' "$payload" | "$WORK/$side/.claude/hooks/warn-unqualified-review-marker.sh" > "$WORK/$side.out" 2> "$WORK/$side.err"
    )
    printf '%s\n' "$?" > "$WORK/$side.rc"
    G=$(git -C "$WORK/$side" rev-parse --show-toplevel)
    for k in out err rc; do
      sed -e "s|$G|<SB>|g" -e "s|$WORK/$side|<SB>|g" "$WORK/$side.$k" > "$WORK/$side.$k.n"
    done
  done
  for k in out err rc; do
    if ! cmp -s "$WORK/old.$k.n" "$WORK/new.$k.n"; then
      bad=$((bad + 1))
      echo "MISMATCH [$payload $k] (< base, > current)" >&2
      diff "$WORK/old.$k.n" "$WORK/new.$k.n" | head -n 10 >&2
    fi
  done
  [ -s "$WORK/new.err" ] || { echo "FAIL: the fixture printed no warning, so it proves nothing" >&2; bad=$((bad + 1)); }
done
kan178_report "unqualified-marker scan" 2 2 "$bad" || exit 1
