#!/usr/bin/env bash
# _kan178-gate-skip.sh: the KAN-178 L6 gate-skip test, run in shards.
#
# dispatch-bash.sh skips an always-run gate only when that gate is certain
# to exit 0 with no output.
#
# Part 1 (necessity): for each pre-check literal, a command that needs only
#   that literal makes its gate act (block or warn). gate_may_act must say
#   "may act" for it, so removing a literal from a pre-check fails here.
# Part 2 (skip means silent): for each corpus command and gate where
#   gate_may_act says "skip", the gate itself, run on that payload, must exit
#   0 with empty stdout and stderr.
# Part 3 (end to end): the dispatcher at the KAN-178 base and the current
#   dispatcher, each in its own sandbox fork, give the same exit status,
#   stdout and stderr for corpus commands.
#
# The full test takes about 145 s on Linux, over the suite's 120 s cap per
# file. So each of test_kan178_gate_skip_shard_1.sh to _4.sh sets GS_SHARD
# (1 to GS_SHARDS) and sources this file. Shard 1 also runs part 1. Parts 2
# and 3 run the commands whose index I (from 0, over the 138 commands of
# EXTRA and KAN178_COMMANDS) has I % GS_SHARDS = GS_SHARD - 1. The four
# shards together run every command exactly once, as the one file did.
#
# The sandboxes have no session id, so a review lock is the legacy shared
# marker. On a slow host parts 2 and 3 stop at a time budget, and on macOS
# they run a fixed sample of the shard. Each part says how many cases ran
# (see _kan178-reference.sh).
#
# This file is sourced by the shard files. It is not a test (no test_ prefix).

set -u

: "${GS_SHARD:?set GS_SHARD before sourcing _kan178-gate-skip.sh}"
: "${GS_SHARDS:?set GS_SHARDS before sourcing _kan178-gate-skip.sh}"

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-corpus.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

GATES="block-ambient-tracker-repo.sh block-privileged-escalation.sh require-orbit-slice-for-ticket.sh require-migration-ticket.sh require-active-ticket.sh warn-review-marker-write.sh warn-isolated-build-risk.sh block-reviewer-repo-mutation.sh"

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
SB="$WORK/new"
make_fork "$SB" "$HOOKS" || exit 1
SB_HOOKS="$SB/.claude/hooks"
ROOT_P=$(cd "$SB" && pwd -P)
# shellcheck disable=SC1091
. "$SB_HOOKS/_lib-gate-prefilter.sh"

payload() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }

# run_gate GATE COMMAND: run one gate in the sandbox; output in $WORK/g.*.
run_gate() {
  (
    cd "$SB" || exit 99
    payload "$2" | APEXYARD_REVIEW_OPS_ROOT="$ROOT_P" "$SB_HOOKS/$1" > "$WORK/g.out" 2> "$WORK/g.err"
  )
  printf '%s' "$?" > "$WORK/g.rc"
}

bad=0
# Every part stops at the time budget, so the test stays under the suite's
# 120 s cap on a slow host (see _kan178-reference.sh).
: "${KAN178_EQ_BUDGET:=60}"
# On macOS each shard runs commands 0 to 3 and every 16th of its own.
: "${KAN178_SAMPLE_STRIDE:=16}"
kan178_budget_init
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }

# in_shard I: 0 when command I belongs to this shard.
in_shard() { [ $(($1 % GS_SHARDS)) -eq $((GS_SHARD - 1)) ]; }

