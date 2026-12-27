#!/bin/sh
# test-spec-parse.sh — unit tests for scripts/spec-parse.sh, the shared
# spec-parse grammar library (format-grammar Tasks 1 and 2; REQ-B1.1,
# REQ-B1.2, REQ-B1.3, REQ-B1.4, REQ-B1.6, REQ-C1.1 · D-3, D-4, D-5, D-6,
# D-7, D-8).
#
# Properties verified:
#   1. The lib sources cleanly under POSIX sh and exposes the
#      spec_parse_extract_tasks entry point (REQ-B1.1).
#   2. The extraction emits the canonical definition-content stream: task
#      heading plus the five definition field bullets with continuation
#      lines, records sorted numerically by task id, annotations and
#      non-task content excluded — pinned by a hand-written golden stream
#      (REQ-B1.2).
#   3. Zero task blocks emit an empty stream with a zero exit.
#   4. Failure modes fail closed with a non-zero exit, a clear stderr
#      message, and no partial stream on stdout: duplicate task ids,
#      NUL-bearing input (REQ-B1.6d), a missing or unreadable file.
#   5. Consumers fail closed when the lib is missing or syntax-erroring
#      (REQ-B1.6a): scripts/spec-anchor.sh and
#      scripts/migrate-format-version.sh refuse to run rather than fall
#      back to a private copy, and no anchor reaches stdout.
#   6. spec_parse_header_value implements the header-block-scoped
#      declaration parse (REQ-B1.3, REQ-A1.3, D-7): a declaration inside the
#      leading header block is parsed, a column-0 body literal is inert (so
#      it can no longer mask a MISSING declaration), CRLF and hard-break
#      whitespace are trimmed, and a DUPLICATE in-header `Format-version:`
#      or `Status:` declaration fails closed (REQ-A1.2, REQ-D1.9, D-6) while
#      a non-load-bearing key keeps first-match-wins. Its batched sibling
#      spec_parse_header_block (D-3) agrees with it byte for byte on every
#      fixture, and a duplicated load-bearing key emits ONLY the `hdrdup`
#      record — never a positional-winner value a consumer could read.
#   7. spec_parse_parked_map implements the parked-map/reference-bullet parse
#      in the single v2 posture (REQ-B1.4, REQ-C1.1, D-8): column-0 fences
#      are illustration (doctrine/spec-format.md, *Fenced illustration*),
#      section headings are matched CRLF-tolerantly,
#      a reference is a complete `**Task <token>**` lead with a
#      whitespace-free token, plain prose bullets are tolerated, near-miss
#      leads are rejected loudly, and end-of-file inside an open fence is
#      malformed input that fails closed with no partial stream.
#
# POSIX sh (matching the sourced lib's `# shellcheck shell=sh`); the `test`
# mise task also runs every tests/*.sh under /bin/bash, the bash 3.2 floor.
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
lib="$here/../scripts/spec-parse.sh"
scripts_dir="$here/../scripts"

fail() {
  printf '%s\n' "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------------------
# Property 1: the lib exists, sources cleanly, and exposes the entry point.
# ---------------------------------------------------------------------------
[ -f "$lib" ] || fail "scripts/spec-parse.sh missing (the shared grammar lib, REQ-B1.1)"
[ -r "$lib" ] || fail "scripts/spec-parse.sh unreadable"
# shellcheck source=scripts/spec-parse.sh
. "$lib" || fail "sourcing scripts/spec-parse.sh failed"
command -v spec_parse_extract_tasks >/dev/null 2>&1 \
  || fail "spec_parse_extract_tasks entry point missing after sourcing"
echo "ok: lib sources cleanly and exposes spec_parse_extract_tasks"

# ---------------------------------------------------------------------------
# Property 2: golden extraction stream. Fixture exercises: numeric id
# sorting (1 < 2 < 2.5 < 10, document order shuffled), a wrapped
# continuation line, all three known annotation bullets plus an unknown
# one (excluded, with continuations), intro prose, section headings,
# a non-task H3 whose definition-like bullet must not leak, and a
# Deferred bullet (all excluded).
# ---------------------------------------------------------------------------
cat >"$tmp/tasks.md" <<'EOF'
# Fixture — Tasks

**Status:** Active

Intro prose that is not task-definition content.

## In progress

### Task 10 — Tenth thing

- **Deliverables:** A doohickey.
- **Done when:** The doohickey exists.
- **Dependencies:** 2.5
- **Citations:** D-4 · REQ-X1.4
- **Estimated effort:** 1 day
- **Status:** implementing
- **Last activity:** 2026-07-22
- **Dispatch:** backend=tmux · window=`fixture` · dispatched 2026-07-22T00:00Z ·
  branch `planwright/fixture/task-10` · worktree `.claude/worktrees/task-10`

## Forward plan

### Task 2.5 — Inserted thing

- **Deliverables:** A gizmo.
- **Done when:** The gizmo exists.
- **Dependencies:** 2
- **Citations:** D-3 · REQ-X1.3
- **Estimated effort:** half day
- **Reviewed-by:** an annotation kind this version does not know, with a
  continuation line that must stay excluded too.

### Task 2 — Second thing

- **Deliverables:** A gadget, described further on a tab-indented
	continuation line that must be kept byte-for-byte.
- **Done when:** The gadget exists.
- **Dependencies:** 1
- **Citations:** D-2 · REQ-X1.2
- **Estimated effort:** 1 day

### Notes

- **Done when:** sneaky bullet under a non-task H3; must not join a record

## Completed

### Task 1 — First thing

- **Deliverables:** A widget; plus a wrapped deliverable line that
  continues onto a second line.
- **Done when:** The widget exists.
- **Dependencies:** none
- **Citations:** D-1 · REQ-X1.1
- **Estimated effort:** half day
- **Status:** merged in PR #7

## Deferred

- **A deferral bullet.** Not task-definition content. **Gate:** never.
EOF

cat >"$tmp/golden" <<'EOF'
### Task 1 — First thing
- **Deliverables:** A widget; plus a wrapped deliverable line that
  continues onto a second line.
- **Done when:** The widget exists.
- **Dependencies:** none
- **Citations:** D-1 · REQ-X1.1
- **Estimated effort:** half day
### Task 2 — Second thing
- **Deliverables:** A gadget, described further on a tab-indented
	continuation line that must be kept byte-for-byte.
- **Done when:** The gadget exists.
- **Dependencies:** 1
- **Citations:** D-2 · REQ-X1.2
- **Estimated effort:** 1 day
### Task 2.5 — Inserted thing
- **Deliverables:** A gizmo.
- **Done when:** The gizmo exists.
- **Dependencies:** 2
- **Citations:** D-3 · REQ-X1.3
- **Estimated effort:** half day
### Task 10 — Tenth thing
- **Deliverables:** A doohickey.
- **Done when:** The doohickey exists.
- **Dependencies:** 2.5
- **Citations:** D-4 · REQ-X1.4
- **Estimated effort:** 1 day
EOF

spec_parse_extract_tasks "$tmp/tasks.md" >"$tmp/out" \
  || fail "extraction failed on the golden fixture"
cmp -s "$tmp/golden" "$tmp/out" \
  || fail "extraction deviates from the golden stream: $(diff "$tmp/golden" "$tmp/out" | head -5)"
echo "ok: extraction matches the golden definition-content stream (REQ-B1.2)"

# Determinism: same bytes on recomputation.
spec_parse_extract_tasks "$tmp/tasks.md" >"$tmp/out2"
cmp -s "$tmp/out" "$tmp/out2" || fail "extraction is non-deterministic"
echo "ok: extraction is deterministic"

# A relative path with a valid identifier before an `=` must be read as a
# file, not swallowed by awk's operand-as-variable-assignment parsing —
# that misparse made awk read stdin and emit an empty stream with exit 0,
# the named fail-open (REQ-B1.6f). The lib feeds awk via redirection, so
# the extraction must succeed with the file's actual content.
mkdir "$tmp/eq"
printf '### Task 1 — Equals-bearing name\n\n- **Done when:** parsed as a file.\n' >"$tmp/eq/x=1.md"
eq_out=$(cd "$tmp/eq" && spec_parse_extract_tasks "x=1.md" </dev/null) \
  || fail "extraction failed on an =-bearing filename"
[ -n "$eq_out" ] || fail "=-bearing filename emitted an empty stream (awk assignment misparse fail-open)"
case $eq_out in
  *"Equals-bearing name"*) ;;
  *) fail "=-bearing filename extraction lost the task content: $eq_out" ;;
esac
echo "ok: an =-bearing filename is read as a file, not an awk assignment"

# A relative path starting with `-` must be screened and read as a file, not
# taken for an option by any command that receives it as an operand.
mkdir "$tmp/dash"
printf '### Task 1 — Dash-led name\n\n- **Done when:** parsed as a file.\n' >"$tmp/dash/-t.md"
dash_out=$(cd "$tmp/dash" && spec_parse_extract_tasks "-t.md" </dev/null) \
  || fail "extraction failed on a dash-led filename"
case $dash_out in
  *"Dash-led name"*) ;;
  *) fail "dash-led filename extraction lost the task content: $dash_out" ;;
esac
printf '### Task 1 — x\n\n- **Done when:** a \000 b\n' >"$tmp/dash/-nul.md"
if dash_err=$(cd "$tmp/dash" && spec_parse_extract_tasks "-nul.md" 2>&1 >/dev/null); then
  fail "a NUL-bearing dash-led filename passed the screen"
fi
case $dash_err in
  *"NUL byte"*) ;;
  *) fail "a NUL-bearing dash-led filename was not refused as a NUL: $dash_err" ;;
esac
echo "ok: a dash-led filename is screened and read as a file, not an option"

# ---------------------------------------------------------------------------
# Property 2b: the lib's working variables stay in the spec_parse__
# namespace. POSIX sh has no locals, so a sourced lib's assignments land in
# the sourcing consumer's global scope: generic names would silently
# clobber consumer state on every call. Sentinels are checked after both a
# success path and an error path (the error path is what exercises
# spec_parse_printable, whose own working variable stays `spec_parse__p`),
# called directly — not inside a command substitution, whose subshell would
# hide the clobber.
# ---------------------------------------------------------------------------
sp_total='caller-total'
sp_kept='caller-kept'
sp_p='caller-p'
spec_parse_extract_tasks "$tmp/tasks.md" >/dev/null \
  || fail "extraction failed during the namespace check"
if spec_parse_extract_tasks "$tmp/no-such-file.md" >/dev/null 2>&1; then
  fail "missing file unexpectedly succeeded during the namespace check"
fi
[ "$sp_total" = 'caller-total' ] || fail "lib clobbered the caller variable sp_total"
[ "$sp_kept" = 'caller-kept' ] || fail "lib clobbered the caller variable sp_kept"
[ "$sp_p" = 'caller-p' ] || fail "lib clobbered the caller variable sp_p"
unset sp_total sp_kept sp_p
echo "ok: lib working variables stay in the spec_parse__ namespace"

# ---------------------------------------------------------------------------
# Property 2c: spec_parse_printable is an exported entry point, not a lib
# internal — spec-anchor.sh calls it to name which spec file carried a
# malformed header block. Pinned directly because it is now surface: it strips
# the echo-safety C0 + DEL + C1 range, keeps every other byte, and falls back
# to a fixed label when nothing printable survives (REQ-B1.6c).
# ---------------------------------------------------------------------------
sp_out=$(spec_parse_printable "$(printf 'spec\033[31m/req\007.md')") \
  || fail "spec_parse_printable failed on a control-byte-bearing path"
[ "$sp_out" = 'spec[31m/req.md' ] \
  || fail "spec_parse_printable did not strip the control bytes: '$sp_out'"

sp_out=$(spec_parse_printable 'plain/requirements.md') \
  || fail "spec_parse_printable failed on a plain path"
[ "$sp_out" = 'plain/requirements.md' ] \
  || fail "spec_parse_printable altered a printable path: '$sp_out'"

sp_out=$(spec_parse_printable "$(printf '\001\002\177')") \
  || fail "spec_parse_printable failed on an all-control path"
[ "$sp_out" = '(unprintable path)' ] \
  || fail "spec_parse_printable lost its fallback label: '$sp_out'"
[ "$(spec_parse_printable "$(printf '\001')" 'custom label')" = 'custom label' ] \
  || fail "spec_parse_printable ignored its fallback argument"
[ "$(spec_parse_printable "$(printf '\001')" '')" = '(unprintable path)' ] \
  || fail "an empty fallback argument did not fall back to the default label"
[ "$(spec_parse_printable 'kept' 'custom label')" = 'kept' ] \
  || fail "the fallback replaced a printable value"
unset sp_out
echo "ok: spec_parse_printable strips control bytes and falls back when empty"

# ---------------------------------------------------------------------------
# Property 3: zero task blocks emit an empty stream, exit 0.
# ---------------------------------------------------------------------------
cat >"$tmp/zero.md" <<'EOF'
# Fixture — Tasks

**Status:** Active

## Forward plan

(none yet)
EOF
spec_parse_extract_tasks "$tmp/zero.md" >"$tmp/zero.out" \
  || fail "extraction failed on a zero-task file"
[ ! -s "$tmp/zero.out" ] || fail "zero-task extraction emitted content"
echo "ok: zero task blocks emit an empty stream"

# ---------------------------------------------------------------------------
# Property 4a: duplicate task ids fail closed — non-zero exit, a clear
# message, and NO partial stream on stdout (a truncated stream consumed as
# complete is the named fail-open, REQ-B1.6f).
# ---------------------------------------------------------------------------
cat >"$tmp/dup.md" <<'EOF'
## Forward plan

### Task 2 — Second thing

- **Done when:** The gadget exists.

### Task 2 — Second thing again

- **Done when:** Never; this input is invalid.
EOF
if err=$(spec_parse_extract_tasks "$tmp/dup.md" 2>&1 >"$tmp/dup.out"); then
  fail "duplicate task id did not fail"
