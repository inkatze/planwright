#!/bin/bash
# Tests for the venture commit-time secret screen (inception Task 2; REQ-A1.9).
#
# The screen is what the scaffolded pre-commit hook calls, so it has to work on
# a machine with no gitleaks: `PLANWRIGHT_SECRET_SCREEN_TOOL=none` pins the
# built-in pattern path by default, and the gitleaks arm runs against stubs or
# the real binary where installed. gitleaks is a preference, not a dependency.
#
# The load-bearing property beyond "it finds things" is that it never prints
# what it found: a hook that echoes the secret it caught has moved the secret
# from the diff into the terminal scrollback and the CI log.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
# The --staged fixtures run git in scratch repositories. Under a git hook these
# selectors are inherited and would point that git at the caller's repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCREEN="$REPO_ROOT/scripts/inception-secret-screen.sh"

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
      echo "FAIL: $1 (expected to find '$2' in output)" >&2
      printf '%s\n' "$3" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      echo "FAIL: $1 (did not expect '$2' in output)" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}

if [ ! -x "$SCREEN" ]; then
  echo "FAIL: screen missing or not executable at $SCREEN" >&2
  exit 1
fi

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

export PLANWRIGHT_SECRET_SCREEN_TOOL=none

# A bundle-shaped file with nothing sensitive in it.
cat >"$tmp/clean.md" <<'EOF'
# Northwind Signals — Brief

The ops leads file once. The integration token lives in the operator keychain
and is never committed; see the wiring notes for how to point the adapter at it.
EOF
out="$("$SCREEN" "$tmp/clean.md" 2>&1)"
rc=$?
assert_eq "clean file: exit 0" "0" "$rc"

# Every seeded credential is assembled at run time from split literals, so this
# file carries no complete credential shape for a scanner to trip over — the
# repo's own `scan:secrets` reads it too, and a fixture that fails the guard it
# was written to exercise is a poor fixture.
mk() { printf '%s\n' "$2" >"$tmp/$1.md"; }
mk aws "aws_key = AKIA""IOSFODNN7EXAMPLE"
mk github "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz"
mk slack "hook = xoxb-""1234567890-abcdefghijklmno"
mk pem "-----BEGIN RSA PRIVATE KEY""-----"
mk pgp "-----BEGIN PGP PRIVATE KEY BLOCK""-----"
mk ssh2 "---- BEGIN SSH2 ENCRYPTED PRIVATE KEY"" ----"
mk putty "PuTTY-User-Key""-File-2: ssh-rsa"
mk generic "api_key = ""s3cr3tVALUE0123456789abcdefXYZ"

for case in aws github slack pem pgp ssh2 putty generic; do
  out="$("$SCREEN" "$tmp/$case.md" 2>&1)"
  rc=$?
  assert_eq "$case: exit 1" "1" "$rc"
  assert_contains "$case: names the file" "$case.md" "$out"
  assert_contains "$case: names a line number" "$case.md:1" "$out"
done

# Redaction: the matched text never reaches the output.
out="$("$SCREEN" "$tmp/aws.md" 2>&1)"
assert_not_contains "aws: the matched value is redacted" "IOSFODNN7EXAMPLE" "$out"
out="$("$SCREEN" "$tmp/generic.md" 2>&1)"
assert_not_contains "generic: the matched value is redacted" "s3cr3tVALUE" "$out"

# The assignment keyword matches in any case: an environment-style name is the
# common spelling.
mk upper "API_KEY=""s3cr3tVALUE0123456789abcdefXYZ"
mk mixed "Password: ""s3cr3tVALUE0123456789abcdefXYZ"
mk utoken "TOKEN=""s3cr3tVALUE0123456789abcdefXYZ"
mk usecret "Secret: ""s3cr3tVALUE0123456789abcdefXYZ"
mk upasswd "PASSWD=""s3cr3tVALUE0123456789abcdefXYZ"
for case in upper mixed utoken usecret upasswd; do
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$tmp/$case.md" 2>&1)"
  rc=$?
  assert_eq "$case-case assignment: exit 1" "1" "$rc"
  assert_contains "$case-case assignment: names the rule" "$case.md:1: opaque-assignment" "$out"
done
# Only the assignment keyword is case-blind: a provider prefix stays case-exact.
mk uprefix "see GHP_""0123456789abcdefghijklmnopqrstuvwxyz"
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$tmp/uprefix.md" 2>&1)"
rc=$?
assert_eq "uppercase provider prefix: exit 0" "0" "$rc"

# A key type of several words, or with a digit in it, is a private-key header
# too.
mk pemwords "-----BEGIN ENCRYPTED RSA PRIVATE KEY""-----"
mk pemdigit "-----BEGIN SM2 PRIVATE KEY""-----"
for case in pemwords pemdigit; do
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$tmp/$case.md" 2>&1)"
  rc=$?
  assert_eq "$case: exit 1" "1" "$rc"
  assert_contains "$case: names the rule" "$case.md:1: private-key-block" "$out"
done

# Echo discipline (doctrine/security-posture.md): a file NAME is repo-controlled
# input, so an escape sequence in one must not reach the terminal raw and drive
# it. The finding is still reported; only the bytes are neutralized.
esc="$(printf '\033')"
mkdir -p "$tmp/esc"
cp "$tmp/pem.md" "$tmp/esc/lea${esc}[31mk.md"
out="$("$SCREEN" "$tmp/esc" 2>&1)"
rc=$?
assert_eq "hostile filename: still reported" "1" "$rc"
assert_not_contains "hostile filename: the escape byte is stripped" "$esc" "$out"
assert_contains "hostile filename: the printable part survives" "31mk.md" "$out"

