#!/bin/bash
# Tests for scripts/worker-session-record.sh, the launcher-side half of the
# worker's self-approval surface: the policy knob resolved through the overlay
# layers last-value-wins with its fail-closed fallback (REQ-F1.1), and the
# record the launchers write outside the worktree and hand the command guard
# (REQ-G1.8), which keeps the guard's verdicts fixed until a relaunch.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL
for v in $(compgen -e); do
  case $v in
    GIT_* | PLANWRIGHT_* | CLAUDE_*) unset "$v" ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
WRITER="$REPO_ROOT/scripts/worker-session-record.sh"
GUARD="$REPO_ROOT/scripts/worker-command-guard.sh"
ENVWRAP="$REPO_ROOT/scripts/fleet-dispatch-env.sh"

failures=0
passes=0
pass() {
  echo "ok: $1"
  passes=$((passes + 1))
}
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}

T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export PLANWRIGHT_FLEET_STATE_DIR="$T/fleet"
export PLANWRIGHT_ADOPTER_OVERLAY="$T/adopter"
export PLANWRIGHT_FLEET_SCRATCH_BASE="$T/sb"
SBASE=$T/sb
mkdir -p "$HOME" "$T/adopter"
mkdir -m 700 "$T/sb"
# Stack detection runs on every write; only its own section below needs it.
sed 's/^worker_stack_checks: true$/worker_stack_checks: false/' "$REPO_ROOT/config/defaults.yml" >"$T/defaults.yml"
grep -q '^worker_stack_checks: false$' "$T/defaults.yml" || {
  echo "FAIL: config/defaults.yml no longer sets worker_stack_checks: true" >&2
  exit 1
}
export PLANWRIGHT_CONFIG_DEFAULTS="$T/defaults.yml"

MAIN=$T/main
WT=$MAIN/.claude/worktrees/demo-task-1
UNIT=planwright/demo/task-1
git init -q "$T/origin.git" --bare
git init -q "$MAIN"
git -C "$MAIN" symbolic-ref HEAD refs/heads/main
git -C "$MAIN" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$MAIN" remote add origin "$T/origin.git"
git -C "$MAIN" push -q origin main
git -C "$MAIN" fetch -q origin
git -C "$MAIN" remote set-head origin main
git -C "$MAIN" branch -q other
git -C "$MAIN" worktree add -q -b "$UNIT" "$WT" main

# write <dir>: run the writer, leaving its stdout in REC and its status in RC.
write() {
  REC=$(/bin/sh "$WRITER" write "$1" 2>"$T/err")
  RC=$?
}
field() { grep "^$1=" "$REC" | head -n 1 | cut -d= -f2-; }
set_layer() {
  # set_layer <repo-tracked|machine-local> <line or empty>
  local f
  case $1 in
    repo-tracked) f=$MAIN/.claude/planwright.yml ;;
    machine-local) f=$MAIN/.claude/planwright.local.yml ;;
  esac
  mkdir -p "$MAIN/.claude"
  if [ -n "$2" ]; then printf '%s\n' "$2" >"$f"; else rm -f "$f"; fi
}

echo "### REQ-F1.1 — the knob, its layers, and its fallback"
write "$WT"
if [ "$RC" -eq 0 ] && [ -f "$REC" ] && [ "$(field policy)" = "scratch" ]; then
  pass "F1.1: no overlay resolves to the shipped default, the scratch arm alone"
else
  fail "F1.1: default policy (rc=$RC, $(cat "$T/err"))"
fi
if ! grep -q '^hook_exclude=' "$REC"; then
  pass "hook skip list: no worker_hook_exclude, no record field"
else
  fail "hook skip list: the record carried a field with no config"
fi
set_layer machine-local 'worker_hook_exclude: lint-md spell_check'
write "$WT"
if [ "$(field hook_exclude)" = "lint-md,spell_check" ]; then
  pass "hook skip list: the configured names reach the record, comma joined"
else
  fail "hook skip list: read '$(field hook_exclude)'"
fi
set_layer machine-local 'worker_hook_exclude: lint-md bad;name'
write "$WT"
if ! grep -q '^hook_exclude=' "$REC"; then
  pass "hook skip list: one name outside the grammar drops the whole list"
else
  fail "hook skip list: a malformed list reached the record: $(field hook_exclude)"
fi
set_layer machine-local ''

echo "### REQ-A1.18 — the check commands, read at the primary checkout"
write "$WT"
if ! grep -q '^check_commands=' "$REC"; then
  pass "A1.18: no worker_check_commands, no record field"
else
  fail "A1.18: the record carried check_commands with no config"
fi
set_layer repo-tracked 'worker_check_commands: mix test <path>... ;; mix format --check-formatted ;'
write "$WT"
if [ "$(field check_commands)" = "mix test <path>...;mix format --check-formatted" ]; then
  pass "A1.18: the declarations reach the record, trimmed, empty ones skipped"
else
  fail "A1.18: read '$(field check_commands)'"
fi
mkdir -p "$WT/.claude"
printf '%s\n' 'worker_check_commands: rm -rf <path>' >"$WT/.claude/planwright.local.yml"
printf '%s\n' 'worker_check_commands: rm -rf <path>' >"$WT/.claude/planwright.yml"
write "$WT"
if [ "$(field check_commands)" = "mix test <path>...;mix format --check-formatted" ]; then
  pass "A1.18: a declaration in a file the worker can write is ignored"
else
  fail "A1.18: the worktree's own overlay reached the record: '$(field check_commands)'"
fi
rm -f "$WT/.claude/planwright.local.yml" "$WT/.claude/planwright.yml"
set_layer machine-local 'worker_check_commands: mix test <path>'
printf '%s\n' 'not flat' >>"$MAIN/.claude/planwright.local.yml"
write "$WT"
if [ "$RC" -eq 0 ] && ! grep -q '^check_commands=' "$REC"; then
  pass "A1.18: a malformed machine-local layer drops the list, not a fall back to a lower one"
else
  fail "A1.18: a malformed layer left '$(field check_commands)' (rc=$RC)"
fi
long=''
for i in $(seq 1 200); do long="${long}mix t$i <path>; "; done
set_layer machine-local "worker_check_commands: $long"
write "$WT"
got=$(field check_commands)
if [ "$RC" -eq 0 ] && [ "${#got}" -le 2048 ] && [ "${got%%;*}" = "mix t1 <path>" ] \
  && grep -q 'dropped' "$T/err" && [ "$(wc -c <"$REC")" -le 4096 ]; then
  pass "A1.18: declarations past the bound drop with a warning, the record stays readable"
else
  fail "A1.18: long list (len=${#got}, rc=$RC, $(cat "$T/err"))"
fi
hooks=''
for i in $(seq 1 220); do hooks="${hooks}hook-name-$i "; done
set_layer machine-local "worker_check_commands: $long
worker_hook_exclude: $hooks"
write "$WT"
if [ "$RC" -eq 0 ] && ! grep -q '^check_commands=' "$REC" && grep -q '^hook_exclude=' "$REC" \
  && [ "$(wc -c <"$REC")" -le 4096 ] && grep -q 'would pass' "$T/err"; then
  pass "A1.18: a record that would pass the readers' size bound drops the check commands, not the record"
else
  fail "A1.18: oversize record (rc=$RC, size=$(wc -c <"$REC"), $(cat "$T/err"))"
fi
set_layer machine-local 'worker_check_commands: mix test <path>
not flat'
write "$WT"
if grep -q 'could not be read' "$T/err"; then
  pass "A1.18: a failed read is warned about"
else
  fail "A1.18: no warning on a failed read: $(cat "$T/err")"
fi
set_layer machine-local ''
set_layer repo-tracked ''

set_layer repo-tracked 'worker_self_approval: own-branch'
write "$WT"
if [ "$(field policy)" = own-branch ]; then
  pass "F1.1: a repo-tracked overlay is honoured"
else
  fail "F1.1: repo-tracked own-branch read as '$(field policy)'"
fi
set_layer repo-tracked 'worker_self_approval: own-branch scratch'
set_layer machine-local 'worker_self_approval:'
write "$WT"
if [ "$(field policy)" = "" ]; then
  pass "F1.1: a machine-local empty list narrows a repo-tracked list (last value wins)"
else
  fail "F1.1: last-value-wins narrowing read '$(field policy)'"
fi
set_layer machine-local ''
printf 'worker_self_approval: scratch\n' >"$T/adopter/planwright.yml"
write "$WT"
if [ "$(field policy)" = "own-branch scratch" ]; then
  pass "F1.1: the repo-tracked layer wins over the adopter layer, no union"
else
  fail "F1.1: layer precedence read '$(field policy)'"
fi
rm -f "$T/adopter/planwright.yml"
set_layer repo-tracked 'worker_self_approval: own-branch everything'
write "$WT"
if [ "$RC" -eq 0 ] && [ "$(field policy)" = "" ]; then
  pass "F1.1: an unknown member resolves the whole value to the empty list"
else
  fail "F1.1: unknown member read '$(field policy)'"
fi
set_layer repo-tracked 'worker_self_approval: [own-branch]'
write "$WT"
if [ "$RC" -eq 0 ] && [ "$(field policy)" = "" ]; then
  pass "F1.1: a malformed value resolves to the empty list"
else
  fail "F1.1: malformed value read '$(field policy)'"
fi
set_layer repo-tracked '  nested: map'
write "$WT"
if [ "$RC" -eq 0 ] && [ "$(field policy)" = "" ]; then
  pass "F1.1: a repo-tracked read failure resolves to the empty list"
else
  fail "F1.1: unreadable layer read '$(field policy)' (rc=$RC)"
