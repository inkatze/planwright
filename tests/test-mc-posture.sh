#!/bin/bash
# Tests for scripts/mc-posture.sh, mission control's posture check
# (mission-control REQ-G1.5, D-32): the shipped deny floor in force and the
# guard hooks wired, read from fixture settings layers, each failure one
# line naming its reason. The launcher's refusal on the same result is in
# tests/test-mission-control-launch-tmux.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
POSTURE="$repo_root/scripts/mc-posture.sh"
PROFILE="$repo_root/config/mission-control-settings.json"

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mc-posture.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

proj="$tmp/proj"
home="$tmp/home"
absent="$tmp/absent.json"

# posture [env assignments...] -- [args...]: run the check in the fixture
# project with HOME at the fixture home and no inherited session plumbing.
posture() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    envs+=("$1")
    shift
  done
  [ "$#" -eq 0 ] || shift
  OUT=$(cd "$proj" && env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_CONFIG_DIR -u PLANWRIGHT_MC_TOKEN -u PLANWRIGHT_ROOT -u CLAUDE_PROJECT_DIR \
    HOME="$home" ${envs[@]+"${envs[@]}"} /bin/bash "$POSTURE" check --managed "$absent" "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}

reset() {
  rm -rf "$proj" "$home"
  mkdir -p "$proj/.claude" "$home/.claude"
}

# absolute_profile: the shipped profile with its hook root made absolute,
# the shape an operator merging it into their own settings writes.
absolute_profile() {
  sed "s|\\\\\"\$CLAUDE_PLUGIN_ROOT\\\\\"|$repo_root|g" "$PROFILE"
}

expect_pass() { # <label>
  if [ "$RC" = 0 ] && [ "$OUT" = "posture${TAB}pass" ]; then
    ok "$1"
  else
    fail "$1: expected a pass, got exit $RC: $OUT $ERR"
  fi
}
expect_fail() { # <label> <needle>
  local lines
  lines=$(printf '%s\n' "$OUT" | grep -c .)
  if [ "$RC" != 1 ]; then
    fail "$1: expected exit 1, got $RC: $OUT $ERR"
  elif [ "$lines" != 1 ]; then
    fail "$1: expected one line, got $lines: $OUT"
  else
    case $OUT in
      "posture${TAB}fail${TAB}"*"$2"*) ok "$1" ;;
      *) fail "$1: the reason lacks '$2': $OUT" ;;
    esac
  fi
}
TAB=$(printf '\t')

echo "# a passing set"
reset
absolute_profile >"$home/.claude/settings.json"
posture --
expect_pass "the profile merged into the user layer, hooks by absolute path, passes"

reset
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --settings "$PROFILE"
expect_pass "the shipped profile as a --settings layer under its plugin root passes"

reset
jq '{permissions: {deny: (.permissions.deny | .[0:(length / 2 | floor)])}}' "$PROFILE" >"$home/.claude/settings.json"
absolute_profile | jq '.permissions.deny |= .[(length / 2 | floor):]' >"$proj/.claude/settings.local.json"
posture --
expect_pass "the floor split across the user and local layers passes on their union"

# A launched session's token binds it to the launcher's registry row, which
# records the profile it was launched with.
reset
mkdir -p "$tmp/fleet/mission-control/sessions"
printf 'token\t%s\nkind\tmission-control\nprofile\t%s\n' fixture-token-0123456789 "$PROFILE" \
  >"$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-0123456789"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=fixture-token-0123456789 --
expect_pass "a launched mission-control session reads the profile its registry row records"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=forged-token-0123456789 --
expect_fail "a token no registry row carries fails" "no launcher registry row carries"
printf 'token\t%s\nkind\tworker\nprofile\t%s\n' worker-token-0123456789 "$PROFILE" \
  >"$tmp/fleet/mission-control/sessions/mc-alpha-worker-0123456789"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=worker-token-0123456789 --
expect_fail "another kind's row does not vouch for a mission-control session" "no launcher registry row carries"
printf 'token\t%s\nkind\tmission-control\nprofile\t%s\n' linked-token-0123456789 "$PROFILE" >"$tmp/linked-row"
ln -s "$tmp/linked-row" "$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-linked"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=linked-token-0123456789 --
expect_fail "a registry row that is a symbolic link vouches for nothing" "no launcher registry row carries"
rm -f "$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-linked" "$tmp/linked-row"
printf 'token\t%s\nkind\tmission-control\nprofile\t%s\n' relative-token-0123456789 config/mission-control-settings.json \
  >"$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-relative"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=relative-token-0123456789 --
expect_fail "a registry row recording a relative profile path fails" "records no absolute profile path"
printf 'token\t%s\nkind\tmission-control\nprofile\t%s\n' gone-token-0123456789 "$tmp/gone-profile.json" \
  >"$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-gone"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=gone-token-0123456789 --
expect_fail "a registry row recording a profile that is gone fails" "gone-profile.json, does not exist"
rm -rf "$tmp/fleet"
posture PLANWRIGHT_MC_TOKEN=fixture-token-0123456789 PLANWRIGHT_FLEET_STATE_DIR= CLAUDE_PLUGIN_DATA= CLAUDE_DIR= --
expect_fail "a token with no resolvable fleet home fails" "the fleet home holding the launcher's registry cannot be resolved"

reset
mkdir -p "$tmp/scripts"
ln -s "$repo_root" "$tmp/scripts/pw"
jq --arg r "$tmp/scripts/pw" '(.. | objects | select(has("command")) | .command) |= gsub("\"\\$CLAUDE_PLUGIN_ROOT\""; $r)' \
  "$PROFILE" >"$home/.claude/settings.json"
posture --
expect_pass "a planwright root under a path holding a scripts directory passes"
rm -rf "$tmp/scripts"

