#!/bin/sh
# Tests for the audit's check of step records against the session's own event
# stream (scripts/step-events-audit.sh via step-run.sh audit) and for the two
# write-time refusals that belong with it (a future --end, a polish passed on
# a moved head).
#
# Runs standalone under /bin/sh (the bash 3.2 / dash floor):
#   ./tests/test-step-run-audit-events.sh
# shellcheck disable=SC2319 # each verdict judges the condition just before it
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
RUN="$repo_root/scripts/step-run.sh"
SR="$repo_root/scripts/step-record.sh"
SP="$repo_root/scripts/step-pool.sh"
TAB=$(printf '\t')

# shellcheck source=tests/lib/step-run-fixture.sh
. "$here/lib/step-run-fixture.sh"

PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet"
export PLANWRIGHT_FLEET_STATE_DIR

POLISH='polish|kind: skill|target: polish|args: --nested'
FIX='fix-round-1|kind: prompt|target: fix the review findings'
BOT='cubic-pr|kind: skill|target: bot-review'

audit() {
  srun audit "$@" >"$tmp/audit" 2>"$tmp/audit.err"
  RC=$?
}
# session <first event stamp>: this worktree's stream-json session, opened by
# an event at the stamp. call <stamp> <tool> [<skill>]: one tool call of it.
session() {
  sdir="$tmp/fleet/streamjson/s$n"
  mkdir -p "$sdir"
  printf '%s\n' "$wt" >"$sdir/cwd"
  printf '{"type":"user","timestamp":"%s.100Z","message":{"content":"go"}}\n' "$1" >"$sdir/events.jsonl"
}
call() {
  printf '{"type":"assistant","timestamp":"%s.700Z","message":{"content":[{"type":"tool_use","name":"%s","input":{"skill":"%s"}}]}}\n' \
    "$1" "$2" "${3:-}" >>"$sdir/events.jsonl"
}
# srec <run> <point> <step> <target> <outcome> <start> <end> [<head> [<end-head>]]:
# an in-session skill step record.
srec() {
  _h=${8:-$(head_of)}
  sr write --run "$1" --point "$2" --step "$3" --kind "$KIND" --target "$4" --hosting in-session \
    --backend in-session --head "$_h" --end-head "${9:-$_h}" --start "$6" --end "$7" --outcome "$5" \
    >"$tmp/srec.out" 2>&1 || fail "fixture: the $3 record: $(cat "$tmp/srec.out")"
}
KIND=skill
prec() {
  KIND=prompt
  srec "$@"
  KIND=skill
}
done_at() { sr write --completion --run "$1" --point "$2" >/dev/null || fail "fixture: the $2 completion"; }
faulted() { grep -q "^gap${TAB}$1${TAB}fault${TAB}.*$2" "$tmp/audit"; }

# --- 1: a skill step starts on the second of its Skill call -------------------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill planwright:polish
call 2026-11-04T10:00:20 Agent
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:13Z .*polish Skill call.*nearest call at 2026-11-04T10:00:11Z"
verdict $? "a polish start two seconds off its Skill call is a fault naming both seconds" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a start on the Skill call's second passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# brec <run> <start> [<step> [<outcome>]]: a polish record step-run.sh end
# wrote from a begin stamped inside the skill, its claimed begin standing in
# for the real one.
brec() {
  _h=$(head_of)
  _s=${3:-polish}
  printf 'state\tnone\nkind\tskill\nstart\t%s\nhead\t%s\n' "$2" "$_h" \
    >"$wt/.claude/steps/$1/runner-claimed-convergence-$_s"
  sr write --run "$1" --point convergence --step "$_s" --kind skill --target polish --hosting in-session \
    --backend in-session --head "$_h" --end-head "$_h" --start "$2" --end 2026-11-04T10:06:40Z \
    --start-source begin --outcome "${4:-passed}" >"$tmp/srec.out" 2>&1 || fail "fixture: the begin record: $(cat "$tmp/srec.out")"
  rm -f "$wt/.claude/steps/$1/runner-claimed-convergence-$_s"
}
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill planwright:polish
call 2026-11-04T10:05:20 Agent
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a begin-stamped start seconds after its Skill call passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:31Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:31Z.*Skill call at 2026-11-04T10:00:11Z already vouched for another step record"
verdict $? "a Skill call vouches for one begin-stamped start, not a second one in a later run" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# beg_fresh: a worktree whose one polish Skill call no record has used yet.
beg_fresh() {
  fresh
  catalog "$POLISH"
  config 'steps_convergence: [polish]'
  session 2026-11-04T10:00:00
  call 2026-11-04T10:00:11 Skill planwright:polish
  call 2026-11-04T10:05:20 Agent
}
beg_fresh
call 2026-11-04T10:02:00 Skill planwright:polish
r=$(sr new-run)
brec "$r" 2026-11-04T10:01:00Z
r=$(sr new-run)
brec "$r" 2026-11-04T10:02:05Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "two begin-stamped starts each vouched by their own nearest Skill call pass" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
catalog "$POLISH" 'polish-b|kind: skill|target: polish|args: --nested'
config 'steps_convergence: [polish, polish-b]'
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
brec "$r" 2026-11-04T10:00:40Z polish-b
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:40Z.*Skill call at 2026-11-04T10:00:11Z already vouched for another step record"
verdict $? "two judged begin-stamped records cannot share one Skill call" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
! grep -q 'already vouched.*supersede' "$tmp/audit"
verdict $? "and the shared-call fault does not send the record to a supersede" "$(cat "$tmp/audit")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:11Z.*Skill call at 2026-11-04T10:00:11Z already vouched for another step record"
verdict $? "a hand-written start on a call a begin-stamped record used is a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:11Z.*already vouched for another step record"
verdict $? "two hand-written starts on one Skill call's second are a fault for the second" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
grep -q 'already vouched for another step record; one call stands behind one record, so this step needs a run of the skill of its own' "$tmp/audit"
verdict $? "the shared-call fault names its own remedy" "$(cat "$tmp/audit")"
beg_fresh
catalog "$POLISH" 'polish-b|kind: skill|target: polish|args: --nested'
config 'steps_convergence: [polish, polish-b]'
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
srec "$r" convergence polish-b /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "polish-b: start 2026-11-04T10:00:11Z.*already vouched for another step record"
verdict $? "two hand-written records in one run cannot share one Skill call" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
call 2026-11-04T10:00:11 Skill planwright:polish
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:05:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "two Skill calls in one second vouch for two hand-written starts on it, the unused one taken" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:25Z polish failed
done_at "$r" convergence
audit --through convergence
! grep -q 'already vouched' "$tmp/audit"
verdict $? "a failed record judged after a passing one on the same call is no shared-call fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
call 2026-11-04T10:00:11 Skill planwright:polish
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:20Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "two Skill calls in one second vouch for two begin-stamped starts, the unused one taken on the tie" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:15Z polish failed
brec "$r" 2026-11-04T10:00:19Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a failed begin-stamped record leaves its Skill call to the begin that follows it" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:15Z polish failed
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "and so does one in an earlier run" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:05:11Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a begin-stamped start exactly the lag after its Skill call passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:05:12Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:05:12Z .*polish Skill call nor within 300s after one"
verdict $? "a begin-stamped start past the lag after its Skill call is a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:09Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:09Z .*polish Skill call"
verdict $? "a begin-stamped start before its Skill call is a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

