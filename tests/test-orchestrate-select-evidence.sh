#!/bin/bash
# Tests for the evidence scripts/orchestrate-select.sh picks on: landed work
# older than one page of pull requests, a declaration past the body search's
# page, another plan's pull requests, a task held by the branch of a pull
# request closed unmerged, and thousands of completion lines read in one pass.
# The derivation engine (scripts/orchestrate-state.sh) runs for real behind a
# gh stub.
#
# Every case runs, so one run shows each failure. Runs standalone under
# /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SEL="$here/../scripts/orchestrate-select.sh"
STATE="$here/../scripts/orchestrate-state.sh"
TAB=$(printf '\t')
bt='`'

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

gitc() {
  gc_repo=$1
  shift
  git -C "$gc_repo" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}

# plan <repo> <name>: start a version 2 plan; task <repo> <name> <id> <deps>
# adds a task, <deps> read by printf so \n wraps the line.
plan() {
  mkdir -p "$1/specs/$2"
  [ -d "$1/.git" ] || gitc "$1" init -q
  printf '# %s — Tasks\n\n**Status:** Ready\n**Format-version:** 2\n\n## Tasks\n\n' "$2" >"$1/specs/$2/tasks.md"
}
task() {
  # shellcheck disable=SC2059 # the dependency text is the format, for its \n
  t_deps=$(printf "$4")
  printf '### Task %s — a task\n\n- **Dependencies:** %s\n- **Estimated effort:** 1 day\n\n' "$3" "$t_deps" >>"$1/specs/$2/tasks.md"
}
seal() {
  gitc "$1" add -A
  gitc "$1" commit -q -m "base"
}
landed() { gitc "$1" commit -q --allow-empty -m "work" -m "Planwright-Task: $2"; }

# pick <repo> <plan> [<PATH prefix>]: sets GOT, RC and ERR.
pick() {
  RC=0
  GOT=$(PATH="${3:+$3:}$PATH" "$SEL" "$1/specs/$2" 2>"$tmp/err") || RC=$?
  ERR=$(cat "$tmp/err")
}
# says <label> <fragment>...: the last pick's message holds every fragment on
# one line.
says() {
  s_label=$1
  shift
  s_lines=$ERR
  for s_frag in "$@"; do
    s_lines=$(printf '%s\n' "$s_lines" | grep -F -- "$s_frag") || {
      fail "$s_label: no line says '$s_frag' (stderr: $ERR)"
      return
    }
  done
  ok "$s_label: said"
}
answers() {
  if [ "$GOT" = "$2" ] && [ "$RC" = "$3" ]; then
    ok "$1"
  else
    fail "$1: answered '$GOT' (exit $RC), expected '$2' (exit $3); stderr: $ERR"
  fi
}

# --- Pull request evidence --------------------------------------------------
# stub <dir>: a gh answering the list from $STUB_LIST, newest first and cut
# at --limit as gh cuts it, and the two body reads from $STUB_BODY. Each
# call is logged.
stub() {
  mkdir -p "$1"
  cat >"$1/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_LOG"
limit=30 prev=''
for a in "$@"; do
  [ "$prev" != --limit ] || limit=$a
  prev=$a
done
case " $* " in
  *" --search "*) [ "$limit" -le 1000 ] || limit=1000; exec head -n "$limit" "$STUB_BODY" ;;
  *body*) exec head -n "$limit" "$STUB_BODY" ;;
  *) exec head -n "$limit" "$STUB_LIST" ;;
esac
EOF
  chmod +x "$1/gh"
}
stub "$tmp/bin"
export STUB_LIST="$tmp/list" STUB_BODY="$tmp/body" STUB_LOG="$tmp/log"
: >"$STUB_BODY"

r="$tmp/old"
plan "$r" alpha
task "$r" alpha 1 none
task "$r" alpha 2 "Task 1"
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
awk 'BEGIN { for (i = 2500; i > 1; i--) printf "work/%d\tMERGED\t%d\t2026-01-02T00:00:00Z\n", i, i }' >"$STUB_LIST"
printf 'planwright/alpha/task-1\tMERGED\t1\t2026-01-01T00:00:00Z\n' >>"$STUB_LIST"
pick "$r" alpha "$tmp/bin"
answers "a task landed 2,500 pull requests ago is not offered" 2 0

