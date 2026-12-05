#!/bin/bash
# Tests for scripts/read-check-rollup.sh: a pull request's whole check rollup
# read page by page past GitHub's 100-entry page, in the shape gh pr view
# prints, and every incomplete or inconsistent read refused.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-read-check-rollup.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
CR="$repo_root/scripts/read-check-rollup.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

# shellcheck source=tests/lib/rollup-pages.sh
. "$here/lib/rollup-pages.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/gh.calls"
case "\$1 \$2" in
  "api graphql") exec /bin/sh "$here/lib/rollup-page-serve.sh" "$tmp" "\$@" ;;
esac
exit 1
EOF
chmod +x "$tmp/bin/gh"

H=0123456789abcdef0123456789abcdef01234567
out=''
rc=0
run() { # run <args...>: the walker against the stub, output in out, status in rc
  : >"$tmp/gh.calls"
  rc=0
  out=$(PATH="$tmp/bin:$PATH" /bin/bash "$CR" "$@" 2>"$tmp/err") || rc=$?
}
reads() { grep -c '^api graphql' "$tmp/gh.calls"; }
refused() { # refused <label> <stderr text>
  if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "$1"; else fail "$1: expected a refusal with no output, got rc $rc and $(printf '%s' "$out" | head -c 80)"; fi
  if grep -qF -- "$2" "$tmp/err"; then ok "$1: names why"; else fail "$1: stderr lacks '$2': $(cat "$tmp/err")"; fi
}

# 205 entries over three pages, one past the first page red.
entries=$(rollup_entries 205 | jq -c '.[150].conclusion = "FAILURE"')
rollup_pages "$tmp" "$H" "$entries"
run acme/web 7 "$H"
if [ "$rc" -eq 0 ]; then ok "a three-page rollup reads"; else fail "a three-page rollup: rc $rc: $(cat "$tmp/err")"; fi
if [ "$(printf '%s' "$out" | jq 'length')" = 205 ]; then ok "every entry is returned"; else fail "expected 205 entries"; fi
if [ "$(reads)" -eq 3 ]; then ok "one read per page"; else fail "expected 3 reads, got $(reads)"; fi
if [ "$(printf '%s' "$out" | jq -r '.[150].conclusion')" = FAILURE ]; then ok "an entry past the first page keeps its conclusion"; else fail "the entry past the first page lost its conclusion"; fi
if [ "$(printf '%s' "$out" | jq -cS '.[0]')" = "$(printf '%s' "$entries" | jq -cS '.[0]')" ]; then
  ok "a check run comes back in gh pr view's shape"
else
  fail "a check run's shape differs: $(printf '%s' "$out" | jq -c '.[0]')"
fi
if grep -q 'owner=acme' "$tmp/gh.calls" && grep -q 'name=web' "$tmp/gh.calls" && grep -q 'number=7' "$tmp/gh.calls"; then
  ok "the read names the repository and pull request"
else
  fail "the read does not name acme/web #7: $(cat "$tmp/gh.calls")"
fi

# The shapes gh pr view prints for a queued run and a commit status.
rollup_pages "$tmp" "$H" '[{"__typename":"CheckRun","completedAt":"0001-01-01T00:00:00Z","conclusion":"","detailsUrl":"https://github.com/acme/web/actions/runs/9/job/9","name":"slow","startedAt":"0001-01-01T00:00:00Z","status":"QUEUED","workflowName":"ci"},{"__typename":"StatusContext","context":"deploy","startedAt":"2026-12-04T10:00:00Z","state":"PENDING","targetUrl":"https://example.invalid/d"},{"__typename":"CheckRun","completedAt":"2026-12-04T10:01:00Z","conclusion":"SUCCESS","detailsUrl":"https://example.invalid/app","name":"app","startedAt":"2026-12-04T10:00:00Z","status":"COMPLETED","workflowName":""}]'
run acme/web 7 "$H"
want='[{"__typename":"CheckRun","completedAt":"0001-01-01T00:00:00Z","conclusion":"","detailsUrl":"https://github.com/acme/web/actions/runs/9/job/9","name":"slow","startedAt":"0001-01-01T00:00:00Z","status":"QUEUED","workflowName":"ci"},{"__typename":"StatusContext","context":"deploy","startedAt":"2026-12-04T10:00:00Z","state":"PENDING","targetUrl":"https://example.invalid/d"},{"__typename":"CheckRun","completedAt":"2026-12-04T10:01:00Z","conclusion":"SUCCESS","detailsUrl":"https://example.invalid/app","name":"app","startedAt":"2026-12-04T10:00:00Z","status":"COMPLETED","workflowName":""}]'
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -cS .)" = "$(printf '%s' "$want" | jq -cS .)" ]; then
  ok "a queued run, a commit status and an app's check keep gh pr view's shape"
else
  fail "the shapes differ: rc $rc, $out"
fi

# "." reads the current directory's repository, through gh's placeholders.
rollup_pages "$tmp" "$H" "$(rollup_entries 3)"
run . 7 "$H"
if [ "$rc" -eq 0 ] && grep -qF 'owner={owner}' "$tmp/gh.calls" && grep -qF 'name={repo}' "$tmp/gh.calls"; then
  ok "\".\" names the current directory's repository"
else
  fail "\".\" did not read through gh's placeholders: rc $rc, $(cat "$tmp/gh.calls")"
