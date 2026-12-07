# Auditability criteria

planwright's code runs on adopters' machines, so the "Stay auditable" rule in
[security posture](../../doctrine/security-posture.md) holds it to criteria
any language can meet, rather than to one language. Before the core rewrite
the rule said scripts are plain portable shell; the Go executable (core-rewrite
D-2) replaced that wording with the criteria below. "Plain portable shell"
named a language and its portability, which the criteria deliberately retire
for the rule as a whole (the shell that remains still holds the bash 3.2
floor, `check:bash32`); every other duty the shell wording carried is kept.

## The criteria

- **Small enough to read before trusting.** The code planwright authors stays
  readable by someone deciding whether to trust it. Third-party modules the
  executable links are judged at adoption instead, in
  [Core dependency adoption](dependencies.md).
- **Source in this repository.** Nothing runs that cannot be read here: the
  shell under `scripts/`, `githooks/` and `libexec/`, the executable's Go
  source under `core/`, and the mission-control mod's TypeScript under
  `hooks/mission-control/`.
- **A reproducible build with a pinned checksum.** A compiled artifact is
  built reproducibly from that source, and its SHA-256 is committed in the
  tree (`core/release.sha256`). The launcher verifies a fetched executable
  against the pin and refuses one whose recorded checksum is not the pin's;
  it rehashes an installed executable whenever its size differs from the
  install record or its modification time is newer than the record's, and
  otherwise trusts the check made then.
  [Delivering the core executable](delivery.md) covers the fetch and
  verification.
- **Run by a resolved literal absolute path.** A skill calls a plugin script
  by its resolved literal absolute path, never through an unexpanded variable
  ([plugin-script invocation](../../doctrine/plugin-script-invocation.md)).
  Neither delivery puts the launcher on the Bash tool's `PATH` (a plugin
  distributed through claude.ai organization settings is rejected if it
  carries a top-level `bin/`, the folder Claude Code would put there), so the
  core is reached through the shims or by the launcher's own path,
  `libexec/planwright` in the installed tree. A shim execs that launcher by
  the path it resolved, and the launcher runs the executable only by the
  absolute path it resolved in its data home, subject to the checksum checks
  above.
- **Lint and secret scan for each language under the check aggregate.**
  `mise run check` lints shell with shellcheck and Go with `gofmt` and
  `go vet`, and the secret scan runs over the whole history. This is the
  self-hosting guard set the dogfooding decision (bootstrap D-32) calls for.
  The mission-control mod's TypeScript has no linter there yet, so it does
  not meet this criterion until one is wired in.

A new language joins only by meeting all of these, its linter wired into the
check aggregate first.

## How the rule is kept

`check:auditable-tokens` (`scripts/check-auditable-tokens.sh`) fails when the
doctrine line drops a duty the shell-era line carried, softens one, names a
language again, loses a criterion above, or stops linking this page. It pins
the shell-era line and checks that each of its modal verbs has a row.

`check:bootstrap-supersession` (`scripts/check-bootstrap-supersession.sh`)
fails when the bootstrap bundle's shell decision (bootstrap D-34) loses its
superseded-by note naming core-rewrite D-2, or when its signed wording
changes. A superseded record keeps its body; only the note is added.
