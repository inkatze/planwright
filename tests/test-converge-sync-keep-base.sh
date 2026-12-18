#!/bin/bash
# Tests for scripts/converge-sync-main.sh's base-content keep: a base-merge
# commit carries the files the base brought exactly as the base has them,
# whatever a hook's autofix did, while a file the worker changed is still
# autofixed and the checking hooks still run. The fixture hooks stand in for
# an adopter's lefthook setup: an upper-casing *.fmt formatter (pre-commit
# and pre-merge-commit), a checker refusing a staged FORBIDDEN, and a
# commit-msg hook leaving a marker. Runs under /bin/bash (the 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
SYNC="$here/../scripts/converge-sync-main.sh"
TAB=$(printf '\t')

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$SYNC" ] || fail "scripts/converge-sync-main.sh missing or not executable"

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/converge-sync-keep.XXXXXX")
trap 'rm -rf "$SANDBOX"' EXIT

PLANWRIGHT_ADOPTER_OVERLAY="$SANDBOX/no-adopter"
PLANWRIGHT_LOCAL_CONFIG="$SANDBOX/local.yml"
export PLANWRIGHT_ADOPTER_OVERLAY PLANWRIGHT_LOCAL_CONFIG

set_knobs() {
  printf '%s\n' 'converge_sync_main: always' "$@" >"$PLANWRIGHT_LOCAL_CONFIG"
}

gitc() {
  _gitc_dir="$1"
  shift
  git -C "$_gitc_dir" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}

rec() { # <output> <tag> — the first record's second field
  printf '%s\n' "$1" | awk -F"$TAB" -v t="$2" '$1==t {print $2; exit}'
}
rec_text() { # <output> <tag> — the first record's last field
  printf '%s\n' "$1" | awk -F"$TAB" -v t="$2" '$1==t {print $NF; exit}'
}

HOOKS="$SANDBOX/hooks"
mkdir -p "$HOOKS"
cat >"$HOOKS/pre-commit" <<'EOF'
#!/bin/sh
# The autofix: upper-case each staged *.fmt file and stage the result.
git diff --cached --name-only --diff-filter=ACM | while IFS= read -r f; do
  case $f in
    *.fmt)
      tr 'a-z' 'A-Z' <"$f" >"$f.fix" && mv "$f.fix" "$f" && git add -- "$f" || exit 1
      ;;
  esac
done
# The checker: refuse a staged file holding the forbidden word.
if git diff --cached --name-only -z --diff-filter=ACM | xargs -0 grep -l FORBIDDEN -- 2>/dev/null | grep -q .; then
  echo "checker: FORBIDDEN found" >&2
  exit 1
fi
exit 0
EOF
cp "$HOOKS/pre-commit" "$HOOKS/pre-merge-commit"
cat >"$HOOKS/commit-msg" <<'EOF'
#!/bin/sh
printf 'ran\n' >>"$(git rev-parse --git-dir)/commit-msg-ran"
exit 0
EOF
chmod +x "$HOOKS/pre-commit" "$HOOKS/pre-merge-commit" "$HOOKS/commit-msg"

# The same autofix reading NUL-separated names, so a path holding a tab or a
# newline (which git quotes in a plain name list) is rewritten too.
ZHOOKS="$SANDBOX/zhooks"
mkdir -p "$ZHOOKS"
cat >"$ZHOOKS/pre-commit" <<'EOF'
#!/bin/bash
git diff --cached --name-only -z --diff-filter=ACM | while IFS= read -r -d '' f; do
  case $f in
    *.fmt)
      tr 'a-z' 'A-Z' <"$f" >"$f.fix" && mv "$f.fix" "$f" && git add -- "$f" || exit 1
      ;;
  esac
done
EOF
cp "$ZHOOKS/pre-commit" "$ZHOOKS/pre-merge-commit"
chmod +x "$ZHOOKS/pre-commit" "$ZHOOKS/pre-merge-commit"

