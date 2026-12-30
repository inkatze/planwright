# shellcheck shell=sh
# shellcheck disable=SC2154 # `me`, `script_dir`, `self`, `rx_*` and the like are set by fleet-streamjson.sh
# fleet-relaunch-lib.sh — what fleet-streamjson.sh keeps so that a session can
# be brought back as it was launched, and the relaunch that does it. Sourced by
# that script, whose helpers it uses; it runs nothing by itself.
#
# Each file it keeps in a worker's state directory is described where it is
# written: launch-record, runs, kept/, steers-read, steers-settled, restart and
# restart.d/. launch-message holds the id of the launch message.
#
# A receipt (steer-acks) never counts as read here: the session writes it a
# moment before the conversation file, and can stop between the two.
unset CDPATH

LAUNCH_RECORD="$script_dir/fleet-launch-record.sh"
CONVERSATION="$script_dir/fleet-conversation.sh"
RESTART_CHECK="$script_dir/fleet-restart-check.sh"

# --- what a launch and a steer keep -----------------------------------------

# planwright_version <root> — the version its plugin manifest names.
planwright_version() {
  pv_v=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9.+-]*\)".*/\1/p' \
    "$1/.claude-plugin/plugin.json" 2>/dev/null | head -n 1) || pv_v=''
  printf '%s\n' "${pv_v:-unknown}"
}

# conversation_size <dir> — the size of the session's conversation file, `-`
# when it cannot be told, 0 before a session has named itself.
conversation_size() {
  cz_sid=$(cat "$1/session" 2>/dev/null) || cz_sid=''
  if ! valid_reqid "$cz_sid"; then
    printf '0\n'
  elif cz_file=$(/bin/sh "$CONVERSATION" file "$cz_sid" 2>/dev/null </dev/null); then
    file_bytes "$cz_file"
    printf '\n'
  else
    printf '%s\n' -
  fi
}

# run_record <dir> <launch|resume> <planwright-version> — one start, recorded
# before the session is there; non-zero when it could not be. A `run` row holds
# the epoch, launch or resume, the size of the event stream and of the
# conversation file at that moment (`-` when it could not be told) and
# planwright's version.
run_record() {
  rr_now=$(now_epoch) || rr_now=0
  rr_conv=0
  [ "$2" = launch ] || rr_conv=$(conversation_size "$1")
  runs_ok "$1" || return 1
  printf 'run\t%s\t%s\t%s\t%s\t%s\n' "$rr_now" "$2" "$(file_bytes "$1/events.jsonl")" "$rr_conv" "$3" >>"$1/runs"
}

# run_versions <dir> <init-line> — the versions the session itself names, as an
# `init` row of runs: the epoch, Claude Code's version and the model.
# Every turn writes an init event, so a row is added only for a change or for
# the first one of a start.
run_versions() {
  rv_row=$(sanitize_printable "$(json_field "$2" claude_code_version)" unknown | cut -c1-64)$TAB$(sanitize_printable "$(json_field "$2" model)" unknown | cut -c1-128)
  [ "$rv_row" != "${rv_said:-}" ] || return 0
  rv_said=$rv_row
  rv_now=$(now_epoch) || rv_now=0
  { [ -f "$1/runs" ] && [ ! -L "$1/runs" ] && printf 'init\t%s\t%s\n' "$rv_now" "$rv_row" >>"$1/runs"; } \
    || printf '%s\n' "$me: the versions of this session could not be recorded in $1" >&2
}

# end_row <file> — end a last row that was cut off, so that the next one stands
# on a line of its own.
end_row() {
  [ ! -s "$1" ] || [ "$(tail -c 1 "$1" | wc -l | tr -d ' ')" = 1 ] || printf '\n' >>"$1"
}

# kept_reset <dir> — a fresh launch: nothing of an earlier session is kept,
# and the steers it was sent are not this one's: kept/since says how many rows
# `steers` held at the launch, one that was cut off included. steers-settled
# stays, as `steers` does: without it the scan would report what an earlier
# restart answered for.
kept_reset() {
  rm -rf -- "$1/kept" "$1/steers-read" || return 1
  # not-a-lock: just removed, and the launch election keeps others out.
  mkdir -m 700 -- "$1/kept" || return 1
  kr_n=0
  end_row "$1/steers" || return 1
  [ ! -f "$1/steers" ] || kr_n=$(wc -l <"$1/steers" | tr -d ' ')
  printf '%s\n' "$kr_n" >"$1/kept/since"
}

# steer_from <dir> — the place in the conversation file a steer sent now comes
# after. Until a fresh session named itself (an `init` row then follows its
# `run` row), <dir>/session can still name the one before it, whose file says
# nothing about this one.
steer_from() {
  case $(tail -n 1 "$1/runs" 2>/dev/null) in
    "run$TAB"*"${TAB}launch$TAB"*) printf '0\n' ;;
    *) conversation_size "$1" ;;
  esac
}

# steer_store <dir> <id> <frame-file> <from> <override> — keep one instruction
# before it is sent, whole or not at all: <id>.frame as it is sent, <id>.from
# what steer_from said just before, <id>.override the reason of a --retask.
steer_store() {
  # Another steer may make it first.
  [ -d "$1/kept" ] || mkdir -m 700 -- "$1/kept" 2>/dev/null || [ -d "$1/kept" ] || return 1 # not-a-lock: a folder to keep files in
  printf '%s\n' "$4" >"$1/kept/$2.from" \
    && { [ -z "$5" ] || printf '%s\n' "$5" >"$1/kept/$2.override"; } \
    && cp -- "$3" "$1/kept/.$2.frame" && mv -f -- "$1/kept/.$2.frame" "$1/kept/$2.frame" && return 0
  steer_drop "$1" "$2"
  return 1
}

