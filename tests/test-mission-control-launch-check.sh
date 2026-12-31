#!/bin/bash
# Tests for scripts/mission-control-launch.sh as a caller of the core's launch
# check (`planwright launch-check`): switched off, the script's own holds
# decide and are handed over for comparison; live, the core's answer decides,
# and a core that cannot answer refuses (core-rewrite REQ-G1.16, REQ-H1.5).
#
# The scripts run from a copy of this tree whose launcher is a stub: it
# answers the launch check from files and hands every other verb to this
# tree's real launcher.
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
# shellcheck source=tests/lib/mc-launch-fixture.sh
. "$here/lib/mc-launch-fixture.sh"

tree="$tmp/tree"
CORE_STUB="$tree/stub"
export CORE_STUB
mkdir -p "$tree/libexec" "$CORE_STUB"
cp -R "$repo_root/scripts" "$repo_root/config" "$tree/" || fail "fixture: the tree could not be copied"
{
  printf '#!/bin/sh\n'
  printf 'real=%s\n' "'$repo_root/libexec/planwright'"
  cat <<'STUB'
case ${1-} in
  launch-check)
    printf '%s\n' "$*" >>"$CORE_STUB/log"
    [ "$2" != observe ] || printf '%s\n' "$*" >>"$CORE_STUB/compared"
    pwd -P >>"$CORE_STUB/$2.dir"
    printf '%s\n' "$2 ${PLANWRIGHT_CORE_NO_FETCH-unset}" >>"$CORE_STUB/nofetch"
    a=$CORE_STUB/$2
    if [ -f "$a.then" ]; then
      if [ -f "$a.once" ]; then a=$a.then; else : >"$a.once"; fi
    fi
    [ ! -f "$a" ] || cat "$a"
    [ ! -f "$CORE_STUB/$2.err" ] || cat "$CORE_STUB/$2.err" >&2
    n=0
    while [ -e "$CORE_STUB/$2.hold" ] && [ "$n" -lt 600 ]; do
      sleep 0.1
      n=$((n + 1))
    done
    [ "$n" = 0 ] || : >"$CORE_STUB/$2.done"
    rc=0
    [ ! -f "$CORE_STUB/$2.rc" ] || rc=$(cat "$CORE_STUB/$2.rc")
    exit "$rc"
    ;;
esac
exec "$real" "$@"
STUB
} >"$tree/libexec/planwright"
chmod +x "$tree/libexec/planwright"
LAUNCH="$tree/scripts/mission-control-launch.sh"

reg="$fleet/mission-control/sessions"
mark="$fleet/mission-control/launch-check-live"
mkdir -p "$reg"
# One working session of another program, so a bound of 1 holds.
printf '%s\n' "format${TAB}1" "name${TAB}mc-beta-worker-0000000001" "state${TAB}launched" "program${TAB}beta" \
  "kind${TAB}worker" "launched${TAB}1" >"$reg/mc-beta-worker-0000000001"
set_cap() { printf 'fleet_host_max_live_workers: %s\n' "$1" >"$tmp/absent.yml"; }

# core <verb> <answer> [<exit>] — what the stub says to a verb.
core() {
  printf '%s' "$2" >"$CORE_STUB/$1"
  printf '%s\n' "${3:-0}" >"$CORE_STUB/$1.rc"
}
OFF="switch${TAB}off
"
LIVE="switch${TAB}live
"
# compared: wait (bounded) for the comparison left running behind a launch.
compared() {
  c_n=0
  while ! grep -q '^observe ' "$CORE_STUB/nofetch" && [ "$c_n" -lt 200 ]; do
    sleep 0.1
    c_n=$((c_n + 1))
  done
}
# try <scope> [<launch args>...] — one worker launch with fresh logs; sets
# NAME, LOG. try_as takes the kind and the whole scope.
try() {
  t_name=$1
  shift
  try_as worker "spec:$t_name" "$@"
}
try_as() {
  t_kind=$1 t_scope=$2
  shift 2
  : >"$CORE_STUB/log"
  : >"$CORE_STUB/nofetch"
  mkdir -p "$tmp/rec-$t_scope"
  NAME=$(cd "$repo" && /bin/sh "$LAUNCH" name --program alpha --kind "$t_kind" --scope "$t_scope")
  SHIM_RECORD_DIR="$tmp/rec-$t_scope" ml launch --program alpha --kind "$t_kind" --scope "$t_scope" --brief "$tmp/brief.md" "$@"
  [ "$(cat "$CORE_STUB/deciding")" != "switch${TAB}live" ] || printf '%s\n' "$NAME" >>"$tmp/live-names"
  [ "$(cat "$CORE_STUB/deciding")" != "switch${TAB}off" ] || ! grep -q '^deciding ' "$CORE_STUB/nofetch" || compared
  LOG=$(cat "$CORE_STUB/log")
}
launched() { [ "$RC" = 0 ] && [ -e "$reg/$NAME" ]; }
refused() { [ "$RC" = 4 ] && [ ! -e "$reg/$NAME" ]; }

