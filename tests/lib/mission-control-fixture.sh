# shellcheck shell=bash
# Shared fixture for the mission-control program and duty tests: a fixture
# core root, a fixture repository carrying the repo-tracked layer, an empty
# adopter overlay, and a runner that points every layer at them.
#
# The sourcing test sets `repo_root` (the checkout under test) and `tmp` (a
# canonical scratch directory it cleans up) before sourcing, and defines
# fail() and ok(). After sourcing:
#   $core      fixture core root (config/defaults.yml, config/duties.yaml)
#   $repo      fixture git repository; $tracked its .claude/planwright.yml
#   $adopter   the adopter overlay root
#   $fixhome   HOME for the scripts under test
#   $fleet     the fleet home (PLANWRIGHT_FLEET_STATE_DIR) the runtime
#              scripts keep their state and events under
#   mc_env <command...>         exec a command against the fixture (in a
#                               subshell only)
#   mc_run <script> [args...]   run scripts/<script> against the fixture;
#                               sets RC, OUT (stdout) and ERR (stderr)

# The runner resolves paths through a cd in a command substitution.
unset CDPATH
# A suite run from a git hook inherits the hook's repository selectors,
# which would point the fixture repository's setup at the caller's.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

: "${tmp:?set tmp before sourcing}" "${repo_root:?set repo_root before sourcing}"

core="$tmp/core"
repo="$tmp/repo"
adopter="$tmp/adopter"
fixhome="$tmp/home"
fleet="$tmp/fleet"
tracked="$repo/.claude/planwright.yml"
mkdir -p "$core/config" "$core/doctrine" "$repo/.claude/catalogs" "$adopter/catalogs" "$fixhome" "$tmp/claude"
git -C "$repo" init -q
# Git's automatic maintenance packs loose objects once a sampled count of
# them, which varies with each run's commit ids, crosses a threshold; a case
# that hides an object by moving its loose file needs them left loose.
git -C "$repo" config maintenance.auto false
git -C "$repo" config gc.auto 0

# write_core_defaults: the mission-control knobs as the shipped defaults set
# them, with the daemon gate and quota knobs the runtime scripts read, plus
# any extra lines on stdin.
write_core_defaults() {
  {
    grep -E '^(mission_control_|fleet_daemon_pause:|quota_ledger_retention_days:)' "$repo_root/config/defaults.yml"
    cat
  } >"$core/config/defaults.yml"
}

# write_core_duties: a fixture seed of two duties, one live with watchers and
# one off.
write_core_duties() {
  cat >"$core/config/duties.yaml" <<'EOF'
---
duties:
  - id: alpha-duty
    summary: "A shipped live duty"
    triggers: [pr-opened]
    watchers: [scripts/alpha-watch.sh@5m/low, scripts/alpha-sweep.sh@1h/medium]
    wake: alpha-due
    rules: [alpha-rule]
    kinds: [alpha-item]
    files: alpha
    lifecycle: live
    never-propose: false
  - id: beta-duty
    summary: "A shipped duty that is off"
    triggers: []
    watchers: [scripts/beta-watch.sh@10m/high]
    wake: none
    rules: []
    kinds: []
    files: beta
    lifecycle: off
    never-propose: true
EOF
}

# write_core_adapters: the shipped snapshot-adapters seed.
write_core_adapters() {
  cp "$repo_root/config/snapshot-adapters.yaml" "$core/config/snapshot-adapters.yaml"
}

# write_mc_posture_pass: a fixture user settings layer that passes the
# posture check scripts/mission-control-launch.sh runs before a launch: the
# shipped mission-control profile, its guard hooks by absolute path.
write_mc_posture_pass() {
  mkdir -p "$fixhome/.claude"
  jq --arg r "$repo_root" '(.. | objects | select(has("command")) | .command) |= gsub("\"\\$CLAUDE_PLUGIN_ROOT\""; $r)' \
    "$repo_root/config/mission-control-settings.json" >"$fixhome/.claude/settings.json"
}

