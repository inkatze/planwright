#!/bin/bash
# Tests for the venture secret screen's gitleaks arm on files gitleaks does not
# read. It takes a file for binary from its leading bytes (an archive, whatever
# the file is called), skips it whole and reports no leaks, so a credential
# inside an uncompressed archive has to be found by the screen itself.
#
# Most cases run against a stub that flags the screen's self-check canary and
# passes everything else, so a verdict other than clean can only be the
# screen's own, and again against the real gitleaks where the host has one.
# The staged submodule, stage-name and replace-ref cases, an unreadable file
# in a directory and the directory-batch cases also run on the built-in screen
# alone, and the scratch-cleanup cases use a stub that signals the screen
# mid-run.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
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

# A finding inside an archive is reported at a raw-byte line, which says
# nothing useful, so only the file and the rule are pinned.
assert_finding() {
  # gitleaks' rule when it read the file through a lead-in copy, the built-in
  # one when only the raw bytes were read.
  if printf '%s\n' "$3" | grep -q -E "(^|/)$2:[0-9]+: private-key(-block)? "; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected a private-key-block finding in $2)" >&2
    printf '%s\n' "$3" >&2
    failures=$((failures + 1))
  fi
}

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

stub="$tmp/stub"
mkdir -p "$stub"
cat >"$stub/gitleaks" <<'STUB'
#!/bin/sh
[ -z "${GL_LOG:-}" ] || printf '%s\n' "$*" >>"$GL_LOG"
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
exit 0
STUB
chmod 755 "$stub/gitleaks"

# Split literals, and pk_body rather than a key-shaped name, so no scanner
# reading this file sees a complete credential (see the sibling test).
pk_begin="-----BEGIN RSA PRIVATE KEY""-----"
pk_end="-----END RSA PRIVATE KEY""-----"
pk_body="MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKq"
src="$tmp/src"
mkdir -p "$src"
printf -- '%s\n%s\n%s\n' "$pk_begin" "$pk_body" "$pk_end" >"$src/key.pem"
printf 'The integration token lives in the operator keychain.\n' >"$src/clean.md"

# Archives holding the key, under a plain name and under their own.
leaky="$tmp/leaky"
mkdir -p "$leaky"
tar -cf "$leaky/k.tar" -C "$src" key.pem || exit 1
cp "$leaky/k.tar" "$leaky/notes.txt"
leaky_names="k.tar notes.txt"
if command -v zip >/dev/null 2>&1; then
  (cd "$src" && zip -q -0 "$leaky/k.zip" key.pem) || exit 1
  cp "$leaky/k.zip" "$leaky/pack.txt"
  leaky_names="$leaky_names k.zip pack.txt"
else
  echo "ok: zip absent, stored-zip fixtures skipped (the tar ones still run)"
fi

# Controls: an archive with nothing in it to find, and a text file the built-in
# rules flag (a bare key header) but gitleaks passes (it wants the whole
# block). The screen sends only files holding a NUL byte to the built-in rules,
# so both stay clean under gitleaks.
tidy="$tmp/tidy"
mkdir -p "$tidy"
tar -cf "$tidy/docs.tar" -C "$src" clean.md || exit 1
printf '%s\n' "$pk_begin" >"$tidy/header.md"
PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$tidy/header.md" >/dev/null 2>&1
assert_eq "fixture: the built-in rules alone flag the bare key header" "1" "$?"

staged_leak="$tmp/staged-leak"
git init -q "$staged_leak"
cp "$leaky/notes.txt" "$staged_leak/notes.txt"
(cd "$staged_leak" && git add notes.txt) || exit 1

staged_tidy="$tmp/staged-tidy"
git init -q "$staged_tidy"
cp "$tidy/docs.tar" "$tidy/header.md" "$staged_tidy/"
(cd "$staged_tidy" && git add docs.tar header.md) || exit 1

# The staged names reach the built-in reader as text, so a name it cannot read
# unambiguously is refused under gitleaks as it is without.
staged_nl="$tmp/staged-nl"
git init -q "$staged_nl"
nl_name="$(printf 'two\nlines.md')"
cp "$src/clean.md" "$staged_nl/$nl_name"
(cd "$staged_nl" && git add -- "$nl_name") || exit 1

# git reports an edited, renamed archive as a rename and a symlink replaced by
# an archive as a type change, so neither reaches the built-in reader unless
# it asks for them.
fixture_repo() {
  git init -q "$1" \
    && git -C "$1" config user.email fixture@example.invalid \
    && git -C "$1" config user.name Fixture \
    && git -C "$1" config commit.gpgsign false \
    && git -C "$1" config diff.renames true
}
staged_rename="$tmp/staged-rename"
fixture_repo "$staged_rename" || exit 1
cp "$tidy/docs.tar" "$staged_rename/a.tar"
(cd "$staged_rename" && git add a.tar && git commit --no-verify -qm init \
  && git mv a.tar b.tar) >/dev/null 2>&1 || exit 1
tar -cf "$staged_rename/b.tar" -C "$src" clean.md key.pem || exit 1
(cd "$staged_rename" && git add b.tar) || exit 1
case "$(cd "$staged_rename" && git diff --cached --name-status)" in
  R*) echo "ok: fixture: the edited archive stages as a rename" ;;
  *)
    echo "FAIL: fixture: the edited archive did not stage as a rename" >&2
    failures=$((failures + 1))
    ;;
