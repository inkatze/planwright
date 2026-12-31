# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # prog and script_dir are the sourcing script's; MC_FORMAT is read there
# mc-lib.sh — helpers mission control's runtime scripts share (sourced, never
# executed). The sourcing script sets `prog` and `script_dir` and has sourced
# echo-safety.sh first. Sourcing it sources untrusted-git-lib.sh beside it
# (exit 2 when missing) and runs one check: mc_warn_if_stale, below.
# Portable bash 3.2 / BSD tooling.

MC_FORMAT=1

unset CDPATH

if [ ! -r "$script_dir/untrusted-git-lib.sh" ]; then
  printf '%s\n' "$prog: untrusted-git-lib.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/untrusted-git-lib.sh
. "$script_dir/untrusted-git-lib.sh"

# mc_warn_if_stale: a script run from an older cached copy, by a session
# that kept its root across an upgrade, warns on stderr. Checked once per
# process tree and state of the installed record (the marker carries the
# record's stamp, so a session that inherits it still hears of a later
# upgrade), and not at all where stderr is discarded.
mc_warn_if_stale() {
  case $script_dir in
    */plugins/cache/*) ;;
    *) return 0 ;;
  esac
  [ ! /dev/stderr -ef /dev/null ] || return 0
  [ -f "$script_dir/resolve-installed-roots.sh" ] || return 0
  # Canonical, as resolve-root.sh marks it, or a symlinked path warns twice.
  mws_copy=$(cd -P -- "$script_dir/.." 2>/dev/null && pwd -P) || return 0
  mws_rec=${CLAUDE_DIR:-${HOME:-}/.claude}/plugins/installed_plugins.json
  # shell-gnu-only-flag: BSD stat -f is the fallback when GNU stat -c fails
  mws_stamp=$(stat -c %Y "$mws_rec" 2>/dev/null || stat -f %m "$mws_rec" 2>/dev/null)
  [ "${PLANWRIGHT_COPY_CHECKED:-}" != "$mws_copy|$mws_stamp" ] || return 0
  PLANWRIGHT_COPY_CHECKED="$mws_copy|$mws_stamp"
  export PLANWRIGHT_COPY_CHECKED
  /bin/sh "$script_dir/resolve-installed-roots.sh" --check "$mws_copy" >/dev/null || :
}
mc_warn_if_stale

mc_fail() {
  printf '%s\n' "$prog: $1" >&2
  exit 1
}
mc_usage_fail() {
  printf '%s\n' "$prog: $1" >&2
  exit 2
}

mc_valid_program() {
  [ "${#1}" -le 64 ] || return 1
  case $1 in
    "" | [!a-z]* | *[!a-z0-9-]* | *- | *--*) return 1 ;;
  esac
}
mc_valid_kebab() {
  case $1 in
    "" | [!a-z0-9]* | *[!a-z0-9-]*) return 1 ;;
  esac
}
# A worker handle, the fleet field grammar.
mc_valid_handle() {
  [ "${#1}" -le 128 ] || return 1
  case $1 in
    "" | -* | . | .. | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
}
# A whole number with no leading zero: shell arithmetic would read one as
# octal.
mc_valid_uint() {
  case $1 in
    "" | *[!0-9]* | 0?*) return 1 ;;
  esac
  [ "${#1}" -le 12 ]
}
# Text with no C0 or DEL byte. A byte in the C1 range is let through, since
# it is also a UTF-8 continuation byte; every reader strips C1 on the way to
# a terminal (sanitize_printable, mc_strip_ctl, mc_clean).
mc_valid_text() {
  case $1 in
    *[[:cntrl:]]*) return 1 ;;
  esac
}

# mc_strip_ctl <value> [placeholder]: sanitize_printable's result in
# MC_STRIPPED, with no process started for any value within MC_STRIP_LONG. A caller that sanitizes per row of a
# store (a command substitution plus tr per call) forks thousands of times
# for one read; this is the same C0, DEL and C1 byte strip as a parameter
# expansion. The class is a byte range, so the sourcing script must run
# under LC_ALL=C, as every script that sources this file does. The expansion
# is quadratic on a long value dense with matches (a corrupted store file), so
# a value past MC_STRIP_LONG bytes takes the one-process tr instead.
MC_CTL_CLASS=$'\001-\037\177-\237'
MC_STRIP_LONG=4096
mc_strip_ctl() {
  if [ "${#1}" -gt "$MC_STRIP_LONG" ]; then
    MC_STRIPPED=$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237')
  else
    MC_STRIPPED=${1//[$MC_CTL_CLASS]/}
  fi
  if [ -z "$MC_STRIPPED" ] && [ $# -ge 2 ]; then
    MC_STRIPPED=$2
  fi
  return 0
}

# mc_seconds <cadence>: a positive count of s, m, h or d, in seconds.
mc_seconds() {
  ms_n=${1%[smhd]}
  ms_u=${1#"$ms_n"}
  mc_valid_uint "$ms_n" || return 1
  [ "$ms_n" -gt 0 ] || return 1
  case $ms_u in
    s) printf '%s\n' "$ms_n" ;;
    m) printf '%s\n' $((ms_n * 60)) ;;
    h) printf '%s\n' $((ms_n * 3600)) ;;
    d) printf '%s\n' $((ms_n * 86400)) ;;
    *) return 1 ;;
  esac
}

mc_now() { date +%s; }

# mc_iso <epoch>: the UTC time the knowledge base stamps entries with, which
# compares as a string in time order.
mc_iso() {
  # shell-gnu-only-flag: BSD date -r is the fallback when GNU date -d fails
  date -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ'
}

# The reasons grammar of a decisions-log entry's grounds, scripts/mc-decide.sh
# --help's: `<reason> <class> <rules>: <text>`. MC_GROUNDS_AWK defines
# grounds(g), which sets G_REASON, G_CLASS and G_RULES (`-` for none) and
# returns 1, or returns 0 for grounds outside the grammar: a reason, class
# or rules word scripts/mc-decide.sh never writes.
# shellcheck disable=SC2016 # an awk program, expanded by awk
MC_GROUNDS_AWK='function grounds(g,   p, n, w) {
  G_REASON = ""; G_CLASS = ""; G_RULES = ""
  p = index(g, ": ")
  if (!p) return 0
  n = split(substr(g, 1, p - 1), w, " ")
  if (n != 3 || w[1] !~ /^(settled|ask-first|human-gate|fork|hard-disqualifier|reserved-proposal|revoke|confirm|correction|manual|answer|denial)$/) return 0
  if (w[2] !~ /^(-|auto-applicable|agent-resolvable|needs-sign-off|hygiene)$/) return 0
  if (w[3] != "-" && w[3] !~ /^r-[1-9][0-9]*(,r-[1-9][0-9]*)*$/) return 0
  G_REASON = w[1]; G_CLASS = w[2]; G_RULES = w[3]
  return 1
}
function asked(r) { return r ~ /^(ask-first|human-gate|fork|hard-disqualifier|reserved-proposal)$/ }'

# The subject key scripts/mc-rules.sh groups on and scripts/mc-kb.sh queries
# by; change all three together.
MC_SUBJECT_KEY_AWK='function key(s) { s = tolower(s); gsub(/[ ]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }'

# mc_now_arg <raw>: NOW set to <raw>, an epoch, or to the clock when empty.
mc_now_arg() {
  if [ -n "$1" ]; then
    mc_valid_uint "$1" || mc_usage_fail "--now takes an epoch"
    NOW=$1
  else
    NOW=$(mc_now)
  fi
}

# mc_require_program <p>: exit 2 on a name outside the grammar, 3 unless the
# program is configured, 1 when the program list cannot be read. A pass
# exports PLANWRIGHT_MC_CHECKED=<p> once checked, so the scripts it starts
# skip the list.
mc_require_program() {
  mc_valid_program "$1" || mc_usage_fail "invalid program name '$(sanitize_printable "$1")'"
  [ "${PLANWRIGHT_MC_CHECKED:-}" != "$1" ] || return 0
  mrp_list=$(/bin/bash "$script_dir/mc-program.sh" list) || mc_fail "cannot list the configured programs"
  case "
$mrp_list
" in
    *"
$1
"*)
      PLANWRIGHT_MC_CHECKED=$1
      export PLANWRIGHT_MC_CHECKED
      return 0
      ;;
  esac
  printf '%s\n' "$prog: program '$1' is not configured" >&2
  exit 3
}

# mc_gate <mechanism>: the fleet daemon gate (scripts/fleet-daemon-gate.sh).
# 0 open; 1 paused; 2 blocked by a broken install or an invalid shared
# overlay, the gate's exit kept in MC_GATE_RC. Fails closed either way.
mc_gate() {
  /bin/sh "$script_dir/fleet-daemon-gate.sh" "$1" >/dev/null 2>&1
  MC_GATE_RC=$?
  case $MC_GATE_RC in
    0) return 0 ;;
    1) return 1 ;;
  esac
  return 2
}
# mc_gate_or_exit <mechanism>: print `paused` and exit 0 while paused, print
# `blocked<TAB><exit>` and exit 1 while blocked.
mc_gate_or_exit() {
  mc_gate "$1" && return 0
  if [ "$MC_GATE_RC" -eq 1 ]; then
    printf 'paused\n'
    exit 0
  fi
  printf 'blocked\t%s\n' "$MC_GATE_RC"
  printf '%s\n' "$prog: the fleet daemon gate exited $MC_GATE_RC (an invalid shared overlay or a broken install)" >&2
  exit 1
}

# mc_cadence_factor <rung>: every cadence doubles at any rung above normal.
mc_cadence_factor() {
  if [ "$1" = normal ]; then printf '1\n'; else printf '2\n'; fi
}

mc_cost_rank() {
  case $1 in
    low) printf '1\n' ;;
    medium) printf '2\n' ;;
    high) printf '3\n' ;;
    *) printf '9\n' ;;
  esac
}

# mc_format_ok <file>: the store opens with this format's `format` line.
mc_format_ok() {
  [ -f "$1" ] && [ -r "$1" ] || return 1
  F=$MC_FORMAT awk -F '\t' 'NR == 1 { ok = ($1 == "format" && $2 == ENVIRON["F"]) } END { exit !ok }' "$1"
}

# mc_file_rung <budget-file>: the rung the budget file records; fails on a
# missing file or an unknown format.
mc_file_rung() {
  mc_format_ok "$1" || return 1
  mfr=$(awk -F '\t' '$1 == "rung" { print $2; exit }' "$1")
  [ -n "$mfr" ] || return 1
  printf '%s\n' "$mfr"
}

# mc_resolve_script <relative> <program>: the absolute path of a catalog
# entry's script, looked for under the planwright core root (the root the
# catalogs' core seed comes from) and then under each of the program's
# repositories in order. The path grammar is checked first: relative, no
# `..` segment, no leading `-`, a conservative charset.
mc_resolve_script() {
  case $1 in
    "" | /* | -* | *[!A-Za-z0-9._/-]* | .. | ../* | */.. | */../*) return 1 ;;
  esac
  mrs_core=$(/bin/bash "$script_dir/resolve-overlay-root.sh" core 2>/dev/null) || mrs_core=""
  if [ -n "$mrs_core" ] && [ -f "$mrs_core/$1" ]; then
    printf '%s\n' "$mrs_core/$1"
    return 0
  fi
  mrs_repos=$(/bin/bash "$script_dir/mc-program.sh" get "$2" repositories 2>/dev/null) || return 1
  while IFS= read -r mrs_repo; do
    [ -n "$mrs_repo" ] || continue
    if [ -f "$mrs_repo/$1" ]; then
      printf '%s\n' "$mrs_repo/$1"
      return 0
    fi
  done <<EOF
$mrs_repos
EOF
  return 1
}

# mc_clean: stdin to stdout with every byte that is neither printable nor a
# tab dropped, for a store read back to a terminal.
mc_clean() { awk '{ gsub(/[^[:print:]\t]/, ""); print }'; }
# mc_clean_text: the same for UTF-8 text, dropping only the C0 controls but
# tab, DEL and the C1 controls (UTF-8 encodes them \302\200 to \302\237),
# so subjects written in other scripts read back whole.
# A C1 pair is taken with the lead bytes before it and the continuation
# bytes after it (all invalid UTF-8 there), so removing it never joins its
# neighbours into another pair, in one linear pass.
mc_clean_text() { awk '{ gsub(/[\001-\010\013-\037\177]/, ""); gsub(/\302+[\200-\237]+/, ""); print }'; }

mc_fleet_home() {
  mfh=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null) && [ -n "$mfh" ] || return 1
  printf '%s\n' "$mfh"
}

# mc_usable_tmpdir: a long-lived process started from a launched session
# inherits that session's scratch TMPDIR, which is removed when the session
# retires, and every mktemp under it then fails. A TMPDIR that is no longer a
# writable directory is replaced, for this process and what it starts, by
# <fleet-home>/tmp; an unset one is left alone. Never fails.
mc_usable_tmpdir() {
  [ -n "${TMPDIR:-}" ] || return 0
  if [ -d "$TMPDIR" ] && [ -w "$TMPDIR" ]; then
    return 0
  fi
  mut_home=$(mc_fleet_home) || return 0
  # The runner and its watcher loops reach this together, so a lost mkdir race
  # is fine when the directory is there afterwards.
  if [ ! -d "$mut_home/tmp" ] && ! (umask 077 && mkdir -p "$mut_home/tmp") 2>/dev/null && [ ! -d "$mut_home/tmp" ]; then
    unset TMPDIR
    return 0
  fi
  TMPDIR="$mut_home/tmp"
  export TMPDIR
  return 0
}

# Runtime state (watcher records, source snapshots, the budget file, wake
# targets) lives under the plugin data home, in the fleet home
# scripts/fleet-state.sh resolves; events live in the attention store beside
# it. Neither is the program home, which holds work product only.
#
# mc_runtime <program>: the program's runtime directory,
# <fleet-home>/mission-control/<program>/, created.
mc_runtime() {
  mr_home=$(mc_fleet_home) || return 1
  mr_dir="$mr_home/mission-control/$1"
  mkdir -p "$mr_dir" 2>/dev/null || return 1
  printf '%s\n' "$mr_dir"
}

# mc_event_store <program>: the program's event directory in the attention
# store, <fleet-home>/attention/mission-control/<program>/, created.
mc_event_store() {
  me_home=$(mc_fleet_home) || return 1
  me_dir="$me_home/attention/mission-control/$1"
  mkdir -p "$me_dir/events" "$me_dir/marks" 2>/dev/null || return 1
  printf '%s\n' "$me_dir"
}

mc_event() { /bin/bash "$script_dir/mc-event.sh" "$@"; }

# mc_event_wakes [--routine]: the event rows on stdin (`mc-event.sh list`
# lines, the kind in the third field) whose kind wakes a turn, or with
# --routine only those config/mc-event-classes.tsv classes `routine`. An
# unreadable table fails open: every row wakes, with a warning, since a
# missing wake hides a real alert and an extra one only costs a turn.
mc_event_wakes() {
  mew_routine=0
  [ "${1:-}" = --routine ] && mew_routine=1
  mew_file="$script_dir/../config/mc-event-classes.tsv"
  if [ ! -f "$mew_file" ] || [ ! -r "$mew_file" ]; then
    printf '%s\n' "${prog:-mc}: config/mc-event-classes.tsv is missing or unreadable (broken install); every event wakes" >&2
    mew_file=/dev/null
  fi
  MEW_TABLE=$mew_file MEW_ROUTINE=$mew_routine awk -F '\t' '
    BEGIN {
      f = ENVIRON["MEW_TABLE"]
      while ((getline l < f) > 0) {
        sub(/\r$/, "", l)
        if (l ~ /^#/ || split(l, a, "\t") < 2) continue
        if (a[2] == "routine") r[a[1]] = 1
      }
      close(f)
    }
    NF && (($3 in r) == ENVIRON["MEW_ROUTINE"] + 0)'
}

# mc_pending_rows <fleet home>: every request a stream-json worker's journal
# reads pending, one `<worker><TAB><id><TAB><received><TAB><asked again>`
# line each, the last field the epoch a settled request was asked again under
# its own id, else empty. The journals are read in as few awk runs as the
# argument list allows: finished workers pile up by the thousand, and a
# process for each kept the keeper's lock from the prompts of the live ones.
# Returns 1 when one cannot be read (the others' rows still print;
# mc_unread_workers names them), 2 when the read itself failed and rows may be
# missing, 3 when there is no journal at all.
mc_pending_rows() {
  # awk takes a relative operand holding an = as an assignment, and reads nothing.
  mpr_root=$1
  case $mpr_root in /*) ;; *) mpr_root=./$mpr_root ;; esac
  if [ -d "$mpr_root/streamjson" ] && { [ ! -r "$mpr_root/streamjson" ] || [ ! -x "$mpr_root/streamjson" ]; }; then
    return 2
  fi
  # shellcheck disable=SC2016 # awk's own fields
  (
    set +f
    for mpr_j in "$mpr_root/streamjson"/*/journal; do
      [ -f "$mpr_j" ] && [ -r "$mpr_j" ] || continue
      printf '%s\0' "$mpr_j"
    done
  ) | xargs -0 awk -F '\t' '
    $4 == "pending" { n = split(FILENAME, p, "/"); print p[n - 1] "\t" $1 "\t" $3 "\t" $5 }'
  [ "${PIPESTATUS[1]}" -eq 0 ] || return 2
  [ -z "$(mc_unread_workers "$1")" ] || return 1
  (
    set +f
    for mpr_j in "$mpr_root/streamjson"/*/journal; do
      [ ! -f "$mpr_j" ] || exit 0
    done
    exit 3
  )
}

# mc_unread_workers <fleet home>: the stream-json workers whose journal cannot
# be read, one per line. No journal shows through a directory that cannot be
# searched, which would read as nothing waiting there, so that counts too.
mc_unread_workers() {
  (
    set +f
    for muw_d in "$1/streamjson"/*; do
      [ -d "$muw_d" ] || continue
      if [ -r "$muw_d" ] && [ -x "$muw_d" ]; then
        [ -e "$muw_d/journal" ] || [ -L "$muw_d/journal" ] || continue
        [ ! -f "$muw_d/journal" ] || [ ! -r "$muw_d/journal" ] || continue
      fi
      printf '%s\n' "${muw_d##*/}"
    done
  )
}