fi
case $err in
  *"duplicate task id"*) ;;
  *) fail "duplicate-id failure lacks a clear message: $err" ;;
esac
[ ! -s "$tmp/dup.out" ] || fail "duplicate-id failure emitted a partial stream"
echo "ok: duplicate task ids fail closed with no partial stream"

# Two distinct ids that collide onto one sort key are refused the same way
# (documented id-grammar bound: the key reads at most two numeric
# components, so a third component like 2.5.1 collides with 2.5).
cat >"$tmp/dup-key.md" <<'EOF'
## Forward plan

### Task 2.5 — Two-component id

- **Done when:** The gizmo exists.

### Task 2.5.1 — Colliding three-component id

- **Done when:** Never; the id grammar has no third component.
EOF
if err=$(spec_parse_extract_tasks "$tmp/dup-key.md" 2>&1 >"$tmp/dup-key.out"); then
  fail "colliding sort keys (2.5 vs 2.5.1) did not fail"
fi
case $err in
  *"duplicate task id"*) ;;
  *) fail "sort-key collision lacks the duplicate-id message: $err" ;;
esac
[ ! -s "$tmp/dup-key.out" ] || fail "sort-key collision emitted a partial stream"
echo "ok: ids colliding onto one sort key are refused as duplicates (id-grammar bound)"

# ---------------------------------------------------------------------------
# Property 4b: NUL-bearing input is malformed and fails closed (REQ-B1.6d,
# generalizing the drain-gates.sh screen — awk truncates records at NUL,
# which would silently hide definition lines from the stream).
# ---------------------------------------------------------------------------
{
  printf '### Task 1 — First thing\n'
  printf -- '- **Done when:** truncated after a NUL \000 byte hides the rest\n'
} >"$tmp/nul.md"
if err=$(spec_parse_extract_tasks "$tmp/nul.md" 2>&1 >"$tmp/nul.out"); then
  fail "NUL-bearing input did not fail"
fi
case $err in
  *NUL*) ;;
  *) fail "NUL failure lacks a clear message: $err" ;;
esac
[ ! -s "$tmp/nul.out" ] || fail "NUL failure emitted a partial stream"
echo "ok: NUL-bearing input fails closed (REQ-B1.6d)"

# ---------------------------------------------------------------------------
# Property 4b2: the NUL screen fails CLOSED when its own tooling fails
# (REQ-B1.6d). A failing `cmp` must not silently pass the screen — verified by
# stubbing cmp as a shell function (function lookup precedes PATH, same
# shell) over a NUL-free file the parse otherwise accepts, so only the
# screen's own failure handling can refuse it.
# ---------------------------------------------------------------------------
if out=$(
  # shellcheck disable=SC2329 # called by the sourced lib, out of shellcheck's sight
  cmp() { return 2; }
  spec_parse_extract_tasks "$tmp/tasks.md" 2>/dev/null
); then
  fail "NUL screen fell open when cmp failed (REQ-B1.6d fail-closed)"
fi
[ -z "$out" ] || fail "NUL-screen tool failure emitted a stream: $out"
echo "ok: NUL screen fails closed when its tooling fails (REQ-B1.6d)"

# Same property for the tr side. A failing tr is NOT caught by its status
# (the pipeline's exit status is cmp's): it shortens the stream instead, so
# the screen must refuse via the NUL refusal — still fail-closed, with no
# stream on stdout.
if out=$(
  # shellcheck disable=SC2329 # called by the sourced lib, out of shellcheck's sight
  tr() { return 1; }
  spec_parse_extract_tasks "$tmp/nul.md" 2>/dev/null
); then
  fail "NUL screen fell open when tr failed (REQ-B1.6d fail-closed)"
fi
[ -z "$out" ] || fail "NUL-screen tr failure emitted a stream: $out"
echo "ok: NUL screen fails closed when tr fails (REQ-B1.6d)"

# ---------------------------------------------------------------------------
# Property 4b3: lib stderr diagnostics sanitize the echoed path (REQ-B1.6c).
# A hostile directory name carrying ESC/BEL bytes must not reach stderr raw
# (spec-anchor does not capture lib stderr; raw bytes would drive the
# operator's terminal).
# ---------------------------------------------------------------------------
evil_dir="$tmp/$(printf 'evil\033]0;owned\007dir')"
mkdir "$evil_dir"
cp "$tmp/nul.md" "$evil_dir/tasks.md"
if spec_parse_extract_tasks "$evil_dir/tasks.md" >/dev/null 2>"$tmp/esc.err"; then
  fail "NUL-bearing file in hostile dir did not fail"
fi
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/esc.err" \
  || LC_ALL=C grep -q "$(printf '\007')" "$tmp/esc.err"; then
  fail "raw ESC/BEL bytes reached stderr through the path echo (REQ-B1.6c): $(od -c "$tmp/esc.err" | head -2)"
fi
grep -q "NUL byte" "$tmp/esc.err" || fail "hostile-path NUL failure lacks the NUL message"
echo "ok: lib stderr sanitizes hostile path bytes (REQ-B1.6c)"

# ---------------------------------------------------------------------------
# Property 4a2: the duplicate-id diagnostic sanitizes the echoed id
# (REQ-B1.6c). Two headings whose ids collide numerically, the second
# carrying an ESC byte inside the id token.
# ---------------------------------------------------------------------------
{
  printf '### Task 2 — First\n\n- **Done when:** a\n\n'
  printf '### Task 2\033x — Hostile duplicate\n\n- **Done when:** b\n'
} >"$tmp/dup-esc.md"
if spec_parse_extract_tasks "$tmp/dup-esc.md" >/dev/null 2>"$tmp/dup-esc.err"; then
  fail "escape-byte duplicate id did not fail"
fi
grep -q "duplicate task id" "$tmp/dup-esc.err" \
  || fail "escape-byte duplicate lacks the duplicate-id message: $(cat "$tmp/dup-esc.err")"
# The sanitizer must strip ONLY the hostile byte: the id's printable bytes
# survive, so an over-stripping regression (deleting the whole id) fails.
grep -q "duplicate task id 2x" "$tmp/dup-esc.err" \
  || fail "sanitized duplicate id lost its printable bytes: $(cat "$tmp/dup-esc.err")"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/dup-esc.err"; then
  fail "raw ESC byte reached stderr through the duplicate-id echo (REQ-B1.6c)"
fi
echo "ok: duplicate-id diagnostic sanitizes hostile id bytes (REQ-B1.6c)"

# ---------------------------------------------------------------------------
# Property 4c: a missing file fails closed with a clear message.
# ---------------------------------------------------------------------------
if err=$(spec_parse_extract_tasks "$tmp/no-such-file.md" 2>&1 >/dev/null); then
  fail "missing file did not fail"
fi
case $err in
  *"missing or unreadable"*) ;;
  *) fail "missing-file failure lacks a clear message: $err" ;;
esac
echo "ok: a missing file fails closed"

# Unreadable file.
cp "$tmp/zero.md" "$tmp/unreadable.md"
chmod 000 "$tmp/unreadable.md"
if hermetic_access_denied r "$tmp/unreadable.md"; then
  if err=$(spec_parse_extract_tasks "$tmp/unreadable.md" 2>&1 >/dev/null); then
    chmod 644 "$tmp/unreadable.md"
    fail "unreadable file did not fail"
  fi
  case $err in
    *"missing or unreadable"*) ;;
    *)
      chmod 644 "$tmp/unreadable.md"
      fail "unreadable-file failure lacks a clear message: $err"
      ;;
  esac
  echo "ok: an unreadable file fails closed"
else
  printf '%s\n' "skip: unreadable task file: the running user still reads $tmp/unreadable.md under mode 000"
fi
chmod 644 "$tmp/unreadable.md"

# ---------------------------------------------------------------------------
# Property 5: consumers fail closed when the lib cannot be sourced
# (REQ-B1.6a — a bare POSIX `.` of a missing file continuing fail-open is
# forbidden). A scripts-dir copy with the lib removed must make
# spec-anchor.sh and migrate-format-version.sh refuse with a clear
# message, emitting no anchor.
# ---------------------------------------------------------------------------
# Only the consumers under test and their own sourced/checked siblings are
# copied (not the whole scripts dir): spec-anchor.sh sources the lib;
# migrate-format-version.sh additionally sources echo-safety.sh and
# pre-checks spec-anchor.sh and orchestrate-lock.sh.
mkdir "$tmp/scripts-nolib"
for s in spec-anchor.sh migrate-format-version.sh echo-safety.sh orchestrate-lock.sh; do
  cp "$scripts_dir/$s" "$tmp/scripts-nolib/"
done

mkdir "$tmp/spec"
printf '%s\n' '# F — Requirements' '' '**Status:** Draft' >"$tmp/spec/requirements.md"
printf '%s\n' '# F — Design' >"$tmp/spec/design.md"
printf '%s\n' '# F — Test Spec' >"$tmp/spec/test-spec.md"
cp "$tmp/zero.md" "$tmp/spec/tasks.md"

# Consumers are invoked via `sh <script>` rather than direct exec: a fresh
# executable in a temp dir trips macOS Gatekeeper's first-exec assessment
# (tens of seconds of wall clock); reading it as data does not.
if out=$(sh "$tmp/scripts-nolib/spec-anchor.sh" "$tmp/spec" 2>"$tmp/anchor.err"); then
  fail "spec-anchor.sh succeeded without the lib (fail-open, REQ-B1.6a)"
fi
[ -z "$out" ] || fail "spec-anchor.sh emitted output without the lib: $out"
grep -q "spec-parse.sh" "$tmp/anchor.err" \
  || fail "spec-anchor.sh missing-lib refusal does not name the lib: $(cat "$tmp/anchor.err")"
echo "ok: spec-anchor.sh fails closed when the lib is missing (REQ-B1.6a)"

if sh "$tmp/scripts-nolib/migrate-format-version.sh" "$tmp/spec" >/dev/null 2>"$tmp/migrate.err"; then
  fail "migrate-format-version.sh succeeded without the lib (fail-open, REQ-B1.6a)"
fi
grep -q "spec-parse.sh" "$tmp/migrate.err" \
  || fail "migrate-format-version.sh missing-lib refusal does not name the lib: $(cat "$tmp/migrate.err")"
echo "ok: migrate-format-version.sh fails closed when the lib is missing (REQ-B1.6a)"

# The guard diagnostic sanitizes the echoed lib path (the REQ-B1.6c posture
# extended to the consumers' own guards): a checkout directory name carrying
# ESC/BEL bytes must not reach stderr raw, while the refusal still names
# spec-parse.sh.
evil_scripts="$tmp/$(printf 'esc\033]0;owned\007')-scripts"
mkdir "$evil_scripts"
for s in spec-anchor.sh migrate-format-version.sh echo-safety.sh orchestrate-lock.sh; do
  cp "$scripts_dir/$s" "$evil_scripts/"
done
if out=$(sh "$evil_scripts/spec-anchor.sh" "$tmp/spec" 2>"$tmp/evil-anchor.err"); then
  fail "spec-anchor.sh succeeded without the lib (hostile-dir guard)"
fi
[ -z "$out" ] || fail "spec-anchor.sh emitted output without the lib (hostile dir): $out"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/evil-anchor.err" \
  || LC_ALL=C grep -q "$(printf '\007')" "$tmp/evil-anchor.err"; then
  fail "raw ESC/BEL reached stderr through spec-anchor.sh's guard path echo: $(od -c "$tmp/evil-anchor.err" | head -2)"
fi
grep -q "spec-parse.sh" "$tmp/evil-anchor.err" \
  || fail "spec-anchor.sh sanitized guard refusal no longer names the lib: $(cat "$tmp/evil-anchor.err")"
if sh "$evil_scripts/migrate-format-version.sh" "$tmp/spec" >/dev/null 2>"$tmp/evil-migrate.err"; then
  fail "migrate-format-version.sh succeeded without the lib (hostile-dir guard)"
fi
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/evil-migrate.err" \
  || LC_ALL=C grep -q "$(printf '\007')" "$tmp/evil-migrate.err"; then
  fail "raw ESC/BEL reached stderr through migrate-format-version.sh's guard path echo: $(od -c "$tmp/evil-migrate.err" | head -2)"
fi
grep -q "spec-parse.sh" "$tmp/evil-migrate.err" \
  || fail "migrate-format-version.sh sanitized guard refusal no longer names the lib: $(cat "$tmp/evil-migrate.err")"
echo "ok: both consumers sanitize the guard's echoed lib path"

# A syntax-erroring lib copy must also refuse (either the guard fires or
# the sourcing shell aborts — both are fail-closed, non-zero, no anchor)
# and must say *something* on stderr (a silent refusal is undiagnosable).
mkdir "$tmp/scripts-badlib"
cp "$scripts_dir/spec-anchor.sh" "$scripts_dir/migrate-format-version.sh" \
  "$scripts_dir/echo-safety.sh" "$scripts_dir/orchestrate-lock.sh" \
  "$tmp/scripts-badlib/"
printf '%s\n' 'if then fi (((' >"$tmp/scripts-badlib/spec-parse.sh"
if out=$(sh "$tmp/scripts-badlib/spec-anchor.sh" "$tmp/spec" 2>"$tmp/badlib.err"); then
  fail "spec-anchor.sh succeeded with a syntax-erroring lib (fail-open, REQ-B1.6a)"
fi
[ -z "$out" ] || fail "spec-anchor.sh emitted output with a syntax-erroring lib: $out"
[ -s "$tmp/badlib.err" ] || fail "spec-anchor.sh refused the syntax-erroring lib silently"
echo "ok: spec-anchor.sh fails closed on a syntax-erroring lib (REQ-B1.6a)"

