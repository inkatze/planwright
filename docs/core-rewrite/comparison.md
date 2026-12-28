# Comparing a moved script or hook with its shell original

When a slice moves a script's or a hook's work into the core, it proves two
things before the shim replaces the shell body: the core gives the same
answers as the shell original, and a hook call is no slower. Both run through
one harness, `scripts/core-compare.sh`, over cases the slice records.

## A slice's recorded cases

Each slice keeps one directory, `core/compare/<slice>/` (or, for a slice
whose core side needs the executable, one with its own test's fixtures; see
below):

```text
core/compare/<slice>/
  slice.conf        key=value lines: kind, shell, core, and optionally pass
  kinds             optional, <kind><TAB><ERE> lines naming error kinds
  cases/<case>/     one directory per case
    args            required, the arguments, one per line (empty passes none)
    stdin           optional, the bytes fed on stdin
    files/          optional, copied into the working directory
  comparison.tsv    the committed comparison, written by `record`
```

`slice.conf` keys:

- `kind`: `script`, compared only, or `hook`, compared and timed.
- `shell`: the shell original, a path relative to the root (below) with no
  `.` or `..` parts (so `scripts/x.sh`, not `./scripts/x.sh`), then any
  fixed arguments: the remaining blank-separated words, taken literally (no
  quoting or expansion), so an argument holding a space goes in a case's
  `args` instead. Once the shim takes over `scripts/<name>.sh`, the original
  body is kept at a path of its own for as long as the comparison runs; a
  slice whose `shell` and `core` name the same command with the same fixed
  arguments is refused.
- `core`: the core version the same way, usually the shim
  (`scripts/<name>.sh`) or `libexec/planwright <verb>`.
- `pass`: names of environment variables passed to both sides, separated by
  spaces (for example the variables the launcher reads to find the
  executable). Only `PLANWRIGHT_` and `CLAUDE_` names of uppercase letters,
  digits and `_` are accepted, and not `PLANWRIGHT_ROOT`, which the harness
  sets; anything else, a loader or shell setting say, could change what runs.

The root is the repository the harness lives in, or the tree `--root` names
(never `/`). A command's path stays inside it, symlinks resolved, and names an
executable file that is not itself a symlink. The file is parsed, never
sourced, and each side runs only through the argv it names. A slice or case
name is lowercase letters, digits, `.`, `_` or `-`, starting with a letter or
digit.

Every slice input is refused as a symbolic link, whatever it points at: a
slice's `slice.conf`, `kinds`, `cases/` and `comparison.tsv`, each entry under
`cases/`, and a case's `args`, `stdin` and `files/`. Followed, a link could
print a host file into the comparison or copy a tree from outside the root. So
is the slice directory named to `record`, `compare` or `speed` (a trailing `/`
or `/.` included), and so are `core` and `core/compare` for `check`: followed,
a tree from anywhere would run as a slice. A link inside `files/` is staged as
a link, never followed. An optional input
present in another unusable form (the wrong file type) fails the slice rather
than being read as absent, and so does an entry under `cases/` that is not a
directory.

Every run starts from a fresh working directory holding only the case's
`files/`, and a fresh home, with an environment of `PATH`, `LC_ALL=C`, `HOME`,
`TMPDIR` (the home), `PLANWRIGHT_ROOT` (the root) and the `pass` names, nothing else.
Both sides share the root, so a case must not write outside its working
directory and home: the shell side runs first and the core would see what it
left. Before comparing, the run's working directory, home and root are
replaced in its output by `@CWD@`, `@HOME@` and `@ROOT@`, so output naming
them compares equal on both sides and on every machine. Each run is bounded
(`PLANWRIGHT_CORE_COMPARE_TIMEOUT`, a positive whole number of seconds, at
most five digits and without a leading zero; 60 when unset, while a set but
empty value is refused), and the first run
past the bound ends the case as a difference. A side that cannot be started
(its interpreter missing, say) fails the slice closed rather than comparing
equal to another that cannot.

### A case of several calls

A registry or a lock shows what it does only over several calls. Such a slice
names `scripts/core-compare-calls.sh` on both sides, with the side under test
as its fixed argument (`shell=scripts/core-compare-calls.sh
scripts/fleet-state-shell.sh`), and lists a case's calls in its `stdin`, one a
line. The driver runs each against a fleet state inside the working directory
and prints the call, its output and its exit code, then the registry and the
orchestration locks left behind, with times and lock tokens replaced, so the
whole transcript is what the two sides must agree on. The driver itself exits
0 once every call was made. Its header lists the placeholder words a call may
use; `--repo` makes the working directory a git repository first.

### A case in a repository

A command that reads settings reads them from the repository it runs in. Such
a slice names `scripts/core-compare-repo.sh` on both sides, with the side under
test as its fixed argument. It makes the working directory a git repository
whose tracked and machine-local settings are the case's `planwright.yml` and
`planwright.local.yml`, and whose fleet home is the case's `fleet/`, handed to
the side as `--fleet` when the slice asks for it.

## What is compared

For each case, both sides' exit code, error kind and stdout bytes. The error
kind is `none` when stderr is empty (the launcher's warning that a test-only
fixture release is in use is dropped first, since the run puts it there, not
either side), otherwise the first `kinds` line whose
pattern matches a line of stderr (with the placeholders above already in
place, so a pattern names `@CWD@`, never a real path), otherwise `other`. A kind name is a
lowercase letter, then lowercase letters, digits or `-`; `none` and `other`
are reserved. The wording of an error may change; its kind may not.

