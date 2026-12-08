#!/bin/bash
# Tests for the worker-tier hooks-directory file-tool guard
# (worker-permission-ergonomics Task 16; REQ-F1.7, REQ-A1.15, REQ-B1.3).
# The worker profile used to deny `githooks/` and `.githooks/` at any depth, a
# rule that also refused `test/githooks/x` and left a `core.hooksPath` directory
# with another name open. The guard under test (scripts/worker-hooks-edit-guard.sh)
# refuses the directories git really runs hooks from, wherever they are named,
# and the profile's own rows are anchored at the worktree root.
# Every protected path is first shown against the PRE-CHANGE profile rules (the
# any-depth pair, pinned below), then against the shipped profile plus the
# guard. The fixtures are real git repositories under a mktemp folder; no live
# fleet state or config file is read.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="${WORKER_HOOKS_GUARD:-$REPO_ROOT/scripts/worker-hooks-edit-guard.sh}"
SETTINGS="$REPO_ROOT/config/worker-settings.json"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}
command -v git >/dev/null 2>&1 || {
  echo "FAIL: git is required to run this suite" >&2
  exit 1
}

T=$(mktemp -d "${TMPDIR:-/tmp}/hooks-edit-guard.XXXXXX") || exit 1
echo "scratch: $T"
cleanup() { rm -rf "$T" "$T-via"; }
trap cleanup EXIT

# Isolate from this machine's git configuration. The guard's other-checkout
# lookup clears GIT_CONFIG_GLOBAL and reads the user config under HOME, so HOME
# points here too; that lookup still reads the system config.
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config"
mkdir -p "$HOME"
: >"$T/gitconfig"
G() { git -c user.email=t@t -c user.name=t "$@"; }

# mkrepo <name> [<core.hooksPath>]: a repo with one commit and a linked worktree
# at $T/<name>-wt, standing in for the worker's worktree.
mkrepo() {
  G init -q -b main "$T/$1" || exit 1
  G -C "$T/$1" commit -q --allow-empty -m init || exit 1
  [ -z "${2:-}" ] || G -C "$T/$1" config core.hooksPath "$2"
  G -C "$T/$1" worktree add -q -b "wt-$1" "$T/$1-wt" || exit 1
  mkdir -p "$T/$1-wt/githooks" "$T/$1-wt/.githooks" "$T/$1-wt/test/githooks" "$T/$1-wt/src/githooks"
}
mkrepo plain
mkrepo rel hookdir
mkdir -p "$T/rel-wt/hookdir"
mkrepo abs "$T/abs-hooks"
mkdir -p "$T/abs-hooks"

payload() { # payload <tool> <path> <cwd>
  case $1 in
    NotebookEdit) jq -nc --arg t "$1" --arg p "$2" --arg c "$3" '{tool_name:$t, tool_input:{notebook_path:$p}, cwd:$c}' ;;
    *) jq -nc --arg t "$1" --arg p "$2" --arg c "$3" '{tool_name:$t, tool_input:{file_path:$p}, cwd:$c}' ;;
  esac
}

# decision <stdin payload> -> denied | deferred (the guard's stdout)
decision() {
  local out
  out=$("$GUARD" 2>&1) || :
  case $out in
    *'"permissionDecision":"deny"'*) echo denied ;;
    '') echo deferred ;;
    *) echo "other:$out" ;;
  esac
}

expect() { # expect <denied|deferred> <label> <payload>
  local got
  got=$(printf '%s' "$3" | decision)
  if [ "$got" = "$1" ]; then ok "$2 is $1"; else fail "$2: expected $1, got $got"; fi
}

[ -x "$GUARD" ] || fail "scripts/worker-hooks-edit-guard.sh is missing or not executable"

# --- the PRE-CHANGE profile, through the matcher model -----------------------
# shellcheck source=tests/lib/permission-matcher.sh
. "$REPO_ROOT/tests/lib/permission-matcher.sh"
PM_CWD="$T/plain-wt"
PM_HOME=/home/u
PM_SETTINGS_DIR=/opt/planwright/config
pre_rules='Bash(git push --force:*)
Edit(//**/githooks/**)
Edit(//**/.githooks/**)'
pm_load_rules "$pre_rules" '' 'Edit
Write' || fail "the pre-change rows did not load into the matcher model"
for p in .githooks/x githooks/x test/githooks/x src/githooks/x; do
  for tool in Edit Write; do
    case $(pm_decide_path "$tool" "$T/plain-wt/$p") in
      deny) ok "pre-change profile: $tool $p is denied" ;;
      *) fail "pre-change profile: $tool $p should be denied" ;;
    esac
  done
