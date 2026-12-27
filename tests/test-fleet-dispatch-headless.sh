#!/bin/bash
# Tests for the headless-oneshot dispatch primitive
# (execution-backends Task 3; D-3, D-12; REQ-A1.2, REQ-A1.5, REQ-A1.9).
#
# scripts/fleet-dispatch-headless.sh launches a detached one-shot worker
# (`claude --print`) into an existing worktree and gives the tower a
# consumable completion signal plus positive-evidence-of-death liveness. The
# suite drives the REAL primitive against a recording fake CLI
# (PLANWRIGHT_HEADLESS_CLAUDE), so every contract clause is asserted on the
# launched process's actual environment, argv, stdin, and lifecycle — never
# on prose.
#
# Coverage (mapped to the task Done-when and the test-spec entries):
#   h1 (REQ-A1.9): the launch is detached and the prompt reaches the worker
#      as STDIN DATA — a metacharacter prompt ($(...), backticks, quotes,
#      newlines) is delivered byte-for-byte and never shell-interpolated.
#      The worker runs in the worktree cwd through fleet-dispatch-env.sh
#      (ghost pin) with the identity env (handle/scope) exported, and the
#      argv carries the pinned flags: `--print --output-format json`, never
#      `--bare`, never `--permission-prompt-tool` (REQ-A1.2, REQ-A1.5).
#   h2 (REQ-A1.2): the completion signal — a worker exiting rc=7 yields an
#      `exit` file (`<rc> <epoch>`) and `status` prints `completed 7`.
#   h3 (REQ-A1.2): liveness while in flight — `status` answers `running
#      <pid>` for a live runner, then `completed 0` after it finishes.
#   h4 (REQ-A1.2): positive-evidence-of-death — a killed runner (no exit
#      record) classifies `died`, from the death-evidence predicate, never
#      from silence.
#   h5 (REQ-A1.5, REQ-A1.9): construction-layer refusals — `--bare` or
#      `--permission-prompt-tool` in the passthrough args, an empty prompt,
#      a hostile spec/id, or a missing worktree each exit 2 with nothing
#      launched.
#   h6 (REQ-A1.2): the no-pend permission posture — a worker whose result
#      reports a permission refusal terminates: the failure lands in
#      result.json and the completion signal fires (`ended <rc> <cause>`,
#      since the result flags is_error), never a pend.
#   h7: already-in-flight — a second launch for a unit with a live runner
#      is refused (exit 3) and does not disturb the first.
#   h8: status edges — `absent` for a never-dispatched unit; a garbled pid
#      record is `unknown` (refuse to guess), never death.
#   Every case runs against its own fleet home (tests/lib/hermetic-env.sh): a
#   launch registers its worker, and an unpinned home is the operator's real
#   registry. The suite fails if the inherited registry names its temp root.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-fleet-dispatch-headless.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$here/.." && pwd)
FDH="$REPO_ROOT/scripts/fleet-dispatch-headless.sh"

failures=0
pass() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

[ -f "$FDH" ] || {
  echo "FAIL: $FDH missing" >&2
  exit 1
}

# Physical temp path (macOS /var -> /private/var).
tmp=$(cd "$(mktemp -d)" && pwd -P)
cleanup() {
  # Reap any worker the fixtures left running before removing the tree.
  for pf in "$tmp"/rec-*/claude-pid "$tmp"/state*/*/pid \
    "$tmp"/repo-*/specs/*/.orchestrate/headless/*/pid; do
    [ -f "$pf" ] || continue
    p=$(cat "$pf" 2>/dev/null) || continue
    case $p in *[!0-9]* | '') continue ;; esac
    kill -9 "$p" 2>/dev/null
  done
  rm -rf "$tmp"
}
trap cleanup EXIT

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/dead-owner.sh
. "$here/lib/dead-owner.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

# run_fdh <args...>: invoke the primitive via /bin/sh (never a temp-script
# direct exec) with a hermetic env.
run_fdh() {
  env -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_ROOT \
    -u PLANWRIGHT_MESSAGING_INBOUND -u CLAUDE_PLUGIN_ROOT -u CLAUDE_DIR \
    PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" \
    /bin/sh "$FDH" "$@"
}

# make_fake <rec-dir>: a recording fake CLI. It records cwd, its own pid,
# argv (one token per line), the ghost-text and identity env, and its full
# stdin; optionally holds (rec/hold present), emits a canned result
# (rec/emit), and exits rec/rc (default 0).
make_fake() {
  mf_rec=$1
  mkdir -p "$mf_rec"
  FAKE="$mf_rec/fake-claude"
  cat >"$FAKE" <<EOF
#!/bin/sh
rec="$mf_rec"
printf '%s\n' "\$PWD" >"\$rec/cwd"
printf '%s\n' "\$\$" >"\$rec/claude-pid"
: >"\$rec/argv"
for a in "\$@"; do printf '%s\n' "\$a" >>"\$rec/argv"; done
printf '%s\n' "\${CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION-<unset>}" >"\$rec/ghost"
printf '%s\n' "\${PLANWRIGHT_WORKER_HANDLE-<unset>}" >"\$rec/handle"
printf '%s\n' "\${PLANWRIGHT_WORKER_SCOPE-<unset>}" >"\$rec/scope"
printf '%s\n' "\${PLANWRIGHT_WORKER_SPEC_ROOT-<unset>}" >"\$rec/specroot"
printf '%s\n' "\${PLANWRIGHT_WORKER_SESSION_RECORD-<unset>}" >"\$rec/record"
printf '%s\n' "\${TMPDIR-<unset>}" >"\$rec/tmpdir"
printf '%s\n' "\${PLANWRIGHT_MESSAGING_INBOUND-<unset>}" >"\$rec/inbound"
cat >"\$rec/stdin"
while [ -f "\$rec/hold" ]; do sleep 0.1; done
[ -f "\$rec/emit" ] && cat "\$rec/emit"
rc=0
[ -f "\$rec/rc" ] && rc=\$(cat "\$rec/rc")
exit "\$rc"
EOF
  chmod +x "$FAKE"
  # Pre-warm: absorb the macOS Gatekeeper first-exec assessment during
  # setup so the timed assertions below never read a stall as a hang.
  touch "$mf_rec/hold"
  rm -f "$mf_rec/hold"
  "$FAKE" --prewarm </dev/null >/dev/null 2>&1 || true
  rm -f "$mf_rec/cwd" "$mf_rec/claude-pid" "$mf_rec/argv" "$mf_rec/ghost" \
    "$mf_rec/handle" "$mf_rec/scope" "$mf_rec/specroot" "$mf_rec/stdin" "$mf_rec/inbound"
}