# A directory argument screens the files under it.
mkdir -p "$tmp/tree/sub"
cp "$tmp/clean.md" "$tmp/tree/ok.md"
out="$("$SCREEN" "$tmp/tree" 2>&1)"
rc=$?
assert_eq "clean directory: exit 0" "0" "$rc"
cp "$tmp/aws.md" "$tmp/tree/sub/leak.md"
out="$("$SCREEN" "$tmp/tree" 2>&1)"
rc=$?
assert_eq "directory with a leak: exit 1" "1" "$rc"
assert_contains "directory: names the offending file" "leak.md" "$out"

# --staged screens the index, not the working tree: the whole point in a hook.
repo="$tmp/repo"
mkdir -p "$repo"
(
  cd "$repo" || exit 1
  git init -q .
  git config user.email fixture@example.invalid
  git config user.name Fixture
  git config commit.gpgsign false
  cp "$tmp/clean.md" brief.md
  git add brief.md
  git commit --no-verify -qm init
) >/dev/null 2>&1 || exit 1

(cd "$repo" && cp "$tmp/aws.md" brief.md)
out="$(cd "$repo" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "unstaged leak: exit 0 (the index is clean)" "0" "$rc"

(cd "$repo" && git add brief.md)
out="$(cd "$repo" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "staged leak: exit 1" "1" "$rc"
assert_contains "staged leak: names the file" "brief.md" "$out"
assert_not_contains "staged leak: the matched value is redacted" "IOSFODNN7EXAMPLE" "$out"

# --staged outside a work tree is an environment error, not a silent pass.
out="$(cd "$tmp" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "--staged outside a work tree: exit 2" "2" "$rc"

# Awkward staged PATHS, in a repo of their own: the cases below turn on the
# screen finding nothing in the file it was pointed at, so a leak left staged by
# an earlier case would mask the very thing being asserted.
awk_repo="$tmp/paths"
mkdir -p "$awk_repo"
(
  cd "$awk_repo" || exit 1
  git init -q .
  git config user.email fixture@example.invalid
  git config user.name Fixture
  git config commit.gpgsign false
  cp "$tmp/clean.md" brief.md
  git add brief.md
  git commit --no-verify -qm init
) >/dev/null 2>&1 || exit 1

# `core.quotePath` defaults on, so a non-ASCII name arrives from `--name-only`
# as a C-quoted string; reading the blob under that literal spelling finds
# nothing, and a screen that treats "could not read it" as "nothing in it"
# reports a credential-bearing file clean.
(cd "$awk_repo" && cp "$tmp/aws.md" "café.md" && git add "café.md") >/dev/null 2>&1
out="$(cd "$awk_repo" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "staged non-ASCII filename: still exit 1" "1" "$rc"
assert_contains "staged non-ASCII filename: names the file" "café.md" "$out"
assert_not_contains "staged non-ASCII filename: the value is redacted" "IOSFODNN7EXAMPLE" "$out"
(cd "$awk_repo" && git rm -q --cached -- "café.md" >/dev/null 2>&1 && rm -f "café.md")

# A newline in a staged path is the other end of the same problem: the name
# survives quoting but not the line-oriented read that follows it, and POSIX sh
# cannot split on NUL. Splitting is not merely lossy — name the pieces after
# other staged files and each piece resolves, so the crafted path is screened
# zero times while the walk still reports clean. The screen must refuse the run
# (exit 2), not flag a leak and not pass.
nl_name="$(printf 'two\nlines.md')"
(cd "$awk_repo" && cp "$tmp/aws.md" "$nl_name" && git add -- "$nl_name") >/dev/null 2>&1
out="$(cd "$awk_repo" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "staged newline-bearing path: refuses the run" "2" "$rc"
assert_contains "staged newline-bearing path: says why" "contains a newline" "$out"
assert_not_contains "staged newline-bearing path: the value is redacted" "IOSFODNN7EXAMPLE" "$out"
(cd "$awk_repo" && git rm -q --cached -- "$nl_name" >/dev/null 2>&1 && rm -f "$nl_name")

# The split-and-hide case explicitly: the crafted path is named so its pieces
# collide with two other staged files, which is what makes every piece resolve
# and the payload itself get read zero times.
(
  cd "$awk_repo" || exit 1
  printf 'nothing here\n' >a
  printf 'nothing here\n' >b.md
  cp "$tmp/aws.md" "$(printf 'a\nb.md')"
  git add -A
) >/dev/null 2>&1
out="$(cd "$awk_repo" && "$SCREEN" --staged 2>&1)"
rc=$?
assert_eq "staged path crafted to split into siblings: not reported clean" "2" "$rc"
assert_not_contains "staged path crafted to split into siblings: value redacted" "IOSFODNN7EXAMPLE" "$out"
(
  cd "$awk_repo" || exit 1
  git rm -q --cached -- a b.md "$(printf 'a\nb.md')" >/dev/null 2>&1
  rm -f a b.md "$(printf 'a\nb.md')"
) >/dev/null 2>&1

# grep decides on its own what counts as binary, and a file it classifies that
# way is skipped entirely rather than merely matched differently. A venture repo
# picks such files up routinely (a UTF-16 note, an exported keystore), so the
# screen must read them as text instead of stepping over them.
printf 'PNG\r\n\032\n\000\000api_key = %s\000\000\377\376' "Abcdefghij0123456789KLMNOP" >"$tmp/blob.bin"
out="$("$SCREEN" "$tmp/blob.bin" 2>&1)"
rc=$?
assert_eq "binary-classified file: still screened" "1" "$rc"
assert_not_contains "binary-classified file: the value is redacted" "Abcdefghij0123456789KLMNOP" "$out"

