#!/bin/bash
# Tests for a worker launch that arrives from another host
# (mission-control-launch.sh launch --from-remote): the flag adds a check of
# the worker about to start, only this host's opt-in file lets it stand in for
# the caller's own posture check, and a local launch is unchanged.
#
# The shared fixture is tests/lib/mc-launch-fixture.sh.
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
LAUNCH="$repo_root/scripts/mission-control-launch.sh"
# shellcheck source=tests/lib/mc-launch-fixture.sh
. "$here/lib/mc-launch-fixture.sh"
# A launch arriving over SSH carries no session's environment.
unset CLAUDECODE

rl() { # rl <scope> [args...]
  rl_scope=$1
  shift
  ml launch --program alpha --kind worker --scope "$rl_scope" --brief "$tmp/brief.md" "$@"
}
refused() { # refused <label> <needle> <scope>: exit 4, saying why, no row left
  rf_rc=$RC rf_err=$ERR
  ml name --program alpha --kind worker --scope "$3"
  case $rf_rc:$rf_err in
    4:*"$2"*)
      [ ! -e "$fleet/mission-control/sessions/$OUT" ] && ok "$1" || fail "$1: the refusal left a registry row"
      ;;
    *) fail "$1: expected exit 4 saying '$2', got $rf_rc: $rf_err" ;;
  esac
}
repo_commit() { # repo_commit <message>
  git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    commit -q -a -m "$1" || fail "fixture: the commit '$1' failed"
}

for kind in worker reviewer ad-hoc; do
  mkdir -p "$tmp/rec-$kind"
  SHIM_RECORD_DIR="$tmp/rec-$kind" ml launch --program alpha --kind "$kind" --scope pass --brief "$tmp/brief.md" --from-remote
  if [ "$RC" = 0 ] && wait_for "$tmp/rec-$kind/argv"; then
    ok "[$kind] a worker under the shipped profile starts"
  else
    fail "[$kind] the launch exited $RC: $ERR"
    continue
  fi
  wait_done "$(field name)"
  case " $(cat "$tmp/rec-$kind/argv") " in
    *" --settings $(field profile) "*) ok "[$kind] it starts under the profile the check read" ;;
    *) fail "[$kind] its argv names another profile: $(cat "$tmp/rec-$kind/argv")" ;;
  esac
done

printf '{}\n' >"$posture_layer"
rl caller --from-remote
refused "without the opt-in file the flag does not stand in for the caller's own posture check" "the shipped deny floor is not in force" caller
case $rf_err in
  *"takes no launch from another host: there is no $fixhome/.config/planwright/accept-remote-launch"*) ok "the refusal names the missing opt-in file" ;;
  *) fail "the refusal does not name the opt-in file: $rf_err" ;;
esac

# --- the opt-in file, the caller holding no posture throughout -----------------
optin="$fixhome/.config/planwright/accept-remote-launch"
mkdir -p "${optin%/*}"
opt_in() {
  rm -rf "$optin"
  printf '%s\n' 'accept-remote-worker-launch 1' >"$optin"
  chmod 600 "$optin"
}
opt_in
rl opted --from-remote
[ "$RC" = 0 ] && ok "with the opt-in file a launch from another host starts its worker" || fail "the opted-in launch exited $RC: $ERR"
case $ERR in
  *"cannot verify that the launching session's posture check ran"*) ok "the launcher says what it cannot verify" ;;
  *) fail "the launcher does not say what it cannot verify: $ERR" ;;
esac
wait_done "$(field name)"
rl opted-local
refused "the file changes nothing for a launch without the flag" "the shipped deny floor is not in force" opted-local

rl_refused() { # rl_refused <label> <needle> <scope>: refused by today's check, the reason naming why the file does not count
  rl "$3" --from-remote
  refused "$1" "the shipped deny floor is not in force" "$3"
  case $rf_err in *"$2"*) ok "$1, saying why" ;; *) fail "$1: the refusal lacks '$2': $rf_err" ;; esac
}
mv "$optin" "$tmp/linked-optin"
ln -s "$tmp/linked-optin" "$optin"
rl_refused "an opt-in file that is a symbolic link does not count" "is a symbolic link" opt-link
opt_in
for mode in 620 602; do
  chmod "$mode" "$optin"
  rl_refused "an opt-in file of mode $mode does not count" "writable by nobody else" "opt-$mode"
