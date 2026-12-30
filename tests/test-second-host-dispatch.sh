#!/bin/bash
# Tests for a signed task's launch sent to another host (core-rewrite
# REQ-G1.17), over the whole path: fleet-remote.sh, a stand-in for SSH and that
# host's launcher. A task dispatched here is relaunched and reviewed there, one
# that was not is refused there, and this host's word counts only where launches
# from other hosts are taken.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015,SC2154 # ok only prints; the fixture sets what is read
set -u
export PLANWRIGHT_USAGE_MIRROR=""
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
LAUNCH="$repo_root/scripts/mission-control-launch.sh"
# shellcheck source=tests/lib/mc-launch-fixture.sh
. "$here/lib/mc-launch-fixture.sh"
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"
# A launch arriving over SSH carries no session's environment.
unset CLAUDECODE
reg="$fleet/mission-control/sessions"
word=near:acme/widgets

ml launch --program alpha --kind worker --scope demo:task-1 --brief "$tmp/brief.md" --dispatched "$word"
[ "$RC" = 2 ] && case $ERR in *"so it takes --from-remote"*) true ;; *) false ;; esac \
  && ok "a launch from here takes no other host's word" || fail "without --from-remote: exit $RC: $ERR"

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); no launch was judged"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}

# --- two hosts: a checkout of one repository, a fleet home and a store each ----
rules_plan "$repo" demo || fail "fixture: the plan was not laid"
near="$tmp/near"
git clone -q --bare "$repo" "$tmp/origin.git" && git clone -q "$tmp/origin.git" "$near" && git -C "$repo" remote add origin x \
  || fail "fixture: the checkouts were not made"
for dir in "$repo" "$near"; do
  git -C "$dir" remote set-url origin https://github.com/acme/widgets
  git -C "$dir" config "url.$tmp/origin.git.insteadOf" https://github.com/acme/widgets
  git -C "$dir" fetch -q origin && git -C "$dir" remote set-head origin main >/dev/null || fail "fixture: $dir has no origin"
done
printf '#!/bin/sh\necho "[]"\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
rules_installed "$tmp/install" || fail "fixture: the core was not installed"
export PLANWRIGHT_ORCH_STATE_DIR="$tmp/markers" PLANWRIGHT_DISPATCH_FETCH_STATE_DIR="$tmp/fetch" PLANWRIGHT_DISPATCH_FETCH_TTL=0
rules_live "$tmp/near-fleet" "$tmp/near-store" && rules_live "$fleet" "$tmp/far-store" || fail "fixture: the rules are not live"

rhome="$tmp/rhome"
optin="$rhome/.config/planwright/accept-remote-launch"
fake_cache="$rhome/.claude/plugins/cache/planwright/planwright/9.9.9/scripts"
mkdir -p "${optin%/*}" "$fake_cache" "$tmp/sshbin"
# shellcheck disable=SC2016 # the stub's own positional parameter
printf '#!/bin/sh\n[ "$1" = --current ] && echo "%s"\n' "$repo_root" >"$fake_cache/resolve-installed-roots.sh"
{
  # shellcheck disable=SC2016 # the far host's own PATH
  printf 'PATH="%s:$PATH"\nexport PATH\n' "$tmp/bin"
  for pair in "PLANWRIGHT_ROOT=$core" "PLANWRIGHT_REPO_ROOT=$repo" "PLANWRIGHT_ADOPTER_OVERLAY=$adopter" "PLANWRIGHT_LOCAL_CONFIG=$tmp/absent.yml" \
    "CLAUDE_DIR=$tmp/claude" "PLANWRIGHT_FLEET_STATE_DIR=$fleet" "PLANWRIGHT_STREAMJSON_CLI=$tmp/bin/claude" \
    PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=off "SHIM_RECORD_DIR=$tmp" PLANWRIGHT_USAGE_MIRROR= "PLANWRIGHT_CORE_STORE=$tmp/far-store" \
    "PLANWRIGHT_CORE_HOME=$PLANWRIGHT_CORE_HOME" "PLANWRIGHT_CORE_FIXTURE_RELEASE=${PLANWRIGHT_CORE_FIXTURE_RELEASE:-}" \
    "PLANWRIGHT_CORE_FIXTURE_OPT_IN=${PLANWRIGHT_CORE_FIXTURE_OPT_IN:-}" "PLANWRIGHT_ORCH_STATE_DIR=$tmp/far-markers" \
    "PLANWRIGHT_DISPATCH_FETCH_STATE_DIR=$tmp/far-fetch" PLANWRIGHT_DISPATCH_FETCH_TTL=0; do
    printf 'export %s="%s"\n' "${pair%%=*}" "${pair#*=}"
  done
} >"$rhome/.config/planwright/remote-env.sh"
cat >"$tmp/sshbin/ssh" <<SSH
#!/bin/sh
while :; do
  case \$1 in -T) shift ;; -o) shift 2 ;; *) break ;; esac
