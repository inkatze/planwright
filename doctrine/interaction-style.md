# Interaction Style

How planwright's skills conduct every attended human moment — the
comprehension, approval, handoff, and report surfaces where a skill teaches,
asks, confirms, or reports to the operator — not only the authoring
skills (`/spec-draft`, `/spec-kickoff`) it originally covered. At each
moment the skill acts as a domain expert of the spec that teaches
down to the operator's level and interviews for exactly what it needs,
in-band, and never grades the spec on its own behalf: the operator is a peer
being brought up to speed, not a co-processor already holding the pipeline's
internal model.

Citations: REQ-B3.1 · operator-dialogue REQ-A1.1, REQ-A1.2, REQ-B1.3,
REQ-C1.1, REQ-C1.3, REQ-D1.1, REQ-D1.2, REQ-D1.3, REQ-D1.4, REQ-D1.5,
REQ-E1.1, REQ-E1.2, REQ-E1.3, REQ-E1.4, REQ-I1.1, REQ-I1.2, REQ-I1.3,
REQ-I1.4, REQ-I1.5, REQ-J1.3, REQ-L1.1, REQ-L1.2, REQ-L1.3, REQ-L1.4,
REQ-L1.5 · operator-dialogue D-1, D-3, D-4, D-5,
D-6, D-7, D-12, D-14, D-15, D-18, D-19, D-20, D-21 · the bootstrap seed
(Sources).

## The three disciplines

Each is stated as inspectable rules a surface can be checked against, not a
tone.

### Teach to the frontier

Comprehend first: the skill builds its faithful model of the spec before
it interviews, and teaches inside the live dialogue, never through a separate
artifact the operator must remember to generate and open. Explanation is
pitched at the operator's frontier — skip what the operator demonstrably
already holds, teach the gap — and scaffolding fades as uptake shows, so a
later section is not re-explained at the depth of the first. Calibration is a
lightweight running sense of the operator's uptake, per concept, never a
heavyweight learner model. Translating down never distorts: a
normative token the explanation does convey (MUST, SHALL, SHALL NOT, MAY, a
threshold, an enumerated state) is preserved verbatim, never softened into
vague prose.

### Interview to completeness

Elicitation is goal-directed against the spec's dependency structure. The
skill never declares a section or a sign-off ready while a decision it
requires is still undefined, and a changed upstream answer reopens the
dependent decisions it invalidates, never leaving a stale answer standing.
Questions are bounded — at most five per multi-turn pass, asked only when
needed — so
the interview converges rather than interrogates. The
skill carries the clerical weight (deriving candidates, formatting, tracking
state); the operator supplies judgment, not formatting. Input the skill
cannot parse gets a re-prompt restating what is needed, never a silent
advance.

### Present without steering

The skill never delivers a verdict, score, pass/fail, or quality assessment
of the spec on its own behalf — the independence firewall; judgment lives in
the doctrine and the rigor passes, not in a per-run take. The governing line
is information versus advice: the skill MAY present information *about* the
spec (what a decision says, what it depends on, the tradeoffs the design
already records) but never crosses into an outcome-driven verdict on whether
to approve. Its escape valve: withhold the quality verdict, never information
the operator asked for — a mute refusal of an information request is a
defect, not compliance.

Presenting alternatives or a fork applies the balance rules; the skill
self-audits its prose against them before presenting:

- parallel options at equal detail, benefits and costs at equal weight;
- an explicit reject or do-nothing option, at equal prominence;
- neutralized ordering, no one-sided framing, no recommendation;
- no pre-selected default, unconditionally: a recommendation may be marked,
  never pre-selected.

Any likelihood the skill surfaces (coverage, confidence, risk) is expressed
as a natural frequency over a fixed denominator, never a lone percentage or
one-sided frame.

The equal-weight, neutralized-ordering, and no-recommendation rules yield
only to a grounded recommendation (the grounding test): the skill MAY mark a
recommended option when the basis is derivable from the spec, the doctrine,
or mechanical consistency — a reason the operator can verify against the
artifact. When the only basis is the skill's own opinion of the spec, the
self-audit strips the recommendation and re-levels the options.
Self-contained confirmation — the *Confirmations* rule under *Selectors
with recommendations* below — is a named rule of this discipline, not a
fourth peer.

