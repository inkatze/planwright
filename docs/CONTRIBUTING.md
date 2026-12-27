# Contributing to planwright

planwright is [MIT-licensed](../LICENSE) and built **through its own pipeline**:
it is the founding spec (`specs/bootstrap/`) executing itself. Contributions
follow the same discipline the framework applies to its own work. This doc is
the contribution model.

## License and inbound terms

By contributing you agree your contributions are licensed under the project's
[MIT license](../LICENSE) (inbound = outbound). Keep changes free of secrets,
credentials, internal hostnames, or sensitive operational detail — committed
artifacts (specs, briefs, the observations log, PR bodies) are held to the same
data-hygiene bar, and CI runs a secret scan. The common archive and
office-document types `.gitignore` lists are ignored repo-wide, so a stray one
in a checkout stays out of `git add -A`; keep such files under
`.claude/<name>.local/`, and add a genuine fixture with `git add -f`.

## Two sizes of change

**Small, self-contained fixes** (a typo, a broken link, a shellcheck nit, a doc
clarification): open a pull request directly. Keep it scoped, make CI green, and
write a conventional-commit title.

**Anything that changes behavior, doctrine, or contracts** goes through the
spec-driven pipeline rather than a freehand PR, because planwright's accuracy is
bounded by spec quality:

1. **`/spec-draft <feature>`** — elicit the four-file bundle (`requirements.md`,
   `design.md`, `tasks.md`, `test-spec.md`) at Status `Draft`. Run fold
   detection first; extend an existing spec instead of spinning a duplicate.
2. **`/spec-kickoff <spec>`** — walk it to mutual understanding and sign off the
   kickoff brief. Sign-off flips the spec Draft → Ready (executable, not yet
   started); the first dispatch derives Ready → Active. This is a human
   control; there is no bypass.
3. **`/orchestrate` + `/execute-task`** — the framework advances tasks
   test-first, runs full CI, converges via `/polish`, and opens **draft** PRs.
