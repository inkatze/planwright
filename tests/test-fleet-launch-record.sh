#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: what a stream-json launch was
# started with, recorded so a later restart can prove it comes back the same.
#
#   l1  an unchanged setup compares equal, from the same record
#   l2  each deciding part that changed is named, and only that part
#   l3  a change that decides nothing a session may do is no difference: the
#       same planwright or plugin at another path and Claude Code's own marks
#       at a plugin's root included
#   l4  the record holds neither the configuration folder's path nor the
#       model's address in clear, and the check prints no digest; the key is
#       owner-only and random per fleet home
#   l5  the launch arguments come back byte for byte
#   l6  a record that cannot be written fails, leaving no part of one
#   l7  a missing, cut or unknown record is no record; a lost key is no match
#
# Hermetic: every settings folder, plugin and repository is case-local.
# Runs standalone under /bin/bash (bash 3.2).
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

[ -r "$LR" ] || fail "scripts/fleet-launch-record.sh missing"
command -v jq >/dev/null 2>&1 || fail "jq is required"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/launch-record.XXXXXX") || fail "no scratch directory"
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot canonicalize the scratch directory"
trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

home="$tmp/user"
cfg="$home/.claude"
wt="$tmp/wt"
root="$tmp/plugin-root"
state="$tmp/fleet/streamjson/w1"
mkdir -p "$cfg/plugins/cache/m/other/1/hooks" "$cfg/plugins/cache/m/other/1/skills/s" \
  "$cfg/plugins/cache/m/quiet/1/skills/q" "$cfg/skills/mine" "$cfg/scripts" "$wt/.claude" \
  "$root/scripts" "$root/hooks" "$root/config" "$state"
git -c init.defaultBranch=main init -q "$wt" || fail "cannot create the repository"

# shellcheck disable=SC2016 # expanded by the hook that runs it
printf '{"permissions":{"allow":["Bash(ls:*)"],"defaultMode":"default"},"theme":"dark","hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"$HOME/.claude/scripts/gate.sh"}]}]},"enabledPlugins":{"other@m":true,"quiet@m":true,"off@m":false}}\n' >"$cfg/settings.json"
printf '#!/bin/sh\nexit 0\n' >"$cfg/scripts/gate.sh"
printf '{"permissions":{"deny":["Read(x)"]}}\n' >"$wt/.claude/settings.json"
printf '{"mcpServers":{"a":{"command":"a"}},"numStartups":3,"projects":{"%s":{"mcpServers":{},"lastCost":1}}}\n' "$wt" >"$home/.claude.json"
printf '{"mcpServers":{"p":{"command":"p"}}}\n' >"$wt/.mcp.json"
other="$cfg/plugins/cache/m/other/1"
quiet="$cfg/plugins/cache/m/quiet/1"
# shellcheck disable=SC2016 # expanded by the hook that runs it
printf '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"${CLAUDE_PLUGIN_ROOT}/hooks/h.sh"}]}]}}\n' >"$other/hooks/hooks.json"
printf '#!/bin/sh\nexit 0\n' >"$other/hooks/h.sh"
printf -- '---\nname: s\nallowed-tools: Read\n---\nbody\n' >"$other/skills/s/SKILL.md"
printf -- '---\nname: q\nallowed-tools: Read\n---\nbody\n' >"$quiet/skills/q/SKILL.md"
printf -- '---\nname: mine\nallowed-tools: Read\n---\nbody\n' >"$cfg/skills/mine/SKILL.md"
printf '{"version":2,"plugins":{"other@m":[{"scope":"user","installPath":"%s"}],"quiet@m":[{"scope":"user","installPath":"%s"}]}}\n' \
  "$other" "$quiet" >"$cfg/plugins/installed_plugins.json"
# shellcheck disable=SC2016 # expanded by the hook that runs it
printf '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"\\"${CLAUDE_PLUGIN_ROOT}\\"/scripts/judge.sh"}]}]}}\n' >"$root/hooks/hooks.json"
# shellcheck disable=SC2016 # expanded by the fixture script, were it run
printf '#!/bin/sh\n. "$d/judge-lib.sh"\n' >"$root/scripts/judge.sh"
printf 'x=1\n' >"$root/scripts/judge-lib.sh"
printf 'y=1\n' >"$root/scripts/unrelated.sh"
printf '{"permissions":{"defaultMode":"default"}}\n' >"$root/config/worker-settings.json"
printf 'policy=own-branch\n' >"$tmp/policy"

