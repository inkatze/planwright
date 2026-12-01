# Core rewrite measurement baseline

The measures each slice of the core rewrite reports against, how each is taken
and the command that takes it. This extends the
[control-plane baseline](../control-plane-baseline.md), whose method (when to
record, whole UTC days, a window that has ended, and figures kept out of the
repository) holds here unchanged. This document holds no figures either.

A slice is a task that changes a live decision or a session's outcome. It
reports each measure over a window as long as the baseline's, and one whose
measure did not move is raised to the operator before the next slice starts.

Each collection command below runs from the program's primary checkout, and
`<since>` and `<until>` are the window's first and last day.

| Measure | Method | Collection command |
| --- | --- | --- |
| Prompts per unit | Permission requests in each worker's journal; one worker session is one unit. Report the median and the largest | The journal count below |
| Prompt wait | Received to answered, a pending request counted to now, over the configured throughput window | `scripts/mc-throughput.sh measure --program <program>`, the `approvals` row |
| Mission-control turns | Model turns per day for the mission-control role | `scripts/control-plane-baseline.sh record --since <since> --until <until> --repo <owner>/<name>` |
| Review time | Start to end of each review step record | `scripts/mc-throughput.sh measure --program <program>`, the `steps` rows |
| CI rounds per pull request | Pull-request runs of the CI workflow on each merged head branch | `gh run list --workflow ci.yml --event pull_request --branch <branch> --limit 100 --json databaseId --jq length`, per merged branch |
| Handovers per day | The generation of the program's name, which each handover raises by one: the difference between two readings over the days between them | `scripts/mc-handover.sh holder --program <program>`, its generation column |

The journal count:

```sh
find "$(scripts/fleet-state.sh root)/streamjson" -maxdepth 2 -name journal \
  -path '*/mc-<program>-worker-*' -newermt <since> \
  -exec awk -F'\t' '$2 == "permission" { n++ } END { print n + 0 }' {} ';' | sort -n
```

## Limits

- A worker relaunched onto the same unit counts as another unit, at every
  reading alike.
- A prompt shown in an interactive terminal leaves no journal row, so prompts
  per unit covers stream-json workers only.
- A source `mc-throughput.sh` prints as `unknown` was not read. Record it as
  not taken, never as zero.
- Handovers have no history to read back: the generation is taken at the
  window's start and again at its end.
- The per-unit count filters on when a journal was last written, so a worker
  spanning the window's edge counts whole.

## Replay

`planwright replay --envelopes <dir>` reports what the engine would have
settled over recorded prompts, offline. It is evidence for a slice, beside
these measures and not one of them.
