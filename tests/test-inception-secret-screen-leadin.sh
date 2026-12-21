#!/bin/bash
# Tests for the secret screen's lead-in on single files (REQ-A1.9).
#
# gitleaks skips a file whose bytes match a binary format's marker at a fixed
# offset from its start (a tar's `ustar` at byte 257, say) and reports no
# leaks. A text file can hold those bytes, so a key in it has to be refused
# all the same: by the screen handed the file, and by every caller that hands
# the screen one file (the venture save and push, the scaffolded commit hook,
# the publish offer, the review cycle, step records, coordination hygiene).
# Every key is synthetic and assembled from split literals. Plain bash 3.2,
# inline asserts (sibling convention).
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCREEN="$REPO_ROOT/scripts/inception-secret-screen.sh"
VENTURE="$REPO_ROOT/scripts/inception-venture.sh"
PUBLISH="$REPO_ROOT/scripts/inception-publish.sh"
CYCLE="$REPO_ROOT/scripts/inception-review-cycle.sh"
NOTION="$REPO_ROOT/scripts/inception-notion.sh"
STEP_RECORD="$REPO_ROOT/scripts/step-record.sh"
HYGIENE="$REPO_ROOT/scripts/check-coordination-hygiene.sh"
FIX="$REPO_ROOT/tests/fixtures/inception-notion"

# shellcheck source=tests/lib/inception-fixture.sh
. "$REPO_ROOT/tests/lib/inception-fixture.sh"
# shellcheck source=tests/lib/notion-fake-api.sh
. "$REPO_ROOT/tests/lib/notion-fake-api.sh"

failures=0
assert_eq() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected '$2', got '$3')" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (expected to find '$2' in output)" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      echo "FAIL: $1 (did not expect '$2' in output)" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}

tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# A private HOME and git identity, as the venture suite sets them: no operator
# config, hook or signing setup reaches the scratch repositories below.
host_home=$HOME
export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/remotes"
export TMPDIR="$tmp"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export PLANWRIGHT_ROOT="$REPO_ROOT"
export PLANWRIGHT_INCEPTION_TODAY=2026-08-20
unset CLAUDE_CODE_REMOTE PLANWRIGHT_INCEPTION_EPHEMERAL PLANWRIGHT_INCEPTION_HOST CLAUDE_PLUGIN_ROOT
unset XDG_CONFIG_HOME GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_DIR GIT_WORK_TREE
unset GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
printf '[user]\n\tuseConfigOnly = true\n[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"
printf '[url "%s/"]\n\tinsteadOf = https://github.com/\n' "$tmp/remotes" >>"$GIT_CONFIG_GLOBAL"
core_cfg="$tmp/core-defaults.yml"
printf 'ventures_root: ~/ventures\n' >"$core_cfg"
cfg_repo="$tmp/cfg-repo"
mkdir -p "$cfg_repo/.claude"
git init -q "$cfg_repo"
export PLANWRIGHT_CONFIG_DEFAULTS="$core_cfg"
export PLANWRIGHT_ADOPTER_OVERLAY="$tmp/no-adopter"
export PLANWRIGHT_REPO_ROOT="$cfg_repo"
export PLANWRIGHT_LOCAL_CONFIG=""
export PLANWRIGHT_NOTION_BACKOFF=0
export PLANWRIGHT_NOTION_TOKEN=ntn_fixtureToken000000000000000000000000000000

stubs="$tmp/stubs"
mkdir -p "$stubs/gl-model" "$stubs/tools"

# A model of gitleaks as the screen drives it, from probes of 8.30.0: `dir`
# skips a file its default path allowlist covers (an .svg) or carrying a
# binary format's marker where gitleaks looks for one, and flags a private-key header in any other, and a password assignment in a
# file named .tf; a staged scan passes. Each start is logged beside it, so a
# case can show the stub ran.
# The screen cases run against it, so they hold on a host without gitleaks,
# and against the real one where installed. The caller cases run against it
# only: they show each caller hands the screen its file, and a real gitleaks
# start per scan would put this file past its test-time budget.
cat >"$stubs/gl-model/gitleaks" <<'STUB'
#!/bin/sh
echo start >>"${0%/*}/calls"
for a in "$@"; do
  [ "$a" = "--help" ] && { echo "  --exit-code int  exit code when leaks have been encountered"; exit 0; }
