#!/bin/bash
# Tests for the plain-folder save when the secret screen cannot vouch for the
# venture (REQ-A1.9, REQ-H1.1): the save stops with exit 2, as a git-backed
# save does, and says in plain words what the screen refused.
#
# The gitleaks arm runs against a stub that flags the screen's self-check
# canary and passes everything else, so the cases hold on a host without
# gitleaks; a closing section repeats the refused-path cases under the real
# one where the host has it. Every fixture is synthetic, in a temporary
# directory.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENTURE="$REPO_ROOT/scripts/inception-venture.sh"

# shellcheck source=tests/lib/inception-fixture.sh
. "$REPO_ROOT/tests/lib/inception-fixture.sh"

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
      echo "FAIL: $1 (expected to find '$2' in: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      echo "FAIL: $1 (did not expect '$2' in: $3)" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}
assert_exists() {
  if [ -e "$2" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (nothing at $2)" >&2
    failures=$((failures + 1))
  fi
}
assert_absent() {
  if [ -e "$2" ] || [ -L "$2" ]; then
    echo "FAIL: $1 (unexpected $2)" >&2
    failures=$((failures + 1))
  else
    echo "ok: $1"
  fi
}

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME"
export PLANWRIGHT_ROOT="$REPO_ROOT"
export PLANWRIGHT_INCEPTION_TODAY=2026-08-20
unset GIT_DIR GIT_WORK_TREE CLAUDE_PLUGIN_ROOT

# Stubs. `nogit` makes every venture below a plain folder wherever the
# temporary directory sits; `gl-ok` passes everything but the canary;
# `gl-broken` passes the canary's self-check and then fails every scan,
# printing a line the save must never repeat; `gl-forged` fails the same way
# with a line wearing the screen's own prefix and an escape byte.
stubs="$tmp/stubs"
mkdir -p "$stubs/nogit" "$stubs/gl-ok" "$stubs/gl-broken" "$stubs/gl-forged"
cat >"$stubs/nogit/git" <<'STUB'
#!/bin/sh
exit 127
STUB
cat >"$stubs/gl-ok/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
exit 0
STUB
cat >"$stubs/gl-broken/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
echo "raw-scanner-output-marker"
echo "inception-venture: Saved"
exit 1
STUB
cat >"$stubs/gl-forged/gitleaks" <<'STUB'
#!/bin/sh
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
case "$*" in *planwright-canary*) exit 7 ;; esac
printf 'inception-secret-screen: forged\033[31mred\n'
exit 1
STUB
chmod 755 "$stubs/nogit/git" "$stubs/gl-ok/gitleaks" "$stubs/gl-broken/gitleaks" \
  "$stubs/gl-forged/gitleaks"

