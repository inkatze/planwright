#!/bin/bash
# Tests for the repository's one named suite command at the worker command
# guard (worker-permission-ergonomics REQ-A1.20, D-41): the session recorder
# declares the line /execute-task starts, and the guard judges it as any other
# declared check command, the `deny` block first. The rows run in the corpus
# sandbox (tests/lib/worker-guard-corpus.sh) with records the real recorder
# writes, and the started line is built from the skill's own text.
set -u
unset CDPATH
# shellcheck source=tests/lib/core-shims.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/core-shims.sh"
for v in $(inherited_planwright_names) $(compgen -e | grep '^CLAUDE_'); do
  unset "$v"
done
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-corpus.sh
. "$REPO_ROOT/tests/lib/worker-guard-corpus.sh"

corpus_sandbox "$SANDBOX/box" "$REPO_ROOT" || {
  echo "FAIL: could not build the corpus sandbox" >&2
  exit 1
}
WT=$CORPUS_WORKTREE
STATE=$CORPUS_BOX/state
GIT_ISO=("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1")
# The installed copies lie in no git checkout, as a plugin cache does.
CACHE=$(mktemp -d /tmp/worker-command-guard-suite.XXXXXX) || exit 1
trap 'rm -rf "$SANDBOX" "$CACHE"' EXIT
CACHE=$(cd "$CACHE" && pwd -P)
INST=$CACHE/pw-1.0.0
OTHER=$CACHE/pw-1.0.1
mkdir -p "$INST" "$OTHER"
cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/config" "$INST/"
cp -R "$REPO_ROOT/scripts" "$OTHER/"
stage_shell_bodies "$INST" || exit 1

under() {
  HOOK_ENV=("${GIT_ISO[@]}" "PLANWRIGHT_ROOT=$INST" "PLANWRIGHT_WORKER_SESSION_RECORD=$1")
}
declare_line() {
  local f=$STATE/$1.record
  {
    cat "$STATE/record.1"
    printf 'check_commands=%s\n' "$2"
  } >"$f"
  printf '%s\n' "$f"
}
# The two overlay files of the repository's primary checkout and of the
# worker's own worktree.
PRIMARY_LAYER=$CORPUS_BOX/main/.claude/planwright.yml
OWN_LAYER=$WT/.claude/planwright.yml
mkdir -p "${PRIMARY_LAYER%/*}" "${OWN_LAYER%/*}"
RUN_ENV=(env "${GIT_ISO[@]}" "HOME=$CORPUS_BOX/home" "PLANWRIGHT_ROOT=$INST"
  "PLANWRIGHT_FLEET_STATE_DIR=$STATE/fleet" "PLANWRIGHT_ADOPTER_OVERLAY=$CORPUS_BOX/no-adopter")
# launch <full_suite_command value or empty>: set the value at the primary
# checkout and record the worktree as a launcher does, leaving the record's
# path in REC.
launch() {
  local f
  printf 'worker_stack_checks: false\n' >"$PRIMARY_LAYER"
  [ -z "$1" ] || printf 'full_suite_command: %s\n' "$1" >>"$PRIMARY_LAYER"
  f=$("${RUN_ENV[@]}" /bin/sh "$INST/scripts/worker-session-record.sh" write "$WT" \
    --quiet 3>"$STATE/warn" 2>"$STATE/err") || f=''
  REC=$STATE/launched.record
  cp "$f" "$REC" || fail "fixture: no record was written ($(cat "$STATE/err"))"
}
declared() { sed -n 's/^check_commands=//p' "$REC"; }
# reader: what the skill's step reads, from the worktree.
reader() { (cd "$WT" && "${RUN_ENV[@]}" /bin/sh "$INST/scripts/full-suite-command.sh" 2>"$STATE/reader.err"); }

