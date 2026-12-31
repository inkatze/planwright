#!/bin/bash
# Tests for the repository's one named suite command
# (worker-permission-ergonomics REQ-A1.20, D-41): scripts/full-suite-command.sh
# reads `full_suite_command` at the primary checkout, and
# scripts/worker-session-record.sh declares the line that starts it, last in
# the session record. The guard's verdicts on that line are in
# tests/test-worker-command-guard-full-suite.sh.
# shellcheck disable=SC2319 # verdict takes the status of the condition before it
set -u
unset CDPATH
LC_ALL=C
export LC_ALL
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/core-shims.sh
. "$REPO_ROOT/tests/lib/core-shims.sh"
for v in $(inherited_planwright_names) $(compgen -e | grep -E '^(GIT|CLAUDE)_'); do
  unset "$v"
done
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
READER="$REPO_ROOT/scripts/full-suite-command.sh"
WRITER="$REPO_ROOT/scripts/worker-session-record.sh"

failures=0
passes=0
pass() {
  echo "ok: $1"
  passes=$((passes + 1))
}
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
# verdict <status> <name> <detail>
verdict() {
  if [ "$1" -eq 0 ]; then pass "$2"; else fail "$2 ($3)"; fi
}

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}

T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export PLANWRIGHT_FLEET_STATE_DIR="$T/fleet" PLANWRIGHT_ADOPTER_OVERLAY="$T/adopter"
mkdir -p "$HOME" "$T/adopter"
# Stack detection has its own suite; here it would only add declarations.
sed 's/^worker_stack_checks: true$/worker_stack_checks: false/' "$REPO_ROOT/config/defaults.yml" >"$T/defaults.yml"
export PLANWRIGHT_CONFIG_DEFAULTS="$T/defaults.yml"

MAIN=$T/main
WT=$MAIN/.claude/worktrees/demo-task-1
git init -q "$MAIN"
git -C "$MAIN" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$MAIN" worktree add -q -b planwright/demo/task-1 "$WT"
mkdir -p "$MAIN/.claude" "$WT/.claude" "$WT/sub"

# layer <repo-tracked|machine-local|adopter> <text or empty>
layer() {
  local f
  case $1 in
    repo-tracked) f=$MAIN/.claude/planwright.yml ;;
    machine-local) f=$MAIN/.claude/planwright.local.yml ;;
    adopter) f=$T/adopter/planwright.yml ;;
  esac
  if [ -n "$2" ]; then printf '%s\n' "$2" >"$f"; else rm -f "$f"; fi
}
# read_in <dir>: run the reader from <dir>, into OUT, ERR and RC.
read_in() {
  : >"$T/rerr"
  OUT=$(cd "$1" && /bin/sh "$READER" 2>"$T/rerr")
  RC=$?
  ERR=$(cat "$T/rerr")
}
# record [<recorder option>...]: write the worktree's record as a launcher
# does, into REC, its own stderr into $T/werr and the launch warning into
# $T/warn.
record() {
  REC=$(/bin/sh "$WRITER" write "$WT" "$@" --quiet 3>"$T/warn" 2>"$T/werr")
  WRC=$?
}
field() { sed -n "s/^$1=//p" "$REC"; }
# line_for <root> <words>: the declaration the launcher adds.
line_for() {
  printf '%s/scripts/detached-run.sh start -- %s/scripts/full-suite-run.sh --run <int> -- %s' "$1" "$1" "$2"
}