reset
absolute_profile >"$tmp/managed.json"
posture -- --managed "$tmp/managed.json"
expect_pass "the profile in the managed settings file passes"

reset
mkdir -p "$tmp/config-dir"
absolute_profile >"$tmp/config-dir/settings.json"
posture CLAUDE_CONFIG_DIR="$tmp/config-dir" --
expect_pass "the user layer is read from CLAUDE_CONFIG_DIR when it is set"
rm -rf "$tmp/config-dir"

reset
absolute_profile >"$proj/.claude/settings.json"
(cd "$proj" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY \
  -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT git init -q . 2>/dev/null)
[ -d "$proj/.git" ] || fail "the fixture project is not a git top level"
mkdir -p "$proj/sub"
in_sub() {
  OUT=$(cd "$proj/sub" && env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_CONFIG_DIR -u PLANWRIGHT_MC_TOKEN -u PLANWRIGHT_ROOT -u CLAUDE_PROJECT_DIR \
    HOME="$home" "$@" /bin/bash "$POSTURE" check --managed "$absent" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}
in_sub
expect_fail "with no --project, the git top level's project layers are not the session's" "the shipped deny floor is not in force"
mkdir -p "$proj/sub/.claude"
absolute_profile >"$proj/sub/.claude/settings.json"
in_sub
expect_pass "with no --project, the project layers are read from the session's own directory"
rm -rf "$proj/sub/.claude" "$proj/.claude/settings.json"
mkdir -p "$tmp/named/.claude"
absolute_profile >"$tmp/named/.claude/settings.json"
in_sub CLAUDE_PROJECT_DIR="$tmp/named"
expect_pass "the project directory Claude Code names is the session's project"
rm -rf "$tmp/named"

# A launched session's project is the directory its registry row records.
reset
absolute_profile >"$home/.claude/settings.json"
mkdir -p "$tmp/launched/.claude" "$tmp/fleet/mission-control/sessions"
printf '%s\n' '{"disableAllHooks": true}' >"$tmp/launched/.claude/settings.local.json"
printf 'token\t%s\nkind\tmission-control\nprofile\t%s\ncwd\t%s\n' cwd-token-0123456789 "$PROFILE" "$tmp/launched" \
  >"$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-cwd"
posture PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=cwd-token-0123456789 --
expect_fail "a launched session reads the project layers of the directory it was launched in" "disableAllHooks"
mkdir -p "$tmp/clean"
posture PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=cwd-token-0123456789 CLAUDE_PROJECT_DIR="$tmp/clean" --
expect_fail "the directory a launched session was launched in wins over the one Claude Code names" "disableAllHooks"
posture PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=cwd-token-0123456789 -- --project "$tmp/clean"
expect_pass "a --project wins over the directory a launched session was launched in"
rm -rf "$tmp/launched" "$tmp/fleet" "$tmp/clean"

echo "# a floor raised under a live session"
# The 0.95.0 update: sessions launched on the floor without these entries were
# judged against the installed floor that holds them, and every one failed.
raised_0_95='["Edit(~/.claude/plugins/data/*/core/**)","Edit(~/.claude/planwright/*/core/**)","Edit(//**/store/core.db*)","Edit(//**/store/decisions.jsonl)","Edit(//**/.claude/steps/**)","Edit(//**/session-records/*.record)","Edit(~/.claude/plugins/cache/**)","Edit(//**/streamjson/*/worker-settings.json)"]'
old_root="$tmp/old-root"
old_profile="$old_root/config/mission-control-settings.json"
# old_install: a planwright root of the version before the raise, with a
# registry row for a session launched from it.
old_install() {
  reset
  rm -rf "$old_root" "$tmp/fleet"
  mkdir -p "$old_root/.claude-plugin" "$old_root/config" "$old_root/scripts" "$tmp/fleet/mission-control/sessions"
  printf '{"name": "planwright", "version": "0.94.0"}\n' >"$old_root/.claude-plugin/plugin.json"
  cp "$repo_root/scripts/tower-command-guard.sh" "$repo_root/scripts/policy-guard.sh" "$old_root/scripts/"
  jq --argjson new "$raised_0_95" '.permissions.deny -= $new' "$PROFILE" >"$old_profile"
  old_row "$old_profile"
}
old_row() { # <profile>
  printf 'token\t%s\nkind\tmission-control\nprofile\t%s\ncwd\t%s\n' old-token-0123456789 "$1" "$proj" \
    >"$tmp/fleet/mission-control/sessions/mc-alpha-mission-control-old"
}
old_session() { # [check args...]
  posture CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 -- "$@"
}

old_install
old_session
if [ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | head -n 1)" = "posture${TAB}pass" ]; then
  ok "a session launched on the older floor passes after the installed floor is raised"
else
  fail "a floor raise strands a live session: exit $RC: $OUT $ERR"
fi
want=$(printf '%s' "$raised_0_95" | jq -r --arg f "$home/.claude/settings.json" '.[] | "raised\tdeny\t" + . + "\t" + $f')
[ "$(printf '%s\n' "$OUT" | sed 1d)" = "$want" ] && ok "each entry the raise added is printed with the settings file that takes it" \
  || fail "the raised entries are not the ones the update added: $OUT"

jq -n --argjson new "$raised_0_95" '{permissions: {deny: $new[1:]}}' >"$home/.claude/settings.json"
old_session
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d | cut -f 3)" = 'Edit(~/.claude/plugins/data/*/core/**)' ] \
  && ok "an entry a loaded layer already holds is not printed as raised" || fail "raised entries already in force are printed: $OUT"
jq -n --argjson new "$raised_0_95" '{permissions: {deny: $new}}' >"$home/.claude/settings.json"
old_session
expect_pass "with the raised entries added, the older session passes with nothing raised"

