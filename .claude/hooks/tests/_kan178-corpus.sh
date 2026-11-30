#!/usr/bin/env bash
# _kan178-corpus.sh: Bash command corpora for the KAN-178 equivalence tests.
#
# KAN178_COMMANDS holds commands of every shape the always-run gates see.
# The first part is ordered so a time-budgeted run on a slow host still sees
# the cases that pin each pre-check literal: one case where only that literal
# makes a write, and one near miss where the literal is inside another word.
# The tests compare the KAN-178 base and the current code on every entry.
#
# This file defines arrays only. It is not a test (no test_ prefix).

# shellcheck disable=SC2034  # used by the tests that source this file
KAN178_COMMANDS=(
  # Read-only commands agents run most.
  'git status'
  'ls -la'
  'true'
  'gh pr view 82 --repo acme/widgets --json title,files'
  'cat README.md'
  # One write literal each. Each case is a write only because of that literal.
  'echo x > out.txt'
  'cmd\x00 out'
  'echo a\btee f'
  'git log --output=log.txt'
  'tee out.txt'
  'sed -i s/a/b/ f.txt'
  "awk -i inplace '{print}' f.txt"
  'cp a b'
  'mv a b'
  'rm -rf build'
  'dd if=a of=b'
  'install -m 644 a b'
  'tar -xf a.tar'
  'curl -o page.html https://example.com'
  'wget -O page.html https://example.com'
  'sort -o out.txt in.txt'
  'yq -i .a=1 f.yaml'
  "python3 -c \"open('f','w').write('x')\""
  "node -e \"require('fs').writeFileSync('f','x')\""
  "ruby -e \"File.write('f','x')\""
  "perl -e 'unlink \"f\"'"
  "php -r 'unlink(\"f\");'"
  'go run main.go'
  'deno run x.ts'
  'bun run x.ts'
  # Near misses: the literal sits inside another word.
  'echo xtee'
  'cat format.txt'
  'git add docs.md'
  'pnpm start'
  'ls node_modules'
  'echo golang'
  'gh issue list --state closed'
  'echo installer'
  'cd target'
  'echo used curly cpu mvp yqx pythonic nodes rubyx perlish phpx godeno bunx'
  'mytee f'
  'xsed -i f'
  # Case: the matchers are case-sensitive.
  'echo TEE SED'
  "Python3 -c \"open('f','w')\""
  # Separators and grouping before a literal.
  $'echo x\ntee f'
  'echo x;tee f'
  'echo x&&tee f'
  'echo x||tee f'
  'echo x|tee f'
  '(tee f)'
  'echo `tee f`'
  'echo $(tee f)'
  "bash -c 'echo x > f'"
  'sh -c "tee f"'
  "echo 'x'tee f"
  'echo "x"tee f'
  $'echo \xc3\xa9tee f'
  $'echo \x80tee f'
  # Redirects and descriptor copies.
  'git status 2>&1'
  'cat a 2>/dev/null'
  'cmd >&2'
  'echo x >> f'
  'echo x &> f'
  'echo x >| f'
  'cmd <> f'
  'cmd >& f'
  'echo x>f'
  'false ||> src/app.ts'
  'diff a >(sort)'
  'ls | head -5'
  'grep x f | sort | uniq -c'
  # Tool option forms.
  "sed -i '' s/a/b/ f"
  'sed -Ei s/a/b/ f'
  'sed --in-place s/a/b/ f'
  "sed -n '/x/w out' f"
  "sed 's/a/b/' f"
  'sed -n 1p f'
  'tar xf a.tar'
  'tar --extract -f a.tar'
  'tar -tf a.tar'
  'curl --output f https://x'
  'curl -so f https://x'
  'curl -s https://x'
  'wget -q https://x'
  'git diff --output f'
  'git log --format=%h'
  'sort -uo f a'
  'sort a'
  'yq . a.yaml'
  'python3 --version'
  "python3 - <<'EOF'
open('f','w')
EOF"
  "python -c 'import pathlib; pathlib.Path(\"f\").write_text(\"x\")'"
  "python3 -c \"print(1)\""
  "node <<EOF
require('fs').writeFileSync('f','x')
EOF"
  "node -e 'console.log(1)'"
  'deno x.ts'
  'bun x.ts'
  'deno --version'
  'bun --version'
  'install --help'
  'cp --help'
  'rm --version'
  'git rm --cached a'
  'git mv a b'
  'git rm a; rm b'
  # Quoted data and interpreter source.
  "echo 'a' | sed -n 'w out' f"
  "printf x | python3 -c \"open('f','w')\""
  "cat x | node -e \"require('fs').writeFileSync(1)\""
  "grep -nE 'approved|rm -f|active-reviewer' notes.md"
  "echo 'run git push later' > notes.txt"
  "printf '%s' 'gh pr create --title x'"
  # Heredoc bodies.
  "cat <<'EOF'
echo > f
EOF"
  "cat > f <<EOF
x
EOF"
  # Continuations and backslashes.
  $'git \\\n  status'
  $'echo a \\\n tee f'
  'printf "a\\n"'
  'echo C:\Users\x'
  # Review markers, tracker and merge words.
  'cat .claude/session/reviews/o__r__1-rex.approved'
  "printf '%s\\n' x > .claude/session/reviews/o__r__1-rex.approved"
  'gh issue create --repo o/r --title x'
  'gh api repos/o/r/issues -f title=x'
  'gh pr merge 5 --squash'
  'git merge main'
  'echo merge'
  'sudo ls'
  'git push --force'
  'cd /tmp/x && git reset --hard'
  'git checkout -f main'
  'git clean -fd'
)

