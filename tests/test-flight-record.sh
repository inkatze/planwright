#!/bin/bash
# shellcheck disable=SC2016 # backticks in the fixtures are Markdown code spans
# Tests for scripts/flight-record.sh — the visual-flight audit record
# (tower-front-door Task 6; D-6 · REQ-E1.1, REQ-E1.2, REQ-E1.4, REQ-E1.5).
#
# Properties verified:
#   1. Both homes render the full content contract (REQ-E1.1): the quoted ask,
#      the route and its grounds, the review audit (lens coverage, the four
#      buckets, the declined log, the pending-sign-off checklist), the step
#      table of every fired point (REQ-E1.6), the rigor scoping (declared, or
#      stated as none applied), the worker handle, and the revert path, each
#      home naming where it lives (REQ-E1.2). The pr home carries a post-pr
#      table only once that point has fired; the file home, where it never
#      fires, carries the renderer's not-fired row and refuses a fired one
#      (REQ-C1.11).
#   2. Human-first (REQ-E1.5): the summary and verification lead above the
#      collapsed record, the lead carries no restated prompt, and a lead that
#      restates the ask is refused; the pending-sign-off IDs surface in the
#      lead as well as in the collapsed checklist.
#   3. The ask is sanitized and markup-neutralized: control and invisible
#      characters stripped, token-shaped secrets redacted (a pasted PEM, PGP,
#      SSH2, or PuTTY private key from its first line through its own last
#      line, or to the end, a line ending one key and beginning the next
#      decided by its last marker), personal data in the ask and grounds
#      redacted and noted while ordinary numbers pass, and an ask carrying a
#      fence, a closing tag, a heading, or a record marker cannot close the
#      collapse, forge a marker, or break a column-zero parse; a non-ASCII or
#      relative temp directory changes none of it. A quoted line of any
#      length stays whole and passes a repository's code-block line limit
#      (MD013) on the file home, lint directives in the ask included. A
#      file-home record quoting an enable, enable-file, or configure-file
#      directive turns its own lint off; any other keeps it, and the PR home
#      adds no setting.
#   4. Worker-authored inputs are screened: a structural line or a
#      token-shaped secret is refused, an audit missing a contract element
#      is refused naming it, and a screen finding naming no input is refused
#      (exit 4).
#   5. A PR-home record over GitHub's body limit is refused, not truncated.
#   6. The no-remote arm (`land`) commits exactly one record file, at the
#      path its caller passes (`--record-path`, required: repo-relative or
#      absolute inside the worktree, named `<id>.md`, only [A-Za-z0-9._/-],
#      no empty, `.`, `..`, `.git`, or dash-led segment, no trailing slash,
#      at most 1024 bytes), on the flight's own branch, and refuses a
#      missing or malformed path, a second record that differs, the wrong
#      branch, a symlinked directory on the path, a root other than the
#      worktree's top level, or an index holding other changes; a commit the
#      hooks refuse leaves nothing behind, even when a hook rewrote the
#      record in place, and a record it cannot unstage stays on disk and is reported.
#      A matching re-run succeeds (a CRLF checkout included), as does a run
#      whose commit finds a concurrent run committed the same render. Races
#      interleaved between land's checks and its write (a directory or a
#      symlink appearing at the record's name or on its path, a second
#      signal during rollback) leave neither a committed-but-deleted record
#      nor a stuck file, and write nothing outside the checkout; a link that
#      fails for another reason exits 4. The file home's render names the
#      passed path.
#   7. A public summary stands in for a private ask (REQ-E1.6–E1.8,
#      REQ-E1.11): both homes, first render and re-emit, and a landed record
#      quote the summary, screened like the ask, and the fixed briefed-beyond
#      line, never a private-ask line; a lead restating either text, or
#      another worker input restating the private ask, is refused without
#      echoing it.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
ROOT=$(cd "$here/.." && pwd -P)
SCRIPT="$ROOT/scripts/flight-record.sh"
[ -r "$ROOT/tests/lib/emitter-lint.sh" ] || {
  echo "FAIL: tests/lib/emitter-lint.sh missing" >&2
  exit 1
}
. "$ROOT/tests/lib/emitter-lint.sh"
ESC=$(printf '\033')
ZWSP=$(printf '\342\200\213')

fails=0
fail() {
  echo "FAIL: $1" >&2
  fails=$((fails + 1))
}

[ -x "$SCRIPT" ] || {
  echo "FAIL: scripts/flight-record.sh missing or not executable" >&2
  exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)

FID=readme-typo-0a1b2c3d
HANDLE=tmux-flight-$FID
TOKEN="ghp_$(printf 'A%.0s' $(seq 1 36))"

in="$tmp/in"
mkdir -p "$in"
{
  printf 'Fix the typo in the README heading, it reads Plawnright.\n'
  printf '```\n'
  printf '</details>\n'
  printf '<!-- planwright:flight-record-end -->\n'
  printf '## Summary\n'
  printf 'Fixes #12 and cc @someone, the token is %s\n' "$TOKEN"
  printf 'hidden%sjoin and %sescape\n' "$ZWSP" "$ESC"
  printf '`````\n'
} >"$in/ask.txt"
printf 'automatic: a one-file prose fix, low stake and reversible\n' >"$in/grounds.txt"
printf 'Corrects the misspelled product name in the README heading.\n\nThe heading is the first thing a newcomer reads.\n' >"$in/summary.md"
printf 'Rendered the README locally and ran `mise run lint`; both clean.\n' >"$in/verification.md"
cat >"$in/audit.md" <<'EOF'
#### Lens coverage

| Lens | Findings | Notes |
| --- | --- | --- |
| Correctness | none | prose only |

#### Auto-applicable

| # | Finding | Tool + rule cited | Fix | Commit |
| --- | --- | --- | --- | --- |
| — | none | | | |

#### Agent-resolvable

| # | Finding | Test | Before → after | CI | Brief alignment | Commit |
| --- | --- | --- | --- | --- | --- | --- |
| — | none | | | | | |

#### Needs sign-off

| # | Finding | Fix applied | Route reason | Commit | Checklist ID |
| --- | --- | --- | --- | --- | --- |
| 1 | heading wording | reworded | prose on a public surface | `abc1234` | PS-1 |

#### Needs human judgment

| # | Fork | Ladder record | Outcome | Options |
| --- | --- | --- | --- | --- |
| — | none | | | |

#### Declined log

| # | Finding | Validation summary | Rationale | Where re-raisable |
| --- | --- | --- | --- | --- |
| — | none | | | |

#### Pending sign-off

- [ ] **PS-1** heading wording · commit `abc1234`
  - Reject with: `git revert abc1234`

EOF
# One step table per in-run point, as step-record.sh renders them with the
# heading demoted under the record's own.
for point in pre-implementation pre-ci convergence pre-pr; do
  printf '\n#### Steps at `%s` (run `000001`)\n\n' "$point"
  printf '| # | Step | Kind | Outcome |\n| --- | --- | --- | --- |\n'
  printf '| 1 | step-%s | skill | passed |\n' "$point"
done >>"$in/audit.md"
POINT_HEADINGS='Steps at `pre-implementation`
Steps at `pre-ci`
Steps at `convergence`
Steps at `pre-pr`'
{
  cat "$in/audit.md"
  printf '\n#### Steps at `post-pr` (run `000001`)\n\n'
  printf '| # | Step | Kind | Outcome |\n| --- | --- | --- | --- |\n'
  printf '| 1 | step-post-pr | prompt | passed |\n'
} >"$in/audit-post-pr.md"

# SR_HEADER — the header row of the step tables scripts/step-record.sh renders,
# which the file home's not-fired post-pr table must match.
git init -q "$tmp/sr"
git -C "$tmp/sr" -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
  commit -q --allow-empty -m "chore: base"
sr_run=$("$ROOT/scripts/step-record.sh" --worktree "$tmp/sr" new-run)
"$ROOT/scripts/step-record.sh" --worktree "$tmp/sr" write --completion --run "$sr_run" --point pre-pr \
  --head "$(git -C "$tmp/sr" rev-parse HEAD)" >/dev/null
SR_HEADER=$("$ROOT/scripts/step-record.sh" --worktree "$tmp/sr" render --run "$sr_run" | grep '^| # |')
[ -n "$SR_HEADER" ] || fail "fixture: step-record.sh rendered no table header"

# run_render <home|none> [overrides...], and run_land [overrides...] below,
# set OUT, ERR, RC. A later flag overrides an earlier one, so a case names only
# what it changes. The file home gets the default record path for the flight
# id in effect, ahead of the overrides, so a case can still replace it.
defaults() {
  args=(--flight-id "$FID" --ask-file "$in/ask.txt" --grounds-file "$in/grounds.txt"
    --summary-file "$in/summary.md" --verification-file "$in/verification.md"
    --audit-file "$in/audit.md" --handle "$HANDLE")
}
with_record_path() {
  _id=$FID
  _prev=''
  for _a in "$@"; do
    [ "$_prev" = --flight-id ] && _id=$_a
    _prev=$_a
  done
  args+=(--record-path "specs/_flights/$_id.md")
}
run_render() {
  defaults
  if [ "$1" = none ]; then
    shift
    set -- render "${args[@]}" "$@"
  else
    _home=$1
    shift
    [ "$_home" = file ] && with_record_path "$@"
    set -- render --home "$_home" "${args[@]}" "$@"
  fi
  OUT=$(/bin/sh "$SCRIPT" "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}

# lead_of / collapsed_of — the text above the collapse, and inside it.
lead_of() { printf '%s\n' "$1" | awk '/^<details>$/ {exit} {print}'; }
collapsed_of() { printf '%s\n' "$1" | awk '/^<details>$/ {on=1} on {print} /^<\/details>$/ {exit}'; }

# --- 1, 2, 3: both homes carry the contract, human-first, neutralized -------

for home in pr file; do
  run_render "$home"
  [ "$RC" -eq 0 ] || {
    fail "render --home $home exited $RC: $ERR"
    continue
  }
  lead=$(lead_of "$OUT")
  body=$(collapsed_of "$OUT")
  printf '%s\n' "$OUT" >"$tmp/record-$home.md"
  lint_emitted markdown flight-record.sh "$tmp/record-$home.md" \
    || fail "$home: the rendered record must pass the markdown lint"

  printf '%s\n' "$OUT" | head -n 1 | grep -qx "<!-- planwright:flight-record id=$FID home=$home -->" \
    || fail "$home: the record must open with its marker line"
  [ "$(printf '%s\n' "$OUT" | tail -n 1)" = "<!-- planwright:flight-record-end -->" ] \
    || fail "$home: the record must close with its end marker"

  printf '%s\n' "$lead" | grep -qx '## Summary' || fail "$home: the lead must open with a summary"
  printf '%s\n' "$lead" | grep -q 'Corrects the misspelled product name' || fail "$home: the lead must carry the summary"
  printf '%s\n' "$lead" | grep -qx '## Verification' || fail "$home: the lead must carry the verification heading"
  printf '%s\n' "$lead" | grep -q 'mise run lint' || fail "$home: the lead must carry how it was verified"
  printf '%s\n' "$lead" | grep -q 'PS-1' || fail "$home: the lead must name the pending sign-off items"
  [ "$(printf '%s\n' "$lead" | grep -nx '## Summary' | cut -d: -f1)" -lt \
    "$(printf '%s\n' "$lead" | grep -nx '## Verification' | cut -d: -f1)" ] \
    || fail "$home: the summary must lead the verification"
  for leak in Plawnright 'Fixes #12' '@someone' 'The ask'; do
    printf '%s\n' "$lead" | grep -qF "$leak" && fail "$home: the lead restates the prompt ('$leak')"
  done

  for el in '### The ask' '### Route and grounds' 'one-file prose fix' '### Record home' \
    '### Rigor scoping' 'None applied' '### Worker handle' "$HANDLE" '### Revert path' \
    '### Review and step audit' 'Lens coverage' 'Auto-applicable' 'Agent-resolvable' \
    'Needs sign-off' 'Needs human judgment' 'Declined log' 'Pending sign-off' \
    '- [ ] **PS-1**'; do
    printf '%s\n' "$body" | grep -qF -- "$el" || fail "$home: the collapsed record is missing '$el'"
  done
  # Every fired point's step table (REQ-E1.6, REQ-C1.7).
  while IFS= read -r el; do
    printf '%s\n' "$body" | grep -qF -- "#### $el" || fail "$home: the collapsed record is missing the table '$el'"
  done <<EOF
$POINT_HEADINGS
EOF
  if [ "$home" = pr ]; then
    # Before post-pr fires there is no post-pr table, and the pr home never
    # invents one.
    printf '%s\n' "$body" | grep -qF 'Steps at `post-pr`' \
      && fail "pr: a record rendered before post-pr fired must carry no post-pr table"
  else
    # REQ-C1.11: the file home opens no PR, so post-pr never fires; the
    # renderer writes the not-fired row and why.
    post=$(printf '%s\n' "$body" | awk '/^#### Steps at `post-pr`/ {on=1} on && /^<\/details>$/ {exit} on')
    [ -n "$post" ] || fail "file: the record must carry the post-pr table"
    printf '%s\n' "$post" | grep -q '^| not fired |' || fail "file: the post-pr table must carry a not-fired row: $post"
    printf '%s\n' "$post" | grep -q 'no PR' || fail "file: the not-fired row must say why: $post"
    [ "$(printf '%s\n' "$post" | grep '^| # |')" = "$SR_HEADER" ] \
      || fail "file: the not-fired table must carry step-record.sh's columns (got: $(printf '%s\n' "$post" | grep '^| # |'))"
  fi
  printf '%s\n' "$body" | grep -q 'Plawnright' || fail "$home: the collapsed record must quote the ask"
  if [ "$home" = pr ]; then
    printf '%s\n' "$body" | grep -q 'draft PR body' || fail "pr: the record must name its home"
    printf '%s\n' "$body" | grep -q 'Close the draft PR unmerged' || fail "pr: the default revert path"
  else
    printf '%s\n' "$body" | grep -qF "specs/_flights/$FID.md" || fail "file: the record must name its file"
    printf '%s\n' "$body" | grep -qF "planwright/flight/$FID" || fail "file: the record must name its branch"
    printf '%s\n' "$body" | grep -q 'one revert undoes record and work together' || fail "file: the default revert path"
  fi

  # Neutralization: every structural line sits at column zero exactly once;
  # nothing from the ask reaches column zero.
  [ "$(printf '%s\n' "$OUT" | grep -cx '</details>')" -eq 1 ] || fail "$home: the ask forged a closing tag"
  [ "$(printf '%s\n' "$OUT" | grep -cx '<!-- planwright:flight-record-end -->')" -eq 1 ] \
    || fail "$home: the ask forged the end marker"
  [ "$(printf '%s\n' "$OUT" | grep -cx '## Summary')" -eq 1 ] || fail "$home: the ask forged a heading"
  printf '%s\n' "$OUT" | grep -qx '  </details>' || fail "$home: the ask's lines must be indented inside the fence"
  # The fence around the ask is longer than any backtick run inside it, so the
  # ask's own fences cannot close it.
  fence=$(printf '%s\n' "$body" | awk '/^### The ask$/ {on=1} on && /^`+text$/ {sub(/text$/, ""); print; exit}')
  [ "${#fence}" -ge 6 ] || fail "$home: the ask's fence must outrun its longest backtick run (got '$fence')"
  closes=$(printf '%s\n' "$body" | grep -cx -- "$fence")
  [ "$closes" -eq 1 ] || fail "$home: the ask's fence must close exactly once ($closes)"

  # Sanitization.
  case $OUT in *"$ESC"*) fail "$home: a control byte reached the record" ;; esac
  case $OUT in *"$ZWSP"*) fail "$home: an invisible character reached the record" ;; esac
  case $OUT in *"$TOKEN"*) fail "$home: a token-shaped secret reached the record" ;; esac
  printf '%s\n' "$body" | grep -q 'redacted: github-token' || fail "$home: the redaction must be marked"
  printf '%s\n' "$body" | grep -q 'hiddenjoin' || fail "$home: the stripped ask line must survive, stripped"
  printf '%s\n' "$body" | grep -q 'the token is' && fail "$home: a flagged line must be redacted whole"
  ask_sec=$(printf '%s\n' "$body" | awk '/^### The ask$/ {on=1} /^### Route and grounds$/ {on=0} on')
  printf '%s\n' "$ask_sec" | grep -q 'were stripped from it' || fail "$home: the ask section must note its strip"
  printf '%s\n' "$ask_sec" | grep -q 'redacted whole' || fail "$home: the ask section must note its redaction"
  printf '%s\n' "$body" | awk '/^### Record home$/ {on=1; next} /^### / {on=0} on' \
    | grep -q 'declared at routing time' || fail "$home: the record home must be stated as declared at routing time"