old_install
posture CLAUDE_PLUGIN_ROOT="$old_root" -- --settings "$old_profile"
expect_fail "with no launcher token, an older profile is held to the installed floor" "8 of its entries"
old_install
old_session --floor worker
expect_fail "a session's launch floor does not stand for the worker floor" "the shipped deny floor is not in force"

# What the session's own floor required still fails.
old_install
jq '{allowManagedPermissionRulesOnly: true, permissions: {deny: (.permissions.deny | map(select(. != "Bash(gh pr merge:*)")))}}' \
  "$old_profile" >"$tmp/managed.json"
old_session --managed "$tmp/managed.json"
expect_fail "an entry the launch floor required and no counted layer holds still fails" "1 of its entries are in no loaded settings layer, among them Bash(gh pr merge:*)"
jq '{allowManagedPermissionRulesOnly: true, permissions: {deny: .permissions.deny}}' "$old_profile" >"$tmp/managed.json"
old_session --managed "$tmp/managed.json"
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d | cut -f 4 | sort -u)" = "$tmp/managed.json" ] \
  && ok "where only managed rules count, the raised entries name the managed file" || fail "the raised entries name the wrong layer: $OUT"
rm -f "$tmp/managed.json"
old_install
printf '{"disableAllHooks": true}\n' >"$proj/.claude/settings.local.json"
old_session
expect_fail "an older session with its hooks turned off still fails" "disableAllHooks"
old_install
posture CLAUDE_PLUGIN_ROOT="$tmp/nowhere" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "an older session whose guards do not resolve still fails" "does not resolve"

# A guard hook the raise added is raised the same way; one the launch floor
# wired is still required.
old_install
jq '.hooks.PreToolUse |= map(select(.matcher != "Edit|Write|MultiEdit|NotebookEdit"))' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
old_session
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -qxF "raised${TAB}hook${TAB}scripts/policy-guard.sh mission-control file${TAB}Edit|Write|MultiEdit|NotebookEdit" \
  && ok "a guard hook newer than the session is raised, naming its matcher" || fail "a raised guard hook strands the session or is not named: $RC $OUT"

absolute_profile | jq '{hooks}' >"$home/.claude/settings.json"
old_session
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d)" = "$want" ] \
  && ok "a newer guard hook a loaded layer already wires is not printed as raised" || fail "a raised guard hook already in force is printed: $RC $OUT"

# Only a profile a planwright install shipped vouches for an older floor.
old_install
printf '{"name": "other"}\n' >"$old_root/.claude-plugin/plugin.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "a recorded profile outside a planwright root gives no older floor" "8 of its entries"
old_install
cp "$old_profile" "$old_root/config/other.json"
old_row "$old_root/config/other.json"
old_session
expect_fail "a recorded profile that is not the shipped one gives no older floor" "8 of its entries"
old_install
mv "$old_profile" "$tmp/moved.json"
ln -s "$tmp/moved.json" "$old_profile"
old_session
expect_fail "a recorded profile reached through a link gives no older floor" "8 of its entries"
old_install
jq '.permissions.deny = []' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
old_session
expect_fail "a recorded profile with an empty deny list gives no older floor" "the shipped deny floor is not in force"
old_install
jq '.permissions.deny = [""]' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
old_session
expect_fail "a recorded profile whose only deny entry is empty gives no older floor" "the shipped deny floor is not in force"
# A reader that fails while the floors are compared refuses, never passes.
real_sed=$(command -v sed)
# bad_sed_session <D|H> <n>: the older session with a sed that fails its
# <n>th read of that fact kind.
bad_sed_session() {
  old_install
  rm -rf "$tmp/badsed"
  mkdir -p "$tmp/badsed"
  # shellcheck disable=SC2016 # stub source, expanded when the stub runs
  printf '#!/bin/sh\ncase $2 in "s/^%s //p") echo x >>"%s"; [ "$(wc -l <"%s")" -ne %s ] || exit 2 ;; esac\nexec "%s" "$@"\n' \
    "$1" "$tmp/badsed/calls" "$tmp/badsed/calls" "$2" "$real_sed" >"$tmp/badsed/sed"
  chmod 755 "$tmp/badsed/sed"
  posture PATH="$tmp/badsed:$PATH" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
  rm -rf "$tmp/badsed"
}
# Two reads of each kind come before the launch floor's (the one loaded
# layer, then the installed floor); the raised list reads the fourth.
bad_sed_session D 3
expect_fail "launch-floor deny entries that cannot be read fail" "the shipped deny floor cannot be compared"
bad_sed_session H 3
expect_fail "launch-floor guard hooks that cannot be read fail" "the shipped guard hooks cannot be compared"
bad_sed_session H 4
expect_fail "raised guard hooks that cannot be listed fail" "cannot be listed"
# A raised line that cannot be built refuses, never a pass without it. The
# stub fails once only: the refusal cleans its own reason with the same call.
mkdir -p "$tmp/badtool"
real_tr=$(command -v tr)
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
printf '#!/bin/sh\nif [ "$1" = -d ] && [ ! -e "%s" ]; then : >"%s"; exit 1; fi\nexec "%s" "$@"\n' \
  "$tmp/badtool/failed" "$tmp/badtool/failed" "$real_tr" >"$tmp/badtool/tr"
chmod 755 "$tmp/badtool/tr"
old_install
posture PATH="$tmp/badtool:$PATH" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "a settings file name that cannot be cleaned refuses" "cannot be listed"
rm -f "$tmp/badtool/tr" "$tmp/badtool/failed"
# The hook list goes missing after it was written, just before it is read.
mkdir -p "$tmp/badtool/scratch"
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
printf '#!/bin/sh\n[ "$1" != -d ] || rm -f "${STUB_SCRATCH:?}"/mc-posture.*/floor-hooks\nexec "%s" "$@"\n' \
  "$real_tr" >"$tmp/badtool/tr"
