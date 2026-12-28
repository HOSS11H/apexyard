#!/usr/bin/env bash
# KAN-266: the in-shell (_to) path helpers and the cached lookups give the
# values that the helpers at the KAN-266 base give.
#
# KAN-266 adds _resolve_real_path_to and _path_memo (_lib-path-resolve.sh),
# the _to forms in _lib-ticket-path-exemptions.sh and _lib-active-ticket.sh,
# and makes the gates call them once per write target. Under bash the
# printing _resolve_real_path now runs its _to form, so this test compares
# with the libraries at KAN266_BASE (git archive), not with each other.
#
# For each path in a sandbox tree (a repo, a linked worktree, workspace
# projects with ticket markers, missing directories, `..`, `~`, spaces, a
# trailing newline, non-ASCII bytes, and a directory symlink when the system
# can make one), from three working directories, it compares:
#   _resolve_real_path                  (printing form and _to form)
#   ticket_path_is_meta_exempt          (status, both modes)
#   ticket_path_own_toplevel            (printing form and _to form)
#   active_ticket_resolve_path, active_ticket_project_for_path
#   active_ticket_marker_for_path       (printing form and _to form)
# The current code runs each case twice in one shell, so a second, cached
# answer is compared with the base too. On a slow host the test stops at a
# time budget (see _kan178-reference.sh).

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
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

kan178_reference_dir "$WORK/ref" \
  .claude/hooks/_lib-path-resolve.sh \
  .claude/hooks/_lib-ticket-path-exemptions.sh \
  .claude/hooks/_lib-active-ticket.sh || exit 1
REF="$WORK/ref/.claude/hooks"

# --- Sandbox tree --------------------------------------------------------------
T="$WORK/t"
OPS="$T/ops"
mkdir -p "$OPS/.claude/session/tickets" "$OPS/src/deep" "$OPS/docs" "$OPS/workspace/alpha/src" \
  "$OPS/workspace/beta" "$T/outside/sub" "$T/home"
(
  cd "$OPS" || exit 1
  git init -q
  git config user.email t@example.com
  git config user.name t
  : > .apexyard-fork
  printf 'x\n' > src/app.ts
  git add .apexyard-fork src/app.ts
  git commit -q -m init
  git worktree add -q -b feat/x "$T/wt" 2>/dev/null
) || { echo "FAIL: could not build the sandbox repo" >&2; exit 1; }
(
  cd "$OPS/workspace/alpha" || exit 1
  git init -q
  git config user.email t@example.com
  git config user.name t
  : > a.txt
  git add a.txt
  git commit -q -m init
) || exit 1
printf 'repo=o/r\nnumber=1\n' > "$OPS/.claude/session/current-ticket"
printf 'repo=o/alpha\nnumber=2\n' > "$OPS/.claude/session/tickets/alpha"
mkdir -p "$OPS/.claude/session/tickets/beta"
printf 'repo=o/beta\nnumber=3\n' > "$OPS/.claude/session/tickets/beta/feat__x"
HAVE_LINK=0
if ln -s "$OPS/src" "$T/outside/link-to-src" 2>/dev/null && [ -L "$T/outside/link-to-src" ]; then
  HAVE_LINK=1
fi

PATHS=(
  "$OPS/src/app.ts" "$OPS/src/new.ts" "$OPS/src/missing/dir/a.ts" "$OPS/src/deep/../app.ts"
  "$OPS/docs/a.md" "$OPS/.claude/x.json" "$OPS/README.md" "$OPS/db/migrations/1.sql"
  "$OPS/workspace/alpha/src/b.ts" "$OPS/workspace/alpha/new/c.ts" "$OPS/workspace/beta/d.ts"
  "$T/wt/src/app.ts" "$T/wt/.claude/worktrees/z/a.ts" "$T/outside/sub/f.txt" "$T/outside/nope/g.txt"
  "$T/outside/link-to-src/app.ts" "$T/outside/link-to-src/new.ts"
  "$OPS/src" "$OPS" "$OPS/" "/" "/nonexistent-kan266/x/y"
  'src/app.ts' 'src/new.ts' './src/app.ts' 'docs/a.md' 'a.md' 'x' '=' '{},' '..' '.' '../x' 'new'
  'sub dir/a b.ts' '~/notes.txt' '~' '~other/x' "$OPS/src/é.ts" $'src/nl\n' $'src/cr\r' 'C:/repo/a.ts' '-n'
)
[ "$HAVE_LINK" = 1 ] || echo "NOTE: no directory symlink on this system; the link paths resolve as missing."
DIRS=("$OPS" "$OPS/src" "$T/outside")


