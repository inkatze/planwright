#!/bin/bash
# Tests for scripts/fleet-conversation.sh: which instructions a session has
# read and what else is waiting for it, from the records Claude Code writes.
# The record shapes are those of real sessions of version 2.1.358, shortened.
#
#   v1  read in a turn of its own, read in the middle of one, and unread
#   v2  several read together keep one id: the others are found by their text
#   v3  equal texts are counted; a count that decides nothing leaves them open,
#       and one read by itself takes nothing from the count
#   v4  a file ending inside a record leaves open what it does not show, and
#       hides no failure
#   v5  a queue the kept instructions explain is no other sender's; one more is
#   v6  the queue counts from where the latest run began
#   v7  a held message: held refuses, released allows, an unknown state and one
#       of two still held refuse
#   v8  a missing or unreadable event stream or conversation is an error
#   v9  a tool result or a message quoting an id is no reading of it
#   v11 a text read before the instruction was sent, or in a record of one
#       message, is no reading of it, and neither is one whose place is unknown
#   v12 a file whose end cannot be read is an error, never `nothing waits`
#   v10 the session's one conversation file is found, behind a linked folder
#       too, a second one refused
#
# Hermetic; runs standalone under /bin/bash (bash 3.2).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
CV="$here/../scripts/fleet-conversation.sh"
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
[ -r "$CV" ] || fail "scripts/fleet-conversation.sh missing"
command -v jq >/dev/null 2>&1 || fail "jq is required"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/conversation.XXXXXX") || fail "no scratch directory"
trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

conv="$tmp/c.jsonl"
events="$tmp/events.jsonl"
kept="$tmp/kept"

cv() { /bin/sh "$CV" "$@"; }
# reset: an empty conversation, stream and set of kept instructions.
reset() {
  rm -rf "$kept"
  mkdir "$kept"
  : >"$conv"
  : >"$events"
}
frame() { # <id> <text>
  jq -cn --arg id "$1" --arg t "$2" '{type:"user",uuid:$id,message:{role:"user",content:[{type:"text",text:$t}]}}'
}
# keep <id> <text>: kept as steer keeps it, sent at the conversation's end now.
keep() {
  frame "$1" "$2" >"$kept/$1.frame"
  wc -c <"$conv" | tr -d ' ' >"$kept/$1.from"
}
queue() { printf '{"type":"queue-operation","operation":"%s","timestamp":"2026-12-27T02:19:01.623Z","sessionId":"s"}\n' "$1" >>"$conv"; }
life() { printf '{"type":"command_lifecycle","command_uuid":"%s","state":"%s","uuid":"u","session_id":"s"}\n' "$1" "$2" >>"$events"; }
hold() { printf '{"type":"system","subtype":"peer_message_hold","state":"%s","message_uuid":"m","hold_id":"%s","uuid":"u"}\n' "$2" "$1" >>"$events"; }
turn() { # <id> <text>...: one user record, a text block each
  tn_id=$1
  shift
  jq -cn --arg id "$tn_id" '{type:"user",isSidechain:false,uuid:$id,message:{role:"user",content:[$ARGS.positional[]|{type:"text",text:.}]}}' --args "$@" >>"$conv"
}
midturn() { # <id> <text>
  jq -cn --arg id "$1" --arg t "$2" '{type:"attachment",uuid:"other",attachment:{type:"queued_command",prompt:[{type:"text",text:$t}],source_uuid:$id,commandMode:"prompt"}}' >>"$conv"
}
reads() { # <expected lines, sorted>
  cv read "$conv" "$kept" >"$tmp/said" || fail "$case_id: read failed"
  rd_out=$(sort "$tmp/said" | tr '\n' ',')
  [ "$rd_out" = "$1" ] || fail "$case_id: expected '$1', got '$rd_out'"
}
waits() { # <expected lines, sorted> [<from in the conversation>]
  cv waiting "$conv" "${2:-0}" "$kept" "$events" 0 >"$tmp/said" || fail "$case_id: waiting failed"
  wt_out=$(sort "$tmp/said" | tr '\n' ',')
  [ "$wt_out" = "$1" ] || fail "$case_id: expected '$1', got '$wt_out'"
}

case_id=v1
reset
nl='
'
keep a "one${nl}two \"quoted\" \\ and é"
keep b 'second'
keep c 'third'
turn a "one${nl}two \"quoted\" \\ and é"
midturn b 'second'
reads 'read a,read b,unread c,'
{ cv holds "$conv" a && cv holds "$conv" b; } || fail "v1: a read message must be held"
cv holds "$conv" c
[ $? = 1 ] || fail "v1: an unread message must be exit 1"
printf 'ok: v1 read in its own turn, read mid-turn, and unread\n'