# steer_drop <dir> <id>
steer_drop() {
  rm -f -- "$1/kept/$2.frame" "$1/kept/.$2.frame" "$1/kept/$2.from" "$1/kept/$2.override"
}

# kept_any <dir> — an instruction is kept.
kept_any() {
  [ -d "$1/kept" ] && [ ! -L "$1/kept" ] \
    && [ -n "$(find "$1/kept" -maxdepth 1 -name '[0-9a-f]*.frame' -print 2>/dev/null | head -n 1)" ]
}

# kept_prune <dir> — drop the kept instructions the conversation file holds,
# their ids going to steers-read.
# The file is read only when a kept one has its receipt and the file has grown
# since it was last read for this: a long conversation is slow to read.
kept_prune() {
  kept_any "$1" && [ -f "$1/steer-acks" ] && [ ! -L "$1/steer-acks" ] || return 0
  kp_due=0
  while IFS="$TAB" read -r _ kp_id; do
    valid_reqid "$kp_id" && [ -f "$1/kept/$kp_id.frame" ] || continue
    kp_due=1
    break
  done <"$1/steer-acks"
  [ "$kp_due" = 1 ] || return 0
  kp_size=$(conversation_size "$1")
  [ "$kp_size" != - ] && [ "$kp_size" != "$(cat "$1/kept/looked" 2>/dev/null)" ] || return 0
  kp_conv=$(/bin/sh "$CONVERSATION" file "$(cat "$1/session")" 2>/dev/null </dev/null) || return 0
  kp_out=$(/bin/sh "$CONVERSATION" read "$kp_conv" "$1/kept" 2>/dev/null </dev/null) || return 0
  while read -r kp_v kp_id; do
    { [ "$kp_v" = read ] && valid_reqid "$kp_id"; } || continue
    printf '%s\n' "$kp_id" >>"$1/steers-read" && steer_drop "$1" "$kp_id"
  done <<KEPT
$kp_out
KEPT
  printf '%s\n' "$kp_size" >"$1/kept/looked"
}

# --- a restart that is not over ---------------------------------------------

# restart_state <dir> — set re_state and re_token from <dir>/restart, which is
# `<state> <token> <epoch>`: checking (nothing touched yet), stopping, sending,
# held (a person has to release the messages) or halfway. An empty state is no
# restart, `unreadable` one nobody may act on.
restart_state() {
  re_state='' re_token=''
  [ -e "$1/restart" ] || [ -L "$1/restart" ] || return 0
  re_state=unreadable
  [ -f "$1/restart" ] && [ ! -L "$1/restart" ] || return 0
  read -r rs_s rs_t rs_e <"$1/restart" 2>/dev/null || return 0
  case $rs_s in checking | stopping | sending | held | halfway) ;; *) return 0 ;; esac
  valid_reqid "$rs_t" && valid_posnum "$rs_e" || return 0
  re_state=$rs_s re_token=$rs_t
}

# restart_set <dir> <state> <token> — written whole by rename.
restart_set() {
  rs_now=$(now_epoch) || return 1
  printf '%s %s %s\n' "$2" "$3" "$rs_now" >"$1/.restart.$$" && mv -f -- "$1/.restart.$$" "$1/restart"
}

# relaunch_held <dir> — a live process holds the relaunch election.
relaunch_held() {
  [ -L "$1/relaunch.lock" ] || return 1
  rh_tok=$(pw_lock_owner "$1/relaunch.lock") && [ -n "$rh_tok" ] && pw_lock_owner_alive "$rh_tok"
}

# restart_gate <dir> <worker> <verb> — refuse a steer, launch, recover or
# relaunch while a restart of the worker is not over, unless it is the
# restart's own (PLANWRIGHT_RESTART_TOKEN). The caller asks under the lock its
# verb takes, which the restart looks at after it recorded itself: one of the
# two always sees the other. A relaunch comes with the election in its own
# hands, so what stands there is cut off. A restart cut off before it touched
# anything is none, and the relaunch clears it away: the recover it ends in
# would take it for one under way.
restart_gate() {
  restart_state "$1"
  [ -n "$re_state" ] || return 0
  [ -z "$re_token" ] || [ "${PLANWRIGHT_RESTART_TOKEN:-}" != "$re_token" ] || return 0
  if [ "$re_state" = unreadable ]; then
    rg_why="the record of a restart of it cannot be read ($1/restart)"
  elif [ "$3" != relaunch ] && relaunch_held "$1"; then
    rg_why='a restart of it is under way; try again once it is over'
  else
    case $re_state in
      checking)
        [ "$3" = relaunch ] || return 0
        rm -f -- "$1/restart" && return 0
        rg_why="the record of a restart that was cut off cannot be removed ($1/restart)"
        ;;
      held)
        rg_why="its messages are held after a restart until a person releases them: fleet-streamjson.sh release $2"
        worker_alive "$1" || rg_why="its messages were held after a restart and its session has ended since, so they cannot be released; removing $1/restart gives the restart up ($1/restart.d/report names them)"
        ;;
      *) rg_why="a restart of it stopped half-way ($1/restart.d/report); removing $1/restart gives it up" ;;
    esac
  fi
  printf '%s\n' "$me: $3 refused for worker $2, nothing written: $rg_why" >&2
  return 1
}

