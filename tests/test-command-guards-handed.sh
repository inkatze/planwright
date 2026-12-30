#!/bin/bash
# Tests for handed_call, the rule both command guards apply to planwright's own
# scripts: a script that runs a command or a file named in its call is approved
# only for the calls that name none, and every other call goes to the normal
# permission flow, unless the guard has rules of its own for that script (a
# worker's routed run and its base-sync scripts, tested with that guard).
#
# The guards run as shipped, each under /bin/bash with the script as the
# command word, and under the first bash on PATH with the script as bash's
# operand. HANDED_SCRIPTS is kept by hand. The last part backs it up: it reads
# scripts/*.sh for the forms of line in RUNS, and a script with one is either in
# the list or named here with the reason it need not be.
set -u
unset CDPATH
TESTS=$(cd "$(dirname "$0")" && pwd) || exit 1
WCG_HOOK=$(dirname "$TESTS")/scripts/worker-command-guard.sh
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$TESTS/lib/worker-command-guard-harness.sh"
WORKER=$HOOK
TOWER=$REPO_ROOT/scripts/tower-command-guard.sh

# <allow|defer|tower> <command>, the script written as it stands under
# scripts/; `tower` is allowed by the tower guard and deferred by the worker's,
# whose own rules for that script want a session record.
cat >"$SANDBOX/rows" <<'EOF'
defer full-suite-run.sh -- git status
defer full-suite-run.sh --run 123456 -- git status
allow full-suite-run.sh --help
allow full-suite-run.sh
defer fleet-dispatch-env.sh git status
defer fleet-dispatch-env.sh --inbound accept git status
allow fleet-dispatch-env.sh --print
allow fleet-dispatch-env.sh --check git status
allow fleet-dispatch-env.sh --emit-launch claude --model opus
defer detached-run.sh start -- git status
allow detached-run.sh status a
allow detached-run.sh --help
defer bounded-run.sh 5 git status
allow bounded-run.sh --help
defer compute-route.sh -- git status
defer fleet-usage-mirror.sh statusline 'git status'
allow fleet-usage-mirror.sh write
allow fleet-usage-mirror.sh statusline
defer check-diff-scoped.sh --base main
defer check-diff-scoped.sh --list --runner a --base main
defer check-diff-scoped.sh --base main --list
allow check-diff-scoped.sh --list --base main
defer check-bash32.sh parse --bash a
allow check-bash32.sh lint
defer check-hook-contracts.sh --hooks a
allow check-hook-contracts.sh
defer check-entry-points.sh --repo-root a --partition b
defer check-entry-points.sh --partition b --record c
allow check-entry-points.sh --partition b
defer review-backtest.sh --reviewer a
allow review-backtest.sh --reviewer-stub a
defer review-backtest-refresh.sh --annotate-cmd a
allow review-backtest-refresh.sh --fetch-only
defer review-reverify.sh --records a
defer behavioral-eval.sh --suite a
allow behavioral-eval.sh --help
defer prompt-eval.sh a
allow prompt-eval.sh --help
defer core-compare.sh compare a
defer core-compare.sh check --root a
allow core-compare.sh check
allow core-compare.sh judge a b
defer core-install-smoke.sh a
defer substrate-bakeoff.sh run --bakeoff a --out-dir b
allow substrate-bakeoff.sh validate a
defer run-tests.sh a
defer run-tests.sh --shard 1/4 a
allow run-tests.sh
allow run-tests.sh --shard 1/4
allow run-tests.sh --plan-shards
defer fleet-dispatch-headless.sh run-worker a b c d -- git status
allow fleet-dispatch-headless.sh status a 1
defer fleet-streamjson.sh _supervise a b c git status
defer fleet-streamjson.sh launch a b --prompt-file c -- --agents d
allow fleet-streamjson.sh launch a b --prompt-file c -- --model opus --effort high
allow fleet-streamjson.sh status a
defer orchestrate-meta-step.sh dispatch a 1 --backend b --prompt-file c -- --agents d
allow orchestrate-meta-step.sh dispatch a 1 --backend b --prompt-file c -- --model opus
allow orchestrate-meta-step.sh dispatch a 1 --backend b --prompt-file c
defer pr-agent-review.sh --image a --pr 1
allow pr-agent-review.sh --help
defer fleet-remote.sh --host a compute --worktree /b --check
defer fleet-remote.sh --host a compute --test tests/test-a.sh
allow fleet-remote.sh --host a compute --task check
allow fleet-remote.sh --host a status b
defer measure-test-time.sh a
defer measure-test-time.sh --repeats 2 a
allow measure-test-time.sh --repeats 2
defer install-smoke.sh --source a
defer install-smoke.sh --modes a --entry b
allow install-smoke.sh --modes a
defer mc-eval-cadence.sh run --fixture a --ledger b
allow mc-eval-cadence.sh step
defer check-panel-mod.sh --root a
allow check-panel-mod.sh
defer substrate-attribute.sh --class-map --repo-root a
allow substrate-attribute.sh --partition a --as-of 2026-01-01
defer substrate-partition.sh --repo-root a
allow substrate-partition.sh
defer trial-restarts.sh --base a
allow trial-restarts.sh --say a
defer step-run.sh command a
defer step-run.sh --worktree /a command b
defer step-run-shell.sh begin a
tower step-run.sh audit
tower step-run.sh --worktree /a audit --through pre-pr
allow mc-kb.sh followup add --program a --owner b --trigger c --done operator --text d
defer mc-kb.sh followup close a --program b --done cmd:c
allow mc-kb.sh followup list --program a
defer mc-kb.sh revert --program a b
allow mc-kb.sh append decisions --program a --text b
defer review-loop.sh start --base main --gate-file a
allow review-loop.sh start --base main
allow review-loop.sh begin --loop a
defer check-core-pin.sh --root a
allow check-core-pin.sh --base main
allow check-core-pin.sh
defer check-guard-wiring.sh --repo-root a
allow check-guard-wiring.sh
defer check-test-hermeticity.sh a
allow check-test-hermeticity.sh
defer core-compare-calls.sh a
allow core-compare-calls.sh --help
defer core-compare-repo.sh a
defer core-compare-repo.sh a b
defer core-compare-repo.sh --fleet a
defer core-compare-repo.sh --fleet
allow core-compare-repo.sh
defer fleet-attention-watch.sh pass --on-change a
allow fleet-attention-watch.sh pass
allow fleet-attention-watch.sh liveness --max-age 60
defer base-merge-test.sh --test tests/test-a.sh
tower base-merge-test.sh --check
allow base-merge-test.sh --help
defer deliver.sh writer a
defer tmux-stub.sh new-session -d a
defer tmux-launch-stub-tmux.sh a new-session b
defer tmux-launch-stub-worker.sh a b
defer smoke-worker-dispatch.sh --root a
defer smoke-worker-dispatch.sh --corpus a
allow smoke-worker-dispatch.sh --installed
allow ok.sh -- git status
EOF
HANDED=$(sed -n "s/^HANDED_SCRIPTS='\(.*\)'\$/\1/p" "$WORKER")
while read -r _ s _; do
  : >"$SANDBOX/scripts/$s"