# Commands that are writes for the base detector because of exactly one
# pre-check literal or one union part. test_kan178_write_detector_equivalence.sh
# runs its mutation checks on these. test_kan178_prefilter_drift.sh needs a
# case here for each matcher in bash_command_appears_to_write, so a new
# matcher needs a new case.
# shellcheck disable=SC2034  # used by the tests that source this file
KAN178_WRITE_MUT_CASES=(
  'echo x > out.txt'
  'echo a\btee f'
  'git log --output=log.txt'
  'tee out.txt'
  'sed -i s/a/b/ f.txt'
  "sed -n '/x/w out' f"
  "echo 'a' | sed -n 'w out' f"
  "awk -i inplace '{print}' f.txt"
  'cp a b'
  'mv a b'
  'rm -rf build'
  'dd if=a of=b'
  'install -m 644 a b'
  'tar -xf a.tar'
  'tar --extract -f a.tar'
  'curl -o page.html https://example.com'
  'wget -O page.html https://example.com'
  'sort -o out.txt in.txt'
  'yq -i .a=1 f.yaml'
  "python3 -c \"open('f','w').write('x')\""
  "python3 - <<'EOF'
open('f','w')
EOF"
  "node -e \"require('fs').writeFileSync('f','x')\""
  "node <<EOF
require('fs').writeFileSync('f','x')
EOF"
  "ruby -e \"File.write('f','x')\""
  "ruby <<EOF
File.write('f','x')
EOF"
  "perl -e 'unlink \"f\"'"
  "php -r 'unlink(\"f\");'"
  'go run main.go'
  'deno run x.ts'
  'deno x.ts'
  'bun run x.ts'
  'bun x.ts'
)

# Merge-shaped and merge-adjacent commands for is_merge_command.
# shellcheck disable=SC2034  # used by the tests that source this file
KAN178_MERGE_COMMANDS=(
  'git status'
  'ls -la'
  'gh pr view 5'
  'gh pr merge 5 --squash'
  'gh pr merge 5'
  'gh api repos/o/r/pulls/5/merge -X PUT'
  'gh api repos/o/r/pulls/5'
  'glab mr merge 5'
  'glab api projects/1/merge_requests/2/merge'
  'tracker_pr_merge o/r 5 squash true'
  "bash -c 'gh pr merge 5 --squash'"
  "bash -c 'tracker_pr_merge acme/app 42 squash true'"
  "python3 -c \"import subprocess; subprocess.run(['gh','pr','merge','5'])\""
  "python3 -c \"subprocess.run(['gh', 'pr', 'merge', '5'])\""
  $'gh pr \\\nmerge 5'
  $'gh pr mer\\\nge 5'
  $'gh \\\n pr \\\n merge 5'
  $'echo x # comment \\\ngh pr merge 5'
  'git merge main'
  'echo merge'
  'echo gh pr merge'
  "echo 'gh pr merge 5'"
  'gh pr me""rge 5'
  'g"h" pr merge 5'
  'git commit -m "fix tracker_pr_merge wrapper"'
  'git add foo && tracker_pr_merge acme/app 42 squash true'
  'echo a\\b'
  'printf "\\n"'
  'gh api repos/o/r/pulls/5/merge_ref'
  'glab api projects/1/merge_requests/2'
)