awk 'BEGIN { for (i = 1500; i > 1; i--) printf "%d\tMERGED\tfalse\tmain\tno declaration\n", i }' >"$STUB_BODY"
printf '1\tMERGED\tfalse\tmain\tPlanwright-Task: alpha/2\n' >>"$STUB_BODY"
pick "$r" alpha "$tmp/bin"
answers "a declaration past the search's page is still read" "" 1
: >"$STUB_BODY"

r="$tmp/share"
plan "$r" alpha
task "$r" alpha 1 "none (cross-spec, hard: ${bt}beta${bt} Task 1)"
plan "$r" beta
task "$r" beta 1 none
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
printf 'planwright/beta/task-1\tMERGED\t1\t2026-01-01T00:00:00Z\n' >"$STUB_LIST"
: >"$STUB_LOG"
pick "$r" alpha "$tmp/bin"
answers "another plan's task counts as done on pull request evidence" 1 0
calls=$(awk 'END { print NR }' "$STUB_LOG")
if [ "$calls" = 2 ]; then
  ok "the other plan's state reuses the pull requests already read"
else
  fail "reading another plan's state took $calls gh calls in all, expected 2"
fi

# --- A closed pull request's branch -----------------------------------------
r="$tmp/closed"
plan "$r" alpha
task "$r" alpha 1 none
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
gitc "$r" checkout -q -b planwright/alpha/task-1
gitc "$r" commit -q --allow-empty -m "started"
gitc "$r" checkout -q main
printf 'planwright/alpha/task-1\tCLOSED\t77\t\n' >"$STUB_LIST"
pick "$r" alpha "$tmp/bin"
answers "a closed pull request's branch still reads as in progress" "" 1
says "the task and the reason are named when nothing is ready" "Task 1" "#77" "closed"
if PATH="$tmp/bin:$PATH" "$STATE" "$r/specs/alpha" 2>/dev/null | grep -qx "closed-pr${TAB}1${TAB}77"; then
  ok "the engine records the closed pull request"
else
  fail "the engine kept no record of the closed pull request"
fi
# What the caller's environment holds is not evidence.
mkdir -p "$tmp/planted"
planted=$(printf '%s' "$(cd "$r" && pwd -P)" | cksum | tr ' ' '-')
printf 'planwright/alpha/task-1\tMERGED\t1\t2026-01-01T00:00:00Z\n' >"$tmp/planted/$planted.list"
: >"$tmp/planted/$planted.body"
case $(PATH="$tmp/bin:$PATH" PLANWRIGHT_STATE_EVIDENCE_DIR="$tmp/planted" PLANWRIGHT_STATE_NO_FAR=1 "$STATE" "$r/specs/alpha" 2>/dev/null) in
  *"task${TAB}1${TAB}in-progress"*) ok "pull request evidence is not taken from the environment" ;;
  *) fail "planted pull request evidence was believed" ;;
esac
list_jq=$(sed -n 's/.*--state all .*--jq //p' "$STUB_LOG" | head -n 1)
kept=$(printf '%s' '[
  {"state":"CLOSED","isCrossRepository":true,"headRefName":"fork","number":1,"baseRefName":"main"},
  {"state":"CLOSED","isCrossRepository":false,"headRefName":"own","number":2,"baseRefName":"main"},
  {"state":"MERGED","isCrossRepository":false,"headRefName":"merged","number":3,"baseRefName":"main"}]' \
  | jq -r "${list_jq:-error}" 2>&1 | cut -f1 | tr '\n' ' ')
if [ "$kept" = "own merged " ]; then
  ok "a fork's closed pull request is left out of the list"
else
  fail "the pull request list kept '$kept' (log: $(cat "$STUB_LOG"))"
fi
printf '\n' >>"$r/specs/alpha/tasks.md"
task "$r" alpha 2 none
pick "$r" alpha "$tmp/bin"
answers "another ready task is offered" 2 0
case $ERR in
  *'#77'*) fail "the closed pull request was named while something is ready: $ERR" ;;
  *) ok "the closed pull request is not named while something is ready" ;;
esac
printf 'planwright/alpha/task-1\tOPEN\t78\t\nplanwright/alpha/task-1\tCLOSED\t77\t\n' >"$STUB_LIST"
landed "$r" alpha/2
pick "$r" alpha "$tmp/bin"
case $ERR in
  *'#77'*) fail "a task with a newer open pull request was named as closed: $ERR" ;;
  *) ok "a newer open pull request is not named as closed" ;;
esac

