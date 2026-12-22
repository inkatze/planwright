#!/bin/bash
# Tests for scripts/builder-guards.sh — the testable detection core of the
# builder skill (Task 16). Covers stack detection (REQ-G1.2), data-driven
# catalog extensibility (REQ-G1.5), and the dogfood loop (REQ-G1.7): the
# builder run against planwright itself reproduces the core guard set Task 2
# wired into mise.toml + .github/workflows/ci.yml.
#
# Portable bash 3.2 floor; runs under /bin/bash in CI (REQ-K1.5).
set -u
unset CDPATH
# The fixtures' git calls and the detection's own must not follow a selector
# inherited from a hook into the invoking repository.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/builder-guards.sh"
CATALOG="$REPO_ROOT/config/guard-catalog.yaml"

failures=0
pass() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
assert_exit() {
  # assert_exit <label> <expected> <actual>
  if [ "$2" -eq "$3" ]; then pass "$1"; else fail "$1 (expected exit $2, got $3)"; fi
}

if [ ! -x "$SCRIPT" ]; then
  echo "FAIL: builder-guards.sh missing or not executable at $SCRIPT" >&2
  exit 1
fi
if [ ! -f "$CATALOG" ]; then
  echo "FAIL: guard catalog missing at $CATALOG" >&2
  exit 1
fi

# emits <tool>? — true if the run output names a guard backed by <tool>.
# The output contract is tab-separated `<id>\t<category>\t<tool>` lines.
tools_of() { awk -F'\t' '{print $3}'; }
ids_of() { awk -F'\t' '{print $1}'; }

# ---------------------------------------------------------------------------
# 1. Dogfood (REQ-G1.7): --core against planwright reproduces Task 2's guards.
# ---------------------------------------------------------------------------
core_out="$(/bin/bash "$SCRIPT" --core "$REPO_ROOT" 2>/dev/null)"
assert_exit "dogfood run exits clean" 0 $?
core_tools="$(printf '%s\n' "$core_out" | tools_of)"

# Each universal core guard Task 2 established must be recommended.
for t in shfmt shellcheck markdownlint yamllint jq shell-test-runner \
  gitleaks conventional-commits github-actions; do
  if printf '%s\n' "$core_tools" | grep -qx "$t"; then
    pass "dogfood recommends core guard: $t"
  else
    fail "dogfood missing core guard: $t"
  fi
done

# planwright is shell and docs plus the panel mod's TypeScript: the one
# type-checker that fires is TypeScript's (proving detection is real, not a
# fixed checklist).
checkers=$(printf '%s\n' "$core_out" | awk -F'\t' '$2 == "type-checker" { print $1 }')
if [ "$checkers" = "typecheck-ts" ]; then
  pass "dogfood recommends exactly the TypeScript type-checker the mod's files call for"
else
  fail "dogfood type-checkers are '$checkers', expected only typecheck-ts"
fi

# ---------------------------------------------------------------------------
# 1b. Breadth: the release-tagging dimension (Task 3, REQ-G1.1) is surfaced by a
#     FULL (non-core) run and is advisory-only — it never joins the --core set.
# ---------------------------------------------------------------------------
full_out="$(/bin/bash "$SCRIPT" "$REPO_ROOT" 2>/dev/null)"
assert_exit "full (non-core) run exits clean" 0 $?
if printf '%s\n' "$full_out" | ids_of | grep -qx "release-tagging"; then
  pass "full run surfaces the release-tagging breadth dimension (REQ-G1.1)"
else
  fail "full run missing the release-tagging breadth dimension"
fi
# Advisory-only: a breadth guard carries category `breadth`, never a core one,
# and must be absent from the --core dogfood set (it is not a mechanical guard).
if printf '%s\n' "$full_out" | awk -F'\t' '$1=="release-tagging"{print $2}' | grep -qx "breadth"; then
  pass "release-tagging is categorized as an advisory breadth dimension"
else
  fail "release-tagging is not categorized breadth"
fi
if printf '%s\n' "$core_out" | ids_of | grep -qx "release-tagging"; then
  fail "release-tagging (breadth) wrongly appeared in the --core set"
else
  pass "release-tagging omitted from --core (advisory, not a mechanical guard)"