chmod 755 "$tmp/badtool/tr"
old_install
posture PATH="$tmp/badtool:$PATH" TMPDIR="$tmp/badtool/scratch" STUB_SCRATCH="$tmp/badtool/scratch" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "a raised hook list that cannot be opened refuses" "cannot be listed"
rm -rf "$tmp/badtool/tr" "$tmp/badtool/scratch"
# The raised hook's script name is read by the name check, by the hook check,
# then for its line: only the last one fails here.
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
printf '#!/bin/sh\ncase $2 in "s|^"*) in=$(cat); case $in in *"mission-control file"*) echo x >>"%s"; [ "$(wc -l <"%s")" -ne 3 ] || exit 2 ;; esac; printf "%%s\\n" "$in" | "%s" "$@"; exit ;; esac\nexec "%s" "$@"\n' \
  "$tmp/badtool/calls" "$tmp/badtool/calls" "$real_sed" "$real_sed" >"$tmp/badtool/sed"
chmod 755 "$tmp/badtool/sed"
old_install
jq '.hooks.PreToolUse |= map(select(.matcher != "Edit|Write|MultiEdit|NotebookEdit"))' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
posture PATH="$tmp/badtool:$PATH" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "a raised guard hook whose name cannot be read refuses" "cannot be listed"
rm -f "$tmp/badtool/sed" "$tmp/badtool/calls"
# A guard lookup that fails once, after the launch floor's hooks were found in
# force (one lookup for the profile, one for each hook), raises none of them.
real_jq=$(command -v jq)
old_install
hooks=$(jq '[.hooks.PreToolUse[].hooks[]] | length' "$old_profile")
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
printf '#!/bin/sh\ncase $1 in -e) echo x >>"%s"; [ "$(wc -l <"%s")" -ne %s ] || exit 5 ;; esac\nexec "%s" "$@"\n' \
  "$tmp/badtool/calls" "$tmp/badtool/calls" "$((hooks + 2))" "$real_jq" >"$tmp/badtool/jq"
chmod 755 "$tmp/badtool/jq"
posture PATH="$tmp/badtool:$PATH" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d)" = "$want" ] && ok "a hook the session was launched with is never printed as raised" \
  || fail "a hook in force since launch is printed as raised: $RC $OUT"
rm -rf "$tmp/badtool"
# The report itself failing to print is not a pass: its pipe has no reader,
# and SIGPIPE is ignored so the write fails instead of killing the check.
old_install
rm -f "$tmp/no-reader" "$tmp/write-rc"
raised_check=(env -u CLAUDE_CONFIG_DIR -u PLANWRIGHT_ROOT -u CLAUDE_PROJECT_DIR HOME="$home" CLAUDE_PLUGIN_ROOT="$old_root"
  PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 /bin/bash "$POSTURE" check --managed "$absent")
# A refusal exits 1 too, so the same call must first pass with a reader.
OUT=$(cd "$proj" && "${raised_check[@]}" 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d)" = "$want" ] \
  || fail "the report the next case cannot write does not pass when it can: $RC $OUT"
(
  trap '' PIPE
  polls=0
  while [ ! -e "$tmp/no-reader" ] && [ "$polls" -lt 600 ]; do
    sleep 0.1
    polls=$((polls + 1))
  done
  cd "$proj" && "${raised_check[@]}" 2>"$tmp/err"
  echo "$?" >"$tmp/write-rc"
) | {
  exec 0<&-
  : >"$tmp/no-reader"
}
RC=$(cat "$tmp/write-rc")
[ "$RC" = 1 ] && grep -q "Broken pipe" "$tmp/err" && ok "a raised report that cannot be written exits 1" \
  || fail "a raised report that could not be written exited $RC: $(cat "$tmp/err")"
# The deny comparison runs for the installed floor, then the launch floor,
# then the raised list: only the last one fails here.
real_awk=$(command -v awk)
mkdir -p "$tmp/badawk"
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
printf '#!/bin/sh\ncase $1 in *"in have"*) echo x >>"%s"; [ "$(wc -l <"%s")" -lt 3 ] || exit 2 ;; esac\nexec "%s" "$@"\n' \
  "$tmp/awk-calls" "$tmp/awk-calls" "$real_awk" >"$tmp/badawk/awk"
chmod 755 "$tmp/badawk/awk"
old_install
posture PATH="$tmp/badawk:$PATH" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
expect_fail "raised entries that cannot be listed fail, never a pass with some missing" "cannot be listed"
rm -rf "$tmp/badawk" "$tmp/awk-calls"
old_install
jq 'del(.hooks)' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
old_session
expect_fail "a recorded profile that wires no guard hook gives no older floor" "8 of its entries"
old_install
mv "$old_root/config" "$tmp/moved-config"
ln -s "$tmp/moved-config" "$old_root/config"
old_session
expect_fail "a recorded profile whose config directory is a link gives no older floor" "8 of its entries"
rm -rf "$old_root" "$tmp/moved-config"
old_install
jq '.hooks.PreToolUse = [{matcher: "Bash", hooks: [{type: "command", command: "true"}]}]' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
old_session
expect_fail "a recorded profile whose only hook is no planwright guard gives no older floor" "is not wired for Bash"

file_guard='Edit|Write|MultiEdit|NotebookEdit'
raised_file_guard="raised${TAB}hook${TAB}scripts/policy-guard.sh mission-control file${TAB}$file_guard"
old_install
jq --arg m "$file_guard" '{allowManagedHooksOnly: true, hooks: {PreToolUse: (.hooks.PreToolUse | map(select(.matcher != $m)))}}' \
  "$old_profile" >"$tmp/managed.json"