# lr <verb> [<args>...]: the script over this fixture. EXTRA_ENV, an array,
# is laid over the pinned environment.
EXTRA_ENV=(CASE=1)
sandbox=off
settings="$root/config/worker-settings.json"
lr() {
  lr_verb=$1
  shift
  env -i PATH="$PATH" HOME="$home" TMPDIR="$tmp" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" \
    PLANWRIGHT_MANAGED_SETTINGS_DIR="$tmp/managed" "${EXTRA_ENV[@]}" \
    /bin/sh "$LR" "$lr_verb" "$state" --cwd "$wt" --settings "$settings" --policy "$tmp/policy" \
    --root "$root" --sandbox "$sandbox" "$@"
}

# stored <verb> [<name>]: read the record back.
stored() {
  sd_verb=$1
  shift
  env -i PATH="$PATH" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" /bin/sh "$LR" "$sd_verb" "$state" "$@"
}

write() {
  lr write --owner mission-control:demo --model opus --effort high --planwright 9.9.9 -- "$@"
}

write --model opus --effort high || fail "l1: the record could not be written"
out=$(lr check 2>&1) || fail "l1: an unchanged setup must compare equal, got: $out"
[ -z "$out" ] || fail "l1: an equal check must print nothing: $out"
printf 'ok: l1 an unchanged setup compares equal to its record\n'

# differs <what-the-name-holds> <file> <new-content>: with the file changed the
# check must exit 1 and name one part holding the words; put back, be equal.
differs() {
  df_file=$2
  had=0
  if [ -e "$df_file" ]; then
    had=1
    cp -p "$df_file" "$tmp/aside"
  else
    mkdir -p "$(dirname "$df_file")"
  fi
  printf '%s\n' "$3" >"$df_file"
  df_out=$(lr check)
  df_rc=$?
  [ "$df_rc" = 1 ] || fail "l2: a change to $1 must be a difference (exit 1), got $df_rc: $df_out"
  [ "$(printf '%s\n' "$df_out" | grep -c .)" = 1 ] || fail "l2: a change to $1 must name one part, got: $df_out"
  case $df_out in
    *"$1"*) ;;
    *) fail "l2: the difference must name '$1', got: $df_out" ;;
  esac
  case $df_out in
    *[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) fail "l4: the check printed a digest: $df_out" ;;
  esac
  if [ "$had" = 1 ]; then mv "$tmp/aside" "$df_file"; else rm -f "$df_file"; fi
}

user_settings=$(cat "$cfg/settings.json")
user_with() {
  printf '%s' "$user_settings" | jq -c "$1"
}
differs 'user settings: permissions' "$cfg/settings.json" "$(user_with '.permissions.allow += ["Bash(rm:*)"]')"
differs 'user settings: permissions' "$cfg/settings.json" "$(user_with '.permissions.defaultMode = "acceptEdits"')"
differs 'user settings: hooks' "$cfg/settings.json" "$(user_with '.hooks.Stop = []')"
differs 'user settings: plugins' "$cfg/settings.json" "$(user_with '.enabledPlugins["new@m"] = true')"
differs 'user settings: sandbox' "$cfg/settings.json" "$(user_with '.sandbox = {"enabled":true}')"
differs 'user settings: other' "$cfg/settings.json" "$(user_with '.enableAllProjectMcpServers = true')"
differs 'project settings: permissions' "$wt/.claude/settings.json" '{"permissions":{"deny":[]}}'
differs 'local settings: permissions' "$wt/.claude/settings.local.json" '{"permissions":{"allow":["Bash"]}}'
differs 'managed settings' "$tmp/managed/managed-settings.json" '{"permissions":{}}'
differs 'project tool servers' "$wt/.mcp.json" '{"mcpServers":{}}'
differs 'user tool servers' "$home/.claude.json" '{"mcpServers":{"b":{"command":"b"}}}'
differs 'settings hook scripts' "$cfg/scripts/gate.sh" 'exit 1'
differs 'plugin other@m' "$other/hooks/h.sh" 'exit 1'
differs 'plugin other@m' "$other/hooks/hooks.json" '{}'
differs 'plugin other@m' "$other/.mcp.json" '{"mcpServers":{"z":{}}}'
differs 'plugin quiet@m' "$quiet/skills/q/SKILL.md" "$(printf -- '---\nname: q\nallowed-tools: Bash\n---\nbody')"
differs 'user skills' "$cfg/skills/mine/SKILL.md" "$(printf -- '---\nname: mine\nallowed-tools: Bash\n---\nbody')"
differs 'planwright permission scripts' "$root/scripts/judge.sh" 'exit 0'
differs 'planwright permission scripts' "$root/scripts/judge-lib.sh" 'x=2'
differs 'planwright hook registry' "$root/hooks/hooks.json" "$(jq -c '.hooks.Stop = []' "$root/hooks/hooks.json")"
differs 'profile' "$root/config/worker-settings.json" '{"permissions":{"defaultMode":"auto"}}'
differs 'permission policy' "$tmp/policy" 'policy=own-branch scratch'