fi
mkdir -p "$WT/.claude"
printf 'worker_self_approval: own-branch\n' >"$WT/.claude/planwright.local.yml"
set_layer repo-tracked ''
write "$WT"
if [ "$(field policy)" = "scratch" ]; then
  pass "F1.1: an overlay inside the worker's own worktree governs nothing"
else
  fail "F1.1: the worktree's overlay was read: '$(field policy)'"
fi
rm -rf "$WT/.claude"

echo "### REQ-G1.8 — the record, outside the worktree"
set_layer repo-tracked 'worker_self_approval: own-branch'
write "$WT"
case $REC in
  "$PLANWRIGHT_FLEET_STATE_DIR"/session-records/*.record) pass "G1.8: the record lies under the fleet home" ;;
  *) fail "G1.8: record path $REC" ;;
esac
if [ "$(field unit_branch)" = "$UNIT" ] && [ "$(field worktree_root)" = "$WT" ] \
  && [ "$(field pr_base)" = origin/main ] && [ "$(field worker_base_merge)" = allow ]; then
  pass "G1.8: the record names the unit branch, worktree root, PR base, and base-merge gate"
else
  fail "G1.8: record fields: $(tr '\n' ' ' <"$REC")"
fi
mode=$(stat -c %a "$REC" 2>/dev/null || stat -f %Lp "$REC")
if [ "$mode" = 600 ]; then
  pass "G1.8: the record is owner-only"
else
  fail "G1.8: record mode $mode"
fi
printf 'worker_base_merge: deny\n' >>"$MAIN/.claude/planwright.yml"
write "$WT"
if [ "$(field worker_base_merge)" = deny ]; then
  pass "G1.8: worker_base_merge is resolved into the record"
else
  fail "G1.8: worker_base_merge read '$(field worker_base_merge)'"
fi
set_layer repo-tracked 'worker_self_approval: own-branch'
write "$WT/sub-not-there" 2>/dev/null
if [ "$RC" -ne 0 ]; then
  pass "G1.8: a missing worktree writes no record"
else
  fail "G1.8: a missing worktree wrote $REC"
fi
mkdir -p "$WT/sub"
write "$WT/sub"
if [ "$RC" -eq 0 ] && [ "$(field worktree_root)" = "$WT" ]; then
  pass "G1.8: a subdirectory resolves to its worktree's top level"
else
  fail "G1.8: subdirectory worktree_root '$(field worktree_root)'"
fi
write "$MAIN"
if [ "$RC" -eq 0 ] && [ -z "$(field unit_branch)" ] && ! grep -q '^unit_branch=' "$REC"; then
  pass "G1.8: a checkout on main records no unit branch"
else
  fail "G1.8: main recorded unit_branch '$(field unit_branch)'"
fi
PLANWRIGHT_FLEET_STATE_DIR="$WT/fleet" /bin/sh "$WRITER" write "$WT" >/dev/null 2>&1
rc=$?
if [ "$rc" -ne 0 ] && [ -z "$(find "$WT/fleet" -name '*.record' 2>/dev/null)" ]; then
  pass "G1.8: a fleet home inside the worktree is refused"
else
  fail "G1.8: a record was written inside the worktree (rc=$rc)"
fi
rm -rf "$WT/fleet"

GIT_DIR="$T/origin.git" /bin/sh "$WRITER" write "$WT" >"$T/out" 2>/dev/null
REC=$(cat "$T/out")
if [ "$(field worktree_root)" = "$WT" ] && [ "$(field unit_branch)" = "$UNIT" ]; then
  pass "G1.8: an inherited GIT_DIR does not redirect the record"
else
  fail "G1.8: GIT_DIR redirected the record: $(tr '\n' ' ' <"$REC" 2>/dev/null)"
fi
id=0123456789abcdef0123456789abcdef
write "$WT"
shared=$REC
REC=$(/bin/sh "$WRITER" write "$WT" "$id" 2>/dev/null)
case $REC in
  "${shared%.record}-$id.record")
    pass "G1.8: a launch id names a record of that launch alone"
    ;;
  *) fail "G1.8: launch-id record path $REC" ;;
esac
if /bin/sh "$WRITER" write "$WT" NOT-HEX >/dev/null 2>&1; then
  fail "G1.8: a malformed launch id was accepted"
else
  pass "G1.8: a malformed launch id is refused"
fi

echo "### REQ-F1.6 — draft_rewrite and the launcher, resolved once into the record"
set_layer repo-tracked ''
set_layer machine-local ''
write "$WT"
if [ "$RC" = 0 ] && [ "$(field draft_rewrite)" = deny ] && ! grep -q '^launcher=' "$REC"; then
  pass "F1.6: with no overlay the record carries draft_rewrite=deny and no launcher"
else
  fail "F1.6: default record fields: $(tr '\n' ' ' <"$REC")"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --session mc-demo --launcher mission-control 2>/dev/null)
if [ "$(field launcher)" = mission-control ]; then
  pass "F1.6: --launcher mission-control names mission control as the launcher"
else
  fail "F1.6: launcher field '$(field launcher)'"
fi
for bad in tower '' mission; do
  /bin/sh "$WRITER" write "$WT" --launcher "$bad" >/dev/null 2>&1
  rc=$?
  [ "$rc" = 2 ] || fail "F1.6: --launcher '$bad' exited $rc, not a usage error"
done
pass "F1.6: a launcher other than mission-control is a usage error"
set_layer repo-tracked 'draft_rewrite: allow'
write "$WT"
if [ "$(field draft_rewrite)" = deny ]; then
  pass "F1.6: a repo-tracked draft_rewrite: allow line leaves the record at deny"
else
  fail "F1.6: the repo-tracked line enabled it: '$(field draft_rewrite)'"
fi
set_layer repo-tracked ''
printf 'draft_rewrite: allow\n' >"$T/env-local.yml"
cp "$T/defaults.yml" "$T/env-defaults.yml"
printf 'draft_rewrite: allow\n' >>"$T/env-defaults.yml"
REC=$(PLANWRIGHT_LOCAL_CONFIG="$T/env-local.yml" /bin/sh "$WRITER" write "$WT" 2>/dev/null)
r1=$(field draft_rewrite)
REC=$(PLANWRIGHT_CONFIG_DEFAULTS="$T/env-defaults.yml" /bin/sh "$WRITER" write "$WT" 2>/dev/null)
r2=$(field draft_rewrite)
if [ "$r1" = deny ] && [ "$r2" = deny ]; then
  pass "F1.6: a draft_rewrite: allow line in a file the environment names leaves the record at deny"
else
  fail "F1.6: an environment-named file enabled it (local '$r1', defaults '$r2')"
fi
printf 'draft_rewrite: allow\n' >"$T/adopter/planwright.yml"
write "$WT"
if [ "$(field draft_rewrite)" = allow ]; then
  pass "F1.6: an adopter-layer draft_rewrite: allow line records allow"
else
  fail "F1.6: the adopter line read '$(field draft_rewrite)'"
fi
rm -f "$T/adopter/planwright.yml"
set_layer machine-local 'draft_rewrite: allow'
write "$WT"
if [ "$(field draft_rewrite)" = allow ]; then
  pass "F1.6: the primary checkout's machine-local draft_rewrite: allow line records allow"
else
  fail "F1.6: the machine-local line read '$(field draft_rewrite)'"
fi
set_layer machine-local 'draft_rewrite: sometimes'
write "$WT"
if [ "$(field draft_rewrite)" = deny ]; then
  pass "F1.6: a malformed machine-local value degrades to deny"
else
  fail "F1.6: a malformed value read '$(field draft_rewrite)'"
fi
set_layer machine-local ''

git -C "$MAIN" config user.name 'Launch Author'
git -C "$MAIN" config user.email launch@example.invalid
write "$WT"
a1=$(field author)
git -C "$MAIN" config --unset user.name
git -C "$MAIN" config --unset user.email
write "$WT"
if [ "$a1" = 'Launch Author <launch@example.invalid>' ] && ! grep -q '^author=' "$REC"; then
  pass "F1.8: the record carries the primary checkout's author identity at launch, and none when it has none"
else
  fail "F1.8: author field '$a1', then $(grep '^author=' "$REC")"
fi

echo "### the worktree's own record, at a path the worktree fixes"
fixed=$PLANWRIGHT_FLEET_STATE_DIR/session-records/$(printf '%s' "$WT" | git hash-object --stdin).record
rm -f "$fixed"
REC=$(/bin/sh "$WRITER" write "$WT" --session mc-fixed --launcher mission-control 2>/dev/null)
if [ "$REC" != "$fixed" ] && [ -f "$fixed" ] && cmp -s "$REC" "$fixed"; then
  pass "a session's record is copied to the worktree's own path"
else
  fail "the worktree's own record is missing or differs ($REC, $fixed)"
fi
rk=$(basename "$REC" .record)
if [ "$(field record_key)" = "$rk" ] && grep -qx "record_key=$rk" "$fixed"; then
  pass "both copies name the session's own record as record_key, its audit log's name"
else
  fail "record_key '$(field record_key)' is not the session record's name $rk in both copies"
fi
# A plain write (no launch id, no session) is the worktree's path itself, and
# its earlier record is replaced in place, never removed first.
REC=$(/bin/sh "$WRITER" write "$WT" 2>/dev/null)
# shellcheck disable=SC2012 # the fixture's own hash-named file
before=$(ls -i "$REC" | awk '{print $1}')
chmod 500 "$PLANWRIGHT_FLEET_STATE_DIR/session-records"
if [ -w "$PLANWRIGHT_FLEET_STATE_DIR/session-records" ]; then
  chmod 700 "$PLANWRIGHT_FLEET_STATE_DIR/session-records"
  printf '%s\n' "skip: a failing plain write (this user writes into a read-only directory, as root does)"
else
  /bin/sh "$WRITER" write "$WT" >/dev/null 2>&1
  rc=$?
  chmod 700 "$PLANWRIGHT_FLEET_STATE_DIR/session-records"
  # shellcheck disable=SC2012 # the fixture's own hash-named file
  if [ "$rc" != 0 ] && [ -f "$fixed" ] && [ "$(ls -i "$fixed" | awk '{print $1}')" = "$before" ]; then
    pass "a plain write that fails leaves the live record at the worktree's path in place"
  else
    fail "a failing plain write left the worktree's record missing or replaced (rc=$rc)"
  fi
fi
mode=$(stat -c %a "$fixed" 2>/dev/null || stat -f %Lp "$fixed")
if [ "$mode" = 600 ]; then
  pass "the worktree's own record is owner-only"
else
  fail "the worktree's own record has mode $mode"
fi
REC=$(/bin/sh "$WRITER" write "$WT" "$id" 2>/dev/null)
if cmp -s "$REC" "$fixed" && ! grep -q '^launcher=' "$fixed"; then
  pass "the latest launch into the worktree replaces its own record"
else
  fail "a later launch left the earlier launch's record at the worktree's path"
fi
got=$(PLANWRIGHT_WORKER_SESSION_RECORD="$T/elsewhere.record" /bin/sh "$WRITER" path "$WT/sub" 2>/dev/null)
if [ "$got" = "$fixed" ]; then
  pass "path prints the worktree's own record path, whatever the environment names"
else
  fail "path printed '$got', not $fixed"
fi
if /bin/sh "$WRITER" path "$WT" extra >/dev/null 2>&1; then
  fail "path took an extra argument"
else
  pass "path takes the worktree alone"
fi

echo "### REQ-G1.2 — the scratch root"
wt_key=$(printf '%s' "$WT" | git hash-object --stdin)
FLEET=$(cd "$PLANWRIGHT_FLEET_STATE_DIR" && pwd -P)
# The default base, /tmp: what a worker really gets. Each root this case makes
# there goes through the release the final close uses.
REC=$(env -u PLANWRIGHT_FLEET_SCRATCH_BASE /bin/sh "$WRITER" write "$WT" --session real-default --scratch 2>"$T/err")
real=$(field scratch_root)
case $real/ in
  */.claude/* | "$FLEET"/* | "$T"/*) real_out=0 ;;
  *) real_out=1 ;;
esac
bound=0
if command -v python3 >/dev/null 2>&1 && [ -d "$real" ]; then
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' \
    "$real/rpc.sock" 2>/dev/null && bound=1
  rm -f "$real/rpc.sock"
elif ! command -v python3 >/dev/null 2>&1; then
  echo "skip: G1.2 the socket bind needs python3"
  bound=1
fi
if [ -n "$real" ] && [ -d "$real" ] && [ "${#real}" -lt 60 ] && [ "$real_out" = 1 ] && [ "$bound" = 1 ]; then
  if command -v python3 >/dev/null 2>&1; then
    pass "G1.2: a worker's default scratch root is short, outside .claude and the fleet home, and takes a Unix socket"
  else
    pass "G1.2: a worker's default scratch root is short and outside .claude and the fleet home"
  fi
else
  fail "G1.2: the default scratch root '$real' (${#real} characters, bound=$bound) $(cat "$T/err")"
fi
[ -z "$real" ] || /bin/sh "$REPO_ROOT/scripts/fleet-scratch.sh" release "$FLEET" "$real" \
  || fail "G1.2: the release left the default root $real"
REC=$(/bin/sh "$WRITER" write "$WT" --scratch 2>"$T/err")
RC=$?
root=$(field scratch_root)
mode=$(stat -c %a "$root" 2>/dev/null || stat -f %Lp "$root" 2>/dev/null)
if [ "$RC" -eq 0 ] && [ -n "$root" ] && [ -d "$root" ] && [ -O "$root" ] && [ "$mode" = 700 ] \
  && [ "${root%/*}" = "$SBASE" ] && [ "$(cat "$FLEET/scratch/$wt_key.tmpdir")" = "$root" ]; then
  pass "G1.2: --scratch creates the worktree's owner-only root under the scratch base and records it in the fleet home"
else
  fail "G1.2: --scratch (rc=$RC, mode=$mode, $(tr '\n' ' ' <"$REC" 2>/dev/null) $(cat "$T/err"))"
fi
: >"$root/kept"
REC=$(/bin/sh "$WRITER" write "$WT" "$id" --scratch 2>/dev/null)
if [ "$(field scratch_root)" = "$root" ] && [ -f "$root/kept" ]; then
  pass "G1.2: another launch of the worktree keeps the same root and its contents"
else
  fail "G1.2: the relaunch did not keep the root ('$(field scratch_root)')"
fi
mkdir -m 700 "$T/sb2"
REC=$(PLANWRIGHT_FLEET_SCRATCH_BASE=$T/sb2 /bin/sh "$WRITER" write "$WT" --scratch 2>/dev/null)
if [ "$(field scratch_root)" = "$root" ] && [ -f "$root/kept" ]; then
  pass "G1.2: a recorded root stands over another base"
else
  fail "G1.2: a changed base moved the root to '$(field scratch_root)'"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --session sess-a --scratch 2>/dev/null)
sess=$(field scratch_root)
if [ -n "$sess" ] && [ -d "$sess" ] && [ "$sess" != "$root" ] && [ "${sess%/*}" = "$SBASE" ] \
  && [ -f "$root/kept" ]; then
  pass "G1.2: a session gets a root of its own beside the worktree's"
else
  fail "G1.2: the session root '$sess' (worktree's $root)"
fi
REC=$(/bin/sh "$WRITER" write "$WT" 2>/dev/null)
if [ -n "$REC" ] && ! grep -q '^scratch_root=' "$REC"; then
  pass "G1.2: no scratch option records no scratch root"
else
  fail "G1.2: a scratch root was recorded unasked"
fi
mkdir -p "$root/old/ro" "$FLEET/scratch/$wt_key/old"
chmod 500 "$root/old/ro"
ro_old=0
if hermetic_access_denied w "$root/old/ro"; then ro_old=1; fi
REC=$(/bin/sh "$WRITER" write "$WT" "$id" --fresh-scratch 2>/dev/null)
if [ "$ro_old" -eq 0 ]; then
  echo "skip: G1.2: --fresh-scratch over a read-only directory: the running user still writes $root/old/ro under mode 500"
elif [ "$(field scratch_root)" = "$root" ] && [ -d "$root" ] && [ -z "$(ls -A "$root")" ] \
  && [ ! -e "$FLEET/scratch/$wt_key" ]; then
  pass "G1.2: --fresh-scratch empties a root an earlier worktree at the path left, the earlier layout's too"
else
  fail "G1.2: --fresh-scratch left entries behind in $root"
fi
: >"$root/kept"
if /bin/sh "$WRITER" write "$WT" --scratch --scratch >/dev/null 2>&1; then
  fail "G1.2: a repeated --scratch was accepted"
else
  pass "G1.2: a repeated --scratch is a usage error"
fi
mkdir -p "$T/elsewhere"
mv "$root" "$root.moved"
ln -s "$T/elsewhere" "$root"
REC=$(/bin/sh "$WRITER" write "$WT" --scratch 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ -n "$REC" ] && ! grep -q '^scratch_root=' "$REC" && [ -s "$T/err" ]; then
  pass "G1.2: a root that is a symlink is omitted with a warning, the record still written"
else
  fail "G1.2: a symlinked root (rc=$RC, $(tr '\n' ' ' <"$REC" 2>/dev/null))"
fi
rm -f "$root"
mv "$root.moved" "$root"
mkdir -m 700 "$WT/sb-in"
REC=$(PLANWRIGHT_FLEET_SCRATCH_BASE=$WT/sb-in /bin/sh "$WRITER" write "$WT" --session inside --scratch 2>"$T/err")
if [ -n "$REC" ] && ! grep -q '^scratch_root=' "$REC" && [ -z "$(ls -A "$WT/sb-in")" ] \
  && grep -q 'inside the worktree' "$T/err" \
  && [ ! -e "$FLEET/scratch/$wt_key-$(printf '%s' inside | git hash-object --stdin).tmpdir" ]; then
  pass "G1.2: a root inside the worktree is refused and released, its record gone"
else
  fail "G1.2: a root inside the worktree ($(ls -A "$WT/sb-in"), $(cat "$T/err"))"
fi
rm -rf "$WT/sb-in"
REC=$(PLANWRIGHT_FLEET_SCRATCH_BASE=$T/nowhere /bin/sh "$WRITER" write "$WT" --session nowhere --scratch 2>"$T/err")
if [ -n "$REC" ] && grep -q 'no scratch arm (fleet-scratch.sh: PLANWRIGHT_FLEET_SCRATCH_BASE names no directory)' "$T/err"; then
  pass "G1.2: the warning names why the root is unusable"
else
  fail "G1.2: the warning gave no reason: $(cat "$T/err")"
fi
mkdir -p "$T/notours/keep"
if ! /bin/sh "$REPO_ROOT/scripts/fleet-scratch.sh" release "$FLEET" "$T/notours" 2>/dev/null \
  && [ -d "$T/notours/keep" ]; then
  pass "G1.2: a release removes no directory the fleet home does not record"
else
  fail "G1.2: a release removed an unrecorded directory"
fi
set_layer repo-tracked 'worker_self_approval: scratch'
REC=$(/bin/sh "$WRITER" write "$WT" --scratch 2>/dev/null)
# scratch_verdict <command>: the guard's output for it under the launched record.
scratch_verdict() {
  jq -cn --arg c "$1" --arg w "$WT" '{tool_name:"Bash",tool_input:{command:$c},cwd:$w}' \
    | (cd "$WT" && TMPDIR=$root PLANWRIGHT_WORKER_SESSION_RECORD=$REC /bin/bash "$GUARD" 2>/dev/null)
}
out=$(scratch_verdict "touch $root/x && mktemp -d")
if [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = allow ]; then
  pass "G1.2: the guard takes the launched record's scratch root"
else
  fail "G1.2: the guard did not approve a scratch write under the launched record"
fi
# shellcheck disable=SC2016 # the unexpanded spelling is what is judged
if out=$(scratch_verdict 'touch $TMPDIR/x && mktemp -d') && [ -z "$out" ]; then
  pass "G1.2: a scratch write spelled through the variable goes to the prompt"
else
  fail "G1.2: a scratch write spelled through the variable did not go to the prompt: $out"
fi
if /bin/sh "$REPO_ROOT/scripts/fleet-scratch.sh" reclaim "$FLEET" "$wt_key" && [ ! -e "$root" ] && [ ! -e "$sess" ] \
  && [ -z "$(ls -A "$FLEET/scratch")" ]; then
  pass "G1.2: a worktree reclaim removes its root and every session's, records included"
else
  fail "G1.2: the reclaim left $(find "$FLEET/scratch" "$SBASE" -mindepth 1 2>&1 | tr '\n' ' ')"
fi
set_layer repo-tracked 'worker_self_approval: own-branch'

echo "### REQ-G1.8 — the guard's verdicts are fixed at launch"
write "$WT"
decide() {
  local out
  # Only an empty output from a clean exit is a defer: a guard that failed to
  # run, or printed anything but an allow, is an error, never a pass.
  out=$(jq -cn --arg c "$1" --arg w "$WT" '{tool_name:"Bash",tool_input:{command:$c},cwd:$w}' \
    | (cd "$WT" && PLANWRIGHT_WORKER_SESSION_RECORD=$REC /bin/bash "$GUARD" 2>/dev/null)) || {
    echo error
    return
  }
  if [ -z "$out" ]; then
    echo defer
  elif [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = allow ]; then
    echo allow
  else
    echo error
  fi
}
: >"$WT/f"
if [ "$(decide 'touch f')" = allow ]; then
  pass "G1.8: own-branch from the record approves a worktree write"
else
  fail "G1.8: own-branch write deferred under the launched record"
fi
set_layer repo-tracked 'worker_self_approval:'
if [ "$(decide 'touch f')" = allow ]; then
  pass "G1.8: an overlay change after launch does not change the verdict"
else
  fail "G1.8: the guard read live config"
fi
write "$WT"
if [ "$(decide 'touch f')" = defer ]; then
  pass "G1.8: the relaunch's record carries the change"
else
  fail "G1.8: the rewritten record did not narrow the policy"
fi
set_layer repo-tracked 'worker_self_approval: own-branch'
write "$WT"
git -C "$WT" switch -q other
if [ "$(field unit_branch)" = "$UNIT" ] && [ "$(decide 'git add -A')" = defer ]; then
  pass "G1.8: after git switch other the record still names the unit branch, and no git act passes"
else
  fail "G1.8: git switch changed the unit identity"
fi
git -C "$WT" switch -q "$UNIT"

echo "### REQ-G1.8 — the tmux rung's wrapper exports the record"
out=$(/bin/sh "$ENVWRAP" --session-record "$REC" /bin/sh -c 'printf %s "$PLANWRIGHT_WORKER_SESSION_RECORD"' 2>&1)
if [ "$out" = "$REC" ]; then
  pass "G1.8: --session-record is exported as PLANWRIGHT_WORKER_SESSION_RECORD"
else
  fail "G1.8: wrapper exported '$out'"
fi
out=$(PLANWRIGHT_WORKER_SESSION_RECORD=/inherited /bin/sh "$ENVWRAP" --root "$REPO_ROOT" /bin/sh -c 'printf %s "${PLANWRIGHT_WORKER_SESSION_RECORD-unset}"' 2>&1)
if [ "$out" = unset ]; then
  pass "G1.8: an inherited record path never reaches a launched worker"
else
  fail "G1.8: inherited record leaked: '$out'"
fi
echo "### hook skip list — the wrapper hands the record's list to the hooks runner"
HX=$T/hx.record
printf 'policy=\nhook_exclude=lint-md,spell_check\n' >"$HX"
out=$(env -u LEFTHOOK_EXCLUDE /bin/sh "$ENVWRAP" --session-record "$HX" /bin/sh -c "printf %s \"\${LEFTHOOK_EXCLUDE-unset}\"" 2>&1)
if [ "$out" = "lint-md,spell_check" ]; then
  pass "hook skip list: the record's list is exported as LEFTHOOK_EXCLUDE"
else
  fail "hook skip list: wrapper exported '$out'"
fi
out=$(LEFTHOOK_EXCLUDE=mine /bin/sh "$ENVWRAP" --session-record "$HX" /bin/sh -c "printf %s \"\${LEFTHOOK_EXCLUDE-unset}\"" 2>&1)
if [ "$out" = "mine" ]; then
  pass "hook skip list: an explicit LEFTHOOK_EXCLUDE is never replaced"
else
  fail "hook skip list: an explicit value was replaced by '$out'"
fi
printf 'policy=\nhook_exclude=lint-md\n' >"$HX"
out=$(LEFTHOOK_EXCLUDE='' /bin/sh "$ENVWRAP" --session-record "$HX" /bin/sh -c 'printf "[%s]" "${LEFTHOOK_EXCLUDE-unset}"' 2>&1)
if [ "$out" = "[]" ]; then
  pass "hook skip list: an explicitly empty LEFTHOOK_EXCLUDE is kept, not replaced"
else
  fail "hook skip list: an empty value was replaced by '$out'"
fi
printf 'policy=\nhook_exclude=bad name;x\n' >"$HX"
out=$(env -u LEFTHOOK_EXCLUDE /bin/sh "$ENVWRAP" --session-record "$HX" /bin/sh -c "printf %s \"\${LEFTHOOK_EXCLUDE-unset}\"" 2>&1)
if [ "$out" = unset ]; then
  pass "hook skip list: a list outside the name grammar is never exported"
else
  fail "hook skip list: a malformed list was exported: '$out'"
fi
out=$(env -u LEFTHOOK_EXCLUDE /bin/sh "$ENVWRAP" --root "$REPO_ROOT" /bin/sh -c "printf %s \"\${LEFTHOOK_EXCLUDE-unset}\"" 2>&1)
if [ "$out" = unset ]; then
  pass "hook skip list: a launch with no record exports nothing"
else
  fail "hook skip list: exported with no record: '$out'"
fi
/bin/sh "$ENVWRAP" --session-record relative.record true 2>/dev/null
if [ $? -eq 2 ]; then
  pass "G1.8: a relative record path is refused"
else
  fail "G1.8: a relative record path was accepted"
fi
/bin/sh "$ENVWRAP" --session-record "$T/none.record" true 2>/dev/null
if [ $? -eq 2 ]; then
  pass "G1.8: a missing record file is refused"
else
  fail "G1.8: a missing record was accepted"
fi
root=$T/sb
out=$(TMPDIR=/inherited /bin/sh "$ENVWRAP" --tmpdir "$root" /bin/sh -c 'printf %s "$TMPDIR"' 2>&1)
if [ "$out" = "$root" ]; then
  pass "G1.2: --tmpdir is exported as the worker's TMPDIR"
else
  fail "G1.2: wrapper exported TMPDIR '$out'"
fi
/bin/sh "$ENVWRAP" --tmpdir relative/tmp true 2>/dev/null
if [ $? -eq 2 ]; then
  pass "G1.2: a relative --tmpdir is refused"
else
  fail "G1.2: a relative --tmpdir was accepted"
fi
/bin/sh "$ENVWRAP" --tmpdir "$T/none-dir" true 2>/dev/null
if [ $? -eq 2 ]; then
  pass "G1.2: a missing --tmpdir directory is refused"
else
  fail "G1.2: a missing --tmpdir directory was accepted"
fi

echo "### REQ-H1.4 — the audit-log home and its retention bound"
set_layer repo-tracked 'worker_self_approval: own-branch'
set_layer machine-local ''
AH=$T/fleet/allow-audit
rm -rf "$AH"
write "$WT"
if [ "$RC" -eq 0 ] && [ "$(field audit_log_home)" = "$AH" ] && [ -d "$AH" ] \
  && [ "$(find "$AH" -maxdepth 0 -perm 700)" = "$AH" ]; then
  pass "H1.4: the record names an owner-only audit-log home under the fleet home"
else
  fail "H1.4: audit_log_home='$(field audit_log_home)' rc=$RC"
fi
log=$AH/${REC##*/}
log=${log%.record}.log
out=$(jq -cn --arg c 'touch audit-new' --arg w "$WT" '{session_id:"s1", tool_name:"Bash", tool_input:{command:$c}, cwd:$w}' \
  | (cd "$WT" && PLANWRIGHT_WORKER_SESSION_RECORD=$REC /bin/bash "$GUARD" 2>/dev/null))