done

# A clean ask carries neither note.
printf 'Fix the heading typo.\n' >"$in/ask-clean.txt"
run_render pr --ask-file "$in/ask-clean.txt"
[ "$RC" -eq 0 ] || fail "render of a clean ask exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -Eq 'were stripped|redacted whole' && fail "a clean ask must carry no sanitization note"

# Hostile grounds stay inside their fence; grounds must be one line.
printf '</details>\n' >"$in/grounds-tag.txt"
run_render pr --grounds-file "$in/grounds-tag.txt"
[ "$RC" -eq 0 ] || fail "render with hostile grounds exited $RC: $ERR"
[ "$(printf '%s\n' "$OUT" | grep -cx '</details>')" -eq 1 ] || fail "the grounds forged a closing tag"
printf 'one\ntwo\n' >"$in/grounds-two.txt"
run_render pr --grounds-file "$in/grounds-two.txt"
[ "$RC" -eq 2 ] || fail "two-line grounds must be refused with 2 (got $RC)"
printf 'g%.0s' $(seq 1 1100) >"$in/grounds-long.txt"
run_render pr --grounds-file "$in/grounds-long.txt"
[ "$RC" -eq 2 ] || fail "grounds over the cap must be refused with 2 (got $RC)"
# A code point nested inside another strips to nothing, and is noted.
printf 'Fix it %s%s%s%s now.\n' "$(printf '\342\200')" "$ZWSP" "$(printf '\213')" "$ZWSP" >"$in/ask-nested.txt"
run_render pr --ask-file "$in/ask-nested.txt"
printf '%s\n' "$OUT" | grep -qx '  Fix it  now.' || fail "a nested invisible code point must strip to nothing"
printf '%s\n' "$OUT" | grep -q 'were stripped from it' || fail "a nested strip must be noted"

# The lead names every pending item once, in order.
{
  cat "$in/audit.md"
  printf -- '- [ ] **PS-2** second item\n- [ ] **PS-1** repeated\n'
} >"$in/audit-ps.md"
run_render pr --audit-file "$in/audit-ps.md"
lead_of "$OUT" | grep -qF 'Pending sign-off:** PS-1, PS-2 (' || fail "the lead must list PS-1, PS-2 once each, in order"
# Only an item's own leading ID counts: a checked item another one mentions
# stays out of the lead.
{
  sed 's/^- \[ \] \*\*PS-1\*\*/- [x] **PS-1**/' "$in/audit.md"
  printf -- '- [ ] **PS-2** waits on PS-1\n'
} >"$in/audit-ps-ref.md"
run_render pr --audit-file "$in/audit-ps-ref.md"
lead_of "$OUT" | grep -qF 'Pending sign-off:** PS-2 (' || fail "the lead must list only PS-2: $(lead_of "$OUT" | grep 'Pending sign-off')"
# The generated checklist carries no checkbox: a bare entry is pending too.
{
  sed 's/^- \[ \] \*\*PS-1\*\*/- **PS-1**/' "$in/audit.md"
  printf -- '- **PS-3** a bare entry\n'
} >"$in/audit-ps-bare.md"
run_render pr --audit-file "$in/audit-ps-bare.md"
lead_of "$OUT" | grep -qF 'Pending sign-off:** PS-1, PS-3 (' || fail "the lead must list bare entries PS-1, PS-3: $(lead_of "$OUT" | grep 'Pending sign-off')"

# An ask or grounds without a final newline still gets its fence closed on a
# line of its own.
printf 'Fix the README typo please' >"$in/ask-nonl.txt"
printf 'automatic: low stake' >"$in/grounds-nonl.txt"
run_render pr --ask-file "$in/ask-nonl.txt" --grounds-file "$in/grounds-nonl.txt"
[ "$RC" -eq 0 ] || fail "render of an ask without a final newline exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qx '  Fix the README typo please' || fail "the unterminated ask line must stand alone"
printf '%s\n' "$OUT" | grep -qx '  automatic: low stake' || fail "the unterminated grounds line must stand alone"
[ "$(printf '%s\n' "$OUT" | grep -cx '```')" -eq 2 ] || fail "both fences must close on their own line"

# Grounds the screen touched say so, as the ask does.
printf 'automatic: key %s here\n' "$TOKEN" >"$in/grounds-secret.txt"
run_render pr --grounds-file "$in/grounds-secret.txt"
[ "$RC" -eq 0 ] || fail "render with a secret in the grounds exited $RC: $ERR"
case $OUT in *"$TOKEN"*) fail "a token-shaped secret in the grounds reached the record" ;; esac
collapsed_of "$OUT" | awk '/^### Route and grounds$/ {on=1} /^### Record home$/ {on=0} on' \
  | grep -q 'redacted whole' || fail "the grounds section must note its redaction"
printf 'automatic: low%s stake\n' "$ZWSP" >"$in/grounds-invis.txt"
run_render pr --grounds-file "$in/grounds-invis.txt"
[ "$RC" -eq 0 ] || fail "render with invisible grounds exited $RC: $ERR"
collapsed_of "$OUT" | awk '/^### Route and grounds$/ {on=1} /^### Record home$/ {on=0} on' \
  | grep -q 'were stripped' || fail "the grounds section must note a strip"

# An uppercase key assignment in the ask is caught and redacted.
UPPER_VAL="Zq9$(printf 'x%.0s' $(seq 1 24))"
printf 'Use the new one.\nAPI_KEY=%s\n' "$UPPER_VAL" >"$in/ask-upper.txt"
run_render pr --ask-file "$in/ask-upper.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with an uppercase key assignment exited $RC: $ERR"
case $OUT in *"$UPPER_VAL"*) fail "an uppercase key assignment reached the record" ;; esac
printf '%s\n' "$OUT" | grep -q 'redacted: opaque-assignment' || fail "an uppercase key assignment must be redacted"

# A pasted private key is redacted from its BEGIN line through its END line,
# or to the end of the ask when it has none. Assembled at run time so this
# file carries no key block for a scanner to trip over.
KEY_BEGIN="-----BEGIN RSA PRIVATE ""KEY-----"
KEY_END="-----END RSA PRIVATE ""KEY-----"
KEY_BODY1="MIIEowIBAAKCAQEAkeybodyLineOne"
KEY_BODY2="kEyBoDyLiNeTwOzzzzzzzzzzzzzzzz"
printf 'Use this key:\n%s\n%s\n%s\n%s\nThen rerun the deploy.\n' \
  "$KEY_BEGIN" "$KEY_BODY1" "$KEY_BODY2" "$KEY_END" >"$in/ask-key.txt"
run_render pr --ask-file "$in/ask-key.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with a key block exited $RC: $ERR"
for part in "$KEY_BODY1" "$KEY_BODY2" "$KEY_END" "$KEY_BEGIN"; do
  case $OUT in *"$part"*) fail "a pasted key block leaked a line: ${part:0:12}" ;; esac
done
printf '%s\n' "$OUT" | grep -q 'redacted: private-key-block' || fail "a key block redaction must be marked"
printf '%s\n' "$OUT" | grep -qx '  Use this key:' || fail "the line before a key block must survive"
printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after a key block's END must survive"
printf '%s\n' "$OUT" | grep -q 'personal data were redacted' \
  && fail "a secret-only redaction must not be noted as personal data"
printf 'Use this key:\n%s\n%s\n%s\n' "$KEY_BEGIN" "$KEY_BODY1" "$KEY_BODY2" >"$in/ask-key-open.txt"
run_render pr --ask-file "$in/ask-key-open.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with an unterminated key block exited $RC: $ERR"
for part in "$KEY_BODY1" "$KEY_BODY2"; do
  case $OUT in *"$part"*) fail "an unterminated key block leaked a line: ${part:0:12}" ;; esac
done
printf '%s\n' "$OUT" | grep -qx '  Use this key:' || fail "the line before an unterminated key block must survive"
# A line that ends one key and begins the next keeps the second key's body
# out: the line's last marker decides.
printf 'Two keys:\n%s\n%s\n%s %s\n%s\n%s\nDone.\n' "$KEY_BEGIN" "$KEY_BODY1" "$KEY_END" "$KEY_BEGIN" \
  "$KEY_BODY2" "$KEY_END" >"$in/ask-key-two.txt"
run_render pr --ask-file "$in/ask-key-two.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with back-to-back keys exited $RC: $ERR"
for part in "$KEY_BODY1" "$KEY_BODY2"; do
  case $OUT in *"$part"*) fail "back-to-back keys leaked a body line: ${part:0:12}" ;; esac
done
printf '%s\n' "$OUT" | grep -qx '  Done.' || fail "the line after back-to-back keys must survive"
# A key whose BEGIN and END share one line opens no block: its END is the
# line's last marker.
printf 'One line:\n%s %s %s\nDone.\n' "$KEY_BEGIN" "$KEY_BODY1" "$KEY_END" >"$in/ask-key-line.txt"
run_render pr --ask-file "$in/ask-key-line.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with a one-line key exited $RC: $ERR"
case $OUT in *"$KEY_BODY1"*) fail "a one-line key leaked its body" ;; esac
printf '%s\n' "$OUT" | grep -qx '  Done.' || fail "the line after a one-line key must survive"
# PGP, SSH2, and PuTTY private keys are blocks too, through their own end, as
# are PEM key types of several words or with a digit.
PGP_BEGIN="-----BEGIN PGP PRIVATE KEY ""BLOCK-----"
PGP_END="-----END PGP PRIVATE KEY ""BLOCK-----"
SSH2_BEGIN="---- BEGIN SSH2 ENCRYPTED PRIVATE ""KEY ----"
SSH2_END="---- END SSH2 ENCRYPTED PRIVATE ""KEY ----"
PUTTY_BEGIN="PuTTY-User-Key-""File-3: ssh-ed25519"
PUTTY_END="Private-""MAC: 0f1e2d3c4b5a69788796a5b4c3d2e1f0"
NANP_IN_KEY="(555) ""234-5678"
WORDS_BEGIN="-----BEGIN ENCRYPTED RSA PRIVATE ""KEY-----"
WORDS_END="-----END ENCRYPTED RSA PRIVATE ""KEY-----"
DIGIT_BEGIN="-----BEGIN SM2 PRIVATE ""KEY-----"
DIGIT_END="-----END SM2 PRIVATE ""KEY-----"
for fmt in "PGP|$PGP_BEGIN|$PGP_END" "SSH2|$SSH2_BEGIN|$SSH2_END" "PuTTY|$PUTTY_BEGIN|$PUTTY_END" \
  "multi-word PEM|$WORDS_BEGIN|$WORDS_END" "digit PEM|$DIGIT_BEGIN|$DIGIT_END"; do
  name=${fmt%%|*}
  rest=${fmt#*|}
  printf 'Use this key:\n%s\n%s\n%s\n%s\nThen rerun the deploy.\n' \
    "${rest%%|*}" "$KEY_BODY1" "$KEY_BODY2" "${rest#*|}" >"$in/ask-key-fmt.txt"
  run_render pr --ask-file "$in/ask-key-fmt.txt"
  [ "$RC" -eq 0 ] || fail "render of an ask with a $name key exited $RC: $ERR"
  for part in "${rest%%|*}" "$KEY_BODY1" "$KEY_BODY2" "${rest#*|}"; do
    case $OUT in *"$part"*) fail "a $name key leaked a line: ${part:0:16}" ;; esac
  done
  printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after a $name key's end must survive"
done
# A block ends only at its own format's end: another format's end marker in
# a key's free-text comment does not publish the rest of the key.
printf 'Use this key:\n%s\nEncryption: none\nComment: %s\nPrivate-Lines: 1\n%s\n%s\nThen rerun the deploy.\n' \
  "$PUTTY_BEGIN" "$KEY_END" "$KEY_BODY2" "$PUTTY_END" >"$in/ask-key-foreign.txt"
run_render pr --ask-file "$in/ask-key-foreign.txt"
[ "$RC" -eq 0 ] || fail "render of a key with a foreign end marker exited $RC: $ERR"
for part in Private-Lines "$KEY_BODY2" "$PUTTY_END"; do
  case $OUT in *"$part"*) fail "a foreign end marker published a key line: ${part:0:16}" ;; esac
done
printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after the key's own end must survive"
# A key's own end marker inside its Comment header does not end it either:
# PuTTY and SSH2 ends count only at the start of a line, and a PEM or PGP end
# never on a Comment line.
for fmt in "PuTTY|$PUTTY_BEGIN|$PUTTY_END" "SSH2|$SSH2_BEGIN|$SSH2_END" "PGP|$PGP_BEGIN|$PGP_END"; do
  name=${fmt%%|*}
  rest=${fmt#*|}
  printf 'Use this key:\n%s\nComment: %s\n%s\n%s\nThen rerun the deploy.\n' \
    "${rest%%|*}" "${rest#*|}" "$KEY_BODY2" "${rest#*|}" >"$in/ask-key-own.txt"
  run_render pr --ask-file "$in/ask-key-own.txt"
  [ "$RC" -eq 0 ] || fail "render of a $name key with its end marker in a comment exited $RC: $ERR"
  case $OUT in *"$KEY_BODY2"*) fail "a $name key's own end marker in its comment published the key" ;; esac
  printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after a $name key's real end must survive"
