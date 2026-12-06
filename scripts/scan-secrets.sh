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
# gitleaks passes (0 commits scanned, exit 0) whenever git complains on the
# walk, so a range is settled here first: resolved to commit ids, counted and
# walked once, and refused when git says anything about it.
#
# Exit codes: 0 no finding; 1 gitleaks' own status, a finding included; 2
# nothing was scanned: gitleaks is missing, or the range starts with a dash,
# names no revision or no commit, or git resolves or walks it with a
# complaint.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=scan-secrets

# refuse <reason> [<git's complaint>]: the complaint may quote the range, which
# comes from outside, so it is printed stripped to printable bytes.
refuse() {
  printf '%s\n' "$me: $1; nothing was scanned" >&2
  [ -z "${2:-}" ] || printf '%s\n' "$2" | tr -cd '[:print:]\n' >&2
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

var=PLANWRIGHT_SECRET_SCAN_RANGE
case $range in
  -*) refuse "$var starts with a dash, where git reads an option" ;;
esac

# A short name a tag shadows resolves to the tag, with a warning only.
said=$(git rev-parse --revs-only "$range" 2>&1 >/dev/null) \
  && [ -z "$said" ] || refuse "git does not resolve $var cleanly" "$said"
revs=
for rev in $(git rev-parse --revs-only "$range" 2>/dev/null); do
  case ${rev#^} in
    '' | *[!0-9a-f]*) refuse "$var resolves to something other than commit ids" ;;
  esac
  revs="$revs $rev"
done
[ -n "$revs" ] || refuse "$var names no revision of this clone"

# The options are the ones gitleaks gives git when it chooses the walk itself,
# with the commit ids where it puts --all; --log-opts replaces them all, so
# leaving one out would scan less of each commit. tests/test-scan-secrets.sh
# compares the walks. The closing -- keeps a tracked file named like a word
# from making it ambiguous.
walk="--full-history --diff-filter=tuxdb$revs --"

# shellcheck disable=SC2086 # the words are options and commit ids, split on purpose
count=$(git rev-list --count $revs -- 2>/dev/null) || count=0
[ "$count" -gt 0 ] || refuse "$var names no commit"

# shellcheck disable=SC2086
said=$(git log -p -U0 $walk 2>&1 >/dev/null) \
  && [ -z "$said" ] || refuse "git cannot walk $var cleanly" "$said"

need_gitleaks
printf '%s\n' "$me: scanning the $count commits $var names" >&2
exec gitleaks detect --no-banner --redact --source . --log-opts="$walk"
