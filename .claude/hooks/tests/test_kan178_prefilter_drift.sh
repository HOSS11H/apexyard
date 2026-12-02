#!/usr/bin/env bash
# KAN-178, review round 1 (Rex A4): the pre-check lists in
# _lib-gate-prefilter.sh copy literals from other files. This test fails when
# a list and its source drift apart.
#
# Part 1, the gates. gate_may_act copies literals from the first test of each
# gate it lists. Each such gate repeats them on one
# "# gate_may_act literals: A|B" line. The test checks that:
#   - each gate in the gate_may_act case list has that line, or is one of
#     the three write gates that part 2 covers;
#   - the line and the gate_may_act case hold the same literals;
#   - each literal is in a code line of the gate;
#   - gate_may_act answers "may act" for each literal and "cannot act" for
#     `ls`, with a review lock armed.
#
# Part 2, the write detector. For each _bdw_match_* call in
# bash_command_appears_to_write, a case in KAN178_WRITE_MUT_CASES
# (_kan178-corpus.sh) must hold no backslash, match that matcher, and pass:
#   - gate_bash_write_may_act;
#   - gate_bash_write_may_act with the command words only, plus the one
#     anywhere literal that the matcher itself needs: `>` for the redirect
#     matcher, --output for the git log and diff matcher;
#   - the union grep _bdw_any_matcher_may_match, for each matcher after it.
# Each matcher that _bdw_quoted_source_write calls must be in the chain. A
# new matcher therefore needs a case, and that case fails here until
# _GP_WRITE_WORDS and _BDW_ANY_MATCHER_PARTS cover it.
#
# Part 3, the pins (review round 2, Rex S1). Parts 1 and 2 cannot read the
# patterns of a gate, and they miss a new word in an existing matcher. So
# this part pins the exact text of each file whose behavior a pre-check
# copies:
#   - every gate in the gate_may_act case list;
#   - _lib-detect-bash-write.sh, whose matchers the write pre-check covers;
#   - _lib-command-scrub.sh, whose views must only blank or mask bytes;
#   - _lib-gate-prefilter.sh, which holds the pre-check lists (Hakim, review
#     round 3);
#   - dispatch-bash.sh, which skips a gate when its pre-check says so.
# A pin is the git blob id of the file with CR bytes removed. On a commit it
# equals `git rev-parse HEAD:.claude/hooks/<file>`. Any edit to a pinned
# file fails this test. A pin makes a silent gate skip visible in review. It
# does not make one impossible: this test prints the new pin, so the
# reviewer of the change must check the pre-check lists before the pin is
# updated. Do this review, then update the pin:
#   1. Read the change.
#   2. For a gate with a literal list: check whether the gate can now block
#      or warn on a command that holds none of its literals. If it can, add
#      the literal to gate_may_act and to the gate's literals line.
#   3. For a write gate: check that it still acts on a Bash command only
#      when bash_command_appears_to_write reports a write.
#   4. For _lib-detect-bash-write.sh: check that _GP_WRITE_WORDS and
#      _BDW_ANY_MATCHER_PARTS still cover every matcher. A new word or part
#      also needs a case in KAN178_WRITE_MUT_CASES.
#   5. For _lib-command-scrub.sh: check that each view still only blanks or
#      masks bytes of the raw command.
#   6. For _lib-gate-prefilter.sh: check that each pre-check answers "cannot
#      act" only for a command on which its gate cannot block or warn. A
#      changed list must still match its gate (parts 1 and 2).
#   7. For dispatch-bash.sh: check that it skips a gate only when
#      gate_may_act answers "cannot act", and that it still runs every gate
#      when the pre-check file or function is missing.
#   8. Set the pin to the value that this test prints.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$TEST_DIR/_test-session-isolation.sh"
# shellcheck disable=SC1091
. "$TEST_DIR/_kan178-corpus.sh"

HOOKS="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
FAILS=0
fail() {
  echo "FAIL: $*" >&2
  FAILS=$((FAILS + 1))
}

# shellcheck disable=SC1091
. "$HOOKS/_lib-gate-prefilter.sh"
# shellcheck disable=SC1091
. "$HOOKS/_lib-detect-bash-write.sh"
for f in gate_may_act gate_bash_write_may_act bash_command_appears_to_write \
         _bdw_any_matcher_may_match _bdw_syntax _bdw_operators; do
  declare -F "$f" >/dev/null 2>&1 || { echo "FAIL: function $f is missing" >&2; exit 1; }
done

