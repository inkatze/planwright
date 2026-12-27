# Worker Permission Ergonomics — Tasks

**Status:** Ready
**Last reviewed:** 2026-12-26
**Format-version:** 2
**Execution:** derived — see the status render

Tasks 1 to 3 delivered the hook, its wiring, and literal-path invocation.
Tasks 4 onward are the 2026-10-05 extension. Task 4 closes a live false-allow
and sits on the critical path; the real-prompt corpus (Task 5) lands before
the guard tasks it verifies, so each of them turns its own corpus rows from
pending to enforced. The tasks that edit the worker guard (6, 7, 9, 10, 11)
form one deliberate chain so no two of them change that script at once; do
not parallelize them. The dependency graph is the `Dependencies:` fields
below; `scripts/spec-graph.sh` renders it on demand.

Task 17 was delivered by PR #937, squash-merged without a
`Planwright-Task:` trailer; the commit adding this paragraph carries the
trailer so the status render counts the task complete.

## Tasks

### Task 1 — Implement and test the auto-approve hook

- **Deliverables:** `scripts/worker-command-guard.sh` — a portable POSIX/bash
  `PreToolUse` hook that reads the hook payload from stdin, extracts
  `tool_name` and `tool_input.command` via `jq` (deferring all when `jq` is
  absent), and returns `permissionDecision: allow` only for known-safe Bash
  command shapes, deferring everything else. Ports the validated prototype's
  analysis (quote-aware segment splitter, every-segment-safe rule, verb
  classifier, `fish -c` recursion with bounded depth, redirect handling) into
  pure shell, and implements the kickoff-hardened analysis: per-invocation
  safe-flag/arg guards with unknown-flag-defers (REQ-A1.8), grammar-conservative
  deferral of env-assignment prefixes / path-prefixed verbs / fish bare-paren /
  subshell-grouping / multi-char redirect tokenization (REQ-A1.9), script/test/
  bats path canonicalization + containment (REQ-A1.10), and the fail-closed
  emission contract (REQ-B1.7). Plus `tests/test-worker-command-guard.sh`, the
  adversarial suite.
- **Done when:** the hook returns allow/defer per the REQ-A1.5 known-safe set
  and REQ-A1.6 defer set, honoring the REQ-A1.8 safe-invocation rule,
  REQ-A1.9 grammar-conservative deferral, REQ-A1.10 path containment, and the
  REQ-B1.7 fail-closed emission contract (defer path emits empty stdout + exit 0,
  never exit 2, never a partial allow, never hangs); `jq`-absent, non-Bash,
  malformed-stdin, empty/non-string-command, and deep-`fish -c`-nesting inputs
  all defer; the adversarial suite (≥30 cases including the kickoff-surfaced
  vectors and the deny-collision case, test-first) is green with ZERO
  false-allows and asserts a deny-listed command is never auto-approved;
  `shellcheck` and `shfmt -d` are clean; the suite runs under `mise run test`.
- **Dependencies:** none
- **Citations:** D-2, D-3, D-4 · REQ-A1.1, REQ-A1.2, REQ-A1.4, REQ-A1.5,
  REQ-A1.6, REQ-A1.7, REQ-A1.8, REQ-A1.9, REQ-A1.10, REQ-B1.1, REQ-B1.2,
  REQ-B1.3, REQ-B1.4, REQ-B1.5, REQ-B1.6, REQ-B1.7
- **Estimated effort:** 3–4 days (grew from 2 at kickoff: the hardened analysis
  in REQ-A1.8/A1.9/A1.10/B1.7)

### Task 2 — Wire the hook into the worker-settings profile

- **Deliverables:** `config/worker-settings.json` updated with a `PreToolUse`
  (Bash) hook entry referencing `scripts/worker-command-guard.sh` via
  `${CLAUDE_PLUGIN_ROOT}`, keeping `defaultMode: default` and the `deny` block
  byte-for-byte unchanged; the `_about` field updated to document the hook (its
  no-LLM, allow-only, deny-precedence properties), the human-sign-off posture,
  and the optional adopter-specific literal-path allow entry. The `_about` text
  SHALL also warn adopters not to merge the auto-approve hook stanza into a
  general (tower/human) `settings.json`, since worker-scoping is enforced only by
  where the hook is wired (REQ-C1.2; brief §7 R7). Task 2 is the sole editor of
  `config/worker-settings.json` `_about` (Task 3 does not touch it).
- **Done when:** the fragment carries the hook and validates as Claude Code
  settings JSON (`lint:json` / schema check clean); the `deny` block is
  unchanged from the pre-edit version; `_about` documents the hook and posture;
  a hook-JSON-shape assertion in the test suite confirms the hook is present in
  `worker-settings.json` and absent from the plugin-global `hooks/hooks.json`.