fi
# The breadth entries that carry a concrete category (`core: false` under
# breadth:) follow the same contract: surfaced by a full run under that
# category, never promoted into --core.
for spec in "pinned-action-freshness security" "test-time-budget budget" "cdpath-house-pattern house-pattern" \
  "script-invocation-house-pattern house-pattern" "count-versus-list linter" "test-vacuity linter" \
  "parallel-test-database breadth"; do
  bid=${spec% *}
  bcat=${spec#* }
  if printf '%s\n' "$full_out" | awk -F'\t' -v id="$bid" '$1==id{print $2}' | grep -qx "$bcat"; then
    pass "full run surfaces $bid as $bcat"
  else
    fail "full run missing $bid as $bcat (breadth entry with core: false)"
  fi
  if printf '%s\n' "$core_out" | ids_of | grep -qx "$bid"; then
    fail "$bid (breadth, core: false) wrongly appeared in the --core set"
  else
    pass "$bid omitted from --core"
  fi
done

# ---------------------------------------------------------------------------
# 2. Reproduction is grounded in Task 2's actual artifacts, not a constant:
#    every recommended core tool is verifiably wired in this repo.
# ---------------------------------------------------------------------------
wired() {
  # wired <tool> — is this guard actually present in planwright's wiring?
  case "$1" in
    shfmt | shellcheck | markdownlint | yamllint | gitleaks)
      # markdownlint ships as markdownlint-cli2; match the family.
      grep -Eq "^(${1}|${1}-cli2|${1}-cli) " "$REPO_ROOT/mise.toml"
      ;;
    jq) grep -q 'jq ' "$REPO_ROOT/mise.toml" ;;
    shell-test-runner) grep -q '\[tasks.test\]' "$REPO_ROOT/mise.toml" ;;
    conventional-commits) [ -x "$REPO_ROOT/scripts/check-commit-msgs.sh" ] ;;
    github-actions) ls "$REPO_ROOT"/.github/workflows/*.yml >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
for t in shfmt shellcheck markdownlint yamllint jq shell-test-runner \
  gitleaks conventional-commits github-actions; do
  if wired "$t"; then
    pass "core guard wired in planwright (Task 2): $t"
  else
    fail "recommended guard not actually wired in planwright: $t"
  fi
done

# ---------------------------------------------------------------------------
# 3. Stack detection (REQ-G1.2): a Python project gets the Python guard set.
# ---------------------------------------------------------------------------
# Bind every path the EXIT trap references before registering it: under
# `set -u` an early exit (signal, or a future unbound-variable abort) between
# here and the later mktemp assignments would otherwise make the trap itself
# fault on an unset var and mask the original failure. Empty values are inert
# under `rm -rf` with `-f`.
tmp_py="$(mktemp -d)"
tmp_md="" tmp_git="" tmp_ext="" tmp_bad="" tmp_jf="" tmp_bb="" tmp_zp="" tmp_empty="" tmp_zc="" tmp_wc=""
trap 'rm -rf "$tmp_py" "$tmp_md" "$tmp_git" "$tmp_ext" "$tmp_bad" "$tmp_jf" "$tmp_bb" "$tmp_zp" "$tmp_empty" "$tmp_zc" "$tmp_wc"' EXIT
: >"$tmp_py/app.py"
: >"$tmp_py/pyproject.toml"
py_tools="$(/bin/bash "$SCRIPT" --core "$tmp_py" 2>/dev/null | tools_of)"
if printf '%s\n' "$py_tools" | grep -qx "ruff"; then
  pass "python project detects ruff"
else
  fail "python project missing ruff"
fi
if printf '%s\n' "$py_tools" | grep -qx "mypy"; then
  pass "python project detects a type-checker (mypy)"
else
  fail "python project missing type-checker"
fi
# The full Python guard set, not just the linter/type-checker: the formatter
# (ruff-format) and the test runner (pytest) must fire too, so a regression
# that drops either is caught.
if printf '%s\n' "$py_tools" | grep -qx "ruff-format"; then
  pass "python project detects a formatter (ruff-format)"
else
  fail "python project missing formatter (ruff-format)"
fi
if printf '%s\n' "$py_tools" | grep -qx "pytest"; then
  pass "python project detects a test runner (pytest)"
else
  fail "python project missing test runner (pytest)"
fi
# A python-only dir has no shell, so shellcheck must NOT fire.
if printf '%s\n' "$py_tools" | grep -qx "shellcheck"; then
  fail "python-only project wrongly recommends shellcheck"
else
  pass "python-only project omits shellcheck (no .sh present)"
fi

# ---------------------------------------------------------------------------
# 4. Detection negative: a docs-only, non-git dir gets prose linting only.
# ---------------------------------------------------------------------------
tmp_md="$(mktemp -d)"
: >"$tmp_md/README.md"
md_out="$(/bin/bash "$SCRIPT" --core "$tmp_md" 2>/dev/null)"
md_tools="$(printf '%s\n' "$md_out" | tools_of)"
if printf '%s\n' "$md_tools" | grep -qx "markdownlint"; then
  pass "docs-only project detects markdownlint"
else
  fail "docs-only project missing markdownlint"
fi
for t in shellcheck shfmt ruff gitleaks github-actions conventional-commits; do
  if printf '%s\n' "$md_tools" | grep -qx "$t"; then
    fail "docs-only non-git project wrongly recommends $t"
  else
    pass "docs-only non-git project omits $t"
  fi
done

# ---------------------------------------------------------------------------
# 5. git-signalled guards: secret scan / commit lint / CI gate fire only in a
#    git work tree.
# ---------------------------------------------------------------------------
tmp_git="$(mktemp -d)"
: >"$tmp_git/run.sh"
(cd "$tmp_git" && git init -q && git config user.email t@t && git config user.name t) 2>/dev/null
git_tools="$(/bin/bash "$SCRIPT" --core "$tmp_git" 2>/dev/null | tools_of)"
for t in gitleaks conventional-commits github-actions; do
  if printf '%s\n' "$git_tools" | grep -qx "$t"; then
    pass "git project detects git-signalled guard: $t"
  else
    fail "git project missing git-signalled guard: $t"
  fi
done

# ---------------------------------------------------------------------------
# 6. Extensibility (REQ-G1.5): a new catalog entry fires with no script edit.
# ---------------------------------------------------------------------------
tmp_ext="$(mktemp -d)"
cp "$CATALOG" "$tmp_ext/catalog.yaml"
cat >>"$tmp_ext/catalog.yaml" <<'YAML'
  - id: lint-proto
    category: linter
    tool: buf
    detect: "*.proto"
    core: true
YAML
: >"$tmp_ext/svc.proto"
ext_tools="$(PLANWRIGHT_GUARD_CATALOG="$tmp_ext/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_ext" 2>/dev/null | tools_of)"
if printf '%s\n' "$ext_tools" | grep -qx "buf"; then
  pass "adopter-added catalog entry fires without editing the script"
else
  fail "adopter-added catalog entry did not fire"
fi

# ---------------------------------------------------------------------------
# 6b. Overlay merge (Task 5, REQ-D1.1 / REQ-B1.3): with NO explicit --catalog
#     override, the default path reads the guard catalog THROUGH the overlay
#     merge resolver (scripts/resolve-catalog.sh), so a repo-tracked overlay
#     guard (<repo>/.claude/catalogs/guard-catalog.yaml) is unioned onto the
#     shipped core seed rather than replacing it.
# ---------------------------------------------------------------------------
tmp_ovl="$(mktemp -d)"
mkdir -p "$tmp_ovl/.claude/catalogs"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$tmp_ovl"
cat >"$tmp_ovl/.claude/catalogs/guard-catalog.yaml" <<'YAML'
guards:
  - id: overlay-extra
    category: linter
    tool: overlay-tool
    detect: "overlay-marker"
    core: true
YAML
: >"$tmp_ovl/overlay-marker"
: >"$tmp_ovl/probe.sh" # triggers the core shfmt guard so the union is observable
ovl_tools="$(PLANWRIGHT_REPO_ROOT="$tmp_ovl" \
  /bin/bash "$SCRIPT" --core "$tmp_ovl" 2>/dev/null | tools_of)"
if printf '%s\n' "$ovl_tools" | grep -qx "overlay-tool"; then
  pass "repo-tracked overlay guard merges through resolve-catalog (default path)"
else
  fail "repo-tracked overlay guard did not merge through the default path"
fi
if printf '%s\n' "$ovl_tools" | grep -qx "shfmt"; then
  pass "overlay merge unions onto the core seed (shfmt still present)"
else
  fail "overlay merge dropped the core seed (shfmt missing)"
fi
rm -rf "$tmp_ovl"

# ---------------------------------------------------------------------------
# 6c. Broken install (missing shipped seed): the default overlay path must
#     hard-fail loudly, not silently emit zero guards. resolve-catalog treats a
#     missing CORE seed as an absent layer (empty output, exit 0) — REQ-A1.4
#     governs overlays above core, not the framework's own seed — so without an
#     explicit seed check builder-guards would mask a broken install that the
#     pre-overlay single-layer read used to hard-fail (D-7).
# ---------------------------------------------------------------------------
tmp_seed="$(mktemp -d)"
mkdir -p "$tmp_seed/scripts"
cp "$REPO_ROOT/scripts/builder-guards.sh" "$REPO_ROOT/scripts/resolve-catalog.sh" \
  "$REPO_ROOT/scripts/resolve-overlay-root.sh" "$tmp_seed/scripts/"
# Deliberately omit config/guard-catalog.yaml (the shipped seed): a broken
# install. Pin every overlay layer to an absent location so the merge has no
# layer at all and resolve-catalog returns its empty/exit-0 result.
seed_err="$(PLANWRIGHT_ADOPTER_OVERLAY="$tmp_seed/no-adopter" \
  PLANWRIGHT_REPO_ROOT=none \
  /bin/bash "$tmp_seed/scripts/builder-guards.sh" --core "$tmp_seed" 2>&1 >/dev/null)"
seed_rc=$?
assert_exit "missing shipped seed hard-fails (broken install, not silent zero guards)" 1 "$seed_rc"
case "$seed_err" in
  *seed*) pass "broken install surfaces a clear stderr error naming the seed" ;;
  *) fail "broken install did not surface a clear seed error (got: $seed_err)" ;;
esac
rm -rf "$tmp_seed"

# ---------------------------------------------------------------------------
# 7. Usage hygiene: bad catalog path fails clean, not silently.
# ---------------------------------------------------------------------------
PLANWRIGHT_GUARD_CATALOG="/no/such/catalog.yaml" /bin/bash "$SCRIPT" --core "$REPO_ROOT" >/dev/null 2>&1
assert_exit "missing catalog file errors (non-zero)" 1 $?

# ---------------------------------------------------------------------------
# 8. Malformed catalog entry (missing/empty detect) degrades gracefully
#    (REQ-K1.7, REQ-G1.5): skip the bad entry with a warning, never crash the
#    whole run, and still emit the valid guards. A bare empty-array expansion
#    under `set -u` on the bash 3.2 floor would otherwise abort the script.
# ---------------------------------------------------------------------------
tmp_bad="$(mktemp -d)"
cat >"$tmp_bad/catalog.yaml" <<'YAML'
---
guards:
  - id: missing-detect
    category: linter
    tool: footool
    core: true
  - id: empty-detect
    category: linter
    tool: bartool
    detect: ""
    core: true
  - id: good-shell
    category: linter
    tool: shellcheck
    detect: "*.sh"
    core: true
YAML
: >"$tmp_bad/x.sh"
bad_out="$(PLANWRIGHT_GUARD_CATALOG="$tmp_bad/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_bad" 2>"$tmp_bad/err.txt")"
bad_rc=$?
assert_exit "malformed-detect entry does not crash the run" 0 "$bad_rc"
if printf '%s\n' "$bad_out" | tools_of | grep -qx "shellcheck"; then
  pass "valid guards still emitted past a malformed entry"
else
  fail "valid guard dropped by a malformed sibling entry"
fi
if printf '%s\n' "$bad_out" | tools_of | grep -qxE "footool|bartool"; then
  fail "malformed (detect-less) entry was wrongly emitted"
else
  pass "malformed (detect-less) entry omitted, not emitted"
fi
if grep -q "missing-detect" "$tmp_bad/err.txt" && grep -q "empty-detect" "$tmp_bad/err.txt"; then
  pass "skipped entries are named in a stderr warning (not silent)"
else
  fail "malformed entries skipped silently (no stderr warning naming them)"
fi
rm -rf "$tmp_bad"

# A guards entry missing category or tool is equally malformed: skip it with a
# warning rather than emitting a junk line with an empty field.
tmp_jf="$(mktemp -d)"
cat >"$tmp_jf/catalog.yaml" <<'YAML'
---
guards:
  - id: no-tool
    category: linter
    detect: "*.sh"
    core: true
  - id: no-category
    tool: sometool
    detect: "*.sh"
    core: true
  - id: good-shell
    category: linter
    tool: shellcheck
    detect: "*.sh"
    core: true
YAML
: >"$tmp_jf/x.sh"
jf_out="$(PLANWRIGHT_GUARD_CATALOG="$tmp_jf/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_jf" 2>"$tmp_jf/err.txt")"
assert_exit "missing category/tool does not crash" 0 $?
# No emitted line may have an empty category or tool column.
if printf '%s\n' "$jf_out" | awk -F'\t' 'NF<3 || $2=="" || $3=="" {bad=1} END{exit bad?0:1}'; then
  fail "a malformed entry emitted a line with an empty column"
else
  pass "no emitted guard line has an empty category/tool column"
fi
if printf '%s\n' "$jf_out" | tools_of | grep -qx "shellcheck"; then
  pass "valid guard still emitted past category/tool-less entries"
else
  fail "valid guard dropped by a category/tool-less sibling"
fi
if grep -q "no-tool" "$tmp_jf/err.txt" && grep -q "no-category" "$tmp_jf/err.txt"; then
  pass "category/tool-less entries named in a stderr warning"
else
  fail "category/tool-less entries skipped silently"
fi
rm -rf "$tmp_jf"

# A breadth entry is emitted unconditionally with category/tool columns, so it
# needs the same required-field guard as a guards entry: a breadth entry
# missing category or tool must be skipped with a warning, never emitted as a
# line with an empty column (REQ-K1.7, REQ-G1.5). Breadth entries legitimately
# carry no real detect signal, so detect is the one field not required of them.
tmp_bb="$(mktemp -d)"
cat >"$tmp_bb/catalog.yaml" <<'YAML'
---
breadth:
  - id: doc-coverage
    category: breadth
    tool: manual-doc-review
    detect: "manual"
  - id: broken-breadth
    category: breadth
    detect: "manual"
YAML
bb_out="$(PLANWRIGHT_GUARD_CATALOG="$tmp_bb/catalog.yaml" \
  /bin/bash "$SCRIPT" "$tmp_bb" 2>"$tmp_bb/err.txt")"
assert_exit "malformed breadth entry does not crash the run" 0 $?
if printf '%s\n' "$bb_out" | awk -F'\t' 'NF<3 || $2=="" || $3=="" {bad=1} END{exit bad?0:1}'; then
  fail "a malformed breadth entry emitted a line with an empty column"
else
  pass "no emitted breadth line has an empty category/tool column"
fi
if printf '%s\n' "$bb_out" | tools_of | grep -qx "manual-doc-review"; then
  pass "valid breadth entry still emitted past a malformed sibling"
else
  fail "valid breadth entry dropped by a malformed sibling"
fi
if grep -q "broken-breadth" "$tmp_bb/err.txt"; then
  pass "malformed breadth entry named in a stderr warning (not silent)"
else
  fail "malformed breadth entry skipped silently (no stderr warning)"
fi
rm -rf "$tmp_bb"

# A guards:/breadth: section whose entries do not parse (reflowed indentation,
# single-quoted scalars, inline comments — none of which the constrained reader
# supports) yields zero guards. That is almost always an adopter format mistake,
# so the reader warns loudly rather than emitting nothing silently (REQ-G1.5
# extensibility: a silent empty result is the worst failure mode for an adopter).
tmp_zp="$(mktemp -d)"
cat >"$tmp_zp/catalog.yaml" <<'YAML'
---
guards:
    - id: over-indented
      category: linter
      tool: shellcheck
      detect: "*.sh"
      core: true
YAML
: >"$tmp_zp/x.sh"
zp_err="$(PLANWRIGHT_GUARD_CATALOG="$tmp_zp/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_zp" 2>&1 >/dev/null)"
if printf '%s\n' "$zp_err" | grep -q "no entries parsed"; then
  pass "a guards section that parsed zero entries warns (not a silent empty result)"
else
  fail "zero-parse section produced no warning"
fi
# A genuinely empty catalog (no guards:/breadth: section at all) must NOT warn:
# zero guards is the correct answer there, not a format mistake.
tmp_empty="$(mktemp -d)"
printf -- '---\n' >"$tmp_empty/catalog.yaml"
ze_err="$(PLANWRIGHT_GUARD_CATALOG="$tmp_empty/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_zp" 2>&1 >/dev/null)"
if printf '%s\n' "$ze_err" | grep -q "no entries parsed"; then
  fail "a section-less catalog wrongly warned about zero entries"
else
  pass "a section-less catalog does not warn (zero guards is correct there)"
fi
rm -rf "$tmp_zp" "$tmp_empty"

# The zero-parse warning must catch the section header even when it carries a
# trailing inline comment (valid YAML the strict reader does not treat as a
# section start): the warning's detection is deliberately looser than the
# parser's so this silent-empty case still surfaces.
tmp_zc="$(mktemp -d)"
cat >"$tmp_zc/catalog.yaml" <<'YAML'
---
guards:  # an adopter left a comment on the section header
  - id: shell
    category: linter
    tool: shellcheck
    detect: "*.sh"
    core: true
YAML
: >"$tmp_zc/x.sh"
zc_err="$(PLANWRIGHT_GUARD_CATALOG="$tmp_zc/catalog.yaml" \
  /bin/bash "$SCRIPT" --core "$tmp_zc" 2>&1 >/dev/null)"
if printf '%s\n' "$zc_err" | grep -q "no entries parsed"; then
  pass "zero-parse warning fires even when the section header has an inline comment"
else
  fail "zero-parse warning missed a commented section header (silent empty)"
fi
rm -rf "$tmp_zc"

# ---------------------------------------------------------------------------
# 9. --help prints the usage block only, never leaking source code lines.
# ---------------------------------------------------------------------------
help_out="$(/bin/bash "$SCRIPT" --help 2>&1)"
assert_exit "--help exits clean" 0 $?
if printf '%s\n' "$help_out" | grep -q "Usage: builder-guards.sh"; then
  pass "--help shows the usage line"
else
  fail "--help missing the usage line"
fi
if printf '%s\n' "$help_out" | grep -qx "set -u"; then
  fail "--help leaks source code past the comment header"
else
  pass "--help does not leak source code"
fi

# ---------------------------------------------------------------------------
# 10. Usage faults exit 2 (the script header's exit contract: 0 success,
#     1 missing/unreadable catalog, 2 usage error). Distinct from the exit-1
#     path in section 7, these are caller mistakes, not runtime failures.
# ---------------------------------------------------------------------------
/bin/bash "$SCRIPT" --bogus-flag >/dev/null 2>&1
assert_exit "unknown option is a usage error" 2 $?
/bin/bash "$SCRIPT" --catalog >/dev/null 2>&1
assert_exit "--catalog with no argument is a usage error" 2 $?
PLANWRIGHT_GUARD_CATALOG="$CATALOG" /bin/bash "$SCRIPT" --core /no/such/target/dir >/dev/null 2>&1
assert_exit "missing target directory is a usage error" 2 $?
# A second positional argument is a caller mistake, not a silent last-wins
# (matches the repo convention, e.g. scripts/spec-validate.sh).
/bin/bash "$SCRIPT" /tmp /tmp >/dev/null 2>&1
assert_exit "a second positional argument is a usage error" 2 $?
# The flag form must carry a non-empty path: an empty value would otherwise
# fall back to the default catalog silently (e.g. --catalog "$UNSET_VAR").
/bin/bash "$SCRIPT" --catalog "" /tmp >/dev/null 2>&1
assert_exit "an empty --catalog path is a usage error" 2 $?
/bin/bash "$SCRIPT" --catalog= /tmp >/dev/null 2>&1
assert_exit "an empty --catalog= path is a usage error" 2 $?

# ---------------------------------------------------------------------------
# --worker-checks: the routine test and dependency commands of each detected
# stack, as worker_check_commands declarations, one per line.
# ---------------------------------------------------------------------------
tmp_wc="$(mktemp -d "${TMPDIR:-/tmp}/test-builder-guards-wc.XXXXXX")" || exit 1
wc_run() { PLANWRIGHT_REPO_ROOT=none PLANWRIGHT_ADOPTER_OVERLAY="$tmp_wc/no-adopter" /bin/bash "$SCRIPT" --worker-checks "$1" 2>/dev/null; }
wc_has() {
  # wc_has <label> <output> <declaration>
  if printf '%s\n' "$2" | grep -Fqx -- "$3"; then pass "$1"; else fail "$1: '$3' missing from: $2"; fi
}
mkdir -p "$tmp_wc/ex" "$tmp_wc/go/sub" "$tmp_wc/js" "$tmp_wc/rs" "$tmp_wc/none" "$tmp_wc/nested/.claude/worktrees/w"
: >"$tmp_wc/ex/mix.exs"
: >"$tmp_wc/go/go.mod"
: >"$tmp_wc/go/sub/a_test.go"
: >"$tmp_wc/js/package.json"
: >"$tmp_wc/rs/Cargo.toml"
: >"$tmp_wc/none/README.md"
: >"$tmp_wc/nested/.claude/worktrees/w/mix.exs"
# Detection reads only what git tracks: wc_git commits a fixture's files.
wc_git() { git -C "$1" init -q && git -C "$1" add -A; }
mkdir -p "$tmp_wc/py" "$tmp_wc/x" "$tmp_wc/vend/deps/dep" "$tmp_wc/vend/_build/b" "$tmp_wc/vend/target/t"
: >"$tmp_wc/py/pyproject.toml"
: >"$tmp_wc/x/x.cfg"
: >"$tmp_wc/vend/mix.exs"
: >"$tmp_wc/vend/deps/dep/package.json"
: >"$tmp_wc/vend/_build/b/Cargo.toml"
: >"$tmp_wc/vend/target/t/pyproject.toml"
mkdir -p "$tmp_wc/vend/node_modules/n" "$tmp_wc/vend/.venv/v" "$tmp_wc/vend/venv/v" "$tmp_wc/vend/vendor/v"
: >"$tmp_wc/vend/node_modules/n/Cargo.toml"
: >"$tmp_wc/vend/.venv/v/a_test.go"
: >"$tmp_wc/vend/venv/v/go.mod"
: >"$tmp_wc/vend/vendor/v/package.json"
for d in ex go js rs py none nested x vend; do wc_git "$tmp_wc/$d"; done
# A host's global ignore list must not make the excluded trees untracked.
git -C "$tmp_wc/vend" add -f .
git -C "$tmp_wc/nested" add -f .
# An untracked dependency tree's manifest, the way `mix deps.get` leaves one.
mkdir -p "$tmp_wc/ex/deps/dep"
: >"$tmp_wc/ex/deps/dep/package.json"
ex_out=$(wc_run "$tmp_wc/ex")
assert_exit "--worker-checks exits clean" 0 $?
out=$ex_out
wc_has "elixir: mix test" "$out" "mix test"
wc_has "elixir: mix test on paths" "$out" "mix test <path>..."
wc_has "elixir: mix deps.get" "$out" "mix deps.get"
out=$(wc_run "$tmp_wc/go")
wc_has "go: go test on paths" "$out" "go test <path>..."
wc_has "go: go vet on paths" "$out" "go vet <path>..."
wc_has "go: go mod download" "$out" "go mod download"
if [ "$(printf '%s\n' "$out" | sort | uniq -d)" = "" ]; then
  pass "a declaration two detected guards share prints once"
else
  fail "duplicate declarations: $out"
fi
out=$(wc_run "$tmp_wc/js")
wc_has "node: npm test" "$out" "npm test"
wc_has "node: npm ci" "$out" "npm ci"
out=$(wc_run "$tmp_wc/rs")
wc_has "rust: cargo test" "$out" "cargo test"
wc_has "rust: cargo fetch" "$out" "cargo fetch"
out=$(wc_run "$tmp_wc/py")
wc_has "python: pytest" "$out" "pytest"
wc_has "python: pytest on paths" "$out" "pytest <path>..."
mkdir -p "$tmp_wc/nestedcore/.claude/worktrees/w"
: >"$tmp_wc/nestedcore/.claude/worktrees/w/mix.exs"
# The shipped catalog's path signal (`tests/*.sh`) takes the -path branch.
mkdir -p "$tmp_wc/nestedcore/.claude/worktrees/w/tests"
: >"$tmp_wc/nestedcore/.claude/worktrees/w/tests/a.sh"
if [ -z "$(/bin/bash "$SCRIPT" --core "$tmp_wc/nestedcore" 2>/dev/null)" ]; then
  pass "a nested worktree's files detect nothing in --core mode either"
else
  fail "--core detected a guard under .claude/worktrees"
fi
cat >"$tmp_wc/catalog.yaml" <<'EOF'
guards:
  - id: test-x
    category: test-runner
    tool: x-test
    detect: "x.cfg"
    core: true
    worker_checks: " x test ;; x fetch "
breadth:
  - id: breadth-x
    category: test-runner
    tool: x-breadth
    detect: "x.cfg"
    core: false
    worker_checks: "x breadth"
EOF
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/catalog.yaml" "$tmp_wc/x" 2>/dev/null)
if [ "$out" = "x test
x fetch" ]; then
  pass "declarations are trimmed, empty ones dropped, breadth entries skipped"
else
  fail "fixture catalog printed: $out"
fi
case $ex_out in
  *npm*) fail "an untracked deps/ manifest detected another stack: $ex_out" ;;
  *) pass "an untracked dependency tree's manifest detects nothing" ;;
esac
out=$(wc_run "$tmp_wc/vend")
if [ "$out" = "mix test
mix test <path>...
mix deps.get" ]; then
  pass "a tracked manifest under a dependency or build tree detects nothing"
else
  fail "a vendored or build tree's manifest detected a stack: $out"
fi
# Signal globs: `.` is literal, `*` stops at `/`, and a signal with a `/`
# matches the end of a tracked path.
cat >"$tmp_wc/globcat.yaml" <<'EOF'
guards:
  - id: g-dot
    category: test-runner
    tool: g
    detect: "x.cfg"
    core: true
    worker_checks: "g dot"
  - id: g-slash
    category: test-runner
    tool: g
    detect: "conf/*.ini"
    core: true
    worker_checks: "g slash"
EOF
mkdir -p "$tmp_wc/globno/conf/deep" "$tmp_wc/globno/a/conf/deep" "$tmp_wc/globyes/sub/conf" "$tmp_wc/globyes/d"
: >"$tmp_wc/globno/xacfg"
: >"$tmp_wc/globno/conf/deep/z.ini"
: >"$tmp_wc/globno/a/conf/deep/z.ini"
: >"$tmp_wc/globyes/sub/conf/k.ini"
: >"$tmp_wc/globyes/d/x.cfg"
# Each anchors one end of a signal: a bare one's start and end, a slash one's
# leading `/` and its end.
mkdir -p "$tmp_wc/globno/myconf"
: >"$tmp_wc/globno/ax.cfg"
: >"$tmp_wc/globno/x.cfg.orig"
: >"$tmp_wc/globno/myconf/z.ini"
: >"$tmp_wc/globno/conf/z.ini.bak"
wc_git "$tmp_wc/globno"
wc_git "$tmp_wc/globyes"
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/globcat.yaml" "$tmp_wc/globno" 2>/dev/null)
if [ -z "$out" ]; then
  pass "a signal's '.' is literal and its '*' never crosses '/'"
else
  fail "signal globs over-matched: $out"
fi
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/globcat.yaml" "$tmp_wc/globyes" 2>/dev/null)
if [ "$out" = "g dot
g slash" ]; then
  pass "a bare signal matches a file name, a dir/glob signal a path's end"
else
  fail "signal globs under-matched: $out"
fi
# `?` is one character that is not `/`; a bracket is literal, so a signal
# holding one matches only its own name.
cat >"$tmp_wc/qcat.yaml" <<'EOF'
guards:
  - id: g-q
    category: test-runner
    tool: g
    detect: "q?.cfg"
    core: true
    worker_checks: "g q"
  - id: g-br
    category: test-runner
    tool: g
    detect: "[ab].cfg"
    core: true
    worker_checks: "g br"
EOF
mkdir -p "$tmp_wc/qno" "$tmp_wc/qyes"
: >"$tmp_wc/qno/q.cfg"
: >"$tmp_wc/qno/qab.cfg"
: >"$tmp_wc/qno/a.cfg"
: >"$tmp_wc/qyes/qa.cfg"
: >"$tmp_wc/qyes/[ab].cfg"
wc_git "$tmp_wc/qno"
wc_git "$tmp_wc/qyes"
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/qcat.yaml" "$tmp_wc/qno" 2>/dev/null)
if [ -z "$out" ]; then
  pass "a signal's '?' is one character and a bracket never a class"
else
  fail "a '?' or bracket signal over-matched: $out"
fi
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/qcat.yaml" "$tmp_wc/qyes" 2>/dev/null)
if [ "$out" = "g q
g br" ]; then
  pass "a '?' signal matches one character, a bracket signal its literal name"
else
  fail "a '?' or bracket signal under-matched: $out"
fi
# A checkout that tracks nothing matches no signal, not even a bare `*`.
cat >"$tmp_wc/starcat.yaml" <<'EOF'
guards:
  - id: g-star
    category: test-runner
    tool: g
    detect: "*"
    core: true
    worker_checks: "g star"
  - id: g-star-slash
    category: test-runner
    tool: g
    detect: "*/*"
    core: true
    worker_checks: "g star slash"
