#!/bin/sh
# fleet-stats.sh — the on-demand DERIVED fleet-stats renderer and the
# human-facing audit-trail render (fleet-autonomy Task 8: D-13, D-14, D-16,
# REQ-F1.1, REQ-F1.2, REQ-F1.4).
#
# WHY DERIVED, NEVER STORED (D-13). Fleet health/activity statistics are
# computed on demand from state Tasks 2-4 and 7 ALREADY keep, never captured
# into a new shared-write accumulator file. A new append-only stats log would
# reopen the exact concurrent-write-conflict class observation-recording had to
# solve for its shared log (GitHub ignores `.gitattributes merge=union` on PR
# merges; nothing reconciles a shared file multiple PRs both append to and
# prune) — for no reason, since nothing here needs to be committed. So this
# script only READS its siblings and renders; it opens no store, holds no lock,
# and writes nothing. That is the design-level no-new-file floor (REQ-F1.1),
# enforced structurally: fleet-stats.sh never resolves the fleet home itself.
#
# THE DERIVED STATS (tasks.md Task 8 Deliverables):
#   last cleanup    — the most recent reclaim in the shared audit trail
#                     (scripts/fleet-audit.sh): the newest row whose action is
#                     `cleanup` (fleet-cleanup.sh's window-cleanup,
#                     worktree-cleanup, and process-cleanup mechanisms).
#                     Refuse-self blocks, partial process closes
#                     (`cleanup-partial`), the observing sweep's would-have
#                     closes (`would-cleanup`), and housekeeping escalations do
#                     not count.
#   watchdog trips  — how many times Task 3's tower-liveness watchdog TRIPPED:
#                     audit rows with mechanism `tower-watchdog` and action
#                     relaunch / relaunch-failed / disable (the watchdog acting
#                     on positive evidence of a dead tower). The healthy
#                     `reset-backoff` action (trigger tower-alive) is NOT a trip.
#   allocation      — the per-unit allocation ledgers' SIZE and the cost of
#                     deriving a tier from the largest of them
#                     (scripts/allocation-ledger.sh stats; model-allocation
#                     REQ-F1.3). This is the instrument behind that spec's
#                     ledger-growth risk: derivation scans a unit's own history,
#                     so row count and derivation latency are what turn "the
#                     scan is getting expensive" from a hunch into a reading.
#                     Read through the sibling's own `stats` verb, so this script
#                     still never resolves the fleet home itself.
#   throttle        — Task 7's LIVE throttle state, read straight from
#                     scripts/fleet-throttle.sh check (engaged-until vs idle),
#                     never a stale audit row: the audit trail records the
#                     engage/clear EVENTS, but the current state is the throttle
#                     store, so a cleared throttle reads idle immediately.
#   vendors         — each metered vendor's hold state (since when, how many
#                     units, the stated reset time, the reason) and its ledger
#                     counts over the retention period, read through
#                     scripts/quota-hold.sh status (quota-handling REQ-E1.2).
#   Claude usage    — Claude's session and weekly utilization from the workers'
#                     rate-limit frames, read through scripts/claude-frames.sh
#                     and labelled account-wide: every session on the account
#                     counts toward it, so it is never the fleet's own spend.
#
# COMPOSES WITH fleet-attention.sh (D-14) AND tower-queue.sh (tower-comms
# D-17). `line` folds the worker decision-queue length (fleet-attention.sh
# queue --count) and the operator queue's `waiting` field (tower-queue.sh
# counts) into a single compact line for the statusLine surface, so the
# operator sees the stats, the actionable-queue depth, and what the tower is
# holding for them together. Both siblings resolve the fleet home themselves,
# so this script still resolves none. The statusLine wiring itself is
# scripts/fleet-statusline.sh, gated on the `statusline` notification_channel
# value.
#
# THE AUDIT RENDER (REQ-F1.4). `audit` is the human-facing view of Task 1's
# audit trail: it wraps scripts/fleet-audit.sh query (passing --mechanism /
# --since / --until straight through, so it is queryable by mechanism and time
# range) and reformats each TSV row as `<utc>  <mechanism>/<action>  <trigger>
# :: <reasoning>` — legible, not a raw column dump.
#
# DEGRADE, NEVER HALT OPAQUELY. If a sibling read fails (a corrupted home, a
# broken install), a stat degrades to `unknown` with a warning on stderr rather
# than aborting the whole render — the same fail-visible posture the rest of the
# fleet takes. Every rendered field is run through the canonical echo-discipline
# sanitizer before it reaches the terminal, so even a hand-corrupted upstream
# store line can neither drive the terminal nor tear the output.
#
# Usage:
#   fleet-stats.sh render
#       The multi-line human-facing stats block (last cleanup, watchdog trips,
#       throttle state, allocation, vendors, Claude usage).
#   fleet-stats.sh line
#       The compact single-line render for a statusLine, folding in the worker
#       decision-queue length and, while a tower is live, the operator queue's
#       `waiting` field.
#   fleet-stats.sh audit [--mechanism <m>] [--since <epoch>] [--until <epoch>]
#       The human-facing audit-trail render, queryable by mechanism and time
#       range (the filters pass straight through to fleet-audit.sh query).
#
# Exit codes: 0 success; 2 usage error or a broken install (a required sibling
#   missing); a propagated non-zero from fleet-audit.sh query (`audit` only,
#   e.g. a malformed --since bound is refused with the helper's own exit).
#
# POSIX sh on the macOS + Linux support bar (bash 3.2 / BSD tooling): `date`,
# awk. No eval, no jq (REQ-K1.5). All input is data. Pathname expansion is
# disabled (set -f).
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

