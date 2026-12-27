#!/bin/bash
# Tests for scripts/flight-dispatch.sh as a caller of the core's launch rules
# (core-rewrite REQ-G1.16): a flight that names no goal and states no reason is
# refused before anything is placed, and the words of a reason reach nothing
# the flight can publish.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2154 # c, tmp, RC, OUT and ERR come from the fixture
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/flight-dispatch-fixture.sh
. "$here/lib/flight-dispatch-fixture.sh"
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

new_case
for bad in "--goal No" "--reason -"; do
  # shellcheck disable=SC2086 # a flag and its value
  run dispatch readme-typo --backend print --ask-file "$c/ask.txt" --grounds-file "$c/grounds.txt" --repo-root "$c/primary" $bad
  case $RC:$ERR in 2:*"${bad%% *} takes "*) ;; *) fail "$bad: exit $RC: $ERR" ;; esac
done
[ "$(flight_branches):$(briefs)" = 0:0 ] || fail "a refused argument placed a flight"

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); the flights were not judged"
  finish test-flight-dispatch-rules
  exit
}

rules_installed "$tmp/install" || fail "fixture: the core was not installed"

# placed <print|tmux> [<args>...]: one flight from the case's checkout.
placed() {
  p_backend=$1
  shift
  run dispatch readme-typo --backend "$p_backend" --ask-file "$c/ask.txt" --grounds-file "$c/grounds.txt" --repo-root "$c/primary" "$@"
}

# Switched off, a flight is recorded once it is placed, and a declined one asks
# the core nothing.
export PLANWRIGHT_CORE_STORE="$tmp/store-off"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
recorded() { grep -q "$1" "$PLANWRIGHT_CORE_STORE/decisions.jsonl" 2>/dev/null; }
mkdir -p "$c/primary/.claude"
printf 'max_parallel_units: 0\n' >"$c/primary/.claude/planwright.local.yml"
placed print --reason "walrus one"
[ "$RC" = 3 ] || fail "with no slot: exit $RC, want 3: $ERR"
rm "$c/primary/.claude/planwright.local.yml"
placed print --reason "walrus two"
[ "$RC" = 0 ] || fail "off: exit $RC: $ERR"
poll_until --what "the flight's record" -- recorded "walrus two" || fail "off: a placed flight is on no record"
! recorded "walrus one" || fail "a declined flight is on record"

# One whose worker dies as it starts is none. The tree is this one, but for a
# worktree primitive that places the flight and says so of its worker.
mkdir "$tmp/tree"
for f in "$ROOT"/*; do ln -s "$f" "$tmp/tree/${f##*/}"; done
rm "$tmp/tree/scripts" "$tmp/tree/config"
cp -R "$ROOT/scripts" "$ROOT/config" "$tmp/tree/"
mv "$tmp/tree/scripts/fleet-dispatch-worktree.sh" "$tmp/tree/scripts/worktree-real.sh"
cat >"$tmp/tree/scripts/fleet-dispatch-worktree.sh" <<'EOF'
#!/bin/sh
case $1 in
  confirm)
    printf 'confirm\treason\tthe fixture ended it\n'
    exit 16
    ;;
esac
flight='' root=''
while [ $# -gt 0 ]; do
  case $1 in
    --flight) flight=$2 ;;
    --repo-root) root=$2 ;;
  esac
  shift
done
/bin/sh "${0%/*}/worktree-real.sh" dispatch --flight "$flight" --no-attach --repo-root "$root" || exit
printf 'launch\tsession\tfixture\nlaunch\tsince\t1\nlaunch\ttoken\tt\n'
EOF
was=$SCRIPT
SCRIPT="$tmp/tree/scripts/flight-dispatch.sh"
placed tmux --reason "walrus five"
SCRIPT=$was
[ "$RC" = 5 ] || fail "a flight whose worker dies as it starts: exit $RC, want 5: $ERR"
placed print --reason "walrus six"
[ "$RC" = 0 ] || fail "off, the next flight: exit $RC: $ERR"
poll_until --what "the next flight's record" -- recorded "walrus six" || fail "off: the next flight is on no record"
! recorded "walrus five" || fail "a flight whose worker died as it started is on record"

new_case
rules_live "$c/fleet" "$tmp/store"
rules_goals "$tmp/goals" fast-ci
mkdir -p "$c/primary/.claude"
printf 'max_parallel_units: 0\n' >"$c/primary/.claude/planwright.local.yml"
placed print --reason "walrus three"
[ "$RC" = 3 ] || fail "live, with no slot: exit $RC, want 3: $ERR"
rm "$c/primary/.claude/planwright.local.yml"
! recorded "walrus three" || fail "live: a declined flight is on record"

