#!/bin/sh
# orchestrate-select.sh — pick the next ready unit for /orchestrate,
# critical-path-first (Task 13, REQ-F1.2, D-7, D-8), and emit the critical path
# for the comprehension graph view (Task 7 of specs/spec-comprehension, D-6).
#
# A ready task is one the LIVE DERIVATION reports neither completed nor
# in-progress, whose every dependency the derivation reports completed, and
# that is a candidate under the bundle's declared format version
# (invariant-tasks Task 5, D-8, REQ-C1.2): on a v1 bundle a candidate sits in
# `## Forward plan`; on a v2 bundle (no placement sections) a candidate is any
# task NOT parked by a live reference bullet (`- **Task <id>**` under ##
# Awaiting input / ## Deferred / ## Out of scope — bullet task ids are
# grammar-validated before use, REQ-C1.9); a version 3 bundle takes the v2
# candidacy. Among ready tasks the selector prefers the head of the
# effort-weighted longest dependent chain — the unit that unblocks the most
# downstream remaining work — and breaks ties FIFO, by first appearance in
# tasks.md. This turns REQ-F1.2's critical-path-first rule into a
# deterministic, testable computation instead of a hand-asserted one (the
# 2026-06-10 observation).
#
# Live truth, not the committed snapshot (orchestration-concurrency Task 5, D-3,
# REQ-B1.2). Completed / in-progress state is read from the derivation engine
# (scripts/orchestrate-state.sh — git + trailer + marker + gh evidence), NOT from
# tasks.md section placement, so a task that is already in-flight or completed
# (by evidence the committed snapshot has not yet been reconciled to) is never
# re-dispatched. The dependency GRAPH is still parsed from tasks.md here, for
# the critical path, and readiness is recomputed locally over it and the
# engine's completed-set. The Status annotation is advisory and is NOT
# consulted.
#
# Dependency-line parsing: the `**Dependencies:**` bullet, wrapped lines
# included, goes through the shared grammar lib (scripts/spec-parse.sh,
# spec_parse_dep_refs, which states the grammar; format-grammar Task 8,
# REQ-B1.5), so this graph, the engine's and the bundle reader's come from one
# tokenizer.
#
# Held tasks. A task is never selected while its own Awaiting input entry is
# the only change on its branch, while its line names another plan's task that
# is not completed, or while the line cannot be read, names a task that does
# not exist, is missing, or is one of two (the engine's `dep-hold` records).
# Such an entry and what cannot be read are said on every run but one that a
# bundle-wide failed fetch stops (exit 3, below), unless this tasks.md itself
# keeps the task from being picked, and so is a task heading with no readable
# id; a wait on another plan, and a task held in progress by
# the branch of a pull request closed unmerged or by one merged into another
# branch, are said when nothing is ready. Each is one stderr line starting
# `orchestrate-select: held: ` and naming the plan's tasks.md, with the line
# in it when one is known. With --task, a line about another task is left out.
#
# Usage:
#   orchestrate-select.sh <spec-dir>
#       prints the selected ready task id on stdout (the default; for
#       /orchestrate dispatch).
#   orchestrate-select.sh --task <id> <spec-dir>
#       asks about that one task: prints its id when it is ready by the same
#       checks, else says on stderr why it is not, and never prints another.
#   orchestrate-select.sh --critical-path <spec-dir>
#       prints the effort-weighted longest-dependent chain — the structural
#       critical path — as ordered task ids, one per line. This is the single
#       source of truth the comprehension dependency-graph view reuses rather
#       than recomputing (D-6): it shares the same weight()/crit() longest-chain
#       logic the selector uses. Unlike selection, the chain spans the FULL task
#       DAG (every section): the terminal-task exclusion is a remaining-work
#       filter specific to dispatch, deliberately not applied to the structural
#       visualization. On a bundle with nothing completed the two coincide.
#
# Exit: 0 a unit/path was produced (on stdout); 1 (selection only) no ready
# unit this step, or the task --task names is not ready; 2 --task was given no
# task id, or one the plan does not have, or is not the leading argument; the
# tasks.md is missing, unreadable, NUL-laden, holds no task records, or has a
# missing, unparseable, or undefined `Format-version:` line (REQ-C1.8 — the
# candidacy rules cannot be known without a parsed
# version; both modes refuse rather than guess; unparseable includes a
# DUPLICATE in-header declaration, REQ-A1.2), or a parse the shared grammar
# lib refused — the parked map or the task graph, either of which fails closed
# on end-of-file inside an open column-0 fence — or a sourced helper is
# missing — echo-safety.sh or spec-parse.sh (broken install, both modes) —, or
# (selection only) the derivation engine is missing / not executable or its
# derivation fails (no git work tree, invalid spec id) — fail closed: a
# malformed file or unavailable live truth must not silently report "nothing";
# 3 (selection only, v2 and v3) transient evidence failure — the remote is
# configured but the evidence fetch failed (the engine's `degraded` record), so
# nothing is dispatched rather than selecting against partial evidence
# (REQ-B1.5). On a version 3 bundle whose tasks name repositories the failure
# is per task (REQ-B1.7, REQ-F1.6): a task the engine withholds (its own or a
# direct dependency's repository failed) is never selected, every other task
# selects normally, and exit 3 means no unit was ready while withheld work
# remained that is neither done, in flight nor parked (under --task: the named
# task is such work, or waits for another plan whose evidence fetch failed). v1
# selection keeps its documented degraded-but-proceed behavior (the record is
# forwarded to stderr) — v1 behavior unchanged.
#
# A task whose `Repository:` field does not resolve (the engine's
# `repository-unresolved` state) is never selected and never satisfies a
# dependency (REQ-F1.5).
#
# Portable POSIX sh + awk (bash 3.2 / BSD awk compatible): no gawk-only
# constructs (3-arg match, gensub), no eval, input treated as data. The
# --critical-path mode stays git-free (purely structural); selection mode is
# NOT git-free — it reads git-derived evidence by shelling out to the derivation
# engine (orchestrate-state.sh), which needs a git work tree and git on PATH.
set -u

