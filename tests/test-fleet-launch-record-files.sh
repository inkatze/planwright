#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: the files behind a part.
#
#   l13 a file counts with whether it can be run
#   l14 a file is taken for what Claude Code reads in it: one JSON object, the
#       keys and the frontmatter however they are written
#   l15 a folder or a name with an unusual form is read all the same
#   l16 a link counts only where every step of it stays in its plugin
#   l19 a key of a settings file names no file that is written
#   l20 a name with a control character leaves its part open
#   l21 what cannot be listed or read leaves its part open
#   l22 a file counts with its place and with the line that opens its frontmatter
#   l25 a user file that sets nothing is the same as none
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

at=l13
# mode_counts <part> <file>: no longer to be run, the file is named.
mode_counts() {
  chmod u+x "$2"
  write || fail "l13: the record could not be written"
  chmod u-x "$2"
  out=$(lr check)
  { [ $? = 1 ] && [ "$out" = "$1" ]; } || fail "l13: ${2##*/} that cannot be run any more must name '$1', got: $out"
  chmod u+x "$2"
}
mode_counts 'settings hook scripts' "$cfg/scripts/gate.sh"
mode_counts 'plugin other@m' "$other/hooks/h.sh"
mode_counts 'planwright permission scripts' "$root/scripts/judge.sh"
printf 'ok: l13 whether a file can be run counts\n'

at=l14
mkdir -p "$tmp/managed"
printf '{}\n' >"$tmp/managed/managed-settings.json"
for f in "$cfg/settings.json" "$tmp/managed/managed-settings.json"; do
  write || fail "l14: the record could not be written"
  cp "$f" "$tmp/one-object"
  printf '{}\n' >>"$f"
  out=$(lr check)
  { [ $? = 1 ] && printf '%s\n' "$out" | grep -qx 'settings hook scripts'; } || fail "l14: a second object in ${f##*/} must leave the hooks open, got: $out"
  cp "$tmp/one-object" "$f"
done
rm "$tmp/managed/managed-settings.json"
mkdir -p "$quiet/.claude-plugin" "$quiet/team"
printf '{}\n' >"$quiet/team/h.json"
printf '{"name":"quiet","h\\u006foks":"./team/h.json"}\n' >"$quiet/.claude-plugin/plugin.json"
counts 'plugin quiet@m' "$quiet/team/h.json" '{"hooks":{}}'
printf '{"name":"quiet"}\n{}\n' >"$quiet/.claude-plugin/plugin.json"
unclear 'a manifest of two objects' 'plugin quiet@m'
rm -r "$quiet/.claude-plugin" "$quiet/team"
printf -- '---\nname: quiet\nallowed-tools: Read\n---\n' >"$quiet/SKILL.md"
counts 'plugin quiet@m' "$quiet/SKILL.md" "$(printf -- '---\nname: quiet\nallowed-tools: Bash\n---')"
rm "$quiet/SKILL.md"
printf -- '---\f\nname: mine\nallowed-tools: Read\n---\n' >"$cfg/skills/mine/SKILL.md"
counts 'user skills and commands' "$cfg/skills/mine/SKILL.md" "$(printf -- '---\f\nname: mine\nallowed-tools: Bash\n---')"
printf '{"mcpServers":{}}\n' >"$wt/[a].json"
counts 'files the launch arguments name' "$wt/[a].json" '{"mcpServers":{"z":{}}}' --mcp-config '[a].json'
printf 'ok: l14 a file is read the way Claude Code reads it\n'

at=l15
mkdir -p "$tmp/policies" "$tmp/plugin-behind-a-link/hooks" "$cfg/plugins/synced"
printf '{}\n' >"$tmp/policies/a.json"
ln -s "$tmp/policies" "$tmp/managed/managed-settings.d"
counts 'managed settings' "$tmp/policies/a.json" '{"permissions":{}}'
chmod 000 "$tmp/policies"
if hermetic_access_denied r "$tmp/policies"; then
  unclear 'a folder of managed settings that cannot be read' 'managed settings'
else
  printf 'skip: l15 an unreadable folder: the running user reads it anyway\n'