done
case $(pm_decide_path Write "$T/rel-wt/hookdir/x") in
  deny) fail "pre-change profile: a core.hooksPath directory named hookdir was denied (it was the open gap)" ;;
  *) ok "pre-change profile: the core.hooksPath directory hookdir/x is NOT denied (the gap the guard closes)" ;;
esac

# --- the shipped profile rows plus the guard ---------------------------------
shipped_deny=$(jq -r '.permissions.deny[]' "$SETTINGS")
shipped_allow=$(jq -r '.permissions.allow[]' "$SETTINGS")
pm_load_rules "$shipped_deny" '' "$shipped_allow" || fail "the shipped profile did not load into the matcher model"
for p in .githooks/x githooks/x; do
  for tool in Edit Write; do
    case $(PM_CWD="$T/plain-wt" pm_decide_path "$tool" "$T/plain-wt/$p") in
      deny) ok "shipped profile: $tool $p is denied by a row" ;;
      *) fail "shipped profile: $tool $p is not denied by a row" ;;
    esac
  done
done
for p in test/githooks/x src/githooks/x; do
  for tool in Edit Write; do
    case $(PM_CWD="$T/plain-wt" pm_decide_path "$tool" "$T/plain-wt/$p") in
      deny) fail "shipped profile: $tool $p is still denied by a row" ;;
      *) ok "shipped profile: $tool $p is not denied by a row" ;;
    esac
  done
done

# --- the guard: protected directories are refused ----------------------------
for tool in Edit Write MultiEdit; do
  expect denied "$tool .githooks/x" "$(payload "$tool" "$T/plain-wt/.githooks/x" "$T/plain-wt")"
  expect denied "$tool githooks/x" "$(payload "$tool" "$T/plain-wt/githooks/x" "$T/plain-wt")"
  expect denied "$tool core.hooksPath (relative) hookdir/x" "$(payload "$tool" "$T/rel-wt/hookdir/x" "$T/rel-wt")"
  expect denied "$tool core.hooksPath (absolute) abs-hooks/x" "$(payload "$tool" "$T/abs-hooks/x" "$T/abs-wt")"
