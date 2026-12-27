#!/bin/sh
# fleet-launch-record.sh — what a stream-json session was launched with, kept
# so that `fleet-streamjson.sh relaunch --as-launched` can prove a resume
# brings the session back under the same permissions, or refuse. The verbs are
# in usage() below; docs/fleet.md lists what is compared.
#
# A part that cannot be read is recorded as such and never compares equal.
# Exit: 0 written, or no difference; 1 `check` found differences; 2 usage, or
# no usable record or key; 3 the record could not be written.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

me=fleet-launch-record.sh
FORMAT=1
script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
TAB=$(printf '\t')
NL='
'

die() {
  printf '%s: %s\n' "$me" "$1" >&2
  exit "${2:-2}"
}
usage() {
  cat >&2 <<'USAGE'
usage:
  fleet-launch-record.sh write <state-dir> <facts> [--owner <token>]
      [--model <m>] [--effort <e>] [--planwright <version>]
      [--args-file <file> | -- <arg>...]
      replace <state-dir>/launch-record whole
  fleet-launch-record.sh check <state-dir> <facts>
      work the same facts out again and print the name of each part that
      differs, one per line: never a value or a digest
  fleet-launch-record.sh field <state-dir> <name>
      print a recorded value
  fleet-launch-record.sh args <state-dir>
      print the arguments after `--`, one per line, for `printf %b`
  fleet-launch-record.sh encode [<arg>...]
      print arguments in that form, for a caller that has to write the record
      once they are no longer at hand
  <facts>: --cwd <dir> --settings <file> --policy <file|-> --root <dir>
           --sandbox on|off [--sandbox-settings <file>]
USAGE
  exit 2
}

# encode_args <arg>...: octal escapes, so any byte but NUL stays on one line.
encode_args() {
  for ea_a in "$@"; do
    # Every blank goes: BSD od pads its last line with them.
    printf '%s\n' "$(printf '%s' "$ea_a" | od -An -v -to1 | tr -d ' \n' | sed 's/[0-7][0-7][0-7]/\\0&/g')"
  done
}
if [ "${1:-}" = encode ]; then
  shift
  encode_args "$@"
  exit 0
fi
[ $# -ge 2 ] || usage
verb=$1
state=$2
shift 2
case $verb in write | check | field | args) ;; *) usage ;; esac
record=$state/launch-record

# record_ok: the record is a regular file of this format, written to its end.
record_ok() {
  [ -f "$record" ] && [ ! -L "$record" ] && [ -r "$record" ] || return 1
  [ "$(head -n 1 "$record")" = "format$TAB$FORMAT" ] && [ "$(tail -n 1 "$record")" = end ]
}

case $verb in
  field)
    [ $# -eq 1 ] || usage
    record_ok || die 'no usable launch record'
    awk -F '\t' -v n="$1" '$1 == "field" && $2 == n { print $3; found = 1; exit } END { exit !found }' "$record" || exit 2
    exit 0
    ;;
  args)
    [ $# -eq 0 ] || usage
    record_ok || die 'no usable launch record'
    awk -F '\t' '$1 == "arg" { print $2 }' "$record"
    exit 0
    ;;
esac

cwd='' settings='' policy='' root='' sandbox='' sandbox_settings=''
owner='' model='' effort='' planwright='' args_file=''
while [ $# -gt 0 ]; do
  case $1 in
    --)
      shift
      break
      ;;
  esac
  [ $# -ge 2 ] || usage
  case $1 in
    --cwd) cwd=$2 ;;
    --settings) settings=$2 ;;
    --policy) policy=$2 ;;
    --root) root=$2 ;;
    --sandbox) sandbox=$2 ;;
    --sandbox-settings) sandbox_settings=$2 ;;
    --owner) owner=$2 ;;
    --model) model=$2 ;;
    --effort) effort=$2 ;;
    --planwright) planwright=$2 ;;
    --args-file) args_file=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$cwd" ] && [ -n "$settings" ] && [ -n "$policy" ] && [ -n "$root" ] || usage