done
[ "$1" = dir ] || exit 0
target=$2
shift 2
code=1
report=
while [ $# -gt 0 ]; do
  case $1 in
    --exit-code) code=$2; shift 2 ;;
    --report-path) report=$2; shift 2 ;;
    --config | --report-format) shift 2 ;;
    *) shift ;;
  esac
done
at() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null; }
[ -z "$report" ] || : >"$report"
hit=0
for f in $(find "$target" -type f); do
  case $f in *.svg) continue ;; esac
  [ "$(at "$f" 257 5)" = ustar ] && continue
  [ "$(at "$f" 32769 5)" = CD001 ] && continue
  case $(at "$f" 0 4) in %PDF | MZ*) continue ;; esac
  flag=0
  grep -q -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$f" && flag=1
  case $f in *.tf) grep -q -e 'password = "' "$f" && flag=1 ;; esac
  if [ "$flag" -eq 1 ]; then
    hit=1
    echo "File: $f"
    [ -z "$report" ] || printf '  "File": "%s",\n' "$f" >>"$report"
  fi
done
[ "$hit" -eq 0 ] || exit "$code"
exit 0
STUB

# gh, as the venture suite fakes it: signed in, every repository private, and
# `repo create` a local bare repository wired as the remote.
cat >"$stubs/tools/gh" <<EOF
#!/bin/sh
case "\$1 \$2" in
  "auth status")
    echo "  Logged in to github.com account fixture (keyring)"
    exit 0
    ;;
  "repo view")
    echo PRIVATE
    exit 0
    ;;
  "repo create")
    name=\$3
    shift 3
    src=
    while [ \$# -gt 0 ]; do
      case \$1 in
        --source) src=\$2; shift 2 ;;
        --source=*) src=\${1#--source=}; shift ;;
        *) shift ;;
      esac
    done
    bare="$tmp/remotes/\$name.git"
    git init -q --bare "\$bare" || exit 1
    git -C "\$src" remote add origin "https://github.com/\$name.git" || exit 1
    exit 0
    ;;
esac
exit 1
EOF
chmod 755 "$stubs/gl-model/gitleaks" "$stubs/tools/gh" || exit 1

# A synthetic key block on one line, so it also fits a save message and a
# comment. Split literals keep scanners from flagging this file.
pk_body="MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKq""Xw3Ty8Bn5Vc2Lk9Jh6Gf4Ds1Aq7Po0Iu"
pk_line="-----BEGIN RSA PRIVATE KEY""-----${pk_body}-----END RSA PRIVATE KEY""-----"

# pad <n> — n filler bytes.
pad() { printf "%${1}s" '' | tr ' ' 'a'; }
# marked_line <offset> <marker> — text that puts the marker at that byte of
# whatever it opens, then the key.
marked_line() { printf '%s%s %s\n' "$(pad "$1")" "$2" "$pk_line"; }
# mark_tar_at <file> <offset> — overwrite five bytes of the file with tar's marker.
mark_tar_at() {
  { head -c "$2" "$1" && printf 'ustar' && tail -c "+$(($2 + 6))" "$1"; } >"$1.marked" && mv "$1.marked" "$1"
}
# hide_key_in_brief <venture> — the brief carries tar's marker and, in a
# section no page renders, the key.
hide_key_in_brief() {
  mark_tar_at "$1/brief.md" 257 || return 1
  printf '\n## Scratch notes\n\n%s\n' "$pk_line" >>"$1/brief.md" || return 1
  [ "$(dd if="$1/brief.md" bs=1 skip=257 count=5 2>/dev/null)" = ustar ]
}

marked_line 257 ustar >"$tmp/tar-marker.txt"
cp "$tmp/tar-marker.txt" "$tmp/logo.svg"
marked_line 32769 CD001 >"$tmp/iso-marker.txt"
printf '%%PDF-1.4 notes\n%s\n' "$pk_line" >"$tmp/pdf-marker.txt"
printf 'MZ notes\n%s\n' "$pk_line" >"$tmp/mz-marker.txt"
printf '%sustar and nothing else\n' "$(pad 257)" >"$tmp/tar-marker-clean.txt"
printf 'A plain note with nothing in it.\n' >"$tmp/clean.txt"
# A password only a rule keyed on the .tf name flags, too plain for any
# content-only rule.
tf_pw="aabbcc""ddeeff"
{ pad 257 && printf 'ustar\nadministrator_login_password = "%s"\n' "$tf_pw"; } >"$tmp/marked.tf"