# mc_remote_store <fleet home>: the record of the workers launched from here on
# other hosts; scripts/mc-remote.sh --help has its format.
mc_remote_store() { printf '%s\n' "$1/mission-control/remote-workers"; }

# mc_remote_dir <fleet home> <program> <host>: what that host said last, for the
# program. Each capital carries a mark, since a file system may fold the case.
mc_remote_dir() {
  printf '%s/mission-control/%s/remote/%s\n' "$1" "$2" "$(printf '%s' "$3" | sed 's/[A-Z]/+&/g')"
}

# mc_proc_start <pid>: an identity for the process fixed for its life, or
# nothing: the boot and the start in clock ticks where procfs shows them,
# else ps's start time in UTC, so the caller's time zone never changes it
# and a recycled pid never matches it.
mc_proc_start() {
  if [ -r "/proc/$1/stat" ]; then
    mps_boot=$(head -n 1 /proc/sys/kernel/random/boot_id 2>/dev/null) || mps_boot=''
    B=$mps_boot awk '{ sub(/.*\) /, ""); print "boot:" ENVIRON["B"] ":" $20 }' "/proc/$1/stat" 2>/dev/null
  elif [ ! -d /proc/self ]; then
    TZ=UTC0 ps -p "$1" -o lstart= 2>/dev/null | awk 'NF { $1 = $1; print }'
  fi
}