case $sandbox in on | off) ;; *) usage ;; esac
for v in "$owner" "$model" "$effort" "$planwright"; do
  case $v in *[[:cntrl:]]*) usage ;; esac
done
cwd=$(cd -P -- "$cwd" 2>/dev/null && pwd -P) || die 'the launch directory is gone'

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$@"; }
  # shellcheck disable=SC2016 # expanded by the shell xargs and find start
  sha_all='exec sha256sum -- "$@"'
elif command -v shasum >/dev/null 2>&1; then
  sha() { shasum -a 256 "$@"; }
  # shellcheck disable=SC2016 # expanded by the shell xargs and find start
  sha_all='exec shasum -a 256 -- "$@"'
else
  die 'no sha256sum or shasum on this host' 3
fi

# Every digest is keyed, with a random owner-only key the first write makes: an
# address can hold a credential and a path a name, and a plain digest of either
# could be guessed offline. Only the digests hide what they stand for: the
# owner, the model, the effort and the arguments after `--` are kept as given,
# a path among them included, in the session's own owner-only state directory.
home=$(/bin/sh "$script_dir/fleet-state.sh" root </dev/null) || die 'cannot resolve the fleet home' 3
key=$home/launch-record.key
if [ ! -e "$key" ] && [ ! -L "$key" ]; then
  [ "$verb" = write ] || die 'the key the record was made with is gone'
  mkdir -p -- "$home" || die 'cannot make the fleet home' 3
  ktmp=$(mktemp "$home/.launch-record.key.XXXXXX") || die 'cannot make the record key' 3
  od -An -N32 -tx1 /dev/urandom | tr -d ' \n' >"$ktmp"
  [ "$(wc -c <"$ktmp" | tr -d ' ')" = 64 ] || {
    rm -f -- "$ktmp"
    die 'cannot draw a record key' 3
  }
  # Two first launches at once keep one key: the link fails for the second.
  ln -- "$ktmp" "$key" 2>/dev/null || :
  rm -f -- "$ktmp"
fi
[ -f "$key" ] && [ ! -L "$key" ] && [ "$(wc -c <"$key" | tr -d ' ')" = 64 ] \
  && [ "$(find "$key" -prune -user "$(id -u)" ! -perm -g=r ! -perm -o=r -print)" = "$key" ] \
  || die 'the record key is not an owner-only file of this script' "$([ "$verb" = write ] && echo 3 || echo 2)"

work=$(mktemp -d "${TMPDIR:-/tmp}/launch-record.XXXXXX") || die 'no scratch directory' 3
tmp=''
trap 'rm -rf -- "$work"; [ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
parts=$work/parts
{ : >"$parts" && mkdir -- "$work/in" "$work/out"; } || die 'no scratch directory' 3 # not-a-lock: a fresh private folder

# slot: name the next part's own content file in $slot. Called, as part is, in
# this shell only, never in a pipeline's: the number would be lost.
slot_n=100000
slot() {
  slot_n=$((slot_n + 1))
  slot=$work/in/$slot_n
}
# part <name> [<file>]: the part's content is <file>, else the current slot.
part() {
  printf '%s\t%s\n' "${2:-$slot}" "$1" >>"$work/names"
}
part_unread() {
  printf 'part\t%s\tunread\n' "$1" >>"$parts"
}

# parts_digest: the keyed digest of every part taken. All contents are hashed
# in one pass, then each hash behind the key in a second; the key is read and
# written by this shell alone, never an argument other processes could read.
parts_digest() {
  pd_key=''
  IFS= read -r pd_key <"$key" || [ -n "$pd_key" ] || return 1
  pd_n=100000
  while IFS="$TAB" read -r pd_f _; do
    printf '%s\0' "$pd_f"
  done <"$work/names" >"$work/list"
  xargs -0 sh -c "$sha_all" sh <"$work/list" >"$work/inner" || return 1
  while read -r pd_h pd_f; do
    pd_n=$((pd_n + 1))
    printf '%s%s' "$pd_key" "${pd_h#\\}" >"$work/out/$pd_n" || return 1
  done <"$work/inner"
  (cd -- "$work/out" && set +f && sha -- *) >"$work/outer" || return 1
  awk -v t="$TAB" '
    FILENAME == ARGV[1] { d[FNR] = $1; n = FNR; next }
    { print "part" t substr($0, index($0, t) + 1) t d[FNR]; m = FNR }
    END { exit n != m }' "$work/outer" "$work/names" >>"$parts"
}