assert_eq "fixture: tar's marker sits at byte 257" "ustar" \
  "$(dd if="$tmp/tar-marker.txt" bs=1 skip=257 count=5 2>/dev/null)"
assert_eq "fixture: tar's marker sits at byte 257 of the .tf" "ustar" \
  "$(dd if="$tmp/marked.tf" bs=1 skip=257 count=5 2>/dev/null)"

# screen <gitleaks-dir> <path>... — the screen's gitleaks arm with that
# directory first on PATH (empty: the host's own); sets out and rc.
screen() {
  s_path=$PATH
  [ -z "$1" ] || s_path="$1:$PATH"
  shift
  out=$(PATH="$s_path" PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks /bin/sh "$SCREEN" -- "$@" 2>&1)
  rc=$?
}

# assert_rc <label> <expected> — assert_eq on screen's rc, printing the
# screen's own output (redacted by design) when it differs.
assert_rc() {
  assert_eq "$1" "$2" "$rc"
  [ "$rc" = "$2" ] || printf '%s\n' "$out" >&2
}

# =========================================================================
# The screen itself, handed one file
# =========================================================================

# screen_cases <label> <gitleaks-dir>
screen_cases() {
  for shape in tar iso pdf mz; do
    screen "$2" "$tmp/$shape-marker.txt"
    assert_rc "$1: a key behind the $shape marker is refused (exit 1)" 1
    assert_not_contains "$1: the $shape refusal never echoes the key" "$pk_body" "$out"
  done
  screen "$2" "$tmp/marked.tf"
  assert_rc "$1: a name-keyed password behind the tar marker is refused (exit 1)" 1
  assert_not_contains "$1: the name-keyed refusal never echoes the password" "$tf_pw" "$out"
  # Its own name hides it from gitleaks and its marker hides the plain-name
  # copy, so only the lead-in on that copy reads the key.
  screen "$2" "$tmp/logo.svg"
  assert_rc "$1: a key behind the tar marker in an allowlisted name is refused (exit 1)" 1
  assert_not_contains "$1: the allowlisted-name refusal never echoes the key" "$pk_body" "$out"
  screen "$2" "$tmp/clean.txt" "$tmp/tar-marker.txt"
  assert_rc "$1: the marked file is refused as the second of two paths (exit 1)" 1
  screen "$2" "$tmp/tar-marker-clean.txt"
  assert_rc "$1: a marked file holding no key stays clean (exit 0)" 0
  screen "$2" "$tmp/clean.txt"
  assert_rc "$1: a plain clean file stays clean (exit 0)" 0
}

screen_cases "model gitleaks" "$stubs/gl-model"
assert_eq "model gitleaks: the stub produced those verdicts" 1 \
  "$([ -s "$stubs/gl-model/calls" ] && echo 1)"

# The lead-in has to run past the ISO marker's offset, not merely shift the
# content. An ISO marker repeated over the first 33 KB, opened by 0 to 4
# filler bytes, lands one copy on byte 32769 behind any lead-in shorter than
# that, so a short one lets one of these five through.
iso_run=$(printf '%6700s' '' | sed 's/ /CD001/g')
for s in 0 1 2 3 4; do
  printf '%s%s\n%s\n' "$(pad "$s")" "$iso_run" "$pk_line" >"$tmp/iso-run-$s.txt"
  screen "$stubs/gl-model" "$tmp/iso-run-$s.txt"
  assert_eq "model gitleaks: a key behind a run of ISO markers shifted by $s is refused (exit 1)" 1 "$rc"
done

if command -v gitleaks >/dev/null 2>&1; then
  # A version manager's shim (mise's, say) looks up the trust it recorded
  # under the caller's HOME, and under the private one above it refuses to
  # start, which reads as a finding: only the clean cases would notice.
  mkdir -p "$stubs/host-gl"
  cat >"$stubs/host-gl/gitleaks" <<EOF
