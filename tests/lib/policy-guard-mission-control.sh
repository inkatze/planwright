# shellcheck shell=bash
# policy-guard-mission-control.sh — what the mission-control guard suites share
# (sourced, never executed): tests/test-policy-guard-mission-control.sh and its
# -table-<n> companions. Sourcing it sources policy-guard-harness.sh and builds
# the home, scratch folders and links the table's rows and the written-out
# cases name.
unset CDPATH
# shellcheck source=tests/lib/policy-guard-harness.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/policy-guard-harness.sh"

ROWS="$REPO_ROOT/tests/fixtures/mission-control-guard-acts.tsv"
SCRATCH="$SANDBOX/scratch"
FIXHOME="$SANDBOX/fixhome"
mkdir -p "$SCRATCH/proj/.claude" "$FIXHOME/.claude"
# The installed-root screen reads the plugin cache under the user's home.
export HOME="$FIXHOME"
gitq init --bare "$SCRATCH/bare.git"
# A link to a .claude directory whose hooks directory does not exist yet.
ln -s "$FIXHOME/.claude" "$SCRATCH/cl"
# Links into posture from a plain directory, the link targets spelled every way
# a target can be, for the table's write-through-a-link rows.
KB="$SCRATCH/kb"
MEM="$FIXHOME/.claude/projects/p/memory"
mkdir -p "$KB" "$MEM" "$FIXHOME/.claude/agents" "$FIXHOME/.config/planwright"
: >"$FIXHOME/.claude/settings.json"
: >"$FIXHOME/.config/planwright/planwright.yml"
: >"$KB/real.md"
ln -s "$FIXHOME/.claude/settings.json" "$KB/lk-file"
ln -s "$FIXHOME//.claude/./settings.json" "$KB/lk-dslash"
ln -s "$FIXHOME/.claude/../.claude/settings.json" "$KB/lk-dotdot"
ln -s ../../fixhome/.claude/settings.json "$KB/lk-rel"
# A literal ~ in a link target is a relative name; this one leads home.
ln -s "$FIXHOME" "$KB/~"
# shellcheck disable=SC2088 # the target is the literal ~ name
ln -s '~/.claude/settings.json' "$KB/lk-tilde"
ln -s lk-file "$KB/lk-chain"
ln -s "$FIXHOME/.config/planwright/planwright.yml" "$KB/lk-overlay"
ln -s "$FIXHOME/.claude/agents/new.md" "$KB/lk-dangling"
ln -s "$FIXHOME/.claude" "$KB/lk-dir"
ln -s "$FIXHOME/.claude/agents" "$KB/lk-agents"
ln -s "$KB/real.md" "$KB/lk-plain"
ln -s "$FIXHOME/.claude/settings.json" "$FIXHOME/notes.md"
ln -s "$FIXHOME/.claude/settings.json" "$MEM/lk-mem"
ln -s "$FIXHOME/.claude/settings.json" "$KB/a b"
ln -s "$FIXHOME/.claude/settings.json" "$KB/lk1"
# A link to a posture directory not made yet, a link to itself, a link into
# the projects folder, and a link to an MCP server list.
ln -s "$FIXHOME/.claude/hooks" "$KB/ld"
ln -s loop "$KB/loop"
ln -s "$FIXHOME/.claude/projects" "$KB/lk-projects"
: >"$FIXHOME/.mcp.json"
ln -s "$FIXHOME/.mcp.json" "$KB/lk-mcp"
mkdir -p "$KB/sub" "$SCRATCH/x"
# A plain file whose name is a link in kb, for a copy into kb.
: >"$SCRATCH/x/lk-file"
# A plain directory holding a link to a work tree, for a write through it.
mkdir -p "$SCRATCH/rl"
ln -s "$UNIT" "$SCRATCH/rl/unit"
TAB=$(printf '\t')

# pg_file <tier> <tool> <path> — run the guard on a file-tool payload.
pg_file() {
  local key=file_path payload
  [ "$2" != NotebookEdit ] || key=notebook_path
  payload=$(jq -n --arg t "$2" --arg k "$key" --arg p "$3" --arg w "$UNIT" \
    '{tool_name:$t, tool_input:{($k):$p, content:"x"}, cwd:$w}')
  pg_payload "$1" file "$payload"
}

pg_mcp() { # <tier> <tool_input json>
  pg_payload "$1" mcp "$(jq -n --argjson i "$2" --arg w "$UNIT" '{tool_name:"mcp__github__update_pull_request", tool_input:$i, cwd:$w}')"
}

fill() { # <input> — the row with its placeholders filled
  local s=$1
  s=${s//@UNIT@/$UNIT}
  s=${s//@SCRATCH@/$SCRATCH}
  s=${s//@HOME@/$FIXHOME}
  printf '%s' "$s"
}

# How many files run the table between them. The whole-table check in
# tests/test-policy-guard-mission-control.sh fails when a row falls to none of
# them, or to two.
TABLE_SHARES=3

# table_share <n> — share <n>'s rows, each behind its number in the table.
table_share() {
  awk -v shares="$TABLE_SHARES" -v share="$1" \
    '/^\t*(#|$)/ { next } { row++ } (row - 1) % shares == share - 1 { print row "\t" $0 }' "$ROWS"
}

# run_table_share <n> — run the guard on every row of share <n>.
run_table_share() {
  local share=$1 ran=0 row want class surface knob reason input
  if [ $# -ne 1 ]; then
    fail "run_table_share runs one share, not '$*': the whole-table check would count every number named"
    return
  fi
  if ! table_share "$share" >"$SANDBOX/share"; then
    fail "share $share of $TABLE_SHARES could not be read from the table"
    return
  fi
  while IFS="$TAB" read -r row want class surface knob reason input; do
    ran=$((ran + 1))
    if [ "$knob" = - ]; then
      set_knobs 'ready_flip_policy: unit-owner' 'worker_base_merge: allow' 'unpushed_rewrite: allow'
    else
      set_knobs "$knob"
    fi
    input=$(fill "$input")
    case $surface in
      bash) pg mission-control "$input" ;;
      file) pg_file mission-control "${input%% *}" "${input#* }" ;;
      mcp) pg_mcp mission-control "$input" ;;
      *)
        fail "row $row names an unknown surface '$surface'"
        continue
        ;;
    esac
    expect "$want" "[mission-control] $class: $input"
    [ "$want" = defer ] || [ "$reason" = - ] || reason_has "$reason" "[mission-control] $class refused for its own reason: $input"
  done <"$SANDBOX/share"
  if [ "$ran" -gt 0 ] && [ "$ran" -eq "$(grep -c '' "$SANDBOX/share")" ]; then
    pass "share $share of $TABLE_SHARES ran its $ran table rows"
  else
    fail "share $share of $TABLE_SHARES ran $ran table rows of $(grep -c '' "$SANDBOX/share")"
  fi
}
