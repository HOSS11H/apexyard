#!/bin/bash
# KAN-266, Local CI r2 of PR #10: the validity check in
# _lib-detect-bash-write.sh fails safe on an iconv that does not reject
# invalid UTF-8.
#
# The library runs its literal guards and batched greps only on text that
# is ASCII or valid UTF-8, and asks iconv whether a non-ASCII text is valid.
# musl's iconv (the Alpine bash 3.2 image) exits 0 on the byte 0xFF, so on
# that image the library took text that it never proved valid as valid. The
# library now probes iconv once with 0xFF, and trusts it only when it
# rejects that byte. Otherwise non-ASCII text takes the per-piece path, as
# it does with no iconv.
#
# The stub iconv below stands in for musl's iconv: it exits 0 for any input.
# This PC and Linux CI have an iconv that rejects the byte, so the stub is
# how the musl case runs there.
#
# Part 1: with the stub first on PATH, and _BDW_VALID=1 and the probe
#   answer _BDW_ICONV_TRUST=1 exported, _BDW_VALID is empty after the
#   library loads, and _bdw_valid_for gives 0 for a command with an invalid
#   byte. At dfa0c049 it gives '|1'. A library that does not reset the probe
#   answer when it loads gives '|1' too (review of PR #10).
# Part 2: with the stub, the five detector answers for three invalid
#   commands and one valid non-ASCII command equal the answers with no iconv
#   on PATH. Both sides use the same PATH of wrappers. Only the stub differs.
# Part 3: the host's own iconv. When it rejects 0xFF, valid non-ASCII text
#   keeps the fast path (_BDW_VALID=1). glibc and Git for Windows reject the
#   byte. macOS is expected to reject it, but was not run. When it does not
#   (musl), that text takes the slow path. One shell probes at most once.
#
# HOOKS_OVERRIDE runs the test against another hooks directory.

set -u

# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_test-session-isolation.sh"

SRC_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HOOKS="${HOOKS_OVERRIDE:-$SRC_ROOT/.claude/hooks}"
LIB="$HOOKS/_lib-detect-bash-write.sh"
bad=0
fail() { echo "FAIL: $*" >&2; bad=$((bad + 1)); }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

INVALID=$'echo hi > a\xff.txt'
VALID_HI=$'printf x > \xc3\xa9.txt; tee b'

# NOICONV: a PATH directory of wrappers for the programs that the library
# and its helpers run, and no iconv.
NOICONV="$WORK/noiconv"
mkdir -p "$NOICONV"
for p in cat grep egrep sed awk tr dirname basename head tail cut sort uniq \
         wc od find xargs tee mktemp rm ls env perl python3; do
  real=$(type -P "$p" 2>/dev/null) || continue
  [ -n "$real" ] || continue
  printf '#!/bin/sh\nexec '\''%s'\'' "$@"\n' "$real" > "$NOICONV/$p"
  chmod +x "$NOICONV/$p"
done

# STUB: the stand-in for musl's iconv. It reads its input and exits 0.
STUB="$WORK/stub"
mkdir -p "$STUB"
printf '#!/bin/sh\ncat >/dev/null\nexit 0\n' > "$STUB/iconv"
chmod +x "$STUB/iconv"

