#!/bin/bash
# Tests for scripts/check-core-shims.sh — every scripts/<name>.sh whose body
# moved into the core is a shim that execs the stable command name
# (core-rewrite REQ-B1.5).
#
# Each case builds a small tree; the real tree is covered by
# `mise run check:core-shims`.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-core-shims.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-core-shims.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-core-shims.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-core-shims.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

# new_tree <dir>: the launcher, one ordinary script, and one good shim.
new_tree() {
  mkdir -p "$1/libexec" "$1/scripts"
  cp "$REPO_ROOT/libexec/planwright" "$1/libexec/"
  printf '#!/bin/sh\necho plain\n' >"$1/scripts/plain.sh"
  cat >"$1/scripts/replay.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: replay
# Replays a window of recorded prompts through the core.
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" replay "$@"
EOF
  chmod +x "$1/scripts/plain.sh" "$1/scripts/replay.sh"
}

run_g() {
  rc=0
  "$G" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# --- a tree of good shims passes.
new_tree "$tmp/ok"
run_g "$tmp/ok"
[ "$rc" = 0 ] || fail "good tree: exit $rc: $(cat "$tmp/err")"

# --- every shipped shim finds its launcher when scripts/ is reached through a
# link: the libexec/ beside the real directory, not beside the link.
mkdir -p "$tmp/inst/libexec" "$tmp/inst/scripts" "$tmp/elsewhere"
# shellcheck disable=SC2016 # expanded by the stub at run time
printf '#!/bin/sh\nprintf "%%s\\n" "$1"\n' >"$tmp/inst/libexec/planwright"
chmod +x "$tmp/inst/libexec/planwright"
ln -s "$tmp/inst/scripts" "$tmp/elsewhere/linked"
linked=0
for shim in "$REPO_ROOT"/scripts/*.sh; do
  verb=$(sed -n 's/^# planwright-core-shim: //p' "$shim")
  [ -n "$verb" ] || continue
  cp "$shim" "$tmp/inst/scripts/"
  got=$(/bin/sh "$tmp/elsewhere/linked/${shim##*/}" 2>&1) || :
  [ "$got" = "$verb" ] || fail "${shim##*/} through a linked scripts/: $got"
  linked=1
done
[ "$linked" = 1 ] || fail "no shipped shim was run through a link"

# --- a shim that execs the executable by its versioned path fails.
new_tree "$tmp/bypass"
cat >"$tmp/bypass/scripts/replay.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: replay
exec "$HOME/.claude/plugins/data/planwright-planwright/core/1.0.0/linux-amd64/planwright" replay "$@"
EOF
run_g "$tmp/bypass"
[ "$rc" = 1 ] || fail "bypassing shim: exit $rc, want 1"
grep -q 'scripts/replay.sh' "$tmp/err" || fail "bypassing shim: the finding does not name the file"

# --- a shim that resolves its own libexec/ but execs anything other than the
# launcher there fails: the exec line alone is the bypass. A bare
# `planwright` resolves from the caller's PATH, which may hold another
# install's launcher.
# shellcheck disable=SC2016 # the shim's own text, compared literally
for target in planwright \
  '"$HOME/.claude/plugins/data/planwright-planwright/core/1.0.0/linux-amd64/planwright"'; do
  new_tree "$tmp/bypass2"
  T=$target awk '/^exec "\$libexec\/planwright" / { print "exec " ENVIRON["T"] " replay \"$@\""; next } { print }' \
    "$tmp/bypass2/scripts/replay.sh" >"$tmp/s"
  mv "$tmp/s" "$tmp/bypass2/scripts/replay.sh"
  grep -q '^libexec=' "$tmp/bypass2/scripts/replay.sh" || fail "bypass2 fixture lost its libexec line"
  grep -q '"\$libexec/planwright"' "$tmp/bypass2/scripts/replay.sh" && fail "bypass2 fixture kept the launcher exec"
  run_g "$tmp/bypass2"
  [ "$rc" = 1 ] || fail "shim exec'ing $target: exit $rc, want 1"
  rm -rf "$tmp/bypass2"
