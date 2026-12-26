# Fleet Hardening — Test Spec

**Status:** Ready
**Last reviewed:** 2026-11-08
**Format-version:** 2
**Execution:** derived — see the status render

Coverage mix: predominantly `[test]`, since every mechanism is deterministic script logic
(REQ-E1.3) and straightforwardly fixture-testable, including negative assertions (no `capture-pane`
on the push path, no `send-keys` in the decision channel, no `allow` for a deny-listed command, no
local-`main` advance after a fetch). `[manual]` is reserved for the platform-contract confirmations
that depend on the running Claude Code version (whether the `Notification` hook fires for a real
fork-park; on a real tmux dispatch, that the detached launch returns, leaves the operator's client
in place, and starts a worker whose own environment carries the pin and identity, and that the
worker's `SessionStart` hook fires). `[design-level]` covers
the checks whose signal is a design judgment rather than a mechanism's output — the doctrine statement
(REQ-E1.1), the review-confirmed halves of REQ-E1.2 / REQ-E1.4, and the remove-the-arm record
behind REQ-H1.3.

## REQ-A — Attention & decision signals

### REQ-A1.1 — Fork-park pushes `awaiting-human` via `Notification` [test + manual]

`[test]`: a fixture worker firing a `Notification` hook stub asserts the attention store gains an
`awaiting-human` row carrying a reason and a timestamp within one event cycle, and asserts no
`capture-pane` is invoked on that path; a payload-gating fixture asserts a permission-park /
idle-nudge `Notification` does not push a false `awaiting-human`; a resume fixture asserts the row is
cleared / superseded on resume (the exit edge). **Manual ownership:** kickoff pins the doc-level
fires-for-fork-park fact; **Task 2 execution** runs the end-to-end `[manual]` confirmation — against
the running Claude Code version, park a real worker at an `AskUserQuestion` fork and confirm the
`Notification` hook fires and the record is pushed (the version-sensitive platform-contract
confirmation D-2 flags).

### REQ-A1.2 — Tower learns by event watch, not pane poll [test]

A fixture asserts the tower-side watch reacts to a store-row change as an event (the watch callback
fires on the write), and asserts the fork-park signal path issues no `capture-pane` / pane-grep of
the worker.

### REQ-A1.3 — Fallback detector: footer-only, positive-anchor, debounced [test]

Three fixtures: (a) a pane with busy words in scrollback ABOVE an idle footer classifies idle (no
scrollback false-match); (b) a main-idle / background-busy pane (footer `Waiting for N background
agent`, no `esc to interrupt`) classifies busy; (c) a single-frame flap is suppressed by the
two-frame debounce. A fourth asserts the detector runs only as the reconcile backstop — where no hook
is registered, or where a registered hook has not pushed within the bounded reconcile interval —
never where a fresh hook push exists. A fifth asserts a pane with no positive at-prompt anchor (a
blank / loading screen, no busy marker either) classifies NOT idle — the direct test of the
positive-anchor requirement, so a starting-up worker is never misread as idle-at-fork.

### REQ-A1.4 — Decision record carries the full labeled option set [test]

A fixture fork asserts the written decision record contains every option's label and the worker's
recommendation, and that a reader selecting by label resolves to the correct option even when the
option order is the reverse of a sibling prompt (the 2026-07-19 Skip/Apply reorder case).

### REQ-A1.5 — Answer delivered by label, never `send-keys` [test]

A fixture asserts the answer is delivered through the attributed buffer-paste / structured-marker
path selected by label, and a negative assertion greps the channel implementation for any `send-keys`
menu-navigation path and asserts there is none.

## REQ-B — Dispatch hardening

### REQ-B1.1 — Ghost-text pin applied by the launch primitive [test]

A launched-worker fixture asserts `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` is present on the
worker process environment, set by the dispatch primitive's own construction (asserted without any
SKILL-prose step in the path).

