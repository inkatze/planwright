#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: the hook commands of
# the settings files.
#
#   l17 every shape hooks are written in: a change to a file one names is named
#   l18 a command of any other shape leaves the part open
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

at=l17
mkdir -p "$tmp/with blank"
cp "$root/scripts/unrelated.sh" "$root/scripts/made-up-guard.sh"
printf 'exit 0\n' >"$tmp/with blank/h.sh"
printf 'exit 0\n' >"$wt/h.py"
printf 'exit 0\n' >"$wt/plain.py"
hook "$(jq -cn --arg f "$tmp/with blank/h.sh" '{command:"sh", args:[$f, "--strict"]}')"
counts 'settings hook scripts' "$tmp/with blank/h.sh" 'exit 1'
hook "$(jq -cn --arg f "$tmp/with blank/h.sh" '{command:("sh \"" + $f + "\" --strict")}')"
counts 'settings hook scripts' "$tmp/with blank/h.sh" 'exit 1'
hook "$(jq -cn '{command:"\"$CLAUDE_PLUGIN_ROOT\"/scripts/made-up-guard.sh worker bash || { echo \u0027it; did $not > run\u0027 >&2; exit 2; }"}')"
counts 'settings hook scripts' "$root/scripts/made-up-guard.sh" 'exit 1'
hook '{"command":"${CLAUDE_PROJECT_DIR}/h.py; true || sh $CLAUDE_PROJECT_DIR/plain.py | $HOME/.claude/scripts/gate.sh"}'
counts 'settings hook scripts' "$wt/h.py" 'exit 1'
counts 'settings hook scripts' "$wt/plain.py" 'exit 1'
hook "$(jq -cn --arg w "$wt" '{command:("\"$CLAUDE_PLUGIN_ROOT\"/scripts/made-up-guard.sh \u0027" + $w + "\u0027 --more")}')"
counts 'settings hook scripts' "$root/scripts/made-up-guard.sh" 'exit 1'
hook '{"command":"true && echo done >&2"}'
write || fail "$at: the record could not be written"
out=$(lr check) || fail "$at: a hook of words the shell knows itself is clear, got: $out"
mkdir -p "$tmp/opt/bin" "$wt/rules"
printf 'no script\n' >"$tmp/opt/bin/tool"
printf '#!/bin/sh\n' >"$tmp/opt/bin/python3"
chmod +x "$tmp/opt/bin/python3"
hook "$(jq -cn --arg p "$tmp/opt/bin/python3" '{command:($p + " $CLAUDE_PROJECT_DIR/h.py")}')"
counts 'settings hook scripts' "$wt/h.py" 'exit 1'
counts 'settings hook scripts' "$tmp/opt/bin/python3" 'another'
path=$PATH
PATH="$tmp/opt/bin:$PATH"
hook '{"command":"python3 $CLAUDE_PROJECT_DIR/h.py"}'
counts 'settings hook scripts' "$tmp/opt/bin/python3" 'another'
PATH=$path
hook '{"command":"$HOME/.claude/scripts/gate.sh --config=$CLAUDE_PROJECT_DIR/h.py"}'
counts 'settings hook scripts' "$wt/h.py" 'exit 1'
settings_back
first_wt=$wt
wt="$tmp/a & b|c"
mkdir -p "$wt/.claude"
git -c init.defaultBranch=main init -q "$wt" || fail "$at: setup: cannot create the second repository"
printf 'exit 0\n' >"$wt/gate.sh"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\\"$CLAUDE_PROJECT_DIR\\"/gate.sh"}]}]}}\n' >"$wt/.claude/settings.json"
counts 'settings hook scripts' "$wt/gate.sh" 'exit 1'
wt=$first_wt
mkdir -p "$first_wt/sub"
wt="$first_wt/sub"
hook "$(jq -cn --arg w "$first_wt" '{command:("\"$CLAUDE_PLUGIN_ROOT\"/scripts/made-up-guard.sh \u0027" + $w + "\u0027")}')"
counts 'settings hook scripts' "$root/scripts/made-up-guard.sh" 'exit 1'
wt=$first_wt
settings_back
printf 'ok: l17 a file a hook names counts\n'

at=l18
P='$CLAUDE_PROJECT_DIR'
G='$HOME/.claude/scripts/gate.sh'
for c in '$SOME_DIR/h.py' 'sh "$(dirname x)/h.py"' "cd sub && $P/h.py" "sh -c \"$P/h.py x\"" 'eval "$X"' \
  "MODE=1 sh $P/h.py" "$P/h\\.py" "/usr/bin/env python3 $P/h.py" 'jq .' "$P/h.py >out" "$G /" "$G \$1" \
  "if true; then $P/h.py; fi" "$P/h.py & $P/plain.py" 'sh' "\"$P/h.py" './h.py' 'sh h.py' "sh $P/h" \
  "$tmp/opt/bin/python3 -m h" "$tmp/opt/bin/tool run h" "$G rules" "$G .." "$G h.py" "$G --config=h.py" "$G a/b" \
  "$G $P/none" "$G \"$P/h.py --strict\"" "$G $P/h.py,x" "$G sh" "echo $P/h.py | $G" \
  '"$CLAUDE_PLUGIN_ROOT"/scripts/unrelated.sh 10 sh h.py'; do
  hook "$(jq -cn --arg c "$c" '{command:$c}')"
  unclear "the hook command $c" 'settings hook scripts'
done
settings_back
printf 'ok: l18 a hook command of another shape leaves the part open\n'
