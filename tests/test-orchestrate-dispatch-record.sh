#!/bin/bash
# Tests for scripts/orchestrate-dispatch-record.sh and the step that calls it
# (core-rewrite REQ-G1.17): a unit is recorded once it is ready and the gate
# passes, before anything is created for it, a launch for it then starts, and a
# dispatch whose launch failed leaves no record.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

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

tmp=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-record.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
P="$tmp/primary"
fleet="$tmp/fleet"
mkdir -p "$fleet" "$tmp/hstate"
export PLANWRIGHT_FLEET_STATE_DIR="$fleet" PLANWRIGHT_ORCH_STATE_DIR="$tmp/markers" PLANWRIGHT_DISPATCH_FETCH_STATE_DIR="$tmp/fetch" \
  PLANWRIGHT_DISPATCH_FETCH_TTL=0 PLANWRIGHT_DISPATCH_LIVENESS_SKIP_TMUX=1 PLANWRIGHT_HEADLESS_STATE_DIR="$tmp/hstate"

git -c init.defaultBranch=main init -q "$P"
rules_plan "$P" demo
printf '/planwright:execute-task specs/demo 1\n' >"$tmp/prompt"
printf '#!/bin/sh\ncat >"%s"\n' "$tmp/worker-got" >"$tmp/claude"
chmod +x "$tmp/claude"

# record <record|end> <id>... and step <claude> <args>...: from the primary
# checkout. Set RC, OUT, ERR.
record() {
  RC=0
  OUT=$(cd "$P" && /bin/sh "$repo_root/scripts/orchestrate-dispatch-record.sh" "$1" specs/demo "$2" 2>"$tmp/err" </dev/null) || RC=$?
  ERR=$(cat "$tmp/err")
}
step() {
  RC=0
  OUT=$(cd "$P" && PLANWRIGHT_HEADLESS_CLAUDE=$1 "$repo_root/scripts/orchestrate-meta-step.sh" dispatch specs/demo 1 \
    --backend headless-oneshot --prompt-file "$tmp/prompt" 2>"$tmp/err" </dev/null) || RC=$?
  ERR=$(cat "$tmp/err")
}
# judged [<name>]: a launch of the task on its branch, which states a reason.
judged() {
  RC=0
  OUT=$("$repo_root/libexec/planwright" launch-rules judge --by launcher --fleet "$fleet" --name "${1:-a-launch}" --kind worker \
    --scope demo:task-1 --branch planwright/demo/task-1 --dir "$P" --reason why 2>"$tmp/err") || RC=$?
  ERR=$(cat "$tmp/err")
}
undispatched() { [ "$RC" = 4 ] && case $OUT in *"demo task 1 is unfinished and was not dispatched for planwright/demo/task-1"*) true ;; *) false ;; esac }
logged() { [ ! -e "$PLANWRIGHT_CORE_STORE/decisions.jsonl" ] || cksum <"$PLANWRIGHT_CORE_STORE/decisions.jsonl"; }
branch() { git -C "$P" show-ref --verify --quiet refs/heads/planwright/demo/task-1; }
unlocked() { [ ! -L "$P/specs/demo/.orchestrate.lock" ] && [ ! -e "$P/specs/demo/.orchestrate.lock" ]; }

for args in "" "carry specs/demo 1" "record specs/demo" "record --x 1"; do
  # shellcheck disable=SC2086 # split into the arguments they are
  /bin/sh "$repo_root/scripts/orchestrate-dispatch-record.sh" $args >/dev/null 2>&1
  [ $? = 2 ] || fail "'$args' is not a usage error"
done
OUT=$(cd "$P" && "$repo_root/scripts/orchestrate-meta-step.sh" gate specs/demo 1 2>"$tmp/err") \
  && case $OUT in *"meta-step${TAB}gate${TAB}match"*) ok "the gate alone passes a signed plan" ;; *) fail "the gate says: $OUT" ;; esac \
  || fail "the gate alone: $(cat "$tmp/err")"