# The calls themselves, without a launch around them.
# shellcheck source=scripts/launch-holds-lib.sh
. "$tree/scripts/launch-holds-lib.sh"
[ -r "$tree/scripts/echo-safety.sh" ] || exit 1
# shellcheck source=scripts/echo-safety.sh
. "$tree/scripts/echo-safety.sh"
script_dir="$tree/scripts"
FH=$fleet
program=alpha
name=mc-alpha-worker-0123456789
fresh() {
  : >"$CORE_STUB/log"
  : >"$CORE_STUB/nofetch"
}
# decides <want 0|1> <want lc_off> <label>
decides() {
  fresh
  d_rc=0
  launch_core_decides || d_rc=$?
  [ "$d_rc:$lc_off" = "$1:$2" ] && ok "$3" || fail "$3: exit $d_rc, off $lc_off"
}
core deciding "$OFF"
decides 1 1 "switched off, the script's holds decide and can be compared"
grep -qx 'deciding 1' "$CORE_STUB/nofetch" && ok "never live here, asking downloads nothing" || fail "asking could download: $(cat "$CORE_STUB/nofetch")"
core deciding "$LIVE"
decides 0 0 "live, the core decides"
core deciding "" 1
decides 1 0 "a core that cannot answer, never live here, leaves the script's holds and is not compared"
core deciding "$LIVE" 1
decides 1 0 "an answer beside a failure is none"
: >"$mark"
core deciding "" 1
decides 0 0 "once live here, a core that cannot answer still decides"
grep -qx 'deciding unset' "$CORE_STUB/nofetch" && ok "and may be downloaded first" || fail "once live: $(cat "$CORE_STUB/nofetch")"
rm -f "$mark"
ln -s "$tmp/nowhere" "$mark"
decides 0 0 "a mark that is a dangling link is the mark"
chmod -x "$tree/libexec/planwright"
decides 0 0 "once live here, a missing core still decides"
launch_core_admits --name "$name" && fail "a missing core admitted a launch" || ok "and refuses"
chmod +x "$tree/libexec/planwright"
core deciding "$OFF"
decides 1 1 "a switch turned back off gives the holds back"
rm -f "$mark"

# admits <want 0|1> <text in lc_why> <label>
admits() {
  a_rc=0
  launch_core_admits --name "$name" --kind worker || a_rc=$?
  case $a_rc:$lc_why in "$1:"*"$2"*) ok "$3" ;; *) fail "$3: exit $a_rc, $lc_why" ;; esac
}
core admit "admitted
"
admits 0 '' "an admitted launch goes on"
core admit "admitted
" 1
admits 1 'could not judge' "an admission beside a failure is none"
core admit "refused${TAB}held by usage: u; bound: b
" 4
admits 1 'held by usage: u; bound: b' "a refusal carries the core's message"
core admit "refused${TAB}
" 4
admits 1 'could not judge' "a refusal with no message is said so"
core admit "" 0
admits 1 'could not judge' "no answer is no admission"

# says <want shown|nothing> <label> <call>...: what the core wrote reaches the
# launch's own messages as one clean line, or not at all.
says() {
  s_want=$1 s_label=$2
  shift 2
  "$@" 2>"$tmp/said"
  case $s_want:$(cat "$tmp/said") in
    nothing: | "shown:planwright: launch-check: the mark"*" is lost") [ "$(wc -l <"$tmp/said")" -le 1 ] && ! grep -q "$(printf '\033')" "$tmp/said" && ok "$s_label" || fail "$s_label: $(cat -v "$tmp/said")" ;;
    *) fail "$s_label: $(cat -v "$tmp/said")" ;;
  esac
}
for verb in deciding admit; do
  printf 'an earlier line\nplanwright: launch-check: the mark \033[2J is lost\n' >"$CORE_STUB/$verb.err"
