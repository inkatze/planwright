#!/bin/sh
# tasks-pr-sync.sh — the level-triggered, idempotent reconcile that is the
# SOLE writer of tasks.md section placement (orchestration-concurrency Task 4;
# D-1, D-3; REQ-B1.1, REQ-B1.2, REQ-B1.3, REQ-C1.3) AND of the derived bundle
# `**Status:**` header (kickoff-lifecycle Task 6; D-2, D-3; REQ-A1.5, REQ-C1.2).
# It supersedes the prior edge-triggered single-block move: instead of relocating
# one task per PR event, it recomputes the FULL placement of every task block from
# the Task 1 derivation engine (scripts/orchestrate-state.sh) and rewrites tasks.md
# to match, then reconciles the bundle Status header (Ready/Active/Done) from the
# same derivation across the four spec files (see do_status / STATUS_AWK below).
# Emits: markdown
#
# Usage:
#   tasks-pr-sync.sh                     the PostToolUse hook (the tool call on stdin)
#   tasks-pr-sync.sh reconcile <spec-dir>
#   tasks-pr-sync.sh reconcile-status <spec-dir>
#
# Two entry points share one reconcile:
#   * PostToolUse(Bash) hook — invoked with NO arguments, reads the tool call
#     from stdin. A `gh pr create` / `gh pr merge` on a convention-named branch
#     (planwright/<spec>/task-<ids>, D-36) triggers a reconcile of THAT spec.
#     Any other Bash command, and any non-Bash tool, is a fast silent no-op
#     (the hook fires after every Bash call, so the no-op path stays cheap).
#   * Direct CLI — `tasks-pr-sync.sh reconcile <spec-dir>` reconciles one spec
#     on demand (the path /orchestrate --bookkeeping and tests drive).
#
# Placement model (D-1): progress state is a DERIVED PROJECTION. The committed
# tasks.md sections are a read-model snapshot, never authoritative. Each
# `### Task <id>` block is relocated by its derived state:
#   completed   -> ## Completed
#   in-progress -> ## In progress
#   ready / blocked (or anything else) -> ## Forward plan
# The human-owned sections — `## Awaiting input`, `## Deferred`, `## Out of
# scope` — are STICKY: their bodies are preserved without data loss (REQ-B1.3)
# and their task blocks are never relocated by the derivation (a human parked
# them; the reconcile does not second-guess that). "Without data loss" is not
# byte-for-byte: blank-line whitespace is normalized to the canonical form
# (leading/trailing blank lines trimmed, blank runs collapsed to one) so the
# snapshot stays idempotent (REQ-B1.2); the content lines themselves are kept
# intact. The header block and intro prose (everything before the first `## `
# state section — including a leading non-canonical section such as a top-of-file
# `## Dependency graph`) are preserved the same way, in place. A non-canonical
# `## ` section that appears after the canonical set is preserved too, parked
# after it (see the END loop).
#
# Properties the rework guarantees:
#   * Level-triggered & idempotent (REQ-B1.2): placement is recomputed from
#     current truth, never from the prior section assignment; a second run
#     against unchanged truth is a byte-identical no-op (the write is skipped
#     when the recomputed file equals the current one).
#   * Self-healing rebuild (REQ-B1.2, REQ-B1.3): a scrambled or flattened
#     snapshot reconciles to the same canonical placement; the snapshot is a
#     discardable derivation.
#   * Conflict regeneration (REQ-C1.3): a tasks.md carrying git conflict markers
#     (<<<<<<<, =======, >>>>>>>, |||||||) has them stripped and placement is
#     regenerated from the derivation — never resolved by ours/theirs/union.
#     Dedupe-by-id covers the task blocks the derivation PLACES (the triad
#     sections), so a conflict that duplicated a triad block leaves one copy.
#     Content in the sticky human-owned / unknown sections is preserved as-is and
#     not parsed for task blocks, so a conflict that duplicated a task PARKED in
#     such a section leaves both copies for the human to resolve — the reconcile
#     does not edit human-owned bodies (sticky preservation wins there).
#   * Atomic write (REQ-B1.1): the rewrite goes to a same-directory temp file
#     and is renamed into place, so a concurrent reader never observes a
#     half-written tasks.md.
#   * Definition invariance (REQ-B1.1): the five task-definition fields move
#     byte-for-byte. The task-level Last activity / Dispatch annotations, and a
#     Status annotation on any block NOT moving to ## Completed, ride along
#     untouched. The one annotation this reconcile itself AUTHORS is the
#     completion Status: when it places a completion-evidenced block in
#     ## Completed it stamps the canonical `- **Status:** Completed · PR #<n>
#     merged <YYYY-MM-DD>` from the derivation's merged-PR evidence batch
#     (orchestrate-state.sh; output-hygiene Task 7, D-5, REQ-E1.2), degrading to
#     the date-only `Completed · merged <YYYY-MM-DD>` (branch evidence) or
#     leaving the annotation untouched with no remote — never an invented PR
#     number, never a downgrade of an existing full stamp. (The earlier phase
#     annotations were the dispatching skill's to write; the completion stamp is
#     this reconcile's, the level-triggered owner that sees the merge.) All
#     task-level annotations are excluded from the content anchor
#     (scripts/spec-anchor.sh), so neither a placement move nor the completion
#     stamp ever changes the anchor.
#   * Bundle Status reconcile (kickoff-lifecycle Task 6): the bundle `**Status:**`
#     header (distinct from the task-level `- **Status:**` annotations above) is
#     derived and rewritten across the four files by do_status. That header IS
#     anchor-excluded: spec-anchor.sh hashes requirements.md / design.md /
#     test-spec.md minus their header-block `**Status:**` line (anchor-integrity
#     D-2, REQ-A1.1), and tasks.md's header is outside the canonical extraction
#     already, so a derived Ready<->Active flip and its three header mirrors
#     leave the anchor where it was. The earlier caveat here — that the flip
#     moved the anchor and needed a re-anchor migration before the Draft->Ready
#     producer shipped — is discharged by that change and its paired sweep.
#
# Version keying (invariant-tasks D-7; REQ-C1.1, REQ-C1.8): everything above
# describes format-version 1 bundles. Before any write, the write path
# resolves the bundle's declared `**Format-version:**` (tasks.md's
# declaration, cross-checked against requirements.md, the authoritative
# version home — see bundle_write_version): a format-version 2 or 3 bundle is
# a clean no-op (derived state is never committed there — no placement,
# annotation, or derived-header writes), and a missing, unparseable, or
# cross-file-conflicting declaration (or a requirements.md that exists but
# cannot be read) fails closed with no write — exit 2 from the CLI arms, a
# logged skip from the fail-soft hook. No input ever falls open to the v1
# write path.
#
# Worker sessions: the hook fires inside worktrees, so it resolves and writes
# the canonical tasks.md in the spec root's PRIMARY view (kickoff brief risk
# row 3), under the per-spec advisory lock at <root>/<spec>/.orchestrate.lock,
# the root from scripts/resolve-root.sh. That lock
# is acquired and released through the ONE shared primitive,
# scripts/orchestrate-lock.sh (D-4, REQ-D1.1) — no acquire or stale-break logic
# lives here. A busy or unavailable lock is a clean no-op (the hook is
# fail-soft; `/orchestrate --bookkeeping` reconciles the dropped event); the
# direct CLI fails closed on a broken install or a refused (hostile) spec dir.
#
# Input validation before any path use (REQ-F1.1, REQ-K1.2): the parsed
# `<spec>` segment must match the spec-id charset (`^[a-z0-9][a-z0-9-]*$`, max
# 64) and the `<id>` segment the D-36 task-id grammar; the resolved tasks.md
# path is containment-checked under the spec root after symlink resolution,
# and the shared lock primitive re-validates and containment-checks the lock
# path (defense in depth). The reserved `planwright/<spec>/spec` namespace
# no-ops (D-44), as does a flight branch `planwright/flight/<flight-id>`. Any validation failure is a clean no-op (hook) or exit 2 (CLI).
#
# Diagnostics go to stderr; hook no-op cases are silent so PostToolUse noise
# never reaches the transcript on unrelated Bash calls.
#
# Portable POSIX sh + awk + git (bash 3.2 / BSD compatible, no eval; untrusted
# input is treated as data only, REQ-F1.1).
set -u

