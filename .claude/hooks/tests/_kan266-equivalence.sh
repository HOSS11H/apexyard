#!/usr/bin/env bash
# _kan266-equivalence.sh: KAN-266 keeps every answer of the write detector
# and every dispatcher verdict, run in shards.
#
# KAN-266 batches the per-piece greps of _lib-detect-bash-write.sh and adds
# literal guards. No verdict may change. For each case (KAN266_EDGE, then
# KAN266_LONG, from _kan266-long-commands.sh) this file compares the code at
# KAN266_BASE (extracted with git archive) with the current code:
#   Part 1: bash_command_appears_to_write, bash_command_is_deletion_only,
#           bash_extract_write_targets (default and "all") and
#           bash_command_has_unextractable_write give the same status and
#           output.
#   Part 2: dispatch-bash.sh in a sandbox fork gives the same exit status,
#           stdout and stderr, once with no ticket marker and once with a
#           current ticket for another repo.
#
# The work is cut into three units per case. Unit 3*I is part 1 for case I
# (from 0). Units 3*I+1 and 3*I+2 are its dispatcher runs, with no ticket
# marker and with one. Each shard file sets KAN266_SHARD (1 to
# KAN266_SHARDS) and sources this file. A shard runs the units whose number
# U has U % KAN266_SHARDS = KAN266_SHARD - 1, so the shards together run
# every unit once. One long command takes up to 82 s under bash 3.2 on musl
# (round 4 of PR #10). Its three units go to three shards. Each shard first
# checks that the shard files are test_kan266_equivalence_shard_1.sh to
# _<KAN266_SHARDS>.sh, and that each one sets its own number and the same
# KAN266_SHARDS.
#
# Run modes come from _kan178-reference.sh. In full mode (CI, the Linux
# Docker run) every unit runs. In budget mode (Git for Windows) the base code
# takes minutes per long command, over the runner's 120 s cap, so the long
# commands run only with KAN266_LONG_ON_HOST=1 and a raised cap; the edge
# cases run inside the budget. Each part says how many cases it compared, or
# that the shard has no unit of that part.
#
# This file is sourced by the shard files. It is not a test (no test_ prefix).

set -u

: "${KAN266_SHARD:?set KAN266_SHARD before sourcing _kan266-equivalence.sh}"
: "${KAN266_SHARDS:?set KAN266_SHARDS before sourcing _kan266-equivalence.sh}"

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan266-long-commands.sh"
# The reference helper extracts KAN178_BASE. Point it at the KAN-266 base.
KAN178_BASE=$KAN266_BASE

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The setup (git archive and two sandbox forks) takes about a minute on a
# loaded Windows host, so the comparisons get 40 s there.
: "${KAN178_EQ_BUDGET:=40}"
kan178_budget_init
bad=0
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }
# kan266_report LABEL COMPARED TOTAL MISMATCHES: kan178_report, naming the
# KAN-266 base.
kan266_report() {
  if [ "$2" -lt "$3" ]; then kan178_partial "$2" "$3" "$1" || return 1; fi
  [ "$2" -gt 0 ] || { echo "FAIL: $1 compared no case" >&2; return 1; }
  [ "$4" -eq 0 ] || { echo "FAIL: $1 found $4 mismatch(es) in $2 case(s)" >&2; return 1; }
  echo "PASS: $1 matched the KAN-266 base in $2 of $3 case(s)"
}