esac

staged_type="$tmp/staged-type"
fixture_repo "$staged_type" || exit 1
(cd "$staged_type" && ln -s elsewhere notes.txt && git add notes.txt \
  && git commit --no-verify -qm init && rm notes.txt) >/dev/null 2>&1 || exit 1
cp "$leaky/k.tar" "$staged_type/notes.txt"
(cd "$staged_type" && git add notes.txt) || exit 1

# A submodule entry (a gitlink) records a commit id and holds no file content,
# so adding or moving one has nothing to screen. A file that takes a
# submodule's place is content again and is still read.
gitlink_sha=$(git -C "$staged_type" rev-parse HEAD) || exit 1
staged_sub_add="$tmp/staged-sub-add"
fixture_repo "$staged_sub_add" || exit 1
(cd "$staged_sub_add" && git update-index --add --cacheinfo "160000,$gitlink_sha,sm") || exit 1

staged_sub_move="$tmp/staged-sub-move"
fixture_repo "$staged_sub_move" || exit 1
(cd "$staged_sub_move" && git update-index --add --cacheinfo "160000,$gitlink_sha,sm" \
  && git commit --no-verify -qm init && git rm -q --cached sm \
  && git update-index --add --cacheinfo "160000,$gitlink_sha,sm2") >/dev/null 2>&1 || exit 1
case "$(cd "$staged_sub_move" && git diff --cached --name-status)" in
  R*) echo "ok: fixture: the moved submodule stages as a rename" ;;
  *)
    echo "FAIL: fixture: the moved submodule did not stage as a rename" >&2
    failures=$((failures + 1))
    ;;
esac

staged_sub_file="$tmp/staged-sub-file"
fixture_repo "$staged_sub_file" || exit 1
(cd "$staged_sub_file" && git update-index --add --cacheinfo "160000,$gitlink_sha,sm" \
  && git commit --no-verify -qm init && git rm -q --cached sm) >/dev/null 2>&1 || exit 1
cp "$leaky/k.tar" "$staged_sub_file/sm"
(cd "$staged_sub_file" && git add sm) || exit 1

# A text file marked -diff is a binary file to git, and gitleaks' staged scan
# reads git's diff, so it never sees the key. After a clean gitleaks pass the
# built-in reader takes the files git lists as binary, this one included.
staged_nodiff="$tmp/staged-nodiff"
fixture_repo "$staged_nodiff" || exit 1
printf '*.cfg -diff\n' >"$staged_nodiff/.gitattributes"
cp "$src/key.pem" "$staged_nodiff/deploy.cfg"
(cd "$staged_nodiff" && git add .gitattributes deploy.cfg) || exit 1

# git calls a file text when its first 8000 bytes hold no NUL, or when a diff
# attribute says so, and gitleaks skips a .pdf by name. A key in such a file
# holding a NUL is still the built-in reader's to find.
staged_late="$tmp/staged-late"
fixture_repo "$staged_late" || exit 1
{
  cat "$src/key.pem"
  head -c 9000 /dev/zero | tr '\0' 'a'
  printf '\n\0\n'
} >"$staged_late/notes.pdf"
(cd "$staged_late" && git add notes.pdf) || exit 1

staged_attr="$tmp/staged-attr"
fixture_repo "$staged_attr" || exit 1
printf '*.pdf diff\n' >"$staged_attr/.gitattributes"
{
  printf 'x\0y\n'
  cat "$src/key.pem"
} >"$staged_attr/notes.pdf"
(cd "$staged_attr" && git add .gitattributes notes.pdf) || exit 1

# The same attribute in the work tree alone, never staged: git's diff reads it
# there, so the screen must too.
staged_wtattr="$tmp/staged-wtattr"
fixture_repo "$staged_wtattr" || exit 1
printf '*.pdf diff\n' >"$staged_wtattr/.gitattributes"
cp "$staged_attr/notes.pdf" "$staged_wtattr/notes.pdf"
(cd "$staged_wtattr" && git add notes.pdf) || exit 1

# git lists staged paths from the top level while check-attr reads them
# against the current directory, so a hand run from a subdirectory must still
# find a path-anchored diff attribute.
staged_sub_attr="$tmp/staged-sub-attr"
fixture_repo "$staged_sub_attr" || exit 1
mkdir -p "$staged_sub_attr/sub"
printf '/sub/*.pdf diff\n' >"$staged_sub_attr/.gitattributes"
{
  printf 'x\0y\n'
  cat "$src/key.pem"
} >"$staged_sub_attr/sub/notes.pdf"
(cd "$staged_sub_attr" && git add .gitattributes sub/notes.pdf) || exit 1

