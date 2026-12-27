#!/bin/bash
# Tests for a `relaunch --as-launched` (scripts/fleet-streamjson.sh) end to end
# where a part around it answers otherwise than at the launch.
#
#   h1 (REQ-H1.8): a session under the sandbox comes back under it; with the
#       sandbox switched off since, the restart is refused.
#   h2 (REQ-H1.8): the restart leaves the head, the branches, the worktrees and
#       the files as they were, and asks the forge nothing.
#   h3 (REQ-H1.7): what the restart must leave as it was cannot be written
#       down: the session is not stopped.
#   h4 (REQ-H1.8): while the session is being stopped, nobody else steers,
#       launches, recovers or relaunches it.
#   h5 (REQ-H1.7, REQ-H1.8): a resume that fails leaves the restart half-way,
#       says so and names the instructions, and the way out works.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

# A planwright whose sandbox, stop, records and broker the case decides, by the
# files in $tmp/say.
root=$(cd "$here/.." && pwd -P)
tree=$tmp/tree
mkdir -p "$tmp/say" "$tree"
cp -R "$root/scripts" "$root/config" "$root/hooks" "$root/libexec" "$root/core" "$root/.claude-plugin" "$tree/"
stage_shell_bodies "$tree/scripts"
SJ=$tree/scripts/fleet-streamjson.sh
cat >"$tree/scripts/sandbox-launch.sh" <<STUB
#!/bin/sh
[ -e "$tmp/say/sandbox" ] || exit 3
while [ \$# -gt 1 ]; do
  case \$1 in --state) state=\$2 ;; --settings) settings=\$2 ;; --scratch) scratch=\$2 ;; esac
  shift 2
done
mkdir -p "\$scratch/record-spool"
jq -c '.sandbox = {enabled: true}' "\$settings" >"\$state/sandbox-settings.json" || exit 1
printf 'settings\t%s\nspool\t%s\n' "\$state/sandbox-settings.json" "\$scratch/record-spool"
STUB
mv "$tree/libexec/planwright" "$tree/libexec/planwright-core"
cat >"$tree/libexec/planwright" <<STUB
#!/bin/sh
[ "\$1" != record-broker ] || { : >"\$3/.ready"; exit 0; }
exec "$tree/libexec/planwright-core" "\$@"
STUB
chmod +x "$tree/libexec/planwright"
for s in fleet-restart-check fleet-launch-record; do
  mv "$tree/scripts/$s.sh" "$tree/scripts/$s-real.sh"
done
cat >"$tree/scripts/fleet-restart-check.sh" <<STUB
#!/bin/sh
if [ "\$1" = take ] && [ -e "$tmp/say/no-take" ]; then printf 'x: no room\n' >&2; exit 3; fi
exec /bin/sh "$tree/scripts/fleet-restart-check-real.sh" "\$@"
STUB
cat >"$tree/scripts/fleet-launch-record.sh" <<STUB
#!/bin/sh
if [ "\$1" = write ] && [ -e "$tmp/say/no-write" ]; then exit 3; fi
exec /bin/sh "$tree/scripts/fleet-launch-record-real.sh" "\$@"
STUB
# The stop's own processes step, held while $tmp/say/hold is there.
cat >>"$tree/scripts/fleet-stop-lib.sh" <<STUB

if [ -e "$tmp/say/hold" ]; then
  release_processes() {
    : >"$tmp/say/stopping"
    while [ -e "$tmp/say/hold" ]; do sleep 0.1; done
    return 1
  }
fi
STUB
mkdir "$tmp/forge"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 1\n' "$tmp/forge-asked" >"$tmp/forge/gh"
chmod +x "$tmp/forge/gh"
PATH="$tmp/forge:$PATH"