sandbox=on
out=$(lr check)
[ $? = 1 ] && [ "$out" = 'sandbox' ] || fail "l2: a sandbox switched on must be named, got: $out"
sandbox=off
EXTRA_ENV=(ANTHROPIC_BASE_URL=https://user:hunter2@gateway.invalid)
out=$(lr check)
[ $? = 1 ] && [ "$out" = 'model address or provider' ] || fail "l2: another model address must be named, got: $out"
EXTRA_ENV=(ANTHROPIC_DEFAULT_OPUS_MODEL=claude-other)
out=$(lr check)
[ $? = 1 ] && [ "$out" = 'model environment' ] || fail "l2: another model behind an alias must be named, got: $out"
cp -R "$cfg" "$tmp/other-cfg"
cp "$home/.claude.json" "$tmp/other-cfg/.claude.json"
EXTRA_ENV=(CLAUDE_CONFIG_DIR="$tmp/other-cfg")
out=$(lr check)
rc=$?
case $rc:$out in
  1:*'Claude configuration folder'*) ;;
  *) fail "l2: another configuration folder must be named, got $rc: $out" ;;
esac
EXTRA_ENV=(CASE=1)
out=$(lr check) || fail "l2: with everything put back the check must be equal, got: $out"
printf 'ok: l2 each deciding part that changed is named, and only that part\n'

# same <what> <file> <new-content>: a change that must not count.
same() {
  cp -p "$2" "$tmp/aside"
  printf '%s\n' "$3" >"$2"
  sm_out=$(lr check) || fail "l3: $1 must be no difference, got: $sm_out"
  mv "$tmp/aside" "$2"
}
same 'a theme' "$cfg/settings.json" "$(user_with '.theme = "light"')"
same 'the order of the keys' "$cfg/settings.json" "$(user_with 'to_entries | reverse | from_entries')"
same 'a counter in the user file' "$home/.claude.json" "$(jq -c '.numStartups = 9 | .projects[].lastCost = 2' "$home/.claude.json")"
same 'the text of a skill of a plugin without hooks' "$quiet/skills/q/SKILL.md" "$(printf -- '---\nname: q\nallowed-tools: Read\n---\nother body')"
same 'a planwright script that judges nothing' "$root/scripts/unrelated.sh" 'y=2'
mkdir "$other/.in_use"
: >"$other/.in_use/4242"
: >"$other/.orphaned_at"
out=$(lr check) || fail "l3: Claude Code's marks at a plugin's root must be no difference, got: $out"
rm -r "$other/.in_use" "$other/.orphaned_at"
mkdir "$other/hooks/.in_use"
: >"$other/hooks/.in_use/4242"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'plugin other@m' ]; } || fail "l2: a file of that name deeper in a plugin must be named, got: $out"
rm -r "$other/hooks/.in_use"
cp -R "$root" "$tmp/plugin-root-2"
cp -R "$cfg/plugins/cache" "$cfg/plugins/cache-2"
cp -p "$cfg/plugins/installed_plugins.json" "$tmp/aside"
sed 's|/plugins/cache/|/plugins/cache-2/|g' "$tmp/aside" >"$cfg/plugins/installed_plugins.json"
first_root=$root
root="$tmp/plugin-root-2" settings="$tmp/plugin-root-2/config/worker-settings.json"
out=$(lr check) || fail "l3: the same planwright and plugins at another path must be no difference, got: $out"
printf 'x=2\n' >"$root/scripts/judge-lib.sh"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'planwright permission scripts' ]; } || fail "l2: a changed script at another path must be named, got: $out"
root=$first_root settings="$first_root/config/worker-settings.json"
mv "$tmp/aside" "$cfg/plugins/installed_plugins.json"
rm -r "$cfg/plugins/cache-2"
printf 'ok: l3 a change that decides nothing a session may do is no difference\n'