done

# ...even when the first script in glob order is a dangling symlink, which
# must not stop the marker search.
new_tree "$tmp/dangling"
cp "$tmp/bypass/scripts/replay.sh" "$tmp/dangling/scripts/replay.sh"
ln -s "$tmp/dangling/no-such-target" "$tmp/dangling/scripts/aaa.sh"
run_g "$tmp/dangling"
[ "$rc" = 1 ] || fail "dangling first script: exit $rc, want 1"
grep -q 'scripts/replay.sh' "$tmp/err" || fail "dangling first script: the bypassing shim went unchecked: $(cat "$tmp/err")"

# --- a shim under another interpreter fails, its code otherwise exact.
new_tree "$tmp/shebang"
sed '1s|^#!/bin/sh$|#!/bin/bash|' "$tmp/shebang/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/shebang/scripts/replay.sh"
run_g "$tmp/shebang"
[ "$rc" = 1 ] || fail "shim under #!/bin/bash: exit $rc, want 1"
grep -q 'first line is #!/bin/sh' "$tmp/err" || fail "shim under #!/bin/bash: the finding does not name the first line"

# --- a script that cannot be read is a finding, never a skipped non-shim.
new_tree "$tmp/unreadable"
chmod 000 "$tmp/unreadable/scripts/plain.sh"
if [ ! -r "$tmp/unreadable/scripts/plain.sh" ]; then
  run_g "$tmp/unreadable"
  [ "$rc" = 1 ] || fail "unreadable script: exit $rc, want 1"
  grep -q 'scripts/plain.sh: cannot be read' "$tmp/err" || fail "unreadable script: the finding does not name it"
else
  printf '%s\n' 'skip: unreadable script (this user reads a mode-000 file, as root does)'
fi
chmod 644 "$tmp/unreadable/scripts/plain.sh"

# --- a shim doing anything beside the exec fails.
new_tree "$tmp/extra"
awk '{ print } /^libexec=/ { print "rm -f \"$HOME/x\"" }' "$tmp/extra/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/extra/scripts/replay.sh"
run_g "$tmp/extra"
[ "$rc" = 1 ] || fail "shim with an extra command: exit $rc, want 1"
grep -q "scripts/replay.sh: a shim's code is exactly" "$tmp/err" || fail "shim with an extra command: refused for another reason: $(cat "$tmp/err")"

# --- a shim exec'ing a verb other than its marker names fails.
new_tree "$tmp/verb"
# shellcheck disable=SC2016 # the shim's own text
sed 's|^exec "$libexec/planwright" replay|exec "$libexec/planwright" fixtures|' "$tmp/verb/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/verb/scripts/replay.sh"
run_g "$tmp/verb"
[ "$rc" = 1 ] || fail "shim with a mismatched verb: exit $rc, want 1"
grep -q "scripts/replay.sh: a shim's code is exactly" "$tmp/err" || fail "shim with a mismatched verb: refused for another reason: $(cat "$tmp/err")"

# --- a shim resolving the launcher from PATH alone (no ../libexec) fails: it
# could reach another install's launcher and its pin.
new_tree "$tmp/path"
# shellcheck disable=SC2016 # the shim's own text
grep -v '^libexec=' "$tmp/path/scripts/replay.sh" | sed 's|^exec "$libexec/planwright"|exec planwright|' >"$tmp/s"
mv "$tmp/s" "$tmp/path/scripts/replay.sh"
run_g "$tmp/path"
[ "$rc" = 1 ] || fail "shim without its own libexec: exit $rc, want 1"
grep -q "scripts/replay.sh: a shim's code is exactly" "$tmp/err" || fail "shim without its own libexec: refused for another reason: $(cat "$tmp/err")"