# --- Whose pull request, and into which branch ------------------------------
r="$tmp/whose"
plan "$r" alpha
task "$r" alpha 1 none
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
# rows <list json>: the list as gh prints it, through the engine's own filter.
rows() { printf '%s' "$1" | jq -r "$list_jq" >"$STUB_LIST"; }
pr() { printf '{"state":"%s","isCrossRepository":%s,"headRefName":"planwright/alpha/task-1","number":%s,"mergedAt":"%s","baseRefName":"%s"}' "$@"; }
rows "[$(pr MERGED true 5 2026-01-01T00:00:00Z main)]"
pick "$r" alpha "$tmp/bin"
answers "a fork's merged pull request completes no task" 1 0
rows "[$(pr OPEN true 6 '' main)]"
pick "$r" alpha "$tmp/bin"
answers "a fork's open pull request holds no task" 1 0
rows "[$(pr OPEN true 7 '' main),$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
plan "$r" beta
task "$r" beta 1 "${bt}alpha${bt} Task 1"
pick "$r" beta "$tmp/bin"
answers "a fork's newer pull request does not hide the task's own merged one" 1 0
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
pick "$r" beta "$tmp/bin"
answers "a pull request merged into the base completes its task" 1 0
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z other-work)]"
pick "$r" alpha "$tmp/bin"
answers "a task merged into another branch is not offered again" "" 1
pick "$r" beta "$tmp/bin"
answers "and does not count as done for a task that waits for it" "" 1
says "the waiting task is named" "Task 1" "alpha"
case $(PATH="$tmp/bin:$PATH" "$STATE" "$r/specs/alpha" 2>/dev/null) in
  *"task${TAB}1${TAB}in-progress${TAB}pr-merged-elsewhere"*) ok "the engine says it was merged elsewhere" ;;
  *) fail "the engine does not say the pull request was merged elsewhere" ;;
esac

# A base that is not a branch's own name cannot tell where a merge went.
r="$tmp/nobase"
plan "$r" alpha
task "$r" alpha 1 none
task "$r" alpha 2 "Task 1"
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
gitc "$r" branch -m master
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z master)]"
pick "$r" alpha "$tmp/bin"
answers "a merge into a default branch named master completes its task" 2 0
gitc "$r" checkout -q -b topic
pick "$r" alpha "$tmp/bin"
answers "and does with another branch checked out" 2 0
PLANWRIGHT_BASE_REF=$(gitc "$r" rev-parse HEAD) pick "$r" alpha "$tmp/bin"
answers "and does with a commit given as the base" 2 0
gitc "$r" branch 1.1
gitc "$r" update-ref refs/remotes/origin/1.1 HEAD
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z 1.10)]"
PLANWRIGHT_BASE_REF=1.1 pick "$r" alpha "$tmp/bin"
answers "a merge into the branch 1.10 is not one into 1.1" "" 1

# A branch with more than one pull request, newest first.
r="$tmp/whose"
rows "[$(pr MERGED false 7 2026-01-02T00:00:00Z other-work),$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
pick "$r" beta "$tmp/bin"
answers "a later merge into another branch does not undo the one into the base" 1 0
rows "[$(pr CLOSED false 7 '' main),$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
pick "$r" beta "$tmp/bin"
answers "nor does a later closed pull request" 1 0
rows "[$(pr CLOSED false 7 '' main),$(pr MERGED false 5 2026-01-01T00:00:00Z other-work)]"
pick "$r" alpha "$tmp/bin"
answers "a later closed pull request does not free a task merged into another branch" "" 1

# What holds such a task is said, as for a closed pull request.
r="$tmp/whose"
rows "[$(pr CLOSED false 7 '' main),$(pr MERGED false 5 2026-01-01T00:00:00Z other-work)]"
pick "$r" alpha "$tmp/bin"
says "the merge into another branch is named when nothing is ready" "Task 1" "#5" "another branch"
if PATH="$tmp/bin:$PATH" "$STATE" "$r/specs/alpha" 2>/dev/null | grep -qx "merged-elsewhere${TAB}1${TAB}5"; then
  ok "the engine records which pull request it was"
else
  fail "the engine kept no record of the pull request merged elsewhere"
fi
task "$r" alpha 2 none
pick "$r" alpha "$tmp/bin"
answers "another ready task is offered beside it" 2 0
case $ERR in
  *'#5'*) fail "the merge into another branch was named while something is ready: $ERR" ;;
  *) ok "the merge into another branch is not named while something is ready" ;;
