#!/bin/bash
# Tests for scripts/main-ci-state.sh — whether a repository's main is red
# (universal-binary REQ-B1.8): the newest decided push run of the ci workflow
# on main decides, and a red main names its run and each failed job.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-main-ci-state.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-main-ci-state.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' HUP INT TERM

tab=$(printf '\t')
S1=1111111111111111111111111111111111111111
S2=2222222222222222222222222222222222222222

# A gh stand-in serving fixture workflow runs and jobs. It ignores the query
# filters, as a proxy might, so the script's own selection is what is tested.
stub="$tmp/bin"
mkdir -p "$stub" "$tmp/gh"
cat >"$stub/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GH_FIXTURE_DIR/calls"
[ -z "${GH_FIXTURE_FAIL:-}" ] || exit 1
[ "$1" = api ] || exit 1
shift
pages=1
[ "$1" != --paginate ] || { pages=all; shift; }
case $1 in
  repos/*/actions/workflows/*/runs\?*)
    [ -z "${GH_FIXTURE_RUNS_FAIL:-}" ] || exit 1
    cat "$GH_FIXTURE_DIR/runs.json" ;;
  repos/*/actions/workflows\?per_page=100) cat "$GH_FIXTURE_DIR/workflows.json" || exit 1 ;;
  repos/*/actions/runs/*/jobs\?per_page=100)
    id=${1%/jobs*}; id=${id##*/}
    [ -z "${GH_FIXTURE_JOBS_FAIL:-}" ] || exit 1
    # A run with no jobs fixture is one whose jobs all passed.
    [ -f "$GH_FIXTURE_DIR/jobs-$id.json" ] || { printf '{"jobs":[{"name":"check","conclusion":"success","steps":[]}]}\n'; exit 0; }
    cat "$GH_FIXTURE_DIR/jobs-$id.json" || exit 1
    if [ "$pages" = all ] && [ -f "$GH_FIXTURE_DIR/jobs-$id-2.json" ]; then cat "$GH_FIXTURE_DIR/jobs-$id-2.json"; fi ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$stub/gh"
PATH="$stub:$PATH"
GH_FIXTURE_DIR="$tmp/gh"
export PATH GH_FIXTURE_DIR

run_json() { # run_json <id> <conclusion> <created> [<event> [<branch> [<status> [<attempt>]]]]
  printf '{"id":%s,"name":"ci","event":"%s","head_branch":"%s","status":"%s","conclusion":%s,"created_at":"%s","head_sha":"%s","run_attempt":%s}' \
    "$1" "${4:-push}" "${5:-main}" "${6:-completed}" "$2" "$3" "$S1" "${7:-1}"
}
runs() { # runs <run json>...: the runs list
  local out="" r
  for r in "$@"; do out="$out${out:+,}$r"; done
  printf '{"workflow_runs":[%s]}\n' "$out" >"$tmp/gh/runs.json"
}
state() {
  : >"$tmp/gh/calls"
  OUT=$(/bin/bash "$repo_root/scripts/main-ci-state.sh" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
expect_rc() {
  if [ "$RC" = "$2" ]; then ok "$1 (exit $2)"; else fail "$1: exit $RC, want $2; stdout: $OUT; stderr: $ERR"; fi
}
expect_eq() {
  if [ "$OUT" = "$2" ]; then ok "$1"; else fail "$1: got [$OUT], want [$2]"; fi
}
expect_err() {
  case $ERR in *"$2"*) ok "$1" ;; *) fail "$1: stderr lacks [$2]: $ERR" ;; esac
}

cat >"$tmp/gh/jobs-41.json" <<'EOF'
{"jobs":[
 {"name":"lint","conclusion":"success"},
 {"name":"macos-suite (shard 2/4)","conclusion":"failure"},
 {"name":"macos-smoke","conclusion":"timed_out"},
 {"name":"alpine-suite (shard 1/2)","conclusion":"cancelled"},
 {"name":"evil\u001b[2Jname\ttab","conclusion":"failure"},
 {"name":"core-smoke","conclusion":"skipped"}]}
EOF
# The second page of run 41's jobs, served only to a paginated read.
cat >"$tmp/gh/jobs-41-2.json" <<'EOF'
{"jobs":[{"name":"check","conclusion":"failure"}]}
EOF