# Pin the C locale: bracket expressions below must mean exactly their ASCII
# range on every host.
LC_ALL=C
export LC_ALL

# A user CDPATH would make cd echo into command substitutions and corrupt the
# derived paths.
unset CDPATH

log() { printf 'tasks-pr-sync: %s\n' "$*" >&2; }

# tasks_format_version <tasks.md>: print the bundle's declared format version
# (a version this writer defines: "1", "2", or "3") from the first
# `**Format-version:**` header line, trailing whitespace/CR trimmed (a
# Markdown hard-break or CRLF checkout must not make a valid value
# unrecognizable — mirrors scripts/spec-status.sh). Returns 1, and prints
# nothing, on a missing, unparseable, or undefined declaration: version
# keying is fail-closed (invariant-tasks REQ-C1.8, D-7) — the caller must
# refuse to write rather than fall open to the v1 write path. A rejected raw
# value is untrusted file content and is deliberately NOT echoed in
# diagnostics (echo discipline without needing a sanitizer here); only a
# defined version is ever printed.
tasks_format_version() {
  tfv=$(spec_parse_header_value "$1" Format-version 2>/dev/null) || tfv=""
  spec_parse_format_arm "$tfv" >/dev/null || return 1
  printf '%s\n' "$tfv"
}

# bundle_write_version <spec-dir> [--declared]: resolve the format version
# governing the write path, cross-checked against the bundle's authoritative
# version home. Prints the rule arm on success ("1", or "2" for versions 2 and
# 3, which share the v2 no-op), followed by the declared value with
# --declared, so a caller never re-reads a file that may have moved. Returns 1
# with nothing printed (reason logged) when tasks.md's declaration is missing,
# unparseable, or undefined (REQ-C1.8), when requirements.md exists but cannot
# be read, or when requirements.md declares a version different from
# tasks.md's — a torn or half-migrated bundle. The cross-check matters because
# do_status mirrors derived Status headers into requirements.md itself: keying
# on tasks.md alone would let the v1 write path stamp derived state into a
# bundle whose authoritative file declares v2 (the exact fall-open REQ-C1.8
# forbids; the validator errors on the mirror mismatch, and the writer refuses
# it too). A requirements.md that is absent or carries no declaration leaves
# tasks.md's value governing — legacy v1 bundles predate the header, and
# do_status already no-ops without the file. A requirements.md that EXISTS but
# cannot be read is a different input: the authoritative version home is
# hidden, so the cross-check is impossible and letting tasks.md govern would
# be the same fall-open — it fails closed, mirroring tasks_format_version's
# handling of an unreadable tasks.md. The raw disagreeing value is untrusted
# file content and is deliberately not echoed.
bundle_write_version() {
  bwv_dir=$1
  if ! bwv_tv=$(tasks_format_version "$bwv_dir/tasks.md"); then
    log "missing, unparseable, or undefined Format-version in $bwv_dir/tasks.md; failing closed, no write (REQ-C1.8)"
    return 1
  fi
  if [ -e "$bwv_dir/requirements.md" ] || [ -L "$bwv_dir/requirements.md" ]; then
    if ! bwv_rv=$(spec_parse_header_value "$bwv_dir/requirements.md" Format-version 2>/dev/null); then
      log "requirements.md in $bwv_dir exists but is unreadable, so the Format-version cross-check is impossible; failing closed, no write (REQ-C1.8)"
      return 1
    fi
  else
    bwv_rv=""
  fi
  if [ -n "$bwv_rv" ] && [ "$bwv_rv" != "$bwv_tv" ]; then
    log "Format-version mismatch in $bwv_dir (tasks.md declares $bwv_tv; requirements.md disagrees); failing closed, no write (REQ-C1.8)"
    return 1
  fi
  bwv_arm=$(spec_parse_format_arm "$bwv_tv") || return 1
  if [ "${2:-}" = --declared ]; then
    printf '%s %s\n' "$bwv_arm" "$bwv_tv"
  else
    printf '%s\n' "$bwv_arm"
  fi
}

# The shared advisory-lock primitive and the derivation engine both ship beside
# this script (REQ-D1.1; orchestration-concurrency Task 1/6). A missing or
# non-executable sibling is a broken install: the hook stays fail-soft (it is a
# PostToolUse hook), the CLI fails closed.
script_dir=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || script_dir=""
lock_sh="$script_dir/orchestrate-lock.sh"
state_sh="$script_dir/orchestrate-state.sh"

# The shared spec-parse grammar lib (format-grammar D-3, D-4; REQ-B1.3): the
# `Format-version:` and bundle `Status:` header declarations below are read
# through it, so this writer's version keying cannot re-diverge from its sibling
# consumers'. Sourced, never executed.
#
# A missing or unreadable lib is a broken install, handled exactly like the
# missing lock primitive and derivation engine below: the availability is
# recorded here and CHECKED at each entry point (require_spec_parse), so the
# hook stays fail-soft (no write, a diagnostic, exit 0) while the CLI fails
# closed (exit 2). Either way no version- or status-keyed write happens without
# a parsed declaration, which is what REQ-B1.6a's fail-closed rule protects.
spec_parse_sh="$script_dir/spec-parse.sh"
spec_parse_ok=0
if [ -n "$script_dir" ] && [ -f "$spec_parse_sh" ] && [ -r "$spec_parse_sh" ]; then
  # A syntax-erroring lib aborts the sourcing shell outright — also fail-closed,
  # and not catchable here.
  # shellcheck source=scripts/spec-parse.sh
  if . "$spec_parse_sh"; then
    spec_parse_ok=1
  fi
fi

# require_spec_parse — 0 when the shared grammar lib is available, else 1 with a
# broken-install diagnostic. The caller decides the exit posture: fail-soft skip
# for the hook, fail-closed exit for the CLI.
require_spec_parse() {
  if [ "$spec_parse_ok" -eq 1 ]; then
    return 0
  fi
  log "grammar lib '$spec_parse_sh' missing or not readable; skipping (bookkeeping reconciles)"
  return 1
}

