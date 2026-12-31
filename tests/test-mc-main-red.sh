#!/bin/bash
# Tests for scripts/mc-main-red.sh — the red-main alarm (universal-binary
# REQ-B1.8): a program repository whose main is red raises one main-red
# failure per failed run, naming the run and each failed job, and a green
# main raises nothing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-main-red.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-main-red.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' HUP INT TERM

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

tab=$(printf '\t')
S1=1111111111111111111111111111111111111111
reset_mc_fixture
mchome="$tmp/mchome"
# The program's repositories: two checkouts of acme/widgets (one slug, read
# once), one of acme/gears, one of acme/plain which has no ci workflow, one
# with no GitHub remote and one not cloned.
second="$tmp/second"
gears="$tmp/gears"
plain="$tmp/plain"
offforge="$tmp/offforge"
mkdir -p "$mchome" "$second" "$gears" "$plain" "$offforge"
for r in "$second" "$gears" "$plain" "$offforge"; do git -C "$r" init -q; done
git -C "$plain" remote add origin https://github.com/acme/plain.git
# Written in another case than the second checkout's: one repository, named
# in lower case everywhere it is read, printed and remembered.
git -C "$repo" remote add origin https://github.com/Acme/Widgets.git
git -C "$second" remote add origin git@github.com:acme/widgets.git
git -C "$gears" remote add origin https://github.com/acme/gears
git -C "$offforge" remote add origin https://example.test/acme/elsewhere.git
cat >"$tracked" <<EOF
mission_control_programs: [alpha]
program_alpha_repositories: [$repo, $second, $gears, $plain, $offforge, $tmp/not-cloned]
program_alpha_spec_root: $repo
program_alpha_home: $mchome
EOF

# A gh stand-in serving each repository's fixture runs, jobs and workflow list
# from a directory of its own, <owner>.<name>/, failing where it holds `fail`
# and for a read whose fixture is missing. acme/plain has only a workflow
# list, an empty one: the forge's answer for a repository with no ci workflow.
stub="$tmp/bin"
mkdir -p "$stub" "$tmp/gh/acme.widgets" "$tmp/gh/acme.gears" "$tmp/gh/acme.plain"
printf '{"workflows":[]}\n' >"$tmp/gh/acme.plain/workflows.json"
cat >"$stub/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GH_FIXTURE_DIR/calls"
[ "$1" = api ] || exit 1
shift
[ "$1" != --paginate ] || shift
d=${1#repos/}
owner=${d%%/*}
d=${d#*/}
dir="$GH_FIXTURE_DIR/$owner.${d%%/*}"
[ ! -f "$dir/fail" ] || exit 1
case $1 in
  repos/*/actions/workflows/*/runs\?*) cat "$dir/runs.json" ;;
  repos/*/actions/workflows\?per_page=100) cat "$dir/workflows.json" ;;
  repos/*/actions/runs/*/jobs\?per_page=100)
    id=${1%/jobs*}
    cat "$dir/jobs-${id##*/}.json"
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$stub/gh"
PATH="$stub:$PATH"
GH_FIXTURE_DIR="$tmp/gh"
export PATH GH_FIXTURE_DIR

