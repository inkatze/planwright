#!/bin/bash
# Tests for several /orchestrate steps of one plan, each launched as its own
# orchestrator session under the scope <spec>:task-<id>: a step starts beside
# a registered one and after a retired one, reads nothing that names an
# earlier step as itself, and list, wait, adopt, prompts, answers and retire
# reach the step they name. A repeated step is refused while registered, and
# once retired finds its unit's worker name still held. What a session concludes
# from what it reads is its own judgement, which no case covers.
#
# The shared fixture is tests/lib/mc-launch-fixture.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
export PLANWRIGHT_USAGE_MIRROR=""
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
LAUNCH="$repo_root/scripts/mission-control-launch.sh"
# shellcheck source=tests/lib/mc-launch-fixture.sh
. "$here/lib/mc-launch-fixture.sh"

reg="$fleet/mission-control/sessions"

# The CLI here also asks for a permission when its record directory holds an
# `ask` file naming the request id: it then records each stdin line and stays
# up until an answer arrives.
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
IFS= read -r line || line=''
printf '%s\n' "$line" >"$SHIM_RECORD_DIR/stdin"
[ -s "$SHIM_RECORD_DIR/ask" ] || exit 0
# A session's guard hook beats before any tool call; without it the rung
# stops the session.
[ -z "${PLANWRIGHT_HOOK_HEARTBEAT:-}" ] || : >"$PLANWRIGHT_HOOK_HEARTBEAT"
printf '{"type":"control_request","request_id":"%s","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/x/y.txt","content":"x"},"tool_use_id":"t1"}}\n' \
  "$(cat "$SHIM_RECORD_DIR/ask")"
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$SHIM_RECORD_DIR/answers"
  case $line in *control_response*) exit 0 ;; esac
done
SHIM

# step <record dir> <scope> <brief text> — launch one orchestrator step. Sets
# RC, OUT, ERR and NAME.
step() {
  mkdir -p "$tmp/$1"
  printf '/planwright:orchestrate demo\n\n%s\n' "$3" >"$tmp/$1/brief.md"
  SHIM_RECORD_DIR="$tmp/$1" ml launch --program alpha --kind orchestrator --scope "$2" --brief "$tmp/$1/brief.md"
  NAME=$(field name)
}
launch_line() { tail -n 1 "$fleet/mission-control/launch/$1/brief.md"; }

# dispatch_from <orchestrator> <task scope> — launch and adopt the unit's
# worker under the name the launcher plans, as /orchestrate's meta step does. A
# refused plan ends it here; the meta step goes on with no owner. Sets WORKER
# and RC.
dispatch_from() {
  ml adopt "$1" --scope "$2" --plan
  WORKER=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "adopt" && $2 == "name" { print $3 }')
  [ "$RC" = 0 ] || return 0
  mkdir -p "$tmp/wt-$WORKER" "$tmp/rec-$WORKER"
  SHIM_RECORD_DIR="$tmp/rec-$WORKER" sj "$1" mission-control:alpha launch "$WORKER" "$2" \
    --prompt-file "$tmp/brief.md" --cwd "$tmp/wt-$WORKER"
  [ "$RC" = 0 ] || return 0
  ml adopt "$1" --scope "$2"
}
parent_of() { cat "$fleet/streamjson/$1/parent" 2>/dev/null; }
# asked <name> — until the session's request is journaled (bounded).
asked() {
  n=0
  while ! grep -q "${TAB}pending" "$fleet/streamjson/$1/journal" 2>/dev/null && [ "$n" -lt 100 ]; do
    sleep 0.1
    n=$((n + 1))
  done
  grep -q "${TAB}pending" "$fleet/streamjson/$1/journal" 2>/dev/null
}

# ---------------------------------------------------------------------------
# The next step starts while the first is registered.
# ---------------------------------------------------------------------------
req1=aaaa1111-bbbb-cccc-dddd-eeee00000001
req2=aaaa1111-bbbb-cccc-dddd-eeee00000002
mkdir -p "$tmp/s1" "$tmp/s2"
printf '%s\n' "$req1" >"$tmp/s1/ask"
printf '%s\n' "$req2" >"$tmp/s2/ask"
step s1 demo:task-1 "Dispatch task 1."
[ "$RC" = 0 ] || fail "the first step's launch exited $RC: $ERR"
first=$NAME
step s2 demo:task-2 "Dispatch task 2."
[ "$RC" = 0 ] && ok "a second step starts while the first is registered" \
  || fail "the second step was refused (exit $RC): $ERR"
second=$NAME
[ -n "$second" ] && [ "$second" != "$first" ] && ok "each step has a name of its own" \
  || fail "the two steps are named '$first' and '$second'"

