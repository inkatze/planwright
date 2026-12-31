#!/bin/bash
# Tests for scripts/fleet-remote.sh, the near-side SSH channel to a remote
# host's stream-json verbs. A fake `ssh` on PATH runs the remote command
# string under a chosen login shell with a sandbox HOME, so the quoting is
# exercised by each real shell present (sh always; bash, zsh, fish when
# installed), and a fake remote root records the argv and stdin each verb
# received. Plain bash 3.2, inline asserts.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../scripts/fleet-remote.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-remote-test.XXXXXX")" || {
  echo "FAIL: mktemp could not create a work dir" >&2
  exit 1
}
tmp=$(cd -P "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

failures=0
ok() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

bin="$tmp/bin"
rhome="$tmp/rhome"
rroot="$tmp/rroot"
mkdir -p "$bin" "$rhome/.config/planwright" "$rroot/scripts"

cat >"$bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_SSH_LOG"
while :; do
  case $1 in
    -T) shift ;;
    -o) shift 2 ;;
    *) break ;;
  esac
done
[ "$1" = down ] && exit 255
case ${FAKE_FAIL_RUN:-}:$2 in 1:exec*) exit 255 ;; esac
cd "$FAKE_REMOTE_HOME" || exit 255
if [ -n "${FAKE_DETACH:-}" ]; then
  # A remote host: its own session, sharing only the stdin and stdout pipes.
  exec 3<&0
  perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' env -i HOME="$FAKE_REMOTE_HOME" PATH="${FAKE_REMOTE_PATH:-$PATH}" "$FAKE_REMOTE_SHELL" -c "$2" <&3 3<&- &
  wait
  exit $?
fi
exec env -i HOME="$FAKE_REMOTE_HOME" PATH="${FAKE_REMOTE_PATH:-$PATH}" "$FAKE_REMOTE_SHELL" -c "$2"
EOF
chmod +x "$bin/ssh"

# The fake remote verbs print their argv, one bracketed word per line, then
# the file a --brief or --message-file named and whether it still exists.
for s in fleet-streamjson mission-control-launch; do
  cat >"$rroot/scripts/$s.sh" <<EOF
#!/bin/sh
# A bare call (the supervisor) or --help (the launcher) lists the verbs the
# fixture's remote offers, one usage line each, as the real scripts do.
if [ -f "$rroot/verbs-$s" ] && { [ \$# -eq 0 ] || [ "\$*" = --help ]; }; then
  while read -r v; do echo "usage: $s.sh \$v <arg>"; done <"$rroot/verbs-$s" >&2
  exit 2
fi
echo "$s"
f=''
prev=''
for a in "\$@"; do
  printf '[%s]\n' "\$a"
  case \$prev in --brief | --message-file) f=\$a ;; esac
  prev=\$a
done
if [ -n "\$f" ]; then echo "file:\$f"; cat "\$f"; fi
EOF
done

export FAKE_SSH_LOG="$tmp/ssh.log"
export FAKE_REMOTE_HOME="$rhome"
export FAKE_REMOTE_SHELL=/bin/sh
export PATH="$bin:$PATH"
# A launch, a stop and a retire keep a record in the fleet home, for the
# session that ran them: here neither is the caller's.
export PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet"
unset CLAUDE_PID

# The launching host: a HOME whose settings pass mission control's posture
# check, and nothing of the session running this suite.
nhome="$tmp/nhome"
mkdir -p "$nhome/.claude" "$tmp/nproj"
near_root=$(cd "$here/.." && pwd -P)
jq --arg r "$near_root" '(.. | objects | select(has("command")) | .command) |= gsub("\"\\$CLAUDE_PLUGIN_ROOT\""; $r)' \
  "$near_root/config/mission-control-settings.json" >"$tmp/posture-pass.json" || exit 1
cp "$tmp/posture-pass.json" "$nhome/.claude/settings.json"
script="$near_root/scripts/fleet-remote.sh"
# near_launch <brief text> <args...>: the launch verb from that host. Sets
# OUT, CODE and ERR.
near_launch() {
  nl_brief=$1
  shift
  OUT=$(cd "$tmp/nproj" && printf '%s' "$nl_brief" | env -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR \
    -u PLANWRIGHT_MC_TOKEN -u PLANWRIGHT_ROOT HOME="$nhome" /bin/sh "${NEAR_SCRIPT:-$script}" --host mac launch "$@" 2>"$tmp/err")
  CODE=$?
  ERR=$(cat "$tmp/err")
}

run() {
  OUT=$(/bin/sh "$script" "$@" 2>"$tmp/err")
  CODE=$?
  ERR=$(cat "$tmp/err")
}

# set_env_root <root>: a remote whose installed-plugin record names <root>,
# with an empty env file.
set_env_root() {
  mkdir -p "$rhome/.claude/plugins/cache/planwright/planwright/9.9.9/scripts"
  # shellcheck disable=SC2016 # the $1 belongs to the fake resolver
  printf '#!/bin/sh\n[ "$1" = --current ] && echo %s\n' "$1" \
    >"$rhome/.claude/plugins/cache/planwright/planwright/9.9.9/scripts/resolve-installed-roots.sh"
  : >"$rhome/.config/planwright/remote-env.sh"
}

# --- usage and refusals, none of which reaches ssh -----------------------------
: >"$FAKE_SSH_LOG"
run --help
assert_eq "--help exits 0" 0 "$CODE"
run status w1
assert_eq "a missing --host is a usage error" 2 "$CODE"
run --host -oProxyCommand=x status w1
assert_eq "an alias with a leading dash is refused" 2 "$CODE"
run --host 'a b' status w1
assert_eq "an alias with a space is refused" 2 "$CODE"
run --host mac status 'w;x'
assert_eq "a worker name outside the grammar is refused" 2 "$CODE"
run --host mac answer w1 'id;x' --allow
assert_eq "a request id outside the grammar is refused" 2 "$CODE"
run --host mac answer w1 r1 --deny --message 'a\b'
assert_eq "a backslash argument is refused" 2 "$CODE"
run --host mac answer w1 r1 --deny --message "$(printf 'a\nb')"
assert_eq "a newline argument is refused" 2 "$CODE"
run --host mac launch --brief /x --program p
assert_eq "launch refuses a caller --brief" 2 "$CODE"
for mc in '--kind mission-control' '--kind worker --kind mission-control' '--kind mission-control --kind worker'; do
  # shellcheck disable=SC2086 # the options and their values, split on purpose
  run --host mac launch --program p --scope s $mc
  assert_eq "launch refuses $mc" 2 "$CODE"
  case $ERR in
    *"never starts a mission control on another host"*) ok "the refusal of $mc says why" ;;
    *) fail "the refusal of $mc does not say why ($ERR)" ;;
  esac
