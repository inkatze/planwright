#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: what of a file, a folder or a name
# is recorded, and what leaves its part open.
#
#   l19 a key of a settings file names no file that is written
#   l20 a name with a control character leaves its part open
#   l21 what cannot be listed or read leaves its part open
#   l22 a file counts with its place and with the lines around its frontmatter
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

at=l19
mkdir -p "$tmp/managed"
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
write 2>/dev/null || fail "l21: the record could not be written"
open_parts | grep -qx 'settings hook scripts' || fail "l21: a list that cannot be sorted must leave its part open, got: $(open_parts)"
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
printf -- '---\nname: mine\nallowed-tools: Bash\n' >"$cfg/skills/mine/SKILL.md"
counts 'user skills and commands' "$cfg/skills/mine/SKILL.md" "$(printf -- '---\nname: mine\nallowed-tools: Bash\n---')"
printf 'ok: l22 a file counts with its place and the lines around its frontmatter\n'

at=l25
user_file=$(cat "$home/.claude.json")
rm "$home/.claude.json"
write || fail "l25: the record could not be written"
printf '{"numStartups":1,"mcpServers":{},"projects":{"%s":{"mcpServers":{}}}}\n' "$wt" >"$home/.claude.json"
out=$(lr check) || fail "l25: a user file that sets nothing must equal none, got: $out"
: >"$home/.claude.json"
out=$(lr check) || fail "l25: an empty user file must equal none, got: $out"
printf '%s\n' "$user_file" >"$home/.claude.json"
printf 'ok: l25 a user file that sets nothing is the same as none\n'
