#!/bin/bash
# Tests for scripts/fleet-remote.sh with a launch that says what it is for
# (core-rewrite REQ-G1.16): a goal travels; the words of a reason are written on
# this host before anything is sent, stay here, and the remote is told only
# which launch holds them.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}
ok() { printf 'ok: %s\n' "$1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/fleet-remote-rules.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
far="$tmp/far"
mkdir -p "$tmp/bin" "$tmp/home/.claude" "$tmp/proj" "$far/root/scripts" \
  "$far/.claude/plugins/cache/planwright/planwright/9.9.9/scripts"
# shellcheck disable=SC2016 # the $1 belongs to the fake resolver
printf '#!/bin/sh\n[ "$1" = --current ] && echo %s\n' "$far/root" \
  >"$far/.claude/plugins/cache/planwright/planwright/9.9.9/scripts/resolve-installed-roots.sh"
# shellcheck disable=SC2016 # the stub expands them
printf '#!/bin/sh\nfor a in "$@"; do printf "[%%s]\\n" "$a"; done >"$HOME/argv"\n' >"$far/root/scripts/mission-control-launch.sh"

# The wire: what is sent is kept, and whether the words were already written
# down here when it was.
cat >"$tmp/bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAR_LOG"
grep -c zebra "$PLANWRIGHT_CORE_STORE/decisions.jsonl" >"$FAR_LOG.written" 2>/dev/null
while :; do
  case $1 in
    -T) shift ;;
    -o) shift 2 ;;
    *) break ;;
  esac
done
tee "$FAR_LOG.stdin" | env -i HOME="$FAR_HOME" PATH="$PATH" /bin/sh -c "$2"
EOF
chmod +x "$tmp/bin/ssh"
jq --arg r "$repo_root" '(.. | objects | select(has("command")) | .command) |= gsub("\"\\$CLAUDE_PLUGIN_ROOT\""; $r)' \
  "$repo_root/config/mission-control-settings.json" >"$tmp/home/.claude/settings.json" || exit 1
export FAR_LOG="$tmp/ssh.log" FAR_HOME="$far" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PATH="$tmp/bin:$PATH"
export PLANWRIGHT_CORE_STORE="$tmp/store"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
unset CLAUDE_PID

# send <launch args>...: one launch sent to the other host. Sets RC, ERR.
send() {
  : >"$FAR_LOG"
  rm -f "$far/argv"
  (cd "$tmp/proj" && printf 'the brief' | env -u PLANWRIGHT_MC_TOKEN HOME="$tmp/home" \
    /bin/sh "${sender:-$repo_root}/scripts/fleet-remote.sh" --host mac launch --program alpha --kind worker --scope docs:fix "$@") >/dev/null 2>"$tmp/err"
  RC=$?
  ERR=$(cat "$tmp/err")
}
unsent() { [ ! -s "$FAR_LOG" ]; }

for bad in "--goal No" "--goal a --goal b" "--goal" "--reason=zebra" "--goal=fast-ci" "--reason zebra --reason zebra" "--reason" "--reason -" "--reason-held x" "--queued q1.00000000" "--dispatched near:acme/widgets" "--dispatched=near:acme/widgets" "--carried --goal fast-ci"; do
  # shellcheck disable=SC2086 # the arguments' words
  send $bad
  [ "$RC" = 2 ] && unsent && ok "refused as usage, nothing sent: $bad" || fail "$bad: exit $RC: $ERR"
done
send --reason "$(printf 'zebra\ncrossing')"
[ "$RC" = 2 ] && unsent && ok "refused as usage, nothing sent: a reason over two lines" || fail "two lines: exit $RC: $ERR"

send --goal fast-ci
[ "$RC" = 0 ] && grep -A 1 -Fx '[--goal]' "$far/argv" | grep -Fqx '[fast-ci]' && ok "a goal travels" || fail "a goal: exit $RC: $ERR"

# A sender whose core answers as it is told here.
sender="$tmp/sender"
mkdir -p "$sender/libexec" "$tmp/fleet/mission-control"
cp -R "$repo_root/scripts" "$sender/scripts" || exit 1
printf '#!/bin/sh\nexit 0\n' >"$sender/scripts/mc-posture.sh"
cat >"$sender/libexec/planwright" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$0.asked"
case $* in
  "launch-rules carry "*)
    cat "$0.said"
    exit "$(cat "$0.exit")"
    ;;
  "fleet-state root") printf '%s\n' "$PLANWRIGHT_FLEET_STATE_DIR" ;;
  "launch-rules hold "*) ;;
  *) echo none ;;
