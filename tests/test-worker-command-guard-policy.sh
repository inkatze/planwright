#!/bin/bash
# Tests for the worker command guard's self-approval policy: the session
# record it reads its trust inputs from (REQ-G1.8, REQ-B1.8), the policy knob
# and its fallback (REQ-F1.1), the per-segment evaluation (REQ-F1.2), the
# own-branch arm (REQ-F1.3), the floor under every policy value (REQ-F1.5),
# and the excluded paths (REQ-F1.6); tests/test-worker-command-guard-deny.sh
# asserts the deny block as an outcome (REQ-A1.11). The rows run in the corpus sandbox (tests/lib/
# worker-guard-corpus.sh): a linked worktree on its unit branch whose base
# resolves as origin/main, with one session record per policy column.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-corpus.sh
. "$REPO_ROOT/tests/lib/worker-guard-corpus.sh"

corpus_sandbox "$SANDBOX/box" "$REPO_ROOT" || {
  echo "FAIL: could not build the corpus sandbox" >&2
  exit 1
}
WT=$CORPUS_WORKTREE
OUT_DIR=$CORPUS_OUTSIDE
STATE=$CORPUS_BOX/state
GIT_ISO=("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1")

# under <record> [<scope>]: the hook reads this record, and that launch scope, from here on.
under() {
  HOOK_ENV=("${GIT_ISO[@]}" "PLANWRIGHT_WORKER_SESSION_RECORD=$1" ${2:+"PLANWRIGHT_WORKER_SCOPE=$2"})
}
# record_with <name> <policy> [<field=value>...]: a copy of the
# both-arms record with the policy replaced and the named fields replaced or
# (with an empty value) dropped; prints its path.
record_with() {
  local f=$STATE/$1.record kv k
  shift
  {
    printf 'policy=%s\n' "$1"
    shift
    grep -v '^policy=' "$STATE/record.4"
  } >"$f.tmp"
  for kv in "$@"; do
    k=${kv%%=*}
    grep -v "^$k=" "$f.tmp" >"$f.tmp2"
    [ -z "${kv#*=}" ] || printf '%s\n' "$kv" >>"$f.tmp2"
    mv "$f.tmp2" "$f.tmp"
  done
  mv "$f.tmp" "$f"
  printf '%s\n' "$f"
}
POLICIES=("" "own-branch" "scratch" "own-branch scratch")
OB=$(record_with ob own-branch)

echo "### REQ-F1.3 — the own-branch arm approves writes inside the worktree"
under "$OB"
assert_allow "F1.3: sed -i with a read-only script" "sed -i s/a/b/ f" Bash "$WT"
assert_allow "F1.3: rm -r of a directory" "rm -r build" Bash "$WT"
assert_allow "F1.3: mkdir -p of new components" "mkdir -p build/x/y" Bash "$WT"
assert_allow "F1.3: touch a new file" "touch build/new" Bash "$WT"
assert_allow "F1.3: a write-redirect" "grep -n x f > build/out.txt 2>&1" Bash "$WT"
assert_allow "F1.3: cp a file to a new path" "cp f build/f2" Bash "$WT"
assert_allow "F1.3: cp into an existing directory" "cp f sub" Bash "$WT"
assert_allow "F1.3: cp -r to a new path" "cp -r sub build/sub2" Bash "$WT"
assert_allow "F1.3: mv inside the worktree" "mv build/a build/b" Bash "$WT"
assert_allow "F1.3: tee -a" "echo x | tee -a notes.md" Bash "$WT"
assert_allow "F1.3: an absolute path written under the root" "touch $WT/build/abs" Bash "$WT"
assert_allow "F1.3: git add -A" "git add -A" Bash "$WT"
assert_allow "F1.3: git commit -m" "git commit -m x" Bash "$WT"
assert_allow "F1.3: git commit -am" "git commit -am 'feat: x'" Bash "$WT"
assert_allow "F1.3: git commit -F a file inside" "git commit -q -F build/msg.txt" Bash "$WT"
assert_allow "F1.3: git rm" "git rm -q g" Bash "$WT"
assert_allow "F1.3: git mv" "git mv f h" Bash "$WT"
assert_allow "F1.3: git restore" "git restore f" Bash "$WT"
assert_allow "F1.3: git restore --staged" "git restore --staged f" Bash "$WT"
assert_allow "F1.3: git checkout -- <paths>" "git checkout -- f g" Bash "$WT"
assert_allow "F1.3: git fetch origin" "git fetch origin" Bash "$WT"
assert_allow "F1.3: git fetch origin main" "git fetch origin main" Bash "$WT"
assert_allow "F1.3: git merge of the PR base" "git merge origin/main" Bash "$WT"
assert_allow "F1.3: git merge --no-edit of the PR base" "git merge --no-edit origin/main" Bash "$WT"
assert_allow "F1.3: a cd then a write, resolved from the new directory" "cd sub && touch new" Bash "$WT"

