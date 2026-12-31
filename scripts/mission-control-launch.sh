#!/bin/sh
# mission-control-launch.sh — the one launcher for every session kind mission
# control starts, and the verb that retires them. A launch delivers the brief
# (to a repository-changing kind, with the verification cadence), the rules
# in scope, the kind's settings profile, its model tier and its name
# (and to a mission-control session its registry row's token, as
# PLANWRIGHT_MC_TOKEN), then registers owner, kind and scope. `--help` prints
# the usage, the output shapes and the exit codes.
#
# Emits: markdown
#
# POSIX sh; no eval; every input is data. Pathname expansion is disabled.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

me=mission-control-launch
FORMAT=1

script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
# Run from an older cached copy (a path the calling session kept across an
# upgrade), the launcher would write that copy's paths into every brief and
# start the session through that copy's scripts, so the installed one runs.
case $script_dir in
  */plugins/cache/*)
    if [ -f "$script_dir/resolve-installed-roots.sh" ]; then
      own_copy=${script_dir%/scripts}
      fresh_copy=$(/bin/sh "$script_dir/resolve-installed-roots.sh" --fresh "$own_copy" 2>/dev/null </dev/null) || fresh_copy=''
      if [ -n "$fresh_copy" ] && [ "$fresh_copy" != "$own_copy" ] && [ -f "$fresh_copy/scripts/$me.sh" ]; then
        printf '%s\n' "$me: $(printf '%s' "$own_copy" | tr -d '\000-\037\177') is not the installed planwright; running $(printf '%s' "$fresh_copy/scripts/$me.sh" | tr -d '\000-\037\177') instead" >&2
        exec /bin/sh "$fresh_copy/scripts/$me.sh" "$@"
      fi
    fi
    ;;
esac
if [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "$me: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"
[ -r "$script_dir/lock-lib.sh" ] || {
  printf '%s\n' "$me: lock-lib.sh is missing or unreadable (broken install)" >&2
  exit 2
}
# shellcheck source=scripts/lock-lib.sh
. "$script_dir/lock-lib.sh"
[ -r "$script_dir/tmux-identity-lib.sh" ] || {
  printf '%s\n' "$me: tmux-identity-lib.sh is missing or unreadable (broken install)" >&2
  exit 2
}
# shellcheck source=scripts/tmux-identity-lib.sh
. "$script_dir/tmux-identity-lib.sh"
[ -r "$script_dir/launch-holds-lib.sh" ] || {
  printf '%s\n' "$me: launch-holds-lib.sh is missing or unreadable (broken install)" >&2
  exit 2
}
# shellcheck source=scripts/launch-holds-lib.sh
. "$script_dir/launch-holds-lib.sh"
NL='
'

die() {
  printf '%s\n' "$me: $1" >&2
  exit "${2:-2}"
}

help_text() {
  cat <<'EOF'
usage:
  mission-control-launch.sh launch --program <p> --kind <kind> --scope <s>
      [--brief <file>] [--rules <rule-scope>]... [--backend stream-json|tmux]
      [--cwd <abs-dir>] [--repo <abs-dir>] [--operator-asked]
      [--remote-control <name>] [--model <alias>] [--effort <level>]
      [--reserved] [--keep-config-env] [--mise-task-edit] [--lefthook-edit]
      [--spec-branch <branch>] [--pr <number>] [--from-remote]
  mission-control-launch.sh name --program <p> --kind <kind> --scope <s>
  mission-control-launch.sh adopt <name> --scope <s> [--plan]
  mission-control-launch.sh retire <name>|<worker> [--force-parked]
  mission-control-launch.sh reparent <name> --program <dest>
      (--authority <decisions-log id> | --undo)
  mission-control-launch.sh wait <name> --on operator|ci|ready-flip
  mission-control-launch.sh unwait <name>
  mission-control-launch.sh bound
  mission-control-launch.sh list
  mission-control-launch.sh kinds

<kind> is one of `kinds`; <scope> holds letters, digits and . _ = @ : - only,
at most 128. --rules adds a rule-store scope (duty:<id> or repo:<name>);
program rules ride every launch. The rung is --backend, else the
mission_control_launch_backend knob; a --backend other than the knob's
value, or given while the knob cannot be resolved, launches, warned on
stderr naming the knob. Once a program's request ledger is on, a
mission-control --brief must be the one the core generated (mc-handover.sh
launch passes it). A mission-control launch with no --brief opens on
`/planwright:mission-control <p>`; `--backend tmux` makes it an attended
one, in a tmux window. `--remote-control <name>` (mission-control only)
starts that window with Remote Control under the name; the stream-json
rung has no terminal to attach it to, so it drops the flag with a warning.
`--mise-task-edit` (a worker-profile session on the stream-json rung only,
refused otherwise) opts the session in to editing the mise task files inside
its own worktree, under a per-launch settings profile; docs/permission-matcher-model.md
states what that opens.
`--lefthook-edit` (same limits: a worker-profile session on the stream-json
rung only, off by default, recorded in the session record, never read from
config, the checkout or the environment) opts the session in to editing the
lefthook config inside its own worktree (lefthook.<ext>, lefthook/), which
lets it write the commands its own commits and `lefthook run` execute, outside
the command guard; lefthook-local, the dotted
variants, the hook directories, .git and .claude stay closed, and so does
every path outside the worktree. It composes with --mise-task-edit and takes
effect only by relaunch; docs/permission-matcher-model.md ("The lefthook
config opt-in") states what it opens.
`--spec-branch planwright/<spec>/<name>` (a worker-profile session on the
stream-json rung only, and only for the head branch of an open pull request,
checked with gh before the launch) records that spec PR branch in the session
record, so the policy guard lets the session fast-forward its flight branch to
it, sync a worktree holding it with the PR base, and push that clean merge of
the PR base to an amendment or spec-rework branch, and nothing wider; for a
spec's sign-off branch (planwright/<spec>/spec), only a forward merge of the
PR base and the push of it (docs/permission-matcher-model.md).
A stream-json mission-control launch also records the session as a wake
target (scripts/mc-wake.sh target add) and retire removes it, so the
runner's wakes reach a session that loads no mod.

--model and --effort set this one launch's model and effort in place of its
kind's tier; --reserved exempts it from the usage clamps. They write no
knob or overlay and change no other launch. A value outside the allocation
seam's rosters (haiku sonnet opus fable; low medium high) is refused before
anything starts, and so are the flags on the tmux rung, whose tier
offload-dispatch resolves. The choice is recorded in the row's tier field,
in a `reserved` row field, in the allocation ledger (override-model=,
override-effort=, reserved=) and in the worker's state for a relaunch, and
`list` shows it. A tier the usage clamps lower is never silent: an ordinary
launch prints a `tier-note` line saying what it was lowered from and why,
and a --model or --effort the clamps would lower is refused, naming
--reserved. The launcher's environment overlays (PLANWRIGHT_LOCAL_CONFIG,
PLANWRIGHT_CONFIG_DEFAULTS, PLANWRIGHT_ADOPTER_OVERLAY and
PLANWRIGHT_CONFIG_STRICT_OVERLAYS) steer its own tier resolution but are not
handed to the session, which would otherwise keep a one-launch overlay for its
whole life; --keep-config-env hands them on, on purpose (mc-handover.sh
passes it, so a successor reads the program block where its predecessor
did). A tmux window starts from the tmux server's environment, never the
launcher's, so on that rung the kept ones are set on the window's command
line. A --model or --effort on a kind whose tier
is inherited (tower, mission-control, reviewer, ad-hoc) names both.

Before anything is reserved, a launch runs the posture check
(scripts/mc-posture.sh). A mission-control launch checks the posture the
new session starts under: its profile, the user and managed layers, and
the project layer of the directory it starts in. Every other kind, and a
mission control's successor (a caller holding PLANWRIGHT_MC_TOKEN), is held
to the caller's own posture.

--from-remote, which scripts/fleet-remote.sh passes for a launch arriving
from another host, adds a check of the worker about to start: its settings
profile must be byte for byte this install's shipped worker profile, and
that profile's deny list and guard hooks must be in force under the user,
managed and project layers the session loads. It runs before anything is
reserved, and again on the worktree the session starts in. It takes a
worker-profile kind on the stream-json rung only, and neither
--mise-task-edit nor --lefthook-edit, whose profiles are not the shipped one.

The caller's own posture check still applies to such a launch, and a plain
SSH shell fails it, unless this account opted in with the file
~/.config/planwright/accept-remote-launch: a regular file, not a symbolic
link, owned by the account, writable by nobody else, holding exactly the
line `accept-remote-worker-launch 1`. No script writes it. With it, the
launching host's check of its own mission control stands in, and the
launcher says on stderr that this host cannot verify that check ran. A shell
on this account can already start a worker. The file changes nothing for a
launch without the flag, nor for a caller that is itself a session on this
host.

What holds a launch is below. Once the core's launch check is switched on
(docs/core-rewrite/launch-check.md) it judges these holds together, with a hold
on the program's pull requests that are not ready (launch_landing_hold), and
refuses once, naming each that held.

While the program's usage hold lasts
(scripts/mc-usage.sh held) every kind but mission-control is refused unless
--operator-asked marks work the operator asked for; the refusal names the
queue (mc-usage.sh enqueue) that launches it at the window's reset. Each
launch --operator-asked takes past the hold is recorded first, as a
usage-bypass event the reset's report names; one that cannot be recorded
is refused.

Every kind under the worker profile (worker, reviewer, ad-hoc) is also held
by the host-wide bound, fleet_host_max_live_workers: the live sessions of
every program in the shared registry, mission-control sessions left out. The
tower and mission-control profiles run no tests or builds, so tower,
orchestrator and mission-control are never held by it. A session whose only
remaining step is a wait (parked on the operator, or with only CI or a ready
flip outstanding) marks itself with `wait <name> --on operator|ci|ready-flip`
and holds no slot until `unwait <name>`; `bound` prints the limit, the
working count and the waiting count. The refusal names each program and how
many working sessions it holds, and how many waiting ones went uncounted;
--operator-asked goes past it, recorded first as a host-cap-bypass event.

A kind that changes a repository (worker, reviewer, ad-hoc) starts in its
own worktree, never a primary checkout. With no --cwd, the dispatch
machinery creates one in the repository holding --repo (default: the
current directory), on the unit's branch when it exists, off the default
branch otherwise. A scope with one colon, <spec>:task-<id>, names a task
unit (branch planwright/<spec>/task-<id>; a one-colon scope of that shape
outside the task grammar is refused); any other scope gets a flight branch
derived from the name. `--pr <number>` puts a session onto an open pull
request of that repository instead: its branch is the PR's head, read
through gh (a flight branch planwright/flight/<name>-<8 hex> of the
repository itself; a task branch takes its <spec>:task-<id> scope, and any
other head --cwd), never a fresh flight branch
at the base, and the worktree holding that branch is the one reused; with
none, a local branch at the PR's head gets a worktree placed on it, and
anything else is refused. A
worktree already holding that branch is reused only when no live session
runs there: another registered launch, or a process working in it other
than the launcher, its callers and tmux. --cwd names a worktree instead,
accepted only when it is not a primary checkout and no live session uses
it; it takes neither --repo nor a task scope nor --pr. Such a launch's brief, unless
its first line is a skill command (`/<name>`, alone or before a space),
also carries the verification cadence: the in-run points and the
`step-run.sh audit` that readiness repeats. Every other kind starts in
--cwd, else the current directory, and takes no --repo.

The name is derived from program, kind and scope alone, so the same inputs
always name the same session, and a name with a registry row is held until
it is retired. An orchestrator session that runs one step of a plan is
launched with --scope <spec>:task-<id>, the unit scripts/mc-keeper.sh next
prints, so each step has its own name; the scope does not choose the task, so
its brief says which one to dispatch. Under <spec> alone every step gets one
name: the second is refused while the first is registered, and after a retire
starts under the first one's name and reads its records as its own. No output
names a pane, window or attach hint.

reparent moves a live session to another program, as when one program folds
into another: its registry program becomes <dest> and its owner
mission-control:<dest>, so from then on its prompts, stalls and other events
route to <dest>, <dest>'s list shows it and retire works from there. Only
the row is rewritten, under the session's lock; its process, worktree and
branch are never touched. It refuses an unknown session, an unknown or the
same program, a mission-control session (a holder moves by handover), a
launch not yet complete and a row it cannot rewrite. It runs only on the
operator's word: --authority names a record in <dest>'s decisions log whose
act is `fold-in-order` with the source program as its target (one order
covers every live session of that program) or `reparent-yes` with this
session as its target; without one it refuses. A move writes a
session-reparented event to both programs' logs and an undo entry in
<dest>'s log. Reverse it with `mc-kb.sh revert --program <dest> <undo id>`,
which runs `reparent <name> --program <source> --undo`, needs no authority,
works only while the session's current program holds a move of it out of
<source>, and logs no undo entry of its own; revert refuses a second
reversal of one entry. Its exit codes are listed after the others, below.

adopt makes a worker that one of a program's tower, orchestrator or
mission-control sessions (<name>) dispatched on the stream-json rung, outside
this launcher, that program's worker: the row a worker launch of <scope>
would have had, owner and program read from <name>'s row, so list, wait,
unwait and retire take it, its prompts route to the program and the
host-wide bound counts it. Every stream-json session holds its own handle as
PLANWRIGHT_SESSION_HANDLE for this. Run it twice around the dispatch:
--plan first prints the worker's name and owner (the dispatch launches under
that name with PLANWRIGHT_TOWER_ID set to that owner), then, once the worker
runs, the plain form writes the row, refused unless the worker's runtime
directory records <name> as its parent, the worker profile and <scope>. A
launch of this launcher's own records no parent. /orchestrate's meta step
(scripts/orchestrate-meta-step.sh) runs both.

Output, tab separated:
  launch   launch <field> <value> for name, kind, program, owner, scope,
           backend, profile, tier, brief, cwd, and a tier-note where the
           clamps lowered the tier
  reparent reparent <name> moved <source> <dest> undo=<undo id>, with
           unrecorded=<undo,event-<program>> when the move landed but a
           record did not (exit 1)
  name     the name alone
  adopt    adopt <name> adopted <program>; --plan: adopt name|program|owner
           <value>
  retire   retire <name> released|partial released=<classes> held=<classes>,
           over the classes process, pane, registry, attention and row
  wait     wait <name> waiting <reason> (unwait: wait <name> working)
  bound    bound <limit or off> <working count> <waiting count>
  list     <name> <program> <kind> <scope> <backend> <launched epoch>
           <tier> <reserved|->
  kinds    <kind> <profile> <allocation key>

A launch reserves the name with a complete row (backend, launcher pid and a
token) before it starts anything, and a session that started but could not
be recorded is stopped. On tmux it is stopped by the pane id the rung
reported; where the stop is not proven, the row takes the window and pane for
the retire the launch asks for, which finds the session by what started its
pane where they are not known. A mission-control session starts holding that token
as PLANWRIGHT_MC_TOKEN, which no other kind is handed. A retire refuses a session with a live operator, ci or ready-flip wait
(exit 4, naming the wait) unless given --force-parked: a parked session
is waiting on someone, and its finished-looking turn is not a finished
job. A retire refuses a launch still in flight, closes the
process or tmux pane first, and releases the fleet record, the attention row
and the row only once it is gone. On tmux it closes the pane the launch
created and nothing else, so the window closes with it only when nothing else
was split into it; a window left open is named on stderr and the row goes all
the same. The pane is closed only while the tmux server that issued its id
still runs it in the recorded window under the session's name, and counts as
gone once tmux no longer has it or it is no longer that one (another server,
window or name: nothing is closed then and stderr says so). A row that does
not record its window, server and pane (an older launcher's, or a launch's
that died) closes a window of the session's name only while the command tmux
keeps for each of its panes is this session's launch, checked and closed in one
tmux command. Any other pane, or one tmux says nothing about, keeps the whole
window open and untouched. The row follows the session: it is held while a pane
in any window is the session's, or one in a window of its name cannot be told
from it, and released once every pane there was started by something else.
stderr names each window left open and why; nobody has to close it, and a later
retire looks again. When tmux does not answer, the row is held too. So is one
that names no window while a fleet record carries the session's name, since that
record may be a session's still running on another tmux server. The row stays
held while that record is there, and mission control does not clear it yet; a
later planwright is meant to. Meanwhile the name is refused to another launch,
and the session's worktree, if it had one, and the branch checked out there are
refused to another worker, reviewer or ad-hoc launch. A session with no row
(one an older planwright, a /orchestrate outside a program's session or a
hand launch started, named by its worker handle) is retired through its
stream-json runtime directory: the rung's final close, then its fleet
record and attention row, over the classes
process, registry and attention, refused while the rung's own launch,
recover or relaunch of it is in flight; with no such directory either, the
refusal names the headless stop, and a tmux window is left open.

Exit codes: 0 done; 1 the rung failed to start the session (or it started,
could not be recorded, and was stopped), or it started or may have and could
not be closed, so its row stays for a retire, or a retire released only part
of it; 2 usage, an invalid value, or a registry row or launch directory the
launcher cannot read or write; 3 the name is held, a launch or retire of it
is in flight, a live session uses its worktree, another launch is placing
its branch, or a dispatch holds it or cannot say (launch), or there is
neither a row nor a stream-json worker of that name, a launch, recover,
relaunch or another retire of it is in flight, or the caller runs inside
its window or pane (retire); 4 a retire of a session holding a live wait without
--force-parked, or a launch refused before it started: a posture check
(scripts/mc-posture.sh) that failed or did not run, no readable profile, an
unresolvable rung knob with no --backend, no resolvable tier (an
unreachable allocation store or a malformed tier knob), the admission gate
withholding it, the usage hold (or one that cannot be read), an
operator-asked launch past it whose bypass cannot be recorded, the core's
launch check refusing it, or no longer or only now deciding it, a broken
allocation install, a --model or --effort the usage clamps would lower
(--reserved goes past them), a program that is not configured, rules that would not
render, a worktree that could not be created, a named directory that is not
a worktree other than a primary checkout, a worktree path holding a control
character, or any other refusal by the rung.

reparent exits its own way: 0 moved; 1 moved but an undo entry or event
could not be recorded (the output's unrecorded field names which); 2 usage,
an invalid value, --undo with --authority, no --authority, or a row it
cannot read or rewrite; 3 no row of that name, or another launch or retire
of it holds its lock; 4 any other refusal.

adopt exits 0 done; 2 usage, an invalid value, or a row it cannot read or
write; 3 no row of the dispatching session, the worker's name held by a row,
or another launch or retire of it holding its lock; 4 a dispatching session
whose launch is not complete or that runs under the worker profile, or a
worker whose runtime directory does not vouch for it.

wait and unwait exit 0 done; 2 usage or a row they cannot rewrite; 3 no row of
that name, or a launch or retire of it holds its lock; 4 a mission-control
session or one whose launch is not complete. bound exits 0 printed; 2 usage;
4 fleet_host_max_live_workers cannot be resolved to a number or off.
EOF
}

usage() {
  help_text >&2
  exit 2
}

# kind_row <kind> — set K_PROFILE and K_KEY, or return 1 for an unknown kind.
kind_row() {
  case $1 in
    tower) K_PROFILE=tower K_KEY=orchestrate_dispatch ;;
    orchestrator) K_PROFILE=tower K_KEY=bookkeeping ;;
    worker) K_PROFILE=worker K_KEY=execution ;;
    reviewer) K_PROFILE=worker K_KEY=execute_step ;;
    ad-hoc) K_PROFILE=worker K_KEY=offload ;;
    mission-control) K_PROFILE=mission-control K_KEY=orchestrate_dispatch ;;
    *) return 1 ;;
  esac
}
KINDS="tower orchestrator worker reviewer ad-hoc mission-control"

# runs_local_work <profile> — 0 for a kind whose profile can run tests, builds
# or other local work (the worker profile); only those are held by the
# host-wide bound. The tower and mission-control profiles run none, so a kind
# is exempt by the profile it declares in kind_row, never by a list of names.
runs_local_work() {
  [ "$1" = worker ]
}

# changes_repo <kind> — 0 for a kind that starts in its own worktree.
changes_repo() {
  case $1 in
    worker | reviewer | ad-hoc) return 0 ;;
  esac
  return 1
}

valid_program() {
  case $1 in
    [a-z]*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!a-z0-9-]* | *--* | *-) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

valid_scope() {
  case $1 in
    '' | -* | *[!A-Za-z0-9._=@:-]* | . | ..) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

valid_name() {
  case $1 in
    mc-*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# valid_window <id> — a tmux window id: @ and digits only.
valid_window() {
  case $1 in
    @[0-9]*) ;;
    *) return 1 ;;
  esac
  case ${1#@} in
    *[!0-9]*) return 1 ;;
  esac
  [ "${#1}" -le 12 ]
}

sha256_hex() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    return 1
  fi
}

# session_name <program> <kind> <scope> — the brief is left out on purpose:
# a relaunch with a reworded brief must find the name its predecessor holds.
# A program name too long for the readable form falls back to a longer hash.
session_name() {
  sn_h=$(printf '%s\t%s\t%s' "$1" "$2" "$3" | sha256_hex) || die "no SHA-256 tool (sha256sum or shasum) to derive the session name"
  sn_name="mc-$1-$2-$(printf '%s' "$sn_h" | cut -c1-10)"
  [ "${#sn_name}" -le 64 ] || sn_name="mc-$2-$(printf '%s' "$sn_h" | cut -c1-16)"
  printf '%s\n' "$sn_name"
}

# name_held — refuse a launch whose name a row holds. Two steps of one plan
# launched under the plan's name share it, so an orchestrator's refusal says
# how to name a step; one already named by its task is a repeat.
name_held() {
  nh_hint=''
  case $kind:$scope in
    orchestrator:*:task-*) ;;
    orchestrator:*) nh_hint=", or, for another step of the same plan, launch it with --scope <spec>:task-<id>" ;;
  esac
  die "the session name $name is held by a registered session; retire it before launching again$nh_hint" 3
}

# The registry and the composed briefs are runtime state, so they live under
# the fleet home beside the fleet registry, never in the program home.
fleet_root() {
  /bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null
}

fleet_home() {
  FH=$(fleet_root) || die "cannot resolve the fleet home for the launcher's registry"
  case $FH in
    /*) ;;
    *) die "the fleet home is not an absolute path" ;;
  esac
  REG="$FH/mission-control/sessions"
  LAUNCHES="$FH/mission-control/launch"
}

# private_dir <dir> — create it owner-only; refuse a symbolic link.
private_dir() {
  [ ! -L "$1" ] || die "refusing $(sanitize_printable "$1"): a symbolic link"
  (umask 077 && mkdir -p -- "$1") 2>/dev/null || die "cannot create $(sanitize_printable "$1")"
  chmod -- 700 "$1" 2>/dev/null || :
}

# row_check <file> — refuse a row whose format this launcher does not know.
row_check() {
  row_format_ok "$1" \
    || die "refusing the registry row $(sanitize_printable "$1"): its format field is $(sanitize_printable "$(row_get "$1" format)" missing), not $FORMAT" 2
}

# A mission-control launch resolves the rung for its posture check and
# again for the launch; the knob is read, and an override warned, once.
resolve_backend() {
  [ -z "${rb_done:-}" ] || return 0
  rb_done=1
  if ! rb_knob=$(/bin/sh "$script_dir/resolve-config-knob.sh" --key mission_control_launch_backend \
    --type enum --values 'stream-json tmux' --fallback stream-json </dev/null); then
    [ -n "$backend" ] || die "cannot resolve mission_control_launch_backend" 4
    printf '%s\n' "$me: warning: --backend $backend is used unchecked: mission_control_launch_backend could not be resolved" >&2
    return 0
  fi
  if [ -z "$backend" ]; then
    backend=$rb_knob
    return 0
  fi
  # A per-call rung away from the knob is how a predecessor's habit
  # outlives the setting, so say so; the caller's choice still stands.
  [ "$rb_knob" = "$backend" ] \
    || printf '%s\n' "$me: warning: --backend $backend overrides mission_control_launch_backend ($rb_knob) for this launch; drop the flag to follow the knob" >&2
}

# name_lock <name> — hold the per-name lock a launch's reservation and a whole
# retire take, so neither acts on a row the other is changing.
name_lock() {
  private_dir "$FH/mission-control/locks"
  pw_lock_trap_install
  pw_lock_try "$FH/mission-control/locks/$1"
  case $? in
    0) ;;
    1) die "another launch or retire of $1 is in flight" 3 ;;
    *) die "cannot take the lock for $1" 2 ;;
  esac
  NAME_LOCK="$FH/mission-control/locks/$1"
}

name_unlock() {
  [ -z "${NAME_LOCK:-}" ] || pw_lock_release "$NAME_LOCK" || :
  NAME_LOCK=''
}

new_token() {
  nt=$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n') || nt=''
  [ -n "$nt" ] || nt=$(date +%s)
  printf '%s-%s\n' "$$" "$nt"
}

# refresh_row_copy <name> <row> <backend>: keep a stream-json worker's copy
# of its row (what a recover restores a lost row from) current: every writer of
# the row calls it after the row lands. Owner-only mode, like the row, which
# carries the token. Best effort: a missing copy makes a recover refuse, never
# restore stale values.
refresh_row_copy() {
  [ "$3" = stream-json ] || return 0
  rc_dir="$FH/streamjson/$1"
  [ -d "$rc_dir" ] && [ ! -L "$rc_dir" ] || return 0
  (umask 077 && cp -- "$2" "$rc_dir/launcher-row.tmp.$$" && mv -f "$rc_dir/launcher-row.tmp.$$" "$rc_dir/launcher-row") 2>/dev/null \
    || rm -f "$rc_dir/launcher-row.tmp.$$" "$rc_dir/launcher-row"
  return 0
}

# row_write <row> <token> <state> — write the row from the launch variables,
# into a temporary file renamed over the row only while the row on disk is
# still this launch's (it carries <token>).
row_write() {
  rw_tmp="$1.tmp.$$"
  if ! (umask 077 && {
    printf 'format\t%s\n' "$FORMAT"
    printf 'name\t%s\n' "$name"
    printf 'state\t%s\n' "$3"
    printf 'token\t%s\n' "$2"
    printf 'pid\t%s\n' "$$"
    printf 'program\t%s\n' "$program"
    printf 'owner\t%s\n' "$owner"
    printf 'kind\t%s\n' "$kind"
    printf 'scope\t%s\n' "$scope"
    printf 'backend\t%s\n' "$backend"
    printf 'handle\t%s\n' "$handle"
    printf 'server\t%s\n' "${tmux_server:--}"
    printf 'pane\t%s\n' "${tmux_pane:--}"
    printf 'profile\t%s\n' "$profile"
    printf 'tier\t%s\n' "$tier"
    printf 'reserved\t%s\n' "$([ "${ovr_reserved:-0}" = 1 ] && echo yes || echo -)"
    printf 'brief\t%s\n' "$composed"
    printf 'cwd\t%s\n' "${cwd:--}"
    printf 'task\t%s\n' "${task:--}"
    printf 'primary\t%s\n' "${placed_primary:--}"
    printf 'marker\t%s\n' "${PLACED_MARKER:--}"
    printf 'launched\t%s\n' "$launched"
    printf 'seq\t%s\n' "${rsv_seq:--}"
  } >"$rw_tmp"); then
    rm -f "$rw_tmp"
    return 1
  fi
  # A non-empty row is rewritten only while it is still this launch's; a
  # launched row is never created where a retire removed the reservation.
  if [ -s "$1" ] && [ "$(row_get "$1" token)" != "$2" ]; then
    rm -f "$rw_tmp"
    return 1
  fi
  if [ "$3" = launched ] && [ ! -s "$1" ]; then
    rm -f "$rw_tmp"
    return 1
  fi
  mv -f -- "$rw_tmp" "$1" || {
    rm -f "$rw_tmp"
    return 1
  }
  [ "$3" != launched ] || refresh_row_copy "$name" "$1" "$backend"
}

# stop_session <backend> <handle> — close a session this launch started; 0
# only on proof it is gone.
stop_session() {
  case $1 in
    stream-json)
      ss_out=$(/bin/sh "$script_dir/fleet-streamjson.sh" stop "$2" --final </dev/null 2>/dev/null)
      ss_rc=$?
      case $ss_out in
        "stop $2 stopped "* | "stop $2 already-closed") return 0 ;;
      esac
      # An unknown worker never got a state directory: nothing ran.
      [ "$ss_rc" = 2 ] && [ ! -d "$FH/streamjson/$2" ] && return 0
      return 1
      ;;
    tmux)
      release_pane "$name" "$2" "${tmux_server:--}" "${tmux_pane:--}" "${composed:--}"
      return
      ;;
  esac
  return 1
}

# fleet_marker_named <name> — 0 when a fleet registry marker was written for a
# tmux window dispatched under the session name <name>.
fleet_marker_named() {
  set +f
  set -- "$1" "$FH/dispatch-markers"/@*
  set -f
  fm_name=$1
  shift
  for fm_file in "$@"; do
    [ -f "$fm_file" ] && [ ! -L "$fm_file" ] || continue
    N=$fm_name awk -F '\t' '
      { for (i = 1; i <= NF; i++) if (split($i, w, " ") == 5 && w[1] == "tmux-window" && w[5] == ENVIRON["N"]) f = 1 }
      END { exit !f }' "$fm_file" 2>/dev/null && return 0
  done
  return 1
}

# release_fleet_entry <name> <handle> — retire the fleet registry marker the
# rung wrote under <handle> and clear the session's attention row; 0 only
# when both are gone.
release_fleet_entry() {
  rf_marker="$FH/dispatch-markers/$2"
  if [ "$2" != - ] && { [ -e "$rf_marker" ] || [ -L "$rf_marker" ]; }; then
    rf_fields=$(cat "$rf_marker" 2>/dev/null) || rf_fields=''
    /bin/sh "$script_dir/fleet-register.sh" --retire-marker "$rf_marker" --expect "$rf_fields" >/dev/null 2>&1 </dev/null || :
    if [ -e "$rf_marker" ] || [ -L "$rf_marker" ]; then return 1; fi
  fi
  /bin/sh "$script_dir/fleet-attention.sh" clear "$1" >/dev/null 2>&1 </dev/null
}

# primary_checkout <dir> — print the physical primary checkout of the
# repository holding <dir>; 1 when there is none (no repository, or a bare one).
primary_checkout() {
  pc_common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null </dev/null) || return 1
  case $pc_common in
    */.git) ;;
    *) return 1 ;;
  esac
  (cd "${pc_common%/.git}" 2>/dev/null && pwd -P)
}