# diff.relative makes git diff, run from a subdirectory, list only the files
# under it and name them from there.
staged_relative="$tmp/staged-relative"
fixture_repo "$staged_relative" || exit 1
git -C "$staged_relative" config diff.relative true || exit 1
mkdir -p "$staged_relative/sub"
cp "$staged_sub_attr/.gitattributes" "$staged_relative/.gitattributes"
cp "$staged_sub_attr/sub/notes.pdf" "$staged_relative/sub/notes.pdf"
cp "$leaky/k.tar" "$staged_relative/k.tar"
# Small, binary and unattributed: only the --numstat listing marks it to read.
{
  printf '\0'
  cat "$src/key.pem"
} >"$staged_relative/small.bin"
(cd "$staged_relative" && git add .gitattributes sub/notes.pdf k.tar small.bin) || exit 1

# gitleaks' staged scan sees only the paths under its working directory, so a
# run from a subdirectory must still have it read a text key at the root.
staged_rootkey="$tmp/staged-rootkey"
fixture_repo "$staged_rootkey" || exit 1
mkdir -p "$staged_rootkey/sub"
cp "$src/key.pem" "$staged_rootkey/top.txt"
printf 'plain text\n' >"$staged_rootkey/sub/a.txt"
(cd "$staged_rootkey" && git add top.txt sub/a.txt) || exit 1

# The staged scan moves to the top level, which a relative TMPDIR or git's
# own trace output on stderr must not break.
staged_reltmp="$tmp/staged-reltmp"
fixture_repo "$staged_reltmp" || exit 1
mkdir -p "$staged_reltmp/sub/scratch"
cp "$leaky/k.tar" "$staged_reltmp/k.tar"
printf 'plain text\n' >"$staged_reltmp/sub/a.txt"
(cd "$staged_reltmp" && git add k.tar sub/a.txt) || exit 1

# gitleaks reads a .gitleaksignore at the root of its scan whatever it is
# told, so one there must not silence the staged or the directory screen.
staged_ignorefile="$tmp/staged-ignorefile"
fixture_repo "$staged_ignorefile" || exit 1
cp "$src/key.pem" "$staged_ignorefile/k.txt"
printf 'k.txt:private-key:1\n' >"$staged_ignorefile/.gitleaksignore"
(cd "$staged_ignorefile" && git add k.txt .gitleaksignore) || exit 1

# One in the working directory, naming a file inside the scanned directory,
# is not at the scan's root, so only the empty ignore path keeps it out.
cwd_ignore="$tmp/cwd-ignore"
mkdir -p "$cwd_ignore/sub"
cp "$src/key.pem" "$cwd_ignore/sub/k.txt"
printf 'sub/k.txt:private-key:1\n' >"$cwd_ignore/.gitleaksignore"

# A repository must not silence its own screen with a gitleaks:allow marker.
staged_allowmark="$tmp/staged-allowmark"
fixture_repo "$staged_allowmark" || exit 1
printf -- '%s gitleaks:allow\n%s\n%s\n' "$pk_begin" "$pk_body" "$pk_end" >"$staged_allowmark/k.txt"
(cd "$staged_allowmark" && git add k.txt) || exit 1
# gitleaks takes this name for an archive and skips it, so only the scan of
# its plain-name copy can read the marked key.
allowmark_files="$tmp/allowmark-files"
mkdir -p "$allowmark_files"
cp "$staged_allowmark/k.txt" "$allowmark_files/k.zipx"

# A relative GIT_DIR names the repository from the caller's directory; read
# from anywhere else it can name an outer repository with nothing staged.
staged_nested="$tmp/staged-nested"
fixture_repo "$staged_nested" || exit 1
fixture_repo "$staged_nested/w" || exit 1
mkdir -p "$staged_nested/w/sub"
cp "$src/key.pem" "$staged_nested/w/sub/k.txt"
(cd "$staged_nested/w" && git add sub/k.txt) || exit 1

# A replace ref makes git hand out a stand-in for an object; the screen must
# read what is really staged.
staged_replace="$tmp/staged-replace"
fixture_repo "$staged_replace" || exit 1
cp "$leaky/k.tar" "$staged_replace/x.tar"
(cd "$staged_replace" && git add x.tar) || exit 1
(cd "$staged_replace" && git replace "$(git rev-parse :x.tar)" "$(git hash-object -w "$src/clean.md")") || exit 1

# `:0:x` is git's spelling of stage 0 of `x`, so a staged file named `0:x`
# must be read by its blob id, never by a `:<path>` lookup that reads `x`.
staged_stage="$tmp/staged-stage"
fixture_repo "$staged_stage" || exit 1
cp "$src/clean.md" "$staged_stage/x"
(cd "$staged_stage" && git add x && git commit --no-verify -qm init) >/dev/null 2>&1 || exit 1
cp "$leaky/k.tar" "$staged_stage/0:x"
(cd "$staged_stage" && git add -- "0:x") || exit 1

locked="$tmp/locked"
mkdir -p "$locked"
cp "$leaky/k.tar" "$locked/blob.bin"
printf 'nothing to see here\n' >"$locked/a.md"

