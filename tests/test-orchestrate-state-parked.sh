#!/bin/bash
# Tests for the parked state of scripts/orchestrate-state.sh: a task branch
# whose only change is its own task's Awaiting input entry holds no place and
# is not picked, and any other branch with commits reads as in progress.
#
# One fixture repository, one branch per case, so one derivation answers most
# of them. Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH
# Fixture git calls must reach the fixtures, never a repository that a git
# hook's variables name.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# The fixtures write loose refs and SHA-1 ids by hand.
export GIT_DEFAULT_REF_FORMAT=files GIT_DEFAULT_HASH=sha1
S="$here/../scripts"
STATE="$S/orchestrate-state.sh"
TAB=$(printf '\t')

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$STATE" ] || fail "scripts/orchestrate-state.sh missing or not executable"

# No automatic maintenance: a pack would hold a second copy of the objects that
# some cases take away.
gitc() {
  repo_arg="$1"
  shift
  git -C "$repo_arg" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main \
    -c gc.auto=0 -c maintenance.auto=false "$@"
}

# assert_task <output> <id> <state> <evidence> <case>
assert_task() {
  got=$(printf '%s\n' "$1" | awk -F"$TAB" -v i="$2" '$1 == "task" && ($2 "") == (i "") { print $3 ":" $4; exit }')
  [ "$got" = "$3:$4" ] || fail "$5: task $2 derived '$got', expected '$3:$4'"
}

