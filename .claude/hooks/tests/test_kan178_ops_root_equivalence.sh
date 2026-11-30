#!/usr/bin/env bash
# KAN-178 L4: _ops_root_main_worktree, resolve_ops_root_walk and
# resolve_ops_root must return what they returned at the KAN-178 base.
#
# L4 answers a main checkout's top level without git, and makes one git call
# instead of two for every other path. The fixtures below cover each branch
# of that decision, including the shapes where the fast path must step
# aside: a linked worktree, a subdirectory, a .git directory with a HEAD
# that git rejects, a commondir file, a .git file, a symlinked .git and a
# GIT_DIR override. On a slow host the cases stop at a time budget (see
# _kan178-reference.sh).

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

kan178_reference_dir "$WORK/ref" .claude/hooks/_lib-ops-root.sh || exit 1
REF="$WORK/ref/.claude/hooks"

F="$WORK/fx"
mkdir -p "$F"
mkrepo() {
  mkdir -p "$1"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    git add .apexyard-fork
    git commit -q -m init
  )
}
mkrepo "$F/main"
mkdir -p "$F/main/sub/deeper" "$F/main/.claude/hooks"
git -C "$F/main" worktree add -q "$F/linked" -b kan178-linked 2>/dev/null
mkdir -p "$F/linked/inside"
# A .git directory whose HEAD git rejects, inside a linked worktree.
mkdir -p "$F/linked/inside/badhead/.git/objects" "$F/linked/inside/badhead/.git/refs"
printf 'garbage\n' > "$F/linked/inside/badhead/.git/HEAD"
# A .git directory with a commondir file.
mkdir -p "$F/commondir/.git/objects" "$F/commondir/.git/refs"
printf 'ref: refs/heads/main\n' > "$F/commondir/.git/HEAD"
printf '%s\n' "$F/main/.git" > "$F/commondir/.git/commondir"
# A .git file (gitlink), as a submodule or worktree has.
mkdir -p "$F/gitfile"
printf 'gitdir: %s\n' "$F/main/.git" > "$F/gitfile/.git"
# A symlinked .git, where the platform makes symlinks.
mkdir -p "$F/symgit"
ln -s "$F/main/.git" "$F/symgit/.git" 2>/dev/null || true
# A plain directory with no repository at all.
mkdir -p "$F/plain/child"
PINS="$WORK/pins"
mkdir -p "$PINS"

# Each case: KIND|PATH. KIND mw, walk, gitdir (mw with GIT_DIR set) or pin.
CASES=()
for p in "$F/linked" "$F/main" "$F/main/sub" "$F/main/sub/deeper" \
         "$F/linked/inside" "$F/linked/inside/badhead" "$F/commondir" \
         "$F/gitfile" "$F/symgit" "$F/plain" "$F/plain/child" "$F/missing" ""; do
  CASES+=("mw|$p" "walk|$p" "gitdir|$p")
done
for p in "$F/main" "$F/linked" "$F/main/sub"; do
  CASES+=("pin|$p")
done

# answer LIBDIR KIND PATH: print the function's output and status.
answer() {
  (
    # shellcheck disable=SC1091
    . "$1/_lib-ops-root.sh"
    case "$2" in
      mw) _ops_root_main_worktree "$3" ;;
      walk) resolve_ops_root_walk "$3" ;;
      gitdir) GIT_DIR="$F/main/.git" _ops_root_main_worktree "$3" ;;
      pin)
        printf '%s\n' "$3" > "$PINS/ops-root-kan178"
        cd "$F/plain" || exit 1
        APEXYARD_OPS_PIN_DIR="$PINS" CLAUDE_CODE_SESSION_ID=kan178 APEXYARD_OPS_DISABLE_PIN='' \
          resolve_ops_root "$F/plain"
        ;;
    esac
    printf '|rc=%s' "$?"
  )
}

PER_CASE=1
kan178_budget_init
bad=0
compared=0
linked_ok=0
for c in "${CASES[@]}"; do
  [ $((SECONDS + PER_CASE)) -lt "$KAN178_DEADLINE" ] || break
  t0=$SECONDS
  kind=${c%%|*}
  p=${c#*|}
  old=$(answer "$REF" "$kind" "$p")
  new=$(answer "$HOOKS" "$kind" "$p")
  if [ "$old" != "$new" ]; then
    bad=$((bad + 1))
    echo "MISMATCH [$kind $p]: base=[$old] current=[$new]" >&2
  fi
  # The fixture must really hold a linked worktree, or the test proves less.
  # Git for Windows prints C:/... where bash prints /c/..., so match the tail.
  if [ "$kind" = mw ] && [ "$p" = "$F/linked" ]; then
    case "$new" in
      */main\|rc=0) linked_ok=1 ;;
    esac
  fi
  compared=$((compared + 1))
  d=$((SECONDS - t0))
  [ "$d" -gt "$PER_CASE" ] && PER_CASE=$d
done
if [ "$compared" -gt 0 ] && [ "$linked_ok" -ne 1 ]; then
  echo "FAIL: the linked-worktree fixture did not normalize to the main checkout" >&2
  bad=$((bad + 1))
fi
kan178_report "ops-root resolution" "$compared" "${#CASES[@]}" "$bad" || exit 1