done
: >"$FAKE_SSH_LOG"
run --host mac launch --kind worker --program --kind --reserved --program p --scope s
assert_eq "launch refuses an option in the place of a kind" 2 "$CODE"
if [ ! -s "$FAKE_SSH_LOG" ]; then ok "a launch whose kind reads as an option is not sent"; else fail "a launch whose kind reads as an option was sent"; fi
run --host mac --root /x root
assert_eq "no caller can choose the remote root" 2 "$CODE"
run --host mac frobnicate
assert_eq "an unknown verb is a usage error" 2 "$CODE"
run --host mac version extra
assert_eq "version takes no arguments" 2 "$CODE"
run --host mac capacity extra
assert_eq "capacity takes no arguments" 2 "$CODE"
run --host mac stop
assert_eq "stop needs a worker" 2 "$CODE"
run --host mac stop 'w;x'
assert_eq "stop refuses a worker name outside the grammar" 2 "$CODE"
run --host mac stop w1 --grace 'a;b'
assert_eq "stop refuses a non-numeric grace" 2 "$CODE"
run --host mac stop w1 --grace
assert_eq "stop refuses a grace with no value" 2 "$CODE"
run --host mac stop w1 --final
assert_eq "stop refuses an option it does not offer" 2 "$CODE"
run --host mac stop w1 --grace 5 extra
assert_eq "stop refuses trailing arguments" 2 "$CODE"
run --host mac retire mc-x-1 --force
assert_eq "retire refuses an option it does not offer" 2 "$CODE"
run --host mac retire mc-x-1 --force-parked extra
assert_eq "retire refuses trailing arguments" 2 "$CODE"
run --host mac retire --force-parked
assert_eq "retire needs a name before --force-parked" 2 "$CODE"
run --host -x version
assert_eq "version with a leading-dash alias is refused" 2 "$CODE"
run --host 'a\b' capacity
assert_eq "capacity with a backslash alias is refused" 2 "$CODE"
run --host "$(printf 'a\nb')" stop w1
assert_eq "stop with a control-character alias is refused" 2 "$CODE"
assert_eq "no refusal reached ssh" "" "$(cat "$FAKE_SSH_LOG")"

# --- root resolution -----------------------------------------------------------
set_env_root "$rroot"
run --host mac root
assert_eq "root comes from the remote's installed-plugin record" "$rroot" "$OUT"
if grep -q -- '-o BatchMode=yes .*-o ForwardAgent=no .*-o ClearAllForwardings=yes mac ' "$FAKE_SSH_LOG"; then
  ok "ssh runs in batch mode with forwarding off"
else
  fail "ssh runs in batch mode with forwarding off"
fi
run --host mac pending w.1 'x@y:z=1'
assert_eq "worker names in the supervisor's grammar are reachable" "$(printf 'fleet-streamjson\n[pending]\n[w.1]\n[x@y:z=1]')" "$OUT"

printf 'PLANWRIGHT_ROOT=%s\n' "$tmp/other" >"$rhome/.config/planwright/remote-env.sh"
run --host mac root
assert_eq "an env file's PLANWRIGHT_ROOT does not pick the root" "$rroot" "$OUT"

mkdir -p "$rhome/.claude/plugins/cache/planwright/planwright/0.0.1/scripts"
printf '#!/bin/sh\nexit 0\n' >"$rhome/.claude/plugins/cache/planwright/planwright/0.0.1/scripts/resolve-installed-roots.sh"
run --host mac root
assert_eq "root resolution moves past a resolver that prints nothing" "$rroot" "$OUT"
rm -rf "$rhome/.claude"
run --host mac root
assert_eq "no remote root exits 3" 3 "$CODE"
case $ERR in *"no planwright root"*) ok "no remote root names the fix" ;; *) fail "no remote root names the fix ($ERR)" ;; esac

run --host down root
assert_eq "an unreachable host passes ssh's 255 through" 255 "$CODE"

