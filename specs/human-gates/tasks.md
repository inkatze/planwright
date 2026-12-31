# Human gates — Tasks

**Status:** Ready
**Last reviewed:** 2026-12-30
**Format-version:** 2
**Execution:** derived — see the status render

Tasks in dependency order, which is presentation; the `Dependencies:` lines
carry the graph. The order follows the altitude D-1 fixes: the doctrine lands
first, the knobs and the shared spelling fixtures next, the guards on top of
them, the policy helpers on top of the guards, and the prose sweep last, once
every surface it restates exists.

## Tasks

### Task 1 — The human-gates doctrine and its pointers

- **Deliverables:** `doctrine/human-gates.md` stating the gate test, the
  list it yields, and each rule's kind with its knob and default or its
  owning skill; its row in the doctrine README index and the rows of every
  doctrine doc this task edits; a second scoped
  `Superseded-by: human-gates D-2` pointer line on bootstrap D-26 beneath its
  existing kickoff-lifecycle D-6 line, `Superseded-by` pointers on bootstrap
  REQ-J1.1 (replaced by REQ-D1.6) and REQ-J1.4 (both of its rules replaced:
  the rewrite prohibition by REQ-F1.1 and REQ-F1.2, the all-drafts rule by
  REQ-C1.1), one dated bootstrap changelog entry naming every pointer, and
  no body edit on any of them; `doctrine/gate-wiring.md` rewritten so the
  approval act is the merge or the `on-approval` act, never the flip, with
  the one-line legacy-marker mapping and the rejected-trailer rule; every
  other doctrine doc that states the flip as the review gate, an
  unconditional never, or the all-drafts rule rewritten to cite the policy
  (at drafting: `finding-categorization.md`, `autonomous-safe-decision.md`,
  `orchestration-modes.md`, `context-budget-autoheal.md`,
  `flight-rules.md`; the Done-when grep is the enumeration); the
  doctrine-index and doc-link checks green.
- **Done when:** the doc exists and every rule in it carries a kind; every
  bootstrap pointer the deliverable names resolves; a grep of `doctrine/`
  for the retired phrasings and for "review gate" finds only the mapping
  line and the human-gates doc; `mise run check` passes.
- **Dependencies:** none
- **Citations:** D-1, D-2, D-3, D-10, D-13 · REQ-A1.1, REQ-A1.2, REQ-A1.3,
  REQ-A1.4, REQ-A1.5, REQ-B1.1, REQ-B1.9, REQ-D1.6
- **Estimated effort:** 1 day

### Task 2 — Sign-off trailer mechanics

- **Deliverables:** `scripts/planwright-commit-trailers.sh` (or a sibling)
  stamping `Planwright-Sign-Off: PS-<n>` with the id written once from the
  branch's next free id, and stamping `Planwright-Sign-Off-Rejected: PS-<n>`
  on a rejection commit; checklist regeneration reading trailers through
  `git log --format='%(trailers:key=Planwright-Sign-Off,valueonly)'` over
  `base..head`, dropping a reverted original by pairing git's
  `This reverts commit <sha>` body line to it and dropping an item a later
  rejected trailer names, and failing with a named error on a range it
  cannot resolve, never emitting an empty checklist; id allocation refusing
  over an unresolvable range; `scripts/check-commit-msgs.sh --marker
  subject` retired and `--marker title` broadened to reject the legacy
  bracket or a bare trailer line; `tests/test-check-commit-msgs.sh`
  updated; a regression test proving a revert of a trailered commit yields
  one item, not two; a gated deferral for dropping `--marker title` after
  one release; legacy ids per REQ-B1.10: a subject ending with a space and
  `[pending-sign-off]` with no trailer rendered as `PS-legacy-<sha7>` (the
  first seven hex characters of `%H`), outside the `PS-<n>` sequence, a
  prefix collision failing with a named error, a revert never an item and
  dropping its original, and the rejected-trailer stamping and parsing
  accepting `PS-legacy-<sha7>`; the gate-wiring legacy line and its
  doctrine README row naming the id.
- **Done when:** the revert test fails on the subject-grep path and passes
  on the trailer path; a legacy suffixed commit renders once as
  `PS-legacy-<sha7>`, keeps that id across a base-merge that reorders the
  range, and drops on its revert (not itself an item) and on a rejected
  trailer naming it; a prefix collision yields a named error; the next
  `PS-<n>` allocation is unaffected by legacy items; a rejected-trailer
  fixture drops exactly the named item; a base-merge that reorders the
  range leaves every checklist id
  unchanged; an unfetched base yields a named error and no checklist; the
  lint suite is green.
- **Dependencies:** 1
- **Citations:** D-3, D-12, D-16 · REQ-B1.1, REQ-B1.2, REQ-B1.3, REQ-B1.4,
  REQ-B1.6, REQ-B1.10
- **Estimated effort:** 1 day

### Task 3 — Sign-off prose in the gate-wired skills

- **Deliverables:** `/polish`, `/self-review`, and `/execute-task` stamping
  the trailer instead of the subject suffix, printing trailered SHAs and the
  trailer-aware log command at handoff, generating the pending-sign-off
  section with the approval act and the revert rule stated inside it and the
  checkbox dropped or relabelled, disclosing a shared commit with per-item
  revert recipes, and stating the apply-then-review default in the attended
  path in the same words as the unattended one; `check-instructions.sh`
  word-neutral or better on each surface.
- **Done when:** a CI grep fixture finds the approval statement, the
  apply-then-review statement, and the handoff SHA instruction in each
  gate-wired skill body; one recorded on-demand `eval:skill` run shows the
  attended path applying without asking; no skill body contains the retired
  subject suffix; `mise run check` (instruction budget included) passes.
- **Dependencies:** 2
- **Citations:** D-3, D-12, D-13 · REQ-B1.5, REQ-B1.6, REQ-B1.7, REQ-B1.8
- **Estimated effort:** 1 day

### Task 4 — The policy knobs

- **Deliverables:** `ready_flip_policy`, `ready_flip_ci_wait`,
  `merge_policy`, `merge_class_max_lines`, `merge_class_exclude_paths`,
  `merge_class_strategy`, `worker_base_merge`,
  `worker_merge_conflict_policy`, `unpushed_rewrite`, and
  `protected_branches` in `config/defaults.yml` with commented defaults;
  their rows in `docs/options-reference.md`; legal-value validation through
  `scripts/resolve-config-knob.sh` with the by-layer malformed policy and a
  per-knob strict degrade target for the adopter and machine-local layers
  (`human` for the flip and merge policies, `halt` for conflicts,
  `sole-allowed` for the strategy, `deny` for the base-merge and rewrite
  allowances, a class that admits nothing for a malformed bound, and a read
  failure that denies the act for the protected set), since the shared
  resolver's core-default degrade would otherwise land on the permissive
  value; the `BREAKING CHANGE:` footer naming the `ready_flip_policy`
  default on the commit that lands the knob; tests for each value and each
  malformed arm.
- **Done when:** each knob resolves through all four layers in a test; a
  malformed repo-tracked value exits non-zero and an adopter-layer one
  degrades to that knob's strict target with a warning, never to the shipped
  default; the footer is present on the knob commit; the options check and
  `check:test-time` pass.
- **Dependencies:** 1
- **Citations:** D-4, D-6, D-7, D-8, D-9 · REQ-C1.1, REQ-D1.1, REQ-D1.3,
  REQ-D1.8, REQ-E1.1, REQ-E1.2, REQ-F1.1, REQ-F1.5, REQ-H1.3