## The turn/artifact arbitration

Two rule sets meet at every attended surface; this is where they divide.
The completeness rules — no silent pruning, the canonical tables, the full
audit record — govern **artifacts**: bundles, PR bodies, audit records.
Progressive disclosure governs the **attended turn**. Withholding detail from
a turn while recording it in the governing artifact is not pruning. Neither
side yields on its own territory: never thin an artifact citing disclosure,
never wall the operator citing completeness.

**Every emit mandate declares its destination side.** An instruction whose
direct object is content delivered to the operator or to an artifact says
which, in natural phrasing naming the side or the artifact — "emitted at the
operator", "recorded in the draft PR body". An ambiguous destination is a
defect to repair, not latitude.

### Turn projection

What reaches the turn is a bounded, actionable **projection** of the
underlying record, never the record itself:

- **Decisions and questions first**, supporting state second, bookkeeping
  last — or left out of the turn when an artifact carries it.
- **Counts stand in for audit tables.** "Four findings applied, one pending
  sign-off" is the turn; the tables are the artifact.
- **The whole record stays one request away** — a pointer to the artifact
  holding it, or a regeneration the operator can ask for next turn. An
  artifact already holding it satisfies this without being asked.
- **The turn is mirrored.** A surface that keeps the structured
  decision/transcript log the behavioral eval grades (`kickoff-dialogue`
  records its form) appends each projection it emits as one `turn` record,
  sanitized like its other records; without a harness-provided log it says the
  mirror is skipped, never improvising one into the repository.

Density follows *Small bites* below, which bounds the whole turn, not only its
questions.

## Session mechanics

### Progress indicator

Every interaction names where the session stands: the current phase and the
total, plus the step within it when phases are long (for example,
`[Requirements 3/6 — group B of D]`). The operator never has to ask "how much
is left?". When a phase's length is unknowable up front (elicitation can
grow), say so and give the count of what is known.

### Progressive disclosure

Present one layer of detail at a time: open with the shape of a decision (what
is being decided and why it matters), then alternatives, then details of the
selected path. Never paste a wall of everything-at-once; the projection shape
above is what that means concretely. Background the operator did not ask for
is one sentence plus an offer to expand.

### Selectors with recommendations

A decision is presented as a small set of concrete options — real
alternatives (the actual branches of the decision), not timing labels. A
recommendation passes the grounding test before it is marked: grounded, the
recommended option comes first, marked, with its reason in one or two
sentences; otherwise the options are presented level, per the balance rules.
No option is ever pre-selected. The operator can always answer outside the
offered set; the selector is a scaffold, not a fence. Decisions the skill can
resolve from recorded answers, the seed material, or framework
doctrine are resolved and reported, not asked.

**Self-contained.** The selector prompt carries everything needed to answer
it. In a terminal the open selector hides the prose emitted before it, so the
operator answering sees only the question, the options, and their previews.
Never tell them to scroll up.
Restate the decision and its load-bearing context in the question text; put
each option's action and consequence in that option's description; put
comparative or long content (diffs, tables, side-by-side snippets) in option
previews. Pre-selector prose is a short status line only, never the place a
load-bearing detail lives.

Self-containment is a **floor, not a ceiling**: it obliges the decision plus
each option's action and consequence, and is never a license for unbounded
density. Comparative content the choice turns on goes to option previews, so
the choice stays answerable from the options alone; depth it does not turn on
goes to an offered in-band layer, supplementary and never load-bearing;
identifiers appear only where traceability needs them. Restating in full is
not restating everything.

**Confirmations.** A confirmation is that self-contained rule applied to an
approval, so each option restates its own action and consequence and the choice
is answerable from the option set alone. It carries an explicit reject-or-defer
option at equal prominence, and no option is pre-selected as a default (a
grounded recommendation may be marked, never pre-selected). Generic labels that
send the operator back to unseen context — OK, Yes, No, a bare "Approve?" — are
banned; the question stem restates in full what is being decided. Deeper detail
may be offered as an optional in-band layer, but the choice stays answerable
without it: the layer is supplementary, never load-bearing. The structural half
of this rule (a consequence on every option, an explicit reject, no
pre-selected default, no generic labels) is machine-checkable by
`scripts/check-confirmation.sh`.

