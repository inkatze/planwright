#!/bin/bash
# Tests for the combined reads one panel digest makes instead of several: each
# says exactly what the reads it stands for say.
#   scripts/mc-program.sh fields          a `get` per field
#   scripts/mc-snapshot.sh list --map     `list` reading the map itself
#   scripts/fleet-attention.sh queue --split    --tally, then --items
#   scripts/mc-merge-ready.sh count --commands  `count`, then `commands`
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-panel-reads.sh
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
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-snapshot-fixture.sh
. "$here/lib/mc-snapshot-fixture.sh"

T=$(date +%s)
runtime=$fleet/mission-control/alpha
setup

# ---------------------------------------------------------------------------
# fields
# ---------------------------------------------------------------------------
want=""
for f in home sources repositories; do
  mc_run mc-program.sh get alpha "$f"
  expect_rc "get $f" 0
  want="$want${want:+
}resolved${tab}$f
$(printf '%s\n' "$OUT" | sed "s/^/$f$tab/")"
done
mc_run mc-program.sh fields alpha home sources repositories
expect_rc "fields" 0
expect_eq "each field's lines are what get prints for it" "$want"

cp "$tracked" "$tmp/tracked"
printf 'program_alpha_home: relative/path\n' >>"$tracked"
mc_run mc-program.sh get alpha home
if [ "$RC" -ne 0 ] || [ -n "$ERR" ]; then ok "a relative home fails or warns in get"; else fail "a relative home is taken by get"; fi
mc_run mc-program.sh fields alpha home sources
expect_rc "fields with one field that does not resolve" 0
expect_no_out "that field is left out" "home$tab"
expect_out "and the other is there" "resolved${tab}sources"
cat "$tmp/tracked" >"$tracked"

mc_run mc-program.sh fields ghost home
expect_rc "fields for a program that is not configured" 3
expect_eq "prints no field" ""
mc_run mc-program.sh fields alpha nonsense
expect_rc "an unknown field is a usage error" 2
mc_run mc-program.sh fields 'al/pha' home
expect_rc "and so is an invalid program name" 2