# --- REQ-B1.8: a failed latest run makes main red, with its failed jobs -----
runs "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)" "$(run_json 40 '"success"' 2026-12-05T09:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: the latest completed main run failed" 4
expect_eq "REQ-B1.8: a red main names the run and each job that failed or timed out, every page of them, and not the jobs cancelled beside them" "red${tab}41${tab}failure${tab}$S1
failed${tab}macos-suite (shard 2/4)${tab}failure
failed${tab}macos-smoke${tab}timed_out
failed${tab}evil[2Jnametab${tab}failure
failed${tab}check${tab}failure"
if grep -q '^api repos/acme/widgets/actions/workflows/ci.yml/runs?branch=main&event=push&per_page=100$' "$tmp/gh/calls"; then
  ok "the read asks for main's push runs of ci.yml"
else
  fail "the runs read was not scoped: $(cat "$tmp/gh/calls")"
fi

# --- a later success turns main green ---------------------------------------
runs "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)" "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a later successful main run ends the red" 0
expect_eq "a green main names its run" "green${tab}42${tab}success${tab}$S1"

# A run a newer push superseded passes without its macOS jobs, marked by a step
# named `superseded`: like a cancelled run, it decides nothing.
marked_jobs() { # marked_jobs <run id> <step conclusion>
  printf '{"jobs":[{"name":"macos-suite","conclusion":"skipped","steps":[]},{"name":"check","conclusion":"success","steps":[{"name":"macOS results","conclusion":"success"},{"name":"superseded","conclusion":"%s"}]}]}\n' \
    "$2" >"$tmp/gh/jobs-$1.json"
}
marked_jobs 43 success
runs "$(run_json 44 null 2026-12-05T13:00:00Z push main in_progress)" "$(run_json 43 '"success"' 2026-12-05T12:00:00Z)" \
  "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
state --repo acme/widgets
expect_rc "a superseded run's success does not end a red main" 4
case $OUT in "red${tab}41${tab}"*) ok "the red run before a superseded one still decides" ;; *) fail "a superseded success hid the red run: $OUT" ;; esac
marked_jobs 45 success
runs "$(run_json 45 '"success"' 2026-12-05T12:30:00Z)" "$(run_json 43 '"success"' 2026-12-05T12:00:00Z)" \
  "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_eq "every superseded run is passed over, to the newest one that decides" "green${tab}42${tab}success${tab}$S1"
runs "$(run_json 43 '"success"' 2026-12-05T12:00:00Z)"
state --repo acme/widgets
expect_eq "superseded runs alone decide nothing" "none"
marked_jobs 43 skipped
runs "$(run_json 43 '"success"' 2026-12-05T12:00:00Z)" "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
state --repo acme/widgets
expect_rc "a run whose superseded step was skipped decides, another skipped job or not" 0
printf '{"jobs":[{"name":"check","conclusion":"success"}]}\n' >"$tmp/gh/jobs-43.json"
state --repo acme/widgets
expect_rc "a run whose jobs list no steps decides" 0
printf '{"jobs":[{"name":"lint","conclusion":"success","steps":[]}]}\n' >"$tmp/gh/jobs-43.json"
printf '{"jobs":[{"name":"check","conclusion":"success","steps":[{"name":"superseded","conclusion":"success"}]}]}\n' >"$tmp/gh/jobs-43-2.json"
state --repo acme/widgets
expect_rc "the superseded mark is found on a later page of jobs" 4
rm -f "$tmp/gh/jobs-43-2.json"
GH_FIXTURE_JOBS_FAIL=1 state --repo acme/widgets
expect_rc "a success whose jobs cannot be read is not taken for green" 1
printf 'not json\n' >"$tmp/gh/jobs-43.json"
state --repo acme/widgets
expect_rc "a success whose jobs are malformed is not taken for green" 1

# The newest decided run decides, whatever order the forge lists them in.
runs "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "the newest run decides, listed last" 0

# Newest is by creation time, then by id: neither the id alone nor the
# listing order decides.
runs "$(run_json 99 '"failure"' 2026-12-05T10:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "a run created later decides over a higher id created earlier" 0
printf '{"jobs":[]}\n' >"$tmp/gh/jobs-52.json"
runs "$(run_json 52 '"failure"' 2026-12-05T11:00:00Z)" "$(run_json 51 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "of two runs created in the same second the higher id decides" 4