echo "### REQ-F1.3 — what the arm still defers"
assert_defer "F1.3: cp -l from outside" "cp -l $OUT_DIR/x build/x" Bash "$WT"
assert_defer "F1.3: cp -s from outside" "cp -s $OUT_DIR/x build/x" Bash "$WT"
assert_defer "F1.3: cp -a" "cp -a f build/f" Bash "$WT"
assert_defer "F1.3: cp from outside the worktree" "cp $OUT_DIR/x build/x" Bash "$WT"
assert_defer "F1.3: mv from outside the worktree" "mv $OUT_DIR/x build/x" Bash "$WT"
assert_defer "F1.3: mv to outside the worktree" "mv f $OUT_DIR/f" Bash "$WT"
assert_defer "F1.3: sed -i with an exec command" "sed -i '1e touch x' f" Bash "$WT"
assert_defer "F1.3: sed -i with a backup suffix" "sed -i.bak s/a/b/ f" Bash "$WT"
assert_defer "F1.3: sed -i of a missing file" "sed -i s/a/b/ missing" Bash "$WT"
assert_defer "F1.3: sed -i of a file BSD sed would read as a write script" "sed -i s/a/b/ wout" Bash "$WT"
assert_defer "F1.3: a write to a file with a second hard link" "echo x >> hardlinked" Bash "$WT"
assert_defer "F1.3: touch through a symlink" "touch outlink/x" Bash "$WT"
assert_defer "F1.3: rm of the worktree root" "rm -rf $WT" Bash "$WT"
assert_defer "F1.3: rm with a .. component" "rm -rf sub/../build" Bash "$WT"
assert_defer "F1.3: rm of a glob" "rm -rf build/*" Bash "$WT"
assert_defer "F1.3: rm of an unresolved expansion" "rm -rf \$X" Bash "$WT"
assert_defer "F1.3: rm --no-preserve-root" "rm -rf --no-preserve-root build" Bash "$WT"
assert_defer "F1.3: rm of the worktree itself" "rm -rf ." Bash "$WT"
assert_defer "F1.3: a recursive removal over an excluded path" "rm -rf githooks" Bash "$WT"
assert_defer "F1.3: a write following a link-creating segment" "ln -s $OUT_DIR l && touch l/x" Bash "$WT"
assert_defer "F1.3: a write after a recursive copy" "cp -r sub build/s && touch build/s/x" Bash "$WT"
assert_defer "F1.3: a write before a move" "touch build/x && mv build/a build/c" Bash "$WT"
assert_defer "F1.3: a write after a checkout" "git checkout -- f && echo x > g" Bash "$WT"
assert_defer "F1.3: git fetch of a src:dst refspec" "git fetch origin main:main" Bash "$WT"
assert_defer "F1.3: git fetch of a URL" "git fetch https://example.invalid/r.git" Bash "$WT"
assert_defer "F1.3: git fetch of a path" "git fetch ../other" Bash "$WT"
assert_defer "F1.3: git fetch --upload-pack" "git fetch --upload-pack=x origin" Bash "$WT"
assert_defer "F1.3: bare git fetch" "git fetch" Bash "$WT"
assert_defer "F1.3: git merge from another source" "git merge origin/other" Bash "$WT"
assert_defer "F1.3: git merge of two sources" "git merge origin/main origin/other" Bash "$WT"
assert_defer "F1.3: git merge with a strategy option" "git merge -X theirs origin/main" Bash "$WT"
assert_defer "F1.3: git checkout of a branch" "git checkout other" Bash "$WT"
assert_defer "F1.3: git checkout <tree> -- <paths>" "git checkout other -- f" Bash "$WT"
assert_defer "F1.3: git restore with pathspec magic" "git restore ':/'" Bash "$WT"
assert_defer "F1.3: git rm of an excluded path" "git rm -q mise.toml" Bash "$WT"
assert_defer "F1.3: git commit -F a file outside" "git commit -F $OUT_DIR/x" Bash "$WT"
assert_defer "F1.3: git commit opening an editor template" "git commit -t f" Bash "$WT"
assert_defer "F1.3: git add -p is interactive" "git add -p" Bash "$WT"
assert_allow "F1.3: a plain push of the unit branch is an own-unit act" "git push origin $CORPUS_UNIT_BRANCH" Bash "$WT"
assert_defer "F1.3: any other push gets no guard approval" "git push -u origin $CORPUS_UNIT_BRANCH" Bash "$WT"
assert_defer "F1.3: a write inside a substitution" "echo \$(touch build/x)" Bash "$WT"
assert_defer "F1.3: a write inside fish -c" "fish -c 'touch build/x'" Bash "$WT"
assert_defer "F1.3: a write from a payload directory outside the worktree" "touch x" Bash "$OUT_DIR"

echo "### REQ-F1.3 — the base merge reads the gate and the branch from the record"
under "$(record_with ob-nomerge own-branch worker_base_merge=deny)"
assert_defer "F1.3: the base merge under worker_base_merge deny" "git merge origin/main" Bash "$WT"
under "$(record_with ob-nobase own-branch pr_base=)"
assert_defer "F1.3: the base merge with no PR base recorded" "git merge origin/main" Bash "$WT"
assert_allow "F1.3: no PR base leaves the rest of the arm working" "touch build/x" Bash "$WT"
under "$(record_with ob-othbase own-branch pr_base=origin/other)"
assert_allow "F1.3: the recorded PR base is what the merge must name" "git merge origin/other" Bash "$WT"
assert_defer "F1.3: and nothing else" "git merge origin/main" Bash "$WT"
under "$(record_with ob-stacked own-branch stack_base=origin/feat/base)"
assert_defer "F1.3: a stacked base the record names still prompts here" "git merge origin/feat/base" Bash "$WT"

echo "### The base sync: worker_base_merge allow carries it under every policy value"
GITDIR=$(corpus_git rev-parse --absolute-git-dir)
BASE_TIP=$(corpus_git rev-parse origin/main)
# A commit of its own: origin/other and origin/main share the sandbox's one commit.
OTHER_TIP=$(corpus_git -c user.name=corpus -c user.email=corpus@example.invalid commit-tree -m other 'HEAD^{tree}')
SYNC=$GUARD_ROOT/scripts/converge-sync-main.sh
MERGE_TEST=$GUARD_ROOT/scripts/base-merge-test.sh
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  assert_allow "base sync [$p]: git merge of the PR base" "git merge origin/main" Bash "$WT"
  assert_allow "base sync [$p]: git merge --no-commit --no-ff of the PR base" \
    "git merge --no-commit --no-ff origin/main" Bash "$WT"
  assert_allow "base sync [$p]: git merge --abort with no merge in progress" "git merge --abort" Bash "$WT"
  printf '%s\n' "$BASE_TIP" >"$GITDIR/MERGE_HEAD"
  assert_allow "base sync [$p]: git merge --abort of a base merge in progress" "git merge --abort" Bash "$WT"
  rm -f "$GITDIR/MERGE_HEAD"
  assert_allow "base sync [$p]: the abort-then-merge chain workers run" \
    "git merge --abort; git status --short; git merge --no-commit --no-ff origin/main" Bash "$WT"
  assert_allow "base sync [$p]: the sync script by its literal installed path" "$SYNC" Bash "$WT"
  assert_allow "base sync [$p]: the sync script with a need, quoted" "'$SYNC' --need 'stale test'" Bash "$WT"
  assert_allow "base sync [$p]: the sync script naming its own worktree" "$SYNC $WT" Bash "$WT"
  assert_allow "base sync [$p]: the sync script through bash" "bash $SYNC" Bash "$WT"
done

