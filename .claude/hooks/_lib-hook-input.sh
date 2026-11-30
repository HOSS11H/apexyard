#!/bin/bash
# _lib-hook-input.sh: read a hook payload and its JSON fields with fewer
# process starts (KAN-178 L5, AgDR-9002). Bash only.
#
# On Git for Windows each process start costs about half a second. A gate
# used to start `cat` for stdin and one `echo | jq` pipeline per field.
#
# The old commands were command substitutions. A command substitution
# removes trailing newlines, and the Git for Windows and Cygwin builds of
# bash also remove a carriage return before a removed newline. The helpers
# below give the value that this bash's $(...) gives. When the builtin
# answer could depend on that rule, they run a real command substitution.
#
# hook_read_stdin VAR
#   Set VAR to the value of VAR=$(cat). Up to _HIS_CHUNK bytes are read with
#   the read builtin. For a longer payload, or one with a NUL byte, a
#   command substitution replays the bytes already read and runs cat for
#   the rest. So bash drops each NUL byte and warns, as it did for $(cat).
#   (That warning names a line in this file, not a line in the hook.)
#
# hook_json_fields MODE INPUT VAR FILTER [VAR FILTER ...]
#   Set each VAR to the value the old per-field command gave:
#     keep    VAR=$(printf '%s' "$INPUT" | jq -r 'FILTER' 2>/dev/null)
#     echo    VAR=$(echo "$INPUT" | jq -r 'FILTER' 2>/dev/null)
#     strict  VAR=$(jq -r 'FILTER' <<<"$INPUT" 2>/dev/null) || VAR=""
#   One jq call reads every field. Its program prints a sentinel string
#   "\u0001" before, between and after the values, then "END". The output
#   is accepted only when it has exactly that shape, with one line ending
#   (LF, or CRLF from a text-mode jq.exe) learnt from the END field.
#   Otherwise every field is read alone with the old command. That covers a
#   jq error part way, more than one JSON value, a value that holds the
#   sentinel byte, no jq, an INPUT that holds the text \u0000 (a NUL value,
#   which bash warns about once per old command), and echo mode while the
#   xpg_echo option is on. So each VAR gets the same value either way.
#   Use it only for filters that print at most one value, for example
#   `.tool_name // empty`.

# Return early only when the functions really exist. A flag preset in the
# environment must not leave a caller without them (review round 1, Hakim
# A2 and Rex A3). The flag is set at the end of the file, after the
# definitions.
if [ -n "${_LIB_HOOK_INPUT_SOURCED:-}" ] && declare -F hook_read_stdin >/dev/null 2>&1 \
   && declare -F hook_json_fields >/dev/null 2>&1; then
  return 0
fi

_HIS_CHUNK=16384

# _his_comsub_value VAR RAW RULE: set VAR to the value of
# $(printf '%s' "$RAW"). RULE is what this bash does with a carriage return
# before a removed newline: lf (keeps it), crlf (removes it) or ask (not
# known). A RAW whose answer the rule does not settle goes to a real
# command substitution.
_his_comsub_value() {
  local __hcv_raw="$2" __hcv_s="$2" __hcv_cut=0 __hcv_v
  while :; do
    case "$__hcv_s" in
      *$'\n') __hcv_s=${__hcv_s%$'\n'}; __hcv_cut=1 ;;
      *) break ;;
    esac
  done
  if [ "$__hcv_cut" -eq 1 ]; then
    case "$__hcv_s" in
      *$'\r')
        case "$3" in
          lf) ;;
          crlf)
            # One CRLF after a byte that is neither CR nor LF: removed, as
            # the probe in hook_json_fields showed. Any other shape: ask.
            case "$__hcv_raw" in
              *$'\r\n')
                __hcv_v=${__hcv_raw%$'\r\n'}
                case "$__hcv_v" in
                  *$'\r'|*$'\n') __hcv_s=$(printf '%s' "$__hcv_raw") ;;
                  *) __hcv_s=$__hcv_v ;;
                esac
                ;;
              *) __hcv_s=$(printf '%s' "$__hcv_raw") ;;
            esac
            ;;
          *) __hcv_s=$(printf '%s' "$__hcv_raw") ;;
        esac
        ;;
    esac
  fi
  printf -v "$1" '%s' "$__hcv_s"
}

hook_read_stdin() {
  # Bytes, not characters, for read -n and ${#...}.
  local LC_ALL=C
  local __hrs_data="" __hrs_rc=0 __hrs_v=""
  IFS= read -r -d '' -n "$_HIS_CHUNK" __hrs_data || __hrs_rc=$?
  if [ "$__hrs_rc" -eq 0 ]; then
    # read stopped at a NUL byte or at the chunk size, not at the end.
    if [ "${#__hrs_data}" -lt "$_HIS_CHUNK" ]; then
      __hrs_v=$(printf '%s\0' "$__hrs_data"; cat)
    else
      __hrs_v=$(printf '%s' "$__hrs_data"; cat)
    fi
  else
    _his_comsub_value __hrs_v "$__hrs_data" ask
  fi
  printf -v "$1" '%s' "$__hrs_v"
}