echo "### the reader"
read_in "$WT"
[ "$RC" = 0 ] && [ -z "$OUT$ERR" ]
verdict $? "the shipped default names no command, and says nothing" "rc=$RC out=$OUT err=$ERR"
layer repo-tracked 'full_suite_command: "make  check"  # the suite'
read_in "$WT"
[ "$RC" = 0 ] && [ "$OUT" = "make check" ] && [ -z "$ERR" ]
verdict $? "a repo-tracked value prints as its words" "rc=$RC out=$OUT err=$ERR"
read_in "$WT/sub"
sub=$OUT
read_in "$MAIN"
[ "$sub" = "make check" ] && [ "$OUT" = "make check" ]
verdict $? "a subdirectory and the primary checkout read the same value" "sub=$sub main=$OUT"
printf 'full_suite_command: make own\n' >"$WT/.claude/planwright.yml"
printf 'full_suite_command: make own\n' >"$WT/.claude/planwright.local.yml"
read_in "$WT"
own=$OUT
OUT=$(cd "$WT" && PLANWRIGHT_REPO_ROOT=$WT PLANWRIGHT_LOCAL_CONFIG=$WT/.claude/planwright.local.yml /bin/sh "$READER" 2>&1)
[ "$own" = "make check" ] && [ "$OUT" = "make check" ]
verdict $? "the worktree's own overlays are not read, named in the environment or not" "plain=$own env=$OUT"
rm -f "$WT/.claude/planwright.yml" "$WT/.claude/planwright.local.yml"
layer machine-local 'full_suite_command: make local'
read_in "$WT"
[ "$OUT" = "make local" ]
verdict $? "the machine-local layer wins over the repo-tracked one" "out=$OUT err=$ERR"
layer machine-local 'full_suite_command:'
read_in "$WT"
[ "$RC" = 0 ] && [ -z "$OUT$ERR" ]
verdict $? "an empty machine-local value turns the option off" "rc=$RC out=$OUT err=$ERR"
layer machine-local ''
layer adopter 'full_suite_command: make everywhere'
read_in "$WT"
[ "$OUT" = "make check" ] && [ -z "$ERR" ]
verdict $? "a repository's value stands beside an adopter one" "out=$OUT err=$ERR"
layer adopter ''
words=w
for i in $(seq 2 25); do words="$words w$i"; done
layer repo-tracked "full_suite_command: $words"
read_in "$WT"
[ "$OUT" = "$words" ]
verdict $? "a value at the word limit is usable" "rc=$RC err=$ERR"
/bin/sh "$READER" extra >"$T/o" 2>&1
[ "$?" = 2 ]
verdict $? "an argument is a usage error" "$(cat "$T/o")"

echo "### the record"
OWN='mix test <path>'
layer repo-tracked "worker_check_commands: $OWN"
record
[ "$WRC" = 0 ] && [ "$(field check_commands)" = "$OWN" ] && [ ! -s "$T/warn" ]
verdict $? "with the option empty the record gains nothing" "$(field check_commands) $(cat "$T/warn")"
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make check"
record
[ "$(field check_commands)" = "$OWN;$(line_for "$REPO_ROOT" "make check")" ] && [ ! -s "$T/warn" ]
verdict $? "the one declaration comes last, by the installed paths" "$(field check_commands) $(cat "$T/warn")"
cp "$REC" "$T/before"
printf 'full_suite_command: make own\n' >"$WT/.claude/planwright.yml"
record
cmp -s "$REC" "$T/before"
verdict $? "an edit in the worktree leaves the record as it was" "$(field check_commands)"
rm -f "$WT/.claude/planwright.yml"

echo "### the installed paths are the root's the worker resolves"
INST=$T/inst
mkdir -p "$INST/scripts"
cp "$REPO_ROOT/scripts/detached-run.sh" "$REPO_ROOT/scripts/full-suite-run.sh" "$INST/scripts/"
export PLANWRIGHT_ROOT=$INST
record
[ "$(field check_commands)" = "$OWN;$(line_for "$INST" "make check")" ]
verdict $? "a launcher running from another copy declares the exported root's paths" "$(field check_commands) $(cat "$T/warn")"
unset PLANWRIGHT_ROOT
record --root "$INST"
[ "$(field check_commands)" = "$OWN;$(line_for "$INST" "make check")" ]
verdict $? "a launcher that hands the worker a root declares that one's paths" "$(field check_commands) $(cat "$T/warn")"
CACHE=$HOME/.claude/plugins/cache/market/planwright
mkdir -p "$CACHE/1.0.0" "$CACHE/1.0.1"
cp -R "$INST/scripts" "$CACHE/1.0.0/"
cp -R "$INST/scripts" "$CACHE/1.0.1/"
jq -n --arg p "$CACHE/1.0.1" '{version: 2, plugins: {"planwright@market": [{scope: "user", installPath: $p}]}}' \
  >"$HOME/.claude/plugins/installed_plugins.json"
export PLANWRIGHT_ROOT=$CACHE/1.0.0
record
[ "$(field check_commands)" = "$OWN;$(line_for "$CACHE/1.0.1" "make check")" ]
verdict $? "an older cached copy gives way to the installed one" "$(field check_commands) $(cat "$T/warn")"
rm -rf "$HOME/.claude"

