# Mechanical Enforcement

**Every rule the pipeline depends on has a code home that refuses its
violation. A rule an agent must remember is a defect.** Instructions explain a
rule; they never enforce it. The recorded failures this line answers are
agents not following instructions they already had, so sharper prose does not
close them: only code that refuses does.

Citations: core-rewrite REQ-A1.1, REQ-A1.2, REQ-A1.5 · core-rewrite D-1.

## The line

A **rule the pipeline depends on** is one whose violation makes the pipeline
wrong rather than merely untidy: an order of steps, a gate, a record's truth,
a readiness condition, a lifecycle transition, a limit.

Its **code home** is the script, hook, verb, validator or check that refuses
the violation (denies the call, exits non-zero, rejects the record), together
with a fixture showing it refuses. Two things look like code homes and are
not:

- **The instruction itself.** A skill step, a doctrine sentence or a brief
  telling an agent to follow the rule. It works only while the agent
  remembers and obeys it.
- **A check of the instruction.** A test that greps a skill or doc for the
  sentence stating the rule proves the sentence exists, not that anything
  refuses the violation.

A requirement whose only enforcement is one of these is **instruction-only**.

## Open gaps

A rule that is still prose is recorded as an **open gap** naming its intended
code home, and is never described or relied on as enforced. The record is
honest about the gap so the next design can close it.

- **In a spec bundle**, the gap is an annotation on the requirement's bullet
  in `requirements.md`, beginning its own continuation line after the
  citation's and with nothing after its closer on that line:

  ```markdown
  *(Open gap: code home <intended code home>; held today by <instruction surface>.)*
  ```

  Both fields are required, with the placeholders filled in; the code home
  holds no `;`, the record holds no other annotation's `*(`, and it ends in a
  period before its closer. The lens below reports a well-formed record as an open gap and
  flags a malformed one.
- **Outside a bundle** (a rule stated in a skill or doctrine doc that no
  requirement owns), the gap is an observation recorded through
  `scripts/obs-record.sh --slug open-gap --scope <repo> --text '<record>'`,
  the record naming the rule, where it is held today and its intended code
  home, so the drain loop routes it into the spec that will build the home.

## Rule blocks

A rule doc can carry its own checks: a **rule block** listing every rule of
the doc with its code home or its open gap, kept in a **rule file** beside the
doc (`<name>.rules` for `<name>.md`). A doc update then updates its checks in
the same change, and every reader reads the installed copy rather than
keeping its own. The rule file is not a rule doc: no skill loads it at
session start, so the checks cost no session its instruction budget, and a
doc holding a `planwright-rules` block of its own fails the check. The
interaction-style, tower-comms and human-gates docs must have one; any other
doc may.

A **rule unit** is each heading below the title and each table body row's
first cell, outside code fences. The rule file holds records separated by
blank lines, one `key: value` per line, lines opening with `#` being
comments:

- `rule: <id>` opens a rule record: `at:` names the unit by its exact text,
  `checks:` says what a hook or script can test, and then either
  `test: <code home>` with `fixture: <test>`, both repository paths, or
  `gap:` holding the open-gap record in the bundle form above.
- `exempt: <unit>` with `why: <reason>` marks a unit that states no rule (a
  heading over its subsections, history, a latitude that forbids nothing).

A unit may carry several rules; an id is lowercase letters, digits and
dashes, starting with a letter or digit, at most 64 characters.
`scripts/rule-block.sh` is the one parser, for every reader: its usage header
owns the output contract, and it refuses a rule file it cannot read rather
than reading part of it. `scripts/enforcement-lens.sh --doc <doc>` is the
lens's rule-doc form: it flags a unit with no entry (a rule held only by its
prose) or both exempt and listed, an entry or exempt record naming no unit, a
malformed gap, and a test arm with any of these faults: its code home or
fixture is missing, is a symbolic link or lies outside the repository once
links resolve; its code home is an instruction (a `.md` file) or is its
fixture; or its fixture never names its code home's file.
`scripts/check-rule-blocks.sh` runs it over the docs that must have a rule
file and every other doc that has one, so a doc that gains a heading or row
its rule file does not list fails the build.

What the check cannot see: a rule added as a sentence inside an existing
section rides on that section's entries, so its review judges whether it
needs an entry of its own; and, as with the bundle lens, a fixture naming its
code home is no proof that it exercises the refusal.

`scripts/doctrine-digest.sh` prints the installed version and a digest per
doctrine doc, its rule file included. Mission control's install check records
those digests and, on a planwright update, raises a `doctrine-changed` event
naming only the docs whose digest moved: the signal a program uses to
re-check its own rules that read them.

## Retiring prose

A prose rule retires only when its code home's tests have landed and a
fixture proves the code refuses what the rule forbade. Until then the prose
stands beside the code: removing the explanation before the refusal exists
leaves the rule held by nothing.

## The lens

`scripts/enforcement-lens.sh <bundle>` is the tool-grounded first pass that
finds instruction-only requirements in a bundle. It reads `requirements.md`
and `test-spec.md` and flags each live requirement that has:

- no verification entry;
- no entry tagged `[test]` (only `[manual]`, `[design-level]` or
  `[Gherkin]` paths, which refuse nothing on their own);
- automated entries that only read instruction prose; or
- a malformed open-gap record.

A well-formed open-gap record is listed as an open gap, not a flag, and every
requirement it skips as superseded is listed as skipped. The script's usage
header owns the output and exit contract.

**What it cannot see.** The lens is a heuristic: it reads a tag and a list of
instruction-prose phrases, never the check itself. It errs both ways.

- **It passes** an instruction-only requirement tagged `[test]` whose entry
  uses none of the phrases, and one whose entry mixes `[test]` with a path that
  holds the rule only by `[manual]` review. It skips as superseded one with
  `**Superseded-by: REQ-<id>`, then any character but a digit, anywhere on a
  line of its bullet, dropping only single-backtick code spans that open and
  close on that line, so a pointer quoted in a wrapped span, a comment or an
  indented fence also skips it. Each skip prints a `superseded` line, so a wrong
  one is visible; only an id that also has a live bullet prints none, and that
  bullet is judged.
- **It flags** a requirement that `[manual]` or `[design-level]` verification
  honestly fits, and a real refusing check whose entry happens to use a phrase.

A clean run is therefore no evidence that a requirement is enforced. Whether
the cited check refuses the violation stays the reviewer's judgment.

It is applied at two points:

- **`/spec-draft`**: the design phase flags each pipeline-rule requirement
  that only an instruction would hold, and names its code home or records its
  open gap. No verification entry exists yet for the script to read, so this
  flag is a judgment. The review-and-validate phase runs the script over the
  assembled bundle and dispositions every flag before the bundle is committed.
- **`/spec-kickoff`'s sign-off lens review**: the script's output seeds the
  pass, and each flag is a finding dispositioned like any other; a delta-scoped
  pass dispositions the flags on the delta's requirements.

At both points a refusal (exit 2) or a script that does not run is an erroring
pass, never a clean one.

A flag is a candidate, not a verdict. Its disposition is one of: give the
requirement a code home (a task deliverable that refuses the violation and a
`[test]` entry with the refusing fixture); record the open gap; or decline it
as not a pipeline rule, with the reason (a document's existence, or an act
only the operator performs). A declined flag's reason is recorded where the
pass records its dispositions.
