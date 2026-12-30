#!/bin/bash
# Tests for scripts/mission-control-launch.sh and scripts/launch-rules-lib.sh as
# callers of the core's launch rules (core-rewrite REQ-G1.16): what a launch is
# for is asked, taken, kept on the session's row before it starts, and refused
# when it is missing; switched off, a launch comes out as it did.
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
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

LAUNCH="$repo_root/scripts/mission-control-launch.sh"
reg="$fleet/mission-control/sessions"
events="$fleet/attention/mission-control/alpha/events"
mkdir -p "$reg"

# The library's arguments, without a launch around them.
script_dir="$repo_root/scripts"
[ -r "$repo_root/scripts/echo-safety.sh" ] || exit 1
# shellcheck source=scripts/echo-safety.sh
. "$repo_root/scripts/echo-safety.sh"
# takes <want 0|1> <label> <flag> <value> [<flag> <value>]
takes() {
  tk_want=$1 tk_label=$2
  shift 2
  tk_got=$(
    # shellcheck source=scripts/launch-rules-lib.sh
    . "$repo_root/scripts/launch-rules-lib.sh"
    while [ "$#" -gt 0 ]; do
      launch_purpose_arg "$1" "$2" || {
        printf '1 %s' "$lr_why"
        exit
      }
      shift 2
    done
    printf '0 %s%s%s%s' "$LP_GOAL" "$LP_REASON" "$LP_HELD" "$LP_QUEUED"
  )
  case $tk_got in "$tk_want "?*) ok "$tk_label" ;; *) fail "$tk_label: $tk_got" ;; esac
  case $tk_want:$tk_got in 1:*zebra*) fail "$tk_label: the refusal repeats the words" ;; esac
}
long=$(printf '%01001d' 7)
takes 0 "a goal's name" --goal fast-ci
takes 1 "a goal no list can hold" --goal 'Fast CI'
takes 1 "a goal over 64 characters" --goal "$(printf '%065d' 7)"
takes 1 "a goal given twice" --goal a --goal b
takes 0 "a reason of words and an apostrophe" --reason "it's two words"
takes 1 "a reason over two lines" --reason "$(printf 'zebra\ncrossing')"
takes 1 "a reason with an escape" --reason "$(printf 'zebra\033[2J')"
takes 1 "a reason that reads as none" --reason -
takes 1 "an empty reason" --reason ''
takes 1 "a reason over the limit" --reason "$long"
takes 0 "a queue entry's id" --queued q12.0123abcd
takes 1 "a queue entry that is a path" --queued q1/../x
takes 1 "a launch that is a path" --reason-held ../x

# With no core to ask, a launch starts unless the rules ever decided here.
judged() {
  (
    . "$repo_root/scripts/launch-rules-lib.sh"
    # shellcheck disable=SC2030 # an install with no core, for this subshell alone
    script_dir="$tmp/none/scripts"
    launch_rules_judge launcher "$1" some-launch || {
      printf '%s' "$lr_why"
      exit 1
    }
  )
}
said=$(judged "$tmp/unmarked") && [ -z "$said" ] && ok "no core, never live here: the launch goes on" || fail "no core, never live here: $said"
mkdir -p "$tmp/marked/mission-control"
ln -s "$tmp/nowhere" "$tmp/marked/mission-control/launch-rules-live"
said=$(judged "$tmp/marked") && fail "no core, live here: the launch went on" || case $said in
  *"some-launch: the core's launch rules decide launches here and could not judge this one"*) ok "no core, once live here: refused" ;;
  *) fail "no core, once live here: $said" ;;
esac

# A core older than the rules, whose launch check decides: it takes the
# arguments it knows, and is no core to ask where the rules have decided.
mkdir -p "$tmp/older/scripts" "$tmp/older/libexec"
cat >"$tmp/older/libexec/planwright" <<'EOF'
#!/bin/sh
case $1:$OLDER in
  launch-check:*)
    printf '%s\n' "$*" >>"$0.asked"
    case $* in *" --scope "* | *" --reason "*) exit 2 ;; esac
    echo admitted
    ;;
  launch-rules:yes) exit 2 ;;
  *) echo none ;;
