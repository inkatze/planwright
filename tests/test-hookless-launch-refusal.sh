#!/bin/bash
# REQ-B1.8 (core-rewrite D-20), the launch half: every worker launch refuses
# bare mode explicitly, with a message, and launches nothing.
#
# Bare mode is requested two ways at the CLI: `--bare` as any whole argument
# (a `--` does not end the scan), or a truthy CLAUDE_CODE_SIMPLE in the
# environment (1, true, yes or on, any case, every byte that is not a letter
# or a digit ignored). `--safe-mode` and a truthy CLAUDE_CODE_SAFE_MODE drop
# every plugin hook the same way and are refused alongside, as is a
# `--settings` document that sets `disableAllHooks` or either variable; the
# project's and the user's settings files only draw a warning. Every launch
# path execs the session through
# scripts/fleet-dispatch-env.sh, so the refusal lives there; the launchers
# that register a dispatch before the exec also ask it first, so a refused
# launch registers nothing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-hookless-launch-refusal.sh
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# The fixture sets the shell options, the scratch directory `tmp` with its
# teardown trap, `fail`, and the hermetic stream-json supervisor runner.
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1
FDE="$here/../scripts/fleet-dispatch-env.sh"
[ -x "$FDE" ] || fail "scripts/fleet-dispatch-env.sh missing or not executable"

session="$tmp/session.sh"
cat >"$session" <<'EOF'
#!/bin/sh
printf 'ran\n'
EOF
chmod +x "$session"

# run_wrapper <mode> <env-assignment|-> <args...>: run the wrapper with one
# extra environment assignment, sets RC and OUT (stdout and stderr together).
run_wrapper() {
  rw_mode=$1
  rw_env=$2
  shift 2
  RC=0
  set -- ${rw_mode:+"$rw_mode"} "$@"
  if [ "$rw_env" = - ]; then
    OUT=$(env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE "$FDE" "$@" 2>&1) || RC=$?
  else
    OUT=$(env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE "$rw_env" "$FDE" "$@" 2>&1) || RC=$?
  fi
}

expect_refused() {
  er_label=$1
  shift
  for er_mode in '' --check; do
    run_wrapper "$er_mode" "$@"
    [ "$RC" -eq 2 ] || fail "$er_label (${er_mode:-exec}): expected exit 2, got $RC ($OUT)"
    case $OUT in
      *ran*) fail "$er_label (${er_mode:-exec}): the session ran ($OUT)" ;;
    esac
    if [ "${er_settings:-0}" = 1 ]; then
      case $OUT in
        *'settings switch plugin hooks off'*) ;;
        *) fail "$er_label (${er_mode:-exec}): the refusal does not say the settings did it ($OUT)" ;;
      esac
    else
      case $OUT in
        *'bare mode'* | *'safe mode'*) ;;
        *) fail "$er_label (${er_mode:-exec}): the refusal does not say why ($OUT)" ;;
      esac
    fi
    case $OUT in
      *hook*) ;;
      *) fail "$er_label (${er_mode:-exec}): the refusal does not name the hooks it would lose ($OUT)" ;;
    esac
  done
}

# expect_refused_settings: the same, for a refusal that must name the settings.
expect_refused_settings() {
  er_settings=1
  expect_refused "$@"
  er_settings=0
}

expect_allowed() {
  ea_label=$1
  shift
  run_wrapper '' "$@"
  [ "$RC" -eq 0 ] || fail "$ea_label: expected the launch to run, got exit $RC ($OUT)"
  case $OUT in
    *ran*) ;;
    *) fail "$ea_label: the session did not run ($OUT)" ;;
  esac
}

