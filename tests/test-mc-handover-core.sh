#!/bin/bash
# Tests for scripts/mc-handover.sh and scripts/mission-control-launch.sh as
# callers of the core's handover command (core-rewrite REQ-C1.10,
# control-plane REQ-J1.12): the generated brief and the judged take once a
# program's request ledger is on, and nothing changed while it is off.
#
# The scripts run from a copy of this tree whose launcher is a stub: it
# answers the handover verbs from files and hands every other verb to this
# tree's real launcher.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
real_root=$(cd "$here/.." && pwd -P)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
tab=$(printf '\t')
suite=test-mc-handover-core

tree=$(mktemp -d "${TMPDIR:-/tmp}/$suite-tree.XXXXXX") || exit 1
tree=$(cd "$tree" && pwd -P) || exit 1
trap 'rm -rf "$tree"' EXIT
cp -R "$real_root/scripts" "$real_root/config" "$tree/" || exit 1
mkdir -p "$tree/libexec" "$tree/stub"
CORE_STUB="$tree/stub"
export CORE_STUB
{
  printf '#!/bin/sh\n'
  printf 'real=%s\n' "'$real_root/libexec/planwright'"
  cat <<'STUB'
[ "${1-}" = handover ] || exec "$real" "$@"
verb=$2
printf '%s\n' "$*" >>"$CORE_STUB/log"
printf '%s %s\n' "$verb" "${PLANWRIGHT_CORE_NO_FETCH-unset}" >>"$CORE_STUB/nofetch"
case " $* " in *' --check '*) verb=check ;; esac
rc=0
[ ! -f "$CORE_STUB/$verb.rc" ] || rc=$(cat "$CORE_STUB/$verb.rc")
[ "$rc" = 0 ] || {
  echo "planwright: handover $verb: the stub refuses" >&2
  exit "$rc"
}
[ -f "$CORE_STUB/on" ] || exit 0
shift 2
out=''
file=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --out) out=$2 ;;
    --file) file=$2 ;;
  esac
  shift
done
case $verb in
  live) echo live ;;
  brief)
    printf '# The generated brief\n' >"$out"
    cp "$out" "$CORE_STUB/generated"
    printf '## Rules in force\n+ r-2: One\033[2J gate.\n'
    ;;
  is-brief)
    cmp -s "$file" "$CORE_STUB/generated" || {
      echo "planwright: handover is-brief: the brief is generated" >&2
      exit 1
    }
    ;;
  check) printf 'left\trequest:req-1\n' ;;
  take) printf 'left\trequest:req-1\ntook\tnext\tlast\nunread\tm-1\tnote from x: hello\n' ;;
esac
STUB
} >"$tree/libexec/planwright"
chmod +x "$tree/libexec/planwright"

repo_root=$tree
# shellcheck source=tests/lib/mc-handover-fixture.sh
. "$here/lib/mc-handover-fixture.sh"
trap 'cleanup; rm -rf "$tree"' EXIT

run mc-rules.sh add alpha --text "Never hand the operator a pane" --subject panes --source "operator, fixture" --date 2026-10-26
[ "$RC" = 0 ] || fail "fixture: the rule was not added: $ERR"
run mc-kb.sh init --program alpha
[ "$RC" = 0 ] || fail "fixture: the knowledge base was not initialised: $ERR"
run mc-rules.sh load alpha
digest=$(printf '%s\n' "$OUT" | sed -n 's/.*, digest \([0-9a-f]*\) -->.*/\1/p' | head -n 1)
printf '%s\n' "item q-1" "session mc-worker-1" >"$tmp/picture"

