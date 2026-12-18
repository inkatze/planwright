#!/bin/bash
# Tests for content gitleaks decides not to read, or reads through a stand-in,
# which the venture secret screen must still screen as it will be committed.
# Each leak must exit 1; the same content without a key exits 0.
#
# Each case runs against a stub that skips names and leading bytes the way
# gitleaks does, so the cases hold on a host without gitleaks, and against the
# real gitleaks where it is installed.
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

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# Split literals keep scanners from flagging this file itself.
pk_body="MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKqWb8Nc1Yv6Ha3Pd5Sj0Ug2Ef"
key() {
  printf '%s\n%s\n%s\n' "-----BEGIN RSA PRIVATE KEY""-----" "$pk_body" "-----END RSA PRIVATE KEY""-----"
}
plain() { printf 'a planning note with nothing secret in it\n'; }

# The stub reads like gitleaks for what these cases need: it skips the names
# and the leading bytes the real one skips, flags a key block, honours
# --exit-code and writes a JSON report laid out as gitleaks lays it out.
stub="$tmp/stub"
mkdir -p "$stub"
cat >"$stub/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = --help ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
shift
src=.
staged=0
code=1
report=
while [ "$#" -gt 0 ]; do
  case $1 in
    --staged) staged=1 ;;
    --exit-code) code=$2; shift ;;
    --report-path) report=$2; shift ;;
    --config | --report-format | --source | --gitleaks-ignore-path) shift ;;
    --*) ;;
    *) src=$1 ;;
  esac
  shift
