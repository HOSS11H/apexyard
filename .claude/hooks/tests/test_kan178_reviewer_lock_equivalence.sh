#!/usr/bin/env bash
# KAN-178 L7: block-reviewer-repo-mutation.sh and active_reviewer_marker_path
# must give the answers they gave at the KAN-178 base.
#
# L7 adds a union grep of the gate's first patterns, a case test for the
# word git, and a subshell-free marker path for a session id made only of
# safe bytes. This test checks:
#   1. every check's first pattern is in the gate's union list, word for word;
#   2. the marker path, from both helpers, for safe and unsafe session ids;
#   3. the gate's exit status, stdout and stderr against the base gate, with
#      no lock, a legacy lock, a session lock and an unsafe session id.
# On a slow host part 3 stops at a time budget, and on macOS it runs a fixed
# sample (see _kan178-reference.sh).

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-corpus.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
GATE="$HOOKS/block-reviewer-repo-mutation.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
bad=0
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }

# --- 1. the union list holds every first pattern -------------------------------
list=$(awk '/^_BRRM_FIRST_PATTERNS=\(/ { on = 1; next } on && /^\)/ { exit } on' "$GATE")
checks=$(awk '/^_brrm_first_re=""/ { on = 1 } on' "$GATE" \
  | sed -nE "s/^if printf '%s' \"\\\$COMMAND\" \| grep -qE (.*)(; then| && \\\\)\$/\1/p")
n_checks=$(printf '%s\n' "$checks" | grep -c .)
n_list=$(printf '%s\n' "$list" | grep -c .)
[ "$n_checks" -gt 0 ] || fail "found no check patterns after the union list"
[ "$n_checks" -eq "$n_list" ] || fail "$n_checks checks but $n_list union entries"
while IFS= read -r pat; do
  [ -n "$pat" ] || continue
  printf '%s\n' "$list" | grep -qF -- "$pat" || fail "union list lacks: $pat"
done <<EOF
$checks
EOF

# --- 2. marker paths -----------------------------------------------------------
kan178_reference_dir "$WORK/ref" .claude/hooks/_lib-review-markers.sh .claude/hooks/block-reviewer-repo-mutation.sh || exit 1
for sid in '' 'abc' '86fca0a1-a019-432b-97cd-dd8f9bae6c0b' 'A.Z_0-9' 'a/b' 'a b' '..' \
           '../x' $'a\nb' 'caf'$'\xc3\xa9' '*' '[x]' '-' 'a\b'; do
  want=$(bash -c '. "$1"; active_reviewer_marker_path /home/x "$2"' _ "$WORK/ref/.claude/hooks/_lib-review-markers.sh" "$sid")
  got=$(bash -c '. "$1"; active_reviewer_marker_path /home/x "$2"' _ "$HOOKS/_lib-review-markers.sh" "$sid")
  got_to=$(bash -c '. "$1"; active_reviewer_marker_path_to v /home/x "$2"; printf "%s" "$v"' _ "$HOOKS/_lib-review-markers.sh" "$sid")
  [ "$want" = "$got" ] || fail "marker path for $(printf '%q' "$sid"): base $(printf '%q' "$want"), now $(printf '%q' "$got")"
  [ "$want" = "$got_to" ] || fail "_to marker path for $(printf '%q' "$sid"): base $(printf '%q' "$want"), now $(printf '%q' "$got_to")"
done
want=$(CLAUDE_CODE_SESSION_ID=s1 bash -c '. "$1"; active_reviewer_marker_path /h' _ "$WORK/ref/.claude/hooks/_lib-review-markers.sh")
got=$(CLAUDE_CODE_SESSION_ID=s1 bash -c '. "$1"; active_reviewer_marker_path_to v /h; printf "%s" "$v"' _ "$HOOKS/_lib-review-markers.sh")
[ "$want" = "$got" ] || fail "_to ignores CLAUDE_CODE_SESSION_ID: $want vs $got"