# mc_remote_tracked <fleet home> <program>: the program's lines of that record,
# <host><TAB><worker><TAB><dispatch epoch> each. None when there is no record;
# fails on one that cannot be read. Compared as strings: awk takes 1.1 and 1.10
# for one number.
mc_remote_tracked() {
  mrt_f=$(mc_remote_store "$1")
  [ -e "$mrt_f" ] || [ -L "$mrt_f" ] || return 0
  [ ! -L "$mrt_f" ] && mc_format_ok "$mrt_f" || return 1
  P=$2 awk -F '\t' 'NR > 1 && ($6 "") == (ENVIRON["P"] "") { print $1 "\t" $2 "\t" $5 }' "$mrt_f"
}

# mc_remote_facts <program>: what a pending-prompt of a worker on another host
# is judged by: `J`, once the record was read; a `T<TAB><host><TAB><worker>
# <TAB><epoch>` line per recorded worker; and per host whose waiting list reads, `H<TAB>
# <host>` and a `W<TAB><host><TAB><worker><TAB><id>` line per request on it.
mc_remote_facts() {
  mrf_home=$(mc_fleet_home) || return 0
  [ -f "$(mc_remote_store "$mrf_home")" ] || return 0
  mrf_rows=$(mc_remote_tracked "$mrf_home" "$1") || return 0
  printf 'J\n'
  printf '%s\n' "$mrf_rows" | awk 'NF { print "T\t" $0 }'
  while IFS= read -r mrf_h; do
    mc_valid_handle "$mrf_h" || continue
    mrf_f="$(mc_remote_dir "$mrf_home" "$1" "$mrf_h")/waiting"
    [ -f "$mrf_f" ] || continue
    mrf_w=$(awk 'NF' "$mrf_f" 2>/dev/null) || continue
    printf 'H\t%s\n' "$mrf_h"
    printf '%s\n' "$mrf_w" | H=$mrf_h awk 'NF { print "W\t" ENVIRON["H"] "\t" $0 }'
  done <<EOF
$(printf '%s\n' "$mrf_rows" | awk -F '\t' 'NF && !seen[$1]++ { print $1 }')
EOF
}

