#!/bin/bash
# Tests for plain_command, the shape check both command guards apply beside
# their analysis: a command is approved only when it is written plainly and the
# analysis approves it too. Everything else goes to the normal permission flow.
#
# The other guard suites test the analysis alone (see
# tests/lib/guard-analysis-copy.sh); this one runs the guards as shipped.
set -u
unset CDPATH
TESTS=$(cd "$(dirname "$0")" && pwd) || exit 1
WCG_HOOK=$(dirname "$TESTS")/scripts/worker-command-guard.sh
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$TESTS/lib/worker-command-guard-harness.sh"
WORKER=$HOOK
TOWER=$REPO_ROOT/scripts/tower-command-guard.sh

# both <allow|defer> <label> <command>; worker_only and tower_only judge one.
worker_only() {
  HOOK=$WORKER
  "assert_$1" "worker: $2" "$3"
}
tower_only() {
  HOOK=$TOWER
  "assert_$1" "tower: $2" "$3"
}
both() {
  worker_only "$@"
  tower_only "$@"
}
tower_ask() {
  HOOK=$TOWER
  run_hook "$2"
  if [ "$CODE" -eq 0 ] && [[ $OUT == *'"permissionDecision"'*'"ask"'* ]]; then
    pass "tower: $1"
  else
    fail "tower: $1 — expected ASK"
  fi
}

echo "### plain commands pass"
both allow "one command" "git status"
both allow "a command with options" "git log --oneline -5"
both allow "a range of commits" "git log main..HEAD"
both allow "single-quoted text" "grep -n 'a b' README"
both allow "double-quoted text" "grep -n \"a b\" README"
both allow "a quoted option value" "git log --format='%h %s'"
both allow "quotes and a colon inside single quotes" "grep -n 'name:\"x\"' README"
both allow "a quoted object" "echo a '{\"a\":\"b\"}'"
both allow "quotes and a colon in an option value" "git log --format='%h:\"%s\"'"
both allow "a plus and an equals sign inside quotes" "grep -n 'a += b: c' README"
both allow "an address before quoted text" "echo a:b '+=: a'"
both allow "a backslash inside single quotes" "grep 'a\\|b' README"
both allow "a chain" "git status; git log -1 && git diff || true"
both allow "a pipe" "git log | head -5"
both allow "output sent to /dev/null" "git status >/dev/null 2>&1"
both allow "errors sent to the output" "git status 2>&1 | head -5"
both allow "a script of the checkout" "scripts/ok.sh a"
both allow "a script run by bash" "bash scripts/ok.sh a"

echo "### anything else goes to the prompt"
tower_only defer "command output" "echo \$(git status)"
both defer "command output in backticks" "echo \`git status\`"
tower_only defer "an assignment" "X=a; git status"
both defer "an appending assignment" "X+=a; git status"
both defer "a group" "{ git status; }"
both defer "a subshell" "(git status)"
both defer "a comment" "git status # a"
both defer "an unclosed quote" "echo 'a"

echo "### two more shapes for the worker"
worker_only allow "a file pattern" "grep -n a *.md"
worker_only allow "a file pattern in an option" "grep -rn a --include=*.md sub"
worker_only allow "a file pattern under a dotted folder" "ls .config/*.md"
worker_only allow "a file pattern on a dotted name" "ls .con*"
worker_only allow "a backslash inside double quotes" "grep \"a\\|b\" README"
worker_only defer "a file pattern as the command" "*.sh a"

echo "### a string fish runs is held to the same shapes"
worker_only allow "a plain string" "fish -c \"git status\""
worker_only defer "a string holding a loop" "fish -c 'for f in a; git status; end'"
worker_only defer "a string holding an assignment" "fish -c 'X=a git status'"

echo "### a plain shape is not enough"
both defer "a command the analysis does not know" "foo a"
both defer "a removal" "rm -rf sub"
both defer "a write to a file" "git status >a"
both defer "a push" "git push origin a"

echo "### the tower still asks about the force-push helper"
tower_ask "in a plain line" "bash scripts/tower-force-push.sh confirm --branch b --to abc"
tower_ask "after a command" "git status && scripts/tower-force-push.sh confirm --branch b --to abc"
tower_ask "in a loop" "for f in a; do scripts/tower-force-push.sh confirm --branch b --to abc; done"

finish_suite command-guards-plain