# The canonical echo-discipline sanitizer (doctrine/security-posture.md), sourced
# as the sibling fleet scripts do; a missing helper is a broken install.
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "fleet-stats.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

AUDIT="$script_dir/fleet-audit.sh"
THROTTLE="$script_dir/fleet-throttle.sh"
ATTN="$script_dir/fleet-attention.sh"
LEDGER="$script_dir/allocation-ledger.sh"
TOWER_QUEUE="$script_dir/tower-queue.sh"
QUOTA="$script_dir/quota-hold.sh"
FRAMES="$script_dir/claude-frames.sh"
TAB=$(printf '\t')

# utc_iso <epoch>: best-effort UTC rendering, byte-identical to
# fleet-throttle.sh's helper — BSD `date -u -r`, then GNU `date -u -d @`, then a
# bare `epoch N` fallback so a host with neither still renders something.
utc_iso() {
  # shell-gnu-only-flag: GNU date -d is the fallback after BSD date -r
  ui_v=$(TZ=UTC date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) \
    || ui_v=$(TZ=UTC date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) \
    || ui_v="epoch $1"
  printf '%s' "$ui_v"
}

# derive_from_audit — read the whole audit trail ONCE and derive both the
# last-cleanup iso and the watchdog-trip count from it. Sets LAST_CLEANUP and
# WATCHDOG_TRIPS. A query failure (corrupted home / broken install) degrades
# both to `unknown` with a warning, never a silent zero.
#
# SCAN COST (kickoff risk 14, accepted). This scans the whole audit trail — but
# fleet-audit.sh already time-bounds the store into UTC daily files, so the cost
# is a small awk over at most one file per operating day, not an unbounded single
# log. At realistic fleet lifetimes that is negligible even on the high-frequency
# `line`/statusLine path. If the early signal risk 14 names ever fires (statusLine
# latency growing with operating history), the mitigation is to bound the query
# to a recent window (fleet-audit query already supports --since) or maintain
# lightweight incremental counters — still derived, no new shared-write file.
LAST_CLEANUP=""
WATCHDOG_TRIPS=""
GATE_RUNG=""
derive_from_audit() {
  if [ ! -x "$AUDIT" ]; then
    printf '%s\n' "fleet-stats: audit helper '$AUDIT' is missing or not executable" >&2
    LAST_CLEANUP="unknown"
    WATCHDOG_TRIPS="unknown"
    GATE_RUNG=""
    return 0
  fi
  da_rc=0
  da_all=$("$AUDIT" query 2>/dev/null) || da_rc=$?
  if [ "$da_rc" != 0 ]; then
    printf '%s\n' "fleet-stats: could not read the audit trail (fleet-audit query exit $da_rc); cleanup/watchdog stats degraded to unknown" >&2
    LAST_CLEANUP="unknown"
    WATCHDOG_TRIPS="unknown"
    GATE_RUNG=""
    return 0
  fi
  # Newest `cleanup`-action row across every cleanup mechanism. The "" pins
  # string comparison for the action token; $1+0 forces numeric max so a row
  # order that is not strictly chronological still picks the latest epoch.
  LAST_CLEANUP=$(printf '%s\n' "$da_all" | awk -F "$TAB" '
    ($4 "") == "cleanup" { if ($1 + 0 > m + 0) { m = $1; iso = $2 } }
    END { print (iso == "" ? "never" : iso) }')
  # Trip = the watchdog acting on a dead tower. reset-backoff (tower-alive) is
  # the healthy path and is excluded.
  WATCHDOG_TRIPS=$(printf '%s\n' "$da_all" | awk -F "$TAB" '
    ($3 "") == "tower-watchdog" &&
    (($4 "") == "relaunch" || ($4 "") == "relaunch-failed" || ($4 "") == "disable") { n++ }
    END { print n + 0 }')
  # The usage-gate's current rung, derived from the SAME single scan (Task 9,
  # D-28) — the action of the most recent usage-gate row, matching
  # fleet-usage-gate.sh's own derive_rung. Deriving it here rather than shelling
  # out to `fleet-usage-gate.sh rung` avoids a second full audit scan and two
  # extra process spawns on the high-frequency statusLine path. An empty trail
  # (no usage-gate rows) leaves GATE_RUNG empty (the throttle line is left
  # as-is). A NON-empty but unrecognized action is a corrupt trail: surface it as
  # `corrupt` rather than silently dropping it, so the stats line reflects the
  # same corruption fleet-usage-gate.sh fails loud on (an operator debugging sees
  # it instead of a falsely-normal line).
  dgr_raw=$(printf '%s\n' "$da_all" | awk -F "$TAB" '($3 "") == "usage-gate" { a = $4 } END { print a }')
  case $dgr_raw in
    normal | downshift | reduce-concurrency | defer-heavy | defer-all) GATE_RUNG=$dgr_raw ;;
    "") GATE_RUNG="" ;;
    *) GATE_RUNG="corrupt" ;;
  esac
}

