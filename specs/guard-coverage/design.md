# Guard Coverage — Design

**Status:** Ready
**Last reviewed:** 2026-12-26
**Format-version:** 2
**Execution:** derived — see the status render

Origin tags: `N` = new decision minted in this bundle. Human-selected
decisions record the selection date; the four security-posture forks
(D-2, D-5, D-6, D-8) were resolved by explicit human selection on
2026-07-17, per the decision-domains security-posture escalation rule
(never auto-defaulted).

## Decision log

### D-1: Altitude split of the guard-coverage deliverable  (N)

**Decision:** The deliverable is split across the altitude ladder and each
piece stays at its altitude: *doctrine* — the Performance-lens amendment
naming test/CI ergonomics an explicit target in
`doctrine/discovery-rigor.md` (REQ-E1.3); *capability* — guard-catalog
entries for the guard classes that generalize across adopter repos
(pinned-action freshness, test-time budget, CDPATH house pattern);
*mechanism* — the concrete checks, hooks, and tests shipped in this repo;
*local value* — the budget numbers and the hashed purged-identifier seed
list, which never enter core.
*(Amended at amendment 1 2026-12-03: the pinned-action freshness entry
is removed, Dependabot keeping pins fresh instead (D-17); D-15 extends
this split to stack adoption.)*

**Alternatives considered:**
- Mechanism-only spec (ship `check:test-time`, skip the doctrine
  amendment). Rejected because: the pinned altitude claim (Sources) is
  precisely that diff-scoped lenses structurally miss whole-system rot; a
  tool without the lens amendment leaves the next boiling-frog class
  (e.g. CI latency) invisible again.
- Promote the budget numbers or seed list into the core catalog. Rejected
  because: they are one repo's values; the customization-boundary default
  tilt keeps values local while mechanisms generalize.

**Chosen because:** the autopilot-reflex altitude gate fired on a seed
claim, and right-altitude placement (step 5) keeps doctrine from being
buried in a script and mechanism from rotting inside doctrine.

### D-2: Native tracked hooks dir as the invariant enforcement layer  (N)

**Decision:** The hook backstop ships as portable-shell hooks in a tracked
`githooks/` directory (distinct from the pre-existing `hooks/`, which
holds the Claude Code plugin manifest `hooks.json` — an unrelated hook
system), wired via `git config core.hooksPath githooks`. Hook set:
`pre-push` rejects any push updating `refs/heads/main` by inspecting the
refspecs git passes on stdin (spelling-independent); `pre-rebase` rejects
rebase outright; `prepare-commit-msg` aborts when the source argument is
`commit` with a `HEAD`-equal SHA — a best-effort amend catcher, not a
clean signal: git gives client hooks no reliable amend flag, so this
also fires on the (rare, benign-to-block) `git commit -c HEAD`/`-C HEAD`
message-reuse forms, while `--amend -m`/`-F` arrives as source `message`
and slips past it entirely. The honest consequence: hook amend-detection
is an accident-catcher; the deny globs (worker) and `pre-push` (main
history) are the real amend/never-push-main guards. `commit-msg` rejects
`squash!`/`fixup!`/`amend!` subjects and screens the message against
D-5's hashed seed list (screening delivered
as Task 3's extension). Hook files are extensionless portable shell and
join `lint:shell`/`lint:fmt`/the D-12 check by shebang enumeration.
Hooks are the enforcement layer against accidental invocation and bind
humans too (with the accuracy note, per `githooks(5)`: `--no-verify`
skips `pre-push` and `commit-msg` but does **not** suppress
`prepare-commit-msg`, so a deliberate amend is unblocked by the
`--amend -m`/`-F` family or by temporarily unsetting `core.hooksPath`;
`git rebase --no-verify` bypasses `pre-rebase`);
per-commit hook latency across fleet commit volume is an accepted cost.
**Untrusted-checkout caveat (accepted residual, surfaced at kickoff):**
because `core.hooksPath` points at the tracked `githooks/`, checking out
an untrusted fork-PR branch that has modified a hook and then running any
covered git command executes that branch's hook code locally — an
arbitrary-code-execution vector inherent to tracked hooks. The mitigation
is the same caution running an untrusted checkout's tests already
requires (treat fork checkouts as untrusted; the hooks are small and
diff-reviewed); reviewers who need to be sure unset `core.hooksPath`
before operating on an untrusted branch. Recorded as risk-register
row 9. The worker-settings deny globs are demoted to best-effort
defense-in-depth, extended to cover the hook-bypass spellings
(`--no-verify`, `git -c`/`git config` `hooksPath` forms, crossed with
the push and amend families) so the glob layer backstops deliberate
worker bypass. Human-selected 2026-07-17.
*(Amended at kickoff walkthrough 2026-07-17: commit-msg seed screening
and hook-bypass glob extension added; human-binding made explicit.)*
*(Amended at kickoff lens pass 2026-07-17: `githooks/` dir replaces the
colliding `hooks/`; amend-detection boundary stated honestly
(`--amend -m/-F` glob-covered, `amend!` subjects added); linter
coverage of extensionless hooks; latency cost accepted.)*

