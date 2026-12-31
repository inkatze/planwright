#!/bin/bash
# Tests for scripts/mc-readiness.sh: the collector over the forge and the step
# records, and the watcher (mission-control REQ-D1.8; D-25, D-26).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-readiness-collect.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
# Fixture git calls must reach the fixture repositories, never one an
# inherited selector (a git hook's GIT_DIR, say) points at.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

# shellcheck source=tests/lib/mc-readiness-fixture.sh
. "$here/lib/mc-readiness-fixture.sh"
# The judgment checks below need the replaced, stale and other-PR ones too.
# shellcheck disable=SC2034 # read by the fixture
all_judgments=1
# shellcheck source=tests/lib/mc-readiness-collect-fixture.sh
. "$here/lib/mc-readiness-collect-fixture.sh"

# ---------------------------------------------------------------------------
# collect: the forge read, the step records and the guard, at the head. The
# gh stub runs the script's own jq programs over fixture JSON.
# ---------------------------------------------------------------------------

# The worktree is a worker's: its own git configuration must run nothing
# while its step records are read.
printf '#!/bin/sh\nprintf ran >"%s/fsmonitor-ran"\n' "$tmp" >"$tmp/bin/fsmon"
chmod +x "$tmp/bin/fsmon"
git -C "$repo" config core.fsmonitor "$tmp/bin/fsmon"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected"
expect_rc "collect" 0
if [ ! -e "$tmp/fsmonitor-ran" ]; then ok "the worktree's fsmonitor never runs during collect"; else fail "collect ran the worktree's fsmonitor"; fi
git -C "$repo" ls-files >/dev/null 2>&1
if [ -e "$tmp/fsmonitor-ran" ]; then ok "and the fixture's fsmonitor does run for a plain git read"; else fail "the fsmonitor fixture never fires, so the check above proves nothing"; fi
git -C "$repo" config --unset core.fsmonitor
c=$(cat "$tmp/collected" 2>/dev/null)
has "the evidence carries its format" "# format: 1"
has "REQ-D1.8: the head is the forge's" "head${tab}$head"
has "REQ-D1.8: each check context is read on its own" "check${tab}build${tab}SUCCESS"
has "an empty conclusion reads its state" "check${tab}deploy${tab}PENDING"
n_wl=$(printf '%s\n' "$c" | grep -c "^check${tab}window-lock${tab}FAILURE$")
if [ "$n_wl" -eq 1 ]; then ok "only the release-window lock is left out: a window-lock from another workflow still counts"; else fail "expected one window-lock context, got $n_wl"; fi
has "the red release-window lock is named for the operator to bypass" "bypass${tab}window-lock${tab}FAILURE"
n_by=$(printf '%s\n' "$c" | grep -c "^bypass${tab}")
if [ "$n_by" -eq 1 ]; then ok "only the left-out base-state check is named for bypass"; else fail "expected one bypass line, got $n_by"; fi
has "only the latest run of a check counts" "check${tab}title${tab}SUCCESS"
n_title=$(printf '%s\n' "$c" | grep -c "^check${tab}title${tab}")
if [ "$n_title" -eq 2 ]; then ok "one line per check context: the same name in another workflow is its own context"; else fail "expected two title contexts, got $n_title"; fi
if printf '%s\n' "$c" | grep -q "^check${tab}title${tab}FAILURE$"; then
  # The other workflow's own failure is the only FAILURE title line allowed.
  if [ "$(printf '%s\n' "$c" | grep -c "^check${tab}title${tab}FAILURE$")" -eq 1 ]; then
    ok "a superseded run is dropped, another workflow's run kept"
  else
    fail "a superseded title run was collected"
  fi
else
  fail "another workflow's title context was dropped"
fi
has "a queued re-run, its start the zero time gh reports, is the latest" "check${tab}rerun${tab}PENDING"
hasnt "and the run it supersedes is dropped" "check${tab}rerun${tab}SUCCESS"
has "the body is read line by line" "bodyline${tab}Adds the thing."
has "labels are read" "label${tab}ui"
hasnt "a person's pull request from this repository, without the label, has no PR-Agent opt-out" "optout${tab}pr-agent"
if grep 'pr view' "$tmp/gh.calls" | grep 'statusCheckRollup' | grep 'labels' | grep 'author' | grep -q 'isCrossRepository'; then
  ok "the pull request read asks for the fields the opt-out is judged from"
else
  fail "the pull request read leaves out labels, author or isCrossRepository"
fi
# The opt-out is the pull request's own part of the PR-Agent job condition,
# not the part that reads the event: the skip-pr-agent label (any case, as
# Actions compares), a dependabot author in each spelling gh gives, or a head
# from another repository.
# One collect run proves the row reaches the evidence; the shared rule's cases
# run straight through jq, a full collect each being slow.
cp "$tmp/pr.json" "$tmp/pr.json.base"
jq '.labels += [{"name": "skip-pr-agent"}]' "$tmp/pr.json.base" >"$tmp/pr.json"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-optout"
if [ "$RC" = 0 ] && grep -q "^optout${tab}pr-agent$" "$tmp/collected-optout"; then
  ok "a pull request with the opt-out carries the optout row"
else
  fail "the opt-out did not reach the evidence (exit $RC)"