EOF
mkdir -p "$tmp_wc/empty"
git -C "$tmp_wc/empty" init -q
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/starcat.yaml" "$tmp_wc/empty" 2>/dev/null)
if [ -z "$out" ]; then
  pass "a checkout tracking nothing matches no signal"
else
  fail "an empty tracked list matched: $out"
fi
# A `git` signal fires on any checkout; a `manual` one never does, even
# beside a tracked file of that name.
cat >"$tmp_wc/signalcat.yaml" <<'EOF'
guards:
  - id: g-git
    category: test-runner
    tool: g
    detect: "git"
    core: true
    worker_checks: "g git"
  - id: g-manual
    category: test-runner
    tool: g
    detect: "manual"
    core: true
    worker_checks: "g manual"
EOF
mkdir -p "$tmp_wc/signals"
: >"$tmp_wc/signals/manual"
wc_git "$tmp_wc/signals"
out=$(/bin/bash "$SCRIPT" --worker-checks --catalog "$tmp_wc/signalcat.yaml" "$tmp_wc/signals" 2>/dev/null)
if [ "$out" = "g git" ]; then
  pass "a git signal always fires and a manual one never does"
else
  fail "git/manual signals printed: $out"
fi
# A tracked name git would C-quote (a quote or backslash in a directory)
# still detects: the list is read NUL-separated.
mkdir -p "$tmp_wc/quoted"
git -C "$tmp_wc/quoted" init -q
qblob=$(printf '' | git -C "$tmp_wc/quoted" hash-object -w --stdin)
printf '100644 %s\t%s\n' "$qblob" 'we"ird/package.json' "$qblob" 'back\slash/mix.exs' \
  | git -C "$tmp_wc/quoted" update-index --index-info