# Pin the C locale: range patterns in the awk grammar are collation-dependent
# under UTF-8 locales.
LC_ALL=C
export LC_ALL
unset CDPATH

TAB=$(printf '\t')

# Resolve this script's directory so the sibling derivation engine
# (orchestrate-state.sh) is found regardless of the caller's working directory.
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

# echo-safety.sh is sourced (not executed): require it readable and fail closed
# when a broken install omits it. It sanitizes untrusted spec content (rejected
# bullet ids, engine diagnostics) before it reaches stderr (REQ-C1.9).
echo_safety="$script_dir/echo-safety.sh"
if [ ! -f "$echo_safety" ] || [ ! -r "$echo_safety" ]; then
  printf '%s\n' "orchestrate-select: required helper echo-safety.sh missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$echo_safety"

# The shared spec-parse grammar lib (format-grammar D-3, D-4; REQ-B1.3,
# REQ-B1.4, REQ-B1.5): the Format-version, parked-map, fence, and task-graph
# parses below all come from it, so this selector cannot re-diverge from its
# sibling parsers. Sourced, never executed; fail closed when it is missing or
# unreadable (REQ-B1.6a).
spec_parse_sh="$script_dir/spec-parse.sh"
if [ ! -f "$spec_parse_sh" ] || [ ! -r "$spec_parse_sh" ]; then
  printf '%s\n' "orchestrate-select: required helper $spec_parse_sh missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/spec-parse.sh
. "$spec_parse_sh" || exit 2

# Mode: an optional leading flag. --critical-path selects the path-emitting mode
# (D-6); --task narrows the ready-unit selector to one task.
mode=select
want=""
usage="usage: orchestrate-select.sh [--critical-path | --task <id>] <spec-dir>"
case "${1:-}" in
  --critical-path)
    mode=path
    shift
    ;;
  --task)
    if [ "$#" -ne 3 ]; then
      printf '%s\n' "$usage" >&2
      exit 2
    fi
    want=$2
    # The byte screen comes first: grep matches line by line.
    case $want in *[!0-9.]*) want="" ;; esac
    if ! printf '%s\n' "$want" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then
      printf '%s\n' "orchestrate-select: --task takes one task id" >&2
      exit 2
    fi
    shift 2
    ;;
esac
# Passed over, a misplaced --task would get another task offered in its place.
for arg in "$@"; do
  case $arg in
    --task*)
      printf '%s\n' "$usage" >&2
      exit 2
      ;;
  esac
done

spec_dir="${1:-}"
if [ -z "$spec_dir" ]; then
  printf '%s\n' "$usage" >&2
  exit 2
