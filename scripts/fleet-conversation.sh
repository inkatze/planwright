#!/bin/sh
# fleet-conversation.sh — what a stream-json session has read, from the
# conversation file Claude Code keeps, for a restart that must send an unread
# instruction again and a read one never. The verbs are in usage() below.
#
# A replay receipt is not evidence here: the session writes it a moment before
# the file, and can stop between the two.
#
# Exit: 0; 1 `holds`: not read; 2 usage; 3 a file cannot be read or found.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=fleet-conversation.sh

die() {
  printf '%s: %s\n' "$me" "$1" >&2
  exit "${2:-2}"
}
usage() {
  cat >&2 <<'USAGE'
usage:
  fleet-conversation.sh file <session-id>
      print the session's conversation file
  fleet-conversation.sh read <conversation> <kept-dir>
      one line per kept instruction: `read <id>`, `unread <id>` or `open <id>`.
      <kept-dir>/<id>.frame is the user frame as it was sent, <id>.from how
      many bytes the conversation file held just before
  fleet-conversation.sh waiting <conversation> <from-byte> <kept-dir>
      <events> <from-byte>
      one line per reason the session cannot be restarted: `other <n>`
      (messages of another sender not read yet), `held <n>` (messages the
      session holds back) or `open <why>`
  fleet-conversation.sh holds <conversation> <message-id>
      succeed when the session read that message
USAGE
  exit 2
}
valid_id() {
  case $1 in '' | -* | *[!A-Za-z0-9-]*) return 1 ;; esac
  [ "${#1}" -le 128 ]
}
valid_from() {
  case $1 in '' | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 15 ]
}
readable() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ]
}
# whole <file>: it ends with its last record, not in the middle of one. The
# full stop keeps the line end, and is missing where nothing could be read.
whole() {
  [ -s "$1" ] || return 0
  case $(tail -c 1 "$1" && printf .) in
    '
.') ;;
    *.) return 1 ;;
    *) die 'the end of the conversation file cannot be read' 3 ;;
  esac
}

