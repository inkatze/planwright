#!/bin/sh
# inception-secret-screen.sh — commit-time secret screening for venture repos
# (inception Task 2; REQ-A1.9 · D-12).
#
# The scaffolded pre-commit hook calls this before anything else, so it must
# work on a machine that has never heard of planwright's toolchain. It prefers
# gitleaks when the venture host has it and falls back to a small, deliberately
# conservative pattern set otherwise: the fallback aims at credential shapes
# that are unambiguous on sight (key blocks, provider-prefixed tokens, long
# opaque assignments), not at catching everything. A venture repo that needs
# real coverage installs gitleaks and gets it automatically; the built-in
# screen is the floor, not the ceiling. gitleaks always runs with this
# install's config/inception-gitleaks.toml, never a repository's own config or
# GITLEAKS_CONFIG; with that file missing the screen exits 2. It ignores
# gitleaks:allow markers and any .gitleaksignore it can, and a pass over a scan
# root holding a .gitleaksignore is not trusted: the built-in screen then reads
# every file, as without gitleaks. gitleaks skips what it takes for binary, so
# after a trusted pass the built-in screen still reads every file holding a
# NUL byte (an uncompressed archive, say); for --staged, every file git lists
# as binary, and any other holding a NUL byte.
#
# It reports `<file>:<line>: <rule>` and NEVER the matched text. A hook that
# echoes the secret it caught has moved the secret from the diff into terminal
# scrollback and the CI log, which is the failure this guard exists to prevent
# (doctrine/security-posture.md, echo discipline).
#
# Usage:
#   inception-secret-screen.sh --staged            screen the git index
#   inception-secret-screen.sh [--] <path>...      screen files and directories
#
# `--` ends option parsing, for a path that begins with a dash. Such a path, or
# one named `!`, `(`, `)` or `,`, is read and reported as `./<path>`. Paths are
# read from the argument list and never from a delimited string, so a name
# carrying a newline is screened rather than silently split into pieces that
# resolve to nothing; only the --staged reader, which gets its names from git
# as text, still has to refuse such a path outright.
#
# Exit: 0 nothing found · 1 a candidate secret was found · 2 usage or
#   environment error, which includes a path it cannot vouch for: content it
#   cannot read, or a path argument that is itself a symbolic link to a
#   directory (name the directory). A link met inside a walked directory is
#   neither followed nor refused: what it points at is not screened. Under
#   --staged a submodule entry is skipped, not refused: it records a commit id
#   and holds no content to screen.
#
# Environment:
#   PLANWRIGHT_SECRET_SCREEN_TOOL   auto (default) | gitleaks | none
#
# Portable POSIX sh + grep -E; bash 3.2 / BSD tooling floor (REQ-K1.5).
set -u

LC_ALL=C
export LC_ALL
unset CDPATH
# A replace ref would hand the reader a stand-in for a blob, not what is staged.
GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_REPLACE_OBJECTS

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

# This screen re-enters itself to walk a directory (see the built-in walk
# below), handing each file over as an argument. Invoked through /bin/sh rather
# than directly so the walk does not depend on the executable bit surviving
# whatever copied the plugin onto the venture host.
self="$script_dir/$(basename "$0")"

# Canonical echo-discipline sanitizer (doctrine/security-posture.md). A path
# this screen reports is repo-controlled input: a filename carrying an escape
# sequence would otherwise drive the terminal of whoever ran the commit, which
# is a poor trade for a guard whose whole point is that hostile content in a
# repo does not get to act on the person reading the output.
if [ ! -f "$script_dir/echo-safety.sh" ] || [ ! -r "$script_dir/echo-safety.sh" ]; then
  printf '%s\n' "inception-secret-screen.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

usage() {
  echo "usage: inception-secret-screen.sh --staged" >&2
  echo "       inception-secret-screen.sh [--] <path>..." >&2
  exit 2
}

# Positional paths stay IN "$@"; they are never joined into one string. A
# newline-joined list has to be split back apart on newlines to be read, and a
# path may CONTAIN a newline — which is how a crafted name gets screened zero
# times while the walk still reports clean (obs:ddd6d5b9, the same fail-open the
# --staged reader refuses outright). Arguments carry any byte but NUL intact, so
# there is nothing to split and nothing to lose.
#
# `--` ends option parsing, so a path may also begin with a dash; the directory
# walk below relies on it when it hands found files back to a fresh run.
staged=0
npaths=0
opts=1
nargs=$#
while [ "$nargs" -gt 0 ]; do
  arg=$1
  shift
  nargs=$((nargs - 1))
  if [ "$opts" -eq 1 ]; then
    case $arg in
      --staged)
        staged=1
        continue
        ;;
      --)
        opts=0
        continue
        ;;
      -*) usage ;;
    esac
  fi
  # find takes a path that is `!` or `(`, or begins with a dash, as the start of
  # its expression: some of those (`!`, `-not`, `-H`) walk nothing or the wrong
  # tree and read as clean, the rest fail the walk. grep reads a file named `-`
  # as standard input, which reads as clean too. `)` and `,` are prefixed as
  # well, in case a find takes them as operators. A leading `./` keeps each a
  # path for find and for every other reader below.
  case $arg in
    -* | '!' | '(' | ')' | ',') arg="./$arg" ;;
  esac
  set -- "$@" "$arg"
  npaths=$((npaths + 1))