main_run() { # main_run <owner.name> <id> <conclusion>: the repository's latest main run, a success with its passing `check` job
  printf '{"workflow_runs":[{"id":%s,"name":"ci","event":"push","head_branch":"main","status":"completed","conclusion":"%s","created_at":"2026-12-05T10:00:00Z","head_sha":"%s"}]}\n' \
    "$2" "$3" "$S1" >"$tmp/gh/$1/runs.json"
  [ "$3" != success ] || jobs "$1" "$2" "check:success"
}
jobs() { # jobs <owner.name> <id> <name:conclusion>...
  local dir=$1 id=$2 out="" j
  shift 2
  for j in "$@"; do out="$out${out:+,}{\"name\":\"${j%%:*}\",\"conclusion\":\"${j##*:}\"}"; done
  printf '{"jobs":[%s]}\n' "$out" >"$tmp/gh/$dir/jobs-$id.json"
}
watch() {
  : >"$tmp/gh/calls"
  mc_run mc-main-red.sh watch --program alpha
}
events() { mc_env /bin/bash "$repo_root/scripts/mc-event.sh" list --program alpha 2>"$tmp/events.err" | awk -F '\t' '$3 == "main-red"'; }
event_count() { events | wc -l | tr -d ' '; }
expect_events() { # expect_events <label> <count>
  local n
  n=$(event_count)
  if [ "$n" = "$2" ]; then ok "$1"; else fail "$1: $n main-red event(s), want $2: $(events)"; fi
}
runtime="$fleet/mission-control/alpha"

# --- REQ-B1.8: a green main prints and raises nothing -----------------------
main_run acme.widgets 40 success
main_run acme.gears 70 success
watch
expect_rc "a green main" 0
expect_eq "REQ-B1.8: a green main prints nothing" ""
expect_events "a green main raises no event" 0
if [ "$(grep -c 'repos/acme/widgets/actions/workflows/ci.yml/runs' "$tmp/gh/calls")" = 1 ]; then
  ok "a repository listed through two checkouts is read once"
else
  fail "the widgets read count: $(grep -c . "$tmp/gh/calls") call(s): $(tr '\n' '|' <"$tmp/gh/calls")"
fi
# Every read is of one of the three repositories cloned here from GitHub.
if grep -v '^api repos/acme/widgets/\|^api repos/acme/gears/\|^api repos/acme/plain/\|^api --paginate repos/acme/widgets/\|^api --paginate repos/acme/gears/\|^api --paginate repos/acme/plain/' "$tmp/gh/calls" | grep -q .; then
  fail "a repository off GitHub or not cloned was read: $(tr '\n' '|' <"$tmp/gh/calls")"
else
  ok "a repository with no GitHub remote or not cloned is skipped"
fi
# The pass above exited 0 though acme/plain's runs read failed: its workflow
# list settled that it has no ci workflow, which is no failed read.
if grep -q '^api --paginate repos/acme/plain/actions/workflows?per_page=100$' "$tmp/gh/calls" \
  && [ "$(grep -c 'repos/acme/plain/' "$tmp/gh/calls")" = 2 ]; then
  ok "a repository with no ci workflow is settled by its workflow list, in two reads"
else
  fail "the plain workflow list read is missing: $(tr '\n' '|' <"$tmp/gh/calls")"
fi
if grep -q '^api repos/acme/gears/actions/workflows/ci.yml/runs' "$tmp/gh/calls"; then
  ok "each repository cloned here from GitHub is read"
else
  fail "the gears read is missing: $(tr '\n' '|' <"$tmp/gh/calls")"
fi

# --- REQ-B1.8: a red main names the run and each failed job -----------------
main_run acme.widgets 41 failure
jobs acme.widgets 41 "lint:success" "macos-suite (shard 2/4):failure" "macos-smoke:timed_out" "core-smoke:skipped"
watch
expect_rc "a red main" 0
expect_eq "REQ-B1.8: a failed main run prints the run id and each failed job" "red${tab}acme/widgets${tab}41${tab}failure
failed${tab}acme/widgets${tab}41${tab}macos-suite (shard 2/4)
failed${tab}acme/widgets${tab}41${tab}macos-smoke"
expect_events "a red main raises one event" 1
ev=$(events)
case $ev in
  *"${tab}main-red${tab}acme:widgets:main${tab}"*) ok "the event's subject is the repository's main" ;;
  *) fail "the event's subject: $ev" ;;
esac
for needle in "main of acme/widgets is red" "run 41" "failure" "1111111" "https://github.com/acme/widgets/actions/runs/41" \
  "launch the fix before any new pull-request work" "green pull requests keep merging" "macos-suite (shard 2/4)" "macos-smoke"; do
  case $ev in
    *"$needle"*) ok "the event names: $needle" ;;
    *) fail "the event lacks '$needle': $ev" ;;
  esac
