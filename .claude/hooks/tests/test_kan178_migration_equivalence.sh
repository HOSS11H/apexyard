#!/usr/bin/env bash
# KAN-178 L8a: require-migration-ticket.sh must give the answers it gave at
# the KAN-178 base.
#
# L8a moves the workspace and marker lookups after the migration-path
# checks, and lets a Bash command with no migration target exit before
# them. Two sandbox forks, one with the base gate and one with the current
# gate, get the same payloads. The test compares exit status, stdout and
# stderr, with each sandbox path written as <SB>. On a slow host the cases
# stop at a time budget (see _kan178-reference.sh).

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1

make_fork() { # DIR HOOKSRC
  local sb="$1"
  mkdir -p "$sb"
  (
    cd "$sb" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    git remote add origin "https://github.com/test-org/test-repo.git"
    : > onboarding.yaml
    : > .apexyard-fork
    printf 'version: 1\nprojects:\n  - name: example\n    repo: example/example\n' > apexyard.projects.yaml
    mkdir -p .claude/session src migrations db/migrations workspace/example/db bin
    git add -A
    git commit -q -m fixture
  ) || return 1
  cp -R "$2" "$sb/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$sb/.claude/" || return 1
  # gh: an open ticket with the migration label and an AgDR link.
  cat > "$sb/bin/gh" <<'SH'
#!/bin/bash
case "$*" in
  *55*) echo '{"state":"OPEN","labels":[{"name":"migration"}],"body":"docs/agdr/AgDR-0001-db-migration.md"}' ;;
  *) echo '{"state":"OPEN","labels":[],"body":""}' ;;
esac
SH
  chmod +x "$sb/bin/gh"
}
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1

# set_state SB STATE: none, plain (an unlabelled ticket), migration (a
# labelled ticket), custom (custom migration_paths, no ticket).
set_state() {
  rm -f "$1/.claude/session/current-ticket" "$1/.claude/project-config.json"
  rm -rf "$1/.claude/session/tickets"
  case "$2" in
    plain) printf 'repo=test-org/test-repo\nnumber=42\n' > "$1/.claude/session/current-ticket" ;;
    migration) printf 'repo=test-org/test-repo\nnumber=55\n' > "$1/.claude/session/current-ticket" ;;
    custom) printf '{ "migration_paths": ["src/db/**"] }\n' > "$1/.claude/project-config.json" ;;
  esac
}

# Each case: STATE|KIND|ARG. KIND bash (ARG is the command, run from the
# fork) or edit (ARG is a path relative to the fork).
CASES=(
  'none|bash|git status'
  'none|bash|echo x > src/a.ts'
  'none|bash|echo x > migrations/001.sql'
  'none|bash|echo x > src/a.ts; echo y > db/migrations/002.sql'
  'none|bash|echo x > $D/migrations/003.sql'
  'none|edit|src/app.ts'
  'none|edit|migrations/001.sql'
  'none|edit|.claude/notes.md'
  'plain|edit|migrations/001.sql'
  'plain|bash|tee db/migrations/004.sql'
  'migration|edit|migrations/001.sql'
  'migration|bash|echo x > migrations/005.sql'
  'custom|bash|echo x > src/db/006.sql'
  'custom|edit|src/db/007.sql'
  'none|edit|workspace/example/db/migrations/008.sql'
  'none|bash|rm migrations/001.sql'
)

run_side() { # SB STATE KIND ARG SIDE
  local payload
  set_state "$1" "$2"
  case "$3" in
    bash) payload=$(jq -nc --arg c "$4" '{tool_name:"Bash",tool_input:{command:$c}}') ;;
    edit) payload=$(MSYS_NO_PATHCONV=1 jq -nc --arg f "$1/$4" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"a",new_string:"b"}}') ;;
  esac
  (
    cd "$1" || exit 99
    PATH="$1/bin:$PATH" "$1/.claude/hooks/require-migration-ticket.sh" <<<"$payload" > "$WORK/$5.out" 2> "$WORK/$5.err"
  )
  printf '%s\n' "$?" > "$WORK/$5.rc"
}

SB_OLD_P=$(cd "$WORK/old" && pwd -P)
SB_NEW_P=$(cd "$WORK/new" && pwd -P)
SB_OLD_G=$(git -C "$WORK/old" rev-parse --show-toplevel)
SB_NEW_G=$(git -C "$WORK/new" rev-parse --show-toplevel)

kan178_budget_init
bad=0
compared=0
blocked=0
PER=1
j=-1
for c in "${CASES[@]}"; do
  j=$((j + 1))
  kan178_take "$j" || continue
  [ "$compared" -eq 0 ] || [ $((SECONDS + PER)) -lt "$KAN178_DEADLINE" ] || break
  t0=$SECONDS
  state=${c%%|*}; rest=${c#*|}; kind=${rest%%|*}; arg=${rest#*|}
  run_side "$WORK/old" "$state" "$kind" "$arg" old
  run_side "$WORK/new" "$state" "$kind" "$arg" new
  for k in out err rc; do
    sed -e "s|$SB_OLD_P|<SB>|g" -e "s|$SB_OLD_G|<SB>|g" -e "s|$WORK/old|<SB>|g" "$WORK/old.$k" > "$WORK/old.$k.n"
    sed -e "s|$SB_NEW_P|<SB>|g" -e "s|$SB_NEW_G|<SB>|g" -e "s|$WORK/new|<SB>|g" "$WORK/new.$k" > "$WORK/new.$k.n"
    if ! cmp -s "$WORK/old.$k.n" "$WORK/new.$k.n"; then
      bad=$((bad + 1))
      echo "MISMATCH [$c] $k (< base, > current)" >&2
      diff "$WORK/old.$k.n" "$WORK/new.$k.n" | head -n 8 >&2
    fi
  done
  [ "$(cat "$WORK/new.rc")" = 2 ] && blocked=$((blocked + 1))
  compared=$((compared + 1))
  d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
done
# The fixture must reach a block, or the comparison proves less.
if [ "$compared" -ge 3 ] && [ "$blocked" -eq 0 ]; then
  echo "FAIL: no case blocked, so the fixture does not reach the migration check" >&2
  bad=$((bad + 1))
fi
kan178_report "migration gate" "$compared" "${#CASES[@]}" "$bad" || exit 1
