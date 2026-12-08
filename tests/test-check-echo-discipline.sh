#!/bin/bash
# Tests for scripts/check-echo-discipline.sh — the printf-not-echo guard.
#
# `sanitize_printable` strips control BYTES but legitimately preserves the four
# printable characters `\` `0` `3` `3`. /bin/sh on Linux is dash, whose `echo`
# expands backslash escapes, so `echo "$(sanitize_printable "$x")"` turns that
# literal text back into a live ESC and hands the terminal to whoever authored
# the input. `printf '%s\n'` does not. Any value can carry that text, sanitized
# or not, so the guard refuses every expansion inside an `echo` unless the line
# says why the value is trusted.
#
# The cases below are organised around the ways such a call site can hide (a
# comment, a heredoc, a single-quoted string, a variable holding the sanitized
# value, a continuation line) and around the ways a guard can cry wolf, which
# is how a guard earns a reputation for noise and gets switched off.
#
# The fail-closed arm is the other half: anything that would make the scan
# cover less than it claims must exit 2 rather than report a clean tree.
#
# shellcheck disable=SC2016 # every fixture body below is literal shell text
# the guard must read as written; expanding it here would defeat the fixture.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
CHECKER="$REPO_ROOT/scripts/check-echo-discipline.sh"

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

tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-check-echo-discipline.XXXXXX")" || exit 1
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

# write_script <path> <line>... — a file with the at-risk interpreter.
write_script() {
  ws_path="$1"
  shift
  write_file "$ws_path" '#!/bin/sh' 'set -u' "$@"
}

# Every fixture root needs at least one file in each scope directory or the
# zero-file fail-closed arm fires instead of the case under test. `filler`
# calls the sanitizer safely, so it also proves the clean shape stays clean in
# every one of these roots.
filler() {
  write_script "$1/tests/filler.sh" 'printf "%s\n" "$(sanitize_printable "$x")"'
  write_script "$1/githooks/filler" 'printf "%s\n" "ok"'
}

# ---------------------------------------------------------------------------
# 1. The real tree passes, and the count is asserted rather than discarded.
#    The count is the only evidence distinguishing "scanned the tree and found
#    nothing" from "scanned almost nothing and found nothing".
# ---------------------------------------------------------------------------
out="$(/bin/bash "$CHECKER" 2>&1)"
assert "the repo's own tree is echo-discipline-clean" 0 $?
assert_contains "the clean run reports a file count" "$out" "check-echo-discipline: clean ("
assert_contains "the clean run reports the skipped bash-interpreter files" "$out" "not at risk"
assert_contains "the clean run says which bash files were read for sourcing" "$out" "naming echo-safety.sh and read for sourcing"
real_count="$(printf '%s' "$out" | sed -n 's/.*clean (\([0-9]*\) files.*/\1/p')"
if [ -n "$real_count" ] && [ "$real_count" -ge 100 ]; then
  echo "ok: the scan reached the whole tree ($real_count files)"
else
  echo "FAIL: the scan covered implausibly few files (got '$real_count')" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# 2. The defect itself: echo interpolating a sanitize_printable substitution.
#    The printf spelling of the same line is the remedy and must stay clean.
# ---------------------------------------------------------------------------
make_root "$tmp/bad"
filler "$tmp/bad"
write_script "$tmp/bad/scripts/offend.sh" \
  'echo "prefix $(sanitize_printable "$x") suffix" >&2'
out="$(/bin/bash "$CHECKER" "$tmp/bad" 2>&1)"
assert "echo with a sanitize_printable substitution fails" 1 $?
assert_contains "the failure names the offending file" "$out" "scripts/offend.sh"
assert_contains "the failure carries a line number" "$out" "scripts/offend.sh:3"
assert_contains "the failure states the remedy" "$out" "printf"
assert_not_contains "the failure names it relative to the root" "$out" "$tmp/bad/scripts"

make_root "$tmp/good"
filler "$tmp/good"
write_script "$tmp/good/scripts/fine.sh" \
  'printf "%s\n" "prefix $(sanitize_printable "$x") suffix" >&2' \
  'printf >&2 "%s\n" "$(sanitize_printable "$y" "(unprintable)")"'
/bin/bash "$CHECKER" "$tmp/good" >/dev/null 2>&1
assert "the printf spelling of the same call is clean" 0 $?

# ---------------------------------------------------------------------------
# 3. An extensionless githooks/ hook is reached — the case a *.sh glob misses.
# ---------------------------------------------------------------------------
make_root "$tmp/hook"
filler "$tmp/hook"
write_script "$tmp/hook/githooks/pre-commit" \
  'echo "rejected: $(sanitize_printable "$branch")"'
out="$(/bin/bash "$CHECKER" "$tmp/hook" 2>&1)"
assert "an offending extensionless hook fails" 1 $?
assert_contains "the failure names the hook" "$out" "githooks/pre-commit"

# 3b. libexec/ is scanned where it exists (the launcher lives there).
make_root "$tmp/bin"
filler "$tmp/bin"
write_script "$tmp/bin/libexec/launcher" \
  'echo "rejected: $(sanitize_printable "$branch")"'
out="$(/bin/bash "$CHECKER" "$tmp/bin" 2>&1)"
assert "an offending libexec/ file fails" 1 $?
assert_contains "the failure names the libexec/ file" "$out" "libexec/launcher"

# ---------------------------------------------------------------------------
# 4. A shebang-less .sh library is reached — the mirror gap. The repo's own
#    sourced libraries open with a `# shellcheck shell=` line, and the shared
#    diagnostic helpers that would carry this defect live in exactly such a
#    file.
# ---------------------------------------------------------------------------
make_root "$tmp/lib"
filler "$tmp/lib"
write_file "$tmp/lib/scripts/helper.sh" \
  '# shellcheck shell=bash' \
  'warn() { echo "warn: $(sanitize_printable "$1")" >&2; }'
out="$(/bin/bash "$CHECKER" "$tmp/lib" 2>&1)"
assert "an offending shebang-less .sh library fails" 1 $?
assert_contains "the failure names the library" "$out" "scripts/helper.sh"

# ---------------------------------------------------------------------------
# 5. Prose is not code. A comment mentioning the pattern — which every file
#    that documents this rule contains, including the guard itself — must not
#    be a violation, or the guard cannot describe its own rule.
# ---------------------------------------------------------------------------
make_root "$tmp/prose"
filler "$tmp/prose"
write_script "$tmp/prose/scripts/documented.sh" \
  '# Never write echo "$(sanitize_printable "$x")" — dash re-expands it.' \
  '    # Indented prose about echo "$(sanitize_printable "$y")" is still prose.' \
  'printf "%s\n" "ok" # not echo "$(sanitize_printable "$z")", deliberately' \
  'printf "%s\n" "$(sanitize_printable "$w")"'
out="$(/bin/bash "$CHECKER" "$tmp/prose" 2>&1)"
assert "a comment mentioning the pattern is not a violation" 0 $?
assert_not_contains "the documented file is not named" "$out" "documented.sh"

# ---------------------------------------------------------------------------
# 6. A heredoc body is not code either — a usage message quoting the wrong
#    spelling would otherwise flag the very script that warns against it. And
#    a heredoc operator quoted inside a string opens no heredoc, so believing
#    otherwise would swallow every later line of the file.
# ---------------------------------------------------------------------------
make_root "$tmp/heredoc"
filler "$tmp/heredoc"
write_script "$tmp/heredoc/scripts/usage.sh" \
  "cat <<'DOC'" \
  'Wrong: echo "$(sanitize_printable "$x")"' \
  'DOC' \
  'printf "%s\n" "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/heredoc" 2>&1)"
assert "a heredoc body is not a violation" 0 $?

make_root "$tmp/heredoc-str"
filler "$tmp/heredoc-str"
write_script "$tmp/heredoc-str/scripts/quoted-op.sh" \
  'printf "%s\n" "<<DOC"' \
  'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/heredoc-str" 2>&1)"