# fixture <name> — a bare origin with `main`, a seed clone to push from
# (hook-free, as another team's already-landed history is), and a worker
# clone on a task branch whose own commits run the fixture hooks. The worker
# commits worker.fmt through the hooks. Sets T.
fixture() {
  T="$SANDBOX/$1"
  mkdir -p "$T"
  git -c init.defaultBranch=main init -q --bare "$T/origin.git"
  git clone -q "$T/origin.git" "$T/seed" 2>/dev/null
  printf 'base\n' >"$T/seed/shared.txt"
  printf 'BOTH SIDES\nKEEP\n\n\n\n\nTAIL\n' >"$T/seed/both.fmt"
  gitc "$T/seed" add -A
  gitc "$T/seed" commit -q -m "base"
  gitc "$T/seed" branch -M main
  gitc "$T/seed" push -q origin main
  git clone -q "$T/origin.git" "$T/worker" 2>/dev/null
  git -C "$T/worker" config user.name test
  git -C "$T/worker" config user.email test@example.invalid
  git -C "$T/worker" config commit.gpgsign false
  git -C "$T/worker" config core.hooksPath "$HOOKS"
  gitc "$T/worker" checkout -q -b planwright/demo/task-1
  printf 'worker file\n' >"$T/worker/worker.fmt"
  gitc "$T/worker" add worker.fmt
  gitc "$T/worker" commit -q -m "feat: worker adds worker.fmt"
}

advance_main() { # <file> <content>
  printf '%s\n' "$2" >"$T/seed/$1"
  gitc "$T/seed" add -A
  gitc "$T/seed" commit -q -m "advance $1"
  gitc "$T/seed" push -q origin main
}

run_sync() { # [args...] — sets OUT, ERR, RC
  local e="$SANDBOX/err"
  RC=0
  OUT=$("$SYNC" "$@" 2>"$e") || RC=$?
  ERR=$(cat "$e")
}

blob() { # <dir> <rev>:<path>
  gitc "$1" rev-parse -q --verify "$2" || true
}

# assert_base <case> — main.fmt in the worker's HEAD, index and working tree is
# origin/main's blob, and the head is a two-parent merge of origin/main.
assert_base() {
  [ "$(blob "$T/worker" HEAD:main.fmt)" = "$(blob "$T/worker" origin/main:main.fmt)" ] \
    || fail "$1: main.fmt was not committed as main has it: $(gitc "$T/worker" show HEAD:main.fmt)"
  [ -z "$(gitc "$T/worker" status --porcelain --untracked-files=no -- main.fmt)" ] \
    || fail "$1: main.fmt is left rewritten in the index or working tree: $(gitc "$T/worker" status --porcelain)"
  [ "$(gitc "$T/worker" rev-parse HEAD^2)" = "$(gitc "$T/worker" rev-parse origin/main)" ] \
    || fail "$1: the head is not a merge of origin/main"
  [ -z "$(gitc "$T/worker" rev-parse -q --verify MERGE_HEAD)" ] || fail "$1: a merge is still in progress"
}

# assert_kept <case> — assert_base, a clean tree, and the commit and the
# output record naming the restored path.
assert_kept() {
  assert_base "$1"
  [ -z "$(gitc "$T/worker" status --porcelain --untracked-files=no)" ] \
    || fail "$1: the tree is not clean after the sync: $(gitc "$T/worker" status --porcelain)"
  gitc "$T/worker" log -1 --format=%B | grep -q '^Planwright-Base-Kept: .*main\.fmt' \
    || fail "$1: the commit does not record the restored path: $(gitc "$T/worker" log -1 --format=%B)"
  [ "$(rec "$OUT" kept)" = "$(gitc "$T/worker" rev-parse HEAD)" ] \
    || fail "$1: no kept record naming the head: $OUT"
  case $(rec_text "$OUT" kept) in
    *main.fmt*) ;;
    *) fail "$1: the kept record does not name main.fmt: $OUT" ;;
  esac
}

# ---------------------------------------------------------------------------
# The worker's own file is autofixed as before (the fixture's own commit).
# ---------------------------------------------------------------------------
k0() {
  fixture k0
  [ "$(gitc "$T/worker" show HEAD:worker.fmt)" = "WORKER FILE" ] \
    || fail "k0: the fixture hook did not autofix the worker's own commit"
  echo "ok k0: a worker commit is autofixed by the fixture hooks"
}