# The placement program. Reads the derivation state map (id<TAB>state) as the
# first file, then tasks.md. Emits the canonical layout on stdout. Fully static
# (no interpolated input) so parsed spec text never reaches the program text.
# shellcheck disable=SC2016 # $0/$1..$3 are awk fields, not shell expansions
AWK_PROG='
function sec_for(id,   s) {
  s = state[id]
  if (s == "completed") return "Completed"
  if (s == "in-progress") return "In progress"
  return "Forward plan"
}
# Completion stamp (output-hygiene Task 7, D-5, REQ-E1.2). Given a block that is
# being placed in ## Completed, set its `- **Status:**` annotation to the
# canonical completion string derived from the merged-PR evidence:
#   full     `Completed · PR #<n> merged <YYYY-MM-DD>`  (PR number + date)
#   degraded `Completed · merged <YYYY-MM-DD>`          (date only, no remote)
#   none     leave the block untouched                   (no date -> no stamp)
# Never invents a PR number, and never downgrades an existing full stamp to the
# date-only form (a transient no-remote reconcile must not drop a known PR
# number). Replaces the first Status line in place, or appends one after the
# last line of the block when none exists. The stamp is a task-level annotation,
# so it is excluded from the content anchor (scripts/spec-anchor.sh).
function stamp(text, id,   want, has_pr, pr, dt, n, a, i, line, e, out, done) {
  # Defense in depth: only trust a digits-only PR number and an ISO date at this
  # write boundary, even though the derivation already validated them — the value
  # lands in a committed artifact, so an alternate or future producer feeding a
  # malformed map column must never reach tasks.md. (Interval-free regexes for
  # the bash-3.2 / BSD awk floor.)
  pr = prnum[id]
  dt = cdate[id]
  if (pr !~ /^[0-9]+$/) pr = ""
  if (dt !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) dt = ""
  want = ""
  has_pr = 0
  if (pr != "" && dt != "") {
    want = "Completed · PR #" pr " merged " dt
    has_pr = 1
  } else if (dt != "") {
    want = "Completed · merged " dt
  }
  if (want == "") return text
  n = split(text, a, "\n")
  out = ""
  done = 0
  for (i = 1; i <= n; i++) {
    if (i == n && a[i] == "") continue
    line = a[i]
    if (!done && line ~ /^- \*\*Status:\*\* /) {
      done = 1
      if (!has_pr) {
        e = line
        sub(/^- \*\*Status:\*\* /, "", e)
        # Keep an existing full canonical stamp rather than downgrade it. Match
        # the canonical shape EXACTLY (`PR #<n> merged <YYYY-MM-DD>`, strict ISO,
        # end-anchored) so a malformed near-canonical Status a foreign/human edit
        # left behind (e.g. a non-ISO date) is regenerated, not silently kept —
        # mirrors the ISO-only date trust at the write boundary above. (Interval-
        # free regex for the bash-3.2 / BSD awk floor.)
        if (e ~ /^Completed · PR #[0-9]+ merged [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) {
          out = out line "\n"
          continue
        }
      }
      out = out "- **Status:** " want "\n"
      continue
    }
    out = out line "\n"
  }
  if (!done) out = out "- **Status:** " want "\n"
  return out
}
function flush_block() {
  if (bcap && bid != "" && !(bid in seenid)) {
    seenid[bid] = 1
    nblk++
    blkid[nblk] = bid
    sub(/[[:space:]]+$/, "", btext)
    btext = btext "\n"
    blktext[nblk] = btext
  }
  bcap = 0
  bid = ""
  btext = ""
}
function push_lines(t,   n, a, i) {
  n = split(t, a, "\n")
  for (i = 1; i <= n; i++) {
    if (i == n && a[i] == "") continue
    no++
    O[no] = a[i]
  }
}
function emit_human(S,   b) {
  no++
  O[no] = "## " S
  no++
  O[no] = ""
  b = hbody[S]
  sub(/^[[:space:]]+/, "", b)
  sub(/[[:space:]]+$/, "", b)
  if (b == "") {
    no++
    O[no] = "(none yet)"
  } else {
    b = b "\n"
    push_lines(b)
  }
  no++
  O[no] = ""
}
BEGIN {
  TRIAD["Forward plan"] = 1
  TRIAD["In progress"] = 1
  TRIAD["Completed"] = 1
  HUMAN["Awaiting input"] = 1
  HUMAN["Deferred"] = 1
  HUMAN["Out of scope"] = 1
  ORDER[1] = "Forward plan"
  ORDER[2] = "In progress"
  ORDER[3] = "Awaiting input"
  ORDER[4] = "Completed"
  ORDER[5] = "Deferred"
  ORDER[6] = "Out of scope"
  NORD = 6
  inpre = 1
  npre = 0
  nblk = 0
  bcap = 0
  bid = ""
  btext = ""
  curtype = "none"
  noth = 0
}
# First file: the derivation state map (id<TAB>state<TAB>pr<TAB>date). Split on
# the tab explicitly rather than via the default FS: the pr and date columns are
# empty for a git-only / no-remote completion, and default whitespace-FS would
# COLLAPSE an empty interior field and shift the columns. split() keeps empties
# positional (Task 7 completion stamp; D-5, REQ-E1.2).
FNR == NR {
  nmap = split($0, mf, "\t")
  state[mf[1]] = mf[2]
  prnum[mf[1]] = (nmap >= 3) ? mf[3] : ""
  cdate[mf[1]] = (nmap >= 4) ? mf[4] : ""
  next
}
# Strip git conflict markers from tasks.md (REQ-C1.3: regenerate from truth, do
# not resolve by ours/theirs/union). Triad task blocks duplicated across the
# sides are deduped by id in flush_block; content inside sticky human-owned /
# unknown sections is preserved as-is (a task parked there and duplicated by the
# conflict keeps both copies — the reconcile does not edit human-owned bodies).
/^<<<<<<</ || /^=======/ || /^>>>>>>>/ || /^\|\|\|\|\|\|\|/ {
  next
}
{
  if (inpre) {
    if ($0 ~ /^## /) {
      # The preamble ends at the first CANONICAL state-section. A `## ` section
      # that precedes it (e.g. a top-of-file `## Dependency graph`, as
      # specs/bootstrap/tasks.md carries) is not a state section: keep it, header
      # and body, in the preamble so its position is preserved rather than being
      # parked after the canonical set with the other unknown sections.
      pre_sec = substr($0, 4)
      if (TRIAD[pre_sec] || HUMAN[pre_sec]) {
        inpre = 0
      } else {
        npre++
        pre[npre] = $0
        next
      }
    } else {
      npre++
      pre[npre] = $0
      next
    }
  }
  if ($0 ~ /^## /) {
    flush_block()
    cur = substr($0, 4)
    seen[cur] = 1
    if (TRIAD[cur]) {
      curtype = "triad"
    } else if (HUMAN[cur]) {
      curtype = "human"
    } else {
      curtype = "other"
      if (!(cur in othseen)) {
        othseen[cur] = 1
        noth++
        oth[noth] = cur
      }
    }
    next
  }
  if (curtype == "triad") {
    if ($0 ~ /^### Task [0-9]/) {
      flush_block()
      bcap = 1
      bid = $3
      btext = $0 "\n"
      next
    }
    if ($0 ~ /^### /) {
      flush_block()
      next
    }
    if (bcap) {
      btext = btext $0 "\n"
      next
    }
    next
  }
  # human / other sections: capture the body verbatim here; emit_human
  # canonicalizes its blank whitespace on output (content kept, no data loss).
  hbody[cur] = hbody[cur] $0 "\n"
  next
}
END {
  flush_block()
  while (npre > 0 && pre[npre] ~ /^[[:space:]]*$/) {
    npre--
  }
  no = 0
  for (i = 1; i <= npre; i++) {
    no++
    O[no] = pre[i]
  }
  no++
  O[no] = ""
  for (k = 1; k <= NORD; k++) {
    S = ORDER[k]
    if (TRIAD[S]) {
      cnt = 0
      for (i = 1; i <= nblk; i++) {
        if (sec_for(blkid[i]) == S) cnt++
      }
      if (!(seen[S] || cnt > 0)) continue
      no++
      O[no] = "## " S
      no++
      O[no] = ""
      if (cnt > 0) {
        first = 1
        for (i = 1; i <= nblk; i++) {
          if (sec_for(blkid[i]) == S) {
            if (!first) {
              no++
              O[no] = ""
            }
            if (S == "Completed") push_lines(stamp(blktext[i], blkid[i]))
            else push_lines(blktext[i])
            first = 0
          }
        }
      } else {
        no++
        O[no] = "(none yet)"
      }
      no++
      O[no] = ""
    } else {
      if (!seen[S]) continue
      emit_human(S)
    }
  }
  # Any unknown ## sections (not present in a valid bundle) are preserved after
  # the canonical set so nothing is silently dropped.
  for (k = 1; k <= noth; k++) {
    emit_human(oth[k])
  }
  # Normalize: drop leading blanks, collapse blank runs to one, no trailing
  # blank line.
  prevblank = 0
  started = 0
  for (i = 1; i <= no; i++) {
    if (O[i] ~ /^[[:space:]]*$/) {
      if (started) prevblank = 1
      continue
    }
    if (prevblank) {
      print ""
      prevblank = 0
    }
    print O[i]
    started = 1
  }
}
'