fi
cp "$tmp/pr.json.base" "$tmp/pr.json"
optout_prog="[] as \$base_state | $(cat "$repo_root/scripts/check-runs.jq") pr_agent_optout"
optout_case() { # optout_case <label> <jq edit of pr.json> <want: true|false>
  got=$(jq "$2" "$tmp/pr.json.base" | jq "$optout_prog")
  if [ "$got" = "$3" ]; then ok "opt-out: $1"; else fail "opt-out: $1: wanted $3, got $got"; fi
}
optout_case "the label in another case" '.labels += [{"name": "Skip-PR-Agent"}]' true
optout_case "a dependabot author as gh pr view names it" '.author = {"login": "app/dependabot", "is_bot": true}' true
optout_case "a dependabot author as REST names it" '.author = {"login": "dependabot[bot]", "is_bot": true}' true
optout_case "a head from another repository" '.isCrossRepository = true' true
optout_case "a person whose login reads dependabot" '.author = {"login": "dependabot", "is_bot": false}' false
optout_case "another bot" '.author = {"login": "app/renovate", "is_bot": true}' false
optout_case "another label" '.labels += [{"name": "documentation"}]' false
optout_case "no author or repository fields at all" 'del(.author, .isCrossRepository)' false
# Any other label leaves a skipped PR-Agent run, which never supersedes a
# review of the head that succeeded; every other latest-run rule is unchanged.
latest_prog="[] as \$base_state | $(cat "$repo_root/scripts/check-runs.jq") latest_check_runs"
latest_case() { # latest_case <label> <want> <name> <conclusion>@<minute>... : the runs of one check, in rollup order
  local label=$1 want=$2 name=$3 rows="" r got
  shift 3
  for r in "$@"; do
    rows="$rows${rows:+,}{\"name\":\"$name\",\"workflowName\":\"${LATEST_WF-PR-Agent}\",\"status\":\"COMPLETED\",\"conclusion\":\"${r%@*}\",\"startedAt\":\"2026-11-30T21:${r#*@}:00Z\"}"
  done
  got=$(printf '[%s]' "$rows" | jq -r "$latest_prog | map(.conclusion) | join(\",\")")
  if [ "$got" = "$want" ]; then ok "latest run: $label"; else fail "latest run: $label: wanted $want, got $got"; fi
}
latest_case "a successful review outlives a later skip" SUCCESS PR-Agent SUCCESS@01 SKIPPED@05
latest_case "and any number of later skips" SUCCESS PR-Agent SUCCESS@01 SKIPPED@05 SKIPPED@09
latest_case "and a skip started in its own minute" SUCCESS PR-Agent SUCCESS@01 SKIPPED@01
latest_case "a neutral review too" NEUTRAL PR-Agent NEUTRAL@01 SKIPPED@05
latest_case "a later review still supersedes an earlier skip" SUCCESS PR-Agent SKIPPED@01 SUCCESS@05
latest_case "a lone skip is kept, for the opt-out" SKIPPED PR-Agent SKIPPED@01 SKIPPED@05
latest_case "a skip still supersedes a failed review, for the opt-out" SKIPPED PR-Agent FAILURE@01 SKIPPED@05
latest_case "a skip still supersedes a cancelled review" SKIPPED PR-Agent CANCELLED@01 SKIPPED@05
latest_case "an earlier success behind a failure brings nothing back" SKIPPED PR-Agent SUCCESS@01 FAILURE@03 SKIPPED@05
latest_case "a failure after a success and a skip is the latest" FAILURE PR-Agent SUCCESS@01 SKIPPED@03 FAILURE@05
latest_case "a cancelled review after a success is the latest" CANCELLED PR-Agent SUCCESS@01 CANCELLED@05
latest_case "another check's skip supersedes its success as before" SKIPPED lint SUCCESS@01 SKIPPED@05
latest_case "a name that only starts like PR-Agent is another check" SKIPPED PR-Agents SUCCESS@01 SKIPPED@05
latest_case "a name that only contains PR-Agent is another check" SKIPPED "Other PR-Agent" SUCCESS@01 SKIPPED@05
latest_case "a suffixed PR-Agent name is the review too" SUCCESS "PR-Agent x" SUCCESS@01 SKIPPED@05
latest_case "a failure listed before an earlier success is still the latest review" SKIPPED PR-Agent FAILURE@03 SUCCESS@01 SKIPPED@05
got=$(printf '%s' '[{"name":"PR-Agent","workflowName":"PR-Agent","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T21:01:00Z"},{"name":"PR-Agent","workflowName":"PR-Agent","status":"IN_PROGRESS","conclusion":"","startedAt":"2026-11-30T21:02:00Z"},{"name":"PR-Agent","workflowName":"PR-Agent","status":"COMPLETED","conclusion":"SKIPPED","startedAt":"2026-11-30T21:05:00Z"}]' | jq -r "$latest_prog | map(.status) | join(\",\")")
if [ "$got" = IN_PROGRESS ]; then ok "latest run: a review still running outranks a later skip"; else fail "latest run: a review still running outranks a later skip: got $got"; fi
LATEST_WF='' latest_case "runs naming no workflow are each their own check" SUCCESS,SKIPPED PR-Agent SUCCESS@01 SKIPPED@05
jq '.statusCheckRollup += [
  {"__typename": "CheckRun", "name": "PR-Agent", "workflowName": "PR-Agent", "status": "COMPLETED", "conclusion": "SUCCESS", "startedAt": "2026-11-30T21:00:00Z"},
  {"__typename": "CheckRun", "name": "PR-Agent", "workflowName": "PR-Agent", "status": "COMPLETED", "conclusion": "SKIPPED", "startedAt": "2026-11-30T21:30:00Z"}]' "$tmp/pr.json.base" >"$tmp/pr.json"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-skip"
