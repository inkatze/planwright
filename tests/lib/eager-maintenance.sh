# shellcheck shell=sh
# eager-maintenance.sh — make git's automatic maintenance certain to pack one
# fixture repository, for a suite that hides an object by deleting its loose
# file (sourced, never executed).
#
# Left alone, that maintenance decides from a sample (the loose objects whose
# id starts with 17), so a fixture that never turned it off loses its loose
# files on a rare run only, and the case that hides one then tests nothing.
# Armed, such a fixture is packed at its next commit on every run, and the
# suite's own check that the object is loose fails each time. A fixture that
# turns the maintenance off in its own configuration, as it must
# (maintenance.auto false, gc.auto 0), is untouched: its local values outrank
# the global file the arming writes to.
#
#   eager_maintenance_arm <repo> <scratch>
#       Arm <repo>, an existing repository, before the commits that should
#       trip the maintenance. <scratch> is a directory of the suite's own,
#       shared by every repository the suite arms. GIT_CONFIG_GLOBAL must
#       name a file of the suite's own: the arming appends to it, scoped to
#       <repo>, so no other repository in the suite is packed. Fails when it
#       cannot scope the configuration or place the sampled objects.

# The lowest threshold configuration can set still needs more than one object
# in the sampled directory, so two are written there; nothing refers to them,
# so a repack leaves them loose and every later commit trips it again.
eager_maintenance_arm() {
  case ${GIT_CONFIG_GLOBAL:-} in
    /*) ;;
    *) return 1 ;;
  esac
  mkdir -p "$2" || return 1
  if [ ! -s "$2/config" ]; then
    printf '[gc]\n\tauto = 1\n\tautoDetach = false\n[maintenance]\n\tauto = true\n\tautoDetach = false\n' \
      >"$2/config" || return 1
  fi
  _em_dir=$(git -C "$1" rev-parse --absolute-git-dir) || return 1
  # The bare pattern is the repository's own git directory; the one ending in
  # a slash is everything inside it, where its linked worktrees keep theirs.
  printf '[includeIf "gitdir:%s"]\n\tpath = %s\n[includeIf "gitdir:%s/"]\n\tpath = %s\n' \
    "$_em_dir" "$2/config" "$_em_dir" "$2/config" >>"$GIT_CONFIG_GLOBAL" || return 1
  # An append can succeed and still reach nothing (/dev/null, a file git does
  # not read as configuration), so the repository must now see the setting.
  case $(git -C "$1" config --show-origin --get gc.autoDetach) in
    "file:$2/config"*) ;;
    *) return 1 ;;
  esac
  _em_n=0
  [ -s "$2/seeds" ] || : >"$2/paths" || return 1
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
    [ "$(wc -l <"$2/found")" -lt 2 ] || mv "$2/found" "$2/seeds" || return 1
  done
  git -C "$1" hash-object -w --no-filters --stdin-paths <"$2/seeds" >"$2/written" || return 1
  while read -r _em_id; do
    case $_em_id in
      17*) ;;
      *) return 1 ;;
    esac
  done <"$2/written"
}