done
# A relative core.hooksPath names a folder under the worktree top whatever the
# cwd, and git expands a `~/` one; both are refused as hooks directories.
hooks_refusal() { # hooks_refusal <label> <payload>
  case $(printf '%s' "$2" | "$GUARD" 2>&1) in
    *'"permissionDecision":"deny"'*'inside a git hooks directory'*) ok "$1 is refused as a hooks directory" ;;
    *) fail "$1 was not refused as a hooks directory" ;;
  esac
}
hooks_refusal "core.hooksPath (relative) from a subfolder cwd" "$(payload Write "$T/rel-wt/hookdir/x" "$T/rel-wt/src")"
# shellcheck disable=SC2088 # git expands the literal ~, not this shell
mkrepo tilde '~/th'
mkdir -p "$HOME/th"
hooks_refusal "a ~/ core.hooksPath" "$(payload Write "$HOME/th/x" "$T/tilde-wt")"
expect denied "NotebookEdit .githooks/x.ipynb" "$(payload NotebookEdit "$T/plain-wt/.githooks/x.ipynb" "$T/plain-wt")"
expect denied "Write to the default hooks dir of the common git directory" "$(payload Write "$T/plain/.git/hooks/pre-commit" "$T/plain-wt")"
expect denied "Write githooks/x on a relative path from a subdirectory cwd" "$(payload Write ../githooks/x "$T/plain-wt/src")"
expect denied "Write through a dot-dot spelling" "$(payload Write "$T/plain-wt/src/../githooks/x" "$T/plain-wt")"
ln -s "$T/plain-wt/githooks" "$T/plain-wt/hooklink"
expect denied "Write through a symlink to githooks" "$(payload Write "$T/plain-wt/hooklink/x" "$T/plain-wt")"
mkdir -p "$T/plain-wt/githooks/sub"
ln -s "$T/plain-wt/githooks/sub" "$T/plain-wt/src/lnk2"
expect denied "Write through symlink-then-dot-dot (the kernel resolves .. after the link)" "$(payload Write "$T/plain-wt/src/lnk2/../pre-commit" "$T/plain-wt")"
expect denied "Write through a relative symlink-then-dot-dot spelling" "$(payload Write src/lnk2/../pre-commit "$T/plain-wt")"
expect deferred "a harmless dot-dot spelling to a new file" "$(payload Write "$T/plain-wt/src/../README.md" "$T/plain-wt")"
expect denied "the primary checkout's githooks/x" "$(payload Write "$T/plain/githooks/x" "$T/plain-wt")"
expect denied "Edit of the primary checkout's githooks/pre-commit" "$(payload Edit "$T/plain/githooks/pre-commit" "$T/plain-wt")"
# A sibling linked worktree's hooks run on that worktree's next commit, so they
# are as protected as this worktree's own.
G -C "$T/plain" worktree add -q -b wt-sib "$T/plain-sib" || exit 1
mkdir -p "$T/plain-sib/githooks" "$T/plain-sib/.githooks" "$T/plain-sib/test/githooks"
expect denied "a sibling worktree's githooks/x" "$(payload Write "$T/plain-sib/githooks/x" "$T/plain-wt")"
expect denied "a sibling worktree's .githooks/x" "$(payload Write "$T/plain-sib/.githooks/x" "$T/plain-wt")"
expect denied "a sibling worktree's test/githooks/x (outside the worker's worktree)" "$(payload Write "$T/plain-sib/test/githooks/x" "$T/plain-wt")"
G -C "$T/rel" worktree add -q -b wt-rel-sib "$T/rel-sib" || exit 1
mkdir -p "$T/rel-sib/hookdir"
expect denied "a sibling worktree's relative core.hooksPath directory" "$(payload Write "$T/rel-sib/hookdir/x" "$T/rel-wt")"
G -C "$T/plain" config extensions.worktreeConfig true
G -C "$T/plain-sib" config --worktree core.hooksPath own-hooks
mkdir -p "$T/plain-sib/own-hooks"
expect denied "a sibling worktree's per-worktree core.hooksPath directory" "$(payload Write "$T/plain-sib/own-hooks/x" "$T/plain-wt")"
expect deferred "this worktree's own-hooks/x, which its config does not name" "$(payload Write "$T/plain-wt/own-hooks/x" "$T/plain-wt")"
# Another checkout's hooks run on that checkout's next commit too, whichever
# repository it belongs to.
G init -q -b main "$T/other" || exit 1
G -C "$T/other" config core.hooksPath githooks
mkdir -p "$T/other/githooks" "$T/other/test/githooks" "$T/loose/githooks" "$T/loose/GitHooks"
expect denied "another repository's githooks/x" "$(payload Write "$T/other/githooks/x" "$T/plain-wt")"
expect denied "a new file under another repository's .githooks/" "$(payload Write "$T/other/.githooks/new/x" "$T/plain-wt")"
case $(payload Write "$T/other/githooks/x" "$T/plain-wt" | "$GUARD" 2>&1) in
  *'another checkout'*) ok "the refusal names another checkout's directories" ;;
  *) fail "the refusal for another repository's githooks/x does not name another checkout" ;;
