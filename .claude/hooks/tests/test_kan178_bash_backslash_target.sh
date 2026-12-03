#!/usr/bin/env bash
# KAN-178, review rounds 1 and 2 (Hakim A1 and R2-A1, Rex S2, Hakim R2-A2):
# a Bash write target is the word as typed, but Bash changes some words
# before it opens the file. `C:/Use\rs/a.ts`, `C:/Use""rs/a.ts` and
# `C:/Users/$USERNAME/a.ts` all write C:/Users/.../a.ts. L8b may judge a Bash
# drive-letter target as its /c/... form only when Bash writes it as typed
# (_bash_drive_word_is_plain in _lib-path-resolve.sh). Every other target
# must keep its base verdict.
#
# Part 1: _bash_drive_word_is_plain for every byte from 0x01 to 0xFF, and
#   for spellings with quotes next to the word. Builtins only.
# Part 2: the ticket gate, base against current, in an ops fork with no
#   ticket marker of any kind, run from inside it. On Git for Windows the
#   target is the real drive-letter path of the fork; elsewhere a made-up
#   C:/Users/x/fork stands in. For each spelling:
#   - plain: the current gate must print the /c/... form on its Target line,
#     which shows that the mapping is on, and must give the base exit code;
#   - any other spelling: the current gate must give the base exit code and
#     the base Target line, word for word.
#   The fixed and the unfixed code differ on every system: the unfixed code
#   maps the word and prints its /c/... form. So a revert of the fix fails
#   this test on the Linux and macOS legs too, not only on Windows. Off
#   Windows the joined cases (\.claude\..., \docs\...) also differ in exit
#   code: unfixed, the mapped path matched an exempt arm. On Windows Bash
#   writes them next to the fork, outside every repo, so the base allows
#   them there.
#   Each case marked "block" must exit 2.
# On a slow host part 2 stops at a time budget, and on macOS it runs a fixed
# sample (see _kan178-reference.sh).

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

# --- Part 1. The plain-word rule --------------------------------------------
# shellcheck disable=SC1091
. "$HOOKS/_lib-path-resolve.sh"
if ! declare -F _bash_drive_word_is_plain >/dev/null 2>&1; then
  echo "FAIL: _lib-path-resolve.sh has no _bash_drive_word_is_plain" >&2
  bad=$((bad + 1))
