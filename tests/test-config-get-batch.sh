#!/bin/bash
# Tests for scripts/config-get.sh --layers over several keys: one read of many
# keys gives each the lines, and together the warnings and the exit code, that
# a read of that key alone gives, for every key the shipped defaults set and
# for files spelled oddly, unreadable, or missing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-config-get-batch.sh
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
cleanup() {
  chmod -R u+rwX "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

shipped=$repo_root/config/defaults.yml
defaults=$tmp/defaults.yml
mlocal=$tmp/local.yml
tracked=$tmp/repo/.claude/planwright.yml
adopter=$tmp/adopter/planwright.yml
mkdir -p "$tmp/repo/.claude" "$tmp/adopter"
# The tracked layer is read only from the toplevel of a git working tree, and
# a run from a git hook inherits the hook's repository selectors.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
git -C "$tmp/repo" init -q || exit 1

# get <out> <key>...: one --layers read, its stdout in <out>, stderr in
# <out>.err and exit code in RC.
get() {
  g_out=$1
  shift
  PLANWRIGHT_CONFIG_DEFAULTS=$defaults PLANWRIGHT_LOCAL_CONFIG=$mlocal \
    PLANWRIGHT_REPO_ROOT=$tmp/repo PLANWRIGHT_ADOPTER_OVERLAY=$tmp/adopter HOME=$tmp \
    PLANWRIGHT_CONFIG_STRICT_OVERLAYS=${STRICT:-} \
    /bin/sh "$repo_root/scripts/config-get.sh" --layers "$@" >"$g_out" 2>"$g_out.err"
  RC=$?
}

# same <label> <key>...: the several-key read against a read of each key. A
# key alone prints its lines bare and exits 3 when no layer sets it; among
# several it prints them behind its name, and is left out when unset. A
# warning about a layer is said once by either read.
same() {
  s_label=$1
  shift
  get "$tmp/many" "$@"
  s_rc=$RC
  : >"$tmp/ones"
  : >"$tmp/ones.err"
  s_want=0
  for s_key in "$@"; do
    get "$tmp/one" "$s_key"
    awk -v k="$s_key" '{ print k "\t" $0 }' "$tmp/one" >>"$tmp/ones"
    cat "$tmp/one.err" >>"$tmp/ones.err"
    case $RC in 0 | 3) ;; *) s_want=$RC ;; esac
  done
  awk '!seen[$0]++' "$tmp/ones.err" >"$tmp/ones.once"
  if ! cmp -s "$tmp/ones" "$tmp/many"; then
    fail "$s_label: the values differ ('<' one key at a time, '>' together)"
    diff "$tmp/ones" "$tmp/many" >&2
  elif ! cmp -s "$tmp/ones.once" "$tmp/many.err"; then
    fail "$s_label: the warnings differ"
    diff "$tmp/ones.once" "$tmp/many.err" >&2
  elif [ "$s_rc" -ne "$s_want" ]; then
    fail "$s_label: exit $s_rc together, $s_want one at a time"
  else
    ok "$s_label"
  fi
}

reset() {
  chmod -R u+rwX "$tmp"
  cp "$repo_root/config/defaults.yml" "$defaults"
  rm -f "$mlocal" "$tracked" "$adopter"
}

# ---------------------------------------------------------------------------
# Every shipped key, with the other layers missing.
# ---------------------------------------------------------------------------
reset
keys=$(sed -n 's/^\([a-z][a-z0-9_]*\):.*/\1/p' "$shipped")
# shellcheck disable=SC2086 # one key per word
set -- $keys
if [ $# -gt 100 ]; then ok "the shipped defaults set $# keys"; else fail "only $# shipped keys were found"; fi
# shellcheck disable=SC2086 # one key per word
same "every shipped key reads the same together as alone" $keys

# ---------------------------------------------------------------------------
# Odd files, in every layer.
# ---------------------------------------------------------------------------
odd_keys="plain twice empty spaces dq sq mixed hash_in hash_after hash_first equals colon tabbed crlf absent prefix prefix_long last"
odd() { # odd <tag>: the odd lines, their values carrying the layer's tag
  printf '# a comment\nplain: %s\ntwice: first-%s\ntwice: second-%s\nempty:\nspaces:    \n' "$1" "$1" "$1"
  printf 'dq: "double %s"\nsq: %ssingle %s%s\nmixed: "it%ss %s"\n' "$1" "'" "$1" "'" "'" "$1"
  printf 'hash_in: a#%s\nhash_after: %s # why\nhash_first: # only %s\nequals: a=b=%s\ncolon: a: %s\n' "$1" "$1" "$1" "$1" "$1"
  printf 'tabbed:\t%s\t\ncrlf: %s\r\nprefix_long: long-%s\nprefix: short-%s\nlast: end-%s' "$1" "$1" "$1" "$1" "$1"
}
reset
odd core >"$defaults"
# shellcheck disable=SC2086 # one key per word
same "a file of odd values reads the same" $odd_keys
expect() { # expect <key> <value>: what the several-key read says of the core
  if grep -qxF -- "$1	core	$2" "$tmp/many"; then ok "$1 reads '$2'"; else fail "$1 does not read '$2'"; fi
}
expect twice first-core
expect empty ""
expect hash_in "a#core"
expect hash_after core
expect equals "a=b=core"
expect crlf core
expect last end-core
if grep -q '^absent' "$tmp/many"; then fail "an unset key has a line"; else ok "an unset key has no line"; fi

odd adopter >"$adopter"
odd tracked >"$tracked"
odd local >"$mlocal"
# shellcheck disable=SC2086 # one key per word
same "the same values in all four layers read the same" $odd_keys
layers=$(awk -F '\t' '$1 == "plain" { print $2 }' "$tmp/many" | sort | tr '\n' ' ')
if [ "$layers" = "adopter core machine-local repo-tracked " ]; then ok "and every layer was read"; else fail "only these layers were read: $layers"; fi
STRICT=1
same "and under the strict reading, for keys spelled once" plain dq sq equals last
unset STRICT

awk '{ printf "%s\r\n", $0 }' "$tracked" >"$tmp/crlf" && cat "$tmp/crlf" >"$tracked"
# shellcheck disable=SC2086 # one key per word
same "a layer with CRLF line ends reads the same" $odd_keys

for layer in "$adopter" "$mlocal" "$tracked"; do
  printf 'nested:\n  - item\n' >>"$layer"
  same "a malformed ${layer#"$tmp/"} gives the same values, warnings and exit" plain empty absent
  if grep -q malformed "$tmp/many.err"; then ok "and is called malformed"; else fail "a malformed ${layer#"$tmp/"} was not noticed"; fi
  : >"$layer"
  same "an empty ${layer#"$tmp/"} reads the same" plain empty absent
  odd again >"$layer"
  chmod 000 "$layer"
  # Root reads what the mode forbids.
  if hermetic_access_denied r "$layer"; then
    same "an unreadable ${layer#"$tmp/"} gives the same values, warnings and exit" plain empty absent
  fi
  chmod 644 "$layer"
  rm -f "$layer"
done

rm -f "$defaults"
same "missing defaults give the same exit" plain twice
odd local >"$mlocal"
same "and the same values from a layer above them" plain twice

if [ "$failures" -ne 0 ]; then
  echo "test-config-get-batch: $failures failure(s)" >&2
  exit 1
fi
echo "test-config-get-batch: all passed"
