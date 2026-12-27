#!/bin/bash
# Tests for the tmux-backend dispatch primitive that produces a worker worktree
# on the canonical D-36 branch `planwright/<spec>/task-<id>` deterministically at
# launch (fleet-hardening Task 10; D-7 amended 2026-07-20; REQ-B1.4, and
# REQ-C1.1 / REQ-C1.2 / REQ-E1.3 for the tower-guard interaction).
#
# Coverage (mapped to the Task-10 Done-when):
#   c1  (REQ-B1.4): the resulting branch matches the D-36 grammar
#       `planwright/<spec>/task-<id>`, created by the SINGLE scoped
#       `git worktree add -b` call with NO post-launch `git branch -m`; the
#       mangled `worktree-<suffix>` name is provably NOT the output.
#   c2  (REQ-B1.4 / D-9): `<base>` is the freshly-fetched `origin/main`, not the
#       stale local `main` — a diverged origin is picked up.
#   c3  (REQ-B1.4): a metacharacter-bearing token is REJECTED before
#       interpolation — no shell execution, no branch, no path escape (exit 2).
#   c4  (REQ-B1.4): a `..`-bearing token is REJECTED (no path traversal, exit 2).
#   c5  (REQ-B1.4 collision): a LIVE concurrent/repeat dispatch aborts as
#       already-in-flight via `git worktree add -b`'s atomic non-zero exit (exit
#       3), NOT a pre-check.
#   c6  (REQ-B1.4 orphan): a STALE orphan with commits and no live session is
#       GC-adopted (its work preserved) and the dispatch proceeds.
#   c7  (REQ-B1.4 orphan): a leftover EMPTY `<suffix>` dir is cleaned, not
#       silently reused, and the dispatch proceeds on the fresh base.
#   c8  (REQ-B1.4 orphan): a partial create (branch made, no worktree, no
#       commits, no session) is rolled back and recreated; the dispatch proceeds.
#   c9  (REQ-B1.4): the create exit-code GATES the attach — a non-zero create
#       (live collision / unresolvable base) prints NO attach plan.
#   c10 (REQ-B1.4): the worker session is created detached (the client-switch
#       mitigation: the operator's client never moves), named
#       `<base>-<hash6>_<suffix'>`, a classic tmux session running the worker
#       in its physical worktree through the ghost-text pin wrapper with its
#       identity, remain-on-exit turned off in the same invocation.
#   c11 (REQ-C1.2): the tower deny floor denies the dangerous `git worktree`
#       forms (default-branch / detach / `--force`).
#   c12 (REQ-B1.4 exception scope): the dispatch primitive is the ONLY
#       worktree-CREATION (`git worktree add`) path in the bundle's shipped
#       scripts — the D-7 exception stays narrow.
#   c13 (REQ-E1.3): no model/API call in the branch-naming decision path — it is
#       deterministic string logic (same inputs -> same branch), and the create
#       path invokes no model/API binary for naming.
#   c14 (REQ-C1.1 defense-in-depth): the tower command-guard DEFERS (does not
#       allow) a raw `git worktree add`, so the deny floor (c11) is the blocker.
#
# The primitive's own `git worktree add` runs INSIDE this literal-path script
# (auto-approved wholesale by the worker/tower guard's `is_repo_script`), so its
# inner git call is never a classifier-exposed Bash string (c12 + c14 together).
#
# NOT covered here (the Done-when's `[manual]` arm): confirming on a REAL
# dispatch that the worker's session is relay-targetable and the operator's
# client stays put — that needs a live tmux + `claude` and is a manual
# confirmation, recorded in the PR body.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-fleet-dispatch-worktree.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
# Live launches here have no confirming worker; shorten the startup wait.
export PLANWRIGHT_DISPATCH_CONFIRM_CAP=1 PLANWRIGHT_DISPATCH_CONFIRM_INTERVAL=0.2

# Deterministic, signing-free git identity; never touch the machine's real git
# config or fleet state.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
PRIM="$here/../scripts/fleet-dispatch-worktree.sh"
SETTINGS="$here/../config/tower-settings.json"
TOWER_HOOK="$here/../scripts/tower-command-guard.sh"
SCRIPTS_DIR="$here/../scripts"
TAB=$(printf '\t')

# Every case runs under a TMPDIR reached through a symbolic link, as macOS's
# default one is, so a case comparing a path it built against the physical
# path the primitive reports fails on every host, not only there.
_tmp_base=$(mktemp -d "${TMPDIR:-/tmp}/dw.base.XXXXXX") || exit 1
trap 'rm -rf "$_tmp_base"' EXIT
mkdir -p "$_tmp_base/real" && ln -s "$_tmp_base/real" "$_tmp_base/link" || exit 1
TMPDIR="$_tmp_base/link"
export TMPDIR

fails=0
fail() {
  echo "FAIL: $1" >&2
  fails=$((fails + 1))
}

[ -x "$PRIM" ] || {
  echo "FAIL: scripts/fleet-dispatch-worktree.sh missing or not executable" >&2
  exit 1
}

gitc() {
  _r=$1
  shift
  git -C "$_r" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}

# Per-case state isolation: fresh fleet/marker/fetch state dirs so a case never
# touches the real machine's fleet home (whose lock would otherwise contend).
# Also disable the live-tmux liveness probe: the tmux session namespace is
# global and NOT sandboxed by the state dirs, so a developer/CI box that happens
# to hold a session named `task-10`/`task-7` would otherwise flip a stale-orphan
# case (c6/c7/c8) into a spurious already-in-flight. Cases that need liveness=true
# (c5/c9) force it deterministically via the fresh marker, not tmux.
iso_env() {
  _t=$1
  export PLANWRIGHT_FLEET_STATE_DIR="$_t/fleet"
  export PLANWRIGHT_ORCH_STATE_DIR="$_t/markers"
  export PLANWRIGHT_DISPATCH_FETCH_STATE_DIR="$_t/fstate"
  export PLANWRIGHT_DISPATCH_LIVENESS_SKIP_TMUX=1
  # A fleet worker session exports these pointing at the primary checkout,
  # which would make the primitive resolve that checkout's worker settings
  # instead of the ones beside the script under test.
  unset PLANWRIGHT_ROOT CLAUDE_PLUGIN_ROOT
}

# Seed a bare origin + a primary clone carrying a minimal spec bundle, with main
# pushed. Echoes nothing; the caller uses "$1/primary" and "$1/origin.git".
seed_repo() {
  _t=$1
  git -c init.defaultBranch=main init -q --bare "$_t/origin.git"
  git clone -q "$_t/origin.git" "$_t/primary" 2>/dev/null
  mkdir -p "$_t/primary/specs/demo"
  printf 'v1\n' >"$_t/primary/specs/demo/requirements.md"
  gitc "$_t/primary" add -A
  gitc "$_t/primary" commit -q -m "spec v1"
  gitc "$_t/primary" branch -M main
  gitc "$_t/primary" push -q origin main
}

# Pull a `dispatch<TAB><key><TAB><value>` field out of dry-run output.
dfield() {
  printf '%s\n' "$1" | awk -F"$TAB" -v k="$2" '$1=="dispatch" && $2==k {print $3; exit}'
}

run_prim() {
  # Sets OUT and RC; stdin from /dev/null (a dispatch must never block on stdin).
  OUT=$("$PRIM" "$@" </dev/null 2>/dev/null)
  RC=$?
}

# ---------------------------------------------------------------------------
# c1 — D-36 grammar, single `git worktree add -b`, no mangled name, no rename.
# ---------------------------------------------------------------------------
c1() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c1.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c1: dispatch exited $RC (expected 0)"
    return
  }
  [ "$(dfield "$OUT" branch)" = "planwright/demo/task-10" ] \
    || fail "c1: branch '$(dfield "$OUT" branch)' != planwright/demo/task-10"

  # The branch really exists in the repo, on the exact D-36 name.
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-10 \
    || fail "c1: refs/heads/planwright/demo/task-10 was not created"
  # The mangled `worktree-<suffix>` name a native `claude --worktree` would
  # produce is provably NOT the output — no such branch exists.
  if gitc "$tmp/primary" for-each-ref --format='%(refname:short)' refs/heads/ \
    | grep -q '^worktree-'; then
    fail "c1: a mangled worktree-<suffix> branch exists (rename footgun not avoided)"
  fi
  # The worktree is placed at .claude/worktrees/demo-task-10 (spec-qualified, so
  # two specs sharing a task number do not collide in the flat namespace).
  [ -d "$tmp/primary/.claude/worktrees/demo-task-10" ] \
    || fail "c1: worktree dir .claude/worktrees/demo-task-10 not created"
  # The primitive contains NO `git branch -m` rename (the Done-when's zero-rename
  # clause) — the D-36 name is a create-time output, never a post-launch rename.
  # Strip comments first (the header comment names the rename it AVOIDS).
  if grep -v '^[[:space:]]*#' "$SCRIPTS_DIR/fleet-dispatch-worktree.sh" \
    | grep -Eq 'git( -C [^ ]+)? branch -m'; then
    fail "c1: the primitive contains a 'git branch -m' rename (zero-rename violated)"
  fi
}

# ---------------------------------------------------------------------------
# c2 — <base> is the freshly-fetched origin/main, not the stale local main.
# ---------------------------------------------------------------------------
c2() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c2.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  stale_local=$(gitc "$tmp/primary" rev-parse main)

  # A second worker advances origin/main; the primary's local main stays stale.
  git clone -q "$tmp/origin.git" "$tmp/dev2" 2>/dev/null
  printf 'v2\n' >"$tmp/dev2/specs/demo/requirements.md"
  gitc "$tmp/dev2" add -A
  gitc "$tmp/dev2" commit -q -m "spec v2 (advance origin/main)"
  gitc "$tmp/dev2" branch -M main
  gitc "$tmp/dev2" push -q origin main
  fresh_origin=$(gitc "$tmp/dev2" rev-parse main)
  [ "$stale_local" != "$fresh_origin" ] || {
    fail "c2: fixture broken — stale and fresh are equal"
    return
  }

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c2: dispatch exited $RC"
    return
  }
  got_base=$(dfield "$OUT" base)
  [ "$got_base" = "$fresh_origin" ] \
    || fail "c2: base '$got_base' != freshly-fetched origin/main '$fresh_origin'"
  [ "$got_base" != "$stale_local" ] \
    || fail "c2: base is the STALE local main, not origin/main"
  # The created branch actually points at the fresh origin/main commit.
  branch_tip=$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)
  [ "$branch_tip" = "$fresh_origin" ] \
    || fail "c2: branch tip '$branch_tip' is not the fresh origin/main"
  # And local main was NOT advanced (read-only-local-main, D-9).
  [ "$(gitc "$tmp/primary" rev-parse main)" = "$stale_local" ] \
    || fail "c2: local main advanced (read-only invariant broken)"
}