done
printf '%s\n' "\$2" >"$tmp/sent"
cd "$rhome" && exec env -i HOME="$rhome" PATH="$PATH" /bin/sh -c "\$2"
SSH
chmod +x "$tmp/sshbin/ssh"

# from_here <script> <args>...: a planwright script on this host, in its checkout.
from_here() {
  fh_script=$1
  shift
  OUT=$(cd "$near" && env -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR -u PLANWRIGHT_MC_TOKEN -u PLANWRIGHT_ROOT -u CLAUDE_PID \
    PLANWRIGHT_FLEET_STATE_DIR="$tmp/near-fleet" PLANWRIGHT_CORE_STORE="$tmp/near-store" HOME="$fixhome" PATH="$tmp/sshbin:$tmp/bin:$PATH" \
    /bin/sh "$repo_root/scripts/$fh_script" "$@" 2>"$tmp/stderr" <"$tmp/brief.md")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
# sent <kind> <scope> [<arg>...]: that launch sent to the other host. Sets NAME.
sent() {
  s_kind=$1 s_scope=$2
  shift 2
  ml name --program alpha --kind "$s_kind" --scope "$s_scope"
  NAME=$OUT
  from_here fleet-remote.sh --host mac launch --program alpha --kind "$s_kind" --scope "$s_scope" --repo "$repo" "$@"
}
# arrives <args>...: a launch as it reaches the other host's launcher.
arrives() {
  ml name --program alpha --kind worker --scope demo:task-1
  NAME=$OUT
  PLANWRIGHT_CORE_STORE="$tmp/far-store" ml launch --program alpha --kind worker --scope demo:task-1 --brief "$tmp/brief.md" --from-remote "$@"
}
refused() { [ "$RC" = 4 ] && [ ! -e "$reg/$NAME" ]; }
# there <task>: who dispatched it, by each dispatch record of the other host.
there() {
  [ ! -e "$tmp/far-store/decisions.jsonl" ] || jq -r --arg s "demo:$1" 'select(.class == "launch-dispatch" and .session == $s) | .detail // "-"' "$tmp/far-store/decisions.jsonl"
}

from_here orchestrate-dispatch-record.sh record specs/demo 1
[ "$RC" = 0 ] && case $OUT in recorded*) true ;; *) false ;; esac || fail "fixture: the dispatch was not recorded: exit $RC, $OUT, $ERR"

# No opt-in there: the launching session's posture passes on both hosts, so
# nothing but the missing file refuses it.
arrives --dispatched "$word"
refused && case $ERR in *"there is no $fixhome/.config/planwright/accept-remote-launch"*) true ;; *) false ;; esac \
  && ok "another host's word is refused where its launches are not taken" || fail "with no opt-in: exit $RC: $ERR"
[ -z "$(there task-1)" ] && ok "and is recorded nowhere" || fail "a refused word is on record: $(cat "$tmp/far-store/decisions.jsonl")"

printf '%s\n' 'accept-remote-worker-launch 1' >"$optin"
chmod 600 "$optin"
mkdir -p "$fixhome/.config/planwright"
cp "$optin" "$fixhome/.config/planwright/accept-remote-launch"
CLAUDECODE=1 arrives --dispatched "$word"
refused && case $ERR in *"a session on this host"*) true ;; *) false ;; esac \
  && ok "nor does a session of that host give another's word" || fail "from a session there: exit $RC: $ERR"
rm -f "$fixhome/.config/planwright/accept-remote-launch"

