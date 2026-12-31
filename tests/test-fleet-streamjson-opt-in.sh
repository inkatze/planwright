#!/bin/bash
# Tests for scripts/fleet-streamjson.sh: the per-launch opt-ins, --mise-task-edit,
# --lefthook-edit and --spec-branch: what the two edit flags open, what the
# launch records, what a recover will and will not read back (a recorded
# launcher kind included), and the preflight proof that the file-tool hook
# judges the opted-in names.
#
# Companions: tests/test-fleet-streamjson.sh and
# tests/test-fleet-streamjson-launch.sh.
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

# Every case launches into this fleet home with this prompt.
home="$tmp/h9"
rec="$tmp/r9"
mkdir -p "$rec"
ev="$tmp/ev9"
printf '%s\n%s\n' "$line_init" "$line_result" >"$ev"
printf 'opt in\n' >"$tmp/prompt9"

# c9m (mise task-file opt-in): `launch --mise-task-edit` on the worker profile
#    passes a per-launch settings file generated from the shipped one and
#    records the opt-in for the guard and for a recover; a launch without it
#    passes the shipped profile untouched; every other shape is refused.
shipped_profile="$here/../config/worker-settings.json"
# opt_in_of <worker>: the launch opt-ins its state folder records, one
# `<key>=<value>` per line, from the one file named for its own blob id.
opt_in_of() {
  find "$home/streamjson/$1" -maxdepth 1 -name 'planwright-opt-in.*' -type f -exec cat {} +
}
mkdir -p "$tmp/mwt"
git init -q "$tmp/mwt" || fail "c9m: cannot build the fixture worktree"
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9m1 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit --cwd "$tmp/mwt" --foreground \
  || fail "c9m: an opted-in launch exited non-zero"
m_settings=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
case $m_settings in
  "$home/streamjson/sjw9m1/"*) : ;;
  *) fail "c9m: the opted-in launch must pass a settings file in the worker's own state folder: $m_settings" ;;
esac
if cmp -s "$m_settings" "$shipped_profile"; then
  fail "c9m: the opted-in launch passed the shipped profile unchanged"
fi
jq -e '.permissions.deny | index("Edit(//**/mise.toml)") | not' "$m_settings" >/dev/null \
  || fail "c9m: the per-launch profile still carries the broad mise.toml deny"
jq -e '.permissions.deny | index("Edit(//**/mise.local.toml)") // index("Edit(//**/mise.*.toml)")' "$m_settings" >/dev/null \
  || fail "c9m: the per-launch profile dropped the local-file deny"
[ "$(opt_in_of sjw9m1)" = mise_task_edit=1 ] \
  || fail "c9m: the launch must record the opt-in for its recover"
m_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
grep -qx 'mise_task_edit=1' "$m_rec" || fail "c9m: the session record must carry mise_task_edit=1: $m_rec"
# A recover relaunches under the recorded opt-in, regenerating the file.
rm -f "$m_settings"
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9m1 --resume-session "$sid" --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
m_settings2=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
[ "$m_settings2" = "$m_settings" ] && [ -s "$m_settings2" ] \
  || fail "c9m: a recover must regenerate the per-launch profile: $m_settings2"
grep -qx 'mise_task_edit=1' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" \
  || fail "c9m: a recover must rewrite the session record with the opt-in"
# Without the opt-in: the shipped profile, byte for byte, and no marker.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9m2 execution-backends:4 --prompt-file "$tmp/prompt9" --foreground \
  || fail "c9m: a plain launch exited non-zero"
m_plain=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
cmp -s "$m_plain" "$shipped_profile" || fail "c9m: a launch without the opt-in must pass the shipped profile byte for byte: $m_plain"
[ -z "$(opt_in_of sjw9m2)" ] || fail "c9m: a plain launch must record no opt-in"
m_plain_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ [ -s "$m_plain_rec" ] && ! grep -q '^mise_task_edit=' "$m_plain_rec"; } \
  || fail "c9m: a plain launch's session record must exist and carry no opt-in"
