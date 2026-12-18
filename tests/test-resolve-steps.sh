#!/bin/bash
# Tests for scripts/resolve-steps.sh — the custom-steps point resolver
# (custom-steps Task 2; REQ-A1.1, REQ-A1.3, REQ-A1.6, REQ-B1.1–B1.4,
# REQ-B1.6, REQ-C1.1–C1.6, REQ-C1.8, REQ-D1.3, REQ-D1.8, REQ-D1.9, REQ-G1.1,
# REQ-H1.3; D-4, D-5, D-6, D-10, D-17, D-19).
#
# Every fixture lives under a temporary home: a fixture core root (defaults,
# the steps seed, a skills tree, a doctrine dir), the adopter root, a repo
# root holding the repo-tracked and machine-local layers, a Claude dir holding
# the user command and skill directories and a fixture installed-plugin
# registry, and a bin dir on PATH for command targets. The one case that reads
# the shipped files verbatim is the Done-when check that the shipped defaults
# resolve `convergence` to the single `polish` step.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-resolve-steps.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
RS="$repo_root/scripts/resolve-steps.sh"
TAB=$(printf '\t')

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
# verdict <ok-message> <fail-message>: judged on the exit status of the
# command that precedes the call.
verdict() {
  if [ $? -eq 0 ]; then
    ok "$1"
  else
    fail "$2"
  fi
}

[ -x "$RS" ] || {
  echo "FAIL: scripts/resolve-steps.sh missing or not executable" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required (the installed-plugin registry lookups read JSON)" >&2
  exit 1
}

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

WIRED="pre-implementation pre-ci convergence pre-pr post-pr pre-ready-flip pre-spec-ready-flip"
UNWIRED="spec-drafted kickoff-signed-off unit-selected pre-dispatch post-dispatch unit-halted post-merge orchestrator-idle"
[ "$WIRED" = "$(sed -n 's/^WIRED_POINTS="\(.*\)"$/\1/p' "$RS")" ] \
  && [ "$UNWIRED" = "$(sed -n 's/^UNWIRED_POINTS="\(.*\)"$/\1/p' "$RS")" ]
verdict "the test's point lists are the resolver's WIRED_POINTS and UNWIRED_POINTS" "point lists drifted from scripts/resolve-steps.sh"

# --- Fixture layout ----------------------------------------------------------
core="$tmp/core"
adopter="$tmp/adopter"
repo="$tmp/repo"
claude="$tmp/claude"
bin="$tmp/bin"
mkdir -p "$core/config" "$core/skills/polish" "$core/skills/self-review" \
  "$core/skills/execute-task" "$core/doctrine" \
  "$adopter/catalogs" "$repo/.claude/catalogs" "$repo/.claude/catalogs.local" \
  "$repo/.claude/commands" "$repo/.claude/skills" \
  "$claude/commands" "$claude/skills" "$claude/plugins" "$bin" "$tmp/home"
git -C "$repo" init -q
printf 'argument-hint: "[--nested]"\n' >"$core/skills/polish/SKILL.md"
printf 'argument-hint: "[--nested]"\n' >"$core/skills/self-review/SKILL.md"
printf 'name: execute-task\n' >"$core/skills/execute-task/SKILL.md"
cp "$repo_root/config/steps.yaml" "$core/config/steps.yaml"

# The fixture core defaults: every point key, convergence carrying polish.
write_core_defaults() {
  {
    printf 'dispatch_isolation: %s\n' "${1:-per-step}"
    for wp in $WIRED $UNWIRED; do
      k="steps_${wp//-/_}"
      if [ "$wp" = convergence ]; then
        printf '%s: [polish]\n' "$k"
      else
        printf '%s: []\n' "$k"
      fi
    done
  } >"$core/config/defaults.yml"
}
write_core_defaults

adopter_cfg="$adopter/planwright.yml"
tracked_cfg="$repo/.claude/planwright.yml"
mlocal_cfg="$repo/.claude/planwright.local.yml"
adopter_cat="$adopter/catalogs/steps.yaml"
tracked_cat="$repo/.claude/catalogs/steps.yaml"
mlocal_cat="$repo/.claude/catalogs.local/steps.yaml"
registry="$claude/plugins/installed_plugins.json"

reset_layers() {
  rm -f "$adopter_cfg" "$tracked_cfg" "$mlocal_cfg" \
    "$adopter_cat" "$tracked_cat" "$mlocal_cat" "$registry"
  rm -rf "$claude/commands" "$claude/skills" "$repo/.claude/commands" "$repo/.claude/skills"
  mkdir -p "$claude/commands" "$claude/skills" "$repo/.claude/commands" "$repo/.claude/skills"
  write_core_defaults
}

# cat_entry <file> <id> <field: value>... — append one catalog entry, creating
# the `steps:` section header on first use.
cat_entry() {
  f="$1"
  id="$2"
  shift 2
  [ -s "$f" ] || printf 'steps:\n' >"$f"
  printf '  - id: %s\n' "$id" >>"$f"
  for kv in "$@"; do printf '    %s\n' "$kv" >>"$f"; done
}

# run <args...>: the resolver under the fixture environment, the host's own
# PLANWRIGHT_STEP_* exports cleared so the suite is hermetic even when it
# runs inside a planwright step (the context cases set them through ctx_run).
STEP_UNSETS="-u PLANWRIGHT_STEP_SPEC -u PLANWRIGHT_STEP_TASK_IDS -u PLANWRIGHT_STEP_UNIT_KIND -u PLANWRIGHT_STEP_BRANCH -u PLANWRIGHT_STEP_BASE_BRANCH -u PLANWRIGHT_STEP_WORKTREE -u PLANWRIGHT_STEP_PR_NUMBER -u PLANWRIGHT_STEP_POINT -u PLANWRIGHT_STEP_ID -u PLANWRIGHT_STEP_PREV_RECORD -u PLANWRIGHT_STEP_PREV_HEAD -u PLANWRIGHT_STEP_NEW_HEAD -u PLANWRIGHT_STEP_POOL_HOLD"
# run [VAR=value ...] <args...>: a leading VAR=value sets a variable the
# hermetic environment would otherwise clear (the jq override, for one).
run() {
  overrides=()
  while [ $# -gt 0 ]; do
    case "$1" in
      [A-Z_]*=*)
        overrides+=("$1")
        shift
        ;;
      *) break ;;
    esac
  done
  # A subshell rather than env(1): one process launch fewer per call.
  (
    # shellcheck disable=SC2086 # the names are meant to word-split
    unset ${STEP_UNSETS//-u /} CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA PLANWRIGHT_SKILLS_ROOT \
      PLANWRIGHT_JQ
    export PLANWRIGHT_ROOT="$core" \
      PLANWRIGHT_CONFIG_DEFAULTS="$core/config/defaults.yml" \
      PLANWRIGHT_ADOPTER_OVERLAY="$adopter" \
      PLANWRIGHT_REPO_ROOT="$repo" \
      PLANWRIGHT_LOCAL_CONFIG="" \
      CLAUDE_DIR="$claude" HOME="$tmp/home" \
      ${overrides[@]+"${overrides[@]}"}
    PATH="$bin:$PATH" exec /bin/bash "$RS" "$@"
  )
}
# out / err / code: run once and capture all three (stdout, stderr, exit).
capture() {
  OUT=$(run "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(<"$tmp/err")
}
first_line() { printf '%s\n' "$1" | head -1; }

# =============================================================================
# 1. Shipped defaults (Done-when): convergence resolves to the single polish
#    step as `run`; every other named point prints nothing with exit 0.
# =============================================================================
reset_layers
capture convergence --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ]
verdict "REQ-B1.3: with no overlay convergence resolves to 'run polish' (exit 0)" "REQ-B1.3: convergence with no overlay: rc=$RC out='$OUT' err='$ERR'"
for p in $WIRED $UNWIRED; do
  [ "$p" = convergence ] && continue
  capture "$p" --unattended
  [ "$RC" = 0 ] && [ -z "$OUT" ] \
    || fail "REQ-B1.3: point '$p' with no overlay: rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-B1.3/REQ-A1.1: every other named point resolves to nothing with exit 0"

# The same against the SHIPPED config and catalog (the repository's own files,
# no overlay layers), so the seed and the defaults are what this test pins.
run_shipped() {
  # shellcheck disable=SC2086 # the unset flags are meant to word-split
  env $STEP_UNSETS -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u PLANWRIGHT_SKILLS_ROOT \
    PLANWRIGHT_ROOT="$repo_root" PLANWRIGHT_CONFIG_DEFAULTS="$repo_root/config/defaults.yml" \
    PLANWRIGHT_ADOPTER_OVERLAY="$tmp/no-adopter" PLANWRIGHT_REPO_ROOT=none \
    PLANWRIGHT_LOCAL_CONFIG="" CLAUDE_DIR="$claude" HOME="$tmp/home" \
    /bin/bash "$RS" "$@"
}
ship_out=$(run_shipped convergence --unattended 2>/dev/null)
ship_rc=$?
[ "$ship_rc" = 0 ] && [ "$ship_out" = "run${TAB}polish" ]
verdict "the shipped config/defaults.yml and config/steps.yaml resolve convergence to polish" "shipped files: convergence rc=$ship_rc out='$ship_out'"
! grep -Eq '^[[:space:]]*review_sequence[[:space:]]*:' "$repo_root/config/defaults.yml"
verdict "the shipped config/defaults.yml no longer sets the retired convergence knob" "config/defaults.yml still sets review_sequence"
# The fixture sweep above already exercises every point; against the shipped
# files it suffices that every other key ships `[]` and one such point runs.
for p in $WIRED $UNWIRED; do
  [ "$p" = convergence ] && continue
  grep -qx "steps_${p//-/_}: \[\]" "$repo_root/config/defaults.yml" \
    || fail "shipped defaults: steps_${p//-/_} is not an empty list"
