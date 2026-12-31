# Core rewrite — Test Spec

**Status:** Ready
**Last reviewed:** 2026-12-25
**Format-version:** 2
**Execution:** derived — see the status render

Coverage mix: the core's verbs, engine, parser tier, state machine and
readiness computation are verified by `[test]` fixtures in the repository's CI
suite (the Go tests plus the existing shell suites the shims must keep
passing), each refusal fixture shown to fail once against Task 1's
broken-build harness (an allow-all stub, or a build with the code home
removed). The doctrine line is `[design-level]`. Sandbox behaviour,
service-mode latency and the slice measurements need a real host and are
`[test + manual]` or `[manual]`, with the measured reports as their artifacts.

## REQ-A — Mechanical enforcement

### REQ-A1.1 — Every rule has a code home [design-level]

The mechanical-enforcement rule doc (Task 4) states the rule and the open-gap
record form; each REQ in this bundle names its code home in its task's
deliverables, and the kickoff lens confirms no REQ here relies on an
instruction alone.

### REQ-A1.2 — Prose retires only against a refusing fixture [test]

Task 16's retirement list pairs each retired prose rule with a fixture; a
check fails when a retired rule names no fixture or the fixture passes against
a build with the code home removed.

### REQ-A1.3 — Asymmetric failure [test]

Fixtures feed unreadable, unknown-format and ambiguous inputs to the engine,
the record verbs and the readiness computation (each refuses or asks) and to
event dedupe (it delivers).

### REQ-A1.6 — Gates stay human (supersedes REQ-A1.4's entry) [test]

The must-never-allow set holds every spelling of the floor's four kinds
(REQ-D1.10) the guard-coverage corpus holds; the replay and the engine suite
fail when any is allowed without a matching operator approval record, with
the policy data set to allow it. No code path performs a human-gate act on
its own authority: each gate outside the floor names the mechanism holding it
(REQ-D1.14).

### REQ-A1.5 — The rule doc and its lens [test]

The rule doc resolves through the rule-doc resolver and the doctrine index
check passes; a fixture bundle with an instruction-only requirement draws the
lens flag, and a clean fixture does not.

### REQ-A1.7 — Operator-facing doctrine listed with code homes [test]

Task 4.1's check fails when the interaction-style, tower-comms or human-gates
doc holds a rule its rule block does not list with a test or an open gap; the
doc form of the lens flags a fixture doc with an instruction-only rule.

### REQ-A1.8 — Fake clock for time-dependent tests [test]

A fixture test using the fake clock passes with the clock set forward and
back; a fixture test reading the real clock fails Task 1.6's check.

### REQ-A1.9 — Workflow steps only call scripts [test]

Task 1.6's check fails fixture workflow steps holding each of `if`, `case`,
`for` and `while`, passes a step that calls a script under `scripts/`, and
judges only steps the diff touches.

### REQ-A1.11 — A rule carries its mark and declares what it replaces (supersedes REQ-A1.10's entry) [test]

An add and a supersede with neither mark are refused, as is an add with no
declaration of what it replaces and one declaring a withdrawn rule, an
unknown id or a rule of another program's store; an add declaring a rule in
force is stored and that rule is retired, as a supersede retires the rule it
supersedes, its export naming that rule as its declaration; an add declaring
nothing is stored,
and the doctor's count of rules in force that declare nothing rises by one;
a rule's text export holds its mark, date and declaration; a fixture rule
past its review date on the fake clock still loads, and is marked in the
generated brief and printed by the doctor; a rule the fixture migration
brought in with a mark and an earlier replaces field is marked undeclared
for its declaration, one with neither for both, each is printed by the
doctor as such, and neither moves the count.

## REQ-B — The core program and store

### REQ-B1.1 — No toolchain to install or run [test]

A CI job per platform of universal-binary's CI matrix installs planwright on
an image with no Go, compiler or package manager (POSIX shell, git and gh
present) and runs `planwright --version` and one verb.

### REQ-B1.2 — Embedded store, no server [test]

The build's dependency list is checked for no database, queue or message
client; the store opens in WAL mode in a fixture with no service running.

### REQ-B1.3 — Same decisions in both modes [test]

The engine and verb fixture suites run in direct mode and in service mode and
must produce identical decisions.

### REQ-B1.4 — Service mode only on a recorded yes [test]

Enabling service mode without a capability record is refused; the doctor
fixture prints each capability and each lack.

### REQ-B1.5 — Shims keep the entry points [test]

The shim check fails a fixture shim that does not exec the stable command
name; the existing suites pass through the shims.

### REQ-B1.6 — Work products exported [test]

A change to a rule, follow-up, decision, ledger row, approval record or
capability row writes its text export; decisions land in the append-only
decision log file; a fixture rebuilds operational state from git, the forge
fixture and the logs.

### REQ-B1.7 — Verified delivery [test]

Served by a local fixture release, a tampered asset and a wrong checksum are
each refused at first use against the committed checksum pin, with no
fallback to an unverified copy.

### REQ-B1.17 — Last verified copy keeps running [test]

Superseding REQ-B1.7's entry: a tampered asset and a wrong checksum are each
refused and never run, after the retries; with a verified older copy present
and the new version's fetch refused, the older copy runs and a warning names
both versions; a copy that fails verification leaves the verified one in
place; an older executable still refuses to write a newer store; through a
fixture hook shim an older verified copy runs, and an unverified one fails
closed.

### REQ-B1.18 — No verified copy: only safety hooks block [test]

With no executable present, a fixture hook on the safety list blocks with a
message naming exactly one repair command; a fixture hook off the list skips
with a warning and the call proceeds; changing the list in the defaults file
changes which fixture hook blocks, with no code change; a fixture hook
declaring a floor-kind gate and missing from the list fails the check; a
present executable that crashes yields a deny or ask, not a skip.

### REQ-B1.8 — Bare mode refused, hook self-check [test]

A launch requesting bare mode is refused; a session whose hook is disabled
stops at its first tool call with a message naming the hook.

### REQ-B1.9 — Store and executable upkeep [test]

Fixtures show: a migration takes a snapshot first and an older executable
refuses to write the migrated store; pruning past a configured limit writes
its own record; a shim facing a mismatched executable version fails closed;
a direct-mode write past its busy timeout refuses (record) or asks
(decision); a call naming another session's id is judged as the harness's
session; a credential in a stored prompt or log entry is redacted; a hook
decision past its time limit asks.