assert "a quoted heredoc operator hides nothing after it" 1 $?
assert_contains "the offender after the quoted operator is named" "$out" "quoted-op.sh"

# ---------------------------------------------------------------------------
# 7. A single-quoted string performs no substitution, so it is a mention and
#    not a call. Flagging it would make every script that prints the wrong
#    spelling as advice go red.
# ---------------------------------------------------------------------------
make_root "$tmp/singlequote"
filler "$tmp/singlequote"
write_script "$tmp/singlequote/scripts/advice.sh" \
  'echo '"'"'never write echo "$(sanitize_printable "$x")"'"'"''
out="$(/bin/bash "$CHECKER" "$tmp/singlequote" 2>&1)"
assert "a single-quoted mention is not a call" 0 $?

# ---------------------------------------------------------------------------
# 8. Nesting does not launder the value. `echo "$(printf ... "$(sanitize ...)")"`
#    is still an echo re-expanding sanitized text; only the outermost command
#    decides whether the escapes come back to life.
# ---------------------------------------------------------------------------
make_root "$tmp/nested"
filler "$tmp/nested"
write_script "$tmp/nested/scripts/laundered.sh" \
  'echo "$(printf "%s" "$(sanitize_printable "$x")")"'
out="$(/bin/bash "$CHECKER" "$tmp/nested" 2>&1)"
assert "an inner printf does not launder an outer echo" 1 $?
assert_contains "the nested offender is named" "$out" "scripts/laundered.sh"

# ---------------------------------------------------------------------------
# 9. The value reaching echo through a variable is the same defect one alias
#    away. A guard that only reads the literal call site invites the rename.
# ---------------------------------------------------------------------------
make_root "$tmp/via-var"
filler "$tmp/via-var"
write_script "$tmp/via-var/scripts/aliased.sh" \
  'safe="$(sanitize_printable "$x" "(unprintable)")"' \
  'echo "path: $safe" >&2'
out="$(/bin/bash "$CHECKER" "$tmp/via-var" 2>&1)"
assert "a sanitized value echoed through a variable fails" 1 $?
assert_contains "the variable-indirection offender is named" "$out" "scripts/aliased.sh"
assert_contains "the failure points at the echo, not the assignment" "$out" "aliased.sh:4"

# The braced expansion is the same reference.
make_root "$tmp/via-var-braced"
filler "$tmp/via-var-braced"
write_script "$tmp/via-var-braced/scripts/braced.sh" \
  'safe=$(sanitize_printable "$x")' \
  'echo "path: ${safe}" >&2'
out="$(/bin/bash "$CHECKER" "$tmp/via-var-braced" 2>&1)"
assert "a braced expansion of the sanitized variable fails" 1 $?

# A variable that is also assigned from somewhere else is no longer evidence
# of a sanitized value, but it is still a value of unknown content in an echo.
make_root "$tmp/reassigned"
filler "$tmp/reassigned"
write_script "$tmp/reassigned/scripts/mixed.sh" \
  'msg="$(sanitize_printable "$x")"' \
  'msg="a fixed string"' \
  'echo "$msg"'
out="$(/bin/bash "$CHECKER" "$tmp/reassigned" 2>&1)"
assert "a reassigned variable in an echo is still flagged" 1 $?
assert_contains "the reassigned variable is named" "$out" "scripts/mixed.sh:5"

# ---------------------------------------------------------------------------
# 10. The spellings of `echo` that a word-anchored grep misses.
# ---------------------------------------------------------------------------
make_root "$tmp/spellings"
filler "$tmp/spellings"
write_script "$tmp/spellings/scripts/cmd.sh" 'command echo "$(sanitize_printable "$x")"'
write_script "$tmp/spellings/scripts/bltn.sh" 'builtin echo "$(sanitize_printable "$x")"'
write_script "$tmp/spellings/scripts/chained.sh" 'true && echo "$(sanitize_printable "$x")"'
write_script "$tmp/spellings/scripts/piped.sh" 'true | echo "$(sanitize_printable "$x")"'
write_script "$tmp/spellings/scripts/semi.sh" 'true; echo "$(sanitize_printable "$x")"'
write_script "$tmp/spellings/tests/branch.sh" \
  'if true; then echo "$(sanitize_printable "$x")"; else echo no; fi'
write_script "$tmp/spellings/tests/loop.sh" \
  'for f in a; do echo "$(sanitize_printable "$f")"; done'
write_script "$tmp/spellings/githooks/subshell" '( echo "$(sanitize_printable "$x")" )'
out="$(/bin/bash "$CHECKER" "$tmp/spellings" 2>&1)"
assert "every echo spelling is caught" 1 $?
for f in scripts/cmd.sh scripts/bltn.sh scripts/chained.sh scripts/piped.sh \
  scripts/semi.sh tests/branch.sh tests/loop.sh githooks/subshell; do
  assert_contains "the $f spelling is named" "$out" "$f"
done

# ---------------------------------------------------------------------------
# 11. A sanitize_printable call that never reaches an echo is not a violation.
#     The assignment form is the house pattern and is exactly what the remedy
#     produces, so flagging it would make the fix unrepresentable.
# ---------------------------------------------------------------------------
make_root "$tmp/notecho"
filler "$tmp/notecho"
write_script "$tmp/notecho/scripts/assign.sh" \
  'safe="$(sanitize_printable "$x")"' \
  'printf "%s\n" "$safe"'
write_script "$tmp/notecho/scripts/sequenced.sh" \
  'echo done; other="$(sanitize_printable "$x")"' \
  'printf "%s\n" "$other"'
write_script "$tmp/notecho/tests/compared.sh" \
  'if [ "$p" != "$(sanitize_printable "$p")" ]; then echo refused; fi'
out="$(/bin/bash "$CHECKER" "$tmp/notecho" 2>&1)"
assert "a sanitize call that reaches no echo is clean" 0 $?
assert_not_contains "the sequenced echo does not capture a later assignment" "$out" "sequenced.sh"
assert_not_contains "an echo of unrelated text is not flagged" "$out" "compared.sh"

# ---------------------------------------------------------------------------
# 12. A call split across a continuation line is the same call.
# ---------------------------------------------------------------------------
make_root "$tmp/continued"
filler "$tmp/continued"
# The trailing backslash is built from its octal code rather than written
# literally: every literal spelling of a lone backslash next to a quote trips
# SC1003, and dropping it would stop this being the continuation case at all.
bslash="$(printf '\134')"
write_script "$tmp/continued/scripts/split.sh" \
  "echo \"prefix\" $bslash" \
  '  "$(sanitize_printable "$x")" >&2'
out="$(/bin/bash "$CHECKER" "$tmp/continued" 2>&1)"
assert "a continued echo is caught" 1 $?
assert_contains "the continued offender is named" "$out" "scripts/split.sh"

# ---------------------------------------------------------------------------
# 12a. Shapes a paren-counting scan gets wrong. The case arm is the one that
#      matters most here: `a) echo ...` ends a PATTERN, and a scanner that
#      reads that `)` as a paren close parses the arm's echo as an argument and
#      silently stops checking every case arm in the tree. This repo is full of
#      them. The backtick and bare-substitution spellings, and an arithmetic
#      `<<` that must not be mistaken for a heredoc, round it out.
# ---------------------------------------------------------------------------
make_root "$tmp/shapes"
filler "$tmp/shapes"
write_script "$tmp/shapes/scripts/casearm.sh" \
  'case "$v" in' \
  '  a) echo "$(sanitize_printable "$x")" ;;' \
  '  *) printf "%s\n" ok ;;' \
  'esac'
write_script "$tmp/shapes/scripts/bare.sh" 'echo $(sanitize_printable "$x")'
write_script "$tmp/shapes/scripts/backtick.sh" 'echo "`sanitize_printable "$x"`"'
write_script "$tmp/shapes/scripts/arith.sh" \
  'n=$(( 1 << 3 ))' \
  'printf "%s\n" "$n"' \
  'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/shapes" 2>&1)"
