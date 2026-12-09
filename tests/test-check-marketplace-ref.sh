#!/bin/bash
# Tests for scripts/check-marketplace-ref.sh — the marketplace entry for the
# repository's own plugin follows the `release` ref, so a marketplace install
# never delivers unreleased main (universal-binary REQ-B1.9).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-marketplace-ref.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
repo_root=$(cd "$here/.." && pwd)
GUARD="$repo_root/scripts/check-marketplace-ref.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

[ -f "$GUARD" ] || {
  echo "FAIL: scripts/check-marketplace-ref.sh missing" >&2
  exit 1
}

tmp=$(mktemp -d) || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT

run_guard() {
  OUT=$(/bin/bash "$GUARD" "$@" 2>&1)
  RC=$?
}
expect_rc() {
  if [ "$RC" -eq "$2" ]; then
    ok "$1 (exit $2)"
  else
    fail "$1: expected exit $2, got $RC"
    printf '%s\n' "----- output -----" "$OUT" "------------------" >&2
  fi
}
expect_out() {
  case "$OUT" in
    *"$2"*) ok "$1" ;;
    *)
      fail "$1: output lacks '$2'"
      printf '%s\n' "----- output -----" "$OUT" "------------------" >&2
      ;;
  esac
}

# fixture <name> <source-json>: a tree whose plugin is `fixture` and whose
# marketplace lists it with the given source, beside an unrelated entry that
# follows another ref and must not be judged.
fixture() {
  mkdir -p "$tmp/$1/.claude-plugin"
  printf '{ "name": "fixture", "version": "1.0.0" }\n' >"$tmp/$1/.claude-plugin/plugin.json"
  cat >"$tmp/$1/.claude-plugin/marketplace.json" <<EOF
{
  "name": "fixture",
  "owner": { "name": "Test" },
  "plugins": [
    { "name": "other", "source": { "source": "github", "repo": "example/other", "ref": "main" } },
    { "name": "fixture", "source": $2 }
  ]
}
EOF
}

# REQ-B1.9: the repository's own entry passes, and the check runs in CI's lint
# job.
run_guard
expect_rc "REQ-B1.9: the repository's marketplace entry follows the release ref" 0
expect_out "the clean report names the ref followed" "follows 'release'"
if awk '/^\[/{c=0} /^\[tasks\."check:non-test"\]$/{c=1} c && /"check:marketplace-ref"/{f=1} END{exit !f}' "$repo_root/mise.toml"; then
  ok "REQ-B1.9: check:marketplace-ref is a dependency of check:non-test"
else
  fail "REQ-B1.9: check:marketplace-ref is not wired into mise.toml's check:non-test task"
fi

fixture good '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release" }'
run_guard "$tmp/good"
expect_rc "REQ-B1.9: an entry at the release ref passes" 0

fixture github '{ "source": "github", "repo": "example/fixture", "ref": "release" }'
run_guard "$tmp/github"
expect_rc "REQ-B1.9: the release ref passes in the github source form too" 0

# The install smoke adds a scratch marketplace, not the shipped one, so the
# documented `<plugin>@<plugin>` install is held here: a marketplace renamed
# away from its plugin fails.
fixture renamed '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release" }'
sed 's/"name": "fixture",$/"name": "renamed",/' "$tmp/renamed/.claude-plugin/marketplace.json" >"$tmp/renamed.json" \
  && mv "$tmp/renamed.json" "$tmp/renamed/.claude-plugin/marketplace.json"
run_guard "$tmp/renamed"
expect_rc "a marketplace whose name is not its plugin's fails" 1
expect_out "the marketplace's own name is named" "marketplace is named 'renamed'"

fixture unnamed '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release" }'
sed '/^  "name": "fixture",$/d' "$tmp/unnamed/.claude-plugin/marketplace.json" >"$tmp/unnamed.json" \
  && mv "$tmp/unnamed.json" "$tmp/unnamed/.claude-plugin/marketplace.json"
run_guard "$tmp/unnamed"
expect_rc "a marketplace with no name fails" 1
expect_out "the missing name is named as empty" "marketplace is named ''"

# REQ-B1.9: no ref.
fixture relative '"./"'
run_guard "$tmp/relative"
expect_rc "REQ-B1.9: a relative source, which carries no ref, fails" 1
expect_out "the relative source's missing ref is named" "names no ref"
case $OUT in
  *'give its source "ref"'*) fail "a relative source, a string, is told to take a \"ref\" key it cannot hold" ;;
  *) ok "a relative source is not told to take a \"ref\" key" ;;
esac
expect_out "a relative source is told to become a git source at the release ref" "git source object (\"url\" or \"github\") with \"ref\": \"release\""

fixture noref '{ "source": "url", "url": "https://example.invalid/fixture.git" }'
run_guard "$tmp/noref"
expect_rc "REQ-B1.9: a git source with no ref, which follows the default branch, fails" 1
expect_out "the git source's missing ref is named" "names no ref"