else
  SAFE='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/:@%+=,~-'
  swept=0
  b=1
  while [ "$b" -le 255 ]; do
    printf -v hex '%02x' "$b"
    printf -v ch "\\x$hex"
    want=1
    if [ "$b" -ge 128 ]; then
      want=0
    else
      case "$SAFE" in *"$ch"*) want=0 ;; esac
    fi
    word="C:/a${ch}b/x.ts"
    _bash_drive_word_is_plain "$word" "echo x > $word"
    got=$?
    if [ "$got" -ne "$want" ]; then
      echo "FAIL [byte 0x$hex]: _bash_drive_word_is_plain gave $got, want $want" >&2
      bad=$((bad + 1))
    fi
    swept=$((swept + 1))
    b=$((b + 1))
  done
  # WORD|COMMAND|WANT: the extractor strips one quote at each end and stops
  # at a space, so a quote next to the word means Bash writes another path.
  QUOTED=(
    'C:/Program|echo x > "C:/Program Files/x/a.ts"|1'
    "C:/x/a.ts|echo x > 'C:/x/a.ts'|1"
    'C:/x/a|echo x > C:/x/a"b c"|1'
    'C:/x/a.ts|echo "hi there" > C:/x/a.ts|0'
    'C:/x/a.ts|echo x > C:/x/a.ts|0'
  )
  for q in "${QUOTED[@]}"; do
    w=${q%%|*}; rest=${q#*|}; c=${rest%|*}; want=${rest##*|}
    _bash_drive_word_is_plain "$w" "$c"
    got=$?
    if [ "$got" -ne "$want" ]; then
      echo "FAIL [$c]: _bash_drive_word_is_plain gave $got for $w, want $want" >&2
      bad=$((bad + 1))
    fi
  done
  echo "part 1: checked $swept bytes and ${#QUOTED[@]} quoted spellings"
fi

# --- Part 2. The ticket gate, base against current --------------------------
kan178_budget_init
kan178_reference_dir "$WORK/ref" .claude/hooks || exit 1

# Both forks are named fork, so a made-up drive path is the same on both
# sides. On Windows the real paths differ only in /base/ or /now/.
make_fork() { # DIR HOOKSRC
  mkdir -p "$1/src" "$1/.claude/session"
  (
    cd "$1" || exit 1
    git init -q
    git config user.email t@example.com
    git config user.name t
    : > .apexyard-fork
    printf 'x\n' > src/app.ts
    git add -A
    git commit -q -m fixture
  ) || return 1
  cp -R "$2" "$1/.claude/hooks" || return 1
  cp "$SRC_ROOT/.claude/project-config.defaults.json" "$1/.claude/" || return 1
}
make_fork "$WORK/base/fork" "$WORK/ref/.claude/hooks" || exit 1
make_fork "$WORK/now/fork" "$HOOKS" || exit 1

# drive_of DIR: git's C:/ spelling of DIR, or a made-up one off Windows.
drive_of() {
  local g
  g=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)
  case "$g" in
    [A-Za-z]:/Users/?*/*) printf '%s' "$g" ;;
    *) printf 'C:/Users/x/fork' ;;
  esac
}
# spell KIND DRIVEPATH REL: set T to the target as typed, and CMD to the
# command that writes it.
spell() {
  local g="$2" u
  case "$1" in
    plain) T="$g$3" ;;
    bslash) T="${g:0:6}\\${g:6}$3" ;;
    dquote) T="${g:0:6}\"\"${g:6}$3" ;;
    squote) T="${g:0:6}''${g:6}$3" ;;
    emptyvar) T="${g:0:6}\${KAN178_UNSET_X}${g:6}$3" ;;
    uservar)
      u=${g#?:/Users/}
      u=${u%%/*}
      T="${g:0:2}/Users/\$USERNAME/${g#?:/Users/"$u"/}$3"
      ;;
    glob) T="${g:0:5}?${g:6}$3" ;;
    cmdsub) T="${g:0:6}\$(true)${g:6}$3" ;;
    backtick) T="${g:0:6}\`true\`${g:6}$3" ;;
    qspace) T="\"C:/Program Files/x/fork$3\"" ;;
  esac
  CMD="echo x > $T"
}
# run_gate FORK COMMAND: set RC and TGT, the Target line of the block
# message with the fork's side name replaced, so both sides compare.
run_gate() {
  local line
  (
    cd "$1" || exit 99
    MSYS_NO_PATHCONV=1 jq -nc --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | "$1/.claude/hooks/require-active-ticket.sh" >/dev/null 2>"$WORK/err"
  )
  RC=$?
  TGT=""
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in
      'Target: '*) TGT=${line#Target: }; break ;;
    esac
  done < "$WORK/err"
  TGT=$(side_free "$TGT")
}
# side_free TEXT: TEXT with /base/fork and /now/fork both written /SIDE/fork.
side_free() {
  local s="$1" a="/base/fork" b="/now/fork" n="/SIDE/fork"
  s=${s//"$a"/"$n"}
  s=${s//"$b"/"$n"}
  printf '%s' "$s"
}

D_BASE=$(drive_of "$WORK/base/fork")
D_NOW=$(drive_of "$WORK/now/fork")
# KIND|REL|BLOCK. BLOCK 1: the case must exit 2. The first cases are the
# ones that tell fixed and unfixed code apart on every system.
CASES=(
  'plain|/src/app.ts|1'
  'bslash|/src/app.ts|1'
  'bslash|\.claude\x.json|0'
  'dquote|/src/app.ts|1'
  'squote|/src/app.ts|1'
  'emptyvar|/src/app.ts|1'
  'uservar|/src/app.ts|1'
  'glob|/src/app.ts|1'
  'cmdsub|/src/app.ts|1'
  'backtick|/src/app.ts|1'
  'qspace|/src/app.ts|0'
  'bslash|/src/new.ts|1'
  'bslash|\docs\x.txt|0'
  'bslash|/.claude/x.json|0'
  'bslash|/docs/x.md|0'
)
compared=0
j=-1
for c in "${CASES[@]}"; do
  j=$((j + 1))
  kan178_take "$j" || continue
  [ "$compared" -eq 0 ] || kan178_budget_ok || { echo "NOTE: part 2 stopped at the time budget."; break; }
  kind=${c%%|*}; rest=${c#*|}; rel=${rest%|*}; block=${rest##*|}
  label="$kind $rel"
  spell "$kind" "$D_BASE" "$rel"
  run_gate "$WORK/base/fork" "$CMD"
  rc_base=$RC; tgt_base=$TGT
  spell "$kind" "$D_NOW" "$rel"
  run_gate "$WORK/now/fork" "$CMD"
  rc_now=$RC; tgt_now=$TGT
  compared=$((compared + 1))
  if [ "$rc_base" != "$rc_now" ]; then
    echo "FAIL [$label]: base exit $rc_base, current exit $rc_now for: $CMD" >&2
    bad=$((bad + 1))
  fi
  if [ "$kind" = plain ]; then
    want=$(side_free "$(_windows_path_to_posix "$T")")
    if [ "$tgt_now" != "$want" ]; then
      echo "FAIL [$label]: current Target '$tgt_now', want the mapped '$want'" >&2
      bad=$((bad + 1))
    fi
  elif [ "$tgt_base" != "$tgt_now" ]; then
    echo "FAIL [$label]: base Target '$tgt_base', current Target '$tgt_now' for: $CMD" >&2
    bad=$((bad + 1))
  fi
  if [ "$block" = 1 ] && [ "$rc_now" != 2 ]; then
    echo "FAIL [$label]: a write with no ticket and no exemption must block (exit $rc_now)" >&2
    bad=$((bad + 1))
  fi
done
kan178_report "Bash targets that Bash changes before the write" "$compared" "${#CASES[@]}" "$bad" || exit 1