# --- Check the shard files ---------------------------------------------------
# kan266_shard_files_ok: 0 when the shard files are
# test_kan266_equivalence_shard_1.sh to _$KAN266_SHARDS.sh, and each one sets
# its own KAN266_SHARD and the same KAN266_SHARDS, once each. Otherwise some
# units would run in no shard. It reads the files in bash, with no process.
kan266_shard_files_ok() {
  local f line k=1 count=0 own all
  if [ "$KAN266_SHARD" -lt 1 ] || [ "$KAN266_SHARD" -gt "$KAN266_SHARDS" ]; then
    echo "FAIL: KAN266_SHARD=$KAN266_SHARD is not 1 to $KAN266_SHARDS" >&2
    return 1
  fi
  for f in "$TEST_DIR"/test_kan266_equivalence_shard_*.sh; do
    [ -f "$f" ] && count=$((count + 1))
  done
  if [ "$count" -ne "$KAN266_SHARDS" ]; then
    echo "FAIL: found $count shard files, but KAN266_SHARDS is $KAN266_SHARDS" >&2
    return 1
  fi
  while [ "$k" -le "$KAN266_SHARDS" ]; do
    f="$TEST_DIR/test_kan266_equivalence_shard_$k.sh"
    own=0
    all=0
    if [ -f "$f" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        [ "$line" = "KAN266_SHARD=$k" ] && own=$((own + 1))
        [ "$line" = "KAN266_SHARDS=$KAN266_SHARDS" ] && all=$((all + 1))
      done < "$f"
    fi
    if [ "$own" -ne 1 ] || [ "$all" -ne 1 ]; then
      echo "FAIL: $f must set KAN266_SHARD=$k and KAN266_SHARDS=$KAN266_SHARDS, once each" >&2
      return 1
    fi
    k=$((k + 1))
  done
}
kan266_shard_files_ok || exit 1

kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
REF="$WORK/ref/.claude/hooks"

# --- Select this shard's units -----------------------------------------------
# kan266_add_unit STEP CASE LABEL: add the unit of STEP for CASE. STEP 0 is
# part 1. STEP 1 and 2 are part 2, with no ticket marker and with one.
D_CASES=()
D_LABELS=()
P2_CASES=()
P2_LABELS=()
P2_SETUP=()
kan266_add_unit() {
  case "$1" in
    0) D_CASES+=("$2"); D_LABELS+=("$3") ;;
    1) P2_CASES+=("$2"); P2_LABELS+=("$3"); P2_SETUP+=(none) ;;
    *) P2_CASES+=("$2"); P2_LABELS+=("$3"); P2_SETUP+=(ticket) ;;
  esac
}
# One pass per step, so part 2 runs its no-marker units first, as before.
long_total=0
for s in 0 1 2; do
  i=-1
  for c in "${KAN266_EDGE[@]}"; do
    i=$((i + 1))
    [ $(( (3 * i + s) % KAN266_SHARDS )) -eq $((KAN266_SHARD - 1)) ] || continue
    kan266_add_unit "$s" "$c" "edge $i"
  done
  for j in "${!KAN266_LONG[@]}"; do
    i=$((i + 1))
    [ $(( (3 * i + s) % KAN266_SHARDS )) -eq $((KAN266_SHARD - 1)) ] || continue
    long_total=$((long_total + 1))
    if [ "$KAN178_MODE" = budget ] && [ "${KAN266_LONG_ON_HOST:-0}" != 1 ]; then
      continue
    fi
    kan266_add_unit "$s" "${KAN266_LONG[$j]}" "${KAN266_LONG_NAMES[$j]}"
  done
done
if [ "$KAN178_MODE" = budget ] && [ "${KAN266_LONG_ON_HOST:-0}" != 1 ] && [ "$long_total" -gt 0 ]; then
  echo "NOTE: skipped $long_total long command unit(s) on this host; set KAN266_LONG_ON_HOST=1 to run them."
