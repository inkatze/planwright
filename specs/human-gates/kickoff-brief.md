# Human gates — Kickoff brief

## 1. Header

- **Spec path:** `specs/human-gates`
- **Spec commit at walkthrough start:** `c7abfee`
- **Walkthrough date:** 2026-09-22
- **Mode:** first activation (Draft, no prior brief)
- **Validator outcome (pre-flight):** `spec-validate.sh` — 0 errors, 0 warnings
  (format-version 2 bundle)
- **Config:** `commit_on_kickoff: true`,
  `mark_spec_pr_ready_on_kickoff: true`, `kickoff_ready_ci_wait: 10m`
  (defaults; no local override present)
- **Working location:** spec branch `planwright/human-gates/spec`, checked
  out in the worktree `.claude/worktrees/no-more-flip-ready-invariant` (the
  worktree `/spec-draft` committed the bundle from; used in place of the
  `<spec>-spec` name since the branch is already checked out here)
- **Doctrine resolution:** all nine rule docs the skill names resolved under
  the plugin's core `doctrine/` (no overlay layer supplies any of them); the
  decision-domains catalog is resolved at section 7
- **Structured decision/transcript log:** no harness-provided log path in
  this session; the turn mirror is skipped rather than improvised into the
  repository
- **Independent cold read:** `/spec-walkthrough specs/human-gates` offered as
  an optional complement; not a dependency of this walkthrough

## 2. Goal & glossary

**Restatement (agent's own words, confirmed by the operator).**
planwright's reserved-control list (never auto-merge, never flip a PR ready,
never rewrite history, every framework PR a draft) was written when agents
ran without guards. The guards now exist, the repo has twice ruled the flip a
preference, and yet the skills still say never and the operator flips every
unit by hand. This spec replaces the list with a test: an act stays human
only when it is irreversible for other people, or when it is the approval
act that ends the framework's review contract. Under that test, authorizing a
merge and signing off a finding stay human at every tier and under every
policy value. The draft→ready flip, a worker merging the PR base into the
branch it owns, and reshaping commits no remote holds become policies with
shipped defaults an overlay may change. The never-push rule the review skills
carry is relabelled a composition contract between skills, not a trust rule.
Sign-off moves off the flip onto the merge, carried by a `Planwright-Sign-Off`
commit trailer instead of a subject suffix, so an agent flipping a PR ready
approves nothing. Every guard, profile, skill, and doc then restates one
doctrine list instead of carrying its own.

**Rules out.** Lifecycle hooks as an operator seam; the `pr-ready` fleet
attention record; widening `review_sequence` beyond the plugin; re-arming
verification and reconcile fan-out after a merge; the ready-guard's
predicate, parse cost, and MCP naming residual; acting on a spec that is
neither Ready nor Active, and auto-chaining `/orchestrate` into `/spec-kickoff` (both carried forward
unchanged); the release publish gate; the dotfiles restatement; and any agent
merge outside a configured policy, at any tier, under any value.

**Assumes.** The ready-guard, `converge-sync-main.sh`, the shared knob
resolver (`resolve-config-knob.sh` with its by-layer malformed policy), the
purged-identifier screen, the doctrine-index and options checks, and
`check-instructions.sh` exist and are reused as-is. GitHub auto-merge and the
repository's ruleset (squash only, zero required approving reviews, two
required status checks) are the merge substrate. The agent session's GitHub
login is the operator's own today; a distinct identity is recommended, never
required.

**Implicit terms surfaced and resolved.**

- **tier** — worker, orchestrator, tower. The attended kickoff and draft
  sessions are tower-class (attended, owning no unit branch).
- **owned branch / unit branch** — the `planwright/<spec>/task-<id>` branch
  the session was dispatched on. A spec branch is nobody's unit branch.
- **protected branch** — main plus any ref the host's ruleset protects; how
  a guard learns that set is carried into the REQ-F / REQ-G walk.
- **reserved-control spelling** — a concrete command form (CLI or MCP) that
  performs a reserved act, in the sense the tower queue's reserved-control
  check already uses.
- **approval act** — the merge under `merge_policy: human`; enabling GitHub
  auto-merge (or an approving review with it enabled, under a detected
  identity split) under `on-approval`.

Signed off: 2026-09-22

## 3. Requirements walkthrough

Walked group by group, A to H, each restated and probed with the operator;
every edit below landed in place on the Draft bundle as decided.

