# The sandbox profile and the parser tier

Workers and mission controls run their shell under the host's OS sandbox
where the host has one; a host without one has the parser tier judge each
shell call instead (core-rewrite REQ-D1.5, REQ-D1.8, D-5). Both are built in
the core and merged dark: the profile's live switch is off, so no launch runs
under it yet and no session's outcome changes. Task 7.1 turns it on, first for
one program and then everywhere, through [the live switch](live-switch.md).

## The profile

`core/internal/sandbox` renders one launch's settings fragment from where the
session lives (its home, worktree, git directories, scratch and the core's
data home) and the host's capability row:

- **Writes.** A worker writes its worktree, its scratch and the repository's
  shared git directory; mission control writes its scratch only, its
  repository and git directory being denied, so it has no repository write.
  Inside those, whatever a git running outside the sandbox later reads as
  configuration or as a pointer stays unwritable: the hooks directory, both
  config files and both `config.worktree` files, the shared git directory's
  `modules` directory, the worktree's `commondir` and `gitdir` pointers and
  its `.git` entry (a primary checkout's `.git` is the shared git directory
  its commits write, so it stays writable). Every other worktree's git
  directory, as the launch lists them, is denied too, as are the step records
  under `.claude/steps` and the core's data home. A worktree the launch lists
  inside a worker's own is refused, since the worker could write its `.git`
  pointer; mission control writes no worktree, so it is not refused. The
  launch passes resolved paths, compared as text, so a linked or aliased
  spelling of a worktree is not caught, and a worktree made after launch is
  not in the list.
- **Submodules are not held.** A session can write a submodule's `.git` file
  to point at a git directory anywhere it writes, so the profile cannot deny
  every submodule configuration. The core's own git runs instead with
  `core.fsmonitor` off and submodules ignored, so no such setting runs a
  command through it. Any other git run outside the sandbox in that checkout
  (the operator's own included) still reads them.
- **Credentials.** Every forge credential source in
  `core/internal/credsrc/credentials.tsv` is denied: configuration files,
  credential-helper stores and caches, agent sockets and token variables. The
  sandbox, the parser tier and the floor read that one catalog. A launch
  whose environment moves a credential home (gh's, glab's or hub's
  configuration, Git Credential Manager's plaintext store, Docker's
  configuration, or the XDG configuration or cache directory) hides where it
  moved to as well, and a variable the catalog does not know refuses the
  launch. The catalog holds forge
  credentials only; a secret no forge reads stays readable through it, and the
  worker profile's Read deny rules are what hold those. No Unix socket is
  opened to the sandbox, which keeps a credential helper or an agent behind
  one out of reach.
- **No way out.** Unsandboxed retry is off and no command is excluded from the
  sandbox; sandboxed commands run without a prompt.
- **Required where it can run.** On a host whose capability row says it can
  run the sandbox, the profile sets `failIfUnavailable`, so the harness exits
  rather than run a session whose sandbox did not start, and `Admit` refuses
  such a launch. A host without one is admitted to the parser tier, and the
  admission carries the line that says so.

`Check` holds any profile to what its launch needs and names each loosening;
its tests fail a rendered profile with any one of them. It walks the profile
from its root and reads keys exactly as written at every level, so a key in
another letter case, a key it does not know and a key given twice are each a
finding, not a setting it reads past.

## The core's state, write-denied

`core/internal/sandbox/state.tsv` lists file-tool deny rules over the core's
state: the store and the decision log in the core's data home (and, for a
moved home, by the store's own file names), the step records, the installed
plugin's policy data and settings profiles, and a launch's generated profile.
Every shipped settings profile under `config/` carries each, and so does the
rendered sandbox profile; a test fails a profile missing one or allowing it.
The worker profile alone leaves out the step records: workers write their
own through the file tools until the core stamps them, and the deny returns
then.
The shipped profiles' rules are not behind the live switch: they hold every
session's file tools as soon as they merge.
The rendered profile also carries a rule over the launch's own resolved data
home, so wherever it was moved the whole home (the store directory and the
hook executable among it) is closed to the file tools, as the sandbox's write
deny closes it to the shell. The shipped profiles cannot name a home moved at
launch, so for them a moved home is held only by the store's file names.
The floor also guards the store's and the decision log's files by name, so a
shell write to them is a floor act wherever the data home was moved. So is a
write to the operator's `routine-classes.json`, and a command given the
store's database, `store/core.db`, as an argument, a read included. The floor
holds git's and gh's path operands to its credential check, which knows every
catalog source by name, and passes over message and pattern values. Records
are written through the core's verbs, which run outside the session.

## The parser tier

`core/internal/parsertier` judges a shell call only for a session the host
does not sandbox. It parses the command with a real shell parser and allows
it only when every word is literal after quote removal and
`core/internal/parsertier/allow.tsv` names the command and each option. Any
expansion, pattern, tilde, `eval`, `source`, alias or function, a here-document,
a write through a redirection, a construct it does not read, a command past a
parsing limit, or a run of a file asks. An option whose value the command reads
as optional takes it only in its own word, so the next word is judged on its own. The allow-list holds
only commands that read: a build, a test run, a task runner and a commit each
run files the session could have written, so they ask where no sandbox holds
them. gh's `--jq` is not allowed: its expression can read the environment,
token variables included.

What an allowed command reads is judged too. A path at or under a forge
credential source the profile would hide, or a read of a directory holding
one at any depth (a recursive flag, or `diff` on a directory),
asks. Symbolic links are followed before the comparison, and a recursive
read of a tree holding a link asks. A link the tier cannot resolve asks, as
does a path with a `..` segment. A read into a process asks, whether typed
or reached through a link: `/dev/fd`, a process's `root`, `cwd`, `fd` or
`environ` at any depth under `/proc`, and any recursive read of or into
`/proc`. On macOS
the comparison ignores letter case, as its file system does. Commands that
read no file (`echo`, `basename`, `dirname`, `pwd`) are not path-checked.
git's operands must stay inside the session's worktree (git compares any two
files outside a repository on its own), and gh names a repository only as
`OWNER/REPO` and takes no URL or host, which would send the forge token
elsewhere.

An outward act in shell text (a push, a pull-request or issue write, a
release, a forge API write) is refused, not parsed, behind a path, a wrapper
such as `env`, `timeout` or `xargs`, a wrapper's or a shell's command
string, a git alias set with `-c` (through other aliases and leading global
options), or gh's repository option alike. The tier reads past words it
cannot judge to find one, and a refusal anywhere in the call wins over an
earlier ask. The refusal names the typed verb that performs it, or says that
no typed verb performs it from a session. A spelling the tier does not read
asks rather than being refused: a command git runs for each submodule, on
each rebased commit or in a bisect, `hub` and `glab`, and a `-c` value that
is not literal.

## The launch

A worker or mission-control launch (`scripts/fleet-streamjson.sh`) asks
`scripts/sandbox-launch.sh` whether it runs under the profile. That is off
unless the `core_sandbox_launch` setting is on, and with the setting on it is
the core that decides: `planwright sandbox profile` reads the profile's live
switch for the launch's program (from mission control's tower id) and exits 3,
changing nothing, unless the switch covers it. A covered launch is laid out
from its worktree (which must be the top of a work tree), checked with
`Check`, probed where the host can sandbox (a bubblewrap or `sandbox-exec`
run of `true`), merged into
the launch's settings and admitted with `Admit`; each admission, and each
refusal by `Admit`, is logged with the profile's digest. An as-launched
relaunch asks the same question before it stops a session (`--probe yes`), and
the core logs that answer the same way, so the log can hold an admission no
launch followed. A launch refused
before admission (a worktree that is not the top of a work tree, a failed
`Check`, a base settings file with a sandbox block of its own) is reported on
stderr only. A refused launch does not start. A tower is
never put under the profile.

