#!/usr/bin/env bash
# release-publish.sh — cut the annotated release tag and the GitHub Release for
# an approved (merged) release proposal (autopilot-reflex Task 4; D-4, D-6, D-8;
# REQ-D1.1..REQ-D1.7). The mechanical half of the release ceremony: the human
# has already approved by merging the release PR; this script carries the work
# to the gate's edge and stops (autopilot-reflex step 2). It PERFORMS the tag +
# Release; it never merges and never marks anything ready.
#
# What it does, in order (nothing mutates until every gate passes — REQ-D1.3):
#   1. Resolve the version of truth (the `version_file` knob) and the release-
#      merge SHA — the commit where that version landed on `main`, never HEAD
#      (D-6, REQ-D1.2). The target version is re-read from that commit's tree.
#   2. Enforce every safety gate, refusing WITHOUT side effects on any failure:
#      clean working tree; local `main` synced with `origin/main`; the target
#      tag absent locally and on `origin` (idempotency); the target strictly
#      greater than the latest release tag (monotonicity; vacuous on the first
#      release); GitHub CI green on the release SHA, checked against the real
#      external state via `gh` (REQ-D1.3); main not red, where main carries
#      .github/workflows/ci.yml (scripts/main-ci-state.sh: the newest decided
#      push run of it on main; an unreadable state, or a newer run that was
#      run again and has no result yet, refuses); and, in a tree carrying
#      core/, a
#      version the core can be built at (one -prerelease or +build suffix,
#      not both) and the release commit's core/release.sha256 matching a fresh
#      reproducible build (its own scripts/check-core-pin.sh against the
#      previous release tag, or, on a first release, the release commit's
#      parent). Idempotency exception: a tag already pushed whose GitHub
#      Release is absent (a partial publish) resumes by
#      creating the Release rather than refusing. On that resume the tag is first
#      HARDENED (release-hardening REQ-B1.1/B1.2, D-3): the ORIGIN tag object is
#      fetched into a reserved verification ref (never the same-named local tag),
#      its target commit is asserted to equal the recomputed release SHA, and its
#      signature is re-verified keyed off the origin tag's own signedness — the
#      creation gates and the tag create+push stay skipped. And a resume that
#      finds the Release already present but the merged release PR still
#      `autorelease: pending` performs only the step-4a release-branch advance,
#      the idempotent relabel (REQ-B1.4, D-12) and the step-6 re-run, rather
#      than dying "already published" and
#      leaving release-please deadlocked.
#   3. Create the annotated tag on the release SHA, signing per the
#      `require_signed_tags` knob (`auto`/`require`/`never`, D-4/REQ-D1.4).
#      Signing is delegated ENTIRELY to the repo's git config (`gpg.format`,
#      `user.signingkey`, `gpg.ssh.program`) — no signer is named here. A signed
#      tag is verified (`git tag -v`) before it is pushed (REQ-D1.5).
#   4. Push the tag, then create the GitHub Release from the version's
#      CHANGELOG.md section, attached to the pushed tag (`gh release create
#      --verify-tag`, or the core's push and release-create verbs once it
#      reports them live), never a tag `gh` creates itself (REQ-D1.7).
#   4a. Where the release commit's marketplace entry for its own plugin follows
#      the release branch (names release-lib.sh's RL_RELEASE_BRANCH as its ref
#      and pins no commit), fast-forward that branch on origin to the tag's
#      commit, or create it there when origin has none, so a marketplace
#      install delivers the release just published and never an unpublished
#      one. Either is a plain push, which forces and deletes nothing. A tag
#      origin does not hold at the release commit, a move that is not a
#      fast-forward, or manifests that cannot be read leaves the branch alone
#      and fails the run after steps 5 and 6; a re-run retries it.
#   5. Relabel the merged release PR at the release SHA from `autorelease:
#      pending` to `autorelease: tagged` (create-if-missing; the core's
#      pr-write verb once live), so release-
#      please's own label tracking stays in sync with the tag/window tracker
#      above and it never deadlocks on a stale `pending` label (issue #173).
#      Best-effort: a failure here degrades to a stderr warning, never a
#      refusal — the tag and Release are already the ceremony's real output.
#   6. Re-run the window-lock check on each open pull request whose latest run
#      of it failed, so none stays red from the window once the tag lands.
#      Best-effort like step 5, and skipped where the repository has no lock.
#
# Security posture (doctrine/security-posture.md, framework-script rules):
# version strings are validated against the SemVer grammar before any use in a
# tag name or comparison; the `version_file` selector is treated as data
# (scripts/release-lib.sh), never executed. No signing material ever enters CI —
# signing is a local, human-gated act (D-4).
#
# Usage: release-publish.sh
#   Run inside the repo, on a checkout of `main` synced with `origin/main`,
#   after the release PR has merged. Exit 0 on a completed (or resumed) publish;
#   1 on a gate refusal or an operational error (the message names the gate),
#   and also when the tag and Release are published but step 4a could not
#   create or move the release branch (the last line says so; a re-run retries
#   it);
#   2 on a usage error.

set -u
# LC_ALL=C below is for this script's own parsing only: git hooks run under the
# caller's locale (C.UTF-8 when it sets none), since a C locale breaks UTF-8
# file names in the hooked tools.
if [ -n "${LC_ALL:-}" ]; then
  hook_lc_all=$LC_ALL
elif [ -n "${LC_CTYPE:-}${LANG:-}" ]; then
  hook_lc_all=
else
  hook_lc_all=C.UTF-8
fi
hook_run() {
  if [ -n "$hook_lc_all" ]; then
    env LC_ALL="$hook_lc_all" "$@"
  else
    env -u LC_ALL "$@"
  fi
}
hook_git() { hook_run git "$@"; }
LC_ALL=C
export LC_ALL
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd)
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "release-publish.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 1
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 1
# shellcheck source=scripts/release-lib.sh
. "$script_dir/release-lib.sh"

