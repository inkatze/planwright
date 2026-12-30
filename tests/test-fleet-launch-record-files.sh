#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: the files behind a part.
#
#   l13 a file counts with whether it can be run
#   l14 a file is taken for what Claude Code reads in it: one JSON object, the
#       keys and the frontmatter however they are written
#   l15 a folder or a name with an unusual form is read all the same
#   l16 a link counts only where every step of it stays in its plugin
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
odd="$cfg/skills/a b"
mkdir -p "$odd/.claude-plugin"
printf '{"name":"odd"}\n' >"$odd/.claude-plugin/plugin.json"
ln -s "$tmp/policies/a.json" "$odd/outside"
unclear 'a link out of a skill folder with a manifest' 'skill folder with a manifest: a b'
if out=$(lr check); then fail "l15: a part left open must refuse, got: $out"; fi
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
ln -s "$other" "$other/hooks/top"
write || fail "l16: the record could not be written"
out=$(lr check) || fail "l16: a link to a plugin's own root is clear, got: $out"
rm "$other/hooks/top"

mkdir "$other/.GIT"
printf 'exit 0\n' >"$other/.GIT/h.sh"
rm "$other/hooks/l.sh"
ln -s ../.GIT/h.sh "$other/hooks/l.sh"
unclear "a plugin's link into a folder that reads as .git" 'plugin other@m'
rm -r "$other/hooks/l.sh" "$other/.GIT"
printf 'ok: l16 a link counts only where every step stays inside\n'