: >"$tmp/say/sandbox"
launch || fail "setup: the launch failed: $(cat "$tmp/err")"
grep -q "^field${tab}sandbox${tab}on$" "$wdir/launch-record" || fail "h1: setup: the session is not recorded as sandboxed"
git -C "$wt" branch side
git -C "$wt" worktree add -q "$tmp/wt2" side || fail "h2: setup: cannot add a worktree"
printf 'changed\n' >"$wt/tracked"
printf 'new\n' >"$wt/untracked"
repository() {
  git -C "$wt" worktree list --porcelain
  git -C "$wt" for-each-ref
  git -C "$wt" symbolic-ref HEAD
  git -C "$wt" status --porcelain
  cat "$wt/tracked" "$wt/untracked"
}
before=$(repository)
relaunch() { sj -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err"; }
relaunch || fail "h1: a session still sandboxed must come back: $(cat "$tmp/err")"
tail -n 1 "$rec/argv" | grep -q 'sandbox-settings.json' || fail "h1: the session came back outside the sandbox: $(tail -n 1 "$rec/argv")"
[ "$(repository)" = "$before" ] || fail "h2: the restart changed the repository: $(repository)"
[ ! -e "$tmp/forge-asked" ] || fail "h2: the restart asked the forge: $(cat "$tmp/forge-asked")"
printf 'ok: h2 the repository is as it was and the forge was not asked (REQ-H1.8)\n'

# running <case> <needle>: the last relaunch was refused and nothing stopped.
running() {
  { alive "$pid" && [ ! -e "$wdir/restart" ]; } || fail "$1: the session was stopped: $(cat "$tmp/err")"
  grep -qF -- "$2" "$tmp/err" || fail "$1: the refusal does not say '$2': $(cat "$tmp/err")"
}
pid=$(pid_of worker.pid)
rm "$tmp/say/sandbox"
if relaunch; then fail "h1: a session whose sandbox is off now was restarted"; fi
running h1 'has changed: sandbox'
: >"$tmp/say/sandbox"
printf 'ok: h1 a session comes back under its sandbox or not at all (REQ-H1.8)\n'

: >"$tmp/say/no-take"
if relaunch; then fail "h3: a session was restarted without a record of what it leaves"; fi
running h3 'cannot be recorded (no room)'
rm "$tmp/say/no-take"
printf 'ok: h3 without the record before the stop nothing is stopped (REQ-H1.7)\n'

steer 'a zebra crossing' || fail "setup: $(cat "$tmp/err")"
: >"$tmp/say/hold"
sj -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" &
bg=$!
poll_until --what 'the stop' -- test -e "$tmp/say/stopping"
for verb in "steer $w --message-file $tmp/steer" "recover $w --cwd $wt" "relaunch $w" \
  "launch $w fleet-autonomy:task-17 --prompt-file $tmp/prompt --cwd $wt"; do
  rc=0
  # shellcheck disable=SC2086 # one word per argument
  sj -- $verb >"$tmp/out2" 2>"$tmp/err2" || rc=$?
  { [ "$rc" = 3 ] && grep -qE 'under way|in flight' "$tmp/err2"; } || fail "h4: ${verb%% *} during the stop exits $rc: $(cat "$tmp/err2")"
done
rm "$tmp/say/hold"
wait "$bg" && fail "h4: a stop that ended nothing reports success"
running h4 'the stop ended nothing'
printf 'ok: h4 nobody else reaches a session that is being stopped (REQ-H1.8)\n'

sj -- stop "$w" --grace 2 >"$tmp/out" 2>&1 || fail "h5: setup: the stop failed"
launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "h5: setup: the launch failed: $(cat "$tmp/err")"
steer 'a second zebra' || fail "h5: setup: $(cat "$tmp/err")"
short=$(printf '%s' "$steer_id" | cut -c1-8)
: >"$tmp/say/no-write"
rc=0
relaunch || rc=$?
[ "$rc" = 5 ] || fail "h5: exit $rc, want 5: $(cat "$tmp/err")"
{ grep -q 'its resume failed' "$tmp/err" && grep -q "$short" "$tmp/err"; } || fail "h5: the report says $(cat "$tmp/err")"
! grep -q zebra "$tmp/err" "$wdir/restart.d/report" || fail "h5: the report holds the instruction's text"
[ "$(cut -d' ' -f1 "$wdir/restart")" = halfway ] || fail "h5: the restart stands at $(cat "$wdir/restart")"
rm "$tmp/say/no-write" "$wdir/restart"
sj -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || fail "h5: the way out does not work: $(cat "$tmp/err")"
printf 'ok: h5 a failed resume stands half-way and is said to (REQ-H1.7, REQ-H1.8)\n'