esac
EOF
chmod +x "$tmp/older/libexec/planwright"
# older <yes|no> <fleet home>
older() {
  (
    . "$repo_root/scripts/launch-holds-lib.sh"
    . "$repo_root/scripts/launch-rules-lib.sh"
    script_dir="$tmp/older/scripts" FH=$2 program=alpha name=some-launch
    export OLDER=$1
    rm -f "$tmp/older/libexec/planwright.asked"
    launch_core_admits --name some-launch --scope docs:fix --brief --pr --pr 12 --operator-asked --carried --reason --kind --kind worker
  ) 2>/dev/null
}
older yes "$tmp/unmarked" && [ "$(tail -n 1 "$tmp/older/libexec/planwright.asked")" = "launch-check admit --program alpha --fleet $tmp/unmarked --name some-launch --pr 12 --operator-asked --kind worker" ] \
  && ok "a core older than the rules is asked what it knows" || fail "an older core: $(cat "$tmp/older/libexec/planwright.asked")"
older no "$tmp/unmarked" && fail "a core that knows the rules was asked without them" || ok "one that knows them is asked whole or refuses"
older yes "$tmp/marked" && fail "an older core admitted a launch where the rules decide" || ok "where the rules decided, an older core refuses"

# try <kind> <scope> [<launch args>...]: one launch; sets NAME.
try() {
  t_kind=$1 t_scope=$2
  shift 2
  mkdir -p "$tmp/rec-$t_scope"
  NAME=$(cd "$repo" && /bin/sh "$LAUNCH" name --program alpha --kind "$t_kind" --scope "$t_scope")
  SHIM_RECORD_DIR="$tmp/rec-$t_scope" ml launch --program alpha --kind "$t_kind" --scope "$t_scope" --brief "$tmp/brief.md" "$@"
}
launched() { [ "$RC" = 0 ] && [ -e "$reg/$NAME" ]; }
refused() { [ "$RC" = 4 ] && [ ! -e "$reg/$NAME" ]; }
branches() { git -C "$repo" for-each-ref --format='%(refname)' refs/heads/planwright | sort; }
# row_has <field> <value> <label>: the session's row holds that one line once.
row_has() {
  if [ "$(grep -c "^$1$TAB" "$reg/$NAME")" = 1 ] && [ "$(sed -n "s/^$1$TAB//p" "$reg/$NAME")" = "$2" ]; then
    ok "$3"
  else
    fail "$3: $(cat "$reg/$NAME")"
  fi
}

for bad in "--goal No" "--reason-held mc-alpha-worker-1" "--carried --goal fast-ci" "--queued x"; do
  # shellcheck disable=SC2086 # a flag and its value
  try worker spec:bad $bad
  [ "$RC" = 2 ] && [ ! -e "$reg/$NAME" ] && case $ERR in *"${bad%% *} takes "* | *"so it takes --from-remote"*) true ;; *) false ;; esac \
    && ok "refused as usage: $bad" || fail "$bad: exit $RC: $ERR"
done

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); the launches were not judged"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}

