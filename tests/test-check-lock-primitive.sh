#!/bin/bash
# Tests for scripts/check-lock-primitive.sh — the retired-mkdir guard.
#
# The guard flags a `mkdir` WITHOUT -p whose exit status is read, because that
# pair is what makes a mkdir a lock: the script is asking the kernel "did I win
# this path", and the mkdir answer to that question was measured wrong. The
# cases below are organised around the two ways such a guard fails. It can
# MISS — the status consumed by a form nobody thought of, nested in a subshell,
# or read on the line below — and it can FLAG WHAT IT MUST NOT: the ~40
# `mkdir -p` error checks the tree already carries, the prose in a comment or a
# heredoc, an identifier that merely contains the letters.
#
# The annotation is the third axis. It exempts only with a reason, only on the
# mkdir line or the line directly above it, and a reasonless one is an offense
# of its own — otherwise the escape hatch becomes a blanket.
#
# The fail-closed arm is the last. Anything that would make the scan cover less
# than it claims — an absent root or scope directory, an unreadable file, a
# scan reaching nothing — must exit 2 rather than report a clean tree.
#
# shellcheck disable=SC2016,SC1003 # every fixture body below is literal shell
# text the guard must read as written, a trailing continuation backslash
# included; expanding or escaping it here would defeat the fixture.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
CHECKER="$REPO_ROOT/scripts/check-lock-primitive.sh"

failures=0
assert() {
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}

assert_contains() {
  case "$2" in
    *"$3"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (output did not mention '$3'): $2" >&2
      failures=$((failures + 1))
      ;;
  esac
}

assert_not_contains() {
  case "$2" in
    *"$3"*)
      echo "FAIL: $1 (output mentioned '$3'): $2" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}

if [ ! -f "$CHECKER" ]; then
  echo "FAIL: checker script missing at $CHECKER" >&2
  exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

make_root() {
  mkdir -p "$1/scripts" "$1/tests" "$1/githooks" || exit 1
}

# write_file <path> <line>... — verbatim, no shebang added.
write_file() {
  wf_path="$1"
  shift
  mkdir -p "$(dirname "$wf_path")" || exit 1
  for wf_line in "$@"; do
    printf '%s\n' "$wf_line"
  done >"$wf_path" || exit 1
}

# write_script <path> <line>... — a shebang-bearing file.
write_script() {
  ws_path="$1"
  shift
  write_file "$ws_path" '#!/bin/sh' 'set -u' "$@"
}

# ---------------------------------------------------------------------------
# 1. Each offending form, one fixture each. A guard that catches `if mkdir` and
#    nothing else would look healthy on this repo's most visible lock and still
#    let every other spelling through.
# ---------------------------------------------------------------------------
make_root "$tmp/forms"
write_script "$tmp/forms/scripts/if.sh" \
  'if mkdir "$lock" 2>/dev/null; then' \
  '  exit 0' \
  'fi'
write_script "$tmp/forms/scripts/elif.sh" \
  'if [ -d "$lock" ]; then' \
  '  exit 1' \
  'elif mkdir "$lock"; then' \
  '  exit 0' \
  'fi'
write_script "$tmp/forms/scripts/bang.sh" \
  'if ! mkdir "$lock" 2>/dev/null; then' \
  '  exit 1' \
  'fi'
write_script "$tmp/forms/scripts/while.sh" \
  'while mkdir "$lock" 2>/dev/null; do' \
  '  break' \
  'done'
write_script "$tmp/forms/scripts/until.sh" \
  'until mkdir "$lock" 2>/dev/null; do' \
  '  sleep 1' \
  'done'
write_script "$tmp/forms/scripts/and.sh" 'mkdir "$lock" && exit 0'
write_script "$tmp/forms/scripts/or.sh" 'mkdir -- "$lock" || return 1'
write_script "$tmp/forms/scripts/besteffort.sh" 'mkdir "$lock" 2>/dev/null || true'
write_script "$tmp/forms/tests/then.sh" \
  'if' \
  '  mkdir "$lock"; then' \
  '  exit 0' \
  'fi'
write_script "$tmp/forms/scripts/bslash.sh" '\mkdir "$lock" && exit 0'
write_script "$tmp/forms/scripts/dq.sh" '"mkdir" "$lock" && exit 0'
write_script "$tmp/forms/scripts/sq.sh" "'mkdir' \"\$lock\" && exit 0"
write_script "$tmp/forms/scripts/split.sh" 'mk"dir" "$lock" && exit 0'
out="$(/bin/bash "$CHECKER" "$tmp/forms" 2>&1)"
assert "every status-consuming mkdir form fails" 1 $?
assert_contains "the if form is named" "$out" "scripts/if.sh:3:"
assert_contains "the elif form is named" "$out" "scripts/elif.sh:5:"
assert_contains "the negated form is named" "$out" "scripts/bang.sh:3:"
assert_contains "the while form is named" "$out" "scripts/while.sh:3:"
assert_contains "the until form is named" "$out" "scripts/until.sh:3:"
assert_contains "the && form is named" "$out" "scripts/and.sh:3:"
assert_contains "the || form is named" "$out" "scripts/or.sh:3:"
assert_contains "a best-effort '|| true' counts as consuming the status" "$out" "scripts/besteffort.sh:3:"
# A quoting spelling is still the command. `\mkdir` is the documented way to
# bypass a function or alias of the same name, and it runs the same binary, so
# a guard that reads it as a different word is one escaped character away from
# being bypassed on purpose.
assert_contains "a backslash-escaped mkdir is still mkdir" "$out" "scripts/bslash.sh:3:"
assert_contains "a double-quoted mkdir is still mkdir" "$out" "scripts/dq.sh:3:"
assert_contains "a single-quoted mkdir is still mkdir" "$out" "scripts/sq.sh:3:"
assert_contains "a mkdir split across a quote is still mkdir" "$out" "scripts/split.sh:3:"
# The same reading applied to the options, where it cuts the other way: a
# quoted `-p` is still `-p`, so flagging it would be a false report against a
# site that is not a lock at all.
make_root "$tmp/quotedopt"
write_script "$tmp/quotedopt/scripts/esc.sh" 'mkdir \-p "$d" || exit 1'
write_script "$tmp/quotedopt/scripts/dqopt.sh" 'mkdir "-p" "$d" || exit 1'
out2="$(/bin/bash "$CHECKER" "$tmp/quotedopt" 2>&1)"
assert "a quoted -p is read as -p, so the tree is clean" 0 $?
assert_not_contains "an escaped -p is not reported" "$out2" "esc.sh"
assert_not_contains "a double-quoted -p is not reported" "$out2" "dqopt.sh"