# A copy whose `fields` is cut short: what it printed first is no answer.
mkdir "$tmp/cut"
cp -R "$repo_root/scripts" "$repo_root/config" "$tmp/cut/"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
stage_shell_bodies "$tmp/cut"
mv "$tmp/cut/scripts/mc-program.sh" "$tmp/cut/scripts/mc-program-whole.sh"
cat >"$tmp/cut/scripts/mc-program.sh" <<'EOF'
#!/bin/bash
whole=${0%/*}/mc-program-whole.sh
[ "$1" = fields ] || exec /bin/bash "$whole" "$@"
/bin/bash "$whole" "$@" | head -n 5
exit 143
EOF
drawn() { # drawn <scripts>: the digest's source rows and what it could not read
  mc_env /bin/bash "$1/mc-panel.sh" digest --program alpha --target mc-alpha --now "$T" 2>/dev/null | grep -E '^(source|unreadable)'
}
want=$(drawn "$repo_root/scripts")
OUT=$(drawn "$tmp/cut/scripts")
expect_eq "a digest takes nothing from a fields read that failed" "$want"
OUT=$want
expect_out "and has every source to say" "source${tab}designs"

# ---------------------------------------------------------------------------
# list --map
# ---------------------------------------------------------------------------
mkdir -p "$runtime/snapshots"
printf 'format\t1\nsource\tforge\ntaken\t%s\n' $((T - 30)) >"$runtime/snapshots/forge"
mc_run mc-snapshot.sh list --program alpha --now "$T"
expect_rc "list" 0
expect_out "a taken snapshot has its age" "code-state${tab}forge${tab}snapshot${tab}30"
want=$OUT
mc_run mc-program.sh get alpha sources
map=$OUT
mc_run mc-snapshot.sh list --program alpha --now "$T" --map "$map"
expect_rc "list with the map given" 0
expect_eq "says the same" "$want"
mc_run mc-snapshot.sh list --program alpha --now "$T" --map ""
expect_eq "an empty map is read, not taken as no source" "$want"
mc_run mc-snapshot.sh check --program alpha --map "$map"
expect_rc "only list takes a map" 2
# The header read in the shell keeps to what the format test takes.
for case in "format${tab}1${tab}more:30" "format${tab}1x:-" "format 1:-" "format${tab}2:-"; do
  printf '%s\nsource\tforge\ntaken\t%s\tmore\n' "${case%:*}" $((T - 30)) >"$runtime/snapshots/forge"
  mc_run mc-snapshot.sh list --program alpha --now "$T"
  expect_out "a first line '${case%:*}' gives the age ${case##*:}" "code-state${tab}forge${tab}snapshot${tab}${case##*:}"
done
printf 'format\t1\nsource\tforge\nrow\ntaken\t%s\n' $((T - 30)) >"$runtime/snapshots/forge"
mc_run mc-snapshot.sh list --program alpha --now "$T"
expect_out "a time out of its place gives none" "code-state${tab}forge${tab}snapshot${tab}-"

# ---------------------------------------------------------------------------
# queue --split
# ---------------------------------------------------------------------------
split() { # split <label>
  mc_run fleet-attention.sh queue --tally
  sp_want=$OUT
  mc_run fleet-attention.sh queue --items
  sp_want="$sp_want${OUT:+
}$OUT"
  mc_run fleet-attention.sh queue --split
  expect_rc "$1: queue --split" 0
  expect_eq "$1: the counts, then the items" "$sp_want"
}
mkdir -p "$fleet/attention"
split "no store"
{
  printf 'w-one\tflight:x\tawaiting-input\t%s\tnormal\t\t\tq\tWhich one?\ta|b\n' "$T"
  printf 'w-two\tflight:x\tawaiting-input\t%s\t\t\t\t\tpermission\n' "$T"
  printf 'w-three\tflight:x\tworking\t%s\n' "$T"
  printf 'w-four\tflight:x\tawaiting-input\t%s\tnormal\t\t\tq\tAnd now?\ta|b\n' "$T"
} >"$fleet/attention/state"
split "two questions and a permission prompt"
expect_out "both questions are counted" "operator${tab}2"
expect_out "and the prompt apart" "approvals${tab}1"
mc_run fleet-attention.sh queue --split --items
expect_rc "--split and --items are exclusive" 2
rm "$fleet/attention/state"
mkdir "$fleet/attention/state"
mc_run fleet-attention.sh queue --split
if [ "$RC" -ne 0 ] && [ -z "$OUT" ]; then ok "a store that cannot be read gives no count"; else fail "an unreadable store gave '$OUT' (exit $RC)"; fi
rmdir "$fleet/attention/state"

# ---------------------------------------------------------------------------
# count --commands
# ---------------------------------------------------------------------------
both() { # both <label>
  mc_run mc-merge-ready.sh count --program alpha
  bo_want=$OUT
  mc_run mc-merge-ready.sh commands --program alpha --now "$T"
  bo_want="$bo_want${OUT:+
}$OUT"
  mc_run mc-merge-ready.sh count --commands --program alpha --now "$T"
  expect_rc "$1: count --commands" 0
  expect_eq "$1: the count, then the commands" "$bo_want"
}
head40=0123456789abcdef0123456789abcdef01234567
ready() { printf 'state\t%s\t%s\nacme/web#7\t%s|x\tready\t1\tsquash\t-\tdemo/1\nacme/web#8\tk\tready\t1\tsquash\t-\t-\nacme/web#9\t%s|x\tnot-ready\t1\t-\tno\t-\n' "$1" "$2" "$head40" "$head40"; }
both "no store"
ready ok "$T" >"$runtime/merge-ready.tsv"
both "a fresh store"
expect_out "two are ready" "2${tab}all"
expect_out "and the well-formed one has its command" "ready${tab}acme/web#7${tab}"
ready stale "$T" >"$runtime/merge-ready.tsv"
both "a store the last judgment did not finish"
ready ok $((T - 7200)) >"$runtime/merge-ready.tsv"
both "an old store"
mc_run mc-merge-ready.sh count --program alpha --now "$T"
expect_rc "a plain count still takes no clock" 2
mc_run mc-merge-ready.sh list --commands --program alpha
expect_rc "only count takes --commands" 2
sed 's/forge:snapshot/forge:cited/' "$tmp/tracked" >"$tracked"
ready ok "$T" >"$runtime/merge-ready.tsv"
both "no code-state snapshot"
expect_eq "counts nothing and has no command" "0${tab}all"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-panel-reads: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-panel-reads: all passed"