done
core deciding "$LIVE"
says shown "live, what the core warns of is shown" launch_core_decides
core deciding "$OFF"
says nothing "switched off, nothing more is said" launch_core_decides
core deciding "" 1
says nothing "never live here, a core that cannot answer says nothing more" launch_core_decides
: >"$mark"
says shown "once live here, why the core cannot answer is shown" launch_core_decides
rm -f "$mark"
core admit "admitted
"
says shown "what the core warns of beside an admission is shown" launch_core_admits --name "$name"
rm -f "$CORE_STUB/deciding.err" "$CORE_STUB/admit.err"

fresh
lc_off=1
core observe "" 1
launch_core_observe clear held --name "$name"
compared
grep -q -- "--name $name --reading usage=clear --reading bound=held\$" "$CORE_STUB/log" && ok "both readings are handed over" || fail "handed over: $(cat "$CORE_STUB/log")"
grep -qx 'observe 1' "$CORE_STUB/nofetch" && ok "comparing downloads nothing" || fail "comparing could download"
fresh
lc_off=1
launch_core_observe held '' --name "$name"
compared
grep -q -- '--reading usage=held$' "$CORE_STUB/log" && ok "a hold not read is not handed over" || fail "handed over: $(cat "$CORE_STUB/log")"
fresh
# shellcheck disable=SC2034 # read by the library
lc_off=0
launch_core_observe clear clear --name "$name"
sleep 1 # a call wrongly started would be in the log by then
[ ! -s "$CORE_STUB/log" ] && ok "a core that did not say off is not asked to compare" || fail "asked: $(cat "$CORE_STUB/log")"

# Whole launches, one down each path.
: >"$CORE_STUB/compared"
core deciding "$OFF"
set_cap 1
try off-held
refused && ok "off: the script's own bound refuses" || fail "off, held: exit $RC: $ERR"
case $ERR in *"host-wide bound of 1"*"--operator-asked"*) ok "off: with its own message" ;; *) fail "off, held: $ERR" ;; esac
case $LOG in
  *admit*) fail "off: the core was asked to admit" ;;
  *"launch-check observe "*"--reading usage=clear --reading bound=held"*) ok "off: its readings are handed over and the core admits nothing" ;;
  *) fail "off, held: $LOG" ;;
esac

# observed <readings> <label> — the one comparison asked for ends in them.
observed() {
  case $LOG in *"launch-check observe "*" --kind $t_kind "*"$1") ok "$2" ;; *) fail "$2: $LOG" ;; esac
}
set_cap many
try off-unreadable
refused && ok "off: a bound that cannot be read refuses" || fail "off, unreadable: exit $RC: $ERR"
observed "--reading usage=clear --reading bound=unreadable" "off: and is handed over as unreadable"
set_cap 1
try_as tower spec:off-tower
launched && ok "off: a tower passes the bound" || fail "off, tower: exit $RC: $ERR"
observed "--reading usage=clear" "off: a tower's launch hands over the usage hold alone"
mv "$tree/scripts/mc-usage.sh" "$tree/scripts/mc-usage.real"
printf '%s\n' '#!/bin/bash' "printf 'held\\tweekly\\t95\\t1790000000\\n'" >"$tree/scripts/mc-usage.sh"
try off-usage
refused && ok "off: the usage hold refuses" || fail "off, usage: exit $RC: $ERR"
observed "--reading usage=held" "off: a launch the usage hold stops hands over that hold alone"
fleet=relative/fleet try off-no-home
case $RC:$ERR in 4:*"launches are held until"*) ok "off: a fleet home the core cannot be asked about leaves the usage hold its own refusal" ;; *) fail "off, no fleet home: exit $RC: $ERR" ;; esac
printf '%s\n' '#!/bin/bash' 'echo clear' 'exit 1' >"$tree/scripts/mc-usage.sh"
fleet=relative/fleet try off-no-home-clear
case $RC:$ERR in 2:*"fleet home is not an absolute path"*) ok "off: and with no hold the launch stops at the fleet home itself" ;; *) fail "off, no fleet home, no hold: exit $RC: $ERR" ;; esac
printf '%s\n' '#!/bin/bash' 'exit 2' >"$tree/scripts/mc-usage.sh"
try off-usage-asked --operator-asked
launched && ok "off: the launch script's own holds decide an operator-asked launch" || fail "off, operator-asked: exit $RC: $ERR"
observed "--reading usage=unreadable --reading bound=held" "off: and hands over both holds"
rm -rf "$fleet/attention/mission-control/alpha/events"
mv "$tree/scripts/mc-usage.real" "$tree/scripts/mc-usage.sh"

