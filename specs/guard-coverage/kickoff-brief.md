# Guard Coverage — Kickoff Brief

**Spec:** specs/guard-coverage
**Spec commit at walkthrough start:** 7a4ef7f921cd38e7d4ab24bcb067337ffab12228
**Walkthrough date:** 2026-07-17
**Mode:** first activation (Status Draft, no prior brief)
**Validator:** `scripts/spec-validate.sh specs/guard-coverage` — 0 errors, 0 warnings (Draft)
**Config:** `commit_on_kickoff: true` · `mark_spec_pr_ready_on_kickoff: true` (defaults; local overlay overrides neither)
**Format-version:** 2 (stored status rests at Ready after sign-off; Active/Done derived)
**Rule docs:** all seven resolved via `scripts/resolve-rule-doc.sh` (core layer, 0.14.1 cache — byte-identical to this repo's `doctrine/` copies, verified at pre-flight)

## 2. Goal & glossary

**Restatement.** guard-coverage converts nine triage-confirmed (2026-07-16)
holes in the invariant-protection layer into mechanical guards (CI checks,
repo-side git hooks) or recorded audit decisions, plus one doctrine
amendment (the Performance lens learns to see whole-system test/CI rot).
The meta-goal: regressions in the layer that protects the hard invariants
and CI-honesty guarantees become tool-caught rather than vigilance-caught.

**Rules out.** Patching/re-implementing Claude Code's matcher (modeled as a
test oracle only); promoting deny globs to a security boundary (hooks are
enforcement, globs defense-in-depth); isolated-runner redesign unless the
fork-PR audit demands it; automated pin-bumping; evals in CI under any flag;
suite-wide perf work beyond the named stragglers; adopter application;
reopening the three Done source bundles.

**Assumes.** (a) The 2026-07-16 triage's nine holes are the working
universe of guard gaps — completeness rests on that triage. (b) Claude
Code's matcher semantics are modelable from documentation (D-4). (c)
`core.hooksPath` wiring reaches every clone/worktree shape workers use
(D-3's absence check exists because this can fail silently).

**Implicit terms resolved.**

1. *Reference runner* = the GitHub Actions CI runner (where the gate
   enforces); D-8's 30–50% headroom is its noise margin.
2. *Agreed per-file target* (Task 6) = a rough ceiling agreed before/at
   Task 6, formalized by Task 7 from the post-split baseline; pressed
   again in the REQ-E group walk.
3. *Guard / guard inventory* = a mechanical, tool-grounded check wired
   into `mise run check`, a repo-side git hook, or CI; inventory = where
   guards are discoverable (check aggregate + guard catalog + docs).
4. *Tracked tree* (REQ-B1.1) = what `git ls-files` enumerates; untracked
   and ignored content is out of reach by design.
5. *House pattern* = a repo-wide scripting convention promoted from
   review-vigilance to a checked rule.

Signed off: 2026-07-17

## 3. Requirements walkthrough

All eight groups (A–H) walked. Per-group outcomes:

- **A (deny hardening).** Restated: fixture-tested matcher model +
  repo-side hooks as enforcement. Probed and closed: worker hook-bypass
  vectors (`--no-verify` any position; `git -c core.hooksPath=…` prefix,
  which also evades the literal-substring amend denies) added to
  REQ-A1.1/A1.2, Task 1's fixture table, and the deny-glob set. Policy
  confirmed: hooks bind humans too; `--no-verify` stays the human's
  deliberate escape hatch.
- **B (purged identifiers).** Probed: commit messages were outside the
  tracked-tree scope yet become permanent public history. Decision:
  Task 2's `commit-msg` hook additionally screens messages against the
  hashed seed list (hash compare needs no plaintext); REQ-B1.1 and
  Task 3 extended; Task 3 now depends on Task 2.
- **C (fork-PR).** Grounded against the three real workflows (ci,
  release-window: `pull_request` + `contents: read`, no secrets;
  release-please: `workflow_run` on main only). Decision: the secrets
  assertion targets stored secrets — `secrets.GITHUB_TOKEN` exempt, its
  privilege governed by the read-only-permissions assertion (which also
  covers the `github.token` alias spelling).
- **D (eval transitivity).** Grounded: one `depends` block today, no
  run-body task invocations. Decision: closure broadened to all mise
  edge kinds (`depends`, `depends_post`, `wait_for`) plus a run-body
  scan reusing the workflow pass's invocation-form matching.
- **E (wall-clock budget).** Circularity resolved: Task 6's PR proposes
  the per-file target from split feasibility, accepted at PR review;
  Task 7 formalizes budgets from the measured post-split baseline +
  30–50% headroom. Per-file budget = one ceiling for every file.
  Reference runner = GitHub Actions CI.
- **F (drift tethers).** Confirmed as specced; direction of truth for
  the capability contract is the prose table (registry changes require
  the doc edit first).
- **G (lint + house patterns).** Confirmed; gap-fill applied: CDPATH
  check scope extended to the new `hooks/` directory Task 2 introduces.
- **H (catalog).** Confirmed as specced.

**Consolidated edit list (all applied in place, Draft rules):**

1. REQ-A1.1 + Task 1 + test-spec A1.1: hook-bypass fixture rows and
   deny-glob additions (`--no-verify`, `git -c` prefix forms).
2. REQ-A1.2: globs extended to cover hook-bypass spellings.
3. REQ-B1.1 + Task 3 + test-spec B1.1: commit-msg message screening;
   Task 3 dependency none → 2.
4. REQ-C1.2 + Task 4 + test-spec C1.2: stored-secrets sharpening
   (GITHUB_TOKEN exempt).
5. REQ-D1.1 + Task 5 + test-spec D1.1: closure over all edge kinds +
   run-body scan.
6. Task 6 + test-spec E1.2: per-file target proposed/accepted in the
   Task 6 PR; reference runner named.
7. Task 10: CDPATH check scope gains `hooks/` (later corrected to
   `githooks/` in the §8 lens pass, when the hook dir was renamed).

Signed off: 2026-07-17

## 4. Design walkthrough

All 13 D-IDs accounted for; reconciled ledger:

- **Confirmed (4):** D-1, D-4, D-9, D-11 — rationale intact as drafted
  (D-9's split-target/budget terms were later clarified in the lens
  pass but the decision is unchanged).
- **Amended (9), each in place with a dated annotation:** D-2, D-3, D-5,
  D-6, D-7, D-8, D-10, D-12, D-13. The requirements-walk amendments were
  D-2/D-7/D-12; the kickoff lens pass (below) added the rest. D-6 is
  amended (not confirmed as first recorded here): the stored-secrets
  sharpening and `workflow_run` hardening changed its check clause.

No design decision contradicts a walked requirement.

Signed off: 2026-07-17 (design ledger reconciled against the lens pass)

## 5. Verification approach

Coverage mix reviewed per `test-spec.md`'s intro (nineteen REQs after
the lens pass added REQ-H1.3; counts cited from that file, not copied
forward): `[test]`-including majority, four mixed entries (A1.3, B1.2,
H1.1, H1.2), one pure `[manual]` (C1.1), one pure `[design-level]`
(E1.3). Ownership: `[test]` runs in GitHub Actions CI via
`mise run check` (ci.yml runs the same tasks); `[manual]` sweeps are the
human's at task-PR review (C1.1 audit record at the Task 4 PR; A1.3
fresh-clone/worktree install exercise at the Task 2 PR); `[design-level]`
reviews land at the shipping PR (E1.3 at Task 8; H1.1/H1.2 design-level
arms at Task 11). B1.2's caveat review and H1.1's framing review are
satisfied by this walkthrough (D-5, D-13 walked and signed).

