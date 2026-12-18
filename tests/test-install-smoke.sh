#!/bin/sh
# Tests for scripts/install-smoke.sh (universal-binary REQ-B1.1, REQ-B1.3):
# the allowlist PATH is real (an entry point invoking cargo, go, node, or
# python fails even when the host carries all four, and the installer itself
# runs under it), the POSIX utilities a shell also has as builtins stay
# reachable through PATH, the entry point sees no inherited variable, both
# delivery modes install and run their entry point (the marketplace mode
# against a stub Claude CLI; the workflow's install smoke step drives the real
# one on every platform), and an entry point that lost its execute bit fails.
set -u
unset CDPATH

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
SMOKE="$REPO_ROOT/scripts/install-smoke.sh"

failures=0
ok() { printf 'ok: %s\n' "$1"; }
bad() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}
expect() {
  # expect <label> <expected-exit> <actual-exit>
  if [ "$2" -eq "$3" ]; then ok "$1"; else bad "$1 (expected exit $2, got $3)"; fi
}
says() {
  # says <label> <needle>: the last smoke run's output carries the needle.
  if grep -qF -- "$2" "$TMP/out"; then
    ok "$1"
  else
    bad "$1 (missing '$2')"
    cat "$TMP/out" >&2
  fi
}

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

# A host carrying every toolchain the constraint excludes: each stands in as
# a stub that succeeds, ahead of everything else on PATH.
toolchain="$TMP/toolchain"
mkdir -p "$toolchain"
for t in cargo go node python; do
  printf '#!/bin/sh\nexit 0\n' >"$toolchain/$t"
  chmod 755 "$toolchain/$t"
done
HOST_PATH="$toolchain:$PATH"

