#!/usr/bin/env bash
# mc-event.sh — a mission-control program's events, kept in the attention
# store at <fleet-home>/attention/mission-control/<program>/.
#
# `mc-event.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-event
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh mc-lib.sh lock-lib.sh; do
  if [ ! -r "$script_dir/$lib" ]; then
    printf '%s\n' "$prog: $lib is missing or unreadable (broken install)" >&2
    exit 2
  fi
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 2
# shellcheck source=scripts/mc-lib.sh
. "$script_dir/mc-lib.sh" || exit 2
# shellcheck source=scripts/lock-lib.sh
. "$script_dir/lock-lib.sh" || exit 2

usage() {
  mc_usage_fail "usage: mc-event.sh emit --program <p> [--now <epoch>] [--] <kind> <subject> [<text>] | list --program <p> [--target <t> [--pending]] [--limit <n>] [<id>...] | mark --program <p> --target <t> submitted|staged <id>... | prune --program <p> [--now <epoch>] [--kind <k>] [--older-than <dur>] [--target <t> --submitted] [--gone] [--dry-run]"
}

# valid_id <id>: e<epoch>.<hex>, the epoch a whole number and the suffix a
# nonempty run of lowercase hex digits.
valid_id() {
  case $1 in
    e*.*) ;;
    *) return 1 ;;
  esac
  vi_rest=${1#e}
  vi_epoch=${vi_rest%%.*}
  vi_hex=${vi_rest#*.}
  mc_valid_uint "$vi_epoch" || return 1
  case $vi_hex in
    "" | *[!0-9a-f]*) return 1 ;;
  esac
}

# find_events f|l: the store's paths of that type named like an event. find
# also exits non-zero over an event pruned while it reads, so a plain failure
# counts only when find cannot name the directory itself either.
find_events() {
  find "$store/events" -maxdepth 1 -name 'e*' -type "$1" 2>/dev/null
  fe_rc=$?
  [ "$fe_rc" -ne 0 ] || return 0
  [ "$fe_rc" -lt 126 ] && [ -n "$(find "$store/events" -maxdepth 0 -name 'e*' -type d 2>/dev/null)" ]
}

# event_files: every regular file and symbolic link of the store named like an
# event, one path per line in id order, a link's path followed by "/@". Fails
# when find_events, sed or sort does.
event_files() (
  set -o pipefail
  {
    # Not one find with an -exec for the links: busybox skips it unsaid.
    find_events f && find_events l | sed 's,$,/@,'
  } | sort -u
)

# submitted_ids: with --pending, a "- <id>" line for each event a mark says the
# target was sent, from one listing of its marks. Only a line holding the
# path's directory names a mark: a file name can run over two lines.
submitted_ids() {
  [ "$pending" -eq 1 ] && [ -d "$store/marks/$target" ] || return 0
  find "$store/marks/$target" -type f -name 'e*' -exec grep -lx submitted {} + 2>/dev/null | sed -n 's,.*/,- ,p'
}

# event_rows <cap>: the store's events in id order, less those a "- <id>" line
# ahead of the paths names, read in one awk. One whose line is plain ASCII in
# the exact shape emit writes prints as its list row; any other (a link, a
# broken or non-ASCII line, one that cannot be read) prints as "?<id>", for
# list_one to judge. With a <cap> above 0, the plain ones past that many are only
# counted, as "+<n>".
event_rows() {
  DIR="$store/events/" CAP=$1 awk '
    function plain(l,   f) {
      return split(l, f, "\t") == 4 && f[1] ~ /^(0|[1-9][0-9]*)$/ && length(f[1]) <= 12 \
        && f[2] ~ /^[a-z0-9][a-z0-9-]*$/ && length(f[2]) <= 64 \
        && f[3] ~ /^[A-Za-z0-9._=@:-]+$/ && f[3] !~ /^(-.*|\.|\.\.)$/ && length(f[3]) <= 128 \
        && f[4] !~ /[^ -~]/ && length(f[4]) <= 512
    }
    function flush_over() { if (over) print "+" over; over = 0 }
    BEGIN { dir = ENVIRON["DIR"]; cap = ENVIRON["CAP"] + 0 }
    /^- / { sent[substr($0, 3)] = 1; next }
    index($0, dir) != 1 { next }
    {
      id = substr($0, length(dir) + 1)
      link = sub(/\/@$/, "", id)
      if (id !~ /^e(0|[1-9][0-9]*)\.[0-9a-f]+$/ || index(id, ".") > 14 || (id in sent)) next
      file = dir id
      line = ""
      got = link ? 0 : (getline line < file)
      if (!link) close(file)
      if (got != 1 || !plain(line)) { flush_over(); print "?" id; next }
      if (cap && kept >= cap) { over++; next }
      kept++
      print id "\t" line
    }
    END { flush_over() }'
}

