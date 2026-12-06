#!/bin/bash
# Tests for scripts/ready-guard.sh — the deterministic, DENY-EMITTING
# PreToolUse hook that refuses a draft->ready pull-request transition unless the
# PR is provably current with its base branch and mergeable
# (merge-currency-guard Task 2; REQ-C1.1, REQ-C1.2, REQ-C1.3, REQ-C1.5,
# REQ-C1.6, REQ-C1.7, REQ-C1.8, REQ-C1.9, REQ-C1.10, REQ-D1.4, REQ-K1.1,
# REQ-K1.3; D-2, D-3, D-5, D-8).
#
# WHY THIS SUITE IS SHAPED DIFFERENTLY FROM THE SIBLING GUARD SUITES. The
# worker/tower guard suites hunt exactly one failure direction, the false ALLOW,
# because those guards are allow-only. This guard emits deny, so BOTH directions
# are failures and both are asserted with equal weight:
#   * a MISSED DENY (assert_deny) defeats the guard;
#   * a SPURIOUS DENY (assert_defer) blocks legitimate work.
# Every fixture below states which direction it pins.
#
# Contract under test:
#   DENY  <=> exit 0 AND stdout carries "permissionDecision": "deny" with a
#             non-empty permissionDecisionReason.
#   DEFER <=> exit 0 AND stdout is empty/whitespace.
#   The hook NEVER exits non-zero and NEVER emits allow or ask.
#
# The GitHub surface is stubbed, and the stub RECORDS ITS ARGV: several
# assertions pin the exact argv rather than only the answer, so a stub that
# would answer the same for a wrong subcommand, a wrong PR number, or a wrong
# repo cannot make a fixture pass vacuously.
#
# tests/test-merge-currency-matrix.sh owns the mechanically-enforced
# expected-cell manifest (REQ-D1.1) and the worker-settings deny-over-allow
# outcome test (REQ-D1.2); this suite covers Task 2's `Done when:` matrix
# branch by branch. Both source tests/lib/ready-guard-harness.sh.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
HOOK="$REPO_ROOT/scripts/ready-guard.sh"
HOOKS_JSON="$REPO_ROOT/hooks/hooks.json"

# shellcheck source=tests/lib/ready-guard-harness.sh
. "$REPO_ROOT/tests/lib/ready-guard-harness.sh"

# A second cwd for the P1 wrong-repo fixtures: CONF answers already-ready (so
# the guard defers), STALE answers behind (so it denies). The gh stub picks its
# answer from the view.json in the directory it is invoked in, so a fixture can
# assert WHICH repo the guard queried, not just the verdict.
mkdir -p "$SANDBOX/conf" "$SANDBOX/stale"

echo "### REQ-C1.1 — the predicate: behind_by == 0 AND mergeable == MERGEABLE"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "conforming flip (behind_by 0 + MERGEABLE + draft) defers"
assert_no_sentinels "conforming flip touches no git/curl/claude"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "behind_by 7 on a mergeStateStatus-CLEAN base denies (the false-allow case)"
assert_reason_matches "behind denial names the staleness" '7 commit'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "behind_by 1 denies (the boundary: one commit behind is not current)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFLICTING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "mergeable CONFLICTING denies"
assert_reason_matches "CONFLICTING denial names the conflict" 'conflict'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"cccccccccccccccccccccccccccccccccccccccc","isDraft":true,"mergeable":"BLOCKED","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "an unrecognized mergeable value denies (fail closed on an enum the guard does not know)" 'could not be confirmed'

echo "### REQ-C1.1 / REQ-C1.3 — UNKNOWN is re-queried once, then denies wait-and-retry"

reset_stub_env
STUB_VIEW_JSON=$VIEW_UNKNOWN STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "mergeable UNKNOWN denies after the bounded re-query"
assert_reason_matches "UNKNOWN denial names wait-and-retry" 'wait'
assert_reason_matches "UNKNOWN denial rules a fetch out explicitly (it cannot advance a server-side computation)" 'do not fetch'
assert_reason_lacks "UNKNOWN denial prescribes no fetch command as the remedy" 'run .*fetch|git fetch'
if [ "$(pr_view_calls)" = 2 ]; then
  pass "UNKNOWN re-queries \`gh pr view\` exactly once more before denying"
else
  fail "UNKNOWN should issue exactly 2 pr-view calls, saw $(pr_view_calls)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_UNKNOWN STUB_VIEW_JSON2=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "UNKNOWN that resolves to MERGEABLE on the re-query defers (no spurious deny)"

