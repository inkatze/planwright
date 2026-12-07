#!/bin/sh
# scan-secrets.sh — gitleaks over this clone's git history, redacted so a found
# secret never lands in a log. Run from the repository's root.
#
# With PLANWRIGHT_SECRET_SCAN_RANGE unset or empty it walks every ref the clone
# holds. Set to one git revision range (`origin/main..HEAD`, or `HEAD` for
# everything the checkout descends from), it walks that range's commits only.
# CI sets it: its checkout fetches every branch, and a finding another branch
# carries says nothing about the commits under test. Either way gitleaks reads
# the checked-out tree's .gitleaksignore.
#
# gitleaks stops reading a walk git complains on and still exits 0 over what it
# had read, nothing at all when the complaint comes first. So a range is
# settled here before gitleaks runs: resolved to commit ids, counted and walked
# once, and refused when git says anything about it.
#
# Exit codes: 0 no finding; 1 gitleaks' own status, a finding included; 2
# nothing was scanned: gitleaks is missing, or the range starts with a dash,
# names no revision or no commit, or git resolves, counts or walks it with a
# complaint.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH
# A git hook runs with GIT_DIR set; the scan is of the checkout it runs in.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

me=scan-secrets
var=PLANWRIGHT_SECRET_SCAN_RANGE

# refuse <reason> [<git's complaint>]: the complaint may quote the range, which
# comes from outside, so it is printed stripped of control bytes. Octal ranges,
# not [:print:]: busybox tr reads a class as the letters it is spelled with.
refuse() {
  printf '%s\n' "$me: $1; nothing was scanned" >&2
  [ -z "${2:-}" ] || printf '%s\n' "$2" | tr -d '\000-\010\013-\037\177\200-\237' >&2
  exit 2
}

need_gitleaks() {
  command -v gitleaks >/dev/null 2>&1 || refuse "gitleaks is not installed"
}

range=${PLANWRIGHT_SECRET_SCAN_RANGE:-}
if [ -z "$range" ]; then
  need_gitleaks
  exec gitleaks detect --no-banner --redact --source .
fi

case $range in
  -*) refuse "$var starts with a dash, where git reads an option" ;;
esac

# git prints the commit ids a range names, an excluded one behind ^, and
# nothing for a word that is no revision. Anything else in its output is a
# complaint: a short name a tag shadows resolves to the tag with a warning only.
resolved=$(git rev-parse --revs-only "$range" 2>&1) || refuse "git does not resolve $var" "$resolved"
revs=
for rev in $resolved; do
  case ${rev#^} in
    '' | *[!0-9a-f]*) refuse "git does not resolve $var cleanly" "$resolved" ;;
  esac
  revs="$revs $rev"
done
[ -n "$revs" ] || refuse "$var names no revision of this clone"

# shellcheck disable=SC2086 # commit ids, split on purpose
count=$(git rev-list --count $revs -- 2>&1) || refuse "git cannot count the commits $var names" "$count"
case $count in
  '' | *[!0-9]*) refuse "git cannot count the commits $var names cleanly" "$count" ;;
  0) refuse "$var names no commit" ;;
esac

# The options are the ones gitleaks gives git when it chooses the walk itself,
# with the commit ids where it puts --all; --log-opts replaces them all, so
# leaving one out would scan less of each commit. --no-renames is the one
# addition: pairing renames only hides the lines a moved file keeps, and git
# warns when a commit moves more files than it will pair.
# tests/test-scan-secrets.sh compares the walks. The closing -- keeps a tracked
# file named like a commit id from making the walk ambiguous.
walk="--full-history --diff-filter=tuxdb --no-renames$revs --"

# shellcheck disable=SC2086 # options and commit ids, split on purpose
said=$(git log -p -U0 $walk 2>&1 >/dev/null) \
  && [ -z "$said" ] || refuse "git cannot walk $var cleanly" "$said"

need_gitleaks
printf '%s\n' "$me: $var is set, so only its $count commit(s) are scanned" >&2
exec gitleaks detect --no-banner --redact --source . --log-opts="$walk"