# list_one <id>: one event judged and printed by itself.
list_one() {
  id=$1
  f="$store/events/$id"
  [ -f "$f" ] || [ -L "$f" ] || return 0
  # A dangling link is named too, not passed over in silence.
  if [ -L "$f" ]; then
    printf '%s\n' "$prog: skipping $id: a symbolic link" >&2
    return 0
  fi
  read_mark "$id"
  if [ "$pending" -eq 1 ] && [ "$mark" = submitted ]; then
    return 0
  fi
  # Cleared first: a file that cannot be opened (pruned since the listing)
  # leaves the event before it in these, which would lend it that subject.
  ev_at="" ev_kind="" ev_subject="" ev_text=""
  IFS='	' read -r ev_at ev_kind ev_subject ev_text <"$f" || [ -n "$ev_at" ] || return 0
  # Every field was checked on write, but the store is a file anyone
  # running as the operator can edit, and a wake carries its kind and
  # subject into a session: each is checked again here.
  if ! mc_valid_uint "$ev_at" || ! mc_valid_kebab "$ev_kind" || [ "${#ev_kind}" -gt 64 ] || ! mc_valid_handle "$ev_subject" \
    || [ "${#ev_text}" -gt 512 ] || ! mc_valid_text "$ev_text"; then
    printf '%s\n' "$prog: skipping $id: its stored fields break the event grammar" >&2
    return 0
  fi
  mc_strip_ctl "$ev_text"
  print_row "$id	$ev_at	$ev_kind	$ev_subject	$MC_STRIPPED"
}

# read_mark <id>: the target's mark on the event in $mark, - when none.
read_mark() {
  mark=-
  if [ -n "$target" ] && [ -f "$store/marks/$target/$1" ]; then
    IFS= read -r mark <"$store/marks/$target/$1" || mark=-
  fi
}

# print_row <row>: count a listed event, and print it with its mark while the
# limit allows.
print_row() {
  total=$((total + 1))
  [ "$shown" -lt "$limit" ] || return 0
  if [ -n "$target" ]; then
    mc_strip_ctl "$mark" -
    printf '%s\t%s\n' "$1" "$MC_STRIPPED"
  else
    printf '%s\n' "$1"
  fi
  shown=$((shown + 1))
}

# old_ids [<cutoff>]: the ids in the store in id order, only those raised
# before <cutoff> when it is given. Fails when event_files or its awk does.
old_ids() (
  set -o pipefail
  event_files | DIR="$store/events/" CUT=${1:-} awk '
    BEGIN { dir = ENVIRON["DIR"]; cut = ENVIRON["CUT"] }
    index($0, dir) == 1 {
      id = substr($0, length(dir) + 1)
      sub(/\/@$/, "", id)
      dot = index(id, ".")
      if (id !~ /^e(0|[1-9][0-9]*)\.[0-9a-f]+$/ || dot > 14) next
      if (cut == "" || substr(id, 2, dot - 2) + 0 < cut + 0) print id
    }'
)