assert "the paren- and heredoc-adjacent shapes are caught" 1 $?
assert_contains "an echo inside a case arm is caught" "$out" "scripts/casearm.sh"
assert_contains "an unquoted substitution is caught" "$out" "scripts/bare.sh"
assert_contains "a backtick substitution is caught" "$out" "scripts/backtick.sh"
assert_contains "an arithmetic << does not swallow the rest of the file" "$out" "scripts/arith.sh"

# A case statement that contains no violation must stay clean — the tracking
# above must not turn every `)` into a finding.
make_root "$tmp/shapes-ok"
filler "$tmp/shapes-ok"
write_script "$tmp/shapes-ok/scripts/casearm.sh" \
  'case "$v" in' \
  '  a) printf "%s\n" "$(sanitize_printable "$x")" ;;' \
  '  b) v=$(printf "%s" "$x") ;;' \
  'esac' \
  'printf "%s\n" done'
out="$(/bin/bash "$CHECKER" "$tmp/shapes-ok" 2>&1)"
assert "a clean case statement stays clean" 0 $?

# ---------------------------------------------------------------------------
# 12b. The interpreter is the hazard, not the directory. Only a shell whose
#      `echo` expands backslash escapes can revive the sanitizer's surviving
#      escape TEXT, and bash's does not. Flagging a bash-shebang file would be
#      a false positive that pushes churn onto a file that is already safe;
#      skipping a shebang-less library would miss the likeliest real one, since
#      a sourced file runs under whichever interpreter sourced it.
# ---------------------------------------------------------------------------
make_root "$tmp/interp"
filler "$tmp/interp"
write_file "$tmp/interp/scripts/dash-sh.sh" '#!/bin/sh' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp/scripts/env-sh.sh" '#!/usr/bin/env sh' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp/githooks/dash-hook" '#!/bin/dash' 'echo "$(sanitize_printable "$x")"'
# No shebang: a sourced library, at risk through its caller. The shellcheck
# directive names bash and must NOT be read as the interpreter — the repo's own
# echo-safety.sh carries exactly such a line and is sourced by /bin/sh scripts.
write_file "$tmp/interp/tests/lib/sourced.sh" '# shellcheck shell=bash' 'echo "$(sanitize_printable "$x")"'
# zsh and the ksh family are at risk too, and this is the easy thing to get
# wrong: their `echo` follows System V and expands escapes. Only bash's leaves
# them alone. Exempting the whole "not sh" family would be a silent hole.
write_file "$tmp/interp/githooks/zsh-hook" '#!/bin/zsh' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp/scripts/ksh.sh" '#!/bin/ksh' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp/scripts/mksh.sh" '#!/bin/mksh' 'echo "$(sanitize_printable "$x")"'
# An unrecognised shebang is scanned, not skipped: an unknown interpreter has
# to be assumed hazardous.
write_file "$tmp/interp/scripts/unknown.sh" '#!/usr/bin/env whatnot' 'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/interp" 2>&1)"
assert "the at-risk interpreters are flagged" 1 $?
assert_contains "a /bin/sh script is flagged" "$out" "scripts/dash-sh.sh"
assert_contains "an env sh script is flagged" "$out" "scripts/env-sh.sh"
assert_contains "a dash hook is flagged" "$out" "githooks/dash-hook"
assert_contains "a shebang-less sourced library is flagged" "$out" "tests/lib/sourced.sh"
assert_contains "a zsh hook is flagged, not exempted" "$out" "githooks/zsh-hook"
assert_contains "a ksh script is flagged, not exempted" "$out" "scripts/ksh.sh"
assert_contains "an mksh script is flagged, not exempted" "$out" "scripts/mksh.sh"
assert_contains "an unrecognised shebang is scanned" "$out" "scripts/unknown.sh"

make_root "$tmp/interp-safe"
filler "$tmp/interp-safe"
write_file "$tmp/interp-safe/scripts/envbash.sh" '#!/usr/bin/env bash' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp-safe/scripts/binbash.sh" '#!/bin/bash' 'echo "$(sanitize_printable "$x")"'
write_file "$tmp/interp-safe/scripts/optbash.sh" '#!/usr/bin/env -S bash -eu' 'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/interp-safe" 2>&1)"
assert "bash is not at risk and is not flagged" 0 $?
assert_not_contains "the env-bash file is not named" "$out" "envbash.sh"
assert_not_contains "the bin-bash file is not named" "$out" "binbash.sh"
assert_not_contains "the option-bearing env shebang is not named" "$out" "optbash.sh"

# A shebang is file content, so on a fork PR it is attacker-authored. Splitting
# it must not glob. `#!/usr/bin/env *` run from a directory that happens to
# contain a file named `bash` would otherwise expand to it and buy the file an
# exemption from the very check dash makes necessary. The run below is exactly
# that setup: it must still flag the file.
make_root "$tmp/interp-glob"
filler "$tmp/interp-glob"
write_file "$tmp/interp-glob/scripts/globby.sh" '#!/usr/bin/env *' 'echo "$(sanitize_printable "$x")"'
mkdir -p "$tmp/globcwd"
: >"$tmp/globcwd/bash"
out="$(cd "$tmp/globcwd" && /bin/bash "$CHECKER" "$tmp/interp-glob" 2>&1)"
assert "a globbing shebang does not buy an exemption" 1 $?
assert_contains "the globbing-shebang file is scanned and flagged" "$out" "scripts/globby.sh"

# ---------------------------------------------------------------------------
# 12c. Shapes a review pass caught the guard answering clean over. Each was
#      reproduced against the guard before it was fixed, so each is a
#      regression test rather than a hypothetical.
# ---------------------------------------------------------------------------
make_root "$tmp/missed"
filler "$tmp/missed"
# The `&` of a redirection is not a command separator. Read as one, the `2`
# becomes the command word and the echo is never seen — and this repo writes
# redirect-first echoes, so the miss was live.
write_script "$tmp/missed/scripts/redir.sh" 'echo >&2 "$(sanitize_printable "$x")"'
# A braced word holding a live substitution must be scanned, not stepped over.
write_script "$tmp/missed/scripts/brace.sh" 'echo "${x:-$(sanitize_printable "$y")}"'
# The POSIX case spelling: the opening paren of the pattern opens no subshell.
write_script "$tmp/missed/scripts/parencase.sh" \
  'case $x in' \
  '(a) echo "$(sanitize_printable "$y")" ;;' \
  'esac'
# A declaration prefix must not eat the command slot, or the assignment is
# never recorded and echoing the variable afterwards looks clean.
write_script "$tmp/missed/scripts/decl.sh" \
  'export safe=$(sanitize_printable "$x")' \
  'echo "$safe"'
write_script "$tmp/missed/tests/decl-local.sh" \
  'local safe=$(sanitize_printable "$x")' \
  'echo "$safe"'
# `(( x << 2 ))` is arithmetic, not a heredoc. Mistaking it swallows the rest.
write_script "$tmp/missed/scripts/arithcmd.sh" \
  '(( x << 2 ))' \
  'echo "$(sanitize_printable "$y")"'
out="$(/bin/bash "$CHECKER" "$tmp/missed" 2>&1)"
assert "the shapes that answered clean now fail" 1 $?
for f in scripts/redir.sh scripts/brace.sh scripts/parencase.sh scripts/decl.sh \
  tests/decl-local.sh scripts/arithcmd.sh; do
  assert_contains "$f is caught" "$out" "$f"
done

# The remedy has an unsafe spelling of its own. printf expands its FORMAT
# operand in every shell, bash included, so untrusted text there is worse than
# the echo it replaced — and a guard that prescribes printf without checking
# how it is spelled invites exactly that as the next regression.
make_root "$tmp/fmt"
filler "$tmp/fmt"
write_script "$tmp/fmt/scripts/badfmt.sh" 'printf "$(sanitize_printable "$x")\n"'
write_script "$tmp/fmt/scripts/badfmtvar.sh" \
  'safe=$(sanitize_printable "$x")' \
  'printf "prefix $safe\n"'