fi
tasks_md="$spec_dir/tasks.md"
if [ ! -f "$tasks_md" ] || [ ! -r "$tasks_md" ]; then
  printf '%s\n' "orchestrate-select: missing or unreadable $tasks_md" >&2
  exit 2
fi

# NUL screen (mirrors drain-gates.sh): the snapshot read below strips NUL
# bytes, which would splice the flanking bytes into one line — corruption of
# the form `…\0- **Task 1**…` could silently un-park a task. Refuse the file
# instead of reinterpreting it.
if [ "$(wc -c <"$tasks_md")" -ne "$(tr -d '\000' <"$tasks_md" | wc -c)" ]; then
  printf '%s\n' "orchestrate-select: $tasks_md contains NUL bytes (fail closed)" >&2
  exit 2
fi

# Single-snapshot read: every parse below — the Format-version gate, the v2
# parked map, and the selection graph — reads ONE capture of tasks.md, so a
# concurrent rewrite cannot make the candidacy decision mix two file versions
# (a parked map from one, the graph from another) and a mid-run read failure
# fails closed instead of silently emptying a parse. The derivation engine
# still reads its own view of the file (the pre-existing sample-once
# tolerance); a divergence there is ordinary evidence lag, not a torn
# candidacy decision.
if ! tasks_content=$(cat "$tasks_md"); then
  printf '%s\n' "orchestrate-select: could not read $tasks_md (fail closed)" >&2
  exit 2
fi

# --- Format-version (REQ-C1.8): missing or unparseable fails closed. -------
# The candidacy rules are version-keyed (v1 section membership vs v2 bullet
# parking, D-8), so the version must parse before either rule is applied; no
# fallback to either version's rules on a bad value. --critical-path is
# structurally identical at both versions but refuses too rather than guessing.
#
# The parse is the shared lib's header-block-scoped one (REQ-B1.3, REQ-A1.3),
# fed the single snapshot through `-` so the version and the parked map below
# cannot come from two different file versions (contract clause (g): this
# caller NUL-screened the file before snapshotting it, which is tighter than
# the path form — screen and parse see the same bytes). Only the header block
# counts, so a fenced or body-line example declaration cannot shadow the real
# one into the wrong version's rules, and a DUPLICATE in-header declaration is
# unparseable rather than won by position (REQ-A1.2, D-6). The lib's exit
# status is checked (REQ-B1.6f): an unchecked capture would read a refusal as
# an absent declaration.
if ! fv=$(printf '%s\n' "$tasks_content" | spec_parse_header_value - Format-version); then
  printf '%s\n' "orchestrate-select: unparseable Format-version: declaration in $tasks_md (fail closed)" >&2
  exit 2
fi
if [ -z "$fv" ]; then
  printf '%s\n' "orchestrate-select: $tasks_md has no Format-version: line; refusing to guess the format (fail closed)" >&2
  exit 2
fi
# Keyed on the rule arm (version 3 takes the v2 arm), never the raw value.
fv_arm=$(spec_parse_format_arm "$fv") || {
  printf '%s\n' "orchestrate-select: unparseable or undefined Format-version: '$(sanitize_printable "$fv")' in $tasks_md (fail closed)" >&2
  exit 2
}
# Live-truth state (orchestration-concurrency Task 5, D-3, REQ-B1.2; the
# invariant-tasks Task 5 above is the format-version keying). In selection
# mode the completed /
# in-progress sets come from the derivation engine, never from tasks.md section
# placement. --critical-path stays purely structural (full DAG,
# completion-independent, git-free) and never consults the derivation, so these
# sets remain empty there. The sets are space-padded id lists (" 1 6 ") for an
# unambiguous whole-token membership test in the awk below.
completed=" "
inprogress=" "
parked_branch=" "
held=" "
withheld=""

