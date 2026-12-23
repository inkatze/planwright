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

if [ "$failures" -gt 0 ]; then
  echo "FAIL: test-orchestrate-select-holds.sh ($failures failed)" >&2
  exit 1
fi
echo "PASS: test-orchestrate-select-holds.sh"