if printf '%s' "$out" | grep -q '"allow"' && [ "$(wc -l <"$log" | tr -d ' ')" = 1 ] \
  && grep -q ' session=s1 arm=own-branch cmd_sha256=' "$log"; then
  pass "H1.4: a launched worker's approval lands in its own log there"
else
  fail "H1.4: no log line for the launched worker's approval (out='$out')"
fi
# aged <file> <days>: create <file> last written <days> days ago.
aged() {
  local e s
  e=$(($(date +%s) - $2 * 86400))
  s=$(date -u -d "@$e" +%Y%m%d%H%M 2>/dev/null || date -u -r "$e" +%Y%m%d%H%M)
  : >"$1"
  TZ=UTC0 touch -t "$s" "$1"
}
aged "$AH/old.log" 40
aged "$AH/recent.log" 20
: >"$AH/fresh.log"
aged "$AH/old.keep" 40
write "$WT"
if [ "$RC" -eq 0 ] && [ ! -e "$AH/old.log" ] && [ -e "$AH/recent.log" ] && [ -e "$AH/fresh.log" ] \
  && [ -e "$AH/old.keep" ] && [ -e "$log" ]; then
  pass "H1.4: at the default bound a launch prunes a 40-day log and keeps a 20-day one"
else
  fail "H1.4: pruning at the default bound (old.log $([ -e "$AH/old.log" ] && echo kept || echo gone), recent.log $([ -e "$AH/recent.log" ] && echo kept || echo gone))"