# --- verbs, under every shell present as the remote login shell -----------------
set_env_root "$rroot"
mkdir -p "$rroot/.claude-plugin"
printf '{\n  "name": "planwright",\n  "version": "9.9.9",\n  "description": "x"\n}\n' >"$rroot/.claude-plugin/plugin.json"
printf 'launch\nanswer\nsteer\nrecover\nstop\nstatus\npending\n' >"$rroot/verbs-fleet-streamjson"
printf 'launch\nname\nretire\nlist\n' >"$rroot/verbs-mission-control-launch"
hostile="it's \$(touch $tmp/pwned) \`touch $tmp/pwned\`; & | > \"q\" * ~"
for sh in /bin/sh bash zsh fish; do
  shpath=$(command -v "$sh" 2>/dev/null) || {
    echo "skip: $sh not installed"
    continue
  }
  FAKE_REMOTE_SHELL=$shpath
  export FAKE_REMOTE_SHELL

  run --host mac pending w1 w-2
  assert_eq "[$sh] pending forwards its workers" "$(printf 'fleet-streamjson\n[pending]\n[w1]\n[w-2]')" "$OUT"

  run --host mac answer w1 r-1 --deny --message "$hostile"
  assert_eq "[$sh] a hostile deny message arrives verbatim" \
    "$(printf 'fleet-streamjson\n[answer]\n[w1]\n[r-1]\n[--deny]\n[--message]\n[%s]' "$hostile")" "$OUT"
  if [ -e "$tmp/pwned" ]; then fail "[$sh] the hostile message executed"; else ok "[$sh] the hostile message never executed"; fi

  run --host mac status w1
  assert_eq "[$sh] status forwards" "$(printf 'fleet-streamjson\n[status]\n[w1]')" "$OUT"

  run --host mac retire mc-x-1
  assert_eq "[$sh] retire goes to the launcher" "$(printf 'mission-control-launch\n[retire]\n[mc-x-1]')" "$OUT"
  run --host mac retire mc-x-1 --force-parked
  assert_eq "[$sh] retire forwards --force-parked" "$(printf 'mission-control-launch\n[retire]\n[mc-x-1]\n[--force-parked]')" "$OUT"

  run --host mac stop w1
  assert_eq "[$sh] stop forwards to the supervisor" "$(printf 'fleet-streamjson\n[stop]\n[w1]')" "$OUT"
  run --host mac stop w.1 --grace 5
  assert_eq "[$sh] stop forwards its grace" "$(printf 'fleet-streamjson\n[stop]\n[w.1]\n[--grace]\n[5]')" "$OUT"

  run --host mac version
  assert_eq "[$sh] version reports the remote version and the verbs it offers" \
    "$(printf 'version 9.9.9\nverbs answer launch pending retire status steer stop')" "$OUT"

  run --host mac capacity
  assert_eq "[$sh] capacity exits 0" 0 "$CODE"
  case $OUT in
    "load="*" cores="*" mem_free_mb="*" idle_secs="*) ok "[$sh] capacity prints one key=value line" ;;
    *) fail "[$sh] capacity prints one key=value line ($OUT)" ;;
  esac

  OUT=$(printf 'line one\n%s\n' "$hostile" | /bin/sh "$script" --host mac steer w1 2>"$tmp/err")
  CODE=$?
  f=$(printf '%s\n' "$OUT" | sed -n 's/^file://p')
  assert_eq "[$sh] steer sends stdin as the message file" \
    "$(printf 'fleet-streamjson\n[steer]\n[w1]\n[--message-file]\n[%s]\nfile:%s\nline one\n%s' "$f" "$f" "$hostile")" "$OUT"
  if [ -n "$f" ] && [ ! -e "$f" ]; then ok "[$sh] steer removes its temp file"; else fail "[$sh] steer removes its temp file ($f)"; fi

  near_launch 'brief body' --program p --kind worker --scope 's:a b'
  f=$(printf '%s\n' "$OUT" | sed -n 's/^file://p')
  assert_eq "[$sh] launch sends stdin as the brief" \
    "$(printf 'mission-control-launch\n[launch]\n[--program]\n[p]\n[--kind]\n[worker]\n[--scope]\n[s:a b]\n[--from-remote]\n[--brief]\n[%s]\nfile:%s\nbrief body' "$f" "$f")" "$OUT"

  OUT=$(/bin/sh "$script" --host mac steer w1 </dev/null 2>"$tmp/err")
  CODE=$?
  assert_eq "[$sh] steer with empty stdin is refused remotely" 2 "$CODE"
done

# --- launch: this host's own posture check, before anything is sent -------------
FAKE_REMOTE_SHELL=/bin/sh
export FAKE_REMOTE_SHELL
# unsent <label> <needle>: refused with exit 4 saying why, ssh never called.
unsent() {
  case $CODE:$ERR in
    4:*"$2"*) ok "$1" ;;
    *) fail "$1: expected exit 4 saying '$2', got $CODE: $ERR" ;;
  esac
  if [ ! -s "$FAKE_SSH_LOG" ]; then ok "$1: nothing was sent"; else fail "$1: ssh was called: $(cat "$FAKE_SSH_LOG")"; fi
}
printf '{}\n' >"$nhome/.claude/settings.json"
for k in worker reviewer ad-hoc; do
  : >"$FAKE_SSH_LOG"
  near_launch 'brief' --program p --kind "$k" --scope s
  unsent "a $k launch from a session whose posture fails" "posture check failed: the shipped deny floor is not in force"
done
near_launch 'brief' --program p --kind orchestrator --scope s
case $CODE:$OUT in
  0:*'[--from-remote]'*) fail "another kind was sent as a worker launch: $OUT" ;;
  0:*) ok "another kind goes to the remote's own check, as before" ;;
  *) fail "an orchestrator launch exited $CODE: $ERR" ;;
esac
cp "$tmp/posture-pass.json" "$nhome/.claude/settings.json"
cp -R "$near_root/scripts" "$tmp/nscripts"
printf '#!/bin/bash\necho "mc-posture: jq is required" >&2\nexit 2\n' >"$tmp/nscripts/mc-posture.sh"
: >"$FAKE_SSH_LOG"
NEAR_SCRIPT="$tmp/nscripts/fleet-remote.sh" near_launch 'brief' --program p --kind worker --scope s
unsent "a worker launch whose posture check did not run" "posture check did not run: mc-posture: jq is required"
rm -f "$tmp/nscripts/mission-control-launch.sh"
: >"$FAKE_SSH_LOG"
NEAR_SCRIPT="$tmp/nscripts/fleet-remote.sh" near_launch 'brief' --program p --kind worker --scope s
unsent "a launch whose kind cannot be looked up" "cannot list the session kinds"
rm -rf "$tmp/nscripts"

