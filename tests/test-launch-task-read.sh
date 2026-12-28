#!/bin/bash
# Tests for scripts/launch-task-read.sh: a plan's status and its tasks are read
# from the default branch alone, and what cannot be read is said to be unread
# (core-rewrite REQ-G1.17).
#
# Runs standalone under /bin/bash (the bash 3.2 floor).

# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}
ok() { printf 'ok: %s\n' "$1"; }
TAB=$(printf '\t')

tmp=$(mktemp -d "${TMPDIR:-/tmp}/launch-task-read.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
P="$tmp/primary"
export PLANWRIGHT_DISPATCH_FETCH_TTL=0 PLANWRIGHT_DISPATCH_FETCH_RETRIES=0 PLANWRIGHT_DISPATCH_FETCH_STATE_DIR="$tmp/fetch"

# A forge that answers and holds no pull request.
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

gitc() { git -C "$P" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }

# plan <spec> <status>: a plan of two tasks, the second after the first.
plan() {
  mkdir -p "$P/specs/$1"
  for f in requirements design test-spec tasks; do
    printf '# %s %s\n\n**Status:** %s\n**Format-version:** 2\n\nBody.\n' "$1" "$f" "$2" >"$P/specs/$1/$f.md"
  done
  printf '\n## Tasks\n\n### Task 1 — One\n\n- **Dependencies:** none\n- **Estimated effort:** 1 day\n\n### Task 2.1 — Two\n\n- **Dependencies:** Task 1\n- **Estimated effort:** 1 day\n' \
    >>"$P/specs/$1/tasks.md"
}
push() {
  gitc add -A
  gitc commit -q --allow-empty -m "${1:-change}"
  gitc push -q origin main 2>/dev/null
}

git -c init.defaultBranch=main init -q --bare "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$P" 2>/dev/null
gitc checkout -q -B main
plan demo Ready
plan other Draft
plan torn 'Ready, or so'
push
gitc remote set-head origin main

# reads <what> <exit> <lines> <args>...
reads() {
  r_what=$1 r_rc=$2 r_want=$3
  shift 3
  RC=0
  OUT=$(cd "$tmp" && /bin/bash "$repo_root/scripts/launch-task-read.sh" "$@" 2>"$tmp/err") || RC=$?
  [ "$RC" = "$r_rc" ] && [ "$OUT" = "$r_want" ] && ok "$r_what" || fail "$r_what: exit $RC, '$OUT', $(cat "$tmp/err")"
}
yes="signed${TAB}yes"

reads "a Ready plan's tasks are unfinished" 0 "$yes
task${TAB}1${TAB}unfinished
task${TAB}2.1${TAB}unfinished" "$P" demo 1 2.1
reads "a Draft plan is not signed" 0 "signed${TAB}no" "$P" other 1
reads "a status in no known form is unread" 1 "unreadable${TAB}the status of torn could not be read" "$P" torn 1
reads "a plan that is nowhere is unread" 1 "unreadable${TAB}no plan named gone is on the default branch" "$P" gone 1
reads "a task the plan does not have is unread" 1 "$yes
unreadable${TAB}demo has no task 9" "$P" demo 9
for args in "demo" "../demo 1" "flight 1" "demo 1;x" "demo 1.2.3" "--in-flight 1"; do
  # shellcheck disable=SC2086 # split into the arguments they are
  reads "'$args' is a usage error" 2 "" "$P" $args
done

reads "nor are the tasks in flight, with such a plan among them" 1 "unreadable${TAB}the status of torn could not be read" "$P" --in-flight
rm -rf "$P/specs/torn"
push

# The branch a launch stands on says nothing of its own plan.
gitc worktree add -q -b planwright/demo/task-1 "$tmp/wt" >/dev/null 2>&1
sed 's/Ready/Draft/' "$P/specs/demo/requirements.md" >"$tmp/wt/specs/demo/requirements.md"
git -C "$tmp/wt" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -a -m "work

Planwright-Task: demo/1"
reads "a branch's own status and completion are not read" 0 "$yes
task${TAB}1${TAB}unfinished" "$tmp/wt" demo 1
gitc branch planwright/demo/task-1-7 main
reads "the task in flight is listed with its branch, one that holds no work left out" 0 "in-flight${TAB}demo${TAB}1${TAB}$P${TAB}planwright/demo/task-1" "$P" --in-flight

# A plan the default branch holds, whose status this script's own git cannot show.
real_git=$(command -v git)
cat >"$tmp/bin/git" <<STUB
#!/bin/sh
case " \$* " in
  *" show "*:specs/demo/requirements.md*)
    case \$({ ps -ww -o args= -p "\$PPID" || tr '\\000' ' ' <"/proc/\$PPID/cmdline"; } 2>/dev/null) in
      */scripts/launch-task-read.sh*) exit 128 ;;
    esac
    ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$tmp/bin/git"
reads "a plan that is there and cannot be shown is unread" 1 "unreadable${TAB}the default branch could not be read for demo" "$P" demo 1
reads "and is not left out of what is in flight" 1 "unreadable${TAB}the default branch could not be read for demo" "$P" --in-flight
rm -f "$tmp/bin/git"

gitc branch planwright/demo/task-1-2.1 planwright/demo/task-1
reads "and with both where two hold its id, the bundle's other task with it" 0 "in-flight${TAB}demo${TAB}1${TAB}$P${TAB}planwright/demo/task-1 planwright/demo/task-1-2.1
in-flight${TAB}demo${TAB}2.1${TAB}$P${TAB}planwright/demo/task-1-2.1" "$P" --in-flight