# --- the flag forms -----------------------------------------------------------
expect_refused "--bare" - "$session" --bare
expect_refused "--bare before the prompt separator" - "$session" -p --bare -- hello
expect_refused "--safe-mode" - "$session" --safe-mode
# The CLI this was checked against accepts only the two long words, but every
# spelling a parser could read as either is refused the same way: the short
# form and the attached-value forms.
expect_refused "-b" - "$session" -b
expect_refused "--bare=1" - "$session" --bare=1
expect_refused "--bare=" - "$session" --bare=
expect_refused "--safe-mode=true" - "$session" --safe-mode=true
expect_refused "--safe-mode=" - "$session" --safe-mode=
# A `--` does not end the scan: an option that takes a value swallows a `--`
# put after it, and the CLI then reads the next word as a flag.
expect_refused "--bare behind a -- an option took as its value" - "$session" --append-system-prompt -- --bare
expect_refused "--safe-mode behind a -- an option took as its value" - "$session" --append-system-prompt -- --safe-mode
expect_refused "--bare after the prompt separator" - "$session" -p -- --bare
# Only a whole argument is a flag: a prompt that mentions the word is not one.
expect_allowed "a prompt that mentions --bare" - "$session" -p -- "explain what --bare does"
# Launch options ahead of the command are the wrapper's own; the refusal reads
# the command's argv after them.
run_wrapper '' - --inbound accept "$session" --bare
[ "$RC" -eq 2 ] || fail "--bare behind launch options: expected exit 2, got $RC ($OUT)"

# --- the environment forms ----------------------------------------------------
# The CLI trims a value the way JavaScript does, so a form feed, a vertical
# tab or a no-break space around a true word still asks for bare mode.
for v in 1 true TRUE yes On ' 1 ' $'\f1' $'\v true' $'on\f' $'\xc2\xa0yes'; do
  expect_refused "CLAUDE_CODE_SIMPLE='$v'" "CLAUDE_CODE_SIMPLE=$v" "$session"
done
expect_refused "CLAUDE_CODE_SAFE_MODE=1" CLAUDE_CODE_SAFE_MODE=1 "$session"
for v in 0 false no off ''; do
  expect_allowed "CLAUDE_CODE_SIMPLE='$v'" "CLAUDE_CODE_SIMPLE=$v" "$session"
done
expect_allowed "no bare request" - "$session"
# --print only prints the pins and launches nothing: it refuses neither.
for envset in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=1; do
  run_wrapper --print "$envset"
  [ "$RC" -eq 0 ] || fail "--print under $envset: expected exit 0, got $RC ($OUT)"
done

# --- a settings file that switches hooks off ----------------------------------
# The file the launch itself names is refused on each of the three settings;
# the project's and the user's settings files are warned about, never refused.
sdir="$tmp/settings"
mkdir -p "$sdir/proj/.claude" "$sdir/home/.claude" "$sdir/clean/.claude"
printf '{"disableAllHooks": true}\n' >"$sdir/off-hooks.json"
printf '{"env": {"CLAUDE_CODE_SIMPLE": "1"}}\n' >"$sdir/off-simple.json"
printf '{\n  "env": {\n    "CLAUDE_CODE_SAFE_MODE"\n      : true\n  }\n}\n' >"$sdir/off-safe.json"
printf '{"disableAllHooks": false, "env": {"CLAUDE_CODE_SIMPLE": "0", "OTHER": "1"}}\n' >"$sdir/on.json"
for f in off-hooks off-simple off-safe; do
  expect_refused_settings "--settings $f.json" - "$session" --settings "$sdir/$f.json"
  expect_refused_settings "--settings=$f.json" - "$session" "--settings=$sdir/$f.json"
