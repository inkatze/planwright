# shellcheck shell=sh
# core-shims.sh: what a suite needs around the scripts that are core shims
# (sourced, never executed).
#
#   stage_shell_bodies <dir>   put the shell bodies in the place of their shims
#                              in a copied scripts directory: <dir>, or
#                              <dir>/scripts. A copy has no libexec/ beside it,
#                              so a shim in it has no core to run; a suite that
#                              makes one tests the scripts around the shim.
#   without_core_notice        copy stdin to stdout less the launcher's notice
#                              that the runner's own core release is in use
stage_shell_bodies() {
  for _sb in "$1"/*-shell.sh "$1"/scripts/*-shell.sh; do
    [ -f "$_sb" ] || continue
    cp "$_sb" "${_sb%-shell.sh}.sh" || return 1
  done
}

without_core_notice() {
  awk '!/^planwright: WARNING: using the test-only fixture release /'
}