# v2 parked map (select mode only; D-3, D-8, REQ-C1.2): a live reference bullet
# whose bolded lead is `**Task <id>**` under a human-payload section parks its
# task — never auto-picked (parked-ness is a human decision with no git-evidence
# proxy). Out-of-scope-parked tasks are additionally chain-terminal, mirroring
# the v1 `Out of scope` section semantics. Bullet task ids are validated against
# the task-id grammar before any use; a violating id is rejected with a
# sanitized stderr warning and never used (REQ-C1.9). A bullet naming a
# non-existent task parks nothing (the validator owns that error). The sets are
# space-padded id lists, same shape as completed/inprogress below.
#
# The parse is the shared lib's (REQ-B1.4, REQ-C1.1) — the single v2 posture
# all four v2 parsers now consume, so it cannot re-diverge: column-0 fences are
# illustration (doctrine/spec-format.md, *Fenced illustration* — the one
# normative definition), section headings are matched CRLF-tolerantly, a lead
# with inner whitespace ("**Task force assembled.**") is a plain prose bullet the
# format allows in Deferred / Out of scope and is tolerated, and a near-miss
# lead is rejected loudly rather than silently skipped. Fed the same snapshot
# as the version parse above, and its exit status checked (REQ-B1.6f): an
# unchecked capture would silently un-park every task.
parked_any=" "
parked_oos=" "
if [ "$mode" = select ] && [ "$fv_arm" = 2 ]; then
  if ! parked_map=$(printf '%s\n' "$tasks_content" | spec_parse_parked_map -); then
    printf '%s\n' "orchestrate-select: could not derive the parked map from $tasks_md (fail closed)" >&2
    exit 2
  fi
  while IFS="$TAB" read -r pm_tag pm_id pm_class _; do
    [ -n "$pm_tag" ] || continue
    if [ "$pm_tag" = refbad ]; then
      # pm_id carries the raw, grammar-violating token: the lib emits it raw,
      # so sanitizing is this caller's output-site job (REQ-B1.6c).
      printf '%s\n' "orchestrate-select: reference bullet rejected - task id '$(sanitize_printable "$pm_id" '(unprintable)')' violates the task-id grammar" >&2
      continue
    fi
    [ "$pm_tag" = ref ] || continue
    parked_any="$parked_any$pm_id "
    if [ "$pm_class" = out-of-scope ]; then
      parked_oos="$parked_oos$pm_id "
    fi
  done <<EOF
$parked_map
EOF
fi