done
expect_refused_settings "inline --settings" - "$session" --settings ' {"disableAllHooks":true}'
run_wrapper --emit-launch - claude --settings "$sdir/off-hooks.json"
[ "$RC" -eq 2 ] || fail "--emit-launch with a hook-disabling settings file: expected exit 2, got $RC ($OUT)"
# Read wider than the CLI, never narrower: any occurrence of a key counts, a
# value written with a JSON escape cannot be read so it counts, and a value
# that is no readable file is read as a document whatever byte opens it.
bs="\\"
printf '%s\n' '{"env":{"CLAUDE_CODE_SIMPLE":"1"},"x":{"CLAUDE_CODE_SIMPLE":"0"}}' >"$sdir/off-first.json"
printf '%s\n' '{"a":{"CLAUDE_CODE_SIMPLE":"0"},"env":{"CLAUDE_CODE_SIMPLE":true}}' >"$sdir/off-last.json"
printf '%s\n' '{"env":{"CLAUDE_CODE_SIMPLE":"1'"$bs"'n"}}' >"$sdir/off-escaped.json"
printf '%s\n' '{"env":{"CLAUDE_CODE_SAFE_MODE":"'"$bs"'u0031"}}' >"$sdir/off-unicode.json"
for f in off-first off-last off-escaped off-unicode; do
  expect_refused_settings "--settings $f.json" - "$session" --settings "$sdir/$f.json"
