#!/bin/bash
# Tests for the usage queue under the core's launch rules (core-rewrite
# REQ-G1.16): a launch is asked for its purpose when it is queued, not queued
# where a launch would be refused for it, and replayed with the purpose it was
# queued with without being asked again.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015,SC2154 # ok only prints; the fixture sets what is read
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
TAB=$(printf '\t')

# shellcheck source=tests/lib/mc-usage-fixture.sh
. "$here/lib/mc-usage-fixture.sh"
# shellcheck source=tests/lib/launch-rules-fixture.sh
. "$here/lib/launch-rules-fixture.sh"

# A worker gets a worktree off the default branch of a repository.
printf '%s\n' '.claude/worktrees/' >"$repo/.gitignore"
git -C "$repo" symbolic-ref HEAD refs/heads/main
git -C "$repo" add .gitignore
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -q -m init \
  || fail "fixture: the initial commit failed"
printf '%s\n' "the next unit's brief" >"$tmp/next.md"
queue="$fleet/mission-control/alpha/usage/queue"
sessions="$fleet/mission-control/sessions"
write_mirror 40 60

enqueue() {
  e_scope=$1
  shift
  mc_run mc-usage.sh enqueue --program alpha --kind "${KIND:-worker}" --scope "$e_scope" --brief "$tmp/next.md" --backend stream-json "$@"
  ID=${OUT#queued"$TAB"}
}
queued() { [ "$RC" = 0 ] && [ -f "$queue/$ID/entry" ]; }
# entry_has <field> <value>
entry_has() { [ "$(sed -n "s/^$1$TAB//p" "$queue/$ID/entry")" = "$2" ]; }
none_queued() { [ -z "$(ls "$queue")" ]; }
drain() { mc_run mc-usage.sh drain --program alpha --now "$now"; }
row_of() { cat "$sessions/$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "launched" { print $3 }')"; }

enqueue docs:bad --reason ''
[ "$RC" = 2 ] && none_queued && ok "a reason of no words is a usage error" || fail "an empty reason: exit $RC: $ERR"
mc_run mc-usage.sh drain --program alpha --goal fast-ci
[ "$RC" = 2 ] && ok "only a queued launch says what it is for" || fail "a drain with a goal: exit $RC"

rules_core || {
  printf '%s\n' "SKIP: no core built from this tree is staged (scripts/run-tests.sh stages one); the queue was not judged"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
}

rules_installed "$tmp/install" || fail "fixture: the core was not installed"
export PLANWRIGHT_CORE_STORE="$tmp/store-off"
mkdir -m 700 "$PLANWRIGHT_CORE_STORE"
rules_goals "$tmp/goals" fast-ci
enqueue docs:off
queued && entry_has goal - && entry_has reason - && ok "off: a launch with neither is queued" || fail "off: exit $RC: $ERR"
drain
case $OUT in "launched$TAB$ID$TAB"*) ok "off: and replayed" ;; *) fail "off: the drain says $OUT $ERR" ;; esac
enqueue .
queued && ok "off: a scope the launcher has no name for is queued, and left to its replay" || fail "off, a scope of a dot: exit $RC: $ERR"
rm -rf "${queue:?}/$ID"

rules_live "$fleet" "$tmp/store"
enqueue docs:one
[ "$RC" = 4 ] && none_queued && ok "a launch with neither is not queued" || fail "neither: exit $RC: $ERR"
case $ERR in *"held by purpose: it names no goal and states no reason; goals on the list: fast-ci"*"nothing was queued"*) ok "with the core's message" ;; *) fail "neither: $ERR" ;; esac
enqueue docs:one --goal speed
case $RC:$ERR in 4:*'goal "speed" is not on the list'*) none_queued && ok "nor one with a goal off the list" || fail "an unlisted goal was queued" ;; *) fail "an unlisted goal: exit $RC: $ERR" ;; esac
rules_goals "$tmp/goals" 'no such form'
enqueue docs:one --goal fast-ci
case $RC:$ERR in 4:*"purpose could not be read: the goals list"*) none_queued && ok "nor one with a goal while the list cannot be read" || fail "queued by an unreadable list" ;; *) fail "an unreadable list: exit $RC: $ERR" ;; esac
enqueue .
[ "$RC" != 0 ] && none_queued && ok "nor one whose launch has no name to be judged by" || fail "a scope of a dot: exit $RC: $ERR"
KIND=tower enqueue docs:tower
queued && ok "a kind that is not asked is queued" || fail "a tower: exit $RC: $ERR"
rm -rf "${queue:?}/$ID"

