#!/bin/bash
# Tests for scripts/kickoff-spec-push.sh, the sanctioned route a kickoff
# session pushes its own spec branch by: a plain push of
# planwright/<spec>/spec or planwright/<spec>/amendment-<n> from that branch,
# never forced, nothing else. The policy guard decides which session may run
# it (tests/test-policy-guard-kickoff.sh); these cases pin what the script
# itself will and will not push, and the /spec-kickoff wording for that branch:
# how it is named and created, and how a kickoff switches onto it.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-kickoff-spec-push.sh
set -euf
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NAMESPACE GIT_PREFIX
# Rows run as an attended run (no launch scope) unless they set one.
unset PLANWRIGHT_WORKER_SCOPE

here=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$here/../scripts/kickoff-spec-push.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}
pass() {
  echo "ok: $1"
}

[ -x "$SCRIPT" ] || fail "scripts/kickoff-spec-push.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-kickoff-spec-push.XXXXXX") || fail "could not create a scratch directory"
trap 'rm -rf "$tmp"' EXIT
GIT_CONFIG_GLOBAL=/dev/null
GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM

g() {
  git -c init.defaultBranch=main -c user.name=t -c user.email=t@example.invalid "$@"
}

origin="$tmp/origin.git"
seed="$tmp/seed"
g init -q --bare "$origin"
g init -q "$seed"
g -C "$seed" commit -q --allow-empty -m base
g -C "$seed" remote add origin "$origin"
g -C "$seed" push -q origin main
g -C "$seed" switch -q -c planwright/demo/spec
g -C "$seed" commit -q --allow-empty -m "kickoff sign-off"
g -C "$seed" push -q origin planwright/demo/spec
g -C "$seed" switch -q -c planwright/demo/task-1
g -C "$seed" push -q origin planwright/demo/task-1

clone="$tmp/clone"
g clone -q "$origin" "$clone"
g -C "$clone" switch -q planwright/demo/spec
g -C "$clone" commit -q --allow-empty -m "sign-off record"
local_head=$(g -C "$clone" rev-parse HEAD)
remote_before=$(g -C "$origin" rev-parse planwright/demo/spec)

# --- the one allowed push ----------------------------------------------------

(cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1 || fail "the kickoff push on its own spec branch did not succeed"
remote_after=$(g -C "$origin" rev-parse planwright/demo/spec)
[ "$remote_after" = "$local_head" ] || fail "the spec branch on origin is not the local head after the push"
[ "$remote_before" != "$remote_after" ] || fail "the push moved nothing"
pass "a plain push of the spec branch lands its local head on origin"
upstream=$(g -C "$clone" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=''
[ "$upstream" = origin/planwright/demo/spec ] || fail "the push did not set the upstream (got '$upstream')"
pass "the push sets the upstream to origin/planwright/demo/spec"

# --- refusals push nothing ---------------------------------------------------

other="$tmp/other"
g clone -q "$origin" "$other"
g -C "$other" switch -q planwright/demo/spec
g -C "$other" commit -q --allow-empty -m "a diverging sign-off"
g -C "$other" push -q origin planwright/demo/spec
diverged=$(g -C "$origin" rev-parse planwright/demo/spec)
g -C "$clone" commit -q --allow-empty -m "a second local commit"
if (cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1; then
  fail "a non-fast-forward push succeeded"
fi
[ "$(g -C "$origin" rev-parse planwright/demo/spec)" = "$diverged" ] || fail "a refused push moved origin's spec branch"
pass "a non-fast-forward push is refused and moves nothing"

if (cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1; then
  fail "a second run succeeded on a branch that is no longer a fast-forward"
fi
pass "a repeated run is refused as the refused push was"

g -C "$clone" switch -q planwright/demo/task-1
task_before=$(g -C "$origin" rev-parse planwright/demo/task-1)
if (cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1; then
  fail "the script pushed from a branch other than planwright/demo/spec"
fi
[ "$(g -C "$origin" rev-parse planwright/demo/task-1)" = "$task_before" ] || fail "a wrong-branch run moved a task branch"
pass "run from another branch, the script refuses and pushes nothing"
g -C "$clone" switch -q planwright/demo/spec

long=$(printf 'a%.0s' $(seq 1 65))
for spec in '' 'Demo' '../demo' 'demo/x' '-f' 'de mo' 'demo;x' 'main' 'planwright/demo' flight "$long"; do
  if (cd "$clone" && "$SCRIPT" "$spec") >/dev/null 2>&1; then
    fail "a spec name the script does not accept ran (\"$spec\")"
  fi
done
pass "spec names outside the spec-name grammar are refused"

if (cd "$clone" && "$SCRIPT" demo extra) >/dev/null 2>&1; then
  fail "an extra argument was accepted"
fi
if (cd "$clone" && "$SCRIPT") >/dev/null 2>&1; then
  fail "a run with no spec was accepted"
fi
pass "a missing or extra argument is refused"

# --- the spec's own amendment branch -------------------------------------------

g -C "$clone" switch -q -c planwright/demo/amendment-3
g -C "$clone" commit -q --allow-empty -m "amendment sign-off"
amend_head=$(g -C "$clone" rev-parse HEAD)
(cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1 || fail "the push on the spec's own amendment branch did not succeed"
[ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$amend_head" ] || fail "the amendment branch on origin is not the local head after the push"
upstream=$(g -C "$clone" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=''
[ "$upstream" = origin/planwright/demo/amendment-3 ] || fail "the amendment push did not set the upstream (got '$upstream')"
pass "[amendment] the spec's own amendment branch pushes and sets its upstream"

# Ahead of its origin branch, beside a stale local spec branch, and under a
# push mapping that would carry a short-name push onto the spec branch: the
# push still lands on the amendment branch and leaves the spec branch alone.
amend_up="$tmp/amend-up"
g clone -q "$origin" "$amend_up"
g -C "$amend_up" branch -q planwright/demo/spec main
g -C "$amend_up" switch -q planwright/demo/amendment-3
g -C "$amend_up" commit -q --allow-empty -m "delta 1"
g -C "$amend_up" commit -q --allow-empty -m "delta 2"
g -C "$amend_up" config remote.origin.push 'refs/heads/planwright/demo/amendment-3:refs/heads/planwright/demo/spec'
amend_up_head=$(g -C "$amend_up" rev-parse HEAD)
spec_before=$(g -C "$origin" rev-parse planwright/demo/spec)
(cd "$amend_up" && "$SCRIPT" demo) >/dev/null 2>&1 || fail "the push of an amendment branch ahead of its origin branch did not succeed"
[ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$amend_up_head" ] || fail "the amendment branch on origin is not the local head after the push"
[ "$(g -C "$origin" rev-parse planwright/demo/spec)" = "$spec_before" ] || fail "the amendment push moved origin's spec branch"
upstream=$(g -C "$amend_up" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=''
[ "$upstream" = origin/planwright/demo/amendment-3 ] || fail "the amendment push did not keep its upstream (got '$upstream')"
pass "[amendment] an amendment branch ahead of origin pushes to itself, never the spec branch, whatever the push mapping"

# A relayed amendment kickoff: amendment-16 checked out directly in a linked worktree,
# tracking its origin branch and ahead of it, with no spec branch anywhere.
mc_primary="$tmp/mc-primary"
g clone -q "$origin" "$mc_primary"
g -C "$mc_primary" switch -q -c planwright/mission-control/amendment-16 main
g -C "$mc_primary" commit -q --allow-empty -m "amendment 16 sign-off"
g -C "$mc_primary" push -q -u origin planwright/mission-control/amendment-16
g -C "$mc_primary" switch -q main
mc_a16="$tmp/mc-a16"
g -C "$mc_primary" worktree add -q "$mc_a16" planwright/mission-control/amendment-16
g -C "$mc_a16" commit -q --allow-empty -m "delta 1"
g -C "$mc_a16" commit -q --allow-empty -m "delta 2"
mc_head=$(g -C "$mc_a16" rev-parse HEAD)
(cd "$mc_a16" && PLANWRIGHT_WORKER_SCOPE=kickoff-mission-control-a16-delta "$SCRIPT" mission-control) >/dev/null 2>&1 \
  || fail "relayed amendment case: the amendment-16 push from a linked worktree did not succeed"
[ "$(g -C "$origin" rev-parse refs/heads/planwright/mission-control/amendment-16)" = "$mc_head" ] \
  || fail "relayed amendment case: refs/heads/planwright/mission-control/amendment-16 on origin is not the worktree head"
if g -C "$origin" rev-parse --verify -q refs/heads/planwright/mission-control/spec >/dev/null; then
  fail "relayed amendment case: the amendment-16 push created planwright/mission-control/spec on origin"
fi
pass "[amendment] relayed amendment case: amendment-16 from a linked worktree lands on refs/heads/planwright/mission-control/amendment-16 alone"

# --- the launch scope binds the push at run time ---------------------------------
# The guard reads the branch before a command runs; whatever moves HEAD after
# that (a shell string, a script, a loop, a direct HEAD write, a rebase), the
# script itself refuses a push its session's scope does not cover.

bind="$tmp/bind"
g clone -q "$origin" "$bind"
g -C "$bind" branch -q planwright/demo/spec origin/planwright/demo/spec
g -C "$bind" switch -q planwright/demo/amendment-3
g -C "$bind" commit -q --allow-empty -m "amendment 3 delta"
printf '%s\n' 'git switch -q planwright/demo/spec' >"$tmp/sw.sh"
printf 'sw:\n\tgit switch -q planwright/demo/spec\n' >"$tmp/sw.mk"
spec_ref=$(g -C "$origin" rev-parse planwright/demo/spec)
amend3_ref=$(g -C "$origin" rev-parse planwright/demo/amendment-3)

# bound_refusal <label> — the a3 kickoff's push from the moved HEAD refuses and
# moves nothing on origin.
bound_refusal() {
  out=$(cd "$bind" && PLANWRIGHT_WORKER_SCOPE=kickoff-demo-a3 "$SCRIPT" demo 2>&1) \
    && fail "[bind] after $1, amendment 3's kickoff pushed from $(g -C "$bind" symbolic-ref --short HEAD 2>&1)"
  case $out in
    *"amendment 3's kickoff"*) ;;
    *) fail "[bind] after $1, the refusal does not name amendment 3's kickoff: $out" ;;
  esac
  [ "$(g -C "$origin" rev-parse planwright/demo/spec)" = "$spec_ref" ] || fail "[bind] after $1, origin's spec branch moved"
  if g -C "$origin" rev-parse --verify -q planwright/demo/amendment-9 >/dev/null; then
    fail "[bind] after $1, planwright/demo/amendment-9 reached origin"
  fi
  pass "[bind] after $1, amendment 3's kickoff refuses to push and moves nothing"
}
bind_reset() {
  g -C "$bind" bisect reset >/dev/null 2>&1 || :
  g -C "$bind" switch -q -f planwright/demo/amendment-3
  g -C "$bind" branch -q -D planwright/demo/amendment-9 >/dev/null 2>&1 || :
  rm -f "$bind/stashed"
}

(cd "$bind" && sh -c 'git switch -q planwright/demo/spec')
bound_refusal "a HEAD move in sh -c"
bind_reset
(cd "$bind" && eval 'git switch -q planwright/demo/spec')
bound_refusal "a HEAD move through eval"
bind_reset
(cd "$bind" && sh "$tmp/sw.sh")
bound_refusal "a HEAD move in a script"
bind_reset
(cd "$bind" && printf '%s\n' planwright/demo/spec | xargs git switch -q)
bound_refusal "a HEAD move through xargs"
bind_reset
(cd "$bind" && find . -maxdepth 0 -exec git switch -q planwright/demo/spec \;)
bound_refusal "a HEAD move through find -exec"
bind_reset
if command -v make >/dev/null 2>&1; then
  (cd "$bind" && make -s -f "$tmp/sw.mk" sw)
  bound_refusal "a HEAD move through make"
  bind_reset
fi
# shellcheck disable=SC2043 # a one-pass loop is the HEAD-move form under test
(cd "$bind" && for b in planwright/demo/spec; do git switch -q "$b"; done)
bound_refusal "a HEAD move in a loop"
bind_reset
printf '%s\n' 'ref: refs/heads/planwright/demo/spec' >"$bind/.git/HEAD"
bound_refusal "a direct write to .git/HEAD"
bind_reset
g -C "$bind" rebase -q main planwright/demo/spec >/dev/null 2>&1 || :
bound_refusal "a two-argument rebase"
bind_reset
g -C "$bind" branch -q -f planwright/demo/spec origin/planwright/demo/spec
(cd "$bind" && git bisect start >/dev/null 2>&1 && git bisect reset planwright/demo/spec >/dev/null 2>&1)
bound_refusal "a bisect reset onto the spec branch"
bind_reset
printf x >"$bind/stashed"
g -C "$bind" add stashed && g -C "$bind" stash -q && g -C "$bind" stash branch planwright/demo/amendment-9 >/dev/null 2>&1
bound_refusal "a stash branch onto a new amendment branch"
bind_reset
if (cd "$bind" && printf '%s\n' 'symref-update HEAD refs/heads/planwright/demo/spec' | git update-ref --no-deref --stdin) >/dev/null 2>&1; then
  bound_refusal "a symref update of HEAD through update-ref --stdin"
else
  pass "[bind] skipped the update-ref --stdin row: this git has no symref-update"
fi
bind_reset

out=$(cd "$bind" && PLANWRIGHT_WORKER_SCOPE=kickoff-demo-a4 "$SCRIPT" demo 2>&1) && fail "[bind] amendment 4's kickoff pushed amendment-3"
[ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$amend3_ref" ] || fail "[bind] amendment 4's kickoff moved origin's amendment-3"
pass "[bind] another amendment's kickoff refuses on amendment-3"
for scope in task-1 kickoff-other kickoff-other-a3 kickoff-demox; do
  for b in planwright/demo/amendment-3 planwright/demo/spec; do
    g -C "$bind" switch -q "$b"
    out=$(cd "$bind" && PLANWRIGHT_WORKER_SCOPE=$scope "$SCRIPT" demo 2>&1) && fail "[bind] scope $scope pushed $b"
    case $out in
      *"not the kickoff for demo"*) ;;
      *) fail "[bind] scope $scope on $b: the refusal does not say it is not the kickoff: $out" ;;
    esac
  done
  bind_reset
  [ "$(g -C "$origin" rev-parse planwright/demo/spec)" = "$spec_ref" ] || fail "[bind] scope $scope moved origin's spec branch"
  [ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$amend3_ref" ] || fail "[bind] scope $scope moved origin's amendment-3"
  pass "[bind] a session scoped $scope, not demo's kickoff, pushes nothing"
done
bind_head=$(g -C "$bind" rev-parse HEAD)
out=$(cd "$bind" && PLANWRIGHT_WORKER_SCOPE=kickoff-demo-a3 "$SCRIPT" demo 2>&1) || fail "[bind] amendment 3's kickoff did not push its own branch: $out"
[ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$bind_head" ] || fail "[bind] amendment 3's push did not land"
pass "[bind] amendment 3's kickoff pushes planwright/demo/amendment-3"
g -C "$bind" commit -q --allow-empty -m "amendment 3 second delta"
bind_head=$(g -C "$bind" rev-parse HEAD)
(cd "$bind" && PLANWRIGHT_WORKER_SCOPE=kickoff-demo "$SCRIPT" demo) >/dev/null 2>&1 || fail "[bind] the spec's own kickoff did not push its amendment branch"
[ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$bind_head" ] || fail "[bind] the spec kickoff's push did not land"
pass "[bind] the spec's own kickoff (kickoff-demo) pushes an amendment branch"

if (cd "$clone" && "$SCRIPT" other) >/dev/null 2>&1; then
  fail "another spec's name pushed from demo's amendment branch"
fi
pass "[amendment] another spec's name refuses from this amendment branch"

for bad in amendment-3b amendment- amendment amendment-3-1 amendment-x; do
  g -C "$clone" switch -q -c "planwright/demo/$bad"
  if (cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1; then
    fail "a non-digit amendment suffix pushed ($bad)"
  fi
  if g -C "$origin" rev-parse --verify -q "planwright/demo/$bad" >/dev/null; then
    fail "a refused amendment suffix reached origin ($bad)"
  fi
  g -C "$clone" switch -q planwright/demo/amendment-3
done
pass "[amendment] a non-digit or empty amendment suffix refuses and pushes nothing"

g -C "$clone" switch -q -c planwright/other/amendment-1
if (cd "$clone" && "$SCRIPT" demo) >/dev/null 2>&1; then
  fail "another spec's amendment branch pushed under demo"
fi
pass "[amendment] another spec's amendment branch refuses"
refusal=$(cd "$clone" && "$SCRIPT" demo 2>&1) && fail "the wrong-branch run succeeded"
case $refusal in
  *'<installed root>/scripts/kickoff-spec-push.sh <spec>'*) ;;
  *) fail "[refusal] the wrong-branch text does not name the accepted form: $refusal" ;;
esac
pass "[refusal] the wrong-branch text names the accepted form"
g -C "$clone" switch -q planwright/demo/amendment-3 || fail "[amendment] could not switch to amendment-3 before the status rows"
g -C "$clone" fetch -q origin || fail "[amendment] could not fetch origin before the status rows"
g -C "$clone" merge -q --ff-only origin/planwright/demo/amendment-3 || fail "[amendment] the clone's amendment-3 cannot fast-forward to origin's (diverged or missing); the status rows rely on the earlier rows' pushes"
mkdir -p "$clone/specs/demo"
for status in Draft Ready Active Done Retired Superseded; do
  printf '# Requirements\n\n**Status:** %s\n' "$status" >"$clone/specs/demo/requirements.md"
  g -C "$clone" add specs/demo/requirements.md || fail "[amendment] could not stage the $status status"
  g -C "$clone" commit -q -m "mark demo $status" || fail "[amendment] could not commit the $status status"
  (cd "$clone" && PLANWRIGHT_WORKER_SCOPE=kickoff-demo-a3 "$SCRIPT" demo) >/dev/null 2>&1 || fail "[amendment] the $status spec's amendment branch refused to push"
  [ "$(g -C "$origin" rev-parse planwright/demo/amendment-3)" = "$(g -C "$clone" rev-parse HEAD)" ] || fail "[amendment] the $status spec's amendment push did not reach origin"
done
pass "[amendment] the push takes no account of spec status: a spec's amendment branch pushes whatever its status"
g -C "$clone" switch -q planwright/demo/spec

skill="$here/../skills/spec-kickoff/SKILL.md"
flat=$(tr -s '[:space:]' ' ' <"$skill")
# shellcheck disable=SC2016 # the backticks are literal text under test
for phrase in 'or `planwright/<spec>/amendment-<n>` for an amendment (post-merge, declared only by its launch scope, which gives `<n>`)' 'then `git switch -c <branch>` inside it' 'one commit on `<branch>`'; do
  case $flat in *"$phrase"*) ;; *) fail "[doc] /spec-kickoff lost: $phrase" ;; esac
done
pass "[doc] /spec-kickoff names the amendment branch and creates and commits on <branch>"

# A kickoff in the spec worktree but not on <branch> switches there when safe
# and asks otherwise; it is never told to re-open the worktree it is in (that
# loops).
# shellcheck disable=SC2016 # the backticks are literal text under test
for phrase in '**In the spec worktree, not on `<branch>`:** when the tree is clean and every commit on HEAD is on `<branch>` (local, else origin, else the main view), switch to it (created off the main view if neither) and say so; otherwise (or on failure) stop and ask.' '**Otherwise (main checkout or another worktree):** if the spec worktree exists, print the re-open hand-launch'; do
  case $flat in *"$phrase"*) ;; *) fail "[doc] /spec-kickoff lost: $phrase" ;; esac
done
# shellcheck disable=SC2016 # the backticks are literal text under test
case $flat in *'any worktree not on `<branch>`'*) fail "[doc] /spec-kickoff sends a kickoff inside the spec worktree to re-open it" ;; esac
pass "[doc] /spec-kickoff switches a clean spec worktree to <branch> and asks otherwise, re-opening only from elsewhere"

# The working location resolves before the bundle is read, so a bundle that
# exists only on its spec branch is found there and no answer is asked twice.
# shellcheck disable=SC2016 # the backticks are literal text under test
case $flat in
  *'1. **Parse `$ARGUMENTS`.**'*'2. **Resolve the working location**'*'3. **Verify the bundle and select the mode.**'*'4. **Run the validator.**'*'5. **Read the config.**'*'6. **Detect a partial brief**'*) ;;
  *) fail "[doc] /spec-kickoff pre-flight does not resolve the working location right after parsing" ;;
esac
# shellcheck disable=SC2016 # the backticks are literal text under test
for phrase in '`spec-format` (pre-flight step 3)' 'Doctrine: point-of-use spec-format (pre-flight step 3)' 'pre-flight step 3'"'"'s freshness comparison' 'never saw pre-flight step 4'; do
  case $flat in *"$phrase"*) ;; *) fail "[doc] /spec-kickoff lost: $phrase" ;; esac