# A caller whose environment points git at another repository, whose default
# branch holds the plan as a draft. That repository is its own origin.
decoy="$tmp/decoy"
git clone -q "$tmp/origin.git" "$decoy" 2>/dev/null
plan demo Draft
cp "$P/specs/demo/"* "$decoy/specs/demo/"
plan demo Ready
git -C "$decoy" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -a -m draft
git -C "$decoy" remote set-url origin "$decoy"
git -C "$decoy" fetch -q origin
GIT_DIR="$decoy/.git" reads "the repository read is the directory's, whatever the caller's git variables name" 0 "$yes
task${TAB}1${TAB}unfinished" "$P" demo 1
git clone -q "$tmp/origin.git" "$tmp/other-checkout" 2>/dev/null
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$decoy.insteadOf" GIT_CONFIG_VALUE_0="$tmp/origin.git" \
  reads "and so is its remote" 0 "$yes
task${TAB}1${TAB}unfinished" "$tmp/other-checkout" demo 1

# Another ref under the default branch's short name.
gitc tag origin/main planwright/demo/task-1
gitc branch origin/main planwright/demo/task-1
reads "the default branch is read, whatever else bears its short name" 0 "$yes
task${TAB}1${TAB}unfinished" "$P" demo 1
gitc tag -d origin/main >/dev/null
gitc branch -q -D origin/main

# An object of the plan replaced in this repository alone.
ready=$(gitc rev-parse refs/remotes/origin/main:specs/demo/requirements.md)
gitc replace "$ready" "$(sed 's/Ready/Draft/' "$P/specs/demo/requirements.md" | gitc hash-object -w --stdin)"
reads "a plan is read as it was committed, whatever replaces its object here" 0 "$yes
task${TAB}1${TAB}unfinished" "$P" demo 1
gitc replace -d "$ready" >/dev/null

plan demo Active
push "merged

Planwright-Task: demo/1"
reads "a merged task is finished, whatever branch is left" 0 "$yes
task${TAB}1${TAB}finished
task${TAB}2.1${TAB}unfinished" "$P" demo 1 2.1
reads "and is not in flight, while what else its bundle's branch names is" 0 "in-flight${TAB}demo${TAB}2.1${TAB}$P${TAB}planwright/demo/task-1-2.1" "$P" --in-flight
gitc branch -q -D planwright/demo/task-1-2.1
gitc branch planwright/demo/task-2.1-1 main
reads "a branch that holds no work puts none in flight" 0 "" "$P" --in-flight

# A forge that does not answer.
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/gh"
reads "with the forge silent, whether a task is finished is unread" 1 "$yes
unreadable${TAB}whether demo task 2.1 is finished could not be read from the forge" "$P" demo 2.1
reads "and so is which are in flight" 1 "unreadable${TAB}which tasks of demo are in flight could not be read from the forge" "$P" --in-flight
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/gh"

# A plan the default branch holds and the primary checkout does not yet.
git clone -q "$tmp/origin.git" "$tmp/far" 2>/dev/null
farc() { git -C "$tmp/far" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }
cp -R "$P/specs/demo" "$tmp/far/specs/late"
farc add -A
farc commit -q -m late
farc push -q origin main 2>/dev/null
reads "a plan the primary checkout does not hold, on whose tasks no branch works, is no hindrance" 0 "" "$P" --in-flight
farc checkout -q -b planwright/late/task-1
farc commit -q --allow-empty -m work
farc push -q origin planwright/late/task-1 2>/dev/null
reads "with a branch that does, it is unread" 1 \
  "unreadable${TAB}late is on the default branch and not in $P, so which of its tasks are in flight could not be read; bring that checkout up to date" "$P" --in-flight
farc push -q origin :planwright/late/task-1 2>/dev/null
gitc update-ref -d refs/remotes/origin/planwright/late/task-1
gitc pull -q origin main 2>/dev/null

chmod 000 "$P/specs"
if [ -r "$P/specs" ]; then
  echo "skip: plans that cannot be listed: this user still lists them under mode 000"
else
  reads "plans that cannot be listed are unread" 1 "unreadable${TAB}the plans in $P/specs could not be listed" "$P" --in-flight
fi
chmod 755 "$P/specs"

git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/nowhere
gitc remote set-head origin -d
gitc checkout -q --detach
RC=0
OUT=$(cd "$tmp" && /bin/bash "$repo_root/scripts/launch-task-read.sh" "$P" --in-flight 2>&1) || RC=$?
[ "$RC" = 1 ] && case $OUT in "unreadable${TAB}the default branch could not be read"*) true ;; *) false ;; esac \
  && ok "with no default branch to read a plan at, it is unread" || fail "no default branch: exit $RC, '$OUT'"
git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main
gitc remote set-head origin main
gitc checkout -q main

mv "$tmp/origin.git" "$tmp/away.git"
reads "with the remote gone, what was last fetched is read" 0 "$yes
task${TAB}1${TAB}finished" "$P" demo 1
gitc remote remove origin
reads "with no remote, the primary checkout's branch is" 0 "$yes
task${TAB}2.1${TAB}unfinished" "$P" demo 2.1
gitc tag main planwright/demo/task-1
reads "and is so beside a tag of its name" 0 "$yes
task${TAB}2.1${TAB}unfinished" "$P" demo 2.1
gitc tag -d main >/dev/null
reads "a directory in no repository is unread" 1 "unreadable${TAB}the primary checkout of $tmp did not resolve" "$tmp" demo 1

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-launch-task-read"
