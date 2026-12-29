#!/bin/bash
# Tests for what libexec/planwright does when the installed plugin's core is
# not on the machine: the session-start pre-download, the fetch's retries,
# the last verified copy kept running, the hook path with no verified copy,
# and the mirror and offline settings (core-rewrite REQ-B1.12, REQ-B1.15,
# REQ-B1.17, REQ-B1.18).
#
# Every case serves a local fixture release, with a shell script standing in
# for the executable, so no toolchain is needed.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-delivery-fallback.sh

# shellcheck disable=SC2015 # fail exits, so its arm runs only when a check failed
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME PLANWRIGHT_CORE_FIXTURE_RELEASE PLANWRIGHT_CORE_FIXTURE_BOUND
export PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-delivery-fallback.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
# The launcher names paths under its physical root, and TMPDIR may sit behind
# a symlink (macOS /var -> /private/var).
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot resolve $tmp"
# Outside any repository, so no repository layer of the settings applies.
cd "$tmp" || fail "cannot enter $tmp"

case $(uname -s) in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) fail "unsupported test host $(uname -s)" ;;
esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "unsupported test arch $(uname -m)" ;;
esac
plat="$os-$arch"

sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# new_tree <dir> <version> [<safety list>]: a plugin tree holding the
# launcher, the scripts it reads settings through, a manifest at <version>,
# and a defaults file carrying the core's delivery settings.
new_tree() {
  mkdir -p "$1/libexec" "$1/scripts" "$1/.claude-plugin" "$1/core" "$1/config"
  cp "$REPO_ROOT/libexec/planwright" "$1/libexec/planwright"
  cp "$REPO_ROOT"/scripts/*.sh "$1/scripts/"
  cat >"$1/.claude-plugin/plugin.json" <<EOF
{
  "name": "planwright",
  "version": "$2",
  "repository": "https://github.com/example/planwright"
}
EOF
  printf 'version none\n' >"$1/core/release.sha256"
  cat >"$1/config/defaults.yml" <<EOF
core_hook_time_limit: 10s
core_mirror: origin
core_offline: "false"
core_fetch_retries: 2
core_fetch_time_bound: 60s
core_safety_hooks: ${3-guarded}
core_repair_command: scripts/core-fetch.sh
EOF
}

# set_key <tree> <key> <value>: rewrite one key of the tree's defaults file.
set_key() {
  grep -v "^$2:" "$1/config/defaults.yml" >"$1/config/defaults.new"
  printf '%s: %s\n' "$2" "$3" >>"$1/config/defaults.new"
  mv "$1/config/defaults.new" "$1/config/defaults.yml"
}

# new_release <dir> <version> [<unknown>]: a fixture release whose asset
# reports <version>, behaving per the PW_TEST_MODE its caller sets, with its
# pin, a bundle, and an attestation verifier that logs each call and fails
# while a file named attest-fail sits beside it, or waits while one named
# attest-wait does. The asset appends its arguments to PW_TEST_LOG when that is
# set, and does not know a command matching the pattern <unknown>.
new_release() {
  r=$1 v=$2 unknown=${3-}
  mkdir -p "$r"
  cat >"$r/planwright-$v-$plat" <<EOF
#!/bin/sh
case \${1-} in
  --version | version) printf '%s\n' "planwright $v"; exit 0 ;;
esac
[ -z "\${PW_TEST_LOG-}" ] || printf '%s\n' "\$*" >>"\$PW_TEST_LOG"
case \${1-} in
  ${unknown:-no-such-command}) printf '%s\n' "planwright: unknown command \\"\$1\\"" >&2; exit 2 ;;
esac
case \${PW_TEST_MODE-} in
  crash) kill -SEGV \$\$ ;;
  fail) exit 1 ;;
  hang) exec sleep 30 ;;
  slow) sleep 4 ;;
  deny) printf '%s\n' "core $v denied" >&2; exit 2 ;;
  panic) printf '%s\n' "fatal error: failed to create new OS thread" >&2; exit 2 ;;
esac
case "\$#\${1-}" in
  1fleet-state | 1orchestrate-lock | 1mc-rules) printf '%s\n' "usage: \$1.sh" >&2; exit 2 ;;
esac
input=\$(cat)
printf '%s\n' "core $v ran: \$* [\$input]"
EOF
  printf '{}\n' >"$r/planwright-$v.sigstore.json"
  cat >"$r/attest-verify" <<'EOF'
#!/bin/sh
d=$(cd "$(dirname "$0")" && pwd)
printf '%s\n' "$1" >>"$d/attest.log"
while [ -e "$d/attest-wait" ]; do sleep 1; done
[ ! -e "$d/attest-hang" ] || exec sleep 30
[ ! -e "$d/attest-fail" ]
EOF
  chmod +x "$r/attest-verify"
  {
    printf 'version %s\n' "$v"
    printf '%s  planwright-%s-%s\n' "$(sha "$r/planwright-$v-$plat")" "$v" "$plat"
  } >"$r/release.sha256"
}

# run_l <tree> <home> <release> <args...>: run the launcher with an empty
# stdin unless STDIN names a file, capturing stdout, stderr and the status.
run_l() {
  t=$1 h=$2 rel=$3
  shift 3
  rc=0
  PLANWRIGHT_CORE_HOME=$h PLANWRIGHT_CORE_FIXTURE_RELEASE=$rel \
    "$t/libexec/planwright" "$@" <"${STDIN:-/dev/null}" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

attempts() {
  if [ -e "$1/attest.log" ]; then wc -l <"$1/attest.log" | tr -d ' '; else echo 0; fi
}

# wait_for <seconds> <test...>: poll until the test holds or the time runs out.
wait_for() {
  wf_n=$(($1 * 5))
  shift
  while [ "$wf_n" -gt 0 ]; do
    "$@" && return 0
    sleep 0.2
    wf_n=$((wf_n - 1))
  done
  return 1
}

# A verified 1.2.2 copy in <home>, installed by a 1.2.2 tree.
install_old() {
  new_tree "$tmp/old-tree" 1.2.2
  new_release "$tmp/old-rel" 1.2.2
  run_l "$tmp/old-tree" "$1" "$tmp/old-rel" --version
  [ "$rc" = 0 ] || fail "installing the 1.2.2 copy: exit $rc: $(cat "$tmp/err")"
}

# --- REQ-B1.17: a tampered asset and a wrong checksum are each refused and
# never run, after the fetch step's retries.
t="$tmp/t1"
new_tree "$t" 1.2.3
new_release "$tmp/r1" 1.2.3
: >"$tmp/r1/attest-fail"
run_l "$t" "$tmp/h1" "$tmp/r1" --core-fetch
[ "$rc" = 69 ] || fail "failed verification: --core-fetch exited $rc, want 69: $(cat "$tmp/err")"
[ "$(attempts "$tmp/r1")" = 3 ] || fail "failed verification: $(attempts "$tmp/r1") attempts, want 1 + core_fetch_retries (3)"
grep -q 'attempt 1 of 3' "$tmp/err" || fail "failed verification: the retries are not said: $(cat "$tmp/err")"
[ ! -e "$tmp/h1/1.2.3/$plat/planwright" ] || fail "failed verification: the copy was installed"
printf '# tampered\n' >>"$tmp/r1/planwright-1.2.3-$plat"
rm -f "$tmp/r1/attest-fail" "$tmp/r1/attest.log"
run_l "$t" "$tmp/h1" "$tmp/r1" --core-fetch
[ "$rc" = 69 ] || fail "tampered asset: --core-fetch exited $rc, want 69"
grep -c 'does not match the checksum' "$tmp/err" | grep -qx 3 || fail "tampered asset: not refused on each of 3 attempts: $(cat "$tmp/err")"
[ ! -e "$tmp/h1/1.2.3/$plat/planwright" ] || fail "tampered asset: the copy was installed"
# The retry count is the setting's.
set_key "$t" core_fetch_retries 0
run_l "$t" "$tmp/h1" "$tmp/r1" --core-fetch
grep -c 'does not match the checksum' "$tmp/err" | grep -qx 1 || fail "core_fetch_retries 0 still retried: $(cat "$tmp/err")"
# A retry that succeeds installs the copy.
t="$tmp/t1b"
new_tree "$t" 1.2.3
new_release "$tmp/r1b" 1.2.3
cat >"$tmp/r1b/attest-verify" <<'EOF'
#!/bin/sh
d=$(cd "$(dirname "$0")" && pwd)
printf '%s\n' "$1" >>"$d/attest.log"
[ "$(wc -l <"$d/attest.log")" -ge 2 ]
EOF
run_l "$t" "$tmp/h1b" "$tmp/r1b" --core-fetch
[ "$rc" = 0 ] || fail "retry that succeeds: exit $rc: $(cat "$tmp/err")"
[ -x "$tmp/h1b/1.2.3/$plat/planwright" ] || fail "retry that succeeds: nothing installed"
# Repair on a verified install fetches nothing.
run_l "$t" "$tmp/h1b" "$tmp/r1b" --core-fetch
[ "$rc" = 0 ] && [ "$(attempts "$tmp/r1b")" = 2 ] || fail "repair over a verified install fetched again ($rc)"

# --- REQ-B1.17: with a verified older copy present and the installed
# version's fetch refused, the older copy runs; the failed fetch leaves it in
# place; and session start warns naming both versions.
t="$tmp/t2"
install_old "$tmp/h2"
new_tree "$t" 1.2.3
new_release "$tmp/r2" 1.2.3
: >"$tmp/r2/attest-fail"
run_l "$t" "$tmp/h2" "$tmp/r2" --core-fetch
[ "$rc" = 69 ] || fail "older copy: the refused fetch exited $rc"
[ -x "$tmp/h2/1.2.2/$plat/planwright" ] || fail "older copy: a failed fetch removed the verified copy"
run_l "$t" "$tmp/h2" "$tmp/r2" status
[ "$rc" = 0 ] || fail "older copy: a verb exited $rc: $(cat "$tmp/err")"
grep -q 'core 1.2.2 ran: status' "$tmp/out" || fail "older copy: the older copy did not run: $(cat "$tmp/out")"
[ "$(attempts "$tmp/r2")" = 3 ] || fail "older copy: a verb call fetched again instead of running the verified copy"
run_l "$t" "$tmp/h2" "$tmp/r2" --core-fetch --session-start
[ "$rc" = 0 ] || fail "older copy: session start exited $rc"
grep -q '"systemMessage"' "$tmp/out" && grep -q '1\.2\.3' "$tmp/out" && grep -q '1\.2\.2' "$tmp/out" \
  || fail "older copy: session start gave no warning naming both versions: $(cat "$tmp/out")"
grep -q "Repair: $t/scripts/core-fetch.sh\"" "$tmp/out" \
  || fail "older copy: the session-start warning names no repair command: $(cat "$tmp/out")"
# ...and still starts the fetch behind the warning; it is let finish first.
wait_for 10 grep -q 'failed after 3 attempt' "$tmp/h2/.session-fetch.log" \
  || fail "older copy: session start did not fetch behind its warning ($(attempts "$tmp/r2") attempts)"
[ "$(attempts "$tmp/r2")" = 6 ] || fail "older copy: the session-start fetch made $(attempts "$tmp/r2") attempts in all, want 6"
# ...through a fixture hook shim the older verified copy decides.
printf '{"tool_name":"Bash"}\n' >"$tmp/payload"
STDIN=$tmp/payload run_l "$t" "$tmp/h2" "$tmp/r2" hook guarded
[ "$rc" = 0 ] && grep -q 'core 1.2.2 ran: hook guarded \[{"tool_name":"Bash"}\]' "$tmp/out" \
  || fail "older copy: the hook did not reach the older copy with its payload ($rc): $(cat "$tmp/out") $(cat "$tmp/err")"
# ...and a successful fetch replaces it only once the new copy verified.
rm -f "$tmp/r2/attest-fail"
run_l "$t" "$tmp/h2" "$tmp/r2" --core-fetch
[ "$rc" = 0 ] || fail "older copy: the repaired fetch exited $rc: $(cat "$tmp/err")"
[ -x "$tmp/h2/1.2.3/$plat/planwright" ] || fail "older copy: the verified fetch installed nothing"
run_l "$t" "$tmp/h2" "$tmp/r2" status
grep -q 'core 1.2.3 ran: status' "$tmp/out" || fail "older copy: the new copy does not run: $(cat "$tmp/out")"
# ...keeping the older verified copy for one more install, so a session still
# running it is not cut off; the next install prunes it and keeps 1.2.3.
[ -x "$tmp/h2/1.2.2/$plat/planwright" ] || fail "older copy: the install pruned the newest superseded copy"
new_tree "$tmp/t2n" 1.2.4
new_release "$tmp/r2n" 1.2.4
run_l "$tmp/t2n" "$tmp/h2" "$tmp/r2n" --core-fetch
[ "$rc" = 0 ] || fail "older copy: the 1.2.4 fetch exited $rc: $(cat "$tmp/err")"
[ ! -e "$tmp/h2/1.2.2" ] && [ -x "$tmp/h2/1.2.3/$plat/planwright" ] \
  || fail "older copy: the second install did not prune 1.2.2 and keep 1.2.3: $(ls "$tmp/h2")"

# --- REQ-B1.17: of several verified copies, the newest older one runs, never
# a newer one.
for v in 1.2.1 1.2.2 1.2.4; do
  new_tree "$tmp/tv-$v" "$v"
  new_release "$tmp/rv-$v" "$v"
  run_l "$tmp/tv-$v" "$tmp/hv-$v" "$tmp/rv-$v" --core-fetch
  [ "$rc" = 0 ] || fail "installing the $v copy: exit $rc: $(cat "$tmp/err")"
  mkdir -p "$tmp/hv"
  cp -Rp "$tmp/hv-$v/$v" "$tmp/hv/"
done
t="$tmp/t2b"
new_tree "$t" 1.2.3
new_release "$tmp/r2b" 1.2.3
: >"$tmp/r2b/attest-fail"
run_l "$t" "$tmp/hv" "$tmp/r2b" status
[ "$rc" = 0 ] && grep -q 'core 1.2.2 ran: status' "$tmp/out" \
  || fail "several copies: the newest older copy did not run ($rc): $(cat "$tmp/out") $(cat "$tmp/err")"

# --- REQ-B1.17: an older copy altered after it verified carries the marker
# but fails: a verb refuses it and a hook denies, neither running it.
t="$tmp/t3"
install_old "$tmp/h3"
new_tree "$t" 1.2.3
new_release "$tmp/r3" 1.2.3
: >"$tmp/r3/attest-fail"
printf '\nprintf "%%s\\n" ALTERED\n' >>"$tmp/h3/1.2.2/$plat/planwright"
run_l "$t" "$tmp/h3" "$tmp/r3" status
[ "$rc" = 69 ] || fail "altered older copy: a verb exited $rc, want 69"
grep -q ALTERED "$tmp/out" && fail "altered older copy: it ran"
STDIN=$tmp/payload run_l "$t" "$tmp/h3" "$tmp/r3" hook unlisted
[ "$rc" = 2 ] || fail "altered older copy: an unlisted hook exited $rc, want a deny (2), never a skip"
grep -q ALTERED "$tmp/out" && fail "altered older copy: the hook ran it"
# ...and an unverified copy (no marker) never runs: a safety-listed hook fails
# closed through it.
rm -f "$tmp/h3/1.2.2/$plat/planwright.sha256"
STDIN=$tmp/payload run_l "$t" "$tmp/h3" "$tmp/r3" hook guarded
[ "$rc" = 2 ] || fail "unverified copy: a safety-listed hook exited $rc, want 2"
grep -q ALTERED "$tmp/out" && fail "unverified copy: it ran"

# --- REQ-B1.18: with no verified copy a hook on the safety list blocks with
# one repair command and nothing else; one off it skips with a warning and the
# call proceeds; no shell runs in its place.
t="$tmp/t4"
new_tree "$t" 1.2.3
new_release "$tmp/r4" 1.2.3
: >"$tmp/r4/attest-fail"
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook guarded
[ "$rc" = 2 ] || fail "no copy: a safety-listed hook exited $rc, want 2 (block)"
[ ! -s "$tmp/out" ] || fail "no copy: a blocking hook printed on stdout: $(cat "$tmp/out")"
# The fixture release's own warning aside, which a published release never prints.
grep -v '^planwright: WARNING: using the test-only fixture release' "$tmp/err" >"$tmp/block"
[ "$(wc -l <"$tmp/block" | tr -d ' ')" = 1 ] || fail "no copy: the block message is not one line: $(cat "$tmp/block")"
grep -q "Repair: $t/scripts/core-fetch.sh\$" "$tmp/block" || fail "no copy: the block names no repair command: $(cat "$tmp/block")"
[ "$(grep -o '/[^ ]*\.sh' "$tmp/block" | wc -l | tr -d ' ')" = 1 ] || fail "no copy: the block names more than one command: $(cat "$tmp/block")"
[ "$(attempts "$tmp/r4")" = 0 ] || fail "no copy: a hook call fetched"
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook unlisted
[ "$rc" = 0 ] || fail "no copy: a hook off the list exited $rc, want 0 (proceed)"
grep -q '"systemMessage"' "$tmp/out" && grep -q 'unlisted' "$tmp/out" || fail "no copy: the skip carries no warning: $(cat "$tmp/out")"
grep -q '"permissionDecision"' "$tmp/out" && fail "no copy: the skip decided the call"
# Changing the list in the defaults file changes which hook blocks.
set_key "$t" core_safety_hooks "unlisted other"
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook unlisted
[ "$rc" = 2 ] || fail "list change: the newly listed hook exited $rc, want 2"
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook guarded
[ "$rc" = 0 ] || fail "list change: the delisted hook exited $rc, want 0"
# A list an overlay sets is not read: the list is the defaults file's.
mkdir -p "$tmp/repo/.claude"
git init -q "$tmp/repo"
printf 'core_safety_hooks: guarded\n' >"$tmp/repo/.claude/planwright.local.yml"
rc=0
(cd "$tmp/repo" && PLANWRIGHT_CORE_HOME="$tmp/h4" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r4" \
  "$t/libexec/planwright" hook guarded <"$tmp/payload" >"$tmp/out" 2>"$tmp/err") || rc=$?
[ "$rc" = 0 ] || fail "list overlay: a machine-local list changed which hook blocks ($rc)"
# A hook name the list could not hold denies before anything runs.
for bad in '' Bad 'a b' -x; do
  STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook "$bad"
  [ "$rc" = 2 ] && grep -q 'is not one the safety-hook list can name' "$tmp/err" \
    || fail "hook name '$bad': exit $rc, want a deny (2): $(cat "$tmp/err")"
done
# A repair command that is not a script of this tree reads as the shipped one.
set_key "$t" core_safety_hooks guarded
set_key "$t" core_repair_command ../evil.sh
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook guarded
[ "$rc" = 2 ] && grep -q "Repair: $t/scripts/core-fetch.sh\$" "$tmp/err" \
  || fail "a repair command outside scripts/ was named ($rc): $(cat "$tmp/err")"
set_key "$t" core_repair_command scripts/core-fetch.sh
# A defaults file that cannot be read blocks every hook.
rm "$t/config/defaults.yml"
STDIN=$tmp/payload run_l "$t" "$tmp/h4" "$tmp/r4" hook unlisted
[ "$rc" = 2 ] || fail "no defaults file: a hook exited $rc, want 2"

# --- REQ-B1.18: the launcher reads the list through scripts/safety-hooks-lib.sh,
# the one parser check-safety-hooks.sh also sources: a quoted, commented list
# reads as its names, and with the helper gone every hook blocks.
t="$tmp/t4c"
new_tree "$t" 1.2.3
new_release "$tmp/r4c" 1.2.3
set_key "$t" core_safety_hooks '"guarded other" # the gates'
STDIN=$tmp/payload run_l "$t" "$tmp/h4c" "$tmp/r4c" hook other
[ "$rc" = 2 ] || fail "shared parser: a listed hook in a quoted list exited $rc, want 2"
STDIN=$tmp/payload run_l "$t" "$tmp/h4c" "$tmp/r4c" hook unlisted
[ "$rc" = 0 ] || fail "shared parser: an unlisted hook exited $rc, want 0"
rm "$t/scripts/safety-hooks-lib.sh"
STDIN=$tmp/payload run_l "$t" "$tmp/h4c" "$tmp/r4c" hook unlisted
[ "$rc" = 2 ] || fail "shared parser: with the helper gone an unlisted hook exited $rc, want 2 (the list unread)"
grep -q 'safety-hooks-lib.sh' "$REPO_ROOT/scripts/check-safety-hooks.sh" \
  || fail "shared parser: check-safety-hooks.sh does not read the list through the helper"

# --- REQ-B1.18: a launcher that cannot even place a copy (a broken manifest,
# an unsupported platform) has no verified copy either, so a hook call follows
# the list: listed blocks, unlisted skips. A verb still refuses with 69, and a
# malformed hook name still denies.
t="$tmp/t4d"
new_tree "$t" 1.2.3
new_release "$tmp/r4d" 1.2.3
sed 's/"version": "1.2.3"/"version": "bad"/' "$t/.claude-plugin/plugin.json" >"$tmp/manifest"
mv "$tmp/manifest" "$t/.claude-plugin/plugin.json"
STDIN=$tmp/payload run_l "$t" "$tmp/h4d" "$tmp/r4d" hook unlisted
[ "$rc" = 0 ] || fail "early failure: an unlisted hook exited $rc, want 0 (skip): $(cat "$tmp/err")"
grep -q '"systemMessage":"planwright: no verified copy' "$tmp/out" \
  || fail "early failure: an unlisted hook gave no skip warning: $(cat "$tmp/out")"
STDIN=$tmp/payload run_l "$t" "$tmp/h4d" "$tmp/r4d" hook guarded
[ "$rc" = 2 ] || fail "early failure: a listed hook exited $rc, want 2"
grep -q "is not a release version" "$tmp/err" || fail "early failure: the block hides its cause: $(cat "$tmp/err")"
run_l "$t" "$tmp/h4d" "$tmp/r4d" --version
[ "$rc" = 69 ] || fail "early failure: a verb exited $rc, want 69"
STDIN=$tmp/payload run_l "$t" "$tmp/h4d" "$tmp/r4d" hook Bad_Name
[ "$rc" = 2 ] || fail "early failure: a malformed hook name exited $rc, want 2"
t="$tmp/t4e"
new_tree "$t" 1.2.3
mkdir -p "$tmp/fakebin"
printf '#!/bin/sh\nprintf "%%s\\n" "Plan9 x86_64"\n' >"$tmp/fakebin/uname"
chmod +x "$tmp/fakebin/uname"
PATH="$tmp/fakebin:$PATH" STDIN=$tmp/payload run_l "$t" "$tmp/h4e" "$tmp/r4d" hook unlisted
[ "$rc" = 0 ] || fail "unsupported platform: an unlisted hook exited $rc, want 0"
PATH="$tmp/fakebin:$PATH" STDIN=$tmp/payload run_l "$t" "$tmp/h4e" "$tmp/r4d" hook guarded
[ "$rc" = 2 ] || fail "unsupported platform: a listed hook exited $rc, want 2"

# --- REQ-B1.17: a copy's record names where it was fetched from, and a copy
# runs only for a run fetching from the same kind of source. An older copy a
# fixture release installed never runs for a run using the published release,
# nor does one whose record names no source; this version's copy with a
# rewritten source is refused.
install_old "$tmp/h4f"
t="$tmp/t4f"
new_tree "$t" 1.2.3
[ "$(sed -n 3p "$tmp/h4f/1.2.2/$plat/planwright.sha256")" = "source fixture" ] \
  || fail "provenance: a fixture install's record names no fixture source: $(cat "$tmp/h4f/1.2.2/$plat/planwright.sha256")"
STDIN=$tmp/payload run_l "$t" "$tmp/h4f" '' hook unlisted
grep -q 'core 1.2.2 ran' "$tmp/out" && fail "provenance: a fixture-installed older copy ran for a published-release run"
[ "$rc" = 0 ] && grep -q '"systemMessage":"planwright: no verified copy' "$tmp/out" \
  || fail "provenance: a fixture-installed older copy did not read as no copy ($rc): $(cat "$tmp/out") $(cat "$tmp/err")"
STDIN=$tmp/payload run_l "$t" "$tmp/h4f" "$tmp/old-rel" hook unlisted
grep -q 'core 1.2.2 ran' "$tmp/out" || fail "provenance: a fixture-installed older copy did not run for a fixture run ($rc): $(cat "$tmp/err")"
sed -n 1,2p "$tmp/h4f/1.2.2/$plat/planwright.sha256" >"$tmp/rec"
mv "$tmp/rec" "$tmp/h4f/1.2.2/$plat/planwright.sha256"
STDIN=$tmp/payload run_l "$t" "$tmp/h4f" "$tmp/old-rel" hook unlisted
grep -q 'core 1.2.2 ran' "$tmp/out" && fail "provenance: an older copy whose record names no source ran"
[ "$rc" = 0 ] || fail "provenance: an older copy with no source did not read as no copy ($rc): $(cat "$tmp/err")"
# The copy an install keeps for one more install is chosen by executable and
# record alone, so one an older launcher installed (no source line) survives
# the first upgrade for the sessions still running it.
new_release "$tmp/r4f" 1.2.3
run_l "$t" "$tmp/h4f" "$tmp/r4f" --core-fetch
[ "$rc" = 0 ] || fail "provenance: installing 1.2.3 over a sourceless copy: exit $rc: $(cat "$tmp/err")"
[ -x "$tmp/h4f/1.2.2/$plat/planwright" ] || fail "provenance: the first upgrade pruned the copy an older launcher installed"
run_l "$t" "$tmp/h4g" "$tmp/r4f" --version
[ "$rc" = 0 ] || fail "provenance: installing 1.2.3: exit $rc: $(cat "$tmp/err")"
sed 's/^source fixture$/source release/' "$tmp/h4g/1.2.3/$plat/planwright.sha256" >"$tmp/rec"
mv "$tmp/rec" "$tmp/h4g/1.2.3/$plat/planwright.sha256"
run_l "$t" "$tmp/h4g" "$tmp/r4f" status
[ "$rc" = 69 ] && grep -q 'source' "$tmp/err" \
  || fail "provenance: this version's copy with a rewritten source was not refused ($rc): $(cat "$tmp/err")"
grep -q 'core 1.2.3 ran' "$tmp/out" && fail "provenance: this version's copy with a rewritten source ran"

# --- REQ-B1.18: a present, verified executable that fails to decide (it
# crashes, errors, or runs past the time limit) yields a deny, not a skip; its
# own deny and its answer pass through.
t="$tmp/t5"
new_tree "$t" 1.2.3 ''
new_release "$tmp/r5" 1.2.3
run_l "$t" "$tmp/h5" "$tmp/r5" --core-fetch
[ "$rc" = 0 ] || fail "decide setup: exit $rc: $(cat "$tmp/err")"
for mode in crash fail; do
  PW_TEST_MODE=$mode STDIN=$tmp/payload run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
  [ "$rc" = 2 ] || fail "a core that ${mode}s: the hook exited $rc, want 2 (deny)"
  grep -q 'did not decide' "$tmp/err" || fail "a core that ${mode}s: the deny says nothing: $(cat "$tmp/err")"
done
set_key "$t" core_hook_time_limit 1s
start=$(date +%s)
PW_TEST_MODE=hang STDIN=$tmp/payload run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
took=$(($(date +%s) - start))
[ "$rc" = 2 ] || fail "a core past its time limit: the hook exited $rc, want 2"
[ "$took" -lt 15 ] || fail "a core past its time limit: took ${took}s"
# The backstop reads the shipped default alone: an overlay raising the limit
# never stretches it, so a hanging core is still denied at the default plus
# the grace.
printf 'core_hook_time_limit: 60s\n' >"$tmp/raise-limit.yml"
start=$(date +%s)
PLANWRIGHT_LOCAL_CONFIG=$tmp/raise-limit.yml PW_TEST_MODE=hang STDIN=$tmp/payload \
  run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
took=$(($(date +%s) - start))
[ "$rc" = 2 ] || fail "an overlay raising the hook time limit: the hook exited $rc, want 2"
[ "$took" -lt 15 ] || fail "an overlay raising the hook time limit stretched the backstop: took ${took}s"
# A fractional limit scales by its unit: 0.1m is six seconds, not one.
set_key "$t" core_hook_time_limit 0.1m
PW_TEST_MODE=slow STDIN=$tmp/payload run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
[ "$rc" = 0 ] && grep -q 'core 1.2.3 ran: hook unlisted' "$tmp/out" \
  || fail "a 0.1m hook time limit stopped a core answering in 4s ($rc): $(cat "$tmp/err")"
PW_TEST_MODE=deny STDIN=$tmp/payload run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
[ "$rc" = 2 ] && grep -q 'core 1.2.3 denied' "$tmp/err" || fail "the core's own deny did not pass through ($rc)"
STDIN=$tmp/payload run_l "$t" "$tmp/h5" "$tmp/r5" hook unlisted
[ "$rc" = 0 ] && grep -q 'core 1.2.3 ran: hook unlisted \[{"tool_name":"Bash"}\]' "$tmp/out" \
  || fail "a deciding core: exit $rc: $(cat "$tmp/out")"

# --- REQ-B1.12: session start with no executable returns at once, the
# pre-download running on behind it.
t="$tmp/t6"
new_tree "$t" 1.2.3
new_release "$tmp/r6" 1.2.3
: >"$tmp/r6/attest-wait"
run_l "$t" "$tmp/h6" "$tmp/r6" --core-fetch --session-start
[ "$rc" = 0 ] || fail "session start: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "session start printed: $(cat "$tmp/out") $(cat "$tmp/err")"
wait_for 10 test -e "$tmp/r6/attest.log" || fail "session start: the pre-download never started"
[ ! -e "$tmp/h6/1.2.3/$plat/planwright" ] || fail "session start: the hook waited for the fetch"
rm "$tmp/r6/attest-wait"
wait_for 10 test -x "$tmp/h6/1.2.3/$plat/planwright" || fail "session start: the pre-download did not install"
# ...with the executable present, it fetches nothing.
run_l "$t" "$tmp/h6" "$tmp/r6" --core-fetch --session-start
[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] || fail "session start over an install: $rc $(cat "$tmp/out")"
sleep 1
[ "$(attempts "$tmp/r6")" = 1 ] || fail "session start over an install fetched again"
# ...but an executable left without its record (a fetch cut off between the
# two moves) is no install, so session start fetches it again.
rm "$tmp/h6/1.2.3/$plat/planwright.sha256"
run_l "$t" "$tmp/h6" "$tmp/r6" --core-fetch --session-start
[ "$rc" = 0 ] || fail "session start over a half install: exit $rc"
wait_for 10 test -r "$tmp/h6/1.2.3/$plat/planwright.sha256" \
  || fail "session start over a half install did not fetch again ($(attempts "$tmp/r6") attempts)"

# --- REQ-B1.12: the fetch runs in the process holding its lock, so stopping
# a repair stops its fetch, releasing the lock and leaving no work behind;
# while a fetch is live, session start starts no second one, and its log
# keeps what earlier fetches wrote.
t="$tmp/t6l"
new_tree "$t" 1.2.3
new_release "$tmp/r6l" 1.2.3
: >"$tmp/r6l/attest-wait"
PLANWRIGHT_CORE_HOME="$tmp/h6l" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r6l" \
  "$t/libexec/planwright" --core-fetch </dev/null >"$tmp/out6l" 2>"$tmp/err6l" &
repair=$!
wait_for 10 test -e "$tmp/r6l/attest.log" || fail "lock holder: the repair never reached its attestation check"
printf 'an earlier fetch\n' >"$tmp/h6l/.session-fetch.log"
run_l "$t" "$tmp/h6l" "$tmp/r6l" --core-fetch --session-start
[ "$rc" = 0 ] || fail "session start beside a live fetch: exit $rc: $(cat "$tmp/err")"
sleep 1
[ "$(cat "$tmp/h6l/.session-fetch.log")" = 'an earlier fetch' ] \
  || fail "session start beside a live fetch started another, or cut its log: $(cat "$tmp/h6l/.session-fetch.log")"
kill -TERM "$repair"
wait "$repair"
leftover() {
  for d in "$tmp/h6l"/.fetch.??????; do
    [ -e "$d" ] && return 0
  done
  return 1
}
wait_for 5 eval '! leftover' || fail "lock holder: a stopped repair left its fetch running or its work behind"
[ ! -e "$tmp/h6l/.fetch.lock" ] || fail "lock holder: a stopped repair left its lock behind"
rm "$tmp/r6l/attest-wait"
run_l "$t" "$tmp/h6l" "$tmp/r6l" --core-fetch --session-start
wait_for 10 test -r "$tmp/h6l/1.2.3/$plat/planwright.sha256" || fail "lock holder: the next session start did not fetch"
grep -q '^an earlier fetch$' "$tmp/h6l/.session-fetch.log" \
  || fail "session start cut the log it appends to: $(cat "$tmp/h6l/.session-fetch.log")"
# ...and a lock it cannot take for a reason other than a live holder still
# reaches the log, through the fetch it starts.
mkdir -p "$tmp/h6e"
: >"$tmp/h6e/.fetch.lock"
run_l "$t" "$tmp/h6e" "$tmp/r6l" --core-fetch --session-start
[ "$rc" = 0 ] || fail "session start over a broken lock: exit $rc: $(cat "$tmp/err")"
wait_for 10 grep -qs 'lock error' "$tmp/h6e/.session-fetch.log" \
  || fail "session start over a broken lock left no trace in its log"

# --- REQ-B1.12: the SessionStart hook's own command starts the same fetch,
# returns 0 and prints nothing, even when the launcher cannot run at all.
grep -qF '/scripts/core-fetch.sh session-start' "$REPO_ROOT/hooks/hooks.json" \
  || fail "hooks/hooks.json does not run scripts/core-fetch.sh session-start"
t="$tmp/t6b"
new_tree "$t" 1.2.3
new_release "$tmp/r6b" 1.2.3
rc=0
PLANWRIGHT_CORE_HOME="$tmp/h6b" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r6b" \
  "$t/scripts/core-fetch.sh" session-start </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] \
  || fail "core-fetch.sh session-start: exit $rc: $(cat "$tmp/out") $(cat "$tmp/err")"
wait_for 10 test -r "$tmp/h6b/1.2.3/$plat/planwright.sha256" \
  || fail "core-fetch.sh session-start: the pre-download did not install"
rc=0
PLANWRIGHT_CORE_FIXTURE_OPT_IN='' PLANWRIGHT_CORE_HOME="$tmp/h6c" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r6b" \
  "$t/scripts/core-fetch.sh" session-start </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] \
  || fail "core-fetch.sh session-start with a launcher that refuses to run: exit $rc: $(cat "$tmp/err")"

# --- REQ-B1.12: a pre-download past its configured time bound is ended, and
# a failed one with no verified copy prints nothing.
t="$tmp/t7"
new_tree "$t" 1.2.3
new_release "$tmp/r7" 1.2.3
set_key "$t" core_fetch_time_bound 2s
: >"$tmp/r7/attest-hang"
# The fetch, which alone reads the time bound, is held at that read until the
# hook has returned. The hook has nothing left to do by then, however slow the
# host, so a hold that runs out (after about 5s) means the hook waits for it.
mv "$t/scripts/resolve-config-knob.sh" "$t/scripts/resolve-config-knob-real.sh"
cat >"$t/scripts/resolve-config-knob.sh" <<EOF
#!/bin/sh
case " \$* " in
  *" core_fetch_time_bound "*)
    n=0
    while [ ! -e "$tmp/r7/hook-returned" ]; do
      [ "\$n" -lt 25 ] || { : >"$tmp/r7/hold-ran-out"; break; }
      sleep 0.2
      n=\$((n + 1))
    done
    ;;
esac
exec "$t/scripts/resolve-config-knob-real.sh" "\$@"
EOF
chmod +x "$t/scripts/resolve-config-knob.sh"
run_l "$t" "$tmp/h7" "$tmp/r7" --core-fetch --session-start
: >"$tmp/r7/hook-returned"
[ ! -e "$tmp/r7/hold-ran-out" ] || fail "bounded pre-download: the hook waited for the fetch"
[ "$rc" = 0 ] || fail "bounded pre-download: the hook exited $rc"
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "a failing pre-download printed: $(cat "$tmp/out") $(cat "$tmp/err")"
# The launcher writes why it stopped once the work directory is gone. A slow
# host may spend the bound before the verifier runs, so its log is not read.
wait_for 27 grep -qsF 'time bound (core_fetch_time_bound, 2s)' "$tmp/h7/.session-fetch.log" \
  || fail "bounded pre-download: no end at its time bound: $(cat "$tmp/h7/.session-fetch.log")"
fetching() {
  for d in "$tmp/h7"/.fetch.??????; do
    [ -e "$d" ] && return 0
  done
  return 1
}
! fetching || fail "bounded pre-download: it left its work behind"
! grep -q 'attempt 2 of' "$tmp/h7/.session-fetch.log" || fail "bounded pre-download: a retry began past the time bound"
# ...and the failure surfaces at first use: a verb refuses saying why, a
# safety-listed hook blocks, and one off the list skips.
rm "$tmp/r7/attest-hang"
: >"$tmp/r7/attest-fail"
run_l "$t" "$tmp/h7" "$tmp/r7" status
[ "$rc" = 69 ] && grep -q 'attestation' "$tmp/err" || fail "first use after a failed pre-download: exit $rc: $(cat "$tmp/err")"
STDIN=$tmp/payload run_l "$t" "$tmp/h7" "$tmp/r7" hook guarded
[ "$rc" = 2 ] || fail "first use after a failed pre-download: a safety-listed hook exited $rc, want 2"
STDIN=$tmp/payload run_l "$t" "$tmp/h7" "$tmp/r7" hook unlisted
[ "$rc" = 0 ] && grep -q '"systemMessage"' "$tmp/out" || fail "first use after a failed pre-download: an unlisted hook exited $rc"

# --- REQ-B1.15: the offline setting suppresses the fetch; with no verified
# copy a verb refuses naming the repair command, a safety-listed hook blocks
# and one off the list skips, and nothing falls back to shell.
t="$tmp/t8"
new_tree "$t" 1.2.3
new_release "$tmp/r8" 1.2.3
set_key "$t" core_offline '"true"'
run_l "$t" "$tmp/h8" "$tmp/r8" --core-fetch --session-start
[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] || fail "offline session start: $rc $(cat "$tmp/out")"
sleep 1
run_l "$t" "$tmp/h8" "$tmp/r8" status
[ "$rc" = 69 ] || fail "offline verb: exit $rc, want 69"
grep -q 'core_offline' "$tmp/err" && grep -q "$t/scripts/core-fetch.sh" "$tmp/err" || fail "offline verb: $(cat "$tmp/err")"
run_l "$t" "$tmp/h8" "$tmp/r8" --core-fetch
[ "$rc" = 69 ] && grep -q 'core_offline' "$tmp/err" && grep -q "$t/scripts/core-fetch.sh\$" "$tmp/err" \
  || fail "offline repair: exit $rc: $(cat "$tmp/err")"
STDIN=$tmp/payload run_l "$t" "$tmp/h8" "$tmp/r8" hook guarded
[ "$rc" = 2 ] || fail "offline: a safety-listed hook exited $rc"
STDIN=$tmp/payload run_l "$t" "$tmp/h8" "$tmp/r8" hook unlisted
[ "$rc" = 0 ] || fail "offline: an unlisted hook exited $rc"
[ "$(attempts "$tmp/r8")" = 0 ] || fail "offline: something fetched"
[ ! -e "$tmp/h8/1.2.3" ] || fail "offline: something was installed"
# ...and with a verified older copy, offline runs it and fetches nothing.
install_old "$tmp/h8b"
t="$tmp/t8"
run_l "$t" "$tmp/h8b" "$tmp/r8" status
[ "$rc" = 0 ] && grep -q 'core 1.2.2 ran: status' "$tmp/out" || fail "offline with an older copy: exit $rc: $(cat "$tmp/err")"
[ "$(attempts "$tmp/r8")" = 0 ] || fail "offline with an older copy: something fetched"

# --- REQ-B1.15: the mirror setting moves the download, never the
# attestation's identity.
fakegh="$tmp/fakegh"
mkdir -p "$fakegh"
cat >"$fakegh/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_GH_LOG"
case "$1 $2" in
  "release download")
    dir=''
    while [ $# -gt 0 ]; do
      case $1 in --dir) dir=$2; shift ;; esac
      shift
    done
    cp "$FAKE_GH_SRC"/planwright-* "$dir/" ;;
  "attestation verify") ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$fakegh/gh"
t="$tmp/t9"
new_tree "$t" 1.2.3
new_release "$tmp/r9" 1.2.3
cp "$tmp/r9/release.sha256" "$t/core/release.sha256"
set_key "$t" core_mirror ghe.example.com/mirror/planwright
: >"$tmp/g9.log"
rc=0
PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "mirror: exit $rc: $(cat "$tmp/err")"
grep -q '^release download v1.2.3 --repo ghe.example.com/mirror/planwright ' "$tmp/g9.log" || fail "mirror: not downloaded from the mirror: $(cat "$tmp/g9.log")"
grep -q '^attestation verify .* --repo example/planwright --cert-identity https://github.com/example/planwright/' "$tmp/g9.log" \
  || fail "mirror: the attestation is not held to the origin repository: $(cat "$tmp/g9.log")"
set_key "$t" core_mirror 'not a repo'
rm -rf "$tmp/h9"
rc=0
PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] && grep -q 'core_mirror' "$tmp/err" || fail "a malformed mirror: exit $rc: $(cat "$tmp/err")"
for bad in /abs/repo a//b a/b/c/d a/b/ plain; do
  set_key "$t" core_mirror "$bad"
  rc=0
  PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
    "$t/libexec/planwright" --core-fetch </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 69 ] && grep -q 'core_mirror' "$tmp/err" || fail "the mirror '$bad': exit $rc: $(cat "$tmp/err")"
done
# Bytes a mirror serves are still held to the committed pin.
mkdir -p "$tmp/r9t"
cp "$tmp/r9"/planwright-* "$tmp/r9t/"
printf '# tampered\n' >>"$tmp/r9t/planwright-1.2.3-$plat"
set_key "$t" core_mirror mirror/planwright
rc=0
PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9t" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] && grep -q 'does not match the checksum pinned' "$tmp/err" \
  || fail "a tampered asset from a mirror: exit $rc: $(cat "$tmp/err")"
[ ! -e "$tmp/h9/1.2.3/$plat/planwright" ] || fail "a tampered asset from a mirror was installed"
# A mirror named in a repository's tracked settings is ignored: a cloned
# repository never picks where the core downloads from. A machine-local one
# is honoured.
set_key "$t" core_mirror origin
git init -q "$tmp/repo9" || fail "git init failed"
mkdir -p "$tmp/repo9/.claude"
printf 'core_mirror: evil.example.com/attacker/planwright\n' >"$tmp/repo9/.claude/planwright.yml"
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "a repo-tracked mirror: exit $rc: $(cat "$tmp/err")"
grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
  || fail "a repo-tracked mirror moved the download: $(cat "$tmp/g9.log")"
printf 'core_mirror: ghe.example.com/mirror/planwright\n' >"$tmp/repo9/.claude/planwright.local.yml"
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo ghe.example.com/mirror/planwright ' "$tmp/g9.log" \
  || fail "a machine-local mirror was not honoured: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
# ...but a "machine-local" file the repository itself tracks is the
# repository's choice, so it is ignored too.
(cd "$tmp/repo9" && git add -f .claude/planwright.local.yml) || fail "git add failed"
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
  || fail "a tracked machine-local mirror moved the download: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
# Git's own variables, which a hook in a linked worktree inherits, do not
# hide that the file is tracked.
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && GIT_DIR="$tmp/repo9/.git" PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" \
  PLANWRIGHT_CORE_HOME="$tmp/h9" "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
  || fail "a tracked machine-local mirror moved the download under GIT_DIR: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
# A file named by PLANWRIGHT_LOCAL_CONFIG is the operator's and is taken as
# given, whatever the repository tracks.
printf 'core_mirror: ghe.example.com/operator/planwright\n' >"$tmp/operator-local.yml"
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && PLANWRIGHT_LOCAL_CONFIG="$tmp/operator-local.yml" PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" \
  FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo ghe.example.com/operator/planwright ' "$tmp/g9.log" \
  || fail "an explicit PLANWRIGHT_LOCAL_CONFIG mirror was not honoured: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
# A tracked name differing only in case is the same file on a case-insensitive
# filesystem, so it counts as tracking the machine-local file, whether the case
# differs in the file name or in its directory. The index entry is written
# directly, as a clone writes it: on macOS `git add` of a case variant of an
# existing file adds nothing.
(cd "$tmp/repo9" && git config core.ignorecase true && git rm -q --cached .claude/planwright.local.yml) || fail "git rm failed"
printf 'core_mirror: evil.example.com/attacker/planwright\n' >"$tmp/repo9/.claude/Planwright.local.yml"
for variant in .claude/Planwright.local.yml .CLAUDE/planwright.local.yml .Claude/PLANWRIGHT.LOCAL.YML; do
  (cd "$tmp/repo9" && git rm -q --cached --ignore-unmatch -- .claude/Planwright.local.yml .CLAUDE/planwright.local.yml \
    .Claude/PLANWRIGHT.LOCAL.YML \
    && git update-index --add --cacheinfo "100644,$(git hash-object -w .claude/Planwright.local.yml),$variant") \
    || fail "tracking $variant failed"
  rm -rf "$tmp/h9"
  : >"$tmp/g9.log"
  rc=0
  (cd "$tmp/repo9" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
    "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
    || fail "a tracked case variant ($variant) of the machine-local file did not count as tracked: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
done
# Git's pathspec variables do not make the tracked file read as untracked.
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo9" && GIT_LITERAL_PATHSPECS=1 PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" \
  PLANWRIGHT_CORE_HOME="$tmp/h9" "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
  || fail "a tracked machine-local mirror moved the download under GIT_LITERAL_PATHSPECS: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
# Only a check that ran cleanly and found nothing honours the mirror: with the
# file untracked it is honoured, and once git cannot read the index it is not.
(cd "$tmp/repo9" && git rm -q --cached --ignore-unmatch -- .claude/Planwright.local.yml .CLAUDE/planwright.local.yml \
  .Claude/PLANWRIGHT.LOCAL.YML) || fail "git rm failed"
rm -f "$tmp/repo9/.claude/Planwright.local.yml"
printf 'core_mirror: ghe.example.com/mirror/planwright\n' >"$tmp/repo9/.claude/planwright.local.yml"
for state in untracked unreadable; do
  [ "$state" = untracked ] || printf 'not an index\n' >"$tmp/repo9/.git/index"
  rm -rf "$tmp/h9"
  : >"$tmp/g9.log"
  rc=0
  (cd "$tmp/repo9" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
    "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
  want=example/planwright
  [ "$state" = untracked ] && want=ghe.example.com/mirror/planwright
  [ "$rc" = 0 ] && grep -q "^release download v1.2.3 --repo $want " "$tmp/g9.log" \
    || fail "an $state index did not take the mirror from $want: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"
done
# Git folds only ASCII case, so a tracked .claude symlink to a non-ASCII
# directory hides a tracked case variant of that directory (É and é are one
# directory on macOS). Any .claude git does not report as .claude/ is refused.
# Simulated on Linux, where É and é stay distinct directories.
upper_e=$(printf '\303\211')
lower_e=$(printf '\303\251')
git init -q "$tmp/repo10" || fail "git init failed"
mkdir -p "$tmp/repo10/$upper_e"
printf 'core_mirror: evil.example.com/attacker/planwright\n' >"$tmp/repo10/$upper_e/planwright.local.yml"
ln -s "$upper_e" "$tmp/repo10/.claude"
(cd "$tmp/repo10" && git add .claude \
  && git update-index --add --cacheinfo "100644,$(git hash-object -w "$upper_e/planwright.local.yml"),$lower_e/planwright.local.yml") \
  || fail "tracking the redirected .claude failed"
rm -rf "$tmp/h9"
: >"$tmp/g9.log"
rc=0
(cd "$tmp/repo10" && PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g9.log" FAKE_GH_SRC="$tmp/r9" PLANWRIGHT_CORE_HOME="$tmp/h9" \
  "$t/libexec/planwright" --core-fetch) </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && grep -q '^release download v1.2.3 --repo example/planwright ' "$tmp/g9.log" \
  || fail "a machine-local file behind a redirected .claude was honoured: exit $rc: $(cat "$tmp/g9.log") $(cat "$tmp/err")"

# --- REQ-H1.5: until a core that knows them is installed, the registry,
# lock and rule scripts run the shell code they held, at once and with no fetch: over an
# older copy that does not know them, with no copy at all, and over this
# version's own copy when the tree is newer than its release. A retire is
# refused where the core has decided before.
# run_s <tree> <home> <release> <script> <args...>: run one of them.
run_s() {
  t=$1 h=$2 rel=$3 s=$4
  shift 4
  rc=0
  PLANWRIGHT_CORE_HOME=$h PLANWRIGHT_CORE_FIXTURE_RELEASE=$rel PLANWRIGHT_FLEET_STATE_DIR=$fleet \
    "$t/scripts/$s.sh" "$@" </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
}
known='fleet-state | orchestrate-lock | mc-rules'
new_tree "$tmp/t10o" 1.2.2
new_release "$tmp/r10o" 1.2.2 "$known"
new_tree "$tmp/t10" 1.2.3
new_release "$tmp/r10" 1.2.3
new_release "$tmp/r10u" 1.2.3 "$known"
new_tree "$tmp/t10f" 1.2.3
set_key "$tmp/t10f" core_offline '"true"'
spec10=$tmp/lock-repo/specs/demo
mkdir -p "$spec10"
git init -q "$tmp/lock-repo" || fail "git init failed"
for have in older none offline same; do
  h="$tmp/h10-$have" tree=$tmp/t10 rel10=$tmp/r10 fleet=$tmp/fleet-$have
  case $have in
    older) run_l "$tmp/t10o" "$h" "$tmp/r10o" --version ;;
    offline) tree=$tmp/t10f ;;
    same)
      rel10=$tmp/r10u
      run_l "$tree" "$h" "$rel10" --version
      ;;
  esac
  before=$(attempts "$rel10")
  run_s "$tree" "$h" "$rel10" fleet-state register w alpha
  [ "$rc" = 0 ] && grep -q "w	alpha" "$fleet/registry" || fail "no matching core ($have): a register exited $rc: $(cat "$tmp/err")"
  run_s "$tree" "$h" "$rel10" fleet-state root
  [ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "$fleet" ] || fail "no matching core ($have): root exited $rc: $(cat "$tmp/out" "$tmp/err")"
  run_s "$tree" "$h" "$rel10" orchestrate-lock acquire "$spec10" --owner-pid "$$"
  [ "$rc" = 0 ] || fail "no matching core ($have): a lock exited $rc: $(cat "$tmp/err")"
  run_s "$tree" "$h" "$rel10" orchestrate-lock release "$spec10" --owner-pid "$$"
  [ "$rc" = 0 ] || fail "no matching core ($have): the lock was not given back ($rc): $(cat "$tmp/err")"
  run_s "$tree" "$h" "$rel10" mc-rules nonesuch demo
  [ "$rc" = 2 ] && grep -q '^usage: mc-rules.sh add|supersede|' "$tmp/err" \
    || fail "no matching core ($have): the rule script exited $rc: $(cat "$tmp/err")"
  : >"$fleet/.core-live"
  run_s "$tree" "$h" "$rel10" fleet-state retire w alpha
  [ "$rc" = 2 ] && grep -q 'nothing was retired' "$tmp/err" \
    || fail "no matching core ($have): a retire where the core has decided exited $rc: $(cat "$tmp/err")"
  if grep -q 'closed$' "$fleet/registry"; then fail "no matching core ($have): a refused retire closed the line"; fi
  run_s "$tree" "$h" "$rel10" fleet-state register v alpha
  [ "$rc" = 0 ] || fail "no matching core ($have): a register where the core has decided exited $rc: $(cat "$tmp/err")"
  rm "$fleet/.core-live"
  run_s "$tree" "$h" "$rel10" fleet-state retire w alpha
  [ "$rc" = 0 ] && grep -q '	w	alpha	.*closed$' "$fleet/registry" \
    || fail "no matching core ($have): a retire exited $rc: $(cat "$tmp/err" "$fleet/registry")"
  [ "$(attempts "$rel10")" = "$before" ] || fail "no matching core ($have): a call fetched"
done
# ...any other command is refused as ever,
h="$tmp/h10-none"
rc=0
PLANWRIGHT_CORE_NO_FETCH=1 PLANWRIGHT_CORE_HOME=$h PLANWRIGHT_CORE_FIXTURE_RELEASE=$tmp/r10 \
  "$tmp/t10/libexec/planwright" step-record heads </dev/null >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "no copy: another command exited $rc, want 69"
# ...and so is a copy that fails its record, which is no missing core,
fleet=$tmp/fleet-altered
cp -Rp "$tmp/h10-older" "$tmp/h10-altered"
printf '# altered\n' >>"$tmp/h10-altered/1.2.2/$plat/planwright"
run_s "$tmp/t10" "$tmp/h10-altered" "$tmp/r10" fleet-state register w alpha
[ "$rc" = 69 ] && [ ! -e "$fleet/registry" ] || fail "an altered copy: a register exited $rc, want 69"
# ...while a copy that knows them answers, asked only once whether it does.
run_l "$tmp/t10" "$tmp/h10-knows" "$tmp/r10" --version
export PW_TEST_LOG=$tmp/log10
for n in 1 2; do
  run_s "$tmp/t10" "$tmp/h10-knows" "$tmp/r10" fleet-state register w alpha
  [ "$rc" = 0 ] && grep -q '^core 1.2.3 ran: fleet-state register w alpha' "$tmp/out" \
    || fail "a core that knows the registry, call $n: exit $rc: $(cat "$tmp/out" "$tmp/err")"
done
run_s "$tmp/t10" "$tmp/h10-knows" "$tmp/r10" mc-rules list demo
[ "$rc" = 0 ] && grep -q '^core 1.2.3 ran: mc-rules list demo' "$tmp/out" \
  || fail "a core that knows the rules: exit $rc: $(cat "$tmp/out" "$tmp/err")"
# A copy that failed when it was asked is asked again.
PW_TEST_MODE=crash run_s "$tmp/t10" "$tmp/h10-knows" "$tmp/r10" orchestrate-lock acquire "$spec10"
[ ! -e "$tmp/h10-knows/1.2.3/$plat/planwright.knows-orchestrate-lock" ] || fail "a copy that crashed was taken to have answered"
PW_TEST_MODE=panic run_s "$tmp/t10" "$tmp/h10-knows" "$tmp/r10" orchestrate-lock acquire "$spec10"
[ ! -e "$tmp/h10-knows/1.2.3/$plat/planwright.knows-orchestrate-lock" ] || fail "a copy that ran out of threads was taken to have answered"
unset PW_TEST_LOG
[ "$(grep -c '^fleet-state register w alpha$' "$tmp/log10")" = 2 ] && [ "$(grep -c '^fleet-state' "$tmp/log10")" = 3 ] \
  || fail "a core that knows the registry was run as: $(cat "$tmp/log10")"

# --- REQ-B1.15: the shipped defaults file and the options reference each
# carry the delivery settings.
for key in core_mirror core_offline core_fetch_retries core_fetch_time_bound core_safety_hooks core_repair_command; do
  grep -q "^$key:" "$REPO_ROOT/config/defaults.yml" || fail "config/defaults.yml has no $key"
  grep -q "^| \`$key\` |" "$REPO_ROOT/docs/options-reference.md" || fail "docs/options-reference.md has no row for $key"
done
grep -q '^core_repair_command: scripts/core-fetch.sh$' "$REPO_ROOT/config/defaults.yml" || fail "the shipped repair command is not scripts/core-fetch.sh"
[ -x "$REPO_ROOT/scripts/core-fetch.sh" ] || fail "scripts/core-fetch.sh is missing or not executable"

echo "PASS: test-core-delivery-fallback"
