#!/bin/bash
# Tests for the ghost-text pin in the dispatch launch primitive
# (fleet-hardening Task 5; D-5, REQ-B1.1, REQ-B1.2, REQ-E1.3).
#
# The worker launch construction applies CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=
# false as a CODE PATH: `fleet-dispatch-env.sh --emit-launch <launch-argv>`
# deterministically constructs the pin-carrying wrapped launch command, so the
# pin is a structural property of dispatch (the wrapper prefix is emitted by the
# primitive), never a SKILL-prose instruction the model must remember to apply.
# The emitted shape is one the worker-command-guard auto-approves (its verb is a
# repo-contained scripts/*.sh, trusted by REQ-A1.10 of worker-permission-
# ergonomics), so the pin-carrying launch never floods the worker with
# permission prompts and never falls back to the 2026-07-19 BARE launch that
# dropped the pin (D-5).
#
# Coverage (mapped to the task Done-when):
#   c1 (REQ-B1.1): the emitted launch, when run, sets the ghost-text var on the
#      LAUNCHED process — the pin is applied by the primitive's construction,
#      asserted without any SKILL-prose step in the path.
#   c2 (REQ-B1.2): the emitted (wrapped) launch command is auto-approved by the
#      worker-command-guard decision path (no permission prompt/flood),
#      whichever checkout the session record names, and no longer is once its
#      wrapper is edited.
#   c3 (REQ-B1.2 regression): the 2026-07-19 bare-launch shape is NOT the
#      auto-approved path (the guard defers it) — the wrapped shape replaces it.
#   c4 (REQ-E1.3): no model/API call in the launch-construction decision path.
#   c5 (usage): --emit-launch with no launch argv is a usage error (exit 2).
#   c6 (REQ-B1.1): the emitted launch is boundary-safe — a spaced wrapper path
#      and a metacharacter dispatch token survive re-splitting (no broken launch,
#      no injection), matching the exec path's `exec "$@"` argument safety.
#   c7 (REQ-B1.2): a bare-name (PATH) invocation emits the wrapper's real
#      location, not a cwd-relative fabrication, so the emitted verb stays the
#      guard-trusted scripts/*.sh path.
#   c8 (REQ-B1.1/B1.2): an apostrophe in the wrapper path or an argv token is
#      quoted and still round-trips, the quoted wrapper path going to the
#      prompt; only a newline is refused (exit 2).
#   c9 (REQ-B1.2): a relative PATH element still yields the absolute wrapper verb
#      (a relative `command -v` result is absolutized, not emitted bare).
#
# The `-p`-family launch-pin guard (execution-backends Task 3; D-12,
# REQ-A1.5): every worker-dispatch launch site planwright ships pins
# non-`--bare` behavior — at the verified CLI there is no inverse flag, so
# the pin means the launch line NEVER passes `--bare` (and, one-shot
# posture, never `--permission-prompt-tool`). Discovery convention: worker
# launch sites construct the launch with the LONG `--print` form plus
# `--output-format` on one line, which makes them statically greppable
# (`-p` alone collides with `mkdir -p`); `scripts/prompt-eval.sh` is the
# documented exemption (a hermetic non-dispatch `--bare` harness, per the
# capability contract's launch-pin section). The guard scans line-wise, so
# an argv assembled across lines is out of its reach — the primitive's own
# runtime screen (refusing `--bare` / `--permission-prompt-tool` in
# passthrough args, exit 2) covers the dynamic path.
#   p1 (REQ-A1.5): site inventory — discovery over scripts/ finds at least
#      the known launch sites (fleet-dispatch-headless.sh among them), so
#      the scan can never pass vacuously when discovery drifts.
#   p2 (REQ-A1.5): every discovered launch site is pinned — no launch line
#      carries `--bare` or `--permission-prompt-tool`.
#   p3 (REQ-A1.5): the deliberately-unpinned negative case — a fixture site
#      whose launch line passes `--bare` is flagged by the same scan.
#   p4 (REQ-A1.5): the exemption is scoped — a `--bare` launch line inside a
#      fixture prompt-eval.sh is not flagged and not inventoried.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-dispatch-launch-pin.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$here/.." && pwd)
FDE="$REPO_ROOT/scripts/fleet-dispatch-env.sh"
GUARD="$REPO_ROOT/scripts/worker-command-guard.sh"
# shellcheck source=tests/lib/emitter-lint.sh
. "$REPO_ROOT/tests/lib/emitter-lint.sh"
# shellcheck source=tests/lib/committed-fixture.sh
. "$REPO_ROOT/tests/lib/committed-fixture.sh"
VAR=CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION

failures=0
GOUT=""
GCODE=0

pass() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

[ -x "$FDE" ] || {
  echo "FAIL: $FDE missing or not executable" >&2
  exit 1
}
[ -x "$GUARD" ] || {
  echo "FAIL: $GUARD missing or not executable" >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}

# The guard trusts a script only as the checkout's base (or, outside the
# recorded worktree, HEAD) holds it, and it learns which is which from the
# session record of whoever runs it. Read from the session running this suite,
# that record makes the verdict turn on whether the branch under test edits the
# wrapper, so every guard call below gets a fixture record instead, and a
# wrapped launch runs a wrapper copied into a fixture checkout that commits it.
#
# Under /tmp whatever TMPDIR says: a record lying in the worktree it names
# loads no field, so a TMPDIR inside this checkout would void the one naming it.
FIX=$(mktemp -d /tmp/test-dispatch-launch-pin.XXXXXX) || {
  echo "FAIL: cannot create the fixture directory" >&2
  exit 1
}
trap 'rm -rf "$FIX"' EXIT
FIX=$(cd "$FIX" && pwd -P) || {
  echo "FAIL: cannot resolve the fixture directory" >&2
  exit 1
}

# fixture_checkout <dir>: a git checkout whose base commits the wrapper under
# test.
fixture_checkout() {
  mkdir -p "$1/scripts" \
    && cp "$FDE" "$1/scripts/fleet-dispatch-env.sh" \
    && chmod +x "$1/scripts/fleet-dispatch-env.sh" \
    && fixture_commit "$1" scripts \
    && fixture_base "$1"
}

# fixture_record <file> <worktree>: a session record naming <worktree>, with no
# self-approval policy, so only the script's own trust can approve a launch.
fixture_record() {
  printf '%s\n' "policy=" "unit_branch=planwright/demo/task-1" \
    "worktree_root=$2" "pr_base=origin/main" "worker_base_merge=deny" >"$1"
}

if ! fixture_checkout "$FIX/launch" || ! fixture_checkout "$FIX/other" \
  || ! fixture_record "$FIX/launch.record" "$FIX/launch" \
  || ! fixture_record "$FIX/other.record" "$FIX/other" \
  || ! fixture_record "$FIX/suite.record" "$(cd "$REPO_ROOT" && pwd -P)"; then
  echo "FAIL: cannot build the fixture checkouts and records" >&2
  exit 1
fi