got=$(grep "^check${tab}PR-Agent${tab}" "$tmp/collected-skip")
if [ "$RC" = 0 ] && [ "$got" = "check${tab}PR-Agent${tab}SUCCESS" ]; then
  ok "another label's skipped run after a successful review is collected as the review"
else
  fail "another label's skipped run after a successful review was collected as '$got' (exit $RC)"
fi
cp "$tmp/pr.json.base" "$tmp/pr.json"
has "paths are read" "path${tab}src/app.c"
has "a resolved bot thread is an answered finding" "finding${tab}cubic-dev-ai${tab}t1${tab}answered"
has "a bot thread the author alone replied to is unanswered" "finding${tab}cubic-dev-ai${tab}t2${tab}unanswered"
has "a bot thread another person replied to is answered" "finding${tab}copilot[bot]${tab}t3${tab}answered"
hasnt "a person's thread is no finding" "finding${tab}alice"
has "a person's open thread is collected" "thread${tab}t4${tab}open"
has "a reply with no author is no answer" "finding${tab}cubic-dev-ai${tab}t5${tab}unanswered"
hasnt "the head stood still, so no head guard fails" "guard${tab}head"
has "REQ-D1.8: the recorded cadence step is collected" "step${tab}polish${tab}applied${tab}$head"
has "the configured cadence is audited at the head" "cadence${tab}audited${tab}$head"
hasnt "and the recorded cadence leaves no gap" "cadence${tab}gap"
has "a corrected judgment at the head stands" "evidence${tab}screenshot${tab}shots/home.png${tab}$head${tab}ok"
hasnt "the judgment it replaced does not" "shots/home.png${tab}$head${tab}error"
hasnt "evidence at another head is left out" "shots/stale.png"
hasnt "evidence of another pull request is left out" "shots/other-pr.png"
has "D-25: the ready-flip guard is composed" "guard${tab}ready-guard${tab}"
hasnt "and it ran, its own verdict collected" "the guard did not run"
has "the repository is named for the conditions" "repo${tab}acme/web"
has "the draft state is read" "state${tab}ready"
has "the ready flip time is read" "flip${tab}2026-11-18T00:42:21Z"
has "a check carries its workflow run's creation time" "born${tab}build${tab}2026-11-18T00:42:23Z"
has "a queued check, whose own start is the zero time, still does" "born${tab}rerun${tab}2026-11-18T00:42:24Z"
hasnt "the run reference is only a join key" "runref"
has "the PR-Agent workflow's run marker is read" "botmark${tab}github-actions[bot]${tab}4475.3${tab}$head${tab}success${tab}2026-11-18T01:00:00Z"
has "a person's run marker is read, for the walk to refuse" "botmark${tab}alice${tab}9.1${tab}$head${tab}success"
has "a marker at another head is read" "botmark${tab}github-actions[bot]${tab}5.1${tab}$H${tab}success"
hasnt "a comment that only quotes a marker is none" "${tab}6.1${tab}"
hasnt "a marker whose run id does not parse is none" "${tab}x.1${tab}"
has "the run attempt a workflow marker at the head names is read" "botattempt${tab}4475.3${tab}PR-Agent${tab}2026-11-18T00:50:00Z${tab}SUCCESS${tab}issue_comment"
has "an attempt still running reads its status" "botattempt${tab}4476.1${tab}PR-Agent${tab}2026-11-18T00:55:00Z${tab}IN_PROGRESS"
hasnt "a person's marker never leads to an attempt read" "botattempt${tab}9.1"
if grep -q 'actions/runs/9/attempts' "$tmp/gh.calls"; then fail "a person's marker led to an attempt read"; else ok "and no such read is made"; fi
hasnt "a marker at another head leads to no attempt read" "botattempt${tab}5.1"
if grep -q 'pulls/7/files' "$tmp/gh.calls"; then fail "a pull request with no rename had its REST file list read"; else ok "the REST file list is read only for a rename or copy"; fi
# scripts/bot-review.sh parses the marker line the PR-Agent workflow writes, which
# the fixture comments above copy; a change to the workflow's line must reach both.
# shellcheck disable=SC2016 # the workflow's literal shell text
if grep -qF 'marker="<!-- pr-agent-run: id=$GITHUB_RUN_ID.$GITHUB_RUN_ATTEMPT head=$HEAD_SHA status=$STATUS -->"' "$repo_root/.github/workflows/pr-agent.yml"; then
  ok "the PR-Agent workflow writes the marker line scripts/bot-review.sh parses"
else
  fail "the PR-Agent workflow's marker line changed: update scripts/bot-review.sh and this fixture"