SPEC=execution-backends
ID=3

# --- h1: detached launch, prompt as stdin data, pinned flags, identity env ----
h1() {
  local rec wt out prompt
  rec="$tmp/rec-h1"
  STATE="$tmp/state-h1"
  wt="$tmp/wt-h1"
  mkdir -p "$wt"
  make_fake "$rec"
  # A hostile prompt: if any construction step re-entered a shell, the
  # substitution would run and drop a PWNED file. The $(...) must NOT expand
  # here — that unexpanded literal is the fixture.
  # shellcheck disable=SC2016
  prompt='line one $(touch '"$tmp"'/PWNED) `touch '"$tmp"'/PWNED` "quoted" '"'"'apos'"'"'
line two'
  out=$(printf '%s' "$prompt" | run_fdh launch "$SPEC" "$ID" --worktree "$wt") || {
    fail "h1: launch exited non-zero"
    return
  }
  printf '%s\n' "$out" | grep -q "headless	handle	headless-$SPEC-task-$ID" \
    || fail "h1: launch did not print the worker handle line, got: $out"
  printf '%s\n' "$out" | grep -q "headless	pid	" \
    || fail "h1: launch did not print the pid line"
  printf '%s\n' "$out" | grep -q "headless	state-dir	" \
    || fail "h1: launch did not print the state-dir line"
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || {
    fail "h1: worker never completed (no exit file)"
    return
  }
  [ -e "$tmp/PWNED" ] && fail "h1: prompt metacharacters reached a shell (injection)"
  if ! printf '%s' "$prompt" | cmp -s - "$rec/stdin"; then
    fail "h1: prompt was not delivered byte-for-byte on stdin"
  fi
  [ "$(cat "$rec/cwd")" = "$wt" ] || fail "h1: worker did not run in the worktree cwd"
  [ "$(cat "$rec/ghost")" = false ] || fail "h1: ghost-text pin not applied to the worker env"
  [ "$(cat "$rec/handle")" = "headless-$SPEC-task-$ID" ] \
    || fail "h1: PLANWRIGHT_WORKER_HANDLE not set per the identity contract"
  [ "$(cat "$rec/scope")" = "$SPEC:$ID" ] \
    || fail "h1: PLANWRIGHT_WORKER_SCOPE not set per the identity contract"
  grep -qx -- '--print' "$rec/argv" || fail "h1: argv missing the pinned --print form"
  grep -qx -- '--output-format' "$rec/argv" || fail "h1: argv missing --output-format"
  grep -qx -- 'json' "$rec/argv" || fail "h1: argv missing the json output format"
  grep -qx -- '--bare' "$rec/argv" && fail "h1: argv carries --bare (launch pin violated)"
  grep -qx -- '--permission-prompt-tool' "$rec/argv" \
    && fail "h1: argv carries --permission-prompt-tool (one-shot posture violated)"
  grep -q "	headless-$SPEC-task-$ID	" "$PLANWRIGHT_FLEET_STATE_DIR/registry" 2>/dev/null \
    || fail "h1: the launch did not register its worker in the case's own fleet home"
  # The session is named after the handle, and the worker profile rides
  # --settings with the inbound layer beside it (fleet-messaging D-8, D-19).
  awk 'p == "--name" && $0 == want { ok = 1 } { p = $0 } END { exit !ok }' \
    want="headless-$SPEC-task-$ID" "$rec/argv" || fail "h1: argv does not name the session after its handle"
  awk 'p == "--settings" && $0 == want { ok = 1 } { p = $0 } END { exit !ok }' \
    want="$(cd "$REPO_ROOT" && pwd -P)/config/worker-settings.json" "$rec/argv" || fail "h1: argv does not pass the worker profile: $(tr '\n' ' ' <"$rec/argv")"
  "$REPO_ROOT/scripts/orchestrate-relay.sh" validate-handle headless-oneshot "headless-$SPEC-task-$ID" \
    || fail "h1: the derived name fails the headless-oneshot grammar"
  [ "$(cat "$rec/inbound")" = accept ] || fail "h1: PLANWRIGHT_MESSAGING_INBOUND is not accept in the worker env"
  pass "h1: detached launch delivers the prompt as data with pinned flags and identity env (REQ-A1.9, REQ-A1.5)"
}

# --- h2: the completion signal carries the worker's exit code -----------------
h2() {
  local rec wt st
  rec="$tmp/rec-h2"
  STATE="$tmp/state-h2"
  wt="$tmp/wt-h2"
  mkdir -p "$wt"
  make_fake "$rec"
  printf 7 >"$rec/rc"
  printf 'do the task' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h2: launch exited non-zero"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || {
    fail "h2: no completion signal"
    return
  }
  grep -Eq '^7 [0-9]+$' "$STATE/$ID/exit" \
    || fail "h2: exit file is not '<rc> <epoch>', got: $(cat "$STATE/$ID/exit")"
  if ! st=$(run_fdh status "$SPEC" "$ID"); then
    fail "h2: status on a completed unit should exit 0"
  fi
  [ "$st" = "completed 7" ] || fail "h2: status should print 'completed 7', got '$st'"
  pass "h2: completion signal records the worker's exit code and status consumes it (REQ-A1.2)"
}

# --- h3: running while live, completed after ---------------------------------
h3() {
  local rec wt st code
  rec="$tmp/rec-h3"
  STATE="$tmp/state-h3"
  wt="$tmp/wt-h3"
  mkdir -p "$wt"
  make_fake "$rec"
  touch "$rec/hold"
  printf 'work' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h3: launch exited non-zero"
    return
  }
  poll_until --what "the worker's stdin" -- test -e "$rec/stdin" || {
    fail "h3: worker never started"
    rm -f "$rec/hold"
    return
  }
  code=0
  st=$(run_fdh status "$SPEC" "$ID") || code=$?
  [ "$code" -eq 1 ] || fail "h3: status on a live runner should exit 1, got $code"
  case $st in
    "running "*) pass "h3a: a live runner classifies running (REQ-A1.2)" ;;
    *) fail "h3: status should print 'running <pid>', got '$st'" ;;
  esac
  rm -f "$rec/hold"
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || {
    fail "h3: worker never completed after release"
    return
  }
  st=$(run_fdh status "$SPEC" "$ID") || fail "h3: status after completion exited non-zero"
  [ "$st" = "completed 0" ] || fail "h3: status after completion should print 'completed 0', got '$st'"
  pass "h3b: the same unit reads completed after the worker finishes"
}