# --- version: what an older or partial remote reports ---------------------------
FAKE_REMOTE_SHELL=/bin/sh
export FAKE_REMOTE_SHELL
printf 'launch\nanswer\nsteer\nstatus\npending\n' >"$rroot/verbs-fleet-streamjson"
run --host mac version
assert_eq "version omits a verb the remote supervisor lacks" "$(printf 'version 9.9.9\nverbs answer launch pending retire status steer')" "$OUT"
printf 'launch\nname\nlist\n' >"$rroot/verbs-mission-control-launch"
run --host mac version
assert_eq "version omits a verb the remote launcher lacks" "$(printf 'version 9.9.9\nverbs answer launch pending status steer')" "$OUT"
rm -f "$rroot/verbs-fleet-streamjson" "$rroot/verbs-mission-control-launch" "$rroot/.claude-plugin/plugin.json"
run --host mac version
assert_eq "version exits 0 for a remote it cannot read" 0 "$CODE"
assert_eq "an unreadable version and verb list are named, not guessed" "$(printf 'version unavailable\nverbs none')" "$OUT"
rm -rf "$rhome/.claude" "$rhome/.config/planwright/remote-env.sh"
run --host mac version
assert_eq "version with no remote root exits 3" 3 "$CODE"
set_env_root "$rroot"

# --- capacity: macOS and Linux remotes; what a platform cannot report is named ---
fld() { printf '%s\n' "$OUT" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
mac="$tmp/os-mac"
lin="$tmp/os-linux"
mkdir -p "$mac" "$lin"
printf '#!/bin/sh\necho Darwin\n' >"$mac/uname"
printf '#!/bin/sh\necho Linux\n' >"$lin/uname"
cat >"$mac/sysctl" <<'EOF'
#!/bin/sh
case $* in
  '-n vm.loadavg') echo '{ 2.50 2.00 1.80 }' ;;
  '-n hw.ncpu') echo 8 ;;
  *) exit 1 ;;
esac
EOF
cat >"$mac/vm_stat" <<'EOF'
#!/bin/sh
cat <<'OUT'
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               4096.
Pages active:                            50000.
Pages inactive:                           8192.
Pages speculative:                        4096.
Pages wired down:                        20000.
OUT
EOF
cat >"$mac/ioreg" <<'EOF'
#!/bin/sh
cat <<'OUT'
+-o IOHIDSystem  <class IOHIDSystem, id 0x1, registered, matched, active>
    {
      "HIDIdleTime" = 42000000000
    }
