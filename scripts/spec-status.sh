#!/bin/sh
# spec-status.sh — the derived status render: the derivation engine
# (orchestrate-state.sh) surfaced as the canonical human execution-status read
# surface (invariant-tasks Task 3; D-3, D-4, D-6, D-12; REQ-B1.1–REQ-B1.6,
# REQ-C1.8, REQ-C1.9).
#
# For a named spec bundle it prints per-task execution status and the bundle's
# effective status (Active/Done), derived on demand from git/PR evidence via
# the engine — never committed, never mirrored to a remote (D-6). The render's
# text is a human-facing view with no stability promise; machine consumers read
# the engine's tagged stream directly.
#
# Behavior, by the bundle's stored header (requirements.md, the authoritative
# Status home) and declared Format-version (read from tasks.md, the file whose
# shape the version keys):
#
#   Draft / Retired / Superseded   the stored state is rendered with no
#                                  execution claim (REQ-B1.6) — the derivation
#                                  is not computed.
#   Ready                          per-task states plus the DERIVED bundle
#                                  status: Done when every task in the Done
#                                  universe derives completed and no live
#                                  Awaiting-input bullet remains; Active when
#                                  any progress exists with work remaining;
#                                  Ready otherwise. The determination is the
#                                  sync writer's STATUS_AWK semantics
#                                  (tasks-pr-sync.sh, kickoff-lifecycle Task 6)
#                                  ported here and re-sourced: parked-ness
#                                  comes from v2 reference bullets (or v1
#                                  section membership), not committed placement
#                                  (D-6). A zero-task bundle reports it has no
#                                  tasks and never derives Done (REQ-B1.6).
#   Active / Done (v1-only)        stored v1 values are rendered as stored,
#                                  with the per-task table; no derived bundle
#                                  claim (REQ-B1.6 computes derived bundle
#                                  status only for stored-Ready bundles). On a
#                                  v2 bundle these values violate the
#                                  restricted vocabulary and fail closed.
#
# Reference-bullet authority (REQ-B1.4, D-3): on a v2 bundle a live bullet
# whose bolded lead is `**Task <id>**` under ## Awaiting input / ## Deferred /
# ## Out of scope parks its task — the task renders awaiting-input / deferred /
# out-of-scope regardless of git evidence. The parse is the shared grammar lib's
# (scripts/spec-parse.sh, REQ-B1.4, REQ-C1.1), so column-0 fences are
# illustration and section headings are matched CRLF-tolerantly: a fenced mock
# bullet parks nothing, and a CRLF checkout cannot hide a live park (REQ-C1.3). A bullet on a task whose evidence
# derives completed is flagged as a stale-bullet anomaly. Awaiting-input-parked
# tasks block derived Done; Deferred / Out-of-scope-parked tasks are excluded
# from the Done universe rather than blocking it (D-4). Bullet task ids are
# validated against the task-id grammar before any use; a violating id is
# rejected with a sanitized warning (REQ-C1.9).
#
# A task whose own branch only parks it (the engine's `parked` state) renders
# `parked` with a note giving the reason, and counts as pending, not as progress.
# A parking this tasks.md states itself renders instead of both; withheld
# evidence replaces the row alone, and the note stays.
#
# Failure modes (REQ-B1.5, REQ-C1.8 — fail closed, distinct exits):
#   exit 0   rendered (including the stored-state-only and no-tasks reports)
#   exit 2   fail-closed input error: usage, missing/unreadable spec files, a
#            missing or unparseable Format-version: or Status: declaration
#            (never falling open to a version's rules; unparseable includes a
#            DUPLICATE in-header declaration of either load-bearing key,
#            REQ-A1.2), an unrecognized stored status, a parked map the shared
#            grammar lib refused (a NUL byte, or end-of-file inside an open
#            column-0 fence), a missing or unreadable scripts/spec-parse.sh
#            (broken install), or an engine failure
#   exit 3   transient evidence failure: the remote is configured but the gh
#            query failed (the engine's `degraded` record — its documented
#            failure signal). Partial evidence is NOT presented as status; the
#            locally-determinable facts (the stored header, reference-bullet
#            parked state) are reported, marked as the only facts available.
#            On a version 3 bundle whose tasks name repositories the failure
#            is per repository (REQ-B1.7, REQ-F1.6): the failing repository is
#            named, the tasks it withholds render as withheld, every other
#            task renders normally, and no derived bundle status is claimed.
#            No remote configured is NOT this mode: it is the first-class
#            evidence-fallback path and renders fully with exit 0 (REQ-B1.2).
#
# Per-task repositories (REQ-F1.4, REQ-F1.5): every task naming a repository
# shows its alias; one whose field does not resolve renders
# repository-unresolved with the reason, and keeps the bundle from Done.
#
# Echo discipline (REQ-C1.9): every echoed value that originates in spec files
# or the evidence stream — header values, bullet text, engine-stream fields,
# remote-derived text — is routed through sanitize_printable before it reaches
# the terminal.
#
# Usage: spec-status.sh <spec-dir>
#
# Portable POSIX sh + awk; bash 3.2 / BSD tooling. No eval; all parsed content
# is treated as data. Pathname expansion is disabled (set -f): parsed spec text
# must never be filename-expanded against the run directory.
set -uf