# A recover of a worker that never opted in stays on the shipped profile.
mkdir -p "$home/streamjson/sjw9m3"
printf 'execution-backends:4\n' >"$home/streamjson/sjw9m3/scope"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9m3 --resume-session "$sid" --foreground >/dev/null 2>&1
m_plain2=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
cmp -s "$m_plain2" "$shipped_profile" || fail "c9m: a recover with no recorded opt-in must keep the shipped profile: $m_plain2"
# Only the worker profile opts in.
for kind in tower mission-control; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch "sjw9m-$kind" mission-control:3 --prompt-file "$tmp/prompt9" --profile "$kind" --mise-task-edit --foreground >/dev/null 2>&1
  [ $? -eq 2 ] || fail "c9m: --mise-task-edit with the $kind profile must be refused (exit 2)"
  [ ! -s "$rec/argv" ] || fail "c9m: the refused $kind opt-in must never spawn the worker"
done
# c9n (spec-branch launch record): --spec-branch reaches the session record
#    and the worker's state folder, a recover reads it back, a plain launch
#    carries none, and a unit branch, a malformed name or a non-worker profile
#    is refused before the worker spawns.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9n1 execution-backends:4 --prompt-file "$tmp/prompt9" --spec-branch planwright/demo/amendment-1 --cwd "$tmp/mwt" --foreground \
  || fail "c9n: a launch with --spec-branch exited non-zero"
[ "$(opt_in_of sjw9n1)" = spec_branch=planwright/demo/amendment-1 ] \
  || fail "c9n: the launch must record the spec branch for its recover"
grep -qx 'spec_branch=planwright/demo/amendment-1' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" \
  || fail "c9n: the session record must carry spec_branch"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9n1 --resume-session "$sid" --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
grep -qx 'spec_branch=planwright/demo/amendment-1' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" \
  || fail "c9n: a recover must rewrite the session record with the spec branch"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9n2 execution-backends:4 --prompt-file "$tmp/prompt9" --cwd "$tmp/mwt" --foreground \
  || fail "c9n: a plain launch exited non-zero"
{ [ -z "$(opt_in_of sjw9n2)" ] && ! grep -q '^spec_branch=' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)"; } \
  || fail "c9n: a plain launch must carry no spec branch"
for bad in main planwright/flight/x-0123abcd planwright/demo/task-2 planwright/demo/../x; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch sjw9n3 execution-backends:4 --prompt-file "$tmp/prompt9" --spec-branch "$bad" --foreground >/dev/null 2>&1
  [ $? -eq 2 ] && [ ! -s "$rec/argv" ] || fail "c9n: --spec-branch $bad must be refused before the worker spawns"
done
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9n4 mission-control:3 --prompt-file "$tmp/prompt9" --profile tower --spec-branch planwright/demo/amendment-1 --foreground >/dev/null 2>&1
[ $? -eq 2 ] && [ ! -s "$rec/argv" ] || fail "c9n: --spec-branch with the tower profile must be refused"
# A worktree path the literal denies cannot name safely refuses the launch.
mkdir -p "$tmp/we*ird"
git init -q "$tmp/we*ird"
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9m4 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit --cwd "$tmp/we*ird" --foreground >/dev/null 2>&1
[ $? -eq 7 ] || fail "c9m: an opted-in launch in a glob-character path must be refused (exit 7)"
[ ! -s "$rec/argv" ] || fail "c9m: the refused opted-in launch must never spawn the worker"
[ -z "$(opt_in_of sjw9m4)" ] || fail "c9m: a refused opted-in launch must record no opt-in"
echo "ok: c9m mise task-file opt-in: per-launch profile, recorded for recover, shipped profile byte for byte without it"

# c9o (the opt-in set is written whole): a fresh launch that cannot write its
#    opt-ins leaves the set it found and no session to resume under it, so a
#    later recover halts instead of resuming with a set no launch asked for.
#    The launch that then succeeds records every opt-in it was given.
# opt_in_name <dir> <lines>: the record name <lines> would be written under.
opt_in_name() {
  printf 'planwright-opt-in.%s' "$(printf '%s\n' "$2" | (cd "$1" && git hash-object --no-filters --stdin))"
}
o_dir=$home/streamjson/sjw9o1
o_both="mise_task_edit=1
spec_branch=planwright/demo/amendment-1"
mkdir -p "$o_dir"
printf 'execution-backends:4\n' >"$o_dir/scope"
printf 'worker\n' >"$o_dir/profile"
printf '%s\n' "$sid" >"$o_dir/session"
# A directory at the very name the new record takes: the write fails after the
# old session is retired, which leaves no session and no record.
mkdir "$o_dir/$(opt_in_name "$o_dir" "$o_both")"
: >"$rec/argv"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit \
  --spec-branch planwright/demo/amendment-1 --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
