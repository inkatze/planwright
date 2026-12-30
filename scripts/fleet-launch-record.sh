#!/bin/sh
# fleet-launch-record.sh — what a stream-json session was launched with, kept
# so that `fleet-streamjson.sh relaunch --as-launched` can compare it with what
# a resume would find, or refuse. The verbs are in usage() below; docs/fleet.md
# lists what is compared, and nothing else is.
#
# A part that cannot be read is recorded as such and never compares equal.
# Exit: 0 written, or no difference; 1 `check` found differences; 2 usage, or
# no usable record or key; 3 the record could not be written, or the host lacks
# what a verb needs. `ready` is 0 or one of the last two. `write` and `check`
# run no longer than PLANWRIGHT_LAUNCH_RECORD_SECONDS (default 120): past it
# `write` is 3 and `check` 2. No limit covers `ready`.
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
  fleet-launch-record.sh ready <state-dir>
      succeed when `write` could be started there: with a digest tool, a key,
      which it makes where there is none, a usable time limit, room for its
      scratch in the fleet home and a place for the record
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
    ea_o=$(printf '%s' "$ea_a" | od -An -v -to1 | tr -d ' \n' | sed 's/[0-7][0-7][0-7]/\\0&/g')
    [ "${#ea_o}" = $((${#ea_a} * 5)) ] && printf '%s\n' "$ea_o" || return 1
  done
}
if [ "${1:-}" = encode ]; then
  shift
  encode_args "$@" || exit 3
  exit 0
fi
[ $# -ge 2 ] || usage
verb=$1
state=$2
shift 2
case $verb in
  write | check | ready)
    limit=${PLANWRIGHT_LAUNCH_RECORD_SECONDS:-120}
    case $limit in '' | 0* | *[!0-9]* | ???????*) die 'PLANWRIGHT_LAUNCH_RECORD_SECONDS must be a whole number of seconds, of six digits at most' ;; esac
    [ "$verb" = ready ] || {
      rc=0
      /bin/sh "$script_dir/bounded-run.sh" -k 2 "$limit" /bin/sh "$script_dir/$me" "_$verb" "$state" "$@" </dev/null || rc=$?
      [ "$rc" != 124 ] || die "the launch record was not worked out within ${limit}s" "$([ "$verb" = write ] && echo 3 || echo 2)"
      exit "$rc"
    }
    ;;
  _write | _check) verb=${verb#_} ;;
  field | args) ;;
  *) usage ;;
esac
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
    awk -F '\t' '$1 == "arg" { print $2 }' "$record" || exit 2
    exit 0
    ;;
esac

# In the way of the record is anything but a record of this script, which it
# replaces whatever its format.
in_the_way() {
  [ -e "$record" ] || [ -L "$record" ] || return 1
  was=''
  { [ -f "$record" ] && [ ! -L "$record" ] && IFS= read -r was <"$record"; } || was=''
  case $was in "format$TAB"*) return 1 ;; esac
}
# What a failure exits with that is no verdict on the record.
bad=3
[ "$verb" != check ] || bad=2