# ---------------------------------------------------------------------------
# 1b. A command substitution inside an operand does not end the command.
#     Lock paths are normally BUILT, so if a `$(...)` in the operands hides the
#     chain operator behind it, the guard misses the most ordinary spelling
#     there is while looking healthy on the contrived ones.
# ---------------------------------------------------------------------------
make_root "$tmp/cmdsub"
write_script "$tmp/cmdsub/scripts/chain.sh" 'mkdir "$d/$(id -u).lock" && exit 0'
write_script "$tmp/cmdsub/scripts/orform.sh" 'mkdir "$(dirname "$x")/l" || return 1'
write_script "$tmp/cmdsub/scripts/thenform.sh" \
  'if' \
  '  mkdir "$d/$(id -u).lock"; then' \
  '  exit 0' \
  'fi'
# And the mirror: an option-looking word INSIDE the substitution is not an
# option to mkdir, so it must not exempt the site.
write_script "$tmp/cmdsub/scripts/fakeopt.sh" 'mkdir "$(opts -p)/l" && exit 0'
out3="$(/bin/bash "$CHECKER" "$tmp/cmdsub" 2>&1)"
assert "a built lock path does not hide the chain operator" 1 $?
assert_contains "the && form survives a command substitution" "$out3" "scripts/chain.sh:3:"
assert_contains "the || form survives one" "$out3" "scripts/orform.sh:3:"
assert_contains "the '; then' form survives one" "$out3" "scripts/thenform.sh:4:"
assert_contains "a -p inside the substitution does not exempt the mkdir" "$out3" "scripts/fakeopt.sh:3:"
# The control: with -p actually given, the same shape is clean.
make_root "$tmp/cmdsubok"
write_script "$tmp/cmdsubok/scripts/ok.sh" 'mkdir -p "$d/$(id -u).lock" || exit 1'
out4="$(/bin/bash "$CHECKER" "$tmp/cmdsubok" 2>&1)"
assert "the same shape with -p is clean" 0 $?
assert_not_contains "a real -p still exempts across a substitution" "$out4" "ok.sh"

# ---------------------------------------------------------------------------
# 1c. A group does not swallow the status. The last command in a subshell or a
#     brace group IS the group, so `(mkdir d) && ...` reads the mkdir status
#     exactly as `mkdir d && ...` does — and both forms are what the docs above
#     say this guard covers.
# ---------------------------------------------------------------------------
make_root "$tmp/groups"
write_script "$tmp/groups/scripts/subsh.sh" '(mkdir "$d") && exit 0'
write_script "$tmp/groups/scripts/brace.sh" '{ mkdir "$d"; } && exit 0'
write_script "$tmp/groups/scripts/subshor.sh" '(mkdir "$d") || return 1'
write_script "$tmp/groups/scripts/nested.sh" '( { mkdir "$d"; } ) && exit 0'
write_script "$tmp/groups/scripts/redir.sh" '(umask 077 && mkdir "$d") 2>/dev/null || exit 1'
out5="$(/bin/bash "$CHECKER" "$tmp/groups" 2>&1)"
assert "a mkdir at the end of a group is still read" 1 $?
assert_contains "a subshell does not hide it" "$out5" "scripts/subsh.sh:3:"
assert_contains "a brace group does not hide it" "$out5" "scripts/brace.sh:3:"
assert_contains "nor does the || form" "$out5" "scripts/subshor.sh:3:"
assert_contains "nor a group inside a group" "$out5" "scripts/nested.sh:3:"
assert_contains "nor a redirection on the group" "$out5" "scripts/redir.sh:3:"
# Control: the same groups with -p stay clean, so the look-through did not turn
# every grouped mkdir into a finding.
make_root "$tmp/groupsok"
write_script "$tmp/groupsok/scripts/ok.sh" '(mkdir -p "$d") && exit 0'
write_script "$tmp/groupsok/scripts/ok2.sh" '{ mkdir -p "$d"; } || exit 1'
out6="$(/bin/bash "$CHECKER" "$tmp/groupsok" 2>&1)"
assert "a grouped mkdir -p is still clean" 0 $?
assert_not_contains "no grouped mkdir -p is reported" "$out6" "ok.sh"

# ---------------------------------------------------------------------------
# 1d. A heredoc whose delimiter starts with a digit is still a heredoc. The
#     reason digits are refused is that `<<2` is an arithmetic shift, and a
#     shift operand is a NUMBER — `2EOF` is not one, so reading its body as
#     shell reports prose as code.
# ---------------------------------------------------------------------------
make_root "$tmp/hd"
write_file "$tmp/hd/scripts/digit.sh" '#!/bin/sh' 'set -u' 'cat <<2EOF' \
  'mkdir "$d" && exit 0' '2EOF'