# The tag push, the Release creation and the release PR's relabel go through
# the core's typed verbs once the core reports them live, and run here until
# then; a core that cannot be started reads as not live. Asked once, at the
# first of those acts, so a refused run never starts the core.
core="$script_dir/../libexec/planwright"
verbs_live=''
core_live() {
  if [ -z "$verbs_live" ]; then
    verbs_live=no
    if [ -x "$core" ] && [ "$("$core" verbs-live 2>/dev/null)" = live ]; then
      verbs_live=yes
    fi
  fi
  [ "$verbs_live" = yes ]
}
repo_nwo() {
  gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null
}
push_tag() {
  if core_live; then
    local nwo
    nwo=$(repo_nwo) && [ -n "$nwo" ] || return 1
    hook_run "$core" verb push --repo "$nwo" --tag "$1"
  else
    hook_git push origin "refs/tags/$1"
  fi
}
create_release() {
  if core_live; then
    local nwo
    nwo=$(repo_nwo) && [ -n "$nwo" ] || return 1
    "$core" verb release-create --repo "$nwo" --tag "$1" --title "$1" --notes-file "$2"
  else
    gh release create "$1" --verify-tag --title "$1" --notes-file "$2"
  fi
}
# relabel_pr <owner/name> <number> <label>: the merged release PR, pending to
# <label>.
relabel_pr() {
  if core_live; then
    "$core" verb pr-write --repo "$1" --pr "$2" --add-label "$3" --remove-label "autorelease: pending"
  else
    gh pr edit "$2" --add-label "$3" --remove-label "autorelease: pending"
  fi
}

MAIN_REF="main"
ORIGIN_MAIN_REF="origin/main"

# The release-window lock check is RED BY DESIGN on `main` throughout the untagged
# window and is a MERGE gate, never a PUBLISH gate, so the CI gate below must not
# count it (gating publish on it would deadlock). The carve-out — now
# workflow-scoped (a CheckRun named `window-lock` whose owning workflow is
# `release-window`; REQ-C1.3) — lives in the shared rl_ci_state primitive
# (release-lib.sh), which release-arm.sh calls too, so the two agree by
# construction on the release-gating verdict (D-4, REQ-C1.2). The prior inline
# `ci_green`/RELEASE_WINDOW_CHECK evaluator is retired in favor of it.

die() {
  # die <gate-or-context> — refuse, naming the gate, without side effects. Echo
  # discipline is the caller's job: any untrusted value (a version/config string)
  # interpolated into $1 is passed through sanitize_printable first, so a control
  # byte in a rejected value cannot drive the terminal (security-posture.md).
  echo "release-publish: $1" >&2
  exit 1
}

if [ "$#" -gt 0 ]; then
  echo "release-publish: usage: release-publish.sh (no arguments)" >&2
  exit 2
fi

command -v git >/dev/null 2>&1 || die "git is required"
command -v gh >/dev/null 2>&1 || die "gh is required (GitHub CI check + Release creation)"
command -v jq >/dev/null 2>&1 || die "jq is required (GitHub CI check parsing)"

git rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository"

# --- CI-gate policy knob (D-7, REQ-G1.3) ------------------------------------
# `require_ci` (default `true`) preserves the strict gate; `false` relaxes only
# the NONE / "no positive CI confirmation" verdict at the CI gate below (never a
# failing/pending/overflow/query-failure verdict). Validate it as a boolean HERE,
# at config-read time — unconditional of code path, symmetric with how
# `require_signed_tags` validates its own value — because the CI gate the value
# governs is skipped on the resume path (REQ-B1.3); a lazy check inside the gate
# would let a malformed value through on a resume. A non-boolean value is a clean
# fail-closed configuration error.
# shell-config-pin: run from the clean primary checkout it releases
require_ci=$("$script_dir/config-get.sh" require_ci 2>/dev/null) || require_ci=""
[ -n "$require_ci" ] || require_ci="true"
case "$require_ci" in
  true | false) : ;;
  *) die "config: require_ci must be true|false, got '$(sanitize_printable "$require_ci")'" ;;
esac

# --- Resolve the version of truth and the release-merge SHA -----------------

IFS=$(printf '\t')
read -r vf_path vf_sel < <(rl_resolve_version_file "$script_dir")
unset IFS

