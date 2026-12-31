#!/usr/bin/env bash
# mc-posture.sh — mission control's posture check: the shipped deny floor in
# force and its guard hooks wired. The skill runs it at bring-up and on every
# failsafe tick, and the launcher before every launch. `--help` holds the
# layers read, the output and the exit codes.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

help_text() {
  cat <<'HELP'
usage: mc-posture.sh check [--settings <file>]... [--project <dir>]
                           [--managed <file>] [--floor <profile>]

The floor is config/mission-control-settings.json under this script's own
root (never an overlay), or, with --floor worker, config/worker-settings.json
there: the check a launch arriving from another host makes of the worker it
starts. A mission-control session the launcher started before an update
raised its floor is held to its launch floor instead (below). Every entry of
the floor's .permissions.deny must be in the union of the loaded layers' deny
lists, and every guard hook its
.hooks.PreToolUse wires (each `scripts/<guard>.sh <args>` under its matcher)
must be wired under the same matcher in some layer, its path resolving to an
executable file: an absolute directory, or the CLAUDE_PLUGIN_ROOT token
expanded from this process's environment, which a hook inherits from the
same session.

Layers, read by jq projection only (.permissions.deny, .hooks): the user
layer (${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json), the project's
.claude/settings.json and .claude/settings.local.json, the managed settings
file, each --settings file, and, with PLANWRIGHT_MC_TOKEN set (handed only to
a mission-control session the launcher started), the profile the launcher
passed it. An absent layer is empty; one that cannot be read or parsed,
or carries a control character in a deny entry, hook or hook switch, fails
the check. Under the managed layer's allowManagedHooksOnly only its hooks
count, and under its allowManagedPermissionRulesOnly only its deny entries;
either set in another layer changes nothing. With --floor worker a layer
also fails when its env block sets CLAUDE_CODE_SIMPLE or CLAUDE_CODE_SAFE_MODE
to a true value, which skips every hook, or sets CLAUDE_PLUGIN_ROOT, which
could move the guards to another root than the one checked.

  --project  the project root (default: with PLANWRIGHT_MC_TOKEN, the
             directory the launcher started the session in; else
             CLAUDE_PROJECT_DIR; else the current directory, never a git
             top level above it)
  --managed  the managed settings file (default: the platform's path)
  --floor    mission-control (the default) or worker: the shipped profile
             the layers are held to

Output, tab separated, one line, then any raised lines:
  posture  pass
  posture  fail  <one-line reason>
  raised   deny  <entry>  <settings file>
  raised   hook  <guard script and arguments>  <matcher>

An update can install a higher floor than the one a live session was
launched with. A session the launcher started from a planwright root's own
profile then passes while everything that profile requires is in force, and
each entry or hook only the installed floor has follows as a raised line;
the check fails when those lines cannot be built. A successor launched from
the installed copy starts with all of them, the route for a raised hook;
where only managed deny entries count, it is refused until the managed file
holds the raised ones, and likewise for hooks. To put a deny entry in force
before that, the operator can add it to
.permissions.deny of the file its line names, where it binds every session
that reads the file, workers included: the entry over .claude/steps, which
the worker profile leaves out on purpose, stops the file tools writing step
output there. Any other session, and every --floor worker check, is held to
the installed floor. The launch floor is read from the recorded path, so an
update that rewrites that file in place (a checkout) prints no raised line.

Every reason ends with (jq: <path>), the jq resolved from PATH when the
check starts. A layer whose jq run fails is read once more before it fails;
a failure that stands names jq's exit status and its stderr.

Exit codes: 0 pass; 1 fail, or a report with raised lines that could not be
written in full, even where its pass line was; 2 usage, or jq, sed, awk or
grep absent.
HELP
}

me=mc-posture
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
root=$(cd "$script_dir/.." && pwd -P) || exit 2
floor_kind=mission-control
TAB=$(printf '\t')

usage() {
  printf '%s\n' "usage: $me check [--settings <file>]... [--project <dir>] [--managed <file>] [--floor <profile>]" >&2
  exit 2
}

# fail <reason>: the one result line, with control characters dropped. It
# names the jq the check resolved, since a session can resolve another one
# than the operator's shell does.
jq=''
fail() {
  printf 'posture\tfail\t%s\n' "$(printf '%s%s' "$1" "${jq:+ (jq: $jq)}" | tr -d '\000-\037\177')"
  exit 1
}

case ${1-} in
  -h | --help)
    help_text
    exit 0
    ;;
esac
[ "$#" -ge 1 ] && [ "$1" = check ] || usage
shift
# A reader missing would read every layer as empty of what it looks for.
jq=$(command -v jq) || jq=''
[ -n "$jq" ] || {
  printf '%s\n' "$me: jq is required and was not found on PATH: ${PATH-}" >&2
  exit 2
}
for t in sed awk grep; do
  command -v "$t" >/dev/null 2>&1 || {
    printf '%s\n' "$me: $t is required" >&2
    exit 2
  }
done

layers=()
project='' managed=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --settings | --project | --managed | --floor)
      [ "$#" -ge 2 ] && [ -n "$2" ] || usage
      case $1 in
        --settings) layers+=("$2") ;;
        --project) project=$2 ;;
        --managed) managed=$2 ;;
        --floor)
          case $2 in
            mission-control | worker) floor_kind=$2 ;;
            *) usage ;;
          esac
          ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done