fresh
catalog "$BOT"
config 'steps_convergence: []' 'steps_post_pr: [cubic-pr]'
session 2026-11-04T10:00:00
call 2026-11-04T10:05:00 Skill bot-review
r=$(sr new-run)
srec "$r" post-pr cubic-pr bot-review limited 2026-11-04T10:04:58Z 2026-11-04T10:06:00Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T10:04:58Z .*bot-review Skill call"
verdict $? "a cubic-pr record started at the trigger comment, not the Skill call, is a fault" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no such call"
verdict $? "a skill step with no Skill call in the events at all is a fault" "rc $RC: $(cat "$tmp/audit")"

# --- 1b: a resumed fix round recorded under a pipeline entry skill ------------
# A worker resuming an open PR (launched by a plain brief, or by a slash
# command the harness never records as a Skill call) records the catalog's
# in-session prompt step as a skill step targeting execute-task. No point can
# run a pipeline entry skill, so no Skill call can anchor such a record: the
# audit names it unaudited and never sends its writer to supersede a start,
# and the step recorded as its point resolves it passes on its real start.
# sevent <stamp> <session id> [<content JSON>]: one event of that session.
sevent() {
  printf '{"type":"user","timestamp":"%s.500Z","session_id":"%s","message":{"content":%s}}\n' \
    "$1" "$2" "${3:-\"go\"}" >>"$sdir/events.jsonl"
}
FIXCAD='fix-round-cadence|kind: prompt|target: run only the targeted checks|hosting: in-session'
fresh
catalog "$FIXCAD"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-cadence]'
# The original run's session, then a relaunch into the same stream-json
# directory under a new session id, launched by a slash command.
sdir="$tmp/fleet/streamjson/s$n"
mkdir -p "$sdir"
printf '%s\n' "$wt" >"$sdir/cwd"
sevent 2026-11-04T09:00:02 sess-orig
printf '{"type":"assistant","timestamp":"2026-11-04T09:00:03.200Z","session_id":"sess-orig","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"planwright:execute-task"}}]}}\n' >>"$sdir/events.jsonl"
sevent 2026-11-04T14:35:28 sess-relaunch '"<command-message>planwright:execute-task</command-message>\n<command-name>/planwright:execute-task</command-name>"'
sevent 2026-11-04T16:08:21 sess-relaunch
# The resume session that opened the round, in its own directory, launched
# with a plain brief.
n=$((n + 1))
sdir="$tmp/fleet/streamjson/s$n"
mkdir -p "$sdir"
printf '%s\n' "$wt" >"$sdir/cwd"
sevent 2026-11-04T12:33:41 sess-plain
sevent 2026-11-04T12:51:24 sess-plain '[{"type":"tool_result","content":"review requested"}]'
sevent 2026-11-04T13:15:43 sess-plain
fixrec() {
  r=$(sr new-run)
  prec "$r" post-pr fix-round-cadence "run only the targeted checks" passed "$1" 2026-11-04T16:02:10Z
}
# misclaim [<sed expression>...]: rewrite the run's first post-pr record on
# disk, by default into the skill record targeting execute-task that write
# refuses and only an older cache holds.
misclaim() {
  f="$wt/.claude/steps/$r/001-step-post-pr.rec"
  [ $# -gt 0 ] || set -- -e "s/^kind${TAB}.*/kind${TAB}skill/" -e "s/^target${TAB}.*/target${TAB}execute-task/"
  sed "$@" "$f" >"$f.new" || fail "fixture: the rewritten record"
  mv "$f.new" "$f" || fail "fixture: the rewritten record"
}
REMEDY="pipeline entry skill.*in a fresh run, record the step with the kind and target its point resolves"
fixrec 2026-11-04T12:51:24Z
misclaim
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && grep -qx "gap${TAB}post-pr${TAB}unaudited${TAB}fix-round-cadence" "$tmp/audit" \
  && ! grep -q -e "Skill call" -e "supersede" "$tmp/audit"
verdict $? "a record claiming a pipeline entry skill is unaudited, never sent to supersede its start" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
[ "$(grep -c "^gap${TAB}post-pr${TAB}fault${TAB}$r:post-pr:001 fix-round-cadence: target is a $REMEDY" "$tmp/audit")" -eq 1 ] \
  && grep -q "$REMEDY" "$tmp/audit.err"
verdict $? "its fault stays, once, saying how to record such a step truthfully" \
  "$(cat "$tmp/audit" "$tmp/audit.err")"
# A start moved onto the original run's execute-task call satisfies the events
# and still covers nothing.
fixrec 2026-11-04T09:00:03Z
misclaim
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && grep -qx "gap${TAB}post-pr${TAB}unaudited${TAB}fix-round-cadence" "$tmp/audit" \
  && ! grep -q "^gap${TAB}post-pr${TAB}fault" "$tmp/audit" && grep -q "$REMEDY" "$tmp/audit.err"
verdict $? "a start on a real execute-task call leaves the record unaudited, with the remedy" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# An unaudited gap of another cause, beside those older runs' records, is not
# given the pipeline entry remedy.
fixrec 2026-11-04T12:51:24Z
misclaim -e "s/^start${TAB}.*/start${TAB}2026-11-04T13:00:00Z/" -e "s/^end${TAB}.*/end${TAB}2026-11-04T16:02:00Z/"
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && grep -qx "gap${TAB}post-pr${TAB}unaudited${TAB}fix-round-cadence" "$tmp/audit" \
  && ! grep -q "pipeline entry" "$tmp/audit" "$tmp/audit.err"
verdict $? "a record unaudited for its round times is not called a pipeline entry record" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
fixrec 2026-11-04T12:51:24Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit" && ! grep -q "pipeline entry" "$tmp/audit.err"
verdict $? "recorded as its point resolves it, a fresh run's resumed round passes on its real start" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
fixrec 2026-11-04T08:40:07Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T08:40:07Z is before the session first event at 2026-11-04T09:00:02Z"
verdict $? "a start before every session of the worktree is still a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# Beside such a record in the same run, another step's fault keeps the events'
# own detail, and the record's two start faults (off its Skill call, before
# the first event) are told once.
fresh
catalog "$FIXCAD" "$BOT"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-cadence, cubic-pr]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:03 Skill planwright:execute-task
call 2026-11-04T10:05:00 Skill bot-review
r=$(sr new-run)
prec "$r" post-pr fix-round-cadence "run only the targeted checks" passed 2026-11-04T09:58:11Z 2026-11-04T10:03:27Z
misclaim
srec "$r" post-pr cubic-pr bot-review limited 2026-11-04T10:04:58Z 2026-11-04T10:06:00Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "$r:post-pr:002 cubic-pr: start 2026-11-04T10:04:58Z .*bot-review Skill call.*supersede" \
  && faulted post-pr "$r:post-pr:001 fix-round-cadence: target is a pipeline entry skill" \
  && [ "$(grep -c "^gap${TAB}post-pr${TAB}fault" "$tmp/audit")" -eq 2 ]
