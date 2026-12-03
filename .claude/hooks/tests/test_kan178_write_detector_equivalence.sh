#!/usr/bin/env bash
# KAN-178 L1: bash_command_appears_to_write must give the same answer as the
# KAN-178 base for every command.
#
# L1 adds a literal pre-check that returns "no write" without a process when
# no matcher can match. L1b adds one union grep before the matcher chain.
# Both must keep every answer. This test proves it three ways:
#   1. The base and the current function agree on every corpus command.
#   2. Removing any one literal from the pre-check changes some answer, so
#      the corpus pins every literal.
#   3. Removing any one part from the union grep changes some answer, so the
#      corpus pins every part.
# Checks 2 and 3 mutate copies of the pre-check data in a subshell only.
#
# Each check prints how many cases it compared. On a slow host the checks
# stop at a time budget, and on macOS checks 1 to 3 run a fixed sample of
# corpus commands and elements (see _kan178-reference.sh).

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
  .claude/hooks/_lib-detect-bash-write.sh \
  .claude/hooks/_lib-command-scrub.sh || exit 1
REF="$WORK/ref/.claude/hooks"

# Checks 2 and 3 run on KAN178_WRITE_MUT_CASES (_kan178-corpus.sh), which
# test_kan178_prefilter_drift.sh also reads.
MUT_CASES=("${KAN178_WRITE_MUT_CASES[@]}")

PER_CALL=1
# budget_left_for SLICE_END — 0 while one more call fits before SLICE_END.
budget_left_for() {
  [ $((SECONDS + PER_CALL)) -lt "$1" ]
}
# timed_eval VAR CMD... — run CMD, store its status in VAR, update PER_CALL.
timed_rc() {
  local t0=$SECONDS rc
  "$@"
  rc=$?
  local d=$((SECONDS - t0))
  [ "$d" -gt "$PER_CALL" ] && PER_CALL=$d
  return "$rc"
}

kan178_budget_init
# Half the budget, and no budget on CI (see _kan178-reference.sh).
MAIN_END=$((SECONDS + (KAN178_DEADLINE - SECONDS) / 2))
FAILS=0

# --- 1. Corpus equivalence -------------------------------------------------
# Run the base function first, inside half the budget, on the commands that
# kan178_take picks. Then run the current function on exactly the commands
# the base run reached.
(
  # shellcheck disable=SC1091
  . "$REF/_lib-detect-bash-write.sh"
  i=0
  k=0
  for c in "${KAN178_COMMANDS[@]}"; do
    if kan178_take "$i"; then
      [ "$k" -eq 0 ] || budget_left_for "$MAIN_END" || break
      timed_rc bash_command_appears_to_write "$c"
      printf '%s %s\n' "$i" "$?"
      k=$((k + 1))
    fi
    i=$((i + 1))
  done
) > "$WORK/old.txt"
n=0
while IFS= read -r _; do n=$((n + 1)); done < "$WORK/old.txt"
(
  # shellcheck disable=SC1091
  . "$HOOKS/_lib-detect-bash-write.sh"
  while IFS=' ' read -r i _ <&3; do
    bash_command_appears_to_write "${KAN178_COMMANDS[$i]}"
    printf '%s %s\n' "$i" "$?"
  done 3< "$WORK/old.txt"
) > "$WORK/new.txt"
bad=0
while IFS=' ' read -r i old <&3 && IFS=' ' read -r _ new <&4; do
  if [ "$old" != "$new" ]; then
    bad=$((bad + 1))
    echo "MISMATCH: base=$old current=$new for: $(printf '%q' "${KAN178_COMMANDS[$i]}")" >&2
  fi
done 3< "$WORK/old.txt" 4< "$WORK/new.txt"
kan178_report "appears_to_write corpus" "$n" "${#KAN178_COMMANDS[@]}" "$bad" || FAILS=$((FAILS + 1))