# --- a timeout or a startup failure is red; undecided conclusions decide nothing
printf '{"jobs":[]}\n' >"$tmp/gh/jobs-60.json"
runs "$(run_json 60 '"startup_failure"' 2026-12-05T12:30:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a run that failed to start makes main red" 4
expect_eq "it names the run" "red${tab}60${tab}startup_failure${tab}$S1"
printf '{"jobs":[]}\n' >"$tmp/gh/jobs-43.json"
runs "$(run_json 43 '"timed_out"' 2026-12-05T12:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a run that timed out makes main red" 4
expect_eq "a red run with no failed job still names the run" "red${tab}43${tab}timed_out${tab}$S1"
# A job past its timeout can end as cancelled, so where no job failed or timed
# out the cancelled ones are the ones to name.
printf '{"jobs":[{"name":"lint","conclusion":"success"}]}\n{"jobs":[{"name":"macos-suite (shard 1/4)","conclusion":"cancelled"}]}\n' >"$tmp/gh/jobs-43.json"
state --repo acme/widgets
expect_eq "a red run with no failed job names its cancelled ones" "red${tab}43${tab}timed_out${tab}$S1
failed${tab}macos-suite (shard 1/4)${tab}cancelled"

runs "$(run_json 45 '"cancelled"' 2026-12-05T14:00:00Z)" "$(run_json 44 '"skipped"' 2026-12-05T13:00:00Z)" \
  "$(run_json 43 '"timed_out"' 2026-12-05T12:00:00Z)"
state --repo acme/widgets
expect_rc "a cancelled or skipped run does not end the red" 4
runs "$(run_json 45 '"cancelled"' 2026-12-05T14:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "a cancelled run does not start one" 0

# --- only main's own completed push runs count ------------------------------
runs "$(run_json 48 '"failure"' 2026-12-05T17:00:00Z pull_request)" "$(run_json 47 '"failure"' 2026-12-05T16:00:00Z push feature)" \
  "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "a pull-request run, another branch's run and a run in progress decide nothing" 0
expect_eq "the last decided main run stands" "green${tab}42${tab}success${tab}$S1"

# --- a run being run again leaves main undecided ----------------------------
# A re-run takes its run out of the completed ones, so the run before it would
# otherwise decide: a failed run under re-run would read as a green main.
runs "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress 2)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: the newest run being run again decides nothing yet" 5
expect_eq "it names the run being run again" "rerunning${tab}46${tab}$S1"
runs "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress 2)" "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
state --repo acme/widgets
expect_rc "a run being run again over an older red run is undecided, not red" 5
expect_eq "it names no job of the older run" "rerunning${tab}46${tab}$S1"
runs "$(run_json 46 null 2026-12-05T15:00:00Z push main queued 3)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "a queued re-run is undecided too" 5
# A re-run that ends without deciding replaced its run's earlier result, so
# the run before it must not decide either.
runs "$(run_json 46 '"cancelled"' 2026-12-05T15:00:00Z push main completed 2)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a re-run that ended cancelled leaves main undecided, not green" 5
expect_eq "it names the run that was run again" "rerunning${tab}46${tab}$S1"
printf '{"jobs":[]}\n' >"$tmp/gh/jobs-46.json"
runs "$(run_json 46 '"failure"' 2026-12-05T15:00:00Z push main completed 2)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "a re-run that ended in failure decides" 4
runs "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress 2)"
state --repo acme/widgets
expect_rc "a run being run again with no decided run behind it is undecided" 5
runs "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress 1)"
state --repo acme/widgets
expect_rc "a first attempt in progress with no decided run behind it decides nothing" 0
expect_eq "it is no decided run" "none"
runs "$(run_json 47 '"success"' 2026-12-05T16:00:00Z)" "$(run_json 46 null 2026-12-05T15:00:00Z push main in_progress 2)"
state --repo acme/widgets
expect_rc "a re-run older than a decided run decides nothing" 0
expect_eq "the newer decided run stands" "green${tab}47${tab}success${tab}$S1"

runs
state --repo acme/widgets
expect_rc "a repository with no decided main run is not red" 0
expect_eq "it reads none" "none"

# --- the workflow, the branch and the repository ----------------------------
runs "$(run_json 50 '"success"' 2026-12-05T18:00:00Z push trunk)"
state --workflow build.yml --branch trunk
expect_rc "another workflow and branch" 0
if grep -q '^api repos/{owner}/{repo}/actions/workflows/build.yml/runs?branch=trunk&' "$tmp/gh/calls"; then
  ok "with no --repo the read names the checkout's own repository"
else
  fail "the default repository read: $(cat "$tmp/gh/calls")"
fi