fi
if grep -q 'pr ready' "$tmp/gh.calls" 2>/dev/null; then fail "a flip was attempted"; else ok "nothing flips a pull request"; fi
mkdir -p "$repo/.github/workflows"
printf 'jobs:\n  macos-suite:\n    needs: plan\n  macos-smoke:\n    needs: plan\n' >"$repo/.github/workflows/ci.yml"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-mac"
expect_rc "collect over a worktree whose CI has the macOS jobs" 0
c=$(cat "$tmp/collected-mac" 2>/dev/null)
hasnt "a worktree whose CI has the macOS jobs states no macOS requirement (they run on main only)" "require${tab}macos"
rm -f "$repo/.github/workflows/ci.yml"
hasnt "a worktree whose CI has no PR-Agent workflow states no bot-review requirement" "require${tab}pr-agent"
printf 'jobs:\n  review:\n    env:\n      PR_AGENT_IMAGE: pragent/pr-agent@sha256:0\n' >"$repo/.github/workflows/pr-agent.yml"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-pa"
expect_rc "collect over a worktree that runs PR-Agent" 0
c=$(cat "$tmp/collected-pa" 2>/dev/null)
has "a repository running PR-Agent requires its run on a ready pull request" "require${tab}pr-agent"
: >"$tmp/no-cond"
mc_run mc-readiness.sh walk --evidence "$tmp/collected-pa" --conditions "$tmp/no-cond"
expect_no_out "a collected re-run marker at the head meets the bot-review condition" "fail${tab}bot-review"
mv "$tmp/comments.json" "$tmp/comments.json.keep"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-nomark"
expect_rc "collect when the comments cannot be read" 0
c=$(cat "$tmp/collected-nomark" 2>/dev/null)
hasnt "a failed comment read leaves no marker" "botmark${tab}"
mc_run mc-readiness.sh walk --evidence "$tmp/collected-nomark" --conditions "$tmp/no-cond"
expect_out "and the walk refuses the bot review" "fail${tab}bot-review${tab}no PR-Agent run at"
mv "$tmp/comments.json.keep" "$tmp/comments.json"
mv "$tmp/attempt-4475-3.json" "$tmp/attempt-4475-3.json.keep"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-noatt"
expect_rc "collect when one run attempt cannot be read" 0
c=$(cat "$tmp/collected-noatt" 2>/dev/null)
hasnt "a failed attempt read leaves no attempt row" "botattempt${tab}4475.3"
has "and the other attempts are still read" "botattempt${tab}4476.1${tab}PR-Agent"
has "and its marker is still collected" "botmark${tab}github-actions[bot]${tab}4475.3${tab}"
mv "$tmp/attempt-4475-3.json.keep" "$tmp/attempt-4475-3.json"
printf '# jobs:\n#   image: pragent/pr-agent@sha256:0\njobs: {}\n' >"$repo/.github/workflows/pr-agent.yml"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-pa"
c=$(cat "$tmp/collected-pa" 2>/dev/null)
hasnt "a workflow naming the PR-Agent image only in a comment states no bot-review requirement" "require${tab}pr-agent"

# cubic's reviews: one of the head and one of another head count, a refusal in
# the summary, a review with no summary and a person's review in cubic's shape
# do not (scripts/cubic-review.jq). The run markers are kept out, so only
# cubic's review can meet the bot-review condition.
printf 'jobs:\n  review:\n    env:\n      PR_AGENT_IMAGE: pragent/pr-agent@sha256:0\n' >"$repo/.github/workflows/pr-agent.yml"
mv "$tmp/comments.json" "$tmp/comments.json.keep"
cs='<!-- cubic:review-summary:start -->'
ce='<!-- cubic:review-summary:end -->'
cat >"$tmp/reviews.json" <<EOF
[{"user": {"login": "cubic-dev-ai[bot]"}, "commit_id": "$head", "body": "$cs\n**0 issues found across 2 files.**\n$ce\n\n<sub>You are at 91% of the monthly reviewed-line limit.</sub>"},
 {"user": {"login": "cubic-dev-ai[bot]"}, "commit_id": "$H", "body": "$cs\n**2 issues found across 3 files.**\n$ce"},
 {"user": {"login": "cubic-dev-ai[bot]"}, "commit_id": "$head", "body": "$cs\n**cubic reached this workspace's review limit.**\n$ce"},
 {"user": {"login": "cubic-dev-ai[bot]"}, "commit_id": "$head", "body": ""},
 {"user": {"login": "alice"}, "commit_id": "$head", "body": "$cs\n**0 issues found.**\n$ce"}]