# ---------------------------------------------------------------------------
# The sync's own merge: git commits the merge as it made it whatever the
# pre-merge-commit autofix staged, so main's file is committed as main has it,
# and the rewrite the hook left of it in the index and working tree is put
# back; the hook's change to a file both sides changed stays as before, and
# commit-msg still ran.
# ---------------------------------------------------------------------------
k1() {
  fixture k1
  set_knobs
  printf 'BOTH SIDES\nKEEP\n\n\n\n\nworker tail\n' >"$T/worker/both.fmt"
  gitc "$T/worker" commit -q -am "feat: worker edits the tail of both.fmt"
  printf 'main head\nKEEP\n\n\n\n\nTAIL\n' >"$T/seed/both.fmt"
  advance_main main.fmt "from main, lower case"
  rm -f "$T/worker/.git/commit-msg-ran"
  run_sync "$T/worker"
  [ "$RC" -eq 0 ] || fail "k1: the sync failed ($RC): $ERR"
  [ "$(rec "$OUT" sync)" = merged ] || fail "k1: expected sync merged: $OUT"
  assert_base k1
  [ "$(gitc "$T/worker" show :both.fmt)" = "$(printf 'MAIN HEAD\nKEEP\n\n\n\n\nWORKER TAIL')" ] \
    || fail "k1: the hook's fix of a file both sides changed did not stay staged as before"
  [ -s "$T/worker/.git/commit-msg-ran" ] || fail "k1: the commit-msg hook did not run on the merge"
  echo "ok k1: the sync's merge leaves main's file untouched and the worker's as before"
}

# ---------------------------------------------------------------------------
# The worker's file arriving changed in a resolution or plain-merge commit is
# autofixed in the commit (k4 and k6 carry main's side); here the plain merge
# brings a file both sides changed, whose autofix the commit keeps.
# ---------------------------------------------------------------------------
k1b() {
  fixture k1b
  set_knobs
  printf 'BOTH SIDES\nKEEP\n\n\n\n\nworker tail\n' >"$T/worker/both.fmt"
  gitc "$T/worker" commit -q -am "feat: worker edits the tail of both.fmt"
  printf 'main head\nKEEP\n\n\n\n\nTAIL\n' >"$T/seed/both.fmt"
  advance_main main.fmt "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 0 ] || fail "k1b: --commit-merge failed ($RC): $ERR"
  assert_kept k1b
  [ "$(gitc "$T/worker" show HEAD:both.fmt)" = "$(printf 'MAIN HEAD\nKEEP\n\n\n\n\nWORKER TAIL')" ] \
    || fail "k1b: a file both sides changed lost its autofix: $(gitc "$T/worker" show HEAD:both.fmt)"
  echo "ok k1b: a file both sides changed keeps its autofix in the merge commit"
}

# ---------------------------------------------------------------------------
# Nothing rewritten: no kept record, no trailer, the merge commit the hooks
# made is the head.
# ---------------------------------------------------------------------------
k2() {
  fixture k2
  set_knobs
  advance_main main.txt "plain"
  run_sync "$T/worker"
  [ "$RC" -eq 0 ] || fail "k2: the sync failed ($RC): $ERR"
  [ -z "$(rec "$OUT" kept)" ] || fail "k2: a kept record with nothing restored: $OUT"
  ! gitc "$T/worker" log -1 --format=%B | grep -q '^Planwright-Base-Kept:' \
    || fail "k2: a trailer with nothing restored"
  [ "$(gitc "$T/worker" reflog -1 --format=%gs)" != 'converge-sync-main: base content kept' ] \
    || fail "k2: the merge commit was replaced with nothing to restore"
  echo "ok k2: a merge the hooks left alone is not replaced"
}

# ---------------------------------------------------------------------------
# A checker hook still refuses: the merge is aborted, nothing is committed.
# ---------------------------------------------------------------------------
k3() {
  fixture k3
  set_knobs
  before=$(gitc "$T/worker" rev-parse HEAD)
  advance_main main.txt "FORBIDDEN content"
  run_sync "$T/worker"
  [ "$RC" -eq 6 ] || fail "k3: a checker refusal should park merge-failed (6), got $RC: $ERR"
  [ "$(gitc "$T/worker" rev-parse HEAD)" = "$before" ] || fail "k3: the head moved past a checker refusal"
  [ -z "$(gitc "$T/worker" rev-parse -q --verify MERGE_HEAD)" ] || fail "k3: the refused merge was left in progress"
  echo "ok k3: a checking hook still refuses the base merge"
}

