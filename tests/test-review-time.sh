#!/bin/bash
# Tests for scripts/review-time.sh — where a review loop's time goes — over
# fixture transcripts (core-rewrite REQ-G1.10, D-18, D-42).
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
TIME="$REPO_ROOT/scripts/review-time.sh"

failures=0
ok() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
assert_exit() {
  if [ "$2" -eq "$3" ]; then ok "$1"; else fail "$1 (expected exit $2, got $3)"; fi
}
assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

T=$(mktemp -d "${TMPDIR:-/tmp}/rtime.XXXXXX")
trap 'rm -rf "$T"' EXIT
# Never fall back to the machine's own transcripts.
export HOME="$T/home"
mkdir -p "$HOME"
proj="$T/projects/demo"
mkdir -p "$proj"

# s1: a /polish run of seven minutes, ended by PR creation: two parallel lens
# agents (three minutes as one span), a test run (one), a commit (half), a
# read (half), and two minutes of the model's own; its nested /self-review
# call does not end it.
d='2026-12-05T00'
cat >"$proj/s1.jsonl" <<EOF
{"type":"user","timestamp":"$d:00:00.000Z","message":{"role":"user","content":"<command-name>/polish</command-name>"}}
{"type":"assistant","timestamp":"$d:00:10.000Z","message":{"id":"m1","content":[{"type":"tool_use","id":"a1","name":"Agent","input":{}},{"type":"tool_use","id":"a2","name":"Agent","input":{}}]}}
{"type":"user","timestamp":"$d:02:10.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"a1","content":"x"}]}}
{"type":"user","timestamp":"$d:03:10.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"a2","content":"x"}]}}
{"type":"assistant","timestamp":"$d:03:10.000Z","message":{"id":"m6","content":[{"type":"tool_use","id":"k9","name":"Skill","input":{"skill":"planwright:self-review"}}]}}
{"type":"user","timestamp":"$d:03:10.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"k9","content":"x"}]}}
{"type":"assistant","timestamp":"$d:04:00.000Z","message":{"id":"m2","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"go test ./..."}}]}}
{"type":"user","timestamp":"$d:05:00.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"b1","content":"ok"}]}}
{"type":"assistant","timestamp":"$d:05:30.000Z","message":{"id":"m3","content":[{"type":"tool_use","id":"c1","name":"Bash","input":{"command":"git commit -F -"}}]}}
{"type":"user","timestamp":"$d:06:00.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"c1","content":"ok"}]}}
{"type":"assistant","timestamp":"$d:06:00.500Z","message":{"id":"m4","content":[{"type":"tool_use","id":"r1","name":"Read","input":{}}]}}
{"type":"user","timestamp":"$d:06:30.500Z","message":{"content":[{"type":"tool_result","tool_use_id":"r1","content":"x"}]}}
{"type":"assistant","timestamp":"$d:07:00.000Z","message":{"id":"m5","content":[{"type":"tool_use","id":"p1","name":"Bash","input":{"command":"gh pr create --draft"}}]}}
{"type":"user","timestamp":"$d:07:30.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"p1","content":"x"}]}}
EOF
# s2: no polish marker, only the skill's name in text: no run.
cat >"$proj/s2.jsonl" <<EOF
{"type":"user","timestamp":"$d:00:00.000Z","message":{"role":"user","content":"what does polish do?"}}
{"type":"assistant","timestamp":"$d:09:00.000Z","message":{"id":"n1","content":[{"type":"tool_use","id":"x1","name":"Bash","input":{"command":"go test ./..."}}]}}
EOF
# s3: a run started by a Skill call, never ended: it runs to the session's
# last line, and a commit with no result counts to that end.
e='2026-11-01T00'
cat >"$proj/s3.jsonl" <<EOF
{"type":"assistant","timestamp":"$e:00:00.000Z","message":{"id":"k1","content":[{"type":"tool_use","id":"s1","name":"Skill","input":{"skill":"planwright:polish"}}]}}
{"type":"user","timestamp":"$e:00:00.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"s1","content":"x"}]}}
{"type":"assistant","timestamp":"$e:01:00.000Z","message":{"id":"k2","content":[{"type":"tool_use","id":"g1","name":"Bash","input":{"command":"git -C wt commit -m fix"}}]}}
{"type":"assistant","timestamp":"$e:03:00.000Z","message":{"id":"k3","content":[{"type":"text","text":"done"}]}}
EOF

out=$(sh "$TIME" --transcripts "$proj")
assert_exit "a report over two runs" 0 $?
assert_eq "runs, median and total" "runs	2	median-minutes	5.0	total-minutes	10.0" "$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "gates" "bucket	gate	minutes	1.0	share	10.0" "$(printf '%s\n' "$out" | grep 'bucket	gate')"
assert_eq "commit hooks, an unanswered one to the run's end" "bucket	commit	minutes	2.5	share	25.0" "$(printf '%s\n' "$out" | grep 'bucket	commit')"
assert_eq "parallel lens agents counted once" "bucket	lens	minutes	3.0	share	30.0" "$(printf '%s\n' "$out" | grep 'bucket	lens')"
assert_eq "other calls" "bucket	other	minutes	0.5	share	5.0" "$(printf '%s\n' "$out" | grep 'bucket	other')"
assert_eq "the model's own time" "bucket	model	minutes	3.0	share	30.0" "$(printf '%s\n' "$out" | grep 'bucket	model')"

out=$(sh "$TIME" --transcripts "$proj" --after 2026-12-01 --runs)
assert_exit "a window and the per-run lines" 0 $?
assert_eq "the window keeps the later run" "runs	1	median-minutes	7.0	total-minutes	7.0" "$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "its run line, start in UTC" "run	2026-12-05T00:00:00Z	7.0	100" "$(printf '%s\n' "$out" | grep '^run	')"

sh "$TIME" --transcripts "$proj" --after 2026-1-1 >/dev/null 2>&1
assert_exit "a malformed date" 2 $?
sh "$TIME" --transcripts "$T/absent" >/dev/null 2>&1
assert_exit "an unreadable directory" 2 $?
sh "$TIME" --bogus >/dev/null 2>&1
assert_exit "an unknown flag" 2 $?

# A transcript or directory that cannot be read is an error, never a run
# silently left out (root reads through any mode, so the cases need a user).
if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$T/locked" "$T/unlisted"
  cp "$proj/s1.jsonl" "$T/locked/s.jsonl"
  chmod 000 "$T/locked/s.jsonl"
  if hermetic_access_denied r "$T/locked/s.jsonl"; then
    err=$(sh "$TIME" --transcripts "$T/locked" 2>&1 >/dev/null)
    assert_exit "an unreadable transcript" 2 $?
    case $err in
      *s.jsonl*) ok "names the unreadable transcript" ;;
      *) fail "names the unreadable transcript (got '$err')" ;;
    esac
  else
    ok "an unreadable transcript (skipped: this user reads a mode-000 file)"
  fi
  cp "$proj/s1.jsonl" "$T/unlisted/s.jsonl"
  chmod 300 "$T/unlisted"
  if hermetic_access_denied r "$T/unlisted"; then
    sh "$TIME" --transcripts "$T/unlisted" >/dev/null 2>&1
    assert_exit "an unlistable directory" 2 $?
  else
    ok "an unlistable directory (skipped: this user lists a mode-300 directory)"
  fi
  chmod 700 "$T/unlisted"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures review-time test(s) failed" >&2
  exit 1
fi
echo "all review-time tests passed"