echo "### what adds no declaration, and says so"
# refused <name> <reason>: the last record kept the other declarations, added
# none, and its launch warning alone, giving <reason>, reached the launcher.
refused() {
  [ "$WRC" = 0 ] && [ "$(field check_commands)" = "$OWN" ] \
    && [ "$(grep full_suite_command "$T/warn" | grep -cF -- "$2")" = 1 ] \
    && [ "$(wc -l <"$T/warn")" -eq 1 ] && [ ! -s "$T/werr" ]
  verdict $? "$1" "rc=$WRC checks=$(field check_commands) warn=$(cat "$T/warn") err=$(cat "$T/werr")"
}
for name in 'in st' 'in=st'; do
  export PLANWRIGHT_ROOT="$T/$name"
  mkdir -p "$PLANWRIGHT_ROOT"
  cp -R "$INST/scripts" "$PLANWRIGHT_ROOT/"
  record
  refused "an installed path named '$name'" 'holds a character no declaration may'
done
export PLANWRIGHT_ROOT="$T/bare"
mkdir -p "$PLANWRIGHT_ROOT/scripts"
record
refused "an installed copy without the suite scripts" 'lacks the suite scripts'
unset PLANWRIGHT_ROOT
tab=$(printf '\t')
while IFS='|' read -r name reason value; do
  layer repo-tracked "worker_check_commands: $OWN
full_suite_command: $value"
  read_in "$WT"
  [ "$RC" = 1 ] && [ -z "$OUT" ] && [ "$(printf '%s\n' "$ERR" | grep -c full_suite_command)" = 1 ]
  verdict $? "$name: the reader prints no command and names the option" "rc=$RC out=$OUT err=$ERR"
  record
  refused "$name: the record keeps the other declarations alone" "$reason"
done <<EOF
a placeholder|not one plain command|make <int>
a quote inside the value|not one plain command|make "all checks" now
a variable|not one plain command|make \$SUITE
a leading assignment|starts with an option or an assignment|CI=1 make check
a leading option|starts with an option or an assignment|--check
a second command by ;|not one plain command|make check; make lint
a second command by &&|not one plain command|make check && make lint
a pipe|not one plain command|make check | tee log
a glob|not one plain command|make *
a tab|holds a control character|make${tab}check
more words than a declaration holds|has more than 25 words|$words one
EOF
layer repo-tracked "worker_check_commands: $OWN"
layer adopter 'full_suite_command: make everywhere'
read_in "$WT"
[ "$RC" = 1 ] && [ -z "$OUT" ]
verdict $? "an adopter value alone: the reader prints no command" "rc=$RC out=$OUT"
record
refused "an adopter value alone: the record keeps the other declarations alone" 'only in the adopter layer'
layer adopter ''
layer machine-local 'not flat'
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make check"
read_in "$WT"
[ "$RC" = 1 ] && [ -z "$OUT" ] && [ -n "$ERR" ]
verdict $? "an unreadable layer: the reader prints no command" "rc=$RC out=$OUT err=$ERR"
record
[ "$WRC" = 0 ] && ! grep -q '^check_commands=' "$REC" && [ "$(grep -c full_suite_command "$T/warn")" = 1 ]
verdict $? "an unreadable layer: no declaration at all, with the warning" "$(field check_commands) $(cat "$T/warn")"
layer machine-local ''

