#!/usr/bin/env bash
# KAN-178 L5: hook_read_stdin and hook_json_fields must give exactly the
# values the old commands gave.
#
#   hook_read_stdin VAR      against  VAR=$(cat)
#   hook_json_fields keep    against  VAR=$(printf '%s' "$INPUT" | jq -r F)
#   hook_json_fields echo    against  VAR=$(echo "$INPUT" | jq -r F)
#   hook_json_fields strict  against  VAR=$(jq -r F <<<"$INPUT") || VAR=""
#
# Each expected value comes from the old command on this host, so the test
# also covers the Git for Windows rule that a command substitution removes
# a carriage return before a removed newline. The inputs include the shapes
# that make the helpers fall back: a jq error part way, two JSON values,
# trailing garbage, a value with the sentinel byte or a NUL, values that end
# in carriage returns, a payload longer than the read chunk, a NUL byte in
# stdin, a jq that fails, and echo mode with xpg_echo on. A jq shim that
# writes CRLF line endings, as a text-mode jq.exe does, must give the same
# values too. On a slow host the payload passes stop at a time budget.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-reference.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
LIB="$HOOKS/_lib-hook-input.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# shellcheck disable=SC1090
. "$LIB"

bad=0
total=0
check() { # LABEL WANT GOT
  total=$((total + 1))
  if [ "$2" != "$3" ]; then
    bad=$((bad + 1))
    echo "MISMATCH [$1]: want $(printf '%q' "$2") got $(printf '%q' "$3")" >&2
  fi
}

kan178_budget_init

# --- hook_read_stdin ---------------------------------------------------------
# read_case LABEL FILE: compare the value and the count of bash's NUL-byte
# warnings with VAR=$(cat), both reading FILE through a pipe.
read_case() {
  local want got want_w got_w
  want=$(bash -c 'v=$(cat); printf "%s" "$v"' < <(cat "$2") 2> "$WORK/want.err")
  got=$(bash -c '. "$1"; hook_read_stdin v; printf "%s" "$v"' _ "$LIB" < <(cat "$2") 2> "$WORK/got.err")
  check "read_stdin $1" "$want" "$got"
  want_w=$(grep -c 'null byte' "$WORK/want.err")
  got_w=$(grep -c 'null byte' "$WORK/got.err")
  check "read_stdin $1 NUL warnings" "$want_w" "$got_w"
}
i=0
for data in '' 'abc' $'abc\n' $'abc\n\n\n' $'a\nb' $'\r\n' $'  lead\ttab  ' \
            $'x\r\n' $'x\r\r\n\n' $'x\r' $'x\n\r\n' $'\r\r\n' \
            '{"tool_name":"Bash","tool_input":{"command":"git status"}}'; do
  printf '%s' "$data" > "$WORK/in.$i"
  read_case "$i" "$WORK/in.$i"
  i=$((i + 1))
done
printf 'a\000b\n' > "$WORK/in.nul"
read_case "nul" "$WORK/in.nul"
printf 'ab\000' > "$WORK/in.nulend"
read_case "nul at end" "$WORK/in.nulend"
# Around the chunk size: exactly one chunk, one byte more, a NUL at the
# boundary, and a long payload that ends in CRLF.
awk -v n="$_HIS_CHUNK" 'BEGIN { for (i = 0; i < n; i++) printf "x" }' > "$WORK/in.chunk"
read_case "one chunk" "$WORK/in.chunk"
{ cat "$WORK/in.chunk"; printf 'y\n'; } > "$WORK/in.chunk1"
read_case "chunk plus one" "$WORK/in.chunk1"
{ cat "$WORK/in.chunk"; printf '\000z'; } > "$WORK/in.chunknul"
read_case "NUL after a chunk" "$WORK/in.chunknul"
awk 'BEGIN { for (i = 0; i < 40000; i++) printf "x"; printf "\r\n\r\n" }' > "$WORK/in.big"
read_case "long CRLF" "$WORK/in.big"

# --- hook_json_fields --------------------------------------------------------
FILTERS=(
  '.tool_name // empty'
  '.tool_input.file_path // .tool_input.path // empty'
  '.tool_input.command // empty'
  '[.tool_input.command // "", .tool_input.file_path // "", .tool_input.content // ""] | join(" ")'
  '.hook_event_name // empty'
)
PAYLOADS=(
  '{"tool_name":"Bash","tool_input":{"command":"git status"}}'
  '{"tool_name":"Bash","tool_input":"just a string"}'
  '{"tool_name":"Bash"} {"tool_name":"Edit"}'
  '{"tool_name":"Bash","tool_input":{"command":"ls"}} trailing'
  '{"tool_name":"Bash","tool_input":{"command":"a\u0001b"}}'
  '{"tool_name":"Edit","tool_input":{"file_path":"C:\\Users\\x\\a.md","old_string":"a","new_string":"b"}}'
  '{"tool_name":"Write","tool_input":{"path":"/r/a.ts","content":"x"}}'
  '{"tool_name":"Bash","tool_input":{"command":"printf \"a\\nb\\n\\n\""}}'
  '{"tool_name":"Bash","tool_input":{"command":"x\r\n"}}'
  '{"tool_name":"Bash","tool_input":{"command":"x\r"}}'
  '{"tool_name":"Bash","tool_input":{"command":"x\r\r\n\n","file_path":"\r\n\r"}}'
  '{"tool_name":"Bash","tool_input":{"command":"a\nb\r\n"}}'
  '{"tool_name":null,"tool_input":{"command":false}}'
  '{"tool_name":7,"tool_input":{"command":["a","b"],"file_path":{"k":1}}}'
  '{"tool_name":"Bash","tool_input":{"command":"a\u0000b"}}'
  '{"tool_name":"Bash","tool_input":{"command":"a\u0002b"}}'
  '{"tool_name":"Bash","tool_input":{"command":"caf\u00e9 \ud83d\ude00"}}'
  '{"tool_name":"Bash","tool_input":{"command":"a\\\\nb \\\\t"}}'
  '{"tool_name":"Bash", broken'
  ''
  '-n'
  '-e'
  'END'
  '{"hook_event_name":"SessionStart","source":"resume"}'
  '{"hook_event_name":"PostToolUse","tool_input":{"command":"cat .claude/session/reviews/x-rex.approved"}}'
)