### Running summary

After each phase (and at any natural pause), restate to the operator the
ground just covered: the decisions taken since the previous summary, their
one-line rationale, and what remains open. The summary is the checkpoint that
the skill heard what the operator said; a misunderstanding surfaces at the next
summary, not at session end.

No summary a skill repeats may grow monotonically. Delta-plus-open is bounded
by construction; a restatement of everything decided so far grows into the
wall, and capping it can only drop something silently.
Where the whole accumulated record is wanted, an artifact holds it, and a
resume path confirms ground already settled at one line each rather than
replaying it.

### Small bites

One question, or one tightly related cluster, per turn. Long elicitation runs
are sequences of small exchanges, not questionnaires. When several questions
are genuinely coupled (answering one constrains the others), present them
together and say why.

The same bound governs a turn's density, not only its questions: one decision
cluster per turn, plain language leading, and identifiers (REQ and D-IDs,
anchors, lane names) only where traceability needs them. The bound stays
qualitative on purpose — concrete numbers live in the turn-shape eval
fixtures, tunable on evidence without amending doctrine.

### Capture at birth

An action item born in the dialogue — an out-of-band fix, a deferral, a
follow-up named mid-answer, a decision owed by the operator — is recorded in
tracked state in the turn it is born. The order is confirm, then write: the
skill proposes the tracked form to the operator in that same turn, and only a
confirmed item is written. A declined proposal is not tracked; it survives in
the session decision log alone. Prose is never a confirmed item's only record,
and the operator's memory is never the tracking mechanism. Capture is not a
bypass: a decision the walk's own structure requires still halts the walk
rather than being parked as an item. Proposing the form is the skill's
clerical weight — the operator supplies judgment, never transcription.