- **Estimated effort:** half day

### Task 5 — The shared reserved-control spelling fixtures

- **Deliverables:** `tests/fixtures/reserved-control-spellings`, one
  spelling per line with its act, tier, policy value, and expected verdict
  per copy (deny, defer, or outside that copy's jurisdiction; merge
  including `git pull` and every refspec form, the flip and its undo,
  force-push, amend, squash, fixup, rebase, protected-ref pushes against
  `main`, `master`, and a spec branch, the MCP names; floor lines deny from
  every copy in jurisdiction and from both profiles); one test driving the
  file through the tower queue's reserved-control check, the ready-guard,
  the worker and tower command guards, and both deny profiles, failing on
  any copy whose verdict differs from the line's; the `git pull` gap and
  the missing `master` and spec-branch globs closed in the profiles. Until
  Task 6 lands, every policy line's expected verdict is deny, since no
  policy value resolves yet.
- **Done when:** the test fails before the profile edit on `git pull` and on
  a `master` push and passes after; every line carries every column and the
  driver rejects a line missing one; every existing guard test stays green;
  `check:test-time` passes.
- **Dependencies:** none
- **Citations:** D-9 · REQ-F1.5, REQ-G1.1
- **Estimated effort:** 1 day

### Task 6 — The policy guard and the profile floor

- **Deliverables:** `scripts/policy-guard.sh`, a deny-emitting PreToolUse
  hook that classifies the intercepted command before any knob read, defers
  with no read outside its jurisdiction (an attended session with no tier
  profile included), reads only the knob the matched act needs through the
  shared resolver within a wall-clock bound, learns the tier from the
  session's settings profile, and refuses what the resolved value forbids
  for that tier (flip, base merge off the unit branch or from a source other
  than the PR base, never-pushed rewrite with the upstream refreshed before
  the containment read, `--undo` outside the corrective helper), exempting
  the merge helper's own flip (never a `gh api` spelling), denying the
  `gh api` acts and the requests it cannot read per REQ-G1.7, REQ-G1.8, and
  D-9's readable and matching rules, reading the protected set from the core floor
  plus `protected_branches` with `refs/heads/` stripped, denying on any
  read failure, and sourcing `scripts/echo-safety.sh`; its wiring in
  `hooks/hooks.json` and both settings profiles; the profiles reduced to
  the floor (main, `master`, protected and spec-branch mutation, the direct
  PR-merge spellings, force-push, the MCP names) with policy-permittable
  spellings removed for the tiers a value can grant them to;
  `docs/permission-matcher-model.md` and `tests/test-merge-currency-matrix.sh`
  updated for the profile change; an adversarial suite in the ready-guard's
  style; the wiring tests updated; the cross-copy test of Task 5 extended to
  drive the new guard too through a new policy-guard column; the fixture's
  policy lines set from their landed verdicts to what each tier and value
  yields; its grammar extended with an `opaque` act for unreadable forms,
  an `other` act for readable requests outside the classified acts, and a
  `floor-guard` policy token (policy guard deny, profiles prompt) replacing
  `gh_api_write=prompt`, with the header comment on `gh api` naming the
  policy guard as the refusing layer; and the `gh api` lines the REQ-G1.7
  and REQ-G1.8 entries name added.
- **Done when:** each policy value produces the expected deny or defer per
  spelling in the suite; an unresolvable knob denies; a non-matching command
  produces no resolver call in the stubbed log; the never-pushed check
  refuses a commit any remote-tracking ref contains, a failed refresh, and a
  branch with no upstream; every `gh api` line the REQ-G1.7 and REQ-G1.8
  test-spec entries name gets its expected policy-guard and profile verdict
  in the cross-copy test, with the resolver-call, no-tier, and deny-message
  assertions in the policy-guard suite; the hook-contract, wiring, and
  `check:test-time` checks pass.
- **Dependencies:** 4, 5
- **Citations:** D-8, D-9 · REQ-A1.2, REQ-C1.5, REQ-C1.8, REQ-D1.5,
  REQ-E1.1, REQ-E1.3, REQ-F1.1, REQ-F1.5, REQ-G1.1, REQ-G1.2, REQ-G1.3,
  REQ-G1.4, REQ-G1.5, REQ-G1.6, REQ-G1.7, REQ-G1.8
- **Estimated effort:** 3 days

### Task 7 — The ready-flip helper and its wiring

- **Deliverables:** `scripts/ready-flip.sh` reconciling and pushing the
  unit's Awaiting-input section first, then evaluating the preconditions on
  the resulting head (ready-guard defer, positive-green rollup within
  `ready_flip_ci_wait`, the review loop's handoff record naming that head
  with park and unpark commits excluded from the comparison and a head-SHA
  line added if it lacks one, no live Awaiting-input segment other than its
  own lead, read from the unit checkout and the fetched base ref), writing
  the PR record before flipping, appending a follow-up comment and parking
  when the flip call fails after the record, parking a failed precondition
  as a segment under `## Awaiting input` in one idempotent commit that
  composes with an existing bullet, skipping cleanly with no PR or no host
  CLI, retrying a transient host failure within the wait, and accepting a
  precondition result handed in by the merge helper so the CI wait runs
  once; `/execute-task` calling it after its draft PR exists, under
  `unit-owner`; the spec-PR knob documented as the same kind; tests over
  stubbed `gh` for every predicate, the record-write failure, and the
  flip-call failure.