# --- an unreadable state is never taken for green ---------------------------
runs "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
GH_FIXTURE_FAIL=1 state --repo acme/widgets
expect_rc "a failed runs read" 1
expect_eq "prints no state" ""
expect_err "names what could not be read" "cannot be read"
# A runs read that fails is the forge's answer for a workflow the repository
# does not have; only the repository's own list of workflows tells that from
# an outage.
printf '{"workflows":[{"path":".github/workflows/lint.yml"}]}\n' >"$tmp/gh/workflows.json"
GH_FIXTURE_RUNS_FAIL=1 state --repo acme/widgets
expect_rc "a repository with no such workflow" 0
expect_eq "is reported absent" "absent"
printf '{"workflows":[{"path":".github/workflows/lint.yml"}]}\n{"workflows":[{"path":".github/workflows/ci.yml"}]}\n' >"$tmp/gh/workflows.json"
GH_FIXTURE_RUNS_FAIL=1 state --repo acme/widgets
expect_rc "a failed runs read of a workflow the repository lists, on any page" 1
expect_eq "a listed workflow is never reported absent" ""
printf '{"message":"Not Found"}\n' >"$tmp/gh/workflows.json"
GH_FIXTURE_RUNS_FAIL=1 state --repo acme/widgets
expect_rc "a failed runs read with a malformed workflow list" 1
expect_eq "a malformed workflow list is never reported absent" ""
rm -f "$tmp/gh/workflows.json"
GH_FIXTURE_RUNS_FAIL=1 state --repo acme/widgets
expect_rc "a failed runs read with an unreadable workflow list" 1
expect_eq "an unreadable workflow list is never reported absent" ""
: >"$tmp/gh/workflows.json"
GH_FIXTURE_RUNS_FAIL=1 state --repo acme/widgets
expect_rc "a failed runs read with an empty workflow list answer" 1
expect_eq "a list with no page read is never reported absent" ""
rm -f "$tmp/gh/workflows.json"
GH_FIXTURE_JOBS_FAIL=1 state --repo acme/widgets
expect_rc "a red run whose jobs cannot be read" 1
expect_eq "prints no partial state" ""
printf 'not json\n' >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a malformed runs answer" 1
printf '{"workflow_runs":[{"id":"12a","event":"push","head_branch":"main","status":"completed","conclusion":"failure","created_at":"2026-12-05T10:00:00Z","head_sha":"%s"}]}\n' "$S2" >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a malformed run id" 1
printf '{"workflow_runs":[{"id":12,"event":"push","head_branch":"main","status":"completed","conclusion":"failure","created_at":"2026-12-05T10:00:00Z","head_sha":"XYZ"}]}\n' >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a malformed head" 1
# A head is a whole commit id: a truncated or numeric one is no green.
printf '{"workflow_runs":[{"id":12,"event":"push","head_branch":"main","status":"completed","conclusion":"success","created_at":"2026-12-05T10:00:00Z","head_sha":"abc1234"}]}\n' >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a truncated head" 1
expect_eq "a truncated head prints no green" ""
printf '{"workflow_runs":[{"id":12,"event":"push","head_branch":"main","status":"completed","conclusion":"success","created_at":"2026-12-05T10:00:00Z","head_sha":1234567}]}\n' >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a numeric head" 1
printf '{"workflow_runs":[{"id":12,"event":"push","head_branch":"main","status":"completed","conclusion":"success","created_at":"2026-12-05T10:00:00Z","head_sha":"%s%s"}]}\n' "$S1" "${S1%????????????????}" >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a 64-character head is a commit id too" 0
printf '{"workflow_runs":[{"id":12,"event":"push","head_branch":"main","status":"completed","conclusion":"success","created_at":"2026-12-05T10:00:00Z","head_sha":"%s:"}]}\n' "${S1%?}" >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a 40-character head with a colon" 1
expect_eq "a head with a colon prints no green" ""

# --- usage -------------------------------------------------------------------
for bad in "--repo acme" "--repo a/b/c" "--repo -x/y" "--repo a/" "--repo a/." "--repo ../x" "--repo x/.." "--repo ./x" "--workflow a/b" "--workflow a?b" \
  "--workflow .." "--workflow ." "--workflow -x" "--branch a&b" "--branch -x" "--branch ." "--branch .." "--branch a/./b" "--branch a/../b" "--branch" "extra"; do
  # shellcheck disable=SC2086 # the words of one bad invocation
  state $bad
  expect_rc "usage: $bad" 2
done
state --help
expect_rc "--help" 0
case $OUT in *"Exit codes"*) ok "--help prints the contract" ;; *) fail "--help: $OUT" ;; esac

if [ "$failures" -ne 0 ]; then
  echo "test-main-ci-state: $failures failure(s)" >&2
  exit 1
fi
echo "test-main-ci-state: all passed"
