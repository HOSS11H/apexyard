#!/usr/bin/env bash
# KAN-178 L3: config reads, the resolution cache and require-skill-for-issue-
# create must behave exactly as at the KAN-178 base.
#
# L3 ports upstream #1615 (one root lookup per config load, no fingerprint
# for a disabled cache), builds cache paths and file signatures without
# subshells, reads the cached JSON with the read builtin, and moves the
# ticket-create gate's git and ops-root lookups after its pattern match.
#
# Two sandbox forks hold the same files: one runs the base libraries, one
# the current ones. Each has its own pin directory, so no cache crosses
# sides. Each case runs on both sides, then the test compares stdout,
# stderr and the exit status, with each sandbox path written as <SB>. On a
# slow host the cases stop at a time budget (see _kan178-reference.sh).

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

LIBS="_lib-read-config.sh _lib-resolution-cache.sh _lib-ops-root.sh _lib-portfolio-paths.sh _lib-path-resolve.sh require-skill-for-issue-create.sh"
ref_paths=()
for f in $LIBS; do ref_paths+=(".claude/hooks/$f"); done
kan178_reference_dir "$WORK/ref" "${ref_paths[@]}" || exit 1

make_sandbox() { # DIR LIBSRC
  local sb="$1" src="$2" f
  mkdir -p "$sb/.claude/hooks" "$sb/.claude/session" "$sb/projects" "$sb/workspace"
  (
    cd "$sb" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    git add .apexyard-fork
    git commit -q -m init
  ) || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$sb/.claude/project-config.defaults.json"
  cat > "$sb/.claude/project-config.json" <<'JSON'
{
  "tracker": { "kind": "gh" },
  "ticket": { "create_command_patterns": ["gh issue create", "gh api repos/", "acme ticket new"] },
  "portfolio": { "workspace_dir": "./workspace" }
}
JSON
  for f in $LIBS; do cp "$src/$f" "$sb/.claude/hooks/$f"; done
  chmod +x "$sb/.claude/hooks/require-skill-for-issue-create.sh"
}
SB_OLD="$WORK/sb-old"
SB_NEW="$WORK/sb-new"
make_sandbox "$SB_OLD" "$WORK/ref/.claude/hooks" || exit 1
make_sandbox "$SB_NEW" "$HOOKS" || exit 1
# The cache fingerprint holds each config file's mtime, so both sandboxes
# get the same old mtime. An old mtime also lets the cache write: it refuses
# while an input file is from the current second.
for sb in "$SB_OLD" "$SB_NEW"; do
  touch -t 202601010000 "$sb/.claude/project-config.json" "$sb/.claude/project-config.defaults.json" || exit 1
done

# run_lib SB SIDE CACHE LABEL SCRIPT: run SCRIPT in SB after sourcing the
# libraries. CACHE is "off" or "on".
run_lib() {
  local sb="$1" side="$2" cache="$3" label="$4" script="$5"
  (
    cd "$sb" || exit 1
    export APEXYARD_OPS_DISABLE_PIN=1 APEXYARD_OPS_PIN_DIR="$WORK/pins-$side"
    if [ "$cache" = on ]; then
      export CLAUDE_CODE_SESSION_ID=kan178-config-test
      unset APEXYARD_DISABLE_RESOLUTION_CACHE
    else
      unset CLAUDE_CODE_SESSION_ID
      export APEXYARD_DISABLE_RESOLUTION_CACHE=1
    fi
    # shellcheck disable=SC1091
    . "$sb/.claude/hooks/_lib-read-config.sh"
    # shellcheck disable=SC1091
    . "$sb/.claude/hooks/_lib-portfolio-paths.sh"
    eval "$script"
  ) > "$WORK/$side.$label.out" 2> "$WORK/$side.$label.err"
  printf '%s\n' "$?" > "$WORK/$side.$label.rc"
}

# run_gate SB SIDE LABEL COMMAND [ENV=VALUE]: run the ticket-create gate.
run_gate() {
  local sb="$1" side="$2" label="$3" command="$4" extra="${5:-}"
  (
    cd "$sb" || exit 1
    export APEXYARD_OPS_DISABLE_PIN=1 APEXYARD_OPS_PIN_DIR="$WORK/pins-$side"
    unset CLAUDE_CODE_SESSION_ID
    export APEXYARD_DISABLE_RESOLUTION_CACHE=1
    [ -n "$extra" ] && export "${extra?}"
    jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | "$sb/.claude/hooks/require-skill-for-issue-create.sh"
  ) > "$WORK/$side.$label.out" 2> "$WORK/$side.$label.err"
  printf '%s\n' "$?" > "$WORK/$side.$label.rc"
}

# Markers for a gate case, set the same way in both sandboxes.
set_markers() { # skill|bootstrap|none
  local sb
  for sb in "$SB_OLD" "$SB_NEW"; do
    rm -f "$sb/.claude/session/active-issue-skill" "$sb/.claude/session/active-bootstrap"
    case "$1" in
      skill) printf 'feature\n' > "$sb/.claude/session/active-issue-skill" ;;
      bootstrap) printf 'handover\n' > "$sb/.claude/session/active-bootstrap" ;;
    esac
  done
}