if sh "$tmp/scripts-badlib/migrate-format-version.sh" "$tmp/spec" >/dev/null 2>"$tmp/badlib-m.err"; then
  fail "migrate-format-version.sh succeeded with a syntax-erroring lib (fail-open, REQ-B1.6a)"
fi
[ -s "$tmp/badlib-m.err" ] || fail "migrate-format-version.sh refused the syntax-erroring lib silently"
echo "ok: migrate-format-version.sh fails closed on a syntax-erroring lib (REQ-B1.6a)"

# An unreadable lib must trip the guards' [ -r ] branch in both consumers
mkdir "$tmp/scripts-noread"
cp "$scripts_dir/spec-anchor.sh" "$scripts_dir/migrate-format-version.sh" \
  "$scripts_dir/echo-safety.sh" "$scripts_dir/orchestrate-lock.sh" \
  "$scripts_dir/spec-parse.sh" "$tmp/scripts-noread/"
chmod 000 "$tmp/scripts-noread/spec-parse.sh"
if hermetic_access_denied r "$tmp/scripts-noread/spec-parse.sh"; then
  if out=$(sh "$tmp/scripts-noread/spec-anchor.sh" "$tmp/spec" 2>"$tmp/noread.err"); then
    fail "spec-anchor.sh succeeded with an unreadable lib (fail-open, REQ-B1.6a)"
  fi
  [ -z "$out" ] || fail "spec-anchor.sh emitted output with an unreadable lib: $out"
  grep -q "spec-parse.sh" "$tmp/noread.err" \
    || fail "spec-anchor.sh unreadable-lib refusal does not name the lib: $(cat "$tmp/noread.err")"
  if sh "$tmp/scripts-noread/migrate-format-version.sh" "$tmp/spec" >/dev/null 2>"$tmp/noread-m.err"; then
    fail "migrate-format-version.sh succeeded with an unreadable lib (fail-open, REQ-B1.6a)"
  fi
  grep -q "spec-parse.sh" "$tmp/noread-m.err" \
    || fail "migrate-format-version.sh unreadable-lib refusal does not name the lib: $(cat "$tmp/noread-m.err")"
  echo "ok: both consumers fail closed on an unreadable lib (REQ-B1.6a)"
else
  printf '%s\n' "skip: unreadable spec-parse lib: the running user still reads $tmp/scripts-noread/spec-parse.sh under mode 000"
fi
chmod 644 "$tmp/scripts-noread/spec-parse.sh"

# ---------------------------------------------------------------------------
# Property 5b: the consumers the header-declaration, parked-map, and line-80
# re-points added also fail closed when the lib is absent (REQ-B1.6a). Without
# this, a broken install would leave each of them calling an undefined function
# — under `set -u` without `set -e` that is the named fail-open, since an
# unchecked capture reads "command not found" as an absent declaration.
#
# tasks-pr-sync.sh is asserted separately below: it is a PostToolUse hook whose
# contract is fail-SOFT (exit 0, no write, a diagnostic), so "fail closed" there
# means no write rather than a non-zero exit.
# ---------------------------------------------------------------------------
mkdir "$tmp/scripts-nolib2"
for s in spec-status.sh orchestrate-select.sh drain-gates.sh spec-validate.sh \
  check-ledger.sh tasks-pr-sync.sh echo-safety.sh orchestrate-lock.sh \
  orchestrate-state.sh spec-model.sh; do
  cp "$scripts_dir/$s" "$tmp/scripts-nolib2/"
done

mkdir -p "$tmp/nolib-root/corpus"
{
  printf '# C — Requirements\n\n**Status:** Ready\n**Format-version:** 2\n'
} >"$tmp/nolib-root/corpus/requirements.md"
printf '# C — Design\n\n**Status:** Ready\n**Format-version:** 2\n' >"$tmp/nolib-root/corpus/design.md"
printf '# C — Test spec\n\n**Status:** Ready\n**Format-version:** 2\n' >"$tmp/nolib-root/corpus/test-spec.md"
{
  printf '# C — Tasks\n\n**Status:** Ready\n**Format-version:** 2\n\n## Tasks\n\n'
  printf '### Task 1 — Thing\n\n'
  printf -- '- **Done when:** done.\n'
} >"$tmp/nolib-root/corpus/tasks.md"

# nolib_refuses <label> <script> [args...] — the script must exit non-zero and
# name the missing lib on stderr, with nothing usable on stdout.
nolib_refuses() {
  nr_label=$1
  shift
  if nr_out=$(sh "$@" 2>"$tmp/nolib.err"); then
    fail "$nr_label succeeded without the lib (fail-open, REQ-B1.6a)"
  fi
  [ -z "$nr_out" ] \
    || fail "$nr_label emitted output without the lib (a partial answer is the fail-open): $nr_out"
  grep -q "spec-parse.sh" "$tmp/nolib.err" \
    || fail "$nr_label missing-lib refusal does not name the lib: $(cat "$tmp/nolib.err")"
  printf '%s\n' "ok: $nr_label fails closed when the lib is missing (REQ-B1.6a)"
}

nolib_refuses "spec-status.sh" "$tmp/scripts-nolib2/spec-status.sh" "$tmp/nolib-root/corpus"
nolib_refuses "orchestrate-select.sh" "$tmp/scripts-nolib2/orchestrate-select.sh" "$tmp/nolib-root/corpus"
nolib_refuses "drain-gates.sh" "$tmp/scripts-nolib2/drain-gates.sh" "$tmp/nolib-root"
nolib_refuses "spec-validate.sh" "$tmp/scripts-nolib2/spec-validate.sh" "$tmp/nolib-root/corpus"
nolib_refuses "check-ledger.sh" "$tmp/scripts-nolib2/check-ledger.sh" "$tmp/nolib-root/corpus/tasks.md"
# The bundle reader takes the same refusal as the other two line-80 consumers
# above: it degrades on an unreadable bundle FILE (exit 0, REQ-A1.5), but a
# missing grammar lib is a broken install, not a degraded bundle, so it refuses
# rather than parsing by a private copy of the rules it just gave up.
nolib_refuses "spec-model.sh" "$tmp/scripts-nolib2/spec-model.sh" "$tmp/nolib-root/corpus"

# tasks-pr-sync.sh, CLI arm: fail-closed exit 2 (the closed policy).
if sh "$tmp/scripts-nolib2/tasks-pr-sync.sh" reconcile-status "$tmp/nolib-root/corpus" \
  >/dev/null 2>"$tmp/nolib-sync.err"; then
  fail "tasks-pr-sync.sh reconcile-status succeeded without the lib (fail-open, REQ-B1.6a)"
fi
grep -q "spec-parse.sh" "$tmp/nolib-sync.err" \
  || fail "tasks-pr-sync.sh CLI missing-lib refusal does not name the lib: $(cat "$tmp/nolib-sync.err")"
echo "ok: tasks-pr-sync.sh CLI fails closed when the lib is missing (REQ-B1.6a)"

# tasks-pr-sync.sh, HOOK arm: fail-SOFT (exit 0) but writes nothing — the
# PostToolUse contract. The diagnostic still names the lib.
#
# Unlike the CLI arm above, the hook arm takes NO spec argument: it derives the
# spec id from `git rev-parse --abbrev-ref HEAD` in the ambient checkout and
# writes under that checkout's primary specs/. So it must run against a
# purpose-built fixture repo with a `planwright/<spec>/task-<n>` branch checked
# out, never against whatever branch happens to be current. Two ways the
# ambient form was wrong: on a detached HEAD (what actions/checkout leaves for
# a `pull_request` event) `--abbrev-ref` yields the literal `HEAD`, the
# convention-branch guard misses, and the hook no-ops with an empty stderr
# before ever reaching the require_spec_parse gate this pins; and where the
# branch DID match, the spec dir resolved into the real repo's specs/, so the
# no-write assertion compared a file the hook never targeted. The fixture
# mirrors make_repo / run_hook in tests/test-tasks-pr-sync.sh.
nolib_repo=$tmp/nolib-repo
mkdir -p "$nolib_repo/specs/corpus"
cp "$tmp/nolib-root/corpus/"*.md "$nolib_repo/specs/corpus/"
git -C "$nolib_repo" init -q -b main
git -C "$nolib_repo" config user.email test@example.com
git -C "$nolib_repo" config user.name test
git -C "$nolib_repo" config commit.gpgsign false
git -C "$nolib_repo" add -A
git -C "$nolib_repo" commit -qm "chore: fixture"
git -C "$nolib_repo" checkout -q -b planwright/corpus/task-1

cp "$nolib_repo/specs/corpus/tasks.md" "$tmp/nolib-pristine.md"
if ! (
  cd "$nolib_repo" \
    && printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr create --draft"},"tool_response":{"stdout":"https://github.com/o/r/pull/1","stderr":""}}' \
    | sh "$tmp/scripts-nolib2/tasks-pr-sync.sh"
) >/dev/null 2>"$tmp/nolib-hook.err"; then
  fail "tasks-pr-sync.sh hook arm exited non-zero without the lib (the hook contract is fail-soft)"
fi
cmp -s "$tmp/nolib-pristine.md" "$nolib_repo/specs/corpus/tasks.md" \
  || fail "tasks-pr-sync.sh hook arm wrote without the lib (fail-open, REQ-B1.6a)"
# The diagnostic must name the LIB, not a downstream symptom. Without the
# explicit require_spec_parse gate the write is still refused (the version gate
# catches the undefined function further in), so the no-write assertion alone
# passes either way; this assertion is what pins the gate itself, so a broken
# install reports the real cause instead of a bogus "unparseable Format-version".
grep -q "spec-parse.sh" "$tmp/nolib-hook.err" \
  || fail "tasks-pr-sync.sh hook missing-lib diagnostic does not name the lib: $(cat "$tmp/nolib-hook.err")"
echo "ok: tasks-pr-sync.sh hook arm degrades fail-soft, writes nothing, and names the lib (REQ-B1.6a)"

# ---------------------------------------------------------------------------
# Property 6: spec_parse_header_value — the header-block-scoped declaration
# parse (REQ-B1.3; REQ-A1.2, REQ-A1.3 · D-6, D-7).
# ---------------------------------------------------------------------------
command -v spec_parse_header_value >/dev/null 2>&1 \
  || fail "spec_parse_header_value entry point missing after sourcing (REQ-B1.3)"

hv() { spec_parse_header_value "$@"; }

# 6a. Canonical header block: both load-bearing keys parse.
cat >"$tmp/hdr-ok.md" <<'EOF'
# Fixture — Requirements

**Status:** Ready
**Last reviewed:** 2026-07-24
**Format-version:** 2
**Execution:** derived — see the status render

## Goal

Prose body.
EOF
got=$(hv "$tmp/hdr-ok.md" Format-version) || fail "header parse failed on the canonical block"
[ "$got" = 2 ] || fail "Format-version parsed as '$got', want '2'"
got=$(hv "$tmp/hdr-ok.md" Status) || fail "Status parse failed on the canonical block"
[ "$got" = Ready ] || fail "Status parsed as '$got', want 'Ready'"
echo "ok: header-block declarations parse for both load-bearing keys (REQ-B1.3)"

# 6b. A column-0 BODY literal is inert: it must not mask a MISSING header
# declaration (obs:89cf2853 — the latent bug the header scope closes).
cat >"$tmp/hdr-body-only.md" <<'EOF'
# Fixture — Tasks

**Status:** Ready

## Notes

**Format-version:** 1
EOF
got=$(hv "$tmp/hdr-body-only.md" Format-version) \
  || fail "body-literal fixture failed instead of reporting the declaration absent"
[ -z "$got" ] \
  || fail "a column-0 body **Format-version:** literal masked the missing header declaration (got '$got'; REQ-A1.3)"
echo "ok: a body-line declaration is inert and cannot mask a missing header one (REQ-A1.3)"

# The same for Status, and with a real header declaration present the body
# literal neither wins nor counts toward the duplicate rule.
cat >"$tmp/hdr-body-dup.md" <<'EOF'
# Fixture — Requirements

**Status:** Draft
**Format-version:** 2

## Body

**Status:** Done
**Format-version:** 1
EOF
got=$(hv "$tmp/hdr-body-dup.md" Status) || fail "body-literal Status fixture failed"
[ "$got" = Draft ] || fail "body Status literal changed the parsed value (got '$got')"
got=$(hv "$tmp/hdr-body-dup.md" Format-version) || fail "body-literal version fixture failed"
[ "$got" = 2 ] || fail "body version literal changed the parsed value (got '$got')"
echo "ok: body literals count toward neither the value nor the duplicate rule"

# 6c. A DUPLICATE in-header declaration is unparseable and fails closed, for
# both load-bearing keys, with nothing on stdout (REQ-A1.2, REQ-D1.9, D-6).
for key in Format-version Status; do
  {
    printf '# Fixture — Requirements\n\n'
    printf '**Status:** Ready\n'
    printf '**Format-version:** 2\n'
    printf '**%s:** 1\n\n' "$key"
    printf '## Goal\n'
  } >"$tmp/hdr-dup.md"
  if err=$(hv "$tmp/hdr-dup.md" "$key" 2>&1 >"$tmp/hdr-dup.out"); then
    fail "duplicate in-header $key: did not fail closed (REQ-A1.2)"
  fi
  [ ! -s "$tmp/hdr-dup.out" ] || fail "duplicate $key emitted a value: $(cat "$tmp/hdr-dup.out")"
  case $err in
    *duplicate*"$key"* | *"$key"*duplicate*) ;;
    *) fail "duplicate $key diagnostic does not name the key and the defect: $err" ;;
  esac
done
echo "ok: a duplicate in-header Format-version:/Status: declaration fails closed (REQ-A1.2, REQ-D1.9)"

