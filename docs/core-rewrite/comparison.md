# Comparing a moved script or hook with its shell original

When a slice moves a script's or a hook's work into the core, it proves two
things before the shim replaces the shell body: the core gives the same
answers as the shell original, and a hook call is no slower. Both run through
one harness, `scripts/core-compare.sh`, over cases the slice records.

## A slice's recorded cases

Each slice keeps one directory, `core/compare/<slice>/`:

```text
core/compare/<slice>/
  slice.conf        key=value lines: kind, shell, core, and optionally pass
  kinds             optional, <kind><TAB><ERE> lines naming error kinds
  cases/<case>/     one directory per case
    args            the arguments, one per line (an empty file passes none)
    stdin           optional, the bytes fed on stdin
    files/          optional, copied into the working directory
  comparison.tsv    the committed comparison, written by `record`
```

`slice.conf` keys:

- `kind`: `script`, compared only, or `hook`, compared and timed.
- `shell`: the shell original, a path relative to the repository root, then
  any fixed arguments.
- `core`: the core version the same way, usually the shim
  (`scripts/<name>.sh`) or `bin/planwright <verb>`.
- `pass`: names of environment variables passed to both sides (for example
  the variables the launcher reads to find the executable).

The file is parsed, never sourced, and each side runs only through the argv it
names. A case name is lowercase letters, digits, `.`, `_` or `-`.

Every run starts from a fresh, empty working directory and a fresh home, with
an environment of `PATH`, `LC_ALL=C`, `HOME`, `TMPDIR`, `PLANWRIGHT_ROOT` (the
root) and the `pass` names, nothing else. Before comparing, the run's working
directory, home and root are replaced in its output by `@CWD@`, `@HOME@` and
`@ROOT@`, so output naming them compares equal on both sides and on every
machine.

## What is compared

For each case, both sides' exit code, error kind and stdout bytes. The error
kind is `none` when stderr is empty, otherwise the first `kinds` line whose
pattern matches a line of stderr, otherwise `other`. The wording of an error
may change; its kind may not.

`comparison.tsv` holds one row per case, sorted by name: each side's exit
code, error kind and stdout checksum (`cksum:<crc>:<bytes>`), then `same` or
`differs:` and the fields that differ. It contains no timing or path, so it
regenerates identically on any machine.

## The speed check

For a hook slice, each case runs on both sides in turns, one discarded
warm-up and then a fixed count of timed runs each (the count is `runs` in the
harness). The check fails a case when the core's median call exceeds the
shell median by more than the shell samples' interquartile range (nearest
rank), its own run-to-run spread. A run that times out, or whose exit code
differs from the shell's first run, fails the case, since its time would
measure something else.

## Commands

```sh
scripts/core-compare.sh record core/compare/<slice>   # write comparison.tsv
scripts/core-compare.sh compare core/compare/<slice>  # regenerate and diff
scripts/core-compare.sh speed core/compare/<slice>    # time a slice
scripts/core-compare.sh check                         # every slice
```

`check` compares every slice under `core/compare/` and times each hook slice.
The shell suite runs it (`tests/test-core-compare.sh`), so it runs on every
platform of the CI matrix, on the same runner for both sides in the same run.
A slice's core side must therefore run in the shell suite on each platform.
Exit codes: 0 pass; 1 a difference, a stale or missing comparison file, or a
slower core; 2 usage; 5 an unreadable or malformed input, or no perl with
`Time::HiRes`.

## What a slice does

1. Record its cases under `core/compare/<slice>/`, covering every documented
   exit code and the entry point's usual calls.
2. Run `record`, review `comparison.tsv` (every row `same`) and commit it.
3. Let the suite's `check` pass on every platform before the shim replaces the
   body. Removing the shell original stays a human-directed step.