# --- h4: a killed runner is died by positive evidence, never by silence -------
h4() {
  local rec wt st code rpid cpid
  rec="$tmp/rec-h4"
  STATE="$tmp/state-h4"
  wt="$tmp/wt-h4"
  mkdir -p "$wt"
  make_fake "$rec"
  touch "$rec/hold"
  printf 'work' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h4: launch exited non-zero"
    return
  }
  poll_until --what "the worker's stdin" -- test -e "$rec/stdin" || {
    fail "h4: worker never started"
    rm -f "$rec/hold"
    return
  }
  rpid=$(cat "$STATE/$ID/pid")
  cpid=$(cat "$rec/claude-pid" 2>/dev/null || echo "")
  kill -9 "$rpid" 2>/dev/null
  case $cpid in *[!0-9]* | '') ;; *) kill -9 "$cpid" 2>/dev/null ;; esac
  # Wait for the pid to actually be reaped before classifying.
  poll_until --what 'the runner reaped' -- pid_gone "$rpid" || :
  code=0
  st=$(run_fdh status "$SPEC" "$ID") || code=$?
  [ "$code" -eq 3 ] || fail "h4: status on a killed runner should exit 3, got $code"
  case $st in
    "died "*) pass "h4: a killed runner classifies died from positive evidence (REQ-A1.2)" ;;
    *) fail "h4: status should print 'died <pid>', got '$st'" ;;
  esac
  [ -e "$STATE/$ID/exit" ] && fail "h4: a killed runner must not have a completion record"
}

# --- h5: construction-layer refusals -----------------------------------------
h5() {
  local rec wt code
  rec="$tmp/rec-h5"
  STATE="$tmp/state-h5"
  wt="$tmp/wt-h5"
  mkdir -p "$wt"
  make_fake "$rec"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --bare >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: --bare in the passthrough args should exit 2, got $code"
  [ -e "$STATE/$ID/pid" ] && fail "h5: a refused --bare launch must launch nothing"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --permission-prompt-tool stdio \
    >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: --permission-prompt-tool should exit 2, got $code"
  code=0
  printf '' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: an empty prompt should exit 2, got $code"
  code=0
  printf 'p' | run_fdh launch "../evil" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: a hostile spec token should exit 2, got $code"
  # `flight` is the reserved flight branch segment (tower-front-door D-11):
  # refused at the grammar like a hostile token, with nothing launched.
  code=0
  _err=$(printf 'p' | run_fdh launch flight "$ID" --worktree "$wt" 2>&1 >/dev/null) || code=$?
  [ "$code" -eq 2 ] || fail "h5: the reserved spec 'flight' should exit 2, got $code"
  case $_err in
    *"reserved spec id 'flight'"*) ;;
    *) fail "h5: the refusal should name the reservation, got: $_err" ;;
  esac
  [ -e "$STATE/$ID/pid" ] && fail "h5: a refused reserved-spec launch must launch nothing"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "3;rm" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: a hostile id token should exit 2, got $code"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$tmp/no-such-dir" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h5: a missing worktree should exit 2, got $code"
  pass "h5: hostile or unpinned launch requests are refused before any side effect (REQ-A1.5, REQ-A1.9)"
}

# --- h6: the no-pend posture — a permission refusal lands in the result -------
h6() {
  local rec wt st
  rec="$tmp/rec-h6"
  STATE="$tmp/state-h6"
  wt="$tmp/wt-h6"
  mkdir -p "$wt"
  make_fake "$rec"
  printf '%s' '{"is_error":true,"result":"Bash permission denied: mkfifo requires approval"}' \
    >"$rec/emit"
  printf 1 >"$rec/rc"
  printf 'run mkfifo' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h6: launch exited non-zero"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || {
    fail "h6: a permission-refused one-shot must still complete (no pend), but no completion signal fired"
    return
  }
  st=$(run_fdh status "$SPEC" "$ID") || true
  [ "$st" = "ended 1 is-error" ] || fail "h6: status should print 'ended 1 is-error', got '$st'"
  code=0
  run_fdh status "$SPEC" "$ID" >/dev/null || code=$?
  [ "$code" -eq 6 ] || fail "h6: an ended status should exit 6, got $code"
  grep -q "permission denied" "$STATE/$ID/result.json" \
    || fail "h6: the permission failure must be visible in the captured result"
  pass "h6: an unauthorized ask fails visibly in the result and completion signal, never a pend (REQ-A1.2)"
}

# --- h7: a live unit refuses a second launch ---------------------------------
h7() {
  local rec wt code pid1
  rec="$tmp/rec-h7"
  STATE="$tmp/state-h7"
  wt="$tmp/wt-h7"
  mkdir -p "$wt"
  make_fake "$rec"
  touch "$rec/hold"
  printf 'work' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h7: first launch exited non-zero"
    return
  }
  poll_until --what "the worker's stdin" -- test -e "$rec/stdin" || {
    fail "h7: worker never started"
    rm -f "$rec/hold"
    return
  }
  pid1=$(cat "$STATE/$ID/pid")
  code=0
  printf 'work again' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 3 ] || fail "h7: a second launch over a live runner should exit 3, got $code"
  [ "$(cat "$STATE/$ID/pid")" = "$pid1" ] \
    || fail "h7: the refused second launch must not disturb the live dispatch record"
  rm -f "$rec/hold"
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || fail "h7: worker never completed after release"
  pass "h7: a unit with a live runner refuses a concurrent re-dispatch (exit 3)"
}

# --- h8: status edges — absent, and refuse-to-guess on a garbled record -------
h8() {
  local st code
  STATE="$tmp/state-h8"
  FAKE="$tmp/rec-h8-unused"
  code=0
  st=$(run_fdh status "$SPEC" 9) || code=$?
  [ "$code" -eq 5 ] || fail "h8: status on a never-dispatched unit should exit 5, got $code"
  [ "$st" = "absent" ] || fail "h8: status should print 'absent', got '$st'"
  mkdir -p "$STATE/7"
  printf 'not-a-pid\n' >"$STATE/7/pid"
  code=0
  st=$(run_fdh status "$SPEC" 7) || code=$?
  [ "$code" -eq 4 ] || fail "h8: a garbled pid record should exit 4 (unknown), got $code"
  [ "$st" = "unknown" ] || fail "h8: a garbled pid record should print 'unknown', got '$st'"
  code=0
  run_fdh status "bad spec" 7 >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h8: a hostile status spec token should exit 2, got $code"
  code=0
  _err=$(run_fdh status flight 7 2>&1 >/dev/null) || code=$?
  [ "$code" -eq 2 ] || fail "h8: the reserved status spec 'flight' should exit 2, got $code"
  case $_err in
    *"reserved spec id 'flight'"*) ;;
    *) fail "h8: the status refusal should name the reservation, got: $_err" ;;
  esac
  pass "h8: absent and garbled records answer absent/unknown — never guessed death"
}