# The bundle-Status derivation program (kickoff-lifecycle Task 6; D-2, D-3;
# REQ-A1.5, REQ-C1.2). Reads the derivation state map (id<TAB>state) as the
# first file, then tasks.md, and prints the derived bundle status on stdout:
#   Active  iff at least one task derives In-progress or Completed;
#   Ready   otherwise (signed off, no progress, startable work remains);
#   Done    iff no Forward-plan / In-progress / Awaiting-input task remains
#           (Done precedence over Ready/Active, REQ-A1.5).
# A task parked in a sticky human section is classified by that section
# (Awaiting input -> pending; Deferred / Out of scope -> ignored); every other
# task is classified by its derived state, matching the placement reconcile.
# Fully static (no interpolated input).
# shellcheck disable=SC2016 # $1..$3 are awk fields, not shell expansions
STATUS_AWK='
FNR == NR { st[$1] = $2; next }
/^## / { sec = substr($0, 4); next }
# tsec records the section of each task id; a duplicate id lets the last
# occurrence win. A duplicate task id is a hard spec-validate error (see
# spec-validate.sh "duplicate task id"), so it cannot occur in a valid bundle —
# the only way one reaches here is a transient, uncommitted malformed tasks.md
# (e.g. a git-conflict working tree), where the bundle status is best-effort and
# the placement reconcile regenerates the file from truth on this same run.
# Last-occurrence-wins is acceptable for that throwaway state.
/^### Task [0-9]/ { seen[$3] = 1; tsec[$3] = sec; next }
END {
  fwd = 0; inp = 0; comp = 0; await = 0
  for (id in seen) {
    s = tsec[id]
    # A task parked in a sticky human section is classified by that section, not
    # by its derived state: Awaiting input is pending startable work; Deferred /
    # Out of scope are out of the live plan and do not count toward Active or
    # pending (so a stray completion marker on a deferred task cannot flip the
    # bundle to Active). Every other task is classified by its derived state,
    # mirroring the placement reconcile.
    if (s == "Awaiting input") { await++; continue }
    if (s == "Deferred" || s == "Out of scope") { continue }
    d = st[id]
    if (d == "completed") comp++
    else if (d == "in-progress") inp++
    else fwd++
  }
  pending = (fwd > 0) || (inp > 0) || (await > 0)
  progress = (inp > 0) || (comp > 0)
  if (!pending) print "Done"
  else if (progress) print "Active"
  else print "Ready"
}
'

# write_status_header <file> <value>: rewrite the bundle **Status:** header (the
# first ^**Status:** line; task-level `- **Status:**` annotations start with
# "- " and are never matched) to <value> via a same-directory temp + rename
# (atomic, REQ-B1.1). A file without the header is a no-op; an already-correct
# value is a no-op (idempotent, REQ-B1.2); a symlinked file is refused.
#
# Tracks its in-flight same-directory temp in the global $wsh_tmp so the
# EXIT/signal trap (rm_lock_and_tmp) can clean it, mirroring $tmpf: a signal
# landing between mktemp and the rename would otherwise leak a
# .tasks-pr-sync-st.* file in the spec dir (the spec-dir temp $tmpf already
# guards against for the placement write).
wsh_tmp=""
write_status_header() {
  wsh_file=$1
  wsh_val=$2
  # Refuse ANY symlink before the missing-file no-op: `-f` follows the link, so a
  # broken symlink or a symlink to a non-regular target (e.g. a directory) would
  # otherwise fail `-f` and be silently treated as "file missing" (return 0)
  # rather than refused, hiding a partial-mirror problem. Order `-L` first so the
  # refusal is unconditional, matching the documented contract.
  if [ -L "$wsh_file" ]; then
    log "refusing symlinked $wsh_file"
    return 1
  fi
  [ -f "$wsh_file" ] || return 0
  # The current value comes from the shared lib's header-block-scoped parse
  # (REQ-B1.3): a DUPLICATE in-header `Status:` declaration is unparseable
  # (REQ-A1.2, D-6), so the mirror write is refused rather than performed
  # against a positional guess.
  if ! wsh_cur=$(spec_parse_header_value "$wsh_file" Status 2>/dev/null); then
    log "unparseable Status: declaration in $wsh_file; refusing the mirror write"
    return 1
  fi
  [ -n "$wsh_cur" ] || return 0           # no bundle Status header in this file
  [ "$wsh_cur" = "$wsh_val" ] && return 0 # already correct: idempotent no-op
  wsh_tmp=$(mktemp "$(dirname "$wsh_file")/.tasks-pr-sync-st.XXXXXX") || return 1
  if awk -v val="$wsh_val" '
        !did && /^\*\*Status:\*\* / { print "**Status:** " val; did = 1; next }
        { print }
      ' "$wsh_file" >"$wsh_tmp"; then
    if mv "$wsh_tmp" "$wsh_file"; then
      wsh_tmp=""
      return 0
    fi
    rm -f "$wsh_tmp"
    wsh_tmp=""
    log "status rename failed for $wsh_file"
    return 1
  fi
  rm -f "$wsh_tmp"
  wsh_tmp=""
  log "status rewrite failed for $wsh_file"
  return 1
}

