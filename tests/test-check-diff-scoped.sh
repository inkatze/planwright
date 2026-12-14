#!/bin/bash
# Tests for scripts/check-diff-scoped.sh — the per-fix check: the tests
# touching the changed files plus the linters over them
# (review-effectiveness REQ-D1.3, D-11).
set -u
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
CHECK="$REPO_ROOT/scripts/check-diff-scoped.sh"

failures=0
ok() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
assert_exit() {
  if [ "$2" -eq "$3" ]; then ok "$1"; else fail "$1 (expected exit $2, got $3)"; fi
}
assert_contains() {
  case "$3" in
    *"$2"*) ok "$1" ;;
    *) fail "$1 (missing '$2' in: $3)" ;;
  esac
}
assert_lacks() {
  case "$3" in
    *"$2"*) fail "$1 (unexpectedly contains '$2')" ;;
    *) ok "$1" ;;
  esac
}

T=$(mktemp -d "${TMPDIR:-/tmp}/cds.XXXXXX")
trap 'rm -rf "$T"' EXIT

R=$T/repo
mkdir -p "$R/scripts" "$R/tests" "$R/docs" "$R/config" "$R/githooks"
git init -q "$R"
g() { git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
printf '#!/bin/sh\nexit 0\n' >"$R/scripts/alpha.sh"
printf '#!/bin/sh\nexit 0\n' >"$R/githooks/pre-commit"
printf '# Docs\n' >"$R/docs/README.md"
printf '# Scripts\n' >"$R/scripts/README.md"
printf 'key: value\n' >"$R/config/settings.yml"
printf '#!/bin/bash\nsh scripts/alpha.sh\n' >"$R/tests/test-alpha.sh"
# shellcheck disable=SC2016 # the fixture's $S is for the fixture's shell
printf '#!/bin/bash\nS=scripts\nsh "$S/alpha.sh"\n' >"$R/tests/test-beta.sh"
printf '#!/bin/bash\ngrep -q Docs docs/README.md\n' >"$R/tests/test-doc-path.sh"
printf '#!/bin/bash\nls README.md >/dev/null 2>&1; exit 0\n' >"$R/tests/test-any-readme.sh"
printf '#!/bin/bash\nexit 0\n' >"$R/tests/test-unrelated.sh"
printf '#!/bin/bash\n. tests/lib/helper.sh\n' >"$R/tests/test-uses-lib.sh"
mkdir -p "$R/tests/lib"
printf 'helper() { :; }\n' >"$R/tests/lib/helper.sh"
g add -A
g commit -q -m base
BASE=$(g rev-parse HEAD)

ck() { (cd "$R" && "$CHECK" "$@"); }

# --- test selection ------------------------------------------------------------
out=$(ck --list scripts/alpha.sh 2>&1)
assert_exit "listing a script's checks" 0 $?
assert_contains "a test naming the script's path" "test	tests/test-alpha.sh" "$out"
assert_contains "a test naming its unique basename" "test	tests/test-beta.sh" "$out"
assert_lacks "an unrelated test" "test-unrelated.sh" "$out"
assert_lacks "a test naming another file" "test-doc-path.sh" "$out"
assert_contains "the script is shellchecked" "lint	shellcheck	scripts/alpha.sh" "$out"
assert_contains "the script is format-checked" "lint	shfmt	scripts/alpha.sh" "$out"

out=$(ck --list docs/README.md 2>&1)
assert_contains "a test naming the doc's path" "test	tests/test-doc-path.sh" "$out"
assert_lacks "a shared basename selects nothing by name" "test-any-readme.sh" "$out"
assert_contains "the doc is markdown-linted" "lint	markdownlint-cli2	docs/README.md" "$out"
assert_lacks "a doc is not shellchecked" "shellcheck" "$out"

out=$(ck --list tests/test-unrelated.sh tests/lib/helper.sh config/settings.yml githooks/pre-commit 2>&1)
assert_contains "a changed test selects itself" "test	tests/test-unrelated.sh" "$out"
assert_contains "a changed test library selects its users" "test	tests/test-uses-lib.sh" "$out"
assert_contains "yaml is linted" "lint	yamllint	config/settings.yml" "$out"
assert_contains "an extensionless shell hook is shellchecked" "lint	shellcheck	githooks/pre-commit" "$out"

# --- --base: committed, uncommitted, and untracked changes ---------------------
printf '#!/bin/sh\nexit 0\n# edit\n' >"$R/scripts/alpha.sh"
g commit -q -am "commit a change"
printf '# Docs edited\n' >"$R/docs/README.md"
printf '#!/bin/bash\nexit 0\n' >"$R/tests/test-new.sh"
out=$(ck --list --base "$BASE" 2>&1)
assert_exit "listing against a base" 0 $?
assert_contains "base: a committed change" "test	tests/test-alpha.sh" "$out"
assert_contains "base: an uncommitted change" "lint	markdownlint-cli2	docs/README.md" "$out"
assert_contains "base: an untracked test" "test	tests/test-new.sh" "$out"
assert_lacks "base: an unchanged file" "settings.yml" "$out"
g checkout -q -- docs/README.md
rm "$R/tests/test-new.sh"
out=$(ck --list --base HEAD 2>&1)
assert_exit "nothing changed against HEAD" 0 $?
assert_contains "an empty selection says so" "nothing changed" "$out"

# --- running: tests and linters, through stub linters --------------------------
STUB=$T/stub
mkdir -p "$STUB"
for tool in shellcheck shfmt markdownlint-cli2 yamllint; do
  cat >"$STUB/$tool" <<EOF
#!/bin/sh
printf '%s %s\n' "$tool" "\$*" >>"$T/lint-calls"
for f in "\$@"; do case \$f in -*) ;; *) ! grep -q LINTBAD "\$f" || exit 1 ;; esac; done
exit 0
EOF
  chmod +x "$STUB/$tool"