### REQ-B1.2 — Pinned launch shape is auto-approved (no flood, no bare fallback) [test] (superseded by REQ-B1.6)

A fixture feeds the wrapped launch command through the `worker-command-guard` decision path and
asserts it is auto-approved (no permission prompt), so the pin-carrying launch never falls back to a
bare launch; a regression fixture reconstructs the 2026-07-19 bare-launch shape and asserts it is no
longer the path taken.

### REQ-B1.3 — Glob-footgun check [test] (superseded by REQ-B1.5)

The check flags a `Bash(<path>/:*)` directory-scoped rule and passes a `Bash(<path>/*)` rule; a
guard-against-false-positive fixture asserts the legitimate command globs (`Bash(git status:*)`,
`Bash(mise run:*)`, etc.) are NOT flagged. Runs under `mise run check`. `[design-level]`: review
confirms the `Bash(<dir>/*)`-not-`:*` rule is documented in the adopter allow-rule guidance and
cross-referenced from the ghost-text (D-5) and tower-guard (D-8) docs (the documentation half of D-6,
otherwise unverified).

### REQ-B1.4 — tmux dispatch yields a D-36 branch with no rename [test + manual]

`[test]`: a fixture asserts the dispatch primitive's resulting branch name matches the bootstrap D-36 grammar
`planwright/<spec>/task-<id>` with no post-launch `git branch -m` step — created by the single scoped
`git worktree add -b` call (D-7), with the mangled `worktree-<suffix>` name provably not the output,
`<base>` pinned to the freshly-fetched `origin/main`, and `<spec>`/`<id>`/`<suffix>` validated against
the D-36 grammar before interpolation (a metacharacter/`..`-bearing value is rejected — no shell
execution, no path escape). A guard over the bundle's dispatch/tower sources asserts the dispatch
primitive is the only bundle path that shells out to `git worktree`. Collision/orphan fixtures assert
a *live* concurrent/repeat dispatch aborts as already-in-flight (via `git worktree add -b`'s atomic
non-zero exit), while a *stale* orphan (dead branch/worktree, empty leftover `<suffix>` dir, or partial
create) is GC-adopted/rolled back so the dispatch proceeds; the create exit-code gates the attach. The
client-switch mitigation is asserted by fixture (the detached launch, D-10), the
tower deny floor is asserted to deny the dangerous `git worktree` forms, and a negative assertion
confirms no model/API call in the branch-naming path (REQ-E1.3). `[manual]`: confirm on a real dispatch
from inside a tmux client that the dispatch returns its report, the operator's client stays on its own
session, and the worker runs in the placed worktree on the `bootstrap` D-36 branch (the detached launch, D-10;
this replaced the former `--tmux=classic` confirmation at the 2026-10-04 extension, since no tmux-rung
worker launches with that shape any more).

### REQ-B1.5 — Exact-path allow rules and the wildcard-path check [test]

The wildcard-path check flags `Bash(<dir>/*)`, a version glob such as
`Bash(<cache>/planwright/*/scripts/x.sh *)`, a `..` segment in a command path, and a wildcard path
behind a shell prefix, and passes an exact script path followed by `:*` or a space and `*` arguments; its
message names the exact-path replacement. A premise fixture shows with the permission-matcher
model that `Bash(<dir>/*)` admits a `../` walk and the exact path does not. The `:*` never-match
check keeps its REQ-B1.3 cases and no longer passes `Bash(<dir>/*)` as correct. Exit-status cases:
a flagged rule in a shipped profile or a checkout's settings fails; one in the user's home
settings warns and does not fail; malformed or unreadable input is never reported clean. Hook
cases: the worker and tower command guards defer a `../` walk and an escaping symlink. Shipped
profiles and docs carry no wildcard command path, and the settings guidance names an exact path;
the doc-presence check confirms that guidance stays cross-referenced from the ghost-text (D-5) and
tower-guard (D-8) docs. Runs under `mise run check`.

### REQ-B1.6 — The command guards leave the printed launch line unapproved [test]

