# Delivering the core executable

The core is one `planwright` executable, prebuilt per platform. Nobody
installs a toolchain for it: the plugin ships a small shell launcher,
`bin/planwright`, and the launcher fetches the executable the first time it
runs.

## What happens on first use

Claude Code puts the plugin's `bin/` on the Bash tool's `PATH`, so a skill or
a shim runs `planwright <verb>`. On first use for a plugin version the
launcher:

1. reads the version from the installed manifest and picks the asset for this
   OS and architecture (`planwright-<version>-<os>-<arch>`);
2. downloads it and its attestation bundle from the GitHub Release `v<version>`
   with `gh release download`;
3. checks the asset's SHA-256 against `core/release.sha256`, the pin committed
   in the installed tree, never against a checksum served beside the asset;
4. checks the release's provenance attestation offline with
   `gh attestation verify --bundle`, signed by this repository's
   `release-assets.yml` workflow;
5. runs the asset's `--version` and requires the manifest's version;
6. moves it into the plugin's data home, keyed by version and platform, with
   its verified SHA-256 stored beside it, and removes versions older than
   this one (a newer one belongs to another install).

Every later call hashes the executable against that stored SHA-256 and
repeats step 5 before running it, and the executable gets the caller's
`LC_ALL` and `CDPATH` back. Any failure
exits 69 (the code reserved across every shim) with the reason on stderr, and
leaves nothing installed. There is no fallback to an unverified copy. Concurrent
first uses take a lock, so only one fetches.

The data home is `$CLAUDE_PLUGIN_DATA/core` when the harness sets it, the same
`~/.claude/plugins/data/<plugin>-<marketplace>/core` derived from the install
path when it does not (the Bash tool carries no `CLAUDE_PLUGIN_DATA`), and
`~/.claude/planwright/planwright/core` for a writer-mode install.
`PLANWRIGHT_CORE_HOME` overrides all three.

## How a release gets its assets

- **On the release pull request.** After release-please updates its branch,
  the `pin` job in `release-please.yml` builds the assets reproducibly
  (`scripts/core-dist.sh --pin`) and commits `core/release.sha256` to the
  branch. `check:core-pin` fails the pull request while the pin does not match
  a fresh build of its tree.
- **On publication.** `release-assets.yml` rebuilds from the tag, refuses to
  attach anything unless the build reproduces the committed pin byte for byte,
  attests the assets' build provenance, and uploads the assets, the
  attestation bundle and a NOTICE of the bundled licences.

A version whose pin says `version none`, or whose release has no assets, fails
closed at first use.

## Shims

When a `scripts/<name>.sh` entry point's body moves into the core, the script
becomes a shim of exactly this form, which `check:core-shims` enforces:

```sh
#!/bin/sh
# planwright-core-shim: <verb>
bin=$(cd "$(dirname "$0")/../bin" && pwd -P) || exit 69
PATH=$bin:$PATH
export PATH
exec planwright <verb> "$@"
```

## Testing against a local release

`PLANWRIGHT_CORE_FIXTURE_RELEASE=<dir>` serves a local fixture release, honoured
only beside the test-only opt-in `PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only` and
announced with a warning on stderr: `<dir>`
holds the assets, a `release.sha256` standing in for the committed pin, and an
executable `attest-verify` standing in for the attestation check. The CI
install jobs use it with assets built from the pull request's head
(`scripts/core-install-smoke.sh`); `tests/test-core-launcher.sh` uses it for
the refusal cases.