# mc_event_gone <program> [<seconds>]: the ids of the event rows on stdin
# (`mc-event.sh list` lines) whose subject no longer exists, one per line: a
# pending-prompt-overdue whose request no longer waits or, where that cannot be
# told, whose session is not among mc-session-names.sh's names, a
# worker-retire-held for such a session, a pending-prompt none of whose
# requests still waits, a handover-requested or mission-control-announce
# naming a session that is not the program's holder,
# a pull request that is merged or closed
# (named <owner>:<name>:<n>). Every read that fails or comes back empty (no
# holder, no session, no journal), and every subject it cannot resolve, keeps
# its event: a wrong keep costs a turn, a wrong drop hides a live alert.
# A pending-prompt is judged by the requests its text names, other workers'
# included, never by its subject, the first of them, and an overdue one by the
# request its text says how to answer; one whose text is not whole, or not the
# keeper's (scripts/mc-keeper.sh pending_arrivals_pass and pending_prompts), is
# kept, and so is one naming a worker whose journal cannot be read. One raised
# for a worker on another host (scripts/mc-remote.sh) is gone only once a read
# of that worker there no longer lists its request, or the worker's record was
# dropped: a failed read leaves the list as it was. <seconds> is all it may spend asking the forge, the events it does not
# get to being kept; without it every pull request is asked about.
mc_event_gone() {
  meg_prog=$1
  meg_max=${2:-}
  meg_rows=$(cat)
  [ -n "$meg_rows" ] || return 0
  meg_kinds=$(printf '%s\n' "$meg_rows" | awk -F '\t' '!seen[$3]++ { printf " %s", $3 } END { print " " }')
  meg_sess="" meg_hold="" meg_wait="" meg_unread="" meg_judged=0 meg_far=""
  case $meg_rows in
    *"; fleet-remote.sh --host "*) meg_far=$(mc_remote_facts "$meg_prog") ;;
  esac
  case $meg_kinds in
    *" pending-prompt-overdue "* | *" worker-retire-held "*)
      meg_sess=$(/bin/sh "$script_dir/mc-session-names.sh" 2>/dev/null </dev/null) || meg_sess=""
      ;;
  esac
  case $meg_kinds in
    *" pending-prompt "* | *" pending-prompt-overdue "*)
      # Asked before and after the read, so a journal that opens or shuts
      # meanwhile is never taken for one with nothing waiting.
      if meg_home=$(mc_fleet_home); then
        meg_unread=$(mc_unread_workers "$meg_home")
        meg_wait=$(mc_pending_rows "$meg_home" 2>/dev/null)
        case $? in 0 | 1) meg_judged=1 ;; esac
        meg_unread="$meg_unread
$(mc_unread_workers "$meg_home")"
      fi
      ;;
  esac
  case $meg_kinds in
    *" handover-requested "* | *" mission-control-announce "*)
      if meg_h=$(/bin/bash "$script_dir/mc-handover.sh" holder --program "$meg_prog" 2>/dev/null </dev/null); then
        meg_hold=$(printf '%s\n' "$meg_h" | awk -F '\t' '$1 == "holder" { print $2; exit }')
        [ "$meg_hold" != - ] || meg_hold=""
      fi
      ;;
  esac
  # Each pull request once, <owner>:<name>:<n>. After one failed read, or past
  # the time allowed, the rest are kept unread.
  meg_prs=""
  meg_from=$SECONDS
  while IFS= read -r meg_subject; do
    [ -n "$meg_subject" ] || continue
    meg_left=10
    if [ -n "$meg_max" ]; then
      meg_left=$((meg_max - (SECONDS - meg_from)))
      [ "$meg_left" -gt 0 ] || break
      [ "$meg_left" -le 10 ] || meg_left=10
    fi
    meg_num=${meg_subject##*:}
    meg_repo=${meg_subject%:*}
    meg_state=$(/bin/sh "$script_dir/bounded-run.sh" "$meg_left" gh pr view "$meg_num" --repo "${meg_repo%%:*}/${meg_repo#*:}" --json state --jq .state 2>/dev/null </dev/null) || meg_state=""
    [ -n "$meg_state" ] || break
    case $meg_state in
      MERGED | CLOSED) meg_prs="$meg_prs$meg_subject