# ---------------------------------------------------------------------------
# c3 — a metacharacter token is rejected before interpolation (no shell exec).
# ---------------------------------------------------------------------------
c3() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c3.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # A spec value that, if ever reached a shell, would create the marker file.
  run_prim dispatch "demo;touch $tmp/EVIL" 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c3: metacharacter spec accepted (exit $RC, expected 2)"
  [ ! -e "$tmp/EVIL" ] || fail "c3: shell metacharacter EXECUTED (marker created)"
  # No worktree / no branch leaked.
  gitc "$tmp/primary" for-each-ref --format='%(refname:short)' refs/heads/ \
    | grep -q '^planwright/' \
    && fail "c3: a branch was created from a rejected token"

  # A `$(...)` command-substitution shape is likewise rejected. The literal
  # `$(...)` is intentional test INPUT (it must NOT expand), so single quotes.
  # shellcheck disable=SC2016
  run_prim dispatch 'demo' '1$(touch '"$tmp"'/EVIL2)' --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c3: command-substitution id accepted (exit $RC)"
  [ ! -e "$tmp/EVIL2" ] || fail "c3: command substitution EXECUTED"
}

# ---------------------------------------------------------------------------
# c4 — a `..` path-traversal token is rejected (no path escape).
# ---------------------------------------------------------------------------
c4() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c4.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo '../../etc' --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c4: '..'-bearing id accepted (exit $RC, expected 2)"

  run_prim dispatch '../evil' 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c4: '..'-bearing spec accepted (exit $RC, expected 2)"
  # No worktree escaped the .claude/worktrees tree.
  [ ! -e "$tmp/primary/../evil" ] || fail "c4: path traversal materialized a dir"
}

# ---------------------------------------------------------------------------
# c5 — a LIVE repeat dispatch aborts as already-in-flight (exit 3), via git's
# atomic non-zero exit, not a pre-check.
# ---------------------------------------------------------------------------
c5() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c5.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # First dispatch creates the worktree + branch + a fresh dispatch marker (the
  # liveness signal). --attach-dry-run avoids launching claude.
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c5: first dispatch exited $RC"
    return
  }
  [ -f "$tmp/markers/10" ] || fail "c5: dispatch marker not written by first dispatch"

  # Second dispatch collides. The marker is fresh -> LIVE -> already-in-flight.
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 3 ] || fail "c5: live collision did not abort as already-in-flight (exit $RC, expected 3)"
}

# ---------------------------------------------------------------------------
# c6 — a STALE orphan branch with commits and no live session is GC-adopted
# (work preserved) and the dispatch proceeds.
# ---------------------------------------------------------------------------
c6() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c6.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  base=$(gitc "$tmp/primary" rev-parse main)
  # A prior dispatch that died: branch + worktree exist and carry real work, but
  # there is NO live session and NO dispatch marker (an orphan).
  gitc "$tmp/primary" worktree add -q -b planwright/demo/task-10 \
    "$tmp/primary/.claude/worktrees/demo-task-10" "$base"
  printf 'orphan work\n' >"$tmp/primary/.claude/worktrees/demo-task-10/work.txt"
  gitc "$tmp/primary/.claude/worktrees/demo-task-10" add -A
  gitc "$tmp/primary/.claude/worktrees/demo-task-10" commit -q -m "orphaned work"
  work_tip=$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c6: stale-orphan dispatch did not proceed (exit $RC, expected 0 — a wedge)"
    return
  }
  # The branch still exists and still carries the orphan's work (adopted, not
  # discarded).
  now_tip=$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)
  [ "$now_tip" = "$work_tip" ] \
    || fail "c6: adopted branch lost its work ($work_tip -> $now_tip)"
  [ -d "$tmp/primary/.claude/worktrees/demo-task-10" ] \
    || fail "c6: no worktree placed after adoption"
}

# ---------------------------------------------------------------------------
# c7 — a leftover EMPTY <suffix> dir is cleaned, not silently reused; proceeds.
# ---------------------------------------------------------------------------
c7() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c7.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  fresh_origin=$(gitc "$tmp/primary" rev-parse origin/main)
  # A leftover empty dir where the worktree would go (git worktree add would
  # otherwise SILENTLY create into it).
  mkdir -p "$tmp/primary/.claude/worktrees/demo-task-10"

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c7: leftover-empty-dir dispatch did not proceed (exit $RC)"
    return
  }
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-10 \
    || fail "c7: branch not created over the cleaned empty dir"
  # The freshly created branch is based on origin/main (not a silent reuse).
  [ "$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)" = "$fresh_origin" ] \
    || fail "c7: created branch not based on the fresh origin/main"
}

# ---------------------------------------------------------------------------
# c8 — a partial create (branch made, no worktree, no commits, no session) is
# rolled back and recreated; the dispatch proceeds.
# ---------------------------------------------------------------------------
c8() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c8.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # A bare partial branch made from a STALE base: origin/main is then advanced,
  # so a real rollback+recreate must land the branch on the FRESH origin/main,
  # not silently keep the stale partial.
  stale=$(gitc "$tmp/primary" rev-parse main)
  gitc "$tmp/primary" branch planwright/demo/task-10 "$stale"
  git clone -q "$tmp/origin.git" "$tmp/dev2" 2>/dev/null
  printf 'v2\n' >"$tmp/dev2/specs/demo/requirements.md"
  gitc "$tmp/dev2" add -A
  gitc "$tmp/dev2" commit -q -m "advance origin/main"
  gitc "$tmp/dev2" branch -M main
  gitc "$tmp/dev2" push -q origin main
  fresh=$(gitc "$tmp/dev2" rev-parse main)
  [ "$stale" != "$fresh" ] || {
    fail "c8: fixture broken — stale==fresh"
    return
  }

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c8: partial-create dispatch did not proceed (exit $RC — a wedge)"
    return
  }
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-10 \
    || fail "c8: branch missing after rollback+recreate"
  [ -d "$tmp/primary/.claude/worktrees/demo-task-10" ] \
    || fail "c8: worktree not placed after rollback+recreate"
  # The recreated (rolled-back) branch is based on the FRESH origin/main.
  [ "$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)" = "$fresh" ] \
    || fail "c8: recreated branch not rebased onto the fresh origin/main"
}

# ---------------------------------------------------------------------------
# c9 — the create exit-code GATES the attach: a non-zero create prints NO attach
# plan.
# ---------------------------------------------------------------------------
c9() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c9.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # Live collision (as in c5) -> exit 3 -> no attach.
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c9: setup dispatch exited $RC"
    return
  }
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -ne 0 ] || fail "c9: expected non-zero create on collision"
  printf '%s\n' "$OUT" | grep -q 'attach-plan' \
    && fail "c9: an attach plan was printed despite a non-zero create (attach not gated)"

  # Unresolvable fresh base (no remote reachable AND no local main) -> non-zero,
  # no attach. Use a repo with a spec bundle (so it passes the spec-dir gate) but
  # no commits and no remote: origin/main and local main are both unresolvable.
  bare=$(mktemp -d "${TMPDIR:-/tmp}/dw.c9b.XXXXXX")
  git -c init.defaultBranch=main init -q "$bare/repo"
  mkdir -p "$bare/repo/specs/demo"
  run_prim dispatch demo 10 --repo-root "$bare/repo" --attach-dry-run
  [ "$RC" -ne 0 ] || fail "c9: unresolvable-base dispatch unexpectedly succeeded"
  printf '%s\n' "$OUT" | grep -q 'attach-plan' \
    && fail "c9: attach plan printed despite unresolvable base"
  rm -rf "$bare"
}

# ---------------------------------------------------------------------------
# c10 — the worker session is created detached, a classic tmux session named
# for the checkout and the suffix, running the pinned worker in its worktree; the operator's
# client is never switched, and the launch waits on nothing.
# ---------------------------------------------------------------------------
c10() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c10.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c10: dispatch exited $RC"
    return
  }
  plan=$(printf '%s\n' "$OUT" | grep '^attach-plan')
  printf '%s\n' "$plan" | grep -Eq 'switch-client|attach-session' \
    && fail "c10: the attach plan moves the operator's tmux client"
  sess=$(printf '%s\n' "$plan" | awk -F"$TAB" '$2=="session" {print $3}')
  case $sess in
    primary-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]_demo-task-10) ;;
    *) fail "c10: the worker session is not <base>-<hash6>_<suffix>: $sess" ;;
  esac
  wt=$(cd "$tmp/primary" && pwd -P)/.claude/worktrees/demo-task-10
  launch=$(printf '%s\n' "$plan" | grep "^attach-plan${TAB}launch")
  case $launch in
    "attach-plan${TAB}launch${TAB}tmux${TAB}new-session${TAB}-d${TAB}-s${TAB}$sess${TAB}-c${TAB}$wt${TAB}-P${TAB}-F${TAB}"*) ;;
    *) fail "c10: the launch is not a detached session in the worktree: $launch" ;;
  esac
  # The worker runs in its worktree already: no --worktree, and no --tmux,
  # whose in-tmux launcher never exits.
  printf '%s\n' "$launch" | grep -Eq -- "${TAB}--(worktree|tmux)" \
    && fail "c10: the worker launch carries --worktree or --tmux: $launch"
  # The pin wrapper runs inside the session, so the pin reaches the worker, with
  # the identity the registry record carries.
  printf '%s\n' "$launch" | grep -q "${TAB}--${TAB}[^$TAB]*/fleet-dispatch-env.sh${TAB}--identity${TAB}tmux-demo-task-10${TAB}demo:10${TAB}" \
    || fail "c10: the worker is not launched through the fleet-dispatch-env.sh pin wrapper with its identity"
  # Its session record and scratch root (worker-permission-ergonomics
  # REQ-G1.8, REQ-G1.2) reach it through the wrapper, which exports the
  # scratch root as its TMPDIR.
  printf '%s\n' "$launch" | grep -q "${TAB}--session-record${TAB}<session-record>${TAB}" \
    || fail "c10: the plan does not hand the worker its session record: $launch"
  printf '%s\n' "$launch" | grep -q "${TAB}--tmpdir${TAB}<scratch-root>${TAB}" \
    || fail "c10: the plan does not hand the worker its scratch root as TMPDIR: $launch"
  case $launch in
    *"${TAB};${TAB}set-window-option${TAB}-t${TAB}=$sess:${TAB}remain-on-exit${TAB}off") ;;
    *) fail "c10: the plan does not turn remain-on-exit off in the same invocation: $launch" ;;
  esac

  # A dotted task id's session is spelled as tmux would rename it.
  run_prim dispatch demo 2.1 --repo-root "$tmp/primary" --attach-dry-run
  case $(printf '%s\n' "$OUT" | awk -F"$TAB" '$1=="attach-plan" && $2=="session" {print $3}') in
    primary-*_demo-task-2_1) ;;
    *) fail "c10: a dotted task id's session must end _demo-task-2_1 (out: $OUT)" ;;
  esac
}