# The line /execute-task gives, from its own text: the installed scripts by
# their literal paths, a run id, and the command in place.
# shellcheck disable=SC2016 # the backquotes are the skill's markup
SHAPE=$(tr '\n' ' ' <"$REPO_ROOT/skills/execute-task/SKILL.md" \
  | sed -n 's/.*`\(scripts\/detached-run\.sh start -- scripts\/full-suite-run\.sh --run <run> -- <command>\)`.*/\1/p')
[ -n "$SHAPE" ] || fail "the skill no longer spells the start line"
SKILL_TEXT=$(tr -s '\n ' '  ' <"$REPO_ROOT/skills/execute-task/SKILL.md")
# shellcheck disable=SC2016 # the backquotes are the skill's markup
case $SKILL_TEXT in
  *'`scripts/full-suite-command.sh`'"'s stdout; if empty, whatever its exit, the most comprehensive guard"*'the printed words unchanged, else `bash <file>`, the derived command'*)
    pass "the skill starts the printed words, or the derived command's saved file"
    ;;
  *) fail "the skill starts the printed words, or the derived command's saved file" ;;
esac
# started <root> <command>
started() {
  printf '%s\n' "$SHAPE" | sed -e "s|scripts/|$1/scripts/|g" -e 's|<run>|000123|' -e "s|<command>|$2|"
}
LINE=$(started "$INST" "make check")
SAVED=$(started "$INST" "bash $CORPUS_SCRATCH/ci.abc123")
DECL="$INST/scripts/detached-run.sh start -- $INST/scripts/full-suite-run.sh --run <int> -- make check"

echo "### the start line and the status read, before anything is declared"
under "$STATE/record.1"
assert_defer "with nothing declared, the start line defers" "$LINE" Bash "$WT"
assert_allow "with nothing declared, a run's status reads unprompted" \
  "$INST/scripts/detached-run.sh status $CORPUS_SCRATCH/detached-run.abc123" Bash "$WT"
under "$(declare_line probe "$DECL")"
assert_allow "a declared start line is approved" "$LINE" Bash "$WT"

echo "### the option empty: every line is judged as before"
launch ''
if [ -z "$(declared)" ]; then
  pass "the record gains no declaration"
else
  fail "the record gains no declaration (got: $(declared))"
fi
if [ -z "$(reader)" ] && [ ! -s "$STATE/reader.err" ]; then
  pass "the skill's reading call prints nothing"
else
  fail "the skill's reading call prints nothing ($(cat "$STATE/reader.err"))"
fi
under "$REC"
assert_allow "the skill's reading call runs unprompted" "$INST/scripts/full-suite-command.sh" Bash "$WT"
assert_defer "the start line of a named command defers" "$LINE" Bash "$WT"
assert_defer "the start line of a saved file defers" "$SAVED" Bash "$WT"
assert_defer "the start line of a mise command defers" "$(started "$INST" "mise run check")" Bash "$WT"

echo "### the option set: the one line, and no other"
launch 'make check'
KEPT=$STATE/kept.record
cp "$REC" "$KEPT"
if [ "$(declared)" = "$DECL" ]; then
  pass "the record declares the one line"
else
  fail "the record declares the one line (got: $(declared); $(cat "$STATE/warn"))"
fi
under "$KEPT"
assert_allow "the skill's line around the printed command is approved" "$(started "$INST" "$(reader)")" Bash "$WT"
assert_allow "a run's status reads unprompted" \
  "$INST/scripts/detached-run.sh status $CORPUS_SCRATCH/detached-run.abc123" Bash "$WT"
assert_defer "another command" "$(started "$INST" "make lint")" Bash "$WT"
assert_defer "a saved file" "$SAVED" Bash "$WT"
assert_defer "one more word" "$LINE extra" Bash "$WT"
assert_defer "one word short" "${LINE% check}" Bash "$WT"
assert_defer "no run id" "${LINE/ --run 000123/}" Bash "$WT"
assert_defer "a run id that is no number" "${LINE/000123/abc}" Bash "$WT"
assert_defer "another installed version's paths" "$(started "$OTHER" "make check")" Bash "$WT"
assert_defer "a second command that defers alone" "$LINE && rm -rf build" Bash "$WT"
assert_defer "the named command alone" "make check" Bash "$WT"