EOF
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-cubic"
expect_rc "collect over a pull request cubic reviewed" 0
c=$(cat "$tmp/collected-cubic" 2>/dev/null)
if grep -q 'repos/acme/web/pulls/7/reviews' "$tmp/gh.calls"; then ok "the pull request's reviews are read"; else fail "no review read: $(cat "$tmp/gh.calls")"; fi
has "cubic's review of the head is collected" "cubicreview${tab}$head"
has "and its review of another head, for the walk to judge" "cubicreview${tab}$H"
n_cr=$(printf '%s\n' "$c" | grep -c "^cubicreview${tab}")
if [ "$n_cr" -eq 2 ]; then ok "a refusal, a review with no summary and a person's review are not collected"; else fail "expected two cubicreview rows, got $n_cr"; fi
mc_run mc-readiness.sh walk --evidence "$tmp/collected-cubic" --conditions "$tmp/no-cond"
expect_no_out "cubic's collected review of the head meets the bot-review condition" "fail${tab}bot-review"
mv "$tmp/reviews.json" "$tmp/reviews.json.keep"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-nocubic"
expect_rc "collect when the reviews cannot be read" 0
c=$(cat "$tmp/collected-nocubic" 2>/dev/null)
hasnt "a failed review read leaves no cubic row" "cubicreview${tab}"
mc_run mc-readiness.sh walk --evidence "$tmp/collected-nocubic" --conditions "$tmp/no-cond"
expect_out "and the walk asks for the PR-Agent run" "fail${tab}bot-review${tab}no PR-Agent run at"
rm -f "$tmp/reviews.json.keep"
mv "$tmp/comments.json.keep" "$tmp/comments.json"
rm -f "$repo/.github/workflows/pr-agent.yml"

