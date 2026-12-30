#!/bin/bash
# Tests for scripts/offload-dispatch.sh as a caller of the core's launch rules
# (core-rewrite REQ-G1.16): a dispatch under the worker profile, or under none,
# names a goal or states a reason, or takes one, and is refused before a window
# opens or a launch command is printed.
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
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}
ok() { printf 'ok: %s\n' "$1"; }
TAB=$(printf '\t')

tmp=$(mktemp -d "${TMPDIR:-/tmp}/offload-rules.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
fleet="$tmp/fleet"
reg="$fleet/mission-control/sessions"
mkdir -p "$tmp/bin" "$tmp/work" "$tmp/adopter" "$reg"
cp "$repo_root/config/defaults.yml" "$tmp/defaults.yml" || exit 1
printf 'Summarize the release notes\n' >"$tmp/petition.txt"

# The window's stub keeps the records of launches there are when it opens.
cat >"$tmp/bin/tmux" <<'STUB'
#!/bin/sh
case $1 in
  new-window)
    echo opened >>"$TMUX_LOG"
    grep launch-purpose "$PLANWRIGHT_CORE_STORE/decisions.jsonl" >"$TMUX_LOG.recorded" 2>/dev/null
    echo '@7'
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/tmux"
export TMUX_LOG="$tmp/tmux.log"

# offload <backend> [<args>...]: one dispatch from a directory in no
# repository. Sets RC, OUT, ERR.
offload() {
  o_backend=$1
  shift
  : >"$TMUX_LOG"
  OUT=$(cd "${o_from:-$tmp/work}" && env PATH="$tmp/bin:$PATH" PLANWRIGHT_FLEET_STATE_DIR="$fleet" \
    PLANWRIGHT_CONFIG_DEFAULTS="$tmp/defaults.yml" PLANWRIGHT_ADOPTER_OVERLAY="$tmp/adopter" \
    PLANWRIGHT_REPO_ROOT=none PLANWRIGHT_LOCAL_CONFIG='' CLAUDE_DIR="$tmp/claude" \
    /bin/sh "$repo_root/scripts/offload-dispatch.sh" dispatch "$o_backend" "$tmp/petition.txt" "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}
opened() { [ "$RC" = 0 ] && [ -s "$TMUX_LOG" ]; }

offload print --goal No
[ "$RC" = 2 ] && [ -z "$OUT" ] && case $ERR in *"--goal takes "*) true ;; *) false ;; esac && ok "a goal no list can hold is a usage error" || fail "a bad goal: exit $RC: $ERR"
offload tmux
opened && ok "never live here: a dispatch with neither starts" || fail "never live: exit $RC: $ERR"

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); the dispatches were not judged"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}
rules_installed "$tmp/install" || fail "fixture: the core was not installed"
export PLANWRIGHT_CORE_STORE="$tmp/store-off"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
recorded() { grep -q "$1" "$PLANWRIGHT_CORE_STORE/decisions.jsonl" 2>/dev/null; }
for rung in tmux print; do
  offload "$rung" --reason "walrus $rung"
  [ "$RC" = 0 ] && poll_until --what "the dispatch's record" -- recorded "walrus $rung" \
    && ok "switched off: a dispatch on the $rung rung starts, and is recorded then" || fail "off, $rung: exit $RC: $ERR"
done
rules_live "$fleet" "$tmp/store"
rules_goals "$tmp/goals" fast-ci

offload tmux
[ "$RC" = 7 ] && [ ! -s "$TMUX_LOG" ] && ok "a dispatch with neither is refused before a window opens" || fail "neither: exit $RC: $ERR"
case $ERR in *"held by purpose: it names no goal and states no reason; goals on the list: fast-ci"*) ok "with the core's message" ;; *) fail "neither: $ERR" ;; esac
offload print
[ "$RC" = 7 ] && [ -z "$OUT" ] && ok "and on the print rung no launch command is printed" || fail "print: exit $RC: $OUT"

