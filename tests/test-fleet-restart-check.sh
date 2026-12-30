#!/bin/bash
# Tests for scripts/fleet-restart-check.sh: the record a restart takes before
# the stop and compares after the resume.
#
#   k1  nothing changed, an index refresh and a longer conversation: no
#       difference; the record holds each process with its start
#   k2  a changed, new, removed or no longer changed file, a mode, a link, the
#       index, the head, the branch and the conversation's start are each named
#   k3  neither verb writes to the worktree
#   k4  what cannot be recorded fails: a gone process, an unreadable file, no
#       conversation, no room, and a record past its time limit
#   k5  a record cut short is never compared with; a plain folder is recorded
#   k6  a comparison that cannot be written down is an error, never `no
#       difference`
#   k7  a name that starts with a dash is recorded like any other
#   k8  a folder that is there already is refused and left as it is
#   k9  a program the worktree's own git configuration names never runs, and a
#       file under its filter still counts
#   k10 a folder inside a repository git cannot read is no plain folder
#
# Hermetic; runs standalone under /bin/bash (bash 3.2).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
RC="$here/../scripts/fleet-restart-check.sh"
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
[ -r "$RC" ] || fail "scripts/fleet-restart-check.sh missing"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/restart-check.XXXXXX") || fail "no scratch directory"
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot canonicalize the scratch directory"
trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

wt="$tmp/wt"
conv="$tmp/c.jsonl"
g() { git -C "$wt" -c user.name=t -c user.email=t@example.invalid "$@"; }
git -c init.defaultBranch=main init -q "$wt" || fail "cannot create the repository"
printf 'ignored\n' >"$wt/.gitignore"
printf 'one\n' >"$wt/tracked"
printf 'two\n' >"$wt/other"
printf 'three\n' >"$wt/staged"
{ g add -A && g commit -qm start; } || fail "cannot commit"
printf 'changed\n' >"$wt/tracked"
printf 'new\n' >"$wt/new file"
printf 'x\n' >"$wt/ignored"
printf 'staged change\n' >"$wt/staged"
g add staged
ln -s target "$wt/link"
printf '{"type":"user"}\n' >"$conv"

take() {
  rm -rf "$tmp/rec"
  /bin/sh "$RC" take "$tmp/rec" "$wt" "$conv" "$@"
}
compare() { /bin/sh "$RC" compare "$tmp/rec" "$wt" "$conv"; }

# listing: every path, content and time under the worktree, git's folder too.
listing() {
  (cd "$wt" && find . -type f -exec cksum {} + && find . -newer "$tmp/mark" -print) | sort
}

: >"$tmp/mark"
before=$(listing)
take "$$" || fail "k1: the record could not be taken"
[ "$(cut -f1 "$tmp/rec/processes")" = "$$" ] && [ -n "$(cut -f2 "$tmp/rec/processes")" ] \
  || fail "k1: the record must name the process with its start: $(cat "$tmp/rec/processes")"
out=$(compare) && [ -z "$out" ] || fail "k1: nothing changed, yet: $out"
[ "$(listing)" = "$before" ] || fail "k3: the record or the comparison wrote to the worktree"
printf 'ok: k3 neither verb writes to the worktree\n'
touch "$wt/other"
g update-index --refresh >/dev/null 2>&1
printf '{"type":"assistant"}\n' >>"$conv"
printf 'y\n' >"$wt/ignored"
out=$(compare) && [ -z "$out" ] || fail "k1: a refresh, an ignored file and a longer conversation must be no difference: $out"
printf 'ok: k1 what only refreshed or grew is no difference\n'