# drop_events <ids>: remove the events, one id per line, stopping after the
# first that will not go whole. Each goes before its own marks, and the marks
# only once it is gone: an event left without them would wake every target
# again. The next event waits for them, so a prune that is killed leaves one
# event's marks at most. One perl does it all where one runs, as a process or
# two for each event made a prune of a few thousand take minutes.
drop_events() {
  [ -n "$1" ] || return 0
  if perl -Mstrict -e 1 >/dev/null 2>&1; then
    # shellcheck disable=SC2016 # perl's variables, not the shell's
    printf '%s\n' "$1" | perl -e '
      use strict;
      my ($prog, $store, $script) = @ARGV;
      my $absent = 2; # ENOENT, on every system
      my $refused = 0;
      sub refuse { print STDERR "$prog: cannot prune $_[0]: $!\n"; $refused = 1 }
      while (my $id = <STDIN>) {
        # The script was killed, maybe before this perl first ran: go no further.
        exit 1 if getppid != $script;
        chomp $id;
        unlink "$store/events/$id" or $! == $absent or refuse($id);
        exit 1 if $refused;
        opendir my $marks, "$store/marks" or next;
        for my $target (readdir $marks) {
          my $dir = "$store/marks/$target";
          next if $target =~ /^\./ or -l $dir or !-d $dir;
          unlink "$dir/$id" or $! == $absent or refuse("a mark of $id");
        }
        exit 1 if $refused;
      }
    ' -- "$prog" "$store" "$$"
    return
  fi
  while IFS= read -r de_id; do
    rm -f "$store/events/$de_id" || mc_fail "cannot prune $de_id"
    de_marks=()
    set +f
    for de_md in "$store/marks"/*; do
      [ -d "$de_md" ] && [ ! -L "$de_md" ] || continue
      # A directory that cannot be searched hides its mark, so rm is left to say so.
      [ -e "$de_md/$de_id" ] || [ -L "$de_md/$de_id" ] || [ ! -x "$de_md" ] || continue
      de_marks+=("$de_md/$de_id")
    done
    set -f
    [ "${#de_marks[@]}" -eq 0 ] || rm -f "${de_marks[@]}" || mc_fail "cannot prune the marks of $de_id"
  done <<EOF
$1
EOF
}

help_text() {
  cat <<'HELP'
mc-event.sh — a mission-control program's events, kept in the attention
store at <fleet-home>/attention/mission-control/<program>/.

An event is one immutable file under events/, named by its id
(e<epoch>.<4-digit count><hex>; ids from before the count have no
count), holding one line:
  <epoch><TAB><kind><TAB><subject><TAB><text>
Delivery to a wake target is recorded beside it, never in it: a mark file
marks/<target>/<id> holding submitted or staged.

Usage:
  mc-event.sh emit --program <p> [--now <epoch>] [--] <kind> <subject> [<text>]
      record an event and print its id. <kind> is kebab, at most 64
      characters; <subject> is the
      fleet field grammar (letters, digits, . _ = @ : -), at most 128
      characters; <text> carries no C0 or DEL byte and is at most 512
      bytes. A byte in the C1 range is accepted, since UTF-8 text uses it,
      but every reader drops it on the way to a terminal, so such text
      reads back mangled.
  mc-event.sh list --program <p> [--target <t> [--pending]] [--limit <n>] [<id>...]
      one <id><TAB><epoch><TAB><kind><TAB><subject><TAB><text> line per
      event (only the named ones, when ids are given), in id order, which
      is emission order (events of one second in the order they were
      raised, unless emitters ran at once); with --target a sixth
      field, the target's mark or -;
      --pending keeps only events the target has not been submitted. At
      most --limit events are printed (500 by default), the oldest first;
      when more match, stderr says how many were printed of how many. An
      event whose stored fields break the grammar emit enforces, or whose
      file is a symbolic link, is skipped with a warning on stderr.
  mc-event.sh mark --program <p> --target <t> submitted|staged <id>...
      record a delivery of each event. A submitted mark is final: staging
      never overwrites it. Every id is checked before any is marked; one
      that names no event (pruned since, say) is skipped and named on
      stderr, and the call exits 3 after marking the rest.
  mc-event.sh prune --program <p> [--now <epoch>]
      drop events, and their marks, older than
      mission_control_event_retention; prints `pruned<TAB><n>`.
  mc-event.sh prune --program <p> [--kind <k>] [--older-than <dur>]
      [--target <t> --submitted] [--gone] [--dry-run] [--now <epoch>]
      drop the events matching every filter given (their kind, older than a
      duration such as 1h, or submitted by the target and by every target
      that holds marks for the store, so no target loses an event it has not
      received; or whose subject is gone: a pending-prompt-overdue whose
      request is settled or, where that cannot be told, whose session is
      neither listed by the launcher nor live in the fleet registry, a
      pending-prompt none of whose requests a worker's journal still reads
      pending (for a worker on another host: whose request the last read of
      that worker there no longer lists, or whose record here was dropped,
      scripts/mc-remote.sh), a handover-requested or mission-control-announce naming a
      session that is not the program's holder, a merge-ready,
      readiness-due, ready-to-merge or ready-offer whose pull request
      (<owner>:<name>:<n>) is merged or closed; a read that fails or comes
      back empty, or a subject that cannot be resolved, keeps the event;
      with --kind only that kind is judged, and a pending-prompt needs no
      forge read),
      and their marks;
      prints `pruned<TAB><n>`, or `would-prune<TAB><n>` with --dry-run,
      which removes nothing. A filter is required with --dry-run.

Exit codes: 0 done; 1 the store cannot be read or written, an invalid
retention knob, or no scratch directory for --gone; 2 usage or a value
outside its grammar; 3 an id that names no event (mark).

Portable bash 3.2 / BSD tooling.
HELP
}
case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac
[ $# -ge 1 ] || usage
verb=$1
shift
program=""
target=""
pending=0
now=""
limit=500
kind=""
have_kind=0
older=""
have_older=0
submitted_only=0
gone_only=0
dry=0
args=()
while [ $# -gt 0 ]; do
  case $1 in
    --program | --target | --now | --limit | --kind | --older-than)
      [ $# -ge 2 ] || usage
      case $1 in
        --program) program=$2 ;;
        --target) target=$2 ;;
        --now) now=$2 ;;
        --limit) limit=$2 ;;
        --kind)
          kind=$2
          have_kind=1
          ;;
        --older-than)
          older=$2
          have_older=1
          ;;
      esac
      shift 2
      ;;
    --pending)
      pending=1
      shift
      ;;
    --submitted)
      submitted_only=1
      shift
      ;;
    --gone)
      gone_only=1
      shift
      ;;
    --dry-run)
      dry=1
      shift
      ;;
    --)
      shift
      while [ $# -gt 0 ]; do
        args+=("$1")
        shift
      done
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done
[ -n "$program" ] || usage
mc_valid_program "$program" || mc_usage_fail "invalid program name '$(sanitize_printable "$program")'"
if [ -n "$target" ]; then
  mc_valid_handle "$target" || mc_usage_fail "invalid target '$(sanitize_printable "$target")'"
fi
mc_now_arg "$now"
store=$(mc_event_store "$program") || mc_fail "cannot create the event store for '$program'"
if [ -L "$store" ] || [ -L "$store/events" ] || [ -L "$store/marks" ]; then
  mc_fail "the event store for '$program' is reached through a symbolic link"
fi
[ -r "$store/events" ] && [ -x "$store/events" ] || mc_fail "cannot read the event store for '$program'"
if [ -n "$target" ] && [ -L "$store/marks/$target" ]; then
  mc_fail "the marks for '$target' are a symbolic link"
fi

case $verb in
  emit)
    [ "${#args[@]}" -ge 2 ] && [ "${#args[@]}" -le 3 ] || usage
    kind=${args[0]}
    subject=${args[1]}
    text=${args[2]:-}
    mc_valid_kebab "$kind" && [ "${#kind}" -le 64 ] || mc_usage_fail "invalid event kind '$(sanitize_printable "$kind")'"
    mc_valid_handle "$subject" || mc_usage_fail "invalid event subject '$(sanitize_printable "$subject")'"
    if [ "${#text}" -gt 512 ] || ! mc_valid_text "$text"; then
      mc_usage_fail "event text carries a control character or is over 512 bytes"
    fi
    hex=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
    [ -n "$hex" ] || hex=$$
    # Events raised in one second sort by a zero-padded count ahead of the
    # random part, so list order is raise order. The next number is picked and
    # written under one lock, so racing emitters never share one. It is one
    # past the highest number a landed event holds (and never below the count), so a number is never
    # reused even when earlier ones are unwritten.
    pw_lock_trap_install
    pw_lock_acquire "$store/emit.lock" 600 || mc_fail "cannot take the emit lock for '$program'"
    seq=0
    n=0
    set +f
    for prior in "$store/events/e$NOW".*; do
      [ -e "$prior" ] || [ -L "$prior" ] || continue
      n=$((n + 1))
      held=${prior##*/}
      held=${held#"e$NOW."}
      held=${held%"${held#????}"}
      case $held in *[!0-9]* | '') continue ;; esac
      held=$((10#$held + 1))
      [ "$held" -le "$seq" ] || seq=$held
    done
    set -f
    [ "$seq" -ge "$n" ] || seq=$n
    [ "$seq" -le 9999 ] || {
      pw_lock_release "$store/emit.lock"
      mc_fail "more than 9999 events raised in second $NOW"
    }
    id="e$NOW.$(printf '%04d' "$seq")$hex"
    printf '%s\t%s\t%s\t%s\n' "$NOW" "$kind" "$subject" "$text" \
      | mc_write "$store/events/$id" || {
      pw_lock_release "$store/emit.lock"
      mc_fail "cannot write event $id"
    }
    pw_lock_release "$store/emit.lock"
    printf '%s\n' "$id"
    ;;
  list)
    [ "$pending" -eq 0 ] || [ -n "$target" ] || usage
    mc_valid_uint "$limit" && [ "$limit" -gt 0 ] || mc_usage_fail "--limit takes a count of at least one"
    shown=0
    total=0
    for id in ${args[@]+"${args[@]}"}; do
      valid_id "$id" || mc_usage_fail "invalid event id '$(sanitize_printable "$id")'"
    done
    if [ "${#args[@]}" -gt 0 ]; then
      # Named events are read by name, so the store's size costs nothing;
      # with --pending the target's marks are still all read.
      ids=$(
        set -o pipefail
        {
          submitted_ids
          printf '%s\n' "${args[@]}"
        } | sort -u | awk '/^- / { sent[substr($0, 3)] = 1; next } !($0 in sent)'
      ) || mc_fail "cannot list the events of '$program'"
      while IFS= read -r id; do
        list_one "$id"
      done <<EOF
$ids
EOF
    else
      # A mark decides whether an event counts, so with marks to read every
      # row is wanted here; without any, those past the limit are only counted.
      marked=0
      cap=$limit
      if [ -n "$target" ] && [ -d "$store/marks/$target" ]; then
        marked=1
        cap=0
      fi
      # A target that has been sent nearly everything reads only what is left:
      # one listing of the marks names the ids already submitted, and an id it
      # misses is only read below.
      rows=$(
        set -o pipefail
        {
          submitted_ids
          event_files
        } | event_rows "$cap"
      ) || mc_fail "cannot list the events of '$program'"
      mark=-
      while IFS= read -r row; do
        case $row in
          "") continue ;;
          "?"*)
            list_one "${row#?}"
            mark=-
            ;;
          +*) total=$((total + ${row#+})) ;;
          *)
            if [ "$marked" -eq 1 ]; then
              read_mark "${row%%	*}"
              [ "$pending" -eq 0 ] || [ "$mark" != submitted ] || continue
            fi
            print_row "$row"
            ;;
        esac
      done <<EOF
$rows
EOF
    fi
    [ "$total" -le "$shown" ] || printf '%s\n' "$prog: listed the first $shown of $total events (--limit $limit); prune the store or raise --limit" >&2
    ;;
  mark)
    [ -n "$target" ] && [ "${#args[@]}" -ge 2 ] || usage
    state=${args[0]}
    case $state in
      submitted | staged) ;;
      *) usage ;;
    esac
    for id in "${args[@]:1}"; do
      valid_id "$id" || mc_usage_fail "invalid event id '$(sanitize_printable "$id")'"
    done
    mkdir -p "$store/marks/$target" || mc_fail "cannot create the marks for '$target'"
    missing=0
    for id in "${args[@]:1}"; do
      if [ ! -f "$store/events/$id" ]; then
        printf '%s\n' "$prog: no event $id" >&2
        missing=1
        continue
      fi
      if [ "$state" = submitted ]; then
        # A mark not there yet is created in place, with no process of its
        # own: a new target's backlog is marked by the thousand. One that is
        # there, or appears meanwhile, is replaced whole.
        if [ ! -e "$store/marks/$target/$id" ] && [ ! -L "$store/marks/$target/$id" ]; then
          set -C
          if { printf 'submitted\n' >"$store/marks/$target/$id"; } 2>/dev/null; then
            set +C
            continue
          fi
          set +C
        fi
        printf 'submitted\n' | mc_write "$store/marks/$target/$id" || mc_fail "cannot mark $id"
      elif [ ! -e "$store/marks/$target/$id" ]; then
        # Created only where no mark exists, so a staging that races a
        # submission never overwrites it.
        (
          set -C
          printf 'staged\n' >"$store/marks/$target/$id"
        ) 2>/dev/null || [ -e "$store/marks/$target/$id" ] || mc_fail "cannot mark $id"
      fi
    done
    [ "$missing" -eq 0 ] || exit 3
    ;;
  prune)
    [ "${#args[@]}" -eq 0 ] || usage
    nl='
