#!/usr/bin/env bash
# KAN-178 L2: is_merge_command and is_merge_command_raw must give the same
# answer as the KAN-178 base for every command.
#
# L2 adds a literal pre-check (no `merge` and no backslash means no merge)
# and skips the second scan when the continuation join changed nothing.
#   1. The base and the current functions agree on every corpus command.
#   2. Removing either pre-check literal changes some answer, so the corpus
#      pins both.
# On a slow host the checks stop at a time budget, and on macOS check 1 runs
# a fixed sample of the corpus (see _kan178-reference.sh).

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-corpus.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

kan178_reference_dir "$WORK/ref" \
  .claude/hooks/_lib-extract-pr.sh \
  .claude/hooks/_lib-tracker.sh \
  .claude/hooks/_lib-read-config.sh \
  .claude/hooks/_lib-resolution-cache.sh \
  .claude/hooks/_lib-ops-root.sh || exit 1
REF="$WORK/ref/.claude/hooks"

CORPUS=("${KAN178_MERGE_COMMANDS[@]}" "${KAN178_COMMANDS[@]}")
MUT_CASES=(
  'gh pr merge 5 --squash'
  $'gh pr mer\\\nge 5'
)

PER_CALL=1
budget_left_for() { [ $((SECONDS + PER_CALL)) -lt "$1" ]; }
timed_rc() {
  local t0=$SECONDS rc
  "$@"
  rc=$?
  local d=$((SECONDS - t0))
  [ "$d" -gt "$PER_CALL" ] && PER_CALL=$d
  return "$rc"
}

kan178_budget_init
# Three quarters of the budget, and no budget on CI (see _kan178-reference.sh).
MAIN_END=$((SECONDS + (KAN178_DEADLINE - SECONDS) * 3 / 4))
FAILS=0

# answers LIBDIR [INDEX_FILE]: print "<index> <is_merge_command>
# <is_merge_command_raw>" for the corpus commands that kan178_take picks,
# inside the budget, or for exactly the indexes in INDEX_FILE.
answers() {
  local lib="$1" from="${2:-}"
  (
    # shellcheck disable=SC1091
    . "$lib/_lib-extract-pr.sh"
    if [ -n "$from" ]; then
      while IFS=' ' read -r i _ <&3; do
        is_merge_command "${CORPUS[$i]}"
        a=$?
        is_merge_command_raw "${CORPUS[$i]}"
        b=$?
        printf '%s %s %s\n' "$i" "$a" "$b"
      done 3< "$from"
      exit 0
    fi
    i=0
    k=0
    for c in "${CORPUS[@]}"; do
      if kan178_take "$i"; then
        [ "$k" -eq 0 ] || budget_left_for "$MAIN_END" || break
        timed_rc is_merge_command "$c"
        a=$?
        timed_rc is_merge_command_raw "$c"
        b=$?
        printf '%s %s %s\n' "$i" "$a" "$b"
        k=$((k + 1))
      fi
      i=$((i + 1))
    done
  )
}

answers "$REF" > "$WORK/old.txt"
n=0
while IFS= read -r _; do n=$((n + 1)); done < "$WORK/old.txt"
answers "$HOOKS" "$WORK/old.txt" > "$WORK/new.txt"
bad=0
while IFS=' ' read -r i oa ob <&3 && IFS=' ' read -r _ na nb <&4; do
  if [ "$oa" != "$na" ] || [ "$ob" != "$nb" ]; then
    bad=$((bad + 1))
    echo "MISMATCH: base=$oa/$ob current=$na/$nb for: $(printf '%q' "${CORPUS[$i]}")" >&2
  fi
done 3< "$WORK/old.txt" 4< "$WORK/new.txt"
kan178_report "merge parser corpus" "$n" "${#CORPUS[@]}" "$bad" || FAILS=$((FAILS + 1))

# Each pre-check literal is pinned: remove it, and some answer changes.
(
  # shellcheck disable=SC1091
  . "$REF/_lib-extract-pr.sh"
  j=0
  for c in "${MUT_CASES[@]}"; do
    [ "$j" -eq 0 ] || budget_left_for "$KAN178_DEADLINE" || break
    timed_rc is_merge_command "$c"
    printf '%s\n' "$?"
    j=$((j + 1))
  done
) > "$WORK/mut-old.txt"
m=0
MUT_OLD=()
while IFS= read -r v; do MUT_OLD[m]=$v; m=$((m + 1)); done < "$WORK/mut-old.txt"

if [ "$m" -lt "${#MUT_CASES[@]}" ]; then
  # The pin check needs every mutation case, so it runs only when all ran.
  kan178_partial "$m" "${#MUT_CASES[@]}" "the merge pre-check pin cases" \
    || FAILS=$((FAILS + 1))
fi
if [ "$m" -eq "${#MUT_CASES[@]}" ]; then
  count=$(
    # shellcheck disable=SC1091
    . "$HOOKS/_lib-extract-pr.sh"
    printf '%s' "${#_MERGE_PRECHECK_ANYWHERE[@]}"
  )
  idx=0
  unpinned=0
  while [ "$idx" -lt "$count" ]; do
    if ! (
      # shellcheck disable=SC1091
      . "$HOOKS/_lib-extract-pr.sh"
      unset "_MERGE_PRECHECK_ANYWHERE[$idx]"
      _MERGE_PRECHECK_ANYWHERE=("${_MERGE_PRECHECK_ANYWHERE[@]}")
      k=0
      for c in "${MUT_CASES[@]}"; do
        is_merge_command "$c"
        [ "$?" != "${MUT_OLD[$k]}" ] && exit 0
        k=$((k + 1))
      done
      exit 1
    ); then
      unpinned=$((unpinned + 1))
      echo "UNPINNED: removing merge pre-check literal $idx changed no answer" >&2
    fi
    idx=$((idx + 1))
  done
  if [ "$unpinned" -eq 0 ]; then
    echo "PASS: both merge pre-check literals are pinned"
  else
    FAILS=$((FAILS + 1))
  fi
fi

if [ "$FAILS" -gt 0 ]; then
  echo "FAIL: merge parser equivalence ($FAILS check group(s) failed)" >&2
  exit 1
fi
echo "PASS: merge parser equivalence"
