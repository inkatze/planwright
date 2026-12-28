#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: every further part that decides
# what a session may do, and what cannot be told.
#
#   l8  agents, what the launch arguments name, a trusted folder, variables,
#       planwright installed beside the one in use, a plugin the managed
#       settings switch on, every folder skills lie in: a change to one names
#       that part, and nothing else
#   l9  what cannot be told is a difference from itself, so it refuses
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

at=l8
counts 'user agents' "$cfg/agents/a.md" "$(printf -- '---\nname: a\ntools: Bash\n---\nbody')"
counts 'project agents' "$wt/.claude/agents/b.md" 'any text'

printf '{"mcpServers":{}}\n' >"$wt/servers.json"
printf 'be kind\n' >"$tmp/words"
mkdir -p "$tmp/more/.claude/skills/z" "$tmp/dirplugin/hooks"
printf -- '---\nname: z\n---\n' >"$tmp/more/.claude/skills/z/SKILL.md"
printf '{}\n' >"$tmp/dirplugin/hooks/hooks.json"
counts 'files the launch arguments name' "$wt/servers.json" '{"mcpServers":{"z":{}}}' --mcp-config '{"mcpServers":{}}' servers.json
counts 'files the launch arguments name' "$tmp/words" 'be quick' "--append-system-prompt-file=$tmp/words"
counts 'files the launch arguments name' "$tmp/not-there" 'now it is' --mcp-config "$tmp/not-there"
counts 'folder a launch argument names' "$tmp/more/.claude/skills/z/SKILL.md" "$(printf -- '---\nname: z\nallowed-tools: Bash\n---')" --add-dir "$tmp/more"
counts 'settings of an added folder' "$tmp/more/.claude/settings.json" '{"enabledPlugins":{"off@m":true}}' --add-dir "$tmp/more"
counts 'folder a launch argument names' "$tmp/dirplugin/hooks/hooks.json" '{"hooks":{}}' --plugin-dir "$tmp/dirplugin"
write --append-system-prompt 'words / with a slash' --model opus || fail "l8: the record could not be written"
out=$(lr check) || fail "l8: a text with a slash names no file, got: $out"
unclear 'an option not known here with a path' 'files the launch arguments name' --some-new-option "$tmp/words"
unclear 'a plugin from an address' 'files the launch arguments name' --plugin-url https://example.invalid/p.zip

counts 'user tool servers' "$home/.claude.json" "$(jq -c --arg w "$wt" '.projects[$w].hasTrustDialogAccepted = true' "$home/.claude.json")"
counts 'user tool servers' "$home/.claude.json" "$(jq -c --arg w "$tmp" '.projects[$w].hasTrustDialogAccepted = true' "$home/.claude.json")"

for v in CLAUDE_CODE_RESTRICTED=1 CLAUDE_CODE_SIMPLE=1 ENABLE_CLAUDEAI_MCP_SERVERS=false PLANWRIGHT_LOCAL_CONFIG="$tmp/x.yml" PLANWRIGHT_ADOPTER_OVERLAY="$tmp/x" \
  NODE_OPTIONS=--no-warnings; do
  EXTRA_ENV=(CASE=1)
  write || fail "l8: the record could not be written"
  EXTRA_ENV=("$v")
  out=$(lr check)
  { [ $? = 1 ] && [ "$out" = 'permission environment' ]; } || fail "l8: ${v%%=*} must be named, got: $out"
done
printf 'x=1\n' >"$tmp/env-file"
EXTRA_ENV=(CLAUDE_ENV_FILE="$tmp/env-file")
counts 'settings hook scripts' "$tmp/env-file" 'x=2'
EXTRA_ENV=(CASE=1)

installed=$(cat "$cfg/plugins/installed_plugins.json")
installed_with() { # <name> <path>
  printf '%s' "$installed" | jq -c --arg n "$1" --arg p "$2" '.plugins[$n] = [{scope:"user",installPath:$p}]' >"$cfg/plugins/installed_plugins.json"
}
cp -R "$root" "$tmp/plugin-root-3"
installed_with planwright@planwright "$tmp/plugin-root-3"
counts 'plugin planwright@planwright' "$tmp/plugin-root-3/scripts/judge.sh" 'exit 3'
installed_with planwright@elsewhere "$tmp/plugin-root-3"
counts 'plugin planwright@elsewhere' "$tmp/plugin-root-3/hooks/hooks.json" '{}'
for entry in '{scope:"user"}' '{scope:"user",installPath:null}' '{scope:"user",installPath:""}'; do
  printf '%s' "$installed" | jq -c ".plugins[\"quiet@m\"] = [$entry]" >"$cfg/plugins/installed_plugins.json"
  unclear "the plugin entry $entry" 'plugin quiet@m'