if [ "$mode" = select ]; then
  state_engine="$script_dir/orchestrate-state.sh"
  if [ ! -x "$state_engine" ]; then
    printf '%s\n' "orchestrate-select: derivation engine $state_engine missing or not executable" >&2
    exit 2
  fi
  # Fail closed when the derivation cannot run (no git work tree, missing or
  # taskless tasks.md, invalid spec id): selecting against absent truth would
  # risk the double-dispatch this rewire exists to prevent (REQ-B1.2). The
  # engine's no-remote / degraded-gh paths still exit 0, so only a hard failure
  # reaches here. Capture the engine's STDOUT (the tagged record stream the
  # parser below keys on) but let its STDERR pass straight through to ours: that
  # keeps both the fail-closed reason AND any success-path warning the engine
  # writes (e.g. a malformed stale_marker_threshold that warns and falls back)
  # visible to the operator, instead of the capture swallowing them.
  if ! state_out=$("$state_engine" "$spec_dir"); then
    printf '%s\n' "orchestrate-select: derivation failed for $spec_dir (cannot select against live truth)" >&2
    exit 2
  fi
  if [ -n "$want" ] && ! printf '%s\n' "$state_out" \
    | awk -F"$TAB" -v w="$want" '$1 == "task" && ($2 "") == (w "") { f = 1 } END { exit !f }'; then
    printf '%s\n' "orchestrate-select: no Task $want in $(sanitize_printable "$tasks_md" '(unprintable path)')" >&2
    exit 2
  fi
  # Read only the evidence-based states (completed, in-progress, parked); ready and
  # blocked are recomputed below from the locally-parsed dependency graph. The
  # other tagged stdout records (contradiction / degraded / refused /
  # malformed-deps) are handled just below or left to the reconcile's and the
  # guards' concern; the engine's free-form stderr already reached the operator.
  completed=" $(printf '%s\n' "$state_out" \
    | awk -F"$TAB" '$1=="task" && $3=="completed"{print $2}' | tr '\n' ' ')"
  inprogress=" $(printf '%s\n' "$state_out" \
    | awk -F"$TAB" '$1=="task" && $3=="in-progress"{print $2}' | tr '\n' ' ')"
  parked_branch=" $(printf '%s\n' "$state_out" \
    | awk -F"$TAB" '$1=="task" && $3=="parked"{print $2}' | tr '\n' ' ')"
  # Held per task (REQ-F1.5, REQ-B1.7): a repository-unresolved task, and one
  # the engine withholds because its own or a direct dependency's repository
  # failed. Neither is ever selected.
  held=" $(printf '%s\n' "$state_out" \
    | awk -F"$TAB" '($1=="task" && $3=="repository-unresolved") || $1=="withheld" {print $2}' | tr '\n' ' ')"
  withheld=$(printf '%s\n' "$state_out" | awk -F"$TAB" '$1=="withheld"{print $2}' | tr '\n' ' ')
  # Transient evidence failure on a v2 bundle (REQ-B1.5): the engine's
  # bundle-wide `degraded` record (a configured remote whose gh query failed —
  # detected by tag, never by message text) means the evidence is partial. A v2
  # bundle has no committed placement to cross-check, so selecting here could
  # re-dispatch work whose only completion evidence sits behind the failed
  # fetch: dispatch nothing, distinct exit. A per-repository record (column 2
  # `repository`) is scoped by the withheld set above instead. v1 keeps its
  # documented degraded-but-proceed behavior (forwarded to stderr below) — v1
  # behavior unchanged.
  if [ "$fv_arm" = 2 ] \
    && printf '%s\n' "$state_out" | awk -F"$TAB" '$1=="degraded" && $2!="repository" { f = 1 } END { exit !f }'; then
    dmsg=$(printf '%s\n' "$state_out" \
      | awk -F"$TAB" '$1=="degraded" { print $3; exit }')
    printf '%s\n' "orchestrate-select: transient evidence failure - $(sanitize_printable "$dmsg" '(no diagnostic from the engine)'); dispatching nothing (REQ-B1.5)" >&2
    exit 3
  fi
  # Surface the evidence-quality diagnostics on the success path so an operator
  # running selection by hand sees the pick stood on degraded or conflicting
  # evidence: `degraded` (a configured gh query failed, so the completed set is
  # git-only) and `contradiction` (git attests completion but the PR is still
  # open). stdout stays clean — only the selected id is emitted there. Acting on
  # these stays the reconcile's (T4) and the guards' (T7) concern; the selector
  # only makes them visible. The noisier `refused` / `malformed-deps` records are
  # deliberately left to those owners and not forwarded here.
  printf '%s\n' "$state_out" \
    | awk -F"$TAB" '($1=="degraded" && $2!="repository") || $1=="contradiction"' >&2
  printf '%s\n' "$state_out" | awk -F"$TAB" '$1=="degraded" && $2=="repository" { print $3 "\t" $4 }' \
    | while IFS="$TAB" read -r d_repo d_msg; do
      if [ "$d_repo" = - ]; then
        d_repo="the work repository"
      else
        d_repo="repository $(sanitize_printable "$d_repo" '(unprintable)')"
      fi
      printf '%s\n' "orchestrate-select: transient evidence failure in $d_repo - $(sanitize_printable "$d_msg" '(no diagnostic from the engine)'); its tasks and their direct dependents are withheld (REQ-B1.7)" >&2
    done
fi

# say_held <line> <text> — one held line, sanitized: both quote tasks.md or a
# caller's path. An empty line, or `-`, is none.
say_held() {
  [ "$1" != - ] || set -- "" "$2"
  printf '%s\n' "orchestrate-select: held: $(sanitize_printable "$tasks_md" '(unprintable path)')${1:+:$1}: $(sanitize_printable "$2" '(unprintable)')" >&2
}
dep_holds=""
if [ "$mode" = select ]; then
  # A held task leaves the ready set whatever holds it; one already parked by a
  # human (on version 1, by its section) is not reported again.
  quiet=$parked_any
  if [ "$fv_arm" != 2 ]; then
    quiet=" $(printf '%s\n' "$tasks_content" | awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
      /^## / { section = substr($0, 4); sub(/[[:space:]]+$/, "", section) }
      section != "Forward plan" && spec_parse_task_id($0) != "" { printf "%s ", spec_parse_task_id($0) }')"
  fi
  dep_holds=$(printf '%s\n' "$state_out" | awk -F"$TAB" -v p="$quiet" '$1 == "dep-hold" && !index(p, " " $2 " ")')
  held="$held$(printf '%s\n' "$state_out" | awk -F"$TAB" '$1 == "dep-hold" { print $2 }' | tr '\n' ' ')"
  printf '%s\n' "$dep_holds" | awk -F"$TAB" -v w="$want" '$1 != "" && $3 != "other-plan" && (w == "" || ($2 "") == (w ""))' \
    | while IFS="$TAB" read -r _ h_id _ h_line h_why; do
      say_held "$h_line" "Task $h_id: $h_why"
    done
  printf '%s\n' "$tasks_content" | awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
    # Line 1 is the title of the plan.
    NR > 1 && (spec_parse_reads_as_task($0) || spec_parse_is_task_heading($0)) {
      if (spec_parse_task_id($0) == "") print NR "\t" $0
    }' | while IFS="$TAB" read -r h_line h_text; do
    say_held "$h_line" "the heading '$h_text' reads as a task but has no readable id, so no task is offered for it"
  done
