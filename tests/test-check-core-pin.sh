#!/bin/bash
# Tests for scripts/check-core-pin.sh — the committed checksum pin is well
# formed, names no version but the manifest's, on a release change (the
# manifest version differs from the base's) matches a fresh reproducible
# build, and otherwise is the merge base's byte for byte (core-rewrite
# REQ-B1.7).
#
# The build is a stub standing in for scripts/core-dist.sh, so no toolchain
# is needed; the real build runs where `mise run check:core-pin` runs.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-core-pin.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-core-pin.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-core-pin.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-core-pin.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
# Fixture commits read no global or system git config (signing, hooks).
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM

h() { printf '%064d' "$1"; }

# pin_for <version> [<digit>]: a well-formed pin, every sum built from <digit>.
pin_for() {
  printf '# header\nversion %s\n' "$1"
  for p in linux-amd64 linux-arm64 darwin-amd64 darwin-arm64; do
    printf '%s  planwright-%s-%s\n' "$(h "${2:-1}")" "$1" "$p"
  done
}

manifest() {
  printf '{\n  "name": "planwright",\n  "version": "%s"\n}\n' "$2" >"$1/.claude-plugin/plugin.json"
}

# new_repo <dir> <base version>: a git repo whose first commit (the base)
# carries the manifest at <base version> and an empty pin, and a stub build
# that writes the pin pin_for gives with digit 1.
new_repo() {
  r=$1
  mkdir -p "$r/.claude-plugin" "$r/core" "$r/scripts"
  manifest "$r" "$2"
  printf 'version none\n' >"$r/core/release.sha256"
  cat >"$r/stub-dist" <<'EOF'
#!/bin/bash
# stub core-dist.sh: --version <v> --out <dir>
v=$2 out=$4
mkdir -p "$out"
{
  printf '# header\nversion %s\n' "$v"
  for p in linux-amd64 linux-arm64 darwin-amd64 darwin-arm64; do
    printf '%064d  planwright-%s-%s\n' 1 "$v" "$p"
  done
} >"$out/release.sha256"
EOF
  chmod +x "$r/stub-dist"
  git -C "$r" init -q -b main
  git -C "$r" -c user.name=t -c user.email=t@example.invalid add -A
  git -C "$r" -c user.name=t -c user.email=t@example.invalid commit -qm base
  git -C "$r" branch base
}

run_g() {
  rc=0
  PLANWRIGHT_CORE_DIST="$1/stub-dist" "$G" --root "$1" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# --- no release pinned, no release change: passes.
new_repo "$tmp/a" 1.0.0
run_g "$tmp/a"
[ "$rc" = 0 ] || fail "version none: exit $rc: $(cat "$tmp/err")"

# --- malformed pins fail.
for bad in twoversions badhex missingplat extra noneentries dupplat otherver; do
  new_repo "$tmp/m-$bad" 1.0.0
  case $bad in
    twoversions) {
      pin_for 1.0.0
      printf 'version 1.0.0\n'
    } >"$tmp/m-$bad/core/release.sha256" ;;
    badhex) pin_for 1.0.0 | sed '3s/^0/Z/' >"$tmp/m-$bad/core/release.sha256" ;;
    missingplat) pin_for 1.0.0 | grep -v darwin-arm64 >"$tmp/m-$bad/core/release.sha256" ;;
    extra) {
      pin_for 1.0.0
      printf 'something else\n'
    } >"$tmp/m-$bad/core/release.sha256" ;;
    noneentries) printf 'version none\n%s  planwright-1.0.0-linux-amd64\n' "$(h 1)" >"$tmp/m-$bad/core/release.sha256" ;;
    dupplat) {
      pin_for 1.0.0
      printf '%s  planwright-1.0.0-linux-amd64\n' "$(h 2)"
    } >"$tmp/m-$bad/core/release.sha256" ;;
    otherver) pin_for 1.0.0 | sed 's/planwright-1\.0\.0-darwin-arm64$/planwright-0.9.0-darwin-arm64/' >"$tmp/m-$bad/core/release.sha256" ;;
  esac
  [ "$(pin_for 1.0.0)" != "$(cat "$tmp/m-$bad/core/release.sha256")" ] || fail "malformed pin ($bad): the fixture is a good pin"
  # On the base too, so only the form check can refuse it.
  git -C "$tmp/m-$bad" -c user.name=t -c user.email=t@example.invalid commit -qam "bad pin"
  git -C "$tmp/m-$bad" branch -f base
  run_g "$tmp/m-$bad"
  [ "$rc" = 1 ] || fail "malformed pin ($bad): exit $rc, want 1"
  case $bad in
    twoversions) want='exactly one version line' ;;
    noneentries) want='pins no version but carries asset lines' ;;
    *) want='must hold exactly one <sha256>' ;;
  esac
  grep -qF "$want" "$tmp/err" || fail "malformed pin ($bad): refused for another reason: $(cat "$tmp/err")"