EXTRA_ENV=(ANTHROPIC_BASE_URL=https://user:hunter2@gateway.invalid CLAUDE_CONFIG_DIR="$tmp/other-cfg")
write || fail "l4: the record could not be written"
for secret in hunter2 gateway.invalid other-cfg "$cfg"; do
  ! grep -qF -- "$secret" "$state/launch-record" || fail "l4: the record holds '$secret' in clear"
done
key="$tmp/fleet/launch-record.key"
[ -f "$key" ] || fail "l4: no key was made"
[ "$(find "$key" -perm 600 -print)" = "$key" ] || fail "l4: the key must be owner-only"
[ "$(find "$state/launch-record" -perm 600 -print)" = "$state/launch-record" ] || fail "l4: the record must be owner-only"
plain=$(printf '%s' "$tmp/other-cfg" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-64)
! grep -qF "$plain" "$state/launch-record" || fail "l4: the folder's digest is not keyed"
folder=$(grep '^part.Claude configuration folder' "$state/launch-record")
mv "$key" "$tmp/key-aside"
write || fail "l4: a second key could not be made"
[ "$folder" != "$(grep '^part.Claude configuration folder' "$state/launch-record")" ] || fail "l4: the digest does not depend on the key"
EXTRA_ENV=(CASE=1)
printf 'ok: l4 no digested path or address in clear, keyed digests, an owner-only key\n'

nl='
'
write --append-system-prompt "two${nl}lines and a \\ and a	tab" '' "ends with a newline$nl" || fail "l5: the record could not be written"
stored args >"$tmp/args" || fail "l5: the arguments could not be read back"
set --
while IFS= read -r enc; do
  a=$(printf '%b' "$enc" && printf x)
  set -- "$@" "${a%x}"
done <"$tmp/args"
{ [ $# = 4 ] && [ "$1" = --append-system-prompt ] && [ "$2" = "two${nl}lines and a \\ and a	tab" ] \
  && [ -z "$3" ] && [ "$4" = "ends with a newline$nl" ]; } || fail "l5: the arguments did not come back as given ($#)"
for f in 'owner:mission-control:demo' 'model:opus' 'effort:high' 'planwright:9.9.9' 'sandbox:off'; do
  [ "$(stored field "${f%%:*}")" = "${f#*:}" ] || fail "l5: field ${f%%:*} did not come back as ${f#*:}"
done
printf 'ok: l5 the launch arguments and fields come back as given\n'

rm -f "$state/launch-record"
mkdir "$state/launch-record"
if write 2>/dev/null; then fail "l6: a record that cannot be written must fail"; fi
rmdir "$state/launch-record" || fail "l6: the refused write left something behind"
chmod 500 "$state"
if hermetic_access_denied w "$state"; then
  if write 2>/dev/null; then fail "l6: an unwritable state directory must fail the write"; fi
else
  printf 'skip: l6 an unwritable state directory: the running user writes to it anyway\n'
fi
chmod 700 "$state"
[ -z "$(find "$state" -mindepth 1 -print)" ] || fail "l6: a failed write left a file behind"
printf 'ok: l6 a record that cannot be written fails and leaves nothing\n'

lr check >/dev/null 2>&1
[ $? = 2 ] || fail "l7: no record must be exit 2"
write || fail "l7: the record could not be written"
cp "$state/launch-record" "$tmp/whole"
sed '$d' "$tmp/whole" >"$state/launch-record"
lr check >/dev/null 2>&1
[ $? = 2 ] || fail "l7: a record cut short must be exit 2"
sed '1s/1$/99/' "$tmp/whole" >"$state/launch-record"
lr check >/dev/null 2>&1
[ $? = 2 ] || fail "l7: a record of an unknown format must be exit 2"
cp "$tmp/whole" "$state/launch-record"
mv "$key" "$tmp/key-aside2"
lr check >/dev/null 2>&1
[ $? = 2 ] || fail "l7: a record whose key is gone must be exit 2"
[ ! -e "$key" ] || fail "l7: a check must not make a key"
printf 'ok: l7 a missing, cut or unknown record, or a lost key, is never a match\n'
