#!/bin/bash
# A user, a repository, two plugins and a planwright, and `lr` over them, for
# the tests of scripts/fleet-launch-record.sh. Sourced with $LR and fail() set.
unset CDPATH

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
printf '#!/bin/sh\ny=1\n' >"$root/scripts/unrelated.sh"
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

# The case a helper below speaks for; the sourcing suite sets it.
at=l2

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
  [ "$df_rc" = 1 ] || fail "$at: a change to $1 must be a difference (exit 1), got $df_rc: $df_out"
  [ "$(printf '%s\n' "$df_out" | grep -c .)" = 1 ] || fail "$at: a change to $1 must name one part, got: $df_out"
  case $df_out in
    *"$1"*) ;;
    *) fail "$at: the difference must name '$1', got: $df_out" ;;
  esac
  case $df_out in
    *[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) fail "$at: the check printed a digest: $df_out" ;;
  esac
  if [ "$had" = 1 ]; then mv "$tmp/aside" "$df_file"; else rm -f "$df_file"; fi
}

user_settings=$(cat "$cfg/settings.json")
user_with() {
  printf '%s' "$user_settings" | jq -c "$1"
}

# open_parts: the parts the record just written could not tell.
open_parts() { awk -F '\t' '$1 == "part" && $3 == "unread" { print $2 }' "$state/launch-record"; }
# counts <part> <file> <new-content> [<launch arg>...]: recorded first, nothing
# open, then as `differs`.
counts() {
  ct_part=$1 ct_file=$2 ct_new=$3
  shift 3
  write ${1+"$@"} || fail "$at: the record could not be written for $ct_part"
  [ -z "$(open_parts)" ] || fail "$at: setup: $ct_part: open already: $(open_parts)"
  differs "$ct_part" "$ct_file" "$ct_new"
}
# unclear <what> <part> [<launch arg>...]: the record leaves that part open, and
# only that.
unclear() {
  uc_what=$1 uc_part=$2
  shift 2
  write ${1+"$@"} || fail "$at: the record could not be written with $uc_what"
  [ "$(open_parts)" = "$uc_part" ] || fail "$at: $uc_what must leave '$uc_part' open, got: $(open_parts)"
}
hook() { # <json of the handler>: the user's settings with it as a second hook
  printf '%s' "$user_settings" | jq -c --argjson h "$1" '.hooks.PreToolUse += [{hooks:[$h + {type:"command"}]}]' >"$cfg/settings.json"
}
settings_back() { printf '%s\n' "$user_settings" >"$cfg/settings.json"; }