fi
total1=${#D_CASES[@]}
total2=${#P2_CASES[@]}
[ $((total1 + total2)) -gt 0 ] || { echo "FAIL: shard $KAN266_SHARD has no unit" >&2; exit 1; }

# --- Part 1: the detector functions ------------------------------------------
# detector_answers LIBDIR OUTDIR LIMIT: write the answers of each part 1
# case to OUTDIR/<index>; stop at LIMIT cases.
detector_answers() {
  (
    # shellcheck disable=SC1091
    . "$1/_lib-detect-bash-write.sh"
    k=0
    for c in "${D_CASES[@]}"; do
      [ "$k" -lt "$3" ] || break
      {
        bash_command_appears_to_write "$c"; echo "appears=$?"
        bash_command_is_deletion_only "$c"; echo "deletion_only=$?"
        echo "-- targets"; bash_extract_write_targets "$c"; echo "rc=$?"
        echo "-- targets all"; bash_extract_write_targets "$c" all; echo "rc=$?"
        bash_command_has_unextractable_write "$c"; echo "unextractable=$?"
      } > "$2/$k" 2>&1
      k=$((k + 1))
      # Budget: the base side decides how many cases fit (half the budget).
      if [ -n "${4:-}" ] && [ "$SECONDS" -ge "$4" ]; then break; fi
    done
  )
}
n1=0
if [ "$total1" -gt 0 ]; then
  mkdir -p "$WORK/p1.old" "$WORK/p1.new"
  half=$((SECONDS + (KAN178_DEADLINE - SECONDS) / 2))
  detector_answers "$REF" "$WORK/p1.old" "$total1" "$half"
  while [ -f "$WORK/p1.old/$n1" ]; do n1=$((n1 + 1)); done
  detector_answers "$HOOKS" "$WORK/p1.new" "$n1"
  mism=0
  k=0
  while [ "$k" -lt "$n1" ]; do
    if ! cmp -s "$WORK/p1.old/$k" "$WORK/p1.new/$k"; then
      mism=$((mism + 1))
      echo "MISMATCH: detector answers differ for ${D_LABELS[$k]}" >&2
      diff "$WORK/p1.old/$k" "$WORK/p1.new/$k" | head -n 10 >&2
    fi
    k=$((k + 1))
  done
  kan266_report "KAN-266 shard $KAN266_SHARD detector answers" "$n1" "$total1" "$mism" || bad=$((bad + 1))
else
  echo "NOTE: shard $KAN266_SHARD has no part 1 unit."
fi

# --- Part 2: the dispatcher ----------------------------------------------------
make_fork() { # DIR HOOKSRC
  mkdir -p "$1/.claude/session" "$1/src"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    git add .apexyard-fork
    git commit -q -m init
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
SB="$WORK/new"; SB_OLD="$WORK/old"
payload() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
dispatch() { # FORK COMMAND SIDE
  (
    cd "$1" || exit 99
    payload "$2" | "$1/.claude/hooks/dispatch-bash.sh" > "$WORK/d.$3.out" 2> "$WORK/d.$3.err"
  )
  printf '%s\n' "$?" > "$WORK/d.$3.rc"
}
set_marker() { # none|ticket
  rm -f "$SB/.claude/session/current-ticket" "$SB_OLD/.claude/session/current-ticket"
  if [ "$1" = ticket ]; then
    printf 'repo=other/thing\nnumber=1\n' > "$SB/.claude/session/current-ticket"
    printf 'repo=other/thing\nnumber=1\n' > "$SB_OLD/.claude/session/current-ticket"
  fi
}
done2=0
if [ "$total2" -gt 0 ]; then
  make_fork "$SB" "$HOOKS" || exit 1
  make_fork "$SB_OLD" "$REF" || exit 1
  SB_P=$(cd "$SB" && pwd -P); SB_OLD_P=$(cd "$SB_OLD" && pwd -P)
  SB_G=$(git -C "$SB" rev-parse --show-toplevel)
  SB_OLD_G=$(git -C "$SB_OLD" rev-parse --show-toplevel)
  PER=1
  cur=""
  k=0
  while [ "$k" -lt "$total2" ]; do
    if [ "$done2" -gt 0 ] && [ $((SECONDS + PER)) -ge "$KAN178_DEADLINE" ]; then break; fi
    setup=${P2_SETUP[$k]}
    if [ "$setup" != "$cur" ]; then set_marker "$setup"; cur=$setup; fi
    c=${P2_CASES[$k]}
    t0=$SECONDS
    dispatch "$SB_OLD" "$c" old
    dispatch "$SB" "$c" new
    for f in out err rc; do
      sed -e "s|$SB_OLD_P|<SB>|g" -e "s|$SB_OLD_G|<SB>|g" -e "s|$SB_OLD|<SB>|g" "$WORK/d.old.$f" > "$WORK/d.old.$f.n"
      sed -e "s|$SB_P|<SB>|g" -e "s|$SB_G|<SB>|g" -e "s|$SB|<SB>|g" "$WORK/d.new.$f" > "$WORK/d.new.$f.n"
      if ! cmp -s "$WORK/d.old.$f.n" "$WORK/d.new.$f.n"; then
        fail "dispatcher $f differs from the base ($setup) for ${P2_LABELS[$k]}"
        diff "$WORK/d.old.$f.n" "$WORK/d.new.$f.n" | head -n 10 >&2
      fi
    done
    done2=$((done2 + 1))
    k=$((k + 1))
    d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
  done
  [ "$done2" -gt 0 ] || fail "part 2 compared no command"
  if [ "$done2" -lt "$total2" ]; then
    kan178_partial "$done2" "$total2" "KAN-266 shard $KAN266_SHARD dispatcher runs" || bad=$((bad + 1))
  fi
else
  echo "NOTE: shard $KAN266_SHARD has no part 2 unit."
fi

if [ "$bad" -ne 0 ]; then
  echo "FAIL: KAN-266 equivalence shard $KAN266_SHARD of $KAN266_SHARDS found $bad problem(s)" >&2
  exit 1
fi
echo "PASS: KAN-266 equivalence shard $KAN266_SHARD of $KAN266_SHARDS ($n1 of $total1 detector cases, $done2 of $total2 dispatcher runs)"
