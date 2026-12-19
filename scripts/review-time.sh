#!/bin/sh
# review-time.sh — where each /polish run's wall-clock time goes: the project's
# gates, commit hooks, the lens fan-out, other tool calls and the model's own
# time (core-rewrite REQ-G1.10, D-18, D-42). Operator-local: it reads session
# transcripts, so it is an `eval:` task and never runs in CI.
#
# A run starts at a /polish marker and ends at a PR-creation call, a human
# message, a skill other than the review skills, or the session's last line
# (review-cost.sh's boundaries). Each tool call lasts from call to result, or
# to the run's end, in one bucket: gate (a Bash test, lint or check run),
# commit (a Bash commit: the hooks' time), lens (an Agent or Task call), or
# other. A bucket's time is the union of its calls' spans; `model` is the
# run's span outside every call. A permission wait counts toward its call.
#
# Usage: review-time.sh [--transcripts <dir>]... [--after <YYYY-MM-DD>] [--runs]
#   --transcripts  a project directory of <session>.jsonl files; default the
#                  ones of this repository's checkouts under ~/.claude/projects
#   --after        only runs started on or after this date (UTC)
#   --runs         also print each run after the summary
# Output, tab-separated: `runs <n> median-minutes <m> total-minutes <t>`, one
# `bucket <name> minutes <m> share <percent>` per bucket, then with --runs one
# `run <start> <minutes> <percentile>` per run, shortest first.
# Exit codes: 0 report printed; 2 usage or an unreadable input.
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

prog=review-time
here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

usage() {
  printf '%s\n' "usage: $prog [--transcripts <dir>]... [--after <YYYY-MM-DD>] [--runs]" >&2
  exit 2
}
die() {
  printf '%s\n' "$prog: $1" >&2
  exit 2
}
# shown: a path stripped of control bytes, echo-safety.sh's sanitize_printable range.
shown() { printf '%s' "$1" | tr -d '\000-\037\177\200-\237'; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-time.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
: >"$tmp/tdirs"
after=''
per_run=0
while [ $# -gt 0 ]; do
  case $1 in
    --transcripts | --after)
      [ $# -ge 2 ] || usage
      case $1 in
        --transcripts) printf '%s\n' "$2" >>"$tmp/tdirs" ;;
        --after) after=$2 ;;
      esac
      shift 2
      ;;
    --runs)
      per_run=1
      shift
      ;;
    *) usage ;;
  esac
done
case $after in
  '' | [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) die "--after must be YYYY-MM-DD" ;;
esac

if [ ! -s "$tmp/tdirs" ]; then
  primary=$("$here/resolve-root.sh" repo --primary 2>/dev/null) || primary=$repo_root
  slug=$(printf '%s' "$primary" | tr '/.' '--')
  for d in "${HOME:-/nonexistent}/.claude/projects/$slug"*; do
    [ -d "$d" ] && printf '%s\n' "$d" >>"$tmp/tdirs"
  done
fi