out7="$(/bin/bash "$CHECKER" "$tmp/hd" 2>&1)"
assert "a digit-led heredoc delimiter does not leak its body" 0 $?
assert_not_contains "the heredoc body is not read as code" "$out7" "digit.sh"
# Control: the shift it was protecting stays a shift, and the guard still sees
# the line after it as code.
make_root "$tmp/shift"
write_script "$tmp/shift/scripts/sh.sh" 'n=$((1 << 2))' 'mkdir "$d" && exit 0'
out8="$(/bin/bash "$CHECKER" "$tmp/shift" 2>&1)"
assert "a shift is not read as a heredoc" 1 $?
assert_contains "and the code after it is still scanned" "$out8" "scripts/sh.sh:4:"

# ---------------------------------------------------------------------------
# 1e. A case pattern closes nothing it did not open. Its bare `)` reaches the
#     same pop as a substitution boundary, and the nesting level is what tells
#     an operand of this command from an operand of one inside it — so a
#     pattern driving that level below zero would misattribute every operand
#     after it.
# ---------------------------------------------------------------------------
make_root "$tmp/casepat"
write_script "$tmp/casepat/scripts/after.sh" \
  'case $x in' '  a) echo one ;;' 'esac' 'mkdir "$d/$(id -u).l" && exit 0'
write_script "$tmp/casepat/scripts/insub.sh" \
  'v=$(case $x in a) echo 1 ;; esac)' 'mkdir "$d/$(id -u).l" && exit 0'
write_script "$tmp/casepat/scripts/within.sh" \
  'case $x in' '  a) mkdir "$d/$(id -u).l" && exit 0 ;;' 'esac'
write_script "$tmp/casepat/scripts/alt.sh" \
  'case $x in' '  a|b) mkdir "$d" -p ;;' 'esac' 'mkdir "$d" && exit 0'
out9="$(/bin/bash "$CHECKER" "$tmp/casepat" 2>&1)"
assert "a case pattern does not derail the scan" 1 $?
assert_contains "code after a case statement is still scanned" "$out9" "scripts/after.sh:6:"
assert_contains "code after a case inside a substitution is too" "$out9" "scripts/insub.sh:4:"
assert_contains "a mkdir inside a case arm is seen" "$out9" "scripts/within.sh:4:"
assert_contains "an alternation pattern does not hide the next command" "$out9" "scripts/alt.sh:6:"
# `--` ends the options, so what follows is a directory named `-p`, not the
# flag. The contract block above claimed this read as an option; it does not,
# and a limit the guard does not have is as misleading as one it does.
make_root "$tmp/ddash"
write_script "$tmp/ddash/scripts/dd.sh" 'mkdir -- -p && exit 0'
out10="$(/bin/bash "$CHECKER" "$tmp/ddash" 2>&1)"
assert "a directory named -p after -- is not a -p option" 1 $?
assert_contains "and the site is named" "$out10" "scripts/dd.sh:3:"
assert_contains "the '; then' form is named" "$out" "tests/then.sh:4:"
assert_contains "the '; then' offense says which form it is" "$out" "tested by a following 'then'"
assert_contains "the remedy names the lock library" "$out" "scripts/lock-lib.sh"
assert_contains "the remedy names the annotation" "$out" "not-a-lock:"

# ---------------------------------------------------------------------------
# 2. The same forms nested, where a line-anchored match loses them: inside a
#    subshell, inside a brace group, and after `;`, `|`, `&&` or `||`.
# ---------------------------------------------------------------------------
make_root "$tmp/nested"
write_script "$tmp/nested/scripts/subshell.sh" '(mkdir "$lock" 2>/dev/null && printf held) &'
write_script "$tmp/nested/scripts/group.sh" '{ mkdir "$lock" || exit 1; }'
write_script "$tmp/nested/scripts/semi.sh" 'printf start; mkdir "$lock" && printf held'
write_script "$tmp/nested/scripts/pipe.sh" 'printf x | grep -q x; mkdir "$lock" || exit 1'
write_script "$tmp/nested/tests/chained.sh" '[ -d "$lock" ] || mkdir "$lock" || exit 1'
write_script "$tmp/nested/tests/subcond.sh" \
  'if (mkdir "$lock"); then' \
  '  exit 0' \
  'fi'
out="$(/bin/bash "$CHECKER" "$tmp/nested" 2>&1)"
assert "nested status consumption fails" 1 $?
assert_contains "the subshell form is named" "$out" "scripts/subshell.sh:3:"
assert_contains "the brace-group form is named" "$out" "scripts/group.sh:3:"
assert_contains "the form after ';' is named" "$out" "scripts/semi.sh:3:"
assert_contains "the form after a pipeline is named" "$out" "scripts/pipe.sh:3:"
assert_contains "the form reached through '||' is named" "$out" "tests/chained.sh:3:"
assert_contains "a subshell inside a condition is named" "$out" "tests/subcond.sh:3:"

# ---------------------------------------------------------------------------
# 3. The status read on the NEXT line. `mkdir` then `rc=$?` is the same lock
#    with the test moved one line down, and nothing on the mkdir line shows it.
# ---------------------------------------------------------------------------
make_root "$tmp/rc"
write_script "$tmp/rc/scripts/next.sh" \
  'mkdir "$lock"' \
  'rc=$?' \
  '[ "$rc" -eq 0 ] || exit 1'
write_script "$tmp/rc/tests/spaced.sh" \
  'mkdir "$lock"' \
  '' \
  '# the acquire either won or it did not' \
  'status=$?'
out="$(/bin/bash "$CHECKER" "$tmp/rc" 2>&1)"
assert "a status read on the next line fails" 1 $?
assert_contains "the next-line read names the mkdir line" "$out" "scripts/next.sh:3:"
assert_contains "the offense says the status is read as \$?" "$out" "read on the next line"
assert_contains "blank and comment lines do not break the next-line read" "$out" "tests/spaced.sh:3:"

# A plain mkdir whose status nobody reads is not a lock, and neither is one
# followed by ordinary code.
make_root "$tmp/unread"
write_script "$tmp/unread/scripts/plain.sh" \
  'mkdir "$dir"' \
  'printf done'
