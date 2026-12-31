# Core rewrite — Tasks

**Status:** Ready
**Last reviewed:** 2026-12-25
**Format-version:** 2
**Execution:** derived — see the status render

The tasks follow the migration order D-14 sets, as D-25 amends it: the
offline replay first, then the shadow hook, then each slice's code merged
with its live switch off, and each slice going live through its own go-live
task (Task 7.1 for Task 7, and so on) behind its shadow window. Two checks of
Task 15 that judge a change only in the project's gate have no switch
(REQ-H1.16). Every policy
and guard task lands its failing fixtures first (REQ-H1.4). Tasks that touch
the engine, verbs, sandbox profile or parser get the write-time security
pass. The supersession bookkeeping (Task 2) lands before the engine goes live
(Task 8.1), so no two live specs own the approval engine. Estimated effort is
working time; a go-live task's calendar time is also its shadow window
(REQ-H1.12).

## Tasks

### Task 1 — Core skeleton, store schema and the offline replay

- **Deliverables:** The Go module and its build for every platform of
  universal-binary's CI platform matrix;
  the store schema (sessions, leases, events, prompts, inbox, approvals, rules,
  duties, step records, decision log) with migrations, and D-23's store-side
  upkeep (schema version, snapshot before migration, retention, write lock,
  caller identity from the harness, redaction, hook time limit); the decision engine as
  a pure function with its tier order and the floor; the must-never-allow
  fixture set drawn from every floor act in every spelling the guard-coverage
  corpus holds, plus a positive control; a broken-build harness (an allow-all
  engine stub, and a build with a named code home removed) that every refusal
  fixture is run against once; `planwright replay` over the recorded prompt
  envelopes of a window (a config setting), reporting the share settled per
  tier and every disagreement with what was answered, plus a synthetic
  envelope corpus committed for CI; the dependency-adoption record for Go, the
  SQLite build and mvdan/sh (FTS5 availability and licences recorded); the
  baseline of REQ-G1.8's measures at `docs/core-rewrite/baseline.md`,
  extending control-plane Task 1's, each measure with its method and
  collection command.
- **Done when:** the replay runs offline over the synthetic corpus in CI and
  over a recorded host window, printing its per-tier report; the replay exits
  non-zero when any must-never-allow fixture is allowed and the positive
  control shows it can; every refusal fixture fails against the broken-build
  harness; an unreadable, unknown-format or ambiguous input to the engine
  refuses or asks; the dependency list holds no database, queue or message
  client and the store opens in WAL mode with no service running; the engine's
  fixture suite runs in the repository's CI; the baseline file exists with
  each measure, its method and its command; no live session's behaviour
  changed.
- **Dependencies:** none
- **Citations:** D-2, D-4, D-14, D-15, D-23 · REQ-A1.3, REQ-A1.4, REQ-B1.2,
  REQ-B1.9, REQ-D1.1, REQ-D1.2, REQ-G1.8, REQ-H1.1, REQ-H1.4
- **Estimated effort:** 3 days

### Task 1.1 — Refuse bare mode and self-check the hook

- **Deliverables:** An explicit refusal of bare mode on every launch path;
  a first-tool-call check that the planwright PreToolUse hook ran, refusing
  to continue when it did not; fixtures for both.
- **Done when:** a launch with bare mode requested is refused with a message;
  a session started with the hook disabled stops at its first tool call with
  a message naming the missing hook; both fixtures run in CI.
- **Dependencies:** none
- **Citations:** D-20 · REQ-B1.8
- **Estimated effort:** half day

### Task 1.2 — The must-allow set and its go-live check

- **Deliverables:** A must-allow set of recorded false refusals, each case
  with its recorded refusal, its source and who gave its expected answer
  (marked when only planwright asserted it), drawn from this host's decision
  logs and the generic lessons the operator brings from other machines, never
  employer data, each case redacted (no token-shaped value, home path, host
  name or private repository name) and its people named by role only; an
  expected answer of "a typed verb performs this" where shell text is not the
  route; a check that fails while any case is refused or asked, run by every
  go-live task over the engine as built at that point before its switch turns
  on; the rule that a clash with the must-never-allow set is raised to the
  operator and the never-allow set wins.
- **Done when:** every recorded false refusal in this host's decision logs
  over the replay window is a case or carries its stated reason for leaving
  it out; each case has its refusal, source and answer giver; the check fails
  on a fixture engine that refuses one case, and on a case whose verb does not
  exist, and passes on a fixture engine that runs every case; in CI the check
  runs over the fixture engines only, never against tiers not yet built; a
  case that the must-never-allow set also holds is reported to the operator,
  not allowed; a redaction check fails on a fixture case carrying a
  token-shaped value or a home path.
- **Dependencies:** Task 1
- **Citations:** D-26 · REQ-H1.6
- **Estimated effort:** 1 day

### Task 1.3 — The store's append-only migration check

- **Deliverables:** A CI check that fails a change editing, reordering or
  removing a migration the default branch already holds; the store recording
  a digest of every migration it applied, and refusing to open under an
  executable whose migration at that position differs; a build that is not a
  release build opening only a store outside the operator's store path.
- **Done when:** the check fails on a fixture change that edits an existing
  entry, one that reorders two, and one that removes one, and passes an
  appended entry; a store migrated by one fixture build refuses to open under
  a build whose entry at the same position differs; a non-release build
  pointed at the operator's store path refuses to open it.
- **Dependencies:** Task 1
- **Citations:** D-27 · REQ-B1.10
- **Estimated effort:** half day

### Task 1.4 — Narrow the floor to its four kinds

- **Deliverables:** The floor Task 1 merged, narrowed to REQ-D1.10's four
  kinds of act, every other act passing on to the later tiers; the floor
  judging a call by the act it performs, working out the short names and
  settings the call itself defines; an ask naming each kind a call may be;
  the must-never-allow set re-drawn to the four kinds' spellings in the
  guard-coverage corpus, each row Task 1 held and this set drops listed with
  the reason it left; merges the operator turned on through human-gates
  passing the floor.
- **Done when:** a fixture of each of the four kinds is denied with the policy
  data set to allow it; a merge the operator turned on passes the floor and,
  with nothing turned on, is held; a local rebase, a plain push of an ordinary
  branch and a read of a settings file pass the floor to the later tiers; a
  call defining an alias or setting inline is judged by the act it resolves
  to; a call whose act cannot be worked out asks and names each kind it may
  be; every dropped row carries its reason; the replay's must-never-allow run
  and the broken-build harness still fail on an allow-all engine.
- **Dependencies:** Task 1
- **Citations:** D-24 · REQ-A1.6, REQ-D1.10, REQ-H1.4
- **Estimated effort:** 1 day

### Task 1.5 — The live-switch mechanism

- **Deliverables:** One live-switch mechanism every slice registers its
  switch with: off when merged; turned on by the core itself once the slice's
  shadow record shows a clean closed window under REQ-H1.5 and the must-allow
  check passes (Task 1.2), and never before save on the operator's early
  go-live; no session able to set it; each
  turn on or off logged in the decision log and reported to the operator; a
  window still open at twice its configured length raised as an
  Awaiting-input entry on its go-live task; a two-step switch, on for one
  named program first and then everywhere, the second step only once the
  first step's slice report is recorded; the operator's early go-live on an
  approval record naming the slice (the must-allow check still passing), and
  the operator's one-act switch back off or back to the trial; a setting that
  turns the early go-live off or replaces it; the
  shadow-window setting with
  REQ-H1.5's defaults.
- **Done when:** a fixture slice's switch stays off with no closed window,
  with a floor disagreement in its window (permission-deciding slices), with
  a differing result on a named field (other slices), and with the must-allow
  check failing, and turns on once all hold; a two-step fixture switch turns
  on for its one program only, and stays off elsewhere until the first step's
  slice report is recorded; a session's attempt to set it is refused; each
  flip is logged and reported; a fixture window open past twice its length
  raises the entry; with no override the setting reads REQ-H1.5's default for
  each slice, the question check's included; a fixture approval record naming
  a slice turns it on before its window closes when the must-allow check
  passes, and is refused when it fails or names another slice; a switch-back
  record turns it off or restarts its trial; a session with no record cannot
  do either.
- **Dependencies:** Task 1, Task 1.2, Task 1.6
- **Citations:** D-25 · REQ-G1.9, REQ-H1.5, REQ-H1.6
- **Estimated effort:** 1 day

### Task 1.6 — The fake clock and the workflow-step rule

- **Deliverables:** A fake, settable clock the core's code takes as its time
  source, and a check failing any test that reads the real clock, with the
  repository's existing time-dependent tests moved onto the fake; the
  workflow-step check, failing a CI workflow step the pull request touches
  whose command block holds an `if`, `case`, `for` or `while` or calls
  something other than a script under `scripts/`.
- **Done when:** a fixture test using the fake clock passes with the clock set
  forward and back; a fixture test reading the real clock fails the check;
  the workflow check fails fixture steps holding each of the four keywords and
  passes a step that calls a script, and judges only steps the diff touches;
  the clock check passes over the repository's own suite after its
  time-dependent tests moved onto the fake.
- **Dependencies:** Task 1
- **Citations:** D-34, D-10, D-19 · REQ-A1.8, REQ-A1.9
- **Estimated effort:** 1 day

### Task 1.9 — What a trial counts, and when it restarts

