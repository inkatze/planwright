# shellcheck shell=sh
# eager-maintenance.sh — keep a fixture's loose objects loose, and prove it,
# for a suite that hides an object by deleting its loose file (sourced, never
# executed). Git's automatic maintenance packs loose objects once a sampled
# count of them (those whose id starts with 17, which varies with each run's
# commit ids) crosses a threshold, so a fixture that leaves it on loses its
# loose files on a rare run only, and the case that hides one tests nothing.

# eager_maintenance_off <repo>: turn the maintenance off in <repo>'s own
# configuration, which outranks the global file the arming writes to.
eager_maintenance_off() {
  git -C "$1" config maintenance.auto false && git -C "$1" config gc.auto 0
}

# eager_maintenance_arm <repo> <scratch>: make the maintenance pack <repo> at
# every commit unless eager_maintenance_off ran there, so a fixture missing it
# fails its loose-object check on every run, not a rare one. Arm before the
# commits that should trip it. <scratch> is the suite's own directory, shared
# by every repository it arms; GIT_CONFIG_GLOBAL must name the suite's own
# file, which the arming appends to, scoped to <repo>. Fails when it cannot
# scope the configuration or place the sampled objects.
eager_maintenance_arm() {
  case ${GIT_CONFIG_GLOBAL:-} in
    /*) ;;
    *) return 1 ;;
  esac
  mkdir -p -- "$2" || return 1
  # The tasks are named, not left to the strategy: the geometric one git 2.54
  # made the default leaves the gc task out, and its own repack would pack the
  # sampled objects away at the first commit, disarming every later one.
  if [ ! -s "$2/config" ]; then
    printf '[gc]\n\tauto = 1\n\tautoDetach = false\n[maintenance]\n\tauto = true\n\tautoDetach = false\n[maintenance "gc"]\n\tenabled = true\n[maintenance "geometric-repack"]\n\tenabled = false\n[eagerMaintenance]\n\tarmed = true\n' \
      >"$2/config" || return 1
  fi
  _em_dir=$(git -C "$1" rev-parse --absolute-git-dir) || return 1
  # The bare pattern is the repository's own git directory; the one ending in
  # a slash is everything inside it, where its linked worktrees keep theirs.
  printf '[includeIf "gitdir:%s"]\n\tpath = %s\n[includeIf "gitdir:%s/"]\n\tpath = %s\n' \
    "$_em_dir" "$2/config" "$_em_dir" "$2/config" >>"$GIT_CONFIG_GLOBAL" || return 1
  # An append can succeed and still reach nothing (/dev/null, a file git does
  # not read as configuration), so the repository must now see the marker
  # only the scratch configuration sets.
  [ "$(git -C "$1" config --get eagerMaintenance.armed)" = true ] || return 1
  # A search that stopped partway left its list behind, and the numbering
  # restarts, so the list must too.
  [ -s "$2/seeds" ] || : >"$2/paths" || return 1
  _em_n=0
  # The lowest threshold configuration can set still needs more than one
  # object in the sampled directory, so two are written there; nothing refers
  # to them, so a repack leaves them loose and every later commit trips it
  # again.
  while [ ! -s "$2/seeds" ]; do
    [ "$_em_n" -lt 8192 ] || return 1
    _em_stop=$((_em_n + 1024))
    while [ "$_em_n" -lt "$_em_stop" ]; do
      _em_n=$((_em_n + 1))
      printf '%s\n' "$_em_n" >"$2/$_em_n" || return 1
      printf '%s\n' "$2/$_em_n" >>"$2/paths" || return 1
    done
    git -C "$1" hash-object --no-filters --stdin-paths <"$2/paths" >"$2/ids" || return 1
    paste "$2/ids" "$2/paths" | awk -F '\t' '$1 ~ /^17/ { print $2 }' | head -n 2 >"$2/found" || return 1
    [ "$(wc -l <"$2/found")" -lt 2 ] || mv -- "$2/found" "$2/seeds" || return 1
  done
  git -C "$1" hash-object -w --no-filters --stdin-paths <"$2/seeds" >"$2/written" || return 1
  while read -r _em_id; do
    case $_em_id in
      17*) ;;
      *) return 1 ;;
    esac
  done <"$2/written"
}