[ $? -eq 2 ] && [ ! -s "$rec/argv" ] || fail "c9o: a launch that cannot record its opt-ins must be refused (exit 2) before the worker spawns"
[ -z "$(opt_in_of sjw9o1)" ] || fail "c9o: a refused write must leave no record: $(opt_in_of sjw9o1)"
[ ! -e "$o_dir/session" ] || fail "c9o: the old session must not survive beside a changed opt-in set"
[ -z "$(find "$o_dir" -maxdepth 1 -name '.opt-in.*')" ] || fail "c9o: a refused write must remove its temporary file"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- recover sjw9o1 --foreground >/dev/null 2>&1
[ $? -eq 4 ] || fail "c9o: a recover after the refused launch must halt on the retired session (exit 4)"
rmdir "$o_dir/$(opt_in_name "$o_dir" "$o_both")"
# A dangling link at the name would carry the record somewhere the read never looks.
ln -s "$tmp/nowhere" "$o_dir/$(opt_in_name "$o_dir" "$o_both")"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit \
  --spec-branch planwright/demo/amendment-1 --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
[ $? -eq 2 ] && [ ! -e "$tmp/nowhere" ] || fail "c9o: a link at the record's name must refuse the write, not be followed"
rm -f "$o_dir/$(opt_in_name "$o_dir" "$o_both")"
# Leftovers a changed write clears: a stale temp, a recased record, old markers.
: >"$o_dir/.opt-in.stale1"
printf 'spec_branch=planwright/demo/amendment-9\n' >"$o_dir/Planwright-Opt-In.0123456789abcdef0123456789abcdef01234567"
printf '1\n' >"$o_dir/mise-task-edit"
printf '1\n' >"$o_dir/lefthook-edit"
printf 'planwright/demo/amendment-9\n' >"$o_dir/spec-branch"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit \
  --spec-branch planwright/demo/amendment-1 --cwd "$tmp/mwt" --foreground >/dev/null 2>&1 \
  || fail "c9o: the launch after the blocker is gone exited non-zero"
[ "$(opt_in_of sjw9o1)" = "$o_both" ] || fail "c9o: the launch must record both opt-ins as one set: $(opt_in_of sjw9o1)"
[ "$(find "$o_dir" -maxdepth 1 \( -iname 'planwright-opt-in.*' -o -name '.opt-in.*' -o -name mise-task-edit -o -name lefthook-edit -o -name spec-branch \) | wc -l | tr -d ' ')" = 1 ] \
  || fail "c9o: the set must be one file, every leftover cleared: $(ls -a "$o_dir")"
# The rest of the launch fails after the opt-ins are recorded (its --cwd is
# gone). An unchanged set keeps the session it was launched with; a changed
# one, here to none, retires it and leaves no record.
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" \
  --spec-branch planwright/demo/amendment-1 --cwd "$tmp/mwt" --foreground >/dev/null 2>&1 \
  || fail "c9o: the spec-branch-only launch exited non-zero"
printf 'kept-session\n' >"$o_dir/session"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" \
  --spec-branch planwright/demo/amendment-1 --cwd "$tmp/gone" --foreground >/dev/null 2>&1
[ $? -eq 2 ] || fail "c9o: a launch into a missing --cwd must be refused (exit 2)"
[ "$(cat "$o_dir/session")" = kept-session ] && [ "$(opt_in_of sjw9o1)" = spec_branch=planwright/demo/amendment-1 ] \
  || fail "c9o: an unchanged set must keep its session and record"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o1 execution-backends:4 --prompt-file "$tmp/prompt9" --cwd "$tmp/gone" --foreground >/dev/null 2>&1
[ $? -eq 2 ] || fail "c9o: a plain launch into a missing --cwd must be refused (exit 2)"
[ ! -e "$o_dir/session" ] && [ -z "$(opt_in_of sjw9o1)" ] \
  || fail "c9o: a set changed to none must retire the session and leave no record"
echo "ok: c9o the launch opt-ins are one set, written whole, and never left beside a session they were not launched with"

