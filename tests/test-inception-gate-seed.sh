#!/bin/bash
# Tests for the inception gate helper's seed packaging and lineage (inception
# Task 11; REQ-F1.1, REQ-F1.3, REQ-J1.1, REQ-J1.5 · D-14, D-15): the graduated
# scope packaged as a /spec-draft seed, partial graduation by track, and the
# bidirectional lineage between a venture and its spec.
#
# REQ-F1.3 is a Gherkin entry in test-spec.md; its scenario runs here end to
# end. REQ-F1.2 (the human picks the destination) and REQ-F1.4 (holes routed
# back) are [manual] dogfood entries.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=tests/lib/emitter-lint.sh
. "$REPO_ROOT/tests/lib/emitter-lint.sh"
# shellcheck source=tests/lib/inception-gate-harness.sh
. "$REPO_ROOT/tests/lib/inception-gate-harness.sh"
SPEC_DRAFT="$REPO_ROOT/skills/spec-draft/SKILL.md"

# Defined here, not in the harness: check-emitter-lint finds lint_emitted calls
# only in tests/*.sh.
assert_lint_md() {
  if lint_emitted markdown inception-gate.sh "$2"; then
    echo "ok: $1: lint-clean markdown"
  else
    echo "FAIL: $1: fails the markdown lint" >&2
    failures=$((failures + 1))
  fi
}

# The ventures the cases below start from: one that has passed its gate, and
# one that has not.
mkv base
mkv out-graduate
ready "$vroot/out-graduate"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale "the Graduate call, with its reason" "$vroot/out-graduate" >/dev/null 2>&1

# --- REQ-F1.1 seed package shape --------------------------------------------

gate seed --dest "$tmp/early-dest" "$vroot/base"
assert_eq "F1.1 an ungraduated venture yields no seed" 1 "$rc"

g="$vroot/out-graduate"
esc=$(printf '\033')
set_field "$g/decisions.md" DEC-2 Consequences "one integration to own ${esc}[31mand relay latency"
nl='
'
gate seed --dest "$(specroot "$g")$nl" "$g"
assert_eq "F1.1 a destination ending in a newline is refused, not read as its sibling" 1 "$rc"
assert_contains "F1.1 the refusal names the control character" "control character" "$out"
gate seed --dest "$(specroot "$g")" "$g"
assert_eq "F1.1 seed exits 0" 0 "$rc"
seedf="$g/specs/_pending/inception-out-graduate.md"
assert_lint_md "F1.1 the seed" "$seedf"
assert_contains "F1.1 the seed path is printed" "seed	$seedf" "$out"
seed=$(cat "$seedf" 2>/dev/null)
assert_contains "F1.1 the lineage key" "**Lineage:** inception:out-graduate" "$seed"
assert_contains "F1.1 brief extract: framing" "Ops leads re-key the same incident summary" "$seed"
assert_contains "F1.1 brief extract: success metric" "Median incident-handover time drops below ten minutes" "$seed"
assert_contains "F1.1 decided fork" "### DEC-2 — fan-out seam" "$seed"
assert_contains "F1.1 decided fork keeps its alternatives" "direct writes to each sink — fewer hops" "$seed"
assert_contains "F1.1 decided fork keeps the chosen option" "reuse the existing relay (2026-08-12)" "$seed"
assert_contains "F1.1 graded evidence" "behavior — T-1 findings" "$seed"
assert_contains "F1.1 validated assumption" "### A-2 — the three sinks accept writes from one surface" "$seed"
assert_contains "F1.1 open question from an open fork" "DEC-1 (open)" "$seed"
assert_contains "F1.1 citations: the sources register" "**workflow audit**" "$seed"
assert_contains "F1.1 citations: held-out material stays held out" "held out: the notes name individuals" "$seed"
assert_not_contains "F1.1 superseded entries are lineage, not seed" "chat-first capture surface" "$seed"
assert_not_contains "F1.1 bundle text loses its control characters" "$esc" "$seed"
assert_contains "F1.1 and keeps the text around them" "one integration to own [31mand relay latency" "$seed"
gate seed --dest "$(specroot "$g")" "$g"
assert_eq "F1.1 a scope is seeded once" 1 "$rc"

