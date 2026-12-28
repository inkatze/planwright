#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: how a hook, a variable or a path has
# to be written to be compared.
#
#   l23 an interpreter behind a link counts by where the link leads
#   l24 what is no whole path is taken from the launch folder, whoever asks
#   l26 a plain word is a program only where one of that name lies on PATH
#   l27 only a guard in planwright's own scripts folder is taken for one
#   l28 a settings file that sets a variable the hooks are read with leaves the
#       part open
#
# Hermetic but for the host's own managed settings, which the script always
# reads: every other settings folder, plugin and repository is case-local.
# Runs standalone under /bin/bash (bash 3.2).
# shellcheck disable=SC2016,SC2034 # hook commands, expanded by the shell that runs them; the fixture reads `at`
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
LR="$here/../scripts/fleet-launch-record.sh"
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# shellcheck source=tests/lib/fleet-launch-record-fixture.sh
. "$here/lib/fleet-launch-record-fixture.sh"

G='$HOME/.claude/scripts/gate.sh'
at=l23
mkdir -p "$tmp/links"
ln -s /bin/sh "$tmp/links/sh"
hook "$(jq -cn --arg c "$tmp/links/sh $G" '{command:$c}')"
write || fail "l23: the record could not be written"
[ -z "$(open_parts)" ] || fail "l23: setup: open already: $(open_parts)"
rm "$tmp/links/sh"
# One that is not the first by another name, as bash is on some hosts.
other_program=/bin/bash
[ ! "$other_program" -ef /bin/sh ] || other_program=/usr/bin/awk
ln -s "$other_program" "$tmp/links/sh"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'settings hook scripts' ]; } || fail "l23: a link to another program of the system must be named, got: $out"
settings_back
printf 'ok: l23 an interpreter behind a link counts by where the link leads\n'

at=l24
mkdir -p "$wt/plug/hooks" "$tmp/elsewhere/plug/hooks"
printf '{}\n' >"$wt/plug/hooks/hooks.json"
printf '{"hooks":{}}\n' >"$tmp/elsewhere/plug/hooks/hooks.json"
EXTRA_ENV=(CLAUDE_CODE_PLUGIN_DIRS=plug)
(cd "$wt" && write) || fail "l24: the record could not be written"
cd "$tmp/elsewhere" || fail "l24: setup"
out=$(lr check) || fail "l24: a check from another folder must be equal, got: $out"
printf '{"hooks":{}}\n' >"$wt/plug/hooks/hooks.json"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'plugin in plug' ]; } || fail "l24: a change in the launch folder must be named, got: $out"
cd "$tmp" || fail "l24: setup"
# A name with an equals sign in it is a path all the same.
mkdir -p "$wt/m=n/.claude/skills/s" "$wt/p=q/skills/s"
printf -- '---\nname: s\nallowed-tools: Read\n---\n' | tee "$wt/m=n/.claude/skills/s/SKILL.md" >"$wt/p=q/skills/s/SKILL.md"
EXTRA_ENV=(PLANWRIGHT_MANAGED_SETTINGS_DIR=m=n)
counts 'managed skills and commands' "$wt/m=n/.claude/skills/s/SKILL.md" "$(printf -- '---\nname: s\nallowed-tools: Bash\n---')"
rm -r "$wt/m=n"
ln -s nowhere "$wt/m=n"
write || fail "l24: the record could not be written"
[ -z "$(open_parts)" ] || fail "l24: a managed folder that is not there is clear, got open: $(open_parts)"
rm "$wt/m=n"
EXTRA_ENV=(CASE=1)
installed=$(cat "$cfg/plugins/installed_plugins.json")
printf '%s' "$installed" | jq -c '.plugins["near@m"] = [{scope:"user",installPath:"p=q"}]' >"$cfg/plugins/installed_plugins.json"
counts 'plugin near@m' "$wt/p=q/skills/s/SKILL.md" "$(printf -- '---\nname: s\nallowed-tools: Bash\n---')"
printf '%s\n' "$installed" >"$cfg/plugins/installed_plugins.json"
printf 'ok: l24 what is no whole path is taken from the launch folder\n'

at=l26
for c in read wait part usage; do
  # Some hosts have a program for a word of the shell too.
  ! type -P "$c" >/dev/null || continue
  hook "$(jq -cn --arg c "$G $c" '{command:$c}')"
  write || fail "l26: the record could not be written"
  [ -z "$(open_parts)" ] || fail "l26: the word $c names no program, got open: $(open_parts)"
done
settings_back
EXTRA_ENV=('NODE_OPTIONS=--max_old_space_size=4096 --stack-trace-limit=50')
write || fail "l26: the record could not be written"
[ -z "$(open_parts)" ] || fail "l26: a Node option with a number is clear, got open: $(open_parts)"
for v in --require=1 --import=1 --experimental_loader=1 --test-reporter=1; do
  EXTRA_ENV=("NODE_OPTIONS=$v")
  unclear "NODE_OPTIONS as $v" 'settings hook scripts'
done
EXTRA_ENV=(CASE=1)
printf 'ok: l26 a plain word is a program only where one lies on PATH\n'

at=l27
printf '#!/bin/sh\nexit 0\n' >"$tmp/x-guard.sh"
printf 'exit 0\n' >"$wt/payload"
hook '{"command":"$CLAUDE_PLUGIN_ROOT/scripts/../../x-guard.sh payload"}'
unclear 'a script beside planwright given a file' 'settings hook scripts'
settings_back
printf 'ok: l27 only a guard of planwright is taken for one\n'

at=l28
mkdir -p "$tmp/managed"
for v in CLAUDE_ENV_FILE CLAUDE_CODE_SHELL BASH_ENV CLAUDE_CODE_SHELL_PREFIX CLAUDE_CODE_PROCESS_WRAPPER NODE_OPTIONS \
  HOME CLAUDE_PLUGIN_ROOT CLAUDE_PROJECT_DIR CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CODE_PLUGIN_CACHE_DIR CLAUDE_CONFIG_DIR; do
  printf '%s' "$user_settings" | jq -c --arg v "$v" '.env = {($v): "/x/y"}' >"$cfg/settings.json"
  unclear "$v in a settings file" 'settings hook scripts'
done
settings_back
printf '{"env":{"BASH_ENV":"/x/y"}}\n' >"$tmp/managed/managed-settings.json"
unclear 'BASH_ENV in the managed settings' 'settings hook scripts'
rm "$tmp/managed/managed-settings.json"
printf '%s' "$user_settings" | jq -c '.env = {"MADE_UP": "x"}' >"$cfg/settings.json"
write || fail "l28: the record could not be written"
[ -z "$(open_parts)" ] || fail "l28: any other variable of a settings file is clear, got open: $(open_parts)"
settings_back
printf 'ok: l28 a settings file that sets one of those variables leaves the part open\n'
