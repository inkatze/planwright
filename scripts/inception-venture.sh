#!/bin/sh
# inception-venture.sh — the mechanical half of the /inception skill
# (inception Task 7; REQ-A1.1, REQ-A1.3, REQ-A1.4, REQ-A1.5, REQ-A1.8,
# REQ-A1.9, REQ-B1.7, REQ-H1.1, REQ-H1.2, REQ-H1.3, REQ-H1.4, REQ-H1.5 · D-5,
# D-11, D-19).
# Emits: markdown
#
# The skill holds the conversation; everything that must behave the same on
# every run lives here as small subcommands, each data in, data out:
#
#   id <text>             derive a venture identifier from free text
#   check-id <id>         re-validate an identifier at consumption (REQ-A1.8)
#   root                  resolve ventures_root through the config layers
#   detect                probe the environment and name the ladder rung
#   create [--home local|remote|session] [--root <dir>] [--owner <o>] <id>
#                         make the venture home and scaffold its guards
#   bundle-init --title <title> <venture-dir>
#                         write the five-file skeleton elicitation fills in
#   mark-phase <venture-dir> <phase>
#                         record a completed elicitation phase (resume point)
#   resume-point <venture-dir>
#                         version-gate the bundle; name the next phase and the home
#   save [--push] [--expert] <venture-dir> <message>
#                         the wrapped save: commit (git rungs), screen, push;
#                         --expert reports in git's terms, not plain words
#   add-remote [--owner <o>] <venture-dir>
#                         move a local-only venture onto a private remote
#   handoff <venture-dir> the end-of-run state, degradations repeated
#
# Output is `key<TAB>value` lines wherever a caller parses it; `degraded`
# lines name each missing capability in plain words, `caveat` lines a host
# limit that is not one (a Cowork session's), and the skill repeats both at
# pre-flight and in its handoff (REQ-H1.5).
#
# The ladder (REQ-H1.1, D-5): a git repository (local-only or private remote),
# then a plain folder when git is unavailable, then session-only when the
# filesystem does not outlive the session. Capability degrades; the bundle is
# always written.
#
# Host detection reads CLAUDE_CODE_REMOTE, which Claude Code documents as set
# to `true` in a cloud session; Cowork documents no such signal, so only
# PLANWRIGHT_INCEPTION_HOST=cowork|cloud|local names it (another value is
# warned about and ignored). A cloud or Cowork host is ephemeral;
# PLANWRIGHT_INCEPTION_EPHEMERAL=1|0 is the operator's override in either
# direction, for hosts the probe misreads or a Cowork connected folder.
#
# Exit: 0 success · 1 refused identifier (check-id, create, add-remote), a
#   proposed variant (id), a save the venture's guard stopped, a push whose
#   outgoing history the screen flagged (saved here, not shared), or a
#   plain-folder save whose screen flagged a credential (the files are
#   written regardless) · 2 usage or environment error (a broken install, an
#   incomplete bundle, a name id can derive nothing from, a save whose secret
#   screen could not check the content) · 3 the validator
#   refuses to read the bundle (an unsupported or unparseable
#   format-version, an unbalanced code fence; passed through) · 4 a
#   malformed repo-tracked ventures_root · 5 the target or a bundle file
#   already exists (never overwritten)
#   · 6 the requested home or push is unavailable (a push: no remote, nothing
#   saved, or the remote not confirmed private) · 7 the remote step failed
#   (from create, once the private repository exists the venture is kept and
#   the message names it: add-remote on that venture finishes the setup).
#
# Environment: PLANWRIGHT_INCEPTION_TODAY (YYYY-MM-DD) pins today's date;
#   PLANWRIGHT_INCEPTION_HOST and PLANWRIGHT_INCEPTION_EPHEMERAL as above;
#   PLANWRIGHT_ROOT and CLAUDE_PLUGIN_ROOT are among the places the `plugin`
#   probe looks; the config overrides resolve-config-knob.sh honors apply to
#   `root` and to `create` without `--root`.
#
# Portable POSIX sh; bash 3.2 / BSD tooling floor (REQ-K1.5).
set -u

LC_ALL=C
export LC_ALL
unset CDPATH
# A replace ref changes what git reads for an object but not what a push
# sends, so the push screen would read a stand-in.
GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_REPLACE_OBJECTS
# Every git call names its venture with -C; an inherited redirection would
# send it to another repository instead.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
# Inherited config the same way: a pushurl passed in the environment would
# send a push somewhere other than the remote checked as private.
unset GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NAMESPACE

self_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2

PHASES='seed opportunity disciplines reframe core registers finalize'
PENDING='_Pending: not yet elicited._'
SESSION_MARKER=.inception-session
FILES='brief.md disciplines.md assumptions.md decisions.md plan.md'

usage() {
  cat >&2 <<'EOF'
usage: inception-venture.sh id <text>
       inception-venture.sh check-id <id>
       inception-venture.sh root
       inception-venture.sh detect
       inception-venture.sh create [--home local|remote|session] [--root <dir>] [--owner <owner>] <id>
       inception-venture.sh bundle-init --title <title> <venture-dir>
       inception-venture.sh mark-phase <venture-dir> <phase>
       inception-venture.sh resume-point <venture-dir>
       inception-venture.sh save [--push] [--expert] <venture-dir> <message>
       inception-venture.sh add-remote [--owner <owner>] <venture-dir>
       inception-venture.sh handoff <venture-dir>
EOF
  exit 2
}

die() {
  printf 'inception-venture: %s\n' "$2" >&2
  exit "$1"
}

# The temp file or staging directory a write has in flight, removed on any
# exit so an interrupted write never leaves a stray file the next save's
# `git add -A` would commit.
tmp_path=
# The venture directory a create made in this run, removed if the create
# fails partway so a half-built venture never blocks the name.
made_target=
# A second temp file, for the object list the push screen builds alongside the
# screened directory.
tmp_list=
cleanup_tmp() {
  if [ -n "$tmp_path" ]; then rm -rf "$tmp_path"; fi
  if [ -n "$tmp_list" ]; then rm -f "$tmp_list"; fi
  if [ -n "$made_target" ]; then rm -rf "$made_target"; fi
}
trap cleanup_tmp EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 131' QUIT
trap 'exit 141' PIPE
trap 'exit 143' TERM

