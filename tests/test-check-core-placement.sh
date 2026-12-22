#!/bin/bash
# Tests for scripts/check-core-placement.sh, the placement guard
# (core-rewrite REQ-B1.14): it fails a top-level bin/, a shim called or
# running by a relative path, a shim that runs something other than the
# stable command name (so outside the data folder), a binary in the plugin
# tree, and a release workflow missing its signing or notice step.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-core-placement.sh

# shellcheck disable=SC2015 # fail exits, so its arm runs only when a check failed
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
C="$REPO_ROOT/scripts/check-core-placement.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-core-placement.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
[ -x "$C" ] || fail "scripts/check-core-placement.sh is missing or not executable"

# good <dir>: a tree the guard passes: the launcher, one conforming shim, a
# hook wired by the resolved plugin root, and a release workflow with both
# steps.
good() {
  mkdir -p "$1/libexec" "$1/scripts" "$1/hooks" "$1/.github/workflows"
  cp "$REPO_ROOT/libexec/planwright" "$1/libexec/planwright"
  cat >"$1/scripts/thing.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: thing
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" thing "$@"
EOF
  chmod +x "$1/scripts/thing.sh"
  cat >"$1/hooks/hooks.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/thing.sh hook"}]}]}}
EOF
  cat >"$1/.github/workflows/release-assets.yml" <<'EOF'
jobs:
  attest:
    steps:
      - id: attest
        uses: actions/attest-build-provenance@0000000000000000000000000000000000000000  # v4
      - name: upload
        run: |
          mv "$RUNNER_TEMP/dist/NOTICE" "$RUNNER_TEMP/dist/planwright-NOTICE.txt"
EOF
}

run_c() {
  rc=0
  "$C" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

good "$tmp/ok"
run_c "$tmp/ok"
[ "$rc" = 0 ] || fail "a conforming tree failed ($rc): $(cat "$tmp/err")"

# A top-level bin/ fails.
good "$tmp/bin"
mkdir -p "$tmp/bin/bin"
: >"$tmp/bin/bin/planwright"
run_c "$tmp/bin"
[ "$rc" = 1 ] && grep -q 'bin/' "$tmp/err" || fail "a top-level bin/ passed ($rc): $(cat "$tmp/err")"

# A shim running its launcher by a relative path fails, and so does a hook
# calling a script by a relative path.
good "$tmp/rel"
cat >"$tmp/rel/scripts/thing.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: thing
exec ../libexec/planwright thing "$@"
EOF
run_c "$tmp/rel"
[ "$rc" = 1 ] && grep -q 'scripts/thing.sh' "$tmp/err" || fail "a relative-path shim passed ($rc): $(cat "$tmp/err")"
good "$tmp/relhook"
cat >"$tmp/relhook/hooks/hooks.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "scripts/thing.sh hook"}]}]}}
EOF
run_c "$tmp/relhook"
[ "$rc" = 1 ] && grep -q 'hooks/hooks.json' "$tmp/err" || fail "a hook calling a shim by a relative path passed ($rc): $(cat "$tmp/err")"
# ...even when the command starts with a rooted one.
good "$tmp/relhook2"
cat >"$tmp/relhook2/hooks/hooks.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/thing.sh hook && scripts/thing.sh again"}]}]}}
EOF
run_c "$tmp/relhook2"
[ "$rc" = 1 ] && grep -q 'hooks/hooks.json' "$tmp/err" || fail "a relative call after a rooted one passed ($rc): $(cat "$tmp/err")"

# A shim running an executable outside the data folder (here one in the
# plugin tree) fails, and so does the binary itself.
good "$tmp/outside"
cat >"$tmp/outside/scripts/thing.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: thing
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright-linux-amd64" thing "$@"
EOF
printf '\177ELF\002\001\001\000' >"$tmp/outside/libexec/planwright-linux-amd64"
chmod +x "$tmp/outside/libexec/planwright-linux-amd64"
run_c "$tmp/outside"
[ "$rc" = 1 ] && grep -q 'scripts/thing.sh' "$tmp/err" && grep -q 'libexec/planwright-linux-amd64' "$tmp/err" \
  || fail "a shim running outside the data folder passed ($rc): $(cat "$tmp/err")"
# A binary one directory down counts too.
good "$tmp/nested"
mkdir -p "$tmp/nested/scripts/sub"
printf '\177ELF\002\001\001\000' >"$tmp/nested/scripts/sub/planwright"
chmod +x "$tmp/nested/scripts/sub/planwright"
run_c "$tmp/nested"
[ "$rc" = 1 ] && grep -q 'scripts/sub/planwright' "$tmp/err" || fail "a nested binary passed ($rc): $(cat "$tmp/err")"

# A release workflow missing its signing step, or its notice step, fails.
good "$tmp/nosign"
grep -v 'attest-build-provenance' "$tmp/nosign/.github/workflows/release-assets.yml" >"$tmp/wf"
mv "$tmp/wf" "$tmp/nosign/.github/workflows/release-assets.yml"
run_c "$tmp/nosign"
[ "$rc" = 1 ] && grep -q 'signing' "$tmp/err" || fail "a release workflow without signing passed ($rc): $(cat "$tmp/err")"
good "$tmp/nonotice"
grep -v 'NOTICE' "$tmp/nonotice/.github/workflows/release-assets.yml" >"$tmp/wf"
mv "$tmp/wf" "$tmp/nonotice/.github/workflows/release-assets.yml"
run_c "$tmp/nonotice"
[ "$rc" = 1 ] && grep -q 'notice' "$tmp/err" || fail "a release workflow without the notice passed ($rc): $(cat "$tmp/err")"
# ...a step only named in a comment does not count.
good "$tmp/comment"
sed 's/^\( *\)uses: actions\/attest-build-provenance/\1# uses: actions\/attest-build-provenance/' \
  "$tmp/comment/.github/workflows/release-assets.yml" >"$tmp/wf"
mv "$tmp/wf" "$tmp/comment/.github/workflows/release-assets.yml"
run_c "$tmp/comment"
[ "$rc" = 1 ] || fail "a signing step left in a comment passed ($rc)"
good "$tmp/noticecomment"
grep -v 'NOTICE' "$tmp/noticecomment/.github/workflows/release-assets.yml" >"$tmp/wf"
printf '      # upload the NOTICE later\n' >>"$tmp/wf"
mv "$tmp/wf" "$tmp/noticecomment/.github/workflows/release-assets.yml"
run_c "$tmp/noticecomment"
[ "$rc" = 1 ] && grep -q 'notice' "$tmp/err" || fail "a notice step left in a comment passed ($rc): $(cat "$tmp/err")"

# The shipped tree passes.
rc=0
"$C" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "the shipped tree fails: $(cat "$tmp/err")"

echo "PASS: test-check-core-placement"
