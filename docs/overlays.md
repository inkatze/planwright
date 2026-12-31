# Customizing planwright with overlays

planwright core ships **general** doctrine and skills. Your project carries
preferences that are not general — which review steps run and when, a
custom threshold, project-specific decision-domain entries, a tweaked rule doc. You
must be able to add these **without editing planwright's core**.
Editing core would make it less general for everyone and pollute the
observation stream meant to merge upstream.

Overlays are the sanctioned seam for that. An overlay is a **file placement**,
never a core edit: you drop a file at a defined location and a higher layer
takes precedence over a lower one. This is the **no-fork invariant** — adding a
preference never requires forking or hand-editing a shipped doc, script, or
config (REQ-A1.3).

This guide is the adopter-facing reference for the mechanism: the four layers,
where each overlayable thing lives per layer, how layers merge, what happens
when an overlay is malformed, how to debug resolution with `--explain`, and the
data-hygiene rule that is the **only** guard against secrets in your
uncommitted overlays. Two worked examples close it out.

For the decision-time rule on *what belongs in an overlay versus core*, see the
[`customization-boundary`](../doctrine/customization-boundary.md) doctrine doc.
Overlays carry **personal/team style**; a **general capability** belongs in
core, exposed through a config knob.

## 1. The four layers

Every overlayable thing resolves through four layers in one fixed precedence
order, lowest to highest (D-1, REQ-A1.1):

| Layer | Owner | Scope | Tracked? |
| --- | --- | --- | --- |
| **core** | planwright | the shipped defaults | tracked in planwright |
| **adopter** | you, the operator | all your repos | per-operator, outside any repo |
| **repo-tracked** | the team | one repo, everyone on it | committed to the repo |
| **machine-local** | you, on one machine | one repo, one machine | gitignored (see §6) |

A higher layer overrides a lower layer for the same setting. **An absent layer
degrades to the next lower one; it is never an error** (REQ-A1.4) — you only
create the layers you need, and out of the box only `core` exists.

The two repo-side layers are deliberately distinct trust classes:
`repo-tracked` is a committed team file everyone inherits; `machine-local` is
gitignored and yours alone. That split is what lets the malformed-overlay
policy (§4) treat a broken team file more strictly than a broken personal one.

### Where the adopter layer lives

The adopter overlay root is resolved through a chain (D-3), so it works in both
delivery modes without configuration:

```text
$PLANWRIGHT_ADOPTER_OVERLAY            # explicit override (tests, advanced setups)
  → $CLAUDE_PLUGIN_DATA/overlay        # plugin mode: the <id> segment IS your namespace
  → <claude-dir>/plugins/data/planwright-<marketplace>/overlay
                                       # plugin mode, variable unset: only when it exists
  → <claude-dir>/planwright/<name>/overlay    # writer mode: <name> from the plugin manifest
```

In **plugin mode**, `$CLAUDE_PLUGIN_DATA` already carries a per-plugin
namespace, so a public install and a work fork resolve to *distinct* adopter
overlays automatically — they never collide (REQ-A1.5). A shell the plugin
never handed `$CLAUDE_PLUGIN_DATA` (a launched worker's or mission control's
plain bash) finds the same directory from the marketplace of the plugin copy
it runs (a `.` in the marketplace name becomes `-`, as in Claude Code's data
id), and uses it only when an `overlay/` already exists there; it then wins
over writer mode. A writer-mode copy (under `<claude-dir>/planwright`) skips
this step and reads its own overlay. Any other copy outside the plugin cache (a
checkout) takes the data overlay of the installed record's current installs only
when those overlays are a single directory (two installs of one marketplace
share one; overlays of two marketplaces are ambiguous, so the step is skipped),
and never a cached copy the record no longer names. In **writer mode** the
`<name>` segment is read from the plugin manifest `name` field that
`scripts/install.sh` copies into place. `<claude-dir>` is `$CLAUDE_DIR` if set, else
`$HOME/.claude`. If the manifest is missing or unreadable, the adopter layer is
simply treated as absent and resolution falls through to the next lower layer —
never an error.

The core executable (`core/`) reads its own `core_*` settings differently: a
plugin install finds the adopter layer from where it is installed, not from
variables the caller sets. An install under
`<claude-dir>/plugins/cache/<marketplace>/planwright/<version>/`, or an
executable the launcher installed under
`<claude-dir>/plugins/data/planwright-<marketplace>/core/`, reads
`<claude-dir>/plugins/data/planwright-<marketplace>/overlay` (the data id
hyphenates any character outside `A-Za-z0-9_-`, a `.` included), and
`$PLANWRIGHT_ADOPTER_OVERLAY`, `$CLAUDE_PLUGIN_DATA`, `$CLAUDE_DIR` and the
other variables that redirect the resolver are ignored. A build run from a
checkout, or a core the launcher installed in writer mode, reads no adopter
layer and says so once on stderr: it pins the resolver's adopter overlay to a
path that cannot exist, so nothing under the caller's `$HOME` (a plugin's data
overlay or writer mode's) chooses its settings.