sent worker demo:task-2
refused && case $ERR in *"held by signed task: demo task 2 is unfinished and was not dispatched for planwright/demo/task-2"*) true ;; *) false ;; esac \
  && ok "a task that was not dispatched is refused there" || fail "undispatched: exit $RC: $ERR"
grep -q -- --dispatched "$tmp/sent" && fail "a word was sent for it" || ok "with no word of this host's"
[ -z "$(there task-2)" ] && ok "and nothing is recorded there" || fail "an undispatched task is on record there"

sent worker demo:task-1
[ "$RC" = 0 ] && [ -e "$reg/$NAME" ] && ok "a dispatched task's relaunch starts there" || fail "a relaunch: exit $RC: $ERR"
case $(there task-1) in "by "?*) ok "on a record of that host's own, naming this one" ;; *) fail "the other host's record says '$(there task-1)'" ;; esac
wait_done "$NAME"
ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
sent reviewer demo:task-1
[ "$RC" = 0 ] && [ -e "$reg/$NAME" ] && ok "and so does its review" || fail "a review: exit $RC: $ERR"
wait_done "$NAME"

# --- what a launch sent there is for (REQ-G1.16) -------------------------------
ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
rules_goals "$tmp/goals" fast-ci
sent worker demo:task-1
[ "$RC" = 0 ] && grep -qx "reason-held$TAB$NAME" "$reg/$NAME" && ok "a relaunch sent with no word of its own is for what this host recorded" \
  || fail "a relaunch with a goals list there: exit $RC: $ERR"
grep -q "signed spec" "$tmp/sent" && fail "the recorded reason's words were sent" || ok "whose words are not sent"
wait_done "$NAME"
rules_goals "$tmp/goals"
sent worker docs:goal --goal fast-ci
[ "$RC" = 0 ] && grep -qx "goal${TAB}fast-ci" "$reg/$NAME" && ok "a goal is on its row there" || fail "a goal sent: exit $RC: $ERR"
wait_done "$NAME"
sent worker docs:reason --reason "zebra crossing"
[ "$RC" = 0 ] && grep -qx "reason-held$TAB$NAME" "$reg/$NAME" && grep -qx "reason${TAB}-" "$reg/$NAME" \
  && ok "of a reason, its row there says which launch holds it" || fail "a reason sent: exit $RC: $ERR"
grep -q zebra "$tmp/sent" && fail "the reason's words were sent" || ok "and its words are not sent"
wait_done "$NAME"
ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
sent worker docs:reason
[ "$RC" = 0 ] && grep -qx "reason-held$TAB$NAME" "$reg/$NAME" && ok "and so does its relaunch's" || fail "a relaunch of it: exit $RC: $ERR"
wait_done "$NAME"
# Regular files alone: a grep over the fleet home would wait on a session's pipe.
[ -z "$(find "$fleet" "$tmp/far-store" -type f -exec grep -l zebra {} +)" ] && ok "with none of its words there" \
  || fail "the reason's words reached the other host"
grep -q "zebra crossing" "$tmp/near-store/decisions.jsonl" && ok "which stay readable here" || fail "the words are not in this host's log"

# That host has no record of the work, and its list no longer holds the goal.
rules_goals "$tmp/goals" fast-ci
sent worker docs:moved --goal fast-ci
[ "$RC" = 0 ] || fail "fixture: a goal sent: exit $RC: $ERR"
wait_done "$NAME"
ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
mv "$tmp/far-store" "$tmp/far-store.away" && mkdir -m 700 "$tmp/far-store" || fail "fixture: the store was not set aside" # not-a-lock: a fresh store in the test's own scratch
rules_goals "$tmp/goals" core-live
# A launcher there that does not know the argument.
older="$tmp/older"
mkdir "$older"
for part in "$repo_root"/*; do [ "${part##*/}" = scripts ] || ln -s "$part" "$older/"; done
cp -R "$repo_root/scripts" "$older/scripts"
sed '/^      --carried)$/,/;;/d' "$repo_root/scripts/mission-control-launch.sh" >"$older/scripts/mission-control-launch.sh"
resolver="$fake_cache/resolve-installed-roots.sh"
cp "$resolver" "$tmp/resolver"
sed "s|echo .*|echo \"$older\"|" "$tmp/resolver" >"$resolver"
sent worker docs:moved
[ "$RC" = 2 ] && [ ! -e "$reg/$NAME" ] && ok "a launcher there older than what is sent starts nothing" || fail "an older launcher there: exit $RC: $ERR"
cp "$tmp/resolver" "$resolver"
sent worker docs:moved
[ "$RC" = 0 ] && grep -qx "goal${TAB}fast-ci" "$reg/$NAME" && ok "a goal this host has on record is taken there unchecked" \
  || fail "a goal carried: exit $RC: $ERR"