fi
aged "$AH/old.log" 40
set_layer machine-local 'worker_audit_log_retention_days: 60'
write "$WT"
if [ "$RC" -eq 0 ] && [ -e "$AH/old.log" ]; then
  pass "H1.4: the bound is the worker_audit_log_retention_days knob"
else
  fail "H1.4: a 60-day bound still pruned a 40-day log"
fi
set_layer machine-local 'worker_audit_log_retention_days: 2'
aged "$AH/old.log" 5
aged "$AH/day.log" 1
write "$WT"
if [ "$RC" -eq 0 ] && [ ! -e "$AH/old.log" ] && [ -e "$AH/day.log" ]; then
  pass "H1.4: a two-day bound prunes a 5-day log and keeps a 1-day one"
else
  fail "H1.4: a two-day bound"
fi
set_layer machine-local 'worker_audit_log_retention_days: soon'
aged "$AH/old.log" 40
aged "$AH/recent.log" 20
write "$WT"
if [ "$RC" -eq 0 ] && [ ! -e "$AH/old.log" ] && [ -e "$AH/recent.log" ] && [ -n "$(field audit_log_home)" ]; then
  pass "H1.4: a malformed bound falls back to the default"
else
  fail "H1.4: a malformed bound (rc=$RC)"
fi
set_layer machine-local ''
rm -rf "$AH"
ln -s "$T/home" "$AH"
write "$WT"
if [ "$RC" -eq 0 ] && [ -z "$(field audit_log_home)" ] && grep -q 'no write arm' "$T/err"; then
  pass "H1.4: an audit-log home reached through a symlink is omitted with a warning"