done

if [ "$staged" -eq 1 ]; then
  [ "$npaths" -eq 0 ] || usage
else
  [ "$npaths" -gt 0 ] || usage
fi

# A path argument that is itself a symbolic link to a directory is refused:
# neither find nor gitleaks descends through one named as its starting point,
# so both would report clean without opening a file under it. Only the named
# path is checked. A link met inside a walked directory is left unfollowed,
# since git commits the link itself and not what it points at.
for p in "$@"; do
  if [ -L "$p" ] && [ -d "$p" ]; then
    printf '%s\n' "inception-secret-screen: $(sanitize_printable "$p" '(unprintable path)') is a symbolic link to a directory, which this screen does not follow; refusing to report on it (name the directory itself)" >&2
    exit 2
  fi
done

tool=${PLANWRIGHT_SECRET_SCREEN_TOOL:-auto}
case $tool in
  auto | gitleaks | none) ;;
  *)
    echo "inception-secret-screen: PLANWRIGHT_SECRET_SCREEN_TOOL must be auto, gitleaks, or none" >&2
    exit 2
    ;;
esac

# Explicit template (the house pattern, see scripts/builder-guards.sh): a bare
# `mktemp -d` relies on a default template BSD mktemp does not supply, so it
# fails outright on the macOS/BSD half of the floor this file's header claims —
# and the scaffolded hook reads that failure as a refused commit.
work=$(mktemp -d "${TMPDIR:-/tmp}/inception-secret-screen.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT
# Absolute, since the staged scan runs from the top level.
work=$(cd "$work" && pwd -P) || exit 2
# The scratch directory holds copies of what is screened, possibly a secret.
# /bin/sh runs no EXIT trap when a signal ends it, so each one exits instead.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 131' QUIT
trap 'exit 141' PIPE
trap 'exit 143' TERM

# Set only by a clean, trusted gitleaks pass below, after which the built-in rules
# screen only the files holding a NUL byte, or for --staged the files git
# lists as binary and any other holding a NUL byte. Never taken from the
# environment.
gl_passed=0

# --- gitleaks, when it is available and not opted out ----------------------
#
# gitleaks 8.18.1 or later: --ignore-gitleaks-allow arrived there, and an
# older build is refused. 8.19 renamed `detect`/`protect` to `git`/`dir`; both
# spellings ship in current 8.x, so probe for the new one and fall back to the
# old, which 8.18.1 to 8.18.x need.
if [ "$tool" != none ] && command -v gitleaks >/dev/null 2>&1; then
  # gitleaks spends exit code 1 on BOTH "leaks found" and "could not run"
  # (a bad path, an unparseable config), so the code alone cannot tell a finding
  # from an environment failure — and reporting the second as the first sends an
  # operator hunting for a credential that is not there. `--exit-code` buys the
  # distinction: leaks get a code of our choosing, leaving 1 to mean failure.
  GL_LEAK_RC=7
  # gitleaks prefers a repo's own .gitleaks.toml over its defaults, so a
  # venture could otherwise ship a rule-free config and pass any credential.
  # Every run names planwright's config instead; a missing one refuses.
  gl_config="$(cd "$script_dir/.." && pwd)/config/inception-gitleaks.toml"
  if [ ! -r "$gl_config" ]; then
    echo "inception-secret-screen: planwright's gitleaks config is missing; refusing to screen with a repository's own rules" >&2
    exit 2
  fi
  # Likewise gitleaks:allow markers and a .gitleaksignore in the working
  # directory: every run ignores markers and reads an empty ignore directory.
  # The .gitleaksignore gitleaks reads at the root of its scan cannot be turned
  # off, so with one there its clean pass is not trusted.
  gl_noignore="$work/gitleaks-ignore"
  # not-a-lock: the empty ignore dir gitleaks reads, inside the mktemp work dir
  mkdir "$gl_noignore" || exit 2
  gl_trusted=1

  # The canary: a key block every rule set worth the name flags. A gitleaks
  # that loads no rules from the config (one too old for its `[extend]`, say)
  # would pass everything, so a canary it does not flag refuses the screen.
  # Split literals keep scanners from flagging this file itself.
  write_canary() {
    printf -- '%s\n%s\n%s\n' "-----BEGIN RSA PRIVATE KEY""-----" \
      "MIIEowIBAAKCAQEA7Zx2Lm""9Rt4Wb8Nc1Yv6Ha3Pd5Sj0Ug2EfKq" "-----END RSA PRIVATE KEY""-----" >"$1"
  }

  # The fold. Every gitleaks start pays a fixed cost before it reads a byte,
  # and probing the spelling, probing --exit-code, checking the canary and
  # scanning a file's plain-name copy were four starts. One run over a
  # directory holding the canary and those copies answers all four, read apart
  # by its report: the leak code proves the new spelling and --exit-code, the
  # canary's report line proves the rules loaded, and a report naming no other
  # file proves every copy clean. It is trusted for nothing else. Another
  # code, no report (or one behind a symlink) or no canary line leaves the
  # separate probes and self-check below to decide as they always have. A hit
  # in a copy keeps what the canary proved and re-runs only the per-file scans.
  fold="$work/planwright-canary-scan"
  folded=0
  # not-a-lock: a scratch directory inside this run's own mktemp directory
  if ! mkdir "$fold" || ! write_canary "$fold/planwright-canary.pem"; then
    echo "inception-secret-screen: could not set up the scratch files for the gitleaks run; refusing to screen" >&2
    exit 2
  fi
  if [ "$staged" -eq 0 ]; then
    folded=1
    fi_n=0
    for p in "$@"; do
      fi_n=$((fi_n + 1))
      [ -f "$p" ] || continue
      # A fixed plain name per file, for the reason the per-path scan below
      # gives. A copy that fails drops the fold's claim on every copy. The
      # per-path loop then makes its own copy of each file and scans it,
      # refusing one it cannot copy, after the paths before it.
      # not-a-lock: a scratch directory inside this run's own mktemp directory
      if ! mkdir "$fold/f$fi_n" 2>/dev/null || ! cp -- "$p" "$fold/f$fi_n/screened.txt" 2>/dev/null; then
        folded=0
        break
      fi
    done
  fi
  gl_fast=0
  copies_clean=0
  frc=0
  gitleaks dir "$fold" --no-banner --redact --config "$gl_config" --exit-code "$GL_LEAK_RC" \
    --gitleaks-ignore-path "$gl_noignore" --ignore-gitleaks-allow \
    --report-format json --report-path "$work/fold.json" >"$work/fold.out" 2>&1 || frc=$?
  if [ "$frc" -eq "$GL_LEAK_RC" ] && [ -f "$work/fold.json" ] && [ ! -L "$work/fold.json" ]; then
    # One `"File": "<path>"` line per finding. A report laid out any other way
    # shows no canary line and is not trusted.
    fold_canary=$(grep -c -E '^[[:space:]]*"File":[[:space:]]*".*/planwright-canary\.pem",?[[:space:]]*$' "$work/fold.json")
    fold_files=$(grep -c -E '^[[:space:]]*"File":' "$work/fold.json")
    if [ "${fold_canary:-0}" -ge 1 ]; then
      gl_fast=1
      if [ "$folded" -eq 1 ] && [ "$fold_files" -eq "$fold_canary" ]; then
        copies_clean=1
      fi
    fi
  fi

  if [ "$gl_fast" -eq 1 ]; then
    gl_git="git"
    gl_dir_cmd="dir"
    gl_dir_flag=""
    gl_exit_flag=1
  else
    # Two variables for the directory spelling, not one string: quoted, a
    # `detect --source` string reaches gitleaks as one unknown subcommand, and
    # unquoted it would be at the mercy of whatever IFS happens to be. Separate
    # words sidestep the choice.
    if gitleaks git --help >/dev/null 2>&1; then
      gl_git="git"
      gl_dir_cmd="dir"
      gl_dir_flag=""
    else
      gl_git="protect"
      gl_dir_cmd="detect"
      # In 8.18.x `detect` reads its source as a git repository and finds
      # nothing in a plain file; the calls below pass --no-git with it.
      gl_dir_flag="--source"
    fi
    # Probe for --exit-code rather than assume, and say so when it is missing,
    # because a screen that cannot tell a finding from a failure should not
    # pretend it can.
    if gitleaks "$gl_dir_cmd" --help 2>/dev/null | grep -q -- '--exit-code'; then
      gl_exit_flag=1
    else
      gl_exit_flag=0
    fi
  fi

  # gitleaks_run <subcommand> <args...> — run gitleaks, print its (redacted)
  # output on anything but a clean pass, and return this script's own contract:
  # 0 clean, 1 found, 2 could not screen.
  gitleaks_run() {
    grc=0
    if [ "$gl_exit_flag" -eq 1 ]; then
      gitleaks "$@" --config "$gl_config" --gitleaks-ignore-path "$gl_noignore" --ignore-gitleaks-allow \
        --exit-code "$GL_LEAK_RC" >"$work/gl.out" 2>&1 || grc=$?
    else
      gitleaks "$@" --config "$gl_config" --gitleaks-ignore-path "$gl_noignore" --ignore-gitleaks-allow \
        >"$work/gl.out" 2>&1 || grc=$?
    fi
    [ "$grc" -eq 0 ] && return 0
    cat "$work/gl.out" >&2
    if [ "$gl_exit_flag" -eq 0 ]; then
      # No way to tell the two apart on this build; fail toward "found", which
      # blocks either way, and name the ambiguity rather than hiding it.
      echo "inception-secret-screen: this gitleaks has no --exit-code, so a scan failure cannot be told from a finding; treating it as a finding" >&2
      return 1
    fi
    [ "$grc" -eq "$GL_LEAK_RC" ] && return 1
    return 2
  }

  # gitleaks_scan <path> — screen one file or directory, outside any git history.
  gitleaks_scan() {
    # gitleaks steps over a file or subdirectory it cannot open and still
    # reports no leaks, so a directory is walked first and anything unreadable
    # under it refuses the scan, as the built-in walk does. .git is pruned
    # because gitleaks skips it too. The names reach the child as arguments and
    # the list file as its $0, for the reasons the built-in walk gives.
    if [ -d "$1" ]; then
      : >"$work/unread.txt"
      urc=0
      # shellcheck disable=SC2016 # the child shell expands these, not this one
      find "$1" -name .git -prune -o -type f -exec /bin/sh -c \
        'for f do [ -r "$f" ] || printf "%s\n" "$f" >>"$0" || exit 1; done' \
        "$work/unread.txt" {} + 2>/dev/null || urc=$?
      while IFS= read -r uf; do
        printf '%s\n' "inception-secret-screen: cannot read $(sanitize_printable "$uf" '(unprintable path)'); refusing to pass it unscreened" >&2
      done <"$work/unread.txt"
      if [ "$urc" -ne 0 ]; then
        printf '%s\n' "inception-secret-screen: could not walk all of $(sanitize_printable "$1" '(unprintable path)') (find exit $urc); refusing to report on it" >&2
      fi
      if [ "$urc" -ne 0 ] || [ -s "$work/unread.txt" ]; then
        return 2
      fi
    fi
    if [ -n "$gl_dir_flag" ]; then
      gitleaks_run "$gl_dir_cmd" --no-git "$gl_dir_flag" "$1" --no-banner --redact
    else
      gitleaks_run "$gl_dir_cmd" "$1" --no-banner --redact
    fi
  }

  if [ "$gl_fast" -eq 0 ]; then
    canary="$work/planwright-canary.pem"
    if ! write_canary "$canary"; then
      echo "inception-secret-screen: could not set up the scratch files for the gitleaks self-check; refusing to screen" >&2
      exit 2
    fi
    crc=0
    gitleaks_scan "$canary" 2>/dev/null || crc=$?
    case $crc in
      1) ;;
      0)
        echo "inception-secret-screen: gitleaks flagged nothing in a known credential under planwright's config, so it is screening with no rules; refusing" >&2
        exit 2
        ;;
      *)
        # A build before 8.18.1 fails every run on --ignore-gitleaks-allow.
        if ! gitleaks --help 2>&1 | grep -q -- '--ignore-gitleaks-allow'; then
          echo "inception-secret-screen: this gitleaks cannot ignore gitleaks:allow markers; gitleaks 8.18.1 or later is required" >&2
          exit 2
        fi
        echo "inception-secret-screen: gitleaks could not run its self-check; refusing to screen with it" >&2
        exit 2
        ;;
    esac
  fi

  if [ "$staged" -eq 1 ]; then
    if ! top=$(git rev-parse --show-toplevel 2>/dev/null); then
      echo "inception-secret-screen: --staged needs a git work tree" >&2
      exit 2
    fi
    if [ -e "$top/.gitleaksignore" ] || [ -L "$top/.gitleaksignore" ]; then
      gl_trusted=0
    fi
    # A relative GIT_DIR or GIT_WORK_TREE names its directory from here; read
    # from the top level it could name another repository or tree instead.
    if [ -n "${GIT_DIR:-}" ] || [ -n "${GIT_WORK_TREE:-}" ]; then
      GIT_DIR=$(git rev-parse --absolute-git-dir) || exit 2
      GIT_WORK_TREE=$top
      export GIT_DIR GIT_WORK_TREE
    fi
    srrc=0
    # From the top level: gitleaks' staged scan sees only the paths under its
    # working directory, and the reader below drops the text files it passed.
    # shellcheck disable=SC2086 # gl_git is a fixed subcommand word, not input
    (
      cd "$top" || exit 2
      gitleaks_run $gl_git --staged --no-banner --redact
    ) || srrc=$?
    case $srrc in
      # Falls through: --staged takes no paths, so the loop below only sets
      # gl_passed before the built-in staged reader runs.
      0) ;;
      1)
        echo "inception-secret-screen: gitleaks flagged staged content (output redacted above)" >&2
        exit 1
        ;;
      *)
        echo "inception-secret-screen: gitleaks could not screen the staged content; refusing to pass it unscreened" >&2
        exit 2
        ;;
    esac
  fi
  rc=0
  pi_n=0
  for p in "$@"; do
    pi_n=$((pi_n + 1))
    # Per-path status, not the accumulated one: a shared flag would make every
    # clean path after the first hit re-print the previous path's output, so one
    # leak across several arguments would read as several.
    prc=0
    # gitleaks skips a path that is not there (or is neither a file nor a
    # directory) and reports no leaks, which would read as clean. The built-in
    # screen below refuses the same path, in the same words.
    if [ ! -f "$p" ] && [ ! -d "$p" ]; then
      printf '%s\n' "inception-secret-screen: no such file or directory: $(sanitize_printable "$p" '(unprintable path)')" >&2
      exit 2
    fi
    if [ -d "$p" ] && { [ -e "$p/.gitleaksignore" ] || [ -L "$p/.gitleaksignore" ]; }; then
      gl_trusted=0
    fi
    # gitleaks takes a file whose extension merely starts like an archive's
    # (.7z…, .gz…, .zip…) for an archive and scans none of it, and a caller's
    # mktemp name has a random extension. A file is scanned through a copy
    # under a fixed plain name, so its name can never wave it through.
    gp=$p
    copy_read=0
    if [ -f "$p" ]; then
      gp="$work/screened.txt"
      if [ "$copies_clean" -eq 1 ] && [ -f "$fold/f$pi_n/screened.txt" ]; then
        # The fold above already read this file's copy, and read it clean.
        copy_read=1
      elif ! cp -- "$p" "$gp" 2>/dev/null; then
        echo "inception-secret-screen: cannot read a requested path; refusing to pass it unscreened" >&2
        exit 2
      fi
    fi
    if [ "$copy_read" -eq 0 ]; then
      gitleaks_scan "$gp" || prc=$?
    fi
    # Some rules key on the name alone (a .p12 is a credential whatever it
    # holds), and the plain-name copy hides it from them. A clean copy is
    # followed by the original under its own name; a content hit is not, so
    # one leak still reads as one.
    if [ "$prc" -eq 0 ] && [ "$gp" != "$p" ]; then
      gitleaks_scan "$p" || prc=$?
    fi
    # "Could not screen" outranks "found": one path nobody could read makes the
    # whole verdict untrustworthy, and this guard never reports on what it has
    # not read.
    if [ "$prc" -ge 2 ]; then
      echo "inception-secret-screen: gitleaks could not screen a requested path; refusing to report on it" >&2
      exit 2
    fi
    [ "$prc" -eq 0 ] || rc=1
  done
  [ "$rc" -eq 0 ] || exit "$rc"
  # A clean pass is not the verdict yet. gitleaks takes a file for binary from
  # its leading bytes (an archive, whatever it is called), skips it whole and
  # still reports no leaks. The built-in rules below read raw bytes, so they
  # take every file holding a NUL byte (for --staged, every file git lists as
  # binary as well); after a trusted pass, text without one stays gitleaks'
  # alone to judge. An untrusted pass leaves every file to the built-in rules,
  # the directory walk's children included, which would otherwise run gitleaks
  # again and trust it.
  gl_passed=$gl_trusted
  if [ "$gl_trusted" -eq 0 ]; then
    PLANWRIGHT_SECRET_SCREEN_TOOL=none
    export PLANWRIGHT_SECRET_SCREEN_TOOL
  fi