'
    if [ "$have_kind" -eq 1 ] || [ "$have_older" -eq 1 ] || [ "$submitted_only" -eq 1 ] || [ "$gone_only" -eq 1 ]; then
      # A filtered prune: the events matching every filter given, and their
      # marks. --dry-run counts them and removes nothing.
      [ "$have_kind" -eq 0 ] || { [ -n "$kind" ] && mc_valid_kebab "$kind"; } || mc_usage_fail "invalid event kind '$(sanitize_printable "$kind")'"
      [ "$submitted_only" -eq 0 ] || [ -n "$target" ] || mc_usage_fail "--submitted takes --target"
      cutoff=""
      if [ "$have_older" -eq 1 ]; then
        older_secs=$(mc_seconds "$older") || mc_usage_fail "--older-than takes a duration such as 30m or 7d"
        cutoff=$((NOW - older_secs))
      fi
      # The gone ids are kept as one empty file each in a scratch directory,
      # so the per-event test is a lookup, not a scan of one long string.
      gone_dir=""
      if [ "$gone_only" -eq 1 ]; then
        gone_rows=$(mc_event list --program "$program" --limit 1000000 2>/dev/null) || mc_fail "cannot list the events of '$program'"
        # Only the kind asked for is judged, so a prune of prompts never asks
        # the forge about pull requests.
        [ -z "$kind" ] || gone_rows=$(printf '%s\n' "$gone_rows" | K=$kind awk -F '\t' '$3 == ENVIRON["K"]')
        gone_dir=$(mktemp -d "${TMPDIR:-/tmp}/mc-event-gone.XXXXXX") || mc_fail "cannot make a scratch directory"
        trap 'rm -rf "$gone_dir"' EXIT
        while IFS= read -r gone_id; do
          valid_id "$gone_id" && : >"$gone_dir/$gone_id"
        done <<EOF
