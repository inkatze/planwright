# Service mode

The core runs in one of two modes over the same store and with the same
decisions (core-rewrite REQ-B1.3):

- **Direct**: every core call opens the store itself. Nothing runs between
  calls, so what is due waits for the next one.
- **Service**: one daemon for each user, `planwright service run`, does what
  needs a clock or a process that lasts.

Only timing differs. A hook decides every call itself in both modes and never
asks the daemon what to answer.

## What the daemon does

While its live switch is on:

- **Delivery.** It delivers each prompt, answer and report to its owner's inbox
  within `core_delivery_bound`, and again each `core_redelivery_interval` until
  the owner acknowledges it, save the operator's own answer to a question, which
  is delivered once ([the operator's answers](shadow-hook.md#the-operators-answers)). An item for a session the daemon itself runs is
  also written to that session, each time as a message that opens a turn; one a
  session raised itself is not. An item the operator owns is pushed to them.
- **Escalation.** A prompt or a result its owner neither reads nor answers for
  `mission_control_escalation_window` is raised to the mission control of
  `mission_control_escalation_hub`, and at twice that time pushed to the
  operator through the notification seam (`scripts/fleet-attention.sh notify`).
  With no hub, none live, or the hub the item's own program or its owner, the
  push comes at the first. A push says the item's kind, session, program and how
  long it has waited, and never quotes it.
- **Duties**, each `core_service_duty_interval`: the store's copy when due and
  its retention limits. The core's own turn over a live switch names one slice
  and is not among them ([the live switch](live-switch.md)).
- **Workers.** A worker launched through the daemon is its child, in a control
  group scope of its own where the host has them, so a process that leaves its
  parent is still ended with it. The worker starts on the installed version, and
  an answer to its prompt reaches it whole or is refused with the sender told,
  as one for a worker that has ended is.
- **Stale sessions.** A live session on a version other than the installed one
  is raised to its owner once for each installed version. A daemon run from a
  checkout raises none.

Whether the switch is on or off, the daemon follows updates and answers
`planwright doctor host` and the trial below. When the switch turns off, it
launches no worker, goes on answering those it already runs, and goes on
delivering and escalating what they raise, and what those that have ended since
it started left waiting.

With the switch on and no live daemon serving, the next tool call's hook takes
the inbox's turn itself once its answer is written: the same deliveries, timers
and pushes, later. The call is held while it does, within the hook's time limit.

## Enabling it on a host

`planwright host enable service --approval <record> --commit <sha>` records the
operator's yes, only on an approval record naming the act `host-enable`, the
target `service` and the commit. It installs nothing; the unit files are data
under [`templates/service`](../../templates/service/README.md), the operator's
own to install. Without the yes the daemon exits 3. `host disable`, on a record
naming `host-disable`, withdraws it, and a running daemon stops at its next
turn. The link a unit starts the daemon from goes with the yes: `host disable`
takes it away, and so does a daemon that finds no yes.

`planwright doctor host` prints one line for each capability, `present` or
`lacking` with what was found: the store, the yes, the daemon, control groups,
the sandbox, the notification channel, `claude`, and whether updates can be
followed. A running daemon's failing duties come after, one line each. It
never makes a store, though like every command it migrates an older one it
opens, and what it cannot read is shown as lacking, not as an error.

## The socket

The daemon listens on `daemon.sock` in the store's directory, which only its
user can enter; the socket is its user's alone too, and on Linux each side also
checks the other's user id. The caller is the session the harness names in the
hook payload, or, for a process the daemon started, the worker it belongs to,
whatever the payload says. A field naming a session is not read. The daemon
knows a worker's processes by its control group scope, its parent processes and
its process group; on macOS, and on a Linux host without scopes, by the last two
alone. A caller they give to no worker is an outside caller.

A Linux host has scopes when its user's systemd answers and is 254 or later. The
daemon has `systemd-run` pass a worker's arguments on as they are, by an option
that dates from 254; from 258 one not told so replaces a variable reference in
them by its value. On an older systemd workers run without scopes, held and told
apart as on macOS. `planwright doctor host` says so under `control-groups`.

The daemon refuses a caller it cannot place: one that scope, parents and group
give to two workers, one with more parents than it looks through while it runs a
worker, and one in the scope of a worker it does not run now. An outside caller is refused the operator's name and the name of
any session the daemon runs.

## Following an update

Each `core_service_update_interval` the daemon reads the installed version from
Claude Code's own record. A new one is first proved: its launcher must find,
verify and run its executable, which must fit the store's schema and read its
settings (`planwright service check`, which migrates nothing). On an upgrade
the daemon fetches no executable: a session start does. Then the daemon hands
its workers over, their pipes left open, and becomes the new version in the
same process, so the service manager and the workers see no restart. A version
that is not proved, or cannot be moved to, leaves the daemon where it was, the
reason in `doctor host`. It needs `jq`, and a planwright installed as a plugin;
run from a checkout, it stays there.

A unit starts the daemon from the link `current` beside the store, which the
daemon keeps on its own version. If the daemon was down until the version the
link names was removed, `doctor host` says so; one `planwright service run`
from the installed version, or a new `host enable`, renews the link.

## Its trial

The slice is `service-mode`, off when merged, its window
`core_shadow_window_after_engine`. While the switch is off, a hook that finds a
daemon serving asks it, after its own answer is out, how it would have decided
the same call, and records whether the two agree on outcome, tier, class, input
digest and session. A decision cut short by the time limit, or made by another
version or policy, is compared with nothing. A daemon that fails or is slow
costs the hook up to a second and a note on stderr, never its answer. With no
daemon and the switch off, a hook does nothing for service mode.

A host that has run no daemon therefore gathers no trial and records no check
for an approval to name, so the operator cannot turn the switch on there either
(`planwright live-switch on` refuses), and service mode fires no timer there.
[The core's turn](sessions.md#the-cores-turn) still does, once the session
path's switch is on. One daemon serving a call or two is enough to record the
check.

## Settings

`core_delivery_bound`, `core_redelivery_interval`, `core_service_duty_interval`,
`core_service_update_interval`, the store's limits and the two escalation
settings are in the [options reference](../options-reference.md). They are read
from the shipped defaults and the adopter overlay alone, since one daemon serves
every checkout on the host. A push reads the same two layers, and no planwright
or Claude variable of the calling session or the daemon moves its defaults, its
overlay, how strictly that is read, its Claude directory or its fleet state. A
changed setting reaches a running daemon within an hour and one
`core_service_duty_interval`: the hour is how long a read of the settings is
kept.

## What it does not do yet

No launch goes through the daemon: `Launch` is a call inside
`core/internal/service`, with no operation on the socket. No command reads,
acknowledges or answers an inbox item, so on a live host each but an operator's
answer is delivered again until one does. Approval records are written only
while the `approval-records` switch is on, which it is not yet, so no host can
be enabled until then.
