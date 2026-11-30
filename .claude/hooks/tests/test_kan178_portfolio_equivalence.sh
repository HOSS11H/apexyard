#!/usr/bin/env bash
# KAN-178 L9: the portfolio path helpers must give the answers they gave at
# the KAN-178 base, now that their dirname, basename and case folding run
# without a process for plain input.
#
#   1. _portfolio_lower_to against tr, for ASCII, non-ASCII, control-byte
#      and trailing-newline strings, in the C locale and a Turkish locale.
#   2. _portfolio_canonicalize, portfolio_path_eq and portfolio_path_under
#      against the base library, for existing, missing, mixed-case and
#      sibling paths.
#   3. check-portfolio-config.sh (portfolio_validate) against the base
#      hook, in sandbox forks: in-fork defaults, a healthy split portfolio,
#      and broken configs. The test compares exit status, stdout and
#      stderr. On a slow host part 3 stops at a time budget.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
SRC_ROOT="$(cd "$HOOKS/../.." && pwd)"
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
bad=0
# Every part stops at the time budget, so the test stays under the suite's
# 120 s cap on a slow host (see _kan178-reference.sh).
: "${KAN178_EQ_BUDGET:=60}"
kan178_budget_init
total=0
check() { # LABEL WANT GOT
  total=$((total + 1))
  if [ "$2" != "$3" ]; then
    bad=$((bad + 1))
    echo "MISMATCH [$1]: want $(printf '%q' "$2") got $(printf '%q' "$3")" >&2
  fi
}
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
REF="$WORK/ref/.claude/hooks"

# --- 1. case folding --------------------------------------------------------------
for loc in '' C en_US.UTF-8 tr_TR.UTF-8; do
  kan178_budget_ok || { echo "NOTE: part 1 stopped at the time budget."; break; }
  for s in '/C/Users/Hossa/Repo' 'abc' 'ABC-xyz_09.~' 'I i İ ı' 'CAFÉ' 'İ' 'Café/ÉTÉ' $'A\tB' $'AB\n' $'AB\r' '' 'Z'; do
    want=$(LC_ALL=$loc bash -c 'printf "%s" "$1" | tr "[:upper:]" "[:lower:]"' _ "$s" 2>/dev/null)
    got=$(LC_ALL=$loc bash -c '. "$1"; _portfolio_lower_to v "$2"; printf "%s" "$v"' _ "$HOOKS/_lib-portfolio-paths.sh" "$s" 2>/dev/null)
    check "lower [$loc] $(printf '%q' "$s")" "$want" "$got"
  done
done

# --- 2. path helpers against the base -----------------------------------------------
FX="$WORK/fx"
mkdir -p "$FX/Fork/projects" "$FX/Fork/workspace" "$FX/fork-portfolio/projects/a" "$FX/plain"
( cd "$FX/Fork" && git init -q && : > .apexyard-fork ) || exit 1
: > "$FX/fork-portfolio/apexyard.projects.yaml"
helpers() { # LIBDIR
  (
    cd "$FX/Fork" || exit 1
    # shellcheck disable=SC1090
    . "$1/_lib-portfolio-paths.sh"
    for p in "$FX/Fork/projects" "$FX/fork/projects" "$FX/Fork/missing/a/b" "$FX/fork-portfolio/projects/a" \
             "$FX/Fork/../fork-portfolio/projects" "/nonexistent-kan178/x" 'C:\x\y' "$FX/plain/"; do
      printf 'canon %s=[%s]\n' "$p" "$(_portfolio_canonicalize "$p")"
      for d in "$FX/Fork" "$FX/fork" "$FX/fork-portfolio" "/"; do
        portfolio_path_eq "$p" "$d"; printf 'eq %s %s=%s\n' "$p" "$d" "$?"
        portfolio_path_under "$p" "$d"; printf 'under %s %s=%s\n' "$p" "$d" "$?"
      done
    done
  ) 2>&1
}
kan178_budget_ok && check "path helpers" "$(helpers "$REF")" "$(helpers "$HOOKS")"

# --- 3. check-portfolio-config.sh against the base -------------------------------------
make_fork() { # DIR HOOKSRC CONFIG
  mkdir -p "$1/fork"
  (
    cd "$1/fork" || exit 1
    git init -q
    : > .apexyard-fork
    : > onboarding.yaml
    printf 'version: 1\nprojects:\n  - name: example\n    repo: example/example\n' > apexyard.projects.yaml
    mkdir -p projects workspace
    : > projects/ideas-backlog.md
  ) || return 1
  mkdir -p "$1/fork-portfolio/projects" "$1/fork-portfolio/workspace"
  printf 'version: 1\nprojects: []\n' > "$1/fork-portfolio/apexyard.projects.yaml"
  : > "$1/fork-portfolio/onboarding.yaml"
  mkdir -p "$1/fork/.claude/hooks"
  cp -R "$2/." "$1/fork/.claude/hooks/"
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/fork/.claude/"
  [ -n "$3" ] && printf '%s\n' "$3" > "$1/fork/.claude/project-config.json"
  return 0
}
CONFIGS=(
  ''
  '{"portfolio":{"registry":"../fork-portfolio/apexyard.projects.yaml","projects_dir":"../fork-portfolio/projects","workspace_dir":"../fork-portfolio/workspace","onboarding":"../fork-portfolio/onboarding.yaml","ideas_backlog":"../fork-portfolio/projects/ideas-backlog.md"}}'
  '{"portfolio":{"registry":"../fork-portfolio/apexyard.projects.yaml","projects_dir":"../fork-portfolio/projects"}}'
  '{"portfolio":{"registry":"../missing/apexyard.projects.yaml"}}'
  '{"portfolio":{"projects_dir":"../fork-portfolio/../FORK/projects"}}'
)
n=0
compared=0
for cfg in "${CONFIGS[@]}"; do
  kan178_budget_ok || { echo "NOTE: part 3 stopped at the time budget."; break; }
  n=$((n + 1))
  for side in old new; do
    src=$HOOKS; [ "$side" = old ] && src=$REF
    rm -rf "$WORK/c$n-$side"
    make_fork "$WORK/c$n-$side" "$src" "$cfg" || exit 1
    (
      cd "$WORK/c$n-$side/fork" || exit 99
      printf '{"hook_event_name":"SessionStart","source":"startup"}' \
        | "$WORK/c$n-$side/fork/.claude/hooks/check-portfolio-config.sh" > "$WORK/$side.out" 2> "$WORK/$side.err"
    )
    printf '%s\n' "$?" > "$WORK/$side.rc"
    G=$(git -C "$WORK/c$n-$side/fork" rev-parse --show-toplevel)
    for k in out err rc; do
      sed -e "s|${G%/fork}|<C>|g" -e "s|$WORK/c$n-$side|<C>|g" -e "s|/c$n-$side/|/<C>/|g" "$WORK/$side.$k" > "$WORK/$side.$k.n"
    done
  done
  for k in out err rc; do
    check "check-portfolio-config config $n $k" "$(cat "$WORK/old.$k.n")" "$(cat "$WORK/new.$k.n")"
  done
  compared=$((compared + 1))
done
[ "$compared" -gt 0 ] || ! kan178_budget_ok || { echo "FAIL: part 3 compared no config" >&2; bad=$((bad + 1)); }
kan178_report "portfolio helpers" "$total" "$total" "$bad" || exit 1