echo "### the record alone decides, read once at launch"
printf 'full_suite_command: make lint\n' >"$OWN_LAYER"
launch 'make check'
if cmp -s "$REC" "$KEPT"; then
  pass "a value in the worktree leaves the record as it was"
else
  fail "a value in the worktree leaves the record as it was (got: $(declared))"
fi
under "$REC"
assert_defer "a value in the worktree approves nothing" "$(started "$INST" "make lint")" Bash "$WT"
rm -f "$OWN_LAYER"
printf 'worker_stack_checks: false\nfull_suite_command: make lint\n' >"$PRIMARY_LAYER"
under "$KEPT"
CHANGED=$(reader)
[ "$CHANGED" = "make lint" ] || fail "fixture: the reader did not print the changed value (got: $CHANGED)"
assert_defer "a value changed after launch approves nothing new" "$(started "$INST" "$CHANGED")" Bash "$WT"
assert_allow "the launched line still stands" "$LINE" Bash "$WT"
# The reader's word limit is the guard's, less the words before the command.
LONG=w
for i in $(seq 2 25); do LONG="$LONG w$i"; done
launch "$LONG"
under "$REC"
assert_allow "a command at the reader's word limit is approved" "$(started "$INST" "$LONG")" Bash "$WT"
launch 'make <word>'
under "$REC"
assert_defer "with an unusable value, the saved file's line defers" "$SAVED" Bash "$WT"
assert_defer "with an unusable value, a line that would fit it defers" "$LINE" Bash "$WT"

echo "### a mise command keeps the verdict it has on its own"
launch 'mise run check'
under "$REC"
assert_allow "mise run check alone" "mise run check" Bash "$WT"
assert_allow "mise run check as the suite" "$(started "$INST" "mise run check")" Bash "$WT"
launch 'mise run --cd sub check'
under "$REC"
assert_defer "mise with a directory option alone" "mise run --cd sub check" Bash "$WT"
assert_defer "mise with a directory option as the suite" "$(started "$INST" "mise run --cd sub check")" Bash "$WT"

echo "### a started suite shares its command with no act"
# acting <name> <declarations>: the own-branch record with these declarations.
acting() {
  {
    cat "$STATE/record.2"
    printf 'check_commands=%s\n' "$2"
  } >"$STATE/$1.record"
  printf '%s\n' "$STATE/$1.record"
}
under "$(acting acts "make check;$DECL")"
PUSH="git push origin $CORPUS_UNIT_BRANCH"
COMMIT="git commit -m wip"
assert_allow "the push alone" "$PUSH" Bash "$WT"
assert_allow "the commit alone" "$COMMIT" Bash "$WT"
assert_allow "a check that ends before the push" "make check && $PUSH" Bash "$WT"
assert_allow "the start line alone" "$LINE" Bash "$WT"
assert_defer "a started suite, then the push" "$LINE && $PUSH" Bash "$WT"
assert_defer "a started suite, then the commit" "$LINE && $COMMIT" Bash "$WT"
assert_defer "a started suite, then the commit and the push" "$LINE && $COMMIT && $PUSH" Bash "$WT"
STATUS="$INST/scripts/detached-run.sh status $CORPUS_SCRATCH/detached-run.abc123"
assert_allow "a started suite, then a run's status" "$LINE && $STATUS" Bash "$WT"
assert_allow "a started suite, then a read" "$LINE && git log -1" Bash "$WT"
assert_allow "a cd into the worktree, then the start" "cd $WT && $LINE" Bash "$WT"
assert_allow "a step-context export, then a step script" \
  "export PLANWRIGHT_STEP_POINT=pre-ci && $INST/scripts/step-record.sh new-run" Bash "$WT"