fi
chmod 700 "$tmp/policies"
rm "$tmp/managed/managed-settings.d"
printf '{}\n' >"$tmp/plugin-behind-a-link/hooks/hooks.json"
ln -s "$tmp/plugin-behind-a-link" "$cfg/plugins/synced/linked"
counts 'plugin in linked' "$tmp/plugin-behind-a-link/hooks/hooks.json" '{"hooks":{}}'
rm "$cfg/plugins/synced/linked"
cp -R "$other" "$tmp/back\\slash"
cp "$cfg/plugins/installed_plugins.json" "$tmp/installed"
jq -c --arg p "$tmp/back\\slash" '.plugins["back@m"] = [{scope:"user",installPath:$p}]' "$tmp/installed" >"$cfg/plugins/installed_plugins.json"
counts 'plugin back@m' "$tmp/back\\slash/hooks/h.sh" 'exit 1'
cp "$tmp/installed" "$cfg/plugins/installed_plugins.json"
odd="$cfg/skills/a$(printf '\t')b"
mkdir -p "$odd/.claude-plugin"
printf '{"name":"odd"}\n' >"$odd/.claude-plugin/plugin.json"
ln -s "$tmp/policies/a.json" "$odd/outside"
write || fail "l15: the record could not be written"
if out=$(lr check); then fail "l15: a part left open must refuse whatever is in its name, got: $out"; fi
rm -r "$odd"
printf 'ok: l15 an unusual folder or name is read all the same\n'

at=l16
ln -s "$other/hooks" "$tmp/back"
ln -s "$other/hooks/h.sh" "$tmp/middle"
mkdir "$other/.in_use"
printf 'exit 0\n' >"$other/.in_use/h.sh"
: >"$other/.orphaned_at"
# From the link's own folder up to the root, however deep it lies.
climb=$(cd "$other/hooks" && pwd -P | sed 's|/[^/]*|../|g')
for l in "$tmp/middle" "$tmp/back/h.sh" "${climb%/}$tmp/middle" ../.in_use/h.sh ../.orphaned_at; do
  ln -s "$l" "$other/hooks/l.sh"
  unclear "a plugin's link to $l" 'plugin other@m'
  rm "$other/hooks/l.sh"
done
ln -s . "$other/hooks/here"
ln -s here/../hooks/h.sh "$other/hooks/l.sh"
ln -s "$other/hooks/h.sh" "$other/hooks/whole.sh"
write || fail "l16: the record could not be written"
out=$(lr check) || fail "l16: links that stay inside a plugin are clear, got: $out"
printf 'ok: l16 a link counts only where every step stays inside\n'

at=l19
rm -r "$other/hooks/l.sh" "$other/hooks/here" "$other/hooks/whole.sh" "$other/.in_use" "$other/.orphaned_at"
outside() { find "$tmp" -path "$tmp/fleet" -prune -o -print | sort; }
project=$(cat "$wt/.claude/settings.json")
printf '%s' "$user_settings" | jq -c 'del(.enabledPlugins["other@m"])' >"$cfg/settings.json"
for key in 'a\n../../escaped\texact line\nz' 'a\nenabled\tother@m\tfalse\nz' 'a\tb'; do
  for f in "$wt/.claude/settings.json" "$tmp/managed/managed-settings.json"; do
    printf '{"enabledPlugins":{"%s":true}}\n' "$key" >"$f"
    was=$(outside)
    unclear "a plugin switch with a control character in ${f##*/}" 'settings hook scripts'
    lr check >/dev/null
    [ "$(outside)" = "$was" ] || fail "l19: a key of ${f##*/} became a file: $(outside | tail -n 3)"
    rm "$f"
  done
done
printf '%s\n' "$project" >"$wt/.claude/settings.json"
settings_back
printf 'ok: l19 a key of a settings file names no file that is written\n'

at=l20
nl='
'
# odd_name <part> <folder> <file>: a file of that folder, whose path has a line
# end in it, leaves the part open.
odd_name() {
  mkdir -p "$2"
  printf -- '---\nname: x\n---\n' >"$2/$3"
  unclear "a name with a line end for $1" "$1"
  rm "$2/$3"
}
odd_name 'project agents' "$wt/.claude/agents" "a${nl}b.md"
odd_name 'user skills and commands' "$cfg/commands" "a${nl}b.md"
odd_name 'managed settings' "$tmp/managed/managed-settings.d" "a${nl}b.json"
rm -r "$tmp/managed/managed-settings.d"
odd_name 'skill folders with a manifest' "$cfg/skills/a${nl}b/.claude-plugin" plugin.json
rm -r "$cfg/skills/a${nl}b"
odd_name 'plugin folders' "$cfg/plugins/synced/a${nl}b" x
rm -r "$cfg/plugins/synced/a${nl}b"
odd_name 'plugin other@m' "$other/hooks" "a${nl}b"
ln -s "none$nl./zz" "$other/hooks/l.sh"
unclear 'a link to a name with a line end' 'plugin other@m'
rm "$other/hooks/l.sh"
printf '{"mcpServers":{}}\n' >"$wt/{a${nl}b.json"
unclear 'a tool server file with a line end in its name' 'files the launch arguments name' --mcp-config "{a${nl}b.json"
rm "$wt/{a${nl}b.json"
EXTRA_ENV=(CLAUDE_CODE_PLUGIN_DIRS="$tmp/a${nl}b")
unclear 'a plugin folder with a line end in its name' 'plugin folders'
EXTRA_ENV=(CASE=1)
printf 'ok: l20 a name with a control character leaves its part open\n'

