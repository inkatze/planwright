#!/bin/sh
# fleet-state.sh — the CROSS-SPEC fleet-coordination-state home, its worker/
# scope registry store, and the named concurrency-control primitive the fleet
# consumes (orchestration-fleet Task 9; D-11, REQ-D1.6, REQ-A1.6).
#
# WHERE (D-11). Fleet coordination state spans specs — the worker/scope
# registry the attention surface reads (Task 12), the fleet-level concurrency
# accounting (Task 6), and any meta-tower bookkeeping — so it cannot live under
# any one spec dir. It resolves through the ${CLAUDE_PLUGIN_DATA} chain (the
# version-stable per-plugin data home, `~/.claude/plugins/data/<id>/`), with the
# writer-mode fallback the overlay resolvers use, under a `fleet/` leaf:
#   1. $PLANWRIGHT_FLEET_STATE_DIR   explicit override (operator/test knob),
#                                    trusted verbatim (mirrors the sibling's
#                                    PLANWRIGHT_ORCH_STATE_DIR).
#   2. $CLAUDE_PLUGIN_DATA/fleet     plugin mode: the plugin-data id IS the
#                                    per-plugin namespace, and it is update-stable
#                                    (distinct from the versioned install root),
#                                    so the home survives a plugin-version change.
#   3. <claude-dir>/planwright/<name>/fleet   writer mode: the namespace is the
#                                    plugin manifest `name`, charset-validated
#                                    before it reaches a path. <claude-dir> is
#                                    $CLAUDE_DIR else $HOME/.claude.
# This is DELIBERATELY DISTINCT from the sibling's PER-spec orchestration runtime
# state (D-11): orchestration-concurrency ships its advisory lock spec-dir-local
# (`<spec-dir>/.orchestrate.lock`) and its dispatch markers per spec in the
# repository (orchestrate-marker-home.sh), and the per-spec effective-backend
# failover record sits spec-locally beside the checkout-local marker copy — NOT
# here. The spec-local lock home is the sibling's decision (confirmed against
# orchestrate-lock.sh), not re-decided here;
# this store never writes into a spec's `.orchestrate/` dir. The two homes
# differ because their state has different scope (cross-spec vs per-spec).
#
# THE NAMED PRIMITIVE. Because the cross-spec store is read by the attention
# surface (Task 12) while the meta-tower's fleet-bound accounting (Task 6)
# writes it, this script exposes a named cross-spec advisory lock at
# `<root>/.fleet.lock`. The MECHANISM is not this script's: every take and
# every release goes through scripts/lock-lib.sh, the one lock primitive in the
# tree, whose header carries the design and the measurements behind it. What
# stays here is the NAME and the guarantee — concurrent registry writes are
# serialized (no torn record) and the fleet-bound check-and-increment cannot
# over-count (no two towers exceed the bound). `lock`/`unlock` expose the lock
# for consumers with their own critical sections; `register`/`bound-incr`/
# `bound-decr` are the built-in consumers. The bound VALUE and policy are
# Task 6's.
#
# THE EXPOSED LOCK'S TOKEN CROSSES THE PROCESS BOUNDARY. `lock` PRINTS the
# token; `unlock <token>` hands it back, and the unlink happens only while the
# link is still that token's — so a caller returning after its lock was cleared
# cannot delete the CURRENT holder's lock. A caller passing `--owner-pid` names
# the process the hold belongs to, and the hold is then broken as soon as that
# process is gone; one that names nobody takes a DETACHED hold, which nothing
# breaks on its own. A tokenless `unlock` is still accepted and is still
# unconditional, because it has two jobs the token path cannot do: it is the
# operator's escape hatch for a detached hold whose owner crashed, and it is the
# in-place upgrade path for a lock left as a DIRECTORY by the retired `mkdir`
# shape.
#
# STALENESS IS OWNER-PROCESS ABSENCE, NEVER AGE. An age is wrong in both
# directions: it breaks a LIVE lock held longer than the threshold, and it
# leaves a DEAD one standing for the threshold's whole span. A detached hold has
# no owning process to probe and so is never auto-broken — which is the other
# reason the tokenless `unlock` exists.
#
# RESERVATION vs SOURCE OF TRUTH. `bound-incr`/`bound-decr` are a same-instant
# RESERVATION primitive, not the authoritative fleet in-flight count. The
# authoritative count is the live git derivation the meta-tower selector
# (orchestrate-meta-select.sh) sums per step — level-triggered and self-healing,
# so it never leaks across a tower crash; that selector reads only the git truth,
# never this counter. This counter's role is to close the window
# between a meta step deciding and that step materializing its
# branch/marker. It is NOT self-healing: a holder that crashes between
# `bound-incr` and `bound-decr` leaks its slot. The LOCK carries an owner token
# and is released by ownership; this COUNTER carries nothing of the kind, and
# its leak is still tracked in specs/_observations as
# fleet-bound-slot-leak. A consumer must not
# treat this counter as a durable occupancy tally; the git-derived count is what
# reconciles.
#
# REQ-F1.1 / REQ-A1.6 (parsed input is data, never an executed path; artifact
# data hygiene). The plugin-namespace `name` is grammar-validated (kebab charset,
# no traversal, no uppercase, ≤64) before it is interpolated into any path, so a
# hostile manifest name is a clean refusal, never an out-of-tree home. Worker and
# scope identifiers are validated against a declared field grammar before a
# record is written, so a traversal token, an embedded tab/newline, or a control
# character is refused rather than tearing the append-only registry.
#
# THE DISPATCH RECORD (fleet-lifecycle-closure Task 3; D-12, REQ-E1.2,
# REQ-D1.5). A record is what a close verb reads when the dispatching tower is
# gone, so it carries what closing a worker needs without its dispatcher:
#
#   <epoch> <worker> <scope> <owner> <backend> <state-dir> <death-handle> <name> <inbox>
#
# tab-separated, one per line, append-only, last record for a worker wins — so a
# seam that learns a column only after the launch supersedes its own earlier
# record rather than updating one in place.
#
# `name` and `inbox` are the worker session's observed name and its messaging
# socket's basename (fleet-messaging D-8). Registration knows neither, so
# `register` writes both as `-`; the session's own SessionStart hook fills them
# afterwards through `amend` (reached via fleet-register.sh), which copies the
# last record with only those two columns replaced. A worker whose hook never
# runs keeps the sentinels. Rows of seven columns (before these two) and three
# (before the owner) stay readable, and every reader tolerates all three.
#
# A RETIRED record is the first seven columns with an eighth, `closed`, appended
# by `retire` once the dispatch-record reconcile has positive death evidence for
# the worker. Nothing is deleted: the live row stays readable per handle, and a
# reader listing the live inventory skips a worker whose last row is closed.
#
# `state-dir` is the directory that IDENTIFIES the worker on disk, the one a
# close verb matches processes against, where a rung has one: the unit state
# directory on the two session-grade rungs, the worktree on the `/orchestrate`
# tmux rung, and absent on the rungs that keep no directory of their own
# (`/offload`'s tmux and print rungs). It is not the scratch-temp class of the
# coordination floor's resource table.
#
# `owner` is the dispatching tower's identity token (the presence surface's
# `identity`, or `mission-control:<program>` for a mission-control launch), so
# two towers are never confused for one another and a record's owner is
# attributable without inference.
#
# `death-handle` is the presence surface's own grammar — `process <pid>` or
# `tmux-window <session> <window>`, the latter followed by the issuing tmux
# server and the window's name where the writer pinned them
# (scripts/tmux-identity-lib.sh) — plus the literal `none` for a rung that
# spawns no process (the `print` rung: REQ-D1.8 exempts it from reaping, and
# recording that fact is not the same as leaving the column blank). TWO READER
# OBLIGATIONS come with it. `none` is NOT an evidence class:
# fleet-death-evidence.sh takes `process` and `tmux-window` only and exits 2 on
# anything else, so a reader must branch on the value before consulting the
# predicate rather than passing it through. And the column as a whole is an
# untrusted HINT, not an instruction: this store authenticates no caller (any
# process running as the operator can append), a bare pid carries no start-time
# anchor and so cannot be told from a recycled one, and a `tmux-window` pair can
# name a window that has since been reassigned. A destructive verb owes its own
# positive death evidence, self-target guard, and post-canonicalization
# containment check on top of whatever it reads here.
#
# An unsupplied optional field is written as `-`. No OPTIONAL field's grammar
# admits it, so absent is never confused with a value there; `worker` and `scope`
# share the older, more permissive `valid_field`, which does admit it, so a
# caller writing a literal `-` scope is indistinguishable from one that supplied
# none (fleet-register.sh writes exactly that for a scopeless dispatch, on
# purpose). A record predating this shape (three columns) still parses: its owner
# is absent, and a reader classifies it unknown-owner rather than attributing it
# to anyone. A MALFORMED field is a different case and is refused at write — a
# hostile token must not reach the store, and a reaper must never read a
# pseudo-evidence death handle (`timeout <n>`) the evidence predicate itself
# refuses (REQ-A1.7). Refusing rather than blanking makes the whole record fail,
# which is why fleet-register.sh, not this store, owns the per-field degrade that
# keeps a live worker's record from being lost to one bad column.
#
# Usage:
#   fleet-state.sh root                       resolve & print the fleet home.
#   fleet-state.sh lock [--owner-pid <pid>]   take the advisory lock and print
#                                             its token (0 held, 1 a holder has
#                                             it, 2 error). One attempt, no
#                                             waiting: the wait policy is the
#                                             caller's. With --owner-pid the
#                                             hold is that process's and is
#                                             broken once it is gone; without,
#                                             it is a detached hold.
#   fleet-state.sh unlock [<token>]           give the lock back. With a token,
#                                             the unlink happens only while the
#                                             link is still that token's (0
#                                             released or already free, 1 a
#                                             different holder has it and
#                                             nothing was removed, 2 the removal
#                                             failed). Without one the clear is
#                                             unconditional and also takes a
#                                             legacy `mkdir` lock DIRECTORY
#                                             (0 the path is clear, 2 it is not).
#                                             An empty token is refused (2),
#                                             never read as no token.
#   fleet-state.sh register <worker> <scope> [--if-changed | --heal]
#       [--owner <token>] [--backend <name>] [--state-dir <abs-dir>]
#       [--death-handle <handle>]             append a dispatch record.
#       --if-changed writes nothing when the worker's live record already
#       carries these fields. --heal writes only when the worker has no record,
#       or its last one is a retired record with other fields.
#   fleet-state.sh retire <worker> <scope> [the same field flags]
#                                             mark the worker's live record
#                                             closed, only while it still
#                                             carries exactly these fields.
#   fleet-state.sh amend <worker> [--name <name>]
#       [--inbox <basename> | --clear-inbox]
#                                             re-append the worker's last live
#                                             record with the named identity
#                                             columns replaced and every other
#                                             field, the epoch included, as it
#                                             was. --clear-inbox writes the
#                                             sentinel back, for a session
#                                             whose record names no socket. At least one flag; 3 when the
#                                             worker has no record or its last
#                                             one is retired; 2 when that
#                                             record is malformed. A row that
#                                             would not change is not written.
#   fleet-state.sh registry                  print the registry records:
#                                             nothing, exit 0, when no
#                                             registry exists yet; 2 when
#                                             one exists but cannot be read.
#   fleet-state.sh bound-incr <max>           check-and-increment the fleet
#                                             counter under the bound (0 granted
#                                             + new count on stdout, 1 at bound).
#   fleet-state.sh bound-decr                 release one slot (floors at 0).
#
# Exit codes: 0 success/granted; 1 a holder has the lock (`lock`), a different
#   holder has it (`unlock <token>`), or the bound is reached (`bound-incr`);
#   2 usage error, unresolvable home, refused hostile input, or a
#   filesystem/lock error (fail closed); 3 a conditional `register`, a
#   `retire`, or an `amend` found nothing to write.
#
# POSIX sh targeting the macOS + Linux support bar (bash 3.2 / BSD tooling), not
# strict POSIX: it deliberately uses `date +%s` plus mkdir/mktemp/awk, and it
# inherits lock-lib.sh's own dependencies (`ln -s`, `readlink`, `mv`, and a
# fractional `sleep`) through every verb that takes the lock. `readlink` is the
# sharp one, since acquires confirm with it and releases recognise their own
# with it; the library refuses at the first acquire when it is missing rather
# than reporting locks busy and leaking them. That refusal is at the lock, not
# here: `root`, `registry` and a tokenless `unlock` read no link target and keep
# working without it. No eval, no jq/fish/mise (REQ-K1.5). All input is treated
# as data. Pathname expansion is disabled (set -f): the script does no
# intentional globbing.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