# named <expected lines, sorted>: compare must exit 1 and print these.
named() {
  nm_out=$(compare)
  nm_rc=$?
  [ "$nm_rc" = 1 ] || fail "k2: expected a difference ($1), got exit $nm_rc: $nm_out"
  [ "$(printf '%s\n' "$nm_out" | sort | tr '\n' ',')" = "$1" ] || fail "k2: expected '$1', got '$nm_out'"
}
printf 'again\n' >"$wt/tracked"
named 'the file tracked,'
printf 'one\n' >"$wt/tracked"
named 'the file tracked,'
printf 'changed\n' >"$wt/tracked"
printf 'z\n' >"$wt/other"
printf 'z\n' >"$wt/unseen"
named 'the file other,the file unseen,'
rm "$wt/unseen"
rm "$wt/other"
named 'the file other,'
printf 'two\n' >"$wt/other"
chmod +x "$wt/new file"
named 'the file new file,'
chmod -x "$wt/new file"
rm "$wt/link" && ln -s elsewhere "$wt/link"
named 'the file link,'
rm "$wt/link" && ln -s target "$wt/link"
g add 'new file'
named 'the file new file,the index,'
g reset -q -- 'new file'
out=$(compare) || fail "k2: with everything put back there must be no difference: $out"
g branch -q side && g symbolic-ref HEAD refs/heads/side
named 'the branch,'
g symbolic-ref HEAD refs/heads/main
cp "$conv" "$tmp/conv-aside"
printf '{"type":"USER"}\n{"type":"assistant"}\n' >"$conv"
named 'the start of the conversation file,'
: >"$conv"
named 'the start of the conversation file,'
rm "$conv"
named 'the start of the conversation file,'
mv "$tmp/conv-aside" "$conv"
g commit -qm more --allow-empty -o -- 2>/dev/null || g commit -qm more
out=$(compare)
case ",$(printf '%s' "$out" | tr '\n' ',')," in
  *',the head,'*) ;;
  *) fail "k2: a new commit must name the head, got: $out" ;;
esac
printf 'ok: k2 each difference is named\n'

take || fail "k6: setup: the record could not be taken"
printf 'once more\n' >"$wt/tracked"
(
  trap '' XFSZ
  ulimit -f 0
  compare 2>/dev/null
)
rc=$?
[ "$rc" = 3 ] || fail "k6: with no room for the comparison it must be exit 3, got $rc"
printf 'changed\n' >"$wt/tracked"
take || fail "k6: setup: the record could not be taken"
mkdir "$tmp/failing"
# The first digest asked for is the conversation's, and it is the one that fails.
for h in sha256sum shasum; do
  real=$(command -v "$h") || continue
  printf '#!/bin/sh\nif [ -e "%s" ]; then rm "%s"; exit 1; fi\nexec "%s" "$@"\n' "$tmp/once" "$tmp/once" "$real" >"$tmp/failing/$h"
  chmod +x "$tmp/failing/$h"
done
: >"$tmp/once"
PATH="$tmp/failing:$PATH" compare >/dev/null 2>&1
rc=$?
[ ! -e "$tmp/once" ] || fail "k6: setup: no digest was asked for"
[ "$rc" = 3 ] || fail "k6: a digest that fails must be exit 3, got $rc"
mkdir "$tmp/no-tr"
# shellcheck disable=SC2016 # expanded by the shim it writes
printf '#!/bin/sh\n[ "${2-}" != "?" ] || exit 1\nexec "%s" "$@"\n' "$(command -v tr)" >"$tmp/no-tr/tr"
chmod +x "$tmp/no-tr/tr"
PATH="$tmp/no-tr:$PATH" take 2>/dev/null
[ $? = 3 ] || fail "k6: a name that cannot be written down must be exit 3"
take || fail "k6: setup: the record could not be taken"
printf 'ok: k6 a comparison with no room is no clean one\n'

planted="$tmp/planted"
printf '#!/bin/sh\n: >"%s"\ncat\n' "$tmp/ran" >"$planted"
chmod +x "$planted"
printf 'other filter=planted\ntracked filter=planted\n' >"$wt/.gitattributes"
g config core.fsmonitor "$planted"
g config filter.planted.clean "$planted"
g config filter.planted.process "$planted"
g config filter.planted.required true
rm -f "$tmp/ran"
printf 'z\n' >"$wt/other"
take || fail "k9: the record could not be taken"
out=$(compare) || fail "k9: nothing changed, yet: $out"
printf 'y\n' >"$wt/other"
out=$(compare)
[ "$out" = 'the file other' ] || fail "k9: a changed file under a filter must be named, got: $out"
[ ! -e "$tmp/ran" ] || fail "k9: a program the worktree names was run"
for c in core.fsmonitor filter.planted.clean filter.planted.process filter.planted.required; do g config --unset "$c"; done
rm "$wt/.gitattributes"
printf 'two\n' >"$wt/other"
printf 'ok: k9 no program of the worktree runs and its files still count\n'