# Pin the C locale: bracket-range validations are collation-dependent and would
# otherwise admit non-ASCII under a UTF-8 locale.
LC_ALL=C
export LC_ALL
unset CDPATH

TAB=$(printf '\t')

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "spec-status.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

# The shared spec-parse grammar lib (format-grammar D-3, D-4; REQ-B1.3,
# REQ-B1.4): the header-declaration and parked-map parses below come from it,
# so this render cannot re-diverge from its three sibling v2 parsers. Fail
# closed when it cannot be sourced (REQ-B1.6a) — a bare POSIX `.` of a missing
# file would continue fail-open into a private-copy-less parse.
spec_parse_sh="$script_dir/spec-parse.sh"
if [ ! -f "$spec_parse_sh" ] || [ ! -r "$spec_parse_sh" ]; then
  printf '%s\n' "spec-status: spec-parse.sh missing or unreadable: $(sanitize_printable "$spec_parse_sh")" >&2
  exit 2
fi
# shellcheck source=scripts/spec-parse.sh
. "$spec_parse_sh" || exit 2

spec_dir="${1:-}"
if [ -z "$spec_dir" ]; then
  echo "usage: spec-status.sh <spec-dir>" >&2
  exit 2
fi
if [ ! -d "$spec_dir" ]; then
  printf '%s\n' "spec-status: no such spec dir: $spec_dir" >&2
  exit 2
fi
tasks_md="$spec_dir/tasks.md"
req_md="$spec_dir/requirements.md"
for f in "$tasks_md" "$req_md"; do
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    printf '%s\n' "spec-status: missing or unreadable $f" >&2
    exit 2
  fi
done

# The spec id is the bundle directory name; validate it against the anchored
# identifier grammar before it is echoed or reaches the engine (REQ-C1.9).
spec_id=$(basename "$spec_dir")
case "$spec_id" in
  '' | *[!a-z0-9-]* | [!a-z0-9]*)
    printf '%s\n' "spec-status: invalid spec id '$(sanitize_printable "$spec_id")'" >&2
    exit 2
    ;;
  flight)
    printf '%s\n' "spec-status: reserved spec id 'flight' (the flight branch segment, tower-front-door D-11)" >&2
    exit 2
    ;;
esac

# --- Format-version (REQ-C1.8): missing or unparseable fails closed. -------
# The declaration comes from the shared lib's header-block-scoped parse
# (REQ-B1.3, REQ-A1.3): only the header block counts, so a column-0 body
# literal is inert and can no longer mask a MISSING declaration, and a
# DUPLICATE in-header declaration is unparseable rather than won by position
# (REQ-A1.2, D-6). The lib's non-zero exit is checked (REQ-B1.6f) — an
# unchecked capture would read the refusal as an absent declaration. The value
# must be a known version; no fallback to either version's rules on a bad one.
if ! fv=$(spec_parse_header_value "$tasks_md" Format-version); then
  printf '%s\n' "spec-status: unparseable Format-version: declaration in $tasks_md (fail closed)" >&2
  exit 2
fi
if [ -z "$fv" ]; then
  printf '%s\n' "spec-status: $tasks_md has no Format-version: line; refusing to guess the format (fail closed)" >&2
  exit 2