esac
mkdir -p "$T/bogus/githooks"
printf 'gitdir: %s\n' "$T/nowhere" >"$T/bogus/.git"
expect denied "a checkout whose .git git cannot read (fail closed)" "$(payload Write "$T/bogus/notes.txt" "$T/plain-wt")"
# Outside the worker's own worktree any githooks/ or .githooks/ component is
# refused at any depth: no checkout lookup can see a nested repository used as
# a hooks directory, a symlinked foreign one, or a core.worktree layout.
expect denied "another repository's test/githooks/x" "$(payload Write "$T/other/test/githooks/x" "$T/plain-wt")"
expect denied "a githooks/ in no repository" "$(payload Write "$T/loose/githooks/x" "$T/plain-wt")"
expect denied "a .githooks/ in no repository" "$(payload Write "$T/loose/.githooks/x" "$T/plain-wt")"
expect denied "a recased GitHooks/ in no repository" "$(payload Write "$T/loose/GitHooks/x" "$T/plain-wt")"
ln -s "$T/loose/githooks" "$T/plain-wt/src/ext-hooks"
expect denied "a symlink from the worktree to a foreign githooks/" "$(payload Write "$T/plain-wt/src/ext-hooks/x" "$T/plain-wt")"
expect deferred "a file outside the worktree with no hooks component" "$(payload Write "$T/loose/notes.txt" "$T/plain-wt")"
# The worktree exemption is exact: a recased spelling of it is another folder
# on a case-sensitive filesystem, and is refused anyway on a case-insensitive one.
expect denied "a recased spelling of the worktree with a githooks/ under it" "$(payload Write "$T/PLAIN-WT/a/githooks/x" "$T/plain-wt")"
mkdir -p "$T/plain-wt2/test/githooks"
expect denied "a sibling folder whose name extends the worktree's" "$(payload Write "$T/plain-wt2/test/githooks/x" "$T/plain-wt")"
# A worktree reached through a symlinked parent (macOS's /var is one) is still
# the worktree when the path is spelled the way the cwd is.
ln -s "$T" "$T-via"
expect deferred "test/githooks/x spelled through a symlinked parent, as the cwd is" "$(payload Write "$T-via/plain-wt/test/githooks/x" "$T-via/plain-wt")"
expect deferred "a relative test/githooks/x from a cwd under a symlinked parent" "$(payload Write test/githooks/x "$T-via/plain-wt/src/..")"
expect denied "githooks/x spelled through a symlinked parent" "$(payload Write "$T-via/plain-wt/githooks/x" "$T-via/plain-wt")"
expect deferred "test/githooks/x through a symlinked parent from a subfolder cwd" "$(payload Write "$T-via/plain-wt/test/githooks/x" "$T-via/plain-wt/src")"
# The cwd's spelling counts only when it resolves to the worktree: a cwd
# through a symlink into the worktree does not make the link's parent one.
mkdir -p "$T/alias/other/githooks"
ln -s "$T/plain-wt/src" "$T/alias/src"
expect denied "a githooks/ beside a symlink into the worktree, from that symlink" "$(payload Write "$T/alias/other/githooks/f" "$T/alias/src")"
# The other-checkout lookup reads that checkout's own config, so no GIT_*
# variable in the guard's environment can rename its hooks directory away or
# point the lookup at another repository.
G init -q -b main "$T/other2" || exit 1
G -C "$T/other2" config core.hooksPath myhooks
mkdir -p "$T/other2/myhooks"
got=$(payload Write "$T/other2/myhooks/x" "$T/plain-wt" | GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=elsewhere "$GUARD" 2>&1) || :
case $got in
  *'"permissionDecision":"deny"'*) ok "GIT_CONFIG_COUNT cannot move another checkout's hooks directory" ;;
  *) fail "GIT_CONFIG_COUNT moved another checkout's hooks directory: $got" ;;
esac
got=$(payload Write "$T/other2/myhooks/x" "$T/plain-wt" | GIT_CONFIG_PARAMETERS="'core.hookspath'='elsewhere'" "$GUARD" 2>&1) || :
case $got in
  *'"permissionDecision":"deny"'*) ok "GIT_CONFIG_PARAMETERS cannot move another checkout's hooks directory" ;;
  *) fail "GIT_CONFIG_PARAMETERS moved another checkout's hooks directory: $got" ;;
esac
got=$(payload Write "$T/other2/myhooks/x" "$T/plain-wt" | GIT_DIR="$T/plain/.git" "$GUARD" 2>&1) || :
case $got in
  *'"permissionDecision":"deny"'*'inside a git hooks directory'*) ok "GIT_DIR cannot point the other-checkout lookup at another repository" ;;
  *) fail "GIT_DIR pointed the other-checkout lookup at another repository: $got" ;;
esac

