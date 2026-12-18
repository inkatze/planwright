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
  config files and both `config.worktree` files, the submodule git
  directories, the worktree's `commondir` and `gitdir` pointers and its `.git`
  entry (a primary checkout's `.git` is the shared git directory its commits
  write, so it stays writable). Every other worktree's git directory, as the
  launch lists them, is denied too, as are the step records under
  `.claude/steps` and the core's data home.
- **Credentials.** Every forge credential source in
  `core/internal/sandbox/credentials.tsv` is denied: configuration files,
  credential-helper stores and caches, agent sockets and token variables. A
  launch whose environment moves gh's, glab's or the XDG configuration
  directory hides the directory it moved to as well. The catalog holds forge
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
its tests fail a rendered profile with any one of them. It reads keys exactly
as written, so a key in another letter case, a key it does not know and a key
given twice are each a finding, not a setting it reads past.

## The core's state, write-denied

`core/internal/sandbox/state.tsv` lists file-tool deny rules over the core's
state: the store and the decision log in the core's data home (and, for a
moved home, by the store's own file names), the step records, the installed
plugin's policy data and settings profiles, and a launch's generated profile.
Every shipped settings profile under `config/` carries each, and so does the
rendered sandbox profile; a test fails a profile missing one or allowing it.
The shipped profiles' rules are not behind the live switch: they hold every
session's file tools as soon as they merge.
The rendered profile also carries a rule over the launch's own resolved data
home, so wherever it was moved the whole home (the store directory and the
hook executable among it) is closed to the file tools, as the sandbox's write
deny closes it to the shell. The shipped profiles cannot name a home moved at
launch, so for them a moved home is held only by the store's file names.
The floor also guards the store's and the decision log's files by name, so a
shell write to them is a floor act wherever the data home was moved. Records
are written through the core's verbs, which run outside the session.

## The parser tier

`core/internal/parsertier` judges a shell call only for a session the host
does not sandbox. It parses the command with a real shell parser and allows
it only when every word is literal after quote removal and
`core/internal/parsertier/allow.tsv` names the command and each option. Any
expansion, pattern, tilde, `eval`, `source`, alias or function, a here-document,
a write through a redirection, a construct it does not read, or a run of a
file asks. An option whose value the command reads as optional takes it only
in its own word, so the next word is judged on its own. The allow-list holds
only commands that read: a build, a test run, a task runner and a commit each
run files the session could have written, so they ask where no sandbox holds
them.

What an allowed command reads is judged too. A path at or under a forge
credential source the profile would hide, or a recursive read of a directory
holding one, asks. git's operands must stay inside the session's worktree
(git compares any two files outside a repository on its own), and gh names a
repository only as `OWNER/REPO` and takes no URL or host, which would send
the forge token elsewhere.

An outward act in shell text (a push, a pull-request or issue write, a
release, a forge API write) is refused, not parsed, behind a path, a wrapper
such as `env`, `timeout` or `xargs`, or gh's repository option alike. The
refusal names the typed verb that performs it, or says that no typed verb
performs it from a session.

## What the go-live run records

Task 7.1's measured run records the host results these packages cannot show
from fixtures: an OS-level refusal of a write outside the worktree, of a write
to the store or a record file and of mission control's repository write; a
shell push finding no credential; and every toolchain command that failed
inside the sandbox. Two limits are known now. An operating-system keychain the
host's sandbox cannot hide is reported there, not listed in the catalog. And
today's step recorder runs as a shell script inside the session, so once the
profile is live it is refused its record files until it runs through the
core; the must-allow set at go-live catches that.