wait_done "$NAME"
rm -rf "$tmp/far-store" && mv "$tmp/far-store.away" "$tmp/far-store"

# A record that cannot be read here is said, and no word is sent.
mv "$tmp/near-store" "$tmp/near-store.away" && : >"$tmp/near-store"
rm -f "$tmp/sent"
sent worker docs:unwritten --goal core-live
[ "$RC" = 4 ] && [ ! -e "$tmp/sent" ] && case $ERR in *"could not write down what the launch is for"*) true ;; *) false ;; esac \
  && ok "a goal this host cannot write down sends nothing" || fail "an unwritten goal: exit $RC: $ERR"
rules_goals "$tmp/goals"
rm -f "$tmp/sent"
sent worker demo:task-1
case $ERR in *"could not read whether it dispatched demo:task-1"*) ok "a record this host cannot read is said" ;; *) fail "an unreadable record: exit $RC: $ERR" ;; esac
[ -s "$tmp/sent" ] && ! grep -q -- --dispatched "$tmp/sent" && ok "and the launch is sent with no word" || fail "without a record: $(cat "$tmp/sent" 2>&1)"
rm "$tmp/near-store" && mv "$tmp/near-store.away" "$tmp/near-store"
# With no core to ask, nothing has read the scope yet.
c1=$(printf '\233')
PLANWRIGHT_CORE_HOME="$tmp/no-core" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/no-release" sent worker "demo:task-1${c1}31m"
case $ERR in
  *"$c1"*) fail "a control byte of the scope reached the terminal" ;;
  *"could not read whether it dispatched demo:task-1"*) ok "and a scope is said without its control bytes" ;;
  *) fail "with no core: exit $RC: $ERR" ;;
esac

# A launch that is held once its word was taken leaves that word behind nowhere.
cp "$optin" "$fixhome/.config/planwright/accept-remote-launch"
settings=$(grep -v '^fleet_host_max_live_workers:' "$tracked")
ml name --program alpha --kind worker --scope demo:task-2
NAME=$OUT
# second <bound> [<arg>...]: a launch of the plan's second task as it arrives.
second() {
  printf '%s\nfleet_host_max_live_workers: %s\n' "$settings" "$1" >"$tracked"
  shift
  PLANWRIGHT_CORE_STORE="$tmp/far-store" ml launch --program alpha --kind worker --scope demo:task-2 --brief "$tmp/brief.md" --from-remote "$@"
}
second 1 --dispatched "$word"
refused && case $ERR in *"at the host-wide bound of 1"*) true ;; *) false ;; esac || fail "fixture: the bound held no launch: exit $RC: $ERR"
second off
refused && case $ERR in *"demo task 2 is unfinished and was not dispatched"*) true ;; *) false ;; esac \
  && ok "a word taken for a launch that did not start starts no other" || fail "after a launch that did not start: exit $RC: $ERR"

# A launch that took the word and then ended gives it back, however it ended.
real_git=$(command -v git)
far="$tmp/far-store"
# last <task>: what that host's log says last of the task's dispatch.
last() { jq -r --arg s "demo:$1" 'select(.class == "launch-dispatch" and .session == $s) | .outcome' "$far/decisions.jsonl" | tail -n 1; }
# taking <task> [<arg>...]: a launch of it as it arrives there.
taking() {
  tk_scope=demo:$1
  shift
  ml name --program alpha --kind worker --scope "$tk_scope"
  NAME=$OUT
  PLANWRIGHT_CORE_STORE=$far ml launch --program alpha --kind worker --scope "$tk_scope" --brief "$tmp/brief.md" --from-remote "$@"
}
# stopped <signal> <task>: such a launch, sent the signal as its worktree is made.
stopped() {
  ml name --program alpha --kind worker --scope "demo:$2"
  cat >"$tmp/bin/git" <<STUB
#!/bin/sh
case " \$* " in
  *" worktree add "*)
    kill -$1 \$(sed -n 's/^pid$TAB//p' "$reg/$OUT")
    exit 1
    ;;
