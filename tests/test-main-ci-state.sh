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
  repos/*/actions/workflows/*/runs\?*) cat "$GH_FIXTURE_DIR/runs.json" ;;
  repos/*/actions/runs/*/jobs\?per_page=100)
    id=${1%/jobs*}; id=${id##*/}
    [ -z "${GH_FIXTURE_JOBS_FAIL:-}" ] || exit 1
    cat "$GH_FIXTURE_DIR/jobs-$id.json" || exit 1
    if [ "$pages" = all ] && [ -f "$GH_FIXTURE_DIR/jobs-$id-2.json" ]; then cat "$GH_FIXTURE_DIR/jobs-$id-2.json"; fi ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$stub/gh"
PATH="$stub:$PATH"
GH_FIXTURE_DIR="$tmp/gh"
export PATH GH_FIXTURE_DIR

run_json() { # run_json <id> <conclusion> <created> [<event> [<branch> [<status>]]]
  printf '{"id":%s,"name":"ci","event":"%s","head_branch":"%s","status":"%s","conclusion":%s,"created_at":"%s","head_sha":"%s"}' \
    "$1" "${4:-push}" "${5:-main}" "${6:-completed}" "$2" "$3" "$S1"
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
expect_eq "REQ-B1.8: a red main names the run and each failed job, every page of them" "red${tab}41${tab}failure${tab}$S1
failed${tab}macos-suite (shard 2/4)${tab}failure
failed${tab}macos-smoke${tab}timed_out
failed${tab}evil[2Jnametab${tab}failure
failed${tab}check${tab}failure"
if grep -q '^api repos/acme/widgets/actions/workflows/ci.yml/runs?branch=main&event=push&status=completed&per_page=100$' "$tmp/gh/calls"; then
  ok "the read asks for main's completed push runs of ci.yml"
else
  fail "the runs read was not scoped: $(cat "$tmp/gh/calls")"
fi

# --- a later success turns main green ---------------------------------------
runs "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)" "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a later successful main run ends the red" 0
expect_eq "a green main names its run" "green${tab}42${tab}success${tab}$S1"
if grep -q '/jobs' "$tmp/gh/calls"; then fail "a green main read a run's jobs"; else ok "a green main reads no jobs"; fi

# The newest decided run decides, whatever order the forge lists them in.
runs "$(run_json 41 '"failure"' 2026-12-05T10:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "the newest run decides, listed last" 0

# --- a timeout is red; undecided conclusions decide nothing -----------------
printf '{"jobs":[]}\n' >"$tmp/gh/jobs-43.json"
runs "$(run_json 43 '"timed_out"' 2026-12-05T12:00:00Z)" "$(run_json 42 '"success"' 2026-12-05T11:00:00Z)"
state --repo acme/widgets
expect_rc "REQ-B1.8: a run that timed out makes main red" 4
expect_eq "a red run with no failed job still names the run" "red${tab}43${tab}timed_out${tab}$S1"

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
GH_FIXTURE_JOBS_FAIL=1 state --repo acme/widgets
expect_rc "a red run whose jobs cannot be read" 1
expect_eq "prints no partial state" ""
printf 'not json\n' >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a malformed runs answer" 1
printf '{"workflow_runs":[{"id":"12a","event":"push","head_branch":"main","status":"completed","conclusion":"failure","created_at":"2026-12-05T10:00:00Z","head_sha":"%s"}]}\n' "$S2" >"$tmp/gh/runs.json"
state --repo acme/widgets
expect_rc "a malformed run id" 1

# --- usage -------------------------------------------------------------------
for bad in "--repo acme" "--repo a/b/c" "--repo -x/y" "--workflow a/b" "--workflow a?b" "--branch a&b" "--branch" "extra"; do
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