A covered session's step records are written outside its sandbox. The
session's own process starts `planwright record-broker` in the background and
then becomes the session once the broker marks its spool ready (a broker that
does not start ends the launch), so the pid the launcher records, and every
signal the stop path sends, are the session's; the broker serves until its
parent is gone and logs to `record-broker.log` in the worker's state
directory. Each call ends when its caller stops waiting, its body run in a
process group of its own that ends with it, and a call that stops waiting
takes its request back. It
serves a spool directory in the session's scratch, made fresh before the core
is asked; the session's `planwright step-record` finds the spool in
`PLANWRIGHT_RECORD_SPOOL` and writes a request there instead of touching the
records. The broker checks every request before it runs it: the working
directory lies inside the session's worktree and any `--worktree` names it,
and a call that reads a worktree then runs on it as the broker resolved it
(`excerpt` and `args-digest` read none and take no `--worktree`); the verb is
one of the recorder's local verbs (`status`, which posts to the forge with
the operator's credentials, is refused); only `PLANWRIGHT_STEP_*` variables
pass; a request past the time its call stopped waiting is not run; and an
excerpt file, whatever its name, is copied in from the worktree or the
scratch without following a link out of them, refused when it is not a
regular file or is longer than the broker keeps. A refusal exits 2. The
spool is the transport because the sandbox opens no socket.

The `core_sandbox_launch` setting is read only from the plugin's default and
the operator's adopter overlay: a worker writes its worktree's
`planwright.yml` and `planwright.local.yml`, so neither can switch the
sandbox off for its next launch. No variable a session's environment sets
locates either for that read: the home, Claude directory, plugin roots and
overlay overrides are dropped, and the overlay is looked for under the
Claude directory the plugin is installed in. A copy outside a plugin cache
finds no overlay and reads the default.

## Until a launch is covered

The hook logs what the profile would allow or refuse for every shell and
file-tool call ([the shadow hook](shadow-hook.md)), so the profile's shadow
window can close before any launch runs under it. It closes only once a run on
the same host has shown the real sandbox refusing what this version of the
profile denies. Where it left calls unread, their share must also be within the
limit, and a sample of them reviewed, with a ruling on each one its reader could
not judge
([the live switch](live-switch.md#what-a-window-leaves-uncounted)).

## What the go-live run records

Task 7.1's measured run records the host results these packages cannot show
from fixtures: an OS-level refusal of a write outside the worktree, of a write
to the store or a record file and of mission control's repository write; a
shell push finding no credential; and every toolchain command that failed
inside the sandbox. Known limits: an operating-system keychain the host's
sandbox cannot hide is reported there, not listed in the catalog. `step-run`
is not brokered, so its own read of the store fails inside the sandbox once
the step machine is live. The `review-loop` verbs are not brokered either:
each opens the store in the core data home, which the profile does not let a
session write, so a sandboxed session's `/polish` fails at its first
`scripts/review-loop.sh` call. `planwright approval ask` writes the store too, so
a sandboxed session cannot open a question for the operator's approval. The profile does not go live, in a trial or in
Task 7.1, until those verbs are brokered. Whether the core's executable runs
from a data home the sandbox makes read-only is shown by that run, not by
fixtures.
