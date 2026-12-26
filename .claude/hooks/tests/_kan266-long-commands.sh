#!/usr/bin/env bash
# _kan266-long-commands.sh: the KAN-266 long-command set and edge cases.
#
# KAN266_LONG_NAMES / KAN266_LONG: the twelve commands in
#   fixtures/kan266-long-commands/. Each one reached the 600 s hook limit on
#   Git for Windows on 2026-12-21. They are heredocs, multi-line scripts and
#   one-liners with 36 to 326 top-level pieces. Paths, names, ids, e-mail
#   addresses, phone numbers and passwords that pointed at a person or a
#   system were replaced. The file name gives the shape and the piece count.
#
# KAN266_EDGE: short commands that reach each fallback of the batched code
#   in _lib-detect-bash-write.sh: bytes that are not valid UTF-8, a segment
#   with no `>`, an empty syntax segment, several redirects in one segment,
#   and the single-target matchers after a redirect. The last three came
#   from the review of PR #10: a `tee` with two operands (only the batched
#   tee step names the second one), carriage returns (CRs) at line ends,
#   and a continued `gh pr` after a qualified call. On Git for Windows the
#   dispatcher's jq.exe adds a CR to each line, and grep drops a CR that
#   comes just before a newline.
#
# KAN266_BASE: the commit before KAN-266 (the KAN-178 merge, PR #9).
#
# This file defines data only. It is not a test (no test_ prefix).

KAN266_BASE=1a2f60a937ad8c1c3a1556428c0e2a5e92f47d6a

_kan266_fixture_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/fixtures/kan266-long-commands"
KAN266_LONG_NAMES=()
KAN266_LONG=()
for _kan266_f in "$_kan266_fixture_dir"/*.txt; do
  [ -f "$_kan266_f" ] || continue
  KAN266_LONG_NAMES+=("${_kan266_f##*/}")
  # $(<file) drops trailing newlines, as a Claude Code payload has none.
  KAN266_LONG+=("$(<"$_kan266_f")")
done
unset _kan266_f _kan266_fixture_dir

KAN266_EDGE=(
  $'echo hi > a\xff.txt'
  $'printf x > \xc3\xa9.txt; tee b'
  $'echo \xff; cp a b'
  'echo a > x > y; cat z >> w'
  'cp a b > c'
  'cp a b; mv c d > e'
  'echo x 2> err.log | tee -a out.log'
  'a;;b >'
  '| > x'
  'sort -o z y; yq -i . f; sed -i s/a/b/ g'
  'curl -o out.bin https://example.com/x > log; wget -O w.bin u'
  'git diff --output=d.patch; git log --output l.txt > m'
  'cat <<EOF > out
x > y
EOF'
  'cat <<EOF
a > b
EOF
echo z > real.txt'
  $'echo one\necho two > t2\n\necho three >> t3'
  'printf "%s\n" a > "q uoted.txt"; echo b > '"'s q.txt'"
  'echo x > /dev/null; echo y > ~/home.txt; echo z > $V/v.txt'
  'python -c "open(\"p.txt\",\"w\")" > py.log'
  'node -e "require(\"fs\").writeFileSync(\"n.txt\",\"\")"'
  'install -m 644 a /usr/local/b; dd if=a of=b; rm -rf c'
  'tar -xf a.tar -C out; perl -pi -e s/a/b/ f; ruby -i -pe x f'
  'echo x | tee a b'
)
# Edge 22 holds four CRs. MSYS bash 5.3 drops the CRs of a $'...' word in an
# array literal, so the element is built from a variable and appended with
# += (review of PR #10). Edge 23 follows it, so each edge keeps its index.
_kan266_cr=$'\r'
KAN266_EDGE+=("echo a > x$_kan266_cr"$'\n'"echo b >> y$_kan266_cr$_kan266_cr"$'\n'"printf z | tee c d$_kan266_cr")
KAN266_EDGE+=($'gh pr view 1 --repo owner/project\ngh pr\\\n list')
unset _kan266_cr