verdict $? "another step's misdated start beside it keeps its own advice" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- 2: a polish passed or applied has an Agent call in its span --------------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:01:30 Agent
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:01:00Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no Agent tool call between 2026-11-04T10:00:11Z and 2026-11-04T10:01:00Z"
verdict $? "a polish passed with no Agent call inside its span is a fault naming the span" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
call 2026-11-04T10:00:41 Skill polish
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:41Z 2026-11-04T10:02:00Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "an Agent call inside the span passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- 3: a polish passed ended on the head it began on --------------------------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:00:20 Agent
old=$(head_of)
printf 'x\n' >>"$wt/src/a.txt" && git -C "$wt" add -A && git -C "$wt" commit -q -m "fix: moved"
r=$(sr new-run)
if sr write --run "$r" --point convergence --step polish --kind skill --target polish --hosting in-session \
  --backend none --head "$old" --end-head "$(head_of)" --start 2026-11-04T10:00:11Z --end 2026-11-04T10:00:30Z \
  --outcome passed >"$tmp/w.out" 2>&1; then rc=0; else rc=1; fi
[ "$rc" -eq 1 ] && grep -q "applied, not passed" "$tmp/w.out"
verdict $? "write refuses a polish passed whose head moved, naming both heads" "$(cat "$tmp/w.out")"
if sr write --run "$r" --point convergence --step polish-again --kind skill --target planwright:polish --hosting in-session \
  --backend none --head "$old" --end-head "$(head_of)" --start 2026-11-04T10:00:11Z --end 2026-11-04T10:00:30Z \
  --outcome passed >"$tmp/w.out" 2>&1; then rc=0; else rc=1; fi
[ "$rc" -eq 1 ] && grep -q "applied, not passed" "$tmp/w.out"
verdict $? "write refuses a passed polish skill step under another step name on a moved head" "rc $rc: $(cat "$tmp/w.out")"
if sr write --run "$r" --point convergence --step polish-path --kind skill --target /opt/planwright/skills/polish/SKILL.md --hosting in-session \
  --backend none --head "$old" --end-head "$(head_of)" --start 2026-11-04T10:00:11Z --end 2026-11-04T10:00:30Z \
  --outcome passed >"$tmp/w.out" 2>&1; then rc=0; else rc=1; fi
[ "$rc" -eq 1 ] && grep -q "applied, not passed" "$tmp/w.out"
verdict $? "write refuses a passed polish skill step targeting its SKILL.md path on a moved head" "rc $rc: $(cat "$tmp/w.out")"
srec "$r" convergence polish /polish applied 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z "$old" "$(head_of)"
done_at "$r" convergence
forged="$wt/.claude/steps/$r/001-step-convergence.rec"
awk -F '\t' 'BEGIN { OFS = FS } $1 == "outcome" { $2 = "passed" } { print }' "$forged" >"$forged.new" && mv "$forged.new" "$forged"
audit --through convergence --head "$(head_of)"
[ "$RC" -eq 1 ] && faulted convergence "head moved"
verdict $? "the audit faults a polish record that says passed on a moved head" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
grep -q "^gap${TAB}convergence${TAB}unaudited${TAB}polish$" "$tmp/audit"
verdict $? "and the step-record truth check leaves the same step unaudited beside the fault" "$(cat "$tmp/audit")"
# The same record naming a pipeline entry skill: the fault that states a fact
# of the record keeps its text, and only the advice to supersede a start is
# replaced.
sed -e "s/^target${TAB}.*/target${TAB}execute-task/" "$forged" >"$forged.new" && mv "$forged.new" "$forged"
audit --through convergence --head "$(head_of)"
[ "$RC" -eq 1 ] && faulted convergence "$r:convergence:001 polish: polish recorded passed, but the head moved" \
  && faulted convergence "$r:convergence:001 polish: target is a pipeline entry skill" \
  && [ "$(grep -c "^gap${TAB}convergence${TAB}fault" "$tmp/audit")" -eq 2 ]
verdict $? "a pipeline entry record's moved-head fault keeps its own text beside the remedy" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- 4: write refuses an end later than the clock ------------------------------
fresh
catalog "$POLISH"
r=$(sr new-run)
if sr write --run "$r" --point convergence --step polish --kind skill --target polish --hosting in-session \
  --backend none --start 2026-11-04T10:00:11Z --end 2099-01-01T00:00:00Z --outcome applied >"$tmp/w.out" 2>&1; then rc=0; else rc=1; fi
