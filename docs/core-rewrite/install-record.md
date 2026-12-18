# Core install record

The manual check the CI install jobs cannot replace: a plain install of a
published release fetching, verifying and running the core executable on a
real machine, with nothing but the shell, git and gh
([delivery](delivery.md)). `scripts/check-install-record.sh` confirms this
file names its machine and date; it cannot confirm the run.

**Machine:** a Linux x86_64 workstation, gh 2.96.0
**Date:** 2026-12-14

## The run

The installed planwright 0.92.0 plugin's launcher, pointed at an empty data
home so nothing earlier on the machine was reused, with no Go toolchain
involved:

```sh
PLANWRIGHT_CORE_HOME=<empty directory>/core \
  ~/.claude/plugins/cache/planwright/planwright/0.92.0/libexec/planwright --version
```

1. It downloaded `planwright-0.92.0-linux-amd64` and its attestation bundle
   from the `v0.92.0` GitHub Release.
2. The asset's SHA-256, `a4f69c02…dc10ac`, matched the line for it in the
   installed tree's `core/release.sha256`.
3. `gh attestation verify` accepted the release's provenance attestation,
   signed by `release-assets.yml` for the tag `v0.92.0`.
4. The executable printed `planwright 0.92.0`, and was installed with its
   record (the checksum and the size, 4591740 bytes).
5. A verb ran on it: `planwright fixtures --root <the installed tree>` exited
   0 with a verdict for each of the 1321 fixtures.

## Still open

This machine had run planwright before; only its data home was empty. A run
on a freshly set-up machine, by the operator, replaces this record when it
is made.
