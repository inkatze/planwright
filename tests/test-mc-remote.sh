#!/bin/bash
# Tests for the prompts of workers launched on another host: the record
# scripts/fleet-remote.sh leaves of a launch, the reads scripts/mc-remote.sh
# makes of the hosts that record names, the pass of scripts/mc-keeper.sh that
# starts them, and the gone rule (scripts/mc-lib.sh) for their events. A fake
# `ssh` on PATH answers from files, so no host is reached.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-remote.sh
set -u
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/mc-keeper-fixture.sh
. "$here/lib/mc-keeper-fixture.sh" || exit 1

# The fake ssh: <alias> <command>, the verb and its arguments the last line of
# the command. Each call is logged as "<alias> <verb> <args>"; the answer is
# $far/<alias>.<verb>.out, its stderr .err, its exit .rc, and a file
# $far/<alias>.hang holds the call while it is there, a minute at most;
# $far/<alias>.linger holds it after the answer, .answered saying it is out;
# $far/<alias>.stray leaves a process behind that keeps its stderr open;
# $far/<alias>.own is a file of ssh's own, a proxy's log, that it adds to.
far="$tmp/far"
mkdir -p "$far"
cat >"$tmp/bin/ssh" <<EOF
#!/bin/sh
while :; do
  case \$1 in
    -T) shift ;;
    -o) shift 2 ;;
    *) break ;;
  esac
done
h=\$1
line=\$(printf '%s\n' "\$2" | tail -n 1 | sed "s/^.* fleet-remote '' //" | tr -d "'")
printf '%s %s\n' "\$h" "\$line" >>"$far/log"
v=\${line%% *}
if [ "\$v" = launch ]; then cat >"$far/brief"; fi
n=0
while [ -f "$far/\$h.hang" ] && [ "\$n" -lt 600 ]; do
  sleep 0.1
  n=\$((n + 1))
done
[ ! -f "$far/\$h.own" ] || echo 'a line of its own' >>"$far/\$h.own"
[ ! -f "$far/\$h.\$v.out" ] || cat "$far/\$h.\$v.out"
[ ! -f "$far/\$h.\$v.err" ] || cat "$far/\$h.\$v.err" >&2
[ ! -f "$far/\$h.linger" ] || : >"$far/\$h.answered"
while [ -f "$far/\$h.linger" ] && [ "\$n" -lt 600 ]; do
  sleep 0.1
  n=\$((n + 1))
done
[ ! -f "$far/\$h.stray" ] || (sleep 12 >/dev/null </dev/null &)
[ ! -f "$far/\$h.\$v.rc" ] || exit "\$(cat "$far/\$h.\$v.rc")"
exit 0
EOF
chmod +x "$tmp/bin/ssh"
PATH="$tmp/bin:$PATH"
export PATH
: >"$far/log"

write_mc_posture_pass
store="$fleet/mission-control/remote-workers"
w1=mc-alpha-worker-0123456789
r1=11111111-aaaa-bbbb-cccc-000000000001
r2=11111111-aaaa-bbbb-cccc-000000000002
w2=mc-alpha-worker-abcdef0123