# is_linked_worktree <dir> — 0 when the physical <dir> is the top of a git
# worktree other than its repository's primary checkout.
is_linked_worktree() {
  lw_top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null </dev/null) || return 1
  lw_top=$(cd "$lw_top" 2>/dev/null && pwd -P) || return 1
  [ "$lw_top" = "$1" ] || return 1
  lw_git=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null </dev/null) || return 1
  lw_common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null </dev/null) || return 1
  [ "$lw_git" != "$lw_common" ]
}

# branch_holder <primary> <branch> — print the physical worktree that has
# <branch> checked out, empty when none does or its directory is gone (git
# still lists a worktree deleted by hand); 1 when the list cannot be read.
branch_holder() {
  bh_list=$(git -C "$1" worktree list --porcelain 2>/dev/null </dev/null) || return 1
  bh_path=$(printf '%s\n' "$bh_list" | WANT="branch refs/heads/$2" awk '
    index($0, "worktree ") == 1 { p = substr($0, 10) }
    $0 == ENVIRON["WANT"] { print p; exit }')
  [ -n "$bh_path" ] || return 0
  (cd "$bh_path" 2>/dev/null && pwd -P) || :
}

# own_pids — print this process and its ancestors, which run wherever the
# caller does and are not a session using the directory.
own_pids() {
  op_pid=$$
  op_n=0
  while [ -n "$op_pid" ] && [ "$op_pid" -gt 1 ] 2>/dev/null && [ "$op_n" -lt 64 ]; do
    printf '%s\n' "$op_pid"
    # busybox ps has no -p; procfs gives the parent wherever it exists. The
    # command name may hold spaces and parentheses, so fields count from the
    # last one.
    if [ -r "/proc/$op_pid/stat" ]; then
      op_pid=$(sed 's/.*) //' "/proc/$op_pid/stat" 2>/dev/null | cut -d' ' -f2)
    else
      op_pid=$(ps -o ppid= -p "$op_pid" 2>/dev/null | tr -d ' ')
    fi
    op_n=$((op_n + 1))
  done
}

# dir_users <dir> — print the pid of every visible process whose working
# directory is <dir> or below it; 1 when the process table will not show this
# process its own, so nothing it lists can be trusted as complete.
dir_users() {
  # Its own helpers would otherwise inherit the caller's directory.
  cd / || return 1
  if [ -L /proc/self/cwd ]; then
    # A procfs that will not show this process its own working directory
    # shows none of the operator's either.
    readlink "/proc/$$/cwd" >/dev/null 2>&1 || return 1
    # One find over procfs: a readlink per process costs seconds on a busy
    # host. The path is escaped so -lname matches it literally.
    if [ -n "$(find "/proc/$$/cwd" -prune -lname '*' 2>/dev/null)" ]; then
      du_glob=$(printf '%s' "$1" | sed 's/[][*?\\]/\\&/g')
      find /proc -mindepth 2 -maxdepth 2 -name cwd \( -lname "$du_glob" -o -lname "$du_glob/*" \) 2>/dev/null \
        | awk -F / '$3 ~ /^[0-9]+$/ { print $3 }'
      return 0
    fi
    # busybox find has no -lname, and a failed find reads as no live user.
    du_d=$1
    set +f
    set -- /proc/[0-9]*/cwd
    set -f
    for du_c in "$@"; do
      du_t=$(readlink "$du_c" 2>/dev/null) || continue
      case $du_t in
        "$du_d" | "$du_d"/*)
          du_p=${du_c#/proc/}
          printf '%s\n' "${du_p%/cwd}"
          ;;
      esac
    done
    return 0
  fi
  command -v lsof >/dev/null 2>&1 || return 1
  du_out=$(lsof -a -d cwd -F pn 2>/dev/null </dev/null)
  [ -n "$du_out" ] || return 1
  printf '%s\n' "$du_out" | D="$1/" awk '
    /^p/ { pid = substr($0, 2) }
    /^n/ { c = substr($0, 2) "/"; if (index(c, ENVIRON["D"]) == 1) print pid }'
}

# live_in <dir> — 0 when a live session may run in <dir>, naming it in
# LIVE_BY: another registered launch there, or a process working in it other
# than this launch's own and a tmux server or client (which keep the
# directory they were started from). A process table that cannot be read
# cannot tell, which counts as live.
live_in() {
  LIVE_BY=''
  set +f
  set -- "$1" "$REG"/mc-*
  set -f
  li_d=$1
  shift
  for li_f in "$@"; do
    [ -f "$li_f" ] && [ ! -L "$li_f" ] || continue
    case ${li_f##*/} in "$name" | *.tmp.*) continue ;; esac
    if ! li_c=$(row_get "$li_f" cwd 2>/dev/null); then
      [ -e "$li_f" ] || continue
      LIVE_BY="the session of the unreadable row ${li_f##*/}"
      return 0
    fi
    case $li_c in
      "$li_d" | "$li_d"/*)
        LIVE_BY="session ${li_f##*/}"
        return 0
        ;;
    esac
  done
  if ! li_users=$(dir_users "$li_d"); then
    LIVE_BY="an unknown session (this host's process directories cannot be read)"
    return 0
  fi
  [ -n "$li_users" ] || return 1
  li_own=$(own_pids)
  for li_p in $li_users; do
    case "$NL$li_own$NL" in *"$NL$li_p$NL"*) continue ;; esac
    # Skipped only on proof it is gone since the scan; a ps that cannot
    # answer leaves it live.
    if [ -d /proc/self ]; then
      [ -e "/proc/$li_p" ] || continue
    fi
    if li_comm=$(ps -o comm= -p "$li_p" 2>/dev/null); then
      case ${li_comm##*/} in tmux*) continue ;; esac
    elif [ ! -d /proc/self ] && ps -o comm= -p "$$" >/dev/null 2>&1; then
      continue
    fi
    LIVE_BY="process $li_p"
    return 0
  done
  return 1
}