# do_status <canonical-spec-dir> <state-map>: derive the bundle Status from the
# task-state evidence (Done > Active > Ready, REQ-A1.5) and reconcile the
# **Status:** header across the four spec files, mirrored. The reconcile owns the
# {Ready, Active} set outright, plus Done solely to COMPLETE a partially-applied
# Done mirror (when the derived value is still Done, e.g. an earlier sibling write
# was refused and left the four files split). A Draft bundle's flip to Ready is the
# human-gated /spec-kickoff write (REQ-A1.4, never derived); Retired / Superseded
# are left untouched; and a stored-Done bundle is NEVER reopened to Ready/Active by
# the reconcile (a derived Ready/Active on a Done bundle is the human's Done->Draft
# flip, REQ-A1.6). requirements.md is the
# authoritative Status home (spec-format.md): a symlinked requirements.md is
# refused outright (logged, non-zero) so the reconcile never reads ownership
# through the link nor leaves a partial mirror; otherwise its value gates the
# reconcile and the derived value is mirrored to all four. Best-effort and never aborts
# placement (status and placement are independent writes): a per-file mirror
# failure (write_status_header) is logged there and propagates a non-zero return,
# so the caller logs "status reconcile incomplete". The gate and derivation
# guards — a status outside the reconcile-owned {Ready, Active} set, an
# absent/empty requirements.md or state map, or a derivation that yields no
# usable {Ready, Active, Done} value — are intentional fail-safe no-ops that
# leave every header untouched, not failures, so they return 0 without a
# diagnostic.
do_status() {
  dst_dir=$1
  dst_map=$2
  dst_req="$dst_dir/requirements.md"
  # Refuse a symlinked requirements.md outright: it is the authoritative Status
  # home that both gates the reconcile and is mirrored. `-f` follows the link, so
  # without this the gate would read ownership through the link while
  # write_status_header (which refuses symlinks) would later leave it unwritten —
  # the three siblings move but the authoritative file does not, a cross-file
  # split. Bow out entirely so no sibling is rewritten (mirrors do_placement's
  # symlinked-tasks.md refusal).
  if [ -L "$dst_req" ]; then
    log "refusing symlinked $dst_req"
    return 1
  fi
  [ -f "$dst_req" ] || return 0
  # Same lib parse, same fail-closed posture: a duplicate in-header `Status:`
  # means the reconcile cannot know whether it owns this bundle, so it bows out
  # rather than guessing by position (REQ-A1.2, REQ-B1.6f, D-6).
  if ! dst_cur=$(spec_parse_header_value "$dst_req" Status 2>/dev/null); then
    log "unparseable Status: declaration in $dst_req; refusing the status reconcile"
    return 1
  fi
  case $dst_cur in
    Ready | Active | Done) ;; # Done is owned only to finish its own mirror (guarded below)
    *) return 0 ;;            # Draft / Retired / Superseded / absent: not reconcile-owned
  esac
  # An empty state map would make awk's FNR==NR file discriminator read the first
  # tasks.md line as a map entry (the classic empty-first-file gotcha) and derive
  # a spurious Done. do_placement only reaches here after a non-zero-task
  # derivation (state_sh exits 2 when taskless), so the map is non-empty in
  # practice; guard anyway rather than rely on that invariant from a distance.
  [ -s "$dst_map" ] || return 0
  dst_val=$(awk "$STATUS_AWK" "$dst_map" "$dst_dir/tasks.md") || return 0
  case $dst_val in
    Ready | Active | Done) ;;
    *) return 0 ;; # derivation produced nothing usable: leave the header alone
  esac
  # A stored Done bundle is reconcile-owned ONLY to complete a partially-applied
  # Done mirror (e.g. an earlier sibling write was refused, leaving the four files
  # split): mirror only while the derived value is still Done. A derived
  # Ready/Active on a stored-Done bundle is a reopen, which is the human's flip
  # (Done->Draft, REQ-A1.6) and is never derived — leave every header at Done.
  if [ "$dst_cur" = Done ] && [ "$dst_val" != Done ]; then
    return 0
  fi
  dst_rc=0
  for dst_f in requirements.md design.md tasks.md test-spec.md; do
    write_status_header "$dst_dir/$dst_f" "$dst_val" || dst_rc=1
  done
  return $dst_rc
}

