#!/usr/bin/env bash
# KAN-266: hold the external programs that dispatch-bash.sh starts for long
# commands to a budget, so a later change cannot bring the per-piece cost
# back. Before KAN-266 a 36-piece one-liner started thousands of programs in
# the three per-target gates and reached the 600 s hook limit on Windows.
#
# The harness is the one in test_kan178_process_count.sh: a shim directory at
# the front of PATH logs each common external program. Builtins, subshells
# and programs called by an absolute path are not counted, so a count is a
# floor. Each scenario also checks the exit status, so a budget cannot pass
# because the dispatcher stopped early.
#
# KAN178_COUNT_BASE=1 also counts the hooks at the KAN-266 base and prints
# both counts. That is a manual measurement: it takes minutes on Windows.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan266-long-commands.sh"
KAN178_BASE=$KAN266_BASE

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PROGRAMS="cat jq git grep egrep sed awk tr dirname basename head tail cut sort uniq wc date stat mktemp readlink realpath uname od find xargs tee iconv"
SHIM="$WORK/shim"
LOG="$WORK/count.log"
mkdir -p "$SHIM"
for p in $PROGRAMS; do
  real=$(type -P "$p" 2>/dev/null) || continue
  [ -n "$real" ] || continue
  cat > "$SHIM/$p" <<SH
#!/bin/bash
printf '%s\n' '$p' >> "\$KAN178_SHIM_LOG"
exec '$real' "\$@"
SH
  chmod +x "$SHIM/$p"
done

make_fork() {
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
  # A current ticket for another repo: the active-ticket gate checks every
  # target instead of stopping at the first one.
  printf 'repo=other/thing\nnumber=1\n' > "$1/.claude/session/current-ticket"
}
make_fork "$WORK/new" "$HOOKS" || exit 1
if [ "${KAN178_COUNT_BASE:-0}" = 1 ]; then
  kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
  make_fork "$WORK/base" "$WORK/ref/.claude/hooks" || exit 1
fi

count() { # FORK PAYLOAD
  local rc
  : > "$LOG"
  (
    cd "$1" || exit 99
    PATH="$SHIM:$PATH" KAN178_SHIM_LOG="$LOG" "$1/.claude/hooks/dispatch-bash.sh" <<<"$2" >/dev/null 2>&1
  )
  rc=$?
  printf '%s %s' "$(wc -l < "$LOG" | tr -d ' ')" "$rc"
}

fixture() { # NAME: print the fixture's text
  local j
  for j in "${!KAN266_LONG_NAMES[@]}"; do
    [ "${KAN266_LONG_NAMES[$j]}" = "$1" ] && { printf '%s' "${KAN266_LONG[$j]}"; return 0; }
  done
  echo "FAIL: no fixture $1" >&2
  return 1
}

bad=0
scenario() { # FIXTURE WANT_RC BUDGET
  local cmd payload res n rc side
  cmd=$(fixture "$1") || { bad=$((bad + 1)); return; }
  payload=$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')
  for side in new base; do
    [ -d "$WORK/$side" ] || continue
    res=$(count "$WORK/$side" "$payload")
    n=${res% *}
    rc=${res#* }
    printf '%-26s %-5s programs=%-6s rc=%s\n' "$1" "$side" "$n" "$rc"
    [ "$side" = new ] || continue
    if [ "$rc" != "$2" ]; then
      echo "FAIL [$1]: exit status $rc, want $2" >&2
      bad=$((bad + 1))
    fi
    if [ "$n" -gt "$3" ]; then
      echo "FAIL [$1]: $n external programs, budget $3" >&2
      sort "$LOG" | uniq -c | sort -rn | head -n 12 >&2
      bad=$((bad + 1))
    fi
  done
}

# Budgets: the count measured on Git for Windows after KAN-266, plus a margin
# for other platforms (see AgDR-9003 for the measured and base counts).
# Measured on 2026-12-26: 116 and 155 programs (the base: 1925 and 3463);
# both commands are allowed.
scenario 12-oneline-36p.txt 0 "${KAN266_BUDGET_12:-250}"
scenario 09-multiline-73p.txt 0 "${KAN266_BUDGET_09:-300}"

if [ "$bad" -ne 0 ]; then
  echo "FAIL: $bad KAN-266 process-count check(s) failed" >&2
  exit 1
fi
echo "PASS: the long commands kept their exit status and stayed inside their program budget"