# marker_cmd write|clear <primary> <spec>/<id> — write or clear the unit's
# dispatch marker in the spec root of the repository at <primary>.
marker_cmd() {
  mk_root=$(cd -- "$2" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" spec 2>/dev/null </dev/null) \
    || return 1
  /bin/sh "$script_dir/orchestrate-marker.sh" "$1" "$mk_root/${3%/*}" "${3#*/}" >/dev/null 2>&1 </dev/null
}

# branch_lock <primary> <branch> — hold the lock placement takes for one
# branch: two names can share a branch, so the name lock alone would let both
# start in one worktree. Released once the row records cwd.
branch_lock() {
  bl_hash=$(printf '%s\t%s' "$1" "$2" | sha256_hex) && [ -n "$bl_hash" ] \
    || refuse "refusing to launch $name: no SHA-256 tool to key the branch lock" 2
  placed_primary=$1
  BRANCH_LOCK="$FH/mission-control/locks/branch-$(printf '%s' "$bl_hash" | cut -c1-16)"
  pw_lock_try "$BRANCH_LOCK"
  case $? in
    0) ;;
    1) refuse "refusing to launch $name: another launch is placing $2" 3 ;;
    *) refuse "refusing to launch $name: cannot take the lock for $2" 2 ;;
  esac
}

# flight_id — the flight a launch with no unit of its own runs as. Derived
# from the name, so a relaunch finds the branch its predecessor started; eight
# hex digits are the flight-id grammar's uid.
flight_id() {
  printf '%s-%s\n' "${name%-*}" "$(printf '%s' "${name##*-}" | cut -c1-8)"
}

# forge_gh <arg>...: gh, asked in a $(...) about the directory it runs in once
# the core decides launches.
forge_gh() {
  [ "$core_decides" = 0 ] || unset GH_REPO GH_HOST
  gh "$@"
}

# launch_place — lp_branch the branch the launch will work on and lp_dir a
# checkout of its repository, before place_worktree decides on either; both
# empty for a kind that changes no repository. Only a flight branch is brought
# to the spec's, so a task and a worktree on any other branch keep their own.
launch_place() {
  lp_branch='' lp_dir=''
  changes_repo "$kind" || return 0
  lp_dir=${cwd:-${repo:-$(pwd -P)}}
  if [ -n "$cwd" ]; then
    lp_branch=$(git -C "$cwd" symbolic-ref -q --short HEAD 2>/dev/null </dev/null) || lp_branch=''
    case $spec_branch:$lp_branch in
      :*) ;;
      *:planwright/flight/*) lp_branch=$spec_branch ;;
    esac
  elif [ -n "$task" ]; then
    lp_branch="planwright/${task%/*}/task-${task#*/}"
  elif [ -n "$spec_branch" ]; then
    lp_branch=$spec_branch
  else
    lp_branch=${pr_branch:-planwright/flight/$(flight_id)}
  fi
}

# place_worktree — set cwd to the worktree a repository-changing launch runs
# in, or refuse the launch. Runs under the reservation, so refuse releases
# it; on success it holds the branch lock until the caller has recorded cwd.
place_worktree() {
  if [ -n "$cwd" ]; then
    is_linked_worktree "$cwd" \
      || refuse "refusing to launch $name in $(sanitize_printable "$cwd"): a $kind starts in a worktree other than a primary checkout" 4
    pw_primary=$(primary_checkout "$cwd") || refuse "refusing to launch $name: cannot find the repository of $(sanitize_printable "$cwd")" 4
    pw_branch=$(git -C "$cwd" symbolic-ref -q HEAD 2>/dev/null </dev/null) || pw_branch="detached:$cwd"
    branch_lock "$pw_primary" "${pw_branch#refs/heads/}"
    ! live_in "$cwd" || refuse "refusing to launch $name: $LIVE_BY runs in $(sanitize_printable "$cwd")" 3
    return 0
  fi
  pw_from=${repo:-$(pwd -P)}
  pw_primary=$(primary_checkout "$pw_from") \
    || refuse "refusing to launch $name: $(sanitize_printable "$pw_from") is in no repository with a primary checkout to create its worktree from" 4
  # Both branch shapes are fleet-dispatch-worktree.sh's; keep them in step.
  if [ -n "$task" ]; then
    pw_branch="planwright/${task%/*}/task-${task#*/}"
    set -- dispatch "${task%/*}" "${task#*/}"
  elif [ -n "$pr_branch" ]; then
    # A pull request's own branch: the worktree holding it is reused below,
    # and with none a local flight branch is adopted onto a placed worktree.
    # A fresh branch at the base would start the PR's work over.
    pw_branch=$pr_branch
    set -- dispatch --flight "${pr_branch#planwright/flight/}"
  else
    pw_flight=$(flight_id)
    pw_branch="planwright/flight/$pw_flight"
    set -- dispatch --flight "$pw_flight"
  fi
  branch_lock "$pw_primary" "$pw_branch"
  pw_held=$(branch_holder "$pw_primary" "$pw_branch") \
    || refuse "refusing to launch $name: cannot read the worktree list of $(sanitize_printable "$pw_primary")" 4
  if [ -n "$pw_held" ]; then
    [ "$pw_held" != "$pw_primary" ] \
      || refuse "refusing to launch $name: $pw_branch is checked out in the primary checkout" 4
    is_linked_worktree "$pw_held" \
      || refuse "refusing to launch $name: $(sanitize_printable "$pw_held"), which holds $pw_branch, is not a worktree of its own" 4
    ! live_in "$pw_held" \
      || refuse "refusing to launch $name: $LIVE_BY runs in $(sanitize_printable "$pw_held"), which holds $pw_branch" 3
    cwd=$pw_held
    # A reused task worktree is marked in flight as a placed one is.
    if [ -n "$task" ]; then
      if marker_cmd write "$pw_primary" "$task"; then
        PLACED_MARKER=1
      else
        printf '%s\n' "$me: the dispatch marker for $task was not written; the unit may read as not in flight" >&2
      fi
    fi
    return 0
  fi
  if [ -n "$pr_branch" ]; then
    pw_tip=$(git -C "$pw_primary" rev-parse --verify --quiet "refs/heads/$pr_branch^{commit}" </dev/null) \
      || refuse "refusing to launch $name: no worktree holds $pr_branch, the head of pull request #$pr, and no local branch of that name exists to place one on; fetch it (git fetch origin $pr_branch:$pr_branch) and launch again" 4
    # A stale local branch would start the session behind its own PR.
    [ "$pw_tip" = "$pr_oid" ] \
      || refuse "refusing to launch $name: the local $pr_branch is at $(printf '%s' "$pw_tip" | cut -c1-12), not at pull request #$pr's head ($(printf '%s' "$pr_oid" | cut -c1-12)); update it (git fetch origin $pr_branch:$pr_branch) and launch again" 4
  fi
  pw_out=$(cd "$pw_primary" && /bin/sh "$script_dir/fleet-dispatch-worktree.sh" "$@" \
    --repo-root "$pw_primary" --no-attach </dev/null)
  pw_rc=$?
  # A task placement has written the unit's dispatch marker by now.
  [ "$pw_rc" != 0 ] || [ -z "$task" ] || PLACED_MARKER=1
  case $pw_rc in
    0) ;;
    3) refuse "refusing to launch $name: a dispatch holds $pw_branch, or cannot say whether one does (fleet-dispatch-worktree exit 3)" 3 ;;
    *) refuse "refusing to launch $name: its worktree could not be created (fleet-dispatch-worktree exit $pw_rc)" 4 ;;
  esac
  pw_wt=$(printf '%s\n' "$pw_out" | awk -F '\t' '$1 == "dispatch" && $2 == "worktree" { print $3; exit }')
  if [ -z "$pw_wt" ] || ! cwd=$(cd "$pw_wt" 2>/dev/null && pwd -P); then
    refuse "refusing to launch $name: the dispatch machinery reported no worktree" 4
  fi
}

