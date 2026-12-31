#!/bin/sh
# orchestrate-state.sh — the task-state derivation engine for a planwright spec
# (orchestration-concurrency Task 1; D-1, D-2, D-3; REQ-C1.1, REQ-C1.2,
# REQ-A1.3, REQ-F1.1).
#
# Progress state is a DERIVED PROJECTION (D-1): it is computed fresh from
# observable git + GitHub evidence, never read from tasks.md section placement
# (which is a discardable read-model snapshot the reconcile owns). This script
# is the shared backbone the reconcile (T4), selection (T5), and the
# structural-corruption guards (T7) all read through, so the derivation lives in
# exactly one place.
#
# For each task defined in <spec-dir>/tasks.md it derives one of five states
# (a sixth, repository-unresolved, on a version 3 bundle; see below)
# from the authoritative evidence set, applying the REQ-C1.2 precedence (git
# ground truth wins):
#
#   completed   the task branch (planwright/<spec>/task-<id>) is merge-reachable
#               into the base ref, OR a `Planwright-Task: <spec>/<id>` trailer
#               (D-2) is reachable from base, OR gh reports its PR MERGED into
#               base, OR a PR merged into base carries that line at column 0
#               of its body (outside a fenced block; evidence `pr-body`). A PR
#               from a fork is evidence of nothing, whatever its state. The
#               trailer is the durable anchor
#               that survives branch deletion and covers solo direct-to-base
#               commits and squash merges (R2); the body line covers a squash
#               whose message dropped it.
#   in-progress the branch exists with commits beyond base (not yet merged), OR
#               gh reports its PR OPEN or merged into a branch other than
#               base, OR a FRESH runtime dispatch marker (D-3)
#               holds it across the branch-create → first-commit window, OR
#               its origin remote-tracking ref carries commits beyond both
#               base and base's remote counterpart (work pushed from another
#               checkout).
#   parked      a branch that would read as in progress, whose only change
#               against its merge base with base is its own task's entry under
#               `## Awaiting input` in this bundle's tasks.md (evidence
#               `awaiting-input`; branch_parked). It holds no place, and a
#               dep-hold record keeps it from being picked. Completion and a
#               fresh marker outrank it. A branch with a copy that cannot be
#               read or is a symbolic ref, with no single merge base, with
#               commits under a remote other than origin, or whose pull
#               request is closed or merged into another branch never reads as
#               parked, and none does while base is HEAD; with an open one, or
#               when the gh query failed, its origin ref must be here too.
#   ready       no in-progress/completed evidence and every dependency is
#               completed. A STALE marker (older than the staleness threshold,
#               branch carrying no commits) no longer holds the task: a crashed
#               pre-first-commit dispatch reverts to ready, safe to re-dispatch
#               because dispatch writes no authoritative state (D-3).
#   blocked     no evidence and at least one dependency is not yet completed,
#               or cannot be read (evidence `deps-unreadable`).
#
# Output — a tagged TSV record stream on stdout (consumers switch on column 1;
# unknown tags are ignored). The contradiction/degraded records are on this
# same stream so they are assertable without the Task 7 guard wired (REQ-C1.2):
#
#   task<TAB><id><TAB><state><TAB><evidence>
#   contradiction<TAB><id><TAB><message>   git-attested completion while gh
#                                          reports the PR still OPEN: the signals
#                                          disagree; git wins, the disagreement
#                                          is surfaced, not silently resolved.
#   degraded<TAB>gh<TAB><message>          a configured gh query failed; the run
#                                          continues git-only (REQ-A1.3).
#   refused<TAB>Planwright-Task<TAB><val>  a malformed/hostile trailer value,
#                                          refused and never used (REQ-F1.1).
#   malformed-deps<TAB><id><TAB><raw>      a Dependencies line carried a token
#                                          the shared tokenizer cannot read
#                                          (scripts/spec-parse.sh,
#                                          spec_parse_dep_refs); surfaced
#                                          rather than digit-scraped
#                                          (REQ-F1.1).
#   dep-hold<TAB><id><TAB><class><TAB><line><TAB><why>
#                                          a not-yet-started task its
#                                          Dependencies line (tasks.md line
#                                          <line>) holds back: class
#                                          unreadable, no-line, two-lines,
#                                          no-such-task or
#                                          other-plan-unreadable (the task is
#                                          blocked, deps-unreadable), or
#                                          other-plan (another plan's task is
#                                          not completed; blocked,
#                                          deps-unmet). Class parked is a
#                                          parked task: <line> is `-`, and
#                                          <why> says so and ends with its
#                                          entry's text, cut when long and
#                                          without control bytes. In the other
#                                          classes <why> quotes the text raw:
#                                          callers sanitize.
#   closed-pr<TAB><id><TAB><number>        the task is in progress only by a
#                                          branch whose latest PR was closed
#                                          unmerged.
#   merged-elsewhere<TAB><id><TAB><number> the task is in progress and its PR
#                                          was merged into a branch other than
#                                          base.
#
# Format-version 3 per-task repositories (invariant-tasks D-15; REQ-F1.4,
# REQ-F1.5, REQ-F1.6, REQ-B1.7). On a bundle declaring version 3 whose tasks
# carry a `Repository:` field, each task derives from its own repository:
# the field's alias resolved through `resolve-work-repo.sh --repository` (the
# work-repository registry), the bundle's work repository when the field is
# absent. A same-named task branch, PR, or trailer in another repository is no
# evidence for the task. The dispatch markers keep their one per-bundle home.
# Such a bundle adds these records (a bundle naming no repository emits none
# and derives from its work repository, or, in a holder with not exactly one
# registered work repository, fails with exit 2):
#
#   repository<TAB><id><TAB><alias>        the task names <alias> (resolved or
#                                          not).
#   task<TAB><id><TAB>repository-unresolved<TAB><code>
#                                          the field does not resolve here
#                                          (code alias-unresolved, -malformed,
#                                          or -duplicate), or the task names
#                                          none and the bundle's work
#                                          repository resolves to nothing, as
#                                          a holder's may (code
#                                          work-repository-unresolved, value
#                                          empty); never selected,
#                                          never satisfies a dependency or a
#                                          gate atom, and never derived from
#                                          the work repository instead.
#   repository-unresolved<TAB><id><TAB><value><TAB><reason>
#                                          the unresolved field's value and
#                                          why (raw: callers sanitize).
#   degraded<TAB>repository<TAB><label><TAB><message>
#                                          one repository's evidence failed
#                                          (label: its alias, `-` for the
#                                          work repository). Same tag as the
#                                          bundle-wide record, so a consumer
#                                          that does not scope per task still
#                                          fails closed on the whole bundle.
#   withheld<TAB><id><TAB>own|dependency<TAB><label>
#                                          the task's own repository, or a
#                                          direct dependency's, failed: never
#                                          selected; `own` also leaves its
#                                          gate atoms unresolved and its
#                                          evidence unpresentable as status.
# No remote is first-class (REQ-A1.3): with no remote configured (or no gh on
# PATH) the gh probe is skipped silently and state derives from git + trailer +
# marker alone. Only a configured-but-failing gh emits a `degraded` record.
#
# Framework-script safety (REQ-F1.1): the spec id, every parsed task id, every
# Planwright-Task trailer value, and every dependency token are validated against
# their grammar before use; a value that fails is refused and never interpolated
# into a ref, path, or pattern (a dependency line with a non-conforming token
# holds its task and is surfaced, not digit-scraped). The runtime-marker path is
# containment-checked under its base dir.
#
# Environment overrides (tests, worktree callers):
#   PLANWRIGHT_BASE_REF        the integration ref reachability is measured
#                              against (default: main → origin/main → HEAD),
#                              in every repository a task derives from.
#   PLANWRIGHT_ORCH_STATE_DIR  the only dir holding per-task runtime markers;
#                              unset, the read dirs orchestrate-marker-home.sh
#                              resolves (a superset of the writer's).
#
# Usage: orchestrate-state.sh [--for-plan <evidence dir>] <spec-dir>
#   --for-plan is this script's own, for the run it makes to derive another
#   plan (far_task): the pull requests already read are taken from the
#   directory, and no third plan is looked up. An argument, not a variable, so
#   a caller's environment never supplies evidence.
# Exit: 0 records emitted; 2 the spec dir / tasks.md is missing, unreadable, or
#   holds no task records, the spec id fails its grammar, the bundle has no
#   work repository (unless its tasks name theirs), the base ref does
#   not resolve in the work repository, the Repository: fields cannot
#   be read, or a bundle whose version is not plainly 1, 2, or 3 carries one
#   (fail closed — a malformed input must not silently report "nothing", and a
#   field must never fall back to the work repository).
#
# Portable POSIX sh + awk; bash 3.2 / BSD tooling. No gawk-only constructs,
# no eval; all external input is treated as data. Pathname expansion is disabled
# globally (set -f): the script does no intentional globbing, and an unquoted
# expansion of parsed spec text (e.g. a Dependencies token) must never be
# filename-expanded against the run directory (REQ-F1.1; word-splitting on IFS
# still applies, only glob metacharacters are taken literally).
set -uf

# Pin the C locale: the bracket-range validations below are collation-dependent
# and would otherwise admit non-ASCII under a UTF-8 locale.
LC_ALL=C
export LC_ALL
unset CDPATH

TAB=$(printf '\t')