Dead paths: none — every named verification can run. Execution notes:
Task 3's "runs green in fork-PR CI" is end-to-end verifiable only once a
real fork PR exists (fixture verification suffices pre-merge); the
pre-push hook tests need a scratch bare remote in fixtures.

Signed off: 2026-07-17

## 6. Task graph

Reconstructed from the `Dependencies:` lines (authoritative; render on
demand via `scripts/spec-graph.sh`). The lens pass re-ordered Task 7 to
gate on the full fixture-bearing suite, changing the graph from the
walkthrough reading. Current shape: roots 1, 2, 4, 5, 6, 8, 9, 10;
Task 3 depends on 2; Task 7 depends on 1, 2, 3, 4, 5, 6, 9, 10 (all
fixture/check-adding tasks, so budgets see the whole suite); Task 11
depends on 1, 2, 3, 4, 5, 7, 9, 10 (Task 11 feeds directly on 2 as well
as via 3 — both edges are real: 2 ships the hook guard 11 registers).
Effort-weighted critical path now runs through Task 7's widened
dependency set (2 → 3 → 7 → 11), ~4.5 days.

Deliberate non-edges (do not "fix"):

- Task 11 does not depend on 6 — the split ships no guard; its output
  matters only via 7.
- Neither 7 nor 11 depends on 8 — a doctrine amendment, not a guard.
- Task 1 is independent of Task 2 — the deny-glob config edit and
  matcher fixture test need no hooks.

Signed off: 2026-07-17 (graph re-derived after the lens-pass Task 7
re-ordering)

## 7. Risk register

