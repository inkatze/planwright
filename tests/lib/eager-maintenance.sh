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
# fails its loose-object check on every run, not a rare one; the packing stops
# at gc.autoPackLimit's all-into-one repack. Arm before the commits that should
# trip it. <scratch> is the suite's own directory, shared by every repository
# it arms; GIT_CONFIG_GLOBAL must name the suite's own file, which the arming
# appends to, scoped to <repo>. Fails when it cannot scope the configuration
# or place the sampled objects.
eager_maintenance_arm() {
  case ${GIT_CONFIG_GLOBAL:-} in
    /*) ;;
    *) return 1 ;;
  esac
  mkdir -p -- "$2" || return 1
  # The gc task is enabled and geometric-repack disabled by name, whatever the
  # strategy: the geometric strategy, git 2.54's default, runs no gc task, and
  # once its repack runs it packs the sampled objects away, disarming every
  # later commit.
  if [ ! -s "$2/config" ]; then
    cat >"$2/config" <<'EOF' || return 1
[gc]
  auto = 1
  autoDetach = false
[maintenance]
  auto = true
  autoDetach = false
[maintenance "gc"]
  enabled = true
[maintenance "geometric-repack"]
  enabled = false
[eagerMaintenance]
  armed = true
EOF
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
  # to them, so the gc task's incremental repack leaves them loose and each
  # later commit trips it again, until gc.autoPackLimit's all-into-one repack
  # packs them away.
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