# ---------------------------------------------------------------------------
# The plain merge the guard approves, committed through --commit-merge: the
# pre-commit autofix runs over every file main brought, and they are put back.
# ---------------------------------------------------------------------------
k4() {
  fixture k4
  set_knobs
  advance_main main.fmt "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  rm -f "$T/worker/.git/commit-msg-ran"
  before=$(gitc "$T/worker" rev-parse HEAD)
  GIT_AUTHOR_DATE='2001-02-03T04:05:06Z'
  export GIT_AUTHOR_DATE
  mkdir -p "$SANDBOX/k4-tmp"
  TMPDIR="$SANDBOX/k4-tmp" run_sync --commit-merge "$T/worker"
  unset GIT_AUTHOR_DATE
  [ "$RC" -eq 0 ] || fail "k4: --commit-merge failed ($RC): $ERR"
  [ -z "$(ls -A "$SANDBOX/k4-tmp")" ] || fail "k4: the keep left scratch behind: $(ls -A "$SANDBOX/k4-tmp")"
  [ "$(rec "$OUT" sync)" = merged ] || fail "k4: expected sync merged: $OUT"
  assert_kept k4
  [ -s "$T/worker/.git/commit-msg-ran" ] || fail "k4: the commit-msg hook did not run"
  [ "$(gitc "$T/worker" rev-parse HEAD^1)" = "$before" ] || fail "k4: the replaced commit lost its first parent"
  [ "$(gitc "$T/worker" log -1 --format='%an %ae %at')" = 'test test@example.invalid 981173106' ] \
    || fail "k4: the replaced commit lost its author: $(gitc "$T/worker" log -1 --format='%an %ae %at')"
  echo "ok k4: --commit-merge commits a plain base merge with main's files untouched"
}

# ---------------------------------------------------------------------------
# --commit-merge refuses what is not a clean merge of the fetched base.
# ---------------------------------------------------------------------------
k5() {
  fixture k5
  set_knobs
  before=$(gitc "$T/worker" rev-parse HEAD)
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 11 ] || fail "k5: --commit-merge with no merge in progress should exit 11, got $RC: $ERR"
  case $ERR in *merge-commit-refused*) ;; *) fail "k5: the refusal does not name its reason: $ERR" ;; esac

  advance_main main.txt "plain"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  printf 'smuggled\n' >"$T/worker/extra.txt"
  gitc "$T/worker" add extra.txt
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 11 ] || fail "k5: a merge carrying an extra change should exit 11, got $RC: $ERR"
  case $ERR in *'not exactly what merging'*) ;; *) fail "k5: the padded merge's refusal does not say so: $ERR" ;; esac
  [ "$(gitc "$T/worker" rev-parse HEAD)" = "$before" ] || fail "k5: a refused --commit-merge moved the head"
  [ -n "$(gitc "$T/worker" rev-parse -q --verify MERGE_HEAD)" ] || fail "k5: a refusal ended the merge"
  gitc "$T/worker" merge --abort

  # A merge of something other than origin/main.
  gitc "$T/worker" checkout -q -b side "$before"
  printf 'side\n' >"$T/worker/side.txt"
  gitc "$T/worker" add side.txt
  gitc "$T/worker" commit -q -m "feat: side"
  gitc "$T/worker" checkout -q planwright/demo/task-1
  gitc "$T/worker" merge -q --no-commit --no-ff side >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 11 ] || fail "k5: a merge of another branch should exit 11, got $RC: $ERR"
  case $ERR in *'does not merge the tip of origin/main'*) ;; *) fail "k5: the foreign merge's refusal does not say so: $ERR" ;; esac
  gitc "$T/worker" merge --abort

  # A merge of an older commit of origin/main, not its tip.
  advance_main main2.txt "second"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main~1 >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 11 ] || fail "k5: a merge of an older base commit should exit 11, got $RC: $ERR"
  case $ERR in *'does not merge the tip of origin/main'*) ;; *) fail "k5: the stale merge's refusal does not say so: $ERR" ;; esac
  gitc "$T/worker" merge --abort

  run_sync --commit-merge --commit-resolution demo/1 "$T/worker"
  [ "$RC" -eq 2 ] || fail "k5: --commit-merge with --commit-resolution should exit 2, got $RC: $ERR"
  case $ERR in *exclusive*) ;; *) fail "k5: the usage refusal does not name the exclusive flags: $ERR" ;; esac

  # refused_kept <case> <reason text> — exit 11 naming the reason, the head
  # unmoved, and the merge still in progress.
  refused_kept() {
    [ "$RC" -eq 11 ] || fail "k5: $1 should exit 11, got $RC: $ERR"
    case $ERR in *"$2"*) ;; *) fail "k5: the refusal of $1 does not say so: $ERR" ;; esac
    [ "$(gitc "$T/worker" rev-parse HEAD)" = "$before" ] || fail "k5: a refused $1 moved the head"
    [ -n "$(gitc "$T/worker" rev-parse -q --verify MERGE_HEAD)" ] || fail "k5: the refusal of $1 ended the merge"
  }

  # An octopus merge of the base tip and another commit.
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main side >/dev/null 2>&1
  run_sync --commit-merge "$T/worker"
  refused_kept 'an octopus merge' 'joins more than one commit'
  gitc "$T/worker" merge --abort

  # The clean merge of the base tip, under worker_base_merge: deny.
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null 2>&1
  set_knobs 'worker_base_merge: deny'
  run_sync --commit-merge "$T/worker"
  refused_kept 'a merge under deny' 'worker_base_merge is deny'
  set_knobs

  # The same merge beside an unstaged change.
  printf 'unstaged\n' >>"$T/worker/shared.txt"
  run_sync --commit-merge "$T/worker"
  refused_kept 'a merge beside an unstaged change' 'unstaged changes'
  gitc "$T/worker" merge --abort
  gitc "$T/worker" checkout -q -- shared.txt

  # A conflicted merge of the base tip.
  printf 'worker side\n' >"$T/worker/shared.txt"
  gitc "$T/worker" commit -q -am "feat: worker edits shared.txt"
  before=$(gitc "$T/worker" rev-parse HEAD)
  printf 'main side\n' >"$T/seed/shared.txt"
  advance_main main3.txt "third"
  gitc "$T/worker" fetch -q origin main
  ! gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null 2>&1 \
    || fail "k5: the fixture's conflicting merge went through"
  run_sync --commit-merge "$T/worker"
  refused_kept 'a conflicted merge' 'the merge has conflicts'
  gitc "$T/worker" merge --abort
  echo "ok k5: --commit-merge refuses a missing, padded, foreign, stale, octopus, denied, unstaged-beside, or conflicted merge, and --commit-resolution beside it"
}