submodule_cases() {
  # submodule_cases <label> <screen function>
  out="$(cd "$staged_sub_add" && "$2" --staged 2>&1)"
  rc=$?
  assert_eq "$1: a staged submodule passes (exit 0)" "0" "$rc"
  out="$(cd "$staged_sub_move" && "$2" --staged 2>&1)"
  rc=$?
  assert_eq "$1: a moved submodule passes (exit 0)" "0" "$rc"
  out="$(cd "$staged_sub_file" && "$2" --staged 2>&1)"
  rc=$?
  assert_eq "$1: a file holding a key in a submodule's place exits 1" "1" "$rc"
  assert_finding "$1: the finding names the former submodule path" "sm" "$out"
  out="$(cd "$staged_stage" && "$2" --staged 2>&1)"
  rc=$?
  assert_eq "$1: a staged file named like a stage spec (0:x) is read itself (exit 1)" "1" "$rc"
  assert_finding "$1: the finding names 0:x" "0:x" "$out"
  out="$(cd "$staged_replace" && "$2" --staged 2>&1)"
  rc=$?
  assert_eq "$1: a replace ref does not hide a staged key (exit 1)" "1" "$rc"
  assert_finding "$1: the replaced blob's finding names x.tar" "x.tar" "$out"
}

builtin_screen() { PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$@"; }
submodule_cases "built-in screen" builtin_screen

# Several files go through one grep first, and only a clean read of every
# file may end the screen there; a read error goes on to the per-file refusal.
chmod 000 "$locked/blob.bin"
if [ -r "$locked/blob.bin" ]; then
  echo "ok: built-in screen: unreadable-file case skipped (the mode did not take effect here)"
else
  out="$(builtin_screen "$locked" 2>&1)"
  rc=$?
  assert_eq "built-in screen: an unreadable file in a directory refuses (exit 2)" "2" "$rc"
  assert_contains "built-in screen: the refusal says the file was not read" "refusing to pass it unscreened" "$out"
fi
chmod 644 "$locked/blob.bin"

run_cases() {
  # run_cases <label> <PATH for the run>
  label=$1
  gl_path=$2
  screen() { PATH="$gl_path" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@"; }

  out="$(screen "$leaky/notes.txt" 2>&1)"
  rc=$?
  assert_eq "$label: a key in an archive named .txt exits 1" "1" "$rc"
  assert_finding "$label: the finding names the file and the rule" "notes.txt" "$out"
  assert_not_contains "$label: the matched value is redacted" "$pk_body" "$out"

  out="$(screen "$leaky" 2>&1)"
  rc=$?
  assert_eq "$label: a directory holding such archives exits 1" "1" "$rc"
  for name in $leaky_names; do
    assert_finding "$label: the directory walk names $name" "$name" "$out"
  done
  assert_not_contains "$label: the directory walk redacts the value" "$pk_body" "$out"

  out="$(cd "$staged_leak" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a staged archive holding a key exits 1" "1" "$rc"
  assert_finding "$label: the staged finding names the path" "notes.txt" "$out"
  assert_not_contains "$label: the staged value is redacted" "$pk_body" "$out"

  out="$(cd "$staged_rename" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a renamed archive given a key exits 1" "1" "$rc"
  assert_finding "$label: the rename finding names the new path" "b.tar" "$out"

  out="$(cd "$staged_type" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a symlink replaced by an archive holding a key exits 1" "1" "$rc"
  assert_finding "$label: the type-change finding names the path" "notes.txt" "$out"

  out="$(screen "$tidy" 2>&1)"
  rc=$?
  assert_eq "$label: a clean archive and gitleaks-clean text exit 0" "0" "$rc"
  out="$(screen "$tidy/header.md" 2>&1)"
  rc=$?
  assert_eq "$label: gitleaks-clean text named alone exits 0" "0" "$rc"
  out="$(screen "$tidy/docs.tar" 2>&1)"
  rc=$?
  assert_eq "$label: a clean archive named alone exits 0" "0" "$rc"
  out="$(cd "$staged_tidy" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: the same pair staged exits 0" "0" "$rc"

  out="$(cd "$staged_nl" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a staged name with a newline refuses (exit 2)" "2" "$rc"
  assert_contains "$label: the refusal names the newline" "contains a newline" "$out"

  submodule_cases "$label" screen

  out="$(cd "$staged_nodiff" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a key in a staged -diff text file exits 1" "1" "$rc"
  assert_finding "$label: the -diff finding names the path" "deploy.cfg" "$out"

  out="$(cd "$staged_late" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a key in a staged .pdf whose NUL comes after byte 8000 exits 1" "1" "$rc"
  assert_finding "$label: the late-NUL finding names the path" "notes.pdf" "$out"
  out="$(cd "$staged_attr" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a key in a staged .pdf a diff attribute makes text exits 1" "1" "$rc"
  assert_finding "$label: the diff-attribute finding names the path" "notes.pdf" "$out"
  out="$(cd "$staged_sub_attr/sub" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: run from a subdirectory, a path-anchored diff attribute still counts (exit 1)" "1" "$rc"
  assert_finding "$label: the subdirectory finding names the path" "sub/notes.pdf" "$out"
  out="$(cd "$staged_relative/sub" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: with diff.relative set, a run from a subdirectory still finds the keys (exit 1)" "1" "$rc"
  assert_finding "$label: diff.relative keeps the attributed file's path" "sub/notes.pdf" "$out"
  assert_finding "$label: diff.relative keeps the file outside the subdirectory" "k.tar" "$out"
  assert_finding "$label: diff.relative keeps a small binary file marked to read" "small.bin" "$out"
  out="$(cd "$staged_reltmp/sub" && TMPDIR=scratch screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: with a relative TMPDIR, a run from a subdirectory still screens (exit 1)" "1" "$rc"
  assert_finding "$label: the relative-TMPDIR finding names the path" "k.tar" "$out"
  out="$(cd "$staged_reltmp/sub" && GIT_TRACE=1 screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: with GIT_TRACE set, a run from a subdirectory still screens (exit 1)" "1" "$rc"
  assert_finding "$label: the GIT_TRACE finding names the path" "k.tar" "$out"
  out="$(cd "$staged_ignorefile" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a top-level .gitleaksignore does not silence the staged screen (exit 1)" "1" "$rc"
  assert_finding "$label: despite .gitleaksignore, the staged finding names the path" "k.txt" "$out"
  out="$(cd "$staged_ignorefile" && screen . 2>&1)"
  rc=$?
  assert_eq "$label: a .gitleaksignore does not silence a scan of its own directory (exit 1)" "1" "$rc"
  assert_finding "$label: despite .gitleaksignore, the directory finding names the path" "k.txt" "$out"
  # From a directory with no .gitleaksignore of its own: this repository has one.
  out="$(cd "$tmp" && screen "$staged_ignorefile" 2>&1)"
  rc=$?
  # Real gitleaks reads the ignore entry against the path as named and makes
  # the finding itself, so the exit is what both arms share.
  assert_eq "$label: a .gitleaksignore does not silence its directory named from elsewhere (exit 1)" "1" "$rc"
  # The stub flags nothing a real scan would, so only real gitleaks can tell.
  if [ "$label" = "real gitleaks" ]; then
    out="$(cd "$staged_rootkey/sub" && screen --staged 2>&1)"
    rc=$?
    assert_eq "$label: run from a subdirectory, gitleaks still reads a text key staged at the root (exit 1)" "1" "$rc"
    # Under bash as sh a failed cd also exits 1, so the exit alone cannot show
    # that gitleaks itself read the key.
    assert_contains "$label: run from a subdirectory, the finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(cd "$staged_nested/w/sub" && GIT_DIR=../.git GIT_WORK_TREE=.. screen --staged 2>&1)"
    rc=$?
    assert_eq "$label: a relative GIT_DIR inside an outer repository still screens its own index (exit 1)" "1" "$rc"
    assert_contains "$label: with a relative GIT_DIR, the finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(cd "$staged_nested/w/sub" && GIT_WORK_TREE=.. screen --staged 2>&1)"
    rc=$?
    assert_eq "$label: a relative GIT_WORK_TREE alone still screens the staged key (exit 1)" "1" "$rc"
    assert_contains "$label: with a relative GIT_WORK_TREE, the finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(cd "$staged_allowmark" && screen --staged 2>&1)"
    rc=$?
    assert_eq "$label: a gitleaks:allow marker does not silence the staged scan (exit 1)" "1" "$rc"
    assert_contains "$label: despite gitleaks:allow, the finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(screen "$staged_allowmark/k.txt" 2>&1)"
    rc=$?
    assert_eq "$label: a gitleaks:allow marker does not silence a file scan (exit 1)" "1" "$rc"
    assert_contains "$label: despite gitleaks:allow, the file finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(screen "$allowmark_files/k.zipx" 2>&1)"
    rc=$?
    assert_eq "$label: a gitleaks:allow marker does not silence a file named like an archive (exit 1)" "1" "$rc"
    assert_contains "$label: under an archive-like name, the finding is gitleaks' own" "leaks found: 1" "$out"
    out="$(cd "$cwd_ignore" && screen sub 2>&1)"
    rc=$?
    assert_eq "$label: a working directory's .gitleaksignore does not silence a scanned subdirectory (exit 1)" "1" "$rc"
    assert_contains "$label: despite the working directory's .gitleaksignore, the finding is gitleaks' own" "leaks found: 1" "$out"
  fi
  out="$(cd "$staged_wtattr" && screen --staged 2>&1)"
  rc=$?
  assert_eq "$label: a key in a staged .pdf a work-tree-only diff attribute makes text exits 1" "1" "$rc"
  assert_finding "$label: the work-tree attribute finding names the path" "notes.pdf" "$out"

  chmod 000 "$locked/blob.bin"
  if [ -r "$locked/blob.bin" ]; then
    echo "ok: $label: unreadable-file case skipped (the mode did not take effect here)"
  else
    out="$(screen "$locked" 2>&1)"
    rc=$?
    assert_eq "$label: an unreadable file in a directory refuses (exit 2)" "2" "$rc"
    assert_contains "$label: the refusal says the file was not read" "refusing to pass it unscreened" "$out"
  fi
  chmod 644 "$locked/blob.bin"
}

run_cases "stub gitleaks" "$stub:$PATH"

# The walk hands its children only the NUL-bearing files and has them skip
# gitleaks, which already read the tree: gitleaks sees the canary and the
# directory, never a file inside it.
gl_log="$tmp/gl.log"
: >"$gl_log"
GL_LOG="$gl_log" PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$leaky" >/dev/null 2>&1
assert_not_contains "the walk's children do not run gitleaks again" "$leaky/" "$(cat "$gl_log")"
assert_contains "gitleaks still scanned the directory itself" "$leaky" "$(cat "$gl_log")"

# The NUL-byte test reads the file with tr. A read that fails there (the file
# vanished or the disk errored after the readability check) must send the file
# on to the built-in rules, never past them as text gitleaks already judged.
real_tr="$(command -v tr)"
trfail="$tmp/trfail"
mkdir -p "$trfail"
cat >"$trfail/tr" <<TRSHIM
#!/bin/sh
if [ "\$1" = -dc ] && [ "\$2" = '\\000' ]; then
  echo "tr: read error" >&2
  exit 1
fi
exec "$real_tr" "\$@"
TRSHIM
chmod 755 "$trfail/tr"
out="$(PATH="$trfail:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$leaky/notes.txt" 2>&1)"
assert_eq "a failed NUL-byte read on a file is not taken as clean" "1" "$?"
out="$(PATH="$trfail:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$leaky" 2>&1)"
assert_eq "a failed NUL-byte read in a directory walk is not taken as clean" "1" "$?"
# A directory walk checks each batch of files at once and goes file by file
# only when the batch has something to look at, so a clean directory costs a
# few process starts, not several per file. Shims count grep and tr starts.
clean_dir="$tmp/clean-dir"
mkdir -p "$clean_dir"
i=0
while [ "$i" -lt 60 ]; do
  printf 'note %s: nothing to see\n' "$i" >"$clean_dir/n$i.md"
  i=$((i + 1))
done
counters="$tmp/counters"
mkdir -p "$counters"
for tool in grep tr; do
  real_tool="$(command -v "$tool")"
  cat >"$counters/$tool" <<SHIM
#!/bin/sh
echo $tool >>"\$TOOL_COUNT_LOG"
exec "$real_tool" "\$@"
SHIM
  chmod 755 "$counters/$tool"
done
count_log="$tmp/count.log"
: >"$count_log"
TOOL_COUNT_LOG="$count_log" PATH="$counters:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$clean_dir" >/dev/null 2>&1
assert_eq "built-in screen: a clean 60-file directory passes" "0" "$?"
greps=$(grep -c '^grep$' "$count_log")
if [ "$greps" -lt 20 ]; then
  echo "ok: built-in screen: a clean directory takes few grep starts ($greps)"
else
  echo "FAIL: built-in screen: a clean directory took $greps grep starts" >&2
  failures=$((failures + 1))
fi
: >"$count_log"
TOOL_COUNT_LOG="$count_log" PATH="$counters:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$clean_dir" >/dev/null 2>&1
assert_eq "stub gitleaks: a clean 60-file directory passes" "0" "$?"
trs=$(grep -c '^tr$' "$count_log")
if [ "$trs" -lt 20 ]; then
  echo "ok: stub gitleaks: a clean directory takes few NUL-test starts ($trs)"
else
  echo "FAIL: stub gitleaks: a clean directory took $trs tr starts" >&2
  failures=$((failures + 1))
fi
# The same directory with one leak and one NUL-bearing leak: the batch
# finds something, so each file is screened and named as before.
cp "$src/key.pem" "$clean_dir/leak.md"
cp "$leaky/k.tar" "$clean_dir/leak.tar"
out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" "$clean_dir" 2>&1)"
assert_eq "built-in screen: one leak in a large directory exits 1" "1" "$?"
assert_finding "built-in screen: the batch names the text leak" "leak.md" "$out"
assert_finding "built-in screen: the batch names the archive leak" "leak.tar" "$out"
out="$(PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$clean_dir" 2>&1)"
assert_eq "stub gitleaks: a NUL-bearing leak in a large directory exits 1" "1" "$?"
assert_finding "stub gitleaks: the batch names the archive leak" "leak.tar" "$out"
rm -f "$clean_dir/leak.md" "$clean_dir/leak.tar"

# The commit screen checks its large text files for a NUL byte in one batch,
# going file by file only when the batch holds one.
staged_large="$tmp/staged-large"
fixture_repo "$staged_large" || exit 1
i=0
while [ "$i" -lt 60 ]; do
  head -c 9000 /dev/zero | tr '\0' 'a' >"$staged_large/big$i.txt"
  i=$((i + 1))
done
(cd "$staged_large" && git add .) || exit 1
: >"$count_log"
(cd "$staged_large" && TOOL_COUNT_LOG="$count_log" PATH="$counters:$stub:$PATH" \
  PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged >/dev/null 2>&1)
assert_eq "stub gitleaks: 60 large clean staged text files pass" "0" "$?"
trs=$(grep -c '^tr$' "$count_log")
if [ "$trs" -lt 20 ]; then
  echo "ok: stub gitleaks: large staged text files take few NUL-test starts ($trs)"
else
  echo "FAIL: stub gitleaks: large staged text files took $trs tr starts" >&2
  failures=$((failures + 1))
fi

# The batch drops its files only when it read them all and found no NUL byte,
# so a failed cat-file or tr there, or a blob cat-file cannot size, must send
# each staged file on to its own read and NUL test. The shims fail those steps.
staged_bigkey="$tmp/staged-bigkey"
fixture_repo "$staged_bigkey" || exit 1
{
  head -c 9000 /dev/zero | tr '\0' 'a'
  printf '\n'
  cat "$src/key.pem"
} >"$staged_bigkey/big.txt"
(cd "$staged_bigkey" && git add big.txt) || exit 1
real_git="$(command -v git)"
batchfail="$tmp/batchfail"
mkdir -p "$batchfail"
cat >"$batchfail/git" <<GITSHIM
#!/bin/sh
case "\$1 \$2" in
  "cat-file --batch" | "cat-file blob")
    echo "fatal: read error" >&2
    exit 128
    ;;