# c9q (an opt-in is read only from its own exact entry): a file under another
#    spelling, one rewritten in place so its content no longer hashes to its
#    name, and the retired one-file-per-opt-in markers are never honoured: a
#    recased file is never seen, and the rest refuse the recover (exit 7).
#    These hold on any filesystem; on a case-insensitive one the recased names
#    are what a worker's Write reaches past the profile's case-sensitive denies.
q_dir=$home/streamjson/sjw9q1
mkdir -p "$q_dir"
printf 'execution-backends:4\n' >"$q_dir/scope"
printf 'worker\n' >"$q_dir/profile"
# q_plant <prefix> <lines>: a record of <lines> under <prefix>.<their blob id>.
q_plant() {
  printf '%s\n' "$2" >"$q_dir/$1.$(opt_in_name "$q_dir" "$2" | sed 's/^planwright-opt-in\.//')"
}
q_clear() {
  find "$q_dir" -maxdepth 1 \( -iname 'planwright-opt-in.*' -o -name mise-task-edit -o -name lefthook-edit -o -name spec-branch -o -name launcher \) -exec rm -f {} +
}
# q_recover: a recover of sjw9q1, its argv and env captured; sets q_rc.
q_recover() {
  : >"$rec/argv"
  : >"$rec/env"
  q_rc=0
  senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9q1 --resume-session "$sid" --cwd "$tmp/mwt" --foreground >/dev/null 2>&1 || q_rc=$?
}
q_plant Planwright-Opt-In mise_task_edit=1
q_recover
q_settings=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
cmp -s "$q_settings" "$shipped_profile" || fail "c9q: a recased record must not opt the recover in: $q_settings"
q_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ [ -s "$q_rec" ] && ! grep -q '^mise_task_edit=\|^spec_branch=' "$q_rec"; } \
  || fail "c9q: the recovered session record must carry no opt-in: $q_rec"
# An exact record beside a recased one with other content: only the exact one counts.
q_plant planwright-opt-in spec_branch=planwright/demo/amendment-1
q_recover
if ! grep -qx 'spec_branch=planwright/demo/amendment-1' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" \
  || ! cmp -s "$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)" "$shipped_profile"; then
  fail "c9q: the exact record must be the one applied, the recased one never"
fi
# Every record a recover cannot trust refuses it before the worker spawns.
q_clear
printf '1\n' >"$q_dir/mise-task-edit"
q_recover
[ "$q_rc" -eq 7 ] && [ ! -s "$rec/argv" ] || fail "c9q: a marker of the retired layout must refuse the recover (exit 7), got $q_rc"
for q_case in mismatch two short grammar duplicate badbranch empty upperhex badvalue blanktail legacylh; do
  q_clear
  case $q_case in
    mismatch)
      q_plant planwright-opt-in mise_task_edit=1
      printf 'spec_branch=planwright/demo/amendment-2\n' >>"$(find "$q_dir" -maxdepth 1 -name 'planwright-opt-in.*')"
      ;;
    two)
      q_plant planwright-opt-in mise_task_edit=1
      q_plant planwright-opt-in spec_branch=planwright/demo/amendment-1
      ;;
    short) printf 'mise_task_edit=1\n' >"$q_dir/planwright-opt-in.0123abcd" ;;
    grammar) q_plant planwright-opt-in 'profile=tower' ;;
    duplicate) q_plant planwright-opt-in "spec_branch=planwright/demo/amendment-1
spec_branch=planwright/demo/amendment-2" ;;
    badbranch) q_plant planwright-opt-in spec_branch=main ;;
    empty) : >"$q_dir/planwright-opt-in.$(git hash-object --no-filters --stdin </dev/null)" ;;
    upperhex) printf 'mise_task_edit=1\n' >"$q_dir/planwright-opt-in.$(opt_in_name "$q_dir" mise_task_edit=1 | sed 's/^planwright-opt-in\.//' | tr a-f A-F)" ;;
    badvalue) q_plant planwright-opt-in mise_task_edit=2 ;;
    legacylh) printf '1\n' >"$q_dir/lefthook-edit" ;;
    blanktail)
      # The id of the bytes, blank line included: only the lines check refuses it.
      printf 'mise_task_edit=1\n\n' >"$q_dir/bt"
      q_bt=$(cd "$q_dir" && git hash-object --no-filters -- bt)
      mv "$q_dir/bt" "$q_dir/planwright-opt-in.$q_bt"
      ;;
  esac
  q_recover
  [ "$q_rc" -eq 7 ] && [ ! -s "$rec/argv" ] || fail "c9q: an untrusted record ($q_case) must refuse the recover (exit 7), got $q_rc"