# ---------------------------------------------------------------------------
# A resolved conflict under resolve: the resolution stands, and the files main
# brought beside it are put back.
# ---------------------------------------------------------------------------
k6() {
  fixture k6
  set_knobs 'worker_merge_conflict_policy: resolve'
  printf 'worker side\n' >"$T/worker/shared.txt"
  gitc "$T/worker" commit -q -am "feat: worker edits shared.txt"
  printf 'main side\n' >"$T/seed/shared.txt"
  advance_main main.fmt "from main, lower case"
  run_sync "$T/worker"
  [ "$RC" -eq 8 ] || fail "k6: expected the conflict left for resolution (8), got $RC: $ERR"
  printf 'resolved\n' >"$T/worker/shared.txt"
  gitc "$T/worker" add shared.txt
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 11 ] || fail "k6: --commit-merge on a resolve-mode merge should exit 11, got $RC: $ERR"
  case $ERR in *'commit it with --commit-resolution'*) ;; *) fail "k6: the refusal does not name --commit-resolution: $ERR" ;; esac
  mkdir -p "$SANDBOX/k6-tmp"
  TMPDIR="$SANDBOX/k6-tmp" run_sync --commit-resolution demo/1 "$T/worker"
  [ "$RC" -eq 0 ] || fail "k6: the resolution commit failed ($RC): $ERR"
  [ -z "$(ls -A "$SANDBOX/k6-tmp")" ] || fail "k6: the resolution left scratch behind: $(ls -A "$SANDBOX/k6-tmp")"
  [ "$(gitc "$T/worker" show HEAD:shared.txt)" = resolved ] || fail "k6: the resolution did not stand"
  assert_kept k6
  gitc "$T/worker" log -1 --format=%B | grep -q '^Planwright-Sign-Off:' \
    || fail "k6: the restored commit lost the sign-off trailer"
  echo "ok k6: a resolution commit keeps main's other files untouched"
}