`comparison.tsv` holds a header row naming the columns, then one row per
case, sorted by name: the case name, each side's exit code, error kind and
stdout checksum (`cksum:<crc>:<bytes>`), then `same` or
`differs:` and the fields that differ (`exit`, `error-kind`, `stdout`,
`timeout`). An exit cell holds the exit code, 128 plus N for a run ended by
signal N (`143` for TERM), `timeout` for a run the harness stopped at the bound, or `not-run`
for a core skipped because the shell side timed out. The file contains no
timing or path, so it regenerates identically on any machine.

## The speed check

For a hook slice, each case runs on both sides in turns, one discarded
warm-up and then a fixed count of timed runs each (the count is `runs` in the
harness). A measurement is judged slower when the core's median call exceeds
the shell median by more than the shell samples' interquartile range (nearest
rank), its own run-to-run spread, or by more than a floor share of the shell
median (`floor_pct` in the harness) when that is larger: the core's hook
path starts more processes than the shell guard, so CPU contention on a shared runner slows it more than the
shell's own spread shows. A case judged slower is measured again, and fails
only when each of three measurements is slower, since a burst of load on a
shared runner lands on one measurement and a slower core on every one
(`PLANWRIGHT_CORE_COMPARE_MEASUREMENTS`, a whole number from 1 to 9, sets
the count). The
floor and the repeat depart from REQ-H1.8's bound, recorded as an
observation for the spec to ratify. A run that times out, or whose exit code
differs from the shell's first run, fails the case, since its time would
measure something else. A hook case runs each side once for the comparison
and the run count plus one more times for each speed measurement, so a hook slice's
calls stay short (tens of milliseconds) to keep the suite inside its time
budget.

## Commands

```sh
scripts/core-compare.sh record [--root <dir>] core/compare/<slice>   # write comparison.tsv
scripts/core-compare.sh compare [--root <dir>] core/compare/<slice>  # regenerate and diff
scripts/core-compare.sh speed [--root <dir>] core/compare/<slice>    # time a slice
scripts/core-compare.sh check [--root <dir>]                         # every slice
scripts/core-compare.sh judge <shell-ms-file> <core-ms-file>         # the verdict alone
```

The slice directory is a path from the working directory, not from the root.
`record` writes `comparison.tsv` even when a case differs, and then exits 1.
`check` compares every slice under `core/compare/` and times each hook slice
whose comparison passed; a directory there with no `slice.conf` fails it, as
does anything else there that is not a directory, or is a symlink (dangling
or to a directory), and with no `core/compare/` at all it passes with zero
slices and says so. When slices fail differently, `check` exits with the
highest of their codes, so a malformed slice (5) is never reported as a
mere difference (1).
`judge` reads one non-negative decimal per line from each file.

The shell suite runs `check` (`tests/test-core-compare-slices.sh`), on the same runner
for both sides in the same run, wherever the suite runs: on each platform
`.github/workflows/ci.yml` runs it on, under the conditions that file sets
(macOS, for one, only on a push to `main`, never on a pull request). A
slice's core side must therefore run in the shell suite on each platform, and
each platform's suite needs perl with `Time::HiRes` (its monotonic clock),
`POSIX` and `File::Path` (all core modules).

A core side reached through `libexec/planwright` cannot fetch a released core
in the hermetic suite (see [delivery.md](delivery.md)), so
`tests/test-core-compare-slices.sh` builds the core from the tree for the host
and stages it as the launcher's test-only fixture release
(`tests/lib/core-fixture-release.sh`), then runs `check` over this
repository's slices. A slice reaching the core that way names
`PLANWRIGHT_CORE_FIXTURE_OPT_IN`, `PLANWRIGHT_CORE_FIXTURE_RELEASE` and
`PLANWRIGHT_CORE_HOME` in its `pass`. The build needs the pinned Go, which
`mise` installs wherever the suite runs.

Every other suite file reaches the core the step shims exec the same way:
`scripts/run-tests.sh` builds it once per run
(`scripts/stage-core-release.sh`) and `tests/lib/hermetic-env.sh` arms it as
the fixture release in every file. To run such a file by hand, stage one the
same way and export those three variables.

The shadow hook's slice is not under `core/compare/`: its own test,
`tests/test-core-shadow-hook.sh`, builds the core, installs it in a staged
tree the way the launcher does, and runs `check --root` on that tree and its
own fixtures, with the data home in the slice's `pass` (see
[shadow-hook.md](shadow-hook.md)).

Exit codes: 0 pass; 1 a difference, a timeout, a stale or missing comparison
file, or a slower core; 2 usage; 5 an unreadable or malformed input (an
invalid `PLANWRIGHT_CORE_COMPARE_TIMEOUT` or
`PLANWRIGHT_CORE_COMPARE_MEASUREMENTS` among them), a side that cannot be
started, any other failure of the harness itself (its scratch work, its runner
or tools, or writing `comparison.tsv` into the slice directory), or no perl,
or one missing `Time::HiRes` with a monotonic clock, `POSIX` or `File::Path`;
128+N when signal N (HUP, INT, QUIT or TERM) stops the harness.

## What a slice does

1. Record its cases under `core/compare/<slice>/` (a slice whose core side
   needs the executable: with its own test's fixtures), covering every
   documented exit code and the entry point's usual calls.
2. Run `record`, review `comparison.tsv` (every row `same`) and commit it.
3. Let the suite's `check` (or, for a slice kept with its test, that test)
   pass on every platform before the shim replaces the body. Removing the
   shell original stays a human-directed step.