today() {
  td=${PLANWRIGHT_INCEPTION_TODAY:-}
  case $td in
    [0-9][0-9][0-9][0-9]-0[1-9]-[0-3][0-9] | [0-9][0-9][0-9][0-9]-1[0-2]-[0-3][0-9])
      case ${td##*-} in
        0[1-9] | [12][0-9] | 3[01])
          printf '%s\n' "$td"
          return 0
          ;;
      esac
      ;;
  esac
  date +%Y-%m-%d
}

# single_line <text> — true when the text has a non-blank character and no
# control bytes (a newline included), so it can sit on one markdown or commit
# line.
single_line() {
  case $1 in *[![:space:]]*) ;; *) return 1 ;; esac
  [ "$1" = "$(printf '%s' "$1" | tr -d '\000-\037\177')" ]
}

# --- identifiers -----------------------------------------------------------

valid_id() {
  case $1 in
    '' | -* | *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

valid_owner() {
  case $1 in
    '' | -* | *[!A-Za-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 39 ]
}

cmd_id() {
  [ $# -eq 1 ] || usage
  # ASCII ranges on purpose: under LC_ALL=C every non-ASCII byte folds to a
  # separator, so the identifier charset holds whatever the input script.
  # shellcheck disable=SC2018,SC2019
  v=$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9' '-' | tr -s '-' \
    | sed 's/^-*//; s/-*$//' | cut -c1-64 | sed 's/-*$//')
  [ -n "$v" ] || die 2 "no identifier can be derived from that name; propose one in lowercase letters, digits, and hyphens"
  if [ "$v" = "$1" ]; then
    printf 'ok\t%s\n' "$v"
    return 0
  fi
  printf 'propose\t%s\n' "$v"
  return 1
}

cmd_check_id() {
  [ $# -eq 1 ] || usage
  valid_id "$1" && return 0
  printf 'inception-venture: invalid venture identifier (want ^[a-z0-9][a-z0-9-]*$, at most 64 characters); refused before any use\n' >&2
  return 1
}

# --- ventures_root ---------------------------------------------------------

resolve_root() {
  [ -n "${HOME:-}" ] || die 2 "HOME is unset; cannot resolve ventures_root"
  default="$HOME/ventures"
  # The literal tilde is the configured form; it is expanded below.
  # shellcheck disable=SC2088
  # The resolver's own exit 5 (broken install) folds into 2: callers read 5 as
  # "the venture path is taken".
  got=$(/bin/sh "$self_dir/resolve-config-knob.sh" --key ventures_root --type path \
    --fallback '~/ventures' --explain) || {
    rr_rc=$?
    [ "$rr_rc" -eq 4 ] && exit 4
    exit 2
  }
  layer=${got%%"	"*}
  value=${got#*"	"}
  # shellcheck disable=SC2088
  case $value in
    '~') r=$HOME ;;
    '~/'*) r=$HOME/${value#'~/'} ;;
    /*) r=$value ;;
    *)
      case $layer in
        repo-tracked) die 4 "ventures_root in the repo-tracked config must be an absolute or ~/ path" ;;
        core) die 2 "the core ventures_root default is malformed (broken install)" ;;
      esac
      printf 'inception-venture: warning: ventures_root from the %s layer is not an absolute or ~/ path; using %s\n' "$layer" "$default" >&2
      r=$default
      ;;
  esac
  while [ "$r" != / ] && [ "$r" != "${r%/}" ]; do r=${r%/}; done
  printf '%s\n' "$r"
}

cmd_root() {
  [ $# -eq 0 ] || usage
  resolve_root
}

# --- capability detection --------------------------------------------------

# probe — set has_git, host, plugin, ephemeral, remote_state, remote_reason,
# local_state.
probe() {
  has_git=no
  git --version >/dev/null 2>&1 && has_git=yes

  # Cowork documents no variable a session can read, so only the operator can
  # name it; an unrecognized value is said and ignored, never guessed at.
  host=local
  [ "${CLAUDE_CODE_REMOTE:-}" = true ] && host=cloud
  case ${PLANWRIGHT_INCEPTION_HOST:-} in
    '') ;;
    cowork | cloud | local) host=$PLANWRIGHT_INCEPTION_HOST ;;
    *) printf '%s\n' 'inception-venture: warning: PLANWRIGHT_INCEPTION_HOST is not cowork, cloud, or local; ignored' >&2 ;;
  esac

  # The venture's pre-commit hook searches these same places, but only after
  # sourcing the venture's .planwright-local.sh, which this helper never
  # executes; so `absent` means "not found from this session", and the
  # degraded line says so. The arms come from the resolver, minus its
  # self-location arm (this copy, which the hook cannot see); the plugin
  # cache, which the hook also searches, is outside the chain. The cache glob
  # stays unquoted to expand.
  plugin=absent
  pw_arms=$(/bin/sh "$self_dir/resolve-root.sh" --explain install --all 2>/dev/null \
    | awk -F '\t' '$1 != "self-location" { print $2 }') || pw_arms=
  while IFS= read -r cand; do
    if [ -n "$cand" ] && [ -r "$cand/scripts/inception-validate.sh" ]; then
      plugin=loaded
      break
    fi
  done <<EOF
$pw_arms
EOF
  if [ "$plugin" = absent ]; then
    for cand in "${HOME:-}"/.claude/plugins/cache/planwright/planwright/*; do
      if [ -r "$cand/scripts/inception-validate.sh" ]; then
        plugin=loaded
        break
      fi
    done
  fi

  # A cloud sandbox, Cowork's included, is discarded when its session ends.
  # A Cowork local session over a connected folder is the exception the
  # override exists for.
  case ${PLANWRIGHT_INCEPTION_EPHEMERAL:-} in
    1) ephemeral=yes ;;
    0) ephemeral=no ;;
    *)
      ephemeral=no
      [ "$host" = local ] || ephemeral=yes
      ;;
  esac

  remote_state=available
  remote_reason=
  if [ "$has_git" = no ]; then
    remote_state=unavailable
    remote_reason='git is unavailable'
  elif ! command -v gh >/dev/null 2>&1; then
    remote_state=unavailable
    remote_reason='the GitHub CLI (gh) is not installed'
  elif ! gh auth status >/dev/null 2>&1; then
    remote_state=unavailable
    remote_reason='the GitHub CLI (gh) is not signed in'
  fi

  if [ "$ephemeral" = yes ]; then
    local_state=session-only
  elif [ "$has_git" = no ]; then
    local_state=plain
  else
    local_state=durable
  fi
}

# ladder_rung <git-usable yes|no> <home> — the venture's rung on the ladder:
# git, else a plain folder, and session-only for the session home or a local
# home on an ephemeral host. Reads the probe's ephemeral flag.
ladder_rung() {
  if [ "$2" = session ] || { [ "$2" = local ] && [ "$ephemeral" = yes ]; }; then
    printf 'session\n'
  elif [ "$1" = yes ]; then
    printf 'git\n'
  else
    printf 'plain\n'
  fi
}

# print_degraded [<home> <rung>] — one `degraded` line per missing capability
# after a probe. With no arguments it names the environment's; given a
# venture's home and rung it names only what that venture lacks, so a remote
# venture is not warned about the arms it did not take.
print_degraded() {
  pd_home=${1:-}
  pd_rung=${2:-}
  if [ "$has_git" = no ]; then
    printf 'degraded\t%s\n' 'git unavailable: the venture is kept as a plain folder, with no history, no hygiene hooks, and no remote home'
  elif [ "$pd_rung" = plain ]; then
    printf 'degraded\t%s\n' 'this venture is a plain folder, with no history, no hygiene hooks, and no remote home'
  fi
  if [ "$pd_home" = session ]; then
    printf 'degraded\t%s\n' 'no durable home: this venture lives in a session scratch directory and does not persist past this session'
  elif [ "$ephemeral" = yes ] && [ "$pd_home" != remote ]; then
    printf 'degraded\t%s\n' 'ephemeral environment: a local-only venture does not persist past this session; choose the private-remote home to keep it'
  fi
  if [ "$has_git" = yes ] && [ "$remote_state" = unavailable ] \
    && [ "$pd_home" != remote ] && [ "$pd_rung" != plain ]; then
    printf 'degraded\tthe private-remote home is unavailable (%s)\n' "$remote_reason"
  fi
  # A plain folder has no hook to skip anything; the line above already says so.
  if [ "$plugin" = absent ] && [ "$has_git" = yes ] && [ "$pd_rung" != plain ]; then
    printf 'degraded\t%s\n' 'planwright was not found from this session (PLANWRIGHT_ROOT, CLAUDE_PLUGIN_ROOT, CLAUDE_DIR, ~/.claude), so a venture commit made here will skip the venture guards unless the venture'"'"'s .planwright-local.sh sets PLANWRIGHT_ROOT'
  fi
}

# print_caveats — one `caveat` line per host-specific limit that is not a
# missing capability, after a probe.
print_caveats() {
  [ "$host" = cowork ] || return 0
  printf 'caveat\t%s\n' 'Cowork session: its network allowlist may block git pull and push; a save that cannot reach the remote stays here as a local commit and is reported as not shared'
  printf 'caveat\t%s\n' 'Cowork session: Cowork'"'"'s own agent follows the venture'"'"'s sync-protocol.md (imported from CLAUDE.md) only as advice; the validator, CI on a remote venture, and git history are the enforcement'
}

cmd_detect() {
  [ $# -eq 0 ] || usage
  probe
  case $has_git in
    yes) printf 'git\tpresent\n' ;;
    *) printf 'git\tabsent\n' ;;
  esac
  printf 'host\t%s\n' "$host"
  printf 'plugin\t%s\n' "$plugin"
  printf 'ephemeral\t%s\n' "$ephemeral"
  printf 'remote\t%s\n' "$remote_state"
  printf 'local\t%s\n' "$local_state"
  print_degraded
  print_caveats
}

# --- creation --------------------------------------------------------------

# make_private_remote <dir> <name> — create the private repository and wire it
# as origin. Nothing is pushed here; the first push is a save the operator
# asked for. On failure gh_reason holds gh's own message, control bytes
# stripped and cut short.
make_private_remote() {
  gh_reason=$(gh repo create "$2" --private --source "$1" --remote origin 2>&1 >/dev/null) && return 0
  gh_reason=$(printf '%s' "$gh_reason" | tr '\000-\037\177' ' ' | cut -c1-200)
  return 1
}

# remote_failed <name> <consequence> — exit 7 naming the repository, which
# GitHub may have created before the failure, and gh's reason.
remote_failed() {
  die 7 "the private repository $1 could not be set up (gh said: ${gh_reason:-nothing}); it may exist on GitHub anyway, so check there and delete it if so; $2"
}

cmd_create() {
  home=local
  root=
  owner=
  id=
  while [ $# -gt 0 ]; do
    case $1 in
      --home)
        [ $# -ge 2 ] || usage
        home=$2
        shift 2
        ;;
      --root)
        [ $# -ge 2 ] || usage
        root=$2
        shift 2
        ;;
      --owner)
        [ $# -ge 2 ] || usage
        owner=$2
        shift 2
        ;;
      -*) usage ;;
      *)
        [ -z "$id" ] || usage
        id=$1
        shift
        ;;
    esac
  done
  [ -n "$id" ] || usage
  case $home in local | remote | session) ;; *) usage ;; esac
  cmd_check_id "$id" || exit 1
  if [ -n "$owner" ]; then
    valid_owner "$owner" || die 2 "invalid GitHub owner name"
  fi
  [ -n "$root" ] || root=$(resolve_root) || exit $?
  clean_path "$root" || die 2 "the ventures root carries a control character; refused"

  target=$root/$id
  if [ -e "$target" ] || [ -L "$target" ]; then
    die 5 "a directory already exists at the venture path; adopt it or choose another name (nothing was changed)"
  fi

  probe
  if [ "$home" = remote ] && [ "$remote_state" != available ]; then
    die 6 "the private-remote home is unavailable ($remote_reason); nothing was created"
  fi

  rung=$(ladder_rung "$has_git" "$home")

  mkdir -p "$root" || die 2 "cannot create the ventures root"
  # not-a-lock: plain mkdir so a directory that appeared since the check above is refused, never adopted.
  mkdir "$target" 2>/dev/null || die 5 "a directory already exists at the venture path; nothing was changed"
  made_target=$target

  if [ "$has_git" = yes ]; then
    git init -q "$target" || die 2 "git init failed"
    git -C "$target" symbolic-ref HEAD refs/heads/main || die 2 "cannot name the main branch"
    if [ "$home" = remote ]; then
      make_private_remote "$target" "${owner:+$owner/}$id" \
        || remote_failed "${owner:+$owner/}$id" "no local venture was left behind"
      # The repository exists now, so the local venture is kept from here on:
      # removing it would orphan the repository, and add-remote can finish it.
      made_target=
      if ! /bin/sh "$self_dir/inception-scaffold.sh" --rung remote --wire "$target" >/dev/null; then
        die 7 "the private repository ${owner:+$owner/}$id exists and the venture is kept at $target, but its guards could not be set up; run add-remote on it to finish"
      fi
    else
      /bin/sh "$self_dir/inception-scaffold.sh" --rung local --wire "$target" >/dev/null \
        || die 2 "the hygiene scaffold failed"
    fi
  fi
  # The session home is recorded where the venture's own files are not, so a
  # later handoff still reports it: git's local config, or a marker file in a
  # folder git does not track.
  if [ "$home" = session ]; then
    if [ "$has_git" = yes ]; then
      git -C "$target" config inception.home session || die 2 "cannot record the session home"
    else
      : >"$target/$SESSION_MARKER" || die 2 "cannot record the session home"
    fi
  fi

  made_target=
  printf 'venture\t%s\n' "$target"
  printf 'home\t%s\n' "$home"
  printf 'rung\t%s\n' "$rung"
  print_degraded "$home" "$rung"
  print_caveats
}

# --- the bundle skeleton ---------------------------------------------------

require_dir() {
  clean_path "$1" || die 2 "the venture path carries a control character; refused"
  [ -d "$1" ] || die 2 "not a directory: the venture path"
}

# clean_path <path> — true when the path has no control bytes. Paths are
# printed into key<TAB>value output, where a newline or tab would forge lines.
clean_path() {
  [ "$1" = "$(printf '%s' "$1" | tr -d '\000-\037\177')" ]
}

cmd_bundle_init() {
  title=
  dir=
  while [ $# -gt 0 ]; do
    case $1 in
      --title)
        [ $# -ge 2 ] || usage
        title=$2
        shift 2
        ;;
      -*) usage ;;
      *)
        [ -z "$dir" ] || usage
        dir=$1
        shift
        ;;
    esac
  done
  [ -n "$dir" ] || usage
  single_line "$title" || die 2 "--title must be one non-empty line"
  require_dir "$dir"
  for f in $FILES; do
    if [ -e "$dir/$f" ] || [ -L "$dir/$f" ]; then
      die 5 "a bundle file already exists here; nothing was written"
    fi
  done
  d=$(today)
  # All five are written to a staging directory and moved in only once every
  # write succeeded, so a failed write never leaves a partial bundle that the
  # no-overwrite check above then blocks for good.
  tmp_path=$(mktemp -d "$dir/.inception-venture.XXXXXX") || die 2 "cannot write in the venture directory"

  stage_file brief.md <<EOF
# $title — Brief

**Status:** Exploring
**Last reviewed:** $d
**Format-version:** 1.1

## Opportunity

- **Framing:** $PENDING
- **Who hurts:** $PENDING
- **No-gos & sketch:** $PENDING
- **Chain:** $PENDING

## Success metric

$PENDING

## Appetite

$PENDING

## Kill criteria

$PENDING

## Existing alternatives

$PENDING

## Business viability

$PENDING

## Strategy fit

$PENDING

## Sources

$PENDING

## Gate log

No gate has run yet.

## Changelog

- $d — Venture opened at Exploring.
EOF

  stage_file disciplines.md <<EOF
# $title — Disciplines

**Status:** Exploring
**Last reviewed:** $d
**Format-version:** 1.1

## Discipline map

| Discipline | Touches | Undecided decisions |
| --- | --- | --- |

$PENDING

## Staffing table

| Discipline | Staffing | Card / person |
| --- | --- | --- |

$PENDING

## Stakeholder map

| Decision area | Decides | Aligned | Informed |
| --- | --- | --- | --- |

$PENDING
EOF

  for pair in 'assumptions.md:Assumptions' 'decisions.md:Decisions' 'plan.md:Plan'; do
    stage_file "${pair%%:*}" <<EOF
# $title — ${pair#*:}

**Status:** Exploring
**Last reviewed:** $d
**Format-version:** 1.1

$PENDING
EOF
  done

  for f in $FILES; do
    mv "$tmp_path/$f" "$dir/$f" || die 2 "cannot write a bundle file"
  done
}

# stage_file <name> — stdin to <name> in the bundle-init staging directory.
# The file takes the umask's mode, like the directories and scaffold files.
stage_file() {
  cat >"$tmp_path/$1" || die 2 "cannot write a bundle file"
}

# umask_mode — the octal mode a new regular file gets under the current umask.
# mktemp creates 0600 regardless, so a file built in one is set to this before
# it replaces a bundle file.
umask_mode() {
  printf '%o\n' $((0666 & ~0$(umask)))
}

# --- elicitation phases and the resume point -------------------------------

phase_index() {
  i=0
  for p in $PHASES; do
    i=$((i + 1))
    [ "$p" = "$1" ] && {
      printf '%s\n' "$i"
      return 0
    }
  done
  return 1
}

# missing_file <venture-dir> — print the first bundle file absent from the
# directory; false when all five are present. The validator refuses a missing
# file with the same exit 3 as an unsupported format-version, so this is
# checked first to keep "incomplete" apart from "unreadable".
missing_file() {
  for mf in $FILES; do
    [ -f "$1/$mf" ] || {
      printf '%s\n' "$mf"
      return 0
    }
  done
  return 1
}

version_gate() {
  if vg_missing=$(missing_file "$1"); then
    die 2 "the bundle is incomplete: $vg_missing is missing from the venture directory"
  fi
  vg_out=$(/bin/sh "$self_dir/inception-validate.sh" --version-check "$1" 2>&1)
  vg_rc=$?
  [ "$vg_rc" -eq 0 ] && return 0
  printf '%s\n' "$vg_out" >&2
  [ "$vg_rc" -eq 3 ] && exit 3
  exit 2
}

cmd_mark_phase() {
  [ $# -eq 2 ] || usage
  require_dir "$1"
  phase_index "$2" >/dev/null || die 2 "unknown phase (one of: $PHASES)"
  [ -f "$1/brief.md" ] || die 2 "no brief.md in the venture directory"
  version_gate "$1"
  # Recorded once: a retried phase close adds no second line.
  phase_marked "$1" "$2" && return 0
  line="- $(today) — Elicitation: $2 phase complete."
  tmp_path=$(mktemp -- "$1/.inception-venture.XXXXXX") || die 2 "cannot write in the venture directory"
  awk -v line="$line" '
    { buf[NR] = $0 }
    /^## Changelog[[:space:]]*$/ { inlog = 1; last = NR; next }
    inlog && /^## / { inlog = 0 }
    inlog && NF { last = NR }
    END {
      if (!last) exit 3
      for (i = 1; i <= NR; i++) {
        print buf[i]
        if (i == last) print line
      }
    }
  ' "$1/brief.md" >"$tmp_path" || die 2 "brief.md has no Changelog section to record the phase in"
  chmod "$(umask_mode)" "$tmp_path" || die 2 "cannot update brief.md"
  mv -- "$tmp_path" "$1/brief.md" || die 2 "cannot update brief.md"
  tmp_path=
}

# phase_marked <venture-dir> <phase> — true when brief.md records the phase.
phase_marked() {
  grep -q "^- [0-9-]* — Elicitation: $2 phase complete\.\$" "$1/brief.md"
}

# venture_home <venture-dir> — local, remote, or session, read from the venture
# itself. Without git the home is read from the repository's own config, so a
# remote venture is not warned to choose the home it already has.
venture_home() {
  vh=local
  if is_repo_root "$1" && git --version >/dev/null 2>&1; then
    git -C "$1" remote get-url origin >/dev/null 2>&1 && vh=remote
    [ "$(git -C "$1" config inception.home 2>/dev/null)" = session ] && vh=session
  elif [ -f "$1/.git/config" ] && grep -q '^\[remote "origin"\]' "$1/.git/config"; then
    vh=remote
  elif [ -f "$1/$SESSION_MARKER" ]; then
    vh=session
  fi
  printf '%s\n' "$vh"
}

cmd_resume_point() {
  [ $# -eq 1 ] || usage
  require_dir "$1"
  version_gate "$1"
  resume_state "$1"
  # The home tells a resumed run whether its saves are shared (--push).
  printf 'home\t%s\n' "$(venture_home "$1")"
}

# resume_state <venture-dir> — the done/next/pending lines, for a bundle the
# caller has already gated.
resume_state() {
  # The first phase in order with no completion line is next, so a phase the
  # skill skipped is never jumped over; done is the one before it.
  done_p=none
  next_p=complete
  for p in $PHASES; do
    if ! phase_marked "$1" "$p"; then
      next_p=$p
      break
    fi
    done_p=$p
  done
  pending=0
  for f in $FILES; do
    [ -f "$1/$f" ] || continue
    c=$(grep -cF -- "$PENDING" "$1/$f")
    pending=$((pending + c))
  done
  printf 'done\t%s\n' "$done_p"
  printf 'next\t%s\n' "$next_p"
  printf 'pending\t%s\n' "$pending"
}

# --- saving ----------------------------------------------------------------

is_repo_root() {
  [ -d "$1/.git" ] || [ -f "$1/.git" ]
}

cmd_save() {
  push=0
  expert=0
  dir=
  msg=
  while [ $# -gt 0 ]; do
    case $1 in
      --push)
        push=1
        shift
        ;;
      --expert)
        expert=1
        shift
        ;;
      -*) usage ;;
      *)
        if [ -z "$dir" ]; then
          dir=$1
        elif [ -z "$msg" ]; then
          msg=$1
        else
          usage
        fi
        shift
        ;;
    esac
  done
  [ -n "$dir" ] || usage
  single_line "$msg" || die 2 "the save message must be one non-empty line"
  require_dir "$dir"

  if ! is_repo_root "$dir" || ! git --version >/dev/null 2>&1; then
    [ "$push" -eq 1 ] && die 6 "this venture has no remote; nothing leaves this machine"
    save_plain "$dir"
    return
  fi

  if [ "$push" -eq 1 ] && ! git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    die 6 "this venture is local-only; nothing leaves this machine (add a private remote first)"
  fi

  # The message is screened like the content: it lands in history too.
  tmp_path=$(mktemp "${TMPDIR:-/tmp}/inception-venture.XXXXXX") || die 2 "cannot create a temporary file"
  printf '%s\n' "$msg" >"$tmp_path"
  screen_or_die "$tmp_path" "the save message looks like it carries a credential (a password, key, or token); write it without one"
  rm -f "$tmp_path"
  tmp_path=

  git -C "$dir" add -A || die 2 "cannot stage the venture's changes"
  if git -C "$dir" diff --cached --quiet; then
    printf 'Nothing new to save.\n'
  else
    # A missing identity fails the commit too; told apart here so it is never
    # blamed on the guard.
    if ! git -C "$dir" var GIT_AUTHOR_IDENT >/dev/null 2>&1 \
      || ! git -C "$dir" var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
      git -C "$dir" reset -q
      die 2 "not saved: no name and email are set for saving on this machine (git config user.name and user.email); set them and save again"
    fi
    # Screened here, not only by the venture's hook: an unwired or broken hook
    # must never mean an unscreened save.
    ss_rc=0
    (cd "$dir" && /bin/sh "$self_dir/inception-secret-screen.sh" --staged) >/dev/null 2>&1 || ss_rc=$?
    if [ "$ss_rc" -ne 0 ]; then
      git -C "$dir" reset -q
      [ "$ss_rc" -eq 1 ] && die 1 "not saved: the changes look like they carry a credential (a password, key, or token); remove it and save again"
      die 2 "not saved: the secret screen could not run (exit $ss_rc)"
    fi
    c_out=$(git -C "$dir" commit -q -m "$msg" 2>&1)
    c_rc=$?
    if [ "$c_rc" -ne 0 ]; then
      git -C "$dir" reset -q
      [ "$expert" -eq 1 ] && printf '%s\n' "$c_out" | tr -d '\000-\010\013-\037\177' >&2
      case $c_out in
        *credential*)
          die 1 "not saved: the changes look like they carry a credential (a password, key, or token); remove it and save again"
          ;;
      esac
      die 1 "not saved: the venture's guard stopped the save (run with --expert to see why)"
    fi
    # The hook may warn and still let the save through; pass its own warnings
    # on (not the validator dump it prints, which the skill reads itself, nor
    # the routine findings note mid-elicitation), in plain words when wrapped.
    hook_warn=$(printf '%s\n' "$c_out" | tr -d '\000-\010\013-\037\177' \
      | sed -n 's/^venture pre-commit: //p' | grep -v '^bundle findings above')
    if [ -n "$hook_warn" ]; then
      if [ "$expert" -eq 1 ]; then
        printf '%s\n' "$hook_warn" | sed 's/^/venture pre-commit: /' >&2
      else
        printf '%s\n' "$hook_warn" | sed 's/committing/saving/g; s/commit/save/g; s/^/inception-venture: warning: /' >&2
      fi
    fi
    if [ "$expert" -eq 1 ]; then
      git -C "$dir" log -1 --format='%h %s' | tr -d '\000-\010\013-\037\177'
    else
      printf 'Saved: %s\n' "$msg"
    fi
  fi

  if [ "$push" -eq 1 ]; then
    git -C "$dir" rev-parse -q --verify HEAD >/dev/null \
      || die 6 "nothing has been saved yet, so there is nothing to share"
    # Before the minimum core exists the venture's CI guard can only fail, so
    # sharing waits until the core phase is recorded.
    if [ ! -f "$dir/brief.md" ] || ! phase_marked "$dir" core; then
      printf 'Kept on this machine for now: it is shared once the minimum core is recorded.\n'
      return 0
    fi
    confirm_private "$dir"
    # Each push URL gets its own screen: what one remote already holds says
    # nothing about another.
    so_urls=$(push_urls "$dir")
    so_ifs=$IFS
    IFS='
'
    set -f
    for so_url in $so_urls; do
      # Back to the default for the screen, whose own splitting expects it.
      IFS=$so_ifs
      screen_outgoing "$dir" "$so_url"
      IFS='
'
    done
    set +f
    IFS=$so_ifs
    if ! git -C "$dir" push -q -u origin HEAD >/dev/null 2>&1; then
      die 7 "saved here, but not shared: the push to the private repository failed (check the connection, then save again)"
    fi
    if [ "$expert" -eq 1 ]; then
      printf 'pushed to origin\n'
    else
      printf 'Shared to your private repository.\n'
    fi
  fi
}

# signed_in_hosts — the hosts a `gh auth status` read on stdin is signed in to.
signed_in_hosts() { sed -n 's/.*Logged in to \([^ ]*\).*/\1/p'; }

# confirm_private <venture-dir> — the remote must still be private at push
# time: a repository made public since creation, or one whose visibility
# cannot be read, is never pushed to.
confirm_private() {
  # Named explicitly: a bare `gh repo view` prefers an `upstream` remote, so a
  # private upstream would vouch for a public origin. `git push origin` sends
  # to every push URL, so every one is checked, not only the first. Only a
  # GitHub host the CLI is signed in to can answer for its visibility.
  cp_urls=$(push_urls "$1")
  [ -n "$cp_urls" ] || die 6 "not shared: this venture has no remote to check; nothing was sent"
  # The status is on stdout, or on stderr from an older gh; the two are never
  # read together, so a stderr notice that names a host is no sign-in to it.
  cp_hosts=$(gh auth status 2>/dev/null | signed_in_hosts) || cp_hosts=
  [ -n "$cp_hosts" ] || cp_hosts=$(gh auth status 2>&1 >/dev/null | signed_in_hosts) || cp_hosts=
  [ -n "$cp_hosts" ] || die 6 "not shared: cannot confirm the remote repository is still private (is the GitHub CLI installed and signed in?); nothing was sent"
  printf '%s\n' "$cp_urls" | while IFS= read -r cp_url; do
    cp_host=$(url_host "$cp_url")
    [ -n "$cp_host" ] || die 6 "not shared: a push URL is not a GitHub remote (a local path or file URL); nothing was sent"
    if ! printf '%s\n' "$cp_hosts" | grep -qxF -- "$cp_host"; then
      die 6 "not shared: a push URL names a host the GitHub CLI is not signed in to, so its visibility cannot be checked; nothing was sent"
    fi
    cp_vis=$( (cd -- "$1" && gh repo view "$cp_url" --json visibility --jq .visibility) 2>/dev/null) || cp_vis=
    case $cp_vis in
      PRIVATE) ;;
      '') die 6 "not shared: cannot confirm a remote repository is still private (is the GitHub CLI installed and signed in?); nothing was sent" ;;
      *) die 6 "not shared: a remote repository is not private; nothing was sent" ;;
    esac
  done || exit $?
}

# push_urls <venture-dir> — origin's push URLs as configured, one per line:
# every pushurl, else every url, which is where `git push origin` sends.
push_urls() {
  git -C "$1" config --get-all remote.origin.pushurl 2>/dev/null \
    || git -C "$1" config --get-all remote.origin.url 2>/dev/null
}

# url_host <url> — the host of a network git URL (https, ssh, git, or the
# scp-like user@host:path form); empty for a local path or a file URL.
url_host() {
  case $1 in
    file://* | /* | ./* | ../*) return 0 ;;
    *://*)
      uh=${1#*://}
      uh=${uh%%/*}
      uh=${uh##*@}
      printf '%s\n' "${uh%%:*}"
      ;;
    *:*)
      uh=${1%%:*}
      case $uh in */*) return 0 ;; esac
      printf '%s\n' "${uh##*@}"
      ;;
  esac
}

# screen_or_die <file> <refusal> — run the secret screen over one file; a
# finding exits 1 with the refusal, a screen that cannot run exits 2.
screen_or_die() {
  sd_rc=0
  /bin/sh "$self_dir/inception-secret-screen.sh" -- "$1" >/dev/null 2>&1 || sd_rc=$?
  [ "$sd_rc" -eq 0 ] && return 0
  [ "$sd_rc" -eq 1 ] && die 1 "not saved: $2"
  die 2 "the secret screen could not run (exit $sd_rc)"
}

# screen_outgoing <venture-dir> <push-url> — screen every change a push to
# that URL would send, intermediate commits included, so a credential
# committed outside the helper and removed again still never leaves the
# machine.
screen_outgoing() {
  # What that remote lacks, read from the remote itself: neither the upstream
  # (a branch tracking a local branch) nor the local origin/* refs (stale, or
  # fetched from another URL) can say what the push will send.
  so_tips=$(git -C "$1" ls-remote "$2" 2>/dev/null) || die 2 "not shared: cannot read what the remote repository already holds"
  screen_excl=
  for so_tip in $(printf '%s\n' "$so_tips" | cut -f1); do
    case $so_tip in *[!0-9a-f]* | '') continue ;; esac
    if git -C "$1" cat-file -e "$so_tip^{commit}" 2>/dev/null; then
      screen_excl="$screen_excl $so_tip"
    fi
  done
  tmp_path=$(mktemp -d "${TMPDIR:-/tmp}/inception-venture.XXXXXX") || die 2 "cannot create a temporary directory"
  # Every commit message and every file version the push sends, read as raw
  # contents: a diff hides files git treats as binary (an attribute, a NUL
  # byte) and files that arrive only through a merge. Each file version gets
  # a file of its own: the screen sends a file holding a NUL byte through
  # its built-in rules whole, so one joined file would put every text file
  # in the push through them as soon as one binary file came along.
  # A fixed plain-text lead-in in each: gitleaks skips a file whose bytes
  # match a known binary format's marker, which may sit well past the start
  # (a tar's at byte 257, an ISO image's at 32769, the deepest it checks), so
  # the content would otherwise choose those bytes. The lead-in runs past them.
  push_lead="planwright venture push screen
$(head -c 33000 /dev/zero | tr '\0' ' ')"
  [ "${#push_lead}" -gt 33000 ] || die 2 "cannot prepare the push screen"
  printf '%s\n' "$push_lead" >"$tmp_path/messages.txt"
  # shellcheck disable=SC2086 # screen_excl is hex object ids, split on purpose
  git -C "$1" log --format=%B HEAD --not $screen_excl >>"$tmp_path/messages.txt" 2>/dev/null \
    || die 2 "cannot read the history a push would send"
  outgoing_blobs "$1" "$tmp_path" || die 2 "cannot read the files a push would send"
  sd_rc=0
  /bin/sh "$self_dir/inception-secret-screen.sh" -- "$tmp_path" >/dev/null 2>&1 || sd_rc=$?
  rm -rf "$tmp_path"
  tmp_path=
  [ "$sd_rc" -eq 0 ] && return 0
  [ "$sd_rc" -eq 1 ] && die 1 "not shared: the history waiting to be sent looks like it carries a credential (a password, key, or token); nothing was sent"
  die 2 "not shared: the secret screen could not run (exit $sd_rc)"
}

# outgoing_blobs <venture-dir> <out-dir> — write the contents of every blob
# reachable from HEAD and not from the screen's exclusion set, each to a file
# of its own in <out-dir>, and the path names to one more.
#
# Each stage is checked on its own: a pipeline reports only its last command,
# so a failed listing would otherwise yield a partial list and a screen that
# passes. A missing object is a failure too, never a line to drop.
outgoing_blobs() {
  tmp_list=$(mktemp "${TMPDIR:-/tmp}/inception-venture.XXXXXX") || return 1
  # shellcheck disable=SC2086 # screen_excl is hex object ids, split on purpose
  git -C "$1" rev-list --objects HEAD --not $screen_excl >"$tmp_list" 2>/dev/null || return 1
  ob_types=$(cut -d' ' -f1 "$tmp_list" \
    | git -C "$1" cat-file --batch-check='%(objecttype) %(objectname)' 2>/dev/null) || return 1
  case $ob_types in *missing*) return 1 ;; esac
  # Path names travel with the trees, so they are screened like contents.
  { printf '%s\n' "$push_lead" && cut -s -d' ' -f2- "$tmp_list"; } >"$2/paths.txt" || return 1
  rm -f "$tmp_list"
  tmp_list=
  printf '%s\n' "$ob_types" | sed -n 's/^blob //p' | while IFS= read -r ob; do
    { printf '%s\n' "$push_lead" && git -C "$1" cat-file blob "$ob"; } >"$2/$ob.txt" || exit 1
  done
}