# derive_throttle — Task 7's LIVE throttle state (never a stale audit row), then
# fold in Task 9's proactive usage-gate rung (the gate is throttle-family, so it
# reuses this channel — REQ-E1.6). The rung is GATE_RUNG, already derived from
# the shared audit trail by derive_from_audit's single scan (call it first).
# Sets THROTTLE_STATE. `check` exits 0 when idle (nothing engaged), 1 with an
# `until\t<epoch>` line when engaged, and 2 on an error (degrade to unknown).
THROTTLE_STATE=""
derive_throttle() {
  if [ ! -x "$THROTTLE" ]; then
    printf '%s\n' "fleet-stats: throttle helper '$THROTTLE' is missing or not executable" >&2
    THROTTLE_STATE="unknown"
    return 0
  fi
  dt_rc=0
  dt_out=$("$THROTTLE" check 2>/dev/null) || dt_rc=$?
  case $dt_rc in
    0)
      THROTTLE_STATE="idle"
      ;;
    1)
      # Engaged: the line is `until<TAB><epoch>`; take the field after the tab.
      dt_epoch=${dt_out#*"$TAB"}
      case $dt_epoch in
        "" | *[!0-9]*)
          THROTTLE_STATE="engaged (until time unreadable)"
          ;;
        *)
          THROTTLE_STATE="engaged until $(utc_iso "$dt_epoch") (epoch $dt_epoch)"
          ;;
      esac
      ;;
    *)
      printf '%s\n' "fleet-stats: could not read the throttle state (fleet-throttle check exit $dt_rc); throttle stat degraded to unknown" >&2
      THROTTLE_STATE="unknown"
      ;;
  esac
  # Fold in the proactive gate's rung when it is engaged (a non-normal rung, or
  # the `corrupt` marker for an unrecognized last action). This reuses the
  # throttle-engaged channel (no new stat type): a normal rung, an absent gate
  # rung (empty), or an unknown throttle state leaves the reactive line as-is.
  if [ "$THROTTLE_STATE" != "unknown" ] && [ -n "$GATE_RUNG" ] && [ "$GATE_RUNG" != normal ]; then
    THROTTLE_STATE="$THROTTLE_STATE (usage-gate: $GATE_RUNG)"
  fi
}