done
case $flat in *'restart at step'*) fail "[doc] /spec-kickoff still restarts pre-flight after the switch" ;; esac
pass "[doc] /spec-kickoff resolves the working location before reading the bundle, with its step references renumbered"

# Location runs before the bundle check, so a mistyped or absent spec must
# neither leave a fresh worktree and branch behind nor walk in place on
# whatever branch the session is on.
# shellcheck disable=SC2016 # the backticks are literal text under test
case $flat in *'if neither and the main view'"'"'s bundle passes step 3'"'"'s file and status checks, create both, then `git switch -c <branch>` inside it, off the main view; else stop with step 3'"'"'s finding.'*) ;; *) fail "[doc] /spec-kickoff creates the spec worktree and branch for a bundle step 3 refuses, or walks in place when it has none" ;; esac
pass "[doc] /spec-kickoff creates the spec worktree and branch only for a bundle step 3 accepts, and stops otherwise"

# Step 2 picks the branch before step 3 asks what the human brings, so an
# amendment declared then cannot move the kickoff onto its amendment branch.
# shellcheck disable=SC2016 # the backticks are literal text under test
case $flat in *'An amendment declared here on `planwright/<spec>/spec` stops and asks for a relaunch under its amendment scope.'*) ;; *) fail "[doc] /spec-kickoff lets an amendment declared at step 3 carry on on the spec branch" ;; esac
pass "[doc] /spec-kickoff takes an amendment only from its launch scope and stops for a relaunch when one is declared on the spec branch"