rules_installed "$tmp/install" || fail "fixture: the core was not installed"
export PLANWRIGHT_CORE_STORE="$tmp/store-off"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
rules_goals "$tmp/goals" fast-ci
try worker spec:off
launched && ok "off: a launch with neither starts" || fail "off: exit $RC: $ERR"
row_has goal - "off: its row says none was given"
row_has reason - "off: nor a reason"
grep -q "^reason-held$TAB\|^queued$TAB" "$reg/$NAME" && fail "off: the row holds more" || ok "off: and holds nothing else of it"
# recorded <words>: the store the launches use has them in its log.
recorded() { grep -q "$1" "$PLANWRIGHT_CORE_STORE/decisions.jsonl" 2>/dev/null; }
try worker spec:off-reason --reason "walrus one"
launched && row_has reason "walrus one" "off: a reason given is on the row" || fail "off, a reason: exit $RC: $ERR"
poll_until --what "the launch's record" -- recorded "walrus one" && ok "off: and is recorded once the launch is made" || fail "off: the reason is on no record"
: >"$fleet/mission-control/launch-check-live"
try worker spec:off-checked --reason "walrus two"
launched && row_has reason "walrus two" "off beside a live launch check: on the row" || fail "off, the check live: exit $RC: $ERR"
poll_until --what "the launch's record" -- recorded "walrus two" && ok "and recorded" || fail "off, the check live: the reason is on no record"
rm "$fleet/mission-control/launch-check-live"
ML_TMUX=stub,1,0 ML_TMUX_PANE=%1 try worker spec:off-tmux --backend tmux --reason "walrus three"
launched && poll_until --what "the launch's record" -- recorded "walrus three" && ok "off: through the tmux rung too" || fail "off, tmux: exit $RC: $ERR"
TMUX_BAD_ID=1 ML_TMUX=stub,1,0 ML_TMUX_PANE=%1 try worker spec:off-failed --backend tmux --reason "walrus four"
[ "$RC" = 1 ] || fail "fixture: a launch whose window has no id: exit $RC: $ERR"
ML_TMUX=stub,1,0 ML_TMUX_PANE=%1 try worker spec:off-after --backend tmux --reason "walrus after"
launched && poll_until --what "the next launch's record" -- recorded "walrus after" || fail "off, the next launch: exit $RC: $ERR"
recorded "walrus four" && fail "off: a launch that failed is on record" || ok "off: a launch that failed is on none"

rules_live "$fleet" "$tmp/store"
before=$(branches)
try worker spec:none --operator-asked
refused && ok "a launch with neither is refused, asked for or not" || fail "neither: exit $RC: $ERR"
case $ERR in *"held by purpose: it names no goal and states no reason; goals on the list: fast-ci"*) ok "with the core's message" ;; *) fail "neither: $ERR" ;; esac
[ "$(branches)" = "$before" ] && ok "and nothing was placed" || fail "a refused launch left $(branches)"
[ -z "$(ls "$events" 2>/dev/null)" ] && ok "and no pass is recorded" || fail "a refused launch recorded $(ls "$events")"

# The session copies its own row as the first thing it does.
# shellcheck disable=SC2016 # the shim expands them
sed 's|^pwd -P|cp "$PLANWRIGHT_ROWS/$PLANWRIGHT_SESSION_HANDLE" "$SHIM_RECORD_DIR/row"; pwd -P|' "$tmp/bin/claude" >"$tmp/bin/claude.new" \
  && chmod +x "$tmp/bin/claude.new" && mv "$tmp/bin/claude.new" "$tmp/bin/claude"
export PLANWRIGHT_ROWS="$reg"
try worker spec:goal --goal fast-ci
launched && ok "a launch that names a goal starts" || fail "a goal: exit $RC: $ERR"
row_has goal fast-ci "its row holds the goal"
wait_for "$tmp/rec-spec:goal/row" && grep -qx "goal${TAB}fast-ci" "$tmp/rec-spec:goal/row" && ok "before the session starts" || fail "the session found no goal on its row"
goal_name=$NAME

ML_SESSION_HANDLE=$goal_name try reviewer spec:child
launched && ok "a session it starts takes its goal" || fail "a child: exit $RC: $ERR"
row_has goal fast-ci "and holds it on its row"