echo "### a repository's layers that cannot be read"
# quiet <name>: the last read named no command and said nothing.
quiet() {
  [ "$RC" = 0 ] && [ -z "$OUT$ERR" ]
  verdict $? "$1" "rc=$RC out=$OUT err=$ERR"
}
# warned <name> <reason>: the last read named no command, and said so in one
# line that names the option and gives <reason>.
warned() {
  [ "$RC" = 1 ] && [ -z "$OUT" ] && [ "$(printf '%s\n' "$ERR" | wc -l)" -eq 1 ] \
    && [ "$(printf '%s\n' "$ERR" | grep full_suite_command | grep -cF -- "$2")" = 1 ]
  verdict $? "$1" "rc=$RC out=$OUT err=$ERR"
}
KEEP_READER=$READER
mkdir -p "$T/partial"
cp -R "$REPO_ROOT/scripts" "$T/partial/"
READER=$T/partial/scripts/full-suite-command.sh
chmod -x "$T/partial/scripts/resolve-overlay-root.sh"
layer repo-tracked 'full_suite_command: make check'
read_in "$WT"
warned "an install whose layer lookup does not run: a set option is named" 'do not resolve'
layer repo-tracked "worker_check_commands: $OWN"
read_in "$WT"
quiet "an install whose layer lookup does not run: an option never set is not"
rm "$T/partial/scripts/resolve-overlay-root.sh"
layer repo-tracked 'full_suite_command: make check'
read_in "$WT"
warned "an install without the layer lookup: a set option is named" 'do not resolve'
READER=$KEEP_READER
mv "$MAIN/.claude/planwright.yml" "$T/held.yml"
mkdir "$T/shut"
git init -q "$T/shut"
mkdir "$T/shut/.claude"
cp "$T/held.yml" "$T/shut/.claude/planwright.yml"
chmod 000 "$T/shut/.claude"
if hermetic_access_denied r "$T/shut/.claude"; then
  read_in "$T/shut"
  warned "a layer directory that cannot be searched is named" 'cannot be searched'
else
  echo "skip: a layer directory that cannot be searched needs an unprivileged user"
fi
chmod 700 "$T/shut/.claude"
chmod 000 "$T/shut/.claude/planwright.yml"
if hermetic_access_denied r "$T/shut/.claude/planwright.yml"; then
  read_in "$T/shut"
  warned "a layer file that cannot be read is named" 'a layer is malformed'
else
  echo "skip: a layer file that cannot be read needs an unprivileged user"
fi
chmod 600 "$T/shut/.claude/planwright.yml"
layer machine-local 'not flat'
read_in "$WT"
quiet "a malformed layer that does not name the option is not named for it"
layer machine-local ''

layer adopter 'full_suite_command: make everywhere'
layer machine-local 'not flat'
read_in "$WT"
warned "an adopter value beside a malformed layer is named" 'a layer is malformed'
layer machine-local ''
layer adopter 'full_suite_command: make everywhere
not flat'
read_in "$WT"
warned "an adopter value in a malformed layer is named" 'a layer is malformed'
layer adopter ''
layer repo-tracked 'my_full_suite_command_note: x
not flat'
read_in "$WT"
quiet "a malformed layer whose key only contains the option's name is not named for it"
layer repo-tracked '# full_suite_command: make check
not flat'
read_in "$WT"
quiet "nor is one that names it in a comment"
layer adopter 'not flat'
layer repo-tracked 'full_suite_command: make check'
read_in "$WT"
warned "a repository's value beside a malformed adopter layer is named" 'a layer is malformed'
layer adopter ''
chmod 000 "$T/adopter"
if hermetic_access_denied r "$T/adopter"; then
  read_in "$WT"
  warned "a repository's value beside an adopter folder that cannot be searched is named" "the adopter layer's directory"
else
  echo "skip: an adopter folder that cannot be searched needs an unprivileged user"
fi
chmod 700 "$T/adopter"
mkdir -p "$T/above/held/overlay"
KEEP_ADOPTER=$PLANWRIGHT_ADOPTER_OVERLAY
PLANWRIGHT_ADOPTER_OVERLAY=$T/above/held/overlay
chmod 000 "$T/above"
if hermetic_access_denied r "$T/above"; then
  read_in "$WT"
  warned "nor is one below a folder that cannot be searched passed over" "the adopter layer's directory"
else
  echo "skip: a folder that cannot be searched needs an unprivileged user"
fi
chmod 700 "$T/above"
PLANWRIGHT_ADOPTER_OVERLAY=$T/above/none/overlay
read_in "$WT"
[ "$RC" = 0 ] && [ "$OUT" = "make check" ] && [ -z "$ERR" ]
verdict $? "an adopter folder that does not exist is no layer" "rc=$RC out=$OUT err=$ERR"
PLANWRIGHT_ADOPTER_OVERLAY=$KEEP_ADOPTER
layer repo-tracked ''

echo "### a layer that names the option and gives the config reader no value"
bom=$(printf '\357\273\277')
while IFS='|' read -r reason spelled; do
  layer repo-tracked "$(printf '%b' "$spelled")"
  read_in "$WT"
  warned "is named: ${spelled#"$bom"}" "$reason"