done
# An indented (spaces or a tab) or quoted key ends at its own prefixed end
# marker, and its prefixed Comment header still ends nothing.
for pfx in '    ' "$(printf '\t')" '> '; do
  for fmt in "PuTTY|$PUTTY_BEGIN|$PUTTY_END" "SSH2|$SSH2_BEGIN|$SSH2_END" "PGP|$PGP_BEGIN|$PGP_END"; do
    name=${fmt%%|*}
    rest=${fmt#*|}
    printf 'Use this key:\n%s%s\n%sComment: %s\n%s%s\n%s%s\nThen rerun the deploy.\n' \
      "$pfx" "${rest%%|*}" "$pfx" "${rest#*|}" "$pfx" "$KEY_BODY2" "$pfx" "${rest#*|}" >"$in/ask-key-pfx.txt"
    run_render pr --ask-file "$in/ask-key-pfx.txt"
    [ "$RC" -eq 0 ] || fail "render of a prefixed $name key exited $RC: $ERR"
    case $OUT in *"$KEY_BODY2"*) fail "a $name key prefixed '$pfx' published its body" ;; esac
    printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' \
      || fail "the line after a $name key prefixed '$pfx' must survive"
  done
done
# A PEM or PGP block ends only at the END line of its own key type: another
# type's END inside it does not publish the rest of the key.
OTHER_END="-----END OPENSSH PRIVATE ""KEY-----"
printf 'Use this key:\n%s\n%s\n%s\n%s\nThen rerun the deploy.\n' \
  "$KEY_BEGIN" "$OTHER_END" "$KEY_BODY2" "$KEY_END" >"$in/ask-key-type.txt"
run_render pr --ask-file "$in/ask-key-type.txt"
[ "$RC" -eq 0 ] || fail "render of a key with another type's END exited $RC: $ERR"
case $OUT in *"$KEY_BODY2"*) fail "another key type's END line published the key body" ;; esac
printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after the key's own END must survive"
# A key that begins and ends on one line ends there: the start-of-line rule
# and the Comment check apply only to lines after the one that opened it.
for shape in "SSH2|Paste: $SSH2_BEGIN $KEY_BODY1 $SSH2_END done" \
  "PuTTY|Paste: $PUTTY_BEGIN $KEY_BODY1 $PUTTY_END" \
  "PEM on a Comment line|Comment: $KEY_BEGIN $KEY_BODY1 $KEY_END"; do
  name=${shape%%|*}
  printf 'Use this key:\n%s\nThen rerun the deploy.\n' "${shape#*|}" >"$in/ask-key-oneline.txt"
  run_render pr --ask-file "$in/ask-key-oneline.txt"
  [ "$RC" -eq 0 ] || fail "render of a one-line $name key exited $RC: $ERR"
  case $OUT in *"$KEY_BODY1"*) fail "a one-line $name key published its body" ;; esac
  printf '%s\n' "$OUT" | grep -qx '  Then rerun the deploy.' || fail "the line after a one-line $name key must survive"
done
# A line inside a key block that the screens also flag is dropped with the
# block: one marker for the key, and no personal-data note from its comment.
printf 'Use this key:\n%s\nComment: call %s\n%s\n%s\nThen rerun the deploy.\n' \
  "$PGP_BEGIN" "$NANP_IN_KEY" "$KEY_BODY1" "$PGP_END" >"$in/ask-key-pii.txt"
run_render pr --ask-file "$in/ask-key-pii.txt"
[ "$RC" -eq 0 ] || fail "render of a key with personal data in its comment exited $RC: $ERR"
[ "$(printf '%s\n' "$OUT" | grep -c '^  \[redacted: ')" -eq 1 ] \
  || fail "a key block must carry one redaction marker: $(printf '%s\n' "$OUT" | grep redacted)"
printf '%s\n' "$OUT" | grep -q 'personal data were redacted' \
  && fail "a key's comment must not raise the personal-data note"

# Personal data in the ask (identity, account, and contact numbers) is
# redacted a whole line at a time and noted; ordinary numbers in an ask are
# not. Fixtures are assembled at run time.
SSN="078-05-""1120"
CARD="4111 1111 ""1111 1111"
IBAN="GB82 WEST ""1234 5698 7654 32"
INTL="+44 20 ""7946 0958"
NANP="(555) ""234-5678"
# Each case is <rule>|<text before>|<value>|<text after>: the value in prose,
# ended by a comma or a period, or set after another number.
for case in "identity|is |$SSN|, thanks." "identity|is |078 05 ""1120|." \
  "account|is |$CARD|, thanks." "account|is |$IBAN|." "account|is |4111111111""111111|, thanks." \
  "account|is |4111-1111-""1111-1111|." "account|is |GB82WEST1234""5698765432|, thanks." \
  "account|is order 12 |$CARD| now." "account|is |3782 822463 ""10005|." \
  "contact|is |$INTL|." "contact|is |$NANP|, thanks." "contact|is |555-234-""5678|." \
  "contact|is |555.234.""5678|, thanks." "contact|is |(555)234-""5678|." \
  "contact|is |1-555-234-""5678|." "contact|is |(555)-234-""5678|." "contact|is |$INTL| 24h support." "account|is ref AB12 |$IBAN|." "account|is |4111-1111-""1111-1111| 12 27." "account|is 2026-10-11 |$CARD|."; do
  rule=personal-data-${case%%|*}
  rest=${case#*|}
  before=${rest%%|*}
  rest=${rest#*|}
  value=${rest%%|*}
  after=${rest#*|}
  printf 'Reach the customer.\nTheir number %s%s%s\n' "$before" "$value" "$after" >"$in/ask-pii.txt"
  run_render pr --ask-file "$in/ask-pii.txt"
  [ "$RC" -eq 0 ] || fail "render of an ask with $rule exited $RC: $ERR"
  case $OUT in *"$value"*) fail "$rule ($value) reached the record" ;; esac
  printf '%s\n' "$OUT" | grep -qF "[redacted: $rule, personal data]" || fail "$rule must be redacted and marked: $(printf '%s\n' "$OUT" | grep redacted)"
  printf '%s\n' "$OUT" | grep -qx '  Reach the customer.' || fail "$rule: an unflagged line must survive"
  collapsed_of "$OUT" | awk '/^### The ask$/ {on=1} /^### Route and grounds$/ {on=0} on' \
    | grep -q 'personal data were redacted whole' || fail "$rule: the ask section must note the personal-data redaction"
  printf '%s\n' "$OUT" | grep -q 'token-shaped secret were redacted' \
    && fail "$rule: a personal-data redaction must not be noted as a secret"
done
printf 'automatic: callback on %s\n' "$NANP" >"$in/grounds-pii.txt"
run_render pr --grounds-file "$in/grounds-pii.txt"
[ "$RC" -eq 0 ] || fail "render with personal data in the grounds exited $RC: $ERR"
case $OUT in *"$NANP"*) fail "personal data in the grounds reached the record" ;; esac
printf '%s\n' "$OUT" | grep -qF '[redacted: personal-data-contact, personal data]' \
  || fail "personal data in the grounds must be marked: $(printf '%s\n' "$OUT" | grep redacted)"
collapsed_of "$OUT" | awk '/^### Route and grounds$/ {on=1} /^### Record home$/ {on=0} on' \
  | grep -q 'Personal data in them was redacted whole' || fail "the grounds section must note the personal-data redaction"
# A line carrying both a secret and personal data is marked as a secret, and
# both notes appear.
printf 'Reach the customer.\nKey %s for %s today\n' "$TOKEN" "$NANP" >"$in/ask-mixed.txt"
run_render pr --ask-file "$in/ask-mixed.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with a secret and personal data on one line exited $RC: $ERR"
case $OUT in *"$TOKEN"* | *"$NANP"*) fail "a mixed line reached the record" ;; esac
printf '%s\n' "$OUT" | grep -q '^  \[redacted: .*personal-data-contact.*, a token-shaped secret\]$' \
  || fail "a mixed line must be marked as a secret naming both rules: $(printf '%s\n' "$OUT" | grep redacted)"
printf '%s\n' "$OUT" | grep -q 'token-shaped secret were redacted whole' || fail "a mixed line must note the secret"
printf '%s\n' "$OUT" | grep -q 'personal data were redacted whole' || fail "a mixed line must note the personal data"
# Near-misses, one per guard: a failed checksum, a digit run inside a hash, a
# `+` glued to a word, a short international number or one with a doubled
# separator, an SSN inside a longer dashed run, with mixed separators, or in
# a range the SSA never issues, a NANP exchange starting with 1 or separators
# that differ, a card issuer digit outside 2 to 6, and groups no card layout
# has.
{
  printf 'Fix PR #646 before 2026-10-11 and bump v0.56.0 to v0.57.0.\n'
  printf 'The race is in test-fleet-stop-sj.sh c20 at line 1234, run 1791679375.\n'
  printf 'Commit 2b6eb007c0ffee1234567890abcdef1234567890 and card 4111 1111 1111 1112.\n'
  printf 'Pin AB12 to issue 555-12-345 and 10.20.30.40, port 8080, +5 lines.\n'
  printf 'Not an IBAN: GB82 WEST 1234 5698 7654 33.\n'
  printf 'Glued GB82 WEST 1234 5698 7654 32abc and GB82WEST12345698765432abc are no IBAN.\n'
  printf 'Blob deadbeef4111111111111111cafe and x+44 20 7946 0958 and call +12 345.\n'
  printf 'Ranges 10-078-05-1120-3 and 1.555.123.4567 stay.\n'
  printf 'Exchange 555-123-4567, area 900-12-3456, sizes 128 256 1024 4096.\n'
  printf 'At 1791679375009 the job ended; 4111 1111 1111 ran short.\n'
  printf 'Mixed 4111-1111 1111-1111 is no card layout.\n'
  printf 'Moved +15000 -3200 and ids 078-05 1120, 078-00-1120, 078-05-0000, 000-12-3456, 666-12-3456.\n'
  printf 'Dialed 555-234.5678; zeros 0000 0000 0000 0000 and 0000000000000000; ports 640 641 642 643 644.\n'
} >"$in/ask-numbers.txt"
run_render pr --ask-file "$in/ask-numbers.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with ordinary numbers exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q 'redacted' && fail "ordinary numbers must not be redacted: $(printf '%s\n' "$OUT" | grep redacted)"
# Known false positive, kept by operator decision: a spaced triple shaped
# like an SSN is redacted as one.
printf 'Reach the customer.\nOpen ports 443 80 8080 on the host.\n' >"$in/ask-ports.txt"
run_render pr --ask-file "$in/ask-ports.txt"
[ "$RC" -eq 0 ] || fail "render of an ask with a port triple exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qF '[redacted: personal-data-identity, personal data]' \
  || fail "a port triple shaped like a spaced SSN is a documented false positive and must stay redacted"

# A long line of IBAN-shaped tokens scans in bounded time. Unbounded, it
# costs a minute of CPU or more, so the margin here (five times a line of
# words its size, plus a second) is far outside what host load moves.
cpu_render() {
  defaults
  TIMEFORMAT=%3U
  { time /bin/sh "$SCRIPT" render --home pr "${args[@]}" --ask-file "$1" >/dev/null 2>&1; } 2>"$tmp/cpu"
  cat "$tmp/cpu"
}
awk 'BEGIN { while (length(s) < 65000) s = s "abcd "; print s }' >"$in/ask-words.txt"
words_cpu=$(cpu_render "$in/ask-words.txt")
# bounded <what> <ask-file> — fail unless rendering <ask-file> stays within
# the margin of the words line.
bounded() {
  _cpu=$(cpu_render "$2")
  awk -v g="$_cpu" -v w="$words_cpu" 'BEGIN { exit !(g <= 5 * w + 1) }' \
    || fail "a long line of $1 must scan in bounded time (${_cpu}s CPU against ${words_cpu}s for words)"
}
awk 'BEGIN { while (length(s) < 65000) s = s "AB12 "; print s }' >"$in/ask-ibanish.txt"
bounded 'IBAN-shaped tokens' "$in/ask-ibanish.txt"
awk 'BEGIN { s = "+1"; while (length(s) < 65000) s = s " 2"; print s }' >"$in/ask-plusrun.txt"
bounded 'digit groups after a +' "$in/ask-plusrun.txt"

# The card scan is bounded: a run of digit groups is searched for a card in
# its first 64 four-digit windows only, so a card that is the 64th window is
# found and one that would be the 65th is not. Pinned by count, not by CPU
# time, which host load skews.
for n in 63 64; do
  awk -v n="$n" -v card="$CARD" 'BEGIN { print "Reach the customer."; for (i = 0; i < n; i++) s = s "1234 "; print "Rows " s card "." }' \
    >"$in/ask-groups.txt"
  run_render pr --ask-file "$in/ask-groups.txt"
  [ "$RC" -eq 0 ] || fail "render of $n digit groups before a card exited $RC: $ERR"
  if [ "$n" -eq 63 ]; then
    printf '%s\n' "$OUT" | grep -qF '[redacted: personal-data-account, personal data]' \
      || fail "a card in the 64th window of a run must be found"
  else
    printf '%s\n' "$OUT" | grep -q 'redacted' \
      && fail "the card scan must stop after 64 windows: $(printf '%s\n' "$OUT" | grep redacted)"
  fi
done

# The IBAN retry is bounded the same way: a candidate that is no IBAN is
# retried from at most 64 of its later IBAN-shaped groups, so an IBAN that is
# the 64th retry is found and one that would be the 65th is not.
for n in 64 65; do
  awk -v n="$n" -v iban="$IBAN" 'BEGIN { for (i = 0; i < n; i++) s = s "AB12 "; print "Pay ref " s iban "." }' \
    >"$in/ask-ibanrun.txt"
  run_render pr --ask-file "$in/ask-ibanrun.txt"
  [ "$RC" -eq 0 ] || fail "render of $n IBAN-shaped tokens before an IBAN exited $RC: $ERR"
  if [ "$n" -eq 64 ]; then
    printf '%s\n' "$OUT" | grep -qF '[redacted: personal-data-account, personal data]' \
      || fail "an IBAN that is the 64th retry of a candidate must be found"
  else
    printf '%s\n' "$OUT" | grep -q 'redacted' \
      && fail "the IBAN retry must stop after 64 groups: $(printf '%s\n' "$OUT" | grep redacted)"
  fi
done