command -v jq >/dev/null 2>&1 || die 'jq is needed to read a conversation' 3
verb=${1:-}
[ $# -eq 0 ] || shift

# Measured on Claude Code 2.1.358: a message read in its own turn is a `user`
# record whose uuid is the frame's; one read in the middle of a turn is an
# attachment `queued_command` whose source_uuid is the frame's.
#
# The records that show a message as read: `<place> <id> <blocks> <text-as-json>`
# lines, one per text block, a record with no text giving one with a null. A
# line that does not parse gives `<place> ! 0 null`.
# shellcheck disable=SC2016 # jq's variables, not the shell's
read_records='
  index("\t") as $i | .[:$i] as $at | .[$i + 1:]
  | (try fromjson catch null)
  | if type != "object" then "\($at)\t!\t0\tnull" else
      if .type == "user" and (.isSidechain != true) then {id: .uuid, c: .message.content}
      elif .type == "attachment" and .attachment.type? == "queued_command" then {id: .attachment.source_uuid, c: .attachment.prompt}
      else empty end
      | (.id // "-") as $id
      | [.c | if type == "string" then . elif type == "array" then .[] | select(.type == "text") | .text else empty end]
      | length as $n
      | if $n == 0 then [null] else . end | .[] | "\($at)\t\($id)\t\($n)\t\(tojson)"
    end'

# records <conversation> <out>: read_records over the lines that can match, each
# behind the byte it starts at. Tool results are user records too, by far the
# largest, and never a message; the text of a message cannot spell the
# pattern, every quote in it being escaped.
records() {
  awk '
    (index($0, "\"type\":\"user\"") || index($0, "\"queued_command\"")) && !index($0, "\"type\":\"tool_result\"") {
      printf "%d\t%s\n", at, $0
    }
    { at += length($0) + 1 }' "$1" >"$work/matched" && jq -R -r "$read_records" "$work/matched" >"$2"
}

work=''
trap '[ -z "$work" ] || rm -rf -- "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
scratch() {
  work=$(mktemp -d "${TMPDIR:-/tmp}/fleet-conversation.XXXXXX") || die 'no scratch directory' 3
}

# judge <conversation> <kept-dir>: the lines `read` prints.
#
# Messages read together at a turn's end are ONE `user` record under the last
# one's uuid, each a text block of its own (measured on 2.1.358). The others
# are found by their text, only in such a record and only past the place the
# instruction was sent at: the same words may have been read before. Equal
# texts are counted, never guessed apart, but for one read by itself: its id
# says so, and no record of several speaks for it.
judge() {
  : >"$work/kept" || die 'the kept instructions cannot be judged' 3
  [ ! -e "$2" ] || { [ -r "$2" ] && [ -x "$2" ]; } || die 'the kept instructions cannot be read' 3
  set +f
  for jg_f in "$2"/*.frame; do
    [ -e "$jg_f" ] || continue
    readable "$jg_f" || die 'a kept instruction cannot be read' 3
    jg_id=${jg_f##*/}
    jg_id=${jg_id%.frame}
    valid_id "$jg_id" || die 'a kept instruction has no usable id' 3
    jg_from=$(cat "$2/$jg_id.from" 2>/dev/null) && valid_from "$jg_from" || jg_from=-
    jq -r --arg id "$jg_id" --arg from "$jg_from" '"\($from)\t\($id)\t1\t\(.message.content[0].text | tojson)"' \
      "$jg_f" >>"$work/kept" || die 'a kept instruction cannot be read' 3
  done
  set -f
  [ -s "$work/kept" ] || return 0
  records "$1" "$work/records" || die 'the conversation file cannot be read' 3
  awk -F '\t' '
    { text = $0; for (i = 1; i <= 3; i++) text = substr(text, index(text, "\t") + 1) }
    FILENAME == ARGV[1] { n++; from[n] = $1; ids[n] = $2; txt[n] = text; next }
    $2 == "!" { broken = 1; next }
    { by[$2] = 1; if ($3 > 1) { r++; at[r] = $1; said[r] = text; several[$2] = 1 } }
    END {
      for (i = 1; i <= n; i++) {
        v = "unread"
        if (ids[i] in by) v = "read"
        else {
          # As many copies of a text were read as the file holds of it since
          # the first of them was sent.
          low = from[i]; mine = 0; sure = 0; times = 0
          for (j = 1; j <= n; j++) if (txt[j] == txt[i] && (!(ids[j] in by) || ids[j] in several)) {
            mine++
            if (ids[j] in by) sure++
            if (from[j] == "-") low = "-"
            else if (low != "-" && from[j] + 0 < low + 0) low = from[j]
          }
          for (k = 1; k <= r; k++) if (said[k] == txt[i] && (low == "-" || at[k] + 0 >= low + 0)) times++
          if (low == "-" && times) v = "open"
          else if (times >= mine) v = "read"
          else if (times > sure) v = "open"
          if (v == "unread" && broken) v = "open"
        }
        print v " " ids[i]
      }
    }' "$work/kept" "$work/records"
}

case $verb in
  file)
    { [ $# -eq 1 ] && valid_id "$1"; } || usage
    base=${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/projects
    [ -d "$base" ] || die 'no conversation folder' 3
    # Another project's folder that cannot be read is no reason to refuse a file
    # that was found.
    found=$(find -H "$base" -mindepth 2 -maxdepth 2 -type f -name "$1.jsonl" -print 2>/dev/null) \
      || [ -n "$found" ] || die 'the conversation folders cannot be read' 3
    case $found in
      '') die 'the session has no conversation file' 3 ;;
      *'
'*) die 'the session has more than one conversation file' 3 ;;
    esac
    readable "$found" || die 'the conversation file cannot be read' 3
    printf '%s\n' "$found"
    ;;
  holds)
    { [ $# -eq 2 ] && valid_id "$2"; } || usage
    readable "$1" || die 'the conversation file cannot be read' 3
    scratch
    # The cheap look first: a conversation is long and most looks find nothing.
    grep -F -- "\"$2\"" "$1" >"$work/lines" || {
      [ $? = 1 ] || die 'the conversation file cannot be read' 3
      exit 1
    }
    records "$work/lines" "$work/records" || die 'the conversation file cannot be read' 3
    awk -F '\t' -v id="$2" '$2 == id { found = 1 } END { exit !found }' "$work/records" || {
      [ $? = 1 ] || die 'the conversation file cannot be read' 3
      exit 1
    }
    ;;
  read)
    [ $# -eq 2 ] || usage
    readable "$1" || die 'the conversation file cannot be read' 3
    scratch
    judge "$1" "$2" >"$work/judged" || die 'the kept instructions cannot be judged' 3
    if whole "$1"; then cat "$work/judged"; else sed 's/^unread /open /' "$work/judged"; fi \
      || die 'the kept instructions cannot be judged' 3
    ;;
  waiting)
    { [ $# -eq 5 ] && valid_from "$2" && valid_from "$5"; } || usage
    readable "$1" || die 'the conversation file cannot be read' 3
    readable "$4" || die 'the event stream cannot be read' 3
    [ "$(wc -c <"$1")" -ge "$2" ] && [ "$(wc -c <"$4")" -ge "$5" ] || die 'a file is shorter than it was when the session started' 3
    scratch
    whole "$1" || {
      printf 'open the conversation file ends in the middle of a record\n'
      exit 0
    }
    judge "$1" "$3" >"$work/judged" || die 'the kept instructions cannot be judged' 3
    sed -n 's/^open /open instruction /p' "$work/judged" || die 'the kept instructions cannot be judged' 3

    # A message held back for approval is in the event stream alone, as
    # `peer_message_hold` events, the latest one of a hold_id speaking. Only
    # `released` is known to end a hold; any other state counts as held.
    #
    # A last line still being written cannot be read, which leaves the answer
    # open once it holds the name of its event; before that it is passed over.
    tail -c "+$(($5 + 1))" "$4" >"$work/since" || die 'the event stream cannot be read' 3
    grep -F -e '"peer_message_hold"' -e '"command_lifecycle"' "$work/since" >"$work/events" \
      || [ $? = 1 ] || die 'the event stream cannot be read' 3
    jq -R -r 'fromjson
      | if .type == "system" and .subtype == "peer_message_hold" then "hold\t\(.hold_id // "-")\t\(.state // "-")"
        elif .type == "command_lifecycle" then "life\t\(.command_uuid // "-")\t\(.state // "-")" else empty end' \
      "$work/events" >"$work/states" 2>/dev/null || {
      printf 'open the event stream holds a record that cannot be read\n'
      exit 0
    }
    awk -F '\t' '
      $1 == "hold" { s[$2] = $3 }
      END {
        for (h in s) if (s[h] != "released") n++
        if (n) print "held " n
      }' "$work/states" || die 'the event stream cannot be read' 3
    # A message not read yet is a `queue-operation` `enqueue` with no text and
    # no id; a `dequeue` or `remove` follows when it is read, whoever sent it.
    # One left by a session that ended stays for good and is not delivered
    # again, so the count starts where the latest run began. The kept
    # instructions in the queue are told by `command_lifecycle`; a count they
    # do not explain is another sender's. A frame still in the input pipe is
    # in neither file: it is unread.
    tail -c "+$(($2 + 1))" "$1" >"$work/since" || die 'the conversation file cannot be read' 3
    grep -F '"queue-operation"' "$work/since" >"$work/queue-lines" || [ $? = 1 ] || die 'the conversation file cannot be read' 3
    jq -R -r 'fromjson | select(.type == "queue-operation") | .operation // "-"' \
      "$work/queue-lines" >"$work/queue" 2>/dev/null || {
      printf 'open the message queue cannot be read\n'
      exit 0
    }
    awk '
      FILENAME == ARGV[1] { if ($1 == "unread") mine[$2] = 1; next }
      FILENAME == ARGV[2] { if ($1 == "life" && ($2 in mine)) state[$2] = $3; next }
      $1 == "enqueue" { p++; next }
      $1 == "dequeue" || $1 == "remove" { p--; next }
      { odd = 1 }
      END {
        for (i in state) if (state[i] == "queued") q++
        if (odd) print "open the message queue holds an operation this version does not know"
        else if (p > q + 0) print "other " p - q
        else if (p < q + 0) print "open a message left the queue and is not in the conversation file"
      }' "$work/judged" "$work/states" "$work/queue" || die 'the message queue cannot be read' 3
    ;;
  *) usage ;;
esac
