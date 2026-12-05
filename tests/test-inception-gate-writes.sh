#!/bin/bash
# Tests for the inception gate helper's closing records, containment, write
# atomicity, locking and refusals (inception Task 11; REQ-E1.2, REQ-F1.1,
# REQ-F1.3, REQ-J1.5 · D-14, D-15): what the helper refuses, and what a
# failed, crashed or concurrent write leaves behind.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=tests/lib/inception-gate-harness.sh
. "$REPO_ROOT/tests/lib/inception-gate-harness.sh"
SKILL="$REPO_ROOT/skills/inception/SKILL.md"
FORMAT_DOC="$REPO_ROOT/doctrine/inception-format.md"

# --- closing, containment, and write atomicity -----------------------------

# A tracked venture closes once every track has graduated or ended.
mkv closing tracked
ready "$vroot/closing"
"$GATE" record --outcome Recycle --tracks "capture=Graduate,measure=Recycle" --decider "Dana Reyes" --rationale a "$vroot/closing" >/dev/null 2>&1
"$GATE" record --outcome Recycle --tracks "measure=Graduate" --decider "Dana Reyes" --rationale b "$vroot/closing" >/dev/null 2>&1
gate record --outcome Graduate --decider "Dana Reyes" --rationale "every track is out" "$vroot/closing"
assert_eq "F1.3 the closing record needs no live track" 0 "$rc"
assert_eq "F1.3 the closing record covers no track" 1 "$(grep -c '^Tracks: none$' "$vroot/closing/brief.md")"
assert_eq "F1.3 the venture closes Graduated" Graduated "$(status_of "$vroot/closing" brief.md)"
assert_eq "F1.3 the closed bundle validates" 0 "$(validates_clean "$vroot/closing")"

# A killed track's open work does not hold the venture's closing Graduate
# back, whether the track ended earlier or ends in the closing record.
# open_measure_fork <dir> — an open one-way decision in the measure track.
open_measure_fork() {
  cat >>"$1/decisions.md" <<'EOF'

### DEC-3 — where the handover timer starts

- **Status:** open
- **Door:** one-way
- **Discipline:** product-strategy
- **Deciders:** Dana Reyes
- **Options:**
  - at the first page — earliest signal, noisy
  - at acknowledgement — cleaner, later
- **Outcome:** open — waiting on the measure track
- **Consequences:** fixes what the pipeline reports as handover time
- **Feed-forward:** the measurement spec's metric section
- **Track:** measure
EOF
}
mkv closekill tracked
ready "$vroot/closekill"
open_measure_fork "$vroot/closekill"
"$GATE" record --outcome Recycle --tracks "capture=Graduate,measure=Kill" --decider "Dana Reyes" --rationale a "$vroot/closekill" >/dev/null 2>&1
gate record --outcome Graduate --decider "Dana Reyes" --rationale "capture is out; measure was killed" "$vroot/closekill"
assert_eq "F1.3 an ended track's open fork does not block the closing Graduate" 0 "$rc"
assert_eq "F1.3 the venture closes Graduated past a killed track" Graduated "$(status_of "$vroot/closekill" brief.md)"
mkv closekill2 tracked
ready "$vroot/closekill2"
open_measure_fork "$vroot/closekill2"
gate record --outcome Graduate --tracks "capture=Graduate,measure=Hold" --decider "Dana Reyes" --rationale x "$vroot/closekill2"
assert_eq "F1.3 a closing Graduate still cannot leave a track on hold" 1 "$rc"
gate record --outcome Graduate --tracks "capture=Graduate,measure=Kill" --decider "Dana Reyes" \
  --rationale "capture is out; measure stops here" "$vroot/closekill2"
assert_eq "F1.3 a track killed in the closing record does not block it" 0 "$rc"
assert_eq "F1.3 the bundle closed past a killed track validates" 0 "$(validates_clean "$vroot/closekill2")"