" ;;
    esac
  done <<EOF
$(printf '%s\n' "$meg_rows" | awk -F '\t' '
  ($3 == "merge-ready" || $3 == "readiness-due" || $3 == "ready-to-merge" || $3 == "ready-offer") \
    && $4 ~ /^[^:]+:[^:]+:[0-9]+$/ && !seen[$4]++ { print $4 }')
EOF
  # The rows and what they are judged by are one stream: a long history
  # outgrows an argument or an environment string.
  {
    printf '%s\n' "$meg_sess" | awk 'NF { print "S\t" $0 }'
    printf '%s\n' "$meg_wait" | awk 'NF { print "W\t" $0 }'
    printf '%s\n' "$meg_unread" | awk 'NF { print "U\t" $0 }'
    printf '%s\n' "$meg_prs" | awk 'NF { print "P\t" $0 }'
    printf '%s\n' "$meg_far" | awk 'NF { print "F\t" $0 }'
    printf 'H\t%s\nJ\t%s\n' "$meg_hold" "$meg_judged"
    printf '%s\n' "$meg_rows" | awk 'NF { print "E\t" $0 }'
  } | awk -F '\t' '
    # far(text): 0 only when the text is whole and the request it names no
    # longer waits on its host.
    function far(t,   w, id) {
      split(t, w, " ")
      id = w[11]
      sub(/;$/, "", id)
      if (t != "worker " w[2] " on host " w[5] " waits on a decision, request " id "; fleet-remote.sh --host " w[5] " answer " w[2] " " id " --allow or --deny settles it") return 1
      if (!fjudged) return 1
      if (!((w[5] "\t" w[2]) in ftracked)) return 0
      return !(w[5] in fhost) || ((w[5] "\t" w[2] "\t" id) in fwait)
    }
    # waits(text): 0 only when the text names its requests whole and none of
    # them is pending.
    function waits(t,   n, i, head, tail, part, c, w) {
      if (t ~ /^worker [^ ]+ on host /) return far(t)
      if (!judged || !match(t, /^[0-9]+ requests? waiting on a decision: /)) return 1
      head = substr(t, 1, RLENGTH)
      t = substr(t, RLENGTH + 1)
      tail = "; fleet-streamjson.sh answer <worker> <id> --allow or --deny settles one"
      if (length(t) <= length(tail) || substr(t, length(t) - length(tail) + 1) != tail) return 1
      n = split(substr(t, 1, length(t) - length(tail)), part, "; ")
      if (n != head + 0) return 1
      for (i = 1; i <= n; i++) {
        c = split(part[i], w, " ")
        if (c < 2 || w[c] !~ /^[A-Za-z0-9-]+$/ || (w[1] in unread) || ((w[1] "\t" w[c]) in wait)) return 1
      }
      return 0
    }
    # overdue(text, session): 0 when the request its text names is settled, 1
    # when it waits; the session, listed or not, settles what cannot be told.
    function overdue(t, s,   w) {
      if (judged && match(t, /fleet-streamjson\.sh answer [^ ]+ [A-Za-z0-9-]+ --allow or --deny settles it$/)) {
        split(substr(t, RSTART), w, " ")
        if (!(w[3] in unread)) return ((w[3] "\t" w[4]) in wait)
      }
      return !named || (s in sess)
    }
    $1 == "S" { sess[$2] = 1; named = 1; next }
    $1 == "W" { wait[$2 "\t" $3] = 1; next }
    $1 == "U" { unread[$2] = 1; next }
    $1 == "P" { landed[$2] = 1; next }
    $1 == "F" {
      if ($2 == "J") fjudged = 1
      else if ($2 == "T") ftracked[$3 "\t" $4] = 1
      else if ($2 == "H") fhost[$3] = 1
      else fwait[$3 "\t" $4 "\t" $5] = 1
      next
    }
    $1 == "H" { hold = $2; next }
    $1 == "J" { judged = $2 + 0; next }
    $1 != "E" { next }
    $4 == "pending-prompt-overdue" { if (!overdue($6, $5)) print $2; next }
    $4 == "worker-retire-held" { if (named && !($5 in sess)) print $2; next }
    $4 == "pending-prompt" { if (!waits($6)) print $2; next }
    $4 == "handover-requested" || $4 == "mission-control-announce" { if (hold != "" && hold != $5) print $2; next }
    ($4 == "merge-ready" || $4 == "readiness-due" || $4 == "ready-to-merge" || $4 == "ready-offer") && ($5 in landed) { print $2 }'
}

mc_kb() { /bin/bash "$script_dir/mc-kb.sh" "$@"; }

# mc_sha256: the SHA-256 of stdin in hex; fails with no SHA-256 tool.
mc_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    msh=$(sha256sum)
  elif command -v shasum >/dev/null 2>&1; then
    msh=$(shasum -a 256)
  elif command -v openssl >/dev/null 2>&1; then
    msh=$(openssl dgst -sha256 -r)
  else
    return 1
  fi
  msh=${msh%%[!0-9a-f]*}
  [ "${#msh}" -eq 64 ] || return 1
  printf '%s\n' "$msh"
}

# mc_kb_entries <program> <log>: every entry of a knowledge-base log, oldest
# first; an unconfigured program exits 3, any other failure 1.
mc_kb_entries() {
  mc_kb entries --program "$1" "$2"
  case $? in
    0) ;;
    3) exit 3 ;;
    *) mc_fail "the $2 log cannot be read" ;;
  esac
}

# mc_kb_lock <program> <kb path>: hold a knowledge-base write lock for this
# shell (MC_KB_LOCK), released by mc_kb_unlock, which the sourcing script's
# EXIT trap calls. The path need not name a store: a lock on a sibling name
# serializes a check-then-append without holding the log's own lock, which
# the append takes itself.
MC_KB_LOCK=''
MC_KB_LOCKED=''
mc_kb_lock() {
  MC_KB_LOCK=$(mc_kb lock --program "$1" "$2" --holder $$) || mc_fail "cannot take the lock on kb/$2"
  MC_KB_LOCKED="$1 $2"
}
mc_kb_unlock() {
  [ -n "$MC_KB_LOCK" ] || return 0
  mc_kb unlock --program "${MC_KB_LOCKED%% *}" "${MC_KB_LOCKED#* }" --token "$MC_KB_LOCK" >/dev/null 2>&1
  MC_KB_LOCK=''
}