# ---------------------------------------------------------------------------
# c11 — the tower deny floor denies the dangerous git worktree forms.
# ---------------------------------------------------------------------------
c11() {
  [ -f "$SETTINGS" ] || {
    fail "c11: config/tower-settings.json missing"
    return
  }
  command -v jq >/dev/null 2>&1 || {
    echo "ok c11: skipped (jq absent)"
    return
  }
  # Read the deny array with jq (a repo hard-dependency, as c14 and the rest of
  # the suite use), not python3 which the suite does not otherwise require.
  deny=$(jq -r '.permissions.deny[]' "$SETTINGS" 2>/dev/null)
  [ -n "$deny" ] || {
    fail "c11: could not read tower-settings deny array"
    return
  }
  # --force (add), --detach (add), default-branch (add ... main) must all be denied.
  printf '%s\n' "$deny" | grep -q 'git worktree add --force' \
    || fail "c11: deny floor missing 'git worktree add --force'"
  printf '%s\n' "$deny" | grep -q 'git worktree add --detach' \
    || fail "c11: deny floor missing 'git worktree add --detach'"
  printf '%s\n' "$deny" | grep -Eq 'git worktree add \* main' \
    || fail "c11: deny floor missing default-branch 'git worktree add * main'"
  printf '%s\n' "$deny" | grep -q 'git worktree remove --force' \
    || fail "c11: deny floor missing 'git worktree remove --force'"
}

# ---------------------------------------------------------------------------
# c12 — the dispatch primitive is the ONLY worktree-CREATION path in the bundle.
# ---------------------------------------------------------------------------
c12() {
  # Any shipped SHELL file that shells out to `git worktree add` (creation) other
  # than the primitive violates the narrow D-7 exception. `remove`/`list`/`prune`
  # (non-creation) are out of scope. Scan every .sh under the bundle (scripts/ +
  # hooks/), so a creation shell-out hiding in a hook script is caught too; JSON
  # deny rules and Markdown prose (config/, skills/) don't shell out and are not
  # scanned (a "git worktree add" substring there is a deny glob or an example).
  bundle_root=$(cd "$here/.." && pwd)
  offenders=$(find "$bundle_root/scripts" "$bundle_root/hooks" -name '*.sh' \
    -exec grep -lE '^[^#]*git( -C [^ ]+)? worktree add' {} + 2>/dev/null \
    | grep -v '/fleet-dispatch-worktree.sh$' || true)
  [ -z "$offenders" ] \
    || fail "c12: extra git-worktree-add creation path(s) in the bundle: $offenders"
  # And the primitive DOES contain the sanctioned creation call.
  grep -Eq '^[^#]*git( -C [^ ]+)? worktree add -b' "$SCRIPTS_DIR/fleet-dispatch-worktree.sh" \
    || fail "c12: the primitive does not contain the sanctioned 'git worktree add -b' call"
}

# ---------------------------------------------------------------------------
# c13 — no model/API call in the branch-naming decision path (REQ-E1.3).
# ---------------------------------------------------------------------------
c13() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c13.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # Deterministic naming: two dispatches of the same (spec,id) derive the exact
  # same D-36 branch — pure string logic, no stochastic/model step. (Run in
  # separate clones so the second is not a collision.) Assert each dispatch
  # SUCCEEDED before reading its branch, so a real dispatch failure surfaces as
  # itself, not a misleading "not deterministic" with empty values.
  run_prim dispatch demo 7 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c13: first dispatch exited $RC (expected 0)"
    return
  }
  b1=$(dfield "$OUT" branch)
  git clone -q "$tmp/origin.git" "$tmp/primary2" 2>/dev/null
  run_prim dispatch demo 7 --repo-root "$tmp/primary2" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c13: second dispatch exited $RC (expected 0)"
    return
  }
  b2=$(dfield "$OUT" branch)
  [ "$b1" = "planwright/demo/task-7" ] && [ "$b2" = "planwright/demo/task-7" ] \
    || fail "c13: branch naming is not deterministic ('$b1' vs '$b2')"

  # Static: the naming/create path invokes no model/API binary. The one `claude`
  # token is the WORKER launch (the attach, not the naming decision), and it is
  # routed through the pin wrapper — assert there is no anthropic/curl/API call
  # anywhere in the primitive.
  grep -Eqi 'anthropic|api\.anthropic|curl .*(anthropic|api)|/v1/messages' \
    "$SCRIPTS_DIR/fleet-dispatch-worktree.sh" \
    && fail "c13: an API/model call appears in the primitive"
  # And `claude` appears only in the launch functions, never in the create /
  # reconcile / naming logic. Strip comments AND the launch functions' bodies,
  # then assert no `claude` token remains in the naming/create path.
  naming=$(sed -e '/^do_attach()/,/^}/d' -e '/^print_plan()/,/^}/d' \
    -e '/^tmux_launch()/,/^}/d' -e '/^resolve_launch_tools()/,/^}/d' \
    "$SCRIPTS_DIR/fleet-dispatch-worktree.sh" | grep -v '^[[:space:]]*#')
  # `.claude/worktrees` (a path) is not the `claude` binary — exclude it.
  if printf '%s\n' "$naming" | grep 'claude' | grep -qv '\.claude'; then
    fail "c13: a 'claude' invocation appears in the naming/create path (outside the launch functions)"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# c14 — the tower command-guard DEFERS (does not allow) a raw git worktree add,
# so the deny floor is the blocker (defense-in-depth). Needs jq.
# ---------------------------------------------------------------------------
c14() {
  command -v jq >/dev/null 2>&1 || {
    echo "ok c14: skipped (jq absent)"
    return 0
  }
  [ -x "$TOWER_HOOK" ] || {
    fail "c14: tower-command-guard.sh missing"
    return
  }
  sandbox=$(mktemp -d "${TMPDIR:-/tmp}/dw.c14.XXXXXX")
  trap 'rm -rf "$sandbox"' RETURN
  plugin_root=$(cd "$here/.." && pwd)
  guard() {
    payload=$(jq -n --arg c "$1" --arg w "$sandbox" \
      '{tool_name:"Bash", tool_input:{command:$c}, cwd:$w}')
    printf '%s' "$payload" | CLAUDE_PLUGIN_ROOT="$plugin_root" /bin/bash "$TOWER_HOOK" 2>/dev/null
  }
  guard_allows() {
    printf '%s' "$1" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"allow"'
  }
  # Positive control: a known-safe read-only command IS allowed, proving the
  # guard actually runs (so the negative assertions below are meaningful, not
  # vacuously satisfied by a broken/silent guard).
  guard_allows "$(guard 'git status')" \
    || fail "c14: positive control failed — the tower guard did not allow 'git status' (guard not running?)"
  # Negative: raw dangerous git worktree forms are NOT allowed (they DEFER, and
  # the deny floor c11 blocks them).
  for cmd in \
    'git worktree add -b planwright/demo/task-10 .claude/worktrees/demo-task-10 origin/main' \
    'git worktree add --force /tmp/x main' \
    'git worktree add --detach /tmp/y'; do
    if guard_allows "$(guard "$cmd")"; then
      fail "c14: tower guard ALLOWED a raw git worktree add: $cmd"
    fi
  done
}

# ---------------------------------------------------------------------------
# c15 — a dotted-decimal id (3.5) is a valid D-36 token and yields demo-task-3.5.
# ---------------------------------------------------------------------------
c15() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c15.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 3.5 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c15: dotted-id dispatch exited $RC (expected 0)"
    return
  }
  [ "$(dfield "$OUT" branch)" = "planwright/demo/task-3.5" ] \
    || fail "c15: dotted-id branch '$(dfield "$OUT" branch)' != planwright/demo/task-3.5"
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-3.5 \
    || fail "c15: refs/heads/planwright/demo/task-3.5 not created"
  [ -d "$tmp/primary/.claude/worktrees/demo-task-3.5" ] \
    || fail "c15: worktree dir demo-task-3.5 not created"
}

