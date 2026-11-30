# shellcheck shell=bash
# The names the PR-Agent workflow's job can leave on a check when another label
# is added, read from the workflow itself so the ready gates' tests judge the
# name it really uses. Sourced.
#
# pr_agent_other_label_names <repo-root> — print two lines: the name an
# evaluated expression gives that event, then the expression as written, which
# is the name if GitHub leaves a skipped job's expression unevaluated. A
# constant job name prints itself twice. A name that cannot be read prints
# `(unreadable job name)` for both, which the gates count as no PR-Agent run,
# so pr_agent_names_read must be asserted beside it.
pr_agent_other_label_names() {
  local raw
  raw=$(sed -n '/^  review:/,/^    steps:/s/^    name: *//p' "$1/.github/workflows/pr-agent.yml" | sed 's/[[:space:]][[:space:]]*#.*$//' | head -n 1)
  [ -n "$raw" ] || raw='(unreadable job name)'
  printf '%s\n' "$raw" | sed "s/^.* && '\\([^']*\\)' || 'PR-Agent' }}\$/\\1/"
  printf '%s\n' "$raw"
}

# pr_agent_names_read <repo-root> — whether the name was read and the
# expression gives a name of its own: a failure here means the loops over the
# names above judge nothing.
pr_agent_names_read() {
  local evaluated
  evaluated=$(pr_agent_other_label_names "$1" | head -n 1)
  case $evaluated in
    '' | '(unreadable job name)' | 'PR-Agent' | 'PR-Agent '* | *'{{'*) return 1 ;;
  esac
}