# `%b` is the other unsafe printf spelling: it expands escapes in the ARGUMENT,
# so it revives exactly what `%s` leaves inert.
write_script "$tmp/fmt/scripts/pctb.sh" 'printf "%b\n" "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/fmt" 2>&1)"
assert "untrusted text in the printf format operand fails" 1 $?
assert_contains "a %b conversion on sanitized output is caught" "$out" "scripts/pctb.sh"
assert_contains "the direct format-operand call is caught" "$out" "scripts/badfmt.sh"
assert_contains "the variable in the format operand is caught" "$out" "scripts/badfmtvar.sh"
assert_contains "the message names the format operand" "$out" "FORMAT operand"

# ---------------------------------------------------------------------------
# 12d. A file the scan did not finish reading as code must be a refusal, not a
#      clean report. This is the contract the guard states about coverage, and
#      it is the one an undercounting scan quietly breaks.
# ---------------------------------------------------------------------------
make_root "$tmp/openhd"
filler "$tmp/openhd"
write_file "$tmp/openhd/scripts/openheredoc.sh" '#!/bin/sh' 'cat <<DOC' 'body never terminated'
out="$(/bin/bash "$CHECKER" "$tmp/openhd" 2>&1)"
assert "a file ending inside a heredoc fails closed" 2 $?
assert_contains "the refusal names the file" "$out" "scripts/openheredoc.sh"

make_root "$tmp/partial-q"
filler "$tmp/partial-q"
write_file "$tmp/partial-q/scripts/openquote.sh" '#!/bin/sh' 'echo "never closed'
out="$(/bin/bash "$CHECKER" "$tmp/partial-q" 2>&1)"
assert "a file ending inside a string fails closed" 2 $?

# A delimiter is an ordinary word, and unusual ones are real: `<<!EOF!` ships
# in ppp on a stock system, and a charset narrow enough to reject it refuses a
# clean tree. These must scan normally.
make_root "$tmp/odd-delim"
filler "$tmp/odd-delim"
write_file "$tmp/odd-delim/scripts/bang.sh" '#!/bin/sh' 'cat <<!EOF!' 'body' '!EOF!' 'printf "%s\n" ok'
write_file "$tmp/odd-delim/scripts/colon.sh" '#!/bin/sh' 'cat <<EOF:1' 'body' 'EOF:1' 'printf "%s\n" ok'
write_file "$tmp/odd-delim/scripts/at.sh" '#!/bin/sh' 'cat <<@NOPE' 'body' '@NOPE' 'printf "%s\n" ok'
out="$(/bin/bash "$CHECKER" "$tmp/odd-delim" 2>&1)"
assert "unusual but valid heredoc delimiters scan clean" 0 $?

# A `<<` with no delimiter at all leaves the body extent unknowable.
make_root "$tmp/partial-d"
filler "$tmp/partial-d"
write_file "$tmp/partial-d/scripts/baddelim.sh" '#!/bin/sh' 'cat <<' 'body'
out="$(/bin/bash "$CHECKER" "$tmp/partial-d" 2>&1)"
assert "a heredoc with no delimiter fails closed" 2 $?
assert_contains "the delimiter refusal says the extent is unknown" "$out" "cannot parse"

# A symlink is followed only to a regular file. One pointing at a FIFO would
# otherwise block the read forever, hanging the gate instead of answering.
make_root "$tmp/fifo"
filler "$tmp/fifo"
if mkfifo "$tmp/fifo-target" 2>/dev/null; then
  ln -s "$tmp/fifo-target" "$tmp/fifo/scripts/pipe.sh"
  out="$(/bin/bash "$CHECKER" "$tmp/fifo" 2>&1)"
  assert "a symlink to a FIFO fails closed instead of hanging" 2 $?
  assert_contains "the FIFO refusal names the link" "$out" "scripts/pipe.sh"
else
  echo "ok: mkfifo unavailable, skipping the FIFO refusal case"
fi

# ---------------------------------------------------------------------------
# 12e. Shapes a second review round caught, after running the guard over four
#      hundred real system shell scripts. The clean-side cases matter most:
#      four of those four hundred were refused by a guard that should have
#      passed them, which is how a guard gets switched off.
# ---------------------------------------------------------------------------
make_root "$tmp/round2-clean"
filler "$tmp/round2-clean"
# The POSIX trim idiom nests a braced word inside a braced word. Closing on the
# first `}` re-reads the tail as code, where the stray quote flips the string
# state for the rest of the file.
write_script "$tmp/round2-clean/scripts/trim.sh" \
  'lead=${x#"${x%%[! ]*}"}' \
  'printf "%s\n" "$lead"'
# A heredoc terminator may share its line with the closer of the substitution
# that contains it.
write_file "$tmp/round2-clean/scripts/backtick.sh" '#!/bin/sh' 'V=`cat <<_EOF_' 'body' '_EOF_`' 'printf "%s\n" "$V"'
# `%%` is a literal percent; the `b` after it is text, not a conversion.
write_script "$tmp/round2-clean/scripts/pctpct.sh" \
  'safe=$(sanitize_printable "$x")' \
  'printf "%s: 100%%bytes\n" "$safe"'
# A redirection before the operands must not shift the argument index.
write_script "$tmp/round2-clean/scripts/redirok.sh" \
  'printf >&2 "%s\n" "$(sanitize_printable "$x")"' \
  'printf -- "%s\n" "$(sanitize_printable "$y")"'
# A braced expansion may span lines and hold quotes of its own; ending the
# expansion at the line end reads the inner quote as an opener and refuses the
# file as unterminated.
write_script "$tmp/round2-clean/scripts/multibrace.sh" \
  'r="${reasons#*"' \
  '$key	"}"' \
  'r="${r%%' \
  '*}"' \
  'printf "%s\n" "$r"'
out="$(/bin/bash "$CHECKER" "$tmp/round2-clean" 2>&1)"
assert "real-world shell shapes stay clean" 0 $?

make_root "$tmp/multibrace-bad"
filler "$tmp/multibrace-bad"
write_script "$tmp/multibrace-bad/scripts/after.sh" \
  'r="${reasons#*"' \
  '$key	"}"' \
  'echo "$r"'
out="$(/bin/bash "$CHECKER" "$tmp/multibrace-bad" 2>&1)"
assert "an echo after a multi-line braced expansion is still read" 1 $?
assert_contains "the echo after the multi-line expansion is named" "$out" "scripts/after.sh:5"

make_root "$tmp/round2-bad"
filler "$tmp/round2-bad"
# The same nesting must not hide an offender written between two of them.
write_script "$tmp/round2-bad/scripts/trimhide.sh" \
  'lead=${x#"${x%%[! ]*}"}' \
  'echo "w: $(sanitize_printable "$m")" >&2' \
  'trail=${y%"${y##*[! ]}"}'
# A leading redirection or `--` must not hide the format operand.
write_script "$tmp/round2-bad/scripts/redirfmt.sh" 'printf >&2 "$(sanitize_printable "$x")\n"'
write_script "$tmp/round2-bad/scripts/dashfmt.sh" 'printf -- "$(sanitize_printable "$x")\n"'
write_script "$tmp/round2-bad/scripts/redirpctb.sh" 'printf >&2 "%b\n" "$(sanitize_printable "$x")"'
# A %b conversion carrying a flag, width or precision is still %b.
write_script "$tmp/round2-bad/scripts/pctbwide.sh" 'printf "%-20b\n" "$(sanitize_printable "$x")"'
# A function whose brace abuts its parens still has a body.
write_script "$tmp/round2-bad/scripts/nospace.sh" 'foo(){ echo "$(sanitize_printable "$x")"; }'
# An option to a transparent prefix must not take the command slot.
write_script "$tmp/round2-bad/scripts/optprefix.sh" 'command -p echo "$(sanitize_printable "$x")"'
# A sanitizer under another name is the same hazard. spec-scope.sh and
# spec-assemble.sh once carried inline copies called sanitize_echo, and keying
# on one spelling reported both clean over eight live call sites.
write_script "$tmp/round2-bad/scripts/othername.sh" \
  'safe=$(sanitize_echo "$x")' \
  'echo "scope: $safe" >&2'