# --- the adopter's pre-push hook runs under the caller's locale ----------------
# The script parses under LC_ALL=C, but the hook is the adopter's: a C locale
# there broke UTF-8 file names (Elixir fell back to latin1).

loc="$tmp/loc"
g clone -q "$origin" "$loc"
g -C "$loc" switch -q -c planwright/loc/spec
hooklog="$tmp/hook-locale"
cat >"$loc/.git/hooks/pre-push" <<HOOK
#!/bin/sh
l=\${LC_ALL:-\${LC_CTYPE:-\${LANG:-C}}}
printf '%s\n' "\$l" >"$hooklog"
case \$l in
  *[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*) exit 0 ;;
  *) echo "pre-push: non-UTF-8 locale: \$l" >&2; exit 1 ;;
esac
HOOK
chmod +x "$loc/.git/hooks/pre-push"

loc_push() {
  g -C "$loc" commit -q --allow-empty -m "loc commit"
  rm -f "$hooklog"
  (cd "$loc" && env "$@" "$SCRIPT" loc) >"$tmp/loc.out" 2>&1
}

loc_push -u LC_ALL -u LC_CTYPE LANG=C.UTF-8 \
  || fail "a UTF-8 LANG from the caller did not reach the pre-push hook: $(cat "$tmp/loc.out")"