core deciding "$LIVE"
core admit "refused${TAB}held by usage: u; bound: b
" 4
try live-refused --operator-asked
refused && ok "live: the core's refusal refuses and leaves no row" || fail "live, refused: exit $RC: $ERR"
case $ERR in *"held by usage: u; bound: b"*) ok "live: with the core's message" ;; *) fail "live, refused: $ERR" ;; esac
case $LOG in
  *"launch-check admit --program alpha --fleet $fleet --name $NAME --kind worker --launched "*" --seq "*" --branch planwright/flight/"*" --dir $repo --operator-asked"*) ok "live: the launch is described to the core" ;;
  *) fail "live: the core was asked $LOG" ;;
esac
[ -z "$(ls "$fleet/attention/mission-control/alpha/events" 2>/dev/null)" ] \
  && ok "live: the script records no pass of its own" || fail "live: the script recorded a pass"

# asked <arguments> <label> — the core was asked to admit with them.
asked() {
  case $LOG in *"launch-check admit "*" $1") ok "$2" ;; *) fail "$2: $LOG" ;; esac
}
# Both stubs answer for the checkout's own repository alone.
# shellcheck disable=SC2016 # the stub reads the variables
own='[ -z "${GH_REPO:-}${GH_HOST:-}" ] || exit 1'
printf '%s\n' '#!/bin/sh' "$own" \
  "echo '{\"state\":\"OPEN\",\"isCrossRepository\":false,\"headRefName\":\"planwright/flight/fix-0123abcd\",\"headRefOid\":\"$(git -C "$repo" rev-parse HEAD)\"}'" >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
GH_REPO=acme/elsewhere GH_HOST=forge.example try live-pr --pr 12
asked "--pr 12 --branch planwright/flight/fix-0123abcd --dir $repo" "live: a launch onto a pull request names it and its branch"
printf '%s\n' '#!/bin/sh' "$own" 'echo 1' >"$tmp/bin/gh"
spec=planwright/demo/amendment-2
GH_REPO=acme/elsewhere GH_HOST=forge.example try live-spec --spec-branch "$spec"
asked "--branch $spec --dir $repo" "live: a launch onto a spec's pull request names the spec's branch"
try_as worker demo:task-1 --spec-branch "$spec"
asked "--branch planwright/demo/task-1 --dir $repo" "live: a task's launch names the task's branch beside a spec branch"
try_as worker demo:task-1
asked "--branch planwright/demo/task-1 --dir $repo" "live: a task's launch names the task's branch"
git -C "$repo" worktree add -q -b planwright/demo/kept "$tmp/kept" || fail "fixture: no worktree"
git -C "$repo" worktree add -q -b planwright/flight/onto-0123abcd "$tmp/onto" || fail "fixture: no flight worktree"
git init -q "$tmp/elsewhere" || fail "fixture: no other repository"
GIT_DIR="$tmp/elsewhere/.git" try live-cwd --cwd "$tmp/kept"
asked "--branch planwright/demo/kept --dir $tmp/kept" "live: a launch into a worktree names the branch it holds"
try live-cwd-spec --cwd "$tmp/kept" --spec-branch "$spec"
asked "--branch planwright/demo/kept --dir $tmp/kept" "live: and so does one naming a spec branch the worktree is not on"
try live-flight-spec --cwd "$tmp/onto" --spec-branch "$spec"
asked "--branch $spec --dir $tmp/onto" "live: a flight's worktree is brought to the spec branch named"

core admit "admitted
"
try live-admitted
launched && ok "live: the core admits past the script's bound" || fail "live, admitted: exit $RC: $ERR"

# Switched off, git and gh are asked as the caller set them, and what a launch
# may name is what it was.
core deciding "$OFF"
# shellcheck disable=SC2016 # the stub reads the variables
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "${GH_REPO:-} ${GH_HOST:-}" >"$CORE_STUB/gh-env"' 'echo 1' >"$tmp/bin/gh"
GH_REPO=acme/elsewhere GH_HOST=forge.example try_as worker demo:task-2 --spec-branch "$spec" --operator-asked
launched && ok "off: a task's launch may name a spec branch" || fail "off, a task with a spec branch: exit $RC: $ERR"
[ "$(cat "$CORE_STUB/gh-env")" = "acme/elsewhere forge.example" ] && ok "off: gh is asked as the caller set it" || fail "off: gh saw $(cat "$CORE_STUB/gh-env")"
GIT_DIR="$tmp/elsewhere/.git" try off-cwd --cwd "$tmp/kept" --operator-asked
case $RC:$ERR in 4:*"other than a primary checkout"*) ok "off: git is asked as the caller set it" ;; *) fail "off, git: exit $RC: $ERR" ;; esac
rm -f "$tmp/bin/gh"

