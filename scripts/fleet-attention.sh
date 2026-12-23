#!/bin/sh
# fleet-attention.sh — the substrate-agnostic ATTENTION/NOTIFICATION capability,
# lifted into core paralleling the execution capability (orchestration-fleet
# Task 12; D-13, REQ-E1.3, REQ-E1.4, REQ-A1.6). It gives every persona a legible
# default surface without any dotfiles-local mechanism, so a marketplace-install
# user gets it from core. Its status render is also the store re-read a
# messaging idle notice drives (doctrine/messaging-transport.md): a notice is a
# signal, and this store stays the record.
#
# WHAT IT PROVIDES (D-13):
#   (a) HEARTBEAT/AWARENESS STATE — a per-worker current-state store keyed by
#       worker handle: scope (spec + unit), state (working / idle / hung /
#       ended / awaiting-input / pr-ready / merged / done — idle/hung/ended
#       are the hook-pushed liveness states, fleet-autonomy Task 2), a
#       commit-time heartbeat, and — for an awaiting-input worker — the
#       structured decision it is blocked on.
#   (b) a PORTABLE STATUS RENDERER (`render`) — lists each worker's scope + state.
#   (c) the DECISION QUEUE (`queue`) — one ordered, alarm-rationalized queue of
#       ACTIONABLE items across all active specs, each a structured choice
#       (scope, question, recommended default, options). Its length tracks the
#       `## Awaiting input` count (one awaiting-input record per blocked unit),
#       NOT the worker count: non-actionable signal (working / pr-ready / merged
#       / done) is suppressed. Ordering is priority-desc then oldest-waiting-first
#       (ISA-18.2 alarm rationalization: every surfaced item actionable,
#       prioritized by consequence).
#   (d) a NOTIFICATION SEAM (`notify`) — the channel (none / tmux-popup /
#       os-notify / editor-toast / statusline / push) is the overlay VALUE
#       (resolve-notification-channel.sh); this script is the seam that
#       dispatches through it. statusline is pull-shaped (fleet-autonomy Task 8,
#       D-14): Claude Code renders scripts/fleet-statusline.sh on its own
#       schedule, so `notify` is a no-op for that channel — there is nothing to
#       push. push is session-relayed (tower-comms D-19): the seam writes a
#       pending-push marker under the fleet home, deduped per key under the
#       lock, and a session relays it — the tool that reaches a phone can only
#       be called from inside one, so no adapter here could reach it.
#
# BUILT ON TASK 9 (D-11, REQ-D1.1: consume, do not re-implement). The cross-spec
# home and the advisory-lock primitive are scripts/fleet-state.sh's: `root`
# resolves the D-11 home, `lock`/`unlock` are the named concurrency primitive.
# The attention store lives at <fleet-home>/attention/, so heartbeat/registry
# state lives under the same cross-spec home Task 9 owns, and every mutating
# write is serialized through the Task 9 lock (read-during-write safe: a reader
# sees an atomically-renamed complete file, never a torn one). No fleet path ever
# writes into the sibling's spec-local .orchestrate/ dir.
#
# provides_attention_surface (backend-capability-contract, D-2): when a backend
# supplies its own attention surface, planwright suppresses its OWN decision
# queue (the actionable surface) and defers; the status render stays available,
# so the operator sees one actionable surface, not two. Signalled per-call by
# --surface-provided (what an entry command passes from the selected backend's
# advertised set) or the ambient PLANWRIGHT_ATTENTION_SURFACE_PROVIDED env.
#
# REQ-A1.6 (artifact data hygiene). Worker/scope handles are validated against
# the Task 9 field grammar and decision text against a control-free text grammar
# BEFORE any write, so a traversal token, an embedded tab/newline, or a control
# byte is refused rather than tearing the store or escaping a path. Rendered
# output is stripped of C0/DEL through the canonical echo-discipline sanitizer,
# so even a hand-corrupted store line cannot drive the terminal.
#
# Usage:
#   fleet-attention.sh heartbeat <worker> <scope> <state> [--unless-awaiting]
#       [--launch-token <hex>] [--unless-since <epoch>]
#       Upsert the worker's current state (one row per worker, last wins).
#       <state> ∈ working | idle | hung | ended | pr-ready | merged | done
#       (idle/hung/ended are the hook-pushed liveness states, fleet-autonomy
#       Task 2). awaiting-input needs a structured decision — use `decide`.
#       --unless-awaiting: a clean no-op when the current row is
#       awaiting-input, checked atomically inside the store's critical
#       section — the escalation-preserve primitive (REQ-A1.3): a downgrade
#       push must never overwrite a queued human decision.
#       --launch-token: 16 to 64 lowercase hex digits, recorded in field 9 as
#       `launch:<hex>` (fleet-hardening D-15): the worker's SessionStart
#       confirmation of the tmux launch that minted it, which the dispatch's
#       confirm step matches. The next heartbeat for the worker drops it.
#       --unless-since: a clean no-op when the worker's row is stamped at or
#       after <epoch>, checked atomically like --unless-awaiting, so a push
#       made on a worker's behalf never overwrites what the worker itself
#       reported since then.
#   fleet-attention.sh decide <worker> <scope> <question> <default> <options> [priority]
#       Upsert the worker as awaiting-input WITH a structured decision.
#       [priority] ∈ high | normal | low (default normal).
#   fleet-attention.sh fork <worker> <scope> <question> <recommend> <options> <instance-id> [priority]
#       The answerable decision channel (fleet-hardening Task 4, D-4): upsert the
#       worker as awaiting-input with a STRUCTURED, answerable decision — the
#       question, the worker's <recommend>ation, the full labeled <options> set
#       (`|`-delimited labels), and a UNIQUE <instance-id> the answer must match.
#       Field 9 is the fixed marker `fork` (distinguishing an answerable fork
#       from a park / permission / plain decide); the instance id lands in the
#       additive 10th field. <recommend> must be one of the <options> labels, and
#       <options> must carry at least two DISTINCT non-empty labels (a duplicate
#       label is refused so an answer resolves unambiguously). [priority] ∈ high |
#       normal | low (default normal). Exits 3 (a semantic refusal) rather than
#       clobber a queued human decision (a pending permission / flailing decide);
#       it still replaces a park (upgrade) or a prior fork (re-fork).
#   fleet-attention.sh permission <worker> <scope> [<command>|-]
#       The permission-park push (tower-comms Task 6, D-12): record the worker
#       as awaiting-input on a harness permission prompt, with the positive
#       marker `permission` in field 9 and the prompt's own command text in
#       field 12 — the only text a standing decision is ever matched against.
#       A record carrying the marker without a command reaches the operator
#       instead of a rule. Written by the PermissionRequest hook, which passes
#       the command on stdin (`-`) so it never appears in argv.
#   fleet-attention.sh claim <worker> <instance-id> <label> [--standing <id>]
#       Answer an answerable fork BY LABEL, atomically, under the store lock —
#       the read-and-answer primitive (fleet-hardening Task 4, D-4). First-answer
#       -wins claim/close: the winning <label> is stamped into the additive 11th
#       field, so a second answer is a refused no-op. Refuses (exit 3, no close):
#       a stale <instance-id> (the answer is for a resolved fork), a <label>
#       outside the option set, an already-claimed record, and — keeping the
#       harness permission gate the human's — any record whose reason is a
#       permission-park, UNLESS `--standing <id>` names the operator's written
#       standing decision (tower-comms REQ-E1.10, D-12). At that boundary the
#       channel resolves the named decision ITSELF through the queue, confirms
#       it is of the standing kind, and re-runs the match against the parked
#       command on the record — never against anything the caller passed. A
#       permission-park with no `--standing`, a `--standing` naming a
#       non-standing item, a record with no command field, and a command the
#       rule does not cover are all refused. Prints the matched label on
#       success. Exit codes mirror the rest of this script so a caller can tell
#       the two failure kinds apart: 0 success; 2 a usage/malformed input OR an
#       operational error (lock / store read / mktemp / write / mv — nothing
#       consumed, a retry may help); 3 a semantic REFUSAL (stale / bad label /
#       already-claimed / permission-park / no such fork — nothing consumed, the
#       answer does not apply). It does NOT deliver; scripts/fleet-decision.sh
#       composes the claim with the attributed buffer-paste downward delivery.
#   fleet-attention.sh park <worker> <scope> <reason>
#       The fork-park attention push (fleet-hardening Task 2, D-2): upsert the
#       worker as awaiting-input carrying only the notification <reason> (the
#       additive 9th field) — no option set (that is `decide`'s answerable
#       channel). Atomic --unless-awaiting: a no-op that preserves a queued
#       decision. The classifier resolves the row to awaiting-human directly.
#   fleet-attention.sh clear <worker> [--if-row <scope> <state> <stamp>]
#       Remove the worker's row (idempotent) — cleanup on merged/done teardown.
#       --if-row: remove it only while the row still carries exactly that
#       scope, state and heartbeat stamp, checked inside the store's critical
#       section, and only while it is the worker's one row; any
#       other row (the worker wrote since it was judged, or no row) is left
#       alone with exit 3. The judge-then-clear primitive for a caller whose
#       verdict was reached outside the lock (fleet-attention-reconcile.sh).
#   fleet-attention.sh render [--surface-provided] [--on-change <key> [--liveness <seconds>]]
#   fleet-attention.sh render --worker <worker>
#       Status renderer: each worker's scope + state.
#       --worker renders the named worker's row and no other (nothing when it
#       has none): the store re-read an idle notice drives, through
#       fleet-messaging.sh notice-read (doctrine/messaging-transport.md). It
#       never combines with --on-change.
#       --on-change renders on a transition only (the watch loop's form; <key>
#       is the loop's presence identity, so a new conversation starts full; a
#       bare p<pid> is refused). Ages show as coarse buckets, not seconds, and
#       when the text it would print matches what <key> last printed in full it
#       prints nothing, or one liveness line once <seconds> (default 600, at
#       most nine digits) have passed since <key> last printed. A transition
#       that empties the view prints one line saying so, since silence here
#       means unchanged.
#   fleet-attention.sh queue [--count|--tally|--items|--split] [--surface-provided] [--except <worker>]... [--on-change <key>]
#       Decision queue: ordered actionable items as structured choices.
#       --on-change never withholds a pending decision; only an empty queue
#       stays silent once <key> has seen it empty (the status render carries
#       the liveness line). Emptiness is judged before --except narrows the
#       render, so a hand-over never reads as the queue emptying.
#       --count prints only the item count (the length that tracks the
#       `## Awaiting input` count).
#       --tally splits that count by who acts on it, `operator<TAB><n>` then
#       `approvals<TAB><n>`: a worker permission prompt (the hook's
#       `permission` marker, or a stream-json request row) is an approval,
#       which mission control answers under the operator's standing rules,
#       bringing to the operator only what those rules do not settle; every
#       other item is the operator's. An unreadable store exits 2.
#       --items prints one `item<TAB><worker><TAB><question>` line per operator
#       item (the approvals left out), the question being the text the row
#       asks; the same reading and exit as --tally.
#       --split prints --tally's two lines, then --items' lines, from one read.
#       --except leaves a worker's row out of the RENDER. The tower loop's
#       comms step passes the worker whose question it just handed the operator
#       (tower-comms REQ-A1.1): the render that ends the same iteration would
#       otherwise list that question again as though nobody had asked it. It
#       names only what the caller itself just said — it is not derived from the
#       queue's store, whose delivery stamp never clears and would go on hiding
#       a row after the conversation holding it died. The count left out is said
#       on stderr, so the surface never shrinks silently, and --count is not
#       filtered at all: that one is the projection of the `## Awaiting input`
#       entries, which a hand-over does not close.
#   fleet-attention.sh notify <summary> [--key <token>]
#       Push <summary> through the resolved notification channel. --key names
#       what is being notified about; on the `push` channel it is the pending
#       marker's filename, so it is also the dedupe. Absent, it is derived from
#       the summary, so the same sentence twice is still one marker.
#   fleet-attention.sh relay
#       The other half of the `push` channel (tower-comms D-19, REQ-F1.6). The
#       seam above writes a marker because the tool that reaches the operator's
#       phone can only be called from inside a session; this takes the pending
#       markers so that session can relay them. Under the fleet lock, each
#       marker is removed and its line printed as `push<TAB><key><TAB><text>`,
#       so two towers stepping at once never relay the same line twice. Taking
#       and printing is ONE step on purpose: a list-then-clear pair leaves a
#       window in which a second tower relays what the first is about to, and
#       waking the operator twice is the load this bundle exists to cut. The
#       cost is the inverse window — a session that dies between this call and
#       the tool call drops that line, permanently, since nothing re-derives it.
#       Every marker this verb declines to relay is named on stderr and makes
#       the exit non-zero (2): a push destroyed or stranded in silence is the
#       failure REQ-C1.11 forbids, and an empty pending set is the one quiet
#       outcome. Exit 0 with no output means nothing was waiting; a directory
#       that cannot be listed says so rather than passing for an idle one.
#       A refused marker is refused on every later call too, so a tower loop
#       reports it once an iteration until somebody removes the file — which is
#       what each message asks for. The alternative is a pending push nobody is
#       told about, and the alarm literature this bundle borrows from is about
#       what to ANNUNCIATE, not about staying quiet on a stuck one.
#
# Exit codes: 0 success; 2 usage error, unresolvable home, refused hostile
#   input, or a filesystem/lock error (fail closed); 3 a SEMANTIC refusal on the
#   Task 4 decision channel — `claim` refusing an answer (stale / bad label /
#   already-claimed / permission-park / no such fork) and `fork` refusing to
#   clobber a queued human decision (the unless-decide guard), and a guarded
#   `clear --if-row` finding the row changed since it was judged — distinct from the
#   operational 2 so a caller can tell "the request does not apply" from "the
#   store I/O broke"; other non-zero from a propagated resolver hard-fail
#   (notify).
#
# POSIX sh on the macOS + Linux support bar (bash 3.2 / BSD tooling): uses the
# same widely-portable extensions fleet-state.sh does — `date +%s`, a fractional
# `sleep` — plus awk/sort/mktemp. No eval, no jq/fish/mise (REQ-K1.5). All input
# is data. Pathname expansion is disabled (set -f), except around the one
# marked pending-push enumeration in `relay`, which expands into "$@" and
# re-arms on the next line.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

