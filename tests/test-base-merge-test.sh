#!/usr/bin/env bash
# Tests for scripts/base-merge-test.sh: the unit's head merged with its base
# in a throwaway checkout, one command run there (locally or through the
# offload transport), nothing pushed and nothing changed in the unit's own
# branch or worktree; head and base from the session record alone.
set -u
unset CDPATH
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
HELPER=$REPO_ROOT/scripts/base-merge-test.sh

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-base-merge-test.XXXXXX") || exit 1
tmp=$(cd -P "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

failures=0
passes=0
ok() {
  passes=$((passes + 1))
  echo "ok: $1"
}
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
assert_has() {
  case $3 in
    *"$2"*) ok "$1" ;;
    *) fail "$1 (no '$2' in: $3)" ;;
  esac
}

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset PLANWRIGHT_WORKER_SESSION_RECORD

UNIT=planwright/flight/demo-0123abcd
origin=$tmp/origin.git
main=$tmp/main
wt=$tmp/wt
other=$tmp/other-wt
scratch=$tmp/scratch
bin=$tmp/bin
mkdir -p "$scratch" "$bin" "$tmp/records"
git init -q --bare "$origin"
git init -q -b main "$main"
mkdir -p "$main/tests"
# shellcheck disable=SC2016 # expanded by the suite at run time
printf '[ -f from-main ] && [ -f from-unit ] && echo "both in $(pwd -P)"\n' >"$main/tests/test-both.sh"
printf 'exit 3\n' >"$main/tests/test-fail.sh"
# shellcheck disable=SC2016 # expanded by the suite at run time
printf 'echo "common=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)/"\n' >"$main/tests/test-where.sh"
# shellcheck disable=SC2016 # expanded by the suite at run time
printf 'echo "head=$(git symbolic-ref refs/remotes/origin/HEAD)"\necho "remotes=$(git remote | tr "\\n" " ")"\necho "url=$(git remote get-url upstream)"\n' >"$main/tests/test-refs.sh"
# shellcheck disable=SC2016 # expanded by the suite at run time
printf 'echo $$ >%s/slow.pid\nexec sleep 30\n' "$tmp" >"$main/tests/test-slow.sh"
printf 'trap -p INT QUIT\n' >"$main/tests/test-sigs.sh"
printf 'base\n' >"$main/shared"
git -C "$main" add -A
git -C "$main" commit -q -m base
git -C "$main" remote add origin "$origin"
git -C "$main" push -q origin main
git -C "$main" fetch -q origin
git -C "$main" remote set-head origin main
git -C "$main" remote add upstream "$tmp/upstream.git"
git -C "$main" worktree add -q -b "$UNIT" "$wt" main
git -C "$main" worktree add -q -b planwright/flight/other-0123abcd "$other" main
: >"$wt/from-unit"
git -C "$wt" add from-unit
git -C "$wt" commit -q -m unit
: >"$main/from-main"
git -C "$main" add from-main
git -C "$main" commit -q -m main-moves
git -C "$main" push -q origin main
git -C "$main" reset -q --hard HEAD~1

record() {
  printf '%s\n' "unit_branch=$2" "worktree_root=$wt" "pr_base=origin/main" "policy=scratch" >"$tmp/records/$1.record"
  printf '%s\n' "$tmp/records/$1.record"
}
REC=$(record own "$UNIT")

# run <dir> <record or -> <args...>: the helper from <dir>; OUT, ERR, CODE.
run() {
  local dir=$1 rec=$2
  shift 2
  if [ "$rec" = - ]; then
    OUT=$(cd "$dir" && env -u PLANWRIGHT_WORKER_SESSION_RECORD TMPDIR="$scratch" PATH="$bin:$PATH" \
      "$HELPER_UNDER_TEST" "$@" 2>"$tmp/err")
  else
    OUT=$(cd "$dir" && env PLANWRIGHT_WORKER_SESSION_RECORD="$rec" TMPDIR="$scratch" PATH="$bin:$PATH" \
      "$HELPER_UNDER_TEST" "$@" 2>"$tmp/err")
  fi
  CODE=$?
}
HELPER_UNDER_TEST=$HELPER

unit_tip=$(git -C "$wt" rev-parse HEAD)
origin_refs=$(git -C "$origin" for-each-ref)
worktrees=$(git -C "$main" worktree list --porcelain)

echo "### the head merged with the base, run locally"
(cd "$wt" && /bin/bash tests/test-both.sh >/dev/null 2>&1)
assert_eq "the unit's own head fails the test without the base" 1 "$?"
run "$wt" "$REC" --test tests/test-both.sh
assert_eq "the merged head passes" 0 "$CODE"
assert_has "it reports the merge" "base-merge-test	merged	$unit_tip	$(git -C "$origin" rev-parse main)	" "$OUT"
assert_has "the command ran in the scratch checkout" "both in $scratch/" "$OUT"
assert_eq "the unit branch is unchanged" "$unit_tip" "$(git -C "$wt" rev-parse "refs/heads/$UNIT")"
assert_eq "the unit worktree is unchanged" "" "$(git -C "$wt" status --porcelain)"
assert_eq "nothing reached origin" "$origin_refs" "$(git -C "$origin" for-each-ref)"
assert_eq "the scratch worktree is gone from the repository" "$worktrees" "$(git -C "$main" worktree list --porcelain)"
assert_eq "the scratch directory is removed" "" "$(ls -A "$scratch")"