Decision-domains gap check: merged catalog consulted via
`scripts/resolve-catalog.sh decision-domains` (11 core domains, no
overlay additions). Domains the spec touches — auth, secrets-config,
caching (inside the fork-PR audit surface), dependency-adoption,
observability, deploy-migration — are all decided in the bundle or by
the human-selected security forks, except deploy-migration, which
produced row 4 below (detection decided in D-3; the rollout sweep is
the row's mitigation). No catalogued domain the spec touches is left
undecided.

| # | Risk | Mitigation / early signal |
| --- | --- | --- |
| 1 | Matcher-model drift: Claude Code changes matcher semantics; the D-4 model diverges while fixtures stay green against the stale model. | Model doc pins version + docs consulted; fixture table records current outcomes honestly; re-verify on Claude Code upgrades. Signal: a deny not firing in real sessions. |
| 2 | Human `--no-verify` bypass of the hook layer. | Accepted by design (signed §3): workers are the threat model and the glob layer backstops them; `--no-verify` is the human's deliberate escape hatch. |
| 3 | Seed-hash guessability (low-entropy purged identifiers). | Accepted residual per D-5: threat model is accidental reintroduction, not adversarial secrecy. |
| 4 | Existing clones/worktrees stay unwired when the hook layer lands (deploy-migration gap-check finding: rollout is non-atomic). | One-time re-wire sweep after Task 2 merges; the unwired-clone check fails loudly meanwhile. Signal: check red on a local run. |
| 5 | The fork-PR audit falsifies D-6's safe-by-construction posture. | Designed-for: a falsifying finding reopens D-6 as a design amendment; isolated-runner direction re-enters scope. Signal: the Task 4 audit record. |
| 6 | CI-runner timing noise trips the hard-fail budgets without a real regression. | 30–50% headroom over the measured post-split baseline; bumps are conscious reviewed edits with derivation recorded. Signal: budget failures on diffs touching no tests. |
| 7 | Task 2↔3 coupling: commit-msg hook and seed format span two PRs. | The 3→2 edge serializes them; the hook-extension fixture test catches format mismatch. |
| 8 | Seed provisioning is human-gated mid-execution (Task 3 needs out-of-band plaintexts). | Provisioning step documented in the check header; absent the human, Task 3 parks in Awaiting input rather than shipping empty seeds. Signal: a Task 3 PR with only test-token hashes. |
| 9 | Tracked `githooks/` + `core.hooksPath` is an arbitrary-code-execution vector: a covered git command on an untrusted fork-PR checkout runs that branch's hook code (surfaced by the panel lens pass). | Accepted residual (D-2): same caution as running an untrusted checkout's tests; hooks are small and diff-reviewed; reviewers unset `core.hooksPath` before operating on an untrusted branch. Open to the human as a D-2 tradeoff (accept / add a trust-gate / reconsider tracked hooks). |

Open questions: none carried — all resolved to decisions or recorded
above as explicit accepted risks.

Signed off: 2026-07-17

### Research record — matcher model (Task 1, D-4, risk row 1)

Appended 2026-07-29 during Task 1 execution. D-4 requires the modeled
matcher semantics to be verified against current Claude Code
documentation and the sources recorded here.

**Version modeled:** Claude Code CLI 2.1.220; documentation snapshot
2026-07-29. Reference git for the argv-spelling checks: 2.55.0.

**Sources consulted.** `code.claude.com/docs/en/permissions`
("Configure permissions") for evaluation order (deny → ask → allow,
first match wins, specificity irrelevant), whole-command glob matching,
wildcards at any position, the trailing-space word-boundary form, the
`:*` end-only suffix equivalence, the compound-command separator set,
wrapper stripping, and leading-environment-assignment handling;
`code.claude.com/docs/en/settings` for settings precedence and the
merge-not-override behavior of permission rules. The full rule set,
modeling boundaries, and the two unsettled assumptions are written up in
`docs/permission-matcher-model.md`, which the model library and the
fixture test both cite.

**Differential findings against real git 2.55.0** (each changed a deny
rule): `core.hooksPath` config keys are case-insensitive, so a
case-sensitive glob is evadable by casing — canonical and all-lowercase
spellings are denied and arbitrary casings are a recorded residual;
`git --config-env=<name>=<envvar>` is a real hooksPath-injection
spelling and is denied categorically; `--hooks-path` does not exist on
`git commit`, `git push`, or `git config`, so that categorical deny is
forward-compatibility only and the fixture row says so; `-n` is
`--no-verify` for `git commit` but `--dry-run` for `git push`, so the
short-flag denies are commit-scoped; `--fixup`/`--squash` accept
`=`-suffixed arguments that a `:*` rule cannot reach.

**Tradeoff accepted.** Flag denies match a flag name appearing inside a
quoted commit message (`git commit -m "docs: use --amend carefully"` is
denied). Fail-safe and recorded as `overblock` fixture rows rather than
narrowed, because narrowing them re-opens the flag-after-argument
evasions.

**Two additions beyond REQ-A1.1's enumerated spellings,** both inside
the class REQ-A1.2 names ("the hook-bypass spellings … so a worker
cannot bypass the hook layer with a spelling the glob layer never
sees"), surfaced for review rather than absorbed silently: the
`git commit -n` short form of `--no-verify`, and `git --config-env`.
Both are hook bypasses with no hook-layer backstop (they disable the
hook layer itself), which is why they were closed rather than recorded
as residuals.

**Ergonomics finding, deliberately not fixed here.** The shipped allow
list does not cover `git push -u origin <branch>` — the `-u` sits before
the remote, so `Bash(git push origin:*)` does not match and the first
push of a task branch falls through to the permission prompt. Recorded
as a fixture row, not fixed: widening an allow list is a permissions
widening that needs sign-off, and it is not a Task 1 deliverable.

### Audit record — fork-PR isolation (Task 4, REQ-C1.1, D-6, risk row 5)

Appended 2026-08-18 during Task 4 execution. REQ-C1.1 requires the
`pull_request` execution path to be audited over permissions, secret
references, cache poisoning, and artifact writes, with the conclusion
stated against D-6 and a falsifying finding surfaced as a design
amendment rather than absorbed.

**Surface audited.** Four tracked workflows, at
`e674424` (`origin/main`). `pull_request`-reachable: `ci.yml`
(`pull_request` + `push[main]`), `release-window.yml` (`pull_request`
+ `merge_group` + `push[main]`), `test-timing.yml`
(`pull_request[labeled]` + `workflow_dispatch`). Not reachable from
`pull_request`: `release-please.yml` (`workflow_run` on `ci`,
`branches: [main]`). No reusable-workflow `uses:` calls exist, so the
reachable set is the three files above and nothing else.

**Permissions.** All four declare a top-level `permissions:` block and
none overrides it at job level. The three `pull_request`-reachable
workflows are `contents: read` — read-only effective permissions on
every reachable job. `release-please.yml` alone holds write
(`contents: write`, `pull-requests: write`), and it is not
`pull_request`-reachable. No `pull_request_target` anywhere.

**Secret references.** Exactly one secret reference exists in the tree:
`secrets.GITHUB_TOKEN` in `release-please.yml`, the exempt case (not a
stored secret; its privilege is bounded by that workflow's declared
permissions). Zero stored secrets, zero `secrets: inherit`. The
`ci.yml` `npm install -g @anthropic-ai/claude-code@…` step needs no
credential — `claude plugin validate` is a purely local schema check.

**Cache poisoning.** No workflow uses `actions/cache` directly;
`jdx/mise-action` caches the pinned toolchain internally, on `ci.yml`
and `test-timing.yml` — both `pull_request`-reachable. GitHub's own
cache scoping bounds this: a PR run (fork PRs included) may READ the
default/base-branch scope but cannot WRITE into it, so a PR cannot
plant an entry a later `main` run restores. No standing check, per
D-6's accepted residual; re-audit if an explicit cache action lands.

**Artifact writes.** `test-timing.yml` uploads `test-timing-report`
from a `pull_request[labeled]` run — the one PR-produced artifact in
the tree. No workflow downloads any artifact, so there is no
PR-artifact → privileged-consumer chain. `check:workflow-posture`
asserts that half continuously (assertion 4).

**Sharpening, not a falsification — the `workflow_run` base-branch
filter is necessary but not sufficient on its own.** A `workflow_run`
`branches:` filter matches the TRIGGERING run's head branch, and for a
`pull_request` run that is the PR's head ref (verified directly against
this repo's own `actions/runs` API: every `pull_request` run reports
`head_branch` as the head ref, never `main`). A fork whose PR head
branch is literally named `main` therefore satisfies both
`branches: [main]` and `release-please.yml`'s
`workflow_run.head_branch == 'main'` guard, and `workflow_run` does
fire for fork-PR-triggered runs with the base repo's write token.
Impact here is bounded and does not falsify D-6: the job runs
`release-please-action` against the API only — no checkout of PR code,
no artifact download, no PR-derived input — so no PR-authored content
reaches the privileged context, and the worst case is an idempotent
early refresh of the standing release PR. D-6's premise (PR-authored
code never executes with a write token or a stored secret) holds. The
load-bearing control is the pairing D-6 already specifies: the filter
AND consuming no PR-produced artifact.