fi
# Keyed on the rule arm (version 3 takes the v2 arm), never the raw value.
fv_arm=$(spec_parse_format_arm "$fv") || {
  printf '%s\n' "spec-status: unparseable or undefined Format-version: '$(sanitize_printable "$fv")' in $tasks_md (fail closed)" >&2
  exit 2
}

# --- Stored status (requirements.md, the authoritative home). --------------
# Same lib parse, same fail-closed posture on a duplicate in-header
# declaration: the stored status drives the whole render's mode selection, so a
# contradictory duplicate has no honest winner to pick (REQ-A1.2, D-6).
if ! stored=$(spec_parse_header_value "$req_md" Status); then
  printf '%s\n' "spec-status: unparseable Status: declaration in $req_md (fail closed)" >&2
  exit 2
fi
case "$stored" in
  Draft | Ready | Active | Done | Retired | Superseded) ;;
  '')
    printf '%s\n' "spec-status: $req_md has no Status: header" >&2
    exit 2
    ;;
  *)
    printf '%s\n' "spec-status: unrecognized stored status '$(sanitize_printable "$stored")' in $req_md" >&2
    exit 2
    ;;
esac
# v2 restricts the stored vocabulary to the human-gated states (REQ-A1.3);
# a stored Active/Done on a v2 bundle is malformed input, not a render mode.
if [ "$fv_arm" = 2 ]; then
  case "$stored" in
    Active | Done)
      printf '%s\n' "spec-status: stored status '$stored' is not a v2 stored state (Active/Done are derived; REQ-A1.3)" >&2
      exit 2
      ;;
  esac
fi

printf 'spec: %s\n' "$spec_id"
printf 'format-version: %s\n' "$fv"

# --- Stored-status gating (REQ-B1.6). ---------------------------------------
# Draft / Retired / Superseded render their stored state with no execution
# claim; the derivation is not computed for them.
case "$stored" in
  Draft | Retired | Superseded)
    printf 'stored status: %s (no execution claim; the stored state is the whole report)\n' "$stored"
    exit 0
    ;;
esac
printf 'stored status: %s\n' "$stored"

# --- Task inventory. ---------------------------------------------------------
# Count the task blocks the derivation would read. A zero-task bundle has
# nothing to derive: report it and never derive Done (REQ-B1.6).
task_count=$(awk '/^### Task [0-9]/ && $3 ~ /^[0-9]+(\.[0-9]+)?$/ { n++ } END { print n + 0 }' "$tasks_md")
if [ "$task_count" -eq 0 ]; then
  echo 'no tasks: the bundle defines no task blocks'
  printf 'bundle status: %s (stored; no tasks — never derives Done)\n' "$stored"
  exit 0
fi

# --- Parked-state map (REQ-B1.4, D-3). ---------------------------------------
# v2: the shared lib's parked-map parse (REQ-B1.4, REQ-C1.1) — reference
# bullets under the three human-payload sections, bolded lead exactly
# `**Task <token>**`, column-0 fences treated as illustration
# (doctrine/spec-format.md, *Fenced illustration*) and section headings matched
# CRLF-tolerantly, so a fenced mock bullet parks nothing and a
# CRLF checkout can no longer hide a live Awaiting-input park (REQ-C1.3, the
# defect this re-point fixes). A grammar-violating token is rejected (surfaced,
# never used) and the first record per task wins here (cross-section
# exclusivity is the validator's error to raise).
#
# v1 parking is a different grammar — a task BLOCK sitting in a human-payload
# section, matching the sync writer's STATUS_AWK — so it stays local, emitted
# in the lib's record shape so every reader below is version-agnostic:
#   ref<TAB><id><TAB><class><TAB><line><TAB><payload>
#   refbad<TAB><raw-token><TAB><class><TAB><line>
if [ "$fv_arm" = 2 ]; then
  parked_map=$(spec_parse_parked_map "$tasks_md") || {
    # Fail closed: an unreadable or malformed parked map would silently drop
    # an Awaiting-input park and let the bundle derive Done (REQ-B1.6's
    # inverse). The lib has already named the reason on stderr.
    printf '%s\n' "spec-status: could not derive the parked-state map from $tasks_md" >&2
    exit 2
  }