# One line per run: its start in UTC, span, then the gate, commit, lens, other and
# every-call union seconds.
# shellcheck disable=SC2016 # jq program text
runs_jq='
def secs: (.[0:19] + "Z" | fromdateiso8601)
  + ((capture("\\.(?<f>[0-9]+)") | ("0." + .f | tonumber)) // 0);
def text: if (.message.content | type) == "string" then .message.content
  else ([.message.content[]? | select(.type == "text") | .text] | join("\n")) end;
def is_result: (.message.content | type) == "array" and any(.message.content[]; .type == "tool_result");
# The review skills a polish run calls inside itself, which never end it.
def review: test("(^|[:/])(polish|self-review|blind-review)$");
def bucket: if .name == "Agent" or .name == "Task" then "lens"
  elif .name != "Bash" then "other"
  else (.input.command // "") as $c
    | if ($c | test("(^|[;&|[:space:]])git([[:space:]]+-[A-Za-z][^[:space:]]*([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+commit([[:space:]]|$)")) then "commit"
      elif ($c | test("(^|[/[:space:]])(mise[[:space:]]+run|go[[:space:]]+(test|vet)|golangci-lint|run-tests\\.sh|tests/test-[^[:space:]]*\\.sh|shellcheck|markdownlint|lefthook[[:space:]]+run|compute-route\\.sh|full-suite-run\\.sh|make|npm[[:space:]]+(test|run)|pytest|cargo[[:space:]]+test|yamllint|check-[a-z0-9-]+\\.sh)([[:space:]]|$)")) then "gate"
      else "other" end end;
# Each line as an event: L (any line, for the last time a session holds), S/E
# markers, U (a call: id, bucket), R (a result: id).
def events: try ((.timestamp // "") as $ts | select($ts != "") | ($ts | secs) as $t
  | {k: "L", t: $t}, if .type == "assistant" then
      ([.message.content[]? | select(.type == "tool_use")]) as $tu
      | ([$tu[] | select(.name == "Skill") | (.input.skill // "")]) as $sk
      | (if any($tu[]; .name == "Bash" and ((.input.command // "") | test("gh pr create")))
            or any($sk[]; review | not) then {k: "E", t: $t} else empty end),
        (if any($sk[]; test("(^|[:/])polish$")) then {k: "S", t: $t} else empty end),
        ($tu[] | {k: "U", t: $t, id: .id, b: bucket})
    elif .type == "user" and is_result then
      (.message.content[] | select(.type == "tool_result") | {k: "R", t: $t, id: .tool_use_id})
    elif .type == "user" and (.isMeta != true) then
      text as $x
      | ([$x | scan("<command-name>/?([^<]+)</command-name>") | .[0]]) as $cmd
      | if ($cmd | length) > 0 then
          (if any($cmd[]; test("(^|[:/])polish$")) then {k: "S", t: $t}
           elif any($cmd[]; review) then empty else {k: "E", t: $t} end)
        elif ($x | length) > 0 and ($x | test("^\\s*<") | not) then {k: "E", t: $t}
        else empty end
    else empty end) catch empty;
# The total length of a list of [from, to] spans, overlaps counted once.
def union: sort | reduce .[] as $s ({n: 0, end: null};
    if .end == null or $s[0] > .end then .n += ($s[1] - $s[0]) | .end = $s[1]
    elif $s[1] > .end then .n += ($s[1] - .end) | .end = $s[1]
    else . end) | .n;
[inputs | fromjson? | select(type == "object") | events] as $all
| ($all | map(.t) | max // 0) as $last
| [$all[] | select(.k != "L")] as $ev
| (reduce $ev[] as $e ({runs: [], open: null};
    if $e.k == "S" then (if .open == null then .open = $e.t else . end)
    elif $e.k == "E" and .open != null then .runs += [[.open, $e.t]] | .open = null
    else . end) | if .open != null then .runs + [[.open, $last]] else .runs end) as $runs
| ([$ev[] | select(.k == "R") | {key: .id, value: .t}] | from_entries) as $res
| ([$ev[] | select(.k == "U" and (.id | type) == "string")]) as $calls
| $runs[] as [$a, $z]
| select($z > $a and ($after == "" or ($a | todate) >= $after))
| [$calls[] | select(.t >= $a and .t < $z) | {b, s: [.t, ([($res[.id] // $z), $z] | min)]}] as $spans
| [($a | floor | todate), $z - $a,
   ($spans | map(select(.b == "gate") | .s) | union),
   ($spans | map(select(.b == "commit") | .s) | union),
   ($spans | map(select(.b == "lens") | .s) | union),
   ($spans | map(select(.b == "other") | .s) | union),
   ($spans | map(.s) | union)]
| map(tostring) | join("\t")'

: >"$tmp/runs.tsv"
while IFS= read -r d; do
  [ -d "$d" ] && [ -r "$d" ] && [ -x "$d" ] || die "a transcripts directory is not readable"
  for f in "$d"/*.jsonl; do
    [ -f "$f" ] || continue
    # Most sessions never ran polish; a file with no marker holds no run.
    # grep exits 1 on no match and above 1 on a read error.
    rc=0
    grep -qE '"skill":"([a-z-]+:)?polish"|command-name>/?([a-z-]+:)?polish<' "$f" 2>/dev/null || rc=$?
    [ "$rc" -le 1 ] || die "a transcript could not be read: $(shown "$f")"
    [ "$rc" -eq 0 ] || continue
    jq -R -n -r --arg after "$after" "$runs_jq" "$f" >>"$tmp/runs.tsv" 2>/dev/null \
      || die "a transcript could not be read: $(shown "$f")"
  done
done <"$tmp/tdirs"

sort -t "$(printf '\t')" -k2,2g "$tmp/runs.tsv" | awk -F '\t' -v per_run="$per_run" '
  { start[NR] = $1; n++; span[n] = $2; tot += $2; g += $3; c += $4; l += $5; o += $6; all += $7 }
  function pct(x) { return tot > 0 ? 100 * x / tot : 0 }
  END {
    med = n == 0 ? 0 : (n % 2 ? span[(n + 1) / 2] : (span[n / 2] + span[n / 2 + 1]) / 2)
    printf "runs\t%d\tmedian-minutes\t%.1f\ttotal-minutes\t%.1f\n", n, med / 60, tot / 60
    printf "bucket\tgate\tminutes\t%.1f\tshare\t%.1f\n", g / 60, pct(g)
    printf "bucket\tcommit\tminutes\t%.1f\tshare\t%.1f\n", c / 60, pct(c)
    printf "bucket\tlens\tminutes\t%.1f\tshare\t%.1f\n", l / 60, pct(l)
    printf "bucket\tother\tminutes\t%.1f\tshare\t%.1f\n", o / 60, pct(o)
    printf "bucket\tmodel\tminutes\t%.1f\tshare\t%.1f\n", (tot - all) / 60, pct(tot - all)
    if (per_run)
      for (i = 1; i <= n; i++)
        printf "run\t%s\t%.1f\t%d\n", start[i], span[i] / 60, int(100 * i / n)
  }'
