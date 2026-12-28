#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: how the record is kept and
# compared, whatever is in it.
#
#   g1  of two parts of one name each counts
#   g2  neither verb runs past its time limit
#   g3  a key others can read or write, or that is no key, is not used, and the
#       script alone has the key
#   g4  `ready` tries what a record needs; the scratch lies in the fleet home, and nothing of it stays
#   g5  the record replaces a launch record only
#
# Hermetic but for the host's own managed settings, which the script always
# reads: every other settings folder, plugin and repository is case-local.
# Runs standalone under /bin/bash (bash 3.2).
# shellcheck disable=SC2119 # write takes launch arguments where a case has any
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
LR="$here/../scripts/fleet-launch-record.sh"
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# shellcheck source=tests/lib/fleet-launch-record-fixture.sh
. "$here/lib/fleet-launch-record-fixture.sh"

at=g1
cp -R "$other" "$tmp/second"
printf 'exit 7\n' >"$tmp/second/hooks/h.sh"
cp "$cfg/plugins/installed_plugins.json" "$tmp/installed"
jq -c --arg p "$tmp/second" '.plugins["other@m"] += [{scope:"project",installPath:$p}]' "$tmp/installed" >"$cfg/plugins/installed_plugins.json"
write || fail "g1: the record could not be written"
out=$(lr check) || fail "g1: two installs of one plugin must equal themselves, got: $out"
differs 'plugin other@m' "$other/hooks/h.sh" 'exit 1'
differs 'plugin other@m' "$tmp/second/hooks/h.sh" 'exit 1'
cp "$tmp/installed" "$cfg/plugins/installed_plugins.json"
printf 'ok: g1 of two parts of one name each counts\n'
at=g2

# A git that never answers: only the limit ends it, so the limit is what is
# measured here, and it is this case's own second.
write || fail "g2: the record could not be written"
cp "$state/launch-record" "$tmp/whole"
mkdir "$tmp/slow"
printf '#!/bin/sh\nexec sleep 600\n' >"$tmp/slow/git"
chmod +x "$tmp/slow/git"
path=$PATH
PATH="$tmp/slow:$PATH"
EXTRA_ENV=(PLANWRIGHT_LAUNCH_RECORD_SECONDS=1)
write 2>"$tmp/err"
[ $? = 3 ] || fail "g2: a record past its limit must be exit 3"
grep -q 'within 1s' "$tmp/err" || fail "g2: the limit must be named: $(cat "$tmp/err")"
cmp -s "$tmp/whole" "$state/launch-record" || fail "g2: a record past its limit replaced the one before it"
lr check >"$tmp/out" 2>/dev/null
[ $? = 2 ] || fail "g2: a comparison past its limit must be exit 2: $(cat "$tmp/out")"
PATH=$path
EXTRA_ENV=(PLANWRIGHT_LAUNCH_RECORD_SECONDS=soon)
if write 2>/dev/null; then fail "g2: a limit that is no number was taken"; fi
EXTRA_ENV=(PLANWRIGHT_LAUNCH_RECORD_SECONDS=1234567)
write 2>"$tmp/err"
{ [ $? = 2 ] && grep -q PLANWRIGHT_LAUNCH_RECORD_SECONDS "$tmp/err"; } || fail "g2: a limit of seven digits must be refused by name: $(cat "$tmp/err")"
EXTRA_ENV=(CASE=1)
printf 'ok: g2 neither verb runs past its limit\n'
at=g3

key="$tmp/fleet/launch-record.key"
# no_key <what>: neither verb takes the key as it is.
no_key() {
  write 2>/dev/null
  [ $? = 3 ] || fail "g3: write must refuse $1"
  lr check >/dev/null 2>&1
  [ $? = 2 ] || fail "g3: check must refuse $1"
}
for m in 620 602 640 604; do
  chmod "$m" "$key"
  no_key "a key of mode $m"
