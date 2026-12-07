#!/bin/sh
# check-bootstrap-supersession.sh — the bootstrap bundle's portable-shell
# runtime decision (specs/bootstrap/design.md D-34) keeps the wording it was
# signed with, and carries a superseded-by note naming core-rewrite's Go
# decision (core-rewrite D-2), which must exist. A record superseded in place
# keeps its body untouched (doctrine/spec-format.md), so the body is pinned
# here verbatim: any edit to it, its heading, or text after the note fails.
# Only the note's own paragraph may follow the body.
#
# Usage: check-bootstrap-supersession.sh [--spec-root <dir>]
#   (default: the spec root this script's repo resolves,
#   scripts/resolve-root.sh spec)
# Exit codes: 0 conforms; 1 findings, on stderr; 2 usage, a missing file, or
#   malformed input (a NUL byte, an unclosed code fence).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-bootstrap-supersession
root=''
while [ $# -gt 0 ]; do
  case $1 in
    --spec-root)
      [ $# -ge 2 ] && [ -n "$2" ] || {
        printf '%s\n' "$me: --spec-root needs a directory" >&2
        exit 2
      }
      root=$2
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--spec-root <dir>]" >&2
      exit 2
      ;;
  esac
done
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
[ -f "$script_dir/spec-parse.sh" ] && [ -r "$script_dir/spec-parse.sh" ] || {
  printf '%s\n' "$me: broken install: spec-parse.sh is missing or not readable" >&2
  exit 2
}
# shellcheck source=scripts/spec-parse.sh
. "$script_dir/spec-parse.sh"
if [ -z "$root" ]; then
  root=$(cd "$script_dir/.." && /bin/sh "$script_dir/resolve-root.sh" spec) || {
    printf '%s\n' "$me: no --spec-root given and the spec root did not resolve" >&2
    exit 2
  }
fi
old_rel=bootstrap/design.md
new_rel=core-rewrite/design.md
old=$root/$old_rel
new=$root/$new_rel
for f in "$old" "$new"; do
  [ -f "$f" ] && [ -r "$f" ] || {
    printf '%s\n' "$me: cannot read ${f#"$root"/} under the spec root" >&2
    exit 2
  }
  # A NUL hides text from awk, and an unclosed fence would hide the rest of
  # the file from the fence-aware lookup below.
  rc=0
  open=$(spec_parse_fence_balance "$f") || rc=$?
  case $rc in
    0) ;;
    3)
      printf '%s\n' "$me: ${f#"$root"/}: end of file inside an open column-0 code fence (opened at line $open)" >&2
      exit 2
      ;;
    *) exit 2 ;;
  esac
done

findings=0
finding() {
  printf '%s\n' "$me: $*" >&2
  findings=$((findings + 1))
}

# A function, not a heredoc inside $(...): bash 3.2 (macOS /bin/sh) misparses
# unbalanced parentheses in a heredoc nested in a command substitution.
pinned() {
  cat <<'EOF'
### D-34: Implementation runtime is portable POSIX/bash  (N)

**Decision:** The validator, hooks, and writer scripts are portable shell (bash, POSIX
where feasible, compatible with macOS bash 3.2 and BSD tooling).

**Alternatives considered:**
- Python (stdlib). Rejected because: it adds an interpreter dependency the seed's "no mise"
  spirit pushes against.
- Node/TypeScript. Rejected because: it adds a toolchain + build step for small scripts.

**Chosen because:** zero extra runtime for adopters beyond a shell + git + gh; matches
pair-flow's shell scripts and Claude Code hook norms. Heavier logic (gate parsing) is
awkward but tractable in shell + awk.
EOF
}

# part <body|note|tail|count>: one part of the D-34 section. The note is the
# paragraph opening with the marker; body is what precedes it, tail follows.
# The shared grammar names the heading; the fence lexer is left out because
# the body is compared byte for byte, fenced lines included. Each awk read of
# a design file takes it on stdin: awk would treat a relative path such as
# x=y/specs/... as a variable assignment, not a file.
part() {
  awk -v want="$1" "$spec_parse_awk_grammar"'
    spec_parse_dec_id($0) == "D-34" { heads++; on = 1; where = "body"; if (want == "body") print; next }
    on && /^##/ { on = 0 }
    !on { next }
    where == "body" && /^\*\*Superseded-by: core-rewrite D-2\*\*/ { where = "note"; notes++ }
    where == "note" && /^$/ { where = "tail" }
    where == want { print }
    END { if (want == "count") printf "%d %d\n", heads, notes }
  ' <"$old"
}

counts=$(part count)
heads=${counts% *}
notes=${counts#* }
if [ "$heads" = 0 ]; then
  finding "$old_rel has no D-34 decision heading"
elif [ "$heads" != 1 ]; then
  finding "$old_rel has $heads D-34 decision headings"
else
  # The trailing dot keeps $(...) from stripping trailing blank lines, so a
  # blank line added before the note is a difference too. The pin itself ends
  # at the body's last line; the newline printed after it stands for the one
  # blank line that separates the body from the note.
  want=$(
    pinned
    printf '\n.'
  )
  body=$(
    part body
    printf '.'
  )
  if [ "$body" != "$want" ]; then
    # Through ENVIRON, not -v: macOS awk refuses a newline in a -v value.
    at=$(printf '%s\n' "$body" | BS_WANT=$want awk '
      BEGIN { n = split(ENVIRON["BS_WANT"], w, "\n") }
      { if ($0 != w[NR]) { print NR; done = 1; exit } }
      END { if (!done) print (NR < n ? NR + 1 : n + 1) }
    ')
    finding "D-34's signed wording changed (first difference at line $at of the decision); a superseded record's body stays untouched"
  fi
  [ "$notes" = 1 ] \
    || finding "D-34 has no superseded-by note naming core-rewrite D-2 (a paragraph opening '**Superseded-by: core-rewrite D-2**')"
  tail=$(part tail)
  [ -z "$(printf '%s' "$tail" | tr -d ' \n')" ] \
    || finding "D-34's wording changed: text follows its superseded-by note"
fi

# Fence-aware: a D-2 heading shown inside a code fence is not the decision.
awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  spec_parse_dec_id($0) == "D-2" { found = 1; exit }
  END { exit !found }
' <"$new" \
  || finding "$new_rel has no D-2 decision, which D-34's note names"

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s)" >&2
  exit 1
fi
printf '%s\n' "$me: bootstrap D-34 keeps its signed wording and its superseded-by note naming core-rewrite D-2"
