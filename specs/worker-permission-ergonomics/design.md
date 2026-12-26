# Worker Permission Ergonomics — Design

**Status:** Ready
**Last reviewed:** 2026-12-03
**Format-version:** 2
**Execution:** derived — see the status render

Origin-tag legend: `N` = new to this bundle; `C, <namespace> <id>` = carried
from another bundle's decision, the foreign id namespace-qualified.

## Decision log

### D-1: Altitude — a mechanism under fleet-autonomy's D-18 floor (N)

**Decision:** This deliverable sits at the **mechanism** altitude: a concrete
tool (a deterministic `PreToolUse` hook plus its wiring) that instantiates
fleet-autonomy's already-established D-18 doctrine floor ("no LLM in the
approval path"). It is not a new doctrine gap. The one altitude question that
surfaced during drafting — whether the known-safe allowlist should be a
core-owned fixed policy or an operator-configurable knob — is a
capability-vs-style call, resolved in D-8, not an altitude promotion of the
whole deliverable.

**Alternatives considered:**
- Treat the safe-shape allowlist as new doctrine (an "impulse/rule about how to
  think"). Rejected because: the governing principle — deterministic mechanics,
  no model in the approval path — already exists as fleet-autonomy D-18. The
  allowlist is a mechanical classification table, not a rule about how to think;
  promoting it to doctrine would bury a concrete mechanism in the doctrine
  layer (the rot autopilot-reflex step 5 warns against).
- Skip the altitude record entirely. Rejected because: a weak mid-flow
  altitude signal did fire (the recurring capability-vs-style call on allowlist
  configurability), so per autopilot-reflex the altitude call is recorded as an
  early D-ID cited from the goal, cheaply, rather than pencil-whipped in
  conversation.

**Chosen because:** placing the deliverable at mechanism (with the doctrine it
serves named as fleet-autonomy D-18, and the one capability-vs-style sub-call
isolated in D-8) is the honest altitude and keeps each piece where a reader can
find it. Cites `doctrine/autopilot-reflex.md` (the six steps and the altitude
triggers) rather than restating it.
*(Amended at the 2026-10-05 extension: D-8 is superseded by D-12, and the
extension's own altitude call is D-9.)*

### D-2: A deterministic PreToolUse auto-approve hook, not a fatter allowlist or `auto` mode (N)

**Decision:** Close the flood with a deterministic `PreToolUse` hook that
inspects the full (post-expansion) command string and returns
`permissionDecision: allow` for known-safe shapes, deferring everything else.
The hook considers only the Bash tool.

**Alternatives considered:**
- Launch workers in `auto` mode. Rejected because: `auto` is a server-hosted
  LLM classifier — a model in the single most security-sensitive decision a
  worker makes — directly violating fleet-autonomy D-18/D-19, and it is
  mechanically unshippable through the project-scoped worker-settings channel
  (`defaultMode: auto` is honored only from a user's own `~/.claude`).
- Ship a fatter static allowlist only. Rejected because: Claude Code matches
  allow rules against the literal `$VAR` token, never its expansion, and offers
  no persistent-allow for expansion-flagged or loop commands — so a static
  allowlist cannot silence the exact shapes that flood, no matter how fat.
- Do nothing / require hands-on tmux prompt-answering. Rejected because: it
  floods the tower context and forces the operator to type into worker input,
  straining the never-type-into-worker-input posture.

**Chosen because:** a `PreToolUse` hook sees the fully-expanded command
(handling the `$VAR`-path and loop shapes the static allowlist cannot),
is deterministic script logic (D-18-clean, no model), returns allow-only, and
cannot override `deny`/`ask` — the flood closes with every guardrail intact.

**Superseded-by: D-10** (2026-10-05) — its rationale rested on the hook
seeing the fully-expanded command, which was never true: Claude Code hands a
hook the raw command string. The hook choice stands; the premise does not.

### D-3: Allow-only, defer-everything-else, every-segment-safe (N)

**Decision:** The hook only ever upgrades a command to `allow` or defers; it
never emits `deny`/`ask`. A compound command is approved only if every segment
(quote-aware split on `;`, `&&`, `||`, `|`, `&`, newlines) is independently
known-safe; any ambiguity (unbalanced quotes, command/process substitution, a
non-`/dev/null` write-redirect, an unrecognized verb) defers. The known-safe
set is a conservative allowlist, not a denylist.

**Alternatives considered:**
- A denylist (approve everything except a blocked set). Rejected because: an
  unbounded default-allow surface is the wrong safety posture for a permissions
  mechanism; a new dangerous verb defaults to approved.
- Give the hook a `deny` capability. Rejected because: blocking already lives in
  `permissions.deny` (which the hook's allow cannot override anyway); a hook
  that both allows and denies would duplicate and could contradict the deny
  block. Approval is upgrade-only; denial stays in one place.

**Chosen because:** allow-only + conservative-enumeration + every-segment-safe
is the posture with zero false-allows: the validated prototype demonstrated it
across ~30 adversarial cases and a live run, and the one false-allow found
(`echo ok; rm -rf x`) was a splitter bug the every-segment rule is designed to
catch once fixed.
*(Amended at the 2026-10-05 extension: allow-only and every-segment-safe
stand; command substitution is admitted under D-11's narrow rule, segments
are read in run order (D-19), and write-redirects and writers inside an
enabled policy arm's roots are approvable (D-12, D-14).)*

### D-4: `jq` for JSON field extraction, with graceful degradation; analysis in pure shell (N)

**Decision:** The shipped hook is portable POSIX/bash. It extracts `tool_name`
and `tool_input.command` from the hook-stdin JSON with `jq`; when `jq` is
absent it degrades to deferring every command. All command-analysis logic
downstream of extraction is pure shell.

**Alternatives considered:**
- Python (the prototype's language). Rejected because: not on planwright's
  portable runtime bar (bootstrap REQ-K1.5); the prototype used it for
  iteration speed only.
- Hand-rolled POSIX sh / awk JSON parsing. Rejected because: the command field
  holds arbitrary shell with arbitrary JSON escaping; hand-parsing it in a
  security boundary risks a false-allow on a crafted command — hand-rolled JSON
  parsing for a trust decision is an antipattern.

**Chosen because:** `jq` parses the two fields correctly, and its absence
degrades safely to today's behavior (defer → normal prompt), never to a
false-allow — the same jq-with-degradation pattern the shipped `tasks-pr-sync.sh`
hook already uses. Only the two-field extraction depends on `jq`; the
security-critical analysis stays in auditable pure shell.

### D-5: Worker-scoped wiring via `worker-settings.json`, not the plugin-global hooks (N)

**Decision:** Wire the hook into `config/worker-settings.json` as a
`PreToolUse` (Bash) hook, referenced through `${CLAUDE_PLUGIN_ROOT}` (the same
mechanism `hooks/hooks.json` uses), keeping `defaultMode: default` and the
`deny` block verbatim. Do not add it to the plugin-global `hooks/hooks.json`.

**Alternatives considered:**
- Add the hook to the plugin-global `hooks/hooks.json`. Rejected because: that
  file governs every session running the plugin — the tower and any human's
  interactive session included — so it would silently auto-approve commands far
  outside the dispatched-worker blast radius this mechanism is scoped to.
- A separate, new settings file for the hook. Rejected because:
  `worker-settings.json` is the established, human-reviewed worker-permissions
  channel; a second file fragments the review surface for no benefit.

**Chosen because:** `worker-settings.json` already scopes exactly to dispatched
workers and is already the human-reviewed permissions artifact; wiring the hook
there keeps blast radius and review surface where they belong, and
`${CLAUDE_PLUGIN_ROOT}` resolves the script path under a marketplace install.

### D-6: Reconcile with fleet-autonomy REQ-E1.4/D-19 in place, by citation (N)

**Decision:** fleet-autonomy REQ-E1.4/D-19 states the static allowlist "SHALL
remain the sole permission-approval mechanism for dispatched workers." This
spec adds the deterministic hook as a second approval component but reconciles
in place: the hook is deterministic (honors D-18), human-reviewed, and shipped
through the same `worker-settings.json` channel, so it honors D-19's actual
intent (no LLM in the approval path) and is not the `auto` mode REQ-E1.4 ruled
out. fleet-autonomy REQ-E1.4/D-19 is cited as a Source; no cross-bundle
supersede is written.

**Alternatives considered:**
- Cross-bundle supersede REQ-E1.4 (reword to "sole model-based approval
  mechanism"). Rejected because: it reopens a signed-off Ready sibling spec
  (Ready→Draft under the reopen cycle) and demands its own re-kickoff — heavy
  process for a tension that the intent reading already resolves.
- Ignore the tension. Rejected because: leaving an apparent contradiction
  between two live bundles unaddressed is exactly the drift the citation
  discipline exists to prevent.

**Chosen because:** the letter of "sole" was aimed at excluding the `auto`
classifier; a deterministic, same-channel, human-reviewed hook is categorically
not that. Citation-in-place records the reconciliation where the next reader
finds it without reopening a bundle about to execute.

### D-7: Root-cause literal-path invocation as complementary defense-in-depth (N)

**Decision:** `/execute-task`, `/orchestrate`, and `/spec-kickoff` resolve the
plugin/planwright root once and invoke plugin scripts by resolved literal
absolute path rather than through an unexpanded shell variable. The literal-path
**allow entry** in a worker's settings is install-location-specific and stays
adopter-documented, not hardcoded into the shipped `config/worker-settings.json`.

**Alternatives considered:**
- Rely on the hook alone. Rejected because: when `jq` is absent the hook defers
  everything, and a `$VAR`-path script invocation is *never* persistent-allow-
  able under the static allowlist — so the most common worker command shape
  keeps flooding on the degraded path. Literal-path invocation makes it
  statically approvable independent of the hook.
- Hardcode a literal-path allow entry into the shipped `worker-settings.json`.
  Rejected because: the plugin cache path is per-install (per-home); a hardcoded
  path is non-portable. The portable, durable change is the skill-side
  literal-path invocation; the allow entry is adopter-specific and documented.

**Chosen because:** literal-path invocation is both the root-cause fix the
observation identified and a defense-in-depth layer beneath the hook: it closes
the flood for the `jq`-absent degradation path and is simply the more correct
way to invoke a plugin script. Cites obs:344dd129.

### D-8: Fixed conservative core allowlist; no operator-configurable knob yet (N)

**Decision:** The known-safe allowlist is a fixed, conservative policy owned by
core, not exposed as an operator-configurable config knob. An operator who
needs a different set shadows the hook script through the overlay mechanism.

**Alternatives considered:**
- Ship a config knob to extend/override the allowlist. Rejected because: this
  is security-sensitive, and per the customization-boundary default tilt an
  unproven preference stays in an overlay until drain-loop evidence shows it
  generalizes. A configurable allowlist is a widened attack surface adopters
  could misconfigure, with no evidence yet that multiple contexts want it.

**Chosen because:** the capability-vs-style boundary here favors a fixed core
policy: the general *capability* (a deterministic pre-approval hook) lands in
core, but the *specific safe set* is a conservative default, not a knob, until
recurring drain-loop observations earn the graduation. The deferral is recorded
in `tasks.md` with a drain-evidence gate. Cites `doctrine/customization-boundary.md`.

**Superseded-by: D-12** (2026-10-05) — the drain evidence this decision
waited for arrived (the live-fleet observations D-12 cites and the operator's
direct delegation), so the configurability graduates as the self-approval
policy; a free-form per-verb allowlist extension still does not.

### D-9: Altitude of the 2026-10-05 extension — policy plus mechanism, one doctrine clarification (N)

**Decision:** The extension sits at two rungs of the altitude ladder, with one
doctrine sentence. The **capability** is a worker-side self-approval policy:
a core config knob whose arms the guard evaluates. The **mechanism** is the
guard's added grammar and the launcher's scratch root. The operator's chosen
arms are a **local value** in an overlay. The **doctrine** gains one
clarification, placed where the existing rule already lives (the
inter-orchestrator-coordination doctrine's "never answer a worker's
permission prompt on the tower's judgment" section): unattended means
out-of-policy prompts park for the operator, and the configured policy is the
only self-approval surface.

**Alternatives considered:**
- Mechanism only, no doctrine sentence. Rejected because: the seed pinned two
  altitude claims ("Wasn't this supposed to be unattended?"; "define the
  self-approval surface as one configurable standing policy instead of a live
  delegation to the tower"), and the live run showed the gap: the operator
  had to delegate to a tower outside any written rule. Without the doctrine
  statement the next session repeats that delegation.
- A new doctrine document for unattended operation. Rejected because: the
  governing rule already exists in inter-orchestrator-coordination; a second
  document would split one rule across two homes.

**Chosen because:** each piece lands where autopilot-reflex step 5 places it.
The policy is a seam adopters set, the guard fills it, and the one sentence of
doctrine states the contract the seam serves. Cites the pinned seed claims
(Sources) and `doctrine/autopilot-reflex.md`.

### D-10: The hook decides from the raw command string (supersedes D-2's rationale) (N)

**Decision:** The deterministic PreToolUse hook stays the approval mechanism
(D-2's choice), on a corrected premise: Claude Code hands the hook the
command exactly as written, with `$VAR` references and assignments
unexpanded. Every expansion the guard approves, it resolves itself from text
the same command supplies, and anything it cannot resolve defers. Assertions
about platform behaviour are pinned by observation, not taken from prose:
the deny outcome is asserted against the real deny block (REQ-A1.11), and the
matcher's behaviour inside a command substitution is observed and recorded
(REQ-H1.2).

**Alternatives considered:**
- Keep D-2 unchanged. Rejected because: the stated premise is false
  (measured on CLI 2.1.270 through a `--settings` hook), and a stale premise in
  a security decision is exactly what the observation behind the live
  false-allow traced the defect to.
- Replace the hook (for example with a static allowlist only). Rejected
  because: D-2's other reasons still hold; the static matcher refuses every
  `Contains simple_expansion` shape and offers no persistent allow for them.

**Chosen because:** it keeps the working mechanism and fixes the reasoning the
guard's grammar is built on. Cites obs:9c1cf997, obs:4dda9fe1, obs:aed9ca33.

### D-11: Command substitution — fix it at the source, admit only the argument-independent form (N)

**Decision:** Two layers. **Source:** plugin scripts resolve the values
workers fetched by substitution (`step-record.sh --head` defaults to the
current `HEAD`), so the commonest shapes disappear. **Guard:** a `$(…)` is
admitted only when its inner text independently passes the read-only
analysis, it has no nesting, no backtick and no parenthesis inside a quote,
and its output (directly or through a variable assigned from it) reaches only
argument-independent positions: operands of verbs whose approval ignores
operand values (the trusted repo and plugin scripts, `echo`, `printf` after a
literal format, and `test`/`[` without `-v`). The `-v` forms and a `printf`
format are excluded because bash evaluates a `-v` operand as an arithmetic
subscript, which runs any `$(…)` inside it, and `printf -v` assigns a
variable. Under that condition the unknown text is equivalent to some
literal the guard would already approve, so the substitution cannot smuggle
anything an argument screen exists to stop. The same reasoning closes the
live hole: any unresolved or opaque `$` reaching a screened operand defers,
and a `for` variable is checked once per literal head word.

**Alternatives considered:**
- Always defer substitution and rely on the skills-emit-plain-commands flight.
  Rejected because: the replay shows workers improvise the shape (a launch
  prompt saying "no `$()`" did not stop the 80-minute stall), and it was about a
  fifth of the residual prompts.
- Admit substitution wherever the inner command is read-only. Rejected
  because: the outer verb's argument screens would then judge text they never
  see; the `find . $(echo -exec id \;)` class is exactly that.
- Defer and send the worker a reason so it rewrites the call. Rejected
  because: it needs a hook decision other than allow, which REQ-A1.2 forbids,
  and depends on unverified hook behaviour; it stays available as later
  research.

**Chosen because:** the source fix shrinks the need, and the guard rule is
argued sound, not just tested, which matters after the awk lexer lesson (a
partial parser in an allow-only screen produced four working false-allows in
an hour). The parser surface is kept deliberately small. Cites obs:9255e1d1,
obs:3ed95276 (lesson), the live-run prompt replay (Sources).

### D-12: One configurable self-approval policy, read-only by default (supersedes D-8) (N)

**Decision:** The worker's self-approval surface is one config knob,
`worker_self_approval`, resolved through the overlay layers last-value-wins,
its value a space-separated list of additional arms: `own-branch` (writes
confined to the worker's unit branch and worktree) and `scratch` (writes under
the worker's scratch root). The `read-only` arm (every pre-extension approval
category plus the REQ-E shapes) is always in force. Core ships the empty list.
An operator enables the other arms in an overlay. A value with any unknown
member, or one that cannot be read, resolves to the empty list. Last-value-wins
rather than a union lets a machine-local overlay narrow a repo-tracked value.
The launcher resolves the value once into the session record (D-23); the
guard is the only evaluator.

**Alternatives considered:**
- All three arms on by default. Rejected because: customization-boundary
  requires a core capability to land opt-in with a behaviour-preserving
  default; an upgrade must not silently widen what every adopter's workers
  write unasked.
- A live delegation to the tower (the operator's 2026-10-03 stopgap).
  Rejected because: doctrine forbids the tower answering a permission prompt
  on its judgment, the harness classifier refused a tower-side filter as a
  bypass, and a live delegation is not a written rule anyone can audit.
- Separate knobs per arm. Rejected because: the seed asks for "one
  configurable standing policy", and one set-valued knob reads as one policy
  with a single fail-closed fallback.

**Chosen because:** the general capability (self-approval by arm) lands in
core, the operator's value lands in an overlay, and the default keeps
today's write posture (no new write approvals). Cites `doctrine/customization-boundary.md`, obs:1f1141ec,
obs:82bab6e3, the operator's live-run delegation (Sources).

*(Amended at the 2026-12-03 amendment: its last sentence, the guard as the
only evaluator, is superseded by D-40 once it goes live.)*

### D-13: The floor is checked first and composes with the existing guards (N)

**Decision:** Before any arm is evaluated, the guard refuses to approve the
floor: PR merge, the ready flip and its undo, force-push, amend, rebase,
squash, branch reset, any `git push`, a write-classified segment whose target
falls outside the worktree, the scratch root, and `/dev/null`, a write to a
D-22 excluded path, every `gh` write, and anything a `Bash(…)` deny rule
matches. The `own-branch` arm's base merge additionally requires human-gates'
`worker_base_merge` to allow it; `policy-guard.sh` keeps running beside the
command guard and stays the deny-emitting layer, judging its own inputs. The
`own-branch` arm deliberately does not grant human-gates' `unpushed_rewrite`:
the guard never approves an amend or rebase. A rebase still reaches the
operator; a permitted amend runs under the profile's static `git commit`
rule, as it did before this extension.

**Alternatives considered:**
- Let the arm grant whatever the human-gates policy permits. Rejected because:
  the operator's delegation named force-push, amend and rebase as the floor;
  the policy guard permitting an act means it is not refused, not that it may
  run unasked.
- Encode the floor only in the deny block. Rejected because: deny globs are
  best-effort against exotic spellings (the profile's own `_about` says so);
  the guard classifying the same acts gives a second, independent refusal to
  approve.

**Chosen because:** an allow-only guard that refuses the floor before
consulting the policy cannot be configured into approving it, and the
existing deny-emitting layers stay authoritative. Cites the operator's
live-run delegation (Sources), human-gates Task 10 (Sources).

*(Narrowed in part by D-37 (2026-11-19): the own-unit push and body edit
leave the floor.)*

### D-14: A launcher-created scratch root, writes only (N)

**Decision:** The worker launcher creates one scratch directory per worker,
owned by the worker, exports it as `TMPDIR`, and records it in the session
record (D-23); a literal `$TMPDIR` resolves to that recorded root. The
`scratch` arm approves writes whose targets canonicalize inside it, never
executing or sourcing anything there. The root survives `recover` and
relaunch and is removed by the worker's final stop or reap.

**Alternatives considered:**
- Trust any path under `/tmp` or the system temp root. Rejected because: other
  sessions and users write there; "created by this worker" cannot be decided
  from a path under a shared root.
- Trust directories the worker made with `mktemp` earlier in the session.
  Rejected because: the guard is stateless per call and would need a
  side-store of minted paths, a new writable trust input.
- Approve executing scratch scripts. Rejected because: running self-written
  code is arbitrary execution; it would make every command approvable by
  writing it to a file first (140 of the replayed prompts were exactly that
  shape, which is why the rule must be stated).

**Chosen because:** a root the launcher creates is decidable from the path
alone and needs no state. Cites obs:1f1141ec, obs:65c35236.

### D-15: The profile ships the static read-only allow set and the `-u` push spelling (N)

**Decision:** `config/worker-settings.json` gains static allow rules for the
read-only verbs the operator's user-scope stopgap carried that print no
file content (`wc`, `ls`, `stat`, and the read-only `git` subcommands Task 12
enumerates), plus `git push -u origin`. A static rule skips the guard's
argument screens, so the set admits no verb that prints an arbitrary path's
content (`grep`, `cat`, `head`, `tail`, `jq`, `cut`, `diff`: D-27), and no
verb with a file-writing or program-running form: `find`, every `sed` (its `w`/`e`
commands work under `-n`), `sort` (`-o`, `--compress-program`), `uniq`
(output-file operand), and the diff-family `git` subcommands (`--output`),
`git grep` (`-O`), and `git cat-file` (`--textconv`) stay with the guard,
which approves their safe forms; `awk` and `xargs` defer everywhere. Each
rule passes the permission-matcher fixture table. The profile's `deny` block
grows only by the `Write`/`Edit` path rules D-22 and D-23 add and the
`Read` rule D-27 adds.
*(Amended at kickoff 2026-10-05: `sed -n`, `sort`, and `uniq` dropped from
the stopgap's set.)*
*(Amended at the 2026-10-10 extension kickoff: the seven content-printing
verbs dropped and the `Read` deny rule added (D-27).)*

**Alternatives considered:**
- Leave the static layer alone; the hook covers these. Rejected because: the
  hook degrades to deferring everything without `jq`, and Claude Code's own
  matcher splits compounds per subcommand, so the static rules approve some
  shapes the hook defers.
- Recommend user-scope rules in the docs. Rejected because: user scope widens
  the operator's interactive and tower sessions too, the blast radius D-5
  rejected for the hook.

**Chosen because:** it moves the stopgap to the profile it belongs to. Cites
the dotfiles stopgap (Sources), obs:33812f90.

**Superseded-by: D-28** (2026-11-02), in part — `wc` leaves the static set;
the rest of the decision stands.

### D-16: Profile changes reach a worker only by relaunch; the supervisor offers one (N)

**Decision:** The fleet guide states that permissions and the policy's
launch-time inputs load at session start. The stream-json supervisor's
`recover` already resumes a stopped worker's persisted session with the
installed profile passed explicitly (the Claude Code sessions documentation
states a resumed session does not restore `--settings`). It gains a
`relaunch` verb for a live worker: a graceful `stop` then `recover`, refused
while the worker holds a lock the stop would release, re-resolving the
session record (D-23) from current config and keeping the scratch root.

**Alternatives considered:**
- Document only (`stop` then `recover` by hand). Rejected because: the two
  steps leave a window where the lock and pending asks are unaccounted for,
  and the session record must be re-resolved, which `recover` alone does not
  do.
- Hot-reload settings. Rejected because: the harness offers no such mechanism.

**Chosen because:** it turns "the fix never reaches running workers" into one
supervisor command. Cites the live-run report (Sources).

### D-17: The meta-tower runs the single-spec step itself (N)

**Decision:** Under `--meta`/`--fleet`, the meta-tower performs the chosen
spec's single-spec step (per-spec lock, freshness gate, dispatch record,
worker launch) in its own session under its own tower profile, by calling a
plugin script that carries the step's mechanical part (so CI tests it). The
subordinate tower session is removed. The orchestration-modes doctrine's meta
step is amended to match.

**Cross-bundle reconciliation:** this reverses orchestration-fleet D-6's
subordinate-tower clause (and its REQ-D1.1), which rejected "one tower that
interleaves units from several specs itself" for state- and
contention-coupling reasons. Those reasons are answered rather than ignored:
the meta-tower still runs one spec's step at a time under that spec's lock and
holds no per-spec state between steps, so the step stays disposable and
rebuildable from disk. orchestration-fleet is Done and is not edited; this
note and the Sources entry are the lineage a reader of D-6 follows.

**Alternatives considered:**
- Keep the subordinate session and pin the tower profile when the launch role
  is a tower. Rejected because: it keeps a whole session per dispatch whose
  only job is one deterministic step, and adds a launch-role input the
  structural settings pin must trust.
- Leave it. Rejected because: the subordinate's bookkeeping prompts the
  operator before any worker starts (four prompts in the live run).

**Chosen because:** work-placement's smallest-sufficient-rung and
tower-frugality axioms: a session is not the smallest rung for one
deterministic step. The per-spec lock still serializes the step, so the
division of labour the meta-tower doctrine protects is kept by the lock, not
by a session boundary. Cites the work-placement doctrine (Sources),
orchestration-fleet D-6 (Sources).

### D-18: Standing-decision segment matching is deferred behind settle delivery (N)

**Decision:** tower-comms' literal-prefix matcher is left unchanged. Matching a
standing decision over split segments is deferred until a standing-decision
settle actually answers the worker's live prompt.

**Alternatives considered:**
- Supersede tower-comms REQ-E1.5 here. Rejected because: a settle today closes
  the queue item without unblocking the worker (obs:fd1824a4), so a wider
  matcher closes more items while workers stay blocked, and the edit would
  move tower-comms' anchor mid-execution.
- Reconcile by citation in place. Rejected because: the two match rules would
  differ in meaning, the drift citation-in-place avoids only when meanings
  agree.

**Chosen because:** with the worker-side policy, in-policy commands never
reach the tower, and the remaining value depends on a fix another bundle
owns. Recorded as a gated deferral.

### D-19: Segments are analysed in run order; `cd`, plain assignments, and timing verbs are modelled (N)

**Decision:** The analyzer walks the segments in order, carrying the state a
segment establishes, but only across `&&` from a segment that runs
unconditionally in the current shell: after `;` a failed `cd` leaves the old
directory in force, and `|`, `&`, and `||` run in another shell or
conditionally. A `cd` to a plain literal naming an existing directory inside
the session's own worktree sets the working directory for what follows; any
other `cd` defers. A `NAME=<plain literal>` assignment makes later `$NAME`
that literal, for any value, under the shipped name screen; any other
variable-writing form (`read`, `printf -v`, `mapfile`, …) makes the variable
opaque. `time` and flagless `timeout <duration>` are transparent prefixes.
The read-only set gains the wait and inspection verbs the replay surfaced.

**Alternatives considered:**
- Approve `cd` anywhere. Rejected because: later segments' containment checks
  would be judged against the wrong directory, and a `cd` out of the worktree
  is the first step of every write-outside-worktree shape.
- Restrict assignment resolution to trusted-root paths (today's rule).
  Rejected because: workers assign ordinary literals (`f=roles/...; grep $f`)
  and the substitution is exactly what the shell does with a plain literal.

**Chosen because:** these shapes were the largest single class in the replay
(a leading `cd` alone was about a quarter of the prompts), and each is
resolvable from the command text alone. Cites obs:885bc3c9, obs:01629047,
obs:23a619c0, the live-run prompt replay (Sources).

**Known residual:** Claude Code prompts on its own when a `cd` changes
directory before a `git` call (a safety gate against running another
directory's git hooks), and a hook `allow` does not suppress it. Approving
`cd` therefore helps non-`git` chains only; for `cd <worktree> && git …` the
fix is upstream: a worker already runs in its worktree, so the guide and the
launch text say to issue `git` without a `cd`. The same holds for Claude
Code's sensitive-path prompt on reads under the harness's own plugin
directories. Cites research: Claude Code permissions doc (Sources).

*(Amended at the 2026-10-10 extension: a plain assignment also carries
across `;` and `||` (D-24), and a whitespace-bearing value resolves only
inside double quotes (D-25).)*

*(Amended at the 2026-10-10 extension kickoff: the carry also crosses a
newline (D-24).)*

### D-20: A sanitized corpus of real prompts is the acceptance test (N)

**Decision:** A sanitized corpus drawn from real worker prompts joins the
adversarial suite: every in-policy row approves under its arm, every floor
row defers under every policy value, and every uncovered row defers. Rows
are reduced to command shape: no hostnames, user paths, tokens or repository
names.

**Alternatives considered:**
- Hand-written fixtures only. Rejected because: the bundle's first delivery
  passed its hand-written corpus and still approved almost nothing workers
  actually issued.

**Chosen because:** it measures the delta against the traffic it exists to
serve, and floor rows make every policy value prove it cannot approve the
reserved acts. Cites the live-run prompt replay (Sources).

### D-21: A minimal hashed audit log of allow decisions (N)

**Decision:** Each `allow` the hook emits appends one line, with a single
append write, to a per-session, append-only log in the audit-log home the
session record names (under the fleet state home): time, session, the arm or
category that approved it, and a hash of the command. The command text is
never written. A log write that fails leaves the decision unchanged. The hook
never truncates: the launcher or the worker's final stop prunes logs past the
retention bound the options reference states, so parallel hook calls only
ever append. When the record names no usable log home, the write arms are
off for the session, so a write approval never goes untraced. This lifts the
bundle's deferred runtime audit log.

**Alternatives considered:**
- Log the full command text. Rejected because: commands carry what workers
  type, tokens included, and the log would need the attention store's
  redaction rules; a hash lets a reviewer confirm a suspected command against
  the transcript without the log becoming a second secret store.
- Keep the log deferred. Rejected because: the deferral's own gate fired (a
  real false-allow, obs:9255e1d1), and this delta starts approving writes.

**Chosen because:** an approval now leaves a trace naming which arm granted
it, at the smallest data-hygiene cost. Cites obs:9255e1d1,
`doctrine/decision-domains.md` (observability).

### D-22: Execution-bearing paths are closed in both layers (N)

**Decision:** The `own-branch` arm excludes, and the floor refuses, writes to
in-worktree paths something runs or trusts without a further prompt: the
worktree's `.git` entry, the configured git hooks directory, `.claude/`, and
command-executing tool config (mise and lefthook files). The worker profile
adds `Write`/`Edit` deny rules for the same paths. Editing and then running
repo `scripts/` and `tests/` stays approvable.

**Alternatives considered:**
- Guard-only exclusion. Rejected because: the profile's static `Write` and
  `Edit` allows never pass through the guard, so a worker could write the
  same hook with the `Write` tool and `git commit` (statically allowed) would
  run it; the exclusion would look safe without being safe.
- Also refuse running edited repo scripts. Rejected because: editing and
  testing scripts is the work itself, and the trusted-checkout residual (R1)
  already accepts it; the refusal would bring back a prompt on nearly every
  task.
- Accept the whole path as known risk. Rejected because: the config paths
  hijack git or the permission layer itself and workers rarely need to touch
  them, so closing them costs little.

**Chosen because:** both layers refuse the same paths, so neither tool route
reaches them, and the residual left open is the one already accepted.
Operator decision at the 2026-10-05 kickoff.
*(Narrowed in part by D-29 (2026-11-10): the hooks-directory file-tool rule
follows the real hooks path, not every directory of that name.)*

### D-23: The guard's trust inputs come from a launcher-written session record (N)

**Decision:** The launcher resolves the policy, the unit branch, the worktree
root, the PR base, the scratch root, the audit-log home, and the
`worker_base_merge` value once at launch and writes them to a session record
outside the worktree and scratch root. The guard reads them only from that
record. The profile adds `Write`/`Edit` deny rules for the record's location
and the overlay config files the policy resolves through.

**Alternatives considered:**
- Live reads from config and git on every call. Rejected because: the
  `Write` tool could add arms to an overlay, and the statically allowed
  `git switch` would make "on its own unit branch" pass on any branch.
- A launcher record without the deny rules. Rejected because: a worker could
  rewrite the record or the overlay; even if only a later relaunch read an
  overlay edit, the record itself is read live.

**Chosen because:** inputs fixed at launch and unreachable by the worker's
own tools are the only ones an allow-only guard can trust; the cost (a policy
change needs a relaunch) is already true of the profile (D-16). Operator
decision at the 2026-10-05 kickoff.

### D-24: A plain assignment carries its value across `;`, newline, and `||` (N)

**Decision:** A REQ-E1.2 plain assignment that runs unconditionally carries
its value to a successor joined by `;`, a newline (which ends a command as
`;` does), or `||`, not only `&&`. Every other
state-setting segment, `cd` included, still carries across `&&` only.

**Alternatives considered:**
- Keep assignments `&&`-only, as the signed REQ-A1.12 text said. Rejected
  because: the `;` rule exists because a failed `cd` leaves the old
  directory in force, and a plain assignment has no failure to guard
  against; the restriction would only re-prompt shapes workers write
  (`f=README.md; grep -n x $f`) and narrow the shipped placement rule
  REQ-E1.2 keeps.

**Chosen because:** an assignment whose name passes the name screen
(no name either shell keeps readonly, evaluates as arithmetic, or sets
itself; no shell-consumed or exported name) and whose value holds no
substitution cannot fail, so the shell sets the value whichever operator
follows; a substitution-valued assignment carries only opaque state, so its
exit status does not matter. The guard models what will run. Operator
decision of 2026-10-09 during Task 6's review for `;` and `||`; the newline
was named at the 2026-10-10 delta kickoff, the guard and its suite already
carrying it. The name screen's zsh coverage is completed by Task 6.1. Cites
the Task 6 review forks (Sources) and brief Amendment 3 (2026-10-10).

*(Amended at the 2026-10-10 extension kickoff: the newline, the
substitution-valued case, and both shells' readonly names.)*

### D-25: A whitespace-bearing value resolves only inside double quotes (N)

**Decision:** The guard substitutes a value holding a space only in a word
whose every expansion is double-quoted, as one word. An unquoted use of such
a value stays unresolved, so REQ-E1.1 defers it wherever its value matters.
A tab or newline leaves the value outside the plain-literal set (opaque). An
empty value still removes an unquoted word made only of empty expansions.
A value zsh would expand in an assignment (a leading `=`, or `=` after a
`:`) is opaque, since only bash keeps it literal.

**Alternatives considered:**
- Reproduce bash's word splitting, as the signed REQ-E1.2 text said.
  Rejected because: zsh, the Bash tool's shell on macOS, does not split an
  unquoted expansion by default, so the split model would judge operands
  that never reach the command there.
- Model splitting per host shell. Rejected because: the guard decides from
  the command text and cannot tell which shell will run it, and two models
  double the surface the adversarial suite must cover.

**Chosen because:** inside double quotes both shells agree, so the only
resolved form is the one that is the same everywhere, and the cost is a
prompt on an unquoted whitespace value. Operator decision of 2026-10-09
during Task 6's review; the merged guard implements it, and Task 6.1 adds
the `=` case. Cites the Task 6 review forks and obs:8d46a461 (Sources).

*(Amended at the 2026-10-10 extension kickoff: the quoting, tab/newline,
and empty-word readings pinned; the zsh `=` case added.)*

### D-26: `ps` forms that can print environments defer (N)

**Decision:** Every `ps` invocation that can print process environments
defers: an `e` option letter in a dash cluster (`ps -ef`, `ps -Ae`), the
dashless BSD `e` modifier (`ps e`, `ps auxe`), and a format naming an
environment field (`-o env`, `-o environ`). `ps -A` remains the approved way
to select every process.

**Alternatives considered:**
- Keep `ps -ef` approved, as the REQ-E1.5 test-spec entry pinned. Rejected
  because: on FreeBSD `-e` prints each process's environment, as it does on
  macOS when `ps` runs in its legacy mode, and those environments can carry
  credentials of other same-user processes, the exposure D-27 refuses.
- Approve `-e` where it only selects processes (Linux, and macOS in its
  default mode). Rejected because: the guard cannot know the host's `ps`
  dialect or mode from the command text.

**Chosen because:** `-A` gives the same process selection without the
environment exposure, so refusing `-e` costs a prompt on one spelling; the
BSD `e` modifier prints environments on Linux too. macOS's own environment
flag, `-E`, is outside the guard's accepted flags already. Operator decision
of 2026-10-09 ("Refuse -e") during Task 6's review; the merged guard
implements it, the BSD and format forms included. Cites the Task 6 review
forks and research: the `ps(1)` manual pages (Sources).

*(Amended at the 2026-10-10 extension kickoff: the BSD `e` modifier and
environment format fields stated; the source claim narrowed to the cited
pages.)*

### D-27: Other processes' environments are outside the profile (N)

**Decision:** No route the profile approves reads another process's
environment. The guard defers an operand or redirect source naming an
`environ` file under `/proc` other than the reading process's own
(`/proc/self`, `/proc/thread-self`), and a glob that could match one; the
profile denies the `Read` tool on `/proc/*/environ`; and the static allow
set names no verb that prints an arbitrary path's content, so `cat`,
`grep`, `head`, `tail`, `cut`, `diff`, and `jq` leave it and reach workers
only through the guard. The worker's own environment stays readable.

**Alternatives considered:**
- Guard-only deferral. Rejected because: the profile's static `Read` allow
  and the planned static read verbs never pass through the guard, so the
  refusal would look safe without being safe (the D-22 reasoning).
- Narrow D-26's rationale and record the exposure as a risk. Rejected
  because: D-26 already refuses the same exposure through `ps`, and leaving
  `/proc` open makes that refusal decorative.
- Drop the whole static read set. Rejected because: `wc`, `stat`, and `ls`
  print no file content, and keeping them preserves part of the no-hook
  fallback.

**Chosen because:** other same-user processes' environments can carry
credentials, and every route to them now closes in the layer that would
otherwise approve it. The cost is that the seven content-printing verbs
prompt when the hook cannot run. Operator decisions at the 2026-10-10 delta
kickoff. Cites research: the `proc(5)` manual page (Sources); brief
Amendment 3 (2026-10-10).

**Superseded-by: D-28** (2026-11-02), in part — the rejected alternative's
premise that `wc` prints no file content is false; `stat` and `ls` keep it.

### D-28: `wc` leaves the static allow set (N, supersedes D-15 and D-27 in part)

**Decision:** The profile's static read-only allow set drops `wc`, keeping
`ls`, `stat`, and the read-only `git` subcommands. `wc` reaches workers
only through the guard, whose operand screens already refuse a word naming
another process's environment.

**Alternatives considered:**
- Keep a static `wc` rule that excludes `--files0-from`. Rejected because:
  a static rule matches a command prefix and cannot refuse an option placed
  anywhere in the words, the reason D-15 keeps every verb with a dangerous
  form out of the set.

**Chosen because:** `wc --files0-from=<file>` reads `<file>` as
NUL-separated path names and prints each one in its output or its error,
so a static `wc` rule prints any file's content, including another
process's environment, without passing the guard (D-27). The cost is that
`wc` prompts when the hook cannot run. Found by Task 12's convergence
review; operator ruling at the 2026-11-02 delta kickoff.

### D-29: The hooks-directory file-tool deny follows the real hooks path (N, narrows D-22 in part)

**Decision:** The profile's `Edit` deny rows `//**/githooks/**` and
`//**/.githooks/**` match a directory of that name at any depth, so a
consuming repository's own test fixtures (`test/githooks/…`) cannot be
edited. The file-tool protection narrows to the directories git runs hooks
from in the worker's worktree: the resolved `core.hooksPath` (or the
default) and the worktree root's tracked `githooks/` and `.githooks/`. How
it is anchored is settled in order: (1) a profile path rule anchored to the
working directory, if a build-time probe against the permission matcher shows
a spelling that matches the root's directory and not a deeper one of the same
name (the model's M10 reads a single-segment `<name>/**` deny as any-depth,
so this may not exist); (2) otherwise a worker-tier file-tool hook (the
`handle_file` shape the policy guard already has for mission control)
resolving the same directories as the guard's `ob_excl_load`. The any-depth
rows leave the profile only once that cover is in place with its tests, and
the real hooks directory is never less protected than before: a test shows
`Write` and `Edit` on each protected directory still denied, and on
`test/githooks/x` and `src/githooks/x` allowed.

**Alternatives considered:**
- Keep the any-depth rows and let each consumer rename its fixture
  directory. Rejected because: a rule meant to protect one directory blocks
  ordinary work in every repository with a `githooks` fixture, and the cost
  falls on adopters who cannot see why.
- Drop the rows and rely on the guard's Bash floor alone. Rejected because:
  the `Write` and `Edit` tools never reach the Bash guard (the reason D-22
  closed both layers), so a worker could write a hook directly.
- Allow `test/githooks/**` explicitly. Rejected because: an allow never
  overrides a deny, and an enumerated exception per consumer does not scale.

**Chosen because:** both layers keep refusing exactly what a tool runs
without a further prompt, and nothing else. The residual if only the hook
route exists is that a crashed file-tool hook fails open where a static rule
could not, which is why the old rows stay until the hook's fail-closed
behaviour on error is tested (REQ-B1.3). A repository's resolved
`core.hooksPath` is a per-repository value no static profile rule can name,
so the file-tool hook covers it in every case; an anchored profile rule, if
the probe finds one, covers only the two root names beside it. Cites the
githooks deny block
report (Sources) and drafting-session decision (2026-11-10).

### D-30: `nice -n <n>` is a transparent prefix (N, narrows REQ-A1.13's `nice` deferral)

**Decision:** `nice -n <n>`, with `n` a plain decimal literal from 0 to 19, is
analysed as a transparent prefix like `time` and `timeout`: the wrapped
command is verified as if it stood alone. Every other `nice` spelling
(`nice -<n>`, `--adjustment`, a negative or non-literal value, bare `nice`)
defers.

**Alternatives considered:**
- Leave `nice` deferred. Rejected because: heavy test runs are
  politely niced by convention and the prompt buys no safety, since the wrapped
  command is the thing the guard checks.
- Admit any `nice` spelling. Rejected because: a negative adjustment is a
  privileged operation and the guard cannot see what a non-literal value
  holds.

**Chosen because:** `nice` executes nothing of its own: it forwards to the
same command the guard already analyses, which is why `timeout` joined. The
exact form is narrower than `timeout`'s because `nice` has more spellings.
Cites the W63 observation (Sources).

### D-31: `gitleaks detect` and `gh release view` join the read-only set (N)

**Decision:** `gitleaks detect` with only `--no-git`, `--no-banner`,
`--verbose`, `--redact`, and `--source <path in the worktree or scratch
root>`, and `gh release view` / `gh release list` without `--web` or a
repository override, are approvable reads.

**Alternatives considered:**
- Allow any `gitleaks detect` option. Rejected because: `--report-path`
  writes a file at an arbitrary path and `--config` points it at a file the
  worker chose; the scanner earns approval by being read-only.
- Add a static profile rule. Rejected because: a static prefix rule cannot
  refuse an option placed anywhere in the words (the D-28 reason).

**Chosen because:** every gated PR-body edit prompts on the scanner today, and
`gh release view` is a read of the same kind as the `gh pr view` already
admitted. `--web` opens a browser, which is an outward act, so it defers.
Cites the W63 observation (Sources).

### D-32: `export` admits an enumerated allowlist of names (N)

**Decision:** `export NAME=<plain literal>` is approvable only for a short
enumerated allowlist of names that steer no tool or loader (seed: `LC_ALL`,
`LANG`, `TZ`, `NO_COLOR`, `FORCE_COLOR`, `CI`, `TERM`, `COLUMNS`, `LINES`)
that also passes REQ-E1.2's name screen. Everything else defers.

**Alternatives considered:**
- Admit any name that passes the screen. Rejected because: the screen
  protects the guard's own modelling, not the children: an exported
  `GIT_SSH_COMMAND`, `GIT_EXTERNAL_DIFF`, `LD_PRELOAD`, `NODE_OPTIONS`, or
  `PYTHONSTARTUP` makes a later approved command run attacker-chosen code.
- Keep every `export` prompting. Rejected because: harmless locale and
  colour settings are the common case and each prompts a worker for nothing.
- A denylist of dangerous names. Rejected because: a denylist misses the next
  tool's variable (the A1.5 rule: an allowlist, never a category match).

**Chosen because:** an exported value reaches every later command's
environment, so the safe set is the one the spec can name. Growth is a spec
amendment on evidence. Cites the W63 observation (Sources).

### D-33: `mktemp` inside an assignment's substitution, in the scratch arm (N)

**Decision:** `X=$(mktemp -d)` (and `mktemp` with a literal template under the
scratch root) is admitted as the one writing inner command of REQ-E1.3's
substitution rule, only under the scratch arm; `X` stays opaque.

**Alternatives considered:**
- Leave it prompting. Rejected because: it is the first line of most
  scratch-using scripts.
- Admit it under every policy. Rejected because: `mktemp` is a writer, and
  only the scratch arm approves writes at a path the guard has bounded.
- Admit `-p`/`--tmpdir`. Rejected because: the directory operand would be a
  write target outside the bounded root.

**Chosen because:** the created path is fresh and inside a root the worker
already may write, and because `X` stays opaque, a later use that needs its
value (an `rm`, a redirect) still defers; the gain is the assignment line
only, so the benefit is deliberately modest. Cites the W63 observation
(Sources).

### D-34: fish `and`, `or`, and `not` are modelled as `&&`, `||`, and negation (N)

**Decision:** Inside `fish -c`, a segment starting with `and` or `or` is
analysed as `&&` or `||`, and a leading `not` as a transparent negation.

**Alternatives considered:**
- Keep deferring. Rejected because: the operator's own shell is fish, so
  workers write `and` and `or` constantly inside `fish -c`.
- Model every fish keyword. Rejected because: `begin`/`end`, `switch`, and
  fish command substitution carry semantics the analyser does not model
  (REQ-A1.9).

**Chosen because:** the three words are exact fish spellings of constructs
the analyser already models, so no new semantics enter the guard. Cites the
W63 observation (Sources).

### D-35: A leased worker may edit the hooks files; the hook alone guards them  (N, narrows D-22 and D-29 in part)

**Decision:** The hooks-directory and `lefthook.yml` protection moves
entirely to the worker-tier file-tool hook of D-29, which reads a hooks-edit
lease (mission-control D-57: one named worker, short, operator authorized,
closed on report or expiry) and lifts only those paths, only inside that
worker's worktree. The static profile's file-tool rows for those paths are
removed once the hook covers them and its tests pass, because a profile deny
cannot be lifted for one worker. Every other protected path, and every Bash
`deny` row, stays as it is. With no lease the outcome is today's: refused.
The residual, accepted: a worker that edits a hook and then commits runs the
edited hook in its own worktree; the lease's value is one named unit, a
short time and a diff the operator sees, and the pull request carries the
lease as a posture change (mission-control REQ-G1.8).

**Alternatives considered:**
- A per-unit profile variant without the rows, fixed at launch. Rejected
  because: a worker reads its profile at start, so authorization could not
  arrive mid-run, and the variant is a second profile to keep in step.
- Keep the static rows and add an allow. Rejected because: a deny wins over
  any allow, so no allow can lift it.
- Let any worker edit hooks and rely on review. Rejected because: hooks and
  `lefthook.yml` run commands without a further prompt.

**Chosen because:** the operator wanted one named unit authorized without
weakening the floor otherwise; one lease shape shared with rule enforcement
keeps one reader and one place to be wrong.

### D-36: Declared check commands match by shape, in a knob  (N; C, custom-steps D-11)

**Decision:** A knob `worker_check_commands` holds declared word sequences
with a small closed set of placeholders; the guard approves a segment whose
literal words match in order and whose other words fit their placeholder,
after the `deny` block is read. It is read only from layers the operator or
adopter controls. A runner prefix is part of the declared sequence and never
a general admission.

**Alternatives considered:**
- Extend declared command steps (custom-steps REQ-G1.3) to take per-run
  arguments. Rejected because: a step is approved for the exact args it
  declares so the orchestrator's own runs stay predictable; loosening it
  widens an approval with a different trust story.
- New mise tasks per repository. Rejected because: workers may not edit the
  mise configuration, so each needs a manual operator edit.
- Approve `mise exec` in general. Rejected because: it runs an arbitrary
  command (REQ-A1.16).

**Chosen because:** a shape pins what may vary (a path, a word, an integer)
and everything else stays literal, so a repository's runner needs no manual
step and the approval stays as narrow as the declaration.

*(Extended by D-41 (2026-12-26): the launcher adds one declaration of its own
from the knob `full_suite_command`.)*

### D-37: A worker's own push, PR body edit, and step-context export are pre-approved under every policy  (N, narrows D-13 in part)

**Decision:** Two floor acts leave the floor for the session's own unit
alone: a push of the recorded unit branch to `origin` with no flag, and a
`--body-file` edit of the open, same-repository pull request whose head is
that branch, confirmed by one time-boxed GitHub read. They and an export of
the step-context names are approved under every policy value, outside every
arm, only at the command's top level, after the `deny` block and the rest of
the floor are read, and each approval is audited as `own-unit`. The match is
by branch, so a relaunched worker on the same branch qualifies.

**Alternatives considered:**
- A new `own-unit` member of `worker_self_approval`, off by default.
  Rejected because: planwright's own workers run the `scratch` value and would
  keep prompting until a config change, and the profile's static rules
  already let every worker run a standalone `git push origin …` and
  `gh pr create`, which are wider than these shapes.
- Put them in the `own-branch` arm. Rejected for the same reason.
- Approve a body edit by its file's location alone. Rejected because: a
  worker could then rewrite any pull request in the repository.
- Admit `-u` beside the plain push. Rejected because: the standalone
  `git push -u origin` spelling already runs under the static rule
  (REQ-G1.6), and a narrower guard shape keeps the second refusal D-13 wants
  for every other spelling.

**Chosen because:** workers waited hours on these prompts with no session to
answer them; the shapes are narrower than what the static profile already
admits, the protected-branch and rewrite floors stay with the `deny` block
and `policy-guard.sh`, and the GitHub read is the only trustworthy source
for whether a pull request number is the unit's own, since it is known only
after launch. Cites the operator's kickoff answers (2026-11-19).

**Trust inputs.** The GitHub read is the one live input beside the session
record (D-23); it can only narrow an approval, and it fails closed. Accepted
residual: the body file is checked when the hook runs and read later by
`gh`, so a worker could swap it in between, even for a symlink to another
readable file, and publish that file's content in its pull request body.
That opens no new route: the `Read` and `Write` tools already let a worker
copy any file it can read into its scratch root, which the check accepts.
*(Extended by D-38 (2026-11-20): a commit or gate task may share the act's
command.)*

### D-38: An own-unit act may follow a commit or a gate task the guard approves alone  (N, extends D-37)

**Decision:** The own-unit acts keep their shapes, but may now close an `&&`
chain of chain partners: a `git add` or `git commit` the policy in force
approves on its own, and the trusted repository tasks the guard approves
under every policy. Partners come before the first act and are joined only
by `&&`. File writes, spec-root writes and every other `git` act still keep
the act's command prompting. Each partner is audited under its own arm.

**Alternatives considered:**
- Admit `git add` and `git commit` beside an act under every policy.
  Rejected because: a command would become guard-approved only because it
  sits in a chain; under the shipped default those acts prompt alone.
- Gate tasks only, no `git add` or `git commit`. Rejected because:
  commit-then-push is the commonest waiting shape and the operator asked for
  it.
- Admit `;` between a partner and the act. Rejected because: the push would
  run after a failed gate or commit.

**Chosen because:** workers combine commit-then-push and gate-then-push in
one call, and each one waited on a prompt although every segment is
approvable alone. Approving the chain adds no approvable shape, and `&&`
keeps the push behind a passing gate. Cites the operator's kickoff answer
(2026-11-20), and the mission-control report of the waiting shapes after
Task 21's implementation.

### D-39: A step record's times are never self-approved, and step scripts pass only on the worker's own cache  (N)

**Decision:** The guard defers every `step-record.sh write` that sets a
step's times by hand, which is every write but a `--completion` write,
since a step, re-fire, or full-suite write gives `--start`. Every other
step-script call passes only when it targets the recorded worktree's step
cache, and only in the verbs REQ-F1.12 lists; anything else defers. Records
`step-run.sh` writes for a command step are timed by the script and are
never a command the guard sees.

**Alternatives considered:**
- Defer only records that claim the step ran (outcome `passed` or
  `applied`). Rejected because: a `skipped` record standing on an earlier
  passing record still counts toward the cadence, and an approver would
  still see each claimed run.
- Admit a write whose times cite an event in the session's own log, as a
  supersede's `--source` does. Rejected because: the proof shows only that
  some event happened at that moment, not that the step ran then, so a
  worker could cite a real event for a step that never ran; and it changes
  the recorder as well as the guard.
- Keep approving step scripts on any worktree. Rejected because: a
  completion or supersede written into another unit's cache is the same
  fault in someone else's unit, and the session record already names the
  worktree.

**Chosen because:** a worker hand-set a record's times so a step that did
not run read as run, and the guard approved the write as an installed
plugin script without reading its arguments. Deferring the hand-timed write
puts every hand-set time in front of an approver before it counts. The
operator accepted the cost: one prompt per skill, prompt, or full-suite
record a worker writes. The truth check and the cadence audit still run on
the records an approver lets through. Accepted residuals, each kept passing
by the operator's answers:
- A supersede still moves one stamp of an existing record under a cited
  session event, which the script checks exists but which cannot prove the
  step ran at that moment. It cannot create a record, the original stays on
  disk, and the corrected record must still pass the truth check.
- `step-run.sh end --exit <code>` takes the exit code from the worker, as
  before; its times are the script's own, and `begin` must have run first.
- `step-record.sh status` posts a commit status to GitHub without a prompt.
  It is computed from the records alone, so every hand-set time it reads
  went through an approver first.

Cites the operator's kickoff answers (2026-11-22) and the hand-timed step
record report.

### D-40: The core's engine replaces the guard as the policy's evaluator, outcomes kept  (N, amends D-12)

**Decision:** core-rewrite's decision engine (its REQ-D, D-7) replaces this
bundle's guard mechanism, and this bundle's outcomes stand: no model in the
routine approval path, the one `worker_self_approval` policy with its
read-only default, and the deny floor outside every policy value. REQ-F1.13
supersedes REQ-F1.2, so the engine, not the guard, is the only
self-approval mechanism once it goes live in a session type (core-rewrite's
D-25); until then the guard stays the only evaluator exactly as this bundle
defines it, with the engine logging beside it in shadow, and after go-live
the guard logs only until core-rewrite's human-directed removal. No tower,
supervisor, or relay answers a prompt on the strength of the policy, before
or after. No task block changes: the guard's tasks stand as the baseline the
engine must match, and the removal is core-rewrite's.

**Alternatives considered:**
- Supersede the whole guard mechanism in this bundle now. Rejected because:
  the guard is live and stays so until core-rewrite's removal; a
  bundle-wide supersession would mark live requirements dead.
- Leave REQ-F1.2 as written. Rejected because: it forbids the engine
  core-rewrite's D-7 needs to answer prompts.

**Chosen because:** it records the replacement where a reader of this
bundle looks, changes no behaviour today, and keeps the outcomes the
operator relied on. Cites core-rewrite D-7, D-16 and REQ-I1.3.

### D-41: The launcher writes the suite declaration from a named command  (N, extends D-36)

**Decision:** An option `full_suite_command`, empty by default, names a
repository's one full suite command. The launcher turns it into one REQ-A1.18
declaration that holds the installed paths of the detached starter and the
suite runner, and `/execute-task` starts exactly those words. The guard gains
no rule. The option is set per repository, never in the adopter layer, and
first for planwright's own.

**Alternatives considered:**
- The operator writes the whole line in `worker_check_commands`. Rejected
  because: the line holds the installed version's path, so it needs a new
  edit on every machine after every release.
- On by default, with the command `/execute-task` derives. Rejected because:
  where the suite command goes to the prompt today it would be a new
  permission that nobody gave.
- Declare the line with a placeholder where the command stands. Rejected
  because: D-36 keeps an approval as narrow as its declaration, and one named
  command needs no placeholder.
- Refuse a value the `deny` block would refuse as a command of its own.
  Rejected because: a script or task the value names can perform the same act,
  so the check would promise more than it holds. The documentation says what
  the block is matched against instead.

**Chosen because:** the operator names the command once, the launcher keeps
the paths current, and the approval stays one fixed line. In a repository
whose workers already run the suite command without a prompt, the option lets
the detached start of that command, with its pool slot and record, run without
one too. In any other it is a new permission, which the option's documentation
states where it is set.

## Cross-cutting concerns

- **Security boundary.** This is a permissions mechanism (security-posture:
  subprocess/shell construction, authorization, untrusted-input triggers). The
  hook parses Claude Code's hook payload and decides a trust upgrade, so its
  correctness bar is "zero false-allows", enforced by the adversarial suite
  (REQ-B1.6) and validated by the deny-outcome assertion (REQ-A1.11).
- **Write approvals are new territory (2026-10-05).** Until this extension the
  hook approved read-only and trusted-repo shapes only. The `own-branch` and
  `scratch` arms approve writes, so the write-time security triggers (path
  handling, authorization, untrusted input) all fire for the delta's tasks:
  every write target is canonicalized and containment-checked before any
  arm approves it, and the floor is evaluated first. The guard's trust
  inputs (D-23) and the execution-bearing paths (D-22) are closed against
  the worker's own `Write`/`Edit` tools, not only against its Bash commands.
- **Never-worse-than-status-quo.** Every degradation path (jq absent, malformed
  input, unknown shape, internal error) defers, which reproduces today's
  behavior (a normal permission prompt) — never a new approval the operator did
  not already get.
- **Research/verification note (for the risk register at kickoff):** whether
  Claude Code allow-globs can portably match a per-install plugin script path
  is version-sensitive and is why D-7 keeps the literal-path allow entry
  adopter-documented rather than shipped; and whether `${CLAUDE_PLUGIN_ROOT}`
  expands in a `--settings`-referenced worker fragment should be confirmed
  end-to-end during execution (the plugin's own `hooks.json` relies on the same
  expansion, which is the working precedent).