**Recommended hardening, surfaced not applied** (Task 4 ships the audit
and the check; editing CI config is a hard-disqualifier change and
`release-please.yml` is out of this task's deliverables): add
`github.event.workflow_run.head_repository.full_name ==
github.repository` to `release-please.yml`'s job `if:`, which closes
the fork-branch-named-`main` path outright. Not added to
`check:workflow-posture` as a fifth assertion: REQ-C1.2 enumerates
four, and a fifth would fail the repo's current `main` rather than
guard it. Recorded as an observation for `/spec-draft`.

**Conclusion against D-6: affirmed.** The audit confirms
safe-by-construction — read-only tokens and zero stored secrets on
every `pull_request`-reachable job, no `pull_request_target`, cache
poisoning bounded by GitHub's branch scoping, and no privileged
consumer of any PR-produced artifact. No reopening; the
isolated-runner direction stays out of scope. Risk row 5 resolves as
non-falsifying, with the caveat above recorded.

**Sources consulted.** `docs.github.com` — "Events that trigger
workflows" (`workflow_run` semantics: base-repo secrets and write
token when triggered by a fork PR's workflow; `branches`/
`branches-ignore` filter on the triggering run's branch; the cache
poisoning / write-privilege warning; `pull_request_target` base-branch
context); "Workflow syntax" `jobs.<job_id>.permissions` (the scope
enum, the `read`/`write`/`none` levels, the `read-all`/`write-all`/
`{}` shorthands, and that an omitted `permissions:` falls back to
enterprise/org/repo settings — the basis for failing closed on an
undeclared declaration); "Reuse workflows" (a called workflow's
GITHUB_TOKEN permissions are maintained or reduced, never elevated;
`secrets: inherit` semantics and non-propagation through nested
chains; local `./…` vs `owner/repo/…@ref` call syntax — the basis for
not fetching remote callees); "Dependency caching reference" (PR
branches read the base/default scope but cannot write it). GitHub
Security Lab, "Preventing pwn requests" (the artifact-handoff pattern
and why a privileged `workflow_run` must not check out PR code).
Empirical: this repo's `actions/runs` API for the `head_branch`
verification above.

## 8. Sign-off — lens review pass

**Scope:** full bundle (first activation). **Method:** parallel fan-out,
one read-only sub-agent per canonical lens (nine), each grounded against
the real repo, severity-pruning forbidden; coordinator merged, deduped,
validated per `validation-rigor`, then dispositioned every finding with
the human. ~100 raw findings converged to 20 applied spec edits, 4
human-decided forks, and a set of recorded residuals.

**Kickoff altitude check (REQ-H1.3 of autopilot-reflex, not a new lens):**
Drafting fired an altitude trigger — the pinned seed claim obs:cf6a2bd2
("that's a doctrine gap") recorded in `## Sources`. The bundle carries
the altitude record D-1, cited from the Goal, and the task decomposition
matches the claimed split (doctrine = Task 8; capability = catalog
entries in Task 11; mechanism = the checks/hooks; local value = budget
numbers + seed hashes). Triggered-and-recorded: satisfied.

### Lens-coverage table

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness, logic, edge cases | 15 | Amend-detection boundary (`--amend -m`), phantom install seam, unwired-clone CI no-op, `git -c` push bypass, workflow_run, fleet-table normalization, self-referential Task 6 target, run-body second-order, `amend!` subjects — all applied or forked. |
| Security | 10 | workflow_run privileged trigger, `secrets: inherit`/reusable-workflow/effective-permissions gaps, CI-side message screen, `git -c` push enforcement collapse, embedded-form false-negatives, provisioning hygiene — applied. |
| Error handling and failure modes | 24 | Systemic fail-open on empty/malformed input across every new guard → consolidated into new REQ-H1.3 fail-closed posture + per-guard vacuous-input fixtures. |
| Performance | 11 | `check:test-time` re-run hazard (CI timeout), aggregate contention, baseline-context, per-token hashing → report-driven wiring, batched hash, all-files baseline, CI/local split. |
| Concurrency / state | 7 | `core.hooksPath` clone-global blast radius, phantom seam, mise.toml `depends` append contention, Task 7 budget merge-order tripwire → wire-step redesign, Task 7 re-ordering, registration sweep owns the append. |
| Naming, readability, structure | 4 | `hooks/` collision, seed list vs file, target vs budget, "a check" vs "a test" → `githooks/` rename, terminology aligned. |
| Documentation | 8 | CONTRIBUTING quality-gate + hook-enforcement docs, install.sh purpose, guard-catalog category enum, budget-file location vs options-reference, fleet.md third restatement → doc tasks assigned, tether extended. |
| Tests / verification | 13 | Vacuously-green seed list, missing negative/scoping fixtures, non-mechanical Done-whens, coverage-not-proven-by-green → non-vacuity floor, negative fixtures, assertion-count metric, target-set assertion. |
| Cross-file consistency | 11 | Stale D-6 wording, missing changelog entry, three stale Scope bullets, brief graph 11→2 edge, manual-count phrasing → all reconciled this pass. |