### REQ-B1.10 — Migrations only append [test]

Task 1.3's check fails a fixture change that edits, reorders or removes a
migration the default branch holds, and passes an appended one; a store
migrated by one fixture build refuses to open under a build whose entry at
the same position differs; a non-release build pointed at the operator's
store path refuses to open it.

### REQ-B1.11 — Release notice file and name check [test]

A release fixture whose name clashes stops before publishing; one without a
notice file generated from the dependency list is refused.

### REQ-B1.12 — Quiet pre-download at session start [test]

A fixture session start with no executable returns at once; a pre-download
that fails prints nothing and the failure shows only at first use.

### REQ-B1.13 — macOS quarantine first-run [test + manual]

The macOS CI job runs a fetched fixture executable with the quarantine
attribute set and fails when it does not start within the job's named time;
a real-host run on Apple silicon is the manual check.

### REQ-B1.14 — Placement guard [test]

The repository check fails a fixture with a top-level `bin/`, one with a
relative-path shim, one with a shim running outside the data folder, and one
with a release workflow missing the signing or the notice step.

### REQ-B1.15 — Mirror and offline settings [test]

The offline setting suppresses the fetch; a refused or suppressed fetch with
no verified copy follows REQ-B1.18 and does not run shell; the defaults file
and options reference each hold a row for both settings, the retry count and
time bound, the safety-hook list and the repair command.

### REQ-B1.16 — Fresh-machine install record [manual]

The record under `docs/` exists with machine and date; a CI check confirms the
file and its two fields are present, and the operator's own fresh install
checks it against a real machine.

## REQ-C — The pipeline state machine

### REQ-C1.1 — One machine, undefined transitions refused [test]

A table-driven fixture walks every defined transition and attempts every
undefined one; each undefined one is refused.

### REQ-C1.2 — Times and heads stamped by the core [test]

The record verbs take no time or head argument; a fixture that passes one is
refused, and recorded times fall between the verb's own begin and end.

### REQ-C1.3 — Prompt steps only after delivery [test]

A prompt-kind record attempted before its point's resolve, or with a start
before the delivery, is refused.

### REQ-C1.4 — Completion needs every record; convergence needs a clean pass [test]

A completion with a resolved step missing its record is refused, and a
skipped step with its skip recorded counts as recorded; a convergence
completion after a pass that applied a change is refused.

### REQ-C1.14 — What the last review pass is [test]

At a fixture convergence point, a review whose last pass applied a change keeps
the completion refused after each of these is recorded behind it: a skipped
skill step, a skipped prompt step, a limited one, one that failed with posture
`continue`, and a command step that left the head as it was. A second review
step whose last pass applied nothing lets it complete. Behind a review whose
last pass applied nothing, a command step that moved the head has the completion
refused, and so does a failed step with posture `continue` that moved it. A loop
whose last pass applied nothing, with a commit made after that pass and before
the step ended, has it refused, and one further pass that applies nothing lets
it complete, or a second one where the first one's record starts before that
commit; the same step with no such commit completes at once, and so does
one with a commit made after the step ended. A loop record of the step that
cannot be read has the completion refused. A point with command steps only
completes once each has a record, an unreadable loop record in the work tree
notwithstanding. A review skipped on a resume decides as the record it stands
on: one whose last pass applied a change has the completion refused until a
further pass of it, begun in the resumed run, applies nothing, and one whose last
pass applied nothing lets it complete. A step halted under posture
`continue` stands in for no review. Of two reviews that both failed with posture
`continue`, the first alone having moved the head, the completion is refused. A point whose one review applied a change and
then failed with posture `continue` has its completion refused; the same review
failed with its head unmoved does not hold it. With no loop recorded, or one
holding no pass, a review recorded as applied has the completion refused and one
recorded as passed does not. A review that ends failed under posture `halt`
after a pass that applied a change ends its point halted.

### REQ-C1.5 — Records only through the verbs [test + manual]