out="$(/bin/bash "$CHECKER" "$tmp/round2-bad" 2>&1)"
assert "the second-round misses are caught" 1 $?
for f in scripts/trimhide.sh scripts/redirfmt.sh scripts/dashfmt.sh scripts/redirpctb.sh \
  scripts/pctbwide.sh scripts/nospace.sh scripts/optprefix.sh scripts/othername.sh; do
  assert_contains "$f is caught" "$out" "$f"
done

# ---------------------------------------------------------------------------
# 13. The discipline: any expansion inside an echo, sanitized or not. The
#     sanitizer was never the defect, and a value that skipped it carries the
#     same backslash text, so tracing the sanitizer alone left most sites open.
# ---------------------------------------------------------------------------
make_root "$tmp/anyvar"
filler "$tmp/anyvar"
write_script "$tmp/anyvar/scripts/plain.sh" 'echo "branch: $branch" >&2'
write_script "$tmp/anyvar/scripts/braced.sh" 'echo ${name}'
write_script "$tmp/anyvar/scripts/positional.sh" 'echo "arg: $1"'
write_script "$tmp/anyvar/scripts/all-args.sh" 'echo "$@"'
write_script "$tmp/anyvar/scripts/star.sh" 'echo "$*"'
write_script "$tmp/anyvar/scripts/cmdsub.sh" 'echo "now: $(date)"'
write_script "$tmp/anyvar/scripts/backticks.sh" 'echo `pwd`'
write_script "$tmp/anyvar/scripts/defaulted.sh" 'echo "${x:-none}"'
write_script "$tmp/anyvar/tests/in-subst.sh" 'y=$(echo "$x" | tr a b)'
write_script "$tmp/anyvar/githooks/hook" 'echo "rejected $ref"'
# An exempt expansion clears only itself, never the rest of its line.
write_script "$tmp/anyvar/scripts/mixed-len.sh" 'echo "${#x} $x"'
write_script "$tmp/anyvar/scripts/mixed-arith.sh" 'echo "$((a)) ${b}"'
out="$(/bin/bash "$CHECKER" "$tmp/anyvar" 2>&1)"
assert "an expansion of any kind inside an echo fails" 1 $?
for f in scripts/plain.sh scripts/braced.sh scripts/positional.sh scripts/all-args.sh \
  scripts/star.sh scripts/cmdsub.sh scripts/backticks.sh scripts/defaulted.sh \
  scripts/mixed-len.sh scripts/mixed-arith.sh tests/in-subst.sh githooks/hook; do
  assert_contains "$f is caught" "$out" "$f:3"
done
assert_contains "the failure names the annotation that clears a line" "$out" "# trusted:"

# Expansions that can only produce digits or a fixed letter set cannot carry a
# backslash, and literal text never could; neither is a finding.
make_root "$tmp/numeric"
filler "$tmp/numeric"
write_script "$tmp/numeric/scripts/numbers.sh" \
  'echo "status $? args $# pid $$ bg $! flags $- len ${#x} sum $((a + 1))"' \
  'echo plain words' \
  'echo "escaped \$x is literal"' \
  "echo 'single \$x is literal'"
out="$(/bin/bash "$CHECKER" "$tmp/numeric" 2>&1)"
assert "numeric expansions and literal text in an echo are clean" 0 $?

# A redirection target names a file; it is never printed.
make_root "$tmp/redirtarget"
filler "$tmp/redirtarget"
write_script "$tmp/redirtarget/scripts/target.sh" \
  'echo "fixed text" >"$out"' \
  'echo done 2>"$err" >>"${log}"' \
  'echo $? >>"$tmp/rc"'
write_script "$tmp/redirtarget/scripts/stillbad.sh" 'echo >"$out" "$value"'
out="$(/bin/bash "$CHECKER" "$tmp/redirtarget" 2>&1)"
assert "an expansion only in a redirection target is not a finding" 1 $?
assert_not_contains "the redirect-only file is not named" "$out" "scripts/target.sh"
assert_contains "an argument after a redirection is still read" "$out" "scripts/stillbad.sh:3"

# The annotation: same line, a reason after the colon. A bare marker is not a
# reason, and an annotation on a neighbouring line covers nothing.
make_root "$tmp/trusted"
filler "$tmp/trusted"
write_script "$tmp/trusted/scripts/ok.sh" \
  'echo "files: $count" # trusted: integer from wc -l' \
  'echo "$n" >&2  #trusted:loop counter' \
  'echo $n # shellcheck disable=SC2086 # trusted: integer from wc -l'
out="$(/bin/bash "$CHECKER" "$tmp/trusted" 2>&1)"
assert "a trusted annotation with a reason clears its line" 0 $?

make_root "$tmp/trusted-bad"
filler "$tmp/trusted-bad"
write_script "$tmp/trusted-bad/scripts/noreason.sh" 'echo "$n" # trusted:'
write_script "$tmp/trusted-bad/scripts/above.sh" \
  '# trusted: the annotation must sit on the echo line itself' \
  'echo "$n"'
write_script "$tmp/trusted-bad/scripts/notsan.sh" \
  'echo "$(sanitize_printable "$x")" # trusted: sanitized output is never trusted'
write_script "$tmp/trusted-bad/scripts/other.sh" 'echo "$n" # untrusted: no'
write_script "$tmp/trusted-bad/scripts/quoted.sh" 'echo "$n # trusted: inside the string"'
write_script "$tmp/trusted-bad/scripts/url.sh" 'echo "$x" # see http://h/#trusted: x'
out="$(/bin/bash "$CHECKER" "$tmp/trusted-bad" 2>&1)"
assert "a reasonless, misplaced, or overreaching annotation clears nothing" 1 $?
assert_contains "a bare trusted marker is a finding" "$out" "scripts/noreason.sh:3"
assert_contains "the bare marker's message asks for a reason" "$out" "reason"
assert_contains "an annotation on the line above does not cover the echo" "$out" "scripts/above.sh:4"
assert_contains "sanitized output stays a finding under an annotation" "$out" "scripts/notsan.sh:3"
assert_contains "a different comment is not an annotation" "$out" "scripts/other.sh:3"
assert_contains "a marker inside a quoted string is not an annotation" "$out" "scripts/quoted.sh:3"
assert_contains "a marker inside a comment word is not an annotation" "$out" "scripts/url.sh:3"

# ---------------------------------------------------------------------------
# 13a. Guarded sourcing of the sanitizer. `.` is a POSIX special built-in, so
#      dash aborts on a missing file, but bash outside POSIX mode only warns and
#      carries on with sanitize_printable undefined. A readability test before
#      the source turns that into the script's own refusal, in every shell.
#      This rule holds for bash files too: bash is the shell it bites.
# ---------------------------------------------------------------------------
make_root "$tmp/srcbad"
filler "$tmp/srcbad"
write_script "$tmp/srcbad/scripts/bare.sh" '. "$script_dir/echo-safety.sh"'
write_file "$tmp/srcbad/scripts/bash-bare.sh" '#!/bin/bash' 'source "$here/echo-safety.sh"'
write_script "$tmp/srcbad/scripts/dirname.sh" '. "$(dirname "$0")/echo-safety.sh"'
write_script "$tmp/srcbad/scripts/or-exit.sh" '. "$d/echo-safety.sh" 2>/dev/null || exit 0'
write_script "$tmp/srcbad/scripts/wrong-path.sh" \
  '[ -r "$d/other.sh" ] || exit 2' \
  '. "$d/echo-safety.sh"'
write_script "$tmp/srcbad/scripts/after.sh" \
  '. "$d/echo-safety.sh"' \
  '[ -r "$d/echo-safety.sh" ] || exit 2'