# A non-ASCII temp directory neither lets a finding pass nor misplaces its
# redaction: the screen reads fixed ASCII names, not the work directory's path.
EMDASH=$(printf '\342\200\224')
mkdir -p "$tmp/t${EMDASH}mp"
defaults
OUT=$(TMPDIR="$tmp/t${EMDASH}mp" /bin/sh "$SCRIPT" render --home pr "${args[@]}" 2>"$tmp/err")
RC=$?
ERR=$(cat "$tmp/err")
[ "$RC" -eq 0 ] || fail "render under a non-ASCII TMPDIR exited $RC: $ERR"
case $OUT in *"$TOKEN"*) fail "under a non-ASCII TMPDIR a token-shaped secret reached the record" ;; esac
printf '%s\n' "$OUT" | grep -q 'redacted: github-token' || fail "under a non-ASCII TMPDIR the redaction must be marked"
printf '%s\n' "$OUT" | grep -q 'hiddenjoin' || fail "under a non-ASCII TMPDIR an unflagged line must survive"
printf 'Rotated the key %s.\n' "$TOKEN" >"$in/secret-tmp.md"
OUT=$(TMPDIR="$tmp/t${EMDASH}mp" /bin/sh "$SCRIPT" render --home pr "${args[@]}" \
  --summary-file "$in/secret-tmp.md" 2>"$tmp/err")
RC=$?
[ "$RC" -eq 2 ] || fail "under a non-ASCII TMPDIR a secret in the summary must be refused with 2 (got $RC)"

# A relative TMPDIR still screens: the work directory is made absolute before
# the screen runs inside it.
mkdir -p "$tmp/reltmp"
defaults
OUT=$(cd "$tmp" && TMPDIR=reltmp /bin/sh "$SCRIPT" render --home pr "${args[@]}" 2>"$tmp/err")
RC=$?
ERR=$(cat "$tmp/err")
[ "$RC" -eq 0 ] || fail "render under a relative TMPDIR exited $RC: $ERR"
case $OUT in *"$TOKEN"*) fail "under a relative TMPDIR a token-shaped secret reached the record" ;; esac
printf '%s\n' "$OUT" | grep -q 'redacted: github-token' || fail "under a relative TMPDIR the redaction must be marked"

# A finding that names no input is refused, never passed: a screen whose
# report this script cannot place has not cleared anything.
mkdir -p "$tmp/foreign/scripts"
cp "$ROOT/scripts/flight-record.sh" "$ROOT/scripts/flight-text.sh" "$ROOT/scripts/flight-id.sh" \
  "$tmp/foreign/scripts/"
printf '#!/bin/sh\nprintf "elsewhere.txt:1: github-token (value redacted)\\n" >&2\nexit 1\n' \
  >"$tmp/foreign/scripts/inception-secret-screen.sh"
defaults
/bin/sh "$tmp/foreign/scripts/flight-record.sh" render --home pr "${args[@]}" >/dev/null 2>"$tmp/err"
RC=$?
[ "$RC" -eq 4 ] || fail "a finding naming no input must fail with 4 (got $RC: $(cat "$tmp/err"))"
grep -q 'no input this script screened' "$tmp/err" \
  || fail "a finding naming no input must be refused as unplaced: $(cat "$tmp/err")"

# CR line endings stay line breaks, and a CRLF ask is not flagged as stripped.
printf 'first line\r\nsecond line\rthird line\r\n' >"$in/ask-cr.txt"
run_render pr --ask-file "$in/ask-cr.txt"
[ "$RC" -eq 0 ] || fail "render of a CR ask exited $RC: $ERR"
for l in first second third; do
  printf '%s\n' "$OUT" | grep -qx "  $l line" || fail "a CR line ending must stay a line break ($l)"
done
printf '%s\n' "$OUT" | grep -q 'were stripped' && fail "line endings are not stripped characters"

# Declared scoping and a supplied revert path replace the defaults.
printf 'Validation ran one pass per finding: a one-line prose change.\n' >"$in/scoping.md"
printf 'Revert commit `abc1234`.\n' >"$in/revert.md"
run_render pr --scoping-file "$in/scoping.md" --revert-file "$in/revert.md"
[ "$RC" -eq 0 ] || fail "render with scoping and revert exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q 'one pass per finding' || fail "the declared scoping must be carried"
printf '%s\n' "$OUT" | grep -q 'None applied' && fail "a declared scoping must replace the none-applied line"
printf '%s\n' "$OUT" | grep -q 'Revert commit `abc1234`' || fail "the supplied revert path must be carried"

# No pending sign-off: the lead says so.
grep -v 'PS-1' "$in/audit.md" >"$in/audit-nops.md"
run_render pr --audit-file "$in/audit-nops.md"
[ "$RC" -eq 0 ] || fail "render with no pending items exited $RC: $ERR"
lead_of "$OUT" | grep -q 'Pending sign-off:\*\* none' || fail "the lead must say when nothing is pending"

# --- 2: a lead that restates the ask is refused ------------------------------

printf 'Fix the typo in the README heading, it reads Plawnright.\n' >"$in/summary-restated.md"
run_render pr --summary-file "$in/summary-restated.md"
[ "$RC" -eq 2 ] || fail "a summary restating the ask must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'restates the ask' || fail "the restated-prompt refusal must say why: $ERR"
printf 'FIX THE TYPO in the   README heading, it reads Plawnright.\n' >"$in/verification-restated.md"
for home in pr file; do
  run_render "$home" --verification-file "$in/verification-restated.md"
  [ "$RC" -eq 2 ] || fail "$home: a verification restating the ask, up to case and spacing, must be refused (got $RC)"
done
printf 'Fix the README typo\n' >"$in/ask-short.txt"
printf 'We fix the readme typo now.\n' >"$in/summary-short.txt"
run_render pr --ask-file "$in/ask-short.txt" --summary-file "$in/summary-short.txt"
[ "$RC" -eq 2 ] || fail "a short ask restated whole must be refused (got $RC)"
printf 'Thanks for the review\nFix the heading and the footer.\n' >"$in/ask-common.txt"
printf 'Thanks for the review, done: see below.\n' >"$in/summary-common.txt"
run_render pr --ask-file "$in/ask-common.txt" --summary-file "$in/summary-common.txt"
[ "$RC" -eq 0 ] || fail "a lead sharing a short line with the ask must render (got $RC: $ERR)"
printf 'Fix the crash in\nscripts/flight-dispatch.sh\nwhen run twice\n' >"$in/ask-ident.txt"
printf 'Fixed a crash in scripts/flight-dispatch.sh on a second run.\n' >"$in/summary-ident.txt"
run_render pr --ask-file "$in/ask-ident.txt" --summary-file "$in/summary-ident.txt"
[ "$RC" -eq 0 ] || fail "naming a file the ask names is not a restatement (got $RC: $ERR)"
printf 'Dropped the key the ask quoted: [redacted: github-token, a token-shaped secret].\n' >"$in/summary-placeholder.md"
run_render pr --summary-file "$in/summary-placeholder.md"
[ "$RC" -eq 0 ] || fail "a redaction placeholder in the lead is not a restatement (got $RC: $ERR)"

# --- 4: worker inputs are screened -------------------------------------------

while IFS= read -r missing; do
  grep -vF "#### $missing" "$in/audit.md" >"$in/audit-missing.md"
  for home in pr file; do
    run_render "$home" --audit-file "$in/audit-missing.md"
    [ "$RC" -eq 2 ] || fail "$home: an audit missing '$missing' must be refused with 2 (got $RC)"
    printf '%s\n' "$ERR" | grep -qF "$missing" || fail "$home: the missing-element refusal must name '$missing'"
  done
done <<EOF
Lens coverage
Auto-applicable
Agent-resolvable
Needs sign-off
Needs human judgment
Declined log
Pending sign-off
$POINT_HEADINGS
EOF

# The pr home carries the post-pr table once the point has fired (the re-emit
# after post-pr); the file home, where it never fires, refuses one.
run_render pr --audit-file "$in/audit-post-pr.md"
[ "$RC" -eq 0 ] || fail "pr: an audit carrying the post-pr table must render (got $RC: $ERR)"
printf '%s\n' "$OUT" | grep -q '^| 1 | step-post-pr |' || fail "pr: the fired post-pr table must reach the record"
run_render file --audit-file "$in/audit-post-pr.md"
[ "$RC" -eq 2 ] || fail "file: an audit carrying a post-pr table must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'post-pr' || fail "file: the post-pr refusal must name the point: $ERR"
# The re-emit after post-pr renders with --post-pr, which requires that
# table, so a re-emit that forgot it is refused rather than published.
run_render pr --post-pr --audit-file "$in/audit-post-pr.md"
[ "$RC" -eq 0 ] || fail "pr: a post-pr re-emit carrying the table must render (got $RC: $ERR)"
run_render pr --post-pr
[ "$RC" -eq 2 ] || fail "pr: a post-pr re-emit without the post-pr table must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'post-pr' || fail "pr: the missing post-pr table must be named: $ERR"
run_render file --post-pr
[ "$RC" -eq 2 ] || fail "file: --post-pr is a pr-home option and must be refused (got $RC)"

for tag in '</details>' '<details>' '  <summary>x</summary>' '<!-- planwright:flight-record-end -->'; do
  {
    cat "$in/audit.md"
    printf '%s\n' "$tag"
  } >"$in/audit-tag.md"
  run_render pr --audit-file "$in/audit-tag.md"
  [ "$RC" -eq 2 ] || fail "a structural line ('$tag') in the audit must be refused with 2 (got $RC)"
done

# Markup that would swallow the rest of the record: an unclosed comment, an
# HTML block opener, an inline collapse tag, an unbalanced fence.
for bad in '<!-- a note' '<pre>' '  <script>' '<![CDATA[' 'see x </details> here' \
  'open <details><summary>y' '```sh' '~~~~' '<div>' '<span>' '<!-- x --> <!-- y' '<!-->' \
  '> <!-- a note' '- <!-- a note' '1. <!-- note' 'See a <b>bold</b> word.' '#### Detail' '## Summary' \
  '> ## Verification' '- # Top' '[^1]: a note' '> [^1]: a note' '- [^1]: a note'; do
  printf 'Corrects the name.\n%s\n' "$bad" >"$in/summary-markup.md"
  run_render pr --summary-file "$in/summary-markup.md"
  [ "$RC" -eq 2 ] || fail "a summary carrying '$bad' must be refused with 2 (got $RC)"
done
# A collapse tag or a record marker at column zero is refused even inside a
# fence, and an HTML block, a comment, or a list-indented fence shelters
# nothing, since their ends cannot be tracked line by line.
for bad in '```\n</details>\n```' '<div>\n```\n</details>\n```' '- a\n  ```\n</details>\n  ```' \
  '<!-- a\n--> </details>' '```\n<!-- planwright:flight-record-end -->\n```' \
  '- a\n  ```\n<pre>\n  ```' '- a\n  ```\n```' '- a\n  ```\n<!-- hidden\n  ```'; do
  # shellcheck disable=SC2059 # the case carries its own \n escapes
  printf "Corrects the name.\n$bad\n" >"$in/audit-shelter.md"
  cat "$in/audit.md" "$in/audit-shelter.md" >"$in/audit-sheltered.md"
  run_render pr --audit-file "$in/audit-sheltered.md"
  [ "$RC" -eq 2 ] || fail "a sheltered collapse tag or marker must be refused ($bad, got $RC)"
done
# Multi-line shapes: a balanced tilde fence, and setext headings that would
# forge the record's own sections.
for bad in '~~~\nx\n~~~' 'Verification\n---\n\nForged.' 'Top\n===' '> Top\n> ---' '- a\n  - Top\n    ---' \
  '10. Top\n    ===' '``` `x`\n---' '```\nx\n  ```\n  </details>\n```' \
  '```\nx\n   ```\n   <!-- planwright:flight-record-end -->\n```' '10. a\n    # Forged' '- a\n\t# Forged'; do
  # shellcheck disable=SC2059 # the case carries its own \n escapes
  printf "Corrects the name.\n\n$bad\n" >"$in/summary-multi.md"
  run_render pr --summary-file "$in/summary-multi.md"
  [ "$RC" -eq 2 ] || fail "a summary carrying '$bad' must be refused with 2 (got $RC)"
done
# Inside a column-zero fence, HTML is code: allowed off column zero.
printf 'Ran the checks.\n\n```sh\n  cat <<EOF\n  sort <in.txt\n  EOF\n```\n' >"$in/verification-code.md"
run_render pr --verification-file "$in/verification-code.md"
[ "$RC" -eq 0 ] || fail "HTML-shaped code inside a fence must render (got $RC: $ERR)"
printf 'Ran the checks.\n\n```\n</details>\n```\n' >"$in/verification-col0.md"
run_render pr --verification-file "$in/verification-col0.md"
[ "$RC" -eq 2 ] || fail "a fenced line starting with < at column zero must be refused (got $RC)"

# The audit's headings nest under the record's own, so none may outrank it.
{
  cat "$in/audit.md"
  printf '## Extra\n'
} >"$in/audit-h2.md"
run_render pr --audit-file "$in/audit-h2.md"
[ "$RC" -eq 2 ] || fail "an audit heading above #### must be refused (got $RC)"
{
  cat "$in/audit.md"
  printf -- '- a\n  - b\n    ### Forged\n'
} >"$in/audit-deep.md"
run_render pr --audit-file "$in/audit-deep.md"
[ "$RC" -eq 2 ] || fail "an audit heading deep in a list item above #### must be refused (got $RC)"
# Balanced column-zero fences and Markdown emphasis are fine.
printf 'Corrects the name.\n\n```sh\nmise run lint\n```\n\n````\nx\n`````\n\nSee a **bold** word.\n' >"$in/verification-ok.md"
run_render pr --verification-file "$in/verification-ok.md"
[ "$RC" -eq 0 ] || fail "balanced fences and emphasis must render (got $RC: $ERR)"
# Blank runs collapse, trailing whitespace and edge blank lines go, and an
# interior blank line stays.
printf '\n\nFirst paragraph.   \n\n\n\nSecond paragraph.\n\n\n' >"$in/summary-blanks.md"
run_render pr --summary-file "$in/summary-blanks.md"
[ "$RC" -eq 0 ] || fail "render of a blank-heavy summary exited $RC: $ERR"
lead=$(lead_of "$OUT")
printf '%s\n' "$lead" | awk '/^## Summary$/ {on=1; next} /^## Verification$/ {exit} on' >"$tmp/sum.sec"
[ "$(cat "$tmp/sum.sec")" = "$(printf '\nFirst paragraph.\n\nSecond paragraph.\n')" ] \
  || fail "the summary must be normalized: $(od -c "$tmp/sum.sec" | head -4)"