if [ "$verb" = ready ]; then
  [ $# -eq 0 ] || usage
  # It asks about no launch: these say nothing.
  set -- --cwd "$state" --settings "$record" --policy - --root / --sandbox off
fi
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
# from <folder> <path>: the path, in $path, whole.
from() {
  case $2 in /*) path=$2 ;; *) path=$1/$2 ;; esac
}
here=$(pwd -P) || die 'the current directory is gone'
from "$here" "$settings" && settings=$path
from "$here" "$root" && root=$path
from "$here" "$state" && state=$path && record=$state/launch-record
[ "$policy" = - ] || { from "$here" "$policy" && policy=$path; }
[ -z "$args_file" ] || { from "$here" "$args_file" && args_file=$path; }
[ -z "$sandbox_settings" ] || { from "$here" "$sandbox_settings" && sandbox_settings=$path; }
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

# Every digest is keyed, with a random owner-only key the first `write` or
# `ready` makes: an address can hold a credential and a path a name, and a plain
# digest of either could be guessed offline. Only the digests hide what they
# stand for: the owner, the model, the effort, the arguments after `--`, a path
# among them included, and the names of the parts, which can hold a plugin's, a
# skill's or a folder's, are kept as given in the session's own owner-only state
# directory.
home=$(/bin/sh "$script_dir/fleet-state.sh" root </dev/null) || die 'cannot resolve the fleet home' 3
from "$here" "$home" && home=$path
# What a variable says without a whole path is taken from where the session
# starts, whoever asks.
cd -- "$cwd" || die 'the launch directory is gone'
key=$home/launch-record.key
if [ ! -e "$key" ] && [ ! -L "$key" ]; then
  [ "$verb" != check ] || die 'the key the record was made with is gone'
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
# From here on the key is this script's alone. The marks keep an option a caller
# turned on a difference: bash takes it out of SHELLOPTS, which is compared.
case $- in *x*) export BASH_PLANWRIGHT_TRACED=1 ;; esac
case $- in *a*) export BASH_PLANWRIGHT_ALLEXPORT=1 ;; esac
set +x +a
unset key_hex
key_hex=''
[ -f "$key" ] && [ ! -L "$key" ] && [ "$(wc -c <"$key" | tr -d ' ')" = 64 ] \
  && [ "$(find "$key" -prune -user "$(id -u)" ! -perm -g=r ! -perm -g=w ! -perm -o=r ! -perm -o=w -print)" = "$key" ] \
  && { IFS= read -r key_hex <"$key" || [ "${#key_hex}" = 64 ]; }
case ${#key_hex}:$key_hex in
  64:*[!0-9a-f]*) key_hex='' ;;
  64:*) ;;
  *) key_hex='' ;;
esac
[ -n "$key_hex" ] || die 'the record key is not an owner-only file of this script' "$bad"

# In the fleet home, which is the owner's own: the parts are worked out in
# clear. A run that was killed outright leaves its folder to a later one.
find "$home" -maxdepth 1 -type d -name '.launch-record.??????' -mmin +60 -exec rm -rf -- {} + 2>/dev/null
work=$(mktemp -d "$home/.launch-record.XXXXXX") || die 'no scratch directory' 3
tmp=''
trap 'rm -rf -- "$work"; [ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
parts=$work/parts
{ : >"$parts" && mkdir -- "$work/in" "$work/out"; } || die 'no scratch directory' 3 # not-a-lock: a fresh private folder
if [ "$verb" = ready ]; then
  ! in_the_way || die 'something else is in the place of the launch record' 3
  { printf 'ready\n' >"$parts" && sha "$parts" >"$work/out/ready" && [ -s "$work/out/ready" ] \
    && tmp=$(mktemp "$state/.launch-record.XXXXXX") && cat -- "$work/out/ready" >"$tmp" && [ -s "$tmp" ]; } 2>/dev/null \
    || die 'the launch record cannot be written' 3
  exit 0
fi

# The arguments after `--`, encoded: the record's own when it is checked.
if [ "$verb" = check ]; then
  record_ok || die 'no usable launch record'
  awk -F '\t' '$1 == "arg" { print $2 }' "$record" >"$work/args" || die 'no usable launch record'
elif [ -n "$args_file" ]; then
  cat -- "$args_file" >"$work/args" || die 'cannot read the launch arguments' 3
else
  encode_args "$@" >"$work/args" || die 'cannot keep the launch arguments' 3
fi

# Set where something this script writes in its scratch folder was not written.
lost=0
# slot: name the next part's own content file in $slot. Called, as part is, in
# this shell only, never in a pipeline's: the number would be lost.
slot_n=100000
slot() {
  slot_n=$((slot_n + 1))
  slot=$work/in/$slot_n
}
# part <name> [<file>]: the part's content is <file>, else the current slot.
part() {
  printf '%s\t%s\n' "${2:-$slot}" "$1" >>"$work/names" || lost=1
}
part_unread() {
  printf 'part\t%s\tunread\n' "$1" >>"$parts" || lost=1
}

# absent <path>: there is nothing at it, which can be told only where the
# nearest folder above it that is there can be entered. A link that leads to
# nothing is judged by what it names.
absent() {
  ab_p=$1 ab_n=0
  [ ! -e "$ab_p" ] || return 1
  while [ "$ab_n" -lt 200 ]; do
    ab_n=$((ab_n + 1))
    if [ -L "$ab_p" ]; then
      ab_t=$(readlink "$ab_p") && [ -n "$ab_t" ] || return 1
      case $ab_t in /*) ab_p=$ab_t ;; *) ab_p=${ab_p%/*}/$ab_t ;; esac
      continue
    fi
    case $ab_p in */*) ab_p=${ab_p%/*} ;; *) ab_p=. ;; esac
    ab_p=${ab_p:-/}
    if [ -e "$ab_p" ]; then
      [ ! -d "$ab_p" ] || [ -x "$ab_p" ]
      return
    fi
  done
  return 1
}

# plain <file>: it holds no control character but the NUL that ends each name.
# Every name listed below passes here before it goes on a line of its own:
# one with a line end would read as two that are not there.
plain() {
  tr -dc '\001-\037\177' <"$1" >"$work/control" && [ ! -s "$work/control" ]
}

# list_new, then list_add <dir> <find expression>... for each folder, then
# list_end <out>: what find finds in those that are there, sorted, one name to
# a line. list_end fails when a folder could not be read or a name is not plain.
list_new() {
  li_ok=1
  : >"$work/found" || li_ok=0
}
list_add() {
  if [ ! -d "$1" ]; then
    [ -e "$1" ] || absent "$1" || li_ok=0
    return
  fi
  { find -L "$@" -print0 >>"$work/found" 2>"$work/find-err" && [ ! -s "$work/find-err" ]; } || li_ok=0
}
list_end() {
  : >"$1" || return 1
  [ "$li_ok" = 1 ] || return 1
  [ -s "$work/found" ] || return 0
  plain "$work/found" \
    && tr '\000' '\n' <"$work/found" >"$work/lines" && sort -u "$work/lines" >"$1"
}

# parts_digest: the keyed digest of every part taken. All contents are hashed
# in one pass, then each hash behind the key in a second; the key is read and
# written by this shell alone, never an argument other processes could read.
parts_digest() {
  [ "$lost" = 0 ] || return 1
  pd_n=100000
  while IFS="$TAB" read -r pd_f _; do
    printf '%s\0' "$pd_f" || return 1
  done <"$work/names" >"$work/list"
  xargs -0 sh -c "$sha_all" sh <"$work/list" >"$work/inner" || return 1
  while read -r pd_h pd_f; do
    pd_n=$((pd_n + 1))
    printf '%s%s' "$key_hex" "${pd_h#\\}" >"$work/out/$pd_n" || return 1
  done <"$work/inner"
  (cd -- "$work/out" && set +f && sha -- *) >"$work/outer" || return 1
  awk -v t="$TAB" '
    FILENAME == ARGV[1] { d[FNR] = $1; n = FNR; next }
    { print "part" t substr($0, index($0, t) + 1) t d[FNR]; m = FNR }
    END { exit n != m }' "$work/outer" "$work/names" >>"$parts"
}

# part_files <name> <list> [<base> [<text>]]: record the path and content of
# each listed file and whether it can be run, one under <base> by its path from there: the same content
# installed at another path is the same. The file <text> goes before them.
part_files() {
  pf_ok=1
  slot
  if [ -n "${4:-}" ]; then cat -- "$4"; fi >"$slot" || pf_ok=0
  : >"$work/present" && : >"$work/labels" || pf_ok=0
  while IFS= read -r pf_f; do
    [ -n "$pf_f" ] || continue
    pf_l=$pf_f
    [ -z "${3:-}" ] || case $pf_f in "$3"/*) pf_l=./${pf_f#"$3"/} ;; esac
    if absent "$pf_f"; then
      printf 'absent %s\n' "$pf_l" >>"$slot" || pf_ok=0
    elif [ -f "$pf_f" ] && [ -r "$pf_f" ]; then
      [ ! -x "$pf_f" ] || pf_l="$pf_l (can be run)"
      printf '%s\0' "$pf_f" >>"$work/present" && printf '%s\n' "$pf_l" >>"$work/labels" || pf_ok=0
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

# tree <dir> [plugin]: the digest and name of every file under it, and which of
# them can be run, in a new slot. Left out are a `.git` at any depth and, at a
# plugin's root, the marks Claude Code sets on a plugin in use and on one to be
# removed, which say nothing about what it does. It fails for a name or a link
# target that is not plain, and for a link that leaves the tree on its way or
# leads into what is left out: nothing here would hold the content behind it.
tree() {
  slot
  (
    cd -- "$1" 2>/dev/null || exit 1
    set -- "${2:-}" . -name .git -prune
    [ "$1" != plugin ] || set -- "$@" -o -path ./.in_use -prune -o -path ./.orphaned_at -prune
    shift
    find "$@" -o -print0 >"$work/tree-names" && plain "$work/tree-names" || exit 1
    # shellcheck disable=SC2016 # expanded by the shell find starts
    find "$@" -o -type l -exec sh -c '
      top=$(pwd -P)
      end=$(printf "\n.")
      for l; do
        # The full stop keeps a line end the target itself ends with.
        t=$(readlink "$l" && printf .)
        t=${t%"$end"}
        case $t in "" | *[[:cntrl:]]*) printf "not plain\n" >&2 ;; esac
        printf "%s -> %s\n" "$l" "$t"
        [ -e "$l" ] || continue
        # One name of the path at a time, a link giving way to what it says.
        d=$top rest=$l
        while [ -n "$rest" ]; do
          c=${rest%%/*}
          case $rest in */*) rest=${rest#*/} ;; *) rest="" ;; esac
          case $c in
            "" | .) continue ;;
            ..) d=${d%/*} ;;
            *)
              if [ -L "$d/$c" ]; then
                t=$(readlink "$d/$c") || printf "not read\n" >&2
                case $t in
                  "$top" | "$top"/*) d=$top t=${t#"$top"} ;;
                  /*) d="" ;;
                esac
                rest=$t/$rest
              else
                d=$d/$c
              fi
              ;;
          esac
          # What the walk leaves out is as unseen as what lies outside. In either
          # case: a disk can take one for the other.
          case $d/ in
            "$top"/*) case ${d#"$top"}/ in */.[Gg][Ii][Tt]/* | /.[Ii][Nn]_[Uu][Ss][Ee]/* | /.[Oo][Rr][Pp][Hh][Aa][Nn][Ee][Dd]_[Aa][Tt]/*) printf "left out\n" >&2 ;; esac ;;
            *) printf "outside\n" >&2 ;;
          esac
        done
      done' sh {} + >"$work/tree-links" || exit 1
    find "$@" -o -type f -perm -u=x -print >"$work/tree-run" || exit 1
    find "$@" -o -type f -exec sh -c "$sha_all" sh {} + >"$work/tree-files" || exit 1
    printf 'links\n' && sort "$work/tree-links" && printf 'can be run\n' && sort "$work/tree-run" \
      && printf 'files\n' && sort -k 2 "$work/tree-files"
  ) >"$slot" 2>"$work/tree-err" && [ ! -s "$work/tree-err" ]
}

# md_files <out> <dir>...: every Markdown file under the folders.
md_files() {
  mf_out=$1
  shift
  list_new
  for mf_d in "$@"; do list_add "$mf_d" -name '*.md' -type f; done
  list_end "$mf_out"
}

# approvals <base> <dir>...: the frontmatter of each skill, command and agent
# file under the folders, whole, since a key in it can be written in more ways
# than one, with the file's name, from <base> on where it lies under it.
approvals() {
  ap_base=$1
  shift
  md_files "$work/md-lines" "$@" && tr '\n' '\000' <"$work/md-lines" >"$work/md" || return 1
  [ -s "$work/md" ] || return 0
  # Past the frontmatter a file is only skipped, and one awk cannot open ends
  # the read, which fails the part.
  # shellcheck disable=SC2016 # awk's fields, not the shell's
  AP_BASE=$ap_base xargs -0 awk '
    BEGIN { b = ENVIRON["AP_BASE"] "/" }
    FNR == 1 {
      on = ($0 ~ /^(\357\273\277)?---/); f = FILENAME
      if (length(b) > 1 && index(f, b) == 1) f = "./" substr(f, length(b) + 1)
      if (on) print f "\n " $0
      next
    }
    !on { nextfile }
    { print " " $0 }
    /^---[ \t\r]*$/ { on = 0 }' <"$work/md" 2>/dev/null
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
  : >"$slot" || lost=1
  part 'permission policy'
elif [ -f "$policy" ] && [ -r "$policy" ]; then
  part 'permission policy' "$policy"
else
  part_unread 'permission policy'
fi
slot
printf '%s\n' "$sandbox" >"$slot" || lost=1
if [ -z "$sandbox_settings" ] || cat -- "$sandbox_settings" >>"$slot"; then part sandbox; else part_unread sandbox; fi

# --- where the session's own files and model are ----------------------------

from "$cwd" "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}" && claude_dir=$path
claude_real=$(cd -P -- "$claude_dir" 2>/dev/null && pwd -P) || claude_real=$claude_dir
slot
printf '%s\n' "$claude_real" >"$slot" || lost=1
part 'Claude configuration folder'

# env_part <name> <pattern>: each exported variable whose whole name matches,
# with its value, one to a line. Read by awk, which sees a name no shell
# variable can have, as an exported function has one; no value is an argument.
env_part() {
  slot
  # shellcheck disable=SC2016 # awk's own
  if awk -v names="^($2)\$" 'BEGIN {
      for (n in ENVIRON) if (n ~ names) {
        l = n "=" ENVIRON[n]; gsub(/%/, "%25", l); gsub(/\n/, "%0A", l); print l
      } }' </dev/null >"$work/env" && sort "$work/env" >"$slot"; then
    part "$1"
  else
    part_unread "$1"
  fi
}
env_part 'model address or provider' "ANTHROPIC_BASE_URL|ANTHROPIC_BEDROCK_BASE_URL|\
ANTHROPIC_BEDROCK_MANTLE_BASE_URL|ANTHROPIC_AWS_BASE_URL|ANTHROPIC_VERTEX_BASE_URL|\
ANTHROPIC_VERTEX_PROJECT_ID|ANTHROPIC_GOOGLE_CLOUD_BASE_URL|ANTHROPIC_GOOGLE_CLOUD_LOCATION|\
ANTHROPIC_GOOGLE_CLOUD_PROJECT|ANTHROPIC_FOUNDRY_BASE_URL|ANTHROPIC_FOUNDRY_RESOURCE|\
ANTHROPIC_BEDROCK_REGION_PREFIX|CLAUDE_CODE_USE_BEDROCK|CLAUDE_CODE_USE_VERTEX|\
CLAUDE_CODE_USE_FOUNDRY|CLAUDE_CODE_USE_MANTLE|CLAUDE_CODE_USE_ANTHROPIC_AWS|\
CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD|CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST|\
ANTHROPIC_CUSTOM_HEADERS|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY|http_proxy|https_proxy|\
all_proxy|no_proxy|AWS_REGION|AWS_DEFAULT_REGION|CLOUD_ML_REGION|VERTEX_REGION_CLAUDE_[A-Z0-9_]*"
env_part 'model environment' "ANTHROPIC_MODEL|ANTHROPIC_SMALL_FAST_MODEL|ANTHROPIC_DEFAULT_OPUS_MODEL|\
ANTHROPIC_DEFAULT_SONNET_MODEL|ANTHROPIC_DEFAULT_HAIKU_MODEL|ANTHROPIC_DEFAULT_FABLE_MODEL|\
CLAUDE_CODE_SUBAGENT_MODEL|CLAUDE_CODE_EFFORT_LEVEL"

# CLAUDE_JOB_DIR is left out, since it names the caller's own job and so differs
# at every restart, and planwright's root and repository variables, since the
# launch sets or drops those itself. Of the shells, the interpreters and the
# loader these names count, exported functions included; PATH does not, which
# docs/fleet.md says.
env_part 'permission environment' "CLAUDE_CODE_RESTRICTED|CLAUDE_CODE_SAFE_MODE|CLAUDE_CODE_SIMPLE|\
ENABLE_CLAUDEAI_MCP_SERVERS|CLAUDE_CODE_SHELL|CLAUDE_CODE_SHELL_PREFIX|CLAUDE_ENV_FILE|\
CLAUDE_CODE_PROCESS_WRAPPER|CLAUDE_CODE_SUBPROCESS_ENV_SCRUB|CLAUDE_CODE_SCRIPT_CAPS|\
CLAUDE_CODE_MCP_ALLOWLIST_ENV|CLAUDE_CODE_PLUGIN_CACHE_DIR|CLAUDE_CODE_PLUGIN_DIRS|\
CLAUDE_CODE_PLUGIN_SEED_DIR|CLAUDE_CODE_SYNC_SKILLS|CLAUDE_CODE_EVEN_MORE_DANGEROUSLY_SKIP_PERMISSIONS|\
CLAUDE_CODE_DISABLE_DANGEROUS_RM_TIMEOUT|CLAUDE_CODE_DISABLE_INLINE_SHELL_RM_PROMPT|\
CLAUDE_CODE_DISABLE_SUBSTITUTION_RM_PROMPT|CLAUDE_CODE_DISABLE_MOUNTED_DRIVE_RM_PROMPT|\
CLAUDE_CODE_STRICT_INLINE_SHELL_RM_PROMPT|CLAUDE_CODE_AUTO_MODE_SERVER|CLAUDE_CODE_AUTO_MODE_MODEL|\
CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD|CLAUDE_CODE_DISABLE_POLICY_SKILLS|\
CLAUDE_CODE_PERFORCE_MODE|CLAUDE_CODE_USE_POWERSHELL_TOOL|\
PLANWRIGHT_ADOPTER_OVERLAY|PLANWRIGHT_LOCAL_CONFIG|PLANWRIGHT_CONFIG_DEFAULTS|PLANWRIGHT_CONFIG_STRICT_OVERLAYS|\
BASH.*|__BASH_FUNC.*|ENV|SHELLOPTS|POSIXLY_CORRECT|ZDOTDIR|PYTHON.*|PERL.*|RUBY.*|GEM_.*|NODE_.*|LD_.*|DYLD_.*"

# --- what the launch arguments name -----------------------------------------

# arg_path <kind> <value>: take what a launch argument names, by the kind of
# its option: `file`, `json` (a file, or JSON itself), `dir`, `plugin`, `text`,
# or `unknown`.
af_open=0 af_n=0
: >"$work/arg-files" && : >"$work/added" || lost=1
arg_path() {
  ap_v=$2
  case $1:$ap_v in
    text:* | *:) return ;;
    json:[[:space:]]*'{'* | json:'{'* | json:'['*)
      [ -e "$cwd/$ap_v" ] || return 0
      ;;
  esac
  case $ap_v in
    *[[:cntrl:]]*)
      af_open=1
      return
      ;;
    /*) ;;
    *) ap_v=$cwd/$ap_v ;;
  esac
  case $1 in
    unknown)
      case $2 in */*) af_open=1 ;; *) [ ! -e "$ap_v" ] || af_open=1 ;; esac
      ;;
    dir | plugin)
      af_n=$((af_n + 1))
      if [ ! -e "$ap_v" ] && ! absent "$ap_v"; then
        part_unread "folder a launch argument names $af_n"
      elif [ ! -d "$ap_v" ] && { [ "$1" = dir ] || [ ! -e "$ap_v" ]; }; then
        slot
        printf 'absent\n' >"$slot" || lost=1
        part "folder a launch argument names $af_n"
      elif [ "$1" = dir ]; then
        printf '%s\n' "$ap_v" >>"$work/added" || lost=1
        # A skill folder with a plugin manifest may load as a plugin.
        list_new
        list_add "$ap_v/.claude/skills" -name plugin.json -path '*/.claude-plugin/*'
        { list_end "$work/manifests" && [ ! -s "$work/manifests" ]; } || af_open=1
        part_approvals "folder a launch argument names $af_n" '' \
          "$ap_v/.claude/skills" "$ap_v/.claude/commands" "$ap_v/.claude/agents"
      elif [ ! -d "$ap_v" ]; then
        printf '%s\n' "$ap_v" >>"$work/arg-files" || lost=1
      elif tree "$ap_v" plugin; then
        part "folder a launch argument names $af_n"
      else
        part_unread "folder a launch argument names $af_n"
      fi
      ;;
    *) printf '%s\n' "$ap_v" >>"$work/arg-files" || lost=1 ;;
  esac
}
# option_kind <option>: its values' kind in $kind, with $many set where it
# takes several. One not listed is `unknown`: a path after it is open.
option_kind() {
  many=0
  case $1 in
    --mcp-config) kind='json' many=1 ;;
    --agents) kind='json' ;;
    --add-dir) kind='dir' many=1 ;;
    --plugin-dir) kind='plugin' many=1 ;;
    --append-system-prompt-file | --system-prompt-file | --append-subagent-system-prompt-file) kind='file' ;;
    --plugin-url | --settings) kind='open' ;;
    --allowedTools | --allowed-tools | --disallowedTools | --disallowed-tools | --tools | --betas | --channels)
      kind='text' many=1
      ;;
    --model | --effort | --append-system-prompt | --system-prompt | --append-subagent-system-prompt | \
      --permission-mode | --fallback-model | --max-turns | --max-budget-usd | --session-id | --name | -n | \
      --agent | --advisor | --setting-sources | --input-format | --output-format | --json-schema | \
      --permission-prompt-tool | --permission-prompts | --autocompact | --system-prompt-snapshot | \
      --teammate-mode | --debug-file)
      kind='text'
      ;;
    -p | --print | --verbose | --include-partial-messages | --include-hook-events | --replay-user-messages | \
      --strict-mcp-config | --no-chrome | --chrome | --disable-slash-commands | --no-session-persistence)
      kind='none'
      ;;
    *) kind='unknown' many=1 ;;
  esac
  [ "$kind" != open ] || af_open=1
}
kind=none many=0
while IFS= read -r v; do
  # The full stop keeps a line end the value itself ends with.
  v=$(printf '%b.' "$v")
  v=${v%.}
  if [ "$kind" != none ] && [ "$many" = 0 ]; then
    arg_path "$kind" "$v"
    kind=none
    continue
  fi
  case $v in
    --*=*)
      option_kind "${v%%=*}"
      arg_path "$kind" "${v#*=}"
      kind=none
      ;;
    -*) option_kind "$v" ;;
    *) [ "$kind" = none ] || arg_path "$kind" "$v" ;;
  esac