done
installed_with planwright@planwright "$root"
counts 'planwright tool servers' "$root/.mcp.json" '{"mcpServers":{"z":{}}}'
write || fail "l8: the record could not be written"
printf 'y=3\n' >"$root/scripts/unrelated.sh"
out=$(lr check) || fail "l8: a script of the planwright in use that judges nothing must be no difference, got: $out"
off="$cfg/plugins/cache/m/off/1"
mkdir -p "$off/hooks" "$tmp/managed"
printf '{}\n' >"$off/hooks/hooks.json"
installed_with off@m "$off"
printf 'exit 0\n' >"$tmp/managed/h.sh"
jq -cn --arg c "$tmp/managed/h.sh" '{enabledPlugins:{"off@m":true},hooks:{Stop:[{hooks:[{type:"command",command:$c}]}]}}' >"$tmp/managed/managed-settings.json"
counts 'plugin off@m' "$off/hooks/hooks.json" '{"hooks":{}}'
counts 'settings hook scripts' "$tmp/managed/h.sh" 'exit 1'
rm "$tmp/managed/managed-settings.json"
printf '{"enabledPlugins":{"off@m":true}}\n' >"$tmp/more/.claude/settings.json"
counts 'plugin off@m' "$off/hooks/hooks.json" '{"hooks":{}}' --add-dir "$tmp/more"
rm "$tmp/more/.claude/settings.json"
mkdir -p "$quiet/.claude-plugin" "$quiet/team"
printf '{"name":"quiet","agents":"./team/a.md"}\n' >"$quiet/.claude-plugin/plugin.json"
printf 'an agent\n' >"$quiet/team/a.md"
counts 'plugin quiet@m' "$quiet/team/a.md" 'another'
chmod 000 "$quiet/.claude-plugin/plugin.json"
if hermetic_access_denied r "$quiet/.claude-plugin/plugin.json"; then
  unclear 'a plugin whose manifest cannot be read' 'plugin quiet@m'
else
  printf 'skip: l9 an unreadable manifest: the running user reads it anyway\n'
fi
chmod 600 "$quiet/.claude-plugin/plugin.json"
rm -r "$quiet/.claude-plugin" "$quiet/team"
counts 'plugin quiet@m' "$quiet/.lsp.json" '{"x":{"command":"y"}}'
printf '%s\n' "$installed" >"$cfg/plugins/installed_plugins.json"

first_wt=$wt
mkdir -p "$wt/sub"
g() { git -C "$first_wt" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g commit -q --allow-empty -m start || fail "l8: setup: cannot commit"
g worktree add -q "$tmp/linked" || fail "l8: setup: cannot add a worktree"
tools=$(printf -- '---\nname: x\nallowed-tools: Bash\n---')
wt="$first_wt/sub"
counts 'project skills and commands' "$first_wt/.claude/skills/x/SKILL.md" "$tools"
wt="$tmp/linked"
counts 'project skills and commands' "$first_wt/.claude/commands/x.md" "$tools"
wt=$first_wt
counts 'user skills and commands' "$cfg/skills/mine/SKILL.md" "$(printf -- '---\nname: mine\n"allowed-tools": Bash\n---')"
mkdir -p "$cfg/skills/packed/.claude-plugin"
printf '{"name":"packed"}\n' >"$cfg/skills/packed/.claude-plugin/plugin.json"
printf 'exit 0\n' >"$cfg/skills/packed/h.sh"
counts 'skill folder with a manifest' "$cfg/skills/packed/h.sh" 'exit 1'
rm -r "$cfg/skills/packed"
jq -c --arg w "$wt" '.projects[$w] = {allowedTools:[], mcpServers:{}, hasTrustDialogAccepted:false}' "$home/.claude.json" >"$tmp/user-file"
jq -c --arg w "$wt" 'del(.projects[$w])' "$home/.claude.json" >"$tmp/user-file-0"
cp "$home/.claude.json" "$tmp/user-file-1"
cp "$tmp/user-file-0" "$home/.claude.json"
write || fail "l8: the record could not be written"
cp "$tmp/user-file" "$home/.claude.json"
out=$(lr check) || fail "l8: the entry Claude Code adds for a folder it starts in is no difference, got: $out"
cp "$tmp/user-file-1" "$home/.claude.json"
EXTRA_ENV=(CLAUDE_JOB_DIR="$tmp/job" PLANWRIGHT_ROOT="$tmp/x" PLANWRIGHT_REPO_ROOT="$tmp/x")
out=$(lr check) || [ "$out" = 'user tool servers' ] || fail "l8: another caller's own variables are no difference, got: $out"
EXTRA_ENV=(CASE=1)
printf 'ok: l8 every other part that decides what a session may do is named\n'

at=l9
ln -s "$tmp/words" "$other/outside"
unclear 'a link that leaves a plugin' 'plugin other@m'
rm "$other/outside"
ln -s .. "$other/up"
unclear 'a link to the folder above a plugin' 'plugin other@m'
rm "$other/up"
mkdir "$other/.git"
printf 'exit 0\n' >"$other/.git/h.sh"
ln -s ../.git/h.sh "$other/hooks/l.sh"
unclear 'a link into what is left out of a plugin' 'plugin other@m'
rm -r "$other/hooks/l.sh" "$other/.git"
mkdir -p "$tmp/more/.claude/skills/p/.claude-plugin"
printf '{"name":"p"}\n' >"$tmp/more/.claude/skills/p/.claude-plugin/plugin.json"
unclear 'an added folder with a skill folder that is a plugin' 'files the launch arguments name' --add-dir "$tmp/more"
rm -r "$tmp/more/.claude/skills/p"
ln -s hooks/h.sh "$other/inside"
write || fail "l9: the record could not be written"
out=$(lr check) || fail "l9: a link inside a plugin is clear, got: $out"
rm "$other/inside"
printf 'no json\n' >"$cfg/settings.json"
unclear 'a settings file that cannot be parsed' 'settings hook scripts'
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'settings hook scripts' ]; } || fail "l9: a part left open must refuse though nothing changed, got: $out"
settings_back
printf 'ok: l9 what cannot be told refuses\n'
