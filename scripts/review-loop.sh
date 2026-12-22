#!/bin/sh
# review-loop.sh — the review loop the core decides (core-rewrite REQ-G1.1,
# REQ-G1.2, REQ-G1.10): it hands the call to `planwright review-loop`, which
# keeps the loop in the store, says which files and lens sets each pass
# reviews, runs the gates once at a pass's end, and ends the loop.
#
# Usage:
#   review-loop.sh start --base <rev> [--gate-file <file>]
#   review-loop.sh begin --loop <id>
#   review-loop.sh end --loop <id> [--new <count>]
#   review-loop.sh finish --loop <id> --outcome <word>
#
# Output: start prints `loop <id>` and `rule live` or `rule replaced` (the
#   polish skill's own rule, while the switch is off); begin prints
#   `pass <n>` with its `class <set>` and `file <path>` lines (a path
#   holding an unprintable character, or opening with `"`, Go-quoted), or
#   `stop <outcome>`; end prints `ended <n> applied|unchanged`, or
#   `gate failed <exit>`; finish prints `finished <outcome>`.
# Exit codes: 0 done; 1 a gate failed or a fault; 2 usage; 3 refused (a bad
#   base or gate file, or the loop's state); 69 no launcher beside this script.
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" review-loop "$@"