write_script "$tmp/unread/tests/later.sh" \
  'mkdir "$dir"' \
  'run_thing "$dir" >/dev/null 2>&1' \
  'rc=$?'
out="$(/bin/bash "$CHECKER" "$tmp/unread" 2>&1)"
assert "a mkdir whose status nobody reads passes" 0 $?
assert_contains "the clean run reports a file count" "$out" "check-lock-primitive: clean ("

# ---------------------------------------------------------------------------
# 4. Every `-p` spelling is exempt. A mkdir -p succeeds on a directory that
#    already exists, so its status cannot signal exclusion — and the tree
#    carries dozens of `if ! mkdir -p ...; then` error checks that a guard
#    flagging them would bury.
# ---------------------------------------------------------------------------
make_root "$tmp/parents"
write_script "$tmp/parents/scripts/check.sh" \
  'if ! mkdir -p "$dir"; then' \
  '  exit 1' \
  'fi'
write_script "$tmp/parents/scripts/long.sh" 'mkdir --parents "$dir" || exit 1'
write_script "$tmp/parents/scripts/cluster.sh" 'mkdir -pv "$dir" && printf made'
write_script "$tmp/parents/scripts/mode.sh" 'mkdir -m 0700 -p "$dir" 2>/dev/null || true'
write_script "$tmp/parents/tests/after-operand.sh" 'mkdir "$a" -p && printf made'
write_script "$tmp/parents/tests/nextline.sh" \
  'mkdir -p "$dir"' \
  'rc=$?'
write_script "$tmp/parents/githooks/pre-commit" 'mkdir -p "$dir" || exit 1'
out="$(/bin/bash "$CHECKER" "$tmp/parents" 2>&1)"
assert "no -p spelling is flagged" 0 $?
assert_not_contains "the -p error check is not named" "$out" "scripts/check.sh"

# ---------------------------------------------------------------------------
# 5. Prose is not code. Every file that documents this rule quotes the shape it
#    forbids, so a guard that reads a comment, a heredoc body or a
#    single-quoted string as a call would flag its own explanation.
# ---------------------------------------------------------------------------
make_root "$tmp/prose"
write_script "$tmp/prose/scripts/commented.sh" \
  '# if mkdir "$lock"; then ... was the old shape' \
  '    # mkdir "$lock" || exit 1' \
  'printf fine'
write_script "$tmp/prose/scripts/heredoc.sh" \
  "cat <<'DOC'" \
  'if mkdir "$lock"; then' \
  '  exit 0' \
  'fi' \
  'DOC' \
  'printf fine'
write_script "$tmp/prose/scripts/heredoc-unquoted.sh" \
  'cat <<DOC' \
  'mkdir "$lock" || exit 1' \
  'DOC' \
  'printf fine'
write_script "$tmp/prose/tests/quoted.sh" \
  "printf '%s\\n' 'mkdir \"\$lock\" || exit 1'" \
  'printf fine'
write_script "$tmp/prose/tests/message.sh" \
  'printf "%s\n" "mkdir failed" || exit 1'
write_script "$tmp/prose/githooks/pre-push" \
  'for t in awk mkdir sed; do' \
  '  command -v "$t" >/dev/null || exit 1' \
  'done'
out="$(/bin/bash "$CHECKER" "$tmp/prose" 2>&1)"
assert "prose mentioning the shape is not flagged" 0 $?

# An identifier that merely contains the letters is not the command.
make_root "$tmp/ident"
write_script "$tmp/ident/scripts/idents.sh" \
  'mkdir_failure_kind=none' \
  '_mkdir_rc=0' \
  'printf "%s" "$mkdir_out" || exit 1' \
  '[ "$_mkdir_rc" -eq 0 ] && printf ok'
out="$(/bin/bash "$CHECKER" "$tmp/ident" 2>&1)"
assert "identifiers containing the letters are not flagged" 0 $?
assert_not_contains "no identifier is reported" "$out" "scripts/idents.sh"

# ---------------------------------------------------------------------------
# 6. The annotation, in both placements, exempts a real status read.
# ---------------------------------------------------------------------------
make_root "$tmp/annot"
write_script "$tmp/annot/scripts/trailing.sh" \
  'mkdir -m 0700 "$d" 2>/dev/null || true # not-a-lock: best-effort bootstrap, EEXIST is success'
write_script "$tmp/annot/scripts/above.sh" \
  '# not-a-lock: a deliberate mkdir-atomicity probe, not an acquisition' \
  'if mkdir "$probe" 2>/dev/null; then' \
  '  printf won' \
  'fi'
write_script "$tmp/annot/tests/nextline.sh" \
  '# not-a-lock: mode-pinned bootstrap where EEXIST is success' \
  'mkdir -m 0700 "$d"' \
  'rc=$?'
out="$(/bin/bash "$CHECKER" "$tmp/annot" 2>&1)"
assert "an annotated site with a reason is exempt in both placements" 0 $?

# The annotation must sit on the mkdir line or the line directly above it. One
# that can drift away from its site stops being about that site.
make_root "$tmp/drift"
write_script "$tmp/drift/scripts/gap.sh" \
  '# not-a-lock: this reason belongs to something else entirely' \
  '' \
  'if mkdir "$lock"; then' \
  '  exit 0' \
  'fi'
out="$(/bin/bash "$CHECKER" "$tmp/drift" 2>&1)"
assert "an annotation separated by a blank line exempts nothing" 1 $?
assert_contains "the drifted-annotation site is still named" "$out" "scripts/gap.sh:5:"

# A reasonless annotation exempts nothing and is reported distinctly.
make_root "$tmp/noreason"
write_script "$tmp/noreason/scripts/bare.sh" \
  '# not-a-lock:' \
  'if mkdir "$lock"; then' \
  '  exit 0' \
  'fi'
