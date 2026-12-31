# Human gates — Design

**Status:** Ready
**Last reviewed:** 2026-12-30
**Format-version:** 2
**Execution:** derived — see the status render

Origin tags: `N` new in this bundle; `C, <source>` carried from a recorded
decision elsewhere.

## Decision log

### D-1: Altitude — doctrine first, then policy knobs, then guard mechanics  (N)

**Decision:** The pinned seed claim ("the invariants were set when agents ran
without harnesses; re-evaluate what stays strict") is an altitude trigger, so
the altitude is fixed before any mechanism. The deliverable is, in order: a
**doctrine** rule (the gate test and the list it yields, owned by the
framework), a set of **capabilities** (policy knobs with core defaults an
overlay may set), and the **mechanisms** that enforce whatever the knobs
resolve to (profiles, guards, helpers). The task graph mirrors that order, and
a task that ships a mechanism before the doctrine it enforces is
mis-sequenced.

**Alternatives considered:**
- Ship the flip knob alone (issue planwright#379 as written). Rejected
  because: the sign-off coupling the issue itself names makes the knob unsafe
  until the approval act moves, and the same era artifact recurs in the merge
  and rewrite rules; fixing one spelling of it leaves the list inconsistent.
- Rewrite the skills' invariant sections directly. Rejected because: every
  surface that restates the list already diverges from the others; without
  one doctrine source the next copy diverges too.

**Chosen because:** the seed claim and every source describe a policy
re-decision, not a missing feature; the autopilot reflex's altitude ladder
puts a rule about which acts stay human at the doctrine rung.

### D-2: The gate test and the list it yields  (N)

**Decision:** An act is a human gate exactly when it is irreversible for
other people (it changes shared history or ships something) or when it is the
approval act that ends the framework's review contract. Applying the test:
**human gates** are authorizing a merge, signing off a finding, and the
release publish (release-hardening keeps it); **policies** are the draft→ready
flip, a base merge into an owned branch, and reshaping never-pushed commits;
**composition contracts** are the never-push rules the review skills carry
(ownership between skills, never trust). Unchanged rules carry forward:
never act on a spec that is neither Ready nor Active, never auto-chain
`/orchestrate` into `/spec-kickoff`. A new floor is stated beside them: main,
a protected branch, and a spec branch are never rewritten by any tier
(REQ-F1.5). bootstrap D-26 gains a second scoped `Superseded-by: human-gates
D-2` pointer; its body is untouched.

**Alternatives considered:**
- Keep the list as bootstrap wrote it and only add knobs beside it. Rejected
  because: a list with no stated test cannot be extended honestly; the next
  act will be argued from era again.
- Make every reserved act a knob, merge included, with no floor. Rejected
  because: the merge is the approval act under `human` and no research source
  lets an agent decide ad hoc to merge; the test is what keeps the floor
  from being a taste.

**Chosen because:** the test reproduces every decision the repo already
made (kickoff-lifecycle D-6, merge-currency-guard D-9, the 2026-09-02
sign-off decision) and explains each one, which a list by fiat did not.

**Superseded-by: D-19** (2026-11-05) — scoped to the release publish as a
per-release human gate: an enabled release class discharges it in advance.

### D-3: Sign-off is the approval act; the marker is a trailer  (C, obs:77e452b4; issue planwright#384)

**Decision:** The human signs off a Needs-sign-off finding by the approval
act that lets the PR merge — the merge under `merge_policy: human`, enabling
auto-merge (or an approving review with it enabled) under `on-approval` —
never by the flip. The commit carries `Planwright-Sign-Off: PS-<n>` as a git
trailer stamped through the trailer helper, with `PS-<n>` written once and
never recomputed; the checklist regenerates from
`git log --format='%(trailers:key=Planwright-Sign-Off,valueonly)'` over
`base..head`, so a revert commit, which carries no trailer, is never counted
as a new item, and the reverted original is dropped by pairing git's own
`This reverts commit <sha>` body line to the trailered commit, as the
regeneration already does today; a `Planwright-Sign-Off-Rejected: PS-<n>`
trailer on a later commit removes an item the same way, which is how one
finding of a shared commit or a `resolve` resolution is rejected without a
whole revert. A range that cannot be resolved fails the regeneration loudly
rather than rendering an empty checklist, and id allocation refuses over it.
`--marker subject` is
retired; `--marker title` is kept one release, broadened, and its removal is
a gated deferral. Handoffs print trailered SHAs and the trailer-aware log
command. Migration is one doctrine line.

**Alternatives considered:**
- `approved-if-merged` as the marker text. Rejected because: still a status
  claim, and an admin or bot merge would make mainline assert an approval
  nobody performed.
- Keep the subject suffix and add warnings. Rejected because: the leak onto
  mainline under merge-commit repos and the revert double-count are defects
  of the carrier, not of its wording.
- Trailer plus a subject suffix for `--oneline` legibility. Rejected
  because: it reintroduces the mainline leak; the SHA printout at handoff
  is the mitigation.

**Chosen because:** carried operator decisions; the trailer has in-repo
precedent (`Planwright-Task`), a parser instead of a grep, and immutable
ids.

### D-4: `ready_flip_policy` — two values, `unit-owner` by default, worker-only  (N, `customization-boundary`)

**Decision:** `ready_flip_policy` resolves through `config-get.sh` and the
shared knob resolver with values `human` and `unit-owner`; the shipped
default is `unit-owner`. Under `unit-owner` the skill that owns the unit's
branch (`/execute-task`'s convergence run, or the review skill it delegates
the terminal step to; a standalone review-skill run never flips) flips its
own PR once D-5 holds; the tower profile, which the orchestrator tier runs
under, keeps its flip deny. An attended session with no tier profile is
outside the policy guard's jurisdiction for the flip: the ready-guard stays
its floor, and that is where `/spec-kickoff`'s spec-PR flip runs.
`mark_spec_pr_ready_on_kickoff` stays a separate knob for the spec PR and
keeps its default. The value is named for the actor that can act
(`unit-owner`, not `agent`), since two of three tiers can never flip.
**Declared departure:** customization-boundary asks a core knob to preserve
today's behaviour by default; this knob does not, because the prior default
was an era artifact the repo had already ruled a preference
(merge-currency-guard D-9) and the operator asked for the change (issue
planwright#379). The departure is recorded here, carried as a
`BREAKING CHANGE:` footer on the commit that lands the knob so the release
tooling renders it, and was the first fork the kickoff reconfirmed.

**Alternatives considered:**
- Default `human`, opt in to `unit-owner`. Rejected because: the operator's
  stated intent and the #379 verdict; every adopter running a fleet hits the
  same bottleneck, and one line in an overlay restores the old posture.
- A `when-no-pending-sign-off` middle value. Rejected because: once the
  flip approves nothing (D-3) the carve-out has no content.
- Let the tower or orchestrator flip too. Rejected because: neither owns a
  task branch, and the preconditions are computed where the work happened; a
  worker that dies after converging is re-dispatched, and the re-run flips.

**Chosen because:** the operator chose it; the flip is reversible
(`--undo` exists) and approves nothing, so it fails the gate test on both
arms.

### D-5: Flip preconditions compose existing gates and leave a PR record  (N, `decision-domains` existing-seam reuse)

**Decision:** A `unit-owner` flip fires only after the unit's draft PR exists
(the helper is called from `/execute-task` after its PR-creation step, never
as the convergence terminal step, which precedes the PR) and only when, on
the head that results once the helper has reconciled and pushed the unit's
Awaiting-input section: the ready-guard defers (currency and mergeability,
the fail-closed floor as shipped); the head SHA's check rollup is a positive
green within a bounded wait, reusing the `kickoff_ready_ci_wait` mechanics
under a sibling knob `ready_flip_ci_wait` with the same default; the review
loop's handoff record names that head (the record gains a head-SHA line if
it lacks one), where a commit touching only the spec's `tasks.md`
Awaiting-input section does not count as moving the reviewed head; and no
live Awaiting-input segment for the unit exists other than the helper's own
parking lead, read from both the unit checkout and the fetched base ref so
a human park on main is seen without waiting for a base sync. One helper
(`scripts/ready-flip.sh`) evaluates the predicates deterministically, writes
a PR comment naming the policy value, the head SHA, and each predicate's
evidence, and only then issues the flip through the surface the ready-guard
intercepts. The record is a claim of intent: a flip call that fails after it
is written parks and appends a follow-up comment naming the failure. Any
precondition failure leaves the PR draft and parks the pending flip under
`## Awaiting input` naming the failed predicate, the same re-entry
`/spec-kickoff` uses. The park is a segment opening with the fixed lead
`pending ready-flip:`, which every Awaiting-input predicate (here and in
D-6's class) ignores segment-wise, so a bullet carrying any other live
segment (a `halt` park, a human question) still blocks; it is one
read-modify-write committed in one commit on the unit branch and pushed,
idempotent per lead, composing with any bullet the base already carries for
the unit (the format allows one reference bullet per task); a park that
cannot be written leaves the tree clean and is named in the handoff. The
next passing run removes only its own segment, reconciling and pushing
before it pins the head it evaluates, so the flip never lands on a head the
predicates did not see. With no PR or no host CLI the helper skips cleanly
and says so in the handoff; a transient host failure is retried within the
bounded wait before it counts as a failed precondition.

**Alternatives considered:**
- Let the skill judge readiness from its own transcript. Rejected because:
  an instruction an LLM follows can be pencil-whipped; a comparator cannot.
- Skip the PR record. Rejected because: the flip is now performed by a party
  other than the human who will merge, and the record is what lets the human
  see why the PR is in front of them.
- A new currency check. Rejected because: the ready-guard already is one and
  is flipper-agnostic by design.
- Park in the PR comment only, keeping `## Awaiting input` for human
  questions. Rejected because: the orchestrator's reconcile reads the
  section, not PR comments, and the `/spec-kickoff` re-entry parallel is
  what makes the park legible.

**Chosen because:** every predicate already exists as a shipped, tested
mechanism; the helper only sequences them.

### D-6: `merge_policy` — a tiered knob whose default keeps today's posture; the merge strategy  (N, research)

**Decision:** `merge_policy` takes `human`, `on-approval`, and `policy-class`,
default `human`; a malformed repo-tracked value fails the resolver and every
reader denies, a malformed adopter or machine-local value or an unresolvable
one degrades to `human`. Under `human` a person authorizes and executes the
PR merge. Under `on-approval` the person's act is enabling GitHub auto-merge
(or, with a detected identity split per D-14, an approving review with
auto-merge enabled); GitHub executes when required checks pass; planwright
builds no execution path and agent sessions stay denied every PR-merge
spelling. Under `policy-class` a deterministic evaluator
(`scripts/merge-class.sh`) admits a PR only when every predicate holds: no
`Planwright-Sign-Off` trailer in `base..head`, no changed path in the
hard-disqualifier zone (a core path-glob list no layer can shrink,
planwright's own enforcement surface, plus `merge_class_exclude_paths`), no
live Awaiting-input segment other than a parking lead, read from the fetched
base ref, the D-5 preconditions on the head (evaluated once and handed with
their SHA to the flip helper, so the bounded CI wait runs once), and the
adopter's bounds (`merge_class_max_lines`, `merge_class_exclude_paths`); an
admitted PR gets a PR comment naming each predicate's evidence and is merged
through one helper, `scripts/merge-admitted.sh`; anything else falls to
`on-approval`, writing its reason as a PR comment. The helper runs in the
worker tier, called by the skill owning the unit's branch as the terminal
step after its own ready-flip (D-4's worker-only rule holds; the tower
profile stays denied), and re-resolves the policy itself, failing closed, as
its own last line. It flips an admitted draft PR ready itself through the
ready-flip helper, whatever `ready_flip_policy` says, because the class
predicates already include every flip precondition and the flip approves
nothing (D-3). The strategy resolves from `merge_class_strategy`: the default
`sole-allowed` means the single merge method the host allows (the host
exposes no repository-level default method, so no value claims one); an
explicit `squash`, `merge`, or `rebase` is required where the host allows
several. Several allowed under `sole-allowed`, a named method the host
disallows, or a failed host query each fall to `on-approval` naming the
reason rather than guessing. Immediately before the merge call the helper
re-confirms the head SHA and the base ref OID and re-reads the
Awaiting-input predicate, the same mid-wait head-movement rule the kickoff
CI gate applies, so a commit, a base move, or a human park landing between
predicate evaluation and the merge refuses rather than merging under a
record that names another state. The record is a claim of intent: a merge
call that fails after it is written appends a follow-up comment and parks.

**Alternatives considered:**
- Merge stays permanent with no knob. Rejected because: the operator asked
  for the three shapes, and each is an established practice (merge queues,
  dependency bots, risk-tiered agent policies).
- `on-approval` executed by a planwright helper watching for a review.
  Rejected because: under a shared identity the helper cannot tell a human
  approval from one the agent could post, and GitHub already executes
  auto-merge.
- Let the agent classify risk with a model. Rejected because: the one
  production report found (Ona) bars engineers from self-classifying and
  uses mechanical criteria; a model in the path is the same self-classification.
- Read the hard-disqualifier zone from the prose categories in
  `doctrine/finding-categorization.md`. Rejected because: the categories
  name no paths, and a deterministic evaluator needs globs; the core list is
  the mechanical form of those categories for this repository's surface.

**Chosen because:** the default changes nothing; each value maps to a shape
mature systems converged on; the class can never contain a sign-off item, so
the approval gate survives every value.

### D-7: A worker merges its base into its own branch; conflicts are a knob  (N)

Amended at Amendment 6, 2026-11-25: D-28 admits a clean base merge and its push on the one spec branch a launch record names; the exclusion of spec branches below stands for every other case.

**Decision:** The allowance is the act "merge the PR base into the branch
this session owns" (the base being the PR's base branch, or the branch the
worktree was created from before a PR exists), governed by
`worker_base_merge` (`allow` by default, `deny`) and enforced across
`git merge`, `git pull`, and the helper. `converge-sync-main.sh` remains the
sanctioned path and gains a `resolve` mode; the worker profile drops its
blanket `git merge` deny in favour of a deny-emitting check that refuses any
merge whose current branch is not the session's unit branch or whose source
is not the PR base. `worker_merge_conflict_policy` defaults to `halt`
(abort, clean tree, park under `## Awaiting input` with the paths);
`resolve` lets the worker commit the resolution and flag the commit in the
PR body, stamping it with the sign-off trailer (D-3) because a resolution is
agent judgement awaiting the approval act: the checklist then lists it and
the merge class never admits it; its rejection recipe is a re-run of the
sync under `halt` whose hand resolution carries the item's rejected trailer,
because reverting a merge resolution restores the conflict. The sync's other
failure exits each get an arm: a dirty tree, a failed fetch, or a failed
merge parks the unit naming the failure class with the tree as the sync
left it; an abort that itself fails writes no park (the tree is not clean,
and a park commit over it would wedge the unit) and names hand repair in
the handoff. The tower profile, which the orchestrator tier runs under,
keeps its deny; the local-main fast-forward stays the only sanctioned
local-main mutation.

**Alternatives considered:**
- Keep the deny and route every sync through the tower. Rejected because:
  two observations show it failing under load, and `git pull` already
  bypasses the deny.
- Allow any `git merge` to workers. Rejected because: the act is scoped to
  the owned branch; a merge into main or a sibling branch is exactly what
  the floor exists to stop.
- An always-on allowance with no knob. Rejected because: REQ-A1.2 makes it
  a policy with a core default an adopter may change, and a fleet that wants
  every sync routed through a human has no other switch.

**Chosen because:** plain merge creates commits and rewrites nothing, so it
never met the gate test; the scoping keeps the floor.

**Superseded-by: D-28** (2026-11-25) — scoped to the spec-branch exclusion: a
worker whose launch record names a spec branch may merge the PR base into
that one branch and push only clean merges.

### D-8: Rewrite allowances — never-pushed local commits; force-push only on request  (N)

**Decision:** Amend, squash, fixup, and rebase are allowed to a worker under
`unpushed_rewrite` (`allow` by default, `deny`) for commits no
remote-tracking ref contains, on its own unit branch (a spec branch is no
session's unit branch, so its unpushed commits stay append-only). Before
allowing, the guard refreshes the branch's upstream tracking ref and
evaluates `git branch -r --contains <sha>`, refusing when the refresh fails,
when no upstream is configured, or when any remote-tracking ref contains
the commit: a stale tracking ref would otherwise read a pushed commit as
never-pushed and allow, which is why the refresh precedes the read rather
than the read being trusted as local state. A force-push is performed only
by the tower, only on an explicit operator request in the same turn, after
a confirmation that names the remote commits the push drops (conforming to
`check-confirmation.sh`), never to main, a protected branch, or a spec
branch, and never from a standing decision. The commit-range lint failure is
the named reason for that path, and the skill whose gate reports it names
the path in its handoff. The secret purge stays human-run; the tower may
prepare the command and rotation checklist.

**Alternatives considered:**
- Keep the full prohibition. Rejected because: a never-pushed commit is
  irreversible for nobody, and a pushed bad subject currently fails CI with
  no sanctioned repair.
- Let workers force-push their own branch. Rejected because: a pushed commit
  may already be reviewed, cited, or checked out elsewhere; the operator's
  stance is tower-on-request only.
- Trust the local remote-tracking ref without a refresh. Rejected because:
  under per-tower checkouts a branch pushed from another clone leaves this
  clone's ref behind, and the error then runs toward allowing.

**Chosen because:** the gate test draws the line at "irreversible for other
people", which is the push, not the commit.

**Superseded-by: D-27** (2026-11-20) — scoped to the pushed-commit
append-only rule and the tower-only force-push: a launched worker may
reshape and publish a leased rewrite of its own unit branch while its PR
is a draft, under `draft_rewrite`, off by default. The never-pushed
reshape, the tower path, and the human-run purge stand.

### D-9: Enforcement derives from the resolved policy; one spelling list; the protected set  (N)

Amended at Amendment 6, 2026-11-25: the worker profile's plain-push denies of a spec branch become guard-only for the one branch a record names, D-28.

**Decision:** Acts no value can permit stay in the deny profiles as the
floor where a profile can express them (merge or rewrite of main, `master`,
a protected or spec branch on every spelling; the direct PR-merge spellings;
force-push; the MCP names), the shipped profiles gaining the `master` and
`planwright/*/spec` globs they lack today. The floor entries a profile
cannot express (an agent PR merge outside `policy-class`; a rewrite of a
pushed commit outside D-8's tower path) are guard-only, and the sanctioned
helpers behind them re-resolve the policy and fail closed internally; so are
the `gh api` spellings of the floor acts, pinned by the policy-guard suite. Acts a
policy can permit leave the profile deny lists for the tiers the policy can
grant them to, and a deny-emitting **policy guard** (`scripts/policy-guard.sh`,
the ready-guard's sibling in modality) enforces the resolved value at
PreToolUse: it classifies the intercepted command before reading any knob,
defers with no read outside its jurisdiction, reads only the knob the
matched act needs through the shared resolver, deterministically and within
a wall-clock bound, and denies on any read failure. The guard learns the
session's tier from the settings profile the session runs under; an
attended session with no tier profile is outside its jurisdiction, and the
ready-guard remains that session's floor. The protected set the floor names
is a core floor (`main`, `master`, the `planwright/*/spec` pattern) that no
overlay layer can shrink, plus the additions a `protected_branches` knob
carries as a space-separated single-line value (the config model is flat
`key: value`; a YAML list is malformed there), glob-matched against the
branch name with `refs/heads/` stripped, as the tower queue normalizes
today, `*` never spanning `/`; a malformed value at any layer is a read
failure and the guard denies the act. A host-ruleset query per call would
put a network round-trip inside the guard's bound, so the host's own rules
stay a second, server-side layer rather than the guard's source. One fixture
file (`tests/fixtures/reserved-control-spellings`) lists every
reserved-control spelling with its act, tier, policy value, and expected
verdict per copy (deny, defer, or outside that copy's jurisdiction; floor
lines deny from every copy in jurisdiction and from both profiles; policy
lines deny or defer as the resolved value dictates), and one test drives it
through the tower queue's reserved-control check, the ready-guard, both
command guards, both profiles, and the policy guard. The kickoff profile
joins them as a third profile with one tier-scoped floor exception (D-18,
REQ-G1.10). Every script this
bundle adds sources `scripts/echo-safety.sh` and validates identifiers
before use.

The policy guard also reads `gh api`. A profile glob sees command text, not
the request: it cannot read a query from a file, stdin, or a variable, and a
text match on a mutation name is both evadable and refuses a reply that
merely mentions one, so the profiles keep `gh api` writes at the permission
prompt by operator decision and the guard is the refusing layer.

- **Classified acts.** The flip, its undo, a PR merge (including enabling
  auto-merge and enqueueing), a base merge, and a forced ref update deny at
  every tier under every value with no knob read; a protected-ref write
  reads only `protected_branches`. A policy that permits one of these acts
  permits a spelling whose predicates a guard can check: a `gh api` flip
  names its PR by an opaque node id and the ready-guard never reads it, so
  admitting one would skip the currency check `gh pr ready` gets.
- **Readable.** The command is a simple command whose verb is `gh api`,
  after the ready-guard's prefix handling (`VAR=value`, `command`, `exec`);
  every flag parses in each spelling gh accepts (attached and `=`-joined
  values, bundled short flags with a value-taking flag ending the bundle,
  a repeated flag's last value winning, the method case-insensitive), the
  walk reusing the worker command guard's `gh api` flag handling; and the
  endpoint, the method, and every field value are literal: free of shell
  expansion, command substitution, ANSI-C quoting, a backslash escape or
  `$` outside single quotes, and an unquoted glob or brace character. gh's
  `{owner}` and `{repo}` placeholders are literal; `{branch}` in a `query`
  field or a protected-ref target is not. A field gives the request an
  implied POST.
- **Matching.** Mutation names match case-sensitively as substrings of the
  quote-removed text of every field, whatever the endpoint, so an alias, a
  fragment, a concatenated quote, or a name inside a string or comment
  classifies (failing closed). REST paths match after stripping the
  scheme, host, `/api/v3`, a leading slash, the query string, and the
  fragment; a literal path carrying `%`, `..`, or `//` is unreadable;
  `pulls/<segment>/merge` matches whatever the segment.
- **Boundaries.** An attended session with no tier profile is outside the
  guard's jurisdiction and meets a `gh api` write only at the permission
  prompt. A helper's own GitHub calls run below the hook, so the guard
  recognises a helper by its invocation; a skill never issues a helper's
  `gh api` call itself. The ready-guard's accepted residual for these
  forms (merge-currency-guard REQ-C1.10) stands; in a tier session the
  policy guard covers them. The review skills' readable thread and reviewer
  writes are not refused, and still reach the prompt.
- **Deny messages and drift.** Each deny names its remedy: the `gh pr`
  spelling or helper for a classified act, a literal inline form for an
  unreadable one. The grammar was taken from gh 2.96.0's `gh api --help`;
  a gh upgrade that adds a request-shaping flag is re-checked against it,
  and an unknown flag is unreadable meanwhile.

*(Amended at kickoff amendment 2026-10-01: the `gh api` spellings.)*

**Alternatives considered:**
- Generate the profiles from the policy at dispatch. Rejected because: a
  profile is read once at launch and cannot follow a knob that changes
  mid-session; the guard can.
- Merge the guard implementations into one script. Rejected because: they
  differ in modality (allow-only versus deny-emitting) and each has its own
  adversarial suite; one fixture list is what the observation asked for.
- Read every knob on every guarded call. Rejected because: the resolver
  costs tens of milliseconds per knob and the guard sits on every Bash call;
  the ready-guard's jurisdiction-first rule already answers this.
- Deny every non-GET `gh api` call. Rejected because: `gh api graphql`
  always sends a POST, so the review skills' thread resolutions would be
  refused under a tier profile.
- Give a `gh api` flip the verdict `ready_flip_policy` gives `gh pr ready`.
  Rejected because: the ready-guard never reads `gh api`, so under
  `unit-owner` a worker would flip with no currency or CI check.
- Add literal-name `gh api` denies to the profiles. Rejected because: a
  text match is evadable and refuses harmless mentions, and the operator
  kept `gh api` writes at the prompt.
- Accept wrapped forms (`bash -c`, `env gh`, `xargs gh`) as residuals, as
  the ready-guard does. Rejected because: denying on raw-text evidence is
  cheap and fails closed.

**Chosen because:** deny precedence means a profile can never be the
policy-following layer, and worker-permission-ergonomics D-1 already makes
the profile the floor and the hook the refinement.

**Superseded-by: D-27** (2026-11-20) — scoped to the guard-only rewrite
entry: a rewrite of a pushed commit outside the tower path and D-27's
draft-branch reshape and push, and a worker's deletion of its own unit
branch.

### D-10: One doctrine source, three rule kinds, retired phrasings purged  (N)

**Decision:** `doctrine/human-gates.md` states the gate test, the list, and
each rule's kind (human gate / policy with knob and default / composition
contract with owner). Every skill invariant section is rewritten to cite it,
split by kind, word-neutral or net-negative under `check-instructions.sh`.
Every doc surface restates by citation, and every doctrine doc, doc, or
script header that states the flip as the review gate, an unconditional
never, or a citation of the superseded bootstrap rules is rewritten (the
Done-when grep is the enumeration, never a list in this decision). Retired
phrasings are screened two ways: short phrases enter the purged-identifier
seed (hashes only, no readable enumeration; a frozen record carrying the
phrase verbatim is checked before seeding, since the scan is tree-wide),
and sentence-length phrasings are refused by a dedicated grep screen over
`doctrine/`, `skills/`, and `docs/` that excludes the historical surfaces.

**Alternatives considered:**
- Keep per-skill lists and sync them by review. Rejected because: that is
  the state in which every surface restating the list diverges from the
  others.
- A new checker that diffs prose against doctrine. Rejected because: the
  purged-identifier screen already refuses short retired phrases, a
  scoped grep screen covers the sentence-length ones, and the
  doctrine-index check already pins the doc's presence.

**Chosen because:** one source plus a mechanical screen against regression
is cheaper than a prose checker and is what the repo already does for other
retired vocabulary.

### D-11: The reviewer-request side effect is verified, then corrected narrowly  (N)

**Decision:** Before any fix, the mechanism (requesting a reviewer on a
draft PR un-drafting it) is verified against gh and GitHub documentation
and a live probe on a scratch PR. Whichever holds, planwright's own
review-request surfaces verify the draft state after the request and, if
un-drafted, re-draft through a helper that is the only sanctioned
`gh pr ready --undo` spelling for an agent; the guards allow that helper
and refuse every other undo spelling.

**Alternatives considered:**
- Switch to the REST transport on the assumption it lacks the side effect.
  Rejected because: unverified; the observation itself says so.
- Allow `--undo` generally. Rejected because: an un-flip is a status change
  on a surface a human may be watching; the narrow helper keeps it an
  auditable corrective.

**Chosen because:** research before mechanism; the corrective is the
smallest allowance that closes the silent bypass.

**Superseded-by: D-29** (2026-12-30) — in part: the corrective helper is no
longer the only sanctioned re-draft; a second helper covers a session's own
pull requests. The refusal of a general `--undo` stands.

### D-12: One commit per finding yields to green commits  (N)

**Decision:** Where Needs-sign-off findings are not file-isolable or share a
regression test, one commit carrying every affected finding's trailer is
conforming; the checklist discloses the shared commit and gives a per-item
rejection recipe: a partial revert commit carrying that item's
`Planwright-Sign-Off-Rejected` trailer (D-3), since a plain revert of a
shared commit cannot name one finding. Where findings are isolable, one
commit each remains the rule.

**Alternatives considered:**
- Split anyway and accept red intermediate commits. Rejected because: it
  trades a reviewer convenience for a broken bisect.

**Chosen because:** the observation resolved it this way live and disclosed
rather than hid it; the rule only names what happened.

### D-13: Approval semantics stated at the point of use; attended runs apply then review  (N)

**Decision:** The generated pending-sign-off section states which act
approves its items and that rejection is a revert before that act; the
checkbox is dropped or relabelled so it does not read as the control. The
attended path of each gate-wired skill states the apply-then-review default
in the same words as the unattended path.

**Alternatives considered:**
- Leave the semantics in gate-wiring only. Rejected because: the repo author
  could not tell whether to approve their own items; doctrine nobody has
  open is not a point of use.

**Chosen because:** both observations name the fix; it is prose only and
lands inside surfaces the bundle already rewrites.

### D-14: Agent identity — detected and recommended, never required  (N, research)

**Decision:** Every policy value works under a shared GitHub identity
through client-side enforcement. planwright detects, at the point a policy
acts, whether the agent session's login differs from the PR author's; when
it does, the docs' recommended setup (a GitHub App on an organisation repo,
a machine user on a personal one) is in effect and an approving review by
the human counts as the `on-approval` act, self-approval being impossible
server-side. The docs recommend the split and say why; no value refuses to
run without it.

**Alternatives considered:**
- Require a distinct identity for the agentic values. Rejected because: on a
  personal repo a GitHub App cannot open PRs and a machine user costs a
  second credential; the operator's own repo runs agents under their login.
- Ignore identity. Rejected because: a detected split gives a
  server-verified approval path at no cost, and the docs would otherwise
  leave adopters to rediscover the self-approval rule.

**Chosen because:** capability in core, value in overlay; the split is the
better posture and the shared identity is the common one.

### D-15: The class admits task branches only; release PRs never  (N, planwright#506 review decisions)

**Decision:** Beside D-6's predicates, `scripts/merge-class.sh` admits a PR
only when its head branch is a task branch
(`planwright/<spec>/task-<id-or-ids>`) and its head repository is the base
repository. Every other PR (a release PR, a dependency-bot PR, a flight
branch, a human's own branch, a fork carrying a task-shaped name) takes
D-6's ordinary fall-through to `on-approval`, so the release approval is
always a human approval act (a merge, or enabling auto-merge) and never a
class admission. The set is fixed and no knob widens it: only
`/execute-task`, the skill owning a task branch, calls the merge helper
(D-6), so a wider set could never be evaluated. D-6's sign-off predicate is
a raw scan: a `Planwright-Sign-Off` trailer or a D-16 legacy suffix anywhere
in `base..head` refuses the PR, reverted or not. The doctrine passages
describing the release approval state the rule; autopilot-reflex D-5 and
REQ-C1.4, which state it as an unrefined human merge, are pointed through
D-17.

**Alternatives considered:**
- An adopter-extendable allowlist with an unshrinkable release-marker
  denylist, admitting dependency-bot PRs on opt-in. Rejected because:
  nothing calls the helper for a PR no planwright skill owns, a specless PR
  has no review record or Awaiting-input segment for the predicates to
  read, and most dependency bumps touch a lockfile in the core zone anyway;
  a caller for them is a separate design.
- A denylist by PR author (bot accounts). Rejected because: author
  reporting varies by host and token, and a release tool opening PRs under
  a human or PAT identity would slip through.
- Release PRs always need a human-pressed merge, auto-merge not counting.
  Rejected because: it adds a second fall-through path to specify and test,
  and enabling auto-merge is already a per-PR human act in the host's UI.
- The sign-off predicate reads the regenerated checklist's live items.
  Rejected because: the class decision would rest on revert pairing and
  Task 9 would depend on Task 2's parser; a PR with a reverted item falling
  to `on-approval` is the fail-closed cost.

**Chosen because:** the allowlist excludes every PR planwright does not own
without naming it, so an adopter's release tool is covered with nothing to
configure or misconfigure; the fixed set is exactly the set the helper can
reach.

**Superseded-by: D-20** (2026-11-05) — non-task PRs may merge through an
enabled automatic merge class, with mission control as the caller the
rejected allowlist lacked.

### D-16: A legacy suffixed commit takes its id from its own hash  (N, planwright#506 review decisions)

**Decision:** A commit whose subject ends with a space and
`[pending-sign-off]` and
that carries no trailer renders in the checklist as `PS-legacy-<sha7>`, the
first seven hex characters of its full hash (never `%h`, which grows with
the repository). The id never depends on commit order and sits outside the
`PS-<n>` sequence, so D-3's write-once rule holds and allocation never
collides with it; two legacy commits in one range sharing the prefix fail
the regeneration with a named error rather than guess. "Legacy" names the
form, not the age: a suffixed commit written while gate-wiring still
permits the suffix is a legacy item too. A revert commit is never an item
and drops the item it reverts, as D-3's pairing does; a later
`Planwright-Sign-Off-Rejected: PS-legacy-<sha7>` trailer, matched exactly,
drops it too, and the trailer helper stamps that value as well as
`PS-<n>`. The id lasts as long as the commit does: an unpushed rewrite
(D-8) happens before any rejection names it, and the operator-requested
rewrite of pushed history names in its handoff any legacy item whose id it
changed, so a rejection is re-stamped. This is D-3's migration line made
operable, still with no history rewritten and no branch swept. The class
evaluator counts the suffix raw (D-15).

**Alternatives considered:**
- Render legacy items with no id, rejectable only by revert. Rejected
  because: one finding of a shared legacy commit could not be rejected
  alone.
- Allocate the next free `PS-<n>`. Rejected because: the id would be
  computed at regeneration from commit order, which D-3's write-once rule
  forbids.
- Key the id to `git patch-id`. Rejected because: stable across a clean
  rebase but not across a conflict resolution, and a second hash to explain
  for a transitional form.

**Chosen because:** order-independent, rejectable per item, and no history
rewrite, which D-3's one-line migration promised.

### D-17: Supersede pointers into other bundles, settled by survey; a live bundle waits for its own amendment  (N, planwright#506 review decisions)

**Decision:** Task 12's sweep points every REQ or D record in another
bundle that still states a rule this bundle changes, body unedited, in the
forms Task 1 used: `**Superseded-by: REQ-<id> (human-gates)** (<date>)` on a
requirement and `**Superseded-by: human-gates D-<n>** (<date>)` on a
decision, scoped to the changed clause where only part changes, with a
dated changelog entry per pointed bundle. Which records qualify is a
judgement of meaning a grep cannot make, so the sweep's first deliverable
is a survey table in its PR (record, replacing id, full or scoped, live or
Done) that review checks; `tasks.md` lists the records known at this
amendment as a starting set, not the enumeration. A pointer is anchored
content, so into a bundle whose derived status is Ready or Active when the
sweep runs it does not land: the sweep records a gated bullet under this
bundle's `## Deferred` naming the pointer lines and the amendment to run on
that bundle. `## Awaiting input` takes task-keyed bullets only, and one
there would park the sweep itself.

**Alternatives considered:**
- Land every pointer and let the live bundle's dispatch stay blocked until
  its amendment. Rejected because: work on that bundle would stall on a
  stale anchor nobody scheduled.
- Amend each live bundle in a separate kickoff now. Rejected because: a
  kickoff per bundle for a few pointer lines, and a bundle may be Done by
  the time the sweep runs, when its pointers land for free.
- Pin the full record list in this bundle now. Rejected because: it goes
  stale if bundles change before the sweep, and the judgement is better
  checked at PR review against the records as they then stand.
- A grep as the enumeration. Rejected because: the retired-phrase regex over
  `specs/` matches archive, alternative, and changelog text as readily as
  live rules, and misses records worded differently.

**Chosen because:** the record converges without any surprise dispatch
block; a worker never performs a kickoff, which is a human gate.

### D-18: A relayed kickoff session publishes only its own spec branch  (C, mission-control D-36)

**Decision:** Under the gate test, a plain push of a spec branch is not a
human gate: it appends to history, ships nothing, and approves nothing,
which is why pushing an owned unit branch is already a composition
contract. The spec-branch push becomes a composition contract too, owned
by `/spec-kickoff`. The kickoff's
sign-off before the push stays a human gate, as does rewriting a spec branch
(REQ-F1.5). The protected set is not shrunk: `planwright/*/spec` stays in
the core floor, and the policy guard admits one exception for one tier.
A session running under the kickoff profile may plain-push the single spec
branch its launch record names, open that branch's PR as a draft, and flip
it under `mark_spec_pr_ready_on_kickoff`, all in the repository its spec
root's posture names, reached through a configured remote, never a URL or
a fork. Everything else stays denied: a force push, a deletion, a rewrite,
any other branch in any refspec position, a tag, a non-draft PR, the flip
of another PR or with the knob off, and every push when the record is
missing, unreadable, names no conforming branch, or belongs to another
session. The record is trusted only because the session cannot write it by
any tool, and it is bound to one session and removed at its retirement, so
a relaunch or a concurrent kickoff never inherits another's admission.
Since a profile deny cannot be narrowed by an allow, the kickoff profile
drops the worker profile's denies of a plain push to a spec branch, keeping
the deletion spellings it can still express. For that tier only, that push
moves from the profile floor to the guard, as the floor entries a profile
cannot express already have (REQ-G1.3), and the cross-copy fixture's floor
lines gain the one tier-scoped exception (REQ-G1.10). Every other tier
keeps the profile deny. The launcher kind, the profile, the record, and the guard code belong
to mission-control D-36. This bundle states only the floor they must meet.

**Alternatives considered:**
- Remove `planwright/*/spec` from the core floor. Rejected because: it
  would widen the push for every tier, and REQ-F1.5's rewrite floor names
  the same pattern.
- Let a `protected_branches` value subtract the pattern. Rejected because:
  the knob only adds, by design, so no layer can shrink the floor.
- Launch the relayed kickoff with no tier profile, as an attended kickoff
  runs. Rejected because: a launched session outside the guard's
  jurisdiction would have no floor at all, which is wider than one branch.
- Mission control or the operator pushes the result. Rejected because:
  mission control runs no git mutation, and the operator would take a manual
  step for every kickoff (mission-control D-36).

**Chosen because:** the operator chose the kickoff profile on 2026-11-04.
It widens one session by the one branch it was launched to publish, and
leaves every human gate where the gate test puts it.

### D-19: Altitude — the unattended-work rule is a class test in doctrine, and enabling a class is the standing authorization  (N, the operator's unattended-work request)

**Decision:** The operator's rule ("act automatically wherever the act is
verified and reversible; stop only where it could cause harm") is a pinned
altitude claim, so it lands first as doctrine: a class test in
`doctrine/human-gates.md` that a class of PRs must pass before it may be
enabled (REQ-A1.7), then as capability (opt-in knobs, D-20), then as
mechanism (the evaluator and helper). The test has four arms: membership by
mechanical predicates, every predicate verifiable on the current head at
merge time, undo by one revert PR with nothing outside the repository
changed, and no harm outside the maintainers if a wrong admission stands
until noticed. D-2's test is not loosened: authorizing a merge stays a
human gate, discharged once per class by the human enabling it rather than
per PR, which is what the operator's "pre-approvals" names. The one class
that fails the third and fourth arms by construction, the release (its
publish ships to adopters and cannot be retracted, only rolled forward),
is admitted only through the test's named-outward-effect clause: the
operator accepts the publish at a kickoff, and the class still demands the
release tool's own PR shape and the armed publish's pre-validation. D-2's
release-publish clause gains a scoped pointer here. The test is the bar,
never a permission: an act it does not name (a spec PR, a sign-off, a
protected push, a force push, a branch deletion, a message to a person)
stays where D-2 and REQ-A1.8 put it.

**Alternatives considered:**
- A blanket "auto-merge when green" policy. Rejected because: the operator
  asked to stop wherever harm is possible, and green CI says nothing about
  a change to the guards, a secret allowlist, or a sign-off item.
- Treat the release as failing the test and leave it human. Rejected
  because: the operator named releases as a first class; the honest form
  is to name the outward effect and have the operator accept it, rather
  than pretend a published tag is revertible.
- Write the classes as mechanism only, with no doctrine row. Rejected
  because: the next class would be argued from taste; the test is what lets
  a later kickoff say no.

**Chosen because:** it is D-1's altitude ladder applied again, and it keeps
D-2's two arms intact by moving where the authorization happens, not
whether a human gives it.

### D-20: Core-defined classes behind one opt-in knob, merged by one helper; mission control is the caller  (N, `customization-boundary`)

**Decision:** `auto_merge_classes` is a space-separated single-line list
(the flat config model, as `protected_branches` is) of names core defines:
`release`, `dependency`, `test-only`, `observation-carry`, `bookkeeping`,
`docs-only`, `regeneration`. Default empty. It is read
independently of `merge_policy`, so an operator can enable releases while
task PRs keep `human`. The capability (the classes and their predicates)
is core; the value (which ones a repository turns on, and the narrowing
knobs) is overlay. A layer may narrow a class (fewer authors, extra
exclusions, extra cadence steps) and never widens or defines one, so a
misconfiguration can only admit less. Evaluation extends
`scripts/merge-class.sh` with a per-class mode; the merge runs through
`scripts/merge-admitted.sh` in a class mode, the sole path, which
re-resolves the knobs and the kill switch and fails closed. The caller is
the gap D-15 named: nothing called the helper for a PR no planwright skill
owns. Mission control, which already sweeps every open PR of its program,
is that caller; a unit-owning skill may also call it at its terminal step
for its own task PR. This bundle ships the worker tier's guard admission; mission control's
allowance, profile wiring, its tier's guard admission, and the
amendment of its "never merge" requirement are mission-control's to ship,
routed as a follow-on exactly as D-18 routed the kickoff profile; this
bundle states the floor (only the helper, only while a class is enabled
and the kill switch is off) and no class merge runs from mission control
before the follow-on lands. D-15 is superseded: its rejected allowlist
failed for want of a caller and of predicates for specless PRs, and this
decision supplies both. The REQ-D1.3 zone applies to every class in full,
save one named exception (lockfiles, for the dependency class); the zone
gains, for the classes only, the release tooling, and REQ-I1.3 refuses any
change to the files that configure planwright's merge behaviour as its own
condition, so no class PR can widen the classes or alter what publishes
them.

**Alternatives considered:**
- Adopter-defined classes as config (a glob list plus an author). Rejected
  because: a class must pass a judgement test (REQ-A1.7) a config value
  cannot carry; adopters narrow, a kickoff adds.
- Fold the classes into `merge_policy: policy-class`. Rejected because:
  turning on releases would also admit task PRs, and the two answer
  different questions (task-branch risk versus PR shape).
- Launch a worker per merge rather than mission control calling the
  helper. Rejected because: the helper is deterministic and re-checks
  everything at merge time; a worker adds a session, a worktree, and a
  dispatch latency and no check.
- Edit mission-control REQ-I1.1 in this bundle. Rejected because: it is a
  signed requirement of another live bundle; its own kickoff amends it.

**Chosen because:** opt-in with an empty default changes nothing for any
adopter; one helper keeps one guarded path; the caller exists already.

### D-21: Conditions on the current head, a record before the act, a one-step undo, a kill switch any layer can pull  (N, the operator's unattended-work request)

**Decision:** Every class shares REQ-I1.3's conditions, each evaluated on
the head immediately before the merge and each failing closed: every check
in the rollup completed green (queued, pending, or absent is unmet, so a
release PR whose checks never ran is not admitted, and the untagged-window
check holds class merges as it holds every other), the host's `MERGEABLE`
and `CLEAN`, no required merge queue (an enqueue would void the
kill-switch and base re-reads), the allow-list and zone, the author and the head repository,
the class cadence on that head, the raw sign-off scan, no hold label,
change request, or unresolved thread, no revert PR, the Awaiting-input read
for task branches, and the kill switch; head SHA, base OID, and the kill
switch are re-read right before the call, as REQ-D1.4 already does. Being
behind the base is not a condition. Every approval or similar gate the
repository requires (required approvals, code-owner review, approval of the
last push, required conversation resolution, the allowed merge methods) is
read from the host on the head and must be met; a PR held only by one
waits and is reported to the operator once per head, and nothing planwright
runs approves, dismisses, requests a review from a person, or overrides,
since enabling a class is the operator's authorization of the class, not a
review the repository asks of a person. The record comment is written before
the merge and a machine-local ledger line beside it (the PR comment is the
durable remote record; the ledger is what mission control's panel and a
morning report read without a host query). The undo is `gh pr revert`
(present in the gh the repository pins) wrapped so it opens a draft and
names the original record, and a revert PR is never itself admitted, so
undoing stays a human-merged act. `auto_merge_halt` is the kill switch:
true at any layer stops everything, an unreadable value counts as true,
the only knob where a stricter lower layer cannot be overridden, as
`protected_branches` already adds rather than replaces. Cadence per class
is a core minimum, evidenced by the existing step records naming the
head: the mechanical classes need none beyond their predicates, test-only
and docs-only need the convergence review, which may only refuse. The
test-only class forbids deleting or renaming away a test file, the one way
a test PR lowers coverage while staying green.

**Alternatives considered:**
- Trust GitHub auto-merge with required checks alone. Rejected because:
  the host cannot evaluate the allow-list, the author of every commit, the
  sign-off scan, or the cadence, and enabling it is a per-PR act anyway.
- A kill switch that is just an empty `auto_merge_classes`. Rejected
  because: under last-layer-wins the stop must be written in whichever
  layer currently wins, and an empty value is easy to misread as unset; a
  switch any layer can pull is unambiguous at 3 a.m.
- Check only the PR author. Rejected because: anyone with push access can
  add a commit to a bot's branch, and a commit's git author field is
  free text; every commit must be host-verified, and for the
  identity-bound classes signed by the host itself, which a pushed commit
  cannot fake (GitHub's own guidance checks the PR author; the extra check
  closes the pushed-commit gap).
- Rely on the host's rulesets as a backstop. Rejected because: the
  identity that merges may be one the ruleset lets bypass, as this
  repository's administrator role can, so planwright's own conditions are
  the gate and the host's merge state is one input to them.

**Chosen because:** each condition is a shipped read (the ready-flip
preconditions, the class predicates, the step records); the record and
undo make every merge legible and one step from undone.

### D-22: The dependency class ships as capability; a bot here is a prerequisite decided apart  (N, research)

**Decision:** The `dependency` class admits bot-authored PRs that change
only manifests and lockfiles, every version change a patch or minor update
read from the changed lines (an undeterminable type counts as major and is
refused), with lockfiles as the class's one exception to the zone and CI
workflows never admitted. `auto_merge_dependency_authors` defaults empty,
so the class admits nothing until an operator names their bot. Enabling a
bot in this repository is a prerequisite, not part of this extension:
this repository's dependency surface is the tool pins in `mise.toml`, which
Dependabot does not read and Renovate does, and the action pins in the CI
workflows, which stay in the zone because a CI change rewrites the checks
every class relies on. A bot here therefore means installing Renovate, a
third-party app with write access to the repository, which is the
operator's security decision and a separate flight once taken.

**Alternatives considered:**
- Add a Dependabot config as a task here. Rejected because: it would only
  bump action pins, which the zone excludes, so the class would admit
  nothing it opens.
- Admit action-pin bumps when pinned to a full commit SHA. Rejected
  because: a compromised upstream action at a new SHA runs inside every
  later check; the supply-chain incidents this guards against arrive
  exactly that way.
- Let the bot's own update-type metadata decide. Rejected because: it is
  carried by a third-party action or a title convention, and reading the
  changed lines is deterministic and bot-independent.

**Chosen because:** the class is useful to adopters on its own, and the
repository-specific choice of a bot belongs with the operator.

### D-23: The release class publishes through the armed watcher  (N, autopilot-reflex D-12)

**Decision:** The `release` class admits only the release tool's own PR:
head branch the tool's branch for the base, every commit by a login in
`auto_merge_release_authors` (bots only; default `github-actions[bot]`,
the identity release-please uses under the workflow token), changes
confined to the version file `version_file` names, the changelog, and the
tool's manifest, the version file's diff touching only the version value,
the version valid SemVer, above the latest tag, and untagged. Before
merging, an armed release watcher (`release-arm.sh`) for this PR's head
must have passed its pre-validation, which gains a non-interactive signing
probe: under `require_signed_tags: require` an unattended publish that
cannot sign would merge the release, fail to tag, and hold the
untagged-window lock over every other merge until the operator returns, so
a release that cannot sign unattended is not merged. On the merge the
watcher runs the unchanged `release-publish.sh`, which re-enforces every
gate. Who runs the publish unattended is a relayed release session
(D-26), launched by mission control's follow-on; this bundle requires only
that the watcher be armed and pre-validated for the head being merged. At
the kickoff the operator ruled that a release may go out unattended even
when some of its changes merged with no human act, as long as it is
meaningful and not broken; REQ-I1.9 makes both mechanical (a user-facing
changelog entry; green required checks on the commit to tag and no open
revert of a change it carries).

**Alternatives considered:**
- Merge and let the operator publish later. Rejected because: the
  untagged-window lock would hold every merge until then, the worst of
  both.
- Publish from mission control's own shell. Rejected because: mission
  control runs no git mutation, and the publish fast-forwards local main
  and pushes a tag.

**Chosen because:** the armed watcher already pre-validates and publishes;
the class only adds the merge it was waiting for and a signing probe.

### D-24: Four further classes from the merged-PR survey; three candidates refused  (N, the merged-PR survey)

**Decision:** The survey of recent merged PRs, read against REQ-A1.7,
yields four more classes. `observation-carry`: adds or moves fragments in
the observations accumulator, content unchanged; already merged with no
review and `check:obs` as its gate. `bookkeeping`: removes Awaiting-input
reference bullets whose task derives Completed on the base; the bullets
sit outside the content anchor, so no signed bundle changes meaning.
`docs-only`: adopter-facing documentation, never doctrine, skills, or
agent instruction files, which are behaviour in this framework.
`regeneration`: the base's own named command, run on a clean base
checkout, reproduces the head exactly, covering formatting, lint fixes,
and generated files; the command is read from the base so a PR cannot
choose what verifies it. Refused: secret-scan allowlist changes (a secret
can hide behind one), guard, hook, profile, and workflow changes (the
enforcement surface every class leans on), spec PRs (sign-off), and
performance PRs: the drafted class bounded no paths and checked only the
presence and direction of a figure the PR reports about itself, its truth
left to model reviewers, so membership was not mechanical; the operator
chose at the kickoff to keep speedups manual (REQ-I1.12). Which
classes this repository enables is the operator's multi-select at the
kickoff; core ships all of them off.

**Alternatives considered:**
- Ship only the classes the operator named. Rejected because: the operator
  asked for the survey, and the four pass the same test with mechanical
  predicates.
- A formatting class separate from regeneration. Rejected because: a
  formatter is a regeneration command; one predicate covers both.

**Chosen because:** each recurs in the history, each passes the test with
mechanical predicates, and each stays off until chosen.

### D-25: A relayed drafting session pushes only its own spec branch, and opens nothing  (N, the operator's drafting-push request)

**Decision:** Under the gate test, a drafting session's plain push of its
spec branch is not a human gate for the same reasons D-18 gave for the
kickoff's push, and one more: drafting carries no sign-off, so the push
publishes only an unsigned Draft, which no planwright skill executes until
a kickoff signs it off. It becomes a composition contract owned by
`/spec-draft`, run as a relayed drafting session under the kickoff profile
with a launch record that names the session's kind and one spec branch.
The admission is D-18's narrowed to the push alone: the same remote,
record, binding, and ref rules, and no PR creation or flip, because the
draft PR and its ready flip are the kickoff's publication and a drafting
record must never admit them. The one new hazard is a ready spec PR
already open for the branch, as when an extension follows a signed
kickoff whose PR the operator has not merged yet: a drafting push would
put unsigned content under a PR the operator may merge as signed, so the
skill does not push then and surfaces the PR instead, a check the skill
makes because the guard cannot read PR state. An attended `/spec-draft`
run keeps its contract of committing and never pushing. The drafting kind
and its guard code are mission-control's, routed as D-18's were.

**Alternatives considered:**
- Let the drafting session also open the draft PR. Rejected because: the
  operator asked for a plain push, and a PR before the kickoff invites a
  review of unsigned content and a second PR shape for the kickoff to
  reconcile.
- Keep the push with the operator or mission control. Rejected because:
  it is a manual step after every launched draft, and mission control runs
  no git mutation.
- A separate drafting profile. Rejected because: the kickoff profile
  already carries exactly the floor needed, and the record's kind narrows
  it; a second profile is a second copy for the cross-copy test to drive
  with nothing gained.

**Chosen because:** it widens one session by the one branch it was
launched to write, publishes nothing executable, and reuses D-18's floor.

### D-26: A relayed release session runs an authorized publish, and the authorization stays human  (N, the operator's release-session request)

**Decision:** D-2 keeps the release publish a human gate because a
published tag cannot be retracted. The gate is the authorization, not the
keystrokes: `release-publish.sh` already states that the human approved by
merging the release PR and that the script only carries the work to the
gate's edge. So the row splits the way the merge rows already do
(authorizing a merge is a human gate, executing an authorized merge is a
policy): publishing a release stays a human gate as an authorization, given
by the operator's merge of the release PR or, in advance, by an enabled
release class (D-19, D-23), and running the authorized publish becomes a
composition contract the release tool owns. A relayed release session is
the session that runs it, launched by mission control with a launch record
naming its kind, the primary checkout, and the release PR. It takes one of
two paths, so a release has exactly one publisher: while the PR is open it
arms `release-arm.sh`, which pre-validates (the signing probe included),
waits for the merge by the operator or by the release class, and then
fast-forwards and publishes; once the PR has merged with no watcher armed,
it fast-forwards the checkout's `main` when the tree is clean and `main`
is checked out and runs `release-publish.sh`, whose own gates stand in
for the pre-validation. Nothing else is admitted.
The fast-forward is today refused by the guard's own-unit-branch rule for
`git pull`, which is right for every other session; this is a narrow
tier-scoped exception, the same shape as D-18's, and the cross-copy
fixture's floor lines gain it as their second exception (REQ-G1.13).
The release tooling joins the class zone, so no class-merged change can
alter the code this session runs with the operator's signing key. The
release tool keeps
every gate it enforces, so the session adds no trust beyond starting the
tool; a refusal ends the session as a reported failure. The launch kind,
its profile, the record, and the guard code are mission-control's,
routed as D-18's and D-25's are.

**Alternatives considered:**
- Leave the publish to the operator after every release merge. Rejected
  because: the operator asked for it to be done for them, and while the
  publish is pending the untagged-window lock holds every other merge.
- Admit a worktree-local publish instead of the primary checkout.
  Rejected because: the release tool requires the checkout whose `main`
  is synced with the remote, and the primary checkout is the one the
  operator's own release runs from.
- Let mission control run the publish in its own shell. Rejected because:
  mission control runs no git mutation.

**Chosen because:** it keeps the human authorization exactly where the
gate test puts it and hands only the mechanics to a session whose acts the
guard bounds to two.

### D-27: A launched worker publishes a leased rewrite of its own draft branch, off by default  (N, the operator's ruling on PR #1119; supersedes D-8 in part, scopes D-9)

**Decision:** Under a `draft_rewrite` knob (`deny` by default, `allow`), a
worker mission control launched may reshape commits it has already pushed
to its own unit branch, and publish the result only through
`scripts/worker-branch-sync.sh push`, while that branch's single
same-repository PR is a draft. The knob is resolved once, at launch, from
the core, adopter, and machine-local layers, a committed repo-tracked line
ignored, into the session
record the launcher writes outside the worktree, as `worker_base_merge`
already is; the guard and the helper read it from there, never from live
config or the environment, so turning it on reaches a worker at its next
launch and a running worker cannot change it through a settings file.

The guard admits the local reshape from local state alone (own unit
branch, outside the protected set, upstream refreshed, rebase onto the PR
base or the branch's own remote branch, the range holding only the
branch's own commits), with no host call. The helper's push is the one act
others see, so it carries every check that needs the moment of the act: a
clean tree and a branch no other worktree or session holds; the lease
naming the branch and the full pre-rewrite tip its own reflog recorded;
every replaced commit carrying the repository's configured author, so a
coworker's commit fetched into the branch is never rewritten; and, read
from the push remote's repository with every `gh` and config override
cleared, one open same-repository PR, a draft, that no other PR takes as
its base. It prints the replaced commits and writes an audit line. The
reflog-recorded lease is what refuses a tip read from elsewhere: git turns
`--force-if-includes` off beside an explicit lease, so the flag is kept
for the pairing the operator's rules require, not as a check. A remote
rejection for a moved branch means someone else pushed: the branch is
treated as shared and the push is never retried. Deleting and recreating
the branch, the one other way to publish a rewrite, is refused to the
worker tier. The window between the draft read and the push is an
accepted residual.

A ready PR takes new commits or the tower's same-turn path, which is
otherwise unchanged. The operator's own agent instructions may narrow
either path (a repository the operator does not own may forbid a rewrite
of a ready PR outright); this bundle never widens them.

A refused act under `deny` tells the operator how to turn the knob on,
through mission control as an operator item (REQ-F1.9). The switch is one
single-purpose command that writes only that repository's machine-local
line (REQ-F1.11). No worker, tower, or kickoff session may run it, since
an agent able to enable its own force-push would empty the opt-in. The
operator may run it, or mission control may run it on the operator's own
yes for that repository, once mission control's own spec admits that one
write. A machine-wide adopter line is the operator's own edit, which no
command writes; where it allows, no refusal fires and no ask is raised.

Residual: a worker auto-approves running its repository's own scripts,
and a script it wrote runs as the operator's user, out of the guard's
sight; it could overwrite the record or force-push directly. That is true
before this decision and is not closed by it; it is accepted until the
worker command guard approves only scripts git tracks unmodified.

Q1 to Q9 are the operator's answers recorded in the kickoff brief's
2026-11-20 amendment entry.

**Alternatives considered:**
- Keep D-8's prohibition. Rejected because: a worker on a repository that
  requires rebased branches has no agent path, so every moved base stalls
  until the operator pastes commands, and the operator ruled for the route
  (Q1).
- Default `allow`. Rejected because: every adopter would get agent
  force-pushes without choosing them; an agent rewrite of a pushed branch
  is something a repository owner opts into, as each automatic merge class
  is (D-20) (Q5).
- Check draft state at the local reshape too. Rejected because: harm starts
  at the push (D-8), and a host call at every local rebase would tie local
  work to the host's availability (Q6).
- Refuse once the PR has a review thread or comment. Rejected because: the
  operator chose the three terms without that limit (Q1).
- A worker route for a ready PR on a relayed per-push confirmation.
  Rejected because: the tower's same-turn path already gives that, with no
  new route (Q3).
- Rewriting or merging a coworker's branch. Rejected because: it changes
  another person's work without their word; their work reaches a unit
  through the base or a stacked PR's base (Q2, Q4).
- Read the knob live through every layer, as other knobs resolve.
  Rejected because: a running worker could change its own authority, and
  a committed repo-tracked line would let a team enable it on the
  operator's machine. The adopter layer stays: the operator chose a
  machine-wide line as their own edit beside the per-repository command
  (Q9).
- The machine-local layer only. Rejected because: the operator wanted one
  line able to cover a whole machine (Q9).
- A narrower deny glob instead of a helper. Rejected because: a glob cannot
  say "only this session's branch" or "only a lease this branch's reflog
  recorded", and deny beats every allow.

**Chosen because:** D-8 drew the line at "irreversible for other people",
and a draft branch only its own worker holds, holding only that worker's
commits, published with a lease that refuses if anyone else moved it, sits
on the near side of that line while the PR is a draft.

### D-28: A worker keeps its spec branch current with a clean base merge and its push  (N, the operator's Amendment 6 rulings; supersedes D-7 in part, scopes D-9)

**Decision:** A worker whose launch-written session record names one spec
branch (a sign-off, amendment or spec-rework branch of the pull request it
works on) may merge the PR base into it and push the result, and nothing
else there. The merge is the command's only act; the push is by explicit
refspec, the command's only act, and is admitted only when it fast-forwards
the pull request's head and every commit it adds that the base lacks is a
two-parent merge of the base whose tree is exactly the clean merge of its
parents. The guard's half is mission-control D-114 and REQ-I1.11, which
this decision admits; this bundle states the rule the guard enforces, and
the guard code is mission control's.

`worker_base_merge` governs the route as it governs every base merge:
`deny` refuses both acts, so one existing setting stops it, and there is no
second knob. `worker_merge_conflict_policy` keeps its meaning. A conflict
under `halt` aborts the merge and parks the unit as before. Under `resolve`
the worker may commit its resolution locally, but the push stays refused
because the resolution is not the clean merge; the unit parks naming the
conflicting paths, and a spec-file resolution goes to the kickoff session
or the operator. A resolution commit is therefore never published by the
worker route, which keeps a spec edit the kickoff session's and the
operator's, and amends REQ-E1.2's `resolve` arm for that case
only (REQ-E1.2's note). The worker never resets the local commit: whoever
resolves the conflict discards it by hand, and a resumed unit starts from
the remote head.

The worker profile denies a plain push of the sign-off branch
(`planwright/*/spec`) by glob, and a profile deny cannot be narrowed by an
allow (D-18); the amendment and spec-rework branches were never denied
there, and the guard refuses an unrecorded push to them only once mission
control's build for that (pull request 1155) has merged. The route therefore
needs the sign-off branch's plain-push denies guard-only for the worker
tier. Its deletion spellings stay denied through deletion-only globs, since
the relayed kickoff session runs under the same profile (REQ-G1.9). The
worker profile's policy-guard hooks carry no fail-closed suffix today,
unlike the tower's, so removing the denies would leave a push open whenever
the guard cannot run; the same change gives them that suffix, which then
refuses every call those hooks cover, with a message worded for a worker. It is scoped to the
one branch a record names:
the guard keeps refusing every other spec-branch push, and a worker with
no record, an unbound one or another branch's refuses all of them. The
merge and push builds in mission control change the guard, the session
record and the docs; neither changes the worker profile, so Task 23 carries
that one change.

Visual-flight branches (`planwright/flight/...`) are the worker's own unit
branch and already take the base merge and the ordinary push under D-7;
this decision changes nothing for them.

The doctrine's spec-branch push row names the sign-off, amendment and
spec-rework branches and the clean-merge limit, citing REQ-E1.4 and
mission-control REQ-I1.11, with the kickoff push stated as the only route
for a spec's content; the base-merge row gains a base-merge-only clause for
those branches. PR #1140 is made to match that text.

**Alternatives considered:**
- Narrow the route to the sign-off and amendment branches. Rejected
  because: mission-control REQ-I1.11 already names the spec-rework branch,
  and two specs disagreeing about one route is a defect (the operator's Q1).
- No knob, or a knob of its own. Rejected because: an operator who sets
  `worker_base_merge` to `deny` expects every base merge to stop, and a
  second setting is one more thing to document and mis-set (the operator's
  Q2).
- Halt a conflict under every policy value. Rejected because: the
  operator kept the conflict setting as it is (Q3); the push refusal
  already keeps a resolution from publishing.
- Push a hand resolution when no spec file conflicts, or to a side review
  branch. Rejected because: the first needs a tree check the guard cannot
  verify cheaply, a spec branch rarely conflicts outside its bundle, and
  the second adds an admitted ref and a review step (the operator's Q3
  follow-up).
- Keep the doctrine to the sign-off branch only. Rejected because: the
  route covers three branches, and a doctrine row naming one would let the
  guard and the list drift (Q4).

**Chosen because:** a worker on a spec pull request that main has moved past
could otherwise only hand the sync to the operator, and the clean merge is
mechanical: it adds no content a human has not already signed, so the
guard can verify it exactly.

### D-29: A session turns its own pull request back into a draft, through one helper  (N, the operator's back-to-draft request; supersedes D-11 in part)

**Decision:** Beside the REQ-C1.7 corrective, one more helper may turn a
ready pull request back into a draft, for a session that finds its own pull
request is not ready after all. "Own" is the operator's: opened by the
session, or by a worker its mission control launched. A worker relaunched
onto a pull request an earlier worker opened is therefore covered, and so is
mission control for every worker of its own program.

**The evidence.** At launch the launcher writes an ownership record naming
the program, the session, its kind, scope and tier, the GitHub login it runs
under, the repository, the head branch the launch opens its pull request
from, and the time, outside every path an agent session can write by any
tool. A mission-control session started by hand gets its record when it
registers itself for its program, with no branch. The record admits no push and
no other pull request write, and is kept after the session retires; it is
not the REQ-G1.9 launch record, which is still removed. A pull request was
opened by a launch when its head is that branch in that repository, never a
fork's, its author is the login that record names, and that launch is
the latest one recorded for the branch before the pull request was created.
A session launched onto a pull request that already existed therefore proves
nothing by its own record, and a move of a session between programs changes
no record.

**The caller.** Its identity, program, kind and tier come from its own
ownership record, bound to the running session, never from an argument, the
current directory or the environment; a session with no such record is
refused. The helper's command line names only the pull request. The helper
clears the environment overrides of planwright's state and configuration and
of `gh`'s repository and host before it reads anything, and refuses when the
login `gh` reports is not the one the caller's record names.

**The act.** The helper reads the pull request immediately before acting and
acts only on one that is open and ready. It refuses another account's pull
request, a release pull request, and any record or host answer it cannot
read. It refuses one with auto-merge enabled, because enabling it is the
operator's approval act (REQ-D1.2), and says so, so the operator hears of it
instead. The orchestrator's tower tier is refused; mission control is not on
that tier. A relayed kickoff, drafting or release session is refused, since
REQ-G1.9, REQ-G1.11 and REQ-G1.12 list its pull request writes exactly;
mission control may turn back a pull request such a worker opened. The
policy guard admits the helper's installed copy alone and refuses it to
those callers too; the typed `gh pr ready --undo`, the `gh api` spelling
(REQ-G1.7) and the MCP transition stay denied for every tier.

**What follows.** The act approves nothing and merges nothing. Going ready
again follows REQ-C1.2 or the caller's own flip policy as if for the first
time. Before the act the helper notes the pull request beside the ownership
records, where no session tool can write, and does nothing when the note
fails; REQ-F1.8's push refuses a noted pull request, and a rewording of its
commits takes REQ-F1.10's ready-pull-request path. Otherwise a worker
refused a rewrite because its pull request is ready could make it a draft
first.

**The kind of rule.** The act meets neither arm of the gate test and has no
knob, so its row in the list is a composition contract, owned by
`/mission-control` for itself and the workers it launches.

D-11 rejected a general `--undo` because "an un-flip is a status change on a
surface a human may be watching". That reason still rules out the general
form. It is outweighed for this narrow one because the person watching is
the operator, who answered it: "Yes, own PRs only (Recommended)", to a
question giving the ground "It keeps you from seeing PRs as ready that
shouldn't be merged". A ready mark the session knows to be wrong misleads
that person more than its removal does.

**Accepted residual:** where agents and the operator share one GitHub login,
the host cannot tell which of them marked a pull request ready, or which
opened one from a recorded branch by hand. The helper may then turn back a
pull request the operator marked ready themselves; the host's timeline shows
the change, and marking it ready again restores it.

**Alternatives considered:**
- Allow `--undo` generally. Rejected because: D-11's reason holds for every
  pull request that is not the session's own.
- Let the guard admit the typed `gh pr ready --undo` on an own pull request.
  Rejected because: the guard would need a host call to learn whose pull
  request it is, and every spelling it admits is one more to get wrong.
- Keep the refusal and ask the operator each time. Rejected because: the
  operator would meet a pull request marked ready that should not be merged,
  which is what they asked to be spared.

**Chosen because:** the operator chose it; it moves a pull request only away
from a merge, marking it ready again restores it, and the evidence is a
record the caller does not write.

## Cross-cutting concerns

- **Security posture.** Every guard this bundle adds is deny-emitting, so
  it inherits the ready-guard's risk model: a missed deny defeats it, a
  false deny blocks work. Each gets the adversarial fixture treatment the
  ready-guard has, no model in the decision path, bounded runtime, and
  fail-closed on any doubt. Policy reads are data, never evaluated.
- **Decision-domains walk.** Touched and decided: auth (D-9, D-14, and the
  relayed kickoff's one-branch admission, D-18),
  api-surface and secrets-configuration (the knobs, D-4, D-6, D-7),
  observability (the PR records, D-5, D-6), versioning (the one-release
  `--marker title` deprecation, D-3), LLM output gates (no model in any
  guard), human comprehension (D-13), existing-seam reuse (D-5, D-9),
  release approval under a policy class (D-15), migration of legacy
  markers (D-16), cross-bundle record hygiene (D-17).
  Touched, not decided here: concurrency between a policy change and a guard
  read mid-session is accepted as last-write-wins at PreToolUse time.
  Touched and decided: concurrency between relayed kickoff sessions, one
  launch record per session, bound to it and removed at its retirement
  (D-18).
  The 2026-11-05 extension, touched and decided: auth (the class caller's
  floor and every-commit authorship, D-20, D-21), secrets-configuration
  (the class knobs and the any-layer kill switch, D-20, D-21), concurrency
  (head, base, and kill switch re-read before the call, D-21), observability
  (record comment and ledger, D-21), deploy and versioning (the armed
  publish, D-23), dependency adoption (the bot as a prerequisite, D-22),
  LLM output gates (no model in any class predicate, D-20), human
  comprehension (the record names the undo, D-21), existing-seam reuse
  (the class evaluator, merge helper, step records, and armed watcher).
  Touched, not decided here: mission control's caller wiring, routed to
  mission-control (D-20).
  The kickoff additions, touched and decided: auth (the drafting and
  release launch records bound to one session and naming their kind,
  D-25, D-26; the signing key used only by the release tooling, whose
  probe fails closed when it would prompt, D-23), secrets-configuration
  (no new secret; the ledger carries none, D-21), concurrency (a class
  merge landing during the release session is harmless because the
  release tool tags the release merge commit, not `HEAD`; a drafting push
  never runs onto a branch with an open PR, D-25), data-storage (the
  ledger is machine-local, append-only, locked, kept until removed, D-21),
  LLM output gates (a cadence review may only refuse, never admit,
  REQ-A1.7), deploy and migration (the irreversible publish stays
  human-authorized, by the operator's merge or the class they enabled,
  D-26), api-surface (the class names and knobs are an adopter contract
  documented in the options reference, D-20), org-design (the operator
  who enabled a class is accountable for its merges, and the
  waiting-on-approval report goes to the operator running mission
  control, REQ-I1.18). Touched, not decided here: the sweep cadence that
  re-evaluates a waiting class PR, mission control's (REQ-I1.18).
  The 2026-11-20 amendment, touched and decided: auth (only the launched
  worker's own recorded unit branch, through the installed helper, D-27),
  secrets-configuration (`draft_rewrite`, off by default, read from the
  machine-local layer into the launch record, D-27), concurrency (the
  lease on a reflog-recorded tip, a shared or moved branch refused and
  never retried, the record fixed for the session's life, D-27),
  observability (the replaced commits printed and an audit line for each
  push and each enable, D-27), existing-seam reuse (the PR #1119
  branch-sync helper and its guard arm, the session record's knob
  snapshot), human comprehension (the refusal names the setting that
  allows it, REQ-F1.9), org-design (another person's branch and commits
  never rewritten or merged, D-27). Touched, not decided here: the
  per-repository dedupe, the recorded "no", the listing, and mission
  control's admitted write, routed to mission-control.
- **Instruction budget.** Every skill prose change is measured by
  `check-instructions.sh`; a change that grows a saturated surface is
  reworked as a citation, never landed over budget.
- **Release note.** The `ready_flip_policy` default is a behaviour change
  for adopters, carried as a `BREAKING CHANGE:` footer on the commit that
  lands the knob (the changelog is generated by the release tooling from
  conventional commits, so a hand-edited note would not survive); the other
  knobs preserve today's behaviour.
- **Test-suite runtime.** The cross-copy fixture is a product of spellings,
  tiers, values, and copies, and is the suite's likely new slowest file
  under `check:test-time`'s per-file budget; the tasks that add suites name
  that check in their Done-when, and the fixture is split by copy or tier
  before any budget is raised.
