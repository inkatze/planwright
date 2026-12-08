# cubic-review.jq — which of cubic's pull request reviews count as a review of
# the commit they name, for the readers that let one stand in for a
# PR-Agent run: scripts/pr-agent-reviewed.sh (the ready flip skips a head cubic
# reviewed), scripts/mc-readiness.sh (the walk asks no PR-Agent run of one)
# and scripts/ready-flip.sh (the configured flip waits for none on one).
# Each prepends this file to its own program, so they never disagree.
#
# PR-Agent is the backup to cubic: it counts only when cubic refused for quota
# or limit, or posted nothing for the head. cubic posts a quota refusal as an
# issue comment, never a review, so a refusal leaves no review here; a review
# whose summary nonetheless reads as one is left out too. Only the summary
# between cubic's markers is read: a real review's footer can warn about the
# monthly allowance while the review itself went through. Only a refusal's
# own phrasing marks one, so a summary naming a rate limit or an upgrade is
# a real review. A review with no summary (an empty body, a reply posted as
# a review, blank markers) reviewed nothing.

def cubic_login: "cubic-dev-ai[bot]";

def cubic_summary:
  (.body // "") | tostring
  | select(contains("<!-- cubic:review-summary:start -->"))
  | split("<!-- cubic:review-summary:start -->")[1]
  | split("<!-- cubic:review-summary:end -->")[0]
  | select(test("\\S"));

# cubic_reviewed_commits: over one page of the pulls/<n>/reviews answer, the
# full commit of each review that counts.
def cubic_reviewed_commits:
  .[]
  | select((.user.login // "") == cubic_login)
  | select([cubic_summary | test("review limit|out of quota|quota (exceeded|reached|exhausted)|upgrade (now|your plan)|can.?t start this review|cannot start this review"; "i") | not] == [true])
  | (.commit_id // "") | tostring
  | select(test("^[0-9a-f]{40}$"));