[ "$rc" -eq 1 ] && grep -q "later than the moment of writing" "$tmp/w.out"
verdict $? "write refuses a future --end, naming the clock and the stamp" "$(cat "$tmp/w.out")"

# --- 5: a fix round does not start before the session's first event ------------
fresh
catalog "$FIX"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
session 2026-11-04T10:00:00
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:50:07Z 2026-11-04T10:30:19Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T09:50:07Z is before the session first event at 2026-11-04T10:00:00Z"
verdict $? "a fix-round record starting before the first event is a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r2=$(sr new-run)
prec "$r2" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:50:07Z 2026-11-04T10:30:19Z
done_at "$r2" post-pr
audit --through post-pr
[ "$RC" -eq 0 ]
verdict $? "a fresh run repeating that round with the earlier record's start is allowed" "rc $RC: $(cat "$tmp/audit")"
r3=$(sr new-run)
prec "$r3" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:40:07Z 2026-11-04T10:30:19Z
done_at "$r3" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T09:40:07Z is before the session first event"
verdict $? "a repeat whose start matches no earlier record of the round is still a fault" "rc $RC: $(cat "$tmp/audit")"
fresh
catalog "$FIX"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
session 2026-11-04T10:00:00
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T10:10:07Z 2026-11-04T10:30:19Z
done_at "$r" post-pr
r2=$(sr new-run)
prec "$r2" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T10:10:07Z 2026-11-04T10:30:19Z
done_at "$r2" post-pr
audit --through post-pr
[ "$RC" -eq 0 ]
verdict $? "a repeated round starting after the first event passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
fresh
catalog "$FIX"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
session 2026-11-04T09:00:00
call 2026-11-04T09:10:00 Agent
n=$((n + 1))
session 2026-11-04T10:00:00
call 2026-11-04T10:31:00 Agent
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:50:07Z 2026-11-04T10:30:19Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T09:50:07Z is before the session first event at 2026-11-04T10:00:00Z"
verdict $? "an earlier session in the worktree does not cover a fix round started before its own session" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
fresh
catalog "$FIX"
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
session 2026-11-04T10:00:00
call 2026-11-04T10:31:00 Agent
n=$((n + 1))
session 2026-11-04T10:20:00
call 2026-11-04T10:40:00 Agent
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T10:05:07Z 2026-11-04T10:30:19Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 0 ]
verdict $? "a session opened inside a fix round's span does not fault the round" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- events that cannot be reached are reported, never passed silently ---------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: the session events are not reachable" "$tmp/audit" \
  && grep -q "^audit${TAB}complete${TAB}" "$tmp/audit"
verdict $? "with no session events the audit says it cannot verify the skill record, and a note is not a gap" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
printf '{"type":"user","message":{"content":"go"}}\n' >"$sdir/events.jsonl"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: the session events carry no timestamps" "$tmp/audit"
verdict $? "events carrying no timestamps are unverified, never a false fault or a silent pass" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- the Task tool name counts as an Agent call --------------------------------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:00:20 Task
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a Task tool call inside the span counts as an Agent call" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- a live session's half-written last line does not blind the audit ---------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:00:20 Agent
printf '{"type":"assistant","timestamp":"2026-11-04T10:00:4' >>"$sdir/events.jsonl"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "nearest call at 2026-11-04T10:00:11Z"
verdict $? "the events before a half-written last line are still judged" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- a tool input cannot forge an event row ------------------------------------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:00:12 Skill 'x\ncall\t2026-11-04T10:00:20Z\tAgent\t'
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no Agent tool call between"
verdict $? "a newline and tabs in a Skill input do not forge an Agent call" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- a skill step targeting its SKILL.md path is judged as that skill ----------
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill planwright:polish
call 2026-11-04T10:00:20 Agent
r=$(sr new-run)
srec "$r" convergence polish /opt/planwright/skills/polish/SKILL.md passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a polish record targeting its SKILL.md path matches the polish Skill call" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- a self-review needs an Agent call too; a skipped step needs no call -------
fresh
catalog 'self-review|kind: skill|target: self-review'
config 'steps_convergence: [self-review]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill planwright:self-review
r=$(sr new-run)
srec "$r" convergence self-review self-review passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "self-review: recorded passed, but the session events show no Agent tool call"
verdict $? "a self-review passed with no Agent call in its span is a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r=$(sr new-run)
sr write --run "$r" --point convergence --step self-review --kind skill --target self-review --hosting in-session \
  --backend none --start 2026-11-04T10:00:40Z --end 2026-11-04T10:00:41Z --outcome skipped --skip-code missing \
  >"$tmp/w.out" 2>&1 || fail "fixture: the skipped record: $(cat "$tmp/w.out")"
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ]
verdict $? "a skipped skill step with no Skill call is not a fault" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- only the records that decided a point are judged --------------------------
fresh
catalog "$POLISH" "$BOT"
config 'steps_convergence: [polish]' 'steps_post_pr: [cubic-pr]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill polish
call 2026-11-04T10:00:20 Agent
call 2026-11-04T10:05:07 Skill bot-review
ra=$(sr new-run)
srec "$ra" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$ra" convergence
srec "$ra" post-pr cubic-pr bot-review passed 2026-11-04T10:05:07Z 2026-11-04T10:06:19Z
done_at "$ra" post-pr
rb=$(sr new-run)
srec "$rb" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$rb" convergence
audit --through post-pr
[ "$RC" -eq 0 ]
verdict $? "a superseded record in a run that decided another point is not judged" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- a run is attributed by the worktree it is recorded in ---------------------
# two_worktrees: a fresh A and a second worktree B of it ($wta, $wtb), $wt left at A.
two_worktrees() {
  fresh
  catalog "$POLISH" "$FIX"
  config 'steps_convergence: [polish]'
  wta=$wt
  wtb="$tmp/wtb$n"
  git -C "$wta" worktree add -q -b planwright/flight/review-b "$wtb" || fail "fixture: worktree B"
}
# names_b <command text>: an event of the session in $sdir running that text.
names_b() {
  printf '{"type":"assistant","timestamp":"2026-11-04T10:20:03.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"%s"}}]}}\n' "$1" >>"$sdir/events.jsonl"
}
# One reviewer session launched in worktree A records a review run into
# worktree B (the pull request's own worktree, where an earlier session of its
# author ran). B's audit counts the run; A's, holding no such run, does not.
two_worktrees
# B's author session: launched in B, never saw the review.
wt=$wtb
session 2026-11-04T10:00:00
call 2026-11-04T10:00:05 Skill planwright:execute-task
# The reviewer session: launched in A, reviews B's branch.
wt=$wta
n=$((n + 1))
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:11 Skill planwright:polish
call 2026-11-04T10:30:20 Agent
reviewer_dir=$sdir
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q "^gap${TAB}" "$tmp/audit" && grep -q "^audit${TAB}complete${TAB}" "$tmp/audit"
verdict $? "a review run recorded in B by a session launched in A counts for B's audit" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
wt=$wta
audit --through convergence
[ "$RC" -eq 1 ] && grep -q "^gap${TAB}convergence${TAB}incomplete${TAB}" "$tmp/audit"
verdict $? "and does not count for A's audit, which holds no such run" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# The attribution does not loosen the timing: a start off every Skill call is still a fault.
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:13Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:30:13Z .*polish Skill call.*nearest call at 2026-11-04T10:30:11Z" \
  && ! faulted convergence "no Agent tool call"
