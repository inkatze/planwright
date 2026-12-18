# shellcheck shell=sh
# safety-hooks-lib.sh — reads the safety-hook list (core_safety_hooks) out of
# a defaults file (sourced, never executed). The launcher and
# check-safety-hooks.sh both read it here, so the list the check holds to
# every floor-gate declaration is the one a hook call with no core consults.

# pw_safety_hooks <defaults-file>: prints the list's names, space-separated,
# with quotes and a trailing comment dropped. Returns non-zero when the file
# cannot be read or carries no core_safety_hooks line.
pw_safety_hooks() {
  awk '
    /^core_safety_hooks:/ {
      v = $0; sub(/^core_safety_hooks:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); gsub(/"/, "", v)
      print v; found = 1; exit
    }
    END { exit !found }' "$1"
}