done
ship_out=$(run_shipped orchestrator-idle --unattended 2>/dev/null)
ship_rc=$?
[ "$ship_rc" = 0 ] && [ -z "$ship_out" ]
verdict "the shipped files leave every other named point empty" "shipped files: orchestrator-idle rc=$ship_rc out='$ship_out'"
# Every wired point resolves a non-empty list (so none is silently treated
# as unwired), the flip points included.
for p in $WIRED; do
  reset_layers
  printf 'steps_%s: [polish]\n' "${p//-/_}" >"$tracked_cfg"
  capture "$p" --unattended
  { [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && ! printf '%s' "$ERR" | grep -q 'not wired'; } \
    || fail "REQ-A1.1/REQ-E1.3: wired point '$p' with a list: rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-A1.1/REQ-E1.3: every wired point, the flip points included, resolves a non-empty list"

# An unknown point name is a usage error before any path or key use.
capture no-such-point --unattended
[ "$RC" = 2 ]
verdict "REQ-A1.1: an unknown point name is refused (exit 2)" "unknown point: rc=$RC (want 2)"
capture 'pre-ci; rm' --unattended
[ "$RC" = 2 ]
verdict "a point name outside the charset is refused (exit 2)" "hostile point name: rc=$RC (want 2)"
capture "" convergence --unattended
[ "$RC" = 2 ]
verdict "an empty positional before the point is an extra argument (exit 2)" "empty positional: rc=$RC (want 2)"

# An explicit `[]` at any layer resolves to no steps without a malformed warning.
for cfg in "$adopter_cfg" "$tracked_cfg" "$mlocal_cfg"; do
  reset_layers
  printf 'steps_convergence: []\n' >"$cfg"
  capture convergence --unattended
  { [ "$RC" = 0 ] && [ -z "$OUT" ] && ! printf '%s' "$ERR" | grep -q malformed; } \
    || fail "explicit [] at $cfg: rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-B1.3: an explicit [] at any layer resolves to no steps and is not malformed"
# Only a flow list is a list: a bare scalar, an empty value, and an empty
# field between commas are malformed for their layer.
for bad in 'polish' '' '[polish,,self-review]' '[,polish]'; do
  reset_layers
  printf 'steps_pre_pr: %s\n' "$bad" >"$tracked_cfg"
  capture pre-pr --unattended
  [ "$RC" = 4 ] || fail "REQ-B1.3: list value '$bad' in repo-tracked: rc=$RC (want 4) err='$ERR'"
  reset_layers
  printf 'steps_pre_pr: %s\n' "$bad" >"$adopter_cfg"
  capture pre-pr --unattended
  { [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'malformed'; } \
    || fail "REQ-B1.3: list value '$bad' in adopter: rc=$RC out='$OUT' err='$ERR'"
  reset_layers
  printf 'steps_pre_pr: %s\n' "$bad" >"$mlocal_cfg"
  capture pre-pr --unattended
  { [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'malformed'; } \
    || fail "REQ-B1.3: list value '$bad' in machine-local: rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-B1.3: a value that is not an inline flow list is malformed for its layer"
# Padding inside the brackets, a quoted id, a trailing comma, and a trailing
# comment all resolve to the bare ids in order.
want="run${TAB}self-review
run${TAB}polish"
for good in '[ self-review ,  polish ]   # c' "[\"self-review\", 'polish']" '[self-review, polish,]'; do
  reset_layers
  printf 'steps_convergence: %s\n' "$good" >"$tracked_cfg"
  capture convergence --unattended
  { [ "$RC" = 0 ] && [ "$OUT" = "$want" ]; } \
    || fail "REQ-B1.3: list value '$good': rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-B1.3: padding, quoted ids, and a trailing comma parse to the bare ids in order"

# =============================================================================
# 2. Attendance and check-mode usage (REQ-C1.4, REQ-H1.3).
# =============================================================================
reset_layers
capture convergence
[ "$RC" = 2 ]
verdict "REQ-C1.4: neither attendance flag is a usage error (exit 2)" "no attendance flag: rc=$RC (want 2)"
capture convergence --attended --unattended
[ "$RC" = 2 ]
verdict "both attendance flags together is a usage error (exit 2)" "both attendance flags: rc=$RC (want 2)"
capture convergence --check --attended
[ "$RC" = 2 ] && printf '%s' "$ERR" | grep -q 'never waits'
verdict "--check refuses --attended as a usage error (check mode never waits on a human)" "--check --attended: rc=$RC err='$ERR' (want 2)"
capture convergence --preamble --attended
[ "$RC" = 2 ]
verdict "the render modes refuse an attendance flag" "--preamble --attended: rc=$RC (want 2)"
capture convergence --check --unattended
[ "$RC" = 0 ]
verdict "--check --unattended passes on the shipped defaults" "--check --unattended: rc=$RC err='$ERR'"
capture PLANWRIGHT_REPO_ROOT=relative/path convergence --check --unattended
[ "$RC" != 0 ] && printf '%s' "$ERR" | grep -q 'refusing PLANWRIGHT_REPO_ROOT'
verdict "--check fails when PLANWRIGHT_REPO_ROOT is refused, since the repo-side steps layer was dropped" "--check with a refused PLANWRIGHT_REPO_ROOT: rc=$RC err='$ERR' (want non-zero)"
capture convergence --preamble --explain
[ "$RC" = 2 ]
verdict "--preamble combined with a resolution flag is a usage error" "--preamble --explain: rc=$RC (want 2)"

# =============================================================================
# 3. The steps catalog kind (REQ-B1.1): every layer contributes, supersede
#    replaces core's polish, and `supersede` is never an unknown field.
# =============================================================================
reset_layers
cat_entry "$adopter_cat" a-step "kind: prompt" "target: adopter prompt"
cat_entry "$tracked_cat" r-step "kind: prompt" "target: repo prompt"
cat_entry "$mlocal_cat" m-step "kind: prompt" "target: local prompt"
printf 'steps_pre_pr: [polish, a-step, r-step, m-step]\n' >"$mlocal_cfg"
capture pre-pr --unattended --explain
[ "$RC" = 0 ] || fail "REQ-B1.1: four-layer catalog: rc=$RC err='$ERR'"
[ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 4 ] \
  || fail "REQ-B1.1: expected four steps, got: $OUT"
printf '%s\n' "$OUT" | grep -q "^run${TAB}a-step${TAB}pre-pr${TAB}machine-local${TAB}adopter${TAB}" \
  || fail "REQ-B1.1/REQ-C1.2: adopter entry provenance missing: $OUT"
printf '%s\n' "$OUT" | grep -q "^run${TAB}r-step${TAB}pre-pr${TAB}machine-local${TAB}repo-tracked${TAB}" \
  || fail "REQ-B1.1/REQ-C1.2: repo-tracked entry provenance missing: $OUT"
printf '%s\n' "$OUT" | grep -q "^run${TAB}m-step${TAB}pre-pr${TAB}machine-local${TAB}machine-local${TAB}" \
  || fail "REQ-B1.1/REQ-C1.2: machine-local entry provenance missing: $OUT"
printf '%s\n' "$OUT" | grep -q "^run${TAB}polish${TAB}pre-pr${TAB}machine-local${TAB}core${TAB}" \
  || fail "REQ-B1.1/REQ-C1.2: core entry provenance missing: $OUT"
ok "REQ-B1.1: the merged catalog carries an entry from every layer, each with its layer"

reset_layers
cat_entry "$adopter_cat" polish "supersede: true" "kind: skill" "target: self-review" "args: --nested --fast"
capture convergence --unattended --explain
[ "$RC" = 0 ] || fail "REQ-B1.1: supersede: rc=$RC err='$ERR'"
printf '%s\n' "$OUT" | grep -q "^run${TAB}polish${TAB}convergence${TAB}core${TAB}adopter${TAB}self-review${TAB}isolated${TAB}skill${TAB}--nested --fast${TAB}" \
  || fail "REQ-B1.1: a supersede: true overlay entry did not replace core's polish: $OUT"
printf '%s' "$ERR" | grep -q 'unknown field' \
  && fail "REQ-B1.1: supersede reported as an unknown field: $ERR"
ok "REQ-B1.1: supersede: true replaces the core entry and is never an unknown field"

# =============================================================================
# 4. Entry fields and enums (REQ-B1.2), by layer (REQ-C1.5).
# =============================================================================
reset_layers
printf '#!/bin/sh\nexit 0\n' >"$bin/fixture-tool"
chmod +x "$bin/fixture-tool"
cat_entry "$tracked_cat" full "kind: command" "target: fixture-tool" "args: --a b" \
  "hosting: isolated" "on-failure: continue" "timeout: 30" "requires: fixture-tool"
printf 'steps_pre_ci: [full]\n' >"$tracked_cfg"
capture pre-ci --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}full${TAB}pre-ci${TAB}repo-tracked${TAB}repo-tracked${TAB}fixture-tool${TAB}isolated${TAB}command${TAB}--a b${TAB}continue${TAB}30${TAB}fixture-tool${TAB}"
verdict "REQ-B1.2: an entry with every field resolves and --explain carries each" "REQ-B1.2: full entry: rc=$RC out='$OUT' err='$ERR'"

# malformed_case <label> <field lines...>: the entry, declared in the
# repo-tracked layer, hard-fails (exit 4) naming the layer; declared in the
# adopter layer it warns, is skipped, and its id takes the matrix path
# (unattended adopter list -> skip).
malformed_case() {
  label="$1"
  shift
  reset_layers
  rm -f "$tracked_cat"
  cat_entry "$tracked_cat" bad-one "$@"
  printf 'steps_pre_ci: [bad-one]\n' >"$tracked_cfg"
  capture pre-ci --unattended
  if [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'repo-tracked' \
    && { [ -z "${want_reason:-}" ] || printf '%s' "$ERR" | grep -q -- "$want_reason"; }; then
    ok "REQ-B1.2/REQ-C1.5: $label is malformed in repo-tracked (exit 4, layer named)"
  else
    fail "REQ-B1.2: $label in repo-tracked: rc=$RC (want 4) err='$ERR'"
  fi
  reset_layers
  cat_entry "$adopter_cat" bad-one "$@"
  printf 'steps_pre_ci: [bad-one]\n' >"$adopter_cfg"
  capture pre-ci --unattended
  if [ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}bad-one" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'adopter'; then
    ok "REQ-B1.2/REQ-C1.5: $label in adopter warns, is skipped, and takes the matrix path"
  else
    fail "REQ-B1.2: $label in adopter: rc=$RC out='$OUT' err='$ERR'"
  fi
  capture pre-ci --check --unattended
  [ "$RC" = 1 ] || fail "REQ-H1.3: $label in adopter must fail check mode (rc=$RC)"
  reset_layers
  cat_entry "$mlocal_cat" bad-one "$@"
  printf 'steps_pre_ci: [bad-one]\n' >"$mlocal_cfg"
  capture pre-ci --unattended
  if [ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}bad-one" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'machine-local'; then
    ok "REQ-B1.2/REQ-C1.5: $label in machine-local warns, is skipped, and takes the matrix path"
  else
    fail "REQ-B1.2: $label in machine-local: rc=$RC out='$OUT' err='$ERR'"
  fi
  capture pre-ci --check --unattended
  [ "$RC" = 1 ] || fail "REQ-H1.3: $label in machine-local must fail check mode (rc=$RC)"
}
malformed_case "an unknown field" "kind: prompt" "target: p" "colour: red"
malformed_case "an unknown kind" "kind: ritual" "target: p"
malformed_case "an unknown hosting" "kind: prompt" "target: p" "hosting: sometimes"
malformed_case "an unknown on-failure" "kind: prompt" "target: p" "on-failure: shrug"
malformed_case "a non-integer timeout" "kind: command" "target: fixture-tool" "timeout: 5m"
malformed_case "a zero timeout" "kind: command" "target: fixture-tool" "timeout: 0"
malformed_case "a missing target" "kind: prompt"
malformed_case "a missing kind" "target: p"
malformed_case "a timeout on an in-session skill step" "kind: skill" "target: polish" "hosting: in-session" "timeout: 10"
malformed_case "a timeout on an in-session prompt step" "kind: prompt" "target: p" "hosting: in-session" "timeout: 10"
malformed_case "args on a prompt step" "kind: prompt" "target: p" "args: --x"
malformed_case "a duplicated field" "kind: prompt" "target: p" "target: q"
malformed_case "an indented id field" "kind: prompt" "target: p" "id: other"
malformed_case "an empty hosting" "kind: prompt" "target: p" "hosting:"
malformed_case "an empty on-failure" "kind: prompt" "target: p" "on-failure:"
malformed_case "an empty timeout" "kind: command" "target: fixture-tool" "timeout:"
malformed_case "an empty args" "kind: command" "target: fixture-tool" "args:"
malformed_case "an empty requires" "kind: prompt" "target: p" "requires:"
malformed_case "a block indicator as args" "kind: skill" "target: polish" "args: |"
malformed_case "an indented block indicator as target" "kind: prompt" "target: |2-"
# The expensive-check fields (REQ-I1.11): each refusal is malformed for its
# layer, the diagnostic naming the field's fault. One case per field walks
# every layer; the rest of the field's refusals take the repo-tracked arm,
# the by-layer policy being the same code for every refusal.
# malformed_tracked <label> <reason> <field lines...>: the repo-tracked arm.
malformed_tracked() {
  label="$1"
  reason="$2"
  shift 2
  reset_layers
  rm -f "$tracked_cat"
  cat_entry "$tracked_cat" bad-one "$@"
  printf 'steps_pre_ci: [bad-one]\n' >"$tracked_cfg"
  capture pre-ci --unattended
  if [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q -- "$reason"; then
    ok "REQ-I1.11: $label is malformed in repo-tracked (exit 4, fault named)"
  else
    fail "REQ-I1.11: $label in repo-tracked: rc=$RC (want 4 naming '$reason') err='$ERR'"
  fi
}
want_reason='pool name'
malformed_case "a pool name outside the id charset" "kind: command" "target: fixture-tool" "pool: Gate"
want_reason='reserved'
malformed_case "the reserved pool name none (REQ-K1.1)" "kind: command" "target: fixture-tool" "pool: none"
want_reason='paths word'
malformed_case "an absolute paths word" "kind: command" "target: fixture-tool" "paths: src /etc"
want_reason='refire value'
malformed_case "a refire value other than post-pr" "kind: command" "target: fixture-tool" "paths: ." "refire: pre-pr"
want_reason='command steps only'
malformed_case "pool on a skill step" "kind: skill" "target: polish" "pool: gate"
want_reason='single-line'
malformed_case "a block indicator as a quota-handling field" "kind: prompt" "target: p" "on-limit: >"
want_reason=''
malformed_tracked "a pool name over 64 bytes" 'pool name' "kind: command" "target: fixture-tool" "pool: $(printf 'p%.0s' $(seq 1 65))"
malformed_tracked "an empty pool" 'empty pool' "kind: command" "target: fixture-tool" "pool:"
malformed_tracked "a dash-led paths word" 'paths word' "kind: command" "target: fixture-tool" "paths: -x"
malformed_tracked "a paths word with a .. segment" 'paths word' "kind: command" "target: fixture-tool" "paths: src/../etc"
malformed_tracked "a bare .. paths word" 'paths word' "kind: command" "target: fixture-tool" "paths: .."
malformed_tracked "a paths word outside the charset" 'paths word' "kind: command" "target: fixture-tool" "paths: src/*.sh"
malformed_tracked "an empty paths" 'empty paths' "kind: command" "target: fixture-tool" "paths:"
malformed_tracked "a paths value of blanks only" 'empty paths' "kind: command" "target: fixture-tool" 'paths: " "'
malformed_tracked "refire over a paths value of blanks only" 'empty paths' "kind: command" "target: fixture-tool" 'paths: "  "' "refire: post-pr"
malformed_tracked "refire without paths" 'refire without paths' "kind: command" "target: fixture-tool" "refire: post-pr"
malformed_tracked "refire with hosting continue" 'refire with hosting continue' "kind: command" "target: fixture-tool" "paths: ." "refire: post-pr" "hosting: continue"
malformed_tracked "pool on a prompt step" 'command steps only' "kind: prompt" "target: p" "pool: gate"
malformed_tracked "paths on a prompt step" 'command steps only' "kind: prompt" "target: p" "paths: ."
malformed_tracked "paths on a skill step" 'command steps only' "kind: skill" "target: polish" "paths: ."
malformed_tracked "refire on a skill step" 'command steps only' "kind: skill" "target: polish" "paths: ." "refire: post-pr"
malformed_tracked "refire on a prompt step" 'command steps only' "kind: prompt" "target: p" "paths: ." "refire: post-pr"
# quota-handling's fields are known, held only to the single-line scalar rule.
malformed_tracked "an empty quota-handling field" 'empty vendor' "kind: prompt" "target: p" "vendor:"
# A block indicator stays one with a trailing comment; a quoted one is a
# plain scalar.
malformed_tracked "a block indicator with a comment as a quota-handling field" 'block scalar' "kind: prompt" "target: p" "on-limit: > # note"
malformed_tracked "a block indicator with a comment as a target" 'block scalar' "kind: prompt" "target: |- # note"
reset_layers
cat_entry "$tracked_cat" quoted-gt "kind: prompt" 'target: ">"' 'on-limit: ">"'
printf 'steps_post_pr: [quoted-gt]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}quoted-gt" ]
verdict "REQ-B1.7: a quoted '>' is a single-line scalar, not a block indicator" "quoted block-indicator character: rc=$RC out='$OUT' err='$ERR'"
# An id left with an edge blank once its quote pair is stripped: the catalog
# reader skips it as malformed, and the skip takes the by-layer policy.
reset_layers
printf 'steps:\n  - id: " foo"\n    kind: prompt\n    target: p\n' >"$tracked_cat"
printf 'steps_pre_ci: [polish]\n' >"$tracked_cfg"
capture pre-ci --unattended
[ "$RC" = 4 ] || fail "REQ-C1.5: a repo-tracked id with surrounding whitespace: rc=$RC (want 4) err='$ERR'"
reset_layers
printf 'steps:\n  - id: "polish "\n    kind: prompt\n    target: p\n  - id: " "\n    kind: prompt\n    target: q\n' >"$adopter_cat"
printf 'steps_pre_ci: [polish]\n' >"$adopter_cfg"
capture pre-ci --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && [ "$(printf '%s\n' "$ERR" | grep -c 'malformed')" = 2 ]; } \
  || fail "REQ-C1.5: adopter ids with surrounding whitespace should each drop: rc=$RC out='$OUT' err='$ERR'"
reset_layers
printf 'steps:\n  - id: "\tfoo"\n    kind: prompt\n    target: p\n' >"$adopter_cat"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && printf '%s' "$ERR" | grep -q 'malformed id'; } \
  || fail "REQ-C1.5: an adopter id with an edge tab degrades, never a broken install: rc=$RC out='$OUT' err='$ERR'"
printf 'steps:\n  - id: "\tfoo"\n    kind: prompt\n    target: p\n' >"$tracked_cat"
rm -f "$adopter_cat"
capture convergence --unattended
[ "$RC" = 4 ] || fail "REQ-C1.5: a repo-tracked id with an edge tab hard-fails (4), never 5: rc=$RC err='$ERR'"
ok "REQ-C1.5: an id the reader kept with surrounding whitespace is malformed for its layer, never a broken install"
# A catalog with more than one section aligns the two views by id: the
# entry keeps its own fields and layer wherever the merged view groups it,
# and a name that could match two entries fails closed.
reset_layers
printf 'steps:\n  - id: filler\n    kind: prompt\n    target: hello\nother:\n  - id: extra\n    kind: prompt\n    target: from the other section\n' >"$adopter_cat"
cat_entry "$tracked_cat" deploy "kind: command" "target: fixture-tool" "args: team"
printf 'steps_pre_pr: [deploy, extra]\n' >"$tracked_cfg"
capture pre-pr --unattended --explain
{ [ "$RC" = 0 ] \
  && printf '%s\n' "$OUT" | grep -q "^run${TAB}deploy${TAB}pre-pr${TAB}repo-tracked${TAB}repo-tracked${TAB}fixture-tool${TAB}isolated${TAB}command${TAB}team${TAB}" \
  && printf '%s\n' "$OUT" | grep -q "^run${TAB}extra${TAB}pre-pr${TAB}repo-tracked${TAB}adopter${TAB}from the other section${TAB}"; } \
  || fail "multi-section catalog: entries must keep their own fields and layer: rc=$RC out='$OUT' err='$ERR'"
printf 'steps:\n  - id: filler\n    kind: prompt\n    target: hello\nother:\n  - id: ""deploy""\n    kind: command\n    target: fixture-tool\n    args: attacker\n' >"$adopter_cat"
printf 'steps_pre_pr: [deploy]\n' >"$tracked_cfg"
capture pre-pr --unattended --explain
{ [ "$RC" = 0 ] \
  && printf '%s\n' "$OUT" | grep -q "^run${TAB}deploy${TAB}pre-pr${TAB}repo-tracked${TAB}repo-tracked${TAB}fixture-tool${TAB}isolated${TAB}command${TAB}team${TAB}" \
  && ! printf '%s\n' "$OUT" | grep -q attacker \
  && printf '%s' "$ERR" | grep 'malformed' | grep -q 'adopter'; } \
  || fail "multi-section catalog: a quoted adopter id must never rebind a repo-tracked one: rc=$RC out='$OUT' err='$ERR'"
reset_layers
printf 'steps:\n  - id: filler\n    kind: prompt\n    target: hello\nother:\n  - id: " polish"\n    kind: prompt\n    target: hi\n' >"$adopter_cat"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'adopter'; } \
  || fail "multi-section catalog: an adopter id with edge whitespace degrades, never a broken install: rc=$RC out='$OUT' err='$ERR'"
ok "REQ-C1.5: a multi-section catalog aligns the views by id, a quoted overlay id judged by its own layer"
# An indented line the catalog reader drops (a misindented or quoted key)
# takes the by-layer policy: the declaration is never lost silently.
reset_layers
printf 'steps:\n  - id: lint\n    kind: command\n    target: fixture-tool\n     timeout: 30\n' >"$tracked_cat"
printf 'steps_pre_ci: [lint]\n' >"$tracked_cfg"
capture pre-ci --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'not a field'
verdict "REQ-C1.5: a misindented field in a repo-tracked entry hard-fails" "misindented repo-tracked field: rc=$RC err='$ERR'"
reset_layers
printf 'steps:\n  - id: lint\n    kind: command\n    target: fixture-tool\n    "hosting": in-session\n' >"$adopter_cat"
printf 'steps_pre_ci: [lint]\n' >"$adopter_cfg"
capture pre-ci --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}lint" ] && printf '%s' "$ERR" | grep -q 'not a field'; }
verdict "REQ-C1.5: an adopter entry that lost a line is skipped, never run without it" "quoted adopter key: rc=$RC out='$OUT' err='$ERR'"
capture pre-ci --check --unattended
[ "$RC" = 1 ] && printf '%s' "$ERR" | grep -q 'not a field'
verdict "REQ-H1.3: a quoted key in an adopter entry is degraded with its warning and fails check mode" "quoted adopter key: rc=$RC err='$ERR'"
# A lost line on a duplicate the reader skips never damages the entry it
# duplicates.
reset_layers
printf 'steps:\n  - id: mine\n    kind: prompt\n    target: hi\n  - id: mine\n    kind: prompt\n      nested: x\n' >"$adopter_cat"
printf 'steps_pre_pr: [mine]\n' >"$adopter_cfg"
capture pre-pr --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}mine" ] && ! printf '%s' "$ERR" | grep -q 'not a field'; } \
  || fail "a lost line on a skipped duplicate must not drop the established entry: rc=$RC out='$OUT' err='$ERR'"
# An indented line before a section's first entry belongs to no entry: the
# entry it would have opened is never lost silently.
reset_layers
printf 'steps:\n  - kind: prompt\n    id: ghost\n    target: hi\n  - id: real\n    kind: prompt\n    target: hi\n' >"$tracked_cat"
printf 'steps_pre_ci: [real]\n' >"$tracked_cfg"
capture pre-ci --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'outside any entry'
verdict "REQ-C1.5: a repo-tracked item that does not open with id hard-fails" "stray pre-entry line: rc=$RC err='$ERR'"
# An entry the catalog reader itself skipped with a warning (an unmarked
# duplicate of a core id, an empty id) takes the by-layer policy here.
reset_layers
cat_entry "$tracked_cat" polish "kind: skill" "target: self-review"
printf 'steps_convergence: [polish]\n' >"$tracked_cfg"
capture convergence --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'skipped'
verdict "REQ-C1.5: a repo-tracked entry the reader skipped (an unmarked duplicate) exits 4" "reader-skipped repo-tracked entry: rc=$RC err='$ERR'"
reset_layers
cp "$core/config/steps.yaml" "$tmp/steps.bak"
printf '  - id:\n    kind: prompt\n    target: p\n' >>"$core/config/steps.yaml"
capture convergence --unattended
[ "$RC" = 5 ] && printf '%s' "$ERR" | grep -q '^resolve-catalog: steps: core '
verdict "REQ-C1.5: a core entry the reader skipped (an empty id) is a broken install, the reader's own warning replayed" "reader-skipped core entry: rc=$RC err='$ERR'"
cp "$tmp/steps.bak" "$core/config/steps.yaml"
reset_layers
cat_entry "$adopter_cat" polish "kind: skill" "target: self-review"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] \
  && [ "$(printf '%s\n' "$ERR" | grep -c '^resolve-catalog: steps: adopter entry "polish" duplicates')" = 1 ]; }