# derive_allocation — the allocation ledgers' size and derivation cost, via
# scripts/allocation-ledger.sh's own `stats` verb (model-allocation REQ-F1.3).
# Sets ALLOC_STAT to `<units> units, <rows> rows, <bytes> B, derive <ms>ms`, or
# `unknown` on any read failure — the same degrade-never-halt posture the other
# stats take. An absent helper is not an error: a planwright install predating
# the allocation ledger simply has no such stat, so it reads `none`.
ALLOC_STAT=""
derive_allocation() {
  if [ ! -x "$LEDGER" ]; then
    ALLOC_STAT="none"
    return 0
  fi
  da_rc=0
  da_out=$("$LEDGER" stats 2>/dev/null) || da_rc=$?
  if [ "$da_rc" != 0 ]; then
    printf '%s\n' "fleet-stats: could not read the allocation ledger stats (allocation-ledger exit $da_rc); allocation stat degraded to unknown" >&2
    ALLOC_STAT="unknown"
    return 0
  fi
  da_u=$(printf '%s\n' "$da_out" | awk -F "$TAB" '$1 == "units" { print $2; exit }')
  da_r=$(printf '%s\n' "$da_out" | awk -F "$TAB" '$1 == "rows" { print $2; exit }')
  da_b=$(printf '%s\n' "$da_out" | awk -F "$TAB" '$1 == "bytes" { print $2; exit }')
  da_ms=$(printf '%s\n' "$da_out" | awk -F "$TAB" '$1 == "derivation_ms" { print $2; exit }')
  for da_v in "$da_u" "$da_r" "$da_b" "$da_ms"; do
    case $da_v in
      "" | *[!0-9]*)
        echo "fleet-stats: the allocation ledger stats are malformed; allocation stat degraded to unknown" >&2
        ALLOC_STAT="unknown"
        return 0
        ;;
    esac
  done
  if [ "$da_u" = 0 ]; then
    ALLOC_STAT="none"
    return 0
  fi
  ALLOC_STAT="$da_u units, $da_r rows, $da_b B, derive ${da_ms}ms"
}