# The gitleaks arm is the PREFERRED path, so it gets exercised wherever the
# tool is present rather than left to the fallback's coverage. Skipped cleanly
# where it is not: a venture host without gitleaks is the supported case, not a
# broken one.
if command -v gitleaks >/dev/null 2>&1; then
  # A key block, not one of the token fixtures above: gitleaks ships an
  # allowlist for documentation placeholders, so the canonical AWS example key
  # is deliberately NOT a leak to it. Asserting on a shape it does flag is what
  # makes these assertions about our invocation rather than about its ruleset.
  # Split literals again, for the same reason as the fixtures above.
  pk_begin="-----BEGIN RSA PRIVATE KEY""-----"
  pk_end="-----END RSA PRIVATE KEY""-----"
  # Named pk_body, not keybody: gitleaks generic-api-key rule fires on a
  # high-entropy value assigned to a key-shaped name, and this file is inside
  # the repo it is scanning.
  pk_body="MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKq"
  printf -- '%s\n%s\n%s\n' "$pk_begin" "$pk_body" "$pk_end" >"$tmp/key.pem"

  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/clean.md" 2>&1)"
  rc=$?
  assert_eq "gitleaks arm: clean file exits 0" "0" "$rc"

  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/key.pem" 2>&1)"
  rc=$?
  assert_eq "gitleaks arm: a leak exits 1" "1" "$rc"
  assert_not_contains "gitleaks arm: the matched value is redacted" "$pk_body" "$out"

  # A temp name whose random extension opens like an archive's, which
  # gitleaks would otherwise skip unread.
  for ext in 7zw3kN gzQ1ab zipK2c; do
    cp "$tmp/key.pem" "$tmp/inception-venture.$ext"
    PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/inception-venture.$ext" >/dev/null 2>&1
    assert_eq "gitleaks arm: a leak behind an archive-like name .$ext exits 1" "1" "$?"
  done

  # A rule keyed on the name alone still sees the name behind the plain copy.
  printf 'nothing secret in the text\n' >"$tmp/bundle.p12"
  PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/bundle.p12" >/dev/null 2>&1
  assert_eq "gitleaks arm: a name-only rule still flags a .p12 file" "1" "$?"

  cp "$tmp/key.pem" "$tmp/unreadable-key.pem"
  chmod 000 "$tmp/unreadable-key.pem"
  if [ -r "$tmp/unreadable-key.pem" ]; then
    echo "ok: gitleaks unreadable-file case skipped (the mode did not take effect here)"
  else
    out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/unreadable-key.pem" 2>&1)"
    rc=$?
    assert_eq "gitleaks arm: an unreadable file refuses rather than reporting clean" "2" "$rc"
    assert_contains "gitleaks arm: the refusal says it could not read the path" "cannot read a requested path" "$out"
  fi
  chmod 644 "$tmp/unreadable-key.pem"

  # Each path reports its own result. A shared status would make every clean
  # path after the first hit re-print the previous path's captured output, so
  # one leak across two arguments would read as two.
  mkdir -p "$tmp/leaky" "$tmp/tidy"
  cp "$tmp/key.pem" "$tmp/leaky/k.pem"
  cp "$tmp/clean.md" "$tmp/tidy/ok.md"
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/leaky" "$tmp/tidy" 2>&1)"
  rc=$?
  assert_eq "gitleaks arm: a leak in one of two paths exits 1" "1" "$rc"
  assert_eq "gitleaks arm: the clean path reports nothing of its own" "1" \
    "$(printf '%s\n' "$out" | grep -c 'leaks found')"

  (cd "$repo" && cp "$tmp/key.pem" key.pem && git add key.pem) >/dev/null 2>&1
  out="$(cd "$repo" && PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
  rc=$?
  assert_eq "gitleaks arm: a staged leak exits 1" "1" "$rc"
  assert_not_contains "gitleaks arm: the staged value is redacted" "$pk_body" "$out"
else
  echo "ok: gitleaks arm: gitleaks absent, preferred-path checks skipped"
fi

# The pre-8.19 subcommand spelling, against a stub rather than an old binary
# nobody has installed. `detect --source` is two words, and the path loop runs
# under IFS=<newline>, so passing it as one string reaches gitleaks as an
# unknown subcommand — whose non-zero exit the loop then reads as a leak. The
# arm would report a leak on every path while scanning none of them.
stub="$tmp/stub"
mkdir -p "$stub"
cat >"$stub/gitleaks" <<'STUB'
#!/bin/sh
# `gitleaks git --help` is the probe for the 8.19+ spelling; fail it so the
# caller falls back to `detect --source`.
[ "$1" = git ] && exit 1
case $1 in
  detect | protect) ;;
  *)
    echo "gitleaks: unknown command \"$1\"" >&2
    exit 1
    ;;
esac
# The screen's self-check canary is the one file this stub flags.
case "$*" in *planwright-canary*) exit 1 ;; esac
exit 0
STUB
chmod 755 "$stub/gitleaks"

out="$(PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/tree" 2>&1)"
rc=$?
assert_not_contains "legacy gitleaks: the subcommand reaches it split" "unknown command" "$out"
assert_eq "legacy gitleaks: a clean scan is not reported as a leak" "0" "$rc"

# A path whose NAME carries a newline. The --staged reader refuses these outright
# because it cannot read them unambiguously; the directory walk can, because the
# names go to the screen as arguments rather than as lines of text. The failure
# this pins is the silent one: the walk used to split such a name into pieces
# that resolve to nothing, screen the file zero times, and exit 0 over an
# unexamined credential.
nl_dir="$tmp/newline-name"
mkdir -p "$nl_dir"
nl_file="$nl_dir/$(printf 'we\nird').txt"
printf '%s\n' "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz" >"$nl_file"

out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$nl_dir" 2>&1)"
rc=$?
assert_eq "newline-named file: the walk finds it rather than reporting clean" "1" "$rc"
assert_contains "newline-named file: the rule is named" "github-token" "$out"
assert_not_contains "newline-named file: the value is still redacted" \
  "0123456789abcdefghijklmnopqrstuvwxyz" "$out"