# --- the guard: payload fields are read as sent ---------------------------------
# A control character could split the fields the guard reads apart: a relative
# path carrying \001 then a directory made to match would be judged in that
# directory, while the tool writes under githooks/.
ctl=$(printf '\001')
mkdir -p "$T/plain-wt/scratch$ctl$T/plain-wt"
expect denied "a file_path carrying a \\001 field separator" "$(payload Write "githooks/x$ctl$T/plain-wt/scratch" "$T/plain-wt")"
expect denied "a file_path carrying a newline" "$(payload Write "$T/plain-wt/README
.md" "$T/plain-wt")"
expect denied "a cwd carrying a control character" "$(payload Write "$T/plain-wt/README.md" "$T/plain-wt$ctl")"
# NotebookEdit writes notebook_path, so a decoy file_path must not be the one judged.
expect denied "NotebookEdit with a decoy file_path" "$(jq -nc --arg p "$T/plain-wt/githooks/x.ipynb" --arg h "$T/plain-wt/README.md" --arg c "$T/plain-wt" '{tool_name:"NotebookEdit", tool_input:{file_path:$h, notebook_path:$p}, cwd:$c}')"
expect denied "a call carrying both path fields" "$(jq -nc --arg h "$T/plain-wt/README.md" --arg c "$T/plain-wt" '{tool_name:"Edit", tool_input:{file_path:$h, notebook_path:$h}, cwd:$c}')"
expect deferred "NotebookEdit of a harmless notebook" "$(payload NotebookEdit "$T/plain-wt/nb.ipynb" "$T/plain-wt")"
expect denied "a Write carrying only notebook_path" "$(jq -nc --arg h "$T/plain-wt/README.md" --arg c "$T/plain-wt" '{tool_name:"Write", tool_input:{notebook_path:$h}, cwd:$c}')"
del=$(printf '\177')
expect denied "a file_path carrying DEL" "$(payload Write "$T/plain-wt/README${del}.md" "$T/plain-wt")"
expect denied "a payload with no tool_name" "$(jq -nc --arg h "$T/plain-wt/README.md" --arg c "$T/plain-wt" '{tool_input:{file_path:$h}, cwd:$c}')"
expect denied "a tool_input that is a string" "$(jq -nc --arg c "$T/plain-wt" '{tool_name:"Write", tool_input:"x", cwd:$c}')"
expect denied "a file_path that is a number" "$(jq -nc --arg c "$T/plain-wt" '{tool_name:"Write", tool_input:{file_path:5}, cwd:$c}')"
expect denied "a cwd that is a number" "$(jq -nc --arg h "$T/plain-wt/README.md" '{tool_name:"Write", tool_input:{file_path:$h}, cwd:5}')"
got=$(cd "$T" && payload Write "$T/plain-wt/README.md" plain-wt | decision)
if [ "$got" = denied ]; then ok "a relative cwd naming a real folder is denied"; else fail "a relative cwd naming a real folder was $got"; fi
# With no cwd the guard places the call from its own working directory.
nocwd=$(jq -nc --arg h "$T/plain-wt/README.md" '{tool_name:"Write", tool_input:{file_path:$h}}')
nocwd_hook=$(jq -nc '{tool_name:"Write", tool_input:{file_path:"githooks/x"}}')
got=$(cd "$T/plain-wt" && printf '%s' "$nocwd" | decision)
if [ "$got" = deferred ]; then ok "no cwd: a harmless path from the guard's directory is deferred"; else fail "no cwd: a harmless path was $got"; fi
got=$(cd "$T/plain-wt" && printf '%s' "$nocwd_hook" | decision)
if [ "$got" = denied ]; then ok "no cwd: githooks/x from the guard's directory is denied"; else fail "no cwd: githooks/x was $got"; fi
# A symlinked leaf is judged where it points, dangling or not.
: >"$T/plain-wt/githooks/real-hook"
ln -s "$T/plain-wt/githooks/real-hook" "$T/plain-wt/src/leaf-file"
ln -s "$T/plain-wt/githooks/not-yet" "$T/plain-wt/src/leaf-dangling"
expect denied "a symlinked leaf to a hook file" "$(payload Write "$T/plain-wt/src/leaf-file" "$T/plain-wt")"
expect denied "a dangling symlinked leaf into githooks/" "$(payload Write "$T/plain-wt/src/leaf-dangling" "$T/plain-wt")"
# A `..` after a folder that does not exist cannot be placed without it, so it
# is refused, a harmless target included.
expect denied "a .. after a missing folder into githooks/" "$(payload Write "$T/plain-wt/nonexist/../githooks/x" "$T/plain-wt")"
expect denied "a .. after a missing folder to a harmless file" "$(payload Write "$T/plain-wt/nonexist/../README.md" "$T/plain-wt")"
# A path longer than PATH_MAX cannot be written, and long runs of `/` would
# make the walk quadratic past a hook timeout, so the length is bounded first.
long=$(printf '%5000s' '' | tr ' ' /)
expect denied "a path longer than PATH_MAX" "$(payload Write "$T/plain-wt$long/README.md" "$T/plain-wt")"
# The bound comes before any work that grows with the length: a huge path is
# refused at once, not after a hook timeout lets the call through.
huge=$(printf '%100000s' '' | tr ' ' a)
SECONDS=0
expect denied "a path of 100,000 bytes" "$(payload Write "$T/plain-wt/githooks/$huge" "$T/plain-wt")"
if [ "$SECONDS" -lt 10 ]; then ok "a 100,000-byte path is refused within 10 s"; else fail "a 100,000-byte path took ${SECONDS}s to refuse"; fi
at=$(printf "%$((4095 - ${#T} - 19))s" '' | tr ' ' /)
expect deferred "a path of 4095 bytes" "$(payload Write "$T/plain-wt$at/README.md" "$T/plain-wt")"
expect denied "a path of 4096 bytes" "$(payload Write "$T/plain-wt$at//README.md" "$T/plain-wt")"
expect denied "a cwd of PATH_MAX or longer" "$(payload Write "$T/plain-wt/README.md" "$T/plain-wt$long")"
# Each field is under the bound, but the joined path or its bytes are not.
expect denied "a relative path that reaches PATH_MAX joined to the cwd" "$(payload Write "src${at}README.md" "$T/plain-wt")"
e_acute=$(printf '\303\251')
wide=$(printf '%2500s' '' | sed "s/ /$e_acute/g")
expect denied "a path under PATH_MAX characters but over it in bytes" "$(payload Write "$T/plain-wt/$wide" "$T/plain-wt")"
run=$(printf '%2000s' '' | tr ' ' /)
expect denied "a run of slashes and dot components into githooks/" "$(payload Write "$T/plain-wt$run./././githooks//x" "$T/plain-wt")"
expect deferred "a run of slashes to a harmless file" "$(payload Write "$T/plain-wt$run/README.md" "$T/plain-wt")"
# A call runs few external commands: fork overhead is most of its cost on a
# loaded host.
mkdir -p "$T/stub/count"
for tool in git tr; do
  # shellcheck disable=SC2016 # the stub expands these, not this shell
  printf '#!/bin/sh\necho %s >>"$GUARD_COUNT"\nexec %s "$@"\n' "$tool" "$(command -v "$tool")" >"$T/stub/count/$tool"
  chmod +x "$T/stub/count/$tool"