# derive_vendors — each vendor's hold state and ledger counts, read through
# scripts/quota-hold.sh's own `status` verb so this script still never resolves
# the fleet home. Sets VENDOR_VIEW to the rendered lines, or leaves it empty
# with VENDOR_STATE `none recorded`, `none` (no hold store installed), or
# `unknown` (a read failure).
VENDOR_VIEW=""
VENDOR_STATE=""
derive_vendors() {
  if [ ! -x "$QUOTA" ]; then
    VENDOR_STATE="none"
    return 0
  fi
  dv_rc=0
  dv_out=$("$QUOTA" status 2>/dev/null) || dv_rc=$?
  if [ "$dv_rc" != 0 ]; then
    printf '%s\n' "fleet-stats: could not read the vendor hold store (quota-hold status exit $dv_rc); vendor view degraded to unknown" >&2
    VENDOR_STATE="unknown"
    return 0
  fi
  dv_days=$(printf '%s\n' "$dv_out" | awk -F "$TAB" '$1 == "retention" { print $2; exit }')
  case $dv_days in "" | *[!0-9]*) dv_days="?" ;; esac
  dv_vendors=$(printf '%s\n' "$dv_out" | awk -F "$TAB" '$1 == "vendor" { print $2 }')
  if [ -z "$dv_vendors" ]; then
    VENDOR_STATE="none recorded"
    return 0
  fi
  for dv_v in $dv_vendors; do
    dv_line=$(printf '%s\n' "$dv_out" | awk -F "$TAB" -v v="$dv_v" '$1 == "vendor" && $2 == v { print; exit }')
    dv_state=$(printf '%s' "$dv_line" | cut -f 3)
    if [ "$dv_state" = held ]; then
      dv_since=$(printf '%s' "$dv_line" | cut -f 4)
      dv_reset=$(printf '%s' "$dv_line" | cut -f 5)
      dv_n=$(printf '%s' "$dv_line" | cut -f 6)
      dv_reason=$(printf '%s' "$dv_line" | cut -f 7)
      dv_units="$dv_n units"
      [ "$dv_n" != 1 ] || dv_units="1 unit"
      case $dv_reset in
        "" | - | *[!0-9]*) dv_when="no stated reset" ;;
        *) dv_when="reset $(utc_iso "$dv_reset")" ;;
      esac
      dv_head="held since $(utc_iso "$dv_since") ($dv_units), $dv_when; reason: $dv_reason"
    else
      dv_head="clear"
    fi
    dv_counts=$(printf '%s\n' "$dv_out" | awk -F "$TAB" -v v="$dv_v" '
      $1 == "count" && $2 == v { n = $4 + 0; s = s (s == "" ? "" : ", ") n " " $3 (n == 1 ? "" : "s") }
      END { print s }')
    VENDOR_VIEW="$VENDOR_VIEW    $(sanitize_printable "$dv_v" "?"): $(sanitize_printable "$dv_head" "?")
      over ${dv_days}d: $(sanitize_printable "$dv_counts" "?")
"
  done
}

# derive_claude_usage — the Claude reading through scripts/claude-frames.sh
# read, so the staleness rule stays that script's. Sets CLAUDE_USAGE, always
# prefixed `account-wide;`: `unknown (...)` when the helper is missing or its
# read fails, since a bare `none` would read as no usage.
CLAUDE_USAGE=""
derive_claude_usage() {
  if [ ! -x "$FRAMES" ]; then
    printf '%s\n' "fleet-stats: scripts/claude-frames.sh is missing or not executable; Claude usage degraded to unknown" >&2
    CLAUDE_USAGE="account-wide; unknown (the frame reader is missing)"
    return 0
  fi
  dc_rc=0
  dc_out=$("$FRAMES" read 2>/dev/null) || dc_rc=$?
  if [ "$dc_rc" != 0 ]; then
    printf '%s\n' "fleet-stats: claude-frames.sh read exited $dc_rc (run it to see why); Claude usage degraded to unknown" >&2
    CLAUDE_USAGE="account-wide; unknown (the frame reader failed, exit $dc_rc)"
    return 0
  fi
  case $(printf '%s\n' "$dc_out" | awk -F "$TAB" '$1 == "verdict" { print $2; exit }') in
    measured) ;;
    unmeasured)
      CLAUDE_USAGE="account-wide; unmeasured (no live rate-limit reading)"
      return 0
      ;;
    *)
      printf '%s\n' "fleet-stats: claude-frames.sh read gave no verdict; Claude usage degraded to unknown" >&2
      CLAUDE_USAGE="account-wide; unknown (the frame reader gave no verdict)"
      return 0
      ;;
  esac
  dc_text=""
  for dc_w in session weekly; do
    dc_line=$(printf '%s\n' "$dc_out" | awk -F "$TAB" -v w="$dc_w" '$1 == "window" && $2 == w { print; exit }')
    dc_pct=$(printf '%s' "$dc_line" | cut -f 3)
    dc_reset=$(printf '%s' "$dc_line" | cut -f 4)
    case $dc_reset in
      "" | - | *[!0-9]*) dc_part="$dc_w unmeasured" ;;
      *) dc_part="$dc_w $dc_pct% (resets $(utc_iso "$dc_reset"))" ;;
    esac
    dc_text="${dc_text:+$dc_text, }$dc_part"
  done
  CLAUDE_USAGE="account-wide; $dc_text"
}