### An adopter layer another tool renders

If a configuration manager (Ansible, a dotfiles script, a secrets
renderer) generates your adopter `planwright.yml`, say so in its leading
comment block, the comment lines before the first setting. Mission control
reads that header before every configuration write (`scripts/mc-config.sh`)
and treats the file as managed elsewhere when it contains, in any case,
`do not edit`, `generated by`, `generated from`, `rendered by`,
`rendered from`, `managed by`, `Ansible managed` or `overwritten`. A write
to a managed file is never made, since the tool's next run would erase it:
mission control hands you the exact `key: value` lines (or the key to
remove) to make at the tool's source instead. A marker phrase anywhere
past the header does not count, so an unmarked file is written as usual.

## 2. Where each kind lives, per layer

There is **no single overlay-root directory**. Each of the three overlayable
*kinds* keeps its own native shape and has its own per-layer locations, all
obeying the precedence order above (D-2, D-4). `<repo>` is the repository's
primary checkout, also from inside a linked worktree: a session in a task
worktree reads the primary checkout's repo-tracked and machine-local overlays,
not the worktree's own copies, so a tracked overlay edited on a branch takes
effect once the primary checkout's working tree carries it. `<adopter-root>` is the resolved
adopter overlay root from §1.

### Config values — `scripts/config-get.sh`

| Layer | Location |
| --- | --- |
| core | `config/defaults.yml` (in planwright) |
| adopter | `<adopter-root>/planwright.yml` |
| repo-tracked | `<repo>/.claude/planwright.yml` |
| machine-local | `<repo>/.claude/planwright.local.yml` |

Every option is listed in the [options reference](options-reference.md); an
undocumented option fails planwright's own CI. Set an option in any layer with
a flat `key: value` line.

Options whose values are one machine's paths belong in the machine-local
layer: `spec_root`, which moves the spec home off the default `specs/`, and
`observation_targets`, which names other projects' roots to route
observations to. `spec_root` is always read as the primary checkout sees it,
so a task worktree honours the primary's machine-local value. See
[Spec location](spec-location.md).

### Doctrine / process docs — `scripts/resolve-rule-doc.sh`

| Layer | Location |
| --- | --- |
| core | `doctrine/<name>.md` (in planwright) |
| adopter | `<adopter-root>/doctrine/<name>.md` |
| repo-tracked | `<repo>/.claude/doctrine/<name>.md` |
| machine-local | `<repo>/.claude/doctrine.local/<name>.md` |

The repo-side pair shares `<repo>/.claude/` and is distinguished by the
`doctrine.local/` versus `doctrine/` subdirectory, mirroring the
`planwright.local.yml` / `planwright.yml` config split.

### Data catalogs — `scripts/resolve-catalog.sh`

| Layer | Location |
| --- | --- |
| core | `config/<name>.yaml` (the shipped seed, e.g. `config/decision-domains.yaml`, `config/guard-catalog.yaml`) |
| adopter | `<adopter-root>/catalogs/<name>.yaml` |
| repo-tracked | `<repo>/.claude/catalogs/<name>.yaml` |
| machine-local | `<repo>/.claude/catalogs.local/<name>.yaml` |

The growable catalogs are **decision-domains** (the catalog behind the
drift triggers), the builder's **guard catalog**, **steps** (the step
definitions the attachment points run, §8), **vendors** (the adapters
that recognize a metered service's limit refusals; see
[Vendor quotas](quota.md)), **discipline-cards** (the persona-seat card
catalog; each entry's card file sits beside its layer's catalog, under
`cards/` or `cards.local/`; see
[Discipline Cards](../doctrine/discipline-cards.md)), **duties** (mission
control's duty catalog; `config/duties.yaml`'s header holds the entry
grammar), and **snapshot-adapters** (the adapter each snapshot-mode source
of a mission-control program is refreshed by;
`config/snapshot-adapters.yaml` holds the entry grammar and
`scripts/mc-snapshot.sh --help` the adapter contract).

## 3. How each kind merges

Each kind merges in the way that fits its native shape (D-5). The precedence
order is the same for all three; only the *merge rule* differs.