- **Dependencies:** 1
- **Citations:** D-5, D-6 · REQ-C1.1, REQ-C1.2, REQ-C1.3, REQ-A1.3
- **Estimated effort:** half day

### Task 3 — Resolve plugin scripts by literal path in the dispatching skills

- **Deliverables:** `/execute-task`, `/orchestrate`, and `/spec-kickoff` updated
  to resolve the plugin/planwright root once per invocation and invoke plugin
  scripts by resolved literal absolute path rather than through an unexpanded
  shell variable; the optional install-location-specific literal-path allow
  entry documented for adopters in the options/overlay docs. (The
  `worker-settings.json` `_about` mention of the allow entry is owned by Task 2,
  which owns the `_about` rewrite; Task 3 does not edit `worker-settings.json`.)
- **Done when:** the three skills' plugin-script invocations use a resolved
  literal path (no `"$VAR/scripts/x.sh"` invocation shape remains in the
  changed call sites); the change is documented; existing skill behavior is
  otherwise unchanged and the repo's `mise run check` passes.
- **Dependencies:** none
- **Citations:** D-7 · REQ-D1.1
- **Estimated effort:** 1 day

### Task 4 — Close the unexpanded-operand and `-v` false-allows in both guards

- **Deliverables:** `scripts/worker-command-guard.sh` and
  `scripts/tower-command-guard.sh` defer any word carrying an unresolved or
  opaque `$` expansion wherever the verb's approval depends on that word
  (screened operands, verb positions, containment-checked paths), model a
  `for` variable by re-verifying the loop body once per plain-literal head
  word up to a stated bound (the whole loop defers past it), and defer
  `test -v`, `[ -v`, and `printf -v` in every form; adversarial fixtures in
  both guards' suites for the recorded bypasses (`for d in "<flags>"; do
  find . $d; done`, the `$_` form, a non-literal loop head reaching
  `cat`/`sed`/`awk` operands such as `for d in $X; do cat $d; done`, a glob in
  a verb path such as `bash scripts/s*.sh`, a symlinked cache root,
  `test -v 'a[$(…)]'`, `[ -v 'a[$(…)]' ]`, `printf -v 'a[$(…)]' x`, and
  `printf -v PATH …`), plus regression-only fixtures for the shapes the
  guards already defer (a loop variable reaching `bash` or a containment
  check).
- **Done when:** every listed bypass defers in both guards, each bypass
  fixture first shown allowing against the pre-change guard (the
  regression-only fixtures are exempt, since they already defer); a
  plain-literal loop head behaves as its substituted literal form
  (`for f in a b; do grep -n x $f; done` still approves); both suites and
  `shellcheck`/`shfmt -d` are clean under `mise run test`.
- **Dependencies:** none
- **Citations:** D-11 · REQ-E1.1, REQ-A1.13, REQ-A1.14
- **Estimated effort:** 1–2 days

### Task 5 — Real-prompt regression corpus and harness

- **Deliverables:** a sanitized corpus file drawn from real worker prompts
  (command shapes only: no hostnames, user paths, tokens, or repository
  names), each row tagged with its class and its expected verdict under each
  policy value (the empty list, `own-branch`, `scratch`, and
  `own-branch scratch`); the existing `tests/fixtures/worker-guard-corpus.tsv`
  rows migrated into it (or retired with the reason recorded) so one corpus
  remains and runs in CI; a harness in the guard's test suite that runs every
  row through the hook with the policy and a session record injected,
  treating rows of a class whose task has not landed as pending and
  enforcing a class once it is marked shipped, so a shipped row that misses
  its expected verdict fails; floor rows and uncovered rows enforced from the
  start.
- **Done when:** the corpus holds at least one row for every shape REQ-E
  and REQ-F name, every floor act REQ-F1.5 names, and every uncovered class
  REQ-A1.13 names; floor rows (merge, ready flip, force-push, amend, rebase,
  any push, writes outside worktree and scratch, writes to REQ-F1.6 paths,
  `gh` writes) defer under every policy value, uncovered rows (interpreters,
  self-written script execution) defer, a secret-scan and the
  purged-identifier guard pass over the corpus file, and the harness runs
  under `mise run test`.
- **Dependencies:** 4
- **Citations:** D-20 · REQ-H1.3, REQ-A1.11
- **Estimated effort:** 1–2 days

### Task 6 — Run-order analysis: cd, plain assignments, transparent prefixes, timing verbs

- **Deliverables:** the worker guard walks segments in run order carrying the
  working directory across `&&` only and plain-literal variable values across
  `&&`, `;`, a newline, and `||` (D-24), from segments that run
  unconditionally in the current shell; approves a
  `cd <literal>` (never through `CDPATH`) that canonicalizes to an existing
  directory inside the session's own worktree and analyses later segments
  against it; resolves `NAME=<plain literal>` for any literal, under the
  existing `assign_name_ok` screen and placement rule, a value holding a
  space resolving only inside double quotes (D-25); makes a variable opaque
  after any other
  variable-writing form; treats `time` (bare or `-p`) and flagless
  `timeout <duration>` as transparent prefixes; adds the wait and inspection
  verbs of REQ-E1.5 under the safe-invocation rule; fixtures for each,
  including `cd` out of the worktree, `cd` with a non-literal operand,
  `cd missing; rm -r ../x`, `cd sub | …`, `x=a | grep $x`, `IFS=-; …`,
  `read f` and `printf -v f` before a use of `$f`, an assignment whose value
  carries a glob or quote, `timeout -k 5 30 …`, and
  `git ls-remote --upload-pack=… origin`, all deferring.
- **Done when:** the corpus rows of these classes are enforced and pass;
  REQ-A1.12's run-order and `&&` clauses and REQ-A1.13's prefix clause are
  exercised by fixtures; the fleet guide and the worker launch text state
  that a worker issues `git` without a `cd`; the suite and lints pass.
- **Dependencies:** 5
- **Citations:** D-19, D-24, D-25, D-26 · REQ-A1.12, REQ-A1.13, REQ-E1.2,
  REQ-E1.4, REQ-E1.5
- **Estimated effort:** 2 days

### Task 6.1 — Close the zsh model and other-process environment gaps in the worker guard

- **Deliverables:** the worker guard's name screen refuses every name zsh
  keeps readonly or sets itself that it does not yet refuse (the
  `zsh/parameter` read-only arrays such as `history`, `builtins`,
  `modules`, `reswords`, `userdirs`, and the core specials such as
  `signals`), checked against the zsh manual and source rather than a
  copied list; a plain assignment value that zsh would expand (a leading
  `=`, or `=` after a `:`) leaves the variable opaque; an operand or
  redirect source naming an `environ` file under `/proc` other than
  `/proc/self/environ` or `/proc/thread-self/environ`, or a glob that could
  match one, defers (REQ-E1.6); fixtures for each; and the discriminating
  regression fixtures the REQ-A1.12, REQ-E1.2, and REQ-E1.5 test-spec
  entries name that the suite lacks (the carry across `;`, a newline, and
  `||` shown through a resolved flag that allows only when carried; `cd`
  followed by a newline and a reader; an assignment after `||`; the
  `ps -e` cluster and later-flag forms).
- **Done when:** each new deferral fixture is first shown allowing against
  the pre-change guard and deferring against the changed one; the
  regression fixtures pass on both; the suite and lints pass.
- **Dependencies:** 6
- **Citations:** D-24, D-25, D-27 · REQ-A1.12, REQ-E1.2, REQ-E1.5, REQ-E1.6
- **Estimated effort:** 1 day

### Task 7 — Admit argument-independent command substitution

- **Deliverables:** the worker guard admits `$(…)` under REQ-E1.3: inner text a
  single simple command or pipeline passing the read-only analysis; no
  nesting, backtick, or parenthesis inside a quote; output (directly or via a
  variable assigned from it, tracked as opaque) reaching only operands of the
  enumerated argument-independent verbs (no `-v` forms, no `printf` format)
  or such an assignment; an adversarial fixture set for unquoted word
  splitting, glob expansion of the output, a tainted variable reaching a
  screened verb, nesting, quoting tricks, a substitution reaching a `-v`
  operand or a `printf` format, and a substitution in a verb position.
- **Done when:** the corpus's substitution rows that meet the rule approve
  and every other substitution row defers; each adversarial fixture that
  depends on the argument-independence check is first shown allowing against
  an over-broad variant (admitting `$(…)` wherever its inner text passes the
  read-only analysis) and deferring against the real one, while the nesting
  and backtick fixtures, which defer by separate code, are regression-only;
  the suite and lints pass.
- **Dependencies:** 6.1
- **Citations:** D-11 · REQ-A1.12, REQ-E1.3
- **Estimated effort:** 2–3 days

### Task 8 — Plugin scripts resolve the values workers fetched by substitution

- **Deliverables:** `scripts/step-record.sh` defaults `--head` to the current
  `HEAD` when it is omitted; a sweep of the plugin scripts a worker or
  orchestrator calls with an argument fed by substitution in the replay, each
  given the same self-resolving default; their tests.
- **Done when:** `step-record.sh write` without `--head` records the current
  `HEAD`, the existing explicit form is unchanged, each swept script has a
  test for its default, and `mise run check` passes.
- **Dependencies:** none
- **Citations:** D-11 · REQ-H1.1
- **Estimated effort:** half day

### Task 9 — The session record, the policy, the floor, and the own-branch arm

- **Deliverables:** the `worker_self_approval` knob in `config/defaults.yml`
  (default empty: read-only only) documented in the options reference and
  resolved through the overlay layers last-value-wins; the worker launchers
  writing the session record (policy, unit branch, worktree root, PR base,
  `worker_base_merge` value) outside the worktree; the worker guard reading
  its inputs only from that record, the declared command steps, and the
  profile's `Bash(…)` deny rules, with per-arm fallback when a field is
  missing; a floor check evaluated before any arm, refusing deny-matched
  commands in every category (declared steps included); the `own-branch` arm
  per REQ-F1.3 (flag, `mv`-source, hard-link, link-creation, and `sed` script
  rules; REQ-F1.6 exclusions), composed with `worker_base_merge` and leaving
  `policy-guard.sh` in place; fixtures for each arm member, the floor under
  every value, a missing record field, `git switch` to another branch,
  `cp -l`, `mv <outside> <inside>`, `sed -i '1e …'`, writes to each REQ-F1.6
  path, and the deny-outcome assertion.
- **Done when:** the corpus's own-branch rows approve only under a policy
  containing `own-branch`; floor rows defer under every value; a malformed,
  unknown-member, or unreadable knob behaves as the empty list; for every
  `Bash(…)` deny rule a generated matching command, plus a curated collision
  wherever the rule's verb is otherwise approvable, never receives `allow`;
  the suite and lints pass.
- **Dependencies:** 5, 7
- **Citations:** D-12, D-13, D-22, D-23 · REQ-F1.1, REQ-F1.2, REQ-F1.3,
  REQ-F1.5, REQ-F1.6, REQ-G1.8, REQ-B1.8, REQ-A1.11
- **Estimated effort:** 3–4 days

### Task 10 — The per-worker scratch root and the scratch arm

- **Deliverables:** the worker launchers create a per-worker scratch root
  owned by the worker, export it as `TMPDIR`, and add it to the session
  record; the root survives `recover` and is removed only by the final stop
  or reap; the guard's `scratch` arm approves writes whose every target
  canonicalizes inside that root (a literal `$TMPDIR` resolving to it) and
  never approves executing or sourcing from it; launcher and guard tests.
- **Done when:** a launched worker's `TMPDIR` is its own scratch root and a
  recovered worker keeps it; the corpus's scratch-write rows approve only
  under a policy containing `scratch`; writes to `/tmp` outside the root, a
  symlink escaping it, and `bash <root>/x.sh` defer; the suite and lints
  pass.
- **Dependencies:** 9
- **Citations:** D-14 · REQ-F1.4, REQ-G1.2
- **Estimated effort:** 1–2 days

### Task 11 — The audit log of allow decisions

- **Deliverables:** the launcher records the audit-log home in the session
  record; the worker guard appends one line per emitted `allow`, with a
  single append write, to a per-session append-only log there (time,
  session, approving arm or category, command hash, never the command text);
  the launcher or final stop prunes past the retention bound, which the
  options reference states; the write arms are off when the record names no
  usable log home; the options and fleet docs describe it.
- **Done when:** an approved fixture produces exactly one log line carrying no
  command text; an unwritable log leaves the `allow` intact and well-formed;
  a record with no log home yields no `own-branch` or `scratch` approval; the
  pruning step enforces the bound in a test; the suite and lints pass.
- **Dependencies:** 9, 10
- **Citations:** D-21 · REQ-H1.4, REQ-B1.8
- **Estimated effort:** 1 day

### Task 12 — Profile: static allow set, `-u` push, path denies, `_about`, matcher model

- **Deliverables:** `config/worker-settings.json` gains the REQ-G1.1 static
  allow rules, with the read-only `git` subcommands enumerated here and each
  checked against the no-write-or-exec-form rule, and `git push -u origin`;
  its `deny` block gains only the `Write`/`Edit` path rules for the REQ-F1.6
  paths, the session record location, and the overlay config files
  (REQ-G1.8), and the `Read` rule for `/proc/*/environ` (REQ-E1.6), after
  checking which of those paths Claude Code already protects itself; `_about` rewritten to describe every approval category,
  each policy arm, and the floor; the permission-matcher model doc, its
  re-implementation, and the fixture table updated to the documented
  nested-command behaviour, with a row per nesting form; the matcher test
  gains an allow-rule coverage pass mirroring its deny-rule pass.
- **Done when:** the permission-matcher test passes and fails on an allow
  rule with no fixture row; every nesting form has a row; `awk`, `find`,
  `xargs`, `sed`, `sort`, `uniq`, the content-printing verbs REQ-G1.1
  excludes, and the diff-family, `grep`, and `cat-file` `git` subcommands
  have no new allow rule; a matcher row shows the `Read` tool denied on a
  `/proc/<pid>/environ` path; the `deny` block differs from its pre-change
  content only by the added path rules; the settings-fragment and
  hook-contract checks pass.
- **Dependencies:** 9, 10
- **Citations:** D-10, D-15, D-22, D-23, D-27 · REQ-G1.1, REQ-G1.6,
  REQ-G1.7, REQ-H1.2, REQ-F1.6, REQ-G1.8, REQ-E1.6
- **Estimated effort:** 1–2 days

### Task 13 — Relaunch under the current profile

- **Deliverables:** a stream-json supervisor `relaunch` verb for a live
  worker: a graceful `stop` then the existing `recover`, refused while the
  worker holds a lock the stop would release, re-resolving the session record
  from current config and keeping the scratch root; the fleet guide's
  statement that permissions and the session record load at session start and
  reach a running worker only by relaunch.
- **Done when:** a test shows the relaunch passes the installed profile's
  path and the persisted session id, refuses a worker with no persisted
  session or a held lock, rewrites the session record, and keeps the scratch
  root; the guide text is present; `mise run check` passes.
- **Dependencies:** 10
- **Citations:** D-16 · REQ-G1.3, REQ-G1.2
- **Estimated effort:** 1 day

### Task 14 — State what unattended means in doctrine

- **Deliverables:** the inter-orchestrator-coordination doctrine's
  permission-prompt section states that unattended mode parks every prompt
  outside the configured self-approval policy and outside any
  operator-written standing decision for the operator, that no tower or
  supervisor answers one on its judgment, and that the policy is the only
  self-approval surface; the doctrine index row updated.
- **Done when:** the doctrine text is present and agrees with the section's
  standing-decision clause, the instruction-budget and doctrine-index checks
  pass, and `mise run check` passes.
- **Dependencies:** 9
- **Citations:** D-9, D-12 · REQ-G1.4, REQ-F1.2
- **Estimated effort:** half day

### Task 15 — Meta-tower direct dispatch

- **Deliverables:** a plugin script carrying the meta step's mechanical part
  (per-spec lock, freshness gate, dispatch record, worker launch) that
  `/orchestrate --meta`/`--fleet` calls in the meta-tower's own session; the
  orchestration-modes doctrine's meta step amended to call it, with its
  `doctrine/README.md` index row updated; tests over the script.
- **Done when:** a test shows the script launches a worker and no
  subordinate tower session, takes and releases the per-spec lock around the
  step, and is excluded by a concurrent single-spec tower's lock; the
  instruction-budget and doctrine-index checks pass; `mise run check` passes.
- **Dependencies:** none
- **Citations:** D-17 · REQ-G1.5
- **Estimated effort:** 2–3 days

### Task 16 — Narrow the hooks-directory file-tool deny to the real hooks path

- **Deliverables:** a build-time probe, pinned in the permission-matcher
  model doc and its test with a behaviour-version stamp, of whether any
  path-rule spelling matches the worktree root's `githooks/` and
  `.githooks/` and not a deeper directory of that name; then, by that
  outcome, either the anchored profile rows for the two root names or none,
  plus, in every case, a worker-tier file-tool hook (the policy guard's
  `handle_file` shape, resolving the directories the guard's
  `ob_excl_load` does, the resolved `core.hooksPath` included) wired into
  `config/worker-settings.json`; the old
  any-depth `Edit` rows removed only once that cover and its tests exist;
  fixture rows for each protected directory and for `test/githooks/x` and
  `src/githooks/x`; the matcher model doc's path-rule section updated.
- **Done when:** a test shows `Write` and `Edit` on the worktree root's
  `.githooks/x`, `githooks/x`, and the resolved `core.hooksPath` directory
  denied, and on `test/githooks/x` and `src/githooks/x` allowed; each is first
  shown (denied or allowed) against the pre-change profile; the hook's error
  or unparsable payload fails closed (REQ-B1.3), shown by a test that makes
  the hook crash and still sees the protected directory refused; the
  permission-matcher, settings-fragment, and hook-contract checks pass; the
  `deny` block differs from its pre-change content only by the hooks rows.
- **Dependencies:** 12
- **Citations:** D-22, D-29 · REQ-F1.7, REQ-A1.15, REQ-B1.3
- **Estimated effort:** 1–2 days

### Task 17 — Admit `nice`, `gitleaks detect`, and `gh release view`

- **Deliverables:** the worker guard analyses `nice -n <n>` as a transparent
  prefix and approves the `gitleaks detect` and `gh release view`/`list` forms
  REQ-A1.17 names; defer fixtures for each refused spelling; the
  real-prompt corpus rows for the three shapes turned from pending to
  enforced; the instruction-budget check.
- **Done when:** each approved shape is first shown deferring against the
  pre-change guard and allowing against the changed one; `nice -n 20 x`,
  `nice -n -5 x`, `nice -5 x`, `nice --adjustment=5 x`, bare `nice`,
  `gitleaks detect --report-path f`, `gitleaks detect --config f`,
  `gitleaks detect --source /etc`, `gh release view --web`, and
  `gh release view -R other/repo` defer; a `nice -n 10` wrapping a deferring
  command defers; the suite and lints pass.
- **Dependencies:** 7, 6.1
- **Citations:** D-30, D-31 · REQ-A1.16, REQ-A1.17
- **Estimated effort:** 1 day

### Task 18 — Admit allowlisted `export`, scratch `mktemp`, and fish `and`/`or`/`not`

- **Deliverables:** the worker guard approves `export NAME=<literal>` for the
  allowlist, `X=$(mktemp …)` in the scratch arm under REQ-E1.8's conditions,
  and models fish `and`/`or`/`not` inside `fish -c`; defer fixtures for
  every refused spelling; the real-prompt corpus rows.
- **Done when:** each approved shape is first shown deferring against the
  pre-change guard and allowing against the changed one; `export PATH=/x`,
  `export GIT_SSH_COMMAND=x`, `export LC_ALL`, `export -p`, `declare -x
  LC_ALL=C`, `X=$(mktemp -p /etc)`, `X=$(mktemp -d); rm -rf "$X"` (the use
  stays opaque), `X=$(mktemp)` outside the scratch arm, and `fish -c "a; and
  begin; b; end"` defer; `fish -c "git status; and git log"` allows;
  `export LC_ALL=C` carries its value to a later `$LC_ALL`; the suite and
  lints pass.
- **Dependencies:** 17
- **Citations:** D-32, D-33, D-34 · REQ-E1.7, REQ-E1.8, REQ-E1.9
- **Estimated effort:** 1–2 days

### Task 19 — A leased worker may edit the hooks files

- **Deliverables:** in the worker-tier file-tool hook of Task 16, the read of
  a hooks-edit lease through the shared reader of mission-control Task 53
  (until that reader exists no lease exists and the floor is unchanged), the
  lift for exactly that worker's worktree hooks directories and
  `lefthook.yml`, and the removal of the hooks-directory and `lefthook.yml`
  file-tool rows from `config/worker-settings.json` once the hook alone is
  shown refusing each; the `deny` baseline fixture updated; fixture rows for
  leased, no lease, expired, another worker, a path outside the worktree and
  an unreadable lease; the matcher model doc updated.
- **Done when:** a test shows each protected path refused with no lease and
  with an expired, closed or unreadable one, and only the leased worker's
  hooks paths editable while the lease is open; the hook crashing still
  refuses; the `deny` block differs from its pre-change content only by the
  removed rows; the permission-matcher, settings-fragment and hook-contract
  checks pass.
- **Dependencies:** 16
- **Citations:** D-35, D-29 · REQ-F1.8, REQ-A1.19, REQ-F1.7
- **Estimated effort:** 1–2 days

### Task 20 — Approve a repository's declared check commands

- **Deliverables:** the `worker_check_commands` knob (its options-reference
  row and the knob check), the declaration grammar and its matcher in
  `scripts/worker-command-guard.sh` after the `deny` block and the
  known-safe screens, the layer-trust read, and the fleet guide's
  paragraph with a declaration example for a mix-based repository; fixtures
  for each placeholder, a runner-prefixed declaration, each refusal (a
  metacharacter, a substitution, a traversal, an undeclared flag, a deny
  match) and a malformed declaration.
- **Done when:** the REQ-A1.18 test-spec entry's fixtures pass and the
  `deny` match wins over every declaration; the knob, options-reference and
  parity checks pass; when Task 22 has landed first, a declared check
  command before an own-unit act also allows, as REQ-F1.11 states.
- **Dependencies:** 17
- **Citations:** D-36 · REQ-A1.18, REQ-A1.19, REQ-A1.16, REQ-F1.11
- **Estimated effort:** 1–2 days

### Task 21 — Pre-approve a worker's own push, PR body edit, and step-context export

- **Deliverables:** in `scripts/worker-command-guard.sh`, the own-unit acts
  of REQ-F1.10 and the step-context export of REQ-E1.10, weighed after the
  `deny` block and the rest of the floor and audited as `own-unit`; the
  launcher recording a relaunch's pull-request head branch as the unit
  branch, where it does not already; the profile's `_about` text in
  `config/worker-settings.json` (REQ-G1.7) and the `docs/options-reference.md`
  `worker_self_approval` row (its "no value approves the floor" sentence
  names the own-unit acts and says they hold under the empty list) and any
  other row saying the guard approves no push or `gh` write; the real-prompt
  corpus rows, with the corpus's any-push floor row narrowed to exclude the
  own-unit shapes, and the policy and parity suites' rows.
- **Done when:** each approved shape (the plain push and the
  `<unit>:<unit>` push, alone, after `cd <worktree> &&` and after
  `git status &&`; the body edit alone, through a tracked assignment, and
  after a step write; the export before `step-record.sh write` and
  `step-run.sh resolve|audit`) is first shown deferring against the
  pre-change guard and allowing against the changed one; these defer: `-u`,
  every force spelling, a `+` refspec, `<unit>:main`, `--delete`, another
  remote, a recorded unit of `main`, a push inside a loop, a pipeline, a
  background job, an `if` body or after `||`; a body edit with another flag,
  a body file outside the scratch root or a symlink, a pull request of
  another branch, from a fork or closed, and a GitHub read that times out or
  fails; an export of another name, a value with `$`, a foreign worktree,
  and a later re-assignment of an exported name; a working directory outside
  the worktree or in a nested repository, and a record lacking the unit
  branch or the audit-log home; each approval appears in the audit log as
  `own-unit`; a relaunch onto a pull request's worktree records its head
  branch as the unit branch; the `_about` text and the options-reference row
  describe the own-unit acts; the suite and lints pass.
- **Dependencies:** 9, 10, 11, 12, 13
- **Citations:** D-37 · REQ-F1.9, REQ-F1.10, REQ-E1.10, REQ-G1.7, REQ-G1.8,
  REQ-H1.4
- **Estimated effort:** 1–2 days

### Task 22 — Let an own-unit act follow a commit or a gate task

- **Deliverables:** in `scripts/worker-command-guard.sh`, REQ-F1.11's chain
  partners: a `git add` or `git commit` the policy in force approves on its
  own and a trusted repository task, each before the first own-unit act with
  only `&&` from the first partner to the act, judged per segment (the
  global arm and task flags cannot tell a partner from a file write or an
  installed plugin script); the audit labels REQ-F1.11 names; the profile's
  `_about` text (REQ-G1.7), `docs/fleet.md` and the
  `docs/options-reference.md` `worker_self_approval` row describing the
  chains; the own-unit suite's rows. A declared check command partner and
  its row come with whichever of Task 20 and this task lands second.
- **Done when:** each of these is first shown deferring against the
  pre-change guard and allowing against the changed one, under a policy
  with the `own-branch` arm: `git add -A && git commit -m <msg> && git push
  origin <unit>`, `git commit -m <msg> && git push origin <unit>`,
  `mise run <task> && git push origin <unit>`, `bash tests/<x>.sh && git
  push origin <unit>`, a `lefthook run`, `bats`, direct `scripts/<x>.sh` and
  declared command-step partner, and a commit or gate task before the body
  edit and before the step export; the gate chains also allow under a policy
  without that arm, and the commit chains defer there; these defer: a
  partner joined by `;`, `||` or `&`, `mise run <task> && echo ok; git push
  origin <unit>`, a partner after the act, a file writer, in-place edit or
  write-redirect, a spec-root write, `git rm`, `git mv`, `git restore`,
  `git checkout`, `git fetch`, `git merge`, or a plugin script other than a
  step script in the command, and a commit with a flag the arm refuses or
  off the unit branch; a commit chain's audit line reads
  `own-branch,own-unit` and a gate chain's `own-unit`; the `_about` text and
  the docs describe the chains; the suite and lints pass.
- **Dependencies:** 21
- **Citations:** D-38 · REQ-F1.11, REQ-G1.7
- **Estimated effort:** 1 day

### Task 23 — Defer hand-timed step records and keep step scripts on the worker's own cache

- **Deliverables:** in `scripts/worker-command-guard.sh`, REQ-F1.12's
  reading of a step-script call's verb and arguments (the script path, then
  an optional `--worktree <dir>`, then the verb; any other leading word
  defers): the hand-timed write defer, the own-worktree check, the passing
  verb list, and the `excerpt` file check; in every existing guard suite,
  each row that allows a step-script call outside REQ-F1.12's passing forms
  moved to one, and each defer row that uses a step write to carry another
  defect (a foreign worktree, a bad export, a nesting) moved to a passing
  form (`new-run` or a `--completion` write), so it still defers for that
  defect alone; real-prompt corpus rows for the reported hand-timed write
  (REQ-H1.3); the profile's `_about` text (REQ-G1.7), the
  `docs/options-reference.md` `worker_self_approval` row, and the
  `docs/fleet.md` worker-guard description naming the prompt a hand-timed
  record now raises.
- **Done when:** each deferred spelling is first shown allowing against the
  pre-change guard and deferring against the changed one, at every policy
  value: a step write, a re-fire write, a full-suite write, a
  `--completion` write carrying `--start` or `--end`, `--start=<ts>` and
  `--end=<ts>`, each alone, behind a step-context prefix, after a REQ-E1.10
  export, and before an own-unit act; a supersede without `--source`; any
  step-script call whose `--worktree` names another directory, and any
  under a record naming no worktree; a step-context `WORKTREE` naming
  another directory; `--worktree=<dir>`, a doubled `--worktree`, a relative
  one, and a `--start` reached through `$X`; `excerpt` of a file outside
  the worktree and the scratch root; an unknown verb or leading word. Each
  still-allowed form allows on the own worktree, with `--worktree` absent
  and with it naming the recorded worktree (`args-digest` under a record
  naming no worktree too): a `--completion` write, a supersede with `--source`, `render`,
  `list`, `lookup`, `heads`, `untrue`, `fingerprint`, `new-run`,
  `regenerate`, `status`, `args-digest`, `excerpt` of a worktree file and of
  a scratch file, and `step-run.sh` `resolve`, `audit`, `command`, `begin`,
  `end`, `resume`, and `refire`; the `_about` text and docs describe the
  defer; the suite and lints pass.
- **Dependencies:** 21
- **Citations:** D-39 · REQ-F1.12, REQ-G1.7, REQ-H1.3
- **Estimated effort:** 1 day

### Task 24 — Let a repository name its full suite command

- **Deliverables:** the `full_suite_command` knob (its `config/defaults.yml`
  entry, empty, and its `docs/options-reference.md` row); one plugin script
  that finds the primary checkout itself, reads the knob strictly from the
  layers REQ-A1.20 allows and prints only a usable value, called by the
  launcher and by the skill; in `scripts/worker-session-record.sh`, the one
  declaration REQ-A1.20 names, placed after the declared check commands and
  the detected stack's, and dropped first, alone, when either of the record's
  bounds would be passed; its warning alone carried to the standard error of
  every launcher that writes a session record, the headless one, whose
  detached runner writes the record, included; `skills/execute-task/SKILL.md`
  calling that script where it settles the full-CI command (it derives one
  only when the script prints none) and starting the knob's own words when the
  script prints them and the saved command file otherwise, within the skill's
  instruction budget; the `docs/fleet.md` paragraph on check commands, and
  every other passage that says where a worker's check commands come from (the
  profile's `_about` text, the permission-matcher model, the existing options
  rows, the `config/defaults.yml` comments, the script headers);
  `full_suite_command: mise run check` in this repository's
  `.claude/planwright.yml`, written by the operator or a session outside the
  worker profile, which denies that edit; tests.
- **Done when:** the REQ-A1.20 test-spec entry's fixtures pass, each suite
  line the guard approves first shown deferring with the knob empty; the
  options-reference row and the fleet guide both state that the option is a
  new permission where the suite command goes to the prompt without it, and
  what the `deny` block is matched against; this repository's
  `.claude/planwright.yml` names `mise run check`; the knob,
  options-reference, parity and instruction-budget checks pass; the suite and
  lints pass.
- **Dependencies:** 20
- **Citations:** D-41, D-36 · REQ-A1.20, REQ-A1.18, REQ-A1.19, REQ-G1.7
- **Estimated effort:** 1 day

## Awaiting input

(none yet)

## Deferred

- **Standing-decision matching over split segments.** tower-comms' standing
  decisions match a literal prefix of the whole command; matching them per
  split segment is deferred, since a standing-decision settle today closes the
  queue item without answering the worker's live prompt. Confidence: high.
  **Gate:** the tower-comms settle route delivers the recorded answer to the
  worker's live permission prompt (obs:fd1824a4 resolved). (Free-text: the
  condition is another bundle's fix landing, which no `GATE(when:)` atom
  names.) Citations: D-18; tower-comms REQ-E1.5.

## Out of scope

- **`auto` / `bypassPermissions` permission modes.** Rejected by fleet-autonomy
  D-19; this hook is the LLM-free path to the same no-flood goal. Citations:
  D-2; fleet-autonomy REQ-E1.4/D-19.
- **`fleet-state-home-unresolved`.** fleet-throttle / tower-marker failing to
  resolve a cross-spec fleet home under a marketplace install — a
  fleet-governance robustness gap orthogonal to worker permissions. Left to
  fleet-autonomy or its own bundle; the observation is left unconsumed.
  Citations: obs:b085ac53 (unconsumed).
- **Non-Bash tool coverage.** The hook considers only the Bash tool; every
  other tool defers to the normal flow. Citations: REQ-A1.7.
- **Tower-side answering of worker prompts.** No tower, supervisor, or relay
  answers a worker's permission prompt on the strength of the policy or its
  own judgment. Citations: D-12; REQ-F1.2.
- **Executing self-written scripts.** A script the worker wrote outside the
  repository's tracked `scripts/` and `tests/` (scratch included) is never
  approved: it is arbitrary execution. Running an edited repo script or test
  stays under the trusted-checkout residual. Citations: D-14, D-22; REQ-F1.4,
  REQ-F1.6.
- **Claude Code's own safety gates.** The `cd`-before-`git` gate and the
  sensitive-path prompt are outside any hook's reach. Citations: D-19.
