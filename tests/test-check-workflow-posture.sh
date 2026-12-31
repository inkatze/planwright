#!/bin/bash
# Tests for scripts/check-workflow-posture.sh — the fork-PR posture guard
# (guard-coverage Task 4; D-6; REQ-C1.2, REQ-H1.3). D-6's working posture is
# that PR-authored code may execute under `pull_request`, but only ever with a
# read-only token and zero stored secrets. This guard pins that mechanically so
# a workflow edit that breaks it fails CI instead of relying on reviewer
# vigilance.
#
# The fixture set is the REQ-C1.2 verification path: each named violation gets
# a failing fixture, each deliberately-allowed shape gets a passing one (so the
# guard's scoping is pinned in BOTH directions), the vacuous-input cases fail
# closed per REQ-H1.3, and the repo's own workflows must pass.
#
# Workflow files are PR-controllable, so the guard treats their contents as
# untrusted data: the fixtures below include hostile-ish shapes (tabs, merge
# keys, a secret hidden behind the index spelling) and assert a loud failure
# rather than a silent pass.
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
GUARD="$REPO_ROOT/scripts/check-workflow-posture.sh"

failures=0
assert_exit() {
  # assert_exit <label> <expected-exit> <actual-exit>
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  # assert_contains <label> <needle> <haystack>
  case "$3" in
    *"$2"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (missing '$2')" >&2
      echo "----- output -----" >&2
      printf '%s\n' "$3" >&2
      echo "------------------" >&2
      failures=$((failures + 1))
      ;;
  esac
}

if [ ! -f "$GUARD" ]; then
  echo "FAIL: guard script missing at $GUARD" >&2
  exit 1
fi

TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT

# mkdir_case <name> — a fresh, empty fixture workflow directory.
mkdir_case() {
  d="$TMP/$1"
  mkdir -p "$d"
  printf '%s' "$d"
}

# ---------------------------------------------------------------------------
# Passing fixtures — the shapes D-6 deliberately allows.
# ---------------------------------------------------------------------------

# The canonical safe shape: pull_request-triggered, read-only top-level
# permissions, and the workflow's own GITHUB_TOKEN as the only secret
# reference (exempt: its privilege is governed by the permissions assertion).
d="$(mkdir_case pass-github-token)"
cat >"$d/ci.yml" <<'EOF'
---
name: ci
"on":
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
      - run: mise run check
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "GITHUB_TOKEN under read-only permissions passes" 0 $?

# Reachability scoping, direction 1: a real stored secret is fine when no
# pull_request trigger can reach it.
d="$(mkdir_case pass-push-only-secret)"
cat >"$d/deploy.yml" <<'EOF'
---
name: deploy
"on":
  push:
    branches: [main]