done
# The launcher kind is an opt-in of the record like the others: a recover
# carries it into the session record, a duplicate line refuses, and an old
# `launcher` file alone is ignored, never honoured and never a refusal.
q_clear
q_plant planwright-opt-in launcher=mission-control
q_recover
{ [ -s "$rec/argv" ] && grep -qx 'launcher=mission-control' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)"; } \
  || fail "c9q: a recover must carry the recorded launcher into the session record (rc $q_rc)"
q_clear
q_plant planwright-opt-in "launcher=mission-control
launcher=mission-control"
q_recover
[ "$q_rc" -eq 7 ] && [ ! -s "$rec/argv" ] || fail "c9q: a launcher line twice must refuse the recover (exit 7), got $q_rc"
q_clear
printf 'mission-control\n' >"$q_dir/launcher"
q_recover
q_record=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ [ -s "$rec/argv" ] && [ -s "$q_record" ] && ! grep -q '^launcher=' "$q_record"; } \
  || fail "c9q: an old launcher file must be ignored, neither honoured nor refused (rc $q_rc)"
q_clear
echo "ok: c9q an opt-in is read only from its own exact, unaltered entry"
# c9l (lefthook config opt-in): `launch --lefthook-edit` on the worker profile
#    passes a per-launch settings file whose two broad lefthook denies are
#    replaced, records the opt-in for the guard and for a recover, composes
#    with --mise-task-edit without opening the mise names, and is refused for
#    every other profile and every path the literal denies cannot name.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9l1 execution-backends:4 --prompt-file "$tmp/prompt9" --lefthook-edit --cwd "$tmp/mwt" --foreground \
  || fail "c9l: an opted-in launch exited non-zero"
l_settings=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
case $l_settings in
  "$home/streamjson/sjw9l1/"*) : ;;
  *) fail "c9l: the opted-in launch must pass a settings file in the worker's own state folder: $l_settings" ;;
esac
jq -e '.permissions.deny | (index("Edit(//**/lefthook.*)") == null) and (index("Edit(//**/lefthook/**)") == null)' "$l_settings" >/dev/null \
  || fail "c9l: the per-launch profile still carries a broad lefthook deny"
jq -e '.permissions.deny | (index("Edit(//**/mise.toml)") != null) and (index("Edit(//**/lefthook-local.*)") != null) and (index("Edit(githooks/**/*)") != null)' "$l_settings" >/dev/null \
  || fail "c9l: the per-launch profile opened more than the lefthook names"
[ "$(opt_in_of sjw9l1)" = lefthook_edit=1 ] \
  || fail "c9l: the launch must record the opt-in, and only it, for its recover: $(opt_in_of sjw9l1)"
l_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ grep -qx 'lefthook_edit=1' "$l_rec" && ! grep -q '^mise_task_edit=' "$l_rec"; } \
  || fail "c9l: the session record must carry lefthook_edit=1 and no mise field: $l_rec"
# A recover relaunches under the recorded opt-in, regenerating the file.
rm -f "$l_settings"
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9l1 --resume-session "$sid" --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
l_settings2=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
{ [ "$l_settings2" = "$l_settings" ] && [ -s "$l_settings2" ] \
  && jq -e '.permissions.deny | index("Edit(//**/lefthook.*)") | not' "$l_settings2" >/dev/null; } \
  || fail "c9l: a recover must regenerate the per-launch profile: $l_settings2"
grep -qx 'lefthook_edit=1' "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" \
  || fail "c9l: a recover must rewrite the session record with the opt-in"
# A fresh launch without the flag drops the marker and passes the shipped profile.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9l1 execution-backends:4 --prompt-file "$tmp/prompt9" --cwd "$tmp/mwt" --foreground \
  || fail "c9l: a plain relaunch of the same worker exited non-zero"
cmp -s "$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)" "$shipped_profile" \
  || fail "c9l: a launch without the opt-in must pass the shipped profile byte for byte"