# --- the as-launched relaunch -----------------------------------------------

# The one message a restarted session is sent before its own instructions. It
# asks for nothing the session was not doing.
RESTART_MESSAGE='[planwright restart -> %s]
This session was restarted. Its conversation and its files were kept. No new work is asked of you: go on only with what you were already doing. If you do not know how your last action ended, check that before you repeat it. If you had asked a question that was not answered, ask it again.'

restart_read_bound=${PLANWRIGHT_RESTART_READ_SECONDS:-180}

# runs_ok <dir> — a start can be added to its `runs`.
runs_ok() {
  [ ! -L "$1/runs" ] && { [ ! -e "$1/runs" ] || { [ -f "$1/runs" ] && [ -w "$1/runs" ]; }; }
}

# start_recordable <dir> — the next start of the worker can record itself.
start_recordable() {
  /bin/sh "$LAUNCH_RECORD" ready "$1" </dev/null && runs_ok "$1"
}

# restart_refuse <why> — nothing was touched and the session still runs.
restart_refuse() {
  printf '%s\n' "$me: as-launched relaunch refused for $worker, which was left running: $(sanitize_printable "$1" unknown)" >&2
  exit "${2:-3}"
}

# restart_bound_ok — a bound that is no number would fail in the middle of the
# wait, after a message was sent.
restart_bound_ok() {
  valid_posnum "$restart_read_bound" || {
    printf '%s\n' "$me: PLANWRIGHT_RESTART_READ_SECONDS must be a whole number of seconds" >&2
    exit 2
  }
}

# restart_begin <dir> — from here on nobody else steers, launches, recovers or
# relaunches the worker. Sets rl_token.
restart_begin() {
  restart_bound_ok
  { rl_token=$(uuid_v4) && journal_lock "$1"; } || {
    printf '%s\n' "$me: as-launched relaunch refused for $worker, which was left running: the restart cannot be recorded" >&2
    exit 2
  }
  rb_rc=0
  restart_set "$1" checking "$rl_token" || rb_rc=1
  journal_unlock "$1"
  [ "$rb_rc" = 0 ] || restart_refuse 'the restart cannot be recorded' 2
  trap 'restart_leave; pw_lock_release_all' EXIT
}

# restart_leave — on the way out, however this process ends: a restart that
# touched nothing is none, and one cut off after that is said to stand half-way.
# One that was reported already is not said again, its state unwritten or not.
restart_leave() {
  [ -z "${rl_reported:-}" ] || return 0
  restart_state "$dir"
  [ "$re_token" = "$rl_token" ] || return 0
  case $re_state in
    checking)
      restart_unsettle
      rm -f -- "$dir/restart"
      ;;
    stopping | sending) restart_report halfway 'it was cut off' ;;
  esac
}

# pending_prompts <dir> — sets sa_pend, the prompts nobody answered yet.
pending_prompts() {
  # shellcheck disable=SC2034 # status_awaiting prints it
  st_lost=''
  # It fails when it counts none, and when the count cannot be read.
  status_awaiting x "$1" - - >/dev/null || [ "$sa_pend" = 0 ] || sa_pend=unreadable
}

# restart_owner <worker> — print the owner its registry row names, nothing for
# one recorded without an owner; 1 when no row can be read.
restart_owner() {
  ro_reg=$(/bin/sh "$FS" registry 2>/dev/null) || return 1
  printf '%s\n' "$ro_reg" | awk -F'\t' -v w="$1" '
    ($2 "") == (w "") { o = $4; found = 1 }
    END { if (!found) exit 1; if (o != "-" && o != "unknown-owner") print o }'
}