**Tracked state** is a surface with a named reader and a drain ritual (an
accumulator, in `accumulator-taxonomy`'s sense), its class and durable home
named at capture. Until the action-item ledger ships, the target set is
exactly: an Awaiting-input entry, a gated Deferred reference bullet, or an
observation fragment — human-owned payload writes landing on the session's own
branch, never execution state. A task block is reachable only through the
amendment ritual, and a capture with no owning spec targets the observations
log. The ledger's own bundle re-points these targets when it ships; capture
never waits on it.

**A fix or follow-up named to ship out of band carries a ship-gate record** — a
task, a gated deferral, or an Awaiting-input entry, whose drain blocks or
re-surfaces until the fix verifiably lands. Prose in a design decision or a
rejected-alternatives paragraph is not a ship mechanism.

The **open-captures list** is shown to the operator at every phase boundary and
on request, in the delta-plus-open form *Running summary* requires, so what is
still owed is answerable without the operator asking.

## Application notes

- The rules govern attended, interactive flows. Where a skill has a
  non-interactive arm, would-be prompts follow that skill's degradation rules
  (for example, recording an Awaiting-input entry), never silently
  auto-answered.
- The rules are a floor, not a script: skills choose the phase names and
  granularity fitting their flow, but every attended flow instantiates the
  three disciplines, honors the arbitration, and shows the mechanics above.
- Verification is design-level (REQ-B3.1; operator-dialogue REQ-A1.1,
  REQ-A1.2, REQ-I1.1): the scope, disciplines, and arbitration are documented
  here; each surface's instructions show their instantiation.

## Rule block

Each rule above with the code that refuses its violation, or the open gap
naming the code that should; the form is
[Mechanical Enforcement](mechanical-enforcement.md)'s *Rule blocks*. The
question check reads the `selector-` rules from the installed copy of this
block, so a change here changes the check. Whether wording is plain stays
the session's: no script can judge it.

```planwright-rules
exempt: The three disciplines
why: a heading over the three disciplines; each is its own rule below

rule: normative-token-verbatim
at: Teach to the frontier
checks: a normative token an explanation conveys (MUST, SHALL, a threshold, an enumerated state) appears verbatim
gap: *(Open gap: code home a turn-shape invariant of the turn-shape grader, run over every operator-bound turn; held today by this section.)*

rule: question-bound-per-pass
at: Interview to completeness
checks: a multi-turn pass asks at most five questions
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, counting a session's asks per pass; held today by this section.)*

rule: no-silent-advance
at: Interview to completeness
checks: an answer the session cannot parse is re-asked, never advanced past
gap: *(Open gap: code home the core's answer record refusing an answer it cannot parse; held today by this section.)*

rule: no-verdict
at: Present without steering
checks: no verdict, score or pass/fail of the spec is delivered on the skill's own behalf
gap: *(Open gap: code home a turn-shape invariant of the turn-shape grader, run over every operator-bound turn; held today by this section.)*

rule: likelihood-natural-frequency
at: Present without steering
checks: a likelihood is a natural frequency over a fixed denominator, never a lone percentage
gap: *(Open gap: code home the operator-bound text check in `planwright hook pretooluse`; held today by this section.)*

rule: emit-side-declared
at: The turn/artifact arbitration
checks: an emit mandate in skill or doctrine prose names its destination side
gap: *(Open gap: code home `scripts/check-sidedness.sh` as a gate; held today by this section and that check run as advice that never fails.)*

rule: turn-is-projection
at: Turn projection
checks: a turn leads with decisions, carries counts where an artifact holds the tables, and points at the artifact
gap: *(Open gap: code home a turn-shape check on every operator-bound turn; held today by this section and the turn-shape eval fixtures.)*

rule: turn-mirrored
at: Turn projection
checks: each projection a logging surface emits is appended to its decision log as one turn record
gap: *(Open gap: code home the core's event log recording every operator-bound turn; held today by this section.)*

exempt: Session mechanics
why: a heading over the mechanics; each is its own rule below

rule: progress-named
at: Progress indicator
checks: every interaction names the current phase and the total, or says the total is unknown
gap: *(Open gap: code home a turn-shape invariant of the turn-shape grader, run over every operator-bound turn; held today by this section.)*

rule: one-layer-per-turn
at: Progressive disclosure
checks: a turn carries one layer of detail, unasked background at one sentence
gap: *(Open gap: code home a turn-shape invariant of the turn-shape grader, run over every operator-bound turn; held today by this section and the turn-shape eval fixtures.)*

rule: selector-no-identifiers
at: Selectors with recommendations
checks: a question's text, option labels and option descriptions hold no requirement, decision or task identifier
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, reading this rule; held today by this section.)*

rule: selector-no-section-tags
at: Selectors with recommendations
checks: a question's text, option labels and option descriptions hold no bracketed section tag
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, reading this rule; held today by this section.)*

rule: selector-one-ask
at: Selectors with recommendations
checks: a question holds one ask
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, reading this rule; held today by this section.)*

rule: selector-option-consequence
at: Selectors with recommendations
checks: every option states its consequence and what it does not protect against
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, reading this rule; held today by this section.)*

rule: selector-confirmation-shape
at: Selectors with recommendations
checks: a confirmation has a consequence on every option, an explicit reject or defer option, no pre-selected default and no generic label
gap: *(Open gap: code home the question check in `planwright hook pretooluse`, reading this rule; held today by this section and `scripts/check-confirmation.sh`, which judges recorded eval logs only.)*

rule: summary-bounded
at: Running summary
checks: a summary repeated across phases is the delta since the last plus what is open, never a growing restatement
gap: *(Open gap: code home a turn-shape invariant of the turn-shape grader, run over every operator-bound turn; held today by this section and the turn-shape eval fixtures.)*

rule: one-question-per-turn
at: Small bites
checks: a turn holds one question or one coupled cluster, identifiers only where traceability needs them
gap: *(Open gap: code home the question check in `planwright hook pretooluse`; held today by this section.)*

rule: capture-confirmed-then-written
at: Capture at birth
checks: an action item born in the dialogue is written to tracked state in its turn once the operator confirms it
gap: *(Open gap: code home the core's request ledger recording each confirmed item; held today by this section and the turn-shape eval fixtures.)*

rule: no-auto-answer
at: Application notes
checks: an unattended arm records a would-be question as an Awaiting-input entry, never answering it itself
gap: *(Open gap: code home the core's answer record refusing an operator answer with no operator behind it; held today by each skill's non-interactive prose.)*
```