write_script "$tmp/srcbad/scripts/via-var.sh" \
  'es="$d/echo-safety.sh"' \
  '. "$es"'
write_script "$tmp/srcbad/scripts/loop-source.sh" \
  'for lib in echo-safety.sh other.sh; do' \
  '  . "$d/$lib"' \
  'done'
write_script "$tmp/srcbad/scripts/reassigned.sh" \
  'S="$d/config.sh"' \
  '[ -r "$S" ] || exit 2' \
  '. "$S"' \
  'S="$d/echo-safety.sh"' \
  '. "$S"'
write_script "$tmp/srcbad/scripts/loopneg.sh" \
  'for dep in other.sh; do' \
  '  [ -r "$d/$dep" ] || exit 5' \
  'done' \
  'for dep in echo-safety.sh; do :; done' \
  '. "$d/echo-safety.sh"'
write_script "$tmp/srcbad/scripts/late-prior.sh" \
  'p=""' \
  'load() { . "$p"; }' \
  'p="$d/echo-safety.sh"' \
  'load'
write_script "$tmp/srcbad/scripts/late-cleared.sh" \
  'load() { . "$p"; }' \
  'p="$d/echo-safety.sh"' \
  'load' \
  'p='
write_script "$tmp/srcbad/scripts/unrelated-early.sh" \
  '[ -r "$conf" ] && . "$conf"' \
  'conf="$d/echo-safety.sh"' \
  '. "$conf"'
write_script "$tmp/srcbad/scripts/continued.sh" \
  ". \\" \
  '  "$d/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/srcbad" 2>&1)"
assert "an unguarded source of the sanitizer fails" 1 $?
assert_contains "a bare dot-source is caught" "$out" "scripts/bare.sh:3"
assert_contains "a bare source in a bash file is caught" "$out" "scripts/bash-bare.sh:2"
assert_contains "a dirname-relative bare source is caught" "$out" "scripts/dirname.sh:3"
assert_contains "an or-exit after the source guards nothing under dash" "$out" "scripts/or-exit.sh:3"
assert_contains "a readability test of another path guards nothing" "$out" "scripts/wrong-path.sh:4"
assert_contains "a readability test after the source guards nothing" "$out" "scripts/after.sh:3"
assert_contains "a bare source through a variable is caught" "$out" "scripts/via-var.sh:4"
assert_contains "a bare source through a loop variable is caught" "$out" "scripts/loop-source.sh:4"
assert_contains "a test of a variable's earlier value guards nothing" "$out" "scripts/reassigned.sh:7"
assert_contains "a loop over other names lends no test to the sanitizer" "$out" "scripts/loopneg.sh:7"
assert_contains "a source continued onto the next line is caught" "$out" "scripts/continued.sh:4"
assert_contains "a function source of a variable later set to the sanitizer is caught" "$out" "scripts/late-prior.sh:4"
assert_contains "clearing the variable after the call does not hide the source" "$out" "scripts/late-cleared.sh:3"
assert_contains "a test made before the variable held the path guards nothing" "$out" "scripts/unrelated-early.sh:5"
assert_contains "the source finding says what guards it" "$out" "readable"

# A read error while selecting the bash files is not "no match": a grep that
# fails must stop the scan, never drop the file from it.
mkdir -p "$tmp/grepfail-bin" || exit 1
printf '%s\n' '#!/bin/sh' 'exit 2' >"$tmp/grepfail-bin/grep"
chmod +x "$tmp/grepfail-bin/grep"
make_root "$tmp/grepfail"
filler "$tmp/grepfail"
write_file "$tmp/grepfail/scripts/bash-bare.sh" '#!/bin/bash' 'source "$here/echo-safety.sh"'
PATH="$tmp/grepfail-bin:$PATH" /bin/bash "$CHECKER" "$tmp/grepfail" >/dev/null 2>&1
assert "a grep read error while selecting bash files fails closed" 2 $?

make_root "$tmp/srcok"
filler "$tmp/srcok"
write_script "$tmp/srcok/scripts/if-r.sh" \
  'if [ -r "$d/echo-safety.sh" ]; then' \
  '  . "$d/echo-safety.sh"' \
  'fi'
write_script "$tmp/srcok/scripts/not-r.sh" \
  'es="$d/echo-safety.sh"' \
  'if [ ! -r "$es" ]; then' \
  '  printf "%s\n" "missing helper" >&2' \
  '  exit 2' \
  'fi' \
  '. "$es"'
write_script "$tmp/srcok/scripts/or-r.sh" \
  '[ -r "$(dirname "$0")/echo-safety.sh" ] || exit 5' \
  '. "$(dirname "$0")/echo-safety.sh"'
write_script "$tmp/srcok/scripts/loop.sh" \
  'for dep in echo-safety.sh other-lib.sh; do' \
  '  [ -r "$script_dir/$dep" ] || exit 5' \
  'done' \
  '. "$script_dir/echo-safety.sh"' \
  '. "$script_dir/other-lib.sh"'
write_file "$tmp/srcok/scripts/bash-ok.sh" '#!/bin/bash' \
  'if [ -r "${here}/echo-safety.sh" ]; then source "${here}/echo-safety.sh"; fi'
write_script "$tmp/srcok/scripts/prose.sh" \
  '# never write: . "$d/echo-safety.sh" bare' \
  "cat <<'DOC'" \
  '. "$d/echo-safety.sh"' \
  'DOC'
write_script "$tmp/srcok/scripts/other-lib.sh" '. "$d/spec-parse.sh"'
write_script "$tmp/srcok/scripts/var-source.sh" \
  'ES="$d/echo-safety.sh"' \
  '[ -r "$d/echo-safety.sh" ] || exit 2' \
  '. "$ES"'
write_script "$tmp/srcok/scripts/continued-r.sh" \
  "if [ -r \\" \
  '  "$d/echo-safety.sh" ]; then . "$d/echo-safety.sh"; fi'
out="$(/bin/bash "$CHECKER" "$tmp/srcok" 2>&1)"
assert "a source behind a readability test is clean" 0 $?

# A `-r` only guards as an operand of a test: `grep -r` names a path it never
# tests for readability. And a loop names the sanitizer only through its word
# list, not through a comment or a body on the same line.
make_root "$tmp/srcnottest"
filler "$tmp/srcnottest"
write_script "$tmp/srcnottest/scripts/grep-r.sh" \
  'grep -r "$d/echo-safety.sh" /tmp >/dev/null' \
  '. "$d/echo-safety.sh"'
write_script "$tmp/srcnottest/scripts/loop-comment.sh" \
  'for dep in other-lib.sh; do # not echo-safety.sh' \
  '  [ -r "$d/$dep" ] || exit 5' \
  'done' \
  '. "$d/echo-safety.sh"'
write_script "$tmp/srcnottest/scripts/loop-body.sh" \
  'for dep in other-lib.sh; do printf "%s\n" echo-safety.sh; [ -r "$d/$dep" ] || exit 5; done' \
  '. "$d/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/srcnottest" 2>&1)"
assert "a -r outside a test, or a loop not listing the sanitizer, guards nothing" 1 $?
assert_contains "grep -r does not guard the source" "$out" "scripts/grep-r.sh:4"
assert_contains "a loop comment does not name the sanitizer" "$out" "scripts/loop-comment.sh:6"
assert_contains "a loop body does not name the sanitizer" "$out" "scripts/loop-body.sh:4"

make_root "$tmp/srctestforms"
filler "$tmp/srctestforms"
write_script "$tmp/srctestforms/scripts/test-r.sh" \
  'test -r "$d/echo-safety.sh" || exit 5' \
  '. "$d/echo-safety.sh"'
write_file "$tmp/srctestforms/scripts/dbl.sh" '#!/bin/bash' \
  '[[ -f "$d/echo-safety.sh" && -r "$d/echo-safety.sh" ]] || exit 5' \
  '. "$d/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/srctestforms" 2>&1)"