[ "$(cat "$hooklog")" = C.UTF-8 ] || fail "the hook saw '$(cat "$hooklog")', not the caller's LANG"
pass "a caller with only LANG set gives the pre-push hook its own locale, not C"

loc_push -u LANG -u LC_CTYPE LC_ALL=de_DE.UTF-8 \
  || fail "a UTF-8 LC_ALL from the caller did not reach the pre-push hook: $(cat "$tmp/loc.out")"
[ "$(cat "$hooklog")" = de_DE.UTF-8 ] || fail "the hook saw '$(cat "$hooklog")', not the caller's LC_ALL"
pass "a caller's LC_ALL is what the pre-push hook sees"

loc_push -u LC_ALL -u LANG -u LC_CTYPE \
  || fail "a caller with no locale got a non-UTF-8 pre-push hook: $(cat "$tmp/loc.out")"
[ "$(cat "$hooklog")" = C.UTF-8 ] || fail "the hook saw '$(cat "$hooklog")', not the C.UTF-8 default"
pass "a caller with no locale gives the pre-push hook C.UTF-8"

# Near miss: the script's own parsing stays byte-strict under a non-C caller.
for spec in '' 'Demo' 'démo' '../demo' 'demo/x' '-f' 'de mo' flight; do
  if (cd "$loc" && env LC_ALL=en_US.UTF-8 "$SCRIPT" "$spec") >/dev/null 2>&1; then
    fail "a spec name outside the grammar ran under a UTF-8 caller (\"$spec\")"
  fi
done
if (cd "$clone" && env LC_ALL=en_US.UTF-8 "$SCRIPT" demo) >/dev/null 2>&1; then
  fail "a run from the wrong branch succeeded under a UTF-8 caller"
fi
pass "spec-name and branch checks refuse the same under a non-C caller locale"

# --- the script never names a force --------------------------------------------

if grep -Eq -- '--force|--mirror|--delete|push -[a-zA-Z]*f|[[:space:]]\+[a-zA-Z]|--all|--tags' "$SCRIPT"; then
  fail "scripts/kickoff-spec-push.sh names a force, bulk or delete form"
fi
pass "the script names no force, bulk or delete push"

echo "PASS: test-kickoff-spec-push"