[ -z "$(opt_in_of sjw9l1)" ] || fail "c9l: a fresh launch without the flag must drop the recorded opt-in"
# Both opt-ins.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9l2 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit --lefthook-edit --cwd "$tmp/mwt" --foreground \
  || fail "c9l: a launch with both opt-ins exited non-zero"
b_settings=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
jq -e '.permissions.deny | [index("Edit(//**/mise.toml)"), index("Edit(//**/lefthook.*)")] | all(. == null)' "$b_settings" >/dev/null \
  || fail "c9l: both opt-ins must replace the mise and lefthook broad denies"
[ "$(opt_in_of sjw9l2)" = "mise_task_edit=1
lefthook_edit=1" ] || fail "c9l: both opt-ins must be recorded as one set: $(opt_in_of sjw9l2)"
b_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ grep -qx 'lefthook_edit=1' "$b_rec" && grep -qx 'mise_task_edit=1' "$b_rec"; } \
  || fail "c9l: the session record must carry both fields when both opt-ins are given: $b_rec"
# A recover reads both back from the one record.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9l2 --resume-session "$sid" --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
b_settings2=$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)
b_rec2=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ jq -e '.permissions.deny | [index("Edit(//**/mise.toml)"), index("Edit(//**/lefthook.*)")] | all(. == null)' "$b_settings2" >/dev/null \
  && grep -qx 'lefthook_edit=1' "$b_rec2" && grep -qx 'mise_task_edit=1' "$b_rec2"; } \
  || fail "c9l: a recover of both opt-ins must reopen both name sets and record both fields: $b_settings2"
# The mise opt-in alone never opens the lefthook names.
: >"$rec/argv"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9l3 execution-backends:4 --prompt-file "$tmp/prompt9" --mise-task-edit --cwd "$tmp/mwt" --foreground \
  || fail "c9l: a mise-only launch exited non-zero"
jq -e '.permissions.deny | (index("Edit(//**/lefthook.*)") != null) and (index("Edit(//**/lefthook/**)") != null)' \
  "$(sed -n 's/.*--settings \([^ ]*\) .*/\1/p' "$rec/argv" | head -n 1)" >/dev/null \
  || fail "c9l: the mise opt-in alone must leave the broad lefthook denies in place"
[ "$(opt_in_of sjw9l3)" = mise_task_edit=1 ] || fail "c9l: the mise opt-in alone must record no lefthook opt-in: $(opt_in_of sjw9l3)"
m_only_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
{ grep -qx 'mise_task_edit=1' "$m_only_rec" && ! grep -q '^lefthook_edit=' "$m_only_rec"; } \
  || fail "c9l: the mise opt-in alone must leave lefthook_edit out of the session record: $m_only_rec"
# Only the worker profile opts in, and a repeated flag is a usage error.
for kind in tower mission-control; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch "sjw9l-$kind" mission-control:3 --prompt-file "$tmp/prompt9" --profile "$kind" --lefthook-edit --foreground >/dev/null 2>&1
  [ $? -eq 2 ] && [ ! -s "$rec/argv" ] || fail "c9l: --lefthook-edit with the $kind profile must be refused (exit 2) before a spawn"
done
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9l4 execution-backends:4 --prompt-file "$tmp/prompt9" --lefthook-edit --lefthook-edit --cwd "$tmp/mwt" --foreground >/dev/null 2>&1
[ $? -eq 2 ] && [ ! -s "$rec/argv" ] || fail "c9l: a repeated --lefthook-edit must be a usage error"
mkdir -p "$tmp/we*ird"
git init -q "$tmp/we*ird"
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9l5 execution-backends:4 --prompt-file "$tmp/prompt9" --lefthook-edit --cwd "$tmp/we*ird" --foreground >/dev/null 2>&1
l_rc=$?
{ [ "$l_rc" -eq 7 ] && [ ! -s "$rec/argv" ]; } || fail "c9l: an opted-in launch in a glob-character path must be refused (exit 7) before a spawn (exit $l_rc, argv: $(cat "$rec/argv"))"
[ -z "$(opt_in_of sjw9l5)" ] || fail "c9l: a refused opted-in launch must record no opt-in"
# The internal resume seam never takes an opt-in: it would open the profile
# without recording the marker its next recover reads.
for flag in --lefthook-edit --mise-task-edit; do
  : >"$rec/argv"
  senv "$home" "$rec" SHIM_READ_FIRST=0 -- \
    launch sjw9l1 --resume-session "$sid" "$flag" --cwd "$tmp/mwt" --foreground >/dev/null 2>"$tmp/c9l6.err"
  l_rc=$?
  { [ "$l_rc" -eq 2 ] && [ ! -s "$rec/argv" ] && grep -q -- "--resume-session takes no opt-in" "$tmp/c9l6.err"; } \
    || fail "c9l: --resume-session with $flag must be refused (exit 2) before a spawn (exit $l_rc: $(cat "$tmp/c9l6.err"))"