old_session --managed "$tmp/managed.json"
expect_fail "a guard the launch floor wired still fails where only managed hooks count and they lack it" "policy-guard.sh mission-control file is not wired for $file_guard"
jq --arg m "$file_guard" '.hooks.PreToolUse |= map(select(.matcher != $m))' "$old_profile" >"$tmp/p" && mv "$tmp/p" "$old_profile"
absolute_profile | jq '{hooks}' >"$home/.claude/settings.json"
old_session --managed "$tmp/managed.json"
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d)" = "$want
$raised_file_guard" ] \
  && ok "where only managed hooks count, a guard another layer wires is raised and the deny entries name the user file" \
  || fail "raised lines under allowManagedHooksOnly are wrong: $RC $OUT"
rm -f "$tmp/managed.json"

old_install
jq --arg m "$file_guard" '.hooks.PreToolUse |= map(select(.matcher != $m))' "$PROFILE" >"$old_profile"
old_session
[ "$RC" = 0 ] && [ "$OUT" = "posture${TAB}pass
$raised_file_guard" ] \
  && ok "a raise that adds only a guard hook prints that hook alone" || fail "a hook-only raise is reported wrongly: $RC $OUT"

old_install
posture CLAUDE_CONFIG_DIR="$tmp/config${TAB}dir" CLAUDE_PLUGIN_ROOT="$old_root" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" PLANWRIGHT_MC_TOKEN=old-token-0123456789 --
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | sed 1d | cut -f 4- | sort -u)" = "$tmp/configdir/settings.json" ] \
  && ok "raised entries name the CLAUDE_CONFIG_DIR settings file, control characters dropped" || fail "raised entries name the wrong user file: $RC $OUT"

reset
absolute_profile >"$home/.claude/settings.json"
mkdir -p "$tmp/badawk"
printf '#!/bin/sh\nexit 2\n' >"$tmp/badawk/awk"
chmod 755 "$tmp/badawk/awk"
posture PATH="$tmp/badawk:$PATH" --
expect_fail "a deny comparison that did not run fails" "cannot be compared with the loaded settings layers"
rm -rf "$tmp/badawk"
rm -rf "$old_root" "$tmp/fleet" "$tmp/moved.json"

# A --project that names no directory would read every project layer as
# absent, a disableAllHooks there included, so it fails rather than passes.
reset
absolute_profile >"$home/.claude/settings.json"
posture -- --project "$tmp/no-such-project"
expect_fail "a --project naming no directory fails" "the project root $tmp/no-such-project is not a directory"

echo "# the worker floor"
# --floor worker holds the layers to the shipped worker profile instead: what a
# launch arriving from another host checks of the worker it starts.
WORKER="$repo_root/config/worker-settings.json"
reset
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$WORKER"
expect_pass "the shipped worker profile under its plugin root passes the worker floor"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --settings "$WORKER"
expect_fail "without --floor, the worker profile does not stand for mission control's" "the shipped deny floor is not in force"
absolute_profile >"$home/.claude/settings.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker
expect_fail "mission control's settings do not stand for the worker floor" "the shipped deny floor is not in force"
posture -- --floor mission-control
expect_pass "--floor mission-control is the default check"

reset
jq '.permissions.deny |= .[1:]' "$WORKER" >"$tmp/worker.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$tmp/worker.json"
expect_fail "a worker profile without one shipped deny entry fails" "the shipped deny floor is not in force: 1 of its entries"
for g in worker-command-guard.sh "policy-guard.sh worker bash" worker-hooks-edit-guard.sh "policy-guard.sh worker mcp"; do
  jq --arg g "scripts/$g" '.hooks.PreToolUse |= map(.hooks |= map(select(.command | contains($g) | not)))' "$WORKER" >"$tmp/worker.json"
  posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$tmp/worker.json"
  expect_fail "a worker profile without $g fails" "the guard hook scripts/$g is not wired"
