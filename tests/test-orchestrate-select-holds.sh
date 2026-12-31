#!/bin/bash
# Tests for what scripts/orchestrate-select.sh holds back and what it says:
# a dependency on another plan's task, a wrapped dependency line, and a line or
# heading it cannot read. The derivation engine (scripts/orchestrate-state.sh)
# runs for real; its pull request evidence is
# tests/test-orchestrate-select-evidence.sh.
#
# Every case runs, so one run shows each failure. Runs standalone under
# /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SEL="$here/../scripts/orchestrate-select.sh"
MSEL="$here/../scripts/orchestrate-meta-select.sh"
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
line_of() { grep -n "$2" "$1" | head -n 1 | cut -d: -f1; }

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

# --- A dependency on another plan's task ----------------------------------
n=0
for form in \
  "none (cross-spec, hard: ${bt}beta${bt} Task 2)" \
  "none; plus cross-spec (hard): ${bt}beta${bt}\n  Task 2 (the store it reads)" \
  "${bt}specs/beta/${bt} Task 2" \
  "none (needs ${bt}beta${bt} Task 2 first)" \
  "none; cross-bundle: ${bt}beta${bt} Task 1 (a note) and Task 2"; do
  n=$((n + 1))
  r="$tmp/cross$n"
  plan "$r" alpha
  task "$r" alpha 1 "$form"
  plan "$r" beta
  task "$r" beta 1 none
  task "$r" beta 2 none
  seal "$r"
  landed "$r" beta/1
  pick "$r" alpha
  answers "cross $n: held while the other plan's task is open" "" 1
  says "cross $n: the wait" "alpha/tasks.md:$(line_of "$r/specs/alpha/tasks.md" Dependencies)" "Task 1" "beta Task 2"
  landed "$r" beta/2
  pick "$r" alpha
  answers "cross $n: offered once it is done" 1 0
done

r="$tmp/crossbad"
plan "$r" alpha
task "$r" alpha 1 "none (cross-spec, hard: ${bt}gone${bt} Task 1)"
task "$r" alpha 2 "none (cross-spec, hard: ${bt}beta${bt} Task 9)"
task "$r" alpha 3 "none; plus cross-spec (hard): ${bt}beta${bt}"
plan "$r" beta
task "$r" beta 1 none
seal "$r"
pick "$r" alpha
answers "another plan that cannot be read holds the task" "" 1
says "a missing plan is named" "alpha/tasks.md:10" "Task 1" "gone"
says "a missing task of another plan is named" "alpha/tasks.md:15" "Task 2" "beta Task 9"
says "a plan named without a task is named" "alpha/tasks.md:20" "Task 3" "cannot be read"

# --- A wrapped local dependency ---------------------------------------------
r="$tmp/wrap"
plan "$r" alpha
task "$r" alpha 1 "Task 2,\n  Task 3"
task "$r" alpha 2 none
task "$r" alpha 3 none
seal "$r"
landed "$r" alpha/2
pick "$r" alpha
answers "a dependency on the second line counts" 3 0
landed "$r" alpha/3
pick "$r" alpha
answers "a wrapped line whose tasks are done frees the task" 1 0

# --- Lines and headings that cannot be read ---------------------------------
r="$tmp/bad"
plan "$r" alpha
task "$r" alpha 1 none
task "$r" alpha 2 "Taks1"
task "$r" alpha 3 "Task 99"
task "$r" alpha 4 "see the design"
task "$r" alpha 5 "Task 1 (never closed"
printf '### Task 6a — no id\n\n- **Dependencies:** none\n\n' >>"$r/specs/alpha/tasks.md"
printf '### Task 7 — no dependency line\n\n- **Estimated effort:** 1 day\n\n' >>"$r/specs/alpha/tasks.md"
seal "$r"
landed "$r" alpha/1
pick "$r" alpha
answers "no task with an unreadable line is offered" "" 1
says "a mistyped dependency is named" "alpha/tasks.md:15" "Task 2" "Taks1"
says "a task that does not exist is named" "alpha/tasks.md:20" "Task 3" "Task 99"
says "prose is named" "alpha/tasks.md:25" "Task 4" "see"
says "an unclosed parenthetical is named" "alpha/tasks.md:30" "Task 5" "cannot be read"
says "a malformed heading is named" "alpha/tasks.md:33" "Task 6a"
says "a task without a dependency line is named" "alpha/tasks.md:37" "Task 7" "no dependency line"