# ---------------------------------------------------------------------------
# A resolution with an unstaged worker edit to a file main brought: the commit
# carries main's content, and the hooks' rewrite is not left staged for the
# next commit, while the worker's edit stays in the working tree.
# ---------------------------------------------------------------------------
k7() {
  fixture k7
  set_knobs 'worker_merge_conflict_policy: resolve'
  printf 'worker side\n' >"$T/worker/shared.txt"
  gitc "$T/worker" commit -q -am "feat: worker edits shared.txt"
  printf 'main side\n' >"$T/seed/shared.txt"
  advance_main main.fmt "from main, lower case"
  run_sync "$T/worker"
  [ "$RC" -eq 8 ] || fail "k7: expected the conflict left for resolution (8), got $RC: $ERR"
  printf 'resolved\n' >"$T/worker/shared.txt"
  gitc "$T/worker" add shared.txt
  printf 'worker scribble\n' >>"$T/worker/main.fmt"
  run_sync --commit-resolution demo/1 "$T/worker"
  [ "$RC" -eq 0 ] || fail "k7: the resolution commit failed ($RC): $ERR"
  [ "$(blob "$T/worker" HEAD:main.fmt)" = "$(blob "$T/worker" origin/main:main.fmt)" ] \
    || fail "k7: main.fmt was not committed as main has it"
  gitc "$T/worker" diff --cached --quiet HEAD -- main.fmt \
    || fail "k7: the hooks' rewrite of main.fmt is left staged: $(gitc "$T/worker" diff --cached HEAD -- main.fmt)"
  ! gitc "$T/worker" diff --quiet -- main.fmt || fail "k7: the worker's unstaged edit to main.fmt is gone"
  echo "ok k7: a resolution leaves no rewrite staged under the worker's unstaged edit"
}

# ---------------------------------------------------------------------------
# Named by a subdirectory, the script still keeps main's files.
# ---------------------------------------------------------------------------
k8() {
  fixture k8
  set_knobs
  mkdir -p "$T/worker/sub"
  printf 'x\n' >"$T/worker/sub/keep.txt"
  gitc "$T/worker" add sub/keep.txt
  gitc "$T/worker" commit -q -m "feat: a subdirectory"
  advance_main main.fmt "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker/sub"
  [ "$RC" -eq 0 ] || fail "k8: --commit-merge from a subdirectory failed ($RC): $ERR"
  assert_kept k8
  echo "ok k8: a subdirectory target keeps main's files as the top level does"
}

# ---------------------------------------------------------------------------
# A hook refusing the --commit-merge commit leaves the merge in progress (12);
# a hook moving HEAD past the merge commit parks (13), naming it.
# ---------------------------------------------------------------------------
k9() {
  fixture k9
  set_knobs
  before=$(gitc "$T/worker" rev-parse HEAD)
  advance_main main.txt "FORBIDDEN content"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 12 ] || fail "k9: a hook refusing the commit should exit 12, got $RC: $ERR"
  [ "$(gitc "$T/worker" rev-parse HEAD)" = "$before" ] && [ -n "$(gitc "$T/worker" rev-parse -q --verify MERGE_HEAD)" ] \
    || fail "k9: the refused commit did not leave the merge in progress"
  gitc "$T/worker" merge --abort

  fixture k9b
  set_knobs
  mkdir -p "$SANDBOX/hooks-mover"
  cp "$HOOKS/pre-commit" "$HOOKS/pre-merge-commit" "$HOOKS/commit-msg" "$SANDBOX/hooks-mover/"
  cat >"$SANDBOX/hooks-mover/post-commit" <<'EOF'
#!/bin/sh
m="$(git rev-parse --git-dir)/moved"
[ -e "$m" ] && exit 0
: >"$m"
git commit -q --allow-empty --no-verify -m "chore: a hook's own commit"
EOF
  chmod +x "$SANDBOX/hooks-mover/post-commit"
  git -C "$T/worker" config core.hooksPath "$SANDBOX/hooks-mover"
  advance_main main.fmt "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 13 ] || fail "k9: a hook moving HEAD past the merge should exit 13, got $RC: $ERR"
  case $(rec "$OUT" park) in base-keep-failed) ;; *) fail "k9: no base-keep-failed park record: $OUT" ;; esac
  case $OUT in *'is not a merge with a base parent'*) ;; *) fail "k9: the park does not say HEAD is no longer the merge: $OUT" ;; esac
  echo "ok k9: a refused commit leaves the merge (12), a moved HEAD parks (13)"

  # A hook swapping HEAD for a merge on the same first parent but another
  # second parent parks too.
  fixture k9c
  set_knobs
  mkdir -p "$SANDBOX/hooks-swapper"
  cp "$HOOKS/pre-commit" "$HOOKS/pre-merge-commit" "$HOOKS/commit-msg" "$SANDBOX/hooks-swapper/"
  cat >"$SANDBOX/hooks-swapper/post-commit" <<'EOF'