# The other key still parses out of the same file: the fail-closed posture is
# per-declaration, not a whole-file refusal.
{
  printf '# Fixture — Requirements\n\n'
  printf '**Status:** Ready\n'
  printf '**Format-version:** 2\n'
  printf '**Format-version:** 1\n\n'
  printf '## Goal\n'
} >"$tmp/hdr-dup-fv.md"
got=$(hv "$tmp/hdr-dup-fv.md" Status) || fail "Status parse failed on a duplicate-version file"
[ "$got" = Ready ] || fail "Status parse disturbed by the duplicate version (got '$got')"
echo "ok: the fail-closed posture is scoped to the duplicated declaration"

# 6d. A non-load-bearing key keeps first-match-wins: D-6 scopes the
# fail-closed rule to the two load-bearing header keys, so a duplicate
# `Execution:` pointer line still resolves (the validator owns that finding).
cat >"$tmp/hdr-dup-other.md" <<'EOF'
# Fixture — Requirements

**Status:** Ready
**Format-version:** 2
**Execution:** derived — see the status render
**Execution:** something else

## Goal
EOF
got=$(hv "$tmp/hdr-dup-other.md" Execution) \
  || fail "a duplicate non-load-bearing key must not fail closed (D-6 scope)"
case $got in
  'derived'*) ;;
  *) fail "duplicate Execution: did not resolve first-match-wins (got '$got')" ;;
esac
echo "ok: the duplicate rule is scoped to Format-version:/Status: (D-6)"

# 6e. CRLF checkout: the value's trailing CR is trimmed AND a CR-only blank
# line does not end the header block (the defect that makes a CRLF bundle
# read as version-less).
{
  printf '# Fixture — Requirements\r\n'
  printf '\r\n'
  printf '**Status:** Ready\r\n'
  printf '**Format-version:** 2\r\n'
  printf '\r\n'
  printf '## Goal\r\n'
} >"$tmp/hdr-crlf.md"
got=$(hv "$tmp/hdr-crlf.md" Format-version) || fail "CRLF header parse failed"
[ "$got" = 2 ] || fail "CRLF Format-version parsed as '$got' (want '2'; trailing CR untrimmed?)"
got=$(hv "$tmp/hdr-crlf.md" Status) || fail "CRLF Status parse failed"
[ "$got" = Ready ] || fail "CRLF Status parsed as '$got'"
echo "ok: CRLF header blocks parse with the CR trimmed"

# A Markdown hard break (two trailing spaces) is trimmed too.
{
  printf '# Fixture — Requirements\n\n'
  printf '**Format-version:** 2  \n\n'
  printf '## Goal\n'
} >"$tmp/hdr-hardbreak.md"
got=$(hv "$tmp/hdr-hardbreak.md" Format-version) || fail "hard-break header parse failed"
[ "$got" = 2 ] || fail "hard-break Format-version parsed as '$got'"
echo "ok: trailing hard-break whitespace is trimmed"

# 6f. The header block ends at the first line that is neither blank, the H1,
# nor a bolded header line — so a declaration after prose is body content.
cat >"$tmp/hdr-after-prose.md" <<'EOF'
# Fixture — Requirements

Some prose that closes the header block.

**Format-version:** 2
EOF
got=$(hv "$tmp/hdr-after-prose.md" Format-version) || fail "post-prose fixture failed"
[ -z "$got" ] || fail "a declaration after prose was parsed as a header declaration (got '$got'; D-7)"
echo "ok: prose closes the header block (D-7)"

# A column-0 fence closes the block too, so a fenced example declaration is
# already outside every recognized block (the fence rule needs no separate
# guard here).
{
  printf '# Fixture — Requirements\n\n'
  printf '```\n'
  printf '**Format-version:** 1\n'
  printf '```\n\n'
  printf '**Format-version:** 2\n'
} >"$tmp/hdr-fenced.md"
got=$(hv "$tmp/hdr-fenced.md" Format-version) || fail "fenced-example fixture failed"
[ -z "$got" ] \
  || fail "a fenced example declaration was parsed as the header declaration (got '$got')"
echo "ok: a column-0 fence closes the header block, so fenced examples are inert"

# 6g. The H1 is optional: header-only fixtures and partial files legitimately
# open with the declarations.
printf '**Format-version:** 2\n**Status:** Ready\n\n## Tasks\n' >"$tmp/hdr-noh1.md"
got=$(hv "$tmp/hdr-noh1.md" Format-version) || fail "H1-less header parse failed"
[ "$got" = 2 ] || fail "H1-less Format-version parsed as '$got'"
echo "ok: the leading header block does not require an H1"

# 6h. Failure modes: missing file, NUL-bearing input, invalid key.
if err=$(hv "$tmp/no-such-file.md" Status 2>&1 >/dev/null); then
  fail "header parse of a missing file did not fail"
fi
case $err in
  *"missing or unreadable"*) ;;
  *) fail "missing-file header failure lacks a clear message: $err" ;;
esac
{
  printf '# F\n\n'
  printf '**Format-version:** 2\000 hidden\n'
} >"$tmp/hdr-nul.md"
if err=$(hv "$tmp/hdr-nul.md" Format-version 2>&1 >"$tmp/hdr-nul.out"); then
  fail "NUL-bearing header input did not fail closed (REQ-B1.6d)"
fi
case $err in
  *NUL*) ;;
  *) fail "NUL header failure lacks a clear message: $err" ;;
esac
[ ! -s "$tmp/hdr-nul.out" ] || fail "NUL header failure emitted a value"
if hv "$tmp/hdr-ok.md" 'Bad Key!' >/dev/null 2>&1; then
  fail "an invalid header key was accepted (identifier discipline)"
fi
echo "ok: header parse fails closed on a missing file, NUL input, and a bad key"

# 6i. `-` reads the caller's snapshot from stdin (the single-snapshot
# consumers own their own NUL screen; consumer contract clause (g)).
got=$(hv - Format-version <"$tmp/hdr-ok.md") || fail "stdin header parse failed"
[ "$got" = 2 ] || fail "stdin Format-version parsed as '$got'"
echo "ok: the header parse reads a caller snapshot from stdin"

# 6j. Namespace hygiene on both the success and the fail-closed paths.
sp_hv_key='caller-key'
sp_hv_strict='caller-strict'
hv "$tmp/hdr-ok.md" Status >/dev/null || fail "header parse failed during the namespace check"
hv "$tmp/no-such-file.md" Status >/dev/null 2>&1 || :
[ "$sp_hv_key" = 'caller-key' ] || fail "lib clobbered the caller variable sp_hv_key"
[ "$sp_hv_strict" = 'caller-strict' ] || fail "lib clobbered the caller variable sp_hv_strict"
unset sp_hv_key sp_hv_strict
echo "ok: header-parse working variables stay in the spec_parse__ namespace"

# 6k. spec_parse_header_block — the same parse, batched (D-3 batchability).
# Its records must AGREE with the single-key form byte for byte, since one awk
# program serves both; and the fail-closed duplicate posture must survive
# batching by construction (a duplicated load-bearing key emits no value at all,
# only `hdrdup`, so a forgetful consumer finds nothing to read).
command -v spec_parse_header_block >/dev/null 2>&1 \
  || fail "spec_parse_header_block entry point missing after sourcing (D-3)"

spec_parse_header_block "$tmp/hdr-ok.md" >"$tmp/hb.out" \
  || fail "batched header parse failed on the canonical block"
# Built with printf rather than a heredoc so the tab-separated expectations are
# unambiguous: one record per declaration, in file order, values raw.
{
  printf 'hdr\tStatus\tReady\n'
  printf 'hdr\tFormat-version\t2\n'
  printf 'hdr\tExecution\tderived — see the status render\n'
} >"$tmp/hb.golden"
# `Last reviewed` carries a space, so it fails the header-key grammar and emits
# no record — a malformed key cannot forge one.
grep -q 'Last reviewed' "$tmp/hb.out" \
  && fail "a space-bearing key emitted a record (header-key grammar not screened)"
cmp -s "$tmp/hb.golden" "$tmp/hb.out" \
  || fail "batched header stream deviates from the golden: $(diff "$tmp/hb.golden" "$tmp/hb.out" | head -6)"
echo "ok: the batched header parse emits one raw record per conforming declaration (D-3)"

# Agreement with the single-key form over every fixture written above.
for f in hdr-ok.md hdr-body-only.md hdr-body-dup.md hdr-crlf.md hdr-hardbreak.md \
  hdr-after-prose.md hdr-fenced.md hdr-noh1.md hdr-dup-other.md; do
  for key in Status Format-version Execution; do
    single=$(hv "$tmp/$f" "$key") || continue # exit 3 has no single-key value
    # The value is everything after the SECOND tab, computed positionally: an
    # index($0, $3) search would misfire on an empty value (index returns 0) or
    # on one whose bytes also appear in the key.
    batched=$(spec_parse_header_block "$tmp/$f" \
      | awk -v k="$key" '
          {
            p = index($0, "\t")
            q = index(substr($0, p + 1), "\t")
            if (substr($0, 1, p - 1) != "hdr") next
            if (substr($0, p + 1, q - 1) != k) next
            print substr($0, p + q + 1)
            exit
          }')
    [ "$single" = "$batched" ] \
      || fail "batched and single-key forms disagree on $key in $f: single [$single] vs batched [$batched]"
  done
done
echo "ok: the batched and single-key header forms agree on every fixture"

# A duplicated load-bearing key emits ONLY hdrdup — no value to fall open on.
spec_parse_header_block "$tmp/hdr-dup-fv.md" >"$tmp/hb-dup.out" \
  || fail "batched header parse failed on the duplicate-version fixture"
grep -q '^hdrdup	Format-version	2$' "$tmp/hb-dup.out" \
  || fail "a duplicated Format-version: emitted no hdrdup record: $(cat "$tmp/hb-dup.out")"
awk -F'\t' '$1 == "hdr" && $2 == "Format-version" { found = 1 } END { exit !found }' "$tmp/hb-dup.out" \
  && fail "a duplicated Format-version: still emitted a positional-winner value (fail-open)"
grep -q '^hdr	Status	Ready$' "$tmp/hb-dup.out" \
  || fail "the duplicate refusal swallowed the sibling Status: declaration"
echo "ok: a duplicated load-bearing key emits only hdrdup, never a positional winner"

# A duplicated NON-load-bearing key keeps first-match-wins (D-6 scope).
spec_parse_header_block "$tmp/hdr-dup-other.md" >"$tmp/hb-other.out" \
  || fail "batched header parse failed on the duplicate-Execution fixture"
refute_hdrdup=$(awk -F'\t' '$1 == "hdrdup" { print $2 }' "$tmp/hb-other.out")
[ -z "$refute_hdrdup" ] \
  || fail "a duplicated non-load-bearing key emitted hdrdup: $refute_hdrdup (D-6 scopes the rule)"
echo "ok: the batched form scopes the duplicate rule to the load-bearing keys (D-6)"

# Failure modes and the stdin form.
if err=$(spec_parse_header_block "$tmp/hdr-nul.md" 2>&1 >"$tmp/hb-nul.out"); then
  fail "NUL-bearing batched input did not fail closed (REQ-B1.6d)"
fi
case $err in
  *NUL*) ;;
  *) fail "batched NUL failure lacks a clear message: $err" ;;
esac
[ ! -s "$tmp/hb-nul.out" ] || fail "batched NUL failure emitted records"
spec_parse_header_block - <"$tmp/hdr-ok.md" >"$tmp/hb-stdin.out" \
  || fail "batched header parse failed on stdin"
cmp -s "$tmp/hb.golden" "$tmp/hb-stdin.out" \
  || fail "batched stdin stream differs from the file parse"
echo "ok: the batched header parse fails closed on NUL input and reads stdin"

# ---------------------------------------------------------------------------
# Property 7: spec_parse_parked_map — the parked-map/reference-bullet parse
# in the single v2 posture (REQ-B1.4, REQ-C1.1 · D-8, and the meta-spec's
# *Fenced illustration* rule).
#
# Record framing (fixed-position fields, variable-length payload last):
#   ref<TAB><id><TAB><class><TAB><line><TAB><payload>
#   refbad<TAB><raw-token><TAB><class><TAB><line>
# ---------------------------------------------------------------------------
command -v spec_parse_parked_map >/dev/null 2>&1 \
  || fail "spec_parse_parked_map entry point missing after sourcing (REQ-B1.4)"

# 7a. The posture corpus, one fixture exercising every rule at once.
cat >"$tmp/parked.md" <<'EOF'
# Fixture — Tasks

**Format-version:** 2

## Tasks

### Task 1 — A thing

- **Deliverables:** stuff.

## Awaiting input

- **Task 1** Blocked on a human decision.
- **Task 2** Blocked too.

## Deferred

- **Task force assembled.** Plain prose the format allows here.
- A plain bullet with no bold lead at all.
- **Task 3** Deferred with a reason.
- **Task 3** A second bullet naming the same task.

## Out of scope

- **Task abc** A token that violates the task-id grammar.
- **Task 4 ** A near-miss: the trimmed remainder is a valid id.
- **Task 4 5** A near-miss: only digits, dots, and whitespace.
- **Task 5 Unterminated bold lead
- **Task 6** Out of scope for a reason.
EOF
cat >"$tmp/parked.golden" <<'EOF'
ref	1	awaiting-input	13	Blocked on a human decision.
ref	2	awaiting-input	14	Blocked too.
ref	3	deferred	20	Deferred with a reason.
ref	3	deferred	21	A second bullet naming the same task.
refbad	abc	out-of-scope	25
refbad	4 	out-of-scope	26
refbad	4 5	out-of-scope	27
ref	6	out-of-scope	29	Out of scope for a reason.
EOF
spec_parse_parked_map "$tmp/parked.md" >"$tmp/parked.out" \
  || fail "parked-map parse failed on the posture corpus"
cmp -s "$tmp/parked.golden" "$tmp/parked.out" \
  || fail "parked-map stream deviates from the golden posture stream: $(diff "$tmp/parked.golden" "$tmp/parked.out" | head -12)"