# core [<verb> <exit>]...: the next answers of the core's handover verbs,
# all passing but those named, with a new log.
core() {
  rm -f "$CORE_STUB"/*.rc "$CORE_STUB/log" "$CORE_STUB/nofetch"
  : >"$CORE_STUB/log"
  : >"$CORE_STUB/nofetch"
  while [ "$#" -gt 1 ]; do
    printf '%s\n' "$2" >"$CORE_STUB/$1.rc"
    shift 2
  done
}
brief_of() { printf '%s\n' "$fleet/mission-control/launch/$1/brief.md"; }
asked() { grep -c "^$1" "$CORE_STUB/log" 2>/dev/null; }

# next <launch args...>: launch a successor and wait for its shim to end.
next() {
  ho launch --program alpha "$@"
  N=$(col successor 2)
  [ -z "$N" ] || wait_done "$N"
}
# hand <from>: the holder writes the handover file.
hand() {
  ho write --program alpha --session "$1" --picture "$tmp/picture" --digest "$digest"
  [ "$RC" = 0 ] || fail "the holder's write exited $RC: $ERR"
}
verify() {
  ho verify --program alpha --session "$1" --picture "$tmp/picture" --digest "$digest" --ledger -
  [ "$RC" = 0 ] || fail "the self-check of $1 exited $RC: $OUT $ERR"
}

echo "# the ledger off, or no core that knows it: a handover is as before"
for how in off 69 2; do
  rm -f "$CORE_STUB/on"
  case $how in
    off) core ;;
    *) core live "$how" is-brief "$how" check "$how" take "$how" ;;
  esac
  ho launch --program alpha --asked
  [ "$RC" = 2 ] && ok "$how: a launch still needs its --brief" || fail "$how: no --brief exited $RC: $ERR"
  next --asked --brief "$tmp/brief.md"
  [ "$RC" = 0 ] || fail "$how: the launch exited $RC: $ERR"
  grep -qF 'Run program alpha.' "$(brief_of "$N")" && grep -qF '## Succession' "$(brief_of "$N")" \
    && ok "$how: the successor starts on the brief it was given" || fail "$how: the brief is not the one given"
  RUN_SESSION=s-1 ho verify --program alpha --session "$N" --picture "$tmp/picture" --digest "$digest" --ledger - --durable "$tmp/picture"
  RUN_SESSION=s-1 ho take --program alpha --session "$N" --window 1s
  [ "$RC" = 0 ] && ok "$how: it takes the name" || fail "$how: the take exited $RC: $ERR"
  case $OUT$ERR in *left*request* | *'stub refuses'*) fail "$how: the core's answer shows: $OUT $ERR" ;; *) ok "$how: nothing of the core's shows" ;; esac
  holder_is "$how: the name moved" "$N"
done
last=$N

echo "# the ledger on: the core writes the brief"
: >"$CORE_STUB/on"
core
hand "$last"
ho launch --program alpha --handover --brief "$tmp/brief.md"
[ "$RC" = 2 ] && ok "a brief of the session's own is refused" || fail "a given brief exited $RC: $ERR"
case $ERR in *generated*) ok "and the refusal says the brief is generated" ;; *) fail "the refusal does not say why: $ERR" ;; esac
core live 1
ho launch --program alpha --handover --brief "$tmp/brief.md"
[ "$RC" = 1 ] && ok "a store that cannot be read refuses the launch" || fail "an unreadable store exited $RC: $ERR"
case $ERR in *'the stub refuses'*) ok "with the core's reason" ;; *) fail "the reason is missing: $ERR" ;; esac
core brief 1
ho launch --program alpha --handover
[ "$RC" = 1 ] && ok "a brief that cannot be made refuses the launch" || fail "a refused brief exited $RC: $ERR"
case $ERR in *'the stub refuses'*) ok "with the core's reason" ;; *) fail "the reason is missing: $ERR" ;; esac
core
ho launch --program alpha --handover --cwd "$tmp/absent"
[ "$RC" != 0 ] || fail "a launch into no directory passed: $OUT"
case $OUT in *"brief$tab## Rules in force"*) ok "a launch that fails has said what changed" ;; *) fail "the changes are lost: $OUT $ERR" ;; esac
core
next --handover
[ "$RC" = 0 ] && ok "a refused brief leaves no successor pending" || fail "the launch exited $RC: $ERR"
head -n 1 "$(brief_of "$N")" | grep -qx '# The generated brief' && ok "the successor starts on the generated brief" \
  || fail "the brief is not the generated one: $(head -n 3 "$(brief_of "$N")")"
[ "$(printf '%s\n' "$OUT" | grep "^brief$tab")" = "brief$tab## Rules in force
brief$tab+ r-2: One[2J gate." ] && ok "and what changed since the last is printed" || fail "the brief's changes: $OUT"
grep -qF '## Succession' "$(brief_of "$N")" && fail "the shell added its own words to the brief" || ok "and nothing of the shell's is added to it"
grep -qF -- "--session $N --predecessor $last" "$CORE_STUB/log" && ok "the core is told who follows whom" || fail "the brief's call: $(cat "$CORE_STUB/log")"
[ -s "$CORE_STUB/nofetch" ] || fail "no call was logged"
grep -qv ' 1$' "$CORE_STUB/nofetch" && fail "a call may fetch the core" || ok "no call fetches the core"

echo "# the take is judged, then made"
verify "$N"
core check 1
ho take --program alpha --session "$N" --window 1s
[ "$RC" = 1 ] && ok "a refused take exits 1" || fail "a refused take exited $RC: $ERR"
holder_is "and the name stays" "$last"
[ "$(asked 'handover take --program alpha$')" = 0 ] && ok "and the core moves nothing" || fail "the core moved the name"
core
ho take --program alpha --session "$N" --window 1s
[ "$RC" = 0 ] && ok "a take the core passes goes on" || fail "the take exited $RC: $ERR"
[ "$(printf '%s\n' "$OUT" | grep -c "^left${tab}request:req-1")" = 1 ] && ok "what was not acknowledged is printed once" || fail "left lines: $OUT"
case $OUT in *"unread${tab}m-1"*) ok "the unread items are handed on" ;; *) fail "no unread line: $OUT" ;; esac
[ "$(printf '%s\n' "$OUT" | grep -c "^took$tab")" = 1 ] && ok "one took line, the script's own" || fail "took lines: $OUT"
holder_is "and the name moves" "$N"
last=$N

hand "$last"
next --handover
verify "$N"
core take 1
ho take --program alpha --session "$N" --window 1s
[ "$RC" = 0 ] && ok "a move the core cannot record leaves the take standing" || fail "the take exited $RC: $ERR"
case $ERR in *'the stub refuses'*) ok "and is warned" ;; *) fail "no warning: $ERR" ;; esac
last=$N

echo "# the operator's resume is judged like any take"
core check 1
res() {
  ho resume --program alpha --session s-attended --kind attended --picture "$tmp/picture" --digest "$digest" \
    --durable "$tmp/picture" --window 1s
}
res
[ "$RC" = 1 ] && ok "a refused resume exits 1" || fail "a refused resume exited $RC: $ERR"
holder_is "and the name stays" "$last"
core
res
[ "$RC" = 0 ] && ok "a resume the core passes goes on" || fail "the resume exited $RC: $ERR"
case $OUT in *"unread${tab}m-1"*) ok "with the unread items" ;; *) fail "no unread line: $OUT" ;; esac
holder_is "and the name moves" s-attended

echo "# the launcher starts a mission control on the generated brief alone"
core
rows=$(find "$fleet/mission-control/launch" "$fleet/mission-control/sessions" | grep -c .)
run mission-control-launch.sh launch --program alpha --kind mission-control --scope own-words --brief "$tmp/brief.md"
[ "$RC" = 2 ] && ok "a brief of the session's own is refused" || fail "the launcher exited $RC: $OUT $ERR"
case $ERR in *generated*) ok "with the core's reason" ;; *) fail "the reason is missing: $ERR" ;; esac
[ "$(find "$fleet/mission-control/launch" "$fleet/mission-control/sessions" | grep -c .)" = "$rows" ] \
  && ok "and nothing is started" || fail "a refused launch left something behind"
core
run mission-control-launch.sh launch --program alpha --kind worker --scope fixture-worker --brief "$tmp/brief.md"
[ "$(asked 'handover is-brief')" = 0 ] && ok "a worker's brief is not asked about" || fail "a worker's brief was judged"

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