at=l21
ln -s nowhere "$root/scripts/zz.sh"
unclear 'a script that cannot be opened' 'planwright permission scripts'
rm "$root/scripts/zz.sh"
printf 'not json\n' >"$root/config/mission-control-settings.json"
unclear 'a profile that is no JSON' 'planwright permission scripts'
rm "$root/config/mission-control-settings.json"
mkdir "$tmp/no-sort"
printf '#!/bin/sh\ncase " $* " in *" -u "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v sort)" >"$tmp/no-sort/sort"
chmod +x "$tmp/no-sort/sort"
path=$PATH
PATH="$tmp/no-sort:$PATH"
if write 2>/dev/null; then
  open_parts | grep -qx 'settings hook scripts' || fail "l21: a list that cannot be sorted must leave its part open, got: $(open_parts)"
fi
PATH=$path
# closed <file or folder> <part> [<launch arg>...]: not to be read, it leaves
# the part open.
closed() {
  cl_f=$1 cl_part=$2
  shift 2
  chmod 000 "$cl_f"
  if hermetic_access_denied r "$cl_f"; then
    unclear "${cl_f##*/}, which cannot be read," "$cl_part" ${1+"$@"}
  else
    printf 'skip: l21 %s: the running user reads it anyway\n' "$cl_part"
  fi
  chmod 700 "$cl_f"
}
printf '{}\n' >"$root/.mcp.json"
closed "$root/.mcp.json" 'planwright tool servers'
rm "$root/.mcp.json"
closed "$quiet" 'plugin quiet@m'
mkdir "$tmp/shut"
closed "$tmp/shut" 'files the launch arguments name' --mcp-config "$tmp/shut/servers.json"
closed "$tmp/shut" 'folder a launch argument names 1' --plugin-dir "$tmp/shut/plugin"
printf 'ok: l21 what cannot be listed or read leaves its part open\n'

at=l22
mkdir -p "$tmp/more/.claude"
printf '{"permissions":{"allow":["Bash"]}}\n' >"$tmp/more/.claude/settings.json"
write --add-dir "$tmp/more" || fail "l22: the record could not be written"
mv "$tmp/more/.claude/settings.json" "$tmp/more/.claude/settings.local.json"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'settings of an added folder 1: permissions' ]; } || fail "l22: the same settings in the other file must be named, got: $out"
rm -r "$tmp/more"
printf -- '---x\nname: mine\nallowed-tools: Bash\n---\n' >"$cfg/skills/mine/SKILL.md"
counts 'user skills and commands' "$cfg/skills/mine/SKILL.md" "$(printf -- '---\nname: mine\nallowed-tools: Bash\n---')"
printf 'ok: l22 a file counts with its place and its first line\n'

at=l25
user_file=$(cat "$home/.claude.json")
rm "$home/.claude.json"
write || fail "l25: the record could not be written"
printf '{"numStartups":1,"mcpServers":{},"projects":{"%s":{"mcpServers":{}}}}\n' "$wt" >"$home/.claude.json"
out=$(lr check) || fail "l25: a user file that sets nothing must equal none, got: $out"
printf '%s\n' "$user_file" >"$home/.claude.json"
printf 'ok: l25 a user file that sets nothing is the same as none\n'

at=l16
ln -s "$other" "$other/hooks/top"
write || fail "l16: the record could not be written"
out=$(lr check) || fail "l16: a link to a plugin's own root is clear, got: $out"
rm "$other/hooks/top"

at=l16
mkdir "$other/.GIT"
printf 'exit 0\n' >"$other/.GIT/h.sh"
ln -s ../.GIT/h.sh "$other/hooks/l.sh"
unclear "a plugin's link into a folder that reads as .git" 'plugin other@m'
rm -r "$other/hooks/l.sh" "$other/.GIT"