**REQ-A — The human-gate list.** Intent confirmed: one test, one doctrine
source, every rule labelled by kind, bootstrap rules superseded by pointer.
Decisions: bootstrap D-26, already carrying a scoped `Superseded-by:
kickoff-lifecycle D-6` line, gains a second scoped pointer to human-gates D-2
beneath it (the form D-6's own line demonstrates); Task 1 also delivers the
bootstrap REQ-J1.1 and REQ-J1.4 pointers REQ-A1.4 requires, naming both of
REQ-J1.4's replacements. The tower force-push on request was checked against
the gate test and found consistent (the human requests, the tower executes).

**REQ-B — Sign-off at the approval act.** Intent confirmed. Checked: no
unmerged remote-tracking branch carries a `[pending-sign-off]` subject, so
the one-line migration strands nothing in flight (accepted risk, recorded in
section 7). Decision: the reverted original is dropped by pairing git's own
`This reverts commit <sha>` body line to the trailered commit, as
gate-wiring's regeneration already does; D-3's "by construction" sentence
now says exactly what the trailer read excludes. `PS-<n>` allocation (next
free id over the range's trailers, reverted ids stay consumed) needed no
change.

**REQ-C — Ready-flip policy.** The operator reconfirmed D-4's declared
departure: `ready_flip_policy` ships `agent` (the value renamed `unit-owner`
at the sign-off lens pass, section 8). Decision: a parked flip is a
self-identifying Awaiting-input bullet (`pending ready-flip:` lead) that
every Awaiting-input predicate ignores and the next passing run removes,
closing the deadlock between REQ-C1.2 and REQ-C1.4. The kickoff's own spec-PR
flip stays on its separate knob and runs where no tower profile applies.

**REQ-D — Merge policy.** Decisions: a `policy-class` merge flips an admitted
draft PR ready itself through the ready-flip helper, whatever
`ready_flip_policy` says, since the class predicates include every flip
precondition and the flip approves nothing; the strategy resolves from a new
`merge_class_strategy` knob (`sole-allowed` default, then `squash`,
`merge`, `rebase`), falling to `on-approval` on ambiguity, a disallowed
method, or a failed host query. The operator asked for "the repo's default
by default"; the host exposes no repository-level default method, only the
allowed set, so `sole-allowed` is the honest name for that intent.

**REQ-E — Worker base merge.** Decision: a `resolve` conflict commit carries
the sign-off trailer, so it is listed for the approval act and the merge
class never admits it; its rejection recipe is a `halt` re-run with a hand
resolution, never a revert.

**REQ-F — History rewriting.** Decisions: REQ-F1.1 says "unit branch", so
unpushed spec-branch commits stay append-only under REQ-F1.5; the protected
set is a core floor (`main`, `master`, the `planwright/*/spec` pattern) no
layer can shrink plus a `protected_branches` knob's additions, read locally
and glob-matched. The "same turn as the request" condition on the tower
force-push is not machine-checkable; carried to section 7.

**REQ-G — Guards and profiles.** Decision: each fixture line carries the
spelling, its class, the tier, the policy value, and the expected verdict;
Task 5 ships all-deny verdicts and Task 6 rewrites the column when the
policy guard lands.

**REQ-H — Prose surfaces.** Intent confirmed, no edit. REQ-H1.1's
word-neutral bound against Task 3's added prose is a risk, not a spec gap
(the bundle's answer is citation over inline text); carried to section 7.

### Consolidated spec-edit list

All Draft in-place edits, applied with the operator during the walk:

1. Task 1: second scoped D-26 pointer; REQ-J1.1 and REQ-J1.4 pointers with
   both of J1.4's replacements named; Done-when without an enumerated count.
2. D-3, Task 2: revert pairing via git's revert body line.
3. REQ-C1.4, D-5, REQ-D1.3, test-spec REQ-C1.4: the `pending ready-flip:`
   parking lead, exempt from every Awaiting-input predicate, written in the
   unit's checkout, composed with an existing park bullet.
4. REQ-D1.4, REQ-C1.5, D-6, Task 4, Task 9, test-spec REQ-C1.5 and
   REQ-D1.4: class merge subsumes the flip, runs in the worker tier;
   `merge_class_strategy` with its value set and fall-through arms.
5. REQ-E1.2, D-7, Task 10, test-spec REQ-E1.2: `resolve` commits carry the
   trailer; `halt` re-run as the rejection recipe; Task 10 depends on Task 2.
6. REQ-F1.1, D-8, test-spec REQ-F1.1: "unit branch"; the spec-branch amend
   case named.
7. REQ-F1.5, D-9, Task 4, Task 6, test-spec REQ-F1.5: core protected floor
   plus the `protected_branches` knob, encoding and matching stated.
8. REQ-G1.1, D-9, Task 5, Task 6, test-spec REQ-G1.1: five-column fixture
   lines; Task 6 owns the verdict rewrite and cites REQ-G1.1.
9. Task 4: citations and fail-closed values cover every knob.

### Mid-walk delta-scoped lens pass

Run once over the whole walk delta (one read-only Opus sub-agent, all nine
lenses, the delta and its dependents; the two spec-format cross-file items
checked: every namespace-qualified citation in the delta resolves, and the
four REQs the delta extended without a paired test-spec edit were paired
before this section closed). Findings were verified against the bundle and
the scripts they cite before disposition (the tower queue's shipped
protected set includes `master`; the config model is flat one-level YAML;
format v2 allows one reference bullet per task).

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness, logic, edge cases | 6 | protected-set default and encoding; the class helper's flip against the tier deny; the merge predicate unexempted; a revert recipe that restores a conflict |
| Security | 1 | an overlay could shrink the protected floor |
| Error handling and failure modes | 1 | no arm for a failed host method query or a disallowed explicit strategy |
| Performance | none | the only performance-relevant delta is D-9's refusal to put a host query inside the guard's bound |
| Concurrency / state | 2 | which surface the parking bullet lives on; two writers, one bullet per task |
| Naming, readability, structure | 1 | `repo` named a host default the design denies exists |
| Documentation | 3 | the strategy value set stated only in D-6; an enumerated count in Task 1; REQ-J1.4's two rules |
| Tests / verification | 3 | REQ-C1.4 and REQ-F1.1 unpaired; the fixture verdict column unowned after Task 6 |
| Cross-file consistency | 4 | Task 10's missing edge to Task 2; Task 4's citations; the six `kickoff §3` citations resolving to this section |

Disposition: all eighteen applied, as items 1 to 9 above record (the
operator chose "apply all as proposed", including the three that carried a
choice: the helper's tier, the `halt` re-run recipe, the `sole-allowed`
name). The validator reports 0 errors, 0 warnings after the edits.

Signed off: 2026-09-22

## 4. Design walkthrough

Every decision in `design.md` was walked inside the requirements group that
cites it; the reconciled ledger:

| Decision | Outcome |
| --- | --- |
| D-1 | Confirmed. Expression-only reword: the "nine surfaces" count in its alternatives became the decided rule "every surface that restates the list already diverges from the others" (the count was stale on the day of the walk). |
| D-2 | Confirmed; the second scoped D-26 pointer is how it lands. |
| D-3 | Amended: the revert pairing via git's revert body line (section 3, REQ-B). |
| D-4 | Confirmed; the declared departure (the unit-owner flip as default) reconfirmed by the operator. Amended at the sign-off lens pass: value renamed `unit-owner`, owning-skill set and attended-session jurisdiction stated (section 8). |
| D-5 | Amended: parking lead, exemption scope, surface, and bullet composition (section 3, REQ-C). |
| D-6 | Amended: helper tier, flip subsumption, `merge_class_strategy` and its fall-through arms (section 3, REQ-D). |
| D-7 | Amended: trailered `resolve` commit with the `halt` re-run recipe (section 3, REQ-E). |
| D-8 | Amended: unit branch only; spec branch excluded (section 3, REQ-F). |
| D-9 | Amended: core protected floor plus the knob; five-column fixture lines (section 3, REQ-F and REQ-G). |
| D-10 | Confirmed. |
| D-11 | Confirmed. |
| D-12 | Confirmed. |
| D-13 | Confirmed. |
| D-14 | Confirmed. |

Superseded: none. No decision contradicts a walked requirement; the
cross-cutting concerns (security posture, decision-domains walk,
instruction budget, release note) stand as drafted, with the section 7 gap
check re-walking the catalog against the amended bundle.

Signed off: 2026-09-22

## 5. Verification approach

**Coverage mix.** Per the tags in `test-spec.md`: the bulk is `[test]`,
with `[Gherkin]` scenarios over the helpers and a stubbed host CLI,
`[design-level]` for the doctrine doc's presence and kind column, and
`[manual]` for the two live acts (the reviewer-request probe, REQ-C1.7; one
recorded operator-requested force-push, REQ-F1.2) plus, after this walk, the
on-demand skill evals behind REQ-B1.7, REQ-B1.8, and REQ-F1.3.

**Ownership.** `[test]` entries run under `mise run check`, which the
repository CI runs on every PR against the head commit. `[manual]` entries
are run and written up by the executing worker: the REQ-C1.7 probe lands in
this brief's risk register (Task 8), the REQ-F1.2 live run and the
`eval:skill` runs in the task PR bodies. `[design-level]` entries are read by
the sign-off lens pass of this kickoff and by Task 1's review.

**Dead paths.** Three `[test]` entries named a prompt-eval run of skill
prose, which `check:no-ci-evals` keeps out of CI and `check`. Decision:
retagged `[test + manual]`, a CI grep fixture over the skill bodies carrying
the mechanical half (the mechanism REQ-H1.1 already uses) and the on-demand
`eval:skill` run the behavioural half; Task 3's Done-when now names both. No
other entry names a verification that cannot run where its tag says.

Signed off: 2026-09-22

## 6. Task graph

Reconstructed from the `Dependencies:` lines in `tasks.md` (authoritative;
`scripts/spec-graph.sh specs/human-gates` renders the same graph on demand).

**Waves.** Tasks 1 and 5 are ready at once. Task 1 releases Tasks 2 and 4;
Task 2 releases Task 3; Tasks 4 and 5 together release Task 6. Task 6
releases Tasks 7, 8, and 11, and (with Task 2) Task 10. Task 7 releases
Task 9. Task 12 closes the bundle after Tasks 1, 3, 7, 9, 10, and 11.

**Critical path.** Effort-weighted from the `Estimated effort:` lines:
1 → 4 → 6 → 7 → 9 → 12, eight days of the bundle's total (the total is the
sum of the effort lines in `tasks.md`); the Task 5 branch carries half a day
of slack before Task 6, and the Task 2 → 3 branch finishes well before
Task 12 needs it.

**Deliberate non-edges.**

- Task 5 does not depend on Task 1: the fixture lists spellings, not rules.
- Task 8 does not depend on Task 7: the re-draft corrective is independent
  of the flip helper.
- Task 3 does not depend on Task 4 or Task 6: it stamps trailers (Task 2)
  and rewrites prose; no knob or guard is read.
- Task 9 does not depend on Task 8 or Task 10.
- Task 11 and Task 3 both edit `/execute-task` prose with no edge between
  them; the base sync Task 10 sanctions handles the overlap.
- Task 12 does not list Task 8: Task 8's deliverable is a guard allowlist
  and a test, not a prose surface the sweep restates.

Signed off: 2026-09-22

## 7. Risk register

**Decision-domains gap check.** The merged catalog resolved through
`scripts/resolve-catalog.sh decision-domains` (core seed; no overlay
layers present). Domains touched and decided in the bundle: api-surface
and secrets-config (the knobs, D-4, D-6, D-7, D-9, and the options rows
REQ-H1.3 requires), auth and org-design (D-9, D-14, the worker tier owning
the helpers), observability (the PR records, D-5, D-6), versioning-scheme
(the one-release `--marker title` deprecation, D-3; the release note),
llm-output-quality (no model in any guard, D-5, D-6, D-9),
human-comprehension (D-13), existing-seam-reuse (D-5, D-9),
knowledge-engineering (the three rule kinds, D-2, D-10). Touched and
accepted as drafted: concurrency between a policy change and a mid-session
guard read (last-write-wins, `design.md` cross-cutting concerns) and
deploy-migration (the `unit-owner` default reaching adopters through the
release note). Untouched: data-storage, caching, queues-async,
dependency-adoption, product-strategy, packaging-pricing, ip-posture. One
gap found and decided in this walk: the window between class-predicate
evaluation and the merge call (concurrency); D-6, REQ-D1.4, and the
REQ-D1.4 test-spec entry now carry a head re-pin before the merge call.

| # | Risk | Mitigation / early signal |
| --- | --- | --- |
| 1 | Task 3 adds prose (approval statement, SHA printout, attended apply-then-review) to skill surfaces the instruction-headroom spec measured as saturated; REQ-H1.1 demands word-neutral or better. | Citation over inline text, per D-10 and the cross-cutting instruction-budget rule; if a surface cannot absorb it, a budget amendment rather than a trimmed rule. Signal: `check-instructions.sh` red on Task 3's first commit. |
| 2 | REQ-F1.2's "same turn as the request" condition on a tower force-push is not machine-checkable. | The tower queue's standing-decision refusal and the `check-confirmation.sh` shape (Task 11) carry it; the policy guard checks only tier and target ref. Signal: a force-push with no operator request in the same turn. |
| 3 | Branches opened before the trailer change carry `[pending-sign-off]` subjects the new regeneration no longer reads. | Checked at this walk: no unmerged remote-tracking branch carries one. Signal: a checklist regenerating to `none` on a branch that listed items. |
| 4 | The reviewer-request un-draft (obs:02396e39) may not reproduce on the host today. | Task 8 records the probe's outcome either way and appends it here; the corrective stays wired as a no-op guard if the side effect is absent. |
| 5 | A commit or base move lands between class-predicate evaluation and the merge call. | Head re-pin before the merge call (D-6, REQ-D1.4, decided here). Signal: a record comment naming a SHA other than the merged one. |
| 6 | Adopters upgrading get `ready_flip_policy: agent` without opting in. | Release note naming the behaviour change (D-4, Task 12); one overlay line restores `human`. Signal: an issue reporting PRs going ready unexpectedly. |
| 7 | A glob typo in `protected_branches` protects nothing, silently. | The core floor cannot be removed by any layer; the resolver test covers an added glob (REQ-F1.5). Signal: a push admitted to a ref the operator meant to protect. |
| 8 | Under a shared GitHub identity, `on-approval` enforcement is client-side only: the merge-spelling deny is what stops an agent enabling auto-merge. | Accepted in D-14; a detected identity split adds the server-verified path. Signal: auto-merge enabled on a PR with no human in the session. |
| 9 | Reducing the profiles to the floor (Task 6) could drop a floor entry by mis-edit. | REQ-G1.3's wiring tests pin every floor entry in both profiles; the five-column fixture drives both. |
| 10 | The policy guard reads knobs on every guarded git call; a slow resolver turns into false denies at the wall-clock bound. | Bounded, fail-closed read (REQ-G1.4); the read rides the existing shared resolver with no host call. Signal: denies citing a timeout rather than a policy. |

Rows appended by execution skills (research, performance, security
findings; the Task 8 probe record) follow these and never overwrite them.

| # | Risk | Mitigation / early signal |
| --- | --- | --- |
| 11 | (Task 9 research: the gh manual pages for `gh pr merge` and `gh repo view`, read 2026-10-11.) On a base branch whose rules require a merge queue, `gh pr merge` adds the PR to the queue, or enables auto-merge while required checks are pending, instead of merging at once, so an admitted PR can land after the helper exits. The host exposes the allowed methods (`mergeCommitAllowed`, `squashMergeAllowed`, `rebaseMergeAllowed`) but no default method, which is why `sole-allowed` refuses several. | `scripts/merge-admitted.sh` passes `--match-head-commit <head>`, so the host refuses a head other than the recorded one however late the merge runs, and the record names the head and method. Signal: a PR the helper reported as not merged yet later merges at a head other than the one its record names. |
| 12 | (Task 9 write-time security pass: subprocess construction, path handling, untrusted host output.) The class evaluator and the merge helper read branch names, logins, file paths, and check results from the host and git and echo them into PR comments and records. | Identifiers are grammar-checked before they reach git (task ids, spec path, base branch, PR number, SHAs); paths are read NUL-delimited and matched with globbing off; every echoed value passes `sanitize_printable`; table cells have `\|` replaced; no value is evaluated. The policy guard denies a wrapper or an unanalyzable command naming the helper. Signal: a comment or record carrying control bytes or a broken table. |
| 13 | (Task 8 probe, 2026-10-18; obs:02396e39.) Does requesting a reviewer un-draft a draft PR? Sources: the gh 2.96.0 `gh pr edit` manual (`--add-reviewer @copilot` requests Copilot; nothing on draft state); GitHub's REST reference for requesting reviewers (no draft behaviour stated); GitHub's "Use Copilot code review across the pull request lifecycle" tutorial (request Copilot on a draft, then mark it ready as a separate step); the issue timelines of PRs #397, #408, #438, #439; a live probe on draft PR #686 through `scripts/request-reviewer.sh`, once over `gh pr edit --add-reviewer @copilot` and once over REST with `copilot-pull-request-reviewer[bot]`. Outcome: no un-draft. Both live requests exited 0 and the PR stayed draft, but the host recorded no `review_requested` event for either (the Copilot request outage this repository has seen since 2026-10-04), so the live probe covers an accepted request, not a landed one. The timelines cover landed ones: #438 and #439 each took ten landed requests while draft with no `ready_for_review` between them, and #397's `ready_for_review` came one second after a Copilot review, not at a request, which fits the session's own flip rather than a side effect. | The corrective stays wired as a no-op guard (row 4) for every request routed through `scripts/request-reviewer.sh`, which re-reads the draft state after the request and re-drafts on a ready or unreadable answer. It reads once, immediately after the request, so a delayed un-draft would slip past it. No planwright skill requests a reviewer itself today; the operator-level `/bot-review` posts its requests directly and is not covered until it routes through the helper (the observation this task recorded). Signal: a `ready_for_review` timeline event at or just after a `review_requested` one with no flip call, or a PR the helper reports re-drafted. |

Signed off: 2026-09-22

## 8. Sign-off

### Lens review pass (full bundle, first activation)

**Scope and fan-out.** Full bundle, per `kickoff-verification`: one
read-only Opus sub-agent per lens, ten in parallel, each briefed on the
decisions already recorded in this brief, followed by a merge and dedupe by
root cause. Artifact class: **spec**, per `artifact-lenses`. The spec set's
own lenses were covered as follows: contract correctness by the correctness
lens; ambiguity and interpretation forks by a dedicated lens; citation and
coverage integrity and cross-file consistency by the cross-file lens (every
namespace-qualified foreign citation and every observation UID resolved);
dead verification paths and testability by the tests lens; decision-domain
gaps by section 7; documentation and glossary drift by the documentation
lens; rendered-content safety not applicable (nothing in the bundle is
rendered into an executing context). The three code lenses the spec class
normally marks `n/a` (performance, concurrency, error handling) were run
deliberately and are declared here, because the bundle specifies helpers
and guards whose failure, ordering, and per-call cost are part of its
contract. Findings were verified against the bundle and against the
scripts, profiles, and doctrine they cite before disposition (the sync
script's exit codes; the profiles' deny lists; the ready-guard's
jurisdiction rule; the config model's flat shape; the purge guard's
word-window; the plugin-global hooks file).

The kickoff-specific **altitude check** ran inline: the pinned seed claim
in `## Sources` is an altitude trigger, D-1 exists and is cited from the
Goal, and the task decomposition matches the four altitudes it fixes
(doctrine in Task 1; capability in Task 4; mechanism in Tasks 5 to 11;
prose in Task 12). Not a finding. The **ship-gate check** found one
out-of-band fix named only in prose, the dotfiles restatement; it now
carries a gated Deferred bullet in `tasks.md`. The `--marker title` removal
is delivered as a gated deferral by Task 2 itself.

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness, logic, edge cases | 10 | The flip helper placed before its PR exists; park commits moving the pinned head; `human` contradicted by the class helper's flip; two policies with no knob; a flat fixture verdict the ready-guard cannot give; per-item revert on a shared commit; a rejected `resolve` item with no exit; short-name floor entries against full ref names; `protected_branches` failing open |
| Security | 7 | The composed parking bullet swallowing a `halt` park; the class predicate reading a branch-local copy; no mechanical hard-disqualifier path list; floor entries a profile cannot express; profiles carrying no `master` or spec-branch deny; a stale tracking ref allowing; no sanitizer pinned |
| Error handling and failure modes | 9 | An adopter-layer malformed value degrading to the permissive default; the park write with no failure arm; an act failing after its record; only one of the sync's failure exits handled; an unreadable range emitting an empty checklist; a fall-through notifying nobody; transient failure conflated with not-ready; the corrective with no failure arm |
| Performance | 3 | Multi-knob resolver reads on every Bash call; the CI rollup wait run twice on the class path; `check:test-time` absent from the test-heavy tasks |
| Concurrency / state | 5 | Park-removal commits moving the head after the predicates; the composed bullet; base moves not re-pinned; a record with no converse rule; two writers of one bullet |
| Naming, readability, structure | 7 | "merge" naming two acts; "class" carrying three meanings; REQ-D1.4 packing five rules; REQ-D1.7 out of order; decision titles outrun by amended bodies; "the helper" with five referents; `agent` and the conflict knob's suffix |
| Documentation | 7 | Doctrine docs stating the old gate unnamed by any task; README index rows unguarded; the release note with no carrier; the purge guard misused for phrasings; a profile that does not exist named; "nine divergent copies" in D-10; a stale matcher-model doc |
| Tests / verification | 11 | The purge guard unable to carry phrasings; the resolver contradiction; unevaluated or unpaired entries (REQ-F1.3, Task 10, REQ-G1.5, REQ-C1.4, REQ-F1.1); a coverage-mix sentence misstating `[manual]`; wrong task pins; `[Gherkin]` with no scenario; an assertion that cannot fail; a grep that cannot anchor; a detector with no subject |
| Cross-file consistency | 8 | An observation gloss matching neither source; "non-Ready" for "neither Ready nor Active"; `human` versus the class helper; the owned push listed as a policy; an unpaired REQ-D1.3 clause; REQ-A1.4's pointers unverified; scripts and docs citing the superseded bootstrap rules; task citations not matching test-spec pins |
| Ambiguity and interpretation forks (spec set) | 6 | The exemption's scope in a composed bullet; Task 7's Done-when against REQ-D1.4; "full ref name"; the knobless policies; "live" read where; the owning-skill set |

Raw findings across the ten lenses plus the two check items and the
self-critique pass (which added the attended-session jurisdiction gap, since
the hooks file is plugin-global): the per-lens counts above. Deduplicated
by root cause: four faults recurred under three or four lenses each (the
composed parking bullet; park and unpark commits against the pinned head;
the class helper's flip against `human` and Task 7; the Awaiting-input read
surface).

**Dispositions.** Two root causes were forks decided by the operator:
the knobless policies gained knobs (`worker_base_merge`,
`unpushed_rewrite`, both `allow` by default) rather than an always-on
shape, grounded in REQ-A1.2's own "policy with a core default"; and both
renames were taken (`agent` → `unit-owner`, `worker_merge_conflicts` →
`worker_merge_conflict_policy`). Every other root cause was applied as
proposed, as a Draft in-place edit: the segment-scoped parking exemption,
the reconcile-push-then-pin ordering with park commits excluded from the
reviewed-head comparison, the park as one idempotent commit, records as
claims of intent with a follow-up comment and park on a failed act, the
class evaluator reading the fetched base ref and re-pinning head, base OID,
and the Awaiting-input predicate before the merge call, "PR merge" against
"base merge" throughout REQ-D and REQ-E, the `act` fixture column with a
verdict per copy including outside-jurisdiction, the
`Planwright-Sign-Off-Rejected` trailer for partial and `resolve`
rejections, `refs/heads/` stripped and `*` bounded at `/`, per-knob strict
degrade targets with the repo-tracked arm hard-failing, the sync's exit
arms with no park over a wedged tree, the loud failure on an unreadable
range, jurisdiction before any knob read and the attended-session defer,
the CI result handed forward, `check:test-time` in every test-heavy
Done-when, the flip helper called after the draft PR exists, a core
hard-disqualifier path zone no layer shrinks, the purge seed scoped to
short phrases plus a grep screen for sentence-length phrasings with
historical surfaces excluded, the doctrine docs and README rows Task 1
missed named by decided rule, the `BREAKING CHANGE:` footer as the release
note's carrier, "the tower profile, which the orchestrator tier runs
under", REQ-D1.8 split out of REQ-D1.4 and REQ-D1.7 moved after REQ-D1.6,
the merge helper named `scripts/merge-admitted.sh`, D-6 and D-9 retitled,
the upstream refreshed before the containment read, REQ-G1.6 for the echo
discipline, and the citation and test-spec pairings the tests and
cross-file lenses listed. No finding was declined and none deferred. The
validator reports 0 errors, 0 warnings after the edits.

### Pre-flip verification

- **Post-lens stale-reference sweep.** Run after the minting and renames:
  no `agent` value, `worker_merge_conflicts`, `repo` strategy value,
  "non-Ready", "three times", "nine surfaces", "per-item revert", or
  "full ref name" remains in the four files outside the changelog entry and
  D-4's naming note, which name the old forms on purpose; the brief's
  sections 2, 3, 4, and 7 were reconciled to the renames and the
  carried-forward wording; the changelog entry's own knob count was
  replaced by a pointer at Task 4.
- **Lint.** `markdownlint-cli2` over the brief and the four spec files: 0
  errors.
- **Recorded claims re-derived.** The header's rule-doc list has nine
  entries and all nine resolved. Requirement bullets and test-spec entries
  match one to one (a fixed-string count of each, equal, after REQ-D1.8 and
  REQ-G1.6 were minted with their entries). Every decision heading is in
  the section 4 ledger (a fixed-string count of each, equal). The critical
  path was recomputed from the `Dependencies:` and `Estimated effort:` lines
  after Task 10 gained its edge to Task 2: unchanged, 1 → 4 → 6 → 7 → 9 →
  12, as the graph script also reports. The validator reports 0 errors and
  0 warnings, both against the merge base and with `--baseline HEAD`.
- **Enumeration cross-check.** Every enumerated count in anchored prose was
  either converted to a decided rule (D-1, D-10, the Sources gloss, the
  changelog entry, Task 1's Done-when, Task 12's doc list) or is a value
  the bundle owns ("one release"; the knob value sets).

### Sign-off record

Signed off 2026-09-22 by the operator after the approval summary; the four
spec files flipped Draft → Ready with `Last reviewed:` bumped; the
validator re-run at Ready reports 0 errors, 0 warnings (against the merge
base and with `--baseline HEAD`); the status render derives Ready with
Tasks 1 and 5 dispatchable.

Class: meaning
Lens-pass: the full-bundle lens review recorded in this section (ten-lens
fan-out over the spec artifact class, dispositions above), preceded by the
mid-walk delta lens pass recorded in section 3
Anchor: `08f36b3e4de91849b0a97449244dca5d5f3e65fd` — computed as
`scripts/spec-anchor.sh specs/human-gates`

## 9. Amendment log

### 2026-09-28 — The planwright#506 review decisions

**Scope.** A human-declared amendment on the Active bundle (Task 1 merged
as planwright#506), carrying the operator's decisions on that PR's review
(the Sources entry "planwright#506 review decisions"): Task 12 points the
records other bundles still carry for a changed rule and extends the
floor-citation check to `docs/`; release PRs are excluded from every
policy class; Task 2 defines how a legacy `[pending-sign-off]` commit gets
its checklist id. Walked as a delta against spec commit `34acb98`; the
freshness comparison at pre-flight matched the section 8 anchor, so no
unwalked drift preceded it.

**Decisions taken in the walk.**

1. Cross-bundle pointers into a bundle still Ready or Active do not land
   from the sweep; they wait as a gated Deferred bullet for that bundle's
   own amendment (D-17), so no live bundle's dispatch is blocked by a stale
   anchor.
2. A release PR is refused by the class and takes the ordinary
   fall-through to `on-approval`; enabling auto-merge counts as the release
   approval (D-15).
3. A legacy commit's id is `PS-legacy-<sha7>`, from its own hash (D-16).
4. First proposed in the walk, then reversed at the lens pass (fork 1
   below): an adopter-extendable branch allowlist plus an unshrinkable
   release-marker denylist.

**Lens review pass (delta-scoped, meaning class).** Artifact class
**spec**, per `artifact-lenses`; fan-out of six read-only Opus sub-agents
over the delta, some carrying two spec lenses, followed by a merge, dedupe
by root cause, and verification of the load-bearing claims against the
repository (`/execute-task`'s refusal of `flight`, the Awaiting-input
grammar in `spec-format`, autopilot-reflex D-5).

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency | 14 | The allowlist knob unreachable (only `/execute-task` calls the helper); a legacy revert counted as an item; REQ-B1.3 never-from-subject against the legacy read; the trailer-only sign-off predicate; the Task 2 clause only Task 9 can build; the rejected-trailer grammar; D-16's claim about D-8; the one-line migration; the Awaiting-input bullet parking Task 12; autopilot-reflex D-5 contradicted with no pointer; the decision pointer form; the surface count; per-layer degrade; citations |
| Ambiguity and interpretation forks | 17 | `sha7` against auto-abbreviation; exact versus prefix match; the suffix's placement; raw versus live sign-off predicate; knob value grammar, pattern semantics, label case; when labels are read; union versus last-layer across layers; malformed by layer; who invokes for a non-unit PR; the surface list; stored versus derived status; where the bullet goes; pointer form and target; partial supersession; what a record is |
| Citation and coverage integrity | 15 | The three new REQs not citing their D-IDs; REQ-B1.3 unamended; the dangling amendment-log pointer; the Task 2 clause; Task 9 missing D-16; decision pointer form; targets unnamed; output-hygiene REQ-C1.4 only partly changed; records missing from the known list; the surface count; degrade stated only below the REQ; the D-17 floor clause uncited; heading source tags |
| Dead verification paths and testability | 14 | The `specs/` grep unbounded; the Awaiting-input bullet illegal where it would go; the floor regex failing every correctly cited `docs/` file; no fixture input; the ran-on-nothing guard; word-neutrality unchecked; live set unreadable from the header; the changelog entry per pointed bundle missing; the Task 2 clause; the missing Task 2 to 9 edge; knob grammar; the surface count; Task 2's Done-when weaker than its entry; legacy stamping |
| Decision-domain gaps | 9 | Knob encoding (the core label holds a space); cross-layer combination; allowlist admitting spec or protected heads; the lockfile zone defeating the dependency-bot path; a branch name is not an identity (forks); a second release-marker definition beside `release-publish.sh`; who lands deferred pointers; labels not re-read before merge; the legacy id shape |
| Cross-file consistency; documentation and glossary drift | 30 | The REQ-B1.3, B1.9, D-3, D-6, and REQ-D1.3 statements the delta left stale; orphaned D-IDs; degrade layer; the "never" overclaim; the flight clause; the surface count; the "three pointer lines" count; the known list; pointer form; the Task 2 to 9 edge; Task 9's predicate list; Task 2's Done-when; the D-16 doctrine owner; README rows; the human-gates citation header; "no merge call sites exist"; `docs/getting-started.md` and the release-please template; the domain walk; In scope; `Last reviewed`; the dangling log pointer; "unit branch", "release PR", "legacy", and "class" terminology |
| Rendered-content safety and data hygiene | none | Inline: nothing is rendered into an executing context; the only new link is a public PR comment |
| Performance | n/a | Spec artifact class: no execution path |
| Concurrency / state | n/a | Spec artifact class; the one state question (labels read before the merge call) was raised under decision domains and ambiguity |
| Error handling and failure modes | n/a | Spec artifact class: no partial-failure semantics |

The kickoff-specific **altitude check** ran inline: D-1's doctrine-first
order no longer has a doctrine task to ride, since Task 1 has merged, so
the amendment's doctrine lines ride with the mechanism tasks that make them
true (the gate-wiring legacy line with Task 2, the release passages with
Task 9). Not a finding. The **ship-gate check** found no out-of-band fix
named only in prose: the live-bundle pointers carry a gated Deferred bullet
by rule, and the two out-of-scope items are recorded observations.

**Dispositions.** Deduplicated by root cause, three were forks the
operator decided:

1. **Class admission.** Task branches from the base repository only, with
   no knob to widen that set and no denylist. This reverses walk decision 4:
   nothing calls the merge helper for a PR no planwright skill owns, and the
   lockfile zone blocks most dependency bumps anyway. The dependency-bot
   path is recorded as an observation.
2. **The sign-off predicate.** A raw scan: a trailer or legacy suffix
   anywhere in the range refuses the PR, reverted or not, so Task 9 needs
   nothing from Task 2.
3. **The record set.** A survey table in Task 12's PR settles it, with the
   records known today listed as a starting set rather than the
   enumeration.

The remaining root causes were applied as one batch the operator approved:

- the same-repository head predicate;
- the legacy id pinned (first seven hex characters of the full hash, a
  prefix collision as a named error, exact match, the suffix defined by
  form rather than age, a revert never an item, the rejected-trailer
  grammar widened, REQ-B1.10 stating its precedence over REQ-B1.3 and
  REQ-B1.9 so neither body changes);
- D-16's rewrite sentence corrected, with the force-push handoff added to
  Task 11;
- the class wiring (REQ-D1.9 rewritten; the Task 2 clause moved to Task 9;
  the missing Task 2 to 9 edge recorded as the deliberate non-edge below);
- the doctrine owners (the gate-wiring line and its README row with Task
  2; Task 9's release passages named by file with no count, and grep-checked
  in its Done-when);
- the Deferred bullet in place of an Awaiting-input item, with "live"
  meaning the derived status;
- the bold, dated pointer forms per record kind, the scoped pointer, and a
  changelog entry per pointed bundle;
- the floor-citation check factored by root directory;
- the one-time anchor test on the sweep PR;
- the citations, source tags, removed counts, Task 2's Done-when, the In
  scope line, and the domain walk.

No finding was declined and none deferred; the three knobs first added to
Task 4 were withdrawn by fork 1, which restores Task 4 to its signed text.

**Brief content this amendment makes stale** (the body above is
append-only; these notes supersede it where they conflict):

- Section 2 glossary: "unit branch" stays `planwright/<spec>/task-<id>`;
  the class allowlist is named "task branch" in REQ-D1.9 and D-15, and no
  flight branch holds any unit-branch allowance. "Protected branch" (a
  stale gloss that predates this amendment) is the D-9 core floor plus
  `protected_branches`, read locally, not the host's ruleset.
- Section 3, REQ-B: the one-line migration no longer strands in-flight
  legacy commits; they render as `PS-legacy-<sha7>` (REQ-B1.10). REQ-D:
  REQ-D1.9 adds the task-branch, same-repository, and raw sign-off
  predicates. REQ-H: REQ-H1.4 was minted.
- Section 4 ledger: D-15, D-16, and D-17 are added, each confirmed as
  written; the section 8 claim that every decision heading is in the
  section 4 ledger holds only with this note.
- Section 5: `[design-level]` now also covers the release-approval
  passages Task 9 names (REQ-D1.9).
- Section 6: no `Dependencies:` or `Estimated effort:` line changed, so the
  critical path is unchanged. Deliberate non-edge: Task 9 does not depend
  on Task 2, because the class scans the legacy suffix raw (D-15).
- Section 7: risk row 3 (legacy subjects no longer read) is retired by
  REQ-B1.10. Risk row 6's `ready_flip_policy: agent` (stale before this
  amendment) reads `unit-owner`. New rows: (8) a live bundle's Deferred
  pointer bullet lingers after its bundle turns Done; the signal is `/drain`
  surfacing the gate, and the mitigation is the gated bullet itself.
  (9) The class admits nothing an adopter releases or depends on
  automatically; this is accepted, and the signal is an operator asking for
  dependency auto-merge, which the recorded observation seeds. Gap check:
  release approval under a policy class (D-15), migration of legacy markers
  (D-16), and cross-bundle record hygiene (D-17) are decided;
  dependency-adoption is touched and deliberately left to a future spec.
- Section 8 altitude check: doctrine now also ships with Tasks 2 and 9, and
  Task 12 edits other bundles' spec records.

**Pre-sign-off verification.**

- **Post-lens stale-reference sweep.** Run after REQ-D1.9 and REQ-H1.4 were
  re-scoped: no knob name, "release marker", "unit-branch allowlist", "four
  doctrine surfaces", "Awaiting-input item", or stale task list remains in
  the four files outside D-15's rejected alternative, which names the
  withdrawn design on purpose.
- **Lint.** `markdownlint-cli2` over the brief and the four spec files: 0
  errors.
- **Recorded claims re-derived.** Requirement bullets and test-spec
  entries still pair one to one (the sorted ID lists compared equal).
- **Enumeration cross-check.** The counts the lens flagged ("four"
  surfaces, "three" pointer lines) were removed. Task 12's record list is a
  dated starting set, and the survey rule is the enumeration.
- **Validator.** 0 errors, 0 warnings.

**Sign-off.** Signed off 2026-09-28 by the operator after the approval
summary; `Last reviewed:` bumped on all four spec files, with no status
flip.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (six-agent
fan-out over the spec artifact class, dispositions above)
Anchor: `286570367563ab9d72bd461f76bbb93b16b48400` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-10-01 — The `gh api` spellings of the reserved acts

**Scope.** This is a human-declared amendment on the Active bundle, from
the operator's request (the Sources entry "the operator's `gh api`
request"). The policy guard refuses a `gh api` ready flip, undo, or merge
per tier and policy, and denies, failing closed, any `gh api` request it
cannot read. Task 6, still undispatched, carries it, and the fixture lines
pinning those spellings already landed with Task 5. It was walked as a
delta against spec commit `a5d5a96`. At pre-flight the freshness comparison
matched the 2026-09-28 anchor, and the validator was clean.

**Decisions taken in the walk.**

1. "Cannot read" means opaque only, not every non-GET call. A field from a
   file or stdin, an `--input` body, or a write on a non-literal endpoint or
   query denies. A readable write outside the reserved acts passes the guard
   and reaches the permission prompt, so the review skills' thread
   resolutions still work.

**Lens review pass (delta-scoped, meaning class).** The artifact class is
**spec**. Four read-only Opus sub-agents fanned out over the delta, each
carrying two lenses. Their reports were merged and deduplicated by root
cause. The load-bearing claims were then checked against the repository:
the fixture's guard and profile columns for `gh pr merge`, the
ready-guard's defer on every `gh api` line, `gh api --help` on placeholder
substitution and the implied POST, and the fixture driver's fixed act and
copy lists.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency; ambiguity and interpretation forks | 19 | Borrowing the `gh pr` verdict yields defer for the merge (its deny is the profile's) and an unchecked flip under `unit-owner`; `@file` lines under two rules; a knob read for value-independent acts; the helper exemption's reach; the tower verdict implicit; "literal", "query", "naming", and the method parse undefined; explicit versus field-implied POST; endpoint normalization; missing merge and ref acts |
| Citation and coverage integrity; dead verification paths and testability | 15 | The dangling amendment-log pointer; the changelog understating the delta; the Sources entry's form and self-qualified name; the REQ-G1.1 pairing; no policy-guard column, act, or policy token the fixture grammar accepts; resolver-call and no-tier assertions placed in the fixture; Done-when weaker than the test-spec entry; the "all-deny" premise already false; the tower-front-door body and gate |
| Decision-domain gaps | 8 | Auto-merge and merge-queue spellings; agent approvals and review dismissals; branch protection and rulesets through the API; base-merge and protected-ref writes through the API against "every spelling"; deny wording; gh grammar drift; parser reuse |
| Security and bypass completeness | 16 | Wrappers and tokenizer-refused commands; brace, glob, ANSI-C, and fish escapes; `-F` placeholder substitution; a closed unreadable list; pflag spellings; method case; endpoint forms; aliases and extensions; non-`gh` clients; the prompt backstop asserted, not pinned |
| Cross-file consistency; documentation and glossary drift | 21 | REQ-G1.3 and D-9's guard-only lists; D-9's profile rationale against `docs/permission-matcher-model.md`; the attended-session floor overclaim; "keep working"; merge-currency-guard REQ-C1.10 uncross-referenced; the doctrine floor line; the fixture header; the tower-front-door body and gate; effort; risk rows; "unreserved" and "opaque" against the glossary |
| Performance | n/a | Spec artifact class: no execution path |
| Concurrency / state | n/a | Spec artifact class; the compound-command ordering question was raised under ambiguity |
| Error handling and failure modes | n/a | Spec artifact class; fail-closed reads are the contract under review |

The **altitude check** ran inline. D-1's doctrine-first order has no
doctrine task left to ride (Task 1 merged), so the one doctrine line this
amendment changes rides with Task 12's sweep. Not a finding. The
**ship-gate check** found no out-of-band fix named only in prose: the
tower-front-door hand-off is a dated note on its gated Deferred bullet.

**Dispositions.** After deduplication by root cause, four were forks the
operator decided:

1. **The `gh api` flip** denies in every tier under every value, with no
   knob read. Borrowing `ready_flip_policy` would let a `unit-owner` worker
   flip past the ready-guard's currency check, which never reads `gh api`.
   The policy keeps its permission through `gh pr ready`.
2. **Act scope** covers the floor-equivalents, each classified: enabling
   auto-merge, enqueueing, base merges, forced ref updates, and
   protected-ref writes. Approvals, dismissals, and branch-protection or
   ruleset changes are named residuals at the prompt.
3. **Guard only.** The profiles keep `gh api` writes at the prompt (the
   Task 5 decision), and REQ-G1.3 and D-9 name the `gh api` floor spellings
   guard-only, pinned by the policy-guard suite.
4. **Wrappers.** Raw-text evidence of `gh` followed by `api`, in a command
   the parse cannot place, denies. Non-`gh` clients and other MCP servers'
   tools are named residuals.

The remaining root causes were applied as one batch the operator
approved:

- the verdict rule stated directly, not borrowed (REQ-G1.7), and the
  fail-closed read split out as REQ-G1.8;
- readable, matching, boundaries, deny remedies, and the gh 2.96.0 grammar
  pin written into D-9, with the worker guard's flag walk reused;
- three rejected alternatives recorded in D-9;
- REQ-G1.1 and the In scope bullet extended to the `gh api` lines;
- the fixture grammar named in Task 6 (a policy-guard column, the `opaque`
  and `other` acts, the `floor-guard` token, the header comment), with the
  suite-only assertions moved out of the fixture;
- Task 6's Done-when tied to the test-spec entries, and its effort raised to
  three days;
- Task 8 citing REQ-G1.7, and Task 12 carrying the doctrine floor line;
- the test-spec REQ-G1.1 and REQ-G1.3 entries scoped to the `gh api` lines;
- the Sources entry renamed, the changelog completed, and the
  tower-front-door note reworded to leave only the MCP half for its gate.

No finding was declined and none deferred.

**Brief content this amendment makes stale** (the body above is
append-only; these notes supersede it where they conflict):

- Section 2 glossary: the fixture now carries `gh api` control lines that
  perform no reserved act (act `other`) and lines whose act is unreadable
  (act `opaque`). "Readable" and "literal" are D-9's.
- Section 3, REQ-G: Task 5 shipped prompt and defer verdicts, not all-deny,
  on the `gh api` lines, by the operator's decision recorded in the fixture
  header. REQ-G1.7 and REQ-G1.8 were minted. The fixture is no longer
  five-column: Task 6 adds the policy-guard column.
- Section 4 ledger: D-9 is amended (the `gh api` paragraph and three
  alternatives), confirmed otherwise.
- Section 5: `[test]` coverage gains the REQ-G1.7 and REQ-G1.8 entries,
  which pair with their requirements.
- Section 6: Task 6 grows from two days to three, so the critical path
  1 → 4 → 6 → 7 → 9 → 12 is nine days. No `Dependencies:` line changed.
- Section 7: risk row 8's mitigation now includes the policy guard's deny
  of `enablePullRequestAutoMerge`. Risk row 10 now also covers the guard
  parsing every `gh api` call. New rows:
  - (11) A legitimate `gh api` write in an unreadable form (`-F
    body=@file`, a PR number in a variable) is denied. The signal is a deny
    naming an unreadable request; the mitigation is that the deny message
    names the literal form.
  - (12) A gh upgrade adds a request-shaping flag the grammar does not know.
    The signal is a deny naming an unknown flag; the mitigation is that an
    unknown flag fails closed and the pinned version is re-checked.
  - (13) The named residuals (approvals, dismissals, protection and ruleset
    changes, non-`gh` clients, other MCP servers' tools) reach the
    permission prompt. This is accepted, and the signal is an operator
    answering such a prompt in a relayed worker queue.

  Gap check: auth (the flip, merge, and approval acts through the API),
  deploy-migration (protection and rulesets), API-surface (deny wording),
  dependency-adoption (the gh grammar pin), and existing-seam reuse (the
  flag walk) are decided or named as residuals.

**Pre-sign-off verification.**

- **Post-lens stale-reference sweep.** Run after REQ-G1.7 and REQ-G1.8 were
  minted and REQ-G1.1 and REQ-G1.3 re-scoped: no "all-deny", five-column,
  `gh_api_write`, "unreserved", or borrowed-verdict wording remains in the
  four files outside Task 6's naming of the token it replaces. The brief's
  earlier mentions are superseded by the notes above. The In scope bullet
  now names the `gh api` control lines.
- **Lint.** `markdownlint-cli2` over the brief, the four spec files, and
  `specs/tower-front-door/tasks.md`: 0 issues.
- **Recorded claims re-derived.** Requirement bullets and test-spec entries
  pair one to one (the sorted ID lists compared equal). The critical path
  is re-summed from Tasks 1, 4, 6, 7, 9, and 12's effort lines, and the
  other paths through Task 6 (via 10 or 11) stay shorter.
- **Enumeration cross-check.** The lens table's counts are the four
  sub-agents' report totals, with the two two-lens agents on merged rows.
  REQ-G1.7's act list is the decided rule for the policy guard, and the
  fixture lines are its verification, not a second enumeration.
- **Validator.** 0 errors, 0 warnings on human-gates and tower-front-door.

**Sign-off.** Signed off 2026-10-01 by the operator after the approval
summary. `Last reviewed:` was bumped on all four spec files, with no status
flip.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (four-agent
fan-out over the spec artifact class, dispositions above)
Anchor: `06f71f8589d0ca1a73a22a322a4fc6e5e46b25ec` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-05 — The relayed kickoff publishes its own spec branch

**Scope.** A reopened-bundle delta kickoff of the 2026-11-04
`/spec-draft --extend` extension routed from mission-control Task 31:
REQ-A1.6, REQ-C1.9 (superseding REQ-C1.5), REQ-G1.9, D-18, and Task 13.
The bundle was Draft with a complete signed brief, so this is the scoped
kickoff of the delta, walked against spec commit `f81e109`. The validator
was clean at pre-flight (0 errors, 0 warnings). Config: defaults
(`commit_on_kickoff`, `mark_spec_pr_ready_on_kickoff` true,
`kickoff_ready_ci_wait` 10m). The session ran as a relayed kickoff
(mission-control launch, kickoff scope), its questions relayed to the
operator; no harness log path was provided, so the structured turn log was
skipped, as at first activation. Sections 2 to 7 were walked as one delta.

**Goal (section 2), confirmed by the operator.** When mission control
launches a session to run a spec walkthrough, that session may publish its
own result: push only the one spec branch it was launched for, open its PR
as a draft, and mark it ready when `mark_spec_pr_ready_on_kickoff` allows.
It never force-pushes, deletes, or touches another branch, and sign-off
stays the operator's. Glossary: a **relayed kickoff session** is a
`/spec-kickoff` run mission control launched under the kickoff profile; its
**launch record** is the file, written before it starts, naming the one
spec branch it may publish.

**Lens review pass (delta-scoped, meaning class).** The artifact class is
**spec**. The delta mints requirements, so it is meaning-class; the
operator's sign-off covered it. Three read-only Opus sub-agents fanned out
over the delta, each carrying a lens group; every finding below was checked
against the files (the fixture's `protected-push` floor lines and the
floor-line rule in `tests/test-reserved-control-spellings.sh`, the worker
profile's spec-branch denies, its `_about` note that the floor names no
deletion, mission-control REQ-I1.2, I1.8, D-36, and Task 19).

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency; ambiguity and interpretation forks | 6 | REQ-G1.9 contradicting REQ-G1.1's both-profiles floor rule; its exception naming entries REQ-G1.3 does not list; REQ-C1.9 omitting the shipped mission-control flip clause; "exactly three acts" read literally; the knob-false flip unstated; D-18's "one" misreading as human gate |
| Cross-file consistency; documentation and glossary drift | 1 | The kickoff-tier cases assigned to a mission-control task whose Done-when lacks them |
| Security and bypass completeness | 5 | Dropping the spec-branch denies also dropping the profile's deletion floor; the push repository undecidable (URL, remote, `--receive-pack`); refspec positions and tags uncovered; the launch record unbound to a session and never removed; "that PR" matching a fork's same-named branch |
| Decision-domain gaps | 1 | Concurrency between relayed kickoffs touched but undecided |
| Citation and coverage integrity; dead verification paths and testability | 6 | The same Task 19 ownership gap; the knob-off flip untested; two pending Deferred pointers naming the superseded REQ-C1.5; the merge-base-anchored rewrite-row check; the doctrine Citations line keeping REQ-C1.5; the changelog incomplete |
| Performance | n/a | Spec artifact class: no execution path |
| Error handling and failure modes | n/a | Spec artifact class; the fail-closed record read is the contract under review |

After deduplication by root cause (the Task 19 gap and the knob-false case
each reported twice), one fork went to the operator: who owns the
kickoff-tier cases mission-control Task 19 omits. The operator chose to fix
mission control's list: a Deferred item here and a routed observation ask
for a mission-control amendment of Task 19's Done-when before it
dispatches. The rest were applied as the recommended fixes:

- REQ-G1.9 tightened: the admitted acts scoped to pushes and PR writes; the
  repository bound to a configured remote whose push URL is the posture's,
  with URLs, forks, `--receive-pack`, and `--exec` denied; "that PR" bound
  to the head in that repository; denies added for the knob-false flip,
  another PR's flip, tags, and any refspec position; the record bound to
  its session, written outside every path by any tool, removed at
  retirement; the profile exception restated against the worker profile's
  denies, keeping the spec-branch deletion denies.
- REQ-G1.10 minted, superseding REQ-G1.1: every profile, with the kickoff
  tier's one floor exception. Test-spec entries added and updated, the
  REQ-G1.1 heading marked superseded, and D-9 noting the third profile.
- REQ-C1.9 carrying the mission-control session's flip under
  mission-control REQ-I1.2, as the shipped doctrine row states.
- D-18's wording fixed and extended; the decision-domains walk recording
  the concurrency decision.
- Task 13: the doctrine Citations line replacing REQ-C1.5 and REQ-G1.1, the
  test's doc path made overridable, and the rewrite-row check made a
  fixed-string check instead of a merge-base comparison.
- The tower-placement and merge-currency-guard Deferred pointers repointed
  to REQ-C1.9; the changelog completed; the Sources entry naming Task 19
  and REQ-I1.2.

No finding was declined and none deferred, beyond the routed Task 19
amendment the operator chose.

The **altitude check** ran inline: no altitude trigger in the extension's
Sources, so not applicable. The **ship-gate check** found one out-of-band
fix, the mission-control Task 19 amendment, carried by a gated Deferred
item and an observation, not prose alone.

**Operator question at the sign-off.** The operator asked whether to
revisit the ergonomics of the human-gates defaults. This delta adds and
changes no default; the operator chose to sign off now and start a
separate review, routed by an observation.

**Brief content this amendment makes stale** (the body above is
append-only; these notes supersede it where they conflict):

- Section 3, REQ-A: REQ-A1.6 minted (the spec-branch push row). REQ-C:
  REQ-C1.5 superseded by REQ-C1.9. REQ-G: REQ-G1.1 superseded by
  REQ-G1.10; REQ-G1.9 minted.
- Section 4 ledger: D-18 added, confirmed; D-9 amended by one sentence
  naming the kickoff profile.
- Section 5: `[test]` entries for REQ-A1.6, REQ-C1.9, REQ-G1.9, and
  REQ-G1.10. The kickoff-tier cases of the last three are owned by
  mission-control Task 19, by the routed Deferred item; this bundle's own
  CI verifies only REQ-A1.6 and the unchanged REQ-C1.5 and REQ-G1.1 cases.
- Section 6: Task 13 (2 hours, no dependencies) runs in parallel with
  everything; mission-control Task 19 depends on this bundle's merge
  through mission-control Task 31. The critical path is unchanged.
- Section 7, new rows:
  - (14) The doctrine row lands before the guard admits the push. The
    signal is a relayed kickoff denied its push after merge; the
    mitigation is that the gap fails safe (deny), and mission-control
    Task 19 closes it.
  - (15) Mission-control Task 19 dispatches before its Done-when gains the
    REQ-G1.9 cases. The signal is the Deferred item surfacing at drain;
    the mitigation is the routed observation and the gate on Task 13.
  - (16) A launch record outlives its session and admits a later one. The
    signal is a push admitted for a session id the record does not name;
    the mitigation is REQ-G1.9's session binding and removal at
    retirement.

  Gap check: auth (the one-branch admission), concurrency (one record per
  session), and deploy-migration (the cross-bundle ordering through Task
  31) are decided.

**Pre-sign-off verification.**

- **Post-lens stale-reference sweep.** Run after REQ-G1.10 was minted and
  REQ-G1.9 re-scoped: no "kickoff-kind task", "REQ-G1.1 cross-copy", or
  "REQ-G1.3 floor entry" wording remains in the four files. The remaining
  "both profiles" phrases sit in the superseded REQ-G1.1, the shipped Task
  5 and Task 6 test-spec entries, and D-9's fixture paragraph, which now
  names the third profile.
- **Lint.** `markdownlint-cli2` over the brief and the four spec files: 0
  issues.
- **Recorded claims re-derived.** Requirement bullets and test-spec entries
  pair one to one (the sorted ID lists compared equal).
- **Enumeration cross-check.** The lens table's counts are the three
  sub-agents' report totals before deduplication. REQ-G1.9's denied-act
  list is the decided rule for the guard; the test-spec cases are its
  verification, not a second enumeration.
- **Validator.** 0 errors, 0 warnings after the flip.

**Sign-off.** Signed off 2026-11-05 by the operator after the approval
summary. `**Status:**` flipped Draft→Ready and `**Last reviewed:**` set to
2026-11-05 on all four spec files.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (three-agent
fan-out over the spec artifact class, dispositions above)
Anchor: `4433671c3dc1cd8859bbf924abd5d2a975091879` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-05 — Automatic merge classes, the drafting push, and the release session

**Scope.** A reopened-bundle delta kickoff of the 2026-11-05
`/spec-draft --extend` extension (automatic merge classes: REQ-A1.7,
REQ-A1.8, REQ-D1.10, the REQ-I group, D-19 to D-24, Tasks 14 to 18),
walked against spec commit `6b7afae`, plus three operator additions
drafted and walked in this session: a relayed drafting session's push of
its own spec branch (REQ-A1.9, REQ-G1.11, D-25, Task 19); every automatic
merge waiting for the approvals the repository requires (REQ-I1.3's
approval-gate condition, REQ-I1.18); and a relayed release session that
finishes an authorized release's publish (REQ-A1.10, REQ-G1.12, D-26, Task
20). The bundle was Draft with a complete signed brief, so this is the
scoped kickoff of the delta. The validator was clean at pre-flight (0
errors, 0 warnings). Config: defaults (`commit_on_kickoff`,
`mark_spec_pr_ready_on_kickoff` true, `kickoff_ready_ci_wait` 10m). The
session ran as a relayed kickoff (mission-control launch), its questions
relayed to the operator; no harness log path was provided, so the
structured turn log was skipped. Sections 2 to 7 were walked as one delta.

**Goal (section 2), confirmed by the operator.** Mission control may merge
a few named kinds of PR on its own, each kind off until the operator turns
it on, every merge leaving a record with a one-step undo, and one switch
stopping all of them; every other merge, sign-off, force push, and message
to a person stays the operator's. Glossary: an **automatic merge class** is
a core-defined kind of PR, admitted by mechanical predicates on its current
head; the **class test** is the bar a kind must pass to become a class; the
**kill switch** is `auto_merge_halt`; a **relayed drafting session** and a
**relayed release session** are launched sessions whose launch record names
their kind and the one branch or release PR they may act on; the **primary
checkout** is the repository's main working tree, never a linked worktree.

**Operator decisions at the walk (sections 3 to 7).**

- Approvals: a class PR held only by a required approval or similar gate
  waits and is reported to the operator once per head; nothing planwright
  runs approves, dismisses, requests a review from a person, or overrides
  (REQ-I1.18). This repository requires no approving review today.
- The drafting push: allowed as drafted, a plain push only, no PR
  (REQ-G1.11). The lens pass tightened "a ready PR" to "any open PR".
- The release session: allowed (REQ-G1.12). The operator first asked
  whether mission control was meant to merge the release PR; answered
  that the class merges it and this session is the publishing half.
- The release mix (REQ-I1.9's open question): "as long as the release is
  meaningful and not broken that's fine", made mechanical as a user-facing
  changelog entry, green checks on the base head, and no open revert of a
  carried change.
- Classes for this repository: `release`, `observation-carry`,
  `bookkeeping`, `test-only`, `docs-only`, `regeneration`; the operator
  asked what else might fit, chose to set up Renovate as a separate task
  so `dependency` can follow, and no further safe kind was found.
- Speedups (a lens-pass fork): kept manual; REQ-I1.12 now refuses a
  performance class.

**Lens review pass (delta-scoped, meaning class).** The artifact class is
**spec**. The delta mints requirements, so it is meaning-class; the
operator's sign-off covered it. Three read-only Opus sub-agents fanned out
over the delta, each carrying a lens group; each finding was checked
against the files, the scripts it builds on (`merge-admitted.sh`,
`merge-class.sh`, `ready-flip.sh`, `release-arm.sh`, `release-publish.sh`),
the observation archive's history, and this repository's ruleset.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency; ambiguity and interpretation forks | 9 | The class test excluding the release class it admits; REQ-D1.5 forbidding the class mode under `human`; the draft class PR's flip under `ready_flip_policy: human`; two release publishers and `release-arm.sh` refusing a merged PR; the release fast-forward a floor act under REQ-G1.10; the mission-control guard admission owned twice; "the base commit the release would tag"; the ledger's merge commit written before it exists; the drafting record's kind and the zone-versus-condition placement |
| Cross-file consistency; documentation and glossary drift | 3 | REQ-I1.18 uncited by any task; the changelog's Deferred count; "release profile" and "primary checkout" undefined, `origin` spelled literally |
| Security and bypass completeness | 10 | The admin role bypassing the ruleset, so the host is no backstop; the release tooling outside the zone while it runs with the signing key; the performance class bounding no paths; commit author fields spoofable; no expected author for six classes; a base retarget after evaluation; non-required checks (the untagged-window check) ignored; merge queues; the armed watcher unadmitted; cadence reviews as a model in the decision path |
| Decision-domain gaps | 3 | D-25 and D-26 undecided on auth, secrets, and concurrency; data-storage, LLM output, deploy-migration, api-surface, and queues touched; org-design (who is accountable, who is told) |
| Citation and coverage integrity; dead verification paths and testability | 10 | Missing task citations (REQ-I1.18, REQ-I1.9, REQ-D1.10, REQ-A1.8, REQ-I1.7); the once-per-head report assigned to a stateless evaluator; Deferred bullets lacking the cross-copy cases the test-spec says they name; Tasks 14 and 19 needing Task 13's overridable doc path; the release row written twice; Task 16's Done-when narrower than its test-spec; three routing observations that did not exist; early gates; unowned `[manual]` acts |
| Lower-severity, verified | 4 | Archive moves edit the fragment (Consumed-by lines); `specs/**` and agent instruction files absent from the docs exclusions; the drafting push's open-PR check; where the regeneration command runs |
| Performance | n/a | Spec artifact class: no execution path |
| Error handling and failure modes | n/a | Spec artifact class; the fail-closed conditions are the contract under review |

Counts are the sub-agents' report totals before deduplication. One fork
went to the operator (the performance class: kept manual). The rest were
applied as the recommended fixes:

- REQ-A1.7: the accepted outward effect excuses only the undo and
  no-outward-harm arms for that effect; a cadence review may only refuse.
- REQ-I1.3: every rollup check green; `MERGEABLE` and `CLEAN`; no required
  merge queue; the release tooling in the class zone; renames counted at
  both ends, symlink, submodule, and mode changes outside every list; the
  expected author for every class, read as the host's resolved login;
  every commit host-verified, and host-signed for the identity-bound
  classes; the base branch name re-read; the host's protection never a
  backstop.
- REQ-I1.4: the draft class PR flipped by the helper itself, as REQ-D1.4's
  admitted flip is. REQ-D1.11 minted, superseding REQ-D1.5. REQ-I1.5 and
  Task 17: the worker tier's admission here, the mission-control tier's in
  the follow-on.
- REQ-I1.6: a pre-merge and a completion ledger line, append-only, locked.
- REQ-I1.9: the base branch's head commit. REQ-I1.13: a move may add the
  consumption lines. REQ-I1.15: `specs/**` and agent instruction files
  excluded, the globs explicit. REQ-I1.16: the scratch checkout outside
  every worktree.
- REQ-G1.11: the record names the kind `draft`; no push onto a branch with
  any open PR. REQ-G1.12: two paths, one publisher (arm the watcher on an
  open PR, or after a merge with no watcher, fast-forward and publish), the
  remote named as REQ-G1.9 resolves it, the primary checkout defined.
  REQ-G1.13 minted, superseding REQ-G1.10 with the release tier's floor
  exception. REQ-A1.10 names both release scripts.
- D-20, D-21, D-23, D-24, D-26, and the cross-cutting decision-domain walk
  updated to match; Tasks 14, 16, 17, 18, 19, and 20 citations,
  deliverables, Done-when lines, and dependencies fixed; the Deferred
  bullets list their cross-copy cases, own the `[manual]` acts, and cite
  observations obs:416f7a6a (drafting kind), obs:5ab3b6b5 (release kind),
  obs:a845aa5b (waiting reports), and obs:f291c49d (Renovate, with its own
  gated bullet); the caller bullet's gate is Tasks 17 and 18.

No finding was declined and none deferred.

The **altitude check**: the unattended-work request pins an altitude
claim; D-19 is its record, cited from the goal, and the decomposition is
doctrine-first (Task 14 before the knob, evaluator, and helper tasks).
The **ship-gate check**: every out-of-band fix (mission control's caller,
drafting kind, and release kind; the dotfiles line; Renovate; this
repository's class enablement) carries a gated Deferred bullet.

**Brief content this amendment makes stale** (the body above is
append-only; these notes supersede it where they conflict):

- Section 3: REQ-A1.7 to REQ-A1.10, REQ-D1.10, REQ-D1.11, REQ-G1.11 to
  REQ-G1.13, and REQ-I1.1 to REQ-I1.18 minted; REQ-D1.9 superseded by
  REQ-D1.10, REQ-D1.5 by REQ-D1.11, REQ-G1.10 by REQ-G1.13.
- Section 4 ledger: D-19 to D-26 added, confirmed; D-2 scoped by D-19;
  D-15 superseded by D-20.
- Section 5: `[test]`, `[Gherkin]`, `[design-level]`, and `[manual]`
  entries for every new REQ; the guard cases of REQ-G1.11 to REQ-G1.13 are
  mission-control's to test, by the routed bullets; the two live release
  acts are the operator's.
- Section 6: Task 13 → 14 → 15 → 16 → 17 → 18 is the critical path (about
  seven days); Task 19 follows 13 and 14; Task 20 follows 14 and 19,
  serialized because Tasks 14, 19, and 20 edit the same doctrine file and
  test. The mission-control follow-ons hang off Tasks 17 to 20.
- Section 7, new rows:
  - (17) A class admits a harmful PR. The signal is a record comment on a
    merge the operator would not have made; the mitigations are the
    mechanical conditions, the record, the one-step undo, and the kill
    switch.
  - (18) A release publishes unattended and is wrong. The signal is the
    failure report or the first-release `[manual]` read; the mitigation is
    the release tool's unchanged gates, the zone holding the tooling, and
    the roll-forward undo.
  - (19) The host's admin bypass hides a missing condition. The mitigation
    is that planwright's conditions are the gate, never the ruleset.
  - (20) The follow-ons lag, so classes ship unused. The signal is the
    Deferred bullets surfacing at drain; the mitigation is that the gap
    fails safe (nothing merges).

**Pre-sign-off verification.**

- **Post-lens stale-reference sweep.** Run after REQ-D1.11 and REQ-G1.13
  were minted and REQ-G1.12 and REQ-I1.12 re-scoped: the delta's remaining
  REQ-D1.5 and REQ-G1.10 mentions are the supersede pointers, the
  test-spec headings marked superseded, and the unchanged-cases line; no
  "two acts", "merged release PR", or eight-class wording remains.
- **Lint.** `markdownlint-cli2` over the brief and the four spec files: 0
  issues.
- **Recorded claims re-derived.** Requirement bullets and test-spec
  entries pair one to one (the sorted ID lists compared equal).
- **Enumeration cross-check.** The lens table's counts are the report
  totals before deduplication; the class list is the decided rule of
  REQ-I1.1 and D-20, the enabled set the operator's decision recorded in
  the Deferred bullet.
- **Validator.** 0 errors, 0 warnings after the flip.

**Sign-off.** Signed off 2026-11-05 by the operator after the approval
summary. `**Status:**` flipped Draft→Ready on all four spec files;
`**Last reviewed:**` already read 2026-11-05.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (three-agent
fan-out over the spec artifact class, dispositions above)
Anchor: `a39ae8aa5f50caf5ba2a2b0bad7820d6ab263e35` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-20 — A launched worker's leased rewrite of its own draft branch

**Scope.** An amendment of the Active bundle (Task 14 in progress), the
fifth entry in this log, walked against spec commit `f4963b00` on branch
`planwright/human-gates/amendment-5`. Its seed is the operator's ruling on
PR #1119: the leased rewrite push that PR first carried contradicted
REQ-F1.1 to REQ-F1.3, REQ-G1.3, and D-8, so it was split out to wait on
this amendment. The push verb, its guard grammar, and its tests are kept,
unpushed, on the local branch
`planwright/flight/mc-mc-fixes-lease-push-4e7a91c3`; Task 21 starts from
them. The anchor matched and the validator was clean at pre-flight (0
errors, 0 warnings). Config: defaults. The session ran as a relayed
amendment walk (mission-control launch, scope `kickoff-human-gates-a5`),
every question relayed to the operator through the hub; no harness log
path was provided, so the structured turn log was skipped. Sections 2 to
7 were walked as one delta.

**Goal (section 2).** A worker mission control launched may rebase or
otherwise reshape commits it already pushed to its own unit branch, and
force-push the result through one guarded helper, only while that
branch's PR is a draft, only with a lease on the exact pre-rewrite tip
plus `--force-if-includes`, and only where the operator turned the
`draft_rewrite` setting on. Ready PRs stay on the tower's same-turn path;
another person's branch is never rewritten or merged. Glossary: the
**draft-branch path** is REQ-F1.8's helper push; the **lease** is the
explicit `--force-with-lease=<branch>:<sha>`; the **session record** is
the launcher-written file the guard and helper read the knob from.

**Operator decisions (sections 3 to 7), the operator's words as relayed.**

- Q1, allow the draft-branch rewrite: first asked "who would be able to
  force push rebases?" and described stalls rebasing work-machine branches;
  then "2", on the three terms, including the local rebase of pushed
  commits. The recommendation was to keep the prohibition, both times.
- Q2, rebasing a coworker's branch: "oh no, I'm not doing that to other
  people's branches. At most merging other peoples work into ours". No
  follow-up and no observation.
- Q3, rewriting a ready PR with confirmation (the operator's addition, "for
  one that's already marked as ready it should be possible with the
  operator's confirmation"): "1", the tower's same-turn path, no worker
  route. In a repository the operator does not own, the operator's own
  rules forbid even that path today; this bundle does not widen them.
- Q4, merging a coworker's branch: "1", left out; their work arrives
  through the base or a stacked PR's base.
- Q5, the default: "1", `deny`, on per repository. The operator then noted
  "planwright hasn't been great at prompting the operator to update
  settings", which Q7 answers.
- Q6, where the draft check sits: "1", at the push only; the local reshape
  makes no host call.
- Q7, how to ask: "One ask per repo + command (Recommended)".
- Q8, who runs the enable command: "Mission control, on your yes".
- Q9 (from the lens pass), which layers may enable it: "Repo-local or
  machine-wide (Recommended)". The hub marked that option recommended; the
  walk had recommended the machine-local file only.

**Lens review pass (delta-scoped, meaning class).** The artifact class is
**spec**, with the security lens added for this hard-disqualifier zone.
The delta mints and supersedes requirements, so it is meaning-class.
Three read-only Sonnet sub-agents fanned out over the delta, each carrying
a lens group; the strongest findings were checked against
`scripts/policy-guard.sh` (the worker's own-branch deletion is admitted),
`scripts/worker-session-record.sh` (the `worker_base_merge` snapshot
precedent), `config/worker-settings.json`, and the parked helper.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency; ambiguity and interpretation forks; cross-file consistency and glossary drift | 21 | The floor sentence denying an act REQ-F1.6 permits; REQ-F1.6 binding the tower; REQ-F1.7's "that path" and "no session SHALL initiate it"; the out-of-scope bullet against the tower path; D-27 overclaiming coworker safety; "the push SHALL name no remote" against the helper's own git push; the dirty-tree and other refusals missing from one file or another; the Q8 citation; D-8's unscoped pointer; three pending pointers not repointed; the session tier, the mixed range and fixup; the knob's read location; the refusal trigger; the write scope; G1.5 wiring; the narrowing clause untestable; the legacy-id re-stamp; `--force-if-includes` inert beside an explicit lease; the stale options row |
| Security and bypass completeness; decision-domain gaps | 14 | Delete-and-recreate publishing a rewrite with no lease; a worker's own script self-enabling the knob; environment overrides of the config read, the session record, and `gh`'s repository; the adopter and repo-tracked layers enabling it; a re-drafted reviewed PR and the flip race; the draft read bound to the wrong repository; other people's commits in the rewritten range; the reflog lease proving nothing about content; the launcher identity and a stacked base; the interaction with `unpushed_rewrite`; the enable command's hardening; mission control's yes being convention; no audit trail; a live knob changing a running worker |
| Citation and coverage integrity; dead verification paths; testability; stale references | 15 | Task 21 unable to pass `mise run check` without the options row; test-spec crediting Task 21 with Task 22's wording; REQ-F1.10's check missing from Task 21; the other-write half of REQ-F1.11; the doctrine row owned by no REQ; the live-session signal undefined; the same three pointers; the legacy re-stamp; REQ-A1.2's policy list; REQ-F1.1's case under `allow`; the narrowing clause; the local-only branch named in the spec; the observation id; ID order |
| Performance | n/a | Spec artifact class: no execution path |
| Error handling and failure modes | n/a | Spec artifact class; the fail-closed refusals are the contract under review |

Counts are the sub-agents' report totals before deduplication. One fork
went to the operator (Q9, the layers). The rest were applied as the
recommended fixes:

- REQ-F1.6 rewritten: worker sessions only, a mission-control launcher
  named in the record, fixup and `git pull --rebase` named, the range
  holding only the branch's own commits, the upstream the PR base or the
  branch's own remote branch, a mixed range needing both knobs, the knob
  resolved once into the session record from the layers Q9 chose and read
  only from there, the tower outside it.
- REQ-F1.7: "the tower SHALL NOT initiate it", "the tower path covers" a
  ready PR, and no worker path reaching another person's branch.
- REQ-F1.8: the helper's command line, not its inner push; the
  environment overrides cleared; a clean tree; the live-session signal
  named; a missing reflog refusing; every replaced commit by the
  repository's configured author; the push remote's repository passed to
  `gh`; no PR based on the branch; the replaced commits printed and an
  audit line; the worker's deletion of its own unit branch refused; the
  flip race named as an accepted residual.
- REQ-F1.9 fires only for want of the knob and names the next-launch
  effect. REQ-F1.10 carries the legacy-id re-stamp. REQ-F1.11 gains the
  atomic write, the audit line, the symlink, ownership, and gitignore
  refusals, the Bash-write scope beside the profiles' file-tool denies,
  and the adopter line as the operator's own edit.
- REQ-A1.11 minted for the Policy row, with a scoped pointer on REQ-A1.2.
  REQ-G1.14 names REQ-F1.6, the deletion deny, and the helper's approval.
- D-27 rewritten to match, `--force-if-includes` stated as kept for the
  pairing, not as a check; D-8's pointer scoped; D-9's widened to the
  deletion deny; the decision-domains walk extended.
- Tasks 21 and 22 rewritten (the options row moved into Task 21, Task 21
  re-estimated at two days); the test-spec entries rewritten, REQ-F1.7
  gaining a `[design-level]` line; the three further pending pointers
  repointed; the Deferred bullet citing obs:9bed2b4e and gaining a doctor
  line per enabled repository; the Sources entry naming no local branch.

Declined, with reasons:

- **Refuse once the PR has any review thread or comment.** The operator
  chose Q1's three terms over the option that added this limit.
- **Re-read the PR after the push and report a flip.** It cannot undo the
  push and adds a second host call; the race is named as a residual.
- **Bind mission control's yes mechanically (a TTY or token).** Mission
  control's admission is the routed amendment's to design; this bundle
  denies the command to every other agent tier.

The **altitude check**: no altitude trigger in the amendment's Sources, so
not applicable. The **ship-gate check**: mission control's half (dedupe,
the recorded "no", the listings, its admitted write) carries a gated
Deferred bullet and obs:9bed2b4e.

**Residual, named for the operator.** A worker auto-approves running its
repository's own scripts, and a script it wrote runs as the operator's
user out of the guard's sight; it could overwrite the session record or
force-push directly. That is true before this amendment. The planwright
fix approving only scripts git tracks unmodified, in flight at the time
of this walk, closes it.

**Brief content this amendment makes stale** (the body above is
append-only; these notes supersede it where they conflict):

- Section 3: REQ-F1.1, REQ-F1.2, REQ-F1.3, and REQ-G1.3 superseded by
  REQ-F1.6, REQ-F1.7, REQ-F1.10, and REQ-G1.14; REQ-F1.8, REQ-F1.9,
  REQ-F1.11, and REQ-A1.11 minted; REQ-A1.2's policy list scoped.
- Section 4 ledger: D-27 added, confirmed; D-8 superseded in part; D-9
  scoped.
- Section 5: `[test]` entries for every new REQ, `[design-level]` lines
  for REQ-F1.7's narrowing clause and REQ-F1.9's mission-control half, one
  `[manual]` `eval:skill` run for REQ-F1.10; mission control's admission
  is the routed amendment's to test.
- Section 6: Task 21 (two days) depends on Task 14; Task 22 (four hours)
  on Task 21. Deliberate non-edge: Task 21 does not wait for Tasks 19 and
  20, though all three edit `doctrine/human-gates.md` and its test; the
  rows are separate and a forward merge resolves the overlap, which the
  operator's need outweighs. The critical path is unchanged.
- Section 7, new rows:
  - (21) A worker rewrites someone else's work. The signal is a coworker
    reporting a diverged branch; the mitigations are the own-commits
    range, the author check, the lease, and the shared-branch refusal.
  - (22) The opt-in is enabled without the operator. The signal is a
    doctor line naming a layer the operator did not edit; the mitigations
    are the launch-time record, the ignored repo-tracked layer, the
    command denied to every other agent tier, and the residual's fix.
  - (23) A flip lands between the draft read and the push. The signal is
    a ready PR whose threads went outdated; the mitigation is the
    seconds-wide window, accepted.
  - (24) The mission-control follow-up lags. The signal is the Deferred
    bullet at drain; the gap fails safe (the item hands the operator the
    command).

  Gap check: auth, secrets-configuration, concurrency, observability,
  existing-seam reuse, human comprehension, and org-design are decided
  (D-27's walk line); mission control's records are routed.

**Pre-sign-off verification.**

- **Post-lens stale-reference sweep.** Run after REQ-A1.11 was minted and
  REQ-F1.6 to REQ-F1.11 and REQ-G1.14 re-scoped: the remaining REQ-F1.1,
  REQ-F1.2, REQ-F1.3, and REQ-G1.3 mentions are the superseded records,
  their test-spec headings, shipped task citations, and the "every case
  holds" lines; every pending supersede pointer names the superseding IDs.
- **Lint.** `markdownlint-cli2` over the brief and the four spec files: 0
  issues.
- **Recorded claims re-derived.** Requirement bullets and test-spec
  entries pair one to one (the sorted ID lists compared equal).
- **Enumeration cross-check.** The lens table's counts are the three
  sub-agents' report totals before deduplication; REQ-F1.8's refusal list
  is the decided rule for the helper, the test-spec cases its
  verification, not a second enumeration.
- **Validator.** 0 errors, 0 warnings once this anchor is recorded.

**Sign-off.** Signed off 2026-11-20 by the operator ("Sign off", relayed
by the hub from a picklist with no option preselected) after the approval
summary. No status flip (the bundle is already signed); `**Last
reviewed:**` set to 2026-11-20 on all four spec files.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (three-agent
fan-out over the spec artifact class with the security lens, dispositions
above)
Anchor: `01b8e122f0583e2a041805756018137a337249dd` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-22 — Expression-only fixes carried with Task 21

Machine-written entry per the meta-spec's expression-only lane
(`doctrine/spec-format.md`, *Writers*), recorded by the Task 21 worker.
The operator ruled on the Amendment 5 polish pass "Land as signed, carry
all 12"; the ten that belong to Task 21 land here, items 4 and 5 staying
with Task 22. None alters an accepted decision or a requirement's
meaning; each states what the signed text already implied or repairs its
wording:

- REQ-F1.6: the PR base is the session record's `pr_base`, read with no
  host call; the record is found at a path the launcher fixes from the
  worktree, never through an environment variable (the operator's
  ruling: a record an environment variable names could be a forged one,
  defeating "never from the environment").
- REQ-F1.8: the deletion refusal is scoped to the remote ref, its
  spellings listed (`:<branch>`, `--delete`, `-d`, the `gh api` REST ref
  delete, GraphQL `deleteRef`); a local `git branch -D` stays outside it.
- REQ-G1.14: an unreadable or malformed record is named among the
  helper's refusals.
- REQ-A1.11 and D-27 gain the supersession markers their bodies already
  state.
- Task 21's Done-when and the REQ-F1.6, REQ-F1.8, and REQ-G1.14 test-spec
  entries gain the matching cases: a record naming another launcher or
  none, an unreadable or malformed record, an allowing record an
  environment variable names, the deletion spellings, and a rewrite that
  re-identifies a legacy checklist item.
- A requirements line rewrapped, a doubled "and" dropped from the
  Deferred bullet, and obs:9bed2b4e's wording repaired.

**No lens pass** (expression-only): the contract is unchanged.
Validator after the edit: 0 errors, one warning (REQ-A1.11 changed by its
marker alone, which no verification path reads).

Class: expression-only
Changelog: requirements.md `## Changelog` entry dated 2026-11-22
("Expression-only fixes carried from the Amendment 5 polish pass").
Anchor: `cb3588dd953acf56258b8c518776b768d4f62a31` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-25 — A worker keeps its spec branch current with a clean base merge

Spec path `specs/human-gates`; walk started at `845c3455`; walkthrough date
2026-11-25. Mode: amendment on a signed bundle, human-declared (the
operator's hub picklist "Run it now (Recommended)"), run on branch
`planwright/human-gates/amendment-6` as a relayed walk (scope
`kickoff-human-gates-a6`), every question relayed through the hub, one plain
question per turn. Validator at walk start: 0 errors, 0 warnings. The
amendment admits the route mission-control's Amendment 21 specified (its
REQ-I1.11, D-114) and held its builds draft for: a launched worker on a
spec-branch pull request merges the PR base into that one branch and pushes
only clean merges. Sections 2 to 7 were walked as one delta; no harness log
path was provided, so the structured turn log was skipped.

**Goal (section 2).** A worker launched on a sign-off, amendment or
spec-rework pull request may keep that branch current with its base, by a
merge it makes and a push the guard verifies, and nothing else: no spec
edit, force, rewrite, deletion or other branch. Glossary: the **spec
branches** are `planwright/<spec>/spec`, `planwright/<spec>/amendment-<n>`
and `planwright/<spec>/spec-rework`; the **clean merge** is a two-parent
merge of a base commit whose tree is exactly the clean merge of its
parents. Visual-flight branches are the worker's own unit branch and
already take the base merge and push (REQ-E1.1); nothing changes for them.

**Operator decisions (sections 3 to 7), the operator's words as relayed.**

- Already answered at mission-control Amendment 21 (Q4, "Hold builds until
  both sign (Recommended)"): admit only the worker's clean base merge into
  the one spec branch its launch record names, plus that branch's push;
  the builds (#1140, #1155) stay draft until both amendments sign.
- Q1, the spec-rework branch: first "what about visual flights?", answered
  that they already work and are unchanged; then "Include spec-rework
  (Recommended)".
- Q2, the knob: "The existing base-merge setting (Recommended)", that is
  `worker_base_merge`, with `deny` refusing the route too; no new knob.
- Q3, a conflicting merge: first "Follow the conflict setting"; asked what
  that does to a resolution commit the guard can never push, then "can/should
  we soften this?"; shown the path-limited push, the side review branch and
  keeping the push refused, "Keep it: fix locally, no push (Recommended)".
  The resolution stays local, the push stays refused, the unit parks.
- Q4, the doctrine rows: "Name all three spec branches (Recommended)": a
  spec-branch push row naming the three branches, limited to clean merges
  of the PR base, citing REQ-E1.4 and mission-control REQ-I1.11, with the
  merge row's base-merge-only clause and #1140 made to match.

**Numbering and checks.** Read against origin/main and every human-gates
branch: the next free IDs were REQ-E1.4, D-28 and Task 23, and the bundle
mints exactly those. Pull request #1140 changes the guard, the session
record and the docs, not `config/worker-settings.json`: the worker profile
still denies a plain push of the sign-off branch by glob, and a profile
deny cannot be narrowed by an allow, so D-9 and REQ-G1.9 are scoped to
guard-only on the one recorded branch, with the profile change in Task 23.

**Spec edits.** `requirements.md`: REQ-E1.4 (supersedes REQ-E1.1 in part,
with the `Superseded-by` line), notes on REQ-A1.6, REQ-E1.2, REQ-G1.9 and
REQ-G1.13, the in-scope and out-of-scope lists, the changelog and Sources.
`design.md`: D-28, a `Superseded-by` line on D-7, a note on D-9.
`tasks.md`: Task 23. `test-spec.md`: the REQ-E1.4 entry and notes on the
REQ-A1.6, REQ-E1.1, REQ-E1.2, REQ-G1.9 and REQ-G1.13 entries.

**Lens review (delta-scoped, fan-out on Sonnet, read-only).** Four
sub-agents covered the lens groups below; the altitude check found no
trigger (not applicable) and the ship-gate check one prose-only
out-of-band step.

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness, logic, edge cases; error handling | 2 | REQ-E1.2 versus REQ-E1.4 on `resolve`; an unpushable local resolution with no recovery |
| Security | 3 | the worker profile has no fail-closed suffix once the denies go; the deletion deny rides the same glob; the amendment and spec-rework branches were never profile-denied |
| Performance; concurrency / state | none | no performance or state surface in a spec delta |
| Naming, readability, structure | 1 | D-7 lacked its `Superseded-by` line |
| Documentation | 2 | a stale sentence in the permission-matcher doc; the missing out-of-scope bullet |
| Tests / verification | 3 | Task 23's guard cases belong to mission-control's tests; the REQ-E1.1 entry still denied the route; the REQ-E1.4 entry named no suite |
| Cross-file consistency | 3 | REQ-G1.13 and REQ-G1.14 still said the opposite; the cross-copy test cited under a superseded ID; the #1140 reconciliation named only in prose |

**Dispositions.** Every finding was applied as a spec edit: REQ-E1.2's note
and the discard-and-restart sentence of REQ-E1.4; D-28's corrected profile
scope, the fail-closed suffix and the deletion spellings carried into Task
23; Task 23's guard cases moved to mission-control's REQ-I1.11 tests with
the owner named; the REQ-E1.1, REQ-A1.6, REQ-G1.9 and REQ-G1.13 test-spec
notes; the REQ-G1.13 and REQ-G1.14 notes and citations; D-7's marker; the
out-of-scope bullet; Task 23's deliverable reworded so its doctrine text
lands on top of whichever mission-control build has merged. None declined,
none deferred.

**Pre-flip verification.** Re-derived at sign-off: the validator reports 0
errors and 0 warnings once the anchor below is recorded. No count or corpus
claim is recorded here, so there is nothing to re-derive and no enumeration
to convert.

**Sign-off.** Signed off 2026-11-25 by the operator ("Sign off
(Recommended)", relayed by the hub from a picklist) after the approval
summary. No status flip (the bundle is already signed); `**Last
reviewed:**` set to 2026-11-25 on all four spec files.

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (four-agent
fan-out over the spec artifact class, dispositions above)
Anchor: `61373053524e08090cd8d7e677779d457466f3a7` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-11-25 — Polish findings fixed before the ready flip

A polish review pass on the pushed amendment returned findings after the
sign-off above. The operator chose "Fix first, re-sign (Recommended)" over
flipping as signed. The entry above says REQ-G1.14 got a note and
citations; it had neither, and the note is added now (no citation line
changed). Its anchor was also re-recorded once, after a markdown-lint fix.

**Fixed.** REQ-E1.4 adopts mission-control REQ-I1.11's remaining terms: the
local fast-forward to the PR head stays, the further local-state refusals
apply, the core floor's `planwright/*/spec` entry is exempt for this route,
and the kickoff session's own base merge is unchanged. The local resolution
commit is discarded by hand by whoever resolves the conflict. The worker
profile keeps deletion-only denies for the sign-off branch, because the
relayed kickoff session runs under it; its new fail-closed suffix refuses
every call those hooks cover. D-28 no longer says the guard already refuses
amendment and spec-rework pushes. Task 23 starts only after pull requests
1140 and 1155 merge, corrects `docs/getting-started.md`, names the wiring
test for the fail-closed case and drops the tag-push case, which the guard
does not screen. REQ-G1.13 and REQ-G1.14 notes and their test-spec entries
are reconciled, and the conflict park behaviour is marked `[manual]`.

**Declined.** "`resolve` needs a commit the guard refuses": the guard's
commit classifier (`classify_git_commit` in `scripts/policy-guard.sh`) acts
only on amend, squash and fixup, so a plain commit is not gated; the
operator's conflict ruling stands.

**Deferred.** Whether mission-control's suite covers the other-record and
other-pull-request refusals the REQ-E1.4 test entry lists was not checked
here; its build is where that is settled.

**Sign-off.** Signed off 2026-11-25 by the operator ("Sign off
(Recommended)", relayed by the hub). No status flip. The fixes themselves
had no further lens pass.

Class: meaning
Lens-pass: the polish review recorded in this entry (one read-only
sub-agent walking each lens, dispositions above)
Anchor: `f2f3356a6f48996720c3f7dd9bab6459b26f982a` — computed as
`scripts/spec-anchor.sh specs/human-gates`

### 2026-12-30 — A session turns its own pull request back into a draft

Spec path `specs/human-gates`; walk started at `7fa64d272`; walkthrough date
2026-12-30. Mode: amendment on a signed bundle, human-declared, run on
branch `planwright/human-gates/amendment-7` as a relayed walk (scope
`kickoff-human-gates-a7`). Validator at walk start: 0 errors, 0 warnings;
the recorded anchor matched. Sections 2 to 7 were walked as one delta; no
harness log path was provided, so the structured turn log was skipped.

**The operator's direction (2026-12-30, picklists relayed by the hub).** To
"May sessions do that for their own PRs? It keeps you from seeing PRs as
ready that shouldn't be merged": "Yes, own PRs only (Recommended)",
described as "A small guard change that you merge yourself. Marking ready and
merging keep their rules." To having the one-sentence change to the signed
plan prepared: "Yes, prepare it (Recommended)", described as "You sign one
sentence and later merge the guard change." Own means opened by the session,
or by a worker its mission control launched. These words directed the
amendment; they are not its sign-off.

**Goal (section 2).** A session that finds its own pull request is not ready
after all may turn it back into a draft, through one helper that proves
whose pull request it is. Going ready, approving and merging are untouched.
Glossary: the **ownership record** is a launcher-written file that proves
which launch opened a pull request and admits nothing else.

**Settled without a question, each from the operator's words or the plan.**

- A worker may also turn back a pull request another worker of its program
  opened: the operator's definition of "own" covers it, and a worker
  relaunched onto a pull request needs it.
- Relayed kickoff, drafting and release sessions may not do it themselves:
  REQ-G1.9, REQ-G1.11 and REQ-G1.12 list their pull request writes exactly,
  and nothing else was reopened. Mission control may, for a pull request
  such a worker opened.
- A pull request with auto-merge enabled is refused, because enabling it is
  the operator's approval act (REQ-D1.2) and merging keeps its rules.
- A pull request turned back stays closed to a rewrite (REQ-F1.8): the
  operator left everything else as strict as it was.

**Spec edits.** `requirements.md`: REQ-C1.10 (supersedes REQ-C1.8), a note on
REQ-F1.8, the in-scope list, the changelog and Sources. `design.md`: D-29, a
`Superseded-by` line on D-11. `tasks.md`: Task 24. `test-spec.md`: the
REQ-C1.10 entry, REQ-C1.8's superseded mark and a case on REQ-F1.8's.

**Other places stating the rule.** `specs/core-rewrite` stays true: its floor
leaves the undo of a ready flip out and defers to this bundle's rules.
`doctrine/human-gates.md` stays true but does not list the act; Task 24 adds
the row. The guard, script, profile and contributor texts that say only the
corrective or the operator re-drafts become untrue when the helper ships, and
Task 24 corrects them. Nothing outside this bundle changes here.

**Lens review (delta-scoped, spec artifact class, read-only fan-out on
Sonnet).** Three sub-agents took the lens groups; a fourth rechecked the
reworked text once for correctness and security.

| Lens | Findings | Notes |
| --- | --- | --- |
| Contract correctness and internal consistency | 8 | a turned-back pull request became rewritable under REQ-F1.8; kept records contradicted REQ-G1.9's removal rule; a bot-login setup refused its own pull requests; the relayed sessions' exclusion unstated; auto-merge undecided; the rule's kind and owner; test entry and decision disagreed on overrides; REQ-F1.10's path |
| Ambiguity and interpretation forks | 5 | "opened" against "launched onto"; which tier "tower" is; who the caller is; programs after a move; the bounded sessions' wording |
| Security (reframed: whose pull request, by what evidence) | 9 | environment overrides, record protection, repository, reuse of a branch name, another worker's pull request, guard-side refusal, a person's pull request under a shared login, which login, the note's order and place |
| Citation and coverage integrity | 1 | same-login check rested on no requirement |
| Dead verification paths; testability | 1 | the installed-path claim |
| Decision-domain gaps | none | auth and existing-seam reuse are decided in D-29; no other domain is touched |
| Cross-file consistency | 2 | the worker profile and several re-draft statements missing from Task 24 |
| Documentation and glossary drift | none | covered by the cross-file row |
| Rendered-content safety | n/a | the prose is not rendered into an executing context |
| Performance; concurrency / state; error handling | n/a | a spec delta has no execution path |

A finding reported by two lenses is counted once, under the first.

**Dispositions.** Applied as spec edits: the ownership record and its fields,
the opened-by rule, the caller's bound record, the cleared overrides, the
login check, the refusals of auto-merge and of other accounts, the note and
the REQ-F1.8 and REQ-F1.10 consequence, the rule's kind and owner, and Task
24's missing surfaces. Declined: narrowing a worker to pull requests it
opened itself, because the operator's definition of "own" includes its
mission control's other workers; and moving a record when a session changes
program, because the operator's words turn on who launched the worker. None
deferred. The corrections made after the recheck had no further lens pass.

**Check items.** Altitude: no trigger, not applicable. Ship-gate: the guard
change is Task 24, no other out-of-band step. Enforcement: the script flags
nothing on REQ-C1.10; its flags on other requirements predate this delta.

**Risks.** (1) With one shared GitHub login, a pull request the operator
marked ready themselves can be turned back; the host's timeline shows it and
marking it ready again restores it. (2) Until Task 24 ships, the guards keep
refusing the act and the operator turns such a pull request back.

**Pre-flip verification.** The signed text is unchanged since the commit
named below; the validator reports 0 errors with the anchor recorded, and
the Markdown lint passes on the edited files.

**Sign-off.** Signed off 2026-12-30 by the operator, by picklist relayed by
the hub through mission control. Asked "Sign it?", the operator answered
"Sign it (Recommended)", described as "Commit 57ccdbc3. The branch is pushed
and its draft PR opened; you merge it." The signature covers
`57ccdbc3eb1b2559e02ea49f38f058968b1cc3bf` alone. The operator saw REQ-C1.10
word for word and was told what it replaces; that it is a little wider than
"own PRs only", because a mission control can also turn back its workers'
pull requests; the shared login; that the signature also covers the
reasoning, its test entry, a one-line note and one build task; and that three
reviewers read it and the last small fixes had no further review. Not told
separately, because the sentence itself says it: that a pull request with
auto-merge on is left alone, and that kickoff, drafting and release sessions
cannot do this themselves. No status flip (the bundle is already signed).

Class: meaning
Lens-pass: the delta-scoped lens review recorded in this entry (three-agent
fan-out and one recheck over the spec artifact class, dispositions above)
Anchor: `5ece6218b2258f0547e7db0a9eed438af2f1a756` — computed as
`scripts/spec-anchor.sh specs/human-gates`