esac
exec "$real_git" "\$@"
GITSHIM
chmod 755 "$batchfail/git"
out="$(cd "$staged_bigkey" && PATH="$batchfail:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
assert_eq "stub gitleaks: a failed batch read of large staged files refuses (exit 2)" "2" "$?"
assert_contains "stub gitleaks: the failed batch goes file by file and refuses there" "big.txt; refusing to pass it unscreened" "$out"
trdrain="$tmp/trdrain"
mkdir -p "$trdrain"
cat >"$trdrain/tr" <<TRSHIM
#!/bin/sh
if [ "\$1" = -dc ] && [ "\$2" = '\\000' ]; then
  cat >/dev/null
  echo "tr: read error" >&2
  exit 1
fi
exec "$real_tr" "\$@"
TRSHIM
chmod 755 "$trdrain/tr"
out="$(cd "$staged_bigkey" && PATH="$trdrain:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
assert_eq "stub gitleaks: a failed NUL test of the staged batch is not taken as clean (exit 1)" "1" "$?"
assert_finding "stub gitleaks: the failed-tr finding names the path" "big.txt" "$out"
nosize="$tmp/nosize"
mkdir -p "$nosize"
cat >"$nosize/git" <<GITSHIM
#!/bin/sh
case "\$1 \$2" in
  "cat-file --batch-check="*)
    while read -r id; do printf '%s missing\n' "\$id"; done
    exit 0
    ;;