printf '## Deferred\n\n- **Task 2** — parked\n' >>"$r/specs/alpha/tasks.md"
landed "$r" alpha/3
pick "$r" alpha
case $ERR in
  *"Task 2 "* | *"Task 3 "*) fail "a parked or finished task is not reported: $ERR" ;;
  *) ok "a parked or finished task's line is not reported" ;;
esac

r="$tmp/badbeside"
plan "$r" alpha
task "$r" alpha 1 "Taks 9"
task "$r" alpha 2 none
seal "$r"
pick "$r" alpha
answers "a readable task is still offered beside an unreadable one" 2 0
says "the unreadable one is named all the same" "alpha/tasks.md:10" "Taks"
mrc=0
mout=$(cd "$r" && "$MSEL" specs/alpha 2>"$tmp/merr") || mrc=$?
if [ "$mrc" = 0 ] && [ "$mout" = "specs/alpha${TAB}2" ] && grep -F 'tasks.md:10' "$tmp/merr" | grep -qF Taks; then
  ok "the multi-plan picker passes the message on"
else
  fail "the multi-plan picker hid the message (exit $mrc, '$mout'): $(cat "$tmp/merr")"
fi

# --- One plan, two ways to name its own task ---------------------------------
r="$tmp/own"
plan "$r" alpha
task "$r" alpha 1 "${bt}specs/alpha${bt} Task 2"
task "$r" alpha 2 whenever
seal "$r"
pick "$r" alpha
answers "a task naming its own plan waits for that task" "" 1
if "$here/../scripts/spec-model.sh" "$r/specs/alpha" | grep -qx "TASKDEP${TAB}1${TAB}2"; then
  ok "the bundle reader keeps that edge"
else
  fail "the bundle reader dropped the edge on the plan's own task"
fi

# --- Ids that differ only as text --------------------------------------------
r="$tmp/ids"
plan "$r" alpha
task "$r" alpha 1.1 none
task "$r" alpha 1.10 "${bt}beta${bt} Task 1.1"
plan "$r" beta
task "$r" beta 1.1 none
task "$r" beta 1.10 none
seal "$r"
landed "$r" alpha/1.1
landed "$r" beta/1.10
pick "$r" alpha
answers "Task 1.10 is not read as Task 1.1" "" 1
says "its own line is named" "Task 1.10" "beta Task 1.1"

# --- Lines that say nothing readable -----------------------------------------
# held <label> <deps>: a line that holds its only task, whatever beta's done
# Task 1 says.
n=0
held() {
  n=$((n + 1))
  r="$tmp/held$n"
  plan "$r" alpha
  task "$r" alpha 1 "$2"
  plan "$r" beta
  task "$r" beta 1 none
  task "$r" beta 2 none
  seal "$r"
  landed "$r" beta/1
  pick "$r" alpha
  answers "$1" "" 1
  says "$1" "alpha/tasks.md:10" "Task 1"
}
held "a bare dash does not hide what follows it" "none - blocked until the store lands"
held "a second task after and in a parenthetical counts" "none (needs ${bt}beta${bt} Tasks 1 and 2)"
held "a second pair after and in a parenthetical counts" "none (needs ${bt}beta${bt} Task 1 and Task 2)"
held "a plan named with no task is not excused by a later parenthetical" "${bt}beta${bt} (${bt}beta${bt} Task 1)"
held "an id after a comma past another plan's task is ambiguous" "${bt}beta${bt} Task 1, 2"
held "a parenthetical between them does not settle it" "${bt}beta${bt} Task 1, (${bt}beta${bt} Task 1) 2"
says "the ambiguous id is what is named" "cannot be read at '2'"