printf 'Rotated the key %s.\n' "$TOKEN" >"$in/secret.md"
for flag in --summary-file --verification-file --scoping-file --revert-file; do
  run_render pr "$flag" "$in/secret.md"
  [ "$RC" -eq 2 ] || fail "a token-shaped secret in $flag must be refused with 2 (got $RC)"
  case $ERR in *"$TOKEN"*) fail "the $flag secret refusal must not echo the secret" ;; esac
done
{
  cat "$in/audit.md"
  cat "$in/secret.md"
} >"$in/audit-secret.md"
run_render pr --audit-file "$in/audit-secret.md"
[ "$RC" -eq 2 ] || fail "a token-shaped secret in the audit must be refused with 2 (got $RC)"

printf 'Corrects the name.\n</DETAILS>\n' >"$in/summary-upper.md"
run_render pr --summary-file "$in/summary-upper.md"
[ "$RC" -eq 2 ] || fail "an uppercase collapse tag must be refused (got $RC)"
printf '<!-- planwright:flight-record id=x home=pr -->\n' >"$in/verification-marker.md"
run_render pr --verification-file "$in/verification-marker.md"
[ "$RC" -eq 2 ] || fail "a record start marker in the verification must be refused (got $RC)"
printf 'Scoped.\n</details>\n' >"$in/tag.md"
for flag in --scoping-file --revert-file; do
  run_render pr "$flag" "$in/tag.md"
  [ "$RC" -eq 2 ] || fail "a collapse tag in $flag must be refused (got $RC)"
done
printf 'Scoped%s to one pass.\n' "$ZWSP" >"$in/scoping-invis.md"
run_render pr --scoping-file "$in/scoping-invis.md"
[ "$RC" -eq 0 ] || fail "render with an invisible character in the scoping exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qF 'Scoped to one pass.' || fail "the stripped scoping must still reach the record"
case $OUT in *"$ZWSP"*) fail "an invisible character in the scoping reached the record" ;; esac

sed 's/^#### Declined log$/See the Declined log above./' "$in/audit.md" >"$in/audit-prose.md"
run_render pr --audit-file "$in/audit-prose.md"
[ "$RC" -eq 2 ] || fail "a contract element named only in prose must be refused (got $RC)"

: >"$in/empty.md"
run_render pr --summary-file "$in/empty.md"
[ "$RC" -eq 2 ] || fail "an empty summary must be refused with 2 (got $RC)"
printf ' \t\n\n' >"$in/blank.txt"
printf '%s\n' "$ZWSP" >"$in/invis-only.txt"
for flag in --ask-file --grounds-file; do
  for f in blank.txt invis-only.txt; do
    run_render pr "$flag" "$in/$f"
    [ "$RC" -eq 2 ] || fail "$flag holding only $f must be refused with 2 (got $RC)"
  done
done
run_render pr --audit-file "$in/nonexistent.md"
[ "$RC" -eq 2 ] || fail "a missing input file must be refused with 2 (got $RC)"

for bad in 'Bad_Id' '../escape-0a1b2c3d' 'no-uid'; do
  run_render pr --flight-id "$bad"
  [ "$RC" -eq 2 ] || fail "a malformed flight id must be refused with 2 (got $RC for $bad)"
done
run_render pr --handle 'bad handle'
[ "$RC" -eq 2 ] || fail "a malformed worker handle must be refused with 2 (got $RC)"
for h in '-leading' '.leading' "$(printf 'h%.0s' $(seq 1 129))"; do
  run_render pr --handle "$h"
  [ "$RC" -eq 2 ] || fail "the worker handle '${h:0:12}' must be refused with 2 (got $RC)"
done
run_render pr --handle ''
[ "$RC" -eq 2 ] || fail "a missing worker handle must be refused with 2 (got $RC)"
run_render pr --repo-root "$tmp"
[ "$RC" -eq 2 ] || fail "render must refuse --repo-root with 2 (got $RC)"
run_render elsewhere
[ "$RC" -eq 2 ] || fail "an unknown home must be refused with 2 (got $RC)"
run_render none
[ "$RC" -eq 2 ] || fail "render without --home must be refused with 2 (got $RC)"

# --- 5: the PR body limit -----------------------------------------------------

{
  cat "$in/audit.md"
  for _i in $(seq 1 1000); do
    printf '| %s | a declined finding with enough words to take up a row of the log |\n' "$_i"
  done
} >"$in/audit-big.md"
run_render pr --audit-file "$in/audit-big.md"
[ "$RC" -eq 3 ] || fail "a PR-home record over the body limit must be refused with 3 (got $RC)"
[ -z "$OUT" ] || fail "an over-limit record must print nothing"
printf '%s\n' "$ERR" | grep -q 'the ask alone is' || fail "the body-limit refusal must say how much of it is the ask: $ERR"
run_render file --audit-file "$in/audit-big.md"
[ "$RC" -eq 0 ] || fail "the file home carries no body limit (got $RC: $ERR)"

# --- 6: the no-remote arm commits exactly one record file ---------------------

gitc() {
  _r=$1
  shift
  git -C "$_r" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}
repo="$tmp/repo"
git -c init.defaultBranch=main init -q "$repo"
printf 'Plawnright\n' >"$repo/README.md"
gitc "$repo" add -A
gitc "$repo" commit -q -m init
gitc "$repo" checkout -q -b "planwright/flight/$FID"
printf 'Planwright\n' >"$repo/README.md"
gitc "$repo" commit -q -am 'docs: fix the heading'
work_head=$(git -C "$repo" rev-parse HEAD)