done <"$SANDBOX/rows"
fixture_commit "$SANDBOX" scripts || exit 1

# judge <guard> <shell> <how>: every row under one guard and one shell, one
# result line per row; <how> is the word before the script's path, or empty.
judge() {
  local want cmd out
  while read -r want cmd; do
    if [ "$want" = tower ]; then
      want=allow
      [ "$1" = "$TOWER" ] || want=defer
    fi
    cmd="${3:+$3 }scripts/$cmd"
    out=$(jq -n --arg c "$cmd" --arg w "$SANDBOX" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$w}' \
      | env -u CLAUDE_DIR HOME="$SANDBOX/no-home" "$2" "$1" 2>&1) || out="exit $? $out"
    case $out in
      '') out=defer ;;
      *'"permissionDecision"'*'"allow"'*) out=allow ;;
    esac
    printf '%s\t%s\t%s\n' "$want" "$out" "$cmd"
  done <"$SANDBOX/rows"
}

other=$(command -v bash) || other=/bin/bash
n=0
for how in '' bash; do
  sh=/bin/bash
  [ -z "$how" ] || sh=$other
  for guard in worker tower; do
    hook=$WORKER
    [ "$guard" = worker ] || hook=$TOWER
    n=$((n + 1))
    printf '%s\n' "$guard guard, $sh" >"$SANDBOX/name.$n"
    judge "$hook" "$sh" "$how" >"$SANDBOX/out.$n" &
  done