done
# Each count is exact, so a stub never reached (or a guard that refused early)
# cannot pass, and the decision is checked too.
: >"$T/count-own"
got=$(payload Write "$T/plain-wt/README.md" "$T/plain-wt" | GUARD_COUNT="$T/count-own" PATH="$T/stub/count:$PATH" "$GUARD" 2>&1) || :
n_git=$(grep -c '^git$' "$T/count-own")
n_tr=$(grep -c '^tr$' "$T/count-own")
if [ -z "$got" ] && [ "$n_git" = 1 ] && [ "$n_tr" = 1 ]; then
  ok "a call in the worker's own worktree runs git and tr once each"
else
  fail "a call in the worker's own worktree ran git $n_git and tr $n_tr times: $got"
fi
: >"$T/count-other"
got=$(payload Write "$T/other/README.md" "$T/plain-wt" | GUARD_COUNT="$T/count-other" PATH="$T/stub/count:$PATH" "$GUARD" 2>&1) || :
n_git=$(grep -c '^git$' "$T/count-other")
if [ -z "$got" ] && [ "$n_git" = 2 ]; then ok "a call into another checkout runs git twice"; else fail "a call into another checkout ran git $n_git times: $got"; fi

# --- the guard: other paths pass ---------------------------------------------
for tool in Edit Write; do
  expect deferred "$tool test/githooks/x" "$(payload "$tool" "$T/plain-wt/test/githooks/x" "$T/plain-wt")"
  expect deferred "$tool src/githooks/x" "$(payload "$tool" "$T/plain-wt/src/githooks/x" "$T/plain-wt")"
  expect deferred "$tool README.md" "$(payload "$tool" "$T/plain-wt/README.md" "$T/plain-wt")"
done
expect deferred "Write docs/githooks.md" "$(payload Write "$T/plain-wt/docs/githooks.md" "$T/plain-wt")"
expect deferred "Write a core.hooksPath-named dir in a repo that does not set it" "$(payload Write "$T/plain-wt/hookdir/x" "$T/plain-wt")"
expect deferred "a tool the guard does not govern" "$(payload Bash "$T/plain-wt/githooks/x" "$T/plain-wt")"

# --- fail closed (REQ-B1.3) --------------------------------------------------
good=$(payload Write "$T/plain-wt/githooks/x" "$T/plain-wt")
expect denied "an unparsable payload" "not json at all"
expect denied "an empty payload" ""
expect denied "a payload that names no file path" '{"tool_name":"Write","tool_input":{},"cwd":"/x"}'