done <"$work/args"
if [ "$af_open" = 1 ]; then
  part_unread 'files the launch arguments name'
else
  part_files 'files the launch arguments name' "$work/arg-files"
fi

# --- the Claude settings files ----------------------------------------------

main_root=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" rev-parse --path-format=absolute --git-common-dir --show-toplevel 2>/dev/null) || {
  main_root=''
  # Outside of a repository there is no `.git` above the folder either.
  d=$cwd
  while :; do
    absent "${d%/}/.git" || {
      part_unread 'repository of the launch folder'
      break
    }
    [ -n "${d%/}" ] || break
    d=${d%/*}
  done
}
top=${main_root#*"$NL"}
main_root=${main_root%%"$NL"*}
# Each of these goes into the lists of names below.
case $cwd$root$main_root$top${HOME:-}$claude_dir${CLAUDE_CODE_PLUGIN_CACHE_DIR:-}${PLANWRIGHT_MANAGED_SETTINGS_DIR:-} in
  *[[:cntrl:]]*) part_unread 'folders of the launch' ;;
esac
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
hooks_open=0
: >"$work/commands" && : >"$work/enabled" || lost=1
# one_object <file>: it holds one JSON object and nothing after it.
one_object() {
  jq -e -s 'length == 1 and (.[0] | type) == "object"' "$1" >/dev/null 2>&1
}

# Each hook command on a line, its words split by \037 where the file gives
# them apart (`x`), as one shell line where it does not (`s`), and `?` for one
# that is no text on one line; and each plugin switch, whose name has to be one
# too, or the hooks it switches are as open as that. A variable that every hook
# starts under or is found with is as open when a settings file sets it.
# shellcheck disable=SC2016 # jq's own variables
names_jq='((.hooks? // {}) | .. | objects | select(has("command")) | .args as $a
    | [.command] + (if $a == null then [] elif ($a | type) == "array" then $a else [null] end)
    | if all(.[]; type == "string" and (test("[[:cntrl:]]") | not))
      then "commands\t" + (if $a == null then "s" else "x" end) + "\u001f" + join("\u001f")
      else "commands\t?" end),
  ((.enabledPlugins? // {}) | to_entries[] | if .key | test("[[:cntrl:]]") then "commands\t?"
    else "enabled\t\(.key)\t\(.value != false)" end),
  ((.env? // {}) | keys[] | select(. as $k | ["CLAUDE_ENV_FILE", "CLAUDE_CODE_SHELL", "BASH_ENV",
    "CLAUDE_CODE_SHELL_PREFIX", "CLAUDE_CODE_PROCESS_WRAPPER", "NODE_OPTIONS", "HOME",
    "CLAUDE_PLUGIN_ROOT", "CLAUDE_PROJECT_DIR", "CLAUDE_CODE_PLUGIN_DIRS",
    "CLAUDE_CODE_PLUGIN_CACHE_DIR", "CLAUDE_CONFIG_DIR"] | index($k)) | "commands\t?")'

# by_group [<group>=<slot number> ...]: append each line of the scratch file
# `groups` to its group's own file. A group this does not know is a failure and
# never a file name: the lines come out of a settings file.
by_group() {
  # shellcheck disable=SC2016 # awk's own
  BG_WORK=$work/ BG_TO=${1:-} awk '
    BEGIN {
      at["commands"] = "commands"; at["enabled"] = "enabled"
      n = split(ENVIRON["BG_TO"], p, " ")
      for (i = 1; i <= n; i++) { split(p[i], q, "="); at[q[1]] = "in/" q[2] }
    }
    { i = index($0, "\t"); g = substr($0, 1, i - 1); if (!(g in at)) exit 1 }
    { print substr($0, i + 1) >>(ENVIRON["BG_WORK"] at[g]) }' "$work/groups"
}

# settings_names <file>...: the same two lists out of files compared elsewhere.
settings_names() {
  for sn_f in "$@"; do
    [ -e "$sn_f" ] || {
      absent "$sn_f" || hooks_open=1
      continue
    }
    sn_from=$sn_f
    case $sn_f in
      *.plist)
        sn_from=$work/plist
        plutil -convert json -o "$sn_from" -- "$sn_f" >/dev/null 2>&1 || : >"$sn_from"
        ;;
    esac
    if [ "$have_jq" = 1 ] && one_object "$sn_from" \
      && jq -r "$names_jq" "$sn_from" >"$work/groups" 2>/dev/null; then
      by_group || hooks_open=1
    else
      hooks_open=1
    fi
  done
}

# settings_part <name> <file>...: the files' content by group of keys, their
# hook commands and their plugin switches kept for the parts below.
settings_part() {
  sp_name=$1
  shift
  sp_to=''
  for sp_g in permissions hooks sandbox plugins other; do
    slot
    : >"$slot" || lost=1
    sp_to="$sp_to$sp_g=$slot_n "
  done
  sp_bad=0 sp_i=0
  for sp_f in "$@"; do
    sp_i=$((sp_i + 1))
    [ -e "$sp_f" ] || {
      absent "$sp_f" || sp_bad=1
      continue
    }
    if [ ! -f "$sp_f" ] || [ ! -r "$sp_f" ]; then
      sp_bad=1
      continue
    fi
    # An unparsable file, or any file without jq, counts byte for byte.
    if [ "$have_jq" = 0 ] || ! one_object "$sp_f"; then
      { printf 'file %s\n' "$sp_i" && cat -- "$sp_f"; } >>"$slot" || sp_bad=1
      hooks_open=1
      continue
    fi
    # One line per group: its name, a tab, the file's place among them, since
    # which of two files says something can matter, and its canonical content.
    jq -r --arg at "$sp_i" --argjson d "$display_keys" '
      def group($n; $keys): with_entries(select(.key as $k | $keys | index($k))) | select(. != {})
        | "\($n)\t\($at) \(tojson)";
      ["hooks", "disableAllHooks"] as $h | ["enabledPlugins", "extraKnownMarketplaces"] as $p
      | walk(if type == "object" then to_entries | sort_by(.key) | from_entries else . end)
      | group("permissions"; ["permissions"]), group("hooks"; $h), group("sandbox"; ["sandbox"]), group("plugins"; $p),
        group("other"; keys - $d - $h - $p - ["permissions", "sandbox"]),
        '"$names_jq" \
      "$sp_f" >"$work/groups" 2>/dev/null \
      && by_group "$sp_to" \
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
# An added folder's settings can switch a plugin on.
n=0
while IFS= read -r d; do
  n=$((n + 1))
  settings_part "settings of an added folder $n" "$d/.claude/settings.json" "$d/.claude/settings.local.json"
done <"$work/added"
# PLANWRIGHT_MANAGED_SETTINGS_DIR adds a folder and never replaces one.
from "$cwd" "${PLANWRIGHT_MANAGED_SETTINGS_DIR:-/etc/claude-code}" && managed_dir=$path
set -- /etc/claude-code '/Library/Application Support/ClaudeCode' ${PLANWRIGHT_MANAGED_SETTINGS_DIR:+"$managed_dir"}
list_new
for d in "$@"; do list_add "$d/managed-settings.d" -name '*.json'; done
list_end "$work/managed-more" || li_ok=0
user=$(id -un) || li_ok=0
{
  printf '%s\n' "$claude_dir/remote-settings.json" \
    '/Library/Managed Preferences/com.anthropic.claudecode.plist' \
    "/Library/Managed Preferences/$user/com.anthropic.claudecode.plist" \
    && for d in "$@"; do
      printf '%s\n' "$d/managed-settings.json" "$d/managed-mcp.json" || li_ok=0
    done && cat "$work/managed-more"
} >"$work/managed" || li_ok=0
if [ "$li_ok" = 0 ]; then
  part_unread 'managed settings'
else
  part_files 'managed settings' "$work/managed"
fi
while IFS= read -r v; do
  settings_names "$v"
done <"$work/managed"
settings_names "$settings"

# The files the hooks name. The reader knows the few shapes hooks are written
# in: a script by its whole path, or an interpreter with one, their plain
# arguments, quotes, the three variables below, lists and groups of such
# commands, and `echo`, `true`, `exit` and `>&2` for the arm that says why. A
# path from where the session is then is not among them, since it moves with the
# session, nor is what an `echo` hands to another command. It prints `I` and an
# interpreter, `T` and its script, `S` and a program, `D` and one with arguments,
# `A` and an argument, `B` and one that holds more than a name, and `?` for
# anything else, which leaves the part open.
HK_HOME=${HOME:-} HK_PROJECT=$cwd HK_ROOT=$root awk '
  function put(v) { cur = cur v; has = 1 }
  function flush() { if (has) w[++n] = cur; cur = ""; has = 0 }
  function run(piped,   i, k, a, b, own) {
    flush()
    i = 1
    while (shell && i <= n && (w[i] == "{" || w[i] == "}")) i++
    if (i <= n && shell && w[i] ~ /^(echo|exit|true)$/) {
      if (piped) print "?"
    }
    # The end of a group whose output the next command reads.
    else if (i > n && n && piped) print "?"
    else if (i <= n) {
      b = w[i]; sub(/^.*\//, "", b)
      if (b ~ /^(sh|bash|dash|zsh|python[0-9.]*|node|ruby|perl)$/ && (b == w[i] || w[i] ~ /^\//)) {
        print "I " w[i++]
        print (i <= n && w[i] ~ /^\//) ? "T " w[i] : "?"
      }
      # Any other program of the system may run what its arguments name.
      else if (w[i] !~ /^\// || w[i] ~ /^\/(usr\/)?s?bin\//) print "?"
      else print (i < n ? "D " : "S ") w[i]
      # The guards of planwright take words there, not files or programs.
      a = ENVIRON["HK_ROOT"] "/scripts/"
      own = (index(w[i], a) == 1 && substr(w[i], length(a) + 1) ~ /^[^\/]+-guard\.sh$/)
      for (i++; i <= n; i++) {
        a = w[i]; k = index(a, "=")
        if (k && !own) print "B " a
        if (k) a = substr(a, k + 1)
        if (a != "" && (!own || index(a, "/"))) print "A " a
      }
    }
    n = 0
  }
  # name(s): the length of the variable at the start of s, 0 for another.
  function name(s,   v) {
    if (!match(s, /^\$(HOME|CLAUDE_PROJECT_DIR|CLAUDE_PLUGIN_ROOT)/) && !match(s, /^\$\{(HOME|CLAUDE_PROJECT_DIR|CLAUDE_PLUGIN_ROOT)\}/)) return 0
    v = substr(s, 1, RLENGTH)
    if (substr(s, 2, 1) != "{" && substr(s, RLENGTH + 1, 1) ~ /[A-Za-z0-9_]/) return 0
    val = ENVIRON[v ~ /HOME/ ? "HK_HOME" : v ~ /PROJECT/ ? "HK_PROJECT" : "HK_ROOT"]
    return length(v)
  }
  # line(s): 0 at the first thing this does not know.
  function line(s,   i, c, k, in_q) {
    in_q = ""
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (in_q != "" && c == in_q) in_q = ""
      else if (in_q == SQ) put(c)
      else if (c == "$") {
        if (!(k = name(substr(s, i))) || (in_q == "" && val !~ PLAIN)) return 0
        put(val); i += k - 1
      }
      else if (in_q != "") { if (c == "\\" || c == "`") return 0; put(c) }
      else if (c == SQ || c == "\"") { in_q = c; has = 1 }
      else if (c == " ") flush()
      else if (c == ";") run()
      else if (c == "|") { if (substr(s, i + 1, 1) == "|") { i++; run() } else run(1) }
      else if (substr(s, i, 2) == "&&") { i++; run() }
      else if (substr(s, i, 3) == ">&2" && !has && substr(s, i + 3) ~ /^ *([;|]|&&|$)/) i += 2
      else if (c ~ PLAIN || ((c == "{" || c == "}") && !has && substr(s, i + 1, 1) ~ /^[ ;]?$/)) put(c)
      else return 0
    }
    if (in_q != "") return 0
    run()
    return 1
  }
  BEGIN { FS = "\037"; SQ = "\047"; PLAIN = "^[A-Za-z0-9_./:=@%+,-]*$" }
  { n = 0; cur = ""; has = 0; shell = ($1 == "s") }
  shell { if (!line(substr($0, 3))) print "?"; next }
  $1 == "x" {
    for (i = 2; i <= NF; i++) {
      s = $i
      while ((k = index(s, "${CLAUDE_")) && (m = name(substr(s, k)))) { put(substr(s, 1, k - 1) val); s = substr(s, k + m) }
      if (index(s, "${")) print "?"
      put(s); flush()
    }
    run(); next
  }
  { print "?" }' "$work/commands" >"$work/words" 2>/dev/null || hooks_open=1
# on_path <word>: a program of that name lies in a folder of PATH. Asked of the
# shell, a word it knows itself would count as one.
on_path() {
  op_rest=${PATH:-}:
  while [ -n "$op_rest" ]; do
    op_f=${op_rest%%:*}
    op_f=${op_f:-.}/$1
    op_rest=${op_rest#*:}
    [ ! -f "$op_f" ] || [ ! -x "$op_f" ] || return 0
  done
  return 1
}
# real_dir <path>: the folder its file lies in, every link followed, in $d.
real_dir() {
  rd_f=$1
  rd_n=0
  while [ -L "$rd_f" ] && [ "$rd_n" -lt 40 ]; do
    rd_n=$((rd_n + 1))
    d=$(readlink "$rd_f") || {
      d=''
      return
    }
    case $d in /*) rd_f=$d ;; *) rd_f=${rd_f%/*}/$d ;; esac
  done
  d=$(cd -P -- "${rd_f%/*}/" 2>/dev/null && pwd -P) || d=''
}
: >"$work/hook-files" && : >"$work/hook-text" && sort -u "$work/words" >"$work/words-once" || hooks_open=1
while IFS= read -r w; do
  [ -n "$w" ] || continue
  k=${w%% *}
  w=${w#* }
  case $k:$w in
    \?:*)
      hooks_open=1
      continue
      ;;
    I:*)
      # One of the system counts by its path: its content follows the updates
      # of the host. It is one of the system by where its file lies at last, and
      # that place counts too where its own path is outside of the system.
      w=$(cd -- "$cwd" && command -v -- "$w") || w=''
      case $w in
        /*)
          real_dir "$w"
          case $d/ in
            /bin/* | /usr/bin/* | /sbin/* | /usr/sbin/*)
              case ${w%/*} in /bin | /usr/bin | /sbin | /usr/sbin) ;; *) w="$w -> $d/${rd_f##*/}" ;; esac
              printf 'interpreter %s\n' "$w" >>"$work/hook-text" || lost=1
              ;;
            *) printf '%s\n' "$w" >>"$work/hook-files" || lost=1 ;;
          esac
          ;;
        *) hooks_open=1 ;;
      esac
      ;;
    [AB]:/*)
      # The launch folder and the top of its repository are no files to hash:
      # planwright's own guards are given one of them. What is not there may be
      # a path with more to it.
      if [ -f "$w" ]; then
        printf '%s\n' "$w" >>"$work/hook-files" || lost=1
      else
        d=$(cd -P -- "$w" 2>/dev/null && pwd -P) || d=''
        case $d in '') hooks_open=1 ;; "$cwd" | "$top") ;; *) hooks_open=1 ;; esac
      fi
      ;;
    A:*/*) hooks_open=1 ;;
    [AB]:*) if [ -e "$cwd/$w" ] || on_path "$w"; then hooks_open=1; fi ;;
    *)
      # An interpreter can look for a missing script under another name, and a
      # program that is no script can be one that runs its arguments.
      if [ -f "$w" ]; then
        [ "$k" != D ] || [ "$(head -c 2 -- "$w" 2>/dev/null)" = '#!' ] || hooks_open=1
      elif [ "$k" = T ] || [ -e "$w" ]; then
        hooks_open=1
      fi
      printf '%s\n' "$w" >>"$work/hook-files" || lost=1
      ;;
  esac