#!/bin/sh
HOME='$host_home' exec '$(command -v gitleaks)' "\$@"
EOF
  chmod +x "$stubs/host-gl/gitleaks"
  screen_cases "host gitleaks" "$stubs/host-gl"
else
  echo "ok: host gitleaks absent, its screen cases skipped"
fi

PLANWRIGHT_SECRET_SCREEN_TOOL=none /bin/sh "$SCREEN" -- "$tmp/tar-marker.txt" >"$tmp/built-in.out" 2>&1
assert_eq "built-in rules: a key behind the tar marker is refused (exit 1)" 1 "$?"

# A lead-in whose length the screen cannot confirm is refused, not used.
mkdir -p "$stubs/wc-fails"
printf '#!/bin/sh\nexit 1\n' >"$stubs/wc-fails/wc"
chmod 755 "$stubs/wc-fails/wc" || exit 1
screen "$stubs/wc-fails:$stubs/gl-model" "$tmp/clean.txt"
assert_eq "an unmeasurable lead-in refuses the screen (exit 2)" 2 "$rc"
assert_contains "an unmeasurable lead-in says why" "could not set up the lead-in" "$out"

# A file whose own-name copy cannot be written is refused, not scanned empty.
# The first cat is the fold's copy, which reads clean; the second is the
# own-name copy, and fails.
mkdir -p "$stubs/cat-second-fails"
real_cat=$(command -v cat)
cat >"$stubs/cat-second-fails/cat" <<CATSTUB
#!/bin/sh
n=0
[ -f "\${0%/*}/n" ] && read -r n <"\${0%/*}/n"
n=\$((n + 1))
echo "\$n" >"\${0%/*}/n"
[ "\$n" -ge 2 ] && exit 1
exec "$real_cat" "\$@"
CATSTUB
chmod 755 "$stubs/cat-second-fails/cat" || exit 1
screen "$stubs/cat-second-fails:$stubs/gl-model" "$tmp/marked.tf"
assert_eq "an own-name copy that cannot be written refuses the screen (exit 2)" 2 "$rc"
assert_contains "an own-name copy that cannot be written says so" "cannot copy a requested path under its own name" "$out"

# =========================================================================
# Every caller that hands the screen one file
# =========================================================================

PATH="$stubs/gl-model:$stubs/tools:$PATH"
arm="model gitleaks"
export PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks

# --- step records: the excerpt of a step's output -------------------------

marked_line 257 ustar >"$tmp/step-output.txt"
out=$(/bin/sh "$STEP_RECORD" excerpt "$tmp/step-output.txt" 2>&1)
assert_eq "$arm, step record: the excerpt is produced (exit 0)" 0 "$?"
assert_contains "$arm, step record: an excerpt carrying a key is withheld" "withheld: the secret screen flagged this excerpt" "$out"
assert_not_contains "$arm, step record: the key never reaches the record" "$pk_body" "$out"

# --- coordination hygiene: a declared artifact -----------------------------

marked_line 257 ustar >"$tmp/pr-body.md"
out=$(/bin/sh "$HYGIENE" -- "$tmp/pr-body.md" 2>&1)
assert_eq "$arm, coordination hygiene: an artifact carrying a key is refused (exit 1)" 1 "$?"
assert_not_contains "$arm, coordination hygiene: the key is never echoed" "$pk_body" "$out"

# --- the venture save: its message -----------------------------------------

venture() {
  out=$(/bin/sh "$VENTURE" "$@" 2>&1)
  rc=$?
}
vroot="$tmp/ventures"
venture create --home remote --root "$vroot" harbor-ledger
assert_eq "setup: the venture is created" 0 "$rc"
rv="$vroot/harbor-ledger"
venture bundle-init --title "Harbor Ledger" "$rv"
inception_fixture_write "$rv"
for p in seed opportunity disciplines reframe core; do venture mark-phase "$rv" "$p"; done
venture save --push "$rv" "Record the elicited bundle"
assert_eq "setup: the first save and push succeed" 0 "$rc"
remote_before=$(git -C "$tmp/remotes/harbor-ledger.git" rev-parse refs/heads/main)