$(printf '%s\n' "$gone_rows" | mc_event_gone "$program")
EOF
      fi
      n=0
      drop=""
      ids=$(old_ids "$cutoff") || mc_fail "cannot list the events of '$program'"
      while IFS= read -r id; do
        f="$store/events/$id"
        [ -n "$id" ] && [ -f "$f" ] || continue
        [ "$gone_only" -eq 0 ] || [ -e "$gone_dir/$id" ] || continue
        if [ -n "$kind" ]; then
          IFS="	" read -r ev_at ev_kind _ <"$f" || continue
          [ "$ev_kind" = "$kind" ] || continue
        fi
        if [ "$submitted_only" -eq 1 ]; then
          # Submitted by the named target, and by every target that holds
          # marks for the store, so no target loses an event it has not
          # received.
          t_mk=-
          if [ -f "$store/marks/$target/$id" ]; then
            IFS= read -r t_mk <"$store/marks/$target/$id" || t_mk=-
          fi
          [ "$t_mk" = submitted ] || continue
          all_mk=1
          set +f
          for md in "$store/marks"/*; do
            [ -d "$md" ] && [ ! -L "$md" ] || continue
            mk=-
            if [ -f "$md/$id" ]; then
              IFS= read -r mk <"$md/$id" || mk=-
            fi
            [ "$mk" = submitted ] || all_mk=0
          done
          set -f
          [ "$all_mk" -eq 1 ] || continue
        fi
        drop+="${drop:+$nl}$id"
        n=$((n + 1))
      done <<EOF
$ids
EOF
      [ "$dry" -eq 1 ] || drop_events "$drop" || mc_fail "cannot prune every event of '$program'"
      if [ "$dry" -eq 1 ]; then
        printf 'would-prune\t%s\n' "$n"
      else
        printf 'pruned\t%s\n' "$n"
      fi
      exit 0
    fi
    [ "$dry" -eq 0 ] || mc_usage_fail "--dry-run takes a filter (--kind, --older-than, --submitted or --gone)"
    retention=$(mc_knob mission_control_event_retention mc_parse_cadence) || exit 1
    cutoff=$((NOW - $(mc_seconds "$retention")))
    n=0
    drop=""
    ids=$(old_ids "$cutoff") || mc_fail "cannot list the events of '$program'"
    while IFS= read -r id; do
      [ -n "$id" ] && [ -f "$store/events/$id" ] || continue
      drop+="${drop:+$nl}$id"
      n=$((n + 1))
    done <<EOF
$ids
EOF
    drop_events "$drop" || mc_fail "cannot prune every event of '$program'"
    printf 'pruned\t%s\n' "$n"
    ;;
  *) usage ;;
esac
