# Delivering the core executable

The core is one `planwright` executable, prebuilt per platform. Nobody
installs a toolchain for it: the plugin ships a small shell launcher,
`libexec/planwright`, and the launcher fetches the executable at session
start or the first time it runs.

## What happens on first use

A shim, or a skill holding the plugin's resolved root, runs
`<root>/libexec/planwright <verb>`. The launcher is kept out of a top-level
`bin/`: Claude Code would put that folder on the Bash tool's `PATH`, but a
plugin distributed through claude.ai organization settings is rejected if it
carries one, and `claude plugin validate --strict` fails on one. On first
use for a plugin version, with no older verified copy to run instead
(below), the launcher:

1. reads the version from the installed manifest and picks the asset for this
   OS and architecture (`planwright-<version>-<os>-<arch>`);
2. downloads it and its attestation bundle from the GitHub Release `v<version>`
   with `gh release download`;
3. checks the asset's SHA-256 against `core/release.sha256`, the pin committed
   in the installed tree, never against a checksum served beside the asset;
4. checks the release's provenance attestation offline with
   `gh attestation verify --bundle`, signed by this repository's
   `release-assets.yml` workflow run for the tag `v<version>`, from that tag's
   source, on a GitHub-hosted runner;
5. runs the asset's `--version` and requires the manifest's version;
6. moves it into the plugin's data home, keyed by version and platform, with
   a record beside it holding its verified SHA-256 and its source (the
   published release, or the test-only fixture release), and removes
   versions older than this one but the newest one carrying a record,
   whatever source it names or none, kept for one more install so a session still running it is not
   cut off (a newer version belongs to another install).

Every later call requires the stored SHA-256 to be the one the pin names, so
an executable from another release never runs, and the stored source to be
the one this run fetches from, so a fixture install never runs for a run
using the published release, nor the other way round. It hashes
the executable against it again unless it is unchanged since its install (no
newer modification time than the record, the same size). Step 5 is not
repeated, since a record matching the pin already names this version's asset.
The executable gets the caller's `LC_ALL` and `CDPATH` back, and
`PLANWRIGHT_ROOT` set to the launcher's own tree whatever the caller set, so
the core reads that install's settings. Any failure of a verb call
exits 69 (the code reserved across every shim) with the reason on stderr; a
hook call denies (exit 2) instead, or skips as described under *Hooks with no
verified copy*. A
failed fetch leaves nothing installed; a later call that refuses an installed
executable leaves it in place and names the directory to remove so the next
call fetches it again. There is no fallback to an unverified copy. Concurrent
first uses take a lock, so only one fetches; the wait for it, the download,
the attestation check and the version run each stop at a wall-clock bound.

## Session start, retries and the last verified copy

Each session start runs `scripts/core-fetch.sh session-start`. When the
installed plugin version's executable is not in the data home, it starts the
fetch behind the session (`libexec/planwright --core-fetch`, its output
appended to `.session-fetch.log` in the data home) and returns at once; the
session starts without waiting, and a failure says nothing then. While
another fetch holds the fetch lock, it starts none. The process holding the
lock runs the fetch itself, so stopping it stops the fetch and frees the
lock. This fetch step,
and the repair command below, tries a failed fetch or verification again
`core_fetch_retries` times, and no attempt starts past
`core_fetch_time_bound`, each attempt's download, attestation check and
version run held to what is left of it; a verb's first-use fetch is tried once. Run
without arguments, `scripts/core-fetch.sh` is the repair command: the same
fetch in the foreground, saying what failed.

A fetched copy replaces the one in use only after it verifies: the new
version's directory is written, and the older ones pruned, only by an
install that passed every check. Until then, while this version's copy is
missing, every call runs the last verified copy of an older version (its
record, written once it verified, is the marker; a record naming another
source, or none, as one an older launcher wrote, does not count), and each
session start
warns naming both versions. A newer version's copy never runs: it belongs to
another install. An older copy writes no store a newer one migrated; the
store refuses it. A copy that fails its record never runs, older or not.

## Hooks with no verified copy

