# shellcheck shell=bash
# launch-rules-fixture.sh: a fleet home where the core's launch rules decide,
# for the tests of the scripts that ask them (sourced after hermetic-env.sh,
# never executed). The core is the one the suite runner staged.
#
#   rules_core            1 when no core built from this tree is staged
#   rules_installed <dir> that core as a plugin install under <dir> holds it:
#                         the core reads the operator's settings only from
#                         beside where it is installed. Sets rules_layer, the
#                         file they are in.
#   rules_live <fleet> <store dir>
#                         the rules decide in <fleet>: its mark stands, and a
#                         store that knows no switch does not lift them
#   rules_goals <list file> [<line>...]
#                         the operator's list and the setting that names it;
#                         with no line, no list and no setting
#   rules_plan <repo> <spec>
#                         a signed plan of two independent tasks, 1 and 2, and
#                         a third that depends on 1, with the kickoff brief its
#                         gate reads, committed on the branch <repo> stands on

unset CDPATH

rules_core() {
  [ -n "${PLANWRIGHT_TEST_CORE_RELEASE:-}" ] && [ -n "${PLANWRIGHT_TEST_CORE_HOME:-}" ]
}

rules_installed() {
  ri_data="$1/plugins/data/planwright-acme"
  rules_layer="$ri_data/overlay/planwright.yml"
  mkdir -p "$ri_data/core" "$ri_data/overlay" || return 1
  : >"$rules_layer" || return 1
  cp -R "$PLANWRIGHT_TEST_CORE_HOME/." "$ri_data/core/" || return 1
  export PLANWRIGHT_CORE_HOME="$ri_data/core"
  "$(dirname "${BASH_SOURCE[0]}")/../../libexec/planwright" --core-fetch >/dev/null 2>&1
}

rules_live() {
  mkdir -p -- "$1/mission-control" "$2" || return 1
  chmod -- 700 "$2" || return 1
  : >"$1/mission-control/launch-rules-live" || return 1
  export PLANWRIGHT_CORE_STORE="$2"
}

rules_plan() {
  rp_dir="$1/specs/$2"
  mkdir -p "$rp_dir" || return 1
  for rp_f in requirements design test-spec tasks; do
    printf '# %s %s\n\n**Status:** Ready\n**Format-version:** 2\n\nBody.\n' "$2" "$rp_f" >"$rp_dir/$rp_f.md" || return 1
  done
  printf '\n## Tasks\n\n### Task 1 — One\n\n- **Dependencies:** none\n- **Estimated effort:** 1 day\n\n### Task 2 — Two\n\n- **Dependencies:** none\n- **Estimated effort:** 1 day\n\n### Task 3 — Three\n\n- **Dependencies:** Task 1\n- **Estimated effort:** 1 day\n' \
    >>"$rp_dir/tasks.md"
  rp_anchor=$(cd -- "$1" && "$(dirname "${BASH_SOURCE[0]}")/../../scripts/spec-anchor.sh" "specs/$2") || return 1
  # shellcheck disable=SC2016 # literal backticks: the record format
  printf '# Kickoff brief\n\nClass: meaning\nLens-pass: section 8\nAnchor: `%s` — computed as\n`scripts/spec-anchor.sh specs/%s`\n' "$rp_anchor" "$2" \
    >"$rp_dir/kickoff-brief.md"
  git -C "$1" add "specs/$2" \
    && git -C "$1" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -m "plan $2"
}

rules_goals() {
  rg_list=$1
  shift
  rg_kept=$(sed '/^launch_goals_file:/d' "$rules_layer") || return 1
  {
    [ -z "$rg_kept" ] || printf '%s\n' "$rg_kept"
    [ "$#" -eq 0 ] || printf 'launch_goals_file: %s\n' "$rg_list"
  } >"$rules_layer" || return 1
  rm -f "$rg_list"
  [ "$#" -eq 0 ] || printf '%s\n' "$@" >"$rg_list"
}