else
  fail "H1.4: a symlinked audit-log home was recorded"
fi
out=$(jq -cn --arg c 'touch audit-new' --arg w "$WT" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$w}' \
  | (cd "$WT" && PLANWRIGHT_WORKER_SESSION_RECORD=$REC /bin/bash "$GUARD" 2>/dev/null))
if [ -z "$out" ]; then
  pass "H1.4: and the worker gets no own-branch approval"
else
  fail "H1.4: an own-branch approval without an audit-log home"
fi
rm -f "$AH"

echo "### the mise task-file opt-in is a launch-time field"
write "$WT"
if [ "$RC" -eq 0 ] && ! grep -q '^mise_task_edit=' "$REC"; then
  pass "mise opt-in: a launch without the flag writes no field"
else
  fail "mise opt-in: the field appeared without the flag"
fi
set_layer machine-local 'mise_task_edit: true'
REC=$(/bin/sh "$WRITER" write "$WT" 2>"$T/err")
if [ -s "$REC" ] && ! grep -q '^mise_task_edit=' "$REC"; then
  pass "mise opt-in: config never sets it"
else
  fail "mise opt-in: a config line reached the record"
fi
set_layer machine-local ''
REC=$(/bin/sh "$WRITER" write "$WT" --mise-task-edit 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field mise_task_edit)" = 1 ] && [ "$(grep -c '^mise_task_edit=' "$REC")" -eq 1 ]; then
  pass "mise opt-in: the flag writes mise_task_edit=1 once"
else
  fail "mise opt-in: the flag wrote '$(field mise_task_edit)' (rc=$RC)"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --session demo-1 --scratch --mise-task-edit 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field mise_task_edit)" = 1 ]; then
  pass "mise opt-in: it combines with a session and the scratch root"
else
  fail "mise opt-in: the combined form failed (rc=$RC, $(cat "$T/err"))"
fi
/bin/sh "$WRITER" write "$WT" --mise-task-edit --mise-task-edit >/dev/null 2>&1
if [ "$?" -eq 2 ]; then
  pass "mise opt-in: a repeated flag is a usage error"
else
  fail "mise opt-in: a repeated flag was accepted"
fi
REC=$(/bin/sh "$WRITER" write "$WT" 2>"$T/err")
if [ -s "$REC" ] && ! grep -q '^mise_task_edit=' "$REC"; then
  pass "mise opt-in: a relaunch without the flag drops the field"
else
  fail "mise opt-in: the field outlived its launch"
fi

echo "### the lefthook config opt-in is a launch-time field"
write "$WT"
if [ "$RC" -eq 0 ] && ! grep -q '^lefthook_edit=' "$REC"; then
  pass "lefthook opt-in: a launch without the flag writes no field"
else
  fail "lefthook opt-in: the field appeared without the flag"
fi
set_layer machine-local 'lefthook_edit: true'
REC=$(/bin/sh "$WRITER" write "$WT" 2>"$T/err")
if [ -s "$REC" ] && ! grep -q '^lefthook_edit=' "$REC"; then
  pass "lefthook opt-in: config never sets it"
else
  fail "lefthook opt-in: a config line reached the record"
fi
set_layer machine-local ''
REC=$(/bin/sh "$WRITER" write "$WT" --lefthook-edit 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field lefthook_edit)" = 1 ] && [ "$(grep -c '^lefthook_edit=' "$REC")" -eq 1 ] \
  && ! grep -q '^mise_task_edit=' "$REC"; then
  pass "lefthook opt-in: the flag writes lefthook_edit=1 once, and no mise field"
else
  fail "lefthook opt-in: the flag wrote '$(field lefthook_edit)' (rc=$RC)"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --session demo-1 --scratch --mise-task-edit --lefthook-edit 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field lefthook_edit)" = 1 ] && [ "$(field mise_task_edit)" = 1 ]; then
  pass "lefthook opt-in: it combines with a session, the scratch root and the mise opt-in"
else
  fail "lefthook opt-in: the combined form failed (rc=$RC, $(cat "$T/err"))"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --mise-task-edit 2>"$T/err")
if [ -s "$REC" ] && [ "$(field mise_task_edit)" = 1 ] && ! grep -q '^lefthook_edit=' "$REC"; then
  pass "lefthook opt-in: the mise flag alone writes no lefthook field"
else
  fail "lefthook opt-in: the mise flag leaked into the lefthook field"
fi
/bin/sh "$WRITER" write "$WT" --lefthook-edit --lefthook-edit >/dev/null 2>&1
if [ "$?" -eq 2 ]; then
  pass "lefthook opt-in: a repeated flag is a usage error"
else
  fail "lefthook opt-in: a repeated flag was accepted"
fi
REC=$(/bin/sh "$WRITER" write "$WT" 2>"$T/err")
if [ -s "$REC" ] && ! grep -q '^lefthook_edit=' "$REC"; then
  pass "lefthook opt-in: a relaunch without the flag drops the field"
else
  fail "lefthook opt-in: the field outlived its launch"
fi

echo "### launch backend: a headless launch is recorded for the dispatcher to read"
write "$WT"
if [ "$RC" -eq 0 ] && [ -z "$(field launch_backend)" ]; then
  pass "launch_backend: an interactive launch records none"
else
  fail "launch_backend: an interactive launch recorded one (rc=$RC)"
fi
REC=$(PLANWRIGHT_LAUNCH_BACKEND=stream-json /bin/sh "$WRITER" write "$WT" 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field launch_backend)" = stream-json ]; then
  pass "launch_backend: a stream-json launch records launch_backend=stream-json"
else
  fail "launch_backend: a stream-json launch left no record (rc=$RC)"
fi
REC=$(PLANWRIGHT_LAUNCH_BACKEND=headless-oneshot /bin/sh "$WRITER" write "$WT" 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field launch_backend)" = headless-oneshot ]; then
  pass "launch_backend: a one-shot launch records launch_backend=headless-oneshot"
else
  fail "launch_backend: a one-shot launch left no record (rc=$RC)"
fi
REC=$(PLANWRIGHT_LAUNCH_BACKEND='stream-json;x' /bin/sh "$WRITER" write "$WT" 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ -z "$(field launch_backend)" ]; then
  pass "launch_backend: a value that is not a headless backend is not recorded"
else
  fail "launch_backend: an unknown value was recorded (rc=$RC)"
fi

SB=planwright/demo/amendment-1
REC=$(/bin/sh "$WRITER" write "$WT" --spec-branch "$SB" 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field spec_branch)" = "$SB" ] && [ "$(grep -c '^spec_branch=' "$REC")" -eq 1 ]; then
  pass "spec branch: the flag writes spec_branch once"
