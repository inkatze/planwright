#!/bin/bash
# Suite for scripts/bot-review.sh, the one source of the bot-review evidence:
# the check and cubic evidence, the advice, the helper's contract, and that
# scripts/mc-readiness.sh and scripts/ready-flip.sh both follow it. The run
# evidence is tests/test-bot-review-run.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-bot-review.sh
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

# shellcheck source=tests/lib/bot-review-fixture.sh
. "$here/lib/bot-review-fixture.sh"

# ---------------------------------------------------------------------------
# The check on the head, and cubic's review of it.
# ---------------------------------------------------------------------------
forge_reset
checks "$BUILD" "$(agent_check COMPLETED SUCCESS)"
both "a finished PR-Agent check on the head" yes
: >"$tmp/calls"
ask_flip "$repo_root/scripts" >"$tmp/f.out" 2>&1
mv "$tmp/calls" "$tmp/calls.flip"
if grep -q '^pr view' "$tmp/calls.flip"; then ok "the flip's reads are logged"; else fail "the flip's reads were not logged"; fi
EVIDENCE_READ='comments[(]first: 100|pulls/7/reviews'
if grep -qE "$EVIDENCE_READ" "$tmp/calls.flip"; then fail "a finished check cost the flip a comment or review read"; else ok "a finished check costs the flip no comment or review read"; fi
forge_reset
: >"$tmp/calls"
ask_flip "$repo_root/scripts" >"$tmp/f.out" 2>&1
if [ "$(grep -cE "$EVIDENCE_READ|actions/runs" "$tmp/calls")" = 1 ] && grep -q 'pulls/7/reviews' "$tmp/calls"; then ok "a head with none costs it the review read alone"; else fail "a head with no check logged: $(cat "$tmp/calls")"; fi
forge_reset
checks "$BUILD" "$(agent_check COMPLETED NEUTRAL)"
both "a PR-Agent check that finished neutral" yes
# The name counts as GitHub gave it, whatever the evidence shows once its
# control characters are replaced or dropped.
for name in 'PR-Agent (full)=yes' 'PR-Agent x\u007f=yes' 'PR-Agent\tx=no' 'PR-Agent\nx=no' 'PR-Agent\rx=no' 'PR-Agent\t=no' 'PR-Agent\n=no' 'PR-Agent\r=no' \
  'PR-Agent\u007f=no' 'PR-Agent\u000b=no' 'PR-Agent\u0085=no' 'PR-Agent\u007f\tx=no' '\u0001PR-Agent=no'; do
  forge_reset
  checks "$BUILD" "$(agent_check COMPLETED SUCCESS | jq -c ".name = \"${name%=*}\"")"
  both "a green check named ${name%=*}" "${name##*=}"
done
forge_reset
checks "$BUILD" "$(agent_check IN_PROGRESS '')"
both "a PR-Agent check still running" no
forge_reset
checks "$BUILD" "$(agent_check COMPLETED SKIPPED)"
both "a skipped PR-Agent check with no opt-out" no "skipped with no opt-out"
jq -c '.labels = [{name: "skip-pr-agent"}]' "$forge/pr.json" >"$tmp/pr.new" && mv "$tmp/pr.new" "$forge/pr.json"
both "the same skip with the opt-out label" yes
forge_reset
checks "$BUILD" '{"__typename":"StatusContext","context":"PR-Agent","state":"SUCCESS"}'
both "a commit status named like the PR-Agent check" no "no PR-Agent run"
forge_reset
reviews "$(cubic "$CB" "$head" '**0 issues found across 2 files.**')"
both "cubic's review of the head" yes
# What the checks say once cubic's review has been read is what decides.
turned() { # turned <label> <yes|no> <text the flip gives> <head> <check>...: the pull request as it stands after that read
  local label=$1 want=$2 text=$3 now=$4 got=no
  shift 4
  checks "$@"
  jq -c --arg h "$now" '.headRefOid = $h' "$forge/pr.json" >"$forge/pr.after"
  checks "$BUILD"
  ask_flip "$repo_root/scripts" >"$tmp/f.out" 2>&1
  [ ! -f "$forge/pr.after" ] || fail "$label: the reviews were not read"
  if grep -q "pred${tab}ci-rollup${tab}pass" "$tmp/f.out"; then got=yes; fi
  if [ "$got" = "$want" ] && grep -qF "$text" "$tmp/f.out"; then ok "$label: the flip answers $want"; else fail "$label: want $want and '$text': $(cat "$tmp/f.out")"; fi
}
turned "checks still green once the review was read" yes "check(s) green on ${head:0:12}" "$head" "$BUILD"
turned "a check that turned red while the review was read" no "a check failed on ${head:0:12}" "$head" "${BUILD/SUCCESS/FAILURE}"
turned "a check that started while the review was read" no "checks still pending: PR-Agent" "$head" "$BUILD" "$(agent_check IN_PROGRESS '')"
turned "a head that moved while the review was read" no "the PR head is ${OLD:0:12}, not the pinned head ${head:0:12}" "$OLD" "$BUILD"
checks "$BUILD"
reviews "$(cubic "$CB" "$OLD" '**0 issues found across 2 files.**')"
both "cubic's review of an older head" no
reviews "$(cubic "$CB" "$head" ' ')"
both "cubic's empty review" no
reviews "$(cubic "$CB" "$head" "**cubic reached this workspace's review limit.**")"
both "cubic's refusal" no
reviews "$(cubic alice "$head" '**0 issues found across 2 files.**')"
both "a person's review in cubic's shape" no
reviews "$(cubic "$CB" "$head" '**0 issues found across 2 files.**')"
: >"$forge/reviews.json.partial"
both "cubic's review of the head in a read that then fails" no "the pull request's reviews could not be read"
rm -f "$forge/reviews.json"
both "reviews that cannot be read" no "the pull request's reviews could not be read"

