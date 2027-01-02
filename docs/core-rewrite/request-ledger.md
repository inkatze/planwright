# The request ledger

The core keeps every message a session receives, and an ask of the operator's
stays open until they have seen what became of it (`core/internal/ledger` over
`core/internal/store`; core-rewrite REQ-E1.19). Its live switch,
`request-ledger`, is off when merged ([the live switch](live-switch.md)):
until it turns on it shows, raises and refuses nothing. Its trial keeps the
messages of sessions that have a row, marked as the trial's, and counts any it
could not have kept.

## What is kept

The hook that receives a message stores it before the turn acts on it, whole,
with its time and the session it arrived in. Token-shaped values, email
addresses and phone numbers are masked first. No session is asked to log
anything. A selection is one row, its answer record
([the operator's answers](shadow-hook.md#the-operators-answers)), so it is
kept once those records are live too.

- What another session wrote is kept as that session's, under its own name.
- What the harness or planwright writes itself (a wake, an item the daemon
  delivers), the brief of a launch, and a steer to a session nobody types into
  are no message of the operator's.
- Nothing is kept from a hook the harness did not start.
- A message the store cannot take goes, masked, to the folder `aside/` beside
  the store under an id of its own. The next message, turn's end or core turn
  takes it in, and its owner is told. One whose session the store does not know
  yet waits there until the session registers, or until it would be overdue.

The words stay in the store. A row names its session and that session's
program, and belongs to whoever holds the program's name. When a
mission control ends with nobody in its place, the requests it held wait under
their program's name, and what raised them waits with them, save the operator's
notice that one is overdue. When a live worker ends, or the registry closes its
row, and no other takes its place, its owner is left an item, once, for each
open request typed into it.

## What a session does with it

`planwright request` is a session's work on the ledger; run alone it lists its
verbs. It acts as the session the harness runs it in, and refuses while the
ledger is off.

- **Sort.** A message is attached to an earlier request, marked an ask of its
  own, or closed. An attached message brings what was attached to it, and
  reaches every other live session launched for a message of the thread it
  joins. An ask cannot close while a later message of the operator's in
  the session holding it is unsorted.
- **Split.** A message with more than one ask has each recorded, a span of its
  words, and each closes on its own.
- **Close an ask** on evidence the core reads at its source: a pull request's
  state, a finished check, a file, a picture. What a session says is none.
  Something that can be seen needs a picture, and a problem needs the record
  that carries its fix, which the core looks up: a pull request, or a rule or
  a follow-up of the store.
- **Close the rest.** A message that asks for nothing closes on a reason, a
  question on the turn that answers it, another session's message on the
  message sent back.
- **Point at a refusal.** A request about a refused call names the refusal's
  entry in the decision log. It closes only on a later entry of this host's log
  that allowed the same call and that the harness did not then refuse, or on an
  operator record of the act `close-fixed`. Neither the refusal nor the
  later entry is the sandbox profile's, the question check's or a shell
  guard's. While the engine is in its trial, its entries are what it would have
  answered. No question asks for that act yet, so no such record is written.
- **Reopen** a request when what was shown under it was wrong.
- **Relay.** A message that names a request carries its words and its whole
  thread, quoted, set there by the core.

A session's launch through the daemon ([service mode](service-mode.md)) names
the record it serves: a request, a follow-up, a duty, a spec or a unit of one,
a release's pull request, or the program whose mission control it starts. One
that names none, or one that is not there, is refused. No planwright script
launches through the daemon yet. A launch for a request
names it in the brief, and the core sets the request's words and thread in.

The words of a request never leave this host: a verb that would send a text
carrying them refuses, naming the request.

## What the operator sees

At the end of a turn the core shows the operator, in the session that holds the
ask, what became of it: its words, the outcome and a pointer to the evidence.
Their next message there marks it seen, and only then does the ask close. One
line lists what the session closed as answered or as asking for nothing. A
session nobody types into is shown nothing; the item goes on to the program's
mission control, then to the escalation hub's, and ends in a push.

A turn that ends over an open request it received is recorded. With
`request_turn_end_hold` set to `enforce` its end is held once, naming the
requests.

An open request nobody has begun on is raised to its owner when the escalation
window passes; one open past `request_overdue_window` is raised whatever its
work, and pushed. For a message of a thread, the work that counts is what names
it or the thread's first message and, of the rest of the thread, only a live
session that has run a turn. The settings are in
[the options reference](../options-reference.md); none is read from a checkout.

A mission control's wake (`scripts/mc-wake.sh`) carries the program's open
requests, oldest first, and says so where the ledger cannot be read.

## Follow-ups

A follow-up belongs to a program and is due on a day, or once an event of a
kind it names is recorded after that trigger was set. Due and still open, it is
one item in the inbox of whoever holds the program's name, delivered and
escalated as a prompt is, timed from when it fell due; the escalation hub sees
its program and its wait. It ends when the follow-up closes or its trigger
moves to one yet to come. It closes on evidence as an ask does, and one opened
over a refusal as such a request does.

## Rules

`scripts/mc-rules.sh` writes the program's rule file as before. Once the
ledger is live for a program, the store also keeps every entry, listed from
outside every checkout, and a write carries two things more:

- **Its mark:** `--review <date>` for a rule to look at again, or
  `--standing` for one that stays.
- **What it replaces:** `add` passes `--replaces <id>` of a rule in force, or
  `--replaces nothing`. `supersede` names its rule already, and a withdrawal
  needs neither mark nor declaration.

A write that lacks one is refused and nothing is written. The `undo` command a
write prints carries what the reversal needs. Rules written before are taken
in as they are and count as undeclared. `planwright doctor rules` lists, for
each program, the rules past their review date, the undeclared ones with what
each lacks, and how many declare that they replace nothing.

If the file was written but the store could not be, the call warns and
succeeds; the next one takes the entry in, undeclared. The call warns as well
where the store reads the program's rules from another file than the one it
wrote, and the store then takes nothing of that entry.

## Handovers

Once the ledger is live for a program, the core writes the brief its next
mission control starts on, from the store alone: the rules in force with their
marks, then open units, requests with their words, commitments, follow-ups,
duties, live sessions with their owners and the unread inbox, each under its
own heading. A withdrawn rule is not among the rules, and a record that names
one shows the id and date of the rule that withdrew it.

`planwright handover` is the command behind it; run alone it lists its verbs.

- **Launch.** `scripts/mc-handover.sh launch` starts the successor on that brief
  and refuses a `--brief`; `scripts/mission-control-launch.sh` and the daemon
  start a mission control on no other text of a session's. What changed since
  the last brief is printed. A brief whose rules cannot be read is refused, and
  the failure raised.
- **Acknowledge.** The successor runs `planwright handover ack` with each open
  request and commitment it was given.
- **Take.** `take` and `resume` ask the core before anything moves. With
  `request_handover_refusal` set to `enforce`, a request or commitment neither
  acknowledged nor waived by an operator record of the act `waive-handover`
  refuses them; as shipped it is recorded, and the take goes on. No question
  asks for that act yet either. The name, the
  open requests, the unanswered questions and the unread inbox move together.
  An answer still queued for a session when its successor takes over is
  delivered to the successor. One that is in the brief too is seen twice.

A session the store cannot judge is held up only where takes are refused.

A store that is there and cannot be opened refuses a mission control's launch
on a brief, its take and its resume, with the switch off as well, since the
ledger may be on and only the store says so. Nothing moves, and the refusal
gives the reason, on the line before its last where `mc-handover.sh` refuses.
What to do goes by it:

- **The store is newer than the executable, or the two hold other
  migrations:** install the core this tree names with `scripts/core-fetch.sh`,
  run without arguments.
- **The store is open to other users, or is no regular file:** give its folder
  and its database back to their owner alone, or put the file itself in place
  of the link.
- **The store was busy:** try again.
- **The store is damaged:** the operator restores it from its last export
  ([rebuilding a lost store](sessions.md#rebuilding-a-lost-store)). An ask or
  a question that waited for the operator to see its outcome is open again.

## Waits

`planwright request wait` records that a worker the core launched waits for a
time or an event. A wait shorter than `prompt_cache_lifetime` is refused: the
worker waits in its turn. The daemon ends a waiting worker once its turn is
over and, when the wait ends, starts another in its place, on a brief of the
work, its open requests, its step records and its unread items. A wait nobody
can be started for is raised to the worker's owner.

## What it did

`planwright request counts` prints, for each of the last days, the requests
captured, closed by each kind of evidence and raised as unanswered, and in one
line how many turn ends and takes the two refusals covered. The counts stay in
the store. `planwright doctor ledger` names each ledger setting the checkout
gives a value that is ignored, and the arrivals no hook is proven to see.

## The kill switch

The kill switch stops the hold, the take's refusal and the raises, and leaves a
wake their count. Messages are still kept.

## Fixture index

The ledger keeps the meaning of control-plane's REQ-J with the changes of
REQ-E1.19. Each entry is checked by the tests named:

| control-plane entry | Tests |
| --- | --- |
| REQ-J1.1, capture on arrival | `TestALiveHookStoresEachMessage`, `TestALiveLedgerKeepsMessagesAndSelections`, `TestALaunchedSessionsSteersAreNotTheOperators`. A worker's prompt and a relayed question are items of the inbox ([service mode](service-mode.md)), which keeps them until they are answered |
| REQ-J1.2, sightings and the uncaptured kind | `TestTheDoctorNamesWhatTheLedgerPassesOver`. The receiving hook is the one sighting, so there is no pair to link; the probe on a real host is manual |
| REQ-J1.3, capture never blocks | `TestAMessageWithNoStoreIsKeptAsideOnceLive`, `TestAMessageKeptAsideComesInAtTheNext`, `TestAMessageKeptAsideComesInOnce`, `TestAMessageIsKeptWhenTheStoreCannotOpen` |
| REQ-J1.4, the record and its masking | `TestAMessageIsStoredWholeAndMasked`, `TestNoMessageIsKeptUnderARepository` |
| REQ-J1.5, close on checked evidence | `TestEvidenceIsReadAtItsSource`, `TestACloseIsRefusedWithoutItsEvidence`, `TestASessionClosesAnAskOnEvidence`, `TestASessionsMessageClosesOnAnAnswer`, `TestNothingAndQuestionsCloseWithNoItem` |
| REQ-J1.6, the turn-end hold | `TestATurnEndingOverAnOpenRequestIsRecorded`, `TestATurnsEndIsHeldOnlyWhereTheOperatorSaysSo` |
| REQ-J1.7, the handover reads the ledger | `TestATakeWaitsForEachRecordToBeAcknowledged`, `TestATakeIsHeldToItsAcknowledgements`, `TestAHandoverRefusesOverADatabaseItCannotRead`, `tests/test-mc-handover-core.sh` |
| REQ-J1.8, every wake reads the ledger | `TestAWakeCarriesTheOpenRequests`, `TestTheListSaysWhatWorkNamesARequest`. The panel does not draw the count of open requests yet |
| REQ-J1.9, an unanswered request is raised | `TestAnOverdueRequestIsPushed`, `TestAMissedDateIsShown`, `TestTheShippedLedgerSettingsAreRead`, `TestTheDoctorNamesWhatTheLedgerPassesOver` |
| REQ-J1.10, the kill switch | `TestAThrownKillSwitchKeepsTheRecordAndHoldsNothing`, `TestTheKillSwitchStandsTheTakesRefusalDown`, `TestAWakeCarriesTheOpenRequests` |
| REQ-J1.11, the counts | `TestTheLedgersDaysAreCounted`, `TestTheLedgersDaysArePrinted`. The comparison with the baseline is manual |
| REQ-J1.12, record-only as shipped | `TestATurnEndingOverAnOpenRequestIsRecorded`, `TestATakeInShadowRecordsAndRefusesNothing`, `TestTheDoctorNamesWhatTheLedgerPassesOver`, `TestTheLedgersDaysArePrinted` |

| core-rewrite entry | Tests |
| --- | --- |
| REQ-A1.11, a rule's mark and declaration | `TestARuleKeepsItsMarkAndDeclaration`, `TestARuleIsHeldToItsMarkAndDeclaration`, `TestTheMigrationBringsRulesInUndeclared` |
| REQ-C1.10, the generated brief and the take | `TestABriefHoldsEachRecordOfTheStore`, `TestABriefIsGeneratedAndCompared`, `TestAWithdrawnRuleIsShownAsWithdrawn`, `TestNoBriefWithoutItsRules`, `TestASuccessorIsLaunchedOnTheGeneratedBrief`, `TestAnOperatorRecordWaivesAnAcknowledgement`, `tests/test-mc-handover-core.sh` |
| REQ-E1.16, a refusal closes on its replay | `TestARefusalClosesAsFixedOnItsReplay`, `TestOnlyTheEnginesAndTheHarnessesEntriesCount`, `TestARequestOverARefusalClosesOnItsReplay`, `TestARestoredRefusalIsAnotherHosts` |
| REQ-E1.18, a due follow-up is raised | `TestADueFollowUpIsOneItem`, `TestADueFollowUpFollowsTheName`, `TestADueFollowUpEndsWithItsTriggerOrItsClose` |
| REQ-E1.19, the ledger's changes | `TestAnAskClosesOnceItsOutcomeIsSeen`, `TestEachAskOfAMessageClosesOnItsOwn`, `TestACloseWaitsForLaterMessagesToBeSorted`, `TestTheNextHolderOfAnAskClosesIt`, `TestAnAnswerPendingAtAHandoverIsShownAgain`, `TestAWithdrawnQuestionReopensItsRequest`, `TestALaunchNamesTheRecordItServes`, `TestARequestsWordsAreSetInByTheCore`, `TestASelectionIsOneRow`, `TestOutcomesAreShownAFewAtATime`, `TestAWorkersRequestsOutliveIt` |
| REQ-G1.7, the idle end and the threshold | `TestAShortWaitIsWaitedInTheTurn`, `TestAWaitingWorkerEndsAndIsStartedAgain`, `TestAWaitOutlivesAMove`, `TestAWaitNobodyIsStartedForIsRaised`, `TestAWaitedWorkerIsBriefedFromTheStore`, `TestTheHandoverSettingsCiteTheirMeasurement` |