placed print
[ "$RC" = 6 ] || fail "a flight with neither: exit $RC, want 6: $ERR"
case $ERR in *"held by purpose: it names no goal and states no reason; goals on the list: fast-ci"*"nothing was placed"*) ;; *) fail "a flight with neither says: $ERR" ;; esac
[ "$(flight_branches):$(briefs)" = 0:0 ] || fail "a refused flight left $(flight_branches) branches and $(briefs) briefs"

placed tmux --attach-dry-run
[ "$RC" = 6 ] || fail "a dry run with neither: exit $RC, want 6: $ERR"
[ "$(flight_branches):$(briefs)" = 0:0 ] || fail "a refused dry run left something placed"

was=$PLANWRIGHT_CORE_STORE
export PLANWRIGHT_CORE_STORE="$c/ask.txt"
placed print --goal fast-ci
[ "$RC" = 6 ] || fail "a flight whose purpose cannot be recorded: exit $RC, want 6: $ERR"
[ "$(flight_branches):$(briefs)" = 0:0 ] || fail "an unrecorded flight was placed"
export PLANWRIGHT_CORE_STORE=$was

GH_STUB_LOG="$tmp/gh.log"
export GH_STUB_LOG
: >"$GH_STUB_LOG"
placed print --reason "zebra crossing"
[ "$RC" = 0 ] || fail "a flight that states a reason: exit $RC: $ERR"
[ "$(flight_branches):$(briefs)" = 1:1 ] || fail "the flight was not placed"
grep -q zebra "$PLANWRIGHT_CORE_STORE/decisions.jsonl" || fail "the reason was not written to the decision log"
found=$(grep -rl zebra "$c" "$GH_STUB_LOG" 2>/dev/null)
[ -z "$found" ] || fail "the reason's words are in $found"
case $OUT in *zebra*) fail "the reason's words are in the report" ;; esac

# A signed plan's task is no flight's.
export PLANWRIGHT_DISPATCH_FETCH_TTL=0
if ! rules_plan "$c/primary" demo || ! git -C "$c/primary" push -q "$c/origin.git" HEAD:refs/heads/main; then
  fail "fixture: the plan was not laid"
fi
kept=$(cat "$c/ask.txt")
printf '/execute-task demo 1\n' >"$c/ask.txt"
placed print --reason why
[ "$RC" = 6 ] || fail "a flight that would start a signed task: exit $RC, want 6: $ERR"
case $ERR in *"held by signed task: demo task 1 is unfinished and was not dispatched for planwright/flight/"*) ;; *) fail "a flight for a signed task says: $ERR" ;; esac
[ "$(flight_branches):$(briefs)" = 1:1 ] || fail "a flight for a signed task was placed"
printf '%s\n' "$kept" >"$c/ask.txt"

# One the count could not let through before the lock is judged once it does.
lockhome="$c/primary/.git/planwright-flight"
PLANWRIGHT_FLEET_STATE_DIR=$lockhome "$STATE" lock || fail "fixture: could not take the flight lock"
: >"$tmp/no-list"
(
  export PATH="$tmp/wlbin:$PATH" WTLIST_FAIL_FLAG="$tmp/no-list"
  placed print
  printf '%s %s\n' "$RC" "$ERR" >"$tmp/waited"
) &
waiting=$!
poll_until --what "the count before the lock" -- test -s "$tmp/no-list.log" || fail "fixture: nothing was counted before the lock"
rm "$tmp/no-list"
PLANWRIGHT_FLEET_STATE_DIR=$lockhome "$STATE" unlock
wait "$waiting"
case $(cat "$tmp/waited") in "6 "*"held by purpose: it names no goal and states no reason"*) ;; *) fail "judged under the lock: $(cat "$tmp/waited")" ;; esac

# A flight dispatched by a session takes what that session is for.
mkdir -p "$c/fleet/mission-control/sessions"
printf '%s\n' "format${TAB}1" "name${TAB}mc-alpha-worker-1" "state${TAB}launched" "program${TAB}alpha" "kind${TAB}tower" "goal${TAB}fast-ci" \
  >"$c/fleet/mission-control/sessions/mc-alpha-worker-1"
PLANWRIGHT_SESSION_HANDLE=mc-alpha-worker-1 placed print
[ "$RC" = 0 ] || fail "a flight from a session with a goal: exit $RC: $ERR"
[ "$(flight_branches)" = 2 ] || fail "the second flight was not placed"

finish test-flight-dispatch-rules