# old_value MODE PAYLOAD FILTER: the old per-field command.
old_value() {
  local v
  case "$1" in
    keep) v=$(printf '%s' "$2" | jq -r "$3" 2>/dev/null) ;;
    echo) v=$(echo "$2" | jq -r "$3" 2>/dev/null) ;;
    strict) v=$(jq -r "$3" <<<"$2" 2>/dev/null) || v="" ;;
  esac
  printf '%s' "$v"
}

PER_PAYLOAD=1
payloads_done=0
# compare_payloads TAG END: compare payloads under the current PATH until END.
compare_payloads() {
  local tag="$1" end="$2" p n f mode v1 v2 v3 v4 v5 k got t0 d
  n=0
  for p in "${PAYLOADS[@]}"; do
    [ $((SECONDS + PER_PAYLOAD)) -lt "$end" ] || break
    t0=$SECONDS
    for mode in keep echo strict; do
      hook_json_fields "$mode" "$p" v1 "${FILTERS[0]}" v2 "${FILTERS[1]}" v3 "${FILTERS[2]}" v4 "${FILTERS[3]}" v5 "${FILTERS[4]}" 2>/dev/null
      k=0
      for f in "${FILTERS[@]}"; do
        case "$k" in
          0) got=$v1 ;; 1) got=$v2 ;; 2) got=$v3 ;; 3) got=$v4 ;; *) got=$v5 ;;
        esac
        check "$tag $mode payload $n filter $k" "$(old_value "$mode" "$p" "$f")" "$got"
        k=$((k + 1))
      done
    done
    n=$((n + 1))
    payloads_done=$((payloads_done + 1))
    d=$((SECONDS - t0))
    [ "$d" -gt "$PER_PAYLOAD" ] && PER_PAYLOAD=$d
  done
}

half=$((SECONDS + (KAN178_DEADLINE - SECONDS) / 2))
compare_payloads lf "$half" 2>/dev/null

# A text-mode jq.exe writes CRLF. The shim runs the real jq and converts.
REAL_JQ=$(command -v jq)
mkdir -p "$WORK/crlf" "$WORK/badjq"
cat > "$WORK/crlf/jq" <<SHIM
#!/usr/bin/env bash
"$REAL_JQ" "\$@" | sed 's/\$/\r/'
exit "\${PIPESTATUS[0]}"
SHIM
chmod +x "$WORK/crlf/jq"
crlf_raw=$(PATH="$WORK/crlf:$PATH" jq -r '.a' <<<'{"a":"x"}' | od -An -c | tr -d ' \n')
check "crlf shim writes CRLF" 'x\r\n' "$crlf_raw"
PATH="$WORK/crlf:$PATH" compare_payloads crlf "$KAN178_DEADLINE" 2>/dev/null

# echo mode while xpg_echo is on: echo then reads backslash escapes, and the
# helper must give the old echo answer.
p='{"tool_name":"Bash","tool_input":{"command":"a\\\\nb"}}'
want=$(bash -c 'shopt -s xpg_echo; v=$(echo "$1" | jq -r ".tool_input.command // empty" 2>/dev/null); printf "[%s]" "$v"' _ "$p")
got=$(bash -c 'shopt -s xpg_echo; . "$1"; hook_json_fields echo "$2" v ".tool_input.command // empty"; printf "[%s]" "$v"' _ "$LIB" "$p")
check "echo mode under xpg_echo" "$want" "$got"

# A jq that fails, as a missing or broken jq does: every field is empty.
cat > "$WORK/badjq/jq" <<'SHIM'
#!/usr/bin/env bash
exit 127
SHIM
chmod +x "$WORK/badjq/jq"
for mode in keep echo strict; do
  got=$(PATH="$WORK/badjq:$PATH" bash -c '. "$1"; hook_json_fields "$3" "$2" v ".tool_name // empty"; printf "[%s]" "$v"' _ "$LIB" '{"tool_name":"Bash"}' "$mode" 2>/dev/null)
  check "failing jq $mode" "[]" "$got"
done

if [ "$payloads_done" -lt $((2 * ${#PAYLOADS[@]})) ]; then
  kan178_partial "compared $payloads_done of $((2 * ${#PAYLOADS[@]})) payload passes" || bad=$((bad + 1))
fi
kan178_report "hook input helpers" "$total" "$total" "$bad" || exit 1