# --- a malformed marker fails rather than being skipped.
new_tree "$tmp/marker"
sed 's/^# planwright-core-shim: replay$/# planwright-core-shim: Replay;rm/' "$tmp/marker/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/marker/scripts/replay.sh"
run_g "$tmp/marker"
[ "$rc" = 1 ] || fail "malformed marker: exit $rc, want 1"
grep -q 'must name one verb of lowercase words' "$tmp/err" || fail "malformed marker: refused for another reason: $(cat "$tmp/err")"

# --- a marker naming no verb, and two marker lines in one shim, fail.
new_tree "$tmp/noverb"
sed 's/^# planwright-core-shim: replay$/# planwright-core-shim:/' "$tmp/noverb/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/noverb/scripts/replay.sh"
run_g "$tmp/noverb"
[ "$rc" = 1 ] || fail "marker without a verb: exit $rc, want 1"
grep -q 'must name one verb of lowercase words' "$tmp/err" || fail "marker without a verb: refused for another reason: $(cat "$tmp/err")"
new_tree "$tmp/twomarkers"
awk '{ print } /^# planwright-core-shim: replay$/ { print "# planwright-core-shim: fixtures" }' \
  "$tmp/twomarkers/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/twomarkers/scripts/replay.sh"
run_g "$tmp/twomarkers"
[ "$rc" = 1 ] || fail "two marker lines: exit $rc, want 1"
grep -q 'must name one verb of lowercase words' "$tmp/err" || fail "two marker lines: refused for another reason: $(cat "$tmp/err")"

# --- usage errors and a root with no scripts/ exit 2, never as a finding.
rc=0
"$G" --root >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "--root with no value: exit $rc, want 2"
grep -q 'needs a directory' "$tmp/err" || fail "--root with no value: $(cat "$tmp/err")"
rc=0
"$G" --bogus >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "unknown option: exit $rc, want 2"
grep -q '^usage:' "$tmp/err" || fail "unknown option: $(cat "$tmp/err")"
mkdir -p "$tmp/noscripts"
run_g "$tmp/noscripts"
[ "$rc" = 2 ] || fail "root with no scripts/: exit $rc, want 2"
grep -q 'has no scripts/ directory' "$tmp/err" || fail "root with no scripts/: $(cat "$tmp/err")"

# --- a verb outside the lowercase form fails even when the exec matches it,
# so only the verb's own check can refuse it.
new_tree "$tmp/upper"
# shellcheck disable=SC2016 # the shim's own text
sed 's/^# planwright-core-shim: replay$/# planwright-core-shim: Replay/; s|^exec "$libexec/planwright" replay|exec "$libexec/planwright" Replay|' \
  "$tmp/upper/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/upper/scripts/replay.sh"
run_g "$tmp/upper"
[ "$rc" = 1 ] || fail "uppercase verb: exit $rc, want 1"
grep -q 'must name one verb of lowercase words' "$tmp/err" || fail "uppercase verb: refused for another reason: $(cat "$tmp/err")"

# --- no launcher, or one not executable, fails closed.
new_tree "$tmp/nolauncher"
chmod -x "$tmp/nolauncher/libexec/planwright"
run_g "$tmp/nolauncher"
[ "$rc" = 1 ] || fail "launcher not executable: exit $rc, want 1"

# --- a shim runs through the launcher: with a fixture release served, the
# good shim reaches the verb.
case $(uname -s) in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) fail "unsupported OS: $(uname -s)" ;;
esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "unsupported architecture: $(uname -m)" ;;
esac
t="$tmp/run"
new_tree "$t"
mkdir -p "$t/.claude-plugin" "$t/rel"
cp "$REPO_ROOT/scripts/lock-lib.sh" "$t/scripts/"
printf '{\n  "name": "planwright",\n  "version": "1.0.0"\n}\n' >"$t/.claude-plugin/plugin.json"
cat >"$t/rel/planwright-1.0.0-$os-$arch" <<'EOF'
#!/bin/sh
case $1 in --version) echo "planwright 1.0.0" ;; *) echo "verb: $*" ;; esac
EOF
printf '{}\n' >"$t/rel/planwright-1.0.0.sigstore.json"
printf '#!/bin/sh\nexit 0\n' >"$t/rel/attest-verify"
chmod +x "$t/rel/attest-verify"
if command -v sha256sum >/dev/null 2>&1; then
  s=$(sha256sum "$t/rel/planwright-1.0.0-$os-$arch" | awk '{print $1}')