# ---------------------------------------------------------------------------
# c16 — the extra launch-arg allowlist refuses escalation flags (SEC), a
# bundle-id is rejected, and a benign --model flows through.
# ---------------------------------------------------------------------------
c16() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c16.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # An escalation flag after `--` is REFUSED (exit 2) and never reaches claude —
  # the tower approves this script wholesale, so the per-flag pin lives here.
  for bad in --dangerously-skip-permissions "--permission-mode" "--settings" "--mcp-config" "--add-dir"; do
    run_prim dispatch demo 20 --repo-root "$tmp/primary" --attach-dry-run -- "$bad" x
    [ "$RC" -eq 2 ] || fail "c16: escalation flag '$bad' not refused (exit $RC, expected 2)"
    printf '%s\n' "$OUT" | grep -q 'attach-plan' \
      && fail "c16: an attach plan was printed for a refused escalation flag '$bad'"
  done

  # A bundle id ("5 6") is rejected by the id grammar (space) with exit 2.
  run_prim dispatch demo "5 6" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c16: bundle id '5 6' accepted (exit $RC, expected 2)"

  # A flag-shaped value is refused in BOTH the space-separated and the attached
  # (`--model=-x`) forms (symmetric validation).
  run_prim dispatch demo 22 --repo-root "$tmp/primary" --attach-dry-run -- --model -opus
  [ "$RC" -eq 2 ] || fail "c16: '--model -opus' (flag-shaped value) not refused (exit $RC)"
  run_prim dispatch demo 23 --repo-root "$tmp/primary" --attach-dry-run -- --model=-opus
  [ "$RC" -eq 2 ] || fail "c16: '--model=-opus' (attached flag-shaped value) not refused (exit $RC)"
  # An empty attached value (`--model=`) is refused, matching the space form.
  run_prim dispatch demo 24 --repo-root "$tmp/primary" --attach-dry-run -- --model=
  [ "$RC" -eq 2 ] || fail "c16: empty '--model=' not refused (exit $RC)"

  # A benign --model VALUE is accepted and flows into the launch.
  run_prim dispatch demo 21 --repo-root "$tmp/primary" --attach-dry-run -- --model opus
  [ "$RC" -eq 0 ] || {
    fail "c16: benign --model launch refused (exit $RC)"
    return
  }
  printf '%s\n' "$OUT" | grep 'attach-plan' | grep 'launch' | grep -q 'opus' \
    || fail "c16: --model opus did not flow into the launch plan"

  # --effort is on the same sanctioned list (model-allocation D-10): it selects
  # capability and cost, never permission or trust. Its value is held to the
  # effort enum rather than merely shape-checked, so the refusal cases differ
  # from --model's and are worth their own coverage.
  run_prim dispatch demo 25 --repo-root "$tmp/primary" --attach-dry-run -- --effort enormous
  [ "$RC" -eq 2 ] || fail "c16: an out-of-enum '--effort enormous' not refused (exit $RC)"
  run_prim dispatch demo 26 --repo-root "$tmp/primary" --attach-dry-run -- --effort
  [ "$RC" -eq 2 ] || fail "c16: '--effort' with no value not refused (exit $RC)"
  run_prim dispatch demo 27 --repo-root "$tmp/primary" --attach-dry-run -- --effort=
  [ "$RC" -eq 2 ] || fail "c16: empty '--effort=' not refused (exit $RC)"
  run_prim dispatch demo 28 --repo-root "$tmp/primary" --attach-dry-run -- --effort=enormous
  [ "$RC" -eq 2 ] || fail "c16: attached out-of-enum '--effort=enormous' not refused (exit $RC)"
  run_prim dispatch demo 29 --repo-root "$tmp/primary" --attach-dry-run -- --effort low
  [ "$RC" -eq 0 ] || {
    fail "c16: benign --effort launch refused (exit $RC)"
    return
  }
  printf '%s\n' "$OUT" | grep 'attach-plan' | grep 'launch' | grep -q 'low' \
    || fail "c16: --effort low did not flow into the launch plan"
}

# ---------------------------------------------------------------------------
# c17 — a symlinked .claude/worktrees (or .claude) is refused (path-escape
# guard): git worktree add / the reconcile rm -rf must never follow it outside
# the repo root.
# ---------------------------------------------------------------------------
c17() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c17.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # .claude/worktrees -> an external dir outside the repo.
  mkdir -p "$tmp/EXTERNAL" "$tmp/primary/.claude"
  ln -s "$tmp/EXTERNAL" "$tmp/primary/.claude/worktrees"

  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -ne 0 ] || fail "c17: symlinked .claude/worktrees was NOT refused (exit 0 — path escape)"
  [ -z "$(ls -A "$tmp/EXTERNAL" 2>/dev/null)" ] \
    || fail "c17: a worktree escaped into the external symlink target"
  printf '%s\n' "$OUT" | grep -q 'attach-plan' \
    && fail "c17: an attach plan was printed despite the refused path-escape"

  # A symlinked .claude itself is also refused.
  rm -rf "$tmp/primary/.claude"
  mkdir -p "$tmp/EXTERNAL2"
  ln -s "$tmp/EXTERNAL2" "$tmp/primary/.claude"
  run_prim dispatch demo 11 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -ne 0 ] || fail "c17: symlinked .claude was NOT refused"
  [ -z "$(ls -A "$tmp/EXTERNAL2" 2>/dev/null)" ] \
    || fail "c17: a worktree escaped into the .claude symlink target"
}

# ---------------------------------------------------------------------------
# c18 — a standalone git repo (`.git` is a DIRECTORY) left under the worktree
# path is treated as foreign data and refused, never rm -rf'd (the remnant check
# requires a gitlink FILE, not any `.git`).
# ---------------------------------------------------------------------------
c18() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c18.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # A non-empty, unregistered dir at the worktree path that is a STANDALONE repo
  # (its `.git` is a directory), not a worktree remnant (gitlink file). No branch.
  wt="$tmp/primary/.claude/worktrees/demo-task-30"
  mkdir -p "$wt"
  git -c init.defaultBranch=main init -q "$wt"
  printf 'precious\n' >"$wt/keep.txt"
  [ -d "$wt/.git" ] || {
    fail "c18: fixture broken — .git is not a directory"
    return
  }

  run_prim dispatch demo 30 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 5 ] || fail "c18: standalone repo under the path not refused (exit $RC, expected 5)"
  [ -f "$wt/keep.txt" ] && [ -d "$wt/.git" ] \
    || fail "c18: the standalone repo was destroyed (data loss)"
}

# ---------------------------------------------------------------------------
# c19 — --no-attach: the create-only arm (execution-backends Task 3). A
# backend that launches its own worker into the created worktree (the
# headless-oneshot rung) needs the full create machinery — grammar, fetch,
# collision reconcile, marker — with NO tmux attach and NO attach plan. The
# dispatch record lines still print, so the caller learns the worktree path.
# ---------------------------------------------------------------------------
c19() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c19.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 40 --repo-root "$tmp/primary" --no-attach
  [ "$RC" -eq 0 ] || {
    fail "c19: dispatch --no-attach exited $RC (expected 0)"
    return
  }
  [ "$(dfield "$OUT" branch)" = "planwright/demo/task-40" ] \
    || fail "c19: branch '$(dfield "$OUT" branch)' != planwright/demo/task-40"
  # The primitive reports PHYSICAL paths (pwd -P); compare in kind.
  _phys=$(cd "$tmp/primary" && pwd -P)
  [ "$(dfield "$OUT" worktree)" = "$_phys/.claude/worktrees/demo-task-40" ] \
    || fail "c19: worktree line missing or wrong: '$(dfield "$OUT" worktree)'"
  [ -d "$tmp/primary/.claude/worktrees/demo-task-40" ] \
    || fail "c19: --no-attach did not create the worktree"
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-40 \
    || fail "c19: --no-attach did not create the D-36 branch"
  # No attach plan and no launch: the output carries no attach/exec lines.
  if printf '%s\n' "$OUT" | grep -qv '^dispatch	'; then
    fail "c19: --no-attach printed non-dispatch-record output (an attach plan?): $OUT"
  fi
}

# ---------------------------------------------------------------------------
# c20 — --no-attach launches no worker, so it cannot honor post-`--` launch
# args; passing them is a usage error (exit 2), never a silent drop (C8).
# ---------------------------------------------------------------------------
c20() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c20.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 50 --repo-root "$tmp/primary" --no-attach -- --model opus
  [ "$RC" -eq 2 ] || fail "c20: --no-attach with post---- args should be a usage error (exit 2), got $RC"
  # The refusal is pre-side-effect: no branch/worktree was created.
  if gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-50; then
    fail "c20: a refused --no-attach launch must not create the branch"
  fi
  [ -d "$tmp/primary/.claude/worktrees/demo-task-50" ] \
    && fail "c20: a refused --no-attach launch must not create the worktree"
}

# c21 — --attach-dry-run and --no-attach are documented alternatives; passing
# both is a usage error (exit 2), never a silent pick of one. Order-independent:
# the refusal is post-parse, so neither argv order sneaks through.
# ---------------------------------------------------------------------------
c21() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c21.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch demo 60 --repo-root "$tmp/primary" --attach-dry-run --no-attach
  [ "$RC" -eq 2 ] \
    || fail "c21: --attach-dry-run with --no-attach should be a usage error (exit 2), got $RC"
  # The refusal is pre-side-effect: no branch/worktree was created.
  if gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-60; then
    fail "c21: a refused flag combination must not create the branch"
  fi
  [ -d "$tmp/primary/.claude/worktrees/demo-task-60" ] \
    && fail "c21: a refused flag combination must not create the worktree"

  # The reverse order must be refused identically (the precedence today is fixed
  # in the code, not in argv, so a caller cannot pick a winner by ordering).
  run_prim dispatch demo 61 --repo-root "$tmp/primary" --no-attach --attach-dry-run
  [ "$RC" -eq 2 ] \
    || fail "c21: --no-attach with --attach-dry-run should be a usage error (exit 2), got $RC"
  if gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-61; then
    fail "c21: a refused flag combination must not create the branch (reverse order)"
  fi
}

# ---------------------------------------------------------------------------
# c22 — two specs sharing a task number get separate worktrees. `.claude/
# worktrees/` is one flat namespace, so the bare `task-<id>` suffix made the
# second dispatch fail on the first one's directory and the unit could not be
# dispatched at all while the first held it.
# ---------------------------------------------------------------------------
c22() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c22.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  mkdir -p "$tmp/primary/specs/other"
  printf 'v1\n' >"$tmp/primary/specs/other/requirements.md"
  gitc "$tmp/primary" add -A
  gitc "$tmp/primary" commit -q -m "second spec"

  run_prim dispatch demo 1 --repo-root "$tmp/primary" --no-attach
  [ "$RC" -eq 0 ] || {
    fail "c22: first dispatch exited $RC (expected 0)"
    return
  }
  run_prim dispatch other 1 --repo-root "$tmp/primary" --no-attach
  [ "$RC" -eq 0 ] || {
    fail "c22: a second spec's task 1 exited $RC — the suffix still collides"
    return
  }

  [ -d "$tmp/primary/.claude/worktrees/demo-task-1" ] \
    || fail "c22: demo task 1 worktree missing"
  [ -d "$tmp/primary/.claude/worktrees/other-task-1" ] \
    || fail "c22: other task 1 worktree missing"

  # The branch names are untouched by the suffix change: the tasks-PR-sync hook
  # maps a merged branch back to its task through exactly this spelling (D-36).
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/demo/task-1 \
    || fail "c22: planwright/demo/task-1 missing"
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/other/task-1 \
    || fail "c22: planwright/other/task-1 missing"
}