esac
exec "$real_git" "\$@"
GITSHIM
chmod 755 "$nosize/git"
out="$(cd "$staged_bigkey" && PATH="$nosize:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
assert_eq "stub gitleaks: a staged blob cat-file cannot size is read, not dropped (exit 1)" "1" "$?"
assert_finding "stub gitleaks: the unsized finding names the path" "big.txt" "$out"
# cat-file --batch reports a blob it cannot read as `<id> missing` and still
# exits 0, so a blob gone after it was sized must not leave the batch clean.
vanished="$tmp/vanished"
mkdir -p "$vanished"
cat >"$vanished/git" <<GITSHIM
#!/bin/sh
case "\$1 \$2" in
  "cat-file --batch" | "cat-file --batch-check")
    while read -r id; do printf '%s missing\n' "\$id"; done
    exit 0
    ;;
  "cat-file blob")
    echo "fatal: bad object" >&2
    exit 128
    ;;
esac
exec "$real_git" "\$@"
GITSHIM
chmod 755 "$vanished/git"
out="$(cd "$staged_bigkey" && PATH="$vanished:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
assert_eq "stub gitleaks: a large staged blob gone before the batch read refuses (exit 2)" "2" "$?"
assert_contains "stub gitleaks: the vanished blob goes on to its own read and refuses there" "big.txt; refusing to pass it unscreened" "$out"
# A --batch-check that fails before printing leaves no ` missing` line to find.
checkfail="$tmp/checkfail"
mkdir -p "$checkfail"
cat >"$checkfail/git" <<GITSHIM
#!/bin/sh
case "\$1 \$2" in
  "cat-file --batch")
    while read -r id; do printf '%s missing\n' "\$id"; done
    exit 0
    ;;
  "cat-file --batch-check")
    echo "fatal: object store unreadable" >&2
    exit 128
    ;;
  "cat-file blob")
    echo "fatal: bad object" >&2
    exit 128
    ;;
