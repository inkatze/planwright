#!/bin/sh
# step-events-audit.sh — judge step records against the session that wrote them.
# Usage: step-events-audit.sh --worktree <dir> --records <file> [--run <id>]...
#   --records  `step-record.sh list --effective` output (a start or end corrected
#              by step-record.sh supersede is the one judged); --run restricts
#              the runs.
# A record is hand-written by the session it describes, so its claims are held
# against that session's stream-json events.jsonl: one whose `cwd` is the
# worktree, or one launched elsewhere whose events name its path (it vouches for
# a Skill start and the Agent calls of the session holding that Skill call,
# never the fix-round floor; which are read: find_sessions). Faults:
#   - an in-session skill step starts on the second of its Skill tool call;
#   - a polish or self-review recorded passed or applied has an Agent tool
#     call inside its span;
#   - a fix-round step does not start before the first event of the earliest
#     session live at its end (any session when none is), unless it repeats
#     the start of an earlier run's record of the same step;
#   - a polish recorded passed ended on its start head (record alone).
#
# Output:
#   fault<TAB><run>:<point>:<seq><TAB><step><TAB><message>
#   unverified<TAB><run>:<point>:<seq><TAB><step><TAB><why>
# unverified: events unreachable, unreadable, without timestamps or Skill/Agent
# calls, or no session launched in the worktree (no floor; no call shown absent).
# Exit 0 no fault, 1 a fault, 2 usage, 4 the records cannot be read.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
TAB=$(printf '\t')

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

die() {
  printf 'step-events-audit: %s\n' "$2" >&2
  exit "$1"
}

worktree='' records='' runs=''
while [ $# -gt 0 ]; do
  case $1 in
    --worktree | --records | --run) [ $# -ge 2 ] || die 2 "$1: needs a value" ;;
    *) die 2 "usage: step-events-audit.sh --worktree <dir> --records <file> [--run <id>]..." ;;
  esac
  case $1 in
    --worktree) worktree=$2 ;;
    --records) records=$2 ;;
    --run) runs="$runs $2" ;;
  esac
  shift 2
done
[ -n "$worktree" ] && [ -n "$records" ] || die 2 "--worktree and --records are required"
[ -f "$records" ] || die 4 "--records: not a readable file"
worktree=$(cd -P -- "$worktree" && pwd -P) || die 2 "--worktree: not a directory"

work=$(mktemp -d "${TMPDIR:-/tmp}/step-events-audit.XXXXXX") || die 4 "cannot create a temporary directory"
trap 'rm -rf "$work"' EXIT

# The fleet archive keeps every retired session (thousands, gigabytes), so the
# audit opens only the events of sessions its records can rest on: the
# worktree's own and those its records name, and reads the rest of the archive
# only through the bounded residual scan below.