printf 'a note\n' >"$rv/note.md"
before=$(git -C "$rv" rev-list --count HEAD)
venture save "$rv" "$(marked_line 257 ustar)"
assert_eq "$arm, venture save: a message carrying a key is refused (exit 1)" 1 "$rc"
assert_contains "$arm, venture save: the refusal says why" "credential" "$out"
assert_eq "$arm, venture save: the refused message commits nothing" "$before" "$(git -C "$rv" rev-list --count HEAD)"

# --- the scaffolded commit hook: the bundle in the work tree -----------------

# The brief is left unstaged, so only the hook's screen of the work-tree
# bundle, file by file, can see it.
hide_key_in_brief "$rv" || exit 1
printf 'another note\n' >"$rv/note.md"
git -C "$rv" add note.md
before=$(git -C "$rv" rev-list --count HEAD)
out=$(git -C "$rv" commit -q -m "Record a note" 2>&1)
rc=$?
assert_eq "$arm, commit hook: a bundle file carrying a key refuses the commit" 1 "$rc"
assert_contains "$arm, commit hook: the refusal names the work-tree bundle" "the bundle in your working tree" "$out"
assert_not_contains "$arm, commit hook: the key is never echoed" "$pk_body" "$out"
assert_eq "$arm, commit hook: nothing is committed" "$before" "$(git -C "$rv" rev-list --count HEAD)"
git -C "$rv" checkout -q -- brief.md

# --- the venture push: the history about to leave ----------------------------

# A commit made outside the helper, taking the note the refused commit left
# staged. The push screen's file (screen_outgoing in inception-venture.sh)
# opens with one fixed line and then the newest message, which sets the
# marker's offset, so the save below must find nothing new to commit.
first_line='planwright venture push screen'
git -C "$rv" -c core.hooksPath=/dev/null commit -q --no-verify --allow-empty \
  -m "$(marked_line $((257 - ${#first_line} - 1)) ustar)" || exit 1
assert_eq "setup: the outside commit leaves nothing for the save to commit" "" \
  "$(git -C "$rv" status --porcelain)"
venture save --push "$rv" "Share the outside commit"
assert_eq "$arm, venture push: outgoing history carrying a key is refused (exit 1)" 1 "$rc"
assert_contains "$arm, venture push: the refusal says why" "credential" "$out"
assert_eq "$arm, venture push: the remote is untouched" "$remote_before" \
  "$(git -C "$tmp/remotes/harbor-ledger.git" rev-parse refs/heads/main)"

# --- the publish offer: the bundle a page is rendered from -------------------

pv="$tmp/publish-venture"
inception_fixture_write "$pv"
git init -q "$pv"
hide_key_in_brief "$pv" || exit 1
out=$(/bin/sh "$PUBLISH" offer "$pv" 2>"$tmp/publish.err")
rc=$?
assert_eq "$arm, publish: a bundle file carrying a key is not offered (exit 1)" 1 "$rc"
assert_not_contains "$arm, publish: no decision is printed" "decision" "$out"
assert_not_contains "$arm, publish: the key is never echoed" "$pk_body" "$(cat "$tmp/publish.err")"

# --- the review cycle: the snapshot it exports -------------------------------

PAGE=22222222-2222-4222-8222-222222222222
routes() {
  cat <<EOF
GET /v1/comments?block_id=$PAGE&page_size=100 $1 200
GET /v1/blocks/$PAGE/children?page_size=100 blocks-empty.json 200
PATCH /v1/pages/$PAGE/markdown markdown-patched.json 200
EOF
}
# review_venture <dir> <title> — a committed venture wired to the fake page.
review_venture() {
  inception_fixture_write "$1" || return 1
  sed "1s/.*/# $2 — Brief/" "$1/brief.md" >"$1/brief.new" && mv "$1/brief.new" "$1/brief.md"
  git init -q "$1" && git -C "$1" add -A && git -C "$1" commit -qm "chore: seed the venture" || return 1
  "$NOTION" configure --page "$PAGE" "$1" >/dev/null
}

