# shellcheck shell=sh
# path_without <dir> <pattern>... — fill <dir> with links to every command on
# PATH whose name matches none of the case patterns, and print it: the PATH of
# a host missing those tools, on any host. The first of each name wins, as a
# PATH lookup would.
#
# One `ln` per PATH directory rather than per command: a PATH holds thousands
# of commands, and a launch for each was most of the calling suite's own work.
# Each directory's links land before the next directory is read, so the
# existence check still lets the earlier directory win.
path_without() {
  pwo_dir=$1
  shift
  mkdir -p -- "$pwo_dir" || return 1
  pwo_ifs=$IFS
  IFS=:
  for pwo_d in $PATH; do
    IFS=$pwo_ifs
    [ -d "$pwo_d" ] || continue
    # shellcheck disable=SC2016 # $0 and $@ belong to the inner shell
    for pwo_f in "$pwo_d"/*; do
      pwo_n=${pwo_f##*/}
      pwo_skip=''
      for pwo_p in "$@"; do
        # shellcheck disable=SC2254 # the arguments are patterns
        case $pwo_n in $pwo_p) pwo_skip=1 ;; esac
      done
      [ -z "$pwo_skip" ] && [ -x "$pwo_f" ] && [ ! -e "$pwo_dir/$pwo_n" ] && printf '%s\0' "$pwo_f"
    done | xargs -0 sh -c '[ "$#" -eq 0 ] || ln -s "$@" "$0"' "$pwo_dir"
  done
  IFS=$pwo_ifs
  printf '%s\n' "$pwo_dir"
}

# no_timeout_path <dir> — path_without timeout and gtimeout: the PATH of a
# host without coreutils (stock macOS).
no_timeout_path() {
  path_without "$1" timeout gtimeout
}
