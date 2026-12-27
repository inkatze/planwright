#!/bin/bash
# Tests for scripts/fleet-launch-record.sh: how the record is kept and
# compared, whatever is in it.
#
#   g1  of two parts of one name each counts
#   g2  neither verb runs past its time limit
#   g3  a key others can read or write, or that is no key, is not used
#   g4  the scratch lies in the fleet home, and nothing of it stays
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