# --- h9: launch-arg allowlist (S1) — sanctioned pass, escalation refused ------
h9() {
  local rec wt code
  rec="$tmp/rec-h9"
  STATE="$tmp/state-h9"
  wt="$tmp/wt-h9"
  mkdir -p "$wt"
  make_fake "$rec"
  # A sanctioned flag (--model) is forwarded to the worker argv.
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --model opus >/dev/null || {
    fail "h9: an allowlisted --model launch should succeed"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || fail "h9: allowlisted launch never completed"
  if ! { grep -qx -- '--model' "$rec/argv" && grep -qx -- 'opus' "$rec/argv"; }; then
    fail "h9: the sanctioned --model flag was not forwarded to the worker argv"
  fi
  # An escalation flag off the allowlist is refused before any side effect.
  rm -rf "$STATE"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --dangerously-skip-permissions \
    >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: --dangerously-skip-permissions must be refused (exit 2), got $code"
  [ -e "$STATE/$ID/pid" ] && fail "h9: a refused escalation launch must launch nothing"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --add-dir / >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: --add-dir off the allowlist must be refused (exit 2), got $code"
  # --effort is sanctioned on the same terms as --model (it selects capability
  # and cost, never permission or trust), but its value is held to planwright's
  # effort enum rather than merely shape-checked.
  rm -rf "$STATE"
  make_fake "$rec"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort low >/dev/null 2>&1 || code=$?
  [ "$code" -eq 0 ] || fail "h9: the sanctioned --effort flag was refused (exit $code)"
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || fail "h9: the --effort launch never completed"
  # Adjacency, not mere presence: the argv log accumulates across the launches
  # above, so two independent greps would pass on a spliced or reordered
  # forwarding. Discreteness is the property under test.
  if ! awk '$0 == "--effort" { seen = NR } seen && NR == seen + 1 && $0 == "low" { ok = 1 }
    END { exit ok ? 0 : 1 }' "$rec/argv"; then
    fail "h9: --effort and its value were not forwarded as adjacent discrete argv elements"
  fi
  # The remaining arms of the new allowlist entry: a missing value, the
  # attached form, and an attached out-of-enum value.
  rm -rf "$STATE"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: --effort with no value must be refused (exit 2), got $code"
  rm -rf "$STATE"
  make_fake "$rec"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort=high >/dev/null 2>&1 || code=$?
  [ "$code" -eq 0 ] || fail "h9: the attached --effort=high form was refused (exit $code)"
  rm -rf "$STATE"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort= >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: an empty attached --effort= must be refused (exit 2), got $code"
  rm -rf "$STATE"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort=enormous >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: an attached out-of-enum --effort must be refused (exit 2), got $code"
  rm -rf "$STATE"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" -- --effort enormous >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h9: an out-of-enum --effort must be refused (exit 2), got $code"
  [ -e "$STATE/$ID/pid" ] && fail "h9: a refused --effort launch must launch nothing"
  pass "h9: launch args are a strict allowlist — sanctioned pass, escalation refused (S1)"
}

# --- h10: destructive-path containment (S2) — symlinked base refused ----------
h10() {
  local realbase wt code victim
  wt="$tmp/wt-h10"
  mkdir -p "$wt"
  make_fake "$tmp/rec-h10"
  # A hostile state base whose leaf is a symlink pointing outside: the rm -rf /
  # mkdir reclaim must refuse rather than follow it.
  victim="$tmp/victim-h10"
  mkdir -p "$victim"
  printf 'precious\n' >"$victim/keep.txt"
  realbase="$tmp/statebase-h10"
  ln -s "$victim" "$realbase" # the base itself is a symlink
  code=0
  printf 'p' | env PLANWRIGHT_HEADLESS_STATE_DIR="$realbase" \
    PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h10: a symlinked state base must be refused (exit 2), got $code"
  [ -f "$victim/keep.txt" ] || fail "h10: the symlink target was destroyed (path-escape not guarded)"
  pass "h10: the destructive reclaim refuses a symlinked state base (S2)"
}

# --- h11: state files are owner-only (S3) -------------------------------------
h11() {
  local rec wt perms f
  rec="$tmp/rec-h11"
  STATE="$tmp/state-h11"
  wt="$tmp/wt-h11"
  mkdir -p "$wt"
  make_fake "$rec"
  printf 'secret task text' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h11: launch exited non-zero"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || {
    fail "h11: worker never completed"
    return
  }
  for f in "$STATE/$ID/prompt" "$STATE/$ID/result.json"; do
    [ -f "$f" ] || {
      fail "h11: expected state file missing: $f"
      continue
    }
    # ls -l mode string: positions 5-10 are group+other rwx; owner-only => all '-'.
    # Fixture filenames are fixed (prompt/result.json), so ls is safe here.
    # shellcheck disable=SC2012
    perms=$(ls -l "$f" | cut -c1-10)
    if [ "$(printf '%s' "$perms" | cut -c5-10)" != "------" ]; then
      fail "h11: $f is group/other-readable ($perms); state files must be owner-only (S3)"
    fi
  done
  pass "h11: prompt and result.json are created owner-only (S3)"
}

# --- h12: --worktree symlink refusal (S4) -------------------------------------
h12() {
  local realwt code
  make_fake "$tmp/rec-h12"
  STATE="$tmp/state-h12"
  realwt="$tmp/realwt-h12"
  mkdir -p "$realwt"
  ln -s "$realwt" "$tmp/wtlink-h12"
  code=0
  printf 'p' | run_fdh launch "$SPEC" "$ID" --worktree "$tmp/wtlink-h12" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h12: a symlinked --worktree must be refused (exit 2), got $code"
  [ -e "$STATE/$ID/pid" ] && fail "h12: a refused symlinked worktree must launch nothing"
  pass "h12: a symlinked --worktree is refused (S4)"
}

