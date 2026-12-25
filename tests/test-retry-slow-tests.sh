#!/bin/bash
# Tests for scripts/retry-slow-tests.sh (core-rewrite REQ-G1.4, REQ-G1.19): a
# test file over the per-file limit that the change does not touch runs once
# more, alone, and what came of it joins the report as a `retry` row: its
# second time, `failed`, or `not-run`. A file the change touches is never run
# again, and where the change cannot be read every file counts as touched, so
# the report stays as it was and scripts/check-test-time.sh fails the file.
set -u
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

failures=0
assert_eq() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected '$2', got '$3')" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (missing '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-retry-slow-tests.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

# A repository of its own: the script finds the limit, the suite and the
# history from where it lives.
repo="$tmp/repo"
mkdir -p "$repo/scripts" "$repo/config" "$repo/tests/lib" "$tmp/bin"
cp "$REPO_ROOT/scripts/retry-slow-tests.sh" "$REPO_ROOT/scripts/echo-safety.sh" "$repo/scripts/" || exit 1
printf -- '---\nper_file_seconds: 10  # the limit\nsuite_mean_file_seconds: 5\n' >"$repo/config/test-time-budget.yml"
for n in alpha beta gamma old '[b]eta'; do
  printf '#!/bin/bash\nexit 0\n# %s\n' "$n" >"$repo/tests/test-$n.sh"
done
g() {
  git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/nonexistent "$@"
}
g init -q -b main
g add -A
g commit -q -m base
g checkout -q -b change
printf '# changed\n' >>"$repo/tests/test-beta.sh"
printf 'helper\n' >"$repo/tests/lib/test-alpha.sh"
g mv tests/test-old.sh tests/test-new.sh
g add -A
g commit -q -m change

# The stub logs its arguments and what it was given, and leaves the report the
# case wants. The clock is a file, which a run moves on by STUB_TAKES seconds.
cat >"$tmp/bin/mise" <<'EOF'
#!/bin/bash
printf '%s|' "$@" >>"$STUB_LOG.args"
printf '%s\n' "$PLANWRIGHT_TEST_FILE_DEADLINE" >"$STUB_LOG.deadline"
echo run >>"$STUB_LOG.runs"
echo "$(($(<"$STUB_LOG.clock") + ${STUB_TAKES:-0}))" >"$STUB_LOG.clock"
[ -z "${STUB_SECOND:-}" ] || cp "$STUB_SECOND" "$PLANWRIGHT_TEST_TIMING_REPORT"
exit "${STUB_RC:-0}"
EOF
cat >"$tmp/bin/date" <<'EOF'
#!/bin/bash
[ "$*" = +%s ] || exit 1
cat "$STUB_LOG.clock"
EOF
chmod +x "$tmp/bin/mise" "$tmp/bin/date"

# write_report <path> <name>=<seconds>...
write_report() {
  wr_path=$1
  shift
  {
    printf 'planwright-test-timing\t2\tclock=fixture\tshard=1/2\n'
    for e in "$@"; do printf 'file\t%s\t%s\t0.000\n' "${e%%=*}" "${e#*=}"; done
    printf 'suite\twall\t40\n'
  } >"$wr_path"
}

# retry [<base>] runs the script on report.tsv and leaves $rc, $out, the files
# run again in $again and the added rows in $rows.
retry() {
  rm -f "$tmp/log".*
  cp "$tmp/report.tsv" "$tmp/before.tsv"
  echo 1000 >"$tmp/log.clock"
  out="$(PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/log" STUB_SECOND="${second-$tmp/second.tsv}" STUB_RC="${stub_rc:-0}" STUB_TAKES="${takes:-0}" TMPDIR="${scratch-${TMPDIR:-/tmp}}" \
    /bin/bash "$repo/scripts/retry-slow-tests.sh" --base "${1:-main}" --report "$tmp/report.tsv" 2>&1)"
  rc=$?
  again=""
  [ ! -f "$tmp/log.args" ] || again="$(cat "$tmp/log.args")"
  rows="$(awk -F'\t' '$1 == "retry" { print $2 "=" $3 }' "$tmp/report.tsv" | tr '\n' '|')"
}
unchanged() {
  if cmp -s "$tmp/before.tsv" "$tmp/report.tsv"; then echo yes; else echo no; fi
}

