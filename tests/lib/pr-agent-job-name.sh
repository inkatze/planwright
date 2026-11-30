# shellcheck shell=bash
# The names the PR-Agent workflow's job can leave on a check when another label
# is added, read from the workflow itself so the ready gates' tests judge the
# name it really uses. Sourced.
#
# pr_agent_other_label_names <repo-root> — print two lines: the name an
# evaluated expression gives that event, then the expression as written, which
# is the name if GitHub leaves a skipped job's expression unevaluated. A
# constant job name prints itself twice.
pr_agent_other_label_names() {
  local raw
  raw=$(sed -n 's/^    name: *//p' "$1/.github/workflows/pr-agent.yml" | head -n 1)
  printf '%s\n' "$raw" | sed "s/^.* && '\\([^']*\\)' || 'PR-Agent' }}\$/\\1/"
  printf '%s\n' "$raw"
}