# part_files <name> <list> [<base>]: record the path and content of each listed
# file, one under <base> by its path from there: the same content installed at
# another path is the same.
part_files() {
  pf_ok=1
  slot
  : >"$slot"
  : >"$work/present"
  : >"$work/labels"
  while IFS= read -r pf_f; do
    [ -n "$pf_f" ] || continue
    pf_l=$pf_f
    [ -z "${3:-}" ] || case $pf_f in "$3"/*) pf_l=./${pf_f#"$3"/} ;; esac
    if [ ! -e "$pf_f" ]; then
      printf 'absent %s\n' "$pf_l" >>"$slot"
    elif [ -f "$pf_f" ] && [ -r "$pf_f" ]; then
      printf '%s\0' "$pf_f" >>"$work/present"
      printf '%s\n' "$pf_l" >>"$work/labels"
    else
      pf_ok=0
    fi
  done <"$2"
  if [ -s "$work/present" ]; then
    { xargs -0 sh -c "$sha_all" sh <"$work/present" >"$work/digests" 2>/dev/null \
      && awk '
        FILENAME == ARGV[1] { d[FNR] = $1; sub(/^\\/, "", d[FNR]); n = FNR; next }
        { print d[FNR] "  " $0; m = FNR }
        END { exit n != m }' "$work/digests" "$work/labels" >>"$slot"; } || pf_ok=0
  fi
  if [ "$pf_ok" = 1 ]; then part "$1"; else part_unread "$1"; fi
}

# tree <dir> [plugin]: the digest and name of every file under it, in a new
# slot. At a plugin's root Claude Code marks a plugin in use and one to be
# removed, which says nothing about what it does; deeper down those names count.
tree() {
  slot
  (
    cd -- "$1" 2>/dev/null || exit 1
    set -- "${2:-}" . -name .git -prune
    [ "$1" != plugin ] || set -- "$@" -o -path ./.in_use -prune -o -path ./.orphaned_at -prune
    shift
    find "$@" -o -type l -exec sh -c 'for l; do printf "%s -> " "$l"; readlink "$l"; done' sh {} + | sort
    find "$@" -o -type f -exec sh -c "$sha_all" sh {} + | sort -k 2
  ) >"$slot" 2>"$work/tree-err" && [ ! -s "$work/tree-err" ]
}

# approvals <base> <dir>...: the frontmatter of each skill and command file
# under the folders that names tool approvals or hooks, with the file's name,
# from <base> on where it lies under it.
approvals() {
  ap_base=$1
  shift
  : >"$work/md"
  for ap_d in "$@"; do
    [ ! -d "$ap_d" ] || find -L "$ap_d" -name '*.md' -type f -print 2>/dev/null
  done | sort | tr '\n' '\0' >"$work/md"
  [ -s "$work/md" ] || return 0
  # Past the frontmatter a file is only skipped, and one awk cannot open ends
  # the read, which fails the part.
  # shellcheck disable=SC2016 # awk's fields, not the shell's
  AP_BASE=$ap_base xargs -0 awk '
    function out() { if (hit) printf "%s\n%s", f, body; hit = 0; body = ""; on = 0 }
    BEGIN { b = ENVIRON["AP_BASE"] "/" }
    FNR == 1 {
      out(); f = FILENAME; on = ($0 ~ /^---[ \t\r]*$/)
      if (length(b) > 1 && index(f, b) == 1) f = "./" substr(f, length(b) + 1)
      next
    }
    !on { nextfile }
    /^---[ \t\r]*$/ { on = 0; next }
    { body = body $0 "\n"; if ($0 ~ /^(allowed-tools|allowedTools|hooks|shell)[ \t]*:/) hit = 1 }
    END { out() }' <"$work/md" 2>/dev/null
}

# part_approvals <name> <base> <dir>...: approvals, as a part.
part_approvals() {
  pa_name=$1
  shift
  slot
  if approvals "$@" >"$slot"; then part "$pa_name"; else part_unread "$pa_name"; fi
}

# --- the launch itself ------------------------------------------------------

if [ -f "$settings" ] && [ -r "$settings" ]; then part profile "$settings"; else part_unread profile; fi
if [ "$policy" = - ]; then
  slot
  : >"$slot"
  part 'permission policy'
elif [ -f "$policy" ] && [ -r "$policy" ]; then
  part 'permission policy' "$policy"
else
  part_unread 'permission policy'
fi
slot
printf '%s\n' "$sandbox" >"$slot"
if [ -z "$sandbox_settings" ] || cat -- "$sandbox_settings" >>"$slot"; then part sandbox; else part_unread sandbox; fi

# --- where the session's own files and model are ----------------------------

claude_dir=${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}
claude_real=$(cd -P -- "$claude_dir" 2>/dev/null && pwd -P) || claude_real=$claude_dir
slot
printf '%s\n' "$claude_real" >"$slot"
part 'Claude configuration folder'

# env_part <name> <variable>...: which of the variables are set, and to what.
env_part() {
  ep_name=$1
  slot
  shift
  for ep_v in "$@"; do
    eval "[ -z \"\${$ep_v+set}\" ] || printf '%s=%s\\n' $ep_v \"\$$ep_v\""
  done >"$slot"
  part "$ep_name"
}
# The names only: the loop above reads values, and none reaches an argument.
regions=$(env | sed -n 's/^\(VERTEX_REGION_CLAUDE_[A-Z0-9_]*\)=.*/\1/p' | sort)
# shellcheck disable=SC2086 # a list of variable names
env_part 'model address or provider' ANTHROPIC_BASE_URL ANTHROPIC_BEDROCK_BASE_URL \
  ANTHROPIC_BEDROCK_MANTLE_BASE_URL ANTHROPIC_AWS_BASE_URL ANTHROPIC_VERTEX_BASE_URL \
  ANTHROPIC_VERTEX_PROJECT_ID ANTHROPIC_GOOGLE_CLOUD_BASE_URL ANTHROPIC_GOOGLE_CLOUD_LOCATION \
  ANTHROPIC_GOOGLE_CLOUD_PROJECT ANTHROPIC_FOUNDRY_BASE_URL ANTHROPIC_FOUNDRY_RESOURCE \
  ANTHROPIC_BEDROCK_REGION_PREFIX CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX \
  CLAUDE_CODE_USE_FOUNDRY CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS \
  CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST \
  ANTHROPIC_CUSTOM_HEADERS HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy \
  all_proxy no_proxy AWS_REGION AWS_DEFAULT_REGION CLOUD_ML_REGION $regions
env_part 'model environment' ANTHROPIC_MODEL ANTHROPIC_SMALL_FAST_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL \
  ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL ANTHROPIC_DEFAULT_FABLE_MODEL \
  CLAUDE_CODE_SUBAGENT_MODEL CLAUDE_CODE_EFFORT_LEVEL

# --- the Claude settings files ----------------------------------------------

main_root=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || main_root=''
case $main_root in
  */.git) main_root=${main_root%/.git} ;;
  *) main_root='' ;;