# save <tool> <gitleaks-stub-dir> <venture-dir>: a plain-folder save; sets out
# and rc.
save() {
  out=$(PATH="$stubs/nogit:$2:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL="$1" \
    /bin/sh "$VENTURE" save "$3" "Record the bundle" 2>&1)
  rc=$?
}

# new_venture <name>: a plain folder holding a complete bundle; sets pv.
new_venture() {
  pv="$tmp/ventures/$1"
  mkdir -p "$pv"
  inception_fixture_write "$pv"
}

# A key block, which the built-in rules and gitleaks' both flag. Split
# literals, so no scanner reading this file sees a complete one.
leak_body="MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKq"
leak=$(printf -- '%s\n%s\n%s' "-----BEGIN RSA PRIVATE KEY""-----" "$leak_body" "-----END RSA PRIVATE KEY""-----")

# refused_path_cases <label> <tool> <gitleaks-stub-dir>: the refusals that come
# from what is in, or named as, the venture folder.
refused_path_cases() {
  local label=$1 tool=$2 gl=$3

  # --- control: a readable folder saves ------------------------------------
  new_venture "$label-clean"
  save "$tool" "$gl" "$pv"
  assert_eq "$label: a readable plain folder saves" 0 "$rc"
  assert_contains "$label: the clean save says so" "Saved" "$out"
  assert_exists "$label: the clean save regenerated the export" "$pv/exports/venture.html"

  # --- an unreadable file ---------------------------------------------------
  new_venture "$label-unread"
  printf '%s\n' "$leak" >"$pv/private.md"
  chmod 000 "$pv/private.md"
  if [ -r "$pv/private.md" ]; then
    # Running as root (or on a filesystem ignoring the mode) defeats the setup.
    echo "ok: $label unreadable-file case skipped (the mode did not take effect here)"
  else
    save "$tool" "$gl" "$pv"
    assert_eq "$label: an unreadable file stops the save (exit 2)" 2 "$rc"
    assert_contains "$label: the stop says nothing was saved" "not saved" "$out"
    assert_contains "$label: the stop names the file the screen refused" "cannot read $pv/private.md" "$out"
    assert_not_contains "$label: a stopped save is not reported as saved" "Saved" "$out"
    assert_absent "$label: a stopped save regenerates no export" "$pv/exports/venture.html"
    chmod 644 "$pv/private.md"
    rm -f "$pv/private.md"
    save "$tool" "$gl" "$pv"
    assert_eq "$label: the same folder saves once the file is gone" 0 "$rc"
  fi

  # --- an unwalkable subdirectory -------------------------------------------
  new_venture "$label-locked"
  mkdir -p "$pv/notes"
  printf '%s\n' "$leak" >"$pv/notes/private.md"
  chmod 000 "$pv/notes"
  if [ -r "$pv/notes" ]; then
    echo "ok: $label unwalkable-subdirectory case skipped (the mode did not take effect here)"
  else
    save "$tool" "$gl" "$pv"
    assert_eq "$label: an unwalkable subdirectory stops the save (exit 2)" 2 "$rc"
    assert_contains "$label: the stop says the walk was incomplete" "could not walk all of $pv" "$out"
    assert_not_contains "$label: an unwalked folder is not reported as saved" "Saved" "$out"
  fi
  chmod 755 "$pv/notes"

  # --- the venture path is a symbolic link to a directory -------------------
  new_venture "$label-real"
  ln -s "$pv" "$tmp/ventures/$label-link"
  save "$tool" "$gl" "$tmp/ventures/$label-link"
  assert_eq "$label: a venture named through a link stops the save (exit 2)" 2 "$rc"
  assert_contains "$label: the stop says what the path is" "symbolic link to a directory" "$out"
  assert_contains "$label: the stop names the way forward" "name the directory itself" "$out"
  assert_not_contains "$label: a linked venture is not reported as saved" "Saved" "$out"

  # --- a hostile file name never reaches the terminal raw -------------------
  new_venture "$label-hostile"
  esc="$(printf '\033')"
  printf '%s\n' "$leak" >"$pv/no${esc}[31mte.md"
  chmod 000 "$pv/no${esc}[31mte.md"
  if [ -r "$pv/no${esc}[31mte.md" ]; then
    echo "ok: $label hostile-name case skipped (the mode did not take effect here)"
  else
    save "$tool" "$gl" "$pv"
    assert_eq "$label: a hostile unreadable name still stops the save" 2 "$rc"
    assert_not_contains "$label: the escape byte is stripped from the stop" "$esc" "$out"
    assert_contains "$label: the printable part of the name survives" "31mte.md" "$out"
  fi

  # --- a finding is still a finding, and its value stays out of the output --
  new_venture "$label-leak"
  printf '%s\n' "$leak" >"$pv/leak.md"
  if [ "$label" = "gitleaks stub" ]; then
    echo "ok: $label finding control skipped (the stub flags only the canary)"
  else
    save "$tool" "$gl" "$pv"
    assert_eq "$label: a credential is still flagged (exit 1)" 1 "$rc"
    assert_contains "$label: the flag says why in plain words" "credential" "$out"
    assert_not_contains "$label: the flagged value is never printed" "$leak_body" "$out"
  fi
}

refused_path_cases "built-in" none "$stubs/gl-ok"
refused_path_cases "gitleaks stub" gitleaks "$stubs/gl-ok"

# --- environment causes -----------------------------------------------------

# The fixed lines a stop adds when the screen fails without a reason: the
# install hint when the screen file is missing or unreadable, the neutral line
# otherwise.
install_hint_line="the screen gave no reason; check the planwright install"
neutral_line="the screen gave no reason of its own"

# A gitleaks that cannot scan: the save stops, and only the screen's own
# reason is passed on, never the scanner's raw output.
new_venture broken-scanner
save gitleaks "$stubs/gl-broken" "$pv"
assert_eq "a gitleaks that cannot scan stops the save (exit 2)" 2 "$rc"
assert_contains "the stop names the scanner failure" "gitleaks could not screen a requested path" "$out"
assert_not_contains "the scanner's raw output is not repeated" "raw-scanner-output-marker" "$out"
assert_not_contains "a line the scanner printed cannot pose as the helper's" "inception-venture: Saved" "$out"
assert_not_contains "a screen that gives its reason gets no install hint" "$install_hint_line" "$out"
assert_not_contains "a screen that gives its reason gets no neutral line" "$neutral_line" "$out"
assert_absent "a save stopped by the scanner regenerates no export" "$pv/exports/venture.html"

# A line that passes the reason filter still reaches the terminal without its
# control bytes.
new_venture forged-reason
save gitleaks "$stubs/gl-forged" "$pv"
assert_eq "a scanner failure behind a prefixed line stops the save (exit 2)" 2 "$rc"
assert_not_contains "a passed-on reason line carries no escape byte" "$(printf '\033')" "$out"

# A bad tool choice.
new_venture bad-tool
save bogus "$stubs/gl-ok" "$pv"
assert_eq "an unknown PLANWRIGHT_SECRET_SCREEN_TOOL stops the save (exit 2)" 2 "$rc"
assert_contains "the stop names the allowed values" "must be auto, gitleaks, or none" "$out"
assert_not_contains "a save with no usable screen is not reported as saved" "Saved" "$out"

# A missing gitleaks config: an install copy without config/, so the screen
# refuses before it scans anything.
inst="$tmp/install"
mkdir -p "$inst/scripts"
cp "$REPO_ROOT/scripts/inception-venture.sh" "$REPO_ROOT/scripts/inception-secret-screen.sh" \
  "$REPO_ROOT/scripts/echo-safety.sh" "$inst/scripts/"
new_venture no-config
out=$(PATH="$stubs/nogit:$stubs/gl-ok:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks \
  /bin/sh "$inst/scripts/inception-venture.sh" save "$pv" "Record the bundle" 2>&1)
rc=$?
assert_eq "a missing gitleaks config stops the save (exit 2)" 2 "$rc"
assert_contains "the stop names the missing config" "gitleaks config is missing" "$out"
assert_not_contains "a save with no rules to screen by is not reported as saved" "Saved" "$out"
# The same install with the built-in screen chosen is the way forward.
out=$(PATH="$stubs/nogit:$stubs/gl-ok:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=none \
  /bin/sh "$inst/scripts/inception-venture.sh" save "$pv" "Record the bundle" 2>&1)
rc=$?
assert_eq "the built-in screen still saves on that install, as a control" 0 "$rc"
assert_contains "the control save says so" "Saved" "$out"

# A screen that fails without giving a reason: the stop adds one fixed line,
# pointing at the install only when the screen file is missing from it.

# no_reason_case <label> <install-dir> <expected-line> <absent-line> [tmpdir]:
# a save through that install copy, with TMPDIR overridden when given.
no_reason_case() {
  new_venture "no-reason-$1"
  out=$(PATH="$stubs/nogit:$stubs/gl-ok:$PATH" PLANWRIGHT_SECRET_SCREEN_TOOL=none \
    TMPDIR="${5:-${TMPDIR:-/tmp}}" \
    /bin/sh "$2/scripts/inception-venture.sh" save "$pv" "Record the bundle" 2>&1)
  rc=$?
  assert_eq "$1: a screen that gives no reason stops the save (exit 2)" 2 "$rc"
  assert_contains "$1: the stop says the screen could not check the venture" "could not check every file" "$out"
  assert_contains "$1: the stop adds its fixed line" "$3" "$out"
  assert_not_contains "$1: the stop adds no other fixed line" "$4" "$out"
  assert_not_contains "$1: a stopped save is not reported as saved" "Saved" "$out"
  assert_absent "$1: a stopped save regenerates no export" "$pv/exports/venture.html"
}

missing="$tmp/install-missing-screen"
mkdir -p "$missing/scripts"
cp "$REPO_ROOT/scripts/inception-venture.sh" "$REPO_ROOT/scripts/echo-safety.sh" "$missing/scripts/"
no_reason_case "missing screen" "$missing" "$install_hint_line" "$neutral_line"

# A screen file present but unreadable is as broken an install as a missing
# one. Root reads it anyway, so the case only runs unprivileged.
if [ "$(id -u)" -ne 0 ]; then
  unreadable="$tmp/install-unreadable-screen"
  mkdir -p "$unreadable/scripts"
  cp "$REPO_ROOT/scripts/inception-venture.sh" "$REPO_ROOT/scripts/inception-secret-screen.sh" \
    "$REPO_ROOT/scripts/echo-safety.sh" "$unreadable/scripts/"
  chmod 000 "$unreadable/scripts/inception-secret-screen.sh"
  no_reason_case "unreadable screen" "$unreadable" "$install_hint_line" "$neutral_line"
  chmod 644 "$unreadable/scripts/inception-secret-screen.sh"
fi

killed="$tmp/install-killed-screen"
mkdir -p "$killed/scripts"
cp "$REPO_ROOT/scripts/inception-venture.sh" "$REPO_ROOT/scripts/echo-safety.sh" "$killed/scripts/"
printf '#!/bin/sh\necho "stray output that is not a reason" >&2\nkill -9 $$\n' \
  >"$killed/scripts/inception-secret-screen.sh"
no_reason_case "killed screen" "$killed" "$neutral_line" "$install_hint_line"
assert_not_contains "killed screen: its unprefixed output is not passed on" "stray output that is not a reason" "$out"

# A screen that cannot make its scratch directory exits without a reason too;
# the install is fine, so the stop must not blame it.
no_reason_case "unusable TMPDIR" "$inst" "$neutral_line" "$install_hint_line" "$tmp/no-such-dir"

# --- the real gitleaks, where the host has it -------------------------------
if command -v gitleaks >/dev/null 2>&1; then
  refused_path_cases "real gitleaks" gitleaks "$tmp/no-stub"
else
  echo "ok: real-gitleaks cases skipped (gitleaks is not installed here)"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-inception-venture-plain-screen: $failures assertion(s) failed" >&2
  exit 1
fi
echo "test-inception-venture-plain-screen: all assertions passed"