# queue_count — the decision-queue length via fleet-attention.sh (composition,
# D-14). Three outcomes, kept distinct:
#   `deferred` — a healthy exit-0 with EMPTY stdout: a backend advertises
#                provides_attention_surface (PLANWRIGHT_ATTENTION_SURFACE_PROVIDED
#                / --surface-provided), so planwright suppresses its own decision
#                queue and defers to that backend. This is NOT a read failure, so
#                it must not wear the `?` token. (The producer overloads exit-0 +
#                empty to mean deferral, forcing this inference; a durable
#                producer-side signal is tracked as a follow-up observation.)
#   `?`        — a genuine read failure: $ATTN missing/not executable, a non-zero
#                exit, or non-numeric/garbage output. Never a wrong number.
#   <n>        — the actual count (exit 0 with a numeric line).
queue_count() {
  if [ ! -x "$ATTN" ]; then
    printf '?'
    return 0
  fi
  qc_rc=0
  qc_n=$("$ATTN" queue --count 2>/dev/null) || qc_rc=$?
  if [ "$qc_rc" != 0 ]; then
    printf '?'
    return 0
  fi
  # Exit 0 from here: empty stdout is the deferred-to-backend signal; a numeric
  # line is the real count; anything else is malformed output (a read failure).
  case $qc_n in
    "") printf 'deferred' ;;
    *[!0-9]*) printf '?' ;;
    *) printf '%s' "$qc_n" ;;
  esac
}