# A superseded run: two ci runs on the head, the older one cancelled by the
# newer, whose jobs start after it. The cancelled one's other jobs are
# superseded by the live run's same-name checks, but its matrix jobs are
# reported under their unexpanded names, which no shard name replaces. Once a
# later run of the same workflow on the head passed one of its shards, that
# cancellation is no flip condition; a cancelled run with no passing
# successor still is, and nothing but such a cancellation is ever dropped.
mv "$tmp/pr.json" "$tmp/pr.json.keep"
superseded_pr() { # superseded_pr <rollup entries>: the pull request read with that rollup
  printf '{"headRefOid": "%s", "labels": [], "files": [{"path": "src/app.c"}], "changedFiles": 1, "body": "", "isDraft": false, "statusCheckRollup": [%s]}\n' \
    "$head" "$1" >"$tmp/pr.json"
}
# ci_check_run <run id> <name> <conclusion> [<started>] [<workflow>] [<status>]:
# one check run of that workflow run, by default a finished ci one. Run 601 is
# the cancelled run; any other run is its successor, whose jobs start later, as
# on GitHub.
ci_check_run() {
  local started=${4:-2026-11-26T10:34:15Z}
  [ -n "${4:-}" ] || [ "$1" != 601 ] || started=2026-11-26T10:34:05Z
  printf '{"__typename": "CheckRun", "name": "%s", "workflowName": "%s", "status": "%s", "conclusion": "%s", "startedAt": "%s", "detailsUrl": "https://github.com/acme/web/actions/runs/%s/job/1"}' \
    "$2" "${5:-ci}" "${6:-COMPLETED}" "$3" "$started" "$1"
}
collect_superseded() { # collect_superseded <label> <out name>: collect over the rollup superseded_pr wrote, loading it into c
  PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/$2"
  expect_rc "$1" 0
  c=$(cat "$tmp/$2" 2>/dev/null)
}
# shellcheck disable=SC2016 # GitHub's unexpanded matrix name, verbatim
placeholder='test (shard ${{ matrix.shard }}/${{ strategy.job-total }})'
cancelled_run="$(ci_check_run 601 lint CANCELLED), $(ci_check_run 601 "$placeholder" CANCELLED), $(ci_check_run 601 check CANCELLED)"
live_run="$(ci_check_run 780 lint SUCCESS), $(ci_check_run 780 'test (shard 1/2)' SUCCESS), $(ci_check_run 780 'test (shard 2/2)' SUCCESS), $(ci_check_run 780 check SUCCESS)"
superseded_pr "$cancelled_run, $live_run"
collect_superseded "collect over a head with a superseded ci run" collected-superseded
hasnt "a run superseded by a passing one on the head leaves no cancelled check" "${tab}CANCELLED"
has "and the passing run's check is what is judged" "check${tab}check${tab}SUCCESS"
hasnt "the fixture's file list is whole" "truncated${tab}files"
mc_run mc-readiness.sh walk --evidence "$tmp/collected-superseded" --conditions "$tmp/no-cond"
expect_out "and the walk runs over it" "${tab}$head"
expect_no_out "and raises no failed check for it" "fail${tab}check${tab}"
superseded_pr "$cancelled_run"
collect_superseded "collect over a head with a lone cancelled run" collected-lone
has "a cancelled run with no passing successor still counts" "check${tab}check${tab}CANCELLED"
mc_run mc-readiness.sh walk --evidence "$tmp/collected-lone" --conditions "$tmp/no-cond"
expect_out "and the walk names its cancelled check" "fail${tab}check${tab}check is CANCELLED"
superseded_pr "$(ci_check_run 601 "$placeholder" CANCELLED), $(ci_check_run 780 'test (shard 1/2)' FAILURE), $(ci_check_run 780 check FAILURE)"
collect_superseded "collect over a head whose successor failed the job" collected-redsucc
has "a successor's failed job supersedes nothing" "check${tab}${placeholder}${tab}CANCELLED"
# The bypass rows follow the latest-run rule too: a window-lock cancelled and
# then passed by a later run is not named as a check the operator bypasses.
superseded_pr "$(ci_check_run 780 window-lock SUCCESS '' release-window), $(ci_check_run 601 window-lock CANCELLED '' release-window), $live_run"
collect_superseded "collect over a head with a window-lock passed after its cancellation" collected-lock
hasnt "a window-lock passed after its cancellation is not named for bypass" "bypass${tab}window-lock"
superseded_pr "$(ci_check_run 780 window-lock FAILURE '' release-window), $(ci_check_run 781 window-lock SUCCESS '' release-window), $live_run"
collect_superseded "collect over a head with two window-lock runs started together" collected-locktie
has "a tie in start names the window-lock run that did not pass for bypass" "bypass${tab}window-lock${tab}FAILURE"
superseded_pr "$(ci_check_run 781 window-lock SUCCESS '' release-window), $(ci_check_run 780 window-lock FAILURE '' release-window), $live_run"
collect_superseded "collect over the same tie listed the other way round" collected-locktie2
has "and listing order does not change which one is named" "bypass${tab}window-lock${tab}FAILURE"
# A rollup of 100 entries or more is whole only when the forge's count of the
# head's entries matches it: gh pages the rollup past 100 on current releases
# and stops at 100 on older ones. A whole one is judged like any other (its
# superseded placeholder dropped); one the count does not match, or that has
# no count, is marked truncated, which the walk refuses, and its rows are
# still collected: the unfinished and not-red verdicts judge by rows
# alone, and would read no rows as nothing wrong. Run 111 is one the
# fixture's run list names, so its checks get born rows.
rollup_total() { # rollup_total <count>|none: the forge's count for the next collect
  if [ "$1" = none ]; then rm -f "$tmp/rollup-total"; else
    printf '{"data": {"repository": {"object": {"statusCheckRollup": {"contexts": {"totalCount": %s}}}}}}\n' "$1" >"$tmp/rollup-total"
  fi
}
one_short="$(ci_check_run 111 window-lock FAILURE '' release-window), $(ci_check_run 111 red FAILURE), $(ci_check_run 601 "$placeholder" CANCELLED), $(ci_check_run 780 'test (shard 1/2)' SUCCESS)"
one_short="$one_short, $(ci_check_run 111 slow '' '' ci IN_PROGRESS)"
for i in $(seq 1 94); do one_short="$one_short, $(ci_check_run 111 "c$i" SUCCESS)"; done
at_cap="$one_short, $(ci_check_run 111 c95 SUCCESS)"
for size in short capped over partial uncounted; do
  case $size in
    short) superseded_pr "$one_short" && rollup_total none ;;
    capped) superseded_pr "$at_cap" && rollup_total 100 ;;
    over) superseded_pr "$at_cap, $(ci_check_run 111 c96 SUCCESS)" && rollup_total 101 ;;
    partial) superseded_pr "$at_cap" && rollup_total 150 ;;
    uncounted) superseded_pr "$at_cap" && rollup_total none ;;
  esac
  collect_superseded "collect over a rollup at the 100-entry boundary ($size)" "collected-$size"
  case $size in
    short | capped | over)
      hasnt "a rollup read whole is not truncated ($size)" "truncated${tab}checks"
      hasnt "and its superseded placeholder is dropped ($size)" "check${tab}${placeholder}${tab}"
      ;;
    partial | uncounted)
      has "a rollup not read whole is marked truncated ($size)" "truncated${tab}checks"
      ;;
  esac
  has "its checks are collected ($size)" "check${tab}c1${tab}SUCCESS"
  has "its base-state check is named for bypass ($size)" "bypass${tab}window-lock${tab}FAILURE"
  has "its checks carry their run's creation time ($size)" "born${tab}c1${tab}"
  mc_run mc-readiness.sh unfinished --evidence "$tmp/collected-$size"
  expect_rc "a running check is unfinished ($size)" 4
  expect_out "and named ($size)" "fail${tab}check${tab}slow is PENDING"
  mc_run mc-readiness.sh not-red --evidence "$tmp/collected-$size"
  expect_rc "a red check is red ($size)" 4
  expect_out "and named as red ($size)" "fail${tab}check${tab}red is FAILURE"
  mc_run mc-readiness.sh walk --evidence "$tmp/collected-$size" --conditions "$tmp/no-cond"
  expect_out "the walk runs over it ($size)" "not-ready${tab}$head"
  expect_no_out "and never says the head has no checks ($size)" "no individual check context"
  case $size in
    short | capped | over) expect_no_out "nor that the read was capped ($size)" "fail${tab}truncated${tab}the checks read" ;;
    partial | uncounted) expect_out "and names the read not shown whole ($size)" "fail${tab}truncated${tab}the checks read could not be shown whole" ;;
  esac