# --- h13: torn-launch collision window (C1) -----------------------------------
h13() {
  local wt code
  STATE="$tmp/state-h13"
  wt="$tmp/wt-h13"
  mkdir -p "$wt"
  make_fake "$tmp/rec-h13"
  # A torn launch: state dir with a RECENT launched marker, a prompt, no pid,
  # no exit — a concurrent/retry launch must refuse (fail safe toward live).
  mkdir -p "$STATE/$ID"
  printf 'prior task' >"$STATE/$ID/prompt"
  date +%s >"$STATE/$ID/launched"
  code=0
  printf 'p' | env PLANWRIGHT_HEADLESS_LIVENESS_TTL=60 PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" /bin/sh "$FDH" launch "$SPEC" "$ID" \
    --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 3 ] || fail "h13: a recent torn launch must be refused (exit 3), got $code"
  [ "$(cat "$STATE/$ID/prompt")" = "prior task" ] \
    || fail "h13: the refused retry must not clobber the in-flight state dir"
  # An ABSENT launched marker (prompt present, no launched/pid/exit) is
  # ambiguous, NOT reclaimable: the empty read joins the non-numeric arm and
  # fails safe toward live (refuse), and must not clobber the state dir.
  rm -f "$STATE/$ID/launched"
  code=0
  printf 'p' | env PLANWRIGHT_HEADLESS_LIVENESS_TTL=60 PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" /bin/sh "$FDH" launch "$SPEC" "$ID" \
    --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 3 ] || fail "h13: an absent launch marker must be refused (exit 3), got $code"
  [ "$(cat "$STATE/$ID/prompt")" = "prior task" ] \
    || fail "h13: the refused absent-marker retry must not clobber the state dir"
  # An OLD launched marker (older than the TTL) is stale and reclaimable.
  printf '%s\n' "$(($(date +%s) - 600))" >"$STATE/$ID/launched"
  printf 'fresh task' | env PLANWRIGHT_HEADLESS_LIVENESS_TTL=60 PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" /bin/sh "$FDH" launch "$SPEC" "$ID" \
    --worktree "$wt" >/dev/null 2>&1 || {
    fail "h13: a stale (aged-out) torn launch should be reclaimed, not refused"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit" || fail "h13: the reclaimed launch never completed"
  pass "h13: the torn-launch window fails safe (refuse recent, refuse absent, reclaim stale) (C1)"
}

# --- h14: trap-forward supervision (C2) — TERM the runner, worker dies, no orphan
h14() {
  local rec wt rpid cpid st
  rec="$tmp/rec-h14"
  STATE="$tmp/state-h14"
  wt="$tmp/wt-h14"
  mkdir -p "$wt"
  make_fake "$rec"
  touch "$rec/hold"
  printf 'work' | run_fdh launch "$SPEC" "$ID" --worktree "$wt" >/dev/null || {
    fail "h14: launch exited non-zero"
    return
  }
  poll_until --what 'the worker pid' -- test -e "$rec/claude-pid" || {
    fail "h14: worker never started"
    rm -f "$rec/hold"
    return
  }
  rpid=$(cat "$STATE/$ID/pid")
  cpid=$(cat "$rec/claude-pid")
  # A GRACEFUL kill of the runner: the trap must forward it to the worker and
  # record a terminal completion (143), never orphan the worker.
  kill -TERM "$rpid" 2>/dev/null
  rm -f "$rec/hold"
  if ! poll_until --what 'the exit record' -- test -e "$STATE/$ID/exit"; then
    fail "h14: TERM of the runner did not produce a terminal completion record (orphan risk)"
    kill -9 "$cpid" 2>/dev/null
    return
  fi
  grep -Eq '^143 ' "$STATE/$ID/exit" \
    || fail "h14: a forwarded TERM should record exit 143, got: $(cat "$STATE/$ID/exit")"
  # The worker must be gone (no orphan).
  poll_until --what 'the worker gone' -- pid_gone "$cpid" || {
    fail "h14: the worker survived the runner's TERM (orphaned)"
    kill -9 "$cpid" 2>/dev/null
  }
  st=$(run_fdh status "$SPEC" "$ID") || true
  [ "$st" = "completed 143" ] || fail "h14: status after a forwarded TERM should be 'completed 143', got '$st'"
  pass "h14: a graceful kill of the runner forwards to the worker and records completion — no orphan (C2)"
}

# --- h15: fail-fast infra pre-check (C9/C10) ----------------------------------
h15() {
  local wt code
  STATE="$tmp/state-h15"
  wt="$tmp/wt-h15"
  mkdir -p "$wt"
  make_fake "$tmp/rec-h15"
  # A missing launch wrapper is a broken install: refuse at launch, not later.
  code=0
  printf 'p' | env PLANWRIGHT_HEADLESS_ENVWRAP="$tmp/no-such-wrapper" \
    PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h15: a missing launch wrapper must fail fast (exit 2), got $code"
  [ -e "$STATE/$ID/pid" ] && fail "h15: a broken-wrapper launch must dispatch nothing"
  # A missing worker CLI likewise fails fast rather than becoming completed 127.
  code=0
  printf 'p' | env PLANWRIGHT_HEADLESS_CLAUDE="$tmp/no-such-claude" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "h15: a missing worker CLI must fail fast (exit 2), got $code"
  pass "h15: a broken install (missing wrapper or CLI) fails at launch, not as a phantom completion (C9/C10)"
}