esac

# Several pull requests, newest first, and bases that need resolving.
r="$tmp/several"
plan "$r" alpha
task "$r" alpha 1 none
task "$r" alpha 2 "Task 1"
seal "$r"
gitc "$r" remote add origin https://example.invalid/demo.git
rows "[$(pr CLOSED false 7 '' develop),$(pr OPEN false 5 '' main)]"
pick "$r" alpha "$tmp/bin"
answers "a newer closed pull request does not hide an open one" "" 1
rows "[$(pr CLOSED false 9 '' main),$(pr OPEN false 7 '' main),$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
pick "$r" alpha "$tmp/bin"
answers "an open pull request newer than a merge holds the task" "" 1
rows "[$(pr MERGED false 7 2026-01-02T00:00:00Z develop),$(pr OPEN false 5 '' main)]"
case $(PATH="$tmp/bin:$PATH" "$STATE" "$r/specs/alpha" 2>/dev/null) in
  *"task${TAB}1${TAB}in-progress${TAB}pr-open"*) ok "an open pull request is what holds a task also merged elsewhere" ;;
  *) fail "a merge into another branch hides the open pull request" ;;
esac
gitc "$r" update-ref refs/remotes/origin/main HEAD
gitc "$r" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z main)]"
PLANWRIGHT_BASE_REF=origin/HEAD pick "$r" alpha "$tmp/bin"
answers "origin/HEAD as the base stands for the branch it points at" 2 0
gitc "$r" update-ref refs/tags/release HEAD
gitc "$r" branch release/1.0
PLANWRIGHT_BASE_REF=release pick "$r" alpha "$tmp/bin"
answers "a tag is not a branch because branches sit under its name" 2 0
gitc "$r" update-ref refs/tags/2.0 HEAD
gitc "$r" update-ref refs/remotes/origin/2.0 HEAD
PLANWRIGHT_BASE_REF=2.0 pick "$r" alpha "$tmp/bin"
answers "a tag is not the remote branch of the same name" 2 0
gitc "$r" update-ref refs/heads/2.0 HEAD
PLANWRIGHT_BASE_REF=2.0 pick "$r" alpha "$tmp/bin"
answers "nor the local one, which git reads after the tag" 2 0
rows "[$(pr MERGED false 5 2026-01-01T00:00:00Z develop)]"
for name in origin origin/HEAD remotes/origin/HEAD heads/main refs/heads/main; do
  PLANWRIGHT_BASE_REF=$name pick "$r" alpha "$tmp/bin"
  answers "a merge into develop is not one into main, given as $name" "" 1
done

# --- The completion lines are read in one pass ------------------------------
r="$tmp/many"
plan "$r" alpha
task "$r" alpha 1 none
seal "$r"
awk 'BEGIN { print "work\n"; for (i = 1; i <= 2000; i++) printf "Planwright-Task: beta/%d\n", i; print "Planwright-Task: alpha/x1"; print "Planwright-Task: alpha/1" }' >"$tmp/msg"
gitc "$r" commit -q --allow-empty -F "$tmp/msg"
mkdir -p "$tmp/count"
for tool in sed grep; do
  real=$(command -v "$tool")
  printf '#!/bin/sh\necho x >>"%s/count/calls"\nexec "%s" "$@"\n' "$tmp" "$real" >"$tmp/count/$tool"
  chmod +x "$tmp/count/$tool"
done
: >"$tmp/count/calls"
out=$(PATH="$tmp/count:$PATH" "$STATE" "$r/specs/alpha")
case $out in
  *"task${TAB}1${TAB}completed${TAB}trailer"*) ok "a completion line among thousands is found" ;;
  *) fail "the completion line was missed: $out" ;;
esac
case $out in
  *"refused${TAB}Planwright-Task${TAB}alpha/x1"*) ok "a malformed completion line is still refused aloud" ;;
  *) fail "the malformed completion line was not refused: $out" ;;
esac
calls=$(awk 'END { print NR }' "$tmp/count/calls")
if [ "$calls" -lt 200 ]; then
  ok "reading 2,000 completion lines starts few processes ($calls)"
else
  fail "reading 2,000 completion lines started $calls sed and grep processes"
fi

if [ "$failures" -gt 0 ]; then
  echo "FAIL: test-orchestrate-select-evidence.sh ($failures failed)" >&2
  exit 1
fi
echo "PASS: test-orchestrate-select-evidence.sh"