rules_goals "$tmp/goals" fast-ci
"$repo_root/libexec/planwright" launch-rules judge --by flight --fleet "$fleet" --name its-dispatch --kind worker \
  --branch planwright/demo/task-3 --dir "$repo" --reason "signed spec demo" >/dev/null 2>&1 || fail "fixture: no purpose was recorded for the branch"
enqueue demo:task-4 --repo "$repo"
[ "$RC" = 4 ] || fail "a task nothing was recorded for: exit $RC: $ERR"
enqueue demo:task-3 --repo "$repo"
queued && entry_has reason "signed spec demo" && ok "a task's launch takes what its branch was recorded for" || fail "a recorded task: exit $RC: $ERR"
rm -rf "${queue:?}/$ID"

enqueue docs:goal --goal fast-ci
queued && entry_has goal fast-ci && ok "a launch with a goal is queued with it" || fail "a goal: exit $RC: $ERR"
rules_goals "$tmp/goals" other
drain
case $OUT in "launched$TAB$ID$TAB"*) ok "and replayed once its goal has left the list" ;; *) fail "a replay: $OUT $ERR" ;; esac
row_of | grep -qx "goal${TAB}fast-ci" && ok "with that goal on its row" || fail "the replay's row: $(row_of)"

enqueue docs:both --goal speed --reason why
queued && entry_has goal - && entry_has reason why && ok "one with a goal off the list and a reason is queued with the reason" || fail "both: exit $RC: $ERR"
case $ERR in *'goal "speed" is not found on the goals list'*) ok "naming the goal that is not kept" ;; *) fail "both: $ERR" ;; esac
rm -rf "${queue:?}/$ID"

enqueue docs:reason --reason "it's two words"
queued && entry_has reason "it's two words" && ok "a reason is queued as it was given" || fail "a reason: exit $RC: $ERR"
rules_goals "$tmp/goals" 'no such form'
drain
case $OUT in "launched$TAB$ID$TAB"*) ok "and replayed while the list cannot be read" ;; *) fail "a reason's replay: $OUT $ERR" ;; esac
row_of | grep -qx "reason${TAB}it's two words" && ok "word for word" || fail "the reason's replay has the row: $(row_of)"

# A reason another host holds, as a launch from there left it for this work.
held_name=$(/bin/sh "$repo_root/scripts/mission-control-launch.sh" name --program alpha --kind worker --scope docs:held)
"$repo_root/libexec/planwright" launch-rules judge --by launcher --fleet "$fleet" --name "$held_name" --kind worker --reason-held "$held_name" >/dev/null 2>&1 \
  || fail "fixture: no held reason was recorded"
enqueue docs:held
queued && entry_has reason-held "$held_name" && entry_has reason - && ok "a launch whose reason another host holds is queued as such" || fail "a held reason: exit $RC: $ERR"
drain
case $OUT in "launched$TAB$ID$TAB"*) ok "and replayed" ;; *) fail "a held reason's replay: $OUT $ERR" ;; esac
row_of | grep -qx "reason-held$TAB$held_name" && ok "its row naming the launch that holds it" || fail "the held reason's replay has the row: $(row_of)"

rules_goals "$tmp/goals"
enqueue docs:none
queued && ok "with no list a launch with neither is queued" || fail "no list: exit $RC: $ERR"
rules_goals "$tmp/goals" fast-ci
# An entry written before entries held a purpose.
grep -v "^goal$TAB\|^reason$TAB\|^reason-held$TAB" "$queue/$ID/entry" >"$tmp/old-entry" && cp "$tmp/old-entry" "$queue/$ID/entry"
drain
case $OUT in "launched$TAB$ID$TAB"*) ok "and replayed once there is a list, its entry of the older form" ;; *) fail "queued with neither: $OUT $ERR" ;; esac

# The replay's arguments open nothing without an entry of the queue.
mc_run mission-control-launch.sh launch --program alpha --kind worker --scope docs:by-hand --brief "$tmp/next.md" --backend stream-json --queued q1700000000.0123abcd
[ "$RC" = 4 ] && ok "a launch that names an entry the queue does not hold is refused" || fail "by hand: exit $RC: $ERR"

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-mc-usage-rules"