# ---------------------------------------------------------------------------
# list, adopt, wait, prompts, answers and retire reach the step they name.
# ---------------------------------------------------------------------------
dispatch_from "$first" demo:task-1
[ "$RC" = 0 ] || fail "the first step's dispatch exited $RC: $ERR"
worker1=$WORKER
dispatch_from "$second" demo:task-2
[ "$RC" = 0 ] || fail "the second step's dispatch exited $RC: $ERR"
worker2=$WORKER
[ "$(parent_of "$worker1")" = "$first" ] && [ "$(parent_of "$worker2")" = "$second" ] \
  && ok "each step's worker is adopted under the step that dispatched it" \
  || fail "the workers record parents '$(parent_of "$worker1")' and '$(parent_of "$worker2")', not $first and $second"

ml list
listed=$(printf '%s\n' "$OUT" | cut -f1-4 | sort)
want=$(printf '%s\talpha\t%s\t%s\n' "$first" orchestrator demo:task-1 "$second" orchestrator demo:task-2 \
  "$worker1" worker demo:task-1 "$worker2" worker demo:task-2 | sort)
[ "$listed" = "$want" ] && ok "list shows both steps and both workers" || fail "list shows: $listed"

ml wait "$first" --on ci
if [ "$RC" = 0 ] && grep -q "^waiting${TAB}ci" "$reg/$first" && ! grep -q "^waiting${TAB}ci" "$reg/$second"; then
  ok "wait marks the step it names and not the other"
else
  fail "wait exited $RC; rows: $(cat "$reg/$first") / $(cat "$reg/$second")"
fi
ml unwait "$first"
[ "$RC" = 0 ] || fail "unwait exited $RC: $ERR"

asked "$first" && asked "$second" || fail "the steps' permission requests were never journaled"
mcn=mc-alpha-mission-control-00000000aa
mkdir -p "$fleet/streamjson/$mcn"
printf 'format\t1\nname\t%s\nstate\tlaunched\nprogram\talpha\nkind\tmission-control\nscope\tx\nbackend\tstream-json\nhandle\t%s\nlaunched\t1\n' \
  "$mcn" "$mcn" >"$reg/$mcn"
printf '%s\n' "$$" >"$fleet/streamjson/$mcn/worker.pid"
(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_PROGRAM=alpha /bin/bash "$repo_root/scripts/mc-keeper.sh" watch >"$tmp/watch.out" 2>"$tmp/watch.err")
mc_run mc-event.sh list --program alpha
events=$OUT
case "$events" in
  *"$first $req1"*) ok "the first step's prompt reaches its program under its own name" ;;
  *) fail "the first step's prompt was not raised: $events $(cat "$tmp/watch.err")" ;;
esac
case "$events" in
  *"$second $req2"*) ok "the second step's prompt reaches its program under its own name" ;;
  *) fail "the second step's prompt was not raised: $events" ;;
esac
rm -rf "${reg:?}/$mcn" "${fleet:?}/streamjson/$mcn"

sj '' mission-control:alpha answer "$second" "$req1" --allow
[ "$RC" = 3 ] && ok "the first step's request cannot be answered through the second" || fail "a crossed answer exited $RC: $ERR"
sj '' mission-control:alpha answer "$first" "$req1" --allow
if [ "$RC" = 0 ] && wait_for "$tmp/s1/answers" && grep -q "$req1" "$tmp/s1/answers" && [ ! -e "$tmp/s2/answers" ]; then
  ok "an answer reaches the step it names and not the other"
else
  fail "answering the first step exited $RC: $ERR"
fi
wait_done "$first"

ml retire "$first"
if [ "$RC" = 0 ] && [ ! -e "$reg/$first" ] && [ -f "$reg/$second" ] \
  && kill -0 "$(cat "$fleet/streamjson/$second/worker.pid")" 2>/dev/null; then
  ok "retiring the first step leaves the second registered and running"
else
  fail "retiring the first step exited $RC: $OUT $ERR"
fi
sj '' mission-control:alpha answer "$second" "$req2" --allow
[ "$RC" = 0 ] && wait_for "$tmp/s2/answers" && grep -q "$req2" "$tmp/s2/answers" \
  && ok "the second step's prompt is still answered after that" || fail "answering the second step exited $RC: $ERR"
wait_done "$second"

# ---------------------------------------------------------------------------
# The next step starts once an earlier one is retired, and reads nothing that
# names an earlier step as itself.
# ---------------------------------------------------------------------------
step s3 demo:task-3 "Dispatch task 3."
[ "$RC" = 0 ] && ok "a step starts once an earlier one is retired" || fail "the third step was refused (exit $RC): $ERR"
third=$NAME
[ -n "$third" ] && [ "$third" != "$first" ] && ok "it does not take the retired step's name" \
  || fail "the third step's session has the retired one's name, $first"
[ "$(parent_of "$worker1")" = "$first" ] && [ "$(parent_of "$worker1")" != "$third" ] \
  && ok "the retired step's worker does not name the new session as its parent" \
  || fail "the retired step's worker names '$(parent_of "$worker1")' as its parent; the new session is $third"