# --- REQ-J1.5 bidirectional lineage ------------------------------------------

# shellcheck disable=SC2016 # literal backticks in the expected line, not an expansion
assert_eq "J1.5 the venture side records the seed" 1 \
  "$(grep -c '^- \*\*venture\*\* — Gate 2 — seed: `specs/_pending/inception-out-graduate.md` — spec: pending$' "$g/brief.md")"
assert_eq "J1.5 the bundle with lineage validates" 0 "$(validates_clean "$g")"
gate lineage "$g"
assert_eq "J1.5 a pending spec is not a finding" 0 "$rc"
assert_contains "J1.5 pending is reported" "lineage	venture	pending" "$out"

mkdir -p "$g/specs/capture-surface"
printf '# Capture surface — Requirements\n\n## Sources\n\n- **ops audit** — unrelated\n' >"$g/specs/capture-surface/requirements.md"
gate link --spec "$g/specs/capture-surface" "$g"
assert_eq "J1.5 a spec that does not cite the venture is refused" 1 "$rc"
assert_contains "J1.5 the refusal names the missing direction" "spec-side-missing" "$out"
printf -- '- **Venture out-graduate** — graduated seed (inception:out-graduate, Gate 2)\n' >>"$g/specs/capture-surface/requirements.md"
gate link --spec "$g/specs/capture-surface" "$g"
assert_eq "J1.5 link exits 0 once the spec cites the venture" 0 "$rc"
# shellcheck disable=SC2016 # literal backticks in the expected line, not an expansion
assert_eq "J1.5 the venture side names the spec" 1 "$(grep -c '— spec: `specs/capture-surface`$' "$g/brief.md")"
gate lineage "$g"
assert_contains "J1.5 both directions read linked" "lineage	venture	linked" "$out"
assert_eq "J1.5 linked is clean" 0 "$rc"
assert_lint_md "J1.5 the brief carrying the linked lineage" "$g/brief.md"
gate link --spec "$g/specs/capture-surface$nl" "$g"
assert_eq "J1.5 a spec directory ending in a newline is refused, not read as its sibling" 1 "$rc"
assert_contains "J1.5 the refusal names the control character" "control character" "$out"
mkdir -p "$g/specs/capture:surface"
cp "$g/specs/capture-surface/requirements.md" "$g/specs/capture:surface/"
cp "$g/brief.md" "$tmp/brief.linked"
gate link --spec "$g/specs/capture:surface" "$g"
assert_eq "J1.5 a spec directory holding a colon is refused, not read as cross-repository" 1 "$rc"
assert_contains "J1.5 the refusal names the colon" "colon" "$out"
assert_eq "J1.5 and leaves the recorded link" "" "$(cmp "$tmp/brief.linked" "$g/brief.md" 2>&1)"
gate link --spec "$g/specs/capture-surface" "$g"
assert_eq "J1.5 linking the recorded spec again exits 0" 0 "$rc"
assert_contains "J1.5 and reads linked" "lineage	venture	linked" "$out"
assert_eq "J1.5 and writes nothing" "" "$(cmp "$tmp/brief.linked" "$g/brief.md" 2>&1)"
mkdir -p "$g/specs/other-surface"
printf '# Other — Requirements\n\n## Sources\n\n- **Venture out-graduate** — (inception:out-graduate, Gate 2)\n' >"$g/specs/other-surface/requirements.md"
gate link --spec "$g/specs/other-surface" "$g"
assert_eq "J1.5 linking a second spec is refused" 1 "$rc"
assert_contains "J1.5 the refusal names the recorded link" "already linked to another spec" "$out"
assert_eq "J1.5 and leaves the recorded link" "" "$(cmp "$tmp/brief.linked" "$g/brief.md" 2>&1)"

grep -v 'inception:out-graduate' "$g/specs/capture-surface/requirements.md" >"$tmp/r" && mv "$tmp/r" "$g/specs/capture-surface/requirements.md"
gate lineage "$g"
assert_eq "J1.5 a spec dropping its citation is a finding" 1 "$rc"
assert_contains "J1.5 the spec side is named" "lineage	venture	spec-side-missing" "$out"