r="$tmp/nested"
plan "$r" alpha
task "$r" alpha 1 "none (cross-spec: ${bt}beta${bt} Task 1 (the store))"
plan "$r" beta
task "$r" beta 1 none
seal "$r"
landed "$r" beta/1
pick "$r" alpha
answers "a note inside a cross-spec parenthetical is a note" 1 0

# --- Only the task's own bullet is its line ----------------------------------
r="$tmp/bullet"
plan "$r" alpha
{
  printf '%s\n### Task 1 — an example\n\n- **Dependencies:** <task ids, or "none">\n%s\n\n' '```' '```'
  printf '### Task 1 — a task\n\n- **Dependencies:** none\n- **Deliverables:** a doc on the %s**Dependencies:**%s line\n\n' "$bt" "$bt"
  printf '### Task 2 — a task\n\n- **Dependencies:** Task 9\n\n### task 3 — miscased\n\n- **Dependencies:** none\n\n'
  printf '### Task 9 — a task\n\n- **Dependencies:** Task 1\n\n'
} >>"$r/specs/alpha/tasks.md"
seal "$r"
pick "$r" alpha
answers "a fenced example and a later mention are not the task's line" 1 0
landed "$r" alpha/1
pick "$r" alpha
answers "a miscased heading does not lend its line to the task above" 9 0

# --- A line that can be read two ways ----------------------------------------
# started <repo>: Task 1 of alpha is in progress, so only Task 2 can be offered.
started() {
  gitc "$1" checkout -q -b planwright/alpha/task-1
  gitc "$1" commit -q --allow-empty -m "started"
  gitc "$1" checkout -q main
}
# held_by <dir> <label> <deps>: beta/1 has landed, beta/2 has not; Task 2 with
# that line is not offered.
held_by() {
  r="$tmp/$1"
  plan "$r" alpha
  task "$r" alpha 1 none
  task "$r" alpha 2 "$3"
  plan "$r" beta
  task "$r" beta 1 none
  task "$r" beta 2 none
  seal "$r"
  landed "$r" beta/1
  if [ "$1" = again ]; then started "$r"; else landed "$r" alpha/1; fi
  pick "$r" alpha
  case $GOT in
    2) fail "$2: Task 2 was offered" ;;
    *) ok "$2" ;;
  esac
}
held_by again "a second mention of the field's name does not hide the task before it" 'Task 1 (see **Dependencies:** above)'
held_by colon "a colon after a plan's name still names its task" "none (${bt}beta${bt}: Task 2)"
held_by note "a note inside a parenthetical does not hide the task after it" "none (${bt}beta${bt} Task 1 (hard), Task 2)"
held_by inner "an id after an inner plan's parenthetical is ambiguous" "(cross-spec: ${bt}beta${bt} Task 1 (${bt}beta${bt} Task 1), 1)"
for shape in '###Task 3 — t\n\n' '#### Task 3 — t\n\n' ''; do
  r=$(mktemp -d "$tmp/twice.XXXXXX")
  plan "$r" alpha
  task "$r" alpha 1 none
  # shellcheck disable=SC2059 # the shape is the format, for its \n
  { printf '### Task 2 — a task\n\n- **Dependencies:** Task 1\n\n' && printf "$shape" && printf -- '- **Dependencies:** none\n'; } >>"$r/specs/alpha/tasks.md"
  seal "$r"
  started "$r"
  pick "$r" alpha
  answers "a later dependency line does not replace the task's own (${shape:-same task})" "" 1
done
says "and two in one task are named" "Task 2" "two dependency lines"

r="$tmp/subheading"
plan "$r" alpha
printf '### Task 1 — a task\n\n#### Background\n\nSome words.\n\n- **Dependencies:** none\n\n' >>"$r/specs/alpha/tasks.md"
seal "$r"
pick "$r" alpha
answers "a subheading inside a task does not hide its dependency line" 1 0

held_by between "a note between a plan and its task does not hide the task" "none (${bt}beta${bt} (hard) Task 2)"