### Dispositions

- **Applied as spec edits (20 Needs-sign-off, human-approved as a batch):**
  the REQ/design/task/test-spec changes summarized in the Changelog's
  2026-07-17 lens-pass entry and the D-2/D-3/D-5/D-6/D-7/D-8/D-10/D-12/
  D-13 amendment annotations, plus the new REQ-H1.3.
- **Human-decided forks (4):** git-hook location → new `githooks/` dir;
  budget-setting order → Task 7 waits for all fixture-adding tasks;
  cache/artifact posture → audit-only residual recorded in D-6;
  `check:test-time` hard-fail → CI hard-fail, local loud-warn.
- **Recorded residuals (declined-as-accepted, with rationale):**
  mise file-based-task parse boundary (D-7); cache/artifact standing
  check (D-6); low-entropy seed-hash guessability (D-5, pre-existing);
  per-commit hook latency (D-2); the `--amend -m` family being
  glob-only, not hook-covered (REQ-A1.2, stated honestly).
- **Undispositioned findings:** none.

### Independent panel pass (`/panel-review --nested`, gemini backend)

Ran after the fan-out lens pass, per the user's request, for a
non-Anthropic discovery angle (personal profile → gemini; five
iterations, each committed `chore(panel): iter N …`, validator +
markdownlint clean after each). Backend variance earned its keep: it
caught defects the Claude lens pass missed, including two Highs I
introduced in the lens-pass edits themselves (a git-dirtying "committed
timing report", a wire-then-check ordering that made the fail-loud path
unreachable) and, at iteration 5, a **Critical** ACE vector in the
tracked-`githooks/` design plus two secret-grep bypasses (bracket index
syntax, standalone `git config core.hooksPath`). 28 findings applied
across the five iterations; all validated locally before applying.
Convergence was a security stop-condition, not exhaustion: the ACE
tradeoff on the human-selected D-2 fork was surfaced as a decision.

**ACE disposition (human, 2026-07-17):** accept the residual — D-2's
tracked `githooks/` stands with the risk-row-9 mitigation (treat fork
checkouts as untrusted; unset `core.hooksPath` first). No D-2 reversal;
recorded, not reopened.

Class: meaning
Lens-pass: §8 lens review pass (fan-out) + independent gemini panel pass (5 iterations) — tables and dispositions above
Anchor: `46712b6b3927570f210ade7c60b6c0ee0a157b42` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

## Amendment log

### 2026-07-22 — no-verify bypass mechanics correction (Task 2 execution)

Expression-only correction of D-2's bypass-mechanics side-note,
verified against githooks(5) and git-rebase(1) for the installed git
2.55: `--no-verify` does not suppress `prepare-commit-msg`, and
`git rebase --no-verify` exists and bypasses `pre-rebase`. Recorded in
the design.md `## Changelog` (2026-07-22 entry); hook headers and
docs/CONTRIBUTING.md + docs/getting-started.md corrected in the same
commit. No accepted decision changed.

Class: expression-only
Anchor: `261f6f5cdb091b3c2622ac1159a49ea62b0be441` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### Re-anchor — anchor-scope exclusion sweep (2026-08-24)

Machine-written entry per the meta-spec's expression-only lane
(`doctrine/spec-format.md`, *Writers*), recorded by the coordinated sweep
that lands with the hash-scope change (anchor-integrity D-3, REQ-A1.4).

**Why the anchor moved:** the hash scope changed, not this bundle's
content. The per-file digests for `requirements.md`, `design.md`, and
`test-spec.md` now drop the header-block `**Status:**` line, so every
bundle carrying one recomputes to a new value. Verified by isolation:
recomputing under the amended semantics over this bundle as it stood at the
prior entry's commit (`5953cd2`) yields the same hash recorded below, so no
anchored byte has changed since that entry was written.

**Cites the changelog line:** the 2026-07-26 `## Changelog` entry in
`doctrine/spec-format.md` ("Anchor-scope exclusion"), the doctrine half of
the change this entry re-anchors against.

Class: expression-only
Anchor: `aa241eaa6838840d98284d74bc1b387c1dff23e1` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-08-26 — fleet-knob count correction (Task 9 execution)

Marked self-re-anchor for the one expression-only fix Task 9's execution
turned up: the Task 9 block and the REQ-F1.3 test-spec entry both said
"six fleet knobs", while `docs/fleet.md`'s knobs table names ten knobs
across eight rows — the same shape it had at sign-off. Both now describe
the table's own extent instead of carrying a count, and the shipped
per-knob divergence fixture derives its knob list from the table, so the
coverage claim cannot go stale again.

The count traces to the 2026-07-04 fleet-knobs observation quoted under
`requirements.md`'s *Sources*. That quote is left as written: it records
what was observed, and correcting it would falsify the record.

**Cites the changelog line:** the 2026-08-26 `## Changelog` entry in
`requirements.md`.

No accepted decision changed. REQ-F1.3 required a tether over the fleet
table's knob defaults before and after; only the restated tally moved.

Class: expression-only
Anchor: `2c9a9ce6efd97e42e62ebd5073e65cdfd70465fc` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### Re-anchor — foreign citations qualified (2026-09-03)

