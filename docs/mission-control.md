# Mission control: one conversation for a whole program

Mission control is a standing conversation that runs a program of work for
you: one or more repositories, the specs that describe the work, and every
agent session doing it. You talk to it in plain words. It starts the
sessions, keeps them moving, answers what it can on your behalf, and brings
you only what needs your judgment, each item packaged so you can decide
from that message alone. You do not need to know how planwright works
inside to use it; it does that part for you.

What it never does, whatever it is told:

- merge a pull request (merging is yours);
- approve a spec, or start reviewing one with you unless you ask;
- send a message to a person without your yes on the exact text and the
  recipient;
- edit a repository itself (every change is made by a session it starts);
- change your settings or loosen its own guardrails (it hands you a
  settings change ready to apply instead).

## First run

Open Claude Code and type:

```text
/mission-control
```

With no program set up yet, mission control sets one up with you. It asks
only what you can answer from your own work, one question at a time, and
settles the rest itself, telling you in one plain line what it chose so you
can change it:

- **What the work is and which repositories it touches.** Asked first. It
  suggests the repository you are in and a short name to come back with.
- **Where your specs live.** Found in the repository; asked only when it
  finds none.
- **Your code host.** It checks that the GitHub CLI is signed in
  (`gh auth status`) and stores nothing: no token, no password. Only if you
  are signed out does it tell you how to sign in.