r="$tmp/firstline"
plan "$r" alpha
task "$r" alpha 1 none
task "$r" alpha 2 none
task "$r" alpha 3 "Task 1\n- **Dependencies:** Task 2"
chain=$("$SEL" --critical-path "$r/specs/alpha" | tr '\n' ' ')
if [ "$chain" = "1 3 " ]; then
  ok "the critical path reads the dependency line the engine reads"
else
  fail "the critical path took the second dependency line: $chain"
fi

r="$tmp/deeper"
plan "$r" alpha
task "$r" alpha 1 none
printf '### Task 2 — a task\n\n#### Background\n\nSome words.\n\n- **Dependencies:** Task 1\n\n' >>"$r/specs/alpha/tasks.md"
printf '#### Task 3 — too deep\n\n- **Dependencies:** none\n\n' >>"$r/specs/alpha/tasks.md"
seal "$r"
started "$r"
pick "$r" alpha
answers "nor does the selector lose a dependency below a subheading" "" 1
says "a task heading one level too deep is named" "Task 3" "no readable id"

r="$tmp/shallow"
plan "$r" alpha
task "$r" alpha 1 none
printf '#### Task 1 notes\n\nSome words.\n\n### Task 2 — no line of its own\n\n# Task 3 — too shallow\n\n- **Dependencies:** none\n\n' >>"$r/specs/alpha/tasks.md"
seal "$r"
pick "$r" alpha
answers "a task with a subheading that names it is offered" 1 0
case $ERR in
  *"never offered"*) fail "a task that is offered is said never to be: $ERR" ;;
  *) ok "and is not said to be never offered" ;;
esac
started "$r"
pick "$r" alpha
answers "a task does not take the dependency line of a level 1 task heading below it" "" 1
says "that heading is named" "# Task 3" "no readable id"

r="$tmp/title"
plan "$r" "alpha"
sed '1s/.*/# Task 9 picker — Tasks/' "$r/specs/alpha/tasks.md" >"$tmp/titled"
cp "$tmp/titled" "$r/specs/alpha/tasks.md"
task "$r" alpha 1 none
seal "$r"
pick "$r" alpha
answers "a plan whose title reads as a task offers its task" 1 0
case $ERR in
  *"Task 9"*) fail "the plan's title was named as a task heading: $ERR" ;;
  *) ok "and its title is not named as a task heading" ;;
esac

# --- A plan reached through a link -------------------------------------------
r="$tmp/link"
plan "$r" alpha
task "$r" alpha 1 "${bt}beta${bt} Task 1"
plan "$tmp/elsewhere" beta
task "$tmp/elsewhere" beta 1 none
seal "$tmp/elsewhere"
landed "$tmp/elsewhere" beta/1
ln -s "$tmp/elsewhere/specs/beta" "$r/specs/beta"
seal "$r"
pick "$r" alpha
answers "another plan reached through a link is not read" "" 1
says "the link is named" "Task 1" "symbolic link"

# --- A version 1 plan's parked task ------------------------------------------
r="$tmp/v1"
mkdir -p "$r/specs/alpha"
gitc "$r" init -q
{
  printf '# alpha — Tasks\n\n**Status:** Active\n**Format-version:** 1\n\n## Forward plan\n\n'
  printf '### Task 1 — a task\n\n- **Dependencies:** none\n\n## Deferred\n\n'
  printf '### Task 2 — parked\n\n- **Dependencies:** whenever\n'
} >"$r/specs/alpha/tasks.md"
seal "$r"
pick "$r" alpha
answers "a version 1 plan offers its open task" 1 0
case $ERR in
  *"Task 2"*) fail "a version 1 plan's parked task is reported: $ERR" ;;
  *) ok "a version 1 plan's parked task is not reported" ;;
esac

if [ "$failures" -gt 0 ]; then
  echo "FAIL: test-orchestrate-select-holds.sh ($failures failed)" >&2
  exit 1
fi
echo "PASS: test-orchestrate-select-holds.sh"