Marked self-re-anchor for the expression-only edit the format-grammar
validator's citation-range rule (format-grammar REQ-D1.3, D-13) surfaced on
its all-bundle rollout run (format-grammar D-9, REQ-D1.10): the fork-PR
isolation note under `## Sources` now names `bootstrap REQ-J1.5`. Each
qualified id now carries its owning spec's name within the reader's reach
(the same line, bullet, or block, the scope the rule reads); no requirement
or decision changes meaning. `Last reviewed:` moves on the edited files.

**Cites the changelog line:** the 2026-09-03 `## Changelog` entry in
`requirements.md`.

Class: expression-only
Anchor: `825a9dc98ef6aacf966ae1629f57cafacf03cbae` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-09-24 — REQ-E1.3 delivery recorded (Task 8 execution)

Marked self-re-anchor for the expression-only edit Task 8's execution
made to the bundle: the `## Changelog` entry recording the Performance-lens
amendment to `doctrine/discovery-rigor.md` as the REQ-E1.3 delivery, which
the task's Done-when requires. The doctrine text names test/CI ergonomics
(suite wall-clock, CI latency) a whole-system lens target with the
test-time budget gate as the mechanical catch, exactly what REQ-E1.3 and
D-1 already decided; no requirement or decision changes meaning.
`Last reviewed:` moves on the edited file.

**Cites the changelog line:** the 2026-09-24 `## Changelog` entry in
`requirements.md`.

Class: expression-only
Anchor: `e7e32e6836839051e95ace746a4b01e5914ea9bc` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-11-14 — test-time early-warning band (scoped delta kickoff)

Scoped kickoff of the reopened bundle's extension delta: REQ-E1.4, D-14
(superseding D-8 in part), Task 12 and the REQ-E1.4 test-spec entry. The
bundle moves Draft to Ready on all four files.

Operator decisions on the drafting defaults, each confirmed as proposed:

1. Warn fraction 80% of the per-file budget.
2. The band applies to the per-file budget only; the mean-file and
   per-shard budgets get none (D-14 records the reason).
3. `warn_percent` is a required key in the budget file; a missing or
   out-of-range value (outside 0 to 100 exclusive) is the gate's exit 2.
4. In CI the warning is both a log line and a `::warning::` annotation.

Lens review (delta-scoped, walked inline, the delta being small and narrow;
altitude and ship-gate checks not applicable): two findings. Applied: D-14's
annotation trigger now reads "when `GITHUB_ACTIONS=true`", matching Task 12
and the test-spec. Declined with rationale: `warn_percent` sits beside
`untimed_warn_percent`, whose range includes 100 while the new key's does
not; the interval is stated in REQ-E1.4 and covered by Task 12's fixtures.
Undispositioned findings: none. Validator: clean before the flip; the only
finding after it was the anchor mismatch this entry resolves.

**Cites the changelog line:** the 2026-11-13 `## Changelog` entry in
`design.md`, and the 2026-11-13 entry in `requirements.md`.

Class: meaning
Lens-pass: delta-scoped lens review above, inline, every finding dispositioned
Anchor: `0f1c004cab8e04f545de33fdc858c48973bb46c6` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-12-03 — amendment 1, stack adoption (amendment walk)

Amendment walk of the Active bundle, opened by mission control after the
core executable landed in Go with only `gofmt` and `go vet`. The delta:
REQ-I1.1 to REQ-I1.4, REQ-H1.4 superseding REQ-H1.1, D-15 to D-17 (D-17
superseding D-13 in part), Tasks 13 to 15, their test-spec entries, a
Goal paragraph, scope lines and a Sources entry. Stored status stays
Ready (Active is derived).

**Walk history.** A first draft (per-folder declarations over ten guard
classes, waivers, research refresh timers, a language-idiom lens) was
walked to a sign-off question and rejected by the operator as targeted
and piling up. The operator ordered the reshape: the fix at plan time,
a cheap manifest tripwire, tooling set up once per language, freshness
from a dependency-update bot, the rest dropped. The first draft's
answers (all four layers; waiver expiry) are void with it. The reshape
was walked under the operator's new standing rule that every proposal
states the failure it prevents, its frequency, its cost and what it
removes.

**Why the first draft piled up.** It treated the brief's four proposed
layers as requirements instead of locating where the Go decision failed,
it priced nothing (frequency and upkeep were never measured), and its
lens set only hunted gaps, so each finding added a rule.

**Operator decision (sign-off, hub picklist 2026-12-03):** "Dependabot
(Recommended)": sign off with weekly grouped Dependabot for Go modules
and GitHub Actions, the plan-time adoption cost, the manifest tripwire
and fixtures out of detection, with the cuts as listed.

**Agent decisions (decided X, because Y):**

1. This spec owns the plan-time rule, domain prompt and validator rule
   (not format-grammar), because the `Adopts:` line is the contract both
   the validator and the tripwire read.
2. The tripwire is planwright's own check, not a guard-catalog entry,
   because the one incident is planwright's and adopters get the
   plan-time rule through the validator.
3. A baseline config line over a diff-only check, because a diff check
   needs the base commit in every CI checkout and cannot run locally.
4. A spec counts as signed off when its brief records an anchor, so a
   spec reopened to Draft keeps covering what it adopted.
5. The `Quality tooling:` link check stays, because the operator asked
   for researched tooling with sources.
6. The five labels are defined once, in the spec format; the domain
   points at them.
7. No catalog entry replaces the removed pinned-action entry, because
   nothing on record shows an adopter missing Dependabot.
8. Dependabot posture: `chore(deps)` messages (no release bump), minor
   and patch grouped, majors separate, read-only token and no secrets on
   its pull requests, `mise.toml` pins hand-bumped.