done

# --- one event per failed run -----------------------------------------------
watch
expect_rc "a repeat pass over the same red run" 0
expect_eq "a repeat pass prints nothing" ""
expect_events "a repeat pass raises nothing more" 1

main_run acme.widgets 42 timed_out
jobs acme.widgets 42
watch
expect_eq "a new failing run while red is raised again, with no failed job to name" "red${tab}acme/widgets${tab}42${tab}timed_out"
expect_events "the new run's event" 2

# --- an unreadable repository never reads as green, nor re-announces --------
: >"$tmp/gh/acme.widgets/fail"
main_run acme.gears 71 failure
jobs acme.gears 71 "check:failure"
watch
expect_rc "a repository whose state cannot be read" 1
expect_err "the unreadable repository is named" "acme/widgets"
expect_eq "the readable repository is still reported" "red${tab}acme/gears${tab}71${tab}failure
failed${tab}acme/gears${tab}71${tab}check"
expect_events "the other repository's red is raised" 3
rm -f "$tmp/gh/acme.widgets/fail"
watch
expect_rc "the read comes back" 0
expect_eq "a red run announced before the outage is not announced again" ""
expect_events "no event after the outage" 3

# A success whose jobs cannot be read may be one a newer push superseded, so it
# is a failed read, and the red run before it stays remembered.
main_run acme.widgets 47 success
rm -f "$tmp/gh/acme.widgets/jobs-47.json"
watch
expect_rc "a green run whose jobs cannot be read" 1
expect_err "the repository of the unread jobs is named" "acme/widgets"
main_run acme.widgets 42 timed_out
watch
expect_eq "a green run that could not be read forgets no red run" ""
expect_events "no event after the unread jobs" 3

# --- green forgets the run, so a red after it is raised again ---------------
main_run acme.widgets 43 success
main_run acme.gears 72 success
watch
expect_eq "back to green prints nothing" ""
if [ -s "$runtime/main-red.seen" ]; then
  fail "a green main kept its seen runs: $(tr '\n' '|' <"$runtime/main-red.seen")"
else
  ok "a green main forgets the runs it announced"
fi
main_run acme.widgets 42 timed_out
watch
expect_eq "a red after a green is raised again" "red${tab}acme/widgets${tab}42${tab}timed_out"
expect_events "its event" 4

# --- the instruction survives a long job list -------------------------------
main_run acme.widgets 44 failure
set --
i=0
while [ "$i" -lt 60 ]; do
  set -- "$@" "a-long-job-name-number-$i:failure"
  i=$((i + 1))
done
jobs acme.widgets 44 "$@"
watch
expect_out "every failed job is printed" "failed${tab}acme/widgets${tab}44${tab}a-long-job-name-number-59"
ev=$(events | tail -n 1)
case $ev in
  *"launch the fix before any new pull-request work"*"a-long-job-name-number-0"*) ok "the instruction comes before the job list, so the cut never drops it" ;;
  *) fail "the long event: $ev" ;;
esac

# --- a failed run being run again is neither green nor new -------------------
printf '{"workflow_runs":[{"id":44,"name":"ci","event":"push","head_branch":"main","status":"in_progress","conclusion":null,"created_at":"2026-12-05T10:00:00Z","head_sha":"%s","run_attempt":2}]}\n' \
  "$S1" >"$tmp/gh/acme.widgets/runs.json"
before=$(event_count)
watch
expect_rc "a red run being run again" 0
expect_eq "it prints nothing" ""
if grep -q "^acme/widgets${tab}44\$" "$runtime/main-red.seen"; then
  ok "the run stays remembered while it is run again"
else
  fail "the re-run forgot its run: $(tr '\n' '|' <"$runtime/main-red.seen")"