OUT
EOF
chmod +x "$mac"/* "$lin/uname"
FAKE_REMOTE_PATH="$mac:$PATH"
export FAKE_REMOTE_PATH
run --host mac capacity
assert_eq "a macOS remote's capacity parses" "load=2.50 cores=8 mem_free_mb=256 idle_secs=42" "$OUT"
assert_eq "capacity writes nothing to stderr" "" "$ERR"

printf '#!/bin/sh\ncat <<'"'"'OUT'"'"'\n    "HIDIdleTime" = 0\nOUT\n' >"$mac/ioreg"
run --host mac capacity
assert_eq "an idle time of zero is a reading, reported as zero" 0 "$(fld idle_secs)"

# Every probe failing: each field is named unavailable, never zero.
printf '#!/bin/sh\ncase $* in "-n hw.ncpu") echo 8 ;; *) exit 1 ;; esac\n' >"$mac/sysctl"
printf '#!/bin/sh\nexit 1\n' >"$mac/vm_stat"
printf '#!/bin/sh\nexit 1\n' >"$mac/ioreg"
run --host mac capacity
assert_eq "a macOS remote that reports nothing prints unavailable, not zero" \
  "load=unavailable cores=8 mem_free_mb=unavailable idle_secs=unavailable" "$OUT"
assert_eq "capacity still exits 0 when fields are unavailable" 0 "$CODE"

# Unparseable probe output is unavailable too.
printf '#!/bin/sh\necho garbage\n' >"$mac/vm_stat"
printf '#!/bin/sh\necho garbage\n' >"$mac/ioreg"
run --host mac capacity
assert_eq "unparseable memory and idle output is unavailable" "unavailable unavailable" "$(fld mem_free_mb) $(fld idle_secs)"

FAKE_REMOTE_PATH="$lin:$PATH"
export FAKE_REMOTE_PATH
run --host mac capacity
assert_eq "a Linux remote's capacity exits 0" 0 "$CODE"
assert_eq "a Linux remote reports no input idle time" unavailable "$(fld idle_secs)"
for f in load cores mem_free_mb; do
  v=$(fld $f)
  case $f:$v in
    *:unavailable)
      if [ -r /proc/meminfo ]; then fail "Linux $f is unavailable on a host with /proc"; else ok "Linux $f unavailable only where /proc is"; fi
      ;;
    *:'' | *:*[!0-9.]*) fail "Linux $f is a number ($v)" ;;
    *) ok "Linux $f is a number" ;;
  esac
done
unset FAKE_REMOTE_PATH

# --- compute: ship HEAD, run one command, stream back, clean up ---------------
FAKE_REMOTE_SHELL=/bin/sh
export FAKE_REMOTE_SHELL
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
# A fake mise that reports what it was asked to run and where.
# shellcheck disable=SC2016 # expanded by the fake at run time
printf '#!/bin/sh\necho "mise $* in $(pwd -P) PLANWRIGHT_ROOT=${PLANWRIGHT_ROOT:-}"\n' >"$bin/mise"
chmod +x "$bin/mise"
lrepo="$tmp/lrepo"
mkdir -p "$lrepo/tests"
git -C "$lrepo" init -q
git -C "$lrepo" remote add origin https://example.invalid/acct/proj.git
# shellcheck disable=SC2016 # expanded by the suite at run time
printf 'echo "suite ran in $(pwd -P)"\necho "tmp=$TMPDIR"\nexit 0\n' >"$lrepo/tests/test-ok.sh"
printf 'exit 3\n' >"$lrepo/tests/test-fail.sh"
printf 'sleep 60\n' >"$lrepo/tests/test-slow.sh"
printf 'trap "exit 0" TERM\nsleep 60 &\nwait\n' >"$lrepo/tests/test-trap.sh"
git -C "$lrepo" add tests
git -C "$lrepo" commit -q -m one
mkdir -p "$rhome/dev"
git clone -q "$lrepo" "$rhome/dev/proj"
printf 'echo "second commit"\n' >"$lrepo/tests/test-new.sh"
git -C "$lrepo" add tests
git -C "$lrepo" commit -q -m two
head_sha=$(git -C "$lrepo" rev-parse HEAD)

: >"$FAKE_SSH_LOG"
run --host mac compute --worktree "$lrepo" --test ../etc/passwd
assert_eq "compute refuses a test path outside tests/" 2 "$CODE"
run --host mac compute --worktree "$lrepo" --task 'a;b'
assert_eq "compute refuses a task name outside the grammar" 2 "$CODE"
run --host mac compute --worktree "$lrepo"
assert_eq "compute needs a command kind" 2 "$CODE"
run --host mac compute --worktree rel --check
assert_eq "compute refuses a relative worktree" 2 "$CODE"
run --host mac compute --worktree "$lrepo" --check --test tests/test-ok.sh
assert_eq "compute takes one command kind" 2 "$CODE"
run --host mac compute --worktree "$lrepo" --check --timeout 0
assert_eq "compute refuses a zero timeout" 2 "$CODE"
assert_eq "no compute refusal reached ssh" "" "$(cat "$FAKE_SSH_LOG")"

run --host mac compute --worktree "$lrepo" --test tests/test-new.sh
assert_eq "compute runs a file only the shipped commit has" 0 "$CODE"
case $OUT in *"second commit"*) ok "compute streams the command's output" ;; *) fail "compute streams the command's output ($OUT)" ;; esac
case $ERR in *"exit 0 after"*) ok "compute reports exit and duration" ;; *) fail "compute reports exit and duration ($ERR)" ;; esac
case $ERR in *"$head_sha"*) ok "compute names the commit it ran" ;; *) fail "compute names the commit it ran" ;; esac
case $ERR in *Done* | *Killed* | *Terminated*) fail "compute leaks job-control notices ($ERR)" ;; *) ok "compute leaks no job-control notices" ;; esac

run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
case $OUT in *"suite ran in $rhome/dev/.planwright-compute/run."*"/wt"*) ok "compute runs in a scratch worktree" ;; *) fail "compute runs in a scratch worktree ($OUT)" ;; esac
case $OUT in *"tmp=$rhome/dev/.planwright-compute/run."*"/tmp"*) ok "compute gives the run its own TMPDIR" ;; *) fail "compute gives the run its own TMPDIR ($OUT)" ;; esac

run --host mac compute --worktree "$lrepo" --test tests/test-fail.sh
assert_eq "compute passes the command's exit status through" 3 "$CODE"

# A repository whose scripts run a core it builds: one suite run alone gets the
# core staged from the shipped commit, as the whole-suite runner stages it.
crepo="$tmp/crepo"
cp -R "$lrepo" "$crepo"
mkdir -p "$crepo/scripts"
# shellcheck disable=SC2016 # expanded by the stub at run time
printf '#!/bin/sh\nmkdir -p "$1" && echo staged >"$1/release.sha256"\n' >"$crepo/scripts/stage-core-release.sh"
# shellcheck disable=SC2016 # expanded by the suite at run time
printf 'cat "$PLANWRIGHT_TEST_CORE_RELEASE/release.sha256"\n[ -d "$PLANWRIGHT_TEST_CORE_HOME" ] && echo "core home"\n[ "$PLANWRIGHT_CORE_FIXTURE_RELEASE" = "$PLANWRIGHT_TEST_CORE_RELEASE" ] && echo armed\n' >"$crepo/tests/test-core.sh"
git -C "$crepo" add scripts tests
git -C "$crepo" commit -q -m core
run --host mac compute --worktree "$crepo" --test tests/test-core.sh
assert_eq "compute stages the commit's core for a single suite" "0 staged core home armed" "$CODE $(printf '%s' "$OUT" | tr '\n' ' ' | sed 's/ $//')"
printf '#!/bin/sh\necho "no compiler here" >&2\nexit 1\n' >"$crepo/scripts/stage-core-release.sh"
git -C "$crepo" commit -q -am broken
run --host mac compute --worktree "$crepo" --test tests/test-core.sh
assert_eq "a core that does not build is a setup failure" 3 "$CODE"
case $ERR in *"no compiler here"*) ok "a core that does not build says why" ;; *) fail "a core that does not build says why ($ERR)" ;; esac

started=$(date +%s)
run --host mac compute --worktree "$lrepo" --test tests/test-slow.sh --timeout 1
assert_eq "compute stops a run at its timeout" 143 "$CODE"
if [ $(($(date +%s) - started)) -lt 30 ]; then ok "the timeout fires well before the command ends"; else fail "the timeout fires well before the command ends"; fi

assert_eq "compute leaves no scratch run behind" "" "$(ls -A "$rhome/dev/.planwright-compute")"
assert_eq "compute leaves no extra remote worktree" 1 "$(git -C "$rhome/dev/proj" worktree list | wc -l | tr -d ' ')"
assert_eq "compute removes its hidden ref" "" "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute)"

run --host mac compute --worktree "$lrepo" --test tests/test-slow.sh --timeout 1
case $ERR in *"timeout after 1s"*) ok "compute says the timeout stopped the run" ;; *) fail "compute says the timeout stopped the run ($ERR)" ;; esac

run --host mac compute --worktree "$lrepo" --test tests/test-trap.sh --timeout 1
assert_eq "a command that exits 0 on TERM still reads as timed out" 143 "$CODE"

run --host mac compute --worktree "$lrepo" --task lint:md
assert_eq "compute --task runs mise with the task" 0 "$CODE"
case $OUT in *"mise run lint:md in"*"/wt PLANWRIGHT_ROOT="*) ok "compute --task runs in the scratch worktree without PLANWRIGHT_ROOT" ;; *) fail "compute --task runs in the scratch worktree without PLANWRIGHT_ROOT ($OUT)" ;; esac
run --host mac compute --worktree "$lrepo" --check
case $OUT in *"mise run check in"*) ok "compute --check runs the full check" ;; *) fail "compute --check runs the full check ($OUT)" ;; esac

run --host mac compute --worktree "$lrepo" --test tests/test-absent.sh
assert_eq "a test file missing at the commit is a setup failure" 3 "$CODE"

run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh --timeout 00
assert_eq "an all-zero timeout is refused" 2 "$CODE"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh --timeout 86401
assert_eq "a timeout over a day is refused" 2 "$CODE"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh --timeout 0030
assert_eq "a zero-padded timeout is read as its number" 0 "$CODE"

printf 'false\n' >"$rhome/.config/planwright/remote-env.sh"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "a failing remote env file is a setup failure" 3 "$CODE"
assert_eq "a setup failure still removes the shipped ref" "" "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute)"
set_env_root "$rroot"

assert_eq "compute leaves no scratch run behind" "" "$(ls -A "$rhome/dev/.planwright-compute")"
assert_eq "compute leaves no extra remote worktree" 1 "$(git -C "$rhome/dev/proj" worktree list | wc -l | tr -d ' ')"
assert_eq "compute removes its hidden ref" "" "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute)"

printf 'echo "dirty edit shipped"\n' >"$lrepo/tests/test-ok.sh"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
case $ERR in *"uncommitted changes are not shipped"*) ok "compute warns that uncommitted changes stay behind" ;; *) fail "compute warns that uncommitted changes stay behind" ;; esac
case $OUT in *"dirty edit shipped"*) fail "compute shipped an uncommitted edit" ;; *"suite ran in"*) ok "compute runs the committed file, not the edit" ;; *) fail "compute runs the committed file, not the edit ($OUT)" ;; esac
git -C "$lrepo" checkout -q -- tests/test-ok.sh

mkdir -p "$lrepo/.git/hooks-planted"
printf '#!/bin/sh\ntouch %s/hook-ran\n' "$tmp" >"$lrepo/.git/hooks-planted/pre-push"
chmod +x "$lrepo/.git/hooks-planted/pre-push"
git -C "$lrepo" config core.hooksPath .git/hooks-planted
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
if [ -e "$tmp/hook-ran" ]; then fail "compute ran the worktree's own push hook on this host"; else ok "compute never runs the worktree's hooks on this host"; fi
git -C "$lrepo" config --unset core.hooksPath

git -C "$lrepo" config protocol.ext.allow always
git -C "$lrepo" config url."ext::touch $tmp/ext-ran ".pushInsteadOf mac:
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
if [ -e "$tmp/ext-ran" ]; then fail "compute let the worktree's config pick a command transport"; else ok "compute pushes over ssh only, whatever the worktree's config says"; fi
git -C "$lrepo" config --unset protocol.ext.allow
git -C "$lrepo" config --remove-section "url.ext::touch $tmp/ext-ran "

printf 'ref=bogus\nrun=/nonexistent\ncleanup() { :; }\n' >"$rhome/.config/planwright/remote-env.sh"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "an env file reusing common names still runs compute" 0 "$CODE"
assert_eq "an env file reusing common names cannot stop the ref cleanup" "" "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute)"
assert_eq "an env file reusing common names cannot stop the run cleanup" "" "$(ls -A "$rhome/dev/.planwright-compute")"
set_env_root "$rroot"

other="$tmp/other-repo"
git init -q "$other"
git -C "$other" commit -q --allow-empty -m other
run_env() {
  OUT=$(env "$@" /bin/sh "$script" --host mac compute --worktree "$lrepo" --test tests/test-new.sh 2>"$tmp/err")
  CODE=$?
  ERR=$(cat "$tmp/err")
}
run_env GIT_DIR="$other/.git"
assert_eq "an inherited GIT_DIR does not break compute" 0 "$CODE"
case $ERR in *"$head_sha"*) ok "an inherited GIT_DIR does not change what compute ships" ;; *) fail "an inherited GIT_DIR does not change what compute ships ($ERR)" ;; esac

: >"$lrepo/untracked-scratch"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
case $ERR in *"uncommitted changes are not shipped"*) ok "an untracked file draws the warning too" ;; *) fail "an untracked file draws the warning too" ;; esac
rm -f "$lrepo/untracked-scratch"

# A remote whose PATH holds what compute needs except mise.
minbin="$tmp/minbin"
mkdir -p "$minbin"
for t in git git-receive-pack perl mkdir mktemp rm cat date sed env tr wc; do
  p=$(command -v "$t") && ln -s "$p" "$minbin/$t"
done
FAKE_REMOTE_PATH=$minbin
export FAKE_REMOTE_PATH
run --host mac compute --worktree "$lrepo" --task lint:md
assert_eq "compute --task without mise is a setup failure" 3 "$CODE"
case $ERR in *"needs mise"*) ok "a missing mise is named" ;; *) fail "a missing mise is named ($ERR)" ;; esac
unset FAKE_REMOTE_PATH

run_env FAKE_FAIL_RUN=1
assert_eq "a connection that fails after the push reports SSH's failure" 255 "$CODE"
assert_eq "a dropped connection leaves its ref for the sweep" 1 "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute | wc -l | tr -d ' ')"
for r in $(git -C "$rhome/dev/proj" for-each-ref --format='%(refname)' refs/planwright-compute); do
  git -C "$rhome/dev/proj" update-ref -d "$r"
done
mkdir -p "$rhome/dev/.planwright-compute/run.stale"
git -C "$rhome/dev/proj" worktree add -q --detach "$rhome/dev/.planwright-compute/run.stale/wt" "$head_sha"
mkdir -p "$rhome/dev/.planwright-compute/run.young"
touch -t 202001010000 "$rhome/dev/.planwright-compute/run.stale"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
if [ -e "$rhome/dev/.planwright-compute/run.stale" ]; then fail "the next run removes a killed run's scratch worktree"; else ok "the next run removes a killed run's scratch worktree"; fi
assert_eq "the removed scratch worktree leaves no worktree entry" 1 "$(git -C "$rhome/dev/proj" worktree list | wc -l | tr -d ' ')"
if [ -d "$rhome/dev/.planwright-compute/run.young" ]; then ok "a recent run directory is kept"; else fail "a recent run directory is kept"; fi
rm -rf "$rhome/dev/.planwright-compute/run.young"
git -C "$rhome/dev/proj" update-ref "refs/planwright-compute/$head_sha-1-1000" "$head_sha"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "the next run deletes refs a dropped connection left behind" "" "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute)"
git -C "$rhome/dev/proj" update-ref "refs/planwright-compute/$head_sha-1-$(date +%s)" "$head_sha"
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "a run never deletes a ref young enough to be another run's" 1 "$(git -C "$rhome/dev/proj" for-each-ref refs/planwright-compute | wc -l | tr -d ' ')"
for r in $(git -C "$rhome/dev/proj" for-each-ref --format='%(refname)' refs/planwright-compute); do
  git -C "$rhome/dev/proj" update-ref -d "$r"
done

# --- compute defaults: worktree, HEAD, budget, parallelism --------------------
# run_in <dir> <args...>: run the channel with <dir> as the caller's cwd.
run_in() {
  d=$1
  shift
  OUT=$(cd "$d" && /bin/sh "$script" --host mac "$@" 2>"$tmp/err")
  CODE=$?
  ERR=$(cat "$tmp/err")
}
hangpid="$tmp/hang.pid"
{
  # shellcheck disable=SC2016 # expanded by the fixture at run time
  printf 'echo "jobs=${PLANWRIGHT_TEST_JOBS:-unset} slots=${PLANWRIGHT_TEST_SLOTS:-unset}"\n'
} >"$lrepo/tests/test-jobs.sh"
printf 'sleep 300 &\necho $! >%s\nwait\n' "$hangpid" >"$lrepo/tests/test-hang.sh"
# shellcheck disable=SC2016 # expanded by the fixture at run time
printf 'echo made >"$TMPDIR/ro-file"\nmkdir "$TMPDIR/ro"\ntouch "$TMPDIR/ro/f"\nchmod 500 "$TMPDIR/ro"\nexit 0\n' >"$lrepo/tests/test-ro.sh"
git -C "$lrepo" add tests
git -C "$lrepo" commit -q -m three

# (b) no --worktree: the caller's own worktree is the default.
run_in "$lrepo" compute --test tests/test-ok.sh
assert_eq "compute without --worktree uses the cwd's worktree" 0 "$CODE"
run_in "$tmp" compute --test tests/test-ok.sh
assert_eq "compute outside any worktree is a usage error" 2 "$CODE"
case $ERR in *--worktree*) ok "the error names the --worktree flag" ;; *) fail "the error names the --worktree flag ($ERR)" ;; esac

# (e) the worktree's own HEAD ships, and a branch behind its upstream warns.
git -C "$lrepo" worktree add -q -b wtbranch "$tmp/lwt" HEAD
printf 'echo wt\n' >"$tmp/lwt/tests/test-wt.sh"
git -C "$tmp/lwt" add tests
git -C "$tmp/lwt" commit -q -m wt
wt_sha=$(git -C "$tmp/lwt" rev-parse HEAD)
prim_sha=$(git -C "$lrepo" rev-parse HEAD)
run_in "$tmp/lwt" compute --test tests/test-wt.sh
assert_eq "a linked worktree runs its own file" 0 "$CODE"
case $ERR in *"$wt_sha"*) ok "compute ships the worktree's own HEAD" ;; *) fail "compute ships the worktree's own HEAD ($ERR)" ;; esac
case $ERR in *"$prim_sha"*) fail "compute shipped the primary checkout's HEAD" ;; *) ok "compute does not ship the primary checkout's HEAD" ;; esac
case $ERR in *"behind its upstream"*) fail "a worktree with no upstream drew a behind warning" ;; *) ok "no upstream, no behind warning" ;; esac
git -C "$tmp/lwt" branch -q upstream-ahead "$(git -C "$tmp/lwt" commit-tree -p "$wt_sha" -m x "$wt_sha^{tree}")"
git -C "$tmp/lwt" branch -q --set-upstream-to=upstream-ahead
run_in "$tmp/lwt" compute --test tests/test-wt.sh
case $ERR in *"behind its upstream"*) ok "compute warns when the worktree is behind its upstream" ;; *) fail "compute warns when the worktree is behind its upstream ($ERR)" ;; esac

# (d) remote parallelism follows the remote's cores, shared among live runs.
printf '#!/bin/sh\necho 8\n' >"$bin/getconf"
chmod +x "$bin/getconf"
run_in "$lrepo" compute --test tests/test-jobs.sh
case $OUT in *"jobs=8 slots=8"*) ok "an idle remote runs one job per core" ;; *) fail "an idle remote runs one job per core ($OUT)" ;; esac
mkdir -p "$rhome/dev/.planwright-compute/run.other"
echo $$ >"$rhome/dev/.planwright-compute/run.other/pid"
run_in "$lrepo" compute --test tests/test-jobs.sh
case $OUT in *"jobs=4 slots=4"*) ok "a second live run halves the share" ;; *) fail "a second live run halves the share ($OUT)" ;; esac
rm -rf "$rhome/dev/.planwright-compute/run.other"
mkdir -p "$rhome/dev/.planwright-compute/run.dead"
echo 999999 >"$rhome/dev/.planwright-compute/run.dead/pid"
mkdir -p "$rhome/dev/.planwright-compute/run.junk"
echo junk >"$rhome/dev/.planwright-compute/run.junk/pid"
run_in "$lrepo" compute --test tests/test-jobs.sh
case $OUT in *"jobs=8 slots=8"*) ok "a dead or garbage pid file does not count as a live run" ;; *) fail "a dead or garbage pid file does not count as a live run ($OUT)" ;; esac
rm -rf "$rhome/dev/.planwright-compute/run.dead" "$rhome/dev/.planwright-compute/run.junk"
rm -f "$bin/getconf"
run_in "$lrepo" compute --check
case $ERR in *"timeout 1800s"*) ok "the full check gets the long default budget" ;; *) fail "the full check gets the long default budget ($ERR)" ;; esac
run_in "$lrepo" compute --test tests/test-ok.sh
case $ERR in *"timeout 540s"*) ok "a single file keeps the short default budget" ;; *) fail "a single file keeps the short default budget ($ERR)" ;; esac
run_in "$lrepo" compute --check --timeout 77
case $ERR in *"timeout 77s"*) ok "--timeout still wins" ;; *) fail "--timeout still wins ($ERR)" ;; esac

# the load verb reports the remote's load and core count.
printf '#!/bin/sh\necho 8\n' >"$bin/getconf"
chmod +x "$bin/getconf"
run --host mac load
assert_eq "load exits 0" 0 "$CODE"
case $OUT in [0-9]*" 8") ok "load prints the load and the core count" ;; *) fail "load prints the load and the core count ($OUT)" ;; esac
rm -f "$bin/getconf"

# (c) a run that leaves a read-only directory is still removed.
run_in "$lrepo" compute --test tests/test-ro.sh
assert_eq "a run leaving a read-only directory exits 0" 0 "$CODE"
if [ "$(id -u)" = 0 ]; then
  echo "skip: root ignores directory modes, so the read-only cleanup is not exercised"
else
  assert_eq "its run directory is removed anyway" "" "$(ls -A "$rhome/dev/.planwright-compute")"
fi

# (a) a local kill stops the remote run: the whole process group goes.
rm -f "$hangpid"
FAKE_DETACH=1 perl -MPOSIX -e 'setsid(); exec @ARGV' -- /bin/sh "$script" --host mac compute --worktree "$lrepo" --test tests/test-hang.sh --timeout 200 >"$tmp/hang.out" 2>"$tmp/hang.err" </dev/null &
local_pid=$!
n=0
while [ ! -s "$hangpid" ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
remote_sleep=$(cat "$hangpid" 2>/dev/null || echo 0)
if [ "$remote_sleep" -gt 0 ] && kill -0 "$remote_sleep" 2>/dev/null; then ok "the hanging remote command started"; else fail "the hanging remote command started ($(cat "$tmp/hang.err" "$tmp/hang.out" 2>/dev/null))"; fi
kill -KILL -- "-$local_pid" 2>/dev/null || kill -KILL "$local_pid" 2>/dev/null
n=0
while [ "$remote_sleep" -gt 0 ] && kill -0 "$remote_sleep" 2>/dev/null && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
if [ "$remote_sleep" -le 0 ]; then
  fail "could not find the remote command's pid"
elif kill -0 "$remote_sleep" 2>/dev/null; then
  fail "a local kill left the remote command running"
  kill -KILL "$remote_sleep" 2>/dev/null
else
  ok "a local kill stops the remote command"
fi
n=0
while [ -n "$(ls -A "$rhome/dev/.planwright-compute" 2>/dev/null)" ] && [ "$n" -lt 50 ]; do
  sleep 0.1
  n=$((n + 1))
done
assert_eq "a local kill leaves no scratch run behind" "" "$(ls -A "$rhome/dev/.planwright-compute")"
{ wait "$local_pid"; } 2>/dev/null

git -C "$lrepo" remote set-url origin https://example.invalid/acct/..
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "a dot-dot repository name is refused" 2 "$CODE"

git -C "$lrepo" remote set-url origin https://example.invalid/acct/absent.git
run --host mac compute --worktree "$lrepo" --test tests/test-ok.sh
assert_eq "compute with no remote clone fails to ship" 4 "$CODE"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all fleet-remote tests passed"