run_land() {
  defaults
  with_record_path "$@"
  run_land_bare "$@"
}
# run_land_bare — land with no default record path.
run_land_bare() {
  OUT=$(cd "$repo" && GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid \
    GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid \
    /bin/sh "$SCRIPT" land "${args[@]}" "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}

run_land
[ "$RC" -eq 0 ] || fail "land exited $RC: $ERR"
[ "$(git -C "$repo" rev-parse HEAD~1)" = "$work_head" ] || fail "land must add exactly one commit"
changed=$(git -C "$repo" show --name-only --format= HEAD)
[ "$changed" = "specs/_flights/$FID.md" ] || fail "land must commit exactly the record file (got: $changed)"
[ "$(git -C "$repo" log -1 --format=%s)" = "docs(flight): record flight $FID" ] \
  || fail "land's commit subject: $(git -C "$repo" log -1 --format=%s)"
[ "$(git -C "$repo" rev-parse --abbrev-ref HEAD)" = "planwright/flight/$FID" ] || fail "land must stay on the flight branch"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "land must leave the tree clean"
landed=$OUT
run_render file
[ "$(git -C "$repo" show "HEAD:specs/_flights/$FID.md")" = "$OUT" ] \
  || fail "the landed record must be the file-home render"
printf '%s\n' "$landed" | grep -qx "record	specs/_flights/$FID.md" || fail "land must report the record path"
printf '%s\n' "$landed" | grep -qx "commit	$(git -C "$repo" rev-parse HEAD)" || fail "land must report the commit"

before=$(git -C "$repo" rev-parse HEAD)
run_land
[ "$RC" -eq 0 ] || fail "a re-run whose committed record matches must succeed (got $RC: $ERR)"
[ "$(git -C "$repo" rev-parse HEAD)" = "$before" ] || fail "a matching re-run must commit nothing"
printf '%s\n' "$OUT" | grep -qx "commit	$before" || fail "a matching re-run must report the record's commit: $OUT"
printf '%s\n' "$OUT" | grep -qx "record	specs/_flights/$FID.md" || fail "a matching re-run must report the record path: $OUT"
printf 'A different account of the change.\n' >"$in/summary-other.md"
run_land --summary-file "$in/summary-other.md"
[ "$RC" -eq 3 ] || fail "a second record for one flight that differs must be refused with 3 (got $RC)"
[ "$(git -C "$repo" rev-parse HEAD)" = "$before" ] || fail "a refused land must commit nothing"
# A re-run matches only when the checkout still holds the committed record:
# a deleted or edited copy is refused, and left as it was.
rm -f "$repo/specs/_flights/$FID.md"
run_land
[ "$RC" -eq 3 ] || fail "a re-run whose record was deleted from the checkout must be refused with 3 (got $RC: $ERR)"
[ ! -e "$repo/specs/_flights/$FID.md" ] || fail "a refused re-run must not restore the record"
git -C "$repo" checkout -q -- "specs/_flights/$FID.md"
printf 'edited\n' >>"$repo/specs/_flights/$FID.md"
run_land
[ "$RC" -eq 3 ] || fail "a re-run whose record was edited in the checkout must be refused with 3 (got $RC: $ERR)"
[ "$(tail -n 1 "$repo/specs/_flights/$FID.md")" = edited ] || fail "a refused re-run must leave the edited record alone"
git -C "$repo" checkout -q -- "specs/_flights/$FID.md"
[ "$(git -C "$repo" rev-parse HEAD)" = "$before" ] || fail "a refused re-run must commit nothing"

run_land --home pr
[ "$RC" -eq 2 ] || fail "land is the file home only: --home must be refused with 2 (got $RC)"

# The caller passes the record path: land has no default, and refuses a path
# that could leave the checkout, reach .git, or misname the record.
REQ=reqpath-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$REQ" main
req_head=$(git -C "$repo" rev-parse HEAD)
defaults
run_land_bare --flight-id "$REQ"
[ "$RC" -eq 2 ] || fail "land without --record-path must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q -- '--record-path is required' || fail "the refusal must name --record-path: $ERR"
cr=$(printf 'a\033b')
for bad in "../escape/$REQ.md" "specs/../../$REQ.md" "specs/./$REQ.md" "specs//$REQ.md" \
  ".git/$REQ.md" "specs/.git/$REQ.md" "specs/.GIT/$REQ.md" "specs/_flights/other.md" "specs/_flights/$REQ" \
  "specs/$cr/$REQ.md" "specs/a b/$REQ.md" "specs/-x/$REQ.md" "specs/_flights/$REQ.md/" \
  "$tmp/outside-root/$REQ.md" "$tmp/repo-sibling/$REQ.md"; do
  run_land --flight-id "$REQ" --record-path "$bad"
  [ "$RC" -eq 2 ] || fail "land must refuse --record-path '$bad' with 2 (got $RC)"
  printf '%s\n' "$ERR" | grep -q 'refusing --record-path' \
    || fail "the refusal of '$bad' must name the record-path rule: $ERR"
done
long=$(printf '%01100d' 0)
run_land --flight-id "$REQ" --record-path "$long/$REQ.md"
[ "$RC" -eq 2 ] || fail "an over-long --record-path must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'over-long --record-path' || fail "the length refusal must say so: $ERR"
[ "$(git -C "$repo" rev-parse HEAD)" = "$req_head" ] || fail "a refused record path must commit nothing"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "a refused record path must write nothing"
[ -e "$tmp/outside-root" ] && fail "a refused record path wrote outside the checkout"

# The record lands where the caller says, repo-relative or absolute inside the
# worktree, and the record names that path as its home.
run_land --flight-id "$REQ" --record-path "records/flights/$REQ.md"
[ "$RC" -eq 0 ] || fail "land at a passed relative path exited $RC: $ERR"
[ "$(git -C "$repo" show --name-only --format= HEAD)" = "records/flights/$REQ.md" ] \
  || fail "land must commit the record at the passed path"
printf '%s\n' "$OUT" | grep -qx "record	records/flights/$REQ.md" || fail "land must report the passed path: $OUT"
git -C "$repo" show "HEAD:records/flights/$REQ.md" | grep -qF "\`records/flights/$REQ.md\`, committed on" \
  || fail "the landed record must name the passed path as its home"
ABS=abspath-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$ABS" main
run_land --flight-id "$ABS" --record-path "$repo/specs/_flights/$ABS.md"
[ "$RC" -eq 0 ] || fail "land at an absolute path inside the worktree exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qx "record	specs/_flights/$ABS.md" || fail "an absolute path must be reported repo-relative: $OUT"
[ "$(git -C "$repo" show --name-only --format= HEAD)" = "specs/_flights/$ABS.md" ] \
  || fail "an absolute path must commit the record at its repo-relative place"
# An absolute path under a --repo-root spelled through a symlink is inside too.
LNK=linkroot-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$LNK" main
ln -s "$repo" "$tmp/repo-link"
run_land --flight-id "$LNK" --repo-root "$tmp/repo-link" --record-path "$tmp/repo-link/specs/_flights/$LNK.md"
[ "$RC" -eq 0 ] || fail "an absolute path under a symlinked --repo-root exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qx "record	specs/_flights/$LNK.md" \
  || fail "an absolute path under a symlinked --repo-root must be reported repo-relative: $OUT"
rm -f "$tmp/repo-link"
gitc "$repo" checkout -q "planwright/flight/$FID"

# The file home's render names the passed path; the pr home takes none.
run_render file --record-path "records/$FID.md"
[ "$RC" -eq 0 ] || fail "render --home file with a passed path exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -qF "\`records/$FID.md\`, committed on" || fail "render must name the passed path"
defaults
OUT=$(/bin/sh "$SCRIPT" render --home file "${args[@]}" 2>"$tmp/err")
RC=$?
[ "$RC" -eq 2 ] || fail "render --home file without --record-path must be refused with 2 (got $RC)"
run_render file --record-path "$repo/specs/_flights/$FID.md"
[ "$RC" -eq 2 ] || fail "render takes a repo-relative record path only (got $RC)"
run_render pr --record-path "specs/_flights/$FID.md"
[ "$RC" -eq 2 ] || fail "render --home pr must refuse --record-path with 2 (got $RC)"

# Each existing-record guard holds on its own: in HEAD only, on disk only.
rm "$repo/specs/_flights/$FID.md"
run_land
[ "$RC" -eq 3 ] || fail "a record already in HEAD must be refused with 3 (got $RC)"
[ "$(git -C "$repo" rev-parse HEAD)" = "$before" ] || fail "a refused land must commit nothing (in HEAD)"
gitc "$repo" checkout -q -- "specs/_flights/$FID.md"
UNTR=untracked-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$UNTR" main
mkdir -p "$repo/specs/_flights"
printf 'stray\n' >"$repo/specs/_flights/$UNTR.md"
run_land --flight-id "$UNTR"
[ "$RC" -eq 3 ] || fail "an untracked record on disk must be refused with 3 (got $RC)"
[ "$(cat "$repo/specs/_flights/$UNTR.md")" = stray ] || fail "a refused land must leave the stray file alone"
rm -rf "$repo/specs"

# A commit the hooks refuse rolls the record back out.
HOOK=hooked-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$HOOK" main
mkdir -p "$repo/.git/hooks"
printf '#!/bin/sh\nexit 1\n' >"$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
hook_head=$(git -C "$repo" rev-parse HEAD)
run_land --flight-id "$HOOK"
[ "$RC" -eq 4 ] || fail "a refused commit must fail with 4 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'the uncommitted record was removed' || fail "rollback must report removing the record: $ERR"
[ -e "$repo/specs/_flights/$HOOK.md" ] && fail "a refused commit must leave no record file"
[ -z "$(git -C "$repo" diff --cached --name-only)" ] || fail "a refused commit must leave nothing staged"
[ "$(git -C "$repo" rev-parse HEAD)" = "$hook_head" ] || fail "a refused commit must not move HEAD"
rm -f "$repo/.git/hooks/pre-commit"
rm -rf "$repo/specs"

# Races, interleaved deterministically: `git` and `ln` stubs first on PATH run
# a case's action once, at the first call of the case's tool (git unless
# STUB_TOOL says otherwise) whose arguments match the case's pattern, then
# hand every call to the real tool unless the action fails, which fails that
# call instead. The action sees land's pid as STUB_LAND_PID. `diff --cached`
# falls after land's checks and before its write; `ln` is the write; `add`
# and `commit` come after it, and `rm` is the rollback's.
REAL_GIT=$(command -v git)
stub="$tmp/stub"
mkdir -p "$stub"
for _tool in git ln; do
  cat >"$stub/$_tool" <<EOF
#!/bin/sh
case "\${STUB_TOOL:-git}: \$* " in
  "$_tool:"*" \$STUB_ON "*)
    if [ ! -e "\$STUB_DONE" ]; then
      : >"\$STUB_DONE"
      STUB_LAND_PID=\$PPID /bin/sh "\$STUB_ACTION" || exit \$?
    fi
    ;;
esac
exec "$(command -v "$_tool")" "\$@"
EOF
  chmod +x "$stub/$_tool"
done
# run_land_stub <pattern> <action-script> [overrides...]
run_land_stub() {
  _on=$1
  _act=$2
  shift 2
  rm -f "$tmp/stub.done"
  defaults
  with_record_path "$@"
  OUT=$(cd "$repo" && PATH="$stub:$PATH" STUB_ON="$_on" STUB_ACTION="$_act" STUB_DONE="$tmp/stub.done" \
    GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid \
    GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid \
    /bin/sh "$SCRIPT" land "${args[@]}" "$@" 2>"$tmp/err")
  RC=$?
  ERR=$(cat "$tmp/err")
}

# Another run commits the record between this run's checks and its write:
# this run leaves the committed record in place, on disk and in the index.
RACE1=raceone-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$RACE1" main
cat >"$tmp/act-commit-first.sh" <<EOF
mkdir -p "$repo/specs/_flights"
printf 'the other run\n' >"$repo/specs/_flights/$RACE1.md"
"$REAL_GIT" -C "$repo" add -- "specs/_flights/$RACE1.md"
"$REAL_GIT" -C "$repo" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
  commit -q --no-verify -m other -- "specs/_flights/$RACE1.md"
EOF
run_land_stub 'diff --cached' "$tmp/act-commit-first.sh" --flight-id "$RACE1"
[ "$RC" -eq 3 ] || fail "a record committed after land's checks must be refused with 3 (got $RC: $ERR)"
printf '%s\n' "$ERR" | grep -q 'appeared while land ran' \
  || fail "a record committed after land's checks must be refused as appearing: $ERR"
[ "$(cat "$repo/specs/_flights/$RACE1.md" 2>/dev/null)" = 'the other run' ] \
  || fail "a raced land must leave the other run's committed record on disk"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "a raced land must leave no staged deletion: $(git -C "$repo" status --porcelain)"
git -C "$repo" reset -q
rm -rf "$repo/specs"

# Another run commits the record after this run wrote it, so this run's commit
# finds nothing to commit: its rollback leaves the committed record alone.
RACE2=racetwo-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$RACE2" main
cat >"$tmp/act-commit-mine.sh" <<EOF
"$REAL_GIT" -C "$repo" add -- "specs/_flights/$RACE2.md"
"$REAL_GIT" -C "$repo" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
  commit -q --no-verify -m other -- "specs/_flights/$RACE2.md"
EOF
run_land_stub 'add' "$tmp/act-commit-mine.sh" --flight-id "$RACE2"
git -C "$repo" cat-file -e "HEAD:specs/_flights/$RACE2.md" 2>/dev/null \
  || fail "the race fixture must have committed the record"
# The concurrent commit carried this run's own render, so the record landed.
[ "$RC" -eq 0 ] || fail "a record landed identically by a concurrent run must report success (got $RC: $ERR)"
printf '%s\n' "$OUT" | grep -qx "commit	$(git -C "$repo" log -1 --format=%H -- "specs/_flights/$RACE2.md")" \
  || fail "a concurrently landed record must report its commit: $OUT"
[ -f "$repo/specs/_flights/$RACE2.md" ] || fail "a raced rollback must not delete a committed record"
[ -z "$(git -C "$repo" status --porcelain)" ] \
  || fail "a raced rollback must leave no staged deletion: $(git -C "$repo" status --porcelain)"
git -C "$repo" reset -q
rm -rf "$repo/specs"

# An interrupt during the commit rolls the uncommitted record back, so a
# re-run is not refused over a stuck file. The action fails the commit call,
# so the record never reaches HEAD.
INTR=interrupt-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$INTR" main
printf 'kill -TERM "$STUB_LAND_PID"\nexit 1\n' >"$tmp/act-interrupt.sh"
intr_head=$(git -C "$repo" rev-parse HEAD)
run_land_stub 'commit' "$tmp/act-interrupt.sh" --flight-id "$INTR"
[ "$RC" -ne 0 ] || fail "an interrupted land must not report success"
[ "$(git -C "$repo" rev-parse HEAD)" = "$intr_head" ] || fail "an interrupted land must not move HEAD"
[ -z "$(git -C "$repo" status --porcelain)" ] \
  || fail "an interrupted land must leave no record, temp file, or staged entry: $(git -C "$repo" status --porcelain)"
run_land --flight-id "$INTR"
[ "$RC" -eq 0 ] || fail "a re-run after an interrupted land must succeed (got $RC: $ERR)"
git -C "$repo" reset -q
rm -rf "$repo/specs"

# A symlink swapped in for a directory after land's checks is refused before
# the write, and nothing lands outside the checkout.
SWAP=swapped-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$SWAP" main
rm -rf "$tmp/swap-out"
mkdir -p "$tmp/swap-out" "$repo/specs/_flights"
cat >"$tmp/act-swap.sh" <<EOF
rm -rf "$repo/specs/_flights"
ln -s "$tmp/swap-out" "$repo/specs/_flights"
EOF
run_land_stub 'diff --cached' "$tmp/act-swap.sh" --flight-id "$SWAP"
[ "$RC" -eq 3 ] || fail "a symlink swapped in after the checks must be refused with 3 (got $RC: $ERR)"
printf '%s\n' "$ERR" | grep -q 'symlink' || fail "the swapped-symlink refusal must name the symlink: $ERR"
[ -z "$(ls -A "$tmp/swap-out")" ] || fail "a swapped-in symlink carried the write outside the checkout"
rm -rf "$repo/specs"

# A symlink swapped onto an earlier component of a path land still has to
# create makes nothing outside the checkout: directories are made one at a
# time, each checked.
MKD=mkdirswap-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$MKD" main
rm -rf "$tmp/mkdir-out"
mkdir -p "$tmp/mkdir-out" "$repo/specs"
cat >"$tmp/act-mkdir.sh" <<EOF
rm -rf "$repo/specs"
ln -s "$tmp/mkdir-out" "$repo/specs"
EOF
run_land_stub 'diff --cached' "$tmp/act-mkdir.sh" --flight-id "$MKD"
[ "$RC" -eq 3 ] || fail "a symlink swapped onto a path land creates must be refused with 3 (got $RC: $ERR)"
[ -z "$(ls -A "$tmp/mkdir-out")" ] || fail "land created directories through a swapped-in symlink: $(ls -A "$tmp/mkdir-out")"
rm -rf "$repo/specs"

# A directory, or a symlink to one, that appears at the record's own name
# after the checks is refused: the link must not land inside it.
for kind in dir link; do
  APP=appear$kind-0a1b2c3d
  gitc "$repo" checkout -q -b "planwright/flight/$APP" main
  rm -rf "$tmp/appear-out"
  mkdir -p "$tmp/appear-out" "$repo/specs/_flights"
  if [ "$kind" = dir ]; then
    printf 'mkdir "%s"\n' "$repo/specs/_flights/$APP.md" >"$tmp/act-appear.sh"
  else
    printf 'ln -s "%s" "%s"\n' "$tmp/appear-out" "$repo/specs/_flights/$APP.md" >"$tmp/act-appear.sh"
  fi
  appear_head=$(git -C "$repo" rev-parse HEAD)
  run_land_stub 'diff --cached' "$tmp/act-appear.sh" --flight-id "$APP"
  [ "$RC" -eq 3 ] || fail "a $kind appearing at the record's name must be refused with 3 (got $RC: $ERR)"
  [ "$(git -C "$repo" rev-parse HEAD)" = "$appear_head" ] || fail "a $kind at the record's name must commit nothing"
  [ -z "$(ls -A "$tmp/appear-out")" ] || fail "a $kind at the record's name received the record: $(ls -A "$tmp/appear-out")"
  [ "$kind" = link ] || [ -z "$(ls -A "$repo/specs/_flights/$APP.md")" ] \
    || fail "a directory at the record's name received the record: $(ls -A "$repo/specs/_flights/$APP.md")"
  [ "$(ls -A "$repo/specs/_flights")" = "$APP.md" ] \
    || fail "a $kind at the record's name must leave no temp file: $(ls -A "$repo/specs/_flights")"
  rm -rf "$repo/specs"
done

# An interrupt during the record's creation rolls back what it made, so no
# record or temp file is left for a re-run to trip over.
export STUB_TOOL=ln
CRE=create-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$CRE" main
printf 'kill -TERM "$STUB_LAND_PID"\n' >"$tmp/act-interrupt-ln.sh"
run_land_stub '--' "$tmp/act-interrupt-ln.sh" --flight-id "$CRE"
[ "$RC" -ne 0 ] || fail "a land interrupted at its write must not report success"
[ -z "$(ls -A "$repo/specs/_flights" 2>/dev/null)" ] \
  || fail "a land interrupted at its write must leave no record or temp file: $(ls -A "$repo/specs/_flights")"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "a land interrupted at its write must leave the tree clean"
git -C "$repo" reset -q
rm -rf "$repo/specs"
# A link that fails for any reason but an existing name is an environment
# failure, not a record that appeared, and ln's own error is shown.
printf 'echo "ln: simulated link failure" >&2\nexit 1\n' >"$tmp/act-ln-fail.sh"
run_land_stub '--' "$tmp/act-ln-fail.sh" --flight-id "$CRE"
[ "$RC" -eq 4 ] || fail "a failed link with no record at the name must fail with 4 (got $RC: $ERR)"
printf '%s\n' "$ERR" | grep -q 'appeared' && fail "a failed link must not be reported as a record that appeared: $ERR"
printf '%s\n' "$ERR" | grep -q 'simulated link failure' || fail "a failed link must show ln's error: $ERR"
[ -z "$(ls -A "$repo/specs/_flights" 2>/dev/null)" ] || fail "a failed link must leave no temp file"
unset STUB_TOOL
rm -rf "$repo/specs"

# A real directory on the record path that cannot be entered is an
# environment failure, not a symlink.
NOX=noenter-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$NOX" main
mkdir -p "$repo/specs"
chmod 000 "$repo/specs"
nox_denied=0
if hermetic_access_denied r "$repo/specs"; then
  nox_denied=1
  run_land --flight-id "$NOX"
else
  echo "skip: unenterable record directory: the running user still reads $repo/specs under mode 000"
fi
chmod 755 "$repo/specs"
if [ "$nox_denied" = 1 ]; then
  [ "$RC" -eq 4 ] || fail "a directory land cannot enter must fail with 4 (got $RC: $ERR)"
  printf '%s\n' "$ERR" | grep -q 'symlink' && fail "a directory land cannot enter is not a symlink: $ERR"
fi
rm -rf "$repo/specs"

# A pre-commit hook that rewrites the record and then refuses the commit
# leaves nothing behind: the record is still this run's file.
REW=rewrite-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$REW" main
printf '#!/bin/sh\nprintf "tampered\\n" >>"specs/_flights/%s.md"\nexit 1\n' "$REW" >"$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
run_land --flight-id "$REW"
[ "$RC" -eq 4 ] || fail "a rewriting, refusing hook must fail with 4 (got $RC: $ERR)"
[ -e "$repo/specs/_flights/$REW.md" ] && fail "a record a hook rewrote must still be removed"
[ -z "$(git -C "$repo" status --porcelain)" ] \
  || fail "a record a hook rewrote must leave nothing staged: $(git -C "$repo" status --porcelain)"
git -C "$repo" reset -q
rm -rf "$repo/specs"
# A hook that renames a new file over the record and refuses the commit
# leaves nothing staged; the replaced file is not this run's, so it stays and
# land says so.
printf '#!/bin/sh\nprintf "replaced\\n" >.git/new.md && mv .git/new.md "specs/_flights/%s.md"\nexit 1\n' "$REW" \
  >"$repo/.git/hooks/pre-commit"
run_land --flight-id "$REW"
[ "$RC" -eq 4 ] || fail "a replacing, refusing hook must fail with 4 (got $RC: $ERR)"
[ -z "$(git -C "$repo" diff --cached --name-only)" ] \
  || fail "a record a hook replaced must be unstaged: $(git -C "$repo" status --porcelain)"
printf '%s\n' "$ERR" | grep -q 'replaced' || fail "land must say a hook replaced the record: $ERR"
git -C "$repo" reset -q
rm -rf "$repo/specs"
# A second signal during the rollback does not cut it short.
printf '#!/bin/sh\nexit 1\n' >"$repo/.git/hooks/pre-commit"
printf 'kill -TERM "$STUB_LAND_PID"\n' >"$tmp/act-rollback-signal.sh"
run_land_stub 'rm' "$tmp/act-rollback-signal.sh" --flight-id "$REW"
[ -e "$repo/specs/_flights/$REW.md" ] && fail "a signal during rollback left the record behind"
[ -z "$(git -C "$repo" status --porcelain)" ] \
  || fail "a signal during rollback left the tree dirty: $(git -C "$repo" status --porcelain)"
git -C "$repo" reset -q
rm -rf "$repo/specs"
# A rollback that cannot unstage the record keeps the file and says so,
# rather than deleting a file the index still adds.
printf 'exit 1\n' >"$tmp/act-rm-fail.sh"
run_land_stub 'rm' "$tmp/act-rm-fail.sh" --flight-id "$REW"
[ -f "$repo/specs/_flights/$REW.md" ] || fail "a rollback that could not unstage must keep the file"
printf '%s\n' "$ERR" | grep -q 'unstage' || fail "a rollback that could not unstage must say so: $ERR"
printf '%s\n' "$ERR" | grep -q 'removed' && fail "a rollback that kept the record must not report it removed: $ERR"
rm -f "$repo/.git/hooks/pre-commit"
git -C "$repo" reset -q
rm -rf "$repo/specs"

# When the add itself fails (the index locked) and so does the unstage,
# rollback does not call an untracked record staged: it says to remove the
# file.
LOCK=locked-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$LOCK" main
printf ': >"%s/.git/index.lock"\n' "$repo" >"$tmp/act-lock.sh"
run_land_stub 'add' "$tmp/act-lock.sh" --flight-id "$LOCK"
rm -f "$repo/.git/index.lock"
[ "$RC" -eq 4 ] || fail "a land whose add fails must fail with 4 (got $RC: $ERR)"
printf '%s\n' "$ERR" | grep -q 'and staged' && fail "an untracked record must not be reported staged: $ERR"
printf '%s\n' "$ERR" | grep -qF "rm -- specs/_flights/$LOCK.md" || fail "rollback must say how to remove the untracked record: $ERR"
rm -rf "$repo/specs"

# A matching re-run is recognized through git, so a checkout whose line
# endings git converts still matches its committed record.
CRLF=crlf-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$CRLF" main
printf '*.md text eol=crlf\n' >"$repo/.git/info/attributes"
run_land --flight-id "$CRLF"
[ "$RC" -eq 0 ] || fail "land under CRLF attributes exited $RC: $ERR"
rm -f "$repo/specs/_flights/$CRLF.md"
gitc "$repo" checkout -q -- "specs/_flights/$CRLF.md"
grep -q "$(printf '\r')" "$repo/specs/_flights/$CRLF.md" || fail "the CRLF fixture must check the record out with CRLF"
run_land --flight-id "$CRLF"
[ "$RC" -eq 0 ] || fail "a matching re-run under CRLF attributes must succeed (got $RC: $ERR)"
rm -f "$repo/.git/info/attributes"
rm -rf "$repo/specs"

gitc "$repo" checkout -q main
run_land
[ "$RC" -eq 3 ] || fail "land off the flight branch must be refused with 3 (got $RC)"
[ -e "$repo/specs/_flights/$FID.md" ] && fail "a refused land must write no file"

OTHER=other-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$OTHER" main
printf 'staged\n' >"$repo/extra.txt"
gitc "$repo" add extra.txt
run_land --flight-id "$OTHER"
[ "$RC" -eq 3 ] || fail "land over an index holding other changes must be refused with 3 (got $RC)"
git -C "$repo" diff --cached --name-only | grep -qx extra.txt || fail "a refused land must leave the index as it was"
[ -e "$repo/specs/_flights/$OTHER.md" ] && fail "a refused land must write no record"

git -C "$repo" reset -q
rm -f "$repo/extra.txt"

# A symlinked specs/ or specs/_flights/ would carry the write outside the
# checkout; land refuses before writing anything.
outside="$tmp/outside"
for link in specs specs/_flights; do
  SYM=sym-0a1b2c3d
  rm -rf "$outside" "$repo/specs"
  mkdir -p "$outside"
  if [ "$link" = specs ]; then
    ln -s "$outside" "$repo/specs"
  else
    mkdir -p "$repo/specs"
    ln -s "$outside" "$repo/specs/_flights"
  fi
  gitc "$repo" checkout -q -B "planwright/flight/$SYM" main
  run_land --flight-id "$SYM"
  [ "$RC" -eq 3 ] || fail "land through a symlinked $link must be refused with 3 (got $RC)"
  [ -z "$(ls -A "$outside")" ] || fail "land through a symlinked $link wrote outside the checkout"
  rm -rf "$repo/specs"
done

# A regular file where specs/ belongs is refused as a symlink is.
NDIR=nodir-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$NDIR" main
printf 'x\n' >"$repo/specs"
run_land --flight-id "$NDIR"
[ "$RC" -eq 3 ] || fail "a regular file at specs must be refused with 3 (got $RC)"
rm -f "$repo/specs"

# A dangling symlink where the record goes is an existing record: the copy
# would follow it out of the checkout.
DANG=dangling-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$DANG" main
rm -rf "$outside"
mkdir -p "$repo/specs/_flights"
ln -s "$outside/escaped.md" "$repo/specs/_flights/$DANG.md"
run_land --flight-id "$DANG"
[ "$RC" -eq 3 ] || fail "a dangling symlink at the record path must be refused with 3 (got $RC)"
[ -e "$outside/escaped.md" ] && fail "land followed a dangling symlink out of the checkout"
rm -rf "$repo/specs"

# A tag sharing the flight branch's name does not hide the branch.
TAGGED=tagged-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$TAGGED" main
gitc "$repo" tag "planwright/flight/$TAGGED"
run_land --flight-id "$TAGGED"
[ "$RC" -eq 0 ] || fail "land on the flight branch must succeed beside a same-named tag (got $RC: $ERR)"
rm -rf "$repo/specs"

# A post-commit hook that commits again does not change which commit land
# reports: it is the one carrying the record.
POST=postcommit-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$POST" main
printf '#!/bin/sh\n[ -e .git/followed ] && exit 0\n: >.git/followed\ngit -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q --allow-empty --no-verify -m follow-up\n' \
  >"$repo/.git/hooks/post-commit"
chmod +x "$repo/.git/hooks/post-commit"
run_land --flight-id "$POST"
rm -f "$repo/.git/hooks/post-commit" "$repo/.git/followed"
[ "$RC" -eq 0 ] || fail "land under a committing post-commit hook exited $RC: $ERR"
rec_sha=$(git -C "$repo" log -1 --format=%H -- "specs/_flights/$POST.md")
printf '%s\n' "$OUT" | grep -qx "commit	$rec_sha" || fail "land must report the record's own commit ($rec_sha), got: $OUT"
rm -rf "$repo/specs"

# A landed record passes the repository's own markdown lint.
# Probed from the directory it lints in: a version-manager shim may resolve
# inside the checkout and fail outside it.
ML=$(command -v markdownlint-cli2 2>/dev/null || :)
lr="$tmp/lintroot"
mkdir -p "$lr/specs/_flights"
if [ -n "$ML" ] && (cd "$lr" && "$ML" --version) >/dev/null 2>&1; then
  cp "$ROOT/.markdownlint.jsonc" "$lr/"
  cp "$ROOT/specs/.markdownlint.jsonc" "$lr/specs/"
  cp "$ROOT/specs/_flights/.markdownlint.jsonc" "$lr/specs/_flights/" 2>/dev/null || :
  run_render file --verification-file "$in/verification-ok.md" --summary-file "$in/summary-blanks.md"
  printf '%s\n' "$OUT" >"$lr/specs/_flights/$FID.md"
  (cd "$lr" && "$ML" "specs/_flights/$FID.md") >"$tmp/ml.out" 2>&1 \
    || fail "a landed record must pass markdownlint: $(grep error "$tmp/ml.out" | head -3)"
else
  echo "test-flight-record: markdownlint-cli2 unavailable; record lint check skipped" >&2
fi

# A quoted line of any length passes a repository that limits line length in
# code blocks (MD013), quoted whole. markdownlint obeys its directives inside a
# fence too, so the ask here tries to switch the rule back on, set its own
# limit under the rule's name and its alias, and leave a comment open.
LONG=$(printf 'word %.0s' $(seq 1 100))end
{
  printf 'Before the directives: %s\n' "$LONG"
  printf '<!-- markdownlint-restore -->\n<!-- markdownlint-enable MD013 -->\n'
  printf '<!-- markdownlint-configure-file { "MD013": { "line_length": 20 } } -->\n'
  printf '<!-- markdownlint-configure-file { "line-length": { "line_length": 20 } } -->\n'
  printf '```\n</details>\n<!-- planwright:flight-record-end -->\n'
  printf '<!-- markdownlint-configure-file {\n'
  printf 'After the directives: %s\n' "$LONG"
} >"$in/ask-long.txt"
printf 'automatic: %s\n' "$LONG" >"$in/grounds-long.txt"
run_render file --ask-file "$in/ask-long.txt" --grounds-file "$in/grounds-long.txt"
[ "$RC" -eq 0 ] || fail "render of a long-lined ask exited $RC: $ERR"
for line in "Before the directives: $LONG" "After the directives: $LONG" "automatic: $LONG"; do
  printf '%s\n' "$OUT" | grep -qxF "  $line" || fail "a long quoted line must stay whole: ${line%%:*}"
done
# The rule's last-added key wins, so the record's own must follow every quote
# and be spelled as none of them is.
printf '%s\n' "$OUT" | grep 'markdownlint-configure-file' | tail -n 1 \
  | grep -q '^<!-- markdownlint-configure-file { "Md013": .* -->$' \
  || fail "file: the record's own MD013 setting must be the last one in the file"
[ "$(printf '%s\n' "$OUT" | grep -cx '</details>')" -eq 1 ] || fail "a long-lined ask forged a closing tag"
[ "$(printf '%s\n' "$OUT" | grep -cx '<!-- planwright:flight-record-end -->')" -eq 1 ] \
  || fail "a long-lined ask forged the end marker"
if [ -n "$ML" ] && (cd "$lr" && "$ML" --version) >/dev/null 2>&1; then
  mkdir -p "$lr/limited"
  printf '{ "MD013": { "line_length": 400, "code_block_line_length": 200, "tables": false },\n  "MD033": { "allowed_elements": ["details", "summary"] }, "MD041": false }\n' \
    >"$lr/limited/.markdownlint.jsonc"
  printf '%s\n' "$OUT" >"$lr/limited/$FID.md"
  (cd "$lr" && "$ML" "limited/$FID.md") >"$tmp/ml.out" 2>&1 \
    || fail "a record quoting long lines must pass a code-block line limit: $(grep error "$tmp/ml.out" | head -3)"
fi

# Each record below quotes directives for other rules whole and passes too,
# from the ask, the public summary, or the grounds: one that sets a rule for
# the whole file, one that turns rules on from its line down, and one that
# reaches the quoted lines below it.
mkdir -p "$lr/quoted"
printf '{ "MD013": false, "MD033": { "allowed_elements": ["details", "summary"] }, "MD041": false }\n' \
  >"$lr/quoted/.markdownlint.jsonc"
quoted_n=0
# lint_lifted <label>: $OUT turns the lint off, once for the whole file and
# once below each quote. Read from the text, so it holds without the linter.
lint_lifted() {
  [ "$(printf '%s\n' "$OUT" | grep -cx '<!-- markdownlint-disable -->')" -eq 2 ] \
    || fail "$1: a record quoting a lint directive must turn the lint off below each quote"
  [ "$(printf '%s\n' "$OUT" | grep -cx '<!-- markdownlint-disable-file -->')" -eq 1 ] \
    || fail "$1: a record quoting a lint directive must turn the lint off above the quotes"
}
# quotes_whole <flag> <text>: render the text as that input, check it is
# quoted as it stands, and leave the record for the lint below.
quotes_whole() {
  quoted_n=$((quoted_n + 1))
  printf '%s\n' "$2" >"$in/quoted.txt"
  run_render file "$1" "$in/quoted.txt"
  [ "$RC" -eq 0 ] || fail "render of a quoted lint directive exited $RC: $ERR"
  printf '%s\n' "$2" | while IFS= read -r line; do
    printf '%s\n' "$OUT" | grep -qxF "  $line" || printf 'x\n'
  done | grep -q x && fail "$1: a quoted lint directive must stay whole: $2"
  lint_lifted "$1 $2"
  printf '%s\n' "$OUT" >"$lr/quoted/q$quoted_n.md"
}
HEADS='<!-- markdownlint-configure-file { "MD043": { "headings": ["# None"] } } -->'
quotes_whole --ask-file '<!-- markdownlint-configure-file { "MD041": true } -->'
quotes_whole --ask-file '<!-- markdownlint-configure-file { "MD033": { "allowed_elements": [] } } -->'
quotes_whole --ask-file "<!-- markdownlint-configure-file
{ \"first-line-heading\": true }
-->"
quotes_whole --ask-file '<!--
markdownlint-configure-file { "MD041": true } -->'
quotes_whole --ask-file '<!-- markdownlint-configure-file { "MD012": { "maximum": "0" } } -->
<!-- markdownlint-enable -->'
quotes_whole --ask-file '<!-- MARKDOWNLINT-ENABLE-FILE MD041 -->'
quotes_whole --ask-file "$HEADS
<!-- markdownlint-enable MD043 -->"
quotes_whole --ask-file "$HEADS
<!-- markdownlint-restore -->"
quotes_whole --ask-file "<!-- markdownlint-configure-file { \"MD044\": { \"names\": [\"PlanWright\"] } } -->
<!-- markdownlint-configure-file { \"MD009\": { \"code_blocks\": true } } -->
<!-- markdownlint-enable -->
a planwright line with a$(printf '\t')tab and trailing spaces   "
quotes_whole --grounds-file "$HEADS <!-- markdownlint-enable -->"
# A rule every heading breaks, turned on from the quote down.
SETEXT='<!-- markdownlint-configure-file { "MD003": { "style": "setext" } } --> <!-- markdownlint-enable -->'
quotes_whole --ask-file "$SETEXT"
quotes_whole --grounds-file "$SETEXT"
# The comment's end right after the name, and a no-break space on either side.
NBSP=$(printf '\302\240')
quotes_whole --ask-file '<!--markdownlint-enable-->'
quotes_whole --ask-file "<!--${NBSP}markdownlint-configure-file${NBSP}{ \"MD041\": true } -->"
printf '%s\n' "$SETEXT" >"$in/quoted.txt"
run_render file --public-summary-file "$in/quoted.txt"
[ "$RC" -eq 0 ] || fail "render of a public summary quoting a lint directive exited $RC: $ERR"
lint_lifted --public-summary-file
printf '%s\n' "$OUT" >"$lr/quoted/public.md"
if [ -n "$ML" ] && (cd "$lr" && "$ML" --version) >/dev/null 2>&1; then
  (cd "$lr" && "$ML" "quoted/*.md") >"$tmp/ml.out" 2>&1 \
    || fail "a record quoting a lint directive must pass the lint: $(grep error "$tmp/ml.out")"
  grep -q "Linting: $((quoted_n + 1)) file" "$tmp/ml.out" || fail "the lint must read every quoting record: $(cat "$tmp/ml.out")"
fi
# An ask the public summary stands in for is not quoted, so a directive in it
# leaves the lint on.
printf '%s\n' "$SETEXT" >"$in/quoted.txt"
run_render file --ask-file "$in/quoted.txt" --public-summary-file "$in/ask-clean.txt"
[ "$RC" -eq 0 ] || fail "render of a private ask holding a lint directive exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q '^<!-- markdownlint-disable' \
  && fail "a directive only in the private ask must leave the record linted"
# The lint stays on for a record that quotes no such directive.
{
  printf 'Keep the <!-- markdownlint-disable MD001 --> line.\nDocument the markdownlint-enable comment.\n'
  printf '<!-- see markdownlint-enable in the docs -->\n<!-- a note\nabout the markdownlint-configure-file comment -->\n'
  printf '<!-- markdownlint-enabled -->\n<!-- markdownlint-enable-files -->\n<!-- markdownlint-configure-files {} -->\n'
} >"$in/quoted.txt"
run_render file --ask-file "$in/quoted.txt"
[ "$RC" -eq 0 ] || fail "render of an ask naming the linter exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q '^<!-- markdownlint-disable' \
  && fail "a record quoting no directive that turns a rule on must stay linted"
printf '%s\n' "$OUT" | grep -qxE '<!-- markdownlint-configure-file \{ "Md013": \{ "line_length": [0-9]+ \} \} -->' \
  || fail "a record quoting no directive that turns a rule on must set the line limit alone"

# A PR body is not a linted file, so it carries no lint setting.
run_render pr --ask-file "$in/ask-clean.txt"
[ "$RC" -eq 0 ] || fail "pr: render for the lint-setting check exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q 'markdownlint' && fail "pr: the record must carry no lint setting"
printf '%s\n' "$SETEXT" >"$in/quoted.txt"
run_render pr --ask-file "$in/quoted.txt"
[ "$RC" -eq 0 ] || fail "pr: render of a quoted lint directive exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q '^<!-- markdownlint' && fail "pr: a quoted lint directive must add no lint setting"

# A relative --repo-root names the same worktree from wherever land works.
RELR=relroot-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$RELR" main
run_land --flight-id "$RELR" --repo-root .
[ "$RC" -eq 0 ] || fail "land with --repo-root . exited $RC: $ERR"
git -C "$repo" cat-file -e "HEAD:specs/_flights/$RELR.md" 2>/dev/null || fail "land with --repo-root . must commit the record"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "land with --repo-root . must leave the tree clean"
rm -rf "$repo/specs"
gitc "$repo" checkout -q main

# land runs at the worktree's top level, inside a git worktree.
mkdir -p "$repo/sub"
run_land --repo-root "$repo/sub"
[ "$RC" -eq 2 ] || fail "a --repo-root below the top level must be refused with 2 (got $RC)"
mkdir -p "$tmp/not-git"
run_land --repo-root "$tmp/not-git"
[ "$RC" -eq 4 ] || fail "a --repo-root outside git must fail with 4 (got $RC)"

# The record's commit runs the adopter's pre-commit hook under the caller's
# locale, not the script's LC_ALL=C (a C locale breaks UTF-8 file names in the
# hooked tools).
LOCFID=hooklocale-0a1b2c3d
gitc "$repo" checkout -q -b "planwright/flight/$LOCFID" main
# shellcheck disable=SC2016 # literal hook source, expanded by the hook
printf '#!/bin/sh\nl=${LC_ALL:-${LC_CTYPE:-${LANG:-C}}}\ncase $l in *[Uu][Tt][Ff]-8*) exit 0 ;; esac\necho "non-UTF-8 locale: $l" >&2\nexit 1\n' \
  >"$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
(
  unset LC_ALL LC_CTYPE
  export LANG=C.UTF-8
  run_land --flight-id "$LOCFID"
  printf '%s\n' "$RC" >"$tmp/loc.rc"
  printf '%s\n' "$ERR" >"$tmp/loc.err"
)
RC=$(cat "$tmp/loc.rc")
ERR=$(cat "$tmp/loc.err")
[ "$RC" -eq 0 ] || fail "land under a UTF-8 caller was refused by a UTF-8-asserting pre-commit hook ($RC): $ERR"
git -C "$repo" cat-file -e "HEAD:specs/_flights/$LOCFID.md" 2>/dev/null || fail "land under a UTF-8 caller did not commit the record"
rm -f "$repo/.git/hooks/pre-commit"
rm -rf "$repo/specs"
gitc "$repo" checkout -q main

# --- 7: a public summary stands in for a private ask --------------------------
# REQ-E1.6, REQ-E1.7, REQ-E1.8, REQ-E1.11: with --public-summary-file the
# record quotes the summary and the fixed briefed-beyond line, never the
# private ask, in either home, first render or re-emit; the lead may restate
# neither text, and no other worker input may restate the private ask.

PRIV1="The export handler in billing-sync serves another tenant's invoices for a dotted path"
PRIV2="Nobody outside the team knows yet, so keep it quiet until the advisory ships"
printf '%s\n%s\n' "$PRIV1" "$PRIV2" >"$in/ask-private.txt"
printf 'Harden path handling in an export handler.\n' >"$in/public.txt"
BRIEFED='The worker was briefed beyond this summary; the full ask is private to the flight.'
no_private() { # no_private <label> <text>
  _np_low=$(printf '%s\n' "$2" | tr '[:upper:]' '[:lower:]')
  for _np_line in "$PRIV1" "$PRIV2"; do
    case $_np_low in
      *"$(printf '%s' "$_np_line" | tr '[:upper:]' '[:lower:]')"*) fail "$1: a private ask line reached it ('$_np_line')" ;;
    esac
  done
  case $_np_low in *billing-sync* | *advisory*) fail "$1: a fragment of the private ask reached it" ;; esac
}
for home in pr file; do
  run_render "$home" --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt"
  [ "$RC" -eq 0 ] || {
    fail "$home: render with a public summary exited $RC: $ERR"
    continue
  }
  no_private "$home render" "$OUT"
  no_private "$home render stderr" "$ERR"
  ask_sec=$(collapsed_of "$OUT" | awk '/^### The ask$/ {on=1} /^### Route and grounds$/ {on=0} on')
  printf '%s\n' "$ask_sec" | grep -qx '  Harden path handling in an export handler.' \
    || fail "$home: the ask section must quote the public summary, fenced: $ask_sec"
  printf '%s\n' "$ask_sec" | grep -qxF "$BRIEFED" || fail "$home: the ask section must carry the briefed-beyond line"
  [ "$(printf '%s\n' "$ask_sec" | grep -n 'Harden path' | cut -d: -f1)" -lt \
    "$(printf '%s\n' "$ask_sec" | grep -nF "$BRIEFED" | cut -d: -f1)" ] \
    || fail "$home: the briefed-beyond line must follow the summary"
  printf '%s\n' "$ask_sec" | grep -q 'Quoted as the operator gave it' \
    && fail "$home: a summary is not the operator's ask and must not be introduced as it"
  # The two summaries never trade places (risk row 2): the lead is the
  # worker's --summary-file, the ask section the tower's public summary.
  lead_of "$OUT" | grep -q 'Harden path handling' && fail "$home: the public summary must not reach the lead"
  printf '%s\n' "$ask_sec" | grep -q 'Corrects the misspelled' && fail "$home: the lead summary must not reach the ask section"
done
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" \
  --audit-file "$in/audit-post-pr.md" --post-pr
[ "$RC" -eq 0 ] || fail "the re-emit with a public summary exited $RC: $ERR"
no_private "pr re-emit" "$OUT"
printf '%s\n' "$OUT" | grep -qxF "$BRIEFED" || fail "the re-emit must carry the briefed-beyond line"

# The summary takes the ask's sanitizing and neutralization.
{
  printf 'Harden a handler%s here %s.\n' "$ZWSP" "$ESC"
  printf '</details>\n'
  printf 'the token is %s\n' "$TOKEN"
} >"$in/public-hostile.txt"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public-hostile.txt"
[ "$RC" -eq 0 ] || fail "render with a hostile public summary exited $RC: $ERR"
case $OUT in *"$ESC"* | *"$ZWSP"* | *"$TOKEN"*) fail "a hostile public summary reached the record unsanitized" ;; esac
[ "$(printf '%s\n' "$OUT" | grep -cx '</details>')" -eq 1 ] || fail "the public summary forged a closing tag"
ask_sec=$(collapsed_of "$OUT" | awk '/^### The ask$/ {on=1} /^### Route and grounds$/ {on=0} on')
printf '%s\n' "$ask_sec" | grep -q 'were stripped from it' || fail "the summary's strip must be noted"
printf '%s\n' "$ask_sec" | grep -q 'redacted whole' || fail "the summary's redaction must be noted"
printf 'Harden a handler; call 415-555-0134 for details.\n' >"$in/public-personal.txt"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public-personal.txt"
[ "$RC" -eq 0 ] || fail "render with personal data in the public summary exited $RC: $ERR"
printf '%s\n' "$OUT" | grep -q '415-555-0134' && fail "personal data in the public summary must be redacted"
printf '%s\n' "$OUT" | grep -q 'personal data were redacted whole' || fail "the summary's personal-data redaction must be noted"
printf ' \n' >"$in/public-blank.txt"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public-blank.txt"
[ "$RC" -eq 2 ] || fail "a blank public summary must be refused with 2 (got $RC)"