done
rollup_total none
# A head re-run four times: 120 entries, every check's latest run last. Whole
# by the forge's count, only the latest run of each check is judged, so the
# earlier failures and cancellations leave no row; a latest run red past entry
# 100 is still found.
reruns() { # reruns <conclusion of c29's last run>
  local r i out='' c
  for r in 1 2 3 4; do
    for i in $(seq 0 29); do
      case $r in 1 | 3) c=FAILURE ;; 2) c=CANCELLED ;; *) c=SUCCESS ;; esac
      [ "$r$i" != 429 ] || c=$1
      out="$out${out:+, }$(ci_check_run "90$r" "c$i" "$c" "2026-12-06T0$r:00:00Z")"
    done
  done
  printf '%s' "$out"
}
superseded_pr "$(reruns SUCCESS)" && rollup_total 120
collect_superseded "collect over a head with 120 rollup entries" collected-reruns
hasnt "120 entries counted whole are not truncated" "truncated${tab}checks"
hasnt "and no superseded run is judged" "${tab}FAILURE"
has "and each check's latest run is" "check${tab}c29${tab}SUCCESS"
mc_run mc-readiness.sh not-red --evidence "$tmp/collected-reruns"
expect_rc "and nothing reads red" 0
superseded_pr "$(reruns FAILURE)" && rollup_total 120
collect_superseded "collect over 120 entries whose last latest run failed" collected-reruns-red
has "a latest run red past entry 100 is collected" "check${tab}c29${tab}FAILURE"
mc_run mc-readiness.sh not-red --evidence "$tmp/collected-reruns-red"
expect_rc "and reads red" 4
rollup_total none
superseded_pr ""
collect_superseded "collect over a head with no checks" collected-empty
mc_run mc-readiness.sh walk --evidence "$tmp/collected-empty" --conditions "$tmp/no-cond"
expect_out "which the walk does say of a head with none (the control)" "no individual check context"
mv "$tmp/pr.json.keep" "$tmp/pr.json"
# The payload the ready-flip guard is asked about names the pull request and the
# repository as two separate arguments of one format.
if grep -qF "}}' \"\$3\" \"\$2\" >\"\$cl_tmp/payload\"" "$repo_root/scripts/mc-readiness.sh"; then ok "the guard payload takes the pull request and the repository as separate arguments"; else fail "the guard payload's printf arguments are malformed"; fi
# A draft: its state is read, and the workflow-run read, which only a ready
# pull request is judged by, is skipped. Its run markers are read: the bot
# review runs on the draft, so a re-run's marker can be its only proof.
cp "$tmp/pr.json" "$tmp/pr.json.keep"
sed -i.bak 's/"isDraft": false/"isDraft": true/' "$tmp/pr.json"
: >"$tmp/gh.calls"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-draft"
expect_rc "collect over a draft" 0
c=$(cat "$tmp/collected-draft" 2>/dev/null)
has "a draft is read as a draft" "state${tab}draft"
hasnt "a draft has no run creation time read" "born${tab}"
if grep -q '^api repos/acme/web/actions/runs?head_sha=' "$tmp/gh.calls"; then fail "a draft's workflow runs were read"; else ok "a draft's workflow-run read is skipped"; fi
has "a draft's run markers are read" "botmark${tab}github-actions[bot]${tab}4475.3${tab}"
has "and the attempt behind the workflow's marker at the head" "botattempt${tab}4475.3${tab}"
cp "$tmp/pr.json.keep" "$tmp/pr.json"
# A failed run read leaves no creation time, and no failure.
mv "$tmp/runs.json" "$tmp/runs.json.keep"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-noruns"
expect_rc "collect when the workflow runs cannot be read" 0
c=$(cat "$tmp/collected-noruns" 2>/dev/null)
hasnt "a failed run read leaves no creation time" "born${tab}"
has "and the checks are still read" "check${tab}build${tab}SUCCESS"
mv "$tmp/runs.json.keep" "$tmp/runs.json"
# A pull request opened ready has no ready_for_review event, so no flip time.
cp "$tmp/threads.json" "$tmp/threads.json.keep"
sed -i.bak '/"timelineItems"/d' "$tmp/threads.json"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected-noflip"
expect_rc "collect over a pull request never flipped" 0
c=$(cat "$tmp/collected-noflip" 2>/dev/null)
hasnt "a pull request with no ready event has no flip time" "flip${tab}"
cp "$tmp/threads.json.keep" "$tmp/threads.json"
c=$(cat "$tmp/collected" 2>/dev/null)
# The stub cannot satisfy the guard's own reads, so it fails closed, and the
# walk over the collection refuses on it.
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh check --program alpha --repo acme/web --pr 7 --worktree "$repo"
expect_rc "check refuses while the guard does" 4
expect_out "the guard named" "fail${tab}guard${tab}ready-guard"
expect_out "and the pending check" "fail${tab}check${tab}deploy is PENDING"
# A head that moves while the evidence is collected fails the walk.
printf '%s\n' 4444444444444444444444444444444444444444 >"$tmp/headnow"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --out "$tmp/collected"
c=$(cat "$tmp/collected" 2>/dev/null)
has "a head moved during collection fails" "guard${tab}head${tab}fail${tab}the head moved to 4444444444444444444444444444444444444444"
: >"$tmp/headnow"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --out "$tmp/collected"
c=$(cat "$tmp/collected" 2>/dev/null)
has "a head that cannot be re-read fails as such" "guard${tab}head${tab}fail${tab}the head could not be re-read after the guard"
printf '%s\n' "$head" >"$tmp/headnow"