ln -s target "$wt/-n"
git -c init.defaultBranch=main init -q "$wt/-x" || fail "k7: cannot create the inner repository"
printf 'inner\n' >"$wt/-x/file"
take || fail "k7: a name that starts with a dash stopped the record"
rm "$wt/-n" && ln -s elsewhere "$wt/-n"
printf 'other\n' >"$wt/-x/file"
out=$(compare | sort | tr '\n' ',')
[ "$out" = 'the file -n,the file -x/,' ] || fail "k7: expected both names, got $out"
rm -rf "$wt/-n" "$wt/-x"
printf 'ok: k7 a name that starts with a dash is recorded\n'

refused() { # <what> <args of take>...
  rf_what=$1
  shift
  take "$@" >/dev/null 2>&1
  rf_rc=$?
  [ "$rf_rc" = 3 ] || fail "k4: $rf_what must be exit 3, got $rf_rc"
  [ ! -e "$tmp/rec/complete" ] || fail "k4: $rf_what left a record that reads complete"
}
refused 'a process that is gone' 999999999
mv "$conv" "$tmp/conv-aside"
refused 'no conversation file'
mv "$tmp/conv-aside" "$conv"
chmod 000 "$wt/new file"
if hermetic_access_denied r "$wt/new file"; then
  refused 'an unreadable file'
else
  printf 'skip: k4 an unreadable file: the running user reads it anyway\n'
fi
chmod 600 "$wt/new file"
/bin/sh "$RC" take "$tmp/none/rec" "$wt" "$conv" >/dev/null 2>&1
[ $? = 3 ] || fail "k4: a record that cannot be written must be exit 3"
# A git that never answers: only the limit ends it, so the limit is what is
# measured here, and it is this case's own second.
mkdir "$tmp/slow"
printf '#!/bin/sh\nexec sleep 600\n' >"$tmp/slow/git"
chmod +x "$tmp/slow/git"
rm -rf "$tmp/rec"
PATH="$tmp/slow:$PATH" PLANWRIGHT_RESTART_RECORD_SECONDS=1 /bin/sh "$RC" take "$tmp/rec" "$wt" "$conv" >/dev/null 2>"$tmp/err"
[ $? = 3 ] || fail "k4: a record past its limit must be exit 3"
grep -q 'not complete within 1s' "$tmp/err" || fail "k4: the limit must be named: $(cat "$tmp/err")"
[ ! -e "$tmp/rec/complete" ] || fail "k4: a record past its limit reads complete"
mkdir "$tmp/theirs"
printf 'theirs\n' >"$tmp/theirs/file"
/bin/sh "$RC" take "$tmp/theirs" "$wt" "$conv" >/dev/null 2>&1
[ $? = 3 ] || fail "k8: a folder that is there already must be exit 3"
[ "$(ls "$tmp/theirs")" = file ] || fail "k8: a folder that was there already was changed"
rm -rf "$tmp/rec"
PLANWRIGHT_RESTART_RECORD_SECONDS=1234567 take "$$" 2>"$tmp/err"
{ [ $? = 2 ] && grep -q PLANWRIGHT_RESTART_RECORD_SECONDS "$tmp/err"; } || fail "k4: a limit of seven digits must be refused by name: $(cat "$tmp/err")"
printf 'ok: k8 a folder that is there already is left alone\n'
printf 'ok: k4 what cannot be recorded in time fails\n'

compare >/dev/null 2>&1
[ $? = 3 ] || fail "k5: a record cut short must never be compared with"
wt="$tmp/plain"
mkdir "$wt"
take || fail "k5: a folder that is no worktree must be recorded as one"
out=$(compare) || fail "k5: an unchanged plain folder must be no difference: $out"
mkdir "$tmp/broken" "$tmp/broken/sub"
printf 'gitdir: /no/such/folder\n' >"$tmp/broken/.git"
wt="$tmp/broken/sub"
take 2>/dev/null
[ $? = 3 ] || fail "k10: a folder inside a repository that cannot be read must be exit 3"
printf 'ok: k10 a folder of a repository git cannot read is refused\n'
printf 'ok: k5 a cut record is refused, a plain folder recorded\n'