A fixture feeds the line `--emit-launch` prints through the `worker-command-guard` decision path and
asserts it is left unapproved, whichever checkout the session record names; the wrapper's `--print`
is approved under the same records, so the answer rests on the command the line names. A second
fixture asserts for both the worker and the tower guard that a wrapper call naming a command is left
unapproved and that `--print`, `--check` and `--emit-launch` are approved. An edited wrapper's
`--print`, which the worker guard does not trust, is left unapproved. A regression fixture asserts
the worker guard leaves the 2026-07-19 bare-launch shape unapproved. The approval of a declared check
command is `worker-permission-ergonomics` REQ-A1.18's to test, that of a declared command step
`custom-steps` REQ-G1.3's, and the list of script calls mission control's profile approves
`mission-control` REQ-G1.5's. What follows an unapproved line is Claude Code's own behaviour under
the mode each profile sets, which no fixture here asserts.

## REQ-C — Tower self-governance

### REQ-C1.1 — Tower profile wires a deterministic guard over the tower safe set [test]

A fixture asserts the tower-settings profile wires the tower command-guard as a PreToolUse hook and
that a representative tower orchestration command (a tmux relay, a `claude --worktree` launch, a
planwright script by literal path) is deterministically allowed by the guard.
*(Amended at amendment 2026-12-26: a wrapper call that names a command to run is left unapproved,
tested under REQ-B1.6.)*

### REQ-C1.2 — Distinct safe set; dangerous ops denied regardless of guard [test]

Assert the tower safe set differs from the worker safe set (a tower-only command allowed here is not
in the worker set, and vice versa); assert the guard is allow-only (never emits deny/ask); assert
every dangerous op is denied by the profile deny block regardless of guard output, across all
surfaces: the shell ops (merge, force-push in every spelling `--force`/`-f`/`--force-with-lease`/
`+`-refspec, amend, squash, rebase, `gh pr merge`, never-ready guardrails), default-branch writes and
local-`main` mutation (`git push …:main`, `reset --hard`, `branch -f`, `update-ref`), and the
equivalent GitHub MCP tools (`mcp__github__merge_pull_request`, `update_pull_request` draft→ready,
`push_files` / `create_or_update_file` / `delete_file` on the default branch). Assert the allow-set never matches
`claude --worktree … --dangerously-skip-permissions` / `--permission-mode` nor `tmux send-keys` /
`kill-session`; assert the sanctioned kickoff spec-PR ready-flip is distinguished from the denied
task-PR / tower ready-marking.

### REQ-C1.3 — Adversarial suite: zero false-allows, outcome-asserted [test]

An adversarial suite over the tower safe set asserts zero false-allows, including flag-appended
escalation probes (a `claude --worktree` command with `--dangerously-skip-permissions` /
`--permission-mode` appended is not allowed); asserts the guard fails closed on error / absence; and
asserts the *outcome* (the guard never emits `allow` for any deny-listed command) rather than relying
on documented Claude Code allow-vs-deny precedence (obs:4dda9fe1). The allow-before-classifier
evaluation order is recorded as a `[design-level]` / platform-contract note, not a guard-output
assertion. No LLM is invoked in the guard decision path (negative assertion).

## REQ-D — Freshness & propagation

### REQ-D1.1 — Freshness gate fetches and gates against `origin/main`, local `main` untouched [test]

A fixture with local `main` behind `origin/main` asserts the gate fetches `origin`, evaluates
currency and re-points `anchor-integrity`'s existing content-anchor check against `origin/main` (it
sees the newer anchor; this bundle re-points the ref, it does not implement anchor-hash comparison),
and that local `main` is byte-for-byte unchanged after the gate. A `no-remote` fixture asserts
structural graceful degradation; a distinct transient-fetch-failure fixture (present remote, fetch
errors) asserts the gate does not silently proceed against a stale ref (it retries, then blocks or
flags), separate from the `no-remote` path.