case_id=v2
reset
keep a 'pear'
keep b "fig${nl}two lines"
keep c 'kiwi'
turn c 'pear' "fig${nl}two lines" 'kiwi'
reads 'read a,read b,read c,'
printf 'ok: v2 several read together are all read\n'

case_id=v3
reset
keep a 'same'
keep b 'same'
turn b 'same' 'same'
reads 'read a,read b,'
: >"$conv"
turn b 'same'
reads 'read b,unread a,'
: >"$conv"
turn x 'same' 'other'
reads 'open a,open b,'
waits 'open instruction a,open instruction b,'
for alone in turn midturn; do
  reset
  keep a 'same'
  keep c 'other'
  keep b 'same'
  turn c 'same' 'other'
  "$alone" b 'same'
  reads 'read a,read b,read c,'
done
printf 'ok: v3 equal texts are counted, never guessed apart\n'

case_id=v4
reset
keep a 'one'
keep b 'two'
turn a 'one'
printf '{"type":"user","uuid":"b","mess' >>"$conv"
reads 'open b,read a,'
waits 'open the conversation file ends in the middle of a record,'
reset
keep b 'two'
printf '{"type":"user","uuid":"b","mess\n' >>"$conv"
reads 'open b,'
printf '{"type":"user","uuid":"b","mess' >>"$conv"
printf 'no frame\n' >"$kept/b.frame"
cv read "$conv" "$kept" >"$tmp/said" 2>/dev/null
[ $? = 3 ] || fail "v4: an unreadable instruction beside a cut record must be exit 3, said: $(cat "$tmp/said")"
printf 'ok: v4 a cut record leaves open what the file does not show\n'

case_id=v5
reset
waits ''
keep a 'one'
waits ''
queue enqueue
life a queued
waits ''
queue enqueue
waits 'other 1,'
queue remove
turn a 'one'
queue dequeue
waits ''
reset
queue enqueue
waits 'other 1,'
reset
keep a 'one'
life a queued
queue enqueue
queue dequeue
waits 'open a message left the queue and is not in the conversation file,'
# Taken by the session, with a receipt, and lost before the file held it.
life a started
waits ''
reads 'unread a,'
queue rewind
waits 'open the message queue holds an operation this version does not know,'
# The kept one is still in the pipe, so the one in the queue is not it.
reset
keep a 'one'
queue enqueue
waits 'other 1,'
printf 'ok: v5 another sender'"'"'s unread message is told from the kept ones\n'

case_id=v6
reset
queue enqueue
from=$(wc -c <"$conv" | tr -d ' ')
waits '' "$from"
waits 'other 1,' 0
queue enqueue
waits 'other 1,' "$from"
printf 'ok: v6 the queue counts from where the latest run began\n'

case_id=v7
reset
hold h1 held
waits 'held 1,'
hold h1 released
waits ''
hold h2 held
waits 'held 1,'
hold h1 held
waits 'held 2,'
hold h1 released
waits 'held 1,'
hold h2 released
waits ''
for state in denied expired dropped postponed ''; do
  hold h3 "$state"
  waits 'held 1,'
done
printf 'ok: v7 held refuses, released allows, an unknown state refuses\n'

case_id=v8
reset
rm -f "$events"
cv waiting "$conv" 0 "$kept" "$events" 0 >/dev/null 2>&1
[ $? = 3 ] || fail "v8: a missing event stream must be exit 3"
: >"$events"
cv waiting "$conv" 1 "$kept" "$events" 0 >/dev/null 2>&1
[ $? = 3 ] || fail "v8: a conversation shorter than at the start must be exit 3"
cv waiting "$conv" 0 "$kept" "$events" 1 >/dev/null 2>&1
[ $? = 3 ] || fail "v8: an event stream shorter than at the start must be exit 3"
printf '{"type":"command_lifecycle", broken\n' >"$events"
waits 'open the event stream holds a record that cannot be read,'
: >"$events"
chmod 000 "$events"
if hermetic_access_denied r "$events"; then
  cv waiting "$conv" 0 "$kept" "$events" 0 >/dev/null 2>&1
  [ $? = 3 ] || fail "v8: an unreadable event stream must be exit 3"
else
  printf 'skip: v8 an unreadable event stream: the running user reads it anyway\n'
fi
chmod 600 "$events"
rm -f "$conv"
cv read "$conv" "$kept" >/dev/null 2>&1
[ $? = 3 ] || fail "v8: a missing conversation must be exit 3"
printf 'ok: v8 what cannot be read is an error, never an empty answer\n'