# The same name handed over directly, which is how the walk re-enters the screen.
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" -- "$nl_file" 2>&1)"
rc=$?
assert_eq "newline-named file: named as an argument, it is screened" "1" "$rc"

# The walk's aggregate verdict still has to be right in both directions: one hit
# among clean siblings reports once, and a tree with nothing in it stays 0.
mixed="$tmp/mixed-tree"
mkdir -p "$mixed"
printf '%s\n' "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz" >"$mixed/hit.md"
printf 'nothing to see here\n' >"$mixed/clean.md"
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$mixed" 2>&1)"
rc=$?
assert_eq "mixed tree: exit 1" "1" "$rc"
assert_contains "mixed tree: the hit is named" "hit.md:1" "$out"
assert_eq "mixed tree: the summary is printed once, not once per batch" "1" \
  "$(printf '%s\n' "$out" | grep -c 'candidate secrets found')"

allclean="$tmp/clean-tree"
mkdir -p "$allclean"
printf 'nothing to see here\n' >"$allclean/clean.md"
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$allclean" 2>&1)"
rc=$?
assert_eq "clean tree: exit 0" "0" "$rc"

# The walk re-enters this script per file, and it must not need the executable
# bit to do it: a venture host copies the plugin tree around, and a lost +x
# would take directory screening with it rather than degrading it.
noexec="$tmp/noexec"
mkdir -p "$noexec/bin" "$noexec/tree"
cp "$SCREEN" "$noexec/bin/" || exit 1
cp "$REPO_ROOT/scripts/echo-safety.sh" "$noexec/bin/" || exit 1
chmod -x "$noexec/bin/$(basename "$SCREEN")"
printf '%s\n' "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz" >"$noexec/tree/hit.md"
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none sh "$noexec/bin/$(basename "$SCREEN")" "$noexec/tree" 2>&1)"
rc=$?
assert_eq "non-executable copy: the walk still screens the tree" "1" "$rc"
assert_contains "non-executable copy: the hit is still reported" "hit.md:1" "$out"
assert_not_contains "non-executable copy: no permission error leaks out" "Permission denied" "$out"

# A file the screen cannot READ is not a file it may call clean. Silencing
# grep's stderr and dropping its exit status made an unreadable file
# indistinguishable from an empty one, so a credential behind a mode nobody can
# read passed the walk. "Could not screen" is its own verdict and outranks both
# clean and found.
unread="$tmp/unreadable"
mkdir -p "$unread"
printf '%s\n' "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz" >"$unread/secret.md"
chmod 000 "$unread/secret.md"
if [ -r "$unread/secret.md" ]; then
  # Running as root (or on a filesystem ignoring the mode) defeats the setup.
  echo "ok: unreadable-file case skipped (the mode did not take effect here)"
  chmod 644 "$unread/secret.md"
else
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$unread" 2>&1)"
  rc=$?
  assert_eq "unreadable file: refuses rather than reporting clean" "2" "$rc"
  assert_contains "unreadable file: says it could not read it" "could not be screened" "$out"
  chmod 644 "$unread/secret.md"
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$unread" 2>&1)"
  rc=$?
  assert_eq "same file readable: found, as a control" "1" "$rc"
fi

# gitleaks spends exit 1 on both "leaks found" and "could not run", so the
# screen asks for a distinct leaks code and treats anything else as a failure
# to screen. Reporting a broken config as a credential sends an operator hunting
# for something that is not there — and the scaffolded hook words the two
# differently, so the distinction has to survive this far.
glstub="$tmp/glexit"
mkdir -p "$glstub"
write_gl() {
  cat >"$glstub/gitleaks" <<GLSTUB
#!/bin/sh
for a in "\$@"; do
  [ "\$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
# The screen's self-check canary is flagged unless the case says otherwise.
case "\$*" in *planwright-canary*) ${2:-exit 7} ;; esac
$1
GLSTUB
  chmod 755 "$glstub/gitleaks"
}
gltree="$tmp/gltree"
mkdir -p "$gltree"
printf 'nothing to see here\n' >"$gltree/a.md"

write_gl 'echo "FTL failed to load config" >&2; exit 1'
out="$(PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" 2>&1)"
rc=$?
assert_eq "gitleaks cannot run: environment error, not a finding" "2" "$rc"
assert_not_contains "gitleaks cannot run: does not claim a credential" "flagged" "$out"

write_gl 'echo "leak found (redacted)"; exit 7'
PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" >/dev/null 2>&1
rc=$?
assert_eq "gitleaks found a leak: reported as a finding" "1" "$rc"

write_gl 'exit 0'
PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" >/dev/null 2>&1
rc=$?
assert_eq "gitleaks clean: exit 0" "0" "$rc"

# An older gitleaks without --exit-code cannot make the distinction at all. The
# screen must say so rather than quietly pretending it did.
cat >"$glstub/gitleaks" <<'GLOLD'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --redact  redact secrets from logs"; exit 0; }
done
echo "FTL failed to load config" >&2
exit 1
GLOLD
chmod 755 "$glstub/gitleaks"
out="$(PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" 2>&1)"
rc=$?
assert_eq "gitleaks without --exit-code: still blocks" "1" "$rc"
assert_contains "gitleaks without --exit-code: names the ambiguity" "no --exit-code" "$out"

