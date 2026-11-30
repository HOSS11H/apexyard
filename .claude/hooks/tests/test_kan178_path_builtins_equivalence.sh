#!/usr/bin/env bash
# KAN-178 L8c: _path_dirname_to and _path_basename_to must give the values
# of $(dirname "$P") and $(basename "$P"), and the path helpers and the
# active-ticket gate that use them must answer as at the KAN-178 base.
#
#   1. Both helpers against the real commands, for plain paths and for the
#      shapes that fall back (empty, -x, //, backslash, C:, newline, CR).
#   2. _resolve_real_path, _ticket_path_existing_dir, the canonical form,
#      the own toplevel and both exemption shapes against the base
#      libraries, for existing, missing, nested, relative and dotted paths.
#   3. require-active-ticket.sh on Edit payloads against the base gate, in
#      two sandbox forks, with no ticket and with a ticket.
# On a slow host part 3 stops at a time budget (see _kan178-reference.sh).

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
: "${KAN178_EQ_BUDGET:=25}"
kan178_budget_init
total=0
check() { # LABEL WANT GOT
  total=$((total + 1))
  if [ "$2" != "$3" ]; then
    bad=$((bad + 1))
    echo "MISMATCH [$1]: want $(printf '%q' "$2") got $(printf '%q' "$3")" >&2
  fi
}

# --- 1. the helpers ------------------------------------------------------------
PATHS=('/' '/a' '/a/' 'a' 'a/' 'a/b' 'a/b/' '/a/b/c' '/a/b/c/' '.' '..' '/..' 'a/..'
  './a' '../a/b' '/c/Users/x y/z.ts' 'caf'$'\xc3\xa9''/b' $'\xff\xfe/x' '/a/b.c.d'
  '' '-x' '-' '//' '//a' '///a' 'a//b' '/a//' 'a\b' 'C:' 'C:/x' 'C:\x\y' $'a\nb' $'a\n' $'a\r' $'/x/a\r\n'
  'C:/a/b' 'C:/a/b/' 'c:/x y/z' 'C:/' 'C:a/b' 'C:/a:b' 'C:/a/b/c.txt' 'Z:/a' '1:/a')
# shellcheck disable=SC1091
. "$HOOKS/_lib-path-resolve.sh"
for p in "${PATHS[@]}"; do
  kan178_budget_ok || { echo "NOTE: part 1 stopped at the time budget."; break; }
  want=$(dirname "$p" 2>"$WORK/w.err"); want_err=$(cat "$WORK/w.err")
  got=""
  _path_dirname_to got "$p" 2>"$WORK/g.err"; got_err=$(cat "$WORK/g.err")
  check "dirname $(printf '%q' "$p")" "$want" "$got"
  check "dirname stderr $(printf '%q' "$p")" "$want_err" "$got_err"
  want=$(basename "$p" 2>"$WORK/w.err"); want_err=$(cat "$WORK/w.err")
  _path_basename_to got "$p" 2>"$WORK/g.err"; got_err=$(cat "$WORK/g.err")
  check "basename $(printf '%q' "$p")" "$want" "$got"
  check "basename stderr $(printf '%q' "$p")" "$want_err" "$got_err"
done

# --- 2. path helpers against the base -------------------------------------------
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1
FX="$WORK/fx"
mkdir -p "$FX/repo/src/deep" "$FX/repo/.claude/hooks" "$FX/repo/docs" "$FX/plain/x"
( cd "$FX/repo" && git init -q ) || exit 1
printf 'x\n' > "$FX/repo/src/app.ts"
ln -s "$FX/repo/src" "$FX/link" 2>/dev/null || true
HELPER_PATHS=("$FX/repo/src/app.ts" "$FX/repo/src/new/deeper/a.ts" "$FX/repo/.claude/x.md"
  "$FX/repo/docs/a/b/c.md" "$FX/repo/src/deep/../app.ts" "$FX/repo/docs/new/../../src/a.ts"
  "$FX/plain/x/y/z" "$FX/missing/a/b" "$FX/link/app.ts" "$FX/link/new/a.ts" "/" "/nonexistent-kan178/a"
  "src/app.ts" "docs/x.md" "./a/../b.ts" "$FX/repo/README.md" "$FX/repo/x.example")