# --- 3. gate answers against the base ------------------------------------------
make_fork() { # DIR HOOKSRC
  mkdir -p "$1/.claude/session"
  (
    cd "$1" || exit 1
    git init -q
    : > .apexyard-fork
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
}
kan178_reference_dir "$WORK/refall" .claude/hooks || exit 1
make_fork "$WORK/old" "$WORK/refall/.claude/hooks" || exit 1
make_fork "$WORK/new" "$HOOKS" || exit 1

GIT_CMDS=('git status' 'git diff HEAD~1' 'git log --oneline -5' 'git show HEAD:README.md'
  'git add -A' 'git commit -m x' 'git push' 'git branch' 'git branch -a' 'git branch new'
  'git config --get user.name' 'git config user.name x' 'git remote -v' 'git remote add o u'
  'git worktree list' 'git worktree add /tmp/kan178-wt HEAD' 'git worktree remove x'
  'git stash list' 'git reflog' 'git reflog expire --all' 'git notes list' 'git notes add -m x'
  'git submodule status' 'git submodule update' 'git sparse-checkout list' 'git format-patch -1'
  'git format-patch -1 --stdout' 'git rerere status' 'git maintenance run' 'git archive -o x.zip HEAD'
  'git fast-export --export-marks=m HEAD' 'cd x && git commit -m y' "echo 'git commit is forbidden'"
  'git -C repo checkout main' 'GIT_DIR=x git status' 'X=1 git worktree add /tmp/w HEAD'
  $'git status\ngit commit -m x' 'gitk' 'legit status' 'git' 'ls -la')
# STATE: none, legacy, session, unsafe
run_side() { # FORK STATE COMMAND SIDE
  local sid=""
  rm -f "$1/.claude/session"/active-reviewer*
  case "$2" in
    legacy) printf 'o/r#1:rex\n' > "$1/.claude/session/active-reviewer" ;;
    session) sid=kan178-s1; printf 'o/r#1:rex\n' > "$1/.claude/session/active-reviewer.kan178-s1" ;;
    unsafe) sid='k a/b'; printf 'o/r#1:rex\n' > "$1/.claude/session/active-reviewer.k_a_b" ;;
  esac
  (
    cd "$1" || exit 99
    jq -nc --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | CLAUDE_CODE_SESSION_ID="$sid" APEXYARD_REVIEW_OPS_ROOT="$1" "$1/.claude/hooks/block-reviewer-repo-mutation.sh" \
        > "$WORK/$4.out" 2> "$WORK/$4.err"
  )
  printf '%s\n' "$?" > "$WORK/$4.rc"
}
kan178_budget_init
total=0
compared=0
PER=1
for state in legacy session unsafe none; do
  for cmd in "${GIT_CMDS[@]}" "${KAN178_COMMANDS[@]}"; do
    total=$((total + 1))
    kan178_take $((total - 1)) || continue
    [ "$compared" -eq 0 ] || [ $((SECONDS + PER)) -lt "$KAN178_DEADLINE" ] || continue
    t0=$SECONDS
    run_side "$WORK/old" "$state" "$cmd" old
    run_side "$WORK/new" "$state" "$cmd" new
    for k in out err rc; do
      sed "s|$WORK/old|<SB>|g" "$WORK/old.$k" > "$WORK/old.$k.n"
      sed "s|$WORK/new|<SB>|g" "$WORK/new.$k" > "$WORK/new.$k.n"
      if ! cmp -s "$WORK/old.$k.n" "$WORK/new.$k.n"; then
        fail "[$state] gate $k differs from the base for: $cmd"
        diff "$WORK/old.$k.n" "$WORK/new.$k.n" | head -n 6 >&2
      fi
    done
    compared=$((compared + 1))
    d=$((SECONDS - t0)); [ "$d" -gt "$PER" ] && PER=$d
  done
done
kan178_report "reviewer lock gate" "$compared" "$total" "$bad" || exit 1