assert "test -r and a [[ -r ]] operand still guard the source" 0 $?

# xpg_echo makes bash echo expand escapes like dash, so a bash file that turns
# it on gets the echo rules too.
make_root "$tmp/xpg"
filler "$tmp/xpg"
write_file "$tmp/xpg/scripts/xpg.sh" '#!/bin/bash' 'shopt -s xpg_echo' 'echo "$x"'
write_file "$tmp/xpg/scripts/plainbash.sh" '#!/bin/bash' 'echo "$x"'
out="$(/bin/bash "$CHECKER" "$tmp/xpg" 2>&1)"
assert "a bash file enabling xpg_echo is held to the echo rules" 1 $?
assert_contains "the xpg_echo file's echo is flagged" "$out" "scripts/xpg.sh:3"
assert_not_contains "a plain bash file stays exempt" "$out" "scripts/plainbash.sh"

# bash turns xpg_echo on through more spellings than one line-initial shopt.
# The option name goes through a variable where a spelling would otherwise
# put this file itself under the echo rules.
xo=xpg_echo
make_root "$tmp/xpgforms"
filler "$tmp/xpgforms"
write_file "$tmp/xpgforms/scripts/qs.sh" '#!/bin/bash' 'shopt -qs xpg_echo' 'echo "$x"'
write_file "$tmp/xpgforms/scripts/andand.sh" '#!/bin/bash' "true && shopt -s $xo" 'echo "$x"'
write_file "$tmp/xpgforms/scripts/then.sh" '#!/bin/bash' "if :; then shopt -s $xo; fi" 'echo "$x"'
write_file "$tmp/xpgforms/scripts/builtin.sh" '#!/bin/bash' "builtin shopt -s extglob $xo" 'echo "$x"'
write_file "$tmp/xpgforms/scripts/shebang.sh" '#!/bin/bash -O xpg_echo' 'echo "$x"'
write_file "$tmp/xpgforms/scripts/quoted.sh" '#!/bin/bash' "printf '%s\n' 'shopt -s xpg_echo'" 'echo "$x"'
write_file "$tmp/xpgforms/scripts/unset.sh" '#!/bin/bash' 'shopt -u xpg_echo' 'echo "$x"'
out="$(/bin/bash "$CHECKER" "$tmp/xpgforms" 2>&1)"
assert "every spelling that enables xpg_echo is held to the echo rules" 1 $?
assert_contains "shopt -qs enables xpg_echo" "$out" "scripts/qs.sh:3"
assert_contains "a shopt after && enables xpg_echo" "$out" "scripts/andand.sh:3"
assert_contains "a shopt after then enables xpg_echo" "$out" "scripts/then.sh:3"
assert_contains "builtin shopt with two options enables xpg_echo" "$out" "scripts/builtin.sh:3"
assert_contains "a shebang -O xpg_echo enables it" "$out" "scripts/shebang.sh:2"
assert_not_contains "a quoted mention enables nothing" "$out" "scripts/quoted.sh"
assert_not_contains "shopt -u disables rather than enables" "$out" "scripts/unset.sh"

make_root "$tmp/xpgcount"
filler "$tmp/xpgcount"
write_file "$tmp/xpgcount/scripts/xpg.sh" '#!/bin/bash' 'shopt -s xpg_echo' "printf '%s\n' \"\$x\""
out="$(/bin/bash "$CHECKER" "$tmp/xpgcount" 2>&1)"
assert "a clean xpg_echo bash file passes" 0 $?
assert_contains "an xpg_echo bash file counts as scanned, not as a bash file at no risk" "$out" "plus 0 bash-interpreter files"

# A `[[` test may span lines, and its `-r` still guards; a `$(...)` inside it is
# its own command, where `grep -r` tests nothing. A `#` inside a loop word is
# not a comment.
make_root "$tmp/dblforms"
filler "$tmp/dblforms"
write_file "$tmp/dblforms/scripts/cont.sh" '#!/bin/bash' \
  "[[ -f \"\$d/echo-safety.sh\" && $bslash" \
  '   -r "$d/echo-safety.sh" ]] || exit 5' \
  '. "$d/echo-safety.sh"'
write_file "$tmp/dblforms/scripts/nl.sh" '#!/bin/bash' \
  '[[ -f "$d/echo-safety.sh" &&' \
  '   -r "$d/echo-safety.sh" ]] || exit 5' \
  '. "$d/echo-safety.sh"'
write_script "$tmp/dblforms/scripts/loophash.sh" \
  'for dep in "${pfx#./}" echo-safety.sh; do' \
  '  [ -r "$d/$dep" ] || exit 5' \
  'done' \
  '. "$d/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/dblforms" 2>&1)"
assert "a [[ test across lines and a loop word holding # still guard the source" 0 $?

make_root "$tmp/dblsub"
filler "$tmp/dblsub"
write_file "$tmp/dblsub/scripts/sub.sh" '#!/bin/bash' \
  '[[ -n "$(grep -r "$d/echo-safety.sh" /etc)" ]] || exit 5' \
  '. "$d/echo-safety.sh"'
write_file "$tmp/dblsub/scripts/arg.sh" '#!/bin/bash' \
  'printf "%s\n" [[ x; grep -r "$d/echo-safety.sh" /etc' \
  '. "$d/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/dblsub" 2>&1)"
assert "a grep -r inside a [[ substitution, or after a [[ argument, guards nothing" 1 $?
assert_contains "grep -r in a substitution inside [[ does not guard" "$out" "scripts/sub.sh:3"
assert_contains "a [[ that is only an argument opens no test" "$out" "scripts/arg.sh:3"

# ---------------------------------------------------------------------------
# 14. Every offender is reported, not just the first.
# ---------------------------------------------------------------------------
make_root "$tmp/many"
filler "$tmp/many"
write_script "$tmp/many/scripts/one.sh" 'echo "$(sanitize_printable "$x")"'
write_script "$tmp/many/tests/two.sh" 'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/many" 2>&1)"
assert "multiple offenders fail" 1 $?
assert_contains "the first offender is named" "$out" "scripts/one.sh"
assert_contains "the second offender is named" "$out" "tests/two.sh"

# Nested directories are scanned; the real tree keeps shell under tests/lib/.
make_root "$tmp/deep"
filler "$tmp/deep"
write_script "$tmp/deep/tests/lib/helper.sh" 'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/deep" 2>&1)"
assert "an offender below the top level fails" 1 $?
assert_contains "the nested offender is named with its path" "$out" "tests/lib/helper.sh"

# ---------------------------------------------------------------------------
# 15. Fail-closed. Each of these would otherwise be a scan that covered less
#     than it claims while reporting a clean tree.
# ---------------------------------------------------------------------------
make_root "$tmp/empty"
out="$(/bin/bash "$CHECKER" "$tmp/empty" 2>&1)"
assert "a zero-file enumeration fails closed" 2 $?
assert_contains "the zero-file failure says so" "$out" "no sh-interpreted shell files"

mkdir -p "$tmp/partial/scripts"
write_script "$tmp/partial/scripts/ok.sh" 'printf "%s\n" fine'
out="$(/bin/bash "$CHECKER" "$tmp/partial" 2>&1)"
assert "a missing scope directory fails closed" 2 $?
assert_contains "the missing-scope failure names every missing directory" "$out" "tests githooks"

make_root "$tmp/unreadable"
filler "$tmp/unreadable"
write_script "$tmp/unreadable/scripts/secret.sh" 'printf "%s\n" fine'
chmod 000 "$tmp/unreadable/scripts/secret.sh"
if hermetic_access_denied r "$tmp/unreadable/scripts/secret.sh"; then
  out="$(/bin/bash "$CHECKER" "$tmp/unreadable" 2>&1)"
  assert "an unreadable file fails closed" 2 $?
  assert_contains "the unreadable failure names the file" "$out" "scripts/secret.sh"
else
  echo "skip: unreadable file: the running user still reads $tmp/unreadable/scripts/secret.sh under mode 000"