# The snapshot opens with a fixed phrase (inception-review-cycle.sh's export)
# and then the venture's title, which sets the marker's offset; the key sits
# in a committed bundle file.
routes comments-empty.json >"$tmp/routes-export"
notion_fake_install "$tmp/bin-export" "$FIX" "$tmp/routes-export" "$tmp/log-export" || exit 1
snapshot_opening='> Review copy of '
ev="$tmp/review-export"
review_venture "$ev" "$(pad $((257 - ${#snapshot_opening})))ustar" || exit 1
printf '\n%s\n' "$pk_line" >>"$ev/plan.md"
git -C "$ev" commit -qam "docs: plan notes" || exit 1
out=$(PATH="$tmp/bin-export:$PATH" "$CYCLE" export --adapter notion --confirmed "$ev" 2>&1)
rc=$?
assert_eq "$arm, review export: a snapshot carrying a key is not exported (exit 1)" 1 "$rc"
assert_contains "$arm, review export: the refusal says why" "credential" "$out"
assert_eq "$arm, review export: nothing was sent" "0" "$(grep -c -e '-X PATCH' "$tmp/log-export/argv" 2>/dev/null || true)"

# --- the review cycle: the comments it harvests ------------------------------

# The harvested items open with fixed fields (the ledger layout in
# inception-review-cycle.sh's harvest) and then the commenter's name, which
# sets the marker's offset; the key sits in the comment.
c_id=c1000000-0000-4000-8000-000000000001
d_id=d1000000-0000-4000-8000-000000000001
c_src="notion:comment:$c_id"
item_opening=$(printf '\n### FB-1 — %s\n\nSource: %s\nThread: %s\nAuthor: x' "$c_src" "$c_src" "$d_id")
mkdir -p "$tmp/fix-harvest"
cp "$FIX"/*.json "$tmp/fix-harvest/"
cat >"$tmp/fix-harvest/comments-leak.json" <<EOF
{
  "object": "list",
  "results": [
    {
      "object": "comment",
      "id": "$c_id",
      "parent": { "type": "page_id", "page_id": "$PAGE" },
      "discussion_id": "$d_id",
      "created_time": "2026-10-20T15:04:00.000Z",
      "last_edited_time": "2026-10-20T15:04:00.000Z",
      "created_by": { "object": "user", "id": "u1000000-0000-4000-8000-000000000001" },
      "rich_text": [
        { "type": "text", "text": { "content": "$pk_line" }, "plain_text": "$pk_line" }
      ],
      "display_name": { "type": "user", "resolved_name": "$(pad $((257 - ${#item_opening} + 1)))ustar" },
      "attachments": []
    }
  ],
  "next_cursor": null,
  "has_more": false,
  "type": "comment",
  "comment": {},
  "request_status": "complete"
}
EOF
routes comments-leak.json >"$tmp/routes-harvest"
notion_fake_install "$tmp/bin-harvest" "$tmp/fix-harvest" "$tmp/routes-harvest" "$tmp/log-harvest" || exit 1
hv="$tmp/review-harvest"
review_venture "$hv" "Harbor Ledger" || exit 1
PATH="$tmp/bin-harvest:$PATH" "$CYCLE" export --adapter notion --confirmed "$hv" >/dev/null 2>&1
assert_eq "setup: the clean snapshot is exported" 0 "$?"
out=$(PATH="$tmp/bin-harvest:$PATH" "$CYCLE" harvest "$hv" 2>&1)
rc=$?
# Redacted and recorded (0) or refused (1) both keep the key out; the
# gitleaks arm's report names no line redact_secrets can use, so it refuses.
kept_out=0
case $rc in 0 | 1) kept_out=1 ;; esac
assert_eq "$arm, review harvest: a comment carrying a key is redacted or refused" 1 "$kept_out"
assert_contains "$arm, review harvest: the outcome says why" "credential" "$out"
assert_not_contains "$arm, review harvest: the key never reaches the ledger" "$pk_body" "$(cat "$hv/feedback/ledger.md")"
assert_not_contains "$arm, review harvest: no commit carries the key" "$pk_body" "$(git -C "$hv" log -p --all)"

if [ "$failures" -ne 0 ]; then
  echo "test-inception-secret-screen-leadin: $failures failure(s)" >&2
  exit 1
fi
echo "test-inception-secret-screen-leadin: all checks passed"