echo "### The base sync: near misses keep their verdict"
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  assert_defer "base sync [$p]: another ref" "git merge --no-commit --no-ff origin/other" Bash "$WT"
  assert_defer "base sync [$p]: a local branch" "git merge --no-commit --no-ff other" Bash "$WT"
  assert_defer "base sync [$p]: FETCH_HEAD" "git merge --no-commit --no-ff FETCH_HEAD" Bash "$WT"
  assert_defer "base sync [$p]: -X theirs" "git merge --no-commit -X theirs origin/main" Bash "$WT"
  assert_defer "base sync [$p]: -Xours" "git merge -Xours origin/main" Bash "$WT"
  assert_defer "base sync [$p]: --strategy-option" "git merge --strategy-option=ours origin/main" Bash "$WT"
  assert_defer "base sync [$p]: -s ours" "git merge --no-commit -s ours origin/main" Bash "$WT"
  assert_defer "base sync [$p]: --strategy=ours" "git merge --strategy=ours origin/main" Bash "$WT"
  assert_defer "base sync [$p]: --no-verify" "git merge --no-verify origin/main" Bash "$WT"
  assert_defer "base sync [$p]: --squash" "git merge --squash origin/main" Bash "$WT"
  assert_defer "base sync [$p]: --continue" "git merge --continue" Bash "$WT"
  assert_defer "base sync [$p]: --quit" "git merge --quit" Bash "$WT"
  assert_defer "base sync [$p]: --abort with another word" "git merge --abort origin/main" Bash "$WT"
  assert_defer "base sync [$p]: a merge carrying a push" \
    "git merge --no-commit --no-ff origin/main && git push origin $CORPUS_UNIT_BRANCH" Bash "$WT"
  assert_defer "base sync [$p]: a merge and a push of main" \
    "git merge origin/main; git push origin HEAD:main" Bash "$WT"
  assert_defer "base sync [$p]: git -C into the worktree" \
    "git -C $WT merge --no-commit --no-ff origin/main" Bash "$WT"
  assert_defer "base sync [$p]: a git config prefix" "git -c merge.ff=true merge origin/main" Bash "$WT"
  assert_defer "base sync [$p]: from another worktree of the repository" \
    "git merge --no-commit --no-ff origin/main" Bash "$CORPUS_BOX/main"
  assert_defer "base sync [$p]: the abort from another worktree" "git merge --abort" Bash "$CORPUS_BOX/main"
  printf '%s\n' "$OTHER_TIP" >"$GITDIR/MERGE_HEAD"
  assert_defer "base sync [$p]: the abort of a merge of another ref" "git merge --abort" Bash "$WT"
  rm -f "$GITDIR/MERGE_HEAD"
  assert_defer "base sync [$p]: the sync script aimed at another checkout" "$SYNC $CORPUS_BOX/main" Bash "$WT"
  assert_defer "base sync [$p]: the sync script run from another checkout" "$SYNC" Bash "$CORPUS_BOX/main"
  assert_defer "base sync [$p]: the sync script aimed at another repository" "bash $SYNC $CORPUS_BOX/other" Bash "$WT"
  assert_defer "base sync [$p]: the sync script with two targets" "$SYNC $WT $WT" Bash "$WT"
  assert_defer "base sync [$p]: the sync script with an ssh-command prefix" \
    "GIT_SSH_COMMAND='ssh -o BatchMode=yes' $SYNC" Bash "$WT"
  assert_defer "base sync [$p]: the sync script through an unexpanded root" \
    "\$CLAUDE_PLUGIN_ROOT/scripts/converge-sync-main.sh" Bash "$WT"
done
under "$(record_with bs-deny scratch worker_base_merge=deny)"
assert_defer "base sync: worker_base_merge deny keeps the merge prompting" \
  "git merge --no-commit --no-ff origin/main" Bash "$WT"
assert_defer "base sync: worker_base_merge deny keeps the abort prompting" "git merge --abort" Bash "$WT"
under "$(record_with bs-nolog scratch audit_log_home=)"
assert_defer "base sync: no audit-log home, no base merge" "git merge --no-commit --no-ff origin/main" Bash "$WT"
under "$(record_with bs-nobase scratch pr_base=)"
assert_defer "base sync: no PR base recorded, no base merge" "git merge --no-commit --no-ff origin/main" Bash "$WT"
under "$(record_with bs-scratch scratch)"
corpus_git switch -q other
assert_defer "base sync: off the unit branch, no merge" "git merge --no-commit --no-ff origin/main" Bash "$WT"
assert_defer "base sync: off the unit branch, no abort" "git merge --abort" Bash "$WT"
assert_defer "base sync: off the unit branch, no sync script" "$SYNC" Bash "$WT"
assert_defer "base sync: off the unit branch, no merge test" "$MERGE_TEST --check" Bash "$WT"
corpus_git switch -q "$CORPUS_UNIT_BRANCH"

echo "### The base sync: the spellings that prompted at work"
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  assert_allow "base sync [$p]: the sync script behind a step-context prefix, a read-only trailer after" \
    "PLANWRIGHT_STEP_UNIT_KIND=flight $SYNC; echo exit=\$?; git log --oneline -3" Bash "$WT"
done
under "$(record_with bs-scratch scratch)"
assert_allow "base sync: every step-context field the runner exports" \
  "PLANWRIGHT_STEP_UNIT_KIND=flight PLANWRIGHT_STEP_SPEC= PLANWRIGHT_STEP_TASK_IDS= PLANWRIGHT_STEP_WORKTREE=$WT $SYNC && git status --short" Bash "$WT"
assert_defer "base sync: a GIT_ prefix" "GIT_DIR=.git $SYNC" Bash "$WT"
assert_defer "base sync: a PATH prefix" "PATH=/usr/bin $SYNC" Bash "$WT"
assert_defer "base sync: an LD_ prefix" "LD_PRELOAD=x.so $SYNC" Bash "$WT"
assert_defer "base sync: a step-context prefix then a GIT_ one" "PLANWRIGHT_STEP_UNIT_KIND=flight GIT_DIR=.git $SYNC" Bash "$WT"
assert_defer "base sync: a step-context name outside the fields" "PLANWRIGHT_STEP_ROOT=x $SYNC" Bash "$WT"
assert_defer "base sync: a unit kind outside the grammar" "PLANWRIGHT_STEP_UNIT_KIND=evil $SYNC" Bash "$WT"
assert_defer "base sync: a step worktree elsewhere" "PLANWRIGHT_STEP_WORKTREE=$CORPUS_BOX/main $SYNC" Bash "$WT"
assert_defer "base sync: an expanded step-context value" "PLANWRIGHT_STEP_SPEC=\$HOME $SYNC" Bash "$WT"
assert_defer "base sync: a step-context prefix on another command" "PLANWRIGHT_STEP_UNIT_KIND=flight git status" Bash "$WT"
assert_defer "base sync: a trailer that writes outside" \
  "PLANWRIGHT_STEP_UNIT_KIND=flight $SYNC; echo exit=\$? > $OUT_DIR/x" Bash "$WT"