# lines_of FILE FUNCTION: set BODY to the lines of FUNCTION in FILE, with any
# CR removed (a Windows checkout can have CRLF line ends).
BODY=()
lines_of() {
  local line in_fn=0
  BODY=()
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    if [ "$in_fn" -eq 0 ]; then
      [ "$line" = "$2() {" ] && in_fn=1
      continue
    fi
    [ "$line" = '}' ] && return 0
    BODY[${#BODY[@]}]=$line
  done < "$1"
  return 1
}

# in_list LIST ITEM: 0 when ITEM is one of the |-separated items in LIST.
in_list() {
  case "|$1|" in
    *"|$2|"*) return 0 ;;
  esac
  return 1
}

# --- Part 1. The gates ------------------------------------------------------
WRITE_GATES='require-active-ticket.sh|require-migration-ticket.sh|warn-review-marker-write.sh'
ROOT="$WORK/root"
mkdir -p "$ROOT/.claude/session"
: > "$ROOT/.claude/session/active-reviewer"

lines_of "$HOOKS/_lib-gate-prefilter.sh" gate_may_act \
  || { echo "FAIL: gate_may_act not found in _lib-gate-prefilter.sh" >&2; exit 1; }

# Each label line of the gate case, with the literals of the first `*...*`
# pattern under it.
GATES=()
PRE=()
cur=""
for line in "${BODY[@]}"; do
  case "$line" in
    '    '[!' *']*')')
      cur=${line#    }
      cur=${cur%)}
      GATES[${#GATES[@]}]=$cur
      PRE[${#PRE[@]}]=""
      continue
      ;;
  esac
  [ -n "$cur" ] || continue
  t=${line#"${line%%[![:space:]]*}"}
  case "$t" in
    '*)'*) ;;
    '*'*)
      last=$((${#PRE[@]} - 1))
      if [ -z "${PRE[$last]}" ]; then
        pats=${t%%)*}
        lits=""
        IFS='|' read -r -a parts <<< "$pats"
        for p in "${parts[@]}"; do
          p=${p#\*}
          p=${p%\*}
          p=${p//\'/}
          lits="${lits:+$lits|}$p"
        done
        PRE[$last]=$lits
      fi
      ;;
  esac
done
[ "${#GATES[@]}" -gt 0 ] || fail "found no gate in the gate_may_act case list"

checked_gates=0
i=0
while [ "$i" -lt "${#GATES[@]}" ]; do
  label=${GATES[$i]}
  pre=${PRE[$i]}
  i=$((i + 1))
  IFS='|' read -r -a names <<< "$label"
  for g in "${names[@]}"; do
    if in_list "$WRITE_GATES" "$g"; then
      [ -n "$pre" ] && fail "$g is a write gate, but gate_may_act gives it a literal list: $pre"
      continue
    fi
    if [ ! -f "$HOOKS/$g" ]; then
      fail "gate_may_act lists $g, but $HOOKS/$g does not exist"
      continue
    fi
    [ -n "$pre" ] || { fail "gate_may_act gives $g no literal list"; continue; }
    declared=""
    n_decl=0
    code=""
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case "$line" in
        '# gate_may_act literals: '*)
          declared=${line#'# gate_may_act literals: '}
          n_decl=$((n_decl + 1))
          ;;
      esac
      t=${line#"${line%%[![:space:]]*}"}
      case "$t" in
        '#'*) ;;
        *) code="$code$line"$'\n' ;;
      esac
    done < "$HOOKS/$g"
    if [ "$n_decl" -ne 1 ]; then
      fail "$g has $n_decl '# gate_may_act literals:' line(s), wants 1"
      continue
    fi
    IFS='|' read -r -a dlits <<< "$declared"
    for l in "${dlits[@]}"; do
      case "$l" in
        ''|*'\'*) fail "$g declares an empty literal or one with a backslash: '$l'"; continue ;;
      esac
      in_list "$pre" "$l" || fail "$g declares '$l', but gate_may_act does not test it (has: $pre)"
      case "$code" in
        *"$l"*) ;;
        *) fail "$g declares '$l', but no code line of $g holds it" ;;
      esac
      gate_may_act "$g" "x${l}x" "$HOOKS" "$ROOT" \
        || fail "gate_may_act skips $g for a command that holds '$l'"
    done
    IFS='|' read -r -a plits <<< "$pre"
    for l in "${plits[@]}"; do
      in_list "$declared" "$l" || fail "gate_may_act tests '$l' for $g, but $g does not declare it"
    done
    if gate_may_act "$g" 'ls' "$HOOKS" "$ROOT"; then
      fail "gate_may_act does not skip $g for 'ls', so its literal case is not in use"
    fi
    checked_gates=$((checked_gates + 1))
  done
done
[ "$checked_gates" -gt 0 ] || fail "checked no gate with a literal list"
echo "part 1: checked $checked_gates gate(s) with a literal list"

# --- Part 2. The write detector ---------------------------------------------
lines_of "$HOOKS/_lib-detect-bash-write.sh" bash_command_appears_to_write \
  || { echo "FAIL: bash_command_appears_to_write not found" >&2; exit 1; }
M_NAMES=()
M_ARGS=()
M_UNION=()
after_union=0
for line in "${BODY[@]}"; do
  t=${line#"${line%%[![:space:]]*}"}
  case "$t" in
    '_bdw_any_matcher_may_match '*) after_union=1 ;;
    '_bdw_match_'*' "$cmd"'*'&& return 0'|'_bdw_match_'*' "$operators"'*'&& return 0')
      M_NAMES[${#M_NAMES[@]}]=${t%% *}
      case "$t" in
        *'"$operators"'*) M_ARGS[${#M_ARGS[@]}]=operators ;;
        *) M_ARGS[${#M_ARGS[@]}]=cmd ;;
      esac
      M_UNION[${#M_UNION[@]}]=$after_union
      ;;
  esac
done
[ "${#M_NAMES[@]}" -gt 0 ] || fail "found no _bdw_match_* call in bash_command_appears_to_write"
[ "$after_union" -eq 1 ] || fail "found no _bdw_any_matcher_may_match call in bash_command_appears_to_write"
ALL_M="|"
for m in "${M_NAMES[@]}"; do ALL_M="$ALL_M$m|"; done

# A matcher called only from the quoted-source check would have no case.
if lines_of "$HOOKS/_lib-detect-bash-write.sh" _bdw_quoted_source_write; then
  for line in "${BODY[@]}"; do
    case "$line" in
      *_bdw_match_*)
        q=${line#*_bdw_match_}
        q=_bdw_match_${q%%[!a-z_]*}
        in_list "$ALL_M" "$q" || fail "_bdw_quoted_source_write calls $q, which is not in the matcher chain"
        ;;
    esac
  done
else
  fail "_bdw_quoted_source_write not found"
fi

CASES=("${KAN178_WRITE_MUT_CASES[@]}")
NC=${#CASES[@]}
SYN=()
OPS=()
# view_of INDEX KIND: set VIEW to the cached syntax or operators view.
view_of() {
  if [ "$2" = operators ]; then
    [ -n "${OPS[$1]+x}" ] || OPS[$1]=$(_bdw_operators "${CASES[$1]}")
    VIEW=${OPS[$1]}
  else
    [ -n "${SYN[$1]+x}" ] || SYN[$1]=$(_bdw_syntax "${CASES[$1]}")
    VIEW=${SYN[$1]}
  fi
}

# words_only_may_act CASE ANYWHERE: gate_bash_write_may_act with only the
# words and ANYWHERE. Bash 3.2 treats an empty array as unset under set -u,
# so a byte no case holds stands for "no anywhere literal".
SAVED_ANYWHERE=("${_GP_WRITE_ANYWHERE[@]}")
NO_LITERAL=$'\001'
words_only_may_act() {
  local rc
  _GP_WRITE_ANYWHERE=("${2:-$NO_LITERAL}")
  gate_bash_write_may_act "$1"
  rc=$?
  _GP_WRITE_ANYWHERE=("${SAVED_ANYWHERE[@]}")
  return "$rc"
}

ptr=0
k=0
while [ "$k" -lt "${#M_NAMES[@]}" ]; do
  m=${M_NAMES[$k]}
  arg=${M_ARGS[$k]}
  union=${M_UNION[$k]}
  k=$((k + 1))
  case "$m" in
    _bdw_match_redirection_any_segment) aw='>' ;;
    _bdw_match_git_log_diff_output) aw='--output' ;;
    *) aw='' ;;
  esac
  # Try first the cases that hold the matcher's first name word, then every
  # case from the one after the last hit.
  key=${m#_bdw_match_}
  key=${key%%_*}
  order=()
  j=0
  while [ "$j" -lt "$NC" ]; do
    case "${CASES[$j]}" in *"$key"*) order[${#order[@]}]=$j ;; esac
    j=$((j + 1))
  done
  j=0
  while [ "$j" -lt "$NC" ]; do
    order[${#order[@]}]=$(((ptr + j) % NC))
    j=$((j + 1))
  done
  found=0
  tried="|"
  for idx in "${order[@]}"; do
    in_list "$tried" "$idx" && continue
    tried="$tried$idx|"
    c=${CASES[$idx]}
    case "$c" in *'\'*) continue ;; esac
    view_of "$idx" "$arg"
    "$m" "$VIEW" || continue
    if ! gate_bash_write_may_act "$c"; then
      fail "$m matches $(printf '%q' "$c"), but gate_bash_write_may_act skips it"
      found=2
      break
    fi
    if [ "$union" -eq 1 ]; then
      view_of "$idx" cmd
      if ! _bdw_any_matcher_may_match "$VIEW"; then
        fail "$m matches $(printf '%q' "$c"), but no _BDW_ANY_MATCHER_PARTS part does"
        found=2
        break
      fi
    fi
    words_only_may_act "$c" "$aw" || continue
    found=1
    ptr=$(((idx + 1) % NC))
    break
  done
  if [ "$found" -eq 0 ]; then
    fail "$m has no case in KAN178_WRITE_MUT_CASES that it matches and that passes the pre-check by a command word${aw:+ or '$aw'}"
  fi
done
echo "part 2: checked ${#M_NAMES[@]} matcher(s) against ${NC} case(s)"

# --- Part 3. The pins -------------------------------------------------------
# FILE|PIN. See the header for the review that comes before a pin update.
PINS=(
  'block-privileged-escalation.sh|dc792d4ff440d25b500c211368f640d501364973'
  'warn-isolated-build-risk.sh|6a584c8d679402f94c8813b7b4331a9c4d5432b0'
  'block-ambient-tracker-repo.sh|234533a036e6209b4ee434328c772bc9255a8bd4'
  'require-orbit-slice-for-ticket.sh|d716fea3e3a1ebe1d90899c97539a8ac3489962e'
  'require-active-ticket.sh|2944bf836de7f2d3f1109d2f399de164de259daa'
  'require-migration-ticket.sh|d60eb2c195a7c8ade562e78893a50c7e92963567'
  'warn-review-marker-write.sh|c4fa07f1166e4306450397b8881abfac858a2646'
  'block-reviewer-repo-mutation.sh|26eaff8b794c6d5a68e098c63bed1f72d1a8ca4d'
  '_lib-detect-bash-write.sh|91887bc13939dd6524823de5445e7b4487df92f1'
  '_lib-command-scrub.sh|0aa7efb001ce56684c449836a3071e4b687141c1'
  '_lib-gate-prefilter.sh|2884bd3a20721524a9146706fcdbce328fa21d12'
  'dispatch-bash.sh|9eec6eab71238029633a7add4dd5899584ec5669'
)
# The pinned files that are not gates.
PIN_LIBS='_lib-detect-bash-write.sh|_lib-command-scrub.sh|_lib-gate-prefilter.sh|dispatch-bash.sh'

# pin_of FILE: the git blob id of FILE with CR bytes removed.
pin_of() {
  tr -d '\r' < "$1" | git hash-object --stdin
}

PINNED="|"
NEW_PINS=""
for entry in "${PINS[@]}"; do
  f=${entry%%|*}
  want=${entry#*|}
  PINNED="$PINNED$f|"
  if [ ! -f "$HOOKS/$f" ]; then
    fail "$f has a pin, but $HOOKS/$f does not exist"
    continue
  fi
  got=$(pin_of "$HOOKS/$f")
  if [ -z "$got" ]; then
    fail "could not compute the pin of $f (git hash-object printed nothing)"
    continue
  fi
  if [ "$got" != "$want" ]; then
    fail "$f changed since its pin was set. Do the review in the header of this test, then set its pin to $got"
    NEW_PINS="$NEW_PINS  '$f|$got'"$'\n'
  fi
done

# Every gate in the gate_may_act case list needs a pin, and every pin names
# such a gate or one of the files in PIN_LIBS.
LISTED="|"
for label in "${GATES[@]}"; do
  IFS='|' read -r -a names <<< "$label"
  for g in "${names[@]}"; do
    LISTED="$LISTED$g|"
    in_list "$PINNED" "$g" || fail "gate_may_act lists $g, but this test has no pin for it"
  done
done
for entry in "${PINS[@]}"; do
  f=${entry%%|*}
  in_list "$PIN_LIBS" "$f" && continue
  in_list "$LISTED" "$f" || fail "$f has a pin, but gate_may_act does not list it"
done
if [ -n "$NEW_PINS" ]; then
  printf 'The changed files give these pins (use them only after the review):\n%s' "$NEW_PINS" >&2
fi
echo "part 3: checked ${#PINS[@]} pinned file(s)"

if [ "$FAILS" -ne 0 ]; then
  echo "FAIL: pre-check drift test found $FAILS problem(s)" >&2
  exit 1
fi
echo "PASS: every pre-check list matches its gate or matcher, and every pinned file matches its pin"