# restart_ready — the session can be brought back with everything it holds:
# every message in it is accounted for, and no prompt waits. Asked twice, the
# second time right before the stop. Leaves the verdict on each kept
# instruction in <dir>/restart.d/judged.
restart_ready() {
  ry_row=$(awk -F '\t' '$1 == "run" { l = $4 " " $5 } END { print l }' "$dir/runs" 2>/dev/null) || ry_row=''
  ry_events=${ry_row% *} ry_conv=${ry_row#* }
  case $ry_events$ry_conv in
    '' | *[!0-9]*) restart_refuse 'the place where it last started is not recorded, so its unread messages cannot be told' ;;
  esac
  conv=$(/bin/sh "$CONVERSATION" file "$sid" 2>&1 </dev/null) || restart_refuse "its conversation file cannot be read ($conv)"
  ry_id=$(cat "$dir/launch-message" 2>/dev/null) || ry_id=''
  { valid_reqid "$ry_id" && /bin/sh "$CONVERSATION" holds "$conv" "$ry_id" </dev/null; } \
    || restart_refuse 'its conversation file does not hold its launch message'
  /bin/sh "$CONVERSATION" read "$conv" "$dir/kept" >"$rd/judged" </dev/null \
    || restart_refuse 'the instructions it has read cannot be told'
  ry_out=$(/bin/sh "$CONVERSATION" waiting "$conv" "$ry_conv" "$dir/kept" "$dir/events.jsonl" "$ry_events" </dev/null) \
    || restart_refuse 'the messages it has not read cannot be told'
  # Both kinds can wait at once, a line each.
  ry_out=${ry_out%%"$NL"*}
  case $ry_out in
    '') ;;
    other*) restart_refuse "it has not read ${ry_out#other } message(s) from another sender, which a restart would lose" ;;
    held*) restart_refuse "it holds ${ry_out#held } message(s) back for approval, which a restart would lose" ;;
    *) restart_refuse "it is not certain what it has read: ${ry_out#open }" ;;
  esac
  ry_since=$(cat "$dir/kept/since" 2>/dev/null) || ry_since=''
  case $ry_since in '' | *[!0-9]*) restart_refuse 'the instructions sent to it were not kept' ;; esac
  # Every steer since the launch is kept, or was seen in the conversation. A
  # last row that was cut off counts like any other.
  if [ -e "$dir/steers" ]; then
    tail -n "+$((ry_since + 1))" "$dir/steers" >"$rd/steers-since" \
      || restart_refuse 'the instructions sent to it cannot be read'
    while IFS="$TAB" read -r ry_at _ _ ry_id _ || [ -n "$ry_at$ry_id" ]; do
      if valid_reqid "$ry_id"; then
        [ ! -f "$dir/kept/$ry_id.frame" ] || continue
        ! grep -qxF -- "$ry_id" "$dir/steers-read" 2>/dev/null || continue
        ! cut -f3 "$dir/kept/copies" 2>/dev/null | grep -qxF -- "$ry_id" || continue
        ! /bin/sh "$CONVERSATION" holds "$conv" "$ry_id" </dev/null || continue
      fi
      restart_refuse "instruction $(printf '%s' "$ry_id" | cut -c1-8) was not kept, and its conversation file does not show it as read"
    done <"$rd/steers-since"
  fi
  pending_prompts "$dir"
  [ "$sa_pend" = 0 ] || restart_refuse "a prompt of it waits for an answer (fleet-streamjson.sh pending $worker)"
}

# restart_as_launched — refuse unless a resume now gives the session what its
# launch record holds. Sets rl_owner.
restart_as_launched() {
  [ -f "$dir/launch-record" ] || restart_refuse 'it was launched before the launch record existed, so nothing shows what it was launched with'
  { cp -- "$dir/launch-record" "$rd/launch-record" && /bin/sh "$LAUNCH_RECORD" args "$rd" >"$rd/args" </dev/null; } \
    || restart_refuse 'its launch record cannot be read'
  rl_owner=$(restart_owner "$worker") || restart_refuse 'the registry names no owner for it'
  # The record written at the resume is compared with this one, after the stop.
  [ "$(/bin/sh "$LAUNCH_RECORD" field "$rd" owner </dev/null)" = "$rl_owner" ] \
    || restart_refuse 'the owner its launch recorded is not the one the registry names'
  la_settings=$(profile_settings_path "$rx_profile") || restart_refuse 'its settings profile cannot be read' 7
  if [ -n "$rx_gen_flags" ]; then
    # shellcheck disable=SC2086 # a word list of the generator's own flags
    /bin/sh "$script_dir/worker-settings-generate.sh" $rx_gen_flags "$la_settings" "$rx_cwd" "$rd/worker-settings.json" >"$rd/generated" </dev/null \
      || restart_refuse 'its per-launch settings profile cannot be generated now' 7
    la_settings=$rd/worker-settings.json
  fi
  set --
  la_branch=$(printf '%s\n' "$rx_opt" | sed -n 's/^spec_branch=//p')
  [ -z "$la_branch" ] || set -- "$@" --spec-branch "$la_branch"
  case $NL$rx_opt$NL in *"${NL}launcher=mission-control$NL"*) set -- "$@" --launcher mission-control ;; esac
  # shellcheck disable=SC2086 # the flags of the opt-ins, as the launch passes them
  (cd -- "$rx_cwd" && PLANWRIGHT_LAUNCH_BACKEND=stream-json /bin/sh "$script_dir/worker-session-record.sh" print "$rx_cwd" \
    --session "$worker" --scratch $rx_gen_flags "$@") >"$rd/policy" 2>"$rd/policy.err" </dev/null \
    || restart_refuse 'its permission policy cannot be worked out now'
  la_sandbox=off
  set --
  case $rx_profile in
    worker | mission-control)
      mkdir -- "$rd/sandbox" || restart_refuse 'the restart cannot be recorded' 2 # not-a-lock: private to one restart
      la_rc=0
      la_out=$(
        cd -- "$rx_cwd" && restart_identity
        /bin/sh "$script_dir/sandbox-launch.sh" --kind "$rx_profile" --worktree "$rx_cwd" --probe yes \
          --scratch "$(cat "$dir/scratch-root" 2>/dev/null)" --settings "$la_settings" --state "$rd/sandbox" </dev/null
      ) || la_rc=$?
      case $la_rc in
        0)
          la_sandbox=on
          set -- --sandbox-settings "$(printf '%s\n' "$la_out" | awk -F '\t' '$1 == "settings" { print $2; exit }')"
          ;;
        3) ;;
        *) restart_refuse 'the sandbox it ran in cannot be worked out now' ;;
      esac
      ;;
  esac
  la_root=$(hook_root_of "$rx_env" "$rx_cwd") || restart_refuse 'the planwright install it would load cannot be found'
  la_rc=0
  la_out=$(/bin/sh "$LAUNCH_RECORD" check "$dir" --cwd "$rx_cwd" --settings "$la_settings" --policy "$rd/policy" \
    --root "$la_root" --sandbox "$la_sandbox" "$@" </dev/null) || la_rc=$?
  case $la_rc in
    0) ;;
    1) restart_refuse "what it was launched with has changed: $(printf '%s\n' "$la_out" | awk '{ s = s (NR > 1 ? ", " : "") $0 } END { print s }')" ;;
    *) restart_refuse 'its launch record cannot be compared' ;;
  esac
}