reset_mc_fixture() {
  write_core_defaults </dev/null
  write_core_duties
  write_core_adapters
  : >"$tracked"
  rm -f "$repo/.claude/catalogs/duties.yaml" "$adopter/catalogs/duties.yaml" "$adopter/planwright.yml" \
    "$repo/.claude/catalogs/snapshot-adapters.yaml" "$adopter/catalogs/snapshot-adapters.yaml"
}

# mc_env <command...>: exec a command in the fixture's repository with every
# layer pointed at the fixture and the host's plugin context cleared, the
# orphan listing's process table empty (a case that lists real processes
# clears PLANWRIGHT_MC_PROC_ROOT itself). It
# replaces the shell it runs in, so call it only in a subshell: a command
# substitution, or in the background, where $! is then the command itself.
# MC_ENV_CWD launches it from another directory instead.
mc_env() {
  cd "${MC_ENV_CWD:-$repo}" && exec env -u MC_ENV_CWD -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u PLANWRIGHT_SKILLS_ROOT \
    -u PLANWRIGHT_CONFIG_DEFAULTS -u PLANWRIGHT_REPO_ROOT_CHECKED -u PLANWRIGHT_CONFIG_STRICT_OVERLAYS \
    -u XDG_CONFIG_HOME -u PLANWRIGHT_MC_CHECKED -u PLANWRIGHT_MC_PROGRAM -u PLANWRIGHT_MC_DUTY \
    -u PLANWRIGHT_MC_TARGET -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CONFIG_DIR -u PLANWRIGHT_MC_TOKEN \
    -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_SESSION_HANDLE \
    PLANWRIGHT_ROOT="$core" PLANWRIGHT_REPO_ROOT="$repo" PLANWRIGHT_ADOPTER_OVERLAY="$adopter" \
    PLANWRIGHT_LOCAL_CONFIG="$tmp/absent.yml" CLAUDE_DIR="$tmp/claude" HOME="$fixhome" \
    PLANWRIGHT_FLEET_STATE_DIR="$fleet" PLANWRIGHT_MC_PROC_ROOT="$tmp/no-procs" \
    "$@"
}

mc_run() {
  mc_script=$1
  shift
  OUT=$(mc_env /bin/bash "$repo_root/scripts/$mc_script" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}

expect_rc() { # expect_rc <label> <want>
  if [ "$RC" -eq "$2" ]; then
    ok "$1 (exit $2)"
  else
    fail "$1: expected exit $2, got $RC"
    printf '%s\n' "----- stdout -----" "$OUT" "----- stderr -----" "$ERR" "------------------" >&2
  fi
}
expect_out() { # expect_out <label> <needle>: stdout carries the needle
  case "$OUT" in
    *"$2"*) ok "$1" ;;
    *)
      fail "$1: stdout lacks '$2'"
      printf '%s\n' "----- stdout -----" "$OUT" "----- stderr -----" "$ERR" "------------------" >&2
      ;;
  esac
}
expect_no_out() { # expect_no_out <label> <needle>
  case "$OUT" in
    *"$2"*)
      fail "$1: stdout carries '$2'"
      printf '%s\n' "----- stdout -----" "$OUT" "------------------" >&2
      ;;
    *) ok "$1" ;;
  esac
}
expect_err() { # expect_err <label> <needle>: stderr carries the needle
  case "$ERR" in
    *"$2"*) ok "$1" ;;
    *)
      fail "$1: stderr lacks '$2'"
      printf '%s\n' "----- stdout -----" "$OUT" "----- stderr -----" "$ERR" "------------------" >&2
      ;;
  esac
}
expect_eq() { # expect_eq <label> <want>: stdout is exactly the value
  if [ "$OUT" = "$2" ]; then
    ok "$1"
  else
    fail "$1: stdout differs"
    printf '%s\n' "----- want -----" "$2" "----- got -----" "$OUT" "----- stderr -----" "$ERR" "---------------" >&2
  fi
}
