# The launch check

Whether a session may be launched is judged once, in the core
(`core/internal/admission`), from three inputs read together. A launch that is
held gets one refusal naming each input that held it. Its live switch is off
when it merges: until it goes live, `scripts/mission-control-launch.sh` decides
with its own two holds and the core only compares.

What the launch is for, and whether it would start a signed task outside
`/orchestrate`, is the [launch rules](launch-rules.md)' to judge, under a switch
of their own. A launch both refuse gets one message once both are on.

`scripts/mission-control-launch.sh` is the only caller. A worker an orchestrator
starts through `scripts/orchestrate-meta-step.sh` is not judged: the script records its row
afterwards (`adopt`), so it counts for later launches only.

## The inputs

| Input | Holds when | Setting |
| --- | --- | --- |
| `usage` | the program's usage hold is on (`scripts/mc-usage.sh held`) | `mission_control_usage_hold` |
| `bound` | the sessions at work on this host, of every program, reach the bound | `fleet_host_max_live_workers` |
| `landing` | the program's open pull requests that are not ready reach the hold | `launch_landing_hold` |

| Launch kind | Held by |
| --- | --- |
| worker, reviewer, ad-hoc | all three |
| tower, orchestrator | `usage` |
| mission-control | nothing |

The bound counts the registry rows that reserved their place before this
launch, leaving out mission controls and sessions marked waiting. The number of
sessions at work is the load the check reads; it does not look at the
processor.

Landing counts the pull requests open in the program's repositories whose
branch is a unit's (a spec task's or a flight's) in that repository itself, and
that [readiness](readiness.md) does not call ready. It holds only a launch that
would open another: one given `--pr`, or whose branch already heads an open
pull request, passes it; the branch is the spec's for one given
`--spec-branch`. Only the program's own repositories are read, so a launch onto
a branch's pull request in a repository the program does not list is held like
any other, unless it is given `--pr`. The forge is asked for readiness only
while the count could still reach the hold.

## An input that cannot be read

It holds the launch, whoever asked for it, and raises a
`launch-input-unreadable` event. It is never taken for zero or for clear. A
session row that is torn, of another form or no plain file, a setting that does
not resolve, a usage store that does not parse, a program repository whose
origin is not on the forge, and a pull request whose state did not arrive whole
are all unreadable. A program repository with no origin has no pull requests.

## The operator's ask

`--operator-asked` takes a launch past every hold that was read. Each pass is
recorded first (`usage-bypass`, `host-cap-bypass`, `landing-bypass`), and a
pass that cannot be recorded refuses the launch. It takes no launch past the
[launch rules](launch-rules.md).

## The command

`planwright launch-check` is called by the launch script, with `--program` and
`--fleet` (the fleet home) on every call:

- `deciding` prints `switch<TAB>off` or `switch<TAB>live`: whose holds decide.
- `admit` prints `admitted`, or `refused<TAB><message>` and exits 4. It judges
  by the launch rules too where they are on. Below `admitted` stand
  `rules<TAB>off` where they are not, and the launch's purpose, as `goal`,
  `reason` or `reason-held` and its value, and `dispatch<TAB>taken` where a
  dispatch was recorded for the launch on another host's word. `--placed` names
  the branch the session is placed on, for the rules, where `--branch` names
  another. A core older than the rules refuses their arguments as usage; the
  script then asks it again without them, unless the rules ever decided in that
  fleet home.
- `holds` prints a line for `usage` and `bound`, `<input><TAB><state><TAB><why>`,
  and exits 4 when either holds. The state is `off`, `clear`, `held` or
  `unreadable`.
- `observe` compares the script's readings with the core's, for the shadow.

## Switched off, and live

- **Switch off.** The script's holds decide, exactly as without the core. It
  then hands their readings to `observe`, which can neither hold nor pass the
  launch, and never downloads a core. Where the two differ, both are read
  again, and a difference is recorded only if it lasts: a session that started
  in between is none.
- **Switch on.** The script reserves the session's name, asks `admit`, and
  releases the reservation on a refusal.
- **The switch cannot be read, or there is no core.** The script's holds
  decide, unless the core has decided in that fleet home before
  (`mission-control/launch-check-live` marks it). Then the core still decides:
  `admit` judges the launch, and one it cannot judge is refused.
  A store that holds no record of the switch in such a home cannot be read
  either, and `planwright live-switch off` refuses to act on such a store.
  A launch is also refused where the mark cannot be left.
- **The kill switch** ([the shadow hook](shadow-hook.md)) gives the holds back
  to the script while it is thrown, also where the switch's record was lost.

The shadow compares `usage` and `bound`. Landing replaces nothing, so there is
nothing to compare it with, and while the switch is off it is not read. It
reads the store's step records, so turn on
[the step machine](step-machine.md) and [readiness](readiness.md) first:
without their records no pull request reads as ready.

The check is built to differ from the script's holds in two ways that a
comparison can show. A launch that differs in one of them alone is logged and
tallied under its entry and leaves the window clean:

| Entry | The launch | Asked for by |
| --- | --- | --- |
| `session-row` | is held for a bound the core cannot read because of a session row, while the two sides agree by the rest of the registry | REQ-G1.16 |
| `landing-hold` | is refused by the landing hold, which is new with this check | REQ-G1.16 |

`planwright live-switch report launch-check` prints the row. Where the two sides
disagree by the rest too, or the core cannot read the bound for any other
reason, such as a registry it cannot list or a malformed limit, the launch
counts as a difference.

`landing-hold` matches nothing yet: the trial does not read landing, so no
launch can differ on it until something reads it there. A clean window
therefore says nothing about how often the landing hold would refuse.

One more is not settled. The core resolves the holds' settings without the
files the caller's environment names (`PLANWRIGHT_LOCAL_CONFIG`,
`PLANWRIGHT_CONFIG_DEFAULTS`, `PLANWRIGHT_ADOPTER_OVERLAY`), which the script
reads. With the switch off, a launch from such an environment is not compared,
unless the one it names is the personal layer the core reads itself: the trial
counts it apart, as one whose environment names settings files. So it does one
that names another repository in `PLANWRIGHT_REPO_ROOT`. With it on, a bound
set in such a file or repository does not apply.

The trial counts a launch apart, with the reason, where it could not be
compared: the holds moved while both sides were read, one side gave no reading
when asked again, or the comparison's time was up. Only where the store cannot
be written is nothing kept.

The committed comparison (`core/compare/launch-check`) runs `holds` beside
`scripts/launch-holds.sh`, which prints the script's own readings.