# restart_identity — in a subshell: the recorded owner's identity, which the
# resume registers the session under, in place of the caller's.
restart_identity() {
  drop_tower_identity
  [ -n "$rl_owner" ] || return 0
  PLANWRIGHT_TOWER_ID=$rl_owner
  export PLANWRIGHT_TOWER_ID
}

# restart_processes — the supervisor, its tick, and every process of the
# session; the tick's own helpers come and go and are left out. Non-zero when
# the process table cannot be read or lacks the first or the last of these, or
# when it cuts the arguments, since the tick is told by them.
restart_processes() {
  load_stop_lib
  stop_snapshot || return 1
  [ "$stop_wide" = 1 ] || return 1
  printf '%s\n' "$stop_snap" | awk -v sup="$(cat "$dir/supervisor.pid")" -v wrk="$(cat "$dir/worker.pid")" '
    { up[$1] = $2; if ($2 == sup && / _tick /) tick = $1 }
    END {
      if (!(sup in up) || !(wrk in up)) exit 1
      print sup
      if (tick) print tick
      for (p in up) for (q = p; q in up && q > 1; q = up[q]) if (q == wrk) { print p; break }
    }'
}

# restart_record — what a restart must leave as it was, taken while the session
# runs. A process that ends between the two looks is no longer the session's.
restart_record() {
  for _ in 1 2 3; do
    rc_pids=$(restart_processes) || restart_refuse 'the processes of the session cannot be read'
    rm -rf -- "$rd/before"
    # shellcheck disable=SC2086 # one word per process id
    rc_err=$(/bin/sh "$RESTART_CHECK" take "$rd/before" "$rx_cwd" "$conv" $rc_pids 2>&1 </dev/null) && return 0
    case $rc_err in *'the start of process'*) ;; *) break ;; esac
  done
  restart_refuse "what the restart must leave as it was cannot be recorded (${rc_err#*: })"
}

# restart_settle — the first receipts of what was sent before the stop will not
# come any more, and the restart answers for each in steers-settled: none is
# reported unread. `steers` holds every steer there was, so its ids replace the
# earlier list whole. rl_settled is what restart_unsettle has to take back: `1`
# an earlier list, `0` none, empty nothing.
restart_settle() {
  [ -f "$dir/steers" ] || return 0
  se_had=0
  if [ -f "$dir/steers-settled" ]; then
    cp -- "$dir/steers-settled" "$rd/settled-before" || return 1
    se_had=1
  fi
  cut -f4 "$dir/steers" >"$rd/settled" || return 1
  rl_settled=$se_had
  mv -f -- "$rd/settled" "$dir/steers-settled"
}
restart_unsettle() {
  case ${rl_settled:-} in
    1) mv -f -- "$rd/settled-before" "$dir/steers-settled" ;;
    0) rm -f -- "$dir/steers-settled" ;;
  esac
  rl_settled=''
}

# restart_untouched — every process recorded before the stop still runs, looked
# at twice: a signal can still be on its way to one.
restart_untouched() {
  [ -s "$rd/before/processes" ] || return 1
  for ru_try in 1 2; do
    [ "$ru_try" = 1 ] || sleep 1
    while IFS="$TAB" read -r ru_p ru_s; do
      [ "$(/bin/sh "$FDE" process "$ru_p" "$ru_s" 2>/dev/null </dev/null)" = alive ] || return 1
    done <"$rd/before/processes"
  done
}

# restart_unread — the kept instructions the session did not read, in the order
# they were first sent, into restart.d/unread; the ones nobody can tell about
# into restart.d/unsure.
restart_unread() {
  : >"$rd/unread" && : >"$rd/unsure" || return 1
  [ -f "$dir/steers" ] || return 0
  for ru_f in "$dir/kept/copies" "$dir/steers-read"; do
    [ ! -e "$ru_f" ] || [ -r "$ru_f" ] || return 1
  done
  awk -F '\t' -v copies="$dir/kept/copies" -v seen="$dir/steers-read" '
    BEGIN {
      # A state that was cut off is no more than recorded; a row cut off before
      # the id it replaces stands for a copy that never went.
      while ((getline l < copies) > 0) { split(l, c, "\t")
        if (c[3] == "") continue
        first[c[1]] = c[2]; was[c[1]] = c[3]
        state[c[1]] = (c[4] ~ /^(sent|failed|told)$/) ? c[4] : "recorded" }
      for (i in state) if (state[i] != "failed") gone[was[i]] = 1
    }
    FILENAME == ARGV[1] { split($0, j, " "); say[j[2]] = j[1]; next }
    !($4 in at) { at[$4] = ++n }
    END {
      # One recorded and cut off before its text was kept is as uncertain.
      while ((getline l < seen) > 0) read[l] = 1
      for (i in state) if (state[i] == "recorded" && !(i in say) && !(i in read)) say[i] = "unread"
      for (i in say) if (say[i] == "unread" && !(i in gone)) {
        k = (i in first) ? first[i] : i
        kind = ((i in state) && (state[i] == "recorded" || state[i] == "told")) ? "unsure" : "unread"
        print at[k] + 0 "\t" kind "\t" i "\t" state[i]
      }
    }' "$rd/judged" "$dir/steers" >"$rd/unsorted" 2>/dev/null && sort -n "$rd/unsorted" >"$rd/order" || return 1
  awk -F '\t' '$2 == "unread" { print $3 }' "$rd/order" >"$rd/unread" || return 1
  awk -F '\t' '$2 == "unsure" && $4 != "told" { print $3 }' "$rd/order" >"$rd/unsure"
}

