#!/bin/sh
# core-fetch.sh — fetch and verify the planwright core executable again: the
# one repair command a hook blocked for want of a verified copy names, and,
# as `core-fetch.sh session-start`, the session-start hook that starts the
# same fetch behind the session and returns at once. Both run the launcher's
# own fetch (libexec/planwright --core-fetch), which needs no executable;
# docs/core-rewrite/delivery.md describes it.
#
# Usage: core-fetch.sh [session-start | --help]
# Exit codes: 0 a verified copy is installed (session-start: always 0);
#   69 the fetch or its verification failed, the reason on stderr; 2 usage.
case ${1-} in
  -h | --help)
    printf '%s\n' 'usage: core-fetch.sh [session-start | --help]' \
      'Fetch and verify the planwright core executable for the installed plugin version.' \
      'session-start: start that fetch in the background and return at once (the SessionStart hook).'
    exit 0
    ;;
esac
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || {
  [ "${1-}" = session-start ] && exit 0
  exit 69
}
case ${1-} in
  '') exec "$libexec/planwright" --core-fetch ;;
  session-start)
    [ $# -eq 1 ] || exit 0
    # A launcher that cannot run on this install at all (an unsupported
    # platform, a broken manifest) stays quiet here too; first use says why.
    "$libexec/planwright" --core-fetch --session-start </dev/null 2>/dev/null || :
    exit 0
    ;;
  *)
    printf '%s\n' 'usage: core-fetch.sh [session-start | --help]' >&2
    exit 2
    ;;
esac
