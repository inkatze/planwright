# Guard Coverage — Requirements

**Status:** Ready
**Last reviewed:** 2026-12-26
**Format-version:** 2
**Execution:** derived — see the status render

## Goal

planwright's hard invariants (never merge, never force-push, never amend,
squash, or rebase) and its CI honesty guarantees (evals never run in CI,
purged identifiers stay purged, docs do not silently drift from the
artifacts they restate) are protected by a guard surface that a 2026-07-16
full-accumulator triage confirmed has nine holes: best-effort permission
denies with no tests and no repo-side backstop, a secret scanner blind to
purged identifiers, an unaudited fork-PR execution path, a non-transitive
CI-eval exclusion, no test/CI wall-clock budget, untethered doc
restatements, unlinted templates, unrefreshed action pins, and an
unenforced house pattern. guard-coverage closes each hole with a
mechanical, tool-grounded guard or a recorded audit decision, wired into
`mise run check`, repo-side git hooks, or the core guard catalog, so
regressions in the invariant-protection layer are caught by tooling rather
than reviewer vigilance. The deliverable's altitude split — which pieces
are doctrine, capability, mechanism, and local value — is recorded in D-1
(cites the pinned altitude claim in Sources).

**Extension (2026-12-03): adopting a language or component.** The core
executable under `core/` landed in Go with only `gofmt` and `go vet`. The
decision that adopted Go walked the dependency-adoption decision domain,
which asks about licence and maintenance but not about the toolchain,
quality tooling, CI, release and ownership a new language brings, and
nothing in CI connected the new `go.mod` to any decision. The extension
puts that cost on the decision that adopts a language, runtime or
separately built component, where the spec validator refuses sign-off
without it; adds a CI tripwire that fails a pull request bringing a
build manifest no approved decision covers; and leaves dependency
freshness to a dependency-update bot. Its altitude is recorded in D-15
(cites the pinned stack-adoption claim in Sources).

## Scope

### In scope

- Permission-deny hardening: fixture-driven matcher tests for
  `config/worker-settings.json` deny globs (extended to cover hook-bypass
  spellings) plus a repo-side git hook backstop (`githooks/`: `pre-push`,
  `pre-rebase`, `prepare-commit-msg`, `commit-msg`) enforcing
  never-amend/squash/fixup and never-push-main independent of flag
  position or refspec spelling, with the hooks' detection boundary
  stated honestly.
- A seeded purged-identifier check that fails CI when a known-purged
  work-repo or personal identifier reappears in the tracked tree, plus
  write-time and CI-side screening of commit messages against the same
  hashed seed list.
- The fork-PR CI isolation audit mandated by bootstrap REQ-J1.5, a
  recorded isolation decision, and only audit-driven hardening.
- Making the CI-eval exclusion transitive over `mise.toml` task-graph
  edges (`depends`, `depends_post`, `wait_for`) and task run-body
  invocations.
- A test/CI wall-clock budget gate (`check:test-time`), splitting or
  slimming the three straggler test files, and a doctrine amendment naming
  test/CI ergonomics an explicit Performance-lens target.
- An early-warning band on the gate's per-file budget (REQ-E1.4): a
  non-failing warning when a file nears its ceiling, ahead of the trip.
- The gate's mean time per file judged with runner speed divided out, and a
  non-failing warning when a whole run is slower than main's recent ones
  (REQ-E1.5).
- Drift tethers: `doctrine/README.md` index completeness, the
  backend-capability-contract prose table vs the shipped `caps_for()`
  registry, and `docs/fleet.md`'s knobs-table defaults vs
  `config/defaults.yml`.
- `templates/**/*.md` joining `lint:md`.
- A pinned-action-freshness guard-catalog entry.
  *(Amended at amendment 1 2026-12-03: removed again, Dependabot keeping
  action pins fresh instead, REQ-H1.4.)*
- A house-pattern check flagging `$(cd ...)` scripts lacking
  `unset CDPATH`.
- Stack adoption (the 2026-12-03 extension): an adoption-cost record on
  the decision that adopts a language, runtime or separately built
  component, enforced by the spec validator and asked by the
  dependency-adoption decision domain; a build-manifest tripwire in CI;
  test fixtures excluded from the builder's detection; and Dependabot for
  dependency and CI action freshness, replacing the signal-only
  pinned-action entry.

### Out of scope

- Patching or reimplementing Claude Code's permission matcher.
- Promoting deny globs to a security boundary: the hooks are the
  enforcement layer against accidental invocation; globs stay
  best-effort defense-in-depth. Neither layer is a hard boundary against
  a determined bypass (`--no-verify`, `git -c core.hooksPath`); true
  server-side enforcement (branch protection) is out of scope here.
- An isolated-runner CI redesign, unless the fork-PR audit concludes it is
  required (the audit decides; this spec does not presuppose it).