fi
main_run acme.widgets 44 failure
watch
expect_eq "the same run failing again is not raised twice" ""
expect_events "no event for the re-run" "$before"
# A run being run again that was never raised raises nothing either.
printf '{"workflow_runs":[{"id":46,"name":"ci","event":"push","head_branch":"main","status":"in_progress","conclusion":null,"created_at":"2026-12-05T11:00:00Z","head_sha":"%s","run_attempt":2}]}\n' \
  "$S1" >"$tmp/gh/acme.widgets/runs.json"
watch
expect_rc "a run being run again that was never raised" 0
expect_eq "it prints nothing either" ""
expect_events "no event for a run not yet decided" "$before"
if grep -q "^acme/widgets${tab}46\$" "$runtime/main-red.seen"; then
  fail "an undecided run was recorded as raised: $(tr '\n' '|' <"$runtime/main-red.seen")"
else
  ok "an undecided run is not recorded as raised"
fi

# --- a refused event is tried again ------------------------------------------
main_run acme.widgets 45 failure
jobs acme.widgets 45 "check:failure"
store="$fleet/attention/mission-control/alpha/events"
chmod a-w "$store"
if [ ! -w "$store" ]; then
  watch
  chmod u+w "$store"
  expect_rc "a refused event" 1
  expect_no_out "a refused event prints no red row" "red${tab}acme/widgets${tab}45"
  watch
  expect_out "the next pass raises it" "red${tab}acme/widgets${tab}45${tab}failure"
else
  chmod u+w "$store"
  echo "skip: a refused event (the mode does not deny writes here)"
fi

# --- the runner's bare run, and the program ---------------------------------
main_run acme.widgets 46 failure
jobs acme.widgets 46 "check:failure"
OUT=$(mc_env env PLANWRIGHT_MC_PROGRAM=alpha /bin/bash "$repo_root/scripts/mc-main-red.sh" 2>"$tmp/stderr")
RC=$?
ERR=$(cat "$tmp/stderr")
expect_rc "a run with no arguments under the runner" 0
expect_out "it watches the runner's program" "red${tab}acme/widgets${tab}46${tab}failure"
mc_run mc-main-red.sh watch --program beta
expect_rc "a program that is not configured" 3
mc_run mc-main-red.sh
expect_rc "no arguments and no program" 2
mc_run mc-main-red.sh watch --program
expect_rc "--program with no value" 2
mc_run mc-main-red.sh sweep --program alpha
expect_rc "an unknown verb" 2
mc_run mc-main-red.sh --help
expect_rc "--help" 0
expect_out "--help prints the contract" "Exit codes"

# --- the shared slug helper ---------------------------------------------------
slug() { # slug <url>: mc_github_slug's answer for a checkout with that origin
  git -C "$offforge" remote set-url origin "$1"
  OUT=$(prog=t script_dir="$repo_root/scripts" /bin/bash -c '. "$script_dir/echo-safety.sh" && . "$script_dir/mc-lib.sh" && mc_github_slug "$1"' _ "$offforge" 2>"$tmp/stderr")
  RC=$?
}
slug https://user@github.com/acme/widgets/
expect_eq "mc_github_slug reads an https remote" "acme/widgets"
slug ssh://git@github.com:22/acme/widgets.git
expect_eq "mc_github_slug reads an ssh url" "acme/widgets"
slug https://example.test/acme/widgets.git
expect_rc "a remote off GitHub has no slug" 1
git -C "$offforge" remote remove origin
OUT=$(prog=t script_dir="$repo_root/scripts" /bin/bash -c '. "$script_dir/echo-safety.sh" && . "$script_dir/mc-lib.sh" && mc_github_slug "$1"' _ "$offforge" 2>"$tmp/stderr")
RC=$?
expect_rc "a checkout with no origin has no slug" 1

if [ "$failures" -ne 0 ]; then
  echo "test-mc-main-red: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-main-red: all passed"