echo "ok: the parked-map stream matches the golden posture corpus (REQ-B1.4, REQ-C1.1)"

# Every duplicate reference bullet is emitted (the validator needs both to
# report a task parked twice); de-duplication is the consumer's choice.
[ "$(awk -F'\t' '$1 == "ref" && $2 == "3"' "$tmp/parked.out" | wc -l | tr -d ' ')" = 2 ] \
  || fail "the parked map de-duplicated a task named by two reference bullets"
echo "ok: duplicate reference bullets are both emitted, not de-duplicated"

# 7b. Column-0 fences are illustration (meta-spec *Fenced illustration*):
# neither a fenced section
# heading nor a fenced reference bullet parses as anything.
cat >"$tmp/parked-fence.md" <<'EOF'
# Fixture — Tasks

**Format-version:** 2

## Deferred

- **Task 1** A real park.

## Notes

```
## Awaiting input

- **Task 9** A fenced mock park that must parse as illustration.
```

Prose after the fence.
EOF
spec_parse_parked_map "$tmp/parked-fence.md" >"$tmp/parked-fence.out" \
  || fail "parked-map parse failed on the fence fixture"
printf 'ref\t1\tdeferred\t7\tA real park.\n' >"$tmp/parked-fence.golden"
cmp -s "$tmp/parked-fence.golden" "$tmp/parked-fence.out" \
  || fail "fenced lines leaked into the parked map: $(cat "$tmp/parked-fence.out")"
echo "ok: fenced section headings and reference bullets parse as illustration"

# An INDENTED fence does not toggle illustration mode (only column-0 does).
cat >"$tmp/parked-indented-fence.md" <<'EOF'
# Fixture — Tasks

## Awaiting input

  ```
- **Task 1** Still a real park: the fence above is indented.
EOF
spec_parse_parked_map "$tmp/parked-indented-fence.md" >"$tmp/pif.out" \
  || fail "parked-map parse failed on the indented-fence fixture"
grep -q "^ref	1	awaiting-input" "$tmp/pif.out" \
  || fail "an indented fence toggled illustration mode: $(cat "$tmp/pif.out")"
echo "ok: only column-0 fences toggle illustration mode"

# 7c. CRLF checkout: a payload-section heading and its reference bullet are
# still recognized — the defect that let a live Awaiting-input bullet stop
# blocking derived Done (REQ-C1.3).
{
  printf '# Fixture — Tasks\r\n\r\n'
  printf '## Awaiting input\r\n\r\n'
  printf -- '- **Task 1** Blocked on a human decision.\r\n'
} >"$tmp/parked-crlf.md"
spec_parse_parked_map "$tmp/parked-crlf.md" >"$tmp/parked-crlf.out" \
  || fail "parked-map parse failed on the CRLF fixture"
printf 'ref\t1\tawaiting-input\t5\tBlocked on a human decision.\n' >"$tmp/parked-crlf.golden"
cmp -s "$tmp/parked-crlf.golden" "$tmp/parked-crlf.out" \
  || fail "a CRLF checkout lost the Awaiting-input park: $(cat "$tmp/parked-crlf.out")"
echo "ok: CRLF payload sections and reference bullets are recognized (REQ-C1.3)"

# A payload-section heading with trailing whitespace is still the section.
printf '## Deferred \n\n- **Task 1** Parked.\n' >"$tmp/parked-ws-head.md"
spec_parse_parked_map "$tmp/parked-ws-head.md" >"$tmp/pwh.out" \
  || fail "parked-map parse failed on the trailing-whitespace heading fixture"
grep -q "^ref	1	deferred" "$tmp/pwh.out" \
  || fail "a trailing-whitespace section heading was not recognized: $(cat "$tmp/pwh.out")"
echo "ok: section headings are matched with trailing-whitespace tolerance"

# 7d. Bullets outside the three human-payload sections park nothing.
cat >"$tmp/parked-outside.md" <<'EOF'
# Fixture — Tasks

## Tasks

- **Task 1** Not a payload section.

## Completed

- **Task 2** Not a payload section either.
EOF
spec_parse_parked_map "$tmp/parked-outside.md" >"$tmp/po.out" \
  || fail "parked-map parse failed on the outside-sections fixture"
[ ! -s "$tmp/po.out" ] || fail "a bullet outside the payload sections parked a task: $(cat "$tmp/po.out")"
echo "ok: only the three human-payload sections park tasks"

# 7e. Tabs inside a payload are folded so they cannot split a record.
printf '## Deferred\n\n- **Task 1** payload\twith\ttabs\n' >"$tmp/parked-tab.md"
spec_parse_parked_map "$tmp/parked-tab.md" >"$tmp/pt.out" \
  || fail "parked-map parse failed on the tab-payload fixture"
[ "$(awk -F'\t' 'NR == 1 { print NF }' "$tmp/pt.out")" = 5 ] \
  || fail "payload tabs split the record into extra fields: $(cat "$tmp/pt.out")"
grep -q 'payload with tabs$' "$tmp/pt.out" \
  || fail "payload tabs were not folded to spaces: $(cat "$tmp/pt.out")"
echo "ok: payload tabs are folded, so a record cannot be split (REQ-B1.6b)"

# 7f. End-of-file inside an open column-0 fence is malformed input: an
# unterminated fence would otherwise swallow the rest of the file silently
# (REQ-A1.1's lib half). Fails closed with NO partial stream.
cat >"$tmp/parked-open-fence.md" <<'EOF'
# Fixture — Tasks

## Deferred

- **Task 1** A real park before the fence.

```
## Awaiting input

- **Task 2** Swallowed by the unterminated fence.
EOF
if err=$(spec_parse_parked_map "$tmp/parked-open-fence.md" 2>&1 >"$tmp/pof.out"); then
  fail "end-of-file inside an open fence did not fail closed (REQ-A1.1)"
fi
[ ! -s "$tmp/pof.out" ] \
  || fail "open-fence failure emitted a partial stream: $(cat "$tmp/pof.out")"
case $err in
  *fence*) ;;
  *) fail "open-fence failure lacks a clear message: $err" ;;
esac
echo "ok: end-of-file inside an open fence fails closed with no partial stream (REQ-A1.1)"

# 7g. NUL-bearing input and a missing file fail closed (REQ-B1.6d).
{
  printf '## Deferred\n\n'
  printf -- '- **Task 1** payload \000 truncated\n'
} >"$tmp/parked-nul.md"
if err=$(spec_parse_parked_map "$tmp/parked-nul.md" 2>&1 >"$tmp/pn.out"); then
  fail "NUL-bearing parked-map input did not fail closed (REQ-B1.6d)"
fi
case $err in
  *NUL*) ;;
  *) fail "NUL parked-map failure lacks a clear message: $err" ;;
esac
[ ! -s "$tmp/pn.out" ] || fail "NUL parked-map failure emitted a partial stream"
if err=$(spec_parse_parked_map "$tmp/no-such-file.md" 2>&1 >/dev/null); then
  fail "parked-map parse of a missing file did not fail"
fi
case $err in
  *"missing or unreadable"*) ;;
  *) fail "missing-file parked-map failure lacks a clear message: $err" ;;
esac
echo "ok: the parked map fails closed on NUL input and a missing file"

# 7h. `-` reads the caller's snapshot from stdin.
spec_parse_parked_map - <"$tmp/parked-crlf.md" >"$tmp/ps.out" \
  || fail "stdin parked-map parse failed"
cmp -s "$tmp/parked-crlf.golden" "$tmp/ps.out" \
  || fail "stdin parked-map stream differs from the file parse: $(cat "$tmp/ps.out")"
echo "ok: the parked map reads a caller snapshot from stdin"

# 7i. The lib emits RAW bytes: sanitization is the caller's output-site job
# (REQ-B1.6c — anchor stability forbids lib-side mutation).
printf '## Deferred\n\n- **Task 1\033x** hostile token\n' >"$tmp/parked-esc.md"
spec_parse_parked_map "$tmp/parked-esc.md" >"$tmp/pe.out" \
  || fail "parked-map parse failed on the hostile-token fixture"
LC_ALL=C grep -q "$(printf '\033')" "$tmp/pe.out" \
  || fail "the lib mutated the emitted bytes (REQ-B1.6c pins raw emission)"
grep -q '^refbad	' "$tmp/pe.out" \
  || fail "a hostile token was not classified as a rejected reference: $(cat "$tmp/pe.out")"
echo "ok: the lib emits raw bytes and classifies a hostile token as rejected (REQ-B1.6c)"

# 7j. A task's own Awaiting input entry as the only change between two files.
entry_file() { printf '# T\n\n## Tasks\n\n### Task 1 — a\n\n## Awaiting input\n\n%b\n\n## Deferred\n\n(none yet)\n' "$1"; }
entry_change() {
  entry_file "$1" >"$tmp/entry-old.md"
  entry_file "$2" >"$tmp/entry-new.md"
  spec_parse_entry_change "$tmp/entry-old.md" "$tmp/entry-new.md" "${3:-1}" 2>/dev/null
}
got=$(entry_change '(none yet)' '- **Task 1** — why\n  and\tmore') || fail "a new entry is not seen as the only change"
[ "$got" = "why and more" ] || fail "a new entry's text reads '$got'"
got=$(entry_change '- **Task 2** x' '- **Task 1**\n\n- **Task 2** x') || fail "an entry above another is not the only change"
[ "$got" = "no reason given" ] || fail "an entry without text reads '$got'"
got=$(entry_change '(none yet)\r' '- **Task 1** crlf\r') || fail "an entry with a CRLF ending is not seen"
[ "$got" = crlf ] || fail "a CRLF entry's text reads '$got'"
# A long entry is read in one pass and cut where it is shown; a change past the
# cut is still a change. The limit is processor time, which load does not use up.
long=$(awk 'BEGIN { for (i = 1; i <= 20000; i++) printf "\\n  line %d of a long entry", i }')
# shellcheck disable=SC3045 # bash and dash both have ulimit -t
got=$(ulimit -t 10 && entry_change '(none yet)' "- **Task 1** — why$long") || fail "a long entry is not read"
case $got in 'why line 1 of a long entry line 2 '*' ...') ;; *) fail "a long entry's text reads '$got'" ;; esac
[ "${#got}" -le 504 ] || fail "a long entry is shown whole (${#got} bytes)"
words=$(awk 'BEGIN { for (i = 1; i <= 100; i++) printf " worded" }')
got=$(entry_change '(none yet)' "- **Task 1** —$words") || fail "an entry of many words is not read"
case $got in *' worded ...') ;; *) fail "a long entry is cut inside a word: '$got'" ;; esac
entry_change "- **Task 1** x$long" "- **Task 1** x$long\\n  more" >"$tmp/long.out" || fail "a change past the cut is not seen"
got=$(entry_change '(none yet)' '- **Task 1** —\n  - first\n   - second') || fail "an entry that starts on its second line is not seen"
[ "$got" = "- first - second" ] || fail "an entry that starts on its second line reads '$got'"
got=$(entry_change '(none yet)' '- **Task 1** — why\n\n  and more') || fail "an entry of two paragraphs is not read"
[ "$got" = "why and more" ] || fail "an entry of two paragraphs reads '$got'"
got=$(entry_change '(none yet)' '- **Task 1.10** — why' 1.10) || fail "the entry of task 1.10 is not read"
[ "$got" = why ] || fail "the entry of task 1.10 reads '$got'"
for lead in '— ' '– ' '- ' ': ' ':'; do
  got=$(entry_change '(none yet)' "- **Task 1** ${lead}why - so \t") || fail "an entry after '$lead' is not read"
  [ "$got" = "why - so" ] || fail "an entry after '$lead' reads '$got'"
done
# The cut starts past 500 bytes.
words=$(awk 'BEGIN { for (i = 1; i <= 100; i++) printf " four" }')
got=$(entry_change '(none yet)' "- **Task 1** —$words x") || fail "an entry of 501 bytes is not read"
[ "$got" = "${words# } ..." ] || fail "an entry of 501 bytes reads '$got'"
got=$(entry_change '(none yet)' "- **Task 1** — x${words# }") || fail "an entry of 500 bytes is not read"
[ "$got" = "x${words# }" ] || fail "an entry of 500 bytes reads '$got'"
word=$(awk 'BEGIN { for (i = 1; i <= 100; i++) printf "xfour" }')
got=$(entry_change '(none yet)' "- **Task 1** — ${word}y") || fail "an entry of one long word is not read"
[ "$got" = "$word ..." ] || fail "an entry of one long word reads '$got'"
# Every line of both files ends in CR LF.
entry_file '(none yet)' | awk '{ printf "%s\r\n", $0 }' >"$tmp/entry-old.md"
entry_file '- **Task 1** — why\n  and more' | awk '{ printf "%s\r\n", $0 }' >"$tmp/entry-new.md"
got=$(spec_parse_entry_change "$tmp/entry-old.md" "$tmp/entry-new.md" 1) || fail "an entry in a CRLF file is not read"
[ "$got" = "why and more" ] || fail "an entry in a CRLF file reads '$got'"
rc=0
spec_parse_entry_change "$tmp/entry-old.md" "$tmp/entry-new.md" 2>"$tmp/usage.err" || rc=$?
[ "$rc" -eq 2 ] || fail "a missing task id exits $rc, expected 2"
grep -q 'usage: spec_parse_entry_change' "$tmp/usage.err" || fail "a missing task id prints no usage"
# A version 1 block under the section: what ends a line of it is not nothing.
block='### Task 3 — c\n\n- **Dependencies:** 1,\n  2'
got=$(entry_change "$block" "- **Task 1** — why\\n\\n$block") || fail "an entry above a task's block is not the only change"
[ "$got" = why ] || fail "an entry above a task's block reads '$got'"
for between in '\n' '(none yet)\n'; do
  if got=$(entry_change "$block" "- **Task 1** — why\\n\\n### Task 3 — c\\n\\n- **Dependencies:** 1,\\n$between  2"); then
    fail "'$between' inside a task's block goes unseen: '$got'"
  fi
