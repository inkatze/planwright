#!/bin/bash
# Tests for a worker launch that arrives from another host
# (mission-control-launch.sh launch --from-remote): the flag adds a check of
# the worker about to start and removes none, and a local launch is unchanged.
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
refused "the flag does not stand in for the caller's own posture check" "the shipped deny floor is not in force" caller
cp "$tmp/posture-pass.json" "$posture_layer"

shipped="$core/config/worker-settings.json"
cp "$shipped" "$tmp/worker.json"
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