# short_ids <file> — the first eight of each id, for a notice.
short_ids() {
  awk '{ s = s (NR > 1 ? " " : "") substr($1, 1, 8) } END { print s }' "$1" 2>/dev/null
}

# restart_report <state> <what> — the restart ends here, in <state>: said once
# on stderr, in restart.d/report and as an item for the operator. No notice
# holds an instruction's text, only its id and where the text is kept.
restart_report() {
  rl_reported=1
  restart_set "$dir" "$1" "$rl_token" || printf '%s\n' "$me: the state of the restart of $worker cannot be recorded" >&2
  rp_ids=$(short_ids "$rd/unread")
  rp_text="restart of worker $worker: $2."
  [ -z "$rp_ids" ] || rp_text="$rp_text Not sent again: $rp_ids (text in kept/)."
  case $1 in
    held) rp_text="$rp_text Nothing was repaired; to send them: fleet-streamjson.sh release $worker" ;;
    *) rp_text="$rp_text It stands half-way and nothing retries it; its folder's restart.d/report says how to give it up" ;;
  esac
  {
    printf '%s\n' "$rp_text"
    printf '%s\n' "State directory: $dir"
    [ "$1" != held ] || printf '%s\n' "Once its session has ended the messages cannot be released any more; giving the restart up is what is left."
    printf '%s\n' "To give the restart up: remove $dir/restart, then stop, recover or relaunch the worker as usual. An instruction named above may have been read all the same; look at the conversation before you send one again."
  } >"$rd/report"
  # The store refuses a longer text, and the item matters more than its end.
  [ "${#rp_text}" -le 500 ] || rp_text="$(printf '%s' "$rp_text" | cut -c1-430)... (all of it in the worker's restart.d/report)"
  printf '%s\n' "$me: $rp_text ($dir)" >&2
  attention_failure "$worker" "$dir" "$rp_text" || :
}

# restart_send <frame-file> — one frame into the running session, as a steer
# goes; frame_send's status, whose 2 is `nothing written`.
restart_send() {
  rd_bound=$(input_write_bound)
  journal_lock "$dir" || return 2
  rm -f -- "$dir/result"
  trap '' PIPE
  (frame_send "$dir" "$1" "$rd_bound") >"$rd/send.err"
  rd_rc=$?
  journal_unlock "$dir"
  return "$rd_rc"
}

# restart_say — send the fixed message. Its id is recorded before it goes.
restart_say() {
  rm -f -- "$rd/message-sent"
  ms_id=$(uuid_v4) && printf '%s\n' "$ms_id" >"$rd/message" || return 1
  # shellcheck disable=SC2059 # the format is this file's own constant
  printf "$RESTART_MESSAGE\n" "$worker" >"$rd/message.txt" && ms_body=$(json_escape_file "$rd/message.txt") \
    && printf '{"type":"user","uuid":"%s","message":{"role":"user","content":[{"type":"text","text":"%s"}]}}\n' \
      "$ms_id" "$ms_body" >"$rd/message.frame" && restart_send "$rd/message.frame" && : >"$rd/message-sent"
}

# restart_heard <sid> — wait until the conversation file holds the fixed
# message. 0 it does; 1 not in time, or the session ended; 2 the session named
# itself otherwise, its first event being where a resumed one says who it is.
restart_heard() {
  hd_id=$(cat "$rd/message") || return 1
  hd_from=$(awk -F '\t' '$1 == "run" { l = $4 } END { print l + 0 }' "$dir/runs") || return 1
  hd_left=$((restart_read_bound * 2))
  while :; do
    hd_init=$(tail -c "+$((hd_from + 1))" "$dir/events.jsonl" 2>/dev/null | grep '^{"type":"system","subtype":"init",' | head -n 1)
    if [ -n "$hd_init" ]; then
      [ "$(json_field "$hd_init" session_id)" = "$1" ] || return 2
      ! /bin/sh "$CONVERSATION" holds "$conv" "$hd_id" 2>/dev/null </dev/null || return 0
    fi
    [ "$hd_left" -gt 0 ] && worker_alive "$dir" || return 1
    hd_left=$((hd_left - 1))
    sleep 0.5
  done
}