- Automated merging of dependency updates: the bot opens pull requests
  and a human merges each one.
  *(Amended at amendment 1 2026-12-03: was "Automated action-pin bumping
  (freshness signal only, no update bot)"; the operator chose a
  dependency-update bot for freshness, REQ-H1.4.)*
- Running evals in CI under any guard or flag.
- Suite-wide performance work beyond the named stragglers and the budget
  gate.
- A warn band on the mean-file and per-shard budgets, a warning that fails
  anything, and splitting or slimming any particular file the warning
  later names (REQ-E1.4 warns on the per-file budget only, D-14).
  *(Amended at amendment 2 2026-12-24: REQ-E1.5's warning is no such band; it
  compares a run's speed with main's, not a time with its budget.)*
- Applying the new guards to adopter repos (the catalog describes; the
  builder applies).
- Reopening the bootstrap, prompt-hygiene, or output-hygiene bundles
  (their artifacts are extended via this spec, cited as Sources).
- Screening non-git-content surfaces for purged identifiers — PR titles
  and PR bodies (GitHub metadata, not committed content) and branch
  names (ephemeral and charset-validated). The purged-identifier guard
  covers the tracked tree and commit messages, the durable public
  vectors; the rest is an accepted residual.
- A language that arrives with no build manifest (shell scripts, a
  TypeScript mod its host runs): the tripwire watches manifests only, and
  the decision-domain prompt at kickoff covers the rest (D-16).
- Choosing any language's tools in this spec: the adopting spec's research
  chooses them, once per language per repository; the Go tooling for
  `core/` lands in its own unit.
- Shipping the stack-adoption check to adopters as a guard-catalog
  entry: the one recorded incident is planwright's own, and adopters get
  the plan-time rule through the spec validator (D-16).
- Per-folder tooling declarations, waivers, research refresh timers and a
  language-idiom review lens, all proposed in this amendment's first draft
  and dropped at its re-walk: no recorded failure calls for them, and each
  adds upkeep (D-15).

## REQ-A — Worker permission-deny hardening

- **REQ-A1.1** A fixture-driven matcher test SHALL assert expected
  deny/allow outcomes of `config/worker-settings.json`'s rules for a table
  of `git push` and `git commit` invocations — force forms, `+refspec`,
  every `main` destination spelling (including flags placed after
  `main`), flag-after-arg amend/squash/fixup forms including the
  `--amend -m`/`--amend -F` family and `--fixup=amend:`/`--fixup=reword:`,
  hook-bypass forms (`--no-verify` in any position; the `git -c` prefix
  and the standalone `git config core.hooksPath …` persistent-disable
  spellings, both categorically denied and crossed with the push and
  amend forms), and legitimate feature-branch operations — against a
  documented re-implementation of Claude Code's literal-substring
  matcher, so a deny-list edit that re-opens a known evasion fails CI.
  The table SHALL mark which rows are load-bearing regression guards
  (expected-deny) versus honest documentation of a current allow, and
  the test SHALL fail if the parsed deny-rule set is empty or the config
  is unparseable.
  *(Cites: D-4, push-deny matcher note (Sources), commit-flag evasion
  note (Sources), kickoff lens pass (2026-07-17).)*
- **REQ-A1.2** Repo-side git hook backstops SHALL reject any push updating
  `refs/heads/main` and every amend/squash/fixup/rebase intent that
  carries a client-hook signal, regardless of flag spelling or position;
  the honest detection boundary SHALL be stated where it exists (an
  `--amend` combined with `-m`/`-F` reaches `prepare-commit-msg` with
  source `message` and no reliable amend signal, so that family is
  covered by the deny globs, not the hooks). The hooks are the
  enforcement layer against accidental invocation for the
  never-amend/squash/rebase and never-push-main invariants; the deny
  globs remain best-effort defense-in-depth, extended to cover the
  hook-bypass spellings (`--no-verify`, `git -c`/`git config`
  `hooksPath` forms) so a worker cannot bypass the hook layer with a
  spelling the glob layer never sees.
  *(Cites: D-2, commit-flag evasion note (Sources), push-deny matcher
  note (Sources), bootstrap REQ-J1.4, kickoff §3 REQ-A (2026-07-17),
  kickoff lens pass (2026-07-17).)*
- **REQ-A1.3** The hook backstop SHALL have a wiring path that covers
  worker clones and worktrees (a dedicated idempotent wire step — not
  `install.sh`, which is the `~/.claude` writer and never edits a
  clone's git config — invoked from the local check path and an explicit
  CI step; `core.hooksPath` is clone-global, shared by all worktrees,
  and the hooks SHALL no-op cleanly on a checkout where the hook files
  are absent). An unwired or half-wired clone SHALL be detectable by a
  check that asserts `core.hooksPath` points at the tracked `githooks/`
  dir and that all four hook files are present and executable, with its
  CI behavior a decidable predicate, never a silent skip.
  *(Cites: D-3, drafting-session decision (2026-07-17), kickoff lens
  pass (2026-07-17).)*