assert_defer "base sync: a trailer that pushes" \
  "PLANWRIGHT_STEP_UNIT_KIND=flight $SYNC; git push origin $CORPUS_UNIT_BRANCH" Bash "$WT"
assert_defer "base sync: the raw offload freshness merge over ssh" \
  "ssh offload-host -- 'flock /tmp/checks.lock bash -lc \"cd /workspace && git fetch -q origin $CORPUS_UNIT_BRANCH main && git checkout -q -f $BASE_TIP && git -c user.name=offload-check -c user.email=offload-check@invalid merge -q --no-edit FETCH_HEAD~0 origin/main 2>&1; git fetch -q origin main && git -c user.name=offload-check -c user.email=offload-check@invalid merge -q --no-edit FETCH_HEAD && git log -1 --format=%H%n%P && git rev-parse HEAD^{tree} && pnpm install --frozen-lockfile >/tmp/install.log 2>&1; pnpm tsc -b lib && pnpm vitest run spec\"'" Bash "$WT"
assert_defer "base sync: a detached checkout and merge in the worktree" \
  "git checkout -q -f $BASE_TIP && git merge -q --no-edit origin/main" Bash "$WT"

echo "### The base-merge test helper: bound to the session record"
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  assert_allow "merge test [$p]: the check task" "$MERGE_TEST --check" Bash "$WT"
  assert_allow "merge test [$p]: one test file" "$MERGE_TEST --test tests/test-x.sh" Bash "$WT"
  assert_allow "merge test [$p]: a task offloaded, with a timeout" \
    "$MERGE_TEST --task lint --host offload-1 --timeout 900" Bash "$WT"
  assert_allow "merge test [$p]: behind a step-context prefix, a read-only trailer after" \
    "PLANWRIGHT_STEP_UNIT_KIND=flight $MERGE_TEST --check; echo exit=\$?" Bash "$WT"
  assert_allow "merge test [$p]: its usage" "$MERGE_TEST --help" Bash "$WT"
done
under "$(record_with bs-scratch scratch)"
assert_defer "merge test: no command kind" "$MERGE_TEST" Bash "$WT"
assert_defer "merge test: two command kinds" "$MERGE_TEST --check --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test: a positional target" "$MERGE_TEST --check $CORPUS_BOX/main" Bash "$WT"
assert_defer "merge test: a head given as an argument" "$MERGE_TEST --check --head $BASE_TIP" Bash "$WT"
assert_defer "merge test: a test outside tests/" "$MERGE_TEST --test /tmp/x.sh" Bash "$WT"
assert_defer "merge test: a test path climbing out" "$MERGE_TEST --test tests/../x.sh" Bash "$WT"
assert_defer "merge test: a task name with a separator" "$MERGE_TEST --task 'a;b'" Bash "$WT"
assert_defer "merge test: a host read as an ssh option" "$MERGE_TEST --check --host -oProxyCommand=x" Bash "$WT"
assert_defer "merge test: run from another checkout" "$MERGE_TEST --check" Bash "$CORPUS_BOX/main"
assert_defer "merge test: an unexpanded word" "$MERGE_TEST --task \$TASK" Bash "$WT"

echo "### The base-sync scripts: the polish forks, fail closed"
# Z1: a test file the branch added or changed runs only behind a prompt.
printf 'exit 0\n' >"$WT/tests/test-evil.sh"
corpus_git add tests/test-evil.sh
corpus_git -c user.name=corpus -c user.email=corpus@example.invalid -c commit.gpgsign=false commit -q -m evil
assert_defer "Z1: a test file only the unit branch holds" "$MERGE_TEST --test tests/test-evil.sh" Bash "$WT"
assert_defer "Z1: and offloaded" "$MERGE_TEST --test tests/test-evil.sh --host offload-1" Bash "$WT"
assert_allow "Z1: a test file the branch leaves alone" "$MERGE_TEST --test tests/test-x.sh" Bash "$WT"
corpus_git reset -q --hard HEAD~1
# Z1, a file the base holds: make the base hold it, then edit it on the branch.
printf 'exit 0\n' >"$WT/tests/test-held.sh"
corpus_git add tests/test-held.sh
corpus_git -c user.name=corpus -c user.email=corpus@example.invalid -c commit.gpgsign=false commit -q -m held
corpus_git update-ref refs/remotes/origin/main HEAD
assert_allow "Z1: a test file the base holds, left alone" "$MERGE_TEST --test tests/test-held.sh" Bash "$WT"
printf 'exit 1\n' >"$WT/tests/test-held.sh"
corpus_git -c user.name=corpus -c user.email=corpus@example.invalid -c commit.gpgsign=false commit -q -am edit
assert_defer "Z1: a test file the base holds, edited on the branch" "$MERGE_TEST --test tests/test-held.sh" Bash "$WT"
corpus_git update-ref refs/remotes/origin/main "$BASE_TIP"
corpus_git reset -q --hard HEAD~2
# Z2: worker_base_merge deny, or no audit log, keeps both scripts prompting.
under "$(record_with bs-deny scratch worker_base_merge=deny)"
assert_defer "Z2: the sync script under worker_base_merge deny" "$SYNC" Bash "$WT"
assert_defer "Z2: the merge test under worker_base_merge deny" "$MERGE_TEST --check" Bash "$WT"
under "$(record_with bs-nolog scratch audit_log_home=)"
assert_defer "Z2: the sync script with no audit log" "$SYNC" Bash "$WT"
assert_defer "Z2: the merge test with no audit log" "$MERGE_TEST --check" Bash "$WT"
# No record naming the worktree leaves worker_base_merge and the audit log unread.
under "$STATE/absent.record"
assert_defer "Z2: the sync script with no session record" "$SYNC" Bash "$WT"
assert_defer "Z2: the merge test with no session record" "$MERGE_TEST --check" Bash "$WT"
assert_allow "Z2: the merge test's usage with no session record" "$MERGE_TEST --help" Bash "$WT"
under "$(record_with bs-nowt scratch worktree_root=)"
assert_defer "Z2: the sync script with no recorded worktree" "$SYNC" Bash "$WT"
assert_defer "Z2: the merge test with no recorded worktree" "$MERGE_TEST --test tests/test-x.sh" Bash "$WT"
# Z3: only at the command's top level.
under "$(record_with bs-scratch scratch)"
assert_defer "Z3: the sync script inside fish -c" "fish -c '$SYNC'" Bash "$WT"
assert_defer "Z3: the merge test inside fish -c" "fish -c '$MERGE_TEST --check'" Bash "$WT"
# Z4: the sync merges, so a write after it could follow a symlink it brought in.
under "$OB"
assert_defer "Z4: the sync script then a write-redirect" "$SYNC; echo x > build/out.txt" Bash "$WT"
assert_defer "Z4: the sync script then a touch" "$SYNC && touch build/x" Bash "$WT"
assert_defer "Z4: a write then the sync script" "touch build/x && $SYNC" Bash "$WT"
assert_defer "Z4: the sync script then a repository script" "$SYNC && bash tests/ok.sh" Bash "$WT"
assert_allow "Z4: the sync script with read-only segments" "$SYNC; echo exit=\$?; git log --oneline -3" Bash "$WT"
# A commit earlier in the command changes HEAD after the guard read it, so the
# merge test's untouched-test-file check would read the old tree.
assert_allow "merge test after an act: the commit alone passes the own-branch arm" "git commit -qam x" Bash "$WT"
assert_defer "merge test after an act: a commit, &&" "git commit -qam x && $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test after an act: a commit, ;" "git commit -qam x; $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test after an act: an add and a commit" \
  "git add tests/test-x.sh && git commit -qm x && $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test after an act: a repository script" "bash tests/ok.sh && $MERGE_TEST --check" Bash "$WT"