write_script "$tmp/noreason/tests/trailing.sh" \
  'mkdir "$d" || true # not-a-lock:   '
out="$(/bin/bash "$CHECKER" "$tmp/noreason" 2>&1)"
assert "a reasonless annotation fails" 1 $?
assert_contains "the reasonless annotation is reported on its own line" "$out" "scripts/bare.sh:3:"
assert_contains "the reasonless annotation is named as such" "$out" "annotation with no reason"
assert_contains "the site it failed to exempt is still named" "$out" "scripts/bare.sh:4:"
assert_contains "a reasonless trailing annotation is reported too" "$out" "tests/trailing.sh:3:"

# ---------------------------------------------------------------------------
# 7. Reach: an extensionless githooks/ hook (the case a *.sh glob misses) and a
#    shebang-less sourced library (the mirror gap). lock-lib.sh itself is such
#    a library, so a shared lock helper would live in exactly that shape.
# ---------------------------------------------------------------------------
make_root "$tmp/reach"
write_file "$tmp/reach/githooks/pre-commit" \
  '#!/bin/sh' \
  'if mkdir "$lock"; then exit 0; fi'
write_file "$tmp/reach/scripts/helper.sh" \
  '# shellcheck shell=sh' \
  'take() { mkdir "$1" || return 1; }'
write_file "$tmp/reach/tests/lib/support.sh" \
  '# shellcheck shell=bash' \
  'hold() { mkdir "$1" && return 0; }'
write_file "$tmp/reach/tests/notes.txt" 'if mkdir "$lock"; then :; fi'
out="$(/bin/bash "$CHECKER" "$tmp/reach" 2>&1)"
assert "hooks, libraries and nested directories are reached" 1 $?
assert_contains "the extensionless hook is named" "$out" "githooks/pre-commit:2:"
assert_contains "the shebang-less library is named" "$out" "scripts/helper.sh:2:"
assert_contains "the nested test library is named" "$out" "tests/lib/support.sh:2:"
assert_not_contains "a non-shell file is not scanned" "$out" "notes.txt"

make_root "$tmp/binreach"
write_file "$tmp/binreach/libexec/launcher" \
  '#!/bin/sh' \
  'if mkdir "$lock"; then exit 0; fi'
out="$(/bin/bash "$CHECKER" "$tmp/binreach" 2>&1)"
assert "libexec/ is reached where it exists" 1 $?
assert_contains "the libexec/ file is named" "$out" "libexec/launcher:2:"

# ---------------------------------------------------------------------------
# 8. Every offender is reported, not just the first, and the paths are
#    relative to the scanned root rather than absolute.
# ---------------------------------------------------------------------------
make_root "$tmp/many"
write_script "$tmp/many/scripts/one.sh" 'if mkdir "$lock"; then exit 0; fi'
write_script "$tmp/many/tests/two.sh" 'mkdir "$lock" || exit 1'
out="$(/bin/bash "$CHECKER" "$tmp/many" 2>&1)"
assert "multiple offenders fail" 1 $?
assert_contains "the first offender is named" "$out" "scripts/one.sh"
assert_contains "the second offender is named" "$out" "tests/two.sh"
assert_not_contains "offenders are named relative to the root" "$out" "$tmp/many/scripts"

# ---------------------------------------------------------------------------
# 9. Fail-closed. Each of these would otherwise be a scan that covered less
#    than it claims while reporting a clean tree.
# ---------------------------------------------------------------------------
make_root "$tmp/empty"
out="$(/bin/bash "$CHECKER" "$tmp/empty" 2>&1)"
assert "a zero-file enumeration fails closed" 2 $?
assert_contains "the zero-file failure says so" "$out" "no shell files"

mkdir -p "$tmp/partial/scripts"
write_script "$tmp/partial/scripts/ok.sh" 'printf fine'
out="$(/bin/bash "$CHECKER" "$tmp/partial" 2>&1)"
assert "a missing scope directory fails closed" 2 $?
assert_contains "the missing-scope failure names every missing directory" "$out" "tests githooks"

make_root "$tmp/unreadable"
write_script "$tmp/unreadable/scripts/secret.sh" 'printf fine'
chmod 000 "$tmp/unreadable/scripts/secret.sh"
if hermetic_access_denied r "$tmp/unreadable/scripts/secret.sh"; then
  out="$(/bin/bash "$CHECKER" "$tmp/unreadable" 2>&1)"
  assert "an unreadable file fails closed" 2 $?
  assert_contains "the unreadable failure names the file" "$out" "scripts/secret.sh"
else
  echo "skip: unreadable file: the running user still reads $tmp/unreadable/scripts/secret.sh under mode 000"
fi
chmod 644 "$tmp/unreadable/scripts/secret.sh"

out="$(/bin/bash "$CHECKER" "$tmp/no-such-root" 2>&1)"
assert "a missing root fails closed" 2 $?
assert_contains "the missing-root failure says so" "$out" "root not found"

make_root "$tmp/linkdir"
mkdir -p "$tmp/linkdir-target"
write_script "$tmp/linkdir-target/foreign.sh" 'if mkdir "$lock"; then exit 0; fi'
write_script "$tmp/linkdir/tests/ok.sh" 'printf fine'
ln -s "$tmp/linkdir-target" "$tmp/linkdir/scripts/vendored"
out="$(/bin/bash "$CHECKER" "$tmp/linkdir" 2>&1)"
assert "a symlinked scope subdirectory fails closed" 2 $?
assert_not_contains "the scan does not reach outside the root" "$out" "foreign.sh"

out="$(/bin/bash "$CHECKER" "$tmp/forms" "$tmp/many" 2>&1)"
assert "a second root argument fails closed" 2 $?
assert_contains "the extra-argument failure says so" "$out" "too many arguments"