TAB=$(printf '\t')
# The amend's lock budget in tries, PW_LOCK_SLEEP (lock-lib.sh) apart: a few
# seconds, where every other verb takes the library default.
AMEND_LOCK_TRIES=250

# The directory part of $0 without forking dirname: this script is on hot paths.
case $0 in
  */*) script_dir=${0%/*}/ ;;
  *) script_dir=./ ;;
esac
script_dir=$(cd "$script_dir" && pwd) || exit 2

# The canonical echo-discipline sanitizer (doctrine/security-posture.md): every
# untrusted value (a caller's argv, a parsed manifest name) is stripped of C0/DEL
# before it reaches a diagnostic, so an embedded escape sequence can't drive the
# terminal or corrupt a log. Sourced as the sibling command scripts do
# (spec-validate.sh, spec-walkthrough.sh); a missing helper is a broken install.
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "fleet-state.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

# The one advisory-lock primitive for the script layer. Sourced the same
# way, and a missing one is the same broken install.
# shellcheck source=scripts/lock-lib.sh
. "$script_dir/lock-lib.sh"

# The overlay identifier charset (REQ-E1.2, REQ-A1.8), matching
# resolve-overlay-root.sh: a kebab token, no uppercase, no traversal segments,
# no leading dash, at most 64 chars. Used for the plugin-namespace `name` that
# reaches a path.
valid_identifier() {
  vi_n=$1
  case $vi_n in
    "" | -* | *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#vi_n}" -le 64 ]
}

# The registry FIELD grammar for worker/scope identifiers (REQ-F1.1, REQ-A1.6):
# a conservative handle charset that excludes path separators (so a `.` or `..`
# dot-run is inert: with no slash it can never form a traversal path) and also
# rejects the bare `.`/`..` dot-runs outright (belt-and-suspenders: a `.`/`..`
# handle would still misdirect a per-worker path even without escaping), plus
# whitespace, tabs, newlines, and any control or shell-metacharacter — so a
# hostile field can neither escape a path nor tear the tab-delimited append-only
# record. Covers the backend worker handles the capability contract names
# (`window=<name>`, an agent id) and spec identifiers. Bounded to 128 chars.
valid_field() {
  vf_v=$1
  case $vf_v in
    "" | . | .. | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
  [ "${#vf_v}" -le 128 ]
}

# The OWNER-TOKEN grammar (REQ-D1.5, REQ-K1.4). The presence surface's tower
# identity is a session UUID or the composite `p<pid>.t<hash>.c<hash>`; both sit
# inside this conservative charset. The grammar is stated as a charset rather
# than as those two shapes so this store does not re-decide what a tower
# identity looks like — that is fleet-presence.sh's call — while still refusing
# whitespace, separators, control bytes, and a leading dash, none of which any
# identity shape produces and each of which would tear a record or misdirect a
# path built from it. Bounded to 128 chars, like every other field. A colon is
# admitted for the mission-control launcher's `mission-control:<program>`: it
# tears no tab-separated record, and no path is built from an owner token.
# `unknown-owner` is refused as a VALUE because it is the reader's classification
# for an absent one (fleet-status.sh). Sentinel and value namespaces have to be
# disjoint: if a caller could store the literal string, a forged record would be
# byte-identical to a genuinely unattributed one in the column a destructive verb
# reads, in both directions.
valid_owner() {
  vo_v=$1
  case $vo_v in
    "" | . | .. | unknown-owner | *[!A-Za-z0-9._:-]*) return 1 ;;
    -*) return 1 ;;
  esac
  [ "${#vo_v}" -le 128 ]
}

# The BACKEND grammar: a kebab rung name, lowercase, no leading dash, ≤64. The
# rung SET is the capability contract's (doctrine/backend-capability-contract.md)
# and is deliberately not enumerated here — a store that hard-codes it makes
# adding a rung a two-file change and drifts the moment it is missed. What this
# grammar owes is containment: no separator, no metacharacter, no control byte.
valid_backend() {
  vb_v=$1
  case $vb_v in
    "" | -* | *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#vb_v}" -le 64 ]
}

# The STATE-DIRECTORY grammar (REQ-K1.4). A close verb matches processes against
# this path, so it must be absolute (a relative path means something different
# in every cwd a later reader has) and free of a `..` segment (which would let a
# record name a directory outside the tree it claims). Control bytes, tabs, and
# newlines are refused: they would tear the record or drive the terminal of
# whoever renders it.
# The bare `/` is refused too: a close verb matching processes against it would
# match the operator's whole session. This is a SYNTACTIC check — it does not
# canonicalize, so a path through a symlink still reads as contained here. A
# consumer that acts destructively on this column owes its own post-realpath
# containment check; the store's job is to keep a torn or traversing value out,
# not to vouch for where the path really points.
valid_state_dir() {
  vsd_v=$1
  case $vsd_v in
    / | */../* | */.. | ../*) return 1 ;;
    /*) ;;
    *) return 1 ;;
  esac
  [ "${#vsd_v}" -le 4096 ] || return 1
  # Any C0 control byte or DEL, stripped: if the value changes, it carried one.
  [ "$(printf '%s' "$vsd_v" | tr -d '\000-\037\177')" = "$vsd_v" ]
}

# The tmux token charset fleet-death-evidence.sh validates against (no `:` or
# `/`), so a handle this store accepts is one that predicate can consume.
valid_tmux_token() {
  vtt_v=$1
  case $vtt_v in
    "" | -* | *[!A-Za-z0-9._@%-]*) return 1 ;;
  esac
  [ "${#vtt_v}" -le 128 ]
}

# The DEATH-HANDLE grammar, mirroring fleet-presence.sh's `is_handle` plus the
# `none` arm. A pseudo-evidence class (`timeout`, `silence`, `heartbeat`) is not
# an unrecognized value to be stored and puzzled over later — the evidence
# predicate refuses it outright (REQ-A1.7), so the store refuses it too, and a
# record can never hand a reaper a basis its own predicate would reject.
valid_death_handle() {
  vdh_v=$1
  case $vdh_v in
    none) return 0 ;;
    "process "*)
      vdh_pid=${vdh_v#process }
      case $vdh_pid in
        "" | 0* | *[!0-9]*) return 1 ;;
      esac
      [ "${#vdh_pid}" -le 10 ]
      ;;
    "tmux-window "*)
      # <session> <window>, then the issuing server (`<pid>.<start time>`)
      # and window name where the writer pinned them
      # (scripts/tmux-identity-lib.sh, not sourced here: every fixture
      # install of this store would need it; keep this in step with its
      # tmux_valid_server and tmux_valid_name).
      vdh_rest=${vdh_v#tmux-window }
      # shellcheck disable=SC2086 # the handle's tokens, split (globbing is off)
      set -- $vdh_rest
      case $# in
        2) ;;
        4)
          case $3 in
            *.*.* | .* | *. | *[!0-9.]*) return 1 ;;
            *.*) ;;
            *) return 1 ;;
          esac
          [ "${#3}" -le 40 ] && valid_tmux_token "$4" || return 1
          ;;
        *) return 1 ;;
      esac
      [ "$vdh_rest" = "$*" ] && valid_tmux_token "$1" && valid_tmux_token "$2"
      ;;
    *) return 1 ;;
  esac
}

# The NAME grammar: the worker field charset with the `-` sentinel and a
# leading dash refused, so a stored name is never mistaken for an absent one
# and never reads as an option. It is the narrowest of the screens a session
# name meets, so a name the session-name screen admits can still be refused
# here, and the row then keeps its sentinel.
valid_name() {
  vn_v=$1
  case $vn_v in
    "" | . | .. | -* | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
  [ "${#vn_v}" -le 128 ]
}

# The INBOX grammar: a socket basename, never a path (fleet-messaging.sh
# valid_inbox), with the sentinel and a leading dash refused.
valid_inbox() {
  vib_v=$1
  case $vib_v in
    "" | . | .. | -* | *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  [ "${#vib_v}" -le 128 ]
}

# resolve_root — print the fleet home per the D-11 chain, or fail (exit 2) when
# no arm is derivable (a fleet with no durable home is an error for a writer,
# unlike an absent overlay layer which is a normal state). The result is used
# verbatim by callers; an override is trusted as given.
resolve_root() {
  # 1. Explicit override, trusted verbatim.
  if [ -n "${PLANWRIGHT_FLEET_STATE_DIR:-}" ]; then
    printf '%s\n' "$PLANWRIGHT_FLEET_STATE_DIR"
    return 0
  fi
  # 2. Plugin mode: the plugin-data dir IS the update-stable per-plugin
  #    namespace; the fleet home is its `fleet/` leaf.
  if [ -n "${CLAUDE_PLUGIN_DATA:-}" ]; then
    printf '%s\n' "${CLAUDE_PLUGIN_DATA%/}/fleet"
    return 0
  fi
  # 3. Writer mode: derive the namespace from the manifest `name`.
  rr_claude_dir=""
  if [ -n "${CLAUDE_DIR:-}" ]; then
    rr_claude_dir="$CLAUDE_DIR"
  elif [ -n "${HOME:-}" ]; then
    rr_claude_dir="$HOME/.claude"
  fi
  if [ -n "$rr_claude_dir" ]; then
    rr_manifest="$rr_claude_dir/planwright/plugin.json"
    if [ -r "$rr_manifest" ]; then
      # Read the TOP-LEVEL "name" string, tracking brace depth so a nested
      # object's name (e.g. author.name) is never mistaken for the plugin name.
      # Mirrors resolve-overlay-root.sh's dependency-free manifest read (no jq,
      # REQ-K1.5); assumes the key/value sit on one line and string values carry
      # no literal braces (true for this manifest; full JSON parse out of scope).
      rr_name=$(awk '
        {
          line = $0
          while (match(line, /[{}]|"name"[ \t]*:[ \t]*"[^"]*"/)) {
            tok = substr(line, RSTART, RLENGTH)
            if (tok == "{") depth++
            else if (tok == "}") depth--
            else if (depth == 1 && val == "") {
              val = tok
              sub(/^"name"[ \t]*:[ \t]*"/, "", val)
              sub(/".*$/, "", val)
            }
            line = substr(line, RSTART + RLENGTH)
          }
        }
        END { if (val != "") print val }
      ' "$rr_manifest")
      if [ -n "$rr_name" ]; then
        if valid_identifier "$rr_name"; then
          printf '%s\n' "${rr_claude_dir%/}/planwright/$rr_name/fleet"
          return 0
        fi
        # A name that fails the charset is NEVER interpolated into a path
        # (REQ-F1.1): warn and treat the writer arm as underivable.
        printf '%s\n' "fleet-state: plugin manifest name '$(sanitize_printable "$rr_name" "(unprintable name)")' is not a valid identifier; refusing to build a fleet path from it" >&2
      fi
    fi
  fi
  printf '%s\n' "fleet-state: cannot resolve a cross-spec fleet home — set \$PLANWRIGHT_FLEET_STATE_DIR (explicit override) or \$CLAUDE_PLUGIN_DATA (plugin mode), or ensure a readable plugin manifest at <claude-dir>/planwright/plugin.json (writer mode; claude-dir is \$CLAUDE_DIR else \$HOME/.claude)" >&2
  return 2
}

# spin_acquire <lockpath> — the internal consumers' acquire (`register`,
# `bound-incr`, `bound-decr`): wait out a live holder for the library's default
# budget, so a registry append or a check-and-increment is never dropped under
# contention. The exposed `lock` verb keeps the caller's-policy contract instead
# and does not come through here.
#
# An exhausted budget is reported as a real error rather than as busy, because
# every caller treats it as one: proceeding without the lock is the lost update
# the lock exists to prevent, so there is nothing for a caller to decide.
spin_acquire() {
  pw_lock_acquire "$1"
  sa_rc=$?
  [ "$sa_rc" = 0 ] && return 0
  if [ "$sa_rc" = 1 ]; then
    printf '%s\n' "fleet-state: gave up acquiring $1 after contention" >&2
  fi
  return 2
}

# atomic_write <file> <value> — replace <file>'s contents with <value> via a
# same-dir temp + rename, so a concurrent reader never sees a torn file.
atomic_write() {
  aw_file=$1
  aw_val=$2
  # dirname, not ${aw_file%/*}: the latter is the empty string for a single-
  # leading-slash target (`/concurrency` → ""), breaking the same-dir mktemp.
  aw_dir=$(dirname "$aw_file")
  aw_tmp=$(mktemp "$aw_dir/.tmp.XXXXXX") || return 1
  if ! printf '%s\n' "$aw_val" >"$aw_tmp"; then
    rm -f "$aw_tmp"
    return 1
  fi
  if ! mv -f "$aw_tmp" "$aw_file"; then
    rm -f "$aw_tmp"
    return 1
  fi
  return 0
}

# append_registry_row <row> — copy-append-rename one row onto the registry
# under the caller's hold, so a concurrent reader sees only a complete file.
# Returns 0 or 2; the temp is left in reg_tmp for the exit trap to clear.
append_registry_row() {
  arr_rc=0
  reg_tmp=$(mktemp "$root/.registry.XXXXXX") || return 2
  if [ -f "$registry" ]; then
    cat "$registry" >"$reg_tmp" || arr_rc=2
  fi
  [ "$arr_rc" != 0 ] || printf '%s\n' "$1" >>"$reg_tmp" || arr_rc=2
  [ "$arr_rc" != 0 ] || mv -f "$reg_tmp" "$registry" || arr_rc=2
  [ "$arr_rc" = 0 ] || rm -f "$reg_tmp" 2>/dev/null
  reg_tmp=""
  return "$arr_rc"
}

# latest_record <registry> <worker> — the worker's last row, compared as
# strings (an all-numeric handle must not match `1e2`), or nothing.
latest_record() {
  [ -f "$1" ] || return 0
  awk -F'\t' -v w="$2" '($2 "") == (w "") { l = $0 } END { if (l != "") print l }' "$1"
}

# ROW_KIND: the awk function kind(), what a worker's last row is: `absent`,
# `live`, `closed`, or `torn` for one with no time or scope or of a width the
# store never wrote.
# shellcheck disable=SC2016 # an awk program: the $ names are awk's
ROW_KIND='
  function kind() {
    if (NF == 0) return "absent"
    if ($1 !~ /^[0-9]+$/ || length($1) > 18) return "torn"
    if ($3 !~ /^[A-Za-z0-9._=@:-]+$/ || $3 == "." || $3 == ".." || length($3) > 128) return "torn"
    if (NF == 8 && $8 == "closed") return "closed"
    return (NF == 3 || NF == 7 || NF == 9) ? "live" : "torn"
  }'

# record_state <row> <fields> — how a worker's last row stands against the
# six fields a caller would write: `absent`, `torn`, `live-same`, `live-other`,
# `closed-same` or `closed-other`. A three-column row predates the owner
# column and is never the same as anything written now.
record_state() {
  if [ -z "$1" ]; then
    printf 'absent\n'
    return 0
  fi
  # The fields arrive through the environment, not `-v`: awk processes escapes
  # in a -v value, and a state directory may carry a literal backslash.
  printf '%s\n' "$1" | RS_WANT=$2 awk -F'\t' "$ROW_KIND"'{
    if (kind() == "torn") { print "torn"; exit }
    have = $2
    for (i = 3; i <= 7; i++) have = have "\t" $i
    print kind() ((NF >= 7 && have == ENVIRON["RS_WANT"]) ? "-same" : "-other")
  }'
}

# read_counter <file> — print the integer at <file>, or 0 when absent/malformed.
# A leading-zero value (`08`, `010`) is malformed too: this script only ever
# writes canonical decimals, so a leading zero means a tampered/corrupt file.
# Left through, it reaches `$(( ))` as OCTAL — `08` aborts the arithmetic
# ("value too great for base"), which under `set -u` kills bound-incr/-decr
# mid-critical-section and LEAKS the lock; `010` silently miscounts (octal 8).
# So `0?*` (a zero followed by any char — but not the lone legit `0`) joins the
# malformed arm and normalizes to 0, matching the function's stated contract.
read_counter() {
  rc_file=$1
  rc_v=$(cat "$rc_file" 2>/dev/null) || rc_v=""
  case $rc_v in
    "" | *[!0-9]* | 0?*) printf '0\n' ;;
    *) printf '%s\n' "$rc_v" ;;
  esac
}

# ---------------------------------------------------------------------------
# Command dispatch
# ---------------------------------------------------------------------------
cmd="${1:-}"
if [ -z "$cmd" ]; then
  echo "usage: fleet-state.sh root|lock|unlock|register|retire|amend|registry|bound-incr|bound-decr [args]" >&2
  exit 2
fi

case $cmd in
  root)
    resolve_root
    exit $?
    ;;
  lock | unlock | register | retire | amend | registry | bound-incr | bound-decr) ;;
  *)
    # Reject an unknown command HERE, before resolving/creating the fleet home,
    # so a typo is a clean usage error (exit 2) that never materializes any
    # fleet-state artifacts (fail-closed / data hygiene, REQ-A1.6). Without this
    # the unconditional mkdir below would create the fleet home on a typo.
    printf '%s\n' "fleet-state: unknown command '$(sanitize_printable "$cmd" "(unprintable command)")' (root|lock|unlock|register|retire|amend|registry|bound-incr|bound-decr)" >&2
    exit 2
    ;;
esac

# Every command below needs the resolved home to exist. cmd is now guaranteed to
# be one of the commands above (unknown was rejected before this point).
root=$(resolve_root) || exit 2
# A home we create is owner-only from birth: `mkdir -p` alone takes the caller's
# umask, so a umask-002 host got 0775, and everything private underneath (the
# registry, the tower-comms surface) is only as private as the directory holding
# it. Consumers that verify their own surface refuse a widened parent, so the
# default has to be tight rather than merely documented. The umask is narrowed
# around the mkdir rather than chmod-ing after it: it is a builtin (so this
# still works where PATH carries no chmod), and it leaves no window in which the
# directory exists group-writable. A home that already exists is untouched —
# mkdir -p is a no-op on it, and its permissions are its owner's call, not ours
# to tighten underneath a deliberately shared one.
_prev_umask=$(umask)
umask 0077
_mkdir_rc=0
mkdir -p "$root" 2>/dev/null || _mkdir_rc=$?
umask "$_prev_umask"
if [ "$_mkdir_rc" != 0 ]; then
  printf '%s\n' "fleet-state: cannot create fleet home $root" >&2
  exit 2
fi
lock="$root/.fleet.lock"
registry="$root/registry"
counter="$root/concurrency"

# Release an internally-held lock on ANY exit path, including a signal
# (fleet-lifecycle-closure Task 3). Registration put the critical section on the
# INTERACTIVE dispatch path, where a Ctrl-C at the wrong instant would otherwise
# leave `.fleet.lock` standing and wedge every fleet writer behind it — and
# nothing breaks a detached hold on its own, so "until someone notices" is the
# whole duration. The library's own handlers are used rather than a local pair:
# this script has no other trap, and the release has to be armed BEFORE the
# first acquire, which is the one thing a caller can get wrong here.
#
# INT/TERM/HUP re-exit rather than returning: a handler that returns would
# RESUME the interrupted critical section with the lock gone, which is the lost
# update the lock exists to prevent. The release goes first in the EXIT handler,
# which is the library's contract for a caller with a trap of its own. SIGKILL
# stays unrecoverable here, but not for long: the internal holds name this
# process as owner, so the next acquire finds it gone and breaks the lock.
# The registry append's temp sits beside the registry until its rename lands;
# the periodic sweep writes through it, and a sweep is normally stopped by a
# signal, so the exit trap owns it as well as the lock.
reg_tmp=""
trap 'pw_lock_release_all; [ -z "$reg_tmp" ] || rm -f "$reg_tmp" 2>/dev/null' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
# A caller capturing stderr through a pipe can die first; the shell reporting a
# signalled child onto that pipe would then take a SIGPIPE, and an untrapped
# one ends this process without its exit trap, leaving the lock held.
trap 'exit 141' PIPE

case $cmd in
  lock)
    # The exposed one-shot primitive: caller's-policy exit contract (0/1/2),
    # matching orchestrate-lock.sh, so a budget of one attempt and no waiting.
    # Consumers with a custom critical section acquire here and release with
    # `unlock`.
    #
    # The hold outlives this process by design: the caller releases from a
    # LATER invocation, so this process's own pid says nothing about it. A
    # caller that names itself with --owner-pid gets a hold owned by that
    # process, which the next acquire breaks once it is gone, so a caller
    # killed mid-section does not wedge every fleet writer. A caller that
    # names nobody gets a DETACHED hold: there is then no pid whose absence
    # would prove the lock dead, and a liveness probe that guessed one would
    # break a lock whose owner is mid-critical-section.
    lk_owner=""
    if [ "$#" -gt 1 ]; then
      if [ "$2" != --owner-pid ] || [ "$#" -ne 3 ]; then
        printf '%s\n' "usage: fleet-state.sh lock [--owner-pid <pid>]" >&2
        exit 2
      fi
      case $3 in
        '' | 0* | ???????????* | *[!0-9]*)
          printf '%s\n' "fleet-state: --owner-pid must be a non-zero number, at most ten digits, with no leading zero" >&2
          exit 2
          ;;
      esac
      lk_owner=$3
    fi
    # Until the token has reached the caller, the exit handler gives the hold
    # back by token as well: the library hands it to its owner inside the
    # take, so the registry release alone no longer covers it. PW_LOCK_TOKEN is
    # set only once the lock is this call's.
    lk_handed=0
    trap '[ "$lk_handed" = 1 ] || [ -z "$PW_LOCK_TOKEN" ] || pw_lock_release_token "$lock" "$PW_LOCK_TOKEN" >/dev/null 2>&1; pw_lock_release_all' EXIT
    ta_rc=0
    if [ -n "$lk_owner" ]; then
      pw_lock_acquire_for "$lock" "$lk_owner" 1 || ta_rc=$?
    else
      pw_lock_acquire_detached "$lock" 1 || ta_rc=$?
    fi
    if [ "$ta_rc" = 0 ]; then
      # The library has already handed the hold to its owner, so no exit
      # handler here would release it: if the token cannot reach the caller,
      # this branch is the only thing that can, and a hold nobody can name is
      # what it prevents. SIGPIPE is ignored so a closed pipe fails the write
      # and lands here rather than ending this process first.
      trap '' PIPE
      if ! printf '%s\n' "$PW_LOCK_TOKEN"; then
        printf '%s\n' "fleet-state: could not hand back the lock token; releasing rather than leaving a hold nobody can name" >&2
        pw_lock_release_token "$lock" "$PW_LOCK_TOKEN" >/dev/null 2>&1 || :
        exit 2
      fi
      lk_handed=1
    fi
    exit $ta_rc
    ;;

  unlock)
    # The external half of the exposed primitive, releasing a lock a PREVIOUS
    # process took via `lock`.
    # The mode is the argument count, never the token's emptiness: a caller
    # passing a variable that came back empty must not get the unconditional
    # clear, which would delete whoever holds the lock now.
    if [ "$#" -gt 2 ]; then
      printf '%s\n' "usage: fleet-state.sh unlock [<token>]" >&2
      exit 2
    fi
    unlock_token="${2:-}"
    if [ "$#" -eq 2 ] && [ -z "$unlock_token" ]; then
      printf '%s\n' "fleet-state: unlock was given an empty token; refusing rather than clearing the lock unconditionally" >&2
      exit 2
    fi
    if [ "$#" -eq 2 ]; then
      # Ownership-verified: the unlink happens only while the link is still
      # this token's, so a caller returning after its hold was cleared leaves
      # the CURRENT holder's lock alone instead of deleting it.
      pw_lock_release_token "$lock" "$unlock_token"
      ul_rc=$?
      case $ul_rc in
        0) exit 0 ;;
        1)
          # Not this token's, which is two situations. Already gone is this
          # verb's own success condition and has been all along (a caller that
          # cannot tell a double release from a first one would have to track
          # state this store does not keep). Someone else holding it is the
          # clobber the token exists to prevent, so nothing is removed and the
          # caller is told.
          if [ -e "$lock" ] || [ -L "$lock" ]; then
            printf '%s\n' "fleet-state: $lock is held by another token now; nothing was released" >&2
            exit 1
          fi
          exit 0
          ;;
        *)
          printf '%s\n' "fleet-state: could not release $lock (it is still present after the removal; check its type and the parent directory's permissions)" >&2
          exit 2
          ;;
      esac
    fi
    # No token: the unconditional clear. This is the operator's escape hatch —
    # a detached hold has no owner to probe, so nothing else recovers one whose
    # caller crashed — and it is the in-place upgrade path, because it also
    # takes a lock left as a DIRECTORY by the retired `mkdir` shape, which
    # `rm -f` alone refuses.
    if ! pw_lock_break_force "$lock"; then
      # What is known here is only that the path is still there. WHY is not: a
      # regular file the clear refuses to guess about, or an `rm` that failed on
      # a perfectly ordinary lock symlink because the parent is not writable.
      # The diagnostic reports the observable condition rather than naming a
      # shape this branch never checked, which would send the operator to
      # inspect the wrong thing.
      printf '%s\n' "fleet-state: could not release $lock (it is still present after the removal; check its type and the parent directory's permissions)" >&2
      exit 2
    fi
    exit 0
    ;;

  register | retire)
    shift
    positional=0
    worker=""
    scope=""
    owner="-"
    backend="-"
    state_dir="-"
    death_handle="-"
    condition=""
    while [ "$#" -gt 0 ]; do
      case $1 in
        --if-changed | --heal)
          if [ "$cmd" = retire ] || { [ -n "$condition" ] && [ "$condition" != "$1" ]; }; then
            printf '%s\n' "fleet-state: $cmd: $1 does not combine with this call" >&2
            exit 2
          fi
          condition=$1
          shift
          ;;
        --owner | --backend | --state-dir | --death-handle)
          if [ "$#" -lt 2 ]; then
            printf '%s\n' "fleet-state: $cmd: $1 needs a value" >&2
            exit 2
          fi
          case $1 in
            --owner) owner=$2 ;;
            --backend) backend=$2 ;;
            --state-dir) state_dir=$2 ;;
            --death-handle) death_handle=$2 ;;
          esac
          shift 2
          ;;
        --*)
          printf '%s\n' "fleet-state: $cmd: unknown flag '$(sanitize_printable "$1" "(unprintable flag)")'" >&2
          exit 2
          ;;
        *)
          # Bind by POSITION COUNT, not by emptiness: an empty second argument
          # is a caller passing an unset variable, and letting the next token
          # slide into its slot would silently store a record under a scope the
          # caller never asked for instead of refusing.
          positional=$((positional + 1))
          case $positional in
            1) worker=$1 ;;
            2) scope=$1 ;;
            *)
              printf '%s\n' "fleet-state: $cmd: unexpected argument" >&2
              exit 2
              ;;
          esac
          shift
          ;;
      esac
    done
    if [ "$positional" -ne 2 ] || [ -z "$worker" ] || [ -z "$scope" ]; then
      printf '%s\n' "usage: fleet-state.sh register <worker> <scope> [--if-changed | --heal] [--owner <token>] [--backend <name>] [--state-dir <abs-dir>] [--death-handle <handle>]" >&2
      printf '%s\n' "       fleet-state.sh retire <worker> <scope> [--owner <token>] [--backend <name>] [--state-dir <abs-dir>] [--death-handle <handle>]" >&2
      exit 2
    fi
    # Validate EVERY field before any write (REQ-F1.1, REQ-A1.6, REQ-K1.4): a
    # hostile identifier is refused and nothing is written. The `-` sentinel
    # passes each arm untouched because no grammar admits it, so "absent" needs
    # no separate flag to distinguish it from a value.
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-state: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")' (must match ^[A-Za-z0-9._=@:-]{1,128}\$)" >&2
      exit 2
    fi
    if ! valid_field "$scope"; then
      printf '%s\n' "fleet-state: refusing malformed scope '$(sanitize_printable "$scope" "(unprintable scope)")' (must match ^[A-Za-z0-9._=@:-]{1,128}\$)" >&2
      exit 2
    fi
    if [ "$owner" != "-" ] && ! valid_owner "$owner"; then
      printf '%s\n' "fleet-state: refusing malformed owner token '$(sanitize_printable "$owner" "(unprintable owner)")' (must match ^[A-Za-z0-9._:-]{1,128}\$, no leading dash)" >&2
      exit 2
    fi
    if [ "$backend" != "-" ] && ! valid_backend "$backend"; then
      printf '%s\n' "fleet-state: refusing malformed backend '$(sanitize_printable "$backend" "(unprintable backend)")' (must match ^[a-z0-9-]{1,64}\$, no leading dash)" >&2
      exit 2
    fi
    if [ "$state_dir" != "-" ] && ! valid_state_dir "$state_dir"; then
      printf '%s\n' "fleet-state: refusing malformed state directory '$(sanitize_printable "$state_dir" "(unprintable state dir)")' (must be an absolute path with no '..' segment and no control bytes)" >&2
      exit 2
    fi
    if [ "$death_handle" != "-" ] && ! valid_death_handle "$death_handle"; then
      printf '%s\n' "fleet-state: refusing malformed death handle '$(sanitize_printable "$death_handle" "(unprintable death handle)")' (must be 'none', 'process <pid>', or 'tmux-window <session> <window>')" >&2
      exit 2
    fi
    spin_acquire "$lock" || exit 2
    # Stamp the record's time UNDER the lock, so it reflects when the record is
    # committed, not when register was invoked. Append order then matches
    # timestamp order (monotonic non-decreasing): without this, a caller that
    # captured its timestamp early and then blocked on the lock could append an
    # earlier timestamp after a later one under contention. On a bad clock read,
    # release the lock before failing closed.
    now=$(date +%s)
    case $now in
      "" | *[!0-9]*)
        pw_lock_release "$lock"
        printf '%s\n' "fleet-state: could not read a numeric timestamp" >&2
        exit 2
        ;;
    esac
    # The conditional forms decide against the worker's last row under the
    # same hold that appends, so two callers racing on one worker cannot both
    # see it missing. Exit 3 is "nothing to write": the store already says
    # what the caller would have written.
    want=$(printf '%s\t%s\t%s\t%s\t%s\t%s' "$worker" "$scope" "$owner" "$backend" \
      "$state_dir" "$death_handle")
    closing=""
    if [ -n "$condition" ] || [ "$cmd" = retire ]; then
      if ! cur=$(latest_record "$registry" "$worker"); then
        pw_lock_release "$lock"
        printf '%s\n' "fleet-state: could not read the registry" >&2
        exit 2
      fi
      cur=$(record_state "$cur" "$want")
      skip=0
      case $cmd/$condition/$cur in
        # A dispatch re-registering what is already live writes nothing; a
        # closed row is history, so the same fields after it are a new life.
        register/--if-changed/live-same) skip=1 ;;
        # A heal rebuilds a record that is missing, or a re-dispatch after a
        # retirement; it never overwrites a live one, whose own writer knows
        # more than the marker the heal read before taking this lock.
        register/--heal/live-* | register/--heal/closed-same | register/--heal/torn) skip=1 ;;
        # A retirement closes exactly the record its caller judged dead.
        retire//live-same) closing="$(printf '\t')closed" ;;
        retire//*) skip=1 ;;
      esac
      if [ "$skip" = 1 ]; then
        pw_lock_release "$lock"
        exit 3
      fi
    fi
    rc=0
    # A live record carries the two identity columns as the sentinel; a
    # retirement closes the first seven and needs neither.
    rec_tail="$closing"
    [ "$cmd" = retire ] || rec_tail="$TAB-$TAB-"
    append_registry_row "$now$TAB$want$rec_tail" || rc=2
    pw_lock_release "$lock"
    if [ "$rc" != 0 ]; then
      printf '%s\n' "fleet-state: failed to append the registry record" >&2
    fi
    exit "$rc"
    ;;

  amend)
    shift
    worker=""
    new_name=""
    new_inbox=""
    have_name=0
    have_inbox=0
    clear_inbox=0
    inbox_given=0
    while [ "$#" -gt 0 ]; do
      case $1 in
        --name | --inbox)
          if [ "$#" -lt 2 ]; then
            printf '%s\n' "fleet-state: amend: $1 needs a value" >&2
            exit 2
          fi
          case $1 in
            --name)
              new_name=$2
              have_name=1
              ;;
            --inbox)
              new_inbox=$2
              have_inbox=1
              inbox_given=1
              ;;
          esac
          shift 2
          ;;
        --clear-inbox)
          new_inbox=-
          have_inbox=1
          clear_inbox=1
          shift
          ;;
        --*)
          printf '%s\n' "fleet-state: amend: unknown flag '$(sanitize_printable "$1" "(unprintable flag)")'" >&2
          exit 2
          ;;
        *)
          if [ -n "$worker" ]; then
            printf '%s\n' "fleet-state: amend: unexpected argument" >&2
            exit 2
          fi
          worker=$1
          shift
          ;;
      esac
    done
    if [ "$clear_inbox" = 1 ] && [ "$inbox_given" = 1 ]; then
      printf '%s\n' "fleet-state: amend: --inbox and --clear-inbox do not combine" >&2
      exit 2
    fi
    if [ -z "$worker" ] || [ "$have_name$have_inbox" = 00 ]; then
      printf '%s\n' "usage: fleet-state.sh amend <worker> [--name <name>] [--inbox <basename> | --clear-inbox] (at least one)" >&2
      exit 2
    fi
    if ! valid_field "$worker"; then
      printf '%s\n' "fleet-state: refusing malformed worker handle '$(sanitize_printable "$worker" "(unprintable worker)")' (must match ^[A-Za-z0-9._=@:-]{1,128}\$)" >&2
      exit 2
    fi
    if [ "$have_name" = 1 ] && ! valid_name "$new_name"; then
      printf '%s\n' "fleet-state: refusing malformed session name '$(sanitize_printable "$new_name" "(unprintable name)")' (must match ^[A-Za-z0-9._=@:-]{1,128}\$, no leading dash)" >&2
      exit 2
    fi
    if [ "$have_inbox" = 1 ] && [ "$clear_inbox" = 0 ] && ! valid_inbox "$new_inbox"; then
      printf '%s\n' "fleet-state: refusing malformed inbox basename '$(sanitize_printable "$new_inbox" "(unprintable inbox)")' (must match ^[A-Za-z0-9._-]{1,128}\$, no leading dash)" >&2
      exit 2
    fi
    # The amend runs from a session's SessionStart hook, so it waits a bounded
    # few seconds for the lock rather than the default budget: a worker left
    # unaddressable beats a session start held behind a wedged holder.
    if ! pw_lock_acquire "$lock" "$AMEND_LOCK_TRIES"; then
      printf '%s\n' "fleet-state: amend: gave up waiting for the fleet lock" >&2
      exit 2
    fi
    if ! cur=$(latest_record "$registry" "$worker"); then
      pw_lock_release "$lock"
      printf '%s\n' "fleet-state: could not read the registry" >&2
      exit 2
    fi
    case $(printf '%s\n' "$cur" | awk -F'\t' "$ROW_KIND"'{ print kind() }') in
      absent | closed)
        pw_lock_release "$lock"
        exit 3
        ;;
      torn)
        pw_lock_release "$lock"
        printf '%s\n' "fleet-state: amend: the worker's last registry record is malformed; nothing written" >&2
        exit 2
        ;;
    esac
    # The new row is the last one with only the identity columns replaced,
    # the epoch kept: a reader comparing the two sees no other change. Older
    # arities are lifted to nine columns, their missing fields absent. The
    # replacement values reach awk through the environment, which, unlike a
    # -v value, is not escape-processed.
    amended=$(printf '%s\n' "$cur" | AM_HAVE_NAME=$have_name AM_NAME=$new_name \
      AM_HAVE_INBOX=$have_inbox AM_INBOX=$new_inbox awk -F'\t' '
      {
        for (i = 1; i <= 9; i++) f[i] = (i <= NF) ? $i : "-"
        if (ENVIRON["AM_HAVE_NAME"] == 1) f[8] = ENVIRON["AM_NAME"]
        if (ENVIRON["AM_HAVE_INBOX"] == 1) f[9] = ENVIRON["AM_INBOX"]
        row = f[1]
        for (i = 2; i <= 9; i++) row = row "\t" f[i]
        print row
      }')
    # A resumed session re-registering what is already recorded writes
    # nothing, as a no-change register does.
    if [ "$amended" = "$cur" ]; then
      pw_lock_release "$lock"
      exit 0
    fi
    rc=0
    append_registry_row "$amended" || rc=2
    pw_lock_release "$lock"
    if [ "$rc" != 0 ]; then
      printf '%s\n' "fleet-state: failed to append the amended registry record" >&2
    fi
    exit "$rc"
    ;;

  registry)
    # Read a consistent snapshot: writers rename atomically, so a cat is never
    # torn (read-during-write safe). Only an absent registry reads as empty;
    # anything else at the path that cannot be read fails, so no reader takes
    # an unreadable registry for one naming no worker.
    if [ ! -e "$registry" ] && [ ! -L "$registry" ]; then
      exit 0
    fi
    if [ ! -f "$registry" ]; then
      printf '%s\n' "fleet-state: could not read the registry: it is not a regular file" >&2
      exit 2
    fi
    cat "$registry" 2>/dev/null || {
      printf '%s\n' "fleet-state: could not read the registry" >&2
      exit 2
    }
    exit 0
    ;;

  bound-incr)
    max="${2:-}"
    case $max in
      "" | *[!0-9]*)
        printf '%s\n' "fleet-state: bound-incr needs a non-negative integer bound" >&2
        exit 2
        ;;
    esac
    spin_acquire "$lock" || exit 2
    cur=$(read_counter "$counter")
    if [ "$cur" -lt "$max" ]; then
      new=$((cur + 1))
      if atomic_write "$counter" "$new"; then
        pw_lock_release "$lock"
        printf '%s\n' "$new"
        exit 0
      fi
      pw_lock_release "$lock"
      printf '%s\n' "fleet-state: failed to write the fleet counter" >&2
      exit 2
    fi
    # At the bound: no slot granted (the caller must not dispatch another unit).
    pw_lock_release "$lock"
    printf '%s\n' "$cur"
    exit 1
    ;;

  bound-decr)
    spin_acquire "$lock" || exit 2
    cur=$(read_counter "$counter")
    if [ "$cur" -gt 0 ]; then
      new=$((cur - 1))
    else
      new=0
    fi
    if atomic_write "$counter" "$new"; then
      pw_lock_release "$lock"
      printf '%s\n' "$new"
      exit 0
    fi
    pw_lock_release "$lock"
    printf '%s\n' "fleet-state: failed to write the fleet counter" >&2
    exit 2
    ;;

  *)
    # Defensive fallback: unknown commands are already rejected before the fleet
    # home is created (first case above). This guards against the two command
    # lists drifting — a command added to the fall-through list but not handled
    # here fails loudly rather than silently no-op'ing.
    printf '%s\n' "fleet-state: unknown command '$(sanitize_printable "$cmd" "(unprintable command)")' (root|lock|unlock|register|retire|amend|registry|bound-incr|bound-decr)" >&2
    exit 2
    ;;
esac