else
  parked_map=$(awk '
    function classof(sec) {
      if (sec == "Awaiting input") return "awaiting-input"
      if (sec == "Deferred") return "deferred"
      if (sec == "Out of scope") return "out-of-scope"
      return ""
    }
    { sub(/\r$/, "") }
    /^## / { sec = substr($0, 4); sub(/[ \t]+$/, "", sec); next }
    /^### Task [0-9]/ && $3 ~ /^[0-9]+(\.[0-9]+)?$/ && classof(sec) != "" {
      printf "ref\t%s\t%s\t%d\t\n", $3, classof(sec), NR
    }
  ' "$tasks_md") || {
    printf '%s\n' "spec-status: could not derive the parked-state map from $tasks_md" >&2
    exit 2
  }
fi

# parked_refs — the map's `ref` records, first record per task id. The lib
# emits every reference bullet in file order without de-duplicating (the
# validator needs both bullets of a twice-parked task); this render wants one
# row per task, and first-wins is the rule it already applied.
parked_refs() {
  printf '%s\n' "$parked_map" \
    | awk -F"$TAB" '$1 == "ref" && !($2 in seen) { seen[$2] = 1; print }'
}

parked_class_of() {
  printf '%s\n' "$parked_map" \
    | awk -F"$TAB" -v i="$1" '$1 == "ref" && ($2 "") == (i "") { print $3; exit }'
}
parked_payload_of() {
  printf '%s\n' "$parked_map" \
    | awk -F"$TAB" -v i="$1" '$1 == "ref" && ($2 "") == (i "") { print $5; exit }'
}

# Surface rejected bullet tokens before any derivation output (REQ-C1.9): the
# lib emits them raw, so sanitizing here is this caller's output-site job
# (REQ-B1.6c).
printf '%s\n' "$parked_map" | while IFS="$TAB" read -r tag raw _; do
  [ "$tag" = refbad ] || continue
  printf 'warning: reference bullet rejected — task id %s violates the task-id grammar\n' \
    "'$(sanitize_printable "$raw")'"
done

# --- Run the derivation engine (D-6: one derivation, one place). -------------
engine_err=$(mktemp "${TMPDIR:-/tmp}/spec-status-err.XXXXXX") || {
  printf '%s\n' "spec-status: cannot create a temp file under ${TMPDIR:-/tmp}" >&2
  exit 2
}
trap 'rm -f "$engine_err"' EXIT
engine_out=$("$script_dir/orchestrate-state.sh" "$spec_dir" 2>"$engine_err")
engine_rc=$?
if [ "$engine_rc" -ne 0 ]; then
  err=$(cat "$engine_err" 2>/dev/null)
  rm -f "$engine_err"
  printf '%s\n' "spec-status: derivation engine failed: $(sanitize_printable "$err" '(no diagnostic)')" >&2
  exit 2
fi
rm -f "$engine_err"

# --- Transient evidence failure (REQ-B1.5): fail closed, local facts only. ---
# The engine's `degraded` record is its documented transient-failure signal (a
# configured remote whose gh query failed). Evidence-derived states are NOT
# rendered; the locally-determinable facts — the stored header and the parked
# map, neither of which needs the remote — are reported as the only facts
# available. No remote configured never reaches here (the engine skips the
# probe silently in that first-class mode).
# Detect the record by its tag (the engine's documented consumption model:
# "consumers switch on column 1"), never by the message text — an empty
# message field must not fall open into a full render.
# A per-repository record (column 2 `repository`) fails only the tasks the
# engine withholds; it is reported below, before the per-task render.
degraded=0
if printf '%s\n' "$engine_out" | awk -F"$TAB" '$1 == "degraded" && $2 != "repository" { found = 1 } END { exit !found }'; then
  degraded=1
fi
if [ "$degraded" -eq 1 ]; then
  degraded_msg=$(printf '%s\n' "$engine_out" \
    | awk -F"$TAB" '$1 == "degraded" && $2 != "repository" { print $3; exit }')
  printf 'spec-status: transient evidence failure — %s\n' \
    "$(sanitize_printable "$degraded_msg" '(no diagnostic from the engine)')"
  echo 'evidence-derived status is unavailable; the facts below are locally determinable and are the only facts available:'
  parked_refs | while IFS="$TAB" read -r _ id class _ payload; do
    [ -n "$id" ] || continue
    printf 'parked: task %s %s — %s\n' "$id" "$class" \
      "$(sanitize_printable "$payload" '(no payload)')"
  done
  exit 3
fi