# A list that comes back at its cap may have been cut, and is refused.
sed 's/"hasNextPage": false/"hasNextPage": true/' "$tmp/threads.json" >"$tmp/t.json" && mv "$tmp/t.json" "$tmp/threads.json"
PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --out "$tmp/collected"
c=$(cat "$tmp/collected" 2>/dev/null)
has "more threads than one read returns is marked" "truncated${tab}review threads"
walk_with "truncated" '-' "truncated${tab}files"
expect_rc "a truncated read is refused" 4
expect_out "named" "fail${tab}truncated${tab}the files read came back incomplete"
walk_with "truncated checks" '-' "truncated${tab}checks"
expect_out "a check list not shown whole is named as such, never as a cap" "fail${tab}truncated${tab}the checks read could not be shown whole"
walk_with "truncated labels" '-' "truncated${tab}labels"
expect_out "a capped list is named by its cap" "fail${tab}truncated${tab}the labels read hit its cap"

# ---------------------------------------------------------------------------
# watch: one readiness-due event per new head of a green draft, landed in the
# event store.
# ---------------------------------------------------------------------------
snapdir="$fleet/mission-control/alpha/snapshots"
mkdir -p "$snapdir"
now=$(date +%s)
snap() { # snap <head of #7>
  printf 'format\t1\nsource\tforge\ntaken\t%s\n' "$now"
  printf 'pr\tacme/web\t7\t%s\ttrue\tMERGEABLE\tNONE\t0\tSUCCESS\t0\t0\tp1\n' "$1"
  printf 'pr\tacme/web\t8\t%s\ttrue\tMERGEABLE\tNONE\t2\tSUCCESS\t0\t0\tp2\n' "$H"
  printf 'pr\tacme/web\t9\t%s\tfalse\tMERGEABLE\tNONE\t0\tSUCCESS\t0\t0\tp3\n' "$H"
  printf 'pr\tacme/web\t10\t%s\ttrue\tMERGEABLE\tNONE\t0\tFAILURE\t0\t0\tp4\n' "$H"
}
snap "$H" >"$snapdir/forge"
OUT=$(mc_env env PLANWRIGHT_MC_PROGRAM=alpha /bin/bash "$repo_root/scripts/mc-readiness.sh" 2>"$tmp/stderr")
RC=$?
ERR=$(cat "$tmp/stderr")
expect_rc "the watcher runs with no arguments under the runner" 0
expect_eq "only the green draft with no open thread is due" "announced${tab}readiness-due${tab}acme:web:7"
mc_run mc-event.sh list --program alpha
expect_out "the event lands in the store, within the subject grammar" "readiness-due${tab}acme:web:7${tab}acme/web#7 head 111111111111"
mc_run mc-readiness.sh watch --program alpha
expect_rc "a second pass" 0
expect_eq "an announced head is not announced again" ""
snap "$head" >"$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_eq "a new head is announced again" "announced${tab}readiness-due${tab}acme:web:7"

# A refused event leaves its head unannounced, so the next run raises it.
snap 3333333333333333333333333333333333333333 >"$snapdir/forge"
events_dir="$fleet/attention/mission-control/alpha/events"
chmod 500 "$events_dir"
if hermetic_access_denied w "$events_dir"; then
  mc_run mc-readiness.sh watch --program alpha
  chmod 700 "$events_dir"
  expect_rc "a refused event fails the run" 1
  mc_run mc-readiness.sh watch --program alpha
  expect_rc "the next run" 0
  expect_eq "raises it again, now stored" "announced${tab}readiness-due${tab}acme:web:7"
else
  chmod 700 "$events_dir"
  echo "skip: the refused event case (the mode does not deny writing here)"
fi

# Between one and two cadences old a snapshot still counts (a budget rung
# doubles the refresh); past twice its cadence it announces nothing.
printf 'format\t1\nsource\tforge\ntaken\t%s\npr\tacme/web\t12\t%s\ttrue\tMERGEABLE\tNONE\t0\tSUCCESS\t0\t0\tp6\n' $((now - 450)) "$H" >"$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_out "a snapshot one and a half cadences old still announces" "announced${tab}readiness-due${tab}acme:web:12"
printf 'format\t1\nsource\tforge\ntaken\t%s\npr\tacme/web\t13\t%s\ttrue\tMERGEABLE\tNONE\t0\tSUCCESS\t0\t0\tp7\n' $((now - 660)) "$H" >"$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_eq "one a minute past twice its cadence does not" ""

# A stale snapshot announces nothing.
printf 'format\t1\nsource\tforge\ntaken\t%s\npr\tacme/web\t11\t%s\ttrue\tMERGEABLE\tNONE\t0\tSUCCESS\t0\t0\tp5\n' $((now - 86400)) "$H" >"$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_rc "a stale snapshot" 0
expect_eq "announces nothing" ""
printf 'format\t1\nsource\tforge\ntaken\tsoon\n' >"$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_rc "a snapshot that cannot be read fails the watcher" 1
rm -f "$snapdir/forge"
mc_run mc-readiness.sh watch --program alpha
expect_rc "with none taken yet it waits quietly" 0
expect_eq "raising nothing" ""

sed -i.bak 's/^program_alpha_sources: .*/program_alpha_sources: {work-items: specs:record}/' "$tracked"
mc_run mc-readiness.sh watch --program alpha
expect_rc "a program with no code-state snapshot raises nothing, quietly" 0
expect_eq "nothing" ""

if [ "$failures" -ne 0 ]; then
  echo "test-mc-readiness-collect: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-readiness-collect: all passed"