fixture nullref '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": null }'
run_guard "$tmp/nullref"
expect_rc "a null ref is no ref" 1

# REQ-B1.9: another ref.
fixture main '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "main" }'
run_guard "$tmp/main"
expect_rc "REQ-B1.9: an entry at another ref fails" 1
expect_out "the other ref is named" "ref 'main'"

fixture tag '{ "source": "github", "repo": "example/fixture", "ref": "v1.0.0" }'
run_guard "$tmp/tag"
expect_rc "REQ-B1.9: an entry pinned to a tag name fails" 1

fixture prefix '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release/1.x" }'
run_guard "$tmp/prefix"
expect_rc "a ref that only starts with the release ref's name fails" 1

# REQ-B1.9: a commit pinned beside the ref is what an install checks out, so
# the entry no longer follows the branch.
fixture pinned '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release", "sha": "0123456789abcdef0123456789abcdef01234567" }'
run_guard "$tmp/pinned"
expect_rc "REQ-B1.9: an entry at the release ref that also pins a commit fails" 1
expect_out "the commit pin is named" "pins a commit"

# A source whose kind is an empty string is still judged by its ref.
fixture emptykind '{ "source": "", "url": "https://example.invalid/fixture.git" }'
run_guard "$tmp/emptykind"
expect_rc "a source with an empty kind and no ref fails" 1
expect_out "the empty kind's missing ref is named" "names no ref"

# The entry judged is the plugin's own; a marketplace without one fails.
fixture absent '"./"'
printf '{ "name": "elsewhere", "version": "1.0.0" }\n' >"$tmp/absent/.claude-plugin/plugin.json"
run_guard "$tmp/absent"
expect_rc "a marketplace with no entry for the plugin fails" 1
expect_out "the plugin with no entry is named" "no entry for the plugin 'elsewhere'"

# Another plugin's entry at the release ref does not stand in for the
# plugin's own.
fixture borrowed '"./"'
cat >"$tmp/borrowed/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "fixture",
  "plugins": [
    { "name": "other", "source": { "source": "github", "repo": "example/other", "ref": "release" } },
    { "name": "fixture", "source": "./" }
  ]
}
EOF
run_guard "$tmp/borrowed"
expect_rc "another plugin's entry at the release ref does not pass the plugin's own" 1

# A second entry for the plugin cannot hide behind a good one.
fixture twice '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release" }'
cat >"$tmp/twice/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "fixture",
  "plugins": [
    { "name": "fixture", "source": { "source": "github", "repo": "example/fixture", "ref": "release" } },
    { "name": "fixture", "source": "./" }
  ]
}
EOF
run_guard "$tmp/twice"
expect_rc "a second entry for the plugin with no ref fails" 1

# A control byte in a ref reaches the terminal stripped.
fixture control '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "ma\u001b[31min" }'
run_guard "$tmp/control"
expect_rc "a ref carrying a control byte fails" 1
case $OUT in
  *"$(printf '\033')"*) fail "the control byte reached the output" ;;
  *) ok "the control byte is stripped from the output" ;;
esac

# A ref cannot span lines to pass for an entry at the release ref.
fixture spanning '{ "source": "url", "url": "https://example.invalid/fixture.git", "ref": "release\nurl\trelease" }'
run_guard "$tmp/spanning"
expect_rc "a ref spanning two lines that each read as the release ref fails" 1

# Unreadable input is never a clean report.
fixture broken '"./"'
printf '{ not json\n' >"$tmp/broken/.claude-plugin/marketplace.json"
run_guard "$tmp/broken"
expect_rc "a marketplace manifest that is not JSON is an input error" 2

fixture blank '"./"'
printf '  \n' >"$tmp/blank/.claude-plugin/marketplace.json"
run_guard "$tmp/blank"
expect_rc "an empty marketplace manifest is an input error, not a missing entry" 2

fixture scalar '"./"'
printf '"text"\n' >"$tmp/scalar/.claude-plugin/marketplace.json"
run_guard "$tmp/scalar"
expect_rc "a marketplace manifest holding no JSON object is an input error" 2

mkdir -p "$tmp/empty"
run_guard "$tmp/empty"
expect_rc "a tree with no manifests is an input error" 2

fixture noname '"./"'
printf '{ "version": "1.0.0" }\n' >"$tmp/noname/.claude-plugin/plugin.json"
run_guard "$tmp/noname"
expect_rc "a plugin manifest with no name is an input error" 2

run_guard "$tmp/nope"
expect_rc "a directory that does not exist is a usage error" 2
run_guard "$tmp/good" extra
expect_rc "a second argument is a usage error" 2

if [ "$failures" -ne 0 ]; then
  echo "test-check-marketplace-ref: $failures failure(s)" >&2
  exit 1
fi
echo "test-check-marketplace-ref: all passed"