done
out=$(cd "$R" && PATH="$STUB:$PATH" "$CHECK" scripts/alpha.sh 2>&1)
assert_exit "a clean run passes" 0 $?
assert_contains "the selected test passed" "pass	test	tests/test-alpha.sh" "$out"
assert_contains "the linter passed" "pass	lint	shellcheck" "$out"
calls=$(cat "$T/lint-calls")
assert_contains "shellcheck ran on the file, following its sourced files" "shellcheck -x ./scripts/alpha.sh" "$calls"
assert_contains "shfmt ran in diff mode" "shfmt -d ./scripts/alpha.sh" "$calls"

printf '#!/bin/bash\nsh scripts/alpha.sh\nexit 3\n' >"$R/tests/test-alpha.sh"
out=$(cd "$R" && PATH="$STUB:$PATH" "$CHECK" scripts/alpha.sh 2>/dev/null)
assert_exit "a failing selected test fails the check" 1 $?
assert_contains "names the failing test" "fail	test	tests/test-alpha.sh" "$out"
g checkout -q -- tests/test-alpha.sh

printf '#!/bin/sh\n# LINTBAD\nexit 0\n' >"$R/scripts/alpha.sh"
out=$(cd "$R" && PATH="$STUB:$PATH" "$CHECK" scripts/alpha.sh 2>/dev/null)
assert_exit "a linter finding fails the check" 1 $?
assert_contains "names the failing linter" "fail	lint	shellcheck" "$out"
g checkout -q -- scripts/alpha.sh

out=$(cd "$R" && PATH="$STUB:$PATH" "$CHECK" config/settings.yml docs/README.md 2>&1)
calls=$(cat "$T/lint-calls")
assert_contains "yamllint runs strict" "yamllint --strict ./config/settings.yml" "$calls"
assert_contains "markdownlint runs on the doc as a literal path" "markdownlint-cli2 :./docs/README.md" "$calls"
printf '#!/bin/bash\n# scripts/alpha.sh\necho distinctive-failure-text\nexit 3\n' >"$R/tests/test-alpha.sh"
err=$(cd "$R" && PATH="$STUB:$PATH" "$CHECK" scripts/alpha.sh 2>&1 >/dev/null)
assert_contains "a failing test's output goes to stderr" "distinctive-failure-text" "$err"
g checkout -q -- tests/test-alpha.sh