4. **Review and merge** — a human reviews the PR and authorizes the merge,
   under the `merge_policy` the repository configured
   ([Human Gates](../doctrine/human-gates.md#the-floor)).

If you are unsure which size your change is, draft a spec — the cost is low and
the comprehension pass usually pays for itself.

## Where things live

| Layer | Home | What goes here |
| --- | --- | --- |
| Doctrine (rules) | [`doctrine/`](../doctrine/) | The rigor docs, finding categorization, engineering doctrine, the spec-format meta-spec. **General** rules only. |
| Skills | `skills/<name>/SKILL.md` | The pipeline skills. Procedure, not doctrine — skills cite doctrine, they do not restate it. |
| Scripts | [`scripts/`](../scripts/) | Portable bash entry points (validator, resolver, hooks, checks). Bash 3.2 + BSD tooling, **no fish/mise/tmux/Ansible** (REQ-K1.5). |
| Config | [`config/defaults.yml`](../config/defaults.yml) | Tracked defaults. Every option must have an [options-reference](options-reference.md) entry or CI fails. |
| Tests | `tests/*.sh` | Shell test suites, run under `/bin/bash`; a script may have more than one. Fixture libraries live under `tests/lib/`, sourced by a suite, by the test runners, or run by the stub shims a fixture harness writes, and are linted, never run as suites. |
| Specs | `specs/<feature>/` | The four-file bundles, including planwright's own, at the default spec root. |

**Do not encode project- or team-specific style into core `doctrine/`.** That
is what the customization-overlay seam is for (see
[getting-started.md §4](getting-started.md)); baking local preferences into core
makes it less general for everyone and pollutes the upstream observation stream.

## What reaches a marketplace install

A merge to `main` does not: marketplace installs
[track releases](getting-started.md#option-a--claude-code-plugin-primary).
The marketplace entry follows the `release` branch, and
`scripts/release-publish.sh` is the only thing that moves it, to a release tag
it has just pushed, creating it on the first such publish. Nothing
else pushes `release`, and the entry names no other ref; to run `main` or a
branch, load it from a checkout as the next section does.

## Trying a branch in a fresh session

To see what a newcomer sees with a branch's planwright (first-run setup
included), start a session from a plain terminal, not from inside a planwright
session, whose shell carries fleet and worker variables:

```bash
wt=/path/to/planwright-checkout   # the branch under test
ov=$(mktemp -d) data=$(mktemp -d) mch=$(mktemp -d) repo=$(mktemp -d)
printf 'mission_control_home_root: %s\n' "$mch" >"$ov/planwright.yml"
git -C "$repo" init -q && cd "$repo"
export PLANWRIGHT_ROOT="$wt" PLANWRIGHT_ADOPTER_OVERLAY="$ov" \
  CLAUDE_PLUGIN_DATA="$data" PLANWRIGHT_FLEET_STATE_DIR="$data/fleet"
"$wt/scripts/mc-config.sh" entry   # prints first-run
claude --plugin-dir "$wt" \
  --settings '{"enabledPlugins":{"planwright@planwright":false}}'
```

- **`--plugin-dir` does not replace an installed planwright.** Both load, the
  checkout as `planwright@inline`, so two copies of every skill and hook would
  run. The `--settings` override disables the installed one for this session
  only; `claude plugin list --json`, given the same flags, shows which is
  enabled.
- **Each variable isolates one piece of state.** `PLANWRIGHT_ROOT` makes the
  scripts resolve the checkout rather than an install; the empty adopter
  overlay and plugin-data directory hide your own configuration, programs and
  fleet; `mission_control_home_root` keeps the program's knowledge base out of
  `~/.config/planwright/`. The fresh repository has no repo-side overlay.
  `HOME` stays put, so the session keeps your sign-in.
- **Clean up** with `rm -rf "$ov" "$data" "$mch" "$repo"`.

## The quality gate

Everything must pass the same gate CI enforces:

```bash
mise install        # once, to pin the toolchain
mise run check      # the full local equivalent of the CI gate
```

`mise run check` runs, in one pass:

- the shell test suites (bash 3.2 floor), then the test-time budget gate over
  the timing report that run leaves behind (see below);
- shellcheck, shfmt, markdownlint (templates included), yamllint, and the
  plugin-manifest, hook-registration and settings-fragment validation;
- conventional-commit lint and a secret scan;
- the doctrine link-check, the doctrine-index bijection check, the
  doctrine-manifest citation check, and the backend-capability drift check
  over the contract prose, `caps_for()`, and `docs/fleet.md`;
- the options-reference drift check, which also tethers `docs/fleet.md`'s knob
  defaults to `config/defaults.yml`;
- the ledger structural-corruption + duplicate-Status guard over `tasks.md`
  snapshots, and the machine-local memory-link guard over spec files;
- the spec validator over the resolved spec root (`specs/` by default), the
  anchor-freshness guard over every signed bundle, the observation-store guard,
  the miss-ledger grammar guard, and the platform-claims register guard;
- the literal spec-home guard (`check:spec-literals`): a `specs/` path composed
  in a script, a hook, a `mise.toml` task body, `lefthook.yml`, `.gitignore`,
  or a workflow fails unless `config/spec-literal-allowlist.tsv` exempts it or
  `config/spec-literal-pending.tsv` lists it for a later migration task; resolve
  the root with `scripts/resolve-root.sh spec` instead. The pending list only
  shrinks (a row the base branch's copy lacks fails), and the allowlist admits
  only its three classes (`resolver`, `namespace`, `static-glob`);
- the hook-backstop wiring check (see below), the purged-identifier guard
  (see below), the coordination-artifact hygiene guard (a clean no-op on a
  tree that commits no presence record or fence-ref line), and the
  hook-contracts guard over every hook registration surface;
- the launch-shape prose guard: shipped prose that names the native
  `claude --worktree` launcher must label it an operator's hand-launch (or,
  where it describes sessions that launcher created before the change, the
  prior launcher), since the tmux rung launches its worker in a detached
  session of its own;
- the CI posture guards, one entry each:
  - the fork-PR and platform-matrix workflow-posture check;
  - the transitive CI-eval exclusion over the workflows and the task graph;
  - the glob-allow-rule discipline check;
  - the workflow-step rule (`check:workflow-steps`): in a step your branch
    adds or edits, in a workflow or in a composite action under
    `.github/actions/`, every command the `run:` block runs must be a script
    under `scripts/` (called directly or through `sh` or `bash` with no
    options), with no `if`, `case`, `for`, `while` or other shell construct
    (`until`, `select`, `[[ ]]`, `(( ))`, `time`, `let`, `coproc`, a
    function, a declaration builtin) and no shell but bash or sh, alone or
    with only `-e`, `-u`, `-v`, `-x`, `-o <name>`, `--noprofile` or `--norc`
    ahead of a closing `{0}` (a default shell set under `defaults:` is held
    to the same, failing the file; a Windows runner's own default,
    PowerShell, is not seen, so the rule assumes Linux or macOS runners), so
    move an edited step's inline logic, `echo` and `mise run` included, into
    a script; such a step also fails when it hands a script a shell's name
    or `-c` as an argument, sets `working-directory:`, or has an `env:` that
    sets `BASH_ENV`, `ENV`, `BASH_FUNC_*`, `SHELLOPTS`, `BASHOPTS` or `PS4`
    (an `env:` written as anything but a mapping fails too, and a workflow
    or job setting one of these, or a default working directory, fails the
    file); how the scripts are joined,
    grouped or redirected (`&&`, `||`, a pipe, `( )`, `{ }`, `!`, `&`, a
    redirect, a heredoc) is not judged; steps you leave untouched are not
    judged, a changed file the check cannot read fails whole, and a touched
    step in a form it does not model fails, even one with no `run:` block (a
    `uses:` step it can read has only its `env:` judged); a local run judges your working
    tree, CI the commit it checks out (for a pull request, its merge with the
    base branch);
- the house-pattern checks: `unset CDPATH` before a `cd` in command
  substitution, printf over echo for any expanded value in a file whose
  shebang does not name bash or that turns on bash's `xpg_echo` (an `echo`
  keeps an expansion only on a line ending `# trusted: <reason>`, and never
  for sanitized output), a readability
  test before every source of `scripts/echo-safety.sh`, and every
  `scripts/*.sh` and `libexec/` file committed at the mode its first line declares (100755 with a
  shebang, 100644 for a shebang-less sourced library), read from the git index;
- the core gates, one entry each:
  - `check:core`, whose suite fails any core test that reads the real clock
    directly (a `time` package clock read or timer, a context deadline, or
    `clock.Real`, which a test outside the clock package may not even name;
    take `internal/clock`'s fake instead) and any core code outside that
    package that reads it (naming `clock.Real` only to hand it on, as the
    command's entry point does, is not a read); a read hidden behind another
    package's function, or made through a `clock.Real` held in a variable,
    behind a type alias or embedded in a struct, stays out of its sight;
  - `check:core-pin`: the committed checksum pin `core/release.sha256` is
    well formed and, off a release, stays the merge base's, described in
    [core-rewrite/delivery.md](core-rewrite/delivery.md);
  - `check:core-shims`: every core shim only execs its own tree's launcher,
    described in [core-rewrite/delivery.md](core-rewrite/delivery.md);
  - `check:core-migrations`: the store's migration list,
    `core/internal/store/migrations.sum`, only appends to the merge base's;
- the measured-default rule (`check:measured-defaults`): a branch that changes
  or removes a shipped cost default in `config/defaults.yml` (a model or effort
  tier, the usage ladder, a tower's and mission control's handover threshold,
  how long a worker may idle or run, the hosted-review checks, whether sessions
  spend credits past the usage limit) names, in that file, the committed file
  that measures it, as [core-rewrite/model-tiers.md](core-rewrite/model-tiers.md) describes;
- the marketplace gate: `check:marketplace-ref` (the entry for planwright in
  `.claude-plugin/marketplace.json` follows the `release` branch and pins no
  commit, so a marketplace install delivers published releases only, and the
  marketplace is named `planwright`, as `planwright@planwright` needs);
- the side-by-side comparison and hook speed check every slice moving a
  script or hook into the core passes (`scripts/core-compare.sh`, run by the
  shell suite wherever CI runs it), described in
  [core-rewrite/comparison.md](core-rewrite/comparison.md);
- the live switch every such slice merges behind, off until the core turns it
  on, described in [core-rewrite/live-switch.md](core-rewrite/live-switch.md);
- the shadow hook, which logs what the core would decide at every tool call
  and answers nothing but the live question check's return of a question,
  and the report over its log, described in
  [core-rewrite/shadow-hook.md](core-rewrite/shadow-hook.md);
- the auditability guards: `check:auditable-tokens` (the security-posture
  "Stay auditable" line keeps every duty of its shell-era wording) and
  `check:bootstrap-supersession` (the bootstrap bundle's superseded shell
  decision keeps its signed body), described in
  [core-rewrite/auditability.md](core-rewrite/auditability.md);
- the scripted shell rules (`scripts/check-shell-*.sh`, one `check:shell-*`
  task each) over `scripts/`, `githooks/`, `tests/lib/` and `libexec/` where it
  exists: each rule's
  `--help` states what it flags, and a site it should pass is exempted with
  `# <rule-id>: <reason>` trailing the line or directly above it (the
  catalog's other `shell-*` rules ride shellcheck, `check:echo-discipline`
  and `check:lock-primitive`, each with its own annotation, named in
  `config/guard-catalog.yaml`);
- the emitter output linting guard (`check:emitter-lint`): a script whose
  header (its first 40 lines) declares `# Emits: markdown`, `yaml` or
  `shell` must be linted in that format by some `tests/*.sh` suite through
  `tests/lib/emitter-lint.sh`'s `lint_emitted <format> <script-name> <file>`,
  and every such call must name a declared script and format;
- the count-versus-list check (`check:counts`): a count stated in the
  sentence introducing a Markdown list or table equals its length, over the
  tracked doctrine, skill, docs, Draft-bundle and `specs/_pending/` prose,
  with exemptions in `scripts/check-counts-exempt.tsv`;
- the test-vacuity check (`check:test-vacuity`): no `tests/test-*.sh` file
  asserts only absences, and no test under `tests/` reads a status from a
  pipeline's filter stage or past an always-true alternative, compares an
  operand to itself, or runs a corpus loop with no row floor; an exclusion
  is a `# vacuity-ok: <reason>` annotation on the reported line;
- the shebang-honoring invocation check (`check:script-invocation`): no line in
  a skill or doctrine doc runs a script whose shebang names bash through `sh`,
  and every script a code span or fenced line there runs is run as its `#
  Usage` header says (the header grammar is in `config/guard-catalog.yaml`);
- the bash 3.2 construct lint (`check:bash32`): macOS ships bash 3.2 as
  `/bin/bash` and `/bin/sh`, and it misparses constructs inside a `$( )`
  such as a heredoc whose body it lexes unbalanced and a `case` pattern
  without its leading `(` (move such a `case` out of the substitution: shfmt
  strips the `(`). `scripts/check-bash32.sh`'s header states the exact rules. Every
  tracked `.sh` file outside `tests/fixtures/bash32/` (the guards' own
  misparse fixtures) must also declare its dialect by shebang or
  `# shellcheck shell=` directive;
- the two registration guards that keep the gate complete: every check script
  must be run by a task the aggregate reaches, a workflow, or an allowlisted
  runner (`check:guard-wiring`), and every `check:`/`lint:`/`scan:` task must
  be reachable from the aggregate (`check:task-registration`), so a guard task
  can never exist only in CI logs;
- the instruction-budget guard over skills and doctrine, the comment-block
  budget guard over the comments in shell, config YAML, root tool config and
  workflow files, and the advisory emit-sidedness report;
- the core executable's Go quality gate under `core/`, beside `check:core`'s
  format, vet, test and cross-build run: `check:go` (golangci-lint,
  govulncheck, module tidiness, every fuzz target for `PLANWRIGHT_FUZZTIME`
  each, the task's default unless CI's core job raises it, and a
  statement-coverage floor raised with coverage, never lowered)
  and `check:go-race` (the tests under the race detector). The vulnerability
  scan needs the network, and the race run needs cgo and a C compiler.

The `check` task's `depends` list in `mise.toml`, with the `check:non-test`
and `check:go` aggregates it names, is the authoritative inventory; the two registration
guards are what keep it complete. GitHub Actions runs the same gate on every
pull request, on Linux, split across parallel jobs: a `lint` job runs `check:non-test`,
a `core` job runs `check:go` and a `core-race` job `check:go-race`, both on
every event, a `plan` job picks the shard count
(`scripts/run-tests.sh --plan-shards`,
below), one `test` job runs each shard of the suite (`scripts/run-tests.sh
--shard <i>/<N>`), the `alpine-suite` job runs the suite in shards of its own
in an Alpine container (musl, dash, busybox; the planned count), and the
`check` job, the status branch protection reads, passes only when every one of
those jobs and shards does and the test-time budget gate passes over every
Linux shard's timing report together. A pull-request run is Linux only: a
pull request's required checks are `check` and the `title` check of the
pull-request title workflow, and marking it ready or labelling it starts no
`ci` run. A `trial-restarts` job names each live-switch slice whose trial the
merge restarts, in the name of a second job that runs only when there is one;
`check` waits for neither.

The macOS jobs run only on a push to `main` and on no pull-request event:
`macos-suite` (the suite in shards under the system bash 3.2 and BSD
userland, ten on hosted Macs and four on the offload Mac) and `macos-smoke`,
on GitHub's hosted runners or, once the `PLANWRIGHT_MAC_RUNNER` repository
variable enables it, on the offload Mac's self-hosted runners
([`ci-self-hosted-mac.md`](ci-self-hosted-mac.md)). Each
push runs in a `ci` run of its own that no later push cancels or replaces, and
`check` joins the macOS jobs there, so a macOS failure fails that run. The
macOS jobs alone give way to a newer push, which cancels an older one's or, if
they have not started, has them skipped; `check` passes a run superseded that
way. A release commit's run keeps its own, and so does a re-run of all jobs;
re-running only the failed ones leaves a skipped macOS job skipped, and `check`
fails. `main`
is **red** from the moment a `ci` run on it fails, times out or fails to start until a later
one passes (`scripts/main-ci-state.sh` prints which). A superseded run's pass
decides nothing, since its macOS jobs did not run to an end. A red `main` does not
stop a pull request with green checks from merging, but its fix is launched
before any new pull-request work (mission control's `red-main` duty reports
the failed run and its failed jobs), and `scripts/release-publish.sh`
publishes no release while it lasts. While the newest run was run again and
has not yet passed or failed, `main` is undecided: nothing new is reported,
and no release is published until it does or a later run does.

The install smoke
(`scripts/install-smoke.sh`, installing through both delivery modes and running
an adopter entry point with PATH narrowed to the allowlist the script defines:
sh and bash with the POSIX utilities, `mktemp`, a SHA-256 tool, git, and gh)
runs in the `lint` job, once on Alpine in
the `alpine-smoke` job, and on `main` once on macOS in the `macos-smoke` job. The core install smoke
(`scripts/core-install-smoke.sh`: a fresh marketplace install fetches, verifies and runs the core
executable from the assets the `core-dist` job builds from the head, and refuses a tampered one)
runs in toolchain-free Debian and Alpine containers in the `core-smoke` job, which `check`
requires with `core-dist`, and on `main` in the `macos-smoke` job. CI also runs a parse
of every tracked shell file (outside `tests/fixtures/bash32/`) under the real
bash 3.2, a step of the `lint` job in Docker's official `bash:3.2` image pinned by
digest in `.github/workflows/ci.yml`. To reproduce the parse, set
`BASH32_IMAGE` to that job's `env` value and run the step's `run:` block,
the `git ls-files` pipe included; to refresh the image, edit only that
digest. This is dev tooling
only — planwright's **runtime** scripts stay plain portable bash with no mise
dependency.

### The bot review (PR-Agent)

The PR-Agent workflow (`.github/workflows/pr-agent.yml`) is a paid review, so
it runs once per head, on the draft, when a review is requested
(`review_requested`) or the `bot-review` label is added, and never on
`opened`, `synchronize` or `reopened`;
`scripts/check-workflow-posture.sh` refuses a trigger set that drifts or a job
that skips drafts. The order is: every other check green on the draft head,
then request the review (`scripts/request-reviewer.sh --copilot` sends one; the
event does not say who, so anyone's counts), then wait for PR-Agent's run on
that head and settle its findings, then flip. A ready pull request can then
merge at once. The readiness check holds to it: a draft with no run at its
head (and nothing else owing but the `post-pr` point that waits on it) gets
the `request-review <head>` verdict, telling the caller how to start it, never
to flip (a spec-only draft excepted: its flip fires the review, as the
kickoff flip does); a draft whose run is still going or red is not-ready;
and a run still going at the flip means the flip came too early. The
configured flip (`scripts/ready-flip.sh`) waits for the review too. Both
ask `scripts/bot-review.sh`, which counts a finished PR-Agent check on the
head or cubic's review of it, and otherwise names what starts one. They
differ in one case. A run started by a comment leaves its check on another
commit and only its marker names the head: the readiness check counts it when
it reviewed the head and finished green, on a head with no PR-Agent check of
its own (unless opted out), and the flip does not. There, request a review or
add the `bot-review` label, and flip once that run's check is on the head. The
flip's own `ready_for_review` event still fires the workflow, which skips a
head its run marker already records as reviewed, or one cubic already
reviewed (`scripts/pr-agent-reviewed.sh`), so a pull request flipped with no
review gets one and one already reviewed pays for no second. PR-Agent
is cubic's backup: a head cubic reviewed (a refusal for quota or limit is no
review, `scripts/cubic-review.jq`) needs no PR-Agent run, and the readiness
check asks for none, though a review request or the label still runs one. A fix that changes code
makes a new head, which needs one more run: request a review again.

Adding the `bot-review` label to an open pull request also starts the run, on
a draft too, under the same once-per-head skip: adding it again on a head
already reviewed pays for no second run, and to review a new head remove the
label and add it again. Any other label, and this one on a closed pull
request, starts no review: it leaves a skipped `PR-Agent` check, which counts
only with an opt-out, as below, and never supersedes a successful PR-Agent
check on the head. A comment-started run has no check there, so beside that skip
it no longer counts, and the head needs a new review as the readiness check
says. The label only starts the review: it does not mark the pull request
ready, and the flip keeps its own conditions. The request route above is
unchanged. Neither the label nor a review request starts a `ci` run (`ci.yml`
runs on no label event), so the run on the head stands.

The same-repository, dependabot and `skip-pr-agent` label conditions apply to
every event. GitHub can accept a request and add no reviewer, which fires
nothing, so the helper waits for the request to land and exits 6 when none
does; on a draft, request again; on a ready pull request, converting it to
draft and marking it ready again fires the run instead (the re-draft is the
operator's: the policy guard keeps it from agents). A pull request is
flip-ready or merge-ready only with a PR-Agent run on its final head that
passed (or was skipped by the `skip-pr-agent` label, a dependabot author or a
head from another repository), or with cubic's review of it, and its findings
answered; the readiness check alone also takes a comment-started run, as
above. The gates read the
opt-out from the pull request as it stands, so a skip for any other reason
counts as no run, and so does a label-skipped run once the label is removed:
start a review again, as the readiness check says. An opted-out draft needs one event that fires the
workflow, a review request or any label, the `skip-pr-agent` label itself
included: the run it fires skips the review, and that skip is the check the
flip waits for.

### Opt-in suites, outside the gate

Some checks need a live Claude session and spend model tokens, so nothing in
`check` or CI runs them. Run them when a change touches what they cover:

- `mise run eval:skill`, `mise run eval:behavioral`, `mise run eval:turn-shape`
  — the prompt and behavioral evals (`check:no-ci-evals` keeps the `eval:`
  namespace out of CI);
- `mise run smoke:dispatch`, plus its `--live` form, after updating the
  installed plugin (see [release-checklist.md](release-checklist.md));
- `mise run rehearsal:lifecycle` — the deliberate-wedge lifecycle rehearsal
  (`tests/rehearsal-lifecycle.sh --live`). On each session-grade rung it
  dispatches one real worker against a throwaway spec bundle, wedges it, and
  asserts both sweep modes leave it alone, `stop` closes it, and nothing it
  held is left behind. On the stream-json rung it also asserts the detector
  reads the wedged worker waiting on a human. The headless rung has no pend
  path, so there the worker is held mid-command instead and must read as live
  and unfinished, and the waiting-on-a-human check reports N/A with the
  reason. While the sweep
  refuses `terminate` everywhere, the terminate cycle observes and the check
  requires the sweep to say so. Everything planwright writes lands under one
  temp directory (the CLI keeps its own session state under your real home),
  one worker at a time. Run it after changing a
  close, the detector, the sweep, or a rung's launch. Exit 3 is a skip (no
  live session could be established) and is never a pass. Without `--live` the
  same file runs against a scripted CLI inside `check`, which covers the
  harness but not the floor.

### Purged identifiers

A handful of identifiers were removed from this history deliberately, and
`check:purged-identifiers` keeps them out — of the tracked tree, of commit
messages at write time via `githooks/commit-msg`, and of a PR's whole commit
range via a CI step for the clones that hook never runs in. It compares
SHA-256 over normalized text, so nothing readable is committed and a match
reports its location without echoing what it matched. The normalization rules,
the shapes it does and does not catch, and the stdin-only provisioning path
are in [purged-identifier-guard.md](purged-identifier-guard.md).

### Test timing, measured out of gate

`mise run test` runs the suite N files at a time, so its per-file numbers
measure contention rather than each file's own cost. When you need the honest
per-file figure — sizing a `check:test-time` budget, or deciding whether a file
has grown into a straggler — use the instrument instead:

```bash
scripts/measure-test-time.sh              # whole suite, serial, best of 3
scripts/measure-test-time.sh --repeats 1  # one pass, when you just want a ranking
```

It runs each `tests/*.sh` file on its own and reports the **minimum** of N runs
(the noise floor: jitter and neighbour load only push a sample up) alongside
that file's emitted verdict count. Ranked slowest-first, with suite totals.

It is an instrument, **not** a gate: never add it to `mise run check`. A serial
best-of-N pass over the whole suite far exceeds the gate's 15-minute budget, and
re-measuring inside a saturated job would perturb the numbers being measured.
On CI it runs as the separate opt-in `test-timing` workflow — add the
`measure-test-time` label to a PR, or dispatch it from the Actions tab. Only the
labelling re-triggers it: pushing further commits to an already-labelled PR does
not re-measure, so remove and re-add the label when you want a number for the
new head.

### Test-time budgets

`mise run test` also persists a per-file timing report (`tests/.timing-report.tsv`,
gitignored) and `check:test-time` reads it against the committed budgets in
[`config/test-time-budget.yml`](../config/test-time-budget.yml): one per-file
ceiling for every test file, one for the mean file time over the whole suite,
and in CI one for the slowest Linux shard's wall-clock. A measured time at or over
its budget trips. The mean does not grow with the file count, so adding tests
is free; a suite that gets slower per file trips it. Each file's row records
its execution time and, separately, how long it waited for a test-pool ticket
(below); the per-file and mean-per-file budgets read the execution time only,
while a shard's wall-clock includes the waiting.

CI's slow runners take about 1.7x as long as its fast ones, so the mean is
judged with each shard's own speed divided out: the median of its files' times
over the ones in `config/test-durations.tsv`. A slow runner does not trip it, and a fast
one does not hide files that got slower. A slowdown shared by most tests is
divided out too, so the shards' average speed is also compared with main's
recent runs in
[`config/test-group-speeds.tsv`](../config/test-group-speeds.tsv). From
`suite_slowdown_warn` on, the gate warns, in the log and in the run's summary, and
never fails: slow runners look the same in one run. A warning that repeats on
every run points to the code.

A pull request fails the per-file ceiling only for a test file it changes. In
CI, each Linux shard runs a slow file the pull request does not change once
more, alone (`scripts/retry-slow-tests.sh`), and the gate reports both times, in
the log and in the run's summary, instead of failing. A second run that fails,
or cannot be made, is named there and fails nothing. When the pull request's
changes cannot be read, every file counts as changed. A push to
`main` judges every file, so a file only reported on a pull request can still
fail `main`'s run. To run single files under the suite's own terms, use
`mise run test -- --only <name>`, which may repeat.

On GitHub Actions, the
reference runner the budgets are measured on, an overrun fails CI's `check`
job; on a dev box it only warns, loudly,
because local timings measure your machine's contention rather than the file.

A budget is raised only as a conscious, reviewed edit in the PR that needs it,
with the new measured baseline recorded in the file's comment. Split or slim
the offending file first, and measure on the reference runner (the gate's own
CI log prints the full ranked table), never on a shared dev box.

### Queue order

The runner starts the slowest files first, so the suite does not end with one
long file running alone while the other jobs sit idle. Expected times come from
[`config/test-durations.tsv`](../config/test-durations.tsv); a file with no row
there (a new one, say) starts ahead of every timed file. The table never decides
which files run and holds no budget, though the timing gate measures runner speed
against it (above).
The order is exact on CI; on a dev box where other suites hold test-pool
tickets it is best effort, since waiting files take tickets as they free up.
CI splits the suite across shard jobs by this table, and plans how many shards
to run from it: the `plan` job runs `scripts/run-tests.sh --plan-shards`, which
predicts the suite's time and divides it by the runner's cores times
`shard_target_seconds` in the budget file, so the shard count grows with the
suite and no shard's wall-clock creeps toward its budget. When the table
drifts (the timing gate warns once more than `untimed_warn_percent` of the
suite has no row), regenerate it from CI rather than editing it by hand:

```bash
mise run test:refresh-durations
```

That downloads the shard timing reports of the last fifteen main runs whose
shard jobs all passed (`gh` must be signed in; it warns when the last sixty
completed runs hold fewer) and gives each file the median of its
times, since one runner can run its whole shard slow. It also rewrites
`config/test-group-speeds.tsv`, the same runs' shard speeds against the new
table; commit the two together. The refresh also resets what
`suite_slowdown_warn` compares with, so do not run it to clear that warning, or
right after a change that slowed the suite: it would record the slowdown as
normal. `scripts/refresh-test-durations.sh` also takes `check` job logs or a
local timing report directly, but it leaves `config/test-group-speeds.tsv`
measured against the old table, so do not commit its output alone.

### The machine-wide test pool

Every `mise run test` on a machine shares one per-user pool of tickets under
`${XDG_STATE_HOME:-$HOME/.local/state}/planwright/test-slots`, and a test file
runs only while it holds one, so several worktrees testing at once share the
cores instead of each saturating them. The capacity defaults to the core count;
set `PLANWRIGHT_TEST_SLOTS` in your gitignored `mise.local.toml` to change it.
Runs that disagree on the capacity are bounded by the largest value in use.
`PLANWRIGHT_TEST_JOBS` still caps one run's own parallelism. A ticket left by a
killed run is reclaimed automatically. If the pool cannot be used (a symbolic
link or another user's directory at that path, or an unwritable one), the run
prints one warning naming the cause and runs unpooled rather than failing.

### Fleet state stays in the fixture

A suite run from a fleet worker inherits that worker's fleet home, which is the
operator's real one, so a case that dispatches or registers a worker without
pinning a home of its own writes the operator's registry. The runner gives every
test file a sentinel fleet home (`PLANWRIGHT_FLEET_STATE_DIR` and `CLAUDE_DIR`,
and `CLAUDE_PLUGIN_DATA` when it is set) and fails a file that has created anything
there by the time it exits. Pin a fixture home per case with `fleet_home_pin` from
[`tests/lib/hermetic-env.sh`](../tests/lib/hermetic-env.sh), whose
`fleet_home_leaked` also lets a suite run on its own check that it left the
inherited registry alone. A worker's scratch root lies outside its fleet home,
in `/tmp/planwright-<uid>` unless `PLANWRIGHT_FLEET_SCRATCH_BASE` names
another directory (this user's, closed to everyone else), so
the runner also points that variable into the file's sentinel; a suite that
scrubs `PLANWRIGHT_*` and launches workers sets its own, or its roots outlive
its fixture.

### Tests pass on the code, not on the host

A suite run by hand inherits whoever runs it, so a root or overlay variable
from that shell, or a launched worker's session variables, can decide what
the code under test reads.
[`tests/lib/hermetic-env.sh`](../tests/lib/hermetic-env.sh) holds the one
list of those variables and clears them when sourced; the runner pins the
same list per file (`PLANWRIGHT_TEST_PIN_ENV=0` turns that off). A suite that
reads a listed variable sources the library; a new variable goes on its list,
never into a suite's own `unset` line. A mode-bit fixture probes the denial
with `hermetic_access_denied` before asserting a refusal, since root reads
what the mode forbids, and skips by name when the probe fails. A dead owner
is a PID from `dead_owner_pid`
([`tests/lib/dead-owner.sh`](../tests/lib/dead-owner.sh)) or a lock-library
token, never a PID the test spawned and reaped. `check:test-hermeticity`
fails each shape; a line it flags wrongly takes a
`# hermetic-exempt: <reason>` comment.

A case that hides an object by deleting its loose file turns the fixture's
automatic maintenance off with `eager_maintenance_off` and arms the fixture
with `eager_maintenance_arm`
([`tests/lib/eager-maintenance.sh`](../tests/lib/eager-maintenance.sh)) under
a `GIT_CONFIG_GLOBAL` the suite owns. Git packs loose objects on a rare run
only, so without the off switch the case tests nothing on that run; armed, a
fixture missing the off switch fails on every run instead.

### No test runs the real claude CLI

A launcher that falls through a suite's stub reaches the installed `claude`: a
real session that spends tokens and that a killed suite leaves running. The
runner puts a refusing `claude` first on every file's PATH and fails a file that
calls it. Stub the CLI with a `claude` earlier on PATH or through the launcher's
own binary variable (`PLANWRIGHT_STREAMJSON_CLI`, or `PLANWRIGHT_ORACLE_CLAUDE`
for the liveness oracle), and make a stub that waits on its stdin end itself
once the suite is gone, since a detached supervisor holds that stdin open. A
call meant to reach the real CLI, such as an opt-in live probe, sets
`PLANWRIGHT_TEST_REAL_CLAUDE=1` itself; the runner clears one exported to it.

### Waits hold up on a busy machine

A test that waits for an event (a file, a process exit, a log line) polls with
`poll_until` from [`tests/lib/poll-until.sh`](../tests/lib/poll-until.sh)
instead of sleeping a fixed time or counting ticks: it waits up to a generous
default deadline and, on a timeout, reports how long it actually waited. A
shorter deadline needs a reason at the call site. A check that something does
*not* happen within a window, or that at least some time has passed, is not a
wait for an event and keeps its own timing.

### The git hook backstop

The history backstops (never push `main`; no amend, squash, fixup, or rebase)
are enforced repo-side by the tracked hooks in [`githooks/`](../githooks/).
They are deliberately stricter than the `unpushed_rewrite` policy
([Human Gates](../doctrine/human-gates.md)): a hook refuses a rebase even of
never-pushed commits, so a human reshaping local work bypasses it on purpose.
Wire them once per clone:

```bash
scripts/wire-githooks.sh   # sets core.hooksPath=githooks for the whole clone
```

`core.hooksPath` is clone-global: one wiring covers every worktree of the
clone, and the hooks no-op cleanly on a checkout whose branch predates them.
`mise run check` includes `check:githooks`, which fails loudly on an unwired
or half-wired clone but never wires anything itself; CI wires explicitly and
then verifies. Claude Code's own worktree creation (EnterWorktree, an agent's
worktree isolation, or an operator's hand-launch of a new worktree name)
rewrites a relative `core.hooksPath` to an absolute path into the primary
checkout, so every worktree then runs the primary checkout's hooks and
`check:githooks` fails. planwright's own creation scripts
(`scripts/fleet-dispatch-worktree.sh`, `scripts/spec-store-worktree.sh`)
therefore run `wire-githooks.sh --if-tracked` in each worktree they create,
which restores the relative value and reports the value it replaced or that
it wired an unset one; after a native creation, re-run the wire step
yourself. The hooks bind humans too, not just agent sessions, and are
accident-catchers with an honestly stated boundary, not tamper-proofing:
`--amend` combined with `-m`/`-F` carries no client-hook signal and is
refused by the tower profile's deny globs and, for a worker, decided by the
policy guard's `unpushed_rewrite` check instead. The deliberate, human-only
bypasses, per `githooks(5)`: `--no-verify` skips the `pre-push` and
`commit-msg` hooks but does not suppress `prepare-commit-msg` (a deliberate
amend, rare, means `--amend -m`/`-F` or temporarily unsetting
`core.hooksPath`), and `git rebase --no-verify`
bypasses `pre-rebase`. One caution inherited from tracked hooks: on an
untrusted fork checkout, unset `core.hooksPath` before running covered git
commands, since the checkout's own hook files would execute locally; the
unset lasts only until the next planwright dispatch creates a worktree in
the clone, which wires the hooks back on (and says so), so dispatch nothing
in that clone meanwhile.

### The anchor-freshness mirror at commit time

`scripts/check-anchor-freshness.sh` is the standing guard over spec content
anchors: for every signed (non-Draft, non-terminal) bundle it re-computes the
anchor its kickoff brief records, and it flags an edit to anchored content that
carries no dated `## Changelog` entry. `mise run check` runs it whole-corpus,
and that CI run is the normative gate.

The same script also runs as a `pre-commit` mirror, so you hear about drift
while committing rather than one push later. It is wired through the tracked
hooks above rather than through `lefthook install`, which would overwrite them:
[`githooks/pre-commit`](../githooks/pre-commit) dispatches to `lefthook run
pre-commit`, and [`lefthook.yml`](../lefthook.yml) scopes the job to commits
that stage `specs/**` — a commit touching no spec pays no guard latency. So
there is **no separate install step**: `scripts/wire-githooks.sh` plus
`mise install` (which pins lefthook) is the whole setup, and the mirror is
best-effort — without lefthook on `PATH` the hook is a clean no-op and your
commit proceeds.

The mirror reads your **working tree**, not the staged index. So it can pass at
commit time and still fail in CI if you stage an anchored edit but leave its
`## Changelog` entry unstaged — CI judges the committed tree. Commit spec
bundles whole and the two agree; `mise run check` is the answer either way.

If the guard reports an anchor mismatch on a bundle you edited, the remedy
depends on the edit: an expression-only one takes the dated `## Changelog`
entry plus a marked `Class: expression-only` self-re-anchor entry in the same
commit; a meaning-class one goes back through `/spec-kickoff`, and its draft
commits before that walk only parked: the `Anchor re-review: pending` brief
entry in a format-version 2 or 3 bundle (honoured on its
`planwright/<spec>/amendment-<n>` branch alone), the `tasks.md` bullet in version 1
(*The amendment ritual* in `doctrine/spec-format.md`). An entry
recorded before the 2026-07-26 header-`**Status:**` exclusion (or with the
interim whole-file form) mismatches over content nobody edited and takes the
one-time self-re-anchor described in `doctrine/spec-format.md`.

### The comment-budget mirror at commit time

`scripts/check-comment-budget.sh` runs as a second `pre-commit` job through
the same wiring, measuring only the staged files of its surface. It has the
same posture as the anchor-freshness mirror: best-effort, reading the working
tree rather than the staged index, with `mise run check` in CI as the
normative gate. The rule it enforces is
[comment-hygiene](../doctrine/comment-hygiene.md).

### The Go lint mirror at commit time

Another `pre-commit` job runs golangci-lint's fast linters over the whole
`core/` module on commits that stage Go code under it; `lint:go` in
`mise run check` runs every linter and is the normative gate. It runs only
when a golangci-lint 2 is on `PATH` and is skipped otherwise, but a lint
failure it reports blocks the commit.

### Commit and PR conventions

- **Conventional commits** (`type(scope): subject`) — enforced on commits ahead
  of `origin/main` and on the PR title.
- **A `comments` scope declares a comment-only PR** (`type(comments):
  subject`). CI then requires every code line of the comment-budget guard's
  surface files to match the base (`check-comment-budget.sh
  --code-invariant`). CI reads the title when it runs but does not run again
  on a title edit, so after retitling a PR into or out of that scope, push or
  re-run its checks.
- **Pushed history is append-only**, outside the operator-requested
  force-push and secret-purge gates
  ([the floor](../doctrine/human-gates.md#the-floor)). Rewriting `main`, a
  protected branch, or a spec branch is a human gate; reshaping a unit
  branch's never-pushed commits is the `unpushed_rewrite` policy.
- **Branch naming** follows `planwright/<spec>/task-<ids>` so the
  `tasks-pr-sync` hook can map a PR to its task. See
  [conventions.md](conventions.md).
- **Test-first** for behavior changes: write the failing test, confirm it fails
  for the right reason, then implement to green.

## Seeding ideas you are not acting on

Found something out of scope while working — complexity growth, an outdated
pattern, a newly available dependency feature, an uncatalogued decision domain?
Record it as its own observation fragment through the shared helper:
`scripts/obs-record.sh --slug <topic> --scope <repo> --text '<observation>'`
composes the one-line entry form for you and writes one fragment into the
spec root's `_observations/entries/` (`specs/` here, the default; created on
demand). Commit the fragment within the same change, and surface a non-zero
helper exit rather than dropping the observation. Do not act on it in the
current task; it is seed material for `/spec-draft`, the accumulator's
canonical reader. Render the chronological
view any time with `mise run obs:log`.

## Reporting issues

Open a GitHub issue describing the behavior, the expected behavior, and a
reproduction. For a doctrine or contract question, point at the relevant REQ /
D-ID in `specs/bootstrap/` so the discussion is anchored.