permissions:
  contents: write
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: ./deploy.sh
        env:
          KEY: ${{ secrets.DEPLOY_KEY }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "stored secret in a push-only workflow passes" 0 $?

# Reachability scoping, direction 2: a privileged workflow_run workflow is
# fine while it keeps its base-branch filter, pins the originating repository,
# and consumes no PR artifact.
d="$(mkdir_case pass-workflow-run-filtered)"
cat >"$d/release.yml" <<'EOF'
---
name: release
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  release:
    if: >-
      github.event.workflow_run.head_repository.full_name == github.repository
    runs-on: ubuntu-latest
    steps:
      - run: ./release.sh
        env:
          KEY: ${{ secrets.RELEASE_KEY }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "filtered privileged workflow_run passes" 0 $?

# An UNprivileged workflow_run workflow needs neither clause: assertion 4 is
# scoped to the ones that actually hold write permissions or secrets, and a
# read-only observer has no privilege for a fork run to borrow.
d="$(mkdir_case pass-workflow-run-readonly)"
cat >"$d/observe.yml" <<'EOF'
---
name: observe
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
permissions:
  contents: read
jobs:
  observe:
    runs-on: ubuntu-latest
    steps:
      - run: ./observe.sh
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "unprivileged workflow_run needs no head_repository clause" 0 $?

# The two permission shorthands that are read-only-or-less.
d="$(mkdir_case pass-shorthands)"
cat >"$d/a.yml" <<'EOF'
---
name: a
"on": pull_request
permissions: read-all
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo a
EOF
cat >"$d/b.yml" <<'EOF'
---
name: b
"on": [pull_request, push]
permissions:
  contents: read
jobs:
  b:
    permissions: {}
    runs-on: ubuntu-latest
    steps:
      - run: echo b
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "read-all and {} count as read-only" 0 $?

# A local reusable-workflow call from a pull_request-reachable job, with
# read-only permissions on both sides and no secrets passed.
d="$(mkdir_case pass-reusable-clean)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/reusable.yml
EOF
cat >"$d/reusable.yml" <<'EOF'
---
name: reusable
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  work:
    runs-on: ubuntu-latest
    steps:
      - run: echo work
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "clean local reusable-workflow call passes" 0 $?

# ---------------------------------------------------------------------------
# Failing fixtures — one per REQ-C1.2 assertion.
# ---------------------------------------------------------------------------

# pull_request_target is banned outright, wherever it appears.
d="$(mkdir_case fail-pr-target)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request_target:
    types: [opened]
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pull_request_target fails" 1 $?
assert_contains "pull_request_target is named" "pull_request_target" "$out"

# A stored secret reachable from pull_request, dotted spelling.
d="$(mkdir_case fail-secret-dot)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: ./publish.sh
        env:
          NPM_TOKEN: ${{ secrets.NPM_TOKEN }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "dotted stored secret reachable from pull_request fails" 1 $?
assert_contains "the secret name is named" "NPM_TOKEN" "$out"

# The same secret hidden behind the index spelling, which a naive
# `secrets\.` grep would miss.
d="$(mkdir_case fail-secret-index)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: ./publish.sh
        env:
          NPM_TOKEN: ${{ secrets['NPM_TOKEN'] }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "index-spelled stored secret fails" 1 $?
assert_contains "the index-spelled secret is named" "NPM_TOKEN" "$out"

# secrets: inherit on a pull_request-reachable reusable-workflow call.
d="$(mkdir_case fail-secrets-inherit)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/reusable.yml
    secrets: inherit
EOF
cat >"$d/reusable.yml" <<'EOF'
---
name: reusable
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  work:
    runs-on: ubuntu-latest
    steps:
      - run: echo work
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "secrets: inherit reachable from pull_request fails" 1 $?
assert_contains "inherit is named" "inherit" "$out"

# A secret referenced only inside the CALLEE, reached through a local
# reusable-workflow call: the guard must follow the uses: edge.
d="$(mkdir_case fail-secret-through-uses)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/reusable.yml
EOF
cat >"$d/reusable.yml" <<'EOF'
---
name: reusable
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  work:
    runs-on: ubuntu-latest
    steps:
      - run: ./publish.sh
        env:
          KEY: ${{ secrets.DEPLOY_KEY }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "secret in a called reusable workflow fails" 1 $?
assert_contains "the callee secret is named" "DEPLOY_KEY" "$out"

# Job-level write escalation under a read-only top level: the exact shape a
# top-level-only check would wave through.
d="$(mkdir_case fail-job-escalation)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  safe:
    runs-on: ubuntu-latest
    steps:
      - run: echo safe
  risky:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: write
    steps:
      - run: echo risky
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "job-level write escalation fails" 1 $?
assert_contains "the escalating job is named" "risky" "$out"

# write-all at the top level is the same violation in shorthand.
d="$(mkdir_case fail-write-all)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions: write-all
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "write-all with a pull_request trigger fails" 1 $?

# No permissions declared at all: the effective token comes from repo/org
# settings, which the file cannot prove read-only. Fail closed (REQ-H1.3).
d="$(mkdir_case fail-perms-absent)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "undeclared permissions on a pull_request job fails closed" 1 $?
assert_contains "the undeclared-permissions reason is stated" "no permissions" "$out"

# A privileged workflow_run workflow that dropped its base-branch filter: a
# fork PR's workflow can then trigger it with the base repo's write token.
d="$(mkdir_case fail-workflow-run-unfiltered)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "privileged workflow_run without a base-branch filter fails" 1 $?
assert_contains "the missing filter is named" "branches" "$out"

# A privileged workflow_run workflow that keeps its base-branch filter but
# never says WHO produced the triggering run. `branches:` and a `head_branch`
# guard both match the triggering run's head branch, so a fork PR from a branch
# named `main` — the default name — satisfies both and fires the job with the
# base repo's write token.
d="$(mkdir_case fail-workflow-run-no-head-repository)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: github.event.workflow_run.head_branch == 'main'
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "privileged workflow_run without a head_repository clause fails" 1 $?
assert_contains "the missing originating-repository clause is named" \
  "head_repository" "$out"

# The clause must be live, not narrated: a full-line comment mentioning it does
# not satisfy the assertion. This is the regression shape that matters — the
# clause gets deleted while the paragraph explaining it stays behind.
d="$(mkdir_case fail-workflow-run-head-repository-commented)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    # github.event.workflow_run.head_repository.full_name == github.repository
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a commented-out head_repository clause does not satisfy the guard" 1 $?

# Same, in the TRAILING comment position, which the secret scan deliberately
# does read (over-blocking there errs loud; here it would err silent).
d="$(mkdir_case fail-workflow-run-head-repository-trailing-comment)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest  # was: github.event.workflow_run.head_repository.full_name == github.repository
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a trailing-comment head_repository mention does not satisfy the guard" 1 $?

# The mention must be the EQUALITY that scopes the trigger, not any use of the
# field. This fixture is the exact shape the assertion exists to prevent: the
# fork's own repository handed to `actions/checkout` inside the write-token
# job. A bare substring scan would read that as evidence of hardening and pass
# the workflow that clones PR-authored code.
d="$(mkdir_case fail-workflow-run-head-repository-as-checkout)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
        with:
          repository: ${{ github.event.workflow_run.head_repository.full_name }}
      - run: ./build.sh
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "head_repository used as a checkout input does not satisfy the guard" 1 $?
assert_contains "the missing originating-repository clause is still named" \
  "head_repository" "$out"

# An INVERTED clause is not a scoping clause either: `!=` fires the privileged
# job for exactly the runs the assertion exists to exclude.
d="$(mkdir_case fail-workflow-run-head-repository-inverted)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: >-
      github.event.workflow_run.head_repository.full_name != github.repository
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "an inverted head_repository clause does not satisfy the guard" 1 $?

# `!( … == … )` is the other spelling of the same inversion, so refusing only
# `!=` would leave the hole open in the shape a reader skims past.
d="$(mkdir_case fail-workflow-run-head-repository-negated)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: ${{ !(github.event.workflow_run.head_repository.full_name == github.repository) }}
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a negated head_repository clause does not satisfy the guard" 1 $?

# `github.repository_owner` and `github.repository_id` are different contexts
# that merely start the same way. Compared against `owner/repo` neither can
# ever be true, so a job gated on one never runs — and the guard must not read
# a dead gate as a live one.
for ctx in github.repository_owner github.repository_id; do
  d="$(mkdir_case "fail-workflow-run-${ctx##*.}")"
  cat >"$d/x.yml" <<EOF
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: >-
      github.event.workflow_run.head_repository.full_name == $ctx
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "$ctx does not satisfy the originating-repository clause" 1 $?
done

# The clause must be live YAML, not shell narration: a `#` anywhere earlier on
# the line ends the scanned text, so a comment inside a `run:` body cannot
# stand in for the gate however exactly it quotes it.
d="$(mkdir_case fail-workflow-run-head-repository-shell-comment)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: |
          echo hi;# we used to gate on github.event.workflow_run.head_repository.full_name == github.repository
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a shell comment does not satisfy the originating-repository clause" 1 $?

# Operand order is the author's choice, not the guard's.
d="$(mkdir_case pass-workflow-run-head-repository-reversed)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: >-
      github.repository == github.event.workflow_run.head_repository.full_name
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "the reversed operand order satisfies the clause" 0 $?

# The negation disqualifier must read the clause's OWN polarity, not the
# line's: a second, unrelated `!( ... )` condition alongside a live clause is
# ordinary expression-writing, and refusing it would push authors to reformat
# a workflow that is already correct.
d="$(mkdir_case pass-workflow-run-head-repository-with-other-negation)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: ${{ github.event.workflow_run.head_repository.full_name == github.repository && !(github.event.workflow_run.head_branch == 'wip') }}
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "an unrelated negation beside a live clause still satisfies it" 0 $?

# The same shape, but the unrelated negation happens to negate an equality on
# `github.repository` itself. The disqualifier is meant to read the CLAUSE's
# polarity, not the line's, so this must still satisfy the assertion.
d="$(mkdir_case pass-workflow-run-head-repository-with-unrelated-repository-negation)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    if: ${{ github.event.workflow_run.head_repository.full_name == github.repository && !(github.repository == 'someone/mirror') }}
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "an unrelated negated github.repository equality still satisfies the clause" 0 $?

# A privileged workflow_run workflow consuming a PR-produced artifact: the
# artifact-poisoning path GitHub's own docs warn about.
d="$(mkdir_case fail-workflow-run-artifact)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    types: [completed]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/download-artifact@v4
        with:
          name: pr-report
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "privileged workflow_run consuming a PR artifact fails" 1 $?
assert_contains "the artifact consumption is named" "artifact" "$out"

# ---------------------------------------------------------------------------
# Fail-closed on input the guard cannot read (REQ-H1.3).
# ---------------------------------------------------------------------------

# Tab indentation: outside the parsed subset, so the structure is unknown.
d="$(mkdir_case fail-unparseable-tab)"
printf 'name: x\n"on":\n\tpull_request:\njobs:\n  x:\n    runs-on: ubuntu-latest\n' \
  >"$d/x.yml"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "tab-indented workflow fails closed" 1 $?
assert_contains "the parse failure is stated" "parse" "$out"

# A YAML merge key: structure the parser does not model, so it must not
# silently read the visible half and pass.
d="$(mkdir_case fail-unparseable-merge)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
defaults: &d
  run:
    shell: bash
jobs:
  x:
    <<: *d
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "merge-key workflow fails closed" 1 $?
assert_contains "the merge-key parse failure is stated" "parse" "$out"

# A workflow with no jobs at all is degenerate, not vacuously clean.
d="$(mkdir_case fail-zero-jobs)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "workflow with zero jobs fails closed" 1 $?

# An empty workflow directory: nothing to assert means nothing was proven.
d="$(mkdir_case fail-empty-dir)"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "empty workflow directory fails closed" 1 $?
assert_contains "the zero-file reason is stated" "no workflow files" "$out"

# An absent directory, same reasoning.
out="$("$GUARD" "$TMP/does-not-exist" 2>&1)"
assert_exit "absent workflow directory fails closed" 1 $?

# A local reusable-workflow target that is not in the scanned set: the edge
# cannot be followed, so the reachable surface is unknown.
d="$(mkdir_case fail-dangling-uses)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/missing.yml
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "dangling local reusable-workflow call fails closed" 1 $?
assert_contains "the missing callee is named" "missing.yml" "$out"

# ---------------------------------------------------------------------------
# Matching discipline — the shapes a naive matcher lets through or trips on.
# ---------------------------------------------------------------------------

# GitHub expression contexts and secret names are case-insensitive
# (`${{ SECRETS.foo }}`, `${{ SeCRetS.Baz }}` all resolve), so a
# case-SENSITIVE scan is evadable by casing alone.
d="$(mkdir_case fail-secret-casing)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: ./publish.sh
        env:
          A: ${{ SECRETS.NPM_TOKEN }}
          B: ${{ SeCRetS['OTHER_KEY'] }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "case-varied SECRETS spellings fail" 1 $?
assert_contains "the upper-cased spelling is caught" "NPM_TOKEN" "$out"
assert_contains "the mixed-case index spelling is caught" "OTHER_KEY" "$out"

# The exemption is case-insensitive in the same way, so a lower-cased
# GITHUB_TOKEN reference is not mistaken for a stored secret. GitHub reserves
# the `GITHUB_` prefix for secret names, so no stored secret can claim it.
d="$(mkdir_case pass-github-token-casing)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
        with:
          token: ${{ secrets.github_token }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "lower-cased github_token stays exempt" 0 $?

# A step script is text, not YAML structure: a `- run: |` body that happens to
# contain `key: &word` must not be read as a YAML anchor. The mapping form
# (`run: |`) already skipped its body; the sequence form must too.
d="$(mkdir_case pass-seq-block-scalar)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: |
          grep 'name: &anchor' file.txt
          printf 'ref: *glob\n'
          echo '<<: merge'
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a step script containing YAML-ish text is not a parse failure" 0 $?

# …but the text scans still see block-scalar bodies: a secret referenced
# inside a `- run: |` script is as reachable as one in a structured value.
d="$(mkdir_case fail-secret-in-seq-block)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: |
          echo "publishing"
          ./publish.sh --token '${{ secrets.NPM_TOKEN }}'
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a secret inside a step script is still caught" 1 $?
assert_contains "the in-script secret is named" "NPM_TOKEN" "$out"

# `branches-ignore` is not a positive base-branch filter — it allows every
# branch it does not name — so it does not satisfy assertion 4.
d="$(mkdir_case fail-workflow-run-branches-ignore)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    branches-ignore: [dependabot/**]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "branches-ignore does not satisfy the base-branch filter" 1 $?
assert_contains "the branches-ignore reason is pinned" "base-branch filter" "$out"

# Artifact consumption via the gh CLI, not just the action.
d="$(mkdir_case fail-workflow-run-gh-download)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: gh run download "$RUN_ID" --name pr-report
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "gh run download counts as consuming a PR artifact" 1 $?
assert_contains "the gh-download reason is pinned" "artifact" "$out"

# An unrecognized permission level proves nothing about the token, so it is
# treated exactly like write (REQ-H1.3).
d="$(mkdir_case fail-perms-unrecognized)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    permissions:
      contents: reed
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "an unrecognized permission level fails closed" 1 $?
assert_contains "the unrecognized level is described" "unrecognized" "$out"

# A dangling local `uses:` reached only through a multi-hop closure must be
# reported once, not once per closure iteration.
d="$(mkdir_case fail-dangling-uses-multihop)"
cat >"$d/a.yml" <<'EOF'
---
name: a
"on":
  pull_request:
permissions:
  contents: read
jobs:
  j:
    uses: ./.github/workflows/b.yml
EOF
cat >"$d/b.yml" <<'EOF'
---
name: b
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  j:
    uses: ./.github/workflows/nope.yml
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a multi-hop dangling uses fails closed" 1 $?
n="$(printf '%s\n' "$out" | grep -c "nope.yml" || true)"
assert_exit "the dangling edge is reported exactly once" 1 "$n"

# A flow sequence the `on:` value opens but does not close on the same line.
# The parser models flow sequences as LEAF values only, so this is outside the
# subset and must fail closed rather than be half-read: recording the bare `[`
# as the trigger name loses every real trigger, and a lost `pull_request`
# silently disables assertions 2 and 3 on the whole file.
d="$(mkdir_case fail-multiline-flow-on)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on": [
  pull_request
  ]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo ${{ secrets.NPM_TOKEN }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a multiline flow-sequence \`on:\` fails closed" 1 $?
assert_contains "the flow-sequence parse failure is stated" "parse" "$out"

# The same hole reached by an unterminated single-line flow sequence.
d="$(mkdir_case fail-unterminated-flow-on)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on": [pull_request
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "an unterminated flow-sequence \`on:\` fails closed" 1 $?

# Assertion 1 is reached through the same value, so the ban on
# `pull_request_target` must not be evadable by the spelling of `on:` either.
d="$(mkdir_case fail-multiline-flow-on-pr-target)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on": [
  pull_request_target
  ]
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pull_request_target behind a multiline flow-sequence fails closed" 1 $?

# `secrets: inherit` written as a quoted scalar. Quoting is transparent to
# GitHub's parser — this suite's own `"on":` spelling relies on that — so the
# quoted form hands over exactly the same secrets and must be caught the same.
d="$(mkdir_case fail-secrets-inherit-quoted)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/reusable.yml
    secrets: "inherit"
EOF
cat >"$d/reusable.yml" <<'EOF'
---
name: reusable
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  work:
    runs-on: ubuntu-latest
    steps:
      - run: echo work
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "quoted secrets: \"inherit\" fails the same as the bare spelling" 1 $?
assert_contains "the quoted inherit is named" "inherit" "$out"

# A `gh run download` split across a shell line-continuation. Splitting a long
# command is ordinary formatting, so a line-at-a-time text scan would miss a
# genuine artifact consumer, not merely a deliberately obfuscated one.
d="$(mkdir_case fail-workflow-run-gh-download-continued)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  workflow_run:
    workflows: [ci]
    branches: [main]
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: |
          gh run \
            download "$RUN_ID" --name pr-report
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a continued gh run download counts as consuming a PR artifact" 1 $?
assert_contains "the continued gh-download reason is pinned" "artifact" "$out"

# A secret split across a YAML double-quoted escaped line break. YAML drops the
# break AND joins with no space, so GitHub resolves the secret while a scanner
# that joins with one reads `sec rets.NPM_TOKEN` and matches nothing.
d="$(mkdir_case fail-secret-split-escaped-newline)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: "echo ${{ sec\
          rets.NPM_TOKEN }}"
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a secret split across an escaped line break is caught" 1 $?
assert_contains "the split secret is named" "NPM_TOKEN" "$out"

# Block scalars as the value of a STRUCTURAL key. The skip exists so a `run: |`
# step script is read as text, not structure; applied to a key the parser
# derives its verdict from it silently drops that key instead. YAML resolves
# each of these to the plain string GitHub's schema accepts, so the workflow
# runs with the posture the guard failed to see.
d="$(mkdir_case fail-block-scalar-job-permissions)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    permissions: |-
      write-all
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a block-scalar job permissions fails closed" 1 $?
assert_contains "the block-scalar parse failure is stated" "parse" "$out"

# The reusable-workflow edge: dropping this `uses:` leaves the callee outside
# the reachable set, so the secret it references is never scanned.
d="$(mkdir_case fail-block-scalar-uses)"
cat >"$d/a.yml" <<'EOF'
---
name: a
"on":
  pull_request:
permissions:
  contents: read
jobs:
  j:
    uses: |-
      ./.github/workflows/b.yml
EOF
cat >"$d/b.yml" <<'EOF'
---
name: b
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  j:
    runs-on: ubuntu-latest
    steps:
      - run: echo ${{ secrets.NPM_TOKEN }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a block-scalar uses: fails closed" 1 $?

# A trigger key: dropping it loses reachability without tripping the
# no-triggers fail-closed check, because the sibling trigger still counts.
d="$(mkdir_case fail-block-scalar-trigger)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  push:
    branches: [main]
  pull_request: |-
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo ${{ secrets.NPM_TOKEN }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a block-scalar trigger key fails closed" 1 $?

# `secrets: inherit` in a casing GitHub may or may not accept. Unlike
# `permissions:`, an unrecognized spelling here failed OPEN, so it is
# normalized: the worst case is over-blocking a workflow GitHub already rejects.
d="$(mkdir_case fail-secrets-inherit-casing)"
cat >"$d/caller.yml" <<'EOF'
---
name: caller
"on":
  pull_request:
permissions:
  contents: read
jobs:
  call:
    uses: ./.github/workflows/reusable.yml
    secrets: Inherit
EOF
cat >"$d/reusable.yml" <<'EOF'
---
name: reusable
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  work:
    runs-on: ubuntu-latest
    steps:
      - run: echo work
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "case-varied secrets: inherit fails the same as the bare spelling" 1 $?

# The opposite direction: `read-all` quoted is the same value to GitHub as
# unquoted, so rejecting it as unrecognized is a false positive on valid input.
d="$(mkdir_case pass-quoted-scalar-permissions)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions: "read-all"
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a quoted read-all is read as the scalar it is" 0 $?

# `permissions:` is the parse boundary's one flow-mapping exception, so pin
# what that exception actually does. `{}` reading as read-only is covered
# above; a NON-empty flow mapping is read as an unrecognized level, which
# disqualifies the job exactly like `write` rather than being waved through.
d="$(mkdir_case fail-flow-mapping-permissions)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions: {contents: read}
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a non-empty flow-mapping permissions value cannot be proven read-only" 1 $?
assert_contains "the unrecognized level is named" "unrecognized" "$out"

# The job-level spelling takes the same path — a flow mapping there is not a
# way to escape the effective-permissions computation.
d="$(mkdir_case fail-flow-mapping-job-permissions)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  pull_request:
permissions:
  contents: read
jobs:
  x:
    runs-on: ubuntu-latest
    permissions: {contents: write}
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a job-level flow-mapping permissions value is disqualifying too" 1 $?
assert_contains "the job is named" "job 'x'" "$out"

# The other direction, and the reason this is a verdict rather than a parse
# failure: a workflow the guard never judges on permissions grounds must not
# fail over the SHAPE of a key that is out of its scope.
d="$(mkdir_case pass-flow-mapping-push-only)"
cat >"$d/x.yml" <<'EOF'
---
name: x
"on":
  push:
permissions: {contents: write}
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "a flow-mapping permissions value in a push-only workflow is out of scope" 0 $?

# ---------------------------------------------------------------------------
# Parser robustness — shapes common in the wild that the parser derives rather
# than hardcodes. Each plants the SAME violation (a write-permission
# escalation reachable from pull_request), so a regression that quietly stops
# parsing one of these shapes shows up as a missed violation, not a pass.
# ---------------------------------------------------------------------------

# probe_shape <name> <file-content> — assert the planted violation is caught.
probe_shape() {
  d="$TMP/$1"
  mkdir -p "$d"
  # %b, not %s: the CRLF shape below carries literal \r escapes.
  printf '%b' "$2" >"$d/x.yml"
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "$1: the planted write escalation is caught" 1 $?
  assert_contains "$1: the job is named" "job 'x'" "$out"
}

# `on:` unquoted. YAML 1.1 reads a bare `on` as the boolean true; GitHub
# accepts it and it is the most common spelling in the wild.
probe_shape shape-unquoted-on 'name: x
on:
  pull_request:
permissions:
  contents: write
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
'

# Four-space indentation throughout: the structural indents are derived from
# the first child of each block, never assumed to be 2.
probe_shape shape-four-space '---
name: x
"on":
    pull_request:
permissions:
    contents: write
jobs:
    x:
        runs-on: ubuntu-latest
        steps:
            - run: echo x
'

# Top-level keys out of order: `permissions:` after `jobs:` must still apply
# to every job (mapping order carries no meaning in YAML).
probe_shape shape-perms-after-jobs '---
name: x
"on":
  pull_request:
jobs:
  x:
    runs-on: ubuntu-latest
    steps:
      - run: echo x
permissions:
  contents: write
'

# CRLF line endings must not leave a stray \r on parsed values (which would
# make `write` compare unequal to `write` and read as unrecognized instead).
probe_shape shape-crlf '---\r
name: x\r
"on":\r
  pull_request:\r
permissions:\r
  contents: write\r
jobs:\r
  x:\r
    runs-on: ubuntu-latest\r
    steps:\r
      - run: echo x\r
'

# A workflow file the parser cannot READ is not a clean tree. Skipped where
# mode 000 does not deny the running user a read and the case cannot be staged.
d="$(mkdir_case fail-unreadable)"
printf 'name: x\n' >"$d/x.yml"
chmod 000 "$d/x.yml"
if hermetic_access_denied r "$d/x.yml"; then
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "an unreadable workflow file fails closed" 1 $?
else
  echo "skip: unreadable workflow file: the running user still reads $d/x.yml under mode 000"
fi
chmod 644 "$d/x.yml"

# ---------------------------------------------------------------------------
# The same-repo exception: a job gated, at its own `if:`, on the PR's head
# repository being this repository may hold write permissions and a stored
# secret under `pull_request`. Every other reachable shape stays refused.
# ---------------------------------------------------------------------------

# sr_case <name> <job-if-lines> [<extra-top-lines> [<triggers>]]: writes a
# one-job pull_request workflow holding write permissions and a stored secret.
sr_case() {
  d="$(mkdir_case "$1")"
  {
    printf '%s\n' '---' 'name: review' '"on":'
    printf '%s\n' "${4:-  pull_request:}"
    printf '%s\n' "${3:-}" 'permissions: {}' 'jobs:' '  review:'
    printf '%s\n' "$2"
    # shellcheck disable=SC2016 # the workflow expression is literal text
    printf '%s\n' '    permissions:' '      contents: read' '      pull-requests: write' \
      '    runs-on: ubuntu-latest' '    steps:' '      - run: ./review.sh' '        env:' \
      '          KEY: ${{ secrets.REVIEW_KEY }}'
  } >"$d/review.yml"
}
SR_CLAUSE='github.event.pull_request.head.repo.full_name == github.repository'

sr_case sr-pass-block "    if: >-
      $SR_CLAUSE
      && github.event.pull_request.user.login != 'bot'"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a block-scalar job if with the clause passes" 0 $?

sr_case sr-pass-inline "    if: $SR_CLAUSE"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an inline job if with the clause passes" 0 $?

# Spacing outside a string does not change what the clause compares.
sr_case sr-pass-spaced "    if: github.event.pull_request.head.repo.full_name  ==  github.repository"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the clause with doubled spaces passes" 0 $?

sr_case sr-fail-none "    runs-on-placeholder: x"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: no clause still fails" 1 $?
assert_contains "same-repo exception: no clause names the secret" "REVIEW_KEY" "$out"

sr_case sr-fail-neq "    if: github.event.pull_request.head.repo.full_name != github.repository"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an inverted clause fails" 1 $?

sr_case sr-fail-negated "    if: !(github.event.pull_request.head.repo.full_name == github.repository)"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a negated clause fails" 1 $?

sr_case sr-fail-comment "    # $SR_CLAUSE
    if: github.event.pull_request.draft == false"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a clause only in a comment fails" 1 $?

sr_case sr-fail-or "    if: $SR_CLAUSE || github.event_name == 'push'"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a clause joined by || fails" 1 $?

sr_case sr-fail-owner "    if: github.event.pull_request.head.repo.full_name == github.repository_owner"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a repository_owner comparison fails" 1 $?

sr_case sr-fail-wr-clause "    if: github.event.workflow_run.head_repository.full_name == github.repository"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the workflow_run clause does not count" 1 $?

sr_case sr-fail-target "    if: $SR_CLAUSE" "" "  pull_request:
  pull_request_target:"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: pull_request_target still fails" 1 $?
assert_contains "same-repo exception: pull_request_target is named" "pull_request_target" "$out"

sr_case sr-pass-reversed "    if: github.repository == github.event.pull_request.head.repo.full_name"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the reversed operand order passes" 0 $?

sr_case sr-pass-wrapped "    if: \${{ $SR_CLAUSE }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a \${{ }}-wrapped clause passes" 0 $?

sr_case sr-pass-later-conjunct "    if: github.event.pull_request.draft == false
      && $SR_CLAUSE"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the clause as a later && conjunct passes" 0 $?

sr_case sr-fail-eq-false "    if: \${{ $SR_CLAUSE == false }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the clause compared to false fails" 1 $?

sr_case sr-fail-paren-eq-false "    if: \${{ ($SR_CLAUSE) == false }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a parenthesised clause compared to false fails" 1 $?

sr_case sr-fail-wide-negation "    if: !(github.actor == 'x' && $SR_CLAUSE)"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a negation wider than the clause fails" 1 $?

sr_case sr-fail-split-negation "    if: >-
      !(
      $SR_CLAUSE
      )"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a negation split across lines fails" 1 $?

sr_case sr-fail-string-literal "    if: \"'$SR_CLAUSE'\""
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the clause as a string literal fails" 1 $?

sr_case sr-fail-and-in-string "    if: \${{ github.event_name != 'x && $SR_CLAUSE && y' }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a clause between && inside a string fails" 1 $?

sr_case sr-pass-string-operand "    if: github.event.pull_request.user.login != 'a && b'
      && $SR_CLAUSE"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a string operand with && beside the clause passes" 0 $?
for sr_op in '||' '(' ')'; do
  sr_case sr-pass-string-op "    if: >-
      github.event.pull_request.user.login != 'a $sr_op b'
      && $SR_CLAUSE"
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "same-repo exception: a string operand holding $sr_op beside the clause passes" 0 $?
done

sr_case sr-fail-later-or "    if: >-
      $SR_CLAUSE
      && github.event.pull_request.draft == false
      || github.event_name == 'push'"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an || on a later line of the if fails" 1 $?
assert_contains "same-repo exception: a refused gate still names the secret" "REVIEW_KEY" "$out"

sr_case sr-fail-mixed-template "    if: \${{ $SR_CLAUSE }} && \${{ github.actor }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an if mixing text with a \${{ }} template fails" 1 $?
assert_contains "same-repo exception: a mixed-template if names the secret" "REVIEW_KEY" "$out"

sr_case sr-fail-mixed-template-first "    if: \${{ github.actor }} && \${{ $SR_CLAUSE }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a mixed template with the clause second fails" 1 $?

sr_case sr-fail-dquote-and "    if: github.actor == \"a && $SR_CLAUSE && y\""
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a clause between && inside double quotes fails" 1 $?

sr_case sr-fail-hash-or "    if: $SR_CLAUSE && 'x#' || true"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an || hidden after a # in a string fails" 1 $?
assert_contains "same-repo exception: a # in the if still names the secret" "REVIEW_KEY" "$out"

sr_case sr-fail-hash-or-block "    if: |
      $SR_CLAUSE && 'a #' ||
      true"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: an || hidden after a # in a block scalar fails" 1 $?

sr_case sr-fail-negated-middle "    if: !(true && $SR_CLAUSE && true)"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a negation spanning the clause as a middle conjunct fails" 1 $?
assert_contains "same-repo exception: a middle-conjunct negation names the secret" "REVIEW_KEY" "$out"

sr_case sr-fail-paren-middle "    if: github.actor == (github.actor && $SR_CLAUSE && true)"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a parenthesis spanning the clause as a middle conjunct fails" 1 $?

sr_case sr-pass-balanced-call "    if: !contains(github.event.pull_request.labels.*.name, 'skip')
      && $SR_CLAUSE"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a balanced call beside the clause passes" 0 $?

sr_case sr-fail-negated-name "    if: !($SR_CLAUSE)"
out="$("$GUARD" "$d" 2>&1)"
assert_contains "same-repo exception: a negated clause still names the secret" "REVIEW_KEY" "$out"

d="$(mkdir_case sr-fail-step-if)"
cat >"$d/review.yml" <<EOF
---
name: review
"on":
  pull_request:
permissions: {}
jobs:
  review:
    permissions:
      contents: read
      pull-requests: write
    runs-on: ubuntu-latest
    steps:
      - if: $SR_CLAUSE
        run: echo gated
      - run: ./review.sh
        env:
          KEY: \${{ secrets.REVIEW_KEY }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a step-level clause does not gate the job" 1 $?

d="$(mkdir_case sr-fail-other-job)"
cat >"$d/review.yml" <<EOF
---
name: review
"on":
  pull_request:
permissions: {}
jobs:
  gated:
    if: $SR_CLAUSE
    permissions:
      contents: read
    runs-on: ubuntu-latest
    steps:
      - run: echo gated
  open:
    permissions:
      contents: read
    runs-on: ubuntu-latest
    steps:
      - run: ./review.sh
        env:
          KEY: \${{ secrets.REVIEW_KEY }}
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: the clause on one job does not cover another" 1 $?
assert_contains "same-repo exception: the other job's secret is what fails" "REVIEW_KEY" "$out"

d="$(mkdir_case sr-fail-top-env)"
cat >"$d/review.yml" <<EOF
---
name: review
"on":
  pull_request:
permissions: {}
env:
  KEY: \${{ secrets.REVIEW_KEY }}
jobs:
  review:
    if: $SR_CLAUSE
    permissions:
      contents: read
    runs-on: ubuntu-latest
    steps:
      - run: ./review.sh
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: a secret outside any gated job still fails" 1 $?

d="$(mkdir_case sr-fail-inherit)"
cat >"$d/review.yml" <<EOF
---
name: review
"on":
  pull_request:
permissions: {}
jobs:
  review:
    if: $SR_CLAUSE
    permissions:
      contents: read
    uses: ./.github/workflows/callee.yml
    secrets: inherit
EOF
cat >"$d/callee.yml" <<'EOF'
---
name: callee
"on":
  workflow_call:
permissions:
  contents: read
jobs:
  c:
    runs-on: ubuntu-latest
    steps:
      - run: echo c
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: secrets: inherit still fails" 1 $?

d="$(mkdir_case sr-fail-no-perms)"
cat >"$d/review.yml" <<EOF
---
name: review
"on":
  pull_request:
jobs:
  review:
    if: $SR_CLAUSE
    runs-on: ubuntu-latest
    steps:
      - run: echo x
EOF
out="$("$GUARD" "$d" 2>&1)"
assert_exit "same-repo exception: undeclared permissions still fail" 1 $?

# ---------------------------------------------------------------------------
# Usage and the real tree.
# ---------------------------------------------------------------------------

out="$("$GUARD" too many args 2>&1)"
assert_exit "too many arguments is a usage error" 2 $?

out="$("$GUARD" "$REPO_ROOT/.github/workflows" 2>&1)"
assert_exit "the repo's own workflows pass" 0 $?

# macOS CI runs only on a push to main and never on a pull request
# (universal-binary REQ-B1.7): the real workflow wakes on no pull-request event
# that existed only to start macOS, gates both macOS jobs and the check job's
# macOS step on the push event, and plans or reuses no macOS run for a pull
# request.
CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
grep -qxF '    types: [opened, reopened, synchronize]' "$CI_YML"
assert_exit "ci.yml wakes on pull_request opened, reopened and synchronize only" 0 $?
# Each turn is read from the last job its macOS job waits on: macos-smoke waits
# minutes longer than macos-suite, so plan's turn would be out of date there.
for turn in macos-suite:plan macos-smoke:core-dist; do
  n_gate="$(awk -v j="  ${turn%%:*}:" '/^  [A-Za-z0-9_-]+:$/ { on = ($0 == j) } on' "$CI_YML" \
    | grep -cxF "    if: \${{ github.event_name == 'push' && needs.${turn#*:}.outputs.mac_turn != 'superseded' }}")"
  assert_exit "ci.yml gates ${turn%%:*} on the push event and ${turn#*:}'s turn" 1 "$n_gate"
  n_out="$(awk -v j="  ${turn#*:}:" '/^  [A-Za-z0-9_-]+:$/ { on = ($0 == j) } on' "$CI_YML" \
    | grep -cxF "      mac_turn: \${{ steps.turn.outputs.mac_turn }}")"
  assert_exit "ci.yml's ${turn#*:} job hands on the turn it reads" 1 "$n_out"
done
n_gate="$(awk '/^      - name: macOS results$/ { on = 1; next } /^      - / { on = 0 } on' "$CI_YML" \
  | grep -cxF "        if: \${{ github.event_name == 'push' }}")"
assert_exit "ci.yml gates the check job's macOS step on the push event alone" 1 "$n_gate"
for gone in 'mac_run ' suite_run reuse_run ready_for_review labeled; do
  grep -qF -- "$gone" "$CI_YML"
  assert_exit "ci.yml no longer names $gone" 1 $?
done
# The label that used to start macOS on a draft is named nowhere a reader or a
# script would act on it. The name is assembled so this file is no match.
retired_label="ci-""macos"
git -C "$REPO_ROOT" grep -qF -- "$retired_label" -- scripts tests docs .github
assert_exit "the retired macOS label is named nowhere under scripts, tests, docs or .github" 1 $?

# The default argument resolves to the repo's workflow directory, so a bare
# invocation from anywhere gives the same verdict as the explicit one.
out="$(cd "$TMP" && "$GUARD" 2>&1)"
assert_exit "the default workflows dir resolves to the repo's" 0 $?

# ---------------------------------------------------------------------------
# The platform matrix (--matrix; universal-binary REQ-B1.7). Each case is the
# passing matrix below with one edit, so each failure is pinned to that edit.
# ---------------------------------------------------------------------------

# The defaults a case replaces: the macOS job's push gate, the push trigger,
# the per-push concurrency block, and the check job's macOS step.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  PUSH_GATE='    if: ${{ github.event_name == '"'push'"' }}'
  PUSH_TRIGGER='  push:
    branches: [main]'
  PUSH_GROUP='    ${{ github.event_name == '"'push'"' && format('"'ci-push-{0}'"', github.run_id)
    || format('"'ci-{0}'"', github.ref) }}'
  PUSH_CANCEL='${{ github.event_name != '"'push'"' }}'
  TURN_GATE='    if: ${{ github.event_name == '"'push'"' && needs.plan.outputs.mac_turn != '"'superseded'"' }}'
  TURN_STEP='      - run: /bin/sh scripts/ci-mac-results.sh --turn >>"$GITHUB_OUTPUT"'
  CHECK_NEEDS='    needs: [lint, macos-suite, alpine-suite]'
  CHECK_STEP_IF='        if: ${{ github.event_name == '"'push'"' }}'
  CHECK_STEP_ENV='          MACOS_SUITE_RESULT: ${{ needs.macos-suite.result }}'
  CHECK_STEP_RUN='          [ "$MACOS_SUITE_RESULT" = success ]'
}

# matrix_yml: the passing matrix, with the M_* variables spliced in (each a
# run of whole lines; a set one replaces its default, an empty one drops it)
# and the jobs the DROP_* flags remove.
matrix_yml() {
  printf '%s\n' '---' 'name: ci' '"on":' '  pull_request:' "${M_PUSH-$PUSH_TRIGGER}" \
    'permissions:' '  contents: read'
  if [ -z "${DROP_CONCURRENCY:-}" ]; then
    printf '%s\n' 'concurrency:' '  group: >-' "${M_GROUP-$PUSH_GROUP}"
    [ -n "${DROP_CANCEL:-}" ] || printf '%s\n' "  cancel-in-progress: ${M_CANCEL-$PUSH_CANCEL}"
  fi
  printf '%s\n' 'jobs:'
  if [ -z "${DROP_UBUNTU:-}" ]; then
    printf '%s\n' '  lint:' '    runs-on: ubuntu-latest'
    [ -z "${M_LINT_JOB:-}" ] || printf '%s\n' "$M_LINT_JOB"
    printf '%s\n' '    steps:' '      - uses: actions/checkout@v6'
    [ -n "${DROP_UBUNTU_SMOKE:-}" ] \
      || printf '%s\n' '      - name: install smoke' '        run: /bin/sh scripts/install-smoke.sh'
    [ -z "${M_LINT_STEP:-}" ] || printf '%s\n' "$M_LINT_STEP"
  fi
  if [ -n "${M_PLAN_STEPS:-}" ]; then
    printf '%s\n' '  plan:' '    runs-on: ubuntu-latest' '    steps:' '      - uses: actions/checkout@v6' "$M_PLAN_STEPS"
  fi
  if [ -z "${DROP_MACOS:-}" ]; then
    printf '%s\n' '  macos-suite:' "    runs-on: ${M_MAC_RUNS_ON:-macos-latest}" "${M_MAC_IF-$PUSH_GATE}"
    [ -z "${M_MAC_JOB:-}" ] || printf '%s\n' "$M_MAC_JOB"
    printf '%s\n' '    steps:' '      - name: shell suite' '        run: |' \
      "${M_MAC_RUN:-          mise run test}"
    [ -n "${DROP_MACOS_SMOKE:-}" ] \
      || printf '%s\n' '      - name: install smoke' '        run: /bin/sh scripts/install-smoke.sh'
  fi
  if [ -z "${DROP_ALPINE:-}" ]; then
    printf '%s\n' '  alpine-suite:' '    runs-on: ubuntu-latest' '    container:' \
      '      image: alpine:3.24.2@sha256:0000' '      options: --init'
    [ -z "${M_ALP_JOB:-}" ] || printf '%s\n' "$M_ALP_JOB"
    printf '%s\n' '    steps:' '      - name: "setup: packages"' '        run: apk add bash' \
      '      - name: shell suite' "        run: su suite -c 'mise run test'"
    [ -n "${DROP_ALPINE_SMOKE:-}" ] \
      || printf '%s\n' '      - name: install smoke' '        run: /bin/sh scripts/install-smoke.sh'
    [ -z "${M_ALP_STEP:-}" ] || printf '%s\n' "$M_ALP_STEP"
  fi
  if [ -z "${DROP_CHECK:-}" ]; then
    # shellcheck disable=SC2016 # a literal GitHub expression
    printf '%s\n' '  check:' "${M_CHECK_NEEDS-$CHECK_NEEDS}" '    if: ${{ !cancelled() }}' \
      '    runs-on: ubuntu-latest' '    steps:' '      - name: Linux results' '        run: echo ok'
    [ -n "${DROP_CHECK_STEP:-}" ] \
      || printf '%s\n' "      - name: ${M_CHECK_STEP_NAME:-macOS results}" "${M_CHECK_STEP_IF-$CHECK_STEP_IF}" \
        '        env:' "${M_CHECK_STEP_ENV-$CHECK_STEP_ENV}" '        run: |' "${M_CHECK_STEP_RUN-$CHECK_STEP_RUN}"
  fi
}

# matrix_case <label> <exit> <needle> [VAR=value...]: write the matrix with
# the given edits into a fresh directory and assert the guard's verdict.
matrix_case() {
  label="$1" want="$2" needle="$3"
  shift 3
  mc_n=$((${mc_n:-0} + 1))
  d="$(mkdir_case "matrix-$mc_n")"
  (
    # Each argument is a NAME=value pair, exported as written.
    # shellcheck disable=SC2163
    for kv in "$@"; do export "$kv"; done
    matrix_yml
  ) >"$d/ci.yml"
  out="$("$GUARD" --matrix ci.yml "$d" 2>&1)"
  assert_exit "$label" "$want" $?
  [ -z "$needle" ] || assert_contains "$label (names it)" "$needle" "$out"
}

matrix_case "matrix: the three platform jobs, each blocking, pass" 0 \
  "holds the platform matrix"
matrix_case "matrix: continue-on-error false passes" 0 "" \
  "M_ALP_STEP=        continue-on-error: false"
matrix_case "matrix: a captured status (|| rc=\$?) is not a soft step" 0 "" \
  'M_MAC_RUN=          mise run test || rc=$?'
# shellcheck disable=SC2016 # a literal GitHub expression
matrix_case "matrix: an always() gate on an Ubuntu job passes" 0 "" \
  'M_LINT_JOB=    if: ${{ always() }}'
matrix_case "matrix: setup steps and the bake-off harness are in the Alpine scope" 0 "" \
  "M_ALP_STEP=      - name: \"setup: the harness inputs\"
        run: true
      - name: bake-off harness
        run: mise run substrate:bakeoff"

matrix_case "matrix: a step-level continue-on-error fails" 1 "continue-on-error" \
  "M_ALP_STEP=        continue-on-error: true"
matrix_case "matrix: a job-level continue-on-error fails" 1 "continue-on-error" \
  "M_MAC_JOB=    continue-on-error: true"
# shellcheck disable=SC2016 # a literal GitHub expression
matrix_case "matrix: an expression continue-on-error fails" 1 "continue-on-error" \
  'M_MAC_JOB=    continue-on-error: ${{ true }}'
matrix_case "matrix: || true in a run block fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || true"
matrix_case "matrix: || : in a run block fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test ||:"
matrix_case "matrix: a branch filter on the macOS job fails" 1 "carries a job-level" \
  "M_MAC_IF=    if: github.head_ref == 'planwright/x'"
# The one job-level if a macOS job carries, and must: the push event, alone
# (REQ-B1.7). Without it a pull_request event reaches the job; widened, it
# stops running on some push to main.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  matrix_case "matrix: the bare push gate on the macOS job passes, its install smoke still counted" 0 \
    "holds the platform matrix" \
    "M_MAC_IF=    if: github.event_name == 'push'"
  matrix_case "matrix: a block-scalar push gate on the macOS job passes" 0 \
    "holds the platform matrix" \
    "M_MAC_IF=    if: >-
      github.event_name == 'push'"
  matrix_case "matrix: a macOS job with no job-level if is reachable from pull_request" 1 \
    "reachable from a \`pull_request\` event" "M_MAC_IF="
  matrix_case "matrix: a macOS job gated on always() is reachable from pull_request" 1 \
    "reachable from a \`pull_request\` event" 'M_MAC_IF=    if: ${{ always() }}'
  matrix_case "matrix: a macOS job gated on the pull_request event fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: github.event_name == 'pull_request'"
  matrix_case "matrix: a macOS job gated on anything but the push event fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: github.event_name != 'push'"
  matrix_case "matrix: the push gate joined to another condition on the macOS job fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: github.event_name == 'push' && github.head_ref == 'planwright/x'"
  matrix_case "matrix: a push gate widened to pull requests over two lines fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: >-
      github.event_name == 'push'
      || github.event.pull_request.draft == false"
  matrix_case "matrix: the old plan-job mac_run gate on the macOS job fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: needs.plan.outputs.mac_run == 'true'"
  matrix_case "matrix: the push gate on the Alpine job fails" 1 "carries a job-level" \
    "M_ALP_JOB=    if: github.event_name == 'push'"
  matrix_case "matrix: the push gate on the Ubuntu job leaves its install smoke gated" 1 "install smoke" \
    "M_LINT_JOB=    if: github.event_name == 'push'"
  matrix_case "matrix: a macOS job needing a job a push can skip fails" 1 "can skip it on a push to main" \
    "M_MAC_JOB=    needs: plan" \
    "M_LINT_STEP=  plan:
    if: github.event.pull_request.draft == false
    runs-on: ubuntu-latest
    steps:
      - run: echo plan"
  matrix_case "matrix: a macOS job needing an ungated job passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: [plan]" \
    "M_LINT_STEP=  plan:
    runs-on: ubuntu-latest
    steps:
      - run: echo plan"
  matrix_case "matrix: a gated job behind an ungated need of the macOS job still fails" 1 "can skip it on a push to main" \
    "M_MAC_JOB=    needs:
      - dist" \
    "M_LINT_STEP=  plan:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    steps:
      - run: echo plan
  dist:
    needs: plan
    runs-on: ubuntu-latest
    steps:
      - run: echo dist"
}
# A Linux job runs on every pull-request run: no job-level if on an Alpine job.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  matrix_case "matrix: any job-level if on the Alpine job fails" 1 "carries a job-level" \
    'M_ALP_JOB=    if: ${{ !cancelled() }}'
  matrix_case "matrix: the old plan-job suite_run gate on the Alpine job fails" 1 "carries a job-level" \
    "M_ALP_JOB=    if: needs.plan.outputs.suite_run == 'true'"
}

# Every push to main runs the macOS jobs: the push trigger is main, unfiltered.
matrix_case "matrix: a workflow with no push trigger fails" 1 "no \`push\` trigger" "M_PUSH="
matrix_case "matrix: a push trigger with no branch filter fails" 1 "exactly \`branches: [main]\`" \
  "M_PUSH=  push:"
matrix_case "matrix: a push trigger on another branch as well fails" 1 "exactly \`branches: [main]\`" \
  "M_PUSH=  push:
    branches: [main, release]"
matrix_case "matrix: a push trigger on another branch only fails" 1 "exactly \`branches: [main]\`" \
  "M_PUSH=  push:
    branches: [release]"
matrix_case "matrix: a path filter on the push trigger fails" 1 "exactly \`branches: [main]\`" \
  "M_PUSH=  push:
    branches: [main]
    paths-ignore: ['docs/**']"
matrix_case "matrix: a block-style branch list on the push trigger fails closed" 1 "exactly \`branches: [main]\`" \
  "M_PUSH=  push:
    branches:
      - main"
d="$(mkdir_case matrix-inline-on)"
matrix_yml | sed 's/^"on":$/"on": [push, pull_request]/; /^  pull_request:$/d; /^  push:$/d; /^    branches: \[main\]$/d' >"$d/ci.yml"
out="$("$GUARD" --matrix ci.yml "$d" 2>&1)"
assert_exit "matrix: an inline on: list, which names no push branch, fails" 1 $?
assert_contains "matrix: an inline on: list (names it)" "block-style" "$out"

# Each push to main takes a concurrency group of its own that nothing cancels.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  matrix_case "matrix: a per-push group on one line passes" 0 "holds the platform matrix" \
    "M_GROUP=    \${{ github.event_name == 'push' && format('ci-push-{0}', github.run_id) || format('ci-{0}', github.ref) }}"
  matrix_case "matrix: cancel-in-progress false passes" 0 "holds the platform matrix" "M_CANCEL=false"
  matrix_case "matrix: no cancel-in-progress at all passes (the default cancels nothing)" 0 \
    "holds the platform matrix" DROP_CANCEL=1
  matrix_case "matrix: no concurrency block fails" 1 "no top-level \`concurrency:\` group" DROP_CONCURRENCY=1
  matrix_case "matrix: main pushes sharing the per-ref group fail" 1 "a group of its own" \
    'M_GROUP=    ci-${{ github.ref }}'
  matrix_case "matrix: a push group keyed on the ref fails" 1 "a group of its own" \
    "M_GROUP=    \${{ github.event_name == 'push' && format('ci-push-{0}', github.ref) || format('ci-{0}', github.ref) }}"
  matrix_case "matrix: a per-run group for release commits only fails" 1 "a group of its own" \
    "M_GROUP=    \${{ github.event_name == 'push' && startsWith(github.event.head_commit.message, 'chore: release 1') && format('ci-push-{0}', github.run_id) || format('ci-{0}', github.ref) }}"
  matrix_case "matrix: a per-run group with a later alternative fails" 1 "a group of its own" \
    "M_GROUP=    \${{ github.event_name == 'push' && format('ci-push-{0}', github.run_id) || format('ci-{0}', github.ref) || 'ci' }}"
  matrix_case "matrix: a per-run group for pull requests instead of pushes fails" 1 "a group of its own" \
    "M_GROUP=    \${{ github.event_name == 'pull_request' && format('ci-push-{0}', github.run_id) || format('ci-{0}', github.ref) }}"
  matrix_case "matrix: main pushes cancelling in progress fail" 1 "cancels a run in progress" "M_CANCEL=true"
  matrix_case "matrix: cancelling exactly the pushes fails" 1 "cancels a run in progress" \
    "M_CANCEL=\${{ github.event_name == 'push' }}"
  matrix_case "matrix: an unreadable cancel-in-progress fails closed" 1 "cancels a run in progress" \
    "M_CANCEL=\${{ github.event_name != 'push' || github.ref == 'refs/heads/main' }}"
  matrix_case "matrix: a one-line job-level concurrency group on a Linux job fails" 1 \
    "declares its own \`concurrency:\`" \
    'M_LINT_JOB=    concurrency: lint-${{ github.ref }}'
  matrix_case "matrix: a block job-level concurrency group on a Linux job fails" 1 \
    "declares its own \`concurrency:\`" \
    "M_LINT_JOB=    concurrency:
      group: lint-\${{ github.ref }}
      cancel-in-progress: true"
}

# A newer push to main may cancel an older one's macOS jobs, and only those: a
# macOS job's own group is keyed on the ref, per shard, and spares a release
# commit, whose own run the release gates read, and a re-run or an older push
# arriving late, which must not cancel the newest run's macOS work.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  MAC_RELEASE="startsWith(github.event.head_commit.message, 'chore: release ')"
  MAC_LATE="needs.plan.outputs.mac_turn != 'newest'"
  MAC_EXEMPT="($MAC_RELEASE || github.run_attempt != '1' || $MAC_LATE)"
  # turn_case: matrix_case with the plan job's turn wired to the macOS job.
  turn_case() {
    tc_label=$1 tc_want=$2 tc_needle=$3
    shift 3
    matrix_case "$tc_label" "$tc_want" "$tc_needle" "M_PLAN_STEPS=$TURN_STEP" "M_MAC_IF=$TURN_GATE" "$@"
  }
  MAC_SHARDS='    strategy:
      matrix:
        shard: [1, 2]'
  turn_case "matrix: a macOS job superseded by a newer push to main passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      group: >-
        \${{ $MAC_EXEMPT
        && format('mac-push-{0}-{1}', github.ref, github.run_id)
        || format('mac-push-{0}', github.ref) }}
      cancel-in-progress: true"
  turn_case "matrix: a one-line macOS job group of that shape passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ $MAC_EXEMPT && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a block-scalar macOS job group in the string form passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
    concurrency: >-
      \${{ $MAC_EXEMPT
      && format('m-{0}-{1}', github.ref, github.run_id)
      || format('m-{0}', github.ref) }}"
  turn_case "matrix: a one-line macOS job group continued over lines passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ $MAC_EXEMPT
      && format('m-{0}-{1}', github.ref, github.run_id)
      || format('m-{0}', github.ref) }}"
  turn_case "matrix: a plain macOS job group continued over lines passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      group: \${{ $MAC_EXEMPT
        && format('m-{0}-{1}', github.ref, github.run_id)
        || format('m-{0}', github.ref) }}
      cancel-in-progress: true"
  turn_case "matrix: a sharded macOS job keyed per shard passes" 0 "holds the platform matrix" \
    "M_MAC_JOB=    needs: plan
$MAC_SHARDS
    concurrency:
      group: >-
        \${{ $MAC_EXEMPT
        && format('mac-push-{0}-{1}-{2}', github.ref, matrix.shard, github.run_id)
        || format('mac-push-{0}-{1}', github.ref, matrix.shard) }}
      cancel-in-progress: true"
  turn_case "matrix: a sharded macOS job whose shards share one group fails" 1 "each shard" \
    "M_MAC_JOB=    needs: plan
$MAC_SHARDS
    concurrency:
      group: >-
        \${{ $MAC_EXEMPT
        && format('mac-push-{0}-{1}', github.ref, github.run_id)
        || format('mac-push-{0}', github.ref) }}
      cancel-in-progress: true"
  turn_case "matrix: a macOS job group not keyed on the ref fails" 1 "github.ref" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      group: \${{ $MAC_EXEMPT && format('mac-push-{0}', github.run_id) || 'mac-push' }}
      cancel-in-progress: true"
  turn_case "matrix: a macOS job group that cancels a release commit's run fails" 1 "does not give a release commit's run a group" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      group: mac-\${{ github.ref }}
      cancel-in-progress: true"
  turn_case "matrix: a macOS job group that lets a re-run join the shared group fails" 1 "does not give a re-run a group" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      group: >-
        \${{ ($MAC_RELEASE || $MAC_LATE)
        && format('mac-push-{0}-{1}', github.ref, github.run_id)
        || format('mac-push-{0}', github.ref) }}
      cancel-in-progress: true"
  turn_case "matrix: a macOS job group an older push can still join fails" 1 "keep an older push out" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ ($MAC_RELEASE || github.run_attempt != '1') && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a macOS job group that keeps the newest push out instead fails" 1 "keep an older push out" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ ($MAC_RELEASE || github.run_attempt != '1' || needs.plan.outputs.mac_turn == 'newest') && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a macOS job concurrency with no group fails" 1 "no \`group\`" \
    "M_MAC_JOB=    needs: plan
    concurrency:
      cancel-in-progress: true"
  # Every word in place, each in the wrong place.
  MAC_SHAPE="outside the one shape"
  turn_case "matrix: a macOS job group with its branches swapped fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ $MAC_EXEMPT && format('m-{0}', github.ref) || format('m-{0}-{1}', github.ref, github.run_id) }}"
  turn_case "matrix: a macOS job group with its condition negated fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ !$MAC_EXEMPT && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a sharded macOS job keyed per shard in one branch only fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
$MAC_SHARDS
    concurrency: \${{ $MAC_EXEMPT && format('m-{0}-{1}-{2}', github.ref, matrix.shard, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a macOS job group naming the words only as text after a fixed group fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
    concurrency: mac-push \${{ '' }} $MAC_EXEMPT github.ref matrix.shard github.run_id"
  turn_case "matrix: a macOS job group whose run_id no placeholder uses fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ $MAC_EXEMPT && format('m-{0}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  # The turn itself: read by the last step of a job this one needs, and the same
  # one in the group and the gate.
  MAC_GROUP="    concurrency: \${{ $MAC_EXEMPT && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a macOS job reading the turn of a job it does not need fails" 1 "which it does not need" \
    "M_MAC_JOB=$MAC_GROUP"
  turn_case "matrix: a macOS job group with a turn and the bare push gate fails" 1 "does not skip a superseded commit" \
    "M_MAC_IF=$PUSH_GATE" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a macOS job gated on another job's turn than its group's fails" 1 "does not skip a superseded commit" \
    "M_MAC_IF=${TURN_GATE/needs.plan/needs.lint}" "M_MAC_JOB=    needs: [plan, lint]
$MAC_GROUP"
  turn_case "matrix: a turn read before the job's last step fails" 1 "whose last step is not" \
    "M_PLAN_STEPS=$TURN_STEP
      - run: echo later" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a turn job that never reads the turn fails" 1 "whose last step is not" \
    "M_PLAN_STEPS=      - run: echo \"mac_turn=newest\" >>\"\$GITHUB_OUTPUT\"" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a macOS job with a turn in its gate and no group fails" 1 "declares no \`concurrency:\`" \
    "M_MAC_JOB=    needs: plan"
  turn_case "matrix: a gate that skips every commit but a superseded one fails" 1 "carries a job-level" \
    "M_MAC_IF=${TURN_GATE/!=/==}" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a gate that skips an unknown turn too fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: \${{ github.event_name == 'push' && needs.plan.outputs.mac_turn == 'newest' }}" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a turn gate with a further condition after it fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: \${{ github.event_name == 'push' && needs.plan.outputs.mac_turn != 'superseded' || true }}" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a turn gate with a further condition before it fails" 1 "carries a job-level" \
    "M_MAC_IF=    if: \${{ always() || github.event_name == 'push' && needs.plan.outputs.mac_turn != 'superseded' }}" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a turn read that is never handed on fails" 1 "whose last step is not" \
    "M_PLAN_STEPS=      - run: /bin/sh scripts/ci-mac-results.sh --turn" "M_MAC_JOB=    needs: plan
$MAC_GROUP"
  turn_case "matrix: a macOS job group with a further condition on its turn fails" 1 "$MAC_SHAPE" \
    "M_MAC_JOB=    needs: plan
    concurrency: \${{ ($MAC_RELEASE || github.run_attempt != '1' || $MAC_LATE && false) && format('m-{0}-{1}', github.ref, github.run_id) || format('m-{0}', github.ref) }}"
  turn_case "matrix: a macOS job needing a job its own turn can skip fails" 1 "can skip it on a push to main" \
    "M_LINT_JOB=$TURN_GATE
    needs: plan" "M_MAC_JOB=    needs: [plan, lint]
$MAC_GROUP"
  matrix_case "matrix: a turn gate on the Ubuntu job leaves its install smoke gated" 1 "install smoke" \
    "M_PLAN_STEPS=$TURN_STEP" "M_LINT_JOB=$TURN_GATE
    needs: plan"
}

# The check job joins the macOS results on a main run.
# shellcheck disable=SC2016 # literal GitHub expressions
{
  matrix_case "matrix: a block-style needs list on the check job passes" 0 "holds the platform matrix" \
    "M_CHECK_NEEDS=    needs:
      - lint
      - macos-suite
      - alpine-suite"
  matrix_case "matrix: no check job fails" 1 "no \`check\` job" DROP_CHECK=1
  matrix_case "matrix: a check job that does not need the macOS job fails" 1 "does not need macOS job" \
    "M_CHECK_NEEDS=    needs: [lint, alpine-suite]"
  matrix_case "matrix: a check job with no needs fails" 1 "does not need macOS job" "M_CHECK_NEEDS="
  matrix_case "matrix: a check job with no macOS results step skips the macOS result on main" 1 \
    "no \`macOS results\` step" DROP_CHECK_STEP=1
  matrix_case "matrix: the macOS results step under another name fails" 1 "no \`macOS results\` step" \
    "M_CHECK_STEP_NAME=mac"
  matrix_case "matrix: a macOS results step with no if fails" 1 "must carry \`if: github.event_name == 'push'\`" \
    "M_CHECK_STEP_IF="
  matrix_case "matrix: a macOS results step that runs on pull requests only fails" 1 \
    "must carry \`if: github.event_name == 'push'\`" \
    "M_CHECK_STEP_IF=        if: github.event_name == 'pull_request'"
  matrix_case "matrix: a macOS results step switched off fails" 1 "must carry \`if: github.event_name == 'push'\`" \
    'M_CHECK_STEP_IF=        if: ${{ false }}'
  matrix_case "matrix: a macOS results step narrowed past the push event fails" 1 \
    "must carry \`if: github.event_name == 'push'\`" \
    "M_CHECK_STEP_IF=        if: github.event_name == 'push' && github.actor == 'x'"
  matrix_case "matrix: a macOS results step that reads no macOS result fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_ENV=          LINT_RESULT: ${{ needs.lint.result }}'
  matrix_case "matrix: a macOS results step that reads the result and never tests it fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          echo "$MACOS_SUITE_RESULT"'
  matrix_case "matrix: a macOS results step that accepts a skip fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          [ "$MACOS_SUITE_RESULT" != failure ]'
  matrix_case "matrix: a macOS results step that swallows its failure fails" 1 "swallows a failure" \
    'M_CHECK_STEP_RUN=          [ "$MACOS_SUITE_RESULT" = success ] || true'
  matrix_case "matrix: a macOS results step handing each result to the verdict script passes" 0 \
    "holds the platform matrix" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh \
            "macos-suite=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: the verdict script on one run line passes" 0 "holds the platform matrix" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh "macos-suite=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: the verdict script handed the result under another job's name fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh "macos-smoke=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: the verdict script handed no result, the result echoed apart, fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh
          echo "macos-suite=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: the verdict script handed a constant, the result in a trailing comment, fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh x=success # "macos-suite=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: the verdict script handed a constant, the result after a semicolon, fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          /bin/sh scripts/ci-mac-results.sh x=success; : "macos-suite=$MACOS_SUITE_RESULT"'
  matrix_case "matrix: a success test only echoed fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    "M_CHECK_STEP_RUN=          echo '[ \"\$MACOS_SUITE_RESULT\" = success ]'"
  matrix_case "matrix: a success test behind a constant one that passes fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          [ success = success ] || [ "$MACOS_SUITE_RESULT" = success ]'
  matrix_case "matrix: success tests joined by && over a continued line pass" 0 "holds the platform matrix" \
    'M_CHECK_STEP_RUN=          [ "$MACOS_SUITE_RESULT" = success ] && \
            [ "$MACOS_SUITE_RESULT" = success ]'
  matrix_case "matrix: the verdict script named only in a comment fails" 1 \
    "does not require \`needs.macos-suite.result\`" \
    'M_CHECK_STEP_RUN=          # /bin/sh scripts/ci-mac-results.sh "macos-suite=$MACOS_SUITE_RESULT"
          true'
  matrix_case "matrix: a second macOS job the check job's step does not test fails" 1 \
    "does not require \`needs.macos-smoke.result\`" \
    "M_CHECK_NEEDS=    needs: [lint, macos-suite, macos-smoke, alpine-suite]" \
    "M_LINT_STEP=  macos-smoke:
    runs-on: macos-latest
    if: github.event_name == 'push'
    steps:
      - run: echo smoke"
}
matrix_case "matrix: a job-level if naming a platform fails" 1 "naming a platform" \
  "M_LINT_JOB=    if: runner.os == 'Linux'"
matrix_case "matrix: a block-scalar job-level if naming a platform fails" 1 "naming a platform" \
  "M_LINT_JOB=    if: >-
      matrix.os != 'macos-latest'"
matrix_case "matrix: a step-level if naming a platform fails" 1 "naming a platform" \
  "M_LINT_STEP=      - name: mac only
        if: runner.os == 'macOS'
        run: true"
matrix_case "matrix: no Ubuntu job fails" 1 "no Ubuntu job" DROP_UBUNTU=1 DROP_CHECK=1
matrix_case "matrix: no macOS job fails" 1 "no macOS job" DROP_MACOS=1
# shellcheck disable=SC2016 # literal GitHub expressions
{
  matrix_case "matrix: a self-hosted Mac with a hosted macOS fallback is a macOS job" 0 \
    "holds the platform matrix" \
    "M_MAC_RUNS_ON=\${{ needs.plan.outputs.mac_runner == 'self-hosted' && fromJSON('[\"self-hosted\", \"macOS\", \"ARM64\", \"offload-mac-ci\"]') || 'macos-latest' }}"
  matrix_case "matrix: a self-hosted Mac falling back to Ubuntu is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ needs.plan.outputs.mac_runner == 'self-hosted' && fromJSON('[\"self-hosted\", \"macOS\"]') || 'ubuntu-latest' }}"
  matrix_case "matrix: a self-hosted label list without macOS is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ needs.plan.outputs.mac_runner == 'self-hosted' && fromJSON('[\"self-hosted\", \"offload-mac-ci\"]') || 'macos-latest' }}"
  matrix_case "matrix: a hosted label list without self-hosted is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ needs.plan.outputs.mac_runner == 'self-hosted' && fromJSON('[\"linux\", \"macOS\"]') || 'macos-latest' }}"
  matrix_case "matrix: a bare self-hosted label list has no hosted fallback" 1 "no macOS job" \
    "M_MAC_RUNS_ON=[self-hosted, macOS, offload-mac-ci]"
  matrix_case "matrix: a fallback that is not the expression's last term is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ x && fromJSON('[\"self-hosted\", \"macOS\"]') || 'macos-latest' || 'ubuntu-latest' }}"
  matrix_case "matrix: an alternative ahead of the label list is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ 'ubuntu-latest' || x && fromJSON('[\"self-hosted\", \"macOS\"]') || 'macos-latest' }}"
  matrix_case "matrix: a selector other than the plan's routing choice is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ true && fromJSON('[\"self-hosted\", \"macOS\"]') || 'macos-latest' }}"
  matrix_case "matrix: a hosted fallback other than macos-latest is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ needs.plan.outputs.mac_runner == 'self-hosted' && fromJSON('[\"self-hosted\", \"macOS\"]') || 'macos-13' }}"
  matrix_case "matrix: a second label list is no macOS job" 1 "no macOS job" \
    "M_MAC_RUNS_ON=\${{ fromJSON('[\"self-hosted\", \"linux\"]') && fromJSON('[\"self-hosted\", \"macOS\"]') || 'macos-latest' }}"
}
matrix_case "matrix: no Alpine job fails" 1 "no Alpine job" DROP_ALPINE=1
matrix_case "matrix: no Ubuntu install smoke fails" 1 "no ungated Ubuntu job carries" DROP_UBUNTU_SMOKE=1
matrix_case "matrix: no macOS install smoke fails" 1 "no ungated macOS job carries" DROP_MACOS_SMOKE=1
matrix_case "matrix: no Alpine install smoke fails" 1 "0 \`install smoke\`" DROP_ALPINE_SMOKE=1
matrix_case "matrix: an Alpine step outside the scope fails" 1 "outside the Alpine scope" \
  "M_ALP_STEP=      - name: markdownlint
        run: mise run lint:md"
matrix_case "matrix: an unnamed Alpine step fails" 1 "has a step with no" \
  "M_ALP_STEP=      - run: mise run lint:md"
matrix_case "matrix: a second Alpine shell suite fails" 1 "2 \`shell suite\`" \
  "M_ALP_STEP=      - name: shell suite
        run: mise run test"
matrix_case "matrix: a second Alpine bake-off harness fails" 1 "2 \`bake-off harness\`" \
  "M_ALP_STEP=      - name: bake-off harness
        run: mise run substrate:bakeoff
      - name: bake-off harness
        run: mise run substrate:bakeoff"
matrix_case "matrix: a second Alpine job carrying a second shell suite fails" 1 "2 \`shell suite\`" \
  "M_LINT_STEP=  alpine-two:
    runs-on: ubuntu-latest
    container: alpine:3.24.2
    steps:
      - name: shell suite
        run: true"

# REQ-B1.7: the Alpine scope may span several jobs, each scope step in exactly
# one, and no Alpine job carrying the smoke or the harness is sharded.
SMOKE_JOB="  alpine-smoke:
    runs-on: ubuntu-latest
    container:
      image: alpine:3.24.2@sha256:0000
      options: --init
    steps:
      - name: \"setup: packages\"
        run: apk add bash
      - name: install smoke
        run: su suite -c '/bin/sh scripts/install-smoke.sh'"
SHARDED="    strategy:
      matrix:
        shard: [1, 2]"
matrix_case "matrix: the install smoke in its own Alpine job passes" 0 \
  "holds the platform matrix" DROP_ALPINE_SMOKE=1 "M_LINT_STEP=$SMOKE_JOB"
matrix_case "matrix: a sharded suite job beside an unsharded smoke job passes" 0 \
  "holds the platform matrix" DROP_ALPINE_SMOKE=1 "M_ALP_JOB=$SHARDED" "M_LINT_STEP=$SMOKE_JOB"
matrix_case "matrix: another condition on an Alpine smoke job of its own fails" 1 "carries a job-level" \
  DROP_ALPINE_SMOKE=1 "M_LINT_STEP=  alpine-smoke:
    if: github.event_name == 'push'
${SMOKE_JOB#*alpine-smoke:
}"
matrix_case "matrix: the install smoke in two Alpine jobs fails" 1 "2 \`install smoke\`" \
  "M_LINT_STEP=$SMOKE_JOB"
matrix_case "matrix: the install smoke in a sharded Alpine job fails" 1 "strategy.matrix" \
  "M_ALP_JOB=$SHARDED"
matrix_case "matrix: a whole-strategy expression on the smoke job fails closed" 1 "strategy.matrix" \
  "M_ALP_JOB=    strategy: \$\{\{ fromJSON(needs.plan.outputs.shards) \}\}"
matrix_case "matrix: a folded block-scalar strategy on the smoke job fails closed" 1 "strategy.matrix" \
  "M_ALP_JOB=    strategy: >-
      \${{ fromJSON(needs.plan.outputs.strategy) }}"
matrix_case "matrix: a literal block-scalar strategy on the smoke job fails closed" 1 "strategy.matrix" \
  "M_ALP_JOB=    strategy: |
      \${{ fromJSON(needs.plan.outputs.strategy) }}"
matrix_case "matrix: a matrix after the smoke job's steps fails" 1 "strategy.matrix" \
  "M_ALP_STEP=$SHARDED"
matrix_case "matrix: a flow mapping under strategy on the smoke job fails closed" 1 "strategy.matrix" \
  "M_ALP_JOB=    strategy:
      { matrix: { shard: [1, 2] } }"
matrix_case "matrix: a strategy key with a trailing comment and no matrix passes" 0 "holds the platform matrix" \
  "M_ALP_JOB=    strategy:  # note
      fail-fast: false"
matrix_case "matrix: a strategy without a matrix on the smoke job passes" 0 "holds the platform matrix" \
  "M_ALP_JOB=    strategy:
      fail-fast: false"
matrix_case "matrix: a sharded Alpine job of its own carrying the smoke fails" 1 "strategy.matrix" \
  DROP_ALPINE_SMOKE=1 "M_LINT_STEP=$SMOKE_JOB
$SHARDED"
matrix_case "matrix: the bake-off harness in a sharded Alpine job fails" 1 "strategy.matrix" \
  "M_ALP_JOB=$SHARDED" DROP_ALPINE_SMOKE=1 "M_ALP_STEP=      - name: bake-off harness
        run: mise run substrate:bakeoff" "M_LINT_STEP=$SMOKE_JOB"
matrix_case "matrix: the bake-off harness in its own unsharded Alpine job passes" 0 \
  "holds the platform matrix" "M_LINT_STEP=  alpine-harness:
    runs-on: ubuntu-latest
    container: alpine:3.24.2
    steps:
      - name: bake-off harness
        run: mise run substrate:bakeoff"
matrix_case "matrix: the bake-off harness in two Alpine jobs fails" 1 "2 \`bake-off harness\`" \
  "M_ALP_STEP=      - name: bake-off harness
        run: mise run substrate:bakeoff" "M_LINT_STEP=  alpine-harness:
    runs-on: ubuntu-latest
    container: alpine:3.24.2
    steps:
      - name: bake-off harness
        run: mise run substrate:bakeoff"
matrix_case "matrix: an unscoped step name in the smoke job fails" 1 "outside the Alpine scope" \
  DROP_ALPINE_SMOKE=1 "M_LINT_STEP=$SMOKE_JOB
      - name: markdownlint
        run: mise run lint:md"

matrix_case "matrix: || true inside a quoted command fails" 1 "swallows a failure" \
  "M_MAC_RUN=          su suite -c 'mise run test || true'"
matrix_case "matrix: || exit 0 fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || exit 0"
matrix_case "matrix: || /bin/true fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || /bin/true"
matrix_case "matrix: || { true; } fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || { true; }"
matrix_case "matrix: set +e in a run block fails" 1 "swallows a failure" \
  "M_MAC_RUN=          set +e"
matrix_case "matrix: a shell without -e fails" 1 "runs without -e" \
  "M_ALP_STEP=        shell: bash {0}"
matrix_case "matrix: a job-default shell without -e fails" 1 "runs without -e" \
  "M_MAC_JOB=    defaults:
      run:
        shell: bash {0}"
matrix_case "matrix: shell: bash passes" 0 "" \
  "M_ALP_STEP=        shell: bash"
matrix_case "matrix: a custom shell carrying -e passes" 0 "" \
  "M_ALP_STEP=        shell: sh -eu {0}"
matrix_case "matrix: if: false on a scope step fails" 1 "can switch it off" \
  "M_ALP_STEP=        if: false"
matrix_case "matrix: a branch filter on a scope step fails" 1 "can switch it off" \
  "M_LINT_STEP=        if: github.head_ref == 'x'"
# shellcheck disable=SC2016 # a literal GitHub expression
matrix_case "matrix: !cancelled() on a scope step passes" 0 "" \
  'M_ALP_STEP=        if: ${{ !cancelled() }}'
matrix_case "matrix: a gated Ubuntu job does not carry the Ubuntu smoke" 1 "no ungated Ubuntu job carries" \
  "M_LINT_JOB=    if: github.event_name == 'push'"
matrix_case "matrix: a multi-line if naming a platform fails" 1 "naming a platform" \
  "M_LINT_JOB=    if: github.ref == 'x' &&
      runner.os == 'Linux'"
matrix_case "matrix: a flow-style step fails closed" 1 "flow-style sequence item" \
  "M_LINT_STEP=      - {name: x, run: false, continue-on-error: true}"
matrix_case "matrix: continue-on-error in a flow mapping fails" 1 "continue-on-error" \
  "M_ALP_STEP=        with: {continue-on-error: true}"
matrix_case "matrix: indentless steps are read" 1 "naming a platform" \
  "M_LINT_STEP=  ubuntu-two:
    runs-on: ubuntu-latest
    steps:
    - name: gated
      if: runner.os == 'macOS'
      run: true"
matrix_case "matrix: a # inside a quoted step name is content" 1 "outside the Alpine scope" \
  "M_ALP_STEP=      - name: \"shell suite # and markdownlint\"
        run: true"
matrix_case "matrix: a registry-qualified Alpine image counts as Alpine" 1 "2 \`shell suite\`" \
  "M_LINT_STEP=  alpine-two:
    runs-on: ubuntu-latest
    container: docker.io/library/alpine:3.24
    steps:
      - name: shell suite
        run: true"
matrix_case "matrix: a reversed block-scalar header is read as a scalar" 0 "" \
  "M_ALP_STEP=      - name: \"setup: x\"
        run: |-2
          continue-on-error: true"
matrix_case "matrix: a job id outside GitHub's grammar fails closed" 1 "outside GitHub's grammar" \
  "M_LINT_STEP=  \"x y\":
    runs-on: ubuntu-latest
    steps:
      - run: true"

tab=$(printf '\t')
matrix_case "matrix: a tab inside an if: hides nothing after it" 1 "can switch it off" \
  "M_ALP_STEP=        if: always()$tab&& false"
matrix_case "matrix: a tab inside a step name hides nothing after it" 1 "outside the Alpine scope" \
  "M_ALP_STEP=      - name: bake-off harness${tab}and markdownlint
        run: true"
matrix_case "matrix: a trailing || continued by true on the next line fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test ||
          true"
matrix_case "matrix: a backslash-continued || true fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || \\
          true"
matrix_case "matrix: set +e on the run: line fails" 1 "swallows a failure" \
  "M_LINT_STEP=      - name: x
        run: set +e; false; true"
matrix_case "matrix: set +o errexit fails" 1 "swallows a failure" \
  "M_MAC_RUN=          set +o errexit"
matrix_case "matrix: continue-on-error in a flow sequence fails" 1 "continue-on-error" \
  "M_LINT_STEP=  flowseq:
    runs-on: ubuntu-latest
    steps: [{run: \"false\", continue-on-error: true}]"
matrix_case "matrix: a # line inside a block-scalar if: is read" 1 "naming a platform" \
  "M_LINT_JOB=    if: >-
      github.ref != '
      # x' || runner.os == 'Linux'"

matrix_case "matrix: a comment line between || and true does not clear the continuation" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test ||
          # why
          true"
matrix_case "matrix: a blank line between || and true does not clear the continuation" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test ||

          true"
matrix_case "matrix: a brace group opened after || fails" 1 "swallows a failure" \
  "M_MAC_RUN=          mise run test || {
          true
          }"
matrix_case "matrix: set +e followed by && fails" 1 "swallows a failure" \
  "M_MAC_RUN=          set +e&& mise run test"
matrix_case "matrix: set +ex fails" 1 "swallows a failure" \
  "M_MAC_RUN=          set +ex"
matrix_case "matrix: a word ending in set is not set +e" 0 "" \
  "M_MAC_RUN=          printf '%s\\\\n' reset +e"
matrix_case "matrix: a flow collection left open on its line fails closed" 1 "left open on its line" \
  "M_LINT_STEP=  flowopen:
    runs-on: ubuntu-latest
    steps: [
      {run: \"false\", continue-on-error: true}
    ]"
matrix_case "matrix: a flow mapping naming continue-on-error: false fails" 1 "continue-on-error" \
  "M_ALP_STEP=        with: {continue-on-error: false}"

d="$(mkdir_case matrix-absent)"
cp "$REPO_ROOT/.github/workflows/pr-title.yml" "$d/"
out="$("$GUARD" --matrix ci.yml "$d" 2>&1)"
assert_exit "matrix: an absent matrix workflow fails closed" 1 $?
assert_contains "matrix: an absent matrix workflow fails closed (names it)" \
  "platform-matrix workflow is absent" "$out"

out="$("$GUARD" --matrix 2>&1)"
assert_exit "matrix: --matrix without a file is a usage error" 2 $?
out="$("$GUARD" --matrix ../ci.yml 2>&1)"
assert_exit "matrix: a --matrix path outside the directory is a usage error" 2 $?
out="$("$GUARD" --matrix ci.txt 2>&1)"
assert_exit "matrix: a --matrix file the posture pass would not parse is a usage error" 2 $?

out="$("$GUARD" --matrix ci.yml "$REPO_ROOT/.github/workflows" 2>&1)"
assert_exit "matrix: the repo's own ci.yml holds the platform matrix" 0 $?

# ---------------------------------------------------------------------------
# PR-Agent: the action skips any event type its pr_actions leave out, so the
# workflow's trigger types and the action's pr_actions must name the same set.
# ---------------------------------------------------------------------------

# pa_case <name> <types-flow-list> <pr_actions-line-or-empty> [<separator>]
# The separator joins GITHUB_ACTION_CONFIG and PR_ACTIONS: "." by default, or
# PR-Agent's other spelling, "__".
pa_case() {
  d="$(mkdir_case "$1")"
  {
    printf '%s\n' '---' 'name: PR-Agent' '"on":' '  pull_request:'
    printf '%s\n' "    types: $2" 'permissions: {}' 'jobs:' '  review:' \
      '    runs-on: ubuntu-latest' '    steps:' '      - name: Review' \
      '        uses: docker://pragent/pr-agent@sha256:0000' '        env:' \
      '          CONFIG.LOG_LEVEL: INFO'
    [ -z "$3" ] || printf '%s\n' "          GITHUB_ACTION_CONFIG${4:-.}PR_ACTIONS: '$3'"
  } >"$d/pr-agent.yml"
}
PA_ALL='ready_for_review, review_requested'
PA_ALL_JSON='["ready_for_review", "review_requested"]'

pa_case pa-agree "[$PA_ALL]" "$PA_ALL_JSON"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: types and pr_actions naming the same set pass" 0 $?

pa_case pa-missing-action "[$PA_ALL]" '["ready_for_review"]'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a pr_actions that omits a trigger type fails" 1 $?
assert_contains "pr-agent: the missing action is named" "review_requested" "$out"

pa_case pa-no-actions "[$PA_ALL]" ""
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a workflow with no pr_actions fails" 1 $?

pa_case pa-extra-action "[$PA_ALL]" '["ready_for_review", "review_requested", "labeled"]'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a pr_actions entry the trigger never delivers fails" 1 $?
assert_contains "pr-agent: the undelivered action is named" "PR_ACTIONS names 'labeled', which the pull_request types never deliver" "$out"

# The bot review runs once per head, on the draft when a review is requested:
# a push-driven trigger burns the review budget on every commit.
# An unfiltered `labeled` is the label fixtures' case below.
for pa_every in opened synchronize reopened unlabeled edited; do
  pa_case "pa-every-$pa_every" "[$PA_ALL, $pa_every]" "[\"ready_for_review\", \"review_requested\", \"$pa_every\"]"
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "pr-agent: a trigger on $pa_every fails" 1 $?
  assert_contains "pr-agent: the push-driven type $pa_every is named" "must not trigger on '$pa_every'" "$out"
done

# The bot-review label starts the review too: `labeled` is accepted only when
# every job's own `if:` holds the label filter as one whole `&&` conjunct.
# pa_label <name> <if-expression-or-empty> [<extra yaml line>...]
PA_LABEL_ALL="$PA_ALL, labeled"
PA_LABEL_JSON='["ready_for_review", "review_requested", "labeled"]'
PA_FILTER="contains(' ready_for_review: review_requested: labeled:bot-review ', format(' {0}:{1} ', github.event.action, github.event.label.name))"
# GitHub reports a skipped job under its raw name, expression and all, so a
# labeled workflow's job name must be the constant the ready gates read the
# opt-out's skip by.
PA_NAME=PR-Agent
PA_JOB_NAME="    name: $PA_NAME"
PA_NAME_EXPR="\${{ github.event.action == 'labeled' && github.event.label.name != 'bot-review' && 'Other label (no review)' || 'PR-Agent' }}"
pa_label() {
  local name="$1" cond="$2"
  shift 2
  d="$(mkdir_case "$name")"
  {
    printf '%s\n' '---' 'name: PR-Agent' '"on":' '  pull_request:' "    types: [$PA_LABEL_ALL]" 'permissions: {}' 'jobs:' '  review:'
    [ -z "$PA_JOB_NAME" ] || printf '%s\n' "$PA_JOB_NAME"
    [ -z "$cond" ] || printf '%s\n' '    if: >-' "      $cond"
    printf '%s\n' '    runs-on: ubuntu-latest' '    steps:' '      - name: Review' \
      '        uses: docker://pragent/pr-agent@sha256:0000' '        env:' \
      "          GITHUB_ACTION_CONFIG.PR_ACTIONS: '$PA_LABEL_JSON'"
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } >"$d/pr-agent.yml"
}

pa_label pa-label-filtered "$PA_FILTER"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a labeled trigger filtered to the bot-review label passes" 0 $?

pa_label pa-label-filtered-more "github.event.pull_request.user.login != 'dependabot[bot]' && $PA_FILTER"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: the label filter beside other conjuncts passes" 0 $?

pa_label_refused() {
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "pr-agent: $1 fails" 1 $?
  assert_contains "pr-agent: $1 names the label filter" "bot-review label filter" "$out"
}
pa_label pa-label-bare ""
pa_label_refused "a labeled trigger with no job condition"
pa_label pa-label-unfiltered "github.event.pull_request.user.login != 'dependabot[bot]'"
pa_label_refused "a labeled trigger with an unrelated condition"
pa_label pa-label-or "$PA_FILTER || github.event.action == 'labeled'"
pa_label_refused "a label filter beside an alternative"
pa_label pa-label-negated "!$PA_FILTER"
pa_label_refused "a negated label filter"
pa_label pa-label-other "contains(' ready_for_review: review_requested: labeled:needs-triage ', format(' {0}:{1} ', github.event.action, github.event.label.name))"
pa_label_refused "a filter on another label"
pa_label pa-label-wide "contains(' ready_for_review: review_requested: labeled: labeled:bot-review ', format(' {0}:{1} ', github.event.action, github.event.label.name))"
pa_label_refused "a filter that also admits another label event"
pa_label pa-label-present "contains(github.event.pull_request.labels.*.name, 'bot-review')"
pa_label_refused "a check for the label being present, which any other label's event passes"
pa_label pa-label-quoted "'$(printf '%s' "$PA_FILTER" | tr -d "'")' != ''"
pa_label_refused "a label filter inside a string"
pa_label pa-label-hash "github.event.pull_request.user.login != 'dependabot[bot]' # && $PA_FILTER"
pa_label_refused "a label filter after a # in the if"
pa_label pa-label-swapped "contains(' ready_for_review: review_requested: labeled:bot-review ', format(' {1}:{0} ', github.event.action, github.event.label.name))"
pa_label_refused "a label filter with its format arguments swapped"
# Spaces inside the filter's strings are part of what it matches: a doubled
# one never matches any event, so no review would ever start.
pa_label pa-label-spaced "contains('  ready_for_review: review_requested: labeled:bot-review ', format(' {0}:{1} ', github.event.action, github.event.label.name))"
pa_label_refused "a label filter with a doubled space in its list"
pa_label pa-label-spaced-format "contains(' ready_for_review: review_requested: labeled:bot-review ', format('  {0}:{1} ', github.event.action, github.event.label.name))"
pa_label_refused "a label filter with a doubled space in its format"
pa_label pa-label-tabbed "contains(' ready_for_review: review_requested: labeled:bot-review ', format(' {0}:{1}"$'\t'"', github.event.action, github.event.label.name))"
pa_label_refused "a label filter with a tab in its format"
pa_label pa-label-wrapped "\${{ $PA_FILTER }}"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: the label filter in one \${{ }} wrapper passes" 0 $?
pa_label pa-label-second-name "$PA_FILTER" '  other:' "    name: $PA_NAME_EXPR" '    if: >-' "      $PA_FILTER" \
  '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a later job with the filter but an expression for its name fails" 1 $?
assert_contains "pr-agent: the later job is named" "must give job 'other' the constant job name" "$out"
pa_label pa-label-second-ok "$PA_FILTER" '  other:' "    name: $PA_NAME" '    if: >-' "      $PA_FILTER" \
  '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a later job with the filter and the name passes" 0 $?
pa_label pa-label-second-prefixed "$PA_FILTER" '  review2:' "    name: $PA_NAME" '    if: >-' "      $PA_FILTER" \
  '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a later job whose id starts with the first job's id is read as its own job" 0 $?
pa_label pa-label-no-action "$PA_FILTER"
sed "s/, \"labeled\"\]/]/" "$d/pr-agent.yml" >"$d/pr-agent.tmp"
mv "$d/pr-agent.tmp" "$d/pr-agent.yml"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a labeled trigger pr_actions omits fails" 1 $?
assert_contains "pr-agent: the omitted labeled action is named" "PR_ACTIONS omits 'labeled'" "$out"
pa_label pa-label-second-job "$PA_FILTER" '  other:' '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
pa_label_refused "a second job with no label filter"
pa_label pa-label-first-job "" '  other:' "    name: $PA_NAME" '    if: >-' "      $PA_FILTER" \
  '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
pa_label_refused "a first job with no label filter before one that has it"
assert_contains "pr-agent: the unfiltered first job is named" "unless job 'review' carries" "$out"
pa_label pa-label-name-inside "" '  xreview:' "    name: $PA_NAME" '    if: >-' "      $PA_FILTER" \
  '    runs-on: ubuntu-latest' '    steps:' '      - run: echo ok'
pa_label_refused "an unfiltered job whose name sits inside a filtered job's name"
assert_contains "pr-agent: the unfiltered job inside another's name is named" "unless job 'review' carries" "$out"
pa_label pa-label-step-only "" '      - name: Filtered step' "        if: $PA_FILTER" '        run: echo ok'
pa_label_refused "a label filter on a step alone"

pa_name_refused() {
  PA_JOB_NAME="$2"
  pa_label "pa-name-$1" "$PA_FILTER"
  out="$("$GUARD" "$d" 2>&1)"
  assert_exit "pr-agent: $3 fails" 1 $?
  assert_contains "pr-agent: $3 names the job name" "the constant job name" "$out"
  PA_JOB_NAME="    name: $PA_NAME"
}
pa_name_refused absent '' "a labeled trigger with no job name"
pa_name_refused expression "    name: $PA_NAME_EXPR" "a labeled trigger whose job name is an expression"
pa_name_refused other '    name: Other label (no review)' "a labeled trigger with another constant job name"
pa_name_refused prefixed "    name: PR-Agent $PA_NAME_EXPR" "a job name with text before an expression"
pa_name_refused continued "    name: $PA_NAME"$'\n      PR-Agent' "a job name continued on the next line"
pa_name_refused twice "    name: $PA_NAME"$'\n    name: Other' "a job with a second name"
pa_name_refused block $'    name: >-\n      PR-Agent' "a block-scalar job name"
pa_name_refused quoted "    name: \"$PA_NAME\"" "a quoted job name"
pa_name_refused tabbed "    name: $PA_NAME"$'\t'"x" "a job name with a tab inside it"

# The gates match the job name, so a trailing comment is no part of it.
PA_JOB_NAME="    name: $PA_NAME  # see the header"
pa_label pa-name-comment "$PA_FILTER"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a comment after the job name passes" 0 $?
PA_JOB_NAME="    name: $PA_NAME"

pa_case pa-no-flip-trigger "[review_requested]" '["review_requested"]'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a workflow with no ready_for_review trigger fails" 1 $?
assert_contains "pr-agent: the flip's own trigger is named" "must trigger on ready_for_review" "$out"

# The review runs on the draft, fired by a review request, and the flip waits
# for it: without review_requested, or with a job that skips drafts, the flip
# would be the only thing that starts it.
pa_case pa-no-request-trigger "[ready_for_review]" '["ready_for_review"]'
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a workflow with no review_requested trigger fails" 1 $?
assert_contains "pr-agent: the draft's own trigger is named" "must trigger on review_requested" "$out"

pa_case pa-skips-drafts "[$PA_ALL]" "$PA_ALL_JSON"
{
  printf '%s\n' '---' 'name: PR-Agent' '"on":' '  pull_request:' "    types: [$PA_ALL]" 'permissions: {}' 'jobs:' '  review:'
  printf '%s\n' '    if: github.event.pull_request.draft == false' '    runs-on: ubuntu-latest' '    steps:' '      - name: Review' \
    '        uses: docker://pragent/pr-agent@sha256:0000' '        env:' "          GITHUB_ACTION_CONFIG.PR_ACTIONS: '$PA_ALL_JSON'"
} >"$d/pr-agent.yml"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a job that skips drafts fails" 1 $?
assert_contains "pr-agent: the draft condition is named" "must run on a draft" "$out"

pa_case pa-draft-comment "[$PA_ALL]" "$PA_ALL_JSON"
printf '%s\n' '# once skipped on github.event.pull_request.draft == false' >>"$d/pr-agent.yml"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: the draft condition named only in a comment passes" 0 $?

pa_case pa-dunder-agree "[$PA_ALL]" "$PA_ALL_JSON" __
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: the SECTION__KEY spelling of pr_actions is read" 0 $?

pa_case pa-dunder-missing-action "[$PA_ALL]" '["ready_for_review"]' __
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a SECTION__KEY pr_actions that omits a trigger type fails" 1 $?
assert_contains "pr-agent: the missing SECTION__KEY action is named" "review_requested" "$out"

pa_case pa-one-underscore "[$PA_ALL]" "$PA_ALL_JSON" _
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a single-underscore pr_actions, which PR-Agent ignores, fails" 1 $?

pa_case pa-trailing-comment "[$PA_ALL] # see [docs]" "$PA_ALL_JSON"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a trailing comment after the types list is ignored" 0 $?

d="$(mkdir_case pa-comment-only)"
printf '%s\n' '---' 'name: ci' '"on":' '  pull_request:' 'permissions: {}' 'jobs:' '  build:' \
  '    runs-on: ubuntu-latest' '    steps:' '      # unlike pragent/pr-agent we pin by tag' \
  '      - run: echo ok' >"$d/ci.yml"
out="$("$GUARD" "$d" 2>&1)"
assert_exit "pr-agent: a workflow naming the image only in a comment is not checked" 0 $?

out="$("$GUARD" "$REPO_ROOT/.github/workflows" 2>&1)"
assert_exit "pr-agent: the repo's own workflows agree" 0 $?

# The repo's own PR-Agent workflow: a run on the draft's review request or the
# bot-review label, the flip only for a head with none, and the safety
# conditions that gate the job.
PA_REAL="$REPO_ROOT/.github/workflows/pr-agent.yml"
pa_types="$(sed -n 's/^[[:space:]]*types:[[:space:]]*\[\([^]]*\)\].*/\1/p' "$PA_REAL" | head -n 1 | tr -d ' ')"
[ "$pa_types" = "ready_for_review,review_requested,labeled" ]
assert_exit "pr-agent: the repo's workflow triggers on the flip, a review request and a label only (got: $pa_types)" 0 $?
grep -qxF "      && $PA_FILTER" "$PA_REAL"
assert_exit "pr-agent: the repo's workflow runs on the bot-review label only" 0 $?
grep -qxF "      && format('{0}:{1}', github.event.action, github.event.pull_request.state) != 'labeled:closed'" "$PA_REAL"
assert_exit "pr-agent: a label on a closed pull request starts no review in the repo's workflow" 0 $?
grep -qxF "      group: pr-agent-\${{ github.event.pull_request.number }}\${{ github.event.action == 'labeled' && github.event.label.name != 'bot-review' && format('-other-label-{0}', github.run_id) || '' }}" "$PA_REAL"
assert_exit "pr-agent: another label's event stays out of the review's concurrency group" 0 $?
grep -q 'github.event.pull_request.head.repo.full_name == github.repository' "$PA_REAL"
assert_exit "pr-agent: the repo's workflow keeps its same-repo head condition" 0 $?
grep -q "user.login != 'dependabot\[bot\]'" "$PA_REAL"
assert_exit "pr-agent: the repo's workflow keeps its dependabot exclusion" 0 $?
grep -q "contains(github.event.pull_request.labels.\*.name, 'skip-pr-agent')" "$PA_REAL"
assert_exit "pr-agent: the repo's workflow keeps its skip-pr-agent label" 0 $?
grep -qxF "    name: $PA_NAME" "$PA_REAL"
assert_exit "pr-agent: the job is named PR-Agent, the name the readiness check and the stall reasons match" 0 $?
grep -Eq '^[^#]*pull_request\.draft' "$PA_REAL"
assert_exit "pr-agent: the repo's workflow runs on a draft, where the review request fires it" 1 $?
# tests/test-pr-agent-review.sh pins the step gates that act on its answer.
grep -q '/bin/bash scripts/pr-agent-reviewed.sh' "$PA_REAL"
assert_exit "pr-agent: the repo's workflow runs the once-per-head check" 0 $?
# shellcheck disable=SC2016 # the workflow's literal text
grep -q 'group: pr-agent-${{ github.event.pull_request.number }}' "$PA_REAL"
assert_exit "pr-agent: the repo's workflow keeps its concurrency group" 0 $?
grep -qx '      cancel-in-progress: false' "$PA_REAL"
assert_exit "pr-agent: a second event queues behind a running review instead of cancelling it" 0 $?

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all check-workflow-posture tests passed"
