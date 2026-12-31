#!/bin/bash
# Tests for scripts/mc-readiness.sh check as a caller of the core's readiness
# computation (`planwright readiness judge`).
#
# The scripts run from a copy of this tree whose launcher is a stub: it
# answers the readiness verb from files and hands every other verb to this
# tree's real launcher, so the step records still go through the core.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-readiness-core.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
real_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
check() { # <label> <command...>
  c_label=$1
  shift
  if "$@"; then ok "$c_label"; else fail "$c_label"; fi
}

tree=$(mktemp -d "${TMPDIR:-/tmp}/mc-readiness-core.XXXXXX") || exit 1
tree=$(cd "$tree" && pwd -P) || exit 1
cp -R "$real_root/scripts" "$real_root/config" "$tree/" || exit 1
mkdir -p "$tree/libexec" "$tree/stub"
CORE_STUB="$tree/stub"
export CORE_STUB
{
  printf '#!/bin/sh\n'
  printf 'real=%s\n' "'$real_root/libexec/planwright'"
  cat <<'STUB'
case ${1-} in
  readiness)
    printf '%s\n' "$*" >>"$CORE_STUB/log"
    printf '%s\n' "${PLANWRIGHT_CORE_NO_FETCH-unset}" >>"$CORE_STUB/nofetch"
    pwd -P >>"$CORE_STUB/cwd"
    # An older core refuses the flag and the moved cadence as a usage error.
    if [ -f "$CORE_STUB/older" ]; then
      case " $* " in *' --reread '* | *=moved@*) exit 2 ;; esac
    fi
    answer=$CORE_STUB/answer
    case " $* " in *' --reread '*) [ ! -f "$CORE_STUB/reread" ] || answer=$CORE_STUB/reread ;; esac
    [ ! -f "$answer" ] || sed "s/@HEAD@/$(cat "$CORE_STUB/head")/g" "$answer"
    [ ! -f "$CORE_STUB/then" ] || mv "$CORE_STUB/then" "$(cat "$CORE_STUB/then-at")"
    rc=0
    [ ! -f "$CORE_STUB/rc" ] || rc=$(cat "$CORE_STUB/rc")
    exit "$rc"
    ;;
esac
exec "$real" "$@"
STUB
} >"$tree/libexec/planwright"
chmod +x "$tree/libexec/planwright"

repo_root=$tree
# shellcheck source=tests/lib/mc-readiness-fixture.sh
. "$here/lib/mc-readiness-fixture.sh"
trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp" "$tree"' EXIT
# shellcheck source=tests/lib/mc-readiness-collect-fixture.sh
. "$here/lib/mc-readiness-collect-fixture.sh"
printf '%s\n' "$head" >"$CORE_STUB/head"

# core [<answer lines>...]: the stub's next answer, @HEAD@ standing for the
# pull request's head; CORE_RC sets its exit.
core() {
  rm -f "$CORE_STUB/answer" "$CORE_STUB/older" "$CORE_STUB/reread" "$CORE_STUB/log" "$CORE_STUB/nofetch" "$CORE_STUB/cwd"
  [ "$#" = 0 ] || printf '%s\n' "$@" >"$CORE_STUB/answer"
  printf '%s\n' "${CORE_RC:-0}" >"$CORE_STUB/rc"
}
check_pr() { PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh check --program alpha --repo acme/web --pr 7 "$@"; }

# The walk alone, with nothing judging beside it.
CORE_RC=1 core
check_pr
base_out=$OUT base_rc=$RC
check "with no worktree the core is not asked" [ ! -f "$CORE_STUB/log" ]

echo "# the switch off changes nothing (REQ-H1.5)"
core "switch${tab}off"
check_pr --worktree "$repo"
off_out=$OUT
CORE_RC=1 core
check_pr --worktree "$repo"
check "an off switch prints what a core that cannot run does" [ "$off_out" = "$OUT" ]
core "switch${tab}off"
PLANWRIGHT_CORE_NO_FETCH=1 check_pr --worktree "$repo"
expect_rc "and exits as the walk does" "$base_rc"
expect_no_out "no core line" "${tab}core${tab}"
case $(cat "$CORE_STUB/log" 2>/dev/null) in
  "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail --reread" | "readiness judge --repo acme/web --pr 7 --field ci=fail --reread")
    ok "the core is asked about the pull request with the walk's results"
    ;;
  *) fail "the core was asked: $(cat "$CORE_STUB/log" 2>/dev/null)" ;;