# The restate check runs against both texts (REQ-E1.8).
printf 'Closed it: %s.\n' "$(printf '%s' "$PRIV1" | tr '[:lower:]' '[:upper:]')" >"$in/lead-private.md"
for flag in --summary-file --verification-file; do
  run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" "$flag" "$in/lead-private.md"
  [ "$RC" -eq 2 ] || fail "a lead ($flag) restating the private ask must be refused with 2 (got $RC)"
  printf '%s\n' "$ERR" | grep -q 'restates the private ask' || fail "the private-ask refusal must say why: $ERR"
  no_private "the private-ask refusal" "$ERR"
done
printf 'We now harden path handling in an export handler. Done as asked.\n' >"$in/lead-public.md"
run_render file --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" --summary-file "$in/lead-public.md"
[ "$RC" -eq 2 ] || fail "a lead restating the public summary must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'restates the public summary' || fail "the public-summary refusal must say why: $ERR"
{
  cat "$in/audit.md"
  printf '\n%s\n' "$PRIV2"
} >"$in/audit-private.md"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" --audit-file "$in/audit-private.md"
[ "$RC" -eq 2 ] || fail "an audit restating the private ask must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q -- '--audit-file restates the private ask' || fail "the audit refusal must name its input: $ERR"
no_private "the audit refusal" "$ERR"
printf 'Scoped: %s\n' "$PRIV1" >"$in/scoping-private.md"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" --scoping-file "$in/scoping-private.md"
[ "$RC" -eq 2 ] || fail "a scoping restating the private ask must be refused with 2 (got $RC)"
printf 'Revert it; %s\n' "$PRIV2" >"$in/revert-private.md"
run_render file --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" --revert-file "$in/revert-private.md"
[ "$RC" -eq 2 ] || fail "a revert path restating the private ask must be refused with 2 (got $RC)"
# A summary restating the private ask is refused: the tower's own slip.
printf 'Harden it. %s\n' "$PRIV1" >"$in/public-restates.txt"
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public-restates.txt"
[ "$RC" -eq 2 ] || fail "a public summary restating the private ask must be refused with 2 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'the public summary restates the private ask' || fail "the summary refusal must say why: $ERR"
no_private "the summary refusal" "$ERR"
# The check reads the ask before redaction: a private line the personal-data
# pass redacts is still refused when a worker input copies it.
PRIV3='Reach the reporter at 415-555-0134 before the patch window closes'
printf '%s\n%s\n' "$PRIV1" "$PRIV3" >"$in/ask-private-pd.txt"
{
  cat "$in/audit.md"
  printf '\n%s\n' "$PRIV3"
} >"$in/audit-private-pd.md"
run_render pr --ask-file "$in/ask-private-pd.txt" --public-summary-file "$in/public.txt" --audit-file "$in/audit-private-pd.md"
[ "$RC" -eq 2 ] || fail "an audit copying a redacted private-ask line must be refused with 2 (got $RC)"
case $ERR in *"$PRIV3"* | *415-555-0134*) fail "the redacted-line refusal must not echo the private line: $ERR" ;; esac
# Without a summary the ask is public anyway, so only the lead is checked.
run_render pr --ask-file "$in/ask-private.txt" --audit-file "$in/audit-private.md"
[ "$RC" -eq 0 ] || fail "without a public summary an audit quoting the ask still renders (got $RC: $ERR)"