done <<EOF
plain|"full_suite_command": make check
flow|{full_suite_command: make check}
plain|${bom}full_suite_command: make check
malformed|{worker_stack_checks: false,\\n  worker_base_merge: allow, full_suite_command: make check}
flow|{worker_stack_checks: false,\\nworker_base_merge: allow, full_suite_command: make check}
flow|{worker_stack_checks: false,\\nfull_suite_command: make check,\\nworker_base_merge: allow}
flow|{worker_stack_checks: false,\\nfull_suite_command: make check, worker_base_merge: allow\\n, b: 2}
flow|{worker_base_merge: allow,\\nfull_suite_command: make\\ncheck, a: b}
flow|--- {worker_base_merge: allow,\\nfull_suite_command: make check\\n, b: 2}
flow|${bom}{worker_base_merge: allow,\\nfull_suite_command: make check\\n, b: 2}
flow|${bom} {worker_base_merge: allow,\\nfull_suite_command: make\\ncheck, a: b}
flow|[a: 1,\\nfull_suite_command: make check\\n, b: 2]
flow|{a: 5", b: "x # y", full_suite_command: make check}
plain|worker_stack_checks: false # full_suite_command
flow|{worker_stack_checks: false} # full_suite_command unset
EOF
while IFS= read -r spelled; do
  layer repo-tracked "$spelled"
  read_in "$WT"
  quiet "is not named: ${spelled#"$bom"}"
done <<EOF
# full_suite_command: make check
  # full_suite_command: make check
${bom}# full_suite_command: make check
my_full_suite_command: make check
other.full_suite_command: make check
full_suite_command_note: make check
"full_suite\\u005fcommand": make check
EOF
layer repo-tracked "\"full_suite_command\": make check
$(awk 'BEGIN { for (i = 0; i < 20000; i++) print "# a long comment line" }')"
OUT=$(trap '' PIPE && cd "$WT" && /bin/sh "$READER" 2>"$T/rerr")
RC=$?
ERR=$(cat "$T/rerr")
warned "is named by one line alone in a long layer, the pipe's signal ignored" 'plain'
layer repo-tracked '{worker_base_merge: allow}'
layer machine-local 'full_suite_command: make local'
read_in "$WT"
[ "$RC" = 0 ] && [ "$OUT" = "make local" ] && [ -z "$ERR" ]
verdict $? "a flow mapping in a layer that does not name the option stands in no one's way" "rc=$RC out=$OUT err=$ERR"
layer machine-local ''
layer repo-tracked 'full_suite_command: make check
worker_check_commands: "make full_suite_command"'
read_in "$WT"
[ "$RC" = 0 ] && [ "$OUT" = "make check" ] && [ -z "$ERR" ]
verdict $? "a layer's plain value stands where another line names the option" "rc=$RC out=$OUT err=$ERR"
layer repo-tracked 'full_suite_command: make check'
layer machine-local '"full_suite_command":'
read_in "$WT"
warned "is named where it was to turn the option off" 'in the machine-local layer'
layer machine-local '--- {a: 1, full_suite_command: ""}'
read_in "$WT"
warned "nor is it lost in a flow mapping behind a document marker" 'in the machine-local layer'
layer machine-local ''
layer adopter '"full_suite_command": make everywhere'
read_in "$WT"
[ "$RC" = 0 ] && [ "$OUT" = "make check" ] && [ -z "$ERR" ]
verdict $? "a repository's value stands beside an adopter's odd spelling" "rc=$RC out=$OUT err=$ERR"
layer repo-tracked ''
read_in "$WT"
warned "is named in the adopter layer where no repository layer sets the option" 'in the adopter layer'
layer adopter ''

echo "### the primary checkout is the recorder's"
mkdir -p "$T/elsewhere/.claude"
printf 'gitdir: %s\n' "$MAIN/.git" >"$T/elsewhere/.git"
printf 'full_suite_command: make elsewhere\n' >"$T/elsewhere/.claude/planwright.yml"
git -C "$MAIN" config core.worktree "$T/elsewhere"
read_in "$WT"
quiet "a value in a configured other working tree is not read"
layer repo-tracked 'full_suite_command: make check'
read_in "$WT"
warned "a value the layer lookup does not reach is named" 'do not resolve'
git -C "$MAIN" config --unset core.worktree
layer repo-tracked ''

echo "### a repository without a primary checkout"
git clone -q --bare "$MAIN" "$T/bare.git"
git -C "$T/bare.git" worktree add -q -b planwright/demo/task-2 "$T/bare-wt"
[ -e "$T/bare-wt/.git" ] || {
  echo "FAIL: fixture: $T/bare-wt was not built" >&2
  exit 1
}
read_in "$T/bare-wt"
quiet "a worktree of a bare repository, the option never set"
/bin/sh "$WRITER" write "$T/bare-wt" --quiet >"$T/o" 2>"$T/e" 3>"$T/w"
[ -s "$T/o" ] && [ ! -s "$T/w" ]
verdict $? "its launch warns of nothing" "out=$(cat "$T/o") fd3=$(cat "$T/w") err=$(cat "$T/e")"
mkdir -p "$T/bare-wt/.claude"
printf 'full_suite_command: make check\n' >"$T/bare-wt/.claude/planwright.yml"
read_in "$T/bare-wt"
warned "a value its worktree carries is named" 'no primary checkout resolves'
rm -r "$T/bare-wt/.claude"
layer adopter 'full_suite_command: make everywhere'
read_in "$T/bare-wt"
warned "an adopter value there is named" 'only in the adopter layer'
layer adopter ''

echo "### a repository whose git directory is not in its checkout"
# built <path>...: end the suite where a fixture's file is missing.
built() {
  local f
  for f in "$@"; do
    [ -e "$f" ] || {
      echo "FAIL: fixture: $f was not built" >&2
      exit 1
    }
  done
}
commit_in() { git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init; }
git init -q --separate-git-dir "$T/apart-git" "$T/apart"
commit_in "$T/apart"
git -C "$T/apart" worktree add -q -b planwright/demo/task-3 "$T/apart-wt"
built "$T/apart-git/HEAD" "$T/apart/.git" "$T/apart-wt/.git"
read_in "$T/apart"
quiet "a separate git directory, from the checkout, the option never set"
mkdir "$T/apart/.claude"
printf 'full_suite_command: make apart\n' >"$T/apart/.claude/planwright.yml"
read_in "$T/apart-wt"
warned "a separate git directory, from a linked worktree" 'does not name its primary checkout'
read_in "$T/apart"
warned "a separate git directory, from the checkout" 'the session recorder finds no primary checkout'
git init -q "$T/lib"
commit_in "$T/lib"
git -C "$MAIN" -c protocol.file.allow=always submodule --quiet add "$T/lib" lib
git -C "$MAIN/lib" worktree add -q -b planwright/demo/task-4 "$T/lib-wt"
built "$MAIN/lib/.git" "$T/lib-wt/.git"
read_in "$T/lib-wt"
quiet "a submodule's linked worktree, the option never set"
mkdir "$MAIN/lib/.claude"
printf 'full_suite_command: make lib\n' >"$MAIN/lib/.claude/planwright.yml"
read_in "$T/lib-wt"
warned "a submodule's linked worktree, the option set in the submodule" 'the session recorder finds no primary checkout'
mkdir -p "$T/other/.claude"
printf 'full_suite_command: make other\n' >"$T/other/.claude/planwright.yml"
git init -q --separate-git-dir "$T/other/.git" "$T/placed"
built "$T/other/.git/HEAD" "$T/placed/.git"
mkdir "$T/placed/.claude"
printf 'full_suite_command: make placed\n' >"$T/placed/.claude/planwright.yml"
read_in "$T/placed"
warned "a git directory placed in another folder, whose value is not read" 'lies in another folder'

echo "### the record's bounds"
suite_len=$(line_for "$REPO_ROOT" "make check" | wc -c)
OWN="mix $(printf '%*s' $((2048 - suite_len - 5)) '' | tr ' ' a)"
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make check"
record
got=$(field check_commands)
[ "${#got}" = 2048 ] && [ "$got" = "$OWN;$(line_for "$REPO_ROOT" "make check")" ] && [ ! -s "$T/warn" ]
verdict $? "a declaration that just fits the length bound is kept" "len=${#got} $(cat "$T/warn")"
OWN="${OWN}a"
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make check"
record
refused "a declaration past the length bound gives way alone" 'past 2048 bytes'
OWN='mix test <path>'
layer repo-tracked "worker_check_commands: $OWN
worker_hook_exclude: h"
record
# Hook names fill the record until the suite's line, with its separator,
# leaves it at the size bound exactly.
pad=$((4096 - $(wc -c <"$REC") - suite_len - 1))
hooks=$(printf '%*s' "$pad" '' | tr ' ' h | sed 's/\(h\{40\}\)h/\1 /g')h
layer repo-tracked "worker_check_commands: $OWN
worker_hook_exclude: $hooks
full_suite_command: make check"
record
[ "$(wc -c <"$REC")" -eq 4096 ] && [ "$(field check_commands)" = "$OWN;$(line_for "$REPO_ROOT" "make check")" ] && [ ! -s "$T/warn" ]
verdict $? "a declaration that just fits the record's size is kept" "size=$(wc -c <"$REC") $(cat "$T/warn")"
layer repo-tracked "worker_check_commands: $OWN
worker_hook_exclude: ${hooks}h
full_suite_command: make check"
record
refused "a declaration past the record's size gives way alone" 'past 4096 bytes'

echo "### the launch warning's channel"
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make <int>"
layer machine-local 'worker_stack_checks: maybe'
/bin/sh "$WRITER" write "$WT" >"$T/o" 2>"$T/e"
grep -q full_suite_command "$T/e" && grep -q worker_stack_checks "$T/e"
verdict $? "without --quiet every warning is on stderr" "$(cat "$T/e")"
/bin/sh "$WRITER" write "$WT" --quiet >"$T/o" 2>"$T/e" 3>"$T/w"
grep -q full_suite_command "$T/w" && ! grep -q worker_stack_checks "$T/w" && ! grep -q full_suite_command "$T/e"
verdict $? "with --quiet descriptor 3 carries the one warning alone" "fd3=$(cat "$T/w") err=$(cat "$T/e")"
/bin/sh "$WRITER" write "$WT" --quiet >"$T/o" 2>"$T/e" 3>&-
[ -s "$T/o" ] && grep -q full_suite_command "$T/e"
verdict $? "with --quiet and no descriptor 3 it is on stderr" "$(cat "$T/e")"
layer machine-local ''
layer repo-tracked "worker_check_commands: $OWN
full_suite_command: make check"
# A pipe whose one reader is gone before the recorder starts. The recorder
# itself writes this warning, so the pipe's signal would end it, not a child.
mkfifo "$T/pipe"
exec 8<>"$T/pipe"
exec 7>"$T/pipe"
exec 8<&-
OUT=$(PLANWRIGHT_ROOT=$T/bare /bin/sh "$WRITER" write "$WT" --quiet 3>&7 2>"$T/e")
RC=$?
exec 7>&-
[ "$RC" = 0 ] && [ -f "$OUT" ] && grep -q "^worktree_root=$WT\$" "$OUT"
verdict $? "a warning nobody reads leaves the worker its record" "rc=$RC out=$OUT err=$(cat "$T/e")"
OUT=$(/bin/sh "$WRITER" write "$WT" --quiet 3>&- 2>&-)
RC=$?
[ "$RC" = 0 ] && [ -f "$OUT" ]
verdict $? "a closed stderr leaves the worker its record" "rc=$RC out=$OUT"

echo "### the documentation"
# says <where> <text>: the option is documented there as what it is.
says() {
  case $2 in
    *"new permission wherever the suite command goes to the prompt without it: the repository's workers then run that command without a prompt, on code they have just changed too"*) pass "docs ($1): the option is a new permission" ;;
    *) fail "docs ($1): the new-permission sentence is missing" ;;
  esac
  case $2 in
    *"\`deny\` block is matched against the started line, not against the command named inside it"*) pass "docs ($1): what the deny block is matched against" ;;
    *) fail "docs ($1): the deny-block sentence is missing" ;;
  esac
}
says "options reference" "$(grep '^| .full_suite_command. |' "$REPO_ROOT/docs/options-reference.md")"
says "fleet guide" "$(awk '/^\*\*A repository.s one full suite command\.\*\*/ { on = 1 } on && /^The launcher.s .retire/ { exit } on' \
  "$REPO_ROOT/docs/fleet.md" | tr '\n' ' ')"

echo
echo "full-suite-command: $passes passed, $failures failed"
[ "$failures" -eq 0 ]