**Gap check** (decision-domains): dependency adoption (D-15, D-17),
security posture (Dependabot's token and human merge, D-17), CI and
quality gates (D-16), configuration (the baseline knob, D-16),
documentation (spec format, options reference, CONTRIBUTING, Tasks 13
and 14). No crossed domain left undecided.

**Risk rows:**

| Risk | Disposition |
| --- | --- |
| A baseline path added later bypasses the tripwire | Accepted: a one-line diff a reviewer sees (D-16) |
| A manifest-less language escapes the tripwire | Accepted: the domain prompt covers it; the one on record was tooled (D-16) |
| An author fails to mark an adoption | The tripwire fails the pull request that brings its manifest |
| Dependabot pull-request load | Weekly and grouped: about two pull requests a week to merge |
| `spec-format` growth under the instruction budget | Funded by a same-doc trim (Task 13) |

**Lens passes.** The first draft's two passes are superseded with it.
The reshaped delta took a seven-lens pass (delete-or-simplify weighted
equally with contract, ambiguity, citation, decision domains,
testability and cross-file), then a three-lens confirm pass
(simplify, ambiguity, cross-file) on the simplified delta.

| Lens | Pass | Outcome |
| --- | --- | --- |
| Delete or simplify | both | Applied: mapping file, shared helper, `--manifests` mode, catalog entries for the tripwire and for Dependabot, the sixth record item and duplicated label lists cut |
| Contract | first | Applied: REQ-I1.2 adds to the domain rather than replacing it; no format version change |
| Ambiguity | both | Applied: adopting defined, `Adopts:` and list syntax, signed-off spec, tracked files, baseline default and layers |
| Citation | first | Applied: Sources wording on core-rewrite's cross-cutting list; test-spec Superseded-by line |
| Decision domains | first | Applied: Dependabot token, release and merge posture in D-17 |
| Testability | both | Applied: grep-checkable Done-when clauses, no-regression validator sweep, unevaluable clauses deleted |
| Cross-file | both | Applied: names unified, coverage note, tasks intro, in-scope and D-1 annotations |

**Declined with rationale:** dropping the `Quality tooling:` link check
(the operator asked for sources); a diff-only tripwire (decision 3);
serialising Tasks 14 and 15 over `tests/test-builder-guards.sh` (their
edits there are disjoint). Undispositioned findings: none.

**Checks.** Altitude: D-15 records the split (doctrine, capability,
mechanism, local value). Ship-gate: no gated item; Go's own tooling is
out of scope, landing in its own unit. Enforcement: REQ-I1.2 is flagged
design-level; declined as a doctrine prompt whose mechanical halves are
REQ-I1.1 (the validator) and REQ-I1.3 (the tripwire); REQ-C1.1 and
REQ-E1.3 are pre-existing flags.

**Cites the changelog line:** the 2026-12-03 `## Changelog` entries in
`requirements.md` and `design.md`.

Class: meaning
Lens-pass: the seven-lens and three-lens confirm passes above, every finding dispositioned
Anchor: `8042dab732fdba1dc4651e87442554fdca7e208a` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-12-03 — adoption-cost list shape (delta re-walkthrough)

Delta re-walkthrough after a PR review found REQ-I1.1 (bullets "directly
under" `Adopts:`) and D-15 and Task 13 (an `**Adoption cost:**` list)
describing different blocks for the validator and the tripwire to read.
The three now say one thing: an `**Adoption cost:**` line directly after
the `**Adopts:**` line, followed by `- Label: text` bullets. No decision,
label or validator behaviour changes; only `requirements.md`,
`design.md` and `tasks.md` wording moved.

**Operator sign-off (relayed through mission control):** "Approve
(Recommended)", to "approve the wording-only fix that makes three parts
say the same thing (an 'Adoption cost:' list right under the 'Adopts:'
line)".

Class: expression-only
Anchor: `4fd4d776e5ce3253355ddfbe173bd8e02f4b499f` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`

### 2026-12-26 — amendment 2, runner speed in the test-time gate

Drafted 2026-12-24, walked 2026-12-25 and signed 2026-12-26. The operator's
answer stands under each choice below.

**Why.** Pull request 1355, merged 2026-12-24, judges the suite's average test
time with runner speed divided out and only warns about a slowdown shared by all
tests. The signed text judges the time as measured.

**Scope of the draft.** As the Changelog entry of 2026-12-24 in
`requirements.md` lists it.

**The operator's answers so far (2026-12-24).** Directions, not signatures:

- On which comes first (hub picklist): "Fix first, plan after (Recommended)".
- On when this plan states the rule for a slow file that a pull request does not
  change (hub picklist): "Now, one sentence (Recommended)", described as "Saves
  you a second signature. It is slightly ahead of what the check does today."
  REQ-E1.5 has the sentence; D-18 and the test entry agree with it.
- On whether that rule applies as soon as core-rewrite Task 15 merges: "Yes,
  when it merges (Recommended)". core-rewrite's own text now says so too
  (its REQ-H1.16, signed in its amendment 10): the rule has no switch and applies
  from the merge.

**To say before signing.** Items 5 to 8 were added by the lens pass:

1. The average per file and the limit per group (shard) are recorded as
   requirements for the first time, and the limit on the whole suite's time goes
   away: a suite that grows by adding files fails only once CI cannot add
   another shard. CI is at that point already: it runs ten Linux shards, the most
   allowed, so added files now lengthen the shards toward their 400 s limit.
2. A slowdown shared by all tests only warns.
3. The average has only a few percent of room: the last fifteen runs of main
   measured 12.35 to 13.13 s against 13.5 s.
4. A slow machine can still fail a build through the limits per file and per
   group. The slowest file usually takes 96.9 s of its 120 s, about 24% of room
   and not the 30 to 50% a budget gets when it is set. 32 of the 150 shard
   speeds in the committed table are high enough to push it over; that is a
   calculation for that one file. The limit has failed builds before:
   core-rewrite D-19 records one on a slow machine, and pull request 1351 two at
   124 s and 130 s, whose cause is not established.
5. The gate can now stop outright (exit 2) on a developer's machine too, when a
   table is missing or bad.
6. A pull request in which more than half of a shard's files are new or renamed
   stops the same way, with no documented way out.
7. Refreshing the two tables moves what the average's limit means without an
   edit to a budget.
8. Once core-rewrite Task 15 merges, a slowdown caused by a change elsewhere can
   pass its pull request and then fail main, where a file over its limit always
   fails, whoever changed it. Main's macOS and Alpine runs are not judged.

**Open choices, for the walk:**

1. Whether a slowdown shared by all tests only warns, as drafted, or fails.
   Answered 2026-12-25 (hub picklist): "Warn (Recommended)". The text stays as
   drafted.
2. Whether 13.5 s leaves the average enough room.
   Answered 2026-12-25 (hub picklist): "Keep 13.5 (Recommended)".
3. Whether to sign with item 4 above as it is, or to change the check first.
   Answered 2026-12-25 (hub picklist): "Accept for now (Recommended)", with the
   fact that CI already runs the most shards allowed in the question.
4. The figures (13.5 s and 1.15) stay in the budget file. The requirement names
   neither, and D-18 gives both as the values when drafted (D-1's split).
   Answered 2026-12-25 (hub picklist): "In the settings (Recommended)".
5. No task is added. The work was 1355's, and is merged; a new task would show
   as ready to start with nothing left in it. Answered by the signature
   2026-12-26, whose text named it as part of what is signed.

**Left open by both plans.** For a slow file that is run once more: which of its
two times counts in the average and in the shard's time. core-rewrite does not
ask for both times in the log; REQ-E1.5 adds that.

**Lens pass, round 1** (2026-12-25, delta-scoped, spec lens set, four read-only
reviewers; every finding checked against the source before it was applied):

| Lens | Outcome |
| --- | --- |
| Contract correctness, consistency | Applied: the headroom figures are the margin when a budget is set; the `check` status restored; REQ-E1.4's note covers a file run twice |
| Ambiguity | Applied: speed divided by main's average once, not twice; the exception starts at Task 15's merge and covers the per-file budget only; the warning gives the run's own figure |
| Citation and coverage | Applied: what REQ-E1.5 adds to core-rewrite REQ-G1.4 is named; the warning figure's exit 2 stated; the date the suite total went |
| Dead verification paths, testability | Applied: the test entry names the cases no test covers yet |
| Decision-domain gaps | Applied as told, not decided: refreshing the tables, and new or renamed files (items 6 and 7 above) |
| Cross-file consistency | Applied: D-14's outdated 77% noted. References outside the bundle listed below |
| Documentation and glossary drift | Applied: the log's "group" is a shard; "step summary" |
| Honesty of the trade-off | Applied: item 4 corrected (such failures were seen), items 5 to 8 added, the lost limit on the whole suite stated |
| Rendered-content safety, data hygiene | none: public numbers and repository paths only |

**Round 2** (2026-12-25, two reviewers, on the corrected text; the last round):
four findings, all applied. CI already runs the most shards allowed, which item
1 and D-18 now say; REQ-E1.4's note is an exception and not only a rename, which
the Changelog now says; the test entry's list of missing cases was corrected;
one outdated line in this entry went.

Declined in round 1, with the reason:

- Name the start of the slow-file rule in REQ-E1.5 only: each place is read on
  its own, and all of them say the same.
- Leave the median, the one-second cutoff and the "fewer than half" threshold
  out of REQ-E1.5: they decide when the gate stops, so they stay signed.
- Cut D-18's second rejected alternative: the format asks for the reason there.
- Rename REQ-E1.1 in the 2026-11-13 Sources entry: it is a dated record.

**Checks.** Altitude: not triggered by this delta. Ship-gate: nothing here ships
out of band except core-rewrite Task 15, a task of its own. Enforcement: the
flagged requirements are REQ-C1.1, REQ-E1.3 and REQ-I1.2, flagged before this
amendment and not changed in meaning by it; REQ-E1.5 is not flagged.

**After round 2.** core-rewrite's amendment 10 merged while this draft waited for
its signature. REQ-E1.5, its test entry, D-18, the Changelog and this entry were
corrected to agree with it (REQ-G1.19, REQ-H1.16 and D-54 there). The two rounds
were used up, so the drafting session alone checked these lines, against main.

**References outside the bundle that still name REQ-E1.1,** for a later change:
core-rewrite REQ-G1.19 and D-54, `doctrine/discovery-rigor.md`, the `check:test-time` description in `mise.toml`,
and comments in `tests/test-check-test-time.sh` and `tests/test-run-tests.sh`.

**Read against.** Main at `fa8e2fdcd` (1355). It replaced 1353, which the first
draft was read against; the check is the same, and one line of its test differs. Read again against main
at `aeba2cae3`: the check, its budgets and its tables are unchanged there, and
main's macOS suite, now in ten shards on hosted Macs, still gives it no report.

**Operator sign-off (hub picklist, relayed through mission control,
2026-12-26):** "Sign, with all nine points (Recommended)". The nine points put
the list to say before signing, the answers above and choice 5 in plain words,
and named the class as a change of meaning. The signed draft's fingerprint was
`25401c3aed25778aa651f21bb7fa568a4926cdb1`; only `Last reviewed:` on the four
files moved it since.

**Cites the changelog line:** the 2026-12-24 `## Changelog` entries in
`requirements.md` and `design.md`.

Class: meaning
Lens-pass: rounds 1 and 2 above, every finding dispositioned
Anchor: `7963f9cf6aa64f1a9e3f7ecb6f988f987bf90c32` — computed as
`scripts/spec-anchor.sh specs/guard-coverage`