# --- Part 1: the stub, and an exported _BDW_VALID=1 and _BDW_ICONV_TRUST=1 ---
probe=$(PATH="$STUB:$PATH" _BDW_VALID=1 _BDW_ICONV_TRUST=1 "$BASH" -c '
  . "$1"
  printf "%s|" "${_BDW_VALID-unset}"
  f() { local _BDW_VALID="${_BDW_VALID:-}"; _bdw_valid_for "$1"; printf "%s" "$_BDW_VALID"; }
  f "$2"
' _ "$LIB" "$INVALID")
if [ "$probe" = "|0" ]; then
  echo "PASS: with an iconv that accepts 0xFF, an invalid command is not taken as valid"
else
  fail "with the stub iconv, expected '|0' (empty, then 0 for an invalid byte), got '$probe'"
fi

# --- Part 2: the stub against no iconv ---------------------------------------
# answers PATH CMD...: the five detector answers for each CMD, in one shell.
answers() {
  local p="$1"
  shift
  PATH="$p" "$BASH" -c '
    . "$1"
    shift
    for c in "$@"; do
      bash_command_appears_to_write "$c"; echo "appears=$?"
      bash_command_is_deletion_only "$c"; echo "deletion_only=$?"
      echo "-- targets"; bash_extract_write_targets "$c"; echo "rc=$?"
      echo "-- targets all"; bash_extract_write_targets "$c" all; echo "rc=$?"
      bash_command_has_unextractable_write "$c"; echo "unextractable=$?"
    done 2>&1
  ' _ "$LIB" "$@"
}
CASES=("$INVALID" $'echo \xff; cp a b' $'printf \xc3 | tee a b > c.txt' "$VALID_HI")
none=$(answers "$NOICONV" "${CASES[@]}")
stub=$(answers "$STUB:$NOICONV" "${CASES[@]}")
case "$none$stub" in
  *"not found"*|*"No such file"*)
    fail "a program is missing from the wrapper PATH"
    printf '%s\n' "$none" | grep -E "not found|No such file" | head -n 5 >&2
    ;;
esac
if [ -n "$none" ] && [ "$none" = "$stub" ]; then
  echo "PASS: with the stub iconv, the detector answers equal the answers with no iconv (${#CASES[@]} commands)"
else
  fail "the detector answers with the stub iconv differ from the answers with no iconv"
  diff <(printf '%s\n' "$none") <(printf '%s\n' "$stub") | head -n 20 >&2
fi

# --- Part 3: the host's iconv ------------------------------------------------
# A wrapper first on PATH saves each iconv input to a file, then runs the
# host's iconv on it.
LOGBIN="$WORK/logbin"
LOGD="$WORK/inputs"
mkdir -p "$LOGBIN" "$LOGD"
host=$(type -P iconv 2>/dev/null) || host=""
want_valid=0
if [ -n "$host" ]; then
  printf '#!/bin/sh\nf=$(mktemp "%s/in.XXXXXX") || exit 2\ncat > "$f"\nexec '\''%s'\'' "$@" < "$f"\n' \
    "$LOGD" "$host" > "$LOGBIN/iconv"
  chmod +x "$LOGBIN/iconv"
  if printf '\377' | "$host" -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
    echo "NOTE: this host's iconv accepts 0xFF, so valid non-ASCII text takes the slow path"
  else
    want_valid=1
  fi
else
  echo "NOTE: no iconv on this host, so non-ASCII text takes the slow path"
fi
got=$(PATH="$LOGBIN:$PATH" "$BASH" -c '
  . "$1"
  g() { local _BDW_VALID=""; _bdw_valid_for "$1"; printf "%s" "$_BDW_VALID"; }
  g "$2"; g "$2 c"; g "$3"
' _ "$LIB" "$VALID_HI" "$INVALID")
if [ "$got" = "${want_valid}${want_valid}0" ]; then
  echo "PASS: the host's iconv gives the expected path (valid text: $want_valid, invalid text: 0)"
else
  fail "with the host's iconv, expected '${want_valid}${want_valid}0', got '$got'"
fi
probes=0
for f in "$LOGD"/in.*; do
  [ -f "$f" ] || continue
  x=""
  LC_ALL=C IFS= read -r -d '' x < "$f"
  [ "$x" = $'\377' ] && probes=$((probes + 1))
done
want_probes=0
[ -n "$host" ] && want_probes=1
if [ "$probes" -eq "$want_probes" ]; then
  echo "PASS: one shell probed iconv $probes time(s) for three checks"
else
  fail "expected $want_probes iconv probe(s) in one shell, got $probes"
fi

if [ "$bad" -ne 0 ]; then
  echo "FAIL: $bad problem(s)" >&2
  exit 1
fi
echo "PASS: the validity check fails safe on an iconv that accepts invalid UTF-8"