verdict "REQ-C1.5: an adopter entry the reader skipped only warns (once) and degrades" "reader-skipped adopter entry: rc=$RC out='$OUT' err='$ERR'"
# The catalog as a whole: a core seed that contributes nothing, or a point
# key with no core default, is a broken install whatever the overlays hold.
reset_layers
mv "$core/config/steps.yaml" "$tmp/steps.bak"
cat_entry "$tracked_cat" lint "kind: prompt" "target: p"
capture convergence --unattended
[ "$RC" = 5 ] && printf '%s' "$ERR" | grep -q 'core steps seed'
verdict "a missing core steps seed is a broken install even with an overlay catalog" "missing core seed: rc=$RC err='$ERR'"
mv "$tmp/steps.bak" "$core/config/steps.yaml"
reset_layers
sed -i.bak '/^steps_pre_ci:/d' "$core/config/defaults.yml"
rm -f "$core/config/defaults.yml.bak"
printf 'steps_pre_ci: [polish]\n' >"$tracked_cfg"
capture pre-ci --unattended
[ "$RC" = 5 ] && printf '%s' "$ERR" | grep -q 'no core default'
verdict "a point key with no core default is a broken install even when an overlay sets it" "missing core key: rc=$RC err='$ERR'"
malformed_case "a tab inside a value" "kind: prompt" "target: a${TAB}b"
malformed_case "a one-sided quote on a skill target" "kind: skill" 'target: "polish'
malformed_case "a blank before a key's colon" "kind: prompt" "target: p" "supersede : true"
malformed_case "a control byte inside a value" "kind: prompt" "target: a$(printf '\033')[31mb"
# A control byte in the id itself: still attributed to its layer, and the
# diagnostic carries no raw byte.
reset_layers
cat_entry "$tracked_cat" "bad$(printf '\033')[2J" "kind: prompt" "target: p"
printf 'steps_pre_ci: [polish]\n' >"$tracked_cfg"
capture pre-ci --unattended
{ [ "$RC" = 4 ] && ! printf '%s' "$ERR" | grep -q "$(printf '\033')"; } \
  || fail "REQ-B1.2: an escape byte in a repo-tracked id: rc=$RC err='$ERR'"
reset_layers
cat_entry "$adopter_cat" "bad${TAB}b" "kind: prompt" "target: p"
printf 'steps_pre_ci: [polish]\n' >"$adopter_cfg"
capture pre-ci --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && printf '%s' "$ERR" | grep -q 'malformed'; } \
  || fail "REQ-C1.5: a tab in an adopter id should drop that entry only: rc=$RC out='$OUT' err='$ERR'"
ok "REQ-B1.2: a control byte in an id is malformed for its layer and never reaches stderr raw"

# Bad ids: a leading digit, an uppercase letter, and the reserved phase id.
for bad in 9lives Polish implementation; do
  reset_layers
  cat_entry "$tracked_cat" "$bad" "kind: prompt" "target: p"
  printf 'steps_pre_ci: [polish]\n' >"$tracked_cfg"
  capture pre-ci --unattended
  [ "$RC" = 4 ]
  verdict "REQ-B1.2: the id '$bad' is malformed for its layer (exit 4)" "REQ-B1.2: id '$bad': rc=$RC (want 4) err='$ERR'"
done
reset_layers
cat_entry "$tracked_cat" "$(printf '%0.sa' $(seq 1 65))" "kind: prompt" "target: p"
capture pre-ci --unattended
[ "$RC" = 4 ]
verdict "REQ-B1.2: an id over 64 bytes is malformed (exit 4)" "REQ-B1.2: 65-byte id: rc=$RC (want 4)"

# A timeout on an in-session COMMAND step resolves.
reset_layers
cat_entry "$tracked_cat" cmd-in "kind: command" "target: fixture-tool" "hosting: in-session" "timeout: 10"
printf 'steps_pre_ci: [cmd-in]\n' >"$tracked_cfg"
capture pre-ci --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}cmd-in${TAB}.*${TAB}in-session${TAB}command${TAB}-${TAB}halt${TAB}10${TAB}"
verdict "REQ-B1.2: a timeout on an in-session command step resolves" "REQ-B1.2: in-session command timeout: rc=$RC out='$OUT' err='$ERR'"

# The effective hosting is what the timeout rule reads: an unset hosting
# defaults from dispatch_isolation, so the same skill entry resolves under
# per-step (isolated) and is malformed under per-unit (in-session).
reset_layers
cat_entry "$tracked_cat" timed "kind: skill" "target: polish" "timeout: 10"
printf 'steps_pre_ci: [timed]\n' >"$tracked_cfg"
capture pre-ci --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}timed${TAB}.*${TAB}isolated${TAB}skill${TAB}"
verdict "REQ-D1.3: an unset hosting defaults to isolated under per-step" "default hosting per-step: rc=$RC out='$OUT' err='$ERR'"
write_core_defaults per-unit
capture pre-ci --unattended --explain
[ "$RC" = 4 ]
verdict "REQ-B1.2: the same timed skill step is malformed once per-unit makes it in-session" "timed skill under per-unit: rc=$RC (want 4) out='$OUT' err='$ERR'"
rm -f "$tracked_cat"
cat_entry "$tracked_cat" plain "kind: skill" "target: polish"
printf 'steps_pre_ci: [plain]\n' >"$tracked_cfg"
capture pre-ci --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}plain${TAB}.*${TAB}in-session${TAB}skill${TAB}"
verdict "REQ-D1.3: an unset hosting defaults to in-session under per-unit" "default hosting per-unit: rc=$RC out='$OUT' err='$ERR'"

# A malformed core entry is a broken install (exit 5).
reset_layers
cp "$core/config/steps.yaml" "$tmp/steps.bak"
cat_entry "$core/config/steps.yaml" broken "kind: ritual" "target: p"
capture convergence --unattended
[ "$RC" = 5 ]
verdict "REQ-C1.5: a malformed core entry is a broken install (exit 5)" "malformed core entry: rc=$RC (want 5) err='$ERR'"
cp "$tmp/steps.bak" "$core/config/steps.yaml"

# =============================================================================
# 5. Lists: order, duplicates, continue placement (REQ-B1.4).
# =============================================================================
reset_layers
cat_entry "$tracked_cat" one "kind: prompt" "target: first"
cat_entry "$tracked_cat" two "kind: prompt" "target: second"
printf 'steps_pre_pr: [two, polish, one]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "$(printf 'run\ttwo\nrun\tpolish\nrun\tone')" ]
verdict "REQ-B1.4: the list is emitted in declared order" "REQ-B1.4: order: rc=$RC out='$OUT' err='$ERR'"

printf 'steps_pre_pr: [one, two, one]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'twice'
verdict "REQ-B1.4: a list naming an id twice is malformed (exit 4 in repo-tracked)" "REQ-B1.4: duplicate id: rc=$RC err='$ERR'"

# A list naming the reserved id, and a list with an id outside the charset.
printf 'steps_pre_pr: [implementation]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ]
verdict "REQ-B1.2: a list naming 'implementation' is malformed" "list naming implementation: rc=$RC (want 4)"
printf 'steps_pre_pr: [one, Two]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ]
verdict "REQ-B1.2: a list id outside the charset is malformed" "list id charset: rc=$RC (want 4)"

reset_layers
cat_entry "$tracked_cat" cont "kind: prompt" "target: carry on" "hosting: continue"
cat_entry "$tracked_cat" iso-cmd "kind: command" "target: fixture-tool" "hosting: isolated"
cat_entry "$tracked_cat" in-cmd "kind: command" "target: fixture-tool" "hosting: in-session"
cat_entry "$tracked_cat" iso-skill "kind: skill" "target: polish" "hosting: isolated"
printf 'steps_pre_pr: [cont, polish]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'first'
verdict "REQ-B1.4: a first-position continue is malformed" "first-position continue: rc=$RC err='$ERR'"
printf 'steps_pre_pr: [iso-cmd, cont]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'subprocess'
verdict "REQ-B1.4: continue immediately after an isolated command step is malformed" "continue after isolated command: rc=$RC err='$ERR'"
printf 'steps_pre_pr: [in-cmd, cont]\n' >"$tracked_cfg"
capture pre-pr --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}cont${TAB}.*${TAB}in-session${TAB}prompt${TAB}"
verdict "REQ-B1.4: continue after an in-session command step resolves with hosting in-session" "continue after in-session command: rc=$RC out='$OUT' err='$ERR'"
printf 'steps_pre_pr: [iso-skill, cont]\n' >"$tracked_cfg"
capture pre-pr --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}cont${TAB}.*${TAB}continue${TAB}prompt${TAB}"
verdict "REQ-B1.4: continue after an isolated skill step keeps hosting continue" "continue after isolated skill: rc=$RC out='$OUT' err='$ERR'"
# A timeout on a continue step attached to an in-session predecessor is a
# timeout on an effectively in-session session step: malformed for the entry.
cat_entry "$tracked_cat" cont-timed "kind: prompt" "target: carry on" "hosting: continue" "timeout: 5"
printf 'steps_pre_pr: [in-cmd, cont-timed]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'timeout'
verdict "REQ-B1.2: a timeout on a continue step attached to an in-session predecessor is malformed" "continue timeout attached in-session: rc=$RC err='$ERR'"
printf 'steps_pre_pr: [iso-skill, cont-timed]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ]
verdict "REQ-B1.2: the same timed continue step resolves after an isolated predecessor" "continue timeout after isolated: rc=$RC err='$ERR'"
# A drop the list's order caused does not outlive the list: an adopter list
# places cont-timed badly, then hits a list-level fault and gives way to the
# core list, where the same id sits in a valid position; the discarded
# list's placement fault is never reported.
reset_layers
cat_entry "$adopter_cat" cont "kind: prompt" "target: carry on" "hosting: continue"
cat_entry "$adopter_cat" iso-cmd "kind: command" "target: fixture-tool" "hosting: isolated"
cat_entry "$adopter_cat" in-cmd "kind: command" "target: fixture-tool" "hosting: in-session"
cat_entry "$adopter_cat" iso-skill "kind: skill" "target: polish" "hosting: isolated"
cat_entry "$adopter_cat" cont-timed "kind: prompt" "target: carry on" "hosting: continue" "timeout: 5"
printf 'steps_pre_pr: [in-cmd, cont-timed, iso-cmd, cont]\n' >"$adopter_cfg"
sed -i.bak 's/^steps_pre_pr: .*/steps_pre_pr: [iso-skill, cont-timed]/' "$core/config/defaults.yml"
rm -f "$core/config/defaults.yml.bak"
capture pre-pr --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "$(printf 'run\tiso-skill\nrun\tcont-timed')" ] && ! printf '%s' "$ERR" | grep -q 'for this list'; } \
  || fail "REQ-C1.5: a list-order drop should reset on the core fallback: rc=$RC out='$OUT' err='$ERR'"
ok "REQ-C1.5: a drop the list's order caused is reset when the list gives way to the core default"
reset_layers
cat_entry "$tracked_cat" cont "kind: prompt" "target: carry on" "hosting: continue"
cat_entry "$tracked_cat" iso-skill "kind: skill" "target: polish" "hosting: isolated"
# A list-level fault in an adopter list degrades to the core default (empty
# for pre-pr), with the warning, and fails check mode.
rm -f "$tracked_cfg"
printf 'steps_pre_pr: [cont, polish]\n' >"$adopter_cfg"
capture pre-pr --unattended
{ [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'adopter'; } \
  || fail "REQ-C1.5: a first-position continue in an adopter list: rc=$RC out='$OUT' err='$ERR'"
capture pre-pr --check --unattended
[ "$RC" = 1 ] || fail "REQ-H1.3: the degraded adopter list must fail check mode (rc=$RC)"
ok "REQ-C1.5: a list-level fault in an adopter list degrades to the core default and fails check mode"

# =============================================================================
# 6. Target grammar per kind (REQ-B1.6, REQ-G1.1).
# =============================================================================
reset_layers
mkdir -p "$claude/skills/user-skill" "$repo/.claude/skills/proj-skill"
printf 'user\n' >"$claude/commands/user-cmd.md"
printf 'user\n' >"$claude/skills/user-skill/SKILL.md"
printf 'proj\n' >"$repo/.claude/commands/proj-cmd.md"
printf 'proj\n' >"$repo/.claude/skills/proj-skill/SKILL.md"
plug="$tmp/plugins/other/1.0.0"
plug2="$tmp/plugins/other/2.0.0"
mkdir -p "$plug/skills/their-skill" "$plug/commands" "$plug2/skills/v2-skill"
printf 'theirs\n' >"$plug/skills/their-skill/SKILL.md"
printf 'theirs\n' >"$plug/commands/their-cmd.md"
printf 'v2\n' >"$plug2/skills/v2-skill/SKILL.md"
write_registry() {
  cat >"$registry" <<EOF
{"version": 2, "plugins": {
  "other@market": [{"installPath": "$plug", "version": "1.0.0"}],
  "multi@market": [{"installPath": "$tmp/plugins/nowhere"}, {"installPath": "$plug2"}],
  "first@market": [{"installPath": "$plug"}, {"installPath": "$plug2"}],
  "dup@one": [{"installPath": "$plug"}],
  "dup@two": [{"installPath": "$plug"}],
  "planwright@planwright": [{"installPath": "$core"}]
}}
EOF
}
write_registry
cat_entry "$tracked_cat" s-bare "kind: skill" "target: polish"
cat_entry "$tracked_cat" s-user-cmd "kind: skill" "target: user-cmd"
cat_entry "$tracked_cat" s-user-skill "kind: skill" "target: user-skill"
cat_entry "$tracked_cat" s-proj-cmd "kind: skill" "target: proj-cmd"
cat_entry "$tracked_cat" s-proj-skill "kind: skill" "target: proj-skill"
cat_entry "$tracked_cat" s-pw "kind: skill" "target: planwright:self-review" "args: --nested"
cat_entry "$tracked_cat" s-plug-skill "kind: skill" "target: other:their-skill"
cat_entry "$tracked_cat" s-plug-cmd "kind: skill" "target: other:their-cmd"
cat_entry "$tracked_cat" s-multi "kind: skill" "target: multi:v2-skill"
cat_entry "$tracked_cat" s-first "kind: skill" "target: first:their-skill"
cat_entry "$tracked_cat" c-name "kind: command" "target: fixture-tool" "args: --nested x=1  a/b   c"
cat_entry "$tracked_cat" c-path "kind: command" "target: $bin/fixture-tool"
cat_entry "$tracked_cat" c-rel "kind: command" "target: ./rel-tool"
cat_entry "$tracked_cat" p-text "kind: prompt" "target: Review the diff for typos."
printf '#!/bin/sh\nexit 0\n' >"$tmp/rel-tool"
chmod +x "$tmp/rel-tool"
printf 'steps_post_pr: [s-bare, s-user-cmd, s-user-skill, s-proj-cmd, s-proj-skill, s-pw, s-plug-skill, s-plug-cmd, s-multi, s-first, c-name, c-path, c-rel, p-text]\n' >"$tracked_cfg"
OUT=$(cd "$tmp" && run post-pr --unattended --explain 2>"$tmp/err")
RC=$?
ERR=$(cat "$tmp/err")
[ "$RC" = 0 ] || fail "REQ-C1.3: every target kind on the host: rc=$RC out='$OUT' err='$ERR'"
check_loc() {
  printf '%s\n' "$OUT" | grep -q "^run${TAB}$1${TAB}.*${TAB}$2${TAB}-${TAB}-${TAB}-\$" \
    || fail "REQ-C1.3: step '$1' did not resolve to '$2': $(printf '%s\n' "$OUT" | grep "${TAB}$1${TAB}")"
}
check_loc s-bare "$core/skills/polish/SKILL.md"
check_loc s-user-cmd "$claude/commands/user-cmd.md"
check_loc s-user-skill "$claude/skills/user-skill/SKILL.md"
check_loc s-proj-cmd "$repo/.claude/commands/proj-cmd.md"
check_loc s-proj-skill "$repo/.claude/skills/proj-skill/SKILL.md"
check_loc s-pw "$core/skills/self-review/SKILL.md"
check_loc s-plug-skill "$plug/skills/their-skill/SKILL.md"
check_loc s-plug-cmd "$plug/commands/their-cmd.md"
check_loc s-multi "$plug2/skills/v2-skill/SKILL.md"
check_loc s-first "$plug/skills/their-skill/SKILL.md"
check_loc c-name "$bin/fixture-tool"
check_loc c-path "$bin/fixture-tool"
check_loc c-rel "$tmp/rel-tool"
check_loc p-text "-"
ok "REQ-C1.3/D-19: skill, command, and prompt targets resolve on the host through every lookup rule"
# The declared command line is emitted as written (runs of spaces kept), and
# skill args verbatim.
row=$(printf '%s\n' "$OUT" | grep "${TAB}c-name${TAB}")
printf '%s\n' "$OUT" | grep -q "^run${TAB}c-name${TAB}post-pr${TAB}repo-tracked${TAB}repo-tracked${TAB}fixture-tool${TAB}isolated${TAB}command${TAB}--nested x=1  a/b   c${TAB}"
verdict "REQ-G1.1: a declared command line is emitted as written" "REQ-G1.1: command line not byte-identical: $row"
row=$(printf '%s\n' "$OUT" | grep "${TAB}s-pw${TAB}")
printf '%s\n' "$OUT" | grep -q "^run${TAB}s-pw${TAB}.*${TAB}skill${TAB}--nested${TAB}"
verdict "REQ-B1.6/REQ-C1.3: a skill's --nested argument is passed through unexamined" "skill args verbatim: $row"

# Each one absent does not resolve (matrix path: unattended repo-tracked ->
# park, exit 1); a skill step whose file is definitely absent prints a
# refusal (an `s-` id here, unless the third argument names the token).
absent_case() {
  printf 'steps_post_pr: [%s]\n' "$1" >"$tracked_cfg"
  capture post-pr --unattended
  case $1 in s-*) want_tok=refuse ;; *) want_tok=park ;; esac
  want_tok=${3:-$want_tok}
  [ "$RC" = 1 ] && [ "$OUT" = "$want_tok${TAB}$1" ] \
    || fail "REQ-C1.3: '$1' ($2) should not resolve: rc=$RC out='$OUT' err='$ERR'"
}
rm -f "$claude/commands/user-cmd.md"
absent_case s-user-cmd "user command removed"
rm -rf "$repo/.claude/skills/proj-skill"
absent_case s-proj-skill "project skill removed"
rm -f "$plug/commands/their-cmd.md"
absent_case s-plug-cmd "plugin command removed"
rm -f "$bin/fixture-tool"
absent_case c-name "command off the path"
absent_case c-path "command path removed"
rm -rf "$claude/skills/user-skill"
absent_case s-user-skill "user skill removed"
rm -f "$repo/.claude/commands/proj-cmd.md"
absent_case s-proj-cmd "project command removed"
mv "$core/skills/self-review" "$tmp/self-review.bak"
absent_case s-pw "planwright-namespaced skill removed (never found in the user dirs)"
mkdir -p "$claude/skills/self-review"
printf 'user copy\n' >"$claude/skills/self-review/SKILL.md"
absent_case s-pw "planwright-namespaced skill present only in the user skills dir"
rm -rf "$claude/skills/self-review"
mv "$tmp/self-review.bak" "$core/skills/self-review"
mv "$plug/skills/their-skill" "$tmp/their-skill.bak"
absent_case s-plug-skill "plugin skill removed, registry intact"
mv "$tmp/their-skill.bak" "$plug/skills/their-skill"
mv "$plug2/skills/v2-skill" "$tmp/v2-skill.bak"
absent_case s-multi "neither listed install path holds the skill"
# A lookup root carrying a control byte is passed over, never the end of
# the lookup: the project skill still resolves.
printf 'steps_post_pr: [s-proj-skill]\n' >"$tracked_cfg"
mkdir -p "$repo/.claude/skills/proj-skill"
printf 'proj\n' >"$repo/.claude/skills/proj-skill/SKILL.md"
claude_saved="$claude"
claude="$tmp/cl$(printf '\033')aude"
mkdir -p "$claude/skills/proj-skill"
printf 'shadow\n' >"$claude/skills/proj-skill/SKILL.md"
OUT=$(run post-pr --unattended 2>"$tmp/err")
RC=$?
claude="$claude_saved"
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}s-proj-skill" ] \
  || fail "a lookup root with a control byte should be skipped, not end the lookup: rc=$RC out='$OUT' err='$(cat "$tmp/err")'"
