#!/bin/bash
# Tests for what a `relaunch --as-launched` (scripts/fleet-streamjson.sh) looks
# at again once it asked for the stop.
#
#   i1 (REQ-H1.7): the processes recorded before the stop are the supervisor,
#       its tick and all of the session's own; a stop that ended only one of
#       them leaves the restart half-way. They are recorded with a ps that
#       takes no -ww and cuts the arguments too, where there is a procfs.
#   i2 (REQ-H1.7, REQ-H1.8): a part of the launch record that differs after the
#       resume holds the messages back and is named, with a diff that writes
#       the unified form alone too.
#   i3 (REQ-H1.7): so does an instruction nobody can tell about once the session
#       has ended.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

# held <case> <needle>: the last relaunch came back, sent nothing and says why.
held() {
  [ "$rc" = 5 ] || fail "$1: exit $rc, want 5: $(cat "$tmp/err")"
  [ "$(cut -d' ' -f1 "$wdir/restart")" = held ] || fail "$1: the restart stands at $(cat "$wdir/restart")"
  { grep -qF -- "$2" "$tmp/err" && grep -q "$short" "$tmp/err"; } || fail "$1: the report does not say '$2': $(cat "$tmp/err")"
  alive "$(pid_of worker.pid)" || fail "$1: the session does not run"
  ! conv_holds 'planwright restart' || fail "$1: the session was sent something"
}
child_of() { ps -A -o pid=,ppid= | awk -v p="$1" '$2 == p { print $1; exit }'; }
# parent_below <pid>: the child of it that has one itself.
parent_below() {
  ps -A -o pid=,ppid= | awk -v p="$1" '{ up[$1] = $2 } END { for (c in up) if (up[up[c]] == p) { print up[c]; exit } }'
}
# tick_of <pid>: the child of it that is a tick. busybox ps has no -ww.
tick_of() {
  for t in $(ps -A -o pid=,ppid= | awk -v p="$1" '$2 == p { print $1 }'); do
    if [ -r "/proc/$t/cmdline" ]; then t_args=$(tr '\000' ' ' <"/proc/$t/cmdline"); else t_args=$(ps -ww -o args= -p "$t"); fi
    case $t_args in *' _tick '*) printf '%s\n' "$t" ;; esac
  done
}

launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "setup: the launch failed: $(cat "$tmp/err")"
steer 'waits' || fail "setup: $(cat "$tmp/err")"
short=$(printf '%s' "$steer_id" | cut -c1-8)

# The same planwright but for a stop that ends one process and fails.
real=$SJ
root=$(cd "$here/.." && pwd -P)
mkdir -p "$tmp/tree" && cp -R "$root/scripts" "$root/config" "$root/hooks" "$root/libexec" "$root/core" "$root/.claude-plugin" "$tmp/tree/"
stage_shell_bodies "$tmp/tree/scripts"
sup=$(pid_of supervisor.pid)
pid=$(pid_of worker.pid)
tick=$(tick_of "$sup")
child=$(parent_below "$pid")
last=$(child_of "$child")
{ [ -n "$tick" ] && [ -n "$last" ]; } || fail "i1: setup: the session has no tick, or no process below its own"
printf '\nrelease_processes() { kill -KILL %s; return 1; }\n' "$last" >>"$tmp/tree/scripts/fleet-stop-lib.sh"
SJ=$tmp/tree/scripts/fleet-streamjson.sh
mkdir "$tmp/narrow"
if [ -r /proc/self/cmdline ]; then
  cat >"$tmp/narrow/ps" <<EOF
#!/bin/sh
case " \$* " in
  *' -ww '*) echo 'ps: unrecognized option: w' >&2; exit 1 ;;
  *args=*) "$(command -v ps)" "\$@" | cut -c1-40 ;;
  *) exec "$(command -v ps)" "\$@" ;;
esac
EOF
  chmod +x "$tmp/narrow/ps"
fi
rc=0
sj CLAUDE_PLUGIN_ROOT="$root" PATH="$tmp/narrow:$PATH" -- relaunch "$w" --as-launched --grace 1 >"$tmp/out" 2>"$tmp/err" || rc=$?
SJ=$real
[ "$rc" = 6 ] || fail "i1: exit $rc, want the stop's 6: $(cat "$tmp/err")"
for p in "$sup" "$tick" "$pid" "$child" "$last"; do
  cut -f1 "$wdir/restart.d/before/processes" | grep -qx "$p" || fail "i1: process $p of the session was not recorded: $(cat "$wdir/restart.d/before/processes")"
done
grep -q 'ended only part' "$tmp/err" || fail "i1: it says $(cat "$tmp/err")"
[ "$(cut -d' ' -f1 "$wdir/restart")" = halfway ] || fail "i1: the restart stands at $(cat "$wdir/restart")"
alive "$pid" || fail "i1: setup: the session ended"
rm "$wdir/restart"
echo "ok: i1 a stop that ended only part of the session stands half-way (REQ-H1.7)"

# The first git call after the session ended, which the resume makes, changes
# the settings before it.
mkdir -p "$tmp/hook"
cat >"$tmp/hook/git" <<EOF
#!/bin/sh
if [ -e "$tmp/armed" ] && [ ! -e "$wdir/worker.pid" ]; then
  rm "$tmp/armed"
  printf '{"permissions":{"allow":["Bash(true)","Bash(rm:*)"]}}\n' >"$claude/settings.json"
fi
exec "$(command -v git)" "\$@"
EOF
printf '#!/bin/sh\nexec "%s" -u "$@"\n' "$(command -v diff)" >"$tmp/hook/diff"
chmod +x "$tmp/hook/git" "$tmp/hook/diff"
cp "$claude/settings.json" "$tmp/settings"
: >"$tmp/armed"
rc=0
sj PATH="$tmp/hook:$PATH" -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ ! -e "$tmp/armed" ] || fail "i2: setup: nothing was changed between stop and resume"
held i2 'the launch record: user settings: permissions'
rm "$wdir/restart"
cp "$tmp/settings" "$claude/settings.json"
echo "ok: i2 a launch record that differs after the resume holds the messages (REQ-H1.7, REQ-H1.8)"

sj -- stop "$w" --grace 2 >"$tmp/out" 2>&1 || fail "i3: setup: the stop failed: $(cat "$tmp/out")"
launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 SHIM_LAST_HALF=1 || fail "i3: setup: the launch failed: $(cat "$tmp/err")"
steer 'read or not' || fail "i3: setup: $(cat "$tmp/err")"
short=$(printf '%s' "$steer_id" | cut -c1-8)
rc=0
sj -- relaunch "$w" --as-launched --grace 5 >"$tmp/out" 2>"$tmp/err" || rc=$?
held i3 "whether it read instruction $short"
echo "ok: i3 an instruction nobody can tell about holds the messages (REQ-H1.7)"