done

# --- a pinned version other than the manifest's fails.
new_repo "$tmp/b" 1.0.0
pin_for 0.9.0 >"$tmp/b/core/release.sha256"
run_g "$tmp/b"
[ "$rc" = 1 ] || fail "pin for another version: exit $rc, want 1"

# --- a release change (manifest bumped against the base) with no pin fails,
# naming the remedy.
new_repo "$tmp/c" 1.0.0
manifest "$tmp/c" 1.1.0
run_g "$tmp/c"
[ "$rc" = 1 ] || fail "release change without a pin: exit $rc, want 1"
grep -q 'core-dist.sh --pin' "$tmp/err" || fail "release change without a pin: no remedy named: $(cat "$tmp/err")"

# --- a release change whose pin matches a fresh build passes, and a stale one
# fails.
new_repo "$tmp/d" 1.0.0
manifest "$tmp/d" 1.1.0
pin_for 1.1.0 1 >"$tmp/d/core/release.sha256"
run_g "$tmp/d"
[ "$rc" = 0 ] || fail "release change with a matching pin: exit $rc: $(cat "$tmp/err")"
pin_for 1.1.0 2 >"$tmp/d/core/release.sha256"
run_g "$tmp/d"
[ "$rc" = 1 ] || fail "release change with a stale pin: exit $rc, want 1"
# ...and a build already made is compared in place of a fresh one, with no
# build run: --dist names its directory.
mkdir -p "$tmp/d-dist"
pin_for 1.1.0 2 >"$tmp/d-dist/release.sha256"
rc=0
PLANWRIGHT_CORE_DIST=/nonexistent "$G" --root "$tmp/d" --base base --dist "$tmp/d-dist" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "--dist matching the pin: exit $rc: $(cat "$tmp/err")"
pin_for 1.1.0 3 >"$tmp/d-dist/release.sha256"
rc=0
"$G" --root "$tmp/d" --base base --dist "$tmp/d-dist" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 1 ] || fail "--dist differing from the pin: exit $rc, want 1"
rm "$tmp/d-dist/release.sha256"
rc=0
"$G" --root "$tmp/d" --base base --dist "$tmp/d-dist" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "--dist with no pin in it: exit $rc, want 2 (not judged)"
# ...and PLANWRIGHT_CORE_PIN_BUILD=status leaves a release change's rebuild
# to the core-pin status, still checking the pin's form and version.
rc=0
PLANWRIGHT_CORE_PIN_BUILD=status PLANWRIGHT_CORE_DIST=/nonexistent "$G" --root "$tmp/d" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "rebuild left to the status: exit $rc: $(cat "$tmp/err")"
grep -q 'core-pin status' "$tmp/out" || fail "rebuild left to the status: not said: $(cat "$tmp/out")"
pin_for 1.0.0 2 >"$tmp/d/core/release.sha256"
rc=0
PLANWRIGHT_CORE_PIN_BUILD=status "$G" --root "$tmp/d" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 1 ] || fail "rebuild left to the status, pin for another version: exit $rc, want 1"

# --- with no override, --root builds the tree it checks, with that tree's
# own scripts/core-dist.sh, never the one beside this checker.
new_repo "$tmp/own" 1.0.0
manifest "$tmp/own" 1.1.0
cp "$tmp/own/stub-dist" "$tmp/own/scripts/core-dist.sh"
printf '# header\nversion 1.1.0\n' >"$tmp/own/core/release.sha256"
for p in linux-amd64 linux-arm64 darwin-amd64 darwin-arm64; do
  printf '%064d  planwright-1.1.0-%s\n' 1 "$p" >>"$tmp/own/core/release.sha256"
done
rc=0
"$G" --root "$tmp/own" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "--root builds its own tree: exit $rc: $(cat "$tmp/err")"

