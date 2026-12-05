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
# Exit codes: 0 no finding; 1 gitleaks' own status for a finding, or for a
# scan it could not finish; 2 gitleaks is missing, or the range was refused:
# it could carry an option, does not resolve, or names no commit.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=scan-secrets

refuse() {
  printf '%s\n' "$me: $1" >&2
  exit 2
}

need_gitleaks() {
  command -v gitleaks >/dev/null 2>&1 || refuse "gitleaks is not installed, so nothing was scanned"
}

range=${PLANWRIGHT_SECRET_SCAN_RANGE:-}
if [ -z "$range" ]; then
  need_gitleaks
  exec gitleaks detect --no-banner --redact --source .
fi

# gitleaks splits --log-opts on spaces and hands each word to git log, so the
# range must be one word that cannot read as an option.
case $range in
  -* | *[!A-Za-z0-9._/@^~{}+-]*)
    refuse "PLANWRIGHT_SECRET_SCAN_RANGE is not a plain revision range, so nothing was scanned"
    ;;
esac
count=$(git rev-list --count "$range" -- 2>/dev/null) \
  || refuse "the range $range does not resolve in this clone, so nothing was scanned"
[ "$count" -gt 0 ] || refuse "the range $range names no commit, so nothing was scanned"

# The options are the ones gitleaks gives git when it chooses the walk itself,
# with the range where it puts --all; --log-opts replaces them all, so leaving
# one out would scan less of each commit. tests/test-scan-secrets.sh compares
# the two walks. The closing -- keeps a tracked file named like the range from
# making it ambiguous: git log then fails, and gitleaks passes a failed walk.
need_gitleaks
exec gitleaks detect --no-banner --redact --source . \
  --log-opts="--full-history --diff-filter=tuxdb $range --"