# why_of <output> <id>: what the parked task's dep-hold record says.
why_of() {
  printf '%s\n' "$1" | awk -F"$TAB" -v i="$2" '$1 == "dep-hold" && ($2 "") == (i "") && $3 == "parked" { print $5; exit }'
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"

# new_repo <dir> <task id>...: a version 2 bundle with these tasks on main.
# Task 3's entry is on main already.
new_repo() {
  nr_dir=$1
  shift
  mkdir -p "$nr_dir/specs/demo"
  gitc "$nr_dir" init -q
  {
    printf '# Demo — Tasks\n\n**Status:** Ready\n**Format-version:** 2\n'
    printf '**Execution:** derived — see the status render\n\n## Tasks\n'
    for nr_id in "$@"; do
      printf '\n### Task %s — a task\n\n- **Dependencies:** none\n- **Estimated effort:** half day\n' "$nr_id"
    done
    printf '\n## Awaiting input\n\n%s\n\n## Deferred\n\n(none yet)\n\n## Out of scope\n\n(none yet)\n' "$MAIN_ENTRIES"
  } >"$nr_dir/specs/demo/tasks.md"
  echo code >"$nr_dir/code.txt"
  gitc "$nr_dir" add -A
  gitc "$nr_dir" commit -q -m "base: spec bundle"
}

# edit <awk program>: rewrite the bundle's tasks.md through awk.
edit() {
  awk "$1" "$tasks" >"$tmp/edited"
  cat "$tmp/edited" >"$tasks"
}

# add_entry <text>: put a bullet at the end of the Awaiting input section, in
# place of its `(none yet)` line when it has one.
add_entry() {
  TEXT=$1 awk '
    /^## / { if (on) print ENVIRON["TEXT"] "\n"; on = ($0 == "## Awaiting input") }
    on && $0 == "(none yet)" { getline; next }
    { print }' "$tasks" >"$tmp/edited"
  cat "$tmp/edited" >"$tasks"
}

on_branch() { gitc "$repo" checkout -q -b "planwright/demo/task-$1" main; }
save() {
  gitc "$repo" add -A
  gitc "$repo" commit -q -m "$1"
}

# The helper that compares two checkouts' repositories, under the engine's shell.
mkdir "$tmp/plain" "$tmp/plain-repo"
gitc "$tmp/plain-repo" init -q
helper=$(grep '^git_common() ' "$STATE") || fail "the engine has no git_common"
if got=$(GIT_CEILING_DIRECTORIES=$tmp /bin/sh -c "$helper; git_common \"\$1\"" sh "$tmp/plain"); then
  fail "a directory outside any repository has the git directory '$got'"
fi
got=$(/bin/sh -c "$helper; git_common \"\$1\"" sh "$tmp/plain-repo") || fail "a repository has no git directory"
[ "$got" = "$(cd "$tmp/plain-repo/.git" && pwd -P)" ] || fail "a repository has the git directory '$got'"
echo "ok: a repository names its git directory, and a directory outside any names none"

# ---------------------------------------------------------------------------
# 1. The limit counts units at work: a parked one leaves its place free.
# ---------------------------------------------------------------------------
MAIN_ENTRIES='(none yet)'
new_repo "$repo" 1 2
on_branch 1
add_entry '- **Task 1** — which shape should the record take?'
save "park task 1"
gitc "$repo" checkout -q main
mkdir -p "$repo/.claude"
echo .claude/ >>"$repo/.git/info/exclude"
printf 'max_parallel_units: 1\nfleet_max_parallel_units: 1\n' >"$repo/.claude/planwright.local.yml"

out=$("$STATE" "$spec")
assert_task "$out" 1 parked awaiting-input "a branch with only its own entry"
[ "$(printf '%s\n' "$out" | awk -F"$TAB" '$1 == "dep-hold" { print $4 }')" = - ] || fail "the parked record names a line of tasks.md"
# The render reads the stored status from a file no other case needs.
printf '# Demo\n\n**Status:** Ready\n**Format-version:** 2\n' >"$spec/requirements.md"
"$S/spec-status.sh" "$spec" >"$tmp/render" 2>"$tmp/err" || fail "the render failed: $(cat "$tmp/err")"
rm -f "$spec/requirements.md"
grep -q '^note: task 1 is held: it is parked under Awaiting input on its branch: which shape' "$tmp/render" \
  || fail "the render does not name the parked task without a line: $(cat "$tmp/render")"
[ "$(why_of "$out" 1)" = "it is parked under Awaiting input on its branch: which shape should the record take?" ] \
  || fail "the parked record does not give the reason: $(why_of "$out" 1)"
got=$("$S/orchestrate-meta-select.sh" "$spec" 2>"$tmp/err") || fail "a parked task holds the only place: $(cat "$tmp/err")"
[ "$got" = "$spec${TAB}2" ] || fail "with one place and task 1 parked, '$got' was picked instead of task 2"
echo "ok: a parked task leaves its place to the next ready one"

got=$("$S/orchestrate-select.sh" "$spec" 2>"$tmp/err") || fail "nothing was picked beside a parked task"
[ "$got" = 2 ] || fail "'$got' was picked instead of task 2"
grep -q 'tasks.md: Task 1: it is parked under Awaiting input on its branch: which shape' "$tmp/err" \
  || fail "the selector does not say why task 1 waits: $(cat "$tmp/err")"
rc=0
got=$("$S/orchestrate-select.sh" --task 1 "$spec" 2>"$tmp/err") || rc=$?
[ "$rc:$got" = 1: ] || fail "the parked task was offered by name (exit $rc, '$got')"
grep -q 'Task 1 is not ready: it is parked under Awaiting input on its branch' "$tmp/err" \
  || fail "the named parked task is refused without its reason: $(cat "$tmp/err")"
gitc "$repo" checkout -q -b planwright/demo/task-2 main
echo more >>"$repo/code.txt"
save "task 2 work"
gitc "$repo" checkout -q main
rc=0
got=$("$S/orchestrate-select.sh" "$spec" 2>/dev/null) || rc=$?
[ "$rc:$got" = 1: ] || fail "with nothing else ready the parked task was picked (exit $rc, '$got')"
rc=0
"$S/orchestrate-meta-select.sh" "$spec" >"$tmp/meta" 2>"$tmp/err" || rc=$?
[ "$rc" -eq 1 ] || fail "with the place taken: exit $rc, expected 1"
grep -q 'fleet at bound (1/1 in progress)' "$tmp/err" || fail "a branch with work does not hold its place: $(cat "$tmp/err")"
echo "ok: a parked task is never picked, and the selector says why"

gitc "$repo" branch -q -D planwright/demo/task-1
assert_task "$("$STATE" "$spec")" 1 ready deps-met "a parked task whose branch was deleted"
echo "ok: a parked task is ready again once its branch is gone"

# ---------------------------------------------------------------------------
# 2. Which branches read as parked, and which do not.
# ---------------------------------------------------------------------------
repo="$tmp/cases"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
MAIN_ENTRIES='- **Task 3** — an older question
- **Task 90** — a question of another task
  over two lines'
new_repo "$repo" 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 1.1 1.10 90

on_branch 1
add_entry '- **Task 1** — first line
  second line'
save "park, two lines, beside another entry"
on_branch 2
add_entry '- **Task 2** — early wording'
save "park"
edit '{ sub(/early wording/, "final wording"); print }'
save "reword"
on_branch 3
edit '{ sub(/an older question/, "a newer question"); print }'
save "change the entry main has"
on_branch 4
add_entry '- **Task 4** — question'
echo more >>"$repo/code.txt"
save "entry and another file"
on_branch 5
add_entry '- **Task 90** — question'
save "another task's entry"
on_branch 6
add_entry '- **Task 6** — question'
edit '{ sub(/over two lines/, "over two changed lines"); print }'
save "own entry and a change to another's"
on_branch 7
add_entry '- **Task 7** — question'
edit '/^### Task 7 / { on = 1 } on && /half day/ { sub(/half day/, "2 days"); on = 0 } { print }'
save "entry and a change to the task's own block"
on_branch 8
add_entry '- **Task 8** — question'
chmod +x "$tasks"
save "entry and a mode change"
on_branch 9
edit '/^## Deferred/ { print; print ""; print "- **Task 9** — later"; getline; getline; next } { print }'
save "an entry under Deferred"
on_branch 10
# shellcheck disable=SC2016 # literal Markdown backticks
add_entry '```
- **Task 10** — an example
```'
save "a fenced example"
on_branch 11
gitc "$repo" commit -q --allow-empty -m "no change at all"
on_branch 12
add_entry '- **Task 12** — one'
add_entry '- **Task 12** — two'
save "two entries of one task"
on_branch 13
add_entry '- **Task 13.1** — question'
save "the entry of a task whose id starts alike"
on_branch 1.1
add_entry '- **Task 1.1** — dotted'
save "park a dotted id"
on_branch 1.10
add_entry '- **Task 1.10** — ten'
save "park an id that is the same number"
on_branch 14
add_entry '- **Task 14** — question'
edit '{ print } /^\*\*Status:\*\*/ { print "**Last reviewed:** 2026-12-25" }'
save "entry and a header line"
on_branch 15
gitc "$repo" mv specs/demo/tasks.md specs/demo/moved.md
save "the bundle's file renamed"
gitc "$repo" checkout -q --orphan planwright/demo/task-16 main
add_entry '- **Task 16** — question'
save "no history shared with main"
on_branch 17
add_entry '- **Task 17** — question'
save "entry"
on_branch 18
add_entry '- **Task 18** — question'
save "entry of a task that main completes"
on_branch 19
add_entry '- **Task 19** — question'
save "entry of a task dispatched just now"
on_branch 20
add_entry '- **Task 20** — question'
save "entry"
on_branch 21
edit '{ print } /over two lines/ { print "" }'
save "a blank line"
on_branch 22
add_entry "- **Task 22** — $(printf 'ring\007 and \033[31mred\177')"
save "control bytes in the entry"
on_branch 23
add_entry "- **Task 23** — $(printf '\007\033')"
save "nothing else in it"
gitc "$repo" checkout -q main
gitc "$repo" commit -q --allow-empty -m "task 18" -m "Planwright-Task: demo/18"
echo .orchestrate/ >>"$repo/.git/info/exclude"
mkdir -p "$spec/.orchestrate/markers"
date +%s >"$spec/.orchestrate/markers/19"
echo 1000000000 >"$spec/.orchestrate/markers/20"
lost=$(gitc "$repo" rev-parse planwright/demo/task-17:specs/demo/tasks.md)
rm -f "$repo/.git/objects/$(printf '%s' "$lost" | cut -c1-2)/$(printf '%s' "$lost" | cut -c3-)"
if gitc "$repo" cat-file -e "$lost" 2>/dev/null; then fail "fixture: the lost object is still there"; fi

out=$("$STATE" "$spec")
assert_task "$out" 1 parked awaiting-input "an entry of two lines beside another"
[ "$(why_of "$out" 1)" = "it is parked under Awaiting input on its branch: first line second line" ] \
  || fail "a reason over two lines is cut: $(why_of "$out" 1)"
assert_task "$out" 2 parked awaiting-input "an entry over two commits"
[ "$(why_of "$out" 2)" = "it is parked under Awaiting input on its branch: final wording" ] \
  || fail "the reason is not the branch's last: $(why_of "$out" 2)"
assert_task "$out" 3 parked awaiting-input "a change to the entry main has"
assert_task "$out" 1.1 parked awaiting-input "a dotted id"
[ "$(why_of "$out" 1.1)" = "it is parked under Awaiting input on its branch: dotted" ] \
  || fail "task 1.1 gives the reason: $(why_of "$out" 1.1)"
[ "$(why_of "$out" 1.10)" = "it is parked under Awaiting input on its branch: ten" ] \
  || fail "task 1.10 gives the reason: $(why_of "$out" 1.10)"
assert_task "$out" 20 parked awaiting-input "a plain entry beside a stale marker"
[ "$(why_of "$out" 22)" = "it is parked under Awaiting input on its branch: ring and [31mred" ] \
  || fail "a reason with control bytes reads '$(why_of "$out" 22)'"
assert_task "$out" 23 parked awaiting-input "an entry of control bytes alone"
[ "$(why_of "$out" 23)" = "it is parked under Awaiting input on its branch: (unprintable)" ] \
  || fail "a reason of control bytes alone reads '$(why_of "$out" 23)'"
echo "ok: a branch with only its own entry, new or changed, reads as parked with its reason"

for case_line in "4:another file" "5:another task's entry" "6:a change to another's entry" \
  "7:a change to the task's block" "8:a mode change" "9:an entry under Deferred" "10:a fenced example" \
  "11:no change" "12:two entries" "13:a task whose id starts alike" "14:a header line" \
  "15:the file renamed" "16:no merge base" "17:a branch that cannot be read" "21:only a blank line"; do
  assert_task "$out" "${case_line%%:*}" in-progress branch-commits "${case_line#*:}"
  [ -z "$(why_of "$out" "${case_line%%:*}")" ] || fail "${case_line#*:}: a parked record beside in progress"
done
echo "ok: any other branch with commits, and one that cannot be read, reads as in progress"

assert_task "$out" 18 completed trailer "completion evidence beside an entry"
assert_task "$out" 19 in-progress branch-commits "a fresh marker beside an entry"
echo "ok: completion and a fresh dispatch marker outrank the entry"

out=$(PLANWRIGHT_BASE_REF=$(gitc "$repo" rev-parse main) "$STATE" "$spec")
assert_task "$out" 20 parked awaiting-input "a base given as a commit"
assert_task "$out" 4 in-progress branch-commits "an entry and another file, a base given as a commit"
echo "ok: a base given as a commit reads the same state"

# From a linked worktree the bundle's path in the tree is the same.
gitc "$repo" worktree add -q "$tmp/linked" -b other main
assert_task "$("$STATE" "$tmp/linked/specs/demo")" 1 parked awaiting-input "from a linked worktree"
echo "ok: a linked worktree reads the same state"

# A spec root whose name git quotes by default reads the same.
gitc "$repo" checkout -q -b accented planwright/demo/task-20
gitc "$repo" mv specs "sp$(printf '\303\251')cs"
gitc "$repo" commit -q -m "the spec root renamed"
gitc "$repo" checkout -q -b planwright/demo/task-90
tasks="$repo/sp$(printf '\303\251')cs/demo/tasks.md"
edit '{ sub(/a question of another task/, "a reworded question"); print }'
save "reword"
gitc "$repo" checkout -q accented
assert_task "$(PLANWRIGHT_BASE_REF=accented "$STATE" "${tasks%/tasks.md}")" 90 parked awaiting-input "a spec root outside ASCII"
echo "ok: a spec root outside ASCII reads the same state"

# ---------------------------------------------------------------------------
# 3. Remote branches, a base behind its remote, and pull requests.
# ---------------------------------------------------------------------------
repo="$tmp/remote"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
MAIN_ENTRIES='(none yet)'
new_repo "$repo" 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17
gitc "$repo" remote add origin https://example.invalid/demo.git
track() { gitc "$repo" update-ref "refs/remotes/origin/$1" "$2"; }

on_branch 1
add_entry '- **Task 1** — pushed from elsewhere'
save "park"
track planwright/demo/task-1 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -D planwright/demo/task-1

on_branch 2
add_entry '- **Task 2** — question'
save "park"
echo more >>"$repo/code.txt"
save "work"
track planwright/demo/task-2 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -f planwright/demo/task-2 planwright/demo/task-2~1

on_branch 3
echo upstream >>"$repo/code.txt"
save "main moves on the remote"
track main HEAD
add_entry '- **Task 3** — question'
save "park"
gitc "$repo" checkout -q main

on_branch 4
add_entry '- **Task 4** — question'
save "park"
track planwright/demo/task-4 HEAD
gitc "$repo" checkout -q main

on_branch 5
add_entry '- **Task 5** — question'
save "park"
track planwright/demo/task-5 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -D planwright/demo/task-5

on_branch 6
add_entry '- **Task 6** — question'
save "park"
track planwright/demo/task-6 HEAD
echo more >>"$repo/code.txt"
save "work not pushed"
gitc "$repo" checkout -q main

on_branch 7
add_entry '- **Task 7** — question'
save "park"
gitc "$repo" checkout -q main

# A tag of the branch's name, which git takes first when only the name is given.
on_branch 8
add_entry '- **Task 8** — question'
save "park"
track planwright/demo/task-8 HEAD
echo more >>"$repo/code.txt"
save "work not pushed"
gitc "$repo" checkout -q main
gitc "$repo" update-ref refs/tags/planwright/demo/task-8 main
on_branch 9
add_entry '- **Task 9** — question'
save "park"
track planwright/demo/task-9 HEAD
gitc "$repo" update-ref refs/tags/planwright/demo/task-9 HEAD
echo more >>"$repo/code.txt"
save "work not pushed"

on_branch 10
add_entry '- **Task 10** — question'
save "park"

# A copy without a commit of its own says nothing against the other one.
on_branch 11
add_entry '- **Task 11** — question'
save "park"
track planwright/demo/task-11 main
on_branch 12
add_entry '- **Task 12** — question'
save "park"
track planwright/demo/task-12 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -f planwright/demo/task-12 main

on_branch 13
add_entry '- **Task 13** — wording pushed'
save "park"
track planwright/demo/task-13 HEAD
edit '{ sub(/wording pushed/, "wording here"); print }'
save "reword"
gitc "$repo" checkout -q main

gitc "$repo" branch planwright/demo/task-14 main
track planwright/demo/task-14 main

# Commits that only origin's main has: on the local copy they still count, as
# they do for any branch here, and on origin's they are not the branch's own.
on_branch 15
add_entry '- **Task 15** — question'
save "park"
track planwright/demo/task-15 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -f planwright/demo/task-15 refs/remotes/origin/main
on_branch 16
add_entry '- **Task 16** — question'
save "park"
track planwright/demo/task-16 refs/remotes/origin/main
on_branch 17
add_entry '- **Task 17** — question'
save "park"
gitc "$repo" update-ref refs/remotes/fork/planwright/demo/task-17 refs/remotes/origin/main
gitc "$repo" checkout -q main

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
case " \$* " in *" --state merged "*)
  printf '%s\n' '12${TAB}MERGED${TAB}false${TAB}main${TAB}Planwright-Task: demo/10'
  exit 0
  ;;
esac
printf '%s\n' 'planwright/demo/task-14${TAB}OPEN${TAB}11${TAB}${TAB}main' 'planwright/demo/task-4${TAB}OPEN${TAB}8${TAB}${TAB}main' 'planwright/demo/task-5${TAB}OPEN${TAB}9${TAB}${TAB}main' 'planwright/demo/task-7${TAB}MERGED${TAB}10${TAB}2026-12-20T00:00:00Z${TAB}main'
EOF
chmod +x "$tmp/bin/gh"
out=$(PATH="$tmp/bin:$PATH" "$STATE" "$spec")
assert_task "$out" 1 parked awaiting-input "a parked branch only origin has"
[ "$(why_of "$out" 1)" = "it is parked under Awaiting input on its branch: pushed from elsewhere" ] \
  || fail "a parked branch only origin has gives no reason"
assert_task "$out" 2 in-progress branch-commits "work on origin's copy of a parked branch"
assert_task "$out" 3 parked awaiting-input "a local base behind its remote"
assert_task "$out" 4 parked awaiting-input "an open pull request with only the entry"
assert_task "$out" 5 parked awaiting-input "the same with the branch only on origin"
assert_task "$out" 6 in-progress branch-commits "local work beyond a pushed entry"
assert_task "$out" 7 completed pr-merged "a merged pull request beside an entry"
assert_task "$out" 8 in-progress branch-commits "local work under a tag of the branch's name"
assert_task "$out" 9 in-progress branch-commits "local work under a tag on the entry alone"
assert_task "$out" 10 completed pr-body "a merged pull request that names the task beside an entry"
assert_task "$out" 11 parked awaiting-input "origin's copy without a commit"
assert_task "$out" 12 parked awaiting-input "a local copy without a commit"
[ "$(why_of "$out" 13)" = "it is parked under Awaiting input on its branch: wording here" ] \
  || fail "the reason is not the local copy's: $(why_of "$out" 13)"
assert_task "$out" 14 in-progress pr-open "an open pull request without a commit, after a parked task"
assert_task "$out" 15 in-progress branch-commits "a local copy with commits that only origin's main has"
assert_task "$out" 16 parked awaiting-input "origin's copy with the same commits"
assert_task "$out" 17 parked awaiting-input "another remote's copy with the same commits"
echo "ok: each copy of the branch counts, and a base behind its remote does not"

# ---------------------------------------------------------------------------
# 4. A version 1 bundle, two merge bases, and a submodule its settings hide.
# ---------------------------------------------------------------------------
repo="$tmp/v1"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
mkdir -p "$spec"
gitc "$repo" init -q
{
  printf '# Demo — Tasks\n\n**Status:** Ready\n**Format-version:** 1\n\n## Forward plan\n'
  for id in 1 2 3 4; do
    printf '\n### Task %s — a task\n\n- **Dependencies:** none\n- **Estimated effort:** half day\n' "$id"
  done
  printf '\n## Awaiting input\n\n(none yet)\n\n## Deferred\n\n(none yet)\n'
} >"$tasks"
echo code >"$repo/code.txt"
printf '[submodule "sub"]\n\tpath = sub\n\turl = ./sub\n\tignore = all\n' >"$repo/.gitmodules"
mkdir "$repo/sub"
gitc "$repo" add -A
gitc "$repo" update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,sub
gitc "$repo" commit -q -m "base"

on_branch 1
add_entry '- **Task 1** — question'
gitc "$repo" commit -q -a -m "park"
on_branch 2
# shellcheck disable=SC2016 # awk source, not a shell expansion
edit '
  /^### Task 2 / { on = 1 }
  /^### Task 3 / { on = 0 }
  on { block = block $0 "\n"; next }
  $0 == "(none yet)" && block != "" { printf "%s", block; block = ""; next }
  { print }'
gitc "$repo" commit -q -a -m "the block moved under Awaiting input"
on_branch 4
add_entry '- **Task 4** — question'
gitc "$repo" commit -q -a -m "park"
gitc "$repo" update-index --cacheinfo 160000,2222222222222222222222222222222222222222,sub
gitc "$repo" commit -q -m "the submodule moved"

# Main and the branch each join the same two commits, so both are merge bases;
# against the newer one the entry is the branch's only change.
base=$(gitc "$repo" rev-parse main)
same=$(gitc "$repo" rev-parse 'main^{tree}')
gitc "$repo" checkout -q -b side main
echo more >>"$repo/code.txt"
gitc "$repo" commit -q -a -m "scratch"
changed=$(gitc "$repo" rev-parse 'side^{tree}')
newer=$(GIT_COMMITTER_DATE='2020-01-02T00:00:00Z' gitc "$repo" commit-tree -p "$base" -m newer "$same")
older=$(GIT_COMMITTER_DATE='2020-01-01T00:00:00Z' gitc "$repo" commit-tree -p "$base" -m older "$changed")
joined=$(gitc "$repo" commit-tree -p "$newer" -p "$older" -m "main joins" "$changed")
crossed=$(gitc "$repo" commit-tree -p "$older" -p "$newer" -m "branch joins" "$same")
gitc "$repo" update-ref refs/heads/main "$joined"
gitc "$repo" checkout -q -b planwright/demo/task-3 "$crossed"
add_entry '- **Task 3** — question'
gitc "$repo" commit -q -a -m "park"
gitc "$repo" checkout -q main
[ "$(gitc "$repo" merge-base --all main planwright/demo/task-3 | wc -l)" -eq 2 ] || fail "fixture: not two merge bases"

out=$("$STATE" "$spec")
assert_task "$out" 1 parked awaiting-input "a version 1 entry"
assert_task "$out" 2 in-progress branch-commits "a version 1 block moved under Awaiting input"
assert_task "$out" 3 in-progress branch-commits "two merge bases"
assert_task "$out" 4 in-progress branch-commits "a submodule moved beside the entry"
echo "ok: version 1 reads the bullet alone, and two merge bases or a moved submodule read as in progress"

# ---------------------------------------------------------------------------
# 5. A task of another repository, whose tree holds the same path.
# ---------------------------------------------------------------------------
# shellcheck source=tests/lib/two-repo-fixture.sh
. "$here/lib/two-repo-fixture.sh"
TMPDIR=$tmp
export TMPDIR
trf_setup "$S" || fail "fixture: the two repositories could not be set up"
trf_bundle '### Task 1 — a task

- **Dependencies:** none
- **Estimated effort:** half day
- **Repository:** alpha

## Awaiting input

(none yet)

## Deferred

(none yet)'
repo="$TRF/src/alpha"
tasks="$repo/specs/demo/tasks.md"
mkdir -p "$repo/specs/demo"
cp "$TRF_ROOT/demo/tasks.md" "$tasks"
gitc "$repo" add specs
gitc "$repo" commit -q -m "the same path"
on_branch 1
add_entry '- **Task 1** — question'
gitc "$repo" commit -q -a -m "park"
gitc "$repo" checkout -q main
gitc "$TRF/holder" add -A
gitc "$TRF/holder" commit -q -m "bundle"
assert_task "$(trf_env "$STATE" "$TRF_ROOT/demo")" 1 in-progress branch-commits "a repository other than the bundle's"
out=$(trf_env env GIT_DIR="$repo/.git" "$STATE" "$TRF_ROOT/demo")
assert_task "$out" 1 in-progress branch-commits "the same with GIT_DIR naming the task's repository"
echo "ok: a branch of another repository is never read as parked"

# A failed pull request query in one repository says nothing about the next:
# the bundle's own, whose branch only this checkout has, still parks.
repo="$TRF/holder"
tasks="$TRF_ROOT/demo/tasks.md"
trf_git -C "$repo" remote add origin https://example.invalid/acme/holder.git
trf_bundle '### Task 1 — a task

- **Dependencies:** none
- **Estimated effort:** half day
- **Repository:** alpha

### Task 2 — a task

- **Dependencies:** none
- **Estimated effort:** half day

## Awaiting input

(none yet)

## Deferred

(none yet)'
gitc "$repo" commit -q -a -m "a task of the bundle's own repository"
on_branch 2
add_entry '- **Task 2** — question'
gitc "$repo" commit -q -a -m "park"
gitc "$repo" checkout -q main
trf_fail_gh alpha
out=$(cd "$repo" && trf_env "$STATE" "$TRF_ROOT/demo")
printf '%s\n' "$out" | grep -q "^degraded${TAB}repository${TAB}alpha${TAB}" || fail "fixture: the first repository's query did not fail"
assert_task "$out" 2 parked awaiting-input "a branch read after another repository's failed query"
echo "ok: one repository's failed pull request query does not hold another's parked task"
trf_fail_gh holder
gitc "$repo" update-ref refs/remotes/origin/planwright/demo/task-2 planwright/demo/task-2
rc=0
(cd "$repo" && trf_env "$S/spec-status.sh" "$TRF_ROOT/demo") >"$tmp/render" 2>"$tmp/err" || rc=$?
[ "$rc" -eq 3 ] || fail "the render over a failed query exits $rc, expected 3: $(cat "$tmp/err")"
grep -q '^task 2 withheld (evidence unavailable: ' "$tmp/render" || fail "a parked task keeps its row beside withheld evidence: $(cat "$tmp/render")"
grep -q '^note: task 2 is held: it is parked under Awaiting input on its branch: question' "$tmp/render" \
  || fail "withheld evidence hides the parked task's note: $(cat "$tmp/render")"
echo "ok: withheld evidence replaces a parked task's row and keeps its note"

# ---------------------------------------------------------------------------
# 6. Work may sit in a copy of the branch that is not here, or not readable.
# ---------------------------------------------------------------------------
repo="$tmp/doubt"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
MAIN_ENTRIES='(none yet)'
new_repo "$repo" 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17
gitc "$repo" remote add origin https://example.invalid/demo.git

for id in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do
  on_branch "$id"
  add_entry "- **Task $id** — question"
  save "park"
  case $id in 3 | 4 | 5 | 6 | 8 | 10 | 11 | 13 | 14 | 15) track "planwright/demo/task-$id" HEAD ;; esac
  case $id in
    6 | 7)
      echo more >>"$repo/code.txt"
      save "work"
      ;;
  esac
  gitc "$repo" checkout -q main
done
gitc "$repo" branch -q -D planwright/demo/task-5
worked=$(gitc "$repo" commit-tree -p planwright/demo/task-15 -m "work" "planwright/demo/task-7^{tree}")
lost_tip() {
  lt_id=$(gitc "$repo" rev-parse --verify "$1")
  rm -f "$repo/.git/objects/$(printf '%s' "$lt_id" | cut -c1-2)/$(printf '%s' "$lt_id" | cut -c3-)"
  if gitc "$repo" cat-file -e "$lt_id" 2>/dev/null; then fail "fixture: the lost commit of $1 is still there"; fi
}
track planwright/demo/task-7 refs/heads/planwright/demo/task-7
gitc "$repo" update-ref refs/heads/planwright/demo/task-7 refs/heads/planwright/demo/task-7~1
lost_tip refs/heads/planwright/demo/task-6
lost_tip refs/remotes/origin/planwright/demo/task-7
echo unreadable >"$repo/.git/refs/heads/planwright/demo/task-8"
# Git warns about a ref that holds the null id, and lists the others.
echo 0000000000000000000000000000000000000000 >"$repo/.git/refs/remotes/origin/planwright/demo/task-16"
gitc "$repo" symbolic-ref refs/heads/planwright/demo/task-11 refs/heads/gone
gitc "$repo" symbolic-ref refs/remotes/origin/planwright/demo/task-12 refs/remotes/origin/gone
gitc "$repo" branch other-name planwright/demo/task-17
gitc "$repo" symbolic-ref refs/heads/planwright/demo/task-17 refs/heads/other-name
# Three that git cannot follow: to itself, to no valid name, and through more
# refs than it reads, with work at the end.
echo 'ref: refs/heads/planwright/demo/task-13' >"$repo/.git/refs/heads/planwright/demo/task-13"
echo 'ref: refs/heads/../x' >"$repo/.git/refs/heads/planwright/demo/task-14"
gitc "$repo" update-ref refs/heads/step-0 "$worked"
for id in 1 2 3 4 5 6 7 8; do
  echo "ref: refs/heads/step-$((id - 1))" >"$repo/.git/refs/heads/step-$id"
done
echo 'ref: refs/heads/step-8' >"$repo/.git/refs/heads/planwright/demo/task-15"

cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
[ ! -e "$tmp/gh-fails" ] || exit 1
case " \$* " in *" --state merged "*) exit 0 ;; esac
row() { printf 'planwright/demo/task-%s\t%s\t%s\t\t%s\n' "\$@"; }
row 1 OPEN 21 main
row 2 MERGED 22 release
row 3 MERGED 23 release
row 4 CLOSED 24 main
row 5 MERGED 25 release
EOF
out=$(PATH="$tmp/bin:$PATH" "$STATE" "$spec" 2>/dev/null)
assert_task "$out" 1 in-progress branch-commits "an open pull request whose branch on origin is not here"
assert_task "$out" 2 in-progress branch-commits "a pull request merged elsewhere"
assert_task "$out" 3 in-progress branch-commits "the same with origin's copy here"
assert_task "$out" 4 in-progress branch-commits "a closed pull request"
assert_task "$out" 5 in-progress pr-merged-elsewhere "one merged elsewhere with the branch only on origin"
for record in "merged-elsewhere${TAB}2${TAB}22" "merged-elsewhere${TAB}3${TAB}23" \
  "closed-pr${TAB}4${TAB}24" "merged-elsewhere${TAB}5${TAB}25"; do
  printf '%s\n' "$out" | grep -qxF -- "$record" || fail "the record '$record' is missing"
done
echo "ok: a pull request parks nothing unless it is open and origin's copy is here"

assert_task "$out" 6 in-progress remote-branch-commits "a local copy whose commit is lost"
assert_task "$out" 7 in-progress branch-commits "origin's copy with its commit lost"
assert_task "$out" 8 in-progress remote-branch-commits "a local copy git cannot read"
assert_task "$out" 9 parked awaiting-input "a local copy alone, no pull request"
assert_task "$out" 10 parked awaiting-input "two readable copies, no pull request"
assert_task "$out" 11 in-progress remote-branch-commits "a local copy that names a ref which is gone"
assert_task "$out" 12 in-progress branch-commits "origin's copy naming one"
assert_task "$out" 13 in-progress remote-branch-commits "a local copy that names itself"
assert_task "$out" 14 in-progress remote-branch-commits "a local copy that names no valid ref"
assert_task "$out" 15 in-progress remote-branch-commits "a local copy behind more names than git follows"
assert_task "$out" 16 in-progress branch-commits "origin's copy holding the null id"
assert_task "$out" 17 in-progress branch-commits "a local copy that names another branch with only the entry"
echo "ok: a copy of the branch that cannot be read is never passed over"

: >"$tmp/gh-fails"
out=$(PATH="$tmp/bin:$PATH" "$STATE" "$spec" 2>/dev/null)
assert_task "$out" 9 in-progress branch-commits "a local copy alone while pull requests cannot be read"
assert_task "$out" 10 parked awaiting-input "origin's copy here while pull requests cannot be read"
echo "ok: while pull requests cannot be read, only a branch with origin's copy here parks"

# ---------------------------------------------------------------------------
# 7. Another ref of the base's name, which git takes first when only the name is
# given.
# ---------------------------------------------------------------------------
repo="$tmp/tags"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
MAIN_ENTRIES='(none yet)'
new_repo "$repo" 1 2 3 4 5 6
gitc "$repo" remote add origin https://example.invalid/demo.git

on_branch 1
echo more >>"$repo/code.txt"
save "work"
work=$(gitc "$repo" rev-parse HEAD)
add_entry '- **Task 1** — question'
save "park"
track planwright/demo/task-1 HEAD
gitc "$repo" checkout -q main
# Task 5's branch is merged and kept, and task 6's sits without a commit of its
# own where main was before.
gitc "$repo" commit -q --allow-empty -m "main moves on"
gitc "$repo" branch planwright/demo/task-6 main
on_branch 5
gitc "$repo" commit -q --allow-empty -m "task 5 work"
merged=$(gitc "$repo" rev-parse HEAD)
gitc "$repo" checkout -q main
gitc "$repo" update-ref refs/heads/main "$(gitc "$repo" commit-tree -p main -p "$merged" -m "join task 5" 'main^{tree}')"
gitc "$repo" checkout -q -b ahead main
gitc "$repo" commit -q --allow-empty -m "task 3" -m "Planwright-Task: demo/3"
track main HEAD
gitc "$repo" checkout -q main
dev=$(gitc "$repo" commit-tree -p "$work" -m "task 4" -m "Planwright-Task: demo/4" "$work^{tree}")

cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
case " \$* " in *" --state merged "*) exit 0 ;; esac
printf '%s\n' 'planwright/demo/task-2${TAB}MERGED${TAB}31${TAB}2026-12-20T00:00:00Z${TAB}release'
EOF
# base_tag <case>: the states no tag may change.
base_tag() {
  out=$(PATH="$tmp/bin:$PATH" "$STATE" "$spec")
  assert_task "$out" 1 in-progress branch-commits "work below an entry, $1"
  assert_task "$out" 2 in-progress pr-merged-elsewhere "a merge into another branch, $1"
  assert_task "$out" 3 completed trailer "a completion only origin's base has, $1"
  assert_task "$out" 4 ready deps-met "a completion only another remote branch has, $1"
  assert_task "$out" 5 completed branch-merged "a merged branch that was kept, $1"
  assert_task "$out" 6 ready deps-met "a branch without a commit of its own, $1"
}
base_tag "no tag"
gitc "$repo" update-ref refs/tags/main "$work"
base_tag "a tag named like the local base"
gitc "$repo" update-ref refs/tags/main "$merged"
base_tag "the same on a merged branch's tip"
gitc "$repo" update-ref -d refs/tags/main
gitc "$repo" update-ref refs/tags/origin/main "$work"
base_tag "a tag named like origin's base"
gitc "$repo" config branch.main.remote origin
gitc "$repo" config branch.main.merge refs/heads/main
gitc "$repo" update-ref refs/tags/main "$work"
base_tag "both tags with an upstream set"

# A local branch called origin/main, first with an upstream of its own, then
# with a remote branch of its own name.
gitc "$repo" update-ref refs/heads/origin/main main
track dev "$dev"
gitc "$repo" config branch.origin/main.remote origin
gitc "$repo" config branch.origin/main.merge refs/heads/dev
base_tag "a local branch named like origin's base"
gitc "$repo" checkout -q --detach
gitc "$repo" update-ref -d refs/heads/main
base_tag "the same with origin's base alone"
gitc "$repo" config --remove-section branch.origin/main
track origin/main "$dev"
base_tag "a remote branch of that name with origin's base alone"
echo "ok: a ref that shares the base's name changes no state"

# ---------------------------------------------------------------------------
# 8. What git itself starts, reads and is told.
# ---------------------------------------------------------------------------
MAIN_ENTRIES='(none yet)'
repo="$tmp/input"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1 2 3
on_branch 1
add_entry '- **Task 1** — question'
save "park"
on_branch 2
echo more >>"$repo/code.txt"
save "work"
gitc "$repo" checkout -q main
# every_task <case>: the parked task takes no line from the ones after it.
every_task() {
  assert_task "$out" 1 parked awaiting-input "$1"
  assert_task "$out" 2 in-progress branch-commits "the task after the parked one, $1"
  assert_task "$out" 3 ready deps-met "the last task, $1"
}
printf '#!/bin/sh\ncat >>"%s/monitor-read"\n' "$tmp" >"$tmp/monitor"
chmod +x "$tmp/monitor"
gitc "$repo" config core.fsmonitor "$tmp/monitor"
out=$("$STATE" "$spec" </dev/null)
every_task "a monitor program that reads its input"
[ ! -e "$tmp/monitor-read" ] || fail "reading a branch started the checkout's monitor program"
got=$("$S/orchestrate-select.sh" "$spec" 2>"$tmp/err") || fail "nothing was picked: $(cat "$tmp/err")"
[ "$got" = 3 ] || fail "'$got' was picked beside a task at work"
gitc "$repo" config --unset core.fsmonitor
mkdir "$tmp/reader"
printf '#!/bin/sh\ncat >>"%s/git-read"\nexec "%s" "$@"\n' "$tmp" "$(command -v git)" >"$tmp/reader/git"
chmod +x "$tmp/reader/git"
out=$(PATH="$tmp/reader:$PATH" "$STATE" "$spec" </dev/null)
every_task "a git that reads its input"
[ ! -s "$tmp/git-read" ] || fail "git was given the task list: $(cat "$tmp/git-read")"
echo "ok: no program that git starts takes a task from the list"

# A git call that fails is no answer, and leaves the task in progress.
repo="$tmp/failing"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1 2
on_branch 1
add_entry '- **Task 1** — question'
save "park"
echo more >>"$repo/code.txt"
save "work"
track planwright/demo/task-1 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -f planwright/demo/task-1 planwright/demo/task-1~1
on_branch 2
add_entry '- **Task 2** — question'
save "park"
gitc "$repo" checkout -q main
mkdir "$tmp/failing-git"
# shellcheck disable=SC2016 # the stub's own source
printf '#!/bin/sh\ncase "$* " in *"$FAILING "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$tmp/failing-git/git"
chmod +x "$tmp/failing-git/git"
# without_call <the end of a git call's arguments>: derive while it fails.
without_call() { PATH="$tmp/failing-git:$PATH" FAILING=$1 "$STATE" "$spec"; }
out=$(without_call "no such call")
assert_task "$out" 1 in-progress branch-commits "work on origin's copy"
assert_task "$out" 2 parked awaiting-input "an entry alone"
out=$(without_call "rev-list --count refs/remotes/origin/planwright/demo/task-1 --not refs/heads/main")
assert_task "$out" 1 in-progress branch-commits "work on origin's copy when git cannot count it"
out=$(without_call "$repo remote")
assert_task "$out" 2 in-progress branch-commits "an entry alone when git cannot name the remotes"
for call in "symbolic-ref --quiet refs/remotes/origin/planwright/demo/task-2" "for-each-ref --format=%(refname) refs/remotes" \
  "rev-parse --local-env-vars"; do
  out=$(without_call "$call")
  assert_task "$out" 2 in-progress branch-commits "an entry alone when git fails on '$call'"
done
echo "ok: a git call that fails parks nothing"

# ---------------------------------------------------------------------------
# 9. A base that may hold the branch's own work hides none of it.
# ---------------------------------------------------------------------------
repo="$tmp/upstream"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1 2 3 4 5 6 7
gitc "$repo" remote add origin https://example.invalid/demo.git
gitc "$repo" remote add up https://example.invalid/up.git
printf '#!/bin/sh\n' >"$tmp/bin/gh"
# Task 1's work is pushed below its entry, task 2's on top of it, task 5's
# branch is only here, its work also on dev, and task 6's work is up's alone.
on_branch 1
echo more >>"$repo/code.txt"
save "work"
track planwright/demo/task-1 HEAD
track dev HEAD
add_entry '- **Task 1** — question'
save "park"
gitc "$repo" checkout -q -b planwright/demo/task-5 HEAD~1
add_entry '- **Task 5** — question'
save "park"
on_branch 6
add_entry '- **Task 6** — question'
save "park"
gitc "$repo" update-ref refs/remotes/up/planwright/demo/task-6 refs/remotes/origin/dev
on_branch 2
add_entry '- **Task 2** — question'
save "park"
echo more >>"$repo/code.txt"
save "work"
track planwright/demo/task-2 HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -f planwright/demo/task-2 planwright/demo/task-2~1
# Tasks 3 and 4 sit on commits that main's remote has and main has not.
gitc "$repo" checkout -q -b ahead main
gitc "$repo" commit -q --allow-empty -m "main moves on the remote"
echo upstream >>"$repo/code.txt"
save "and again"
gitc "$repo" update-ref refs/remotes/up/main HEAD
for id in 3 4; do
  gitc "$repo" checkout -q -b "planwright/demo/task-$id" ahead
  add_entry "- **Task $id** — question"
  save "park"
  track "planwright/demo/task-$id" HEAD
done
gitc "$repo" checkout -q main
gitc "$repo" branch -q -D planwright/demo/task-4
on_branch 7
add_entry '- **Task 7** — question'
save "park"
track planwright/demo/task-7 HEAD
track entries HEAD
gitc "$repo" checkout -q main
gitc "$repo" branch -q -D planwright/demo/task-7
# upstream <remote> <branch> <case>: main tracks it; work below an entry shows.
upstream() {
  gitc "$repo" config branch.main.remote "$1"
  gitc "$repo" config branch.main.merge "refs/heads/$2"
  out=$(PATH="$tmp/bin:$PATH" "$STATE" "$spec")
  assert_task "$out" 1 in-progress branch-commits "work below an entry, main tracking $3"
  assert_task "$out" 2 in-progress branch-commits "work above an entry, main tracking $3"
  assert_task "$out" 5 in-progress branch-commits "work below an entry only here, main tracking $3"
  assert_task "$out" 6 in-progress branch-commits "work under another remote, main tracking $3"
}
upstream origin planwright/demo/task-1 "that task's branch"
upstream origin planwright/demo/task-2 "the other task's branch"
upstream origin dev "a branch that holds the work"
upstream origin entries "a branch that holds an entry"
assert_task "$out" 7 ready deps-met "a branch whose commits main's upstream has"
upstream up main "main on another remote"
assert_task "$out" 3 parked awaiting-input "a local main behind another remote's"
assert_task "$out" 4 parked awaiting-input "the same with the branch only on origin"
out=$(PLANWRIGHT_BASE_REF=origin/planwright/demo/task-1 PATH="$tmp/bin:$PATH" "$STATE" "$spec")
assert_task "$out" 1 in-progress branch-commits "a base set to origin's copy of the branch"
for call in "$repo remote" "show-ref --verify --quiet refs/remotes/origin/planwright/demo/task-1"; do
  out=$(PLANWRIGHT_BASE_REF=origin/planwright/demo/task-1 PATH="$tmp/bin:$PATH" without_call "$call")
  assert_task "$out" 1 in-progress branch-commits "the same while git fails on '${call#"$repo "}'"
done
echo "ok: parking is measured against main and its own copy on a remote, no other branch it tracks"

# Without a main anywhere the base is whatever HEAD is on.
repo="$tmp/nomain"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1
gitc "$repo" branch -m trunk
gitc "$repo" checkout -q -b planwright/demo/task-1
echo more >>"$repo/code.txt"
save "work"
add_entry '- **Task 1** — question'
save "park"
gitc "$repo" checkout -q --detach planwright/demo/task-1~1
assert_task "$("$STATE" "$spec")" 1 in-progress branch-commits "HEAD on the work below an entry"
gitc "$repo" checkout -q -b elsewhere
assert_task "$("$STATE" "$spec")" 1 in-progress branch-commits "a branch on the work below an entry"
gitc "$repo" checkout -q trunk
gitc "$repo" branch -q -f planwright/demo/task-1 trunk
gitc "$repo" checkout -q planwright/demo/task-1
add_entry '- **Task 1** — question'
save "park"
gitc "$repo" checkout -q trunk
assert_task "$(PLANWRIGHT_BASE_REF=trunk "$STATE" "$spec")" 1 parked awaiting-input "a base named by hand"
echo "ok: HEAD standing in for main parks nothing"

# Work on the branch under another remote's name counts as well.
repo="$tmp/remotes"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1 2 3 4
for id in 1 2 3 4; do
  on_branch "$id"
  add_entry "- **Task $id** — question"
  save "park"
  [ "$id" = 3 ] || track "planwright/demo/task-$id" HEAD
done
gitc "$repo" checkout -q main
fork_work=$(gitc "$repo" commit-tree -p planwright/demo/task-1 -m work 'main^{tree}')
gitc "$repo" update-ref refs/remotes/fork/planwright/demo/task-1 "$fork_work"
gitc "$repo" update-ref refs/remotes/fork/planwright/demo/task-2 main
gitc "$repo" update-ref refs/remotes/team/fork/planwright/demo/task-3 "$fork_work"
mkdir -p "$repo/.git/refs/remotes/fork/planwright/demo"
echo unreadable >"$repo/.git/refs/remotes/fork/planwright/demo/task-4"
out=$("$STATE" "$spec")
assert_task "$out" 1 in-progress branch-commits "work under another remote"
assert_task "$out" 2 parked awaiting-input "another remote's copy without commits"
assert_task "$out" 3 in-progress branch-commits "work under a remote with a longer name"
assert_task "$out" 4 in-progress branch-commits "another remote's copy that git cannot read"
echo "ok: a copy with commits under another remote parks nothing"

# Git's own variables, set by a hook or an outer git command, do not decide
# which file the bundle's is or which repository holds the branch.
repo="$tmp/env"
spec="$repo/specs/demo"
tasks="$spec/tasks.md"
new_repo "$repo" 1 2
cp "$tasks" "$repo/tasks.md"
save "a task list at the root"
tasks="$repo/tasks.md"
on_branch 1
add_entry '- **Task 1** — question'
save "the root's list"
tasks="$spec/tasks.md"
on_branch 2
add_entry '- **Task 2** — question'
save "park"
gitc "$repo" checkout -q main
cp -R "$repo" "$tmp/env-other"
gitc "$tmp/env-other" checkout -q planwright/demo/task-2
echo more >>"$tmp/env-other/code.txt"
gitc "$tmp/env-other" commit -q -a -m "work"
out=$(without_call "rev-parse --show-prefix")
assert_task "$out" 1 in-progress branch-commits "another task list when git cannot say where the bundle's is"
echo "ok: a bundle whose place git cannot name parks nothing"
out=$(GIT_DIR="$repo/.git" "$STATE" "$spec")
assert_task "$out" 1 in-progress branch-commits "another task list, GIT_DIR set"
assert_task "$out" 2 parked awaiting-input "the bundle's own list, GIT_DIR set"
out=$(GIT_DIR="$tmp/env-other/.git" "$STATE" "$spec")
assert_task "$out" 2 in-progress branch-commits "GIT_DIR naming a repository that holds work"
echo "ok: inherited git variables park nothing"

# A partial clone fetches an object when git first reads it; deciding on
# parking fetches none, and what is not here parks nothing. An older git does
# not know the variable that says so, which a second clone finds out.
gitc "$repo" config uploadpack.allowFilter true
gitc "$tmp" clone -q --no-local --filter=blob:none "file://$repo" "$tmp/partial"
missing() { gitc "$tmp/partial" rev-list --objects --all --missing=print | grep -c '^?'; }
before=$(missing) || fail "the partial clone has every object"
entry=origin/planwright/demo/task-2:specs/demo/tasks.md
cp -R "$tmp/partial" "$tmp/partial-probe"
if GIT_NO_LAZY_FETCH=1 gitc "$tmp/partial-probe" cat-file blob "$entry" >"$tmp/edited" 2>"$tmp/err"; then
  echo "skip: this git ($(git --version)) fetches a missing object whatever it is told"
else
  out=$(PATH="$tmp/bin:$PATH" "$STATE" "$tmp/partial/specs/demo")
  assert_task "$out" 2 in-progress remote-branch-commits "an entry this clone does not have yet"
  [ "$(missing)" = "$before" ] || fail "deriving fetched objects into a partial clone"
  echo "ok: deciding on parking fetches nothing"
fi
gitc "$tmp/partial" cat-file blob "$entry" >"$tmp/edited"
out=$(PATH="$tmp/bin:$PATH" "$STATE" "$tmp/partial/specs/demo")
assert_task "$out" 2 parked awaiting-input "the same entry once it is here"
echo "ok: an entry fetched into a partial clone parks"

echo "PASS: test-orchestrate-state-parked.sh"