fi

# The selection graph. Its grammar — the fence lexer, the task heading, and the
# Dependencies / Estimated effort bullets — is the shared lib's (format-grammar
# Task 8; REQ-B1.5 · D-4), so the selector graph and the bundle reader graph are
# parsed by one tokenizer and cannot disagree about an edge.
#
# The output is captured rather than streamed so the lib's fence refusal can be
# translated into this script's own exit vocabulary: the lexer signals
# end-of-file-inside-an-open-fence with exit 3, which here already means
# "transient evidence failure". A truncated graph must fail closed (a hidden
# dependency could make an unready task look ready), so it maps to 2.
#
# The path travels via ENVIRON, not -v: awk -v performs C-escape processing,
# which would synthesize control bytes from a path carrying literal backslash
# sequences (the drain-gates statuses-whitelist rationale).
# A name off the plan grammar names no plan, so no line can refer to it.
plan_name=$(basename "$spec_dir")
case $plan_name in *[!a-z0-9-]*) plan_name="" ;; esac
sel_rc=0
sel_out=$(printf '%s\n' "$tasks_content" | ORCHESTRATE_SELECT_TASKS_MD="$tasks_md" \
  awk -v mode="$mode" -v fv="$fv_arm" -v own="$plan_name" -v want="$want" \
  -v completed="$completed" -v inprogress="$inprogress" -v held="$held" \
  -v parked="$parked_any" -v parked_oos="$parked_oos" \
  "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  function weight(s) {
    # Effort string -> a numeric weight. "half day" is 0.5; otherwise the
    # leading number ("1", "1.5", "2", "3"); an unrecognized form is 1.
    if (s ~ /half/) return 0.5
    if (match(s, /[0-9]+(\.[0-9]+)?/)) return substr(s, RSTART, RLENGTH) + 0
    return 1
  }
  # crit(t): effort(t) + the longest dependent chain below t, memoized.
  # Only non-terminal dependents extend a chain (remaining work), so a
  # Completed/Out-of-scope task never lengthens the critical path.
  function crit(t,   best, n, i, arr, c) {
    if (t in memo) return memo[t]
    memo[t] = weight(effort[t])            # cycle guard (DAG expected)
    best = 0
    n = split(deps_of[t], arr, " ")
    for (i = 1; i <= n; i++) {
      if (arr[i] == "") continue
      c = crit(arr[i])
      if (c > best) best = c
    }
    memo[t] = weight(effort[t]) + best
    return memo[t]
  }
  # Section headings: track the current ## section. The H2 text is the
  # canonical state label for every task block that follows.
  /^## / { cur = depline = ""; section = substr($0, 4); sub(/[[:space:]]+$/, "", section); next }
  # Task headings: "### Task <id> — ...". The id is grammar-validated before
  # the record exists (the shared grammar, REQ-B1.5).
  spec_parse_is_task_heading($0) {
    depline = ""
    cur = spec_parse_task_id($0)
    if (cur != "") {
      ntasks++
      sec[cur] = section
      order[cur] = NR
      effort[cur] = ""
      deps[cur] = " "
      delete lined[cur]
    }
    next
  }
  spec_parse_ends_task($0) { cur = depline = ""; next }
  # Definition bullets within the current task block. A wrapped Dependencies
  # bullet is re-read whole at each continuation line.
  depline != "" && spec_parse_is_continuation($0) {
    depline = depline " " $0
    deps[cur] = spec_parse_dep_ids(depline, own)
    next
  }
  { depline = "" }
  # The first of two lines is the one the engine reads.
  cur != "" && spec_parse_task_field($0) == "dependencies" {
    if (cur in lined) next
    lined[cur] = 1
    depline = $0
    deps[cur] = spec_parse_dep_ids(depline, own)
    next
  }
  cur != "" && spec_parse_task_field($0) == "effort" {
    effort[cur] = spec_parse_task_field_value($0)
    next
  }
  END {
    spec_parse__fence_eof()
    if (ntasks == 0) {
      # Fail closed with a diagnostic, matching the shell-level missing-file
      # message above (a present-but-taskless tasks.md is still malformed).
      print "orchestrate-select: no task records in " ENVIRON["ORCHESTRATE_SELECT_TASKS_MD"] > "/dev/stderr"
      exit 2
    }

    # Reverse edges: a task t extends the chain of each dep it declares. In
    # selection mode only non-terminal tasks count (Completed / Out of scope are
    # not future work, so a done task never lengthens the remaining critical
    # path). In path mode every task counts: the structural critical path is a
    # property of the whole DAG, independent of how much is already done.
    for (t in sec) {
      if (mode != "path") {
        # A task the derivation reports completed (live truth) carries no
        # remaining work, so it never lengthens the remaining critical path.
        # Out of scope is a parked terminal state — a human decision that is
        # not git-derivable: section-based on v1, bullet-based on v2 (D-3).
        terminal = (index(completed, " " t " ") > 0 \
          || (fv == 2 ? index(parked_oos, " " t " ") > 0 : sec[t] == "Out of scope"))
        if (terminal) continue
      }
      m = split(deps[t], a, " ")
      for (i = 1; i <= m; i++)
        if (a[i] != "") deps_of[a[i]] = deps_of[a[i]] t " "
    }

    # Path mode: emit the effort-weighted longest-dependent chain (D-6). The
    # head is the task with the greatest crit() (FIFO ties); from there follow
    # the highest-crit dependent at each step, which is the continuation of the
    # longest chain. A visited guard keeps a malformed cyclic graph from looping.
    if (mode == "path") {
      head = ""; hw = -1; ho = 0
      for (t in sec) {
        w = crit(t)
        if (w > hw || (w == hw && order[t] < ho)) { hw = w; head = t; ho = order[t] }
      }
      cur = head
      print cur
      visited[cur] = 1
      while (1) {
        n = split(deps_of[cur], arr, " ")
        nb = ""; nw = -1; nord = 0
        for (i = 1; i <= n; i++) {
          if (arr[i] == "") continue
          w = crit(arr[i])
          if (w > nw || (w == nw && order[arr[i]] < nord)) { nw = w; nb = arr[i]; nord = order[arr[i]] }
        }
        if (nb == "" || (nb in visited)) break
        print nb
        visited[nb] = 1
        cur = nb
      }
      exit 0
    }

    # Ready set + critical-path selection.
    best_id = ""
    best_w = -1
    best_order = 0
    for (t in sec) {
      # Compared as text: as numbers, 1.1 and 1.10 are one task.
      if (want != "" && (t "") != (want "")) continue
      # Only un-parked candidates: a task parked in Awaiting input / Deferred /
      # Out of scope (a human decision, not git-derivable) is never auto-picked.
      # v1 reads parked-ness as section membership (because dispatch no longer
      # moves sections, an in-flight task still sits in Forward plan here; live
      # truth excludes it). v2 has no placement sections: every block sits in
      # ## Tasks and parked-ness is a live reference bullet (D-3, REQ-C1.2).
      if (fv == 2) {
        if (index(parked, " " t " ") > 0) continue
      } else if (sec[t] != "Forward plan") continue
      # Already done or already in flight by live truth — never re-dispatch, even
      # when the committed snapshot has not yet caught up (D-3, REQ-B1.2).
      if (index(completed, " " t " ") > 0) continue
      if (index(inprogress, " " t " ") > 0) continue
      if (index(held, " " t " ") > 0) continue
      ready = 1
      m = split(deps[t], a, " ")
      for (i = 1; i <= m; i++) {
        if (a[i] == "") continue
        # A dependency counts as satisfied only when the derivation reports it
        # completed — so a dep done by snapshot-stale evidence still unblocks.
        if (index(completed, " " a[i] " ") == 0) { ready = 0; break }
      }
      if (!ready) continue
      w = crit(t)
      if (w > best_w || (w == best_w && order[t] < best_order)) {
        best_w = w
        best_id = t
        best_order = order[t]
      }
    }
    if (best_id == "") exit 1
    print best_id
  }