done
# An entry in or below the block may end a field of it, so it is a change.
if got=$(entry_change "$block" "$block\\n\\n- **Task 1** — why"); then fail "an entry below a task's block goes unseen: '$got'"; fi
field='### Task 3 — c\n\n- **Dependencies:** 1,\n'
if got=$(entry_change "${field}2" "$field- **Task 1** — why\\n2"); then fail "an entry inside a task's field goes unseen: '$got'"; fi
# One that stands below the block already makes any other the second.
below="$block\\n\\n- **Task 1** — below"
if got=$(entry_change "$below" "- **Task 1** — why\\n\\n$below"); then fail "an entry beside one below a task's block reads as the only one: '$got'"; fi
if got=$(entry_change "- **Task 1** — why\\n\\n$below" "$below"); then fail "taking away an entry beside one below a task's block reads as an entry: '$got'"; fi
below="$block\\n\\n- **Task 10** — below"
got=$(entry_change "$below" "- **Task 1** — why\\n\\n$below") || fail "the entry of task 10 below a task's block counts as task 1's"
[ "$got" = why ] || fail "an entry beside task 10's reads '$got'"
rows=0
while IFS='|' read -r old new why; do
  rows=$((rows + 1))
  if got=$(entry_change "$old" "$new"); then fail "$why reads as only the task's entry: '$got'"; fi
done <<'EOF'
- **Task 1** x|- **Task 1** x|no change
- **Task 1** x|(none yet)|an entry taken away
(none yet)|- **Task 1** x\nloose text|text outside a bullet
(none yet)|- **Task 1** x\n- **Task 1** y|a second entry
(none yet)|- **Task 1.1** x|another task's entry
(none yet)|- **Task 1** x\n\n```\nexample\n```|a fenced example beside it
- **Task 2** y|- **Task 2** y\n  - **Task 1** x|an entry inside another's
- **Task 1** x\n- **Task 2** y\n  one|- **Task 1** z\n- **Task 2** y\n  two|a change to another's entry below it
(none yet)|- **Task 1** x\n\n```|a fence left open
- **Task 1** x\n```\nexample\n```\n  one|- **Task 1** x\n```\nexample\n```\n  two|a line below a fenced example
EOF
[ "$rows" -eq 10 ] || fail "$rows of 10 entry rows ran"
if got=$(entry_change '(none yet)' '- **Task 1.10** — why' 1.1); then fail "the entry of task 1.10 reads as task 1.1's: '$got'"; fi
# Outside the entry only its own screen refuses each of the next two: a fence
# left open in both files, and a NUL under an awk that ends the line there.
if got=$(entry_change '(none yet)\n\n## Notes\n\n```\nopen' '- **Task 1** x\n\n## Notes\n\n```\nopen'); then
  fail "a fence left open in both files is accepted: '$got'"
fi
entry_file '(none yet)' >"$tmp/entry-old.md"
entry_file '- **Task 1** x' | sed 's/^## Deferred/## Def@erred/' | tr '@' '\000' >"$tmp/entry-nul.md"
[ "$(tr -d '\000' <"$tmp/entry-nul.md" | wc -c)" -lt "$(wc -c <"$tmp/entry-nul.md")" ] || fail "fixture: the file holds no NUL"
if spec_parse_entry_change "$tmp/entry-old.md" "$tmp/entry-nul.md" 1 >/dev/null 2>&1; then fail "a NUL-bearing file is accepted"; fi
if spec_parse_entry_change "$tmp/entry-old.md" "$tmp/no-such-file.md" 1 >/dev/null 2>&1; then fail "a missing file is accepted"; fi
echo "ok: only a new or reworded entry of the task itself reads as the one change"

# ---------------------------------------------------------------------------
# Property 8: the canonical extraction is fence-aware (format-grammar Task 6;
# REQ-C1.2 · D-5, and doctrine/spec-format.md *Fenced illustration*). A fenced
# column-0 task heading or definition bullet is example text: it contributes
# nothing to the stream, so it cannot conjure a phantom task record or slip a
# line into a real one. End of file inside an open fence is malformed input
# and fails closed, the parked map's posture.
# ---------------------------------------------------------------------------

# 8a. A fenced mock task block is illustration: no phantom record.
{
  printf '# Fixture — Tasks\n\n## Tasks\n\n'
  printf '### Task 1 — Real\n\n'
  printf -- '- **Deliverables:** A widget.\n'
  printf -- '- **Done when:** It exists.\n'
  printf -- '- **Dependencies:** none\n'
  printf -- '- **Citations:** D-1\n'
  printf -- '- **Estimated effort:** half day\n\n'
  printf '## Notes\n\nThe block format:\n\n'
  printf '```markdown\n'
  printf '### Task 9 — A mock block that must parse as illustration\n\n'
  printf -- '- **Deliverables:** Nothing real.\n'
  printf -- '- **Done when:** Never.\n'
  printf -- '- **Dependencies:** none\n'
  printf -- '- **Citations:** D-9\n'
  printf -- '- **Estimated effort:** 1 day\n'
  printf '```\n'
} >"$tmp/fence-mock.md"
spec_parse_extract_tasks "$tmp/fence-mock.md" >"$tmp/fm.out" \
  || fail "the extraction refused a bundle carrying a fenced mock task block"
grep -q '^### Task 1 — Real$' "$tmp/fm.out" \
  || fail "the real task block vanished from the extraction: $(cat "$tmp/fm.out")"
if grep -q 'Task 9' "$tmp/fm.out"; then
  fail "a fenced mock task heading produced a phantom record (REQ-C1.2): $(cat "$tmp/fm.out")"
fi
echo "ok: a fenced mock task block contributes nothing to the extraction (REQ-C1.2)"

# 8b. A fence INSIDE a real block: the fenced definition bullet is illustration,
# the real ones survive, and the fence does not truncate the block.
{
  printf '# Fixture — Tasks\n\n## Tasks\n\n'
  printf '### Task 1 — Real\n\n'
  printf -- '- **Deliverables:** A widget.\n\n'
  printf 'The field looks like this:\n\n'
  printf '```markdown\n'
  printf -- '- **Done when:** A fenced example that must not be kept.\n'
  printf '```\n\n'
  printf -- '- **Done when:** It exists.\n'
  printf -- '- **Dependencies:** none\n'
  printf -- '- **Citations:** D-1\n'
  printf -- '- **Estimated effort:** half day\n'
} >"$tmp/fence-inner.md"
spec_parse_extract_tasks "$tmp/fence-inner.md" >"$tmp/fi.out" \
  || fail "the extraction refused a block carrying an inner fence"
if grep -q 'A fenced example that must not be kept' "$tmp/fi.out"; then
  fail "a fenced definition bullet reached the extraction stream (REQ-C1.2): $(cat "$tmp/fi.out")"
fi
grep -q '^- \*\*Done when:\*\* It exists\.$' "$tmp/fi.out" \
  || fail "the real Done when bullet was lost past an inner fence: $(cat "$tmp/fi.out")"
grep -q '^- \*\*Estimated effort:\*\* half day$' "$tmp/fi.out" \
  || fail "the block was truncated at an inner fence: $(cat "$tmp/fi.out")"
echo "ok: an inner fence hides only the fenced lines, never the block's real fields"

# 8c. An indented fence is ordinary content, not a toggle: the doctrine pins the
# marker to column 0 precisely so a fence can be SHOWN without opening one.
{
  printf '# Fixture — Tasks\n\n## Tasks\n\n'
  printf '### Task 1 — Real\n\n'
  printf -- '- **Deliverables:** A widget.\n'
  printf '    ```\n'
  printf -- '- **Done when:** It exists.\n'
  printf -- '- **Dependencies:** none\n'
  printf -- '- **Citations:** D-1\n'
  printf -- '- **Estimated effort:** half day\n'
} >"$tmp/fence-indented.md"
spec_parse_extract_tasks "$tmp/fence-indented.md" >"$tmp/fx.out" \
  || fail "an indented fence was treated as an unterminated column-0 fence"
grep -q '^- \*\*Estimated effort:\*\* half day$' "$tmp/fx.out" \
  || fail "an indented fence swallowed the rest of the block: $(cat "$tmp/fx.out")"
echo "ok: an indented fence is ordinary content, never a toggle"

# 8d. End of file inside an open fence fails closed, with no partial stream.
{
  printf '# Fixture — Tasks\n\n## Tasks\n\n'
  printf '### Task 1 — Real\n\n'
  printf -- '- **Deliverables:** A widget.\n'
  printf -- '- **Done when:** It exists.\n'
  printf -- '- **Dependencies:** none\n'
  printf -- '- **Citations:** D-1\n'
  printf -- '- **Estimated effort:** half day\n\n'
  printf '```\n'
  printf 'an unterminated fence\n'
} >"$tmp/fence-open.md"
rc=0
spec_parse_extract_tasks "$tmp/fence-open.md" >"$tmp/fo.out" 2>"$tmp/fo.err" || rc=$?
[ "$rc" -eq 3 ] \
  || fail "end of file inside an open fence returned $rc, expected 3 (fail closed)"
[ ! -s "$tmp/fo.out" ] \
  || fail "the fail-closed extraction emitted a partial stream: $(cat "$tmp/fo.out")"
case $(cat "$tmp/fo.err") in
  *"open column-0 code fence"*) ;;
  *) fail "the open-fence refusal lacks a clear message: $(cat "$tmp/fo.err")" ;;
esac
echo "ok: end of file inside an open fence fails closed with no partial stream"

# ---------------------------------------------------------------------------
# Property 9: spec_parse_fence_balance is the shared fence-imbalance probe the
# validator's REQ-D1.11 flag reads. It reports the line the unclosed fence
# opened on, so the finding can point at it.
# ---------------------------------------------------------------------------
command -v spec_parse_fence_balance >/dev/null 2>&1 \
  || fail "spec_parse_fence_balance entry point missing after sourcing (REQ-D1.11)"

spec_parse_fence_balance "$tmp/fence-mock.md" >"$tmp/fb.out" \
  || fail "a balanced-fence file was reported unbalanced"
[ ! -s "$tmp/fb.out" ] || fail "a balanced file printed output: $(cat "$tmp/fb.out")"

rc=0
spec_parse_fence_balance "$tmp/fence-open.md" >"$tmp/fb2.out" || rc=$?
[ "$rc" -eq 3 ] || fail "an unclosed fence returned $rc, expected 3"
[ "$(cat "$tmp/fb2.out")" = "13" ] \
  || fail "the unclosed fence's opening line was misreported: $(cat "$tmp/fb2.out")"

spec_parse_fence_balance "$tmp/fence-indented.md" >/dev/null \
  || fail "an indented fence was counted as an unbalanced column-0 fence"

rc=0
spec_parse_fence_balance "$tmp/no-such-file.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ] || fail "a missing file returned $rc, expected 1"

spec_parse_fence_balance - <"$tmp/fence-mock.md" >/dev/null \
  || fail "the stdin form rejected a balanced file"
echo "ok: spec_parse_fence_balance reports imbalance, the opening line, and reads stdin (REQ-D1.11)"

# ---------------------------------------------------------------------------
# Property 10: spec_parse_header_status_line — the header-block `**Status:**`
# line locator the content anchor's exclusion is computed from
# (anchor-integrity REQ-A1.1, REQ-A1.2 · D-2).
# ---------------------------------------------------------------------------
command -v spec_parse_header_status_line >/dev/null 2>&1 \
  || fail "spec_parse_header_status_line entry point missing after sourcing (REQ-A1.1)"

hsl() { spec_parse_header_status_line "$@"; }

# 10a. The canonical block: the declaration's own 1-based line number, and it
# agrees with what the value parse read on the same fixture.
got=$(hsl "$tmp/hdr-ok.md") || fail "status-line locator failed on the canonical block"
[ "$got" = 3 ] || fail "status line located at '$got', want '3'"
[ "$(hv "$tmp/hdr-ok.md" Status)" = "$(sed -n '3s/^\*\*Status:\*\* //p' "$tmp/hdr-ok.md")" ] \
  || fail "the located line is not the line the value parse read (the two forms disagree)"
echo "ok: the status-line locator returns the header declaration's line number (REQ-A1.1)"

# 10b. The bound is the header block, exactly as the value parse scopes it: a
# body-prose or fenced `**Status:**` is never located, so the anchor leaves it
# as ordinary content (REQ-A1.2).
cat >"$tmp/hsl-bounded.md" <<'EOF'
# Fixture — Requirements

**Format-version:** 1

## Body

**Status:** Done

```markdown
**Status:** Retired
```
EOF
got=$(hsl "$tmp/hsl-bounded.md") || fail "status-line locator failed on the bounded fixture"
[ "$got" = 0 ] \
  || fail "a body-prose or fenced **Status:** line was located as the header declaration (got '$got'; REQ-A1.2)"
echo "ok: only the header-block declaration is located; body and fenced ones are not (REQ-A1.2)"

# 10c. Malformed blocks fail closed with nothing on stdout. The exit codes are
# distinct so a consumer can tell a duplicate from an absent block, and neither
# can be mistaken for the benign `0`.
hsl_closed() { # <label> <fixture> <expected-exit> <stderr-substring>
  if hc_out=$(hsl "$2" 2>"$tmp/hsl.err"); then
    fail "$1: locator exited 0 (printed '$hc_out') where it must fail closed"
  else
    hc_rc=$?
  fi
  [ "$hc_rc" = "$3" ] || fail "$1: locator exited $hc_rc, want $3"
  [ -z "$hc_out" ] || fail "$1: locator printed '$hc_out' on a fail-closed path"
  grep -qF "$4" "$tmp/hsl.err" || fail "$1: stderr lacks '$4': $(cat "$tmp/hsl.err")"
}

