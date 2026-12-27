# Worker Permission Ergonomics — Requirements

**Status:** Ready
**Last reviewed:** 2026-12-26
**Format-version:** 2
**Execution:** derived — see the status render

## Goal

Dispatched planwright workers (`/orchestrate` → `/execute-task`) flood on
permission prompts. fleet-autonomy's dispatch guard forbids launching workers
under Claude Code's `auto`/`bypassPermissions` modes — an LLM classifier in the
approval path violates the D-18 deterministic-mechanics floor (fleet-autonomy
REQ-E1.4/D-19) — so workers run `defaultMode: default` under the static
`config/worker-settings.json` allowlist. That allowlist silences plain commands
but not the command shapes `/execute-task` actually issues: plugin-script
invocations through an unexpanded shell variable
(`"$PLANWRIGHT_ROOT/scripts/x.sh"`), `for`/`while` loops, and other expansions
that Claude Code flags "cannot be statically analyzed" and offers **no
persistent-allow** for. The result is near-continuous manual approval that both
floods the tower context and strains the never-type-into-worker-input posture.

This spec closes the flood with a **deterministic PreToolUse hook** that
auto-approves an enumerated set of known-safe command shapes and defers
everything else to the normal permission flow, keeping every existing
guardrail intact: no LLM in the approval path (honors fleet-autonomy D-18), the
worker-settings `deny` block enforced verbatim (a hook "allow" can never
override Claude Code's `deny`→`ask`→`allow` precedence), and human sign-off on
the permissions artifact. It complements the hook with the root-cause cleanup —
having the dispatching skills invoke plugin scripts by resolved literal path —
so the most common worker command shape is statically approvable even when the
hook degrades. The deliverable is a **mechanism** instantiating fleet-autonomy's
existing D-18 doctrine floor, not a new doctrine gap (D-1).
*(Amended at the 2026-10-05 extension: the `deny` guarantee is asserted as an
outcome (REQ-A1.11) rather than taken from Claude Code's evaluation order, and
the hook sees the raw, unexpanded command (D-10).)*

**The 2026-10-05 extension.** The hook shipped, and an unattended fleet still
reached the operator on nearly every routine step: a replay of the Bash prompts
19 workers raised between 2026-10-02 and 2026-10-05 found the shipped guard
approving almost none of them, the hook active throughout. The residual comes
from shapes the guard never modelled (a leading `cd` into the worker's own
worktree, command substitution, writes into the worker's own temp scratch)
and from ordinary work on the worker's own unit branch that the guard, by
design, never approved. This extension makes an unattended fleet unattended for
in-scope work. A worker self-approves, deterministically and worker-side, every
command inside **one configurable self-approval policy** (read-only work, work
confined to its own unit branch and worktree, writes into its own scratch
root). Everything outside the policy reaches the operator as before, and the
reserved floor (PR merge, the ready flip, force-push, amend, rebase, pushes to
any other branch, writes outside the worktree and scratch) stays out of the
guard's reach at every policy value; the profile's fixed allow rules and the
ready-guard hook keep governing the ready flip as before. Core ships the
read-only arm only; an operator turns on the others in an overlay. The delta also closes a live false-allow the replay
work re-confirmed (an unexpanded operand smuggling `find -exec` past the
argument screens), corrects the bundle's false premise that the hook sees an
expanded command, and removes the meta-tower's subordinate session layer whose
own bookkeeping prompted under the worker profile. Its altitude is policy plus
mechanism with one doctrine clarification of what "unattended" means (D-9).

## Scope

### In scope

- A deterministic `PreToolUse` hook (portable POSIX/bash shell) that
  auto-approves a conservative, enumerated set of known-safe Bash command
  shapes issued by a dispatched worker, and defers everything else.
- The enumerated known-safe set and the every-segment-must-be-safe compound
  analysis, including recursive analysis of `fish -c "<inner>"`.
- Wiring the hook into `config/worker-settings.json` (the existing
  human-reviewed worker-permissions channel), keeping `defaultMode: default`
  and the `deny` block verbatim, scoped to worker sessions only.
- The root-cause cleanup: `/execute-task`, `/orchestrate`, and `/spec-kickoff`
  resolve the plugin/planwright root once and invoke plugin scripts by resolved
  literal absolute path.
- An adversarial test suite asserting zero false-allows and that the `deny`
  precedence holds.

- **The 2026-10-05 extension:** closing the unexpanded-operand false-allow;
  modelling a leading `cd` into the worker's own worktree, plain-literal
  variable assignments, timing verbs, and command substitution under the
  narrow argument-independent rule; the configurable self-approval policy
  (read-only, own-branch-and-worktree, scratch arms) and the floor it can never
  reach; a per-worker scratch root the launcher creates; a static read-only
  allow set shipped in the worker profile; a relaunch path that picks up a
  changed profile; the doctrine statement of what unattended means; the
  meta-tower running the single-spec step itself; plugin scripts resolving the
  values workers fetched by substitution; and the bundle's carried corrections
  (the deny-outcome assertion, the matcher's command-substitution behaviour
  pinned, the `git push -u` spelling, the profile's `_about` categories).

### Out of scope

- Claude Code's `auto` / `bypassPermissions` permission modes (rejected by
  fleet-autonomy D-19; this hook is the LLM-free alternative that reaches the
  same no-flood goal).
- The `fleet-state-home-unresolved` observation (fleet-throttle / tower-marker
  failing under a marketplace install): a fleet-governance robustness gap
  orthogonal to worker permissions, left to fleet-autonomy or its own bundle
  (considered and scoped out; see Sources, left unconsumed).
- Coverage of any tool other than Bash (the hook considers only Bash; every
  other tool defers).
- An arbitrary per-verb allowlist extension knob. *(Amended at the 2026-10-05
  extension: the drain evidence the original deferral waited for arrived, and
  the self-approval policy (REQ-F, D-12) is that knob's graduated form; the
  `tasks.md` Deferred entry was removed.)*
- Skills emitting one plain command per Bash call: a separate visual flight
  owns that skill-prose change; this bundle covers the guard, the profile, and
  the plugin scripts' own interfaces.
- Any tower-side answering of a worker's permission prompt on the tower's own
  judgment: doctrine forbids it, and a tower-side filter was refused by the
  harness's own classifier as a bypass.
- Standing-decision matching over split segments, deny-polarity standing
  decisions, and settle-route delivery: tower-comms owns the matcher; segment
  matching is deferred until a settle actually unblocks a worker (D-18).
- The shared command-guard library extraction, the awk relational lexer, and
  the guards' per-call process-spawn cost.
- `git -C <path>` and inline environment-assignment prefixes, which keep
  deferring (REQ-A1.8, REQ-A1.9).
- Claude Code's sensitive-path prompt on reads under the harness's own plugin
  directories, which a hook `allow` cannot override.
- Approving a script the worker wrote itself outside the repository's tracked
  `scripts/` and `tests/` (scratch included): executing self-written code is
  arbitrary execution and reaches the operator. Running an edited repo script
  or test stays approvable under the trusted-checkout residual (kickoff R1,
  R9); the own-branch arm's excluded paths (REQ-F1.6) keep a worker from
  planting code that git, Claude Code, or the toolchain run implicitly.

## REQ-A — The auto-approve hook

- **REQ-A1.1** A deterministic `PreToolUse` hook SHALL auto-approve a
  conservative, enumerated set of known-safe Bash command shapes issued by a
  dispatched worker and SHALL defer every other command to the normal
  permission flow; no LLM SHALL be invoked in the decision path.
  *(Cites: D-1, D-2; fleet-autonomy REQ-G1.2/D-18 (Sources).)*
- **REQ-A1.2** The hook SHALL emit only an `allow` decision or defer
  (no decision); it SHALL NEVER emit a `deny` or `ask` decision. Approval is
  upgrade-only; blocking remains the job of `permissions.deny`/`ask`.
  *(Cites: D-3.)*
- **REQ-A1.3** The hook's `allow` SHALL NOT be capable of overriding
  `permissions.deny` or `ask`; the worker-settings `deny` block (planwright's
  hard invariants) SHALL remain enforced verbatim, since Claude Code evaluates
  `deny`→`ask`→`allow` regardless of hook output.
  *(Cites: D-3; fleet-autonomy REQ-E1.4/D-19 (Sources); the grounded permission facts (Sources).)*
  **Superseded-by: REQ-A1.11** (2026-10-05) — it relied on Claude
  Code's evaluation order instead of asserting the outcome; the replacement
  asserts it, so a platform change cannot silently widen a hook `allow`.
- **REQ-A1.11** (supersedes REQ-A1.3) The hook SHALL NEVER emit `allow` for a
  command that any `Bash(…)` rule of the worker profile's `deny` block
  matches, at any self-approval policy value and for every approval category,
  declared command-step lines included: the guard SHALL read those rules and
  refuse a match before any approval is considered. The suite SHALL assert
  this outcome against the actual `deny` block rather than relying on Claude
  Code's evaluation order, and the `deny` block SHALL remain enforced
  verbatim, changing only by the additions REQ-F1.6 and REQ-G1.8 name.
  *(Cites: D-10, D-13; obs:4dda9fe1; the 2026-08-18 amendment note (Sources).)*
  **Superseded-by: REQ-A1.15** (2026-11-10) — the `deny` block's
  hooks-directory file-tool rows are narrowed to the real hooks path.
- **REQ-A1.4** A command SHALL be auto-approved only if EVERY segment of a
  compound command (quote-aware split on `;`, `&&`, `||`, `|`, `&`, and
  newlines) is independently known-safe. Any ambiguity SHALL defer: unbalanced
  quotes, command or process substitution (`$(…)`, backticks, `<(…)`, `>(…)`),
  an input here-document or here-string (`<<`, `<<-`, `<<<` — the multi-line body
  a here-document introduces cannot be soundly segmented by the newline split, so
  it defers), a write-redirect to a file target other than `/dev/null` —
  appearing anywhere in the segment including a leading redirect (`>f cmd`), and
  in any of the forms `>`, `>>`, `>|`, `&>`, `&>>`, and `>&`/`<&` when the operand
  is a filename rather than a digit or `-` (`cmd >& file` writes a file) — or an
  unrecognized verb. File-descriptor duplication or closing whose operand is a
  digit or `-` (`2>&1`, `>&2`, `2>&-`) is not a file write and does not defer.
  *(Cites: D-3; kickoff §7 (2026-07-18).)*
  **Superseded-by: REQ-A1.12** (2026-10-05) — the extension admits
  command substitution under a narrow rule and reads the segments in their
  run order, so a leading `cd` and plain assignments can be modelled.
- **REQ-A1.12** (supersedes REQ-A1.4) A command SHALL be auto-approved only if
  EVERY segment of a compound command (quote-aware split on `;`, `&&`, `||`,
  `|`, `&`, and newlines) is independently approvable, the segments analysed
  in run order so state a segment establishes (the working directory, a
  variable's value) is applied to the segments after it. A segment runs
  unconditionally when it is the first segment, or is opened by `;` or a
  newline, or by `&&` directly after a state-setting segment (an assignment
  or a `cd`) that itself carried state. State SHALL carry only from a segment
  that runs unconditionally in the current shell to a successor joined by
  `&&`, except that a REQ-E1.2 plain assignment also carries to a successor
  joined by `;`, a newline, or `||`, because it cannot fail: its name passes
  the name screen, and a value holding a substitution carries only opaque
  state. A state-setting segment followed by any other operator, inside a
  pipeline, backgrounded, or under a prefix such as `timeout`, SHALL defer
  the command; a `cd`'s directory carries only through an unbroken `&&`
  chain, so a `;`, newline, or `||` reached while it is in force defers the
  command even past an intervening assignment. Any segment that assigns a variable by a
  means other than a REQ-E1.2 plain assignment (`read`, `printf -v`,
  `mapfile`/`readarray`, `declare`/`typeset`/`local`/`export` with a value,
  `let`, `((…))`, or a loop the REQ-E1.1 modelling does not cover) SHALL make
  that variable opaque from that point. Any ambiguity SHALL
  defer: unbalanced quotes; process substitution (`<(…)`, `>(…)`); backtick
  substitution; a `$(…)` substitution outside the narrow form of REQ-E1.3; an
  input here-document or here-string (`<<`, `<<-`, `<<<`); a write-redirect,
  in any of the forms `>`, `>>`, `>|`, `&>`, `&>>`, and `>&`/`<&` with a
  filename operand, appearing anywhere in the segment including a leading
  redirect, to a target other than `/dev/null` or a target an enabled policy
  arm admits (REQ-F1.3, REQ-F1.4); subshell or brace grouping; or an
  unrecognized verb. File-descriptor duplication or closing whose operand is a
  digit or `-` is not a file write and does not defer.
  *(Amended at the 2026-10-10 extension: a plain assignment also carries
  across `;` and `||` (D-24).)*
  *(Amended at the 2026-10-10 extension kickoff: the newline, the
  "runs unconditionally" definition, the substitution-valued case, and the
  `cd` chain rule pinned to the shipped guard.)*
  *(Read through REQ-E1.7 (2026-11-10): `export` of an allowlisted name with
  a plain literal value is the one `export` that keeps the variable resolved.)*
  *(Cites: D-3, D-11, D-19, D-24; obs:885bc3c9, obs:01629047; the live-run
  prompt replay; the Task 6 review forks (Sources); brief Amendment 3
  (2026-10-10).)*
- **REQ-A1.5** The known-safe set SHALL be an explicit enumerated allowlist of
  verbs and invocation shapes — never a category match — comprising: plugin/repo
  `scripts/*.sh` and `tests/*.sh` executed directly or via `bash`/`sh <path>`
  (never `-c`); an enumerated list of read-only shell builtins and read-only
  coreutils (for example `cat`, `head`, `tail`, `wc`, `grep`, `cut`, `sort`,
  `uniq`, `comm`, `diff`, `cmp`, `basename`, `dirname`, `realpath`, `printf`,
  `echo`, `pwd`, `ls`, `stat`, `file`, `od`, `tr`, `date`, `seq`, `test`,
  `true`, `false`), with `find` excluding
  `-delete`/`-exec`/`-execdir`/`-ok`/`-fprint*` and `sed` excluding both `-i`
  and its file-writing commands (`w`/`W`/`s///w`); an enumerated list of
  read-only `git` subcommands (for example `log`, `show`, `diff`, `status`,
  `rev-parse`, `cat-file`, `ls-files`, `ls-tree`, `for-each-ref`, `describe`,
  `blame`, `shortlog`, `rev-list`) with per-subcommand flag guards wherever a
  read-only subcommand has a mutating form (`branch` without
  `-m`/`-M`/`-d`/`-D`/`-f`, `config` in read form only, `remote` without
  `add`/`remove`/`set-url`, `tag`/`stash` in list/show form only); the
  lint/test runners `shellcheck`, `markdownlint`/`markdownlint-cli2`,
  `yamllint`, `bats`, and `mise run`/`tasks` (repo-defined tasks, trusted per
  the kickoff trust boundary — distinct from the arbitrary-command runners
  REQ-A1.6 defers); read-only `gh`
  (`pr view`/`list`/`status`/`diff`/`checks`, `auth status`, `repo view`); and
  shell control structures (`for`/`while`/`if`/`case`) whose conditions and
  bodies are themselves verified, including `fish -c "<inner>"` where `<inner>`
  recursively passes the same analysis within a bounded recursion depth. The
  exhaustive positive verb membership is carried by the implementation (Task 1)
  and pinned by the adversarial suite (REQ-B1.6).
  *(Cites: D-3; the validated prototype (Sources).)*
  *(Extended by REQ-A1.17 (2026-11-10): `gitleaks detect` and `gh release view`.)*
- **REQ-A1.6** Everything not in the known-safe set SHALL defer, explicitly
  including `rm`, `curl … | sh`, `sudo`, `bash -c`/`sh -c`, in-place edits,
  write-redirects to a non-`/dev/null` target, command substitution, mutating
  `git`/`gh` subcommands, process kills (`kill`/`pkill`), command-runner verbs
  that execute an arbitrary sub-command supplied on the command line without
  further inspection (`env`, `xargs`, `timeout`, `nohup`, `nice`, `setsid`,
  `stdbuf`, `chroot`), writer coreutils (`tee`, `dd`, `cp`, `mv`, `install`,
  `truncate`, `ln`, `touch`), and text-tool write-escapes (`sed`
  `w`/`W`/`s///w`, `awk` `print >`/`system()`) — surfaced to the human via the
  normal prompt. (`awk` is deliberately *not* in the REQ-A1.5 allowlist and so
  defers wholesale — it is too capable to safely allowlist, `system()` and
  command-`getline` being arbitrary execution; the `awk` write-escape callout
  here is belt-and-suspenders documenting why, not an implication that `awk` is
  otherwise approvable.)
  *(Cites: D-3; brief Amendment 1 (2026-07-18).)*
  **Superseded-by: REQ-A1.13** (2026-10-05) — `timeout` and `time`
  wrap a command the hook can inspect, so they join the analysable set.
- **REQ-A1.13** (supersedes REQ-A1.6) Everything no enabled policy arm
  approves SHALL defer, explicitly including `rm`, `curl … | sh`, `sudo`,
  `bash -c`/`sh -c`, interpreters given a program (`python3`, `perl`, `node`,
  `awk -f`), command substitution outside REQ-E1.3, process kills
  (`kill`/`pkill`), command-runner verbs that execute an arbitrary
  sub-command (`env`, `xargs`, `nohup`, `nice`, `setsid`, `stdbuf`, `chroot`),
  writer coreutils and in-place edits whose target falls outside every enabled
  arm, mutating `git`/`gh` subcommands outside the own-branch arm, every `gh`
  write (they are outward-facing), text-tool write- and execute-escapes (`sed`
  `w`/`W`/`s///w`/`e`/`s///e`, in every form including `sed -i`, `awk`
  `print >`/`system()`), and the variable-naming forms `test -v`, `[ -v`, and
  `printf -v`, whose operand bash evaluates as an arithmetic subscript that
  can run a command substitution. The `time` keyword (bare or with `-p`) and
  `timeout <duration>` (no flags; a duration matching
  `^[0-9]+(\.[0-9]+)?[smhd]?$`) SHALL be analysed as transparent prefixes:
  the command they wrap is verified exactly as if it stood alone, and
  approval follows its verdict; any other `timeout` or `time` form defers.
  *(Cites: D-3, D-19; brief Amendment 1 (2026-07-18); the live-run prompt
  replay (Sources).)*
  **Superseded-by: REQ-A1.16** (2026-11-10) — `nice -n <int>` joins the
  transparent prefixes.
- **REQ-A1.7** The hook SHALL consider only the Bash tool; for every other tool
  it SHALL defer.
  *(Cites: D-2.)*
- **REQ-A1.8** An allowlisted verb SHALL be auto-approved only when its flags,
  options, and arguments match an enumerated recognized-safe invocation for that
  verb; ANY unrecognized flag or option, or any argument that could designate an
  output/target file, SHALL defer. This is the safe-invocation rule that makes
  the allowlist robust without chasing every dangerous flag: examples that MUST
  defer under it include `sort -o FILE`/`--output`, `uniq IN OUT` (second
  operand), `markdownlint --fix`/`markdownlint-cli2 --fix`, `date -s`, `file -C`,
  `find -okdir`/`-fls`, and any `git` invocation carrying a pre-subcommand global
  option (`-c`, `-C`, `--git-dir`, `--work-tree`, `--exec-path`), which can
  inject config- or alias-driven command execution even on a read-only
  subcommand.
  *(Cites: D-3; kickoff §7 (2026-07-18).)*
- **REQ-A1.9** The analyzer SHALL pin the shell grammar it parses (the shell the
  Bash tool executes) and SHALL defer on any construct it does not confidently
  parse, explicitly including: an inline environment-assignment prefix
  (`VAR=value cmd`, e.g. `BASH_ENV=…`, `LD_PRELOAD=…`, `GIT_PAGER=…`); a verb
  given as a path containing `/` (`/abs/cat`, `./cat`) except the enumerated repo
  `scripts/*.sh`/`tests/*.sh` case (REQ-A1.5/REQ-A1.10); fish command
  substitution (bare `(…)`) encountered within `fish -c` inner analysis;
  subshell or brace grouping (`(…)`, `{ …; }`); a bundled or long-form `-c`
  (`bash -ec`, `sh -xc`, `fish --command`); and backslash line-continuations,
  escaped operators or quotes, and ANSI-C `$'…'` quoting whose semantics it does
  not model. The operator splitter SHALL correctly tokenize multi-character
  redirect operators — output forms (`>>`, `>|`, `&>`, `&>>`, `2>&1`) and input
  here-document / here-string forms (`<<`, `<<-`, `<<<`) — before splitting on
  the control operators, so an operator is never mis-split into a spurious safe
  segment; a here-document defers per REQ-A1.4.
  *(Cites: D-3; kickoff §7 (2026-07-18).)*
- **REQ-A1.10** Before approving an enumerated `scripts/*.sh`/`tests/*.sh`
  script invocation or a `bats <file>` invocation, the hook SHALL canonicalize
  the (already-expanded) path and containment-check it against the repository
  root; a path resolving outside the repository SHALL defer. The repo-resident
  trust boundary (brief §2) holds only for paths that actually resolve inside the
  checkout: `bash ../../../tmp/evil/scripts/x.sh` and `bats /tmp/evil.bats` MUST
  defer.
  *(Cites: D-3; security-posture path-access (Sources); kickoff §7 (2026-07-18).)*
  **Superseded-by: REQ-A1.14** (2026-10-05) — the hook never sees an
  expanded path (D-10), and the shipped guard already trusts installed
  planwright plugin roots alongside the repository.
- **REQ-A1.14** (supersedes REQ-A1.10) Before approving an enumerated
  `scripts/*.sh`/`tests/*.sh` script invocation or a `bats <file>`
  invocation, the hook SHALL resolve the raw path operand only as REQ-E1.1 and
  REQ-E1.2 allow (any other `$` defers), canonicalize it, and containment-check
  it against the repository root or an installed planwright plugin root; a
  path resolving outside every such root SHALL defer, so
  `bash ../../../tmp/evil/scripts/x.sh` and `bats /tmp/evil.bats` MUST defer.
  *(Cites: D-3, D-10; security-posture path-access (Sources).)*
  *(Read with REQ-F1.12 (2026-11-22): an installed step script also passes
  only in the forms REQ-F1.12 lists.)*
- **REQ-A1.15** (supersedes REQ-A1.11) The hook SHALL NEVER emit `allow` for a
  command that any `Bash(…)` rule of the worker profile's `deny` block
  matches, at any self-approval policy value and for every approval category,
  declared command-step lines included: the guard SHALL read those rules and
  refuse a match before any approval is considered. The suite SHALL assert
  this outcome against the actual `deny` block rather than relying on Claude
  Code's evaluation order, and the `deny` block SHALL remain enforced
  verbatim, changing only by the additions REQ-F1.6 and REQ-G1.8 name and the
  narrowing of the hooks-directory file-tool rows REQ-F1.7 names.
  *(Cites: D-10, D-13, D-29; obs:4dda9fe1; the 2026-08-18 amendment note
  (Sources); drafting-session decision (2026-11-10).)*
  **Superseded-by: REQ-A1.19** (2026-11-10) — the hooks-directory and
  `lefthook.yml` file-tool rows leave the static profile, their cover moving
  to the worker-tier file-tool hook that a lease can lift.
- **REQ-A1.19** (supersedes REQ-A1.15) The hook SHALL NEVER emit `allow` for a
  command that any `Bash(…)` rule of the worker profile's `deny` block
  matches, at any self-approval policy value and for every approval category,
  declared command-step lines and declared check commands (REQ-A1.18)
  included: the guard SHALL read those rules and refuse a match before any
  approval is considered. The suite SHALL assert this outcome against the
  actual `deny` block rather than relying on Claude Code's evaluation order,
  and the `deny` block SHALL remain enforced verbatim, changing only by the
  additions REQ-F1.6 and REQ-G1.8 name and by the hooks-directory and
  `lefthook.yml` file-tool rows REQ-F1.8 names, which leave the static
  profile because a profile deny cannot be lifted for a leased worker, their
  cover moving whole to the worker-tier file-tool hook. Every `Bash(…)` row
  stays, and no lease lifts one.
  *(Cites: D-10, D-13, D-29, D-35; obs:4dda9fe1; the 2026-08-18 amendment
  note (Sources); drafting-session decision (2026-11-10).)*

- **REQ-A1.16** (supersedes REQ-A1.13) Everything no enabled policy arm
  approves SHALL defer, explicitly including `rm`, `curl … | sh`, `sudo`,
  `bash -c`/`sh -c`, interpreters given a program (`python3`, `perl`, `node`,
  `awk -f`), command substitution outside REQ-E1.3 and REQ-E1.8, process kills
  (`kill`/`pkill`), command-runner verbs that execute an arbitrary
  sub-command (`env`, `xargs`, `nohup`, `setsid`, `stdbuf`, `chroot`, and
  `nice` outside the form below),
  writer coreutils and in-place edits whose target falls outside every enabled
  arm, mutating `git`/`gh` subcommands outside the own-branch arm, every `gh`
  write (they are outward-facing), text-tool write- and execute-escapes (`sed`
  `w`/`W`/`s///w`/`e`/`s///e`, in every form including `sed -i`, `awk`
  `print >`/`system()`), and the variable-naming forms `test -v`, `[ -v`, and
  `printf -v`, whose operand bash evaluates as an arithmetic subscript that
  can run a command substitution. The `time` keyword (bare or with `-p`),
  `timeout <duration>` (no flags; a duration matching
  `^[0-9]+(\.[0-9]+)?[smhd]?$`), and `nice -n <n>` (the one flag `-n`, then
  a plain decimal literal `n` from 0 to 19, so no privileged negative
  adjustment, and no `-<n>` or `--adjustment` spelling) SHALL be analysed as
  transparent prefixes: the command they wrap is verified exactly as if it
  stood alone, and approval follows its verdict; any other `timeout`, `time`,
  or `nice` form defers, and a bare `nice` with no wrapped command defers.
  *(Cites: D-3, D-19, D-30; brief Amendment 1 (2026-07-18); the live-run
  prompt replay (Sources); the W63 observation (Sources).)*
- **REQ-A1.17** The known-safe set of REQ-A1.5 SHALL also comprise, each under
  the REQ-A1.8 safe-invocation rule: `gitleaks detect` whose every option is
  one of `--no-git`, `--no-banner`, `--verbose`, `--redact`, and `--source`
  with a plain literal path operand that canonicalizes inside the worktree or
  the worker's scratch root (a scanner that reads and reports, never one
  writing a report: `--report-path`, `-r`, `--baseline-path`, `--config`, and
  every other option defer); and the read-only `gh` form `gh release view`
  (and `gh release list`) with no `--web`/`-w` and no `--repo` or `-R`
  override. Neither alters the REQ-F1.5 floor for `gh` writes.
  *(Cites: D-31; the W63 observation (Sources).)*
  *(Read with REQ-F1.9 (2026-11-19): the floor named here is REQ-F1.9's.)*

- **REQ-A1.18** The worker command guard SHALL auto-approve a command segment
  that matches a check command the repository declares, so a repository's own
  test and check runners need no mise task. A declaration is a word sequence
  with argument-shape placeholders, held in the knob `worker_check_commands`
  (a list resolved through the overlay layers, read only from layers the
  operator or adopter controls and never from a file the worker can write,
  as custom-steps REQ-G1.2 places trust). A segment is approved only if its
  words equal the declaration's literal words in order and each remaining
  word matches its placeholder: `<word>` (a charset-limited token), `<int>`,
  or `<path>` (worktree-relative, charset checked, canonicalized,
  traversal-rejected and naming no path REQ-F1.7 protects), a flag spelled
  out in the declaration, and a repeat suffix on a placeholder. No
  placeholder matches a shell metacharacter, a substitution or a leading
  dash the declaration did not write. A declaration may begin with a runner
  prefix such as `mise exec --`, matched whole as literal words: it admits
  that declared sequence and never the runner in general (REQ-A1.16). Each
  segment of a compound command is judged on its own (REQ-A1.4), the `deny`
  block is read first (REQ-A1.19), and a malformed declaration, an unknown
  placeholder or a read failure drops that declaration, so the command
  defers. Running a declared command runs repository code, the
  trusted-checkout residual of REQ-F1.7.
  *(Cites: D-36; custom-steps REQ-G1.3 (Sources); REQ-A1.5; the W79
  observation (Sources).)*
  *(Read with REQ-A1.20 (2026-12-26): the launcher adds one declaration of
  its own when the knob `full_suite_command` is set.)*
- **REQ-A1.20** A repository MAY name its full suite command in the knob
  `full_suite_command`, which is empty, and so off, by default. The value, as
  the config reader returns it, is one plain command: only words a REQ-A1.18
  declaration holds as literals, with no placeholder, quote, variable, leading
  assignment or second command, and few enough that the whole declaration
  stays within the guard's word limit. When it is set, the launcher SHALL add
  one declaration to the worker's session record: the installed detached
  starter and suite runner by the literal paths the worker calls them by,
  `<int>` as the run id, and the knob's words. `/execute-task` SHALL start the
  full suite with exactly that line, its own run id in place of `<int>`; where
  the record holds no such declaration, as when the knob changed after the
  launch, that line goes to the prompt. Both SHALL read the knob at the
  primary checkout and only from the repository's own layers among those
  REQ-A1.18 allows (repo-tracked and machine-local), the launcher once at
  launch, so an edit inside the worker's own worktree has no effect. A value
  set only in the adopter layer, which spans every repository, is unusable. A
  value that cannot be read or used, an installed path a declaration cannot
  hold, and a declaration that does not fit the session record SHALL each add
  no declaration, SHALL NOT be repaired, and SHALL be named in a warning the
  launch shows. With an empty or unusable value `/execute-task` SHALL start
  the command it derives, as it does without the option. The guard SHALL judge
  the line as any other declaration, the `deny` block first. Where a
  repository's suite command goes to the prompt without the knob, setting it
  is a new permission: the repository's workers then run that command without
  a prompt, on code they have just changed too, except where the guard's rules
  for declared lines keep it at the prompt. The option's documentation SHALL
  say so, and that the `deny` block is matched against the started line and
  not against the named command inside it, so that whoever sets it gives that
  permission knowingly.
  *(Cites: D-41, D-36; brief Amendment 11 (2026-12-26).)*

## REQ-B — Implementation, robustness, and security

- **REQ-B1.1** The hook SHALL be implemented in portable POSIX/bash shell with
  no dependency on python, fish, mise, tmux, or Ansible; the security-critical
  command-analysis logic SHALL be pure shell. The analyzer SHALL treat the
  extracted command string strictly as inert data — never `eval`-ed,
  re-expanded, glob-expanded, or used as a pattern, format string, or unquoted
  argument — so that analyzing a hostile command can never execute it.
  *(Cites: D-4; bootstrap REQ-K1.5 (Sources); security-posture (Sources).)*
- **REQ-B1.2** Extraction of `tool_name` and `tool_input.command` from the hook
  stdin payload SHALL use `jq`; when `jq` is absent the hook SHALL degrade to
  deferring every command (auto-approving nothing), never to a hand-rolled JSON
  parse and never to a false-allow.
  *(Cites: D-4; the `tasks-pr-sync.sh` jq-with-degradation precedent (Sources).)*
- **REQ-B1.3** The hook SHALL fail safe (defer) on any malformed input,
  unreadable stdin, internal error, or `fish -c` nesting past its bounded
  recursion depth.
  *(Cites: D-3, D-4.)*
- **REQ-B1.4** The hook SHALL NOT echo untrusted command content to a
  terminal-driving stream; its `permissionDecisionReason` SHALL be a fixed
  string rather than a reflection of the analyzed command.
  *(Cites: security-posture echo discipline (Sources).)*
- **REQ-B1.5** The hook script SHALL be held to planwright's framework-script
  security bar and gated by the self-hosting quality guards (shellcheck, shfmt,
  secret scan) that cover every shipped script.
  *(Cites: security-posture framework-script security (Sources).)*
- **REQ-B1.6** The hook SHALL ship with an adversarial test suite exercising at
  least the validated prototype's ~30 cases plus the regressions it surfaced
  (for example `echo ok; rm -rf x` MUST defer) and the kickoff-surfaced vectors
  (REQ-A1.4/A1.8/A1.9/A1.10), asserting ZERO false-allows and that a
  `deny`-listed command is never auto-approved; the suite SHALL include a
  deny-precedence collision case derived from the actual
  `config/worker-settings.json` `deny` block — a command matching BOTH the
  known-safe set AND a `deny` rule — asserting the hook does not auto-approve it;
  and it SHALL assert (design-level where not executable) that the classifier's
  fallthrough branch is defer, so "zero false-allows" is guaranteed by
  construction rather than only across the corpus. The suite SHALL run under the
  repo's `mise run test` / CI.
  *(Cites: D-3; the validated prototype and its 30-case suite (Sources); security-posture (Sources); kickoff §7 (2026-07-18).)*
- **REQ-B1.7** The hook SHALL fail closed at the emission boundary: it SHALL
  write its `allow` decision as a single final action only after every check has
  passed (never a partially-written `allow`), and on the defer path and on any
  error, signal, or unexpected state it SHALL produce empty stdout and exit 0.
  It SHALL NEVER exit with status 2 or otherwise emit Claude Code's block/deny
  signal (approval is upgrade-only; blocking stays with `permissions.deny`/`ask`,
  REQ-A1.2). It SHALL bound its own runtime and read stdin defensively so it can
  never hang a worker's tool call, and a present-but-empty or non-string
  `tool_input.command` SHALL defer. The hook SHALL decide solely from the command
  string and path metadata (the canonicalization/containment of REQ-A1.10, which
  reads filesystem metadata, not file contents) and SHALL NOT read or parse the
  contents of any target script (consistent with REQ-B1.1's inert-data rule).
  Failure of the hook script *itself* to start (missing interpreter,
  non-executable, unreadable, or a parse error on the bash floor) fails safe
  structurally — Claude Code receives no `allow` and runs its normal permission
  flow — rather than being a decision the hook emits.
  *(Cites: D-3, D-4; kickoff §7 (2026-07-18); brief Amendment 1 (2026-07-18).)*
  **Superseded-by: REQ-B1.8** (2026-10-05) — the hook now also
  reads a launcher-written session record, the declared command steps, and the
  profile's `deny` rules, which the original sole-input clause did not admit.
- **REQ-B1.8** (supersedes REQ-B1.7) The hook SHALL fail closed at the
  emission boundary: it SHALL write its `allow` decision as a single final
  action only after every check has passed, and on the defer path and on any
  error, signal, or unexpected state it SHALL produce empty stdout and exit 0;
  it SHALL NEVER exit with status 2 or emit Claude Code's block signal. It
  SHALL bound its own runtime and read stdin defensively, and a
  present-but-empty or non-string `tool_input.command` SHALL defer. The hook
  SHALL decide solely from the command string, path metadata, the
  launcher-written session record (REQ-G1.8), the declared command steps, and
  the `Bash(…)` rules of the profile's `deny` block (REQ-A1.11); it SHALL NOT
  read or parse the contents of any target script. A record field an arm or
  rule needs that is missing or unparseable SHALL disable that arm, and every
  rule that reads the field (the REQ-E1.4 `cd` rule included) SHALL defer;
  an unreadable record leaves only the read-only arm in force. Failure of the
  hook script itself to start fails safe structurally.
  *(Cites: D-3, D-4, D-12; kickoff §7 (2026-07-18).)*

## REQ-C — Wiring and delivery

- **REQ-C1.1** The hook SHALL be wired into `config/worker-settings.json` as a
  `PreToolUse` (Bash) hook, referencing the plugin script through the same
  `${CLAUDE_PLUGIN_ROOT}` mechanism the plugin's `hooks/hooks.json` uses so it
  resolves under a marketplace install; `defaultMode: default` and the `deny`
  block SHALL be kept verbatim.
  *(Cites: D-5, D-6.)*
  *(Read through REQ-A1.15 (2026-11-10): "verbatim" admits the hooks-directory
  narrowing REQ-F1.7 names.)*
- **REQ-C1.2** The auto-approve hook SHALL apply only to dispatched worker
  sessions (via `config/worker-settings.json`), never to the tower session or a
  human's interactive session; it SHALL NOT be added to the plugin-global
  `hooks/hooks.json`.
  *(Cites: D-5.)*
- **REQ-C1.3** `config/worker-settings.json` SHALL remain a human-reviewed,
  human-installed permissions artifact requiring human sign-off before use, and
  its manual merge/reference delivery SHALL be preserved (planwright never edits
  a user's `settings.json`); the fragment's `_about` documentation SHALL be
  updated to describe the hook, its no-LLM/allow-only/deny-precedence
  properties, and the human-sign-off posture.
  *(Cites: D-6; fleet-autonomy REQ-E1.4/D-19 (Sources); bootstrap REQ-I1.2 (Sources).)*

## REQ-D — Root-cause: literal script-path invocation

- **REQ-D1.1** `/execute-task`, `/orchestrate`, and `/spec-kickoff` SHALL
  resolve the plugin/planwright root once per invocation and call plugin
  scripts by resolved literal absolute path rather than through an unexpanded
  shell variable, so those invocations are statically analyzable by Claude Code
  (persistent-allow-able, and matchable by a literal-path allow entry) — closing
  the flood at its root for the `jq`-absent degradation path and independent of
  the hook.
  *(Cites: D-7; obs:344dd129.)*

## REQ-E — Expansion and compound-shape coverage

- **REQ-E1.1** A word carrying an unresolved or opaque `$` expansion (a
  variable the same command did not assign a plain literal, a special
  parameter such as `$_` or `$?` used as an operand, a variable assigned
  from a substitution, or a use REQ-E1.2 leaves unresolved) SHALL defer
  wherever the verb's approval depends on that
  word's value: an operand of a verb with flag or argument screens, a verb
  position, or a path the hook containment-checks. A `for` loop variable SHALL
  be modelled by verifying the loop body once per plain-literal head word with
  that word substituted, deferring when any head word is not a plain literal
  or the head holds more words than the bound the implementation states (the
  whole loop defers past the bound; it is never verified in part). The worker
  guard and the tower command guard, which
  shares the operand screens, SHALL both carry this rule.
  *(Amended at the 2026-10-10 extension kickoff: a use REQ-E1.2 leaves
  unresolved counts as unresolved here.)*
  *(Cites: D-11, D-25; obs:9255e1d1; drafting-session decision (2026-10-05).)*
- **REQ-E1.2** A plain assignment `NAME=<plain literal>` segment SHALL be
  approvable, and a later `$NAME` or `${NAME}` in the same command SHALL be
  analysed as that literal, for any literal value and not only a trusted-root
  path. A value holding a space SHALL resolve only in a word whose every
  expansion lies inside double quotes (literal text around them may be
  unquoted), where it stays one word in every shell; unquoted, bash splits
  it and zsh (the Bash tool's shell on macOS) does not, so the use SHALL stay
  unresolved under REQ-E1.1. A tab or newline is outside the plain-literal
  set and leaves the variable opaque. An empty value SHALL remove an
  unquoted word made only of expansions that all come out empty, as both
  shells do; literal text joined to the expansion stays. Only
  the value rule widens: the shipped guard's name screen (`assign_name_ok`:
  shell-consumed names such as `PATH`, `IFS`, `CDPATH`, `HOME`, `TMPDIR`, and
  `BASH*`, every name bash or zsh keeps readonly, evaluates as arithmetic,
  or sets itself, and any name exported in the hook's environment) and its
  unconditional top-level placement rule still apply, and a refused name
  defers the command. An
  assignment whose value carries a quote the analyzer does not model, a glob,
  an expansion, or a `=` that zsh expands in an assignment (leading the
  value, or following a `:`) SHALL leave the variable opaque.
  *(Amended at the 2026-10-10 extension: unquoted word splitting is no longer
  reproduced; a whitespace-bearing value resolves only inside double quotes
  (D-25).)*
  *(Amended at the 2026-10-10 extension kickoff: the quoting, empty-word,
  and tab/newline readings pinned to the shipped guard; the name screen
  covers both shells' readonly and self-set names, and a zsh-expanded `=`
  makes the value opaque (Task 6.1).)*
  *(Cites: D-19, D-25; obs:885bc3c9, obs:23a619c0, obs:8d46a461; the Task 6
  review forks (Sources); brief Amendment 3 (2026-10-10).)*
- **REQ-E1.3** A `$(…)` substitution SHALL be approvable only when all of these
  hold: its inner text is a single simple command or pipeline that
  independently passes the read-only analysis; it contains no nested
  substitution, no backtick, and no parenthesis inside a quoted string; and
  every position its output reaches (directly, or through a variable assigned
  from it) is argument-independent: an operand of a verb whose approval does
  not depend on its operand values (an enumerated set comprising the trusted
  repo and plugin scripts, counting only the operands after the script path;
  `echo`; `printf` after a literal format; and `test` and `[` in any form but
  `-v`), or the value of such an assignment. Output reaching any other
  position, a script path or a `printf` format included, SHALL defer.
  *(Cites: D-11; obs:9255e1d1; the live-run prompt replay (Sources).)*
- **REQ-E1.4** A `cd <dir>` segment SHALL be approvable only when `<dir>` is a
  plain literal, absolute or relative to the modelled working directory (never
  resolved through `CDPATH`), that canonicalizes to an existing directory
  inside the session's own worktree, and the segment carries state under
  REQ-A1.12's `&&` rule; the segments after it SHALL be analysed with that
  directory as the working directory. A `cd` to any other target, a `cd` whose
  operand is not a plain literal, or a `cd` the `&&` rule does not cover SHALL
  defer the whole command. Claude Code's own gate on
  a `cd` that changes directory before a `git` call is outside any hook's
  reach, so the fleet guide and worker launch text SHALL state that a worker
  already runs in its own worktree and issues `git` without a `cd`.
  *(Cites: D-19; obs:885bc3c9, obs:01629047; research: Claude Code
  permissions doc (Sources).)*
- **REQ-E1.5** The read-only set SHALL include the timing and inspection verbs
  workers use for waits and diagnostics, each under the REQ-A1.8
  safe-invocation rule: `sleep` with a numeric operand, `ps`, `uptime`,
  `which`, `command -v`, `git check-ignore`, `git ls-remote` whose only
  operands are a configured remote name and optional ref patterns (no URL or
  path, no `--upload-pack`/`-u`), and the `--version` form of an allowlisted
  tool; the exhaustive membership is
  carried by the implementation and pinned by the suite. Every `ps` form that
  can print process environments SHALL defer: an `e` option letter in a dash
  cluster (`-e`, `-ef`, `-Ae`) or a dashless BSD flag word (`e`, `auxe`), and
  a format naming an environment field (`-o env`, `-o environ`).
  *(Amended at the 2026-10-10 extension kickoff: the `ps` environment forms
  stated.)*
  *(Cites: D-19, D-26; the live-run prompt replay (Sources).)*
- **REQ-E1.6** A read of another process's environment SHALL defer whatever
  the route: a guard-analysed operand or redirect source that names an
  `environ` file under `/proc` other than `/proc/self/environ` or
  `/proc/thread-self/environ`, or a glob that could match one; the profile
  SHALL deny the `Read` tool on `/proc/*/environ`; and no new static Bash
  allow rule SHALL name a verb that prints the content of an arbitrary path
  operand (REQ-G1.1).
  The worker's own environment stays readable, as `env` and `printenv`
  already are.
  *(Cites: D-27; brief Amendment 3 (2026-10-10).)*
- **REQ-E1.7** `export NAME=<plain literal>` SHALL be approvable as one
  state-setting segment when `NAME` is on an enumerated allowlist of names
  that steer no tool, loader, shell, or git behaviour the worker could turn
  into execution (the seed is `LC_ALL`, `LANG`, `TZ`, `NO_COLOR`,
  `FORCE_COLOR`, `CI`, `TERM`, `COLUMNS`, and `LINES`), when `NAME` also
  passes REQ-E1.2's name screen, and when the value passes REQ-E1.2's
  plain-literal rule (and, for `LC_ALL` and `LANG`, holds no `/`, so a locale
  name is never a path the worker wrote); it carries its value to later segments exactly as a
  plain assignment does. Any other name, `export` with no value or with
  several operands, `export -n`/`-p`/`-f`, a `declare -x` or `typeset -x`
  spelling, and a fish `set -x` spelling SHALL defer. Growing the allowlist
  is a spec amendment, never a runtime setting.
  *(Cites: D-24, D-32; the W63 observation (Sources).)*
  *(Extended by REQ-E1.10 (2026-11-19): one export of several step-context
  names is approvable.)*
- **REQ-E1.8** The REQ-E1.3 substitution rule SHALL also admit one writing
  inner command: `mktemp`, `mktemp -d`, or either with one literal template
  operand, as the inner command of an assignment's value (`X=$(mktemp -d)`),
  only when the scratch arm is in force, the template (if any) carries no
  `..` and canonicalizes inside the worker's scratch root (a plain literal,
  never an unresolved variable), no `-p`, `--tmpdir`, `-u`, or `--suffix`
  option is present, the inner command carries no leading variable
  assignment (`TMPDIR=/x mktemp` defers), and the session record
  names a scratch root (a bare `mktemp` creates under the process's `TMPDIR`,
  which the launcher sets to that root). Everything else in REQ-E1.3 stands:
  the variable stays opaque under REQ-E1.1, so a later use of it in a
  position whose approval depends on its value still defers.
  *(Cites: D-11, D-33; the W63 observation (Sources).)*
- **REQ-E1.9** Inside `fish -c "<inner>"` analysis, `and` and `or` as the
  first word of a segment SHALL be analysed as `&&` and `||` respectively
  (the previous segment's status gating this one), and a leading `not` as a
  transparent negation of the command that follows it; every other fish
  keyword or construct (`begin`/`end`, `switch`, `function`, `(…)`) stays
  deferred as REQ-A1.9 states, and the bounded recursion depth of REQ-B1.3
  still applies. A leading `and` or `or` with no preceding segment in the
  inner text defers.
  *(Cites: D-3, D-34; the W63 observation (Sources).)*
- **REQ-E1.10** `export` SHALL also be approvable, under every self-approval
  policy value and only under a session record naming the unit branch, the
  worktree root, and a usable audit-log home, as one state-setting segment whose every operand is
  `PLANWRIGHT_STEP_<field>=<value>`, several operands allowed, where
  `<field>` is a field of the step context (custom-steps REQ-A1.4,
  Sources), each value is a bare literal with no `$`, substitution, or
  control character that passes the step recorder's own check for its field,
  and a `WORKTREE` value is an absolute path with no `.` or `..` component
  that canonicalizes to the recorded worktree. It applies only at the
  command's top level, under REQ-F1.10's position rule. Any other name in the
  same export defers it, as REQ-E1.7 states, and so does a later segment of
  the same command that assigns or exports an exported name again. Each
  approval SHALL be written to the audit log under the arm label `own-unit`.
  *(Cites: D-37; REQ-E1.7; operator kickoff answer (2026-11-19).)*
  *(Read with REQ-F1.11 (2026-11-20): the position rule is REQ-F1.11's, so
  the export may follow a chain partner.)*
  *(Read with REQ-F1.12 (2026-11-22): a hand-timed `step-record.sh write`
  after the export defers the command.)*

## REQ-F — The self-approval policy

- **REQ-F1.1** The worker's self-approval surface SHALL be one configurable
  policy, the knob `worker_self_approval` resolved through the overlay layers
  last-value-wins (no union across layers), whose value is a space-separated
  list of additional arms drawn from `own-branch` and `scratch`. The
  `read-only` arm is always in force and comprises every pre-extension
  approval category (read-only shapes, trusted-repo-task shapes, declared
  command-step lines) plus the REQ-E shapes; the core default SHALL be the
  empty list, which reproduces the pre-extension write posture (no write
  approvals beyond the trusted-repo-task shapes). An unknown member, a
  malformed value, or a read failure SHALL resolve the whole value to the
  empty list.
  *(Cites: D-12; customization-boundary (Sources).)*
- **REQ-F1.2** The policy SHALL be evaluated by the worker guard against its own
  per-segment command classification, never by literal-prefix matching, and
  the guard SHALL remain the only self-approval mechanism: no tower,
  supervisor, or relay SHALL answer a worker's permission prompt on the
  strength of the policy.
  *(Cites: D-12, D-13; inter-orchestrator-coordination doctrine (Sources).)*
  **Superseded-by: REQ-F1.13** (2026-12-03) — the core's decision engine
  replaces the guard as the one evaluator, once it goes live.
- **REQ-F1.13** (supersedes REQ-F1.2) The policy SHALL be evaluated by the
  core's decision engine (core-rewrite REQ-D) against its own per-segment
  command classification, never by literal-prefix matching, and once live
  the engine SHALL be the only self-approval mechanism: no tower, supervisor, or relay
  SHALL answer a worker's permission prompt on the strength of the policy,
  and every prompt the engine answers SHALL be logged by the engine. The
  worker guard SHALL remain the only evaluator, exactly as REQ-F1.1 and
  REQ-F1.3 to REQ-F1.12 define, until the engine goes live in that session
  type under core-rewrite's go-live rule (its D-25); from then the engine
  evaluates the same policy and the guard runs beside it logging only until
  core-rewrite's human-directed removal (its REQ-D1.13). The engine's outcomes
  SHALL be the guard's: the `read-only` arm always, the `own-branch` and
  `scratch` arms as the knob lists them, no model in the routine approval
  path, and the deny floor (REQ-F1.9) outside every policy value.
  *(Cites: D-40; core-rewrite D-7, D-16 and REQ-I1.3; inter-orchestrator-coordination doctrine (Sources).)*
  *(Open gap: code home core-rewrite's engine fixture suite (its Task 8); held today by the guard's own suites and REQ-F1.2's entry.)*
- **REQ-F1.3** The `own-branch` arm SHALL approve, beyond the read-only set,
  writes confined to the session's own unit branch and worktree: file writers
  and in-place edits (`sed -i` whose script passes the read-only `sed` script
  check, `rm`, `mkdir`, `cp`, `mv`, `touch`, `tee`, and a write-redirect)
  under the REQ-A1.8 enumerated-flags rule (no link-creating or
  symlink-preserving flags such as `cp -l`/`-s`/`-a`/`-P`, `ln`), whose every
  target canonicalizes inside the worktree and outside the REQ-F1.6 excluded
  paths, counting a `mv` source as a target; a write to an existing file with
  more than one hard link, or any write following a link-creating segment in
  the same command, SHALL defer. Also `git add`, `git rm`, `git mv`,
  `git restore`, `git checkout -- <paths>`, and `git commit` without a
  history-rewriting flag; `git fetch` whose only operands are a configured
  remote name and optional plain ref names (any `src:dst` refspec, URL, path,
  or `--upload-pack` defers); and a `git merge` whose source is the unit's PR
  base (as the session record names it, in the `<remote>/<base>` spelling),
  only while the session is on its own unit branch and the human-gates
  `worker_base_merge` value allows it. The unit branch, worktree root, and PR
  base come from the session record (REQ-G1.8), never from the current
  checkout; a session whose record lacks them SHALL get no `own-branch`
  approvals. The guard approves no `git push`: the profile's static
  `git push origin` rule covers the unit push.
  *(Cites: D-12, D-13; obs:82bab6e3; human-gates Task 10 (Sources).)*
  *(Read with REQ-F1.10 (2026-11-19): this arm still approves no push; the
  own-unit acts sit outside every arm.)*
- **REQ-F1.4** The `scratch` arm SHALL approve writes (`mkdir`, `mktemp`, `rm`,
  `cp`, `mv`, `touch`, `tee`, and a write-redirect), under the same flag,
  `mv`-source, hard-link, and link-creation rules as REQ-F1.3, whose every
  target canonicalizes inside the session's own scratch root as the session
  record names it (REQ-G1.2, REQ-G1.8); a literal `$TMPDIR` or `${TMPDIR}`
  SHALL resolve to that recorded root and to nothing else. It SHALL NOT
  approve executing or sourcing anything located there.
  *(Cites: D-14; obs:1f1141ec, obs:65c35236.)*
- **REQ-F1.5** The floor SHALL be outside every policy value: the guard SHALL
  NOT approve a PR merge, a ready flip or its undo, a force-push, `--amend`,
  rebase, squash, reset of a branch, any `git push`, a write-classified segment
  (writer verb, in-place edit, or write-redirect) whose target canonicalizes
  outside the worktree, the scratch root, and `/dev/null`, a write to a
  REQ-F1.6 excluded path, a `gh` write, or anything a `Bash(…)` rule of the
  profile's `deny` block matches. Git's own writes to its object store and
  index during an approved `git` subcommand are not write-classified segments.
  Evaluating the floor SHALL precede evaluating the policy. The floor bounds
  the guard's approvals only: the profile's static allow rules (which already
  admit `gh pr create`, `gh pr ready`, `git commit` including a permitted
  `--amend`, and `git push origin`), its `deny` block, and `policy-guard.sh`
  (the human-gates deny-emitting hook, which keeps running beside the guard)
  govern independently of it.
  *(Cites: D-13; the operator's live-run delegation (Sources).)*
  **Superseded-by: REQ-F1.9** (2026-11-19) — the floor keeps every act it
  names but the own-unit acts of REQ-F1.10.
- **REQ-F1.6** The `own-branch` arm SHALL exclude, and the floor SHALL refuse,
  writes to paths a tool runs or reads as trust input without a further
  prompt: the worktree's `.git` entry, the configured git hooks directory,
  `.claude/`, and tool configuration that executes commands (`mise.toml`,
  `mise.local.toml`, `.mise/`, `lefthook.yml`). The worker profile SHALL add
  `Write`/`Edit` deny rules for the same paths, so the `Write` and `Edit`
  tools cannot reach what the guard refuses. Running an edited repo
  `scripts/`/`tests/` file stays approvable (the trusted-checkout residual).
  *(Cites: D-22; kickoff Amendment 2 decision (2026-10-05).)*
  **Superseded-by: REQ-F1.7** (2026-11-10) — the hooks-directory file-tool
  rows no longer reach every directory of that name.
- **REQ-F1.7** (supersedes REQ-F1.6) The `own-branch` arm SHALL exclude, and
  the floor SHALL refuse, writes to paths a tool runs or reads as trust input
  without a further prompt: the worktree's `.git` entry, the configured git
  hooks directory, `.claude/`, and tool configuration that executes commands
  (`mise.toml`, `mise.local.toml`, `.mise/`, `lefthook.yml`). The worker
  profile SHALL add `Write`/`Edit` deny rules for the same paths, so the
  `Write` and `Edit` tools cannot reach what the guard refuses. For the hooks
  directory the file-tool protection SHALL cover exactly the directories git
  runs hooks from in the worker's worktree (the resolved `core.hooksPath`, or
  the default, and the worktree root's tracked `githooks/` and `.githooks/`),
  never a directory that merely shares the name deeper in the tree (a test
  fixture directory such as `test/githooks/` or `src/githooks/` stays
  editable). The narrowing SHALL be made by a profile path rule anchored to
  the working directory when the permission matcher can express one, and
  otherwise by a worker-tier file-tool hook that resolves the same
  directories; either way a protected directory is refused at least as
  strongly as before, and the old any-depth rows leave the profile only once
  that cover is in place and tested. A static profile rule cannot name a
  repository's resolved `core.hooksPath` when it is not one of the two root
  names, so that directory SHALL be covered for the file tools by the
  worker-tier hook in every case (an anchored rule for the two root names
  does not replace it), and the hook SHALL fail closed on an error or an
  unparsable payload. Running an edited repo `scripts/`/`tests/`
  file stays approvable (the trusted-checkout residual).
  *(Cites: D-22, D-29; kickoff Amendment 2 decision (2026-10-05);
  drafting-session decision (2026-11-10).)*
  *(Extended by REQ-F1.8 (2026-11-10): a hooks-edit lease lifts the
  hooks-directory and `lefthook.yml` protection for one named worker.)*

- **REQ-F1.8** The protection REQ-F1.7 gives the git hooks directories and
  `lefthook.yml` SHALL lift, for the `Write` and `Edit` tools and the
  `own-branch` writers, only for the one worker a hooks-edit lease names
  (mission-control D-57), only inside that worker's own worktree, and only
  for the directories git runs hooks from there and that worktree's
  `lefthook.yml`, while the lease is open. The `.git` entry, `.claude/`, the
  mise configuration and every other path REQ-F1.7 protects stay refused;
  the lease never covers another worktree and never lifts a `Bash(…)` row of
  the `deny` block (REQ-A1.19). The worker-tier file-tool hook reads the
  lease through the shared reader and treats an expired, closed, missing or
  unreadable lease as none, so with no lease every protected path is
  refused exactly as REQ-F1.7 states, and the hook fails closed on an error
  or an unparsable payload. The hooks-directory and `lefthook.yml` rows are
  removed from the static profile in the same change that makes the hook
  cover them (REQ-A1.19), each shown refused by the hook alone before the
  rows leave.
  *(Cites: D-35, D-29; REQ-F1.7; mission-control D-57 (Sources); the W69
  observation (Sources).)*
- **REQ-F1.9** (supersedes REQ-F1.5) The floor SHALL be outside every policy
  value: the guard SHALL NOT approve a PR merge, a ready flip or its undo, a
  force-push, `--amend`, rebase, squash, reset of a branch, any `git push`
  but REQ-F1.10's own-unit push, a write-classified segment (writer verb,
  in-place edit, or write-redirect) whose target canonicalizes outside the
  worktree, the scratch root, and `/dev/null`, a write to a REQ-F1.7
  excluded path, a `gh` write but REQ-F1.10's own-unit body edit, or
  anything a `Bash(…)` rule of the profile's `deny` block matches, the
  own-unit acts included. Git's own writes to its object store and index
  during an approved `git` subcommand are not write-classified segments.
  Evaluating the floor SHALL precede evaluating the policy and the own-unit
  acts. The floor bounds the guard's approvals only: the profile's static
  allow rules (which already admit `gh pr create`, `gh pr ready`,
  `git commit` including a permitted `--amend`, and `git push origin`), its
  `deny` block, and `policy-guard.sh` (the human-gates deny-emitting hook,
  which keeps running beside the guard and refuses a push into the protected
  set) govern independently of it.
  *(Cites: D-13, D-37; the operator's live-run delegation (Sources);
  operator kickoff answers (2026-11-19).)*
  *(Read with REQ-F1.11 (2026-11-20): the own-unit acts are REQ-F1.11's,
  which keeps REQ-F1.10's acts unchanged.)*
  *(Read with REQ-F1.12 (2026-11-22): a hand-timed step record write is
  outside every policy value too.)*
- **REQ-F1.10** The guard SHALL approve the own-unit acts below under every
  self-approval policy value, the empty list included, and only when all of
  these hold: the session record names the unit branch, the worktree root,
  and a usable audit-log home (REQ-G1.8, REQ-H1.4); the payload's working
  directory canonicalizes inside the recorded worktree with no `.git` entry
  between it and the worktree root (a nested repository defers), decided
  without running `git` there; the act is a top-level segment of the command,
  never inside a substitution, a `fish -c` string, a subshell, a loop, a
  pipeline, a background job, or an `if` or `case` body, and never after
  `||`; it carries no redirect, prefix, or leading assignment; every word but
  the body file is a bare literal as written; and every other segment of the
  command is one the guard approves on its own (a `cd` into the recorded
  worktree, a read-only segment, a REQ-E1.10 export, an installed step
  script). The acts are exactly:
  - `git push origin <unit>` or `git push origin <unit>:<unit>`, where
    `<unit>` is the recorded unit branch, with no flag (`-u`, every force
    spelling, and `--delete` included), no `+` refspec, and no other remote
    or ref; a push the profile's `deny` block refuses (a recorded unit of
    `main`, `master`, or a spec branch) gets no approval, and
    `policy-guard.sh` refuses a push into the human-gates protected set
    independently, so the guard reads no protected set itself;
  - `gh pr edit <n> --body-file <file>` with `--body-file` and `<file>` as two
    words and no other flag, where `<n>` is a decimal integer, `<file>` is an
    absolute path as written or as resolved from a tracked plain assignment
    or the recorded `$TMPDIR`, naming a regular file, not a symlink, that
    canonicalizes inside the recorded scratch root, and `<n>` is a pull
    request that one read from GitHub, bounded at 15 seconds, reports open,
    not from a fork, and with the recorded unit branch as its head; the read
    runs in the payload's working directory and the hook's own environment,
    which the approved command cannot change (it carries no prefix,
    assignment, or export of another name), so it resolves the repository
    the edit will; a timeout, an error, or any other answer defers.

  The check matches the branch, not the worker: a launch or relaunch onto an
  existing pull request's worktree SHALL record that pull request's head
  branch as the unit branch, so a respawned worker on the same branch passes
  and no other does. Each approval SHALL be written to the audit log
  (REQ-H1.4) under the arm label `own-unit`. The `own-branch` and `scratch`
  arms gain nothing from this requirement.
  *(Cites: D-37; REQ-F1.9; operator kickoff answers (2026-11-19).)*
  **Superseded-by: REQ-F1.11** (2026-11-20) — the acts are unchanged; a
  `git add`, a commit and a gate task may now share their command.
- **REQ-F1.11** (supersedes REQ-F1.10) The guard SHALL approve the own-unit
  acts below under every self-approval policy value, the empty list included,
  and only when all of these hold: the session record names the unit branch,
  the worktree root, and a usable audit-log home (REQ-G1.8, REQ-H1.4); the
  payload's working directory canonicalizes inside the recorded worktree with
  no `.git` entry between it and the worktree root (a nested repository
  defers), decided without running `git` there; the act is a top-level
  segment of the command, never inside a substitution, a `fish -c` string, a
  subshell, a loop, a pipeline, a background job, or an `if` or `case` body,
  and never after `||`; it carries no redirect, prefix, or leading
  assignment; every word but the body file is a bare literal as written; and
  every other segment of the command is one the guard approves on its own and
  is one of: a `cd` into the recorded worktree, a read-only segment, a
  REQ-E1.10 export, an installed step script, or a chain partner. The acts
  are exactly:
  - `git push origin <unit>` or `git push origin <unit>:<unit>`, where
    `<unit>` is the recorded unit branch, with no flag (`-u`, every force
    spelling, and `--delete` included), no `+` refspec, and no other remote
    or ref; a push the profile's `deny` block refuses (a recorded unit of
    `main`, `master`, or a spec branch) gets no approval, and
    `policy-guard.sh` refuses a push into the human-gates protected set
    independently, so the guard reads no protected set itself;
  - `gh pr edit <n> --body-file <file>` with `--body-file` and `<file>` as two
    words and no other flag, where `<n>` is a decimal integer, `<file>` is an
    absolute path as written or as resolved from a tracked plain assignment
    or the recorded `$TMPDIR`, naming a regular file, not a symlink, that
    canonicalizes inside the recorded scratch root, and `<n>` is a pull
    request that one read from GitHub, bounded at 15 seconds, reports open,
    not from a fork, and with the recorded unit branch as its head; the read
    runs in the payload's working directory and the hook's own environment,
    which the approved command cannot change (it carries no prefix,
    assignment, or export of another name), so it resolves the repository
    the edit will; a timeout, an error, or any other answer defers.

  A chain partner is exactly one of: a `git add` or `git commit` that the
  policy in force approves on its own (the `own-branch` arm's shapes and its
  unit-branch check, REQ-F1.3), so under a policy without that arm the
  command defers; or a trusted repository task the guard approves on its own
  under every policy (a `mise run` task, `lefthook run`, `bats`, a
  repository `tests/*.sh` or `scripts/*.sh` run directly or through `bash`
  or `sh`, a declared check command (REQ-A1.18), or a declared command-step
  line). Every chain partner SHALL sit before the first own-unit act at the
  command's top level, and every operator from the first chain partner to
  that act SHALL be `&&` (no `;`, line break, `||`, or `&` between them), so
  the act runs only when every partner succeeded; a partner after an act
  defers the command. No other write or `git` act shares a command with an
  own-unit act: a file writer, an in-place edit, or a write-redirect of
  either arm, a spec-root write, `git rm`, `git mv`, `git restore`,
  `git checkout`, `git fetch`, `git merge`, and a plugin script other than
  an installed step script each defer it. A `git add` or `git commit`
  partner adds its `own-branch` label to the approval's audit line
  (`own-branch,own-unit`); a trusted-task partner adds none, so the line
  reads `own-unit`.

  The check matches the branch, not the worker: a launch or relaunch onto an
  existing pull request's worktree SHALL record that pull request's head
  branch as the unit branch, so a respawned worker on the same branch passes
  and no other does. Each act's approval SHALL be written to the audit log
  (REQ-H1.4) under the arm label `own-unit`. The `own-branch` and `scratch`
  arms gain nothing from this requirement.
  *(Cites: D-37, D-38; REQ-F1.9; operator kickoff answers (2026-11-19,
  2026-11-20).)*
  *(Read with REQ-F1.12 (2026-11-22): an installed step script is a
  companion segment only when REQ-F1.12 lets it pass on its own.)*
- **REQ-F1.12** The guard SHALL NOT approve a `step-record.sh` `write`
  that sets a step's times by hand, under every self-approval policy value:
  every `write` but a `--completion` write (one carrying `--completion` as
  a word; a step, re-fire, or full-suite write gives `--start`), and any
  `write` carrying a word that is `--start` or `--end` or begins `--start=`
  or `--end=`. The defer holds however the call is spelled: alone, behind a
  step-context prefix, after a REQ-E1.10 export, or as a companion segment
  of an own-unit act (REQ-F1.11), so the whole command defers. The guard
  reads a call as the script path, at most one `--worktree <dir>` given as
  two words, then the verb; any other leading word, a `--worktree=<dir>`
  spelling, and a word anywhere in the call whose value the guard cannot
  resolve to a literal (an unresolved `$`, a substitution, or a glob) defer
  it. Every other installed step-script call SHALL pass only on the recorded
  worktree's step cache: its `--worktree` is absent, with the payload's
  working directory inside the recorded worktree and no `.git` entry between
  them (decided as REQ-F1.11 decides it), or a plain literal absolute path
  that canonicalizes to the recorded worktree; and a step-context
  `WORKTREE` value it runs under, by prefix or export, names the recorded
  worktree. Another worktree, and a session record naming no worktree, defer
  it. On that cache these pass, and every other verb defers:
  - of `step-record.sh`: a `--completion` write, a `supersede` carrying
    `--source` (the script checks the source against the session's own
    events), `render`, `list`, `lookup`, `heads`, `untrue`, `fingerprint`,
    `new-run`, `regenerate`, and `status`;
  - of `step-run.sh`: `resolve`, `audit`, `command`, `begin`, `end`,
    `resume`, and `refire`, whose records the script times itself;
  - `step-record.sh excerpt <file>`, which reads no cache, only for a file
    that canonicalizes inside the recorded worktree or the recorded scratch
    root.

  `step-record.sh args-digest`, which reads no worktree or file, is the one
  exception to the own-cache rule: it passes as it does today.

  A command step's own record, written inside `step-run.sh`, is not a
  command the guard sees and is unaffected.
  *(Cites: D-39; REQ-F1.9, REQ-F1.11, REQ-A1.14; the hand-timed step record
  report (Sources); operator kickoff answers (2026-11-22).)*

## REQ-G — Profiles, delivery, and the unattended contract

- **REQ-G1.1** `config/worker-settings.json` SHALL ship a static read-only
  allow set scoped to the worker profile, covering `ls`, `stat`, and
  the read-only `git` subcommands Task 12 enumerates, so an adopter needs no
  user-scope allow rule. Because a static rule bypasses the guard's argument
  screens, no new rule SHALL name a verb that prints the content of an
  arbitrary path operand (`cat`, `grep`, `head`, `tail`, `cut`, `diff`, `jq`:
  each would read another process's environment, REQ-E1.6), nor a verb or
  subcommand that has a file-writing or
  program-running form (for `git`: no `log`, `show`, `diff`, or other
  diff-family subcommand, which take `--output`; no `grep`, which takes
  `-O`; no `cat-file`, which takes `--textconv`): the set SHALL NOT include
  `awk`, `find`, `xargs`, `sed` in any form (`w` and `e` write and execute
  even under `-n`), `sort` (`-o`, `--compress-program`), or `uniq` (a second
  operand is an output file). The guard approves the safe forms of `sed`,
  `sort`, `uniq`, `find`, and the `git` subcommands through its screens;
  `awk` and `xargs` defer there too (REQ-A1.13). Every rule SHALL pass the
  permission-matcher fixture table, and the matcher test SHALL fail on an
  allow rule with no fixture row.
  *(Amended at kickoff 2026-10-05: `sed -n`, `sort`, and `uniq` dropped.)*
  *(Amended at the 2026-10-10 extension kickoff: the seven content-printing
  verbs dropped (D-27).)*
  *(Amended at the 2026-11-02 delta kickoff: `wc` dropped, since
  `wc --files0-from` reads a file of path names and echoes them, which
  prints that file's content (D-28).)*
  *(Cites: D-15, D-27, D-28; the dotfiles stopgap (Sources); obs:65c35236.)*
- **REQ-G1.2** The worker launcher SHALL create a per-worker scratch root
  owned by the worker, export it as the worker's `TMPDIR`, and record it in
  the session record (REQ-G1.8); the guard SHALL treat no other directory as
  scratch. The root SHALL survive a `recover` or relaunch of the same worker
  and be removed only by the worker's final stop or reap.
  *(Cites: D-14; obs:1f1141ec.)*
- **REQ-G1.3** The fleet guide SHALL state that a worker reads its permission
  profile and the policy's launch-time inputs at session start, so a change
  reaches a running worker only by relaunch. The stream-json supervisor's
  existing `recover` path already resumes a stopped worker's persisted session
  with the installed profile passed explicitly (a resumed session does not
  restore `--settings`); the supervisor SHALL add a `relaunch` verb for a live
  worker that performs a graceful `stop` then `recover`, refusing while the
  worker holds a lock the stop would release, re-resolving the session record
  (REQ-G1.8) from current config and keeping the scratch root.
  *(Cites: D-16; the live-run report (Sources); research: Claude Code
  sessions doc (Sources).)*
- **REQ-G1.4** The doctrine SHALL state what unattended mode means for
  permission prompts: a prompt outside the self-approval policy and outside
  any operator-written standing decision is parked as a decision-queue item
  for the operator, never answered by a tower's or supervisor's judgment, and
  the configured policy is the only self-approval surface (a standing decision
  is the operator's own answer recorded in advance, not a self-approval).
  *(Cites: D-9, D-12; inter-orchestrator-coordination doctrine (Sources).)*
- **REQ-G1.5** The meta-tower SHALL run the selected spec's single-spec step
  (its per-spec lock, freshness gate, dispatch record, and worker launch)
  itself, under its own tower profile, rather than launching a subordinate
  tower session through the worker backend; the step's mechanical part SHALL
  be a plugin script the orchestration doctrine tells the meta-tower to call,
  so CI can test it. This reverses orchestration-fleet REQ-D1.1 and D-6's
  subordinate-tower clause (D-17 records the reconciliation).
  *(Cites: D-17; work-placement doctrine (Sources); orchestration-fleet D-6
  (Sources).)*
- **REQ-G1.6** The worker profile SHALL allow the first-push spelling
  `git push -u origin <branch>` under the same `deny` floor as
  `git push origin`.
  *(Cites: D-15; obs:33812f90.)*
- **REQ-G1.7** The profile's `_about` text SHALL describe every approval
  category the worker guard applies (read-only shapes, trusted-repo-task
  shapes, declared command-step lines, and each policy arm) and the floor.
  *(Cites: D-12; obs:62411beb.)*
- **REQ-G1.8** The worker launcher SHALL resolve, once at launch, the
  self-approval policy, the unit branch, the worktree root, the unit's PR
  base, the scratch root, the audit-log home (REQ-H1.4), and the human-gates
  `worker_base_merge` value, and write them to a session record outside the
  worktree and the scratch root; the guard SHALL read these inputs only from
  that record, never from live config or the current checkout. The worker
  profile SHALL add `Write`/`Edit` deny rules for the session record's
  location and the overlay config files the policy resolves through. A policy
  change reaches a worker only through relaunch (REQ-G1.3).
  *(Cites: D-23; kickoff Amendment 2 decision (2026-10-05).)*
  *(Read with REQ-F1.10 (2026-11-19): a relaunch onto a pull request records
  its head branch as the unit branch, and the own-unit body edit's GitHub
  read is the one live input beside the record.)*

## REQ-H — Source fixes and verified premises

- **REQ-H1.1** A plugin script that takes a value a worker would otherwise
  fetch by command substitution SHALL resolve that value itself when the
  argument is omitted; `step-record.sh`'s `--head` is the observed instance.
  *(Cites: D-11; the live-run report (Sources).)*
- **REQ-H1.2** The permission-matcher model doc, its re-implementation, and the
  worker profile's `_about` SHALL state the documented behaviour that `deny`
  and `ask` rules apply to a command nested in a command substitution, a
  subshell, or a control-flow body, closing the model boundary that assumed
  otherwise, with a fixture row per nesting form.
  *(Cites: D-10; obs:aed9ca33; research: Claude Code permissions doc
  (Sources).)*
- **REQ-H1.3** The adversarial suite SHALL include a sanitized regression
  corpus drawn from real worker prompts, asserting that every row in an
  in-policy class approves under the arm it belongs to, that every floor row
  defers under every policy value, and that every row the policy does not
  cover defers.
  *(Cites: D-20; the live-run prompt replay (Sources).)*
- **REQ-H1.4** Every `allow` the hook emits SHALL append one line, with a
  single append write, to a per-session, append-only audit log in the
  audit-log home the session record names (under the fleet state home): the
  time, the session, the arm or approval category that approved it, and a
  hash of the command, never the command text. The hook only appends; the
  launcher or the worker's final stop prunes logs beyond the retention bound
  the options reference states. A failure to write the line SHALL NOT turn an
  approval into a block or a partial decision; when the record names no
  usable log home, the `own-branch` and `scratch` arms SHALL be disabled for
  the session (read-only approvals proceed unlogged), so no write approval
  goes untraced.
  *(Cites: D-21; obs:9255e1d1; drafting-session decision (2026-10-05).)*

## Changelog

- 2026-11-10 — Delta drafted (Draft content inside the Ready bundle; the
  `/spec-kickoff` delta re-walkthrough is the sign-off path), meaning-class.
  Narrows the hooks-directory file-tool deny to the real hooks path (REQ-F1.7
  supersedes REQ-F1.6; REQ-A1.15 supersedes REQ-A1.11; D-29), and admits six
  worker command shapes that still prompted: `nice -n <n>` (REQ-A1.16
  supersedes REQ-A1.13; D-30), `gitleaks detect` and `gh release view`
  (REQ-A1.17; D-31), an allowlisted `export` (REQ-E1.7; D-32), `mktemp`
  inside an assignment's substitution (REQ-E1.8; D-33), and fish
  `and`/`or`/`not` (REQ-E1.9; D-34). Tasks 16 to 18.

- 2026-11-03 — Expression-only fix from Task 12's convergence review: the
  REQ-A1.11 and REQ-C1.1 test-spec entries name the `Read` rule REQ-E1.6
  adds beside the `Write`/`Edit` path rules, as Task 12's deliverables and
  REQ-E1.6 already require.
- 2026-11-02 — Delta kickoff via `/spec-kickoff` (brief Amendment 4),
  meaning-class. D-28 drops `wc` from the static allow set: its
  `--files0-from` form echoes a file's NUL-separated content as path names
  in its output and errors, so it prints an arbitrary file's content, which
  REQ-G1.1 forbids. REQ-G1.1's covered list and citations follow; D-15 and
  D-27 point to D-28. Found by Task 12's convergence review.
- 2026-10-10 — Delta kickoff via `/spec-kickoff` (brief Amendment 3),
  meaning-class. The walk names the newline beside `;` and `||` in
  REQ-A1.12 and D-24 (the merged guard and its suite already carry it).
  The sign-off lens pass pins the readings the merged guard already takes:
  REQ-A1.12 defines "runs unconditionally", narrows "cannot fail" to
  substitution-free values, and states the `cd` chain rule; REQ-E1.1 counts
  REQ-E1.2's unresolved use; REQ-E1.2 pins quoting, empty-word, and
  tab/newline readings and widens the name-screen statement to both shells'
  readonly and self-set names. REQ-E1.5 and D-26 state the `ps` environment
  forms. Two gaps in the merged guard are found and given Task 6.1 (Task 7
  now depends on it): zsh special names the name screen misses and the `=`
  zsh expands in an assignment value, and reads of other processes'
  environments under `/proc`. Mints REQ-E1.6 and D-27 for that boundary;
  REQ-G1.1, D-15, and Task 12 drop the seven content-printing verbs from the
  static set and add a `Read` deny rule. Task 6's text is aligned with what
  it shipped. Test-spec entries for REQ-A1.12, REQ-E1.2, REQ-E1.5, REQ-G1.1
  gain discriminating fixtures; REQ-E1.6 gets its entry. D-26's source claim
  is narrowed to the cited pages.

- 2026-10-10 — Bundle extended via `/spec-draft` to match three operator
  decisions taken while Task 6's PR (#637) was in review, which the merged
  guard already implements. Reopen cycle: stored Ready→Draft on all four
  headers, although the bundle derives Active (Task 8 in progress), because
  the content-anchor gate refuses an unanchored edit to a signed bundle and
  a v2 bundle has no valid park form; the `/spec-kickoff` delta
  re-walkthrough flips it back and re-anchors before this branch merges, so
  main and Task 8 never see the Draft status. REQ-A1.12 and REQ-E1.2 are amended in place rather
  than superseded, an operator choice at this drafting session (2026-10-10)
  that keeps the guard suite's fixture labels and the task citations valid;
  the kickoff classifies both as meaning-class. REQ-A1.12 widens: a plain
  assignment also carries across `;` and `||` (D-24). REQ-E1.2 narrows: a
  whitespace-bearing value resolves only inside double quotes (D-25). The
  REQ-E1.5 test-spec entry now pins every `ps` form carrying `-e` as
  deferring (D-26); the REQ text, whose membership the implementation
  carries, is unchanged beyond the citation. Mints D-24, D-25, D-26; D-19
  carries an amendment note. No task block changes.

- 2026-10-05 — Bundle extended via `/spec-draft` (reopen cycle: stored
  Ready→Draft on all four headers; the scoped kickoff of the delta flips it
  back). Adds REQ groups E (expansion and compound-shape coverage), F (the
  self-approval policy), G (profiles, delivery, the unattended contract), and H
  (source fixes and verified premises); supersedes REQ-A1.3 (by REQ-A1.11),
  REQ-A1.4 (by REQ-A1.12), REQ-A1.6 (by REQ-A1.13), and REQ-B1.7 (by REQ-B1.8);
  supersedes D-2 (by D-10) and D-8 (by D-12); scope amended in place to match.
  Drafting-session decisions: fold the whole amendment here rather than split
  it by owning bundle; core ships the read-only arm only; standing-decision
  segment matching deferred behind the settle-delivery fix; the meta-tower
  dispatches directly; the live unexpanded-operand false-allow travels as this
  delta's first task rather than an urgent flight; the tower command guard
  carries the expansion rule too (REQ-E1.1); the deferred audit log is lifted
  (REQ-H1.4). Removes the `tasks.md` Deferred entries for the allowlist knob
  and the runtime audit log (lifted by D-12 and D-21).
- 2026-10-05 — Delta kickoff via `/spec-kickoff` (brief Amendment 2).
  Operator decisions: the floor bounds only the guard; the static allow set
  drops `sed -n`, `sort`, and `uniq`; the guard-editing tasks are serialized;
  the `test -v`/`[ -v`/`printf -v` false-allow live in both shipped guards
  folds into Task 4; own-branch writes to execution-bearing config paths are
  refused in both the guard and the profile (REQ-F1.6, D-22); the guard reads
  its policy and identity only from a launcher-written session record
  (REQ-G1.8, D-23); the meta step becomes a tested script. Mints REQ-A1.14
  (supersedes REQ-A1.10), REQ-F1.6, REQ-G1.8, D-22, D-23. The sign-off lens
  pass's grounded fixes tighten REQ-A1.11, A1.12, A1.13, B1.8, E1.1–E1.5,
  F1.1, F1.3–F1.5, G1.1–G1.5, and H1.4 in place (the brief's Amendment 2 lens
  table lists each); D-3 and D-1 carry amendment notes.

- 2026-07-18 — Delta re-walkthrough (panel-review pass, gemini backend);
  pre-merge meaning-class amendment on the Ready spec PR. REQ-A1.4 and REQ-A1.9
  add explicit here-document / here-string (`<<`/`<<-`/`<<<`) deferral (M1);
  REQ-B1.7 reworded to drop the target-script content-inspection implication and
  affirm the hook decides from the command string + path metadata only, with a
  hook-script start failure failing safe structurally (M3); REQ-A1.6 clarifies
  `awk` defers wholesale (not in the A1.5 allowlist) (M4). test-spec REQ-A1.9 and
  REQ-B1.7 updated to match. A gemini-flagged TOCTOU symlink-swap concern on
  REQ-A1.10 was considered and declined as non-applicable to the single-agent
  trusted-checkout threat model (no concurrent adversary; R1 already accepts
  worker-run code).
- 2026-07-18 — Kickoff sign-off via `/spec-kickoff` (Draft→Ready). Walkthrough
  and sign-off lens pass hardened the command-analysis contract: REQ-A1.5 became
  an explicit enumerated allowlist (sed/git flag guards); REQ-A1.6 gained the
  command-runner / writer-coreutil / write-escape defer set; REQ-A1.4 pinned
  file-write vs fd-dup redirects; REQ-B1.1 added the inert-data analysis clause;
  and four new requirements closed the false-allow vectors the lens pass found —
  REQ-A1.8 (safe-invocation / unknown-flag-defers), REQ-A1.9
  (grammar-conservative deferral: env-prefixes, path-prefixed verbs, fish
  bare-paren, redirect tokenization), REQ-A1.10 (script/bats path containment),
  and REQ-B1.7 (fail-closed emission contract). REQ-B1.6 gained a deny-precedence
  collision case; test-spec fixtures and Task 1 (2d→3–4d) updated to match. All
  meaning-class, human-classified at sign-off. Pre-merge expression-only fix on
  the spec PR: test-spec REQ entries grouped under `## REQ-<group>` headings
  (`lint:md` MD001) and brief trailing blank lines removed (MD012) — no REQ
  meaning or coverage changed; anchor recomputed.
- 2026-07-18 — Bundle drafted at Status Draft via `/spec-draft`, building on
  fleet-autonomy (Ready) as a new spec rather than an amendment. Four
  drafting-session decisions shaped scope: include the literal-path root-cause
  cleanup (REQ-D); scope `fleet-state-home-unresolved` out and leave it
  unconsumed; use `jq` with degrade-to-defer for JSON extraction (D-4);
  reconcile with fleet-autonomy REQ-E1.4/D-19 in place by citation rather than
  cross-bundle supersession (D-6).

- 2026-11-10 — Second delta drafted (Draft content inside the Ready bundle; the
  `/spec-kickoff` delta re-walkthrough is the sign-off path), meaning-class.
  A leased edit of the hooks directories and `lefthook.yml` for one named
  worker (REQ-F1.8; REQ-A1.19 supersedes REQ-A1.15, the static profile's
  hooks file-tool rows moving to the hook; D-35), so a unit that must build a
  hook can be authorized without weakening the floor otherwise; and
  repository-declared check commands approved with their per-run arguments
  within a declared shape (REQ-A1.18; D-36). Tasks 19 and 20. The githooks
  narrowing itself is REQ-F1.7's and is not redone.
- 2026-11-19 — Delta re-walkthrough via `/spec-kickoff` (brief Amendment 7),
  meaning-class: the guard pre-approves a worker's own push and its own pull
  request's body edit under every policy value (REQ-F1.9 supersedes
  REQ-F1.5; REQ-F1.10; D-37) and an export of the step-context names
  (REQ-E1.10). Task 21.
- 2026-11-20 — Delta re-walkthrough via `/spec-kickoff` (brief Amendment 8),
  meaning-class: an own-unit act may share its command with a `git add` or
  `git commit` the policy approves alone and with a trusted repository task,
  joined by `&&` before the act (REQ-F1.11 supersedes REQ-F1.10; D-38).
  Task 22.
- 2026-11-22 — Delta re-walkthrough via `/spec-kickoff` (brief Amendment 9),
  meaning-class: the guard defers every step record write that sets a
  step's times by hand, and lets every other step-script call pass only on
  the worker's own worktree (REQ-F1.12; D-39). Task 23.
- 2026-12-03 — Amendment walk via `/spec-kickoff` (brief Amendment 10),
  meaning-class: core-rewrite's REQ-D replaces this bundle's guard
  mechanism and its outcomes are kept; the engine becomes the one evaluator
  of the policy once it goes live (REQ-F1.13 supersedes REQ-F1.2;
  D-40). No task block changes.
- 2026-12-26 — Amendment 11 (`/spec-kickoff`; the brief's entry of that name
  holds the class and the record): the option `full_suite_command`, off
  by default, from which the launcher writes the declaration that lets a
  repository's workers start its one named suite command (REQ-A1.20; D-41).
  Task 24.

## Sources

- **The worker-permission-ergonomics seed brief** — the invocation's framing
  document: the problem statement, the grounded permission facts, the validated
  prototype pointer, and the shipped-hook constraints (POSIX sh; new spec, not
  a fleet-autonomy amendment).
- **The validated prototype** — `worker-pre-tool-use.py` (python3, reference
  only) plus `worker-settings-hook.json` and a 30-case adversarial test suite,
  validated 2026-07-18 by carrying a full instruction-headroom Task-1 run
  (edit + verify + CI + polish + push + PR #232) with zero false-allows across
  ~30 adversarial cases and the live run; a quote-aware operator splitter fixed
  a real false-allow (`echo ok; rm -rf x`).
- **The grounded permission facts** (claude-code-guide, Claude Code docs
  v2.1.x): `permissions.deny` is enforced in every mode; `auto` mode is a
  server-hosted LLM classifier; a `PreToolUse` hook returning
  `permissionDecision: allow` skips the prompt, sees the full expanded command
  string, is deterministic, and cannot override `deny`/`ask`.
  *(Corrected 2026-10-05: the hook sees the raw, unexpanded command, measured
  on the CLI (D-10, obs:9c1cf997); the deny outcome is asserted by REQ-A1.11.)*
- **fleet-autonomy REQ-E1.4, D-18, D-19** — the no-LLM-daemon-mechanics floor
  (D-18/REQ-G1.2), the `auto`-mode rejection (D-19/REQ-E1.4), and the
  static-allowlist-as-permission-channel posture this spec reconciles with in
  place (D-6). The deterministic, same-channel, human-reviewed hook honors
  D-19's actual intent (no LLM in the approval path) and is not the `auto` mode
  REQ-E1.4 ruled out.
- **fleet-autonomy `tasks-pr-sync.sh`** — the shipped `#!/bin/sh` PostToolUse
  hook that already extracts hook-stdin JSON with `jq` and no-ops cleanly when
  `jq` is absent: the precedent for D-4's jq-with-degradation choice.
- **bootstrap REQ-K1.5** — planwright's validator, hooks, and scripts run on a
  portable POSIX/bash runtime with no dependency on fish, mise, tmux, or
  Ansible.
- **bootstrap REQ-I1.2** — planwright never edits a user's `settings.json`; the
  worker-settings profile is merged or referenced by the human.
- **security-posture** — framework-script security bar (never execute untrusted
  input, echo discipline, stay auditable, gated by the quality guards).
- **customization-boundary** — the capability-vs-style rule applied in D-8:
  the fixed conservative allowlist is core policy; an operator-configurable
  extension knob stays deferred until drain-loop evidence shows it generalizes.
  *(2026-10-05: the evidence arrived; D-12 graduates the knob as the
  self-approval policy, opt-in with a behaviour-preserving default.)*
- **obs:cf529bca** — `tmux-worker-prompt-flood`: the core problem observation
  (consumed by this bundle).
- **obs:344dd129** — `execute-task-literal-script-paths`: the root-cause
  literal-path observation framing REQ-D (consumed by this bundle).
- **`fleet-state-home-unresolved`** (observation, uid b085ac53) — considered as
  a seed and scoped out as orthogonal fleet-governance robustness; left
  **unconsumed** so it stays live for a future fleet-autonomy fix.
- **The 2026-10-05 extension seed** — the `/spec-draft` invocation: the
  compound-shape gaps, the branch-scoped standing decision, the subordinate
  tower's profile, and the three live-run reports from an
  `/orchestrate --fleet --unattended` run (2026-10-03/04), including the
  stream-json worker that stalled about 80 minutes on a `step-record.sh` call
  carrying a command substitution.
- **Pinned altitude seed claims (2026-10-05)** — two explicit statements about
  the deliverable's nature, reconciled by D-9: the operator's "Wasn't this
  supposed to be unattended?", and the request to "state plainly what
  unattended mode means today, then define the self-approval surface as one
  configurable standing policy instead of a live delegation to the tower".
- **The operator's live-run delegation (2026-10-03)** — "if I have to approve
  execution writes for spec tasks this is pointless": every worker action
  confined to its own unit branch and worktree delegated live, keeping the
  floor (PR merge, the ready flip, force-push, amend, rebase, pushes to main or
  any other branch, writes outside the worktree). The shape REQ-F encodes.
- **The live-run report** — the operator's account of the same run: two
  parallel workers each running a nine-reviewer polish produced a stream of
  mostly read-only prompts; a tower-side filter auto-answering them was
  refused by the harness classifier as a bypass; settings load at session
  start, so a fix never reached the running workers; a local edit of the
  installed worker profile was refused too.
- **The dotfiles stopgap** — the operator's interim user-scope allow rules
  for read-only verbs (read-only `git` subcommands, `grep`, `sed -n`, `cat`,
  `head`, `tail`, `wc`, `ls`, `jq`, `cut`, `sort`, `uniq`, `diff`, `stat`,
  `cd`), deliberately excluding `awk`, `find`, `xargs`, and bare `sed`; it
  widened the operator's interactive sessions too, which REQ-G1.1 undoes.
  REQ-G1.1 moves it to the profile minus `sed -n`, `sort`, `uniq`, and `cd`
  (kickoff 2026-10-05: each has a write or execution form a static rule
  cannot screen), and minus `grep`, `cat`, `head`, `tail`, `jq`, `cut`, and
  `diff` (kickoff 2026-10-10: each prints an arbitrary path's content,
  D-27).
- **The live-run prompt replay (2026-10-05)** — a read-only replay, during
  drafting, of every Bash permission request journaled by the stream-json
  supervisor between 2026-10-02 and 2026-10-05 through the then-current guard.
  The guard would have approved almost none, with the hook active throughout;
  the largest classes were a leading `cd`, command substitution, writes into
  temp scratch, own-branch write verbs, unknown verbs, and self-written temp
  scripts. The classified table stays machine-local (it holds raw commands);
  the bundle records only its shape.
- **The 2026-08-18 amendment note** — `specs/_pending/worker-permission-ergonomics-amendment.md`,
  captured during fleet-lifecycle-closure drafting. Its screen-narrowing and
  self-resolved plugin roots have since shipped through flights; its still-open
  items (the `-u` push spelling, the deny-outcome reword, the matcher's
  command-substitution behaviour) are carried by REQ-G1.6, REQ-A1.11, and
  REQ-H1.2.
- **research: Claude Code permissions doc** (code.claude.com, consulted
  2026-10-05) — `deny` and `ask` rules apply regardless of a PreToolUse hook's
  `allow`, and to commands nested in a substitution, subshell, or control-flow
  body; a `cd` that changes directory before a `git` call prompts as a
  separate safety gate.
- **research: Claude Code sessions doc** (code.claude.com, consulted
  2026-10-05) — a resumed session does not restore `--settings`; it must be
  passed again.
- **inter-orchestrator-coordination doctrine** — "never answer a worker's
  permission prompt on the tower's judgment"; the shipped worker profile is
  the sanctioned way to remove routine prompts. REQ-G1.4 adds the unattended
  statement there.
- **work-placement doctrine** — the smallest-sufficient-rung and
  tower-frugality axioms D-17 applies.
- **orchestration-fleet D-6** (and its REQ-D1.1) — the meta-tower as a tower
  of disposable subordinate towers. D-17 reverses its subordinate-session
  clause and keeps its intent (single-spec machinery unchanged, one spec per
  step) by the per-spec lock rather than a session boundary.
- **human-gates Task 10** — the worker base merge and the
  `worker_base_merge` knob the `own-branch` arm composes with.
- **tower-comms REQ-E1.5** — the literal-prefix standing-decision matcher D-18
  leaves unchanged.
- **obs:885bc3c9** — skills compose compound Bash a standing decision cannot
  match (consumed by this bundle).
- **obs:01629047** — worker-command-guard compound forms (consumed).
- **obs:23a619c0** — the stream-json allowlist gap on the opening doctrine
  resolution (consumed).
- **obs:9255e1d1** — the unexpanded-operand false-allow, still live at
  drafting (consumed; closed by Task 4).
- **obs:9c1cf997** — the raw-command premise behind D-10 (consumed).
- **obs:62411beb** — `_about` misses the declared-step category (consumed).
- **obs:4dda9fe1** — hook allow versus deny precedence undocumented
  (consumed).
- **obs:aed9ca33** — the matcher's command-substitution behaviour unknown
  (consumed).
- **obs:33812f90** — the `-u` push spelling misses the allow rule (consumed).
- **obs:1f1141ec** — operator decision: self-created temp-dir writes as a
  knob (consumed).
- **obs:82bab6e3** — forward-merging main into its own task branch is worker
  work (consumed).
- **obs:65c35236** — residual escalations carry output redirects (consumed).
- **obs:3ed95276** — the awk lexer's false-allows, cited for its lesson
  (left unconsumed).
- **obs:fd1824a4** — the standing-decision settle does not deliver, gating
  D-18's deferral (left unconsumed).
- **The Task 6 review forks** — the "Open spec forks" list in the
  description of PR #637 (merged 2026-10-10) and its review record: the
  three interpretation forks between the signed text and the reviewed guard,
  with the operator's decisions of 2026-10-09 ("Refuse -e" among them).
  Framed D-24, D-25, and D-26.
- **obs:8d46a461** — the shared guard tokenizer models bash while the Bash
  tool runs zsh on macOS; background for D-25 (left unconsumed: its
  shared-tokenizer root fix is outside this delta).
- **Research: the `ps(1)` manual pages** (consulted 2026-10-10) — FreeBSD's
  page documents `-e` as "Display the environment as well"; Apple's
  (`adv_cmds`) documents `-e` as identical to `-A` with `-E` printing the
  environment, and `-e` printing it under the legacy mode; Linux procps's
  page documents the BSD-style `e` modifier as "Show the environment after
  the command". Grounds D-26.
- **The `proc(5)` manual page** (consulted 2026-10-10) — `/proc/<pid>/environ`
  holds a process's initial environment, readable by a process of the same
  user. Grounds D-27.
- **The W63 observation** (mission control, 2026-11-10) — a worker measured
  the shipped guard on fixtures and listed the shapes that still prompt: a
  `nice -n <int>` prefix, `export NAME=…`, `X=$(mktemp -d)`, fish
  `and`/`or`/`not`, `gitleaks detect --no-git --source <file>`, and
  `gh release view`. Framed REQ-A1.16, REQ-A1.17, REQ-E1.7 to REQ-E1.9 and
  D-30 to D-34.
- **The githooks deny block report** (mission control, 2026-11-10) — the
  profile's file-tool deny on any `githooks` or `.githooks` directory blocks a
  consuming repository's `test/githooks/` test file. Framed REQ-F1.7, REQ-A1.15
  and D-29.
- **Research: `docs/permission-matcher-model.md` M10** (consulted 2026-11-10)
  — the documented path-rule anchors (`//` absolute, `/` the settings source,
  bare or `./` the working directory) and the any-depth reading of a single
  directory segment followed by `/**` in deny rules; whether any spelling
  anchors one segment to the working directory is unsettled in the model and
  is probed by Task 16. Grounds D-29.

- **The W69 observation** (hub via another project, 2026-11-10) — workers
  cannot edit the hooks directory or `lefthook.yml` at all, so a pre-push
  hook follow-up cannot be built by any worker; the operator's call was to
  wait for planwright, asking for a narrowly scoped, operator-authorised
  edit for one named unit that keeps the floor otherwise (it folds the W61
  false positive that REQ-F1.7 already fixed). Framed REQ-F1.8, REQ-A1.19,
  D-35.
- **The W79 observation** (hub via another project, 2026-11-10) — workers
  waited on approval for every `mise exec -- mix test ...` and `mix ci`
  run: the guard approves a mise task and a declared step's exact args but
  not a repository's own test runner with per-run arguments, and workers
  may not edit the mise configuration. Framed REQ-A1.18, D-36.
- **custom-steps REQ-G1.2 and REQ-G1.3** (consulted 2026-11-10) — a declared
  command step is approved by exact word sequence, and the layer that
  declares it places the trust; neither covers a runner taking per-file
  arguments, which is the gap REQ-A1.18 fills with a declared shape.
- **The hand-timed step record report** (planwright mission control,
  2026-11-22) — a worker wrote a step record with hand-set start and end
  times, so a step that did not run read as run; the operator's ruling "1
  but don't we need a core fix for it?" asked for the guard-side fix.
  Framed REQ-F1.12, D-39.