case_id=v9
reset
keep a 'one'
printf '%s\n' '{"type":"user","uuid":"a","message":{"role":"user","content":[{"type":"tool_result","content":"a"}]}}' >>"$conv"
turn z 'it says "a" and "uuid":"a" and one'
printf '%s\n' '{"type":"user","isSidechain":true,"uuid":"y","message":{"role":"user","content":[{"type":"text","text":"one"}]}}' >>"$conv"
reads 'unread a,'
cv holds "$conv" a
[ $? = 1 ] || fail "v9: a quoted id must not count as read"
printf 'ok: v9 a tool result, a quote or a subagent is no reading\n'

case_id=v11
reset
turn old 'continue'
keep a 'continue'
reads 'unread a,'
reset
turn old 'continue' 'something else'
keep a 'continue'
reads 'unread a,'
turn new 'continue' 'something else'
reads 'read a,'
reset
keep a 'continue'
turn other 'continue'
reads 'unread a,'
reset
keep a 'continue'
rm "$kept/a.from"
turn new 'continue' 'something else'
reads 'open a,'
turn a 'continue'
reads 'read a,'
printf 'ok: v11 an earlier or a single message with the same text is no reading\n'

mkdir -p "$tmp/cfg/projects/-x" "$tmp/cfg/projects/-y"
: >"$tmp/cfg/projects/-x/11-22.jsonl"
out=$(CLAUDE_CONFIG_DIR="$tmp/cfg" cv file 11-22) || fail "v10: the file must be found"
[ "$out" = "$tmp/cfg/projects/-x/11-22.jsonl" ] || fail "v10: got $out"
mkdir "$tmp/linked"
ln -s "$tmp/cfg/projects" "$tmp/linked/projects"
out=$(CLAUDE_CONFIG_DIR="$tmp/linked" cv file 11-22) || fail "v10: the file behind a linked folder must be found"
[ "$out" = "$tmp/linked/projects/-x/11-22.jsonl" ] || fail "v10: behind a linked folder: got $out"
mkdir "$tmp/cfg/projects/-shut"
chmod 000 "$tmp/cfg/projects/-shut"
if hermetic_access_denied r "$tmp/cfg/projects/-shut"; then
  out=$(CLAUDE_CONFIG_DIR="$tmp/cfg" cv file 11-22) || fail "v10: the file must be found beside a folder of another project that cannot be read"
  [ "$out" = "$tmp/cfg/projects/-x/11-22.jsonl" ] || fail "v10: beside a folder that cannot be read: got $out"
  CLAUDE_CONFIG_DIR="$tmp/cfg" cv file 99 2>&1 >/dev/null | grep -q 'folders cannot be read' \
    || fail "v10: no file found beside a folder that cannot be read must say so"
else
  printf 'skip: v10 a folder that cannot be read: the running user reads it anyway\n'
fi
chmod 700 "$tmp/cfg/projects/-shut"
: >"$tmp/cfg/projects/-y/11-22.jsonl"
CLAUDE_CONFIG_DIR="$tmp/cfg" cv file 11-22 >/dev/null 2>&1
[ $? = 3 ] || fail "v10: two files for one session must be refused"
CLAUDE_CONFIG_DIR="$tmp/cfg" cv file 99 >/dev/null 2>&1
[ $? = 3 ] || fail "v10: no file must be exit 3"
CLAUDE_CONFIG_DIR="$tmp/cfg" cv file '../x' >/dev/null 2>&1
[ $? = 2 ] || fail "v10: an id with a path must be refused"
printf 'ok: v10 the one conversation file of a session is found\n'

case_id=v12
reset
turn a 'read'
queue enqueue
mkdir "$tmp/no-tail"
printf '#!/bin/sh\nexit 1\n' >"$tmp/no-tail/tail"
chmod +x "$tmp/no-tail/tail"
PATH="$tmp/no-tail:$PATH" cv waiting "$conv" 0 "$kept" "$events" 0 >"$tmp/said" 2>/dev/null
[ $? = 3 ] || fail "v12: a file whose end cannot be read must be exit 3, it says: $(cat "$tmp/said")"
keep a 'unread'
PATH="$tmp/no-tail:$PATH" cv read "$conv" "$kept" >"$tmp/said" 2>/dev/null
[ $? = 3 ] || fail "v12: read of a file whose end cannot be read must be exit 3, it says: $(cat "$tmp/said")"
printf 'ok: v12 a file whose end cannot be read is an error\n'