mkv killtracks tracked
gate record --outcome Kill --tracks "capture=Hold,measure=Recycle" --decider "Dana Reyes" --rationale x "$vroot/killtracks"
assert_eq "E1.2 a top-level Kill leaving a track live is refused" 1 "$rc"
assert_contains "E1.2 the refusal says why" "a top-level Kill closes the venture" "$out"
mkv trackgate tracked
gate record --outcome Recycle --tracks "capture=Graduate,measure=Recycle" --decider "Dana Reyes" --rationale x "$vroot/trackgate"
assert_eq "F1.3 a track with an unresolved blocking assumption cannot graduate" 1 "$rc"
assert_contains "F1.3 the refusal names the gap" "blocking-unresolved	A-1" "$out"

mkdir -p "$tmp/plain/specs"
mkv nogit
ready "$vroot/nogit"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/nogit" >/dev/null 2>&1
gate seed --dest "$tmp/plain/specs" "$vroot/nogit"
assert_eq "F1.1 a destination outside a repository is refused" 1 "$rc"
assert_eq "F1.1 nothing is created in a refused destination" "" "$(ls -A "$tmp/plain/specs")"

mkdir -p "$tmp/dirty-dest"
git -C "$tmp/dirty-dest" init -q
mkv dirty
ready "$vroot/dirty"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/dirty" >/dev/null 2>&1
printf '\n### A-9 — x\n' >>"$vroot/dirty/assumptions.md"
gate seed --dest "$tmp/dirty-dest/specs" "$vroot/dirty"
assert_eq "F1.1 a bundle with validator findings yields no seed" 1 "$rc"
assert_eq "F1.1 and leaves the destination untouched" 0 "$(find "$tmp/dirty-dest/specs" 2>/dev/null | wc -l | tr -d ' ')"

mkv forged
ready "$vroot/forged"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/forged" >/dev/null 2>&1
awk '{ print } /^Decider: Dana Reyes$/ && ++c == 2 { print "Decider: ## Injected heading" }' "$vroot/forged/brief.md" >"$tmp/b" \
  && mv "$tmp/b" "$vroot/forged/brief.md"
gate seed --dest "$(specroot "$vroot/forged")" "$vroot/forged"
assert_eq "F1.1 a repeated gate field still seeds" 0 "$rc"
assert_not_contains "F1.1 a repeated gate field cannot add a seed line" "## Injected heading" \
  "$(cat "$vroot/forged/specs/_pending/inception-forged.md" 2>/dev/null)"

# Failure injection: a validator that crashes on the staged bundle, and an mv
# that fails on one file, must leave the bundle as it was.
cp -R "$REPO_ROOT/scripts" "$tmp/crash-scripts"
mv "$tmp/crash-scripts/inception-validate.sh" "$tmp/crash-scripts/inception-validate.real"
# shellcheck disable=SC2016 # literal text for the expected line or a written script, not an expansion
printf '#!/bin/sh\ncase "$*" in */stage) exit 2 ;; esac\nexec "$(dirname "$0")/inception-validate.real" "$@"\n' >"$tmp/crash-scripts/inception-validate.sh"
chmod +x "$tmp/crash-scripts/inception-validate.sh"
mkv crash
out=$("$tmp/crash-scripts/inception-gate.sh" record --outcome Hold --decider "Dana Reyes" --rationale x "$vroot/crash" 2>&1)
rc=$?
assert_eq "a crashing staged validation is an error" 2 "$rc"
assert_eq "and writes nothing" 0 "$(grep -c '^### Gate 2' "$vroot/crash/brief.md")"

mkdir -p "$tmp/shim"
realmv=$(command -v mv)
# shellcheck disable=SC2016 # literal text for the expected line or a written script, not an expansion
printf '#!/bin/sh\nfor a; do last=$a; done\ncase "$last" in */%s) exit 1 ;; esac\nexec %s "$@"\n' assumptions.md "$realmv" >"$tmp/shim/mv"
chmod +x "$tmp/shim/mv"
mkv torn
out=$(PATH="$tmp/shim:$PATH" "$GATE" record --outcome Hold --decider "Dana Reyes" --rationale x "$vroot/torn" 2>&1)
rc=$?
assert_eq "a failed install is an error" 2 "$rc"
for f in brief disciplines assumptions decisions plan; do
  assert_eq "a failed install restores $f.md" Exploring "$(status_of "$vroot/torn" "$f.md")"