# 1. Of the slow files only the untouched one runs again, once, and its
#    second time joins the report, whose own rows stand.
write_report "$tmp/report.tsv" test-alpha.sh=12.5 test-beta.sh=13 test-gamma.sh=9.999 test-new.sh=14
write_report "$tmp/second.tsv" test-alpha.sh=4.25
retry
assert_eq "a retry exits 0" 0 "$rc"
assert_eq "only the untouched slow file runs again" "run|test|--|--only|test-alpha.sh|" "$again"
assert_eq "it runs once" 1 "$(wc -l <"$tmp/log.runs" | tr -d ' ')"
assert_eq "its second time joins the report" "test-alpha.sh=4.25|" "$rows"
assert_eq "the report's own rows stand" "yes" \
  "$(grep -v '^retry' "$tmp/report.tsv" | cmp -s - "$tmp/before.tsv" && echo yes || echo no)"
assert_eq "a second run is bounded at twice the limit" 20 "$(cat "$tmp/log.deadline")"

# 2. The limit itself is slow, two untouched files run one after the other,
#    each alone, and a second time over the limit is recorded as it is.
write_report "$tmp/report.tsv" test-alpha.sh=10 test-gamma.sh=11
write_report "$tmp/second.tsv" test-alpha.sh=3 test-gamma.sh=15.5
retry
assert_eq "each untouched slow file runs alone" \
  "run|test|--|--only|test-alpha.sh|run|test|--|--only|test-gamma.sh|" "$again"
assert_eq "both second times join the report" "test-alpha.sh=3|test-gamma.sh=15.5|" "$rows"
write_report "$tmp/report.tsv" test-alpha.sh=10 test-gamma.sh=11
takes=19 retry
assert_eq "a second file begins within twice the limit" "test-alpha.sh=3|test-gamma.sh=15.5|" "$rows"
write_report "$tmp/report.tsv" test-alpha.sh=10 test-gamma.sh=11
takes=20 retry
assert_eq "past twice the limit no further file begins, and its row says so" \
  "0|test-alpha.sh=3|test-gamma.sh=not-run|" "$rc|$rows"
assert_contains "the log names the file" "test-gamma.sh could not be run again" "$out"

# 3. Nothing slow, and nothing slow but what the change touches: no run.
write_report "$tmp/report.tsv" test-alpha.sh=9 test-beta.sh=2
retry no-such-revision
assert_eq "with nothing slow the change is not even read" "0||yes" "$rc|$again|$(unchanged)"
write_report "$tmp/report.tsv" test-alpha.sh=9 test-beta.sh=20 test-new.sh=30
retry
assert_eq "touched slow files, a renamed one included, are not run again" "0||yes" "$rc|$again|$(unchanged)"
write_report "$tmp/report.tsv" 'test-[b]eta.sh=20'
write_report "$tmp/second.tsv" 'test-[b]eta.sh=7'
retry
assert_eq "an untouched file whose name is a pattern for a touched one runs again" "test-[b]eta.sh=7|" "$rows"
write_report "$tmp/report.tsv" test-alpha.sh=9 test-beta.sh=20 test-new.sh=30
git init -q -b main "$tmp/elsewhere"
GIT_DIR="$tmp/elsewhere/.git" retry
assert_eq "the change is read from the script's own repository, whatever GIT_DIR names" "0||yes" "$rc|$again|$(unchanged)"
assert_contains "and the log says the change touches the file" "the change touches it" "$out"

# 4. A change that reads as empty touches no file, so the slow file counts as
#    untouched and runs again.
write_report "$tmp/report.tsv" test-beta.sh=13
write_report "$tmp/second.tsv" test-beta.sh=5
retry change
assert_eq "an empty change leaves the slow file untouched, so it runs again" "test-beta.sh=5|" "$rows"