# do_placement <canonical-spec-dir>: recompute placement from the derivation and
# atomically rewrite tasks.md. Assumes the per-spec lock is already held. Also
# drives the independent bundle-Status reconcile (do_status) from the same
# derivation map before the placement rewrite: that mirror is best-effort and
# atomic per-file, may rewrite the **Status:** header in all four spec files
# (tasks.md's header line included), and runs regardless of the placement
# outcome (D-3 independent writes) — so it is deliberately NOT rolled back when
# the placement rewrite later fails. Exit 0 on a successful placement rewrite OR
# a no-op; 1 on any failure that leaves the placement rewrite of tasks.md
# untouched (an already-applied Status-header update may remain; the
# level-triggered reconcile re-converges both on the next run). Sets the global
# $tmpf so the caller trap can clean a half-written temp on a signal.
tmpf=""
do_placement() {
  dp_dir=$1
  dp_tasks="$dp_dir/tasks.md"
  if [ ! -f "$dp_tasks" ]; then
    log "no tasks.md in $dp_dir; skipping"
    return 1
  fi
  if [ -L "$dp_tasks" ]; then
    log "refusing symlinked tasks.md in $dp_dir"
    return 1
  fi

  # Version keying (invariant-tasks REQ-C1.1, REQ-C1.8, D-7), read under the
  # lock: a format-version 2 bundle stores no derived execution state — no
  # placement, annotation, or derived-header writes — so the level-triggered
  # reconcile is a clean no-op there; a missing/unparseable declaration or a
  # requirements.md that disagrees (or cannot be read) fails closed (no
  # write; the resolver logs the reason). The CLI entry points pre-check the same resolver for their
  # exit-2 contract; this in-writer gate is the authoritative one (it also
  # covers the hook path, and re-reads under the lock).
  case $(bundle_write_version "$dp_dir") in
    1) ;;
    2) return 0 ;;
    *) return 1 ;;
  esac

  # Derive each task's state (the Task 1 backbone). A non-zero exit (taskless /
  # unreadable / invalid spec id) means there is no truth to place from: leave
  # tasks.md untouched.
  dp_raw=$(mktemp "${TMPDIR:-/tmp}/tasks-pr-sync-state.XXXXXX") || return 1
  if ! "$state_sh" "$dp_dir" >"$dp_raw" 2>/dev/null; then
    rm -f "$dp_raw"
    log "derivation failed for $dp_dir; tasks.md unchanged"
    return 1
  fi
  dp_map=$(mktemp "${TMPDIR:-/tmp}/tasks-pr-sync-map.XXXXXX") || {
    rm -f "$dp_raw"
    return 1
  }
  # Project to `id<TAB>state<TAB>pr<TAB>date`: the `task` records give the state,
  # the `completion` records (output-hygiene Task 7, D-5) give the merged-PR
  # evidence for the completion stamp (pr/date empty when git-only / no remote).
  # The other diagnostic records (contradiction / degraded / refused /
  # malformed-deps) are not placement input. A failed projection (e.g. a full
  # TMPDIR while the spec dir still has space) would leave a partial map, which
  # the placement program below would read as "these tasks have no derived state"
  # and wrongly sink to Forward plan; treat it like any other derivation failure
  # and leave tasks.md untouched (same discipline as the $state_sh check above).
  if ! awk -F'\t' '
        $1 == "task" { st[$2] = $3; if (!($2 in seen)) { seen[$2] = 1; ord[++n] = $2 } }
        $1 == "completion" { pr[$2] = $3; dt[$2] = $4 }
        END { for (i = 1; i <= n; i++) { id = ord[i]; print id "\t" st[id] "\t" pr[id] "\t" dt[id] } }
      ' "$dp_raw" >"$dp_map"; then
    rm -f "$dp_raw" "$dp_map"
    log "state projection failed for $dp_dir; tasks.md unchanged"
    return 1
  fi
  rm -f "$dp_raw"

  # Reconcile the derived bundle Status header (kickoff-lifecycle Task 6;
  # REQ-A1.5, REQ-C1.2) from the same derivation map, before the placement
  # rewrite. Independent of placement: a status failure is logged, not fatal.
  do_status "$dp_dir" "$dp_map" || log "status reconcile incomplete in $dp_dir"

  # Atomic write: a same-directory temp renamed into place (REQ-B1.1).
  tmpf=$(mktemp "$dp_dir/.tasks-pr-sync.XXXXXX") || {
    rm -f "$dp_map"
    return 1
  }
  if awk "$AWK_PROG" "$dp_map" "$dp_tasks" >"$tmpf"; then
    rm -f "$dp_map"
    if [ ! -s "$tmpf" ]; then
      rm -f "$tmpf"
      tmpf=""
      log "empty placement output; $dp_tasks unchanged"
      return 1
    fi
    if cmp -s "$tmpf" "$dp_tasks"; then
      # Idempotent no-op: identical content, skip the rename (no mtime churn).
      rm -f "$tmpf"
      tmpf=""
      return 0
    fi
    if mv "$tmpf" "$dp_tasks"; then
      tmpf=""
      log "reconciled placement in $dp_tasks"
      return 0
    fi
    dp_rc=$?
    rm -f "$tmpf"
    tmpf=""
    log "rename failed (mv exit $dp_rc); $dp_tasks unchanged"
    return 1
  fi
  dp_rc=$?
  rm -f "$dp_map" "$tmpf"
  tmpf=""
  log "placement failed (awk exit $dp_rc); $dp_tasks unchanged"
  return 1
}

# do_status_only <canonical-spec-dir>: derive the bundle Status from the
# task-state evidence and reconcile ONLY the **Status:** header across the four
# spec files, leaving task placement untouched. This is the status-only arm of
# the single reconcile writer (do_status, kickoff-lifecycle Task 6): the one-time
# adoption migration (Task 8; REQ-A1.7, D-4) drives it per bundle so an
# Active-with-no-progress bundle migrates to Ready without the placement rewrite
# (do_placement) relocating task blocks in legacy bundles whose git evidence has
# aged out (e.g. a Done bundle with a deleted task branch derives `ready`). It
# introduces NO second writer of derived Status — do_status stays the sole
# writer; this only reaches it without the coupled placement rewrite. All of
# do_status's guards apply verbatim (Draft / Retired / Superseded left alone; a
# stored-Done bundle never reopened to Ready/Active). Returns 0 on success or a
# no-op, 1 on a derivation, projection, or mirror failure.
do_status_only() {
  dso_dir=$1
  dso_tasks="$dso_dir/tasks.md"
  if [ ! -f "$dso_tasks" ]; then
    log "no tasks.md in $dso_dir; skipping"
    return 1
  fi
  if [ -L "$dso_tasks" ]; then
    log "refusing symlinked tasks.md in $dso_dir"
    return 1
  fi
  # Version keying, same gate as do_placement (invariant-tasks REQ-C1.1,
  # REQ-C1.8, D-7): a v2 bundle's Status header holds only human-gated states
  # (Active/Done are derived, never stored), so the status-only arm writes
  # nothing there; a missing/unparseable declaration or a disagreeing (or
  # unreadable) requirements.md fails closed (the resolver logs the reason).
  case $(bundle_write_version "$dso_dir") in
    1) ;;
    2) return 0 ;;
    *) return 1 ;;
  esac
  # Derive each task's state (the Task 1 backbone). A non-zero exit (taskless /
  # unreadable / invalid spec id) means there is no truth to derive from: leave
  # the headers untouched and report the failure to the caller. Same discipline
  # as do_placement's derivation guard.
  dso_raw=$(mktemp "${TMPDIR:-/tmp}/tasks-pr-sync-state.XXXXXX") || return 1
  if ! "$state_sh" "$dso_dir" >"$dso_raw" 2>/dev/null; then
    rm -f "$dso_raw"
    log "derivation failed for $dso_dir; status unchanged"
    return 1
  fi
  dso_map=$(mktemp "${TMPDIR:-/tmp}/tasks-pr-sync-map.XXXXXX") || {
    rm -f "$dso_raw"
    return 1
  }
  if ! awk -F'\t' '$1 == "task" { print $2 "\t" $3 }' "$dso_raw" >"$dso_map"; then
    rm -f "$dso_raw" "$dso_map"
    log "state projection failed for $dso_dir; status unchanged"
    return 1
  fi
  rm -f "$dso_raw"
  do_status "$dso_dir" "$dso_map"
  dso_rc=$?
  rm -f "$dso_map"
  return $dso_rc
}

# The spec dir whose lock is held, for the EXIT/signal trap (empty when free).
rr_lockspec=""
# shellcheck disable=SC2329 # invoked indirectly via the EXIT trap in run_reconcile
rm_lock_and_tmp() {
  if [ -n "$rr_lockspec" ]; then
    "$lock_sh" release "$rr_lockspec" --owner-pid "$$" >/dev/null 2>&1 || true
  fi
  [ -n "$tmpf" ] && rm -f "$tmpf"
  [ -n "$wsh_tmp" ] && rm -f "$wsh_tmp"
}

