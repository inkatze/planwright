# shellcheck shell=sh
# core-shims.sh: what a suite needs around the scripts that are core shims
# (sourced, never executed).
#
#   stage_shell_bodies <dir>   put the shell bodies in the place of their shims
#                              in a copied scripts directory: <dir>, or
#                              <dir>/scripts. A copy has no libexec/ beside it,
#                              so a shim in it has no core to run; a suite that
#                              makes one tests the scripts around the shim.
#   inherited_planwright_names print the caller's PLANWRIGHT_* names, the core's own
#                              left out, for a suite that clears the rest
#   without_core_notice        copy stdin to stdout less the launcher's notice
#                              that the runner's own core release is in use
#   only_core_notice <file>    succeed when <file> holds nothing but that notice,
#                              and fail when it cannot be read
stage_shell_bodies() {
  for _sb in "$1"/*-shell.sh "$1"/scripts/*-shell.sh; do
    [ -f "$_sb" ] || continue
    cp "$_sb" "${_sb%-shell.sh}.sh" || return 1
  done
}

_core_notice='^planwright: WARNING: using the test-only fixture release '
without_core_notice() {
  awk -v notice="$_core_notice" '$0 !~ notice'
}

only_core_notice() {
  awk -v notice="$_core_notice" '$0 !~ notice { more = 1 } END { exit more }' "$1"
}

# inherited_planwright_names: every PLANWRIGHT_* variable the caller exports,
# one name a line, less the ones that point a shim at the runner's core. A
# suite that clears the rest and runs a shim without these would reach the
# published core.
inherited_planwright_names() {
  env | sed -n 's/^\(PLANWRIGHT_[A-Za-z0-9_]*\)=.*/\1/p' \
    | grep -vxE 'PLANWRIGHT_CORE_(FIXTURE_RELEASE|FIXTURE_OPT_IN|HOME)'
}