# repo_name <label> — a repository as the render names it.
repo_name() {
  if [ "$1" = - ]; then
    printf 'the work repository'
  else
    printf 'repository %s' "$(sanitize_printable "$1" '(unprintable)')"
  fi
}
repo_failed=0
while IFS="$TAB" read -r tag kind label msg; do
  [ "$tag" = degraded ] && [ "$kind" = repository ] || continue
  repo_failed=1
  printf 'spec-status: transient evidence failure in %s — %s\n' "$(repo_name "$label")" \
    "$(sanitize_printable "$msg" '(no diagnostic from the engine)')"
done <<EOF
$engine_out
EOF
[ "$repo_failed" -eq 0 ] \
  || echo 'evidence from a failed repository is not presented as status; its tasks and their direct dependents render as withheld'
# Only a bundle naming repositories carries per-task records; a bundle without
# them skips the per-task lookups.
per_task_out=0
if printf '%s\n' "$engine_out" | awk -F"$TAB" '$1 == "repository" || $1 == "repository-unresolved" || $1 == "withheld" { f = 1 } END { exit !f }'; then
  per_task_out=1
fi
record_for() {
  [ "$per_task_out" -eq 1 ] || return 0
  printf '%s\n' "$engine_out" \
    | awk -F"$TAB" -v t="$1" -v i="$2" '$1 == t && ($2 "") == (i "") { s = $3; for (k = 4; k <= NF; k++) s = s "\t" $k; print s; exit }'
}

# --- Per-task render. ---------------------------------------------------------
# Engine task records, in file order, with reference-bullet authority applied
# (REQ-B1.4): a parked task renders its parked class regardless of evidence; a
# parked task whose evidence derives completed is flagged as a stale-bullet
# anomaly. The engine's completion records dress completed tasks with the PR
# number and merge date (REQ-B1.1). Classification tallies feed the bundle
# determination below (the STATUS_AWK port): awaiting-input-parked counts as
# pending, deferred/out-of-scope-parked leaves the Done universe, everything
# else counts by its derived state (D-4).
completion_for() {
  printf '%s\n' "$engine_out" \
    | awk -F"$TAB" -v i="$1" '$1 == "completion" && ($2 "") == (i "") { print $3 "\t" $4; exit }'
}

fwd=0
inp=0
comp=0
await=0
anomalies=""
tasks_seen=0
while IFS="$TAB" read -r tag id state ev; do
  [ "$tag" = task ] || continue
  tasks_seen=$((tasks_seen + 1))
  where=""
  unres=$(record_for repository-unresolved "$id")
  alias=$(record_for repository "$id")
  if [ -n "$unres" ]; then
    where=" · repository $(sanitize_printable "${unres%%"$TAB"*}" '(empty)'): $(sanitize_printable "${unres#*"$TAB"}" '(no reason given)')"
  elif [ -n "$alias" ]; then
    where=" · repository $(sanitize_printable "$alias" '(unprintable)')"
  fi
  class=$(parked_class_of "$id")
  if [ -n "$class" ]; then
    case "$class" in
      awaiting-input) await=$((await + 1)) ;;
      # Deferred / out-of-scope leave the Done universe, except that the
      # bundle never derives Done while any task is repository-unresolved.
      *) [ "$state" != repository-unresolved ] || fwd=$((fwd + 1)) ;;
    esac
    payload=$(parked_payload_of "$id")
    if [ -n "$payload" ]; then
      printf 'task %s %s (bullet: %s)%s\n' "$id" "$class" "$(sanitize_printable "$payload")" "$where"
    else
      printf 'task %s %s (parked)%s\n' "$id" "$class" "$where"
    fi
    if [ "$state" = completed ]; then
      anomalies="${anomalies}anomaly: task $id is parked by a live $class bullet but its evidence derives completed (stale bullet)