floor=$root/config/$floor_kind-settings.json
if [ -z "$managed" ]; then
  case $(uname -s 2>/dev/null) in
    Darwin) managed='/Library/Application Support/ClaudeCode/managed-settings.json' ;;
    *) managed=/etc/claude-code/managed-settings.json ;;
  esac
fi
user_dir=${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}
# A --settings file is one the caller says is loaded, so it must exist.
for l in ${layers[@]+"${layers[@]}"}; do
  [ -f "$l" ] || fail "the settings layer $l does not exist"
done
launched='' launched_cwd=''
if [ -n "${PLANWRIGHT_MC_TOKEN:-}" ]; then
  # The token binds this session to the launcher's registry row, which
  # records the profile the session was launched with and its directory.
  fh=$(/bin/sh "$script_dir/fleet-state.sh" root </dev/null 2>/dev/null) || fail "the fleet home holding the launcher's registry cannot be resolved"
  launched=''
  for row in "$fh"/mission-control/sessions/*; do
    [ -f "$row" ] && [ ! -L "$row" ] || continue
    # The token is read from the environment, never argv, which other
    # local users can list.
    launched=$(awk -F '\t' '
      $1 == "token" { tok = $2 } $1 == "kind" { kind = $2 } $1 == "profile" { prof = $2 } $1 == "cwd" { cwd = $2 }
      END { if (tok == ENVIRON["PLANWRIGHT_MC_TOKEN"] && kind == "mission-control") print prof "\t" cwd }' "$row")
    [ -z "$launched" ] || break
  done
  [ -n "$launched" ] || fail "this session holds a mission-control token that no launcher registry row carries"
  launched_cwd=${launched#*"$TAB"}
  launched=${launched%%"$TAB"*}
  case $launched in /*) ;; *) fail "the launcher registry row records no absolute profile path" ;; esac
  [ -f "$launched" ] || fail "the profile this session was launched with, $launched, does not exist"
fi
# The project layers are the session's own: the directory the launcher
# started it in, else the one Claude Code names, else where it runs. A git
# top level above it is another project.
if [ -z "$project" ]; then
  case $launched_cwd in
    /*) project=$launched_cwd ;;
    *) project=${CLAUDE_PROJECT_DIR:-} ;;
  esac
  [ -n "$project" ] || project=$(pwd -P) || fail "the current directory cannot be resolved"
fi
[ -d "$project" ] || fail "the project root $project is not a directory"
layers+=("$user_dir/settings.json" "$project/.claude/settings.json" "$project/.claude/settings.local.json")
[ -z "$launched" ] || layers+=("$launched")

[ -f "$floor" ] && [ -r "$floor" ] || fail "the shipped $floor_kind profile ${floor#"$root"/} cannot be read"

US=$(printf '\037')
NL='
'
tmpd=$(mktemp -d "${TMPDIR:-/tmp}/mc-posture.XXXXXX") || fail "a scratch directory cannot be created"
trap 'rm -rf "$tmpd"' EXIT
# One jq run per layer, one line per fact: `F <disableAllHooks>
# <allowManagedHooksOnly> <allowManagedPermissionRulesOnly>`, `D <deny
# entry>`, `H <matcher>US<command>`, `E <variable>` for an env entry that can
# switch the hooks off or move their root (truth read as env_truthy in
# fleet-dispatch-env.sh reads it), and `X` for a value carrying a control
# character, which would forge a fact.
# shellcheck disable=SC2016 # a jq program, not shell expansions
project_facts='
  def list(x; what): if x == null then [] elif (x | type) == "array" then x else error(what + " is not a list") end;
  def ctl: type == "string" and (explode | any(. < 32 or . == 127));
  def flag(x): if x == null or x == false then "false" else "true" end;
  def truthy: (if type == "number" then . + 0 else . end) | tostring | ascii_downcase | explode | map(select((. >= 48 and . <= 57) or (. >= 97 and . <= 122))) | implode
    | . == "1" or . == "true" or . == "yes" or . == "on";
  if type != "object" then error("not an object") else . end
  | (if [.disableAllHooks, .allowManagedHooksOnly, .allowManagedPermissionRulesOnly] | any(ctl) then "X"
     else "F " + flag(.disableAllHooks) + " " + flag(.allowManagedHooksOnly) + " " + flag(.allowManagedPermissionRulesOnly) end),
    (.env | objects
      | (("CLAUDE_CODE_SIMPLE", "CLAUDE_CODE_SAFE_MODE") as $k | select(.[$k] | truthy) | "E " + $k),
        (select(has("CLAUDE_PLUGIN_ROOT")) | "E CLAUDE_PLUGIN_ROOT")),
    (list(.permissions.deny; "deny")[] | strings | if ctl then "X" else "D " + . end),
    (list(.hooks.PreToolUse; "PreToolUse")[]
      | (.matcher // "") as $m | list(.hooks; "hooks")[] | select(.type == "command")
      | if ($m | ctl) or (.command | ctl) then "X" else "H " + $m + "\u001f" + .command end)'

jq_err="$tmpd/jq-err"
# facts <file>: the file's facts in fx. A failed run is retried once, so a
# fork or exec failing under load does not refuse a launch; a failure that
# stands leaves why_jq, naming jq's exit status and its stderr on one line.
# Called directly, never in a command substitution, which would drop both.
fx='' why_jq=''
facts() {
  local rc err
  fx=$("$jq" -r "$project_facts" "$1" 2>"$jq_err") && return 0
  fx=$("$jq" -r "$project_facts" "$1" 2>"$jq_err") && return 0
  rc=$?
  # jq's errors quote the layer's content: C1 controls go, as in the repo's
  # other sanitizers, since fail() drops only C0 and DEL.
  err=$(tr -d '\200-\237' <"$jq_err" | tr '\t\r' '  ')
  err=${err//"$NL"/ }
  case $rc in
    126) why_jq="jq at $jq cannot be executed (exit $rc)" ;;
    127) why_jq="jq not found at $jq (exit $rc)" ;;
    *) why_jq="jq exited $rc" ;;
  esac
  [ -z "$err" ] || why_jq="$why_jq: ${err:0:400}"
  return 1
}

facts "$floor" || fail "the shipped profile ${floor#"$root"/} cannot be parsed: $why_jq"
floor_facts=$fx
printf '%s\n' "$floor_facts" | grep -q '^D ' || fail "the shipped deny floor in ${floor#"$root"/} is empty"

union_deny="$tmpd/deny"
union_hooks="$tmpd/hooks"
managed_hooks="$tmpd/managed-hooks"
managed_deny="$tmpd/managed-deny"
: >"$union_deny"
: >"$union_hooks"
: >"$managed_hooks"
: >"$managed_deny"
managed_only=0 managed_rules=0 launched_facts=''
for l in ${layers[@]+"${layers[@]}"} "$managed"; do
  [ -e "$l" ] || [ -L "$l" ] || continue
  [ -f "$l" ] && [ -r "$l" ] || fail "the settings layer $l cannot be read"
  facts "$l" || fail "the settings layer $l cannot be parsed: $why_jq"
  lf=$fx
  [ "$l" != "$launched" ] || launched_facts=$lf
  printf '%s\n' "$lf" | grep -qx X && fail "the settings layer $l carries a control character in a deny entry, hook or hook switch"
  read -r f_off f_hooks f_rules <<<"$(printf '%s\n' "$lf" | sed -n 's/^F //p')"
  [ "$f_off" != true ] || fail "every hook is turned off (disableAllHooks) in the settings layer $l"
  if [ "$floor_kind" = worker ]; then
    f_env=$(printf '%s\n' "$lf" | sed -n 's/^E //p' | head -n 1)
    [ -z "$f_env" ] || fail "the settings layer $l sets $f_env in its env block, so the guard hooks may not run"
  fi
  if [ "$l" = "$managed" ]; then
    [ "$f_hooks" != true ] || managed_only=1
    [ "$f_rules" != true ] || managed_rules=1
  fi
  printf '%s\n' "$lf" | sed -n 's/^D //p' >>"$union_deny"
  printf '%s\n' "$lf" | sed -n 's/^H //p' >>"$union_hooks"
  if [ "$l" = "$managed" ]; then
    printf '%s\n' "$lf" | sed -n 's/^D //p' >>"$managed_deny"
    printf '%s\n' "$lf" | sed -n 's/^H //p' >>"$managed_hooks"
  fi
done
# Under allowManagedHooksOnly only the managed layer's hooks run, and under
# allowManagedPermissionRulesOnly only its permission rules apply.
[ "$managed_only" = 0 ] || union_hooks=$managed_hooks
[ "$managed_rules" = 0 ] || union_deny=$managed_deny

# invocation <command>: the `scripts/<guard>.sh <args>` part of a shipped
# hook command, up to its first non-word argument.
invocation() {
  local r=${1#*/scripts/}
  [ "$r" != "$1" ] || return 0
  printf 'scripts/%s\n' "$r" | sed -n 's|^\(scripts/[a-z0-9-]*\.sh\( [a-z0-9-][a-z0-9-]*\)*\).*|\1|p'
}
# guard_dir <prefix>: the directory a hook command's unquoted prefix names.
guard_dir() {
  local pre=${1#\"}
  pre=${pre%\"}
  # shellcheck disable=SC2016 # the literal tokens a hook command carries
  case $pre in
    '$CLAUDE_PLUGIN_ROOT' | '${CLAUDE_PLUGIN_ROOT}') printf '%s\n' "${CLAUDE_PLUGIN_ROOT:-}" ;;
    /*) printf '%s\n' "$pre" ;;
  esac
}
# planwright_guard <dir> <script>: 0 when <dir>/<script> is this root's own
# guard, or an executable guard under a planwright plugin root.
planwright_guard() {
  [ -n "$1" ] && [ -f "$1/$2" ] && [ -x "$1/$2" ] || return 1
  [ "$1/$2" -ef "$root/$2" ] && return 0
  "$jq" -e '.name == "planwright"' "$1/.claude-plugin/plugin.json" >/dev/null 2>&1
}

# planwright_profile <file>: 0 when <file> is the mission-control profile a
# planwright root ships, neither it nor its config directory a symbolic link.
planwright_profile() {
  local r=${1%/config/mission-control-settings.json}
  [ "$r" != "$1" ] && [ -f "$1" ] && [ ! -L "$1" ] && [ ! -L "$r/config" ] || return 1
  "$jq" -e '.name == "planwright"' "$r/.claude-plugin/plugin.json" >/dev/null 2>&1
}

# missing_deny <facts>: the deny entries in <facts> that no layer holds.
missing_deny() {
  printf '%s\n' "$1" | sed -n 's/^D //p' >"$tmpd/floor-deny" && [ -s "$tmpd/floor-deny" ] || return 1
  awk 'FILENAME == ARGV[1] { have[$0] = 1; next } !($0 in have)' "$union_deny" "$tmpd/floor-deny"
}

# hooks_of <facts>: the guard hooks in <facts>, into $tmpd/floor-hooks; 1 when
# there are none or they cannot be read.
hooks_of() {
  printf '%s\n' "$1" | sed -n 's/^H //p' >"$tmpd/floor-hooks" && [ -s "$tmpd/floor-hooks" ]
}

# hook_in_force <matcher>US<command>: 0 when the shipped guard hook is wired
# and resolves; else 1 with the reason in why.
hook_in_force() {
  local fm=${1%%"$US"*} fc=${1#*"$US"} inv tail wired=0 l_line lc
  inv=$(invocation "$fc")
  # A wired hook ends exactly as the shipped one does, so one that discards
  # the guard's verdict or drops its fail-closed suffix is not wired.
  tail="/$inv${fc#*"/$inv"}"
  while IFS= read -r l_line; do
    [ "${l_line%%"$US"*}" = "$fm" ] || continue
    lc=${l_line#*"$US"}
    case $lc in *"$tail") ;; *) continue ;; esac
    wired=1
    planwright_guard "$(guard_dir "${lc%"$tail"}")" "${inv%% *}" && return 0
  done <"$union_hooks"
  if [ "$wired" = 1 ]; then
    why="the guard hook $inv is wired for $fm, but its script does not resolve to a planwright guard (is CLAUDE_PLUGIN_ROOT a planwright root in this session?)"
  else
    why="the guard hook $inv is not wired for $fm in any loaded settings layer"
  fi
  return 1
}

# floor_in_force <facts>: 0 when every deny entry and guard hook in <facts>
# is in force; else 1 with the first reason in why.
why=''
floor_in_force() {
  local missing h
  missing=$(missing_deny "$1") || {
    why="the shipped deny floor cannot be compared with the loaded settings layers"
    return 1
  }
  if [ -n "$missing" ]; then
    why="the shipped deny floor is not in force: $(printf '%s\n' "$missing" | awk 'END { print NR }') of its entries are in no loaded settings layer, among them ${missing%%"$NL"*}"
    return 1
  fi
  hooks_of "$1" || {
    why="the shipped guard hooks cannot be compared with the loaded settings layers"
    return 1
  }
  while IFS= read -r h; do
    hook_in_force "$h" || return 1
  done <"$tmpd/floor-hooks"
}

while IFS= read -r h; do
  [ -n "$(invocation "${h#*"$US"}")" ] || fail "a shipped guard hook in ${floor#"$root"/} names no planwright script"
done < <(printf '%s\n' "$floor_facts" | sed -n 's/^H //p')

if floor_in_force "$floor_facts"; then
  printf 'posture\tpass\n'
  exit 0
fi
# An update can raise the installed floor under a live session, which keeps
# the settings it was launched with. Such a session is held to all of its own
# launch floor, and what the raise added is printed for the operator. That
# profile says nothing of a worker, so the worker floor has no such fallback.
if [ "$floor_kind" != mission-control ] || [ -z "$launched" ] || ! planwright_profile "$launched"; then
  fail "$why"
fi
for f in D H; do
  printf '%s\n' "$launched_facts" | grep -q "^$f ." || fail "$why"
done
floor_in_force "$launched_facts" || fail "$why"

unlisted="what the installed floor adds to this session's launch floor cannot be listed"
if ! raised_deny=$(missing_deny "$floor_facts") || ! hooks_of "$floor_facts"; then
  fail "$unlisted"
fi
deny_layer=$user_dir/settings.json
[ "$managed_rules" = 0 ] || deny_layer=$managed
deny_layer=$(printf '%s' "$deny_layer" | tr -d '\000-\037\177') || fail "$unlisted"
# The lines are built before the pass is printed, so one that cannot be read
# refuses instead of going missing under a pass.
raised=''
while [ -n "$raised_deny" ]; do
  raised="${raised}raised${TAB}deny${TAB}${raised_deny%%"$NL"*}$TAB$deny_layer$NL"
  case $raised_deny in
    *"$NL"*) raised_deny=${raised_deny#*"$NL"} ;;
    *) raised_deny='' ;;
  esac
done
while IFS= read -r h; do
  # The launch floor's own hooks were just found in force.
  case $NL$launched_facts$NL in *"${NL}H $h$NL"*) continue ;; esac
  hook_in_force "$h" && continue
  inv=$(invocation "${h#*"$US"}")
  [ -n "$inv" ] || fail "$unlisted"
  raised="${raised}raised${TAB}hook$TAB$inv$TAB${h%%"$US"*}$NL"
done <"$tmpd/floor-hooks" || fail "$unlisted"
printf 'posture\tpass\n%s' "$raised" || exit 1
exit 0