# mc_duty_armed <program> <duty>: whether the program arms the duty (enabled,
# lifecycle shadow or live); fails when the duties do not resolve.
mc_duty_armed() {
  mda=$(/bin/bash "$script_dir/mc-duties.sh" files --program "$1") || mc_fail "the duties of program $1 do not resolve"
  printf '%s\n' "$mda" | D=$2 awk -F '\t' '$1 == ENVIRON["D"] { f = 1 } END { exit !f }'
}

# mc_quote <word>: the word single-quoted for a shell, an embedded single
# quote written '\''; fails on a control byte.
mc_quote() {
  case $1 in
    *[[:cntrl:]]*) return 1 ;;
  esac
  mq_close="'\\''"
  printf "'%s'" "${1//\'/$mq_close}"
}

# mc_printed_path <path>: the path as a printed command names it, bare when
# every character is a letter, a digit or one of `/ . _ -`, else mc_quote's form.
mc_printed_path() {
  case $1 in
    '' | *[!A-Za-z0-9/._-]*) mc_quote "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# mc_write <file>: stdin to <file> through a sibling temporary and a rename,
# so a reader sees the old file or the new one, never a torn one.
mc_write() {
  mw_tmp=$(mktemp -- "$1.XXXXXX") || return 1
  if cat >"$mw_tmp" && mv -f -- "$mw_tmp" "$1"; then
    return 0
  fi
  rm -f "$mw_tmp"
  return 1
}

# mc_wait_children: wait for every child of this shell, each once. For a trap,
# where a bare `wait` never returns once a child ends as the signal lands: bash
# keeps the job listed, and asks for the reaped pid again and again.
mc_wait_children() {
  for mwc_pid in $(jobs -p); do
    wait "$mwc_pid" 2>/dev/null
  done
}

# mc_upsert <file> <key> [<line>]: rewrite a key<TAB>... store with every
# line for <key> dropped and <line> added. A store that exists but cannot be
# read fails rather than being replaced. The caller holds the lock.
mc_upsert() {
  mu_kept=""
  if [ -e "$1" ]; then
    mu_kept=$(K=$2 awk -F '\t' '$1 != ENVIRON["K"]' "$1") || return 1
  fi
  {
    [ -z "$mu_kept" ] || printf '%s\n' "$mu_kept"
    [ -z "${3:-}" ] || printf '%s\n' "$3"
  } | mc_write "$1"
}

# mc_lock / mc_unlock: the fleet's named lock, held for this shell, waited
# for up to about ten seconds.
MC_LOCK_TOKEN=""
mc_lock() {
  ml_try=0
  while [ "$ml_try" -lt 100 ]; do
    MC_LOCK_TOKEN=$(/bin/sh "$script_dir/fleet-state.sh" lock --owner-pid "$$" 2>/dev/null)
    ml_rc=$?
    [ "$ml_rc" -ne 0 ] || return 0
    [ "$ml_rc" -eq 1 ] || return 1
    ml_try=$((ml_try + 1))
    sleep 0.1 2>/dev/null || sleep 1
  done
  return 1
}
mc_unlock() {
  [ -n "$MC_LOCK_TOKEN" ] || return 0
  /bin/sh "$script_dir/fleet-state.sh" unlock "$MC_LOCK_TOKEN" >/dev/null 2>&1
  MC_LOCK_TOKEN=""
}

# mc_knob <key> <parser>: the highest layer's value of <key> that
# `<parser> <raw>` accepts, printed as the parser prints it. An invalid
# adopter or machine-local value is warned about and the next lower layer
# read, the policy scripts/mc-program.sh applies to a program's keys; an
# invalid repo-tracked or core value, or a key no layer sets, fails.
mc_knob() {
  # shell-config-pin: mission control's knobs live in the overlay layers of the checkout it runs from
  mk_lines=$(/bin/sh "$script_dir/config-get.sh" --layers "$1" 2>/dev/null)
  mk_rc=$?
  case $mk_rc in
    0) ;;
    3)
      printf '%s\n' "$prog: $1 is not set (broken install)" >&2
      return 1
      ;;
    *)
      printf '%s\n' "$prog: $1: the config read failed (config-get.sh exit $mk_rc)" >&2
      return 1
      ;;
  esac
  mk_rev=$(printf '%s\n' "$mk_lines" | awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }')
  while IFS= read -r mk_line; do
    [ -n "$mk_line" ] || continue
    mk_layer=${mk_line%%	*}
    mk_raw=${mk_line#*	}
    if mk_out=$("$2" "$mk_raw"); then
      printf '%s\n' "$mk_out"
      return 0
    fi
    case $mk_layer in
      adopter | machine-local)
        printf '%s\n' "$prog: warning: the $mk_layer value of $1 is invalid ('$(sanitize_printable "$mk_raw")'); degrading to the next lower layer" >&2
        ;;
      *)
        printf '%s\n' "$prog: $1: invalid $mk_layer value '$(sanitize_printable "$mk_raw")'" >&2
        return 1
        ;;
    esac
  done <<EOF
$mk_rev
EOF
  printf '%s\n' "$prog: $1 is not set (broken install)" >&2
  return 1
}

# mc_map <raw>: an inline {key: value, ...} map to key<TAB>value lines, each
# key and value unquoted as scripts/mc-program.sh reads a map; fails on
# anything else, a control byte included.
mc_map() {
  RAW=$1 awk 'BEGIN {
    r = ENVIRON["RAW"]
    if (r ~ /[[:cntrl:]]/) exit 1
    sub(/^[ ]+/, "", r); sub(/[ ]+$/, "", r)
    if (r !~ /^\{.*\}$/) exit 1
    r = substr(r, 2, length(r) - 2)
    if (r ~ /^[ ]*$/) exit 0
    if (r ~ /[][{}]/) exit 1
    n = split(r, a, ",")
    for (i = 1; i <= n; i++) {
      m = a[i]; sub(/^[ ]+/, "", m); sub(/[ ]+$/, "", m)
      if (m == "") { if (i == n) continue; exit 1 }
      p = index(m, ":")
      if (!p) exit 1
      k = substr(m, 1, p - 1); v = substr(m, p + 1)
      sub(/[ ]+$/, "", k); sub(/^[ ]+/, "", v)
      if (k ~ /^".*"$/) k = substr(k, 2, length(k) - 2)
      if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
      if (k == "" || v == "") exit 1
      print k "\t" v
    }
  }'
}

