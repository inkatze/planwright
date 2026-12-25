#!/bin/bash
# Tests for a prune that is killed or fails part way (scripts/mc-event.sh
# prune): it leaves the marks of one removed event at most, and an event that
# stays keeps its marks. Each case runs with perl on PATH and without it, but
# for the ones about perl itself.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-event-cut.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC2034 # read by the sourced fixture
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-event-cut.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
store=""
cleanup() {
  [ -z "$store" ] || [ ! -d "$store/events" ] || chmod 700 "$store/events" "$store"/marks/*
  rm -rf "$tmp"
}
trap cleanup EXIT
# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

store=$fleet/attention/mission-control/cut
fill() { # fill: forty old events, each with a mark for two targets
  rm -rf "$store"
  mkdir -p "$store/events" "$store/marks/t1" "$store/marks/t2"
  for n in $(seq 10 49); do
    printf '1000\tcut-kind\ts\ttext\n' >"$store/events/e1000.00${n}ab"
    printf 'submitted\n' >"$store/marks/t1/e1000.00${n}ab"
    printf 'submitted\n' >"$store/marks/t2/e1000.00${n}ab"
  done
}
names() { find "$1" -type f -name 'e*' | sed 's,.*/,,' | sort; }
prune_cut() { mc_run mc-event.sh prune --program cut --kind cut-kind --now 5000; }

# The same PATH with no perl on it: a folder of links for each of its folders.
noperl=""
old_ifs=$IFS
IFS=:
for dir in $PATH; do
  [ -d "$dir" ] || continue
  links=$(mktemp -d "$tmp/noperl.XXXXXX") || exit 1
  ln -s "$dir"/* "$links/" 2>/dev/null
  rm -f "$links/perl"
  noperl=$noperl${noperl:+:}$links
done
IFS=$old_ifs
if env PATH="$noperl" /bin/sh -c 'command -v perl' >"$tmp/found"; then
  fail "perl is still found on the PATH meant to lack it"
fi

# A kill after so many removals: perl is killed at the next one, and rm is
# refused from then on.
cut=$tmp/cut
mkdir "$cut"
real_rm=$(command -v rm)
cat >"$cut/rm" <<EOF
#!/bin/sh
echo started >>"$tmp/rm.log"
[ "\$(grep -c . "$tmp/rm.log")" -le "\$CUT_AFTER" ] || exit 1
exec "$real_rm" "\$@"
EOF
chmod +x "$cut/rm"
cat >"$cut/Cut.pm" <<'EOF'
package Cut;
my $n = 0;
*CORE::GLOBAL::unlink = sub {
  kill KILL => $$ if ++$n > $ENV{CUT_AFTER};
  return CORE::unlink(@_ ? @_ : $_);
};
1;
EOF
cuts() { # cuts <label> <PATH>
  bad=""
  some=0
  for after in 1 2 3 4 5 6; do
    fill
    rm -f "$tmp/rm.log"
    PATH="$cut:$2" PERL5OPT="-I$cut -MCut" CUT_AFTER=$after prune_cut
    names "$store/events" >"$tmp/events"
    { names "$store/marks/t1" && names "$store/marks/t2"; } | sort -u >"$tmp/marks"
    left=$(grep -c . "$tmp/events")
    stranded=$(comm -13 "$tmp/events" "$tmp/marks" | grep -c .)
    bare=$(comm -23 "$tmp/events" "$tmp/marks" | grep -c .)
    [ "$RC" -ne 0 ] && [ "$left" -gt 0 ] && [ "$left" -lt 40 ] || bad="$bad; cut after $after: exit $RC with $left of 40 events left $ERR"
    [ "$stranded" -le 1 ] && [ "$bare" -eq 0 ] || bad="$bad; cut after $after: $stranded removed events left marks, $bare kept events lost theirs"
    [ "$stranded" -eq 0 ] || some=1
  done
  # A cut that never fell between an event and its marks would show nothing.
  [ "$some" -eq 1 ] || bad="$bad; no cut fell between an event and its marks"
  if [ -z "$bad" ]; then ok "$1"; else fail "$1${bad}"; fi
}
cuts "a prune killed part way leaves one event's marks at most" "$PATH"
cuts "nor more without perl" "$noperl"

# The script killed on its own. As its first event goes, the perl it started
# finishes that event with its marks and removes no other; while that perl
# still loads, none goes.
cat >"$cut/Orphan.pm" <<'PM'
package Orphan;
sub orphan {
  my $script = getppid;
  kill KILL => $script if $script > 1;
  for (1 .. 100) { last if getppid != $script; select undef, undef, undef, 0.05 }
}
my $n = 0;
*CORE::GLOBAL::unlink = sub {
  orphan() if ++$n == 1 and $ENV{ORPHAN_AT} eq 'unlink';
  return CORE::unlink(@_ ? @_ : $_);
};
# The perl that prunes is the one given arguments.
orphan() if @ARGV and $ENV{ORPHAN_AT} eq 'load';
1;
PM
orphans() { # orphans <label> <unlink|load> <events left>
  fill
  PERL5OPT="-I$cut -MOrphan" ORPHAN_AT=$2 prune_cut
  left=$(names "$store/events" | grep -c .)
  marks=$({ names "$store/marks/t1" && names "$store/marks/t2"; } | grep -c .)
  if [ "$RC" -eq 137 ] && [ "$left" -eq "$3" ] && [ "$marks" -eq $(($3 * 2)) ]; then
    ok "$1"
  else
    fail "$1: $left events and $marks marks left of $3 and $(($3 * 2)) (exit $RC)"
  fi
}
if command -v perl >/dev/null 2>&1; then
  orphans "a prune whose script is killed stops with the event at hand" unlink 39
  orphans "and removes nothing when the script goes while perl loads" load 40
else
  echo "skip: a killed script's perl: no perl here"
fi

# A perl that is there and cannot run is as good as none.
mkdir "$tmp/broken"
printf '#!/bin/sh\nexit 126\n' >"$tmp/broken/perl"
chmod +x "$tmp/broken/perl"
fill
PATH="$tmp/broken:$PATH" prune_cut
left=$(find "$store" -type f | grep -c .)
if [ "$RC" -eq 0 ] && [ "$left" -eq 0 ]; then
  ok "a perl that cannot run leaves the prune to the loop"
else
  fail "a prune beside a perl that cannot run left $left files (exit $RC): $ERR"
fi

# The events folder shut as the removal starts.
shut=$tmp/shut
mkdir "$shut"
for tool in rm perl; do
  real=$(command -v "$tool") || continue
  printf '#!/bin/sh\nchmod 000 "%s"\nexec "%s" "$@"\n' "$store/events" "$real" >"$shut/$tool"
  chmod +x "$shut/$tool"
done
mkdir "$tmp/shut-rm"
cp "$shut/rm" "$tmp/shut-rm/rm"
shuts() { # shuts <label> <PATH>
  fill
  PATH=$2 prune_cut
  if [ -x "$store/events" ]; then
    fail "$1: the events folder was never shut"
    return
  fi
  chmod 700 "$store/events"
  names "$store/events" >"$tmp/events"
  bad=0
  for t in t1 t2; do
    names "$store/marks/$t" >"$tmp/marks"
    cmp -s "$tmp/events" "$tmp/marks" || bad=1
  done
  if [ "$RC" -ne 0 ] && [ "$(grep -c . "$tmp/events")" -eq 40 ] && [ "$bad" -eq 0 ]; then
    ok "$1"
  else
    fail "$1: exit $RC, $(grep -c . "$tmp/events") events and $(grep -c . "$tmp/marks") marks left of 40"
  fi
}
# Whether a mode shuts a folder to this user at all.
modes_hold=1
mkdir "$tmp/closed"
chmod 000 "$tmp/closed"
hermetic_access_denied r "$tmp/closed" || modes_hold=0
chmod 700 "$tmp/closed"
if [ "$modes_hold" -eq 0 ]; then
  echo "skip: a shut events folder: this user reads it all the same"
else
  shuts "events in a folder that cannot be searched keep their marks" "$shut:$PATH"
  shuts "and without perl too" "$tmp/shut-rm:$noperl"
fi

# One target's marks folder that nothing can be removed from: the event's other
# marks go all the same, whichever folder is read first, and the prune stops.
stuck() { # stuck <label> <PATH>
  stuck_bad=""
  for t in t1 t2; do
    fill
    chmod 500 "$store/marks/$t"
    hermetic_access_denied w "$store/marks/$t" || stuck_bad="$stuck_bad; $t could still be written to"
    PATH=$2 prune_cut
    chmod 700 "$store/marks/$t"
    names "$store/events" >"$tmp/events"
    for other in t1 t2; do
      names "$store/marks/$other" >"$tmp/marks"
      stuck_n=$(comm -13 "$tmp/events" "$tmp/marks" | grep -c .)
      stuck_want=0
      [ "$other" != "$t" ] || stuck_want=1
      [ "$stuck_n" -eq "$stuck_want" ] || stuck_bad="$stuck_bad; $t shut: $stuck_n marks of removed events in $other, not $stuck_want"
    done
    [ "$RC" -ne 0 ] && [ "$(grep -c . "$tmp/events")" -eq 39 ] \
      || stuck_bad="$stuck_bad; $t shut: exit $RC with $(grep -c . "$tmp/events") events left"
  done
  if [ -z "$stuck_bad" ]; then ok "$1"; else fail "$1$stuck_bad"; fi
}
if [ "$modes_hold" -eq 0 ]; then
  echo "skip: a marks folder nothing can be removed from: this user removes from it all the same"
else
  stuck "a mark that will not go keeps none of its event's others" "$PATH"
  stuck "nor without perl" "$noperl"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-event-cut: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-event-cut: all passed"