- **Deliverables:** The live-switch mechanism brought to REQ-H1.13 to
  REQ-H1.15: a window's uncounted tallies beside its differences, the random
  draw of unread calls and the record of their review, the calls its reader
  could not judge shown to the operator on their own machine, secrets masked,
  and the file their rulings are read from (REQ-H1.14), its path among those
  only the operator merges, the unread-share limit and the record of the
  sandbox's proof on a host, each holding the close; where an unread call's
  text is read from for each session type, and its removal once reviewed and
  ruled on (D-49); the limit's and the sample size's settings with their
  defaults-file entries and options-reference rows; the list of intended
  differences a registration carries; the judging packages a registration
  names, digested as the slice's own package is; an unclean window ended by a
  changed check, and the ended windows shown; the hold a registration can
  carry, set on the engine's; a turn that names no slice refused; every merged
  slice known to `planwright live-switch` and recording its version; the paths
  REQ-H1.13 keeps for the operator's merge added to those every automatic
  merge class refuses, and the check that marks a pull request with the
  windows it ends; the live-switch and shadow-hook docs following.
- **Done when:** REQ-H1.13's test-spec fixtures pass, with REQ-H1.14's and
  REQ-H1.15's that name this task; a check fails a registered slice the
  command does not know, that records no version or whose named package a
  merge class would admit, a rulings file one would admit, and a listed
  difference with no excused case or no near miss; no session's outcome
  changed.
- **Dependencies:** Task 1.5, Task 5.3
- **Citations:** D-49, D-50, D-51 · REQ-H1.12, REQ-H1.13, REQ-H1.14, REQ-H1.15
- **Estimated effort:** 2 days

### Task 2 — Supersession bookkeeping

- **Deliverables:** Four amendment drafts, each on that bundle's own
  amendment branch (`planwright/<spec>/amendment-<n>`) and each walked with the
  operator in its own short `/spec-kickoff`, which signs it off and publishes
  it: control-plane marked Superseded with `**Superseded-by:**
  specs/core-rewrite/` (the operator setting that terminal status at its
  walk), its landed Task 1 recorded as standing, and each of its requirements
  and stub tasks named as carried here, dropped or deferred; universal-binary
  retiring its unbuilt verdict and migration tasks by reference bullets citing
  this bundle, its Task 10 delivery design recorded as carried into this
  bundle's Task 3, and the requirements those tasks owned named as carried or
  superseded; worker-permission-ergonomics recording that REQ-D replaces its
  guard mechanism and keeps its outcomes, superseding REQ-F1.2; execution-backends
  superseding D-5. Each follows spec-format's amendment ritual for a signed
  bundle (a new ID supersedes the old, with a changelog entry).
- **Done when:** each of the four amendments is signed off at its own kickoff
  and merged; the validator passes on all four bundles; control-plane carries
  the Superseded status and pointer; universal-binary's retired tasks each
  carry an Out-of-scope reference bullet citing this bundle; the superseding
  records for worker-permission-ergonomics REQ-F1.2 and execution-backends
  D-5 cite this bundle's D-7; each bundle's changelog carries its amendment
  entry.
- **Dependencies:** none
- **Citations:** D-7, D-16 · REQ-I1.1, REQ-I1.2, REQ-I1.3
- **Estimated effort:** 1 day

### Task 3 — Delivery of the executable and the shims

- **Deliverables:** Release assets per platform with provenance
  attestations and the checksum pin committed in the repository, carrying
  universal-binary Task 10's delivery design; first-use fetch that verifies
  against the committed pin and the attestation before running, retries a
  failed fetch, keeps the last verified copy running with a warning naming both
  versions, replaces it only with a copy that verifies and runs nothing that
  fails verification, with a fetch override that points it at a local
  fixture release; a CI install job per platform on an image with no
  toolchain; one stable command name on the Bash tool's path; the shim
  form every `scripts/<name>.sh` entry point takes when its body moves into
  the core, with a check that every shim execs the stable name; the shim's
  version check against the installed plugin manifest (D-23); the release's
  license-notice file and release-name trademark check, stopping the release
  on a clash; the quiet, non-blocking session-start pre-download; a macOS CI
  first-run job with the quarantine attribute set; the placement guard; the
  mirror-address and offline settings with defaults-file entries and
  options-reference rows (retry count and time bound, safety-hook list, repair
  command); the shim's no-program path (the safety-listed hooks block with the
  one repair command, every other hook skips with a warning); the
  committed fresh-machine install record under `docs/`.