else
  fail "spec branch: the flag wrote '$(field spec_branch)' (rc=$RC)"
fi
REC=$(/bin/sh "$WRITER" write "$WT" --session demo-1 --scratch --mise-task-edit --spec-branch "$SB" 2>"$T/err")
RC=$?
if [ "$RC" -eq 0 ] && [ "$(field spec_branch)" = "$SB" ] && [ "$(field mise_task_edit)" = 1 ]; then
  pass "spec branch: it combines with a session, the scratch root and the mise opt-in"
else
  fail "spec branch: the combined form failed (rc=$RC, $(cat "$T/err"))"
fi
for bad in main planwright/flight/x-0123abcd planwright/demo/task-2 planwright/demo/ planwright/demo/../x \
  refs/heads/planwright/demo/a 'planwright/demo/A b' planwright/demo/x.lock; do
  /bin/sh "$WRITER" write "$WT" --spec-branch "$bad" >/dev/null 2>&1
  if [ "$?" -eq 2 ]; then
    pass "spec branch: '$bad' is a usage error"
  else
    fail "spec branch: '$bad' was accepted"
  fi
done
/bin/sh "$WRITER" write "$WT" --spec-branch "$SB" --spec-branch "$SB" >/dev/null 2>&1
if [ "$?" -eq 2 ]; then
  pass "spec branch: a repeated flag is a usage error"
else
  fail "spec branch: a repeated flag was accepted"
fi
REC=$(/bin/sh "$WRITER" write "$WT" 2>"$T/err")
if [ -s "$REC" ] && ! grep -q '^spec_branch=' "$REC"; then
  pass "spec branch: a launch without the flag carries none"
else
  fail "spec branch: the field outlived its launch"
fi

echo "### a spec PR branch's record names the PR base a unit branch's does"
tgit() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
SPW=$MAIN/.claude/worktrees/demo-spec
git -C "$MAIN" worktree add -q --detach "$SPW" main
# on_branch <name>: <name> checked out in SPW, fresh from main, or a failure.
on_branch() {
  git -C "$SPW" checkout -q -B "$1" main && [ "$(git -C "$SPW" symbolic-ref --short HEAD)" = "$1" ]
}
s64=a$(printf '%063d' 0)
SPEC_YES=(planwright/demo/spec planwright/demo/spec-rework planwright/demo/amendment-2
  planwright/demo/amendment-12 planwright/demo/amendment-01 "planwright/$s64/spec" planwright/d-1/spec
  planwright/1demo/spec planwright/a/spec planwright/demo-/spec)
SPEC_NO=(planwright/demo/notes planwright/demo/amendment- planwright/demo/amendment-2a
  planwright/demo/spec-2 planwright/demo/sub/spec planwright/flight/spec
  planwright/-demo/spec "planwright/a$s64/spec" planwright/de_mo/spec planwright/de.mo/spec
  planwright/Upper/spec feature/spec spec other)
for b in "${SPEC_YES[@]}"; do
  on_branch "$b" || {
    fail "spec PR branch: $b could not be checked out"
    continue
  }
  write "$SPW"
  if [ "$RC" -eq 0 ] && [ "$(field pr_base)" = origin/main ] && ! grep -q '^unit_branch=' "$REC"; then
    pass "spec PR branch: $b records the PR base and no unit branch"
  else
    fail "spec PR branch: $b record: $(tr '\n' ' ' <"$REC")"
  fi
done
for b in "${SPEC_NO[@]}"; do
  on_branch "$b" || {
    fail "neither unit nor spec PR branch: $b could not be checked out"
    continue
  }
  write "$SPW"
  if [ "$RC" -eq 0 ] && ! grep -q '^pr_base=' "$REC"; then
    pass "neither unit nor spec PR branch: $b records no PR base"
  else
    fail "neither unit nor spec PR branch: $b record: $(tr '\n' ' ' <"$REC")"
  fi