## REQ-B — Purged-identifier guard

- **REQ-B1.1** A seeded check in the `check` aggregate SHALL fail when a
  known-purged work-repo or personal identifier reappears anywhere in the
  tracked tree; the `commit-msg` hook backstop SHALL additionally screen
  commit messages against the same hashed seed list at write time, and a
  CI-side scan over the PR commit-message range SHALL back the hook so
  the permanent-history vector is closed for unwired clones and fork PRs
  too. The documented normalization SHALL emit boundary-split and
  embedded-form candidates (an identifier inside a URL, `mailto:`, or
  slug), with the in-scope and out-of-scope reintroduction shapes
  recorded in D-5.
  *(Cites: D-5, purged-identifier note (Sources), kickoff §3 REQ-B
  (2026-07-17), kickoff lens pass (2026-07-17).)*
- **REQ-B1.2** The committed seed file SHALL NOT contain the purged
  identifiers in plaintext; the check carries them only in a
  non-reversible committed form, with the plaintext provisioned by the
  human out-of-band through a non-logging path (read from stdin, never
  argv, echoed, or logged). The check SHALL enforce a committed
  minimum-real-seed count so it cannot run green with an empty or
  test-only seed file.
  *(Cites: D-5, kickoff lens pass (2026-07-17).)*

## REQ-C — Fork-PR CI isolation

- **REQ-C1.1** The fork-PR isolation audit mandated by bootstrap REQ-J1.5
  SHALL be performed over the `pull_request` execution path (permissions,
  secret references, cache poisoning, artifact writes) and its isolation
  decision recorded against D-6, with a falsifying finding reopening D-6
  rather than being absorbed silently.
  *(Cites: D-6, fork-PR isolation note (Sources), bootstrap REQ-J1.5.)*
- **REQ-C1.2** A mechanical check SHALL pin the audited posture: no
  workflow uses `pull_request_target`; every job reachable from
  `pull_request` has read-only *effective* permissions (job-level
  overrides computed, not top-level only); no stored-secret reference
  (both the `secrets.NAME` and `secrets['NAME']`/`secrets["NAME"]` index
  spellings, excluding the workflow's own `secrets.GITHUB_TOKEN` and the
  `github.token` alias, whose privileges are governed by the read-only
  permissions assertion) and no `secrets: inherit` is reachable from a
  `pull_request` trigger, including through reusable-workflow `uses:`
  calls; and any
  `workflow_run` workflow holding write permissions or secrets retains
  its base-branch filter and consumes no PR-produced artifacts. A
  workflow edit breaking any of these SHALL fail CI, and a workflow
  file the check cannot parse SHALL fail rather than pass. Cache and
  artifact posture are examined by the REQ-C1.1 audit but carry no
  standing check — an accepted residual recorded in D-6.
  *(Cites: D-6, kickoff §3 REQ-C (2026-07-17), kickoff lens pass
  (2026-07-17).)*

## REQ-D — CI-eval exclusion transitivity

- **REQ-D1.1** The CI-eval exclusion SHALL be transitive: the guard fails
  when any CI-invoked mise task reaches an `eval:`-namespace task through
  any `mise.toml` task-graph edge (`depends`, `depends_post`,
  `wait_for`) or through task run-body invocations (a run-body
  `mise run <task>` feeds the closure as an edge, so second-order
  run-body→depends→eval chains are caught), not only when an eval
  invocation appears in workflow-file text. The parse boundary
  (`mise.toml` only; file-based task definitions excluded) SHALL be
  documented in D-7.
  *(Cites: D-7, obs:9de09feb, prompt-hygiene REQ-C1.6, kickoff §3 REQ-D
  (2026-07-17), kickoff lens pass (2026-07-17).)*

## REQ-E — Test/CI wall-clock budget

- **REQ-E1.1** A `check:test-time` gate SHALL enforce a committed
  wall-clock budget over the test suite — a per-file budget and a
  suite-total budget — from a persisted sub-second timing report the
  runner emits during the single suite run (the gate never re-invokes
  the suite). A budget is exceeded when the measured time is greater
  than or equal to the committed value. In CI (the reference runner the
  budgets are measured on) exceeding either budget fails
  `mise run check`; locally the gate warns loudly without failing.
  Budgets are measured and enforced in the same scheduling context, with
  headroom covering runner noise only.
  *(Cites: D-8, obs:cf6a2bd2, kickoff lens pass (2026-07-17).)*
  **Superseded-by: REQ-E1.5** (2026-12-24): the suite total is replaced by a
  mean per file, judged with runner speed divided out, and a per-shard budget;
  a slowdown shared by all tests only warns; and from core-rewrite Task 15 on,
  a slow file that a pull request does not change does not fail that pull
  request.
