#!/usr/bin/env bash
# KAN-178: count the external programs that the always-run hooks start, and
# hold each count to a budget, so a later change cannot quietly bring the
# Windows hook cost back.
#
# A shim directory at the front of PATH holds one script per common external
# program. Each shim logs its name and runs the real program. Builtins,
# subshells and programs called by an absolute path are not counted, so the
# counts are a floor, not the full process total.
#
# The hooks run from a copy of .claude/hooks in a sandbox ops fork, with the
# test session isolation (no session id, no pin, no resolution cache).
# Each scenario also checks the exit status, so a budget cannot pass because
# a hook stopped early.
#
# KAN178_COUNT_BASE=1 also runs each scenario with the hooks at the KAN-178
# base commit and prints both counts. That is a manual measurement: it is
# slow on Windows, and the suite does not set it.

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

PROGRAMS="cat jq git grep egrep sed awk tr dirname basename head tail cut sort uniq wc date stat mktemp readlink realpath uname od find xargs tee"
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

# make_fork DIR HOOKSRC: a sandbox ops fork with its own copy of the hooks.
make_fork() {
  mkdir -p "$1/.claude/session" "$1/src" "$1/docs"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    printf 'x\n' > src/app.ts
    git add .apexyard-fork src/app.ts
    git commit -q -m init
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
make_fork "$WORK/new" "$HOOKS" || exit 1
if [ "${KAN178_COUNT_BASE:-0}" = 1 ]; then
  kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
  make_fork "$WORK/base" "$WORK/ref/.claude/hooks" || exit 1
fi

# count FORK HOOK PAYLOAD: print "<programs> <status>" for one hook run.
count() {
  local rc
  : > "$LOG"
  (
    cd "$1" || exit 99
    PATH="$SHIM:$PATH" KAN178_SHIM_LOG="$LOG" "$1/.claude/hooks/$2" <<<"$3" >/dev/null 2>&1
  )
  rc=$?
  printf '%s %s' "$(wc -l < "$LOG" | tr -d ' ')" "$rc"
}

bash_payload() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
edit_payload() { MSYS_NO_PATHCONV=1 jq -nc --arg f "$1" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"x",new_string:"y"}}'; }

bad=0
# scenario LABEL HOOK PAYLOAD_KIND ARG WANT_RC BUDGET
scenario() {
  local label="$1" hook="$2" kind="$3" arg="$4" want_rc="$5" budget="$6" payload res n rc
  for side in new base; do
    [ -d "$WORK/$side" ] || continue
    case "$kind" in
      bash) payload=$(bash_payload "$arg") ;;
      edit) payload=$(edit_payload "$WORK/$side/$arg") ;;
    esac
    res=$(count "$WORK/$side" "$hook" "$payload")
    n=${res% *}
    rc=${res#* }
    printf '%-28s %-5s programs=%-5s rc=%s\n' "$label" "$side" "$n" "$rc"
    [ "$side" = new ] || continue
    if [ "$rc" != "$want_rc" ]; then
      echo "FAIL [$label]: exit status $rc, want $want_rc" >&2
      bad=$((bad + 1))
    fi
    if [ "$n" -gt "$budget" ]; then
      echo "FAIL [$label]: $n external programs, budget $budget" >&2
      sort "$LOG" | uniq -c | sort -rn | head -n 12 >&2
      bad=$((bad + 1))
    fi
  done
}

# Budgets: the count measured on Git for Windows after L8b (17, 17, 87, 6 and
# 4 programs), plus a margin for other platforms. The base counts were 203,
# 200, 229, 37 and 83 programs (KAN178_COUNT_BASE=1, 2026-11-27).
scenario "bash git status" dispatch-bash.sh bash 'git status' 0 "${KAN178_BUDGET_GIT_STATUS:-30}"
scenario "bash ls" dispatch-bash.sh bash 'ls -la src' 0 "${KAN178_BUDGET_LS:-30}"
scenario "edit code: active ticket" require-active-ticket.sh edit 'src/app.ts' 2 "${KAN178_BUDGET_EDIT_CODE:-110}"
scenario "edit .claude: active ticket" require-active-ticket.sh edit '.claude/notes.md' 0 "${KAN178_BUDGET_EDIT_META:-12}"
scenario "edit code: migration" require-migration-ticket.sh edit 'src/app.ts' 0 "${KAN178_BUDGET_MIGRATION:-10}"

if [ "$bad" -ne 0 ]; then
  echo "FAIL: $bad process-count check(s) failed" >&2
  exit 1
fi
echo "PASS: every hook scenario kept its exit status and stayed inside its program budget"