# save_plain <venture-dir> — the plain-folder save. A screen that cannot vouch
# for the folder stops it as a finding does, since a folder nobody screened is
# not one to call saved.
save_plain() {
  sp_rc=0
  sp_err=$(/bin/sh "$self_dir/inception-secret-screen.sh" -- "$1" 2>&1 >/dev/null) || sp_rc=$?
  if [ "$sp_rc" -eq 1 ]; then
    die 1 "warning: the venture's files look like they carry a credential (a password, key, or token); remove it"
  elif [ "$sp_rc" -ne 0 ]; then
    # Only the screen's own lines are passed on: what a scanner printed beside
    # them is not this helper's to repeat.
    sp_why=$(printf '%s\n' "$sp_err" | tr -d '\000-\010\013-\037\177\200-\237' \
      | sed -n -e 's/^inception-secret-screen: /  /p' -e 's/^inception-secret-screen\.sh: /  /p')
    # A screen that says nothing may be missing or unreadable, killed, or
    # unable to make its scratch directory; only the first is surely the
    # install's fault.
    if [ -z "$sp_why" ]; then
      if [ -r "$self_dir/inception-secret-screen.sh" ]; then
        sp_why="  the screen gave no reason of its own"
      else
        sp_why="  the screen gave no reason; check the planwright install"
      fi
    fi
    die 2 "not saved: the secret screen could not check every file in the venture, so the save stopped (exit $sp_rc)${sp_why:+:
$sp_why}"
  fi
  if ! /bin/sh "$self_dir/inception-render.sh" "$1" >/dev/null 2>&1; then
    printf 'inception-venture: warning: the export was not regenerated; it may lag the bundle\n' >&2
  fi
  printf 'Saved (plain folder: no history is kept because git is unavailable).\n'
}