helper_out() { # LIBDIR PATH
  (
    cd "$FX/repo" || exit 1
    # shellcheck disable=SC1091
    . "$1/_lib-path-resolve.sh"
    # shellcheck disable=SC1091
    . "$1/_lib-ticket-path-exemptions.sh"
    printf 'real=[%s]\n' "$(_resolve_real_path "$2")"
    printf 'existing=[%s]\n' "$(_ticket_path_existing_dir "$2")"
    printf 'canon=[%s]\n' "$(_ticket_path_canonicalize "$2")"
    printf 'top=[%s]\n' "$(ticket_path_own_toplevel "$2")"
    ticket_path_is_meta_exempt "$2"; printf 'exempt=%s\n' "$?"
    ticket_path_is_meta_exempt "$2" migration; printf 'exempt_mig=%s\n' "$?"
  ) 2>&1
}
for p in "${HELPER_PATHS[@]}"; do
  kan178_budget_ok || { echo "NOTE: part 2 stopped at the time budget."; break; }
  check "helpers $p" "$(helper_out "$WORK/ref/.claude/hooks" "$p")" "$(helper_out "$HOOKS" "$p")"
done

# --- 3. the active-ticket gate against the base ---------------------------------
make_fork() { # DIR HOOKSRC
  mkdir -p "$1"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    mkdir -p src docs .claude/session
    printf 'x\n' > src/app.ts
    git add -A
    git commit -q -m fixture
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
make_fork "$WORK/old" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1
GATE_CASES=('none|src/app.ts' 'none|src/new/a.ts' 'none|.claude/notes.md' 'none|docs/a/b.md'
  'none|README.md' 'none|src/../docs/x.md' 'none|docs/../src/b.ts' 'ticket|src/app.ts'
  'ticket|src/new/deeper/c.ts' 'none|OUTSIDE')
run_gate() { # SB STATE REL SIDE
  local target
  rm -f "$1/.claude/session/current-ticket"
  [ "$2" = ticket ] && printf 'repo=o/r\nnumber=1\n' > "$1/.claude/session/current-ticket"
  if [ "$3" = OUTSIDE ]; then target="$WORK/outside-$4/notes.txt"; else target="$1/$3"; fi
  (
    cd "$1" || exit 99
    MSYS_NO_PATHCONV=1 jq -nc --arg f "$target" '{tool_name:"Edit",tool_input:{file_path:$f,old_string:"x",new_string:"y"}}' \
      | "$1/.claude/hooks/require-active-ticket.sh" > "$WORK/$4.out" 2> "$WORK/$4.err"
  )
  printf '%s\n' "$?" > "$WORK/$4.rc"
}
# git prints a sandbox path as C:/... on Git for Windows. Replace that
# spelling too, so the two sandboxes compare equal.
G_OLD=$(git -C "$WORK/old" rev-parse --show-toplevel)
G_NEW=$(git -C "$WORK/new" rev-parse --show-toplevel)
G_ROOT=${G_OLD%/old}
compared=0
PER=1
for c in "${GATE_CASES[@]}"; do
  [ "$compared" -eq 0 ] || [ $((SECONDS + PER)) -lt "$KAN178_DEADLINE" ] || break
  t0=$SECONDS
  state=${c%%|*}; rel=${c#*|}
  run_gate "$WORK/old" "$state" "$rel" old
  run_gate "$WORK/new" "$state" "$rel" new
  for k in out err rc; do
    sed -e "s|$G_OLD|<SB>|g" -e "s|$WORK/old|<SB>|g" -e "s|outside-old|outside|g" -e "s|$G_ROOT|<W>|g" -e "s|$WORK|<W>|g" "$WORK/old.$k" > "$WORK/old.$k.n"
    sed -e "s|$G_NEW|<SB>|g" -e "s|$WORK/new|<SB>|g" -e "s|outside-new|outside|g" -e "s|$G_ROOT|<W>|g" -e "s|$WORK|<W>|g" "$WORK/new.$k" > "$WORK/new.$k.n"
    check "gate $c $k" "$(cat "$WORK/old.$k.n")" "$(cat "$WORK/new.$k.n")"
  done
  compared=$((compared + 1))
  d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
done
if [ "$compared" -lt "${#GATE_CASES[@]}" ]; then
  kan178_partial "part 3 compared $compared of ${#GATE_CASES[@]} gate cases" || bad=$((bad + 1))
fi
[ "$compared" -gt 0 ] || { echo "FAIL: part 3 compared no gate case" >&2; bad=$((bad + 1)); }
kan178_report "path builtins" "$total" "$total" "$bad" || exit 1