# Parsers for mc_knob: print the value when it is valid.
mc_parse_cadence() {
  mc_seconds "$1" >/dev/null || return 1
  printf '%s\n' "$1"
}
mc_parse_uint() {
  mc_valid_uint "$1" || return 1
  printf '%s\n' "$1"
}
mc_parse_count() { # a count of at least one
  mc_valid_uint "$1" && [ "$1" -gt 0 ] || return 1
  printf '%s\n' "$1"
}

# mc_valid_entry_id <log> <id>: <log>-<YYYYMM>-<n>, as scripts/mc-kb.sh
# numbers entries.
mc_valid_entry_id() {
  mvi=${2#"$1"-}
  case $mvi in
    "$2" | *-*-* | [!0-9]*) return 1 ;;
    *-*) ;;
    *) return 1 ;;
  esac
  case ${mvi%%-*} in
    [0-9][0-9][0-9][0-9][0-9][0-9]) ;;
    *) return 1 ;;
  esac
  mc_valid_uint "${mvi#*-}" && [ "${mvi#*-}" -gt 0 ]
}

# mc_lookup <key> <key<TAB>value lines>: the value for <key>, if any.
mc_lookup() {
  printf '%s\n' "$2" | K=$1 awk -F '\t' '$1 == ENVIRON["K"] { print $2; exit }'
}

# mc_kv <file> <key>: the value of a record's key<TAB>value line, if any.
mc_kv() { K=$2 awk -F '\t' '$1 == ENVIRON["K"] { print substr($0, length($1) + 2); exit }' "$1"; }

# mc_park_candidates <program> <launcher list>: the sessions a park on the
# operator is raised for, one name per line: the program's stream-json
# worker, reviewer and ad-hoc sessions, the kinds the keeper's bounds hold to.
# A kickoff relay waits on the operator by design, so it is left out.
mc_park_candidates() {
  printf '%s\n' "$2" | P=$1 awk -F '\t' '
    $2 == ENVIRON["P"] && ($3 == "worker" || $3 == "reviewer" || $3 == "ad-hoc") \
      && $5 == "stream-json" && index($4, "kickoff-") != 1 { print $1 }'
}

# mc_operator_park <fleet home> <worker>: `parked<TAB><epoch>` while a
# stream-json worker is parked on the operator, <epoch> when the park began;
# `unknown` while its row records the wait but its turn's end cannot be read
# (a steer sets the result record aside while it sends, putting it back when
# nothing was delivered, and a delivered one leaves none until the next turn
# ends; the supervisor also retires the record when the session reads a frame
# queued behind it), so a caller keeps what it raised for the worker; else
# nothing.
# Parked: the row records an operator wait, a pidfile is left (with neither
# it is positively dead and nothing can answer it), and the event log still
# ends at the clean result of a turn of this launch. An event
# after that result is a message the worker is reading, so an answer ends the
# park. The park begins at the later of that result and the wait's own epoch,
# so a turn that ends parked again is a new park, and a wait set long after a
# turn ended counts from the wait.
mc_operator_park() {
  mop_row="$1/mission-control/sessions/$2"
  mop_dir="$1/streamjson/$2"
  [ -f "$mop_row" ] && [ ! -L "$mop_row" ] && [ -d "$mop_dir" ] && [ ! -L "$mop_dir" ] || return 0
  # One read of the row, its empty fields as `-`: a tab is IFS whitespace,
  # so read would fold two in a row into one.
  mop_f=$(awk -F '\t' '
    $1 == "waiting" && w == "" { w = $2 } $1 == "launched" && l == "" { l = $2 } $1 == "waited" && t == "" { t = $2 }
    END { print (w == "" ? "-" : w) "\t" (l == "" ? "-" : l) "\t" (t == "" ? "-" : t) }' "$mop_row" 2>/dev/null) || return 0
  IFS='	' read -r mop_wt mop_l mop_w <<EOF
$mop_f
EOF
  [ "$mop_wt" = operator ] || return 0
  [ -e "$mop_dir/worker.pid" ] || [ -e "$mop_dir/supervisor.pid" ] || return 0
  [ ! -L "$mop_dir/result" ] && [ ! -L "$mop_dir/events.jsonl" ] || return 0
  if [ ! -f "$mop_dir/result" ] || [ ! -f "$mop_dir/events.jsonl" ]; then
    printf 'unknown\n'
    return 0
  fi
  mop_kind="" mop_at="" mop_err=""
  IFS='	' read -r mop_kind _ mop_at mop_err _ <"$mop_dir/result" 2>/dev/null || :
  mop_last=$(tail -n 1 "$mop_dir/events.jsonl" 2>/dev/null) || mop_kind=""
  # An exit record is a run that ended, never a park; an empty or torn one
  # is a record being rewritten.
  case $mop_kind in
    result) ;;
    '') printf 'unknown\n' && return 0 ;;
    *) return 0 ;;
  esac
  if ! mc_valid_uint "$mop_at"; then
    printf 'unknown\n'
    return 0
  fi
  [ "$mop_err" != true ] || return 0
  if mc_valid_uint "$mop_l" && [ "$mop_at" -lt "$mop_l" ]; then return 0; fi
  case $mop_last in *'"type":"result"'*) ;; *) return 0 ;; esac
  mop_since=$mop_at
  if mc_valid_uint "$mop_w" && [ "$mop_w" -gt "$mop_since" ]; then mop_since=$mop_w; fi
  printf 'parked\t%s\n' "$mop_since"
}

# mc_valid_sha <sha>: a full 40-hex commit id.
mc_valid_sha() {
  case $1 in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

# mc_valid_slug <owner/name>: a forge repository slug.
mc_valid_slug() {
  case $1 in
    */*/* | /* | */ | -* | */-* | . | ./* | .. | ../* | */. | */.. | *[!A-Za-z0-9._/-]*) return 1 ;;
    ?*/?*) ;;
    *) return 1 ;;
  esac
  [ "${#1}" -le 200 ]
}

# mc_slug_repos <program> <slug>: the program's repositories whose origin
# remote is <slug>, one per line; returns 1 when the repositories do not
# resolve.
mc_slug_repos() {
  msr_repos=$(/bin/bash "$script_dir/mc-program.sh" get "$1" repositories) || return 1
  msr_sl=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r msr_r; do
    [ -n "$msr_r" ] && [ -d "$msr_r" ] || continue
    msr_url=$(mc_untrusted_git -C "$msr_r" remote get-url origin 2>/dev/null | tr '[:upper:]' '[:lower:]') || continue
    msr_url=${msr_url%.git}
    case $msr_url in */"$msr_sl" | *:"$msr_sl") printf '%s\n' "$msr_r" ;; esac
  done <<EOF