done
posture CLAUDE_PLUGIN_ROOT="$tmp/nowhere" -- --floor worker --settings "$WORKER"
expect_fail "worker guards wired through a root without them fail" "does not resolve"
printf '%s\n' '{"disableAllHooks": true}' >"$proj/.claude/settings.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$WORKER"
expect_fail "a project layer turning every hook off fails the worker floor" "disableAllHooks"
for kv in '"CLAUDE_CODE_SIMPLE": "1"' '"CLAUDE_CODE_SAFE_MODE": " True "' '"CLAUDE_CODE_SIMPLE": true' '"CLAUDE_CODE_SIMPLE": 1.0' '"CLAUDE_PLUGIN_ROOT": "/nonexistent"'; do
  name=${kv#\"}
  name=${name%%\"*}
  printf '{"env": {%s}}\n' "$kv" >"$proj/.claude/settings.json"
  posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$WORKER"
  expect_fail "a project layer whose env block sets $kv fails the worker floor" "sets $name in its env block"
done
printf '%s\n' '{"env": {"CLAUDE_CODE_SIMPLE": "0", "OTHER": "1"}}' >"$proj/.claude/settings.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$WORKER"
expect_pass "an env block that leaves the hooks on passes the worker floor"
absolute_profile >"$home/.claude/settings.json"
printf '%s\n' '{"env": []}' >"$proj/.claude/settings.json"
posture --
expect_pass "an env entry that is not an object leaves the layer readable"
reset
printf '%s\n' '{"allowManagedHooksOnly": true}' >"$tmp/managed.json"
posture CLAUDE_PLUGIN_ROOT="$repo_root" -- --floor worker --settings "$WORKER" --managed "$tmp/managed.json"
expect_fail "under allowManagedHooksOnly the worker profile's own guards do not count" "is not wired for"
posture -- --floor tower
[ "$RC" = 2 ] && [ -z "$OUT" ] && ok "an unknown --floor is a usage error" || fail "an unknown --floor exited $RC: $OUT $ERR"
rm -f "$tmp/worker.json" "$tmp/managed.json"

echo "# the shipped profile"
# A copy of the check under a root whose own shipped profile is broken.
floor_root="$tmp/floor-root"
mkdir -p "$floor_root/scripts" "$floor_root/config"
cp "$POSTURE" "$floor_root/scripts/mc-posture.sh"
under_floor_root() {
  local real=$POSTURE
  POSTURE="$floor_root/scripts/mc-posture.sh"
  posture "$@"
  POSTURE=$real
}
reset
under_floor_root --
expect_fail "a root with no shipped profile fails" "config/mission-control-settings.json cannot be read"
printf '{ not json\n' >"$floor_root/config/mission-control-settings.json"
under_floor_root --
expect_fail "a shipped profile that does not parse fails" "config/mission-control-settings.json cannot be parsed"
expect_fail "the parse failure carries jq's own error" "parse error"
printf '{"permissions": {"deny": []}}\n' >"$floor_root/config/mission-control-settings.json"
under_floor_root --
expect_fail "a shipped profile with no deny entry fails" "deny floor in config/mission-control-settings.json is empty"
printf '{"permissions": {"deny": ["Bash(x)"]}, "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "true"}]}]}}\n' \
  >"$floor_root/config/mission-control-settings.json"
printf '{"permissions": {"deny": ["Bash(x)"]}}\n' >"$home/.claude/settings.json"
under_floor_root --
expect_fail "a shipped hook naming no planwright script fails" "names no planwright script"
rm -rf "$floor_root"

echo "# the deny floor"
reset
absolute_profile | jq '.permissions.deny |= map(select(. != "Bash(gh pr merge:*)"))' >"$home/.claude/settings.json"
posture --
expect_fail "a set without one shipped deny entry fails" "the shipped deny floor is not in force: 1 of its entries"
expect_fail "the reason names the missing entry" "Bash(gh pr merge:*)"

reset
absolute_profile | jq 'del(.permissions.deny)' >"$home/.claude/settings.json"
posture --
expect_fail "a set with no deny list fails" "the shipped deny floor is not in force"

reset
posture --
expect_fail "no settings at all fails" "the shipped deny floor is not in force"

echo "# the guard hooks"
reset
absolute_profile | jq 'del(.hooks)' >"$home/.claude/settings.json"
posture --
expect_fail "a set whose guard hooks are not wired fails" "is not wired for"

reset
absolute_profile | jq '.hooks.PreToolUse |= map(select(.matcher != "Edit|Write|MultiEdit|NotebookEdit"))' >"$home/.claude/settings.json"
posture --
expect_fail "the file-tool guard missing fails, naming its matcher" "policy-guard.sh mission-control file is not wired for Edit|Write|MultiEdit|NotebookEdit"

reset
absolute_profile | jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks) |= map(select(.command | test("tower-command-guard") | not))' >"$home/.claude/settings.json"
posture --
expect_fail "the command guard missing fails" "tower-command-guard.sh mission-control is not wired for Bash"

reset
absolute_profile | jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .matcher) |= "Read"' >"$home/.claude/settings.json"
posture --
expect_fail "a guard wired under another matcher fails" "is not wired for Bash"

reset
posture -- --settings "$PROFILE"
expect_fail "hooks wired through an unset CLAUDE_PLUGIN_ROOT fail" "does not resolve"

reset
posture CLAUDE_PLUGIN_ROOT="$tmp/nowhere" -- --settings "$PROFILE"
expect_fail "hooks wired through a root without the guards fail" "does not resolve"

reset
mkdir -p "$tmp/noexec/scripts"
cp "$repo_root/scripts/tower-command-guard.sh" "$repo_root/scripts/policy-guard.sh" "$tmp/noexec/scripts/"
chmod 644 "$tmp/noexec/scripts/"*.sh
posture CLAUDE_PLUGIN_ROOT="$tmp/noexec" -- --settings "$PROFILE"
expect_fail "hooks wired to guards that are not executable fail" "does not resolve"
rm -rf "$tmp/noexec"

reset
absolute_profile | jq '(.. | objects | select(has("command")) | .command) |= (if test("tower-command-guard") then . + " >/dev/null" else . end)' >"$home/.claude/settings.json"
posture --
expect_fail "a guard hook whose verdict is discarded is not wired" "tower-command-guard.sh mission-control is not wired for Bash"

reset
absolute_profile | jq '(.. | objects | select(has("command")) | .command) |= sub(" \\|\\| \\{.*$"; "")' >"$home/.claude/settings.json"
posture --
expect_fail "a policy hook without its fail-closed suffix is not wired" "policy-guard.sh mission-control bash is not wired for Bash"

reset
mkdir -p "$tmp/lookalike/scripts"
cp "$repo_root/scripts/tower-command-guard.sh" "$repo_root/scripts/policy-guard.sh" "$tmp/lookalike/scripts/"
posture CLAUDE_PLUGIN_ROOT="$tmp/lookalike" -- --settings "$PROFILE"
expect_fail "executable guards outside a planwright root do not resolve" "does not resolve to a planwright guard"
rm -rf "$tmp/lookalike"

reset
absolute_profile | jq '.disableAllHooks = true' >"$home/.claude/settings.json"
posture --
expect_fail "a layer turning every hook off fails" "disableAllHooks"

reset
absolute_profile >"$home/.claude/settings.json"
printf '{"allowManagedHooksOnly": true}\n' >"$tmp/managed.json"
posture -- --managed "$tmp/managed.json"
expect_fail "under allowManagedHooksOnly, guards wired outside the managed layer do not count" "is not wired for"
absolute_profile | jq '.allowManagedHooksOnly = true' >"$tmp/managed.json"
posture -- --managed "$tmp/managed.json"
expect_pass "under allowManagedHooksOnly, guards wired in the managed layer count"
reset
absolute_profile | jq '.allowManagedHooksOnly = true' >"$home/.claude/settings.json"
posture --
expect_pass "allowManagedHooksOnly outside the managed layer changes nothing"