done
# A hook root whose file-tool hook ignores the lefthook argument (a copy from
# before the opt-in judges the mise names only) would leave the lefthook names
# open outside the worktree once the broad denies are gone: the launch refuses.
mkdir -p "$tmp/oldeh"
cp -R "$here/../scripts" "$tmp/oldeh/scripts"
stage_shell_bodies "$tmp/oldeh/scripts"
cp -R "$here/../config" "$tmp/oldeh/config"
mv "$tmp/oldeh/scripts/worker-mise-edit-guard.sh" "$tmp/oldeh/scripts/worker-mise-edit-guard.real.sh"
# shellcheck disable=SC2016 # expanded by the stub when it runs
printf '#!/bin/sh\nexec /bin/sh "$(dirname "$0")/worker-mise-edit-guard.real.sh" "$1" mise\n' \
  >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
chmod +x "$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
# launch_oldeh <opt-in flag or ''> [<VAR=value>...] — launch through the
# copied root; sets l_rc to the launch's exit status.
launch_oldeh() {
  lo_flag=$1
  shift
  : >"$rec/argv"
  env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/scratch-base" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" SHIM_RECORD_DIR="$rec" SHIM_EVENTS="$ev" "$@" \
    /bin/sh "$tmp/oldeh/scripts/fleet-streamjson.sh" \
    launch sjw9l7 execution-backends:4 --prompt-file "$tmp/prompt9" ${lo_flag:+"$lo_flag"} --cwd "$tmp/mwt" --foreground >/dev/null 2>"$tmp/c9l7.err"
  l_rc=$?
}
# oldeh_refused <what> <stderr needle> — the last launch_oldeh refused (exit 9)
# before a spawn, naming the needle, and recorded no opt-in.
oldeh_refused() {
  { [ "$l_rc" -eq 9 ] && [ ! -s "$rec/argv" ] && grep -qF -- "$2" "$tmp/c9l7.err"; } \
    || fail "c9l: $1 must refuse the launch (exit 9) before a spawn, naming '$2' (exit $l_rc: $(cat "$tmp/c9l7.err"))"
  case " $(opt_in_of sjw9l7 | tr '\n' ' ') " in
    *" lefthook_edit=1 "*) fail "c9l: $1: a launch refused at the preflight must record no lefthook opt-in" ;;
  esac
}
# The knob that softens the approval proof neither skips nor softens this one.
for mode in refuse warn off; do
  launch_oldeh --lefthook-edit PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT="$mode"
  oldeh_refused "under preflight mode $mode, a hook that ignores the lefthook argument" "does not judge the opted-in names (failed: lefthook)"
done
launch_oldeh --mise-task-edit
[ "$l_rc" -eq 0 ] || fail "c9l: the same hook still judges the mise names, so a mise-only launch passes (exit $l_rc: $(cat "$tmp/c9l7.err"))"
# The approval proof, which also needs TMPDIR, is off so this one is reached.
launch_oldeh --lefthook-edit TMPDIR="$tmp/no-such-dir" PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=off
oldeh_refused "a proof with nowhere to run" "cannot create a folder to prove the file-tool hook in"
# An exported plugin root that does not resolve runs none of the worker's
# hooks: both proofs refuse rather than proving the launcher's copies.
launch_oldeh --lefthook-edit CLAUDE_PLUGIN_ROOT="$tmp/no-such-root"
oldeh_refused "an exported plugin root that does not resolve" "exports for the worker's hooks ($tmp/no-such-root) does not resolve"
launch_oldeh --lefthook-edit CLAUDE_PLUGIN_ROOT="$tmp/no-such-root" PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=off
oldeh_refused "an unresolvable plugin root with the approval proof off" "the plugin root the worker's hooks run from ($tmp/no-such-root) does not resolve"
# warn softens the approval proof's refusal of it, never the file-tool one.
launch_oldeh --lefthook-edit CLAUDE_PLUGIN_ROOT="$tmp/no-such-root" PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=warn
oldeh_refused "an unresolvable plugin root under warn, opted in" "the plugin root the worker's hooks run from ($tmp/no-such-root) does not resolve"
grep -qF "exports for the worker's hooks ($tmp/no-such-root) does not resolve" "$tmp/c9l7.err" \
  || fail "c9l: under warn the approval proof must still report the unresolvable root: $(cat "$tmp/c9l7.err")"
