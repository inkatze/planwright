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
  the owner acknowledges it. An item for a session the daemon itself runs is
  also written to that session.
- **Escalation.** A prompt or a result its owner leaves unanswered for
  `mission_control_escalation_window` is raised to the mission control of
  `mission_control_escalation_hub`, and at twice that time pushed to the
  operator through the notification seam (`scripts/fleet-attention.sh notify`).
  With no hub, or when the hub's mission control is the owner, the push comes at
  the first. The push names the item and never quotes it.
- **Duties**, each `core_service_duty_interval`: the store's copy when due, its
  retention limits, and the core's own turn over the live switches
  ([the live switch](live-switch.md)).
- **Workers.** A worker launched through the daemon is its child, in a control
  group scope of its own where the host has them, so a process that leaves its
  parent is still ended with it. The worker starts on the installed version, and
  an answer to its prompt reaches it whole or is refused with the sender told.
- **Stale sessions.** A live session on a version other than the installed one
  is raised to its owner once.

Whether the switch is on or off, the daemon follows updates and answers
`planwright doctor host` and the trial below.

With the switch on and no daemon serving, the next tool call's hook takes the
inbox's turn itself once its answer is out: the same deliveries, timers and
pushes, later.

## Enabling it on a host

`planwright host enable service --approval <record> --commit <sha>` records the
operator's yes, only on an approval record naming the act `host-enable`, the
target `service` and the commit. It installs nothing; the unit files are data
under [`templates/service`](../../templates/service/README.md), the operator's
own to install. Without the yes the daemon exits 3. `host disable`, on a record
naming `host-disable`, withdraws it, and a running daemon stops at its next
turn.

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
whatever the payload says. A field naming a session is not read. On macOS the
daemon knows its own workers by their parent processes only, so one that left
its parent is judged by its payload.

## Following an update

Each `core_service_update_interval` the daemon reads the installed version from
Claude Code's own record. A new one is first proved: its launcher must find,
verify and run its executable. Then the daemon hands its workers over, their
pipes left open, and becomes the new version in the same process, so the
service manager and the workers see no restart. A version that does not run
leaves the daemon where it was, the reason in `doctor host`. It needs `jq`, and
a planwright installed as a plugin; run from a checkout, it stays there.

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

A host that runs no daemon therefore gathers no trial, and its timers stay off
until the operator turns the switch on.

## Settings

`core_delivery_bound`, `core_redelivery_interval`, `core_service_duty_interval`,
`core_service_update_interval`, the store's limits and the two escalation
settings are in the [options reference](../options-reference.md). They are read
from the shipped defaults and the adopter overlay alone, since one daemon serves
every checkout on the host. A changed setting reaches a running daemon within
two duty intervals.

## What it does not do yet

No launch goes through the daemon: `Launch` is a call inside
`core/internal/service`, with no operation on the socket. Nothing writes
approval records yet, so no host can be enabled until that lands.