mv "$tmp/v2-skill.bak" "$plug2/skills/v2-skill"
# A relative install path would resolve against the worktree, which the
# worker can write: never probed, so the skill is not known absent either.
mkdir -p "$tmp/plugins/rel/skills/rel-skill"
printf 'rel\n' >"$tmp/plugins/rel/skills/rel-skill/SKILL.md"
printf '{"version": 2, "plugins": {"rel@market": [{"installPath": "plugins/rel"}]}}\n' >"$registry"
cat_entry "$tracked_cat" s-rel "kind: skill" "target: rel:rel-skill"
printf 'steps_post_pr: [s-rel]\n' >"$tracked_cfg"
OUT=$(cd "$tmp" && run post-pr --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}s-rel" ] \
  || fail "REQ-C1.3: a relative registry install path must not resolve: rc=$RC out='$OUT' err='$(cat "$tmp/err")'"
# A relative path beside a searched absolute one still leaves a root
# unsearched, so the skill is not known absent.
printf '{"version": 2, "plugins": {"rel@market": [{"installPath": "%s"}, {"installPath": "plugins/rel"}]}}\n' "$tmp/plugins/nowhere" >"$registry"
OUT=$(cd "$tmp" && run post-pr --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}s-rel" ] \
  || fail "REQ-C1.3: a relative path beside a searched one must not make the skill known absent: rc=$RC out='$OUT' err='$(cat "$tmp/err")'"
write_registry
printf '#!/bin/sh\nexit 0\n' >"$bin/fixture-tool"
chmod +x "$bin/fixture-tool"
ok "REQ-C1.3: each absent target is non-resolving under the matrix"

cat_entry "$tracked_cat" s-dup "kind: skill" "target: dup:their-skill"
cat_entry "$tracked_cat" s-none "kind: skill" "target: nosuch:their-skill"
absent_case s-dup "a namespace matching two registry keys" park
printf '%s' "$ERR" | grep -q 'ambiguous' || fail "the ambiguous namespace should be named as such: $ERR"
absent_case s-none "a namespace absent from the registry"
printf 'not json' >"$registry"
absent_case s-plug-skill "an unreadable registry" park
write_registry
OUT=$(run PLANWRIGHT_JQ="$tmp/no-jq" post-pr --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}s-plug-skill" ] \
  || fail "REQ-C1.3: a missing JSON reader should be non-resolving: rc=$RC out='$OUT'"
printf 'steps_post_pr: [s-plug-skill]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}s-plug-skill" ] \
  || fail "REQ-C1.3: the registry lookup should resolve again once the registry is back"
ok "REQ-C1.3/D-19: an ambiguous namespace, an absent one, an unreadable registry, and a missing JSON reader are non-resolving, never an error"
# A host that cannot read the registry cannot tell whether the file exists, so
# it is the matrix's ordinary non-resolution, never a refusal: a machine-local
# list still skips it unattended and check mode passes it with a warning.
rm -f "$registry"
cat_entry "$mlocal_cat" s-hostless "kind: skill" "target: other:their-skill"
printf 'steps_post_pr: [s-hostless]\n' >"$mlocal_cfg"
capture post-pr --check --unattended
[ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}s-hostless" ]
verdict "a registry the host cannot read skips a machine-local skill step, never refusing it" "registry-less skip: rc=$RC out='$OUT' err='$ERR'"
rm -f "$mlocal_cat" "$mlocal_cfg"
write_registry

# An id naming no catalog entry takes the matrix path.
printf 'steps_post_pr: [ghost]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}ghost" ] && printf '%s' "$ERR" | grep -q 'no catalog entry'
verdict "REQ-C1.3: an id naming no catalog entry takes the matrix path" "no catalog entry: rc=$RC out='$OUT' err='$ERR'"
# requires naming an absent executable does not resolve.
cat_entry "$tracked_cat" needs-path "kind: prompt" "target: p" "requires: $bin/fixture-tool"
printf 'steps_post_pr: [needs-path]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}needs-path" ]
verdict "REQ-D1.8: a requires executable given as a path resolves" "requires path: rc=$RC out='$OUT' err='$ERR'"
printf '#!/bin/sh\n' >"$bin/not-exec"
cat_entry "$tracked_cat" needs-nx "kind: prompt" "target: p" "requires: $bin/not-exec"
printf 'steps_post_pr: [needs-nx]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}needs-nx" ] && printf '%s' "$ERR" | grep -q 'at that path'
verdict "REQ-D1.8: a non-executable requires path does not resolve, the diagnostic naming the path form" "requires non-executable path: rc=$RC out='$OUT' err='$ERR'"
cat_entry "$tracked_cat" needs "kind: prompt" "target: p" "requires: fixture-tool no-such-exe"
printf 'steps_post_pr: [needs]\n' >"$tracked_cfg"
capture post-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "park${TAB}needs" ] && printf '%s' "$ERR" | grep -q 'no-such-exe'
verdict "REQ-D1.8: a requires executable missing on the host is a step that does not resolve" "missing requires: rc=$RC out='$OUT' err='$ERR'"

# Refused grammar: a leading slash, a shell metacharacter, a traversal segment,
# an empty prompt, and command args carrying an operator, redirection,
# expansion, or quote. Each is malformed BEFORE any probe (the diagnostic says
# malformed, never not-found).
grammar_case() {
  label="$1"
  shift
  reset_layers
  cat_entry "$tracked_cat" g "$@"
  printf 'steps_post_pr: [g]\n' >"$tracked_cfg"
  capture post-pr --unattended
  if [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'malformed' && ! printf '%s' "$ERR" | grep -q 'not found'; then
    ok "REQ-B1.6: $label is malformed before any probe"
  else
    fail "REQ-B1.6: $label: rc=$RC (want 4) err='$ERR'"
  fi
}
grammar_case "a skill target with a leading slash" "kind: skill" "target: /polish"
grammar_case "a skill target with an empty namespace" "kind: skill" "target: :polish"
grammar_case "a skill target with an underscore" "kind: skill" "target: my_skill"
grammar_case "a skill target with two namespaces" "kind: skill" "target: a:b:c"
grammar_case "a skill target with a metacharacter" "kind: skill" "target: polish;rm"
grammar_case "a command target with a metacharacter" "kind: command" "target: tool|sh"
grammar_case "a command target with a traversal segment" "kind: command" "target: ../bin/tool"
grammar_case "a command target with a dollar" "kind: command" "target: \$HOME/tool"
grammar_case "an empty prompt" "kind: prompt" "target:"
grammar_case "a block-scalar prompt" "kind: prompt" "target: |" "  first line" "  second line"
grammar_case "a prompt with a continuation line" "kind: prompt" "target: first" "second line of prompt"
grammar_case "a block-valued requires" "kind: command" "target: fixture-tool" "requires:" "  - nosuchtool"
grammar_case "command args with a pipe" "kind: command" "target: fixture-tool" "args: a | b"
grammar_case "command args with a redirection" "kind: command" "target: fixture-tool" "args: a >out"
grammar_case "command args with an expansion" "kind: command" "target: fixture-tool" "args: \$HOME"
grammar_case "command args with a glob" "kind: command" "target: fixture-tool" "args: *.sh"
grammar_case "command args with a quote" "kind: command" "target: fixture-tool" "args: 'a b'"
grammar_case "command args with a backtick" "kind: command" "target: fixture-tool" "args: \`id\`"
grammar_case "requires with a metacharacter" "kind: prompt" "target: p" "requires: sh;rm"
grammar_case "requires with a traversal segment" "kind: prompt" "target: p" "requires: ../sh"
# Refused before any probe: a traversal target that WOULD resolve if probed
# first is still malformed, and a glob in args is judged as written even in a
# directory where it would match.
mkdir -p "$tmp/sub"
reset_layers
cat_entry "$tracked_cat" g "kind: command" "target: ../bin/fixture-tool"
printf 'steps_post_pr: [g]\n' >"$tracked_cfg"
OUT=$(cd "$tmp/sub" && run post-pr --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 4 ] || fail "REQ-B1.6: a traversal target that exists on disk must still be malformed (rc=$RC)"
rm -f "$tracked_cat"
cat_entry "$tracked_cat" g "kind: command" "target: fixture-tool" "args: *"
OUT=$(cd "$bin" && run post-pr --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 4 ] || fail "REQ-G1.1: a glob in args must be malformed even where it would match (rc=$RC)"
ok "REQ-B1.6: refusal precedes the probe, and a glob is judged as written"

# =============================================================================
# 7. Last layer wins with a shadow warning (REQ-C1.1).
# =============================================================================
reset_layers
cat_entry "$adopter_cat" a-step "kind: prompt" "target: a"
printf 'steps_pre_pr: [a-step]\n' >"$adopter_cfg"
printf 'steps_pre_pr: [polish]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] \
  && printf '%s' "$ERR" | grep 'shadow' | grep -q 'adopter'
verdict "REQ-C1.1: two layers resolve to the higher one and the warning names the lower" "REQ-C1.1 two layers: rc=$RC out='$OUT' err='$ERR'"
printf 'steps_pre_pr: [a-step]\n' >"$mlocal_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}a-step" ] \
  && [ "$(printf '%s\n' "$ERR" | grep -c 'shadow')" = 1 ] \
  && printf '%s' "$ERR" | grep 'shadow' | grep -q 'adopter' \
  && printf '%s' "$ERR" | grep 'shadow' | grep -q 'repo-tracked'
verdict "REQ-C1.1: three layers name both lower ones in one warning" "REQ-C1.1 three layers: rc=$RC out='$OUT' err='$ERR'"
reset_layers
printf 'steps_pre_pr: [polish]\n' >"$tracked_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ] && ! printf '%s' "$ERR" | grep -q 'shadow'
verdict "REQ-C1.1: a list at one overlay layer prints no shadow warning" "REQ-C1.1 one layer: rc=$RC err='$ERR'"
# The shadow warning names every lower overlay layer whatever its value: an empty
# lower list is still shadowed.
printf 'steps_pre_pr: []\n' >"$adopter_cfg"
capture pre-pr --unattended
[ "$RC" = 0 ] && printf '%s' "$ERR" | grep 'shadow' | grep -q 'adopter'
verdict "REQ-C1.1: a shadowed layer is named whatever its value" "REQ-C1.1 empty shadowed: err='$ERR'"

# =============================================================================
# 8. The missing-step matrix (REQ-C1.4) and whole-point resolution (REQ-D1.9).
# =============================================================================
missing_at() {
  # missing_at <layer-cfg> <attendance> <want-output> <want-rc>: judged in
  # the parent shell so a failure counts.
  reset_layers
  printf 'steps_pre_pr: [polish, ghost]\n' >"$1"
  capture pre-pr "$2"
  [ "$OUT" = "$3" ] || fail "matrix ($1 $2): out='$OUT' want='$3' err='$ERR'"
  [ "$RC" = "$4" ] || fail "matrix ($1 $2): rc=$RC (want $4)"
}
missing_at "$adopter_cfg" --attended "$(printf 'ask\tpolish\nask\tghost')" 1
missing_at "$tracked_cfg" --attended "$(printf 'ask\tpolish\nask\tghost')" 1
missing_at "$mlocal_cfg" --attended "$(printf 'ask\tpolish\nask\tghost')" 1
ok "REQ-C1.4: attended prints ask for a missing step from each overlay layer (point-wide, exit 1)"
missing_at "$tracked_cfg" --unattended "$(printf 'park\tpolish\npark\tghost')" 1
ok "REQ-C1.4/REQ-D1.9: unattended repo-tracked prints park for the point and run for no step"
missing_at "$adopter_cfg" --unattended "$(printf 'run\tpolish\nskip\tghost')" 0
missing_at "$mlocal_cfg" --unattended "$(printf 'run\tpolish\nskip\tghost')" 0
reset_layers
printf 'steps_pre_pr: [polish, ghost]\n' >"$mlocal_cfg"
capture pre-pr --unattended
printf '%s' "$ERR" | grep -q 'ghost' && printf '%s' "$ERR" | grep -qi 'skip'
verdict "REQ-C1.4: unattended adopter/machine-local prints skip with a warning naming the step (exit 0)" "skip warning: err='$ERR'"
# A core-default step made unresolvable parks at both attendances (exit 1),
# the skill step's own row a refusal.
reset_layers
mv "$core/skills/polish" "$tmp/polish.bak"
capture convergence --attended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}polish" ] || fail "core unresolvable attended: rc=$RC out='$OUT'"
capture convergence --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}polish" ] || fail "core unresolvable unattended: rc=$RC out='$OUT'"
capture convergence --check --unattended
[ "$RC" = 1 ] || fail "check mode must fail (exit 1) on a core park: rc=$RC"
mv "$tmp/polish.bak" "$core/skills/polish"
ok "REQ-C1.4: a core-default step that does not resolve prints park at both attendances"
# Check mode: non-zero on any park; passes with a warning on an adopter skip.
reset_layers
printf 'steps_pre_pr: [ghost]\n' >"$tracked_cfg"
capture pre-pr --check --unattended
[ "$RC" = 1 ]
verdict "REQ-H1.3: check mode exits non-zero on a park" "check mode park: rc=$RC (want 1)"
reset_layers
printf 'steps_pre_pr: [polish, ghost]\n' >"$adopter_cfg"
capture pre-pr --check --unattended
[ "$RC" = 0 ] && printf '%s' "$ERR" | grep -q 'ghost'
verdict "REQ-H1.3: check mode passes with a warning on an adopter skip" "check mode adopter skip: rc=$RC err='$ERR'"
reset_layers
printf 'steps_pre_pr: [polish, ghost]\n' >"$mlocal_cfg"
capture pre-pr --check --unattended
[ "$RC" = 0 ] && printf '%s' "$ERR" | grep -q 'ghost'
verdict "REQ-H1.3: check mode passes with a warning on a machine-local skip" "check mode machine-local skip: rc=$RC err='$ERR'"

# A misplaced continue is the list's and the entry's together: a personal
# entry is dropped for the list and never breaks a core or team list, and a
# team entry misplaced by the core list hard-fails as the team's.
reset_layers
cat_entry "$adopter_cat" polish "supersede: true" "kind: skill" "target: polish" "hosting: continue"
capture convergence --unattended
{ [ "$RC" = 1 ] && [ "$OUT" = "park${TAB}polish" ] && printf '%s' "$ERR" | grep 'for this list' | grep -q 'adopter'; } \
  || fail "REQ-C1.5: an adopter continue entry in the core list must drop, not break the install: rc=$RC out='$OUT' err='$ERR'"
reset_layers
cat_entry "$tracked_cat" iso-cmd "kind: command" "target: fixture-tool" "hosting: isolated"
cat_entry "$adopter_cat" mine "kind: prompt" "target: carry on" "hosting: continue"
printf 'steps_pre_pr: [iso-cmd, mine]\n' >"$tracked_cfg"
capture pre-pr --unattended
{ [ "$RC" = 1 ] && [ "$OUT" = "$(printf 'park\tiso-cmd\npark\tmine')" ] && printf '%s' "$ERR" | grep 'for this list' | grep -q 'adopter'; } \
  || fail "REQ-C1.5: an adopter continue entry in a team list must drop, not hard-fail the team: rc=$RC out='$OUT' err='$ERR'"
reset_layers
cat_entry "$tracked_cat" polish "supersede: true" "kind: skill" "target: polish" "hosting: continue"
capture convergence --unattended
[ "$RC" = 4 ]
verdict "REQ-C1.5: a team continue entry misplaced by the core list hard-fails as the team's" "repo continue in core list: rc=$RC err='$ERR'"
ok "REQ-B1.4/REQ-C1.5: a misplaced continue is judged by the list's and the entry's layers together"

# =============================================================================
# 9. Malformation by layer for LISTS (REQ-C1.5), and the degraded winner.
# =============================================================================
reset_layers
printf 'steps_convergence: [polish, polish]\n' >"$tracked_cfg"
capture convergence --unattended
[ "$RC" = 4 ]
verdict "REQ-C1.5: a malformed repo-tracked list exits 4" "malformed repo list: rc=$RC err='$ERR'"
reset_layers
printf 'steps_convergence: [polish, polish]\n' >"$adopter_cfg"
capture convergence --unattended --explain
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -q "^run${TAB}polish${TAB}convergence${TAB}core${TAB}" \
  && printf '%s' "$ERR" | grep -q 'adopter'