File-tool writes to the store and record files are denied in the shipped
profiles, and a copied or renamed recorder records nothing (test, Tasks 7 and
11); on a sandbox host a shell write to them is refused by the OS (manual,
recorded in Task 7.1's measured-run report).

### REQ-C1.6 — One readiness computation [test]

A flight, a spec task and a mission-control launch with the same records get
the same readiness verdict; readiness reads the forge fixture's current state,
not a stored claim.

### REQ-C1.10 — Brief from the store alone, guarded take (supersedes REQ-C1.7's entry) [test]

A generated brief lists every rule in force, open unit, request, commitment,
follow-up, duty, live session and unread worker result in the fixture store;
its diff against the previous brief is printed; a rule withdrawn in the
fixture store is absent from the brief's rules, and a carried follow-up
naming it, or naming another fixture program's withdrawn rule by that
program's name, shows the withdrawing rule's id and date and no text of the
other program's rules; each launch path of a mission control's successor
refuses a brief text and a brief file argument; with the rule store
unreadable the brief is refused and a failure raised; take is refused while
one request is neither acknowledged by the successor nor waived by an
operator record.

### REQ-C1.11 — Operator-facing changes ready only on the operator's record [test]

A fixture pull request touching a listed operator-facing path is not ready
with no record and with a record naming an earlier head, and is ready with
one naming its current head; one touching no listed path, and every pull
request with the list empty, is judged as before.

### REQ-C1.8 — Config from the session row [test]

A session with a wrong or missing overlay variable still resolves its own
program's config.

### REQ-C1.9 — Panel lines from the store [test]

In a fixture store with open units, an Awaiting-input item and a ready pull
request, the panel shows one line per unit, waiting item and ready pull
request, each with the time its record was last read, and no session handle,
scope, count or health line; a unit with no record shows as unknown, never
idle.

## REQ-D — The guard model

### REQ-D1.1 — One engine at every hook [test]

The hook is registered for every session type (headless worker, tmux
session, tower, mission control, subagent; a profile check); each logged
decision carries an input digest; a call from a session with no row asks.

### REQ-D1.10 — Tier order and the four-kind floor (supersedes REQ-D1.2's entry) [test]

Fixtures where two tiers would disagree resolve by the stated order; a floor
act of each of the four kinds is denied even when the policy data and a verb
would allow it; a merge the operator turned on through human-gates passes the floor,
and with nothing turned on it is held; a call outside the four kinds (a local
rebase, a plain push of an ordinary branch, a read of a settings file) passes
the floor to the later tiers; a call that defines an alias or setting inline
is judged by the act it resolves to; a call whose act cannot be worked out
asks, and the ask names each kind it may be.

### REQ-D1.3 — Floor in settings too [test]

A profile check fails any shipped profile missing a floor deny or ask rule.

### REQ-D1.4 — Only irreversible or outward acts blocked [test]

Reversible local fixtures (in-worktree writes, builds, tests, commits on the
unit branch) are allowed and logged; outward fixtures go to a verb or ask.

### REQ-D1.5 — Sandbox profile [test + manual]

The profile check confirms the write list, the mask over every forge
credential source, unsandboxed retry off and the required flag, and a launch
on a sandbox-capable host whose sandbox fails to start is refused (test); on a sandbox host a write outside the
worktree and a mission-control repository write are refused by the OS
(manual, Task 7.1's report).

### REQ-D1.11 — Outward acts only through verbs (supersedes REQ-D1.6's entry) [test + manual]

Each verb refuses arguments outside its schema or not matching the session's
row exactly; the message verb refuses a person as recipient without an
approval record; no verb writes an approval record; the review verb posts a
comment review from a file, refuses an approving or changes-requested review,
and on a person's pull request refuses without a matching approval record;
reading its body file is not judged a repository write; on a host with no
sandbox an outward act in shell text is refused (test); on a sandbox host a
shell push finds no credential (manual, Task 7.1's report).

### REQ-D1.14 — Every gate outside the floor has a named home, and a gap holds the guards (supersedes REQ-D1.12's entry) [test]

Task 6's gate list names every human gate of the human-gates list outside
the floor, with its mechanism or an open-gap record, and a check fails when
a row is missing; the shell guards' removal is refused while the list
holds an open-gap row (Task 16); a release worker's push of a merged
release pull request's version tag and its release creation pass, and the
same from another session kind, for an open release pull request, for
another version or with the forge unreadable is refused, as is any other
tag push; a branch push is judged as before; the release script, run
against a fixture core, makes its tag push, release creation and pull
request relabel through the verbs and none from shell text; the doctor
prints a fixture repository whose forge rules lack a direct-push,
force-push or deletion hold or cannot be read, and nothing for
one holding all three; the engine's live switch refuses that repository
without an operator approval record and turns on with one.

### REQ-D1.15 — Push judges resolved refs, and a published spec branch follows main (supersedes REQ-D1.7's entry) [test]

Every push fixture targeting a protected or foreign branch (the 2026-11-27
option-swallow and brace or glob forms, and every push spelling in the
guard-coverage corpus) is refused; the unit's own branch pushes; the kickoff
publish pushes a spec branch only through the core's push command with the
operator's sign-off record for that branch and commit, and a reused record,
another commit, another branch or a missing record is refused, save a
fast-forward bringing the default branch's tip onto a spec branch already on
the forge, which passes with no record for the session whose row names the
branch: one where the default branch never touched the spec's directory, a
second one on top of the first, one for a new spec whose folder the default
branch does not hold, one where the default branch deleted a folder the
branch's history also once lacked (the signed text kept), and a fixture of
the 2026-12-04 history, where the merge conflicted in the spec's directory,
the signed side was kept, and the default branch's spec directory is the
one at an earlier commit of the branch. It is refused for a session whose
row names another branch, when the default branch moved after the merge
(the refusal's path the same session's push verb), where a path outside the
spec's directory that both sides changed holds their merge (and passes once
it holds the default branch's side), and in these fixtures: the spec's directory under the pushed head differs from the one
under the forge's head (a changed file, and an added one); a path outside it
differs from both the forge's head and the default branch's tip (changed
content, and a deletion); the default branch adds a line to the spec that no
commit reachable from the forge's head holds; and each file of the default
branch's spec directory matches some commit of the branch while the
directory as a whole matches none. The refusals of the first and last two
carry the sign-off record as their path (REQ-D1.16). Each redirecting
setting (a second URL, a rewritten URL, a remote helper, a replaced ssh
command, a proxy command) read from the user's or the system's git
configuration refuses none of the passing pushes; the same setting read
from the repository's or the worktree's configuration, on the call, in the
call's environment, or from a user configuration the environment repoints
at another file (one in the repository, and one outside it), is refused.

### REQ-D1.16 — A refusal carries the path, never a command for the operator [test]

A check reads every refusal the suite's fixtures draw from the engine and
the typed verbs (one no fixture draws is a stated gap, D-45): one
outside the floor's four kinds whose path field is empty fails it, as does
one whose path names a verb or a kind of session the core does not have;
one naming a verb, a kind of session, or an approval record of a gate on
REQ-D1.14's list passes; a floor refusal is not held to it.

### REQ-D1.8 — Parser tier fails closed [test]

Fixtures with each non-literal word class in a command position and in a
judged argument, a redirection target, a here-document, an option the
allow-list does not name, and a run of a file the session wrote all ask;
literal allow-list commands are allowed.

### REQ-D1.13 — Shell guards removed only after a clean span (supersedes REQ-D1.9's entry) [test + manual]

Task 16's record shows at least 7 days in a row of the engine's and the shell
guards' decisions side by side, live days counted, with zero floor
disagreements and a decision from every session type, and the operator's
recorded go before the removal commit; Task 8's fixture shows the guards
logging beside the live engine and blocking nothing.

## REQ-E — The approval flow

### REQ-E1.1 — Routine classes as policy data [test]

Each routine class has allow fixtures and near-miss fixtures that ask (a
reply on a thread a person has posted in among them); changing the policy
data changes the decision with no code change; a policy entry naming a floor
act is rejected at load and the previous policy kept.

### REQ-E1.2 — The engine answers [test]

A decidable call is answered by the engine with a logged decision and no
prompt reaches an owner.

### REQ-E1.14 — Whole prompts, inbox states, redelivery, the hub before the operator (supersedes REQ-E1.3's entry) [test + manual]

A prompt larger than any display cap is stored and delivered whole; delivery
repeats until acknowledged; a prompt from a session with no owner reaches its
program's mission control, else the escalation hub's mission control, and
the operator only when the hub's is not live, the setting names none or
the asking program is the hub (test); in service mode the timed fixture
meets the configured bound on a real host (manual).

### REQ-E1.15 — Escalation through the hub and per-program visibility (supersedes REQ-E1.4's entry) [test]

An unanswered prompt is raised to the escalation hub's mission control at
its timer and reaches the notification seam at twice it, and at its timer
with no hub or with the hub as its owner, on time in service mode and at
the next core call in direct mode; a program's listing excludes another
program's prompts; the hub's lists a prompt it owns with its text, one
raised to it with only its program, asking session and wait, and no
other.

### REQ-E1.5 — Approvals as records [test]

A relayed go with a matching record performs its act; a mismatched hash, a
mismatched commit, a reused single-use record, an expired scope and a missing
record are each refused; a record write attempted by a model session (an
argument rather than a harness-delivered answer) is refused.

### REQ-E1.19 — Request ledger carried, closed only on an outcome the operator has seen (supersedes REQ-E1.8's entry) [test + manual]

control-plane REQ-J's verification entries are carried as fixtures over the
store, listed by ID in Task 13's fixture index. An operator message with a
token, an email address and a phone number, typed into a mission control
and into a worker, is stored whole by the receiving hook, before the
fixture turn acts and with no call from the session, with only those values
masked and its time, and the stored form fails a check if an unmasked value
appears. A selection makes one row, its answer record, with the question
and the chosen option's whole text, and no second row; left with no close
it is an open ask, listed and raised like any other, and it closes as
asking for nothing only on a stated reason. A fixture message from another
session is captured, listed and raised, brings no outcome item, and closes
on an answer to its sender, or on a stated reason only where it asks for
nothing. Setting
a request's words into a relay bound for another host, or into a file under
a repository, is refused, and the id alone passes. A launch naming no
record is refused, and one naming a record the store does not hold; a
message typed into a session launched for a request is attached to its
thread and is a row of its own; a later message a session attaches to a
request is delivered by the core, its stored words in an inbox item, to the
live fixture worker launched for that request, and that worker's retire is
refused while it is unread; an ask's close call is refused while a later
operator message in the session holding it is unsorted, and passes once it
is attached, closed or marked an ask of its own by that session, a message
that arrives after the call blocking nothing; the outcome of an ask a
since-retired fixture worker received is shown in its owner's session,
where the operator's next message marks it seen, and that session holds the
ask: its close call there is refused over an unsorted operator message that
arrived there after the takeover, passes once that message is sorted, and
is blocked by nothing that arrived there before the takeover, unsorted or
not; after a fixture handover of that mission control its successor holds
the ask, shows its outcome and makes the close call, the predecessor's
call refused; a brief holding a selection's words gives its session no
answer record and no approval; a launch brief, a handover brief, a steer
and a relay naming a request each hold its stored words and its whole
thread quoted, set there by the core, a later correction among them, and
each holding a paraphrase alone is refused. A message with two asks
recorded, each a span of its words (a span not in the message is refused),
stays open when one ask closes and closes when both have, each with its own
outcome item; one evidence record cited for one ask closes no other. A row
closed as asking for nothing, with a reason, brings no item, and with no
reason is refused; a plain question answered in the next turn within the
bound closes at the operator's next message there with no item; one
answered three turns later, and one answered in a turn past the bound, each
bring an answer item and close as an outcome does; a fixture of twenty
acknowledgements and selections so closed brings no item and one status
line holding their count and first words. Closing an ask (a feedback
message, or a row with no kind named) is refused on a worker's result text
or a session's word, on a merged pull request, a reply or a passing check
before the outcome item was shown, on evidence the core cannot read at its
source, on evidence for a visible outcome with no image, whole when its
words pass `outcome_item_max_chars`, and while the operator's next message or
selection in that session has not come after the outcome item was shown
there (a message typed into another session does not count); it closes once
it has. The outcome item holds the ask's words, the outcome and a pointer
to its evidence within the bound, is delivered to the session that received
the ask and after a fixture handover to the one holding its name, and a
session's own turn text naming the outcome counts as no showing; with more
outcomes waiting than `outcome_items_per_message`, one message of the operator's marks
only those shown as seen and the rest are shown after it; an item unseen at
the timer on the fake clock is shown in the program's mission control, then
in the escalation hub's with its words whole, a message of the operator's
there marks it seen, and unseen still it ends in a push. A request marked
parked and one that became a follow-up are each still open and listed. The
wake's list shows for fixture requests each state of work: none, a relay
unread, a relay read, a session launched before and after its first turn,
and a pull request; at the timer a request with none, with a relay unread
and with a launched session whose first turn never ran is each raised to
its owner and escalated as a due follow-up is, and one with a relay read or
a pull request is not; one open past `request_overdue_window` is raised and
pushed once whatever its work (two fixtures carry the audited words, "over
the weekend" and "somewhat urgent", with a pull request open and no date
set; a third has its outcome item shown and unseen, and brings both that
item's push at the timer's end and its own overdue push), a second overdue
one
is pushed once itself, and while any stays overdue exactly one combined
push per program follows each further window, naming how many are open and
the oldest. Closing a
problem report without the record of its fix is refused, as is naming a
record absent from this program's store and from the fixture forge; one
present in either closes it. A fixture
commitment with a date and no request is refused; a request open at its own
date, and one open at its commitment's, is raised to its owner and shown to
the operator with no call from a session, its new date shown when recorded,
the raised item staying until that date or the request's close, and one
closed before the date raises nothing. The reopen
verb reopens a closed request and its change is shown as an outcome is; a
fixture question withdrawn after it was shown reopens with no call from a
session; one withdrawn before it was shown does not. A request to retire a
fixture worker holding an open request is refused, naming it, until its
owner has read the item carrying it, and a fixture worker whose process
ends leaves that item with its owner. The export lists open and closed
problem reports with what each close named. Manual, on a real host and recorded with the host and the
harness version: a message the operator types into an attended mission
control and into a worker, and a selector answer, each appear in the ledger
before that turn's first tool call. An answer pending at a handover is an
open request in the successor's picture (a take without it is refused) and is shown again;
a message typed before it was shown does not close it. A write of the ledger
or its text export under a repository path is refused.

### REQ-E1.7 — Event dedupe carried [test]

control-plane REQ-D's verification entries are carried as fixtures over the
store, listed by ID in Task 10's fixture index.

### REQ-E1.9 — Answers travel whole or are refused [test]

An answer longer than any display or frame cap is stored and delivered whole
in direct and service mode; an answer the channel cannot carry whole is
refused with the sender told, and no fixture answer arrives cut.

### REQ-E1.10 — An operator's answer is its own record [test]

An operator's answer given in one session reaches the asking session as an
answer record carrying the quoted words, time, question id, asking session
and text hash, with no session relaying it; an answer record written by a
model session (an argument rather
than a harness-delivered answer) is refused, and so is one delivered a second
time or to another session.

### REQ-E1.11 — Operator-bound questions checked before shown [test]

A selector or relayed question holding an identifier, a bracketed section
label, two asks, or an option with no consequence or limit, in its question
text, labels or descriptions, is returned to its session with the reason and
never shown, and so is one the check cannot parse; a conforming one passes;
the check reads its rules from the installed interaction-style rule block, and
a fixture change to that block changes its verdict.

### REQ-E1.17 — Into the operator's session, only what comes from a record (supersedes REQ-E1.12's entry) [test]

A fixture peer message and a prompt whose owner is another session are each
stored, start no turn and raise no push, and are listed when the attended
session asks; a prompt and a result that session owns, a due follow-up
owned by the role it holds, the outcome, the reopening and a missed date of
a request of the operator's (REQ-E1.19), a question from the
question path, an answer record to its own question, a fired escalation, a
recorded failure and readiness records of a ready and of a merged pull
request are each delivered; a session with a launch record is not attended
whatever argument it passes, one with none is, and so is the successor that
takes an attended session's place; a call to the harness's messaging tool
and to its notification tool, aimed at an attended session and at the
operator, is refused by the engine; a message the core cannot place is
refused with its sender told; a question holding a fenced command, or a
code span the parser reads as a command with an argument, is returned to
its session, a refusal logged for the asking session named in it or not,
and is delivered only when the floor holds the command for that session: one
command the floor holds for one fixture session and not for another is
delivered from the first and returned to the second, and a command whose
act the floor cannot work out is returned.

### REQ-E1.13 — A refused core verb is recorded and raised by the core [test]

A fixture denial event for a core verb the engine allowed writes a
decision-log entry with the session, verb and reason, a token-shaped value
redacted; a denial event for a call that is not a core verb writes none;
two refusals of one verb for a program's mission control raise one failure
naming the program, the session kind and the verb; the doctor prints it; a
worker's success of that verb does not clear it, and a mission control's
does.

### REQ-E1.16 — A refusal closes as fixed only on its replay [test]

Each decision-log entry carries a call digest, equal for two fixture
sessions of one kind making the same call and different across kinds; a
follow-up opened over a fixture refusal is refused closure as fixed on a
session's word, on an allowing entry for another call, for the same call
from another session kind, from another host, and on one the harness then
refused, and closes on a later allowing entry for the same call there,
cited, or on an operator record; one opened over no entry closes as before.

### REQ-E1.18 — A due follow-up still open is raised [test]

A fixture follow-up still open on the day its trigger names on the fake
clock, and one whose named event is recorded, and not one a day early, one
whose event is not recorded or one closed before, each becomes one inbox
item for its program's mission-control role, delivered, redelivered until
read, and escalated as REQ-E1.15 escalates a prompt, from when it fell due,
the escalation hub shown only its program and its wait; after a fixture
handover it reaches the session holding the name, never the predecessor's
address, and with no session holding the name it goes to the next in
REQ-E1.14's order; relayed to another program it stays open, with its
trigger, in the inbox it was in; it closes when the follow-up closes or its
trigger is changed to a later day, and a second timer pass makes no second
item.

## REQ-F — Process lifecycle

### REQ-F1.1 — One row, atomic lifecycle [test]

Recover and relaunch keep the owner; a completed row is never removed while
its fixture process lives; a crash mid-transaction leaves the prior state.

### REQ-F1.2 — Supervisor owns pipes and groups [test]

A large frame write does not interleave; stop ends every process of the
worker's group in a fixture with a grandchild.

### REQ-F1.3 — Liveness from the recorded process [test]

Liveness of a fixture worker is answered with no process-table scan.

### REQ-F1.4 — Moving onto a new install [test + manual]

After a simulated update the daemon re-execs and new sessions carry the new
root (test); on this host a real update leaves no stale-root session unraised
(manual).

### REQ-F1.5 — Clean up only on proof of death, on a schedule [test]

A fixture worker that is old, idle or on a loaded host but alive, or whose
evidence is unclear, is reported and left running, and raised again after the
configured number of intervals; one whose process exited and whose branch is
pushed is collected at the next interval, as is one whose owner is gone with a
clean, pushed worktree nothing holds open; a reused process id with another
start time is never taken for the worker; evidence that changes before the act
stops it; started processes are ended or named; a removed worktree's untracked
and ignored files are in the reclaim folder; each collection and each candidate
left running is logged.

### REQ-F1.6 — A worker's result kept until its owner reads it [test]

A fixture worker's result longer than any display cap is in its owner's
inbox whole, a token-shaped value redacted, is redelivered until read and
escalates at its timer; a turn ended by an error, or by the process ending
with no result, leaves an item saying so; the item is still there after the
worker's row is collected; a session's retire is refused while it is
unread, naming it, and passes once read; a status of completed alone does
not let it pass; the scheduled collection of a dead worker is not held. A
worker launched for a program with no mission control has its launcher as
owner: its prompts and result are in the launcher's inbox and it is listed
under the launcher's program only; once the launcher's row is retired its
next item goes by REQ-E1.14's order. An item for a program's mission-control
role stored before a handover is delivered to the session holding the name
after it, and one delivered to the predecessor and unread is listed in the
successor's brief and read once.

### REQ-F1.7 — Long-lived processes recorded with their root [test]

A fixture update ends a recorded loop on the old root, its child included,
before its replacement starts; one that will not end is raised as a
failure, and so is a recorded process whose root is not the installed one;
a fixture program's due escalation fires at a core call made by another
program's session, which is shown nothing of it; the doctor prints each
program's recorded processes with their roots, and "none" for a program
with none.

## REQ-G — Cost and throughput

### REQ-G1.1 — Diff-sized lenses, stop on an empty pass [test]

A fixture loop stops on its first non-applying pass; a later pass's lens set
covers only the previous pass's changed files.

### REQ-G1.2 — Round cap and wall-clock budget [test]

Reaching the cap or the budget records the outcome and runs no further pass.

### REQ-G1.3 — Hosted review once per final head [test]

A readiness fixture with a hosted-review run on a non-final head, with no code
fix round between, reports the defect.

### REQ-G1.4 — Test-time budget on touched files [test]

An untouched file over budget is retried once and reported; a touched file
over budget fails.

### REQ-G1.19 — Where the changed-files rule holds [test]

With one fixture report holding a file over the limit: a pull request that did not
change the file passes, the file run once more alone and named in the output; a
pull request that changed it fails; a run of the default branch fails, whatever its
last commit changed. A pull request that changed no test file fails on a mean per
file, and on a slowest shard, at its limit. A pull request whose diff cannot be
read fails on the file over the limit. A retry that cannot be run is named in the
output, and the pull request passes; so does one whose retry fails. A local run warns and passes. No case starts
the suite.

### REQ-G1.16 — One launch admission check that reads the purpose (supersedes REQ-G1.11's entry) [test]

An unreadable or refused usage, load, session or readiness read holds launches
and raises an event; a launch held by two inputs gets one refusal naming both;
at the landing hold's value a new unit's launch is refused and a launch onto an
open pull request is not; an operator-asked launch, recorded first, passes the
usage ladder, the bound and the landing hold but never an unreadable read, and
one whose record cannot be written is refused; the side-by-side comparison
against the launch script's two holds passes.

With a fixture goals list, a launch that may change a repository starts with a
listed goal and with a stated reason, each on its row before the session
starts, and is refused with neither, with a goal the list lacks, and when the
row cannot be written, the refusal naming the listed goals; one also held by
the host-wide bound gets one refusal naming both; the operator-asked pass does
not pass it. A relaunch, a launch onto an open pull request and a child take
the recorded goal unless they name their own, and a child whose starter has
none is asked; an `/orchestrate` worker takes the goal its spec is listed
under, and its spec as the reason where there is none or the list is
unreadable; a relaunch whose recorded goal has left the list starts, and so
does one with a recorded goal while the setting cannot be read. A launch put in
the usage hold's queue is refused there with neither, with a goal the list
lacks, and with a goal while the list cannot be read, and nothing is queued;
one queued is replayed with the goal or reason it was queued with, also when
that goal has left the list since, and one queued with neither while no list
was configured is replayed once one is. A launch sent to a fixture second host
has its goal on its row there; one with a reason has there only that a reason
was given and which launch holds it, starts, is relaunched and is replayed from
that host's queue, and none of the reason's words is in anything sent or stored
there, while they can be read on the sending host under that launch; where the
sending host cannot write them, the launch is refused and nothing is sent. A
mission control, its successor, a tower and an orchestrator are asked nothing;
a launch with no profile is asked. Each of the three launch scripts (mission
control's, the flight's and the offload's) refuses a launch giving neither.
With the list unreadable a launch naming a goal is held and raises an event,
and one giving neither is refused with a message that says the list cannot be
read; with the setting unreadable a launch naming a goal or nothing is held and
raises an event; one stating a reason starts in both. With no list nothing is
asked, a goal given is recorded, and the doctor says so. A list named by a
repository's own settings is ignored, and no case changes the list file.

### REQ-G1.17 — A signed task starts only through /orchestrate [test]

A fixture launch naming an undispatched, unfinished task of a Ready spec, and
of an Active one, is refused, naming the `/orchestrate` step, when the task is
in its scope and in its brief's opening `/execute-task` line, with and without
a goals list, and through each of the three launch scripts, the flight's when
the caller's ask opens with that line; one with no profile is refused too; so
is one with a reason, an operator-asked one, one whose task branch, marker or
session name was made by hand, one for a dispatched task on another branch, one
whose own branch marks the spec Draft or the task finished while the default
branch holds neither, and one whose spec's status or task's state cannot be
read. The dispatch verb records and starts the same task, and refuses one whose
dependencies are unmet, whose spec changed since its sign-off or that a worker
already has, writing no record; a launch that fails after the record leaves the
task undispatched. These start: a relaunch and a review of a dispatched task,
on this host and on a fixture second one; a launch onto a pull request already
open; a launch naming a finished task or a task of a Draft spec; an
orchestrator; a task in flight when the switch turned on. So does a launch that
names no task of a signed spec, on a stated reason and the record it serves
(REQ-E1.19). A store rebuilt from its exports still holds the record.

### REQ-G1.18 — Signed work under another name is held at the ready flip [test]

A fixture pull request claiming an undispatched, unfinished signed task by a
trailer, by its description's task line and by its branch's name is not ready
each time, naming the task; it is ready with an operator record for its current
head and not with one for an earlier head; one whose description or commits
cannot be read is not ready, nor is one whose own changes mark the spec Draft
or the task finished while the default branch holds neither. One whose task was
dispatched to its branch, one claiming a finished task or a Draft spec's, one
that changes only specs, and one that claims no task but changes a file a
signed task lists, are judged as before. The status verb lists fixture launches
of each group inside the seven days and none older, each with its recorded
words, and one whose reason is held on another host with the launch that holds
it. While REQ-G1.17's switch is off no claim is judged for a ready flip and the
shadow window stays unopened; the suspects are listed with that switch and this
rule's own both off; a pull request of a task in flight when that switch turns
on is judged as before. The list shows as a suspect, with its files and tasks,
a fixture pull request that claims no task, or only a finished one, and changes
a path an unfinished signed task names in its Deliverables, open and merged
alike; it is ready as before. A merged one stays shown when another pull
request finishes the task after it, and one in a second repository of the
program is shown for a task that belongs there, by a plan held in the first.
Not shown are one claiming an unfinished signed task, before its merge and
after, as one `/orchestrate` dispatched does, one changing only a path a
finished task or a Draft spec's names, one changing a file whose path merely
contains a named one, any for a task that names no path, one changing a file of
the same path in a repository the task does not belong to, one in a repository
outside the program, one merged before the task was signed, one closed
unmerged, and one merged before the seven days. The plan is read from the
default branch, not the pull request's own. A plan with a file missing or
unreadable, and a pull request whose claim or changed files cannot be read, are
each a line saying so, and hold no ready flip that was not held before.

### REQ-G1.6 — Tiers resolved per launch kind and step [test]

Resolver fixtures cover each launch kind and step kind; a change to
a cost measure's default (REQ-H1.16) without a cited measurement fails the
defaults check.

### REQ-G1.7 — Idle end and measured handover threshold [test]

A worker whose wait passes the cache lifetime ends and is relaunched from a
generated brief; the threshold default cites its measurement.

### REQ-G1.9 — Slices measured after going live (supersedes REQ-G1.8's entry) [manual]

Task 1's baseline and Task 16's report exist with each measure before and
after; each slice's report is recorded in its go-live task after it decides
live; a measure that did not move is raised to the operator as an
Awaiting-input entry on each go-live task waiting on that slice before it is
dispatched, as the report records.

### REQ-G1.10 — A review pass runs its gates once [test]

In a fixture pass that applies three fixes the gates run once, after the
third; a gate that fails there is run again after its fix, before the pass
ends.

## REQ-H — Migration and safety

### REQ-H1.1 — Offline replay first [test]

The replay prints its per-tier report over a recorded window and exits
non-zero when a must-never-allow fixture is allowed.

### REQ-H1.12 — Merged dark, live only after a clean window (supersedes REQ-H1.5's entry) [test + manual]

Each slice task's fixtures run the guard corpus and the replay with its live
switch off and find every decision equal to the path it replaces; they show
the core turning the switch on itself only once the window closed clean and
the must-allow set passed, a session's attempt to set it refused, and each
turn on or off logged and reported, and a two-step switch on for its one
program only until the first step's report is recorded, and an operator
approval record switching a slice live early (the must-allow set passing) or
back, with no session able to do either, and no early go-live while its
setting is off (test). A window open at twice its length raises an
Awaiting-input entry (test). Each go-live task's record cites its shadow
window (its configured length, by REQ-H1.12's defaults; for Tasks 7 and 8 at
least one decision from every session type) and its clean close under
REQ-H1.14 (manual). The two checks that carry no switch have their own entry,
REQ-H1.16.

### REQ-H1.16 — Two CI checks apply once merged [test]

With every live switch off, a fixture pull request that changed a test file over
its budget fails and one that did not is not failed by it (REQ-G1.4's entry),
and a changed cost default with no cited measurement fails the defaults check
(REQ-G1.6's entry). The live-switch registrations name the launch admission
check and the model tiers and neither of the two checks, and a search of the
hooks, the core's verbs and the launch scripts finds no call to either by
itself. The defaults check passes a change that cites its measurement, one that
only rewords a comment beside a listed default, and one to a default outside its
committed list of settings. It fails a second change to a listed default that
leaves its earlier citation and the file it names as they were, and one that
names a file not committed. It fails where what changed cannot be read, and on a
list that leaves out a cost measure D-17 names or gives one neither a setting nor
the words that it has none.

### REQ-H1.13 — A window restarts on its check, not on a release, and the old one stays in view (supersedes REQ-H1.11's entry) [test]

Each fixture is an executable built from a source tree by the build path the
release uses. Two fixture builds from checkouts at different paths that differ
only outside the packages the slice's registration names (another package
changed, another version string) judge one version: with sessions of both
builds observing in turn, an open clean window keeps its opening and its
observations, a closed clean window stays closed, an unclean one stays
unclean, and a live switch stays live. A fixture build that changes one file
of the slice's own package, a comment included, or adds or removes one, ends
an open window and a closed one, clean or unclean, a new one opening at the
next input with no tally carried over and closing no sooner than its whole
length, and turns a live switch off; so does a changed rule block with the
code unchanged. A build that changes only a judging package ends the window
the same way and leaves a live switch on, a slice live everywhere opening no
new window. A window holding no version, or no judging digest, ends when the
first is recorded. A switch the operator turned off stays off through each.
After an unclean window and a second one end, the turn's printed line for the
third, and the report of the switch turning on, show the dates, counts and
recorded digests of both, and one operator report names what the first was
unclean on and which digest changed. A test file or a `testdata/` file added
to or changed in a named package leaves its digest as it was. A development
build and a release build of one tree record the same version. The merge-class
check, under every automatic class, refuses a fixture pull request that
touches a named package's file or test file, a slice's rules, the
registrations, the live-switch mechanism or the rulings file, whatever its
size; one that ends a window is marked with the slice's name (Task 1.9).

### REQ-H1.14 — What spoils a window [test + manual]

Fixtures in each slice kind's window (test). *Permission slices:* a floor act
allowed by the engine, a call the replaced path refused on a floor ground, and
an unread call allowed by the engine each spoil the window, as does a call
holding a sure floor act beside an unread part; a stricter answer does not
(Task 1.9). *Sandbox profile, unread:* an unread call is logged and tallied as
unread and the window does not close clean until its sample is reviewed; a
review by the session running the go-live task, one of calls the core did not
draw and one short of the drawn sample are each refused, and a second draw is
too; a first verdict on a drawn call stands when its review is refused; an
unstopped floor act allowed after the draw spoils the window; a drawn call
reviewed as a floor act that nothing stopped, one the operator rules a floor
act or cannot judge, and one whose text cannot be read, each spoil the window;
one the reader could not judge holds the window open until the operator rules,
and leaves it clean when ruled harmless; a ruling in a local file, on a
branch, in a repository the checkout's remote was pointed at, for a call not
drawn or judged by its reader, or merged before the call was shown is not
counted; an unread call's text is still there while a ruling on it is awaited,
and gone once the review and every ruling are recorded or the window ends;
with fewer unread calls than the sample's size, all are drawn, and with none
the window closes with no review; a window at the limit's unread share closes
and one just over it does not, saying so, and stays free of any difference;
the shipped limit is 5 in 100 and the shipped sample 60, and either set in
another layer, or in a root the caller names, is not read; a window with no
recorded proof for its own host and profile version, or with another's, does
not close; the close prints every uncounted tally, and it and the slice report
the unread share, by session type too (Task 1.9). *Sandbox profile, stopped:*
a floor act, and an unread call, are logged and tallied as stopped where the
window closes, or ends, holding a guard's denial of that very call, by its
session and tool-use id, or a recorded real-sandbox run showing a profile rule
stop the same act by the same tool and path or credential, the record arriving
before or after the call; without either, with a denial of another call of the
same text, for an act of the same kind by a route that needs no hidden
credential, or for a call with a second floor act no rule stops, a floor act
leaves the window unclean; an unread call without a guard's denial stays
tallied as unread (Task 7.2). *Replacing slices:* a difference matching a
listed entry is logged and tallied under that entry and the window stays
clean; one matching none spoils it, as does one a session describes as
intended; an entry naming no live requirement, and one with no excused case or
no near miss, fails a check (Task 1.9). A step run refused only for its
correction record is excused, and one that, the correction left out, still
differs by no listed entry is not (Task 11.2); a loop with every sign of a
late record is excused, and one missing any single sign, or stored with no
start head, is not (Task 14.2). *No-path slice:* only a refusal of a
must-allow case spoils it (Task 1.9). The real-sandbox run is recorded on a
sandbox-capable host (manual, Task 7.2).

### REQ-H1.17 — What the step machine's trial counts [test]

*Not compared:* in a fixture run the machine refuses a step by no listed entry,
and the trial's write to the store fails at the next completion. The run's
completion after that is a difference, the one passed over is tallied as
uncounted with the reason "not compared", and a third completion agrees. The
same run with every completion compared counts the refusal once. A completion
the machine itself refuses and the trial never compares is tallied as uncounted,
and the run's next completion agrees. *Excused or not:* each of these refusals
is logged as intended and leaves the window clean: a loop inside the step's
times whose last pass applied a change; one whose last pass applied nothing,
with the step's end head past that pass's; and a command step whose two heads
differ, behind a clean review or behind one recorded as applied with no loop. A
lone failed review whose two heads differ is excused too. A review recorded as applied with no loop
recorded, or one holding no pass, and nothing behind it, spoils the window, and
so does each of the three beside a refusal no entry lists. *Loop records:* a one-pass loop recorded
as self-review records it is read by the step machine and adds nothing to the
review loop's window; a fixture copy of the `polish` or the `self-review` skill
that leaves out a verb that starts the loop, begins or ends a pass, or ends the
loop fails the check. A loop started as one pass refuses a second, and a
self-review run as a pass of `polish` records none. A completion whose loop
record cannot be read is tallied as uncounted by the run's next compared
completion, and is a difference where the
machine also refuses it, or a step whose refusal counts with it, for a reason no
entry lists.

### REQ-H1.15 — The core's turn, slice by slice, the engine held [test + manual]

A turn run by a build whose version is not the one a passing window recorded
leaves the switch off and says why, as does the engine's when its must-allow
run judged another version; a fixture that stops a slice between its log entry
and its shadow record leaves the entry and no shadow record (each slice's own
fixture, before its turn). With the hold in the engine's registration, a turn
naming the engine and an operator's early go-live each leave its switch off
and name the hold, a switch already on reads as off and stays off once the
hold is removed, and an act turning it off still works; a turn naming no slice
is refused (test, Task 1.9). Each go-live task's record names the installed
release its turn ran on and each fix its parked entry lists or has listed,
with the merge that took it off, held by that release (manual).

### REQ-H1.3 — Kill switch [test]

The switch, thrown on an operator approval record, returns a fixture session
to the retained shell path with the engine left in shadow; the floor still
denies afterwards; a throw without a record is refused.

### REQ-H1.9 — Backup mode [test]

In a fixture with no executable present, an operator record turns the mode on
and a call is logged and deferred to the fixture permission rules; a turn-on
without a record is refused; a call of each floor kind is still denied or
asked; a state file or record written by a fixture session leaves the mode
off; past the fixture clock's expiry the mode is off with no act; the
default expiry is 1 hour in the defaults file and the options reference.

### REQ-H1.4 — Fixtures first, positive control [test]

Each policy and guard task's PR carries the step record of its fixture run
failing before the implementation landed; the positive control fails the
harness when the engine is replaced by an allow-all stub.

### REQ-H1.6 — The must-allow set gates every go-live [test]

Task 1.2's check fails on a fixture engine that refuses or asks about one
case, and on a case whose expected verb does not exist; a case the
must-never-allow set also holds is raised to the operator, not allowed; every
go-live task's record shows the check passing before its switch turned on.

### REQ-H1.7 — Side-by-side comparison before a shim replaces a body [test]

Task 3.1's harness passes a fixture script whose core version matches and
fails one whose output, error kind or exit code differs; the committed
comparison file regenerates identically; each script-moving slice's PR carries
its comparison passing.

### REQ-H1.8 — Per-call hook speed check [test]

The speed check fails a fixture hook slower than its shell original and
passes a faster one, on each platform of the matrix, judged by median over
the fixed run count against the shell median plus its run-to-run spread.

## REQ-I — Supersession

### REQ-I1.1 — control-plane superseded [test]

The validator passes control-plane with Status Superseded and its
`Superseded-by:` pointer.

### REQ-I1.2 — universal-binary Tasks 9 to 14 retired [test]

The validator passes universal-binary with each retired task (Tasks 9 to 14
at this sign-off) carrying an Out-of-scope reference bullet citing this
bundle, after its amendment's own kickoff sign-off.

### REQ-I1.3 — Guard mechanism replaced, approval rule amended [design-level]

The records superseding worker-permission-ergonomics REQ-F1.2 and
execution-backends D-5 cite this bundle's D-7; the amendment entries exist in
each bundle's changelog.

### REQ-I1.4 — Bootstrap shell decision superseded by note [test]

The check fails a fixture bundle with the superseded-by note removed and one
whose old decision wording changed, and passes the real bundle.

### REQ-I1.5 — Doctrine line reworded language-neutrally [test]

A token check shows every modal verb of the original line with its duty in
the reworded one; the docs page exists and the check aggregate passes.