done
skipped_name() {
  case $1 in
    node_modules/* | */node_modules/* | *.svg | *package-lock.json) return 0 ;;
  esac
  return 1
}
sniffed() {
  [ "$(head -c 5 "$1")" = "%PDF-" ] && return 0
  [ "$(head -c 4 "$1")" = "$(printf 'PK\003\004')" ] && return 0
  [ "$(head -c 3 "$1")" = "$(printf '\037\213\010')" ] && return 0
  [ "$(tail -c +258 "$1" | head -c 5)" = ustar ] && return 0
  [ "$(tail -c +32770 "$1" | head -c 5)" = CD001 ] && return 0
  return 1
}
# The one name-keyed rule modelled: a password assignment counts in a .tf.
named_rule() {
  case $2 in
    *.tf) grep -n -e 'password = "' "$1" | cut -d: -f1 ;;
  esac
}
out=$(mktemp)
n=0
flag() { # flag <content-file> <reported-name>
  for ln in $(grep -a -n -e 'BEGIN RSA PRIVATE KEY' "$1" | cut -d: -f1) $(named_rule "$1" "$2"); do
    [ "$n" -eq 0 ] || printf ',\n' >>"$out"
    printf ' {\n  "RuleID": "private-key",\n  "StartLine": %s,\n  "File": "%s"\n }' "$ln" "$2" >>"$out"
    n=$((n + 1))
  done
}
if [ "$staged" -eq 1 ]; then
  blob=$(mktemp)
  # A coloured diff hides every line from the staged scan.
  colour=$(git config --get color.diff)
  # A textconv on the default driver converts every file without a diff
  # attribute, and the one modelled converts it to nothing.
  conv=$(git config --get diff.default.textconv)
  for f in $(git diff --cached --name-only); do
    [ "$colour" = always ] && continue
    [ -n "$conv" ] && continue
    skipped_name "$f" && continue
    # The staged scan reads git diff, which shows no text for a binary blob
    # or one its diff attribute turns off or converts.
    case $(git diff --cached --numstat -- "$f") in -*) continue ;; esac
    case $(git check-attr diff -- "$f") in *": diff: unspecified") ;; *) continue ;; esac
    git show ":$f" >"$blob" || exit 1
    flag "$blob" "$f"
  done
  rm -f "$blob"
else
  for f in $(find "$src" -name .git -prune -o -type f -print); do
    skipped_name "$f" && continue
    sniffed "$f" && continue
    flag "$f" "$f"
  done
fi
if [ -n "$report" ]; then
  { printf '[\n'; cat "$out"; printf '\n]\n'; } >"$report"
fi
rm -f "$out"
[ "$n" -eq 0 ] || exit "$code"
exit 0
STUB
chmod 755 "$stub/gitleaks"

arms="stub"
command -v gitleaks >/dev/null 2>&1 && arms="stub real"

# screen <arm> <args...> — run the screen under one arm; sets rc and out.
screen() {
  arm=$1
  shift
  rc=0
  if [ "$arm" = stub ]; then
    out="$(PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@" 2>&1)" || rc=$?
  else
    out="$(PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" "$@" 2>&1)" || rc=$?
  fi
}

# staged_screen <arm> <repo> — screen a repository's index; sets rc and out.
staged_screen() {
  rc=0
  if [ "$1" = stub ]; then
    out="$(cd "$2" && PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$?
  else
    out="$(cd "$2" && PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$?
  fi
}

# new_repo <dir> — an empty git repository with an identity.
new_repo() {
  git init -q "$1" || exit 1
  git -C "$1" config user.email fixture@example.invalid
  git -C "$1" config user.name Fixture
  git -C "$1" config commit.gpgsign false
}

for arm in $arms; do
  # --- names gitleaks' default allowlist covers, in a directory -------------
  # One directory holds every name: each finding names its file, so each name
  # is shown caught on its own.
  names="node_modules/pkg/notes.txt logo.svg package-lock.json"
  d="$tmp/$arm-names"
  c="$tmp/$arm-names-clean"
  for name in $names; do
    mkdir -p "$d/$(dirname "$name")" "$c/$(dirname "$name")"
    key >"$d/$name"
    plain >"$c/$name"
  done
  screen "$arm" "$d"
  assert_eq "$arm: keys under allowlisted names in a directory exit 1" "1" "$rc"
  assert_not_contains "$arm: the directory keys are redacted" "$pk_body" "$out"
  for name in $names; do
    assert_contains "$arm: the directory finding names $name" "/$name:" "$out"
  done
  screen "$arm" "$c"
  assert_eq "$arm: clean files under allowlisted names in a directory exit 0" "0" "$rc"

  # --- leading bytes gitleaks takes for another format ----------------------
  # Each kind is its own file, in one directory beside the others. Each file
  # is screened alone and then the directory, and each finding names its file.
  d="$tmp/$arm-sniff"
  c="$tmp/$arm-sniff-clean"
  mkdir -p "$d" "$c"
  set --
  for kind in pdf zip gzip tar iso; do
    for dest in "$d" "$c"; do
      if [ "$dest" = "$d" ]; then body=key; else body=plain; fi
      case $kind in
        pdf) { printf '%%PDF-1.4\n' && $body; } >"$dest/$kind.md" ;;
        zip) { printf 'PK\003\004\n' && $body; } >"$dest/$kind.md" ;;
        gzip) { printf '\037\213\010\n' && $body; } >"$dest/$kind.md" ;;
        tar) { head -c 257 /dev/zero | tr '\0' 'a' && printf 'ustar  \n' && $body; } >"$dest/$kind.md" ;;
        iso) { head -c 32769 /dev/zero | tr '\0' 'a' && printf 'CD001\n' && $body; } >"$dest/$kind.md" ;;
      esac
      if [ -n "$(tr -dc '\000' <"$dest/$kind.md")" ]; then
        echo "FAIL: $arm: the $kind fixture holds a NUL byte" >&2
        failures=$((failures + 1))
      fi
    done
    set -- "$@" "$c/$kind.md"
    screen "$arm" "$d/$kind.md"
    assert_eq "$arm: a key behind a $kind marker, as a file, exits 1" "1" "$rc"
    assert_contains "$arm: the file finding names $kind.md" "$kind.md:" "$out"
    assert_not_contains "$arm: the key behind a $kind marker is redacted" "$pk_body" "$out"
  done
  screen "$arm" "$d"
  assert_eq "$arm: keys behind format markers in a directory exit 1" "1" "$rc"
  for kind in pdf zip gzip tar iso; do
    assert_contains "$arm: the directory finding names the $kind file" "/$kind.md:" "$out"
  done
  screen "$arm" "$@"
  assert_eq "$arm: clean text behind format markers, as files, exits 0" "0" "$rc"
  screen "$arm" "$c"
  assert_eq "$arm: clean text behind format markers, in a directory, exits 0" "0" "$rc"

  # --- a rule keyed on the name, behind a format marker, in a directory -----
  # A password only a rule keyed on the .tf name flags, too plain for any
  # content-only rule; tar's marker keeps gitleaks off the file itself.
  d="$tmp/$arm-named"
  mkdir -p "$d/infra"
  { head -c 257 /dev/zero | tr '\0' 'a' && printf 'ustar\nadministrator_login_password = "%s"\n' "aabbcc""ddeeff"; } >"$d/infra/main.tf"
  screen "$arm" "$d"
  assert_eq "$arm: a name-keyed password behind a marker in a directory exits 1" "1" "$rc"
  assert_not_contains "$arm: the name-keyed password is redacted" "aabbcc""ddeeff" "$out"
  assert_contains "$arm: the name-keyed finding names the file" "/infra/main.tf:" "$out"

  # --- names gitleaks' default allowlist covers, staged ---------------------
  r="$tmp/$arm-names-repo"
  new_repo "$r"
  for name in $names; do
    mkdir -p "$r/$(dirname "$name")"
    key >"$r/$name"
  done
  plain >"$r/readme.md"
  git -C "$r" add -A
  staged_screen "$arm" "$r"
  assert_eq "$arm: staged keys under allowlisted names exit 1" "1" "$rc"
  assert_not_contains "$arm: the staged keys are redacted" "$pk_body" "$out"
  for name in $names; do
    assert_contains "$arm: the staged finding names $name" "$name:" "$out"
  done
  for name in $names; do
    plain >"$r/$name"
  done
  git -C "$r" add -A
  staged_screen "$arm" "$r"
  assert_eq "$arm: clean staged files under allowlisted names exit 0" "0" "$rc"

  # The probe stages under a scratch repository of its own; an inherited
  # GIT_INDEX_FILE must not lead it to write the caller's index instead.
  r="$tmp/$arm-altindex"
  new_repo "$r"
  key >"$r/logo.svg"
  GIT_INDEX_FILE="$r/.git/alt-index" git -C "$r" add logo.svg
  before=$(cksum <"$r/.git/alt-index")
  rc=0
  if [ "$arm" = stub ]; then
    out="$(cd "$r" && GIT_INDEX_FILE="$r/.git/alt-index" PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$?
  else
    out="$(cd "$r" && GIT_INDEX_FILE="$r/.git/alt-index" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$?
  fi
  assert_eq "$arm: a key staged in an alternate index exits 1" "1" "$rc"
  assert_eq "$arm: the alternate index is unchanged" "$before" "$(cksum <"$r/.git/alt-index")"

  # --- staged files git diff shows no text for ------------------------------
  r="$tmp/$arm-binary-repo"
  new_repo "$r"
  { printf 'x\000\n' && key; } >"$r/nul.md"
  key >"$r/nodiff.md"
  key >"$r/conv.md"
  printf 'nodiff.md -diff\nconv.md diff=blank\n' >"$r/.gitattributes"
  git -C "$r" config diff.blank.textconv 'sed d'
  git -C "$r" add -A
  staged_screen "$arm" "$r"
  assert_eq "$arm: staged keys git diff shows no text for exit 1" "1" "$rc"
  assert_not_contains "$arm: the binary-staged keys are redacted" "$pk_body" "$out"
  for name in nul.md nodiff.md conv.md; do
    assert_contains "$arm: the staged finding names $name" "$name:" "$out"
  done

  # An anchored attribute only matches from the top level, so a screen run
  # from a subdirectory must look it up there.
  r="$tmp/$arm-subdir-attr-repo"
  new_repo "$r"
  mkdir "$r/sub"
  : >"$r/sub/keep"
  key >"$r/conv.md"
  printf '/conv.md diff=blank\n' >"$r/.gitattributes"
  git -C "$r" config diff.blank.textconv 'sed d'
  git -C "$r" add -A
  staged_screen "$arm" "$r/sub"
  assert_eq "$arm: a converted staged key screened from a subdirectory exits 1" "1" "$rc"
  assert_contains "$arm: the subdirectory finding names conv.md" "conv.md:" "$out"

  # Colour in git diff's output hides the staged lines from gitleaks, from
  # the repository's config or from the caller's environment.
  r="$tmp/$arm-colour-repo"
  new_repo "$r"
  key >"$r/notes.md"
  git -C "$r" add -A
  git -C "$r" config color.diff always
  staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under a repo's color.diff=always exits 1" "1" "$rc"
  git -C "$r" config --unset color.diff
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=color.diff GIT_CONFIG_VALUE_0=always \
    staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under GIT_CONFIG_COUNT color.diff=always exits 1" "1" "$rc"
  GIT_CONFIG_PARAMETERS="'color.diff'='always'" staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under git -c color.diff=always exits 1" "1" "$rc"

  # A textconv on the default driver reaches every file without a diff
  # attribute, so git diff shows gitleaks' staged scan converted text, or
  # nothing at all, in place of the staged bytes.
  r="$tmp/$arm-textconv-repo"
  new_repo "$r"
  key >"$r/notes.md"
  git -C "$r" add -A
  git -C "$r" config diff.default.textconv 'sed d'
  staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under a repo's diff.default.textconv exits 1" "1" "$rc"
  assert_contains "$arm: the textconv finding names notes.md" "notes.md:" "$out"
  git -C "$r" config --unset diff.default.textconv
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.default.textconv GIT_CONFIG_VALUE_0=false \
    staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under GIT_CONFIG_COUNT diff.default.textconv exits 1" "1" "$rc"
  GIT_CONFIG_PARAMETERS="'diff.default.textconv'='sed d'" staged_screen "$arm" "$r"
  assert_eq "$arm: a staged key under git -c diff.default.textconv exits 1" "1" "$rc"
  plain >"$r/notes.md"
  git -C "$r" add -A
  git -C "$r" config diff.default.textconv 'sed d'
  staged_screen "$arm" "$r"
  assert_eq "$arm: a clean staged file under diff.default.textconv exits 0" "0" "$rc"
done

# --- a replace ref on a staged blob ------------------------------------------
# git reads a replaced object through its stand-in, but commits and pushes the
# original, so the staged readers must read the original. The built-in arm
# runs here too.
for arm in none $arms; do
  r="$tmp/$arm-replace"
  new_repo "$r"
  key >"$r/notes.md"
  git -C "$r" add notes.md
  real=$(git -C "$r" rev-parse :notes.md)
  stand_in=$(plain | git -C "$r" hash-object -w --stdin)
  git -C "$r" replace "$real" "$stand_in"
  rc=0
  case $arm in
    none) out="$(cd "$r" && PLANWRIGHT_SECRET_SCREEN_TOOL=none "$SCREEN" --staged 2>&1)" || rc=$? ;;
    stub) out="$(cd "$r" && PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$? ;;
    *) out="$(cd "$r" && PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks "$SCREEN" --staged 2>&1)" || rc=$? ;;
  esac
  assert_eq "$arm: a staged key behind a replace ref exits 1" "1" "$rc"
  assert_not_contains "$arm: the key behind a replace ref is redacted" "$pk_body" "$out"
done

if [ "$failures" -ne 0 ]; then
  echo "test-inception-secret-screen-skips: $failures assertion(s) failed" >&2
  exit 1
fi
echo "test-inception-secret-screen-skips: all assertions passed"