echo "### REQ-C1.3 — fail closed on any doubt"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_VIEW_RC=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a failing \`gh pr view\` denies"
assert_reason_matches "the failing-query denial names the query, not a downstream symptom" 'query for this pull request failed'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_VIEW_RC=124
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a timed-out \`gh pr view\` denies"
assert_reason_matches "the timeout denial reads as a stall, not a malformed answer" 'did not finish'

reset_stub_env
STUB_VIEW_JSON='' STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "an empty \`gh pr view\` answer denies"
assert_reason_matches "the empty-answer denial names the empty answer" 'returned nothing'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main"' STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a malformed \`gh pr view\` answer denies"
assert_reason_matches "the malformed-answer denial names the unreadable draft state" 'draft state is missing or malformed'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_RC=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a failing compare call denies"
assert_reason_matches "the compare-failure denial names the compare endpoint" 'compare endpoint could not be reached'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_RC=124
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a timed-out compare call denies"
assert_reason_matches "the compare-timeout denial reads as a stall" 'compare query did not finish'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT='not-a-number'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "an unreadable behind_by denies"
assert_reason_matches "the unreadable-behind_by denial names the unreadable count" 'no readable'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING
run_hook "$(bash_payload 'gh pr ready 42')" gh
assert_deny_because "a missing gh binary denies" 'gh CLI is not on PATH'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING
run_hook "$(bash_payload 'gh pr ready 42')" jq
assert_deny "a missing \`jq\` binary denies a payload that still evidences a flip"

reset_stub_env
run_hook "$(bash_payload 'ls -la')" jq
assert_defer "a missing \`jq\` binary defers a payload with no ready-flip evidence (no session brick)"

# Neither timeout nor gtimeout (stock macOS): the guard bounds its queries
# with the bundled runner, so a conforming flip still defers and a stall is
# still a stall.
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')" timeout gtimeout
assert_defer "with no timeout/gtimeout binary, a conforming flip still defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0 STUB_VIEW_SLEEP=5 RG_GH_TIMEOUT=1
run_hook "$(bash_payload 'gh pr ready 42')" timeout gtimeout
assert_deny_because "with no timeout/gtimeout binary, a stalled query is cut off and denies" 'did not finish'

# And with the runner gone too, nothing can bound the call: deny, never an
# unbounded call.
rg_bare="$SANDBOX/bare-scripts"
cp -R "$REPO_ROOT/scripts" "$rg_bare"
rm -f "$rg_bare/bounded-run.sh"
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING
HOOK="$rg_bare/ready-guard.sh" run_hook "$(bash_payload 'gh pr ready 42')" timeout gtimeout
assert_deny "no timeout/gtimeout binary and no bundled runner denies rather than making an unbounded call"
assert_reason_matches "the unbounded-call denial names the missing runner" 'bounded-run.sh is missing'

reset_stub_env
run_hook ''
assert_deny "an empty PreToolUse payload denies"

reset_stub_env
run_hook 'gh pr ready 42 {not json'
assert_deny "an unparseable payload that evidences a flip denies"

reset_stub_env
run_hook '{not json at all'
assert_defer "an unparseable payload with no flip evidence defers"

reset_stub_env
run_hook "$(jq -n '{tool_name:"Bash", tool_input:{command:{"verb":"ls -la"}}, cwd:"/tmp"}')"
assert_defer "a non-string Bash command with no flip evidence in its text defers"

reset_stub_env
run_hook "$(jq -n '{tool_name:"Bash", tool_input:{command:["gh","pr","ready","5"]}, cwd:"/tmp"}')"
assert_deny "a malformed Bash command whose raw text evidences a flip denies"

echo "### REQ-C1.3 — an answer the guard cannot trust field-by-field"

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"not-a-hex-oid","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a head commit id that is not plain hex denies" 'hex object id'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"../../etc","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a base branch name the guard will not put in a compare URL denies" 'compare query'

reset_stub_env
STUB_VIEW_JSON='{"isDraft":true,"mergeable":"MERGEABLE"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "an answer missing the fields the predicate needs denies" 'incomplete answer'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a PR URL with no /pull/ segment denies" 'URL GitHub returned could not be read'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/not-a-number"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a PR URL not ending in a number denies" 'does not end in a pull-request number'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/ac me/widgets/pull/42"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a PR URL with an unreadable owner denies" 'no readable repository owner'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/wid gets/pull/42"}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a PR URL with an unreadable repository denies" 'no readable repository'

echo "### REQ-C1.8 — --undo, already-ready no-ops, and non-transitions are never blocked"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready --undo')"
assert_defer "\`gh pr ready --undo\` defers"
if [ "$(gh_calls)" = 0 ]; then
  pass "\`--undo\` issues no network call at all"
else
  fail "\`--undo\` should issue no network call, saw $(gh_calls)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready 42 --undo')"
assert_defer "\`gh pr ready 42 --undo\` defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_ALREADY_READY STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "Bash surface: an already-ready PR defers even when stale and conflicting"

reset_stub_env
STUB_VIEW_JSON=$VIEW_ALREADY_READY STUB_COMPARE_OUT=9
run_hook "$(mcp_payload acme widgets 42 false)"
assert_defer "MCP surface: an already-ready PR defers (symmetric with the Bash gate)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(mcp_payload acme widgets 42)"
assert_defer "MCP \`update_pull_request\` with no draft field defers (non-transition)"
if [ "$(gh_calls)" = 0 ]; then
  pass "a non-transitioning MCP call issues no network call"
else
  fail "a non-transitioning MCP call should issue no network call, saw $(gh_calls)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(mcp_payload acme widgets 42 true)"
assert_defer "MCP \`draft: true\` (re-drafting) defers"

echo "### REQ-C1.6 / REQ-A1.3 — both surfaces, flipper-agnostic"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=3
run_hook "$(mcp_payload acme widgets 42 false)"
assert_deny "MCP draft->ready on a stale PR denies"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(mcp_payload acme widgets 42 false)"
assert_defer "MCP draft->ready on a conforming PR defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=3
run_hook "$(bash_payload 'gh pr ready 42 --repo acme/widgets')"
assert_deny "gauntlet-shaped \`gh pr ready <n> --repo <owner>/<repo>\` on a stale PR denies"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=3
run_hook "$(bash_payload 'gh pr ready')"
assert_deny "a bare \`gh pr ready\` (current branch's PR) on a stale PR denies"

reset_stub_env
run_hook "$(jq -n '{tool_name:"Read", tool_input:{file_path:"/tmp/x"}}')"
assert_defer "a non-Bash, non-MCP tool defers"

echo "### REQ-C1.10 — the leading \`cd <path> &&\` worktree form"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=4
run_hook "$(bash_payload "cd $WORK/sub && gh pr ready 42")"
assert_deny "\`cd <path> && gh pr ready <n>\` on a stale PR is gated, not slipped"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload "cd $WORK/sub && gh pr ready 42")"
assert_defer "\`cd <path> && gh pr ready <n>\` on a conforming PR defers (no spurious deny on the common worker form)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload "echo hi && cd $WORK/sub && gh pr ready")"
assert_deny "a multi-step command whose bare flip could target any repo denies (ambiguous)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'echo hi && gh pr ready 42 --repo acme/widgets')"
assert_defer "a multi-step command whose flip names both repo and number is unambiguous and defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload 'gh pr ready 42 >/dev/null')"
assert_deny "a redirect does not slip the gate"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload '2>/dev/null gh pr ready 42')"
assert_deny_because "a leading fd-redirect prefix (2>/dev/null) does not slip the gate" 'commit\(s\) behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload '>/dev/null 2>&1 gh pr ready 42')"
assert_deny_because "a stacked prefix redirect does not slip the gate" 'commit\(s\) behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload "cd $WORK && 2>/dev/null gh pr ready 42")"
assert_deny_because "an fd-redirect prefix behind a cd does not slip the gate" 'commit\(s\) behind'

# A QUOTED all-digit word is a real argument in bash, not an fd designator.
# Reason alone cannot pin this (dropping "42" leaves a bare flip that also
# denies as behind), so the ARGV is what proves the selector survived.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload 'gh pr ready "42" >/dev/null')"
assert_deny_because "a quoted all-digit selector stays an argument" 'commit\(s\) behind'
if grep -q $'\tpr\tview\t42\t' "$STATE/argv.log"; then
  pass "the quoted selector still reached gh as the PR number, not dropped as an fd designator"
else
  fail "the quoted selector was dropped: argv was $(cat "$STATE/argv.log")"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload '2>/dev/null ls -la')"
assert_defer "an fd-redirect prefix on an unrelated command still defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
run_hook "$(bash_payload 'gh pr ready --repo --undo')"
assert_deny "--undo consumed as a --repo VALUE is not mistaken for a re-draft"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=2
# shellcheck disable=SC2016  # literal, unexpanded by design: that is the assertion
run_hook "$(bash_payload 'echo "$(gh pr ready 42)"')"
assert_deny "a command-substitution form the tokenizer will not analyze denies (fail closed)"

echo "### REQ-C1.9 — selector resolution, grammar validation, and injection safety"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo acme/widgets')"
if grep -q $'\tpr\tview\t42\t--repo\tacme/widgets\t--json\t' "$STATE/argv.log"; then
  pass "the explicit selector reaches \`gh\` as exact, separate argv (query shape pinned)"
else
  fail "expected argv 'pr view 42 --repo acme/widgets --json ...', got: $(cat "$STATE/argv.log")"
fi
if grep -q 'mergeStateStatus' "$STATE/argv.log"; then
  fail "the guard requested mergeStateStatus — currency must not be keyed on it (D-3)"
else
  pass "the guard never requests mergeStateStatus (D-3 regression pin)"
fi
if grep -q $'\tapi\trepos/acme/widgets/compare/main\.\.\.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$STATE/argv.log"; then
  pass "the compare call targets <base>...<headRefOid> on the resolved repo (query shape pinned)"
else
  fail "compare argv not as expected, got: $(cat "$STATE/argv.log")"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
# shellcheck disable=SC2016  # literal, unexpanded by design: that is the assertion
run_hook "$(bash_payload 'gh pr ready $(touch '"$STATE"'/sentinel-subst)')"
assert_deny "a command-substitution selector denies"
if [ -e "$STATE/sentinel-subst" ]; then
  fail "the hostile selector EXECUTED — REQ-C1.5 violation"
else
  pass "the hostile selector was never executed (inert data)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload "gh pr ready '1 --repo attacker/clean'")"
assert_deny "a quoted option-bearing selector fails grammar validation and denies"
if [ "$(gh_calls)" = 0 ]; then
  pass "grammar validation rejects the selector BEFORE any \`gh\` call runs"
else
  fail "the guard queried gh with an invalid selector (saw $(gh_calls) calls)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready my-branch')"
assert_deny "a non-numeric positional selector denies (grammar: a PR is digits)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 43')"
# Reason-pinned: the P9 URL cross-check would also deny this fixture (the stub
# answers about PR 42 while the second positional makes the selector 43), so a
# bare deny let the multiple-target refusal be deleted with the suite green.
assert_deny_because "two positional targets deny (ambiguous)" 'more than one target'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --hostname evil.example')"
assert_deny_because "an unrecognized option denies (it could redirect the flip)" 'does not recognize'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 && gh pr ready 43')"
assert_deny "two ready-flips in one command deny (unattributable)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo acme/not-widgets')"
assert_deny "a PR that resolves to a different repo than the call named denies"

# The form mission control's policy guard admits for a flip in another listed
# repository is the one this guard also admits; the spellings that guard
# refuses are refused here too.
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo acme/widgets')"
assert_defer "a conforming PR flipped with a plain --repo owner/repo defers"
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready https://github.com/acme/widgets/pull/42')"
assert_deny "a PR URL as the selector denies"
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'cd ../x && gh pr ready 42')"
assert_deny "a flip after a directory change the guard cannot resolve, with no --repo, denies"
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'cd ../x && gh pr ready 42 --repo acme/widgets')"
assert_defer "the same flip naming both the repo and the PR is self-describing and defers"

reset_stub_env
run_hook "$(jq -n '{tool_name:"mcp__github__update_pull_request", tool_input:{owner:"acme", repo:"wid gets", pullNumber:42, draft:false}}')"
assert_deny_because "an MCP repo outside GitHub charset denies" 'no valid repository'

reset_stub_env
run_hook "$(mcp_payload acme widgets '"42"' false)"
assert_deny_because "an MCP pullNumber that is a string, not a number, denies" 'no valid pull-request number'

reset_stub_env
run_hook "$(mcp_payload acme widgets 42.5 false)"
assert_deny_because "a non-integral MCP pullNumber denies" 'no valid pull-request number'

reset_stub_env
run_hook "$(mcp_payload 'acme/../evil' widgets 42 false)"
assert_deny_because "an MCP owner outside GitHub charset denies" 'no valid repository owner'

reset_stub_env
run_hook "$(jq -n '{tool_name:"mcp__github__update_pull_request", tool_input:"not-an-object"}')"
assert_deny_because "a malformed MCP payload denies (jurisdiction is the tool name)" 'payload is malformed'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(mcp_payload acme widgets 42 false)"
if grep -q $'\tpr\tview\t42\t--repo\tacme/widgets\t' "$STATE/argv.log"; then
  pass "the MCP selector is queried against exactly that owner/repo/number"
else
  fail "MCP argv not as expected, got: $(cat "$STATE/argv.log")"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo')"
assert_deny_because "--repo with no value denies" 'with no value'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo not-an-owner-repo')"
assert_deny_because "a --repo value that is not <owner>/<repo> denies" 'not a valid'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 --repo acme/widgets && gh pr ready 43 --repo acme/widgets')"
assert_deny_because "two fully-qualified ready-flips in one command deny (unattributable)" 'more than one'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready' '/no/such/directory')"
assert_deny_because "a bare flip whose working directory does not exist denies" 'no usable working directory'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(jq -n --arg w "$WORK" '{tool_name:"Bash", tool_input:{command:"gh pr ready 42"}, cwd:{"path":$w}}')"
assert_deny_because "a Bash payload with a malformed cwd denies" 'malformed cwd'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
LONG_PAD="$(printf 'x%.0s' $(seq 1 9000))"
run_hook "$(bash_payload "gh pr ready 42 # $LONG_PAD")"
assert_deny_because "a command too long to analyze that names a ready-flip denies" 'too long to analyze'

echo "### REQ-C1.5 — the server's answer is inert data too"

reset_stub_env
# shellcheck disable=SC2016  # literal, unexpanded by design: that is the assertion
STUB_VIEW_JSON='{"baseRefName":"$(touch '"$STATE"'/sentinel-base)","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a metacharacter-laden base branch name in the server's answer denies"
if [ -e "$STATE/sentinel-base" ]; then
  fail "a server-supplied field EXECUTED — REQ-C1.5 violation"
else
  pass "the server-supplied field was compared as inert data, never executed"
fi

echo "### REQ-K1.3 — echo safety on emitted untrusted content"

reset_stub_env
STUB_VIEW_JSON=$(jq -nc '{baseRefName:("re" + ([27] | implode) + "[31mlease"), headRefOid:"ffffffffffffffffffffffffffffffffffffffff", isDraft:true, mergeable:"CONFLICTING", url:"https://github.com/acme/widgets/pull/42"}')
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "a branch name carrying a terminal escape still denies"
if printf '%s' "$(reason)" | LC_ALL=C grep -q '[[:cntrl:]]'; then
  fail "the denial reason emitted a control byte (REQ-K1.3 violation)"
else
  pass "the denial reason is stripped of non-printable bytes"
fi
if printf '%s' "$(reason)" | grep -q '31mlease'; then
  pass "the sanitized branch text is still shown (stripped, not dropped)"
else
  fail "the branch name vanished from the reason entirely: $(reason)"
fi

echo "### REQ-C1.2 / REQ-D1.4 — deny-emitting, deterministic, no LLM or API in the decision path"

if grep -Eqi 'anthropic|openai|api\.claude|claude -p|\bcurl\b|\bwget\b|https?://[a-z]' "$HOOK"; then
  fail "the guard's source contains a model/API/network invocation (REQ-D1.4)"
else
  pass "the guard's source contains no model/API/network invocation (grep-level)"
fi

if grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"(allow|ask)"|permissionDecision:"(allow|ask)"' "$HOOK"; then
  fail "the guard's source can emit allow/ask — it must only deny or defer"
else
  pass "the guard's source can only emit deny (never allow/ask)"
fi

# D-5: the guard reads no local git state. Comment lines and `emit_deny`
# argument strings are excluded because both are TEXT — a remedy sentence shown
# to the operator, never executed. What proves that distinction is real is the
# behavioral fixture below, whose `git` stub drops a sentinel the assertions
# require to be absent; this grep is the cheap structural companion to it.
if grep -vE '^[[:space:]]*#' "$HOOK" \
  | grep -v 'emit_deny' \
  | grep -Eq '(^|[;&|(]|&&|\|\|)[[:space:]]*git[[:space:]]+[a-z]'; then
  fail "the guard invokes a local git command (D-5 violation)"
else
  pass "the guard invokes no local git command (D-5)"
fi

# Behavioral counterpart to the greps, with a POSITIVE CONTROL so it cannot
# pass vacuously: the same fixture asserts the stubbed `gh` WAS reached, so the
# "no git/curl/claude" assertion is made about a decision path that actually ran
# (the test-tower-command-guard.sh no-LLM-stub-reachability precedent).
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=5
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny "behavioral no-LLM fixture reaches a decision"
assert_no_sentinels "behavioral: no git/curl/wget/claude in the decision path"
if [ "$(gh_calls)" -ge 2 ]; then
  pass "positive control: the stubbed \`gh\` call site was actually traversed"
else
  fail "positive control failed: the guard made $(gh_calls) gh calls, so the no-LLM assertion would be vacuous"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=5
run_hook "$(bash_payload 'gh pr ready 42')"
FIRST=$OUT
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=5
run_hook "$(bash_payload 'gh pr ready 42')"
if [ "$FIRST" = "$OUT" ]; then
  pass "repeated runs on identical input are byte-identical (deterministic)"
else
  fail "the guard is non-deterministic: '$FIRST' vs '$OUT'"
fi

echo "### REQ-C1.3 — a non-matching Bash command costs nothing"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'ls -la /tmp')"
assert_defer "an unrelated Bash command defers"
if [ "$(gh_calls)" = 0 ]; then
  pass "an unrelated Bash command issues no network call (zero cost fast path)"
else
  fail "an unrelated Bash command issued $(gh_calls) network call(s)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'echo "gh pr ready 5"')"
assert_defer "a quoted mention of the command inside another verb defers (no spurious deny)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'grep -rn "gh pr ready" scripts/')"
assert_defer "grepping for the command text defers (no spurious deny)"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
# shellcheck disable=SC2016  # literal, unexpanded by design: that is the assertion
run_hook "$(bash_payload 'echo "$(date)" && ls')"
assert_defer "a command-substitution command with no flip evidence defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
# shellcheck disable=SC2016  # literal, unexpanded by design: that is the assertion
run_hook "$(bash_payload 'echo `date`')"
assert_defer "a backtick command with no flip evidence defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload '{ echo hi; }')"
assert_defer "a brace-grouped command with no flip evidence defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload "echo $LONG_PAD")"
assert_defer "an over-long command with no flip evidence defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(jq -n '{tool_name:"Bash", tool_input:{command:"ls -la"}, cwd:{"path":"/tmp"}}')"
assert_defer "a malformed cwd with no flip evidence defers"

echo "### Panel-pass regressions — bash-word-splitting divergences are bypasses"
# Root cause shared by these: the guard re-implements bash word splitting, so
# every divergence from bash's real behaviour is a BYPASS, not a cosmetic bug.
# Each fixture below is reason- or argv-pinned, never a bare deny, so the
# specific branch cannot be deleted with the suite still green.

# P3 — backslash-newline is a line continuation: bash joins `rea\<nl>dy` into
# the single word `ready` before word splitting.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload "$(printf 'gh pr rea\\\ndy 42')")"
assert_deny_because "a backslash-newline continuation inside the verb does not slip the gate" 'commit\(s\) behind'
if grep -q $'\tpr\tview\t42\t' "$STATE/argv.log"; then
  pass "the continuation rejoined into ready and PR 42 was queried"
else
  fail "continuation not rejoined: argv was $(cat "$STATE/argv.log")"
fi

# P4 — simple-command prefixes and pre-subcommand global flags.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'X=1 gh pr ready 42')"
assert_deny_because "an assignment prefix (X=1 gh pr ready) does not slip the gate" 'commit\(s\) behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'command gh pr ready 42')"
assert_deny_because "a command prefix does not slip the gate" 'commit\(s\) behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'exec gh pr ready 42')"
assert_deny_because "an exec prefix does not slip the gate" 'commit\(s\) behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'gh -R acme/widgets pr ready 42')"
assert_deny_because "a global -R before the subcommand does not slip the gate" 'commit\(s\) behind'
if grep -q $'\tpr\tview\t42\t--repo\tacme/widgets\t' "$STATE/argv.log"; then
  pass "the pre-subcommand --repo was carried into the query argv"
else
  fail "pre-subcommand --repo lost: argv was $(cat "$STATE/argv.log")"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'gh --repo=acme/widgets pr ready 42')"
assert_deny_because "a global --repo= before the subcommand does not slip the gate" 'commit\(s\) behind'

# A word that merely LOOKS like an assignment must stay an argument.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'grep a=b file')"
assert_defer "an assignment-shaped argument to another verb still defers"

# P1 — a cd prefix may only move the query cwd for operators that run it in the
# CURRENT shell. The two directories are distinguished by their `gh pr view`
# answer, not by behind_by: the compare call is repo-absolute and correctly runs
# without a cwd, so it cannot carry the signal.
#   conf/  -> isDraft false (already ready)  => DEFER if queried
#   stale/ -> isDraft true + behind          => DENY  if queried
# Each fixture also asserts the queried cwd directly, so a future change that
# gets the right verdict for the wrong reason still fails.
printf '%s' "$VIEW_ALREADY_READY" >"$SANDBOX/conf/view.json"
printf '%s' "$VIEW_BEHIND" >"$SANDBOX/stale/view.json"

reset_stub_env
STUB_COMPARE_OUT=6
run_hook "$(bash_payload "cd $SANDBOX/conf && gh pr ready" "$SANDBOX/stale")"
assert_defer "cd A && gh pr ready resolves to A (the cd really moves the cwd)"
assert_queried_in "cd A && gh pr ready queried A" "$SANDBOX/conf"

reset_stub_env
STUB_COMPARE_OUT=6
run_hook "$(bash_payload "cd $SANDBOX/conf ; gh pr ready" "$SANDBOX/stale")"
assert_defer "cd A ; gh pr ready resolves to A"
assert_queried_in "cd A ; gh pr ready queried A" "$SANDBOX/conf"

reset_stub_env
STUB_COMPARE_OUT=6
run_hook "$(bash_payload "cd $SANDBOX/conf | gh pr ready" "$SANDBOX/stale")"
assert_deny_because "cd A | gh pr ready does not inherit A (the cd ran in a subshell)" 'commit\(s\) behind'
assert_queried_in "cd A | gh pr ready queried the payload cwd, not A" "$SANDBOX/stale"

reset_stub_env
STUB_COMPARE_OUT=6
run_hook "$(bash_payload "cd $SANDBOX/conf & gh pr ready" "$SANDBOX/stale")"
assert_deny_because "cd A & gh pr ready does not inherit A (the cd ran in a subshell)" 'commit\(s\) behind'
assert_queried_in "cd A & gh pr ready queried the payload cwd, not A" "$SANDBOX/stale"

reset_stub_env
STUB_COMPARE_OUT=6
run_hook "$(bash_payload "cd $SANDBOX/conf || gh pr ready" "$SANDBOX/stale")"
assert_deny_because "cd A || gh pr ready does not inherit A (gh runs only if the cd failed)" 'commit\(s\) behind'
assert_queried_in "cd A || gh pr ready queried the payload cwd, not A" "$SANDBOX/stale"

# P12 — a quoted redirect target must not make a conforming flip unanalyzable.
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42 >"ready output.log"')"
assert_defer "a quoted redirect target does not falsely deny a conforming flip"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload "gh pr ready 42 >'single quoted.log'")"
assert_defer "a single-quoted redirect target does not falsely deny a conforming flip"

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'gh pr ready 42 >"ready output.log"')"
assert_deny_because "a quoted redirect target still does not slip a stale flip" 'commit\(s\) behind'

# P11 — --help and -h mutate nothing.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready --help')"
assert_defer "gh pr ready --help defers (it prints usage, it does not flip)"
if [ "$(gh_calls)" = 0 ]; then
  pass "--help issues no network call"
else
  fail "--help issued $(gh_calls) network call(s)"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready -h')"
assert_defer "gh pr ready -h defers"

# P6 — a jq that is ON PATH but broken must still produce a decision.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=6
rm -f "$BIN/jq"
printf '#!/bin/sh\nexit 1\n' >"$BIN/jq"
chmod +x "$BIN/jq"
OUT="$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr ready 42"},"cwd":"/tmp"}' \
  | env -i PATH="$BIN" HOME="$SANDBOX" /bin/bash "$HOOK" bash 2>/dev/null)"
CODE=$?
assert_deny "a present-but-broken jq still emits a decision (never a silent fail-open)"
assert_reason_matches "the broken-jq denial names the jq failure" 'did not run'
rm -f "$BIN/jq"
ln -sf "$(command -v jq)" "$BIN/jq"

# P5 — head -c exits 0 when it TRUNCATES, so an over-cap payload must deny.
reset_stub_env
OUT="$({
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"/tmp","pad":"'
  /bin/bash -c 'printf "%0.sx" $(seq 1 2000050)'
  printf '%s' '"}'
} | env -i PATH="$BIN" HOME="$SANDBOX" /bin/bash "$HOOK" bash 2>/dev/null)"
CODE=$?
assert_deny "a payload larger than the read cap denies (truncation is detected)"
assert_reason_matches "the over-cap denial names the size" 'larger than'

# P7 — MCP jurisdiction is the MATCHER, which only the wiring knows.
reset_stub_env
RG_SURFACE=mcp run_hook "$(jq -n '{tool_input:{owner:"acme",repo:"widgets",pullNumber:42,draft:false}}')"
assert_deny_because "a tool_name-less payload on the MCP matcher denies" 'could not be parsed'

reset_stub_env
RG_SURFACE=bash run_hook "$(jq -n '{tool_input:{owner:"acme",repo:"widgets",pullNumber:42,draft:false}}')"
assert_defer "the same payload on the Bash matcher defers (no flip evidence in its text)"

# P8 — isDraft must be a JSON boolean, not any scalar that renders as "false".
reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","isDraft":"false","mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "isDraft as the STRING false denies (only a real boolean defers)" 'draft state is missing or malformed'

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","isDraft":1,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=6
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "isDraft as a NUMBER denies" 'draft state is missing or malformed'

# P9 — the answer must be about the PR the call named.
reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/43"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a conforming answer about a DIFFERENT PR number denies" 'not the one this call named'

# P13 — + and @ are valid in git ref names and unambiguous in a URL path.
reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"release+hotfix","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "a conforming PR on a base branch containing + is not falsely denied"

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"team@release","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "a conforming PR on a base branch containing @ is not falsely denied"

reset_stub_env
STUB_VIEW_JSON='{"baseRefName":"release/2.0","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","isDraft":true,"mergeable":"MERGEABLE","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "a conforming PR on a slashed base branch is not falsely denied"
if grep -q $'compare/release/2\.0\.\.\.' "$STATE/argv.log"; then
  pass "the slashed base ref reaches the compare path as-is (GitHub accepts it)"
else
  fail "slashed base ref not in the compare argv: $(cat "$STATE/argv.log")"
fi

echo "### ready_guard_behind_base — the behind-base refusal is an adopter-layer knob"

# The knob is read from the core and adopter layers only, both outside every
# worktree, so a session cannot relax its own guard; the repo-side layers would
# need local git to locate (D-5). The fixtures assert no `git` ran.
KNOB_ADOPTER="$SANDBOX/adopter-overlay"
mkdir -p "$KNOB_ADOPTER"
knob_adopter() {
  printf 'ready_guard_behind_base: %s\n' "$1" >"$KNOB_ADOPTER/planwright.yml"
  RG_ADOPTER_OVERLAY=$KNOB_ADOPTER
}

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "conflict-only: a conflict-free PR 7 commits behind its base defers"
assert_no_sentinels "conflict-only: reading the knob runs no git/curl/claude"
if grep -q $'\tapi\trepos/acme/widgets/compare/' "$STATE/argv.log"; then
  pass "conflict-only still runs the compare call (its failure modes stay fail-closed)"
else
  fail "conflict-only skipped the compare call: $(cat "$STATE/argv.log")"
fi

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
RG_SURFACE=mcp run_hook "$(mcp_payload acme widgets 42 false)"
assert_defer "conflict-only: the MCP surface defers a conflict-free behind PR too"
assert_no_sentinels "conflict-only: the MCP surface defers a conflict-free behind PR too: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "conflict-only: a current, mergeable PR still defers"
assert_no_sentinels "conflict-only: a current, mergeable PR still defers: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_CONFLICTING STUB_COMPARE_OUT=3
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "conflict-only: a conflicting PR still denies" 'CONFLICTING'
assert_no_sentinels "conflict-only: a conflicting PR still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_UNKNOWN STUB_COMPARE_OUT=3
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "conflict-only: mergeable UNKNOWN after the re-query still denies" 'still UNKNOWN'
assert_no_sentinels "conflict-only: mergeable UNKNOWN after the re-query still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON='{"baseRefName":"main","headRefOid":"cccccccccccccccccccccccccccccccccccccccc","isDraft":true,"mergeable":"BLOCKED","url":"https://github.com/acme/widgets/pull/42"}'
STUB_COMPARE_OUT=3
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "conflict-only: an unrecognized mergeable value still denies" 'could not be confirmed'
assert_no_sentinels "conflict-only: an unrecognized mergeable value still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_RC=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "conflict-only: a failing compare call still denies" 'compare endpoint could not be reached'
assert_no_sentinels "conflict-only: a failing compare call still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT='not-a-number'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "conflict-only: an unreadable behind_by still denies" 'no readable'
assert_no_sentinels "conflict-only: an unreadable behind_by still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter refuse
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "refuse: a conflict-free PR 7 commits behind denies" '7 commit'
assert_reason_lacks "refuse: the behind denial names the merge remedy, not the knob" 'ready_guard_behind_base|conflict-only'
assert_no_sentinels "refuse: reading the knob runs no git/curl/claude"

reset_stub_env
knob_adopter refuse
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
RG_SURFACE=mcp run_hook "$(mcp_payload acme widgets 42 false)"
assert_deny_because "refuse: the MCP surface denies a conflict-free behind PR" '7 commit'
assert_no_sentinels "refuse: the MCP surface denies a conflict-free behind PR: no git/curl/wget/claude ran"

# checks, the shipped default: being behind is not a condition by itself. A
# behind PR passes when GitHub reports it MERGEABLE and the latest run of
# every check on its head passed; a conflict, an unconfirmed mergeability, or
# a check that failed, is pending or cannot be read still refuses.
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "checks (default): a behind-but-clean PR whose checks passed defers"
assert_no_sentinels "checks (default): a behind-but-clean PR defers: no git/curl/wget/claude ran"
if grep -q $'\tpr\tview\t42\t--json\tbaseRefName,headRefOid,mergeable,statusCheckRollup' "$STATE/argv.log"; then
  pass "checks (default): the head's check rollup is read for the same PR"
else
  fail "checks (default): no check rollup read for PR 42: $(cat "$STATE/argv.log")"
fi

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
RG_SURFACE=mcp run_hook "$(mcp_payload acme widgets 42 false)"
assert_defer "checks (default): the MCP surface defers a behind-but-clean green PR too"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFLICTING STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a behind-and-conflicting PR still denies, green or not" 'CONFLICTING'

reset_stub_env
STUB_VIEW_JSON=$VIEW_UNKNOWN STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): mergeable UNKNOWN after the re-query still denies a behind PR" 'still UNKNOWN'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_RED
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a behind PR whose latest check run failed denies" 'test is FAILURE'
assert_reason_matches "checks (default): the denial still names how far behind" '7 commit\(s\) behind'
assert_reason_lacks "checks (default): the red-check denial does not name the knob" 'ready_guard_behind_base|conflict-only'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_PENDING
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a behind PR with a pending check denies" 'test is PENDING'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON='{"baseRefName":"main","mergeable":"MERGEABLE","headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","statusCheckRollup":[]}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a behind PR with no check at all denies" 'no passed check'

checks_read() { # checks_read <rollup entries JSON>: a check read for the behind head
  printf '{"baseRefName":"main","mergeable":"MERGEABLE","headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","statusCheckRollup":[%s]}' "$1"
}
run_checks() { # run_checks <label> <defer|deny> <entries> [reason]
  reset_stub_env
  STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$(checks_read "$3")
  run_hook "$(bash_payload 'gh pr ready 42')"
  if [ "$2" = defer ]; then assert_defer "$1"; else assert_deny_because "$1" "$4"; fi
}
run_checks "checks (default): only skipped and neutral checks are not a pass" deny \
  '{"name":"a","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:00:00Z"},{"name":"b","workflowName":"ci","status":"COMPLETED","conclusion":"NEUTRAL","startedAt":"2026-11-05T19:00:00Z"}' 'no passed check'
run_checks "checks (default): a skipped macOS job (a draft run) is not a pass" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-suite (shard 1/4)","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:00:00Z"}' 'macos-suite .shard 1/4. is SKIPPED'
# shellcheck disable=SC2016 # the matrix expression is the literal check name
run_checks "checks (default): a stale skipped macOS shard beside green shards of the same job passes" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-suite (shard ${{ matrix.shard }}/${{ strategy.job-total }})","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-suite (shard 1/4)","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:10:00Z"}'
run_checks "checks (default): a macOS skip after a pass of the same job at the head passes" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:30:00Z"}'
run_checks "checks (default): a macOS skip after a failure of the same job at the head denies" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:30:00Z"}' 'macos-smoke is FAILURE'
run_checks "checks (default): a macOS pass after a skip of the same job passes" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:00:00Z"},{"name":"macos-smoke","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:30:00Z"}'
run_checks "checks (default): a skipped non-macOS job still passes" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"docs","workflowName":"ci","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-05T19:00:00Z"}'
run_checks "checks (default): another label's skipped PR-Agent run never replaces the review that succeeded" defer \
  '{"name":"PR-Agent","workflowName":"PR-Agent","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T21:00:00Z"},{"name":"PR-Agent","workflowName":"PR-Agent","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-30T21:30:00Z"}'
run_checks "checks (default): a queued re-run, its start the zero time gh reports, is the latest" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"test","workflowName":"ci","status":"QUEUED","conclusion":"","startedAt":"0001-01-01T00:00:00Z","completedAt":"0001-01-01T00:00:00Z"}' 'test is PENDING'
run_checks "checks (default): the same check name in another workflow is its own context" deny \
  '{"name":"test","workflowName":"lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T18:00:00Z"},{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"}' 'test is FAILURE'
run_checks "checks (default): a status superseded by a newer one of its context passes" defer \
  '{"__typename":"StatusContext","context":"deploy","state":"ERROR","startedAt":"2026-11-05T18:00:00Z"},{"__typename":"StatusContext","context":"deploy","state":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"}'
run_checks "checks (default): a status whose newest entry failed denies" deny \
  '{"__typename":"StatusContext","context":"deploy","state":"SUCCESS","startedAt":"2026-11-05T18:00:00Z"},{"__typename":"StatusContext","context":"deploy","state":"ERROR","startedAt":"2026-11-05T19:00:00Z"}' 'deploy is ERROR'
run_checks "checks (default): the flip's own failing status does not judge it" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"__typename":"StatusContext","context":"planwright/pre-spec-ready-flip","state":"FAILURE","startedAt":"2026-11-05T19:30:00Z"}'
run_checks "checks (default): a check run named like the flip's status still judges it" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},{"name":"planwright/pre-ready-flip","workflowName":"x","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:30:00Z"}' 'pre-ready-flip is FAILURE'
WL_OK='{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"}'
WL_RED='{"name":"window-lock","workflowName":"release-window","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}'
run_checks "checks (default): a red window-lock beside passing checks defers" defer "$WL_OK,$WL_RED"
run_checks "checks (default): a red window-lock beside another red check denies" deny \
  "$WL_RED"',{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}' 'test is FAILURE'
run_checks "checks (default): a red window-lock alone is no passed check" deny "$WL_RED" 'no passed check'
run_checks "checks (default): a window-lock from another workflow still counts" deny \
  "$WL_OK"',{"name":"window-lock","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}' 'window-lock is FAILURE'
run_checks "checks (default): a status context named like the lock still counts" deny \
  "$WL_OK"',{"__typename":"StatusContext","context":"release-window/window-lock","state":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}' 'release-window/window-lock is FAILURE'
run_checks "checks (default): a window-lock naming no workflow still counts" deny \
  "$WL_OK"',{"name":"window-lock","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}' 'window-lock is FAILURE'
WL_ADOPTER="$SANDBOX/adopter-wl"
mkdir -p "$WL_ADOPTER"
printf 'ready_base_state_checks: other-lock\n' >"$WL_ADOPTER/planwright.yml"
reset_stub_env
RG_ADOPTER_OVERLAY=$WL_ADOPTER
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$(checks_read "$WL_OK,$WL_RED")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (configured list): a list without window-lock judges it again" 'window-lock is FAILURE'
run_checks "checks (default): a newer failure listed before the older success it follows denies" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:30:00Z"},{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"}' 'test is FAILURE'
run_checks "checks (default): a newer success listed before the failure it supersedes passes" defer \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:30:00Z"},{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"}'
run_checks "checks (default): an older failure of a check naming no workflow is not superseded by a same-named one" deny \
  '{"name":"scan","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:00:00Z"},{"name":"scan","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:30:00Z"}' 'scan is FAILURE'
run_checks "checks (default): a failure started in the same second as a success of its context denies, listed after it" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:30:00Z"},{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:30:00Z"}' 'test is FAILURE'
run_checks "checks (default): a failure started in the same second as a success of its context denies, listed before it" deny \
  '{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-05T19:30:00Z"},{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:30:00Z"}' 'test is FAILURE'
# ci_check_run <run id> <name> <conclusion> [<started>] [<workflow>] [<status>]:
# one check run of that workflow run, by default a ci one. Run 601 is the
# cancelled run; any other run is its successor, whose jobs start later, as a
# successor's do on GitHub, unless <started> says otherwise.
ci_check_run() {
  local started=${4:-2026-11-26T10:34:15Z}
  [ -n "${4:-}" ] || [ "$1" != 601 ] || started=2026-11-26T10:34:05Z
  printf '{"name":"%s","workflowName":"%s","status":"%s","conclusion":"%s","startedAt":"%s","detailsUrl":"https://github.com/acme/widgets/actions/runs/%s/job/1"}' \
    "$2" "${5:-ci}" "${6:-COMPLETED}" "$3" "$started" "$1"
}
TIE=2026-11-26T10:34:15Z
# shellcheck disable=SC2016 # GitHub's unexpanded matrix names, verbatim
{
  SHARDS='test (shard ${{ matrix.shard }}/${{ strategy.job-total }})'
  MAC_SHARDS='macos-suite (shard ${{ matrix.shard }}/${{ strategy.job-total }})'
}
# The denial reason naming $SHARDS as cancelled.
SHARDS_CANCELLED='job-total[ }]*[)] is CANCELLED'
SUPERSEDED="$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 601 check CANCELLED)"
run_checks "checks (default): a run's cancellations, superseded by a passing run of its workflow at the head, pass" defer \
  "$SUPERSEDED,$(ci_check_run 780 'test (shard 1/2)' SUCCESS),$(ci_check_run 780 check SUCCESS)"
run_checks "checks (default): a cancelled run with no passing successor denies" deny \
  "$SUPERSEDED" "$SHARDS_CANCELLED"
run_checks "checks (default): a successor that has not reported the job yet supersedes nothing" deny \
  "$SUPERSEDED,$(ci_check_run 780 lint SUCCESS),$(ci_check_run 780 'test (shard 1/2)' SUCCESS)" 'check is CANCELLED'
run_checks "checks (default): a successor still running still holds the flip" deny \
  "$SUPERSEDED,$(ci_check_run 780 'test (shard 1/2)' SUCCESS),$(ci_check_run 780 check '' 0001-01-01T00:00:00Z ci IN_PROGRESS)" 'check is PENDING'
run_checks "checks (default): a successor's skip of the job supersedes nothing" deny \
  "$SUPERSEDED,$(ci_check_run 780 'test (shard 1/2)' SKIPPED),$(ci_check_run 780 check SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): a non-macOS job's later skip under the placeholder's own name supersedes it, as the latest run" defer \
  "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 "$SHARDS" SKIPPED),$(ci_check_run 780 check SUCCESS)"
run_checks "checks (default): a macOS job's later skip under the placeholder's own name supersedes nothing" deny \
  "$(ci_check_run 601 "$MAC_SHARDS" CANCELLED),$(ci_check_run 780 "$MAC_SHARDS" SKIPPED),$(ci_check_run 780 check SUCCESS)" 'macos-suite .*job-total[ }]*[)] is CANCELLED'
run_checks "checks (default): a macOS placeholder is superseded by a passing shard like any other" defer \
  "$(ci_check_run 601 "$MAC_SHARDS" CANCELLED),$(ci_check_run 780 'macos-suite (shard 1/4)' SUCCESS)"
run_checks "checks (default): a successor is told by its start, not by a greater run id" defer \
  "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 500 'test (shard 1/2)' SUCCESS)"
run_checks "checks (default): a placeholder with only a completion time is dropped by it" defer \
  '{"name":"'"$SHARDS"'","workflowName":"ci","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"0001-01-01T00:00:00Z","completedAt":"2026-11-26T10:34:05Z","detailsUrl":"https://github.com/acme/widgets/actions/runs/601/job/1"},'"$(ci_check_run 780 'test (shard 1/2)' SUCCESS)"
run_checks "checks (default): a cancellation whose URL names no Actions run is never dropped" deny \
  '{"name":"'"$SHARDS"'","workflowName":"ci","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"2026-11-26T10:34:05Z","detailsUrl":"https://ci.example/build/601"},'"$(ci_check_run 780 'test (shard 1/2)' SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): a successor whose URL names no Actions run supersedes nothing" deny \
  "$(ci_check_run 601 "$SHARDS" CANCELLED)"',{"name":"test (shard 1/2)","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-26T10:34:15Z","detailsUrl":"https://ci.example/build/780"}' "$SHARDS_CANCELLED"
run_checks "checks (default): another workflow's passing check of the same name supersedes nothing" deny \
  "$SUPERSEDED,$(ci_check_run 780 'test (shard 1/2)' SUCCESS),$(ci_check_run 780 check SUCCESS '' lint)" 'check is CANCELLED'
run_checks "checks (default): a pass of another job sharing the first word supersedes nothing" deny \
  "$(ci_check_run 601 'Test integration' CANCELLED),$(ci_check_run 780 'Test unit' SUCCESS)" 'Test integration is CANCELLED'
# shellcheck disable=SC2016 # GitHub's unexpanded matrix names, verbatim
{
  run_checks "checks (default): another matrix job's shard sharing the first word supersedes no placeholder" deny \
    "$(ci_check_run 601 'test integration (shard ${{ matrix.shard }})' CANCELLED),$(ci_check_run 780 'test unit and more (shard 1/2)' SUCCESS)" 'integration .shard [^ ]+ matrix.shard [^ ]+ is CANCELLED'
  run_checks "checks (default): another job sharing the text before its own parenthesis supersedes no placeholder" deny \
    "$(ci_check_run 601 'build (linux) (${{ matrix.arch }})' CANCELLED),$(ci_check_run 780 'build (windows)' SUCCESS)" 'build .linux. [(][^ ]+ matrix.arch [^ ]+ is CANCELLED'
  run_checks "checks (default): a name with text before the placeholder's start does not fit it" deny \
    "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'integration test (shard 1/2)' SUCCESS)" "$SHARDS_CANCELLED"
  run_checks "checks (default): an empty stand-in for an expression does not fit the placeholder" deny \
    "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard /2)' SUCCESS)" "$SHARDS_CANCELLED"
  run_checks "checks (default): a placeholder's fixed text is matched literally" deny \
    "$(ci_check_run 601 'build v1.2 (${{ matrix.os }})' CANCELLED),$(ci_check_run 780 'build v1x2 (linux)' SUCCESS)" 'v1.2 [(][^ ]+ matrix.os [^ ]+ is CANCELLED'
  run_checks "checks (default): a shard whose fixed text holds regex characters fits its placeholder" defer \
    "$(ci_check_run 601 'a+b [${{ matrix.os }}]' CANCELLED),$(ci_check_run 780 'a+b [linux]' SUCCESS)"
  run_checks "checks (default): an empty stand-in for the last expression does not fit the placeholder" deny \
    "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard 12/)' SUCCESS)" "$SHARDS_CANCELLED"
  run_checks "checks (default): an empty stand-in for a lone expression does not fit the placeholder" deny \
    "$(ci_check_run 601 'test (shard ${{ matrix.shard }})' CANCELLED),$(ci_check_run 780 'test (shard )' SUCCESS)" 'matrix.shard [^ ]+ is CANCELLED'
  run_checks "checks (default): a shard holding every middle part in order fits the placeholder" defer \
    "$(ci_check_run 601 't ${{ a }} x ${{ b }} y ${{ c }} z' CANCELLED),$(ci_check_run 780 't 1 x 2 y 3 z' SUCCESS)"
  run_checks "checks (default): a name missing a middle part does not fit the placeholder" deny \
    "$(ci_check_run 601 't ${{ a }} x ${{ b }} y ${{ c }} z' CANCELLED),$(ci_check_run 780 't 1 q 2 y 3 z' SUCCESS)" 'c [^ ]+ z is CANCELLED'
  run_checks "checks (default): a name holding the middle parts out of order does not fit the placeholder" deny \
    "$(ci_check_run 601 't ${{ a }} x ${{ b }} y ${{ c }} z' CANCELLED),$(ci_check_run 780 't 1 y 2 x 3 z' SUCCESS)" 'c [^ ]+ z is CANCELLED'
  run_checks "checks (default): two expressions side by side take one character each" defer \
    "$(ci_check_run 601 'a ${{ x }}${{ y }} z' CANCELLED),$(ci_check_run 780 'a 12 z' SUCCESS)"
  run_checks "checks (default): two expressions side by side need a character each" deny \
    "$(ci_check_run 601 'a ${{ x }}${{ y }} z' CANCELLED),$(ci_check_run 780 'a 1 z' SUCCESS)" 'y [^ ]+ z is CANCELLED'
  # The long name in each of these two is one character past the bound.
  run_checks "checks (default): a placeholder past the length bound fits nothing, so its cancellation counts" deny \
    "$(ci_check_run 601 "t \${{ a$(printf '%0117d' 0) }} z" CANCELLED),$(ci_check_run 780 't 1 z' SUCCESS)" '0000 [^ ]+ z is CANCELLED'
  run_checks "checks (default): a successor past the length bound fits nothing" deny \
    "$(ci_check_run 601 't ${{ a }} z' CANCELLED),$(ci_check_run 780 "t $(printf '%0125d' 0) z" SUCCESS)" 'a [^ ]+ z is CANCELLED'
  run_checks "checks (default): a placeholder at the expression bound still fits" defer \
    "$(ci_check_run 601 's ${{ a }}.${{ a }}.${{ a }}.${{ a }} e' CANCELLED),$(ci_check_run 780 's 1.1.1.1 e' SUCCESS)"
  run_checks "checks (default): a placeholder past the expression bound fits nothing" deny \
    "$(ci_check_run 601 's ${{ a }}.${{ a }}.${{ a }}.${{ a }}.${{ a }} e' CANCELLED),$(ci_check_run 780 's 1.1.1.1.1 e' SUCCESS)" 'a [^ ]+ e is CANCELLED'
  decoys=""
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    decoys="$decoys$(ci_check_run 601 "d$i (\${{ m }})" CANCELLED),$(ci_check_run 780 "d$i (x)" SUCCESS),"
  done
  run_checks "checks (default): a placeholder past the considered count fits nothing" deny \
    "$decoys$(ci_check_run 601 'late (${{ m }})' CANCELLED),$(ci_check_run 780 'late (x)' SUCCESS)" 'late [(][^ ]+ m [^ ]+ is CANCELLED'
  run_checks "checks (default): a placeholder ending in its expression fits no job" deny \
    "$(ci_check_run 601 'build ${{ matrix.os }}' CANCELLED),$(ci_check_run 780 'build docs' SUCCESS)" 'check build [^ ]+ matrix.os [^ ]+ is CANCELLED'
  run_checks "checks (default): a placeholder starting with its expression fits no job" deny \
    "$(ci_check_run 601 '${{ matrix.os }} build' CANCELLED),$(ci_check_run 780 'deploy build' SUCCESS)" 'matrix.os .. build is CANCELLED'
  run_checks "checks (default): a name missing the placeholder's middle text does not fit it" deny \
    "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard integration)' SUCCESS)" "$SHARDS_CANCELLED"
  run_checks "checks (default): a name with text after the placeholder's end does not fit it" deny \
    "$(ci_check_run 601 'test (shard ${{ matrix.shard }})' CANCELLED),$(ci_check_run 780 'test (shard 1) extra' SUCCESS)" 'matrix.shard ..[)] is CANCELLED'
}
run_checks "checks (default): an expanded shard's cancellation needs a pass of that same shard" deny \
  "$(ci_check_run 601 'test (shard 1/2)' CANCELLED),$(ci_check_run 780 'test (shard 2/2)' SUCCESS),$(ci_check_run 780 check SUCCESS)" 'shard 1/2. is CANCELLED'
run_checks "checks (default): a neutral successor supersedes a cancellation" defer \
  "$SUPERSEDED,$(ci_check_run 780 'test (shard 1/2)' NEUTRAL),$(ci_check_run 780 check SUCCESS)"
run_checks "checks (default): a successor naming no workflow run supersedes nothing" deny \
  "$SUPERSEDED,"'{"name":"test (shard 1/2)","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-26T10:34:15Z"},'"$(ci_check_run 780 check SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): a shard passed in another workflow supersedes no placeholder" deny \
  "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard 1/2)' SUCCESS '' lint),$(ci_check_run 780 check SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): a shard passed before the placeholder's cancellation supersedes nothing" deny \
  "$(ci_check_run 500 'test (shard 1/2)' SUCCESS 2026-11-26T10:30:00Z),$(ci_check_run 601 "$SHARDS" CANCELLED)" "$SHARDS_CANCELLED"
run_checks "checks (default): a shard started in the placeholder's own second supersedes it" defer \
  "$(ci_check_run 601 "$SHARDS" CANCELLED "$TIE"),$(ci_check_run 780 'test (shard 1/2)' SUCCESS "$TIE")"
# A superseded placeholder of another job beside it, so the drop runs.
# shellcheck disable=SC2016 # GitHub's unexpanded matrix name, verbatim
run_checks "checks (default): a failed placeholder is never dropped" deny \
  "$(ci_check_run 601 "$SHARDS" FAILURE),$(ci_check_run 601 'lint (${{ matrix.os }})' CANCELLED),$(ci_check_run 780 'test (shard 1/2)' SUCCESS),$(ci_check_run 780 'lint (linux)' SUCCESS)" 'job-total[ }]*[)] is FAILURE'
run_checks "checks (default): a successor of exactly the length bound still fits" defer \
  "$(ci_check_run 601 "t$(printf '%0100d' 0) (\${{ m }})" CANCELLED),$(ci_check_run 780 "t$(printf '%0100d' 0) ($(printf '%024d' 0))" SUCCESS)"
# shellcheck disable=SC2016 # GitHub's unexpanded matrix name, verbatim
run_checks "checks (default): a placeholder of exactly the length bound still fits" defer \
  "$(ci_check_run 601 "t$(printf '%0116d' 0) (\${{ m }})" CANCELLED),$(ci_check_run 780 "t$(printf '%0116d' 0) (x)" SUCCESS)"
same_name=""
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
  same_name="$same_name$(ci_check_run 601 "s$i" CANCELLED),$(ci_check_run 780 "s$i" SUCCESS),"
done
# shellcheck disable=SC2016 # GitHub's unexpanded matrix name, verbatim
run_checks "checks (default): same-name cancellations do not use up the considered placeholders" defer \
  "$same_name$(ci_check_run 601 'late (${{ m }})' CANCELLED),$(ci_check_run 780 'late (x)' SUCCESS)"
run_checks "checks (default): a pass in the cancelled check's own run supersedes nothing" deny \
  "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 601 'test (shard 1/2)' SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): an older pass does not absorb a later cancellation" deny \
  "$(ci_check_run 780 check SUCCESS),$(ci_check_run 800 check CANCELLED 2026-11-26T11:00:00Z)" 'check is CANCELLED'
run_checks "checks (default): a cancellation with no time at all is never dropped" deny \
  "$(ci_check_run 601 "$SHARDS" CANCELLED 0001-01-01T00:00:00Z),$(ci_check_run 780 'test (shard 1/2)' SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): a cancellation naming no workflow run is never dropped" deny \
  '{"name":"'"$SHARDS"'","workflowName":"ci","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"2026-11-26T10:34:03Z"},'"$(ci_check_run 780 'test (shard 1/2)' SUCCESS)" "$SHARDS_CANCELLED"
run_checks "checks (default): an older run's failure tied with a later run's pass denies" deny \
  "$(ci_check_run 601 check FAILURE "$TIE"),$(ci_check_run 780 check SUCCESS "$TIE")" 'check is FAILURE'
run_checks "checks (default): a same-name cancellation tied with a pass is never dropped" deny \
  "$(ci_check_run 601 check CANCELLED "$TIE"),$(ci_check_run 780 check SUCCESS "$TIE")" 'check is CANCELLED'
run_checks "checks (default): a failure beside a superseded placeholder is never dropped" deny \
  "$(ci_check_run 601 check FAILURE "$TIE"),$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard 1/2)' SUCCESS),$(ci_check_run 780 check SUCCESS "$TIE")" 'check is FAILURE'
run_checks "checks (default): a re-run of the older run failing after the newer run passed denies" deny \
  "$(ci_check_run 780 check SUCCESS),$(ci_check_run 601 check FAILURE 2026-11-26T13:03:00Z)" 'check is FAILURE'
run_checks "checks (default): a reused run's skips keep the earlier run's macOS passes" defer \
  "$(ci_check_run 601 'test (shard 1/2)' SUCCESS),$(ci_check_run 601 'macos-suite (shard 1/4)' SUCCESS),$(ci_check_run 601 macos-smoke SUCCESS),$(ci_check_run 601 check SUCCESS),$(ci_check_run 780 "$SHARDS" SKIPPED 2026-11-26T11:00:00Z),$(ci_check_run 780 "$MAC_SHARDS" SKIPPED 2026-11-26T11:00:00Z),$(ci_check_run 780 macos-smoke SKIPPED 2026-11-26T11:00:00Z),$(ci_check_run 780 check SUCCESS 2026-11-26T11:00:00Z)"
# A head re-run through several workflow runs: 30 checks, each run three
# times before (failed, cancelled, failed) and once last. gh pages the rollup
# past 100, so the guard counts it whole against the forge's own total and
# judges the latest run of each check. reruns <last conclusion> [<last status>]
# prints the 120 entries, the last run of c29 being the final entry.
reruns() {
  local r i out='' started c
  for r in 1 2 3 4; do
    i=0
    while [ $i -lt 30 ]; do
      started="2026-12-06T0${r}:00:00Z"
      case $r in 1 | 3) c=FAILURE ;; 2) c=CANCELLED ;; *) c=SUCCESS ;; esac
      if [ $r = 4 ] && [ $i = 29 ]; then
        out="$out$(ci_check_run "90$r" "c$i" "$1" "$started" ci "${2:-COMPLETED}"),"
      else
        out="$out$(ci_check_run "90$r" "c$i" "$c" "$started"),"
      fi
      i=$((i + 1))
    done
  done
  printf '%s' "${out%,}"
}
run_rollup() { # run_rollup <label> <defer|deny> <entries> <total> [reason] [total rc]
  reset_stub_env
  STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$(checks_read "$3")
  STUB_TOTAL_OUT=$4 STUB_TOTAL_RC=${6:-0}
  run_hook "$(bash_payload 'gh pr ready 42')"
  if [ "$2" = defer ]; then assert_defer "$1"; else assert_deny_because "$1" "$5"; fi
}
run_rollup "checks (default): 120 entries whose latest runs all passed, counted whole, pass" defer "$(reruns SUCCESS)" 120
if grep -q $'\tapi\tgraphql\t-f\towner=acme\t-f\tname=widgets\t-f\tsha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\t' "$STATE/argv.log"; then
  pass "checks (default): the count is read for the repository and head the guard judged"
else
  fail "checks (default): the count is read for the repository and head the guard judged: argv was $(cat "$STATE/argv.log")"
fi
run_rollup "checks (default): a list longer than the forge's count denies (fail closed)" deny "$(reruns SUCCESS)" 119 'could not be read whole'
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$(checks_read "$(reruns SUCCESS)")
STUB_TOTAL_OUT=120 STUB_TOTAL_SLEEP=4 RG_GH_TIMEOUT=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a count read that outlasts the query bound denies" 'could not be read whole'
run_rollup "checks (default): a latest run failing past entry 100 denies" deny "$(reruns FAILURE)" 120 'c29 is FAILURE'
run_rollup "checks (default): a latest run pending past entry 100 denies" deny "$(reruns '' IN_PROGRESS)" 120 'c29 is PENDING'
run_rollup "checks (default): a list shorter than the forge's count denies (fail closed)" deny "$(reruns SUCCESS)" 150 'could not be read whole'
run_rollup "checks (default): a count that cannot be read denies (fail closed)" deny "$(reruns SUCCESS)" '' 'could not be read whole' 1
run_rollup "checks (default): a count that is no number denies (fail closed)" deny "$(reruns SUCCESS)" 'null' 'could not be read whole'
many=$(
  i=0
  while [ $i -lt 100 ]; do
    printf '{"name":"c%s","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-05T19:00:00Z"},' "$i"
    i=$((i + 1))
  done
)
run_rollup "checks (default): exactly 100 entries the forge also counts pass" defer "${many%,}" 100
run_rollup "checks (default): 100 entries of a longer list deny (fail closed)" deny "${many%,}" 101 'could not be read whole'
# scripts/check-runs.jq pairs a placeholder's cancellation with its successor
# only up to rollup_pairing_max entries; past it the cancellation keeps
# counting. padded <n> prints a superseded placeholder, its passing shard and
# n more passing checks, each kept short so the stub's environment stays
# under the per-variable size limit.
padded() {
  local i=0 out=''
  while [ $i -lt "$1" ]; do
    out="$out{\"name\":\"p$i\",\"conclusion\":\"SUCCESS\"},"
    i=$((i + 1))
  done
  printf '%s' "$(ci_check_run 601 "$SHARDS" CANCELLED),$(ci_check_run 780 'test (shard 1/2)' SUCCESS),${out%,}"
}
run_rollup "checks (default): a placeholder superseded in a 1000-entry rollup is dropped" defer "$(padded 998)" 1000
run_rollup "checks (default): past 1000 entries a placeholder's cancellation keeps counting" deny "$(padded 999)" 1001 "$SHARDS_CANCELLED"
run_checks "checks (default): 99 entries need no count" defer "$(printf '%s' "${many%,}" | sed 's/,{"name":"c99"[^}]*}//')"
if grep -q $'\tgraphql\t' "$STATE/argv.log"; then
  fail "checks (default): a list under 100 makes no count read: argv was $(cat "$STATE/argv.log")"
else
  pass "checks (default): a list under 100 makes no count read"
fi
# The flip waits on a pending latest run past entry 100 on a current head too.
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0 STUB_TOTAL_OUT=120
STUB_CHECKS_JSON=$(checks_read "$(reruns '' IN_PROGRESS)" | sed 's/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: a latest run still running past entry 100 denies" 'queued or running on its head: c29'
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0 STUB_TOTAL_OUT=120
STUB_CHECKS_JSON=$(checks_read "$(reruns SUCCESS)" | sed 's/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "pending: 120 entries with every latest run finished pass"
if grep -q $'\tapi\tgraphql\t-f\towner=acme\t-f\tname=widgets\t-f\tsha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\t' "$STATE/argv.log"; then
  pass "pending: the count is read for the repository and head the guard judged"
else
  fail "pending: the count is read for the repository and head the guard judged: argv was $(cat "$STATE/argv.log")"
fi
reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0 STUB_TOTAL_OUT=121
STUB_CHECKS_JSON=$(checks_read "$(reruns SUCCESS)" | sed 's/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: a list shorter than the forge's count denies (fail closed)" 'could not be read whole'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
STUB_CHECKS_JSON=$(printf '%s' "$CHECKS_GREEN" | sed 's/"mergeable":"MERGEABLE"/"mergeable":"UNKNOWN"/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): mergeability lost by the check read denies" 'mergeability or base changed'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
STUB_CHECKS_JSON=$(printf '%s' "$CHECKS_GREEN" | sed 's/"baseRefName":"main"/"baseRefName":"other"/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a base retargeted by the check read denies" 'mergeability or base changed'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN STUB_CHECKS_RC=124
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a check read past the query bound denies" 'checks could not be read within'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN STUB_CHECKS_SLEEP=4 RG_GH_TIMEOUT=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a check read that really outlasts the query bound denies" 'checks could not be read within'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
STUB_CHECKS_JSON='{"baseRefName":"main","mergeable":"MERGEABLE","headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","statusCheckRollup":{"x":{"name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS"}}}'
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a check list that is not a list denies" 'checks could not be read, and'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN STUB_CHECKS_RC=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): a failed check read denies" 'checks could not be read, and'

reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
STUB_CHECKS_JSON=$(printf '%s' "$CHECKS_GREEN" | sed 's/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/ffffffffffffffffffffffffffffffffffffffff/')
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "checks (default): checks read for another head deny" 'head moved'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "checks (default): a current PR defers as before"

# A current PR still waits for its checks: a check queued or running on the
# head, a macOS shard included, refuses the flip and is named. Everything
# finished (green, or red apart from a base-state check) passes this guard.
current_checks() { # current_checks <rollup entries JSON>: a check read for the current head
  printf '{"headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","statusCheckRollup":[%s]}' "$1"
}
GREEN_RUN='{"__typename":"CheckRun","name":"test","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-13T10:00:00Z"}'
MAC_QUEUED='{"__typename":"CheckRun","name":"macos-suite (shard 2/4)","workflowName":"ci","status":"QUEUED","conclusion":"","startedAt":"0001-01-01T00:00:00Z"}'
CTX_PENDING='{"__typename":"StatusContext","context":"ci/external","state":"PENDING"}'
WINDOW_RED='{"__typename":"CheckRun","name":"window-lock","workflowName":"release-window","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-13T10:00:00Z"}'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
STUB_CHECKS_JSON=$(current_checks "$GREEN_RUN,$MAC_QUEUED")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: a current PR with a queued macOS shard denies, naming it" 'macos-suite .shard 2/4.'
assert_reason_lacks "pending: the denial does not blame base currency" 'behind'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
STUB_CHECKS_JSON=$(current_checks "$GREEN_RUN,$CTX_PENDING")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: a pending status context denies, naming it" 'ci/external'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
STUB_CHECKS_JSON=$(current_checks "$GREEN_RUN,$WINDOW_RED")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "pending: a finished red check is not this guard's to hold"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
STUB_CHECKS_JSON=$(current_checks "$GREEN_RUN,${WINDOW_RED/COMPLETED/QUEUED}")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: a window-lock still running is no base-state exception" 'window-lock'

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
STUB_CHECKS_JSON=$(current_checks "$GREEN_RUN")
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "pending: a current PR with every check finished defers"

reset_stub_env
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0 STUB_CHECKS_RC=1
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "pending: an unreadable check list denies (fail closed)" 'could not be read'

reset_stub_env
knob_adopter checks
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "checks named in the adopter layer behaves as the default"

reset_stub_env
knob_adopter refuse
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "refuse still denies a behind PR whose checks passed" '7 commit'

# conflict-only relaxes the behind-base check and nothing else.
reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload "gh pr ready '1 --repo attacker/clean'")"
assert_deny "conflict-only: an invalid selector still denies"
assert_no_sentinels "conflict-only: an invalid selector still denies: no git/curl/wget/claude ran"
if [ "$(gh_calls)" = 0 ]; then
  pass "conflict-only: the invalid selector is refused before any gh call"
else
  fail "conflict-only: the guard queried gh with an invalid selector (saw $(gh_calls) calls)"
fi

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')" gh
assert_deny_because "conflict-only: a missing gh binary still denies" 'gh CLI is not on PATH'
assert_no_sentinels "conflict-only: a missing gh binary still denies: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_ALREADY_READY STUB_COMPARE_OUT=9
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "conflict-only: an already-ready PR defers, ungated as under refuse"
assert_no_sentinels "conflict-only: an already-ready PR defers, ungated as under refuse: no git/curl/wget/claude ran"

reset_stub_env
knob_adopter lenient
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a malformed adopter value degrades to refuse, never to a pass" '7 commit'
assert_no_sentinels "a malformed adopter value degrades to refuse, never to a pass: no git/curl/wget/claude ran"

# A repo-side layer cannot relax the guard. The hook runs from inside a real
# repository whose repo-tracked and machine-local files say conflict-only, with
# a working git on PATH so the overlay resolver COULD find them if the guard let
# it; the adopter layer says nothing.
REPO_SIDE="$SANDBOX/repo-side"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$REPO_SIDE"
mkdir -p "$REPO_SIDE/.claude"
printf 'ready_guard_behind_base: conflict-only\n' >"$REPO_SIDE/.claude/planwright.yml"
printf 'ready_guard_behind_base: conflict-only\n' >"$REPO_SIDE/.claude/planwright.local.yml"
# The git on PATH is a logging pass-through, so any git the guard or its
# resolver ran would both work and leave a line.
GIT_LOG="$SANDBOX/git-calls.log"
rm -f "$GIT_LOG"
cp "$BIN/git" "$SANDBOX/git.sentinel"
rm -f "$BIN/git"
cat >"$BIN/git" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$GIT_LOG'
exec '$(command -v git)' "\$@"
EOF
chmod +x "$BIN/git"
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
cd "$REPO_SIDE" || exit 1
run_hook "$(bash_payload 'gh pr ready 42' "$REPO_SIDE")"
cd "$REPO_ROOT" || exit 1
rm -f "$BIN/git"
cp "$SANDBOX/git.sentinel" "$BIN/git"
assert_deny_because "repo-tracked and machine-local conflict-only do not relax the guard" '7 commit'
assert_no_sentinels "repo-tracked and machine-local conflict-only: no curl/wget/claude ran"
if [ -s "$GIT_LOG" ]; then
  fail "the repo-side case ran git: $(cat "$GIT_LOG")"
else
  pass "the repo-side case ran no git through the logging pass-through"
fi

# The resolver missing beside the guard is a refusal, never a pass.
LONE="$SANDBOX/lone"
mkdir -p "$LONE"
cp "$HOOK" "$LONE/ready-guard.sh"
cp "$(dirname "$HOOK")/echo-safety.sh" "$LONE/echo-safety.sh"
cp "$(dirname "$HOOK")/bounded-run.sh" "$LONE/bounded-run.sh"
reset_stub_env
knob_adopter conflict-only
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
SAVED_HOOK=$HOOK
HOOK="$LONE/ready-guard.sh"
run_hook "$(bash_payload 'gh pr ready 42')"
HOOK=$SAVED_HOOK
assert_deny_because "conflict-only with no resolver beside the guard degrades to refuse" '7 commit'
assert_no_sentinels "conflict-only with no resolver beside the guard degrades to refuse: no git/curl/wget/claude ran"

# The guard's own reading of the resolver's answer, driven through a stub
# resolver beside a copy of the guard: only an exact `conflict-only` or
# `checks` on a zero exit within the bound relaxes the check. The checks read
# is green, so a `checks` taken where refuse belongs would show as a defer.
STUBBED="$SANDBOX/stubbed"
mkdir -p "$STUBBED"
cp "$HOOK" "$STUBBED/ready-guard.sh"
cp "$(dirname "$HOOK")/echo-safety.sh" "$STUBBED/echo-safety.sh"
cp "$(dirname "$HOOK")/bounded-run.sh" "$STUBBED/bounded-run.sh"
cp "$(dirname "$HOOK")/check-runs.jq" "$STUBBED/check-runs.jq"
# run_stubbed_resolver <label> <deny|defer> <resolver body>
run_stubbed_resolver() {
  printf '%s\n' "$3" >"$STUBBED/resolve-policy-knob.sh"
  reset_stub_env
  STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
  RG_GH_TIMEOUT=2
  SAVED_HOOK=$HOOK
  HOOK="$STUBBED/ready-guard.sh"
  run_hook "$(bash_payload 'gh pr ready 42')"
  HOOK=$SAVED_HOOK
  if [ "$2" = defer ]; then
    assert_defer "$1"
  else
    assert_deny_because "$1" '7 commit'
  fi
  assert_no_sentinels "$1: no git/curl/wget/claude ran"
}
run_stubbed_resolver "positive control: a stub resolver answering conflict-only is reached and relaxes" \
  defer "printf 'conflict-only\n'"
run_stubbed_resolver "positive control: a stub resolver answering checks is reached and relaxes on green checks" \
  defer "printf 'checks\n'"
mv "$STUBBED/check-runs.jq" "$STUBBED/check-runs.jq.away"
printf '%s\n' "printf 'checks\n'" >"$STUBBED/resolve-policy-knob.sh"
reset_stub_env
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
SAVED_HOOK=$HOOK
HOOK="$STUBBED/ready-guard.sh"
run_hook "$(bash_payload 'gh pr ready 42')"
HOOK=$SAVED_HOOK
mv "$STUBBED/check-runs.jq.away" "$STUBBED/check-runs.jq"
assert_deny_because "checks with no check-selection module beside the guard denies on green checks" 'checks could not be read'
run_stubbed_resolver "a resolver answer that only starts with checks applies refuse" \
  deny "printf 'checks-x\n'"
run_stubbed_resolver "checks printed before a non-zero exit applies refuse" \
  deny "printf 'checks\n'; exit 1"
run_stubbed_resolver "a resolver answer that only starts with conflict-only applies refuse" \
  deny "printf 'conflict-only-x\n'"
run_stubbed_resolver "a resolver answer with conflict-only on a later line applies refuse" \
  deny "printf 'warning\nconflict-only\n'"
run_stubbed_resolver "conflict-only printed before a non-zero exit applies refuse" \
  deny "printf 'conflict-only\n'; exit 1"
run_stubbed_resolver "a resolver that answers only after the query bound applies refuse" \
  deny "sleep 5; printf 'conflict-only\n'"
# The guard's own layer drop, pinned apart from the resolver table's: this
# stub relaxes only when the repo-side layers reach it.
# shellcheck disable=SC2016 # expanded by the stub resolver, not here
run_stubbed_resolver "the guard drops the repo-side layers before calling the resolver" \
  deny 'if [ "${PLANWRIGHT_REPO_ROOT-}" = none ] && [ -z "${PLANWRIGHT_LOCAL_CONFIG-}" ]; then echo refuse; else echo conflict-only; fi'

# An unreadable resolver applies refuse: the same stub the positive control
# shows relaxing when readable.
printf '%s\n' "printf 'conflict-only\n'" >"$STUBBED/resolve-policy-knob.sh"
chmod 000 "$STUBBED/resolve-policy-knob.sh"
if hermetic_access_denied r "$STUBBED/resolve-policy-knob.sh"; then
  reset_stub_env
  STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7 STUB_CHECKS_JSON=$CHECKS_GREEN
  SAVED_HOOK=$HOOK
  HOOK="$STUBBED/ready-guard.sh"
  run_hook "$(bash_payload 'gh pr ready 42')"
  HOOK=$SAVED_HOOK
  assert_deny_because "an unreadable resolver beside the guard applies refuse" '7 commit'
  assert_no_sentinels "an unreadable resolver beside the guard: no git/curl/wget/claude ran"
else
  echo "skip: unreadable resolver: the running user still reads $STUBBED/resolve-policy-knob.sh under mode 000"
fi
chmod 644 "$STUBBED/resolve-policy-knob.sh"

# The knob is read only for a behind PR: a marker-writing stub resolver leaves
# no marker for a current PR and leaves one for a behind PR.
KNOB_MARKER="$SANDBOX/knob-read"
printf ": >'%s'; echo conflict-only\n" "$KNOB_MARKER" >"$STUBBED/resolve-policy-knob.sh"
SAVED_HOOK=$HOOK
HOOK="$STUBBED/ready-guard.sh"
reset_stub_env
rm -f "$KNOB_MARKER"
STUB_VIEW_JSON=$VIEW_CONFORMING STUB_COMPARE_OUT=0
run_hook "$(bash_payload 'gh pr ready 42')"
assert_defer "a current PR defers with the marker-writing resolver beside the guard"
assert_no_sentinels "a current PR defers with the marker-writing resolver beside the guard: no git/curl/wget/claude ran"
if [ -e "$KNOB_MARKER" ]; then
  fail "the guard read the knob for a current PR (behind_by 0)"
else
  pass "a current PR (behind_by 0) costs no knob read"
fi
reset_stub_env
rm -f "$KNOB_MARKER"
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')"
HOOK=$SAVED_HOOK
assert_defer "a behind PR defers through the marker-writing resolver"
assert_no_sentinels "a behind PR defers through the marker-writing resolver: no git/curl/wget/claude ran"
if [ -e "$KNOB_MARKER" ]; then
  pass "positive control: a behind PR reads the knob and leaves the marker"
else
  fail "the marker-writing resolver left no marker for a behind PR"
fi

# An inherited machine-local file path is dropped like the derived one.
reset_stub_env
printf 'ready_guard_behind_base: conflict-only\n' >"$SANDBOX/local-override.yml"
RG_LOCAL_CONFIG="$SANDBOX/local-override.yml"
STUB_VIEW_JSON=$VIEW_BEHIND STUB_COMPARE_OUT=7
run_hook "$(bash_payload 'gh pr ready 42')"
assert_deny_because "a PLANWRIGHT_LOCAL_CONFIG file saying conflict-only does not relax the guard" '7 commit'
assert_no_sentinels "a PLANWRIGHT_LOCAL_CONFIG file saying conflict-only does not relax the guard: no git/curl/wget/claude ran"

echo "### REQ-C1.7 — global wiring in hooks/hooks.json"

if [ ! -f "$HOOKS_JSON" ]; then
  fail "hooks/hooks.json is missing"
else
  if jq -e '.hooks.PreToolUse' "$HOOKS_JSON" >/dev/null 2>&1; then
    pass "hooks.json declares a PreToolUse stack"
  else
    fail "hooks.json declares no PreToolUse stack"
  fi
  wired="$(jq -r '[.hooks.PreToolUse[]? | select([.hooks[]?.command // ""] | any(test("ready-guard\\.sh")))] | length' "$HOOKS_JSON" 2>/dev/null || echo 0)"
  if [ "${wired:-0}" -ge 2 ]; then
    pass "both PreToolUse matchers are wired to ready-guard.sh"
  else
    fail "expected 2 PreToolUse entries wired to ready-guard.sh, found ${wired:-0}"
  fi
  if jq -e '[.hooks.PreToolUse[]? | select([.hooks[]?.command // ""] | any(test("ready-guard\\.sh"))) | .matcher] | any(. == "Bash")' "$HOOKS_JSON" >/dev/null 2>&1; then
    pass "the Bash surface is wired"
  else
    fail "no PreToolUse Bash matcher for ready-guard.sh"
  fi
  if jq -e '[.hooks.PreToolUse[]? | select([.hooks[]?.command // ""] | any(test("ready-guard\\.sh"))) | .matcher] | any(test("mcp__github__update_pull_request"))' "$HOOKS_JSON" >/dev/null 2>&1; then
    pass "the MCP update_pull_request surface is wired"
  else
    fail "no PreToolUse MCP matcher for ready-guard.sh"
  fi
  if jq -e '[.hooks.PreToolUse[]? | .hooks[]?.command // ""] | any(test("\\$\\{CLAUDE_PLUGIN_ROOT\\}"))' "$HOOKS_JSON" >/dev/null 2>&1; then
    pass "the wiring references the script via \${CLAUDE_PLUGIN_ROOT} (marketplace-install-safe)"
  else
    fail "the ready-guard wiring does not use \${CLAUDE_PLUGIN_ROOT}"
  fi
fi

echo
echo "passes: $passes  failures: $failures"
[ "$failures" = 0 ]
