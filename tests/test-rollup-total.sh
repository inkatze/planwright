#!/bin/bash
# Tests for scripts/rollup-total.sh: the forge's count of a commit's
# check rollup entries, which the readiness readers match a rollup of 100
# entries or more against before judging it.
#
# Runs standalone under /bin/bash:
#   ./tests/test-rollup-total.sh
set -euf
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
CRT="$here/../scripts/rollup-total.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

[ -r "$CRT" ] || {
  echo "FAIL: scripts/rollup-total.sh is missing" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-rollup-total.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
SHA=0123456789abcdef0123456789abcdef01234567

# The gh stub records its argv and answers with the response file run by the
# caller's --jq program, as gh does; no response file is a failed read.
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$tmp/argv"
jqp=''
prev=''
for a in "\$@"; do
  [ "\$prev" = --jq ] && jqp=\$a
  prev=\$a
done
[ -f "$tmp/response.json" ] || exit 1
exec jq -r "\$jqp" "$tmp/response.json"
EOF
chmod +x "$tmp/bin/gh"

answer() { # answer <response JSON>|none
  if [ "$1" = none ]; then rm -f "$tmp/response.json"; else printf '%s\n' "$1" >"$tmp/response.json"; fi
}
run() {
  rc=0
  out=$(PATH="$tmp/bin:$PATH" /bin/sh "$CRT" "$@" 2>"$tmp/err") || rc=$?
}
expect() { # expect <label> <rc> <stdout>
  if [ "$rc" = "$2" ] && [ "$out" = "$3" ]; then ok "$1"; else fail "$1: got rc $rc, stdout '$out'"; fi
}

answer '{"data":{"repository":{"object":{"statusCheckRollup":{"contexts":{"totalCount":120}}}}}}'
run acme/widgets "$SHA"
expect "the forge's count is printed" 0 120
case $(cat "$tmp/argv") in
  *"owner=acme"*"name=widgets"*"sha=$SHA"*) ok "the count is read for the named repository and commit" ;;
  *) fail "the count is read for the named repository and commit: argv $(cat "$tmp/argv")" ;;
esac

run acme/widgets "$SHA${SHA%????????????????}"
expect "a SHA-256 commit id is read too" 0 120

answer '{"data":{"repository":{"object":{"statusCheckRollup":{"contexts":{"totalCount":0}}}}}}'
run acme/widgets "$SHA"
expect "a rollup the forge counts at zero counts zero" 0 0

answer '{"data":{"repository":{"object":{"statusCheckRollup":null}}}}'
run acme/widgets "$SHA"
expect "a commit with no checks counts zero" 0 0

answer '{"data":{"repository":{"object":null}}}'
run acme/widgets "$SHA"
expect "a commit the forge does not know has no count" 1 ''

answer '{"data":{"repository":{"object":{"statusCheckRollup":{"contexts":{}}}}}}'
run acme/widgets "$SHA"
expect "an answer with no count has none" 1 ''

answer '{"data":{"repository":{"object":{"statusCheckRollup":{"contexts":{"totalCount":"12x"}}}}}}'
run acme/widgets "$SHA"
expect "a count that is no number is refused" 1 ''

answer none
run acme/widgets "$SHA"
expect "a failed forge read has no count" 1 ''

answer '{"data":{"repository":{"object":{"statusCheckRollup":{"contexts":{"totalCount":1}}}}}}'
for args in "acme $SHA" "acme/widgets/x $SHA" "/widgets $SHA" "acme/ $SHA" "acme/wid;gets $SHA" "acme/widgets 0123" "acme/widgets ${SHA%?}" "acme/widgets ${SHA}0" "acme/widgets ${SHA%?}G" "acme/widgets"; do
  # shellcheck disable=SC2086 # each case is split into its arguments on purpose
  run $args
  expect "a usage error is refused: $args" 2 ''
done

if [ "$failures" -gt 0 ]; then
  echo "test-rollup-total: $failures failure(s)" >&2
  exit 1
fi
echo "test-rollup-total: all passed"