# A linked worktree would share the repository's git directory and register
# itself in it; the bundle's one worktree-creation path is the dispatch primitive.
run "$wt" "$REC" --test tests/test-where.sh
assert_eq "the merge runs in a checkout of its own" 0 "$CODE"
assert_has "its git directory lies in the scratch, not the repository's" "common=$scratch/" "$OUT"
run "$wt" "$REC" --test tests/test-refs.sh
assert_has "a symbolic remote-tracking ref stays symbolic" "head=refs/remotes/origin/main" "$OUT"
assert_has "it names the repository's remotes and no other" "remotes=origin upstream " "$OUT"
assert_has "each remote keeps its URL" "url=$tmp/upstream.git" "$OUT"

run "$wt" "$REC" --test tests/test-fail.sh
assert_eq "the command's own exit status passes through" 3 "$CODE"
assert_eq "a failed run removes its scratch too" "" "$(ls -A "$scratch")"

# shellcheck disable=SC2016 # expanded by the fake at run time
printf '#!/bin/sh\necho "mise $* in $(pwd -P) trusted=$MISE_TRUSTED_CONFIG_PATHS"\n' >"$bin/mise"
chmod +x "$bin/mise"
run "$wt" "$REC" --check
assert_eq "--check runs" 0 "$CODE"
assert_has "--check runs mise run check in the scratch checkout" "mise run check in $scratch/" "$OUT"
assert_has "the scratch root is a trusted mise path" "trusted=$scratch/" "$OUT"
run "$wt" "$REC" --task lint
assert_has "--task runs that mise task" "mise run lint in $scratch/" "$OUT"

run "$wt" - --test tests/test-both.sh
assert_eq "with no record, the worktree's branch and origin's default branch" 0 "$CODE"

echo "### a signal stops the running command"
(cd "$wt" && exec env PLANWRIGHT_WORKER_SESSION_RECORD="$REC" TMPDIR="$scratch" PATH="$bin:$PATH" \
  "$HELPER" --test tests/test-slow.sh >/dev/null 2>&1) &
hpid=$!
for _ in $(seq 100); do
  [ -s "$tmp/slow.pid" ] && break
  sleep 0.1
done
slow=$(cat "$tmp/slow.pid" 2>/dev/null)
[ -n "$slow" ] || fail "the slow command never started"
kill -TERM "$hpid"
for _ in $(seq 100); do
  kill -0 "$hpid" 2>/dev/null || break
  sleep 0.1
done
if kill -0 "$hpid" 2>/dev/null; then
  fail "the helper outlived its TERM by ten seconds"
  kill -KILL "$hpid" 2>/dev/null
fi
wait "$hpid"
assert_eq "a TERM ends the helper with 143" 143 "$?"
if [ -z "$slow" ]; then
  :
elif kill -0 "$slow" 2>/dev/null; then
  fail "the running command outlived the helper"
  kill -KILL "$slow" 2>/dev/null
else
  ok "the running command is stopped with it"
fi
assert_eq "a stopped run removes its scratch" "" "$(ls -A "$scratch")"

echo "### the command keeps Ctrl-C where coreutils timeout bounds it"
if command -v timeout >/dev/null 2>&1; then
  run "$wt" "$REC" --test tests/test-sigs.sh
  assert_eq "the signal probe runs" 0 "$CODE"
  case $OUT in
    *SIGINT* | *SIGQUIT*) fail "the command starts with INT or QUIT ignored (got: $OUT)" ;;
    *) ok "the command starts with INT and QUIT at their defaults" ;;
  esac
else
  ok "no coreutils timeout here: the bundled runner bounds the command"
fi

echo "### the time bound ends the command, with or without coreutils"
rm -f "$tmp/slow.pid"
run "$wt" "$REC" --test tests/test-slow.sh --timeout 1
assert_eq "a command past its bound ends with timeout's 124" 124 "$CODE"
slow=$(cat "$tmp/slow.pid" 2>/dev/null)
if [ -z "$slow" ]; then
  fail "the bounded command never started"
elif kill -0 "$slow" 2>/dev/null; then
  fail "the bounded command outlived its bound"
  kill -KILL "$slow" 2>/dev/null
else
  ok "the bounded command is ended"
fi
assert_eq "a run past its bound removes its scratch" "" "$(ls -A "$scratch")"