# --- remote later (REQ-H1.3) ------------------------------------------------

cmd_add_remote() {
  owner=
  dir=
  while [ $# -gt 0 ]; do
    case $1 in
      --owner)
        [ $# -ge 2 ] || usage
        owner=$2
        shift 2
        ;;
      -*) usage ;;
      *)
        [ -z "$dir" ] || usage
        dir=$1
        shift
        ;;
    esac
  done
  [ -n "$dir" ] || usage
  require_dir "$dir"
  if [ -n "$owner" ]; then
    valid_owner "$owner" || die 2 "invalid GitHub owner name"
  fi
  dir=$(cd "$dir" && pwd -P) || exit 2
  clean_path "$dir" || die 2 "the venture path resolves through a control character; refused"
  name=$(basename "$dir")
  cmd_check_id "$name" || exit 1
  is_repo_root "$dir" || die 6 "this venture has no git history to move; a plain folder cannot gain a remote"
  # With origin already set this is a retry (say, after a scaffold failure):
  # the repository exists, so only the setup below runs again.
  if ! git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    probe
    [ "$remote_state" = available ] || die 6 "the private-remote home is unavailable ($remote_reason)"
    make_private_remote "$dir" "${owner:+$owner/}$name" \
      || remote_failed "${owner:+$owner/}$name" "the venture stays local-only"
  fi
  # The scaffold keeps every existing file, so the notes file, which still
  # describes the local rung, is the one file removed for it to rewrite.
  rm -f "$dir/hygiene-wiring.md"
  # Wired only where nothing else is: an operator's own hooks path is kept,
  # and the gap is said.
  ar_hooks=$(git -C "$dir" config core.hooksPath 2>/dev/null) || ar_hooks=
  ar_wire=--wire
  case $ar_hooks in
    '' | githooks) ;;
    *)
      ar_wire=
      printf 'inception-venture: warning: this venture uses its own hooks path, so the venture guards are not wired; see hygiene-wiring.md\n' >&2
      ;;
  esac
  # shellcheck disable=SC2086 # ar_wire is empty or the one fixed flag
  /bin/sh "$self_dir/inception-scaffold.sh" --rung remote $ar_wire "$dir" >/dev/null \
    || die 2 "the remote-rung scaffold failed; run add-remote again to retry it"
  # A session venture is durable once it has a remote; drop the session mark
  # so handoff reports the home it now has.
  if [ -n "$(git -C "$dir" config inception.home 2>/dev/null)" ]; then
    git -C "$dir" config --unset inception.home || die 2 "cannot clear the session home"
  fi
  printf 'venture\t%s\n' "$dir"
  printf 'home\tremote\n'
}