') || sel_rc=$?

# Nothing was ready while work that could otherwise be picked (not done, not
# in flight, not parked) is withheld behind a failed repository: that is the
# transient failure, not an empty frontier.
pending_held=""
for w in $withheld; do
  [ -z "$want" ] || [ "$w" = "$want" ] || continue
  case "$completed$inprogress$parked_any$parked_branch" in
    *" $w "*) ;;
    *) pending_held="$pending_held$w " ;;
  esac
done
if [ "$sel_rc" -eq 1 ] && [ -n "$pending_held" ]; then
  if [ -n "$want" ]; then
    printf '%s\n' "orchestrate-select: Task $want is withheld behind a failed repository; dispatching nothing (REQ-B1.7)" >&2
    exit 3
  fi
  printf '%s\n' "orchestrate-select: no unit is ready; withheld behind a failed repository: Task $(sanitize_printable "$(printf '%s' "$pending_held" | sed 's/ $//; s/ /, Task /g')"); dispatching nothing (REQ-B1.7)" >&2
  exit 3
fi
# So is a named task that waits for another plan whose evidence fetch failed.
# The engine gives every other plan it cannot read one class, a missing one
# included, so its reason tells the failed fetch apart.
if [ "$sel_rc" -eq 1 ] && [ -n "$want" ] && [ "$fv_arm" = 2 ] \
  && printf '%s\n' "$dep_holds" | awk -F"$TAB" -v w="$want" '
    ($2 "") == (w "") && $3 == "other-plan-unreadable" && $5 ~ /: its pull requests could not be read$/ { f = 1 }
    END { exit !f }'; then
  printf '%s\n' "orchestrate-select: Task $want waits for another plan whose evidence could not be read; dispatching nothing (REQ-B1.7)" >&2
  exit 3