- **Config — last-layer-wins, per key.** The highest layer that sets a key
  wins for that key; other keys fall through independently. Setting one option
  in `machine-local` does not discard the rest of the lower layers. Two
  human-gate lists are the exception: `protected_branches` and
  `merge_class_exclude_paths` add up across all four layers, so a higher
  layer (an empty value included) never drops an entry a lower layer set.
- **Doctrine — whole-doc shadow.** The highest-precedence doc of a given name
  wins **in full**. There is no fragment or section merge: if your overlay
  `validation-rigor.md` omits a section the core doc had, that section is gone
  for you. Override a doc by copying it whole and editing, not by splicing.
- **Catalog — append / union, with supersede-by-id.** Overlay entries **add**
  to the core seed list. An overlay entry that carries `supersede: true` and an
  `id:` matching a lower-precedence entry **replaces** that one entry while the
  rest of the seed survives. A `supersede: true` entry whose `id` matches *no*
  lower entry is an error handled by the by-layer policy in §4 (a repo-tracked
  overlay hard-fails; an adopter or machine-local overlay warns and skips that
  entry). Resolution is order-independent of filesystem enumeration (REQ-B1.5).
  One field is read from fewer layers: a guard entry's `worker_checks` comes
  only from the core seed and the repo-tracked overlay as committed. An adopter
  or machine-local entry adds none, and an entry superseding a seed entry drops
  that seed entry's `worker_checks`. The `worker_stack_checks` knob that gates
  them is in the [options reference](options-reference.md).

## 4. When an overlay is malformed

A malformed overlay (unparseable config, an unreadable catalog, a
supersede-of-nothing) is handled **by layer**, matching each layer's blast
radius (D-7, REQ-E1.4):

| Layer | A malformed overlay there … |
| --- | --- |
| **adopter** | degrades to the next lower layer with a **loud stderr warning** |
| **machine-local** | degrades to the next lower layer with a **loud stderr warning** |
| **repo-tracked** | **hard-fails** with a nonzero exit |

Degrading never aborts the run, but it does not force a zero exit either: the
resolver carries on from the lower layers and returns its **normal** resolution
status. A key or doc still absent in every remaining layer exits with the usual
not-found code (`scripts/config-get.sh` exits 3, `scripts/resolve-rule-doc.sh`
exits 1), independent of the degraded overlay.

The human-gate policy knobs (`ready_flip_policy`, `merge_policy`, and the
rest listed in [the options reference](options-reference.md)) take a stricter
line, because their lower layers can hold the permissive value: a malformed
adopter or machine-local value or file degrades each to its strict value, and
`protected_branches` refuses the act at every layer. For these knobs, a key
written with a space before its colon (`merge_policy : human`) or set twice in
one file is malformed in that layer rather than skipped or read once. Each row names its
target. `ready_guard_behind_base` reads only the core and adopter layers
(merge-currency-guard REQ-C1.12), so
its repo-tracked and machine-local values are ignored rather than degraded.
`ready_flip_ci_wait` is the other exception: it is a bound, not a gate, so a
malformed value degrades to its core default and a malformed file is skipped
as above.

The asymmetry is deliberate. One operator's broken personal or machine-local
file should never block their run — a warning is proportionate, the blast
radius is one machine. A broken **team-shared** (`repo-tracked`) file that
silently degraded would mean an entire team unknowingly runs unintended
behavior, the worst failure mode for a versioned shared file, so it hard-fails
loudly instead.

### Shadowing a protected core doc warns

A small set of core governance/security docs is **protected** (D-11):
`spec-format`, `security-posture`, `validation-rigor`, `discovery-rigor`,
`finding-categorization`, and `gate-wiring`. You *may* shadow one with a
doctrine overlay — you own your fork — but `scripts/resolve-rule-doc.sh` emits a loud
stderr warning naming the doc and the risk when you do. Shadowing a
non-protected doc is silent. The warning exists because silently replacing a
framework-guarantee doc (the meta-spec, the security posture, the rigor gates)
would remove a guarantee invisibly; warn-but-allow keeps you in control while
making the highest-stakes override visible.

## 5. Debugging resolution with `--explain`

When you cannot tell which layer is winning, ask. Each resolver has an
`--explain` provenance mode that names the supplying layer (D-9, REQ-B1.6).
The layer is always one of `core | adopter | repo-tracked | machine-local`,
except that a resolver that can emit a caller-declared fallback
(`resolve-config-knob.sh --explain`, `resolve-root.sh spec --explain`) labels
that case `default`.