**Alternatives considered:**
- Adopt lefthook as hooks manager. Rejected because: a new supply-chain
  adoption running on every adopter machine (dependency-adoption
  checklist escalates it) for a job four small auditable scripts do;
  planwright's framework-script posture is plain portable shell.
- Matcher tests only, no hooks. Rejected because: leaves the
  flag-position amend evasion open at enforcement level; the 2026-06-23
  observation already concluded more deny globs cannot close it (a
  leading wildcard false-positives on commit messages containing the
  flag text).

**Chosen because:** git-native, zero new dependencies, auditable, and
worktrees inherit the repo-local `core.hooksPath` automatically.

### D-3: Hook wiring via a dedicated wire step, with absence detection  (N)

**Decision:** `core.hooksPath` is set by a dedicated idempotent wire
step (a `scripts/`-side helper the developer runs once per clone, plus
an explicit CI workflow step) — not by `install.sh`, which is the
`~/.claude` writer and by its own invariant never edits a clone's git
config, and not by a "worktree-creation flow", which is Claude Code's
native mechanism and offers no interposition point. The wire step and
the detection check are **separate**: the check only detects and never
auto-wires (auto-wiring from the check path would make the fail-loud
branch unreachable, since the check would always see a freshly-wired
clone), so an unwired clone stays a loud finding until the human or CI
runs the wire step. `core.hooksPath` is
clone-global: one wiring covers every worktree of the clone (and
affects them all — the blast radius is documented), so the hooks no-op
cleanly on a checkout whose branch lacks the `githooks/` files. The
detection check asserts `core.hooksPath` points at the tracked
`githooks/` dir *and* that all four hook files are present and
executable (git silently skips non-executable hooks — half-wired must
not pass). Its CI behavior is pinned decidable: CI wires explicitly
then verifies; the local check fails loudly on an unwired or
half-wired clone. Human-facing docs (CONTRIBUTING, getting-started)
are updated by the shipping task.
*(Amended at kickoff lens pass 2026-07-17: the named install.sh /
worktree-creation seam does not exist — re-homed to a dedicated wire
step; half-wired detection and the clone-global blast radius added.)*

**Alternatives considered:**
- Manual setup documented in README only. Rejected because: the
  autopilot reflex forbids relocating a memory burden onto the human;
  an unwired clone must be detected, not remembered.
- A repo-managed `.git/hooks` copy step. Rejected because: copies drift;
  `core.hooksPath` points at the tracked source of truth.
- Wiring through `install.sh`. Rejected because: install.sh is the
  `~/.claude` plugin writer and never touches a clone's git config
  (its own stated invariant); grafting git-config writes onto it
  breaks its ownership rule.

**Chosen because:** a dedicated, idempotent wire step is the only seam
that actually exists on every clone shape (dev clone, worker clone,
native worktree), and it makes the backstop's absence a tool-grounded
finding.

### D-4: Documented matcher re-implementation as the test oracle  (N)

**Decision:** REQ-A1.1's fixture test asserts deny/allow outcomes against
a small, documented re-implementation of Claude Code's permission
matcher semantics (literal-substring globs, deny-before-allow,
per-subcommand compound parsing). The helper documents which Claude Code
behavior version it models; implementation verifies the modeled semantics
against current Claude Code documentation (research-rigor
version-sensitive trigger) and records the sources consulted in the
kickoff brief risk register.

**Alternatives considered:**
- Drive the real Claude Code binary per fixture. Rejected because: no
  supported headless interface exercises permission evaluation in
  isolation; CI would gain a heavyweight, version-drifting dependency.
- No oracle, assert against hand-written expectations only. Rejected
  because: expectations without a documented matcher model re-encode the
  exact manual reasoning the 2026-06-22 observation flagged as the risk.

**Chosen because:** a documented model makes matcher assumptions
explicit and testable; when Claude Code's matcher changes, the model doc
is the single place the divergence surfaces.

### D-5: Hashed seed list, human-provisioned plaintext  (N)

**Decision:** The purged-identifier check carries SHA-256 hashes of
normalized identifiers in a committed seed file. The checker tokenizes
tracked text (text files only; the binary-exclusion rule is documented
with the normalization rules), normalizes candidate tokens identically —
emitting boundary-split and embedded-form candidates (identifier inside
a URL, `mailto:`, slug) so casual reformatting is still caught, with
in-scope and out-of-scope reintroduction shapes recorded here — hashes
in a single-process batched pass (one `perl -MDigest::SHA` pass — perl
with Digest::SHA is present on all target platforms — or equivalent, not
a fork-per-token, which `sha256sum`/`shasum` would otherwise force since
they digest a whole stream), and compares; it runs in the `check` aggregate everywhere,
including fork-PR CI, and fails closed on a missing, malformed, or
zero-hash seed file with a committed minimum-real-seed count as the
non-vacuity floor. Its content pass overlaps `scan:secrets`' tree read;
the overlap is accepted (different match classes). The plaintext
identifiers are provisioned by the human out-of-band at execution time
through a non-logging stdin path and never enter the repo. Recorded
caveat: the purged identifiers are low-entropy names, so their hashes
are offline-guessable by a determined party; the guard's threat model
is accidental re-introduction, not adversarial secrecy, and that
residual risk is accepted. Human-selected 2026-07-17.
*(Amended at kickoff lens pass 2026-07-17: fail-closed posture,
non-vacuity floor, embedded-form normalization, batched hashing,
binary scoping, and provisioning hygiene added.)*

