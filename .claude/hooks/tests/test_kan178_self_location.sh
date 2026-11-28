#!/usr/bin/env bash
# KAN-178 L5b and L10: library self-location without a subshell, and the
# carriage-return constant without one, must give what they gave at the
# KAN-178 base.
#
#   1. resolve_anchored_lib_dir against the base function, for plain,
#      relative, dotted, doubled-slash, missing and root-level paths, also
#      in physical mode (set -P).
#   2. The libraries that find their own directory, sourced through several
#      spellings of their path, load the same siblings as the base
#      libraries: _lib-detect-bash-write.sh (scrub and pre-check),
#      _lib-read-config.sh (resolution cache) and _lib-extract-pr.sh
#      (tracker). _config_repo_root gives the base answer.
#   3. _CR is one carriage-return byte under bash, bash --posix and, when
#      the file has LF line endings, dash.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
bad=0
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
mkdir -p "$WORK/real/sub"
: > "$WORK/real/sub/lib.sh"
ln -s "$WORK/real" "$WORK/link" 2>/dev/null || true

# --- 1. resolve_anchored_lib_dir -------------------------------------------------
RAWS=("$WORK/real/sub/lib.sh" "$WORK/real/sub/" "$WORK/real/./sub/lib.sh" "$WORK/real/sub/../sub/lib.sh"
      "$WORK//real/sub/lib.sh" "$WORK/missing/lib.sh" "/lib.sh" "sub/lib.sh" "./lib.sh" "lib.sh" ""
      "$WORK/link/sub/lib.sh" "$WORK/real/sub/.")
anchored() { # LIBDIR RAW PHYSICAL
  (
    cd "$WORK/real" || exit 1
    [ "$3" = 1 ] && set -P
    # shellcheck disable=SC1091
    . "$1/_lib-ops-root.sh"
    resolve_anchored_lib_dir "$2"
    printf '|rc=%s' "$?"
  ) 2>&1
}
for raw in "${RAWS[@]}"; do
  for phys in 0 1; do
    check "anchored $(printf '%q' "$raw") physical=$phys" "$(anchored "$REF" "$raw" "$phys")" "$(anchored "$HOOKS" "$raw" "$phys")"
  done
done

# --- 2. sibling loading through several path spellings -------------------------
# Copy both library sets so a spelling through a symlink can be built.
mkdir -p "$WORK/base-lib" "$WORK/cur-lib"
cp -R "$REF/." "$WORK/base-lib/"
cp -R "$HOOKS/." "$WORK/cur-lib/"
ln -s "$WORK/cur-lib" "$WORK/cur-link" 2>/dev/null || true
ln -s "$WORK/base-lib" "$WORK/base-link" 2>/dev/null || true
loaded() { # DIR SPELLING-KIND
  local dir="$1" kind="$2" path
  case "$kind" in
    plain) path="$dir" ;;
    dotted) path="$dir/." ;;
    doubled) path="${dir%/*}//${dir##*/}" ;;
    link) path="${dir%-lib}-link"; [ -d "$path" ] || { echo skipped; return; } ;;
  esac
  (
    cd "$WORK" || exit 1
    # shellcheck disable=SC1090
    . "$path/_lib-detect-bash-write.sh"
    printf 'scrub=%s prefilter=%s ' "$(command -v scrub_bash_command >/dev/null && echo y || echo n)" \
      "$(command -v gate_bash_write_may_act >/dev/null && echo y || echo n)"
    # shellcheck disable=SC1090
    . "$path/_lib-read-config.sh"
    printf 'cache=%s ' "$(command -v _resolution_cache_enabled >/dev/null && echo y || echo n)"
    printf 'root=[%s] ' "$(_config_repo_root)"
    # shellcheck disable=SC1090
    . "$path/_lib-extract-pr.sh"
    printf 'tracker=%s' "$(command -v tracker_review_kind >/dev/null && echo y || echo n)"
  ) 2>&1
}
for kind in plain dotted doubled link; do
  base=$(loaded "$WORK/base-lib" "$kind")
  cur=$(loaded "$WORK/cur-lib" "$kind")
  # The prefilter is new in KAN-178, so the base never has it.
  base=${base/prefilter=n/prefilter=y}
  check "siblings via $kind path" "$base" "$cur"
done

# --- 3. the carriage-return constant ---------------------------------------------
cr_of() { # SHELL...
  "$@" -c '. "$1"; printf "%s" "$_CR" | od -An -c | tr -d " \n"' _ "$HOOKS/_lib-read-config.sh" 2>/dev/null
}
check "_CR under bash" '\r' "$(cr_of bash)"
check "_CR under bash --posix" '\r' "$(cr_of bash --posix)"
if command -v dash >/dev/null 2>&1; then
  # Count CR bytes with tr: Git for Windows grep reads text mode and drops
  # the CR of a CRLF line ending, so grep cannot see it.
  if [ "$(tr -dc '\r' < "$HOOKS/_lib-read-config.sh" | wc -c | tr -d ' ')" -gt 0 ]; then
    echo "NOTE: _lib-read-config.sh has CRLF line endings in this checkout; the dash case did not run."
  else
    check "_CR under dash" '\r' "$(cr_of dash)"
  fi
fi

kan178_report "self-location and _CR" "$total" "$total" "$bad" || exit 1