out="$(/bin/bash "$CHECKER" --strict 2>&1)"
assert "an unknown option fails closed" 2 $?
assert_contains "the unknown-option failure names the option" "$out" "--strict"

# ---------------------------------------------------------------------------
# 10. A root path containing whitespace scans correctly rather than degrading
#     into a misleading empty-tree report.
# ---------------------------------------------------------------------------
make_root "$tmp/with space"
write_script "$tmp/with space/githooks/pre-commit" 'if mkdir "$lock"; then exit 0; fi'
out="$(/bin/bash "$CHECKER" "$tmp/with space" 2>&1)"
assert "a root containing whitespace still scans" 1 $?
assert_contains "the whitespace-root run names the real offender" "$out" "githooks/pre-commit"

# ---------------------------------------------------------------------------
# 11. --help and -h both work and record the escape hatch.
# ---------------------------------------------------------------------------
out="$(/bin/bash "$CHECKER" --help 2>&1)"
assert "--help exits clean" 0 $?
assert_contains "--help records the annotation" "$out" "# not-a-lock: <reason>"
assert_contains "--help names the replacement primitive" "$out" "pw_lock_acquire"
/bin/bash "$CHECKER" -h >/dev/null 2>&1
assert "-h is accepted too" 0 $?

# ---------------------------------------------------------------------------
# 11b. State that has to survive a newline. The scanner reads a line at a time,
#      and three things it is inside of do not end where a line does: an `if`
#      whose condition sits on its own line, a parameter expansion carrying a
#      quote across the break, and a command continued with a backslash.
# ---------------------------------------------------------------------------
make_root "$tmp/newline"
write_script "$tmp/newline/scripts/ifalone.sh" \
  'if' \
  '  mkdir "$lock" 2>/dev/null' \
  'then' \
  '  exit 0' \
  'fi'
write_script "$tmp/newline/scripts/whilealone.sh" \
  'while' \
  '  mkdir "$lock" 2>/dev/null' \
  'do' \
  '  break' \
  'done'
write_script "$tmp/newline/scripts/openpe.sh" \
  'msg=${greeting:-"hello' \
  'world"}' \
  'mkdir "$lock" && exit 0'
write_script "$tmp/newline/scripts/contchain.sh" \
  'mkdir "$lock" \' \
  '  && exit 0'
write_script "$tmp/newline/scripts/contoperand.sh" \
  'mkdir \' \
  '  "$lock" || exit 1'
out11b="$(/bin/bash "$CHECKER" "$tmp/newline" 2>&1)"
assert "state carried across a newline does not hide a lock" 1 $?
assert_contains "an if condition on its own line is still a condition" "$out11b" "scripts/ifalone.sh:4:"
assert_contains "a while condition on its own line is still a condition" "$out11b" "scripts/whilealone.sh:4:"
assert_contains "an open parameter expansion does not turn the next line into a string" "$out11b" "scripts/openpe.sh:5:"
assert_contains "a continued command keeps the && on its next line" "$out11b" "scripts/contchain.sh:3:"
assert_contains "a continued command keeps its operands and their ||" "$out11b" "scripts/contoperand.sh:3:"
write_script "$tmp/newline/scripts/dqinpe.sh" \
  "x=\${y:-\$'a\\'b'}" \
  'mkdir "$lock" && exit 0'
write_script "$tmp/newline/scripts/splitword.sh" 'mk\' 'dir "$lock" && exit 0'
write_script "$tmp/newline/scripts/envsplit.sh" "env -S 'mkdir \$lock' && exit 0"
write_script "$tmp/newline/scripts/envsassign.sh" "env -S 'FOO=1' mkdir \"\$lock\" && exit 0"
write_script "$tmp/newline/scripts/envsopt.sh" "env -S '-i' mkdir \"\$lock\" && exit 0"
write_script "$tmp/newline/scripts/envsoptarg.sh" "env -S '-C /tmp' mkdir \"\$lock\" && exit 0"
write_script "$tmp/newline/scripts/envsoptlast.sh" "env -S '-C' /tmp mkdir \"\$lock\" && exit 0"
write_script "$tmp/newline/scripts/envsargv0.sh" "env -S '--argv0 x' mkdir \"\$lock\" && exit 0"
write_script "$tmp/newline/scripts/subinpe.sh" 'x=${y:-$(mkdir "$lock" && echo held)}'
write_script "$tmp/newline/scripts/spacedredir.sh" '{ mkdir "$lock"; } > /dev/null && exit 0'
write_script "$tmp/newline/scripts/eofcont.sh" 'mkdir "$lock" && \'
write_script "$tmp/newline/scripts/clobberredir.sh" '{ mkdir "$lock"; } >| /dev/null && exit 0'
write_script "$tmp/newline/scripts/ampredir.sh" '{ mkdir "$lock"; } &> /dev/null && exit 0'
write_script "$tmp/newline/scripts/hdredir.sh" '{ mkdir "$lock"; } <<- EOF && exit 0' '	EOF'
out11bb="$(/bin/bash "$CHECKER" "$tmp/newline" 2>&1)"
assert_contains "a dollar-quote inside an expansion does not open a string" "$out11bb" "scripts/dqinpe.sh:4:"
assert_contains "a command substitution inside an expansion is still code" "$out11bb" "scripts/subinpe.sh:3:"
assert_contains "a command word split by a continuation is still the command" "$out11bb" "scripts/splitword.sh:3:"
assert_contains "env -S runs the command its string names" "$out11bb" "scripts/envsplit.sh:3:"
assert_contains "an env -S string of assignments leaves the next word the command" "$out11bb" "scripts/envsassign.sh:3:"
assert_contains "so does one of options" "$out11bb" "scripts/envsopt.sh:3:"
assert_contains "and one whose option takes an argument" "$out11bb" "scripts/envsoptarg.sh:3:"
assert_contains "and one whose last option takes the next word" "$out11bb" "scripts/envsoptlast.sh:3:"
assert_contains "and one naming argv0" "$out11bb" "scripts/envsargv0.sh:3:"
assert_contains "a spaced redirection on a group does not hide the operator" "$out11bb" "scripts/spacedredir.sh:3:"
assert_contains "a continuation left open at end of file is still read" "$out11bb" "scripts/eofcont.sh:3:"
assert_contains "a clobber redirection on a group does not hide the operator" "$out11bb" "scripts/clobberredir.sh:3:"
assert_contains "nor does an &> redirection" "$out11bb" "scripts/ampredir.sh:3:"
assert_contains "nor does a heredoc on the group" "$out11bb" "scripts/hdredir.sh:3:"
# A quoted string spanning lines is one word: its second line is not a command
# position, whatever it starts with.
make_root "$tmp/qspan"
write_script "$tmp/qspan/scripts/q.sh" "msg='first" "mkdir' && exit 0"
write_script "$tmp/qspan/scripts/dq.sh" 'msg="first' 'mkdir" && exit 0'
out11bq="$(/bin/bash "$CHECKER" "$tmp/qspan" 2>&1)"
assert "a string spanning lines is not read as a command" 0 $?
assert_not_contains "a single-quoted span is text" "$out11bq" "scripts/q.sh"
assert_not_contains "a double-quoted span is text" "$out11bq" "scripts/dq.sh"
# A case pattern spelled like a keyword opens no condition, alternation included.
make_root "$tmp/casekw"
write_script "$tmp/casekw/scripts/alt.sh" \
  'case $x in' \
  '  while|until)' \
  '    mkdir "$d"' \
  '    ;;' \
  'esac'