**Alternatives considered:**
- Machine-local plaintext seed, check skips in CI. Rejected because: the
  guard would be absent exactly where the seed observations demand it
  fire (CI), letting a re-leak merge and be caught late.
- Hybrid hashed-CI plus machine-local plaintext overlay. Rejected
  because: two code paths to test and keep honest, for marginal matching
  gain over normalization-plus-hashing.

**Chosen because:** full CI enforcement with nothing readable committed;
the accepted-risk caveat is recorded here rather than discovered later.

### D-6: Fork-PR posture — safe-by-construction, affirmed and pinned  (N)

**Decision:** The working posture: PR-authored code may execute under
`pull_request`, but only ever with a read-only token and zero stored
secrets. The REQ-C1.1 audit verifies the full reachable surface
(permissions, secret references, cache poisoning, artifact writes,
privileged `workflow_run` chains) against this premise; REQ-C1.2's
check mechanically pins it (no `pull_request_target` anywhere;
read-only *effective* per-job permissions on `pull_request`-reachable
jobs; no stored-secret reference — `secrets.*` excluding the workflow's
own `secrets.GITHUB_TOKEN`, governed by the read-only permissions
assertion — and no `secrets: inherit` reachable from `pull_request`,
including through reusable-workflow calls; write-holding `workflow_run`
workflows keep their base-branch filter and consume no PR artifacts).
Accepted residual: cache and artifact posture are audited once by
REQ-C1.1, not continuously pinned — the current workflows use no cache
or artifact actions, and cache-semantics assertions are brittle;
revisit if one lands. A falsifying audit finding reopens this decision
rather than being absorbed. Isolated-runner redesign is out of scope
unless the audit demands it. Human-selected 2026-07-17.
*(Amended at kickoff lens pass 2026-07-17: stored-secrets sharpening
(`GITHUB_TOKEN` exempt), `workflow_run`/effective-permissions/
`secrets: inherit` scope, and the cache/artifact audit-only residual
recorded.)*

**Alternatives considered:**
- Isolated-runner direction (lint-only on forks, full check on push).
  Rejected because: heavier CI machinery and degraded fork-contributor
  feedback, not evidenced as needed by the 2026-07-16 triage.
- Defer the posture entirely to the audit task. Rejected because: it
  guarantees a mid-execution Awaiting-input stall on a decision framable
  now; the audit still holds falsification power.

**Chosen because:** matches the current, verified CI configuration
(top-level `contents: read`, no secrets) and converts the posture from
implicit to mechanically pinned.

### D-7: Transitive eval detection inside the existing guard  (N)

**Decision:** `scripts/check-no-ci-evals.sh` gains a mise task-graph
closure pass: parse `mise.toml` task-graph edges (`depends`,
`depends_post`, `wait_for`), take the root set of tasks invoked from
workflow files, and fail if the closure reaches any `eval:`-namespace
task; task run bodies are scanned with the workflow pass's
invocation-form matching, and a run-body `mise run <task>` invocation
feeds the closure as a graph edge (second-order
run-body→depends→eval chains are caught). Parse boundary: `mise.toml`
only — file-based task definitions (`tasks/`, `.mise/tasks/`) are
outside the parse and recorded here as the accepted boundary. The
closure fails closed when `mise.toml` is present but unparseable or
parses to zero tasks, and when workflow parsing yields zero roots
while workflows exist. One guard, one registration, three passes
(workflow-text scan retained; graph closure and run-body scan added).
*(Amended at kickoff walkthrough 2026-07-17: edge kinds broadened,
run-body pass added.)*
*(Amended at kickoff lens pass 2026-07-17: run-body invocations feed
the closure; parse boundary and fail-closed posture recorded.)*

**Alternatives considered:**
- A separate `check:no-transitive-evals` script. Rejected because: two
  guards for one invariant splits the registration surface REQ-H1.2
  exists to keep coherent, and the failure story is the same invariant.

**Chosen because:** the depends-chain vector (obs:9de09feb) is a blind
spot of the existing guard, so the fix belongs in that guard's scope.

### D-8: Hard-fail committed budgets for test wall-clock  (N)