try worker spec:reason --reason "it's two words"
launched && ok "a launch that states a reason starts" || fail "a reason: exit $RC: $ERR"
row_has reason "it's two words" "its row holds the words"
wait_for "$tmp/rec-spec:reason/row" && grep -qx "reason${TAB}it's two words" "$tmp/rec-spec:reason/row" && ok "before the session starts too" \
  || fail "the session found no reason on its row"
wait_done "$NAME"
ml retire "$NAME"
[ "$RC" = 0 ] || fail "fixture: the retire failed: $ERR"
rules_goals "$tmp/goals" 'no such form'
try worker spec:reason
launched && ok "a relaunch takes the recorded one, the list unreadable" || fail "a relaunch: exit $RC: $ERR"
row_has reason "it's two words" "word for word"
rules_goals "$tmp/goals" fast-ci

try tower spec:tower
launched && ok "a tower is not asked" || fail "a tower: exit $RC: $ERR"

# The tmux rung hands the launch to a script that judges it again.
ML_TMUX=stub,1,0 ML_TMUX_PANE=%1 try worker spec:tmux --backend tmux --goal fast-ci
launched && ok "a launch through the tmux rung starts" || fail "tmux: exit $RC: $ERR"
row_has goal fast-ci "with the goal on its one row"

was=$PLANWRIGHT_CORE_STORE
export PLANWRIGHT_CORE_STORE="$tmp/brief.md"
try worker spec:unrecorded --goal fast-ci
refused && ok "a launch whose purpose cannot be recorded is refused" || fail "unrecorded: exit $RC: $ERR"
export PLANWRIGHT_CORE_STORE=$was

# The rows' directory turns read-only once this launch's name is reserved.
real_git=$(command -v git)
# shellcheck disable=SC2016 # the shim expands them
printf '#!/bin/sh\n[ ! -e "$LOCK_ROW" ] || chmod 500 "${LOCK_ROW%%/*}"\nexec "%s" "$@"\n' "$real_git" >"$tmp/bin/git"
chmod +x "$tmp/bin/git"
LOCK_ROW="$reg/$(cd "$repo" && /bin/sh "$LAUNCH" name --program alpha --kind worker --scope spec:unwritten)"
export LOCK_ROW
try worker spec:unwritten --goal fast-ci
rm -f "$tmp/bin/git"
chmod 500 "$reg"
if hermetic_access_denied w "$reg"; then
  [ "$RC" = 2 ] && [ ! -e "$tmp/rec-spec:unwritten/argv" ] && case $ERR in *"cannot record the worktree of $NAME"*) true ;; *) false ;; esac \
    && ok "nor does one start whose row cannot hold it" || fail "an unwritable row: exit $RC: $ERR"
else
  echo "skip: a row that cannot be written: this user still writes under mode 500"
fi
chmod 700 "$reg"
rm -f "$LOCK_ROW"
unset LOCK_ROW

# A signed plan's task starts through /orchestrate alone, whatever is given.
rules_plan "$repo" demo || fail "fixture: the plan was not laid"
W5='held by signed task: demo task 1 is unfinished and was not dispatched for '
try worker demo:task-1 --reason why --operator-asked
refused && ok "a launch that would start a signed task is refused" || fail "a signed task: exit $RC: $ERR"
case $ERR in *"${W5}planwright/demo/task-1; start it with /orchestrate demo, its launch brief naming task 1"*) ok "naming the step that starts it" ;; *) fail "a signed task: $ERR" ;; esac
kept=$(cat "$tmp/brief.md")
printf '\n/planwright:execute-task specs/demo 1\n' >"$tmp/brief.md"
try worker spec:line --reason why
refused && ok "one whose brief opens with the task is" || fail "a brief's opening line: exit $RC: $ERR"
case $ERR in *"${W5}planwright/flight/"*) ok "for the branch it would start on" ;; *) fail "a brief's opening line: $ERR" ;; esac
printf '%s\n\n/execute-task demo 1\n' "$kept" >"$tmp/brief.md"
try worker spec:quoted --reason why
launched && ok "one that only quotes the line is not" || fail "a quoted line: exit $RC: $ERR"
printf '%s\n' "$kept" >"$tmp/brief.md"