offload tmux --profile worker --name mc-alpha-worker-1 --goal fast-ci
opened && ok "a worker that names a goal is dispatched" || fail "a goal: exit $RC: $ERR"
# A purpose's record says that the launch has one of its own.
purposes=$(grep -c '\\"listed\\":true' "$TMUX_LOG.recorded")
launches=$(grep -vc '\\"listed\\":true' "$TMUX_LOG.recorded")
[ "$purposes" = 1 ] && ok "its purpose recorded first" || fail "the window opened with $purposes purposes recorded: $(cat "$TMUX_LOG.recorded")"
[ "$launches" = 1 ] && ok "and the launch itself, once" || fail "the window opened with $launches launches recorded: $(cat "$TMUX_LOG.recorded")"
for kind in tower mission-control; do
  offload tmux --profile "$kind"
  opened && ok "a $kind is not asked" || fail "$kind: exit $RC: $ERR"
done
coreless() { PLANWRIGHT_CORE_HOME="$tmp/no-core" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/no-release" offload "$@"; }
coreless tmux
[ "$RC" = 7 ] && ok "with no core a dispatch is refused" || fail "with no core a dispatch went on: exit $RC: $ERR"
coreless tmux --profile mission-control
opened && ok "a mission control, which the launcher asks nothing of, needs no core here either" || fail "a mission control with no core: exit $RC: $ERR"
offload tmux --profile worker --name mc-alpha-worker-1
opened && ok "a relaunch takes the recorded one" || fail "a relaunch: exit $RC: $ERR"

# A signed plan's task starts through /orchestrate alone.
git -c init.defaultBranch=main init -q "$tmp/plans"
rules_plan "$tmp/plans" demo || fail "fixture: the plan was not laid"
o_from="$tmp/plans"
W5='held by signed task: demo task 1 is unfinished and was not dispatched for main; start it with /orchestrate demo'
offload tmux --reason why --scope demo:task-1
[ "$RC" = 7 ] && [ ! -s "$TMUX_LOG" ] && ok "a dispatch that would start a signed task is refused" || fail "a signed task: exit $RC: $ERR"
case $ERR in *"$W5"*) ok "naming the step that starts it" ;; *) fail "a signed task: $ERR" ;; esac
kept=$(cat "$tmp/petition.txt")
printf '/planwright:execute-task demo 1\n' >"$tmp/petition.txt"
offload print --reason why
[ "$RC" = 7 ] && [ -z "$OUT" ] && ok "as is one whose petition opens with it" || fail "a petition's opening line: exit $RC: $ERR"
o_from=''
offload print --reason why
[ "$RC" = 7 ] && case $ERR in *"signed task could not be read: demo task 1: "*) true ;; *) false ;; esac \
  && ok "and from no repository it cannot be read" || fail "from no repository: exit $RC: $ERR"
printf '%s\n' "$kept" >"$tmp/petition.txt"

# A session's own step takes what the session is for.
printf '%s\n' "format${TAB}1" "name${TAB}mc-alpha-worker-2" "state${TAB}launched" "program${TAB}alpha" "kind${TAB}worker" "goal${TAB}-" \
  "reason${TAB}two words" >"$reg/mc-alpha-worker-2"
PLANWRIGHT_WORKER_HANDLE=mc-alpha-worker-2 offload tmux
opened && ok "a worker's own step takes its worker's purpose" || fail "a step: exit $RC: $ERR"

# A launch the launcher replays from the queue is still launching when it gets
# here, and is held to the entry it was queued with, not asked again.
id=q1700000000.0123abcd
entry="$fleet/mission-control/alpha/usage/queue/$id"
mkdir -p "$entry"
printf '%s\n' "format${TAB}1" "id${TAB}$id" "action${TAB}launch" "kind${TAB}worker" "scope${TAB}docs:fix" "goal${TAB}-" "reason${TAB}-" >"$entry/entry"
printf '%s\n' "format${TAB}1" "name${TAB}mc-alpha-worker-3" "state${TAB}launching" "program${TAB}alpha" "kind${TAB}worker" "scope${TAB}docs:fix" \
  "goal${TAB}-" "reason${TAB}-" "queued${TAB}$id" >"$reg/mc-alpha-worker-3"
offload tmux --profile worker --name mc-alpha-worker-3 --scope docs:fix
opened && ok "a replay queued with neither is dispatched" || fail "a replay: exit $RC: $ERR"
rm -rf "$entry"
offload tmux --profile worker --name mc-alpha-worker-3 --scope docs:fix
[ "$RC" = 7 ] && ok "one whose entry is gone is refused" || fail "a replay of no entry: exit $RC: $ERR"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-offload-dispatch-rules"