# --- 2 and 3. Each literal and each union part is pinned -------------------
# Base answers for the mutation cases.
(
  # shellcheck disable=SC1091
  . "$REF/_lib-detect-bash-write.sh"
  j=0
  for c in "${MUT_CASES[@]}"; do
    [ "$j" -eq 0 ] || budget_left_for "$KAN178_DEADLINE" || break
    timed_rc bash_command_appears_to_write "$c"
    printf '%s\n' "$?"
    j=$((j + 1))
  done
) > "$WORK/mut-old.txt"
m=0
MUT_OLD=()
while IFS= read -r v; do MUT_OLD[m]=$v; m=$((m + 1)); done < "$WORK/mut-old.txt"

# mutant_changes KIND INDEX — 0 when the current detector, with one element
# removed, answers differently from the base on some of the first m cases.
mutant_changes() {
  local kind="$1" idx="$2"
  (
    # shellcheck disable=SC1091
    . "$HOOKS/_lib-detect-bash-write.sh"
    case "$kind" in
      anywhere) unset "_GP_WRITE_ANYWHERE[$idx]"; _GP_WRITE_ANYWHERE=("${_GP_WRITE_ANYWHERE[@]}") ;;
      word) unset "_GP_WRITE_WORDS[$idx]"; _GP_WRITE_WORDS=("${_GP_WRITE_WORDS[@]}") ;;
      part)
        unset "_BDW_ANY_MATCHER_PARTS[$idx]"
        _BDW_ANY_MATCHER_PARTS=("${_BDW_ANY_MATCHER_PARTS[@]}")
        _bdw_join_any_matcher_parts ;;
    esac
    k=0
    for c in "${MUT_CASES[@]}"; do
      [ "$k" -lt "$m" ] || break
      bash_command_appears_to_write "$c"
      [ "$?" != "${MUT_OLD[$k]}" ] && exit 0
      k=$((k + 1))
    done
    exit 1
  )
}

check_elements() {
  local kind="$1" count="$2" label="$3" i unpinned=0 checked=0
  i=0
  while [ "$i" -lt "$count" ]; do
    if kan178_take "$i"; then
      [ "$checked" -eq 0 ] || budget_left_for "$KAN178_DEADLINE" || break
      if timed_rc mutant_changes "$kind" "$i"; then :; else
        unpinned=$((unpinned + 1))
        echo "UNPINNED: removing $label $i changed no answer in $m case(s)" >&2
      fi
      checked=$((checked + 1))
    fi
    i=$((i + 1))
  done
  if [ "$checked" -eq 0 ]; then
    echo "FAIL: checked no $label element" >&2
    return 1
  fi
  if [ "$checked" -lt "$count" ]; then
    kan178_partial "$checked" "$count" "the $label elements" || return 1
  fi
  if [ "$m" -lt "${#MUT_CASES[@]}" ]; then
    kan178_partial "$m" "${#MUT_CASES[@]}" "the $label check's mutation cases" || return 1
  fi
  if [ "$m" -lt "${#MUT_CASES[@]}" ] && [ "$unpinned" -gt 0 ]; then
    # On a slow host the pinning case may be past the budget. Only a run that
    # compared every mutation case can prove an element is unpinned.
    echo "NOTE: $unpinned $label element(s) not yet pinned by the first $m case(s)."
    return 0
  fi
  [ "$unpinned" -eq 0 ] && [ "$checked" -gt 0 ] && echo "PASS: every checked $label element is pinned"
  [ "$unpinned" -eq 0 ]
}

if [ "$m" -gt 0 ]; then
  counts=$(
    # shellcheck disable=SC1091
    . "$HOOKS/_lib-detect-bash-write.sh"
    printf '%s %s %s' "${#_GP_WRITE_ANYWHERE[@]}" "${#_GP_WRITE_WORDS[@]}" "${#_BDW_ANY_MATCHER_PARTS[@]}"
  )
  read -r n_any n_word n_part <<<"$counts"
  check_elements anywhere "$n_any" "pre-check substring" || FAILS=$((FAILS + 1))
  check_elements word "$n_word" "pre-check word" || FAILS=$((FAILS + 1))
  check_elements part "$n_part" "union part" || FAILS=$((FAILS + 1))
else
  echo "FAIL: the mutation checks read no base answer" >&2
  FAILS=$((FAILS + 1))
fi

if [ "$FAILS" -gt 0 ]; then
  echo "FAIL: write-detector equivalence ($FAILS check group(s) failed)" >&2
  exit 1
fi
echo "PASS: write-detector equivalence"