done
opt_in
printf '#!/bin/sh\n[ "$*" = -u ] && { echo 4242424; exit 0; }\nexec /usr/bin/id "$@"\n' >"$tmp/bin/id"
chmod +x "$tmp/bin/id"
rl_refused "an opt-in file another account owns does not count" "must belong to this account" opt-owner
rm -f "$tmp/bin/id"
: >"$optin"
rl_refused "an empty opt-in file does not count" "does not hold exactly" opt-empty
printf 'accept-remote-worker-launch 1\nmore\n' >"$optin"
rl_refused "an opt-in file holding more than its one line does not count" "does not hold exactly" opt-more
rm -f "$optin"
mkdir "$optin"
rl_refused "a directory in its place does not count" "is not a regular file" opt-dir

# A session on this host is held to its own posture, file or no file.
opt_in
CLAUDECODE=1 rl_refused "a session running here cannot use the flag to skip its own check" "a session on this host" opt-session
ML_SESSION_HANDLE=w1 rl_refused "nor can a launched session running here" "a session on this host" opt-handle
ML_WORKER_HANDLE=w1 rl_refused "nor can a worker running here" "a session on this host" opt-worker
ML_MC_TOKEN=not-a-row-token rl opt-token --from-remote
refused "nor can a mission control running here" "no launcher registry row carries" opt-token

shipped="$core/config/worker-settings.json"
cp "$shipped" "$tmp/worker.json"
jq '.permissions.deny |= .[1:]' "$tmp/worker.json" >"$shipped"
rl opt-widened --from-remote
refused "the opt-in file does not stand in for the worker's own check" "not this install's shipped worker profile" opt-widened
cp "$tmp/worker.json" "$shipped"

# --- the whole path: fleet-remote.sh, a stand-in for SSH, this launcher --------
# The remote account has a HOME of its own, with no mission control settings.
rhome="$tmp/rhome"
fake_cache="$rhome/.claude/plugins/cache/planwright/planwright/9.9.9/scripts"
mkdir -p "$rhome/.config/planwright" "$fake_cache" "$tmp/rec-e2e" "$tmp/sshbin"
# shellcheck disable=SC2016 # the stub's own positional parameter
printf '#!/bin/sh\n[ "$1" = --current ] && echo "%s"\n' "$repo_root" >"$fake_cache/resolve-installed-roots.sh"
cat >"$rhome/.config/planwright/remote-env.sh" <<ENV
PATH="$tmp/bin:\$PATH"
PLANWRIGHT_ROOT="$core" PLANWRIGHT_REPO_ROOT="$repo" PLANWRIGHT_ADOPTER_OVERLAY="$adopter"
PLANWRIGHT_LOCAL_CONFIG="$tmp/absent.yml" CLAUDE_DIR="$tmp/claude" PLANWRIGHT_FLEET_STATE_DIR="$fleet"
PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=off
SHIM_RECORD_DIR="$tmp/rec-e2e" PLANWRIGHT_USAGE_MIRROR=
export PATH PLANWRIGHT_ROOT PLANWRIGHT_REPO_ROOT PLANWRIGHT_ADOPTER_OVERLAY PLANWRIGHT_LOCAL_CONFIG CLAUDE_DIR
export PLANWRIGHT_FLEET_STATE_DIR PLANWRIGHT_STREAMJSON_CLI PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT SHIM_RECORD_DIR PLANWRIGHT_USAGE_MIRROR
ENV
cat >"$tmp/sshbin/ssh" <<SSH
#!/bin/sh
while :; do
  case \$1 in -T) shift ;; -o) shift 2 ;; *) break ;; esac