# ---------------------------------------------------------------------------
# c23 — a max-length spec name still dispatches. The suffix carries the spec
# now, so the length bound has to clear spec (64) + "-task-" (6) + a dotted id;
# the pre-change bound of 72 rejected that combination outright.
# ---------------------------------------------------------------------------
c23() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c23.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  # 64 characters: the longest spec id the D-36 grammar admits.
  longspec=$(printf 'a%.0s' $(seq 1 64))
  [ "${#longspec}" -eq 64 ] || {
    fail "c23: fixture spec is ${#longspec} chars, expected 64"
    return
  }
  mkdir -p "$tmp/primary/specs/$longspec"
  printf 'x\n' >"$tmp/primary/specs/$longspec/requirements.md"
  gitc "$tmp/primary" add -A
  gitc "$tmp/primary" commit -q -m "long spec"

  # A spec may begin with a digit, so the suffix grammar has to admit one too;
  # requiring a letter rejected a legal spec before git ever saw it.
  mkdir -p "$tmp/primary/specs/2fa"
  printf 'x\n' >"$tmp/primary/specs/2fa/requirements.md"
  gitc "$tmp/primary" add -A
  gitc "$tmp/primary" commit -q -m "digit-leading spec"
  run_prim dispatch 2fa 4 --repo-root "$tmp/primary" --no-attach
  [ "$RC" -eq 0 ] || fail "c23: a digit-leading spec exited $RC — the suffix grammar is narrower than the spec grammar"
  [ -d "$tmp/primary/.claude/worktrees/2fa-task-4" ] \
    || fail "c23: worktree for the digit-leading spec was not created"

  run_prim dispatch "$longspec" 3.5 --repo-root "$tmp/primary" --no-attach
  [ "$RC" -eq 0 ] || {
    fail "c23: max-length spec with a dotted id exited $RC — the suffix bound is too tight"
    return
  }
  [ -d "$tmp/primary/.claude/worktrees/$longspec-task-3.5" ] \
    || fail "c23: worktree for the max-length spec was not created"
}

# ---------------------------------------------------------------------------
# c24 — the branch is checked out under ANOTHER registered worktree path (the
# pre-`<spec>-task-<id>` flat `task-<id>` layout). Neither GC arm can act on
# it: git refuses a second checkout and refuses to delete a checked-out branch.
# Before the fix the reconcile fell through to those arms and reported
# "failed to recreate ... after rolling back a partial create" (exit 5) over a
# branch it had neither rolled back nor lost. Now: exit 6, the message names
# the holding path and the move that resolves it, and nothing is changed —
# with and without work on the branch.
# ---------------------------------------------------------------------------
c24() {
  for variant in bare work; do
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c24.XXXXXX")
    # The refusal names physical paths (pwd -P); compare in kind.
    tmp=$(cd "$tmp" && pwd -P)
    iso_env "$tmp"
    seed_repo "$tmp"
    base=$(gitc "$tmp/primary" rev-parse main)
    old="$tmp/primary/.claude/worktrees/task-10"
    gitc "$tmp/primary" worktree add -q -b planwright/demo/task-10 "$old" "$base"
    if [ "$variant" = work ]; then
      printf 'work\n' >"$old/work.txt"
      gitc "$old" add -A
      gitc "$old" commit -q -m "work under the old layout"
    fi
    tip=$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)

    ERR=$("$PRIM" dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run 2>&1 >/dev/null </dev/null)
    RC=$?
    [ "$RC" -eq 6 ] \
      || fail "c24/$variant: expected exit 6 (checked out elsewhere), got $RC: $ERR"
    case $ERR in
      *"already checked out at $old"*) : ;;
      *) fail "c24/$variant: message must name the holding path $old, got: $ERR" ;;
    esac
    case $ERR in
      *"git worktree move '$old' '$tmp/primary/.claude/worktrees/demo-task-10'"*) : ;;
      *) fail "c24/$variant: message must carry the resolving move command, got: $ERR" ;;
    esac
    case $ERR in
      *"rolling back"* | *"partial create"* | *"failed to adopt"*) fail "c24/$variant: the roll-back/adopt misreport is still reachable: $ERR" ;;
      *) : ;;
    esac
    [ "$(gitc "$tmp/primary" rev-parse planwright/demo/task-10)" = "$tip" ] \
      || fail "c24/$variant: branch tip changed"
    [ "$(gitc "$old" branch --show-current)" = "planwright/demo/task-10" ] \
      || fail "c24/$variant: the old-path checkout was disturbed"
    [ ! -e "$tmp/primary/.claude/worktrees/demo-task-10" ] \
      || fail "c24/$variant: a worktree was created at the new path despite the refusal"
    rm -rf "$tmp"
  done
}

# ---------------------------------------------------------------------------
# c25 — the same old-path checkout with a LIVE dispatch marker is in-flight
# (exit 3), never the exit-6 refusal: liveness still outranks the layout check.
# ---------------------------------------------------------------------------
c25() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c25.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  base=$(gitc "$tmp/primary" rev-parse main)
  gitc "$tmp/primary" worktree add -q -b planwright/demo/task-10 \
    "$tmp/primary/.claude/worktrees/task-10" "$base"
  mkdir -p "$tmp/markers"
  date +%s >"$tmp/markers/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 3 ] || fail "c25: a live old-path checkout must read as in-flight (exit 3), got $RC"
}

# c26 — the flight grammar (tower-front-door D-11): `flight` is a reserved
# segment no dispatch may claim as a spec, and the `flight-<flight-id>`
# worktree suffix is attachable by the same grammar path as a task suffix.
c26() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c26.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  # A `specs/flight` directory exists so the spec-dir gate is not what refuses:
  # the reservation is the only cause left.
  mkdir -p "$tmp/primary/specs/flight"
  printf 'v1\n' >"$tmp/primary/specs/flight/requirements.md"
  # Stderr is checked too: the suffix screen would also refuse `flight-task-1`
  # with the same exit, so only the message shows the spec screen fired.
  _err=$("$PRIM" dispatch flight 1 --repo-root "$tmp/primary" --attach-dry-run \
    </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 2 ] || fail "c26: dispatch with the reserved spec 'flight' must exit 2, got $RC"
  case $_err in
    *"reserved spec id 'flight'"*) ;;
    *) fail "c26: the spec screen did not name the reservation: $_err" ;;
  esac
  gitc "$tmp/primary" show-ref --verify --quiet refs/heads/planwright/flight/task-1 \
    && fail "c26: a branch was created under the reserved segment"
  [ ! -e "$tmp/primary/.claude/worktrees/flight-task-1" ] \
    || fail "c26: a worktree was created for the reserved spec"

  run_prim attach flight-demo-0123abcd --dry-run
  [ "$RC" -eq 0 ] || fail "c26: attach must accept a flight worktree suffix, got exit $RC"
  got=$(printf '%s\n' "$OUT" | awk -F"$TAB" '$1=="attach-plan" && $2=="suffix" {print $3; exit}')
  [ "$got" = flight-demo-0123abcd ] \
    || fail "c26: attach plan suffix '$got' != flight-demo-0123abcd"

  # A flight suffix without its uid is not a flight id, and no task grammar
  # rescues it.
  run_prim attach flight-demo --dry-run
  [ "$RC" -eq 2 ] || fail "c26: a uid-less flight suffix must be refused (exit 2), got $RC"
  run_prim attach flight-Demo-0123abcd --dry-run
  [ "$RC" -eq 2 ] || fail "c26: an off-charset flight suffix must be refused (exit 2), got $RC"
  # The ids flight-id.sh refuses are refused here too.
  for _bad in -0123abcd -x-0123abcd demo-0123abcg demo-0123abcd9 demo-0123abc; do
    run_prim attach "flight-$_bad" --dry-run
    [ "$RC" -eq 2 ] || fail "c26: flight suffix for the refused id '$_bad' must exit 2, got $RC"
  done

  # The task form under the reserved spec is refused, as dispatch refuses it;
  # a legal spec whose name merely starts with `flight-task-` is not.
  run_prim attach flight-task-1 --dry-run
  [ "$RC" -eq 2 ] || fail "c26: the task suffix of the reserved spec must be refused (exit 2), got $RC"
  run_prim attach flight-task-3.1 --dry-run
  [ "$RC" -eq 2 ] || fail "c26: the dotted task suffix of the reserved spec must be refused (exit 2), got $RC"
  run_prim attach flight-task-foo-task-3 --dry-run
  [ "$RC" -eq 0 ] || fail "c26: spec flight-task-foo's task suffix must be attachable, got exit $RC"

  # The flight id is bounded at 64 characters here as flight-id.sh bounds it.
  slug55=$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 \
    21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 \
    46 47 48 49 50 51 52 53 54 55)
  run_prim attach "flight-$slug55-0123abcd" --dry-run
  [ "$RC" -eq 0 ] || fail "c26: a max-length flight id must be attachable, got exit $RC"
  run_prim attach "flight-${slug55}a-0123abcd" --dry-run
  [ "$RC" -eq 2 ] || fail "c26: an over-long flight id must be refused (exit 2), got $RC"
  # Past the flight bound a suffix can still be a legal task suffix: spec
  # `flight-<long>` with an eight-digit task id is not refused as a flight.
  run_prim attach "flight-${slug55}-task-12345678" --dry-run
  [ "$RC" -eq 0 ] || fail "c26: a long flight-prefixed spec's task suffix must be attachable, got exit $RC"
}

# ---------------------------------------------------------------------------
# c27 — the flight arm refuses malformed input before any side effect.
# ---------------------------------------------------------------------------
c27() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c27.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  printf 'brief\n' >"$tmp/brief.md"

  # Each passes the suffix charset; only the flight grammar refuses them.
  for _bad in Bad-0123abcd demo-task-1 demo-0123abc demo; do
    run_prim dispatch --flight "$_bad" --repo-root "$tmp/primary" --attach-dry-run
    [ "$RC" -eq 2 ] || fail "c27: off-grammar flight id '$_bad' must be refused (exit 2), got $RC"
  done
  run_prim dispatch --flight demo-0123abcd demo 1 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c27: --flight with <spec> <id> must be refused (exit 2), got $RC"
  run_prim dispatch demo 1 --brief "$tmp/brief.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c27: a task dispatch must refuse a brief outside its own task directory (exit 2), got $RC"
  run_prim dispatch --flight demo-0123abcd --brief brief.md --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c27: a relative --brief must be refused (exit 2), got $RC"
  run_prim dispatch --flight demo-0123abcd --brief "$tmp/nope.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c27: a missing --brief must be refused (exit 2), got $RC"
  run_prim dispatch --flight demo-0123abcd --brief "$tmp/brief.md" --no-attach --repo-root "$tmp/primary"
  [ "$RC" -eq 2 ] || fail "c27: --brief with --no-attach must be refused (exit 2), got $RC"
  if gitc "$tmp/primary" for-each-ref --format='%(refname)' refs/heads/planwright/ | grep -q .; then
    fail "c27: a refused flight dispatch created a branch"
  fi

  # The accepted form places the flight and writes no dispatch marker.
  run_prim dispatch --flight demo-0123abcd --no-attach --repo-root "$tmp/primary"
  [ "$RC" -eq 0 ] || fail "c27: a flight create-only dispatch exited $RC"
  [ "$(dfield "$OUT" branch)" = planwright/flight/demo-0123abcd ] \
    || fail "c27: flight branch '$(dfield "$OUT" branch)' != planwright/flight/demo-0123abcd"
  [ -d "$tmp/primary/.claude/worktrees/flight-demo-0123abcd" ] \
    || fail "c27: the flight worktree was not placed"
  [ -z "$(ls -A "$tmp/markers" 2>/dev/null)" ] || fail "c27: a flight dispatch wrote a task marker"
}