# 5. Where the change or the limit cannot be read nothing runs again and the
#    report stays; a second run that gives no time is named in it.
write_report "$tmp/report.tsv" test-alpha.sh=12
retry no-such-revision
assert_eq "an unreadable change runs nothing and leaves the report" "0||yes" "$rc|$again|$(unchanged)"
assert_contains "the log says every file counts as touched" "every file counts as touched" "$out"
cat >"$tmp/bin/git" <<EOF
#!/bin/bash
case " \$* " in *" diff "*) exit 128 ;; esac
exec "$(command -v git)" "\$@"
EOF
chmod +x "$tmp/bin/git"
retry
rm "$tmp/bin/git"
assert_eq "a change git cannot compare runs nothing and leaves the report" "0||yes" "$rc|$again|$(unchanged)"
assert_contains "there too every file counts as touched" "every file counts as touched" "$out"
second='' stub_rc=2 retry
assert_eq "a runner that leaves no report is a retry that was not run" "0|test-alpha.sh=not-run|" "$rc|$rows"
assert_contains "the log says so" "test-alpha.sh could not be run again" "$out"
write_report "$tmp/report.tsv" test-alpha.sh=12
scratch="$tmp/none" retry
assert_eq "without a scratch directory nothing runs, and the row says so" "0||test-alpha.sh=not-run|" "$rc|$again|$rows"
write_report "$tmp/report.tsv" test-alpha.sh=12
write_report "$tmp/other.tsv" test-gamma.sh=1
second="$tmp/other.tsv" retry
assert_eq "a second report without the file is no run of it" "0|test-alpha.sh=not-run|" "$rc|$rows"
write_report "$tmp/report.tsv" test-alpha.sh=12
printf 'planwright-test-timing\t2\nfile\ttest-alpha.sh\tsoon\t0\n' >"$tmp/other.tsv"
second="$tmp/other.tsv" retry
assert_eq "nor is a second time that is no number" "0|test-alpha.sh=not-run|" "$rc|$rows"
write_report "$tmp/report.tsv" test-alpha.sh=12
mv "$repo/config/test-time-budget.yml" "$tmp/budget"
retry
assert_eq "an unreadable limit runs nothing and leaves the report" "0||yes" "$rc|$again|$(unchanged)"
mv "$tmp/budget" "$repo/config/test-time-budget.yml"

printf '#!/bin/bash\nexit 1\n' >"$tmp/bin/mv"
chmod +x "$tmp/bin/mv"
retry
rm "$tmp/bin/mv"
assert_eq "a report that cannot be replaced stays, and the script ends well" "0|yes" "$rc|$(unchanged)"
assert_contains "the log says each file fails its limit" "the report cannot be added to" "$out"
assert_eq "no staged copy is left" "" "$(find "$tmp" -name 'report.tsv.*')"

# 6. A second run that fails its tests does not undo the first, which passed:
#    the row says it failed.
write_report "$tmp/second.tsv" test-alpha.sh=6
stub_rc=1 retry
assert_eq "a second run that fails is named in the report" "0|test-alpha.sh=failed|" "$rc|$rows"
assert_contains "the log says the second run failed" "test-alpha.sh failed when run again" "$out"

# 7. The options the retry hands the runner are ones the runner takes.
rm "$tmp/bin/date"
cat >"$tmp/bin/mise" <<EOF
#!/bin/bash
shift 3
PLANWRIGHT_TEST_SLOT_DIR="$tmp/pool" PLANWRIGHT_TEST_DURATIONS="" exec /bin/bash "$REPO_ROOT/scripts/run-tests.sh" "\$@" "$repo/tests"
EOF
write_report "$tmp/report.tsv" test-alpha.sh=12
retry
case "$rows" in
  test-alpha.sh=[0-9]*) echo "ok: the real runner takes the retry and times the file" ;;
  *)
    echo "FAIL: the real runner gave no second time: $out" >&2
    failures=$((failures + 1))
    ;;
esac

# 8. Usage.
for args in "" "--base main" "--report $tmp/report.tsv" "--base -x --report $tmp/report.tsv" "--base main --report $tmp/report.tsv extra"; do
  # shellcheck disable=SC2086
  /bin/bash "$repo/scripts/retry-slow-tests.sh" $args >"$tmp/usage.out" 2>&1
  assert_eq "wrong use is refused: '${args%% *}' ..." 2 "$?"
done

# 9. Without its display helper the script does the same.
write_report "$tmp/report.tsv" test-alpha.sh=12
rm "$repo/scripts/echo-safety.sh"
retry
case "$rc|$rows" in
  '0|test-alpha.sh='[0-9]*) echo "ok: a missing display helper does not stop the retry" ;;
  *)
    echo "FAIL: without the display helper: exit $rc, rows '$rows': $out" >&2
    failures=$((failures + 1))
    ;;
esac

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