reset
absolute_profile >"$home/.claude/settings.json"
printf '{"allowManagedPermissionRulesOnly": true}\n' >"$tmp/managed.json"
posture -- --managed "$tmp/managed.json"
expect_fail "under allowManagedPermissionRulesOnly, deny entries outside the managed layer do not count" "the shipped deny floor is not in force"
absolute_profile | jq '{allowManagedPermissionRulesOnly: true, permissions: {deny: .permissions.deny}}' >"$tmp/managed.json"
posture -- --managed "$tmp/managed.json"
expect_pass "under allowManagedPermissionRulesOnly, the managed layer's deny entries count"
absolute_profile | jq '.allowManagedPermissionRulesOnly = true' >"$home/.claude/settings.json"
posture --
expect_pass "allowManagedPermissionRulesOnly outside the managed layer changes nothing"

echo "# forged projections"
reset
absolute_profile | jq '.permissions.deny |= (map(select(. != "Bash(gh pr merge:*)")) + ["Bash(x)\nD Bash(gh pr merge:*)"])' >"$home/.claude/settings.json"
posture --
expect_fail "a deny entry carrying a newline that would forge another entry fails" "control character"

reset
absolute_profile | jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks) as $h
  | .hooks.PreToolUse |= map(select(.matcher != "Bash"))
  | .hooks.PreToolUse += [{matcher: "Read", hooks: [$h[] | .command = ("true\nH Bash\u001f" + .command)]}]' >"$home/.claude/settings.json"
posture --
expect_fail "a hook command carrying a newline that would forge a wired hook fails" "control character"

reset
absolute_profile | jq '.disableAllHooks = "false\nF false false"' >"$home/.claude/settings.json"
posture --
expect_fail "a hook switch carrying a control character fails" "control character"

reset
absolute_profile | jq '.permissions.deny += ["Bash(x)\u007f"]' >"$home/.claude/settings.json"
posture --
expect_fail "a deny entry carrying a DEL fails" "control character"

reset
absolute_profile | jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .matcher) |= "Bash\t"' >"$home/.claude/settings.json"
posture --
expect_fail "a matcher carrying a tab fails" "control character"

echo "# unreadable layers"
reset
absolute_profile >"$home/.claude/settings.json"
printf '{ not json\n' >"$proj/.claude/settings.local.json"
posture --
expect_fail "a layer that does not parse fails, naming it" "settings.local.json cannot be parsed"

reset
absolute_profile >"$home/.claude/settings.json"
printf '{"permissions":{"deny":"Bash(x)"}}\n' >"$proj/.claude/settings.json"
posture --
expect_fail "a layer whose deny is not a list fails" "proj/.claude/settings.json cannot be parsed"

reset
absolute_profile >"$home/.claude/settings.json"
printf '[1]\n' >"$proj/.claude/settings.json"
posture --
expect_fail "a layer that is not an object fails" "proj/.claude/settings.json cannot be parsed"

reset
absolute_profile >"$home/.claude/settings.json"
printf '{"hooks": {"PreToolUse": {"matcher": "Bash"}}}\n' >"$proj/.claude/settings.json"
posture --
expect_fail "a layer whose PreToolUse is not a list fails" "proj/.claude/settings.json cannot be parsed"

reset
absolute_profile >"$home/.claude/settings.json"
ln -s "$tmp/nowhere.json" "$proj/.claude/settings.local.json"
posture --
expect_fail "a layer that is a dangling link fails" "settings.local.json cannot be read"

# A reason carrying a control character is still one line.
reset
absolute_profile >"$home/.claude/settings.json"
posture -- --project "$tmp/no
such"
expect_fail "a reason naming a path with a newline stays one line" "nosuch is not a directory"

reset
absolute_profile >"$home/.claude/settings.json"
posture -- --settings "$tmp/missing.json"
expect_fail "a --settings file that does not exist fails" "missing.json does not exist"

echo "# jq failures"
# A jq that fails inside a session (a version-manager shim resolving
# differently there, a fork or exec failing under load) must say which jq
# ran, how it exited and what it said, never only that a layer cannot parse.
real_jq=$(command -v jq)
reset
absolute_profile | jq '.permissions.deny |= map(select(. != "Bash(gh pr merge:*)"))' >"$home/.claude/settings.json"
posture --
expect_fail "a refusal names the jq the check resolved" "jq: $real_jq"
case $OUT in
  *" (jq: $real_jq)") ok "the jq the check resolved ends the reason" ;;
  *) fail "the reason does not end naming the jq: $OUT" ;;
esac

# stub_jq <dir> <body>: a jq at <dir>/jq running the sh <body>, with REAL the
# real jq and the call count kept in STUB_COUNT; stub_run <dir> [env...] runs
# the check with it first on PATH.
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
stub_jq() {
  rm -rf "$1"
  mkdir -p "$1"
  printf '#!/bin/sh\nREAL=%s\nn=$(($(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1))\necho "$n" >"$STUB_COUNT"\n%s\n' \
    "$real_jq" "$2" >"$1/jq"
  chmod 755 "$1/jq"
}
stub_run() {
  local dir=$1
  shift
  rm -f "$tmp/count"
  posture PATH="$dir:$PATH" STUB_COUNT="$tmp/count" "$@" --
}
# shellcheck disable=SC2016 # stub source, expanded when the stub runs
flaky='if [ "$n" -ge "$STUB_FAIL_FROM" ] && [ "$n" -le "$STUB_FAIL_TO" ]; then echo "stub: fork failed" >&2; exit 1; fi
exec "$REAL" "$@"'
stub_jq "$tmp/flaky" "$flaky"
flaky_run() { stub_run "$tmp/flaky" STUB_FAIL_FROM="$1" STUB_FAIL_TO="$2"; } # <from> <to>
reset
absolute_profile >"$home/.claude/settings.json"
flaky_run 1 1
expect_pass "a floor parse that fails once is retried and passes"
flaky_run 2 2
expect_pass "a layer parse that fails once is retried and passes"
flaky_run 1 2
expect_fail "a floor parse that fails twice fails" "config/mission-control-settings.json cannot be parsed"
expect_fail "the twice-failed parse names jq's exit status and error" "jq exited 1: stub: fork failed"
flaky_run 2 3
expect_fail "a layer parse that fails twice fails, naming the layer" "$home/.claude/settings.json cannot be parsed"