mkv nolin
ready "$vroot/nolin"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale "ready" "$vroot/nolin" >/dev/null 2>&1
gate lineage "$vroot/nolin"
assert_eq "J1.5 a graduated scope with no lineage is a finding" 1 "$rc"
assert_contains "J1.5 the venture side is named" "lineage	venture	venture-side-missing" "$out"

# --- REQ-F1.3 partial graduation (Gherkin) -----------------------------------
# Scenario: one track graduates; sibling tracks and the venture stay live.

mkv tracks tracked
ready "$vroot/tracks"
gate record --outcome Recycle --tracks "capture=Hold" --decider "Dana Reyes" --rationale "x" "$vroot/tracks"
assert_eq "F1.3 a record must cover every live track" 1 "$rc"
gate record --outcome Recycle --decider "Dana Reyes" --rationale "x" "$vroot/tracks"
assert_eq "F1.3 a tracked venture needs the tracks line" 1 "$rc"
gate record --outcome Graduate --tracks "capture=Graduate,measure=Recycle" --decider "Dana Reyes" --rationale "x" "$vroot/tracks"
assert_eq "F1.3 a top-level Graduate leaving a track live is refused" 1 "$rc"
gate record --outcome Recycle --tracks "capture=Graduate,measure=Recycle" --decider "Dana Reyes" \
  --rationale "capture is ready; measure keeps going" "$vroot/tracks"
assert_eq "F1.3 partial graduation records" 0 "$rc"
assert_eq "F1.3 the venture stays live" Exploring "$(status_of "$vroot/tracks" brief.md)"
assert_eq "F1.3 the graduated track is annotated" 1 \
  "$(grep -c '^- \*\*capture\*\* — the single capture surface and its fan-out — graduated 2026-10-18$' "$vroot/tracks/brief.md")"
assert_eq "F1.3 the sibling track stays live" 1 \
  "$(grep -c '^- \*\*measure\*\* — the handover-time measurement pipeline$' "$vroot/tracks/brief.md")"
assert_eq "F1.3 the partial record validates" 0 "$(validates_clean "$vroot/tracks")"
gate seed --track measure --dest "$(specroot "$vroot/tracks")" "$vroot/tracks"
assert_eq "F1.3 a live track yields no seed" 1 "$rc"
gate seed --dest "$(specroot "$vroot/tracks")" "$vroot/tracks"
assert_eq "F1.3 a tracked venture's seed needs its track named" 1 "$rc"
assert_contains "F1.3 the refusal asks for the track" "graduates by track" "$out"
gate seed --track capture --dest "$(specroot "$g")" "$g"
assert_eq "F1.1 an untracked venture's seed takes no track" 1 "$rc"
assert_contains "F1.1 the refusal says the venture has no tracks" "declares no tracks" "$out"
gate link --track measure --spec "$g/specs/capture-surface" "$vroot/tracks"
assert_eq "J1.5 linking a scope that was never seeded is refused" 1 "$rc"
assert_contains "J1.5 the refusal asks for the seed first" "seed it first" "$out"
gate seed --track capture --dest "$(specroot "$vroot/tracks")" "$vroot/tracks"
assert_eq "F1.3 the graduated track seeds" 0 "$rc"
assert_lint_md "F1.3 the track seed" "$vroot/tracks/specs/_pending/inception-tracks.capture.md"
tseed=$(cat "$vroot/tracks/specs/_pending/inception-tracks.capture.md" 2>/dev/null)
assert_contains "F1.3 the track seed carries the track key" "**Lineage:** inception:tracks/capture" "$tseed"
assert_contains "F1.3 the track seed carries the track's entries" "### A-2 —" "$tseed"
assert_not_contains "F1.3 the track seed leaves the sibling track's entries out" "A-4" "$tseed"
assert_eq "F1.3 the track lineage is recorded" 1 "$(grep -c '^- \*\*capture\*\* — Gate 2 — seed: ' "$vroot/tracks/brief.md")"
gate evaluate --track measure "$vroot/tracks"
assert_contains "F1.3 the sibling track is still evaluable" "scope	track measure" "$out"
gate record --outcome Recycle --tracks "capture=Recycle,measure=Recycle" --decider "Dana Reyes" --rationale "x" "$vroot/tracks"
assert_eq "F1.3 a graduated track is not re-gated" 1 "$rc"