# A linter that is not installed is reported, never silently passed.
nopath=
IFS=: read -r -a dirs <<<"$PATH"
for d in "${dirs[@]}"; do [ -x "$d/yamllint" ] || nopath=${nopath:+$nopath:}$d; done
rm "$STUB/yamllint"
out=$(cd "$R" && PATH="$STUB:$nopath" "$CHECK" config/settings.yml 2>&1)
assert_exit "a missing linter does not fail the check" 0 $?
assert_contains "a missing linter is reported" "skipped	lint	yamllint	not installed" "$out"

# --- selection edges, in a second fixture --------------------------------------
R2=$T/repo2
mkdir -p "$R2/scripts" "$R2/tests" "$R2/docs" "$R2/.husky"
git init -q "$R2"
g2() { git -C "$R2" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
ck2() { (cd "$R2" && "$CHECK" "$@"); }
printf '#!/bin/sh\nexit 0\n' >"$R2/.husky/pre-commit"
printf '#!/bin/sh\nexit 0\n' >"$R2/scripts/old-name.sh"
printf '#!/bin/bash\nsh scripts/old-name.sh\n' >"$R2/tests/test-old.sh"
printf 'shared\n' >"$R2/notes.txt"
printf 'shared\n' >"$R2/docs/notes.txt"
printf '#!/bin/bash\ncat docs/notes.txt\n' >"$R2/tests/test-doc-notes.sh"
printf '#!/bin/bash\ngrep -q x mainonly.txt 2>/dev/null; exit 0\n' >"$R2/tests/test-names-mainonly.sh"
printf '#!/bin/bash\nexit 0\n' >"$R2/tests/test-gone.sh"
g2 add -A
g2 commit -q -m base
g2 branch -q trunk
g2 checkout -q -b feat
g2 checkout -q trunk
printf 'x\n' >"$R2/mainonly.txt"
g2 add mainonly.txt
g2 commit -q -m "trunk moves on"
g2 checkout -q feat

out=$(ck2 --list .husky/pre-commit 2>&1)
assert_contains "an extensionless hook under a dotted directory is shellchecked" "lint	shellcheck	.husky/pre-commit" "$out"

out=$(ck2 --list notes.txt 2>&1)
assert_lacks "a top-level file sharing its name selects nothing by name" "test-doc-notes.sh" "$out"

out=$(ck2 --list --base trunk 2>&1)
assert_lacks "base: the merge base, not the base's tip" "test-names-mainonly.sh" "$out"

g2 mv scripts/old-name.sh scripts/new-name.sh
g2 commit -q -m rename
out=$(ck2 --list --base trunk 2>&1)
assert_contains "base: a renamed script's old-path consumers are selected" "test	tests/test-old.sh" "$out"

rm "$R2/tests/test-gone.sh"
out=$(ck2 --list --base HEAD 2>&1)
assert_lacks "base: a deleted test is not selected" "test-gone.sh" "$out"
g2 checkout -q -- tests/test-gone.sh

printf '#!/bin/sh\nexit 0\n' >"$R2/scripts/back\\slash.sh"
out=$(ck2 --list --base HEAD 2>&1)
assert_contains "base: a path git quotes is reported skipped" "skipped	path	" "$out"
rm "$R2/scripts/back\\slash.sh"

out=$(cd "$R2/scripts" && "$CHECK" --list .husky/pre-commit 2>&1)
assert_contains "paths are read from the repository root" "lint	shellcheck	.husky/pre-commit" "$out"

# --- branch-controlled names, bytes, and state ------------------------------------
printf '#!/bin/sh\nexit 0\n' >"$R2/-hook"
printf '#!/bin/sh\nexit 0\n' >"$R2/-l.sh"
out=$(ck2 --list --base HEAD 2>&1 </dev/null)
assert_contains "a dash-leading extensionless hook is read as a file" "lint	shellcheck	-hook" "$out"
: >"$T/lint-calls"
out=$(cd "$R2" && PATH="$STUB:$PATH" "$CHECK" --base HEAD 2>&1 </dev/null)
assert_contains "a dash-leading file reaches the linter as a path" "./-l.sh" "$(grep '^shellcheck' "$T/lint-calls")"
rm "$R2/-hook" "$R2/-l.sh"

csi=$(printf '\233')
printf '#!/bin/sh\nexit 0\n' >"$R2/scripts/a${csi}b.sh"
printf '#!/bin/bash\n# scripts/one.sh\nprintf "\\033[31mred\\233m\\n"\nexit 3\n' >"$R2/tests/test-noisy.sh"
all=$(cd "$R2" && PATH="$STUB:$PATH" "$CHECK" --base HEAD 2>&1 </dev/null)
if LC_ALL=C grep -q "$(printf '[\033\233]')" <<<"$all"; then
  fail "printed paths and dumped output carry no control bytes"
else
  ok "printed paths and dumped output carry no control bytes"
fi
assert_contains "the noisy test still fails visibly" "fail	test	tests/test-noisy.sh" "$all"
out=$(cd "$R2" && "$CHECK" --list --base HEAD 2>&1 </dev/null)
if LC_ALL=C grep -q "$(printf '[\033\233]')" <<<"$out"; then
  fail "listed paths carry no control bytes"
else
  ok "listed paths carry no control bytes"
fi
rm "$R2/scripts/a${csi}b.sh" "$R2/tests/test-noisy.sh"

mkdir -p "$T/realfleet"
# shellcheck disable=SC2016 # the fixture's variable is for the fixture's shell
printf '#!/bin/bash\n# scripts/one.sh\nmkdir -p "$PLANWRIGHT_FLEET_STATE_DIR" && touch "$PLANWRIGHT_FLEET_STATE_DIR/ledger"\n' >"$R2/tests/test-writes-fleet.sh"
out=$(cd "$R2" && PLANWRIGHT_FLEET_STATE_DIR=$T/realfleet "$CHECK" tests/test-writes-fleet.sh 2>&1 </dev/null)
assert_exit "a test writing the inherited fleet home fails" 1 $?
assert_contains "names the fleet-home write" "fleet home" "$out"
if [ -z "$(ls -A "$T/realfleet")" ]; then ok "the inherited fleet home is untouched"; else fail "the inherited fleet home is untouched"; fi
for v in CLAUDE_PLUGIN_DATA CLAUDE_DIR; do
  mkdir -p "$T/real-$v"
  printf '#!/bin/bash\n# scripts/one.sh\nmkdir -p "$%s/x"\n' "$v" >"$R2/tests/test-writes-$v.sh"
  out=$(cd "$R2" && env "$v=$T/real-$v" "$CHECK" "tests/test-writes-$v.sh" 2>&1 </dev/null)
  assert_exit "a test writing the inherited $v fails" 1 $?
  if [ -z "$(ls -A "$T/real-$v")" ]; then ok "the inherited $v is untouched"; else fail "the inherited $v is untouched"; fi
  rm "$R2/tests/test-writes-$v.sh"
done
rm "$R2/tests/test-writes-fleet.sh"

# Every variable the library clears reaches a selected test unset, whatever
# the caller exported.
{
  printf '#!/bin/bash\n# scripts/one.sh\n'
  for v in $hermetic_env_cleared; do
    # shellcheck disable=SC2016 # the expansion is for the generated test
    printf '[ -z "${%s+set}" ] || exit 1\n' "$v"
  done
} >"$R2/tests/test-sees-cleared.sh"
decoys=""
for v in $hermetic_env_cleared; do decoys="$decoys $v=$T/decoy"; done
# shellcheck disable=SC2086 # one NAME=value word per listed variable
out=$(cd "$R2" && env -u PLANWRIGHT_TEST_CORE_RELEASE -u PLANWRIGHT_TEST_CORE_HOME $decoys "$CHECK" tests/test-sees-cleared.sh 2>&1 </dev/null)
assert_exit "every cleared variable reaches a selected test unset" 0 $?
rm "$R2/tests/test-sees-cleared.sh"

# The library is found from the script's own location, so a relative
# invocation from below the top level still loads it.
R3=$T/repo3
mkdir -p "$R3/scripts" "$R3/tests/lib"
cp "$CHECK" "$R3/scripts/check-diff-scoped.sh"
cp "$REPO_ROOT/tests/lib/hermetic-env.sh" "$R3/tests/lib/hermetic-env.sh"
printf '#!/bin/bash\nexit 0\n' >"$R3/tests/test-r3.sh"
git init -q "$R3"
out=$(cd "$R3/tests" && /bin/sh ../scripts/check-diff-scoped.sh --runner /bin/bash tests/test-r3.sh 2>&1 </dev/null)
assert_exit "a relative invocation from a subdirectory runs the selected test" 0 $?
assert_contains "the relative invocation ran the test" "pass	test	tests/test-r3.sh" "$out"

# A list the check cannot pin runs nothing, and the refusal is not blamed on
# the test as a fleet-home write.
# shellcheck disable=SC2016 # the line is for the copied library
printf '%s\n' 'hermetic_env_pinned="NO_ARM_VAR $hermetic_env_pinned"' >>"$R3/tests/lib/hermetic-env.sh"
printf '#!/bin/bash\ntouch "%s/r3-ran"\n' "$T" >"$R3/tests/test-r3.sh"
out=$(cd "$R3" && /bin/sh scripts/check-diff-scoped.sh --runner /bin/bash tests/test-r3.sh 2>&1 </dev/null)
assert_exit "an unpinnable list fails the selected test" 1 $?
assert_contains "the unpinnable list is named" "could not pin the fleet home" "$out"
assert_lacks "the refusal is not blamed on the test" "wrote into the fleet home" "$out"
if [ -e "$T/r3-ran" ]; then fail "a test ran on a list the check could not pin"; else ok "a test never runs on a list the check could not pin"; fi

# Each test gets the suite's load headroom for spec-graph's dot watchdog.
# shellcheck disable=SC2016 # the fixture's variable is for the fixture's shell
printf '#!/bin/bash\n[ "$SPEC_WALKTHROUGH_DOT_TIMEOUT" = "${WANT:-60}" ]\n' >"$R2/tests/test-dot-headroom.sh"
out=$(cd "$R2" && env -u SPEC_WALKTHROUGH_DOT_TIMEOUT "$CHECK" tests/test-dot-headroom.sh 2>&1 </dev/null)
assert_exit "a test gets the suite's dot timeout headroom" 0 $?
out=$(cd "$R2" && SPEC_WALKTHROUGH_DOT_TIMEOUT=90 WANT=90 "$CHECK" tests/test-dot-headroom.sh 2>&1 </dev/null)
assert_exit "a caller's dot timeout is kept" 0 $?
rm "$R2/tests/test-dot-headroom.sh"

# --- --lint-exclude ----------------------------------------------------------------
out=$(ck --list --lint-exclude docs/ --lint-exclude 'config/*.yml' --lint-exclude scripts/README.md \
  docs/README.md config/settings.yml scripts/README.md scripts/alpha.sh 2>&1)
assert_exit "--lint-exclude lists" 0 $?
assert_lacks "a directory exclusion skips its files' linting" "markdownlint-cli2	docs/README.md" "$out"
assert_lacks "a pattern exclusion skips matching files' linting" "yamllint	config/settings.yml" "$out"
assert_lacks "an exact exclusion skips that file's linting" "markdownlint-cli2	scripts/README.md" "$out"
assert_contains "an excluded file still selects its tests" "test	tests/test-doc-path.sh" "$out"
assert_contains "a file outside the exclusions is still linted" "lint	shellcheck	scripts/alpha.sh" "$out"
out=$(ck --list --lint-exclude '' docs/README.md 2>&1)
assert_exit "an empty --lint-exclude is refused" 2 $?
out=$(ck --list --lint-exclude 'tests/*' tests/lib/helper.sh 2>&1)
assert_lacks "a pattern's * crosses /" "shellcheck	tests/lib/helper.sh" "$out"
out=$(ck --list --lint-exclude 'tests/*/' tests/lib/helper.sh 2>&1)
assert_lacks "a pattern ending in / covers everything under its matches" "shellcheck	tests/lib/helper.sh" "$out"
out=$(ck --list --lint-exclude ./docs/ --lint-exclude ./config/settings.yml docs/README.md config/settings.yml 2>&1)
assert_lacks "a ./ directory entry excludes" "markdownlint-cli2	docs/README.md" "$out"
assert_lacks "a ./ path entry excludes" "yamllint	config/settings.yml" "$out"

# markdownlint-cli2 reads its arguments as globs; a branch file named like one
# is still linted, itself and nothing else.
if command -v markdownlint-cli2 >/dev/null 2>&1; then
  printf '#bad heading\n' >"$R/docs/(b).md"
  out=$(ck 'docs/(b).md' 2>/dev/null)
  assert_exit "a glob-shaped markdown name is linted" 1 $?
  assert_contains "a glob-shaped markdown name fails its lint" "fail	lint	markdownlint-cli2" "$out"
  rm -f "$R/docs/(b).md"
else
  echo "skip: markdownlint-cli2 is not installed; the glob-shaped name case is not run"
fi

# --- the environment and git failures ----------------------------------------------
out=$(cd "$R" && GIT_LITERAL_PATHSPECS=1 "$CHECK" --list scripts/alpha.sh 2>&1)
assert_contains "an inherited literal-pathspec setting still selects tests" "test	tests/test-alpha.sh" "$out"
printf '# edit\n' >>"$R/docs/README.md"
chmod 000 "$R/.git/index"
if hermetic_access_denied r "$R/.git/index"; then
  out=$(ck --list --base HEAD 2>&1)
  rc=$?
  assert_exit "a git failure listing the changes is an error, not an empty change set" 2 "$rc"
  assert_lacks "a git failure does not read as nothing changed" "nothing changed" "$out"
else
  echo "skip: git failure listing the changes: the running user still reads $R/.git/index under mode 000"
fi
chmod 644 "$R/.git/index"
g checkout -q -- docs/README.md
# An inherited repository selector never points the check at another repository.
printf '# edit\n' >>"$R/docs/README.md"
want=$(ck --list --base HEAD 2>&1)
out=$(cd "$R" && GIT_DIR=$R2/.git "$CHECK" --list --base HEAD 2>&1)
if [ "$out" = "$want" ]; then ok "an inherited GIT_DIR lists this repository's changes"; else fail "an inherited GIT_DIR lists this repository's changes (got: $out)"; fi
g checkout -q -- docs/README.md
# --- refused inputs ------------------------------------------------------------
ESC=$(printf '\033')
out=$(ck --base "bad${ESC}[31mrev" 2>&1)
assert_exit "a bad base with control bytes is refused" 2 $?
assert_lacks "a refusal carries no control bytes" "$ESC" "$out"
out=$(ck 2>&1)
assert_exit "no files and no base is a usage error" 2 $?
out=$(ck --base nosuchrev 2>&1)
assert_exit "an unknown base is refused" 2 $?
out=$(ck --list ../outside.sh 2>&1)
assert_exit "a path escaping the repo is refused" 2 $?

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all check-diff-scoped tests passed"