done
chmod 600 "$key"
cp "$key" "$tmp/key-aside"
printf '%064d' 0 | tr 0 z >"$key"
no_key 'a key that is no hexadecimal'
{ cut -c1-62 "$tmp/key-aside" | tr -d '\n' && printf '\n\n'; } >"$key"
no_key 'a key cut short'
cp "$tmp/key-aside" "$key"
out=$(lr check) || fail "g3: with the key put back the check must be equal, got: $out"
# Traced by its caller, the script shows the key to nobody.
EXTRA_ENV=(SHELLOPTS=xtrace)
real_sh=$LR
printf '#!/bin/sh\nexec /bin/bash "%s" "$@"\n' "$real_sh" >"$tmp/traced"
LR=$tmp/traced
lr _write --owner o --model m --effort e --planwright 1 -- >"$tmp/trace" 2>&1 || fail "g3: a traced record could not be written: $(tail -n 3 "$tmp/trace")"
out=$(lr _check 2>>"$tmp/trace") || fail "g3: a traced check must be equal, got: $out"
LR=$real_sh
grep -q '^+' "$tmp/trace" || fail "g3: setup: nothing was traced"
! grep -qF "$(cat "$key")" "$tmp/trace" || fail "g3: a trace holds the key"
# The key stays in the script, whatever its caller exports.
mkdir "$tmp/env-of"
printf '#!/bin/sh\nenv >>"%s"\nexec "%s" "$@"\n' "$tmp/children" "$(command -v sort)" >"$tmp/env-of/sort"
chmod +x "$tmp/env-of/sort"
for option in +a -a; do
  printf '#!/bin/sh\nexec /bin/bash %s "%s" "$@"\n' "$option" "$real_sh" >"$tmp/traced"
  EXTRA_ENV=(key_hex=x PATH="$tmp/env-of:$PATH")
  [ "$option" = +a ] || EXTRA_ENV=(PATH="$tmp/env-of:$PATH")
  : >"$tmp/children"
  LR=$tmp/traced
  lr _write --owner o --model m --effort e --planwright 1 -- 2>"$tmp/err" || fail "g3: under $option no record is written: $(tail -n 3 "$tmp/err")"
  out=$(lr _check 2>"$tmp/err") || fail "g3: under $option a check must be equal, got: $out"
  LR=$real_sh
  [ -s "$tmp/children" ] || fail "g3: setup: no child was seen"
  ! grep -qF "$(cat "$key")" "$tmp/children" || fail "g3: under $option the key is not the script's alone"
done
EXTRA_ENV=(CASE=1)
out=$(lr _check 2>/dev/null)
[ "$out" = 'permission environment' ] || fail "g3: a record made under -a must differ in its environment from one without, got: $out"
printf 'ok: g3 only an owner-only key of the right form is used\n'
at=g4

EXTRA_ENV=(TMPDIR="$tmp/no-such-folder")
write || fail "g4: the record needs a scratch folder outside the fleet home"
EXTRA_ENV=(CASE=1)
[ -z "$(find "$tmp/fleet" -name '.launch-record*' -print)" ] || fail "g4: scratch was left behind"
mkdir "$tmp/fleet/.launch-record.abcdef" "$tmp/fleet/.launch-record.ghijkl"
touch -t 202001010000 "$tmp/fleet/.launch-record.abcdef"
write || fail "g4: the record could not be written"
[ ! -e "$tmp/fleet/.launch-record.abcdef" ] || fail "g4: what a killed run left long ago stays"
[ -e "$tmp/fleet/.launch-record.ghijkl" ] || fail "g4: the scratch of a run at work was removed"
is_ready() {
  env -i PATH="$PATH" HOME="$home" PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet" /bin/sh "$LR" ready "$state"
}
is_ready || fail "g4: a record that can be written must be ready"
[ "$(find "$tmp/fleet" -name '.launch-record*' -print)" = "$tmp/fleet/.launch-record.ghijkl" ] || fail "g4: ready left something behind"
for d in "$tmp/fleet" "$state"; do
  chmod 500 "$d"
  if hermetic_access_denied w "$d"; then
    is_ready 2>/dev/null
    [ $? = 3 ] || fail "g4: ready must fail where ${d##*/} cannot be written"
  else
    printf 'skip: g4 %s: the running user writes there anyway\n' "${d##*/}"
  fi
  chmod 700 "$d"
done
(
  trap '' XFSZ
  ulimit -f 0
  is_ready 2>/dev/null
)
[ $? = 3 ] || fail "g4: ready must fail where there is no room for a line"
printf 'ok: g4 the scratch lies in the fleet home and does not stay\n'
at=g5

printf 'made by hand\n' >"$tmp/by-hand"
for how in 'a file that is no launch record' 'a link'; do
  rm -f "$state/launch-record"
  if [ "$how" = 'a link' ]; then
    cp "$tmp/whole" "$tmp/target"
    ln -s "$tmp/target" "$state/launch-record"
  else
    cp "$tmp/by-hand" "$state/launch-record"
  fi
  write 2>/dev/null
  [ $? = 3 ] || fail "g5: write must refuse to replace $how"
done
{ [ -L "$state/launch-record" ] && cmp -s "$tmp/whole" "$tmp/target"; } || fail "g5: the link or what it names was changed"
rm "$state/launch-record"
sed '1s/1$/99/' "$tmp/whole" >"$state/launch-record"
write || fail "g5: a launch record of another format must be replaced"
printf 'ok: g5 the record replaces a launch record only\n'