esac
exec "$real_git" "\$@"
GITSHIM
chmod 755 "$checkfail/git"
out="$(cd "$staged_bigkey" && PATH="$checkfail:$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)"
assert_eq "stub gitleaks: a failed --batch-check after a clean batch refuses (exit 2)" "2" "$?"
assert_contains "stub gitleaks: the failed check sends the blob to its own read" "big.txt; refusing to pass it unscreened" "$out"

# A gitleaks too old for --ignore-gitleaks-allow (before 8.18.1) would let a
# marked line through, so it is refused, and the refusal says why.
oldstub="$tmp/oldstub"
mkdir -p "$oldstub"
# The --exit-code help line matters: without it the screen reads every failed
# run as a finding and the self-check never fails. A run without
# --ignore-gitleaks-allow behaves as a working build, so a screen that dropped
# that flag from gitleaks_run, the self-check included, would screen the file
# clean and fail this case. The stub writes no fold report, so a fold run that
# alone dropped the flag is caught only by the real-gitleaks arm.
cat >"$oldstub/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
  [ "$a" = "--ignore-gitleaks-allow" ] && { echo "Error: unknown flag: --ignore-gitleaks-allow" >&2; exit 1; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
exit 0
STUB
chmod 755 "$oldstub/gitleaks"
out="$(PATH="$oldstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$src/clean.md" 2>&1)"
assert_eq "old gitleaks: a build without --ignore-gitleaks-allow is refused (exit 2)" "2" "$?"
assert_contains "old gitleaks: the refusal names the version needed" "gitleaks 8.18.1 or later" "$out"
assert_not_contains "old gitleaks: the refusal does not add the generic one" "gitleaks could not run its self-check" "$out"
# A build that has the flag but whose self-check fails for another reason is
# refused without blaming its version.
brokestub="$tmp/brokestub"
mkdir -p "$brokestub"
cat >"$brokestub/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { printf '%s\n' "  --exit-code int" "  --ignore-gitleaks-allow"; exit 0; }
done
exit 1
STUB
chmod 755 "$brokestub/gitleaks"
out="$(PATH="$brokestub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$src/clean.md" 2>&1)"
assert_eq "broken gitleaks: a failed self-check on a current build refuses (exit 2)" "2" "$?"
assert_contains "broken gitleaks: the refusal is the generic one" "gitleaks could not run its self-check" "$out"
assert_not_contains "broken gitleaks: the refusal does not blame the version" "8.18.1" "$out"
assert_not_contains "broken gitleaks: the screen stops at the self-check" "could not screen a requested path" "$out"

# A file that turns unreadable after gitleaks read the tree must still be
# refused by the walk's batch check, never passed as clean. The stub locks it
# while gitleaks "scans", after the screen's own readability walk.
lockstub="$tmp/lockstub"
mkdir -p "$lockstub"
cat >"$lockstub/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
[ "$1" = dir ] && chmod 000 "$LOCK_ON_SCAN"
exit 0
STUB
chmod 755 "$lockstub/gitleaks"
late_dir="$tmp/late-lock"
mkdir -p "$late_dir"
printf 'plain text\n' >"$late_dir/a.md"
printf 'more plain text\n' >"$late_dir/b.md"
chmod 000 "$late_dir/b.md"
if [ -r "$late_dir/b.md" ]; then
  echo "ok: late-lock case skipped (the mode did not take effect here)"
else
  chmod 644 "$late_dir/b.md"
  out="$(LOCK_ON_SCAN="$late_dir/b.md" PATH="$lockstub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$late_dir" 2>&1)"
  assert_eq "stub gitleaks: a file locked after gitleaks read the tree refuses (exit 2)" "2" "$?"
  # The lead-in copy of the tree is made after gitleaks' own scan, so it is
  # the copy that meets the locked file and refuses the directory.
  assert_contains "stub gitleaks: the late refusal is the screen's own" "late-lock; refusing to pass them unscreened" "$out"
fi
chmod 644 "$late_dir/b.md"

# The screen copies what it reads into its scratch directory, so a run stopped
# by a hangup, a kill, a broken pipe or Ctrl-\ must still remove it. The stub
# signals the screen itself mid-run. INT, QUIT and PIPE can arrive already
# ignored (a backgrounded test run, a runner that ignores SIGPIPE), and an
# ignored signal cannot be trapped, so for them only the cleanup is pinned,
# not the exit code. bash runs its EXIT trap on a fatal signal anyway,
# so where /bin/sh is bash only the dash run can fail without the traps.
sigstub="$tmp/sigstub"
mkdir -p "$sigstub"
cat >"$sigstub/gitleaks" <<'STUB'
#!/bin/sh
kill -s "$SCREEN_SIG" "$PPID"
exit 0
STUB
chmod 755 "$sigstub/gitleaks"
for runner in sh dash; do
  if [ "$runner" = dash ] && ! command -v dash >/dev/null 2>&1; then
    echo "ok: dash absent, the dash signal cases skipped"
    continue
  fi
  for sig_rc in HUP:129 INT:130 QUIT:131 PIPE:141 TERM:143; do
    sig=${sig_rc%%:*}
    scratch="$tmp/scratch-$runner-$sig"
    mkdir -p "$scratch"
    if [ "$runner" = dash ]; then
      (cd "$staged_leak" && PATH="$sigstub:$PATH" SCREEN_SIG=$sig TMPDIR="$scratch" \
        PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks dash "$SCREEN" --staged >/dev/null 2>&1)
    else
      (cd "$staged_leak" && PATH="$sigstub:$PATH" SCREEN_SIG=$sig TMPDIR="$scratch" \
        PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged >/dev/null 2>&1)
    fi
    rc=$?
    case $sig in
      HUP | TERM) assert_eq "$runner: a screen stopped by $sig exits ${sig_rc#*:}" "${sig_rc#*:}" "$rc" ;;
    esac
    assert_eq "$runner: a screen stopped by $sig leaves no scratch behind" "" "$(ls -A "$scratch")"
  done
done

if command -v gitleaks >/dev/null 2>&1; then
  run_cases "real gitleaks" "$PATH"
else
  echo "ok: gitleaks absent, real-gitleaks cases skipped (the stub ones ran)"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-inception-secret-screen-archives: $failures assertion(s) failed" >&2
  exit 1
fi
echo "test-inception-secret-screen-archives: all assertions passed"