**Decision:** `check:test-time` enforces a committed per-file budget and
a suite-total budget — the `check:instructions` discipline applied to
time (explicit numbers, budget bumps are conscious, reviewed edits in
the PR that slows things; measured ≥ budget trips, matching that
guard's convention). The gate consumes a persisted sub-second timing
report emitted by the test runner during the single suite run and never
re-invokes the suite (a re-run would double CI wall-clock against
ci.yml's 15-minute cap); it fails closed on a missing report or a
discovered file with no timing entry. In CI — the reference runner the
budgets are measured on — exceeding either budget fails
`mise run check` outright; locally the gate warns loudly without
failing, since dev machines differ in core count and contention from
the calibration context. Budgets are measured and enforced in the same
scheduling context; the 30–50% headroom covers runner noise only, with
aggregate-contention effects noted (the `check` aggregate's added
concurrent guards lengthen suite wall-clock independent of test
changes). Initial values are set at execution from the measured
post-split, post-fixture baseline and recorded in the task's PR; the
budget config is a separate committed file, not `config/defaults.yml`
top-level keys (which would trip the options-reference tether).
Human-selected 2026-07-17.
*(Amended at kickoff lens pass 2026-07-17: report-driven wiring, no
suite re-run, fail-closed on missing entries, boundary operator, CI
hard-fail / local loud-warn split, measurement context, and budget-file
location pinned.)*

**Superseded-by: D-14** (2026-11-13), in part — the gate also warns, without
failing, once a file reaches a committed fraction of the per-file budget;
the fail boundary, the CI-fails and local-warns split and every other
property above stand.

**Superseded-by: D-18** (2026-12-24), in part: the suite-total budget is
replaced by a mean per file and a per-shard budget; the mean is judged with
runner speed divided out instead of as measured, so its headroom is a few
percent and the 30 to 50% stays for files and shards; and from core-rewrite
Task 15 on, a slow file that a pull request does not change does not fail that
pull request. The per-file budget, the report-driven wiring, the CI-fails and
local-warns split and every other property above stand.

**Alternatives considered:**
- Warn-then-fail grace band. Rejected because: the warn band is where
  boiling-frog regressions live — the exact failure mode obs:cf6a2bd2
  documents.
- Total-only budget. Rejected because: a new straggler can hide inside
  total headroom; the current 9–10 minute file grew under precisely this
  blindness.

**Chosen because:** the repo already proved the pattern with
`check:instructions`; symmetry makes the gate legible.

### D-9: Split stragglers before budgeting  (N)

**Decision:** The three straggler files are split (or slimmed where a
fixture is redundant) to fit the per-file split target before
`check:test-time` budgets are set, preserving coverage (assertion count
not reduced; suite passes before and after). Terminology: the *split
target* is the per-file ceiling Task 6 splits down to, proposed in its
PR from split feasibility and accepted at review; the *budget* is the
committed gate value Task 7 derives from the measured baseline plus
headroom. Task 7 depends on Task 6 and on every fixture-adding guard
task (1–5, 9, 10) so budgets are set against the full post-split,
post-fixture baseline, not the pathological current one — a budget set
before sibling guard fixtures land would turn their merges into
tripwires.
*(Amended at kickoff lens pass 2026-07-17: split-target vs budget
terms defined; Task 7 re-ordered after all fixture-adding tasks.)*

**Alternatives considered:**
- Budget first with generous limits, split later. Rejected because:
  budgets sized to today's stragglers ratify the pathology and never
  tighten (nobody revisits a green gate).

**Chosen because:** obs:78f60119 shows the wall-clock floor is the
stragglers, not parallelism; the budget should encode the healthy
baseline.

### D-10: Drift-tether mechanisms  (N)

**Decision:** Three tethers, each in the `check` aggregate:
`check:doctrine-index` asserts every `doctrine/*.md` (minus README) has
an index row in `doctrine/README.md` (mirror of
`check-options-reference`); a test parses the backend-capability-contract
prose table and asserts both `caps_for()` in
`scripts/orchestrate-backends.sh` and `docs/fleet.md`'s
backend-capability table (a third restatement of the same data) match
it under a specified normalization contract (`n/a`↔`na`, "(default)"
and backticks stripped, fixed field order) so the test is green on
today's agreeing surfaces and fires only on real divergence; and
`check-options-reference` is widened to cover `docs/fleet.md`'s
knobs-table defaults against `config/defaults.yml`. Each tether fails
closed when either side parses to zero rows (the reformatted-to-empty
silent-no-op the options-reference zero-key guard already prevents) and
when a referenced file is missing.
*(Amended at kickoff lens pass 2026-07-17: `docs/fleet.md` backend
table folded into the capability tether; normalization contract and
zero-row fail-closed guards added.)*

**Alternatives considered:**
- Drop the literal defaults from `docs/fleet.md` and point at the
  options reference. Rejected because: inline values are what makes the
  fleet doc readable standalone; a mechanical tether satisfies
  output-hygiene's cite-or-regenerate rule equally well.
- A single machine-readable capability-advertisement source that both
  the contract doc and `caps_for()` derive from. Rejected because: a
  generation step for a four-row table is heavier than a drift test;
  revisit if the backend set grows.

**Chosen because:** all three reuse existing, proven check shapes in
this repo, keeping each tether small and auditable.

### D-11: Templates join lint:md with a scoped config if needed  (N)

**Decision:** `templates/**/*.md` is added to the `lint:md` glob. If
template placeholder syntax trips markdownlint rules, a scoped
`.markdownlint.jsonc` inside `templates/` relaxes exactly those rules
(the `specs/.markdownlint.jsonc` precedent), never the global config.

**Alternatives considered:**
- Leave templates excluded. Rejected because: obs:3b28dbe4 records the
  drift risk; adopter-facing templates deserve at least the lint floor.

**Chosen because:** smallest change that closes the gap, with a
sanctioned precedent for the exception mechanism.

### D-12: CDPATH house-pattern check  (N)

**Decision:** A `lint:shell`-adjacent check flags any script under
`scripts/`, `tests/`, or `githooks/` that uses `cd` inside a command
substitution (`$(cd ...)` or backtick form) without a top-level
`unset CDPATH`. Enumeration is by shebang, not `*.sh` extension, so the
extensionless `githooks/` hook files (the reason the scope was widened)
are actually covered.
*(Amended at kickoff walkthrough 2026-07-17: `hooks/` added to scope.)*
*(Amended at kickoff lens pass 2026-07-17: scope dir corrected to
`githooks/`; shebang enumeration so extensionless hooks are covered.)*
The check's doc records the companion convention from the 2026-06-17
observation: a script resolving paths via cd-substitution should get one
regression test running under `CDPATH=.` rather than relying on the
harness-wide unset.

**Alternatives considered:**
- Shellcheck custom rule / wrapper only. Rejected because: shellcheck
  has no CDPATH rule; a wrapper would still need the same grep logic
  with more moving parts.
- Convention plus review vigilance (status quo). Rejected because:
  `spec-walkthrough.sh` already shipped through `/polish` convergence
  missing the unset — vigilance demonstrably failed.

**Chosen because:** the pattern is mechanically detectable, and the
harness's own global unset actively masks regressions (the observation's
key finding), so only a dedicated check makes the gap visible.

### D-13: Catalog entries for the generalizable guard classes  (N)

**Decision:** The core guard catalog (`doctrine/guard-catalog.md` +
`config/guard-catalog.yaml`) gains a pinned-action-freshness entry
(signal-only: surface stale action SHA pins; never auto-bump), and the
guard classes this spec ships that generalize across adopter repos
(test-time budget, CDPATH house pattern) are registered as catalog
entries alongside it. Each entry declares its `category` and
core-vs-breadth placement; where the existing category enum has no fit
(test-time budget, house pattern), the entry ships with the
`doctrine/guard-catalog.md` §"Guard categories" amendment that adds the
category, and `tests/test-builder-guards.sh`'s dogfood assertion is
kept green (a repo-bespoke guard the builder is not expected to
reproduce is placed so the assertion does not demand it). The
pinned-action-freshness entry states its degraded-network posture (a
loud unknown, never a silent "fresh"). Repo-local values (budget
numbers, seed hashes) stay out of the catalog. Every shipped guard is
registered in the `check` aggregate, the guard catalog / dogfooding
list, and the docs (`docs/CONTRIBUTING.md` §"The quality gate") per
REQ-H1.2, and the registration invariant is itself held by a standing
check.
*(Amended at kickoff lens pass 2026-07-17: category/core-vs-breadth
declaration and category-enum amendment obligation, degraded-network
posture, and the doc/dogfooding registration surfaces added.)*

**Alternatives considered:**
- Pinned-action freshness as a repo-local check only. Rejected because:
  the 2026-06-11 observation explicitly frames it as a catalog-entry
  candidate for the builder's dependency-adoption dimension; any
  SHA-pinning adopter has the same freshness gap.
- Auto-bumping pins (Dependabot-style). Rejected because: out of scope
  by human decision; a silent pin bump is itself a supply-chain event
  that deserves human review.

**Chosen because:** capability-vs-style: the mechanisms generalize (core
catalog), the values are local (this repo's config).

**Superseded-by: D-17** (2026-12-03), in part — the pinned-action-freshness
entry gives way to a dependency-update bot; the test-time budget and
CDPATH entries, the registration check and every other property above
stand.

### D-14: An early-warning band ahead of the per-file budget  (N)

**Decision:** `check:test-time` adds a warning band under the per-file
budget. The budget file gains a required key, `warn_percent`, set to 80
(open interval from 0 to 100; anything else is exit 2, like every other
key). A file whose measured execution time is at or over
`per_file_seconds` times `warn_percent` over 100, and under
`per_file_seconds`, prints one warning line naming the file, its time and
the budget. The line is printed in CI and local modes alike and never
changes the exit status; when `GITHUB_ACTIONS=true` it is also emitted as a GitHub Actions
`::warning::` annotation so it surfaces on the run summary, not only in the
job log. A file at or over the budget is reported only by the existing
verdict. The ranked table marks banded files. The band applies to the
per-file budget only: the mean-file and per-shard budgets already move
slowly and carry their own headroom, and one fraction per budget is a
decision for when one of them is seen creeping unwarned.
*(Supersedes D-8 in part: D-8's fail boundary and its CI/local split are
unchanged; it rejected a warn band that stands in for failing.)*

**Alternatives considered:**
- Fail at the warn fraction. Rejected because: the 30 to 50% headroom
  already sits inside the budget to cover runner noise, so a lower fail
  line turns that noise into red CI on green code, the cost D-8 priced in.
- Warn only in local mode. Rejected because: the creep was found on a
  release commit's run; local numbers are not the baseline (the budget
  file's own header says so), so the warning must reach the reference
  runner's log.
- Print the ranked table's top rows and call that the warning. Rejected
  because: local mode prints only the slowest ten and CI prints every file,
  so neither names the near-budget files as such, and nobody reads a
  table for a threshold they do not know.
- One shared warning fraction across all three budgets. Rejected for now
  because: the mean sits near 77% of its budget on ordinary runs, so a
  shared 80% would warn constantly and train readers to skip it.

**Chosen because:** D-8 rejected a warn band as a grace period that lets
growth pass; this one is additive, the trip is unchanged, and the
reproduced failure was exactly a file that reached 134 to 137 s against a
120 s budget with nothing earlier to read. A warning is the cheapest signal
that turns the conscious-bump rule into a decision made before the release
commit instead of on it. The 80% value is a drafting default awaiting the
kickoff's confirmation; the evidence file would have warned from 96 s.

### D-15: The adoption cost lives on the decision that adopts a language  (N)

**Decision:** A design decision that adopts a language, a runtime, or a
separately built component carries an `**Adopts:**` line and an
`**Adoption cost:**` line, directly after it, with a `- Label: text`
bullet list of the five items REQ-I1.1 names, placed after its
`**Chosen because:**` field. Adopting means bringing a build
manifest, or a language or runtime the repository does not yet build or
run; a library added through an existing manifest is a dependency, which
the dependency-adoption domain's existing checklist covers.
`doctrine/spec-format.md` defines the line and the list in the D-ID
convention as an additive rule (no format version change), and
`scripts/spec-validate.sh` errors on an `Adopts:` decision whose list
misses an item, holds an empty one, or has no `https://` link in
`Quality tooling:`. The validator already runs at kickoff pre-flight and
blocks sign-off on errors at Ready and Active, so a bundle cannot be
signed off with the cost missing. Whether a decision adopts something is
judgment, so the prompt is doctrine: the dependency-adoption domain in
`doctrine/decision-domains.md` adds the trigger and one disposition
pointing at the spec format, so the five labels are defined in one
place, and the kickoff gap check already walks every domain. The quality tooling is researched
once, at adoption, by the adopting spec's author, as Go's was when the
operator asked; the guard catalog's per-language entries stay starting
points.

This spec owns all three pieces, touching `doctrine/spec-format.md`,
`doctrine/decision-domains.md` and `scripts/spec-validate.sh`, rather than
handing the validator rule to format-grammar: the `Adopts:` line the
validator checks is the line the tripwire (D-16) reads, so one contract
split across two specs would need two amendments kept in step, and
format-grammar's scope is the parse grammar (fences, headers,
duplicates), not content rules.

Altitude, extending D-1: *doctrine* — the domain trigger and the field
definition; *capability* — the validator rule and the tripwire;
*mechanism* — planwright's `check:stack-adoption`; *local value* — each
spec's adoption record and the baseline.

**Alternatives considered:**
- Per-folder tooling declarations with ten guard classes, waivers and
  research refresh timers (this amendment's first draft). Rejected
  because: they add upkeep in every folder of every repository against
  one recorded incident, and they fire after the code exists rather than
  at the decision that went wrong.
- A completeness contract on the guard catalog's language entries.
  Rejected because: a static list goes stale, and the operator asked for
  tooling researched when a language is adopted.
- A kickoff check item only, with no validator rule. Rejected because:
  the operator asked for sign-off to be refused without the cost, and a
  check item ends in a disposition a reviewer can accept as a risk.
- A language-idiom lens in the review fan-out. Rejected because: no
  recorded incident is an idiom slip a lens would catch, and tooling
  chosen at adoption covers the language's mechanical checks.
- Ownership in format-grammar. Rejected because: see above.

**Chosen because:** the recorded failure is a decision (core-rewrite's
Go decision) that crossed the dependency-adoption domain, whose checklist
never asks about tooling, CI or ownership; asking the question and
refusing sign-off without its answer is the smallest change that would
have stopped it.

### D-16: A build-manifest tripwire, and fixtures out of detection  (N)

**Decision:** `scripts/check-stack-adoption.sh` lists tracked build
manifests with `git ls-files` (the names REQ-I1.3 lists, at any depth,
excluding `fixtures`, `testdata` and `vendor` path segments) and fails
when one is named neither as a whitespace-separated token on an
`**Adopts:**` line of a signed-off spec (its kickoff brief records an
anchor, so a spec reopened to Draft keeps covering what it adopted) nor
in the `stack_adoption_baseline` knob: space-separated
repository-relative paths (a path with a space cannot be listed), empty
in `config/defaults.yml`, set in the tracked `.claude/planwright.yml`,
read through `scripts/config-get.sh`, with an options-reference row. CI
sees only the tracked layers; a machine-local override changes only that
machine's local run. The failure names each manifest and both ways to
cover it. With no spec root only the baseline covers; a spec root that
exists but cannot be read fails closed. planwright runs it as
`check:stack-adoption` in the `check` aggregate, with `core/go.mod` in
its baseline, Go's tooling being fixed by its own unit. Adding a
baseline path later is a one-line diff a reviewer sees; nothing
mechanical stops it, an accepted residual. Separately,
`scripts/builder-guards.sh` adds `fixtures` and `testdata` to the path
segments its detection prunes, which already holds `vendor`.

**Alternatives considered:**
- A guard-catalog entry shipping the check to adopters. Rejected for
  now because: the one recorded incident is planwright's own, adopters
  already get the plan-time rule through the spec validator, and an entry
  brings a doctrine paragraph, dogfood and schema rows to keep.
- Fail only on manifests a pull request adds, with no baseline. Rejected
  because: it needs the base commit in every CI checkout and cannot run
  in a local `mise run check`, while the baseline is one config line.
- A mapping file from each manifest to its spec and decision. Rejected
  because: the `Adopts:` line already names the manifest, so a second
  list only duplicates it.
- Detect languages by file extension too. Rejected because: the one
  recorded incident brought a manifest, the manifest-less language on
  record (the TypeScript mod) was tooled correctly, and extensions need a
  per-repository ignore list for every data and prose type.
- No tripwire, the plan-time rule alone. Rejected because: the plan-time
  rule depends on someone marking the decision; the tripwire fails the
  first pull request that brings an unmarked manifest.

**Chosen because:** one small script and one config line catch every
new manifest, whether a new language or a second project in an existing
one, at the pull request that brings it, and point at the decision that
must carry its cost.

### D-17: Dependency freshness by Dependabot  (N)

**Decision:** planwright commits `.github/dependabot.yml` enabling
version updates for the `gomod` ecosystem at `/core` and for
`github-actions`, checked weekly, minor and patch updates grouped into one
pull request per configured directory and majors left separate, with
`chore(deps)` commit messages so release-please cuts no release for them.
The core guard catalog's `pinned-action-freshness` breadth entry, its
comment block, its doctrine paragraph, its dogfood mention and the test
rows asserting it are removed; no catalog entry replaces it. Each update
is a pull request a human merges. Dependabot pull requests run with a
read-only token and no repository secrets, and the existing Dependabot
handling in `.github/workflows/pr-agent.yml`, `scripts/check-runs.jq` and
`scripts/mc-readiness.sh` already covers them. An adopter overlay that
still names the removed entry meets the existing malformed-overlay
handling. Tool versions pinned in `mise.toml` are outside Dependabot's
reach and stay hand-bumped when a toolchain changes. A later adoption
that brings a manifest adds its ecosystem to the file, named in its
adoption record's `CI:` item.
*(Supersedes D-13 in part: the pinned-action-freshness entry; the
test-time budget and CDPATH entries and every other part of D-13
stand.)*

**Alternatives considered:**
- Renovate. Rejected for now because: it also reads `mise.toml`, but it
  needs a third-party app with write access to the repository, a posture
  change for a public repository with no recorded stale-tool incident.
- Keep the signal-only pinned-action entry. Rejected because: it was
  catalogued and never run here, and a bot pull request replaces the
  signal with the fix.
- A catalog entry recommending Dependabot to adopters. Rejected because:
  nothing on record shows an adopter missing it, and it would be one more
  entry to keep.

**Chosen because:** Dependabot is GitHub's own bot, configured by one
committed file, so freshness costs one weekly pull request per ecosystem
to merge and no infrastructure; the July objection to auto-bumping, a
silent pin bump, does not apply to a pull request a human merges.

### D-18: Runner speed is divided out of the mean test time  (N)

**Decision:** `check:test-time` judges the mean time per file with each
report's runner speed divided out, as pull request 1355 built it (commit
`fa8e2fdcd`). The per-file and per-shard budgets stay judged as measured.

*How speed is measured.* `config/test-durations.tsv` holds each file's usual
time, and `config/test-group-speeds.tsv` the shard speeds of main's recent runs
(fifteen when drafted). A shard's speed is the median of its files' measured
times over their usual ones, files that usually take under a second left out,
divided by the average of main's recent shard speeds; a few slower files do not
move it. The gate's log calls a shard a group. One command,
`mise run test:refresh-durations`, rebuilds the two tables together.

*The mean's headroom.* With runner speed divided out a few percent is enough:
the limit when drafted, 13.5 s, is 2.8% over the slowest of those runs
(13.13 s). What the limit means also rests on the two tables, so a refresh
moves it without an edit to any budget.

*The warning.* A slowdown shared by all tests is divided out with the runner's
speed. The gate therefore compares the shards' average speed with main's recent
average, and warns from `suite_slowdown_warn` on (1.15 when drafted, kept in
`config/test-time-budget.yml` beside the budgets). It never fails for it: of 35
recorded runs three reached 1.15, all because of slow runners (in the highest,
1.267, about 3% was the run's own code).

*The mean and the shards.* The mean per file replaced the suite total on
2026-11-01 (pull request 779), because a total grows with every file added; the
per-shard budget came with the sharded runs. D-14 and the scope already name both; REQ-E1.1 and
D-8 were never updated, which this decision corrects. D-14's reason for no warn
band on the mean, that it sits near 77% of its budget, is out of date: the
fifteen runs sit at 91 to 97%, so such a band would warn on every run.

*A slow file the pull request does not change.* From the merge of core-rewrite
Task 15 on, which builds it, such a file is run once more and reported, and does
not fail that pull request for its own time (core-rewrite REQ-G1.4). It holds on
pull requests only: on every other CI run, main's among them, such a file still
fails, and the mean and the slowest shard fail a pull request whatever files it
changes (core-rewrite REQ-G1.19 and D-54). That both times are reported is added
here. Until then it fails like any other.
*(Supersedes D-8 in part: the suite total, judging the mean as measured, the
mean's headroom, and failing a pull request for a file it does not change.)*

*What the gate cannot see:*

- A suite that grows by adding files no longer fails on its total time. CI adds
  shards up to `shard_count_max`, and only then does the per-shard budget show
  the growth. When drafted CI already ran the most Linux shards allowed, ten.
- A slowdown shared by all tests only warns, and fails only once it takes a
  file or a shard over its own budget. Added to those 35 runs, one of 15%
  would have warned on 23 and one of 30% on all; a smaller one mostly goes
  unseen.
- Fast runners hide it further: in a made-up run with every test 1.3 times
  slower on fast runners, the gate passes without a warning, where the gate
  before this change failed.
- The per-file and per-shard budgets still include machine speed: a slow runner
  can fail them, and a fast one can hide a slower file.
- From core-rewrite Task 15 on, a file that gets slow through a change
  elsewhere, in a script it calls for example, is only reported on that pull
  request, and fails main's own run after the merge if it is really slow.
- A slowdown in a few files fails the mean only once it adds about 0.4 to
  1.1 s to it, at the drafted limit. One in many files needs more, since it also moves the median
  that stands for runner speed.
- An unsharded run gets no slowdown warning, being one machine.
- Only Linux shards are judged, on main too, so a slowdown on macOS or Alpine
  alone is not seen.
- A refresh of the tables after a slowdown makes it the new normal for the
  warning, which stops. The mean is then measured against the slower times, so
  unrelated pull requests start to fail if the slowdown is larger than the
  budget's margin.
- Damage to the tables can go unnoticed: two that do not belong together, after
  a hand edit for example, or a speed row that lost its last columns.

*Where it stops instead.* If more than half of a shard's files are new or
renamed, the gate exits 2. The refresh reads main's runs only, so it cannot
supply times for files that exist only on the branch, and no other way out is
documented yet.

*Human-selected 2026-12-25:* a slowdown shared by all tests only warns; the mean
stays at 13.5 s; the per-file and per-shard budgets stay judged as measured for
now; and the figures stay in the budget file.

**Alternatives considered:**
- Keep judging the time as measured and raise the budget. Rejected because:
  runners differ by about 1.7 times, so a budget that lets slow ones pass also
  hides slower tests on fast ones. Two runs of main that passed every test
  measured 14.957 s and 15.937 s, over even the raised budget of 14.0 s.
- Fail on a slowdown shared by all tests. Rejected because: one run cannot tell
  it from slow runners, and all three of the 35 runs that would have failed at
  1.15 were slow runners.

**Chosen because:** a build should fail for slower tests and not for the
machine it drew. The price is that a slowdown shared by all tests does not fail;
a large one stays in view through a warning that shows on most runs until the
tables are refreshed.

## Changelog

- 2026-12-24 (amendment 2, meaning-class): D-18 added and D-8 marked superseded
  in part, a second time; REQ-E1.5 carries it.

- 2026-12-03 (amendment 1, meaning-class): D-15 to D-17 added for stack
  adoption, D-17 superseding D-13 in part; REQ-I1.1 to REQ-I1.4,
  REQ-H1.4 and Tasks 13 to 15 deliver them.

- 2026-11-13 (reopened by `/spec-draft`, meaning-class): D-14 added and
  D-8 marked superseded in part; REQ-E1.4 and Task 12 deliver it. The
  bundle's stored status moves Ready to Draft pending the scoped kickoff.
- 2026-07-22 (Task 2 execution, expression-only): corrected D-2's
  factual side-note on bypass mechanics against `githooks(5)` for the
  installed git (2.55): `--no-verify` does not suppress
  `prepare-commit-msg` (the amend accident-catcher's deliberate bypass
  is the `--amend -m`/`-F` family or temporarily unsetting
  `core.hooksPath`), and `git rebase --no-verify` does exist and
  bypasses `pre-rebase`. No decision changed: the hooks remain the
  accident-catching enforcement layer with deliberate human bypasses;
  only the description of which flag bypasses which hook was wrong.