# --- Part 1: every literal is needed -----------------------------------------
if [ "$GS_SHARD" -eq 1 ]; then
# GATE|COMMAND|SETUP. SETUP: ticket (a current ticket for another repo),
# lock (an armed legacy review lock) or none.
ACTING=(
  'block-privileged-escalation.sh|sudo ls|none'
  'block-privileged-escalation.sh|gh pr merge 1 --admin|none'
  'block-privileged-escalation.sh|git push --force|none'
  'block-privileged-escalation.sh|git commit --no-verify -m x|none'
  'block-privileged-escalation.sh|aws sts assume-role --role-arn x|none'
  'block-privileged-escalation.sh|gcloud auth activate-service-account|none'
  'warn-isolated-build-risk.sh|cd /tmp/x && make|none'
  'warn-isolated-build-risk.sh|cd /var/folders/x && make|none'
  'warn-isolated-build-risk.sh|git reset --hard|none'
  'warn-isolated-build-risk.sh|git clean -fd|none'
  'warn-isolated-build-risk.sh|git checkout --force main|none'
  'block-ambient-tracker-repo.sh|gh issue view 1|ticket'
  'block-ambient-tracker-repo.sh|gh pr view 1|ticket'
  'require-active-ticket.sh|echo x > src/a.ts|none'
  'warn-review-marker-write.sh|echo x > .claude/session/reviews/1-rex.approved|none'
  'block-reviewer-repo-mutation.sh|git commit -m x|lock'
)
for entry in "${ACTING[@]}"; do
  kan178_budget_ok || { echo "NOTE: part 1 stopped at the time budget."; break; }
  gate=${entry%%|*}; rest=${entry#*|}
  cmd=${rest%|*}; setup=${rest##*|}
  rm -f "$SB/.claude/session/current-ticket" "$SB/.claude/session/active-reviewer"
  case "$setup" in
    ticket) printf 'repo=other/thing\nnumber=1\n' > "$SB/.claude/session/current-ticket" ;;
    lock) printf 'other/thing#1:rex\n' > "$SB/.claude/session/active-reviewer" ;;
  esac
  if ! gate_may_act "$gate" "$cmd" "$SB_HOOKS" "$ROOT_P"; then
    fail "[$gate] pre-check skips an acting command: $cmd"
  fi
  run_gate "$gate" "$cmd"
  if [ "$(cat "$WORK/g.rc")" = 0 ] && [ ! -s "$WORK/g.err" ]; then
    fail "[$gate] fixture did not act, so it proves nothing: $cmd"
  fi
done
rm -f "$SB/.claude/session/current-ticket" "$SB/.claude/session/active-reviewer"
# Pure checks for literals whose gate needs config to act.
for cmd in 'gh issue create --title x' 'gh api repos/o/r/issues -f title=x' 'x create y'; do
  gate_may_act require-orbit-slice-for-ticket.sh "$cmd" "$SB_HOOKS" "$ROOT_P" \
    || fail "[orbit] pre-check skips: $cmd"
done
for cmd in 'echo x > db/migrations/001.sql' 'tee db/schema.sql' 'cp a db/migrations/b.sql'; do
  gate_may_act require-migration-ticket.sh "$cmd" "$SB_HOOKS" "$ROOT_P" \
    || fail "[migration] pre-check skips: $cmd"
done
# A backslash means "may act" for every gate.
for gate in $GATES; do
  gate_may_act "$gate" 'ls \' "$SB_HOOKS" "$ROOT_P" || fail "[$gate] skips a command with a backslash"
done
# The review lock: no lock means skip, an armed lock means run.
gate_may_act block-reviewer-repo-mutation.sh 'git status' "$SB_HOOKS" "$ROOT_P" \
  && fail "[reviewer] runs with no lock armed"
printf 'other/thing#1:rex\n' > "$SB/.claude/session/active-reviewer"
gate_may_act block-reviewer-repo-mutation.sh 'git status' "$SB_HOOKS" "$ROOT_P" \
  || fail "[reviewer] skips with the legacy lock armed"
rm -f "$SB/.claude/session/active-reviewer"
gate_may_act block-reviewer-repo-mutation.sh 'git status' "$SB_HOOKS" "" \
  || fail "[reviewer] skips without a review root"
gate_may_act some-new-gate.sh 'ls' "$SB_HOOKS" "$ROOT_P" || fail "an unlisted gate is skipped"
fi # part 1, shard 1 only

# --- Part 2: a skipped gate is silent ----------------------------------------
EXTRA=('git status' 'git diff --stat' 'git log --oneline -5' 'npm test' 'ls -la src'
       'gh pr view 3' 'echo hello' 'git commit -m x' 'git push origin main')