stub_jq "$tmp/shim" 'echo "shim ERROR: jq@1.8.2 is not installed" >&2
echo "shim: run the install first" >&2
exit 3'
reset
absolute_profile >"$home/.claude/settings.json"
stub_run "$tmp/shim"
expect_fail "a jq writing an error and exiting nonzero names its status" "cannot be parsed: jq exited 3"
expect_fail "the reason carries jq's stderr, every line of it" "jq@1.8.2 is not installed shim: run the install first"
expect_fail "the reason names the jq that ran" "jq: $tmp/shim/jq"

stub_jq "$tmp/gone" 'echo "shim: exec: jq-1.8.2: not found" >&2
exit 127'
stub_run "$tmp/gone"
expect_fail "a jq that cannot find what it runs says jq was not found at its path" "jq not found at $tmp/gone/jq"

stub_jq "$tmp/noexec" 'echo "shim: exec: jq-1.8.2: Permission denied" >&2
exit 126'
stub_run "$tmp/noexec"
expect_fail "a jq that cannot execute what it runs says so, not that jq is missing" "jq at $tmp/noexec/jq cannot be executed (exit 126)"

# jq's errors quote the layer's own content, so a C1 control (here CSI) in a
# settings file would otherwise reach the reason and a terminal showing it.
stub_jq "$tmp/ctl" 'printf "tab\there cr\rhere csi\302\233here\n" >&2
exit 3'
stub_run "$tmp/ctl"
expect_fail "tabs and CRs in jq's error become spaces" "jq exited 3: tab here cr here csi"
c1=$(printf '\233')
case $OUT in
  *"$c1"*) fail "a C1 control in jq's error reached the reason: $OUT" ;;
  *) ok "C1 controls in jq's error are dropped" ;;
esac

stub_jq "$tmp/mute" 'exit 6'
stub_run "$tmp/mute"
expect_fail "a jq failing silently names its status and nothing after it" "cannot be parsed: jq exited 6 (jq: $tmp/mute/jq)"

stub_jq "$tmp/loud" 'printf "%0400d" 0 | tr 0 a >&2
echo TAILMARK >&2
exit 4'
stub_run "$tmp/loud"
expect_fail "a long jq error is carried" "jq exited 4: aaaa"
case $OUT in
  *TAILMARK*) fail "a jq error past its cap reached the reason: $OUT" ;;
  *) ok "a jq error is cut at its cap" ;;
esac
rm -rf "$tmp/flaky" "$tmp/shim" "$tmp/gone" "$tmp/noexec" "$tmp/ctl" "$tmp/mute" "$tmp/loud" "$tmp/count"

echo "# missing tools"
# A tool the check reads with, gone from PATH, is a check that did not run,
# never a pass.
for gone in jq sed awk grep; do
  reset
  absolute_profile >"$home/.claude/settings.json"
  rm -rf "$tmp/tools"
  mkdir -p "$tmp/tools"
  for t in jq sed awk grep tr mktemp rm dirname uname git cat; do
    [ "$t" = "$gone" ] || ln -s "$(command -v "$t")" "$tmp/tools/$t"
  done
  posture PATH="$tmp/tools" --
  want="$gone is required"
  [ "$gone" != jq ] || want="jq is required and was not found on PATH: $tmp/tools"
  if [ "$RC" = 2 ] && [ -z "$OUT" ] && case $ERR in *"$want"*) true ;; *) false ;; esac then
    ok "with $gone missing, the check says it did not run (exit 2)"
  else
    fail "with $gone missing, the check exited $RC: $OUT $ERR"
  fi
done
rm -rf "$tmp/tools"

echo "# usage"
if OUT=$(/bin/bash "$POSTURE" --help 2>&1) && case $OUT in usage:*) true ;; *) false ;; esac then
  ok "--help prints the usage and exits 0"
else
  fail "--help did not print the usage with exit 0"
fi
help_flat=$(printf '%s\n' "$OUT" | tr '\n' ' ' | tr -s ' ')
case $help_flat in
  *"Every reason ends with (jq: <path>), the jq resolved from PATH when the check starts."*)
    ok "--help says how every reason ends"
    ;;
  *) fail "--help does not say every reason ends with the jq's path" ;;
esac
OUT=$(/bin/bash "$POSTURE" 2>&1)
[ "$?" = 2 ] && ok "no verb is a usage error" || fail "no verb did not exit 2"
OUT=$(/bin/bash "$POSTURE" check --bogus 2>&1)
[ "$?" = 2 ] && ok "an unknown flag is a usage error" || fail "an unknown flag did not exit 2"
OUT=$(/bin/bash "$POSTURE" check --settings '' 2>&1)
[ "$?" = 2 ] && ok "an empty --settings value is a usage error" || fail "an empty --settings value did not exit 2"

if [ "$failures" -eq 0 ]; then
  echo "PASS: test-mc-posture.sh"
else
  echo "FAIL: test-mc-posture.sh ($failures)" >&2
  exit 1
fi