hook_json_fields() {
  local __hjf_mode="$1" __hjf_input="$2"
  shift 2
  local __hjf_n=0 __hjf_i __hjf_prog='"\u0001"'
  local -a __hjf_vars=() __hjf_filters=()
  while [ "$#" -ge 2 ]; do
    __hjf_vars[__hjf_n]=$1
    __hjf_filters[__hjf_n]=$2
    __hjf_prog="$__hjf_prog, ($2), \"\\u0001\""
    __hjf_n=$((__hjf_n + 1))
    shift 2
  done
  __hjf_prog="$__hjf_prog, \"END\""

  local __hjf_out="" __hjf_status="" __hjf_body __hjf_ok=1 __hjf_t="" __hjf_rest __hjf_cnt=0
  local __hjf_rule=lf
  local -a __hjf_parts=()
  case "$__hjf_input" in
    *'\u0000'*) __hjf_ok=0 ;;
  esac
  if [ "$__hjf_mode" = echo ] && shopt -q xpg_echo 2>/dev/null; then
    __hjf_ok=0
  fi

  if [ "$__hjf_ok" -eq 1 ]; then
    # The trailer ends in CRLF. What this bash leaves of it tells how its
    # command substitution treats a carriage return before a newline.
    # stderr goes to /dev/null before the here-string opens, so a here-string
    # that cannot be made (a full disk) is silent here. Its output then has
    # the wrong shape, and the old commands below run and report as before.
    __hjf_out=$(jq -r "$__hjf_prog" 2>/dev/null <<<"$__hjf_input"; printf '\002%s\r\n' "$?")
    case "$__hjf_out" in
      *$'\r') __hjf_out=${__hjf_out%$'\r'}; __hjf_rule=lf ;;
      *) __hjf_rule=crlf ;;
    esac
    __hjf_status=${__hjf_out##*$'\002'}
    __hjf_body=${__hjf_out%$'\002'*}

    # Split the body at each sentinel byte.
    __hjf_rest=$__hjf_body
    while :; do
      case "$__hjf_rest" in
        *$'\001'*)
          __hjf_parts[__hjf_cnt]=${__hjf_rest%%$'\001'*}
          __hjf_rest=${__hjf_rest#*$'\001'}
          __hjf_cnt=$((__hjf_cnt + 1))
          ;;
        *)
          __hjf_parts[__hjf_cnt]=$__hjf_rest
          __hjf_cnt=$((__hjf_cnt + 1))
          break
          ;;
      esac
    done

    # Expected: "" before the first sentinel, one part per field, then the
    # line ending, END and the line ending again.
    if [ "$__hjf_cnt" -ne $((__hjf_n + 2)) ] || [ -n "${__hjf_parts[0]}" ]; then
      __hjf_ok=0
    else
      case "${__hjf_parts[$((__hjf_n + 1))]}" in
        $'\nEND\n') __hjf_t=$'\n' ;;
        $'\r\nEND\r\n') __hjf_t=$'\r\n' ;;
        *) __hjf_ok=0 ;;
      esac
    fi
    if [ "$__hjf_ok" -eq 1 ]; then
      __hjf_i=0
      while [ "$__hjf_i" -lt "$__hjf_n" ]; do
        case "${__hjf_parts[$((__hjf_i + 1))]}" in
          "$__hjf_t"*) ;;
          *) __hjf_ok=0; break ;;
        esac
        __hjf_i=$((__hjf_i + 1))
      done
    fi
  fi

  local __hjf_v
  if [ "$__hjf_ok" -eq 1 ]; then
    __hjf_i=0
    while [ "$__hjf_i" -lt "$__hjf_n" ]; do
      __hjf_v=${__hjf_parts[$((__hjf_i + 1))]}
      _his_comsub_value __hjf_v "${__hjf_v#"$__hjf_t"}" "$__hjf_rule"
      if [ "$__hjf_mode" = strict ] && [ "$__hjf_status" != 0 ]; then
        __hjf_v=""
      fi
      printf -v "${__hjf_vars[$__hjf_i]}" '%s' "$__hjf_v"
      __hjf_i=$((__hjf_i + 1))
    done
    return 0
  fi

  # Fallback: the old command, one field at a time.
  __hjf_i=0
  while [ "$__hjf_i" -lt "$__hjf_n" ]; do
    case "$__hjf_mode" in
      strict) __hjf_v=$(jq -r "${__hjf_filters[$__hjf_i]}" <<<"$__hjf_input" 2>/dev/null) || __hjf_v="" ;;
      echo) __hjf_v=$(echo "$__hjf_input" | jq -r "${__hjf_filters[$__hjf_i]}" 2>/dev/null) ;;
      *) __hjf_v=$(printf '%s' "$__hjf_input" | jq -r "${__hjf_filters[$__hjf_i]}" 2>/dev/null) ;;
    esac
    printf -v "${__hjf_vars[$__hjf_i]}" '%s' "$__hjf_v"
    __hjf_i=$((__hjf_i + 1))
  done
  return 0
}

_LIB_HOOK_INPUT_SOURCED=1