# A gitleaks on PATH that cannot run at all, not even --help (a version
# manager's shim refusing an untrusted config under another HOME, say), is not
# an older build without --exit-code: its failures are no verdict on anything.
cat >"$glstub/gitleaks" <<'GLDEAD'
#!/bin/sh
echo "shim ERROR: config files are not trusted" >&2
exit 1
GLDEAD
chmod 755 "$glstub/gitleaks"
out="$(PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" 2>&1)"
rc=$?
assert_eq "gitleaks that cannot run: environment error, not a finding" "2" "$rc"
assert_not_contains "gitleaks that cannot run: not mistaken for one without --exit-code" "no --exit-code" "$out"
assert_contains "gitleaks that cannot run: says so" "gitleaks could not run" "$out"
out="$(PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=auto "$SCREEN" "$gltree" 2>&1)"
rc=$?
assert_eq "gitleaks that cannot run, auto: environment error, not a finding" "2" "$rc"

# A subdirectory the walk cannot descend into. find skips it and exits non-zero
# without ever running a child for those paths, so nothing lands in the status
# file and an untraversed tree looks exactly like a clean one. The `|| printf`
# wrapper means a child that FINDS something still leaves find at 0, so a
# non-zero find status is a traversal failure and nothing else.
locked="$tmp/locked-subdir"
mkdir -p "$locked/tree/nope"
printf '%s\n' "token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz" >"$locked/tree/nope/secret.md"
chmod 000 "$locked/tree/nope"
if [ -r "$locked/tree/nope" ]; then
  echo "ok: unreadable-subdirectory case skipped (the mode did not take effect here)"
  chmod 755 "$locked/tree/nope"
else
  out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$locked/tree" 2>&1)"
  rc=$?
  assert_eq "unwalkable subdirectory: refuses rather than reporting clean" "2" "$rc"
  assert_contains "unwalkable subdirectory: says the walk was incomplete" "could not walk all of" "$out"
  chmod 755 "$locked/tree/nope"
  PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$locked/tree" >/dev/null 2>&1
  rc=$?
  assert_eq "same subdirectory readable: found, as a control" "1" "$rc"
fi

# A venture's own gitleaks config must not decide what the screen looks for:
# every gitleaks run names planwright's config. The stub records its argv, so
# this holds on hosts without gitleaks too.
cfgstub="$tmp/cfgstub"
mkdir -p "$cfgstub"
cat >"$cfgstub/gitleaks" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/gl-args.log"
case "\$*" in *planwright-canary*) exit 1 ;; esac
exit 0
EOF
chmod +x "$cfgstub/gitleaks"
: >"$tmp/gl-args.log"
PATH="$cfgstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/clean.md" >/dev/null 2>&1
(cd "$repo" && PATH="$cfgstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged) >/dev/null 2>&1
scans=$(grep -e '--no-banner' "$tmp/gl-args.log" | grep -c -v planwright-canary)
named=$(grep -e '--no-banner' "$tmp/gl-args.log" | grep -c -F -e "--config $REPO_ROOT/config/inception-gitleaks.toml")
# A clean file is scanned twice (its plain-name copy, then under its own name),
# and the staged run twice: the staged scan, then the staged files' copies,
# since this stub writes no report to vouch for any name it read.
assert_eq "gitleaks config: every scan ran" "4" "$scans"
scans=$(grep -c -e '--no-banner' "$tmp/gl-args.log")
assert_eq "gitleaks config: every scan names planwright's config" "$scans" "$named"

# An install whose config is gone refuses rather than letting gitleaks fall
# back to a repository's own rules. The stub passes everything, so only the
# refusal can make this exit 2.
noconf="$tmp/noconf/scripts"
mkdir -p "$noconf"
cp "$SCREEN" "$REPO_ROOT/scripts/echo-safety.sh" "$noconf/"
out="$(PATH="$cfgstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks /bin/sh "$noconf/inception-secret-screen.sh" "$tmp/clean.md" 2>&1)"
rc=$?
assert_eq "gitleaks config: a missing planwright config refuses (exit 2)" "2" "$rc"
assert_contains "gitleaks config: the refusal names the missing config" "gitleaks config is missing" "$out"

if command -v gitleaks >/dev/null 2>&1; then
  # The real thing: a repo-local config with no rules would pass any key.
  cfgrepo="$tmp/cfg-repo"
  git init -q "$cfgrepo"
  printf 'title = "no rules"\n' >"$cfgrepo/.gitleaks.toml"
  cp "$tmp/key.pem" "$cfgrepo/key.pem"
  (cd "$cfgrepo" && git add .gitleaks.toml key.pem)
  (cd "$cfgrepo" && PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged) >/dev/null 2>&1
  rc=$?
  assert_eq "gitleaks config: a venture's rule-free .gitleaks.toml does not wave a key through" "1" "$rc"
fi

# A gitleaks that flags nothing, not even the self-check canary, is screening
# with no rules (an older build ignoring the config's [extend], say): refuse.
write_gl 'exit 0' 'exit 0'
out="$(PATH="$glstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$gltree" 2>&1)"
rc=$?
assert_eq "gitleaks with no rules: the canary refuses the screen (exit 2)" "2" "$rc"
assert_contains "gitleaks with no rules: says it is screening with no rules" "no rules" "$out"

# A gitleaks older than 8.19 has only `detect`, which scans a path as a git
# repository unless told --no-git, and then finds nothing. The stub models
# that: without --no-git it reports clean; with it, the canary and the leak
# file are found.
oldgl="$tmp/oldgl"
mkdir -p "$oldgl"
cat >"$oldgl/gitleaks" <<'OLDGL'
#!/bin/sh
[ "$1" = git ] && exit 1
case "$*" in *--help*) echo "  --exit-code int  exit code when leaks have been encountered"; exit 0 ;; esac
[ "$1" = detect ] || exit 1
case "$*" in *--no-git*) ;; *) echo "no leaks found"; exit 0 ;; esac
case "$*" in *planwright-canary*) exit 7 ;; esac
for a in "$@"; do
  [ -f "$a" ] && grep -q 'pretend leak' "$a" && exit 7