for_plan=""
if [ "${1:-}" = --for-plan ]; then
  for_plan=${2:-}
  if [ "$#" -ne 3 ] || [ ! -d "$for_plan" ]; then
    printf '%s\n' "orchestrate-state: --for-plan takes an evidence directory and a spec dir" >&2
    exit 2
  fi
  shift 2
fi
spec_dir="${1:-}"
if [ -z "$spec_dir" ]; then
  echo "usage: orchestrate-state.sh <spec-dir>" >&2
  exit 2
fi
if [ ! -d "$spec_dir" ]; then
  printf '%s\n' "orchestrate-state: no such spec dir: $spec_dir" >&2
  exit 2
fi
tasks_md="$spec_dir/tasks.md"
if [ ! -f "$tasks_md" ] || [ ! -r "$tasks_md" ]; then
  printf '%s\n' "orchestrate-state: missing or unreadable $tasks_md" >&2
  exit 2
fi

# The spec id is the bundle directory name; validate it against the anchored
# identifier grammar (REQ-A1.8 / D-36) before it appears in any ref or pattern.
spec_id=$(basename "$spec_dir")
case "$spec_id" in
  '' | *[!a-z0-9-]* | [!a-z0-9]*)
    printf '%s\n' "orchestrate-state: invalid spec id '$spec_id'" >&2
    exit 2
    ;;
  flight)
    echo "orchestrate-state: reserved spec id 'flight' (the flight branch segment, tower-front-door D-11)" >&2
    exit 2
    ;;
esac

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
spec_parse_sh="$script_dir/spec-parse.sh"
if [ ! -f "$spec_parse_sh" ] || [ ! -r "$spec_parse_sh" ]; then
  printf '%s\n' "orchestrate-state: spec-parse.sh missing or unreadable: $spec_parse_sh" >&2
  exit 2
fi
# shellcheck source=scripts/spec-parse.sh
. "$spec_parse_sh" || exit 2

# Task state derives from the work repository, which is not necessarily the
# one holding the bundle: a relocated spec root may sit in a holder or in no
# repository at all.
wr_rc=0
wr_err=$(mktemp "${TMPDIR:-/tmp}/orchestrate-state.XXXXXX") || {
  printf '%s\n' "orchestrate-state: cannot create a temporary file" >&2
  exit 2
}
repo_root=$(/bin/sh "$script_dir/resolve-work-repo.sh" "$spec_dir" 2>"$wr_err") || wr_rc=$?
wr_msg=$(cat "$wr_err")
rm -f "$wr_err"

# A version 3 bundle's Repository: fields. Versions 1 and 2 define no field
# (the validator rejects one there), so they derive as they always have. A
# declaration that is missing, unparseable, or undefined cannot say whether a
# field is meant, and some consumers never read the version, so such a bundle
# carrying a field fails closed rather than deriving it from the work
# repository.
fv=$(spec_parse_header_value "$tasks_md" Format-version 2>/dev/null) || fv=""
repo_map=""
# Only version 3, or a line that could be a field, is worth the parse: a
# bundle with neither keeps the behavior it had.
read_fields=0
case $fv in
  1 | 2) ;;
  3) read_fields=1 ;;
  *) ! grep -q '^- \*\*Repository:\*\*' "$tasks_md" || read_fields=1 ;;
esac
if [ "$read_fields" -eq 1 ]; then
  repo_map=$(spec_parse_repository_map "$tasks_md") || {
    printf '%s\n' "orchestrate-state: could not read the Repository: fields of $tasks_md (fail closed)" >&2
    exit 2
  }
  if [ "$fv" != 3 ] && [ -n "$repo_map" ]; then
    printf '%s\n' "orchestrate-state: $tasks_md carries Repository: fields under a missing, unparseable, or undefined Format-version: (fail closed)" >&2
    exit 2
  fi
fi
per_task=0
[ -z "$repo_map" ] || per_task=1

# A holder's bundle resolves to nothing (exit 5) unless exactly one work
# repository is registered against its root. Its tasks that name their
# repository still derive; one naming none is unresolved, never derived from
# the holder.
work_reason=""
if [ "$wr_rc" -ne 0 ]; then
  if [ "$wr_rc" -eq 5 ] && [ "$per_task" -eq 1 ]; then
    work_reason=$(printf '%s' "$wr_msg" | tr '\n' ' ' | tr -d '\000-\037\177')
    work_reason=${work_reason#resolve-work-repo: }
    work_reason=${work_reason% }
    [ -n "$work_reason" ] || work_reason="the bundle's work repository resolves to nothing"
    repo_root=""
  else
    [ -z "$wr_msg" ] || printf '%s\n' "$wr_msg" >&2
    printf '%s\n' "orchestrate-state: no work repository for $spec_dir" >&2
    exit 2
  fi
fi
work_root=$repo_root

base_override="${PLANWRIGHT_BASE_REF:-}"
# The base reaches git as a ref argument (log / rev-list / rev-parse). It is
# operator-set via PLANWRIGHT_BASE_REF, but a value beginning with '-' would be
# read as a git option (argument injection), so validate against a conservative
# ref charset and fail closed on anything outside it (REQ-F1.1 framework-script
# safety). The defaults (main / origin/main / HEAD) and normal ref names pass.
case "$base_override" in
  -* | *[!a-zA-Z0-9/._-]*)
    printf '%s\n' "orchestrate-state: refusing unsafe base ref '$base_override'" >&2
    exit 2
    ;;
esac

# Marker staleness threshold (minutes), via the config reader (defaults + the
# overlay chain) as the work repository sees it. An absent key keeps the
# documented safe default; a malformed value warns and falls back, mirroring
# the advisory lock.
threshold_min=15
if [ -n "$repo_root" ]; then
  repo_local_cfg="$repo_root/.claude/planwright.local.yml"
  tv=$(PLANWRIGHT_REPO_ROOT="$repo_root" PLANWRIGHT_REPO_ROOT_CHECKED="$repo_root" PLANWRIGHT_LOCAL_CONFIG="$repo_local_cfg" \
    "$script_dir/config-get.sh" stale_marker_threshold 2>/dev/null) || tv=""
elif cfg_root=$(/bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null); then
  # No work repository: the session's own repository, as a holder sees it.
  tv=$(PLANWRIGHT_REPO_ROOT="$cfg_root" PLANWRIGHT_REPO_ROOT_CHECKED="$cfg_root" \
    PLANWRIGHT_LOCAL_CONFIG="$cfg_root/.claude/planwright.local.yml" \
    "$script_dir/config-get.sh" stale_marker_threshold 2>/dev/null) || tv=""
else
  tv=""
fi
tv=${tv%m}
case "$tv" in
  '') ;; # key absent everywhere: the tracked default (15) stands
  *[!0-9]*)
    printf '%s\n' "orchestrate-state: ignoring malformed stale_marker_threshold; using ${threshold_min}m" >&2
    ;;
  *) threshold_min=$tv ;;
esac
threshold_sec=$((threshold_min * 60))

# Runtime-marker dirs, the helper's read list (one per line, a superset of the
# writer's): the shared home every worktree of the repository reads, then the
# checkout-local dirs an older writer may have used. A marker in any of them counts. The
# hardening is at the read, not here: each per-task marker (built from a
# grammar-validated id) is containment-checked below to sit directly under its
# dir, and a symlink at the marker path is refused — so a crafted task id or a
# symlink swap cannot redirect the read outside the dir (defense in depth).
marker_dirs=$(/bin/sh "$script_dir/orchestrate-marker-home.sh" read "$spec_dir") || {
  printf '%s\n' "orchestrate-state: cannot resolve the marker dirs for $spec_dir" >&2
  exit 2
}
# The shared home under the git common dir must be the canonical path the
# helper printed; one reached through a symlink holds nothing. Checkout-local
# dirs keep the symlink tolerance they always had, and the override is a
# trusted knob. Checked once, before the task loop.
if [ -z "${PLANWRIGHT_ORCH_STATE_DIR:-}" ]; then
  usable_dirs=''
  while IFS= read -r marker_dir; do
    case "$marker_dir" in
      */.orchestrate/markers) ;;
      *) [ "$(cd -P -- "$marker_dir" 2>/dev/null && pwd -P)" = "$marker_dir" ] || continue ;;
    esac
    usable_dirs="$usable_dirs$marker_dir
"
  done <<EOF
$marker_dirs
EOF
  marker_dirs=$usable_dirs
fi

now=$(date +%s)

