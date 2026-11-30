#!/usr/bin/env bash
# _kan178-reference.sh: shared helpers for the KAN-178 equivalence tests.
#
# KAN-178 makes the hooks start fewer processes. Every change except L8b must
# keep each gate verdict exactly. These helpers let a test run the hook code
# from before KAN-178 and the current code on the same input, then compare.
#
# kan178_reference_dir DEST PATH...
#   Write each repo-relative PATH, as it was at KAN178_BASE (the commit before
#   KAN-178), under DEST. It uses `git archive`, so it starts two processes in
#   all. It fails when the commit is not in this clone, for example a shallow
#   clone. A test must fail then, never pass without comparing.
#
# kan178_budget_init / kan178_budget_ok
#   A time budget of KAN178_EQ_BUDGET seconds (default 90; some tests set 60).
#   On CI (CI or GITHUB_ACTIONS set) there is no budget: every case runs. A
#   local run on a slow host, such as Git for Windows, compares a prefix of a
#   corpus inside the test runner's 120-second cap. Each part of a test runs
#   at least one case, and each test prints how many cases it compared.
#   A comparison that compared no case fails, on every host. On CI a
#   comparison that compared fewer cases than its total fails too.
#
# This file defines functions only. It is not a test (no test_ prefix).

KAN178_BASE=e5e9fef295f33c623e4da0bdcbefac619350d0bc

kan178_repo_root() {
  local here
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd) || return 1
  git -C "$here" rev-parse --show-toplevel 2>/dev/null
}

kan178_reference_dir() {
  local dest="$1" root
  shift
  root=$(kan178_repo_root) || {
    echo "FAIL: cannot find the git checkout that holds this test" >&2
    return 1
  }
  if ! git -C "$root" cat-file -e "${KAN178_BASE}^{commit}" 2>/dev/null; then
    echo "FAIL: commit ${KAN178_BASE} (the KAN-178 base) is not in this clone." >&2
    echo "      Fetch the full history (fetch-depth: 0) to run this test." >&2
    return 1
  fi
  mkdir -p "$dest" || return 1
  if ! git -C "$root" archive "$KAN178_BASE" -- "$@" | tar -x -C "$dest"; then
    echo "FAIL: could not extract the KAN-178 base files: $*" >&2
    return 1
  fi
  local p
  for p in "$@"; do
    if [ ! -e "$dest/$p" ]; then
      echo "FAIL: the KAN-178 base has no $p" >&2
      return 1
    fi
  done
  return 0
}

# kan178_on_ci: 0 when CI or GITHUB_ACTIONS is set.
kan178_on_ci() {
  [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]
}

kan178_budget_init() {
  if kan178_on_ci; then
    KAN178_DEADLINE=$((SECONDS + 1000000000))
  else
    KAN178_DEADLINE=$((SECONDS + ${KAN178_EQ_BUDGET:-90}))
  fi
}

kan178_budget_ok() {
  [ "$SECONDS" -lt "${KAN178_DEADLINE:-0}" ]
}

# kan178_partial TEXT
#   For a part that ran fewer cases than its total. TEXT says how many ran.
#   Locally it prints a NOTE and returns 0. On CI it prints a FAIL and
#   returns 1, because every case must run there.
kan178_partial() {
  if kan178_on_ci; then
    echo "FAIL: $1 on CI, where every case must run" >&2
    return 1
  fi
  echo "NOTE: $1 inside the budget."
}

# kan178_report LABEL COMPARED TOTAL MISMATCHES
#   Print the comparison count. Return 1 on a mismatch, when no case ran, or
#   on CI when fewer than TOTAL cases ran.
kan178_report() {
  local label="$1" compared="$2" total="$3" bad="$4"
  if [ "$compared" -lt "$total" ]; then
    if kan178_on_ci; then
      echo "FAIL: $label compared $compared of $total cases on CI, where every case must run" >&2
      return 1
    fi
    echo "NOTE: $label compared $compared of $total cases inside the ${KAN178_EQ_BUDGET:-90}s budget."
  fi
  if [ "$compared" -eq 0 ]; then
    echo "FAIL: $label compared no case" >&2
    return 1
  fi
  if [ "$bad" -ne 0 ]; then
    echo "FAIL: $label found $bad mismatch(es) in $compared case(s)" >&2
    return 1
  fi
  echo "PASS: $label matched the KAN-178 base in $compared of $total case(s)"
  return 0
}
