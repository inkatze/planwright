#!/bin/sh
# sandbox-launch.sh — put one launch under the sandbox profile, when it
# applies: the core_sandbox_launch setting is on and the profile's live
# switch is on for the launch's program (docs/core-rewrite/sandbox.md).
#
# Usage: sandbox-launch.sh --kind worker|mission-control --worktree <dir>
#          --scratch <dir> --settings <file> --state <dir> [--probe yes]
#
# The core renders the profile for the session's worktree and scratch,
# admits the launch or refuses it, logs which, and writes the launch's
# settings with the profile merged in under the state directory. The spool
# the session's step-record calls go through is made fresh inside the
# scratch, since the sandbox denies the session its records and the core's
# store and a record broker outside it writes them. The program is the one
# PLANWRIGHT_TOWER_ID names when a mission control made the launch
# (`mission-control:<program>`), whatever its --kind; any other launch has
# none, which only a switch on everywhere covers.
#
# --probe yes asks the same for a session that already runs, before a restart.
# The core logs its answer as it logs a launch's, so the log can hold an
# admission or a refusal that no launch followed.
#
# Output (exit 0), tab-separated: `settings <file>`, `spool <dir>`, then the
# core's `admitted <tier> <line>`.
# Exit: 0 under the profile; 3 not under it (the setting or the switch is
# off), nothing written; 1 refused (the core's reason on stderr); 2 usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH
me=sandbox-launch
script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
root=${script_dir%/*}

usage() {
  printf '%s\n' "usage: $me --kind worker|mission-control --worktree <dir> --scratch <dir> --settings <file> --state <dir> [--probe yes]" >&2
  exit 2
}

# --probe answers for a session that still runs: the same decision and the
# same settings file, under a --state of the caller's own, with the session's
# spool left alone.
kind='' worktree='' scratch='' settings='' state='' probe=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --kind) kind=$2 ;;
    --worktree) worktree=$2 ;;
    --scratch) scratch=$2 ;;
    --settings) settings=$2 ;;
    --state) state=$2 ;;
    --probe) probe=$2 ;;
    *) usage ;;
  esac
  shift 2
done
case $kind in worker | mission-control) ;; *) usage ;; esac
case $probe in '' | yes) ;; *) usage ;; esac
[ -n "$worktree" ] && [ -n "$settings" ] && [ -n "$state" ] || usage

# Read from the plugin's default and the operator's own overlay only: a
# worker writes its worktree's repo-tracked and machine-local files, and
# reading them would let it switch the sandbox off for its next launch. No
# variable a session's environment can set locates the default or the
# overlay: they are dropped, and the Claude directory the overlay lies under
# is the one this plugin is installed in. A copy outside a plugin cache finds
# no overlay, so the setting reads its default.
plugin_root=$(cd -- "$script_dir/.." && pwd -P)
case $plugin_root in
  */plugins/cache/*/planwright/*) set -- CLAUDE_DIR="${plugin_root%/plugins/cache/*}" ;;
  *) set -- -u CLAUDE_DIR ;;
esac
on=$(cd -- "$worktree" && env -u PLANWRIGHT_LOCAL_CONFIG -u PLANWRIGHT_CONFIG_DEFAULTS -u PLANWRIGHT_ADOPTER_OVERLAY \
  -u CLAUDE_PLUGIN_DATA -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u HOME "$@" PLANWRIGHT_REPO_ROOT=none \
  /bin/sh "$script_dir/resolve-config-knob.sh" \
  --key core_sandbox_launch --type enum --values 'off on' --fallback off --degrade off </dev/null) || on=off
[ "$on" = on ] || exit 3
# The scratch is where the session's TMPDIR points; the profile writes there.
if [ -z "$scratch" ]; then
  printf '%s\n' "$me: the launch has no scratch root, so the sandbox profile has nowhere for the session's temporary files" >&2
  exit 1
fi

program=''
case ${PLANWRIGHT_TOWER_ID:-} in
  mission-control:*) program=${PLANWRIGHT_TOWER_ID#mission-control:} ;;
esac

# A relaunch keeps its scratch, so an earlier session's requests are dropped
# with its spool, never answered for this one. A link there is removed, not
# followed. The spool is made before the core is asked, so an admission it
# logs is one the session can run under.
spool="$scratch/record-spool"
if [ -z "$probe" ]; then
  rm -rf -- "$spool"
  # not-a-lock: the spool was just removed, so a mkdir that fails cannot make it.
  if ! (umask 077 && mkdir -- "$spool"); then
    printf '%s\n' "$me: cannot make the record spool $spool" >&2
    exit 1
  fi
fi

out="$state/sandbox-settings.json"
rm -f -- "$out"
rc=0
admitted=$("$root/libexec/planwright" sandbox profile --kind "$kind" --program "$program" --worktree "$worktree" \
  --scratch "$scratch" --settings "$settings" --out "$out" --root "$root" </dev/null) || rc=$?
case $rc in
  0) ;;
  3)
    [ -n "$probe" ] || rm -rf -- "$spool"
    exit 3
    ;;
  *)
    [ -n "$probe" ] || rm -rf -- "$spool"
    printf '%s\n' "$me: the core refused the launch under the sandbox profile (exit $rc)" >&2
    exit 1
    ;;
esac
printf 'settings\t%s\nspool\t%s\n%s\n' "$out" "$spool" "$admitted"