# waiting_field — the operator queue's native indicator (tower-comms D-17,
# REQ-C1.9): the top item's kind plus one total, or nothing at all.
#
# Fed by `tower-queue.sh counts`, which is a lock-free best-effort read and
# resolves the fleet home itself, so this script still resolves none (the
# no-new-file floor above). The sibling is located beside this script and
# nowhere else: Claude Code invokes this render unattended on its own
# schedule, and an environment variable naming an executable on that path
# would be a subprocess the operator never chose and never sees.
#
# WHAT IT PRINTS, and why a zero is not among the answers on a bad read:
#   ""            — no live tower presence, or the sibling is not installed.
#                   Nothing is reading the queue, so there is nothing to say
#                   about it, and a field saying so would be noise.
#   `waiting none` — a genuine empty queue. A real zero, said as a word.
#   `waiting ?`   — the one unreadable marker, for all three degradations
#                   REQ-C1.9 names: a store that will not read (absent,
#                   unreadable, or a sibling that failed), a torn or malformed
#                   line in it, or a top kind outside the closed set. Never a
#                   blank and never a zero, because a zero reads as "nothing
#                   waiting" and that is the one thing a broken read cannot
#                   claim.
#   `waiting <kind> <n>` — the top item's kind and the ranked-kind total.
waiting_field() {
  [ -x "$TOWER_QUEUE" ] || return 0
  wf_rc=0
  wf_raw=$("$TOWER_QUEUE" counts 2>/dev/null) || wf_rc=$?

  # Every value is read out before any of them is compared, and each is then
  # asserted present: a missing row must not coerce to an empty string that
  # then compares equal to something, which is how a guard ends up passing
  # because its measurement went missing rather than because it held.
  wf_presence=$(printf '%s\n' "$wf_raw" | awk -F "$TAB" '$1 == "presence" { print $2; exit }')
  wf_store=$(printf '%s\n' "$wf_raw" | awk -F "$TAB" '$1 == "store" { print $2; exit }')
  wf_top=$(printf '%s\n' "$wf_raw" | awk -F "$TAB" '$1 == "top" { print $2; exit }')
  wf_total=$(printf '%s\n' "$wf_raw" | awk -F "$TAB" '$1 == "total" { print $2; exit }')
  wf_bad=$(printf '%s\n' "$wf_raw" | awk -F "$TAB" '$1 == "malformed" { print $2; exit }')

  # The presence gate is read first and on its own: with nothing live there is
  # no field at all, not even the marker. The sibling emits that row before it
  # reads the store, so a store that will not read still carries it and still
  # reaches the operator as the marker. It cannot carry it when the FLEET HOME
  # itself is unresolvable — the sibling needs the home to answer the presence
  # question at all — and that case is silence, which is the honest answer: no
  # fleet home is no fleet. No row for any other reason (an older sibling) is
  # silence too; a field gated on a signal nobody sent is a field making
  # something up.
  [ "$wf_presence" = live ] || return 0

  # Past the gate, anything that is not a clean reading is the marker: a
  # non-zero exit from the sibling, a row it did not manage to print, a count
  # that is not a number, a torn line it counted, or a store it could not find.
  if [ "$wf_rc" != 0 ]; then
    printf 'waiting ?'
    return 0
  fi
  if [ -z "$wf_store" ] || [ -z "$wf_top" ] || [ -z "$wf_total" ] || [ -z "$wf_bad" ]; then
    printf 'waiting ?'
    return 0
  fi
  case "$wf_total$wf_bad" in
    *[!0-9]*)
      printf 'waiting ?'
      return 0
      ;;
  esac
  if [ "$wf_store" != present ] || [ "$wf_bad" -gt 0 ]; then
    printf 'waiting ?'
    return 0
  fi
  case $wf_top in
    question | approval | request | settled-by-default | decided-by-mission-control | news) ;;
    -)
      # The closed set's own "nothing ranked": legitimate only with an empty
      # queue. A total above zero with no top item is a reading that
      # contradicts itself, so it degrades rather than rounding to none.
      if [ "$wf_total" -eq 0 ]; then
        printf 'waiting none'
      else
        printf 'waiting ?'
      fi
      return 0
      ;;
    *)
      printf 'waiting ?'
      return 0
      ;;
  esac
  [ "$wf_total" -ne 0 ] || {
    printf 'waiting ?'
    return 0
  }
  printf 'waiting %s %s' "$(sanitize_printable "$wf_top" "?")" "$(sanitize_printable "$wf_total" "?")"
}

cmd="${1:-}"
if [ -z "$cmd" ]; then
  echo "usage: fleet-stats.sh render | line | audit [--mechanism <m>] [--since <epoch>] [--until <epoch>]" >&2
  exit 2
fi
shift || true