fi
chmod 644 "$tmp/unreadable/scripts/secret.sh"

make_root "$tmp/linkdir"
filler "$tmp/linkdir"
mkdir -p "$tmp/linkdir-target"
write_script "$tmp/linkdir-target/foreign.sh" 'echo "$(sanitize_printable "$x")"'
ln -s "$tmp/linkdir-target" "$tmp/linkdir/scripts/vendored"
out="$(/bin/bash "$CHECKER" "$tmp/linkdir" 2>&1)"
assert "a symlinked scope subdirectory fails closed" 2 $?
assert_not_contains "the scan does not reach outside the root" "$out" "foreign.sh"

make_root "$tmp/linkbroken"
filler "$tmp/linkbroken"
ln -s "$tmp/linkbroken/scripts/absent.sh" "$tmp/linkbroken/scripts/dangling.sh"
out="$(/bin/bash "$CHECKER" "$tmp/linkbroken" 2>&1)"
assert "a dangling symlink fails closed" 2 $?
assert_contains "the dangling-symlink failure names it" "$out" "scripts/dangling.sh"

out="$(/bin/bash "$CHECKER" "$tmp/no-such-root" 2>&1)"
assert "a missing root fails closed" 2 $?
assert_contains "the missing-root failure says so" "$out" "root not found"

out="$(/bin/bash "$CHECKER" "$tmp/good" "$tmp/bad" 2>&1)"
assert "a second root argument fails closed" 2 $?
assert_contains "the extra-argument failure says so" "$out" "too many arguments"

out="$(/bin/bash "$CHECKER" --docs 2>&1)"
assert "an unknown option fails closed" 2 $?
assert_contains "the unknown-option failure names the option" "$out" "--docs"

# ---------------------------------------------------------------------------
# 16. A root path containing whitespace scans correctly rather than degrading
#     into a misleading empty-tree report.
# ---------------------------------------------------------------------------
make_root "$tmp/with space"
filler "$tmp/with space"
write_script "$tmp/with space/githooks/pre-commit" 'echo "$(sanitize_printable "$x")"'
out="$(/bin/bash "$CHECKER" "$tmp/with space" 2>&1)"
assert "a root containing whitespace still scans" 1 $?
assert_contains "the whitespace-root run names the real offender" "$out" "githooks/pre-commit"

# ---------------------------------------------------------------------------
# 17. --help and -h both work and record why the remedy is printf.
# ---------------------------------------------------------------------------
out="$(/bin/bash "$CHECKER" --help 2>&1)"
assert "--help exits clean" 0 $?
assert_contains "--help names the remedy" "$out" "printf"
assert_contains "--help explains why the sanitizer is not enough" "$out" "dash"
assert_contains "--help documents the trusted annotation" "$out" "# trusted: <reason>"
assert_contains "--help documents the guarded-source rule" "$out" "readable"
# Asserting the bare word "bash" would pass against help text that says the
# opposite, which is how this paragraph went stale once already.
assert_contains "--help names bash as the only skipped interpreter" "$out" "names bash, and nothing else"
assert_contains "--help says zsh and ksh are not skipped" "$out" "NOT skipped"
assert_contains "--help says a shebang-less file is still scanned" "$out" "NO shebang"
assert_contains "--help names the printf format operand as flagged" "$out" "FORMAT operand"
assert_contains "--help names the %b conversion as flagged" "$out" "%b"
/bin/bash "$CHECKER" -h >/dev/null 2>&1
assert "-h is accepted too" 0 $?

# ---------------------------------------------------------------------------
# 18. Done-when, on the real corpus: planting the defect in a copy of the real
#     tree turns the check red. Synthetic fixtures cannot show that the guard
#     still works against the whole real corpus, and the converted files are the
#     thing that has to stay converted.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/work"
cp -R "$REPO_ROOT/scripts" "$tmp/work/" || exit 1
cp -R "$REPO_ROOT/tests" "$tmp/work/" || exit 1
cp -R "$REPO_ROOT/githooks" "$tmp/work/" || exit 1
/bin/bash "$CHECKER" "$tmp/work" >/dev/null 2>&1
assert "the copied real tree is clean" 0 $?

# One scan for every plant: each full-tree scan is the expensive part.
write_script "$tmp/work/scripts/planted-offender.sh" \
  'echo "planted: $(sanitize_printable "$x")"'
write_script "$tmp/work/scripts/planted-echo.sh" 'echo "planted: $value"'
write_script "$tmp/work/scripts/planted-source.sh" '. "$script_dir/echo-safety.sh"'
out="$(/bin/bash "$CHECKER" "$tmp/work" 2>&1)"
assert "planting the defect, a plain-variable echo and a bare source in the real tree turns the check red" 1 $?
assert_contains "the red run names the planted file" "$out" "scripts/planted-offender.sh"
assert_contains "the red run names the planted echo" "$out" "scripts/planted-echo.sh:3"
assert_contains "the red run names the planted source" "$out" "scripts/planted-source.sh:3"
rm -f "$tmp/work/scripts/planted-offender.sh" "$tmp/work/scripts/planted-echo.sh" \
  "$tmp/work/scripts/planted-source.sh"

# Reverting one converted script to its echo spelling must also go red — this
# is what stops the converted call sites from silently regressing.
victim="$tmp/work/scripts/spec-status.sh"
if [ ! -f "$victim" ]; then
  echo "FAIL: expected a converted script at scripts/spec-status.sh" >&2
  failures=$((failures + 1))
else
  printf '%s\n' 'echo "reverted: $(sanitize_printable "$x")"' >>"$victim"
  out="$(/bin/bash "$CHECKER" "$tmp/work" 2>&1)"
  assert "reverting a converted script turns the check red" 1 $?
  assert_contains "the red run names the reverted script" "$out" "scripts/spec-status.sh"
  cp "$REPO_ROOT/scripts/spec-status.sh" "$victim"
fi

# ---------------------------------------------------------------------------
# 19. The CDPATH regression convention that scripts/check-cdpath.sh --help
#     prescribes, applied to this guard: it derives its own root through a `cd`
#     substitution, so it gets the CDPATH=. test.
#
#     The decoy is a complete, clean scope tree placed FIRST in CDPATH, and the
#     tree under test holds an offender. A guard whose root derivation survives
#     CDPATH scans the tree under test and goes red naming the offender; one
#     that resolves through the decoy scans the wrong tree and reports clean.
# ---------------------------------------------------------------------------
make_root "$tmp/decoy"
filler "$tmp/decoy"
write_script "$tmp/decoy/scripts/innocuous.sh" 'printf "%s\n" decoy'
write_script "$tmp/work/scripts/planted-offender.sh" \
  'echo "planted: $(sanitize_printable "$x")"'
out="$(cd "$tmp/work" && CDPATH="$tmp/decoy:." /bin/bash scripts/check-echo-discipline.sh 2>&1)"
assert "under CDPATH the guard resolves its own root correctly" 1 $?
assert_contains "it scanned the real tree, not the decoy" "$out" "scripts/planted-offender.sh"
assert_not_contains "it did not scan the decoy" "$out" "innocuous.sh"

# ---------------------------------------------------------------------------
# 20. The guard is wired into the `check` aggregate, so a red run is reachable
#     from `mise run check` rather than only by direct invocation.
# ---------------------------------------------------------------------------
if grep -q '^\[tasks\."check:echo-discipline"\]' "$REPO_ROOT/mise.toml"; then
  echo "ok: check:echo-discipline is defined as a mise task"
else
  echo "FAIL: mise.toml defines no check:echo-discipline task" >&2
  failures=$((failures + 1))
fi
if grep -q '"check:echo-discipline",' "$REPO_ROOT/mise.toml"; then
  echo "ok: check:echo-discipline is wired into the check aggregate"
else
  echo "FAIL: check:echo-discipline is not in the check aggregate's depends list" >&2
  failures=$((failures + 1))
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all check-echo-discipline tests passed"