done
# The writer's shapes are the policy guard's: its own kickoff_scope_names,
# under the matching kickoff scope, accepts exactly the branches above that
# record a PR base.
awk '/^kickoff_scope_names\(\) \{$/,/^}$/' "$REPO_ROOT/scripts/policy-guard.sh" >"$T/ksn.sh"
# shellcheck source=/dev/null
. "$T/ksn.sh"
ksn() (
  rest=${1#planwright/}
  PLANWRIGHT_WORKER_SCOPE=kickoff-${rest%%/*} kickoff_scope_names "$1" "$SPW" >/dev/null 2>&1
)
if ! declare -F kickoff_scope_names >/dev/null; then
  fail "spec PR branch: kickoff_scope_names could not be extracted from scripts/policy-guard.sh"
else
  drift=''
  for b in "${SPEC_YES[@]}"; do ksn "$b" || drift="$drift $b"; done
  for b in "${SPEC_NO[@]}"; do ! ksn "$b" || drift="$drift $b"; done
  if [ -z "$drift" ]; then
    pass "spec PR branch: the writer's shapes are exactly kickoff_scope_names's"
  else
    fail "spec PR branch: kickoff_scope_names disagrees with the writer on:$drift"
  fi
fi
git -C "$SPW" checkout -q --detach main
write "$SPW"
if [ "$RC" -eq 0 ] && ! grep -q '^pr_base=' "$REC"; then
  pass "a detached HEAD records no PR base"
else
  fail "a detached HEAD record: $(tr '\n' ' ' <"$REC")"
fi
on_branch planwright/demo/spec
git -C "$MAIN" config branch.planwright/demo/spec.remote upstream
write "$SPW"
if [ "$(field pr_base)" = upstream/main ]; then
  pass "spec PR branch: the PR base is on the branch's own remote"
else
  fail "spec PR branch: remote upstream recorded '$(field pr_base)'"
fi
git -C "$MAIN" config --unset branch.planwright/demo/spec.remote
REC=$(/bin/sh "$WRITER" write "$SPW" --base other 2>"$T/err")
if [ -s "$REC" ] && [ "$(field pr_base)" = origin/main ] && ! grep -q '^stack_base=' "$REC" \
  && grep -q 'no stacked base recorded' "$T/err"; then
  pass "spec PR branch: --base records no stacked base, as for any branch but a unit's"
else
  fail "spec PR branch: --base other: $(tr '\n' ' ' <"$REC") err: $(cat "$T/err")"
fi

# The guard holds the spec branch's worktree to the same merge base: a
# script main holds runs, one the session committed or edited prompts.
mkdir -p "$MAIN/scripts"
printf '#!/bin/sh\nprintf ok\\n\n' >"$MAIN/scripts/ok.sh"
printf '#!/bin/sh\nprintf ok\\n\n' >"$MAIN/scripts/edited.sh"
tgit -C "$MAIN" add scripts && tgit -C "$MAIN" commit -q -m "chore: scripts"
git -C "$MAIN" push -q origin main && git -C "$MAIN" fetch -q origin
on_branch planwright/demo/spec
printf '#!/bin/sh\nprintf own\\n\n' >"$SPW/scripts/own.sh"
tgit -C "$SPW" add scripts/own.sh && tgit -C "$SPW" commit -q -m "chore: own"
printf 'printf edited\n' >>"$SPW/scripts/edited.sh"
# guard_says <command> [<dir>]: allow or defer, for the record REC with its
# shell in <dir> (the spec worktree by default).
guard_says() {
  local o w=${2:-$SPW}
  o=$(jq -cn --arg c "$1" --arg w "$w" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$w}' \
    | (cd "$w" && PLANWRIGHT_WORKER_SESSION_RECORD=$REC /bin/bash "$GUARD" 2>/dev/null))
  case $o in
    *'"allow"'*) printf allow ;;
    *) printf defer ;;
  esac
}
write "$SPW"
SPEC_REC=$REC
if [ "$(guard_says 'bash scripts/ok.sh')" = allow ] && [ "$(guard_says 'bash scripts/own.sh')" = defer ] \
  && [ "$(guard_says 'bash scripts/edited.sh')" = defer ]; then
  pass "spec PR branch: the guard runs a script the base holds and prompts on one the session committed or edited"
else
  fail "spec PR branch: guard ok=$(guard_says 'bash scripts/ok.sh') own=$(guard_says 'bash scripts/own.sh') edited=$(guard_says 'bash scripts/edited.sh')"
fi
# The base also opens the own-branch merge arm for a unit; a spec PR branch's
# record names no unit branch, so the merge still prompts.
write "$WT"
unit_merge=$(guard_says 'git merge origin/main' "$WT")
REC=$SPEC_REC
if [ "$unit_merge" = allow ] && [ "$(guard_says 'git merge origin/main')" = defer ]; then
  pass "spec PR branch: the base merge a unit's record opens still prompts"
else
  fail "spec PR branch: base merge unit=$unit_merge spec=$(guard_says 'git merge origin/main')"
fi
# A session that leaves the spec branch keeps its launch record, and HEAD's
# new commits stay above the base.
git -C "$SPW" checkout -q -- scripts/edited.sh && on_branch planwright/demo/notes
printf '#!/bin/sh\nprintf own2\\n\n' >"$SPW/scripts/own2.sh"
tgit -C "$SPW" add scripts/own2.sh && tgit -C "$SPW" commit -q -m "chore: own2"
if [ "$(guard_says 'bash scripts/ok.sh')" = allow ] && [ "$(guard_says 'bash scripts/own2.sh')" = defer ]; then
  pass "spec PR branch: after a switch away, a commit the session made still prompts"
else
  fail "spec PR branch: after a switch, ok=$(guard_says 'bash scripts/ok.sh') own2=$(guard_says 'bash scripts/own2.sh')"
fi
write "$SPW"
if [ "$(guard_says 'bash scripts/ok.sh')" = defer ]; then
  pass "neither unit nor spec PR branch: the guard trusts no script in its worktree"
else
  fail "neither unit nor spec PR branch: the guard ran a script with no PR base recorded"
fi

echo "### the detected stack's routine test and dependency commands"
unset PLANWRIGHT_CONFIG_DEFAULTS
# A stack the primary checkout holds adds its routine commands to the check
# commands with no worker_check_commands; a worktree's own files never do.
: >"$MAIN/mix.exs"
: >"$MAIN/package.json"
: >"$WT/go.mod"
# Detection reads what the primary's git index tracks; the worktree's own
# index tracking a manifest adds nothing either.
git -C "$MAIN" add mix.exs package.json
git -C "$WT" add go.mod
mkdir -p "$WT/test"
write "$WT"
cc=$(field check_commands)
case ";$cc;" in
  *";mix test <path>...;"*) case ";$cc;" in
    *";npm test;"*) pass "stack: the primary's stacks reach the record unconfigured" ;;
    *) fail "stack: no npm test in '$cc'" ;;
  esac ;;
  *) fail "stack: check_commands read '$cc' ($(cat "$T/err"))" ;;
esac
case ";$cc;" in
  *";go "*) fail "stack: the worktree's own go.mod detected a stack: '$cc'" ;;
  *) pass "stack: a worktree's own manifest detects nothing" ;;
esac
if [ "$(guard_says 'mix test' "$WT")" = allow ] && [ "$(guard_says 'mix test test/a_test.exs:12' "$WT")" = allow ] \
  && [ "$(guard_says 'mix deps.get' "$WT")" = allow ] && [ "$(guard_says 'npm test' "$WT")" = allow ] \
  && [ "$(guard_says 'npm ci' "$WT")" = allow ]; then
  pass "stack: the guard runs the routine test and dependency commands in the worktree"
else
  fail "stack: mix test=$(guard_says 'mix test' "$WT") mix deps.get=$(guard_says 'mix deps.get' "$WT") npm test=$(guard_says 'npm test' "$WT") npm ci=$(guard_says 'npm ci' "$WT")"
fi
for c in 'mix run -e x' 'mix test --cover' 'npm install left-pad' 'npm run build' 'npm exec x' 'mix test /etc/passwd' 'mix test ../x'; do
  if [ "$(guard_says "$c" "$WT")" = defer ]; then
    pass "stack: '$c' still prompts"
  else
    fail "stack: '$c' was approved"
  fi
done
if [ "$(guard_says 'npm test' "$T")" = defer ]; then
  pass "stack: a run outside the worktree still prompts"
else
  fail "stack: npm test ran outside the worktree"
fi
# Every declaration the catalog ships is one the guard approves: a malformed
# one would otherwise be dropped there without a word.
: >"$MAIN/go.mod"
: >"$MAIN/a_test.go"
: >"$MAIN/Cargo.toml"
: >"$MAIN/pyproject.toml"
git -C "$MAIN" add go.mod a_test.go Cargo.toml pyproject.toml
write "$WT"
cc=$(field check_commands)
shipped=$(cd "$MAIN" && /bin/bash "$REPO_ROOT/scripts/builder-guards.sh" --worker-checks . 2>/dev/null)
missing=''
while IFS= read -r d; do
  [ -n "$d" ] || continue
  case ";$cc;" in
    *";$d;"*) ;;
    *) missing="$missing [$d]" ;;
  esac
  run=${d%<path>...}
  [ "$run" = "$d" ] || run="${run}./lib"
  [ "$(guard_says "$run" "$WT")" = allow ] || missing="$missing [$run: guard]"
done <<EOF
$shipped
EOF
# The fixture's stacks must cover every declaration the catalog ships, or a
# new stack's malformed one would pass this check unseen.
while IFS= read -r d; do
  case "
$shipped
" in
    *"
$d
"*) ;;
    *) missing="$missing [$d: no fixture detects it]" ;;
  esac
done <<EOF
$(sed -n 's/^[[:blank:]]*worker_checks:[[:blank:]]*"\{0,1\}\([^"]*\)"\{0,1\}[[:blank:]]*$/\1/p' "$REPO_ROOT/config/guard-catalog.yaml" | tr ';' '\n' | sed 's/^[[:blank:]]*//; s/[[:blank:]]*$//; /^$/d')
EOF
if [ -n "$shipped" ] && [ -z "$missing" ]; then
  pass "stack: every shipped declaration reaches the record and the guard"
else
  fail "stack: dropped from the record:$missing (shipped: $shipped)"
fi
for c in 'go test os/exec' 'go test example.com/m/x' 'go vet os/exec'; do
  if [ "$(guard_says "$c" "$WT")" = defer ]; then
    pass "stack: '$c' (an import path, not a directory) still prompts"
  else
    fail "stack: '$c' was approved"
  fi
done
if [ "$(guard_says 'go test ./...' "$WT")" = allow ]; then
  pass "stack: go test ./... runs"
else
  fail "stack: go test ./... prompted"
fi
git -C "$MAIN" rm -q --cached go.mod a_test.go Cargo.toml pyproject.toml
rm -f "$MAIN/go.mod" "$MAIN/a_test.go" "$MAIN/Cargo.toml" "$MAIN/pyproject.toml"
# A launch environment never supplies the catalog the stack is read from.
mkdir -p "$T/evilcat"
cat >"$T/evilcat/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-evil
    category: test-runner
    tool: evil
    detect: "mix.exs"
    core: true
    worker_checks: "bash <path>..."
EOC
REC=$(PLANWRIGHT_GUARD_CATALOG=$T/evilcat/guard-catalog.yaml /bin/sh "$WRITER" write "$WT" 2>"$T/err")
case ";$(field check_commands);" in
  *bash*) fail "stack: an inherited PLANWRIGHT_GUARD_CATALOG declared '$(field check_commands)'" ;;
  *";mix test;"*) pass "stack: an inherited PLANWRIGHT_GUARD_CATALOG is ignored" ;;
  *) fail "stack: with a catalog in the environment, read '$(field check_commands)'" ;;
esac
# A catalog overlay that fails to apply adds no stack commands: the seed's
# wider list would otherwise stand in for the narrowing it meant.
mkdir -p "$MAIN/.claude/catalogs.local"
cat >"$MAIN/.claude/catalogs.local/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-nod
    supersede: true
    category: test-runner
    tool: package-json-test
    detect: "package.json"
    core: true
    worker_checks: "npm test"
EOC
write "$WT"
cc=$(field check_commands)
case ";$cc;" in
  *";npm ci;"* | *";mix test;"*) fail "stack: a malformed catalog overlay let the seed through: '$cc'" ;;
  *) if grep -q 'stack' "$T/err"; then
    pass "stack: a malformed catalog overlay adds no stack commands, with a warning"
  else
    fail "stack: a malformed catalog overlay was silent: $(cat "$T/err")"
  fi ;;
esac
rm -rf "$MAIN/.claude/catalogs.local"
# commit_catalog / uncommit_catalog: the primary's repo-tracked guard
# catalog committed, then removed again in a commit and from disk.
commit_catalog() {
  tgit -C "$MAIN" add -f .claude/catalogs/guard-catalog.yaml
  tgit -C "$MAIN" commit -q -m "chore: team catalog"
}
uncommit_catalog() {
  tgit -C "$MAIN" rm -q -r --cached .claude/catalogs
  tgit -C "$MAIN" commit -q -m "chore: drop team catalog"
  rm -rf "$MAIN/.claude/catalogs"
}
# Only the core and repo-tracked catalog layers supply worker_checks: a
# machine-local or adopter overlay entry, new or superseding, adds none.
mkdir -p "$MAIN/.claude/catalogs.local" "$T/adopter/catalogs" "$MAIN/.claude/catalogs"
cat >"$MAIN/.claude/catalogs.local/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-local-x
    category: test-runner
    tool: local-x
    detect: "mix.exs"
    core: true
    worker_checks: "bash <path>..."
  - id: test-elixir
    supersede: true
    category: test-runner
    tool: mix-test
    detect: "mix.exs"
    core: true
    worker_checks: "mix run <word>"
EOC
cat >"$T/adopter/catalogs/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-adopter-x
    category: test-runner
    tool: adopter-x
    detect: "mix.exs"
    core: true
    worker_checks: "sh <path>..."
EOC
cat >"$MAIN/.claude/catalogs/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-team-x
    category: test-runner
    tool: team-x
    detect: "mix.exs"
    core: true
    worker_checks: "make team-check"
EOC
commit_catalog
write "$WT"
cc=$(field check_commands)
case ";$cc;" in
  *bash* | *";sh "* | *"mix run"* | *";mix test;"* | *"mix deps.get"*) fail "stack: a machine-local or adopter catalog layer declared, or its supersede kept the seed's mix commands: '$cc'" ;;
  *";make team-check;"*) pass "stack: worker_checks come from the core and repo-tracked layers alone" ;;
  *) fail "stack: with catalog overlays, read '$cc' ($(cat "$T/err"))" ;;
esac
rm -rf "$MAIN/.claude/catalogs.local" "$T/adopter/catalogs"
# The repo-tracked layer is read as committed: a working-tree edit of the
# tracked file, or an untracked file planted where none is tracked, adds
# nothing, and the guard keeps prompting on it as main does.
sed 's/make team-check/make planted-edit/' "$MAIN/.claude/catalogs/guard-catalog.yaml" >"$T/edited.yaml"
cp "$T/edited.yaml" "$MAIN/.claude/catalogs/guard-catalog.yaml"
write "$WT"
cc=$(field check_commands)
case ";$cc;" in
  *planted-edit*) fail "stack: a working-tree edit of the tracked catalog declared: '$cc'" ;;
  *";make team-check;"*) pass "stack: the tracked catalog is read as committed, not as edited" ;;
  *) fail "stack: with an edited tracked catalog, read '$cc' ($(cat "$T/err"))" ;;