Once a hook moves into the core, its shim runs
`libexec/planwright hook <name> ...`, `<name>` being lowercase letters,
digits and hyphens (any other name is denied) and the name the hook's
`planwright-floor-gate` line and the safety-hook list use. With a verified
copy, the launcher runs it as a child, holding it to `core_hook_time_limit`
as `config/defaults.yml` ships it (never an overlay's, which only the core
applies) plus a short grace: a copy that crashes, fails or overruns denies the call
(exit 2), never skips it, and so does this version's copy, or the older copy
chosen to run, when it fails its checks. With no verified copy on the machine
at all (no executable carrying that record naming this run's source, or a
launcher that cannot place one: a broken
manifest, an unsupported platform, no data home), the shim decides by the
safety-hook list in `config/defaults.yml` (`core_safety_hooks`), never an
overlay and never a judgement at run time: a listed hook blocks with one
line naming the repair command, and every other hook skips with a warning
and lets the call proceed. The settings floor's deny and ask rules apply
either way. A hook declares a floor-kind gate with a
`# planwright-floor-gate: <name> <kind>...` line in its script, and
`scripts/check-safety-hooks.sh` fails when a declared hook is missing from
the list, or when the list names a hook that declares none.

## Mirror and offline

`core_mirror` points the download at a mirror (`OWNER/REPO` or
`HOST/OWNER/REPO`) serving the same assets; the asset is still held to the
committed pin and the origin repository's attestation. A repository's
tracked `.claude/planwright.yml` cannot set it, nor can a
`.claude/planwright.local.yml` the repository tracks, so a cloned repository
never picks the download source; the adopter and machine-local layers can,
and a file named by `PLANWRIGHT_LOCAL_CONFIG` is taken as given.
`core_offline: true`
fetches nothing anywhere. Neither falls back to the shell scripts, but for
the scripts below: shell otherwise returns only through the kill switch. The
options reference has a row for each setting.

## The registry, lock and rule scripts before their core is here

`scripts/fleet-state.sh`, `scripts/orchestrate-lock.sh` and
`scripts/mc-rules.sh` keep working after
an update whose core is not installed yet: until a verified copy that knows
them is on the machine, the launcher runs the shell code they held
(`scripts/<name>-shell.sh`), at once and with no fetch. That is the case

- while the last verified copy is of a version older than these scripts;
- with no verified copy at all, whether the fetch is still running, failed or
  is switched off; and
- in a tree newer than its version's own release, such as a checkout of
  `main` between two releases.

The first call asks the copy once whether it knows the script. A copy that does
answers every call from then on. A launcher that cannot say where its core
would be (an unsupported platform, a broken manifest, no home directory) exits
69 for these as for any other command. Two things stay refused: a retire in
a fleet home where the launcher finds that the core, with its switch on, has
begun to decide a registry call, or to take in or write a worker's line, since
only the core's store holds the worker's unread items; and any call over a copy
that fails its checks. A call of these never waits on a download, a hook's
included. Every other command follows the rules above.

## Placement and the install record

`scripts/check-core-placement.sh` fails a top-level `bin/`, a shim that does
not run its own tree's launcher by a resolved path, a hook called by a
relative path, a binary under `libexec/` or `scripts/`, and a release
workflow without its signing or notice step. The macOS smoke job runs the
fetched executable with the quarantine attribute set and fails when it does
not start within the time the job names (`--first-run-bound`).
[`install-record.md`](install-record.md) records a plain install on a real
machine, which `scripts/check-install-record.sh` holds to naming its machine
and date.

The unchanged-since-install shortcut trusts the data home: anyone able to
write there (or to point `PLANWRIGHT_CORE_HOME` or `CLAUDE_PLUGIN_DATA`
elsewhere) can place an executable with a matching record, as they could
already run code as the user. The fixture release's opt-in guards against
accident, not against such a user.

Writer mode (`scripts/install.sh`) copies the launcher to the same
`libexec/planwright` under its namespace. An install made before the launcher
moved keeps its `bin/planwright`, which a re-install refreshes with the
current launcher so a caller using that path keeps working.

The data home is `$CLAUDE_PLUGIN_DATA/core` when the harness sets it, the same
`~/.claude/plugins/data/<plugin>-<marketplace>/core` derived from the install
path when it does not (the Bash tool carries no `CLAUDE_PLUGIN_DATA`), and
otherwise (a writer-mode install, or a checkout run in place)
`<claude-dir>/planwright/<name>/core`, where `<claude-dir>` is `$CLAUDE_DIR`
or `~/.claude` and `<name>` is the manifest's. `PLANWRIGHT_CORE_HOME`
overrides all three.

## How a release gets its assets