scratch=$(mktemp -d "${TMPDIR:-/tmp}/orchestrate-state.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
: >"$scratch/held-prs"
: >"$scratch/parked"

# Where the pull requests read from gh are kept, and the directory another
# plan is looked up in. A run deriving another plan for this one is handed
# this one's evidence (far_task), so one derivation reads GitHub once.
pr_reads=${for_plan:-$scratch}
spec_home=$(cd "$spec_dir" && cd .. && pwd) || exit 2

# git_common <dir>: the canonical git directory a checkout shares with its
# worktrees.
git_common() { (cd -- "$1" 2>/dev/null && gc_dir=$(git rev-parse --git-common-dir 2>/dev/null) && cd -- "$gc_dir" 2>/dev/null && pwd -P); }
# The bundle's own repository: a task branch of any other one cannot carry an
# entry.
bundle_common=$(git_common "$spec_dir") || bundle_common=""

# load_repo <root> [<name>] — point every evidence helper below at one
# repository: its base ref, the refs the trailer scan reads, this spec's
# completion trailers, and its PR states. Returns 2 (message on stderr, naming
# the repository when <name> is given) when the base does not resolve to a
# commit, 3 when the gh probe failed; the caller acts on either, keyed by mode.
load_repo() {
  repo_root=$1
  lr_name=${2:+ in $2}
  fp_loaded=0
  fp_commits=""
  # Resolve the base ref reachability is measured against. Prefer a local main
  # (the integration line), then a tracked origin/main, then HEAD as a last
  # resort. A worktree sitting on a task branch still measures against main, not
  # its own tip.
  # base_rev is what git is given: the default by its full name, since a tag of
  # the same name wins over a short one. A base the operator names is read as git
  # reads it.
  base=$base_override
  base_rev=$base
  if [ -z "$base" ]; then
    if git -C "$repo_root" show-ref --verify --quiet refs/heads/main; then
      base=main
      base_rev=refs/heads/main
    elif git -C "$repo_root" show-ref --verify --quiet refs/remotes/origin/main; then
      base=origin/main
      base_rev=refs/remotes/origin/main
    else
      base=HEAD
      base_rev=HEAD
    fi
  fi
  # The base must also resolve to a commit. A charset-valid but non-existent ref
  # (a typo'd PLANWRIGHT_BASE_REF, a deleted branch) would otherwise let every
  # later rev-list/rev-parse degrade silently to ahead=0/empty, mis-deriving a
  # merged task as ready instead of failing closed (REQ-F1.1; same
  # `rev-parse --verify <ref>^{commit}` resolution guard spec-validate.sh uses).
  if ! git -C "$repo_root" rev-parse --verify --quiet "$base_rev^{commit}" >/dev/null 2>&1; then
    printf '%s\n' "orchestrate-state: base ref '$base' does not resolve to a commit$lr_name" >&2
    return 2
  fi

  # Refs the completion-trailer scan reads. A merged PR's Planwright-Task trailer
  # lives on the remote until the local base is fetched AND fast-forwarded; if the
  # operator runs orchestrate before a fetch has reached local main, the trailer
  # sits on origin/main but NOT on local main, so a base-only scan misses it and
  # the task is re-dispatched even though it is genuinely merged (the acme-billing
  # grammar-backed-explain shape: local main lagged origin/main, the PR merged
  # from a non-convention branch so the gh head-ref map also missed, and the
  # trailer was the only completion anchor). Scan the UNION of base and its
  # remote-tracking counterpart so completion survives a stale local base. This
  # adds no network I/O (it reads whatever git already fetched) and never regresses
  # a local-only repo: with no upstream and no origin/<base>, the union is just
  # base. The merge-reachability arms below stay base-local by design, because
  # they reason about LOCAL task branches, whereas a merged PR's completion anchor
  # (the trailer) is what can lag the base. The remote-tracking in-progress arm
  # reads this union too, for the opposite reason: its branch lives on the remote.
  scan_refs="$base_rev"
  park_refs=$base_rev
  # Prefer the configured upstream (correct when tracking is set); fall back to a
  # conventional origin/<base> when base is a local branch with no tracking config
  # (git does not require `main` to track `origin/main`, yet the merged trailer may
  # still sit there — exactly the untracked-local-main acme-billing case).
  # origin's main has none: git would look for a local branch called origin/main.
  remote_base=""
  if [ "$base_rev" != refs/remotes/origin/main ]; then
    remote_base=$(git -C "$repo_root" rev-parse --symbolic-full-name \
      "$base@{upstream}" 2>/dev/null || true)
    if [ -z "$remote_base" ] && git -C "$repo_root" show-ref --verify --quiet "refs/heads/$base" \
      && git -C "$repo_root" rev-parse --verify --quiet "refs/remotes/origin/$base^{commit}" >/dev/null 2>&1; then
      remote_base="refs/remotes/origin/$base"
    fi
  fi
  # The remote ref reaches git as a log argument, so validate it against the same
  # conservative charset base itself passes (REQ-F1.1), require it to be a genuine
  # remote-tracking ref that resolves, and skip it when it is just base again.
  # scan_refs stays intentionally unquoted at the call site (a space-separated ref
  # list); both tokens are charset-checked, so word-splitting yields exactly those
  # refs and nothing shell-significant.
  #
  # The remote-tracking guard matters: `base@{upstream}` can resolve to a LOCAL
  # branch (branch.<base>.remote=`.`, an operator who set main's upstream to a
  # local integration branch). A trailer on that local branch never reached the
  # remote, so honoring it would falsely complete a task and suppress its
  # re-dispatch. Only refs under refs/remotes/* are the "remote-tracking
  # counterpart" this union scan is meant to add, so require the resolved ref to
  # exist there and drop anything else back to a base-only scan.
  #
  # (Known limitation, intentionally unhandled: a full-ref base such as
  # `refs/heads/main` makes `@{upstream}` error and the origin/<base> fallback
  # probe miss, so the union silently narrows to base only — a graceful
  # degradation to the pre-union behavior, not a regression. base defaults to a
  # short name; a full-ref value is an unusual operator override.)
  if [ -n "$remote_base" ] && [ "$remote_base" != "$base_rev" ]; then
    case "$remote_base" in
      *[!a-zA-Z0-9/._-]*) remote_base="" ;;
      refs/remotes/*) ;;
      *) remote_base="" ;;
    esac
    if [ -n "$remote_base" ] \
      && git -C "$repo_root" rev-parse --verify --quiet "$remote_base^{commit}" >/dev/null 2>&1; then
      scan_refs="$base_rev $remote_base"
      # An upstream of another name may hold a task's work that base has not.
      [ "$(branch_of "$remote_base")" != "$(base_branch_name)" ] || park_refs=$scan_refs
    fi
  fi

  # Collect the Planwright-Task trailer values reachable from base (the completion
  # anchors), validated by collect_ours.
  #
  # The whole commit message is scanned (%B), not git's footer-only trailer
  # parser (%(trailers)). A squash or rebase merge concatenates the constituent
  # commits' messages, so a Planwright-Task trailer that was a proper footer on
  # its original commit lands mid-body in the squashed message — where
  # %(trailers), which only parses the LAST paragraph, cannot see it. Scanning
  # every line whose first field is the Planwright-Task key recognizes the trailer
  # wherever the squash placed it, so completion survives however the PR was
  # merged and whatever the branch was named. The key match is case-insensitive,
  # matching git's own trailer parser (git treats trailer keys case-insensitively;
  # %(trailers) accepted a lowercased key, so this preserves that behavior).
  #
  # Trust boundary: this scan honors any well-formed `Planwright-Task: <id>` line
  # for THIS spec that sits at column 0 anywhere in a reachable message — that is
  # by design (the trailer is a completion *declaration*). The spec-id gate in
  # collect_ours ignores other specs' trailers and the grammar refuses malformed
  # values, so the only thing this treats as completion is a well-formed column-0
  # declaration for this exact spec; it is not a defense against a committer who
  # writes that line.
  reachable_ours=" "
  body_ours=" "
  if git -C "$repo_root" rev-parse --verify --quiet "$base_rev" >/dev/null 2>&1; then
    # awk (not sed) so the key can match case-insensitively via tolower() without
    # relying on a non-portable sed `I` flag; `sub(/^[^:]*:[[:space:]]*/,"")` strips
    # the key and its trailing space, leaving the value untouched (neither the key
    # nor the <spec>/<id> value contains a colon, so the first colon is the split).
    # scan_refs is base plus its remote-tracking counterpart (see the resolution
    # above); intentionally unquoted so git logs the UNION of both refs. A trailer
    # merged to origin/main but not yet on a stale local main is thus still seen.
    # shellcheck disable=SC2086
    trailer_raw=$(git -C "$repo_root" log $scan_refs --format='%B' 2>/dev/null \
      | awk 'tolower($0) ~ /^planwright-task:[[:space:]]*/ { sub(/^[^:]*:[[:space:]]*/, ""); print }')
    collect_ours "$trailer_raw"
    reachable_ours=$ours
  fi

  # Probe gh once for PR state, keyed by head ref. No-remote / no-gh is the
  # first-class path: skip the probe silently. Only a configured-but-failing gh
  # (remote present, gh on PATH, query errors) is a degradation.
  gh_lines=""
  have_remote=0
  remotes_unread=0
  lr_remotes=$(git -C "$repo_root" remote 2>/dev/null) || remotes_unread=1
  [ -n "$lr_remotes" ] && have_remote=1
  if [ "$have_remote" -eq 1 ] && command -v gh >/dev/null 2>&1; then
    # gh stops at --limit, 30 when none is given, and says nothing about what
    # it left out, so the limit is one no repository reaches: gh then pages to
    # the last pull request, and a page that fails fails the call. The list
    # carries what the completion stamp needs too (output-hygiene Task 7, D-5,
    # REQ-E1.2). Columns: headRefName<TAB>state<TAB>number<TAB>mergedAt<TAB>
    # baseRefName. One from a fork is left out whatever its state: anyone can
    # open it under a task's branch name, and it says nothing about the branch
    # here.
    #
    # A squash can still drop the trailer (a merge that rewrites the message, a
    # branch committed without it) while the PR body keeps the declaration, so
    # merged PRs' bodies are read for the same column-0 line. The search only
    # narrows the fetch; pr_body_values's anchored match decides. GitHub's
    # search ends at 1000 results, so one that fills is not trusted and every
    # merged body is read instead. A failure of either read is the same
    # degradation: nothing completes on it.
    lr_ev="$pr_reads/$(printf '%s' "$repo_root" | cksum | tr ' ' '-')"
    if [ ! -f "$lr_ev.list" ] || [ ! -f "$lr_ev.body" ]; then
      (cd "$repo_root" && gh pr list --state all --limit 1000000 \
        --json state,headRefName,number,mergedAt,baseRefName,isCrossRepository \
        --jq '.[] | select(.isCrossRepository | not) | [.headRefName, .state, (.number|tostring), (.mergedAt // ""), .baseRefName] | @tsv') \
        >"$lr_ev.list.new" 2>/dev/null &
      lr_list=$!
      lr_ok=1
      merged_bodies "$lr_ev.body.new" 1000 --search '"Planwright-Task" in:body' || lr_ok=0
      wait "$lr_list" || lr_ok=0
      if [ "$lr_ok" -eq 1 ] && [ "$(awk 'END { print NR }' "$lr_ev.body.new")" -ge 1000 ]; then
        merged_bodies "$lr_ev.body.new" 1000000 || lr_ok=0
      fi
      [ "$lr_ok" -eq 1 ] && mv "$lr_ev.list.new" "$lr_ev.list" && mv "$lr_ev.body.new" "$lr_ev.body" || return 3
    fi
    lr_base=$(base_branch_name)
    # Merged into another branch is work base does not have yet. A base that is
    # HEAD, a commit or a tag names no branch to compare with, so a merge counts
    # wherever it went.
    lr_named=""
    if [ "$base" != HEAD ] && [ -n "$lr_base" ]; then lr_named=1; fi
    gh_lines=$(awk -v b="$lr_base" -v named="$lr_named" 'BEGIN { FS = OFS = "\t" } named != "" && $2 == "MERGED" && NF > 4 && ($5 "") != (b "") { $2 = "MERGED-ELSEWHERE" } { print }' "$lr_ev.list")
    collect_ours "$(pr_body_values "$lr_base" <"$lr_ev.body")" body
    body_ours=$ours
  fi
  return 0
}

# merged_bodies <file> <limit> [<gh argument>...] — write merged PRs' bodies, one
# row each as pr_body_values reads them.
merged_bodies() {
  mb_out=$1 mb_limit=$2
  shift 2
  (cd "$repo_root" && gh pr list --state merged "$@" \
    --limit "$mb_limit" --json number,state,isCrossRepository,baseRefName,body \
    --jq '.[] | [(.number|tostring), .state, (.isCrossRepository|tostring), .baseRefName, (.body // "")] | @tsv') \
    >"$mb_out" 2>/dev/null </dev/null
}

# collect_ours <values> [body] — set ours to the task ids of this spec among
# newline-separated Planwright-Task values. Each value is validated before use;
# a malformed/hostile value is refused on the output stream and never matched
# against a task. Well-formed values for OTHER specs are simply ignored (not
# ours, not an error). With `body`, a value naming another spec is ignored
# unvalidated too: PR bodies quote the line as prose (a placeholder, another
# spec's example), and every spec's run would otherwise repeat its refusal.
# One awk pass: a repository carries thousands of these lines, and a process
# per line was most of a derivation's time.
collect_ours() {
  : >"$scratch/refused"
  ours=$(printf '%s\n' "$1" | OS_SPEC=$spec_id OS_BODY=${2:-} OS_REFUSED=$scratch/refused awk '
    {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      i = index($0, "/")
      spec = i ? substr($0, 1, i - 1) : $0
      id = i ? substr($0, i + 1) : ""
      if (ENVIRON["OS_BODY"] != "" && spec != ENVIRON["OS_SPEC"]) next
      if (spec !~ /^[a-z0-9][a-z0-9-]*$/ || spec == "flight" || id !~ /^[0-9]+(\.[0-9]+)?$/) {
        printf "refused\tPlanwright-Task\t%s\n", $0 >ENVIRON["OS_REFUSED"]
        next
      }
      if (spec == ENVIRON["OS_SPEC"] && !seen[id]++) printf "%s ", id
    }')
  ours=" $ours"
  cat "$scratch/refused"
}

# base_ref — the full name of the ref base names, tried in the order git tries
# them (gitrevisions(7)), the branch HEAD or a remote's HEAD points at in its
# place; empty for a commit or a detached HEAD. `rev-parse --symbolic-full-name`
# would not do: it prints nothing for a name that two refs share.
base_ref() {
  if [ "$base" = HEAD ]; then
    git -C "$repo_root" symbolic-ref --quiet HEAD 2>/dev/null
    return 0
  fi
  for br_ref in "$base_rev" "refs/$base" "refs/tags/$base" "refs/heads/$base" "refs/remotes/$base" "refs/remotes/$base/HEAD"; do
    git -C "$repo_root" show-ref --verify --quiet "$br_ref" 2>/dev/null || continue
    git -C "$repo_root" symbolic-ref --quiet "$br_ref" 2>/dev/null || printf '%s\n' "$br_ref"
    return 0
  done
}

# base_branch_name — the branch name a PR targeting base carries as its
# baseRefName: the name of the local or remote-tracking branch base names, empty
# (no PR matches) when it names none. A branch `release/1.0` stays whole beside
# a remote named `release`.
base_branch_name() { branch_of "$(base_ref)"; }

# branch_of <full ref name>: the branch it names, without its remote.
branch_of() {
  bb=$1
  case "$bb" in
    refs/heads/*) printf '%s' "${bb#refs/heads/}" ;;
    refs/remotes/*)
      bb=${bb#refs/remotes/}
      for bb_remote in $(git -C "$repo_root" remote 2>/dev/null); do
        case "$bb" in
          "$bb_remote"/*)
            printf '%s' "${bb#"$bb_remote"/}"
            break
            ;;
        esac
      done
      ;;
  esac
}

# pr_body_values <base-branch> — read `<number> <state> <cross-repository>
# <baseRefName> <body>` rows (body escaped as jq's @tsv escapes it) and print
# the value of each column-0 Planwright-Task line in the body of a PR merged
# into <base-branch> from a branch of this repository. A fork's PR is skipped:
# its author can edit the body after the merge without write access here.
# An indented line, a mid-line mention and a line inside a fenced block are
# not declarations. The key matches case-insensitively, as the commit scan's.
# A tab or control byte never reaches the output, which is a TSV stream. The
# value's edges are trimmed as the commit scan trims them; a control byte left
# inside becomes `?`, so the value never passes as a valid one (refused, or
# ignored when the byte sits in another spec's name).
pr_body_values() {
  awk -F"$TAB" -v b="$1" '
    function decode(l,  p) {
      gsub(/\\r/, "", l)
      gsub(/\\t/, " ", l)
      while ((p = index(l, "\001")) > 0) l = substr(l, 1, p - 1) "\\" substr(l, p + 1)
      return l
    }
    b != "" && $1 ~ /^[0-9]+$/ && $2 == "MERGED" && $3 == "false" && $4 == b {
      s = $5
      gsub(/\001/, "", s)
      gsub(/\\\\/, "\001", s)
      n = split(s, lines, /\\n/)
      fence = 0
      for (i = 1; i <= n; i++) {
        l = decode(lines[i])
        if (l ~ /^ *(```|~~~)/) { fence = !fence; continue }
        if (fence || tolower(l) !~ /^planwright-task:/) continue
        sub(/^[^:]*:[[:space:]]*/, "", l)
        sub(/[[:space:]]+$/, "", l)
        gsub(/[[:cntrl:]]/, "?", l)
        print l
      }
    }'
}

gh_state_for() {
  # echo the gh state (OPEN|CLOSED|MERGED|MERGED-ELSEWHERE) for a head ref,
  # empty if none. The rows are newest first: the newest one open or merged into
  # base decides, else a merge elsewhere, else a closed one.
  printf '%s\n' "$gh_lines" | awk -F"$TAB" -v b="$1" '
    $1 != b { next }
    $2 == "OPEN" || $2 == "MERGED" { st = $2; exit }
    st == "" || $2 == "MERGED-ELSEWHERE" { st = $2 }
    END { print st }'
}

gh_prinfo_for() {
  # echo "<number><TAB><mergedAt>" for a MERGED PR on this head ref, empty
  # otherwise. Feeds the Task 7 completion stamp (D-5, REQ-E1.2).
  printf '%s\n' "$gh_lines" | awk -F"$TAB" -v b="$1" '$1==b && $2=="MERGED" {print $3 "\t" $4; exit}'
}

# Pass 1: parse the task records (ids + dependency lists, in file order) and,
# for each, resolve the evidence-only verdict to a work file. Section placement
# is NOT consulted — state is derived, not read (D-1). The work file lines are
#   <order><TAB><id><TAB><evstate><TAB><evidence><TAB><contra><TAB><pr><TAB><date><TAB><key><TAB><deps>
# where order is the task's place in the file, evstate is completed |
# in-progress | parked | unresolved | repository-unresolved, contra is 0|1, pr
# and date are the completion stamp (`-` when absent), key is the task's repository
# index in the repos file (`u` when it does not resolve), and deps is a
# space-separated id list (kept last so embedded spaces are harmless).
work="$scratch/work"
: >"$work"

# Each task: <id><TAB><line><TAB><local ids><TAB><plan/id refs><TAB><unread
# token><TAB><raw line>, `-` for an empty field so that a read never shifts.
# The unread token is itself (ok), (none) or (twice) when the line was read, is
# missing or has a second one: no token holds a parenthesis beside other text.
# The references are the shared tokenizer's (scripts/spec-parse.sh), so the
# engine, the selector and the bundle reader agree about every edge.
tasks=$(OS_SPEC=$spec_id awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  function some(s) { gsub(/^ +| +$/, "", s); return s == "" ? "-" : s }
  function flush(  n, a, i, refs, loc, far, bad) {
    if (pid == "") return
    if (line == 0) { print pid "\t" at "\t-\t-\t(none)\t-"; pid = ""; return }
    gsub(/\t/, " ", text)
    refs = spec_parse_dep_refs(text)
    bad = spec_parse_dep_bad()
    if (bad == "") bad = twice ? "(twice)" : "(ok)"
    n = split(refs, a, " ")
    for (i = 1; i <= n; i++) {
      a[i] = spec_parse_own_ref(a[i], ENVIRON["OS_SPEC"])
      if (a[i] ~ /\//) far = far a[i] " "
      else if (index(" " loc, " " a[i] " ") == 0) loc = loc a[i] " "
    }
    print pid "\t" line "\t" some(loc) "\t" some(far) "\t" bad "\t" some(text)
    pid = ""
  }
  /^### Task /{ flush(); pid = spec_parse_task_id($0); at = NR; line = twice = 0; text = ""; open = 0; next }
  spec_parse_ends_task($0) { flush(); next }
  pid == "" { next }
  spec_parse_task_field($0) == "dependencies" && line { twice = 1; open = 0; next }
  spec_parse_task_field($0) == "dependencies" {
    text = spec_parse_task_field_value($0)
    line = NR
    open = 1
    next
  }
  open && spec_parse_is_continuation($0) { text = text " " $0; next }
  { open = 0 }
  END { spec_parse__fence_eof(); flush() }
' "$tasks_md") || {
  printf '%s\n' "orchestrate-state: could not read the tasks of $tasks_md (fail closed)" >&2
  exit 2
}

if [ -z "$tasks" ]; then
  printf '%s\n' "orchestrate-state: no task records in $tasks_md" >&2
  exit 2
fi

# Branch-reachability helper.
branch_exists() { git -C "$repo_root" show-ref --verify --quiet "refs/heads/$1"; }

# Work pushed from another checkout or machine exists here only as a
# remote-tracking ref. This reads what the dispatch fetch already mapped under
# refs/remotes/origin/* (task branches carry no upstream config, so origin is
# named directly) and adds no network call; an unfetched remote branch stays
# invisible until the next fetch. The count excludes scan_refs, not base alone:
# the fetch never advances local main, so measuring against a lagging base would
# count origin/main's newer commits as the task's own work. A count that errors
# once the ref exists holds the task: reading it as nothing ahead would free the
# task for the duplicate dispatch this arm exists to prevent.
remote_branch_ahead() {
  git -C "$repo_root" show-ref --verify --quiet "refs/remotes/origin/$1" || return 1
  # shellcheck disable=SC2086
  rb_count=$(git -C "$repo_root" rev-list --count "refs/remotes/origin/$1" --not $scan_refs 2>/dev/null) || return 0
  case "$rb_count" in '' | *[!0-9]*) return 0 ;; esac
  [ "$rb_count" -gt 0 ]
}

# ref_parked <ref> <id>: print the entry's text when the task's own Awaiting
# input entry is the ref's only change against its merge base. The merge base
# is taken against park_refs, base and its own copy on a remote, so a local base
# behind its remote does not count the remote's commits as the branch's.
ref_parked() {
  rp_tip=$(git -C "$repo_root" rev-parse --verify --quiet "$1^{commit}" 2>/dev/null) || return 1
  # shellcheck disable=SC2086
  rp_base=$(git -C "$repo_root" merge-base --all "$rp_tip" $park_refs 2>/dev/null) || return 1
  # Two merge bases are two lines, which no commit id holds.
  case $rp_base in '' | *[!0-9a-f]*) return 1 ;; esac
  rp_diff=$(git -C "$repo_root" -c core.quotePath=false -c core.fsmonitor=false diff-tree -r --no-renames --ignore-submodules=none "$rp_base" "$rp_tip" 2>/dev/null) || return 1
  case $rp_diff in
    *"
"*) return 1 ;;
    ":100644 100644 "*" M$TAB$bundle_path") ;;
    *) return 1 ;;
  esac
  git -C "$repo_root" cat-file blob "$rp_base:$bundle_path" >"$scratch/entry-old" 2>/dev/null \
    && git -C "$repo_root" cat-file blob "$rp_tip:$bundle_path" >"$scratch/entry-new" 2>/dev/null \
    && spec_parse_entry_change "$scratch/entry-old" "$scratch/entry-new" "$2" 2>/dev/null
}

# branch_parked <branch> <id>: print the entry's text, and succeed, when every
# copy of the branch, local and origin's, can be read and each with commits
# beyond base reads as parked. Work may also sit in a copy that is not here: a
# pull request, when there is one, must be open, and with one, or while pull
# requests cannot be read, origin's copy must be here. A git call that fails
# parks nothing, and neither does a branch with commits under another remote.
branch_parked() (
  # A variable from a hook or an outer git command can move the repository or
  # the root its paths are read from. What it named above must be the same one.
  bp_vars=$(git rev-parse --local-env-vars 2>/dev/null) || return 1
  # shellcheck disable=SC2086 # a list of names
  unset $bp_vars
  # Nor is an object that a partial clone lacks fetched here, so it parks
  # nothing. A git too old to know the variable still fetches it.
  export GIT_NO_LAZY_FETCH=1
  [ -n "$bundle_common" ] && [ "$(git_common "$spec_dir")" = "$bundle_common" ] \
    && [ "$(git_common "$repo_root")" = "$bundle_common" ] || return 1
  # Where the bundle's tasks.md sits in that repository's trees.
  bundle_path=$(git -C "$spec_dir" rev-parse --show-prefix 2>/dev/null) || return 1
  bundle_path=${bundle_path}tasks.md
  parked_why=""
  # Asking for the type reads each tip, so a lost commit or a broken ref is an
  # error or a line of its own. A symbolic ref that leads to no commit is left
  # out, so only 1 passes here: not symbolic, or no such ref.
  for bp_ref in "refs/heads/$1" "refs/remotes/origin/$1"; do
    bp_rc=0
    git -C "$repo_root" symbolic-ref --quiet "$bp_ref" >/dev/null 2>&1 || bp_rc=$?
    [ "$bp_rc" -eq 1 ] || return 1
  done
  bp_refs=$(git -C "$repo_root" for-each-ref --format='%(objecttype) %(refname)' \
    "refs/heads/$1" "refs/remotes/origin/$1" 2>&1) || return 1
  case $bp_refs in
    "commit refs/heads/$1") [ -z "$gh_state" ] && [ "$pr_unread$remotes_unread" = 00 ] || return 1 ;;
    "commit refs/remotes/origin/$1" | "commit refs/heads/$1
commit refs/remotes/origin/$1") ;;
    *) return 1 ;;
  esac
  case $gh_state in '' | OPEN) ;; *) return 1 ;; esac
  # HEAD stands in for a main that is not here, and may hold the task's work. A
  # base that is no commit id and that git finds no ref for is no answer either.
  [ "$base" != HEAD ] || return 1
  case $(base_ref) in
    "refs/heads/$1" | refs/remotes/*"/$1") return 1 ;;
    '') case $base in *[!0-9a-f]*) return 1 ;; esac ;;
  esac
  for bp_ref in $bp_refs; do
    case $bp_ref in
      commit) continue ;;
      refs/heads/*) bp_base=$base_rev ;;
      *) bp_base=$park_refs ;;
    esac
    # shellcheck disable=SC2086 # a list of refs
    bp_count=$(git -C "$repo_root" rev-list --count "$bp_ref" --not $bp_base 2>/dev/null) || return 1
    case $bp_count in 0) continue ;; '' | *[!0-9]*) return 1 ;; esac
    bp_why=$(ref_parked "$bp_ref" "$2") || return 1
    parked_why=${parked_why:-$bp_why}
  done
  [ -n "$parked_why" ] || return 1
  # Any other remote's copy with commits is work this checkout does not follow.
  # A ref git warns about ends its warning's line with the name, and counts too.
  bp_refs=$(git -C "$repo_root" for-each-ref --format='%(refname)' refs/remotes 2>&1) || return 1
  bp_refs=$(printf '%s\n' "$bp_refs" | awk -v s="/$1" -v o="refs/remotes/origin/$1" \
    '$NF != o && substr($NF, length($NF) - length(s) + 1) == s { print $NF }')
  for bp_ref in $bp_refs; do
    # shellcheck disable=SC2086 # a list of refs
    bp_count=$(git -C "$repo_root" rev-list --count "$bp_ref" --not $park_refs 2>/dev/null) || return 1
    [ "$bp_count" = 0 ] || return 1
  done
  printf '%s\n' "$parked_why"
)

# Membership test: is commit $1 on base's first-parent mainline? Used by the
# branch-merged check below to tell a stale zero-commit fork (tip ON the line)
# from genuinely merged work (tip OFF it). The first-parent commit list is
# computed at most ONCE per repository and cached (load_repo resets it) —
# without this the rev-list would re-walk the whole mainline for every task
# branch reachable from base, making the check O(tasks × history).
tip_on_first_parent() {
  if [ "$fp_loaded" -eq 0 ]; then
    fp_commits=$(git -C "$repo_root" rev-list --first-parent "$base_rev" 2>/dev/null)
    fp_loaded=1
  fi
  printf '%s\n' "$fp_commits" | grep -qx "$1"
}

# The repos file: <index><TAB><root>, index 0 the work repository; a task's
# key indexes it. Each alias resolves once, and aliases naming one checkout
# (the work repository's included) share its index, so a repository's
# evidence is read once. Lines of the aliases file: <alias><TAB><key><TAB><reason>.
repos="$scratch/repos"
aliases="$scratch/aliases"
printf '0\t%s\n' "$work_root" >"$repos"
: >"$aliases"
canon() { (cd -P -- "$1" 2>/dev/null && pwd -P); }
if [ -n "$work_root" ]; then
  work_canon=$(canon "$work_root") || work_canon=$work_root
else
  work_canon=""
fi
next_index=1
resolve_alias() {
  ra_hit=$(awk -F"$TAB" -v a="$1" '$1 == a { print $2 "\t" $3; exit }' "$aliases")
  if [ -n "$ra_hit" ]; then
    ra_key=${ra_hit%%"$TAB"*}
    ra_reason=${ra_hit#*"$TAB"}
    return 0
  fi
  ra_reason=-
  # The registry seam: any failure to answer is the alias resolving to
  # nothing, never a fallback to the work repository (REQ-F1.5).
  ra_raw=""
  ra_root=""
  if ra_raw=$(/bin/sh "$script_dir/resolve-work-repo.sh" "$spec_dir" --repository "$1" </dev/null 2>"$scratch/resolve.err") \
    && [ -n "$ra_raw" ] && ra_root=$(canon "$ra_raw"); then
    if [ "$ra_root" = "$work_canon" ]; then
      ra_key=0
    else
      # ENVIRON, not -v: -v would escape-process a backslash in the path.
      ra_key=$(OS_ROOT=$ra_root awk -F"$TAB" '$2 == ENVIRON["OS_ROOT"] { print $1; exit }' "$repos")
      if [ -z "$ra_key" ]; then
        ra_key=$next_index
        next_index=$((next_index + 1))
        printf '%s\t%s\n' "$ra_key" "$ra_root" >>"$repos"
      fi
    fi
  else
    ra_key=u
    ra_reason=$(tr '\n' ' ' <"$scratch/resolve.err" 2>/dev/null | tr -d '\000-\037\177')
    ra_reason=${ra_reason% }
    if [ -z "$ra_reason" ] && [ -n "$ra_raw" ]; then
      ra_reason="the registry's checkout for it is not a readable directory"
    fi
    [ -n "$ra_reason" ] || ra_reason="the work-repository registry has no live entry for it"
  fi
  printf '%s\t%s\t%s\n' "$1" "$ra_key" "$ra_reason" >>"$aliases"
}

# The task list: <order><TAB><id><TAB><key><TAB><deps>, each task's line,
# foreign references and unread token in the deps file, plus one note per
# field-bearing task in the field file: <id><TAB><class><TAB><value><TAB><reason>.
list="$scratch/list"
fields="$scratch/fields"
depinfo="$scratch/deps"
: >"$list"
: >"$depinfo"
: >"$fields"
order=0
while IFS="$TAB" read -r id d_line deps d_far d_bad d_raw; do
  [ -n "$id" ] || continue
  [ "$deps" != - ] || deps=""
  printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$d_line" "$d_far" "$d_bad" "$d_raw" >>"$depinfo"
  order=$((order + 1))
  key=0
  if [ "$per_task" -eq 1 ]; then
    frec=$(spec_parse_repository_field "$repo_map" "$id")
    if [ -n "$frec" ]; then
      fclass=${frec%%"$TAB"*}
      fval=${frec#*"$TAB"}
      case $fclass in
        alias)
          resolve_alias "$fval"
          key=$ra_key
          ;;
        duplicate)
          key=u
          ra_reason="the task carries more than one Repository: field"
          ;;
        *)
          key=u
          ra_reason="the value is not a single alias in the identifier grammar"
          ;;
      esac
      [ "$key" != u ] && ra_reason=-
      printf '%s\t%s\t%s\t%s\n' "$id" "$fclass" "$fval" "$ra_reason" >>"$fields"
    elif [ -z "$work_root" ]; then
      key=u
      printf '%s\tnone\t\t%s\n' "$id" "$work_reason" >>"$fields"
    fi
  fi
  printf '%s\t%s\t%s\t%s\n' "$order" "$id" "$key" "$deps" >>"$list"
done <<EOF
$tasks
EOF

# Task ids are matched as text: awk compares two number-like fields as
# numbers, which makes 1.1 and 1.10 one task.

# note_malformed: surface task $id's Dependencies line when the shared
# tokenizer could not read all of it.
note_malformed() {
  OS_ID=$id awk -F"$TAB" '($1 "") == ENVIRON["OS_ID"] "" && $4 !~ /^\((ok|none|twice)\)$/ { print "malformed-deps\t" $1 "\t" $5; exit }' "$depinfo"
}

# far_task <plan>/<id> — the state of another plan's task, in far: completed,
# another state, or, with far_ok 0, why it cannot be told. The other plan is
# derived whole by a second run of this engine, once, over the pull requests
# already read, so its own version and repositories decide its state. That run
# looks no further afield: only completion counts here, and completion rests on
# no dependency.
far_task() {
  ft_plan=${1%%/*}
  ft_id=${1#*/}
  ft_out="$scratch/far-$ft_plan"
  far_ok=0
  if [ ! -f "$ft_out" ]; then
    if [ -L "$spec_home/$ft_plan" ] || [ -L "$spec_home/$ft_plan/tasks.md" ]; then
      far="the plan $ft_plan is a symbolic link, which could lead outside this spec root"
      return 0
    fi
    if [ ! -f "$spec_home/$ft_plan/tasks.md" ]; then
      far="there is no plan $ft_plan beside this one"
      return 0
    fi
    "$script_dir/orchestrate-state.sh" --for-plan "$pr_reads" "$spec_home/$ft_plan" >"$ft_out" 2>/dev/null </dev/null \
      || echo unreadable >"$ft_out"
  fi
  far=$(awk -F"$TAB" -v i="$ft_id" '
    $1 == "unreadable" { broken = 1 }
    $1 == "task" && ($2 "") == i "" { st = $3 }
    ($1 == "degraded" && $2 != "repository") || ($1 == "withheld" && ($2 "") == i "" && $3 == "own") { cut = 1 }
    END {
      if (st == "completed") print st
      else if (broken) print "?its state could not be derived"
      else if (st == "") print "?that plan has no such task"
      else if (cut) print "?its pull requests could not be read"
      else if (st == "repository-unresolved") print "?its repository does not resolve here"
      else print st
    }' "$ft_out")
  case $far in
    \?*) far=${far#\?} ;;
    *) far_ok=1 ;;
  esac
}

# derive_task <order> <key> — the evidence-only verdict for task $id (set by
# the caller, as note_malformed reads it too), read from the repository load_repo
# last pointed the helpers at.
derive_task() {
  order=$1
  branch="planwright/$spec_id/task-$id"

  br_merged=0
  br_commits=0
  if branch_exists "$branch"; then
    ahead=$(git -C "$repo_root" rev-list --count "$base_rev..refs/heads/$branch" 2>/dev/null || echo 0)
    if [ "$ahead" -gt 0 ]; then
      # Unique commits not yet in base → in-flight work.
      br_commits=1
    else
      # Tip reachable from base. A tip strictly behind base is merged work; a
      # tip sitting exactly at base is a zero-commit dispatch branch (the
      # branch-create → first-commit window, D-3) — not completion evidence,
      # so the marker/trailer/deps decide. (A reachable tip equal to base is
      # also how a fast-forward merge looks; the trailer carries completion
      # there, REQ-C1.1.)
      btip=$(git -C "$repo_root" rev-parse --verify --quiet "refs/heads/$branch" 2>/dev/null || echo "")
      basetip=$(git -C "$repo_root" rev-parse --verify --quiet "$base_rev" 2>/dev/null || echo "")
      # A tip strictly behind base is merged work ONLY if it entered base through
      # a merge — i.e. it sits OFF base's first-parent mainline. A tip that is
      # itself a commit on base's first-parent line is a zero-commit dispatch
      # branch forked at an older base that never advanced: base moved past it,
      # but no work ever merged. Treating that as completed would mis-derive a
      # crashed pre-first-commit dispatch (it must revert to ready / be held by a
      # fresh marker, D-3), so the marker/deps decide instead. A genuinely merged
      # branch deleted after merge never reaches here (branch_exists is false; the
      # trailer carries completion); an ff-merged branch's tip lands on the
      # first-parent line, where the trailer (REQ-C1.4) is the completion anchor.
      if [ -n "$btip" ] && [ -n "$basetip" ] && [ "$btip" != "$basetip" ] \
        && ! tip_on_first_parent "$btip"; then
        br_merged=1
      fi
    fi
  fi

  trailer_done=0
  case "$reachable_ours" in
    *" $id "*) trailer_done=1 ;;
  esac

  gh_state=$(gh_state_for "$branch")
  pr_merged=0
  pr_open=0
  pr_elsewhere=0
  [ "$gh_state" = MERGED ] && pr_merged=1
  [ "$gh_state" = OPEN ] && pr_open=1
  [ "$gh_state" = MERGED-ELSEWHERE ] && pr_elsewhere=1

  body_done=0
  case "$body_ours" in
    *" $id "*) body_done=1 ;;
  esac

  # Fresh runtime marker: only consulted as in-progress evidence, and only
  # meaningful while the branch carries no commits, or only a parked entry;
  # other branch evidence supersedes it. A stale or malformed marker holds
  # nothing: the task derives from its other evidence.
  marker_fresh=0
  while IFS= read -r marker_dir; do
    [ -n "$marker_dir" ] || continue
    marker_file="$marker_dir/$id"
    # A symlink at the marker path is never a legitimate marker (the writer emits
    # a regular file); refuse it rather than follow it outside the tree (REQ-F1.1
    # path containment, closing the read-time symlink swap).
    [ -f "$marker_file" ] && [ ! -L "$marker_file" ] || continue
    # Containment: the resolved marker must sit under its base dir.
    base_real=$(cd "$marker_dir" 2>/dev/null && pwd -P) || base_real=""
    file_real=$(cd "$(dirname "$marker_file")" 2>/dev/null && pwd -P) || file_real=""
    [ -n "$base_real" ] && [ "$file_real" = "$base_real" ] || continue
    mts=$(cat "$marker_file" 2>/dev/null)
    case "$mts" in
      '' | *[!0-9]*) continue ;; # malformed timestamp → no hold (fail safe)
    esac
    # Fresh iff the marker time is within ±threshold of now. A small forward
    # clock skew (marker slightly in the future) still reads fresh; a marker
    # far in the future is anomalous and, like a far-past one, holds nothing
    # — the fail-safe bias (the task reverts to Ready, re-dispatchable; the
    # lock + live-truth selection guard double-dispatch separately).
    delta=$((now - mts))
    if [ "${delta#-}" -le "$threshold_sec" ]; then
      marker_fresh=1
      break
    fi
  done <<EOF
$marker_dirs
EOF

  # The last in-progress arm, probed only when no other evidence decides the
  # task: every arm above outranks it, and a kept squash-merged head branch
  # stays ahead of base for good, so walking it otherwise would change nothing.
  # Checking only the local branch's absence of work keeps a zero-commit local
  # dispatch branch from masking commits pushed elsewhere.
  rbr_commits=0
  if [ "$br_commits" -eq 0 ] && [ "$br_merged" -eq 0 ] && [ "$trailer_done" -eq 0 ] \
    && [ "$pr_merged" -eq 0 ] && [ "$body_done" -eq 0 ] && [ "$pr_open" -eq 0 ] \
    && [ "$pr_elsewhere" -eq 0 ] && [ "$marker_fresh" -eq 0 ] && remote_branch_ahead "$branch"; then
    rbr_commits=1
  fi

  evstate=unresolved
  # Non-empty placeholder: tab is an IFS-whitespace char, so an empty interior
  # field would collapse on read and shift the columns. Pass 2 overwrites this
  # for unresolved tasks (deps-met / deps-unmet).
  evidence=pending
  contra=0
  # Work held in progress by a branch whose latest PR was closed unmerged, or
  # whose PR was merged into another branch: the record naming that PR.
  hr_tag=""
  [ "$gh_state" = CLOSED ] && hr_tag=closed-pr
  [ "$gh_state" = MERGED-ELSEWHERE ] && hr_tag=merged-elsewhere
  if [ -n "$hr_tag" ]; then
    printf '%s\t%s\t%s\n' "$id" "$hr_tag" "$(printf '%s\n' "$gh_lines" \
      | awk -F"$TAB" -v b="$branch" -v s="$gh_state" '$1 == b && $2 == s { print $3; exit }')" >>"$scratch/held-prs"
  fi
  if [ "$br_merged" -eq 1 ]; then
    evstate=completed
    evidence="branch-merged"
  elif [ "$trailer_done" -eq 1 ]; then
    evstate=completed
    evidence=trailer
  elif [ "$pr_merged" -eq 1 ]; then
    evstate=completed
    evidence="pr-merged"
  elif [ "$body_done" -eq 1 ]; then
    evstate=completed
    evidence="pr-body"
  elif [ "$marker_fresh" -eq 0 ] && [ "$br_commits$rbr_commits$pr_open$pr_elsewhere" != 0000 ] \
    && parked_why=$(branch_parked "$branch" "$id"); then
    evstate=parked
    evidence="awaiting-input"
    printf '%s\t%s\n' "$id" "$(spec_parse_printable "$parked_why" '(unprintable)')" >>"$scratch/parked"
  elif [ "$br_commits" -eq 1 ]; then
    evstate=in-progress
    evidence="branch-commits"
  elif [ "$pr_open" -eq 1 ]; then
    evstate=in-progress
    evidence="pr-open"
  elif [ "$pr_elsewhere" -eq 1 ]; then
    evstate=in-progress
    evidence="pr-merged-elsewhere"
  elif [ "$marker_fresh" -eq 1 ]; then
    evstate=in-progress
    evidence="marker-fresh"
  elif [ "$rbr_commits" -eq 1 ]; then
    evstate=in-progress
    evidence="remote-branch-commits"
  fi

  # Contradiction: git ground truth says completed (a merged branch or a
  # reachable trailer) while gh still reports the PR OPEN. The two signals
  # disagree; git wins (state stays completed) but the disagreement is surfaced.
  if { [ "$br_merged" -eq 1 ] || [ "$trailer_done" -eq 1 ]; } && [ "$pr_open" -eq 1 ]; then
    contra=1
  fi

  # Completion-annotation evidence (output-hygiene Task 7, D-5, REQ-E1.2): for a
  # completed task, the PR number + merge date the reconcile stamps as
  # `Completed · PR #<n> merged <YYYY-MM-DD>`, read here while the helpers
  # still point at the task's own repository. Order: the gh merged-PR batch
  # already fetched (number + mergedAt, no new per-task query); else a local
  # branch-tip date (branch evidence, no PR number); else nothing — the reconcile
  # then leaves the annotation untouched. gh/git output is validated as data
  # (REQ-F1.1): a non-numeric PR or a non-ISO date is dropped, never an invented
  # value.
  c_pr=""
  c_date=""
  if [ "$evstate" = completed ]; then
    c_branch="planwright/$spec_id/task-$id"
    # The canonical `PR #<n> merged <date>` form requires BOTH the PR number and
    # gh's own merge date from the batch. A PR number without a valid gh merge
    # date does NOT become a full stamp paired with some other date (a branch-tip
    # date is not the merge date): drop the number and fall to the degraded
    # date-only path below, so the annotation never misrepresents its evidence.
    c_ghinfo=$(gh_prinfo_for "$c_branch")
    if [ -n "$c_ghinfo" ]; then
      c_ghpr=${c_ghinfo%%"$TAB"*}
      c_ghmerged=${c_ghinfo#*"$TAB"}
      c_ghdate=${c_ghmerged%%T*} # ISO 8601 date part
      case "$c_ghpr" in
        '' | *[!0-9]*) c_ghpr="" ;;
      esac
      if [ -n "$c_ghdate" ] && ! printf '%s\n' "$c_ghdate" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
        c_ghdate=""
      fi
      if [ -n "$c_ghpr" ] && [ -n "$c_ghdate" ]; then
        c_pr=$c_ghpr
        c_date=$c_ghdate
      fi
    fi
    # Degraded branch-evidence date (date-only, NO PR number) when the gh batch
    # did not yield a full stamp. A branch that no longer exists (merged and
    # deleted) yields no date -> the reconcile leaves the annotation untouched.
    if [ -z "$c_date" ] && branch_exists "$c_branch"; then
      # $c_branch is a REVISION here, not a pathspec, so no `--` terminator (it
      # would make git read the branch name as a path and find nothing). Safe
      # unquoted-of-options: the name is grammar-validated (planwright/<spec>/
      # task-<id>) so it can neither begin with `-` nor carry a metacharacter.
      c_bd=$(git -C "$repo_root" log -1 --format=%cs "refs/heads/$c_branch" 2>/dev/null) || c_bd=""
      if printf '%s\n' "$c_bd" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
        c_date=$c_bd
      fi
    fi
  fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$order" "$id" "$evstate" "$evidence" "$contra" \
    "${c_pr:--}" "${c_date:--}" "$2" "$deps" >>"$work"
}

# label_of_key <key> — how a repository is named in a record: the first
# alias naming it, `-` for the work repository when no alias does.
label_of_key() {
  lk=$(awk -F"$TAB" -v k="$1" '$2 == k { printf "%s", $1; exit }' "$aliases")
  printf '%s' "${lk:--}"
}

# Derive repository by repository, each read once. A base that does not
# resolve is a misconfiguration, not a transient failure: in the work
# repository it fails the derivation closed, as it always has; in an aliased
# repository its tasks derive repository-unresolved, so tasks elsewhere keep
# deriving. A failed gh probe is transient: on a bundle naming no repository
# it is the bundle-wide record it always was; per task it fails only the
# tasks its repository holds.
failed=" "
unreadable=" "
# shellcheck disable=SC2013 # keys are digits; a while-read would hand stdin to git and gh
for key in $(awk -F"$TAB" '$3 != "u" && !seen[$3]++ { print $3 }' "$list"); do
  root=$(awk -F"$TAB" -v k="$key" '$1 == k { print $2; exit }' "$repos")
  lr=0
  if [ "$per_task" -eq 0 ]; then
    load_repo "$root" || lr=$?
  elif [ "$key" = 0 ] && [ "$(label_of_key 0)" = - ]; then
    load_repo "$root" "the work repository" || lr=$?
  else
    load_repo "$root" "repository $(label_of_key "$key")" || lr=$?
  fi
  pr_unread=0
  [ "$lr" -ne 3 ] || pr_unread=1
  if [ "$lr" -eq 2 ] && [ "$per_task" -eq 1 ] && [ "$key" != 0 ]; then
    unreadable="$unreadable$key "
    continue
  elif [ "$lr" -eq 3 ]; then
    if [ "$per_task" -eq 0 ]; then
      printf 'degraded%sgh%sgh query failed; deriving git-only\n' "$TAB" "$TAB"
    else
      failed="$failed$key "
      printf 'degraded%srepository%s%s%sgh query failed; deriving git-only\n' "$TAB" "$TAB" "$(label_of_key "$key")" "$TAB"
    fi
  elif [ "$lr" -ne 0 ]; then
    exit 2
  fi
  while IFS="$TAB" read -r t_order t_id t_key t_deps; do
    [ "$t_key" = "$key" ] || continue
    id=$t_id
    deps=$t_deps
    note_malformed
    # Its git calls, and what they start, must not read the list.
    derive_task "$t_order" "$t_key" </dev/null
  done <"$list"
done
while IFS="$TAB" read -r t_order t_id t_key t_deps; do
  if [ "$t_key" != u ]; then
    case "$unreadable" in
      *" $t_key "*) ;;
      *) continue ;;
    esac
    OS_ID=$t_id awk -F"$TAB" -v OFS="$TAB" \
      '($1 "") == ENVIRON["OS_ID"] "" { $4 = "its checkout'"'"'s base ref does not resolve to a commit" } { print }' \
      "$fields" >"$fields.new" && mv "$fields.new" "$fields" || exit 2
  fi
  id=$t_id
  deps=$t_deps
  note_malformed
  case $(awk -F"$TAB" -v i="$t_id" '($1 "") == i "" { print $2; exit }' "$fields") in
    duplicate) ev=alias-duplicate ;;
    malformed) ev=alias-malformed ;;
    none) ev="work-repository-unresolved" ;;
    *) ev=alias-unresolved ;;
  esac
  printf '%s\t%s\trepository-unresolved\t%s\t0\t-\t-\tu\t%s\n' "$t_order" "$t_id" "$ev" "$deps" >>"$work"
