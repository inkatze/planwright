# The typed verbs

Every outward act a session makes (a push, a pull-request write or review, a
ready flip, a merge admission, a thread reply, a message, a status record, a
release, the kickoff's publish of a signed spec) has one typed verb in the
core. Each verb takes a fixed set of options, each one word of a fixed form,
and its identifiers must match the session's row exactly, except the
repository, which compares case-insensitively as the forge names it. The schemas and
forms are in `core/internal/verb/verb.go`; what each verb does with a call is
in `core/internal/act/`.

## While the verbs are dark

No session has a row until the core is live, so the verbs act for no one:
`planwright verbs-live` prints `dark`, and `planwright verb <name> ...` reads
the call against its schema and then refuses it. Each shell path keeps its
current behaviour meanwhile:

- `scripts/release-publish.sh` asks the core once, at its first outward act.
  Once the core answers `live`, the tag push, the Release creation and the
  release pull request's relabel are verb calls; a dark core, or one that
  cannot be started, leaves them to the script.
- The kickoff publish runs `scripts/kickoff-spec-push.sh`. The core carries a
  port of it, `planwright kickoff-publish <spec>`, with the same messages,
  exit codes, scope binding and hook locale, and holds its remote as the push
  verb does: no setting from the repository, the worktree, the call or its
  environment may redirect the push, and `origin` must
  be a repository on the forge's host. Its argument and checkout
  refusals are compared side by side with the shell original under
  `core/compare/kickoff-publish/` (see [comparison.md](comparison.md)); the
  scope binding and the push itself are not among the compared cases. The
  script becomes a shim of the port once that comparison passes on every
  platform the suite runs on.

## A refusal names its path

A refusal outside the floor carries the path that would make the act: a
verb, a kind of session, or an approval record for the act. A refusal with no
path, or a path naming a verb or session kind the core lacks, fails
`verb.Check`, which the verb and act tests run over every refusal they draw.
The floor's refusals name the floor kind that holds
the act instead.

## The push verb's check

A push is judged on the refs git resolves for it, not on the words of the
call: the verb pushes with a pre-push hook of its own (`planwright
pre-push-check`), which holds each resolved ref to the session's row and then
runs the repository's own pre-push hook with the same input. The remote's URL
must name the row's repository on the forge's host, over https or ssh, and
the hook refuses a push git resolves to any other URL than the one the verb
checked. A setting or variable that may change how the push reaches its
remote or authenticates (any `url.`, `credential.`, `http.`, `ssh.` or
`protocol.` key, an SSH or proxy command, a remote key outside its URL,
refspecs and fetch settings, or a git or proxy variable outside a short
allowlist; `core/internal/push/transport.go` holds the lists) is refused when
it comes from the repository, the worktree, the call or its environment, and
allowed from the user's or the system's git configuration.

## Checks that hold the verbs' surroundings

- The gate list (`core/internal/gatelist/gates.tsv`) names, for each human
  gate of `doctrine/human-gates.md`, the mechanism holding it outside the
  floor, or an open gap naming its intended home. Its test fails on a gate
  with no row.
- The settings-profile floor (`core/internal/profilefloor/rules.tsv`) lists the
  deny or ask rules every shipped `config/*-settings.json` profile carries for
  the floor's acts. Its test fails on a profile missing one.
- `planwright doctor forge-rules --repo <owner/name>...` prints each
  repository whose default branch lacks a direct-push, force-push or deletion
  hold on the forge, or whose rules cannot be read; a repository holding all
  three prints nothing. It exits 1 when it printed a line.
- `planwright doctor failures --store <dir>` prints one tab-separated
  `failure` row per core verb the harness keeps refusing for a kind of session
  in a program: the program (`-` for none), the kind, the verb, when it was
  first refused and how often. A failure stays open until the verb next
  succeeds for that kind there; with none open it prints `failures none`. It
  exits 0 either way, and 1 on a store that does not exist.
- `planwright doctor processes [--store <dir>] [--root <dir>]` prints each
  program's recorded runners and loops, whether each runs and the install root
  it runs from, and `none` for a program with none ([sessions](sessions.md#long-lived-processes)).