# Each comparison stands still until both launches, made from the worktree they
# start in, are over.
core deciding "$OFF"
: >"$CORE_STUB/observe.hold"
rm -f "$CORE_STUB/observe.dir"
ML_CD="$tmp/kept" try off-behind-held --cwd "$tmp/kept"
refused && observed "--reading usage=clear --reading bound=held" "off: a refused launch is compared behind it" || fail "off, comparing behind a refusal: exit $RC: $ERR"
ML_CD="$tmp/kept" try off-behind --cwd "$tmp/kept" --operator-asked
launched && [ ! -e "$CORE_STUB/observe.done" ] \
  && ok "off: a launch waits for no comparison, nor takes one for a session in its worktree" || fail "off, comparing behind: exit $RC: $ERR"
observed "--reading usage=clear --reading bound=held" "off: which is still made"
[ "$(sort -u "$CORE_STUB/observe.dir")" = "$repo" ] && ok "off: each comparison works in the primary checkout" || fail "off: comparisons worked in $(sort -u "$CORE_STUB/observe.dir")"
rm -f "$CORE_STUB/observe.hold"

# The fleet home cannot be read the first time the launch asks for it.
mv "$tree/scripts/fleet-state.sh" "$tree/scripts/fleet-state.real"
# shellcheck disable=SC2016 # the stub reads the variables
printf '%s\n' '#!/bin/sh' '[ "${1-}" != root ] || ! rm "$CORE_STUB/home.fail" 2>/dev/null || exit 69' \
  "exec /bin/sh '$tree/scripts/fleet-state.real' \"\$@\"" >"$tree/scripts/fleet-state.sh"
chmod +x "$tree/scripts/fleet-state.sh"
set_cap off
core deciding "$LIVE"
: >"$CORE_STUB/home.fail"
try home-late
refused && ok "live: a launch the core was not asked about in time is refused" || fail "live, a late fleet home: exit $RC: $ERR"
case $ERR in *"launch again"*) ok "live: and may be made again" ;; *) fail "live, a late fleet home: $ERR" ;; esac
core deciding "$OFF"
: >"$CORE_STUB/home.fail"
try home-late-off
launched && [ ! -e "$CORE_STUB/home.fail" ] && ok "off: such a launch goes on" || fail "off, a late fleet home: exit $RC: $ERR"
mv "$tree/scripts/fleet-state.real" "$tree/scripts/fleet-state.sh"

# The home cannot be looked into when the core is first asked, and the launch
# opens it. then_says <answer> is what the core says from then on.
then_says() {
  rm -f "$CORE_STUB/deciding.once"
  printf '%s' "$1" >"$CORE_STUB/deciding.then"
}
asked_who() { grep -c '^launch-check deciding ' "$CORE_STUB/log"; }
core deciding "$LIVE"
core admit "admitted
"
rm -f "$mark"
for answer in off none; do
  if [ "$answer" = off ]; then then_says "$OFF"; else then_says ""; fi
  chmod 000 "$fleet/mission-control"
  try home-opened
  chmod 700 "$fleet/mission-control"
  refused && ok "a home opened since: a core that no longer decides refuses the launch (answer: $answer)" || fail "a home opened since (answer: $answer): exit $RC: $ERR"
  case $ERR in *"launch again"*) ok "and it may be made again" ;; *) fail "a home opened since: $ERR" ;; esac
  case $LOG in *"launch-check admit "*) fail "a home opened since: the core was asked to admit" ;; *) ok "and the core is not asked to admit it" ;; esac
done
rm -f "$CORE_STUB/deciding.then" "$CORE_STUB/deciding.once"
try home-unmarked
launched && [ "$(asked_who)" = 2 ] && ok "live, with no mark in the home, the core is asked twice and decides" || fail "live, no mark: exit $RC, asked $(asked_who): $ERR"
: >"$mark"
try home-marked
launched && [ "$(asked_who)" = 1 ] && ok "live, with the mark there, it is asked once" || fail "live, marked: exit $RC, asked $(asked_who): $ERR"
rm -f "$mark"

# Read last, when a comparison behind any launch above has long been asked for.
twice=$(sed 's/.* --name \([^ ]*\) .*/\1/' "$CORE_STUB/compared" | sort | uniq -d)
[ -z "$twice" ] && ok "off: one launch is compared once" || fail "off: compared more than once: $twice"
stray=$(grep -F -f "$tmp/live-names" "$CORE_STUB/compared")
[ -s "$tmp/live-names" ] && [ -z "$stray" ] && ok "live: no launch is compared" || fail "live: the core was asked to compare: $stray"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-mission-control-launch-check"