# --- REQ-J1.1 probe: /spec-draft seed gathering finds the seed ---------------
# /spec-draft reads pending notes from <root>/_pending/, where <root> is the
# destination repository's resolved spec root. Graduate into a fresh product
# repository and look where seed gathering looks.

prod="$tmp/product-repo"
mkdir -p "$prod"
git -C "$prod" init -q
proot=$(specroot "$prod")
assert_eq "J1.1 the probe resolves the destination spec root" "$prod/specs" "$proot"
mkv probe
ready "$vroot/probe"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale "ready" "$vroot/probe" >/dev/null 2>&1
gate seed --dest "$proot" "$vroot/probe"
assert_eq "J1.1 a seed into another repository exits 0" 0 "$rc"
found=$(ls "$proot/_pending/" 2>/dev/null)
assert_eq "J1.1 seed gathering's pending directory holds the seed" "inception-probe.md" "$found"
assert_contains "J1.1 /spec-draft reads that directory" '<root>/_pending/' "$(cat "$SPEC_DRAFT")"
# shellcheck disable=SC2016 # literal backticks in the expected line, not an expansion
assert_eq "J1.1 the venture side names the other repository" 1 \
  "$(grep -c '— seed: `product-repo:specs/_pending/inception-probe.md` — spec: pending$' "$vroot/probe/brief.md")"
assert_contains "J1.1 the seed tells the spec what to cite" "inception:probe" "$(cat "$proot/_pending/inception-probe.md")"
probe=$("$REPO_ROOT/scripts/inception-seed-read.sh" "$proot" 2>&1)
assert_contains "J1.1 the /spec-draft probe surfaces the graduated seed" "seed	inception-probe.md	inception:probe	" "$probe"
assert_contains "J1.1 the probe carries the citation with its lineage key" "cite	inception-probe.md	- **Venture probe** — graduated inception seed (inception:probe," "$probe"
assert_contains "J1.1 the probe preserves the venture's sources" "source	inception-probe.md	- **workflow audit** — " "$probe"

cite=$(printf '%s\n' "$out" | sed -n 's/^cite	//p')
assert_contains "J1.1 the printed cite line carries the lineage key" "(inception:probe," "$cite"
mkdir -p "$prod/specs/capture"
printf '# Capture — Requirements\n\n## Sources\n\n%s\n' "$cite" >"$prod/specs/capture/requirements.md"
gate link --spec "$prod/specs/capture" "$vroot/probe"
assert_eq "J1.5 the seed's own cite line satisfies link" 0 "$rc"
# shellcheck disable=SC2016 # literal text for the expected line or a written script, not an expansion
assert_eq "J1.5 a spec in another repository is recorded by repository" 1 \
  "$(grep -c '— spec: `product-repo:specs/capture`$' "$vroot/probe/brief.md")"
gate lineage --spec "$prod/specs/capture" --spec "$prod/specs/capture/" "$vroot/probe"
assert_eq "J1.5 a spec named twice is checked once" 1 "$(printf '%s\n' "$out" | grep -c '^lineage	venture	linked$')"
assert_contains "J1.5 a cross-repository spec reads linked" "lineage	venture	linked" "$out"
gate lineage "$vroot/probe"
assert_eq "J1.5 an unnamed cross-repository spec is not a finding" 0 "$rc"
assert_contains "J1.5 it reads unchecked" "lineage	venture	unchecked" "$out"