done
assert_eq "a failed install leaves no record" 0 "$(grep -c '^### Gate 2' "$vroot/torn/brief.md")"
assert_eq "a failed install leaves no scratch file" "" "$(find "$vroot/torn" -maxdepth 1 -name '.inception-gate.*')"

# shellcheck disable=SC2016 # literal text for the expected line or a written script, not an expansion
printf '#!/bin/sh\nfor a; do last=$a; done\ncase "$last" in */brief.md) exit 1 ;; esac\nexec %s "$@"\n' "$realmv" >"$tmp/shim/mv"
mkv seedfail
ready "$vroot/seedfail"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/seedfail" >/dev/null 2>&1
out=$(PATH="$tmp/shim:$PATH" "$GATE" seed --dest "$(specroot "$vroot/seedfail")" "$vroot/seedfail" 2>&1)
rc=$?
assert_eq "a seed whose lineage cannot be recorded is an error" 2 "$rc"
assert_eq "and the seed is taken back, with the directories it made" no "$([ -d "$vroot/seedfail/specs/_pending" ] && echo yes || echo no)"
assert_eq "and no scratch file stays in the venture" "" "$(find "$vroot/seedfail" -maxdepth 1 -name '.inception-gate.*')"
gate seed --dest "$(specroot "$vroot/seedfail")" "$vroot/seedfail"
assert_eq "the seed can then be retried" 0 "$rc"

# A signal right after the seed is linked into place must not strand it.
realln=$(command -v ln)
mkdir -p "$tmp/sigshim"
# shellcheck disable=SC2016 # literal text for a written script, not an expansion
printf '#!/bin/sh\n%s "$@" || exit\nfor a; do last=$a; done\ncase "$last" in */_pending/*) kill -TERM "$PPID" ;; esac\n' "$realln" >"$tmp/sigshim/ln"
chmod +x "$tmp/sigshim/ln"
mkv seedsig
ready "$vroot/seedsig"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/seedsig" >/dev/null 2>&1
out=$(PATH="$tmp/sigshim:$PATH" "$GATE" seed --dest "$(specroot "$vroot/seedsig")" "$vroot/seedsig" 2>&1)
rc=$?
assert_eq "a signal once the seed is linked does not interrupt the seed" 0 "$rc"
assert_eq "and the seed stays" yes "$([ -f "$vroot/seedsig/specs/_pending/inception-seedsig.md" ] && echo yes || echo no)"
gate lineage "$vroot/seedsig"
assert_contains "and its lineage is recorded" "lineage	venture	pending" "$out"

mkv modes
chmod 0644 "$vroot/modes/brief.md"
gate record --outcome Hold --decider "Dana Reyes" --rationale x "$vroot/modes"
assert_eq "an installed file keeps its mode" 1 "$(find "$vroot/modes/brief.md" -perm 0644 | wc -l | tr -d ' ')"
# shellcheck disable=SC2016 # the literal text searched for
assert_eq "no scratch name is derived from the pid" 0 "$(grep -c 'inception-gate\.\$\$' "$GATE")"

mkv contain
ready "$vroot/contain"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/contain" >/dev/null 2>&1
"$GATE" seed --dest "$(specroot "$vroot/contain")" "$vroot/contain" >/dev/null 2>&1
mkdir -p "$tmp/outside"
printf '# O — Requirements\n\n## Sources\n\n- **v** — (inception:contain)\n' >"$tmp/outside/requirements.md"
# shellcheck disable=SC2016 # literal backticks in the bullet, not an expansion
sed 's|— spec: pending$|— spec: `../../../outside`|' "$vroot/contain/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/contain/brief.md"
gate lineage "$vroot/contain"
assert_eq "J1.5 a recorded spec outside the venture is a finding" 1 "$rc"
assert_contains "J1.5 it is refused, not read" "lineage	venture	refused" "$out"
ln -s "$tmp/outside" "$vroot/contain/specs/escape"
# shellcheck disable=SC2016 # literal backticks in the bullet, not an expansion
sed 's|— spec: `../../../outside`$|— spec: `specs/escape`|' "$vroot/contain/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/contain/brief.md"
gate lineage "$vroot/contain"
assert_contains "J1.5 a link out of the venture is refused too" "lineage	venture	refused" "$out"