echo "### another worktree's missing directory keeps its entry"
git -C "$main" worktree add -q -b planwright/flight/away-0123abcd "$tmp/away" main
mv "$tmp/away" "$tmp/away-moved"
run "$wt" "$REC" --test tests/test-both.sh
assert_eq "the run beside a missing sibling passes" 0 "$CODE"
assert_has "its worktree entry survives the run" "worktree $tmp/away" "$(git -C "$main" worktree list --porcelain)"
mv "$tmp/away-moved" "$tmp/away"

echo "### the offload host, through fleet-remote.sh compute"
mkdir -p "$tmp/plug/scripts"
cp "$HELPER" "$tmp/plug/scripts/base-merge-test.sh"
cat >"$tmp/plug/scripts/fleet-remote.sh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$tmp/fleet-remote.args"
wt=''
while [ \$# -gt 0 ]; do
  case \$1 in --worktree) wt=\$2; shift 2 ;; --test) t=\$2; shift 2 ;; *) shift ;; esac
done
cd "\$wt" && /bin/bash "\$t"
EOF
HELPER_UNDER_TEST=$tmp/plug/scripts/base-merge-test.sh
run "$wt" "$REC" --test tests/test-both.sh --host offload-1
HELPER_UNDER_TEST=$HELPER
assert_eq "the offloaded run passes on the merge" 0 "$CODE"
assert_has "it goes through compute with the scratch checkout" "--host offload-1 compute --worktree $scratch/" \
  "$(cat "$tmp/fleet-remote.args")"
assert_has "with the default timeout and the one test" "--timeout 540 --test tests/test-both.sh" \
  "$(cat "$tmp/fleet-remote.args")"
assert_eq "nothing reached origin" "$origin_refs" "$(git -C "$origin" for-each-ref)"

echo "### bound to the session record"
run "$main" "$REC" --test tests/test-both.sh
assert_eq "refused from another checkout" 2 "$CODE"
run "$other" "$REC" --test tests/test-both.sh
assert_eq "refused from another unit's worktree" 2 "$CODE"
run "$wt" "$(record otherunit planwright/flight/other-0123abcd)" --test tests/test-both.sh
assert_eq "refused when the record names another branch" 2 "$CODE"
printf 'unit_branch=%s\nunit_branch=%s\nworktree_root=%s\npr_base=origin/main\n' "$UNIT" "$UNIT" "$wt" >"$tmp/records/dup.record"
run "$wt" "$tmp/records/dup.record" --test tests/test-both.sh
assert_eq "refused when the record repeats a field" 2 "$CODE"
cp "$REC" "$wt/inside.record"
run "$wt" "$wt/inside.record" --test tests/test-both.sh
assert_eq "refused when the record lies in the worktree it names" 2 "$CODE"
rm -f "$wt/inside.record"
for args in "" "--head $unit_tip --check" "--check --test tests/test-both.sh" "--test ../x.sh" \
  "--test tests/x.sh" "--task a;b" "--check --host -oProxyCommand=x" "--check --timeout 0" "--check $main"; do
  # shellcheck disable=SC2086 # each case is its words
  run "$wt" "$REC" $args
  assert_eq "refused: '$args'" 2 "$CODE"
done
assert_eq "no refused call left scratch behind" "" "$(ls -A "$scratch")"

echo "### a conflict"
printf 'unit\n' >"$wt/shared"
git -C "$wt" commit -q -am unit-shared
git -C "$main" fetch -q origin
git -C "$main" reset -q --hard origin/main
printf 'main\n' >"$main/shared"
git -C "$main" commit -q -am main-shared
git -C "$main" push -q origin HEAD:main
unit_tip=$(git -C "$wt" rev-parse HEAD)
run "$wt" "$REC" --test tests/test-both.sh
assert_eq "a conflicting base exits 5" 5 "$CODE"
assert_has "it names the conflicted path" "	conflict	$unit_tip	" "$OUT"
assert_has "the path itself" "shared" "$OUT"
assert_eq "the unit branch is unchanged" "$unit_tip" "$(git -C "$wt" rev-parse "refs/heads/$UNIT")"
assert_eq "the unit worktree is unchanged" "" "$(git -C "$wt" status --porcelain)"
assert_eq "the conflicted scratch is removed" "" "$(ls -A "$scratch")"

echo "### a merge that fails with no conflict"
git -C "$main" checkout -q --orphan unrelated
git -C "$main" commit -q -m unrelated
git -C "$main" push -q -f origin HEAD:main
run "$wt" "$REC" --test tests/test-both.sh
assert_eq "a failed merge with no conflicted path is not a conflict" 3 "$CODE"
assert_has "it says so" "no conflicted path" "$(cat "$tmp/err")"
assert_eq "the failed merge's scratch is removed" "" "$(ls -A "$scratch")"

echo
echo "base-merge-test suite: $passes passed, $failures failed"
[ "$failures" -eq 0 ]