#!/bin/sh
m="$(git rev-parse --git-dir)/swapped"
[ -e "$m" ] && exit 0
: >"$m"
new=$(git commit-tree -p HEAD^1 -p HEAD^2^ -m "Merge an older base" HEAD^{tree}) || exit 1
git update-ref HEAD "$new"
EOF
  chmod +x "$SANDBOX/hooks-swapper/post-commit"
  git -C "$T/worker" config core.hooksPath "$SANDBOX/hooks-swapper"
  advance_main main.fmt "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 13 ] || fail "k9c: a hook swapping the merge's base parent should exit 13, got $RC: $ERR"
  case $OUT in *'is not the merge of'*) ;; *) fail "k9c: the park does not name the swapped merge: $OUT" ;; esac
  echo "ok k9c: a merge of another base commit parks (13)"
}

# ---------------------------------------------------------------------------
# A restored path holding a tab is named with a space in the kept record and
# the trailer, so neither gains a field.
# ---------------------------------------------------------------------------
k10() {
  fixture k10
  set_knobs
  git -C "$T/worker" config core.hooksPath "$ZHOOKS"
  advance_main "tab${TAB}name.fmt" "from main, lower case"
  gitc "$T/worker" fetch -q origin main
  gitc "$T/worker" merge -q --no-commit --no-ff origin/main >/dev/null
  run_sync --commit-merge "$T/worker"
  [ "$RC" -eq 0 ] || fail "k10: --commit-merge failed ($RC): $ERR"
  [ "$(blob "$T/worker" "HEAD:tab${TAB}name.fmt")" = "$(blob "$T/worker" "origin/main:tab${TAB}name.fmt")" ] \
    || fail "k10: the tab-named file was not committed as main has it"
  [ "$(printf '%s\n' "$OUT" | awk -F"$TAB" '$1 == "kept" { print NF; exit }')" = 3 ] \
    || fail "k10: the kept record does not hold three fields: $OUT"
  case $(rec_text "$OUT" kept) in
    *'tab name.fmt'*) ;;
    *) fail "k10: the kept record does not name the path with a space: $OUT" ;;
  esac
  ! gitc "$T/worker" log -1 --format=%B | grep '^Planwright-Base-Kept:' | grep -q "$TAB" \
    || fail "k10: the trailer carries a raw tab: $(gitc "$T/worker" log -1 --format=%B)"
  echo "ok k10: a tab in a restored path is a space in the kept record and trailer"
}

# ---------------------------------------------------------------------------
# A base file whose name holds a newline, left rewritten by the
# pre-merge-commit autofix, is restored like any other.
# ---------------------------------------------------------------------------
k11() {
  fixture k11
  set_knobs
  git -C "$T/worker" config core.hooksPath "$ZHOOKS"
  nl="new
line.fmt"
  advance_main "$nl" "from main, lower case"
  run_sync "$T/worker"
  [ "$RC" -eq 0 ] || fail "k11: the sync failed ($RC): $ERR"
  [ "$(blob "$T/worker" "HEAD:$nl")" = "$(blob "$T/worker" "origin/main:$nl")" ] \
    || fail "k11: the newline-named file was not committed as main has it"
  [ -z "$(gitc "$T/worker" status --porcelain --untracked-files=no)" ] \
    || fail "k11: the hook's rewrite of the newline-named file is left behind: $(gitc "$T/worker" status --porcelain)"
  echo "ok k11: a newline in a base file's name does not stop its restore"
}