### REQ-D1.2 — Merge detection uses fetched `origin/main` [test]

A fixture where a task PR merged on `origin` but whose merge trailer has not reached local `main`
asserts the task is detected merged (not re-dispatched) after the fetch-based detection. A `no-remote`
/ transient-fetch fixture asserts merge detection degrades gracefully (does not falsely mark a task
merged or unmerged) when the fetch is unavailable.

### REQ-D1.3 — Tower observations reach `main` via a sanctioned path [test]

A fixture tower branch carrying committed observations, run through the bookkeeping path, asserts a
chore PR (or equivalent sanctioned carry) is produced landing them toward `main`; a no-observation
run asserts a clean no-op; assert the path never merges the PR and never advances shared local
`main`.

## REQ-E — Carried floors & control-plane doctrine

### REQ-E1.1 — Control-plane doctrine statement present and cited [design-level]

`[design-level]`: the doctrine statement exists in the design log (D-1, its durable home a future
tower-builder reads), extends `fleet-autonomy` D-10/D-18, and is cited by REQ-E1.1 and from the Goal
(in `requirements.md`) as the D-1 altitude record. Verified by review against the autopilot-reflex
altitude-gate expectation, not by a runtime test.

### REQ-E1.2 — No redefinition of `fleet-autonomy`'s shipped surface [test + design-level]

`[design-level]`: review confirms no task redefines the shipped attention store, classifier, or
wired hooks. `[test]`: owned by Tasks 2 and 4 (which extend the store) — the existing `fleet-autonomy`
suite continues to pass unchanged, AND a positive assertion confirms the specific shipped surfaces
(the attention-store schema, the five-state classifier, the five wired hooks) remain present and
behaviorally identical, so the regression is not a vacuous green from an untouched suite.

### REQ-E1.3 — No LLM in any control-plane decision path [test]

For each of the nine mechanisms this bundle ships (attention push, fallback detector, decision
channel, launch pin, glob check, tower guard, freshness gate, observation carry, dispatch branch
naming), a negative assertion confirms no model/API call occurs in its decision path.

### REQ-E1.4 — No auto-merge / autonomous-ready beyond the kickoff exception [test + design-level]

`[design-level]`: review confirms no task introduces auto-merge or autonomous PR-ready-marking.
`[test]`: the tower-guard deny block (REQ-C1.2) asserts `gh pr merge` and the never-ready guardrails
are denied, giving the floor a mechanical anchor.

## REQ-F — tmux launch behavior

### REQ-F1.1 — The launch returns once its outcome is known [test + manual]

`[test]`: on the Task 11 harness, a dispatch whose stub worker keeps running returns within the
fixture's bound with its report printed, and its exit status reflects the launch outcome, not the
worker's. A second flight dispatch from the same checkout, run with `PLANWRIGHT_FLIGHT_LOCK_WAIT=0`
while the first's stub worker is still running and its confirm step is still waiting, proceeds
(the lock was released once the session existed). The bounded case from the parked flight's
candidate commit, which hangs on the old launch, is kept as the regression. `[manual]`: Task 12's
real-dispatch confirmation.

### REQ-F1.2 — No tmux client is moved [test + manual]