out=$(wc_run "$tmp_wc/quoted")
wc_has "a quoted directory's manifest detects its stack" "$out" "npm test"
wc_has "a backslashed directory's manifest detects its stack" "$out" "mix test"
mkdir -p "$tmp_wc/nlname"
git -C "$tmp_wc/nlname" init -q
nblob=$(printf '' | git -C "$tmp_wc/nlname" hash-object -w --stdin)
printf '100644 %s\tx\npackage.json\000' "$nblob" | git -C "$tmp_wc/nlname" update-index -z --index-info
if [ -z "$(wc_run "$tmp_wc/nlname")" ]; then
  pass "a name's part after a newline never reads as a file name"
else
  fail "a newline inside a tracked name detected a stack"
fi
# A launcher that ignores SIGPIPE passes it on: a match found early in a
# long tracked list must not leave a writer's "Broken pipe" on stderr, which
# the session record reads as a failed detection.
mkdir -p "$tmp_wc/big"
git -C "$tmp_wc/big" init -q
blob=$(printf '' | git -C "$tmp_wc/big" hash-object -w --stdin)
awk -v b="$blob" 'BEGIN {
  printf "100644 %s\t0/package.json\n", b
  for (i = 0; i < 6000; i++) printf "100644 %s\ta/a-long-enough-file-name-to-fill-a-pipe-buffer-%06d.txt\n", b, i
}' | git -C "$tmp_wc/big" update-index --index-info
out=$(PLANWRIGHT_REPO_ROOT=none PLANWRIGHT_ADOPTER_OVERLAY="$tmp_wc/no-adopter" /bin/bash -c 'trap "" PIPE; exec /bin/bash "$0" --worker-checks "$1"' "$SCRIPT" "$tmp_wc/big" 2>"$tmp_wc/big.err")
if [ ! -s "$tmp_wc/big.err" ] && printf '%s\n' "$out" | grep -Fqx 'npm test'; then
  pass "an ignored SIGPIPE over a long tracked list leaves stderr empty"