# restart_resend — send the unread instructions again, whole and in order. A
# copy is recorded with the instruction it stands for before it goes out: were
# this cut off between the two, nobody could tell whether it went, and it is
# never sent a third time. A row of kept/copies is the copy's id, the id it was
# first sent under, the id it replaces, and recorded, sent, failed or told.
restart_resend() {
  rs_n=0
  # The list itself gets shorter on the way.
  cp -- "$rd/unread" "$rd/to-send" || return 1
  while read -r rs_id <&4; do
    [ -n "$rs_id" ] || continue
    rs_first=''
    [ ! -e "$dir/kept/copies" ] \
      || rs_first=$(awk -F '\t' -v i="$rs_id" '$1 == i { f = $2 } END { print f }' "$dir/kept/copies" 2>/dev/null) || return 1
    [ -n "$rs_first" ] || rs_first=$rs_id
    rs_new=$(uuid_v4) && sed "1s/\"uuid\":\"$rs_id\"/\"uuid\":\"$rs_new\"/" "$dir/kept/$rs_id.frame" >"$rd/copy.frame" \
      && grep -q "^{\"type\":\"user\",\"uuid\":\"$rs_new\"" "$rd/copy.frame" || return 1
    rs_why=''
    [ ! -e "$dir/kept/$rs_id.override" ] || rs_why=$(cat "$dir/kept/$rs_id.override" 2>/dev/null) || return 1
    rs_row="$rs_new$TAB$rs_first$TAB$rs_id$TAB"
    end_row "$dir/kept/copies" && printf '%srecorded\n' "$rs_row" >>"$dir/kept/copies" \
      && steer_store "$dir" "$rs_new" "$rd/copy.frame" "$(steer_from "$dir")" "$rs_why" || return 1
    rs_rc=0
    restart_send "$rd/copy.frame" || rs_rc=$?
    case $rs_rc in
      0) ;;
      1 | 5) return 1 ;;
      *)
        printf '%sfailed\n' "$rs_row" >>"$dir/kept/copies"
        steer_drop "$dir" "$rs_new"
        return 1
        ;;
    esac
    printf '%ssent\n' "$rs_row" >>"$dir/kept/copies" || return 1
    steer_drop "$dir" "$rs_id"
    rs_now=$(now_epoch) || rs_now=0
    if ! awk -F '\t' -v OFS='\t' -v i="$rs_first" -v new="$rs_new" -v now="$rs_now" '
      $4 == i { b = $2; f = $3 } END { print now, b, f, new, "busy" }' "$dir/steers" >"$rd/row" \
      || ! cat -- "$rd/row" >>"$dir/steers"; then
      # Without it a later restart is certain of no instruction.
      rm -f -- "$dir/kept/since"
      return 1
    fi
    [ -z "$rs_why" ] || /bin/sh "$script_dir/retask-guard.sh" log --via steer --to "$worker" --reason "$rs_why" \
      || printf '%s\n' "$me: an instruction was sent again under its override, which could not be logged again" >&2
    rs_n=$((rs_n + 1))
    # What is left is what a report names.
    sed 1d "$rd/unread" >"$rd/unread.left" && mv -f -- "$rd/unread.left" "$rd/unread" || return 1
  done 4<"$rd/to-send"
}

# restart_tell_unsure — once per copy nobody can tell about.
restart_tell_unsure() {
  [ -s "$rd/unsure" ] || return 0
  attention_failure "$worker" "$dir" "restart of worker $worker: a restart was cut off while it sent these again, so nobody can tell whether they went: $(short_ids "$rd/unsure") (text in its kept/). They are not sent again; ask the worker, and steer it if one is missing" || return 0
  while read -r tu_id; do
    awk -F '\t' -v OFS='\t' -v i="$tu_id" '$1 == i { l = $1 OFS $2 OFS $3 } END { if (l != "") print l, "told" }' "$dir/kept/copies" >"$rd/row" \
      && end_row "$dir/kept/copies" && cat -- "$rd/row" >>"$dir/kept/copies"
  done <"$rd/unsure"
}

# restart_deliver — the fixed message, unless it went already, and once it was
# read the unread instructions. Ends the restart, or reports where it stands.
restart_deliver() {
  restart_set "$dir" sending "$rl_token" || {
    restart_report halfway 'its state cannot be recorded, and nothing was sent'
    return 1
  }
  if [ ! -e "$rd/message-sent" ]; then
    restart_say || {
      restart_report halfway 'the session runs, but the message that says so did not reach it'
      return 1
    }
  fi
  rv_rc=0
  restart_heard "$sid" || rv_rc=$?
  if [ "$rv_rc" = 2 ]; then
    restart_report held 'the resumed session names itself by another id'
    return 1
  elif [ "$rv_rc" != 0 ]; then
    restart_report halfway "the session did not read the message that says so within ${restart_read_bound}s"
    return 1
  fi
  restart_resend || {
    restart_report halfway 'an instruction could not be sent again'
    return 1
  }
  restart_tell_unsure
  rm -f -- "$dir/restart"
}