# A hook that crashes: stub tools that fail, found first on PATH. The protected
# path would be refused anyway, so the harmless one (through a symlink, so
# readlink runs) shows the refusal comes from the failure itself.
ln -s "$T/plain-wt/src" "$T/plain-wt/srclink"
harmless=$(payload Write "$T/plain-wt/srclink/x" "$T/plain-wt")
expect deferred "a harmless path through a symlink, with every tool working" "$harmless"
stub="$T/stub"
for tool in git jq tr readlink cat; do
  mkdir -p "$stub/$tool-dead"
  printf '#!/bin/sh\nexit 3\n' >"$stub/$tool-dead/$tool"
  chmod +x "$stub/$tool-dead/$tool"
  got=$(printf '%s' "$good" | PATH="$stub/$tool-dead:$PATH" "$GUARD" 2>&1) || :
  case $got in
    *'"permissionDecision":"deny"'*) ok "a crashing $tool still refuses the protected directory" ;;
    *) fail "a crashing $tool let githooks/x through: $got" ;;
  esac
  got=$(printf '%s' "$harmless" | PATH="$stub/$tool-dead:$PATH" "$GUARD" 2>&1) || :
  case $got in
    *'"permissionDecision":"deny"'*'fail closed'*) ok "a crashing $tool refuses even a harmless path" ;;
    *) fail "a crashing $tool did not fail closed on a harmless path: $got" ;;
  esac
done
# A crash that kills the guard's decision subshell outright, leaving no output
# behind: the outer backstop still refuses. The stub climbs to the guard's
# top-level child (however many subshells deep git runs) and kills that.
# Busybox ps (Alpine) has no -p, so /proc answers where ps cannot.
mkdir -p "$stub/git-kill"
cat >"$stub/git-kill/git" <<'STUB'
#!/bin/sh
args_of() { { ps -o args= -p "$1" || tr '\000' ' ' <"/proc/$1/cmdline"; } 2>/dev/null; }
ppid_of() { { ps -o ppid= -p "$1" || awk '{ sub(/.*\) /, ""); print $2 }' "/proc/$1/stat"; } 2>/dev/null | tr -d ' '; }
is_guard() { case $(args_of "$1") in */worker-hooks-edit-guard.sh*) return 0 ;; esac; return 1; }
p=$PPID
n=0
while [ "$n" -lt 20 ]; do
  pp=$(ppid_of "$p")
  [ -n "$pp" ] && [ "$pp" -gt 1 ] || exit 3
  if is_guard "$pp" && ! is_guard "$(ppid_of "$pp")"; then
    kill -9 "$p"
    exit 3
  fi
  p=$pp
  n=$((n + 1))
done
exit 3
STUB
chmod +x "$stub/git-kill/git"
got=$(printf '%s' "$harmless" | PATH="$stub/git-kill:$PATH" "$GUARD" 2>&1) || :
case $got in
  *'"permissionDecision":"deny"'*'stopped before it reached a decision'*) ok "a killed decision subshell is refused by the backstop" ;;
  *) fail "a killed decision subshell was not refused by the backstop: $got" ;;
esac
# A signal that would end the guard mid-decision still refuses. SIGINT and
# SIGQUIT are left out: a background job of a non-interactive shell starts with
# them ignored, so this harness cannot deliver them.
# The stub holds the guard inside its payload read until the signal is sent, so
# no host delay can let the guard finish first.
mkdir -p "$stub/cat-hang"
realcat=$(command -v cat)
# shellcheck disable=SC2016 # the stub expands these, not this shell
printf '#!/bin/sh\n: >"$GUARD_MARK"\nn=0\nwhile [ ! -e "$GUARD_RELEASE" ] && [ "$n" -lt 600 ]; do sleep 0.05; n=$((n + 1)); done\nexec %s\n' "$realcat" >"$stub/cat-hang/cat"
chmod +x "$stub/cat-hang/cat"
for sig in HUP TERM USR1 USR2 ALRM; do
  mark="$T/mark-$sig"
  release="$T/release-$sig"
  printf '%s' "$harmless" | GUARD_MARK=$mark GUARD_RELEASE=$release PATH="$stub/cat-hang:$PATH" "$GUARD" >"$T/sig-$sig.out" 2>&1 &
  gp=$!
  n=0
  while [ ! -e "$mark" ] && [ "$n" -lt 200 ]; do
    sleep 0.05
    n=$((n + 1))
  done
  kill -s "$sig" "$gp"
  : >"$release"
  wait "$gp" || :
  case $(cat "$T/sig-$sig.out") in
    *'"permissionDecision":"deny"'*) ok "SIG$sig mid-decision is refused" ;;
    *) fail "SIG$sig mid-decision left no refusal" ;;
  esac