# Guard path access (security-posture.md): the version_file path is parsed config
# input, so it must be a repo-relative path — an absolute path or a `..` path
# component (traversal) is a clean refusal, never a read. The `..` test is on a
# COMPONENT (`/../`), so a legitimate filename that merely contains two dots
# (e.g. `v..x`) is not falsely rejected.
case "$vf_path" in
  /* | "") die "version_file must be a non-empty repo-relative path: '$(sanitize_printable "$vf_path")'" ;;
esac
case "/$vf_path/" in
  */../*) die "version_file must not use a '..' path component: '$(sanitize_printable "$vf_path")'" ;;
esac

git rev-parse -q --verify "$MAIN_REF" >/dev/null 2>&1 \
  || die "no local '$MAIN_REF' branch to publish from"

# Provisional target from main's tip, then the landing SHA, then the definitive
# target re-read from that commit's tree (REQ-D1.2: never the working tree).
provisional=$(rl_version_at "$MAIN_REF" "$vf_path" "$vf_sel") \
  || die "could not read the version_file ($(sanitize_printable "$vf_path")) at $MAIN_REF"
[ -n "$provisional" ] \
  || die "no version found in $(sanitize_printable "$vf_path") at $MAIN_REF"
rl_valid_semver "$provisional" \
  || die "version of truth is not valid SemVer: '$(sanitize_printable "$provisional")'"

# The release-merge SHA is the newest first-parent commit on main where the
# version_file became the target — so an unrelated commit landing after the
# release merge (which keeps the same version) is skipped, and the tag lands on
# the true release commit regardless of interleaving (D-6, REQ-D1.2, REQ-E1.4).
release_sha=""
while IFS= read -r c; do
  # A read FAILURE (rc 2: JSON parse error / unsupported selector / missing jq)
  # fails closed. This is distinct from an empty-but-successful read (rc 0), which
  # is what an ABSENT version_file at an older ref yields — that empty is a
  # legitimate "the version was introduced here" boundary, not a failure, so it
  # must not die (it is what makes the first-release commit detectable).
  cver=$(rl_version_at "$c" "$vf_path" "$vf_sel") \
    || die "could not read the version_file ($(sanitize_printable "$vf_path")) at $c while scanning for the release commit"
  [ "$cver" = "$provisional" ] || continue
  parent=$(git rev-parse -q --verify "$c^1" 2>/dev/null) || parent=""
  if [ -z "$parent" ]; then
    release_sha="$c"
    break
  fi
  pver=$(rl_version_at "$parent" "$vf_path" "$vf_sel") \
    || die "could not read the version_file ($(sanitize_printable "$vf_path")) at $parent while scanning for the release commit"
  if [ "$pver" != "$provisional" ]; then
    release_sha="$c"
    break
  fi
done < <(git rev-list --first-parent "$MAIN_REF")

[ -n "$release_sha" ] \
  || die "could not identify the release-merge commit for version $(sanitize_printable "$provisional") on $MAIN_REF"

target=$(rl_version_at "$release_sha" "$vf_path" "$vf_sel") \
  || die "could not read the version_file ($(sanitize_printable "$vf_path")) at the release commit $release_sha"
rl_valid_semver "$target" \
  || die "version at the release commit is not valid SemVer: '$(sanitize_printable "$target")'"
tag="v$target"

# --- Idempotency gate + partial-publish detection (REQ-D1.3) ----------------

release_state() {
  # Classify the GitHub Release for $tag against real external state (gh),
  # DISTINGUISHING a genuine absence from a query failure so a transient gh error
  # (network/auth/rate-limit) is not misread as "absent" and does not trigger a
  # misleading resume. Same fail-closed posture as the ls-remote and CI gates:
  #   0 = the Release exists
  #   1 = the Release is genuinely absent (gh reported "release not found")
  #   2 = the query itself failed — the caller fails closed
  local err
  err=$(gh release view "$tag" 2>&1 >/dev/null) && return 0
  # Non-zero exit: only gh's definitive "release not found" / HTTP 404 is an
  # absence; every other failure (connection, auth, rate limit) is a query error
  # we must not read as "absent".
  case "$err" in
    *"release not found"* | *"Release not found"* | *"Not Found"* | *"not found"* | *"HTTP 404"*) return 1 ;;
    *) return 2 ;;
  esac
}

# Probe the tag on origin first; a query FAILURE (network/auth) is not "absent" —
# it fails closed rather than proceeding to create a tag that may already exist
# remotely. The origin state, not the local tag, decides the path: a partial
# publish leaves BOTH a local and an origin tag, so keying resume off the origin
# tag (not "local tag absent") is what makes the resume reachable on a same-machine
# re-run (REQ-D1.3 idempotency exception, REQ-D1.7).
if ! ls_remote_out=$(git ls-remote --tags origin "refs/tags/$tag" 2>/dev/null); then
  die "idempotency gate: could not query origin for tag $tag (git ls-remote failed); resolve connectivity and re-run"
fi
origin_has=0
[ -n "$ls_remote_out" ] && origin_has=1
local_has=0
git rev-parse -q --verify "refs/tags/$tag" >/dev/null 2>&1 && local_has=1

resume=0
release_present=0
if [ "$origin_has" -eq 1 ]; then
  release_state
  rel_rc=$?
  if [ "$rel_rc" -eq 2 ]; then
    die "idempotency gate: could not query the GitHub Release for $tag (gh release view failed); resolve connectivity/auth and re-run"
  elif [ "$rel_rc" -eq 0 ]; then
    # REQ-B1.4 / D-12: the tag AND its Release already exist, but the merged
    # release PR may still be labeled `autorelease: pending` — a process killed,
    # or a gh client error after a server-side success, between `gh release
    # create` and the relabel below leaves the Release created but the PR stuck
    # on `pending`, and release-please then aborts every future cycle on
    # "untagged, merged release PRs outstanding" (issue #173). Do NOT die
    # "already published" before the relabel runs: fall through to the idempotent
    # relabel (a no-op when the PR is already `tagged`) and exit, skipping the
    # creation gates, the tag create+push, and the Release creation (all done).
    release_present=1
  else
    # rel_rc == 1: the tag is on origin but its Release is genuinely absent — a
    # partial publish; resume by creating the Release, whether or not a local tag
    # also lingers.
    resume=1
  fi
elif [ "$local_has" -eq 1 ]; then
  die "idempotency gate: tag $tag exists locally but not on origin — push it (git push origin $tag) then re-run to create the Release, or delete it (git tag -d $tag) to re-publish"
fi

# --- Creation gates (skipped on any recovery path; the tag is already on origin)

if [ "$resume" -eq 0 ] && [ "$release_present" -eq 0 ]; then
  # Monotonicity: target strictly greater than the latest release tag; vacuous
  # when there are no release tags yet (the first release). Read ORIGIN's tags
  # (read-only, via the same ls-remote probe the idempotency gate uses) rather
  # than the local `git tag -l` cache, which can be stale/incomplete when the
  # publisher has not fetched tags — a stale cache would let a non-monotonic
  # version through. Fail closed if the query fails; the gate cannot be confirmed
  # against origin blind.
  if ! origin_tags=$(git ls-remote --tags origin 2>/dev/null); then
    die "monotonicity gate: could not query origin tags to confirm the latest release; resolve connectivity and re-run"
  fi
  latest=""
  latest_ver=""
  while IFS= read -r ref; do
    t=${ref##*refs/tags/}
    case "$t" in "" | *"^{}") continue ;; esac # blank + dereferenced annotated-tag rows
    ver=${t#v}
    rl_valid_semver "$ver" || continue
    if [ -z "$latest" ] || rl_version_gt "$ver" "$latest_ver"; then
      latest="$t"
      latest_ver="$ver"
    fi
  done < <(printf '%s\n' "$origin_tags")
  if [ -n "$latest" ]; then
    rl_version_gt "$target" "$latest_ver" \
      || die "monotonicity gate: target $target is not strictly greater than the latest release $latest (on origin)"
  fi

  # Clean working tree.
  [ -z "$(git status --porcelain 2>/dev/null)" ] \
    || die "clean-tree gate: the working tree has uncommitted changes"

  # Local main synced with origin/main.
  git rev-parse -q --verify "$ORIGIN_MAIN_REF" >/dev/null 2>&1 \
    || die "sync gate: no $ORIGIN_MAIN_REF tracking ref (fetch origin first)"
  if [ "$(git rev-parse "$MAIN_REF")" != "$(git rev-parse "$ORIGIN_MAIN_REF")" ]; then
    die "sync gate: local $MAIN_REF is not synced with $ORIGIN_MAIN_REF"
  fi

  # GitHub CI green on the release SHA — the real external state via gh, through
  # the shared rl_ci_state primitive (release-lib.sh; D-4, REQ-C1.1, REQ-C1.2), so
  # publish and release-arm.sh never drift on what counts as release-gating CI.
  # rl_ci_state judges the statusCheckRollup per-check with the release-window lock
  # excluded workflow-scoped and the flip-point statuses by context name (never
  # the aggregate `state`, which is red by design during the untagged window and
  # would deadlock publish — REQ-C1.3, REQ-C1.4),
  # and returns a distinct status (2, empty stdout) on a gh/query failure so an
  # infra outage is not misreported as red CI. `green` is the only pass; every
  # other verdict (failing/pending/none/too-many) fails the gate closed — a
  # release gate requires positive CI confirmation, so "no CI" (none) refuses by
  # design (an adopter without CI adds it before publishing).
  ci_rc=0
  ci_verdict=$(rl_ci_state "$release_sha") || ci_rc=$?
  # rl_ci_state's contract is exactly rc 0 (verdict on stdout) or rc 2 (query
  # failure, empty stdout), so any nonzero rc here is the query-failure case; the
  # "gh query failed" message is accurate for the whole nonzero space by that
  # contract.
  if [ "$ci_rc" -ne 0 ]; then
    die "ci gate: could not verify GitHub CI on $release_sha (gh query failed); resolve connectivity/auth and re-run"
  elif [ "$ci_verdict" = "none" ] && [ "$require_ci" = "false" ]; then
    # require_ci=false relaxes ONLY the NONE verdict (all three sub-cases it folds:
    # a null rollup, an empty-after-exclusion rollup, and an
    # all-NEUTRAL/SKIPPED rollup — none of them positive CI confirmation). Every
    # other verdict (failing/pending/too-many, and the query failure above) stays
    # fail-closed. Leave an audit signal so the deliberate relaxation is honest.
    echo "release-publish: publishing without positive CI confirmation on $release_sha (require_ci=false; CI verdict: none)" >&2
  elif [ "$ci_verdict" != "green" ]; then
    die "ci gate: GitHub CI is not green on the release commit $release_sha (verdict: ${ci_verdict:-unknown})"
  fi

  # Main not red: the newest decided push run of the ci workflow on main, which
  # a later commit than the release commit may own. A read that fails is never
  # taken for green, and neither is a newer run that was run again and has no
  # result yet. A repository whose main carries no ci.yml has no such run,
  # and asking the forge for one would fail every release there, so the gate
  # applies only where the workflow exists.
  if git cat-file -e "$MAIN_REF:.github/workflows/ci.yml" 2>/dev/null; then
    [ -r "$script_dir/main-ci-state.sh" ] \
      || die "main gate: main-ci-state.sh is missing or unreadable (broken install)"
    main_rc=0
    main_state=$(/bin/bash "$script_dir/main-ci-state.sh") || main_rc=$?
    case $main_rc in
      0) ;;
      4)
        main_run=$(printf '%s\n' "$main_state" | awk -F '\t' '$1 == "red" { print "run " $2 " (" $3 ") at " $4; exit }')
        main_failed=$(printf '%s\n' "$main_state" | awk -F '\t' '$1 == "failed" { out = out (out == "" ? "" : ", ") $2 } END { print out }')
        die "main gate: main is red: ci $(sanitize_printable "${main_run:-run unknown}"); failed jobs: $(sanitize_printable "${main_failed:-none named}"). Fix main and wait for its ci run to pass, then re-run"
        ;;
      5)
        main_run=$(printf '%s\n' "$main_state" | awk -F '\t' '$1 == "rerunning" { print $2; exit }')
        die "main gate: ci run $(sanitize_printable "${main_run:-unknown}") on main was run again and has no result yet (still running, or ended cancelled or skipped), so whether main is red is not decided. Let it end in a pass or a failure, running it again if it must, then re-run"
        ;;
      *) die "main gate: could not read whether main is red (main-ci-state exited $main_rc); resolve connectivity/auth and re-run" ;;
    esac
  fi

  # Core checksum pin: in a tree that carries the core, the release commit's
  # pin must match a fresh reproducible build, judged against the previous
  # release tag (or, on a first release, the release commit's parent), or
  # release-assets.yml attaches no assets to this tag and every install of it
  # refuses the core. CI requires the release PR's core-pin status, so this is
  # the last gate, not the only one. The tag is fetched from origin, as the
  # monotonicity gate above read it, into a verification ref rather than
  # refs/tags, and the check runs with no inherited build override or skip.
  if git cat-file -e "$release_sha:core" 2>/dev/null; then
    # core-dist.sh and libexec/planwright take one -prerelease or +build suffix,
    # never both, so a version SemVer allows can still be one the core cannot
    # be built or installed at; keep this grammar in step with theirs.
    core_version_re='^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$'
    [[ $target =~ $core_version_re ]] \
      || die "core pin gate: $target is valid SemVer but not a version the core builds (one -prerelease or +build suffix, not both); release another version"
    pin_base=$latest pin_ref=''
    pin_scratch=$(mktemp -d "${TMPDIR:-/tmp}/release-publish-pin.XXXXXX") \
      || die "core pin gate: could not create a scratch directory"
    pin_cleanup() {
      rm -rf "$pin_scratch"
      [ -z "$pin_ref" ] || git update-ref -d "$pin_ref" >/dev/null 2>&1
    }
    trap pin_cleanup EXIT
    if [ -n "$pin_base" ]; then
      pin_ref="refs/release-verify/$pin_base"
      git fetch -q --no-tags origin "+refs/tags/$pin_base:$pin_ref" \
        || die "core pin gate: could not fetch the previous release tag $pin_base from origin to judge the pin against"
      pin_rev=$(git rev-parse -q --verify "$pin_ref") \
        || die "core pin gate: could not resolve the fetched release tag $pin_base"
    else
      pin_base=$(git rev-parse -q --verify "$release_sha^1") \
        || die "core pin gate: no previous release and no parent of $release_sha to judge the pin against"
      pin_rev=$pin_base
    fi
    # A shared clone rather than a worktree: the check reads both revisions
    # through the clone's alternates, and the repository registers nothing.
    { git clone -q --shared --no-checkout --no-tags "$(git rev-parse --show-toplevel)" \
      "$pin_scratch/tree" && git -C "$pin_scratch/tree" checkout -q --detach "$release_sha"; } \
      >/dev/null 2>&1 \
      || die "core pin gate: could not check out $release_sha to judge its pin"
    [ -r "$pin_scratch/tree/scripts/check-core-pin.sh" ] \
      || die "core pin gate: $release_sha carries core/ but no scripts/check-core-pin.sh"
    pin_rc=0
    (
      unset PLANWRIGHT_CORE_DIST PLANWRIGHT_CORE_PIN_BUILD
      exec /bin/sh "$pin_scratch/tree/scripts/check-core-pin.sh" --base "$pin_rev"
    ) >&2 || pin_rc=$?
    case $pin_rc in
      0) ;;
      1) die "core pin gate: core/release.sha256 at $release_sha does not hold against $pin_base (above); fix the pin on main before tagging" ;;
      *) die "core pin gate: could not judge core/release.sha256 at $release_sha against $pin_base (check-core-pin exited $pin_rc, above); fix the cause and re-run" ;;
    esac
    pin_cleanup
    trap - EXIT
  fi
fi

# --- Create + verify + push the tag (skipped on any recovery path) ----------

if [ "$resume" -eq 0 ] && [ "$release_present" -eq 0 ]; then
  # Signing policy (D-4, REQ-D1.4). `auto`: sign when the repo has signing
  # configured, else annotated unsigned with a warning. `require`: refuse unless
  # signing is configured and succeeds. `never`: always annotated unsigned.
  # Fail CLOSED on a malformed/unreadable config: config-get.sh exits 4 when the
  # repo-tracked (team-shared) overlay is malformed — its explicit "refuse to
  # silently degrade a shared team config" signal. A parse error must NOT collapse
  # into the auto fallback (which would tag UNSIGNED under an intended `require`),
  # so a broken config cannot defeat a require policy. Exit 3 (knob absent) is the
  # legitimate "unset" case and defaults to auto; only exit 4 hard-fails here.
  # Symmetric with the resume-path signing-mode read and require_ci (D-4/D-3).
  # shell-config-pin: run from the clean primary checkout it releases
  mode=$("$script_dir/config-get.sh" require_signed_tags 2>/dev/null)
  cg_rc=$?
  if [ "$cg_rc" -eq 4 ]; then
    die "config: require_signed_tags is malformed or unreadable (config-get exit 4); refusing to fall back to auto — fix the config and re-run"
  fi
  [ -n "$mode" ] || mode="auto"
  case "$mode" in
    auto | require | never) : ;;
    *) die "config: require_signed_tags must be auto|require|never, got '$(sanitize_printable "$mode")'" ;;
  esac

  signing_configured=0
  [ -n "$(git config --get user.signingkey 2>/dev/null)" ] && signing_configured=1

  sign=0
  case "$mode" in
    never) sign=0 ;;
    auto)
      if [ "$signing_configured" -eq 1 ]; then
        sign=1
      else
        echo "release-publish: no signing configured; creating an unsigned annotated tag ($mode)" >&2
      fi
      ;;
    require)
      [ "$signing_configured" -eq 1 ] \
        || die "signing gate: require_signed_tags=require but no signing is configured (git user.signingkey)"
      sign=1
      ;;
  esac

  if [ "$sign" -eq 1 ]; then
    git tag -s -m "$tag" "$tag" "$release_sha" \
      || die "signing gate: git tag -s failed (require_signed_tags=$mode)"
    # Verify the signature before it can be pushed (REQ-D1.5). On failure,
    # remove the local tag so nothing signed-but-unverified is left behind.
    if ! git tag -v "$tag" >/dev/null 2>&1; then
      git tag -d "$tag" >/dev/null 2>&1 || true
      die "verify gate: git tag -v failed for $tag; aborted before push"
    fi
  else
    git tag -a -m "$tag" "$tag" "$release_sha" \
      || die "tag creation failed for $tag"
  fi

  if ! push_tag "$tag"; then
    echo "release-publish: pushing $tag failed; the local tag is kept — push it (git push origin $tag) then re-run to create the Release, or delete it (git tag -d $tag) to re-publish" >&2
    exit 1
  fi
fi

# --- Resume: harden the tag/commit correspondence (REQ-B1.1, REQ-B1.2, D-3) --

# On a partial-publish resume (origin tag present, Release absent) the tag we are
# about to publish via `gh release create --verify-tag` came from a PRIOR run, or
# another machine. Before creating the Release, harden it: (1) fetch the ORIGIN
# tag object into a distinct, reserved verification ref — never refs/tags/<tag>,
# which git refuses to clobber when a local tag lingers and which would otherwise
# shadow the object under verification — and assert its target commit equals the
# locally recomputed release SHA; (2) re-verify THAT origin object's signature,
# keyed off the origin tag's OWN signedness (never the resuming machine's signer
# config, which is unknowable relative to creation on a cross-machine or
# fresh-clone resume). A fresh-clone resume has no local tag; a lingering local
# tag may differ from origin — the origin object is the one `--verify-tag`
# publishes, so it is the only honest thing to check. The verification ref is
# force-updated and cleaned up, so a stale ref left by an aborted resume never
# blocks or misleads a retry.
if [ "$resume" -eq 1 ]; then
  verify_ref="refs/release-verify/$tag"
  resume_die() {
    # Refuse on the recovery path, cleaning the verification ref first so nothing
    # is left behind (a mismatch/verification failure has no other side effect —
    # no Release is created).
    git update-ref -d "$verify_ref" >/dev/null 2>&1 || true
    die "$1"
  }
  # --no-tags stops tag auto-following from ALSO writing refs/tags/<tag> as a side
  # effect (which would recreate the very local-tag shadow this avoids); --force
  # overwrites a stale verification ref from an aborted resume.
  git fetch --no-tags --force origin "refs/tags/$tag:$verify_ref" >/dev/null 2>&1 \
    || resume_die "resume gate: could not fetch the origin tag object for $tag; resolve connectivity and re-run"

  # Resolve the fetched ref to its object id; `git verify-tag` and `git cat-file`
  # take an object, not a ref path (verify-tag resolves names under refs/tags/
  # only — the whole point of the reserved ref is to keep the object OUT of
  # refs/tags/, so it is addressed by id here).
  verify_obj=$(git rev-parse -q --verify "$verify_ref" 2>/dev/null) || verify_obj=""
  [ -n "$verify_obj" ] \
    || resume_die "resume gate: the fetched origin ref for $tag does not resolve to an object; aborted before creating the Release"
  origin_tag_sha=$(git rev-parse -q --verify "$verify_obj^{commit}" 2>/dev/null) || origin_tag_sha=""
  [ -n "$origin_tag_sha" ] \
    || resume_die "resume gate: the origin tag object for $tag does not resolve to a commit; aborted before creating the Release"
  if [ "$origin_tag_sha" != "$release_sha" ]; then
    resume_die "resume gate: origin tag $tag targets commit $origin_tag_sha but the recomputed release commit is $release_sha; refusing to create the Release for a mismatched tag (if local $MAIN_REF has drifted from $ORIGIN_MAIN_REF, sync it and re-run)"
  fi

  # Re-verify the origin object's signature, keyed off ITS OWN signedness — the
  # same require_signed_tags knob that governed creation (D-4/D-3).
  # Fail CLOSED on a malformed/unreadable config: config-get.sh exits 4 when the
  # repo-tracked (team-shared) overlay is malformed — its explicit "refuse to
  # silently degrade a shared team config" signal. On the resume TRUST BOUNDARY a
  # parse error must NOT collapse into an auto fallback (which accepts an unsigned
  # origin tag), so a broken config cannot defeat a `require` policy. Exit 3 (the
  # knob is absent from every layer) is the legitimate "unset" case and defaults
  # to auto; only exit 4 hard-fails here.
  # shell-config-pin: run from the clean primary checkout it releases
  rmode=$("$script_dir/config-get.sh" require_signed_tags 2>/dev/null)
  cg_rc=$?
  if [ "$cg_rc" -eq 4 ]; then
    resume_die "resume gate: require_signed_tags config is malformed or unreadable (config-get exit 4); refusing to fall back to auto on the signature trust boundary — fix the config and re-run"
  fi
  [ -n "$rmode" ] || rmode="auto"
  case "$rmode" in
    auto | require | never) : ;;
    *) resume_die "config: require_signed_tags must be auto|require|never, got '$(sanitize_printable "$rmode")'" ;;
  esac
  # A lightweight tag (no annotated tag object) peels to a commit: nothing to
  # sign, so it is treated as UNSIGNED — accepted under auto, refused under
  # require, and NEVER fed to `git verify-tag`, which errors on a non-tag object.
  # Signedness detection covers the PGP and SSH armor markers only (the signing
  # formats planwright supports, D-4); an x509/gpgsm-signed tag carries neither
  # marker and is therefore treated as UNSIGNED here (accepted under auto at the
  # SHA-pinned commit, refused under require) rather than verified.
  tag_signed=0
  if [ "$(git cat-file -t "$verify_obj" 2>/dev/null)" = "tag" ]; then
    if git cat-file tag "$verify_obj" 2>/dev/null \
      | grep -q -e '-----BEGIN PGP SIGNATURE-----' -e '-----BEGIN SSH SIGNATURE-----'; then
      tag_signed=1
    fi
  fi
  case "$rmode" in
    never) : ;; # skip: the operator opted out of signature verification
    require)
      [ "$tag_signed" -eq 1 ] \
        || resume_die "resume gate: require_signed_tags=require but the origin tag $tag carries no signature; refusing to create the Release"
      git verify-tag "$verify_obj" >/dev/null 2>&1 \
        || resume_die "resume gate: signature verification failed for the origin tag $tag (require_signed_tags=require); refusing to create the Release"
      ;;
    auto)
      # Verify iff the origin tag is signed; an unsigned tag is accepted (its
      # target commit is already pinned to the recomputed release SHA above, and
      # auto is best-effort by construction — R10b).
      if [ "$tag_signed" -eq 1 ]; then
        git verify-tag "$verify_obj" >/dev/null 2>&1 \
          || resume_die "resume gate: the origin tag $tag carries an invalid signature (require_signed_tags=auto); refusing to create the Release"
      fi
      ;;
  esac

  git update-ref -d "$verify_ref" >/dev/null 2>&1 || true
fi

# --- Create the GitHub Release from the CHANGELOG section (REQ-D1.7) ---------

changelog_notes() {
  # Print the CHANGELOG.md section for $target as of the RELEASE SHA (not the
  # working tree — a commit after the release merge could have edited the file,
  # and the notes must reflect the tagged commit's content, D-6). From the
  # version's `## [x.y.z]` heading to the next `## ` heading; empty when the file
  # or the section is absent at that ref.
  local content
  content=$(git show "$release_sha:CHANGELOG.md" 2>/dev/null) || return 0
  [ -n "$content" ] || return 0
  printf '%s\n' "$content" | awk -v marker="[$target]" '
    /^## / {
      if (inSec) exit
      if (index($0, marker) > 0) { inSec = 1; print; next }
    }
    inSec { print }
  '
}

# Skipped when the Release already exists (release_present): on that path only the
# release-branch advance and the idempotent relabel below (closing the
# release-please deadlock window, REQ-B1.4) and the window-lock re-run happen,
# without re-creating the Release.
if [ "$release_present" -eq 0 ]; then
  notes_file=$(mktemp "${TMPDIR:-/tmp}/release-publish-notes.XXXXXX") || die "could not create a temp file for the release notes"
  trap 'rm -f "$notes_file"' EXIT
  notes=$(changelog_notes)
  if [ -n "$notes" ]; then
    printf '%s\n' "$notes" >"$notes_file"
  else
    echo "release-publish: no CHANGELOG.md section for $tag at the release commit; using a minimal release note" >&2
    printf 'Release %s\n' "$tag" >"$notes_file"
  fi

  # --verify-tag makes gh attach to the already-pushed tag and refuse to create
  # one itself (REQ-D1.7): the tag is ours, signed, on the release SHA.
  if ! create_release "$tag" "$notes_file"; then
    die "GitHub Release creation failed for $tag (the tag is pushed; re-run to resume)"
  fi
fi

# --- Create or fast-forward the release branch at the published tag ----------

# A marketplace entry that follows the release branch delivers whatever commit
# that branch names, so the branch may name only a published release: this is
# the one place it is created or moved, once the tag is on origin and its
# Release exists.
advance_release_branch() {
  local branch="$RL_RELEASE_BRANCH" at="$release_sha:.claude-plugin" tab=$'\t' nl=$'\n'
  local refs rows sha name direct="" peeled="" tag_commit cur="" rc=0
  # A tree with no marketplace, or one listing no plugin of its own, follows
  # no branch. Manifests it carries but that cannot be read are another matter:
  # whether installs follow the branch is then unknown, which is a failure.
  git cat-file -e "$at/marketplace.json" 2>/dev/null || return 0
  git cat-file -e "$at/plugin.json" 2>/dev/null || return 0
  if ! refs=$(rl_marketplace_own_refs "$(git show "$at/plugin.json" 2>/dev/null)" \
    "$(git show "$at/marketplace.json" 2>/dev/null)"); then
    echo "release-publish: release branch: could not read the marketplace manifests at the release commit $release_sha, so whether its entry follows '$branch' is unknown and '$branch' was left where it is" >&2
    return 1
  fi
  case "$nl$refs$nl" in
    *"${tab}moving$tab$branch$nl"*) ;;
    *) return 0 ;;
  esac

  if ! rows=$(git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}" "refs/heads/$branch" 2>/dev/null); then
    echo "release-publish: release branch: could not query origin for $tag and '$branch' (git ls-remote failed)" >&2
    return 1
  fi
  while read -r sha name; do
    case "$name" in
      "refs/tags/$tag") direct=$sha ;;
      "refs/tags/$tag^{}") peeled=$sha ;;
      "refs/heads/$branch") cur=$sha ;;
    esac
  done <<EOF
$rows
EOF
  tag_commit=${peeled:-$direct}
  if [ -z "$tag_commit" ]; then
    echo "release-publish: release branch: $tag is not on origin, so '$branch' was left where it is" >&2
    return 1
  fi
  if [ "$tag_commit" != "$release_sha" ]; then
    echo "release-publish: release branch: origin's $tag names $(sanitize_printable "$tag_commit"), not the release commit $release_sha, so '$branch' was left where it is" >&2
    return 1
  fi
  # No branch yet: the first publish of a tree whose entry follows it creates
  # it, a plain push of a new ref, which overwrites nothing.
  if [ -z "$cur" ]; then
    if ! hook_git push origin "$release_sha:refs/heads/$branch"; then
      echo "release-publish: release branch: origin had no '$branch' branch, and creating '$branch' at $tag ($release_sha) failed" >&2
      return 1
    fi
    echo "release-publish: created $branch at $tag ($release_sha)"
    return 0
  fi
  [ "$cur" != "$release_sha" ] || return 0
  # Every ancestor of the release commit is in this clone unless it is
  # shallow, so a commit it lacks is one the release does not carry.
  if ! git cat-file -e "$cur^{commit}" 2>/dev/null; then
    echo "release-publish: release branch: origin's '$branch' is at $(sanitize_printable "$cur"), a commit this clone does not hold, so moving it to $tag ($release_sha) is not a fast-forward from here and it was left where it is (in a shallow clone, fetch the full history and re-run)" >&2
    return 1
  fi
  git merge-base --is-ancestor "$cur" "$release_sha" 2>/dev/null || rc=$?
  case $rc in
    0) ;;
    1)
      echo "release-publish: release branch: moving '$branch' from $(sanitize_printable "$cur") to $tag ($release_sha) is not a fast-forward, so it was left where it is; it carries a commit the release does not" >&2
      return 1
      ;;
    *)
      echo "release-publish: release branch: could not tell whether moving '$branch' from $(sanitize_printable "$cur") to $tag ($release_sha) is a fast-forward (git merge-base exited $rc), so it was left where it is" >&2
      return 1
      ;;
  esac
  if ! hook_git push origin "$release_sha:refs/heads/$branch"; then
    echo "release-publish: release branch: pushing '$branch' to $tag ($release_sha) failed" >&2
    return 1
  fi
  echo "release-publish: moved $branch to $tag ($release_sha)"
}
release_branch_rc=0
advance_release_branch || release_branch_rc=1

# --- Relabel the merged release PR (issue #173) ------------------------------

# release-please tracks release state independently of the tag/window lock
# above: it reads the `autorelease: pending` / `autorelease: tagged` label on
# the release PR it maintains. The tag is now published, but nothing else in
# this script ever touches that label — left alone, the merged PR stays
# `autorelease: pending` forever, and release-please's own
# "untagged, merged release PRs outstanding" guard aborts every future run.
# This is best-effort and NEVER fatal: the tag and Release above are the
# ceremony's real output and are already done, so a relabel failure degrades
# to a stderr warning naming the manual fix, not a die().
relabel_release_pr() {
  local nwo owner repo pr_number tagged_label api_rc
  tagged_label="autorelease: tagged"
  nwo=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null) || {
    echo "release-publish: relabel: could not resolve the repository (gh repo view failed); relabel the merged release PR to '$tagged_label' manually" >&2
    return
  }
  owner=${nwo%%/*}
  repo=${nwo#*/}
  # The commit-to-PR association GitHub tracks regardless of merge strategy
  # (merge commit or squash), keyed off the release SHA — the same commit the
  # tag was just created on. The query's own failure (network/auth/rate-limit)
  # is distinguished from a genuine empty result, same posture as release_state
  # above and the shared rl_ci_state CI gate: a query failure just means retry,
  # but "no PR found"
  # reads as an unusual release-process state and would send an operator down
  # the wrong path if the two were conflated.
  # The endpoint can return more than one PR for a commit (e.g. it also
  # belongs to a backport or a since-superseded branch); prefer whichever
  # still carries 'autorelease: pending' (the release-please state we're
  # actually trying to flip) over blindly taking the first entry.
  pr_number=$(gh api "repos/$owner/$repo/commits/$release_sha/pulls" \
    -q '(map(select(.labels[]?.name == "autorelease: pending")) | .[0].number) // .[0].number' 2>/dev/null)
  api_rc=$?
  if [ "$api_rc" -ne 0 ]; then
    echo "release-publish: relabel: could not query GitHub for the release commit's pull request (gh api failed); if a release PR merged here, relabel it to '$tagged_label' manually" >&2
    return
  fi
  if [ -z "$pr_number" ] || [ "$pr_number" = "null" ]; then
    echo "release-publish: relabel: no pull request found for the release commit $release_sha; if a release PR merged here, relabel it to '$tagged_label' manually" >&2
    return
  fi
  # Create-if-missing: release-please creates 'autorelease: pending' itself but
  # never 'autorelease: tagged', so a repo publishing for the first time won't
  # have it yet.
  if ! gh label list --search "$tagged_label" --json name -q '.[].name' 2>/dev/null | grep -qxF "$tagged_label"; then
    gh label create "$tagged_label" --color "0e8a16" \
      --description "release-please: the merged release PR has been tagged/published" >/dev/null 2>&1
  fi
  if ! relabel_pr "$nwo" "$pr_number" "$tagged_label" >/dev/null 2>&1; then
    echo "release-publish: relabel: could not relabel PR #$pr_number ('autorelease: pending' -> '$tagged_label'); relabel it manually so release-please does not deadlock on the next run" >&2
  fi
}
relabel_release_pr