# run_guard <command> <cwd> <record>: feed <command> through the
# worker-command-guard PreToolUse decision path with <cwd> as the session's
# directory and <record> as its session record, and capture its stdout into
# GOUT and its exit code into GCODE. The guard emits an `allow` object for an
# auto-approved shape and nothing (defer) otherwise. The guard's environment is
# built here, PATH aside, rather than inherited, so nothing else the running
# session exports (an install root, a home with installed plugins, a scratch
# TMPDIR, a git selector) reaches the verdict.
run_guard() {
  local payload
  payload=$(jq -n --arg c "$1" --arg w "$2" \
    '{tool_name: "Bash", tool_input: {command: $c}, cwd: $w}')
  GOUT=$(printf '%s' "$payload" | env -i PATH="$PATH" HOME="$FIX/no-home" \
    TMPDIR=/tmp LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    PLANWRIGHT_WORKER_SESSION_RECORD="$3" /bin/bash "$GUARD" 2>/dev/null)
  GCODE=$?
}
# guard_invariants_ok <label>: enforce the guard's universal contract (mirrors
# test-worker-command-guard.sh) before interpreting GOUT — it must exit 0 and
# must NEVER emit deny/ask (allow or nothing). Without this, an is_defer check
# would false-pass if the guard crashed to empty stdout with a nonzero exit.
guard_invariants_ok() {
  if [ "$GCODE" -ne 0 ]; then
    fail "$1: guard exited nonzero ($GCODE) — must always exit 0"
    return 1
  fi
  if printf '%s' "$GOUT" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"(deny|ask)"'; then
    fail "$1: guard emitted deny/ask — it must only ever allow or defer"
    return 1
  fi
  return 0
}
is_allow() { printf '%s' "$GOUT" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"allow"'; }
is_defer() { [ -z "$(printf '%s' "$GOUT" | tr -d '[:space:]')" ]; }

# --- c1: the emitted launch pins the var on the launched process (REQ-B1.1) ---
# The constructor emits "<wrapper-abs> <launch words...>". Executing it launches
# the (stand-in) worker THROUGH the wrapper, which pins the var into the
# launched process's environment. `claude` is stood in for by a script that
# prints the value it actually sees, so the assertion is on the LAUNCHED
# process's environment (the test-spec REQ-B1.1 inspection), with no prose step.
c1() {
  local tmp fake emitted out
  tmp=$(mktemp -d) || {
    fail "c1: mktemp failed"
    return
  }
  fake="$tmp/fake-claude.sh"
  cat >"$fake" <<EOF
#!/bin/sh
printf 'seen=%s\n' "\${$VAR-<unset>}"
printf 'args=%s\n' "\$*"
EOF
  chmod +x "$fake"
  emitted=$("$FDE" --emit-launch "$fake" --worktree task-5 --model opus) || {
    fail "c1: --emit-launch exited nonzero"
    rm -rf "$tmp"
    return
  }
  # End-to-end: running the emitted launch pins the var on the launched process
  # and delivers the dispatch tokens in order (the wrapper prefix is emitted by
  # CODE, not assembled by the model). Asserted on behaviour, not on the exact
  # quoting style, so the check survives a change in how tokens are quoted.
  out=$(sh -c "$emitted") || {
    fail "c1: running the emitted launch failed"
    rm -rf "$tmp"
    return
  }
  if ! printf '%s\n' "$out" | grep -qx "seen=false"; then
    fail "c1: launched process did not see $VAR=false, got: $out"
    rm -rf "$tmp"
    return
  fi
  if printf '%s\n' "$out" | grep -qx "args=--worktree task-5 --model opus"; then
    pass "c1: emitted launch pins $VAR=false and delivers the dispatch tokens in order (REQ-B1.1)"
  else
    fail "c1: launched process did not receive the dispatch tokens in order, got: $out"
  fi
  rm -rf "$tmp"
}

# --- c2: the wrapped launch shape is auto-approved by the guard (REQ-B1.2) -----
# The same launch is judged under a record naming the checkout it lies in, one
# naming another checkout, and one naming the checkout running this suite: the
# approval belongs to the wrapped shape, not to the session asking. The two
# edited-wrapper cases are the control that these approvals are not vacuous.
c2() {
  local emitted which
  emitted=$("$FIX/launch/scripts/fleet-dispatch-env.sh" --emit-launch \
    claude --worktree task-5 --model opus /execute-task 5) || {
    fail "c2: --emit-launch exited nonzero"
    return
  }
  for which in launch other suite; do
    run_guard "$emitted" "$FIX/launch" "$FIX/$which.record"
    guard_invariants_ok "c2 ($which record)" || continue
    if is_allow; then
      pass "c2: emitted wrapped launch is auto-approved by worker-command-guard under the $which record (REQ-B1.2)"
    else
      fail "c2: emitted wrapped launch was NOT auto-approved under the $which record (no flood-free path); guard emitted: '${GOUT:-<defer>}'"
    fi
  done
  # A checkout outside the recorded worktree is held to its HEAD, so an
  # uncommitted edit there is what the guard must refuse.
  printf '\n# an edit no commit holds\n' >>"$FIX/launch/scripts/fleet-dispatch-env.sh"
  run_guard "$emitted" "$FIX/launch" "$FIX/other.record"
  if guard_invariants_ok "c2 (uncommitted edit)"; then
    if is_defer; then
      pass "c2: a wrapper edited but not committed is not auto-approved (REQ-B1.2)"
    else
      fail "c2: a wrapper edited but not committed was auto-approved: '$GOUT'"
    fi
  fi
  # The recorded worktree is held to its base, so committing the edit on the
  # worker's own branch does not make it trusted.
  fixture_commit "$FIX/launch" scripts || {
    fail "c2: cannot commit the wrapper edit"
    return
  }
  run_guard "$emitted" "$FIX/launch" "$FIX/launch.record"
  guard_invariants_ok "c2 (committed edit)" || return
  if is_defer; then
    pass "c2: a wrapper the recorded base does not hold is not auto-approved (REQ-B1.2)"
  else
    fail "c2: a wrapper edited on the worker's own branch was auto-approved: '$GOUT'"
  fi
}

# --- c3: the 2026-07-19 bare-launch shape is NOT the auto-approved path --------
# The bare launch (no wrapper, `--permission-mode auto`) is the fallback that
# dropped the pin. Its verb is `claude` — not an enumerated safe shape — so the
# guard defers it: it is not the path taken; the wrapped shape (c2) is.
c3() {
  run_guard "claude --worktree task-5 --tmux=classic --model opus --permission-mode auto" \
    "$FIX/other" "$FIX/other.record"
  guard_invariants_ok "c3" || return
  if is_defer; then
    pass "c3: the 2026-07-19 bare-launch shape is not auto-approved — replaced by the wrapped shape (REQ-B1.2)"
  else
    fail "c3: the bare-launch shape was unexpectedly auto-approved: '$GOUT'"
  fi
}

# --- c4: no model/API call in the launch-construction decision path (E1.3) -----
# A source grep asserts the constructor invokes no LLM/model endpoint (the same
# negative-assertion idiom sibling REQ-E1.3 mechanisms use). The launch VERB
# (`claude`) is a caller-supplied argument, never a literal in the constructor,
# so the construction path contains no model/API surface of its own.
c4() {
  local src code
  src="$FDE"
  # Fail loudly if the source can't be read: an unreadable file would leave
  # `code` empty and vacuously "pass" the no-model/API assertion. The `|| true`
  # below then only absorbs grep's benign exit 1 (a file that is all comments),
  # never a read error.
  [ -r "$src" ] || {
    fail "c4: launch-construction source is not readable: $src"
    return
  }
  code=$(grep -vE '^[[:space:]]*#' "$src" || true)
  if printf '%s\n' "$code" | grep -nE '(^|[^A-Za-z_./])claude[[:space:]]' >/dev/null \
    || printf '%s\n' "$code" | grep -niE 'anthropic|/v1/messages|https?://' >/dev/null \
    || printf '%s\n' "$code" | grep -niwE '(curl|wget)' >/dev/null; then
    fail "c4: $src references a model/API/network surface in the launch-construction path (REQ-E1.3)"
  else
    pass "c4: no model/API call in the launch-construction decision path (REQ-E1.3)"
  fi
}

# --- c5: --emit-launch with no launch argv is a usage error (exit 2) ----------
# Guards the `[ "$#" -ge 1 ] || usage` branch: a no-argv construction is a usage
# error, never a silent emit of the bare wrapper path (which would be an empty,
# pinless launch).
c5() {
  local code=0
  "$FDE" --emit-launch >/dev/null 2>&1 || code=$?
  if [ "$code" -eq 2 ]; then
    pass "c5: --emit-launch with no launch argv is a usage error (exit 2)"
  else
    fail "c5: --emit-launch with no argv should exit 2 (usage), got $code"
  fi
}

# --- c6: the emitted launch is boundary-safe (spaces + metacharacters) --------
# Shell-quoting the emitted tokens preserves the argument-boundary safety the
# exec path gets from `exec "$@"`: a wrapper path in a directory whose name
# contains a space, and a dispatch token carrying a shell metacharacter, both
# survive re-splitting by the backend that runs the line — no broken launch, no
# injection. Guards against a regression to a naive space-joined emit.
c6() {
  local tmp dir fake emitted out
  tmp=$(mktemp -d) || {
    fail "c6: mktemp failed"
    return
  }
  dir="$tmp/a b" # a space in the launch-target path
  mkdir -p "$dir"
  fake="$dir/fake claude.sh"
  cat >"$fake" <<EOF
#!/bin/sh
printf 'seen=%s\n' "\${$VAR-<unset>}"
printf 'arg1=%s\n' "\${1-<none>}"
EOF
  chmod +x "$fake"
  # A launch token carrying a shell metacharacter; a naive unquoted emit would
  # split or execute it when the line is run.
  emitted=$("$FDE" --emit-launch "$fake" 'x;touch PWNED') || {
    fail "c6: --emit-launch exited nonzero"
    rm -rf "$tmp"
    return
  }
  out=$(cd "$tmp" && sh -c "$emitted") || {
    fail "c6: running the emitted launch failed: $emitted"
    rm -rf "$tmp"
    return
  }
  if [ -e "$tmp/PWNED" ]; then
    fail "c6: a metacharacter token was executed by the shell (injection): $emitted"
  elif printf '%s\n' "$out" | grep -qx "seen=false" \
    && printf '%s\n' "$out" | grep -qx "arg1=x;touch PWNED"; then
    pass "c6: emitted launch is boundary-safe across spaces and metacharacters (REQ-B1.1)"
  else
    fail "c6: spaced-path / metacharacter token was not delivered intact, got: $out"
  fi
  printf '%s\n' "$emitted" >"$tmp/launch.sh"
  if lint_emitted shell fleet-dispatch-env.sh "$tmp/launch.sh" sh; then
    pass "c6: the emitted launch line parses and lints clean as sh"
  else
    fail "c6: the emitted launch line fails the shell lint: $emitted"
  fi
  rm -rf "$tmp"
}

# --- c7: a bare-name (PATH) invocation emits the wrapper's real location ------
# When the wrapper is invoked by bare name resolved through PATH, `$0` has no
# slash and `dirname` is `.`; a naive absolutization would emit a CWD-relative
# "/<cwd>/<name>" verb (broken, and not the guard-trusted scripts/*.sh path).
# The construction must resolve the bare name via PATH to its real location.
c7() {
  local tmp emitted
  tmp=$(mktemp -d) || {
    fail "c7: mktemp failed"
    return
  }
  # Invoke by bare name from an UNRELATED cwd, with the wrapper's dir on PATH.
  emitted=$(cd "$tmp" && PATH="$REPO_ROOT/scripts:$PATH" fleet-dispatch-env.sh --emit-launch claude --model opus) || {
    fail "c7: bare-name --emit-launch failed"
    rm -rf "$tmp"
    return
  }
  # The emitted verb must be the wrapper's real path, not a
  # cwd-relative fabrication.
  if [ "$emitted" = "$FDE claude --model opus" ]; then
    pass "c7: bare-name PATH invocation emits the real wrapper path, not a cwd-relative one (REQ-B1.2)"
  else
    fail "c7: bare-name invocation emitted the wrong line (want verb $FDE, every word bare): $emitted"
  fi
  rm -rf "$tmp"
}

# --- c8: an apostrophe (in the wrapper path or an argv token) is handled -------
# An embedded single quote is emitted as `'"'"'`, so a checkout path containing
# an apostrophe (e.g. /Users/O'Connor) or an apostrophe in a launch token does
# NOT break the launch. The guard approves only a bare command word, so the
# launch from such a checkout goes to the prompt. A newline, which cannot sit in
# a single-line launch, is refused (exit 2).
c8() {
  local tmp aporepo fde2 emitted out
  tmp=$(mktemp -d "$FIX/c8.XXXXXX") || {
    fail "c8: mktemp failed"
    return
  }
  # (1) Wrapper path containing an apostrophe: copy the wrapper into an
  #     apostrophe-named repo, invoke it there, run the emitted launch, and
  #     feed the one a dispatch would emit to the guard.
  aporepo="$tmp/O'Connor/repo"
  if ! fixture_checkout "$aporepo" || ! fixture_record "$tmp/apo.record" "$aporepo"; then
    fail "c8: cannot build the fixture repository and record"
    rm -rf "$tmp"
    return
  fi
  fde2="$aporepo/scripts/fleet-dispatch-env.sh"
  local fake
  fake="$tmp/fake.sh"
  cat >"$fake" <<EOF
#!/bin/sh
printf 'arg1=%s\n' "\${1-<none>}"
EOF
  chmod +x "$fake"
  emitted=$(/bin/sh "$fde2" --emit-launch "$fake" a) || {
    fail "c8: emit from an apostrophe wrapper path failed"
    rm -rf "$tmp"
    return
  }
  out=$(sh -c "$emitted")
  if printf '%s\n' "$out" | grep -qx "arg1=a"; then
    pass "c8: an apostrophe wrapper path still yields a launch that runs (REQ-B1.1)"
  else
    fail "c8: the launch from an apostrophe wrapper path did not run, got: $out"
  fi
  emitted=$(/bin/sh "$fde2" --emit-launch claude --worktree task-5) || {
    fail "c8: emit of a worker launch from an apostrophe wrapper path failed"
    rm -rf "$tmp"
    return
  }
  run_guard "$emitted" "$aporepo" "$tmp/apo.record"
  if guard_invariants_ok "c8"; then
    if is_defer; then
      pass "c8: an apostrophe wrapper path goes to the prompt (REQ-B1.2)"
    else
      fail "c8: an apostrophe wrapper path did not go to the prompt: '$GOUT'"
    fi
  fi
  # (2) An apostrophe in a launch token round-trips through the emitted line.
  out=$(sh -c "$("$FDE" --emit-launch "$fake" "a'b")")
  if printf '%s\n' "$out" | grep -qx "arg1=a'b"; then
    pass "c8b: an apostrophe in a launch token round-trips intact (REQ-B1.1)"
  else
    fail "c8b: apostrophe token not delivered intact, got: $out"
  fi
  # (3) A newline token is refused (cannot sit in a single-line launch).
  local code=0
  "$FDE" --emit-launch claude "$(printf 'a\nb')" >/dev/null 2>&1 || code=$?
  if [ "$code" -eq 2 ]; then
    pass "c8c: a newline launch token is refused (exit 2)"
  else
    fail "c8c: newline token: expected exit 2, got exit $code"
  fi
  rm -rf "$tmp"
}

# --- c9: a relative PATH element still yields the absolute wrapper verb -------
# When PATH holds a relative element (e.g. `PATH=scripts:...` from the repo
# root), `command -v` returns a RELATIVE path; the construction must absolutize
# it so the emitted verb stays the guard-trusted absolute scripts/*.sh path
# rather than a bare / cwd-relative one that the guard would defer on.
c9() {
  local emitted
  emitted=$(cd "$REPO_ROOT" && PATH="scripts:$PATH" fleet-dispatch-env.sh --emit-launch claude --model opus) || {
    fail "c9: relative-PATH --emit-launch failed"
    return
  }
  if [ "$emitted" = "$FDE claude --model opus" ]; then
    pass "c9: a relative PATH element still emits the absolute wrapper path (REQ-B1.2)"
  else
    fail "c9: relative-PATH invocation emitted the wrong line (want verb $FDE, every word bare): $emitted"
  fi
}

# --- The `-p`-family launch-pin scan (execution-backends Task 3, REQ-A1.5) ---
# scan_p_family <scripts-dir>: discover every `-p`-family worker launch site
# (a non-comment line carrying both `--print` and `--output-format`) and fail
# on an unpinned invocation (the same line also carrying `--bare` or
# `--permission-prompt-tool`). prompt-eval.sh is the documented exemption.
# Prints one `site: <file>` line per discovered site and one
# `UNPINNED: <file>` line per violation; returns non-zero iff any violation.
scan_p_family() {
  local dir="$1" f code lines bad
  code=0
  for f in "$dir"/*.sh; do
    [ -f "$f" ] || continue
    case $(basename "$f") in
      prompt-eval.sh) continue ;; # hermetic --bare harness, contract-exempt
    esac
    lines=$(grep -vE '^[[:space:]]*#' "$f" | grep -E -- '--print' | grep -E -- '--output-format' || true)
    [ -n "$lines" ] || continue
    echo "site: $f"
    bad=$(printf '%s\n' "$lines" | grep -E -- '--bare|--permission-prompt-tool' || true)
    if [ -n "$bad" ]; then
      echo "UNPINNED: $f"
      code=1
    fi
  done
  return "$code"
}

# --- p1: site inventory floor (no vacuous pass) -------------------------------
p1() {
  local out
  out=$(scan_p_family "$REPO_ROOT/scripts") || {
    fail "p1: the shipped launch sites failed the pin scan: $out"
    return
  }
  if ! printf '%s\n' "$out" | grep -q "site: .*fleet-dispatch-headless.sh"; then
    fail "p1: discovery did not find the headless-oneshot launch site (inventory drift)"
    return
  fi
  if [ "$(printf '%s\n' "$out" | grep -c '^site: ')" -lt 1 ]; then
    fail "p1: launch-site inventory below the expected minimum"
    return
  fi
  pass "p1: launch-site discovery finds the shipped -p-family sites (REQ-A1.5)"
}

# --- p2: every discovered site is pinned --------------------------------------
p2() {
  local out
  if out=$(scan_p_family "$REPO_ROOT/scripts"); then
    pass "p2: every shipped -p-family launch site pins non---bare (REQ-A1.5)"
  else
    fail "p2: an unpinned launch site shipped: $(printf '%s\n' "$out" | grep '^UNPINNED')"
  fi
}

# --- p3: the deliberately-unpinned negative case is flagged -------------------
p3() {
  local tmp out code
  tmp=$(mktemp -d) || {
    fail "p3: mktemp failed"
    return
  }
  sed 's/--print --output-format json/--print --output-format json --bare/' \
    "$REPO_ROOT/scripts/fleet-dispatch-headless.sh" >"$tmp/unpinned-site.sh"
  if ! grep -q -- '--output-format json --bare' "$tmp/unpinned-site.sh"; then
    fail "p3: fixture construction failed (launch line not found to unpin)"
    rm -rf "$tmp"
    return
  fi
  code=0
  out=$(scan_p_family "$tmp") || code=$?
  if [ "$code" -ne 0 ] && printf '%s\n' "$out" | grep -q "UNPINNED: $tmp/unpinned-site.sh"; then
    pass "p3: a deliberately-unpinned launch site is flagged by the scan (REQ-A1.5)"
  else
    fail "p3: the unpinned fixture site was not flagged (scan exit $code): $out"
  fi
  rm -rf "$tmp"
}

# --- p4: the prompt-eval exemption is scoped to that one file -----------------
p4() {
  local tmp out code
  tmp=$(mktemp -d) || {
    fail "p4: mktemp failed"
    return
  }
  printf '%s\n' '#!/bin/sh' 'x --print --output-format json --bare' >"$tmp/prompt-eval.sh"
  code=0
  out=$(scan_p_family "$tmp") || code=$?
  if [ "$code" -eq 0 ] && ! printf '%s\n' "$out" | grep -q '^site: '; then
    pass "p4: the documented prompt-eval exemption is honored and not inventoried (REQ-A1.5)"
  else
    fail "p4: prompt-eval.sh exemption mishandled (scan exit $code): $out"
  fi
  rm -rf "$tmp"
}

c1
c2
c3
c4
c5
c6
c7
c8
c9
p1
p2
p3
p4

if [ "$failures" -ne 0 ]; then
  echo "test-dispatch-launch-pin: $failures failure(s)" >&2
  exit 1
fi
echo "ok: test-dispatch-launch-pin"