# run_reconcile <canonical-spec-dir> <policy> [op]: acquire the shared lock, run
# the reconcile op under it, release. policy is `soft` (hook: any acquire failure
# or broken install is a clean no-op) or `closed` (CLI: a broken install or a
# lock error returns 2). op is `placement` (default: the full placement + Status
# reconcile, do_placement) or `status` (the status-only arm, do_status_only —
# the Status header without the placement rewrite, the migration's path). Both
# ops need the same lock and derivation primitives, so the broken-install checks
# below cover them alike. Returns 0 on a clean run/no-op/soft-skip; 2 on a
# fail-closed setup error (a broken install or lock error under the closed
# policy); and 1 when the status+closed arm propagates an in-writer op failure
# (do_status_only returned non-zero — a derivation, projection, or mirror
# failure; see the arm below).
run_reconcile() {
  rr_dir=$1
  rr_policy=$2
  rr_op=${3:-placement}
  if ! require_spec_parse; then
    [ "$rr_policy" = closed ] && return 2
    return 0
  fi
  if [ ! -x "$lock_sh" ]; then
    log "lock primitive '$lock_sh' missing or not executable; skipping (bookkeeping reconciles)"
    [ "$rr_policy" = closed ] && return 2
    return 0
  fi
  if [ ! -x "$state_sh" ]; then
    log "derivation engine '$state_sh' missing or not executable; skipping (bookkeeping reconciles)"
    [ "$rr_policy" = closed ] && return 2
    return 0
  fi
  rr_rc=0
  "$lock_sh" acquire "$rr_dir" --owner-pid "$$" || rr_rc=$?
  if [ "$rr_rc" -ne 0 ]; then
    log "lock unavailable (acquire exit $rr_rc); skipping (bookkeeping reconciles)"
    # acquire 1 = busy (a clean skip); any other is an error or a refusal. The
    # CLI surfaces a real error; the hook treats both as a skip.
    if [ "$rr_policy" = closed ] && [ "$rr_rc" != 1 ]; then
      return 2
    fi
    return 0
  fi
  # Set rr_lockspec BEFORE arming the trap so the EXIT trap, once armed, always
  # sees the locked spec dir (closing the trap-armed-but-still-empty race).
  # This does NOT make the post-acquire window leak-free: a signal
  # delivered between acquire succeeding and the trap arming still terminates
  # without running cleanup. That residual is self-healing: the hold is owned
  # by THIS pid (--owner-pid above), so the next caller finds the owner gone
  # and breaks it at once. Release through the same primitive (idempotent) and clean any
  # half-written temp. The explicit exit on a fatal signal makes the EXIT
  # cleanup run under shells (dash) that skip EXIT traps on signal-default
  # termination; SIGKILL leaves the release to that same owner-absence break.
  rr_lockspec=$rr_dir
  tmpf=""
  trap 'rm_lock_and_tmp' EXIT
  trap 'exit 130' HUP INT TERM
  rr_op_rc=0
  case $rr_op in
    status) do_status_only "$rr_dir" || rr_op_rc=$? ;;
    *) do_placement "$rr_dir" || true ;;
  esac
  "$lock_sh" release "$rr_dir" --owner-pid "$$" >/dev/null 2>&1 || true
  rr_lockspec=""
  trap - EXIT HUP INT TERM
  if [ -n "$tmpf" ]; then
    rm -f "$tmpf"
    tmpf=""
  fi
  # The status-only arm propagates a real failure (a derivation failure or a
  # refused partial mirror) under the closed (CLI) policy, so the migration sweep
  # records a per-bundle skip rather than a false "unchanged". The placement arm
  # keeps its best-effort return-0 contract: the hook must never error, and the
  # level-triggered reconcile re-converges on the next run.
  if [ "$rr_op" = status ] && [ "$rr_policy" = closed ] && [ "$rr_op_rc" -ne 0 ]; then
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Direct CLI: `tasks-pr-sync.sh reconcile-status <spec-dir>`. The status-only arm
# of the reconcile (do_status_only): reconciles the bundle **Status:** header
# across the four files WITHOUT the placement rewrite, so a one-time corpus sweep
# never relocates task blocks in legacy bundles. Drives the adoption migration
# (kickoff-lifecycle Task 8; REQ-A1.7, D-4). Same fail-closed validation as
# `reconcile` below (missing / non-spec / hostile dir, and a missing /
# unparseable / undefined / cross-file-conflicting Format-version -> exit 2;
# a format-version 2 or 3 bundle -> clean exit-0 no-op).
if [ "${1:-}" = reconcile-status ]; then
  cli_arg="${2:-}"
  if [ -z "$cli_arg" ]; then
    echo "usage: tasks-pr-sync.sh reconcile-status <spec-dir>" >&2
    exit 2
  fi
  cli_dir=$(cd "$cli_arg" 2>/dev/null && pwd -P) || {
    printf '%s\n' "tasks-pr-sync: no such spec dir: $cli_arg" >&2
    exit 2
  }
  if [ ! -f "$cli_dir/tasks.md" ]; then
    printf '%s\n' "tasks-pr-sync: no tasks.md in $cli_dir" >&2
    exit 2
  fi
  if [ -L "$cli_dir/tasks.md" ]; then
    printf '%s\n' "tasks-pr-sync: refusing symlinked tasks.md in $cli_dir" >&2
    exit 2
  fi
  # Version keying (REQ-C1.1, REQ-C1.8): fail closed on a missing/unparseable
  # declaration, an unreadable requirements.md, or a torn bundle with the
  # CLI's refused-input exit (the
  # resolver logs the reason; the in-writer gate refuses too, but its failure
  # is not an exit-2); a v2 bundle stores no derived Status, so the
  # status-only arm has nothing to reconcile.
  require_spec_parse || exit 2
  if ! cli_res=$(bundle_write_version "$cli_dir" --declared); then
    exit 2
  fi
  cli_ver=${cli_res%% *}
  if [ "$cli_ver" = 2 ]; then
    printf '%s\n' "tasks-pr-sync: format-version ${cli_res#* } bundle; derived state is never stored (REQ-C1.1) — nothing to reconcile" >&2
    exit 0
  fi
  run_reconcile "$cli_dir" closed status
  exit $?
fi

# ---------------------------------------------------------------------------
# Direct CLI: `tasks-pr-sync.sh reconcile <spec-dir>`. Fails closed (exit 2) on
# a missing / non-spec / hostile dir — and on a missing, unparseable, or
# cross-file-conflicting Format-version, or an unreadable requirements.md
# (REQ-C1.8) — so a caller (--bookkeeping, tests) sees a real error rather
# than a silent skip; a
# format-version 2 or 3 bundle is a clean exit-0 no-op (REQ-C1.1).
if [ "${1:-}" = reconcile ]; then
  cli_arg="${2:-}"
  if [ -z "$cli_arg" ]; then
    echo "usage: tasks-pr-sync.sh reconcile <spec-dir>" >&2
    exit 2
  fi
  cli_dir=$(cd "$cli_arg" 2>/dev/null && pwd -P) || {
    printf '%s\n' "tasks-pr-sync: no such spec dir: $cli_arg" >&2
    exit 2
  }
  if [ ! -f "$cli_dir/tasks.md" ]; then
    printf '%s\n' "tasks-pr-sync: no tasks.md in $cli_dir" >&2
    exit 2
  fi
  # A symlinked tasks.md is unsafe input: do_placement refuses it (-L) but
  # run_reconcile masks that refusal with `|| true`, so the CLI must reject it
  # here to honor the fail-closed contract rather than exit 0 on a silent skip.
  if [ -L "$cli_dir/tasks.md" ]; then
    printf '%s\n' "tasks-pr-sync: refusing symlinked tasks.md in $cli_dir" >&2
    exit 2
  fi
  # Version keying (REQ-C1.1, REQ-C1.8): mirror of the reconcile-status arm
  # above — exit 2 fail-closed on a missing/unparseable declaration, an
  # unreadable requirements.md, or a torn bundle (the resolver logs the
  # reason), clean no-op exit 0 on a v2 or v3 bundle
  # (no placement, annotation, or derived-header writes; the in-writer gate
  # re-checks under the lock).
  require_spec_parse || exit 2
  if ! cli_res=$(bundle_write_version "$cli_dir" --declared); then
    exit 2
  fi
  cli_ver=${cli_res%% *}
  if [ "$cli_ver" = 2 ]; then
    printf '%s\n' "tasks-pr-sync: format-version ${cli_res#* } bundle; derived state is never stored (REQ-C1.1) — nothing to reconcile" >&2
    exit 0
  fi
  # Containment + spec-id grammar are enforced by the shared lock primitive
  # (REQ-F1.1): it refuses a spec dir whose canonical parent is not a spec root or
  # whose id fails the charset, with exit 2. run_reconcile (closed) surfaces
  # that as exit 2, so a symlinked / hostile dir never reaches a write.
  run_reconcile "$cli_dir" closed
  exit $?