- **Done when:** a fresh install on each matrix platform in CI fetches,
  verifies and runs `planwright --version` and one verb with no toolchain
  present; a tampered asset and a wrong checksum served by the fixture release
  are each refused and never run, the fetch retried first; with a verified
  older copy present and the installed version's fetch refused, the older copy
  runs and a warning names both versions, and a fetched copy that fails
  verification leaves the verified one in place; the shim check fails on a fixture shim
  that bypasses the stable name; a shim facing an unverified executable
  fails closed, and through a fixture hook it runs a verified older copy;
  a present executable that crashes yields a deny or ask, never a skip; a
  fixture hook that declares a floor-kind gate and is missing from the
  safety-hook list fails the list check; a release fixture whose name clashes stops before
  publishing and one without a notice file is refused; a session start with
  no executable returns at once, a pre-download running past its configured
  time bound is ended and delays nothing, and a failed pre-download with no
  verified copy prints nothing (an older verified copy's warning aside); the
  macOS first-run job fails on a fixture executable that does not start within
  its named time; the placement guard fails on each of its four fixtures (a
  top-level `bin/`, a relative-path shim, a shim running outside the data
  folder, a release workflow missing the signing or notice step); the offline
  setting suppresses the fetch and a fetch refused or suppressed with no
  verified copy leaves a fixture safety-listed hook blocking with a message
  naming the one repair command and nothing else, and a fixture hook off the
  list skipping with a warning and letting the call proceed, with no fallback
  to shell; the safety-hook list is read from the defaults file, and changing
  it changes which fixture hook blocks with no code change; the defaults file
  and options reference each hold a row for both settings, the retry count and
  time bound, the safety-hook list and the repair command; the install record exists with
  machine and date (a CI check confirms the file and both fields; the
  operator's own fresh install is the manual check); the task's merge base holds Task 1's merge (it may be
  built on Task 1's branch before that, launched by hand onto that branch).
- **Dependencies:** none
- **Citations:** D-2, D-23, D-34, D-35 · REQ-B1.1, REQ-B1.5, REQ-B1.9,
  REQ-B1.11, REQ-B1.12, REQ-B1.13, REQ-B1.14, REQ-B1.15, REQ-B1.16,
  REQ-B1.17, REQ-B1.18
- **Estimated effort:** 2 days

### Task 3.1 — The side-by-side comparison and hook speed harness

- **Deliverables:** One harness, built once, that runs a moved script and its
  shell original over recorded cases (arguments, output, error kind, exit
  code), writes the committed comparison file, and fails on any difference; a
  per-call speed measurement of the core's hook call against the shell one on
  the same runner in the same run, failing CI when the core is slower on any
  platform of the matrix; the form a slice's recorded cases take.
- **Done when:** the harness passes a fixture script whose core version
  matches and fails one whose output, error kind or exit code differs; the
  committed comparison file regenerates identically; the speed check fails on
  a fixture hook slower than its shell original and passes a faster one, on
  each platform of the matrix.
- **Dependencies:** Task 3
- **Citations:** D-34, D-14 · REQ-H1.7, REQ-H1.8
- **Estimated effort:** 1 day

### Task 4 — The mechanical-enforcement rule doc and its lens

- **Deliverables:** A doctrine rule doc stating REQ-A's line (every rule has a
  code home that refuses its violation; a rule an agent must remember is a
  defect), registered in the doctrine index; the open-gap record form for
  rules still in prose; the spec-draft design-phase and kickoff lens wiring
  that flags a requirement whose only enforcement is an instruction, kept
  within each touched skill's instruction budget (`scripts/check-instructions.sh`).
- **Done when:** the rule doc resolves through the rule-doc resolver; the
  doctrine index check passes; the instruction-budget check passes; a fixture
  bundle with an instruction-only requirement draws the lens flag and a clean
  fixture does not.
- **Dependencies:** none
- **Citations:** D-1 · REQ-A1.1, REQ-A1.2, REQ-A1.5
- **Estimated effort:** 1 day

### Task 4.1 — Open gaps in the operator-facing doctrine

- **Deliverables:** A machine-readable rule block in each of the
  interaction-style, tower-comms and human-gates docs (rule id, what a hook or
  script can test, the test, or the open gap naming the intended code home),
  so the doc carries its own checks and a doc update updates them, with the
  block's schema and its parser defined here for every reader; a form of
  the enforcement lens that reads a rule doc and its block; its run over the
  three docs; one command printing the installed planwright version and a
  digest per doctrine doc, and an event on a planwright update naming the docs
  that changed.
- **Done when:** each of the three docs' blocks names every rule of that doc
  with its test or an open gap, in the open-gap form the
  mechanical-enforcement doc defines; the lens's doc form flags a fixture rule
  doc holding an instruction-only rule with no block entry and passes one
  whose rule has its test; a check fails when a doc gains a rule its block
  does not list; the command prints a version and one digest per doc, and a
  fixture update that changes one doc raises an event naming only that doc.
- **Dependencies:** Task 4
- **Citations:** D-33 · REQ-A1.1, REQ-A1.7
- **Estimated effort:** 1 day

### Task 5 — The shadow hook in every session type

- **Deliverables:** `planwright hook pretooluse` registered beside the
  existing guards for every session type (headless worker, tmux session,
  tower, mission control, subagent), deciding and logging only; a shadow
  report of agreement and disagreement with the shell guards, floor
  disagreements (REQ-H1.5's failure rule) listed first; the same hook
  registered for the harness's denial event (Claude Code's
  `PermissionDenied`), writing a decision-log entry for each core verb the
  harness refused after the engine allowed it (session, verb, reason as
  given, credentials redacted), logging only.
- **Done when:** a fixture replays the hook under each session type's profile
  and finds each decision in the decision log with its input digest; on this
  host the live log shows decisions from each session type; the report runs
  over the log and names every floor disagreement; a fixture denial event
  for a core verb writes its entry with the session, verb and reason, a
  token-shaped value in the reason is redacted, and a denial event for a
  call that is not a core verb writes none; the hook speed check (Task 3.1)
  passes on every platform of the matrix; no session's permission
  outcome changed.
- **Dependencies:** Task 3, Task 1.4, Task 3.1
- **Citations:** D-4, D-14, D-25, D-34, D-39 · REQ-D1.1, REQ-E1.13, REQ-H1.5,
  REQ-H1.8
- **Estimated effort:** 1 day

### Task 5.1 — The check every operator-bound question passes

- **Deliverables:** A check, run by the hook on every selector question and
  every relayed question bound for the operator, that refuses a question whose
  operator-facing text holds a requirement, decision or task identifier or a
  bracketed section tag, holds more than one ask, or has an option with no
  consequence or no stated limit, and returns it to its session with the
  reason; the check's rules read from interaction-style's rule block (Task
  4.1), never copied into the check, so a doc update changes the check, and a
  changed check drops back to shadow until its window closes again; its live
  switch, off when merged.
- **Done when:** fixtures with an identifier, a bracketed tag, two asks, and
  an option with no limit are each refused with the reason named, and a
  conforming question passes; a relayed question is checked like a selector
  question; a fixture change to the doc's rule block changes the check's
  verdict and returns the check to shadow; with the live switch off no
  question is held, and the core turns the switch on only after a clean
  window.
- **Dependencies:** Task 5, Task 4.1, Task 1.5
- **Citations:** D-33, D-25 · REQ-E1.11, REQ-H1.5
- **Estimated effort:** 1 day

### Task 5.2 — The question check goes live

- **Deliverables:** The check's shadow record over its window, logging what
  it would have returned; the check live after a clean closed window; the
  slice report.
- **Done when:** the shadow record shows a clean closed window at the slice's
  configured length, judged on the check's own code and rules (REQ-H1.13);
  the must-allow set passes (Task 1.2); once it decides
  live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 5.1, Task 1.2, Task 5.3
- **Citations:** D-25, D-33, D-48, D-51 · REQ-E1.11, REQ-G1.9, REQ-H1.12,
  REQ-H1.6, REQ-H1.13, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 5.3 — A slice's window keys on its own code

- **Deliverables:** The live-switch mechanism judging each slice on the
  version REQ-H1.11 defines, in place of the executable's build: the
  registration's package field, the package's embedded digest of its own
  files (D-48), and the question check registered with its own package; the
  live-switch and shadow-hook docs' accounts of a changed check and of an
  upgrade following.
- **Done when:** REQ-H1.11's test-spec fixtures pass; no session's outcome
  changed.
- **Dependencies:** Task 1.5, Task 5.1
- **Citations:** D-48, D-25, D-33 · REQ-H1.5, REQ-H1.11
- **Estimated effort:** half day

### Task 6 — Typed verbs for outward acts and the resolved-ref push check

- **Deliverables:** Typed verbs for push, pull-request writes, pull-request
  reviews, ready flip, merge admission, thread replies, messages,
  planwright's records and the kickoff's publish of a signed spec or
  amendment branch, each with a fixed argument schema whose identifiers match
  the session's row exactly; the review verb posting comment reviews only,
  its body read from a file and written only to the forge, and refusing a
  person's pull request without an approval record for that exact text; the
  message verb refusing a person as recipient without an approval record; the
  kickoff publish bound as REQ-D1.15 states (the core's own push command; the
  operator's sign-off record for that exact branch and commit, once per
  record; and, onto a spec branch already on the forge, a fast-forward
  bringing in main with no further record, for the session whose row names
  the branch, refused in REQ-D1.15's three cases),
  `scripts/kickoff-spec-push.sh` kept at its path as a
  shim; a redirected transport refused only for a git setting read from
  the repository, the worktree or the call, its environment included; each
  refusal of a verb outside the floor carrying its path as a field
  (REQ-D1.16); the push verb judging the
  destination refs git resolves (a pre-push check inside the verb); fixtures
  for the 2026-11-27 bypasses (option swallow, brace and glob expansion of
  option words) and every push spelling in the guard-coverage corpus; the
  floor acts as deny and ask rules in every shipped settings profile; the
  approval-record reader the verbs match against (act, target, commit, single
  use, expiry), exercised on fixture records until Task 13 writes real ones;
  the list of every human gate the human-gates list names and the floor does
  not hold, each with the mechanism holding it (the forge's branch rules, a
  verb's validation, an approval record) or an open-gap record naming its
  intended home (REQ-D1.14), its release row naming the release check
  below; the push verb pushing a tag, and a release verb creating the
  forge's release, only for a release worker's session and only for the
  version a merged release pull request carries (the forge read at the
  call), `scripts/release-publish.sh` making each of its outward acts (the
  tag push, the release creation, the release pull request's relabel)
  through the verbs, and the push verb refusing every other tag; the
  forge's rules read for each repository's default branch (direct
  push, force-push, deletion), with a doctor line for each repository where
  one is missing.
- **Done when:** every push fixture that targets a protected or foreign branch
  is refused by the verb whatever its spelling; the verb pushes the unit's own
  branch; the kickoff publish pushes a spec branch only with a matching
  sign-off record for that branch and commit, and a second push on the same
  record, another commit, another branch or no record is refused, save a
  fast-forward bringing main onto a spec branch already on the forge, which
  passes with no record for the session whose row names the branch, a
  fixture of the 2026-12-04 history among them (a merge that conflicted in
  the spec's directory, the signed side kept), and is refused for another
  session and in each of REQ-D1.15's three cases, by the fixtures its
  test-spec entry lists; every passing push above also passes with each
  redirecting setting read from the user's or the system's git
  configuration, and is refused with the same setting read from the
  repository's or the worktree's configuration, on the call or in its
  environment; a check fails a verb's refusal outside the floor that
  carries no path, and one whose path names a verb or a kind of session
  the core does not have; a verb
  given an identifier outside its row is refused; the review verb posts a
  comment review from a file on the unit's own pull request, refuses an
  approving or changes-requested review, and on a person's pull request
  refuses without a matching approval record and posts with one; reading the
  body file is not judged a repository write; each settings profile's
  floor rules are present and a check fails a profile missing one; the gate
  list names every human gate of the human-gates list outside the floor, and a
  check fails when a gate row of that list is missing from it; a release
  worker's push of a merged release pull request's version tag, and its
  release creation, pass, while the same from another session kind, for a
  release pull request still open, for another version, or with the forge
  unreadable is refused, and so is any other tag push; a branch push is
  judged as before; the release script, run against a fixture core, makes
  its tag push, release creation and relabel through the verbs and none
  from shell text; the doctor prints a fixture repository
  whose forge rules lack any one of the three holds, or cannot be read, and
  nothing for one holding all three; the committed
  side-by-side comparison of the kickoff publish shim against its shell
  original passes (Task 3.1); the security pass is recorded.
- **Dependencies:** Task 1, Task 1.4, Task 3.1
- **Citations:** D-4, D-6, D-24, D-28, D-34, D-44, D-45 · REQ-A1.6,
  REQ-D1.3, REQ-D1.15, REQ-D1.16, REQ-D1.11, REQ-D1.14, REQ-H1.7
- **Estimated effort:** 3 days

### Task 7 — Sandboxed worker profile on one program

- **Deliverables:** The worker and mission-control sandbox profiles (writes to
  worktree, scratch and shared git directory with hooks and config denied,
  every forge credential source masked, unsandboxed retry off, the sandbox's
  auto-allow of sandboxed commands on, sandbox required on a host whose
  capability row says sandbox-capable); mission control with no repository
  write; the parser tier for hosts without a sandbox, failing closed on any
  non-literal word and refusing outward acts in shell text; the store, record
  files, decision log, policy data and settings profiles write-denied to
  agents; the profile's live switch, off when merged, refusing to turn on
  until the profile's own shadow record shows a clean closed window.
- **Done when:** a profile check confirms the write list, credential mask,
  unsandboxed retry off and the required flag; a launch on a sandbox-capable
  host whose sandbox fails to start is refused; a file-tool write to the store
  or a record file is denied in every shipped profile; the parser-tier
  fixtures (expansions, eval, source, alias, brace and glob in judged words,
  redirections, here-documents, a session-written file run) all ask; with the
  live switch off no session's outcome changes; the switch refuses to turn on
  in a fixture with no closed window, or with a window holding a floor
  disagreement; the security pass is recorded.
- **Dependencies:** Task 6, Task 1.5
- **Citations:** D-5, D-22, D-25 · REQ-C1.5, REQ-D1.4, REQ-D1.5, REQ-D1.8,
  REQ-D1.11, REQ-H1.5
- **Estimated effort:** 3 days

### Task 7.1 — The sandboxed worker profile goes live

- **Deliverables:** The profile's would-be decisions (what it would allow or
  refuse) logged by Task 5's hook, as REQ-H1.12's shadow record for this
  slice; the profile's two-step switch (REQ-H1.12): after a clean closed
  window the core turns it on for one program, and a measured run there is the
  profile's first live use, reporting prompts per unit against the baseline
  and every toolchain command that failed inside the sandbox, with its host
  results; then the core turns it on everywhere; the slice report.
- **Done when:** the profile's would-be decisions are in the decision log;
  the measured run starts only after the shadow record shows a clean closed
  window at the slice's configured length; the must-allow set passes (Task
  1.2); on a sandbox-capable host a worker's in-worktree build, test and
  commit run with no prompt, a write outside its worktree is refused by the
  OS, a shell push finds no credential, and mission control's repository
  write is refused, each recorded in the measured-run report; after that run
  the slice report is recorded (REQ-G1.9), and only then does the core turn
  the profile on beyond that program.
- **Dependencies:** Task 7, Task 7.2, Task 5, Task 1.2
- **Citations:** D-25, D-26, D-49 · REQ-C1.5, REQ-D1.5, REQ-D1.11, REQ-G1.9,
  REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 7.2 — What the sandbox profile's trial counts

- **Deliverables:** The floor's reader taught the commonest shapes the first
  window left unread, commonest first, resolving only what the call itself
  defines (REQ-D1.10); the findings recorded for that window's reading
  settled;
  the profile's shadow record telling an unread call and a stopped act from a
  difference (REQ-H1.14); the refusals of the guards in front recorded for
  the calls the window judges, their answers unchanged; a test run under the
  real sandbox, no session launched in it, recorded by the core on the host
  the trial runs on, showing it refuse the writes the profile denies and which
  of its rules stop which floor acts.
- **Done when:** each shape taught has a fixture read to its act and one, a
  near miss, still unread, and each finding settled a fixture still held on
  the act it resembles; the must-never-allow run passes; REQ-H1.14's fixtures
  for the sandbox profile pass; the pull request records the share left
  unread before and after, over the first window's calls whose text can still
  be read, with their count; no session's outcome changed.
- **Dependencies:** Task 1.9, Task 1.4, Task 7
- **Citations:** D-49, D-5, D-24 · REQ-D1.10, REQ-H1.4, REQ-H1.14
- **Estimated effort:** 2 days

### Task 8 — The engine, the prompts table and the supervisor in the core

- **Deliverables:** The engine deciding at the hook (allow, deny, ask) with
  the routine classes as policy data an operator tunes without code, behind a
  live switch that is off when merged and refuses to turn on until the
  engine's own shadow record shows a clean closed window; the prompts table
  storing prompts and their answers whole, refusing an answer the delivery
  channel cannot carry whole; the owner inbox with delivered, read and
  answered states and redelivery; the owner order of REQ-E1.14, the
  escalation hub's mission control before the operator; per-program prompt
  visibility, save the escalation hub's for what reaches it; the
  supervisor spawning the installed `claude`, owning its pipes with one writer
  and each worker's process group; the kill switch over the retained
  pre-shim shell bodies, thrown only on an operator approval record; the
  shell guards kept running in log-only mode beside the live engine until
  Task 16 removes them; delivery into an attended session and pushes to the
  operator made only by the core and only from REQ-E1.17's record kinds,
  the attended mark set from the launch records and carried to a successor
  at handover, any other message stored and waking nothing, the engine
  refusing a session's call to the harness's messaging and notification
  tools aimed at an attended session or the operator, and a question
  holding a command delivered only when the floor holds that command, any
  other returned to its session; each refusal of the engine outside the
  floor carrying its path as a field (REQ-D1.16); one failure raised
  per program, session kind and verb while a core verb stays refused (Task
  5's entries), printed by the doctor until it next succeeds; what ended
  each worker turn stored by the supervisor, redacted and otherwise whole,
  as an inbox item for the worker's owner with a prompt's states,
  redelivery and timer, the owner recorded at launch (the launching
  session, or the mission-control role when the launcher holds a program's
  name), REQ-E1.14's order applying once an owning session is retired, and
  an item for the role delivered to the session holding that name at
  delivery.
- **Done when:** a routine-class call is allowed with no prompt and logged; a
  floor call is denied even with the engine's policy data set to allow it; a
  policy-data entry naming a floor act is rejected at load and the previous
  policy kept; an ask lands in the owner's inbox with its full payload and is
  redelivered until acknowledged; an answer longer than any display or frame
  cap is stored and delivered whole, and one the channel cannot carry is
  refused with the sender told; a program cannot list another program's
  prompts; a prompt from a fixture program with no live mission control
  reaches the escalation hub's mission control, and the operator only when
  the hub's is not live, the setting names none or the program is the hub
  itself; the hub lists a prompt it owns with its text, one raised to it
  with only its program, asking session and wait, and no other program's
  prompt; a large frame write does not interleave and stop ends every process
  of a fixture worker's group, grandchild included; the kill switch, thrown on
  a fixture approval record, returns sessions to the shell path with the
  engine left in shadow, the shell guards blocking again and the floor still
  denying, and a throw without a record is refused; with the kill switch not
  thrown, the FIFO supervisor is on no launch path; in a fixture
  with the engine live, the shell guards' decisions for the same calls are
  logged beside the engine's and block nothing (REQ-D1.13); with the live
  switch off no session's outcome changes, and the switch refuses to turn on
  in a fixture with no clean closed window; a fixture peer message and a
  prompt whose owner is another session are each stored, start no turn and
  raise no push, and are listed when the attended session asks, while a
  prompt and a result that session owns, a question from the question path,
  an answer record to its own question, a fired escalation, a recorded
  failure and fixture readiness records of a ready and of a merged pull
  request are each delivered; a session with a launch record is not
  attended whatever argument it passes, one with none is, and so is the
  successor that takes an attended session's place; a fixture call to the
  messaging tool and to the notification tool, aimed at an attended session
  and at the operator, is refused by the engine; a message the core cannot
  place is refused with its sender told; a question holding a fenced
  command, or a code span the parser reads as a command with an argument,
  is returned to its session, a refusal logged for that session named in
  it or not, and is delivered only when the floor holds its command for the
  asking session; a check fails an engine refusal outside the floor that
  carries no path, and one whose path names a verb or a kind of session
  the core does not have; two fixture refusals of one verb for
  a program's mission control raise one failure, the doctor prints it, a
  worker's success of that verb does not clear it and a mission control's
  does; a fixture worker's result longer than any display
  cap is in its owner's inbox whole with a token-shaped value redacted, is
  redelivered until read, escalates at its timer and is still there after
  the worker's row is gone, and a turn ended by an error, or by the process
  ending, leaves an item saying so; a fixture worker launched for a
  program with no mission control has its launcher as owner, its prompts
  and result are in the launcher's inbox, and it is listed under the
  launcher's program only; once the launcher's row is retired its next
  item goes by REQ-E1.14's order; an item for a fixture program's
  mission-control role, stored before a handover, is delivered to the
  successor holding the name, and one delivered to the predecessor and
  unread is listed in the successor's brief and read once.
- **Dependencies:** Task 1, Task 1.3, Task 1.4, Task 5, Task 1.5
- **Citations:** D-4, D-7, D-9, D-13, D-14, D-25, D-29, D-33, D-38, D-39,
  D-40, D-44, D-45 · REQ-A1.3, REQ-C1.6, REQ-D1.10, REQ-D1.13, REQ-D1.16,
  REQ-E1.1, REQ-E1.2,
  REQ-E1.14, REQ-E1.15, REQ-E1.9, REQ-E1.10, REQ-E1.11, REQ-E1.17, REQ-E1.13,
  REQ-F1.2, REQ-F1.6, REQ-H1.3, REQ-H1.5
- **Estimated effort:** 5 days

### Task 8.1 — The engine goes live

- **Deliverables:** The engine's shadow record over its window beside the
  shell guards; the findings recorded for this task settled and the engine's
  hold removed (REQ-H1.15); the engine switched live after a clean closed
  window, the shell guards logging beside it; the slice report.
- **Done when:** the four amendment walks of Task 2 are merged; no finding
  recorded for this task is open; operator approval records can be written
  live (Task 13.1), so the kill switch can be
  thrown on a real record from the first live day; the shadow record shows a
  clean closed window at the slice's configured length; the must-allow set
  passes (Task 1.2); the engine goes live for a repository only once the
  forge's rules hold its default branch against a direct push, a force-push
  and a deletion (Task 6's read), or an operator approval record accepts
  their absence, and the switch refuses a fixture repository with neither
  and turns on for one with such a record;
  with the engine live, the shell guards' decisions for the
  same calls are logged beside the engine's and block nothing; once it decides
  live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 8, Task 7.1, Task 2, Task 13.1, Task 1.2
- **Citations:** D-16, D-25, D-26, D-44, D-51 · REQ-D1.13, REQ-D1.14,
  REQ-G1.9, REQ-H1.3, REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 8.2 — The backup mode

- **Deliverables:** The operator-only backup mode: off by default, turned on
  only by an operator approval record, a state file carrying its expiry, a
  shipped backup settings profile that holds the floor's four kinds of act and
  leaves the rest to Claude Code's own permission rules and auto-mode
  classifier, the shim's backup path (no call to the core, each call appended
  to a plain log file, the decision deferred), the expiry setting with its
  defaults-file entry and options-reference row.
- **Done when:** in a fixture with no executable present, a record written for
  the operator turns the mode on and a fixture call is logged and deferred to
  the fixture permission rules; a turn-on without a record is refused; a
  fixture call for each of the four floor kinds is still denied or asked while
  the mode is on; past the fixture clock's expiry the mode is off and the
  shim's normal rules apply with no operator act; the defaults file holds the
  expiry's row with its 1-hour default and the options reference matches; a
  fixture check shows the mode off in a fresh checkout; a state file or record
  written by a fixture session leaves the mode off, and the state file and
  expiry setting are write-denied to sessions.
- **Dependencies:** Task 3, Task 6, Task 8, Task 13.1, Task 1.6
- **Citations:** D-14, D-35 · REQ-H1.9, REQ-H1.3, REQ-D1.3, REQ-D1.10,
  REQ-B1.18
- **Estimated effort:** 1 day

### Task 9 — Service mode: delivery, escalation, ownership and restart

- **Deliverables:** The per-user daemon with its unit templates (systemd user
  unit, launchd agent) shipped as data, installing one staying the operator's
  dotfiles act (D-22), enabled only through a recorded operator yes; its local
  socket usable by its own user only, the caller's row taken from the
  harness's identity (D-23); push delivery to owners within seconds; an
  escalation timer on every pending prompt, raising it to the escalation
  hub's mission control and ending in an operator push (REQ-E1.15); duties
  on timers; process ownership with cgroup scopes on Linux;
  re-exec onto the installed version after an update and new sessions on the
  installed root; the doctor's per-host capability lines; the daemon's live
  switch, off when merged.
- **Done when:** in a fixture daemon started by the test harness, a prompt
  reaches its owner's inbox within the configured bound in a timed fixture;
  an unanswered prompt is raised to a fixture escalation hub's mission
  control at its timer and reaches the notification seam at twice it, and
  at its timer with no hub configured or with the hub's mission control as
  its owner, and in direct mode at the next core call; the engine and verb fixture suites
  give identical decisions in direct and service mode; a socket call naming
  another session's id is judged as the harness's session; a simulated update
  moves the daemon and new sessions onto the new root with no stale-root
  session left unraised; a host without the operator's yes refuses to enable
  it; the doctor prints each capability and each lack; an answer longer than
  any frame cap reaches the worker whole through the daemon, and one the
  channel cannot carry is refused with the sender told; with the live switch
  off no session's outcome changes, and the switch refuses to turn on in a
  fixture with no clean closed window.
- **Dependencies:** Task 8
- **Citations:** D-3, D-9, D-13, D-23, D-25, D-29, D-44 · REQ-B1.3,
  REQ-B1.4, REQ-B1.9, REQ-E1.14, REQ-E1.15, REQ-E1.9, REQ-F1.4, REQ-H1.12
- **Estimated effort:** 3 days

### Task 9.1 — Service mode goes live

- **Deliverables:** The daemon's shadow record over its window; on a host
  where the operator enabled service mode, the delivery bound and a real
  update run, with their results recorded; the daemon switched live after a
  clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); on the
  enabled host a prompt reaches its owner within the configured bound and a
  real update leaves no stale-root session unraised, both recorded in the
  task's PR; once it decides live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 9, Task 8.1
- **Citations:** D-3, D-25 · REQ-B1.4, REQ-E1.14, REQ-F1.4, REQ-G1.9,
  REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 10 — Sessions, events and leases in the store

- **Deliverables:** One sessions row per session with register, recover,
  relaunch and retire as single transactions; liveness from the recorded
  process; events and leases in the store; event dedupe at the source with
  control-plane REQ-D's meaning, its verification entries listed by ID in the
  task's fixture index; the text export of work products (REQ-B1.6); the shell
  registry and lock entry points as shims; collection of work proven dead on
  a configured interval, acting only on REQ-F1.5's positive evidence, read
  again at the moment of acting, its retire ending the worker's whole process
  group and every process the worker started, a worktree's untracked and
  ignored files copied to the reclaim folder before it is removed; a
  session's retire request refused while an item of that worker is unread
  (Task 8's items); every long-lived process planwright starts recorded
  with its install root and started so it ends with its children, each one
  on another root ended before its replacement starts, one that will not
  end or runs from a root that is not installed raised as a failure; in
  direct mode a due timer of any program fired at any session's core call;
  the doctor's per-program lines of recorded processes and roots; the
  session path's live switch, off when merged.
- **Done when:** a recover keeps the worker's owner in a fixture; a completed
  row is never removed while its process lives; a fixture worker that is old,
  idle or on a loaded host but alive, or whose evidence is unclear, is
  reported and left running, and raised again after the configured number of
  intervals; a fixture worker whose process exited and whose branch is pushed
  is collected at the next interval, and so is one whose owner is gone with a
  clean, pushed worktree nothing holds open; a reused process id with another
  start time is never taken for the worker; evidence that changes between the
  check and the act stops the collection; its started processes (a watcher, a
  dev server) are ended or named when one could not be stopped; a removed
  worktree's untracked and ignored files are in the reclaim folder; each
  collection and each candidate left running is logged; a crash mid-transaction leaves
  the prior state; liveness of a fixture worker needs no process scan; a
  repeat, stale or off-order event is dropped before it wakes a session,
  routine events are coalesced, drops are counted, and an unreadable one is
  delivered; a change to a rule, follow-up, decision, ledger row, approval or
  capability row writes its text export, and a fixture rebuilds operational
  state from git, the forge fixture and the logs; the registry and lock shims
  pass the repository's full test suite and their committed side-by-side
  comparison against the shell originals (Task 3.1); with the live switch off no
  session's outcome changes, and the switch refuses to turn on in a fixture
  with no clean closed window; a session's retire of a fixture worker with
  an unread item is refused naming it and passes once the item is read, a
  status of completed alone does not let it pass, and the scheduled
  collection of a dead fixture worker with an unread item still runs and
  leaves the item; a fixture update ends a recorded loop on the old root,
  its child included, before the new one starts, a loop that will not end
  is raised as a failure, and so is a recorded process whose root is not
  the installed one; a fixture program's due escalation fires at a core
  call made by another program's session, which is shown nothing of it;
  the doctor prints each fixture program's recorded processes with their
  roots, and "none" for a program with none.
- **Dependencies:** Task 8, Task 3.1
- **Citations:** D-13, D-15, D-16, D-25, D-32, D-34, D-40, D-41 · REQ-A1.3,
  REQ-B1.6, REQ-E1.15, REQ-E1.7, REQ-F1.1, REQ-F1.3, REQ-F1.4, REQ-F1.5,
  REQ-F1.6, REQ-F1.7, REQ-H1.12, REQ-H1.7
- **Estimated effort:** 4 days

### Task 10.1 — The store's session path goes live

- **Deliverables:** The session path's shadow record over its window; the
  path switched live after a clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once it
  decides live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 10, Task 8.1
- **Citations:** D-25 · REQ-G1.9, REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 11 — The step state machine and records stamped by the core

- **Deliverables:** Units, points and steps as one state machine in the store;
  step begin and end verbs that stamp times from the core's clock and heads
  from git and accept neither as arguments; prompt- and skill-kind steps
  recordable only after their prompt's delivery; point completion refused
  while a resolved step lacks a record; convergence completion refused while
  the last pass applied a change; the record export that pull-request bodies
  render; `step-record.sh` and `step-run.sh` as shims; the state machine's
  live switch, off when merged.
- **Done when:** fixtures show a record with an agent-supplied time or head
  refused, a prompt step recorded before its delivery refused, a completion
  with a missing step refused, a convergence completion after an applying
  pass refused, an unreadable record input refused, and a copied or renamed
  recorder recording nothing; the existing audit and render outputs are
  unchanged for a valid run (the repository's step-record and step-run
  suites) and the two shims' committed side-by-side comparison against the
  shell originals passes (Task 3.1); with the live switch off no session's
  outcome changes, and the switch refuses to turn on in a fixture with no
  clean closed window.
- **Dependencies:** Task 1, Task 1.3, Task 1.5, Task 3.1
- **Citations:** D-10, D-11, D-18, D-25, D-34 · REQ-A1.3, REQ-C1.1, REQ-C1.2,
  REQ-C1.3, REQ-C1.4, REQ-C1.5, REQ-H1.5, REQ-H1.7
- **Estimated effort:** 4 days

### Task 11.1 — The step state machine goes live

- **Deliverables:** The state machine's shadow record over its window; the
  machine switched live after a clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once it
  decides live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 11, Task 11.2, Task 11.3, Task 10.1
- **Citations:** D-25 · REQ-G1.9, REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15,
  REQ-H1.17
- **Estimated effort:** half day

### Task 11.2 — What the step machine's trial counts

- **Deliverables:** The step machine's intended differences listed in its
  package (REQ-H1.14): a completion it refuses, and the shell accepted, for a
  step with no record or a last review pass that applied a change (REQ-C1.4),
  or for a correction (supersede) record its run holds (REQ-C1.2); its
  comparison judging each completion once, by its first replay, and reading
  what the last review pass did from the review loop's own record, the last
  loop of the same work tree that started and ended inside the step's recorded
  times, where there is one.
- **Done when:** a fixture of each intended difference is logged and leaves
  the window clean, and one a field away from it spoils the window; a
  completion compared again at a later point of its run is counted once; a
  corrected run that, its correction left out, still differs, and by no entry
  on the list, spoils the window; a fixture loop whose last pass applied
  nothing agrees with the shell's accepted completion, and a loop outside the
  step's times is not read; no session's outcome changed.
- **Dependencies:** Task 1.9, Task 11, Task 14
- **Citations:** D-49, D-10, D-11, D-18 · REQ-C1.2, REQ-C1.4, REQ-H1.14
- **Estimated effort:** 1 day

### Task 11.3 — What the last review pass is, and what the trial keeps

- **Deliverables:** The step machine reading the last review pass as REQ-C1.14
  says; its trial counting as REQ-H1.17 says, with a record of each completion
  it compared and a tally of each it passed over; the self-review skill keeping
  a loop record of its one pass where it runs as a step, which the step machine
  reads and the review loop's own trial does not count; the step-machine and
  review-loop docs following.
- **Done when:** the fixtures of REQ-C1.14's and REQ-H1.17's test entries pass; a
  fixture one-pass loop recorded as self-review records it is read by the step
  machine and adds nothing to the review loop's window; a check fails the `polish`
  or the `self-review` skill when it leaves out a verb that starts the loop, begins
  or ends a pass, or ends the loop; no session's outcome changed.
- **Dependencies:** Task 11.2, Task 14
- **Citations:** D-55, D-49, D-11, D-18 · REQ-C1.4, REQ-C1.14, REQ-H1.14,
  REQ-H1.17
- **Estimated effort:** 1.5 days

### Task 12 — Readiness computed once for every unit kind

- **Deliverables:** One ready-flip readiness and audit computation over the
  store and the forge's current state, the same for spec tasks, flights and
  mission-control launches; configuration resolved from the session's row;
  the ready-flip helper and the readiness check as callers of it; the
  hosted-review run rule (once on the final head, once after each code fix
  round) reported as a readiness defect when broken; a pull request whose
  diff touches a configured operator-facing path shown not ready until an
  operator approval record for its ready flip names its current head, the
  path list's defaults-file entry (empty) and options-reference row; the
  computation's live switch, off when merged.
- **Done when:** a flight, a spec task and a mission-control launch with the
  same records produce the same readiness verdict, read from the forge
  fixture's current state; a fixture pull request touching a listed path is
  not ready with no record and with a record naming an earlier head, and is
  ready with one naming its current head, and one touching no listed path,
  or any pull request with the list empty, is judged as before; a session with a wrong or missing overlay variable
  still reads its own program's config; a pull request with a hosted-review run
  on a non-final head, with no code fix round between, reports the defect;
  the ready-flip helper serves a flight; a script whose body moves here has
  its committed side-by-side comparison passing (Task 3.1); with the live switch off no
  session's outcome changes, and the switch refuses to turn on in a fixture
  with no clean closed window.
- **Dependencies:** Task 11, Task 3.1
- **Citations:** D-11, D-17, D-25, D-34, D-44 · REQ-C1.6, REQ-C1.8,
  REQ-C1.11, REQ-G1.3, REQ-H1.5, REQ-H1.7
- **Estimated effort:** 2 days

### Task 12.1 — Readiness goes live

- **Deliverables:** The computation's shadow record over its window; the
  computation switched live after a clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once it
  decides live, its slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 12, Task 11.1
- **Citations:** D-25 · REQ-G1.9, REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 13 — Approvals as records, the request ledger, generated handovers

- **Deliverables:** The approval record (quoted words, time, text hash, act,
  target, commit) written by the core from the operator's harness-delivered
  answer, never from a model-supplied argument, single-use unless it carries
  a scope with an expiry, and the core performing an approved act on a match;
  the answer record, written by the core from the operator's own answer where
  it is given, bound to the question it answers and delivered by the core to
  the asking session; the request ledger carried with control-plane REQ-J's
  meaning and every change REQ-E1.19 lists, its
  verification entries listed by ID in the
  task's fixture index; the decision log's call digest beside its input
  digest (a forward migration), a request or follow-up opened over a
  logged refusal carrying it and closing as fixed only on a later allowing
  entry of the same host with the same call digest and no harness refusal,
  or on an operator record; a due follow-up still open
  stored as an inbox item for its program's mission-control role, with a
  prompt's redelivery and escalation, closing with the follow-up, a relay
  neither closing it nor changing its trigger (REQ-E1.18); the rule store's
  add, supersede and withdraw verbs
  in the core (`scripts/mc-rules.sh` kept at its path as a shim, its
  callers in the shipped skills and scripts passing the declaration), add
  and supersede refusing a rule with neither a review date nor the
  standing mark, and one that does not declare what it replaces (a rule in
  force in that store, which the call retires, or nothing), the migration
  marking the rules it brings in as undeclared for what they lack, the
  mark, date and declaration written to the rule's text export, the doctor
  printing rules past their date, undeclared ones and how many rules in
  force declare nothing; handover
  briefs generated from the store alone (the rules in force with their
  marks, then open units, requests, commitments, follow-ups, duties, live
  sessions with their owners and the unread inbox with worker results,
  each under its own heading) and diffed, no launch path of a mission
  control's successor taking brief text or a brief file from a session, a
  withdrawn rule named in a carried record printed with the withdrawing
  rule's id and date, a brief refused when the rule store cannot be read,
  take refused on a request or commitment neither acknowledged by the
  successor nor waived by an operator record; the idle-wait end and relaunch
  from a generated brief; the supervisor handover threshold from the measured
  cost curve; live switches, off when merged, for the records and for the
  ledger and handovers.
- **Done when:** a relayed go with a matching record performs its act with no
  model carrying it, and one without a record, with a mismatched commit, with
  an expired scope, or written by a model session is refused; an operator's
  answer given in one session reaches the asking session as an answer record
  carrying the quoted words, time, question id, asking session and text hash,
  with no session relaying it, and an answer record written by a model
  session, delivered a second time or delivered to another session is
  refused; the ledger and its text export are written only under the program
  home, and a write under a repository path is refused; a request captured on
  arrival survives a handover and
  blocks take until acknowledged or waived, and a closure without cited
  evidence is refused; two fixture sessions of one kind making the same
  call log the same call digest, and sessions of two kinds do not; a
  follow-up opened over a fixture refusal is refused closure as fixed on a
  session's word, on an allowing entry for another call, for the same call
  from another session kind, from another host, and on one the harness
  then refused, and closes on a later allowing entry for the same call
  there or on an operator record; a follow-up opened over no entry closes
  as before; an operator message is stored whole with its time,
  masked, and a brief and a steer each carry it whole; a merged pull request,
  a reply or a passing check offered as closure of a feedback message before
  its outcome item was shown is refused, as is evidence for a visible
  outcome with no image; an answer pending at a handover is an open request in the
  successor's brief and shown again, a message typed before it was shown does
  not close it, and the operator's next message or selection after it was
  shown does; a generated brief lists every rule in force, open unit,
  request, commitment, follow-up, duty, live session and unread result in
  the fixture store and prints its diff against the previous one; a rule
  withdrawn in the fixture store is absent from the brief's rules, and a
  carried follow-up naming it, or naming another fixture program's
  withdrawn rule by that program's name, shows the withdrawing rule's id
  and date and no text of the other program's rules; each launch path of a
  mission control's successor refuses a brief text and a brief file
  argument; with the fixture rule store unreadable the brief is refused and
  a failure raised; an add and a supersede with neither mark are refused,
  as is an add with no declaration of what it replaces and one declaring a
  rule not in force in that store, while one declaring a rule in force
  retires it and one declaring nothing is stored and counted on the
  doctor; a fixture follow-up due on the fake clock, and one due on a
  recorded event, pass
  the fixtures REQ-E1.18's test-spec entry lists; the ledger passes every
  fixture REQ-E1.19's test-spec entry lists,
  and its manual capture record on a real host is committed; a
  fixture rule past its review date (on the fake clock) still loads and is
  marked in the brief and on the doctor, a rule the fixture migration
  brought in is listed as undeclared, a rule's text export holds its mark,
  date and declaration, and the `mc-rules.sh` shim's
  committed side-by-side comparison against its shell original passes
  (Task 3.1); a
  worker whose wait passes the cache lifetime ends and is relaunched from a
  generated brief in a fixture; the threshold default cites its measurement;
  with each live switch off no session's outcome changes, and each switch
  refuses to turn on in a fixture with no clean closed window.
- **Dependencies:** Task 10, Task 11, Task 3.1
- **Citations:** D-8, D-12, D-16, D-17, D-25, D-30, D-34, D-37, D-43,
  D-44, D-45 · REQ-A1.11, REQ-C1.10, REQ-E1.5, REQ-E1.19, REQ-E1.10, REQ-E1.17,
  REQ-E1.18,
  REQ-E1.16, REQ-F1.6, REQ-G1.7, REQ-H1.12, REQ-H1.7
- **Estimated effort:** 5 days

### Task 13.1 — Approval and answer records go live

- **Deliverables:** The records' shadow record over its window; approval and
  answer records written live after a clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); an approval
  record and an answer record are written live from the operator's own
  answers; once they decide live, the slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 13, Task 1.9, Task 1.2
- **Citations:** D-8, D-25, D-30 · REQ-E1.5, REQ-E1.10, REQ-G1.9, REQ-H1.12,
  REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 13.2 — The request ledger and generated handovers go live

- **Deliverables:** The ledger's and handovers' shadow record over their
  window; both switched live after a clean closed window; the slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once they
  decide live, the slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 13.1, Task 10.1, Task 11.1
- **Citations:** D-12, D-25, D-37 · REQ-C1.10, REQ-E1.19, REQ-G1.9, REQ-H1.12,
  REQ-H1.6, REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 13.3 — The panel's status lines from the store

- **Deliverables:** The core writing the mission-control panel's lines from
  its records: one plain-language line per open unit saying what it is doing,
  every item waiting on the operator, and every pull request ready to merge,
  each with when its record was last read; the panel showing those lines in
  place of session handles, scopes, counts and health lines; its look
  unchanged. It changes no decision or session outcome, so it is not a slice
  and has no live switch (REQ-G1.9).
- **Done when:** in a fixture store with open units, an Awaiting-input item
  and a ready pull request, the panel shows one line per unit (its title and
  the step it is on), one per waiting item and one per ready pull request,
  each with the time its record was last read, and no session handle, scope,
  count or health line; a unit with no record shows as unknown, never as idle;
  the panel's own tests pass.
- **Dependencies:** Task 10.1, Task 13.2
- **Citations:** D-31 · REQ-C1.9
- **Estimated effort:** 2 days

### Task 14 — Review loops sized to the diff and stopped mechanically

- **Deliverables:** Lens selection from the reviewed diff, with later passes
  reviewing only what the previous pass changed; stop on the first pass that
  applies nothing; the project's gates run after a pass's fixes, never once
  per fix, a failing gate put right and run again inside the pass; a round cap and wall-clock budget as config ending the loop
  with a recorded outcome; a measurement of where review time goes before,
  the time spent in commit hooks named in it;
  the loop rule's live switch, off when merged.
- **Done when:** a fixture loop whose second pass applies nothing stops there;
  a later pass's lens set covers only the files the previous pass changed;
  in a fixture pass that applies three fixes the gates run once, after the
  third, and a gate that fails there is run again after its fix, before the
  pass ends;
  reaching the cap or budget records the outcome and runs no further pass; the
  before measurement is recorded; with the live switch off no session's
  outcome changes, and the switch refuses to turn on in a fixture with no
  clean closed window.
- **Dependencies:** Task 11
- **Citations:** D-18, D-25, D-42 · REQ-G1.1, REQ-G1.2, REQ-G1.10, REQ-H1.5
- **Estimated effort:** 2 days

### Task 14.1 — The review-loop rule goes live

- **Deliverables:** The loop rule's shadow record over its window; the rule
  switched live after a clean closed window; the after measurement as the
  slice report.
- **Done when:** the shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once it
  decides live, the before-and-after measurement is recorded as the slice
  report (REQ-G1.9).
- **Dependencies:** Task 14, Task 14.2, Task 11.1
- **Citations:** D-18, D-25, D-42 · REQ-G1.9, REQ-G1.10, REQ-H1.12, REQ-H1.6,
  REQ-H1.14, REQ-H1.15
- **Estimated effort:** half day

### Task 14.2 — What the review loop's trial counts

- **Deliverables:** The review loop's intended differences listed in its
  package (REQ-H1.14, D-49): a later pass's fix outside the files the narrowed
  review would have looked at (REQ-G1.1), and a budget stop (REQ-G1.2) on a
  review recorded after it was done; the head the core reads at a loop's start
  stored with the loop; under the new rule, and in its comparison, only a pass
  that ends on a clean work tree read as one that applied nothing.
- **Done when:** a fixture loop that differs only in such a fix is logged with
  the files, leaves the window clean and is shown in the go-live report, and
  one that also ends on another head spoils it; a late-recorded fixture loop
  is logged and leaves the window clean, and one missing any single sign, a
  first pass a second over the limit included, spoils it; a fixture pass
  ending with uncommitted changes ends no loop as converged under the new
  rule; no session's outcome changed.
- **Dependencies:** Task 1.9, Task 14
- **Citations:** D-49, D-18 · REQ-G1.1, REQ-G1.2, REQ-H1.14
- **Estimated effort:** half day

### Task 15 — CI rounds, the usage ladder and model tiers

- **Deliverables:** The per-file test-time budget (`scripts/check-test-time.sh`)
  judging, on a pull request, only files its diff touches, with one retry for an
  untouched file, and every file on any other CI run or where the diff cannot be
  read (REQ-G1.19), the CI job that makes the retry having the history back to the
  merge base and what a test file needs to run; one launch admission check in the core reading the usage
  ladder, the host-wide bound and the landing hold together, failing closed
  on an unreadable or refused read and refusing with one message naming
  each input that held, `scripts/mission-control-launch.sh` calling it in
  place of its own two holds; the landing hold's setting with its
  defaults-file entry and options-reference row; the launch script's
  operator-asked pass, recorded first, passing the three holds; model and
  effort tiers resolved by the core per
  launch kind and step; a defaults check failing a change to a shipped
  default of a cost measure (D-17) that cites no measurement, with the committed
  list of the settings it covers, each under its measure and a measure with none
  yet saying so; a live switch, off when
  merged, for the launch admission check and one for the model and effort tiers,
  and none for the test-time budget and the defaults check, which apply once
  merged (REQ-H1.16); the intended differences of the admission check and of the
  tiers listed in the package of each (REQ-H1.14), the landing hold's refusals
  among them.
- **Done when:** on a pull request an untouched file over budget is retried and
  reported, not failed, and a touched one fails; on a fixture run of the default
  branch, and on one of a pull request whose diff cannot be read, any file over
  budget fails; an unreadable usage, load, session or
  readiness read holds launches and raises an event; a fixture launch held
  by two inputs at once gets one refusal naming both; with the program's
  not-ready pull requests at the landing hold's value a new unit's launch
  is refused and a launch onto one of those pull requests is not; an
  operator-asked launch passes every hold but an unreadable read, recorded
  first, and one whose record cannot be written is refused; the admission
  check's committed side-by-side comparison against the launch
  script's two holds passes (Task 3.1); the tier resolver's fixtures pass; the defaults check fails
  a fixture change to such a default with no cited measurement, and passes one
  that cites its measurement and one that changes only another default; a script
  whose body
  moves here has its committed side-by-side comparison passing (Task 3.1); with each live switch
  off no session's outcome changes, and each switch refuses to turn on in a
  fixture with no clean closed window; the test-time budget and the defaults
  check have no registered switch, and no hook, core verb or launch calls either
  by itself; the fixtures of REQ-G1.19's and REQ-H1.16's test entries pass; each
  listed difference has a case it excuses and a near miss it does not.
- **Dependencies:** Task 1, Task 1.5, Task 3.1, Task 10, Task 12
- **Citations:** D-17, D-19, D-25, D-34, D-44, D-53, D-54 · REQ-A1.3, REQ-C1.6,
  REQ-G1.4, REQ-G1.16, REQ-G1.19, REQ-G1.6, REQ-H1.12, REQ-H1.14, REQ-H1.16,
  REQ-H1.7
- **Estimated effort:** 3 days

### Task 15.1 — CI rounds, the usage ladder and model tiers go live

- **Deliverables:** The shadow record over its window of each mechanism that
  has a live switch (REQ-H1.16 names the two of Task 15 that have none), those
  of Tasks 15.2 and 15.3 included; each switched live after a clean closed
  window; the slice report.
- **Done when:** each shadow record shows a clean closed window at the
  slice's configured length; the must-allow set passes (Task 1.2); once each
  decides live, the slice report is recorded (REQ-G1.9).
- **Dependencies:** Task 15, Task 15.3, Task 10.1, Task 12.1
- **Citations:** D-25, D-53 · REQ-G1.9, REQ-H1.12, REQ-H1.6, REQ-H1.14, REQ-H1.15,
  REQ-H1.16
- **Estimated effort:** half day

### Task 15.2 — A launch says what it is for, and signed tasks start through /orchestrate

- **Deliverables:** The launch check's purpose input (REQ-G1.16; Task 15 builds
  the other three): the goals list's setting, shipped unset, with its
  defaults-file entry and options-reference row, and its documented format; the
  goal and the reason as launch arguments, kept on the session's row, checked
  by and kept through the usage hold's queue (`scripts/mc-usage.sh`), and taken
  to another host (`scripts/fleet-remote.sh`) as REQ-G1.16 says; the doctor's
  line where no list is configured. The refusal of a signed task's launch that
  is not `/orchestrate`'s (REQ-G1.17), and the core's dispatch verb and record:
  the verb runs the existing selection and dispatch scripts' checks (the task
  derived ready among them) and ports none of them, every dispatch path of
  `/orchestrate` calls it, and each task in flight when the rule's switch turns
  on is recorded once as dispatched. Both rules reached from the three scripts
  that launch such a session outside `/orchestrate`
  (`scripts/mission-control-launch.sh`, `scripts/flight-dispatch.sh`,
  `scripts/offload-dispatch.sh`). One live switch for the two, off when merged,
  registered to a package of their own as a slice that replaces no path
  (REQ-H1.14), with must-allow cases for the launches each rule lets through.
- **Done when:** the fixtures of REQ-G1.16's and REQ-G1.17's test entries pass,
  each rule's refusal shown through each of the three launch scripts and
  failing once against the broken-build harness; with no list configured a
  fixture launch is judged as before, save a signed task's; with the switch off
  no session's outcome changes, and it refuses to turn on in a fixture with no
  clean closed window; the security pass is recorded.
- **Dependencies:** Task 15
- **Citations:** D-52, D-45, D-25 · REQ-A1.3, REQ-B1.6, REQ-G1.16,
  REQ-G1.17, REQ-H1.4, REQ-H1.6, REQ-H1.12, REQ-H1.13, REQ-H1.14
- **Estimated effort:** 4 days

### Task 15.3 — Signed work under another name is held at the ready flip

- **Deliverables:** The readiness condition on a claimed task (REQ-G1.18), in a
  package of its own that readiness's callers join to its result, with the
  forge reads it needs (the description and the commits' trailers) and its own
  live switch, off when merged, as a slice that replaces no path (REQ-H1.14);
  the status verb listing a program's launches and its suspect pull requests,
  with the forge read that lists a repository's open and recently merged pull
  requests, and the plans read by the parser today's drift check uses, with
  each task's repository as the spec format resolves it.
- **Done when:** the fixtures of REQ-G1.18's test entry pass, the refusal
  failing once against the broken-build harness; with the switch off no pull
  request's readiness changes, and it refuses to turn on in a fixture with no
  clean closed window; merging it leaves readiness's own window and switch as
  they were; the security pass is recorded.
- **Dependencies:** Task 13, Task 15.2
- **Citations:** D-52, D-11, D-25 · REQ-C1.6, REQ-E1.5, REQ-G1.18, REQ-H1.4,
  REQ-H1.6, REQ-H1.12, REQ-H1.13, REQ-H1.14
- **Estimated effort:** 1.5 days

### Task 16 — Measure the slices and retire the shell guards

- **Deliverables:** The aggregate report over the slice reports against the
  baseline for every measure of REQ-G1.9; the side-by-side decision record
  over REQ-D1.13's span with no floor disagreement; the human-directed removal
  of the enumerate-the-spellings shell guards on an operator approval record
  (REQ-E1.5); the prose rules whose code homes landed retired against their
  fixtures, with a check that fails when a retired rule names no fixture or
  its fixture passes against the broken-build harness's build with that code
  home removed; on that list, the mission-control skill's instruction to
  log each refusal by hand and the opt-in report filter.
- **Done when:** the report shows each measure before and after; the engine's
  and the shell guards' decision records show at least 7 days in a row side
  by side, live days counted, with zero floor disagreements and a decision
  from every session type (REQ-D1.13); the shell guards are absent from every
  shipped profile only after the operator's approval record for the removal
  exists; the removal is refused while Task 6's gate list holds an open-gap
  row, and a check fails on a fixture gate list holding one; the retirement
  check passes and fails on a fixture retired rule with
  no refusing fixture; the refusal-logging instruction and the report
  filter are on the retirement list, each with its fixture.
- **Dependencies:** Task 7.1, Task 8.1, Task 9.1, Task 10.1, Task 11.1,
  Task 12.1, Task 13.2, Task 14.1, Task 15.1, Task 5.2
- **Citations:** D-1, D-14, D-25, D-36, D-44 · REQ-A1.2, REQ-D1.13,
  REQ-D1.14, REQ-G1.9
- **Estimated effort:** 2 days

### Task 17 — The superseded-shell note and the language-neutral doctrine line

- **Deliverables:** A superseded-by note on the bootstrap bundle's
  portable-shell runtime decision naming this bundle's Go decision, recorded
  by the amendment ritual with the decision's body untouched, and a check
  failing when the note is missing or the old decision's wording changes; the
  security-posture "stay auditable" line reworded as language-neutral criteria
  with a docs page, keeping every normative token the original carried. It
  lands when the Go program lands (after Task 3).
- **Done when:** the note is recorded through the bootstrap bundle's own
  amendment, signed off at its kickoff, and the check fails on a fixture
  bundle with the note removed and on one whose old wording changed, and
  passes the real bundle; a token check
  shows every modal verb of the original line with its duty in the reworded
  one; the docs page exists and the check aggregate passes.
- **Dependencies:** Task 3
- **Citations:** D-34, D-2 · REQ-I1.4, REQ-I1.5
- **Estimated effort:** 1 day

## Awaiting input

- **Task 4** — point `convergence`, step `polish`, outcome `failed`, record
  `.claude/steps/000003/001-step-convergence.rec`; the local full suite has
  not passed (CI on the PR head is the gate). Question: how should the
  enforcement lens treat a superseded pointer, and is the last lens commit
  kept or reverted?
- **Task 5.2** — before the question check goes live,
  `planwright live-switch evaluate question-check` is run, which
  waits for an installed release REQ-H1.15 allows it on: the check's log entry
  written before its shadow record, and no trial input counted, nor switch
  turned on, under another version. None of these waits for Task 8.1. That
  release must also hold the fix taken off this list: a fixed note logged in
  place of a very large refusal reason. No other fix is recorded for this
  slice; one that is found is added here first.
- **Task 7.1** — before the core's turn is run for the sandbox profile, the
  installed release holds the fixes REQ-H1.15 names for every slice: the
  profile's log entry written before its shadow record, and no trial input
  counted, nor switch turned on, under another version. Beyond the findings
  Task 7.2 settles, none is recorded for this slice; one that is found is
  added here first.
- **Task 8.1** — review findings on Task 8 that wait for this task, to be
  settled before the engine's switch is turned on by any act (REQ-H1.15); a
  turn for another slice waits only for that slice's own list, and no turn is
  run without naming a slice. The review audits hold the detail, and each
  finding is listed there or here before this task starts. Recommended for the
  two found last: store a routine policy as the fallback only when the one
  last stored is still the one the call loaded beside; store it after the log
  entry and before the engine's trial record. Also open: the floor's and the
  routine classes' remaining path and option cases, the inbox's delivery and
  pruning, the supervisor's stop, the guard wrapper's answer when the engine
  is slow or the payload cannot be read, and a guard's refusal of a call the
  live engine only asks about. Question: beyond the code that judges its
  differences (REQ-H1.13), is the engine's own package enough to say when its
  trial restarts and its switch turns off, when it decides mostly through the
  floor, the parser and the routine classes' matcher?
- **Task 11.1** — before the core's turn is run for the step machine
  (`planwright live-switch evaluate step-machine`), the installed release holds
  the fixes REQ-H1.15 names for every slice: the machine's log entry written
  before its shadow record, and no trial input counted, nor switch turned on,
  under another version. It also holds Task 11.3 and, if the sandbox profile is
  live by then, the record broker answering a session's `step-run` and
  `review-loop` calls. No other fix is recorded for this slice; one that is
  found is added here first.
- **Task 15.1** — before the core's turn is run for a slice of Tasks 15, 15.2 or
  15.3, each named in a turn of its own, the installed release holds the fixes
  REQ-H1.15 names for every slice: the slice's log entry written before its
  shadow record, and no trial input counted, nor switch turned on, under another
  version. For the launch admission check and for the model and effort tiers it
  also holds Task 15's lists of intended differences, covering each answer the
  slice is built to give otherwise than the path it replaces. No other fix is
  recorded for these slices; one that is found, in the reviews of the three
  tasks included, is added here first, naming its slice.

## Deferred

- **Shared knowledge base and search receipt.** One searchable index across
  programs, refreshed when a research or review doc lands, with drafting,
  kickoff and UI steps that must cite a search receipt. Deferred because: a
  separate concern with its own seed, and the store this spec builds is its
  natural home. Confidence: high.
  **Gate:** GATE(when: task 10 completed).
  Citations: D-21; hub follow-up f-50 (Sources).
- **Mission-control mod redesign for both surfaces.** Deferred because: a UI
  concern that reads the store once it exists. Confidence: high.
  **Gate:** GATE(when: task 10 completed).
  Citations: D-21; hub follow-up f-41 (Sources).
- **Cross-host transport over SSH stdio.** The typed verbs tunnelled to the
  offload host. Deferred because: today's SSH rung works and the verbs must
  settle first. Confidence: medium.
  **Gate:** GATE(when: task 9 completed).
  Citations: D-21; the core-substrate research report (Sources).

- **Questions the record already settles are returned, not asked.** The
  question check (Task 5.1) also returns an operator-bound question that
  asks leave for an act the engine already allows from the asking session's
  row, or whose subject a rule in force or an earlier answer record already
  settles, quoting the record; the session may ask again only by saying
  what differs. Deferred because: it needs the engine deciding live to know
  what a session may already do. Confidence: medium.
  **Gate:** GATE(when: task 8.1 completed).
  Citations: D-36, D-33; hub rule r-143 (Sources).
- **Sandbox package on planwright's Linux host.** The operator-approved
  dotfiles change that adds the sandbox's missing package (D-22), routed by
  mission control; Tasks 7.1's and 7.2's host results need it. Deferred
  because: machine setup is never a task of this bundle. Confidence: high.
  **Gate:** GATE(when: task 5 completed). Citations: D-22.
- **The floor guards the audit log's path.** REQ-D1.10 holds a session
  editing its own audit log, but the store that holds the decision log takes
  its directory from its caller, so the floor has no path to guard. Task 7,
  whose shipped profiles write-deny the store and the decision log and so
  must name where they live, fixes that location; the floor's guarded paths
  gain it then.
  Deferred because: the location does not exist yet (an open gap under
  REQ-A1.1). Confidence: high.
  **Gate:** GATE(when: task 6 completed).
  Citations: REQ-D1.10, REQ-D1.14; Task 1.4's convergence review (finding
  19).
- **Service unit install on a host.** The operator's dotfiles change that
  installs Task 9's unit template where they choose service mode (D-22);
  Task 9.1's real-host results need it. Deferred because: machine setup is never
  a task of this bundle. Confidence: high.
  **Gate:** GATE(when: task 9 completed).
  Citations: D-22, D-3.
- **What must hold before the session path and service mode go live.** Three
  things. (1) A core turn acts only when the session that set it off overrides
  none of the worker registry, the program homes and the installed root. (2) A
  process that carries another worker's handle reads as unclear, once it is
  checked that no launcher passes a parent's handle on. (3) Service mode's
  daemon and the workers it launches are recorded processes, and evidence is
  read before one is retired. All three hold before Task 10.1 turns the session
  path on, and the third before Task 9.1. Deferred because: none is needed while
  the live switches are off. Confidence: high.
  **Gate:** GATE(when: task 10 completed).
  Citations: D-25, D-32 · REQ-F1.4, REQ-F1.5, REQ-H1.5.

- **Task 1.1's direction beyond the signed text, for amendment 6.** The
  operator's direction on resuming Task 1.1 (hub call under
  r-128) goes past D-20 and REQ-B1.8 in two places: "check the stream-json
  init event, which arrives before the first tool runs: retire a worker whose
  init event lacks the planwright@planwright plugin or its skills, raising an
  attention item that names the launch settings", with tmux, headless
  one-shot and tower launches waiting for the core supervisor; and "require
  the stand-down path to be a real planwright install, not any plugin named
  planwright". Task 1.1 builds both; requirements and design record them at
  core-rewrite's amendment 6, which amendment 7 does not replace. Deferred
  because: contract text changes only through the amendment ritual.
  Confidence: high.
  **Gate:** GATE(when: core-rewrite's amendment 6 is signed off).
  Citations: D-20 · REQ-B1.8.

## Out of scope

- Changing the human-gates list; machine setup on any host; employer data
  (see `requirements.md` Out of scope).
