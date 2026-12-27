#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: what the shells and
# interpreters of the hooks take from the environment.
#
#   l10 each variable they read is compared by its whole value, an exported
#       function where /bin/sh hands one on
#   l11 the files the variables name are compared, or leave the part open
#   l12 the interpreter a hook names is the one the launch folder finds, and
#       counts by content outside the folders of the system
#   l23 an interpreter behind a link counts by where the link leads
#   l24 what is no whole path is taken from the launch folder, whoever asks
#   l26 a plain word is a program only where one of that name lies on PATH
#   l27 only a guard in planwright's own scripts folder is taken for one
#   l28 a settings file that sets one of those variables leaves the part open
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

at=l10
# variable <name=value>: set after the record was written, it is named.
variable() {
  EXTRA_ENV=(CASE=1)
  write || fail "l10: the record could not be written"
  EXTRA_ENV=("$1")
  out=$(lr check)
  { [ $? = 1 ] && [ "$out" = 'permission environment' ]; } || fail "l10: ${1%%=*} must be named, got: $out"
  EXTRA_ENV=(CASE=1)
}
for v in PYTHONPATH="$tmp/x" PYTHONHOME="$tmp/x" PERL5OPT=-w PERL5LIB="$tmp/x" RUBYOPT=-w RUBYLIB="$tmp/x" GEM_PATH="$tmp/x" \
  NODE_PATH="$tmp/x" ZDOTDIR="$tmp/x" ENV="$tmp/x" BASHOPTS=extglob LD_LIBRARY_PATH="$tmp/x"; do
  variable "$v"
done
nl='
'
EXTRA_ENV=("CLAUDE_CODE_RESTRICTED=1${nl}CLAUDE_CODE_SAFE_MODE=1")
write || fail "l10: the record could not be written"
EXTRA_ENV=(CLAUDE_CODE_RESTRICTED=1 CLAUDE_CODE_SAFE_MODE=1)
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'permission environment' ]; } || fail "l10: one value of two lines is not two variables, got: $out"
fn='BASH_FUNC_made_up%%=() {  :; }'
if env -i PATH="$PATH" "$fn" /bin/sh -c env | grep -q '^BASH_FUNC_made_up'; then
  variable "$fn"
  EXTRA_ENV=("$fn")
  write || fail "l10: the record could not be written"
  EXTRA_ENV=('BASH_FUNC_made_up%%=() {  false; }')
  out=$(lr check)
  { [ $? = 1 ] && [ "$out" = 'permission environment' ]; } || fail "l10: another body of an exported function must be named, got: $out"
else
  EXTRA_ENV=(CASE=1)
  write || fail "l10: the record could not be written"
  EXTRA_ENV=("$fn")
  out=$(lr check) || fail "l10: a function /bin/sh does not hand on reaches no session, got: $out"
fi
EXTRA_ENV=(CASE=1)
printf 'ok: l10 what a shell or an interpreter reads from the environment is compared\n'

at=l11
P='$CLAUDE_PROJECT_DIR'
G='$HOME/.claude/scripts/gate.sh'
printf 'x=1\n' >"$tmp/env-file"
EXTRA_ENV=(BASH_ENV="$tmp/env-file")
counts 'settings hook scripts' "$tmp/env-file" 'x=2'
for v in BASH_ENV=env-file "BASH_ENV=$tmp/\$HOME" CLAUDE_ENV_FILE=env-file CLAUDE_CODE_SHELL=bash \
  "NODE_OPTIONS=--require $tmp/x.js" NODE_OPTIONS=--import=./x.mjs 'NODE_OPTIONS=-r x' NODE_OPTIONS=--experimental-default-config-file; do
  EXTRA_ENV=("$v")
  unclear "${v%%=*} as ${v#*=}" 'settings hook scripts'
done
EXTRA_ENV=('NODE_OPTIONS=--no-warnings --max-old-space-size=4096')
write || fail "l11: the record could not be written"
out=$(lr check) || fail "l11: options that name no file are clear, got: $out"
EXTRA_ENV=(CASE=1)
printf 'ok: l11 a file a variable names counts, or leaves the part open\n'

at=l12
printf 'exit 0\n' >"$wt/h.py"
mkdir -p "$tmp/opt/bin" "$wt/bin"
printf '#!/bin/sh\n' >"$tmp/opt/bin/python3"
printf '#!/bin/sh\n' >"$cfg/scripts/x-guard.sh"
chmod +x "$tmp/opt/bin/python3"
cp "$tmp/opt/bin/python3" "$wt/bin/python3"
hook "$(jq -cn --arg p "/usr/bin/../..$tmp/opt/bin/python3 $P/h.py" '{command:$p}')"
counts 'settings hook scripts' "$tmp/opt/bin/python3" 'another'
path=$PATH
hook "$(jq -cn --arg p "python3 $P/h.py" '{command:$p}')"
PATH="bin:$path"
# Some shells find it there by its whole path and some by a shorter one, which
# leaves the part open: a change is named either way.
write || fail "l12: the record could not be written"
printf 'another\n' >"$wt/bin/python3"
out=$(lr check)
{ [ $? = 1 ] && [ "$out" = 'settings hook scripts' ]; } || fail "l12: an interpreter found by a path from the launch folder must be named, got: $out"
PATH=$path
if [ -x /bin/sh ] && [ -x /usr/bin/sh ]; then
  hook "$(jq -cn --arg p "sh $P/h.py" '{command:$p}')"
  PATH="/bin:$path"
  write || fail "l12: the record could not be written"
  PATH="/usr/bin:$path"
  out=$(lr check)
  { [ $? = 1 ] && [ "$out" = 'settings hook scripts' ]; } || fail "l12: another interpreter of the system must be named, got: $out"
  PATH=$path
fi
for c in "{ echo $P/h.py; } | $G" "{ true; echo $P/h.py; } | $G" "\$HOME/.claude/scripts/x-guard.sh sh" "python3.99 $P/h.py"; do
  hook "$(jq -cn --arg c "$c" '{command:$c}')"
  unclear "the hook command $c" 'settings hook scripts'
done
printf 'ok: l12 the interpreter of a hook is the one the launch folder finds\n'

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
EXTRA_ENV=(CASE=1)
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
for v in CLAUDE_ENV_FILE CLAUDE_CODE_SHELL BASH_ENV CLAUDE_CODE_SHELL_PREFIX CLAUDE_CODE_PROCESS_WRAPPER NODE_OPTIONS; do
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

at=l11
EXTRA_ENV=('BASH_ENV=/x\y')
unclear 'BASH_ENV with a backslash' 'settings hook scripts'
EXTRA_ENV=(CASE=1)