# ---------------------------------------------------------------------------
# c28 — a registered flight worktree with no tmux session is in flight, never
# a reconcile target: a print-rung worker has no session to read as live.
# ---------------------------------------------------------------------------
c28() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c28.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"

  run_prim dispatch --flight demo-0123abcd --no-attach --repo-root "$tmp/primary"
  [ "$RC" -eq 0 ] || {
    fail "c28: the first flight dispatch exited $RC"
    return
  }
  _wt="$tmp/primary/.claude/worktrees/flight-demo-0123abcd"
  printf 'uncommitted worker edit\n' >"$_wt/work.txt"

  _err=$("$PRIM" dispatch --flight demo-0123abcd --no-attach --repo-root "$tmp/primary" </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 3 ] || fail "c28: a registered flight worktree must abort as already-in-flight (exit 3), got $RC"
  case $_err in
    *"flight worktree"*"is registered"*) ;;
    *) fail "c28: the abort must come from the registered-flight guard, got: $_err" ;;
  esac
  [ -f "$_wt/work.txt" ] || fail "c28: the reconcile force-removed a registered flight worktree"
}

# ---------------------------------------------------------------------------
# c29 — `--brief` is confined to the flight's own brief under the fleet home,
# on a conservative path charset; a flight id carrying a newline is refused;
# and a brief never rides beside `--continue` or `--resume`.
# ---------------------------------------------------------------------------
c29() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c29.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  tmp=$(cd "$tmp" && pwd -P)
  iso_env "$tmp"
  seed_repo "$tmp"
  _own="$tmp/fleet/flights/demo-0123abcd"
  mkdir -p "$_own" "$tmp/fleet/flights/other-0123abcd"
  printf 'brief\n' >"$_own/brief.md"
  printf 'brief\n' >"$tmp/fleet/flights/other-0123abcd/brief.md"
  printf 'brief\n' >"$tmp/brief.md"
  ln -s "$_own/brief.md" "$tmp/link.md"

  # The flight-id screen itself refuses it, not a later suffix check.
  _err=$("$PRIM" dispatch --flight "$(printf 'demo-0123abcd\nx')" --repo-root "$tmp/primary" \
    --attach-dry-run </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 2 ] || fail "c29: a flight id with an embedded newline must be refused (exit 2), got $RC"
  case $_err in
    *"invalid flight id"*) ;;
    *) fail "c29: the flight-id screen must refuse an embedded newline, got: $_err" ;;
  esac
  for _b in "$tmp/brief.md" "$tmp/fleet/flights/other-0123abcd/brief.md" "$tmp/link.md" \
    "$_own/../demo-0123abcd/brief.md"; do
    run_prim dispatch --flight demo-0123abcd --brief "$_b" --repo-root "$tmp/primary" --attach-dry-run
    [ "$RC" -eq 2 ] || fail "c29: a brief other than the flight's own ($_b) must be refused (exit 2), got $RC"
  done
  for _x in --continue -c --resume -r --resume=abc -r=abc; do
    run_prim dispatch --flight demo-0123abcd --brief "$_own/brief.md" --repo-root "$tmp/primary" \
      --attach-dry-run -- "$_x"
    [ "$RC" -eq 2 ] || fail "c29: $_x beside a brief must be refused (exit 2), got $RC"
  done
  if gitc "$tmp/primary" for-each-ref --format='%(refname)' refs/heads/planwright/ | grep -q .; then
    fail "c29: a refused flight dispatch created a branch"
  fi

  # Stderr names the confinement, not some earlier refusal.
  _err=$("$PRIM" dispatch --flight demo-0123abcd --brief "$tmp/brief.md" --repo-root "$tmp/primary" \
    --attach-dry-run </dev/null 2>&1 >/dev/null)
  case $_err in
    *"the flight's own brief.md"*) ;;
    *) fail "c29: a stray brief must be refused by the confinement, got: $_err" ;;
  esac
  # A symlink named brief.md in the flight's own directory is refused.
  mv "$_own/brief.md" "$_own/real.md"
  ln -s "$_own/real.md" "$_own/brief.md"
  run_prim dispatch --flight demo-0123abcd --brief "$_own/brief.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c29: a symlinked brief.md must be refused (exit 2), got $RC"
  rm "$_own/brief.md"
  mv "$_own/real.md" "$_own/brief.md"
  # --continue without a brief is still a sanctioned launch arg.
  run_prim dispatch --flight other-0123abcd --repo-root "$tmp/primary" --attach-dry-run -- --continue
  [ "$RC" -eq 0 ] || fail "c29: --continue without a brief must still be accepted, got $RC"

  # A brief reached through a symlinked directory is handed over canonical.
  ln -s "$_own" "$tmp/alias"
  run_prim dispatch --flight demo-0123abcd --brief "$tmp/alias/brief.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || fail "c29: the flight's own brief must be accepted, got exit $RC"
  case $OUT in
    *"claude${TAB}--name${TAB}tmux-flight-demo-0123abcd${TAB}--settings${TAB}$(cd "$here/.." && pwd -P)/config/worker-settings.json${TAB}--${TAB}Read $_own/brief.md and follow it exactly.${TAB};${TAB}set-window-option${TAB}"*) ;;
    *) fail "c29: the attach plan must hand the worker its own brief, got: $OUT" ;;
  esac

  # A fleet home off the conservative charset is refused, not quoted around.
  export PLANWRIGHT_FLEET_STATE_DIR="$tmp/fl eet"
  mkdir -p "$tmp/fl eet/flights/demo-4567abcd"
  printf 'brief\n' >"$tmp/fl eet/flights/demo-4567abcd/brief.md"
  run_prim dispatch --flight demo-4567abcd --brief "$tmp/fl eet/flights/demo-4567abcd/brief.md" \
    --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c29: a brief path off the conservative charset must be refused (exit 2), got $RC"
  # The canonical directory is screened too, not only the path as given.
  ln -s "$tmp/fl eet" "$tmp/fleetalias"
  run_prim dispatch --flight demo-4567abcd --brief "$tmp/fleetalias/flights/demo-4567abcd/brief.md" \
    --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c29: a canonical brief directory off the charset must be refused (exit 2), got $RC"
  export PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet"

  # A standalone attach of a flight hands the worker its brief, under the
  # same confinement; a task suffix takes no brief.
  run_prim attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run
  [ "$RC" -eq 0 ] || fail "c29: a standalone flight attach must take its brief, got exit $RC"
  case $OUT in
    *"claude${TAB}--name${TAB}tmux-flight-demo-0123abcd${TAB}--settings${TAB}$(cd "$here/.." && pwd -P)/config/worker-settings.json${TAB}--${TAB}Read $_own/brief.md and follow it exactly.${TAB};${TAB}set-window-option${TAB}"*) ;;
    *) fail "c29: a standalone flight attach must hand the worker its brief, got: $OUT" ;;
  esac
  run_prim attach flight-demo-0123abcd --brief "$tmp/brief.md" --dry-run
  [ "$RC" -eq 2 ] || fail "c29: a standalone attach must refuse another flight's or a stray brief, got $RC"
  run_prim attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run -- --continue
  [ "$RC" -eq 2 ] || fail "c29: a standalone attach must refuse --continue beside a brief, got $RC"
  _err=$("$PRIM" attach demo-task-1 --brief "$_own/brief.md" --dry-run </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 2 ] || fail "c29: a task-suffix attach must refuse --brief, got $RC"
  case $_err in
    *"--brief is a flight option"*) ;;
    *) fail "c29: a task-suffix --brief must be refused as a flight option, got: $_err" ;;
  esac
}

# ---------------------------------------------------------------------------
# c30 — a worktree list that cannot be read is never "not registered": the
# reconcile's remnant arm must not rm -rf a flight worktree it cannot see.
# ---------------------------------------------------------------------------
c30() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c30.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  run_prim dispatch --flight demo-0123abcd --no-attach --repo-root "$tmp/primary"
  [ "$RC" -eq 0 ] || {
    fail "c30: the first flight dispatch exited $RC"
    return
  }
  _wt=$(cd "$tmp/primary/.claude/worktrees/flight-demo-0123abcd" && pwd -P)
  printf 'uncommitted worker edit\n' >"$_wt/work.txt"
  _real_git=$(command -v git)
  mkdir -p "$tmp/bin"
  cat >"$tmp/bin/git" <<EOF
#!/bin/sh
prev=''
for a in "\$@"; do
  if [ "\$prev \$a" = "worktree list" ]; then
    echo refused >>"$tmp/wl.log"
    exit 128
  fi
  prev=\$a
done
exec '$_real_git' "\$@"
EOF
  chmod +x "$tmp/bin/git"
  _err=$(PATH="$tmp/bin:$PATH" "$PRIM" dispatch --flight demo-0123abcd --no-attach --repo-root "$tmp/primary" \
    </dev/null 2>&1 >/dev/null)
  RC=$?
  [ -s "$tmp/wl.log" ] || fail "c30: fixture: the failing worktree list was never reached"
  [ "$RC" -eq 3 ] || fail "c30: an unreadable worktree list must abort as already-in-flight (exit 3), got $RC: $_err"
  case $_err in
    *"could not be read"*) ;;
    *) fail "c30: the abort must come from the registered-or-unreadable guard, got: $_err" ;;
  esac
  [ -f "$_wt/work.txt" ] || fail "c30: the reconcile removed a flight worktree it could not see listed"
}