- **REQ-E1.5** (supersedes REQ-E1.1) A `check:test-time` gate SHALL enforce
  committed time budgets over the test suite, from the persisted sub-second
  timing reports the runner emits during the single suite run (the gate never
  re-invokes the suite): one on each test file, one on the mean time per file
  and, in a sharded run, one on the slowest shard's wall-clock. A budget is
  exceeded when the time judged is greater than or equal to the committed
  value. In CI (the reference runner the budgets are measured on) exceeding
  any of them fails the gate, and with it the `check` status, save as the second
  point below says; locally the gate warns loudly without failing.
  - *Files and shards* SHALL be judged on the time as measured. A file's time
    leaves out its wait for a ticket of the test pool; a shard's includes it.
  - *A slow file the pull request does not change:* from the merge of
    core-rewrite Task 15 on, a file at or over its budget that a pull request
    does not change SHALL be run once more, that one file only, and named in
    the log with both times, and SHALL NOT fail that pull request for being
    over that budget. core-rewrite REQ-G1.19 says where this holds: on pull
    requests only, so on every other CI run, main's among them, a file at or
    over its budget still fails, whoever changed it; the budgets on the mean
    and on the slowest shard fail a pull request whatever files it changes; a
    second run that fails or cannot be made is named in the log and fails
    nothing; and where a pull request's diff cannot be read, every file counts
    as changed.
  - *The mean* SHALL be judged with each report's runner speed divided out,
    and printed as measured beside it. A report's speed is the median, over
    its files, of the measured time over the file's usual time, files that
    usually take under a second left out, taken relative to the average speed
    of main's recent runs; a higher figure is a slower runner.
  - *A slowdown shared by all tests* looks the same as slow runners in a
    single run, so it is divided out as well and does not fail the mean. When
    the average of a sharded run's report speeds (one planned shard included) is
    at or over a committed figure, 1 being main's recent average, the gate SHALL
    warn, in the log and, in CI, on the run's page, and SHALL never fail for it.
    The warning SHALL speak of the run's shards as a whole and give the run's
    own figure, so it is not read as REQ-E1.4's warning about one file.
  - *The tables this rests on*, each file's usual time and the speeds of main's
    recent runs, SHALL be committed. In either mode the gate SHALL exit 2,
    never pass, when either is missing; when the speed table lists no run, a
    different number of runs than it announces, or a speed that is not a
    positive number; or when, of a report's files that do not usually take
    under a second, fewer than half have a usual time or none can be timed. It
    SHALL also exit 2 when the committed figure for the warning is missing, set
    twice, or not a number over 1.

  Budgets are measured and enforced in the same scheduling context, with
  headroom covering noise only: when a budget is set, a few percent on the mean
  and 30 to 50% over the measured baseline on files and shards. D-18 lists what
  the gate cannot see.
  *(Cites: D-18, D-8, core-rewrite REQ-G1.4, core-rewrite REQ-G1.19, the
  runner-speed fix (Sources).)*
- **REQ-E1.2** The three straggler test files (`test-check-instructions.sh`,
  `test-orchestrate-select.sh`, `test-obs-consume.sh`) SHALL be split or
  slimmed to fit the per-file split target (distinct from Task 7's
  enforced budget) without reducing coverage.
  *(Cites: D-9, obs:78f60119.)*
- **REQ-E1.3** The Discovery-Rigor Performance lens SHALL name test/CI
  ergonomics (suite wall-clock, CI latency) an explicit lens target, so
  reviewers apply the whole-system framing rather than a diff-scoped
  one; the mechanical catch itself is delivered by REQ-E1.5's gate.
  *(Cites: D-1, obs:cf6a2bd2, kickoff lens pass (2026-07-17).)*
  *(Amended at amendment 2 2026-12-24: names REQ-E1.5, which supersedes
  REQ-E1.1.)*