fi

# --- built-in screen -------------------------------------------------------
#
# One `<rule><TAB><ERE>` line per shape. grep -E is the engine because POSIX
# requires interval expressions there and not in awk, and because grep -n gives
# the line number without ever handing the matched text back to the caller.
# Case-insensitivity is spelled per rule in bracket pairs, not with grep -i,
# which would loosen the provider prefixes that are case-exact.
rules=$(
  cat <<'RULES'
private-key-block	-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----|---- BEGIN SSH2 ENCRYPTED PRIVATE KEY ----|PuTTY-User-Key-File-[0-9]+:
aws-access-key-id	(AKIA|ASIA)[0-9A-Z]{16}
github-token	gh[pousr]_[A-Za-z0-9]{36,}
slack-token	xox[abpsr]-[A-Za-z0-9-]{16,}
provider-api-key	sk-[A-Za-z0-9_-]{24,}
opaque-assignment	([Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd])['\"]?[ 	]*[:=][ 	]*['\"]?[A-Za-z0-9/+=_-]{20,}
RULES
)

found=0
unreadable=0
tab=$(printf '\t')

screen_file() {
  # screen_file <path-to-read> <name-to-report> [all|nul]
  #
  # `all` reads the file whatever it holds; the staged reader passes it for
  # the files it has already chosen to read whole. Any other value, `nul`
  # included, reads it whole unless gitleaks passed, and then only if it holds
  # a NUL byte.
  #
  # A file this cannot READ is not a file this may call clean. grep exits 2 on
  # an error (a mode nobody can read, a file that vanished mid-walk) and 1 on a
  # plain no-match, and the difference used to be discarded along with grep's
  # stderr — so an unreadable file holding a credential passed the walk exactly
  # the way an empty one does. Same rule as the staged reader, which already
  # refuses a blob it cannot resolve.
  if [ ! -r "$1" ]; then
    printf '%s\n' "inception-secret-screen: cannot read $(sanitize_printable "$2" '(unprintable path)'); refusing to pass it unscreened" >&2
    unreadable=1
    return
  fi
  # The same test as the directory walk's filter below. A read tr fails counts
  # as a NUL byte, so the file goes on to grep rather than past it.
  if [ "${3:-}" != all ] && [ "$gl_passed" -eq 1 ] \
    && [ "$({ tr -dc '\000' <"$1" || printf x; } | wc -c)" -eq 0 ]; then
    return
  fi
  oIFS2=$IFS
  IFS='
'
  for rule in $rules; do
    [ -n "$rule" ] || continue
    rname=${rule%%"$tab"*}
    rpat=${rule#*"$tab"}
    # -a because grep decides for itself what is binary and SKIPS it entirely
    # rather than matching it differently. A venture repo picks such files up
    # routinely (a UTF-16 note, an exported keystore), and a screen that steps
    # over a whole class of file while reporting clean is the failure this
    # guard exists to prevent.
    # Not a pipeline: piping into `cut` would hand back cut's status and throw
    # grep's away, and grep's status is the whole point — 1 is "no match", 2 is
    # "could not read this", and only one of those means clean.
    sfrc=0
    grep -a -n -E -e "$rpat" -- "$1" >"$work/sf.out" 2>/dev/null || sfrc=$?
    if [ "$sfrc" -gt 1 ]; then
      printf '%s\n' "inception-secret-screen: could not read $(sanitize_printable "$2" '(unprintable path)'); refusing to pass it unscreened" >&2
      unreadable=1
      IFS=$oIFS2
      return
    fi
    lines=$(cut -d: -f1 <"$work/sf.out")
    for ln in $lines; do
      [ -n "$ln" ] || continue
      printf '%s:%s: %s (value redacted)\n' \
        "$(sanitize_printable "$2" '(unprintable path)')" "$ln" "$rname" >&2
      found=1
    done
  done
  IFS=$oIFS2
}

if [ "$staged" -eq 1 ]; then
  if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "inception-secret-screen: --staged needs a git work tree" >&2
    exit 2
  fi
  # Read the INDEX, not the working tree: the hook screens what is about to be
  # committed, which is not necessarily what is on disk.
  #
  # `core.quotePath=false` and `-z` because the default spelling of this command
  # C-quotes any non-ASCII path, and the blob then does not resolve under that
  # literal name. T because git files a symlink replaced by a file as a type
  # change, which carries new content; --no-renames reports a renamed file as
  # an addition under its new name, so it is read like any other.
  #
  # --raw for each entry's staged mode: a submodule (mode 160000) records a
  # commit id and has no content here to screen, and its blob does not
  # resolve, so it is left out rather than refused. A file that takes a
  # submodule's place has a file mode and is read.
  # The full blob id is kept and read by itself: `:<path>` is a revision
  # spelling, and a file named `0:x` resolves as stage 0 of `x`.
  # --no-relative: with diff.relative set, a run from a subdirectory would
  # list only the files under it.
  git -c core.quotePath=false diff --cached --raw -z --no-abbrev --no-renames --no-relative \
    --diff-filter=ACMRT >"$work/staged.z" || exit 2

  # The read below is line-oriented, and POSIX sh cannot split on NUL, so a path
  # carrying a newline would break into pieces. That is not merely lossy: pick
  # the pieces to match other staged names and every one of them resolves, so
  # the crafted path is screened zero times and the walk still reports clean.
  # Refuse the whole run instead. Nothing here may turn "unexamined" into
  # "clean", and a name nobody needs is not worth a partial guarantee.
  if [ "$(tr -d '\0' <"$work/staged.z" | tr -dc '\n' | wc -c)" -ne 0 ]; then
    echo "inception-secret-screen: a staged path contains a newline, which this screen cannot read unambiguously; commit refused" >&2
    echo "inception-secret-screen: rename it, or bypass deliberately with --no-verify" >&2
    exit 2
  fi
  # Each entry is two records, `:<old mode> <new mode> <old id> <new id>
  # <status>` and the path, turned into `<new id><TAB><path>`. Two steps, not
  # a pipeline, so a failed tr cannot hand awk a short list.
  tr '\0' '\n' <"$work/staged.z" >"$work/staged.raw" || exit 2
  awk '
    NR % 2 == 1 { mode = $2; id = $4; next }
    mode != "160000" { print id "\t" $0 }
  ' "$work/staged.raw" >"$work/staged.txt" || exit 2
  # Each entry is then marked `all` (read it whole) or `nul` (read it only if
  # it holds a NUL byte), or dropped. Without a gitleaks pass, all are `all`.
  #
  # After a clean gitleaks pass, the files git lists as binary (`-` in
  # --numstat) are `all`: gitleaks' staged scan reads git's diff and never saw
  # them, a text file marked -diff included. git calls a file text from its
  # first 8000 bytes, or because a diff attribute says so, while gitleaks may
  # still skip it by name (a .pdf, say), so a larger text file, or one with a
  # diff attribute, is `nul`. Every other text file holds no NUL byte at all
  # and is dropped, which spares a large commit a read of every blob.
  if [ "$gl_passed" -eq 1 ]; then
    git -c core.quotePath=false diff --cached --numstat -z --no-renames --no-relative \
      --diff-filter=ACMRT >"$work/numstat.z" || exit 2
    tr '\0' '\n' <"$work/numstat.z" >"$work/numstat.txt" || exit 2
    cut -f1 "$work/staged.txt" >"$work/ids.txt" || exit 2
    git cat-file --batch-check='%(objectname) %(objectsize)' <"$work/ids.txt" >"$work/sizes.txt" || exit 2
    cut -f2- "$work/staged.txt" >"$work/paths.txt" || exit 2
    tr '\n' '\0' <"$work/paths.txt" >"$work/paths.z" || exit 2
    # The index's attributes and the work tree's both count: which one git
    # read for --numstat depends on the work tree. The paths are relative to
    # the top level and check-attr reads them against its own directory, so it
    # runs there.
    top=$(git rev-parse --show-toplevel) || exit 2
    git -C "$top" check-attr --cached -z --stdin diff <"$work/paths.z" >"$work/attr-index.z" || exit 2
    git -C "$top" check-attr -z --stdin diff <"$work/paths.z" >"$work/attr-tree.z" || exit 2
    tr '\0' '\n' <"$work/attr-index.z" >"$work/attr-index.txt" || exit 2
    tr '\0' '\n' <"$work/attr-tree.z" >"$work/attr-tree.txt" || exit 2
    # check-attr -z prints three records per path (path, attribute, value), and
    # a blob cat-file could not size (`missing`) is marked `all`, so its read
    # below fails and refuses it.
    awk '
      FILENAME == ARGV[1] { if (substr($0, 1, 4) == "-\t-\t") bin[substr($0, 5)] = 1; next }
      FILENAME == ARGV[2] { size[$1] = $2; next }
      FILENAME == ARGV[3] || FILENAME == ARGV[4] {
        if (FNR % 3 == 1) p = $0
        else if (FNR % 3 == 0 && $0 != "unspecified") attr[p] = 1
        next
      }
      {
        t = index($0, "\t"); id = substr($0, 1, t - 1); path = substr($0, t + 1)
        if ((path in bin) || size[id] !~ /^[0-9]+$/) print "all\t" $0
        else if ((path in attr) || size[id] + 0 > 8000) print "nul\t" $0
      }
    ' "$work/numstat.txt" "$work/sizes.txt" "$work/attr-index.txt" "$work/attr-tree.txt" \
      "$work/staged.txt" >"$work/staged.marked" || exit 2
    # The `nul` blobs are checked in one batch first. With no NUL byte among
    # them, every one read, they are all dropped; otherwise each is checked on
    # its own below. A failed read counts as a NUL byte: cat-file's marker
    # goes round tr on fd 3, since tr keeps only NUL bytes. --batch reports a
    # blob it cannot read as `<id> missing` and exits 0, so a clean batch is
    # trusted only once --batch-check finds every blob.
    awk -F "$tab" '$1 == "nul" { print $2 }' "$work/staged.marked" >"$work/nul-ids.txt" || exit 2
    if [ -s "$work/nul-ids.txt" ]; then
      nul_count=$({ { git cat-file --batch <"$work/nul-ids.txt" || printf x >&3; } \
        | { tr -dc '\000' || printf x; }; } 3>&1 | wc -c)
      if [ "$nul_count" -eq 0 ]; then
        git cat-file --batch-check <"$work/nul-ids.txt" >"$work/nul-check.txt" || nul_count=1
        mrc=0
        grep -q ' missing$' "$work/nul-check.txt" || mrc=$?
        [ "$mrc" -eq 1 ] || nul_count=1
      fi
      if [ "$nul_count" -eq 0 ]; then
        awk -F "$tab" '$1 != "nul"' "$work/staged.marked" >"$work/staged.kept" || exit 2
        mv -- "$work/staged.kept" "$work/staged.marked" || exit 2
      fi
    fi
  else
    awk '{ print "all\t" $0 }' "$work/staged.txt" >"$work/staged.marked" || exit 2
  fi
  n=0
  unreadable=0
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    read_mode=${entry%%"$tab"*}
    entry=${entry#*"$tab"}
    blob_id=${entry%%"$tab"*}
    rel=${entry#*"$tab"}
    n=$((n + 1))
    if git cat-file blob "$blob_id" >"$work/blob.$n" 2>/dev/null; then
      screen_file "$work/blob.$n" "$rel" "$read_mode"
      rm -f "$work/blob.$n"
    else
      printf '%s\n' "inception-secret-screen: cannot read the staged blob for $(sanitize_printable "$rel" '(unprintable path)'); refusing to pass it unscreened" >&2
      unreadable=1
    fi
  done <"$work/staged.marked"
  if [ "$unreadable" -ne 0 ]; then
    echo "inception-secret-screen: some staged content could not be screened; commit refused" >&2
    exit 2
  fi
else
  # Several files and no gitleaks pass, as a directory walk hands each batch
  # over: one grep for every rule over every file first. Exit 1 means nothing
  # matched and every file was read, so the batch is clean; a match or an
  # error goes file by file below, which names each finding or refusal.
  if [ "$gl_passed" -eq 0 ] && [ "$npaths" -gt 1 ]; then
    batch_files=1
    for p in "$@"; do
      if [ ! -f "$p" ]; then
        batch_files=0
        break
      fi
    done
    if [ "$batch_files" -eq 1 ]; then
      any_rule=$(printf '%s\n' "$rules" | awk '
        { i = index($0, "\t"); if (i) { printf "%s(%s)", (n++ ? "|" : ""), substr($0, i + 1) } }
      ') || any_rule=
      if [ -n "$any_rule" ]; then
        brc=0
        grep -a -q -E -e "$any_rule" -- "$@" 2>/dev/null || brc=$?
        [ "$brc" -eq 1 ] && exit 0
      fi
    fi
  fi
  for p in "$@"; do
    if [ -d "$p" ]; then
      # Each file reaches the screen as an ARGUMENT, never as a line of text.
      # `find -print` into a line-oriented reader splits a name carrying a
      # newline into pieces that resolve to nothing, so grep reads no file, says
      # nothing, and the walk reports clean over an unexamined credential — the
      # exact fail-open the --staged reader refuses (obs:ddd6d5b9). Handing the
      # names to `-exec` keeps them intact, so they can be screened rather than
      # merely refused.
      #
      # Prune .git: object files are compressed blobs the pattern screen cannot
      # read anyway, and walking them turns a repo-root screen into a crawl.
      : >"$work/walk.rc"
      # `/bin/sh "$0"`, not `"$0"`: running the script as a command needs the
      # executable bit, which is not the plugin's to rely on once a venture host
      # has copied the tree around — and losing it would break directory
      # screening entirely rather than degrading it.
      wrc=0
      # After a clean gitleaks pass each batch is cut down to the files holding
      # a NUL byte, plus any that cannot be read (the child refuses those), and
      # the child screens them with the built-in rules alone. A batch with no
      # NUL byte anywhere, every file read, is done in one pass; a failed cat
      # or tr counts as a NUL byte, so that batch goes file by file, where an
      # unreadable file is refused. cat's marker goes round tr on fd 3, since
      # tr keeps only NUL bytes and would delete it.
      walk_filter=''
      if [ "$gl_passed" -eq 1 ]; then
        # shellcheck disable=SC2016 # the child shell expands these, not this one
        walk_filter='if [ "$({ { cat -- "$@" || printf x >&3; } | { tr -dc "\000" || printf x; }; } 3>&1 | wc -c)" -eq 0 ]; then
            exit 0
          fi
          n=$#
          while [ "$n" -gt 0 ]; do
            f=$1
            shift
            n=$((n - 1))
            if [ ! -r "$f" ] || [ "$({ tr -dc "\000" <"$f" || printf x; } | wc -c)" -ne 0 ]; then
              set -- "$@" "$f"
            fi
          done
          [ "$#" -gt 0 ] || exit 0
          PLANWRIGHT_SECRET_SCREEN_TOOL=none
          export PLANWRIGHT_SECRET_SCREEN_TOOL
          '
      fi
      # shellcheck disable=SC2016 # the child shell expands these, not this one
      PLANWRIGHT_SECRET_SCREEN_STATUS="$work/walk.rc" \
        find "$p" -name .git -prune -o -type f -exec /bin/sh -c \
        "$walk_filter"'/bin/sh "$0" -- "$@" || printf "%s\n" "$?" >>"$PLANWRIGHT_SECRET_SCREEN_STATUS"' \
        "$self" {} + || wrc=$?
      # find's own status, which is about the WALK rather than the findings. A
      # subdirectory it cannot descend into is skipped silently as far as the
      # status file is concerned: no child ever runs for those paths, so nothing
      # is written, and an empty walk.rc is indistinguishable from a clean one.
      # The `|| printf` in the wrapper above means a child that finds something
      # still leaves find at 0, so a non-zero here is a traversal failure and
      # nothing else — the one reading this guard may never round down to clean.
      if [ "$wrc" -ne 0 ]; then
        printf '%s\n' "inception-secret-screen: could not walk all of $(sanitize_printable "$p" '(unprintable path)') (find exit $wrc); refusing to report on it" >&2
        exit 2
      fi
      # A child that could NOT screen outranks one that found something: the one
      # thing this guard may never do is let "not examined" read as a verdict,
      # in either direction.
      while IFS= read -r crc; do
        case $crc in
          '' | 1) [ -z "$crc" ] || found=1 ;;
          *)
            echo "inception-secret-screen: some content under the requested path could not be screened; refusing to report on it" >&2
            exit 2
            ;;
        esac
      done <"$work/walk.rc"
    elif [ -f "$p" ]; then
      screen_file "$p" "$p"
    else
      printf '%s\n' "inception-secret-screen: no such file or directory: $(sanitize_printable "$p" '(unprintable path)')" >&2
      exit 2
    fi
  done
fi

# Ordered before the findings check on purpose: a run that could not read
# everything it was asked to read has no clean verdict to give, and no confident
# one either. "Not examined" is its own answer and outranks both.
if [ "$unreadable" -ne 0 ]; then
  echo "inception-secret-screen: some requested content could not be screened; refusing to report on it" >&2
  exit 2
fi

if [ "$found" -ne 0 ]; then
  # A run spawned by the directory walk above is one batch of many, so it leaves
  # the closing summary to the parent that aggregated them; the findings
  # themselves are already on stderr either way.
  if [ -z "${PLANWRIGHT_SECRET_SCREEN_STATUS:-}" ]; then
    echo "inception-secret-screen: candidate secrets found (values redacted above)" >&2
  fi
  exit 1
fi
exit 0