mkdir -p "$tmp/gitreal/specs"
git -C "$tmp/gitreal" init -q
ln -s "$tmp/gitreal/specs" "$tmp/gitlink"
mkv slash
ready "$vroot/slash"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/slash" >/dev/null 2>&1
gate seed --dest "$tmp/gitlink/" "$vroot/slash"
assert_eq "seed refuses a symbolic-link destination named with a trailing slash" 1 "$rc"
assert_contains "the refusal names the link" "symbolic link" "$out"

# A track may be labelled `venture`: it is still one track.
mkv vtrack tracked
sed 's/^- \*\*measure\*\* — /- **venture** — /; s/^- \*\*Track:\*\* measure$/- **Track:** venture/; s/measure=Recycle/venture=Recycle/' \
  "$vroot/vtrack/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/vtrack/brief.md"
for f in assumptions plan; do
  sed 's/^- \*\*Track:\*\* measure$/- **Track:** venture/' "$vroot/vtrack/$f.md" >"$tmp/b" && mv "$tmp/b" "$vroot/vtrack/$f.md"
done
gate evaluate --track venture "$vroot/vtrack"
assert_contains "F1.3 a track labelled venture is evaluated as a track" "scope	track venture" "$out"
assert_not_contains "F1.3 and only its own entries count" "blocking-unresolved	A-1" "$out"
gate record --outcome Recycle --tracks "capture=Recycle,venture=Graduate" --decider "Dana Reyes" --rationale x "$vroot/vtrack"
assert_eq "F1.3 a track labelled venture graduates on its own entries" 0 "$rc"
gate seed --track venture --dest "$(specroot "$vroot/vtrack")" "$vroot/vtrack"
assert_contains "F1.3 its seed is named for the track" "_pending/inception-vtrack.venture.md" "$out"
assert_contains "F1.3 its key names the track" "(inception:vtrack/venture," "$out"

gate seed --dest "$tmp/gitlink/." "$vroot/slash"
assert_eq "seed refuses a destination named through a . component" 1 "$rc"
printf 'not a directory\n' >"$tmp/gitreal/afile"
gate seed --dest "$tmp/gitreal/afile" "$vroot/slash"
assert_contains "seed refuses a destination that is a file" "not a directory" "$out"

# A venture path with a space: a failed install still cleans up after itself.
mkdir -p "$tmp/sp ace"
inception_fixture_write "$tmp/sp ace/spaced" || exit 1
git -C "$tmp/sp ace/spaced" init -q
# shellcheck disable=SC2016 # a written script, not an expansion
printf '#!/bin/sh\nfor a; do last=$a; done\ncase "$last" in */assumptions.md) exit 1 ;; esac\nexec %s "$@"\n' "$realmv" >"$tmp/shim/mv"
out=$(PATH="$tmp/shim:$PATH" "$GATE" record --outcome Hold --decider "Dana Reyes" --rationale x "$tmp/sp ace/spaced" 2>&1)
assert_eq "a spaced venture path leaves no scratch file" "" "$(find "$tmp/sp ace/spaced" -maxdepth 1 -name '.inception-gate.*')"
assert_eq "and restores the bundle" Exploring "$(status_of "$tmp/sp ace/spaced" disciplines.md)"

mkdir -p "$tmp/nl"
inception_fixture_write "$tmp/nl/acme" || exit 1
mkdir -p "$tmp/nl/acme
"
gate evaluate "$tmp/nl/acme
"
assert_eq "a venture path ending in a newline is refused, not read as its sibling" 2 "$rc"

# --- refusals ----------------------------------------------------------------