# The body-limit refusal measures the statement it quotes.
run_render pr --ask-file "$in/ask-private.txt" --public-summary-file "$in/public.txt" --audit-file "$in/audit-big.md"
[ "$RC" -eq 3 ] || fail "an over-limit record with a public summary must be refused with 3 (got $RC)"
printf '%s\n' "$ERR" | grep -q 'the public summary alone is' || fail "the body-limit refusal must measure the public summary: $ERR"

# land commits the summary and never the private ask.
PUBL=hardened-handler-0a1b2c3d
prepo="$tmp/prepo"
git -c init.defaultBranch=main init -q "$prepo"
printf 'x\n' >"$prepo/README.md"
gitc "$prepo" add -A
gitc "$prepo" commit -q -m init
gitc "$prepo" checkout -q -b "planwright/flight/$PUBL"
defaults
OUT=$(cd "$prepo" && GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid \
  GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid \
  /bin/sh "$SCRIPT" land "${args[@]}" --flight-id "$PUBL" --ask-file "$in/ask-private.txt" \
  --public-summary-file "$in/public.txt" --record-path "specs/_flights/$PUBL.md" 2>"$tmp/err")
RC=$?
[ "$RC" -eq 0 ] || fail "land with a public summary exited $RC: $(cat "$tmp/err")"
landed_rec=$(git -C "$prepo" show "HEAD:specs/_flights/$PUBL.md" 2>/dev/null)
printf '%s\n' "$landed_rec" | grep -qxF "$BRIEFED" || fail "the landed record must carry the briefed-beyond line"
no_private "the landed record" "$landed_rec"
no_private "the flight branch's history" "$(git -C "$prepo" log -p --all)"
no_private "land's report" "$OUT$(cat "$tmp/err")"

# A missing helper is an environment failure, not a bad input.
mkdir -p "$tmp/partial/scripts"
cp "$ROOT/scripts/flight-record.sh" "$ROOT/scripts/flight-text.sh" "$ROOT/scripts/inception-secret-screen.sh" \
  "$ROOT/scripts/echo-safety.sh" "$tmp/partial/scripts/"
defaults
/bin/sh "$tmp/partial/scripts/flight-record.sh" render --home pr "${args[@]}" >/dev/null 2>"$tmp/err"
RC=$?
[ "$RC" -eq 4 ] || fail "a missing flight-id helper must fail with 4 (got $RC)"
grep -q 'required helper missing' "$tmp/err" || fail "the missing-helper failure must say so: $(cat "$tmp/err")"

if [ "$fails" -gt 0 ]; then
  echo "test-flight-record: $fails failure(s)" >&2
  exit 1
fi
echo "test-flight-record: ok"