"
    fi
    continue
  fi
  held=$(record_for withheld "$id")
  if [ -n "$held" ]; then
    fwd=$((fwd + 1))
    if [ "${held%%"$TAB"*}" = own ]; then
      printf 'task %s withheld (evidence unavailable: %s failed)%s\n' "$id" "$(repo_name "${held#*"$TAB"}")" "$where"
    else
      printf 'task %s withheld (a direct dependency'"'"'s %s failed)%s\n' "$id" "$(repo_name "${held#*"$TAB"}")" "$where"
    fi
    continue
  fi
  case "$state" in
    completed) comp=$((comp + 1)) ;;
    in-progress) inp=$((inp + 1)) ;;
    *) fwd=$((fwd + 1)) ;;
  esac
  detail=$(sanitize_printable "$state")
  cinfo=$(completion_for "$id")
  if [ -n "$cinfo" ]; then
    c_pr=${cinfo%%"$TAB"*}
    c_date=${cinfo#*"$TAB"}
    if [ -n "$c_pr" ] && [ -n "$c_date" ]; then
      detail="$detail · PR #$(sanitize_printable "$c_pr") merged $(sanitize_printable "$c_date")"
    elif [ -n "$c_date" ]; then
      detail="$detail · merged $(sanitize_printable "$c_date")"
    fi
  fi
  printf 'task %s %s (%s)%s\n' "$id" "$detail" "$(sanitize_printable "$ev")" "$where"
done <<EOF
$engine_out
EOF

[ -n "$anomalies" ] && printf '%s' "$anomalies"

# A reference bullet naming no existing task parks nothing (the validator
# raises the error, REQ-C1.5); surface it so the bullet is not silently inert.
parked_refs | while IFS="$TAB" read -r _ id class _ _; do
  [ -n "$id" ] || continue
  if ! printf '%s\n' "$engine_out" \
    | awk -F"$TAB" -v i="$id" '$1 == "task" && ($2 "") == (i "") { found = 1 } END { exit !found }'; then
    printf 'warning: a %s reference bullet names task %s, which does not exist\n' \
      "$class" "$id"
  fi
done

# Non-task engine records are surfaced as notes, every field treated as data
# (REQ-C1.9: a hostile trailer value or a malformed Dependencies line rides
# this stream).
printf '%s\n' "$engine_out" | while IFS="$TAB" read -r tag id msg line why; do
  case "$tag" in
    contradiction)
      printf 'note: task %s — %s\n' "$(sanitize_printable "$id")" "$(sanitize_printable "$msg")"
      ;;
    refused)
      printf 'note: refused %s value %s\n' "$(sanitize_printable "$id")" \
        "'$(sanitize_printable "$msg" '(unprintable)')'"
      ;;
    malformed-deps)
      printf 'note: task %s has a malformed Dependencies line: %s\n' \
        "$(sanitize_printable "$id")" "'$(sanitize_printable "$msg" '(unprintable)')'"
      ;;
    dep-hold)
      # An unreadable line has its malformed-deps note already, and a task
      # this tasks.md parks has its own row above.
      if [ "$line" = - ]; then line=""; else line=" at tasks.md:$line"; fi
      [ "$msg" = unreadable ] || [ -n "$(parked_class_of "$id")" ] || printf 'note: task %s is held%s: %s\n' \
        "$(sanitize_printable "$id")" "$(sanitize_printable "$line")" "$(sanitize_printable "$why" '(unprintable)')"
      ;;
  esac
done

# --- Bundle effective status. -------------------------------------------------
# Derived only for stored-Ready bundles (REQ-B1.6). The determination is the
# STATUS_AWK port (tasks-pr-sync.sh): Done when nothing is pending (no
# forward/in-progress work and no awaiting-input-parked task — a live
# Awaiting-input bullet blocks Done, D-4), Active when any progress exists,
# Ready otherwise. Stored v1 Active/Done render as stored: the reconcile owns
# those committed values, and a second derived claim here would be a second
# writer's opinion.
if [ "$repo_failed" -eq 1 ]; then
  printf 'bundle status: not derived (an evidence fetch failed; see above)\n'
  exit 3
fi
if [ "$stored" = Ready ]; then
  pending=0
  if [ "$fwd" -gt 0 ] || [ "$inp" -gt 0 ] || [ "$await" -gt 0 ]; then
    pending=1
  fi
  progress=0
  if [ "$inp" -gt 0 ] || [ "$comp" -gt 0 ]; then
    progress=1
  fi
  if [ "$pending" -eq 0 ] && [ "$tasks_seen" -gt 0 ]; then
    bundle=Done
  elif [ "$progress" -eq 1 ]; then
    bundle=Active
  else
    bundle=Ready
  fi
  printf 'bundle status: %s (derived)\n' "$bundle"
fi

exit 0