case $cmd in
  render)
    [ "$#" -eq 0 ] || {
      echo "usage: fleet-stats.sh render" >&2
      exit 2
    }
    derive_from_audit
    derive_throttle
    derive_allocation
    derive_vendors
    derive_claude_usage
    s_cleanup=$(sanitize_printable "$LAST_CLEANUP" "?")
    s_trips=$(sanitize_printable "$WATCHDOG_TRIPS" "?")
    s_throttle=$(sanitize_printable "$THROTTLE_STATE" "?")
    s_alloc=$(sanitize_printable "$ALLOC_STAT" "?")
    printf 'fleet stats (derived on demand; no stored stats file)\n'
    printf '  last cleanup:   %s\n' "$s_cleanup"
    printf '  watchdog trips: %s\n' "$s_trips"
    printf '  throttle:       %s\n' "$s_throttle"
    printf '  allocation:     %s\n' "$s_alloc"
    if [ -n "$VENDOR_VIEW" ]; then
      printf '  vendors:\n%s' "$VENDOR_VIEW"
    else
      printf '  vendors:        %s\n' "$VENDOR_STATE"
    fi
    printf '  Claude usage:   %s\n' "$(sanitize_printable "$CLAUDE_USAGE" "?")"
    exit 0
    ;;

  line)
    [ "$#" -eq 0 ] || {
      echo "usage: fleet-stats.sh line" >&2
      exit 2
    }
    derive_from_audit
    derive_throttle
    q=$(queue_count)
    # Compact fields: the cleanup DATE (or none/?), the trip count, an
    # engaged/idle throttle flag, and the queue depth — all on one control-free
    # line safe for a statusLine.
    case $LAST_CLEANUP in
      never) c=none ;;
      unknown) c='?' ;;
      *) c=${LAST_CLEANUP%%T*} ;;
    esac
    case $THROTTLE_STATE in
      idle) th=idle ;;
      unknown) th='?' ;;
      *) th=engaged ;;
    esac
    s_c=$(sanitize_printable "$c" "?")
    s_trips=$(sanitize_printable "$WATCHDOG_TRIPS" "?")
    s_th=$(sanitize_printable "$th" "?")
    s_q=$(sanitize_printable "$q" "?")
    # The compact line carries only the derivation LATENCY: that is the growth
    # signal an operator watches, and a statusLine has no room for the rest.
    derive_allocation
    case $ALLOC_STAT in
      none) al=none ;;
      unknown) al='?' ;;
      *) al="${ALLOC_STAT##*derive }" ;;
    esac
    s_al=$(sanitize_printable "$al" "?")
    # The operator queue's own field, appended rather than folded into `queue`:
    # that one is the worker decision queue, and REQ-C1.9 names `waiting`
    # precisely so the two never read as one number. Absent when no tower is
    # live, which is why it is a trailing segment and not a column.
    w=$(waiting_field)
    printf 'planwright | cleanup %s | trips %s | throttle %s | queue %s | alloc %s%s\n' \
      "$s_c" "$s_trips" "$s_th" "$s_q" "$s_al" "${w:+ | $w}"
    exit 0
    ;;

  audit)
    if [ ! -x "$AUDIT" ]; then
      printf '%s\n' "fleet-stats: audit helper '$AUDIT' is missing or not executable" >&2
      exit 2
    fi
    # Pass every flag straight through to fleet-audit.sh query — it owns the
    # --mechanism / --since / --until contract AND their validation (a malformed
    # bound is refused there with its own exit, propagated here). Capturing the
    # output lets us reformat only a clean, complete result set.
    ar_rc=0
    ar_raw=$("$AUDIT" query "$@") || ar_rc=$?
    if [ "$ar_rc" != 0 ]; then
      exit "$ar_rc"
    fi
    # Reformat each 6-field row as a legible line. NF != 6 rows are skipped
    # (fleet-audit query already warned about and re-sanitized them); the fields
    # it emits are printable ASCII, so no further sanitize is needed here.
    printf '%s\n' "$ar_raw" | awk -F "$TAB" '
      NF == 6 { printf "%s  %s/%s  %s :: %s\n", $2, $3, $4, $5, $6 }'
    exit 0
    ;;

  *)
    printf '%s\n' "fleet-stats: unknown command '$(sanitize_printable "$cmd" "(unprintable command)")' (render|line|audit)" >&2
    exit 2
    ;;
esac