# --- h17: containment on the DEFAULT (git-derived) state base (S2) ------------
# The default base is <repo-root>/specs/<spec>/.orchestrate/headless. h10 covers
# a symlinked base LEAF; a compromised checkout can instead point an
# INTERMEDIATE component outside the repo and leave the leaf a real dir, which
# the leaf-only refusal cannot see. The reclaim must fail closed either way.
h17() {
  local root wt code victim
  wt="$tmp/wt-h17"
  mkdir -p "$wt"
  make_fake "$tmp/rec-h17"

  # (a) `.orchestrate` redirects the base outside the repo.
  root="$tmp/repo-h17a"
  mkdir -p "$root/specs/$SPEC"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$root"
  victim="$tmp/victim-h17a"
  mkdir -p "$victim/headless/$ID"
  printf 'precious\n' >"$victim/headless/$ID/keep.txt"
  # A finished unit record, so an escaped launch reaches the DESTRUCTIVE reclaim
  # (rm -rf) instead of stopping at the in-flight double-dispatch refusal.
  printf '0 1700000000\n' >"$victim/headless/$ID/exit"
  ln -s "$victim" "$root/specs/$SPEC/.orchestrate"
  code=0
  printf 'p' | env -u PLANWRIGHT_HEADLESS_STATE_DIR PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" --repo-root "$root" \
    >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] \
    || fail "h17: a base redirected outside the repo by a symlinked .orchestrate must be refused (exit 2), got $code"
  [ -f "$victim/headless/$ID/keep.txt" ] \
    || fail "h17: the redirected target was destroyed (path-escape not contained)"

  # (b) the same escape one level up: `specs/<spec>` itself is the symlink.
  root="$tmp/repo-h17b"
  mkdir -p "$root/specs"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$root"
  victim="$tmp/victim-h17b"
  mkdir -p "$victim/.orchestrate/headless/$ID"
  printf 'precious\n' >"$victim/.orchestrate/headless/$ID/keep.txt"
  printf '0 1700000000\n' >"$victim/.orchestrate/headless/$ID/exit"
  ln -s "$victim" "$root/specs/$SPEC"
  code=0
  printf 'p' | env -u PLANWRIGHT_HEADLESS_STATE_DIR PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" --repo-root "$root" \
    >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] \
    || fail "h17: a base redirected outside the repo by a symlinked specs/<spec> must be refused (exit 2), got $code"
  [ -f "$victim/.orchestrate/headless/$ID/keep.txt" ] \
    || fail "h17: the redirected target was destroyed via specs/<spec> (path-escape not contained)"
  pass "h17: the default state base must physically resolve under the repo root (S2)"
}

# --- h18: containment does not false-refuse a logical repo root (S2) ----------
# The containment check compares physical paths, so the repo root must be
# normalized (`pwd -P`) before the comparison: a caller-supplied --repo-root
# reached through a symlink (macOS $TMPDIR /var -> /private/var, a symlinked
# checkout) is legitimate and must still launch, not trip the guard.
h18() {
  local root wt code
  wt="$tmp/wt-h18"
  mkdir -p "$wt"
  make_fake "$tmp/rec-h18"
  root="$tmp/repo-h18"
  mkdir -p "$root/specs/$SPEC"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$root"
  ln -s "$root" "$tmp/repolink-h18"
  code=0
  printf 'p' | env -u PLANWRIGHT_HEADLESS_STATE_DIR PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    /bin/sh "$FDH" launch "$SPEC" "$ID" --worktree "$wt" \
    --repo-root "$tmp/repolink-h18" >/dev/null 2>&1 || code=$?
  [ "$code" -eq 0 ] \
    || fail "h18: a launch through a symlinked --repo-root must not be refused, got $code"
  [ -f "$root/specs/$SPEC/.orchestrate/headless/$ID/prompt" ] \
    || fail "h18: the launch did not create the state dir under the physical repo root"
  pass "h18: a symlink-reached repo root is normalized, not refused (S2)"
}

# --- h16: a finish-error marker reads unknown, never died (C7) -----------------
h16() {
  local st code
  STATE="$tmp/state-h16"
  mkdir -p "$STATE/$ID"
  # Simulate a worker that finished but could not record its exit: a dead pid
  # plus a finish-error marker. status must refuse to guess (unknown), not died.
  dead_owner_pid >"$STATE/$ID/pid" || fail "h16: dead_owner_pid found a process at its PID"
  : >"$STATE/$ID/finish-error"
  code=0
  st=$(run_fdh status "$SPEC" "$ID") || code=$?
  [ "$code" -eq 4 ] || fail "h16: a finish-error marker should read unknown (exit 4), got $code"
  [ "$st" = "unknown" ] || fail "h16: a completed-but-unrecorded worker must be 'unknown', not 'died', got '$st'"
  pass "h16: a swallowed completion write surfaces as unknown, never a false death (C7)"
}