- **Where the state of the work lives.** It uses the default (see
  [State sources](#state-sources)) and says where each kind of fact comes
  from; tell it if your work items live in a tracker instead.
- **Duties to turn on.** One yes or no for the recommended set, each duty
  in one line by what it saves you, or name the changes you want; none is
  on until you say yes (see [Duties](#duties)).
- **Your voice and quiet hours.** None until you state them, any time.

It then writes the program's configuration, sets up the program's private
folder, records your answers, starts its background watchers, and tells you
in one line per write what it wrote. If a write is refused, you hear why
and that question is asked again.

How much it explains as it goes is up to you: guided (the default on a
fresh installation, explaining each idea the first time it comes up),
standard (hints only when you seem stuck) or expert (asks and moves on).
Say which you want at any time; it is remembered.

**Its guardrails are checked first.** Before any work, and again each
time its timer wakes it with something to handle, mission control checks
that its safety settings are in force: the deny list and guard hooks its
settings profile ships. If they are not, or the check cannot run, it tells
you why in one plain line
and holds back (no launch, no answer, no request; it still keeps its own
records) until a later check passes; its launcher refuses to start a
session for the same reason. A session you open yourself and type
`/mission-control` into carries no such profile, so it holds back unless
your own settings already hold those guardrails. To start a session that
passes the check, for a program already set up, run this in your own
terminal inside tmux, from the
directory it should start in (`<planwright>` is planwright's install root):

```sh
<planwright>/scripts/mission-control-launch.sh launch --program <name> --kind mission-control --scope attended --backend tmux
```

It opens a tmux window in the background, running mission control for
that program under its profile; switch to that window to work with it.

**One session on a different model.** `launch --model <alias>` (and
`--effort <level>`) sets the model for that one session only: no setting
changes and no other launch is affected. Once usage passes a model's cap the
launcher lowers ordinary launches (its output then carries a `tier-note`
line saying so) and refuses a `--model` it would lower; add `--reserved` for
a session you chose to run at that model anyway. `list` shows the choice and
a relaunch keeps it. The flags do not apply to a tmux window launch.

**Folding one program into another.** When you order it, mission control
moves each live session of the folded program to the surviving one, so the
session's prompts, stalls and events reach the new program, and its list and
retire work from there:

```sh
<planwright>/scripts/mission-control-launch.sh reparent <session> --program <destination> --authority <decision id>
```

The id names your order (or your yes for one session) in the destination's
decisions log; without one the move is refused and nothing changes. Only the
session's entry in the registry changes: the session itself keeps running
where it is. Each move is an event in both programs' logs and an undo entry
in the destination's, which puts the session back and needs no authority:

```sh
<planwright>/scripts/mc-kb.sh revert --program <destination> <undo id>
```

A move that lands but could not record its undo entry or an event exits 1
and names what is missing; the session has moved, so record that by hand
rather than retrying.

**The program's private folder** sits under your planwright configuration
folder, outside every repository, and is never committed. It holds the
rules you set, what mission control has learned about the program, its
logs of what it decided and how to undo each act, and the note it leaves
for its successor. It holds no secret. Ask mission control where it is.

## State sources

Different facts about a program live in different places: work items in a
tracker or in the specs, code state on the code host, decisions in the
specs or a document, deadlines wherever you keep them. For each kind of
fact, you tell mission control where the truth lives and how it can know
it:

- **Read directly:** a place it keeps up itself, through the sessions it
  starts, and so can always read, such as the specs.
- **Kept fresh:** a place it copies on a schedule, such as your pull
  requests on the code host. Every report built from it says how old the
  copy is.
- **Only cited:** a place it cannot read yet, such as most trackers,
  document tools and design tools. It keeps the links and what you told it,
  and never claims to know the current state there; when it reports on such
  a fact, it says the picture is yours, not a fresh reading.

It offers a starting map and you change it as you like. It never guesses a
place for you.

## Duties

A duty is a job mission control does for you in the background, each with
a one-line summary of what it saves you. The ones that ship cover keeping
sessions moving and closing them when their work lands or they sit idle, turning what waits
on you into decide-ready items and drafts, checking that a pull request is
really ready before it is offered and telling you, with the one command to
run, each one that was ready to merge at its last look at the code host,
and saying so when it cannot tell rather than leaving one out (it never
merges itself), predicting
overlapping changes and merge order, letting known dates set priorities,
measuring where the work's time
goes and raising the biggest bottleneck, preparing what you need before a
decision, recording how to undo each act, checking what was done against
your rules, noticing what you keep doing by hand, and holding new work
near your account's usage limit until it resets
([below](#usage-windows-and-the-reset-queue)). If you run several
programs with one hub program over all their repositories, and the hub's
duties leave out the readiness check (it is on by default), the hub hears of
every pull request ready to merge in them without checking readiness itself:
the program that checked it tells the hub too. Recording how to undo,
the check against your rules and noticing repeats
do not run in the background yet, and turning them on changes nothing for
now: mission control records how to undo its acts and proposes automations
as it works with you, and the check against your rules does not run yet.

Ask for the list at any time ("what duties are there?"), and turn any duty
on or off by saying so. A duty that is off watches nothing and costs
nothing. A duty can also run in a trial mode first: it decides as if it
were on, writes down what it would have done, and bothers you with none of
it, so you can compare before you trust it. Moving it out of trial is your
call; mission control suggests it once the trial agrees with you often
enough.

The watching itself is done by small scripts, not by an agent sitting in a
loop, so a quiet program costs very little.

## Usage windows and the reset queue

Claude accounts have usage windows: a five-hour session window and a
weekly one. When either reaches the hold level (90% unless you set
another), mission control stops starting new sessions and lines the next
pieces of work up instead, each with its instructions already written,
in a queue that survives restarts. Work you ask for yourself still
starts, and so does a mission-control session, such as a fresh one
taking over from the old one; each start of work you asked for is
recorded, and named in the report after the reset.

When the window resets, nobody has to be there: the watcher sees the reset
time pass, starts the queued work, and resumes each background session it
started that stopped on the limit, telling it what happened and to pick up
where it left off. It resumes them one at a time across the computer: a
session idle for hours has lost its prompt cache, so its first turn re-reads
its whole conversation, and several at once can spend the fresh window in a
minute. Each next resume waits a set gap after the last one, a probe
included (five minutes unless you set another). When a reading taken since
that last resume shows the five-hour window (the status line's figure, or
the session reading with the latest reset), the next resume also waits for
the higher of the two to be under a set ceiling (60% unless you set
another). The sessions waiting their turn sit in the queue meanwhile, and
one you retire while it waits is not resumed.
Mission control is then woken without you: a background session gets the
wake as a turn, and an attended one through its panel (one running without
the panel only has the wake waiting in its input box). The first thing it
tells you is only what landed, what needs your decision and what failed
while the window was full, and which queued work is still waiting and
why; routine starts and resumes stay quiet. Queued work that does not
start is tried again later; only an attempt at a reset counts, and work
refused at three counted attempts is reported failed and dropped. A session
waiting its turn to resume counts each resume that fails once its turn
comes, at a reset or not; the waiting itself never counts. Work the budget
or the resume stagger (its gap, its ceiling or another program's resume)
holds back is never dropped.

A session that hit the limit holds every session on the computer, and the
time the limit says it resets is not trusted on its own. When that time
passes, the watcher resumes one stopped session first, the one stopped
longest, and waits for the usage reading it brings. Only a reading taken
after the limit was hit, under each window's lowest restriction threshold,
releases the rest. If that session hits the limit again, everything stays
held until the next stated reset. With no stopped session to try, the
watcher tells you once, and the hold waits for a reading or for you to
tell mission control to resume. An account without one of the windows (no
five-hour limit, no weekly limit, or no limits at all) needs a reading of the
windows it has and nothing more: while the newest reading taken after the
limit was hit leaves a window out, an older reading of that window, such as
one from the account used before a switch, holds nothing, and neither does a
hold on it set before the switch. A reading of the window a background
session receives after the limit was hit, at or over the window's lowest
restriction threshold, keeps it from reading absent until its own reset (the
status line's figure does not), and one over the limit counts as 100%. A
reading that carries a window whose name looks like the missing one (the
five-hour one renamed, say) never counts as having none; that window then
needs a reading of its own, as before, and while the newest reading leaves a
window out and reads neither (one plainly showing no limits at all aside),
nothing is released. Once released, a reading taken before the release, such
as the earlier account's, does not start a new hold, unless the computer's
clock has since been set back past the release.

The usage figures come from your status line's copy of Claude Code's own
rate limits, and on a computer running only background sessions from the
readings those sessions receive. With neither, nothing is held ahead of
the limit: a session that hits it is held, and released as above. An
account billed in dollars rather than usage windows reports no windows,
so the same rule applies.

## Proposals

When mission control notices a repeat (you give the same answer to the
same question, or take the same manual step after the same kind of event),
it may propose making it automatic. When a safety guard keeps refusing for
a reason a setting controls, it proposes that setting, saying what it would
change and which file it goes in. A proposal says what it noticed, what
it would change, how often that would run, where you would still step in,
what it costs, and how to turn it off, and you can always say no:

- **Yes:** it applies the change where it is allowed to (your rules, the
  program's configuration, which duties are on), and logs how to undo it.
  A change to your Claude Code settings or to a guard's setting is handed
  to you ready to apply, never made for you; a change to a repository is made by a session it
  starts, landing as a draft pull request you review.
- **Not now:** it holds the proposal until a date or an event you name.
- **No:** it records that and does not ask again unless the pattern
  changes.

Nothing turns itself on.

**Rules you state directly** skip the proposal. Say "from now on, never
ask me before closing a finished session" and it is recorded at once,
echoed back in one line, and can be undone with "undo that". A later
statement on the same subject replaces the earlier one, and if two of your
rules seem to collide, it asks you which you meant rather than deciding.

## Preferences

Almost everything mission control does that you might want done
differently is a setting with a sensible default: how often it checks the
code host, how long a session may sit still before it is treated as
stuck, how long a session may run or sit idle before a fresh one takes
over, when it hands over to a fresh session, how much it explains, how a
spec review you ask for runs, where drafts go, and more. The simplest way
to change one is to say what you want ("explain less", "treat a session as
stuck after twenty minutes"). A setting that changes how much it may do
on its own, what it spends or what it copies is handed to you ready to
apply rather than changed for you. Each setting, its default and why that default
was chosen is listed in the
[options reference](options-reference.md).

## Resume

Coming back is one act: type `/mission-control` again, with the program's
name after it if you run more than one. With exactly one program set up,
the name can be left off; with several, it asks which; with none, it starts
the first run.

Type `/mc-panel` in that session to close the mission-control panel beside
the conversation when you can see it, or to show it when you cannot
(`/mc-panel open` or `/mc-panel close` to choose).

The panel adds a health line only when something its duties should have
caught slipped past them (a session running too long or after its pull
request landed, a permission prompt left waiting, a mission control stuck
on its own dialog or past its handover point, CI jobs queueing for much of
their run time or with no finished run yet, an idle session), saying
"unknown" where it cannot tell; its bounds are in the
[options reference](options-reference.md).

When you update planwright and reload, mission control notices: the panel
shows a short notice with the new version, and mission control rereads
what changed before it next tells you how something works. An update can
also add safety rules that a mission control already running started
without. One started by the launcher keeps working under the rules it was
launched with and tells you once what is new: its next handover starts with
all of it. You can add a new deny rule sooner, to the settings file it
names, but it then binds every session that reads that file, workers
included, and can refuse a file write their work needs. A new guard hook
comes only with the handover. Where only your organization's managed
settings count, the handover is refused until that file holds the new
rules. A session you opened yourself is held to the new rules at once, so
it holds back until your settings carry them.

The fresh session rebuilds its picture from what is recorded (your rules,
the program's folder, the code host, the specs and the sessions still
running), never from a stale summary. Its first message says what changed
since you last looked, what waits on you, and what is moving. If an older
mission-control session for the same program is still open, the new one
takes over the program. An old one that does not let go in time is shut
down if mission control started it; one you opened yourself stops acting
for the program and ends itself once it notices (Handover, below).

Ask for status at any time ("where are we?"). It answers in one fixed
shape: decisions waiting on you first, then what landed, then what is
moving.

While you are away it keeps going: sessions keep working, answers it can
give on your behalf are given and logged, and anything that needs you
waits in order for your return, with nothing dropped. Only the session
that asked a question waits for your answer; mission control never stops
everything else to wait on you. A question that
comes with a stated default, and goes unanswered for as long as it says
it will wait, settles on that default or is set aside for later; it shows
you each one settled that way, and you can reverse it.

## Handover

A long conversation eventually fills up. In the session you started
yourself, mission control lets it compress: it then reloads your rules and
checks its picture against the records before doing anything else, and
tells you only if that check fails. The panel never asks you to hand over.

A session mission control launched on its own hands over instead, since no
terminal has to move: it writes a note of everything open, starts its
successor, the successor checks that it holds every rule and open item
against that note, and the old session closes. You see one line saying it
happened.

The old session ends itself: once it gives up the program name, or finds
it already taken, its panel ends it as soon as its last turn finishes,
closing its terminal too when Claude Code was all that terminal ran. The same
happens to an older mission-control session you started yourself when you
open a new one for the program, once it notices the name is taken; one that
never gets to notice (it is stuck, say) stays open and you close it. A
session without the panel cannot end itself; it stops working and says it
can be closed.

Whenever a new session takes over (a handover, or your own resume), it
waits briefly for the old session's process to end, where the old session
recorded which process it was (sessions from an earlier planwright did
not). If the old session is still running after that, mission control
does not call it closed: it raises an item naming the process, so you know
which session to close.

A mission-control session that mission control starts, a successor
included, runs in Claude Code's auto mode, so a routine command does not
leave it waiting on an approval no other session is allowed to give.
Auto mode lets Claude Code's own safety check approve a routine command
in place of asking you. It changes nothing about what is forbidden:
merging, editing a repository, changing settings and the other refusals
at the top of this page still stop it, and marking a pull request ready
for review, where your repository leaves that to you, still asks you in
its window. If that safety check keeps refusing, the session pauses auto
mode and asks you in its window. A mission-control session you open
yourself keeps your own settings.

In auto mode, the same check also judges the approvals mission control
gives to the sessions it runs, and the messages it sends them. It can
refuse one even when that session's own settings allow the act. planwright
cannot turn the check off while auto mode is on, and the check gives only
a short label as its reason, not how it decided. In one session we looked
at, one of 189 approvals written in the same form was refused; why that one
was is a guess, and it can happen again. When it does, mission control
gives you the refusal in its exact words, looks for no other way to get the
same thing done, and leaves the act to you.