case $(launch_line "$third") in
  *"$third (kind orchestrator, scope demo:task-3, program alpha)"*) ok "the new brief says which step it is" ;;
  *) fail "the third step's brief ends: $(launch_line "$third")" ;;
esac
wait_done "$third"

# ---------------------------------------------------------------------------
# A true repeat: the same step launched twice.
# ---------------------------------------------------------------------------
step s2-again demo:task-2 "Dispatch task 2."
if [ "$RC" = 3 ] && [ ! -e "$tmp/s2-again/stdin" ]; then
  ok "a registered step launched again is refused and starts nothing (exit 3)"
else
  fail "a repeat of a registered step exited $RC: $ERR"
fi
case $ERR in
  *"$second is held by a registered session; retire it before launching again"*'<spec>:task-<id>'*) fail "a task-scoped repeat was told to name its task: $ERR" ;;
  *"$second is held by a registered session; retire it before launching again"*) ok "its refusal names the session that holds the step" ;;
  *) fail "the repeat's refusal reads: $ERR" ;;
esac
step s1-again demo:task-1 "Dispatch task 1."
[ "$RC" = 0 ] && [ "$NAME" = "$first" ] && ok "a retired step launched again comes back under its own name" \
  || fail "a repeat of a retired step exited $RC as '$NAME': $ERR"
wait_done "$first"
[ "$(parent_of "$worker1")" = "$NAME" ] && ok "it finds its own earlier dispatch, recorded under its name" \
  || fail "the repeat is $NAME; its worker records '$(parent_of "$worker1")'"
dispatch_from "$first" demo:task-1
[ "$RC" = 3 ] && ok "its unit's worker is still held, so no second one is planned (exit 3)" \
  || fail "the repeat's dispatch plan exited $RC: $OUT $ERR"

# ---------------------------------------------------------------------------
# The plan's name alone names one session, and the refusal says so.
# ---------------------------------------------------------------------------
step plan demo "Dispatch the next task."
[ "$RC" = 0 ] || fail "a launch under the plan's name exited $RC: $ERR"
plan=$NAME
wait_done "$plan"
step plan-again demo "Dispatch the next task."
if [ "$RC" = 3 ] && [ ! -e "$tmp/plan-again/stdin" ]; then
  ok "a second launch under the plan's name is refused (exit 3)"
else
  fail "a second launch under the plan's name exited $RC: $ERR"
fi
case $ERR in
  *"$plan is held by a registered session; retire it before launching again"*'--scope <spec>:task-<id>'*) ok "the refusal says how to name another step of the plan" ;;
  *) fail "the refusal does not say how to name another step: $ERR" ;;
esac
SHIM_RECORD_DIR=$tmp ml launch --program alpha --kind tower --scope demo --brief "$tmp/brief.md"
tower=$(field name)
wait_done "$tower"
SHIM_RECORD_DIR=$tmp ml launch --program alpha --kind tower --scope demo --brief "$tmp/brief.md"
case $RC:$ERR in
  3:*'<spec>:task-<id>'*) fail "another kind's refusal suggests a step scope: $ERR" ;;
  3:*"the session name $tower is held by a registered session; retire it before launching again") ok "another kind's refusal is unchanged" ;;
  *) fail "a second tower launch exited $RC: $ERR" ;;
esac

# The scope and the brief are the caller's to write, so what it reads must say
# how.
help=$(/bin/sh "$LAUNCH" --help | tr '\n' ' ' | tr -s ' ')
case $help in
  *'one step of a plan'*'--scope <spec>:task-<id>'*'its brief says which one to dispatch'*) ok "the help says how to name one step of a plan, and that its brief names the task" ;;
  *) fail "the help does not say how to name one step of a plan and its task" ;;
esac
skill=$(awk '/^- \*\*Launch\*\* every session/ { on = 1; print; next } on && /^- \*\*/ { exit } on' \
  "$repo_root/skills/mission-control/SKILL.md" | tr '\n' ' ' | tr -s ' ')
case $skill in
  *'/orchestrate'*'<spec>:task-<id>'*'brief naming that task'*) ok "the mission-control skill launches a step under its task's scope, with a brief naming it" ;;
  *) fail "the mission-control skill's Launch rule does not name a step's scope and brief: $skill" ;;
esac

for n in "$first" "$second" "$third" "$plan" "$tower" "$worker1" "$worker2"; do
  ml retire "$n"
  [ "$RC" = 0 ] || fail "retiring $n exited $RC: $OUT $ERR"
done
ml list
[ -z "$OUT" ] && ok "every session is retired by its own name" || fail "sessions are left: $OUT"

if [ "$failures" -ne 0 ]; then
  printf 'test-mission-control-launch-step: %s failure(s)\n' "$failures" >&2
  exit 1
fi
echo "test-mission-control-launch-step: all passed"