# cadence_section <name> [<spec>/<id>] — the configured cadence a
# repository-changing session runs, by reference to the one procedure that
# fires it, with the mappings its unit needs, and the audit readiness repeats.
cadence_section() {
  cs_root=$(cd "$script_dir/.." && pwd -P) || return 1
  if [ -n "${2:-}" ]; then
    cs_unit="task ${2#*/} of spec ${2%/*}"
    cs_ctx="\`PLANWRIGHT_STEP_UNIT_KIND=task\`, spec id \`${2%/*}\`, task id \`${2#*/}\`"
  else
    cs_unit="a specless session"
    cs_ctx="\`PLANWRIGHT_STEP_UNIT_KIND=flight\`, empty spec and task ids"
    # A --cwd worktree on a spec or task branch takes its kind from the
    # branch (scripts/step-context.sh), which refuses an exported `flight`.
    cs_br=${pw_branch:-}
    case ${cs_br#refs/heads/} in
      planwright/flight/* | planwright/*/*/*) ;;
      planwright/?*/spec | planwright/?*/task-?*)
        cs_ctx="the spec id and any task ids the worktree's branch names, and no unit kind"
        ;;
    esac
  fi
  cat <<EOF

## Verification cadence

This session changes a repository, so it runs the configured cadence. Fire
every in-run point (\`pre-implementation\`, \`pre-ci\`, \`convergence\`,
\`pre-pr\`, \`post-pr\`) at its moment by \`/execute-task\`'s *Points*
procedure, read from \`$cs_root/skills/execute-task/SKILL.md\`, with these
mappings for $cs_unit:

- Resolve every point \`--unattended\`, under \`$cs_root/scripts/\`.
- Export $cs_ctx (and a PR number once one exists). step-run.sh and
  step-record.sh derive the worktree, the branch and, from a planwright
  branch name, the unit kind, refuse an exported value that disagrees with
  git, and take base branch \`main\` unless one is exported; an isolated
  step's launch tier takes the unit \`mission-control:$1\`.
- Wherever the procedure parks or stops the unit, stop and report the point,
  the step and what it printed to mission control instead; write nothing to
  any \`tasks.md\` or other spec state.

Before the push, run \`$cs_root/scripts/step-run.sh audit --through pre-pr\`;
before reporting the PR done, \`$cs_root/scripts/step-run.sh audit --through post-pr --base origin/<base branch>\`.
Close every gap it names first, except a post-pr gap on a draft whose readiness
reads request-review: that waits on the bot review a review request fires, and the flip comes only after it. Mission control's
readiness check runs the same audit and refuses a PR with any other gap. The PR body carries the rendered
records (\`$cs_root/scripts/step-record.sh render\`) in a \`<details>\` block.

While the only thing left is a wait (an operator question, or CI or a ready
flip outstanding), run \`$cs_root/scripts/mission-control-launch.sh wait $1 --on <why>\`,
with \`<why>\` being operator, ci or ready-flip, so the host session bound does not
count you, and run \`$cs_root/scripts/mission-control-launch.sh unwait $1\`
before working again. Exit 3 can mean the name is
locked for a moment: run it again a few times; a 3 that persists means the
name is wrong.

Run git from this worktree as your working directory, never with
\`git -C <dir>\` (denied before push, commit and reset). For the worktree acts
plain git is denied on your own unit branch, run
\`$cs_root/scripts/worker-branch-sync.sh\` as its own command:
\`reset origin/<branch>\` resets the clean worktree to the fetched remote
branch, dropping local commits; \`ff <sha>\` fast-forwards to a descendant
commit; \`push --force-with-lease=<branch>:<sha> --force-if-includes\`
publishes a rewrite of the branch while its PR is a draft, leased on the tip
the rewrite started from, only where your launch record allows
draft_rewrite; otherwise a pushed branch takes new commits. Its \`--help\`
states what it refuses.
EOF
}

# valid_task <spec>/<id> — the unit grammar fleet-dispatch-worktree.sh
# enforces, checked here so a bad value is a usage error.
valid_task() {
  case $1 in
    */*/* | *[!a-z0-9./-]*) return 1 ;;
    */*) ;;
    *) return 1 ;;
  esac
  vt_spec=${1%/*} vt_id=${1#*/}
  case $vt_spec in
    '' | [!a-z0-9]* | *[!a-z0-9-]* | flight) return 1 ;;
  esac
  [ "${#vt_spec}" -le 64 ] || return 1
  case $vt_id in
    '' | *[!0-9.]* | .* | *. | *.*.*) return 1 ;;
  esac
}

# abs_dir <flag> <path> — print the physical directory, or die naming the
# flag. A control character would forge a line of the registry row.
abs_dir() {
  case $2 in
    /*) ;;
    *) die "$1 must be an absolute path" ;;
  esac
  ad_dir=$(cd -- "$2" 2>/dev/null && pwd -P) || die "$1 is not an existing directory"
  case $ad_dir in
    *[[:cntrl:]]*) die "refusing $1: its path holds a control character" ;;
  esac
  printf '%s\n' "$ad_dir"
}

# valid_alloc_value <model|effort> <value>: 0 when the allocation seam's
# roster holds the value (allocation-ladder.sh owns the rosters).
valid_alloc_value() {
  [ -n "$2" ] || return 1
  (
    # shellcheck source=scripts/allocation-ladder.sh
    . "$script_dir/allocation-ladder.sh" || exit 1
    case $1 in
      model) alloc_model_rank "$2" ;;
      *) alloc_effort_rank "$2" ;;
    esac
  ) >/dev/null 2>&1
}

# posture_run <command...> — run a posture check; on anything but a pass,
# return 1 with the reason in pg_why.
posture_run() {
  pg_why=''
  pg_out=$("$@" </dev/null 2>&1)
  case $? in
    0) return 0 ;;
    1) pg_why="the posture check failed: $(sanitize_printable "$(printf '%s\n' "$pg_out" | awk -F '\t' '$2 == "fail" { print $3; exit }')")" ;;
    *) pg_why="the posture check did not run: $(sanitize_printable "$pg_out")" ;;
  esac
  return 1
}

# posture_gate <command...> — run a posture check; die on anything but a pass.
posture_gate() {
  posture_run "$@" || die "refusing to launch: $pg_why" 4
}

# remote_launch_accepted — 0 when this account opted in to worker launches from
# another host and the caller is no session here; else 1 with why in ra_why.
remote_launch_accepted() {
  ra_file="${HOME:-}/.config/planwright/accept-remote-launch"
  ra_name=$(sanitize_printable "$ra_file")
  if [ -n "${CLAUDECODE:-}${PLANWRIGHT_SESSION_HANDLE:-}${PLANWRIGHT_WORKER_HANDLE:-}${PLANWRIGHT_MC_TOKEN:-}" ]; then
    ra_why="the caller is a session on this host"
  elif [ -L "$ra_file" ]; then
    ra_why="$ra_name is a symbolic link"
  elif [ ! -e "$ra_file" ]; then
    ra_why="there is no $ra_name"
  elif [ ! -f "$ra_file" ]; then
    ra_why="$ra_name is not a regular file"
  elif ra_loose=$(find "$ra_file" -prune \( ! -user "$(id -u)" -o -perm -020 -o -perm -002 \) -print 2>&1) && [ -z "$ra_loose" ]; then
    printf '%s\n' 'accept-remote-worker-launch 1' | cmp -s - "$ra_file" && return 0
    ra_why="$ra_name does not hold exactly the line 'accept-remote-worker-launch 1'"
  else
    ra_why="$ra_name must belong to this account and be writable by nobody else"
  fi
  return 1
}

# worker_posture <dir> — for a launch from another host: 0 when a worker
# started in <dir> runs under the shipped worker profile with its deny list
# and guard hooks in force; else 1 with the reason in pg_why. The profile and
# the plugin root are read in <dir>, as the stream-json rung reads them: which
# install is current can depend on the directory.
worker_posture() {
  if ! wp_profile=$(cd -- "$1" 2>/dev/null && /bin/sh "$script_dir/fleet-launch-profile.sh" worker </dev/null 2>/dev/null); then
    pg_why="no worker settings profile resolves in $(sanitize_printable "$1")"
    return 1
  fi
  if ! cmp -s "$wp_profile" "$script_dir/../config/worker-settings.json"; then
    pg_why="its settings profile $(sanitize_printable "$wp_profile") is not this install's shipped worker profile"
    return 1
  fi
  wp_root=$(cd -- "$1" 2>/dev/null && /bin/sh "$script_dir/fleet-dispatch-env.sh" --print </dev/null 2>/dev/null \
    | sed -n 's/^CLAUDE_PLUGIN_ROOT=//p' | head -n 1)
  posture_run env -u PLANWRIGHT_MC_TOKEN CLAUDE_PLUGIN_ROOT="$wp_root" \
    /bin/bash "$script_dir/mc-posture.sh" check --floor worker --settings "$wp_profile" --project "$1"
}

# --------------------------------------------------------------------------

# generated_brief: refuse a mission control's brief that is not the one the
# core generated for its program, once that program's request ledger is on. The
# core reads the store and its switch first.
generated_brief() {
  gb_core="$script_dir/../libexec/planwright"
  [ -x "$gb_core" ] || return 0
  gb_rc=0
  gb_said=$(PLANWRIGHT_CORE_NO_FETCH=1 "$gb_core" handover is-brief --program "$program" --file "$brief" 2>&1 </dev/null) || gb_rc=$?
  case $gb_rc in
    0 | 2 | 69) ;;
    *) die "refusing the --brief: $(sanitize_printable "$(printf '%s\n' "$gb_said" | tail -n 1)")" ;;
  esac
}

cmd_launch() {
  program='' kind='' scope='' brief='' backend='' cwd='' rules='' repo='' task='' operator_asked=0
  remote_control='' rc_given=0 mise_edit=0 lefthook_edit=0 spec_branch='' ovr_model='' ovr_effort='' ovr_reserved=0 keep_env=''
  pr='' pr_branch='' pr_oid='' pr_ok=0 from_remote=0
  PLACED_MARKER='' BRANCH_LOCK='' placed_primary=''
  while [ "$#" -gt 0 ]; do
    case $1 in
      --program | --kind | --scope | --brief | --backend | --cwd | --rules | --repo | --remote-control)
        [ "$#" -ge 2 ] || usage
        case $1 in
          --program) program=$2 ;;
          --kind) kind=$2 ;;
          --scope) scope=$2 ;;
          --brief) brief=$2 ;;
          --backend) backend=$2 ;;
          --cwd) cwd=$2 ;;
          --repo) repo=$2 ;;
          --remote-control)
            remote_control=$2
            rc_given=1
            ;;
          --rules)
            case $2 in
              duty:* | repo:*) ;;
              *) die "--rules takes a duty:<id> or repo:<name> rule scope" ;;
            esac
            valid_scope "$2" || die "refusing the rule scope '$(sanitize_printable "$2")'"
            rules="$rules $2"
            ;;
        esac
        shift 2
        ;;
      --operator-asked)
        operator_asked=1
        shift
        ;;
      --mise-task-edit)
        mise_edit=1
        shift
        ;;
      --lefthook-edit)
        lefthook_edit=1
        shift
        ;;
      --spec-branch)
        [ "$#" -ge 2 ] && [ -z "$spec_branch" ] || die "--spec-branch takes one planwright/<spec>/<name> branch, once"
        spec_branch=$2
        shift 2
        ;;
      --pr)
        [ "$#" -ge 2 ] && [ -z "$pr" ] || die "--pr takes one pull request number, once"
        case $2 in
          '' | 0* | *[!0-9]*) die "--pr takes a pull request number (digits, no leading zero)" ;;
        esac
        [ "${#2}" -le 9 ] || die "--pr takes a pull request number of at most nine digits"
        pr=$2
        shift 2
        ;;
      --from-remote)
        from_remote=1
        shift
        ;;
      --reserved)
        ovr_reserved=1
        shift
        ;;
      --keep-config-env)
        keep_env=--keep-config-env
        shift
        ;;
      --model | --effort)
        [ "$#" -ge 2 ] || usage
        # The allocation seam's own rosters decide, so this never drifts.
        if [ "$1" = --model ]; then
          valid_alloc_value model "$2" || die "refusing --model '$(sanitize_printable "$2")': not one of haiku sonnet opus fable"
          ovr_model=$2
        else
          valid_alloc_value effort "$2" || die "refusing --effort '$(sanitize_printable "$2")': not one of low medium high"
          ovr_effort=$2
        fi
        shift 2
        ;;
      *) usage ;;
    esac
  done
  valid_program "$program" || die "refusing the program name '$(sanitize_printable "$program")'"
  kind_row "$kind" || die "unknown session kind '$(sanitize_printable "$kind")' (one of: $KINDS)"
  valid_scope "$scope" || die "refusing the scope '$(sanitize_printable "$scope")': letters, digits and . _ = @ : - only, at most 128"
  if [ "$rc_given" = 1 ]; then
    [ "$kind" = mission-control ] || die "--remote-control names a mission-control session only"
    /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle stream-json-persistent "$remote_control" 2>/dev/null \
      || die "refusing the --remote-control name '$(sanitize_printable "$remote_control")': outside the session-name grammar"
  fi
  if [ "$from_remote" = 1 ]; then
    [ "$K_PROFILE" = worker ] || die "--from-remote applies to a worker-profile session only"
    [ "$mise_edit$lefthook_edit" = 00 ] \
      || die "--from-remote starts the shipped worker profile, so it takes neither --mise-task-edit nor --lefthook-edit"
  fi
  if [ -n "$brief" ] || [ "$kind" != mission-control ]; then
    [ -n "$brief" ] && [ -f "$brief" ] && [ -r "$brief" ] && [ -s "$brief" ] \
      || die "--brief must name a readable, non-empty regular file"
  fi
  if [ -n "$brief" ] && [ "$kind" = mission-control ]; then generated_brief; fi
  case $backend in
    '' | stream-json | tmux) ;;
    *) die "--backend is stream-json or tmux" ;;
  esac
  if changes_repo "$kind"; then
    # A scope the way the keeper offers a unit (<spec>:task-<id>) runs on
    # that unit's branch.
    case $scope in
      *:*:*) ;;
      *:task-*)
        task="${scope%:task-*}/${scope##*:task-}"
        valid_task "$task" \
          || die "refusing the scope $scope: a task scope is <spec>:task-<id>, the spec lowercase letters, digits and - (at most 64), the id <n> or <n>.<m>"
        ;;
    esac
    [ -z "$cwd" ] || { [ -z "$repo" ] && [ -z "$task" ] && [ -z "$pr" ]; } \
      || die "--cwd names the worktree itself, so it takes neither --repo nor a task scope nor --pr"
    [ -z "$pr" ] || [ -z "$task" ] || die "--pr names the branch itself, so it takes no task scope"
    [ -z "$pr" ] || [ -z "$spec_branch" ] || die "--pr puts the session on a pull request's flight branch, and --spec-branch names a spec branch for it; give one or the other"
    [ -z "$repo" ] || repo=$(abs_dir --repo "$repo") || exit 2
  else
    [ -z "$repo" ] || die "a $kind starts where it is launched and takes no --repo"
    [ -z "$pr" ] || die "a $kind starts where it is launched and takes no --pr"
    [ -n "$cwd" ] || cwd=$(pwd -P) || die "cannot resolve the current directory"
  fi
  [ -z "$cwd" ] || cwd=$(abs_dir --cwd "$cwd") || exit 2

  name=$(session_name "$program" "$kind" "$scope") || exit 2
  valid_name "$name" || die "the derived session name is outside the launcher's grammar"
  /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle stream-json-persistent "$name" 2>/dev/null \
    || die "the derived session name is outside the relay's session-name grammar"

  profile=$(/bin/sh "$script_dir/fleet-launch-profile.sh" "$K_PROFILE" </dev/null) \
    || die "refusing to launch $name without its $K_PROFILE settings profile" 4

  # A failure refuses before anything is reserved or started. Every kind but
  # mission control is launched by a mission control, held to its own posture
  # the way the skill reads it; so is a mission control's successor.
  if [ "$from_remote" = 1 ]; then
    if remote_launch_accepted; then
      printf '%s\n' "$me: this host cannot verify that the launching session's posture check ran; it takes the launch because of $ra_name, and checks the worker it starts itself" >&2
    else
      posture_run /bin/bash "$script_dir/mc-posture.sh" check \
        || die "refusing to launch: $pg_why. This host takes no launch from another host: $ra_why (--help holds the opt-in)" 4
    fi
  elif [ "$kind" != mission-control ] || [ -n "${PLANWRIGHT_MC_TOKEN:-}" ]; then
    posture_gate /bin/bash "$script_dir/mc-posture.sh" check
  fi
  if [ "$from_remote" = 1 ]; then
    resolve_backend
    [ "$backend" = stream-json ] || die "--from-remote needs the stream-json rung"
    worker_posture "${cwd:-${repo:-$(pwd -P)}}" \
      || die "refusing to launch: for the worker this host would start, $pg_why" 4
  fi
  if [ "$kind" = mission-control ]; then
    # The posture the new session starts under: its profile, the user and
    # managed layers it inherits, its own directory's project layer, and the
    # plugin root the rung hands it: tmux pins this install's, stream-json
    # the one the dispatch-env wrapper exports.
    resolve_backend
    session_root=$(cd "$script_dir/.." && pwd -P) || die "cannot resolve this install's root" 2
    if [ "$backend" != tmux ]; then
      session_root=$(/bin/sh "$script_dir/fleet-dispatch-env.sh" --print </dev/null 2>/dev/null \
        | sed -n 's/^CLAUDE_PLUGIN_ROOT=//p' | head -n 1)
    fi
    posture_gate env -u PLANWRIGHT_MC_TOKEN CLAUDE_PLUGIN_ROOT="$session_root" \
      /bin/bash "$script_dir/mc-posture.sh" check --settings "$profile" --project "$cwd"
  fi

  set --
  for r in $rules; do set -- "$@" --scope "$r"; done
  [ "$#" -gt 0 ] || set -- --scope program
  rendered=$(/bin/bash "$script_dir/mc-rules.sh" render "$program" "$@" </dev/null)
  rr=$?
  case $rr in
    0) ;;
    3) die "refusing to launch $name: the program $(sanitize_printable "$program") is not configured" 4 ;;
    *) die "refusing to launch $name: the rules in scope did not render (mc-rules.sh exit $rr)" 4 ;;
  esac

  # A mission-control successor is never held: it is what carries the
  # program through the hold. Every other launch is held by the core's launch
  # check once that decides here, after the reservation it is counted from, and
  # until then by the holds below.
  # With no usable fleet home the core is not asked: the usage hold still
  # speaks first, and the launch then stops at the registry it needs.
  core_decides=0
  lc_off=0
  core_unasked=0
  FH=$(fleet_root) || FH=''
  case $kind:$FH in
    mission-control:*) ;;
    *:/*) ! launch_core_decides || core_decides=1 ;;
    *) core_unasked=1 ;;
  esac
  # The core judges a launch by the branch and the repository of the directory
  # it is for, so git and gh (forge_gh) are asked about that directory alone.
  [ "$core_decides" = 0 ] || unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
  if [ "$kind" != mission-control ] && [ "$core_decides" = 0 ]; then
    usage_hold "$program"
    if [ -n "$uh_why" ] && [ "$operator_asked" -eq 0 ]; then
      launch_core_observe "$(usage_state)" '' --name "$name" --kind "$kind"
    fi
    if [ -n "$uh_why" ] && [ "$operator_asked" -eq 1 ]; then
      /bin/bash "$script_dir/mc-event.sh" emit --program "$program" -- usage-bypass "$name" \
        "allowed past the usage hold because the operator asked ($uh_why)" </dev/null >/dev/null 2>&1 \
        || die "refusing to launch $name past the usage hold: the bypass could not be recorded (mc-event.sh emit)" 4
    elif [ "$uh_rc" -eq 0 ]; then
      die "refusing to launch $name: launches are held until the usage window resets ($uh_why); queue it for the reset with mc-usage.sh enqueue and these same arguments, or pass --operator-asked for work the operator asked for" 4
    elif [ -n "$uh_why" ]; then
      die "refusing to launch $name: the usage hold cannot be read (mc-usage.sh held)" 4
    fi
  fi

  resolve_backend
  if [ "$mise_edit" = 1 ]; then
    [ "$K_PROFILE" = worker ] || die "--mise-task-edit applies to a worker-profile session only"
    [ "$backend" = stream-json ] || die "--mise-task-edit needs the stream-json rung: the per-launch settings profile is not passed by the tmux rung"
  fi
  if [ "$lefthook_edit" = 1 ]; then
    [ "$K_PROFILE" = worker ] || die "--lefthook-edit applies to a worker-profile session only"
    [ "$backend" = stream-json ] || die "--lefthook-edit needs the stream-json rung: the per-launch settings profile is not passed by the tmux rung"
  fi
  if [ -n "$spec_branch" ]; then
    [ "$K_PROFILE" = worker ] || die "--spec-branch applies to a worker-profile session only"
    [ "$backend" = stream-json ] || die "--spec-branch needs the stream-json rung: the session record is not passed by the tmux rung"
    case $spec_branch in
      planwright/flight/* | planwright/*/task-*) die "--spec-branch names a spec PR branch (planwright/<spec>/<name>), never a unit branch" ;;
      planwright/[a-z0-9]*/[a-z0-9]*) ;;
      *) die "--spec-branch must be planwright/<spec>/<name>" ;;
    esac
    case $spec_branch in
      *[!a-z0-9/.-]* | */ | *//* | *..* | *.lock) die "--spec-branch is outside the branch grammar" ;;
    esac
    sb_open=$(cd -- "${repo:-${cwd:-.}}" 2>/dev/null && forge_gh pr list --head "$spec_branch" --state open --json headRefName --jq "[.[] | select(.headRefName == \"$spec_branch\")] | length" 2>/dev/null </dev/null) || sb_open=''
    [ "$sb_open" -ge 1 ] 2>/dev/null \
      || die "refusing to launch $name: --spec-branch $spec_branch is not the head branch of an open pull request (or gh could not tell), so no session record names it"
  fi
  if [ -n "$pr" ]; then
    command -v gh >/dev/null 2>&1 || die "refusing to launch $name: --pr needs gh to read pull request #$pr" 4
    command -v jq >/dev/null 2>&1 || die "refusing to launch $name: --pr needs jq to read pull request #$pr" 4
    # gh prints hints on stderr beside a good answer, so only stdout is parsed.
    pr_errf=$(mktemp "${TMPDIR:-/tmp}/$me.XXXXXX") || die "cannot create a temporary file"
    pr_rc=0
    pr_json=$(cd -- "${repo:-.}" 2>/dev/null && forge_gh pr view "$pr" --json headRefName,headRefOid,state,isCrossRepository 2>"$pr_errf" </dev/null) || pr_rc=$?
    pr_err=$(sanitize_printable "$(tr '\n' ' ' <"$pr_errf" | sed 's/ *$//')" 'no error text' | cut -c1-200)
    rm -f "$pr_errf"
    [ "$pr_rc" = 0 ] || die "refusing to launch $name: gh could not read pull request #$pr ($pr_err)" 4
    printf '%s' "$pr_json" | jq -es 'length > 0' >/dev/null 2>&1 \
      || die "refusing to launch $name: gh printed output that is not JSON for pull request #$pr ($pr_err)" 4
    pr_branch=$(printf '%s' "$pr_json" | jq -r 'if .state == "OPEN" and .isCrossRepository == false then .headRefName else empty end' 2>/dev/null) || pr_branch=''
    pr_oid=$(printf '%s' "$pr_json" | jq -r '.headRefOid // empty' 2>/dev/null) || pr_oid=''
    [ -n "$pr_branch" ] \
      || die "refusing to launch $name: pull request #$pr is not an open pull request from this repository's own branches" 4
    # The flight grammar the session record keeps as unit_branch; a head the
    # record drops would leave the session no branch-sync route.
    case $pr_branch in
      planwright/flight/task-*) pr_ok=0 ;;
      planwright/flight/*) printf '%s\n' "$pr_branch" | grep -Eq '^planwright/flight/[a-z0-9][a-z0-9-]*-[0-9a-f]{8}$' && pr_ok=1 || pr_ok=0 ;;
      planwright/*/task-*) die "refusing to launch $name: pull request #$pr's head, $(sanitize_printable "$pr_branch"), is a task branch; launch with its <spec>:task-<id> scope, which reuses the worktree holding it and marks the unit in flight" 4 ;;
      *) pr_ok=0 ;;
    esac
    [ "$pr_ok" = 1 ] \
      || die "refusing to launch $name: pull request #$pr's head, $(sanitize_printable "$pr_branch"), is not a flight branch (planwright/flight/<name>-<8 hex>); launch with --cwd <the worktree holding it>" 4
  fi
  if [ "$backend" = tmux ] && { [ -n "$ovr_model" ] || [ -n "$ovr_effort" ] || [ "$ovr_reserved" = 1 ]; }; then
    die "refusing to launch $name: --model, --effort and --reserved apply to the stream-json rung only; the tmux rung resolves its tier in offload-dispatch" 2
  fi
  if [ -n "$remote_control" ] && [ "$backend" != tmux ]; then
    printf '%s\n' "$me: warning: --remote-control is for the tmux rung; the $backend session starts without Remote Control" >&2
    remote_control=''
  fi
  fleet_home
  # A home that is there now was not when the core was to be asked above.
  if [ "$core_unasked" = 1 ] && launch_core_decides; then
    die "refusing to launch $name: the core's launch check decides launches here, and the fleet home could not be read when it was to be asked; launch again" 4
  fi
  private_dir "$FH/mission-control"
  private_dir "$REG"
  private_dir "$LAUNCHES"
  # Where the core cannot say who decides, a home that could not be looked into
  # reads as one it decides in. The home should be open by now, so without a mark
  # in it the core is asked again.
  if [ "$core_decides" = 1 ] && [ ! -e "$FH/mission-control/launch-check-live" ] && [ ! -L "$FH/mission-control/launch-check-live" ] \
    && ! launch_core_decides; then
    die "refusing to launch $name: the core's launch check was to decide this launch when it was first asked, and does not decide launches here now; launch again" 4
  fi
  row="$REG/$name"
  ldir="$LAUNCHES/$name"
  owner="mission-control:$program"
  composed="$ldir/brief.md"
  launched=$(date +%s)
  tier=-
  tier_note=''
  # A stream-json session is found by its name; a tmux one by the window id
  # the rung reports.
  handle=-
  tmux_server=- tmux_pane=-
  [ "$backend" != stream-json ] || handle=$name
  token=$(new_token)

  # The reservation: a complete row linked into place only where none
  # exists, so a held name is reported and never replaced, and a row on disk
  # always names its backend and token. The name lock is held for the whole
  # launch: a retire meeting it knows the launch is still in flight, and one
  # finding it free knows a `launching` row is a launch that died.
  name_lock "$name"
  if [ -e "$row" ] || [ -L "$row" ]; then
    name_held
  fi
  rtmp=$(mktemp "$REG/.reserve.XXXXXX") || die "cannot write the reservation for $name"
  # The host-wide bound orders launches by a sequence number taken and linked
  # under one lock, so a later launch always counts an earlier one even when
  # both start in the same second.
  order_lock="$FH/mission-control/locks/.reservation-order"
  pw_lock_acquire "$order_lock" 600 || {
    rm -f "$rtmp"
    die "cannot take the reservation-order lock for $name" 2
  }
  # Only settled rows are read: a temporary row another launch renames away
  # mid-scan would otherwise abort an awk over the glob and read as no rows.
  rsv_seq=0
  set +f
  set -- "$REG"/mc-*
  set -f
  for rsv_f in "$@"; do
    [ -f "$rsv_f" ] && [ ! -L "$rsv_f" ] || continue
    case ${rsv_f##*/} in *.tmp.*) continue ;; esac
    rsv_s=$(row_get "$rsv_f" seq)
    case $rsv_s in '' | *[!0-9]*) continue ;; esac
    [ "$rsv_s" -le "$rsv_seq" ] || rsv_seq=$rsv_s
  done
  rsv_seq=$((rsv_seq + 1))
  if ! row_write "$rtmp" "$token" launching; then
    pw_lock_release "$order_lock" || :
    rm -f "$rtmp"
    die "cannot write the reservation for $name"
  fi
  if ! ln "$rtmp" "$row" 2>/dev/null; then
    pw_lock_release "$order_lock" || :
    rm -f "$rtmp"
    [ ! -e "$row" ] || name_held
    die "cannot reserve the session name $name"
  fi
  pw_lock_release "$order_lock" || :
  rm -f "$rtmp"
  # A launch directory with no row is a leftover of a launch that died; the
  # reservation now owns the name, so it is cleared.
  rm -rf "$ldir"

  release_reservation() {
    rm -rf "$ldir"
    if [ -e "$ldir" ]; then
      printf '%s\n' "$me: the launch directory $(sanitize_printable "$ldir") could not be removed" >&2
      return 1
    fi
    [ "$(row_get "$row" token 2>/dev/null)" = "$token" ] || return 0
    rm -f "$row"
    if [ -e "$row" ]; then
      printf '%s\n' "$me: the reservation $(sanitize_printable "$row") could not be removed" >&2
      return 1
    fi
  }
  refuse() { # <message> <exit>
    # The dispatch marker a task placement wrote would hold the unit as in
    # flight with no session in it.
    [ -z "$PLACED_MARKER" ] || marker_cmd clear "$placed_primary" "$task" \
      || printf '%s\n' "$me: the dispatch marker for $task was not cleared; the unit may read as in flight" >&2
    release_reservation || :
    die "$1" "$2"
  }

  # The host-wide bound counts every program's registered sessions that
  # reserved before this launch (a lower reservation sequence, or for a row
  # with none, a launch time no later than this one), so concurrent launches
  # near the bound admit the first and never refuse each other. Only worker-profile kinds are held; a tower or
  # orchestrator row is still counted, a mission-control row never. A row of
  # a session that died stays counted until it is retired.
  if [ "$core_decides" = 1 ]; then
    launch_place
    set -- --name "$name" --kind "$kind" --launched "$launched" --seq "$rsv_seq"
    [ -z "$pr" ] || set -- "$@" --pr "$pr"
    [ -z "$lp_branch" ] || set -- "$@" --branch "$lp_branch" --dir "$lp_dir"
    [ "$operator_asked" = 0 ] || set -- "$@" --operator-asked
    launch_core_admits "$@" || refuse "$(sanitize_printable "$lc_why")" 4
  elif runs_local_work "$K_PROFILE"; then
    bh_rc=0
    bound_hold "$name" "$launched" "${rsv_seq:-}" || bh_rc=$?
    launch_core_observe "$(usage_state)" "$hc_state" --name "$name" --kind "$kind" --launched "$launched" --seq "$rsv_seq"
    [ "$bh_rc" = 0 ] \
      || refuse "refusing to launch $name: fleet_host_max_live_workers cannot be resolved to a number or off" 4
    if [ -n "$hc_why" ]; then
      if [ "$operator_asked" -eq 1 ]; then
        /bin/bash "$script_dir/mc-event.sh" emit --program "$program" -- host-cap-bypass "$name" \
          "allowed past the host-wide bound because the operator asked ($hc_why)" </dev/null >/dev/null 2>&1 \
          || refuse "refusing to launch $name past the host-wide bound: the bypass could not be recorded (mc-event.sh emit)" 4
      else
        refuse "refusing to launch $name: $hc_why; retire a finished session or wait for one to end, or pass --operator-asked for work the operator asked for" 4
      fi
    fi
  elif [ "$kind" != mission-control ]; then
    launch_core_observe "$(usage_state)" '' --name "$name" --kind "$kind"
  fi

  if changes_repo "$kind"; then
    place_worktree
    case $cwd in
      *[[:cntrl:]]*) refuse "refusing to launch $name: its worktree path holds a control character" 4 ;;
    esac
    # The row names its worktree before the branch lock goes, so a
    # concurrent launch for the same branch finds it in use.
    row_write "$row" "$token" launching || refuse "cannot record the worktree of $name" 2
    [ -z "${BRANCH_LOCK:-}" ] || pw_lock_release "$BRANCH_LOCK" || :
    # The worktree's own project layer can differ from the one checked above.
    [ "$from_remote" = 0 ] || worker_posture "$cwd" \
      || refuse "refusing to launch $name: for the worker this host would start, $pg_why" 4
  fi

  # not-a-lock: the reservation is the row above; this only creates the directory it owns
  (umask 077 && mkdir "$ldir") 2>/dev/null || refuse "cannot create the launch directory for $name" 2
  if [ -z "$brief" ]; then
    if ! (umask 077 && printf '/planwright:mission-control %s\n' "$program" >"$composed"); then
      refuse "cannot write the brief into the launch for $name" 2
    fi
  elif ! (umask 077 && cat "$brief" >"$composed"); then
    refuse "cannot read the brief into the launch for $name" 2
  fi
  # A kind that changes a repository runs the configured cadence whatever its
  # brief says; a brief whose first line is a skill command leaves it to that
  # skill.
  if changes_repo "$kind" && ! head -n 1 "$composed" | grep -Eq '^/[A-Za-z0-9:_-]+( |$)' \
    && ! cadence_section "$name" "$task" >>"$composed"; then
    refuse "cannot write the cadence into the brief for $name" 2
  fi
  # The provenance line follows the brief, so a brief that is a slash command
  # still opens with it.
  if ! {
    printf '\n%s\n\n' "$rendered"
    printf '<!-- mission-control launch: %s (kind %s, scope %s, program %s) -->\n' "$name" "$kind" "$scope" "$program"
  } >>"$composed"; then
    refuse "cannot write the composed brief for $name" 2
  fi

  # Each rung is an existing primitive. The stream-json supervisor resolves
  # no tier itself, so the plan is resolved here, in the directory the session
  # runs in, where a relaunch re-resolves it; offload-dispatch resolves
  # its own at the kind's key, and --strict-tier stops it from launching at
  # the ambient tier when the allocation store is unreachable.
  unit="mission-control:$name"
  # The per-call overlay variables the knob resolver honors steer this
  # launcher's own tier resolution; the stream-json session must not keep one
  # for its whole life, so they are not handed on unless the caller asked.
  # Location variables (PLANWRIGHT_REPO_ROOT, CLAUDE_PLUGIN_ROOT/DATA) say
  # where config lives, not what it says, and are left alone.
  # A tmux window starts from the tmux server's environment instead, so the
  # rung sets them on the window's command line when they are kept.
  scrub='-u PLANWRIGHT_LOCAL_CONFIG -u PLANWRIGHT_CONFIG_DEFAULTS -u PLANWRIGHT_ADOPTER_OVERLAY -u PLANWRIGHT_CONFIG_STRICT_OVERLAYS'
  [ -z "$keep_env" ] || scrub=''
  # The row's token goes into the session, so a decided-by-mission-control
  # item it adds is bound to this row rather than to a name any caller can
  # type (tower-comms REQ-A1.14). It is handed to the rung as an explicit
  # argument, which passes it to a mission-control session only.
  mc_tok_flag=''
  [ "$K_PROFILE" != mission-control ] || mc_tok_flag=1
  # Each rung registers the session under the owner fleet-register.sh reads
  # from PLANWRIGHT_TOWER_ID, and keeps it out of the session's environment.
  case $backend in
    stream-json)
      set --
      [ -z "$ovr_model" ] || set -- "$@" --model "$ovr_model"
      [ -z "$ovr_effort" ] || set -- "$@" --effort "$ovr_effort"
      [ "$ovr_reserved" != 1 ] || set -- "$@" --reserved
      plan=$(cd "$cwd" && /bin/sh "$script_dir/allocation-apply.sh" plan --key "$K_KEY" --backend stream-json-persistent --unit "$unit" "$@" </dev/null)
      pr=$?
      case $pr in
        0) ;;
        2)
          if [ -n "$ovr_model$ovr_effort" ]; then
            refuse "refusing to launch $name: the allocation seam refused the tier override (allocation-apply exit 2, see above)" 4
          fi
          refuse "refusing to launch $name: no launch tier resolves at the $K_KEY key (allocation-apply exit $pr)" 4
          ;;
        3) refuse "refusing to launch $name: the admission gate withholds it (allocation-apply exit 3)" 4 ;;
        5) refuse "refusing to launch $name: the allocation seam is a broken install (allocation-apply exit 5)" 4 ;;
        *) refuse "refusing to launch $name: no launch tier resolves at the $K_KEY key (allocation-apply exit $pr)" 4 ;;
      esac
      model=$(printf '%s\n' "$plan" | awk -F '\t' '$1 == "model" { print $2 }')
      effort=$(printf '%s\n' "$plan" | awk -F '\t' '$1 == "effort" { print $2 }')
      if [ -z "$model" ] || [ -z "$effort" ]; then
        refuse "refusing to launch $name: the tier plan carries no model or effort row (broken install)" 4
      fi
      plan_field() { printf '%s\n' "$plan" | awk -F '\t' -v k="$1" '$1 == k { print $2; exit }'; }
      # A tier the caller asked for is applied or refused, never lowered quietly.
      if [ -n "$ovr_model" ] && [ "$model" != "$ovr_model" ]; then
        refuse "refusing to launch $name: --model $ovr_model would run at $model, not as asked (rung $(plan_field rung)); --reserved exempts a unit from the usage clamps" 4
      fi
      if [ -n "$ovr_effort" ] && [ "$effort" != "$ovr_effort" ]; then
        refuse "refusing to launch $name: --effort $ovr_effort would run at $effort, not as asked (rung $(plan_field rung)); --reserved exempts a unit from the usage clamps" 4
      fi
      pm=$(plan_field proposed_model)
      pe=$(plan_field proposed_effort)
      if [ -n "$pm" ] && [ -n "$pe" ] && [ "$pm/$pe" != "$model/$effort" ]; then
        tier_note="lowered from $pm/$pe to $model/$effort by the $(plan_field rung) rung's usage clamps"
      fi
      set -- launch "$name" "$scope" --prompt-file "$composed" --profile "$K_PROFILE" --cwd "$cwd" \
        --tier-key "$K_KEY" --tier-unit "$unit"
      [ -z "$ovr_model" ] || set -- "$@" --tier-model "$ovr_model"
      [ -z "$ovr_effort" ] || set -- "$@" --tier-effort "$ovr_effort"
      [ "$ovr_reserved" != 1 ] || set -- "$@" --tier-reserved
      [ "$K_PROFILE" != mission-control ] || set -- "$@" --mc-token "$token"
      [ "$mise_edit" = 0 ] || set -- "$@" --mise-task-edit
      [ "$lefthook_edit" = 0 ] || set -- "$@" --lefthook-edit
      [ -z "$spec_branch" ] || set -- "$@" --spec-branch "$spec_branch"
      [ "$K_PROFILE" != worker ] || set -- "$@" --launcher mission-control
      set -- "$@" --
      [ "$model" = inherit ] || set -- "$@" --model "$model"
      [ "$effort" = inherit ] || set -- "$@" --effort "$effort"
      tier="$model/$effort"
      sr=0
      # The row is this session's record, so the session records no parent:
      # one would read as a session another one dispatched (adopt).
      # shellcheck disable=SC2086 # $scrub is a word list of -u NAME pairs
      PLANWRIGHT_TOWER_ID=$owner env -u PLANWRIGHT_SESSION_HANDLE -u PLANWRIGHT_WORKER_HANDLE $scrub \
        /bin/sh "$script_dir/fleet-streamjson.sh" "$@" </dev/null >/dev/null || sr=$?
      case $sr in
        0) ;;
        3)
          # A launch or a live session the rung already holds under this
          # name is not this launch's to stop.
          refuse "the stream-json rung already holds a session named $name; it was left running" 1
          ;;
        *)
          # A supervisor that came up after the rung stopped waiting would run
          # with no row, so it is closed before the name is released, and the
          # row stays where the close is not proven.
          if stop_session stream-json "$name"; then
            release_fleet_entry "$name" "$name" || :
            refuse "the stream-json rung did not start $name" 1
          fi
          die "the stream-json rung did not start $name, and what it may have started could not be closed; retire it by name" 1
          ;;
      esac
      ;;
    tmux)
      out=$(cd "$cwd" && PLANWRIGHT_TOWER_ID=$owner /bin/sh "$script_dir/offload-dispatch.sh" dispatch tmux "$composed" --unit "$unit" \
        --key "$K_KEY" --strict-tier --profile "$K_PROFILE" ${mc_tok_flag:+--mc-token "$token"} --name "$name" ${remote_control:+--remote-control "$remote_control"} --scope "$scope" \
        ${keep_env:+"$keep_env"} </dev/null)
      dr=$?
      case $dr in
        0) ;;
        1)
          # The rung exits 1 also after a window it created reported an
          # unusable id; that window carries the session's name.
          if stop_session tmux -; then
            refuse "the tmux rung did not start $name" 1
          fi
          # Readers downstream cut a line (the queue drain in scripts/mc-usage.sh
          # keeps the last one's first part), so what to run comes first.
          [ -z "$RP_HELD" ] || die "retire $name later: the tmux rung did not start it, but may have created a window left open ($RP_HELD)" 1
          die "retire $name once tmux answers: the tmux rung did not start it, but may have created a window" 1
          ;;
        3) refuse "refusing to launch $name: the admission gate withholds it (offload-dispatch exit 3)" 4 ;;
        5) refuse "refusing to launch $name: the allocation seam is a broken install (offload-dispatch exit 5)" 4 ;;
        4 | 6) refuse "refusing to launch $name: no launch tier resolves at the $K_KEY key (offload-dispatch exit $dr)" 4 ;;
        *) refuse "the tmux rung refused $name (offload-dispatch exit $dr)" 4 ;;
      esac
      handle=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "handle" { print $2; exit }')
      valid_window "$handle" || refuse "the tmux rung reported no usable window for $name" 1
      # The server that issued the ids: without it a later retire cannot use
      # them, and goes by what started each pane.
      tmux_server=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "server" { print $2; exit }')
      tmux_valid_server "$tmux_server" || tmux_server=-
      tmux_pane=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "pane" { print $2; exit }')
      tmux_valid_pane "$tmux_pane" || tmux_pane=-
      tier=rung
      ;;
  esac

  if ! row_write "$row" "$token" launched; then
    # The session runs, but no row records it: stop it rather than leave it
    # where retire cannot find it.
    if stop_session "$backend" "$handle"; then
      release_fleet_entry "$name" "$handle" || :
      refuse "$name started but its registry row could not be completed, so it was stopped" 1
    fi
    # The reservation names no window or pane, so the row takes them for the
    # retire to close by.
    if [ "$backend" = tmux ]; then
      row_write "$row" "$token" launching || :
      die "retire $name: it started in $handle, but its registry row could not be completed and its stop is not proven" 1
    fi
    die "retire $name: it started, but its registry row could not be completed and its stop is not proven" 1
  fi
  # A headless mission control loads no mod to claim a wake target, so the
  # launch records one: without it the runner's wake never reaches it.
  if [ "$kind" = mission-control ] && [ "$backend" = stream-json ]; then
    /bin/bash "$script_dir/mc-wake.sh" target add --program "$program" "$name" >/dev/null </dev/null \
      || printf '%s\n' "$me: warning: the wake target for $name was not recorded; the runner's wakes will not reach it (scripts/mc-wake.sh target add --program $program $name)" >&2
  fi
  report() { printf 'launch\t%s\t%s\n' "$1" "$(sanitize_printable "$2")"; }
  report name "$name"
  report kind "$kind"
  report program "$program"
  report owner "$owner"
  report scope "$scope"
  report backend "$backend"
  report profile "$profile"
  report tier "$tier"
  [ -z "$tier_note" ] || report tier-note "$tier_note"
  report brief "$composed"
  report cwd "$cwd"
}

cmd_name() {
  program='' kind='' scope=''
  while [ "$#" -gt 0 ]; do
    case $1 in
      --program | --kind | --scope)
        [ "$#" -ge 2 ] || usage
        case $1 in
          --program) program=$2 ;;
          --kind) kind=$2 ;;
          --scope) scope=$2 ;;
        esac
        shift 2
        ;;
      *) usage ;;
    esac
  done
  valid_program "$program" || die "refusing the program name '$(sanitize_printable "$program")'"
  kind_row "$kind" || die "unknown session kind '$(sanitize_printable "$kind")' (one of: $KINDS)"
  valid_scope "$scope" || die "refusing the scope '$(sanitize_printable "$scope")'"
  session_name "$program" "$kind" "$scope"
}

# cmd_adopt <parent> --scope <scope> [--plan] — make a stream-json worker that
# a program's dispatching session launched outside this launcher (an
# orchestrator's dispatch) that program's worker, under the row a worker
# launch of <scope> would have had, so list, wait, unwait and retire take it
# like one of their own. The parent row is the one source of the program and
# owner. --plan, before the dispatch, prints the name and owner to launch it
# under; the record, after it, writes the row once the worker's runtime
# directory vouches for it.
cmd_adopt() {
  [ "$#" -ge 3 ] || usage
  ad_parent=$1
  shift
  scope='' ad_plan=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --scope)
        [ "$#" -ge 2 ] || usage
        scope=$2
        shift 2
        ;;
      --plan)
        ad_plan=1
        shift
        ;;
      *) usage ;;
    esac
  done
  valid_name "$ad_parent" || die "refusing the session name '$(sanitize_printable "$ad_parent")'"
  valid_scope "$scope" || die "refusing the scope '$(sanitize_printable "$scope")'"
  fleet_home
  ad_prow="$REG/$ad_parent"
  [ ! -L "$ad_prow" ] || die "refusing the registry row for $ad_parent: a symbolic link"
  [ -f "$ad_prow" ] || die "no registered session is named $ad_parent" 3
  row_check "$ad_prow"
  [ "$(row_get "$ad_prow" state)" = launched ] \
    || die "refusing to adopt a worker of $ad_parent: its launch is not complete" 4
  ad_pkind=$(row_get "$ad_prow" kind)
  kind_row "$ad_pkind" || die "the registry row for $ad_parent names an unknown kind" 2
  # A worker-profile session's own launches are its steps, part of its unit.
  [ "$K_PROFILE" != worker ] \
    || die "refusing to adopt a worker of $ad_parent: a $ad_pkind session's launches are its own steps, not the program's workers" 4
  program=$(row_get "$ad_prow" program)
  valid_program "$program" || die "the registry row for $ad_parent names no usable program" 2
  owner=$(row_get "$ad_prow" owner)
  [ "$owner" = "mission-control:$program" ] \
    || die "the registry row for $ad_parent names the owner $(sanitize_printable "$owner"), not mission-control:$program" 2
  kind=worker
  name=$(session_name "$program" "$kind" "$scope") || exit 2
  valid_name "$name" || die "the derived session name is outside the launcher's grammar"
  row="$REG/$name"
  ad_held="the session name $name is held by a registered session; retire it before dispatching under it"
  if [ "$ad_plan" = 1 ]; then
    if [ -e "$row" ] || [ -L "$row" ]; then die "$ad_held" 3; fi
    printf 'adopt\tname\t%s\n' "$name"
    printf 'adopt\tprogram\t%s\n' "$program"
    printf 'adopt\towner\t%s\n' "$owner"
    return 0
  fi

  private_dir "$FH/mission-control"
  private_dir "$REG"
  name_lock "$name"
  if [ -e "$row" ] || [ -L "$row" ]; then die "$ad_held" 3; fi
  # The rung wrote these at the launch: the parent from the launching
  # session's own handle, which no other session holds.
  ad_dir="$FH/streamjson/$name"
  [ -d "$ad_dir" ] && [ ! -L "$ad_dir" ] || die "refusing to adopt $name: no stream-json worker has that name" 4
  [ "$(head -n 1 "$ad_dir/parent" 2>/dev/null)" = "$ad_parent" ] \
    || die "refusing to adopt $name: its launch does not record $ad_parent as the session it was launched from" 4
  [ "$(head -n 1 "$ad_dir/profile" 2>/dev/null)" = worker ] \
    || die "refusing to adopt $name: it was not launched under the worker profile" 4
  [ "$(head -n 1 "$ad_dir/scope" 2>/dev/null)" = "$scope" ] \
    || die "refusing to adopt $name: its launch recorded another scope" 4
  cwd=$(head -n 1 "$ad_dir/cwd" 2>/dev/null) || cwd=''
  case $cwd in
    *[[:cntrl:]]* | '') cwd=- ;;
    /*) ;;
    *) cwd=- ;;
  esac
  backend=stream-json handle=$name tmux_server=- tmux_pane=- tier=- composed=- task='' placed_primary='' PLACED_MARKER=''
  profile=$(/bin/sh "$script_dir/fleet-launch-profile.sh" worker </dev/null 2>/dev/null) || profile=-
  launched=$(date +%s)
  token=$(new_token)
  # A launched row is written over a reservation only, as a launch writes it.
  rtmp=$(mktemp "$REG/.reserve.XXXXXX") || die "cannot write the row for $name"
  if ! row_write "$rtmp" "$token" launching || ! ln "$rtmp" "$row" 2>/dev/null; then
    rm -f "$rtmp"
    [ ! -e "$row" ] || die "$ad_held" 3
    die "cannot write the row for $name"
  fi
  rm -f "$rtmp"
  if ! row_write "$row" "$token" launched; then
    rm -f "$row"
    die "cannot complete the row for $name; it was removed"
  fi
  name_unlock
  printf 'adopt\t%s\tadopted\t%s\n' "$name" "$program"
}

# windows_named <name> — print the id of each tmux window named <name>, or
# return 1 when tmux cannot list them. A window's name does not say whose panes
# it holds, so nothing is closed by it alone.
windows_named() {
  if ! wn_list=$(tmux list-windows -a -F '#{window_id} #{window_name}' 2>&1); then
    # No server means no window: positive evidence, unlike other errors.
    case $wn_list in
      *'no server running'* | *'error connecting to'*'No such file or directory'*) return 0 ;;
    esac
    return 1
  fi
  printf '%s\n' "$wn_list" | N=$1 awk '
    { i = $1; sub(/^[^ ]* /, "") }
    $0 == ENVIRON["N"] && i ~ /^@[0-9]+$/ { print i }'
}

# release_pane <name> <window-id or -> <server or -> <pane id or -> <brief or ->
# — close the pane the launch created and nothing else: any other pane is the
# operator's. It is closed only through its pin (tmux_pin_close); one whose
# server, window or name no longer match is gone, and nothing is done to tmux.
# With any of the three not recorded, release_windows looks for the session by
# what started each pane. 1 while the session may still run; RP_HELD names the
# windows left open over it.
release_pane() {
  RP_HELD=''
  if [ "$2" = - ] || ! tmux_valid_server "$3" || ! tmux_valid_pane "$4"; then
    release_windows "$1" "$3" "$5"
    return
  fi
  rp_rc=0
  tmux_pin_close "$4" "$3" "$1" "$2" || rp_rc=$?
  case $rp_rc in 1 | 2) printf '%s\n' "$me: $TP_WHY" >&2 ;; esac
  [ "$rp_rc" != 2 ] || return 1
  if tmux_pin_read window "$2" && [ "$TP_SERVER/$TP_NAME" = "$3/$1" ]; then
    printf '%s\n' "$me: left $2 open: it holds a pane this launch did not create; nothing needs doing" >&2
  fi
  return 0
}

# rw_hold <window> <why>: count it among those release_windows leaves open over
# the session.
rw_hold() {
  RP_HELD="${RP_HELD:+$RP_HELD }$1"
  rw_one=$2
  rw_why="${rw_why:+$rw_why; }$1: $2"
}

# release_windows <name> <server or -> <brief or -> — close each window named
# <name> whose every pane was started by the launch of <name> on <brief>, and no
# other: a pane that is not the session's, or cannot be told from it, keeps its
# whole window open. 0 once no pane can be the session's; 1 while one is or may
# be, or tmux does not answer.
# What one tmux server shows proves nothing of a session on another. While the
# one answering is not <server>, a window of the name closes nothing and gives 1.
# With no <server> known, only a window that is all the session's says it was on
# this one; any other gives 1.
release_windows() {
  rw_free='' rw_why='' rw_one='' rw_shut=''
  # The server is read before its windows are, so a close is pinned to the one
  # whose panes were looked at.
  rw_srv=$(tmux_server_id) || rw_srv=''
  rw_other=''
  if ! tmux_valid_server "$2"; then
    rw_other="nothing records which tmux server $1 was started on"
  elif [ "$2" != "$rw_srv" ]; then
    rw_other="the tmux server that answers is not the one $1 was started on"
  fi
  if ! rw_ids=$(windows_named "$1") || ! rw_said=$(tmux_launch_panes "$1" "$rw_ids" "${TMUX_PANE:-}" "$3") \
    || { [ -n "$rw_said" ] && [ -z "$rw_srv" ]; }; then
    printf '%s\n' "$me: retire $1 again once tmux answers: tmux did not say what it is or which panes it has, so one may still run the session" >&2
    return 1
  fi
  while read -r rw_win rw_is rw_a rw_b; do
    [ -n "$rw_win" ] || continue
    rw_now=''
    case $rw_is in
      none)
        if [ -z "$rw_other" ]; then
          rw_free="${rw_free:+$rw_free }$rw_win"
          continue
        fi
        rw_now=$rw_other
        ;;
      all)
        if [ -n "$rw_other" ] && tmux_valid_server "$2"; then
          rw_now=$rw_other
        else
          rw_rc=0
          tmux_launch_close "$rw_win" "$rw_srv" "$1" "$rw_a" "$3" || rw_rc=$?
          case $rw_rc in
            0)
              rw_shut="${rw_shut:+$rw_shut }$rw_win"
              continue
              ;;
            1) rw_now="it changed while it was being closed" ;;
            *) rw_now="tmux did not say whether it closed" ;;
          esac
        fi
        ;;
      own) rw_now="this command runs inside it" ;;
      some) rw_now="it holds the session's pane $rw_a and pane $rw_b, which is not known to be the session's" ;;
      unknown) rw_now="its pane $rw_a cannot be told from the session's" ;;
      astray) rw_now="the session's pane $rw_a is in it, under another window name" ;;
    esac
    rw_hold "$rw_win" "$rw_now"
  done <<EOF
$rw_said
EOF
  # A window that is gone does not say its pane is: one moved out just before
  # the close still runs elsewhere, so the panes are looked at once more.
  rw_said='' rw_deaf=''
  if [ -n "$rw_shut" ]; then
    rw_said=$(tmux_launch_panes "$1" '' '' "$3") || rw_said='' rw_deaf=1
    while read -r rw_win rw_is rw_a; do
      case " $RP_HELD " in *" $rw_win "*) continue ;; esac
      [ "$rw_is" != astray ] || rw_hold "$rw_win" "the session's pane $rw_a moved into it while its own window was being closed"
    done <<EOF
$rw_said
EOF
  fi
  # One line names every window that holds the row, ahead of any other: the
  # keeper and the handover pass on the lines that open with `left @`, and take
  # the first as the reason a retire held its pane.
  case $RP_HELD in
    '') ;;
    *' '*) printf '%s\n' "$me: left $RP_HELD open: $rw_why; nothing needs doing: $1 stays registered, and a later retire looks again" >&2 ;;
    *) printf '%s\n' "$me: left $RP_HELD open: $rw_one; nothing needs doing: $1 stays registered, and a later retire looks again" >&2 ;;
  esac
  for rw_win in $rw_free; do
    case " $RP_HELD " in *" $rw_win "*) continue ;; esac
    printf '%s\n' "$me: left $rw_win open: no pane in it is the session's; nothing needs doing" >&2
  done
  if [ -n "$rw_deaf" ]; then
    printf '%s\n' "$me: retire $1 again once tmux answers: $rw_shut is gone, but tmux did not say whether the session moved out of it first" >&2
    return 1
  fi
  [ -z "$RP_HELD" ]
}

# retire_unregistered <name> — retire a session this launcher holds no row
# for: one an older planwright, a /orchestrate outside a program's session (or
# one whose adoption did not land) or a hand launch started straight on the
# stream-json rung. Its runtime directory is all there is to go on, so
# the rung's own final close takes it, then the fleet registry marker under
# the same handle and the attention row, as for a launched one. Without that
# directory the refusal names the stop that applies.
retire_unregistered() {
  if [ -L "$FH/streamjson/$1" ] || [ ! -d "$FH/streamjson/$1" ]; then
    die "no registered session and no stream-json worker is named $1; a headless worker closes with scripts/fleet-dispatch-headless.sh stop $1, and a tmux window no row records is left open, since nothing here says whose panes it holds" 3
  fi
  name_lock "$1"
  # A launch reserves its row under this same lock, so a row that appeared
  # since the caller looked is a launch to leave alone.
  if [ -e "$REG/$1" ] || [ -L "$REG/$1" ]; then
    die "a launch of $1 is in flight" 3
  fi
  # The name lock covers only this launcher's launches: one by /orchestrate
  # or by hand holds the rung's own elections, which a close would break.
  for ru_l in launch.lock recover.lock relaunch.lock; do
    ru_t=$(pw_lock_owner "$FH/streamjson/$1/$ru_l") || ru_t=''
    if [ -n "$ru_t" ] && pw_lock_owner_alive "$ru_t"; then
      die "a launch, recover or relaunch of $1 is in flight ($ru_l is held)" 3
    fi
  done
  released='' held=''
  st=$(/bin/sh "$script_dir/fleet-streamjson.sh" stop "$1" --final </dev/null 2>/dev/null)
  case $st in
    "stop $1 stopped "* | "stop $1 already-closed")
      released=process
      if release_fleet_entry "$1" "$1"; then
        released="$released,registry,attention"
      else
        held=registry,attention
      fi
      ;;
    *) held=process,registry,attention ;;
  esac
  name_unlock
  if [ -z "$held" ]; then
    printf 'retire\t%s\treleased\treleased=%s\theld=-\n' "$1" "$released"
    return 0
  fi
  printf 'retire\t%s\tpartial\treleased=%s\theld=%s\n' "$1" "${released:--}" "$held"
  return 1
}

cmd_retire() {
  force_parked=0
  if [ "$#" -eq 2 ] && [ "$2" = --force-parked ]; then
    force_parked=1
    set -- "$1"
  fi
  [ "$#" -eq 1 ] || usage
  name=$1
  if ! valid_name "$name"; then
    valid_scope "$name" || die "refusing the session name '$(sanitize_printable "$name")'"
    fleet_home
    retire_unregistered "$name"
    return
  fi
  fleet_home
  row="$REG/$name"
  [ ! -L "$row" ] || die "refusing the registry row for $name: a symbolic link"
  [ -f "$row" ] || {
    retire_unregistered "$name"
    return
  }
  name_lock "$name"
  [ -f "$row" ] || die "no registered session is named $name" 3
  row_check "$row"
  state=$(row_get "$row" state)
  backend=$(row_get "$row" backend)
  handle=$(row_get "$row" handle)
  tmux_server=$(row_get "$row" server)
  tmux_pane=$(row_get "$row" pane)
  parked_on=$(row_get "$row" waiting)
  if [ -n "$parked_on" ] && [ "$force_parked" != 1 ]; then
    die "refusing to retire $name: it is parked, waiting on $(sanitize_printable "$parked_on") (unwait it first, or pass --force-parked to retire it anyway)" 4
  fi
  released='' held=''
  add_released() { released="$released,$1"; }
  add_held() { held="$held,$1"; }

  case $backend in
    stream-json)
      st=$(/bin/sh "$script_dir/fleet-streamjson.sh" stop "$name" --final </dev/null 2>/dev/null)
      case $st in
        "stop $name stopped "* | "stop $name already-closed") add_released process ;;
        *)
          # A launch that died before its supervisor came up left no state.
          if [ "$state" = launching ] && [ ! -d "$FH/streamjson/$name" ]; then
            add_released process
          else
            add_held process
          fi
          ;;
      esac
      ;;
    tmux)
      [ "$handle" = - ] || valid_window "$handle" || die "the registry row for $name names no usable window" 2
      if [ -n "${TMUX_PANE:-}" ] && [ "$handle" != - ]; then
        self=$(tmux display-message -p -t "$TMUX_PANE" '#{window_id}' 2>/dev/null) || self=''
        [ "$self" != "$handle" ] || die "refusing to retire $name from inside its own window" 3
        if [ "$TMUX_PANE" = "$tmux_pane" ] && [ "$(tmux_server_id)" = "$tmux_server" ]; then
          die "refusing to retire $name from inside its own pane" 3
        fi
      fi
      if release_pane "$name" "$handle" "${tmux_server:--}" "${tmux_pane:--}" "$(row_get "$row" brief)"; then add_released pane; else add_held pane; fi
      ;;
    *) die "the registry row for $name names an unknown backend" 2 ;;
  esac

  # A session still running keeps its fleet record and attention row, so
  # the fleet goes on seeing it.
  if [ -n "$held" ]; then
    add_held registry
    add_held attention
  else
    # The rung registered the session in the fleet registry under its own
    # handle: the session name on stream-json, the window id on tmux.
    # A tmux row the launch never completed names no window, and the marker may
    # be that of a session of this name still running on another tmux server. So
    # it is left, and holds the row.
    reg_ok=1
    if [ "$backend" = tmux ] && [ "${handle:=-}" = - ] && fleet_marker_named "$name"; then
      reg_ok=0
      printf '%s\n' "$me: $name stays registered over its fleet record: its row names no window, so the record may be a session's still running on another tmux server. The row stays held while that record is there, and mission control does not clear it yet; a later planwright is meant to" >&2
    fi
    marker="$FH/dispatch-markers/${handle:=-}"
    if [ "$handle" != - ] && { [ -e "$marker" ] || [ -L "$marker" ]; }; then
      fields=$(cat "$marker" 2>/dev/null) || fields=''
      /bin/sh "$script_dir/fleet-register.sh" --retire-marker "$marker" --expect "$fields" >/dev/null 2>&1 </dev/null || :
      if [ -e "$marker" ] || [ -L "$marker" ]; then reg_ok=0; fi
    fi
    if [ "$reg_ok" = 1 ]; then add_released registry; else add_held registry; fi
    if /bin/sh "$script_dir/fleet-attention.sh" clear "$name" >/dev/null 2>&1 </dev/null; then
      add_released attention
    else
      add_held attention
    fi
  fi

  if [ -z "$held" ]; then
    # The dispatch marker this launch wrote would hold the unit as in flight.
    r_task=$(row_get "$row" task)
    r_primary=$(row_get "$row" primary)
    if [ "$(row_get "$row" marker)" = 1 ] && valid_task "$r_task" && [ -d "$r_primary" ]; then
      marker_cmd clear "$r_primary" "$r_task" \
        || printf '%s\n' "$me: the dispatch marker for $r_task was not cleared; the unit may read as in flight" >&2
    fi
    if [ "$(row_get "$row" kind)" = mission-control ] && [ "$backend" = stream-json ]; then
      /bin/bash "$script_dir/mc-wake.sh" target remove --program "$(row_get "$row" program)" "$name" >/dev/null </dev/null \
        || printf '%s\n' "$me: the wake target for $name was not removed" >&2
    fi
    rm -rf "${LAUNCHES:?}/$name"
    # A recover restores a missing row from the kept copy, so a copy left
    # behind would bring a retired session back into the registry.
    copy_left=''
    if [ "$backend" = stream-json ] && [ ! -L "$FH/streamjson/$name" ]; then
      rm -f "$FH/streamjson/$name/launcher-row"
      [ ! -e "$FH/streamjson/$name/launcher-row" ] || copy_left=1
    fi
    if [ -e "$LAUNCHES/$name" ] || [ -n "$copy_left" ]; then
      add_held row
    else
      rm -f "$row"
      if [ -e "$row" ]; then add_held row; else add_released row; fi
    fi
  else
    add_held row
  fi
  name_unlock
  released=${released#,}
  held=${held#,}
  if [ -z "$held" ]; then
    printf 'retire\t%s\treleased\treleased=%s\theld=-\n' "$name" "$released"
    return 0
  fi
  printf 'retire\t%s\tpartial\treleased=%s\theld=%s\n' "$name" "${released:--}" "$held"
  return 1
}

# reparent_authorized <session> <source> <dest> <id> — 0 when <id> names, in
# <dest>'s decisions log, a fold-in order for <source> or a yes for <session>.
# Only the destination's log counts: a record there is the order to move into
# that program, which a record in the source's log is not.
reparent_authorized() {
  ra_all=$(/bin/bash "$script_dir/mc-kb.sh" entries decisions --program "$3" 2>/dev/null </dev/null) || return 1
  ra_hit=$(printf '%s\n' "$ra_all" | I=$4 S=$1 F=$2 awk -F '\t' '
    $1 == ENVIRON["I"] && (($4 == "fold-in-order" && $5 == ENVIRON["F"]) || ($4 == "reparent-yes" && $5 == ENVIRON["S"])) { print "y"; exit }')
  [ -n "$ra_hit" ]
}

# reparent_undoable <session> <current> <source> — 0 when <current>'s undo
# log holds a move of <session> out of <source>.
reparent_undoable() {
  ru_all=$(/bin/bash "$script_dir/mc-kb.sh" entries undo --program "$2" 2>/dev/null </dev/null) || return 1
  ru_hit=$(printf '%s\n' "$ru_all" | S=$1 F=$3 awk -F '\t' '
    $4 == "reparent" && $5 == ENVIRON["S"] && index($6, "moved from " ENVIRON["F"] ";") == 1 { print "y"; exit }')
  [ -n "$ru_hit" ]
}

# cmd_reparent <session> --program <dest> (--authority <decision id> | --undo)
# — move a live session's registry program and owner to another program's
# mission control. Only the row changes; the session's process, worktree and
# branch are never touched.
cmd_reparent() {
  [ "$#" -ge 1 ] || usage
  rp_name=$1
  shift
  rp_dest='' rp_auth='' rp_undo=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --program | --authority)
        [ "$#" -ge 2 ] || usage
        case $1 in
          --program) rp_dest=$2 ;;
          --authority) rp_auth=$2 ;;
        esac
        shift 2
        ;;
      --undo)
        rp_undo=1
        shift
        ;;
      *) usage ;;
    esac
  done
  valid_name "$rp_name" || die "refusing the session name '$(sanitize_printable "$rp_name")'"
  [ -n "$rp_dest" ] || usage
  valid_program "$rp_dest" || die "refusing the program name '$(sanitize_printable "$rp_dest")'"
  if [ "$rp_undo" = 1 ]; then
    [ -z "$rp_auth" ] || die "--undo takes no --authority: reversing a move needs none"
  else
    [ -n "$rp_auth" ] || die "refusing to move $rp_name: --authority names the decisions-log record of the fold-in order or the operator's yes, and none was given"
    case $rp_auth in
      *[!a-z0-9-]*) die "refusing the authority '$(sanitize_printable "$rp_auth")': not a decisions-log record id" ;;
    esac
  fi
  fleet_home
  rp_row="$REG/$rp_name"
  [ ! -L "$rp_row" ] || die "refusing the registry row for $rp_name: a symbolic link"
  [ -f "$rp_row" ] || die "no registered session is named $rp_name" 3
  name_lock "$rp_name"
  [ -f "$rp_row" ] || die "no registered session is named $rp_name" 3
  row_check "$rp_row"
  rp_src=$(row_get "$rp_row" program)
  rp_kind=$(row_get "$rp_row" kind)
  rp_state=$(row_get "$rp_row" state)
  valid_program "$rp_src" || die "the registry row for $rp_name names no usable program" 2
  [ "$rp_kind" != mission-control ] || die "refusing to move $rp_name: a mission-control session moves by handover, never by reparent" 4
  [ "$rp_state" = launched ] || die "refusing to move $rp_name: its launch is not complete (state $(sanitize_printable "$rp_state"))" 4
  [ "$rp_src" != "$rp_dest" ] || die "refusing to move $rp_name: it is already in program $rp_dest" 4
  rp_list=$(/bin/bash "$script_dir/mc-program.sh" list 2>/dev/null </dev/null) || die "cannot list the configured programs" 4
  case "
$rp_list
" in
    *"
$rp_dest
"*) ;;
    *) die "refusing to move $rp_name: the program $(sanitize_printable "$rp_dest") is not configured" 4 ;;
  esac
  if [ "$rp_undo" = 1 ]; then
    reparent_undoable "$rp_name" "$rp_src" "$rp_dest" \
      || die "refusing to undo the move of $rp_name: the undo log of $rp_src holds no move of it out of $rp_dest" 4
  else
    reparent_authorized "$rp_name" "$rp_src" "$rp_dest" "$rp_auth" \
      || die "refusing to move $rp_name: $(sanitize_printable "$rp_auth") is no fold-in order for $rp_src and no yes for this session in the decisions log of $rp_dest" 4
  fi

  rp_tmp="$rp_row.tmp.$$"
  if ! (umask 077 && awk -F '\t' -v p="$rp_dest" '
    $1 == "program" { print "program\t" p; next }
    $1 == "owner" { print "owner\tmission-control:" p; next }
    { print }' "$rp_row" >"$rp_tmp") 2>/dev/null; then
    rm -f "$rp_tmp"
    die "cannot rewrite the registry row for $rp_name; nothing changed" 2
  fi
  if ! mv -f -- "$rp_tmp" "$rp_row" 2>/dev/null; then
    rm -f "$rp_tmp"
    die "cannot rewrite the registry row for $rp_name; nothing changed" 2
  fi

  refresh_row_copy "$rp_name" "$rp_row" "$(row_get "$rp_row" backend)"
  rp_unrecorded=''
  rp_note="moved from $rp_src to $rp_dest"
  rp_undo_id=-
  # A reversal logs no undo entry of its own: reversing the reversal would
  # let one authorisation shuttle a session between two programs for good.
  if [ "$rp_undo" = 0 ]; then
    rp_undo_id=$(/bin/bash "$script_dir/mc-kb.sh" append undo --program "$rp_dest" --subject "$rp_name" --act reparent \
      --target "$rp_name" --grounds "moved from $rp_src; to $rp_dest" -- \
      /bin/sh "$script_dir/$me.sh" reparent "$rp_name" --program "$rp_src" --undo 2>/dev/null </dev/null) || {
      rp_undo_id=-
      rp_unrecorded="$rp_unrecorded,undo"
    }
  fi
  for rp_p in "$rp_src" "$rp_dest"; do
    /bin/bash "$script_dir/mc-event.sh" emit --program "$rp_p" -- session-reparented "$rp_name" "$rp_note" >/dev/null 2>&1 </dev/null \
      || rp_unrecorded="$rp_unrecorded,event-$rp_p"
  done
  name_unlock
  rp_unrecorded=${rp_unrecorded#,}
  if [ -n "$rp_unrecorded" ]; then
    printf 'reparent\t%s\tmoved\t%s\t%s\tundo=%s\tunrecorded=%s\n' "$rp_name" "$rp_src" "$rp_dest" "$rp_undo_id" "$rp_unrecorded"
    return 1
  fi
  printf 'reparent\t%s\tmoved\t%s\t%s\tundo=%s\n' "$rp_name" "$rp_src" "$rp_dest" "$rp_undo_id"
}

# row_set_waiting <row> <reason> — rewrite a registry row with its waiting
# field set to <reason> and its waited field to the epoch that reason was
# first set, or with neither when <reason> is empty. Marking the same reason
# again keeps the epoch: the session-keeper counts a park on the operator
# from the later of it and the worker's last turn end, so a repeated wait
# must not restart the park.
row_set_waiting() {
  rs_tmp="$1.tmp.$$"
  if ! (umask 077 && awk -F '\t' -v r="$2" -v t="$(date +%s)" '
    $1 == "waiting" { if (ow == "") ow = substr($0, 9); next }
    $1 == "waited" { if (ot == "") ot = $2; next }
    { print }
    END { if (r != "") print "waiting\t" r "\nwaited\t" ((ow == r && ot ~ /^[1-9][0-9]*$/) ? ot : t) }' "$1" >"$rs_tmp") 2>/dev/null \
    || ! mv -f -- "$rs_tmp" "$1" 2>/dev/null; then
    rm -f "$rs_tmp"
    return 1
  fi
  refresh_row_copy "${1##*/}" "$1" "$(row_get "$1" backend)"
}

# wait_target <name> — lock and check the row of a session that may be marked
# waiting or working: a registered, launched session that is not a mission
# control; sets wt_row.
wait_target() {
  valid_name "$1" || die "refusing the session name '$(sanitize_printable "$1")'"
  fleet_home
  wt_row="$REG/$1"
  [ ! -L "$wt_row" ] || die "refusing the registry row for $1: a symbolic link"
  [ -f "$wt_row" ] || die "no registered session is named $1" 3
  name_lock "$1"
  [ -f "$wt_row" ] || die "no registered session is named $1" 3
  row_check "$wt_row"
  [ "$(row_get "$wt_row" kind)" != mission-control ] \
    || die "refusing $1: a mission-control session is never counted by the host-wide bound, so it is never marked waiting" 4
  [ "$(row_get "$wt_row" state)" = launched ] \
    || die "refusing $1: its launch is not complete (state $(sanitize_printable "$(row_get "$wt_row" state)"))" 4
}

cmd_wait() {
  [ "$#" -eq 3 ] && [ "$2" = --on ] || usage
  case $3 in operator | ci | ready-flip) ;; *) usage ;; esac
  wait_target "$1"
  row_set_waiting "$wt_row" "$3" || die "cannot rewrite the registry row for $1; nothing changed" 2
  name_unlock
  printf 'wait\t%s\twaiting\t%s\n' "$1" "$3"
}

cmd_unwait() {
  [ "$#" -eq 1 ] || usage
  wait_target "$1"
  row_set_waiting "$wt_row" '' || die "cannot rewrite the registry row for $1; nothing changed" 2
  name_unlock
  printf 'wait\t%s\tworking\n' "$1"
}

# bound — the host-wide bound against every counted session: how many slots
# work holds, how many sessions only wait (and so hold none).
cmd_bound() {
  [ "$#" -eq 0 ] || usage
  fleet_home
  bd_limit=$(/bin/sh "$script_dir/resolve-config-knob.sh" --key fleet_host_max_live_workers --type threshold --no-degrade </dev/null 2>/dev/null) \
    || die "fleet_host_max_live_workers cannot be resolved to a number or off" 4
  bd_held=$(host_live_counts mc-zzz-zzz-9999999999 99999999999)
  bd_w=$(printf '%s\n' "$bd_held" | awk -F '\t' '{ n += $2 } END { print n + 0 }')
  bd_z=$(printf '%s\n' "$bd_held" | awk -F '\t' '{ n += $3 } END { print n + 0 }')
  printf 'bound\t%s\t%s\t%s\n' "$bd_limit" "$bd_w" "$bd_z"
}

cmd_list() {
  [ "$#" -eq 0 ] || usage
  fleet_home
  [ -d "$REG" ] || return 0
  [ -r "$REG" ] && [ -x "$REG" ] || die "cannot read the registry $(sanitize_printable "$REG")" 2
  set +f
  set -- "$REG"/mc-*
  set -f
  for f in "$@"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case ${f##*/} in *.tmp.*) continue ;; esac
    [ -r "$f" ] || die "cannot read the registry row $(sanitize_printable "${f##*/}")" 2
    if ! row_format_ok "$f"; then
      printf '%s\n' "$me: skipping the registry row $(sanitize_printable "${f##*/}"): its format field is not $FORMAT" >&2
      continue
    fi
    l_tier=$(row_get "$f" tier)
    l_reserved=$(row_get "$f" reserved)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${f##*/}" "$(row_get "$f" program)" "$(row_get "$f" kind)" \
      "$(row_get "$f" scope)" "$(row_get "$f" backend)" "$(row_get "$f" launched)" \
      "${l_tier:--}" "${l_reserved:--}"
  done
}

cmd_kinds() {
  [ "$#" -eq 0 ] || usage
  for k in $KINDS; do
    kind_row "$k"
    printf '%s\t%s\t%s\n' "$k" "$K_PROFILE" "$K_KEY"
  done
}

[ "$#" -ge 1 ] || usage
verb=$1
shift
case $verb in
  -h | --help) help_text ;;
  launch) cmd_launch "$@" ;;
  name) cmd_name "$@" ;;
  adopt) cmd_adopt "$@" ;;
  retire) cmd_retire "$@" ;;
  reparent) cmd_reparent "$@" ;;
  wait) cmd_wait "$@" ;;
  unwait) cmd_unwait "$@" ;;
  bound) cmd_bound "$@" ;;
  list) cmd_list "$@" ;;
  kinds) cmd_kinds "$@" ;;
  *) usage ;;
esac