verdict $? "a start two seconds off the other session's Skill call is still a fault, and only that one" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# A session that never touched B cannot have written its records.
printf '{"type":"user","timestamp":"2026-11-04T10:20:00.100Z","message":{"content":"go"}}\n' >"$reviewer_dir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:30:11.700Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"polish"}}]}}\n' >>"$reviewer_dir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:30:20.700Z","message":{"content":[{"type":"tool_use","name":"Agent","input":{}}]}}\n' >>"$reviewer_dir/events.jsonl"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no such call"
verdict $? "a session whose events never name B is not counted toward B's records" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# A session naming a longer path that merely starts with B's is not B's either.
sdir=$reviewer_dir
names_b "ls ${wtb}0/src"
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no such call"
verdict $? "nor one naming only a longer path that begins with B's" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# --- what a session that only names B may vouch for ---------------------------
# An Agent call of another session that only names B does not satisfy the span:
# only the session whose Skill call vouched for the start may. A decoy named
# session holding a polish Skill call a second off does not vouch either.
two_worktrees
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:11 Skill planwright:polish
reviewer_dir=$sdir
n=$((n + 1))
session 2026-11-04T10:20:00
names_b "git worktree list: $wtb  abcdef0 [review-b]"
call 2026-11-04T10:30:12 Skill planwright:polish
call 2026-11-04T10:30:20 Agent
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no Agent tool call between 2026-11-04T10:30:11Z and 2026-11-04T10:30:47Z"
verdict $? "another named session's Agent call does not stand in for the reviewer's own" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# The same Agent call inside the reviewer's own session satisfies it.
sdir=$reviewer_dir
call 2026-11-04T10:30:20 Agent
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
verdict $? "the Agent call inside the reviewer's own session satisfies the span" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# Two named sessions calling polish in the same second both vouch for the
# start's Agent calls, though only one of the calls is spent.
for agent_in in first second; do
  two_worktrees
  session 2026-11-04T10:20:00
  names_b "step-record.sh --worktree $wtb list"
  call 2026-11-04T10:30:11 Skill planwright:polish
  [ "$agent_in" != first ] || call 2026-11-04T10:30:20 Agent
  n=$((n + 1))
  session 2026-11-04T10:20:00
  names_b "git worktree list: $wtb  abcdef0 [review-b]"
  call 2026-11-04T10:30:11 Skill planwright:polish
  [ "$agent_in" != second ] || call 2026-11-04T10:30:20 Agent
  wt=$wtb
  r=$(sr new-run)
  srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
  done_at "$r" convergence
  audit --through convergence
  [ "$RC" -eq 0 ] && ! grep -q "^gap" "$tmp/audit"
  verdict $? "an Agent call in the $agent_in of two sessions with a Skill call on the start's second satisfies the span" \
    "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
done

# A named session never sets the fix-round floor: with no session launched in
# B, a fix-round start is unverified, not passed.
two_worktrees
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:11 Skill planwright:polish
wt=$wtb
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:00:07Z 2026-11-04T09:30:19Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 0 ] && grep -q "^note${TAB}post-pr${TAB}unverified${TAB}.*fix-round-1: no session was launched in the worktree" "$tmp/audit"
verdict $? "a fix round with only a named session is unverified, not silently passed" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a fix-round record alone takes no residual scan" "$(cat "$tmp/audit.err")"
# An archive holding no session at all was read; one that is missing was not.
mkdir -p "$tmp/fleet-empty/streamjson"
PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet-empty" audit --through post-pr
grep -q "^note${TAB}post-pr${TAB}unverified${TAB}.*fix-round-1: no session was launched in the worktree" "$tmp/audit" \
  && ! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "an empty archive tells a fix round no session was launched in the worktree" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet-missing" audit --through post-pr
grep -q "^note${TAB}post-pr${TAB}unverified${TAB}.*fix-round-1: the session events are not reachable" "$tmp/audit" \
  && ! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a missing archive tells a fix round its session events are not reachable" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# With no session launched in B, a session that merely names it cannot prove a