assert_defer "a step-context export, then the start" "export PLANWRIGHT_STEP_POINT=pre-ci && $LINE" Bash "$WT"
while IFS= read -r call; do
  name=${call%% *}
  assert_allow "alone: $name" "$INST/scripts/$call" Bash "$WT"
  assert_defer "a started suite, then $name" "$LINE && $INST/scripts/$call" Bash "$WT"
  assert_defer "$name, then the start" "$INST/scripts/$call && $LINE" Bash "$WT"
  assert_defer "a started suite, then $name through sh" "$LINE; sh $INST/scripts/$call" Bash "$WT"
done <<EOF
converge-sync-main.sh
worker-branch-sync.sh push --force-with-lease=$CORPUS_UNIT_BRANCH:0123456789012345678901234567890123456789 --force-if-includes
worker-branch-sync.sh reset origin/$CORPUS_UNIT_BRANCH
ready-flip.sh flip --flight
request-reviewer.sh --copilot 5
tasks-pr-sync.sh demo
step-record.sh new-run
resolve-steps.sh pre-ci
EOF

echo "### a declared line beside a started suite runs no script"
printf 'x\n' >"$WT/scripts/mine.sh"
printf 'x\n' >"$WT/scripts/MINE.SH"
printf 'x\n' >"$WT/build/job"
printf 'x\n' >"$WT/build/c:d"
printf 'x\n' >"$WT/build/detached-run.sh"
printf 'x\n' >"$WT/scripts/detached-run.sh"
under "$(acting beside "bash <path>;python3 <path>;python3 -m <word>;runit <path>;make <word>;$DECL")"
assert_allow "a check that names no file, then the start" "make check && $LINE" Bash "$WT"
assert_allow "the start, then a check that names no file" "$LINE && make check" Bash "$WT"
while IFS= read -r call; do
  assert_allow "alone: $call" "$call" Bash "$WT"
  assert_defer "a started suite, then $call" "$LINE && $call" Bash "$WT"
  assert_defer "$call, then the start" "$call && $LINE" Bash "$WT"
done <<EOF
bash scripts/ok.sh
bash scripts/mine.sh
bash scripts/MINE.SH
bash build/job
python3 build/job
python3 build/job:3
python3 -m job
runit build/job
make S=ready-flip.sh
make S=READY-FLIP.SH
make S=a:ready-flip.sh
make S=f
runit build/job:3
runit build/c:d
runit build/detached-run.sh
bash build/detached-run.sh
$INST/scripts/compute-route.sh -- git status
EOF