esac
have_jq=0
! command -v jq >/dev/null 2>&1 || have_jq=1

# Keys that change what the operator sees and nothing the session may do.
# Every key not named here counts, one this list does not know included.
# shellcheck disable=SC2016 # a key that starts with a dollar sign
display_keys='["$schema","theme","tui","editorMode","statusLine","attribution","includeCoAuthoredBy","agentPushNotifEnabled","inputNeededNotifEnabled","preferredNotifChannel","skipWorkflowUsageWarning","feedbackDrafts","spinnerTipsEnabled","spinnerVerbs"]'
: >"$work/commands"
: >"$work/enabled"

# settings_part <name> <file>...: the files' content by group of keys, their
# hook commands and their plugin switches kept for the parts below.
settings_part() {
  sp_name=$1
  shift
  sp_to=''
  for sp_g in permissions hooks sandbox plugins other; do
    slot
    : >"$slot"
    sp_to="$sp_to$sp_g=$slot_n "
  done
  sp_bad=0
  for sp_f in "$@"; do
    [ -e "$sp_f" ] || continue
    if [ ! -f "$sp_f" ] || [ ! -r "$sp_f" ]; then
      sp_bad=1
      continue
    fi
    # An unparsable file, or any file without jq, counts byte for byte.
    if [ "$have_jq" = 0 ] || ! jq -e 'type == "object"' "$sp_f" >/dev/null 2>&1; then
      cat -- "$sp_f" >>"$slot"
      continue
    fi
    # One line per group: its name, a tab, its canonical content. A command or
    # a plugin name over several lines names no file and no plugin.
    jq -r --argjson d "$display_keys" '
      def group($n; $keys): with_entries(select(.key as $k | $keys | index($k))) | select(. != {})
        | "\($n)\t\(tojson)";
      ["hooks", "disableAllHooks"] as $h | ["enabledPlugins", "extraKnownMarketplaces"] as $p
      | walk(if type == "object" then to_entries | sort_by(.key) | from_entries else . end)
      | group("permissions"; ["permissions"]), group("hooks"; $h), group("sandbox"; ["sandbox"]), group("plugins"; $p),
        group("other"; keys - $d - $h - $p - ["permissions", "sandbox"]),
        ((.hooks? // {}) | .. | objects | .command? // empty | strings | "commands\t\(gsub("\n"; " "))"),
        ((.enabledPlugins? // {}) | to_entries[] | "enabled\t\(.key)\t\(.value != false)")' \
      "$sp_f" >"$work/groups" 2>/dev/null \
      && awk -v w="$work/" -v to="$sp_to" '
        BEGIN { n = split(to, p, " "); for (i = 1; i <= n; i++) { split(p[i], q, "="); at[q[1]] = "in/" q[2] } }
        { i = index($0, "\t"); g = substr($0, 1, i - 1); print substr($0, i + 1) >>(w ((g in at) ? at[g] : g)) }' "$work/groups" \
      || sp_bad=1
  done
  for sp_g in $sp_to; do
    if [ "$sp_bad" = 1 ]; then part_unread "$sp_name: ${sp_g%=*}"; else part "$sp_name: ${sp_g%=*}" "$work/in/${sp_g#*=}"; fi
  done
}

settings_part 'user settings' "$claude_dir/settings.json"
settings_part 'project settings' "$cwd/.claude/settings.json"
if [ -n "$main_root" ] && [ "$main_root" != "$cwd" ]; then
  settings_part 'local settings' "$main_root/.claude/settings.local.json" "$cwd/.claude/settings.local.json"
else
  settings_part 'local settings' "$cwd/.claude/settings.local.json"
fi
# PLANWRIGHT_MANAGED_SETTINGS_DIR adds a folder and never replaces one.
{
  printf '%s\n' "$claude_dir/remote-settings.json" \
    '/Library/Managed Preferences/com.anthropic.claudecode.plist' \
    "/Library/Managed Preferences/$(id -un)/com.anthropic.claudecode.plist"
  for d in /etc/claude-code '/Library/Application Support/ClaudeCode' "${PLANWRIGHT_MANAGED_SETTINGS_DIR:-}"; do
    [ -n "$d" ] || continue
    printf '%s\n' "$d/managed-settings.json" "$d/managed-mcp.json"
    [ ! -d "$d/managed-settings.d" ] || find "$d/managed-settings.d" -name '*.json' -print | sort
  done
} >"$work/managed"
part_files 'managed settings' "$work/managed"

# The files a settings hook names, with its variables and quotes resolved the
# way a shell would for a plain path; a command line's other words name none.
sed -e 's/["'"'"']//g' -e "s|\${HOME}|${HOME:-}|g" -e "s|\$HOME|${HOME:-}|g" \
  -e "s|\${CLAUDE_PROJECT_DIR}|$cwd|g" -e "s|\$CLAUDE_PROJECT_DIR|$cwd|g" "$work/commands" 2>/dev/null \
  | tr ' ;&|()<>' '[\n*]' \
  | sed "s|^~/|${HOME:-}/|" | sort -u | while IFS= read -r w; do
  case $w in
    /*) ;;
    */*) w=$cwd/$w ;;
    *) continue ;;
  esac
  [ ! -f "$w" ] || printf '%s\n' "$w"
done >"$work/hook-files"
part_files 'settings hook scripts' "$work/hook-files"

# --- tool servers -----------------------------------------------------------

d=$cwd
while :; do
  printf '%s\n' "${d%/}/.mcp.json"
  [ -n "$d" ] || break
  d=${d%/*}
done >"$work/mcp"
part_files 'project tool servers' "$work/mcp"
user_file=${HOME:-}/.claude.json
[ -z "${CLAUDE_CONFIG_DIR:-}" ] || user_file=$CLAUDE_CONFIG_DIR/.claude.json
slot
if [ ! -e "$user_file" ]; then
  : >"$slot"
  part 'user tool servers'
elif [ "$have_jq" = 1 ] && jq -S -c --arg a "$cwd" --arg b "$main_root" '
    def p: {mcpServers, enabledMcpServers, disabledMcpServers, enabledMcpjsonServers, disabledMcpjsonServers,
      enableAllProjectMcpServers, allowedTools};
    {mcpServers, here: (.projects[$a]? // {} | p), main: (.projects[$b]? // {} | p)}' \
  "$user_file" >"$slot" 2>/dev/null; then
  part 'user tool servers'
else
  part_unread 'user tool servers'
fi

# --- skills and commands of the user and the project ------------------------

part_approvals 'user skills and commands' '' "$claude_dir/skills" "$claude_dir/commands"
part_approvals 'project skills and commands' '' "$cwd/.claude/skills" "$cwd/.claude/commands"

# --- other plugins ----------------------------------------------------------

# plugin_part <name> <dir>: a plugin that runs anything counts whole.
plugin_part() {
  if [ ! -d "$2" ]; then
    slot
    printf 'absent\n' >"$slot"
    part "$1"
    return
  fi
  pp_whole=0
  for pp_p in hooks .mcp.json bin monitors; do
    [ ! -e "$2/$pp_p" ] || pp_whole=1
  done
  pp_m=$2/.claude-plugin/plugin.json
  [ ! -f "$pp_m" ] || ! grep -Eq '"(hooks|mcpServers|commands|skills|monitors)"' "$pp_m" || pp_whole=1
  case $1 in 'plugin planwright@'*) pp_whole=0 ;; esac
  if [ "$pp_whole" = 1 ]; then
    if tree "$2" plugin; then part "$1"; else part_unread "$1"; fi
  else
    part_approvals "$1" "$2" "$2/skills" "$2/commands" "$2/agents"
  fi
}

plugins=${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$claude_dir/plugins}
installed=$plugins/installed_plugins.json
if [ -e "$installed" ]; then
  if [ "$have_jq" = 1 ] && jq -r '.plugins | to_entries[] | .key as $k | .value[]? | [$k, .installPath] | @tsv' \
    "$installed" >"$work/installed" 2>/dev/null; then
    # Off only where a settings file says so and none says on, since which
    # file wins is the harness's to decide.
    enabled=$NL$(cat "$work/enabled")$NL
    sort -u "$work/installed" >"$work/plugins"
    while IFS="$TAB" read -r name path; do
      case $enabled in
        *"$NL$name${TAB}true$NL"*) ;;
        *"$NL$name${TAB}false$NL"*) continue ;;
      esac
      plugin_part "plugin $name" "$path"
    done <"$work/plugins"
  else
    part_unread 'installed plugins'
  fi
fi
{
  [ ! -d "$plugins/synced" ] || find "$plugins/synced" -mindepth 1 -maxdepth 1 -type d -print
  printf '%s\n' "${CLAUDE_CODE_PLUGIN_DIRS:-}" | tr ':' '\n'
} | sort -u >"$work/more-plugins"
while IFS= read -r path; do
  [ -z "$path" ] || plugin_part "plugin in ${path##*/}" "$path"
done <"$work/more-plugins"

# --- planwright's own permission scripts ------------------------------------

if [ -d "$root/hooks" ] && tree "$root/hooks"; then
  part 'planwright hook registry'
else
  part_unread 'planwright hook registry'
fi
# Every script a permission hook starts, and every script one of those names
# outside a comment: more than run, never fewer.
set +f
cat "$root"/hooks/hooks.json "$root"/config/*-settings.json 2>/dev/null >"$work/registry"
if [ "$have_jq" = 1 ] && jq -r '(.hooks.PreToolUse[]?, .hooks.PermissionRequest[]?) | .hooks[]?.command // empty' \
  "$work/registry" 2>/dev/null | grep -o 'scripts/[A-Za-z0-9._-]*\.sh' | sort -u >"$work/seeds" && [ -s "$work/seeds" ]; then
  awk -v root="$root/scripts/" '
    FILENAME == ARGV[1] { sub(/^scripts\//, ""); todo[++n] = $0; seen[$0] = 1; next }
    FNR == 1 { f = FILENAME; sub(/^.*\//, "", f); have[f] = 1 }
    /^[ \t]*#/ { next }
    index($0, ".sh") { s = $0
      while (match(s, /[A-Za-z0-9_-]+\.sh/)) {
        names[f] = names[f] " " substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
      } }
    END {
      for (i = 1; i <= n; i++) {
        print root todo[i]
        m = split(names[todo[i]], w, " ")
        for (j = 1; j <= m; j++) if ((w[j] in have) && !(w[j] in seen)) { seen[w[j]] = 1; todo[++n] = w[j] }
      }
    }' "$work/seeds" "$root"/scripts/*.sh | sort >"$work/judges"
  printf '%s\n' "$root/libexec/planwright" "$root/core/release.sha256" >>"$work/judges"
  part_files 'planwright permission scripts' "$work/judges" "$root"
else
  part_unread 'planwright permission scripts'
fi
set -f

# --- the verbs --------------------------------------------------------------

parts_digest || die 'the launch record could not be worked out' "$([ "$verb" = write ] && echo 3 || echo 2)"

if [ "$verb" = check ]; then
  record_ok || die 'no usable launch record'
  awk -F '\t' '
    $1 != "part" { next }
    FILENAME == ARGV[1] { was[$2] = $3; next }
    { now[$2] = $3 }
    END {
      for (p in was) if (!(p in now) || was[p] != now[p] || was[p] == "unread") bad[p] = 1
      for (p in now) if (!(p in was)) bad[p] = 1
      for (p in bad) print p
    }' "$record" "$parts" | sort >"$work/differences"
  cat "$work/differences"
  [ ! -s "$work/differences" ] || exit 1
  exit 0
fi

[ ! -d "$record" ] || die 'cannot write the launch record: a folder is in its place' 3
tmp=$(mktemp "$state/.launch-record.XXXXXX") || die 'cannot write the launch record' 3
{
  printf 'format\t%s\n' "$FORMAT"
  printf 'field\tsandbox\t%s\n' "$sandbox"
  printf 'field\towner\t%s\n' "$owner"
  printf 'field\tmodel\t%s\n' "$model"
  printf 'field\teffort\t%s\n' "$effort"
  printf 'field\tplanwright\t%s\n' "$planwright"
  if [ -n "$args_file" ]; then cat -- "$args_file"; else encode_args "$@"; fi | sed 's/^/arg	/'
  sort "$parts"
  printf 'end\n'
} >"$tmp" || die 'cannot write the launch record' 3
{ [ "$(tail -n 1 "$tmp")" = end ] && mv -f -- "$tmp" "$record"; } \
  || die 'cannot write the launch record' 3
tmp=''