printf '**Status:** Ready\n**Status:** Active\n\n## Body\n\nProse.\n' >"$tmp/hsl-dup.md"
hsl_closed "duplicate in-header Status" "$tmp/hsl-dup.md" 3 "Status: declarations"

printf '# Fixture\n\n**Status:** Ready\n**Format-version:** 1\n' >"$tmp/hsl-nobody.md"
hsl_closed "block running to end of file" "$tmp/hsl-nobody.md" 4 "no body content"

printf 'Prose first.\n\n**Status:** Ready\n\nMore prose.\n' >"$tmp/hsl-nohead.md"
hsl_closed "no leading header block" "$tmp/hsl-nohead.md" 4 "no leading header block"

: >"$tmp/hsl-empty.md"
hsl_closed "empty file" "$tmp/hsl-empty.md" 4 "no leading header block"
echo "ok: malformed, unterminated, and duplicate-Status blocks fail closed with distinct codes (REQ-A1.2)"

# 10d. Usage and read failures keep the header family's postures, and the stdin
# form parses a caller snapshot.
if hsl "$tmp/hdr-ok.md" extra >/dev/null 2>&1; then
  fail "the locator accepted two arguments"
fi
hsl "$tmp/nonexistent-locator.md" >/dev/null 2>&1 \
  && fail "the locator succeeded on a missing file"
got=$(hsl - <"$tmp/hdr-ok.md") || fail "stdin status-line locator failed"
[ "$got" = 3 ] || fail "stdin locator returned '$got', want '3'"
echo "ok: the status-line locator fails closed on usage and read errors, and reads stdin"

# ---------------------------------------------------------------------------
# Property 11: the line-80 grammar families (format-grammar Task 8; REQ-B1.5 ·
# D-4). REQ bullets, D-ID headings, task headings, the five task definition
# fields, and the `Dependencies:` / `Citations:` token extractions ship as awk
# SOURCE the consumers prepend, the $spec_parse_awk_fence precedent: the
# validator, the selector, and the bundle reader each drive their own awk
# program, so a filter process would cost them the line numbers their findings
# cite and the single exit status REQ-B1.6f asks for.
#
# The token extractions are the one place the three consumers had genuinely
# diverged, so the cases below pin the UNIFIED behavior against the real forms
# in-repo bundles use — bare ids, prose ids, semicolon lists, a parenthetical
# cross-spec carry clause, and sentence-final periods.
# ---------------------------------------------------------------------------
[ -n "${spec_parse_awk_grammar:-}" ] \
  || fail "\$spec_parse_awk_grammar missing after sourcing (the line-80 families, REQ-B1.5)"

# gval <awk-expression> <line> — evaluate one grammar function against one
# line, which the expression names `L`. Binding the line to a variable rather
# than letting the call sites write `$0` keeps every assertion below free of
# shell-looking `$` tokens.
# shellcheck disable=SC2016 # awk source, not a shell expansion
gval() {
  printf '%s\n' "$2" | LC_ALL=C awk "$spec_parse_awk_grammar"'{ L = $0; print '"$1"' }'
}

eq() { # <label> <want> <got>
  [ "$3" = "$2" ] || fail "$1: got '$3', want '$2'"
}

# 11a. Requirement bullets: the bolded id lead at column 0, and nothing else.
eq "REQ bullet id" "REQ-B1.5" \
  "$(gval 'spec_parse_req_bullet_id(L)' '- **REQ-B1.5** The line-80 surfaces SHALL migrate.')"
eq "REQ bullet with a longer id suffix" "" \
  "$(gval 'spec_parse_req_bullet_id(L)' '- **REQ-B1.5b** Not the id grammar.')"
eq "prose bullet in a REQ group" "" \
  "$(gval 'spec_parse_req_bullet_id(L)' '- A prose bullet with no id.')"
eq "indented REQ bullet" "" \
  "$(gval 'spec_parse_req_bullet_id(L)' '  - **REQ-B1.5** Indented, so not a definition.')"
eq "REQ id token" "REQ-A1.1" \
  "$(gval 'spec_parse_req_token(L)' '### REQ-A1.1 — Fence grammar [design-level + test]')"
eq "every REQ id token on the line" " REQ-A1.1 REQ-B2.3 " \
  "$(gval 'spec_parse_req_tokens(L)' '### REQ-A1.1 and REQ-B2.3 — a shared entry')"
eq "no REQ id token" "" "$(gval 'spec_parse_req_token(L)' '### Some other heading')"
echo "ok: the requirement-bullet and REQ-id token grammars parse as the consumers need them"

# 11b. Decision headings: the conforming `### D-<n>:` form carries the id, and a
# `### D-` line that misses the shape is an ATTEMPT — the distinction the
# validator's malformed-heading finding rests on.
eq "D heading id" "D-4" "$(gval 'spec_parse_dec_id(L)' '### D-4: Lib reach  (H)')"
eq "D heading title" "Lib reach  (H)" \
  "$(gval 'spec_parse_dec_title(L)' '### D-4: Lib reach  (H)   ')"
eq "D heading without the colon" "" "$(gval 'spec_parse_dec_id(L)' '### D-4 Lib reach')"
eq "D heading without the colon is an attempt" "1" \
  "$(gval 'spec_parse_dec_attempt(L)' '### D-4 Lib reach')"
eq "non-numeric D heading is an attempt" "1" \
  "$(gval 'spec_parse_dec_attempt(L)' '### D-four: Lib reach')"
eq "ordinary H3 is no attempt" "0" \
  "$(gval 'spec_parse_dec_attempt(L)' '### Design notes')"
echo "ok: the decision-heading grammar separates a conforming id from a malformed attempt"

# 11c. Task headings: the id is the third whitespace field, grammar-validated
# before it is a record, and the title is what follows it past the em dash.
eq "task heading id" "8" "$(gval 'spec_parse_task_id(L)' '### Task 8 — Line-80 grammar migration')"
eq "dotted task heading id" "2.5" "$(gval 'spec_parse_task_id(L)' '### Task 2.5 — A split task')"
eq "non-numeric task heading id" "" "$(gval 'spec_parse_task_id(L)' '### Task A — Not an id')"
eq "task heading with no id at all" "" "$(gval 'spec_parse_task_id(L)' '### Task')"
eq "task heading is recognized" "1" \
  "$(gval 'spec_parse_is_task_heading(L)' '### Task A — Not an id')"
eq "task title" "Line-80 grammar migration" \
  "$(gval 'spec_parse_task_title(L)' '### Task 8 — Line-80 grammar migration')"
# The canonical form is its own gate over headings that already yield an id:
# em dash between single spaces, then a title.
eq "canonical heading" "1" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8 — Line-80 grammar migration')"
eq "canonical dotted heading" "1" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 2.5 — A split task')"
eq "hyphen separator is not canonical" "0" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8 - Line-80 grammar migration')"
eq "en dash separator is not canonical" "0" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8 – Line-80 grammar migration')"
eq "missing title is not canonical" "0" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8 —')"
eq "missing separator is not canonical" "0" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8 Line-80 grammar migration')"
eq "colon form is not canonical" "0" \
  "$(gval 'spec_parse_is_canonical_task_heading(L)' '### Task 8: Line-80 grammar migration')"
echo "ok: the task-heading grammar validates the id before it becomes a record"

# 11d. The five definition fields, and the payload after the bolded lead. A
# state-annotation bullet is not a definition field.
eq "Deliverables field" "deliverables" \
  "$(gval 'spec_parse_task_field(L)' '- **Deliverables:** A widget.')"
eq "Done when field" "donewhen" \
  "$(gval 'spec_parse_task_field(L)' '- **Done when:** It exists.')"
eq "Dependencies field" "dependencies" \
  "$(gval 'spec_parse_task_field(L)' '- **Dependencies:** 2, 5')"
eq "Citations field" "citations" \
  "$(gval 'spec_parse_task_field(L)' '- **Citations:** D-4')"
eq "Estimated effort field" "effort" \
  "$(gval 'spec_parse_task_field(L)' '- **Estimated effort:** 3 days')"
eq "state annotation is no definition field" "" \
  "$(gval 'spec_parse_task_field(L)' '- **Last activity:** 2026-08-25')"
eq "field payload" " It exists." \
  "$(gval 'spec_parse_task_field_value(L)' '- **Done when:** It exists.')"
echo "ok: the definition-field grammar names the five fields and yields their payload"

# 11e. Dependency tokens — the unified extraction, over the forms in-repo
# bundles actually use.
dep() { gval 'spec_parse_dep_ids(L)' "$1"; }
eq "bare id list" " 2 5 " "$(dep '- **Dependencies:** 2, 5')"
eq "no dependencies" " " "$(dep '- **Dependencies:** none')"
eq "prose ids" " 1 2 " "$(dep '- **Dependencies:** Task 1, Task 2')"
eq "sentence-final period" " 2 4 6 " "$(dep '- **Dependencies:** Task 2, Task 4, Task 6.')"
eq "semicolon separator" " 1 6 " "$(dep '- **Dependencies:** Task 1; Task 6')"
eq "parenthetical carry clause dropped" " 1 6 " \
  "$(dep '- **Dependencies:** Task 1; Task 6 (REQ-A1.8 / D-9 — the producer is elsewhere)')"
eq "cross-spec clause dropped" " 5 " \
  "$(dep '- **Dependencies:** Task 5; plus cross-spec (hard): orchestration-concurrency')"
eq "prose run of ids" " 7 8 12 9 10 11 " \
  "$(dep '- **Dependencies:** 7, 8, 12 to start; its criteria additionally exercise 9, 10, 11 as')"
# The unified extraction tokenizes and grammar-validates rather than scraping
# digits out of whatever is left, so an unqualified identifier outside a
# parenthetical contributes no phantom edge.
eq "a bare identifier is not digit-scraped" " 5 " "$(dep '- **Dependencies:** 5; plus D-9')"
echo "ok: the dependency extraction yields the same ids the three consumers each derived (REQ-B1.5)"

# 11f. Citation tokens: D-ids and REQ-ids, in line order, with the owner's own
# id skipped so an inline `*(Cites: …)*` on a requirement bullet never
# self-cites.
eq "task citation line" " D-4 REQ-B1.5 REQ-B1.6 " \
  "$(gval 'spec_parse_cite_ids(L, "")' '- **Citations:** D-4 · REQ-B1.5, REQ-B1.6')"
eq "owner id skipped" " D-1 REQ-A1.3 " \
  "$(gval 'spec_parse_cite_ids(L, "REQ-A1.2")' '- **REQ-A1.2** Text. *(Cites: D-1, REQ-A1.2, REQ-A1.3.)*')"
eq "no citation tokens" " " \
  "$(gval 'spec_parse_cite_ids(L, "")' '- **Citations:** none recorded')"
echo "ok: the citation extraction yields the D-id and REQ-id edges, owner excluded (REQ-B1.5)"