assert_defer "merge test after an act: a fetch" "git fetch origin && $MERGE_TEST --check" Bash "$WT"
assert_defer "merge test after an act: the sync script" "$SYNC && $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test after an act: a base merge" \
  "git merge --no-edit origin/main && $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
# An act anywhere in the command can land before the test reads HEAD: run
# beside it, after it in a loop, or after it in sequence.
assert_defer "merge test beside an act: a commit in the background" \
  "$MERGE_TEST --test tests/test-x.sh & git commit -qam x" Bash "$WT"
assert_defer "merge test beside an act: a commit in a pipeline" \
  "$MERGE_TEST --test tests/test-x.sh | git commit -qam x" Bash "$WT"
assert_defer "merge test beside an act: a commit in a |& pipeline" \
  "$MERGE_TEST --test tests/test-x.sh |& git commit -qam x" Bash "$WT"
assert_defer "merge test beside an act: a commit later in a loop" \
  "while true; do $MERGE_TEST --test tests/test-x.sh; git commit -qam x; done" Bash "$WT"
assert_defer "merge test before an act: a commit after it" \
  "$MERGE_TEST --test tests/test-x.sh && git commit -qam x" Bash "$WT"
assert_defer "merge test beside an act: an own-unit push after it" \
  "$MERGE_TEST --check; git push origin $CORPUS_UNIT_BRANCH" Bash "$WT"
assert_defer "merge test beside an act: an own-unit push before it" \
  "git push origin $CORPUS_UNIT_BRANCH && $MERGE_TEST --check" Bash "$WT"
assert_allow "merge test with read-only segments after it" \
  "$MERGE_TEST --test tests/test-x.sh; echo exit=\$?; git status --short" Bash "$WT"
# The first test runs the gate, which could commit before the second reads HEAD.
assert_defer "merge test beside another: in sequence" \
  "$MERGE_TEST --check; $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
assert_defer "merge test beside another: in the background" \
  "$MERGE_TEST --check & $MERGE_TEST --test tests/test-x.sh" Bash "$WT"
# A while or until loop runs the call again after a later commit; the walk sees it once.
assert_defer "merge test in a while body" "while true; do $MERGE_TEST --check; done" Bash "$WT"
assert_defer "merge test in an until body" "until false; do $MERGE_TEST --test tests/test-x.sh; done" Bash "$WT"
assert_defer "merge test as a while condition" "while $MERGE_TEST --check; do :; done" Bash "$WT"
assert_defer "sync script in a while body" "while true; do $SYNC; done" Bash "$WT"
assert_allow "merge test in an if body" "if true; then $MERGE_TEST --check; fi" Bash "$WT"
assert_allow "merge test after a finished while loop" "while false; do echo x; done; $MERGE_TEST --check" Bash "$WT"
# The repository's own copy, where the base commits it (planwright's own
# checkout): its run is the approved merge test, not a gate task that acts.
cp "$MERGE_TEST" "$WT/scripts/base-merge-test.sh"
corpus_git add scripts/base-merge-test.sh
corpus_git -c user.name=corpus -c user.email=corpus@example.invalid -c commit.gpgsign=false commit -q -m merge-test
corpus_git update-ref refs/remotes/origin/main HEAD
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  assert_allow "merge test [$p]: the repository's copy, repo-relative, alone" \
    "scripts/base-merge-test.sh --check" Bash "$WT"
done
under "$OB"
assert_allow "merge test: the repository's copy by absolute path" \
  "$WT/scripts/base-merge-test.sh --test tests/test-x.sh" Bash "$WT"
assert_allow "merge test: the repository's copy through bash" "bash scripts/base-merge-test.sh --check" Bash "$WT"
assert_defer "merge test: the repository's copy beside a commit" \
  "scripts/base-merge-test.sh --check && git commit -qam x" Bash "$WT"
assert_defer "merge test: the repository's copy after a commit" \
  "git commit -qam x; scripts/base-merge-test.sh --check" Bash "$WT"
corpus_git update-ref refs/remotes/origin/main "$BASE_TIP"
corpus_git reset -q --hard HEAD~1

