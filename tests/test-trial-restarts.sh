#!/bin/bash
# Suite for scripts/trial-restarts.sh: the slices whose trial a merge restarts
# (core-rewrite REQ-H1.13).
#
# Hermetic: a throwaway repository, and a stub go whose "build" copies the
# tree's core/checks script to the executable it is asked for.
unset CDPATH
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
SCRIPT="$REPO_ROOT/scripts/trial-restarts.sh"

failures=0
passes=0
check() { # <label> <command...>
  local label=$1
  shift
  if "$@"; then
    echo "ok: $label"
    passes=$((passes + 1))
  else
    echo "FAIL: $label" >&2
    failures=$((failures + 1))
  fi
}

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/trial-restarts.XXXXXX") || exit 1
trap 'rm -rf "$SANDBOX"' EXIT
mkdir "$SANDBOX/bin"
cat >"$SANDBOX/bin/go" <<'EOF'
#!/bin/sh
echo build >>"$BUILDS"
[ "$1 $2" = 'build -o' ] || exit 9
cp checks "$3" && chmod 755 "$3"
EOF
chmod 755 "$SANDBOX/bin/go"
export BUILDS="$SANDBOX/builds"

T="$SANDBOX/repo"
git init -q -b main "$T"
git -C "$T" config user.name t
git -C "$T" config user.email t@example.invalid
mkdir "$T/core" "$T/docs"

# says <exit> <line>...: the core's checks print the lines and exit so.
says() {
  local rc=$1
  shift
  {
    echo '#!/bin/sh'
    # shellcheck disable=SC2016 # the stub's own arguments
    echo '[ "$1 $2 $3" = "live-switch checks --root" ] && [ -d "$4/core" ] || exit 9'
    [ "$#" = 0 ] || printf "printf '%%s\\\\t%%s\\\\t%%s\\\\n' %s\n" "$*"
    echo "exit $rc"
  } >"$T/core/checks"
}
commit() {
  git -C "$T" add -A
  git -C "$T" commit -q -m "$1"
}
run() { # sets OUT, CODE and WROTE
  : >"$BUILDS"
  rm -f "$SANDBOX/output"
  OUT=$(cd "$T" && PATH="$SANDBOX/bin:$PATH" /bin/sh "$SCRIPT" --base HEAD^1 --output "$SANDBOX/output" 2>"$SANDBOX/err")
  CODE=$?
  WROTE=$(cat "$SANDBOX/output" 2>&1)
}
is() { [ "$CODE" = "$1" ] && [ "$OUT" = "$2" ] && [ "$WROTE" = "$3" ]; }

says 0 engine v1 f1 question q1 "''" sandbox s1 f1
commit base

says 0 engine v1 f2 question q1 "''" sandbox s2 f2
commit 'a judging package and one slice change'
run
check 'each slice whose digests differ is named' is 0 "$(printf 'engine\nsandbox')" 'slices=engine, sandbox'

says 0 engine v1 f2 question q1 "''" sandbox s2 f2 new n1 "''"
commit 'a new slice'
run
check 'a slice only the head holds restarts nothing' is 0 '' 'slices='

says 0 engine v1 f2 question q1 "''"
commit 'a slice removed'
run
check 'a slice only the base holds restarts nothing' is 0 '' 'slices='

echo x >"$T/docs/x.md"
commit 'docs only'
run
check 'a change outside the core and its rules names none' is 0 '' 'slices='
check 'and builds nothing' [ ! -s "$BUILDS" ]

says 2
commit 'a core with no such command'
says 0 engine v1 f2 question q1 "''"
commit 'the command added'
run
check 'a base that cannot say has every slice named' is 0 "$(printf 'engine\nquestion')" 'slices=engine, question'

says 1
commit 'a head that cannot read its rules'
run
check 'a head that cannot be read fails' [ "$CODE" = 1 ]
says 0 engine v1 f2
commit 'the base cannot read its rules'
run
check 'a base that cannot be read fails, naming none' [ "$CODE/$OUT" = 1/ ]

rm "$T/core/checks"
commit 'a head that does not build'
run
check 'a head that does not build fails' [ "$CODE" = 1 ]

usage() {
  (cd "$T" && /bin/sh "$SCRIPT" "$@" >"$SANDBOX/usage" 2>&1)
  [ $? = 2 ]
}
said() { [ "$(/bin/sh "$SCRIPT" --say 'engine, sandbox')" = 'Merging this pull request restarts the trial of: engine, sandbox' ]; }
check 'the marking check names the slices it is given' said
check 'no slices to name is a usage error' usage --say ''
check 'no base is a usage error' usage
check 'an unknown flag is a usage error' usage --bogus x
unknown() {
  (cd "$T" && /bin/sh "$SCRIPT" --base no-such-rev >"$SANDBOX/usage" 2>&1)
  [ $? = 1 ]
}
check 'a base that names no commit fails' unknown

echo "trial-restarts: $passes passed, $failures failed"
[ "$failures" = 0 ]