fi

# A failed page read fails the whole walk, after the pages before it read.
rollup_pages "$tmp" "$H" "$(rollup_entries 205)"
: >"$tmp/rollup-page-2.fail"
run acme/web 7 "$H"
refused "a failed page read refuses the walk" "page 2"

# A head that moved: the first page names another commit.
rollup_pages "$tmp" 1111111111111111111111111111111111111111 "$(rollup_entries 150)"
run acme/web 7 "$H"
refused "a rollup for another head is refused" "not the head"

# A head that moved between pages.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.oid = "2222222222222222222222222222222222222222"' "$tmp/rollup-page-2.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-2.json"
run acme/web 7 "$H"
refused "a head that moves between pages is refused" "not the head"

# A check that registered mid-walk changes the count between pages.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.totalCount = 151' "$tmp/rollup-page-2.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-2.json"
run acme/web 7 "$H"
refused "a count that changes between pages is refused" "changed"

# The last page arrives short of the count.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)" 160
run acme/web 7 "$H"
refused "a walk that ends short of the count is refused" "160"

# A next page with no cursor, or the same cursor again, could loop or skip.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.endCursor = null' "$tmp/rollup-page-1.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-1.json"
run acme/web 7 "$H"
refused "a next page with no cursor is refused" "cursor"
rollup_pages "$tmp" "$H" "$(rollup_entries 250)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.endCursor = "c1"' "$tmp/rollup-page-2.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-2.json"
run acme/web 7 "$H"
refused "a cursor that does not advance is refused" "cursor"
# A page that names more entries but holds none makes no progress; cursors that
# alternate between two such pages would otherwise loop for ever.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts |= (.nodes = [] | .pageInfo = {hasNextPage: true, endCursor: "c2"})' "$tmp/rollup-page-2.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-2.json"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.endCursor = "c1"' "$tmp/rollup-page-2.json" >"$tmp/rollup-page-3.json"
run acme/web 7 "$H"
refused "a page that names more entries but holds none is refused" "holds none"

# A list that shifted between reads repeats an entry the count does not show.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)"
jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.nodes[0].id = "CR_0"' "$tmp/rollup-page-2.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-2.json"
run acme/web 7 "$H"
refused "an entry read twice is refused" "moved while it was read"
rollup_pages "$tmp" "$H" "$(rollup_entries 3)"
jq 'del(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.nodes[1].id)' "$tmp/rollup-page-1.json" >"$tmp/p" && mv "$tmp/p" "$tmp/rollup-page-1.json"
run acme/web 7 "$H"
refused "an entry with no id is refused" "without its id"

# A rollup past the walk's bound is refused on its first page.
rollup_pages "$tmp" "$H" "$(rollup_entries 150)" 1001
run acme/web 7 "$H"
refused "a rollup past the bound is refused" "1001"
if [ "$rc" -eq 3 ]; then ok "with the status that tells it from a read that may yet succeed"; else fail "a rollup past the bound: expected status 3, got $rc"; fi
if [ "$(reads)" -eq 1 ]; then ok "and no page past the first is read"; else fail "expected 1 read, got $(reads)"; fi
rollup_pages "$tmp" "$H" "$(rollup_entries 1000)"
run acme/web 7 "$H"
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq 'length')" = 1000 ]; then ok "a rollup at the bound reads whole"; else fail "a rollup at the bound: rc $rc: $(cat "$tmp/err")"; fi
# The readers judge a walked list against check-runs.jq's rollup_cap, so the
# walk's bound and that cap move together.
max=$(sed -n 's/^MAX=\([0-9][0-9]*\)$/\1/p' "$CR")
cap=$(sed -n 's/^def rollup_cap: \([0-9][0-9]*\);$/\1/p' "$repo_root/scripts/check-runs.jq")
if [ -n "$max" ] && [ "$max" = "$cap" ]; then ok "the walk's bound is check-runs.jq's rollup_cap"; else fail "the walk's bound ($max) is not check-runs.jq's rollup_cap ($cap)"; fi

# A pull request with no rollup at all, an answer carrying GraphQL errors, and
# an answer that is no JSON.
printf '%s\n' '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"'"$H"'","statusCheckRollup":null}}]}}}}}' >"$tmp/rollup-page-1.json"
run acme/web 7 "$H"
refused "a head with no rollup is refused" "no check rollup"
printf '%s\n' '{"errors":[{"message":"boom"}],"data":null}' >"$tmp/rollup-page-1.json"
run acme/web 7 "$H"
refused "an answer with errors is refused" "page 1"
printf 'not json\n' >"$tmp/rollup-page-1.json"
run acme/web 7 "$H"
refused "an answer that is no JSON is refused" "page 1"

# Arguments the walker will not put in a query.
run 'acme/web;x' 7 "$H"
refused "a malformed repository is refused" "usage"
run acme/web 7x "$H"
refused "a malformed number is refused" "usage"
run acme/web 7 abc
refused "a malformed head is refused" "usage"
if [ ! -s "$tmp/gh.calls" ]; then ok "and none of them reads the forge"; else fail "a malformed argument reached gh"; fi

if [ "$failures" -ne 0 ]; then
  echo "test-read-check-rollup: $failures failure(s)" >&2
  exit 1
fi
echo "test-read-check-rollup: all passed"