done <"$work/words-once"
# bash expands what BASH_ENV holds before it takes it for a path.
for v in "${CLAUDE_ENV_FILE:-}" "${CLAUDE_CODE_SHELL:-}" "${BASH_ENV:-}"; do
  case $v in
    '') ;;
    *[\$\`\\]* | *[[:cntrl:]]*) hooks_open=1 ;;
    /*) printf '%s\n' "$v" >>"$work/hook-files" || lost=1 ;;
    *) hooks_open=1 ;;
  esac
done
# Clear are options without a value, and a number for one whose name says that
# it takes one; any other can name a file.
for v in ${NODE_OPTIONS:-}; do
  case $v in
    --require* | --import* | *loader* | *config*) hooks_open=1 ;;
    --*[!a-z0-9=_-]* | --*=*[!0-9]* | --*=) hooks_open=1 ;;
    --*max*=* | --*size*=* | --*limit*=* | --*timeout*=*) ;;
    --*=*) hooks_open=1 ;;
    --*) ;;
    *) hooks_open=1 ;;
  esac
done
# Either of these runs before every hook.
[ -z "${CLAUDE_CODE_SHELL_PREFIX:-}${CLAUDE_CODE_PROCESS_WRAPPER:-}" ] || hooks_open=1
if [ "$hooks_open" = 1 ]; then
  part_unread 'settings hook scripts'
else
  part_files 'settings hook scripts' "$work/hook-files" "$root" "$work/hook-text"
fi

# --- tool servers -----------------------------------------------------------

d=$cwd
: >"$work/mcp" || lost=1
while :; do
  printf '%s\n' "${d%/}/.mcp.json" >>"$work/mcp" || lost=1
  [ -n "$d" ] || break
  d=${d%/*}
done
part_files 'project tool servers' "$work/mcp"
user_file=${HOME:-}/.claude.json
[ -z "${CLAUDE_CONFIG_DIR:-}" ] || user_file=$claude_dir/.claude.json
# Claude Code makes the file and adds an entry for a folder it starts in: a file
# or an entry that sets nothing is the same as none.
if absent "$user_file" || { [ -f "$user_file" ] && [ -r "$user_file" ] && [ ! -s "$user_file" ]; }; then
  user_file=$work/no-user-file
  printf '{}\n' >"$user_file" || lost=1
fi
slot
if [ "$have_jq" = 1 ] && jq -S -c --arg a "$cwd" --arg b "$main_root" '
    def p: {mcpServers, enabledMcpServers, disabledMcpServers, enabledMcpjsonServers, disabledMcpjsonServers,
      enableAllProjectMcpServers, allowedTools}
      | with_entries(select(.value | . != null and . != false and . != {} and . != []));
    def up: split("/") as $d | range(1; ($d | length) + 1) | $d[:.] | join("/") | if . == "" then "/" else . end;
    (.projects? // {}) as $p
    | {mcpServers: (.mcpServers | if . == false or . == {} or . == [] then null else . end), here: ($p[$a] // {} | p), main: ($p[$b] // {} | p),
      trusted: ([$a, $b] | map(select(. != "") | up) | unique | map(select($p[.].hasTrustDialogAccepted? == true)))}' \
  "$user_file" >"$slot" 2>/dev/null; then
  part 'user tool servers'
else
  part_unread 'user tool servers'
fi

# --- skills, commands and agents of the user and the project ----------------

# part_agents <name> <dir>...: every Markdown file under them, whole.
part_agents() {
  pg_name=$1
  shift
  if md_files "$work/agents" "$@"; then part_files "$pg_name" "$work/agents"; else part_unread "$pg_name"; fi
}
# part_manifests <dir>...: a skill folder with a plugin manifest loads as one.
part_manifests() {
  list_new
  for pm_d in "$@"; do list_add "$pm_d" -mindepth 3 -maxdepth 3 -path '*/.claude-plugin/plugin.json'; done
  list_end "$work/manifests" || {
    part_unread 'skill folders with a manifest'
    return
  }
  while IFS= read -r pm_f; do
    pm_f=${pm_f%/.claude-plugin/plugin.json}
    if tree "$pm_f" plugin; then
      part "skill folder with a manifest: ${pm_f##*/}"
    else
      part_unread "skill folder with a manifest: ${pm_f##*/}"
    fi
  done <"$work/manifests"
}

part_approvals 'managed skills and commands' '' /etc/claude-code/.claude \
  '/Library/Application Support/ClaudeCode/.claude' "$managed_dir/.claude"
part_approvals 'user skills and commands' '' "$claude_dir/skills" "$claude_dir/commands"
part_agents 'user agents' "$claude_dir/agents"
# From the launch folder up to its repository's top, and the main checkout.
set --
d=$cwd
while :; do
  set -- "$@" "$d/.claude"
  case $top in '' | "$d") break ;; esac
  case $d in "$top"/*) d=${d%/*} ;; *) break ;; esac
done
case $main_root in '' | "$cwd" | "$top") ;; *) set -- "$@" "$main_root/.claude" ;; esac
for d in "$@"; do
  set -- "$@" "$d/skills" "$d/commands"
  shift
done
part_approvals 'project skills and commands' '' "$@"
part_manifests "$claude_dir/skills" "$@"
for d in "$@"; do
  case $d in */skills) set -- "$@" "${d%/skills}/agents" ;; esac
  shift
done
part_agents 'project agents' "$@"

# --- other plugins ----------------------------------------------------------

# plugin_part <name> <dir>: a plugin that runs anything counts whole.
plugin_part() {
  if absent "$2"; then
    slot
    printf 'absent\n' >"$slot" || lost=1
    part "$1"
    return
  fi
  if [ ! -d "$2" ] || [ ! -r "$2" ] || [ ! -x "$2" ]; then
    part_unread "$1"
    return
  fi
  pp_whole=0
  for pp_p in hooks .mcp.json .lsp.json settings.json bin monitors SKILL.md; do
    absent "$2/$pp_p" || pp_whole=1
  done
  pp_m=$2/.claude-plugin/plugin.json
  if ! absent "$pp_m"; then
    # Every key but those that only describe it can name what it runs.
    jq -e -s 'if length == 1 and (.[0] | type) == "object" then .[0] | keys
      - ["$schema", "name", "displayName", "version", "description", "author", "homepage", "repository", "license", "keywords"] != []
      else error("no manifest") end' "$pp_m" >/dev/null 2>&1
    case $? in
      0) pp_whole=1 ;;
      1) ;;
      *)
        part_unread "$1"
        return
        ;;
    esac
  fi
  if [ "$pp_whole" = 1 ]; then
    if tree "$2" plugin; then part "$1"; else part_unread "$1"; fi
  else
    part_approvals "$1" "$2" "$2/skills" "$2/commands" "$2/agents"
  fi
}

root_real=$(cd -P -- "$root" 2>/dev/null && pwd -P) || root_real=$root
from "$cwd" "${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$claude_dir/plugins}" && plugins=$path
installed=$plugins/installed_plugins.json
if ! absent "$installed"; then
  if [ "$have_jq" = 1 ] && jq -r '.plugins | to_entries[] | .key as $k | .value[]? | [$k, .installPath // ""]
    | if any(.[]; test("[[:cntrl:]]")) then error("no name on one line") else join("\t") end' \
    "$installed" >"$work/installed" 2>/dev/null \
    && sort -u "$work/installed" >"$work/plugins" && enabled=$(cat "$work/enabled"); then
    # Off only where a settings file says so and none says on, since which
    # file wins is the harness's to decide.
    enabled=$NL$enabled$NL
    while IFS="$TAB" read -r name path; do
      case $enabled in
        *"$NL$name${TAB}true$NL"*) ;;
        *"$NL$name${TAB}false$NL"*) continue ;;
      esac
      if [ -z "$path" ]; then
        part_unread "plugin $name"
        continue
      fi
      from "$cwd" "$path"
      # The planwright in use has parts of its own below.
      [ "$name" != planwright@planwright ] || [ "$(cd -P -- "$path" 2>/dev/null && pwd -P)" != "$root_real" ] || continue
      plugin_part "plugin $name" "$path"
    done <"$work/plugins"
  else
    part_unread 'installed plugins'
  fi
fi
list_new
list_add "$plugins/synced" -mindepth 1 -maxdepth 1 -type d
printf '%s' "${CLAUDE_CODE_PLUGIN_DIRS:-}" | tr ':' '\000' >>"$work/found" || li_ok=0
list_end "$work/more-plugins" || part_unread 'plugin folders'
while IFS= read -r name; do
  [ -n "$name" ] || continue
  from "$cwd" "$name"
  plugin_part "plugin in ${path##*/}" "$path"
done <"$work/more-plugins"

# --- the planwright in use ---------------------------------------------------

part_approvals 'planwright skills and commands' "$root" "$root/skills" "$root/commands" "$root/agents"
# Its manifest counts without what every release changes.
slot
if {
  { absent "$root/.mcp.json" || cat -- "$root/.mcp.json"; } \
    && { absent "$root/.claude-plugin/plugin.json" \
      || { [ "$have_jq" = 1 ] && jq -S -c 'del(.version, .description, .keywords)' "$root/.claude-plugin/plugin.json"; }; }
} >"$slot" 2>/dev/null; then
  part 'planwright tool servers'
else
  part_unread 'planwright tool servers'
fi
if [ -d "$root/hooks" ] && tree "$root/hooks"; then
  part 'planwright hook registry'
else
  part_unread 'planwright hook registry'
fi
# Every script a permission hook starts, and every script one of those names
# outside a comment: more than run, never fewer.
judges() {
  [ "$have_jq" = 1 ] || return 1
  list_new
  list_add "$root/config" -maxdepth 1 -name '*-settings.json'
  list_end "$work/configs" && printf '%s\n' "$root/hooks/hooks.json" >>"$work/configs" || return 1
  : >"$work/started" || return 1
  while IFS= read -r ju_f; do
    ! absent "$ju_f" || continue
    one_object "$ju_f" && jq -r '(.hooks.PreToolUse[]?, .hooks.PermissionRequest[]?) | .hooks[]?.command // empty' \
      "$ju_f" >>"$work/started" 2>/dev/null || return 1
  done <"$work/configs"
  grep -o 'scripts/[A-Za-z0-9._-]*\.sh' "$work/started" >"$work/seeds" || return 1
  list_new
  list_add "$root/scripts" -maxdepth 1 -name '*.sh'
  list_end "$work/scripts" || return 1
  set --
  while IFS= read -r ju_f; do set -- "$@" "$ju_f"; done <"$work/scripts"
  JU_ROOT=$root/scripts/ awk '
    FILENAME == ARGV[1] { sub(/^scripts\//, ""); if (!($0 in seen)) todo[++n] = $0; seen[$0] = 1; next }
    FNR == 1 { f = FILENAME; sub(/^.*\//, "", f); have[f] = 1 }
    /^[ \t]*#/ { next }
    index($0, ".sh") { s = $0
      while (match(s, /[A-Za-z0-9_-]+\.sh/)) {
        names[f] = names[f] " " substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
      } }
    END {
      for (i = 1; i <= n; i++) {
        print ENVIRON["JU_ROOT"] todo[i]
        m = split(names[todo[i]], w, " ")
        for (j = 1; j <= m; j++) if ((w[j] in have) && !(w[j] in seen)) { seen[w[j]] = 1; todo[++n] = w[j] }
      }
    }' "$work/seeds" "$@" >"$work/found-judges" 2>/dev/null && sort "$work/found-judges" >"$work/judges" \
    && printf '%s\n' "$root/libexec/planwright" "$root/core/release.sha256" >>"$work/judges"
}
if judges; then
  part_files 'planwright permission scripts' "$work/judges" "$root"
else
  part_unread 'planwright permission scripts'
fi

# --- the verbs --------------------------------------------------------------

parts_digest || die 'the launch record could not be worked out' "$bad"

if [ "$verb" = check ]; then
  # Whole lines, sorted: two parts can have one name, as two installs of a
  # plugin do, and each has to find its like.
  { awk -F '\t' '$1 == "part"' "$record" >"$work/recorded" && sort "$work/recorded" >"$work/was" \
    && sort "$parts" >"$work/now" && comm -3 "$work/was" "$work/now" >"$work/single" \
    && awk -F '\t' '$NF == "unread"' "$work/was" "$work/now" >>"$work/single" \
    && sed "s/^$TAB//" "$work/single" >"$work/lines" && cut -f 2 "$work/lines" >"$work/names-only" \
    && sort -u "$work/names-only" >"$work/differences" && cat "$work/differences"; } \
    || die 'the launch record could not be compared'
  [ ! -s "$work/differences" ] || exit 1
  exit 0
fi

! in_the_way || die 'cannot write the launch record: something else is in its place' 3
tmp=$(mktemp "$state/.launch-record.XXXXXX") || die 'cannot write the launch record' 3
{
  printf 'format\t%s\n' "$FORMAT" \
    && printf 'field\t%s\t%s\n' sandbox "$sandbox" owner "$owner" model "$model" effort "$effort" planwright "$planwright" \
    && sed 's/^/arg	/' "$work/args" && sort "$parts" && printf 'end\n'
} >"$tmp" || die 'cannot write the launch record' 3
{ [ "$(tail -n 1 "$tmp")" = end ] && mv -f -- "$tmp" "$record"; } \
  || die 'cannot write the launch record' 3
tmp=''