done
expect_refused_settings "inline --settings behind a form feed" - "$session" --settings $'\f{"disableAllHooks":true}'
expect_refused_settings "inline --settings behind a no-break space" - "$session" --settings $'\xc2\xa0{"disableAllHooks":true}'
expect_refused_settings "inline --settings with a variable" - "$session" --settings '{"env":{"CLAUDE_CODE_SAFE_MODE":"on"}}'
printf '%s\n' '{"env":{"NOTE":"CLAUDE_CODE_SIMPLE"},"x":"1","disableAllHooks":false}' >"$sdir/on-named.json"
expect_allowed "a settings file that only names a variable" - "$session" --settings "$sdir/on-named.json"
expect_allowed "an inline --settings with a variable set to a bare false" - "$session" --settings '{"env":{"CLAUDE_CODE_SIMPLE":false,"CLAUDE_CODE_SAFE_MODE":0}}'
# A reader that cannot run is not a clean read: without awk a variable's
# value cannot be told, and without grep neither can disableAllHooks, so a
# document that names one is refused. One naming neither needs no reader.
# reduced_path <dir> <tool...>: a PATH directory holding only those tools.
reduced_path() {
  rp_dir=$1
  shift
  mkdir -p "$rp_dir"
  for rp_t in "$@"; do
    rp_path=$(command -v "$rp_t") || fail "no $rp_t on PATH to build a reduced PATH from"
    case $rp_path in /*) ;; *) fail "$rp_t is not a program on this host ($rp_path)" ;; esac
    ln -s "$rp_path" "$rp_dir/$rp_t"
  done
}
# run_on_path <dir> <settings-value>: the wrapper's --check under that PATH.
run_on_path() {
  RC=0
  OUT=$(env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE PATH="$1" "$FDE" --check "$session" --settings "$2" 2>&1) || RC=$?
}
reduced_path "$tmp/noawk" tr grep cat cut
reduced_path "$tmp/nogrep" tr awk cat cut
run_on_path "$tmp/noawk" "$sdir/off-simple.json"
[ "$RC" -eq 2 ] || fail "a settings variable that cannot be read without awk: expected exit 2, got $RC ($OUT)"
case $OUT in *'sets CLAUDE_CODE_SIMPLE'*) ;; *) fail "the refusal without awk does not name the variable ($OUT)" ;; esac
run_on_path "$tmp/nogrep" '{"disableAllHooks": false}'
[ "$RC" -eq 2 ] || fail "a disableAllHooks that cannot be read without grep: expected exit 2, got $RC ($OUT)"
case $OUT in *'sets disableAllHooks'*) ;; *) fail "the refusal without grep does not name the setting ($OUT)" ;; esac
for rp in noawk nogrep; do
  run_on_path "$tmp/$rp" '{"model":"x"}'
  [ "$RC" -eq 0 ] || fail "a settings document naming no hook setting must pass on the $rp PATH, got $RC ($OUT)"
done
# A file that happens to be named like an inline document does not stand in
# for it: the CLI reads the value as the document.
mkdir -p "$sdir/named"
cp "$sdir/on.json" "$sdir/named/{\"disableAllHooks\":true}"
RC=0
OUT=$(cd "$sdir/named" && env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE "$FDE" --check "$session" --settings '{"disableAllHooks":true}' 2>&1) || RC=$?
[ "$RC" -eq 2 ] || fail "an inline document with a file of the same name: expected exit 2, got $RC ($OUT)"
case $OUT in *'the inline --settings document'*) ;; *) fail "the refusal does not name the inline document ($OUT)" ;; esac
expect_allowed "a settings file that leaves hooks on" - "$session" --settings "$sdir/on.json"
expect_allowed "a settings file that is not there" - "$session" --settings "$sdir/absent.json"

# run_in <dir> [<wrapper args...>]: the wrapper from <dir> with the user's
# settings under $sdir/home, sets RC and OUT.
run_in() {
  ri_dir=$1
  shift
  RC=0
  OUT=$(cd "$ri_dir" && env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE -u CLAUDE_CONFIG_DIR \
    HOME="$sdir/home" "$FDE" "$@" 2>&1) || RC=$?
}
run_in "$sdir/clean" "$session"
[ "$RC" -eq 0 ] || fail "no project or user settings: expected the launch to run, got $RC ($OUT)"
[ "$OUT" = ran ] || fail "no project or user settings: the wrapper said something ($OUT)"
for f in "$sdir/clean/.claude/settings.json" "$sdir/clean/.claude/settings.local.json" "$sdir/home/.claude/settings.json"; do
  cp "$sdir/on.json" "$f"
done
run_in "$sdir/clean" "$session"
[ "$RC" -eq 0 ] || fail "project and user settings that leave hooks on: expected the launch to run, got $RC ($OUT)"
[ "$OUT" = ran ] || fail "project and user settings that leave hooks on: the wrapper said something ($OUT)"
printf '{"disableAllHooks": true}\n' >"$sdir/proj/.claude/settings.json"
printf '{"env": {"CLAUDE_CODE_SIMPLE": "true"}}\n' >"$sdir/proj/.claude/settings.local.json"
printf '{"env": {"CLAUDE_CODE_SAFE_MODE": "1"}}\n' >"$sdir/home/.claude/settings.json"
run_in "$sdir/proj" "$session"
[ "$RC" -eq 0 ] || fail "hook-disabling project and user settings must not refuse, got $RC ($OUT)"
case $OUT in *ran*) ;; *) fail "hook-disabling project and user settings: the session did not run ($OUT)" ;; esac
for w in "proj/.claude/settings.json switches plugin hooks off (disableAllHooks)" \
  "proj/.claude/settings.local.json switches plugin hooks off (CLAUDE_CODE_SIMPLE)" \
  "home/.claude/settings.json switches plugin hooks off (CLAUDE_CODE_SAFE_MODE)"; do
  case $OUT in
    *"warning: $sdir/$w"*) ;;
    *) fail "no warning for $w ($OUT)" ;;
  esac
done
# Asking, and emitting a line to run later, start nothing here: no warning.
run_in "$sdir/proj" --check "$session"
[ "$RC" -eq 0 ] || fail "--check under hook-disabling project settings must pass, got $RC ($OUT)"
[ -z "$OUT" ] || fail "--check under hook-disabling project settings said something ($OUT)"
run_in "$sdir/proj" --emit-launch claude
[ "$RC" -eq 0 ] || fail "--emit-launch under hook-disabling project settings must emit, got $RC ($OUT)"
case $OUT in *warning:*) fail "--emit-launch warned about settings ($OUT)" ;; esac
# The warning belongs to a launch: a call with no command gets its usage only.
run_in "$sdir/proj"
[ "$RC" -ne 0 ] || fail "the wrapper with no command must not exit 0 ($OUT)"
case $OUT in *warning:*) fail "the wrapper with no command warned about settings ($OUT)" ;; esac

# --- --emit-launch refuses before it constructs a bare launch line -----------
run_wrapper --emit-launch - claude --bare
[ "$RC" -eq 2 ] || fail "--emit-launch claude --bare: expected exit 2, got $RC ($OUT)"
case $OUT in *"fleet-dispatch-env.sh claude"* | *"'claude'"*) fail "--emit-launch printed a bare launch line ($OUT)" ;; esac
run_wrapper --emit-launch - claude -p -- --bare
[ "$RC" -eq 2 ] || fail "--emit-launch with --bare after a --: expected exit 2, got $RC ($OUT)"
run_wrapper --emit-launch - claude -p -- "explain what --bare does"
[ "$RC" -eq 0 ] || fail "--emit-launch with a prompt that mentions --bare must emit, got $RC ($OUT)"
[ "$OUT" = "$FDE claude -p -- 'explain what --bare does'" ] || fail "--emit-launch printed another line than the exact one ($OUT)"
for f in -b --bare=1 --safe-mode --safe-mode=1; do
  run_wrapper --emit-launch - claude "$f"
  [ "$RC" -eq 2 ] || fail "--emit-launch claude $f: expected exit 2, got $RC ($OUT)"
done
# The line is emitted to be registered and run later: a bare or safe mode the
# emitting environment asks for is refused now, before anything registers it.
for envset in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=on; do
  run_wrapper --emit-launch "$envset" claude -p -- hello
  [ "$RC" -eq 2 ] || fail "--emit-launch under $envset: expected exit 2, got $RC ($OUT)"
  case $OUT in *"fleet-dispatch-env.sh claude"* | *"'claude'"*) fail "--emit-launch under $envset printed a launch line ($OUT)" ;; esac
done

# --- the stream-json launcher refuses before it registers a dispatch ---------
printf 'do the thing\n' >"$tmp/prompt"
for envset in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=yes; do
  home="$tmp/h-${envset%%=*}"
  rec="$tmp/r-${envset%%=*}"
  mkdir -p "$rec"
  rc=0
  out=$(senv "$home" "$rec" "$envset" SHIM_EVENTS="$ev_hold" -- \
    launch sjbare execution-backends:4 --prompt-file "$tmp/prompt" --foreground 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "stream-json launch under $envset: expected exit 2, got $rc ($out)"
  case $out in
    *'bare mode'* | *'safe mode'*) ;;
    *) fail "stream-json launch under $envset: the refusal does not say why ($out)" ;;
  esac
  [ ! -e "$rec/argv" ] || fail "stream-json launch under $envset: the CLI ran"
  [ ! -e "$home/registry" ] && [ ! -e "$home/streamjson/sjbare" ] \
    || fail "stream-json launch under $envset: something was registered ($(ls -A "$home" 2>/dev/null))"
done

# --- the headless one-shot refuses before it registers a dispatch -----------
FDH="$here/../scripts/fleet-dispatch-headless.sh"
wt="$tmp/wt"
mkdir -p "$wt"
rc=0
out=$(printf 'p' | env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u PLANWRIGHT_LOCAL_CONFIG \
  PLANWRIGHT_FLEET_STATE_DIR="$tmp/hh" CLAUDE_CODE_SIMPLE=1 \
  /bin/sh "$FDH" launch demo 3 --worktree "$wt" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "headless launch under CLAUDE_CODE_SIMPLE=1: expected exit 2, got $rc ($out)"
case $out in
  *'bare mode'*) ;;
  *) fail "headless launch under CLAUDE_CODE_SIMPLE=1: the refusal does not say why ($out)" ;;
esac
rc=0
out=$(printf 'p' | env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u PLANWRIGHT_LOCAL_CONFIG \
  PLANWRIGHT_FLEET_STATE_DIR="$tmp/hh" CLAUDE_CODE_SAFE_MODE=on \
  /bin/sh "$FDH" launch demo 3 --worktree "$wt" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "headless launch under CLAUDE_CODE_SAFE_MODE=on: expected exit 2, got $rc ($out)"
case $out in
  *'safe mode'*) ;;
  *) fail "headless launch under CLAUDE_CODE_SAFE_MODE=on: the refusal does not say why ($out)" ;;
esac
for f in -b --bare=1 --safe-mode --safe-mode=1; do
  rc=0
  out=$(printf 'p' | env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u PLANWRIGHT_LOCAL_CONFIG \
    -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE PLANWRIGHT_FLEET_STATE_DIR="$tmp/hh" \
    /bin/sh "$FDH" launch demo 3 --worktree "$wt" -- "$f" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "headless launch with $f: expected exit 2, got $rc ($out)"
  case $out in
    *'bare mode'* | *'safe mode'*) ;;
    *) fail "headless launch with $f: the refusal does not name bare or safe mode ($out)" ;;
  esac
done

# --- the stream-json launcher refuses every spelling in its extra args -------
for f in -b --bare=yes --safe-mode --safe-mode=1; do
  home="$tmp/h-flag"
  rec="$tmp/r-flag"
  mkdir -p "$rec"
  : >"$rec/argv"
  rc=0
  out=$(senv "$home" "$rec" SHIM_EVENTS="$ev_hold" -- \
    launch sjflag execution-backends:4 --prompt-file "$tmp/prompt" --foreground -- "$f" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "stream-json launch with $f: expected exit 2, got $rc ($out)"
  [ ! -s "$rec/argv" ] || fail "stream-json launch with $f: the CLI ran"
  # The same word behind a `--` that an option before it takes as its value.
  rc=0
  out=$(senv "$home" "$rec" SHIM_EVENTS="$ev_hold" -- \
    launch sjflag execution-backends:4 --prompt-file "$tmp/prompt" --foreground \
    -- --append-system-prompt -- "$f" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "stream-json launch with $f behind a --: expected exit 2, got $rc ($out)"
  [ ! -s "$rec/argv" ] || fail "stream-json launch with $f behind a --: the CLI ran"
done

# --- the tower launcher refuses before it creates its log or starts anything --
FTL="$here/../scripts/fleet-tower-launch.sh"
cat >"$tmp/tower-claude" <<EOF
#!/bin/sh
: >"$tmp/tower-ran"
EOF
chmod +x "$tmp/tower-claude"
mkdir -p "$tmp/tower-checkout" "$tmp/tower-fleet"
chmod 700 "$tmp/tower-fleet"
for envset in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=true; do
  for dry in '' --dry-run; do
    rc=0
    out=$(env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT PLANWRIGHT_TEST_SEAM=1 \
      PLANWRIGHT_FLEET_STATE_DIR="$tmp/tower-fleet" PLANWRIGHT_TOWER_LAUNCH_CLAUDE="$tmp/tower-claude" \
      "$envset" /bin/sh "$FTL" demo --checkout "$tmp/tower-checkout" $dry 2>&1) || rc=$?
    [ "$rc" -eq 2 ] || fail "tower launch ${dry:-live} under $envset: expected exit 2, got $rc ($out)"
    case $out in
      *'bare mode'* | *'safe mode'*) ;;
      *) fail "tower launch ${dry:-live} under $envset: the refusal does not say why ($out)" ;;
    esac
    case $out in *tower-launch*) fail "tower launch ${dry:-live} under $envset: a launch was reported ($out)" ;; esac
    [ ! -e "$tmp/tower-fleet/tower-launch" ] || fail "tower launch ${dry:-live} under $envset: a launch log was created"
    [ ! -e "$tmp/tower-ran" ] || fail "tower launch ${dry:-live} under $envset: the CLI ran"
  done
done

assert_nothing_left_running
echo "ok: test-hookless-launch-refusal"