out11bc="$(/bin/bash "$CHECKER" "$tmp/casekw" 2>&1)"
assert "a keyword-spelled case alternation opens no condition" 0 $?
assert_not_contains "the mkdir under it is not read as a condition" "$out11bc" "scripts/alt.sh"
# Control: the same continuation carrying a -p onto the next line is the error
# check it looks like, and the open expansion is not a command at all.
make_root "$tmp/newlineok"
write_script "$tmp/newlineok/scripts/contp.sh" \
  'mkdir \' \
  '  -p "$d" || exit 1'
write_script "$tmp/newlineok/scripts/pe.sh" \
  'msg=${greeting:-"mkdir' \
  'x"} && printf ok'
out11c="$(/bin/bash "$CHECKER" "$tmp/newlineok" 2>&1)"
assert "a -p continued onto the next line is still -p" 0 $?
assert_not_contains "the continued -p is not reported" "$out11c" "contp.sh"

# ---------------------------------------------------------------------------
# 11c. What counts as reading the status. `rc=$?` on the line below is one
#      spelling; the same capture after a semicolon, with a comment after it,
#      as a test that never assigns, or behind `export`/`readonly` all read
#      the same exit status.
# ---------------------------------------------------------------------------
make_root "$tmp/reads"
write_script "$tmp/reads/scripts/semi.sh" 'mkdir "$lock"; rc=$?'
write_script "$tmp/reads/scripts/comment.sh" \
  'mkdir "$lock"' \
  'rc=$? # did we win'
write_script "$tmp/reads/scripts/test.sh" \
  'mkdir "$lock"' \
  '[ $? -eq 0 ] || exit 1'
write_script "$tmp/reads/scripts/semitest.sh" \
  'mkdir "$lock"; if [ "$?" -ne 0 ]; then exit 1; fi'
write_script "$tmp/reads/scripts/case.sh" \
  'mkdir "$lock"' \
  'case $? in 0) : ;; *) exit 1 ;; esac'
write_script "$tmp/reads/scripts/export.sh" \
  'mkdir "$lock"' \
  'export rc=$?'
write_script "$tmp/reads/scripts/readonly.sh" \
  'mkdir "$lock"' \
  'readonly won=$?'
out11d="$(/bin/bash "$CHECKER" "$tmp/reads" 2>&1)"
assert "every spelling of a status read is a read" 1 $?
assert_contains "a capture after a semicolon is a read" "$out11d" "scripts/semi.sh:3:"
assert_contains "a capture with a trailing comment is a read" "$out11d" "scripts/comment.sh:3:"
assert_contains "a test of \$? that assigns nothing is a read" "$out11d" "scripts/test.sh:3:"
assert_contains "a test after a semicolon is a read" "$out11d" "scripts/semitest.sh:3:"
assert_contains "a case on \$? is a read" "$out11d" "scripts/case.sh:3:"
assert_contains "an exported capture is a read" "$out11d" "scripts/export.sh:3:"
assert_contains "a readonly capture is a read" "$out11d" "scripts/readonly.sh:3:"
# Control: a single-quoted '$?' is text, and a semicolon followed by a command
# that never looks at the status reads nothing.
make_root "$tmp/readsok"
write_script "$tmp/readsok/scripts/text.sh" \
  'mkdir "$dir"' \
  "printf '%s\\n' 'the status is \$?'"
write_script "$tmp/readsok/scripts/semi.sh" 'mkdir "$dir"; printf made'
out11e="$(/bin/bash "$CHECKER" "$tmp/readsok" 2>&1)"
assert "a status nobody reads is still not read" 0 $?
assert_not_contains "a quoted \$? is not a read" "$out11e" "text.sh"