esac
check "a failed check is ci=fail" grep -q -- '--field ci=fail' "$CORE_STUB/log"
check "the core may be fetched, whatever the caller inherited" [ "$(cat "$CORE_STUB/nofetch" 2>/dev/null)" = unset ]
check "it runs from the worktree" [ "$(cat "$CORE_STUB/cwd" 2>/dev/null)" = "$repo" ]

echo "# the cadence field follows the walk's own cadence lines"
core "switch${tab}off"
check_pr --worktree "$repo"
check "a converged cadence is cadence=pass" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail --reread" ]
mv "$repo/.claude/steps/000001/002-done-convergence.rec" "$tmp/kept-completion.rec"
core "switch${tab}off"
check_pr --worktree "$repo"
mv "$tmp/kept-completion.rec" "$repo/.claude/steps/000001/002-done-convergence.rec"
expect_out "the walk's own cadence failed" "fail${tab}cadence${tab}convergence: no completion record"
check "a failed cadence is cadence=fail" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail --reread" ]
git init -q "$tmp/unrelated"
core "switch${tab}off"
check_pr --worktree "$tmp/unrelated"
expect_out "the walk could not audit the cadence" "fail${tab}cadence${tab}not audited: "
check "a cadence not audited sends none" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field ci=fail --reread" ]
chmod 000 "$repo/.claude/steps"
if [ ! -r "$repo/.claude/steps" ]; then
  core "switch${tab}off"
  check_pr --worktree "$repo"
  chmod 700 "$repo/.claude/steps"
  expect_rc "step records that cannot be read refuse the check" 1
  check "and the core is not asked" [ ! -f "$CORE_STUB/log" ]
else
  chmod 700 "$repo/.claude/steps"