# relaunch_as_launched <grace-args>... — stop the session and bring it back as
# it was launched. cmd_relaunch made the checks both forms share.
relaunch_as_launched() {
  rd=$dir/restart.d
  rm -rf -- "$rd"
  mkdir -m 700 -- "$rd" || restart_refuse 'the restart cannot be recorded' 2 # not-a-lock: relaunch.lock is held
  restart_as_launched
  # Only now: it makes a key where there is none, and the check needs the old one.
  start_recordable "$dir" || restart_refuse 'its next start could not be recorded' 2
  restart_ready
  restart_record
  restart_ready
  { restart_unread && restart_settle && restart_set "$dir" stopping "$rl_token"; } || {
    restart_unsettle
    rm -f -- "$dir/restart"
    restart_refuse 'the restart cannot be recorded' 2
  }
  al_rc=0
  /bin/sh "$self" stop "$worker" "$@" || al_rc=$?
  if [ "$al_rc" -ne 0 ]; then
    if restart_untouched; then
      restart_unsettle
      rm -f -- "$dir/restart"
      restart_refuse "the stop ended nothing (exit $al_rc)" "$al_rc"
    fi
    restart_report halfway 'the stop ended only part of the session'
    exit 6
  fi
  # The session can read a message up to its end.
  al_open=''
  if /bin/sh "$CONVERSATION" read "$conv" "$dir/kept" >"$rd/judged" </dev/null && restart_unread; then
    al_open=$(awk '$1 == "open" { s = s (n++ ? " " : "") substr($2, 1, 8) } END { print s }' "$rd/judged") || al_open='all of them'
  else
    al_open='all of them'
  fi
  set --
  while IFS= read -r al_a; do
    # printf %b drops nothing but a trailing newline, which the mark keeps.
    al_a=$(printf '%b.' "$al_a")
    set -- "$@" "${al_a%.}"
  done <"$rd/args"
  [ $# -eq 0 ] || set -- -- "$@"
  (
    restart_identity
    PLANWRIGHT_RESTART_TOKEN=$rl_token
    export PLANWRIGHT_RESTART_TOKEN
    /bin/sh "$self" recover "$worker" --cwd "$rx_cwd" "$@"
  ) || {
    restart_report halfway 'the session is stopped, and its resume failed'
    exit 5
  }
  al_rc=0
  al_diff=$(/bin/sh "$RESTART_CHECK" compare "$rd/before" "$rx_cwd" "$conv" </dev/null) || al_rc=$?
  [ "$al_rc" -le 1 ] || al_diff='what was recorded before the stop, which cannot be compared'
  al_rc=0
  # -U 0, for busybox diff writes no other form than the unified one.
  diff -U 0 "$rd/launch-record" "$dir/launch-record" >"$rd/launch-diff" || al_rc=$?
  { [ "$al_rc" -le 1 ] \
    && awk -F '\t' '/^[-+](part|arg|field)/ && $2 != "planwright" {
        sub(/^[-+]/, "", $1); print "the launch record: " ($1 == "arg" ? "arguments" : $2)
      }' "$rd/launch-diff" >"$rd/launch-parts" && al_parts=$(sort -u "$rd/launch-parts"); } \
    || al_parts='the launch record, which cannot be compared'
  al_all=$(printf '%s\n%s\n' "$al_diff" "$al_parts" | awk 'NF { s = s (n++ ? ", " : "") $0 } END { print s }') \
    || al_all='something, which cannot be told'
  [ -z "$al_open" ] || al_all="${al_all:+$al_all, }whether it read instruction $al_open"
  if [ -n "$al_all" ]; then
    restart_report held "after the resume this differs: $(sanitize_printable "$al_all" unknown)"
    exit 5
  fi
  restart_deliver || exit 5
  printf 'relaunched %s session %s as-launched sent-again=%s\n' "$worker" "$sid" "$rs_n"
}

# cmd_release <worker> — see the header.
cmd_release() {
  [ $# -eq 1 ] || usage
  worker=$1
  valid_field "$worker" || {
    printf '%s\n' "$me: invalid worker handle" >&2
    exit 2
  }
  # Whether what changed under the session matters is a person's call: neither a
  # session nor an unattended pass has the terminal one types at.
  if [ -n "${CLAUDECODE:-}${PLANWRIGHT_SESSION_HANDLE:-}${PLANWRIGHT_WORKER_HANDLE:-}${PLANWRIGHT_MC_TOKEN:-}" ] || [ ! -t 0 ]; then
    printf '%s\n' "$me: release refused, nothing sent: a person runs it, in a terminal of their own" >&2
    exit 3
  fi
  restart_bound_ok
  dir=$(worker_dir "$worker") || exit 2
  [ -d "$dir" ] && [ ! -L "$dir" ] || {
    printf '%s\n' "$me: unknown worker $worker" >&2
    exit 2
  }
  pw_lock_trap_install
  lock_take "$dir/relaunch.lock" || {
    printf '%s\n' "$me: release refused for $worker, nothing sent: a restart or a release of it is under way" >&2
    exit 3
  }
  restart_state "$dir"
  [ "$re_state" = held ] || {
    printf '%s\n' "$me: no messages of worker $worker are held; nothing sent" >&2
    exit 3
  }
  rl_token=$re_token
  rd=$dir/restart.d
  trap 'restart_leave; pw_lock_release_all' EXIT
  sid=$(cat "$dir/session" 2>/dev/null) || sid=''
  { worker_alive "$dir" && valid_reqid "$sid" && [ -d "$rd" ]; } || {
    printf '%s\n' "$me: release refused for $worker, nothing sent: its session is not running; removing $dir/restart gives the restart up ($rd/report names its messages)" >&2
    exit 3
  }
  # A session resumed under another id keeps another file; one that has read
  # nothing yet has the old one.
  conv=$(/bin/sh "$CONVERSATION" file "$sid" </dev/null) || exit 3
  restart_deliver || exit 5
  printf 'released %s sent-again=%s\n' "$worker" "$rs_n"
}