# rebase_pin <repo> <version> <digit>: commit that pin onto the base.
rebase_pin() {
  pin_for "$2" "$3" >"$1/core/release.sha256"
  git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -qam "pin $2"
  git -C "$1" branch -f base
}

# --- with no release change, the pin is not rebuilt (the tree has moved on
# since the release it pins), but it must be the base's, byte for byte.
new_repo "$tmp/e" 1.1.0
rebase_pin "$tmp/e" 1.1.0 2
run_g "$tmp/e"
[ "$rc" = 0 ] || fail "no release change: exit $rc: $(cat "$tmp/err")"
pin_for 1.1.0 3 >"$tmp/e/core/release.sha256"
run_g "$tmp/e"
[ "$rc" = 1 ] || fail "no release change, pin rewritten: exit $rc, want 1"
grep -q 'merge base' "$tmp/err" || fail "no release change, pin rewritten: $(cat "$tmp/err")"
{
  pin_for 1.1.0 2
  printf '# a comment\n'
} >"$tmp/e/core/release.sha256"
run_g "$tmp/e"
[ "$rc" = 1 ] || fail "no release change, pin edited: exit $rc, want 1"

# --- a base with no pin (its introduction) admits only `version none`.
new_repo "$tmp/i" 1.1.0
git -C "$tmp/i" rm -q core/release.sha256
git -C "$tmp/i" -c user.name=t -c user.email=t@example.invalid commit -qm 'no pin'
git -C "$tmp/i" branch -f base
mkdir -p "$tmp/i/core"
printf 'version none\n' >"$tmp/i/core/release.sha256"
run_g "$tmp/i"
[ "$rc" = 0 ] || fail "pin introduced as version none: exit $rc: $(cat "$tmp/err")"
pin_for 1.1.0 2 >"$tmp/i/core/release.sha256"
run_g "$tmp/i"
[ "$rc" = 1 ] || fail "pin introduced with a version and no release change: exit $rc, want 1"

# --- a release change whose build fails is a finding, never a pass.
new_repo "$tmp/g" 1.0.0
manifest "$tmp/g" 1.1.0
pin_for 1.1.0 1 >"$tmp/g/core/release.sha256"
printf '#!/bin/sh\necho "go: build failed" >&2\nexit 1\n' >"$tmp/g/stub-dist"
run_g "$tmp/g"
[ "$rc" = 2 ] || fail "release change with a failing build: exit $rc, want 2 (not judged)"
grep -q 'reproducible build failed' "$tmp/err" || fail "release change with a failing build: $(cat "$tmp/err")"

# --- a missing pin fails.
new_repo "$tmp/h" 1.0.0
rm "$tmp/h/core/release.sha256"
run_g "$tmp/h"
[ "$rc" = 1 ] || fail "missing pin: exit $rc, want 1"

# --- a base that does not resolve fails closed.
new_repo "$tmp/f" 1.0.0
rc=0
PLANWRIGHT_CORE_DIST="$tmp/f/stub-dist" "$G" --root "$tmp/f" --base no-such-ref >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "unresolvable base: exit $rc, want 2"

# --- usage errors and a base sharing no history exit 2.
for args in '--bogus' '--root' '--base'; do
  rc=0
  # shellcheck disable=SC2086 # one or two words of arguments
  "$G" $args >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] || fail "usage ($args): exit $rc, want 2"
done
git -C "$tmp/f" checkout -q --orphan unrelated
git -C "$tmp/f" -c user.name=t -c user.email=t@example.invalid commit -qm unrelated
git -C "$tmp/f" checkout -q main
rc=0
PLANWRIGHT_CORE_DIST="$tmp/f/stub-dist" "$G" --root "$tmp/f" --base unrelated >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "base with no shared history: exit $rc, want 2: $(cat "$tmp/err")"