# 11g. The grammar source composes with the fence lexer: prepending both keeps
# the fence rules first, so a fenced line reaches no grammar rule at all.
{
  printf '# Fixture\n\n## Tasks\n\n'
  printf '### Task 1 — Real\n'
  printf -- '- **Dependencies:** 2\n\n'
  printf '```markdown\n'
  printf '### Task 9 — Illustration\n'
  printf -- '- **Dependencies:** 7\n'
  printf '```\n'
} >"$tmp/g-fence.md"
# shellcheck disable=SC2016 # awk source, not a shell expansion
got=$(LC_ALL=C awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  spec_parse_is_task_heading($0) { printf "T%s ", spec_parse_task_id($0) }
  spec_parse_task_field($0) == "dependencies" { printf "D%s", spec_parse_dep_ids($0) }
' <"$tmp/g-fence.md")
eq "fenced line-80 content" "T1 D 2 " "$got"
echo "ok: the line-80 grammar composes with the fence lexer, fence rules first (REQ-C1.2)"

# ---------------------------------------------------------------------------
# 12. The brief's most recent anchor entry, plain and with --record.
# ---------------------------------------------------------------------------
h1=1111111111111111111111111111111111111111
h2=2222222222222222222222222222222222222222
# shellcheck disable=SC2016 # literal backticks: the record format
{
  printf 'Class: meaning\nLens-pass: §8\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\n' "$h1"
  printf 'Class: expression-only\nAnchor: `%s` (`spec-anchor.sh specs/x`)\n' "$h2"
} >"$tmp/b-two.md"
eq "plain mode: hash and command only" "$h2	spec-anchor.sh specs/x" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-two.md")"
eq "record mode: the newest entry's own class, no inherited lens" \
  "$h2	spec-anchor.sh specs/x	expression-only	" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-two.md" --record)"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nLens-pass: §9\tfold\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-tab.md"
eq "record mode folds a tab in a label value" \
  "$h1	scripts/spec-anchor.sh specs/x	meaning	§9 fold" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-tab.md" --record)"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x\texpression-only`\n' "$h1" >"$tmp/b-cmdtab.md"
eq "record mode folds a tab in the command so it cannot shift the labels" \
  "$h1	scripts/spec-anchor.sh specs/x expression-only	meaning	" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-cmdtab.md" --record)"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\n```\nClass: expression-only\nLens-pass: example\n```\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-fence.md"
eq "record mode ignores labels inside a fence" \
  "$h1	scripts/spec-anchor.sh specs/x	meaning	" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-fence.md" --record)"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nClass: expression-only\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-dup.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-dup.md" --record >/dev/null 2>&1 || rc=$?
eq "record mode refuses two Class lines in one entry" 2 "$rc"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-dup.md" >/dev/null 2>&1 || rc=$?
eq "plain mode does not read labels at all" 0 "$rc"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nLens-pass: a\nLens-pass: b\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-duplens.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-duplens.md" --record >/dev/null 2>&1 || rc=$?
eq "record mode refuses two Lens-pass lines in one entry" 2 "$rc"

# shellcheck disable=SC2016 # literal backticks: the record format
{
  printf 'Class: meaning\nClass: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\n' "$h1"
  printf 'Class: expression-only\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h2"
} >"$tmp/b-olddup.md"
eq "an older entry's duplicate never taints a clean newest entry" \
  "$h2	scripts/spec-anchor.sh specs/x	expression-only	" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-olddup.md" --record)"

# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\n```\nunclosed\n' "$h1" >"$tmp/b-open.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-open.md" --record >/dev/null 2>&1 || rc=$?
eq "record mode refuses a brief ending inside an open fence" 2 "$rc"

printf 'No anchor here.\n' >"$tmp/b-none.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-none.md" >/dev/null 2>&1 || rc=$?
eq "no entry at all" 1 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
{
  printf 'Anchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\n' "$h1"
  printf 'Anchor: `%s` — computed as\n' "$h2"
} >"$tmp/b-half.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-half.md" >/dev/null 2>&1 || rc=$?
eq "a half-written newest entry never falls back to the older one" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Anchor: `%s` — computed as\n' "$h1" >"$tmp/b-lonehalf.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-lonehalf.md" >/dev/null 2>&1 || rc=$?
eq "a lone half-written entry is unparseable, not absent" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class:\nClass: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-emptydup.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-emptydup.md" --record >/dev/null 2>&1 || rc=$?
eq "an empty first Class line still counts toward a duplicate" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\000\n' "$h1" >"$tmp/b-nul.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-nul.md" >/dev/null 2>&1 || rc=$?
eq "a NUL-bearing brief is refused" 1 "$rc"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-two.md" --bogus >/dev/null 2>&1 || rc=$?
eq "an unknown flag is a usage refusal" 2 "$rc"

# A prose paragraph that opens with the word `Class:` is not the record's
# field: spec-format's record is the block of lines ending at the Anchor line,
# and its Class field names a grammar value. The prose is kept verbatim from a
# real kickoff brief's amendment entry, which the gate used to refuse.
prose='Class: the operator classified the delta "Changes what'"'"'s built
(Recommended)" (meaning-class).'
# shellcheck disable=SC2016 # literal backticks: the record format
{
  printf 'The gate now sits behind the hold.\n\n%s\n\n' "$prose"
  printf 'Lens pass (delta-scoped): one agent per lens.\n\n'
  printf 'Signed off by the operator.\n\n'
  printf 'Class: meaning\nLens-pass: this entry\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1"
} >"$tmp/b-prose.md"
eq "a prose paragraph opening with Class: leaves the field's class standing" \
  "$h1	scripts/spec-anchor.sh specs/x	meaning	this entry" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-prose.md" --record)"
# shellcheck disable=SC2016 # literal backticks: the record format
printf '%s\n\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$prose" "$h1" >"$tmp/b-proseonly.md"
eq "a prose Class: paragraph alone reads as no class" \
  "$h1	scripts/spec-anchor.sh specs/x		" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-proseonly.md" --record)"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\n\nClass: expression-only\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-dupsep.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-dupsep.md" --record >/dev/null 2>&1 || rc=$?
eq "two grammar-valued Class lines refuse even a blank line apart" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meanin\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-malformed.md"
eq "a malformed Class field in the record block is still read as the class" \
  "$h1	scripts/spec-anchor.sh specs/x	meanin	" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-malformed.md" --record)"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meaning\n\nClass: meanin\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-malformeddup.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-malformeddup.md" --record >/dev/null 2>&1 || rc=$?
eq "a malformed Class field in the record block still counts toward a duplicate" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Class: meanin\nClass: expression-onl\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-malformedpair.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-malformedpair.md" --record >/dev/null 2>&1 || rc=$?
eq "two malformed Class fields in the record block refuse" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf '%s\nClass: meaning\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$prose" "$h1" >"$tmp/b-proseblock.md"
rc=0
spec_parse_latest_anchor_entry "$tmp/b-proseblock.md" --record >/dev/null 2>&1 || rc=$?
eq "a Class: line with no blank line before the Anchor stays a field" 2 "$rc"
# shellcheck disable=SC2016 # literal backticks: the record format
printf 'Signed off.\n\nLens-pass: §8\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n' "$h1" >"$tmp/b-noclass.md"
eq "an entry without a Class line reads an empty class" \
  "$h1	scripts/spec-anchor.sh specs/x		§8" \
  "$(spec_parse_latest_anchor_entry "$tmp/b-noclass.md" --record)"
echo "ok: the anchor-entry parse reads the newest entry, its own labels, and refuses the undecidable"

# --- The open amendment draft (the format-version 2 anchor park): the last
# amendment-log entry carrying the marker, with no anchor line after it.
# shellcheck disable=SC2016 # literal backticks: the record format
{
  printf '# x\n\n## Amendment log\n\n### Amendment 1\n\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/x`\n\n' "$h1"
  printf '### Amendment 2 (DRAFT)\r\n\r\nAnchor re-review: pending\r\n'
} >"$tmp/d-open.md"
eq "a CRLF draft entry is open and named" "Amendment 2 (DRAFT)" \
  "$(spec_parse_open_draft_amendment "$tmp/d-open.md")"
draft_rc() { # <label> <want> <file>
  rc=0
  spec_parse_open_draft_amendment "$3" >/dev/null 2>&1 || rc=$?
  eq "$1" "$2" "$rc"
}
cp "$tmp/d-open.md" "$tmp/d-fencedanchor.md"
# shellcheck disable=SC2016 # literal backticks: the record format
printf '```\nAnchor: `%s` — computed as\n```\n' "$h2" >>"$tmp/d-fencedanchor.md"
draft_rc "an anchor line after the marker ends the draft even inside a fence" 1 "$tmp/d-fencedanchor.md"
cp "$tmp/d-open.md" "$tmp/d-lateanchor.md"
# shellcheck disable=SC2016 # literal backticks: the record format
printf '\n## Appendix\n\nAnchor: `%s` (`scripts/spec-anchor.sh specs/x`)\n' "$h2" >>"$tmp/d-lateanchor.md"
draft_rc "an anchor line in a later section ends the draft" 1 "$tmp/d-lateanchor.md"
cp "$tmp/d-open.md" "$tmp/d-unclosed.md"
printf '```\nunclosed\n' >>"$tmp/d-unclosed.md"
draft_rc "a brief ending inside a fence has no open draft" 1 "$tmp/d-unclosed.md"
printf '## Amendment log\n\nAnchor re-review: pending\n' >"$tmp/d-noentry.md"
draft_rc "a marker outside any entry is not a draft" 1 "$tmp/d-noentry.md"
printf '## Amendment log\n\n### A\n\nAnchor re-review: pending (soon)\n' >"$tmp/d-suffix.md"
draft_rc "a marker with trailing text is prose" 1 "$tmp/d-suffix.md"
printf '## Amendment log\n\n### A\n\nAnchor re-review: pending\n\000\n' >"$tmp/d-nul.md"
draft_rc "a NUL-bearing brief has no open draft" 1 "$tmp/d-nul.md"
draft_rc "a missing brief has no open draft" 1 "$tmp/d-absent.md"
printf '## 9. Amendment log\n\n### A\n\nAnchor re-review: pending\n' >"$tmp/d-numbered.md"
eq "the brief structure's numbered log heading holds a draft" "A" \
  "$(spec_parse_open_draft_amendment "$tmp/d-numbered.md")"
printf '## Amendment logs\n\n### A\n\nAnchor re-review: pending\n' >"$tmp/d-logs.md"
draft_rc "a heading only prefixed by the log's name is another section" 1 "$tmp/d-logs.md"
printf '## Amendment log\n\n### A\n\nAnchor re-review: pending\n\n### B\n\nUnsigned prose.\n' >"$tmp/d-carry.md"
draft_rc "an earlier entry's marker never carries to an unmarked last entry" 1 "$tmp/d-carry.md"
printf '## Amendment log\n\n### A\n\nUnsigned prose.\n\n## Appendix\n\nAnchor re-review: pending\n' >"$tmp/d-offlog.md"
draft_rc "a marker in a later section is not the last entry's" 1 "$tmp/d-offlog.md"
printf '## Amendment log\n\n### A\n\nNotes.\n\n# Part two\n\n### B\n\nAnchor re-review: pending\n' >"$tmp/d-h1.md"
draft_rc "a level-one heading closes the log" 1 "$tmp/d-h1.md"
mkdir "$tmp/d=eq"
cp "$tmp/d-numbered.md" "$tmp/d=eq/brief.md"
eq "an =-bearing path is read as the brief, not an awk assignment" "A" \
  "$(spec_parse_open_draft_amendment "$tmp/d=eq/brief.md" </dev/null)"
echo "ok: the open-draft parse finds only an unsigned last amendment entry carrying the marker"

# --- The declared Format-version to rule-arm map (invariant-tasks REQ-F1.7,
# REQ-C1.8): version 3 takes the version 2 arm; anything undefined fails
# closed with nothing printed.
eq "version 1 keys the v1 arm" 1 "$(spec_parse_format_arm 1)"
eq "version 2 keys the v2 arm" 2 "$(spec_parse_format_arm 2)"
eq "version 3 keys the v2 arm" 2 "$(spec_parse_format_arm 3)"
for bad in '' 0 4 10 02 ' 2' 2.0 3beta banana; do
  rc=0
  got=$(spec_parse_format_arm "$bad") || rc=$?
  eq "undefined version '$bad' fails closed" 1 "$rc"
  eq "undefined version '$bad' prints nothing" '' "$got"
done
echo "ok: the format-version arm map gives version 3 the v2 arm and refuses undefined versions"

# --- The task-repository map (invariant-tasks REQ-F1.2, REQ-F1.5): one record
# per unfenced task block carrying the field, in document order, classed
# alias, malformed (off the grammar, empty, or continued past its line), or
# duplicate; fenced illustration and non-task H3s never count.
# shellcheck disable=SC2016 # literal backticks: the fence is the fixture
printf '%s\n' '# T' '' '## Tasks' '' '### Task 2 — b' '- **Repository:** beta' '- **Repository:** again' '' \
  '### Task 1 — a' '- **Dependencies:** none' '' '### Notes' '- **Repository:** stray' '' \
  '```markdown' '### Task 9 — example' '- **Repository:** fenced' '```' '' \
  '### Task 3.5 — c' '- **Repository:** gamma' '' '### Task  4 — d' '- **Repository:** delta' '' \
  '### Task 5 — e' '- **Repository:** acme/five' '' '### Task 6 — f' '- **Repository:** six' '  continued' '' \
  '### Task 7 — g' '- **Repository:** seven  ' '### Task 8 — h' '- **Repository:**' '' \
  '### Task x — i' '- **Repository:** eps' >"$tmp/repo-tasks.md"
printf '### Task 10 — j\r\n- **Repository:** ten\r\n  \r\n' >>"$tmp/repo-tasks.md"
repo_map_want=$(printf '2\tduplicate\tbeta\n3.5\talias\tgamma\n4\talias\tdelta\n5\tmalformed\tacme/five\n6\tmalformed\tsix\n7\talias\tseven\n8\tmalformed\t\n?\talias\teps\n10\talias\tten')
eq "the map classes each field-bearing task once, in order, any task heading counted" "$repo_map_want" \
  "$(spec_parse_repository_map "$tmp/repo-tasks.md")"
eq "the map reads a caller snapshot on stdin" "$repo_map_want" \
  "$(spec_parse_repository_map - <"$tmp/repo-tasks.md")"
eq "one task's record reads from the map" "$(printf 'alias\tgamma')" \
  "$(spec_parse_repository_field "$repo_map_want" 3.5)"
eq "an empty value keeps its class" "$(printf 'malformed\t')" \
  "$(spec_parse_repository_field "$repo_map_want" 8)"
eq "ids are compared as text, so 1.10 is not 1.1" "$(printf 'alias\tbeta')" \
  "$(spec_parse_repository_field "$(printf '1.10\talias\talpha\n1.1\talias\tbeta')" 1.1)"
eq "a task the map does not name prints nothing" '' \
  "$(spec_parse_repository_field "$repo_map_want" 1)"
printf '%s\n' '# T' '' '### Task 1 — a' '- **Repository:** a-b' 'x' '- **Dependencies:** none' >"$tmp/repo-col0.md"
eq "a column-0 line after the field is no continuation" "$(printf '1\talias\ta-b')" \
  "$(spec_parse_repository_map "$tmp/repo-col0.md")"
long=$(printf '%065d' 0 | tr 0 a)
printf '%s\n' '# T' '' '### Task 1 — a' "- **Repository:** $long" >"$tmp/repo-long.md"
eq "an alias past 64 characters is malformed" "$(printf '1\tmalformed\t%s' "$long")" \
  "$(spec_parse_repository_map "$tmp/repo-long.md")"
printf '### Task 1 — a\n- **Repository:** a\tb\n' >"$tmp/repo-tab.md"
eq "a tab inside the value is folded so it cannot split the record" "$(printf '1\tmalformed\ta b')" \
  "$(spec_parse_repository_map "$tmp/repo-tab.md")"
printf '%s\n' '# T' '' '### Task 1 — a' '- **Dependencies:** none' >"$tmp/repo-none.md"
eq "a bundle naming no repository prints nothing" '' "$(spec_parse_repository_map "$tmp/repo-none.md")"
printf '%s\n' '# T' '' '```' '### Task 1 — a' >"$tmp/repo-open.md"
rc=0
spec_parse_repository_map "$tmp/repo-open.md" >/dev/null 2>&1 || rc=$?
eq "an unclosed fence fails closed" 3 "$rc"
rc=0
spec_parse_repository_map "$tmp/does-not-exist.md" >/dev/null 2>&1 || rc=$?
eq "a missing file fails closed" 1 "$rc"
echo "ok: the task-repository map classes field-bearing tasks and fails closed on bad input"

echo "PASS: test-spec-parse.sh"