```bash
# Which layer set this config key, and to what value? (one TAB-separated line)
scripts/config-get.sh --explain steps_convergence
#   core<TAB>[polish]

# Which layer supplied the resolved doctrine doc?
scripts/resolve-rule-doc.sh --explain validation-rigor
#   core<TAB>/path/to/doctrine/validation-rigor.md

# Which layer did each merged catalog entry come from? (one line per entry)
scripts/resolve-catalog.sh decision-domains --explain
#   data-storage<TAB>core
#   ...
```

The line formats are pinned contracts you (or a skill) may parse:
`config-get` prints `<layer>\t<value>`, `resolve-rule-doc` prints
`<layer>\t<path>`, and `resolve-catalog` prints one `<id>\t<layer>` line per
merged entry.

## 6. Secrets and data hygiene — read this

> **Warning.** planwright's secret scanner (`gitleaks`) scans **committed
> files only** (`mise run scan:secrets` runs `gitleaks detect` over the git
> history). Your **adopter** overlay lives outside any repo, and your
> **machine-local** overlay is meant to stay uncommitted (gitignored — but see
> the caveat below). When they are uncommitted, **the scanner never sees
> them**, so a secret you drop into either one is caught by no automated guard.

The **only** guard for those two uncommitted layers is the artifact
data-hygiene rule (see [`security-posture`](../doctrine/security-posture.md)),
applied by hand at write time: overlays carry **no secrets, credentials,
tokens, internal hostnames, or sensitive operational detail**. Keep secrets in
your environment layer (`mise.local.toml`, `.envrc.local`, the OS keychain) and
reference them indirectly — never inline them into an overlay file.

The `repo-tracked` overlay (`<repo>/.claude/planwright.yml`,
`<repo>/.claude/doctrine/`, `<repo>/.claude/catalogs/`) *is* committed, so
`gitleaks` does cover it — but a committed secret is the worst place to put
one. The rule is the same for every layer: **secrets never go in overlays.**

### Keep your machine-local overlays actually uncommitted

The machine-local layer is only uncommitted if your repo's `.gitignore` says so.
planwright's own repo ignores both the machine-local **config** files
(`.claude/*.local.yml`, `.claude/*.local.json`) and the machine-local **doctrine**
and **catalog** overlay directories (`.claude/*.local/`, which covers
`.claude/doctrine.local/`, `.claude/catalogs.local/`, and `.claude/cards.local/`).
But a repo that adopts planwright as a plugin does not inherit those ignore
rules, so if you place machine-local doctrine, catalog, or card overlays, add
those directories to your repo's `.gitignore` yourself:

```gitignore
.claude/doctrine.local/
.claude/catalogs.local/
.claude/cards.local/
```

Otherwise those "machine-local" overlays get committed — sharing a per-machine
file you meant to keep private and dropping it into the very git history the
data-hygiene rule is there to keep clean.

## 7. Worked example A — dispatch-isolation (the illustrative core-capability shape)

This first example is **illustrative, not a shipped knob** — it shows the shape
of a preference that belongs in *core*, the opposite of the runnable overlay in
§8. It is the worked example carried by the
[`customization-boundary`](../doctrine/customization-boundary.md) doctrine doc;
the customization-overlay spec ships the *seam*, not this particular knob.

Consider per-step **dispatch isolation**: `/orchestrate` running each task in
its own isolated worktree by default. Any operator running tasks in parallel
benefits from isolation, so the preference **generalizes** — it does not encode
one operator's taste. By the capability-vs-style rule that makes it a **general
capability**, and a general capability's home is **core**, exposed as an opt-in,
default-preserving config knob — not a bespoke overlay, and not a hardcoded
default forced on every adopter.

The overlay angle is what this example teaches by contrast: you would **not**
ship a whole alternate orchestration doctrine doc (a doctrine overlay) to flip
an isolation default. Once such a capability lands in core as a config knob, it
resolves through the same four config layers as any other option, so an adopter
could still tune it per scope (a team default in `repo-tracked`, a one-machine
override in `machine-local`) — last-layer-wins, exactly like §8. The
capability is general and lives in core; only the *value* an adopter chooses
rides the overlay layers.

Contrast that with §8, where only the *mechanism* (attachment points with
ordered step lists) is general enough for core while the *value* (the specific
steps) is personal style that stays in an overlay. Dispatch isolation tilts further toward core
because both its mechanism and its intended default generalize.

## 8. Worked example B — custom steps (a runnable style overlay)

**Which** reviews and checks run at a moment in a unit's run, and in what
order, is **personal/team style**. The *capability* ships in core: named
attachment points in the run, a `steps` catalog of step definitions, and one
flat `steps_<point>` config key per point listing step ids in run order
([`doctrine/custom-steps.md`](../doctrine/custom-steps.md) owns the points
and the rules). The *choice* of steps lives in your overlay. This is the
runnable instance of the capability-vs-style boundary.