# --- a terminated check removes its scratch build.
new_repo "$tmp/sig" 1.0.0
manifest "$tmp/sig" 1.1.0
pin_for 1.1.0 >"$tmp/sig/core/release.sha256"
git -C "$tmp/sig" -c user.name=t -c user.email=t@example.invalid commit -qam release
printf '#!/bin/sh\nsleep 2\nexec "%s" "$@"\n' "$tmp/sig/stub-dist" >"$tmp/sig/slow-dist"
chmod +x "$tmp/sig/slow-dist"
mkdir -p "$tmp/sigtmp"
(
  PLANWRIGHT_CORE_DIST="$tmp/sig/slow-dist" TMPDIR="$tmp/sigtmp" \
    "$G" --root "$tmp/sig" --base base >"$tmp/out" 2>"$tmp/err" &
  pid=$!
  i=0
  while [ -z "$(ls -A "$tmp/sigtmp")" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  seen=no
  [ -z "$(ls -A "$tmp/sigtmp")" ] || seen=yes
  kill -TERM "$pid"
  wait "$pid"
  printf '%s %s\n' "$seen" "$?" >"$tmp/term.status"
) || :
[ "$(cat "$tmp/term.status")" = "yes 143" ] || fail "terminated check: scratch seen and exit status: $(cat "$tmp/term.status"), want yes 143"
[ -z "$(ls -A "$tmp/sigtmp")" ] || fail "a terminated check left its scratch: $(ls -A "$tmp/sigtmp")"

# --- on a release PR, ci.yml's core-dist job judges the pin against its own
# build of the PR merged into its base (HEAD^1 in that checkout), so a core
# change the base gained after the pin was written fails CI. The step's body
# is read out of the real ci.yml and run in a fixture shaped like that
# checkout.
step=$(awk '
  $0 == "      - id: release-pin" { in_step = 1; next }
  in_step && /^      - / { exit }
  in_step && /^  [a-z]/ { exit }
  in_step && $0 == "        run: |" { in_run = 1; next }
  in_run {
    if ($0 != "" && $0 !~ /^          /) exit
    print substr($0, 11)
  }' "$REPO_ROOT/.github/workflows/ci.yml")
[ -n "$step" ] || fail "release PR pin: ci.yml has no \`- id: release-pin\` step with a \`run: |\` body"
grep -A2 '^      - id: release-pin$' "$REPO_ROOT/.github/workflows/ci.yml" \
  | grep -qF "startsWith(github.head_ref, 'release-please--')" \
  || fail "release PR pin: the release-pin step does not run on release PRs"
# HEAD^1 resolves only with the merge's parents fetched.
awk '
  /^  core-dist:$/ { in_job = 1; next }
  in_job && /^  [a-z]/ { exit }
  in_job && /^          fetch-depth: 2$/ { found = 1 }
  END { exit !found }' "$REPO_ROOT/.github/workflows/ci.yml" \
  || fail "release PR pin: the core-dist job's checkout does not fetch depth 2"
new_repo "$tmp/rp" 1.0.0
cp "$G" "$tmp/rp/scripts/check-core-pin.sh"
manifest "$tmp/rp" 1.1.0
pin_for 1.1.0 1 >"$tmp/rp/core/release.sha256"
git -C "$tmp/rp" -c user.name=t -c user.email=t@example.invalid add -A
git -C "$tmp/rp" -c user.name=t -c user.email=t@example.invalid commit -qm "merge"
mkdir -p "$tmp/rp-temp/core-release"
# The annotation names the kind of failure: a pin that does not hold, or
# one the check could not judge (here, a build with no release.sha256).
for n in 1 2 none; do
  if [ "$n" = none ]; then
    rm "$tmp/rp-temp/core-release/release.sha256"
  else
    pin_for 1.1.0 "$n" >"$tmp/rp-temp/core-release/release.sha256"
  fi
  rc=0
  (cd "$tmp/rp" && RUNNER_TEMP="$tmp/rp-temp" bash -e -c "$step") >"$tmp/out" 2>&1 || rc=$?
  case $n in
    1) [ "$rc" = 0 ] || fail "release PR pin matching the merge build: exit $rc: $(cat "$tmp/out")" ;;
    2)
      [ "$rc" != 0 ] || fail "release PR pin differing from the merge build: passed"
      grep -q '::error::.*does not hold' "$tmp/out" \
        || fail "release PR pin differing from the merge build: no annotation saying it does not hold: $(cat "$tmp/out")"
      ;;
    none)
      [ "$rc" != 0 ] || fail "release PR pin with no merge build: passed"
      grep -q '::error::.*could not be judged' "$tmp/out" \
        || fail "release PR pin with no merge build: no annotation saying it could not be judged: $(cat "$tmp/out")"
      if grep -q 'does not hold' "$tmp/out"; then fail "release PR pin with no merge build: annotated as a pin that does not hold"; fi
      ;;
  esac
done

echo "PASS: test-check-core-pin.sh"
