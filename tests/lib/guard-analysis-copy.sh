# shellcheck shell=bash
# guard-analysis-copy.sh — a copy of the command guards with their shape check
# (plain_command) turned off (sourced, never executed). The shape check sends
# most shell syntax to the prompt before the analysis's answer counts, so a
# suite about the analysis runs this copy; tests/test-command-guards-plain.sh
# runs the guards as shipped.
#
#   guard_without_plain <guard> <out>
#                        the guard's text with the check approving every line;
#                        exits 1 when the guard does not define it exactly once
#   guard_analysis_copy <root> <dir>
#                        a planwright root at <dir>, which must not exist, for
#                        a guard that reads the scripts and config beside it;
#                        a symlinked folder is copied, never written through
guard_without_plain() {
  [ ! "$1" -ef "$2" ] || {
    printf 'FAIL: the copy of %s is that file itself\n' "$1" >&2
    return 1
  }
  awk '
    { print }
    /^plain_command\(\) \{$/ { print "  return 0"; n++ }
    END { exit n != 1 }
  ' "$1" >"$2" || {
    printf 'FAIL: could not turn the shape check off in %s\n' "$1" >&2
    return 1
  }
}

guard_analysis_copy() {
  local g
  # not-a-lock: the copy must start from a folder that does not exist
  mkdir -- "$2" && cp -RH -- "$1/scripts" "$1/config" "$1/skills" "$1/doctrine" "$2/" || return 1
  for g in tower worker; do
    guard_without_plain "$1/scripts/$g-command-guard.sh" "$2/scripts/$g-command-guard.sh" || return 1
  done
}