Core ships behavior-identical: `steps_convergence: [polish]` (a single
`/polish --nested` pass) and every other point's list empty. The core
catalog (`config/steps.yaml`) seeds the `polish`, `self-review` and `pr-agent-pr` steps.
The last runs `/bot-review --reviewer pr-agent --nested` and retires a `limited`
`cubic-pr` record on the same head.

A step is a skill or user command, a shell command, or a prompt. Declare a
step once in a catalog, then name it in any layer's list. Here a per-user
catalog entry declares a review command of your own, and this repository's
list runs it after planwright's own review:

```yaml
# <adopter-root>/catalogs/steps.yaml   (your per-user catalog, every repo)
steps:
  - id: panel
    kind: skill
    target: panel-review
    args: --nested
```

```yaml
# <repo>/.claude/planwright.yml   (repo-tracked: this project's list)
steps_convergence: [self-review, panel]
```

Print what a point will run, with where each value came from, before
anything runs:

```bash
scripts/resolve-steps.sh convergence --explain --attended
#   run<TAB>self-review<TAB>convergence<TAB>repo-tracked<TAB>core<TAB>...
#   run<TAB>panel<TAB>convergence<TAB>repo-tracked<TAB>adopter<TAB>...
```

Catalogs merge append/union with supersede-by-id (§3); a list is config, so
the highest layer that sets it wins outright and the resolver warns naming
each lower overlay layer it shadows. A step a list names that cannot run on
this host is handled by which layer's list named it and whether a human is
present (the rule doc's missing-step matrix): a list from your own adopter
or machine-local layer asks you when attended and skips the step with a
warning when unattended; a repo-tracked list asks when attended and parks
the unit when unattended; a core list always parks. A shared list never
silently runs less. A skill step whose target has no file, an unreadable
one, or one whose frontmatter sets `disable-model-invocation: true` is
refused instead: it is
never skipped, so even your own list parks it unattended, unless its entry
declares `on-failure: continue`.
A malformed list or entry follows the steps by-layer policy, not §4's: core
is a broken install, repo-tracked hard-fails, and at adopter or machine-local
a malformed list degrades to the core default while a malformed entry is
dropped with a warning, its id then a step that does not resolve.

A repo-tracked list naming your per-user step does not resolve on a host
without that catalog entry: there the point asks when attended and parks the
unit when unattended. A repo-tracked step that names an external tool (a
non-Anthropic review backend, a hosted scanner) sends the diff to that
tool on every teammate's run: committing it is a **team-wide disclosure
decision**, and the declaration is the consent record. Keep a step you have
not agreed with the team in your adopter or machine-local layer. Only the
adopter layer reaches a task unit's worker: its fresh worktree has no copy of
the gitignored machine-local files, so a per-user step that must run in
dispatched units belongs in the adopter layer.

**The context a step receives.** Every step gets the same fixed fields: the
spec, the unit's task ids, the unit kind, the branch and base branch, the
worktree, the PR number, the point, the step id, the preceding step's
record path, and the previous and new head of the latest head move an
earlier step made at the same point (both empty when none did). A pooled
step also gets a hold mark naming its pool and the slot owner's process id,
which its check passes along so a nested take of the same pool runs inside
the hold instead of waiting on itself. A command step reads them as
`PLANWRIGHT_STEP_*` environment variables added to the environment it
inherits (an absent fixed field is set empty, never unset; a step without a
pool gets no hold mark at all); a skill or prompt step gets them as a data
block prepended to its invocation
(`scripts/resolve-steps.sh <point> --preamble`).
The rule doc's context table names every variable.

**Credentials.** A step entry has no environment field, so a declaration
never carries a secret. A step that needs a credential reads it from the
host environment the runner inherits (§6's environment layer).

**The record cache.** Every step leaves a record under
`<worktree>/.claude/steps/`, an untracked cache. A repository adopting
planwright as a plugin adds the ignore line itself, with one for the polish
skill's audit file, which would otherwise keep a review loop the core decides
from ever converging ([the review loop](core-rewrite/review-loop.md)):

```gitignore
.claude/steps
.claude/polish-audit.md
```

**The status-write permission.** Before a flip point's ready flip, the
runner posts a commit status on the head as evidence the point ran. The
login that runs it needs commit-status write access: `repo:status` on a
classic token, or **Commit statuses** write on a fine-grained token or app.

**Expensive checks: pools, reuse, and re-fire.** A command step can declare
three more fields (the rule doc's *Expensive checks* owns them). `pool`
makes it wait for a slot of a named pool shared by every checkout,
worktree, and unit of yours on the host, so parallel units stop running the
same heavy suite at once. `paths` lets a re-run skip it when a passing
record already covers the same committed content of those paths.
`refire: post-pr` runs it once more on the final head when a post-pr step (a review
fix round, say) moved the head. Here a per-user catalog entry declares a
long integration suite, and this repository's list runs it before the push:

```yaml
# <adopter-root>/catalogs/steps.yaml   (your per-user catalog, every repo)
steps:
  - id: integration
    kind: command
    target: make
    args: integration
    pool: heavy-suite
    paths: src tests Makefile
    refire: post-pr
```

```yaml
# <repo>/.claude/planwright.yml   (repo-tracked: this project's list)
steps_pre_pr: [integration]
full_suite_pool: heavy-suite
```

`full_suite_pool` puts `/execute-task`'s own full local suite in the same
pool, so on this host the integration suite and every unit's full suite run
one at a time (`step_pool_capacity` and `step_pool_capacity_<pool>` raise
that; the shipped `heavy-run` pool takes only
`step_pool_capacity_heavy_run`). `refire` needs `paths`, and only a `steps_pre_ci` or `steps_pre_pr`
list may name the step. An uncommitted or untracked file under a declared
path means the step runs; files git ignores never count, so a check that
reads an ignored local input can be reused over a change to it.

**The default pool.** Without setting anything, `/execute-task`'s full suite
already joins the shipped `heavy-run` pool, so units on one host take turns on
the heavy run instead of piling onto the machine; a lone run takes a slot at
once and sees no change. Its capacity is derived from the host (one slot per 8
logical cores and per 16 GiB of memory, whichever is fewer, at least 1).
Override it in your adopter layer (the per-user layer, which reaches workers in
worktrees), e.g.
`step_pool_capacity_heavy_run: 2`; the shared `step_pool_capacity` never
applies to it. Set `full_suite_pool: none` to run the suite unpooled; `none`
is not a pool a step may declare.

**Running the full gate by hand in the same pool.** Your own full-suite run
takes the same slot through the pool helper, which holds slots and never
runs anything: take a slot on behalf of the shell that runs the suite, run
the suite in that same shell with the hold mark set, and release from that
shell whatever the suite's exit. The helper's usage header
(`scripts/step-pool.sh`) is authoritative for its arguments. Name the pool
`full_suite_pool` resolves to: `heavy-run` by default (`heavy-suite` in the
example above). The shape is:

```bash
pool=heavy-run
mark=${PLANWRIGHT_STEP_POOL_HOLD:-}
state=$(scripts/step-pool.sh take "$pool" "$$") || exit   # waits up to step_pool_wait, naming the holders; an expired wait runs no suite
case $state in taken*) mark="$pool:$$" ;; esac
PLANWRIGHT_STEP_POOL_HOLD="$mark" mise run check
rc=$?
scripts/step-pool.sh release "$pool" "$$"
exit "$rc"
```

Run it as one bash script, so `$$` is the process that owns the slot for the
whole run. The mark goes on the suite's command line only, never exported
from the script's own shell: a release made under the mark of its own slot
counts as nested and frees nothing. Run inside another holder's check, the
take prints `nested` and the script holds no slot, so it passes that
holder's mark on unchanged. A mark names one pool: run inside a hold of a
different pool, the script's own mark replaces that one, so the suite reaching
the outer pool again waits on the outer holder. If the script dies without
releasing, the slot frees once that shell exits; a check it leaked in the
background never keeps it. A pool the helper cannot use (its directory a
symbolic link or not yours, or a lock error) only warns, and the suite runs
unpooled, as a pooled step would.

## 9. The worker literal-path allow entry (adopter-specific)

The three dispatching skills (`/execute-task`, `/orchestrate`, `/spec-kickoff`)
resolve the plugin/planwright root **once per invocation** and invoke plugin
scripts by a **resolved literal absolute path** rather than through an unexpanded
shell variable (REQ-D1.1, D-7 of the worker-permission-ergonomics spec). That
literal shape is what Claude Code's static allowlist can actually match: a
`$VAR/scripts/x.sh` invocation is opaque to it, so a dispatched worker floods on
a permission prompt per call.

The **primary** approval path for those invocations is the auto-approve hook
wired into [`config/worker-settings.json`](../config/worker-settings.json), which
reads the command exactly as the worker wrote it (Claude Code hands a hook the
raw `tool_input.command`, variables unexpanded), allows the known-safe set, and
resolves a same-command plain-literal assignment (`P=<root> && $P/scripts/x.sh`)
and a leading `cd` into the worker's own worktree itself. As
**defense-in-depth beneath that hook** — most relevant on the hook's degraded
path (when `jq` is absent the hook defers everything) — an adopter may add a
literal-path allow entry to their **worker** settings for one script they run
often. In your worker `settings.json`:

```jsonc
{
  "permissions": {
    // One entry per script, at the exact resolved path, and only for a script
    // that is not a control-plane verb: never fleet-streamjson.sh answer, which
    // writes the operator's answer to a pending worker prompt. Find the directory
    // with (errors if neither var is set rather than emitting a bare /scripts):
    //   echo "${PLANWRIGHT_ROOT:-${CLAUDE_PLUGIN_ROOT:?set PLANWRIGHT_ROOT or CLAUDE_PLUGIN_ROOT}}/scripts"
    "allow": ["Bash(/abs/path/to/planwright/scripts/spec-status.sh *)"]
  }
}
```

Never write `Bash(<dir>/*)` for the scripts directory, or a version glob such as
`Bash(<cache>/planwright/*/scripts/x.sh *)`. Claude Code's `*` matches `/` and
`..`, so `Bash(<dir>/*)` also allows `<dir>/../../../bin/rm -rf …`, and a version
glob walks out of its version directory the same way. The exact path has no
wildcard in the command path, so it cannot be traversed, and it stops matching
on upgrade, which fails closed to the prompt.

Why this is **documented, not shipped** (D-7): the plugin cache path is
per-install (per-home), so a hardcoded allow entry in the tracked
`config/worker-settings.json` would be non-portable — it would match on the
author's machine and nowhere else. The portable, durable change is the skill-side
literal-path invocation above; the allow entry is your install-specific opt-in
layered on top. It is **optional**: with the hook present and `jq` available you
do not need it, and whether a Claude Code allow-glob portably matches a given
per-install path is itself version-sensitive — treat it as a best-effort
supplement to the hook, not a replacement.

Scope it to a **worker** settings file only. Like the hook itself, this entry
widens what runs without a prompt; merging it into a general (tower or human)
`settings.json` extends the auto-approval into sessions it was never meant for.

### Declared command steps

The same hook approves a declared command step's line with no allow entry,
whatever the step's hosting. When a segment matches none of its enumerated
shapes, it resolves the command steps declared at the wired points (section
8's catalog and lists, through `scripts/resolve-steps.sh`, from the worker's
working directory) and approves the segment only when its words, once a
leading context prefix is set aside, are exactly a step's location as the
resolver prints it on that host followed by the step's `args`. The prefix is
optional, and when present it is the twelve `PLANWRIGHT_STEP_*` assignments
in the order `resolve-steps.sh --prefix` renders them, followed for a pooled
step by the one optional `PLANWRIGHT_STEP_POOL_HOLD=<pool>:<pid>`
assignment, approved only when `<pool>` is the pool that step declares,
each value one the
resolver would render (no control byte; the unit kind, task ids, and PR
number inside their grammars; each head empty or a full commit id; the hold
mark's pool in the step-id charset and its pid a decimal process id),
naming a wired point, and carrying no `$`. The location must be absolute
and plain (letters, digits, `/`, `.`, `_`, `-`), and a path target's
location must carry no `.`, `..`, or empty segment and name an existing
executable file. A segment that shares only the first word, spells the bare
target instead of its resolved location, adds, drops, or changes an arg, or
carries any other prefix defers. So does a line any of whose words names a
planwright step script (`step-record.sh` or `step-run.sh` by name in any
letter case, or a link of a trusted planwright root's copy under another
name): the
step-script rules judge it as if undeclared, so a hand-timed step record
still prompts. A call of a retained body (`step-record-shell.sh`,
`step-run-shell.sh`) never passes. The approval is allow-only, like the rest of the hook.

**Trust posture.** Step catalogs and point lists are read only from the
human-owned layers. The core and adopter layers sit outside the worktree and
outside a dispatched worker's write set. The core catalog is the one under
the hook's own installation root, never under a root the environment names:
when a worker's launch points `PLANWRIGHT_ROOT` or `CLAUDE_PLUGIN_ROOT` at
another install than the hook's, a step only that install's core catalog
declares defers to the normal prompt, for task and flight workers alike. The
repo-tracked and machine-local layers are the repository's own, so they get the trust the hook already
gives a script under the repository's `scripts/`: repository code is trusted
to run. Declaring a command step in `.claude/catalogs/steps.yaml` is
therefore a decision to let every worker in that repository run the line
without a prompt, and belongs in review the same way a new script does. The
repository is the one found from the worker's current directory, but, as
§2 describes, its repo-side layers are read from the primary checkout, also
when the worker runs in a linked worktree: a declaration edited only in a
task worktree's copy approves nothing until the primary checkout's working
tree carries it. The worker permission profile is unchanged, and a skill
step gets no elevation.

**Degraded path.** The hook resolves the declarations at most once per
command, in one resolver run over every wired point
(`resolve-steps.sh <point>... --explain --unattended`), and only when the
file name of the segment's location word (the first after any context prefix)
is the last path component of a target some layer's steps catalog declares.
That check and the run share a short deadline (`STEPS_DEADLINE` in
`scripts/worker-command-guard.sh`, which `PLANWRIGHT_GUARD_STEPS_DEADLINE`
overrides with 1 to 60 seconds), and the run is killed as one process group
when it overruns or ends, so nothing it started keeps running. If `jq` is
absent, the resolver fails or refuses a layer for the declaring point (or for
every point), the run overruns that deadline, or the host's location falls
outside the plain charset, the segment defers to the normal permission
prompt. The fallback is a manual allow entry in the **worker** settings for
the step's resolved location, for example `Bash(/abs/path/to/tool:*)`. That
entry is wider than the hook's match (it allows any args). It is also
narrower in one way: the unmodeled question of whether Claude Code's allow
matching looks past leading assignments (boundary MB-2 in
[`permission-matcher-model.md`](permission-matcher-model.md)) means you
should count on it only for a line spelled without the context prefix. The
runner's own session line always carries the prefix, so on the degraded path
expect the prompt for it; the entry covers a hand-typed, unprefixed
invocation.

### Path-scoped allow rules name exact paths

A path-scoped allow rule names one exact script path, with no `*` in the command
path. Claude Code's `*` matches any text, including `/` and `..`, so a wildcard
in a path is a traversal: `Bash(<dir>/*)` admits `<dir>/../../../bin/<anything>`,
and `Bash(<cache>/planwright/*/scripts/x.sh *)` admits a walk out of its version
directory. The planwright PreToolUse hooks canonicalize the path and defer a
`..` or a symlink that escapes, so they never approve such a shape. A wildcard
path entry is the one route that approves a traversal, and the hook already
approves every in-repo script it covers, so it adds nothing safe. The
version-independent safe form is the hook, not a glob.

The `:*` suffix is a separate matter. It is a **command-boundary** glob: it
matches only where a space or the end of the string follows the prefix. That is
correct for a *command* rule — `Bash(git status:*)`, `Bash(mise run:*)` — but
wrong for a *directory*. `Bash(<dir>/:*)` never matches `<dir>/<file>`, because a
filename, not a space, follows the slash, so the rule silently never fires. A
machine-local `Bash(<scripts-dir>/:*)` rule is exactly what silently never
matched the wrapper path on 2026-07-19 and forced a bare launch.

So a directory-scoped rule is never written as `Bash(<dir>/*)` or `Bash(<dir>/:*)`.
The `mise run check` guard `scripts/check-glob-allow-rules.sh` flags the
`:*` form, and `scripts/check-allow-path-globs.sh` (run in the same gate) flags
a wildcard or `..` in the command path of any allow rule and names the
exact-path replacement. With no argument it reads planwright's shipped profiles,
the checkout's settings and your home `~/.claude/settings*.json`; a finding in
the first two fails, one in your home settings only warns, since those files are
yours and the check never edits them (D-20, REQ-B1.5; the matcher facts are in
[`permission-matcher-model.md`](permission-matcher-model.md), rule M3).

The `:*` boundary rule is one of several matcher semantics an allow or deny rule
depends on. The rest — whole-command glob matching, wildcards at any
position, the `:*` end-only equivalence, compound-command splitting, nested
commands, file-tool path rules, and evaluation order — is written up with the
Claude Code version modeled and the sources consulted in
[`docs/permission-matcher-model.md`](permission-matcher-model.md), which
`tests/test-permission-matcher.sh` asserts the shipped worker profile's deny,
allow, and path rules against.
Read it before writing a rule whose correctness turns on where a wildcard sits.

## 10. Where to go next

- [`docs/getting-started.md`](getting-started.md) — installing planwright and
  starting with the tower; §5 summarizes overlays and links here.
- [`doctrine/customization-boundary.md`](../doctrine/customization-boundary.md)
  — the decision-time rule for capability versus style.
- [`docs/options-reference.md`](options-reference.md) — every config option,
  including the `steps_<point>` lists and `dispatch_backend`.
- [`doctrine/security-posture.md`](../doctrine/security-posture.md) — the
  artifact data-hygiene rule that guards uncommitted overlays.