echo "### a declared line that starts a run through another program"
VIA="launchit $INST/scripts/detached-run.sh start -- make lint"
under "$(acting via "$VIA;runit <path> <word>;make <word>;$DECL")"
while IFS= read -r call; do
  name=${call//"$CACHE"/<cache>}
  assert_allow "alone: $name" "$call" Bash "$WT"
  assert_allow "with a check that names no file: $name" "make check && $call" Bash "$WT"
  assert_defer "with the commit: $name" "$call && $COMMIT" Bash "$WT"
  assert_defer "a started suite, then $name" "$LINE && $call" Bash "$WT"
  assert_defer "$name, then the start" "$call && $LINE" Bash "$WT"
done <<EOF
$VIA
runit build/detached-run.sh start
EOF

echo "### without a start, a declared line keeps its verdict"
under "$(acting nostart "mylint <path>;runit <path>;bash <path>;make <word>;$DECL")"
while IFS='|' read -r want call; do
  "assert_$want" "$call" "$call" Bash "$WT"
done <<EOF
allow|mkdir build/n && mylint scripts/ok.sh
allow|touch build/b; mylint scripts/ok.sh
allow|mylint scripts/ok.sh && rm build/a
allow|mkdir build/n && mylint f
allow|mylint scripts/ok.sh
allow|mylint scripts/mine.sh && make check
allow|runit build/job && $COMMIT
allow|make S=other.sh && $COMMIT
allow|bash scripts/ok.sh && $PUSH
allow|mylint scripts/detached-run.sh && bash scripts/ok.sh
allow|bash scripts/ok.sh && mylint scripts/detached-run.sh
allow|mylint scripts/detached-run.sh && $COMMIT
defer|bash build/job && $PUSH
defer|mylint ../x
defer|mylint .claude/planwright.yml
defer|otherlint scripts/ok.sh
EOF

echo "### of the session recorder's calls, only the path is read unprompted"
RECORDER=$INST/scripts/worker-session-record.sh
ln "$RECORDER" "$INST/scripts/linked.sh" || exit 1
under "$(acting recorder 'mise exec -- <word>...;make <word>')"
assert_allow "a declared line that names no recorder" "make S=other.sh" Bash "$WT"
assert_allow "the runner line with another program" "mise exec -- other-tool.sh write x" Bash "$WT"
assert_allow "path" "$RECORDER path $WT" Bash "$WT"
assert_allow "path through sh" "sh $RECORDER path $WT" Bash "$WT"
while IFS= read -r call; do
  name=${call//"$CACHE"/<cache>}
  assert_defer "asks: ${name//"$WT"/<worktree>}" "$call" Bash "$WT"
done <<EOF
$RECORDER
$RECORDER write $WT
$RECORDER write $WT --scratch
$RECORDER write $WT --mise-task-edit
$RECORDER write $WT --lefthook-edit
$RECORDER write $WT --root $OTHER
$RECORDER path $WT --root $OTHER
$RECORDER "\$VERB" $WT
sh $RECORDER write $WT
bash $RECORDER write $WT --root $OTHER
time $RECORDER write $WT
$INST/scripts/linked.sh write $WT
mise exec -- worker-session-record.sh write x
make S=worker-session-record.sh
EOF

echo "### a mix run beside a started suite"
MIX=$CORPUS_BOX/mix
mkdir -p "$MIX" "$STATE/mix.audit"
fixture_git init -q -b main "$MIX"
printf 'defmodule M.MixProject do\nend\n' >"$MIX/mix.exs"
fixture_git -C "$MIX" add -A && fixture_git -C "$MIX" commit -q -m base || exit 1
fixture_git -C "$MIX" update-ref refs/remotes/origin/main HEAD
fixture_git -C "$MIX" checkout -q -b planwright/demo/task-9
MIX=$(cd "$MIX" && pwd -P)
printf '%s\n' "policy=own-branch" "unit_branch=planwright/demo/task-9" "worktree_root=$MIX" "pr_base=origin/main" \
  "check_commands=$DECL" "audit_log_home=$(cd -P -- "$STATE/mix.audit" && pwd -P)" >"$STATE/mix.record"
under "$STATE/mix.record"
assert_allow "the start line in a mix worktree" "$LINE" Bash "$MIX"
assert_allow "mix format alone" "mix format" Bash "$MIX"
assert_defer "mix format, then the start" "mix format && $LINE" Bash "$MIX"
assert_defer "the start, then mix format" "$LINE && mix format" Bash "$MIX"

echo "### the profile's deny block is read first"
REAL_HOOK=$HOOK
DENIED=$SANDBOX/denied
mkdir -p "$DENIED"
cp -R "$GUARD_ROOT/scripts" "$GUARD_ROOT/config" "$DENIED/"
HOOK=$DENIED/scripts/worker-command-guard.sh
under "$KEPT"
assert_allow "the copied profile approves the line" "$LINE" Bash "$WT"
jq --arg r "Bash($INST/scripts/detached-run.sh start:*)" '.permissions.deny += [$r]' \
  "$GUARD_ROOT/config/worker-settings.json" >"$DENIED/config/worker-settings.json" \
  || fail "fixture: the profile with one more deny rule was not written"
assert_allow "the edited profile still approves what no rule matches" \
  "$INST/scripts/detached-run.sh status $CORPUS_SCRATCH/detached-run.abc123" Bash "$WT"
assert_defer "a deny rule matching the started line wins" "$LINE" Bash "$WT"
HOOK=$REAL_HOOK

finish_suite "worker-command-guard-full-suite"