- **On the release pull request.** After release-please updates its branch,
  the `pin` job in `release-please.yml` builds the assets reproducibly
  (`scripts/core-dist.sh --out`, the build kept for `pin-check`) and commits
  its `release.sha256` as `core/release.sha256` to the branch through the API
  (`scripts/signed-commit-file.sh`), so GitHub signs the commit; a push over
  git would be unsigned, which main refuses. It re-pins once if release-please
  moves the branch under the commit.
  The `pin-check` job then runs `check:core-pin` on the pinned head, against
  the build the `pin` job wrote the pin from rather than a second build, and
  posts the result as its `core-pin` commit status, since a commit made with
  the workflow's token starts no CI run of its own. `check:core-pin` fails while
  the pin does not match a fresh build of its tree, and the status also fails
  when any commit on the branch is one GitHub does not verify
  (`scripts/check-commits-signed.sh`), and is `error` when the signatures cannot
  be read (a range past 100 commits, or the API failing); when the `pin` job itself
  failed, the status is `error` on the branch's head. CI's `core-dist` job
  also builds the PR merged into its base and requires the pin to match that
  build, so a core change the base gained after the pin was written fails
  before the merge.
- **Outside a release change.** With the manifest version unchanged against
  the base, `check:core-pin` requires the pin to be the merge base's byte for
  byte, so no other change can rewrite it.
- **Before tagging.** `scripts/release-publish.sh` refuses a version the
  core cannot be built at (one `-prerelease` or `+build` suffix, not both),
  runs the release commit's own `check:core-pin` against the previous
  release tag (with none, against the release commit's parent), and refuses
  to tag while the pin does not match a fresh build. A stale pin should not
  get this far: CI's `lint` job on the release PR requires its `core-pin`
  status to be green, so the PR cannot pass `check` with a pin that fails
  it, and its own `check:core-pin` leaves the rebuild to that status and to
  the `core-dist` job's build of the merge.
- **On publication.** `release-assets.yml` rebuilds from the tag in a job
  holding no write or signing token, only when the tag is on the default
  branch's history, and refuses to attach anything unless the
  build reproduces the committed pin byte for byte. A second job, which runs no
  build tool, checks the built assets against the pin read from the tag
  again, requires them to be exactly the pin's assets, attests their
  build provenance, and uploads the assets, the attestation bundle and a
  NOTICE of the bundled licences.

A version whose pin says `version none`, or whose release has no assets, fails
closed at first use when no older verified copy runs in its place (a hook off
the safety list skips instead, and the registry, lock and rule scripts run
their shell code). For a marketplace install that includes the time between
the publish step moving the `release` branch, once the GitHub Release exists,
and the assets' upload, when a plugin update already carries the new version;
for a writer install from a checkout of `main` it starts at the release PR's
merge. A
tag whose build does not reproduce its pin never gets assets, and re-running
the workflow rebuilds the same tag; the way out is the next patch release.

## Inside a tool call

A hook runs inside a tool call, which must never wait on a download. With
`PLANWRIGHT_CORE_NO_FETCH` set to anything, the launcher fetches nothing: a
verified copy, this version's or the last verified older one, runs as on any
other call, and with none any call but one of the registry, lock and rule
scripts is a refusal (exit 69, or 2 on a hook call, saying it is not installed and naming
the command that installs it), taken ahead of a hook's handling under *Hooks
with no verified copy*. The shadow hook's entry sets it, so that warning
reaches stderr rather than a `systemMessage` the entry drops, and lets the tool
call proceed on that refusal (see [shadow-hook.md](shadow-hook.md)); a call
without it installs the executable.

## Shims

When a `scripts/<name>.sh` entry point's body moves into the core, the script
becomes a shim of exactly this form, which `check:core-shims` enforces:

```sh
#!/bin/sh
# planwright-core-shim: <verb>
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" <verb> "$@"
```

A hook shim cannot take this form as it stands: its `|| exit 69` would let
the call proceed when `libexec/` does not resolve, where every other hook
failure denies. The hook's move into the core settles its shim's form.

## Testing against a local release

`PLANWRIGHT_CORE_FIXTURE_RELEASE=<dir>` serves a local fixture release, honoured
only beside the test-only opt-in `PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only` and
announced with a warning on stderr (the quiet session-start fetch excepted): `<dir>`
holds the assets, their attestation bundle `planwright-<version>.sigstore.json`,
a `release.sha256` standing in for the committed pin, and an
executable `attest-verify` standing in for the attestation check (called as
`attest-verify <asset> <bundle>`). `scripts/stage-core-release.sh <dir>` builds
one from the tree for the host; the shell suite and `check:entry-points` run
every shim against such a build, and `scripts/install-smoke.sh` builds one
from `--source` for its default exercise. The CI
install jobs use it with assets built from the pull request's head
(`scripts/core-install-smoke.sh`); `tests/test-core-launcher.sh` uses it for
the refusal cases. Beside the same opt-in,
`PLANWRIGHT_CORE_FIXTURE_BOUND=<seconds>` sets the lock wait, the download,
the attestation check and the version run to `<seconds>`, for the timeout
cases; the opt-in alone drops the pause between fetch retries.
