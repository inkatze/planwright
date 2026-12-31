# Core dependency adoption

What the core executable is built from, why each part is there, and what was
checked before adopting it. `core/go.mod` and `core/go.sum` own the versions
and checksums, and `mise.toml` owns the Go version.

Go and the embedded SQLite were the operator's choice at drafting; this record
is the adoption check on that choice, not a second decision.

## What an adopter installs

Nothing here. The core ships prebuilt, so Go and the modules below are build
inputs. The built executable needs no compiler, interpreter, database, queue
or service. It still runs planwright's own shell resolver to read its
settings.

## Direct dependencies

| Part | What it is for | Licence | Why not something already here |
| --- | --- | --- | --- |
| Go toolchain | Builds and tests `core/` | BSD-3-Clause | The choice rests on the substrate bake-off and the operator's decision |
| `modernc.org/sqlite` | The embedded store | BSD-3-Clause | SQLite translated to Go, so a build needs no C compiler and cross-compiles to every platform; the cgo drivers need one per platform, and the standard library has no database |
| `mvdan.cc/sh/v3` | Parses shell text so the floor reads commands rather than matching strings | BSD-3-Clause | The standard library has no shell parser, and the hand-written tokenizers it replaces are where the recorded bypasses came from |

## Transitive modules

Each is pulled in by `modernc.org/sqlite`.

| Module | Licence |
| --- | --- |
| `modernc.org/libc` | BSD-3-Clause, with third-party notices in its `LICENSE-3RD-PARTY.md` |
| `modernc.org/mathutil`, `modernc.org/memory` | BSD-3-Clause |
| `golang.org/x/sys` | BSD-3-Clause |
| `github.com/google/uuid`, `github.com/remyoudompheng/bigfft` | BSD-3-Clause |
| `github.com/dustin/go-humanize`, `github.com/mattn/go-isatty`, `github.com/ncruces/go-strftime` | MIT |

Licences were read from the text each module ships, not from an index.

## What was checked

- **FTS5:** compiled in. A store test asks SQLite for the compile option, so a
  build without it fails.
- **No cgo:** the store builds with `CGO_ENABLED=0` for Linux and macOS on
  amd64 and arm64.
- **Supply chain:** exact versions, and `go mod verify` passes against the
  committed checksums.
- **No service client:** a test lists everything the executable links and
  fails on a module outside the reviewed set, or on an HTTP, RPC or mail
  package from the standard library.

## Risks accepted

- **Untrusted input.** The shell parser reads command text a model wrote. Text
  it cannot parse, or that passes a parsing limit, is treated as unresolved and
  asks; a parser defect that misreads text is what the must-never-allow set
  exists to catch.
- **A large translated dependency.** `modernc.org/sqlite` is too big to review
  by hand. It runs only against the core's own store file, with values bound
  as parameters.
- **Update duty.** A new version of either module is adopted by rerunning the
  checks above.