# ---------------------------------------------------------------------------
# 11d. What counts as the command word. The dollar-quote form is quoting, so
#      `$'mkdir'` is mkdir, escapes included; and `env` and `sudo` run their
#      operand as the command, so what follows their options is the command
#      word.
# ---------------------------------------------------------------------------
make_root "$tmp/cmdword"
write_script "$tmp/cmdword/scripts/dollarq.sh" "\$'mkdir' \"\$lock\" && exit 0"
write_script "$tmp/cmdword/scripts/dollarqesc.sh" "\$'mk\\x64ir' \"\$lock\" && exit 0"
write_script "$tmp/cmdword/scripts/env.sh" 'env mkdir "$lock" && exit 0'
write_script "$tmp/cmdword/scripts/envopts.sh" 'env -i PATH=/bin mkdir "$lock" || exit 1'
write_script "$tmp/cmdword/scripts/sudo.sh" 'sudo mkdir "$lock" && exit 0'
write_script "$tmp/cmdword/scripts/sudoopts.sh" 'sudo -n -u root mkdir "$lock" || exit 1'
out11f="$(/bin/bash "$CHECKER" "$tmp/cmdword" 2>&1)"
assert "every spelling of the command word is the command" 1 $?
assert_contains "a dollar-quoted mkdir is mkdir" "$out11f" "scripts/dollarq.sh:3:"
assert_contains "a dollar-quoted mkdir spelled with an escape is mkdir" "$out11f" "scripts/dollarqesc.sh:3:"
assert_contains "env runs mkdir" "$out11f" "scripts/env.sh:3:"
assert_contains "env with options and assignments runs mkdir" "$out11f" "scripts/envopts.sh:3:"
assert_contains "sudo runs mkdir" "$out11f" "scripts/sudo.sh:3:"
assert_contains "sudo with an option argument runs mkdir" "$out11f" "scripts/sudoopts.sh:3:"
# Control: the same wrappers around a -p stay clean.
make_root "$tmp/cmdwordok"
write_script "$tmp/cmdwordok/scripts/envp.sh" 'env mkdir -p "$d" || exit 1'
write_script "$tmp/cmdwordok/scripts/sudop.sh" 'sudo -u root mkdir -p "$d" || exit 1'
out11g="$(/bin/bash "$CHECKER" "$tmp/cmdwordok" 2>&1)"
assert "a wrapped mkdir -p is still clean" 0 $?
assert_not_contains "no wrapped -p is reported under env" "$out11g" "scripts/envp.sh"
assert_not_contains "nor under sudo" "$out11g" "scripts/sudop.sh"

# ---------------------------------------------------------------------------
# 11e. Two reports that are wrong the other way. An array's value list is
#      data, not a command position; and a heredoc delimiter carrying an
#      escape or quote is still a delimiter, so its body is still prose.
# ---------------------------------------------------------------------------
make_root "$tmp/misreport"
write_script "$tmp/misreport/scripts/array.sh" 'tools=(mkdir "$d") && printf ok'
write_script "$tmp/misreport/scripts/localarray.sh" \
  'f() {' \
  '  local arr=(mkdir ln) || return 1' \
  '}'
write_script "$tmp/misreport/scripts/multiarray.sh" \
  'deps=(' \
  '  mkdir "$d") && printf ok'
write_script "$tmp/misreport/scripts/hdquoted.sh" \
  'cat <<"\EOF"' \
  'if mkdir "$lock"; then exit 0; fi' \
  '\EOF' \
  'printf fine'
out11h="$(/bin/bash "$CHECKER" "$tmp/misreport" 2>&1)"
assert "an array word and a heredoc body are not locks" 0 $?
assert_not_contains "a mkdir named in an array is not reported" "$out11h" "scripts/array.sh"
assert_not_contains "nor in a local array" "$out11h" "scripts/localarray.sh"
assert_not_contains "nor in an array opened on the line above" "$out11h" "scripts/multiarray.sh"
assert_not_contains "a heredoc with an escaped delimiter keeps its body prose" "$out11h" "hdquoted.sh"
# The escaped delimiter must also END where the shell ends it. Read as a
# shorter word, the body never closes and swallows the real lock below it.
make_root "$tmp/hdend"
write_script "$tmp/hdend/scripts/hdesc.sh" \
  'cat <<E\OF' \
  'prose: if mkdir "$lock"; then' \
  'EOF' \
  'mkdir "$lock" && exit 0'
out11i="$(/bin/bash "$CHECKER" "$tmp/hdend" 2>&1)"
assert "an escaped delimiter closes its heredoc" 1 $?
assert_contains "the code after the heredoc is still scanned" "$out11i" "scripts/hdesc.sh:6:"
assert_not_contains "the heredoc body is not" "$out11i" "scripts/hdesc.sh:4:"

# ---------------------------------------------------------------------------
# 12. Done-when, on the real corpus. Synthetic fixtures cannot show that the
#     scan survives the real files: every lock holder takes its locks through
#     the library now, so the tree is clean, and a planted offender must still
#     surface.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/work"
cp -R "$REPO_ROOT/scripts" "$tmp/work/" || exit 1
cp -R "$REPO_ROOT/tests" "$tmp/work/" || exit 1
cp -R "$REPO_ROOT/githooks" "$tmp/work/" || exit 1
out="$(/bin/bash "$CHECKER" "$tmp/work" 2>&1)"
assert "the real corpus is clean" 0 $?
assert_contains "and it says so" "$out" "check-lock-primitive: clean ("

write_script "$tmp/work/scripts/planted-lock.sh" \
  'if mkdir "$spec_dir/.orchestrate.lock" 2>/dev/null; then' \
  '  exit 0' \
  'fi'
out="$(/bin/bash "$CHECKER" "$tmp/work" 2>&1)"
assert "a lock planted in the real corpus turns the check red" 1 $?
assert_contains "the planted lock is named" "$out" "scripts/planted-lock.sh:3:"

# The guard must not flag the library that replaces the primitive, nor itself:
# both describe the forbidden shape at length.
assert_not_contains "the lock library is not flagged" "$out" "scripts/lock-lib.sh:"
assert_not_contains "the guard does not flag itself" "$out" "scripts/check-lock-primitive.sh:"
assert_not_contains "the guard does not flag its own tests" "$out" "tests/test-check-lock-primitive.sh:"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all check-lock-primitive tests passed"