launch_oldeh '' CLAUDE_PLUGIN_ROOT="$tmp/no-such-root" PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=warn
{ [ "$l_rc" -eq 0 ] && [ -s "$rec/argv" ] && grep -qF "($tmp/no-such-root) does not resolve" "$tmp/c9l7.err"; } \
  || fail "c9l: under warn a launch with no opt-in must warn about an unresolvable root and launch (exit $l_rc: $(cat "$tmp/c9l7.err"))"
# A mise-only profile wires the hook with no name-set argument, and that is
# the call the proof makes: this hook judges only that call.
# shellcheck disable=SC2016 # expanded by the stub when it runs
printf '#!/bin/sh\n[ "$#" -eq 1 ] || { cat >/dev/null; exit 0; }\nexec /bin/sh "$(dirname "$0")/worker-mise-edit-guard.real.sh" "$1"\n' \
  >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
launch_oldeh --mise-task-edit
[ "$l_rc" -eq 0 ] || fail "c9l: a mise-only proof must call the hook as the profile does, with no name-set argument (exit $l_rc: $(cat "$tmp/c9l7.err"))"
# A hook that refuses every write proves nothing about the names: the plain
# file is the control.
cat >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"x"}}'
EOF
launch_oldeh --lefthook-edit
oldeh_refused "a hook that refuses a plain file too" "refused a plain file outside the worktree"
# Exit 2 with nothing on stdout is what a shell error gives under dash: the
# hook is named broken, not a refusal of the plain file.
printf '#!/bin/sh\ncat >/dev/null\nexit 2\n' >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
launch_oldeh --lefthook-edit
oldeh_refused "a hook that exits 2 with no output" "exited 2 on a plain file with nothing on stdout"
# A syntax error exits 2 under dash and bash alike; its stderr is named.
printf '#!/bin/sh\ncat >/dev/null\nif then fi\n' >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
launch_oldeh --lefthook-edit
oldeh_refused "a hook that dies on a shell error" "exited 2 on a plain file with nothing on stdout"
grep -qF "(its stderr: " "$tmp/c9l7.err" || fail "c9l: a broken hook's refusal must carry its stderr: $(cat "$tmp/c9l7.err")"
# Exit 2 with something on stdout refused the plain file.
printf '#!/bin/sh\ncat >/dev/null\necho refused\nexit 2\n' >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
launch_oldeh --lefthook-edit
oldeh_refused "a hook that refuses a plain file with exit 2 and output" "refused a plain file outside the worktree"
# Only the single line of hook JSON, with exit 0, counts as a refusal.
cat >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh" <<'EOF'
#!/bin/sh
p=$(cat)
case $p in
  *plain.txt*) exit 0 ;;
esac
printf '%s\n' 'debug: judging' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"x"}}'
EOF
launch_oldeh --lefthook-edit
oldeh_refused "a hook whose refusal is not one line of hook JSON" "does not judge the opted-in names (failed: lefthook)"
cat >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh" <<'EOF'
#!/bin/sh
p=$(cat)
case $p in
  *plain.txt*) exit 0 ;;
esac
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"x"}}'
exit 1
EOF
launch_oldeh --lefthook-edit
oldeh_refused "a hook whose refusal exits non-zero" "does not judge the opted-in names (failed: lefthook)"
rm -f "$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
launch_oldeh --lefthook-edit
oldeh_refused "a missing file-tool hook" "did not run or is broken (exit"
echo "ok: c9l lefthook config opt-in: per-launch profile, recorded for recover, composes with the mise opt-in, refused elsewhere"

assert_nothing_left_running

echo "all fleet-streamjson opt-in tests passed"