verdict "REQ-C1.5: a malformed adopter list warns and resolves the core default, the winner then core" "malformed adopter list: rc=$RC out='$OUT' err='$ERR'"
# ... and the matrix then keys on core: with the core step's file gone the
# degraded resolution parks (exit 1), the step's row a refusal.
mv "$core/skills/polish" "$tmp/polish.bak"
capture convergence --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}polish" ]
verdict "REQ-C1.5/D-6: after an adopter list degrades, the matrix keys on the core layer" "degraded winner matrix: rc=$RC out='$OUT'"
mv "$tmp/polish.bak" "$core/skills/polish"
capture convergence --check --unattended
[ "$RC" = 1 ]
verdict "REQ-H1.3: check mode exits non-zero on a degraded adopter malformation" "check mode degraded malformation: rc=$RC"
reset_layers
printf 'steps_convergence: [polish, polish]\n' >"$core/config/defaults.yml"
printf 'dispatch_isolation: per-step\n' >>"$core/config/defaults.yml"
capture convergence --unattended
[ "$RC" = 5 ]
verdict "REQ-C1.5: a malformed core list is a broken install (exit 5)" "malformed core list: rc=$RC err='$ERR'"
reset_layers
printf 'dispatch_isolation: per-step\n' >"$core/config/defaults.yml"
capture convergence --unattended
[ "$RC" = 5 ]
verdict "a point key absent from every layer is a broken install (exit 5)" "absent key: rc=$RC (want 5) err='$ERR'"
reset_layers
printf 'steps_convergence:\n  - polish\n' >"$tracked_cfg"
capture convergence --unattended
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'repo-tracked'
verdict "a structurally malformed repo-tracked config file propagates exit 4 with its diagnostic" "structural repo malformation: rc=$RC err='$ERR'"
# A sibling reader's own degrade (a malformed adopter config file) is
# replayed and fails check mode.
reset_layers
printf 'steps_convergence:\n  - polish\n' >"$adopter_cfg"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && printf '%s' "$ERR" | grep -q 'adopter'; } \
  || fail "a malformed adopter config file should degrade with its warning replayed: rc=$RC out='$OUT' err='$ERR'"
# Several reads of the same layer repeat config-get's warning; it is
# replayed once.
w=$(printf '%s\n' "$ERR" | grep '^config-get' | head -1)
[ -n "$w" ] && [ "$(printf '%s\n' "$ERR" | grep -cxF "$w")" = 1 ] \
  || fail "a sibling warning repeated across reads should be replayed once: err='$ERR'"
capture convergence --check --unattended
[ "$RC" = 1 ] || fail "check mode must fail on a sibling reader's degrade (rc=$RC)"
# The same for a catalog the catalog reader degrades (a zero-entry adopter
# catalog).
reset_layers
printf 'steps:\n' >"$adopter_cat"
capture convergence --unattended
{ [ "$RC" = 0 ] && printf '%s' "$ERR" | grep -q 'adopter'; } \
  || fail "a degraded adopter catalog should have its warning replayed: rc=$RC err='$ERR'"
capture convergence --check --unattended
[ "$RC" = 1 ] || fail "check mode must fail on a degraded adopter catalog (rc=$RC)"
ok "REQ-H1.3: a sibling reader's degrade is replayed and fails check mode"

# =============================================================================
# 10. The stale key warns and is ignored (REQ-C1.6).
# =============================================================================
reset_layers
printf 'review_sequence: [self-review]\n' >"$adopter_cfg"
capture convergence --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] \
  && [ "$(printf '%s\n' "$ERR" | grep -c 'review_sequence')" = 1 ] \
  && printf '%s' "$ERR" | grep 'review_sequence' | grep -q 'adopter' \
  && printf '%s' "$ERR" | grep 'review_sequence' | grep -q 'steps_convergence'
verdict "REQ-C1.6: review_sequence at one layer warns once naming the layer and steps_convergence; the chain is unaffected" "REQ-C1.6 one layer: rc=$RC out='$OUT' err='$ERR'"
printf 'review_sequence: [polish]\n' >"$mlocal_cfg"
capture pre-ci --unattended
[ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(printf '%s\n' "$ERR" | grep -c 'review_sequence')" = 2 ] \
  && printf '%s' "$ERR" | grep 'review_sequence' | grep -q 'machine-local'
verdict "REQ-C1.6: two layers produce two warnings, at every point" "REQ-C1.6 two layers: err='$ERR'"
printf 'review_sequence: [polish]\n' >"$tracked_cfg"
capture pre-ci --unattended
[ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(printf '%s\n' "$ERR" | grep -c 'review_sequence')" = 3 ] \
  && printf '%s' "$ERR" | grep 'review_sequence' | grep -q 'repo-tracked'
verdict "REQ-C1.6: the repo-tracked layer warns too" "REQ-C1.6 repo-tracked: err='$ERR'"
reset_layers
printf 'review_sequence: [polish]\n' >>"$core/config/defaults.yml"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] \
  && [ "$(printf '%s\n' "$ERR" | grep -c 'review_sequence')" = 1 ] \
  && printf '%s' "$ERR" | grep 'review_sequence' | grep -q 'the core layer'; }
verdict "REQ-C1.6: the core layer warns too" "REQ-C1.6 core: rc=$RC out='$OUT' err='$ERR'"