done
exit 0
OLDGL
chmod 755 "$oldgl/gitleaks"
printf 'nothing to see here\n' >"$tmp/old-clean.md"
printf 'pretend leak\n' >"$tmp/old-leak.md"
PATH="$oldgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/old-clean.md" >/dev/null 2>&1
rc=$?
assert_eq "gitleaks before 8.19: a clean file passes the self-check and the scan" "0" "$rc"
PATH="$oldgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/old-leak.md" >/dev/null 2>&1
rc=$?
assert_eq "gitleaks before 8.19: a leak is found, not missed" "1" "$rc"

# Every gitleaks start pays a fixed startup cost whatever it scans, so the
# screen folds its self-check canary and the plain-name copies into one run and
# reads the verdicts apart from that run's report. The stub models a current
# gitleaks: it flags the canary, a .p12 name, and any file holding the words
# `pretend leak`, reads nothing in a file named like an archive, and writes the
# report the screen reads. FASTGL_MODE bends the run to prove the fold is only
# ever trusted when it exits with the leak code and its own report names the
# canary.
fastgl="$tmp/fastgl"
mkdir -p "$fastgl"
cat >"$fastgl/gitleaks" <<'FASTGL'
#!/bin/sh
printf '%s\n' "$*" >>"$FASTGL_LOG"
case "$*" in *--help*) echo "  --exit-code int  exit code when leaks have been encountered"; exit 0 ;; esac
report=
prev=
for a in "$@"; do
  [ "$prev" = --report-path ] && report=$a
  prev=$a
done
case $1 in
  git) exit 0 ;;
  dir) src=$2 ;;
  *) exit 1 ;;
esac
mode=${FASTGL_MODE:-normal}
[ "$mode" = noreport ] && report=
sep='
'
[ "$mode" = compact ] && sep=' '
hits=0
body=
if [ -d "$src" ]; then find "$src" -type f; else printf '%s\n' "$src"; fi >"$FASTGL_LOG.files"
while IFS= read -r f; do
  case $f in
    *planwright-canary.pem)
      [ "$mode" = nocanary ] && continue
      ;;
    *.p12) ;;
    *.7z* | *.gz* | *.zip*) continue ;;
    *) grep -q 'pretend leak' "$f" || continue ;;
  esac
  hits=$((hits + 1))
  body="$body {$sep  \"RuleID\": \"stub\",$sep  \"File\": \"$f\",$sep  \"SymlinkFile\": \"\"$sep },$sep"
done <"$FASTGL_LOG.files"
if [ "$mode" = symlink ] && [ -n "$report" ]; then
  printf '[%s%s]\n' "$sep" "$body" >"$report.real"
  ln -s "$report.real" "$report"
elif [ -n "$report" ]; then
  printf '[%s%s]\n' "$sep" "$body" >"$report"
fi
[ "$mode" = errcode ] && [ -n "$report" ] && exit 1
[ "$hits" -eq 0 ] && exit 0
echo "leaks found: $hits"
exit 7
FASTGL
chmod 755 "$fastgl/gitleaks"
export FASTGL_LOG="$tmp/fastgl.log"
# fast_run <mode> <args...> — run the screen against the stub; sets out, rc, starts.
fast_run() {
  fr_mode=$1
  shift
  : >"$FASTGL_LOG"
  out="$(PATH="$fastgl:$PATH" FASTGL_MODE=$fr_mode PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@" 2>&1)"
  rc=$?
  starts=$(wc -l <"$FASTGL_LOG" | tr -d ' ')
}
printf 'nothing to see here\n' >"$tmp/fast-clean.md"
printf 'nothing here either\n' >"$tmp/fast-clean2.md"
printf 'pretend leak\n' >"$tmp/fast-leak.md"
printf 'nothing secret in the text\n' >"$tmp/fast-bundle.p12"
mkdir -p "$tmp/fast-tidy"
printf 'nothing to see here\n' >"$tmp/fast-tidy/ok.md"

fast_run normal "$tmp/fast-clean.md"
assert_eq "folded run: a clean file exits 0" "0" "$rc"
assert_eq "folded run: a clean file costs two gitleaks starts" "2" "$starts"
assert_eq "folded run: every start names planwright's config" "$starts" \
  "$(grep -c -F -e "--config $REPO_ROOT/config/inception-gitleaks.toml" "$FASTGL_LOG")"
assert_eq "folded run: the file is still scanned under its own name" "1" \
  "$(grep -c -F -e "/named/fast-clean.md " "$FASTGL_LOG")"

fast_run normal "$tmp/fast-leak.md"
assert_eq "folded run: a leak exits 1" "1" "$rc"
assert_eq "folded run: a leak is reported once, without the canary's own hit" "leaks found: 1" \
  "$(printf '%s\n' "$out" | grep 'leaks found')"
assert_not_contains "folded run: the fold's leak code turns --exit-code on for the scans after it" \
  "no --exit-code" "$out"

fast_run normal "$tmp/fast-bundle.p12"
assert_eq "folded run: a name-only rule still flags the file under its own name" "1" "$rc"

fast_run normal "$tmp/fast-clean.md" "$tmp/fast-clean2.md"
assert_eq "folded run: two clean files exit 0" "0" "$rc"
assert_eq "folded run: two clean files cost one fold and one start each" "3" "$starts"

fast_run normal "$tmp/fast-clean.md" "$tmp/fast-leak.md"
assert_eq "folded run: a leak in the second of two files exits 1" "1" "$rc"
fast_run normal "$tmp/fast-leak.md" "$tmp/fast-clean.md"
assert_eq "folded run: a leak in the first of two files exits 1" "1" "$rc"
assert_eq "folded run: one leak across two files reads as one" "1" \
  "$(printf '%s\n' "$out" | grep -c 'leaks found')"