`[test]`: the session is created with `-d`, and the stub worker's recorded argv carries no
`--tmux`, which is what moved the client under the old launch (the client switch happened inside
the launcher, so the stub tmux's call log alone cannot show it); across task and flight dispatches
no `switch-client` or `attach-session` call reaches the stub tmux either. `[manual]`: Task 12's
real dispatch leaves the operator's client on its session.

### REQ-F1.3 — The worker starts in the placed worktree [test + manual]

`[test]`: the stubbed session's start directory equals the physical placed worktree, and neither
`--worktree` nor `--tmux` appears in the worker argv. `[manual]`: on Task 12's real dispatch, no
second worktree and no `worktree-<suffix>` branch appear (a stub worker creates neither on any
code, so this half is confirmed live).

### REQ-F1.4 — The pin reaches the worker whatever the server's environment holds [test]

With the stub server's environment lacking every pinned value and holding a decoy
`PLANWRIGHT_ROOT`, the worker process's environment carries `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false`
and the dispatcher's resolved planwright root and fleet home; a stub launch that applies the
wrapper outside the session fails the fixture (REQ-H1.2's harness property is what makes this
assertion able to fail).

### REQ-F1.5 — The worker carries its registry identity [test + manual]

`[test]`: for a task dispatch and a flight dispatch, the worker's environment carries
`PLANWRIGHT_WORKER_HANDLE` and `PLANWRIGHT_WORKER_SCOPE` equal to the registry record's handle and
scope, plus the launch token; the wrapper's `--check` refuses a malformed or half-supplied option
with exit 2 and the dispatch then makes no `new-session` call; a liveness hook run with that
environment records a transition for the handle.
`[manual]`: on Task 12's real dispatch, the worker's process environment shows both variables and
its fleet-status row is distinguishable from an unlaunched unit.

## REQ-G — tmux launch safety

### REQ-G1.1 — Format-expanded values hold to the charset [test]

Fixtures feed a worktree path carrying `#`, `#(…)`, a space, and a control byte; each is refused
with a message naming the charset, and the stub tmux receives no call at all. The session-name
check is driven through its function (the dispatch only builds conforming names) with a name
carrying each of those bytes, a `.`, a `+`, a leading `-`, and one over 128 bytes; each is refused.
A charset-conforming path launches. A liveness probe whose name fails the check sends no
`has-session` and reads as live. Each fixture fails when its arm is removed (REQ-H1.3).

### REQ-G1.2 — Physical path; a wrong or missing start directory is refused [test]

A worktree reached through a symlinked ancestor is launched with its physical path; a start
directory removed between create and launch (through the launch's test seam) and one that is not
the physical worktree root joined with the suffix are each refused before `new-session`, and the
stub tmux receives no session creation.

### REQ-G1.3 — Every live launch passes the path-escape guard [test]

A live standalone `attach` is refused with a usage error and no tmux call, while `attach --dry-run`
still prints its plan (the detached plan); the dispatch arm's guard fixtures (symlinked `.claude`,
symlinked `.claude/worktrees`, symlinked leaf, a worktree resolving outside the primary checkout's
worktree root) each refuse with no tmux call.

### REQ-G1.4 — Repo-qualified names; collisions before side effects; failures touch only their own [test]

The computed session name is `<base>-<hash6>_<suffix'>` with every byte inside the session-name
charset, a dotted task id written with `_`, a basename with leading or disallowed bytes mapped per
D-14, and two checkouts sharing a basename producing different names. A live session already
holding the name aborts the dispatch as already-in-flight before the worktree, branch, marker, or
registry record exists (each asserted absent). A stub that makes `new-session` refuse a duplicate
after the create leaves everything in place (the worktree, branch, and marker untouched, no
registry record written) and exits already-in-flight. A stub that makes `new-session` fail for
another reason removes the worktree and branch this run created and clears the marker, keeps a
branch the run adopted, and a fixture whose undo step fails sees that step named in the report with
the original failure's status.

### REQ-G1.5 — Fail-closed resolution and a launch-bound startup confirmation [test + manual]

`[test]`: a `claude` resolving to a relative path, a missing file, or a non-executable file, and a
`tmux` that does not resolve, are each refused with their documented statuses before any durable
side effect. Task 13's outcome fixtures: a confirming stub worker reports started (exit 0); a
session that exits before confirming reports failed-at-startup with its documented status and
leaves the marker cleared; a session that stays up unconfirmed past the shortened cap, or whose
stub server is unreachable, reports started-unconfirmed with its documented status and the
handles, and each shipped caller of the primitive treats it as placed; a store row stamped before
the dispatch start, a row for the handle without this launch's token, and an unknown start time do
not confirm. The `SessionStart` arm writes `working` with the token for a valid identity, no-ops
with no identity, refuses a half-set identity without writing, and is wired in `hooks/hooks.json`
under both the `startup` and `resume` matchers. The usage header lists every exit status the launch
returns. `[manual]`: Task 13's real-dispatch confirmation, where the worker's `SessionStart` arm
fires and the dispatch reports started.

### REQ-G1.6 — The death handle comes from session creation [test]

The registered death handle equals the session name and window id the stub's `-P -F` output
printed, the registry record appears only after `new-session` succeeds, and a decoy pane whose
working directory is the worktree (created after the dispatch start) does not change it. A source
assertion scoped to the launch function finds no pane-working-directory lookup, and the flight
report names the session from the launch's report line.

### REQ-G1.7 — Liveness across the upgrade window [test]

Liveness fixtures treat a session under the new name and one under the prior launcher's
`<repo-basename'>_worktree-<suffix'>` spelling (including for a dotted repository basename) as live,
and a source assertion confirms no probe for the bare `<suffix>` or `worktree-<suffix>` name (for
the suffix or an alternate name) remains. Retiring the prior-launcher probe is the gated deferral in
`tasks.md`.

## REQ-H — tmux launch verification and docs

### REQ-H1.1 — Launch fixtures are bounded [test]

The Task 11 harness self-test: a deliberately blocking launch stub fails within the bound with a
non-hang diagnosis. A source assertion over the launch fixture files this extension adds or
rewrites (in `tests/test-fleet-dispatch-worktree.sh` and `tests/test-flight-dispatch.sh`) finds
every launch going through the bounded runner, and each file stays within its
`config/test-time-budget.yml` ceiling.

### REQ-H1.2 — Stub server environment differs from the dispatcher's [test]

The harness self-test: a stub session's command sees a variable set only in the stub server's
environment and does not see one set only in the dispatcher's.

### REQ-H1.3 — Every refusal arm has a fixture that can fail [test + design-level]

`[test]`: the refusal and failure fixtures listed under REQ-G1.1 through REQ-G1.6 exist and pass.
`[design-level]`: each was run once against the code with its arm removed and failed, as the PR
description records; the PR reviewer confirms that record before the PR is marked ready.

### REQ-H1.4 — Canonical compares; race-free, self-reaping stubs [test]

Launch fixtures pass when run under a symlinked temporary directory; concurrent stub calls leave
intact, non-interleaved logs; a deliberately leaked stub process makes the reaper self-test fail,
and after the suite no process a stub started is still running.

### REQ-H1.5 — No doc presents the old launch as the rung's [test]

The Task 14 check under `mise run check` fails on a fixture doc presenting
`claude --worktree <suffix>` (with or without `--tmux=classic`) as the tmux rung's launch, passes on
a doc labeling it an operator hand-launch, and passes on the repository.

### REQ-H1.6 — Seam discovery sees the launch; the exemption covers only the tower relaunch [test]

Seam discovery finds `fleet-dispatch-worktree.sh` through the `tmux new-session` launch shape and
its non-vacuity floor passes. A fixture copy of `fleet-tower-watchdog.sh`, fed to the discovery
through a directory argument or seam, gains a second tmux worker launch; the discovery reports it
as missing from the manifest while the tower relaunch stays exempt, and the unreached-exemption
guard still passes on the real file.

## REQ-I — The front door's authoring floor

### REQ-I1.1 — In-repository and floor-switching file-tool writes are refused in a /tower session, however launched [test + manual]

`[test]`: Task 16's suite feeds Edit, Write, and NotebookEdit payloads for a `tower`-kind session
targeting the primary checkout, a linked worktree, the git directory, a separate clone of the same
project, a clone of an unrelated project, a checkout root itself, Claude Code's user settings
files, and the plugin's installed root, and asserts a deny for each, while the session's memory
directory defers; a check asserts `hooks/hooks.json` carries exactly one PreToolUse entry whose
matcher matches the three tools and no other, running the file surface, with its explicit timeout.
Both run through `mise run check` in CI. `[manual]`: with the plugin loaded from the PR branch's
checkout, in a live `/tower` session launched with the tower profile (whose allow list names Edit
and Write) and in one launched with plain `claude`, a Write tool call into the checkout shows the
hook's deny reason (not the model declining to make the call) while a Write into a `mktemp` file
goes through, and a Write issued by an Agent subagent of the session is refused the same way,
confirming the hook's deny outranks the settings allow and that subagent calls carry the session's
mark on the running Claude Code version; the Task 17 PR description records the runs.

### REQ-I1.2 — The refusal names the rule and the route [test]

The Task 16 suite asserts the deny reason equals the constant naming the non-authoring rule, a
flight for a committed change, and the operator for a machine-local file.

### REQ-I1.3 — Deny or defer only; other targets and other sessions defer [test]

The Task 16 suite asserts, in a `tower`-kind session, that a temp-file target, a path outside every
repository, and a sibling path sharing a checkout's string prefix defer; that every in-repository
call defers in an `orchestrate`-kind session, a malformed payload included, and in an unmarked
session; that the file surface never emits allow and every defer exits 0 with no decision output;
and that on the unmarked path logging stubs on `PATH` record no external command, with a static
check finding no command substitution, pipeline, or subshell in the file surface's prefilter.

### REQ-I1.4 — The mark records its kind; tower is sticky [test + manual]

`[test]`: Task 15's tests assert the kind each marking path writes (the prompt hook, bare and
plugin-namespaced, and each of the two handshake spellings, the original being `orchestrate`),
that each spelling is refused with the "active" message and its body never runs, that a command
containing a spelling without equalling it marks nothing, that an `/orchestrate` refresh of a
`tower` mark leaves it `tower` while the `tower` handshake turns a kindless or `orchestrate` mark
into `tower`, and that a kindless mark reads `orchestrate`; `tests/test-tower-skill.sh` and its
`/orchestrate` counterpart find each skill running its own spelling. `[manual]`: the Task 17 PR
reviewer confirms `docs/fleet.md` states the kindless-mark window.