done <"$list"
sort -n -k1,1 "$work" >"$scratch/sorted" || exit 2

# Build the completed set, then emit the final stream in file order.
# Unresolved tasks resolve to ready (every dependency completed) or blocked (a
# dependency is not). Per task, a task whose repository failed is withheld, and
# so is a not-yet-started task whose direct dependency's repository failed.
completed=$(awk -F"$TAB" '$3=="completed"{print $2}' "$work" | tr '\n' ' ')
all_ids=$(awk -F"$TAB" '{print $2}' "$work" | tr '\n' ' ')
failed_ids=$(awk -F"$TAB" -v f="$failed" 'index(f, " " $8 " ") { print $2 }' "$work" | tr '\n' ' ')

while IFS="$TAB" read -r _ id evstate evidence contra c_pr c_date key deps; do
  [ -n "$id" ] || continue
  case "$evstate" in
    completed | in-progress | parked | repository-unresolved)
      st=$evstate
      ev=$evidence
      ;;
    *)
      # A dependency is met only by completion that could be read: an unread
      # token, a task that does not exist and another plan that cannot be
      # derived each hold the task, and say so in a dep-hold record.
      met=1
      unread=0
      : >"$scratch/holds"
      hold() { printf 'dep-hold%s%s%s%s%s%s%s%s\n' "$TAB" "$id" "$TAB" "$1" "$TAB" "$d_line" "$TAB" "$2" >>"$scratch/holds"; }
      d_rec=$(OS_ID=$id awk -F"$TAB" '($1 "") == ENVIRON["OS_ID"] "" { print $2 "\t" $3 "\t" $4; exit }' "$depinfo")
      d_line=${d_rec%%"$TAB"*}
      d_rec=${d_rec#*"$TAB"}
      d_far=${d_rec%%"$TAB"*}
      d_bad=${d_rec#*"$TAB"}
      case $d_bad in
        '(ok)') ;;
        '(none)')
          unread=1
          hold no-line "it has no dependency line"
          ;;
        '(twice)')
          unread=1
          hold two-lines "it has two dependency lines"
          ;;
        *)
          unread=1
          hold unreadable "its dependency line cannot be read at '$d_bad'"
          ;;
      esac
      for d in $deps; do
        case " $completed " in
          *" $d "*) continue ;;
        esac
        met=0
        case " $all_ids " in
          *" $d "*) ;;
          *)
            unread=1
            hold no-such-task "its dependency line names Task $d, which this plan does not have"
            ;;
        esac
      done
      [ "$d_far" != - ] || d_far=""
      for d in $d_far; do
        if [ -n "$for_plan" ]; then
          met=0
          continue
        fi
        far_task "$d"
        [ "$far" != completed ] || continue
        met=0
        if [ "$far_ok" -eq 1 ]; then
          hold other-plan "it waits for ${d%%/*} Task ${d#*/}, which is $far"
        else
          unread=1
          hold other-plan-unreadable "it waits for ${d%%/*} Task ${d#*/}, which cannot be read: $far"
        fi
      done
      if [ "$unread" -eq 1 ]; then
        st=blocked
        ev="deps-unreadable"
      elif [ "$met" -eq 1 ]; then
        st=ready
        ev="deps-met"
      else
        st=blocked
        ev="deps-unmet"
      fi
      ;;
  esac
  printf 'task%s%s%s%s%s%s\n' "$TAB" "$id" "$TAB" "$st" "$TAB" "$ev"
  case "$st:$ev" in
    blocked:*) cat "$scratch/holds" ;;
    parked:*)
      printf 'dep-hold%s%s%sparked%s-%sit is parked under Awaiting input on its branch: %s\n' "$TAB" "$id" "$TAB" "$TAB" "$TAB" \
        "$(OS_ID=$id awk -F"$TAB" '($1 "") == ENVIRON["OS_ID"] "" { print $2; exit }' "$scratch/parked")"
      ;;
    in-progress:branch-commits | in-progress:remote-branch-commits | in-progress:pr-merged-elsewhere)
      awk -F"$TAB" -v i="$id" '($1 "") == i "" { print $2 "\t" i "\t" $3; exit }' "$scratch/held-prs"
      ;;
  esac
  if [ "$per_task" -eq 1 ]; then
    frec=$(awk -F"$TAB" -v i="$id" '($1 "") == i "" { print $2 "\t" $3 "\t" $4; exit }' "$fields")
    if [ -n "$frec" ]; then
      fclass=${frec%%"$TAB"*}
      frest=${frec#*"$TAB"}
      fval=${frest%%"$TAB"*}
      freason=${frest#*"$TAB"}
      [ "$fclass" != alias ] || printf 'repository%s%s%s%s\n' "$TAB" "$id" "$TAB" "$fval"
      if [ "$st" = repository-unresolved ]; then
        printf 'repository-unresolved%s%s%s%s%s%s\n' "$TAB" "$id" "$TAB" "$fval" "$TAB" "$freason"
      fi
    fi
  fi
  if [ "$contra" = 1 ]; then
    printf 'contradiction%s%s%scompletion attested in git but the PR is still open\n' \
      "$TAB" "$id" "$TAB"
  fi
  if [ "$per_task" -eq 1 ]; then
    case "$failed" in
      *" $key "*)
        printf 'withheld%s%s%sown%s%s\n' "$TAB" "$id" "$TAB" "$TAB" "$(label_of_key "$key")"
        ;;
      *)
        if [ "$st" = ready ] || [ "$st" = blocked ]; then
          for d in $deps; do
            case " $failed_ids " in
              *" $d "*)
                dkey=$(awk -F"$TAB" -v i="$d" '($2 "") == i "" { print $8; exit }' "$work")
                printf 'withheld%s%s%sdependency%s%s\n' "$TAB" "$id" "$TAB" "$TAB" "$(label_of_key "$dkey")"
                break
                ;;
            esac
          done
        fi
        ;;
    esac
  fi

  # The completion stamp pass 1 read from the task's own repository: emitted
  # only when there is something to stamp.
  [ "$c_pr" != - ] || c_pr=""
  [ "$c_date" != - ] || c_date=""
  if [ "$st" = completed ] && { [ -n "$c_pr" ] || [ -n "$c_date" ]; }; then
    printf 'completion%s%s%s%s%s%s\n' "$TAB" "$id" "$TAB" "$c_pr" "$TAB" "$c_date"
  fi
done <"$scratch/sorted"