ln -s "$tmp/elsewhere" "$tmp/linkdest"
mkdir -p "$tmp/elsewhere"
mkv linked
ready "$vroot/linked"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale "ready" "$vroot/linked" >/dev/null 2>&1
gate seed --dest "$tmp/linkdest" "$vroot/linked"
assert_eq "seed refuses a symbolic-link destination" 1 "$rc"
gate evaluate "$vroot/../no-such-venture"
assert_eq "an absent venture is a usage error" 2 "$rc"
mkv future
sed 's/^\*\*Format-version:\*\* 1.0$/**Format-version:** 9.0/' "$vroot/future/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/future/brief.md"
gate evaluate "$vroot/future"
assert_eq "an unsupported format-version is refused, not parsed" 3 "$rc"

# --- the bundle lock ---------------------------------------------------------
# A worktree venture's lock lives in its git directory, the one the fan-out
# and review-cycle helpers take, so their writes exclude each other.

mkv wt-main
ready "$vroot/wt-main"
git -C "$vroot/wt-main" add -A \
  && git -C "$vroot/wt-main" -c user.name=t -c user.email=t@example.invalid commit -qm seed || exit 1
git -C "$vroot/wt-main" worktree add -q "$vroot/wt-clone" >/dev/null 2>&1 || exit 1
wt_lock="$(git -C "$vroot/wt-clone" rev-parse --absolute-git-dir)/planwright-bundle.lock"
# shellcheck disable=SC2016 # expanded by the holder's own shell
bash -c '. "$1" && pw_lock_acquire "$2" 1 && : >"$3" && exec sleep 30' _ \
  "$REPO_ROOT/scripts/lock-lib.sh" "$wt_lock" "$tmp/wt-held" &
wt_holder=$!
n=0
while [ ! -f "$tmp/wt-held" ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
out=$(PLANWRIGHT_BUNDLE_LOCK_TRIES=1 "$GATE" record --outcome Hold --decider "Dana Reyes" \
  --rationale "waiting on budget" "$vroot/wt-clone" 2>&1)
rc=$?
assert_eq "a worktree venture's gate write waits on the git-directory lock" 2 "$rc"
assert_contains "the refusal says the bundle is busy" "busy" "$out"
kill "$wt_holder" 2>/dev/null
wait "$wt_holder" 2>/dev/null
gate record --outcome Hold --decider "Dana Reyes" --rationale "waiting on budget" "$vroot/wt-clone"
assert_eq "the write goes ahead once the lock is free" 0 "$rc"

# --- operator values ---------------------------------------------------------
# A decider, rationale, or note lands on one line of the bundle, and a track
# label must be one the format can declare.

mkv values
ready "$vroot/values"
cp "$vroot/values/brief.md" "$tmp/values-brief"
gate record --outcome Hold --decider "Dana Reyes" --rationale "   " "$vroot/values"
assert_eq "a blank rationale is refused" 2 "$rc"
assert_contains "the refusal says it is empty" "is empty" "$out"
gate record --outcome Hold --decider "Dana$(printf '\t')Reyes" --rationale x "$vroot/values"
assert_eq "a decider carrying a control character is refused" 1 "$rc"
assert_contains "the refusal names the control character" "control character" "$out"
gate archive --abandon --note "$(printf '%1001s' '' | tr ' ' x)" "$vroot/values"
assert_eq "an over-long note is refused" 1 "$rc"
assert_contains "the refusal names the limit" "longer than" "$out"
assert_eq "a refused value leaves the brief untouched" same \
  "$(cmp -s "$tmp/values-brief" "$vroot/values/brief.md" && echo same || echo changed)"
gate evaluate --track "Capture" "$vroot/values"
assert_eq "a malformed track label is refused" 2 "$rc"
assert_contains "the refusal gives the label grammar" "a track label must match" "$out"

# --- surfaces ----------------------------------------------------------------

assert_contains "the skill routes the gate to the helper" "inception-gate.sh" "$(cat "$SKILL")"
assert_eq "the format defines the lineage section" 1 "$(grep -c '^## Lineage' "$FORMAT_DOC")"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all inception-gate writes tests passed"