# ---------------------------------------------------------------------------
# One source: with its judge replaced, both scripts follow the replacement
# whatever the forge holds, so neither keeps evidence of its own.
# ---------------------------------------------------------------------------
twin="$tmp/twin"
mkdir -p "$twin/scripts"
for entry in "$repo_root"/* "$repo_root/.claude-plugin"; do
  [ "${entry##*/}" = scripts ] || ln -s "$entry" "$twin/${entry##*/}"
done
for entry in "$repo_root"/scripts/*; do
  [ "${entry##*/}" = bot-review.sh ] || ln -s "$entry" "$twin/scripts/${entry##*/}"
done
judge_says() { # judge_says <verdict line> <exit>
  # shellcheck disable=SC2016 # the stand-in's own text
  printf '#!/bin/bash\n[ "$1" != judge ] || { printf "%s\\n"; exit %s; }\nexec /bin/bash "%s" "$@"\n' \
    "$1" "$2" "$repo_root/scripts/bot-review.sh" >"$twin/scripts/bot-review.sh"
}
follow() { # follow <label> <want>
  ask "$twin/scripts"
  if [ "$R" = "$2" ] && [ "$F" = "$2" ]; then
    ok "$1"
  else
    fail "$1: want $2, the readiness check answers $R and the flip $F"
    printf '%s\n' "$R_OUT" "$F_OUT" >&2
  fi
}
judge_says 'reviewed\tcubic' 0
forge_reset
follow "both take the shared judge's yes over a forge holding no review" yes
judge_says 'unreviewed\tfixture reason' 4
comment_run
follow "both take the shared judge's no over a good comment run" no
checks "$BUILD" "$(agent_check COMPLETED SUCCESS)"
follow "and over a finished PR-Agent check" no
forge_reset
reviews "$(cubic "$CB" "$head" '**0 issues found across 2 files.**')"
follow "and over cubic's review" no
judge_says '' 2
ask "$twin/scripts"
if [ "$R" != yes ] && [ "$F" != yes ]; then ok "a judge that cannot run is no review"; else fail "a judge that cannot run read as a review: $R, $F"; fi
forge_reset
for broken in empty cut; do
  if [ "$broken" = empty ]; then
    : >"$twin/scripts/bot-review.sh"
  else
    # shellcheck disable=SC2016 # the line's own text
    sed '/^case \$verb in/,$d' "$repo_root/scripts/bot-review.sh" >"$twin/scripts/bot-review.sh"
    if grep -q '^judge()' "$twin/scripts/bot-review.sh"; then ok "the cut copy keeps its functions"; else fail "the cut copy holds no judge"; fi
  fi
  follow "a judge that exits 0 with nothing said ($broken) is no review" no
done
rm -f "$twin/scripts/bot-review.sh"
ask "$twin/scripts"
if [ "$R" != yes ] && [ "$F" != yes ]; then ok "nor is a missing one"; else fail "a missing judge read as a review: $R, $F"; fi

# ---------------------------------------------------------------------------
# The advice names the step that starts the configured reviewer.
# ---------------------------------------------------------------------------
forge_reset
both "a workflow the bot-review label starts" no "add the bot-review label (gh pr edit --add-label bot-review"
case $R_OUT$F_OUT in
  *request-reviewer.sh*) fail "the advice sends a label-started review to the reviewer request" ;;
  *) ok "neither sends it to the reviewer request" ;;