$msr_repos
EOF
}

# mc_github_slug <repository>: owner/name of its origin remote on GitHub; 1
# when it has no origin or one off GitHub, 2 when git cannot read it.
mc_github_slug() {
  mgs_url=$(mc_untrusted_git -C "$1" remote get-url origin 2>/dev/null)
  case $? in
    0) ;;
    2) return 1 ;;
    *) return 2 ;;
  esac
  mgs_slug=$(printf '%s\n' "$mgs_url" | sed -n -e 's#^[a-z+]*://\([^@/]*@\)\{0,1\}github\.com\(:[0-9]*\)\{0,1\}/##p' -e 's#^[^@/:]*@github\.com:##p' | sed -e 's#/$##' -e 's#\.git$##')
  mc_valid_slug "$mgs_slug" || return 1
  printf '%s\n' "$mgs_slug"
}

# mc_program_home <program>: the program home, or the script fails.
mc_program_home() {
  /bin/bash "$script_dir/mc-program.sh" get "$1" home || mc_fail "the home of program $1 does not resolve"
}

# mc_store_ok <file>: a program-home store opening with "# format: 1"; an
# empty file fails, so nothing is appended below a missing format line.
mc_store_ok() {
  awk 'NR == 1 { ok = ($0 == "# format: 1"); exit } END { exit !ok }' "$1"
}

# mc_store_init <file>: create the store with its format line, or check the
# one there; fails naming the file.
mc_store_init() {
  if [ -e "$1" ]; then
    mc_store_ok "$1" || mc_fail "the store has a missing or unknown format: $1"
  else
    mkdir -p -- "${1%/*}" || mc_fail "cannot create ${1%/*}"
    printf '# format: 1\n' >"$1" || mc_fail "cannot create $1"
  fi
}

# mc_announce <program> <seen-file> <key> <kind> <subject> <text>: emit the
# event once per key, its text flattened to one line of at most 500
# characters. The key is recorded only once the event store holds the
# event, so a refused or interrupted emit is tried again on the next run.
# Prints `announced<TAB><kind><TAB><subject>`; fails on a refused event or a
# seen file that cannot be read or written. A watcher ends its run with
# mc_announce_prune, so the seen set holds only what is still live.
mc_announce() {
  [ -f "$2" ] || : >"$2" || return 1
  [ -r "$2" ] || return 1
  if K=$3 awk 'BEGIN { k = ENVIRON["K"] } $0 == k { f = 1; exit } END { exit !f }' "$2"; then
    return 0
  fi
  # The event text is one line of printable text within the store's cap.
  ma_text=$(printf '%s' "$6" | tr '\t\n\r' '   ' | mc_clean_text | cut -c1-500)
  mc_event emit --program "$1" -- "$4" "$5" "$ma_text" >/dev/null || return 1
  printf '%s\n' "$3" >>"$2" || return 1
  printf 'announced\t%s\t%s\n' "$4" "$5"
}

# mc_announce_prune <seen-file> <live keys>: keep only the keys this run
# still produced (newline separated), so an item that clears and comes back
# is announced again, and the set never outgrows what is live.
mc_announce_prune() {
  [ -f "$1" ] || return 0
  map_kept=$(LIVE=$2 awk 'BEGIN { n = split(ENVIRON["LIVE"], l, "\n"); for (i = 1; i <= n; i++) if (l[i] != "") live[l[i]] = 1 }
    ($0 in live) && !($0 in seen) { seen[$0] = 1; print }' "$1") || return 1
  { [ -z "$map_kept" ] || printf '%s\n' "$map_kept"; } | mc_write "$1"
}

# mc_untrusted_git <args>: git with what a worker-written checkout's own
# configuration could run turned off (fsmonitor, hooks, filters, diff drivers,
# signature programs, a lazy fetch through a remote helper or ssh command) and
# no inherited repository selector. The settings ride the environment, which
# outranks the repository's configuration, so they reach a git a called script
# runs too: export them with mc_untrusted_git_env [<dir>], run in the checkout
# or naming it. untrusted-git-lib.sh has the mechanism and its limits.
mc_untrusted_git_env() { pw_untrusted_git_env "$@"; }
mc_untrusted_git() { pw_untrusted_git "$@"; }

# mc_subject <prefix> <key>: a stable event subject for a key outside the
# subject grammar, <prefix>-<checksum>; the readable key goes in the event's
# text.
mc_subject() {
  printf '%s-%s\n' "$1" "$(printf '%s' "$2" | cksum | awk '{ print $1 }')"
}

# mc_pr_subject <owner/name> <n>: a pull request's event subject,
# <owner>:<name>:<n>, or pr-<checksum> outside the subject grammar.
mc_pr_subject() {
  mps_s="${1%%/*}:${1#*/}:$2"
  mc_valid_handle "$mps_s" || mps_s=$(mc_subject pr "$1#$2")
  printf '%s\n' "$mps_s"
}

# mc_code_state <program> [<now>]: the program's code-state snapshot, aged at
# <now> (the clock by default), its status line
# and rows in MC_CS_ROWS and its source in MC_CS_SOURCE. Returns 0 when it is
# at most twice its cadence old (the most any budget rung stretches a
# refresh), 1 when the source map does not resolve, 2 when the snapshot
# cannot be read, 3 with no code-state snapshot source or none taken yet
# (MC_CS_SOURCE empty for the first), 4 when it is older, so it may show a
# head long gone.
mc_code_state() {
  MC_CS_ROWS=""
  MC_CS_SOURCE=""
  mcs_map=$(/bin/bash "$script_dir/mc-program.sh" get "$1" sources) || return 1
  MC_CS_SOURCE=$(printf '%s\n' "$mcs_map" | awk -F '\t' '$1 == "code-state" && $3 == "snapshot" { print $2; exit }')
  [ -n "$MC_CS_SOURCE" ] || return 3
  MC_CS_ROWS=$(/bin/bash "$script_dir/mc-snapshot.sh" read --program "$1" "$MC_CS_SOURCE" ${2:+--now "$2"})
  case $? in
    0) ;;
    3) return 3 ;;
    *) return 2 ;;
  esac
  printf '%s\n' "$MC_CS_ROWS" | head -n 1 | awk -F '\t' '$5 == "age" && $7 == "cadence" { ok = ($6 + 0 <= 2 * ($8 + 0)) } END { exit !ok }' || return 4
}