# Only the plain-name copy can read a file named like an archive, so a hit in
# that copy has to stop the fold vouching for it.
printf 'pretend leak\n' >"$tmp/fast-leak.zipK2c"
fast_run normal "$tmp/fast-clean.md" "$tmp/fast-leak.zipK2c"
assert_eq "folded run: a leak behind an archive-like name beside a clean file exits 1" "1" "$rc"

fast_run normal "$tmp/fast-clean.md" "$tmp/fast-tidy"
assert_eq "folded run: a clean file beside a clean directory exits 0" "0" "$rc"
assert_eq "folded run: a directory argument leaves the fold vouching for the file beside it" "3" "$starts"
fast_run normal "$tmp/fast-leak.md" "$tmp/fast-tidy"
assert_eq "folded run: a leaking file beside a clean directory exits 1" "1" "$rc"

fast_run normal "$tmp/missing-entirely.md"
assert_eq "folded run: a path that does not exist is not reported clean" "2" "$rc"
assert_contains "folded run: the refusal names the missing path" "no such file or directory" "$out"
fast_run normal "$tmp/fast-leak.md" "$tmp/missing-entirely.md"
assert_eq "folded run: a missing path after a leak still refuses" "2" "$rc"
assert_contains "folded run: the leak before the missing path is still reported" "leaks found: 1" "$out"

(cd "$repo" && git rm -q --cached key.pem) >/dev/null 2>&1
: >"$FASTGL_LOG"
(cd "$repo" && PATH="$fastgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged) >/dev/null 2>&1
rc=$?
assert_eq "folded run: a clean staged scan exits 0" "0" "$rc"
# The fold, the staged scan, the probe for the names it skips and, since this
# stub's probe reports no name, a run over every staged file's copy.
assert_eq "folded run: a staged scan costs four gitleaks starts" "4" \
  "$(wc -l <"$FASTGL_LOG" | tr -d ' ')"

# The fold is trusted only when its report names the canary. Anything else
# falls back to the separate self-check, which then decides as it always did.
fast_run nocanary "$tmp/fast-clean.md"
assert_eq "fold without the canary: a clean file is refused, not passed" "2" "$rc"
assert_contains "fold without the canary: says it is screening with no rules" "no rules" "$out"
fast_run nocanary "$tmp/fast-leak.md"
assert_eq "fold without the canary: a leak is refused, not reported on" "2" "$rc"

for fr_m in compact noreport errcode symlink; do
  fast_run "$fr_m" "$tmp/fast-clean.md"
  assert_eq "fold the screen cannot trust ($fr_m): a clean file still exits 0" "0" "$rc"
  assert_eq "fold the screen cannot trust ($fr_m): the separate self-check ran" "1" \
    "$(grep -c -e 'planwright-canary\.pem ' "$FASTGL_LOG")"
  fast_run "$fr_m" "$tmp/fast-leak.md"
  assert_eq "fold the screen cannot trust ($fr_m): a leak still exits 1" "1" "$rc"
  fast_run "$fr_m" "$tmp/fast-bundle.p12"
  assert_eq "fold the screen cannot trust ($fr_m): a name-only hit still exits 1" "1" "$rc"
done

# The fold's directory and canary are made before gitleaks starts. A host that
# cannot make them has screened nothing, and the hook's reader needs the screen
# to say so itself: mkdir's own complaint, when there is one, names no guard.
# The stub fails the fold's mkdir, or leaves a directory where the canary goes.
badmk="$tmp/badmk"
mkdir -p "$badmk"
real_mkdir="$(command -v mkdir)"
cat >"$badmk/mkdir" <<BADMK
#!/bin/sh
case "\${BADMK_MODE:-}:\$*" in
  nodir:*planwright-canary-scan) exit 1 ;;
  nocanary:*planwright-canary-scan) exec "$real_mkdir" -p "\$1/planwright-canary.pem" ;;
  noselfcheck:*planwright-canary-scan) "$real_mkdir" -p "\${1%/*}/planwright-canary.pem" ;;
esac
exec "$real_mkdir" "\$@"
BADMK
chmod 755 "$badmk/mkdir"
for bm in nodir nocanary; do
  : >"$FASTGL_LOG"
  out="$(PATH="$badmk:$fastgl:$PATH" BADMK_MODE=$bm PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/fast-clean.md" 2>&1)"
  rc=$?
  assert_eq "fold setup fails ($bm): the screen refuses (exit 2)" "2" "$rc"
  assert_contains "fold setup fails ($bm): the refusal is the screen's own line" \
    "inception-secret-screen: could not set up" "$out"
  assert_eq "fold setup fails ($bm): gitleaks is never started" "0" \
    "$(wc -l <"$FASTGL_LOG" | tr -d ' ')"
done
# The separate self-check writes a canary of its own when the fold is not
# trusted. Here a directory sits where that one goes.
: >"$FASTGL_LOG"
out="$(PATH="$badmk:$fastgl:$PATH" BADMK_MODE=noselfcheck FASTGL_MODE=errcode PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/fast-clean.md" 2>&1)"
rc=$?
assert_eq "self-check setup fails: the screen refuses (exit 2)" "2" "$rc"
assert_contains "self-check setup fails: the refusal is the screen's own line" \
  "inception-secret-screen: could not set up the scratch files for the gitleaks self-check" "$out"
assert_eq "self-check setup fails: gitleaks never starts on the blocked canary" "0" \
  "$(grep -c -e 'planwright-canary\.pem ' "$FASTGL_LOG")"
assert_eq "self-check setup fails: no file was scanned" "0" \
  "$(grep -c -F -e "/named/fast-clean.md " -e "/screened.txt " "$FASTGL_LOG")"