fi

# ---------------------------------------------------------------------------
# Hook mode: read the PostToolUse payload from stdin. Fast silent no-op on
# anything that is not a `gh pr create` / `gh pr merge` on a convention branch.
input=$(cat 2>/dev/null) || input=""
[ -n "$input" ] || exit 0

command -v git >/dev/null 2>&1 || exit 0
if ! command -v jq >/dev/null 2>&1; then
  log "jq missing; skipping"
  exit 0
fi

# One jq pass covers the tool check and the command extraction: this hook runs
# after every Bash call, so the no-op path stays one process deep.
cmd=$(printf '%s' "$input" \
  | jq -r 'if .tool_name == "Bash" then (.tool_input.command // empty) else empty end' \
    2>/dev/null) || cmd=""
[ -n "$cmd" ] || exit 0

# Match an actual `gh pr create` / `gh pr merge` invocation (at command start or
# after a shell separator), not a mere substring mention.
gh_pr() {
  printf '%s' "$cmd" \
    | grep -qE "(^|[;&|(]|&&|\\|\\|)[[:space:]]*gh[[:space:]]+pr[[:space:]]+$1([[:space:]]|\$)"
}
if gh_pr create; then
  action=create
elif gh_pr merge; then
  action=merge
else
  exit 0
fi

# The command's stdout is only needed to resolve a PR number for the
# merge-from-a-non-convention-branch case (the head ref lookup below). Bash
# sends tool_response as an object with .stdout, but stay shape-defensive.
out=$(printf '%s' "$input" \
  | jq -r '.tool_response | if type == "object" then (.stdout // "") else tostring end' \
    2>/dev/null) || out=""

# --- Branch. `gh pr create` always runs on the head branch; `gh pr merge` often
# runs elsewhere (e.g. main), so fall back to the PR's headRefName (resolved via
# a PR number scraped from stdout / the command / `gh pr view`). The gh-supplied
# value goes through the same validation as a git one.
branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || branch=""
case $branch in
  planwright/*) ;;
  *)
    if [ "$action" = merge ] && command -v gh >/dev/null 2>&1; then
      pr_num=$(printf '%s' "$out" \
        | grep -oE 'https://github\.com/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+' \
        | head -1 | grep -oE '[0-9]+$') || pr_num=""
      if [ -z "$pr_num" ]; then
        pr_num=$(printf '%s' "$out" | grep -oE '#[0-9]+' | head -1 | tr -d '#') || pr_num=""
      fi
      if [ -z "$pr_num" ]; then
        pr_num=$(printf '%s' "$cmd" \
          | grep -oE "gh[[:space:]]+pr[[:space:]]+merge[[:space:]]+[0-9]+" \
          | head -1 | grep -oE '[0-9]+$') || pr_num=""
      fi
      if [ -n "$pr_num" ]; then
        branch=$(gh pr view "$pr_num" --json headRefName --jq .headRefName 2>/dev/null) \
          || branch=""
      else
        branch=$(gh pr view --json headRefName --jq .headRefName 2>/dev/null) || branch=""
      fi
    fi
    ;;
esac
case $branch in
  planwright/*) ;;
  *) exit 0 ;;
esac

# --- Parse + validate as pure strings, before any path is formed.
rest=${branch#planwright/}
spec=${rest%%/*}
[ "$spec" != "$rest" ] || exit 0 # no second segment
seg=${rest#*/}
case $spec in
  flight)
    # A flight branch (tower-front-door D-11): `flight` is the reserved
    # segment, never a spec, so there is no tasks.md to reconcile.
    exit 0
    ;;
esac
case $seg in
  */*) exit 0 ;;  # extra path separators
  spec) exit 0 ;; # reserved spec-authoring namespace (D-44)
  task-*) ;;
  *) exit 0 ;;
esac
ids=${seg#task-}
printf '%s\n' "$spec" | grep -qE '^[a-z0-9][a-z0-9-]{0,63}$' || exit 0
printf '%s\n' "$ids" | grep -qE '^[0-9]+(\.[0-9]+)?(-[0-9]+(\.[0-9]+)?)?$' || exit 0

# --- Resolve the spec root's PRIMARY view (risk row 3): worktree-resident runs
# must reconcile the canonical tasks.md, not the worktree copy. No repository
# (a bare one included) is a quiet no-op; a refused or unreadable spec_root is
# said, then skipped, since the hook never blocks the tool call.
require_spec_parse || exit 0
if [ ! -r "$script_dir/resolve-root.sh" ]; then
  log "root helper '$script_dir/resolve-root.sh' missing or not executable; skipping (bookkeeping reconciles)"
  exit 0
fi
sr_rc=0
specs_root=$(/bin/sh "$script_dir/resolve-root.sh" spec --primary 2>/dev/null) || sr_rc=$?
case $sr_rc in
  0) ;;
  3) exit 0 ;;
  *)
    log "the spec root did not resolve (resolve-root.sh exit $sr_rc); skipping"
    exit 0
    ;;
esac

# --- Containment (REQ-F1.1): the resolved spec dir must sit under the spec
# root after symlink resolution, and tasks.md must not be a symlink pointing
# elsewhere.
spec_dir="$specs_root/$spec"
[ -f "$spec_dir/tasks.md" ] || exit 0
[ ! -L "$spec_dir/tasks.md" ] || {
  log "refusing symlinked tasks.md for spec '$spec'"
  exit 0
}
canon_specs=$(cd "$specs_root" 2>/dev/null && pwd -P) || exit 0
canon_dir=$(cd "$spec_dir" 2>/dev/null && pwd -P) || exit 0
case $canon_dir in
  "$canon_specs"/*) ;;
  *)
    log "spec '$spec' resolves outside $canon_specs; refusing"
    exit 0
    ;;
esac

# Reconcile the whole spec's placement from truth (fail-soft: a busy / missing
# lock is a clean no-op that --bookkeeping reconciles).
run_reconcile "$canon_dir" soft
exit 0