fi

not_ready_why() {
  case $completed in *" $want "*) echo "it is completed" && return ;; esac
  case $inprogress in *" $want "*) echo "it is in progress" && return ;; esac
  case $quiet in
    *" $want "*)
      if [ "$fv_arm" = 2 ]; then
        echo "it is parked by a bullet naming it"
      else
        echo "its block is not under ## Forward plan"
      fi
      return
      ;;
  esac
  nr_hold=$(printf '%s\n' "$dep_holds" | awk -F"$TAB" -v w="$want" '($2 "") == (w "") { print $5; exit }')
  if [ -n "$nr_hold" ]; then
    sanitize_printable "$nr_hold" '(unprintable)'
    return
  fi
  case $held in
    *" $want "*) echo "its repository does not resolve here" ;;
    *) echo "a dependency of it is not completed" ;;
  esac
}

# Nothing is ready: say what is waiting outside this plan's own order.
if [ "$sel_rc" -eq 1 ]; then
  printf '%s\n' "$dep_holds" | awk -F"$TAB" -v w="$want" '$3 == "other-plan" && (w == "" || ($2 "") == (w ""))' \
    | while IFS="$TAB" read -r _ h_id _ h_line h_why; do
      say_held "$h_line" "Task $h_id: $h_why"
    done
  printf '%s\n' "$state_out" | awk -F"$TAB" -v p="$quiet" -v w="$want" '($1 == "closed-pr" || $1 == "merged-elsewhere") && !index(p, " " $2 " ") && (w == "" || ($2 "") == (w ""))' \
    | while IFS="$TAB" read -r h_tag h_id h_pr; do
      if [ "$h_tag" = closed-pr ]; then
        say_held "" "Task $h_id: it reads as in progress only by its branch, whose pull request #$h_pr was closed unmerged"
      else
        say_held "" "Task $h_id: it reads as in progress because its pull request #$h_pr was merged into another branch, not the base"
      fi
    done
  [ -z "$want" ] || printf '%s\n' "orchestrate-select: Task $want is not ready: $(not_ready_why)" >&2
fi

case $sel_rc in
  0)
    [ -z "$sel_out" ] || printf '%s\n' "$sel_out"
    exit 0
    ;;
  3)
    # The spec dir is caller-supplied, so the path it builds goes through the
    # echo discipline before it reaches stderr (REQ-C1.9): a control byte in it
    # would otherwise drive the terminal straight off this refusal.
    printf '%s\n' "orchestrate-select: end of file inside an open column-0 code fence in $(sanitize_printable "$tasks_md" '(unprintable path)'); the task graph would be truncated (fail closed)" >&2
    exit 2
    ;;
  *) exit "$sel_rc" ;;
esac