# --- h19 (custom-spec-location REQ-E1.7): the spec-root hand-off -------------
# A worker whose work repository keeps its spec root outside it (here a plain
# store) gets that root as PLANWRIGHT_WORKER_SPEC_ROOT; a worker whose root
# is in its own repository gets none, an inherited value dropped either way.
# launch_h19 <id> <worktree>: run_fdh's launch, hermetic for the resolver,
# with a stale inherited root. Every inherited PLANWRIGHT_* and plugin
# variable is dropped, since an adopter overlay or local config the host
# session carries would otherwise hand the resolver a spec_root of its own;
# the case's own fleet home is handed back explicitly.
launch_h19() {
  local unsets
  unsets=$(env | sed -n 's/^\(PLANWRIGHT_[A-Za-z0-9_]*\)=.*/-u \1/p')
  # shellcheck disable=SC2086 # one `-u NAME` pair per word
  env $unsets -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u CLAUDE_DIR \
    HOME="$tmp/home-h19" GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    PLANWRIGHT_FLEET_STATE_DIR="$PLANWRIGHT_FLEET_STATE_DIR" PLANWRIGHT_WORKER_SPEC_ROOT=/stale PLANWRIGHT_WORKER_SESSION_RECORD=/stale PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" \
    PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/sb-h19" \
    /bin/sh "$FDH" launch "$SPEC" "$1" --worktree "$2" >"${H19_OUT:-/dev/null}"
}
h19() {
  local rec wt store
  rec="$tmp/rec-h19"
  STATE="$tmp/state-h19"
  wt="$tmp/wt-h19"
  store="$tmp/store-h19"
  mkdir -p "$tmp/home-h19" "$store" "$wt/.claude"
  mkdir -m 700 "$tmp/sb-h19"
  git -c init.defaultBranch=main init -q "$wt"
  printf 'project: fixture\nlayout: 1\n' >"$store/planwright-spec-root.yml"
  printf 'spec_root: %s\n' "$store" >"$wt/.claude/planwright.local.yml"
  make_fake "$rec"
  printf 'p' | launch_h19 19 "$wt" || {
    fail "h19: launch exited non-zero"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/19/exit" || {
    fail "h19: worker never completed (no exit file)"
    return
  }
  [ "$(cat "$rec/specroot")" = "$store" ] \
    || fail "h19: the worker got PLANWRIGHT_WORKER_SPEC_ROOT '$(cat "$rec/specroot")', expected the store"
  # The session record its command guard reads (worker-permission-ergonomics
  # REQ-G1.8): fresh for this worktree, never the inherited path.
  case $(cat "$rec/record") in
    "$(cd "$PLANWRIGHT_FLEET_STATE_DIR" 2>/dev/null && pwd -P)"/session-records/*.record) ;;
    *) fail "h19: the worker got PLANWRIGHT_WORKER_SESSION_RECORD '$(cat "$rec/record")', expected a fresh record" ;;
  esac
  grep -qx "worktree_root=$(cd "$wt" && pwd -P)" "$(cat "$rec/record")" 2>/dev/null \
    || fail "h19: the worker's session record does not name its worktree"
  grep -qx "launch_backend=headless-oneshot" "$(cat "$rec/record")" 2>/dev/null \
    || fail "h19: the worker's session record does not name the one-shot backend"
  # Its scratch root (REQ-G1.2): the worktree's, under the scratch base and
  # recorded in the fleet home, exported as TMPDIR and named in the record; a
  # plain close keeps it and the final close removes it.
  local root19
  root19=$(cat "$(cd "$PLANWRIGHT_FLEET_STATE_DIR" && pwd -P)/scratch/$(printf '%s' "$(cd "$wt" && pwd -P)" | git hash-object --stdin).tmpdir" 2>/dev/null)
  [ "$(cat "$rec/tmpdir")" = "$root19" ] && [ -d "$root19" ] && [ "${root19%/*}" = "$tmp/sb-h19" ] \
    || fail "h19: the worker got TMPDIR '$(cat "$rec/tmpdir")', expected its scratch root '$root19'"
  grep -qx "scratch_root=$root19" "$(cat "$rec/record")" 2>/dev/null \
    || fail "h19: the worker's session record does not name its scratch root"
  PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" /bin/sh "$FDH" stop "headless-$SPEC-task-19" --grace 2 >/dev/null 2>&1 \
    || fail "h19: the close exited non-zero"
  [ -d "$root19" ] || fail "h19: the close removed the worktree's scratch root"
  PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" /bin/sh "$FDH" stop "headless-$SPEC-task-19" --grace 2 --final >/dev/null 2>&1 \
    || fail "h19: the final close exited non-zero"
  [ ! -e "$root19" ] && [ ! -e "$STATE/19/scratch-root" ] \
    || fail "h19: the final close left the scratch root or its pointer behind"
  make_fake "$rec"
  rm -f "$wt/.claude/planwright.local.yml"
  printf 'p' | launch_h19 20 "$wt" || {
    fail "h19: second launch exited non-zero"
    return
  }
  poll_until --what 'the exit record' -- test -e "$STATE/20/exit" || {
    fail "h19: second worker never completed (no exit file)"
    return
  }
  [ "$(cat "$rec/specroot")" = "<unset>" ] \
    || fail "h19: an inherited PLANWRIGHT_WORKER_SPEC_ROOT reached a same-repo worker: '$(cat "$rec/specroot")'"
  pass "h19: the worker gets the outside spec root, and an inherited one never stands (REQ-E1.7)"
}

# --- h21 (worker-permission-ergonomics REQ-A1.20): the suite command warning ---
# A full_suite_command that cannot be used is named once on the launch's own
# stderr, though the record is written by the detached runner; a usable one is
# declared and says nothing.
h21() {
  local rec wt TAB_H21=$'\t'
  rec="$tmp/rec-h21"
  STATE="$tmp/state-h21"
  wt="$tmp/wt-h21"
  mkdir -p "$tmp/home-h19" "$tmp/sb-h19" "$wt/.claude"
  chmod 700 "$tmp/sb-h19"
  git -c init.defaultBranch=main init -q "$wt"
  make_fake "$rec"
  # The held worker is still running when the launch returns, so the launch
  # waited for the record and not for the worker's end.
  touch "$rec/hold"
  printf 'full_suite_command: make <int>\n' >"$wt/.claude/planwright.local.yml"
  printf 'p' | launch_h19 21 "$wt" 2>"$tmp/h21.err" || {
    rm -f "$rec/hold"
    fail "h21: launch exited non-zero: $(cat "$tmp/h21.err")"
    return
  }
  [ -e "$STATE/21/recorded" ] && [ ! -e "$STATE/21/exit" ] \
    || fail "h21: the launch did not return on the session record's marker"
  rm -f "$rec/hold"
  if [ "$(grep -c full_suite_command "$tmp/h21.err")" != 1 ] || ! grep -q 'not one plain command' "$tmp/h21.err"; then
    fail "h21: the launch did not name the unusable value once: $(cat "$tmp/h21.err")"
  fi
  poll_until --what 'the exit record' -- test -e "$STATE/21/exit" || {
    fail "h21: worker never completed (no exit file)"
    return
  }
  [ -f "$(cat "$rec/record")" ] || fail "h21: with an unusable value the worker got no session record"
  # A stderr whose one reader is gone: the launch still prints its handle.
  mkfifo "$tmp/h21.pipe"
  exec 8<>"$tmp/h21.pipe"
  exec 7>"$tmp/h21.pipe"
  exec 8<&-
  printf 'p' | H19_OUT="$tmp/h21.out" launch_h19 24 "$wt" 2>&7 \
    || fail "h21: with a warning nobody reads the launch exited non-zero"
  exec 7>&-
  grep -q "^headless${TAB_H21}state-dir${TAB_H21}" "$tmp/h21.out" \
    || fail "h21: with a warning nobody reads the launch lost its output: $(cat "$tmp/h21.out")"
  ! grep -q full_suite_command "$tmp/h21.out" \
    || fail "h21: the warning nobody reads is on the launch's stdout: $(cat "$tmp/h21.out")"
  poll_until --what 'the exit record' -- test -e "$STATE/24/exit" || {
    fail "h21: the worker of the launch nobody reads never completed (no exit file)"
    return
  }
  ! grep -q 'full-suite-run' "$(cat "$rec/record")" || fail "h21: an unusable value reached the record"
  make_fake "$rec"
  printf 'full_suite_command: make check\n' >"$wt/.claude/planwright.local.yml"
  printf 'p' | launch_h19 22 "$wt" 2>"$tmp/h21.err" || {
    fail "h21: second launch exited non-zero: $(cat "$tmp/h21.err")"
    return
  }
  ! grep -q full_suite_command "$tmp/h21.err" || fail "h21: a usable value was warned about: $(cat "$tmp/h21.err")"
  poll_until --what 'the exit record' -- test -e "$STATE/22/exit" || {
    fail "h21: second worker never completed (no exit file)"
    return
  }
  grep -q '^check_commands=.*/scripts/full-suite-run.sh --run <int> -- make check$' "$(cat "$rec/record")" \
    || fail "h21: the worker's record does not declare the named suite command"
  pass "h21: a launch declares the named suite command, or names once why it cannot (REQ-A1.20)"
}