done
cd "$rhome" && exec env -i HOME="$rhome" PATH="$PATH" /bin/sh -c "\$2"
SSH
chmod +x "$tmp/sshbin/ssh"
far() { # far <scope>: a worker launch sent from a host whose posture passes
  OUT=$(cd "$tmp" && printf 'do the work\n' | env -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR -u PLANWRIGHT_MC_TOKEN \
    -u PLANWRIGHT_ROOT -u CLAUDE_PID PLANWRIGHT_FLEET_STATE_DIR="$tmp/near-fleet" HOME="$fixhome" PATH="$tmp/sshbin:$PATH" /bin/sh "$repo_root/scripts/fleet-remote.sh" --host mac \
    launch --program alpha --kind worker --scope "$1" --repo "$repo" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
cp "$tmp/posture-pass.json" "$posture_layer"
far e2e
refused "over the channel, a remote with no opt-in file refuses the worker" "takes no launch from another host" e2e
cp "$optin" "$rhome/.config/planwright/accept-remote-launch"
far e2e
if [ "$RC" = 0 ] && wait_for "$tmp/rec-e2e/argv"; then
  ok "over the channel, a remote with the opt-in file starts the worker"
else
  fail "the launch over the channel exited $RC: $ERR"
fi
case $ERR in *"cannot verify that the launching session's posture check ran"*) ok "the launching host is told what the remote cannot verify" ;; *) fail "the launching host is not told: $ERR" ;; esac
case " $(cat "$tmp/rec-e2e/argv" 2>/dev/null) " in
  *" --settings $core/config/worker-settings.json "*) ok "the remote worker runs under the shipped worker profile" ;;
  *) fail "the remote worker's argv names another profile" ;;
esac
grep -q 'do the work' "$fleet/mission-control/launch/$(field name)/brief.md" && ok "the remote worker holds the brief that was sent" || fail "the brief did not arrive"
wait_done "$(field name)"
rm -f "$optin"

jq '.permissions.allow += ["Bash(*)"]' "$tmp/worker.json" >"$shipped"
rl widened --from-remote
refused "a profile wider than the shipped one, its deny list intact, is refused" "not this install's shipped worker profile" widened
rl widened-local
[ "$RC" = 0 ] && ok "a local launch makes no such check" || fail "a local launch exited $RC: $ERR"
wait_done "$(field name)"
cp "$tmp/worker.json" "$shipped"

# An install whose worker check cannot run, the caller's own check passing.
mkdir -p "$tmp/sick"
cp -R "$repo_root/scripts" "$tmp/sick/scripts"
cp -R "$repo_root/config" "$tmp/sick/config"
cat >"$tmp/sick/scripts/mc-posture.sh" <<'STUB'
#!/bin/bash
case "$*" in *worker*) echo "no jq" >&2; exit 2 ;; esac
printf 'posture\tpass\n'
STUB
LAUNCH="$tmp/sick/scripts/mission-control-launch.sh" rl norun --from-remote
refused "a worker check that did not run is refused" "the posture check did not run: no jq" norun

# Which install is current can depend on the directory, so the profile checked
# is the one that resolves where the worker starts, not where the launch runs.
cp "$repo_root/scripts/mc-posture.sh" "$tmp/sick/scripts/mc-posture.sh"
jq '.permissions.allow += ["Bash(*)"]' "$shipped" >"$tmp/sick/other.json"
cat >"$tmp/sick/scripts/fleet-launch-profile.sh" <<STUB
#!/bin/sh
case \$(pwd -P)/ in "$repo"/*) echo "$tmp/sick/other.json" ;; *) echo "$tmp/sick/config/worker-settings.json" ;; esac
STUB
ML_CD="$tmp" LAUNCH="$tmp/sick/scripts/mission-control-launch.sh" rl elsewhere --from-remote --repo "$repo"
refused "a profile that differs where the worker starts is refused" "not this install's shipped worker profile" elsewhere
rm -rf "$tmp/sick"

# The repository's committed settings reach the worker in its worktree. The
# primary checkout reads clean here, so only the second check can see them.
mkdir -p "$repo/.claude"
printf '%s\n' '{"disableAllHooks": true}' >"$repo/.claude/settings.json"
git -C "$repo" add -f .claude/settings.json
repo_commit hooks-off
rm -f "$repo/.claude/settings.json"
rl worktree --from-remote
refused "a worktree whose committed settings turn every hook off is refused" "every hook is turned off" worktree
repo_commit hooks-on

for bad in '--kind orchestrator' '--kind mission-control' '--mise-task-edit' '--lefthook-edit' '--backend tmux'; do
  # shellcheck disable=SC2086 # the option and its value, split on purpose
  rl bad --from-remote $bad
  case $RC:$ERR in
    2:*--from-remote*) ok "--from-remote refuses $bad" ;;
    *) fail "--from-remote with $bad exited $RC: $ERR" ;;
  esac
done

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all mission-control-launch remote tests passed"