unlocked && ! branch && ok "and takes no lock and creates nothing" || fail "the gate alone left something"

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); nothing was recorded"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}
rules_installed "$tmp/install" || fail "fixture: the core was not installed"
export PLANWRIGHT_CORE_STORE="$tmp/store-off"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
record record 1
[ "$RC:$OUT" = 0:off ] && ok "never live here: nothing is asked and no dispatch recorded" || fail "off: exit $RC, '$OUT', $ERR"

rules_live "$fleet" "$tmp/store"
judged
[ "$RC" = 4 ] || fail "before the dispatch: exit $RC, '$OUT', $ERR"
case $OUT in
  *"held by signed task: demo task 1 is unfinished and was not dispatched for planwright/demo/task-1; start it with /orchestrate demo, its launch brief naming task 1"*)
    ok "a launch of the task that was not dispatched is refused"
    ;;
  *) fail "before the dispatch: $OUT" ;;
esac

was=$(logged)
record record 3
[ "$RC" = 1 ] && case $OUT in "refused${TAB}demo task 3 is not ready"*) true ;; *) false ;; esac \
  && ok "a unit whose dependencies are unmet is not dispatched" || fail "unmet dependencies: exit $RC, '$OUT', $ERR"
[ "$(logged)" = "$was" ] && ok "and nothing is written of it" || fail "a refused dispatch was logged"

was=$PLANWRIGHT_CORE_STORE
export PLANWRIGHT_CORE_STORE="$tmp/prompt"
step "$tmp/claude"
[ "$RC" = 5 ] && ! branch && unlocked && ok "a dispatch that cannot be recorded creates nothing" || fail "unrecorded: exit $RC, '$OUT', $ERR"
export PLANWRIGHT_CORE_STORE=$was

step "$tmp/no-such-cli"
[ "$RC" = 6 ] || fail "fixture: a launch with no CLI: exit $RC, '$OUT', $ERR"
judged
undispatched && ok "a dispatch whose launch failed leaves no record" || fail "after a failed launch: exit $RC, '$OUT'"
branch || fail "fixture: the failed launch left no branch"
judged tmux-demo-task-1
undispatched && ok "and neither the branch it left nor a worker's name stands for one" || fail "by branch and name: exit $RC, '$OUT'"

step "$tmp/claude"
[ "$RC" = 0 ] && ok "the step dispatches a ready unit" || fail "the step: exit $RC, '$OUT', $ERR"
poll_until --what "the worker's launch" -- test -s "$tmp/worker-got" || fail "no worker started"
judged
[ "$RC" = 0 ] && ok "and a launch for its branch then starts" || fail "after the dispatch: exit $RC, '$OUT', $ERR"

record record 1
[ "$RC" = 1 ] && case $OUT in "refused${TAB}demo task 1 is not ready"*) true ;; *) false ;; esac \
  && ok "a unit in flight is not recorded again" || fail "in flight: exit $RC, '$OUT', $ERR"
step "$tmp/claude"
[ "$RC" = 1 ] && unlocked && ok "which the step takes as nothing to do" || fail "the step over a unit in flight: exit $RC, '$OUT', $ERR"
record end 1
[ "$RC:$OUT" = 0:ended ] || fail "end: exit $RC, '$OUT', $ERR"
judged
undispatched && ok "an ended one is no longer on record" || fail "after end: exit $RC, '$OUT'"

printf 'One more requirement.\n' >>"$P/specs/demo/requirements.md"
git -C "$P" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -am edit
record record 2
[ "$RC" = 4 ] && case $OUT in *"the freshness gate stopped demo task 2: gate: mismatch"*) true ;; *) false ;; esac \
  && ok "a plan changed since it was signed is not recorded" || fail "a changed plan: exit $RC, '$OUT', $ERR"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-orchestrate-dispatch-record"