# Skill call absent: the start is unverified, not a fault.
two_worktrees
config 'steps_convergence: [polish]'
session 2026-11-04T10:20:00
names_b "git worktree list: $wtb  abcdef0 [review-b]"
call 2026-11-04T10:25:00 Skill planwright:mission-control
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: no session was launched in the worktree" "$tmp/audit"
verdict $? "a hub session naming B with no matching Skill call leaves a skill step unverified, not faulted" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A session that names B but holds no Skill or Agent call at all gives no
# evidence either way: the step is unverified, with that reason.
two_worktrees
session 2026-11-04T10:20:00
names_b "git worktree list: $wtb  abcdef0 [review-b]"
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: no session that names the worktree holds a timestamped Skill or Agent call" "$tmp/audit"
verdict $? "a named session with no Skill or Agent call leaves a skill step unverified, saying so" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# B's own session holds the Skill call and the reviewer session (named) the
# Agent call: the Agent call vouches only for a Skill call of its own session.
two_worktrees
wt=$wtb
session 2026-11-04T10:00:00
call 2026-11-04T10:30:11 Skill planwright:polish
wt=$wta
n=$((n + 1))
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:20 Agent
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "no Agent tool call between"
verdict $? "a named session's Agent call does not vouch for a Skill call of B's own session" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
sdir="$tmp/fleet/streamjson/s$((n - 1))"
call 2026-11-04T10:30:25 Agent
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
verdict $? "while an Agent call of B's own session does" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A named session's Skill call with an Agent call in B's own session passes.
two_worktrees
wt=$wtb
session 2026-11-04T10:00:00
call 2026-11-04T10:30:25 Agent
wt=$wta
n=$((n + 1))
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:11 Skill planwright:polish
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
verdict $? "a named session's Skill call is enough when B's own session holds the Agent call" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A named session that opened earlier does not lower the fix-round floor: the
# fix round starts before B's own session opened, so it faults.
two_worktrees
config 'steps_convergence: []' 'steps_post_pr: [fix-round-1]'
wt=$wtb
session 2026-11-04T10:10:00
wt=$wta
n=$((n + 1))
session 2026-11-04T09:00:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T09:00:05 Skill planwright:mission-control
wt=$wtb
r=$(sr new-run)
prec "$r" post-pr fix-round-1 "fix the review findings" passed 2026-11-04T09:30:07Z 2026-11-04T09:45:19Z
done_at "$r" post-pr
audit --through post-pr
[ "$RC" -eq 1 ] && faulted post-pr "start 2026-11-04T09:30:07Z is before the session first event at 2026-11-04T10:10:00Z"
verdict $? "an earlier named session does not lower the fix-round floor" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# Each way a path ends in an event names it. B has no session of its own, so a
# session not found leaves the step unverified: a note counts as a miss.
two_worktrees
wt=$wtb
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:30:11Z 2026-11-04T10:30:47Z
done_at "$r" convergence
for term in quote slash newline apostrophe semicolon paren; do
  wt=$wta
  session 2026-11-04T10:20:00
  case $term in
    quote) printf '{"type":"assistant","timestamp":"2026-11-04T10:20:03.000Z","message":{"content":[{"type":"tool_use","name":"Read","input":{"cwd":"%s"}}]}}\n' "$wtb" >>"$sdir/events.jsonl" ;;
    slash) names_b "ls $wtb/src" ;;
    newline) names_b "cd $wtb\\npwd" ;;
    apostrophe) names_b "cd '$wtb'" ;;
    semicolon) names_b "cd $wtb; ls" ;;
    paren) names_b "(cd $wtb)" ;;
  esac
  call 2026-11-04T10:30:11 Skill planwright:polish
  call 2026-11-04T10:30:20 Agent
  wt=$wtb
  audit --through convergence
  [ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
  verdict $? "a session naming B ending in a $term counts for B's records" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
done

# --- the audit reads the run's own sessions, never the whole archive ----------
# A shim in front of grep and jq logs every events file either is handed, so a
# session the audit opens shows up even when the read itself fails.
shim="$tmp/shim"
mkdir -p "$shim"
for tool in grep jq; do
  real=$(command -v "$tool") || fail "fixture: no $tool"
  cat >"$shim/$tool" <<EOF
#!/bin/sh
for a in "\$@"; do
  case \$a in */streamjson/*/events.jsonl) printf '%s\n' "\$a" >>"$tmp/reads.log" ;; esac
done
exec "$real" "\$@"
EOF
  chmod +x "$shim/$tool"
done
shimmed_audit() {
  : >"$tmp/reads.log"
  PATH="$shim:$PATH" audit "$@"
}
# archive <count>: retired sessions of other worktrees, last written weeks
# before the run, each naming this worktree's path and unreadable.
archive() {
  i=0
  while [ "$i" -lt "$1" ]; do
    i=$((i + 1))
    d="$tmp/fleet/streamjson/retired$n-$i"
    mkdir -p "$d"
    printf '%s\n' "$tmp/elsewhere$i" >"$d/cwd"
    printf '{"type":"assistant","timestamp":"2026-10-01T09:00:00.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls %s/src"}}]}}\n' "$wt" >"$d/events.jsonl"
    TZ=UTC0 touch -t 202610010900 "$d/events.jsonl" || fail "fixture: the retired session's time"
    # hermetic-exempt: archive_unread's read log detects a touch; the mode only adds a fault where it binds
    chmod 000 "$d/events.jsonl"
  done
}
archive_unread() { ! grep -q '/streamjson/retired' "$tmp/reads.log"; }
# edge <name> <touch -t stamp>: a session launched elsewhere that names this
# worktree's path, last written at the stamp (UTC).
edge() {
  d="$tmp/fleet/streamjson/$1$n"
  mkdir -p "$d"
  printf '%s\n' "$tmp/elsewhere" >"$d/cwd"
  printf '{"type":"assistant","timestamp":"2026-11-04T08:00:00.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls %s/src"}}]}}\n' "$wt" >"$d/events.jsonl"
  TZ=UTC0 touch -t "$2" "$d/events.jsonl" || fail "fixture: the $1 session's time"
}

fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
archive 3
# The bound is an hour before the misdated record's start (10:00:13).
edge bound-before 202611040859.59
edge bound-after 202611040900.30
session 2026-11-04T10:00:00
call 2026-11-04T10:00:11 Skill planwright:polish
call 2026-11-04T10:00:20 Agent
own_dir=$sdir
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
shimmed_audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
verdict $? "beside a retired archive naming the worktree, the run's own session still passes the record" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
grep -qF "$own_dir/events.jsonl" "$tmp/reads.log" && archive_unread
verdict $? "the run's own session is read and no retired session is opened" "$(cat "$tmp/reads.log")"
! grep -q 'residual scan' "$tmp/audit.err" && ! grep -qF "/bound-after$n/" "$tmp/reads.log"
verdict $? "a record its own session already vouches for takes no residual scan" \
  "$(cat "$tmp/audit.err" "$tmp/reads.log")"
call 2026-11-04T10:05:07 Skill planwright:polish
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:05:07Z 2026-11-04T10:05:47Z
done_at "$r" convergence
shimmed_audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "recorded passed, but .*no Agent tool call" && ! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "an Agent-span fault on a start its own session vouches for takes no residual scan" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:13Z 2026-11-04T10:00:47Z
done_at "$r" convergence
shimmed_audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:13Z .*polish Skill call.*nearest call at 2026-11-04T10:00:11Z" \
  && archive_unread
verdict $? "a misdated start keeps its fault, the archive unread" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err" "$tmp/reads.log")"
grep -q '^step-events-audit: residual scan .*niced.*since 2026-11-04T09:00:13Z' "$tmp/audit.err"
verdict $? "a record no named session vouches for takes a residual scan that names itself, its bound and its niceness" \
  "$(cat "$tmp/audit.err")"
grep -qF "/bound-after$n/events.jsonl" "$tmp/reads.log" && ! grep -qF "/bound-before$n/" "$tmp/reads.log"
verdict $? "the scan opens a session written just after its bound and not one written just before" \
  "$(cat "$tmp/reads.log")"
[ "$(grep -cF "$own_dir/events.jsonl" "$tmp/reads.log")" -eq 1 ]
verdict $? "the second judgement reads only the scanned sessions, not the own one again" "$(cat "$tmp/reads.log")"
TZ=UTC0 touch -t 202611040900.13 "$tmp/bound" || fail "fixture: the bound's time"
want=$(find "$tmp/fleet/streamjson" -maxdepth 2 -name events.jsonl -type f -newer "$tmp/bound" ! -path "$own_dir/*" | wc -l)
want=$((want + 0))
grep -q "residual scan (niced) of $want sessions" "$tmp/audit.err"
verdict $? "the scan counts the sessions written since its bound, the worktree's own left out" \
  "want $want: $(cat "$tmp/audit.err")"
notouch="$tmp/notouch"
mkdir -p "$notouch"
printf '#!/bin/sh\nexit 1\n' >"$notouch/touch"
chmod +x "$notouch/touch"
: >"$tmp/reads.log"
PATH="$notouch:$shim:$PATH" audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:13Z .*nearest call at 2026-11-04T10:00:11Z" \
  && grep -q '^step-events-audit: residual scan .*unbounded' "$tmp/audit.err" \
  && grep -qF "/bound-before$n/events.jsonl" "$tmp/reads.log"
verdict $? "a bound that cannot be set as a file time scans the whole archive, says so, and keeps the verdict" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err" "$tmp/reads.log")"
badjq="$tmp/badjq"
mkdir -p "$badjq"
printf '#!/bin/sh\nexit 2\n' >"$badjq/jq"
chmod +x "$badjq/jq"
PATH="$badjq:$PATH" audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*cannot be parsed" "$tmp/audit" \
  && ! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "events jq cannot parse leave the record unverified and send no scan into the archive" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A record naming its session by stream-json name or by harness session id is
# judged against that session with no residual scan.
two_worktrees
archive 3
session 2026-11-04T10:20:00
names_b "step-record.sh --worktree $wtb list"
call 2026-11-04T10:30:11 Skill planwright:polish
call 2026-11-04T10:30:20 Agent
# One call vouches for one record, so each naming form gets a run of its own.
call 2026-11-04T10:32:11 Skill planwright:polish
call 2026-11-04T10:32:20 Agent
printf 'c0ffee00-0000-4000-8000-000000000001\n' >"$sdir/session"
reviewer=${sdir##*/}
# A decoy launched in A, changed since the run began and naming B, that only a
# residual scan reads.
n=$((n + 1))
session 2026-11-04T10:20:00
names_b "ls $wtb/src"
decoy=$sdir
wt=$wtb
for named in "$reviewer 30" "c0ffee00-0000-4000-8000-000000000001 32"; do
  who=${named% *} mi=${named#* }
  r=$(sr new-run)
  sr write --run "$r" --point convergence --step polish --kind skill --target /polish --hosting in-session \
    --backend in-session --session "$who" --start "2026-11-04T10:$mi:11Z" --end "2026-11-04T10:$mi:47Z" --outcome passed \
    >"$tmp/srec.out" 2>&1 || fail "fixture: the named record: $(cat "$tmp/srec.out")"
  done_at "$r" convergence
  shimmed_audit --through convergence
  [ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit"
  verdict $? "a record naming its session ($who) is judged against it and passes" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
  archive_unread && ! grep -qF "$decoy/events.jsonl" "$tmp/reads.log" && ! grep -q 'residual scan' "$tmp/audit.err"
  verdict $? "and no other session is opened for it ($who)" "$(cat "$tmp/reads.log" "$tmp/audit.err")"
done
# A record naming the wrong session still passes on the session that holds its
# call: what the named session leaves unmatched goes to the residual scan.
n=$((n + 1))
wt=$wta
session 2026-11-04T10:20:00
names_b "cd $wtb; ls"
call 2026-11-04T10:40:11 Skill planwright:polish
call 2026-11-04T10:40:20 Agent
holder=$sdir
wt=$wtb
r=$(sr new-run)
sr write --run "$r" --point convergence --step polish --kind skill --target /polish --hosting in-session \
  --backend in-session --session "$reviewer" --start 2026-11-04T10:40:11Z --end 2026-11-04T10:40:47Z --outcome passed \
  >"$tmp/srec.out" 2>&1 || fail "fixture: the misnamed record: $(cat "$tmp/srec.out")"
done_at "$r" convergence
shimmed_audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q -e "^gap" -e "^note" "$tmp/audit" && grep -q 'residual scan' "$tmp/audit.err" \
  && grep -qF "$holder/events.jsonl" "$tmp/reads.log" && archive_unread
verdict $? "a record naming the wrong session passes on the one holding its call, found by the residual scan" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err" "$tmp/reads.log")"
[ "$(grep -cF "$tmp/fleet/streamjson/$reviewer/events.jsonl" "$tmp/reads.log")" \
  -eq "$(grep -cF "$holder/events.jsonl" "$tmp/reads.log")" ]
verdict $? "the scan leaves out the session the record names, read no more than the one it scans" \
  "$(cat "$tmp/reads.log")"
# A session named by a record must still name the worktree, as one found by
# the scan must.
printf '{"type":"user","timestamp":"2026-11-04T10:20:00.100Z","message":{"content":"go"}}\n' >"$tmp/fleet/streamjson/$reviewer/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:30:11.700Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"polish"}}]}}\n' >>"$tmp/fleet/streamjson/$reviewer/events.jsonl"
r=$(sr new-run)
sr write --run "$r" --point convergence --step polish --kind skill --target /polish --hosting in-session \
  --backend in-session --session "$reviewer" --start 2026-11-04T10:30:11Z --end 2026-11-04T10:30:47Z --outcome passed \
  >"$tmp/srec.out" 2>&1 || fail "fixture: the named record: $(cat "$tmp/srec.out")"
done_at "$r" convergence
shimmed_audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: " "$tmp/audit" && archive_unread \
  && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a named session whose events never name the worktree does not vouch for its records" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err" "$tmp/reads.log")"
# A record naming a session the archive does not hold takes the residual scan.
r=$(sr new-run)
sr write --run "$r" --point convergence --step polish --kind skill --target /polish --hosting in-session \
  --backend in-session --session gone-0001 --start 2026-11-04T10:30:11Z --end 2026-11-04T10:30:47Z --outcome passed \
  >"$tmp/srec.out" 2>&1 || fail "fixture: the record naming a gone session: $(cat "$tmp/srec.out")"
done_at "$r" convergence
shimmed_audit --through convergence
grep -q 'residual scan' "$tmp/audit.err" && grep -qF "$decoy/events.jsonl" "$tmp/reads.log" && archive_unread
verdict $? "a record naming a session the archive does not hold takes the residual scan" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err" "$tmp/reads.log")"
PATH="$badjq:$PATH" audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: the session events cannot be parsed" "$tmp/audit" \
  && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "scanned sessions jq cannot parse leave the record unverified as unparsed, not unreachable" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
# Every tool on PATH but jq.
nojq="$tmp/nojq"
mkdir -p "$nojq"
old_ifs=$IFS
IFS=:
for p in $PATH; do
  [ ! -d "$p" ] || ln -s "$p"/* "$nojq"/ >"$tmp/ln.err" 2>&1
done
IFS=$old_ifs
rm -f "$nojq/jq"
PATH="$nojq" audit --through convergence
[ "$RC" -eq 0 ] && grep -q "^note${TAB}convergence${TAB}unverified${TAB}.*polish: jq is not installed" "$tmp/audit" \
  && ! grep -q 'residual scan' "$tmp/audit.err"
verdict $? "without jq a record no own or named session holds is told so, and no scan runs" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A scanned session jq reads only partway adds none of its rows.
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T10:00:00
call 2026-11-04T10:00:05 Skill planwright:execute-task
pdir="$tmp/fleet/streamjson/partial$n"
mkdir -p "$pdir"
printf '%s\n' "$tmp/elsewhere" >"$pdir/cwd"
printf '{"type":"assistant","timestamp":"2026-11-04T10:00:03.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls %s/src"}}]}}\n' "$wt" >"$pdir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:00:11.700Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"planwright:polish"}}]}}\n' >>"$pdir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:00:20.700Z","message":{"content":[{"type":"tool_use","name":"Agent","input":{}}]}}\n' >>"$pdir/events.jsonl"
r=$(sr new-run)
srec "$r" convergence polish /polish passed 2026-11-04T10:00:11Z 2026-11-04T10:00:47Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a session elsewhere holding the call passes the record through the scan" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
halfjq="$tmp/halfjq"
mkdir -p "$halfjq"
realjq=$(command -v jq) || fail "fixture: no jq"
cat >"$halfjq/jq" <<EOF
#!/bin/sh
"$realjq" "\$@"
st=\$?
for a in "\$@"; do case \$a in "$pdir/events.jsonl") exit 3 ;; esac; done
exit \$st
EOF
chmod +x "$halfjq/jq"
PATH="$halfjq:$PATH" audit --through convergence
[ "$RC" -eq 1 ] && faulted convergence "start 2026-11-04T10:00:11Z is not the second" && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "the rows a failed read of a scanned session printed are not judged" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A begin-stamped start whose nearest own call another record already spent
# takes the residual scan, where its own nearer call vouches for it.
beg_fresh
r=$(sr new-run)
brec "$r" 2026-11-04T10:00:19Z
vdir="$tmp/fleet/streamjson/vouch$n"
mkdir -p "$vdir"
printf '%s\n' "$tmp/elsewhere" >"$vdir/cwd"
printf '{"type":"assistant","timestamp":"2026-11-04T10:02:50.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls %s/src"}}]}}\n' "$wt" >"$vdir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:03:00.700Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"planwright:polish"}}]}}\n' >>"$vdir/events.jsonl"
r=$(sr new-run)
brec "$r" 2026-11-04T10:03:05Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q 'already vouched' "$tmp/audit" && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a begin-stamped start whose nearest own call is spent is vouched by a nearer call the scan finds" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

# A begin-stamped start whose own call's session shows no Agent call in its
# span takes the residual scan, where a nearer call's session holds one.
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
session 2026-11-04T09:59:00
call 2026-11-04T10:00:00 Skill planwright:polish
adir="$tmp/fleet/streamjson/agents$n"
mkdir -p "$adir"
printf '%s\n' "$tmp/elsewhere" >"$adir/cwd"
printf '{"type":"assistant","timestamp":"2026-11-04T10:02:50.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls %s/src"}}]}}\n' "$wt" >"$adir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:03:00.700Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"planwright:polish"}}]}}\n' >>"$adir/events.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:04:00.700Z","message":{"content":[{"type":"tool_use","name":"Agent","input":{}}]}}\n' >>"$adir/events.jsonl"
r=$(sr new-run)
brec "$r" 2026-11-04T10:03:05Z
done_at "$r" convergence
audit --through convergence
[ "$RC" -eq 0 ] && ! grep -q 'no Agent tool call' "$tmp/audit" && grep -q 'residual scan' "$tmp/audit.err"
verdict $? "a begin-stamped start's Agent-span fault takes the scan, where a nearer call's session holds the Agent call" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

if [ "$failures" -gt 0 ]; then
  printf '%s failure(s)\n' "$failures" >&2
  exit 1
fi
echo "All step-run audit-events tests passed."