mkdir -p "$g/specs/nospec"
gate link --spec "$g/specs/nospec" "$g"
assert_contains "J1.5 link names a spec without requirements" "lineage	venture	spec-missing" "$out"
printf '# X — Requirements\n\n## Sources\n\n- **near miss** — (inception:out-graduate-x)\n' >"$g/specs/capture-surface/requirements.md"
gate lineage "$g"
assert_contains "J1.5 a longer key does not cite a shorter one" "lineage	venture	spec-side-missing" "$out"
printf '# X — Requirements\n\n## Sources\n\n- **near miss** — (notinception:out-graduate)\n' >"$g/specs/capture-surface/requirements.md"
gate lineage "$g"
assert_contains "J1.5 a key inside a longer word does not cite it" "lineage	venture	spec-side-missing" "$out"
printf '# X — Requirements\n\n## Sources\n\n- **near miss** — (inception:out-graduateX, inception:out-graduate_2)\n' >"$g/specs/capture-surface/requirements.md"
gate lineage "$g"
assert_contains "J1.5 a key run on into capitals or an underscore does not cite it" "lineage	venture	spec-side-missing" "$out"
# shellcheck disable=SC2016 # literal backticks in a written file, not an expansion
printf '# X — Requirements\n\n## Sources\n\n```\n- **example** — (inception:out-graduate)\n```\n' >"$g/specs/capture-surface/requirements.md"
gate lineage "$g"
assert_contains "J1.5 a key inside a fenced example does not cite it" "lineage	venture	spec-side-missing" "$out"

ln -s "$g/specs/capture-surface" "$tmp/speclink"
gate link --spec "$tmp/speclink/" "$g"
assert_contains "link refuses a symbolic-link spec named with a trailing slash" "symbolic link" "$out"

mv "$g/specs/capture-surface" "$g/specs/capture-moved"
gate lineage "$g"
assert_contains "J1.5 a moved in-venture spec reads missing, not refused" "lineage	venture	spec-missing" "$out"
mv "$g/specs/capture-moved" "$g/specs/capture-surface"

# Containment: what the symbolic-link test looked at is what gets entered,
# and a location that resolves nowhere is judged by where it would have been.
mkdir -p "$tmp/w" "$tmp/other/sub" "$tmp/other/speclink"
ln -s "$prod/specs/capture" "$tmp/w/speclink"
ln -s "$tmp/other/sub" "$tmp/w/lnk"
gate lineage --spec "$tmp/w/lnk/../speclink" "$vroot/probe"
assert_contains "a middle .. through a link enters the link's real parent" "not inside a git repository" "$out"
assert_not_contains "a middle .. through a link does not reach the linked spec" "linked" "$out"
mkdir -p "$prod/specs/-"
out=$(cd "$prod/specs" && OLDPWD=/ "$GATE" lineage --spec - "$vroot/probe" 2>&1)
rc=$?
assert_eq "a spec directory named - is that directory, not the previous one" 0 "$rc"
mkv dash
ready "$vroot/dash"
"$GATE" record --outcome Graduate --decider "Dana Reyes" --rationale ready "$vroot/dash" >/dev/null 2>&1
out=$(cd "$prod" && "$GATE" seed --dest -specs "$vroot/dash" 2>&1)
rc=$?
assert_eq "a destination named with a leading dash is that directory" 0 "$rc"
assert_eq "and the seed lands under it" 1 "$(find "$prod/-specs/_pending" -name 'inception-dash.md' 2>/dev/null | wc -l | tr -d ' ')"
out=$(cd "$prod/specs" && "$GATE" lineage --spec ../specs/capture "$vroot/probe" 2>&1)
assert_contains "an ordinary relative spec path is accepted" "lineage	venture	linked" "$out"
mv "$g/specs" "$g/specs-moved"
gate lineage "$g"
assert_contains "J1.5 a spec whose parent is gone reads missing" "lineage	venture	spec-missing" "$out"
mv "$g/specs-moved" "$g/specs"
mv "$g/specs/capture-surface" "$g/specs/capture-real"
ln -s "$g/specs/capture-gone" "$g/specs/capture-surface"
gate lineage "$g"
assert_contains "J1.5 a dangling link inside the venture reads missing" "lineage	venture	spec-missing" "$out"
rm -f "$g/specs/capture-surface"
mv "$g/specs/capture-real" "$g/specs/capture-surface"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all inception-gate seed tests passed"