# ---------------------------------------------------------------------------
# A post-merge hook amending the sync's merge (same parents, a base file
# rewritten) is caught: the base side is judged against what the merge
# yields, not against the head the hooks left.
# ---------------------------------------------------------------------------
k12() {
  fixture k12
  set_knobs
  mkdir -p "$SANDBOX/hooks-amender"
  cp "$HOOKS/pre-commit" "$HOOKS/pre-merge-commit" "$HOOKS/commit-msg" "$SANDBOX/hooks-amender/"
  cat >"$SANDBOX/hooks-amender/post-merge" <<'EOF'
#!/bin/sh
m="$(git rev-parse --git-dir)/amended"
[ -e "$m" ] && exit 0
: >"$m"
tr 'a-z' 'A-Z' <main.fmt >main.fmt.fix && mv main.fmt.fix main.fmt && git add main.fmt || exit 1
new=$(git commit-tree -p HEAD^1 -p HEAD^2 -m "Merge, amended by a hook" "$(git write-tree)") || exit 1
git update-ref HEAD "$new"
EOF
  chmod +x "$SANDBOX/hooks-amender/post-merge"
  git -C "$T/worker" config core.hooksPath "$SANDBOX/hooks-amender"
  advance_main main.fmt "from main, lower case"
  run_sync "$T/worker"
  [ "$RC" -eq 0 ] || fail "k12: the sync failed ($RC): $ERR"
  [ -e "$T/worker/.git/amended" ] || fail "k12: the fixture's post-merge hook did not run"
  assert_kept k12
  echo "ok k12: a post-merge hook's amend of a base file is put back"
}

# ---------------------------------------------------------------------------
# Under --commit-resolution, a worker's unstaged edit to a file named like one
# line of a base path holding a newline does not stand in for that path, so
# the hook's rewrite of it is restored, not only unstaged.
# ---------------------------------------------------------------------------
k13() {
  fixture k13
  set_knobs 'worker_merge_conflict_policy: resolve'
  git -C "$T/worker" config core.hooksPath "$ZHOOKS"
  nl="new
line.fmt"
  printf 'worker file\n' >"$T/worker/new"
  printf 'worker side\n' >"$T/worker/shared.txt"
  gitc "$T/worker" add new shared.txt
  gitc "$T/worker" commit -q -m "feat: worker edits shared.txt and adds new"
  printf 'main side\n' >"$T/seed/shared.txt"
  advance_main "$nl" "from main, lower case"
  run_sync "$T/worker"
  [ "$RC" -eq 8 ] || fail "k13: expected the conflict left for resolution (8), got $RC: $ERR"
  printf 'resolved\n' >"$T/worker/shared.txt"
  gitc "$T/worker" add shared.txt
  printf 'worker scribble\n' >>"$T/worker/new"
  run_sync --commit-resolution demo/1 "$T/worker"
  [ "$RC" -eq 0 ] || fail "k13: the resolution commit failed ($RC): $ERR"
  [ "$(blob "$T/worker" "HEAD:$nl")" = "$(blob "$T/worker" "origin/main:$nl")" ] \
    || fail "k13: the newline-named file was not committed as main has it"
  [ "$(cat "$T/worker/$nl")" = "from main, lower case" ] \
    || fail "k13: the hook's rewrite of the newline-named file is left in the working tree: $(cat "$T/worker/$nl")"
  ! gitc "$T/worker" diff --quiet -- new || fail "k13: the worker's unstaged edit to new is gone"
  echo "ok k13: an unstaged file named like one line of a newline path does not stop its restore"
}

# ---------------------------------------------------------------------------
# A configured merge strategy (pull.twohead, or the branch's mergeOptions)
# does not steer the sync's merge away from what merge-tree predicts, so the
# merge brings main's files and nothing is "put back" over a valid merge.
# ---------------------------------------------------------------------------
k14() {
  for how in twohead mergeoptions; do
    fixture "k14-$how"
    set_knobs
    case $how in
      twohead) git -C "$T/worker" config pull.twohead ours ;;
      mergeoptions) git -C "$T/worker" config branch.planwright/demo/task-1.mergeOptions '-s ours' ;;
    esac
    advance_main main.txt "plain"
    run_sync "$T/worker"
    [ "$RC" -eq 0 ] || fail "k14 ($how): the sync failed ($RC): $ERR"
    [ "$(blob "$T/worker" HEAD:main.txt)" = "$(blob "$T/worker" origin/main:main.txt)" ] \
      || fail "k14 ($how): the merge did not bring main.txt"
    [ -z "$(rec "$OUT" kept)" ] || fail "k14 ($how): a kept record over a valid merge: $OUT"
    ! gitc "$T/worker" log -1 --format=%B | grep -q '^Planwright-Base-Kept:' \
      || fail "k14 ($how): a false Planwright-Base-Kept trailer: $(gitc "$T/worker" log -1 --format=%B)"
  done
  echo "ok k14: a configured strategy does not turn the sync's merge into a false keep"
}

k0
k1
k1b
k2
k3
k4
k5
k6
k7
k8
k9
k10
k11
k12
k13
k14
echo "all converge-sync keep-base tests passed"