esac
EOF
chmod +x "$sender/libexec/planwright"
: >"$tmp/fleet/mission-control/launch-rules-live"
# answers <exit> <answer>
answers() {
  printf '%s\n' "$1" >"$sender/libexec/planwright.exit"
  printf '%b' "$2" >"$sender/libexec/planwright.said"
  : >"$sender/libexec/planwright.asked"
}
answers 0 'carried\ngoal\tfast-ci\n'
send
[ "$RC" = 0 ] && grep -A 1 -Fx '[--goal]' "$far/argv" | grep -Fqx '[fast-ci]' && grep -Fqx '[--carried]' "$far/argv" \
  && ok "a purpose this host has on record is sent as one taken from it" || fail "a carried goal: exit $RC: $ERR, $(cat "$far/argv" 2>&1)"
answers 0 'none\n'
send
[ "$RC" = 0 ] && ! grep -Fqx '[--carried]' "$far/argv" && ok "with none on record, nothing is said of one" || fail "nothing on record: exit $RC: $ERR"
answers 0 'carried\ngoal\tfast-ci\n'
send --pr 7
[ "$RC" = 0 ] && ! grep -Eqx '\[--(carried|goal)\]' "$far/argv" && ! grep -q 'launch-rules carry' "$sender/libexec/planwright.asked" \
  && ok "nor is one sent with a launch onto a pull request" || fail "with --pr: exit $RC: $ERR, $(cat "$far/argv" 2>&1)"
answers 4 'refused\trefusing to launch w-1, it could not be written\n'
send
[ "$RC" = 4 ] && unsent && case $ERR in *"refusing to launch w-1, it could not be written, so nothing was sent"*) true ;; *) false ;; esac \
  && ok "one that cannot be written down here sends nothing" || fail "an unwritten purpose: exit $RC: $ERR"
# A reason alone is held here, whether or not the rules are on.
for state in on off; do
  answers 0 'none\n'
  send --reason "zebra crossing"
  [ "$RC" = 0 ] && grep -q '^launch-rules hold .*--reason zebra crossing' "$sender/libexec/planwright.asked" && grep -Fqx '[--reason-held]' "$far/argv" \
    && ! grep -rq zebra "$FAR_LOG" "$FAR_LOG.stdin" "$far" && ok "a reason alone stays here and is held here, the rules $state" \
    || fail "a reason alone, the rules $state: exit $RC: $ERR, $(cat "$far/argv" 2>&1)"
  rm -f "$tmp/fleet/mission-control/launch-rules-live"
done
sender=''

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); no reason was sent"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}

name=$(cd "$tmp/proj" && /bin/sh "$repo_root/scripts/mission-control-launch.sh" name --program alpha --kind worker --scope docs:fix)
send --reason "..."
[ "$RC" = 0 ] && ! grep -qFx '[--reason-held]' "$far/argv" && ok "a reason of no words is none, and the launch is sent" || fail "a reason of no words: exit $RC: $ERR"
send --reason "zebra crossing" --goal fast-ci
[ "$RC" = 0 ] || fail "a reason: exit $RC: $ERR"
[ "$(grep -A 1 -Fx '[--reason-held]' "$far/argv" | tail -n 1)" = "[$name]" ] && ok "the remote is told which launch holds the reason" || fail "the remote was told $(cat "$far/argv")"
grep -Fqx '[--from-remote]' "$far/argv" && grep -Fqx '[fast-ci]' "$far/argv" && ok "beside the other arguments" || fail "the remote was told $(cat "$far/argv")"
grep -rq zebra "$FAR_LOG" "$FAR_LOG.stdin" "$far" && fail "the reason's words were sent" || ok "and none of its words"
[ "$(cat "$FAR_LOG.written")" -ge 1 ] && ok "the words were written here before anything was sent" || fail "sent before the words were written"
grep -q "zebra crossing" "$PLANWRIGHT_CORE_STORE/decisions.jsonl" && ok "and stay readable here" || fail "the words are not in this host's log"

export PLANWRIGHT_CORE_STORE="$tmp/home/.claude/settings.json"
send --reason "zebra crossing"
[ "$RC" = 4 ] && unsent && ok "a reason this host cannot write down sends nothing" || fail "unwritten: exit $RC: $ERR"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-fleet-remote-rules"
