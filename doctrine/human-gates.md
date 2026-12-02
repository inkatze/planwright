# Human Gates

Which acts stay with the human, which are policies an adopter tunes, and which
are ownership contracts between skills. This is the one statement of that
list: every skill, profile, guard, and doc restates it by citing this doc, and
a copy that diverges from it is a defect.

Citations: human-gates REQ-A1.1, REQ-A1.2, REQ-A1.3, REQ-A1.4, REQ-A1.5,
REQ-A1.6, REQ-A1.7, REQ-A1.8, REQ-B1.1, REQ-C1.1, REQ-C1.6, REQ-C1.9, REQ-D1.1,
REQ-D1.2, REQ-D1.4, REQ-D1.5, REQ-D1.6, REQ-D1.7, REQ-D1.9, REQ-D1.10, REQ-E1.1,
REQ-E1.2, REQ-F1.1, REQ-F1.2, REQ-F1.4, REQ-F1.5, REQ-G1.7, REQ-G1.9, REQ-G1.10,
REQ-G1.13, REQ-I1.17, REQ-A1.11, REQ-F1.6, REQ-F1.7, REQ-F1.8 · human-gates D-1,
D-2, D-3, D-4, D-6, D-7, D-8, D-9, D-10, D-14, D-15, D-18, D-19, D-20, D-24,
D-27 · supersedes
bootstrap D-26 (scoped), bootstrap REQ-J1.1, bootstrap REQ-J1.4.

## The gate test

An act is a **human gate** exactly when either arm holds:

- **Irreversible for other people.** It changes shared history or ships
  something.
- **The approval act.** It ends the framework's review contract.

An act meeting neither arm is not a gate. It is a **policy** (a knob with a
core default, set through the overlay like any other knob) or a
**composition contract** (which skill in a chain owns the act, never a
statement about trust). Every rule below names its kind; a rule whose kind
cannot be named does not ship.

## The list

