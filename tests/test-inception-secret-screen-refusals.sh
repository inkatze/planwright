#!/bin/bash
# Tests for the paths the venture secret screen refuses (exit 2) because it
# cannot vouch for them: a symbolic link to a directory, which neither arm
# descends through, and, under gitleaks, a directory holding something
# unreadable, which gitleaks steps over while reporting no leaks. Also the
# paths find or grep would misread (`!`, `(`, a leading dash, `-`), which must
# be read rather than reported clean.
#
# The gitleaks arm runs against a stub that flags the screen's self-check canary
# and passes everything else, so an exit 2 can only be the screen's own refusal
# and the cases hold on a host without gitleaks.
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
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

stub="$tmp/stub"
mkdir -p "$stub"
cat >"$stub/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
exit 0
STUB
chmod 755 "$stub/gitleaks"

# screen <tool> <path>...: sets out and rc. The stub leads PATH either way; the
# built-in arm never looks for it.
screen() {
  local tool=$1
  shift
  out="$(PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL="$tool" "$SCREEN" "$@" 2>&1)"
  rc=$?
}

# Split literal, so no scanner reading this file sees a complete token shape.
leak="token: ghp_""0123456789abcdefghijklmnopqrstuvwxyz"

# --- a symbolic link to a directory ---------------------------------------
mkdir -p "$tmp/real/sub"
printf '%s\n' "$leak" >"$tmp/real/sub/leak.md"
ln -s "$tmp/real" "$tmp/link"
ln -s "$tmp/real/sub/leak.md" "$tmp/filelink"

for tool in none gitleaks; do
  screen "$tool" "$tmp/link"
  assert_eq "$tool arm: a symlink to a directory refuses rather than reporting clean" "2" "$rc"
  assert_contains "$tool arm: the refusal says what the path is" "symbolic link to a directory" "$out"
  assert_contains "$tool arm: the refusal names the path" "$tmp/link" "$out"
done

# Controls: the same tree named directly is read, and so is a link to a file,
# whose target every reader here opens.
screen none "$tmp/real"
assert_eq "built-in arm: the linked directory named directly is found, as a control" "1" "$rc"
screen none "$tmp/filelink"
assert_eq "built-in arm: a symlink to a file is still read, as a control" "1" "$rc"

# The refusal prints a repo-controlled name, so it goes through the sanitizer.
esc="$(printf '\033')"
ln -s "$tmp/real" "$tmp/li${esc}[31mnk"
screen none "$tmp/li${esc}[31mnk"
assert_eq "hostile link name: still refused" "2" "$rc"
assert_not_contains "hostile link name: the escape byte is stripped" "$esc" "$out"
assert_contains "hostile link name: the printable part survives" "31mnk" "$out"

# --- gitleaks arm: something unreadable under a directory -----------------
unread="$tmp/unreadable"
mkdir -p "$unread/sub"
printf 'nothing to see here\n' >"$unread/ok.md"
printf '%s\n' "$leak" >"$unread/sub/secret.md"
chmod 000 "$unread/sub/secret.md"
if [ -r "$unread/sub/secret.md" ]; then
  # Running as root (or on a filesystem ignoring the mode) defeats the setup.
  echo "ok: gitleaks unreadable-file-in-directory case skipped (the mode did not take effect here)"
else
  screen gitleaks "$unread"
  assert_eq "gitleaks arm: a directory holding an unreadable file refuses rather than reporting clean" "2" "$rc"
  assert_contains "gitleaks arm: the refusal names the unreadable file" "cannot read $unread/sub/secret.md" "$out"
  chmod 644 "$unread/sub/secret.md"
  screen gitleaks "$unread"
  assert_eq "gitleaks arm: the same directory readable is scanned, as a control" "0" "$rc"
fi

locked="$tmp/locked"
mkdir -p "$locked/nope"
printf '%s\n' "$leak" >"$locked/nope/secret.md"
chmod 000 "$locked/nope"
if [ -r "$locked/nope" ]; then
  echo "ok: gitleaks unreadable-subdirectory case skipped (the mode did not take effect here)"
else
  screen gitleaks "$locked"
  assert_eq "gitleaks arm: a directory holding an unwalkable subdirectory refuses rather than reporting clean" "2" "$rc"
  assert_contains "gitleaks arm: the refusal says the walk was incomplete" "could not walk all of $locked" "$out"
fi
chmod 755 "$locked/nope"
screen gitleaks "$locked"
assert_eq "gitleaks arm: the same directory walkable is scanned, as a control" "0" "$rc"

# gitleaks skips .git itself, so the readability walk does too: an unreadable
# object there must not refuse every screen of a repository root.
gitroot="$tmp/gitroot"
mkdir -p "$gitroot/.git/objects"
printf 'nothing to see here\n' >"$gitroot/ok.md"
printf 'blob\n' >"$gitroot/.git/objects/pack"
chmod 000 "$gitroot/.git/objects/pack"
if [ -r "$gitroot/.git/objects/pack" ]; then
  echo "ok: gitleaks unreadable-under-.git case skipped (the mode did not take effect here)"
else
  screen gitleaks "$gitroot"
  assert_eq "gitleaks arm: something unreadable under .git does not refuse the screen" "0" "$rc"
fi

# --- a directory name find would read as part of its expression -----------
# `!`, `(` and a leading dash open find's expression, so the walk would start
# nowhere and report clean (or fail) without reading the directory.
odd="$tmp/odd"
mkdir -p "$odd"
# screen_odd <tool> <name>: screens <name> from inside $odd; sets out and rc.
screen_odd() {
  out="$(cd "$odd" && PATH="$stub:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL="$1" "$SCREEN" -- "$2" 2>&1)"
  rc=$?
}
for name in '!' '(' '-dash'; do
  mkdir -p "$odd/$name"
  printf '%s\n' "$leak" >"$odd/$name/leak.md"
  screen_odd none "$name"
  assert_eq "built-in arm: a directory named $name is walked and its leak found" "1" "$rc"
  assert_contains "built-in arm: the leak under $name is named" "$name/leak.md:1" "$out"
done
# Unprefixed, the readability walk fails on these names and gitleaks would take
# a leading dash as a flag; the stub passes them, so exit 0 means both reached.
for name in '(' '-dash'; do
  screen_odd gitleaks "$name"
  assert_eq "gitleaks arm: a readable directory named $name is scanned, not refused" "0" "$rc"
done
# grep reads a file operand named `-` as standard input.
printf '%s\n' "$leak" >"$odd/-"
screen_odd none '-' </dev/null
assert_eq "built-in arm: a file named - is read, not taken as standard input" "1" "$rc"
chmod 000 "$odd/!/leak.md"
if [ -r "$odd/!/leak.md" ]; then
  echo "ok: gitleaks odd-name unreadable case skipped (the mode did not take effect here)"
else
  screen_odd gitleaks '!'
  assert_eq "gitleaks arm: the readability walk reaches a directory named !" "2" "$rc"
  assert_contains "gitleaks arm: the unreadable file under ! is named" "!/leak.md" "$out"
fi
chmod 644 "$odd/!/leak.md"

if [ "$failures" -ne 0 ]; then
  echo "test-inception-secret-screen-refusals: $failures assertion(s) failed" >&2
  exit 1
fi
echo "test-inception-secret-screen-refusals: all assertions passed"