fi
# The audit's own lines, as a stub prints them from $CORE_STUB/audit.
cp "$tree/scripts/step-run.sh" "$tmp/step-run.kept"
cat >"$tree/scripts/step-run.sh" <<'STUB'
h=
while [ "$#" -gt 0 ]; do [ "$1" = --head ] && h=$2; shift; done
says=$(dirname "$0")/../stub/audit
[ ! -f "$says-$h" ] || says=$says-$h
sed "s/@HEAD@/$h/" "$says"
! grep -q '^gap' "$says"
STUB
cp "$tree/scripts/step-run.sh" "$tmp/step-run.stub"
audit_says() { printf '%s\n' "$@" >"$CORE_STUB/audit"; }
audit_says "gap${tab}convergence${tab}unaudited${tab}polish" "audit${tab}gaps${tab}@HEAD@"
core "switch${tab}off"
check_pr --worktree "$repo"
expect_out "a record failing the truth check is not audited" "fail${tab}cadence${tab}not audited: convergence: "
check "a cadence only not audited sends none" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field ci=fail --reread" ]
audit_says "gap${tab}convergence${tab}unaudited${tab}polish" "gap${tab}pre-pr${tab}missing${tab}pr-open" "audit${tab}gaps${tab}@HEAD@"
core "switch${tab}off"
check_pr --worktree "$repo"
check "a real gap beside a cadence not audited is cadence=fail" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail --reread" ]
audit_says "audit${tab}complete${tab}$H"
core "switch${tab}off"
check_pr --worktree "$repo"
expect_out "an audit at another head" "fail${tab}cadence${tab}the configured cadence was not audited at "
check "a cadence not audited at the head is cadence=fail" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail --reread" ]
audit_says "covered${tab}convergence" "gap${tab}post-pr${tab}stale${tab}$H" "audit${tab}gaps${tab}@HEAD@"
printf '%s\n' "audit${tab}complete${tab}$H" >"$CORE_STUB/audit-$H"
core "switch${tab}off"
check_pr --worktree "$repo"
expect_out "a commit past the last completed point" "fail${tab}cadence${tab}post-pr: completed only at "
check "a cadence failed for that alone is cadence=moved, from the head it completed at" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=moved@$H..$head --field ci=fail --reread" ]
printf '%s\n' "gap${tab}post-pr${tab}mismatch${tab}head:polish" "audit${tab}gaps${tab}$H" >"$CORE_STUB/audit-$H"
core "switch${tab}off"
check_pr --worktree "$repo"
check "a gap the audit finds at that head too makes it cadence=fail" \
  [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail --reread" ]
printf '%s\n' "audit${tab}complete${tab}$H" >"$CORE_STUB/audit-$H"
for more in "gap${tab}pre-pr${tab}missing${tab}pr-open" "gap${tab}convergence${tab}unaudited${tab}polish" "gap${tab}convergence${tab}stale${tab}$H"; do
  audit_says "gap${tab}post-pr${tab}stale${tab}$H" "$more" "audit${tab}gaps${tab}@HEAD@"
  core "switch${tab}off"
  check_pr --worktree "$repo"
  check "beside $(printf '%s' "$more" | cut -f 2,3) it is cadence=fail" \
    [ "$(cat "$CORE_STUB/log")" = "readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail --reread" ]
done
cp "$tmp/step-run.kept" "$tree/scripts/step-run.sh"

echo "# a difference on ci is read again, once, before it counts (REQ-H1.14)"
again() { printf '%s\n' "switch${tab}off" "again${tab}ci" >"$CORE_STUB/reread"; }
cp "$tmp/pr.json" "$tmp/pr.json.kept"
# The checks turn green once the core has been asked the first time.
jq '.statusCheckRollup = [{"__typename": "CheckRun", "name": "build", "workflowName": "ci", "status": "COMPLETED", "conclusion": "SUCCESS"}]' \
  "$tmp/pr.json.kept" >"$CORE_STUB/then"
printf '%s\n' "$tmp/pr.json" >"$CORE_STUB/then-at"
core "switch${tab}off"
again
check_pr --worktree "$repo"
check "the core heard the first result, then the fresh one with no third reading offered" [ "$(cat "$CORE_STUB/log")" = \
  "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail --reread
readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=pass" ]
check "the check prints what it read first" [ "$OUT" = "$off_out" ]
# A head that moved before the second reading is judged as that reading's own.
audit_says "gap${tab}post-pr${tab}stale${tab}$H" "audit${tab}gaps${tab}@HEAD@"
cp "$tmp/step-run.stub" "$tree/scripts/step-run.sh"
cp "$tmp/pr.json.kept" "$tmp/pr.json"
jq --arg h "$prev" '.headRefOid = $h' "$tmp/pr.json.kept" >"$CORE_STUB/then"
core "switch${tab}off"
again
check_pr --worktree "$repo"
cp "$tmp/step-run.kept" "$tree/scripts/step-run.sh"
check "a head that moved in between is judged as itself" [ "$(tail -n 1 "$CORE_STUB/log")" = \
  "readiness judge --repo acme/web --pr 7 --field cadence=moved@$H..$prev --field ci=fail" ]
expect_rc "and exits by it" "$base_rc"
cp "$tmp/pr.json.kept" "$tmp/pr.json"
printf 'not json\n' >"$CORE_STUB/then"
core "switch${tab}off"
again
check_pr --worktree "$repo"
cp "$tmp/pr.json.kept" "$tmp/pr.json"
check "a second reading that fails leaves the first result to count" [ "$(tail -n 1 "$CORE_STUB/log")" = \
  "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail" ]
check "and the check prints what it read first" [ "$OUT" = "$off_out" ]
cp "$tree/scripts/bot-review.sh" "$tmp/bot-review.kept"
# shellcheck disable=SC2016 # the stand-in's own text
printf '#!/bin/bash\n[ "$1" != judge ] || exit 1\nexec /bin/bash "%s" "$@"\n' "$real_root/scripts/bot-review.sh" >"$CORE_STUB/then"
printf '%s\n' "$tree/scripts/bot-review.sh" >"$CORE_STUB/then-at"
core "switch${tab}off"
again
check_pr --worktree "$repo"
# shellcheck disable=SC2016 # the stand-in's own text
check "the second reading's evidence was collected and not judged" [ "$(sed -n 2p "$tree/scripts/bot-review.sh")" = '[ "$1" != judge ] || exit 1' ]
cp "$tmp/bot-review.kept" "$tree/scripts/bot-review.sh"
check "a second reading that cannot be judged leaves the first result to count too" [ "$(cat "$CORE_STUB/log")" = \
  "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail --reread
readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail" ]
core "switch${tab}live" "verdict${tab}not-ready${tab}flight${tab}@HEAD@" "cond${tab}ci${tab}fail${tab}red"
again
check_pr --worktree "$repo"
expect_no_out "a switch turned on between the two calls decides from the next check on" "fail${tab}core"

echo "# the switch live: a not-ready verdict refuses, defects are listed"
core "switch${tab}live" "verdict${tab}not-ready${tab}flight${tab}@HEAD@" \
  "cond${tab}operator-approval${tab}fail${tab}no ready-flip approval names the head" \
  "defect${tab}hosted-review${tab}PR-Agent ran more than once on abc"
check_pr --worktree "$repo"
expect_rc "not ready" 4
case $OUT in "not-ready${tab}$head"*) ok "the verdict line leads" ;; *) fail "the verdict line leads: $OUT" ;; esac
expect_out "the core's refusal is named" "fail${tab}core${tab}the core judged ${head%"${head#????????????}"} not ready: operator-approval"
expect_out "the defect is listed" "defect${tab}hosted-review${tab}PR-Agent ran more than once on abc"

echo "# the switch live and ready: the walk stands"
core "switch${tab}live" "verdict${tab}ready${tab}flight${tab}@HEAD@"
check_pr --worktree "$repo"
expect_no_out "no core refusal" "fail${tab}core"
expect_rc "the walk's exit" "$base_rc"

echo "# a verdict on another head is a refusal"
core "switch${tab}live" "verdict${tab}ready${tab}flight${tab}$H"
check_pr --worktree "$repo"
expect_out "named" "fail${tab}core${tab}the core judged another head"

echo "# a live core that could not judge names its own reason, not another head"
core "switch${tab}live" "verdict${tab}not-ready${tab}other${tab}" \
  "cond${tab}core${tab}fail${tab}the readiness computation could not run: no session row"
check_pr --worktree "$repo"
expect_rc "not ready" 4
expect_out "the reason is named" "fail${tab}core${tab}the core could not judge ${head%"${head#????????????}"}: the readiness computation could not run: no session row"
expect_no_out "no head mismatch is claimed" "another head"

echo "# once the core has decided in a checkout, its failure refuses"
mkdir -p "$repo/.git/planwright-core" && : >"$repo/.git/planwright-core/readiness-live"
CORE_RC=1 core
check_pr --worktree "$repo"
expect_rc "not ready" 4
expect_out "named" "fail${tab}core${tab}the core readiness computation decided in this checkout before, or its mark cannot be looked for, and could not run now"
check "a decided checkout may fetch the core" [ "$(cat "$CORE_STUB/nofetch" 2>/dev/null)" = unset ]

echo "# an older core is asked again in the form it knows, and its answer counts"
older_core() {
  core "$@"
  : >"$CORE_STUB/older"
}
for marked in no a; do
  rm -f "$repo/.git/planwright-core/readiness-live"
  [ "$marked" = no ] || : >"$repo/.git/planwright-core/readiness-live"
  older_core "switch${tab}live" "verdict${tab}not-ready${tab}flight${tab}@HEAD@" \
    "cond${tab}operator-approval${tab}fail${tab}no ready-flip approval names the head"
  check_pr --worktree "$repo"
  expect_rc "$marked mark, live and not ready: not ready" 4
  expect_out "$marked mark, live and not ready: named" "fail${tab}core${tab}the core judged ${head%"${head#????????????}"} not ready: operator-approval"
  check "$marked mark: it was asked twice, the second time without the flag" [ "$(cat "$CORE_STUB/log")" = \
    "readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail --reread
readiness judge --repo acme/web --pr 7 --field cadence=pass --field ci=fail" ]
  for answer in "switch${tab}off" "switch${tab}live"; do
    older_core "$answer" "verdict${tab}ready${tab}flight${tab}@HEAD@"
    check_pr --worktree "$repo"
    expect_no_out "$marked mark, ${answer#*"$tab"} and nothing against it: no core refusal" "fail${tab}core"
  done
  audit_says "gap${tab}post-pr${tab}stale${tab}$H" "audit${tab}gaps${tab}@HEAD@"
  cp "$tmp/step-run.stub" "$tree/scripts/step-run.sh"
  older_core "switch${tab}live" "verdict${tab}not-ready${tab}flight${tab}@HEAD@" "cond${tab}cadence${tab}fail${tab}stale"
  check_pr --worktree "$repo"
  cp "$tmp/step-run.kept" "$tree/scripts/step-run.sh"
  expect_out "$marked mark, a moved cadence: the core's own answer is named" "fail${tab}core${tab}the core judged ${head%"${head#????????????}"} not ready: cadence"
  check "$marked mark, a moved cadence: the second call says cadence=fail" [ "$(cat "$CORE_STUB/log")" = \
    "readiness judge --repo acme/web --pr 7 --field cadence=moved@$H..$head --field ci=fail --reread
readiness judge --repo acme/web --pr 7 --field cadence=fail --field ci=fail" ]
done
CORE_RC=2 core
check_pr --worktree "$repo"
expect_out "a core that refuses both forms is one that cannot run" "fail${tab}core${tab}the core readiness computation decided in this checkout before, or its mark cannot be looked for, and could not run now"
check "and it was asked twice, no more" [ "$(wc -l <"$CORE_STUB/log" | tr -d ' ')" = 2 ]
CORE_RC=1 core
check_pr --worktree "$repo"
check "any other failure is not asked again" [ "$(wc -l <"$CORE_STUB/log" | tr -d ' ')" = 1 ]

echo "# any entry at the mark is the mark, a dangling link included, as the core reads it"
rm -f "$repo/.git/planwright-core/readiness-live"
ln -s "$tmp/nowhere" "$repo/.git/planwright-core/readiness-live"
CORE_RC=1 core
check_pr --worktree "$repo"
expect_rc "a dangling link: not ready" 4
expect_out "a dangling link: named" "fail${tab}core${tab}the core readiness computation decided in this checkout before, or its mark cannot be looked for, and could not run now"
rm -f "$repo/.git/planwright-core/readiness-live"
mkdir -p "$repo/.git/planwright-core" && : >"$repo/.git/planwright-core/readiness-live"

echo "# a mark directory that cannot be searched is read as holding the mark"
chmod 000 "$repo/.git/planwright-core"
if [ ! -r "$repo/.git/planwright-core" ]; then
  CORE_RC=1 core
  check_pr --worktree "$repo"
  chmod 700 "$repo/.git/planwright-core"
  expect_rc "unsearchable: not ready" 4
  expect_out "unsearchable: named" "fail${tab}core${tab}the core readiness computation decided in this checkout before, or its mark cannot be looked for, and could not run now"
else
  chmod 700 "$repo/.git/planwright-core"
fi

echo "# a decided checkout never passes when the core cannot even be asked"
no_ready_line() { ! printf '%s\n' "$OUT" | grep -q "^ready${tab}"; }
# The walk reads its step records through the launcher and collect refuses a
# malformed head, so either stops the check before the core is asked; the
# check's own refusal of them is pinned here.
mv "$tree/libexec/planwright" "$tree/libexec/planwright.away"
core "switch${tab}live" "verdict${tab}ready${tab}flight${tab}@HEAD@"
check_pr --worktree "$repo"
mv "$tree/libexec/planwright.away" "$tree/libexec/planwright"
check "no launcher: not passed" [ "$RC" != 0 ]
check "no launcher: no ready line" no_ready_line
cp "$tmp/pr.json" "$tmp/pr.json.kept"
jq '.headRefOid = "not-a-commit"' "$tmp/pr.json.kept" >"$tmp/pr.json"
cp "$tmp/headnow" "$tmp/headnow.kept"
printf 'not-a-commit\n' >"$tmp/headnow"
core "switch${tab}live" "verdict${tab}ready${tab}flight${tab}@HEAD@"
check_pr --worktree "$repo"
mv "$tmp/pr.json.kept" "$tmp/pr.json"
mv "$tmp/headnow.kept" "$tmp/headnow"
check "a malformed head: not passed" [ "$RC" != 0 ]
check "a malformed head: no ready line" no_ready_line
rm -rf "$repo/.git/planwright-core"

[ "$base_out" != "" ] || fail "the walk printed nothing"
if [ "$failures" -ne 0 ]; then
  echo "test-mc-readiness-core: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-readiness-core: all passed"