# Each case: LABEL|KIND|ARG|ARG2. KIND lib-off, lib-on or gate.
CASES=(
  "gate-plain|gate|git status|none"
  "gate-create|gate|gh issue create --repo o/r --title x|none"
  "get-patterns|lib-off|config_get '.ticket.create_command_patterns[]'|"
  "cold|lib-on|config_get '.ticket.create_command_patterns[]'; _resolution_cache_current_fingerprint; echo; portfolio_workspace_dir; echo; portfolio_registry|"
  "warm|lib-on|config_get '.ticket.create_command_patterns[]'; _resolution_cache_current_fingerprint; echo; portfolio_workspace_dir; echo; portfolio_registry|"
  "readjson|lib-on|fp=\$(_resolution_cache_current_fingerprint); _resolution_cache_read_json \"\$fp\"; echo rc=\$?|"
  "gate-chained|gate|cd x && gh issue create --title x|none"
  "gate-skill|gate|gh issue create --title x|skill"
  "gate-bootstrap|gate|gh issue create --title x|bootstrap"
  "gate-message|gate|git commit -m 'mentions gh issue create'|none"
  "gate-api-post|gate|gh api repos/o/r/issues -f title=x|none"
  "gate-api-get|gate|gh api repos/o/r/contents/README.md|none"
  "gate-custom|gate|acme ticket new --title x|none"
  "get-all|lib-off|config_get '.'|"
  "get-kind|lib-off|config_get '.tracker.kind'|"
  "get-ws|lib-off|config_get '.portfolio.workspace_dir'|"
  "get-missing|lib-off|config_get '.no_such_key'|"
  "get-or|lib-off|config_get_or '.no_such_key' fallback|"
  "prime|lib-off|command -v config_prime_root >/dev/null 2>&1 && config_prime_root; config_get '.tracker.kind'; portfolio_projects_dir|"
)
# The meaning each gate case must keep, not only the equality.
want_rc() {
  case "$1" in
    gate-create|gate-chained|gate-api-post|gate-custom) echo 2 ;;
    gate-plain|gate-skill|gate-bootstrap|gate-message|gate-api-get) echo 0 ;;
    *) echo "" ;;
  esac
}

# A sandbox path has up to four spellings: the mktemp one (/tmp/...), the
# physical one from pwd -P, git's (C:/Users/... on Git for Windows), and
# git's with the drive mapped the way _portfolio_canonicalize maps it
# (/c/Users/...). Replace each with <SB>.
SB_OLD_GIT=$(git -C "$SB_OLD" rev-parse --show-toplevel 2>/dev/null)
SB_NEW_GIT=$(git -C "$SB_NEW" rev-parse --show-toplevel 2>/dev/null)
SB_OLD_PHYS=$(cd "$SB_OLD" && pwd -P)
SB_NEW_PHYS=$(cd "$SB_NEW" && pwd -P)
drive_form() { # PATH: C:/x -> /c/x; any other path unchanged
  case "$1" in
    [A-Za-z]:/*) printf '/%s/%s' "$(printf '%s' "${1%%:*}" | tr '[:upper:]' '[:lower:]')" "${1#?:/}" ;;
    *) printf '%s' "$1" ;;
  esac
}
SB_OLD_DRV=$(drive_form "$SB_OLD_GIT")
SB_NEW_DRV=$(drive_form "$SB_NEW_GIT")
normalize() { # FILE SB SB_GIT SB_PHYS SB_DRV: write FILE.n with each spelling of SB as <SB>
  sed -e "s|${5:-$2}|<SB>|g" -e "s|${4:-$2}|<SB>|g" -e "s|$2|<SB>|g" -e "s|${3:-$2}|<SB>|g" "$1" > "$1.n"
}

PER_CASE=1
kan178_budget_init
bad=0
compared=0
for entry in "${CASES[@]}"; do
  [ $((SECONDS + PER_CASE)) -lt "$KAN178_DEADLINE" ] || break
  t0=$SECONDS
  label=${entry%%|*}; rest=${entry#*|}
  # KAN178_ONLY="label label": run only these cases (a manual re-check).
  if [ -n "${KAN178_ONLY:-}" ]; then
    case " $KAN178_ONLY " in *" $label "*) ;; *) continue ;; esac
  fi
  kind=${rest%%|*}; rest=${rest#*|}
  arg=${rest%%|*}; arg2=${rest#*|}
  case "$kind" in
    lib-off|lib-on)
      cache=${kind#lib-}
      run_lib "$SB_OLD" old "$cache" "$label" "$arg"
      run_lib "$SB_NEW" new "$cache" "$label" "$arg"
      ;;
    gate)
      set_markers "$arg2"
      run_gate "$SB_OLD" old "$label" "$arg"
      run_gate "$SB_NEW" new "$label" "$arg"
      ;;
  esac
  for k in out err rc; do
    normalize "$WORK/old.$label.$k" "$SB_OLD" "$SB_OLD_GIT" "$SB_OLD_PHYS" "$SB_OLD_DRV"
    normalize "$WORK/new.$label.$k" "$SB_NEW" "$SB_NEW_GIT" "$SB_NEW_PHYS" "$SB_NEW_DRV"
    if ! cmp -s "$WORK/old.$label.$k.n" "$WORK/new.$label.$k.n"; then
      bad=$((bad + 1))
      echo "MISMATCH [$label.$k] (< base, > current)" >&2
      diff "$WORK/old.$label.$k.n" "$WORK/new.$label.$k.n" | head -n 20 >&2
    fi
  done
  want=$(want_rc "$label")
  if [ -n "$want" ] && [ "$(cat "$WORK/new.$label.rc")" != "$want" ]; then
    echo "FAIL [$label]: the current gate returned $(cat "$WORK/new.$label.rc"), want $want" >&2
    bad=$((bad + 1))
  fi
  if [ "$label" = readjson ] && ! grep -q 'rc=0' "$WORK/new.readjson.out"; then
    echo "FAIL [readjson]: no cached JSON was read" >&2
    bad=$((bad + 1))
  fi
  compared=$((compared + 1))
  d=$((SECONDS - t0))
  [ "$d" -gt "$PER_CASE" ] && PER_CASE=$d
done

kan178_report "config and ticket-create gate" "$compared" "${#CASES[@]}" "$bad" || exit 1