else
  s=$(shasum -a 256 "$t/rel/planwright-1.0.0-$os-$arch" | awk '{print $1}')
fi
printf 'version 1.0.0\n%s  planwright-1.0.0-%s-%s\n' "$s" "$os" "$arch" >"$t/rel/release.sha256"
out=$(PATH=/usr/bin:/bin PLANWRIGHT_CORE_HOME="$tmp/home" PLANWRIGHT_CORE_FIXTURE_RELEASE="$t/rel" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
  "$t/scripts/replay.sh" --window 1h) || fail "shim through the launcher: exit $?"
[ "$out" = "verb: replay --window 1h" ] || fail "shim through the launcher printed: $out"

# --- the shim's own libexec/ wins over another `planwright` earlier on PATH.
mkdir -p "$tmp/decoy"
printf '#!/bin/sh\necho decoy\n' >"$tmp/decoy/planwright"
chmod +x "$tmp/decoy/planwright"
out=$(PATH="$tmp/decoy:/usr/bin:/bin" PLANWRIGHT_CORE_HOME="$tmp/home" PLANWRIGHT_CORE_FIXTURE_RELEASE="$t/rel" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
  "$t/scripts/replay.sh" --window 1h) || fail "shim beside a decoy: exit $?"
[ "$out" = "verb: replay --window 1h" ] || fail "shim beside a decoy reached: $out"

# --- a relative call finds its own libexec/ whatever the caller's CDPATH: a
# decoy tree on CDPATH holding scripts/ and libexec/planwright is never reached.
mkdir -p "$tmp/cdecoy/scripts" "$tmp/cdecoy/libexec"
printf '#!/bin/sh\necho cdpath decoy\n' >"$tmp/cdecoy/libexec/planwright"
chmod +x "$tmp/cdecoy/libexec/planwright"
out=$(cd "$t" && CDPATH="$tmp/cdecoy" PATH=/usr/bin:/bin PLANWRIGHT_CORE_HOME="$tmp/home" \
  PLANWRIGHT_CORE_FIXTURE_RELEASE="$t/rel" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
  scripts/replay.sh --window 1h) || fail "relative shim under CDPATH: exit $?"
[ "$out" = "verb: replay --window 1h" ] || fail "relative shim under CDPATH reached: $out"

# --- a shim facing an executable from another release fails closed with
# the reserved code, and the verb never runs.
cat >"$tmp/home/1.0.0/$os-$arch/planwright" <<'EOF'
#!/bin/sh
case $1 in --version) echo "planwright 0.9.0" ;; *) echo "verb ran: $*" ;; esac
EOF
# Its stored hash matches it, so the pin is what refuses it.
skewed="$tmp/home/1.0.0/$os-$arch/planwright"
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "$skewed" | awk '{print $1}' >"$skewed.sha256"
else
  shasum -a 256 "$skewed" | awk '{print $1}' >"$skewed.sha256"
fi
rc=0
out=$(PATH=/usr/bin:/bin PLANWRIGHT_CORE_HOME="$tmp/home" PLANWRIGHT_CORE_FIXTURE_RELEASE="$t/rel" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
  "$t/scripts/replay.sh" --window 1h 2>"$tmp/err") || rc=$?
[ "$rc" = 69 ] || fail "shim facing a skewed executable: exit $rc, want 69"
[ -z "$out" ] || fail "shim facing a skewed executable ran the verb: $out"
grep -q 'is not the asset' "$tmp/err" || fail "shim facing a skewed executable: not refused against the pin: $(cat "$tmp/err")"

echo "PASS: test-check-core-shims.sh"