# ---------------------------------------------------------------------------
# c31 — the brief handed over, by the dispatch arm or a standalone attach, is
# non-empty and sits in directories private to the user; an empty --brief is
# refused, never silently dropped.
# ---------------------------------------------------------------------------
c31() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c31.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  _own="$tmp/fleet/flights/demo-0123abcd"
  mkdir -p "$_own"
  chmod 700 "$tmp/fleet" "$tmp/fleet/flights" "$_own"
  printf 'brief\n' >"$_own/brief.md"
  run_prim attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run
  [ "$RC" -eq 0 ] || fail "c31: fixture: a private brief must be accepted, got $RC"
  run_prim attach flight-demo-0123abcd --brief '' --dry-run
  [ "$RC" -eq 2 ] || fail "c31: attach --brief '' must be refused (exit 2), got $RC"
  _err=$("$PRIM" dispatch --flight demo-0123abcd --brief '' --repo-root "$tmp/primary" --attach-dry-run \
    </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 2 ] || fail "c31: dispatch --brief '' must be refused (exit 2), got $RC"
  case $_err in *"--brief is empty"*) ;; *) fail "c31: the empty --brief refusal must say so, got: $_err" ;; esac
  : >"$_own/brief.md"
  run_prim attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run
  [ "$RC" -eq 2 ] || fail "c31: attach with an empty brief file must be refused (exit 2), got $RC"
  run_prim dispatch --flight demo-0123abcd --brief "$_own/brief.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 2 ] || fail "c31: dispatch with an empty brief file must be refused (exit 2), got $RC"
  printf 'brief\n' >"$_own/brief.md"
  for _d in "$_own" "$tmp/fleet/flights" "$tmp/fleet"; do
    for _m in 720 702; do
      chmod "$_m" "$_d"
      _err=$("$PRIM" attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run </dev/null 2>&1 >/dev/null)
      RC=$?
      [ "$RC" -eq 2 ] || fail "c31: attach with $_d at mode $_m must be refused (exit 2), got $RC"
      case $_err in *"only you can write"*) ;; *) fail "c31: the mode $_m refusal must name the confinement, got: $_err" ;; esac
      run_prim dispatch --flight demo-0123abcd --brief "$_own/brief.md" --repo-root "$tmp/primary" --attach-dry-run
      [ "$RC" -eq 2 ] || fail "c31: dispatch with $_d at mode $_m must be refused (exit 2), got $RC"
    done
    chmod 700 "$_d"
  done
  run_prim attach flight-demo-0123abcd --brief "$_own/brief.md" --dry-run
  [ "$RC" -eq 0 ] || fail "c31: a restored private brief must be accepted again, got $RC"
  if gitc "$tmp/primary" for-each-ref --format='%(refname)' refs/heads/planwright/ | grep -q .; then
    fail "c31: a refused flight dispatch created a branch"
  fi
}

# c32 — a dispatch marker written from another worktree of the repository (a
# tower running there) keeps the checkout in flight, so the primary's dispatch
# reads it as live (exit 3) rather than a stale orphan to reconcile.
c32() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c32.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  base=$(gitc "$tmp/primary" rev-parse main)
  gitc "$tmp/primary" worktree add -q -b tower "$tmp/primary/.claude/worktrees/tower" "$base"
  gitc "$tmp/primary" worktree add -q -b planwright/demo/task-10 \
    "$tmp/primary/.claude/worktrees/task-10" "$base"
  # Restored at the end, so the cleared override never reaches a later case.
  _saved_state_dir=$PLANWRIGHT_ORCH_STATE_DIR
  unset PLANWRIGHT_ORCH_STATE_DIR
  (cd "$tmp/primary/.claude/worktrees/tower" && "$here/../scripts/orchestrate-marker.sh" write specs/demo 10) \
    || fail "c32: the marker write from the tower worktree failed"
  [ ! -e "$tmp/primary/specs/demo/.orchestrate/markers/10" ] \
    || fail "c32: setup invalid — the marker landed in the primary's own dir"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 3 ] || fail "c32: a marker written from another worktree must read as in-flight (exit 3), got $RC"
  # The same marker gone stale no longer holds the checkout.
  _shared=$(cd "$tmp/primary" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/planwright/orchestrate/demo/markers
  echo 100 >"$_shared/10"
  echo 100 >"$tmp/primary/.claude/worktrees/tower/specs/demo/.orchestrate/markers/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 6 ] || fail "c32: a stale shared marker must not read as in-flight (want the exit-6 refusal), got $RC"
  # A shared home reached through a symlink holds nothing, as in the state
  # engine, so a fresh entry there cannot wedge the unit as in flight.
  _common=${_shared%/planwright/orchestrate/demo/markers}
  mv "$_common/planwright" "$tmp/moved"
  ln -s "$tmp/moved" "$_common/planwright"
  date +%s >"$tmp/moved/orchestrate/demo/markers/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 6 ] || fail "c32: a symlinked shared home must not hold the unit in flight (want exit 6), got $RC"
  rm -f "$_common/planwright"
  rm -rf "$tmp/moved"
  # A symlink at a marker path in the shared home holds nothing either.
  mkdir -p "$_shared"
  date +%s >"$tmp/fresh"
  ln -s "$tmp/fresh" "$_shared/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 6 ] || fail "c32: a symlink at a shared marker path must not hold the unit (want exit 6), got $RC"
  rm -f "$_shared/10"
  # A shared home that exists but cannot be entered is "cannot tell": live.
  # Only meaningful where the mode change really blocks entry (not as root,
  # nor under a namespace that can still traverse it).
  chmod 000 "$_shared"
  if hermetic_access_denied r "$_shared"; then
    run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
    chmod 755 "$_shared"
    [ "$RC" -eq 3 ] || fail "c32: an unreadable shared home must read as in-flight (exit 3), got $RC"
  else
    chmod 755 "$_shared"
    echo "skip: c32 unreadable-shared-home case: the running user still reads $_shared under mode 000"
  fi
  # The dispatching checkout's own markers keep their old symlink tolerance:
  # a dangling one holds nothing, one to a fresh marker holds the unit.
  _local="$tmp/primary/specs/demo/.orchestrate/markers"
  mkdir -p "$_local"
  ln -s "$tmp/nowhere" "$_local/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 6 ] || fail "c32: a dangling checkout-local marker symlink must not hold the unit (want exit 6), got $RC"
  ln -sf "$tmp/fresh" "$_local/10"
  run_prim dispatch demo 10 --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 3 ] || fail "c32: a checkout-local marker symlink to a fresh marker must hold the unit (exit 3), got $RC"
  export PLANWRIGHT_ORCH_STATE_DIR="$_saved_state_dir"
}

# c33 — a dispatch whose shared marker home is unusable says so on stderr
# instead of discarding the writer's warning, and still dispatches.
c33() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c33.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  _saved_state_dir=$PLANWRIGHT_ORCH_STATE_DIR
  unset PLANWRIGHT_ORCH_STATE_DIR
  : >"$tmp/primary/.git/planwright"
  _err=$("$PRIM" dispatch demo 11 --repo-root "$tmp/primary" --no-attach </dev/null 2>&1 >/dev/null)
  RC=$?
  export PLANWRIGHT_ORCH_STATE_DIR="$_saved_state_dir"
  [ "$RC" -eq 0 ] || fail "c33: a dispatch beside an unusable shared home must still succeed, got $RC"
  printf '%s\n' "$_err" | grep -q '^fleet-dispatch-worktree: orchestrate-marker: skipping the shared marker dir' \
    || fail "c33: the writer's warning did not reach the operator on a line of its own: $_err"
  [ -f "$tmp/primary/specs/demo/.orchestrate/markers/11" ] \
    || fail "c33: no checkout-local marker beside an unusable shared home"
  # With the checkout-local dir unusable too, no marker lands: the writer's
  # reason and the summary both reach the operator, and the dispatch goes on.
  rm -rf "$tmp/primary/specs/demo/.orchestrate"
  : >"$tmp/primary/specs/demo/.orchestrate"
  unset PLANWRIGHT_ORCH_STATE_DIR
  _err=$("$PRIM" dispatch demo 12 --repo-root "$tmp/primary" --no-attach </dev/null 2>&1 >/dev/null)
  RC=$?
  export PLANWRIGHT_ORCH_STATE_DIR="$_saved_state_dir"
  [ "$RC" -eq 0 ] || fail "c33: a dispatch whose marker could not be written must still succeed, got $RC"
  printf '%s\n' "$_err" | grep -q '^fleet-dispatch-worktree: orchestrate-marker: cannot use marker dir' \
    || fail "c33: the writer's failure reason did not reach the operator: $_err"
  printf '%s\n' "$_err" | tail -n 1 | grep -q 'the dispatch marker was not written' \
    || fail "c33: the missing-marker summary is not the last line: $_err"
}