- **Done when:** a fixture PR with one failing predicate stays draft and
  gains the parking segment; a passing one gains the record comment and the
  flip in that order; a composed bullet with a live `halt` segment still
  blocks; under `human`, `/execute-task`'s own step never calls the helper
  (the REQ-D1.4 helper's call is exempt); `check:test-time` passes.
- **Dependencies:** 4, 6
- **Citations:** D-4, D-5 · REQ-C1.2, REQ-C1.3, REQ-C1.4, REQ-C1.5, REQ-C1.6
- **Estimated effort:** 1.5 days

### Task 8 — The reviewer-request side effect

- **Deliverables:** a recorded verification (docs plus a scratch-PR probe)
  of whether requesting a reviewer un-drafts a draft PR, appended to the
  kickoff brief's risk register; the fix the evidence selects in every
  planwright surface that requests a reviewer (verify-then-re-draft through
  a helper that is the sole sanctioned `--undo` spelling, or a transport
  without the side effect), a failed draft-state check treated as un-drafted
  and a failed corrective parking the unit; the helper allowlisted in the
  policy guard and pinned by the wiring tests; a test for the re-draft path
  and both failure arms.
- **Done when:** the risk-register entry names the sources consulted; a
  stubbed request that un-drafts is followed by a re-draft; a failing state
  check runs the corrective and a failing corrective parks; no other undo
  spelling is admitted by the guard suite; the wiring tests cover the
  helper.
- **Dependencies:** 6
- **Citations:** D-11 · REQ-C1.7, REQ-C1.8, REQ-G1.5, REQ-G1.7
- **Estimated effort:** half day

### Task 9 — The merge policy

- **Deliverables:** `scripts/merge-class.sh` evaluating the class
  predicates deterministically (the raw sign-off scan: no trailer and no
  legacy suffix in range, reverted or not; no changed path in the core
  hard-disqualifier zone plus the adopter's exclusions; no live
  Awaiting-input segment other than a parking lead read from the fetched
  base ref; the Task 7 preconditions evaluated once; the adopter bounds; a
  task-branch head from the base repository) and emitting the evidence
  record; `scripts/merge-admitted.sh` flipping an admitted draft PR ready
  through the ready-flip helper with the
  precondition result handed forward, re-confirming head, base OID, and the
  Awaiting-input predicate immediately before the merge call, merging with
  the strategy `merge_class_strategy` resolves, writing every fall-through
  reason as a PR comment, appending a follow-up comment and parking when
  the merge call fails after the record, re-resolving the policy itself and
  failing closed, run in the worker tier by the skill owning the unit
  branch and allowlisted only under `policy-class` for an admitted PR;
  identity detection emitting the act name the docs' recommended split
  unlocks (auto-merge, or an approving review with it enabled);
  `on-approval` documented as enabling auto-merge; the release rule of
  REQ-D1.9 stated on every passage describing the release approval
  (release-tagging point 2, its "no merge call sites exist" clause
  included, and point 5; guard-catalog's approval line; the human-gates
  merge-policy row and its citation header; the doctrine README rows of
  the docs edited; `docs/getting-started.md`'s release step;
  `templates/release-please/README.md`), within budget on every guarded
  surface; one Gherkin scenario per predicate in the fixtures; tests for
  each predicate, each fall-through, the moved head and moved base, and
  the record-write and merge-call
  failures.
- **Done when:** a PR carrying a sign-off trailer or a legacy suffixed
  commit, reverted or not, is never admitted under any bounds; a PR
  touching a core-zone path is never admitted; a PR whose head is not a
  task branch, or is a task-shaped branch from a fork, is never admitted; a
  grep finds the release rule on each named release-approval passage and
  `check-instructions.sh` reports no surface over budget; an admitted
  PR gets its record before the merge call and one CI wait in total; a base
  moved since evaluation yields no merge call; under `human` and
  `on-approval` the guard suite denies every PR-merge spelling;
  `check:test-time` passes.
- **Dependencies:** 4, 6, 7
- **Citations:** D-6, D-14, D-15, D-16 · REQ-A1.2, REQ-B1.10, REQ-D1.1,
  REQ-D1.2, REQ-D1.3, REQ-D1.4, REQ-D1.5, REQ-D1.7, REQ-D1.8, REQ-D1.9
- **Estimated effort:** 2 days

### Task 10 — Worker base merge and the conflict knob

- **Deliverables:** `scripts/converge-sync-main.sh` gaining a `resolve`
  mode gated by `worker_merge_conflict_policy` and honouring
  `worker_base_merge`; the `halt` path parking the unit under
  `## Awaiting input` with the conflicting paths; the dirty-tree,
  failed-fetch, and failed-merge exits parking the unit naming the failure
  class, and the failed-abort exit writing no park and naming hand repair;
  the `resolve` path committing the resolution with the sign-off trailer
  and flagging it in the PR body, its checklist recipe naming the `halt`
  re-run with the rejected trailer; the worker profile and policy guard
  admitting a merge only when the knob allows, the current branch is the
  session's unit branch, and the source is the PR base; tests for both
  modes, every exit arm, and a refused off-branch merge.
- **Done when:** a fixture conflict under `halt` leaves a clean tree and a
  parking bullet naming the paths; under `resolve` it leaves a resolution
  commit carrying the trailer, a PR body flag, and a checklist recipe naming
  the `halt` re-run; a failed abort leaves no park; a merge attempted from a
  non-unit branch or under `deny` is denied; `check:test-time` passes.
- **Dependencies:** 2, 4, 6
- **Citations:** D-3, D-7 · REQ-B1.2, REQ-B1.3, REQ-E1.1, REQ-E1.2,
  REQ-E1.3
- **Estimated effort:** 1 day

### Task 11 — Rewrite paths through the tower

- **Deliverables:** the tower's operator-requested force-push path: a
  confirmation conforming to `check-confirmation.sh` naming the remote
  commits the push drops, refused for main, protected, and spec branches,
  refused from standing decisions, and run only in the turn it was asked;
  the commit-range lint failure named in the reporting skill's handoff as
  the reason for that path; the force-push handoff naming any legacy
  checklist item whose id the rewrite changed, so its rejection is
  re-stamped; the secret-purge preparation (command plus
  rotation checklist) with the run left to the human; tests over the tower
  queue for the refusal arms and the confirmation shape.
- **Done when:** a standing decision covering a force-push is refused; a
  same-turn request produces the confirmation and the push only after a
  yes; the purge helper prints and never executes; a CI grep fixture finds
  the reword path named in the reporting skill's gate-failure handoff and
  one recorded on-demand `eval:skill` run shows it; `check:test-time`
  passes.
- **Dependencies:** 6
- **Citations:** D-8, D-16 · REQ-B1.10, REQ-F1.2, REQ-F1.3, REQ-F1.4
- **Estimated effort:** 1 day

### Task 12 — The prose sweep and the purge list

- **Deliverables:** every skill invariant section split by rule kind and
  citing `doctrine/human-gates.md`, word-neutral or better; every doc and
  script header that restates the list or cites bootstrap REQ-J1.1 or
  REQ-J1.4 rewritten to agree with the doctrine (the README, `docs/`, and
  the `config/defaults.yml` comments among them; the Done-when grep is the
  enumeration); `doctrine/human-gates.md`'s floor section stating the tower
  tier's refusals as profile or policy-guard denies (REQ-G1.7); the short retired phrases added to the purged-identifier
  seed after a check that no frozen record carries them verbatim, and the
  dedicated grep screen for sentence-length phrasings over `doctrine/`,
  `skills/`, and `docs/` wired into `mise run check`; a check that the
  `BREAKING CHANGE:` footer of Task 4 is present in the merged history; the
  dotfiles restatement carried as the gated deferral below; the REQ-H1.4
  survey table in the PR (record, replacing id, full or scoped, bundle live
  or Done) and a pointer in the REQ-H1.4 form on every surveyed record of a
  Done or terminal bundle, with a dated changelog entry per pointed bundle,
  starting from the records known at 2026-09-28 (tower-front-door REQ-C1.4,
  REQ-G1.1, REQ-G1.3, REQ-G1.4, REQ-H1.3, and D-5; fleet-lifecycle-closure
  REQ-J1.1 and REQ-J1.2; operator-dialogue REQ-F1.4; orchestration-fleet
  REQ-A1.2, D-3, and D-8; kickoff-lifecycle REQ-D1.2; autopilot-reflex
  REQ-C1.4 and D-5; bootstrap REQ-C1.3 and D-5; output-hygiene REQ-C1.1 to
  REQ-C1.3 and D-3, and REQ-C1.4 scoped to its marker noun); a gated bullet
  under this bundle's `## Deferred` for every record of a bundle deriving
  Ready or Active at the run; the floor-citation check in
  `tests/test-human-gates-doctrine.sh` factored to take a root directory,
  run over `doctrine/` and `docs/` with the citation form each uses, its
  ran-on-nothing guard applied across both.
- **Done when:** the purge seed refuses a reintroduced short phrase in a
  fixture and the grep screen refuses a reintroduced sentence; a grep over
  `doctrine/`, `skills/`, `docs/`, and `scripts/` for the retired phrasings
  and the superseded bootstrap citations finds only the mapping line;
  every row of the survey table carries its pointer or its Deferred bullet, and
  `scripts/spec-validate.sh --baseline <merge-base>` passes on every bundle
  edited; `scripts/spec-anchor.sh` gives the same anchor at the merge-base
  and the head for every bundle deriving Ready or Active at the merge-base;
  the floor-citation check fails a `docs/` fixture stating the floor
  without the citation;
  `check-instructions.sh` reports no surface over budget; `mise run check`
  passes.
- **Dependencies:** 1, 3, 7, 9, 10, 11
- **Citations:** D-10, D-17 · REQ-A1.3, REQ-A1.5, REQ-D1.6, REQ-H1.1,
  REQ-H1.2, REQ-H1.3, REQ-H1.4
- **Estimated effort:** 1 day

### Task 13 — The relayed kickoff's spec-branch row in the doctrine

- **Deliverables:** `doctrine/human-gates.md` gaining the
  composition-contract row REQ-A1.6 states (pushing a spec branch and
  opening its draft PR, owned by `/spec-kickoff`, attended or as a relayed
  kickoff session writing only the spec branch its launch record names),
  and its Citations line naming REQ-A1.6, REQ-C1.9 in place of REQ-C1.5,
  REQ-G1.9, REQ-G1.10 in place of REQ-G1.1, and D-18;
  `tests/test-human-gates-doctrine.sh` asserting the row with a
  fixed-string check, its doc path made overridable so a fixture copy can
  be checked.
- **Done when:** the doctrine test's kind check passes with the new row,
  and its fixed-string check finds the row naming `/spec-kickoff`, the
  relayed kickoff session, and the one spec branch its launch record names,
  failing on a fixture copy of the doc without the row; a fixed-string
  check finds the "Rewriting main, a protected branch, or a spec branch"
  row with its Human gate kind and its "no tier under any value" scope
  unchanged; `check-instructions.sh` reports no surface over budget;
  `mise run check` passes.
- **Dependencies:** none
- **Citations:** D-18 · REQ-A1.6, REQ-C1.9, REQ-G1.9, REQ-G1.10
- **Estimated effort:** 2 hours

### Task 14 — The class test and the automatic merge rows in the doctrine

- **Deliverables:** `doctrine/human-gates.md` gaining the class test of
  REQ-A1.7 as the bar for every class, the standing-authorization rule and
  the unchanged human gates of REQ-A1.8, a row per core class naming it a
  policy with `auto_merge_classes` and its empty default, the kill switch
  row, and its "Executing an authorized merge" row restated per REQ-D1.10
  (the "Publishing a release" row is Task 20's); every other passage
  describing the
  release approval as always human (release-tagging, guard-catalog's
  approval line, `docs/getting-started.md`'s release step,
  `templates/release-please/README.md`, the release-please workflow header
  comment; the Done-when grep is the enumeration) restated to name the
  release class as the one exception; the doctrine README rows of the docs
  edited; `tests/test-human-gates-doctrine.sh` asserting the class-test
  section and the rows.
- **Done when:** the doctrine test's kind check passes with every new row;
  a fixed-string check finds the class test's four arms and fails on a
  fixture copy without them; a grep of `doctrine/`, `docs/`, `templates/`,
  and `.github/` for the release-is-always-human phrasings finds each
  restated with the class exception; `check-instructions.sh` reports no
  surface over budget; `mise run check` passes.
- **Dependencies:** 13
- **Citations:** D-19, D-20, D-24 · REQ-A1.7, REQ-A1.8, REQ-D1.10,
  REQ-I1.17
- **Estimated effort:** half day

### Task 15 — The automatic merge knobs

- **Deliverables:** `auto_merge_classes`, `auto_merge_halt`,
  `auto_merge_release_authors`, `auto_merge_dependency_authors`,
  `auto_merge_dependency_paths`, `auto_merge_test_paths`,
  `auto_merge_docs_paths`, and `auto_merge_regen_command` in
  `config/defaults.yml` with commented defaults (classes empty, halt false,
  release authors `github-actions[bot]`, dependency authors empty, the core
  path lists named in the comments); their rows in
  `docs/options-reference.md`; validation through
  `scripts/resolve-config-knob.sh`: an unknown class name or unparseable
  list fails a repo-tracked value and degrades an adopter or machine-local
  one to empty with a warning; an author list naming a login that is not a
  bot account is malformed; `auto_merge_halt` read as true when any layer
  sets it true or any layer's value is unreadable; tests for each knob and
  each malformed arm.
- **Done when:** each knob resolves through all four layers in a test; a
  machine-local `auto_merge_halt: true` under a repo-tracked `false` reads
  true; an unknown class name in the repo-tracked layer exits non-zero; a
  human login in an author list is refused; the options check and
  `check:test-time` pass.
- **Dependencies:** 14
- **Citations:** D-20, D-21, D-22, D-23 · REQ-I1.1, REQ-I1.2, REQ-I1.8,
  REQ-I1.9, REQ-I1.10, REQ-I1.17
- **Estimated effort:** half day

### Task 16 — The class evaluator

- **Deliverables:** `scripts/merge-class.sh` gaining a class mode that, for
  a named PR, finds the enabled classes it could match and evaluates each
  one's predicates (REQ-I1.9 to REQ-I1.16) plus the shared conditions of
  REQ-I1.3 on the current head, deterministically, emitting per condition
  its verdict and evidence and failing closed on any unreadable input; the
  core path lists (dependency manifests and lockfiles, test globs,
  documentation globs) and the merge-configuration files added to the zone
  for classes; every-commit author checks for the identity-bound classes;
  the host's review and merge-state read for the approval-gate condition
  (review decision, code-owner and last-push requirements, required
  conversation resolution, allowed merge methods), its verdict for a PR
  held only by such a gate distinct from a refusal and naming the gate;
  the semver type read from changed manifest lines; the test-file deletion
  and rename check; the refusal of the name `performance`; the bookkeeping
  check
  against the base's derived task state; the regeneration run in a scratch
  checkout of the base with the command read from the base; the step-record
  read for each class's cadence; one Gherkin scenario per class and per
  shared condition in the fixtures; tests over stubbed `gh` and fixture
  repositories.
- **Done when:** for every class a fixture PR inside its allow-list with
  every condition met is admitted and each single-condition violation the
  REQ-I1.3 test-spec entry lists, including
  (queued check, `UNKNOWN` mergeability after a re-query, a path outside
  the list, a zone path, a human commit on a bot branch, a fork head, a
  sign-off trailer, a hold label, an unresolved thread, a revert PR, a
  merge-configuration change, a required approval or code-owner review
  outstanding, a merge method the base disallows, a blocked merge state, a missing step record on the head, the kill
  switch on) is refused with the condition named; a major or undeterminable
  dependency update is refused; a deleted test file is refused; a
  regeneration command changed on the head is ignored in favour of the
  base's; `check:test-time` passes.
- **Dependencies:** 15
- **Citations:** D-20, D-21, D-22, D-24 · REQ-D1.10, REQ-I1.2, REQ-I1.3,
  REQ-I1.8, REQ-I1.9, REQ-I1.10, REQ-I1.11, REQ-I1.12, REQ-I1.13, REQ-I1.14, REQ-I1.15,
  REQ-I1.16, REQ-I1.18
- **Estimated effort:** 3 days

### Task 17 — The class merge, its record, undo, and guard admission

- **Deliverables:** `scripts/merge-admitted.sh` gaining a class mode that
  re-resolves `auto_merge_classes` and `auto_merge_halt`, runs the Task 16
  evaluator, flips a draft class PR ready through `scripts/ready-flip.sh`,
  writes the record comment and the machine-local ledger line before the
  merge call (aborting when either write fails), re-reads head SHA, base
  OID, and the kill switch immediately before the call, merges with the
  `merge_class_strategy` method and no administrator override, and appends
  a follow-up comment when the call fails after the record; an undo helper
  opening a draft revert PR through `gh pr revert` naming the original
  record; `scripts/merge-class.sh`'s `merge_policy` path admitting task
  branches only, per REQ-D1.10; `scripts/policy-guard.sh` admitting the
  helper's class mode only while a class is enabled and the kill switch is
  off, for the worker tier (the mission-control tier is the routed
  follow-on's), and refusing it otherwise;
  fixture lines in `tests/fixtures/reserved-control-spellings` for the
  class mode, the undo helper, and the unchanged direct-merge denies; tests
  over stubbed `gh`.
- **Done when:** an admitted fixture PR gets its record and ledger line
  before the merge call, in that order; a failed record write yields no
  merge call; a head, base, or kill switch moved after evaluation yields no
  merge call; the undo helper opens a draft revert PR the evaluator then
  refuses; the guard suite denies the class mode with no class enabled or
  with the kill switch on, and denies every direct PR-merge spelling at
  every tier; the cross-copy test and `check:test-time` pass.
- **Dependencies:** 16
- **Citations:** D-20, D-21 · REQ-A1.8, REQ-D1.10, REQ-D1.11, REQ-I1.3,
  REQ-I1.4, REQ-I1.5, REQ-I1.6, REQ-I1.7, REQ-I1.8
- **Estimated effort:** 2 days

### Task 18 — The release class's armed publish and signing probe

- **Deliverables:** `scripts/release-arm.sh` pre-validation gaining a
  non-interactive signing probe that fails when the tag could not be
  signed without a prompt under `require_signed_tags`, and a readable
  armed-state record naming the PR and the head it pre-validated, which
  the release class's predicate reads; the release class refusing a PR
  whose head no live armed watcher has pre-validated; a publish failure
  after a class merge reported as a failure naming the release, the merge
  commit, and the untagged-window lock; the release record's undo text
  naming the revert-plus-next-release form; the meaningful-and-not-broken
  predicate of REQ-I1.9 (a user-facing changelog entry for the version,
  green required checks on the commit to tag, no open revert of a carried
  change);
  tests over stubbed `gh` and a stub signer.
- **Done when:** with a signer that prompts, the probe fails and the
  release PR is not admitted; with no armed watcher, or one armed on
  another head, the release PR is not admitted; with the watcher armed on
  the head and every condition met, the PR is admitted and the watcher's
  publish runs on the observed merge; a failing publish yields the failure
  report; `check:test-time` passes.
- **Dependencies:** 17
- **Citations:** D-23 · REQ-I1.7, REQ-I1.9
- **Estimated effort:** 1 day

### Task 19 — The relayed drafting session's spec-branch push

- **Deliverables:** `doctrine/human-gates.md` gaining the
  composition-contract row REQ-A1.9 states (pushing a spec branch from a
  relayed drafting session, owned by `/spec-draft`, writing only the one
  spec branch its launch record names and opening no PR), with its
  Citations line naming REQ-A1.9, REQ-G1.11, and D-25;
  `skills/spec-draft/SKILL.md` gaining, for a relayed drafting session
  only, a plain push of the spec branch after its commit, skipped and
  surfaced when the branch has an open PR that is not a draft, its
  "never pushes" statements narrowed to attended runs, measured by
  `check-instructions.sh`; `tests/test-human-gates-doctrine.sh` asserting
  the row with a fixed-string check.
- **Done when:** the doctrine test's kind check passes with the new row and
  its fixed-string check finds the row naming `/spec-draft`, the relayed
  drafting session, and the one spec branch, failing on a fixture copy
  without it; the Task 13 row is unchanged; `check-instructions.sh`
  reports no surface over budget; the `eval:skill` run for `/spec-draft`
  is recorded [manual]; `mise run check` passes.
- **Dependencies:** 13, 14
- **Citations:** D-25 · REQ-A1.9, REQ-G1.11
- **Estimated effort:** 2 hours

### Task 20 — The authorized release publish in the doctrine

- **Deliverables:** `doctrine/human-gates.md`'s "Publishing a release" row
  restated as the authorization REQ-A1.10 names (the operator's merge of
  the release PR, or an enabled release class), and a composition-contract
  row for running an authorized release's publish from a relayed release
  session, owned by the release tooling and bounded to the two paths of
  REQ-G1.12, with its Citations line naming REQ-A1.10, REQ-G1.12, and
  D-26; the release-tagging doctrine and `docs/getting-started.md`'s
  release step naming the relayed release session as a way the publish
  runs; `tests/test-human-gates-doctrine.sh` asserting both rows with
  fixed-string checks.
- **Done when:** the doctrine test's kind check passes with both rows, and
  its fixed-string checks find the authorization wording and the
  composition-contract row naming the release tool and the relayed release
  session, failing on a fixture copy without them; `check-instructions.sh`
  reports no surface over budget; `mise run check` passes.
- **Dependencies:** 14, 19
- **Citations:** D-26 · REQ-A1.10, REQ-G1.12
- **Estimated effort:** 2 hours

### Task 21 — The draft-branch rewrite and its leased push

- **Deliverables:** the `draft_rewrite` knob in `config/defaults.yml`
  (`deny`, with `allow`) and its `docs/options-reference.md` row, with the
  `unpushed_rewrite` row's "stays append-only under either value" naming
  the new knob; `scripts/worker-session-record.sh` and the launcher
  resolving `draft_rewrite` from the core, adopter, and machine-local
  layers only (a repo-tracked value ignored) and recording it with the
  launcher kind, as `worker_base_merge` is recorded; `scripts/policy-guard.sh`
  admitting, for a mission-control-launched worker whose record carries
  `draft_rewrite=allow`, an amend, squash, fixup, rebase, or `git pull
  --rebase` of a range holding a pushed commit on the session's own unit
  branch, upstream refreshed first, the range holding only commits the
  branch's own remote-tracking ref or no remote ref contains, the rebase
  upstream the PR base or the branch's own remote branch, a never-pushed
  commit in the range also needing `unpushed_rewrite`, no host call made,
  every other case keeping the `unpushed_rewrite` rule; the guard
  refusing a worker's deletion of its own unit branch on the remote in
  every spelling (`:<branch>`, `--delete`, `-d`, and the `gh api` REST and
  GraphQL `deleteRef` forms; a local `git branch -D` is out of scope);
  the branch-sync arm admitting `scripts/worker-branch-sync.sh push
  --force-with-lease=<branch>:<sha> --force-if-includes` in its literal
  grammar, from the installed copy, in the session's own checkout; the
  helper's `push` verb carrying every REQ-F1.8 check and output, starting
  from the push verb PR #1119 first carried; `doctrine/human-gates.md`
  gaining the REQ-A1.11 Policy row, the force-push row naming it as its one
  exception and the tower path as the ready-PR path, and the floor
  sentence naming it, with its Citations line naming REQ-A1.11, REQ-F1.6
  to REQ-F1.8, and D-27; `doctrine/gate-wiring.md`'s commit-range repair
  and the reporting skill's handoff naming the path REQ-F1.10 selects,
  and the helper's handoff naming any legacy checklist item a rewrite
  re-identified; `docs/permission-matcher-model.md` stating how the push
  reaches git with the profiles' force-push deny whole; tests for each.
- **Done when:** with the record's `draft_rewrite` absent or `deny` the
  guard refuses a rebase of a pushed commit and the helper refuses the
  push; with `allow` the guard admits that rebase on the own unit branch
  and refuses it on main, `master`, a spec branch, a `protected_branches`
  entry, another unit's branch, a record naming another launcher, a range
  holding a commit another remote ref contains, a rebase onto another
  branch, a mixed range under `unpushed_rewrite: deny`, with no upstream,
  and on a failed refresh, with no host call in the stubbed call log; a
  `draft_rewrite: allow` line in the repo-tracked layer, or in the
  environment, leaves the recorded value `deny`, while one in the adopter
  or machine-local layer records `allow`; the helper pushes in
  a fixture with a draft PR, printing the replaced commits and writing the
  audit line, and refuses, pushing nothing, for a record naming another
  launcher or none, an unreadable or malformed record, an environment
  variable naming another record (the helper reads only the record at the
  path the launcher fixes), a ready PR, no PR, two PRs, a
  cross-repository PR, a PR based on the branch, an unreadable host
  answer, a `GH_REPO` or config override in the environment, an
  unrecorded or protected branch, a lease on another branch, a short or
  unrecorded lease, a missing reflog, a missing `--force-if-includes`,
  any extra argument, a replaced commit by another author, a branch
  another worktree or session holds, and a dirty tree, and on a moved
  remote reports the branch shared with no second push; a fixture rewrite
  that re-identifies a legacy checklist item names its old and new id in
  the helper's handoff; the guard denies `git push origin :<branch>`,
  `--delete <branch>`, `-d <branch>`, and the `gh api` ref delete for the
  worker's own unit branch; a raw `git push --force*` and a `+` refspec
  stay denied for every tier in the cross-copy fixture, and the wiring
  test pins the force-push deny in every profile and the helper's
  approval; the doctrine test finds the new rows by fixed string, failing
  on a fixture copy without them; the CI grep fixture finds the REQ-F1.10
  wording in the reporting skill's handoff and the recorded `eval:skill`
  run shows it [manual]; each new check fails first against main;
  `check:test-time`, `check-instructions.sh`, and `mise run check` pass.
- **Dependencies:** 14
- **Citations:** D-16, D-27 · REQ-A1.11, REQ-F1.6, REQ-F1.7, REQ-F1.8,
  REQ-F1.10, REQ-G1.14
- **Estimated effort:** 2 days

### Task 22 — The enable command and the refusal's operator item

- **Deliverables:** `scripts/draft-rewrite-enable.sh <repo>` writing only
  the REQ-F1.11 line, with its refusals, atomic write, and audit line,
  sourcing `scripts/echo-safety.sh`; `scripts/policy-guard.sh` denying it,
  and every Bash write of a `draft_rewrite` line it can read, to the
  worker, tower, and kickoff tiers, with the worker command guard's
  installed-root approval excepting it by path; the REQ-F1.6 and REQ-F1.8
  refusals that are only for want of the knob naming the act, the
  repository, the line, the command, and the next-launch effect; the
  launch brief telling a launched worker to report that refusal to its
  mission control as an operator item; `docs/options-reference.md`'s
  `draft_rewrite` row naming the command.
- **Done when:** in a fixture repository the command adds the line to an
  absent and to an existing file, replaces an existing `draft_rewrite`
  line, keeps every other line byte for byte and the file's mode, appends
  the audit line, and refuses, writing nothing, an unparseable file, a
  linked worktree, a non-repository, a symlink in the path, a file another
  user owns, and an unignored target; the policy guard denies it, and a
  Bash write of a `draft_rewrite` line, for the worker, tower, and kickoff
  tiers, including through a wrapper or a `cd` prefix, and the worker
  command guard defers it; a refusal for a protected branch carries no
  enable line, and a refusal only for want of the knob carries the line
  and the command; each new check fails first against main;
  `check-instructions.sh` and `mise run check` pass.
- **Dependencies:** 21
- **Citations:** D-27 · REQ-F1.9, REQ-F1.11
- **Estimated effort:** 4 hours

### Task 23 — The spec-branch route in the doctrine and the worker profile

- **Deliverables:** `doctrine/human-gates.md`'s spec-branch push row
  naming the sign-off, amendment and spec-rework branches and limiting a
  worker's route to clean merges of the PR base, citing REQ-E1.4 and
  mission-control REQ-I1.11, and its base-merge row's base-merge-only
  clause, starting only after mission-control's builds (pull requests 1140
  and 1155) have both merged, so their text and this one are one and the
  guard already refuses what the profile stops denying;
  `config/worker-settings.json` with the sign-off branch's plain-push
  denies replaced by deletion-only ones and a fail-closed suffix, worded
  for a worker, added to the worker's policy-guard hooks; the REQ-G1.13
  fixture rows for the worker tier's spec-branch pushes;
  `docs/getting-started.md`'s sentence on the profile's spec-branch push
  denies corrected;
  `docs/options-reference.md` and `docs/permission-matcher-model.md`
  stating that `worker_base_merge` governs the route, with the latter's
  sentence that the worker profile holds spec-branch writes as denies
  corrected, and the profile's `_about` text matching.
- **Done when:** the doctrine test finds the row naming all three branches
  and both citations; the cross-copy fixture test shows the worker profile
  no longer denies a plain push of the sign-off branch and still denies
  its deletion spellings, and that the guard refuses a spec-branch push or
  deletion by a worker with no record;
  `tests/test-worker-settings-hook-wiring.sh` shows a push is refused when
  the guard hook cannot run; the doctrine, profile and fail-closed checks
  each fail first against main;
  `check-instructions.sh` and `mise run check` pass. The guard cases (the
  recorded branch's clean merge push admitted; no record, another record,
  force, non-merge and hand-resolved commits refused; `deny` refusing both
  acts; a conflict leaving the push refused) are verified by
  mission-control's REQ-I1.11 tests, not here.
- **Dependencies:** 22
- **Citations:** D-28 · REQ-E1.4, REQ-G1.9, REQ-G1.13, REQ-A1.6
- **Estimated effort:** 3 hours

### Task 24 — The back-to-draft helper for a session's own pull request

- **Deliverables:** one helper script turning an open, ready pull request
  back into a draft under REQ-C1.10's second case and D-29's evidence,
  caller and act rules, sourcing `scripts/echo-safety.sh`; the ownership
  record D-29 defines, written by the launcher and, for a mission-control
  session started by hand, at its registration, a file of its own beside the
  launch records, which keep their removal rules; the helper's note of a
  pull request it turned back, and `scripts/worker-branch-sync.sh`'s push
  refusing that pull request; the helper's installed copy admitted, and
  every other copy and caller refused, by `scripts/policy-guard.sh`, with
  its wiring in the worker command guard and the worker and mission-control
  profiles, whose typed-spelling denies stay; every guard refusal, comment,
  script message, profile note and doc saying that only the corrective or
  the operator re-drafts corrected (`scripts/policy-guard.sh`,
  `scripts/request-reviewer.sh`, `config/worker-settings.json`,
  `docs/CONTRIBUTING.md`); a `doctrine/human-gates.md` row for the act as a
  composition contract, its `doctrine/human-gates.rules` block and its
  Citations entry; `docs/permission-matcher-model.md` naming the helper;
  tests for each. The change touches the guards, so the operator merges its
  pull request.
- **Done when:** every case the REQ-C1.10 test-spec entry lists passes; the
  doctrine test finds the new row by fixed string and fails on a fixture
  copy without it; the wiring tests pin the helper's admission; each new
  check fails first against main; `check:test-time` and `mise run check`
  pass.
- **Dependencies:** 8, 21
- **Citations:** D-11, D-29 · REQ-C1.10, REQ-F1.8, REQ-F1.10, REQ-A1.3,
  REQ-A1.5, REQ-G1.5, REQ-G1.6, REQ-G1.7
- **Estimated effort:** 1.5 days

## Awaiting input

(none yet)

## Deferred

- **Dotfiles `CLAUDE.md` restatement of the invariants.** The operator's
  dotfiles carry the old reserved-control list and must be re-derived from
  `doctrine/human-gates.md` once it lands; out of this repository, so no
  task here can ship it. Confidence: high.
  **Gate:** GATE(when: task 12 completed).
  Citations: D-10 · REQ-A1.3.
- **Drop `check-commit-msgs.sh --marker title`.** Kept one release after
  the sign-off trailer ships so a PR title still carrying the legacy bracket
  or a trailer line is caught; after that release the flag, its PR-title
  workflow argument, and its tests go. Confidence: high.
  **Gate:** GATE(when: task 3 completed and after 2026-11-15).
  Citations: D-3 · REQ-B1.4.
- **The kickoff-tier cases in mission-control Task 19.** Task 19 builds the
  kickoff profile, launch record, and guard admission this bundle's
  REQ-G1.9 and REQ-G1.10 bound, but its Done-when omits several of their
  cases: the non-draft PR, the rewrite, the remote and fork binding, the
  refspec-position and tag pushes, the record's session binding and
  removal, the posture with no push, the knob-false flip, the flip of
  another PR, the profile's deletion denies, and the cross-copy fixture's
  kickoff column. A routed mission-control amendment SHALL add them to
  Task 19's Done-when and cite REQ-C1.9, REQ-G1.9, and REQ-G1.10 before
  Task 19 is dispatched; an observation routes it. Confidence: high.
  **Gate:** GATE(when: task 13 completed).
  Citations: D-18 · REQ-C1.9, REQ-G1.9, REQ-G1.10.
- **Mission control as the class merge caller.** Mission control is the
  caller REQ-I1.5 names, but its REQ-I1.1 says it never merges. A routed
  mission-control amendment SHALL supersede that requirement with one
  allowing only the class mode of the merge helper while a class is
  enabled and the kill switch is off, wire its tier profile and the policy
  guard's admission, give the operator a plain-language way to pull the
  kill switch, report each class merge and its undo and each class PR
  waiting on a required approval once per head, never again for the same
  head (REQ-I1.18), re-evaluate waiting PRs on its sweep, and launch the
  release session that arms the
  release watcher REQ-I1.9 needs; no class merge runs from mission control
  before it lands. obs:d0274d5c and obs:a845aa5b route it. Confidence: high.
  The operator watches the first unattended release and reads its record
  against the published tag (the REQ-I1.9 `[manual]` act).
  **Gate:** GATE(when: task 17 completed and task 18 completed).
  Citations: D-20, D-23 · REQ-I1.5, REQ-I1.9, REQ-I1.18.
- **The dotfiles "Never auto-merge" line.** The operator's own `CLAUDE.md`
  states an unconditional never-auto-merge invariant; once the class test
  lands in the doctrine, a separate dotfiles PR restates it as "never
  outside an enabled class". Out of this repository, so no task here ships
  it. Confidence: high.
  **Gate:** GATE(when: task 14 completed).
  Citations: D-19 · REQ-A1.8, REQ-I1.17.
- **Mission control's drafting launch kind.** A relayed drafting session
  needs a launch kind under the kickoff profile whose launch record names
  the session's kind, and policy-guard admission of exactly the REQ-G1.11
  push, its cross-copy cases being: the record's branch admitted for a
  plain push; every PR creation, every ready flip, another branch in any
  refspec position, a tag, a force push, a deletion, and a record of
  another kind or session denied. Mission-control's to ship, as its
  kickoff kind was against REQ-G1.9; until it lands a launched drafting
  session's push stays denied and the operator pushes. obs:416f7a6a routes
  it. Confidence: high.
  **Gate:** GATE(when: task 19 completed).
  Citations: D-25 · REQ-G1.11, REQ-G1.13.
- **Mission control's release launch kind.** A relayed release session
  needs a launch kind and profile whose launch record names its kind, the
  primary checkout, and the release PR, and policy-guard admission of
  exactly the two REQ-G1.12 paths, its cross-copy cases being: the watcher
  armed only on an open release PR; the fast-forward admitted only with
  `main` checked out, a clean tree, a merged PR, and no watcher armed; the
  release tool admitted only after it; any other pull, merge, rebase,
  reset, checkout, switch, push, edit, or PR write denied; and every act
  denied with a record absent, of another session, or naming another PR.
  Mission control launches it for each open release PR. Until it lands the
  publish stays with the operator, who watches the first release such a
  session publishes and reads it against the published tag (the REQ-G1.12
  `[manual]` act). obs:5ab3b6b5 routes it. Confidence: high.
  **Gate:** GATE(when: task 20 completed).
  Citations: D-26 · REQ-A1.10, REQ-G1.12, REQ-G1.13.
- **Enable the chosen classes in this repository.** At the kickoff the
  operator chose `release`, `observation-carry`, `bookkeeping`,
  `test-only`, `docs-only`, and `regeneration` for this
  repository; the repo-tracked config change naming them is itself never
  class-admitted (REQ-I1.3) and lands as an ordinary human-merged PR once
  the evaluator, the helper, and mission control's caller exist. The
  `dependency` class follows once a dependency bot runs here (the bullet
  below). Mission control's caller must exist too, a precondition in
  another bundle the gate cannot express, so the drain surfaces this
  bullet once Task 18 completes and the operator checks mission control's
  follow-on before acting. Confidence: high.
  **Gate:** GATE(when: task 18 completed).
  Citations: D-20, D-22, D-24 · REQ-I1.1.
- **Set up Renovate for the dependency class.** The operator chose at the
  kickoff to set up Renovate, the bot that reads `mise.toml`'s tool pins,
  as a separate task, its repository access approved by the operator
  before install, with its config limited to manifests and lockfiles so
  every PR it opens falls inside the dependency class's allow-list
  (D-22); once it runs, `dependency` joins this repository's enabled
  classes. obs:f291c49d routes it. Confidence: high.
  **Gate:** GATE(when: task 16 completed).
  Citations: D-22 · REQ-I1.10.

- **Supersede pointers into tower-front-door.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-D1.6 (human-gates)**
  (<date>)` on REQ-G1.1; `**Superseded-by: REQ-F1.6, REQ-F1.7
  (human-gates)** (<date>)` on REQ-G1.3; `**Superseded-by: REQ-B1.1,
  REQ-C1.1 (human-gates)** (<date>)` on REQ-G1.4, scoped to the flip as the
  universal review gate; `**Superseded-by: REQ-C1.1 (human-gates)**
  (<date>)` on REQ-H1.3, scoped to the flip as a permanent human control;
  and `**Superseded-by: human-gates D-6** (<date>)` on D-5, scoped to "the
  human's merge" as a backstop on every route, each with a dated `## Changelog`
  entry naming it, landed by a `/spec-kickoff` amendment on
  tower-front-door or, once it derives Done, with its reopen cycle.
  Confidence: high.
  **Gate:** GATE(when: spec tower-front-door done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into fleet-lifecycle-closure.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-D1.6 (human-gates)**
  (<date>)` on REQ-J1.1 and `**Superseded-by: REQ-F1.6, REQ-F1.7
  (human-gates)** (<date>)` on REQ-J1.2, each with a dated `## Changelog`
  entry naming it, landed by a `/spec-kickoff` amendment on
  fleet-lifecycle-closure or, once it derives Done, with its reopen cycle.
  Confidence: high.
  **Gate:** GATE(when: spec fleet-lifecycle-closure done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into operator-dialogue.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-D1.6 (human-gates)**
  (<date>)` on REQ-F1.4, scoped to the never-auto-merge and draft-PR-only
  invariant names, with a dated `## Changelog` entry naming it, landed
  by a `/spec-kickoff` amendment on operator-dialogue or, once it derives
  Done, with its reopen cycle. Confidence: high.
  **Gate:** GATE(when: spec operator-dialogue done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into tower-comms.** The Task 12 survey (2026-10-18)
  found records there still stating a rule this bundle changed, and the
  bundle derived Active, so the pointers wait for its own amendment rather
  than change its anchor: `**Superseded-by: REQ-F1.7 (human-gates)**
  (<date>)` on REQ-H1.1, scoped to "never force-pushes": the tower
  force-pushes on the operator's same-turn request, with a dated `## Changelog`
  entry naming it, landed by a `/spec-kickoff` amendment on
  tower-comms or, once it derives Done, with its reopen cycle. Confidence:
  high.
  **Gate:** GATE(when: spec tower-comms done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into tower-placement.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-C1.9 (human-gates)**
  (<date>)` on REQ-G1.1, scoped to the flip as a reserved control, and
  `**Superseded-by: REQ-F1.6, REQ-F1.7 (human-gates)** (<date>)` on
  REQ-G1.3, with a dated `## Changelog` entry naming it, landed by a
  `/spec-kickoff` amendment on tower-placement or, once it derives Done,
  with its reopen cycle. Confidence: high.
  **Gate:** GATE(when: spec tower-placement done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into merge-currency-guard.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-C1.1, REQ-C1.9
  (human-gates)** (<date>)` on REQ-B1.4 and `**Superseded-by: human-gates
  D-4** (<date>)` on D-9, scoped to the flip as a human-only control in
  core, each with a dated `## Changelog` entry naming it, landed by a
  `/spec-kickoff` amendment on merge-currency-guard or, once it derives
  Done, with its reopen cycle. Confidence: high.
  **Gate:** GATE(when: spec merge-currency-guard done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into test-throughput.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: human-gates D-4, D-6**
  (<date>)` on D-5, scoped to "every task PR stays draft until the operator
  flips it" and its closing sentence, and `**Superseded-by: human-gates
  D-4** (<date>)` on D-15, scoped to the flip as an irreducible human gate,
  each with a dated `## Changelog` entry naming it, landed by a
  `/spec-kickoff` amendment on test-throughput or, once it derives Done,
  with its reopen cycle. Confidence: high.
  **Gate:** GATE(when: spec test-throughput done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into custom-steps.** The Task 12 survey (2026-10-18)
  found records there still stating a rule this bundle changed, and the
  bundle derived Active, so the pointers wait for its own amendment rather
  than change its anchor: `**Superseded-by: human-gates D-4** (<date>)` on
  D-2, scoped to the premise "since `/execute-task` never flips", with
  a dated `## Changelog` entry naming it, landed by a `/spec-kickoff`
  amendment on custom-steps or, once it derives Done, with its reopen cycle.
  Confidence: high.
  **Gate:** GATE(when: spec custom-steps done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into fleet-messaging.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed,
  and the bundle derived Active, so the pointers wait for its own amendment
  rather than change its anchor: `**Superseded-by: REQ-D1.6 (human-gates)**
  (<date>)` on REQ-G1.3, scoped to the never-auto-merge invariant name, with a
  dated `## Changelog` entry naming it, landed by a `/spec-kickoff`
  amendment on fleet-messaging or, once it derives Done, with its reopen
  cycle. Confidence: high.
  **Gate:** GATE(when: spec fleet-messaging done).
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into guard-coverage.** The Task 12 survey
  (2026-10-18) found records there still stating a rule this bundle changed.
  The bundle derives Done, but it is format-version 2, whose
  `## Awaiting input` admits no `anchor re-review pending` park, so a pointer landed from
  the sweep would leave its recorded anchor failing the freshness check with
  no sanctioned park: `**Superseded-by: REQ-F1.6 (human-gates)** (<date>)`
  on REQ-A1.2, scoped to its never-amend/squash/rebase clause, with a
  dated `## Changelog` entry naming it, landed by the bundle's reopen cycle
  (Ready→Draft, then a scoped `/spec-kickoff`), which re-records the anchor.
  Confidence: high.
  **Gate:** the reopen cycle of guard-coverage, run by the operator.
  Citations: D-17 · REQ-H1.4.
- **Supersede pointers into concurrent-orchestrator-coordination.** The Task
  12 survey (2026-10-18) found records there still stating a rule this
  bundle changed. The bundle derives Done, but it is format-version 2, whose
  `## Awaiting input` admits no `anchor re-review pending` park, so a
  pointer landed from the sweep would leave its recorded anchor failing the
  freshness check with no sanctioned park: `**Superseded-by: REQ-F1.6,
  REQ-F1.7 (human-gates)** (<date>)` on REQ-B1.2, scoped to its invariant
  list, and `**Superseded-by: REQ-C1.1, REQ-D1.6 (human-gates)** (<date>)`
  on REQ-D1.3, scoped to its auto-merge and PR-ready floors, each with a
  dated `## Changelog` entry naming it, landed by the bundle's reopen cycle
  (Ready→Draft, then a scoped `/spec-kickoff`), which re-records the anchor.
  Confidence: high.
  **Gate:** the reopen cycle of concurrent-orchestrator-coordination, run by
  the operator.
  Citations: D-17 · REQ-H1.4.
- **Mission control's half of the draft-rewrite opt-in.** A routed
  mission-control amendment SHALL: deduplicate the REQ-F1.9 operator items
  to one per repository; record the operator's "no" for a repository and
  stop its asks; list, at bring-up and doctor, the repositories where the
  refusal fired with `draft_rewrite` unset; admit mission control's
  one write of the REQ-F1.11 command, only for the repository the
  operator's own yes names, that yes quoted in its decisions log, every
  other settings write staying refused; and add a doctor line for each
  repository whose resolved `draft_rewrite` is `allow`, naming the layer
  that set it. Until it lands the item hands the operator the command.
  Observation obs:9bed2b4e routes it. Confidence: high.
  **Gate:** GATE(when: task 22 completed).
  Citations: D-27 · REQ-F1.9, REQ-F1.11.

## Out of scope

- **Lifecycle hooks as an operator seam** (issue planwright#383): a
  different decision domain; this bundle names no pipeline states.
- **The `pr-ready` attention record** (`specs/_pending/merge-currency-guard-amendment.md`):
  a fleet signal owned by the merge-currency-guard amendment.
- **Reconcile fan-out of a base sync after a merge** (obs:7db974ee stays
  unconsumed): orchestrator mechanics.
- **The ready-guard's predicate, parse cost, and MCP server naming**
  (obs:ec12d9b8, obs:f618a38c stay unconsumed): the guard stays as shipped.