done
wait
rows=$(wc -l <"$SANDBOX/rows" | tr -d ' ')
for ((i = 1; i <= n; i++)); do
  who=$(cat "$SANDBOX/name.$i")
  echo "### $who"
  [ "$(wc -l <"$SANDBOX/out.$i" | tr -d ' ')" = "$rows" ] || fail "$who: not every row was judged"
  while IFS=$'\t' read -r want got cmd; do
    if [ "$want" = "$got" ]; then
      pass "$who: $want: $cmd"
    else
      fail "$who: expected $want, got $got: $cmd"
      [ "$got" != allow ] || false_allows=$((false_allows + 1))
    fi
  done <"$SANDBOX/out.$i"
done

echo "### a script with a line that runs its arguments is accounted for"
# These run a word list the script builds itself, a fixed program, or a call
# the guards judge by another rule.
NOT_HANDED='
allocation-feedback     its sibling script
anchor-sweep            its sibling script
check-backend-capability-drift  a file it reads and does not run
check-steps             its sibling script
control-plane-baseline  a git command the script builds
core-fetch              the installed core, on a fixed argument
fleet-cleanup           its sibling script
fleet-dispatch-worktree a tmux command the script builds
fleet-launch-record     the checksum command the script picks
fleet-presence          its sibling script
fleet-restart-check     the checksum command the script picks
fleet-state             the installed core, on one verb of its own
fleet-stuck-detector    its sibling script
fleet-sweep             its sibling scripts
fleet-tower-launch      a launch the script builds
flight-sweep            a gh command the script builds
inception-fanout        its own functions
mc-config               its own functions
mc-escalate             a fixed process listing
mc-handover             words it prints
mc-inbox                the clipboard tool the script picks
mc-pane-answer          a fixed process listing
mc-remote               its sibling script
mc-rules                an assignment to a variable it names itself
mc-usage                its sibling scripts
mc-watch                its sibling scripts
mission-control-launch  its sibling scripts
offload-dispatch        a claude launch the script builds
orchestrate-lock        the installed core, on one verb of its own
resolve-dispatch-backend  its sibling script
resolve-steps           its sibling scripts
spec-store-worktree     a git command the script builds
step-record             the installed core, which writes and reads records
tower-force-push        a git command the script builds
tower-loop-comms        its sibling script
tower-loop-log          its sibling script
tower-reply-hook        its sibling script
venture-task            its sibling script
worker-command-guard    its own functions
'
START='(^[[:space:]]*|[;&|({!][[:space:]]*|then |else |do |if |(^|[^_-])exec |[$][(])'
RUNS="$START"'"[$]@"'
RUNS="$RUNS|$START"'"[$][A-Za-z_]+" "[$][@1-9]"'
RUNS="$RUNS|$START"'([.]|source) "?[$][1-9@]|^[[:space:]]*"[$][{][A-Za-z_]+\[@\][}]"'
RUNS="$RUNS|(ba)?sh -c '[.] "'"[$]'
RUNS=$RUNS'|:-[$][a-z_]*root/scripts/|MISE_TRUSTED_CONFIG_PATHS='
RUNS=$RUNS'|(^|[^a-z.-])(ba|da|z|k)?sh -[a-z]*c "?[$]|(^|[^A-Za-z_])eval "?[$]|(^|[^_-])exec "?[$][A-Za-z_{]'
RUNS=$RUNS'|(^|[^a-z.-])(ba|da|z|k)?sh "[$][1-9@]"|(^|[^A-Za-z_-])(while|until|time|env|command|xargs|nohup) "[$]@"'
RUNS=$RUNS'|(^|[^A-Za-z_-])(timeout|setsid|nice|ionice|stdbuf) ([^;|&"]* )?"[$]@"'
RUNS="$RUNS|$START"'"[$]1"$|(^|[^a-z-])mise (-C|--cd) '
RUNS=$RUNS'|(^|[^a-z-])(docker|podman) run |cd "[$][a-z_]+" && .*mise '
runs_arguments() {
  grep -v '^[[:space:]]*#' "$1" | grep -vE '^[[:space:]]*[A-Za-z_]+=\(' | grep -Eq "$RUNS"
}
for f in "$REPO_ROOT"/scripts/*.sh; do
  s=${f##*/}
  s=${s%.sh}
  runs_arguments "$f" || continue
  case " $HANDED " in *" $s "*) continue ;; esac
  case $NOT_HANDED in
    *"