if command -v gitleaks >/dev/null 2>&1; then
  # The real binary behind two wrappers: one only counts starts, the other also
  # refuses any run that asks for a report, which is what a gitleaks the fold
  # cannot use looks like. The fixtures checked through both must read the same
  # there, so the fold can be shown to change the cost and not their verdicts.
  real_gl="$(command -v gitleaks)"
  wrapgl="$tmp/wrapgl"
  slowgl="$tmp/slowgl"
  mkdir -p "$wrapgl" "$slowgl"
  cat >"$wrapgl/gitleaks" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/wrapgl.log"
exec "$real_gl" "\$@"
EOF
  cat >"$slowgl/gitleaks" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/slowgl.log"
case " \$* " in *" --report-path "*) exit 1 ;; esac
exec "$real_gl" "\$@"
EOF
  chmod 755 "$wrapgl/gitleaks" "$slowgl/gitleaks"

  : >"$tmp/wrapgl.log"
  PATH="$wrapgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/clean.md" >/dev/null 2>&1
  assert_eq "real gitleaks: a clean file exits 0 through the fold" "0" "$?"
  assert_eq "real gitleaks: a clean file costs two starts, so the fold read its report" "2" \
    "$(wc -l <"$tmp/wrapgl.log" | tr -d ' ')"

  out="$(PATH="$wrapgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$tmp/clean.md" "$tmp/key.pem" 2>&1)"
  assert_eq "real gitleaks: a leak in the second of two files exits 1" "1" "$?"
  assert_eq "real gitleaks: the leak is counted without the canary's own hit" "1" \
    "$(printf '%s\n' "$out" | grep -c 'leaks found: 1')"
  assert_not_contains "real gitleaks: the folded value is redacted" "$pk_body" "$out"

  # One fixture per class of verdict the gitleaks arm gives: clean, a content
  # hit, a name-only hit, a rule that needs both the name and the content (the
  # Kubernetes secret rule keyed on .yaml, which the plain-name copy alone
  # reads clean), a directory, and mixes of those.
  printf 'apiVersion: v1\nkind: Secret\ndata:\n  blob: %s\n' "UGxhbndyaWdodEZpeHR1cmU5""OTg3NjU0MzIxMDEyMzQ1" >"$tmp/k8s-secret.yaml"
  printf 'kind: Secret notes, nothing else\n' >"$tmp/plain.yaml"
  : >"$tmp/empty.md"
  # fold_expect <name> <want> <paths...>: the verdict through the fold.
  # both_expect: the same, and through the separate runs as well.
  fold_expect() {
    fe_name=$1
    fe_want=$2
    shift 2
    PATH="$wrapgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@" >/dev/null 2>&1
    assert_eq "fold: $fe_name" "$fe_want" "$?"
  }
  both_expect() {
    fold_expect "$@"
    be_name=$1
    be_want=$2
    shift 2
    PATH="$slowgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@" >/dev/null 2>&1
    assert_eq "separate runs: $be_name" "$be_want" "$?"
  }
  : >"$tmp/slowgl.log"
  both_expect "clean files and a clean directory pass" 0 "$tmp/clean.md" "$tmp/empty.md" "$tmp/plain.yaml" "$tmp/tidy"
  both_expect "a key block is found" 1 "$tmp/key.pem"
  both_expect "a rule keyed on name and content is found" 1 "$tmp/k8s-secret.yaml"
  assert_eq "separate runs: the refused fold fell back to the probes" "3" \
    "$(grep -c -e '^git --help' "$tmp/slowgl.log")"
  both_expect "a missing path refuses" 2 "$tmp/clean.md" "$tmp/missing-entirely.md"
  fold_expect "a key then a clean file is found" 1 "$tmp/key.pem" "$tmp/clean.md"
  fold_expect "a clean file then a name-only hit is found" 1 "$tmp/clean.md" "$tmp/bundle.p12"
  fold_expect "a clean file beside a leaking directory is found" 1 "$tmp/clean.md" "$tmp/leaky"
  chmod 000 "$tmp/unreadable-key.pem"
  if [ -r "$tmp/unreadable-key.pem" ]; then
    echo "ok: fold unreadable-file case skipped (the mode did not take effect here)"
  else
    fold_expect "an unreadable file after a clean one refuses" 2 "$tmp/clean.md" "$tmp/unreadable-key.pem"
  fi
  chmod 644 "$tmp/unreadable-key.pem"

  # A file holding the canary's own text is still that file's leak.
  cp "$tmp/key.pem" "$tmp/planwright-canary.pem"
  fold_expect "a file named like the canary is still found" 1 "$tmp/planwright-canary.pem"

  (cd "$repo" && cp "$tmp/key.pem" key.pem && git add key.pem) >/dev/null 2>&1
  (cd "$repo" && PATH="$wrapgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged) >/dev/null 2>&1
  assert_eq "real gitleaks: a staged leak still exits 1 after the folded self-check" "1" "$?"
  (cd "$repo" && git rm -q --cached key.pem) >/dev/null 2>&1
  : >"$tmp/wrapgl.log"
  (cd "$repo" && PATH="$wrapgl:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged) >/dev/null 2>&1
  assert_eq "real gitleaks: a clean staged scan exits 0" "0" "$?"
  # The fold, the staged scan and the probe for the names it skips; every
  # staged name is one gitleaks reads, so no copy is screened.
  assert_eq "real gitleaks: a staged scan costs three starts" "3" \
    "$(wc -l <"$tmp/wrapgl.log" | tr -d ' ')"
else
  echo "ok: fold against real gitleaks skipped (gitleaks absent)"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-inception-secret-screen: $failures assertion(s) failed" >&2
  exit 1
fi
echo "test-inception-secret-screen: all assertions passed"
