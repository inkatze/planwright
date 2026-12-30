#!/bin/bash
# Tests for the panel's status lines where the core writes them
# (scripts/mc-panel.sh, LINES_FROM; core-rewrite REQ-C1.9, D-31): what the
# digest, line and text forms say with the core's lines, with none, and with a
# core that is missing, older or cannot read its records; and that the shipped
# value asks the core nothing.
#
# The core is a stand-in printing tests/fixtures/panel-lines/core, the file
# core/internal/panel's own test holds the real command to.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-panel-core-lines.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d) || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-snapshot-fixture.sh
. "$here/lib/mc-snapshot-fixture.sh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

# Two copies of the scripts beside a stand-in core: as shipped, and with the
# one value changed.
for copy in shipped core; do
  mkdir -p "$tmp/$copy/libexec"
  cp -R "$repo_root/scripts" "$repo_root/config" "$tmp/$copy/"
  stage_shell_bodies "$tmp/$copy"
  cat >"$tmp/$copy/libexec/planwright" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/asked"
printf '%s\n' "\${PLANWRIGHT_CORE_NO_FETCH:-}" >"$tmp/no-fetch"
cat "$tmp/reason" >&2
cat "$tmp/answer"
exit "\$(cat "$tmp/exit")"
EOF
  chmod +x "$tmp/$copy/libexec/planwright"
done
sed 's/^LINES_FROM=shell$/LINES_FROM=core/' "$repo_root/scripts/mc-panel.sh" >"$tmp/core/scripts/mc-panel.sh"
if cmp -s "$repo_root/scripts/mc-panel.sh" "$tmp/core/scripts/mc-panel.sh"; then
  fail "the shipped script has no line LINES_FROM=shell to change"
fi