else
  fail "with SIGPIPE ignored: out=$out err=$(head -c 300 "$tmp_wc/big.err")"
fi
mkdir -p "$tmp_wc/nogit"
: >"$tmp_wc/nogit/mix.exs"
out=$(PLANWRIGHT_REPO_ROOT=none PLANWRIGHT_ADOPTER_OVERLAY="$tmp_wc/no-adopter" /bin/bash "$SCRIPT" --worker-checks "$tmp_wc/nogit" 2>/dev/null)
rc=$?
if [ "$rc" -ne 0 ] && [ -z "$out" ]; then
  pass "--worker-checks outside a git checkout prints nothing and fails"
else
  fail "--worker-checks outside git: rc=$rc out=$out"
fi
/bin/bash "$SCRIPT" --core --worker-checks "$tmp_wc/ex" >/dev/null 2>&1
assert_exit "--core with --worker-checks is a usage error" 2 $?
out=$(wc_run "$tmp_wc/none")
if [ -z "$out" ]; then pass "no detected stack prints nothing"; else fail "no stack printed: $out"; fi
out=$(wc_run "$tmp_wc/nested")
if [ -z "$out" ]; then
  pass "a nested worktree's files never detect a stack"
else
  fail "a file under .claude/worktrees detected a stack: $out"
fi
out=$ex_out
if [ -z "$out" ]; then
  fail "--worker-checks printed nothing for a detected stack"
elif printf '%s\n' "$out" | grep -q "	"; then
  fail "--worker-checks printed a guard row, not a declaration"
else
  pass "--worker-checks prints declarations only"
fi

if [ "$failures" -eq 0 ]; then
  echo "all builder-guards tests passed"
  exit 0
fi
echo "$failures builder-guards test(s) failed" >&2
exit 1