# --- handoff ---------------------------------------------------------------

cmd_handoff() {
  [ $# -eq 1 ] || usage
  require_dir "$1"
  probe
  git_usable=no
  if is_repo_root "$1" && [ "$has_git" = yes ]; then git_usable=yes; fi
  home=$(venture_home "$1")
  rung=$(ladder_rung "$git_usable" "$home")

  v_rc=0
  if missing_file "$1" >/dev/null; then
    v_rc=incomplete
  else
    /bin/sh "$self_dir/inception-validate.sh" "$1" >/dev/null 2>&1 || v_rc=$?
  fi
  case $v_rc in
    incomplete) bundle=incomplete ;;
    0) bundle=clean ;;
    1) bundle=findings ;;
    3) bundle=refused ;;
    *) bundle=unchecked ;;
  esac
  next=unknown
  if [ "$bundle" = clean ] || [ "$bundle" = findings ]; then
    rp=$(resume_state "$1" 2>/dev/null) || rp=
    next=$(printf '%s\n' "$rp" | sed -n 's/^next	//p')
    p=$(printf '%s\n' "$rp" | sed -n 's/^pending	//p')
    [ "$bundle" = clean ] && [ "${p:-0}" -gt 0 ] && bundle=pending
  fi

  printf 'venture\t%s\n' "$1"
  printf 'home\t%s\n' "$home"
  printf 'rung\t%s\n' "$rung"
  printf 'bundle\t%s\n' "$bundle"
  printf 'next\t%s\n' "${next:-unknown}"
  print_degraded "$home" "$rung"
  print_caveats
}

# --- dispatch --------------------------------------------------------------

[ $# -ge 1 ] || usage
sub=$1
shift
case $sub in
  id) cmd_id "$@" ;;
  check-id) cmd_check_id "$@" ;;
  root) cmd_root "$@" ;;
  detect) cmd_detect "$@" ;;
  create) cmd_create "$@" ;;
  bundle-init) cmd_bundle_init "$@" ;;
  mark-phase) cmd_mark_phase "$@" ;;
  resume-point) cmd_resume_point "$@" ;;
  save) cmd_save "$@" ;;
  add-remote) cmd_add_remote "$@" ;;
  handoff) cmd_handoff "$@" ;;
  *) usage ;;
esac