# ---------------------------------------------------------------------------
# c34 — a task dispatch takes the unit's own task brief (REQ-C1.6): the fixed
# prompt after `--`, the path and never the content on argv, and every other
# brief refused with nothing created.
# ---------------------------------------------------------------------------
c34() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c34.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  tmp=$(cd "$tmp" && pwd -P)
  iso_env "$tmp"
  seed_repo "$tmp"
  _own="$tmp/fleet/tasks/demo/4.5"
  mkdir -p "$_own" "$tmp/fleet/tasks/demo/5" "$tmp/fleet/tasks/other/4.5" "$tmp/elsewhere/4.5"
  chmod 700 "$tmp/fleet" "$tmp/fleet/tasks" "$tmp/fleet/tasks/demo" "$_own"
  printf 'SECRET-BRIEF-CONTENT\n' >"$_own/brief.md"
  printf 'brief\n' >"$tmp/fleet/tasks/demo/5/brief.md"
  printf 'brief\n' >"$tmp/fleet/tasks/other/4.5/brief.md"
  printf 'brief\n' >"$tmp/elsewhere/4.5/brief.md"
  printf 'brief\n' >"$tmp/brief.md"

  run_prim dispatch demo 4.5 --brief "$_own/brief.md" --repo-root "$tmp/primary" --attach-dry-run
  [ "$RC" -eq 0 ] || {
    fail "c34: a task dispatch with its own brief must be accepted, got exit $RC"
    return
  }
  case $OUT in
    *"${TAB}--settings${TAB}$(cd "$here/.." && pwd -P)/config/worker-settings.json${TAB}--${TAB}Read $_own/brief.md and follow it exactly.${TAB};${TAB}set-window-option${TAB}"*) ;;
    *) fail "c34: the attach plan must hand the worker exactly the fixed prompt, got: $OUT" ;;
  esac
  case $OUT in
    *SECRET-BRIEF-CONTENT*) fail "c34: the brief's content must never ride argv" ;;
  esac
  [ -d "$tmp/primary/.claude/worktrees/demo-task-4.5" ] || fail "c34: the accepted dispatch placed no worktree"

  _branch_made() {
    if gitc "$tmp/primary" for-each-ref --format='%(refname)' refs/heads/planwright/demo/task-4.5 | grep -q .; then
      return 0
    fi
    return 1
  }
  gitc "$tmp/primary" worktree remove --force "$tmp/primary/.claude/worktrees/demo-task-4.5"
  gitc "$tmp/primary" branch -q -D planwright/demo/task-4.5
  rm -rf "$tmp/markers"
  _refuse() {
    run_prim dispatch demo 4.5 --brief "$1" --repo-root "$tmp/primary" --attach-dry-run
    [ "$RC" -eq 2 ] || fail "c34: $2 must be refused (exit 2), got $RC"
    if _branch_made; then
      fail "c34: a refused task brief ($2) created the task branch"
    fi
    [ ! -e "$tmp/primary/.claude/worktrees/demo-task-4.5" ] \
      || fail "c34: a refused task brief ($2) placed a worktree"
  }
  _refuse "$tmp/brief.md" "a brief outside the fleet home"
  _refuse "$tmp/elsewhere/4.5/brief.md" "a brief outside <fleet-home>/tasks/<spec>/<id>/"
  _refuse "$tmp/fleet/tasks/demo/5/brief.md" "another task's brief"
  _refuse "$tmp/fleet/tasks/other/4.5/brief.md" "another spec's brief"
  _refuse "$_own/../4.5/brief.md" "a dotted path"
  _refuse "brief.md" "a relative path"
  # An empty file.
  : >"$_own/brief.md"
  _refuse "$_own/brief.md" "an empty brief"
  printf 'brief\n' >"$_own/brief.md"
  # A group-writable directory on the path, each level in turn.
  for _d in "$tmp/fleet" "$tmp/fleet/tasks" "$tmp/fleet/tasks/demo" "$_own"; do
    chmod 770 "$_d"
    _refuse "$_own/brief.md" "a group-writable $_d"
    chmod 700 "$_d"
  done
  # A symlinked directory on the path: the spec directory replaced by a link
  # to a private directory holding the same layout.
  mv "$tmp/fleet/tasks/demo" "$tmp/real-demo"
  ln -s "$tmp/real-demo" "$tmp/fleet/tasks/demo"
  _refuse "$_own/brief.md" "a symlinked spec directory"
  rm "$tmp/fleet/tasks/demo"
  mv "$tmp/real-demo" "$tmp/fleet/tasks/demo"
  # A symlinked brief.md in the unit's own directory.
  mv "$_own/brief.md" "$_own/real.md"
  ln -s "$_own/real.md" "$_own/brief.md"
  _refuse "$_own/brief.md" "a symlinked brief.md"
  rm "$_own/brief.md"
  mv "$_own/real.md" "$_own/brief.md"
  # A path off the charset.
  export PLANWRIGHT_FLEET_STATE_DIR="$tmp/fl eet"
  mkdir -p "$tmp/fl eet/tasks/demo/4.5"
  chmod -R go-w "$tmp/fl eet"
  printf 'brief\n' >"$tmp/fl eet/tasks/demo/4.5/brief.md"
  _refuse "$tmp/fl eet/tasks/demo/4.5/brief.md" "a path off the charset"
  export PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet"
  # --continue and --resume beside a brief.
  for _x in --continue -c --resume -r --resume=abc -r=abc; do
    run_prim dispatch demo 4.5 --brief "$_own/brief.md" --repo-root "$tmp/primary" --attach-dry-run -- "$_x"
    [ "$RC" -eq 2 ] || fail "c34: $_x beside a task brief must be refused (exit 2), got $RC"
  done
  if _branch_made; then
    fail "c34: a resume beside a task brief created the task branch"
  fi
  # The refusal names the unit's own confinement.
  _err=$("$PRIM" dispatch demo 4.5 --brief "$tmp/brief.md" --repo-root "$tmp/primary" \
    --attach-dry-run </dev/null 2>&1 >/dev/null)
  case $_err in
    *"the unit's own brief.md"*"tasks/<spec>/<id>/"*) ;;
    *) fail "c34: a stray task brief must be refused by the confinement, got: $_err" ;;
  esac
  # --relaunch stays a flight option.
  # Pinned on its own refusal; --attach-dry-run keeps a regression from launching.
  _err=$("$PRIM" dispatch demo 4.5 --brief "$_own/brief.md" --relaunch --repo-root "$tmp/primary" --attach-dry-run \
    </dev/null 2>&1 >/dev/null)
  RC=$?
  [ "$RC" -eq 2 ] || fail "c34: --relaunch on a task dispatch must be refused (exit 2), got $RC"
  case $_err in
    *"--relaunch is a flight option"*) ;;
    *) fail "c34: --relaunch on a task dispatch must be refused as a flight option, got: $_err" ;;
  esac
}

# ---------------------------------------------------------------------------
# c35 — a launch tmux refuses is undone with the scratch root it made: the
# root and its record are both gone.
# ---------------------------------------------------------------------------
c35() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c35.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  mkdir -m 700 "$tmp/base"
  _base=$(cd -P "$tmp/base" && pwd -P)
  mkdir -p "$tmp/bin"
  printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/claude"
  cat >"$tmp/bin/tmux" <<EOF
#!/bin/sh
case "\$*" in
  *new-session*) echo >>"$tmp/ns.log"; echo refused >&2 ;;
esac
exit 1
EOF
  chmod +x "$tmp/bin/claude" "$tmp/bin/tmux"
  _err=$(PATH="$tmp/bin:$PATH" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/base" "$PRIM" dispatch --flight demo-0123abcd \
    --launch-only --repo-root "$tmp/primary" </dev/null 2>&1 >/dev/null)
  RC=$?
  [ -s "$tmp/ns.log" ] || fail "c35: fixture: the refused new-session was never reached ($RC): $_err"
  [ "$RC" -ne 0 ] || fail "c35: a launch tmux refused must fail"
  _left=$(find "$_base" -mindepth 1 2>/dev/null)
  [ -z "$_left" ] || fail "c35: the undone launch left its scratch root: $_left"
  _recs=$(find "$tmp/fleet/scratch" -mindepth 1 2>/dev/null)
  [ -z "$_recs" ] || fail "c35: the undone launch left its scratch record: $_recs"
  case $_err in
    *"could not remove the scratch root"*) fail "c35: the undo warned it could not remove the root: $_err" ;;
  esac
}

# c37 — a repository's named suite command that cannot be used is named once on
# the launch's stderr, and a usable one says nothing
# (worker-permission-ergonomics REQ-A1.20). The recorder runs before tmux, so
# the refusing tmux of c35 is enough.
c37() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c37.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  mkdir -m 700 "$tmp/base"
  mkdir -p "$tmp/bin" "$tmp/home" "$tmp/primary/.claude"
  printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/claude"
  cat >"$tmp/bin/tmux" <<EOF
#!/bin/sh
case "\$*" in
  *new-session*) echo >>"$tmp/ns.log"; sort -u "$tmp"/fleet/session-records/*.record >"$tmp/rec"; echo refused >&2 ;;
esac
exit 1
EOF
  chmod +x "$tmp/bin/claude" "$tmp/bin/tmux"
  for _case in 'make <int>|1' 'make check|0'; do
    printf 'full_suite_command: %s\n' "${_case%|*}" >"$tmp/primary/.claude/planwright.local.yml"
    rm -rf "$tmp/ns.log" "$tmp/rec" "$tmp/fleet/session-records"
    _err=$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" CLAUDE_DIR="$tmp/home/.claude" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/base" \
      "$PRIM" dispatch --flight demo-0123abcd --launch-only --repo-root "$tmp/primary" </dev/null 2>&1 >/dev/null)
    [ -s "$tmp/ns.log" ] || fail "c37: fixture: the launch never reached tmux: $_err"
    [ "$(printf '%s\n' "$_err" | grep -c full_suite_command)" = "${_case#*|}" ] \
      || fail "c37: with '${_case%|*}' the launch's stderr should name the option ${_case#*|} time(s): $_err"
    grep -q '^worktree_root=' "$tmp/rec" || fail "c37: with '${_case%|*}' the worker got no session record"
    _want=$((1 - ${_case#*|}))
    [ "$(grep -c '^check_commands=.*/scripts/full-suite-run.sh --run <int> -- make check$' "$tmp/rec")" = "$_want" ] \
      || fail "c37: with '${_case%|*}' the record should declare the suite command $_want time(s)"
  done
  rm -rf "$tmp/ns.log" "$tmp/rec" "$tmp/fleet/session-records"
  PATH="$tmp/bin:$PATH" HOME="$tmp/home" CLAUDE_DIR="$tmp/home/.claude" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/base" \
    "$PRIM" dispatch --flight demo-0123abcd --launch-only --repo-root "$tmp/primary" </dev/null >/dev/null 2>&-
  [ -s "$tmp/ns.log" ] || fail "c37: fixture: the launch with stderr closed never reached tmux"
  grep -q '^worktree_root=' "$tmp/rec" || fail "c37: with stderr closed the worker got no session record"
}

# c36 — a tower running in a linked worktree dispatches a unit worktree under
# the PRIMARY checkout's .claude/worktrees, never nested under its own tree
# (tower-placement REQ-E1.1).
c36() {
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dw.c36.XXXXXX")
  trap 'rm -rf "$tmp"' RETURN
  iso_env "$tmp"
  seed_repo "$tmp"
  gitc "$tmp/primary" worktree add -q -b tower-branch "$tmp/tower-tree" 2>/dev/null \
    || fail "c36: fixture: could not add the tower's linked worktree"
  OUT=$(cd "$tmp/tower-tree" && "$PRIM" dispatch demo 60 --no-attach </dev/null 2>/dev/null)
  RC=$?
  [ "$RC" -eq 0 ] || {
    fail "c36: a dispatch from a linked-worktree tower exited $RC"
    return
  }
  _phys=$(cd "$tmp/primary" && pwd -P)
  [ "$(dfield "$OUT" worktree)" = "$_phys/.claude/worktrees/demo-task-60" ] \
    || fail "c36: the unit worktree is at '$(dfield "$OUT" worktree)', not under the primary"
  [ ! -e "$tmp/tower-tree/.claude/worktrees" ] \
    || fail "c36: a worktree was nested under the tower's own tree"
}

for c in c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 c14 c15 c16 c17 c18 c19 c20 c21 c22 c23 c24 c25 c26 c27 c28 c29 c30 c31 c32 c33 c34 c35 c36 c37; do
  _before=$fails
  "$c"
  [ "$fails" -eq "$_before" ] && echo "ok $c" || true
done

if [ "$fails" -ne 0 ]; then
  echo "FAILED: $fails assertion(s)" >&2
  exit 1
fi
echo "PASS: all fleet-dispatch-worktree cases"