### REQ-I1.5 — Containment on both paths; fail closed in a /tower session [test]

The Task 16 suite denies, in a `tower`-kind session, a not-yet-existing nested target, a `..` path
climbing back into a checkout, an in-repository symlink to outside followed by `..`, a
temp-directory symlink into a checkout, a temp file that is a symlink into a checkout, a dangling
symlink whose target lies in a checkout, and a `.GIT` spelling on a case-insensitive volume where
the platform allows the fixture; and denies an oversized payload, a malformed payload, a tool name
outside the three, a missing target field, a relative target, a git that cannot run, and a signal
at the guard's pause point. Task 15's tests show an unsearchable store, a tampered mark, and an
unknown kind each read `tower`, so the file surface treats the session as `tower`-kind.

### REQ-I1.6 — The posture report and the docs describe the floor [test + manual + design-level]

`[test]`: `tests/test-tower-skill.sh` finds the posture step naming the authoring floor and tying
"active" to the handshake refusal and the `tower` kind, and a grep over `skills/`, `config/`, and
`docs/` finds no "The posture allows Edit and Write" sentence, its line-wrapped form included.
`[manual]`: the Task 17 PR description records the posture report reading active in a live
`/tower` session with the plugin loaded and not active with the plugin's hooks missing.
`[design-level]`: the tower skill, the tower profile's `_about`, and `docs/tower-posture-delta.md`
describe the refusal, that it is expected to hold over the profile's Edit and Write allow, and that
shell-spelled writes fall outside it; the PR reviewer confirms.

### REQ-I1.7 — The mark store is closed to the file tools in any marked session [test]

The Task 16 suite denies a Write and an Edit whose target lies inside the session mark store, in a
`tower`-kind and in an `orchestrate`-kind session.