# fixture_tree <dir>: a minimal tree install.sh accepts, with fixture entry
# points under scripts/.
fixture_tree() {
  mkdir -p "$1/scripts" "$1/doctrine" "$1/config" "$1/templates"
  cp -p "$REPO_ROOT/scripts/install.sh" "$1/scripts/install.sh"
  cat >"$1/scripts/uses-posix.sh" <<'EOF'
#!/bin/sh
printf 'posix\n' | awk '{ print }' >/dev/null && git --version >/dev/null
EOF
  # Utilities the shell also has as builtins, run where only PATH finds them.
  cat >"$1/scripts/uses-exec-utilities.sh" <<'EOF'
#!/bin/sh
printf 'x\n' | xargs printf '%s\n' >/dev/null && env true \
  && find . -prune -exec test -d {} \; && printf 'x\n' | xargs >/dev/null
EOF
  # Fails when a caller variable (CARGO_HOME, SMOKE_LEAK) is inherited.
  cat >"$1/scripts/uses-clean-env.sh" <<'EOF'
#!/bin/sh
[ -z "${CARGO_HOME:-}" ] && [ -z "${SMOKE_LEAK:-}" ]
EOF
  cp "$1/scripts/uses-posix.sh" "$1/scripts/a..b.sh"
  for t in cargo go node python; do
    printf '#!/bin/sh\n%s --version\n' "$t" >"$1/scripts/uses-$t.sh"
  done
  chmod 755 "$1"/scripts/*.sh
  printf '#!/bin/sh\nexit 0\n' >"$1/scripts/no-exec.sh"
  chmod 644 "$1/scripts/no-exec.sh"
}
src="$TMP/src"
fixture_tree "$src"

smoke() { PATH="$HOST_PATH" sh "$SMOKE" "$@" >"$TMP/out" 2>&1; }

# The fixtures themselves run on the host: what fails below is the allowlist.
for t in cargo go node python; do
  PATH="$HOST_PATH" "$src/scripts/uses-$t.sh" >/dev/null 2>&1
  expect "the uses-$t fixture runs on the toolchain host" 0 $?
done

smoke --modes writer --source "$src" --entry scripts/uses-posix.sh
expect "a POSIX-and-git entry point passes under the allowlist" 0 $?
smoke --modes writer --source "$src" --entry scripts/uses-exec-utilities.sh
expect "builtin-shadowed POSIX utilities stay reachable through PATH" 0 $?
smoke --modes writer --source "$src" --entry scripts/a..b.sh
expect "an entry name holding .. inside a segment is accepted" 0 $?

CARGO_HOME=/opt/cargo SMOKE_LEAK=1 PATH="$HOST_PATH" sh "$SMOKE" --modes writer \
  --source "$src" --entry scripts/uses-clean-env.sh >"$TMP/out" 2>&1
expect "the entry point inherits no caller variable" 0 $?

for t in cargo go node python; do
  smoke --modes writer --source "$src" --entry "scripts/uses-$t.sh"
  expect "an entry point invoking $t fails under the allowlist" 1 $?
  says "the $t failure names the entry point" "scripts/uses-$t.sh failed under the allowlist PATH"
done

smoke --modes writer --source "$src" --entry scripts/no-exec.sh
expect "an entry point without its execute bit fails" 1 $?
says "the execute-bit failure names the entry point" "scripts/no-exec.sh failed under the allowlist PATH"

# The installer runs under the allowlist too.
bad_src="$TMP/bad-src"
fixture_tree "$bad_src"
printf '#!/bin/sh\npython --version\n' >"$bad_src/scripts/install.sh"
smoke --modes writer --source "$bad_src" --entry scripts/uses-posix.sh
expect "an installer invoking python fails under the allowlist" 1 $?
says "the installer failure names the writer" "writer mode: scripts/install.sh failed under the allowlist PATH"

# The named entry point through the real writer install. Its shim execs the
# core, built from the tree with the host's own go, so the stub toolchain is
# left off this run's PATH; the exercise itself still runs narrowed.
sh "$SMOKE" --modes writer >"$TMP/out" 2>&1
rc=$?
expect "the writer mode runs scripts/step-record.sh under the allowlist" 0 "$rc"
[ "$rc" -eq 0 ] || cat "$TMP/out" >&2

# The marketplace mode against a stub CLI, which records each call and, on
# `plugin install`, lays down the copy a real install would: the marketplace
# it was handed, under the scratch plugin cache, at as many versions as
# STUB_VERSIONS names.
stub="$TMP/stub-bin"
mkdir -p "$stub"
cat >"$stub/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_LOG"
case "$1 $2" in
  "plugin marketplace")
    [ "${STUB_FAIL:-}" != add ] || exit 1
    # What the CLI was handed: the manifest and the tree beside it.
    cp "$4/.claude-plugin/marketplace.json" "$STUB_SEEN/marketplace.json"
    ls -A "$4" >"$STUB_SEEN/listing"
    printf '%s\n' "$4" >"$STUB_SEEN/added"
    ;;
  "plugin install")
    [ "${STUB_FAIL:-}" != install ] || exit 1
    added=$(cat "$STUB_SEEN/added")
    for v in $STUB_VERSIONS; do
      mkdir -p "$CLAUDE_CONFIG_DIR/plugins/cache/planwright/planwright/$v"
      cp -Rp "$added/." "$CLAUDE_CONFIG_DIR/plugins/cache/planwright/planwright/$v/"
    done
    ;;
esac
EOF
chmod 755 "$stub/claude"
# market <entry> [<VAR>=<value>...]: the marketplace mode against the stub,
# its settings passed through env so none outlives the call (a POSIX-mode
# bash keeps a prefix assignment to a function).
market() {
  m_entry=$1
  shift
  env STUB_LOG="$TMP/stub.log" STUB_SEEN="$TMP/seen" PATH="$stub:$HOST_PATH" \
    STUB_VERSIONS=1.0.0 STUB_FAIL= "$@" \
    sh "$SMOKE" --modes marketplace --source "$src" --entry "$m_entry" >"$TMP/out" 2>&1
}

# The source's own marketplace entry follows a ref on its remote, as the
# shipped one does, and the tree is a checkout carrying dotfiles.
mkdir -p "$src/.claude-plugin" "$src/.git" "$TMP/seen"
: >"$src/.dotfile"
: >"$src/..dotfile"
cat >"$src/.claude-plugin/marketplace.json" <<'EOF'
{ "name": "planwright", "plugins": [{ "name": "planwright", "source": { "source": "url", "url": "https://example.invalid/planwright.git", "ref": "release" } }] }
EOF
cp "$src/.claude-plugin/marketplace.json" "$TMP/shipped-marketplace.json"

: >"$TMP/stub.log"
market scripts/uses-posix.sh
expect "the marketplace mode runs the installed copy's entry point" 0 $?
if grep -q "^plugin marketplace add /" "$TMP/stub.log" \
  && grep -qx "plugin install planwright@planwright" "$TMP/stub.log"; then
  ok "the marketplace mode adds a marketplace and installs planwright@planwright"
else
  bad "the marketplace mode adds a marketplace and installs planwright@planwright"
  cat "$TMP/stub.log" >&2
fi
# The marketplace added is a copy of the source that lists the copy itself, so
# the install is the tree under test and never the remote ref.
if grep -qx "plugin marketplace add $src" "$TMP/stub.log"; then
  bad "the marketplace mode adds the source itself, whose entry follows a remote ref"
else
  ok "the marketplace mode does not add the source itself"
fi
if grep -q '"source": *"\./"' "$TMP/seen/marketplace.json" 2>/dev/null \
  && ! grep -q 'example\.invalid' "$TMP/seen/marketplace.json"; then
  ok "the marketplace added lists the plugin at the copy's own root"
else
  bad "the marketplace added lists the plugin at the copy's own root"
fi
if grep -qx scripts "$TMP/seen/listing" 2>/dev/null && grep -qx '\.dotfile' "$TMP/seen/listing" \
  && grep -qx '\.\.dotfile' "$TMP/seen/listing"; then
  ok "the marketplace added carries the source tree, dotfiles included"
else
  bad "the marketplace added carries the source tree, dotfiles included"
fi
if grep -qx '\.git' "$TMP/seen/listing" 2>/dev/null; then
  bad "the marketplace added carries the source's .git"
else
  ok "the marketplace added leaves the source's .git behind"
fi
if cmp -s "$src/.claude-plugin/marketplace.json" "$TMP/shipped-marketplace.json"; then
  ok "the source's own marketplace manifest is left as shipped"
else
  bad "the source's own marketplace manifest is left as shipped"
fi
market scripts/uses-node.sh
expect "a marketplace entry point invoking node fails under the allowlist" 1 $?

# A source whose manifest is a link, or is read-only in a read-only directory,
# is replaced in the copy and never written through.
# handed_scratch_manifest <label>: the CLI was handed the scratch manifest.
handed_scratch_manifest() {
  if grep -q '"source": *"\./"' "$TMP/seen/marketplace.json" 2>/dev/null; then ok "$1"; else bad "$1"; fi
}
link_src="$TMP/link-src"
fixture_tree "$link_src"
mkdir -p "$link_src/.claude-plugin"
printf 'outside\n' >"$TMP/outside"
ln -s "$TMP/outside" "$link_src/.claude-plugin/marketplace.json"
rm -f "$TMP/seen/marketplace.json"
env STUB_LOG="$TMP/stub.log" STUB_SEEN="$TMP/seen" PATH="$stub:$HOST_PATH" STUB_VERSIONS=1.0.0 STUB_FAIL= \
  sh "$SMOKE" --modes marketplace --source "$link_src" --entry scripts/uses-posix.sh >"$TMP/out" 2>&1
expect "a source whose marketplace manifest is a link still installs" 0 $?
handed_scratch_manifest "the linked manifest is replaced by the scratch one"
if [ "$(cat "$TMP/outside")" = outside ]; then
  ok "the link's target is left as it was"
else
  bad "the scratch manifest was written through the source's link"
fi
rm "$link_src/.claude-plugin/marketplace.json"
printf '{}\n' >"$link_src/.claude-plugin/marketplace.json"
chmod 444 "$link_src/.claude-plugin/marketplace.json"
chmod 555 "$link_src/.claude-plugin"
rm -f "$TMP/seen/marketplace.json"
if [ ! -w "$link_src/.claude-plugin/marketplace.json" ] && [ ! -w "$link_src/.claude-plugin" ]; then
  env STUB_LOG="$TMP/stub.log" STUB_SEEN="$TMP/seen" PATH="$stub:$HOST_PATH" STUB_VERSIONS=1.0.0 STUB_FAIL= \
    sh "$SMOKE" --modes marketplace --source "$link_src" --entry scripts/uses-posix.sh >"$TMP/out" 2>&1
  expect "a source whose manifest and its directory are read-only still installs" 0 $?
  handed_scratch_manifest "the read-only manifest is replaced by the scratch one"
else
  echo "skip: read-only manifest: the running user still writes under modes 444 and 555"
fi
chmod 755 "$link_src/.claude-plugin"
dir_src="$TMP/dir-src"
fixture_tree "$dir_src"
mkdir -p "$TMP/outside-dir"
ln -s "$TMP/outside-dir" "$dir_src/.claude-plugin"
env STUB_LOG="$TMP/stub.log" STUB_SEEN="$TMP/seen" PATH="$stub:$HOST_PATH" STUB_VERSIONS=1.0.0 STUB_FAIL= \
  sh "$SMOKE" --modes marketplace --source "$dir_src" --entry scripts/uses-posix.sh >"$TMP/out" 2>&1
expect "a source whose manifest directory is a link fails the run" 1 $?
says "the linked manifest directory is named" "is a symbolic link"
if [ -e "$TMP/outside-dir/marketplace.json" ]; then
  bad "the scratch manifest was written into the linked directory's target"
else
  ok "nothing is written into the linked directory's target"
fi
market scripts/uses-posix.sh STUB_FAIL=add
expect "a failed marketplace add fails the run" 1 $?
says "the add failure is named" "claude plugin marketplace add failed"
market scripts/uses-posix.sh STUB_FAIL=install
expect "a failed plugin install fails the run" 1 $?
says "the install failure is named" "claude plugin install failed"
market scripts/uses-posix.sh STUB_VERSIONS=
expect "an install that lays down no copy fails the run" 1 $?
says "the missing copy is named" "no installed copy"
market scripts/uses-posix.sh 'STUB_VERSIONS=1.0.0 1.0.1'
expect "two installed versions fail the run" 1 $?
says "the ambiguous copy is named" "more than one installed version"

# bare_path <dir> <tool>...: a PATH directory holding only the named tools.
bare_path() {
  bp_dir=$1
  shift
  mkdir -p "$bp_dir"
  for t in "$@"; do
    p=$(command -v "$t") && case $p in /*) ln -s "$p" "$bp_dir/$t" ;; esac
  done
}
bare_path "$TMP/no-cli" sh env mktemp mkdir rm ln tr cat cp dirname git
PATH="$TMP/no-cli" sh "$SMOKE" --modes marketplace --source "$src" >"$TMP/out" 2>&1
expect "the marketplace mode without a claude CLI fails" 1 $?
says "the missing CLI is named" "no claude on PATH"
bare_path "$TMP/no-git" sh env mktemp mkdir rm ln tr cat cp dirname
PATH="$TMP/no-git" sh "$SMOKE" --modes writer --source "$src" >"$TMP/out" 2>&1
expect "a host without git fails before installing" 1 $?
says "the missing git is named" "no git on PATH"

smoke --modes writer,carrier
expect "an unknown delivery mode is a usage error" 2 $?
smoke --modes ''
expect "an empty mode list is a usage error" 2 $?
smoke --modes ' '
expect "a blank mode list is a usage error" 2 $?
smoke --modes 'writer marketplace'
expect "a space-separated mode list is a usage error" 2 $?
smoke --modes writer,writer
expect "a mode named twice is a usage error" 2 $?
smoke --modes writer --source "$src" --entry /bin/true
expect "an absolute entry path is a usage error" 2 $?
smoke --modes writer --source "$src" --entry ../src/scripts/uses-posix.sh
expect "an entry path climbing out of the installed root is a usage error" 2 $?
smoke --entry
expect "a flag without its value is a usage error" 2 $?
smoke --modes writer --source "$src" --entry ''
expect "an empty entry path is a usage error" 2 $?
smoke --modes writer --source '' --entry scripts/uses-posix.sh
expect "an empty source is a usage error" 2 $?
smoke --verbose
expect "an unknown argument is a usage error" 2 $?
smoke --source "$TMP"
expect "a source without scripts/install.sh is a usage error" 2 $?

if [ "$failures" -gt 0 ]; then
  printf '%d failure(s)\n' "$failures" >&2
  exit 1
fi
printf 'all install-smoke tests passed\n'