$s "*) continue ;;
  esac
  fail "scripts/$s.sh has a line RUNS reads: name it in HANDED_SCRIPTS in both guards, or list it here with the reason"
done
for s in $HANDED; do
  [ -f "$REPO_ROOT/scripts/$s.sh" ] || [ -n "$(find "$TESTS" -name "$s.sh" -type f)" ] \
    || fail "HANDED_SCRIPTS names $s.sh, which is in neither scripts/ nor tests/"
  grep -q "^[a-z]* $s\.sh" "$SANDBOX/rows" || fail "scripts/$s.sh has no row above"
done
while read -r s _; do
  [ -n "$s" ] || continue
  if ! runs_arguments "$REPO_ROOT/scripts/$s.sh"; then
    fail "scripts/$s.sh is listed here but has no line RUNS reads: drop its line"
  fi
done <<EOF
$NOT_HANDED
EOF
while IFS= read -r line; do
  printf '%s\n' "$line" >"$SANDBOX/probe.sh"
  if runs_arguments "$SANDBOX/probe.sh"; then
    pass "the scan sees: $line"
  else
    fail "the scan misses: $line"
  fi
done <<'EOF'
exec "$@"
"$tool" "$1"
bash -c '. "$1"' _ "$lib"
tool=${TOOL:-$root/scripts/a.sh}
MISE_TRUSTED_CONFIG_PATHS=$root mise tasks
"$TOOL" "$@"
. "$1"
"${args[@]}"
sh -c "$1"
eval "$1"
exec "$tool" run
/bin/bash "$1"
time "$@"
docker run --rm "$image"
podman run --rm "$image"
source "$1"
then "$@"
else "$@"
do "$@"
if "$@"; then
out=$("$@")
{ "$@"; }
while "$@"; do
until "$@"; do
env "$@"
command "$@"
xargs "$@"
nohup "$@"
timeout 5 "$@"
setsid "$@"
nice -n 10 "$@"
ionice -c 3 "$@"
stdbuf -oL "$@"
"$1"
"${ARGS[@]}"
eval "$text"
bash -ec "$1"
sh "$@"
zsh "$1"
mise -C "$dir" tasks
(cd "$dir" && mise tasks)
EOF
if [ -n "$HANDED" ] && [ "$(grep '^HANDED_SCRIPTS=' "$WORKER")" = "$(grep '^HANDED_SCRIPTS=' "$TOWER")" ]; then
  pass "both guards name the same scripts"
else
  fail "the guards' HANDED_SCRIPTS lines are missing or differ"
fi

finish_suite command-guards-handed
