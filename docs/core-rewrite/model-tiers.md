# Model tiers

The core (`core/internal/tiers`) resolves a selection key, or a step, to a model
and an effort. The live switch is off when it merges: until it goes live,
`scripts/allocation-select.sh` answers and the core only compares. Live, the
core gives that script's answers and no more: the scripts still choose the key a
launch kind starts under, and `scripts/allocation-adapt.sh` still lowers a
launch by its step.

## How a tier is resolved

The core can also resolve a launch kind, with or without a step (`planwright
tiers kind`). Nothing calls that yet. It takes a launch kind to start under one
selection key:

| Launch kind | Key |
| --- | --- |
| worker | `execution` |
| orchestrator | `bookkeeping` |
| reviewer | `execute_step` |
| ad-hoc | `offload` |
| tower, mission-control | `orchestrate_dispatch` |

Each column of a key is its `allocation_<column>_<key>` setting. Where that is
`unset`, a key a fleet dispatch uses falls back to its older
`fleet_<column>_<key>` setting. The other keys ship `inherit`: the launch keeps
the model and effort it would have had.

A step has its own settings, `allocation_<column>_step_<step>`. It lowers a
launch only where its whole tier, with a column it leaves out taken from the
kind's, costs strictly less: a cheaper model, or the same model at less effort.
It never raises a launch, and gives no tier to a kind that inherits.

The settings and what they ship are in the
[options reference](../options-reference.md).

## Changing what ships

A shipped tier changes only with a measurement: a committed file holding the
measured cost and what was still caught, named in `config/defaults.yml` on a
line of the form `# Measured <key>[, <key>]...: <file>`. `planwright
defaults-check` (`mise run check:measured-defaults`) compares the defaults with
the branch's merge base and fails a changed or removed one with no such line
added or changed in the same branch. A file already cited for that setting
counts again only where the branch updates it. The same rule holds the usage
ladder, a tower's and mission control's handover threshold, how long a worker
may idle or run, the hosted-review checks and whether sessions spend credits
past the usage limit. The settings of each of these measures are listed in
`core/internal/measured/measured.go`, where a measure without one says so; a
change that adds a setting to one adds it to the list. A new setting has no
default to change, except a new step's tier, which was `inherit`.

The check sees that a file is cited, not that its figures support the value:
that is for the review.

## The command

`planwright tiers` takes the calls of `scripts/allocation-select.sh`
(`resolve`, `select`, `list`, `step-tier`, `list-steps`), with the same output
and exit codes, and one more: `kind <launch kind> [<step>]` prints the
`<model><TAB><effort>` that kind starts at, lowered by the step where the rule
above allows. No script calls it. What a unit's own history then does to its tier stays with
`scripts/allocation-adapt.sh`.

A call that finds no value, or takes longer than 20 seconds, fails.

`tiers judge` is the script's call with its own answer.

## Switched off, and live

- **Switch off.** The script's answer stands, and the core records whether its
  own differs, and on which column. The core says first that the switch is off,
  and compares behind the call, which does not wait for it, in the repository's
  primary checkout, or `/` where there is none.
- **Switch on.** The core's answer, its exit code included, is the script's.
- **The core cannot answer within 20 seconds, does not know the key, or there is
  none.** The script's answer stands. A tier is a cost choice, so nothing is
  held for it.
- **The kill switch** ([the shadow hook](shadow-hook.md)) gives the answer back
  to the script while it is thrown.

The core follows no variable of the caller's environment that chooses the
settings files; the script follows those its header lists. With the switch off,
a call from an environment that names a file or directory in
`PLANWRIGHT_LOCAL_CONFIG`, `PLANWRIGHT_CONFIG_DEFAULTS` or
`PLANWRIGHT_ADOPTER_OVERLAY` is not compared, unless it is the personal layer
the core reads itself: the trial counts it apart, with that reason. So it does
a call that names another repository in `PLANWRIGHT_REPO_ROOT`, as a flight's
dispatch may: the script answers from that repository's settings, the core from
those of the one it runs in. A name of the core's own repository changes
nothing. A tier that differs through any other variable counts as a difference.

Settle both before the switch goes on: a tier set in a file so named would not
apply, and a call for another repository would get the calling one's tier.

A call the script refuses as malformed is not compared, nor one that either side
gives no answer to: a refusal of a broken setting or install is an answer, as is
the core's own refusal of a call it does not know, and an empty column or any
other failure is none. The trial counts a call with no answer apart and says
which side gave none, and so it does one whose time was up. A malformed call
never reaches it. The core's tier is meant to be the script's own, so the
slice lists no intended difference and every one counts. The committed
comparison (`core/compare/model-tiers`) runs the core's calls beside
`allocation-select.sh --own`, which answers without asking the core.