# index_sessions <root>: one `<events file><TAB><cwd><TAB><session id>` line per
# stream-json session with a plain events file. Reads each session's small cwd
# and session files, never its events.
index_sessions() {
  for d in "$1"/streamjson/*/; do
    [ -f "${d}events.jsonl" ] && [ ! -L "${d}events.jsonl" ] || continue
    c='' s=''
    [ ! -f "${d}cwd" ] || read -r c <"${d}cwd" || [ -n "$c" ] || c=''
    [ ! -f "${d}session" ] || read -r s <"${d}session" || [ -n "$s" ] || s=''
    case $c$s in *"$TAB"*) continue ;; esac
    printf '%s\t%s\t%s\n' "${d}events.jsonl" "$c" "$s"
  done
}

# claims: one `<session><TAB><start>` line per in-session skill record judged
# here and not skipped, the only records a session launched elsewhere can vouch
# for (the fix-round floor rests on the worktree's own sessions).
claims() {
  awk -F '\t' -v RUNS="$runs" '
    function flush(   n, parts, b) {
      if (!inrec) return
      inrec = 0
      n = split(path, parts, "/"); b = parts[n]
      if (b !~ /^[0-9][0-9][0-9]-step-[a-z][a-z-]*\.rec$/ || F["type"] != "step") return
      if (RUNS != "" && index(" " RUNS " ", " " parts[n - 1] " ") == 0) return
      if (F["kind"] == "skill" && F["hosting"] == "in-session" && F["outcome"] != "skipped")
        print F["session"] "\t" F["start"]
    }
    $1 == "record" { flush(); inrec = 1; path = $2; split("", F); next }
    $0 == "" { flush(); next }
    inrec { k = $1; if (!(k in F)) F[k] = substr($0, length(k) + 2) }
    END { flush() }' "$records"
}

# plan_sessions: from the index and the claims, print `own<TAB><file>` per
# session launched in the worktree, `named<TAB><file>` per session a claim names
# (by stream-json directory or harness session id), and, when a claim names no
# session the index holds, `since<TAB><touch -t stamp><TAB><stamp>`: an hour
# before its earliest start. A session that holds a call at or after a start
# was written after it, so one last written before every such start cannot
# vouch for any; the hour absorbs clock and write lag.
plan_sessions() {
  # Through the environment: -v would read a backslash in the path as an escape.
  WT=$worktree awk -F '\t' '
    function days(y, m, d,   era, yoe, doy, doe) {
      if (m <= 2) y--
      era = int(y / 400); yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return era * 146097 + doe - 719468
    }
    function civil(z,   era, doe, yoe, doy, mp, d, m) {
      z += 719468
      era = int(z / 146097); doe = z - era * 146097
      yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
      doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
      mp = int((5 * doy + 2) / 153)
      d = doy - int((153 * mp + 2) / 5) + 1
      m = mp + (mp < 10 ? 3 : -9)
      Y = yoe + era * 400 + (m <= 2); M = m; D = d
    }
    FILENAME == ARGV[1] {
      if ($2 == ENVIRON["WT"]) { print "own\t" $1; own[$1] = 1 }
      base = $1; sub(/\/events\.jsonl$/, "", base); sub(/.*\//, "", base)
      file[base] = file[base] SUBSEP $1
      if ($3 != "") file[$3] = file[$3] SUBSEP $1
      next
    }
    {
      if ($1 != "" && ($1 in file)) {
        n = split(substr(file[$1], 2), f, SUBSEP)
        for (i = 1; i <= n; i++) if (!(f[i] in own) && !(f[i] in seen)) { seen[f[i]] = 1; print "named\t" f[i] }
        next
      }
      # A start of another shape matches no call, so it needs no session.
      if ($2 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/ && (floor == "" || $2 < floor)) floor = $2
    }
    END {
      if (floor == "") exit
      e = days(substr(floor, 1, 4) + 0, substr(floor, 6, 2) + 0, substr(floor, 9, 2) + 0) * 86400 \
        + substr(floor, 12, 2) * 3600 + substr(floor, 15, 2) * 60 + substr(floor, 18, 2) - 3600
      s = e % 86400
      civil((e - s) / 86400)
      h = int(s / 3600); mi = int(s % 3600 / 60); sc = s % 60
      printf "since\t%04d%02d%02d%02d%02d.%02d\t%04d-%02d-%02dT%02d:%02d:%02dZ\n", Y, M, D, h, mi, sc, Y, M, D, h, mi, sc
    }' "$work/index" "$work/claims"
}

# names_worktree <file>...: print each file whose events name this worktree's
# path. The path must end where a path ends (a separator, quote, space, escape
# or shell delimiter), so a longer path that begins with it is not this
# worktree. step-record.sh's event_files uses the same patterns; change both
# together.
names_worktree() {
  nice -n 10 grep -aFl -e "$worktree/" -e "$worktree\"" -e "$worktree " -e "$worktree\\" -e "$worktree'" \
    -e "$worktree;" -e "$worktree)" -- "$@" 2>/dev/null
  return 0
}

# residual_scan <root> <touch -t stamp> <iso stamp>: print the events file of
# every session written since the stamp that $work/files does not hold, and say
# on stderr how many and since when. Records that name no session are vouched
# for by whichever session names the worktree, so this searches those written
# since the run's earliest such start, at low priority.
residual_scan() {
  if TZ=UTC0 touch -t "$2" "$work/since"; then
    nice -n 10 find "$1/streamjson" -maxdepth 2 -name events.jsonl -type f -newer "$work/since" -print \
      >"$work/recent" 2>/dev/null
    rs_bound="written since $3"
  else
    nice -n 10 find "$1/streamjson" -maxdepth 2 -name events.jsonl -type f -print >"$work/recent" 2>/dev/null
    rs_bound="unbounded, since $3 could not be set as a file time"
  fi
  awk 'FILENAME == ARGV[1] { own[$0] = 1; next } !($0 in own)' "$work/files" "$work/recent" >"$work/residual"
  printf 'step-events-audit: residual scan (niced) of %s sessions %s, for records that name no session\n' \
    "$(awk 'END { print NR }' "$work/residual")" "$rs_bound" >&2
  cat "$work/residual"
}

# find_sessions: write the own sessions' events files to $work/files and the
# named ones' (the claims' sessions, then the residual scan's, each naming the
# worktree's path and launched elsewhere) to $work/named.
find_sessions() {
  : >"$work/files"
  : >"$work/named"
  root=$(/bin/sh "$script_dir/fleet-state.sh" root) || return 0
  index_sessions "$root" >"$work/index"
  claims >"$work/claims"
  plan_sessions >"$work/plan"
  : >"$work/candidates"
  # The plan lists every own line before its one since line.
  while IFS=$TAB read -r kind arg since_iso; do
    case $kind in
      own) printf '%s\n' "$arg" >>"$work/files" ;;
      named) printf '%s\n' "$arg" >>"$work/candidates" ;;
      since) residual_scan "$root" "$arg" "$since_iso" >>"$work/candidates" ;;
    esac
  done <"$work/plan"
  # Batched greps (a fork per session costs seconds on a host with many).
  sort -u "$work/candidates" >"$work/unique" || return 0
  set --
  while IFS= read -r f; do
    set -- "$@" "$f"
    if [ $# -ge 200 ]; then
      names_worktree "$@"
      set --
    fi
  done <"$work/unique" >"$work/named"
  [ $# -eq 0 ] || names_worktree "$@" >>"$work/named"
}

# events_rows <firsts: true|false> <source> [<file>...]: the rows of events read
# from the files or standard input. Line by line, so a live session's
# half-written last line drops only itself; a tool input is written by the
# session under audit, so it loses its tabs and line breaks before it can shape
# a row. `first` rows (when a session opened and closed) come from the
# worktree's own sessions only: the fix-round floor rests on them. Each call
# row carries its source, `own` or the events file of a session that only names
# the worktree.
events_rows() {
  firsts=$1 src=$2
  shift 2
  # shellcheck disable=SC2016 # a jq program
  jq -R -r --argjson firsts "$firsts" --arg src "$src" 'input_filename as $f | (fromjson? // empty) | objects
    | select((.timestamp | type) == "string"
        and (.timestamp | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$")))
    | (.timestamp[0:19] + "Z") as $t
    | (if $firsts then "first\t" + $t + "\t" + $f else empty end),
      ((.message.content? // [])[]? | select(type == "object" and .type == "tool_use")
        | select(.name == "Skill" or .name == "Agent" or .name == "Task")
        | "call\t" + $t + "\t" + .name + "\t"
          + ((.input.skill? // "") | tostring | gsub("[\t\n\r]"; " ")) + "\t" + $src)' "$@"
}

: >"$work/events.tsv"
have_events=0 why='the session events are not reachable' have_own=0 unreadable=0
find_sessions
if [ -s "$work/files" ] || [ -s "$work/named" ]; then
  if [ -z "$(command -v jq)" ]; then
    why='jq is not installed, so the session events cannot be read' unreadable=1
  else
    ok=1
    if [ -s "$work/files" ]; then
      set --
      while IFS= read -r f; do set -- "$@" "$f"; done <"$work/files"
      events_rows true own "$@" >>"$work/events.tsv" || ok=0
    fi
    # Only the lines that can make a call row are parsed: a long hub session
    # that names the worktree is megabytes of other events. The harness writes
    # compact JSON, which these patterns assume.
    while [ "$ok" -eq 1 ] && IFS= read -r f; do
      grep -aF -e '"name":"Skill"' -e '"name":"Agent"' -e '"name":"Task"' -- "$f" 2>/dev/null \
        | events_rows false "$f" >>"$work/events.tsv" || ok=0
    done <"$work/named"
    if [ "$ok" -eq 0 ]; then
      why='the session events cannot be parsed' unreadable=1
    elif [ -s "$work/events.tsv" ]; then
      have_events=1
    elif [ -s "$work/files" ]; then
      why='the session events carry no timestamps'
    else
      why='no session that names the worktree holds a timestamped Skill or Agent call'
    fi
  fi
fi
# The fix-round floor, and the proof that a call is absent, rest on the
# worktree's own sessions alone. A fix-round record alone takes no residual
# scan, so it is told the reason from the own sessions, not from the others.
why_own=$why
nolaunch='no session was launched in the worktree, so no floor can be set and no call shown absent'
if [ "$have_events" -eq 0 ]; then
  if [ -s "$work/index" ] && [ ! -s "$work/files" ] && [ "$unreadable" -eq 0 ]; then
    why_own=$nolaunch
  fi
elif [ "$have_events" -eq 1 ]; then
  if grep -q '^first' "$work/events.tsv"; then
    have_own=1
  elif [ -s "$work/files" ]; then
    why_own='the session events carry no timestamps'
  else
    why_own=$nolaunch
  fi
fi

hint='; a misdated start is corrected, not re-recorded, with step-record.sh supersede (cite the session event)'
awk -F '\t' -v RUNS="$runs" -v HAVE="$have_events" -v HAVEOWN="$have_own" -v WHY="$why" -v WHYOWN="$why_own" -v HINT="$hint" '
  function days(y, m, d,   era, yoe, doy, doe) {
    if (m <= 2) y--
    era = int(y / 400); yoe = y - era * 400
    doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
    return era * 146097 + doe - 719468
  }
  function epoch(t) {
    return days(substr(t, 1, 4) + 0, substr(t, 6, 2) + 0, substr(t, 9, 2) + 0) * 86400 \
      + substr(t, 12, 2) * 3600 + substr(t, 15, 2) * 60 + substr(t, 18, 2)
  }
  function absdiff(a, b) { a = epoch(a) - epoch(b); return a < 0 ? -a : a }
  function skill_name(t,   w, n) {
    sub(/^\//, "", t); split(t, w, " "); t = w[1]
    if (t ~ /\/SKILL\.md$/) { n = split(t, w, "/"); t = w[n - 1] }
    sub(/^[^:]*:/, "", t)
    return t
  }
  function fault(msg) { print "fault\t" id "\t" F["step"] "\t" msg; bad = 1 }
  function unverified(why) { print "unverified\t" id "\t" F["step"] "\t" why }
  function judge(   sk, o, near, d, best, i, got, span, s, e, floor) {
    o = F["outcome"]
    sk = F["kind"] == "skill" ? skill_name(F["target"]) : ""
    if (o == "passed" && (sk == "polish" || F["step"] == "polish") && F["head"] != F["end-head"])
      fault("polish recorded passed, but the head moved (head " F["head"] ", end-head " F["end-head"] "); a polish that moved the head is recorded applied")
    if (o == "skipped") return
    s = F["start"]; e = F["end"]
    need1 = F["kind"] == "skill" && F["hosting"] == "in-session"
    need2 = need1 && (sk == "polish" || sk == "self-review") && (o == "passed" || o == "applied")
    need5 = F["step"] ~ /^fix-round/
    if (!(need1 || need5)) return
    if (!HAVE && need1) { unverified(WHY); return }
    if (need5 && !HAVEOWN) { unverified(WHYOWN); return }
    if (need1) {
      best = -1; got = 0; split("", from)
      for (i = 1; i <= nsk[sk]; i++) {
        if (skt[sk, i] == s) { got = 1; from[sks[sk, i]] = 1; continue }
        d = absdiff(skt[sk, i], s)
        if (best < 0 || d < best) { best = d; near = skt[sk, i] }
      }
      # With no session launched in the worktree, sessions that merely name it
      # cannot prove a call absent.
      if (!got && !HAVEOWN) { unverified(WHYOWN); return }
      if (!got) fault("start " s " is not the second of the " sk " Skill call; the session events show " (nsk[sk] ? "its nearest call at " near : "no such call") HINT)
    }
    if (need2) {
      span = 0
      # A session that only names the worktree vouches for an Agent call only
      # when it is the one whose Skill call vouched for the start (a start that
      # matched no call is already a fault).
      for (i = 1; i <= nag; i++) if (agt[i] >= s && agt[i] <= e && (ags[i] == "own" || !got || (ags[i] in from))) { span = 1; break }
      if (!span) fault("recorded " o ", but the session events show no Agent tool call between " s " and " e)
    }
    if (need5) {
      floor = ""
      for (i in sf) if (sf[i] <= e && sl[i] >= e && (floor == "" || sf[i] < floor)) floor = sf[i]
      if (floor == "") floor = first
      if (floor != "" && s < floor && !(((F["step"] SUBSEP s) in rstart) && rstart[F["step"] SUBSEP s] != curun)) fault("start " s " is before the session first event at " floor HINT)
    }
  }
  # A round repeated in a later run by a fresh records worker keeps the start of
  # the earlier record of that round; only the start of an earlier run counts.
  function note_start(run) {
    if (!((F["step"] SUBSEP F["start"]) in rstart)) rstart[F["step"] SUBSEP F["start"]] = run
  }
  function flush(   n, parts, b) {
    if (!inrec) return
    inrec = 0
    n = split(path, parts, "/"); b = parts[n]
    if (b !~ /^[0-9][0-9][0-9]-step-[a-z][a-z-]*\.rec$/) return
    if (F["type"] != "step") return
    if (RUNS != "" && index(" " RUNS " ", " " parts[n - 1] " ") == 0) { note_start(parts[n - 1]); return }
    id = parts[n - 1] ":" substr(b, 10, length(b) - 13) ":" substr(b, 1, 3)
    curun = parts[n - 1]
    judge()
    note_start(parts[n - 1])
  }
  FILENAME == ARGV[1] {
    if ($1 == "first") {
      if (first == "" || $2 < first) first = $2
      if (!($3 in sf) || $2 < sf[$3]) sf[$3] = $2
      if (!($3 in sl) || $2 > sl[$3]) sl[$3] = $2
    }
    else if ($1 == "call" && $3 == "Skill") { sk = $4; sub(/^[^:]*:/, "", sk); skt[sk, ++nsk[sk]] = $2; sks[sk, nsk[sk]] = $5 }
    else if ($1 == "call") { agt[++nag] = $2; ags[nag] = $5 }
    next
  }
  $1 == "record" { flush(); inrec = 1; path = $2; split("", F); next }
  $0 == "" { flush(); next }
  inrec { k = $1; if (!(k in F)) F[k] = substr($0, length(k) + 2) }
  END { flush(); exit bad ? 1 : 0 }
' "$work/events.tsv" "$records"