# The directory part of $0 without forking dirname: this script is on hot paths.
case $0 in
  */*) script_dir=${0%/*}/ ;;
  *) script_dir=./ ;;
esac
script_dir=$(cd "$script_dir" && pwd) || exit 2

# The canonical echo-discipline sanitizer (doctrine/security-posture.md), sourced
# as the sibling command scripts do; a missing helper is a broken install.
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "fleet-attention.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

FS="$script_dir/fleet-state.sh"
RNC="$script_dir/resolve-notification-channel.sh"
TAB=$(printf '\t')
# Must match ANSWER_HINT in scripts/fleet-streamjson.sh, the tail of every
# question it writes for a pending request; queue --tally also reads that
# question's leading `permission request tool <tool> req <id> - ` wording.
STREAMJSON_ANSWER_HINT='answer via fleet-streamjson.sh answer'

# What a refused scope is told it should look like: the grammar has no slash,
# so a scope that names a spec names it by the identifier, never by a path
# (other scopes, such as a flight's, name no spec). Byte-identical
# in fleet-attention.sh, fleet-liveness.sh, fleet-streamjson.sh, and
# fleet-pane-detect.sh.
SCOPE_SHAPE='a field token with no slash, such as <spec>:<id> or <spec>:task-<ids> naming the spec by its bare identifier'

# The Task 9 field grammar for worker/scope handles (REQ-A1.6), byte-identical to
# fleet-state.sh valid_field: excludes path separators, whitespace, tabs,
# newlines, and any control or shell-metacharacter, and rejects the bare
# `.`/`..` dot-runs outright (inert without a slash — the grammar bars `/` so a
# dot-run can never chain into a traversal — but a `.`/`..` handle would still
# misdirect a per-worker path, so refuse it), so a hostile field can neither
# escape a path nor tear the tab-delimited record. Bounded to 128 chars.
valid_field() {
  vf_v=$1
  case $vf_v in
    "" | . | .. | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
  [ "${#vf_v}" -le 128 ]
}

# The decision-text grammar for the free-text choice fields (question, default,
# options): non-empty, at most 512 bytes, and free of C0/DEL control bytes —
# which the sanitizer strips, so a value that changes under sanitize_printable
# carries a control byte (a tab, a newline, or an escape sequence) and is
# refused. This blocks record-tearing (tab/newline) and terminal injection while
# still admitting ordinary punctuation and UTF-8 text.
valid_text() {
  vt_v=$1
  [ -n "$vt_v" ] || return 1
  [ "${#vt_v}" -le 512 ] || return 1
  [ "$(sanitize_printable "$vt_v")" = "$vt_v" ]
}

# The states a heartbeat may set. awaiting-input is deliberately excluded: it is
# the ONE state that carries a structured decision, so it is set only by `decide`.
# idle / hung / ended are the hook-pushed liveness states (fleet-autonomy Task 2,
# D-1/REQ-A1.1, written by fleet-liveness.sh): status like the progress states,
# never queued.
valid_heartbeat_state() {
  case $1 in
    working | idle | hung | ended | pr-ready | merged | done) return 0 ;;
    *) return 1 ;;
  esac
}

valid_priority() {
  case $1 in
    high | normal | low) return 0 ;;
    *) return 1 ;;
  esac
}

# now_epoch — a validated numeric wall-clock second, or empty on a bad clock read
# (the caller decides whether that is fatal). `date +%s` is the same BSD/GNU
# extension fleet-state.sh relies on.
now_epoch() {
  ne_v=$(date +%s)
  case $ne_v in
    "" | *[!0-9]*) printf '' ;;
    *) printf '%s' "$ne_v" ;;
  esac
}

# --- the Task 9 advisory lock, consumed through fleet-state.sh's exposed
#     one-shot `lock`/`unlock` primitive (D-11). We spin the one-shot acquire so
#     an attention write is never dropped under contention, matching fleet-state
#     spin_acquire's bounded 20ms backoff. On a fatal signal the trap releases
#     AND exits (below) rather than resuming the critical section unlocked.
#     The release is by the owner token `lock` printed: `unlock <token>`
#     unlinks only while the link is still that token's, so a hold cleared from
#     under this process and retaken by a peer is left standing.
LOCK_TOKEN=""

release_lock() {
  [ -n "$LOCK_TOKEN" ] || return 0
  rlk_rc=0
  "$FS" unlock "$LOCK_TOKEN" >/dev/null 2>&1 || rlk_rc=$?
  # 0 is released and 1 is a lock that changed hands, rightly left standing.
  # Anything else (2, this token's lock still on disk, or an unlock that never
  # ran) keeps the token for the exit handler to retry.
  case $rlk_rc in
    0 | 1) LOCK_TOKEN="" ;;
    *)
      printf '%s\n' "fleet-attention: could not release the fleet lock this process holds; it stays held until a release succeeds or its owner is found gone" >&2
      ;;
  esac
}
# The EXIT trap is the cleanup; the fatal-signal traps re-`exit` so the
# interrupted critical section does NOT resume with the lock released (a bare
# `trap release_lock INT TERM` would run the handler and then RETURN into the
# unfinished copy-filter-append-rename, unlocked — letting a concurrent writer
# acquire and clobber `state`, the exact lost update the lock prevents). The
# explicit `exit` re-enters the EXIT trap so release still runs, mirroring the
# sibling lock-holder scripts/tasks-pr-sync.sh. SIGKILL cannot be trapped, but
# the hold names this process with --owner-pid, so the next acquirer breaks it
# once this process is gone.
# np_tmp is collected here too. The pending-push directory is an ENUMERATED
# set — the dedupe check, and the tower session that relays the markers, both
# walk it — so a temp orphaned between mktemp and rename would be counted as a
# push forever, unlike the sibling scratch files whose readers open one name.
# st_tmp is the in-flight store rewrite, collected for the same reason: it
# sits beside the store in a directory nothing else sweeps.
np_tmp=""
st_tmp=""
# The heartbeat's --unless-since epoch, read by upsert_row; set here so an
# inherited variable of the same name never guards a write.
UR_UNLESS_SINCE=""
trap 'release_lock; [ -z "$np_tmp" ] || rm -f "$np_tmp"; [ -z "$st_tmp" ] || rm -f "$st_tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

acquire_lock() {
  al_tries=0
  while [ "$al_tries" -lt 1000 ]; do
    # The token lands in LOCK_TOKEN as part of the assignment, and a trap runs
    # between commands, so the exit handler knows every hold `lock` reported. A
    # `lock` killed after taking the hold but before printing its token leaves
    # a hold only --owner-pid names, broken once this process is gone.
    al_rc=0
    LOCK_TOKEN=$("$FS" lock --owner-pid "$$" 2>/dev/null) || al_rc=$?
    case $al_rc in
      0)
        return 0
        ;;
      1) ;; # a live holder has it — retry
      *)
        printf '%s\n' "fleet-attention: cannot acquire the fleet lock (fleet-state exit $al_rc)" >&2
        return 2
        ;;
    esac
    al_tries=$((al_tries + 1))
    sleep 0.02
  done
  echo "fleet-attention: gave up acquiring the fleet lock after contention" >&2
  return 2
}

# resolve_home — the D-11 cross-spec home, via Task 9 (never re-derived here).
resolve_home() {
  rh_root=$("$FS" root) || return 2
  printf '%s' "$rh_root"
}

# upsert_row <worker> <scope> <state> <priority> <question> <default> <options>
# [<guard>] [<reason>] [<instance-id>] [<claim>] [<command>]
# — replace <worker>'s row in the state store (or insert it), atomically, under
# the Task 9 lock. Copy-filter-append-rename so a concurrent reader sees only a
# complete store and the worker never appears twice (a state store, not a log).
# The record is assembled HERE, with the heartbeat timestamp stamped UNDER the
# lock (below), so this is the single authority for the record layout: the 8
# shipped fields plus the additive ladder above them — the park reason or a
# marker (a heartbeat's `launch:<hex>` included) at 9, a fork instance id at
# 10, a claimed label at 11, and a permission prompt's own command at 12.
# The optional <guard> `unless-awaiting` makes the upsert a clean no-op when
# the worker's CURRENT row is awaiting-input, with the check made inside this
# same critical section — the atomic escalation-preserve primitive the
# hook-push downgrade path needs (fleet-autonomy Task 2, REQ-A1.3): a lockless
# read-then-write guard would race a concurrent `decide` and silently
# auto-resolve a queued human decision.
upsert_row() {
  ur_worker=$1
  ur_scope=$2
  ur_state=$3
  ur_prio=$4
  ur_q=$5
  ur_def=$6
  ur_opts=$7
  ur_guard=${8:-}
  # ur_reason (field 9) is the fleet-hardening Task 2 additive extension (D-2):
  # the fork-park notification reason, or a heartbeat's `launch:<hex>` startup
  # token. It is APPENDED only when non-empty, so a decide row and a heartbeat
  # without a token stay byte-identical to the shipped 8-field layout —
  # an older 8-field reader ignores the trailing field, a newer reader reads it
  # (REQ-E1.2, additive-with-older-reader-ignores).
  ur_reason=${9:-}
  # ur_iid (field 10) is the fleet-hardening Task 4 additive extension (D-4): the
  # unique instance id an answerable fork record carries, so a late answer for a
  # resolved fork cannot mis-apply to a later fork whose labels collide. It is
  # APPENDED only when non-empty AND field 9 is set (a fork always stamps field 9
  # = `fork`), so the additive ladder stays monotonic — 8 shipped fields, +9 for
  # a park reason, +10 for a fork instance id. An older 8/9-field reader ignores
  # the trailing field (REQ-E1.2, additive-with-older-reader-ignores).
  ur_iid=${10:-}
  # ur_claim (field 11) is `claim`'s first-answer-wins label. It is a parameter
  # here only so the permission record below can reserve the slot with a `-`;
  # `claim` itself still stamps the winning label by rewriting the field.
  ur_claim=${11:-}
  # ur_cmd (field 12) is the tower-comms Task 6 additive extension (D-12): the
  # command text the PermissionRequest hook captured from the harness payload,
  # the ONLY text a standing decision is matched against (REQ-E1.8). It rides
  # the same ladder — a row carrying it also carries fields 9 to 11, which the
  # permission writer fills with the marker and two `-` placeholders.
  ur_cmd=${12:-}
  # Enforce the additive ladder as an invariant, not just a caller convention:
  # a field may only be written when every field below it is set, so a
  # ladder-skipping row can never be committed (a field-10-without-9 row would
  # carry an empty field 9 and be misread as a decide/permission row by the
  # unless-decide guard, and a field-12-without-9 row would read as a queued
  # decision carrying a matchable command — the refusal REQ-E1.8 requires). The
  # real callers always fill the ladder; this fails closed on a future misuse of
  # the primitive rather than tearing it. No lock needed (a pure argument check).
  if { [ -n "$ur_cmd" ] && [ -z "$ur_claim" ]; } \
    || { [ -n "$ur_claim" ] && [ -z "$ur_iid" ]; } \
    || { [ -n "$ur_iid" ] && [ -z "$ur_reason" ]; }; then
    echo "fleet-attention: internal error — an additive field requires every field below it; refusing to write a ladder-skipping row" >&2
    return 2
  fi
  acquire_lock || return 2
  if [ "$ur_guard" = unless-awaiting ] && [ -f "$store" ]; then
    # Fail SAFE if ANY matching row is awaiting-input, not just when the sole
    # row equals it: one row per worker is the store invariant, but external
    # corruption could leave several, and a naive single-string compare would
    # see a multi-line value, miss the awaiting-input row, and let this
    # downgrade clobber a queued human decision — the exact REQ-A1.3 violation
    # the guard exists to prevent. (Detecting the corruption itself is a
    # separate concern; see the store-corruption-detector observation.)
    ur_awk_rc=0
    ur_awaiting=$(awk -F "$TAB" -v w="$ur_worker" \
      '($1 "") == (w "") && $3 == "awaiting-input" { f = 1 } END { print (f ? "y" : "") }' "$store") \
      || ur_awk_rc=$?
    if [ "$ur_awk_rc" != 0 ]; then
      # The guard could not READ the store to check for a queued decision.
      # Fail closed, never open: proceeding would risk overwriting an
      # awaiting-input escalation on an unverifiable read — the exact clobber
      # this guard prevents. Surface it (the caller warns and the REQ-A1.8
      # reconcile re-derives), the same fail-closed posture classify takes on
      # an unreadable store (REQ-A1.3, REQ-A1.7).
      release_lock
      echo "fleet-attention: could not read the store to evaluate --unless-awaiting; refusing to risk clobbering a queued decision" >&2
      return 2
    fi
    if [ -n "$ur_awaiting" ]; then
      release_lock
      return 0
    fi
  fi
  if [ -n "$UR_UNLESS_SINCE" ] && [ -f "$store" ]; then
    # A no-op when the worker's row was stamped at or after the given epoch:
    # the worker has spoken since then, and its own state outranks a push
    # made on its behalf. Same fail-closed read as the guards around it.
    ur_since_rc=0
    ur_newer=$(awk -F "$TAB" -v w="$ur_worker" -v s="$UR_UNLESS_SINCE" \
      '($1 "") == (w "") && $4 ~ /^[0-9]+$/ && ($4 + 0) >= (s + 0) { f = 1 } END { print (f ? "y" : "") }' "$store") \
      || ur_since_rc=$?
    if [ "$ur_since_rc" != 0 ]; then
      release_lock
      echo "fleet-attention: could not read the store to evaluate --unless-since; refusing to risk overwriting the worker's own state" >&2
      return 2
    fi
    if [ -n "$ur_newer" ]; then
      release_lock
      return 0
    fi
  fi
  if [ "$ur_guard" = unless-decide ] && [ -f "$store" ]; then
    # The fork-write guard (fleet-hardening Task 4): a `fork` must never clobber a
    # QUEUED HUMAN DECISION — a `decide`-family row (awaiting-input with an EMPTY
    # field 9: a flailing escalation) or a PERMISSION record (field 9 =
    # `permission`, the positive marker the PermissionRequest hook stamps,
    # tower-comms D-12). It CAN replace a park (field 9 = `notification:*`, the
    # coarse fork-park signal a structured fork legitimately upgrades) and a prior
    # fork (field 9 = `fork`, a re-fork). Same multi-row-safe, fail-closed
    # read as the unless-awaiting guard; unlike park's downgrade no-op this REFUSES
    # (a fork over a queued decision is anomalous — the two states are mutually
    # exclusive by construction — so surface it rather than silently drop the
    # fork), keeping the harness permission gate the human's even if the store is
    # reached out of band. Returns 3 (a refusal, distinct from a 2 write/lock
    # error) so the caller can name it.
    ur_dec_rc=0
    ur_decide=$(awk -F "$TAB" -v w="$ur_worker" \
      '($1 "") == (w "") && $3 == "awaiting-input" && (($9 "") == "" || ($9 "") ~ /^permission/) { f = 1 } END { print (f ? "y" : "") }' "$store") \
      || ur_dec_rc=$?
    if [ "$ur_dec_rc" != 0 ]; then
      release_lock
      echo "fleet-attention: could not read the store to evaluate --unless-decide; refusing to risk clobbering a queued decision" >&2
      return 2
    fi
    if [ -n "$ur_decide" ]; then
      release_lock
      echo "fleet-attention: refusing to overwrite a queued human decision (a pending permission / flailing escalation) with a fork" >&2
      return 3
    fi
  fi
  # Stamp the heartbeat UNDER the lock, so the recorded time is COMMIT time, not
  # invocation time — byte-for-byte the discipline fleet-state.sh register uses
  # (scripts/fleet-state.sh, "stamp the record's time UNDER the lock"). Without
  # it, a writer that captured its timestamp early and then blocked on the lock
  # could commit an OLDER timestamp after a newer one under contention, which
  # both regresses the heartbeat (non-monotonic age / queue oldest-first order)
  # and, for the same worker, lets an earlier-captured write overwrite a
  # later-committed one (a lost update). On a bad clock read, release and fail.
  ur_ts=$(now_epoch)
  if [ -z "$ur_ts" ]; then
    release_lock
    echo "fleet-attention: could not read a numeric timestamp" >&2
    return 2
  fi
  ur_rc=0
  if ! mkdir -p "$attn_dir" 2>/dev/null; then
    printf '%s\n' "fleet-attention: cannot create the attention dir $attn_dir" >&2
    release_lock
    return 2
  fi
  st_tmp=$(mktemp "$attn_dir/.state.XXXXXX") || {
    release_lock
    return 2
  }
  ur_tmp=$st_tmp
  if [ -f "$store" ]; then
    # Force a STRING comparison: awk compares two numeric-looking operands
    # NUMERICALLY (strnum), and valid_field admits all-numeric handles, so a
    # bare `$1 != w` would treat `100` == `1e2` and `1` == `01` == `1.0` as
    # equal and drop the wrong worker's row (data loss). Concatenating "" pins
    # both operands to string type so only an exact-text match is filtered.
    awk -F "$TAB" -v w="$ur_worker" '($1 "") != (w "")' "$store" >"$ur_tmp" || ur_rc=2
  fi
  if [ "$ur_rc" = 0 ]; then
    if [ -n "$ur_cmd" ]; then
      # A permission record: the marker at field 9, the two reserved slots at
      # 10 and 11, and the captured command at field 12 (tower-comms D-12).
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$ur_worker" "$ur_scope" "$ur_state" "$ur_ts" "$ur_prio" "$ur_q" "$ur_def" "$ur_opts" "$ur_reason" "$ur_iid" "$ur_claim" "$ur_cmd" \
        >>"$ur_tmp" || ur_rc=2
    elif [ -n "$ur_iid" ]; then
      # A fork row carries the additive 10th field (the instance id), on top of
      # the 9th (reason = `fork`). fork is the only writer that sets field 10, and
      # it always sets field 9, so the ladder never skips a field.
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$ur_worker" "$ur_scope" "$ur_state" "$ur_ts" "$ur_prio" "$ur_q" "$ur_def" "$ur_opts" "$ur_reason" "$ur_iid" \
        >>"$ur_tmp" || ur_rc=2
    elif [ -n "$ur_reason" ]; then
      # A park row carries the additive 9th field (the notification reason).
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$ur_worker" "$ur_scope" "$ur_state" "$ur_ts" "$ur_prio" "$ur_q" "$ur_def" "$ur_opts" "$ur_reason" \
        >>"$ur_tmp" || ur_rc=2
    else
      # Every shipped writer (heartbeat, decide) — byte-identical 8-field layout.
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$ur_worker" "$ur_scope" "$ur_state" "$ur_ts" "$ur_prio" "$ur_q" "$ur_def" "$ur_opts" \
        >>"$ur_tmp" || ur_rc=2
    fi
  fi
  if [ "$ur_rc" = 0 ]; then
    mv -f "$ur_tmp" "$store" || ur_rc=2
  fi
  [ "$ur_rc" = 0 ] || rm -f "$ur_tmp" 2>/dev/null
  st_tmp=""
  release_lock
  if [ "$ur_rc" != 0 ]; then
    echo "fleet-attention: failed to write the state store" >&2
  fi
  return "$ur_rc"
}

# suppressed — 0 when this call must defer to a backend's own attention surface.
suppressed() {
  [ "$surface_flag" = 1 ] && return 0
  case "${PLANWRIGHT_ATTENTION_SURFACE_PROVIDED:-}" in
    1 | true | yes) return 0 ;;
  esac
  return 1
}

# The render-on-transition mode (`render`/`queue --on-change <key>`). Each key
# keeps a seen file under the attention dir holding the digest of the text it
# last printed in full, when it did, and when it last printed anything. The
# digest is of the rendered text itself, so anything that changes what the
# operator would see is a transition and nothing else is. The key is the
# calling loop's presence identity, which pins the process start time, so what
# a seen file withholds dies with the conversation that saw it; a key is never
# shared, which is also why the write takes no lock.
LIVENESS_DEFAULT=600
# Seen files of loops long gone are pruned after this many days. A queue seen
# file, or a render one on a longer liveness interval, is rewritten only on a
# change, so a live loop can lose its own; that costs one full render.
SEEN_KEEP_DAYS=7

# on_change_opts <verb> <flag> <value> — validate one on-change flag's value
# into oc_key / oc_live, exiting 2 on a refusal.
on_change_opts() {
  case $2 in
    --on-change)
      case $3 in
        -*)
          printf '%s\n' "fleet-attention: $1: --on-change takes a key, not a flag" >&2
          exit 2
          ;;
      esac
      valid_field "$3" || {
        printf '%s\n' "fleet-attention: $1: --on-change takes a key in the handle grammar" >&2
        exit 2
      }
      case $3 in
        p[0-9]*)
          case ${3#p} in
            *[!0-9]*) ;;
            *)
              printf '%s\n' "fleet-attention: $1: --on-change takes the loop's presence identity (scripts/fleet-presence.sh identity), not a bare pid: a later process reusing the pid would inherit this loop's record" >&2
              exit 2
              ;;
          esac
          ;;
      esac
      oc_key=$3
      ;;
    --liveness)
      # Bounded to nine digits so `test -ge` never meets a number it rejects.
      case $3 in
        "" | *[!0-9]* | 0?* | ??????????*)
          printf '%s\n' "fleet-attention: $1: --liveness takes a whole number of seconds (at most nine digits)" >&2
          exit 2
          ;;
      esac
      oc_live=$3
      oc_live_given=1
      ;;
  esac
}

# seen_skip <seen-file> <digest> <liveness> <rows> — 0 when nothing changed
# since this key's last full render, so the caller skips it; prints the one
# liveness line itself when <liveness> is set and that many seconds have passed
# since the key last printed. 1 means render in full, which is also the answer
# to an unreadable seen file, a malformed or future stamp, or a failed clock
# read: a surface shown twice beats one missed.
seen_skip() {
  ss_prev=""
  ss_full=""
  ss_emit=""
  [ -f "$1" ] && IFS="$TAB" read -r ss_prev ss_full ss_emit <"$1"
  [ -n "$ss_prev" ] && [ "$ss_prev" = "$2" ] || return 1
  ss_now=$(now_epoch)
  # 0?* refuses a leading zero: `$(( ))` would read it as octal, and `08`/`09`
  # are fatal under dash.
  for ss_v in "$ss_now" "$ss_full" "$ss_emit"; do
    case $ss_v in
      "" | *[!0-9]* | 0?*) return 1 ;;
    esac
  done
  [ "$ss_full" -le "$ss_now" ] && [ "$ss_emit" -le "$ss_now" ] || return 1
  if [ -n "$3" ] && [ $((ss_now - ss_emit)) -ge "$3" ]; then
    printf 'no change since the full render %ss ago (%s row(s))\n' "$((ss_now - ss_full))" "$4"
    seen_write "$1" "$2" "$ss_full" "$ss_now"
  fi
  return 0
}

# seen_record <seen-file> <digest> — record a full render the caller has just
# printed. Written after the print, never before, so a render that dies midway
# is not counted as seen.
seen_record() {
  sr_now=$(now_epoch)
  [ -n "$sr_now" ] || return 0
  seen_write "$1" "$2" "$sr_now" "$sr_now"
  find "${1%/*}" -maxdepth 1 -type f \( -name '*-seen.*' -o -name '.seen.*' \) \
    -mtime +"$SEEN_KEEP_DAYS" -exec rm -f {} + 2>/dev/null || :
}

# seen_write <seen-file> <digest> <full-epoch> <emit-epoch> — best effort, by
# atomic rename: a failed write is said on stderr and costs one extra render.
# A seen path that is a symlink or a directory is refused, not written through.
seen_write() {
  if [ -L "$1" ] || [ -d "$1" ]; then
    sw_tmp=""
  else
    sw_tmp=$(mktemp -- "${1%/*}/.seen.XXXXXX" 2>/dev/null) || sw_tmp=""
  fi
  if [ -n "$sw_tmp" ]; then
    if printf '%s\t%s\t%s\n' "$2" "$3" "$4" >"$sw_tmp" && mv -f -- "$sw_tmp" "$1"; then
      return 0
    fi
    rm -f "$sw_tmp"
  fi
  echo "fleet-attention: could not record the rendered state; the next render is a full one" >&2
}

# age_bucket <seconds> — the coarse age the on-change render shows. Its change
# signal is a hash of the printed text, so an age in seconds would differ on
# every call; a bucket moves only when a worker has sat in one state long
# enough to matter. Anything but a whole non-negative number is "?".
age_bucket() {
  case $1 in
    "" | *[!0-9]*) echo "?" ;;
    *)
      if [ "$1" -ge 86400 ]; then
        echo "1d+"
      elif [ "$1" -ge 28800 ]; then
        echo "8h+"
      elif [ "$1" -ge 14400 ]; then
        echo "4h+"
      elif [ "$1" -ge 7200 ]; then
        echo "2h+"
      elif [ "$1" -ge 3600 ]; then
        echo "1h+"
      elif [ "$1" -ge 1800 ]; then
        echo "30m+"
      elif [ "$1" -ge 600 ]; then
        echo "10m+"
      else
        echo "<10m"
      fi
      ;;
  esac
}

# render_rows <store> <seconds|bucket> [<worker>] — one line per worker, the
# age as exact seconds or as its age_bucket; with <worker>, that worker's only.
render_rows() {
  rr_now=$(now_epoch)
  rr_only=${3:-}
  # A trailing record without a newline is still emitted (|| [ -n "$w" ]).
  while IFS="$TAB" read -r w scope state ts _prio _q _def _opts || [ -n "$w" ]; do
    [ -n "$w" ] || continue
    [ -z "$rr_only" ] || [ "$w" = "$rr_only" ] || continue
    age="?"
    case $ts in
      "" | *[!0-9]* | 0?*) ;; # 0?* excludes a leading-zero ts: `$(( ))` would
      # read it as OCTAL — `010` miscounts (age = now-8) and `08`/`09` are an
      # invalid-octal error, FATAL under dash. Mirrors fleet-state.sh
      # read_counter / orchestrate-meta-select.sh read_bound; a corrupt ts
      # degrades to the "?" age below, never a wrong number or an abort.
      *) [ -n "$rr_now" ] && age=$((rr_now - ts)) ;;
    esac
    if [ "$2" = bucket ]; then
      age=$(age_bucket "$age")
    else
      age="${age}s"
    fi
    # Sanitize every field before it reaches the terminal (echo discipline):
    # a hand-corrupted store line cannot drive the terminal or corrupt a log.
    s_state=$(sanitize_printable "$state" "?")
    s_scope=$(sanitize_printable "$scope" "?")
    s_worker=$(sanitize_printable "$w" "?")
    printf '[%s] %s  %s  (%s)\n' "$s_state" "$s_scope" "$s_worker" "$age"
  done <"$1" || return 2
}

# ---------------------------------------------------------------------------
# Command dispatch
# ---------------------------------------------------------------------------
cmd="${1:-}"
if [ -z "$cmd" ]; then
  echo "usage: fleet-attention.sh heartbeat|decide|fork|claim|park|permission|clear|render|queue|notify|relay [args]" >&2
  exit 2
fi
shift || true

[ -x "$FS" ] || {
  printf '%s\n' "fleet-attention: Task 9 dependency '$FS' is missing or not executable" >&2
  exit 2
}

case $cmd in
  heartbeat)
    worker="${1:-}"
    scope="${2:-}"
    state="${3:-}"
    guard=""
    launch_token=""
    hb_usage="usage: fleet-attention.sh heartbeat <worker> <scope> <state> [--unless-awaiting] [--launch-token <hex>] [--unless-since <epoch>]"
    if [ -z "$worker" ] || [ -z "$scope" ] || [ -z "$state" ]; then
      printf '%s\n' "$hb_usage" >&2
      exit 2
    fi
    shift 3
    while [ "$#" -gt 0 ]; do
      case $1 in
        --unless-awaiting)
          guard=--unless-awaiting
          shift
          ;;
        --launch-token)
          [ "$#" -ge 2 ] && [ -z "$launch_token" ] || {
            printf '%s\n' "$hb_usage" >&2
            exit 2
          }
          case $2 in
            '' | *[!0-9a-f]*) hb_bad=1 ;;
            *) [ "${#2}" -ge 16 ] && [ "${#2}" -le 64 ] && hb_bad=0 || hb_bad=1 ;;
          esac
          if [ "$hb_bad" -eq 1 ]; then
            echo "fleet-attention: refusing a launch token that is not 16 to 64 lowercase hex digits" >&2
            exit 2
          fi
          launch_token=$2
          shift 2
          ;;
        --unless-since)
          [ "$#" -ge 2 ] && [ -z "$UR_UNLESS_SINCE" ] || {
            printf '%s\n' "$hb_usage" >&2
            exit 2
          }
          # Digits, no leading zero, at most 15 (the store's epoch grammar).
          case $2 in
            '' | 0?* | *[!0-9]* | ????????????????*)
              echo "fleet-attention: refusing an --unless-since that is not epoch seconds" >&2
              exit 2
              ;;
          esac
          UR_UNLESS_SINCE=$2
          shift 2
          ;;
        *)
          printf '%s\n' "$hb_usage" >&2
          exit 2
          ;;
      esac
    done
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-attention: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")': $SCOPE_SHAPE" >&2
      exit 2
    fi
    if ! valid_heartbeat_state "$state"; then
      printf '%s\n' "fleet-attention: refusing state '$(sanitize_printable "$state" "(unprintable state)")' (heartbeat states: working|idle|hung|ended|pr-ready|merged|done; awaiting-input needs 'decide')" >&2
      exit 2
    fi
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    # A heartbeat carries no decision, so priority/question/default/options are
    # empty; upsert_row stamps the commit-time timestamp under the lock. The
    # optional --unless-awaiting guard is evaluated inside the lock (see
    # upsert_row): a no-op success when the current row is awaiting-input.
    # A launch token rides field 9 as `launch:<hex>`, which the tmux dispatch's
    # confirm step matches; the next heartbeat for the worker drops it.
    hb_reason=""
    [ -z "$launch_token" ] || hb_reason="launch:$launch_token"
    if [ "$guard" = --unless-awaiting ]; then
      upsert_row "$worker" "$scope" "$state" "" "" "" "" unless-awaiting "$hb_reason" || exit 2
    else
      upsert_row "$worker" "$scope" "$state" "" "" "" "" "" "$hb_reason" || exit 2
    fi
    exit 0
    ;;

  decide)
    worker="${1:-}"
    scope="${2:-}"
    question="${3:-}"
    default="${4:-}"
    options="${5:-}"
    priority="${6:-normal}"
    if [ -z "$worker" ] || [ -z "$scope" ] || [ -z "$question" ] || [ -z "$default" ] || [ -z "$options" ]; then
      echo "usage: fleet-attention.sh decide <worker> <scope> <question> <default> <options> [priority]" >&2
      exit 2
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-attention: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")': $SCOPE_SHAPE" >&2
      exit 2
    fi
    if ! valid_priority "$priority"; then
      printf '%s\n' "fleet-attention: refusing priority '$(sanitize_printable "$priority" "(unprintable priority)")' (high|normal|low)" >&2
      exit 2
    fi
    for _f in "$question" "$default" "$options"; do
      if ! valid_text "$_f"; then
        echo "fleet-attention: refusing a decision field with a control byte, an embedded tab/newline, or over-length text (would tear the record or drive the terminal)" >&2
        exit 2
      fi
    done
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    # awaiting-input is the one decision-bearing state; upsert_row stamps the
    # commit-time timestamp under the lock.
    upsert_row "$worker" "$scope" "awaiting-input" "$priority" "$question" "$default" "$options" \
      || exit 2
    exit 0
    ;;

  park)
    # The fork-park attention push (fleet-hardening Task 2, D-2/REQ-A1.1): a
    # worker parks at a decision fork and pushes an `awaiting-human` record
    # carrying the notification reason and a commit-time timestamp, with NO pane
    # capture. The classifier resolves this row to `awaiting-human` DIRECTLY off
    # the stored awaiting-input state (never by heartbeat-age inference). Unlike
    # `decide`, park carries only the reason — never an option set: the
    # answerable, labeled option-set is the Task 4 decision channel. park never
    # auto-resolves a queued human decision: the --unless-awaiting guard makes it
    # an atomic no-op when the worker is ALREADY awaiting-input (a pending
    # permission or a flailing escalation), so a fork-park coincident with such a
    # decision preserves that decision instead of clobbering it (REQ-A1.3,
    # REQ-E1.2). The reason lands in the additive 9th field. Priority defaults to
    # `normal` (matching `decide`), so the decision queue renders a concrete
    # `[normal]` label rather than the `?` placeholder and sorts a fork-park level
    # with a routine decide (the empty-priority sort weight was already `normal`).
    worker="${1:-}"
    scope="${2:-}"
    reason="${3:-}"
    if [ -z "$worker" ] || [ -z "$scope" ] || [ -z "$reason" ]; then
      echo "usage: fleet-attention.sh park <worker> <scope> <reason>" >&2
      exit 2
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-attention: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")': $SCOPE_SHAPE" >&2
      exit 2
    fi
    if ! valid_text "$reason"; then
      echo "fleet-attention: refusing a park reason with a control byte, an embedded tab/newline, or over-length text (would tear the record or drive the terminal)" >&2
      exit 2
    fi
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    upsert_row "$worker" "$scope" "awaiting-input" "normal" "" "" "" unless-awaiting "$reason" \
      || exit 2
    exit 0
    ;;

  permission)
    # The permission-park push (tower-comms Task 6, D-12/REQ-E1.8): the
    # PermissionRequest hook records a worker blocked on a harness permission
    # prompt as awaiting-input with the POSITIVE marker `permission` at field 9
    # and the prompt's own command text at field 12. Both matter, and for
    # different reasons: the marker is what lets every reader tell a permission
    # from a flailing `decide` (both of which used to carry an empty field 9),
    # and the command field is the only text a standing decision is ever matched
    # against — a record carrying one without the other is refused downstream
    # rather than matched from the prose on the row.
    #
    # The question / default / option set are the fixed strings the hook's
    # `decide` call used to write, and the `queue` renderer has its own branch
    # for this marker so the row still surfaces all three (plus the command)
    # rather than collapsing to a bare reason. Unlike `park` this is NOT
    # --unless-awaiting: a permission
    # prompt is the worker's authoritative current block, written the way
    # `decide` writes.
    worker="${1:-}"
    scope="${2:-}"
    command_text="${3:-}"
    if [ -z "$worker" ] || [ -z "$scope" ]; then
      echo "usage: fleet-attention.sh permission <worker> <scope> [<command>|-]" >&2
      exit 2
    fi
    # `-` reads the command from stdin, the form the hook uses: argv is
    # world-readable through /proc, and a permission prompt's command line is
    # exactly where a credential turns up. A last line with no newline still
    # arrives; read reports only the missing newline.
    if [ "$command_text" = - ]; then
      IFS= read -r command_text || :
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-attention: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")': $SCOPE_SHAPE" >&2
      exit 2
    fi
    # A command that will not pass the field grammar is dropped rather than
    # refused: the marker still has to land, and a row with the marker and no
    # command reaches the operator instead of being matched (REQ-E1.8). Writing
    # it would tear the record; refusing the whole push would lose the block.
    if [ -n "$command_text" ] && ! valid_text "$command_text"; then
      echo "fleet-attention: the permission prompt's command text carries a control byte or is over-length; recording the prompt without it, so it reaches the operator rather than a rule" >&2
      command_text=""
    fi
    [ -n "$command_text" ] || command_text="-"
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    upsert_row "$worker" "$scope" "awaiting-input" normal \
      "Worker is awaiting a permission decision in its session" \
      "answer in the worker session" \
      "approve in the worker session|deny in the worker session" \
      "" permission - - "$command_text" \
      || exit 2
    exit 0
    ;;

  fork)
    # The answerable decision channel (fleet-hardening Task 4, D-4/REQ-A1.4): a
    # worker parked at a MULTI-OPTION fork records the pending decision, its full
    # labeled option set, its recommendation, and a UNIQUE instance id as a
    # structured store record — so the tower/human answers BY LABEL (immune to
    # menu reordering) and a late answer for a resolved fork cannot mis-apply to
    # a later fork whose labels collide (the instance id is the discriminator).
    # Field 9 is the fixed marker `fork`; the instance id is the additive 10th
    # field. Unlike `park` (Task 2, reason-only) this is deliberately NOT
    # --unless-awaiting: a fork is the worker's authoritative current decision,
    # written the same way `decide` writes (a plain upsert), so it establishes
    # the answerable record rather than deferring to a prior row.
    worker="${1:-}"
    scope="${2:-}"
    question="${3:-}"
    recommend="${4:-}"
    options="${5:-}"
    instance="${6:-}"
    priority="${7:-normal}"
    if [ -z "$worker" ] || [ -z "$scope" ] || [ -z "$question" ] \
      || [ -z "$recommend" ] || [ -z "$options" ] || [ -z "$instance" ]; then
      echo "usage: fleet-attention.sh fork <worker> <scope> <question> <recommend> <options> <instance-id> [priority]" >&2
      exit 2
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-attention: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")': $SCOPE_SHAPE" >&2
      exit 2
    fi
    # The instance id shares the worker/scope handle grammar (no path separator,
    # whitespace, control byte, or tab/newline) so it can neither tear the record
    # nor be mistaken for a multi-field value on read-back.
    if ! valid_field "$instance"; then
      printf '%s\n' "fleet-attention: refusing malformed instance id '$(sanitize_printable "$instance" "(unprintable instance)")'" >&2
      exit 2
    fi
    if ! valid_priority "$priority"; then
      printf '%s\n' "fleet-attention: refusing priority '$(sanitize_printable "$priority" "(unprintable priority)")' (high|normal|low)" >&2
      exit 2
    fi
    for _f in "$question" "$recommend" "$options"; do
      if ! valid_text "$_f"; then
        echo "fleet-attention: refusing a decision field with a control byte, an embedded tab/newline, or over-length text (would tear the record or drive the terminal)" >&2
        exit 2
      fi
    done
    # The option set must carry at least two non-empty `|`-delimited labels (a
    # single-option "fork" is not a decision), and the recommendation must be one
    # of them — so answering by label always resolves to a real option and the
    # recommendation is never off-set. Pure awk, no eval, all input is data.
    # The free-text values pass through ENVIRON, NOT `-v`: awk processes backslash
    # escapes in a `-v` value (a label `x\ty` would become `x<TAB>y`), which would
    # both misjudge membership and, on the claim write below, tear the record.
    # ENVIRON is not escape-processed, so the values compare and store verbatim.
    # Comparisons are STRING-forced (`(x "") == (y "")`): awk compares two
    # numeric-looking operands NUMERICALLY (strnum), and both the split labels and
    # the ENVIRON recommendation carry that attribute, so a bare `==` would treat
    # labels `1` and `01` (or `1.0`, `1e0`) as equal — accepting an off-set
    # recommendation and, at claim time, resolving the wrong option. `seen`
    # (a real string-keyed array) counts DISTINCT non-empty labels and rejects an
    # exact-duplicate label, so `a|a` is not miscounted as a two-option decision.
    opt_check=$(FA_OPTS="$options" FA_REC="$recommend" awk '
      BEGIN {
        n = split(ENVIRON["FA_OPTS"], a, "|")
        rec = ENVIRON["FA_REC"]
        cnt = 0; recfound = 0; empty = 0; dup = 0
        for (i = 1; i <= n; i++) {
          if (a[i] == "") { empty = 1; continue }
          if (a[i] in seen) { dup = 1 } else { seen[a[i]] = 1; cnt++ }
          if ((a[i] "") == (rec "")) recfound = 1
        }
        if (empty) { print "empty"; exit }
        if (dup) { print "dup"; exit }
        if (cnt < 2) { print "toofew"; exit }
        if (!recfound) { print "norec"; exit }
        print "ok"
      }')
    case $opt_check in
      ok) ;;
      empty)
        echo "fleet-attention: refusing a fork option set with an empty label ('|'-delimited, each label non-empty)" >&2
        exit 2
        ;;
      dup)
        echo "fleet-attention: refusing a fork option set with a duplicate label (each label must be distinct so an answer resolves unambiguously)" >&2
        exit 2
        ;;
      toofew)
        echo "fleet-attention: refusing a fork with fewer than two distinct labels (a single-option fork is not a decision)" >&2
        exit 2
        ;;
      norec)
        printf '%s\n' "fleet-attention: refusing a fork whose recommendation '$(sanitize_printable "$recommend" "(unprintable)")' is not one of the option labels" >&2
        exit 2
        ;;
      *)
        echo "fleet-attention: could not validate the fork option set" >&2
        exit 2
        ;;
    esac
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    # awaiting-input with the fork marker (field 9) and the instance id (field
    # 10); the recommendation rides the `default` slot (field 7) and the labeled
    # option set the `options` slot (field 8). upsert_row stamps the commit-time
    # timestamp under the lock. The `unless-decide` guard makes the write refuse
    # (return 3) rather than clobber a queued human decision (a pending permission
    # / flailing escalation); it still replaces a park (upgrade) or a prior fork
    # (re-fork).
    fork_rc=0
    upsert_row "$worker" "$scope" "awaiting-input" "$priority" "$question" "$recommend" "$options" unless-decide "fork" "$instance" \
      || fork_rc=$?
    [ "$fork_rc" = 0 ] || exit "$fork_rc"
    exit 0
    ;;

  claim)
    # Answer an answerable fork BY LABEL, atomically (fleet-hardening Task 4,
    # D-4/REQ-A1.4). All validation AND the first-answer-wins close happen inside
    # ONE critical section so two answerers can never both close a fork: the
    # winning label is stamped into the additive 11th field, and a second claim
    # (already-claimed) is a refused no-op. The refusals are mechanical (pure
    # awk, no model call): a stale instance id, a label outside the option set,
    # an already-claimed record, and — keeping the harness permission gate the
    # human's — any record whose reason is a permission-park, unless the answer
    # names the standing decision it comes from (`--standing`, below).
    worker="${1:-}"
    instance="${2:-}"
    label="${3:-}"
    standing=""
    if [ "$#" -ge 4 ]; then
      shift 3
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --standing)
            [ "$#" -ge 2 ] || {
              echo "usage: fleet-attention.sh claim <worker> <instance-id> <label> [--standing <decision-id>]" >&2
              exit 2
            }
            [ -n "$2" ] || {
              echo "fleet-attention: --standing takes a standing decision's id; an empty one names nothing" >&2
              exit 2
            }
            standing=$2
            shift 2
            ;;
          *)
            echo "usage: fleet-attention.sh claim <worker> <instance-id> <label> [--standing <decision-id>]" >&2
            exit 2
            ;;
        esac
      done
    fi
    if [ -z "$worker" ] || [ -z "$instance" ] || [ -z "$label" ]; then
      echo "usage: fleet-attention.sh claim <worker> <instance-id> <label> [--standing <decision-id>]" >&2
      exit 2
    fi
    if [ -n "$standing" ] && ! valid_field "$standing"; then
      printf '%s\n' "fleet-attention: refusing malformed standing-decision id '$(sanitize_printable "$standing" "(unprintable id)")'" >&2
      exit 2
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    if ! valid_field "$instance"; then
      printf '%s\n' "fleet-attention: refusing malformed instance id '$(sanitize_printable "$instance" "(unprintable instance)")'" >&2
      exit 2
    fi
    if ! valid_text "$label"; then
      echo "fleet-attention: refusing a label with a control byte, an embedded tab/newline, or over-length text" >&2
      exit 2
    fi
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    acquire_lock || exit 2
    if [ ! -f "$store" ]; then
      release_lock
      printf '%s\n' "fleet-attention: no answerable fork for worker '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 3
    fi
    # Validation pass: locate the worker's row and decide the outcome. `matched`
    # is the exact option label the answer resolves to (by label, not position),
    # empty on any refusal; the code names the refusal for the diagnostic. The
    # claimed-label field (11) is captured in the matched block because $11 is not
    # addressable in END. String-forced comparisons (see upsert_row) so numeric
    # -looking handles/ids never numerically alias.
    # w and iid ride `-v` (their valid_field grammar excludes backslash, so no
    # escape processing can alter them); the free-text label rides ENVIRON so a
    # backslash in a label neither misjudges membership nor is escape-mangled.
    cl_verdict=$(FA_LBL="$label" awk -F "$TAB" -v w="$worker" -v iid="$instance" -v perm="${standing:+1}" '
      ($1 "") == (w "") {
        found = 1; st = $3; f9 = ($9 ""); f10 = ($10 ""); opts = $8
        cl = (NF >= 11 ? ($11 "") : "")
        cmd = (NF >= 12 ? ($12 "") : "")
      }
      END {
        lbl = ENVIRON["FA_LBL"]
        if (!found || st != "awaiting-input") { print "REFUSE\tno-fork\t\t"; exit }
        if (f9 ~ /^permission/) {
          # An answer that names no standing decision is refused exactly as it
          # always was: the harness permission gate stays the human`s, and the
          # named rule is the operator`s own written answer, never the tower`s
          # judgment (tower-comms REQ-E1.10, D-12).
          if (perm != "1") { print "REFUSE\tpermission\t\t"; exit }
          # Only the bare marker. A future `permission:<something>` variant is
          # not a shape this re-match has been reasoned about, so it refuses.
          if (f9 != "permission") { print "REFUSE\tpermission\t\t"; exit }
          # The record must carry the command field the hook captured; a record
          # with the marker and no command reaches the operator rather than
          # being matched from any other text on the row (REQ-E1.8).
          if (cmd == "" || cmd == "-") { print "REFUSE\tno-command\t\t"; exit }
          if (f10 != (iid "")) { print "REFUSE\tstale\t\t"; exit }
          # `-` is the placeholder the permission writer reserves field 11 with,
          # so it reads as unclaimed here and only here; on a fork the field is
          # written by this verb alone and any value means answered.
          if (cl != "" && cl != "-") { print "REFUSE\tclaimed\t\t"; exit }
        } else {
          # `--standing` names a permission answer and nothing else: applying a
          # written rule to an answerable fork would be the tower deciding.
          if (perm == "1") { print "REFUSE\tnot-permission\t\t"; exit }
          if (f9 != "fork") { print "REFUSE\tno-fork\t\t"; exit }
          if (f10 != (iid "")) { print "REFUSE\tstale\t\t"; exit }
          if (cl != "") { print "REFUSE\tclaimed\t\t"; exit }
          cmd = ""
        }
        n = split(opts, a, "|"); matched = ""
        # String-force (see fork opt_check): a bare `a[i] == lbl` compares numeric
        # -looking labels numerically, so `01` would match option `1` (a label
        # outside the set answered as if inside it, or the wrong option resolved).
        for (i = 1; i <= n; i++) if ((a[i] "") == (lbl "")) matched = a[i]
        if (matched == "") { print "REFUSE\tbad-label\t\t"; exit }
        print "OK\t\t" matched "\t" cmd
      }' "$store") || {
      # An OPERATIONAL failure (the store exists but could not be read), not a
      # semantic refusal: exit 2, matching upsert_row/clear's fs/lock/read/write
      # convention, so a caller (fleet-decision.sh) distinguishes "store I/O
      # broke, nothing consumed, retry may help" (2) from "the answer does not
      # apply" (3). A genuinely ABSENT store is the separate exit-3 no-fork case
      # above (no rows means no answerable fork, a real refusal).
      release_lock
      echo "fleet-attention: could not read the store to evaluate the claim" >&2
      exit 2
    }
    # Split the three tab-delimited verdict fields with pure PARAMETER EXPANSION,
    # not `printf | awk` — the parse needs no store access, so keeping subprocesses
    # (three awk + three printf) out of the held critical section shrinks lock hold
    # time under high-frequency answering. An IFS=TAB `read` is unusable here: TAB
    # is IFS-whitespace, so it would collapse the empty middle field of the OK
    # verdict (`OK<TAB><TAB>label`); `%%`/`#` expansion preserves empty fields.
    cl_status=${cl_verdict%%"$TAB"*}
    cl_rest=${cl_verdict#*"$TAB"}
    cl_code=${cl_rest%%"$TAB"*}
    cl_rest=${cl_rest#*"$TAB"}
    cl_matched=${cl_rest%%"$TAB"*}
    cl_cmd=${cl_rest#*"$TAB"}
    if [ "$cl_status" != OK ]; then
      release_lock
      case $cl_code in
        permission)
          echo "fleet-attention: refusing to answer a permission-park record — the harness permission gate stays the human's, and an answer from a rule must name the standing decision it comes from (--standing)" >&2
          ;;
        not-permission)
          echo "fleet-attention: refusing --standing on a record that is not a permission-park; a written rule answers permission prompts and nothing else" >&2
          ;;
        no-command)
          echo "fleet-attention: refusing to match a permission record that carries no command field; it reaches the operator instead" >&2
          ;;
        stale)
          echo "fleet-attention: refusing a stale answer (instance id does not match the current fork)" >&2
          ;;
        claimed)
          echo "fleet-attention: fork already answered (first-answer-wins); this answer is a no-op" >&2
          ;;
        bad-label)
          echo "fleet-attention: refusing an answer whose label is not in the fork's option set" >&2
          ;;
        *)
          echo "fleet-attention: no answerable fork with that instance id for the worker" >&2
          ;;
      esac
      exit 3
    fi
    # The channel's OWN re-match (tower-comms REQ-E1.10, D-12). The caller
    # having matched is not what admits the answer: this boundary resolves the
    # named decision itself, confirms it is of the standing kind, and re-runs
    # the match against the PARKED command — the record's own field 12, never
    # anything the caller passed. It runs inside the held lock so a decision
    # revoked between the check and the close cannot slip through; the queue's
    # `match` is a lock-free read, so the two locks never nest.
    #
    # The rule store belongs to the tower-comms queue, which is a feature above
    # this core capability: an install without it degrades to the behaviour
    # this channel shipped with — every permission-park refused — rather than
    # falling open.
    if [ -n "$standing" ]; then
      TQ="$script_dir/tower-queue.sh"
      if [ ! -x "$TQ" ]; then
        release_lock
        echo "fleet-attention: cannot resolve a standing decision (scripts/tower-queue.sh is absent); refusing the answer" >&2
        exit 3
      fi
      # The command goes on STDIN, not in argv: /proc/<pid>/cmdline is readable
      # by every local user, and a permission prompt's command line is exactly
      # where a credential turns up.
      _mrc=0
      printf '%s\n' "$cl_cmd" | "$TQ" match --decision "$standing" --command - >/dev/null || _mrc=$?
      if [ "$_mrc" != 0 ]; then
        release_lock
        # An operational failure from the queue is not a policy refusal, and
        # telling the operator their rule does not cover the command when the
        # store would not read sends them to rewrite a rule that is fine.
        if [ "$_mrc" = 1 ]; then
          echo "fleet-attention: the named standing decision does not admit the parked command; refusing the answer" >&2
        else
          printf '%s\n' "fleet-attention: could not resolve the named standing decision (tower-queue match exit $_mrc); refusing the answer" >&2
        fi
        exit 3
      fi
    fi
    # Close pass: stamp the winning label into field 11 for the worker's row
    # only, every other row byte-identical. Copy-filter-rename so a reader never
    # sees a torn store (the clear/upsert discipline). These are all OPERATIONAL
    # failures AFTER a successful validation (mktemp / awk write / mv) — exit 2,
    # the script's fs/lock/write convention, never the semantic-refusal 3.
    st_tmp=$(mktemp "$attn_dir/.state.XXXXXX") || {
      release_lock
      exit 2
    }
    cl_tmp=$st_tmp
    cl_rc=0
    # The winning label rides ENVIRON (not `-v`): it is written verbatim into
    # field 11, so escape processing must not alter it (an unescaped `-v` value
    # could inject a tab and tear the record).
    FA_LBL="$cl_matched" awk -F "$TAB" -v OFS="$TAB" -v w="$worker" '
      # NF is pinned to 11, except on a permission record (12 fields: the
      # captured command rides field 12 and truncating it would strand the
      # answered row with no command the answer can be audited against).
      ($1 "") == (w "") { $11 = ENVIRON["FA_LBL"]; NF = (NF > 11 ? 12 : 11); print; next }
      { print }
    ' "$store" >"$cl_tmp" || cl_rc=2
    if [ "$cl_rc" = 0 ]; then
      mv -f "$cl_tmp" "$store" || cl_rc=2
    fi
    [ "$cl_rc" = 0 ] || rm -f "$cl_tmp" 2>/dev/null
    st_tmp=""
    release_lock
    if [ "$cl_rc" != 0 ]; then
      echo "fleet-attention: failed to record the claim (store write failed)" >&2
      exit "$cl_rc"
    fi
    # Print the canonical matched label (the exact option), so the caller relays
    # the label the record actually carries, not the raw argument spelling.
    printf '%s\n' "$cl_matched"
    exit 0
    ;;

  clear)
    worker="${1:-}"
    clr_if=0
    clr_scope=""
    clr_state=""
    clr_stamp=""
    case $# in
      1) ;;
      5)
        [ "$2" = --if-row ] || worker=""
        clr_if=1
        clr_scope=$3
        clr_state=$4
        clr_stamp=$5
        ;;
      *) worker="" ;;
    esac
    if [ -z "$worker" ]; then
      echo "usage: fleet-attention.sh clear <worker> [--if-row <scope> <state> <stamp>]" >&2
      exit 2
    fi
    if [ "$clr_if" = 1 ]; then
      case $clr_stamp in
        "" | *[!0-9]*)
          echo "fleet-attention: refusing a malformed --if-row stamp" >&2
          exit 2
          ;;
      esac
      if ! valid_field "$clr_scope"; then
        echo "fleet-attention: refusing a malformed --if-row scope" >&2
        exit 2
      fi
      if [ "$clr_state" != awaiting-input ] && ! valid_heartbeat_state "$clr_state"; then
        echo "fleet-attention: refusing a malformed --if-row state" >&2
        exit 2
      fi
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-attention: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")'" >&2
      exit 2
    fi
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    store="$attn_dir/state"
    # Absent store → nothing to clear (idempotent), no lock, no home creation.
    # A guarded clear has no row to match there, which is its refusal.
    if [ ! -f "$store" ]; then
      [ "$clr_if" = 1 ] && exit 3
      exit 0
    fi
    acquire_lock || exit 2
    if [ "$clr_if" = 1 ]; then
      # The worker must hold exactly the judged row: a duplicate left by
      # external corruption, even an identical one, is never cleared on a
      # verdict about one row, and no row at all is a refusal too.
      clr_match=$(awk -F "$TAB" -v w="$worker" -v sc="$clr_scope" -v st="$clr_state" -v ts="$clr_stamp" '
        ($1 "") == (w "") { n++; if (($2 "") != (sc "") || ($3 "") != (st "") || ($4 "") != (ts "")) bad = 1 }
        END { print (n == 1 && !bad) ? "y" : "n" }' "$store") || {
        release_lock
        echo "fleet-attention: could not read the store to evaluate --if-row" >&2
        exit 2
      }
      if [ "$clr_match" != y ]; then
        release_lock
        exit 3
      fi
    fi
    clr_rc=0
    st_tmp=$(mktemp "$attn_dir/.state.XXXXXX") || {
      release_lock
      exit 2
    }
    clr_tmp=$st_tmp
    # String comparison (see upsert_row): a bare `$1 != w` would numerically
    # equate all-numeric handles (`1` == `01` == `1.0`) and clear the wrong row.
    awk -F "$TAB" -v w="$worker" '($1 "") != (w "")' "$store" >"$clr_tmp" || clr_rc=2
    if [ "$clr_rc" = 0 ]; then
      mv -f "$clr_tmp" "$store" || clr_rc=2
    fi
    [ "$clr_rc" = 0 ] || rm -f "$clr_tmp" 2>/dev/null
    st_tmp=""
    release_lock
    exit "$clr_rc"
    ;;

  render)
    # `--surface-provided` is accepted as a recognized no-op so a caller can pass
    # the advertised set uniformly to both render and queue. It does NOT suppress
    # render: the backend-capability contract scopes provides_attention_surface
    # deferral to the DECISION QUEUE only (the actionable surface), never the
    # status view — planwright's per-worker status is always available. Only
    # `queue` honors the signal.
    oc_key=""
    oc_live=$LIVENESS_DEFAULT
    oc_live_given=0
    only_worker=""
    while [ "$#" -gt 0 ]; do
      case $1 in
        --surface-provided) shift ;;
        --worker)
          [ "$#" -ge 2 ] || {
            echo "usage: fleet-attention.sh render --worker <worker>" >&2
            exit 2
          }
          valid_field "$2" || {
            printf '%s\n' "fleet-attention: render: refusing malformed worker handle '$(sanitize_printable "$2" "(unprintable worker)")'" >&2
            exit 2
          }
          only_worker=$2
          shift 2
          ;;
        --on-change | --liveness)
          [ "$#" -ge 2 ] || {
            echo "usage: fleet-attention.sh render [--surface-provided] [--on-change <key> [--liveness <seconds>]]" >&2
            exit 2
          }
          on_change_opts render "$1" "$2"
          shift 2
          ;;
        *)
          printf '%s\n' "fleet-attention: render: unknown flag '$(sanitize_printable "$1" "(unprintable flag)")'" >&2
          exit 2
          ;;
      esac
    done
    if [ "$oc_live_given" = 1 ] && [ -z "$oc_key" ]; then
      echo "fleet-attention: render: --liveness applies only with --on-change" >&2
      exit 2
    fi
    if [ -n "$only_worker" ] && [ -n "$oc_key" ]; then
      echo "fleet-attention: render: --worker does not combine with --on-change" >&2
      exit 2
    fi
    root=$(resolve_home) || exit 2
    store="$root/attention/state"
    [ -f "$store" ] || exit 0
    if [ -z "$oc_key" ]; then
      render_rows "$store" seconds "$only_worker" || exit 2
      exit 0
    fi
    # An unreadable store would render as an empty one and then pass for
    # unchanged on every later call; refuse it the way the plain render does.
    [ -r "$store" ] || {
      echo "fleet-attention: render: cannot read the attention store" >&2
      exit 2
    }
    view=$(render_rows "$store" bucket) || exit 2
    # Silence means "unchanged" here, so a fleet that just emptied says so.
    [ -n "$view" ] || view="no worker in the attention store"
    digest=$(printf '%s\n' "$view" | cksum)
    seen="$root/attention/render-seen.$oc_key"
    rows=$(grep -c . "$store")
    seen_skip "$seen" "$digest" "$oc_live" "$rows" && exit 0
    printf '%s\n' "$view" || exit 2
    seen_record "$seen" "$digest"
    exit 0
    ;;

  queue)
    surface_flag=0
    queue_out=list
    except=""
    oc_key=""
    while [ "$#" -gt 0 ]; do
      case $1 in
        --surface-provided)
          surface_flag=1
          shift
          ;;
        --on-change)
          [ "$#" -ge 2 ] || {
            echo "usage: fleet-attention.sh queue [--count|--tally|--items|--split] [--surface-provided] [--except <worker>]... [--on-change <key>]" >&2
            exit 2
          }
          on_change_opts queue "$1" "$2"
          shift 2
          ;;
        --count | --tally | --items | --split)
          [ "$queue_out" = list ] || {
            echo "fleet-attention: queue: --count, --tally, --items and --split are exclusive" >&2
            exit 2
          }
          queue_out=${1#--}
          shift
          ;;
        --except)
          [ "$#" -ge 2 ] || {
            echo "usage: fleet-attention.sh queue [--count|--tally|--items|--split] [--surface-provided] [--except <worker>]... [--on-change <key>]" >&2
            exit 2
          }
          valid_field "$2" || {
            echo "fleet-attention: queue: --except takes a worker handle" >&2
            exit 2
          }
          except="$except$2
"
          shift 2
          ;;
        *)
          printf '%s\n' "fleet-attention: queue: unknown flag '$(sanitize_printable "$1" "(unprintable flag)")'" >&2
          exit 2
          ;;
      esac
    done
    if suppressed; then
      echo "fleet-attention: a backend advertises provides_attention_surface; deferring the decision queue to it (planwright renders nothing)" >&2
      exit 0
    fi
    root=$(resolve_home) || exit 2
    store="$root/attention/state"
    # Actionable items only (awaiting-input); non-actionable signal suppressed.
    # Prefix each with a sort key: a priority weight (high<normal<low) and the
    # heartbeat timestamp, so the sort is priority-desc then oldest-waiting-first
    # (alarm rationalization). The worker handle (field 3 of the prefixed line,
    # the first field of $0) is a tertiary key so two decisions committed within
    # the same wall-clock second still order deterministically rather than by
    # sort's unspecified tie behavior. No store → no actionable items.
    sortable=""
    if [ -f "$store" ]; then
      sortable=$(awk -F "$TAB" '
        $3 == "awaiting-input" {
          w = ($5 == "high") ? 0 : ($5 == "low") ? 2 : 1
          print w "\t" $4 "\t" $0
        }
      ' "$store" | sort -t "$TAB" -k1,1n -k2,2n -k3,3)
    fi
    # Item count = the queue length that tracks the `## Awaiting input` count.
    if [ -z "$sortable" ]; then
      n=0
    else
      n=$(printf '%s\n' "$sortable" | grep -c .)
    fi
    if [ "$queue_out" = count ]; then
      printf '%s\n' "$n"
      exit 0
    fi
    if [ "$queue_out" != list ]; then
      # A store that cannot be read is an unknown split, never zero of each.
      if { [ -e "$store" ] || [ -L "$store" ]; } && { [ ! -f "$store" ] || [ ! -r "$store" ]; }; then
        echo "fleet-attention: queue: cannot read the attention store" >&2
        exit 2
      fi
      # A stream-json request row is a plain decide row (field 9 empty), told
      # by the question scripts/fleet-streamjson.sh writes for a permission
      # request, read whole; its worker-question rows stay the operator's.
      printf '%s\n' "$sortable" | FA_HINT=" - $STREAMJSON_ANSWER_HINT" FA_MODE=$queue_out awk -F "$TAB" '
        NF {
          r = $11 ""; q = $8 ""; h = ENVIRON["FA_HINT"]
          sj = r == "" && q ~ /^(OVERDUE )?permission request tool [^ ]+ req [^ ]+ - / \
            && length(q) > length(h) && substr(q, length(q) - length(h) + 1) == h
          if (r == "permission" || sj) a++
          else {
            o++
            item[o] = "item\t" $3 "\t" (q != "" ? q : r)
          }
        }
        END {
          if (ENVIRON["FA_MODE"] != "items") printf "operator\t%d\napprovals\t%d\n", o, a
          if (ENVIRON["FA_MODE"] != "tally") for (i = 1; i <= o; i++) print item[i]
        }'
      exit 0
    fi
    # A pending decision is never withheld under --on-change: one re-raised in
    # the same words renders exactly like the one before it, so no change
    # signal can tell them apart. Only the empty view is compared, and on the
    # whole queue before --except narrows it, so a hand-over never reads as
    # the queue emptying. No liveness line here: the status render carries
    # it. Without a store there is nothing to show and nothing to record.
    seen=""
    if [ -n "$oc_key" ] && [ -f "$store" ]; then
      [ -r "$store" ] || {
        echo "fleet-attention: queue: cannot read the attention store" >&2
        exit 2
      }
      seen="$root/attention/queue-seen.$oc_key"
      if [ "$n" = 0 ]; then
        # Silence means "unchanged" here, so a queue that just emptied says so.
        view="no decision awaiting input"
        digest=$(printf '%s\n' "$view" | cksum)
        seen_skip "$seen" "$digest" "" 0 && exit 0
        printf '%s\n' "$view" || exit 2
        seen_record "$seen" "$digest"
        exit 0
      fi
    fi
    # Leave out what THIS TURN has already put in front of the operator
    # (tower-comms REQ-A1.1). The caller names them: the tower loop's comms step
    # hands an item over and prints the worker it was homed on, and the render
    # that ends the same iteration would otherwise list that same question again
    # as though nobody had asked it.
    #
    # Caller-named rather than derived from the queue's store on purpose. The
    # store's delivery stamp never clears, so a row suppressed from it would
    # stay suppressed after the conversation holding it died — a pending human
    # decision invisible on the surface the default channel makes the operator
    # read. A flag naming what the caller itself just said cannot outlive the
    # turn that said it.
    #
    # Below `--count` on purpose: the count is the projection of the
    # `## Awaiting input` entries (the durable record), which a hand-over does
    # not change, and scripts/fleet-stats.sh reads it as exactly that. What a
    # delivery closes is one render's repetition, not the entry.
    if [ -n "$sortable" ] && [ -n "$except" ]; then
      before=$(printf '%s\n' "$sortable" | grep -c .)
      # A filter that fails keeps every row: repeating a question the turn
      # already asked is recoverable, hiding one the operator never saw is not.
      if narrowed=$(printf '%s\n' "$sortable" | FA_EXCEPT=$except awk -F "$TAB" '
        BEGIN { n = split(ENVIRON["FA_EXCEPT"], a, "\n"); for (k = 1; k <= n; k++) if (a[k] != "") seen[a[k] ""] = 1 }
        !(($3 "") in seen)
      '); then
        sortable=$narrowed
      else
        echo "fleet-attention: queue: the --except filter failed; showing every row" >&2
      fi
      if [ -z "$sortable" ]; then
        after=0
      else
        after=$(printf '%s\n' "$sortable" | grep -c .)
      fi
      if [ "$after" -lt "$before" ]; then
        echo "fleet-attention: queue: $((before - after)) row(s) left out — this turn has already handed them to the operator (--except)" >&2
      fi
      n=$after
    fi
    # Past this point the queue holds decisions, so the on-change record need
    # only differ from the empty view's digest, the one thing ever compared.
    if [ "$n" = 0 ]; then
      # An empty plain queue is silent; one narrowed to nothing by --except
      # said so on stderr.
      [ -z "$seen" ] || seen_record "$seen" pending
      exit 0
    fi
    now=$(now_epoch)
    # Sorted lines carry the two sort-key fields ahead of the stored fields. The
    # trailing vars read the additive fields: `reason` the 9th (fleet-hardening
    # Task 2 park / Task 4 fork marker / tower-comms permission marker), `iid`
    # the 10th, `claimed` the 11th (Task 4 fork) and `command_text` the 12th
    # (tower-comms D-12, the permission prompt's own command). They are empty for
    # a shipped decide row (8 fields → the vars read nothing, so the decide
    # branch below is byte-identical to before), carry the reason for a park row
    # (9 fields), the instance id and (once answered) the claimed label for a
    # fork row (10/11 fields), and all four for a permission record (12).
    # US-delimit the read. TAB is IFS-whitespace, so `read` collapses a run of
    # consecutive empty fields (a park row carries empty prio/q/def/opts with
    # only field 9 set) and would slide the reason into the priority slot,
    # dropping the fork-park `reason:` branch entirely. Translating the sort's
    # TAB delimiters to the US control byte (never a valid field byte) makes each
    # empty field survive the split — the fleet-attention-watch.sh do_pass idiom.
    us=$(printf '\037')
    printf '%s\n' "$sortable" | tr "$TAB" "$us" | while IFS="$us" read -r _w _tskey worker scope _state ts prio q def opts reason iid claimed command_text; do
      [ -n "$worker" ] || continue
      age="?"
      case $ts in
        "" | *[!0-9]* | 0?*) ;; # 0?* excludes a leading-zero ts: `$(( ))` would
        # read it as OCTAL — `010` miscounts (age = now-8) and `08`/`09` are an
        # invalid-octal error, FATAL under dash. Mirrors fleet-state.sh
        # read_counter / orchestrate-meta-select.sh read_bound; a corrupt ts
        # degrades to the "?" age below, never a wrong number or an abort.
        *) [ -n "$now" ] && age=$((now - ts)) ;;
      esac
      s_prio=$(sanitize_printable "$prio" "?")
      s_scope=$(sanitize_printable "$scope" "?")
      s_worker=$(sanitize_printable "$worker" "?")
      printf -- '- [%s] %s  (%s, waiting %ss)\n' "$s_prio" "$s_scope" "$s_worker" "$age"
      if [ "$reason" = fork ] && [ -n "$iid" ]; then
        # An answerable fork (Task 4, D-4): a structured decision the tower/human
        # answers BY LABEL. The `[ -n "$iid" ]` guard disambiguates from a park
        # whose free-text reason happens to be the literal `fork` (field 10 empty),
        # so only a genuine fork record (a non-empty instance id) renders here.
        # Surface the question, the recommendation (the `default` slot), the full
        # labeled option set, and the instance id the answer must match; once
        # answered, the claimed label (first-answer-wins).
        s_q=$(sanitize_printable "$q" "?")
        s_def=$(sanitize_printable "$def" "?")
        s_opts=$(sanitize_printable "$opts" "?")
        s_iid=$(sanitize_printable "$iid" "?")
        printf '    Q: %s\n' "$s_q"
        printf '    recommend: %s\n' "$s_def"
        printf '    options: %s\n' "$s_opts"
        printf '    instance: %s\n' "$s_iid"
        if [ -n "$claimed" ]; then
          s_claimed=$(sanitize_printable "$claimed" "?")
          printf '    answered: %s\n' "$s_claimed"
        fi
      elif [ "$reason" = permission ]; then
        # A permission record (tower-comms D-12): it carries the same question,
        # default and option set a `decide` row does, PLUS the command the
        # prompt asked about. Rendering it through the park branch below would
        # drop all four and leave the operator's decision queue saying only
        # `reason: permission`, which is less than the row carried before the
        # marker shipped.
        s_q=$(sanitize_printable "$q" "?")
        s_def=$(sanitize_printable "$def" "?")
        s_opts=$(sanitize_printable "$opts" "?")
        printf '    Q: %s\n' "$s_q"
        printf '    default: %s\n' "$s_def"
        printf '    options: %s\n' "$s_opts"
        if [ -n "$command_text" ] && [ "$command_text" != "-" ]; then
          # Rendered here as the store holds it. The ASCII-only rendering the
          # operator APPROVES against is tower-queue.sh's `next`, which owns the
          # redaction helper; this line is the status surface, not that gate.
          s_cmd=$(sanitize_printable "$command_text" "?")
          printf '    command: %s\n' "$s_cmd"
        fi
      elif [ -n "$reason" ]; then
        # A fork-park (Task 2): it carries the notification reason, not a labeled
        # option set. Surface the reason so the tower distinguishes a fork-park
        # from a permission / flailing decide.
        s_reason=$(sanitize_printable "$reason" "?")
        printf '    reason: %s\n' "$s_reason"
      else
        s_q=$(sanitize_printable "$q" "?")
        s_def=$(sanitize_printable "$def" "?")
        s_opts=$(sanitize_printable "$opts" "?")
        printf '    Q: %s\n' "$s_q"
        printf '    default: %s\n' "$s_def"
        printf '    options: %s\n' "$s_opts"
      fi
    done
    [ -z "$seen" ] || seen_record "$seen" pending
    exit 0
    ;;

  relay)
    [ "$#" = 0 ] || {
      echo "usage: fleet-attention.sh relay" >&2
      exit 2
    }
    root=$(resolve_home) || exit 2
    attn_dir="$root/attention"
    push_dir="$attn_dir/push"
    # Refused, never followed: the same screen `notify` applies before it writes
    # a marker. A redirect here would make this verb read out, and delete, files
    # this script never chose — and the loop calls it every iteration whatever
    # the configured channel is, so the redirect need not wait for a push.
    for rp in "$attn_dir" "$push_dir"; do
      if [ -L "$rp" ]; then
        printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rp" "(unprintable path)") is a symlink — refusing to read the pending set through a redirect" >&2
        exit 2
      fi
    done
    # Something other than a directory at the push path is not an empty queue:
    # `notify` cannot write a marker under it, so every push is being lost.
    if [ -e "$push_dir" ] && [ ! -d "$push_dir" ]; then
      printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$push_dir" "(unprintable path)") is not a directory; pending pushes are not reaching the operator — remove it to stop this report" >&2
      exit 2
    fi
    [ -d "$push_dir" ] || exit 0
    # This script runs noglob, and enumerating the pending set is the one place
    # that needs expansion. Expanded into "$@" and re-armed immediately, the
    # form the sibling sweeps use; every name is screened below before it is
    # used for anything.
    set +f
    # The directory stays QUOTED and only the `*` is bare, the form every
    # sibling sweep uses. Unquoted, a home carrying a space is word-split
    # before the glob runs, every word fails the `-f` screen below, and the
    # channel reports itself idle with markers still pending — the exact
    # failure the unlistable-directory branch below exists to rule out.
    set -- "$push_dir"/*
    set -f
    # Nothing pending costs no lock: the loop calls this every iteration on a
    # channel most trees never select, and an unconditional lock here would
    # serialize every other writer against an empty directory forever.
    # Anything at all in the set counts, not only regular files: an entry that
    # is not a marker holds a key `notify` refuses to dedupe against, so it has
    # to reach the report below rather than read as an idle channel.
    relay_pending=0
    for rp in "$@"; do
      [ -e "$rp" ] || [ -L "$rp" ] || continue
      relay_pending=1
      break
    done
    if [ "$relay_pending" = 0 ]; then
      # An existing-but-unreadable directory expands to nothing exactly as an
      # empty one does, so the two are told apart before the quiet exit: a
      # channel that has stopped working must not look like an idle one.
      if [ ! -r "$push_dir" ] || [ ! -x "$push_dir" ]; then
        printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$push_dir" "(unprintable path)") cannot be listed; pending pushes are not reaching the operator" >&2
        exit 2
      fi
      exit 0
    fi
    acquire_lock || exit 2
    relay_rc=0
    for rp in "$@"; do
      # An unmatched glob comes back as the literal pattern; a dotfile is the
      # seam's own `.push.XXXXXX` scratch, which is not a marker yet.
      if [ ! -f "$rp" ]; then
        if [ -e "$rp" ] || [ -L "$rp" ]; then
          printf '%s\n' "fleet-attention: relay: $(sanitize_printable "${rp##*/}" "(unprintable key)") is not a plain pending-push marker; remove it to stop this report" >&2
          relay_rc=2
        fi
        continue
      fi
      if [ -L "$rp" ]; then
        printf '%s\n' "fleet-attention: relay: $(sanitize_printable "${rp##*/}" "(unprintable key)") is a symlink, not a marker this seam wrote; remove it to stop this report" >&2
        relay_rc=2
        continue
      fi
      rk=${rp##*/}
      # A dotfile is the seam's own `.push.XXXXXX` scratch, mid-write under this
      # same lock's protection or orphaned by the trap; it is not a marker yet
      # and is nobody's business here.
      case $rk in
        .*) continue ;;
      esac
      # Otherwise the key grammar `notify` enforces on the same name, byte for
      # byte rather than loosely: one token of [A-Za-z0-9._-], no leading . or
      # -, at most 128 characters. A name outside it was not written here, so it
      # is named and left rather than read out to the operator.
      case $rk in
        *[!A-Za-z0-9._-]* | -* | "")
          printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") in the pending-push set does not carry a marker key; remove it to stop this report" >&2
          relay_rc=2
          continue
          ;;
      esac
      if [ "${#rk}" -gt 128 ]; then
        printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") is longer than a marker key; remove it to stop this report" >&2
        relay_rc=2
        continue
      fi
      # Verify-or-refuse before the read, the bar every other surface under this
      # home is held to: a marker somebody else can write is a line somebody
      # else chose to put on the operator's lock screen.
      # The mode/owner screen scripts/tower-queue.sh's check_private_file uses,
      # in the same form: the `-???------` pattern with its `@`/`.` tail admits
      # the ACL and xattr markers some platforms append, and refuses any group
      # or other bit. A marker somebody else can write is a line somebody else
      # chose to put on the operator's lock screen.
      # shellcheck disable=SC2012
      rmode=$(ls -ln "$rp" 2>/dev/null | awk 'NR == 1 { print $1 }')
      # shellcheck disable=SC2012
      rown=$(ls -ln "$rp" 2>/dev/null | awk 'NR == 1 { print $3 }')
      case $rmode in
        -???------ | -???------[@.]*) ;;
        *)
          printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") is not an owner-only file; remove it to stop this report" >&2
          relay_rc=2
          continue
          ;;
      esac
      if [ -z "$rown" ] || [ "$rown" != "$(id -u 2>/dev/null)" ]; then
        printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") is not owned by this user; remove it to stop this report" >&2
        relay_rc=2
        continue
      fi
      rtext=$(head -n 1 "$rp" 2>/dev/null) || rtext=""
      if [ -z "$rtext" ]; then
        # Cleared, because an empty marker holds its dedupe key against every
        # later push for that item; said out loud, because destroying a pending
        # push silently is the failure REQ-C1.11 forbids. The removal is
        # CHECKED, the same as the one below it: reporting a marker cleared
        # when it is still there repeats the same false report every iteration
        # and leaves its dedupe key held for good.
        if rm -f "$rp" 2>/dev/null; then
          printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") held no line to relay; it has been cleared and nothing was sent" >&2
        else
          printf '%s\n' "fleet-attention: relay: $(sanitize_printable "$rk" "(unprintable key)") held no line to relay and cannot be cleared; remove it to stop this report" >&2
        fi
        relay_rc=2
        continue
      fi
      # Removed BEFORE the line is printed. The reverse order would let a
      # crash between the two print a line whose marker is still pending, and
      # the operator would be woken about it twice by the next tower to step.
      if ! rm -f "$rp" 2>/dev/null; then
        printf '%s\n' "fleet-attention: relay: cannot clear $(sanitize_printable "$rk" "(unprintable key)") — not relaying it rather than relaying it on every step" >&2
        relay_rc=2
        continue
      fi
      printf 'push\t%s\t%s\n' \
        "$(sanitize_printable "$rk" "(unprintable key)")" \
        "$(sanitize_printable "$rtext" "(unprintable summary)")"
    done
    release_lock
    exit "$relay_rc"
    ;;

  notify)
    summary=""
    notify_key=""
    notify_key_given=0
    while [ "$#" -gt 0 ]; do
      case $1 in
        --key)
          [ "$#" -ge 2 ] || {
            echo "usage: fleet-attention.sh notify <summary> [--key <token>]" >&2
            exit 2
          }
          notify_key=$2
          notify_key_given=1
          shift 2
          ;;
        --*)
          printf '%s\n' "fleet-attention: notify: unknown flag '$(sanitize_printable "$1" "(unprintable flag)")'" >&2
          exit 2
          ;;
        *)
          # The summary is taken wherever it appears, so `--key K "text"` is
          # accepted as readily as `"text" --key K`; binding it to $1 before
          # the flag loop makes the first form blame the wrong token.
          [ -z "$summary" ] || {
            printf '%s\n' "fleet-attention: notify: takes one summary; got a second ('$(sanitize_printable "$1" "(unprintable argument)")')" >&2
            exit 2
          }
          summary=$1
          shift
          ;;
      esac
    done
    if [ -z "$summary" ]; then
      echo "usage: fleet-attention.sh notify <summary> [--key <token>]" >&2
      exit 2
    fi
    # The key names the thing being notified about, and on the `push` channel
    # it is also the marker's filename — so it is validated against a path-safe
    # grammar before it can name a file, never sanitized into one. Gated on
    # the flag having been given, not on the value: an explicit empty key is a
    # usage error, not a request for the keyless derivation.
    if [ "$notify_key_given" = 1 ]; then
      case $notify_key in
        *[!A-Za-z0-9._-]* | .* | -* | "")
          echo "fleet-attention: notify: refusing a malformed --key (one token of [A-Za-z0-9._-], not leading . or -)" >&2
          exit 2
          ;;
      esac
      [ "${#notify_key}" -le 128 ] || {
        echo "fleet-attention: notify: refusing a --key longer than 128 characters" >&2
        exit 2
      }
    fi
    [ -x "$RNC" ] || {
      printf '%s\n' "fleet-attention: notify: channel resolver '$RNC' is missing or not executable" >&2
      exit 2
    }
    channel=$("$RNC")
    nrc=$?
    if [ "$nrc" -ne 0 ]; then
      # A broken/hard-failed channel config: fail closed rather than guess a
      # channel. The resolver already diagnosed on stderr.
      printf '%s\n' "fleet-attention: notify: could not resolve the notification channel (resolver exit $nrc)" >&2
      exit "$nrc"
    fi
    # Sanitize the summary to a single control-free line before it reaches any
    # channel adapter (echo discipline + no record tearing).
    summary=$(sanitize_printable "$summary" "(empty)")
    case $channel in
      none)
        # Pull-only: nothing is pushed. The operator reads `queue` on demand.
        exit 0
        ;;
      statusline)
        # The native Claude Code statusLine surface (fleet-autonomy Task 8,
        # D-14) is PULL-shaped: Claude Code invokes scripts/fleet-statusline.sh
        # on its own schedule and that command renders the current derived stats
        # (scripts/fleet-stats.sh line). There is nothing to PUSH on an event, so
        # `notify` is a clean no-op for this channel — the operator sees the
        # stats via the status line, not a pushed message. (A no-op, not the
        # unreachable `*)` fail-closed below, because this IS a recognized
        # channel.)
        exit 0
        ;;
      push)
        # Session-relayed (tower-comms D-19, REQ-F1.6). This script owns no
        # transport for it: the only thing that can call Claude Code's
        # push-notification tool is a session, so the seam writes a pending-push
        # marker and the tower session relays it on its next step.
        #
        # One marker per key, written only when none is there: the dedupe is
        # structural (the filename IS the key) and it happens under the fleet
        # lock, so two towers notifying about the same item wake the operator
        # once. A keyless caller dedupes on the summary itself, hashed, so the
        # same sentence twice is still one marker.
        root=$(resolve_home) || exit 2
        if [ -z "$notify_key" ]; then
          # Derived, so a keyless caller still dedupes on what it is saying.
          # Checked rather than assumed: an empty substitution would collapse
          # every distinct keyless notification onto one marker named `k`, so
          # exactly one would ever reach the operator.
          notify_key=k$(printf '%s' "$summary" | cksum | awk '{ printf "%s.%s\n", $1, $2 }')
          case $notify_key in
            k[0-9]*.[0-9]*) ;;
            *)
              echo "fleet-attention: notify: cannot derive a dedupe key for a keyless push (is cksum present?)" >&2
              exit 2
              ;;
          esac
        fi
        attn_dir="$root/attention"
        push_dir="$attn_dir/push"
        acquire_lock || exit 2
        np_rc=0
        # Refused, never followed or narrowed in place: a redirect at either
        # level would send the operator's pending lock-screen text somewhere
        # this script did not choose, and the `chmod 0700` below would land on
        # the link's target rather than on the surface.
        for np_p in "$attn_dir" "$push_dir"; do
          if [ -L "$np_p" ]; then
            release_lock
            printf '%s\n' "fleet-attention: notify: $(sanitize_printable "$np_p" "(unprintable path)") is a symlink — refusing to write the pending-push marker through a redirect" >&2
            exit 2
          fi
        done
        if ! mkdir -p "$push_dir" 2>/dev/null || ! chmod 0700 "$push_dir" 2>/dev/null; then
          np_rc=2
        fi
        # The dedupe is the filename, so what is at that name has to be a
        # marker this seam could have written. A directory or a symlink planted
        # there would otherwise hold the key forever and every later push for
        # that item would report success while reaching nobody.
        if [ "$np_rc" = 0 ] && { [ -L "$push_dir/$notify_key" ] || { [ -e "$push_dir/$notify_key" ] && [ ! -f "$push_dir/$notify_key" ]; }; }; then
          release_lock
          printf '%s\n' "fleet-attention: notify: $(sanitize_printable "$push_dir/$notify_key" "(unprintable path)") is not a plain pending-push marker; refusing it rather than deduping against it" >&2
          exit 2
        fi
        if [ "$np_rc" = 0 ] && [ ! -e "$push_dir/$notify_key" ]; then
          np_tmp=$(mktemp "$push_dir/.push.XXXXXX" 2>/dev/null) || np_rc=2
          if [ "$np_rc" = 0 ]; then
            if printf '%s\n' "$summary" >"$np_tmp" 2>/dev/null \
              && chmod 0600 "$np_tmp" 2>/dev/null \
              && mv -f "$np_tmp" "$push_dir/$notify_key" 2>/dev/null; then
              np_tmp=""
            else
              rm -f "$np_tmp" 2>/dev/null || true
              np_tmp=""
              np_rc=2
            fi
          fi
        fi
        release_lock
        [ "$np_rc" = 0 ] || echo "fleet-attention: notify: failed to write the pending-push marker" >&2
        exit "$np_rc"
        ;;
      editor-toast)
        # Drop a timestamped line to a file the editor tails. Serialize the
        # append through the Task 9 lock so concurrent notifies never interleave.
        root=$(resolve_home) || exit 2
        attn_dir="$root/attention"
        toasts="$attn_dir/toasts"
        acquire_lock || exit 2
        nt_rc=0
        if ! mkdir -p "$attn_dir" 2>/dev/null; then
          nt_rc=2
        fi
        if [ "$nt_rc" = 0 ]; then
          ts=$(now_epoch)
          [ -n "$ts" ] || ts=0
          printf '%s\t%s\n' "$ts" "$summary" >>"$toasts" || nt_rc=2
        fi
        release_lock
        [ "$nt_rc" = 0 ] || echo "fleet-attention: notify: failed to write the editor-toast file" >&2
        exit "$nt_rc"
        ;;
      tmux-popup)
        # tmux display-message interprets `#{...}`/`#(...)` FORMAT specifiers,
        # and `#(cmd)` runs a shell command — so untrusted text must never reach
        # it as a format. Neutralize by stripping `#` before the push. Best
        # effort: with no attached server the item still lives in the queue.
        if command -v tmux >/dev/null 2>&1 && [ -n "${TMUX:-}" ]; then
          tmux_msg=$(printf '%s' "$summary" | tr -d '#')
          tmux display-message -- "$tmux_msg" 2>/dev/null || true
        else
          echo "fleet-attention: notify: tmux-popup channel selected but no attached tmux server; the item remains in the decision queue" >&2
        fi
        exit 0
        ;;
      os-notify)
        # Pass the summary as ARGV data, never interpolated into a script string
        # (no AppleScript-string / shell injection). Best effort per platform.
        if command -v notify-send >/dev/null 2>&1; then
          notify-send -- "$summary" 2>/dev/null || true
        elif command -v osascript >/dev/null 2>&1; then
          osascript -e 'on run argv' -e 'display notification (item 1 of argv)' \
            -e 'end run' -- "$summary" >/dev/null 2>&1 || true
        else
          echo "fleet-attention: notify: os-notify channel selected but neither notify-send nor osascript is present; the item remains in the decision queue" >&2
        fi
        exit 0
        ;;
      *)
        # resolve-notification-channel.sh only ever prints a validated enum, so
        # this is unreachable in practice; fail closed rather than silently drop.
        printf '%s\n' "fleet-attention: notify: resolver returned an unrecognized channel '$(sanitize_printable "$channel" "(unprintable channel)")'" >&2
        exit 2
        ;;
    esac
    ;;

  *)
    printf '%s\n' "fleet-attention: unknown command '$(sanitize_printable "$cmd" "(unprintable command)")' (heartbeat|decide|fork|claim|park|permission|clear|render|queue|notify|relay)" >&2
    exit 2
    ;;
esac