- **REQ-E1.4** `check:test-time` SHALL warn, in both CI and local modes
  and without changing its exit status, for every test file whose measured
  execution time is at or over a committed warn fraction of the per-file
  budget and still under that budget, naming the file, its time and the
  budget, so a file creeping toward the ceiling is seen before it trips
  it. The warn threshold is the per-file budget times the fraction; the
  boundary is at-or-over, the convention REQ-E1.5 uses. A file at or over
  the budget itself is reported by REQ-E1.5's verdict alone, not twice.
  The fraction SHALL live in the committed budget file beside the budgets
  it derives from, be required there (a missing, non-numeric or
  out-of-range value, outside the open interval from 0 to 100 percent, is
  the gate's fail-closed exit 2, as every other budget key is), and be
  documented in the file's header with its default value.
  *(Cites: D-14, the release-process seed (Sources), REQ-E1.5 (extends).)*
  *(Amended at amendment 2 2026-12-24: names REQ-E1.5, which supersedes
  REQ-E1.1; a file run once more under REQ-E1.5 is reported by that report
  alone, whatever its second time.)*

## REQ-F — Drift tethers

- **REQ-F1.1** A check SHALL assert that `doctrine/*.md` (excluding
  `README.md`) and the `doctrine/README.md` index rows are in
  bijection — every doc has a row and every row maps to an existing doc,
  so a stale row for a deleted or renamed doc fails too, not only a
  missing row.
  *(Cites: D-10, doctrine-index note (Sources), kickoff lens pass
  (2026-07-17).)*
- **REQ-F1.2** A test (run via the suite within the `check` aggregate)
  SHALL assert that the backend-capability-contract prose table, the
  `caps_for()` registry in `scripts/orchestrate-backends.sh`, and
  `docs/fleet.md`'s backend-capability table agree, under a specified
  normalization contract (`n/a`↔`na`, annotations and backticks
  stripped) so the test is green on today's agreeing surfaces and fires
  only on real divergence.
  *(Cites: D-10, backend-caps drift note (Sources), kickoff lens pass
  (2026-07-17).)*
- **REQ-F1.3** A check SHALL tether `docs/fleet.md`'s knobs-table default
  values to `config/defaults.yml`, failing on divergence.
  *(Cites: D-10, fleet-knobs note (Sources).)*

## REQ-G — Lint scope and house patterns

- **REQ-G1.1** `templates/**/*.md` SHALL be covered by `lint:md`.
  *(Cites: D-11, obs:3b28dbe4.)*
- **REQ-G1.2** A check SHALL flag any script that uses `cd` inside a
  command substitution without a top-level `unset CDPATH`.
  *(Cites: D-12, CDPATH note (Sources).)*

## REQ-H — Guard catalog and guard robustness

- **REQ-H1.1** The core guard catalog SHALL gain a
  pinned-action-freshness entry that surfaces stale CI action SHA pins as
  a signal, with no automated bumping and a stated degraded-network
  posture (a loud unknown, never a silent "fresh"); each new catalog
  entry SHALL declare its category and core-vs-breadth placement,
  amending the catalog's category enum where none fits.
  *(Cites: D-13, pinned-action note (Sources), kickoff lens pass
  (2026-07-17).)*
  **Superseded-by: REQ-H1.4** (2026-12-03) — a dependency-update bot keeps
  action pins fresh, so the signal-only pinned-action entry is replaced.
- **REQ-H1.4** (supersedes REQ-H1.1) Dependency and CI action freshness
  SHALL come from Dependabot: planwright SHALL commit a Dependabot
  configuration covering each package ecosystem that has a build
  manifest in the repository (today `gomod` at `/core`) and GitHub
  Actions, checked weekly, minor and patch updates grouped into one pull
  request per configured directory, with `chore(deps)` commit messages,
  and the pinned-action-freshness catalog entry SHALL be removed. Each
  update arrives as a pull request a human merges.
  *(Cites: D-17, the stack-adoption seed (Sources).)*
- **REQ-H1.2** Every guard this spec ships SHALL be registered where the
  repo's guard inventory lives — the `check` aggregate, the guard catalog,
  or the docs, as applicable — so no guard is discoverable only by reading
  CI logs; the registration invariant SHALL be held by a standing
  mechanical check (every `check:`/`lint:`/`scan:` task wired into the
  `check` aggregate), with the one-time Task 11 sweep as its bootstrap.
  *(Cites: D-13, drafting-session decision (2026-07-17), kickoff lens
  pass (2026-07-17).)*
- **REQ-H1.3** Every guard this spec ships SHALL fail closed on missing,
  unparseable, or zero-entity input — a seed file with zero hashes, a
  workflow or `mise.toml` that cannot be parsed, a timing report missing
  an entry for a discovered test file, a reference table parsing to zero
  rows, a fixture whose setup fails — exiting non-zero rather than
  passing vacuously, and each guard's fixtures SHALL include the
  vacuous-input case.
  *(Cites: kickoff lens pass (2026-07-17).)*

## REQ-I — Stack adoption

- **REQ-I1.1** A design decision that adopts a language, a runtime, or a
  separately built component SHALL carry an `**Adopts:**` line and an
  `**Adoption cost:**` list. Adopting means bringing a build manifest, or
  a language or runtime the repository does not yet build or run; a
  library added through an existing manifest is a dependency, which the
  dependency-adoption checklist already covers. The `Adopts:` line is one
  line naming what is adopted and, as whitespace-separated tokens, the
  repository-relative path of each manifest it brings. The
  `**Adoption cost:**` line follows the `Adopts:` line directly and the
  list is `- Label: text` bullets directly under it, one per label: `Toolchain:`,
  `Quality tooling:` (chosen by researching the language's maintained
  tools, with at least one `https://` source link), `CI:` (the checks
  wired into the gate and, for a manifest, its dependency-update entry),
  `Release:` (`none` allowed) and `Ownership:`. The spec validator SHALL
  report an error for an `Adopts:` decision whose list misses a label,
  holds an empty item, or has no link in `Quality tooling:`, so a bundle
  at Ready or Active cannot be signed off without it. Decisions without
  `Adopts:` are unaffected, and no format version changes.
  *(Cites: D-15, the stack-adoption seed (Sources).)*
- **REQ-I1.2** The dependency-adoption domain of the decision-domains
  catalog SHALL add to its trigger the adoption of a language, runtime or
  separately built component, with one disposition: record it as the
  spec format's `Adopts:` line and adoption-cost list, so the kickoff gap
  check asks every spec whether it adopts one.
  *(Cites: D-15, the stack-adoption seed (Sources).)*
- **REQ-I1.3** A stack-adoption check SHALL fail when a tracked build
  manifest (a file named `go.mod`, `Cargo.toml`, `package.json`,
  `pyproject.toml`, `Gemfile`, `pom.xml`, `build.gradle`, `mix.exs` or
  `composer.json`, at any depth, outside any `fixtures`, `testdata` or
  `vendor` path segment) is named neither as a token on an `Adopts:` line
  of a signed-off spec (one whose kickoff brief records an anchor) nor in
  the `stack_adoption_baseline` knob (the manifests present when the
  check was first applied). Its failure SHALL name each manifest and both
  ways to cover it. A repository with no spec root is covered by the
  baseline alone; a spec root that exists but cannot be read SHALL fail
  closed. planwright SHALL run it in the `check` aggregate.
  *(Cites: D-16, the stack-adoption seed (Sources).)*
- **REQ-I1.4** The builder's guard detection SHALL skip `fixtures` and
  `testdata` path segments as it already skips `vendor`, so a Rust sample
  under `tests/fixtures/` recommends nothing.
  *(Cites: D-16, the stack-adoption seed (Sources).)*

## Changelog

- 2026-07-17 — Initial Draft elicited via `/spec-draft`: nine
  triage-confirmed guard gaps consolidated into one umbrella bundle.
  Fold-detection recommended a new spec over extending the Done
  bootstrap, prompt-hygiene, or output-hygiene bundles; the human
  confirmed. Four security-posture design forks (hook mechanism, seed
  representation, fork-PR posture, budget enforcement) resolved by
  explicit human selection.
- 2026-07-17 — Kickoff walkthrough and lens-pass amendments
  (meaning-class, human-dispositioned; brief §3 and §8): hook-bypass
  deny coverage (`--no-verify`, `git -c`/`git config` `hooksPath`
  forms, `--amend -m` family); commit-message seed screening at write
  time plus a CI-side range scan; stored-secrets sharpening
  (`GITHUB_TOKEN` exempt) and `workflow_run`/effective-permissions/
  `secrets: inherit` hardening with a cache/artifact audit-only
  residual; eval closure over all task-graph edge kinds and run-body
  invocations; hook layer re-homed to `githooks/` with a real wiring
  seam and half-wired detection; new REQ-H1.3 fail-closed posture and a
  standing registration check; `check:test-time` report-driven wiring,
  CI-hard-fail/local-warn split, and Task 7 re-ordered after all
  fixture-adding tasks; F1.2 tether extended to `docs/fleet.md`;
  doc-surface updates assigned; terminology aligned (seed file,
  split target vs budget).
- 2026-07-17 — Independent panel pass (`/panel-review --nested`, gemini;
  meaning-class, brief §8): amend-detection honesty (`-c/-C HEAD`
  false-positive, defer the `--amend -m` outcome to the D-4 matcher
  oracle); batched-hash mechanism named (single `perl -MDigest::SHA`
  pass); doctrine-index made bidirectional; workflow-posture widened to
  `secrets['NAME']` index syntax, `github.token`, and a standalone
  `git config core.hooksPath` deny; timing report made untracked +
  aggregated, measured outside the 15-min `check` job; wire step
  decoupled from the detection check; per-test seed files; parse-boundary
  and zero-enumeration fail-closed symmetry across guards; tracked-hooks
  ACE recorded as accepted risk-register row 9 (human-dispositioned).
- 2026-08-26 — Expression-only correction during Task 9 execution: the
  "six fleet knobs" count in the Task 9 block and the REQ-F1.3
  test-spec entry replaced by the knobs table's own extent. The count
  came from the 2026-07-04 fleet-knobs observation quoted under
  *Sources* (left as written, it being a record of what was observed);
  the table it describes named ten knobs across eight rows then and
  now. No accepted decision changed: REQ-F1.3 always required the
  tether to cover the table's knob defaults, and the shipped per-knob
  fixture drives off the table's own knob list rather than a literal
  count.

- 2026-09-03 — Expression-only: the fork-PR isolation note under `##
  Sources` names its requirement as `bootstrap REQ-J1.5` instead of a
  bare `REQ-J1.5`. Surfaced by the format-grammar validator's
  citation-range rule (format-grammar REQ-D1.3) on its all-bundle rollout
  (format-grammar D-9); no requirement or decision changes meaning.
- 2026-09-24 — REQ-E1.3 delivered (Task 8): `doctrine/discovery-rigor.md`'s
  Performance lens names test/CI ergonomics (suite wall-clock, CI
  latency) a whole-system, not diff-scoped, lens target, with the
  test-time budget gate (REQ-E1.1) as the mechanical catch, cited back
  to this bundle. The addition is funded under the instruction-budget
  guard by two same-doc restatement trims rather than a raise entry.
  No requirement or decision changes meaning.

- 2026-11-13 — Reopened and extended by `/spec-draft` (meaning-class:
  new REQ-E1.4, new D-14 superseding D-8 in part, new Task 12). The
  bundle was Done, so its stored status moves Ready to Draft on all four
  files until the scoped kickoff signs the delta. REQ-E1.4 adds a
  non-failing warning when a test file reaches 80% of the per-file
  budget; the 80% value is a drafting default for the kickoff to confirm.

- 2026-12-03 — Amendment 1, stack adoption (meaning-class, walked by
  `/spec-kickoff` under the operator's order through mission control;
  brief amendment log): new REQ-I group (REQ-I1.1 to REQ-I1.4), REQ-H1.4
  superseding REQ-H1.1, D-15 to D-17 (D-17 superseding D-13 in part),
  Tasks 13 to 15, a Goal extension paragraph, and scope lines (one
  out-of-scope line amended in place). The bundle was Active, so its
  stored status stays Ready (Active is derived) and `Last reviewed:`
  moves on the four files at sign-off.

- 2026-12-24: Amendment 2, runner speed in the test-time gate (meaning-class;
  its walk and sign-off are recorded in `kickoff-brief.md`'s amendment log).
  REQ-E1.5 supersedes REQ-E1.1, and design D-18 supersedes D-8 in part:
  - The mean time per file is judged with runner speed divided out, and a
    slowdown shared by all tests only warns.
  - The signed 30 to 50% headroom no longer applies to the mean, which gets a
    few percent.
  - The mean now rests on two generated tables, so a refresh of them can start
    failing builds, or stop the warning, without an edit to a budget.
  - The gate has new ways to stop with exit 2, on a developer's machine too: a
    missing or bad table, a missing or bad figure for the warning, or too few
    files with a usual time.
  - No limit on the whole suite's time remains; growth by adding files shows
    only once CI cannot add another shard.
  - From core-rewrite Task 15 on, a slow file that a pull request does not
    change is run once more and reported, and does not fail that pull request.
    On every other CI run, main's among them, it still fails.
  - Two budgets the gate already had become requirements: the mean per file in
    place of the suite total (2026-11-01), and the per-shard one. D-14 and the
    scope already named both; REQ-E1.1 and D-8 were never updated.

  Task 7's note and citation, two scope lines, and a note on the slow-file
  rule in REQ-E1.4, its test entry and Task 12 follow. REQ-E1.5's test entry
  replaces REQ-E1.1's. Expression-only: REQ-E1.3, REQ-E1.4, Task 8 and three
  test entries name the successor.

## Sources

- **The runner-speed fix (2026-12-24).** Pull request 1355, "divide runner
  speed out of the average test-time check", merged as commit `fa8e2fdcd`, with
  the measurements in its description. Two runs of main (51668201285 and
  51676659747) failed on the suite's average time alone, at 14.957 s and
  15.937 s; with runner speed divided out they average 12.756 s and 12.792 s.
  The operator's answer (hub picklist, 2026-12-24): "Fix first, plan after
  (Recommended)". It sets the order of the two changes. A second answer the
  same day has REQ-E1.5 state the rule of core-rewrite REQ-G1.4 now
  (`kickoff-brief.md`, amendment 2, has its words). Neither approves this
  bundle's text.
- **The stack-adoption seed (2026-12-03).** The core executable under
  `core/` (core-rewrite) landed on 2026-12-02 in Go with only `gofmt` and
  `go vet` wired. core-rewrite's cross-cutting concerns, for its Go
  decision D-2, list "dependency adoption (D-2: Go toolchain for
  builds, SQLite, mvdan/sh)" among the domains it crossed, and that domain's considerations are
  supply chain, maintenance, licence and transitive weight, with nothing
  on quality tooling, CI, release or ownership. Nothing in CI tied the
  new `core/go.mod` to a decision. The builder's detection also
  recommended `format-rust` and `lint-rust` from Rust samples under
  `tests/fixtures/`. The record holds one such incident: the only other
  language adopted since the start, TypeScript for the mission-control
  panel mod (2026-10-27), landed with its tests and validation wired by
  its own check, and no stale-tooling incident is recorded (the
  pinned-action note is a gap, not an incident). The operator's words
  (hub picklist, 2026-12-03): "this was a test to our core doctrines and
  it failed; we need to figure out a permanent solution", then, rejecting
  a first draft of per-folder declarations, waivers and refresh timers,
  "isn't this way too targeted? is this really the better direction?" and
  "reshape it and figure out why you default to solutions that will only
  pile-up", directing the fix to the decision point, a cheap CI
  tripwire, and a dependency-update bot. **Pinned stack-adoption
  claim:** the failure is at the decision that adopts a language, not in
  one language's catalog entry. Resolved in D-15.
- **The release-process seed (2026-11-13).** A mission-control relay naming
  four release-process gaps; this amendment carries the third alone (the
  test-time warning), the others going to the release-hardening work. Its
  evidence: `tests/test-policy-guard.sh` crept to 134 to 137 s against the
  120 s per-file budget and nobody saw it coming; the first anyone knew was
  the release commit, which could no longer pass. Drafting-session decision
  (2026-11-13): fold into this bundle, not test-throughput, because
  REQ-E1.1 owns the gate's thresholds; test-throughput touches only the
  report's wait column (its REQ-A1.6) and a future macOS job.
- **The invocation brief (2026-07-17).** The `/spec-draft` invocation
  enumerating the nine confirmed holes, the seed UIDs and legacy lines,
  and the fold-detection and security-escalation constraints.
- **The 2026-07-16 accumulator triage.** A ten-agent verification pass
  against v0.14.1 confirming every scope item valid (fork-PR isolation
  partial: safe posture exists, audit and isolation decision remain). The
  verdict ledger is a machine-local session record; its conclusions are
  restated here rather than referenced by path.
- **Pinned altitude claim.** obs:cf6a2bd2 asserts a doctrine gap, not
  only a missing tool: diff-scoped review lenses structurally cannot see
  whole-system wall-clock rot, so the Performance lens itself must name
  test/CI ergonomics a target. Resolved in D-1; carried by REQ-E1.3.
- **obs:cf6a2bd2** — pipeline perf-budget gap (2026-07-16): no test/CI
  wall-clock budget gate; boiling-frog suite slowness.
- **obs:78f60119** — suite stragglers (2026-07-16): parallel suite
  floored by three slow files; splitting beats more parallelism.
- **obs:3b28dbe4** — templates lint gap (2026-07-12): `lint:md` glob
  excludes `templates/**/*.md`.
- **obs:9de09feb** — CI-exclusion depends-chain vector (2026-07-12):
  `check:no-ci-evals` scans workflow text only; a transitive
  `mise.toml` depends chain is invisible.
- **Pinned-action note (2026-06-11, legacy observations).** CI action SHA
  pins have no freshness path; catalog-entry candidate.
- **Fork-PR isolation note (2026-06-11, legacy observations).** The
  bootstrap REQ-J1.5 public-release re-audit of the `pull_request` execution path
  was mandated and remains outstanding.
- **CDPATH note (2026-06-17, legacy observations).** `unset CDPATH` is
  enforced only by convention; the test harness's own unset masks
  regressions.
- **Push-deny matcher note (2026-06-22, legacy observations).** The
  `git push` deny globs rest on untested manual reasoning about the
  literal-substring matcher; a real main-push evasion shipped past every
  structural check.
- **Purged-identifier note (2026-06-22, legacy observations).** gitleaks
  cannot flag re-introduced purged identifiers; a real re-leak was caught
  only by manual review.
- **Commit-flag evasion note (2026-06-23, legacy observations).** The
  amend/squash/fixup denies are flag-position-immediate;
  `git commit -a --amend` evades all three; the recommended robust fix is
  a git hook, not more globs.
- **Doctrine-index note (2026-07-02, legacy observations).** No check
  asserts every doctrine doc has a `doctrine/README.md` index row; a doc
  shipped unregistered.
- **Backend-caps drift note (2026-07-02, legacy observations).** The
  capability-contract prose table and `caps_for()` are stated twice with
  no drift guard.
- **Fleet-knobs note (2026-07-04, legacy observations).** `docs/fleet.md`
  restates six config defaults with no mechanical tether.
- **bootstrap bundle** (`specs/bootstrap/`, Done). Origin owner of
  `config/worker-settings.json`, the never-amend/squash/rebase invariant
  (bootstrap REQ-J1.4), the public-release gate (bootstrap REQ-J1.5), and
  the extensible core guard catalog this spec appends to.
- **prompt-hygiene bundle** (`specs/prompt-hygiene/`, Done). Owner of the
  `check:no-ci-evals` guard (prompt-hygiene REQ-C1.6) this spec widens.
- **output-hygiene bundle** (`specs/output-hygiene/`, Done). Owner of the
  derived-content-hygiene guard pattern the drift tethers instantiate.