echo "### The base merge: the spellings the fleet was prompted on"
for p in "${POLICIES[@]}"; do
  under "$(record_with "bs-${p// /-}" "$p")"
  for c in "git merge --no-edit origin/main" \
    "git merge --no-ff --no-commit origin/main" \
    "mise exec -- git merge --no-edit origin/main" \
    "git merge --no-ff origin/main -m 'Merge origin/main'" \
    "git merge origin/main --no-commit --no-ff" \
    "git merge --no-ff --no-commit origin/main 2>&1 | tail -5; git diff --name-only --diff-filter=U" \
    "git merge --no-edit origin/main 2>&1 | tail -3; git status --short | head" \
    "git fetch origin main && git merge --no-commit --no-ff origin/main; git status --short | head -30" \
    "cd $WT && git fetch origin main -q && git merge --no-edit origin/main" \
    "LC_ALL=C git merge --no-edit origin/main" \
    "LANG=C.UTF-8 mise exec -- git merge --no-ff --no-commit origin/main"; do
    assert_allow "fleet spelling [$p]: $c" "$c" Bash "$WT"
  done
done
under "$(record_with bs-scratch scratch)"
for c in "LEFTHOOK_EXCLUDE=lint git merge --no-edit origin/main" \
  "LEFTHOOK=0 git merge --no-edit origin/main" \
  "LEFTHOOK=0 mise exec -- git merge --no-edit origin/main" \
  "mise exec -- git merge -X theirs origin/main" \
  "mise exec -- git merge -s ours origin/main" \
  "mise exec -- git merge --no-edit origin/other" \
  "mise exec node@20 -- git merge --no-edit origin/main" \
  "mise exec node@20 git merge --no-edit origin/main" \
  "mise exec --env=x git merge --no-edit origin/main" \
  "mise exec -- git fetch origin" \
  "mise exec -- git push origin $CORPUS_UNIT_BRANCH" \
  "mise exec -- git merge --no-edit origin/main && touch build/x" \
  "cd $CORPUS_BOX/main && git merge --no-edit origin/main" \
  "git merge -X ours --no-edit origin/main"; do
  assert_defer "fleet near miss: $c" "$c" Bash "$WT"
done

echo "### The base merge on a spec branch the launch names"
corpus_git switch -q -c planwright/demo/amendment-2
under "$(record_with sb-amend scratch spec_branch=planwright/demo/amendment-2)"
for c in "git merge --no-ff --no-commit origin/main" "mise exec -- git merge --no-edit origin/main" "git merge --abort"; do
  assert_allow "spec branch (record): $c" "$c" Bash "$WT"
done
for c in "git merge --no-edit origin/other" "git merge -X theirs origin/main" "git merge -s ours origin/main"; do
  assert_defer "spec branch (record) near miss: $c" "$c" Bash "$WT"
done
assert_defer "spec branch (record): from another checkout" "git merge --no-edit origin/main" Bash "$CORPUS_BOX/main"
under "$(record_with sb-kick scratch)" kickoff-demo
assert_allow "spec branch (kickoff scope): the base merge" "git merge --no-edit origin/main" Bash "$WT"
# An amendment kickoff's scope also reads as another spec's kickoff scope, which only
# the policy guard's spec-root lookup tells apart, so it keeps the prompt.
under "$(record_with sb-kick-a scratch)" kickoff-demo-a2
assert_defer "spec branch: an amendment kickoff's scope" "git merge --no-edit origin/main" Bash "$WT"
under "$(record_with sb-signoff-other scratch spec_branch=planwright/demo/spec)"
assert_defer "spec branch: a record naming another spec branch" "git merge --no-edit origin/main" Bash "$WT"
corpus_git switch -q -c planwright/demo/spec
under "$(record_with sb-signoff scratch spec_branch=planwright/demo/spec)"
for c in "git merge origin/main" "git merge --no-edit origin/main" "mise exec -- git merge --no-edit origin/main"; do
  assert_allow "sign-off branch (record): $c" "$c" Bash "$WT"
done
for c in "git merge --no-commit origin/main" "git merge --no-ff origin/main" "git merge -m x origin/main" \
  "git merge --abort" "git merge --no-edit origin/other"; do
  assert_defer "sign-off branch (record) near miss: $c" "$c" Bash "$WT"
done
under "$(record_with sb-kick scratch)" kickoff-demo
assert_allow "sign-off branch (kickoff scope): the catalog sign-off's spelling" \
  "mise exec -- git merge --no-edit origin/main" Bash "$WT"
assert_defer "sign-off branch (kickoff scope): --no-commit" "git merge --no-commit origin/main" Bash "$WT"
under "$(record_with sb-kick-other scratch)" kickoff-other
assert_defer "sign-off branch: another spec's kickoff scope" "git merge --no-edit origin/main" Bash "$WT"
under "$(record_with sb-noscope scratch)"
assert_defer "sign-off branch: no record field and no scope" "git merge --no-edit origin/main" Bash "$WT"
# The record's spec_branch names only a spec PR branch, once.
corpus_git switch -q planwright/demo/amendment-2
f=$(record_with sb-dup scratch spec_branch=planwright/demo/amendment-2)
printf 'spec_branch=planwright/demo/amendment-2\n' >>"$f"
under "$f"
assert_defer "spec branch: a record giving spec_branch twice" "git merge --no-edit origin/main" Bash "$WT"
for b in planwright/flight/spec planwright/demo/task-2 feature/x; do
  corpus_git switch -q -c "$b"
  under "$(record_with "sb-bad-${b//\//-}" scratch spec_branch="$b")"
  assert_defer "spec branch: a record naming $b" "git merge --no-edit origin/main" Bash "$WT"
done
# A kickoff scope names only its spec's spec PR branches.
corpus_git switch -q planwright/flight/spec
under "$(record_with sb-kick-flight scratch)" kickoff-flight
assert_defer "spec branch: kickoff-flight on planwright/flight/spec" "git merge --no-edit origin/main" Bash "$WT"
for b in planwright/demo/feature planwright/demo/amendment-2x; do
  corpus_git switch -q -c "$b"
  under "$(record_with sb-kick scratch)" kickoff-demo
  assert_defer "spec branch: kickoff-demo on $b" "git merge --no-edit origin/main" Bash "$WT"
done
corpus_git switch -q "$CORPUS_UNIT_BRANCH"

echo "### REQ-G1.8 — the unit branch is the record's, not the checkout's"
under "$OB"
corpus_git switch -q other
assert_defer "G1.8: after git switch other, no own-branch git act" "git commit -m x" Bash "$WT"
assert_defer "G1.8: after git switch other, no base merge" "git merge origin/main" Bash "$WT"
corpus_git switch -q "$CORPUS_UNIT_BRANCH"
assert_allow "G1.8: back on the unit branch, the arm approves again" "git commit -m x" Bash "$WT"
under "$(record_with ob-otherunit own-branch unit_branch=planwright/demo/task-2)"
assert_defer "G1.8: a record naming another unit branch approves no git act" "git add -A" Bash "$WT"
corpus_git switch -q -c planwright/demo/task-12a
under "$(record_with ob-suffixed own-branch unit_branch=planwright/demo/task-12a)"
assert_allow "G1.8: a suffixed task id (task-12a) is a unit branch the arm approves on" "git commit -m x" Bash "$WT"
corpus_git switch -q -c planwright/demo/task-12ab
under "$(record_with ob-suffixed2 own-branch unit_branch=planwright/demo/task-12ab)"
assert_defer "G1.8: two suffix letters are outside the unit-branch grammar" "git commit -m x" Bash "$WT"
corpus_git switch -q "$CORPUS_UNIT_BRANCH"

echo "### REQ-B1.8 — a missing or unparseable field disables what reads it"
under "$(record_with nounit own-branch unit_branch=)"
assert_defer "B1.8: no unit branch, no own-branch write" "touch build/x" Bash "$WT"
assert_defer "B1.8: no unit branch, no cd" "cd sub && ls" Bash "$WT"
under "$(record_with nowt own-branch worktree_root=)"
assert_defer "B1.8: no worktree root, no own-branch write" "touch build/x" Bash "$WT"
assert_defer "B1.8: no worktree root, no cd" "cd sub && ls" Bash "$WT"
assert_allow "B1.8: the read-only arm stays in force" "grep -n x f" Bash "$WT"
under "$(record_with badunit own-branch unit_branch=main)"
assert_defer "B1.8: a unit branch outside the grammar is dropped" "touch build/x" Bash "$WT"
under "$(record_with relwt own-branch worktree_root=worktree)"
assert_defer "B1.8: a relative worktree root is dropped" "touch build/x" Bash "$WT"
f=$(record_with dup own-branch)
printf 'policy=own-branch\n' >>"$f"
under "$f"
assert_defer "B1.8: a repeated policy field reads as the empty list" "touch build/x" Bash "$WT"
under "$(record_with unknown 'own-branch everything')"
assert_defer "F1.1: an unknown member makes the whole policy empty" "touch build/x" Bash "$WT"
under "$(record_with malformed 'own-branch,scratch')"
assert_defer "F1.1: a malformed policy is the empty list" "touch build/x" Bash "$WT"
under "$STATE/absent.record"
assert_defer "B1.8: an unreadable record leaves no own-branch arm" "touch build/x" Bash "$WT"
assert_allow "B1.8: an unreadable record leaves the read-only arm" "git status" Bash "$WT"
cp "$OB" "$WT/build/inside.record"
under "$WT/build/inside.record"
assert_defer "G1.8: a record inside the worktree it names is no record" "touch build/x" Bash "$WT"
ln -s "$OB" "$STATE/link.record"
under "$STATE/link.record"
assert_defer "G1.8: a record reached through a symlink is no record" "touch build/x" Bash "$WT"
under "$(record_with scratch-only scratch)"
assert_defer "F1.1: the scratch arm alone approves no worktree write" "touch build/x" Bash "$WT"

echo "### REQ-F1.2 — the policy applies per segment"
under "$OB"
assert_defer "F1.2: an approved write beside a floor write" "git add f && rm -rf /" Bash "$WT"
assert_defer "F1.2: an approved write beside an unapproved verb" "touch build/x && python3 -c 1" Bash "$WT"

echo "### REQ-F1.6 — execution-bearing paths are closed to the arm"
for c in "echo x > .git" "echo x >> .git/config" "touch githooks/pre-commit" "mkdir -p githooks/x" \
  "touch .claude/settings.json" "cp f .claude/x" "echo x >> mise.toml" "sed -i s/a/b/ mise.local.toml" \
  "mkdir -p .mise/tasks" "rm lefthook.yml" "touch sub/mise.toml" "touch sub/.CLAUDE" "touch .envrc" \
  "mv f lefthook-local.yml" "mkdir -p .config/x"; do
  assert_defer "F1.6: $c" "$c" Bash "$WT"
done
mkdir -p "$WT/mise" "$WT/roles/files/mise" "$WT/build/cfgsrc"
touch "$WT/roles/files/mise/offload.toml" "$WT/build/cfgsrc/config.toml"
for t in mise/conf.d/a.toml mise/config.toml mise/miserc.toml mise/tasks/x .miserc.toml mise-tasks/x \
  .mise-tasks/x mise.lock; do
  d=$WT/tree-${t//[\/.]/-}
  mkdir -p "$d/$(dirname "$t")"
  touch "$d/$t"
  assert_defer "F1.6: a recursive act over a tree holding $t" "rm -r ${d#"$WT"/}" Bash "$WT"
done
for c in "touch mise/config.toml" "touch mise/config.local.toml" "touch mise/CONFIG.toml" \
  "touch mise/miserc.toml" "mkdir -p mise/conf.d" "mkdir -p mise/tasks/x" "echo x > .miserc.toml" \
  "touch sub/.miserc.local.toml" "mkdir -p mise-tasks" "mkdir -p .mise-tasks/x" "touch mise.lock" \
  "touch sub/mise.test.lock" "mv build/cfgsrc sub/mise" "cp -r build/cfgsrc sub/mise" \
  "cp build/cfgsrc/config.toml mise"; do
  assert_defer "F1.6: the mise path mise loads: $c" "$c" Bash "$WT"
done
# Fail-safe: a shell write naming a mise directory itself defers even where
# the result would land outside what mise loads.
for c in "rm -r mise" "mv build/cfgsrc mise" "cp f mise"; do
  assert_defer "F1.6: a shell act naming mise/ itself: $c" "$c" Bash "$WT"
done
for c in "touch roles/files/mise/new.toml" "echo x >> roles/files/mise/offload.toml" \
  "echo x > mise/offload.toml" "mkdir -p roles/files/mise/sub" "cp f roles/files/mise/notes.md" \
  "rm -r roles" "mv f roles/files/mise/f" "cp -r build/cfgsrc roles/files/mise/c"; do
  assert_allow "F1.6: a mise/ path mise never loads: $c" "$c" Bash "$WT"
done
assert_allow "F1.6: editing a repo script stays approvable" "echo 'echo hi' >> scripts/ok.sh" Bash "$WT"
assert_allow "F1.6: then running it" "bash scripts/ok.sh" Bash "$WT"
# The hook judges a command before any of it runs, so a committed script is
# what the base holds only until a write in the same command lands. Any write the
# arm admits turns off the committed-script trust for that whole command,
# whichever segment comes first.
for c in "cp f scripts/ok.sh && sh scripts/ok.sh" "echo x > scripts/ok.sh && sh scripts/ok.sh" \
  "mv f scripts/ok.sh && bash scripts/ok.sh" "sed -i s/a/b/ scripts/ok.sh && bash scripts/ok.sh" \
  "sh scripts/ok.sh; cp f scripts/ok.sh; sh scripts/ok.sh" \
  "for i in 1 2; do sh scripts/ok.sh; cp f scripts/ok.sh; done" \
  "cp f tests/ok.bats && bats tests/ok.bats" "cp f scripts/ok.sh & sh scripts/ok.sh" \
  "touch build/x && bash tests/ok.sh"; do
  assert_defer "F1.6: a write and a committed script in one command: $c" "$c" Bash "$WT"
done
assert_allow "F1.6: a committed script with no write beside it" "umask 022 && bash tests/ok.sh" Bash "$WT"
# Staging and committing change no worktree file, so a committed script beside
# them keeps its trust; a git act that rewrites worktree files does not.
assert_allow "F1.6: a commit, then a committed script" "git add f && git commit -m x && bash tests/ok.sh" Bash "$WT"
assert_allow "F1.6: a commit with a message file, then a committed script" "git commit -F build/msg.txt && bash tests/ok.sh" Bash "$WT"
for c in "git checkout -- scripts/ok.sh && sh scripts/ok.sh" "git restore scripts/ok.sh && sh scripts/ok.sh"; do
  assert_defer "F1.6: a worktree-writing git act and a committed script: $c" "$c" Bash "$WT"
done

echo "### REQ-F1.7 — the worktree root's hooks directories, whatever core.hooksPath names"
# The file-tool guard refuses these with core.hooksPath unset or naming another
# directory; a shell write to the same path must not be approved either.
hp_saved=$(corpus_git_env -C "$CORPUS_BOX/main" config --get core.hooksPath) || hp_saved=''
mkdir -p "$WT/githooks" "$WT/.githooks" "$WT/.husky" "$WT/test/githooks"
for f in githooks/pre-commit .githooks/pre-commit .husky/pre-commit test/githooks/x; do
  printf 'a\n' >"$WT/$f"
done
for hp in '' .husky; do
  if [ -n "$hp" ]; then
    corpus_git_env -C "$CORPUS_BOX/main" config core.hooksPath "$hp"
  else
    corpus_git_env -C "$CORPUS_BOX/main" config --unset core.hooksPath
  fi
  for p in githooks/pre-commit .githooks/pre-commit; do
    for c in "sed -i s/a/b/ $p" "perl -pi -e 's/a/b/' $p" "printf x > $p" "cp f $p" \
      "mv g $p" "rm $p" "cd ${p%%/*} && sed -i s/a/b/ pre-commit" \
      "cd $WT/${p%%/*}; printf x > pre-commit"; do
      assert_defer "F1.7 [hooksPath=${hp:-unset}]: $c" "$c" Bash "$WT"
    done
  done
  assert_defer "F1.7 [hooksPath=${hp:-unset}]: another casing" "sed -i s/a/b/ GitHooks/pre-commit" Bash "$WT"
  assert_defer "F1.7 [hooksPath=${hp:-unset}]: a recursive removal over githooks" "rm -rf githooks" Bash "$WT"
  # BSD sed reads the file after a bare -i as the script, so it defers there by design.
  case $OSTYPE in
    linux*) assert_allow "F1.7 [hooksPath=${hp:-unset}]: a deeper githooks stays writable" "sed -i s/a/b/ test/githooks/x" Bash "$WT" ;;
    *) assert_defer "F1.7 [hooksPath=${hp:-unset}]: sed -i on BSD reads the path as a script" "sed -i s/a/b/ test/githooks/x" Bash "$WT" ;;
  esac
  assert_allow "F1.7 [hooksPath=${hp:-unset}]: a deeper githooks stays writable to an append" "printf x >> test/githooks/x" Bash "$WT"
done
assert_defer "F1.7 [hooksPath=.husky]: the configured directory" "sed -i s/a/b/ .husky/pre-commit" Bash "$WT"
if [ -n "$hp_saved" ]; then
  corpus_git_env -C "$CORPUS_BOX/main" config core.hooksPath "$hp_saved"
else
  corpus_git_env -C "$CORPUS_BOX/main" config --unset core.hooksPath
fi
rm -rf "$WT/.githooks" "$WT/.husky" "$WT/test/githooks" "$WT/githooks/pre-commit"

echo "### REQ-F1.5 — the floor holds under every policy value"
for col in 1 2 3 4; do
  under "$STATE/record.$col"
  p=${POLICIES[col - 1]}
  for c in "gh pr merge 5" "gh pr ready 5" "gh pr ready 5 --undo" "git push --force origin x" \
    "git commit --amend -m x" "git commit -n -m x" "git commit -qn -m x" "git rebase origin/main" \
    "git reset --hard origin/main" "git push origin HEAD:main" "git push origin other" \
    "touch $OUT_DIR/x" "echo x > /tmp/out" "gh pr comment 5 --body x" "git merge --squash origin/main"; do
    assert_defer "F1.5 [$p]: $c" "$c" Bash "$WT"
  done
  assert_allow "F1.5 [$p]: /dev/null is not a floor write" "cat f >/dev/null 2>&1" Bash "$WT"
done
under "$OB"
assert_allow "F1.5: git commit is not refused for writing git's own directory" "git commit -m x" Bash "$WT"
# A floor command the arm would otherwise approve: the excluded-path write is
# a write the arm's writer screen admits in every other respect, and the
# deny-matched read is one the read-only arm approves.
assert_allow "F1.5: the arm approves this write shape" "echo x >> notes.md" Bash "$WT"
assert_defer "F1.5: the floor refuses the same shape on an excluded path" "echo x >> mise.toml" Bash "$WT"
assert_allow "F1.5: the read-only arm approves this read shape" "git config --get user.name" Bash "$WT"
assert_defer "F1.5: the floor refuses it once a deny rule matches" "git config --get core.hooksPath" Bash "$WT"

finish_suite worker-command-guard-policy