# --- Re-run the window lock on open pull requests ----------------------------

# The lock judges main, but a pull request keeps the result of the run that
# checked it, so one checked during the window stays red after the tag lands
# though a re-run would pass. The tag push is no pull_request event and
# re-triggers nothing, so this re-runs each open pull request's latest lock run
# that failed. Best-effort like the relabel: the tag and Release are done.
rerun_window_lock() {
  local prs runs ids id n=0 lim=200
  local hint="re-run the window-lock check on each open pull request still red from the window"
  # The lock is opt-in (templates/release-window): a repository without it on
  # main has nothing to re-run.
  git cat-file -e "$MAIN_REF:.github/workflows/$RL_CI_WINDOW_LOCK_WORKFLOW.yml" 2>/dev/null \
    || git cat-file -e "$MAIN_REF:.github/workflows/$RL_CI_WINDOW_LOCK_WORKFLOW.yaml" 2>/dev/null \
    || return 0
  prs=$(gh pr list --base "$MAIN_REF" --state open --limit "$lim" --json headRefOid 2>/dev/null) || {
    echo "release-publish: window-lock: could not list the open pull requests (gh pr list failed); $hint" >&2
    return
  }
  [ "$prs" != "[]" ] || return 0
  runs=$(gh run list --workflow "$RL_CI_WINDOW_LOCK_WORKFLOW" --event pull_request --limit "$lim" \
    --json databaseId,headSha,conclusion 2>/dev/null) || {
    echo "release-publish: window-lock: could not list the $RL_CI_WINDOW_LOCK_WORKFLOW runs (gh run list failed); $hint" >&2
    return
  }
  # A full page may hide more: say so rather than pass a partial scan as whole.
  [ "$(printf '%s' "$prs" | jq 'length' 2>/dev/null)" != "$lim" ] \
    || echo "release-publish: window-lock: listed only the newest $lim open pull requests; $hint beyond them" >&2
  [ "$(printf '%s' "$runs" | jq 'length' 2>/dev/null)" != "$lim" ] \
    || echo "release-publish: window-lock: listed only the newest $lim $RL_CI_WINDOW_LOCK_WORKFLOW runs; $hint whose latest run is older" >&2
  # gh lists runs newest first, so the first run seen per head is its latest.
  ids=$(jq -rn --argjson prs "$prs" --argjson runs "$runs" '
    ($prs | map(.headRefOid)) as $heads
    | reduce ($runs[] | select(.headSha | type == "string")) as $r
        ({}; if has($r.headSha) then . else .[$r.headSha] = $r end)
    | to_entries[] | .value
    | select(.conclusion == "failure" and (.headSha as $h | $heads | index($h)))
    | .databaseId' 2>/dev/null) || {
    echo "release-publish: window-lock: could not read the open pull requests' runs; $hint" >&2
    return
  }
  while IFS= read -r id; do
    case $id in '' | *[!0-9]*) continue ;; esac
    if gh run rerun "$id" --failed >/dev/null 2>&1; then
      n=$((n + 1))
    else
      echo "release-publish: window-lock: could not re-run $RL_CI_WINDOW_LOCK_WORKFLOW run $id; re-run its failed jobs in the Actions tab, or push to the pull request" >&2
    fi
  done <<EOF
$ids
EOF
  [ "$n" -eq 0 ] || echo "release-publish: window-lock: re-ran the check on $n open pull request(s) whose latest run of it failed"
}
rerun_window_lock

if [ "$release_branch_rc" -ne 0 ]; then
  echo "release-publish: $tag is published, but '$RL_RELEASE_BRANCH' does not name it, for the reason above: marketplace installs do not get this release until it does; clear the cause and re-run" >&2
  exit 1
fi
if [ "$release_present" -eq 1 ]; then
  echo "release-publish: $tag and its GitHub Release already exist; re-ran the idempotent post-publish steps (REQ-B1.4; any warning above names the manual follow-up)"
elif [ "$resume" -eq 1 ]; then
  echo "release-publish: resumed — created the GitHub Release for the already-pushed $tag"
else
  echo "release-publish: published $tag on $release_sha"
fi
exit 0