done
# A signal landing while the decision is printed must not add a second
# document. An exported printf stands in for the final write and signals the
# guard right after it, at the top level only (not in a subshell).
z4() { # z4 <payload> -> the guard's output, signalled on its final write
  (
    # shellcheck disable=SC2329,SC2059 # exported to the guard, passing its own format through
    printf() {
      if [ "$BASH_SUBSHELL" = 0 ] && [ ! -e "$GUARD_Z4_MARK" ]; then
        : >"$GUARD_Z4_MARK"
        builtin printf "$@"
        kill -s TERM $$
        return
      fi
      builtin printf "$@"
    }
    export -f printf
    rm -f "$T/z4-mark"
    builtin printf '%s' "$1" | GUARD_Z4_MARK="$T/z4-mark" "$GUARD" 2>&1
  )
}
got=$(z4 "$good")
if [ -e "$T/z4-mark" ] && [ "$(builtin printf '%s\n' "$got" | grep -c .)" = 1 ]; then
  ok "a signal during the final write leaves exactly one decision"
else
  fail "a signal during the final write left: $got"
fi
# A missing hook script fails open (D-29 accepts it); the residual is documented.
if grep -q 'script is missing' "$REPO_ROOT/docs/permission-matcher-model.md"; then
  ok "the matcher model documents a missing hooks guard failing open"
else
  fail "docs/permission-matcher-model.md does not document a missing hooks guard failing open"
fi
# A path the guard cannot resolve (a symlink loop) is refused, never judged by spelling alone.
ln -s "$T/plain-wt/loop-b" "$T/plain-wt/loop-a"
ln -s "$T/plain-wt/loop-a" "$T/plain-wt/loop-b"
expect denied "a path through a symlink loop" "$(payload Write "$T/plain-wt/loop-a/x" "$T/plain-wt")"
# A working directory that is no repository: the hooks directory cannot be named.
mkdir -p "$T/norepo"
expect denied "a cwd outside any repository" "$(payload Write "$T/norepo/githooks/x" "$T/norepo")"
# A recased spelling reaches the same directory on a case-insensitive
# filesystem, so it is refused everywhere.
expect denied "a recased GitHooks/x" "$(payload Write "$T/plain-wt/GitHooks/x" "$T/plain-wt")"
expect denied "a recased .GITHOOKS/x" "$(payload Write "$T/plain-wt/.GITHOOKS/x" "$T/plain-wt")"
# A home-relative path is judged where it lands, and refused with no HOME.
# shellcheck disable=SC2088 # the literal ~ is the payload under test
tilde=$(payload Write '~/githooks/x' "$T/plain-wt")
HOME="$T/plain-wt" expect denied "a ~/ path into the worktree's githooks/" "$tilde"
# A `~user` path names another home the guard does not resolve, so it is
# refused rather than judged as a folder of that name under the cwd.
# shellcheck disable=SC2088 # the literal ~ is the payload under test
expect denied "a ~user/ path into another home's githooks/" "$(payload Write '~root/githooks/x' "$T/plain-wt")"
# shellcheck disable=SC2088 # the literal ~ is the payload under test
expect denied "a ~user path to a harmless file" "$(payload Write '~root/README.md' "$T/plain-wt")"
got=$(printf '%s' "$tilde" | env -u HOME "$GUARD" 2>&1) || :
case $got in
  *'"permissionDecision":"deny"'*'fail closed'*) ok "a ~/ path with HOME unset is refused" ;;
  *) fail "a ~/ path with HOME unset was not refused: $got" ;;
esac
# Both refusals are well-formed hook output Claude Code can parse.
for p in "$good" "not json at all"; do
  if printf '%s' "$p" | "$GUARD" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    ok "a refusal parses as a deny decision"
  else
    fail "a refusal is not a well-formed deny decision"
  fi
done
# The guard exits 0 on every path above, whatever it decided.
printf '%s' "$good" | "$GUARD" >/dev/null 2>&1
rc=$?
if [ "$rc" = 0 ]; then ok "the guard exits 0 with a decision"; else fail "the guard exited $rc"; fi

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
