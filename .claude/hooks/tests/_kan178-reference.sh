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
# Run modes. kan178_mode_init sets KAN178_MODE once per test:
#   sample  on macOS (bash's OSTYPE starts with darwin). A fixed sample of
#           each part runs, with no time budget. kan178_take picks it.
#   full    on CI (CI or GITHUB_ACTIONS set) on any other system, such as
#           the Linux legs. Every case runs, with no time budget.
#   budget  anywhere else, such as Git for Windows. Each part runs at least
#           one case, then stops at a time budget of KAN178_EQ_BUDGET
#           seconds (default 90, some tests set less), to stay near the test
#           runner's 120-second cap.
#   In every mode a part that compared no case fails. In full mode a part
#   that ran fewer cases than its total fails, and in sample mode a part
#   that ran fewer cases than its sample fails.
#
# kan178_budget_init / kan178_budget_ok
#   Set and check KAN178_DEADLINE for the mode.
#
# kan178_take J
#   0 when the J-th case (from 0) of a part runs in this mode. In sample mode
#   that is J < KAN178_SAMPLE_MIN (default 4) or J % KAN178_SAMPLE_STRIDE
#   (default 8) = 0, so every part compares at least
#   min(KAN178_SAMPLE_MIN, total) cases. In the other modes every J is taken.
#
# kan178_sample_size_to VAR TOTAL
#   Set VAR to the number of the first TOTAL cases that kan178_take takes.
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

kan178_mode_init() {
  [ -n "${KAN178_MODE:-}" ] && return 0
  case "${OSTYPE:-}" in
    darwin*) KAN178_MODE=sample ;;
    *)
      if kan178_on_ci; then KAN178_MODE=full; else KAN178_MODE=budget; fi
      ;;
  esac
  KAN178_SAMPLE_MIN=${KAN178_SAMPLE_MIN:-4}
  KAN178_SAMPLE_STRIDE=${KAN178_SAMPLE_STRIDE:-8}
}

kan178_budget_init() {
  kan178_mode_init
  if [ "$KAN178_MODE" = budget ]; then
    KAN178_DEADLINE=$((SECONDS + ${KAN178_EQ_BUDGET:-90}))
  else
    KAN178_DEADLINE=$((SECONDS + 1000000000))
  fi
}

kan178_budget_ok() {
  [ "$SECONDS" -lt "${KAN178_DEADLINE:-0}" ]
}

kan178_take() {
  kan178_mode_init
  [ "$KAN178_MODE" = sample ] || return 0
  [ "$1" -lt "$KAN178_SAMPLE_MIN" ] || [ $(($1 % KAN178_SAMPLE_STRIDE)) -eq 0 ]
}

kan178_sample_size_to() {
  local __k_n="$2" __k_s=0
  kan178_mode_init
  if [ "$KAN178_MODE" != sample ]; then
    __k_s=$__k_n
  elif [ "$__k_n" -le "$KAN178_SAMPLE_MIN" ]; then
    __k_s=$__k_n
  else
    # J < MIN, plus each multiple of STRIDE from MIN to TOTAL - 1.
    __k_s=$((KAN178_SAMPLE_MIN + (__k_n - 1) / KAN178_SAMPLE_STRIDE \
      - (KAN178_SAMPLE_MIN - 1) / KAN178_SAMPLE_STRIDE))
  fi
  printf -v "$1" '%s' "$__k_s"
}

# kan178_partial DONE TOTAL TEXT
#   For a part that ran DONE of its TOTAL cases, with DONE < TOTAL. TEXT
#   says what ran. Return 1 with a FAIL in full mode, and in sample mode
#   when DONE is below the sample. Otherwise print a NOTE and return 0.
kan178_partial() {
  local want
  kan178_mode_init
  case "$KAN178_MODE" in
    full)
      echo "FAIL: $3 compared $1 of $2 on CI, where every case must run" >&2
      return 1
      ;;
    sample)
      kan178_sample_size_to want "$2"
      if [ "$1" -lt "$want" ]; then
        echo "FAIL: $3 compared $1 of $2, below its macOS sample of $want" >&2
        return 1
      fi
      echo "NOTE: $3 compared the fixed macOS sample: $1 of $2."
      ;;
    *) echo "NOTE: $3 compared $1 of $2 inside the budget." ;;
  esac
}

# kan178_report LABEL COMPARED TOTAL MISMATCHES
#   Print the comparison count. Return 1 on a mismatch, when no case ran, or
#   when kan178_partial fails for a part that ran fewer than TOTAL cases.
kan178_report() {
  local label="$1" compared="$2" total="$3" bad="$4"
  if [ "$compared" -lt "$total" ]; then
    kan178_partial "$compared" "$total" "$label" || return 1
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