# --- h22: the warning file and its marker never cost the worker its run -------
# A directory stands where the runner would create each, which fails for every
# user, root included.
h22() {
  local rec wt unit unsets
  rec="$tmp/rec-h22"
  unit="$tmp/state-h22/1"
  wt="$tmp/wt-h22"
  mkdir -p "$tmp/home-h19" "$tmp/sb-h19" "$wt" "$unit/suite-warning" "$unit/recorded"
  chmod 700 "$tmp/sb-h19"
  git -c init.defaultBranch=main init -q "$wt"
  make_fake "$rec"
  printf 'p' >"$unit/prompt"
  unsets=$(env | sed -n 's/^\(PLANWRIGHT_[A-Za-z0-9_]*\)=.*/-u \1/p')
  # shellcheck disable=SC2086 # one `-u NAME` pair per word
  env $unsets -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u CLAUDE_DIR \
    HOME="$tmp/home-h19" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    PLANWRIGHT_FLEET_STATE_DIR="$PLANWRIGHT_FLEET_STATE_DIR" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/sb-h19" \
    /bin/sh "$FDH" run-worker "$unit" "$wt" "headless-$SPEC-task-1" "$SPEC:1" -- "$FAKE" --print x 2>/dev/null
  [ -e "$rec/argv" ] || {
    fail "h22: the worker never ran"
    return
  }
  [ -f "$(cat "$rec/record")" ] || fail "h22: the worker got no session record: '$(cat "$rec/record")'"
  pass "h22: a warning file or marker that cannot be created costs the worker neither its run nor its record"
}

# --- h23: the launch's wait for the session record, and what it prints --------
# A copied install whose recorder stalls while a hold file stands. With the
# option empty the launch returns without the record; with it set, the launch
# waits, and prints the recorder's warning without its control bytes.
h23() {
  local rec wt inst FDH
  rec="$tmp/rec-h23"
  STATE="$tmp/state-h23"
  wt="$tmp/wt-h23"
  inst="$tmp/inst-h23"
  mkdir -p "$tmp/home-h19" "$tmp/sb-h19" "$wt/.claude" "$inst"
  chmod 700 "$tmp/sb-h19"
  git -c init.defaultBranch=main init -q "$wt"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/config" "$REPO_ROOT/libexec" "$inst/"
  cat >"$inst/scripts/worker-session-record.sh" <<EOF
#!/bin/sh
while [ -e "$tmp/hold-h23" ]; do sleep 0.1; done
printf 'full_suite_command: \033[31mred\n' >&3
exit 1
EOF
  FDH="$inst/scripts/fleet-dispatch-headless.sh"
  make_fake "$rec"
  touch "$tmp/hold-h23"
  printf 'p' | launch_h19 23 "$wt" 2>"$tmp/h23.err" || {
    rm -f "$tmp/hold-h23"
    fail "h23: launch exited non-zero: $(cat "$tmp/h23.err")"
    return
  }
  if [ -e "$STATE/23/recorded" ] || grep -q full_suite_command "$tmp/h23.err"; then
    fail "h23: with the option empty the launch waited for the session record: $(cat "$tmp/h23.err")"
  fi
  rm -f "$tmp/hold-h23"
  poll_until --what 'the exit record' -- test -e "$STATE/23/exit" || {
    fail "h23: worker never completed (no exit file)"
    return
  }
  printf 'full_suite_command: make check\n' >"$wt/.claude/planwright.local.yml"
  printf 'p' | launch_h19 24 "$wt" 2>"$tmp/h23.err" || {
    fail "h23: second launch exited non-zero: $(cat "$tmp/h23.err")"
    return
  }
  grep -qxF 'full_suite_command: [31mred' "$tmp/h23.err" \
    || fail "h23: the launch did not print the warning without its control bytes: $(cat "$tmp/h23.err")"
  poll_until --what 'the exit record' -- test -e "$STATE/24/exit" || {
    fail "h23: second worker never completed (no exit file)"
    return
  }
  pass "h23: the launch waits for the session record only where a suite command is named"
}

# --- h20: an unreadable worker profile refuses the launch ---------------------
# The injector is the planwright-root override: PLANWRIGHT_ROOT names a copy of
# the root whose worker profile cannot be read (fleet-messaging D-19).
h20() {
  local rec wt bad rc=0
  rec="$tmp/rec-h20"
  STATE="$tmp/state-h20"
  wt="$tmp/wt-h20"
  bad="$tmp/badroot-h20"
  mkdir -p "$wt" "$bad/config" "$bad/scripts"
  cp "$REPO_ROOT/config/worker-settings.json" "$bad/config/"
  chmod 000 "$bad/config/worker-settings.json"
  if ! hermetic_access_denied r "$bad/config/worker-settings.json"; then
    chmod 644 "$bad/config/worker-settings.json"
    echo "skip: h20 unreadable worker profile: the running user still reads $bad/config/worker-settings.json under mode 000"
    return 0
  fi
  make_fake "$rec"
  printf 'task\n' | env -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE \
    PLANWRIGHT_ROOT="$bad" PLANWRIGHT_HEADLESS_CLAUDE="$FAKE" PLANWRIGHT_HEADLESS_STATE_DIR="$STATE" \
    /bin/sh "$FDH" launch "$SPEC" 20 --worktree "$wt" >/dev/null 2>"$tmp/err-h20" || rc=$?
  chmod 644 "$bad/config/worker-settings.json"
  [ "$rc" = 2 ] || fail "h20: an unreadable worker profile must refuse the launch (exit 2), got $rc"
  grep -qF "$bad/config/worker-settings.json" "$tmp/err-h20" \
    || fail "h20: the refusal does not name the profile: $(cat "$tmp/err-h20")"
  [ ! -e "$STATE/20" ] || fail "h20: the refused launch left a state dir"
  [ ! -e "$rec/argv" ] || fail "h20: the refused launch started the worker"
  pass "h20: an unreadable worker profile refuses the launch before anything is placed (fleet-messaging D-19)"
}

for c in h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15 h16 h17 h18 h19 h20 h21 h22 h23; do
  fleet_home_pin "$tmp/home-$c" || {
    fail "$c: cannot pin a fixture fleet home under $tmp"
    continue
  }
  "$c"
done

if fleet_home_leaked "$tmp"; then
  fail "a case registered into the inherited fleet home $(fleet_home_inherited) instead of its own fixture home"
else
  pass "no case wrote the inherited fleet registry"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-fleet-dispatch-headless: $failures failure(s)" >&2
  exit 1
fi
echo "ok: test-fleet-dispatch-headless"