esac
LABEL_STEP="add the bot-review label (gh pr edit --add-label bot-review"
gitr config color.ui always
both "the same workflow, with git told to colour every answer" no "$LABEL_STEP"
gitr config --unset color.ui
kept_wf=$wf
gitr rm -q --cached .github/workflows/pr-agent.yml
rm -f "$wf"
wf="$repo/.github/workflows/pr-agént.yml"
workflow 'ready_for_review, review_requested, labeled' "$LABEL_FILTER"
forge_reset
both "the same workflow, under a name git quotes" no "$LABEL_STEP"
rm -f "$wf"
wf=$kept_wf
workflow 'ready_for_review, review_requested' ''
forge_reset
both "a workflow only a review request starts" no "request a review (scripts/request-reviewer.sh)"
case $R_OUT$F_OUT in
  *bot-review\ label*) fail "the advice names a label the workflow does not take" ;;
  *) ok "neither names a label the workflow does not take" ;;
esac

# ---------------------------------------------------------------------------
# The workflow asks for the review; its text only words the advice, so a text
# that cannot be copied leaves the review required.
# ---------------------------------------------------------------------------
mkdir "$tmp/nocat"
cat >"$tmp/nocat/cat" <<EOF
#!/bin/sh
case "\$*" in *workflows/*.yml*) echo 'cat: write error' >&2; exit 1 ;; esac
exec $(command -v cat) "\$@"
EOF
chmod +x "$tmp/nocat/cat"
forge_reset
kept_path=$PATH
PATH="$tmp/nocat:$PATH"
both "a workflow whose text cannot be copied" no "no PR-Agent run"
PATH=$kept_path
if grep -q "^require${tab}pr-agent${tab}-$" "$tmp/ev"; then ok "the requirement stands, with no advice of its own"; else fail "the requirement row: $(grep '^require' "$tmp/ev")"; fi

# ---------------------------------------------------------------------------
# The helper's own contract.
# ---------------------------------------------------------------------------
helper() {
  OUT=$(PATH="$tmp/bin:$PATH" /bin/bash "$repo_root/scripts/bot-review.sh" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
helper
expect_rc "no verb is a usage error" 2
helper read --repo acme/web --pr 7 --head "${head:0:12}"
expect_rc "a short head is a usage error" 2
helper read --repo 'acme/web/../x' --pr 7 --head "$head"
expect_rc "a malformed repository is a usage error" 2
helper read --repo acme/web --pr 7 --head "$head" --only comments
expect_rc "an evidence kind it cannot read alone is a usage error" 2
helper read --repo acme/web --pr 7 --head "$head" --only ''
expect_rc "so is an empty one, never the wider read" 2
helper judge --evidence "$tmp/absent"
expect_rc "an unreadable evidence file is no verdict" 1
printf 'check\tPR-Agent\tSUCCESS\n' >"$tmp/nohead"
helper judge --evidence "$tmp/nohead"
expect_rc "evidence naming no head is no review" 4
printf 'head\t%s\ncheck\tPR-Agent\tSUCCESS\n' "$head" >"$tmp/a=b"
(cd "$tmp" && /bin/bash "$repo_root/scripts/bot-review.sh" judge --evidence a=b) >"$tmp/eq.out" 2>&1
RC=$? OUT=$(cat "$tmp/eq.out") ERR=''
expect_rc "an evidence path holding an equals sign is read as a path" 0
printf 'head\t%s\ncheck\tPR-Agent\tIN_PROGRESS\n' "$head" >"$tmp/going"
helper judge --evidence "$tmp/going"
expect_rc "a check still running is no review" 4
if [ "$(printf '%s\n' "$OUT" | head -n 1)" = "unsettled${tab}PR-Agent is IN_PROGRESS" ]; then ok "and is named unsettled"; else fail "a check still running reads: $OUT"; fi
# Commit ids that read as equal numbers are still different commits.
other_commit() { # other_commit <head> <marked commit>
  {
    printf 'head\t%s\n' "$1"
    printf 'botmark\t%s\t7.1\t%s\tsuccess\t2026-12-24T10:09:00Z\n' "$BOT" "$2"
    printf 'botattempt\t7.1\tPR-Agent\t2026-12-24T10:00:00Z\tSUCCESS\tissue_comment\nbotreview\t%s\t%s\n' "$BOT" "$POSTED"
  } >"$tmp/ids"
  helper judge --evidence "$tmp/ids"
}
other_commit 0e12345678901234567890123456789012345678 00000000000000000000e0123456789012345678
expect_rc "a marker of another commit in exponent form" 4
other_commit 1234567890123456789012345678901234567890 1234567890123456789012345678901234567891
expect_rc "a marker of another all-digit commit" 4
other_commit 1234567890123456789012345678901234567890 1234567890123456789012345678901234567890
expect_rc "a marker of the same all-digit commit" 0
helper --help
expect_out "--help states the verdicts" "unsettled"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all bot-review tests passed"