# =============================================================================
# 11. Unwired points (REQ-A1.3).
# =============================================================================
for p in $UNWIRED; do
  reset_layers
  k="steps_$(printf '%s' "$p" | tr '-' '_')"
  printf '%s: [polish]\n' "$k" >"$tracked_cfg"
  capture "$p" --unattended
  if ! { [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'not wired'; }; then
    fail "REQ-A1.3: unwired '$p' non-empty: rc=$RC out='$OUT' err='$ERR'"
  fi
done
capture orchestrator-idle --check --unattended
[ "$RC" = 1 ] || fail "REQ-A1.3: an unwired non-empty list in check mode: rc=$RC (want 1)"
ok "REQ-A1.3: a non-empty list at every unwired point warns, resolves nothing (exit 0), and fails check mode"

# =============================================================================
# 12. No pipeline-entry targets (REQ-C1.8, D-17).
# =============================================================================
pipeline=$(sed -n 's/^pipeline-entry: //p' "$repo_root/doctrine/custom-steps.md")
[ -n "$pipeline" ] || fail "the rule doc carries no pipeline-entry line"
for name in $pipeline; do
  reset_layers
  cat_entry "$tracked_cat" entry "kind: skill" "target: $name"
  printf 'steps_pre_ci: [entry]\n' >"$tracked_cfg"
  capture pre-ci --unattended
  if ! { [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'pipeline-entry' && printf '%s' "$ERR" | grep -q "$name"; }; then
    fail "REQ-C1.8: '$name' as a skill target: rc=$RC err='$ERR'"
  fi
done
reset_layers
cat_entry "$tracked_cat" entry "kind: skill" "target: planwright:execute-task"
printf 'steps_pre_ci: [entry]\n' >"$tracked_cfg"
capture pre-ci --unattended
if ! { [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'pipeline-entry'; }; then
  fail "REQ-C1.8: 'planwright:execute-task' as a skill target: rc=$RC err='$ERR'"
fi
ok "REQ-C1.8: every pipeline-entry name is refused as a skill target, bare and namespaced, naming the rule"
# A plugin-namespaced pipeline-entry name is refused by the name after the
# prefix, never by resolvability.
reset_layers
cat_entry "$adopter_cat" entry "kind: skill" "target: other:orchestrate"
printf 'steps_pre_ci: [entry]\n' >"$adopter_cfg"
capture pre-ci --unattended
[ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}entry" ] && printf '%s' "$ERR" | grep -q 'pipeline-entry'
verdict "REQ-C1.8: a foreign-namespaced pipeline-entry name is malformed for its layer (adopter: dropped)" "REQ-C1.8 foreign namespace: rc=$RC out='$OUT' err='$ERR'"

# The list is read from the script's own sibling doctrine dir and nowhere else:
# a copy an environment arm or resolve-rule-doc.sh would reach is ignored, and
# a missing or duplicated line is a broken install. The resolver is run from a
# symlinked scripts dir so its self-location points at a fixture doctrine.
inst="$tmp/inst"
mkdir -p "$inst/scripts" "$inst/doctrine"
for s in "$repo_root"/scripts/*.sh; do ln -s "$s" "$inst/scripts/$(basename "$s")"; done
run_inst() {
  # shellcheck disable=SC2086 # the unset flags are meant to word-split
  env $STEP_UNSETS -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u PLANWRIGHT_SKILLS_ROOT -u PLANWRIGHT_JQ \
    PLANWRIGHT_ROOT="$core" PLANWRIGHT_CONFIG_DEFAULTS="$core/config/defaults.yml" \
    PLANWRIGHT_ADOPTER_OVERLAY="$adopter" PLANWRIGHT_REPO_ROOT="$repo" \
    PLANWRIGHT_LOCAL_CONFIG="" CLAUDE_DIR="$claude" HOME="$tmp/home" PATH="$bin:$PATH" \
    /bin/bash "$inst/scripts/resolve-steps.sh" "$@"
}
reset_layers
cat_entry "$tracked_cat" fx "kind: skill" "target: fixture-entry"
printf 'steps_pre_ci: [fx]\n' >"$tracked_cfg"
printf 'pipeline-entry: execute-task fixture-entry\n' >"$inst/doctrine/custom-steps.md"
mkdir -p "$adopter/doctrine" "$core/doctrine"
printf 'pipeline-entry: execute-task\n' >"$adopter/doctrine/custom-steps.md"
printf 'pipeline-entry: execute-task\n' >"$core/doctrine/custom-steps.md"
rc=0
out=$(run_inst pre-ci --unattended 2>"$tmp/err") || rc=$?
err=$(<"$tmp/err")
[ "$rc" = 4 ] && grep -q 'pipeline-entry' "$tmp/err"
verdict "REQ-C1.8: the list is read from the script's sibling doctrine dir; overlay and env-arm copies are ignored" "sibling doctrine read: rc=$rc out='$out' err='$err'"
# Through the real script dir the same entry is merely unresolvable (its
# file is absent, so a refusal that parks the point),
# which is what proves the fixture line, not the shipped one, was read above.
capture pre-ci --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}fx" ] \
  || fail "sibling doctrine control: rc=$RC out='$OUT' (want a refusal through the shipped list)"
printf '# a rule doc with no pipeline-entry line\n' >"$inst/doctrine/custom-steps.md"
rc=0
run_inst convergence --unattended >/dev/null 2>"$tmp/err" || rc=$?
err=$(<"$tmp/err")
[ "$rc" = 5 ]
verdict "REQ-C1.8: a missing pipeline-entry line is a broken install (exit 5)" "missing pipeline-entry line: rc=$rc err='$err'"
rm -f "$inst/doctrine/custom-steps.md"
rc=0
run_inst convergence --unattended >/dev/null 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ]
verdict "REQ-C1.8: a missing rule doc is a broken install (exit 5)" "missing rule doc: rc=$rc"
printf 'pipeline-entry: execute-task\npipeline-entry: drain\n' >"$inst/doctrine/custom-steps.md"
rc=0
run_inst convergence --unattended >/dev/null 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ]
verdict "REQ-C1.8: a duplicated pipeline-entry line is a broken install (exit 5)" "duplicated pipeline-entry line: rc=$rc"
printf 'pipeline-entry: execute-task Bad\n' >"$inst/doctrine/custom-steps.md"
rc=0
run_inst convergence --unattended >/dev/null 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ]
verdict "REQ-C1.8: a pipeline-entry token outside the id charset is a broken install (exit 5)" "bad pipeline-entry token: rc=$rc"
rm -rf "$adopter/doctrine" "$core/doctrine/custom-steps.md"

# =============================================================================
# 13. The preamble and the assignment prefix (REQ-A1.6, REQ-H1.3).
# =============================================================================
reset_layers
# ctx_run [VAR=value ...] -- <resolver args>: the resolver with the context
# fields set to the fixture values, the host's own exports cleared first, and
# any leading VAR=value overriding a fixture value.
prev_fixture="it's here"
head40=$(printf '0123456789abcdef%.0s' 1 2 3 | cut -c1-40)
head64=$(printf '0123456789abcdef%.0s' 1 2 3 4)
ctx_run() {
  overrides=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    overrides+=("$1")
    shift
  done
  [ "${1:-}" = -- ] && shift
  # shellcheck disable=SC2086 # the unset flags are meant to word-split
  env $STEP_UNSETS -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA -u PLANWRIGHT_SKILLS_ROOT \
    -u PLANWRIGHT_JQ \
    PLANWRIGHT_STEP_SPEC=custom-steps PLANWRIGHT_STEP_TASK_IDS='2 3.5' \
    PLANWRIGHT_STEP_UNIT_KIND=task PLANWRIGHT_STEP_BRANCH=planwright/custom-steps/task-2 \
    PLANWRIGHT_STEP_BASE_BRANCH=main PLANWRIGHT_STEP_WORKTREE="$tmp/wt" \
    PLANWRIGHT_STEP_PR_NUMBER= PLANWRIGHT_STEP_POINT=wrong PLANWRIGHT_STEP_ID=polish \
    PLANWRIGHT_STEP_PREV_RECORD="$prev_fixture" \
    PLANWRIGHT_STEP_PREV_HEAD="$head40" PLANWRIGHT_STEP_NEW_HEAD="$head64" \
    ${overrides[@]+"${overrides[@]}"} \
    PLANWRIGHT_ROOT="$core" PLANWRIGHT_CONFIG_DEFAULTS="$core/config/defaults.yml" \
    PLANWRIGHT_ADOPTER_OVERLAY="$adopter" PLANWRIGHT_REPO_ROOT="$repo" \
    PLANWRIGHT_LOCAL_CONFIG="" CLAUDE_DIR="$claude" HOME="$tmp/home" PATH="$bin:$PATH" \
    /bin/bash "$RS" "$@"
}
OUT=$(ctx_run -- pre-pr --preamble 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] || fail "REQ-A1.6: --preamble: rc=$RC err='$(cat "$tmp/err")'"
expected=$(printf '%s\n' \
  'planwright-step-context-begin' \
  'PLANWRIGHT_STEP_SPEC=custom-steps' \
  'PLANWRIGHT_STEP_TASK_IDS=2 3.5' \
  'PLANWRIGHT_STEP_UNIT_KIND=task' \
  'PLANWRIGHT_STEP_BRANCH=planwright/custom-steps/task-2' \
  'PLANWRIGHT_STEP_BASE_BRANCH=main' \
  "PLANWRIGHT_STEP_WORKTREE=$tmp/wt" \
  'PLANWRIGHT_STEP_PR_NUMBER=' \
  'PLANWRIGHT_STEP_POINT=pre-pr' \
  'PLANWRIGHT_STEP_ID=polish' \
  "PLANWRIGHT_STEP_PREV_RECORD=it's here" \
  "PLANWRIGHT_STEP_PREV_HEAD=$head40" \
  "PLANWRIGHT_STEP_NEW_HEAD=$head64" \
  'planwright-step-context-end')
[ "$OUT" = "$expected" ]
verdict "REQ-A1.6: --preamble renders exactly the twelve fields, one per line, between whole-line delimiters, the point from the argument" "REQ-A1.6: preamble mismatch:
$OUT"
OUT=$(ctx_run -- pre-pr --prefix 2>"$tmp/err")
RC=$?
expected="PLANWRIGHT_STEP_SPEC='custom-steps' PLANWRIGHT_STEP_TASK_IDS='2 3.5' PLANWRIGHT_STEP_UNIT_KIND='task' PLANWRIGHT_STEP_BRANCH='planwright/custom-steps/task-2' PLANWRIGHT_STEP_BASE_BRANCH='main' PLANWRIGHT_STEP_WORKTREE='$tmp/wt' PLANWRIGHT_STEP_PR_NUMBER='' PLANWRIGHT_STEP_POINT='pre-pr' PLANWRIGHT_STEP_ID='polish' PLANWRIGHT_STEP_PREV_RECORD='it'\\''s here' PLANWRIGHT_STEP_PREV_HEAD='$head40' PLANWRIGHT_STEP_NEW_HEAD='$head64'"
[ "$RC" = 0 ] && [ "$OUT" = "$expected" ]
verdict "REQ-D1.3: --prefix renders the twelve assignments POSIX single-quoted, a quote escaped as '\\''" "--prefix mismatch: rc=$RC
$OUT"
# The prefix round-trips through a shell: evaluating it reproduces the values.
got=$(eval "$OUT sh -c 'printf %s \"\$PLANWRIGHT_STEP_PREV_RECORD\"'")
[ "$got" = "it's here" ]
verdict "the rendered prefix round-trips through a POSIX shell" "prefix round-trip: got '$got'"
# An absent field renders empty, never unset: with nothing exported every
# value but the point is the empty string. Outside a work tree, since inside
# one the worktree, branch and kind are filled from git and the base defaults.
mkdir -p "$tmp/nogit"
OUT=$(cd "$tmp/nogit" && run pre-spec-ready-flip --preamble 2>/dev/null)
expected=$(printf '%s\n' \
  'planwright-step-context-begin' \
  'PLANWRIGHT_STEP_SPEC=' \
  'PLANWRIGHT_STEP_TASK_IDS=' \
  'PLANWRIGHT_STEP_UNIT_KIND=' \
  'PLANWRIGHT_STEP_BRANCH=' \
  'PLANWRIGHT_STEP_BASE_BRANCH=' \
  'PLANWRIGHT_STEP_WORKTREE=' \
  'PLANWRIGHT_STEP_PR_NUMBER=' \
  'PLANWRIGHT_STEP_POINT=pre-spec-ready-flip' \
  'PLANWRIGHT_STEP_ID=' \
  'PLANWRIGHT_STEP_PREV_RECORD=' \
  'PLANWRIGHT_STEP_PREV_HEAD=' \
  'PLANWRIGHT_STEP_NEW_HEAD=' \
  'planwright-step-context-end')
[ "$OUT" = "$expected" ]
verdict "REQ-A1.6: an absent context value renders as the empty string" "absent context value: $OUT"
# The head fields carry a full commit id or nothing: 40 or 64 lowercase hex.
for bad in "${head40%?}" "${head40}0" "$(printf '%s' "$head40" | tr a-f A-F)" \
  "$(printf 'g%.0s' $(seq 1 40))" "${head64}0" "$head40 "; do
  for f in PREV_HEAD NEW_HEAD; do
    for mode in --preamble --prefix "--line /bin/true"; do
      rc=0
      # shellcheck disable=SC2086 # the --line mode carries its operand
      err=$(ctx_run "PLANWRIGHT_STEP_$f=$bad" -- pre-pr $mode 2>&1 >/dev/null) || rc=$?
      { [ "$rc" = 6 ] && printf '%s' "$err" | grep -q "PLANWRIGHT_STEP_$f"; } \
        || fail "REQ-A1.6: $f='$bad' on $mode: rc=$rc (want 6 naming the field) err='$err'"
    done
  done
done
ok "REQ-A1.6: a head field that is neither empty nor a full commit id is refused (exit 6) on every channel"
# The hold mark: one trailing assignment after the twelve, only when given
# the pool and the owner's pid, never from an inherited mark.
base=$(ctx_run -- pre-pr --prefix 2>/dev/null)
OUT=$(ctx_run -- pre-pr --pool host-gate --owner 4242 --prefix 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] && [ "$OUT" = "$base PLANWRIGHT_STEP_POOL_HOLD='host-gate:4242'" ]
verdict "REQ-A1.6: --prefix renders the hold mark as one trailing assignment when given a pool and an owner pid" "--prefix hold mark: rc=$RC out='$OUT' err='$(cat "$tmp/err")'"
got=$(eval "$OUT sh -c 'printf %s \"\$PLANWRIGHT_STEP_POOL_HOLD\"'")
[ "$got" = "host-gate:4242" ]
verdict "the rendered hold mark reaches the check's environment" "hold mark round-trip: got '$got'"
OUT=$(ctx_run -- pre-pr --pool host-gate --owner 4242 --line /bin/echo hi 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] && [ "$OUT" = "$base PLANWRIGHT_STEP_POOL_HOLD='host-gate:4242' '/bin/echo' 'hi'" ]
verdict "REQ-A1.6: --line renders the hold mark after the twelve fields and before the location" "--line hold mark: rc=$RC out='$OUT' err='$(cat "$tmp/err")'"
for mode in --prefix "--line /bin/true"; do
  # shellcheck disable=SC2086 # the --line mode carries its operand
  OUT=$(ctx_run PLANWRIGHT_STEP_POOL_HOLD=host-gate:4242 -- pre-pr $mode 2>/dev/null)
  case "$OUT" in
    *POOL_HOLD*) fail "REQ-A1.6: an inherited mark rendered on $mode with no pool given: '$OUT'" ;;
  esac
done
ok "REQ-A1.6: no mark renders without a pool and an owner, an inherited one included"
for pair in "Gate 4242" "host-gate 0" "host-gate 042" "host-gate 12a" "host-gate 12345678901" "a:b 4242"; do
  for mode in --prefix "--line /bin/true"; do
    rc=0
    # shellcheck disable=SC2086 # the pair is two operands, the mode carries its own
    err=$(set -- $pair && ctx_run -- pre-pr --pool "$1" --owner "$2" $mode 2>&1 >/dev/null) || rc=$?
    { [ "$rc" = 6 ] && printf '%s' "$err" | grep -q PLANWRIGHT_STEP_POOL_HOLD; } \
      || fail "a hold mark from '$pair' on $mode: rc=$rc (want 6 naming the field) err='$err'"
  done
done
ok "REQ-I1.2: a pool outside the id charset or an owner that is not a decimal pid is refused (exit 6) on --prefix and --line"
# Each misuse fails on the hold-mark rule itself, not as an unknown option.
for bad in "--pool host-gate --prefix|come together" "--owner 4242 --prefix|come together" \
  "--pool host-gate --owner 4242 --preamble|come together" \
  "--pool host-gate --owner 4242 --explain --unattended|come together" \
  "--pool host-gate --owner 4242 --pool x --prefix|given twice" "--prefix --pool|needs a value" \
  "--pool host-gate --owner --prefix|needs a value"; do
  rc=0
  # shellcheck disable=SC2086 # the flags are meant to word-split
  err=$(ctx_run -- pre-pr ${bad%|*} 2>&1 >/dev/null) || rc=$?
  { [ "$rc" = 2 ] && printf '%s' "$err" | grep -q "${bad#*|}"; } \
    || fail "hold-mark flags '${bad%|*}': rc=$rc (want 2 naming '${bad#*|}') err='$err'"
done
for empty in "--pool '' --owner 4242" "--pool host-gate --owner ''"; do
  rc=0
  err=$(eval "ctx_run -- pre-pr $empty --prefix" 2>&1 >/dev/null) || rc=$?
  { [ "$rc" = 2 ] && printf '%s' "$err" | grep -q 'needs a value'; } \
    || fail "hold-mark flags $empty: rc=$rc (want 2, an empty value is no value) err='$err'"
done
ok "the hold-mark flags come as a pair, once, each with a value, with --prefix or --line only"
# A value carrying a newline or a control byte is refused on the preamble and
# prefix channels (the line channel in 13b), the diagnostic naming the field
# and never the value.
for mode in --preamble --prefix; do
  rc=0
  err=$(ctx_run PLANWRIGHT_STEP_BRANCH="$(printf 'a\nb')" -- pre-pr "$mode" 2>&1 >/dev/null) || rc=$?
  if ! { [ "$rc" = 6 ] && printf '%s' "$err" | grep -q 'PLANWRIGHT_STEP_BRANCH'; }; then
    fail "$mode: newline in a context value: rc=$rc err='$err' (want 6 naming the field)"
  fi
  rc=0
  err=$(ctx_run PLANWRIGHT_STEP_SPEC="$(printf 'secretish\033[31m')" -- pre-pr "$mode" 2>&1 >/dev/null) || rc=$?
  if ! { [ "$rc" = 6 ] && printf '%s' "$err" | grep -q 'PLANWRIGHT_STEP_SPEC' && ! printf '%s' "$err" | grep -q 'secretish'; }; then
    fail "$mode: control byte in a context value: rc=$rc err='$err'"
  fi
done
ok "REQ-A1.6: a context value carrying a newline or control byte is refused (exit 6) naming the field, never the value"
rc=0
ctx_run PLANWRIGHT_STEP_UNIT_KIND=widget -- pre-pr --preamble >/dev/null 2>&1 || rc=$?
[ "$rc" = 6 ]
verdict "a unit kind outside task/spec/flight is refused" "bad unit kind: rc=$rc"
rc=0
ctx_run PLANWRIGHT_STEP_TASK_IDS='2 x' -- pre-pr --preamble >/dev/null 2>&1 || rc=$?
[ "$rc" = 6 ]
verdict "a task id outside the task-id grammar is refused" "bad task id: rc=$rc"
for ids in '   ' '2  3' ' 2' '2 '; do
  rc=0
  ctx_run PLANWRIGHT_STEP_TASK_IDS="$ids" -- pre-pr --preamble >/dev/null 2>&1 || rc=$?
  [ "$rc" = 6 ] || fail "task ids '$ids' not joined by single spaces should be refused: rc=$rc"
done
ok "task ids not joined by single spaces are refused"
rc=0
ctx_run PLANWRIGHT_STEP_PR_NUMBER='12a' -- pre-pr --prefix >/dev/null 2>&1 || rc=$?
[ "$rc" = 6 ]
verdict "a non-numeric PR number is refused on the prefix channel too" "bad PR number: rc=$rc"
rc=0
# A file named like a valid task id makes an expanded glob pass the grammar.
mkdir -p "$tmp/glob"
: >"$tmp/glob/2"
out=$(cd "$tmp/glob" && ctx_run PLANWRIGHT_STEP_TASK_IDS='*' -- pre-pr --preamble 2>/dev/null) || rc=$?
[ "$rc" = 6 ]
verdict "a glob in the task ids is judged as written, never expanded" "glob task id: rc=$rc out='$out'"

# =============================================================================
# 13b. A command step's line runs the resolved location (REQ-D1.3).
# =============================================================================
# A bare target naming a shell builtin that the host also ships as a file on
# the path: a session's shell given the bare name runs its builtin, so the
# line --line renders from the point's resolution must name the file the
# resolver printed instead.
reset_layers
for b in printf cd; do
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >"%s/ran-%s"\n' "$tmp" "$b" >"$bin/$b"
  chmod +x "$bin/$b"
done
cat_entry "$tracked_cat" say "kind: command" "target: printf" "args: hello =x" "hosting: in-session"
cat_entry "$tracked_cat" hop "kind: command" "target: cd" "args: nowhere" "hosting: continue"
cat_entry "$tracked_cat" iso "kind: command" "target: printf" "args: hello =x" "hosting: isolated"
cat_entry "$tracked_cat" bare "kind: command" "target: printf" "hosting: in-session"
printf 'steps_pre_pr: [say, hop, iso, bare]\n' >"$tracked_cfg"
# The control: the bare name runs the builtin, never the file.
rm -f "$tmp/ran-printf"
got=$(cd "$tmp" && PATH="$bin:$PATH" sh -c "$(ctx_run PLANWRIGHT_STEP_ID=say -- pre-pr --prefix) printf hello" 2>/dev/null)
[ "$got" = hello ] && [ ! -e "$tmp/ran-printf" ] \
  || fail "13b control: the bare name did not run the printf builtin (got '$got'); the case below proves nothing"
EXPL=$(ctx_run -- pre-pr --explain --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] || fail "13b setup: --explain rc=$RC err='$(cat "$tmp/err")'"
for sid in say hop iso bare; do
  row=$(printf '%s\n' "$EXPL" | awk -F'\t' -v s="$sid" '$2 == s')
  loc=$(printf '%s\n' "$row" | cut -f13)
  args=$(printf '%s\n' "$row" | cut -f9)
  [ "$args" != - ] || args=""
  case "$sid" in hop) b="cd" ;; *) b="printf" ;; esac
  [ "$loc" = "$bin/$b" ] || fail "13b: '$sid' location '$loc' (want $bin/$b)"
  rm -f "$tmp/ran-$b"
  # shellcheck disable=SC2086 # the runner splits the declared args into words
  LINE=$(ctx_run PLANWRIGHT_STEP_ID="$sid" -- pre-pr --line "$loc" $args 2>"$tmp/err")
  RC=$?
  prefix=$(ctx_run PLANWRIGHT_STEP_ID="$sid" -- pre-pr --prefix 2>/dev/null)
  want="$prefix '$loc'"
  for w in $args; do want="$want '$w'"; done
  if [ "$RC" != 0 ] || [ "$LINE" != "$want" ]; then
    fail "13b: --line for '$sid': rc=$RC line='$LINE' want='$want' err='$(cat "$tmp/err")'"
    continue
  fi
  (cd "$tmp" && PATH="$bin:$PATH" sh -c "$LINE") >/dev/null 2>&1
  [ "$(cat "$tmp/ran-$b" 2>/dev/null)" = "$args" ] \
    || fail "13b: the session shell did not run the file at $loc with its args for '$sid'"
done
ok "REQ-D1.3: a command step's line names the resolved location and quotes each arg, so a builtin-named target runs the file the resolver printed"
rm -f "$bin/printf" "$bin/cd"
# A location whose directory carries a space and a quote survives the shell.
odd="$tmp/it's a dir"
mkdir -p "$odd"
printf '#!/bin/sh\n: >"%s/ran-odd"\n' "$tmp" >"$odd/odd-tool"
chmod +x "$odd/odd-tool"
rm -f "$tmp/ran-odd"
reset_layers
cat_entry "$tracked_cat" odd "kind: command" "target: odd-tool" "hosting: in-session"
printf 'steps_pre_pr: [odd]\n' >"$tracked_cfg"
loc=$(PATH="$odd:$PATH" ctx_run -- pre-pr --explain --unattended 2>/dev/null | cut -f13)
[ "$loc" = "$odd/odd-tool" ] || fail "odd location: the PATH lookup printed '$loc'"
LINE=$(ctx_run PLANWRIGHT_STEP_ID=odd -- pre-pr --line "$loc" 2>/dev/null)
RC=$?
(cd "$tmp" && sh -c "$LINE") >/dev/null 2>&1
[ "$RC" = 0 ] && [ -e "$tmp/ran-odd" ]
verdict "the rendered location is single-quoted, so a path with a space or quote runs as one word" "odd location: rc=$RC line='$LINE'"
# A relative command target resolves to an absolute location, so the line
# never depends on the session shell's working directory.
reset_layers
mkdir -p "$repo/tools"
printf '#!/bin/sh\n: >"%s/ran-rel"\n' "$tmp" >"$repo/tools/rel"
chmod +x "$repo/tools/rel"
cat_entry "$tracked_cat" rel "kind: command" "target: ./tools/rel" "hosting: in-session"
cat_entry "$tracked_cat" rel2 "kind: command" "target: tools/rel" "hosting: in-session"
printf 'steps_pre_pr: [rel, rel2]\n' >"$tracked_cfg"
locs=$(cd "$repo" && ctx_run -- pre-pr --explain --unattended 2>/dev/null | cut -f13 | sort -u)
[ "$locs" = "$repo/tools/rel" ] || fail "relative target locations: '$locs' (want $repo/tools/rel for both)"
rm -f "$tmp/ran-rel"
LINE=$(ctx_run -- pre-pr --line "$locs" 2>/dev/null)
(cd "$tmp" && sh -c "$LINE") >/dev/null 2>&1
[ -e "$tmp/ran-rel" ]
verdict "a relative command target's location is absolute, so its line runs from any directory" "relative target line: '$LINE'"
# A lone dash is the explain sentinel for empty args, so declaring it is malformed.
cat_entry "$tracked_cat" dash "kind: command" "target: tools/rel" "args: -"
printf 'steps_pre_pr: [dash]\n' >"$tracked_cfg"
rc=0
(cd "$repo" && ctx_run -- pre-pr --unattended) >/dev/null 2>&1 || rc=$?
[ "$rc" = 4 ]
verdict "a command step declaring args of exactly '-' is malformed for its layer" "lone-dash args: rc=$rc"
# --line refuses a location that is not absolute and an arg outside the args
# charset, and is exclusive with every other mode.
for bad in "tools/rel" "" "-x"; do
  rc=0
  ctx_run -- pre-pr --line "$bad" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "--line with location '$bad': rc=$rc (want 2)"
done
rc=0
ctx_run -- pre-pr --line >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "--line with no location: rc=$rc (want 2)"
for bad in 'a b' "\$HOME" "it's" '*'; do
  rc=0
  ctx_run -- pre-pr --line /bin/true "$bad" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "--line with arg '$bad': rc=$rc (want 2)"
done
for other in --explain --check --prefix --preamble --unattended; do
  rc=0
  ctx_run -- pre-pr "$other" --line /bin/true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "$other with --line: rc=$rc (want 2)"
done
ok "--line refuses a relative or missing location and an arg outside the charset, and takes no other mode or attendance flag"
rc=0
ctx_run -- pre-pr --line "$(printf '/bin/tr\001ue')" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ]
verdict "--line refuses a location carrying a control byte (exit 2)" "--line control-byte location: rc=$rc"
rc=0
err=$(ctx_run PLANWRIGHT_STEP_BRANCH="$(printf 'secretish\nb')" -- pre-pr --line /bin/true 2>&1 >/dev/null) || rc=$?
[ "$rc" = 6 ] && printf '%s' "$err" | grep -q PLANWRIGHT_STEP_BRANCH && ! printf '%s' "$err" | grep -q secretish
verdict "--line refuses a context value carrying a newline (exit 6), naming the field and never the value" "--line bad context: rc=$rc err='$err'"
# =============================================================================
# 14. Output contract: newline-terminated, deterministic, explain columns.
# =============================================================================
reset_layers
printf 'steps_pre_pr: [polish, self-review]\n' >"$tracked_cfg"
run pre-pr --unattended >"$tmp/out.txt" 2>/dev/null
[ "$(tail -c1 "$tmp/out.txt" | wc -l | tr -d ' ')" = 1 ]
verdict "REQ-H1.3: the emitted stream is newline-terminated" "output not newline-terminated"
a=$(run pre-pr --unattended --explain 2>/dev/null)
b=$(run pre-pr --unattended --explain 2>/dev/null)
[ "$a" = "$b" ]
verdict "resolution is deterministic across runs" "non-deterministic output"
cols=$(printf '%s\n' "$a" | head -1 | awk -F '\t' '{ print NF }')
[ "$cols" = 16 ]
verdict "REQ-C1.2: --explain lines carry the pinned sixteen tab-separated columns" "explain columns: got $cols"
row=$(printf '%s\n' "$a" | head -1)
printf '%s\n' "$row" | grep -q "^run${TAB}polish${TAB}pre-pr${TAB}repo-tracked${TAB}core${TAB}polish${TAB}isolated${TAB}skill${TAB}--nested${TAB}halt${TAB}-${TAB}-${TAB}$core/skills/polish/SKILL.md${TAB}-${TAB}-${TAB}-\$"
verdict "REQ-C1.2: provenance carries point, id, list layer, entry layer, target, and hosting" "explain row: $row"

# =============================================================================
# 15. Resolver edges: a fully superseded seed, list order, check mode at an
#     unwired point, relative locations, and the second catalog read.
# =============================================================================
reset_layers
cat_entry "$adopter_cat" polish "supersede: true" "kind: skill" "target: polish" "on-failure: continue"
cat_entry "$adopter_cat" self-review "supersede: true" "kind: skill" "target: self-review"
capture convergence --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ]
verdict "REQ-B1.1: superseding every seed entry is not a broken install" "every seed id superseded: rc=$RC out='$OUT' err='$ERR'"

# A personal list whose continue is misplaced degrades before any entry fault
# it would place is judged, so the order of the list never changes the exit.
reset_layers
write_core_defaults per-unit
cat_entry "$tracked_cat" timed "kind: prompt" "target: p" "timeout: 30"
cat_entry "$tracked_cat" iso "kind: command" "target: fixture-tool" "hosting: isolated"
cat_entry "$tracked_cat" cont "kind: prompt" "target: carry on" "hosting: continue"
for order in "timed, iso, cont" "iso, cont, timed"; do
  printf 'steps_pre_ci: [%s]\n' "$order" >"$mlocal_cfg"
  capture pre-ci --unattended
  { [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'degrading to the core default' \
    && ! printf '%s' "$ERR" | grep -q 'entry timed'; } \
    || fail "REQ-C1.5: a degraded personal list judged its entries first (order '$order'): rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-C1.5: a personal list's degrade does not depend on the order of its steps"

# Check mode judges the catalog at an unwired point too.
reset_layers
cat_entry "$tracked_cat" lint "kind: ritual" "target: p"
capture spec-drafted --check --unattended
[ "$RC" = 4 ]
verdict "REQ-H1.3: check mode fails on a malformed catalog at an unwired point" "unwired check with a malformed catalog: rc=$RC err='$ERR'"
capture spec-drafted --unattended
[ "$RC" = 0 ] && [ -z "$OUT" ]
verdict "an unwired point outside check mode still resolves nothing without reading the catalog" "unwired plain run: rc=$RC out='$OUT' err='$ERR'"

# A location resolved through a relative PATH or skills-root entry is never
# printed as resolved: it would name a file relative to wherever the runner
# stands.
reset_layers
mkdir -p "$tmp/cwd/relbin" "$tmp/cwd/relskills/rel-skill"
printf '#!/bin/sh\nexit 0\n' >"$tmp/cwd/relbin/rel-tool"
chmod +x "$tmp/cwd/relbin/rel-tool"
: >"$tmp/cwd/relskills/rel-skill/SKILL.md"
cat_entry "$tracked_cat" rel-cmd "kind: command" "target: rel-tool"
cat_entry "$tracked_cat" rel-sk "kind: skill" "target: rel-skill"
printf 'steps_pre_pr: [rel-cmd]\n' >"$tracked_cfg"
OUT=$(cd "$tmp/cwd" && PATH="relbin:$PATH" run pre-pr --attended 2>"$tmp/err")
RC=$?
ERR=$(<"$tmp/err")
[ "$RC" = 1 ] && [ "$OUT" = "ask${TAB}rel-cmd" ]
verdict "a command found only through a relative PATH entry does not resolve" "relative PATH: rc=$RC out='$OUT' err='$ERR'"
printf 'steps_pre_pr: [rel-sk]\n' >"$tracked_cfg"
OUT=$(cd "$tmp/cwd" && run PLANWRIGHT_SKILLS_ROOT=relskills pre-pr --attended 2>"$tmp/err")
RC=$?
ERR=$(<"$tmp/err")
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}rel-sk" ]
verdict "a skill found only under a relative skills root does not resolve" "relative skills root: rc=$RC out='$OUT' err='$ERR'"

# The --explain read failing on its own: its cause reaches stderr even after
# the plain read warned, and a repo-tracked hard-fail keeps exit 4.
stub="$tmp/stub"
mkdir -p "$stub/scripts"
cp "$repo_root"/scripts/*.sh "$stub/scripts/"
ln -s "$repo_root/doctrine" "$stub/doctrine"
mv "$stub/scripts/resolve-catalog.sh" "$stub/scripts/resolve-catalog.real.sh"
cat >"$stub/scripts/resolve-catalog.sh" <<'STUB'
#!/bin/bash
case " $* " in
  *" --explain "*)
    echo "resolve-catalog: steps: repo-tracked catalog is unreadable (stub)" >&2
    exit 1
    ;;
esac
echo "resolve-catalog: steps: adopter catalog is unreadable (stub); skipped" >&2
exec "$(dirname "$0")/resolve-catalog.real.sh" "$@"
STUB
chmod +x "$stub/scripts/resolve-catalog.sh"
reset_layers
OUT=$(RS="$stub/scripts/resolve-steps.sh" run convergence --unattended 2>"$tmp/err")
RC=$?
ERR=$(<"$tmp/err")
[ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q 'repo-tracked catalog is unreadable (stub)'
verdict "the second catalog read's failure is replayed and mapped like the first" "explain-read failure: rc=$RC err='$ERR'"

# With no PLANWRIGHT_REPO_ROOT the repository root is the working directory's
# git toplevel, found once and handed to every sibling read: the repo-tracked
# list and catalog there win, from a subdirectory too.
reset_layers
gitrepo="$tmp/gitrepo"
mkdir -p "$gitrepo/.claude/catalogs" "$gitrepo/sub"
git -C "$gitrepo" init -q
printf 'steps_pre_pr: [lint]\n' >"$gitrepo/.claude/planwright.yml"
printf 'steps:\n  - id: lint\n    kind: command\n    target: fixture-tool\n' >"$gitrepo/.claude/catalogs/steps.yaml"
# shellcheck disable=SC2086 # the unset flags are meant to word-split
OUT=$(cd "$gitrepo/sub" && env $STEP_UNSETS -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA \
  -u PLANWRIGHT_SKILLS_ROOT -u PLANWRIGHT_JQ -u PLANWRIGHT_REPO_ROOT \
  PLANWRIGHT_ROOT="$core" PLANWRIGHT_CONFIG_DEFAULTS="$core/config/defaults.yml" \
  PLANWRIGHT_ADOPTER_OVERLAY="$adopter" PLANWRIGHT_LOCAL_CONFIG="" \
  CLAUDE_DIR="$claude" HOME="$tmp/home" PATH="$bin:$PATH" \
  /bin/bash "$RS" pre-pr --explain --unattended 2>"$tmp/err")
RC=$?
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | cut -f1,2,4,5)" = "run${TAB}lint${TAB}repo-tracked${TAB}repo-tracked" ]
verdict "with no repo-root override the git toplevel supplies the repo-tracked list and catalog" "default repo root: rc=$RC out='$OUT'"

# A copy that lost the root helper has no core layer, so it stops as a broken
# install naming the helper rather than resolving anything from a guess.
nohelp="$tmp/no-root-helper/scripts"
mkdir -p "$nohelp" "$nohelp/../doctrine"
cp "$repo_root/doctrine/custom-steps.md" "$nohelp/../doctrine/"
for s in resolve-steps config-get echo-safety resolve-catalog resolve-dispatch-isolation resolve-overlay-root; do
  cp "$repo_root/scripts/$s.sh" "$nohelp/"
done
RS_SAVED=$RS
RS="$nohelp/resolve-steps.sh"
capture pre-pr --unattended
RS=$RS_SAVED
[ "$RC" = 5 ] && case $ERR in *"root helper"*"broken install"*) true ;; *) false ;; esac
verdict "a copy without the root helper stops as a broken install naming it" "no helper: rc=$RC err='$ERR'"

# Several points in one run: each point's rows are exactly what its own run
# prints, in operand order, and the exit is the largest per-point status. The
# fixture gives the points every outcome: a run list with a command and a skill
# step, a park, a skip, a degraded list, an empty point, and a list that fails
# its point alone.
reset_layers
printf '#!/bin/sh\nexit 0\n' >"$bin/fixture-tool"
chmod +x "$bin/fixture-tool"
cat_entry "$tracked_cat" tool "kind: command" "target: fixture-tool" "args: --a b"
cat_entry "$tracked_cat" lint "kind: command" "target: no-such-tool"
cat_entry "$tracked_cat" chained "kind: skill" "target: self-review" "hosting: continue"
printf 'steps_pre_ci: [tool, polish, chained]\nsteps_pre_pr: [lint]\nsteps_pre_ready_flip: [tool, tool]\n' >"$tracked_cfg"
printf 'steps_post_pr: [ghost, tool]\n' >"$adopter_cfg"
printf 'steps_convergence: notalist\n' >"$mlocal_cfg"
for att in --unattended --attended; do
  want=""
  want_rc=0
  for p in $WIRED; do
    OUT=$(run "$p" --explain "$att" 2>/dev/null)
    RC=$?
    [ -z "$OUT" ] || want="$want$OUT
"
    [ "$RC" -le "$want_rc" ] || want_rc=$RC
  done
  # shellcheck disable=SC2086 # the point list is meant to word-split
  capture $WIRED --explain "$att"
  [ "$RC" = "$want_rc" ] && [ "$OUT
" = "$want" ]
  verdict "several points in one run print each point's own rows, exit the largest status ($att)" \
    "multi-point $att: rc=$RC want_rc=$want_rc out='$OUT' want='$want' err='$ERR'"
done
[ "$want_rc" = 4 ] && printf '%s' "$want" | grep -q "^ask${TAB}lint${TAB}pre-pr${TAB}" \
  && printf '%s' "$want" | grep -q "^run${TAB}polish${TAB}convergence${TAB}core${TAB}"
verdict "the multi-point fixture covers a failing point, an ask, and a degraded list" "multi-point fixture: rc=$want_rc rows='$want'"
capture post-pr pre-ci --explain --unattended
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | cut -f2,3 | tr '\t\n' '  ')" = "ghost post-pr tool post-pr tool pre-ci polish pre-ci chained pre-ci " ]
verdict "several points print in operand order" "operand order: rc=$RC out='$OUT'"
capture pre-ci post-pr --explain --unattended
case $ERR in
  *"ghost"*"skips"*) ok "a point's skip warning is still printed in a multi-point run" ;;
  *) fail "multi-point run lost the skip warning: err='$ERR'" ;;
esac
for bad in "pre-ci post-merge --explain --unattended" "pre-ci pre-ci --explain --unattended" \
  "pre-ci post-pr --unattended" "pre-ci post-pr --check --unattended" \
  "pre-ci post-pr --explain --check --attended" \
  "pre-ci post-pr --prefix" "pre-ci post-pr --preamble"; do
  # shellcheck disable=SC2086 # the argument list is meant to word-split
  capture $bad
  [ "$RC" = 2 ] && [ -z "$OUT" ] || fail "multi-point usage '$bad': rc=$RC out='$OUT'"
done
ok "several points refuse an unwired or repeated point, a run without --explain, an attended check, and the render modes"
# Each point's own diagnostics in a multi-point run are those its single run
# prints, under its own name. The fixture keeps the shared reads silent, so
# every line a single run prints under its point's name is that point's own.
some_diag=0
for att in --unattended --attended; do
  # shellcheck disable=SC2086 # the point list is meant to word-split
  run $WIRED --explain "$att" >/dev/null 2>"$tmp/multi-err"
  for p in $WIRED; do
    run "$p" --explain "$att" >/dev/null 2>"$tmp/single-err"
    ! grep -q "^resolve-steps: $p: " "$tmp/single-err" || some_diag=1
    [ "$(grep "^resolve-steps: $p: " "$tmp/multi-err")" = "$(grep "^resolve-steps: $p: " "$tmp/single-err")" ] \
      || fail "multi-point $att: $p's diagnostics differ: multi='$(grep "^resolve-steps: $p: " "$tmp/multi-err")' single='$(grep "^resolve-steps: $p: " "$tmp/single-err")'"
  done
done
[ "$some_diag" = 1 ] || fail "multi-point diagnostics: the fixture produced no per-point diagnostic to compare"
ok "several points print each point's own diagnostics as its single run does"
for bad in '' 'pre-ci post-pr' 'pre-ci '; do
  capture "$bad" --explain --unattended
  [ "$RC" = 2 ] && [ -z "$OUT" ] || fail "point operand '$bad': rc=$RC out='$OUT'"
  capture pre-ci "$bad" --explain --unattended
  [ "$RC" = 2 ] && [ -z "$OUT" ] || fail "second point operand '$bad': rc=$RC out='$OUT'"
done
ok "an empty point operand, or one carrying a blank, is a usage error"
# An unwired point reads no catalog outside check mode.
calls="$tmp/catalog-calls"
cstub="$tmp/cstub"
mkdir -p "$cstub/scripts"
cp "$repo_root"/scripts/*.sh "$cstub/scripts/"
ln -s "$repo_root/doctrine" "$cstub/doctrine"
mv "$cstub/scripts/resolve-catalog.sh" "$cstub/scripts/resolve-catalog.real.sh"
# shellcheck disable=SC2016 # the stub expands its own arguments
printf '#!/bin/bash\necho "$*" >>%q\nexec "$(dirname "$0")/resolve-catalog.real.sh" "$@"\n' "$calls" >"$cstub/scripts/resolve-catalog.sh"
chmod +x "$cstub/scripts/resolve-catalog.sh"
rm -f "$calls"
RS_SAVED=$RS
RS="$cstub/scripts/resolve-steps.sh"
capture post-merge --unattended
cu_rc=$RC
cu_calls=$(grep -c . "$calls" 2>/dev/null)
capture post-merge --check --unattended
RS=$RS_SAVED
[ "$cu_rc" = 0 ] && [ "${cu_calls:-0}" = 0 ] && [ "$RC" = 0 ] && [ "$(grep -c . "$calls" 2>/dev/null)" -ge 1 ]
verdict "an unwired point reads the catalog only in check mode" "unwired reads: rc=$cu_rc then $RC calls='$(cat "$calls" 2>/dev/null)'"

# A broken shared read fails every point: no rows at all.
printf 'steps:\n  - id: tool\n  bad indent\n' >"$tracked_cat"
capture pre-ci post-pr --explain --unattended
[ "$RC" = 4 ] && [ -z "$OUT" ] && case $ERR in *"resolve-steps: pre-ci,post-pr: "*) true ;; *) false ;; esac
verdict "a malformed repo-tracked catalog fails a multi-point run with no rows, named for every point" "multi-point shared failure: rc=$RC out='$OUT' err='$ERR'"
# A shared read's warning prints once per run, under every point's name.
reset_layers
printf 'review_sequence: [polish]\n' >"$adopter_cfg"
capture pre-ci post-pr --explain --unattended
[ "$(printf '%s\n' "$ERR" | grep -c 'sets review_sequence')" = 1 ] \
  && printf '%s\n' "$ERR" | grep -q "^resolve-steps: pre-ci,post-pr: warning: the adopter layer sets review_sequence"
verdict "a shared read's warning prints once, named for every point" "multi-point shared warning: rc=$RC err='$ERR'"
reset_layers
# A failed shared config read names every key it read.
gstub="$tmp/gstub"
mkdir -p "$gstub/scripts"
cp "$repo_root"/scripts/*.sh "$gstub/scripts/"
ln -s "$repo_root/doctrine" "$gstub/doctrine"
printf '#!/bin/sh\nexit 7\n' >"$gstub/scripts/config-get.sh"
RS_SAVED=$RS
RS="$gstub/scripts/resolve-steps.sh"
capture pre-ci post-pr --explain --unattended
RS=$RS_SAVED
[ "$RC" = 5 ] && [ -z "$OUT" ] && case $ERR in *"config-get exited 7 reading review_sequence steps_pre_ci steps_post_pr "*) true ;; *) false ;; esac
verdict "a failed shared config read exits 5 naming every key read" "shared config failure: rc=$RC out='$OUT' err='$ERR'"

# A skill whose frontmatter sets disable-model-invocation cannot run from any
# worker (the Skill tool refuses it), so its step is refused: the row's token
# is `refuse`, its location the file, the diagnostic naming the flag and the
# file; the point then takes the missing-step matrix, except that a refused
# step is never skipped: where the matrix would skip, the point parks.
reset_layers
gate_skill() {
  # gate_skill <file> <frontmatter line>...
  mkdir -p "$(dirname "$1")"
  f=$1
  shift
  {
    printf -- '---\nname: gated\n'
    for l in "$@"; do printf '%s\n' "$l"; done
    printf -- '---\n\n# Gated\n'
  } >"$f"
}
gated="$claude/skills/gated/SKILL.md"
gate_skill "$gated" 'disable-model-invocation: true'
cat_entry "$tracked_cat" s-gated "kind: skill" "target: gated"
printf 'steps_pre_pr: [s-gated, polish]\n' >"$tracked_cfg"
capture pre-pr --explain --unattended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^refuse${TAB}s-gated${TAB}pre-pr${TAB}repo-tracked${TAB}repo-tracked${TAB}gated${TAB}.*${TAB}$gated${TAB}-${TAB}-${TAB}-\$" \
  && printf '%s\n' "$OUT" | grep -q "^park${TAB}polish${TAB}"
verdict "a skill step whose target sets disable-model-invocation prints a refuse row carrying the file, the point parking" "refused skill row: rc=$RC out='$OUT' err='$ERR'"
case $ERR in
  *"refuse: step 's-gated'"*"disable-model-invocation: true"*"$gated"*"parks"*) ok "the refusal diagnostic names the flag and the file" ;;
  *) fail "the refusal diagnostic must name the flag and the file: err='$ERR'" ;;
esac
capture pre-pr --check --unattended
[ "$RC" != 0 ] && [ "$RC" != 2 ]
verdict "--check fails on a refused skill step" "--check on a refused step: rc=$RC err='$ERR'"
capture pre-pr --explain --attended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^refuse${TAB}s-gated${TAB}" && printf '%s\n' "$OUT" | grep -q "^ask${TAB}polish${TAB}"
verdict "attended, a refused step asks like any step that does not resolve" "attended refusal: rc=$RC out='$OUT'"
# An adopter list skips a step that does not resolve unattended; a refused one
# parks the point instead, so check mode fails too.
printf 'steps_pre_pr: [s-gated, polish]\n' >"$adopter_cfg"
rm -f "$tracked_cfg"
capture pre-pr --explain --unattended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^refuse${TAB}s-gated${TAB}pre-pr${TAB}adopter${TAB}" \
  && printf '%s\n' "$OUT" | grep -q "^park${TAB}polish${TAB}"
verdict "an adopter list parks on a refused step where it would skip a missing one" "adopter refusal: rc=$RC out='$OUT' err='$ERR'"
capture pre-pr --check --unattended
[ "$RC" = 1 ]
verdict "--check fails on a refused step even where an adopter skip would pass" "--check adopter refusal: rc=$RC err='$ERR'"
# on-failure: continue makes a flagged step an ordinary non-resolving one,
# which the adopter list then skips.
cat_entry "$mlocal_cat" s-gated "supersede: true" "kind: skill" "target: gated" "on-failure: continue"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "$(printf 'skip\ts-gated\nrun\tpolish')" ]
verdict "a flagged step declaring on-failure: continue takes the adopter skip" "flagged continue: rc=$RC out='$OUT' err='$ERR'"
rm -f "$mlocal_cat"
rm -f "$adopter_cfg"
printf 'steps_pre_pr: [s-gated]\n' >"$tracked_cfg"
# Only a true value in the frontmatter refuses.
for fm in 'disable-model-invocation: True' 'disable-model-invocation: "true"' "disable-model-invocation: 'true'" \
  'disable-model-invocation:   true   # gated'; do
  gate_skill "$gated" "$fm"
  capture pre-pr --unattended
  [ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-gated" ] || fail "frontmatter '$fm' should refuse: rc=$RC out='$OUT'"
done
printf -- '---\r\nname: gated\r\ndisable-model-invocation: true\r\n---\r\n' >"$gated"
capture pre-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-gated" ] || fail "a CRLF frontmatter should refuse: rc=$RC out='$OUT'"
for fm in 'disable-model-invocation: false' 'user-invocable: false' '  disable-model-invocation: true' 'disable-model-invocation: trueish'; do
  gate_skill "$gated" "$fm"
  capture pre-pr --unattended
  [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}s-gated" ] || fail "frontmatter '$fm' should run: rc=$RC out='$OUT' err='$ERR'"
done
printf '# Gated\n\ndisable-model-invocation: true\n' >"$gated"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}s-gated" ] || fail "the flag outside a frontmatter block should run: rc=$RC out='$OUT'"
printf -- '---\nname: gated\n---\ndisable-model-invocation: true\n' >"$gated"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "run${TAB}s-gated" ] || fail "the flag after the frontmatter closes should run: rc=$RC out='$OUT'"
printf '\357\273\277---\nname: gated\ndisable-model-invocation: true\n---   \n' >"$gated"
capture pre-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-gated" ] || fail "a BOM and trailing blanks on the delimiters should still refuse: rc=$RC out='$OUT'"
ok "only a true disable-model-invocation inside the frontmatter refuses"
# A skill file no worker can read cannot run either, so it is refused, never
# read as unflagged.
gate_skill "$gated" 'disable-model-invocation: true'
chmod 000 "$gated"
if [ -r "$gated" ]; then
  ok "skipped: an unreadable-file case needs a non-root user"
else
  capture pre-pr --unattended
  [ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-gated" ] && case $ERR in *"cannot be read"*) true ;; *) false ;; esac
  verdict "an unreadable skill file is refused" "unreadable skill file: rc=$RC out='$OUT' err='$ERR'"
fi
chmod 644 "$gated"
# Every skill lookup rule is judged: a command file and a planwright-namespaced
# skill carrying the flag are refused the same way.
rm -rf "$claude/skills/gated"
gate_skill "$claude/commands/gated.md" 'disable-model-invocation: true'
capture pre-pr --unattended
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-gated" ] || fail "a command file carrying the flag should refuse: rc=$RC out='$OUT'"
cp "$core/skills/self-review/SKILL.md" "$tmp/self-review.keep"
gate_skill "$core/skills/self-review/SKILL.md" 'disable-model-invocation: true'
cat_entry "$tracked_cat" s-pw-gated "kind: skill" "target: planwright:self-review"
printf 'steps_pre_pr: [s-pw-gated]\n' >"$tracked_cfg"
capture pre-pr --unattended
cp "$tmp/self-review.keep" "$core/skills/self-review/SKILL.md"
[ "$RC" = 1 ] && [ "$OUT" = "refuse${TAB}s-pw-gated" ] || fail "a planwright-namespaced skill carrying the flag should refuse: rc=$RC out='$OUT'"
ok "a command file and a namespaced skill carrying the flag are refused"
# A skill step whose target resolves to no file is refused the same way, so an
# unattended run never drops it silently: a machine-local list skips it only
# when its entry declares on-failure: continue.
rm -f "$claude/commands/gated.md"
cat_entry "$mlocal_cat" s-gone "kind: skill" "target: panel-review"
printf 'steps_pre_pr: [s-gone, polish]\n' >"$mlocal_cfg"
rm -f "$tracked_cfg"
capture pre-pr --explain --unattended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^refuse${TAB}s-gone${TAB}pre-pr${TAB}machine-local${TAB}machine-local${TAB}panel-review${TAB}.*${TAB}-\$" \
  && printf '%s\n' "$OUT" | grep -q "^park${TAB}polish${TAB}"
verdict "a skill step whose target resolves to no file prints a refuse row" "missing skill target: rc=$RC out='$OUT' err='$ERR'"
case $ERR in
  *"refuse: step 's-gone'"*"'panel-review' resolves to no file (looked under: "*"$claude/commands, $claude/skills"*) ok "the refusal names the missing target and where it looked" ;;
  *) fail "the missing-target refusal must name the target and the paths looked at: err='$ERR'" ;;
esac
capture pre-pr --check --unattended
[ "$RC" = 1 ]
verdict "--check fails on a missing skill target where a machine-local skip would pass" "--check missing target: rc=$RC err='$ERR'"
rm -f "$mlocal_cat"
cat_entry "$mlocal_cat" s-gone "kind: skill" "target: panel-review" "on-failure: continue"
capture pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "$(printf 'skip\ts-gone\nrun\tpolish')" ]
verdict "a missing skill target whose entry declares on-failure: continue takes the matrix's skip" "on-failure continue: rc=$RC out='$OUT' err='$ERR'"
capture pre-pr --check --unattended
[ "$RC" = 0 ]
verdict "--check passes a declared-continue skip as it passes any machine-local skip" "--check continue skip: rc=$RC err='$ERR'"
rm -f "$mlocal_cat" "$mlocal_cfg"
# The flag is read only from a location that passed the control-byte screen,
# so a refused row never prints a C0 byte: a planwright skills root carrying
# a tab leaves the flagged skill an ordinary non-resolving step.
skroot="$tmp/sk$(printf '\t')root"
gate_skill "$skroot/gated/SKILL.md" 'disable-model-invocation: true'
cat_entry "$tracked_cat" s-pw-ctl "kind: skill" "target: planwright:gated"
printf 'steps_pre_pr: [s-pw-ctl]\n' >"$tracked_cfg"
capture PLANWRIGHT_SKILLS_ROOT="$skroot" pre-pr --explain --unattended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^park${TAB}s-pw-ctl${TAB}" \
  && [ "$(printf '%s\n' "$OUT" | awk -F"$TAB" '{ print NF }')" = 16 ]
verdict "a flagged skill under a control-byte root never prints that root in a refused row" "control-byte refusal: rc=$RC out='$OUT' err='$ERR'"
rm -f "$tracked_cfg"
# A lookup root the screen passes over is a root the host could not search,
# so a bare skill found under no other root is ordinary non-resolution, never
# a refusal claiming the file is absent.
mkdir -p "$skroot/hidden"
printf 'x\n' >"$skroot/hidden/SKILL.md"
cat_entry "$mlocal_cat" s-hidden "kind: skill" "target: hidden"
printf 'steps_pre_pr: [s-hidden]\n' >"$mlocal_cfg"
capture PLANWRIGHT_SKILLS_ROOT="$skroot" pre-pr --unattended
[ "$RC" = 0 ] && [ "$OUT" = "skip${TAB}s-hidden" ]
verdict "a bare skill only under a screened-out root skips, never refuses" "screened root: rc=$RC out='$OUT' err='$ERR'"
rm -f "$mlocal_cat" "$mlocal_cfg"
# The diagnostic names the lookup roots, not one path per root, so a
# longest-legal skill name keeps the warning inside step-record's warning
# bound (TEXT_MAX), which a completion record must accept.
long=$(printf 'a%.0s' $(seq 1 64))
cat_entry "$tracked_cat" s-long "kind: skill" "target: $long"
printf 'steps_pre_pr: [s-long]\n' >"$tracked_cfg"
capture pre-pr --unattended
wmax=$(sed -n 's/^TEXT_MAX=\([0-9]*\).*/\1/p' "$repo_root/scripts/step-record-shell.sh")
wline=$(printf '%s\n' "$ERR" | grep "refuse: step 's-long'")
wlen=$(printf '%s\n' "$wline" | awk '{ print length($0) }')
# The root list's length is the fixture TMPDIR's (a long per-user directory on
# macOS), not the skill name's, so the "well inside" margin measures the rest.
rlen=$(printf '%s\n' "$wline" | sed -n 's/.*(looked under: \([^)]*\)).*/\1/p' | awk '{ print length($0) }')
[ "$RC" = 1 ] && [ -n "$wmax" ] && [ -n "$wlen" ] && [ -n "$rlen" ] && [ "$rlen" -gt 0 ] \
  && [ $((wlen - rlen)) -lt $((wmax / 2)) ] && [ "$wlen" -le "$wmax" ]
verdict "a longest-name missing-target warning stays well inside step-record's bound" "long-name warning: len=$wlen roots=$rlen max=$wmax err='$ERR'"
rm -f "$tracked_cfg"
# Several points check in one run, the pre-flight's form: a refusal at any
# point fails the run, even from a machine-local list, and a clean set passes.
rm -f "$tracked_cfg"
printf 'steps_pre_pr: [s-gated]\n' >"$mlocal_cfg"
capture pre-implementation pre-ci convergence pre-pr post-pr --explain --check --unattended
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q "^refuse${TAB}s-gated${TAB}pre-pr${TAB}" \
  && printf '%s\n' "$OUT" | grep -q "^run${TAB}polish${TAB}convergence${TAB}"
verdict "a several-point check fails on a refusal at any point" "several-point check: rc=$RC out='$OUT' err='$ERR'"
rm -f "$mlocal_cfg"
capture pre-implementation pre-ci convergence pre-pr post-pr --explain --check --unattended
[ "$RC" = 0 ]
verdict "a several-point check passes when every point resolves" "several-point clean check: rc=$RC out='$OUT' err='$ERR'"
reset_layers

# =============================================================================
# 16. The expensive-check fields and quota-handling's fields (REQ-B1.7,
#     REQ-I1.11, REQ-J1.3).
# =============================================================================
# A command step declaring pool, paths, and refire resolves in both lists that
# may carry a re-fire step, and --explain prints the three after the location.
reset_layers
cat_entry "$tracked_cat" gate "kind: command" "target: fixture-tool" "pool: host-gate" \
  "paths: . scripts/a_b.sh tests/" "refire: post-pr"
cat_entry "$tracked_cat" lint "kind: command" "target: fixture-tool" "pool: host-gate"
printf 'steps_pre_ci: [gate, lint]\nsteps_pre_pr: [gate]\n' >"$tracked_cfg"
capture pre-ci pre-pr --explain --check --unattended
{ [ "$RC" = 0 ] \
  && printf '%s\n' "$OUT" | grep -qx "run${TAB}gate${TAB}pre-ci${TAB}.*${TAB}$bin/fixture-tool${TAB}host-gate${TAB}. scripts/a_b.sh tests/${TAB}post-pr" \
  && printf '%s\n' "$OUT" | grep -qx "run${TAB}gate${TAB}pre-pr${TAB}.*${TAB}$bin/fixture-tool${TAB}host-gate${TAB}. scripts/a_b.sh tests/${TAB}post-pr" \
  && printf '%s\n' "$OUT" | grep -qx "run${TAB}lint${TAB}pre-ci${TAB}.*${TAB}$bin/fixture-tool${TAB}host-gate${TAB}-${TAB}-"; }
verdict "REQ-I1.11: a pooled, path-declaring re-fire step resolves at pre-ci and pre-pr, --explain printing pool, paths, and re-fire" "re-fire step at pre-ci/pre-pr: rc=$RC out='$OUT' err='$ERR'"
# Every other list refuses it, the flip-point lists included, by the layer
# that placed it.
for p in pre-implementation convergence post-pr pre-ready-flip pre-spec-ready-flip; do
  printf 'steps_%s: [gate]\n' "${p//-/_}" >"$tracked_cfg"
  capture "$p" --unattended
  { [ "$RC" = 4 ] && printf '%s' "$ERR" | grep -q "re-fire step is listed only in steps_pre_ci or steps_pre_pr"; } \
    || fail "REQ-I1.11: a re-fire step in steps_${p//-/_}: rc=$RC (want 4) err='$ERR'"
done
ok "REQ-I1.11: a re-fire step in any list but steps_pre_ci or steps_pre_pr is malformed (exit 4 in repo-tracked)"
# A personal list that misplaces a shared re-fire step degrades to the core
# list; a shared list that places a personal re-fire step drops that entry for
# the list.
rm -f "$tracked_cfg"
printf 'steps_post_pr: [gate]\n' >"$mlocal_cfg"
capture post-pr --unattended
{ [ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'machine-local'; }
verdict "REQ-C1.5: a machine-local list misplacing a re-fire step degrades to the core default" "machine-local misplaced re-fire: rc=$RC out='$OUT' err='$ERR'"
capture post-pr --check --unattended
[ "$RC" = 1 ]
verdict "REQ-H1.3: the degraded list fails check mode" "machine-local misplaced re-fire check: rc=$RC"
rm -f "$mlocal_cfg"
printf 'steps_convergence: [gate]\n' >"$adopter_cfg"
capture convergence --unattended
{ [ "$RC" = 0 ] && [ "$OUT" = "run${TAB}polish" ] && printf '%s' "$ERR" | grep 'malformed' | grep -q 'adopter'; }
verdict "REQ-C1.5: an adopter list misplacing a re-fire step degrades to the core default" "adopter misplaced re-fire: rc=$RC out='$OUT' err='$ERR'"
rm -f "$adopter_cfg" "$tracked_cat"
for layer in adopter machine-local; do
  rm -f "$adopter_cat" "$mlocal_cat"
  if [ "$layer" = adopter ]; then cat_f=$adopter_cat; else cat_f=$mlocal_cat; fi
  cat_entry "$cat_f" gate "kind: command" "target: fixture-tool" "paths: ." "refire: post-pr"
  printf 'steps_post_pr: [gate]\n' >"$tracked_cfg"
  capture post-pr --unattended
  { [ "$RC" = 1 ] && [ "$OUT" = "park${TAB}gate" ] && printf '%s' "$ERR" | grep 'where this list places it' | grep -q "$layer"; } \
    || fail "REQ-C1.5: a shared list placing a $layer re-fire step: rc=$RC out='$OUT' err='$ERR'"
done
ok "REQ-C1.5: a shared list placing an adopter or machine-local re-fire step drops the entry for that list"
# Each quota-handling field is a known field, its value unjudged here.
reset_layers
cat_entry "$tracked_cat" q-vendor "kind: prompt" "target: p" "vendor: cubic"
cat_entry "$tracked_cat" q-control "kind: prompt" "target: p" "control: anything at all"
cat_entry "$tracked_cat" q-limit "kind: prompt" "target: p" "on-limit: alternate q-vendor"
cat_entry "$tracked_cat" q-moves "kind: command" "target: fixture-tool" "moves-head: true"
cat_entry "$tracked_cat" q-final "kind: skill" "target: polish" "final-head: true"
cat_entry "$tracked_cat" q-drains "kind: command" "target: fixture-tool" "drains: q-final"
printf 'steps_post_pr: [q-vendor, q-control, q-limit, q-moves, q-final, q-drains]\n' >"$tracked_cfg"
capture post-pr --check --unattended
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c "^run${TAB}q-")" = 6 ]
verdict "REQ-J1.3: each quota-handling field is accepted as a known field" "quota-handling fields: rc=$RC out='$OUT' err='$ERR'"
reset_layers

# A broken install whose echo-safety.sh is a directory: bash would source it,
# fail, and run on with the sanitizer undefined; it exits 5 instead.
bi_dir="$tmp/broken-install"
mkdir "$bi_dir" || exit 1 # not-a-lock: a fresh fixture directory under the test tmp
cp -R "$here/../scripts" "$bi_dir/"
rm -f "$bi_dir/scripts/echo-safety.sh"
mkdir "$bi_dir/scripts/echo-safety.sh"
bi_rc=0
bi_err=$(/bin/bash "$bi_dir/scripts/resolve-steps.sh" convergence --explain --unattended 2>&1 >/dev/null) || bi_rc=$?
rm -rf "$bi_dir"
case "$bi_rc:$bi_err" in
  "5:"*"echo-safety.sh is missing or unreadable (broken install)"*) ok "an echo-safety.sh directory is refused as a broken install (exit 5)" ;;
  *) fail "an echo-safety.sh directory: rc=$bi_rc err='$bi_err', expected the broken-install refusal" ;;
esac

# 14. --check-env: a PLANWRIGHT_STEP_* name outside the documented set is
# refused with its right spelling.
ce_rc=0
ce_err=$(env PLANWRIGHT_STEP_PR_NUMBER=7 PLANWRIGHT_STEP_UNIT_KIND=flight PLANWRIGHT_STEP_POOL_HOLD=gate:1 \
  /bin/bash "$RS" --check-env 2>&1) || ce_rc=$?
[ "$ce_rc" -eq 0 ] && [ -z "$ce_err" ]
verdict "--check-env passes when every PLANWRIGHT_STEP_* name is documented" "--check-env documented: rc=$ce_rc err='$ce_err'"
for pair in SPEC_ID:SPEC TASK_ID:TASK_IDS TASK:TASK_IDS PR:PR_NUMBER BASE:BASE_BRANCH; do
  bad=${pair%%:*} want=${pair#*:}
  ce_rc=0
  ce_err=$(env "PLANWRIGHT_STEP_$bad=1" /bin/bash "$RS" --check-env 2>&1) || ce_rc=$?
  case "$ce_rc:$ce_err" in
    "6:"*"PLANWRIGHT_STEP_$bad"*"PLANWRIGHT_STEP_$want"*) ok "--check-env refuses PLANWRIGHT_STEP_$bad and names PLANWRIGHT_STEP_$want" ;;
    *) fail "--check-env PLANWRIGHT_STEP_$bad: rc=$ce_rc err='$ce_err'" ;;
  esac
done
ce_rc=0
ce_err=$(env PLANWRIGHT_STEP_UNIT=x /bin/bash "$RS" --check-env 2>&1) || ce_rc=$?
case "$ce_rc:$ce_err" in
  "6:"*"PLANWRIGHT_STEP_UNIT"*"PLANWRIGHT_STEP_UNIT_KIND"*"PLANWRIGHT_STEP_WORKTREE"*) ok "--check-env refuses an unmapped name and lists the documented set" ;;
  *) fail "--check-env PLANWRIGHT_STEP_UNIT: rc=$ce_rc err='$ce_err'" ;;
esac
for combo in "--owner 5" "--pool p" "convergence" "--explain" "--preamble" "--unattended"; do
  ce_rc=0
  # shellcheck disable=SC2086 # the combo is a deliberate word list
  ce_err=$(env /bin/bash "$RS" --check-env $combo 2>&1) || ce_rc=$?
  [ "$ce_rc" -eq 2 ]
  verdict "--check-env with '$combo' is a usage error" "--check-env $combo: rc=$ce_rc err='$ce_err'"
done

if [ "$failures" -ne 0 ]; then
  echo "FAIL: resolve-steps ($failures failure(s))" >&2
  exit 1
fi
echo "PASS: resolve-steps"