esac
exec "$real_git" "\$@"
STUB
  chmod +x "$tmp/bin/git"
  taking "$2" --dispatched "$word"
  rm -f "$tmp/bin/git"
}
stopped TERM task-2
[ "$RC" = 143 ] && [ -e "$reg/$NAME" ] || fail "fixture: the launch was not stopped: exit $RC: $ERR"
[ "$(last task-2)" = ended ] && ok "a launch stopped before its session is called gives the word back" \
  || fail "a stopped launch: the dispatch is '$(last task-2)': $ERR"
PLANWRIGHT_CORE_STORE=$far ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
stopped KILL task-3
[ "$RC" = 137 ] && [ "$(last task-3)" = dispatched ] || fail "fixture: the launch did not die: exit $RC, '$(last task-3)': $ERR"
PLANWRIGHT_CORE_STORE=$far ml retire "$NAME"
[ "$RC" = 0 ] && [ ! -e "$reg/$NAME" ] && [ "$(last task-3)" = ended ] && ok "one that died does once it is retired" \
  || fail "a launch that died, retired: exit $RC, the dispatch is '$(last task-3)': $ERR"

# While another session there is of the same task, what it runs on stands.
other="$reg/mc-alpha-worker-0123456789"
for row in "$reg"/mc-*; do
  sed "s/^name$TAB.*/name$TAB${other##*/}/; s/^scope$TAB.*/scope${TAB}demo:task-2/" "$row" >"$other"
  break
done
ml name --program alpha --kind worker --scope demo:task-2
NAME=$OUT
second 1 --dispatched "$word"
refused && [ "$(last task-2)" = dispatched ] && ok "a launch refused beside another of its task leaves the word standing" \
  || fail "refused beside another: exit $RC, the dispatch is '$(last task-2)': $ERR"
rm -f "$other"
printf '%s\nfleet_host_max_live_workers: off\n' "$settings" >"$tracked"

# With the launch check deciding too, a launch refused once its worktree stands
# gives the word back while the unit's marker still holds it.
far="$tmp/far-both"
rules_live "$fleet" "$far" || fail "fixture: the second store was not laid"
: >"$fleet/mission-control/launch-check-live"
ml name --program alpha --kind worker --scope demo:task-2
# A session the rung already holds under the name refuses the launch there.
while kill -0 "$$" 2>/dev/null; do sleep 1; done &
holder=$!
mkdir -p "$fleet/streamjson/$OUT"
printf '%s\n' "$holder" >"$fleet/streamjson/$OUT/supervisor.pid"
cat >"$tmp/bin/git" <<STUB
#!/bin/sh
case \$({ ps -ww -o args= -p "\$PPID" || tr '\\000' ' ' <"/proc/\$PPID/cmdline"; } 2>/dev/null) in
  *" launch-rules release "*) find "$tmp/markers" -name 2 >"$tmp/standing" ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$tmp/bin/git"
taking task-2 --dispatched "$word"
rm -f "$tmp/bin/git"
kill "$holder" 2>/dev/null
rm -rf "$fleet/streamjson/$NAME"
[ "$RC" = 1 ] && [ ! -e "$reg/$NAME" ] && case $ERR in *"already holds a session named $NAME"*) true ;; *) false ;; esac \
  || fail "fixture: the rung did not refuse: exit $RC: $ERR"
[ "$(last task-2)" = ended ] && ok "a launch refused once its worktree stands gives the word back, with the launch check on too" \
  || fail "after a refusal by the rung: the dispatch is '$(last task-2)'"
[ -s "$tmp/standing" ] && [ -z "$(find "$tmp/markers" -name 2)" ] && ok "before the unit's marker goes" \
  || fail "the marker when the word was given back: '$(cat "$tmp/standing" 2>&1)', after: '$(find "$tmp/markers" -name 2)'"
taking task-2
refused && case $ERR in *"demo task 2 is unfinished and was not dispatched"*) true ;; *) false ;; esac \
  && ok "and the next launch needs a word of its own" || fail "both live, the next launch: exit $RC: $ERR"
rm -f "$fleet/mission-control/launch-check-live"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-second-host-dispatch"