# The brief that starts is the one that was judged, whatever its file holds by
# the time the session's worktree is made.
cat >"$tmp/bin/git" <<STUB
#!/bin/sh
case " \$* " in *" worktree add "*) echo "/execute-task demo 1" >"$tmp/brief.md" ;; esac
exec "$real_git" "\$@"
STUB
chmod +x "$tmp/bin/git"
try worker spec:changed --reason why
rm -f "$tmp/bin/git"
[ "$(cat "$tmp/brief.md")" = "/execute-task demo 1" ] || fail "fixture: the brief's file was not changed"
launched && [ "$(head -n 1 "$(field brief)")" = "$(printf '%s\n' "$kept" | head -n 1)" ] && ok "a launch starts with the brief it was judged by" \
  || fail "a brief whose file changed: exit $RC: $ERR$(cat "$(field brief)" 2>&1)"
printf '%s\n' "$kept" >"$tmp/brief.md"

# Both of the core's switches on: one message names every input that holds.
bound() {
  b_kept=$(grep -v '^fleet_host_max_live_workers:' "$tracked")
  printf '%s\nfleet_host_max_live_workers: %s\n' "$b_kept" "$1" >"$tracked"
}
bound 1
# A store that has seen a launch knows the check's switch as off.
rules_live "$fleet" "$tmp/store-both"
: >"$fleet/mission-control/launch-check-live"
try worker spec:both
refused && ok "with the launch check live too, one refusal" || fail "both live: exit $RC: $ERR"
case $ERR in *"bound: "*"purpose: it names no goal"*) ok "names both holds" ;; *) fail "both live: $ERR" ;; esac
bound off
try worker spec:admitted --goal fast-ci
launched && ok "and one that names a goal is admitted" || fail "both live, a goal: exit $RC: $ERR"
row_has goal fast-ci "with the goal on its row"
try worker demo:task-1 --reason why
refused && case $ERR in *"$W5"*) true ;; *) false ;; esac && ok "and a signed task is refused there too" || fail "both live, a signed task: exit $RC: $ERR"

# A session that is told of a spec's pull request works on a branch of its own.
spec_branch=planwright/demo/spec
git clone -q --bare "$repo" "$tmp/origin.git" \
  && git -C "$repo" remote add origin https://github.com/acme/widgets \
  && git -C "$repo" config "url.$tmp/origin.git.insteadOf" https://github.com/acme/widgets \
  && git -C "$repo" fetch -q origin && git -C "$repo" remote set-head origin main >"$tmp/head" || fail "fixture: no origin"
cat >"$tmp/bin/gh" <<STUB
#!/bin/sh
case " \$* " in
  *" --head $spec_branch "*) echo 1 ;;
  " pr "*) ;;
  *) echo '[{"number":7,"user":{"login":"a","type":"User"},"state":"open","head":{"ref":"$spec_branch","sha":"x","repo":{"full_name":"acme/widgets"}},"base":{"ref":"main","repo":{"full_name":"acme/widgets"}},"title":"t"}]' ;;
esac
STUB
chmod +x "$tmp/bin/gh"
printf '/execute-task demo 1\n' >"$tmp/brief.md"
for deciding in "with both switches on" "with the rules' alone"; do
  try worker "spec:onto-${deciding##* }" --reason why --spec-branch "$spec_branch"
  refused && case $ERR in *"${W5}planwright/flight/"*) true ;; *) false ;; esac \
    && ok "a launch is judged for the branch its session is placed on, $deciding" || fail "a spec's pull request, $deciding: exit $RC: $ERR"
  rm -f "$fleet/mission-control/launch-check-live"
done
rm -f "$tmp/bin/gh"
printf '%s\n' "$kept" >"$tmp/brief.md"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-mission-control-launch-rules"