says() { # says <exit> <answer file> [<stderr text>]: what the stand-in core does
  printf '%s\n' "$1" >"$tmp/exit"
  cp "$2" "$tmp/answer"
  printf '%s\n' "${3:-planwright: a notice of the launcher}" >"$tmp/reason"
  : >"$tmp/asked"
}
rows() { # rows <row>...: an answer of the core's form holding these rows
  printf 'format\t1\n' >"$tmp/rows"
  for row in "$@"; do printf '%b\n' "$row" >>"$tmp/rows"; done
  says 0 "$tmp/rows"
}
run() { # run <copy> <args...>
  run_copy=$1
  shift
  OUT=$(mc_env /bin/bash "$tmp/$run_copy/scripts/mc-panel.sh" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
has() { # has <label> <line>
  if printf '%s\n' "$OUT" | grep -qxF -- "$2"; then ok "$1"; else
    fail "$1: no line '$2' in"
    printf '%s\n' "$OUT" "$ERR" >&2
  fi
}
hasnt() { # hasnt <label> <extended regexp>
  if printf '%s\n' "$OUT" | grep -qE -- "$2"; then
    fail "$1: $(printf '%s\n' "$OUT" | grep -E -- "$2" | head -n 1)"
  else ok "$1"; fi
}
is() { # is <label> <whole output>
  if [ "$OUT" = "$2" ]; then ok "$1"; else
    fail "$1: got"
    printf '%s\n' "$OUT" "$ERR" >&2
  fi
}

golden=$repo_root/tests/fixtures/panel-lines/core
none=$tmp/none
printf 'format\t1\n' >"$none"
empty=$tmp/empty
: >"$empty"
replaced="^(flight|finished|waiting|merge-ready|merge-command|queued|approvals|health)$tab"

setup
# A live session the shell's own lines name.
mkdir -p "$fleet"
printf '900\tw-one\tflight:docs\t-\tstream-json\t-\tprocess %s\n' "$$" >>"$fleet/registry"

# ---------------------------------------------------------------------------
# As shipped: the shell's lines, and the core never asked.
# ---------------------------------------------------------------------------
says 0 "$golden"
run shipped digest --program alpha --target mc-alpha --now 2000
expect_rc "the shipped digest" 0
has "as shipped a session is a flight record" "flight${tab}w-one${tab}flight:docs${tab}stream-json${tab}working"
hasnt "as shipped the digest holds nothing of the core's" "^core"
run shipped line --program alpha --now 2000
run shipped text --program alpha
has "as shipped the text panel counts what is in flight" "in flight: 1"
if [ -s "$tmp/asked" ]; then fail "as shipped the core was asked: $(cat "$tmp/asked")"; else ok "as shipped the core is never asked"; fi

# ---------------------------------------------------------------------------
# The core's lines in place of the shell's.
# ---------------------------------------------------------------------------
run core digest --program alpha --target mc-alpha --now 2000
expect_rc "the digest with the core's lines" 0
if [ "$(cat "$tmp/asked")" = "panel --program alpha" ] && [ "$(cat "$tmp/no-fetch")" = 1 ]; then
  ok "the core is asked once, for this program, with no fetch"
else
  fail "the core was asked: $(cat "$tmp/asked"), no-fetch '$(cat "$tmp/no-fetch")'"
fi
has "the lines were read" "core${tab}ok"
has "a waiting item is a line" "core-line${tab}waiting${tab}A question for you: May the docs move? · read 25 Dec 14:05"
has "a ready pull request is a line naming it" "core-line${tab}ready${tab}Ready to merge: Add the widget (#7 in acme/widgets) · read 25 Dec 14:05${tab}acme/widgets#7"
has "what the records do not tell is a line of its kind" "core-line${tab}unknown${tab}ready${tab}Which pull requests are ready to merge is not on record, so one may wait for you · read 25 Dec 14:05"
has "a unit is a line with its title and step" "core-line${tab}unit${tab}Show the panel's lines: reviewing the work, at the step self review · read 25 Dec 14:05"
has "a unit with no record is unknown" "core-line${tab}unit${tab}A one-off change: what it is doing is unknown · read 25 Dec 14:05"
hasnt "no record of the shell's lines is left" "$replaced"
hasnt "no line names a session or its scope" "w-one|flight:docs"
hasnt "what the launcher says on stderr is no line" "notice of the launcher"
has "the wake's own count stays for the mod" "pending${tab}0"
said="something waits on you, and a pull request is ready to merge, and whether anything else waits on you is unknown"
has "the line form says what needs the operator" "line${tab}mission control alpha: $said, 0 pending, rung -"

run core line --program alpha --target mc-alpha --now 2000
is "the line verb says the same" "mission control alpha: $said, 0 pending, rung -"

run core text --program alpha --target mc-alpha
is "the text panel is the core's lines" "mission control alpha
waiting on you:
  A question for you: May the docs move? · read 25 Dec 14:05
ready to merge:
  Ready to merge: Add the widget (#7 in acme/widgets) · read 25 Dec 14:05
  Which pull requests are ready to merge is not on record, so one may wait for you · read 25 Dec 14:05
in progress:
  Show the panel's lines: reviewing the work, at the step self review · read 25 Dec 14:05
  A one-off change: what it is doing is unknown · read 25 Dec 14:05
pending wakes: 0
rung: - (no budget computed yet)"

line_is() { # line_is <label> <what waits>
  run core line --program alpha
  is "$1" "mission control alpha: $2, rung -"
}
rows 'waiting\tq'
line_is "a waiting item alone" "something waits on you"
rows 'ready\tr'
line_is "a ready pull request alone" "a pull request is ready to merge"
rows 'unknown\twaiting\tw'
line_is "unknown waiting items alone" "whether anything waits on you is unknown"
rows 'unknown\tready\tr'
line_is "unknown readiness alone" "whether anything waits on you is unknown"
run core text --program alpha
is "beside unknown readiness the text panel does not say nothing waits" "mission control alpha
ready to merge:
  r
in progress:
  nothing
rung: - (no budget computed yet)"
rows 'unknown\twaiting\tw' 'unknown\tunit\tu'
run core text --program alpha
is "an unknown part of the text panel is not nothing" "mission control alpha
waiting on you:
  w
in progress:
  u
rung: - (no budget computed yet)"

rows 'waiting\t1' 'waiting\t2' 'waiting\t3' 'waiting\t4' 'waiting\t5' 'waiting\t6' 'waiting\t7' 'unknown\twaiting\tw'
run core text --program alpha
is "the text panel lists five lines of a part and says there are more" "mission control alpha
waiting on you:
  1
  2
  3
  4
  5
  and more, not listed here
  w
in progress:
  nothing
rung: - (no budget computed yet)"
run core digest --program alpha --now 2000
has "the digest holds them all" "core-line${tab}waiting${tab}7"
rows 'ready\tr' 'unknown\tready\t1' 'unknown\tready\t2' 'unknown\tready\t3' 'unknown\tready\t4' 'unknown\tready\t5' 'unknown\tready\t6' 'unknown\tready\t7'
run core text --program alpha
is "and five of what is unknown of it" "mission control alpha
ready to merge:
  r
  1
  2
  3
  4
  5
  and more that is unknown, not listed here
in progress:
  nothing
rung: - (no budget computed yet)"

says 0 "$none"
run core digest --program alpha --now 2000
has "no lines is a reading" "core${tab}ok"
hasnt "no lines gives no line" "^core-line"
run core text --program alpha
is "the text panel with no lines" "mission control alpha
waiting on you:
  nothing on record, and whether a pull request needs you is unknown
in progress:
  nothing
rung: - (no budget computed yet)"
line_is "the line with no lines does not speak for the pull requests" "nothing on record waits on you, and whether a pull request needs you is unknown"

printf 'format\t1\nwaiting\ta\033[2Jb\302\233c\001 · read 14:05\nready\tr\n' >"$tmp/odd"
says 0 "$tmp/odd"
run core digest --program alpha --now 2000
has "control bytes are dropped" "core-line${tab}waiting${tab}a[2Jbc · read 14:05"
has "a ready line that names no pull request stands" "core-line${tab}ready${tab}r"

# ---------------------------------------------------------------------------
# The core cannot answer: unknown and why, never nothing.
# ---------------------------------------------------------------------------
unread() { # unread <label> <why>
  run core digest --program alpha --now 2000
  expect_rc "$1: the digest goes on" 0
  has "$1: the digest says why" "core${tab}unread${tab}$2"
  hasnt "$1: no line and no shell record" "^core-line|$replaced"
  has "$1: the rest of the digest is there" "rung${tab}-${tab}no budget computed yet"
  run core line --program alpha
  is "$1: the line says unknown" "mission control alpha: what is going on is unknown ($2), rung -"
  run core text --program alpha
  is "$1: the text panel says unknown" "mission control alpha
what is going on: unknown ($2)
rung: - (no budget computed yet)"
}
says 69 "$empty"
unread "no core" "planwright's core program is not installed yet, or cannot start"
says 2 "$empty" 'planwright: unknown command "panel"'
unread "an older core" "planwright's core program is older than this panel"
says 2 "$empty" 'panic: runtime error: index out of range'
unread "a core that crashed" "planwright's core program failed"
says 1 "$empty"
unread "an unreadable store" "planwright's own records cannot be read"
says 3 "$empty"
unread "no store" "planwright's own records are not on this machine yet"
says 4 "$empty"
unread "a store of another version" "planwright's own records are of another version than its core program"
says 5 "$empty"
unread "a busy store" "planwright's own records are in use and did not come free in time"
says 6 "$empty"
unread "a store others can reach" "other accounts can reach planwright's own records, so they are not read"
form="planwright's core program answered in a form this panel does not know"
printf 'format\t2\nunit\tx\n' >"$tmp/form"
says 0 "$tmp/form"
unread "an unknown form" "$form"
says 0 "$empty"
unread "no answer" "$form"
for odd in 'later\tsomething' 'unit\t' 'unknown\tlater\tx' 'unknown\twaiting'; do
  rows 'waiting\tq' "$odd" 'unit\tu'
  unread "a row '$odd'" "$form"
done
says 1 "$golden"
unread "a failure after some rows" "planwright's own records cannot be read"
# The bound is cut to one second in the copy; the stand-in would sleep on.
sed 's/^CORE_BOUND=.*/CORE_BOUND=1/' "$tmp/core/scripts/mc-panel.sh" >"$tmp/bounded" && cp "$tmp/bounded" "$tmp/core/scripts/mc-panel.sh"
printf '#!/bin/sh\nexec sleep 60\n' >"$tmp/core/libexec/planwright"
run core digest --program alpha --now 2000
has "a core that does not answer in time is unknown" "core${tab}unread${tab}planwright's core program did not answer in time"
rm -f "$tmp/core/libexec/planwright"
run core digest --program alpha --now 2000
has "no launcher at all is unknown too" "core${tab}unread${tab}planwright's core program is not installed yet, or cannot start"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