| Act | Kind | Arm and scope, knob and default, or owner |
| --- | --- | --- |
| Authorizing a PR merge | Human gate | Approval arm, at every tier under every `merge_policy` value; the policy sets only how the human gives it |
| Signing off a Needs-sign-off finding | Human gate | Approval arm; given by the approval act below, never by the flip |
| Signing off a spec at kickoff | Human gate | Approval arm; no skill acts on a spec that is neither Ready nor Active, and `/orchestrate` never chains into `/spec-kickoff` |
| Publishing a release | Human gate | Irreversible arm; the release tooling automates up to it, never through it |
| Force-pushing a branch outside the protected set | Human gate | Irreversible arm; only on the operator's explicit request in the same turn, never from a standing decision, executed by the tower after naming the remote commits it drops, and never on a spec's amendment (`planwright/<spec>/amendment-<n>`) or spec-rework (`planwright/<spec>/spec-rework`) branch, which is a spec branch too and which the tower does not delete either; the tower path is the one for a ready PR, and the draft-branch rewrite row below is its one exception |
| Purging a leaked secret from history | Human gate | Irreversible arm; human-run, the tower may prepare the command and a rotation checklist |
| Rewriting main, a protected branch, or a spec branch | Human gate | Irreversible arm; no tier under any value |
| Executing an authorized merge | Policy | `merge_policy`, default `human`; `on-approval` lets the host merge once the human enables auto-merge, `policy-class` admits a declared class of task-branch PRs from the base repository, merged only through `scripts/merge-admitted.sh`; a release, dependency-bot, flight-branch, or human-branch PR merges with no per-PR human act only through an automatic class below, and under every `merge_policy` value a release PR merges only through the `release` class in `auto_merge_classes`, otherwise only by a human |
| Merging a release PR | Policy | `auto_merge_classes`, default empty; class `release`: the release tool's own PR from a bot author, touching only the version file, changelog, and manifest, passing the release tool's pre-validation; its outward effect is the publish, accepted by the operator at a kickoff before the class is enabled |
| Merging a dependency-bot PR | Policy | `auto_merge_classes`, default empty; class `dependency`: a bot author on `auto_merge_dependency_authors`, only manifests and lockfiles, patch or minor updates, never a major one |
| Merging a test-only PR | Policy | `auto_merge_classes`, default empty; class `test-only`: only test paths, no test file deleted or renamed away, every required check green |
| Merging an observation-carry PR | Policy | `auto_merge_classes`, default empty; class `observation-carry`: only observation fragments added or moved, a move changing only the consumption lines the archive step appends |
| Merging a bookkeeping PR | Policy | `auto_merge_classes`, default empty; class `bookkeeping`: only Awaiting-input reference bullets removed, for tasks that derive Completed on the base |
| Merging a docs-only PR | Policy | `auto_merge_classes`, default empty; class `docs-only`: only adopter-facing documentation, never doctrine, skills, specs, or agent instruction files |
| Merging a regeneration PR | Policy | `auto_merge_classes`, default empty; class `regeneration`: the head is exactly what the base's own named command reproduces from a clean base checkout |
| Halting every automatic merge | Policy | `auto_merge_halt`, default `false`; true in any layer stops every class merge, and an unreadable value counts as true, so a stricter layer is never overridden |
| The draft→ready flip of a unit PR | Policy | `ready_flip_policy`, default `unit-owner`; `human` reserves it, except the merge helper's own flip of a PR its class admits |
| Refusing the draft→ready flip of a PR behind its base | Policy | `ready_guard_behind_base`, default `checks`: a behind PR passes when GitHub reports it mergeable and its checks passed on its head with at least one success; `refuse` refuses any behind PR; `conflict-only` passes a mergeable one whatever its checks; read from the core and adopter layers only |
| The draft→ready flip of a spec PR | Policy | `mark_spec_pr_ready_on_kickoff`, default `true` |
| Merging the PR base or the branch's own remote branch into the owned branch | Policy | `worker_base_merge`, default `allow`; conflicts by `worker_merge_conflict_policy`, default `halt` |
| Reshaping never-pushed commits on the owned unit branch | Policy | `unpushed_rewrite`, default `allow` |
| Publishing a rewrite of the owned unit branch while its PR is a draft | Policy | `draft_rewrite`, default `deny`, read only from the launch record of a worker `/mission-control` launches; the one route is `scripts/worker-branch-sync.sh push --force-with-lease=<branch>:<sha> --force-if-includes`, leased on the tip the rewrite started from, while the branch heads one same-repository draft PR no other PR is based on, replacing only the worker's own commits; a ready PR takes new commits or the force-push row's tower path, and the worker tier never deletes a unit branch, or a spec's amendment or spec-rework branch, on the remote |
| Syncing the owned unit branch's worktree to its own remote branch or a descendant commit | Composition contract | A worker `/mission-control` launches, as its brief names it, only through `scripts/worker-branch-sync.sh reset <origin/branch>` or its `ff <sha>`, in its clean worktree on a branch no other worktree or live session holds; a reset refreshes that remote branch first, one that drops local commits follows `unpushed_rewrite`, and neither verb pushes (the helper's `push` is the draft-branch rewrite row's) |
| Branches protected beyond the core floor | Policy | `protected_branches`, default empty; it adds to `main`, `master`, and `planwright/*/spec`, never removes |
| Pushing the unit branch and opening its draft PR | Composition contract | `/execute-task`, or a standalone `/self-review`; `/polish` and every `--nested` review skill never push |
| Pushing a spec branch and opening its draft PR | Composition contract | `/spec-kickoff`, run attended under no tier profile, or as the relayed kickoff session under the worker profile (scope `kickoff-<spec>`, or `kickoff-<spec>-a<n>` with an optional lowercase letter or `-<word>` suffix, for amendment `<n>` alone and only where no other spec's kickoff could share that scope), which pushes only the one spec branch its launch record names, or that spec's own amendment branch (`planwright/<spec>/amendment-<n>`), through `"$CLAUDE_PLUGIN_ROOT"/scripts/kickoff-spec-push.sh <spec>`, run as its own command or after cd only: a plain, non-forced push, never forced; no other agent session may push a spec branch, except the clean forward merge of main a worker launched on a sign-off branch's pull request pushes there (`docs/permission-matcher-model.md`); a plain push of a spec branch is not a gate, and rewriting one stays a human gate |
| Flipping under `unit-owner` | Composition contract | `/execute-task`'s convergence run, or the review skill it delegates its terminal step to; a mission-control session, for any pull request of the repository whose checkout it runs in, not only the units it launched; a standalone review run never flips |

## The floor

No agent merges outside a policy the human configured, and no value exists
under which an agent merges a PR carrying a sign-off item. The tower profile,
which the orchestrator tier runs under, keeps its flip, PR-merge, and
base-merge denies under every value: those are the tower tier's refusals.
Separately, at every tier and with no knob read, the policy guard denies the
`gh api` spelling of the flip, its undo, a PR merge, a base merge, or a forced
ref update (REQ-G1.7). Pushed history stays append-only outside
the force-push, draft-branch rewrite, and secret-purge rows of the list. A doc stating this floor
cites this section; it does not restate an unconditional never.

## The class test

A class of pull requests merges with no per-PR human act only when it passes
all four arms, the bar every future class meets:

- **Mechanical membership.** Mechanical predicates over the PR's head decide
  it, with no model in the decision path.
- **Verifiable on the current head.** Every predicate is read on the head
  immediately before the merge, and one that cannot be read counts as unmet.
- **Undone by one revert PR.** The merge changes nothing outside the
  repository.
- **No harm outside the maintainers.** A wrong admission left until the
  operator notices harms no one else: no published artifact, secret,
  enforcement surface, or sign-off item.

A class whose merge has an outward effect names the outward effect, and is
enabled only after the operator accepted it at a kickoff. That acceptance
excuses the second pair of arms for the named effect alone; every other arm
still applies. A review step a class's cadence requires may add a refusal and
never decides membership or admits a PR. The test is the bar, never a
permission for an act it does not name.

## Standing authorization

Enabling a class in `auto_merge_classes` is the human's standing
authorization of every merge inside it, so authorizing a merge stays a human
gate. These stay human gates, unchanged by any class: the merge of every PR
outside an enabled class, a spec PR and every sign-off, a push to a protected
branch, every force push, the deletion of a remote branch, and every message
to a person.

## The approval act

The human signs off every pending item on a PR by the act that lets it merge:
the merge itself under `merge_policy: human`; enabling auto-merge under
`on-approval` (or, where the agent's GitHub login differs from the PR
author's, an approving review with auto-merge enabled). A PR carrying a
sign-off item is never admitted by a declared policy class, so it always
reaches one of those two acts. The draft→ready flip approves nothing: it moves a PR in front
of reviewers and is one `gh pr ready --undo` from reversed. The checklist
mechanics live in [Gate Wiring](gate-wiring.md).

## Carried forward and superseded

bootstrap D-26 stays the origin of the reserved-control list, superseded by
this doc where the list changed; its unchanged rules are the "Signing off a
spec at kickoff" row. Its merge floor now reads as the floor section; its
rewrite rule as the force-push, draft-branch rewrite, secret-purge,
main-rewrite, and never-pushed rows; its all-drafts rule as the two flip rows.

## Rule block

Each rule above with the code that refuses its violation and the fixture
proving it, or the open gap naming the code that should; the form is
[Mechanical Enforcement](mechanical-enforcement.md)'s *Rule blocks*, and
`scripts/check-rule-blocks.sh` fails when a heading or row here has no entry.

```planwright-rules
rule: gate-kind-named
at: The gate test
checks: every row of the list names one of the three kinds
gap: *(Open gap: code home `scripts/check-rule-blocks.sh` reading each row's kind cell; held today by review of this doc.)*

exempt: The list
why: a heading over the table; each row is its own rule below

rule: merge-authorized-by-human
at: Authorizing a PR merge
checks: an agent's `gh pr merge` is denied at every tier
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard.sh

rule: merge-authorized-by-human-api
at: Authorizing a PR merge
checks: an agent's merge through `gh api` (REST or GraphQL) is denied at every tier
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-gh-api.sh

rule: sign-off-not-by-flip
at: Signing off a Needs-sign-off finding
checks: a PR whose range carries a sign-off trailer is never admitted by the policy class
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: spec-ready-or-active
at: Signing off a spec at kickoff
checks: a dispatch against a spec neither Ready nor Active is refused
gap: *(Open gap: code home the core's dispatch verb refusing the spec's status; held today by the pre-flight prose of /orchestrate and /execute-task.)*

rule: no-chain-into-kickoff
at: Signing off a spec at kickoff
checks: /orchestrate starting a /spec-kickoff session is refused
gap: *(Open gap: code home the core's launch verb refusing a kickoff launch from an orchestrator session; held today by the /orchestrate skill's prose.)*

rule: release-publish-human
at: Publishing a release
checks: an agent running the publish without the operator's approval is refused
gap: *(Open gap: code home an operator approval record the core's release verb requires; held today by the mission-control profile's permission prompt and the tower skill's prose, the tower's command guard approving the publish script.)*

rule: force-push-tower-path
at: Force-pushing a branch outside the protected set
checks: a worker's force push and its run of the tower's force-push helper are denied
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard.sh

rule: secret-purge-printed
at: Purging a leaked secret from history
checks: the purge helper prints the commands and never runs them
test: scripts/tower-force-push.sh
fixture: tests/test-tower-force-push.sh

rule: no-rewrite-protected
at: Rewriting main, a protected branch, or a spec branch
checks: a forced push is denied at every tier, a spec, amendment or spec-rework branch's included
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-spec-branch.sh

rule: merge-policy-class
at: Executing an authorized merge
checks: the merge helper merges only a PR the class admits under `merge_policy: policy-class`
test: scripts/merge-admitted.sh
fixture: tests/test-merge-admitted.sh

rule: release-pr-class
at: Merging a release PR
checks: no agent path merges a release PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: dependency-pr-class
at: Merging a dependency-bot PR
checks: no agent path merges a bot's PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: test-only-class
at: Merging a test-only PR
checks: no agent path merges a test-only PR outside a task branch (the class is not built)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: observation-carry-class
at: Merging an observation-carry PR
checks: no agent path merges an observation-carry PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: bookkeeping-class
at: Merging a bookkeeping PR
checks: no agent path merges a bookkeeping PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: docs-only-class
at: Merging a docs-only PR
checks: no agent path merges a docs-only PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: regeneration-class
at: Merging a regeneration PR
checks: no agent path merges a regeneration PR (the class is not built, and the policy class admits only task branches)
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

rule: auto-merge-halt
at: Halting every automatic merge
checks: with `auto_merge_halt` true in any layer, or unreadable, no class merge runs
gap: *(Open gap: code home the class merge path reading `auto_merge_halt` before every merge; held today by this row, no script reading the knob.)*

rule: unit-pr-flip-policy
at: The draft→ready flip of a unit PR
checks: a flip follows `ready_flip_policy` for the session's tier, the tower's always denied
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard.sh

rule: behind-base-flip
at: Refusing the draft→ready flip of a PR behind its base
checks: a flip of a PR behind its base passes only as `ready_guard_behind_base` allows
test: scripts/ready-guard.sh
fixture: tests/test-ready-guard.sh

rule: spec-pr-flip
at: The draft→ready flip of a spec PR
checks: a kickoff's spec-PR flip runs only while `mark_spec_pr_ready_on_kickoff` is true
gap: *(Open gap: code home a kickoff flip helper reading `mark_spec_pr_ready_on_kickoff`; held today by the /spec-kickoff skill's prose.)*

rule: base-merge-policy
at: Merging the PR base or the branch's own remote branch into the owned branch
checks: a worker's merge follows `worker_base_merge` and takes only the PR base or its own remote branch
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard.sh

rule: unpushed-rewrite-policy
at: Reshaping never-pushed commits on the owned unit branch
checks: a rewrite follows `unpushed_rewrite` and is denied once a remote holds a rewritten commit
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-rewrites.sh

rule: draft-rewrite-policy
at: Publishing a rewrite of the owned unit branch while its PR is a draft
checks: a worker's rewrite of its draft branch is denied unless its launch record allows `draft_rewrite`
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-draft-rewrite.sh

rule: worktree-sync-helper
at: Syncing the owned unit branch's worktree to its own remote branch or a descendant commit
checks: the sync helper refuses a reset or fast-forward outside its own unit branch and clean worktree
test: scripts/worker-branch-sync.sh
fixture: tests/test-worker-branch-sync.sh

rule: protected-set-floor
at: Branches protected beyond the core floor
checks: the protected set is the core floor plus `protected_branches`, and no layer removes a floor branch
test: scripts/protected-branch.sh
fixture: tests/test-protected-branch.sh

rule: nested-review-never-pushes
at: Pushing the unit branch and opening its draft PR
checks: a /polish or `--nested` review session's push or PR creation is refused
gap: *(Open gap: code home the core's push verb validated against the session's row; held today by the review skills' prose.)*

rule: spec-push-helper
at: Pushing a spec branch and opening its draft PR
checks: the kickoff push helper pushes only the spec branch its launch names, never forced
test: scripts/kickoff-spec-push.sh
fixture: tests/test-kickoff-spec-push.sh

rule: spec-push-others-denied
at: Pushing a spec branch and opening its draft PR
checks: a push to a spec's amendment or spec-rework branch outside the helper is denied
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-spec-branch-push.sh

rule: unit-owner-flipper
at: Flipping under `unit-owner`
checks: a standalone review run's flip is refused
gap: *(Open gap: code home the core's decision engine reading which skill the session runs; held today by the review skills' prose.)*

rule: floor-gh-api
at: The floor
checks: the `gh api` flip, undo, PR merge, base merge and forced ref update are denied at every tier with no knob read
test: scripts/policy-guard.sh
fixture: tests/test-policy-guard-gh-api.sh

rule: class-test-bar
at: The class test
checks: a new automatic class passes all four arms before it is enabled
gap: *(Open gap: code home a class-registration check over the merge-class predicates; held today by the kickoff that accepts each class.)*

rule: standing-messages
at: Standing authorization
checks: a message to a person is held whatever class is enabled
gap: *(Open gap: code home the core's decision-engine floor, its message-to-a-person kind; held today by each session's instructions.)*

rule: standing-branch-delete
at: Standing authorization
checks: the deletion of a remote branch is held whatever class is enabled
gap: *(Open gap: code home the core's decision-engine floor, its forge-deletion kind; held today by the policy guard for unit, amendment and spec-rework branches only.)*

rule: approval-act
at: The approval act
checks: a PR carrying a sign-off item is never admitted by a declared policy class
test: scripts/merge-class.sh
fixture: tests/test-merge-class.sh

exempt: Carried forward and superseded
why: history of where each rule came from; it states no rule
```