half=$((SECONDS + (KAN178_DEADLINE - SECONDS) * 2 / 3))
total2=0
done2=0
skips=0
PER=1
i=-1
for cmd in "${EXTRA[@]}" "${KAN178_COMMANDS[@]}"; do
  i=$((i + 1))
  in_shard "$i" || continue
  total2=$((total2 + 1))
  kan178_take $((total2 - 1)) || continue
  [ "$done2" -eq 0 ] || [ $((SECONDS + PER)) -lt "$half" ] || continue
  t0=$SECONDS
  for gate in $GATES; do
    gate_may_act "$gate" "$cmd" "$SB_HOOKS" "$ROOT_P" && continue
    skips=$((skips + 1))
    run_gate "$gate" "$cmd"
    if [ "$(cat "$WORK/g.rc")" != 0 ] || [ -s "$WORK/g.out" ] || [ -s "$WORK/g.err" ]; then
      fail "[$gate] skipped, but the gate gives rc=$(cat "$WORK/g.rc") for: $cmd"
      head -c 300 "$WORK/g.err" >&2
    fi
  done
  done2=$((done2 + 1))
  d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
done
[ "$skips" -gt 0 ] || fail "part 2 skipped no gate, so it proved nothing"
[ "$done2" -gt 0 ] || fail "part 2 checked no command"
if [ "$done2" -lt "$total2" ]; then
  kan178_partial "$done2" "$total2" "part 2 of shard $GS_SHARD" || bad=$((bad + 1))
fi

# --- Part 3: base and current dispatcher agree ---------------------------------
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
SB_OLD="$WORK/old"
make_fork "$SB_OLD" "$WORK/ref/.claude/hooks" || exit 1
SB_P=$(cd "$SB" && pwd -P)
SB_OLD_P=$(cd "$SB_OLD" && pwd -P)
SB_G=$(git -C "$SB" rev-parse --show-toplevel)
SB_OLD_G=$(git -C "$SB_OLD" rev-parse --show-toplevel)
dispatch() { # FORK COMMAND SIDE
  (
    cd "$1" || exit 99
    payload "$2" | "$1/.claude/hooks/dispatch-bash.sh" > "$WORK/d.$3.out" 2> "$WORK/d.$3.err"
  )
  printf '%s\n' "$?" > "$WORK/d.$3.rc"
}
total3=0
done3=0
PER=1
i=-1
for cmd in "${EXTRA[@]}" "${KAN178_COMMANDS[@]}"; do
  i=$((i + 1))
  in_shard "$i" || continue
  total3=$((total3 + 1))
  kan178_take $((total3 - 1)) || continue
  [ "$done3" -eq 0 ] || [ $((SECONDS + PER)) -lt "$KAN178_DEADLINE" ] || continue
  t0=$SECONDS
  dispatch "$SB_OLD" "$cmd" old
  dispatch "$SB" "$cmd" new
  for k in out err rc; do
    sed -e "s|$SB_OLD_P|<SB>|g" -e "s|$SB_OLD_G|<SB>|g" -e "s|$SB_OLD|<SB>|g" "$WORK/d.old.$k" > "$WORK/d.old.$k.n"
    sed -e "s|$SB_P|<SB>|g" -e "s|$SB_G|<SB>|g" -e "s|$SB|<SB>|g" "$WORK/d.new.$k" > "$WORK/d.new.$k.n"
    if ! cmp -s "$WORK/d.old.$k.n" "$WORK/d.new.$k.n"; then
      fail "dispatcher $k differs from the base for: $cmd"
      diff "$WORK/d.old.$k.n" "$WORK/d.new.$k.n" | head -n 10 >&2
    fi
  done
  done3=$((done3 + 1))
  d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
done
[ "$done3" -gt 0 ] || fail "part 3 compared no command"
if [ "$done3" -lt "$total3" ]; then
  kan178_partial "$done3" "$total3" "part 3 of shard $GS_SHARD" || bad=$((bad + 1))
fi

if [ "$bad" -ne 0 ]; then
  echo "FAIL: gate skip equivalence shard $GS_SHARD of $GS_SHARDS found $bad problem(s)" >&2
  exit 1
fi
echo "PASS: gate skip equivalence shard $GS_SHARD of $GS_SHARDS ($done2 of $total2 commands in part 2, $skips skipped gate runs checked silent; $done3 of $total3 dispatcher comparisons)"