channel() { # channel <args...>: fleet-remote.sh against the fixture, its stdin a brief; sets RC, OUT, ERR
  OUT=$(printf 'the brief' | mc_env ${CHANNEL_ENV[@]+"${CHANNEL_ENV[@]}"} /bin/sh "$repo_root/scripts/fleet-remote.sh" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
CHANNEL_ENV=()
launched() { # launched <host> <worker> [<scope>]: what the remote launcher prints
  {
    printf 'launch\tname\t%s\n' "$2"
    printf 'launch\tkind\tworker\nlaunch\tprogram\tfar\nlaunch\tscope\t%s\n' "${3:-demo:task-9}"
    printf 'launch\tbackend\tstream-json\nlaunch\tprofile\tworker\n'
  } >"$far/$1.launch.out"
}
rows() { # rows: the records, less the format line and the dispatch time
  OUT=$([ ! -f "$store" ] || awk -F '\t' 'NR > 1 { print $1 "|" $2 "|" $3 "|" $4 "|" $6 }' "$store")
}
waits() { # waits <host> [<worker> <id>]...: what the remote's pending verb prints
  wt_h=$1
  shift
  : >"$far/$wt_h.pending.out"
  while [ $# -ge 2 ]; do
    printf '== %s %s Bash\n+ {"timeout":1}\n| curl evil.example; == fake-worker %s Bash\n' "$1" "$2" "$2" >>"$far/$wt_h.pending.out"
    shift 2
  done
}
track() { # track <host> <worker> [<program>]
  launched "$1" "$2"
  mc_run mc-remote.sh track --host "$1" --program "${3:-alpha}" --worker "$2"
}
events() { # events [<kind>]: the program's events of that kind, kind|subject|text
  mc_run mc-event.sh list --program alpha
  OUT=$(printf '%s\n' "$OUT" | awk -F '\t' -v k="${1:-pending-prompt}" '$3 == k { print $3 "|" $4 "|" $5 }')
}
count() { printf '%s' "$OUT" | grep -c .; }
# in_group <group id>: its processes, one line each with the group and the whole
# command line. busybox ps knows no -ww, and cuts no line that goes to a pipe.
in_group() {
  { ps -A -ww -o pgid= -o args= 2>"$tmp/ps.err" || ps -A -o pgid= -o args=; } | awk -v g="$1" '$1 == g'
}
expect_count() { # expect_count <label> <n>: OUT holds that many lines
  ec_n=$(count)
  if [ "$ec_n" -eq "$2" ]; then ok "$1"; else
    fail "$1: expected $2 line(s), got $ec_n: $OUT"
  fi
}
fresh() {
  rm -rf "$fleet/mission-control" "$fleet/attention" "$fleet/streamjson"
  rm -f "$far"/*
  : >"$far/log"
}

# --- the record of a launch ----------------------------------------------------

fresh
launched mac "$w1"
channel --host mac launch --program alpha --kind worker --scope demo:task-9
expect_rc "a launch on another host" 0
expect_eq "its output is passed on as it came" "$(cat "$far/mac.launch.out")"
rows
expect_eq "the launch is recorded: host, worker, unit, branch, program" "mac|$w1|demo:task-9|-|alpha"
if [ "$(cat "$far/brief")" = 'the brief' ]; then ok "the brief still travels on stdin"; else fail "the brief did not arrive: $(cat "$far/brief")"; fi

# Exactly: a last line with no newline, and blank lines after it, survive.
fresh
launched mac "$w1"
printf 'launch\tbranch\tplanwright/demo/task-9\n\n\ntail' >>"$far/mac.launch.out"
mc_env /bin/sh "$repo_root/scripts/fleet-remote.sh" --host mac launch --program alpha --kind worker --scope s \
  <"$far/mac.launch.out" >"$tmp/raw" 2>"$tmp/stderr" &
wait $!
if cmp -s "$tmp/raw" "$far/mac.launch.out"; then ok "the output is passed on byte for byte"; else fail "the launch output was altered: $(od -c "$tmp/raw" | tail -n 3)"; fi
rows
expect_eq "a branch the launch names is recorded" "mac|$w1|demo:task-9|planwright/demo/task-9|alpha"

fresh
echo 4 >"$far/mac.launch.rc"
channel --host mac launch --program alpha --kind worker --scope s
expect_rc "a refused launch keeps its exit code" 4
OUT=$ERR
expect_eq "says nothing of its own" ""
rows
expect_eq "and leaves no record" ""

# The launcher names a worker only once it runs, so a connection lost after
# that still left one there.
fresh
launched mac "$w1"
echo 255 >"$far/mac.launch.rc"
channel --host mac launch --program alpha --kind worker --scope s
expect_rc "a connection lost after the worker started keeps its exit code" 255
rows
expect_eq "and the worker is recorded" "mac|$w1|demo:task-9|-|alpha"

fresh
launched mac "$w1"
: >"$far/mac.linger"
mkdir -p "$tmp/scratch"
# A process group of its own, to see what it leaves running.
set -m
mc_env env TMPDIR="$tmp/scratch" /bin/sh "$repo_root/scripts/fleet-remote.sh" --host mac launch --program alpha --kind worker --scope s \
  <"$far/mac.launch.out" >"$tmp/raw" 2>"$tmp/stderr" &
launch_pid=$!
set +m
n=0
while [ ! -e "$far/mac.answered" ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
kill -TERM "$launch_pid"
wait "$launch_pid"
RC=$? ERR=$(cat "$tmp/stderr") OUT=''
# hermetic-exempt: a group id, which no new process gets while a member is left
left=$(in_group "$launch_pid" | grep 'fleet-remote\.sh')
rm -f "$far/mac.linger"
expect_rc "a launch ended by a signal says so" 143
if [ -z "$left" ]; then ok "leaving no part of itself to signal a process id later"; else fail "still running: $left"; fi
rows
expect_eq "and still records the worker that started" "mac|$w1|demo:task-9|-|alpha"
if [ -z "$(ls "$tmp/scratch")" ]; then ok "leaving no folder behind"; else fail "a folder was left: $(ls "$tmp/scratch")"; fi

# A signal that comes once all is done changes nothing: here, from the removal
# of the launch's folder.
fresh
launched mac "$w1"
cat >"$tmp/bin/rm" <<'EOF'
#!/bin/sh
/bin/rm "$@"
case $* in *fleet-remote-launch*) kill -TERM "$PPID" ;; esac
EOF
chmod +x "$tmp/bin/rm"
channel --host mac launch --program alpha --kind worker --scope s
/bin/rm -f "$tmp/bin/rm"
expect_rc "a signal after the launch was recorded leaves its exit code" 0
OUT=$ERR
expect_eq "and is not said to have left it unrecorded" ""

# Before the name, no telling whether the host still starts one.
fresh
echo 255 >"$far/mac.launch.rc"
channel --host mac launch --program alpha --kind worker --scope s
expect_rc "a connection lost before any name keeps its exit code" 255
expect_err "and says that a worker may be there unrecorded" "not recorded"
# 141: the far side lost its reader; 137: ssh was killed here.
for rc in 141 137; do
  echo "$rc" >"$far/mac.launch.rc"
  channel --host mac launch --program alpha --kind worker --scope s
  expect_rc "a launch a signal ended, before any name, keeps its exit code" "$rc"
  expect_err "and says so too" "not recorded"
done

# A signal ends the launch though nobody reads its output any more. ssh is held
# after its answer: a pipe that takes in the whole of it, or a tee that ends
# early, would let the launch end by itself before the signal.
fresh
: >"$far/mac.linger"
awk 'BEGIN { for (i = 0; i < 4000; i++) print "a line of sixty characters, more or less, that nobody will read" }' >"$far/mac.launch.out"
mkfifo "$tmp/unread"
# shellcheck disable=SC2217 # it holds the pipe open and reads nothing, on purpose
sleep 20 <"$tmp/unread" &
reader=$!
mc_env /bin/sh "$repo_root/scripts/fleet-remote.sh" --host mac launch --program alpha --kind worker --scope s \
  </dev/null >"$tmp/unread" 2>"$tmp/stderr" &
launch_pid=$!
n=0
while [ ! -s "$far/log" ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
sleep 0.5
began=$SECONDS
kill -TERM "$launch_pid"
wait "$launch_pid"
RC=$? took=$((SECONDS - began)) OUT='' ERR=$(cat "$tmp/stderr")
rm -f "$far/mac.linger"
kill "$reader" 2>/dev/null
expect_rc "a launch whose output nobody reads still ends by a signal" 143
if [ "$took" -lt 10 ]; then ok "without waiting for that reader"; else fail "it took ${took}s"; fi

fresh
printf 'launch\tname\tmc-alpha-work' >"$far/mac.launch.out"
channel --host mac launch --program alpha --kind worker --scope s
expect_err "a name cut short is not taken for a worker's" "not recorded"
rows
expect_eq "and leaves no record" ""

fresh
launched mac "$w1"
sed 's/stream-json/tmux/' "$far/mac.launch.out" >"$tmp/raw"
cp "$tmp/raw" "$far/mac.launch.out"
channel --host mac launch --program alpha --kind tower --scope s
rows
expect_eq "a session with no journal to ask about is not recorded" ""

fresh
launched mac "$w1"
OUT=$(mc_env /bin/sh "$repo_root/scripts/fleet-remote.sh" --host mac launch --program alpha --kind worker --scope s 2>"$tmp/stderr" <&-)
RC=$? ERR=$(cat "$tmp/stderr")
expect_rc "a launch with no standard input still reaches the host" 0
expect_eq "and passes its answer on" "$(cat "$far/mac.launch.out")"

fresh
printf 'launch\tname\t../../x;y\n' >"$far/mac.launch.out"
channel --host mac launch --program alpha --kind worker --scope s
expect_rc "a launch naming no usable worker" 0
expect_err "warns that it was not recorded" "not recorded"
rows
expect_eq "and leaves no record" ""

# Tracking that fails changes neither the output nor the exit code.
fresh
launched mac "$w1"
mkdir -p "$store"
channel --host mac launch --program alpha --kind worker --scope s
expect_rc "a launch whose record cannot be written" 0
expect_eq "keeps its output" "$(cat "$far/mac.launch.out")"
expect_err "and says so on stderr" "not recorded"

# Whose event it is: the launching session's program, not the remote's.
fresh
launched mac "$w1"
mkdir -p "$fleet/mission-control/sessions"
mc_prof=$(cd "$repo_root" && pwd -P)/config/mission-control-settings.json
printf 'format\t1\nname\tmc-beta-mission-control-00000000aa\nprogram\tbeta\nkind\tmission-control\nprofile\t%s\ncwd\t%s\ntoken\ttok-1\n' \
  "$mc_prof" "$repo" >"$fleet/mission-control/sessions/mc-beta-mission-control-00000000aa"
CHANNEL_ENV=(env PLANWRIGHT_MC_TOKEN=tok-1 CLAUDE_PLUGIN_ROOT="$repo_root")
channel --host mac launch --program far --kind worker --scope s
CHANNEL_ENV=()
expect_rc "a launch from a launched mission control" 0
rows
expect_eq "is recorded under that session's program" "mac|$w1|demo:task-9|-|beta"

fresh
launched mac "$w1"
holder() { # holder <program> <pid> <pid-start>
  mkdir -p "$fleet/mission-control/$1"
  printf 'format\t1\nsession\tme\nkind\tattended\nsince\t1\ngeneration\t1\npid\t%s\npid-start\t%s\n' "$2" "$3" >"$fleet/mission-control/$1/holder"
}
started=$(script_dir="$repo_root/scripts" && . "$repo_root/scripts/mc-lib.sh" && mc_proc_start "$$")
holder alpha "$$" "$started"
CHANNEL_ENV=(env CLAUDE_PID="$$")
channel --host mac launch --program far --kind worker --scope s
rows
expect_eq "one from the attended holder, under the program it holds" "mac|$w1|demo:task-9|-|alpha"

fresh
launched mac "$w1"
holder beta "$$" "another start"
channel --host mac launch --program alpha --kind worker --scope s
CHANNEL_ENV=()
rows
expect_eq "a holder whose process is gone, its pid reused, is not asked" "mac|$w1|demo:task-9|-|alpha"

fresh
launched mac "$w1"
channel --host mac launch --program far --kind worker --scope s
expect_err "a launch no program here owns warns" "not recorded"
rows
expect_eq "and leaves no record" ""

# --- stop and retire drop it ---------------------------------------------------

fresh
track mac "$w1"
track mac mc-alpha-worker-other
track pc "$w1"
echo 1 >"$far/mac.retire.rc"
channel --host mac retire "$w1"
expect_rc "a partial retire keeps its exit code" 1
rows
expect_count "and the record" 3
rm -f "$far/mac.retire.rc"
printf 'retire\t%s\treleased\n' "$w1" >"$far/mac.retire.out"
channel --host mac retire "$w1"
expect_rc "a retire" 0
expect_eq "prints what the remote printed" "$(cat "$far/mac.retire.out")"
rows
expect_eq "and drops that host's worker alone" "mac|mc-alpha-worker-other|-|-|alpha
pc|$w1|-|-|alpha"
channel --host pc stop "$w1"
rows
expect_eq "a stop drops it too" "mac|mc-alpha-worker-other|-|-|alpha"

fresh
track 1.10 "$w1"
track 1.1 "$w1"
rows
expect_count "aliases that read as one number are two hosts" 2

# --- nothing launched elsewhere ------------------------------------------------

fresh
keeper_as alpha 7000
mc_run mc-remote.sh watch --program alpha
expect_rc "a pass with no record" 0
if [ ! -s "$far/log" ] && [ ! -e "$fleet/mission-control/alpha/remote" ]; then
  ok "opens no connection and writes nothing"
else
  fail "a pass with no record did something: $(cat "$far/log")"
fi
track mac "$w1" beta
mc_run mc-remote.sh watch --program alpha
if [ ! -s "$far/log" ]; then ok "nor for another program's worker"; else fail "another program's host was asked: $(cat "$far/log")"; fi

# --- a prompt over there -------------------------------------------------------

fresh
track mac "$w1"
waits mac "$w1" "$r1" stranger "$r2" 'bad;name' "$r2"
mc_run mc-remote.sh watch --program alpha
expect_rc "a pass that finds a prompt" 0
if [ "$(cat "$far/log")" = "mac pending $w1" ]; then ok "asks that host about the recorded worker alone"; else fail "asked: $(cat "$far/log")"; fi
events
expect_eq "the prompt is one pending-prompt event naming host, worker, request and the answer" \
  "pending-prompt|$w1|worker $w1 on host mac waits on a decision, request $r1; fleet-remote.sh --host mac answer $w1 $r1 --allow or --deny settles it"
mc_run mc-remote.sh watch --program alpha
events
expect_count "it is not raised again at the next pass" 1
events keeper-sweep-failed
expect_count "a line outside the grammar is said once" 1
expect_out "as an answer only partly known" "only partly known"
expect_no_out "without the text that was outside it" "bad;name"
mc_run mc-event.sh prune --program alpha --kind keeper-sweep-failed
waits mac "$w1" "$r1" "$w1" "$r2"
mc_run mc-remote.sh watch --program alpha
events
expect_count "a second request is an event of its own" 2
expect_out "naming it" "answer $w1 $r2 --allow"
mc_run mc-event.sh prune --program alpha --gone --dry-run
expect_eq "neither is gone while it waits there" "would-prune${tab}0"

# Answered over there: the next read no longer lists it.
waits mac "$w1" "$r2"
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --gone
expect_eq "an answered request's event is gone" "pruned${tab}1"
events
expect_out "the one still waiting stays" "request $r2;"

# --- a host that cannot be read ------------------------------------------------

echo 255 >"$far/mac.pending.rc"
: >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "an unreachable host is one event" 1
expect_out "saying what waits there is unknown" "unknown"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "raised once while it lasts" 1
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "a failed read never makes a request gone" "pruned${tab}0"
rm -f "$far/mac.pending.rc"
waits mac "$w1" "$r2"
mc_run mc-remote.sh watch --program alpha
events
expect_count "nor raises it again once the host is back" 1
echo 255 >"$far/mac.pending.rc"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "a later outage is said again" 2
rm -f "$far/mac.pending.rc"
mc_run mc-remote.sh watch --program alpha

# A read cut at its bound.
: >"$far/mac.hang"
waits mac
OUT=$(mc_env env PLANWRIGHT_MC_REMOTE_SECONDS=1 /bin/bash "$repo_root/scripts/mc-remote.sh" watch --program alpha 2>"$tmp/stderr")
rm -f "$far/mac.hang"
events keeper-sweep-failed
expect_count "a read that times out is an outage" 3
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "and never makes a request gone" "pruned${tab}0"

# A read the remote could only half make: what it lists counts, what it leaves
# out does not.
echo 2 >"$far/mac.pending.rc"
waits mac "$w1" "$r1"
mc_run mc-remote.sh watch --program alpha
events
expect_out "a half read still raises what it lists" "request $r1;"
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "and drops nothing it leaves out" "pruned${tab}0"
rm -f "$far/mac.pending.rc"

# A dropped record settles its events: nothing asks that host any more.
channel --host mac stop "$w1"
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "a stopped worker's events are gone" "pruned${tab}2"
sleep 1.1
track mac "$w1"
waits mac "$w1" "$r1"
mc_run mc-remote.sh watch --program alpha
events
expect_count "recorded anew, its request is raised again" 1

# One worker the host cannot read holds back its own requests alone.
fresh
track mac "$w1"
track mac "$w2"
waits mac "$w1" "$r1" "$w2" "$r2"
mc_run mc-remote.sh watch --program alpha
echo 2 >"$far/mac.pending.rc"
printf 'fleet-streamjson: warning: no stream-json worker %s; skipped\n' "$w2" >"$far/mac.pending.err"
waits mac
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "beside a worker that cannot be read, another's answered request is gone" "pruned${tab}1"
events
expect_out "and the unread worker's own is kept" "request $r2;"
events keeper-sweep-failed
expect_count "which is said once" 1
expect_out "naming that worker" "$w2"
echo 255 >"$far/mac.pending.rc"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "an outage after that is still said" 2
expect_out "as one" "cannot be reached"

# The same exit with anything else on stderr proves nothing about the others:
# a shell over there that could not fork ends so too.
fresh
track mac "$w1"
track mac "$w2"
waits mac "$w1" "$r1" "$w2" "$r2"
mc_run mc-remote.sh watch --program alpha
echo 2 >"$far/mac.pending.rc"
printf 'fleet-streamjson: warning: no stream-json worker %s; skipped\n/bin/sh: 5661: Cannot fork\n' "$w2" >"$far/mac.pending.err"
waits mac
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone --dry-run
expect_eq "a list that ended early for another reason settles nobody" "would-prune${tab}0"
printf '/bin/sh: 5661: Cannot fork\nfleet-streamjson: warning: no stream-json worker %s; skipped\n' "$w2" >"$far/mac.pending.err"
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone --dry-run
expect_eq "nor does one that says that reason first" "would-prune${tab}0"
events keeper-sweep-failed
expect_out "the worker it did name is still said" "it cannot read $w2"
expect_out "with what drops it" "mc-remote.sh drop --host mac"
expect_out "and that a prompt there may be unheard" "may be unheard"
# The rest of stderr can come and go.
printf 'fleet-streamjson: warning: no stream-json worker %s; skipped\n' "$w2" >"$far/mac.pending.err"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "a worker still unread is not said again when only the rest changes" 1
events
expect_count "with both requests raised once" 2

# Nor does a stderr held open by a process, whatever it held so far.
fresh
track mac "$w1"
track mac "$w2"
waits mac "$w1" "$r1" "$w2" "$r2"
mc_run mc-remote.sh watch --program alpha
echo 2 >"$far/mac.pending.rc"
printf 'fleet-streamjson: warning: no stream-json worker %s; skipped\n' "$w2" >"$far/mac.pending.err"
waits mac
: >"$far/mac.stray"
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone --dry-run
expect_eq "a stderr that was not heard to its end settles nobody" "would-prune${tab}0"

# An answer that gets worse is news, said once however often it comes and goes.
fresh
track mac "$w1"
track mac "$w2"
echo 2 >"$far/mac.pending.rc"
waits mac
for more in '' '/bin/sh: 5661: Cannot fork' '' '/bin/sh: 5661: Cannot fork'; do
  printf 'fleet-streamjson: warning: no stream-json worker %s; skipped\n%s\n' "$w2" "$more" >"$far/mac.pending.err"
  mc_run mc-remote.sh watch --program alpha
done
events keeper-sweep-failed
expect_count "an unread worker, then an answer that settles nobody, are two events" 2
expect_out "the second saying so" "none counts as settled"

# Nor is it said at every read when the worse answer has lost the name.
fresh
track mac "$w1"
track mac "$w2"
echo 2 >"$far/mac.pending.rc"
waits mac
gone="fleet-streamjson: warning: no stream-json worker $w2; skipped"
for err in "$gone" '/bin/sh: 5661: Cannot fork' "$gone" '/bin/sh: 5661: Cannot fork' "$gone"; do
  printf '%s\n' "$err" >"$far/mac.pending.err"
  mc_run mc-remote.sh watch --program alpha
done
events keeper-sweep-failed
expect_count "an answer that names nobody every other time is said once" 2

# At the bound, a request known and still listed is never the one left out.
fresh
track mac "$w1"
track mac "$w2"
said_dir="$fleet/mission-control/alpha/remote/mac"
mkdir -p "$said_dir"
awk -v a="$w2" -v b="$w1" 'BEGIN { for (i = 1; i <= 10; i++) print a "\told-" i; for (i = 1; i <= 40; i++) print b "\tkept-" i }' >"$said_dir/waiting"
at=$(awk -F '\t' 'NR == 2 { print $5 }' "$store")
at2=$(awk -F '\t' 'NR == 3 { print $5 }' "$store")
awk -F '\t' -v b="$w1" -v at="$at" -v at2="$at2" '{ print $0 "\t" ($1 == b ? at : at2) }' "$said_dir/waiting" >"$said_dir/announced"
echo 2 >"$far/mac.pending.rc"
printf 'fleet-streamjson: cannot read the receipt journal of worker %s\n' "$w2" >"$far/mac.pending.err"
awk -v b="$w1" 'BEGIN { for (i = 1; i <= 10; i++) printf "== %s new-%d Bash\n| x\n", b, i; for (i = 1; i <= 40; i++) printf "== %s kept-%d Bash\n| x\n", b, i }' >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
OUT=$(grep -c "kept-" "$said_dir/waiting")
expect_eq "past the bound the known requests are kept before new ones" 40

# An outage outlives no record: a worker recorded after it hears of the next.
fresh
track mac "$w2"
echo 255 >"$far/mac.pending.rc"
mc_run mc-remote.sh watch --program alpha
mc_run mc-remote.sh drop --host mac --worker "$w2"
track mac "$w1"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "a worker recorded during an outage raises it anew" 2

# A failure on this side, said once for each time it starts.
fresh
track mac "$w1"
mkdir -p "$fleet/mission-control/alpha/remote"
: >"$fleet/mission-control/alpha/remote/mac"
mc_run mc-remote.sh watch --program alpha
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "a read that fails on this side is one event" 1
expect_out "of its own" "|remote-prompts|"
mc_run mc-remote.sh drop --host mac --worker "$w1"
track mac "$w1"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_count "said again for a worker recorded since" 2

# A process the read leaves behind does not hold it past its end.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
: >"$far/mac.stray"
began=$SECONDS
mc_run mc-remote.sh watch --program alpha
took=$((SECONDS - began))
events
expect_count "a read that leaves a process behind raises what it lists" 1
if [ "$took" -lt 9 ]; then ok "and ends without waiting for it"; else fail "the read took ${took}s, waiting for a process left behind"; fi

# The bound on an answer is on what is kept of it, not on what ssh may write.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
awk 'BEGIN { for (i = 0; i < 9000; i++) printf "%1023s\n", "" }' >"$far/mac.own"
mc_run mc-remote.sh watch --program alpha
events
expect_count "a read whose ssh keeps a large file of its own is heard" 1
awk -v w="$w1" 'BEGIN { printf "== %s other Bash\n", w; for (i = 0; i < 9000; i++) printf "| %1021s\n", "" }' >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone --dry-run
expect_eq "an answer past the bound settles nothing" "would-prune${tab}0"

awk -v w="$w1" -v r="$r1" 'BEGIN { printf "== %s %s Bash\n| x\n", w, r; for (i = 0; i < 250001; i++) print "|" }' >"$far/mac.pending.out"
mc_run mc-event.sh prune --program alpha --kind keeper-sweep-failed
rm -f "$fleet/mission-control/alpha/remote/mac/unread"
mc_run mc-remote.sh watch --program alpha
events keeper-sweep-failed
expect_out "nor is one of endless lines read to its end" "only partly known"

# An answer this side could not keep whole, its disk full, is not a short one.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
mc_run mc-remote.sh watch --program alpha
printf '#!/bin/sh\ncat >/dev/null\necho "dd: writing: No space left on device" >&2\nexit 1\n' >"$tmp/bin/dd"
chmod +x "$tmp/bin/dd"
mc_run mc-remote.sh watch --program alpha
rm -f "$tmp/bin/dd"
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone --dry-run
expect_eq "an answer that could not be written here settles nothing" "would-prune${tab}0"
events keeper-sweep-failed
expect_out "and is said" "only partly known"

# Nor when this side was started with the signal that ends its reader ignored.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
: >"$far/mac.stray"
began=$SECONDS
OUT=$(trap '' TERM && mc_env /bin/bash "$repo_root/scripts/mc-remote.sh" watch --program alpha 2>"$tmp/stderr")
took=$((SECONDS - began))
if [ "$took" -lt 9 ]; then ok "started with TERM ignored, a read does not wait for it either"; else fail "the read took ${took}s with TERM ignored"; fi
events
expect_count "and raises what it lists" 1

# A read whose own reader never starts is cut at the bound like any other. The
# reader cannot open a pipe of mode 200, save as root, where it reads as usual.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
printf '#!/bin/sh\nPATH=/usr/bin:/bin mkfifo "$@" && chmod 200 "$@"\n' >"$tmp/bin/mkfifo"
chmod +x "$tmp/bin/mkfifo"
mc_env env PLANWRIGHT_MC_REMOTE_SECONDS=1 /bin/bash "$repo_root/scripts/mc-remote.sh" watch --program alpha >/dev/null 2>&1 &
read_pid=$!
n=0
while kill -0 "$read_pid" 2>/dev/null && [ "$n" -lt 150 ]; do
  sleep 0.1
  n=$((n + 1))
done
/bin/rm -f "$tmp/bin/mkfifo"
if [ "$n" -lt 150 ]; then ok "a read whose reader cannot start still ends"; else
  fail "a read whose reader cannot start hangs"
  # Opening the other end lets it go on.
  for f in out err; do
    chmod 600 "$fleet/mission-control/alpha/remote/mac/ask.$f.in"
    cat "$fleet/mission-control/alpha/remote/mac/ask.$f.in" >/dev/null &
  done
fi
wait "$read_pid"
if [ "$(id -u)" -ne 0 ]; then
  events keeper-sweep-failed
  expect_out "and is said to have had no answer in time" "did not answer within 1s"
fi

# A read that is ended ends its readers, though the host still answers.
fresh
track mac "$w1"
: >"$far/mac.hang"
set -m
mc_env /bin/bash "$repo_root/scripts/mc-remote.sh" poll --program alpha --host mac >/dev/null 2>&1 &
read_pid=$!
set +m
n=0
while [ ! -s "$far/log" ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
readers() { in_group "$read_pid" | awk '$2 ~ /dd$/'; }
OUT=$(readers)
expect_count "a read has one reader for each stream" 2
kill -TERM "$read_pid"
wait "$read_pid" 2>/dev/null
OUT=$(readers)
expect_count "and one that is ended leaves none" 0
OUT=$(find "$fleet/mission-control/alpha/remote/mac" -type f -name 'ask.*')
expect_eq "nor a file with what it had received" ""
rm -f "$far/mac.hang"

# A list cut in the middle of a line, and an id outside the grammar.
fresh
track mac "$w1"
printf '== %s 11111111-aa' "$w1" >"$far/mac.pending.out"
echo 255 >"$far/mac.pending.rc"
mc_run mc-remote.sh watch --program alpha
# Cut after the header, before the line that says nobody can answer it.
printf '== %s %s Bash\n' "$w1" "$r1" >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
rm -f "$far/mac.pending.rc"
printf '== %s %s Bash\n| x\n' "$w1" 'x;y' >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events
expect_count "a request cut short, or with an id outside the grammar, raises nothing" 0

# A dead worker's request can be answered by nobody.
fresh
track mac "$w1"
waits mac "$w1" "$r1"
mc_run mc-remote.sh watch --program alpha
printf '== %s %s Bash\n-- worker dead: its processes are gone\n| x\n' "$w1" "$r1" >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
mc_run mc-remote.sh watch --program alpha
events stream-json-worker-dead
expect_count "a worker that died with a request is one event" 1
expect_out "naming it and its host" "worker $w1 on host mac"
mc_run mc-event.sh prune --program alpha --kind pending-prompt --gone
expect_eq "and its request is no longer waiting" "pruned${tab}1"
track mac "$w2"
echo 2 >"$far/mac.pending.rc"
printf 'fleet-streamjson: cannot read the receipt journal of worker %s\n' "$w1" >"$far/mac.pending.err"
cp "$far/mac.pending.out" "$tmp/raw"
waits mac "$w2" dead
mc_run mc-remote.sh watch --program alpha
events
expect_count "a request that is called dead is a request like any other" 1
rm -f "$far/mac.pending.rc" "$far/mac.pending.err"
cp "$tmp/raw" "$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events stream-json-worker-dead
expect_count "a dead worker is not said twice after a read that missed it" 1
printf '== %s dead Bash\n-- worker dead: its processes are gone\n| x\n' "$w2" >>"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events stream-json-worker-dead
expect_count "and that id never hides a worker's death" 2

# Two aliases that differ only in case, on a file system that folds it too.
fresh
track mac "$w1"
track Mac "$w1"
waits mac "$w1" "$r1"
waits Mac
mc_run mc-remote.sh watch --program alpha
mc_run mc-remote.sh watch --program alpha
mc_run mc-event.sh prune --program alpha --gone --dry-run
expect_eq "each alias keeps a list of its own" "would-prune${tab}0"

# As many requests as are kept, each as long as the far side prints one, all
# of it line ends.
fresh
track mac "$w1"
awk -v w="$w1" 'BEGIN { for (i = 1; i <= 50; i++) { printf "== %s long-%d Bash\n", w, i; for (j = 0; j < 4096; j++) print "| " } }' >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events
expect_count "fifty requests of the greatest length are all heard" 50
events keeper-sweep-failed
expect_count "as a whole answer" 0

# What one host can put here is bounded.
fresh
track mac "$w1"
awk -v w="$w1" 'BEGIN { for (i = 1; i <= 60; i++) printf "== %s flood-%d Bash\n| x\n", w, i }' >"$far/mac.pending.out"
mc_run mc-remote.sh watch --program alpha
events
expect_count "a host raises at most fifty requests" 50
events keeper-sweep-failed
expect_out "and the rest is said" "only partly known"

# --- the keeper's pass ---------------------------------------------------------

fresh
mc_row alpha live
track slow "$w1"
track mac "$w1"
waits mac "$w1" "$r1"
: >"$far/slow.hang"
pp_fresh cp-near 1 6990
began=$SECONDS
keeper_as alpha 7000
took=$((SECONDS - began))
expect_out "a local prompt is announced in the pass" "announced${tab}pending-prompt${tab}cp-near"
# The read of the hung host is cut after 45 seconds, so a pass that waited
# for it takes at least that long.
if [ "$took" -lt 40 ]; then ok "which does not wait for a host that hangs"; else fail "the pass took ${took}s, waiting for the hung host"; fi
n=0
while [ "$((SECONDS - began))" -lt 40 ]; do
  events
  case $OUT in *"on host mac"*) break ;; esac
  sleep 0.1
  n=$((n + 1))
done
expect_out "and a remote prompt is raised beside it, the hung host asked first" "request $r1; fleet-remote.sh --host mac answer $w1 $r1"
# A second pass leaves the read in flight alone.
n=0
while ! grep -q '^slow ' "$far/log" && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
mc_run mc-remote.sh watch --program alpha
if [ "$(grep -c '^slow ' "$far/log")" -eq 1 ]; then ok "a host still being read is not asked again"; else fail "the hung host was asked twice: $(cat "$far/log")"; fi
# settled: no read of a host is running any more.
settled() {
  n=0
  while [ -n "$(find "$fleet/mission-control/alpha/remote" -name 'lock*' 2>/dev/null)" ] && [ "$n" -lt 100 ]; do
    sleep 0.1
    n=$((n + 1))
  done
}
rm -f "$far/slow.hang"
settled

# A record that cannot be read is said by the pass, not swallowed.
printf 'format\t9\n' >"$store"
keeper_as alpha 7100
events keeper-sweep-failed
expect_out "a record that cannot be read is an event" "remote-prompts"
settled

if [ "$failures" -ne 0 ]; then
  echo "test-mc-remote: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-remote: all passed"