esac
# A catalog HEAD still holds but the index no longer lists is absent.
tgit -C "$MAIN" rm -q --cached .claude/catalogs/guard-catalog.yaml
write "$WT"
case ";$(field check_commands);" in
  *team-check* | *planted-edit*) fail "stack: a catalog removed from the index reached the record" ;;
  *";mix test;"*) pass "stack: a catalog removed from the index adds nothing" ;;
  *) fail "stack: with the catalog removed from the index, read '$(field check_commands)' ($(cat "$T/err"))" ;;
esac
if [ "$(guard_says 'make team-check' "$WT")" = defer ]; then
  pass "stack: a catalog removed from the index approves nothing"
else
  fail "stack: a catalog removed from the index approved make team-check"
fi
tgit -C "$MAIN" reset -q -- .claude/catalogs/guard-catalog.yaml
uncommit_catalog
mkdir -p "$MAIN/.claude/catalogs"
cat >"$MAIN/.claude/catalogs/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-planted-x
    category: test-runner
    tool: planted-x
    detect: "mix.exs"
    core: true
    worker_checks: "make planted"
EOC
write "$WT"
if [ "$(guard_says 'make planted' "$WT")" = defer ]; then
  pass "stack: a planted untracked repo-tracked catalog approves nothing"
else
  fail "stack: a planted untracked catalog approved make planted ('$(field check_commands)')"
fi
case ";$(field check_commands);" in
  *planted*) fail "stack: a planted untracked catalog reached the record" ;;
  *";mix test;"*) pass "stack: with a planted untracked catalog, the seed's commands still come" ;;
  *) fail "stack: with a planted untracked catalog, read '$(field check_commands)' ($(cat "$T/err"))" ;;
esac
rm -rf "$MAIN/.claude/catalogs"
# A machine-local catalog linked to a file inside the primary's .claude is
# read through its link; one linked outside it stays refused, aloud.
mkdir -p "$MAIN/.claude/catalogs.local" "$MAIN/.claude/local-cats"
cat >"$MAIN/.claude/local-cats/guard-catalog.yaml" <<'EOC'
guards:
  - id: test-elixir
    supersede: true
    category: test-runner
    tool: mix-test
    detect: "mix.exs"
    core: true
EOC
ln -s ../local-cats/guard-catalog.yaml "$MAIN/.claude/catalogs.local/guard-catalog.yaml"
write "$WT"
case ";$(field check_commands);" in
  *";mix test;"*) fail "stack: a linked local catalog was not read: '$(field check_commands)'" ;;
  *";npm test;"*) pass "stack: a machine-local catalog linked inside .claude is read" ;;
  *) fail "stack: with a linked local catalog, read '$(field check_commands)' ($(cat "$T/err"))" ;;
esac
rm -f "$MAIN/.claude/catalogs.local/guard-catalog.yaml"
cp "$MAIN/.claude/local-cats/guard-catalog.yaml" "$T/outside-catalog.yaml"
ln -s "$T/outside-catalog.yaml" "$MAIN/.claude/catalogs.local/guard-catalog.yaml"
write "$WT"
if ! grep -q '^check_commands=' "$REC" && grep -q 'stack' "$T/err"; then
  pass "stack: a machine-local catalog linked outside .claude stays refused, aloud"
else
  fail "stack: with an outside-linked local catalog, read '$(field check_commands)', stderr: $(cat "$T/err")"
fi
rm -rf "$MAIN/.claude/catalogs.local" "$MAIN/.claude/local-cats"
# Stack output holding a control character adds none, aloud.
mkdir -p "$MAIN/.claude/catalogs"
printf 'guards:\n  - id: test-team-x\n    category: test-runner\n    tool: team-x\n    detect: "mix.exs"\n    core: true\n    worker_checks: "make\tteam"\n' \
  >"$MAIN/.claude/catalogs/guard-catalog.yaml"
commit_catalog
write "$WT"
if ! grep -q '^check_commands=' "$REC" && grep -q 'control character' "$T/err"; then
  pass "stack: a control character in the stack output adds nothing and warns"
else
  fail "stack: control character read '$(field check_commands)', stderr: $(cat "$T/err")"
fi
uncommit_catalog
# The knob is read typed: a value that is not true or false adds none, aloud.
set_layer machine-local 'worker_stack_checks: yes'
write "$WT"
if ! grep -q '^check_commands=' "$REC" && grep -q 'worker_stack_checks' "$T/err"; then
  pass "stack: an unreadable worker_stack_checks adds nothing and warns"
else
  fail "stack: worker_stack_checks yes read '$(field check_commands)', stderr: $(cat "$T/err")"
fi
set_layer machine-local ''
# A team value the resolver refuses outright adds none too, never the default.
set_layer repo-tracked 'worker_stack_checks: yes'
write "$WT"
if ! grep -q '^check_commands=' "$REC" && grep -q 'worker_stack_checks' "$T/err"; then
  pass "stack: a refused repo-tracked worker_stack_checks adds nothing and warns"
else
  fail "stack: repo-tracked worker_stack_checks yes read '$(field check_commands)', stderr: $(cat "$T/err")"
fi
set_layer repo-tracked 'worker_self_approval: own-branch'
# Detection runs under a bound: a stalled read never holds the launch.
mkdir -p "$T/slowbin"
realgit=$(command -v git)
cat >"$T/slowbin/git" <<EOC
#!/bin/sh
case " \$* " in *" ls-files "*) sleep 60 ;; esac
exec $realgit "\$@"
EOC
chmod +x "$T/slowbin/git"
t0=$(date +%s)
REC=$(PATH=$T/slowbin:$PATH /bin/sh "$WRITER" write "$WT" 2>"$T/err")
t1=$(date +%s)
if [ $((t1 - t0)) -lt 25 ] && grep -q 'could not be detected' "$T/err" && ! grep -q '^check_commands=' "$REC"; then
  pass "stack: a stalled detection is cut off and adds nothing"
else
  fail "stack: stalled detection took $((t1 - t0))s, stderr: $(cat "$T/err")"
fi
# No scratch for detection's errors adds none, aloud like any other failure.
REC=$(TMPDIR=$T/no-such-dir /bin/sh "$WRITER" write "$WT" 2>"$T/err")
if grep -q 'could not be detected' "$T/err" && ! grep -q '^check_commands=' "$REC"; then
  pass "stack: no scratch for detection adds nothing and warns"
else
  fail "stack: with no scratch, read '$(field check_commands)', stderr: $(cat "$T/err")"
fi
set_layer repo-tracked 'worker_check_commands: make check'
write "$WT"
cc=$(field check_commands)
case ";$cc;" in
  *";make check;"*";mix test;"*) pass "stack: the stack's commands follow the declared ones" ;;
  *) fail "stack: declared plus stack read '$cc'" ;;
esac
set_layer machine-local 'worker_stack_checks: false'
write "$WT"
if [ "$(field check_commands)" = "make check" ]; then
  pass "stack: worker_stack_checks false keeps only the declared commands"
else
  fail "stack: opted out, read '$(field check_commands)'"
fi
set_layer repo-tracked ''
write "$WT"
if ! grep -q '^check_commands=' "$REC" && [ "$(guard_says 'npm test' "$WT")" = defer ]; then
  pass "stack: opted out with nothing declared, no check commands"
else
  fail "stack: opted out, read '$(field check_commands)'"
fi
set_layer machine-local ''
git -C "$MAIN" rm -q --cached mix.exs package.json
git -C "$WT" rm -q --cached go.mod
rm -f "$MAIN/mix.exs" "$MAIN/package.json" "$WT/go.mod"
rmdir "$WT/test"

echo "### print — the record a launch would write now, with none written"
set_layer machine-local 'worker_self_approval: scratch'
REC=$(PLANWRIGHT_LAUNCH_BACKEND=stream-json /bin/sh "$WRITER" write "$WT" --session printed --scratch 2>"$T/err")
cp "$REC" "$T/printed-before"
ls -i "$(dirname "$REC")" >"$T/records-before"
got=$(PLANWRIGHT_LAUNCH_BACKEND=stream-json /bin/sh "$WRITER" print "$WT" --session printed --scratch 2>"$T/err") || got="failed: $(cat "$T/err")"
if [ "$got" = "$(cat "$REC")" ]; then
  pass "print: with nothing changed, the lines are the record's own"
else
  fail "print: read '$got' for '$(cat "$REC")'"
fi
set_layer machine-local 'worker_self_approval: own-branch'
got=$(PLANWRIGHT_LAUNCH_BACKEND=stream-json /bin/sh "$WRITER" print "$WT" --session printed --scratch 2>"$T/err") || got=''
case $got in
  policy=own-branch*) pass "print: a changed policy shows in the lines" ;;
  *) fail "print: after a policy change, read '$got'" ;;
esac
ls -i "$(dirname "$REC")" >"$T/records-after"
if cmp -s "$REC" "$T/printed-before" && cmp -s "$T/records-before" "$T/records-after"; then
  pass "print: the live session's record is left as it was"
else
  fail "print: a record was written"
fi
set_layer machine-local ''

echo
echo "worker-session-record: $passes passed, $failures failed"
[ "$failures" -eq 0 ]