# answers LIBDIR MODE LIMIT DEADLINE: one block per (dir, path) case, for
# the first LIMIT cases, stopping at DEADLINE (SECONDS) after one case. The
# base runs each case once (MODE base). The current code runs each case
# twice in one shell (MODE new), and both answers are compared with the
# base, so a second, cached answer is checked too.
answers() {
  local limit="$3" deadline="$4"
  (
    # shellcheck disable=SC1091
    . "$1/_lib-path-resolve.sh"
    # shellcheck disable=SC1091
    . "$1/_lib-ticket-path-exemptions.sh"
    # shellcheck disable=SC1091
    . "$1/_lib-active-ticket.sh"
    export HOME="$T/home"
    # shellcheck disable=SC2034  # read by the libraries
    MARKER_HOME="$OPS"; OPS_ROOT="$OPS"; WORKSPACE_DIR="$OPS/workspace"; REPO_ROOT="$OPS"
    rounds=1
    [ "$2" = new ] && rounds=2
    k=0
    for d in "${DIRS[@]}"; do
      cd "$d" || exit 1
      for p in "${PATHS[@]}"; do
        [ "$k" -lt "$limit" ] || break 2
        [ "$k" -eq 0 ] || [ "$SECONDS" -lt "$deadline" ] || break 2
        round=0
        while [ "$round" -lt "$rounds" ]; do
          round=$((round + 1))
          {
            printf '== %s | %q\n' "${d#"$T"}" "$p"
            printf 'real=%q\n' "$(_resolve_real_path "$p")"
            if [ "$2" = new ]; then
              v=""; _resolve_real_path_to v "$p"; _path_cs_to v
            else
              v=$(_resolve_real_path "$p")
            fi
            printf 'real_to=%q\n' "$v"
            ticket_path_is_meta_exempt "$p"; printf 'exempt=%s\n' "$?"
            ticket_path_is_meta_exempt "$p" migration; printf 'exempt_m=%s\n' "$?"
            printf 'own=%q\n' "$(ticket_path_own_toplevel "$p")"
            if [ "$2" = new ]; then
              v=""; ticket_path_own_toplevel_to v "$p"; _path_cs_to v
            else
              v=$(ticket_path_own_toplevel "$p")
            fi
            printf 'own_to=%q\n' "$v"
            printf 'at_res=%q\n' "$(active_ticket_resolve_path "$p")"
            printf 'at_proj=%q\n' "$(active_ticket_project_for_path "$p")"
            printf 'marker=%q\n' "$(active_ticket_marker_for_path "$p")"
            if [ "$2" = new ]; then
              v=""; active_ticket_marker_for_path_to v "$p"; _path_cs_to v
            else
              v=$(active_ticket_marker_for_path "$p")
            fi
            printf 'marker_to=%q\n' "$v"
          } > "$WORK/$2.$k.$round" 2>&1
        done
        k=$((k + 1))
      done
    done
    # The empty target gets the ops fallback marker (#1396).
    printf 'empty_marker=%q\n' "$(active_ticket_marker_for_path "")" > "$WORK/$2.empty"
  )
}

: "${KAN178_EQ_BUDGET:=80}"
kan178_budget_init
TOTAL=$((${#DIRS[@]} * ${#PATHS[@]}))
answers "$REF" base "$TOTAL" $((SECONDS + (KAN178_DEADLINE - SECONDS) / 2))
n=0
while [ -f "$WORK/base.$n.1" ]; do n=$((n + 1)); done
answers "$HOOKS" new "$n" $((SECONDS + 1000000000))
bad=0
k=0
while [ "$k" -lt "$n" ]; do
  for round in 1 2; do
    if ! cmp -s "$WORK/base.$k.1" "$WORK/new.$k.$round"; then
      bad=$((bad + 1))
      echo "MISMATCH (round $round):" >&2
      diff "$WORK/base.$k.1" "$WORK/new.$k.$round" | head -n 12 >&2
    fi
  done
  k=$((k + 1))
done
if ! cmp -s "$WORK/base.empty" "$WORK/new.empty"; then
  bad=$((bad + 1))
  echo "MISMATCH: the empty-target marker differs" >&2
fi
if [ "$n" -lt "$TOTAL" ]; then
  kan178_partial "$n" "$TOTAL" "path helper cases" || bad=$((bad + 1))
fi
[ "$n" -gt 0 ] || { echo "FAIL: compared no case" >&2; exit 1; }
if [ "$bad" -ne 0 ]; then
  echo "FAIL: the path helpers differ from the KAN-266 base in $bad comparison(s)" >&2
  exit 1
fi
echo "PASS: path helpers matched the KAN-266 base in $n of $TOTAL case(s), cached and uncached"
