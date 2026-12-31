# shellcheck shell=bash
# shellcheck disable=SC2034,SC2119,SC2120,SC2154 # shared with the sourcing suite, both ways
# Shared fixture for the scripts/mc-usage.sh suites: one configured program
# (alpha) over the mission-control fixture, a CLI shim standing in for
# claude, the status-line mirror pinned to the scratch tree, and the helpers
# that write readings and run the watcher on the fixture's clock. The
# sourcing suite sets `here` and `repo_root` and defines fail() and ok()
# first, and may set `tether_owner` to a pid for the cleanup to kill.

# The fixture resolves paths through a cd in a command substitution.
unset CDPATH

for t in jq git; do
  command -v "$t" >/dev/null 2>&1 || {
    printf '%s\n' "FAIL: $t is required to run this suite" >&2
    exit 1
  }
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mc-usage.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
fleet="$tmp/fleet"
cleanup() {
  for d in "$fleet"/streamjson/*/; do
    [ -d "$d" ] || continue
    env PLANWRIGHT_FLEET_STATE_DIR="$fleet" /bin/sh "$repo_root/scripts/fleet-streamjson.sh" \
      stop "$(basename "$d")" --grace 1 >/dev/null 2>&1 || :
  done
  [ -z "${tether_owner:-}" ] || kill "$tether_owner" 2>/dev/null || :
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

# The status-line mirror the windows are read from, pinned to the scratch
# tree so a real one on the host never leaks in.
mirror="$tmp/rate-limits.json"
export PLANWRIGHT_USAGE_MIRROR="$mirror"

# The launcher needs the shipped defaults and profiles; the shim stands in
# for claude. A resumed session stays up reading its stdin, so a handover
# steered into it is recorded. Its supervisor holds that stdin open for as
# long as the shim runs, so the shim ends itself once SHIM_OWNER (this suite)
# is gone: a suite killed before its cleanup would otherwise leave the pair
# running for good.
reset_mc_fixture
write_mc_posture_pass
cp "$repo_root/config/defaults.yml" "$core/config/defaults.yml"
for p in worker tower mission-control; do
  cp "$repo_root/config/$p-settings.json" "$core/config/"
done
mkdir -p "$tmp/bin" "$tmp/shim" "$fleet"
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
printf '%s\n' "$*" >>"$SHIM_DIR/argv"
printf '%s\n' '{"type":"system","subtype":"init","session_id":"0b6f0c1e-1111-4222-8333-444455556666"}'
case " $* " in
  *" --resume "*)
    # The tether runs under an argv of its own: a subshell would keep the
    # shim's `claude -p ... --name` argv with the shim as its parent, which a
    # live keeper's orphan sweep on this host reads as an unsupervised worker.
    /bin/sh -c 'while kill -0 "$1"; do kill -0 "$2" || exit 0; sleep 1; done; kill "$2"' \
      mc-usage-shim-tether "$SHIM_OWNER" "$$" >/dev/null 2>&1 </dev/null &
    while IFS= read -r line; do printf '%s\n' "$line" >>"$SHIM_DIR/resumed-stdin"; done
    ;;
  *)
    IFS= read -r line || line=''
    # Before the line below, which a case waits for.
    ps -o pgid= -p "$$" >"$SHIM_DIR/first-pgid" 2>/dev/null
    printf '%s\n' "$line" >>"$SHIM_DIR/first-stdin"
    ;;
esac
exit 0
SHIM
chmod +x "$tmp/bin/claude"
export PATH="$tmp/bin:$PATH" SHIM_DIR="$tmp/shim" SHIM_OWNER=$$
write_tracked() { # write_tracked [<extra lines>]
  cat >"$tracked" <<EOF
mission_control_programs: [alpha]
program_alpha_repositories: [$repo]
program_alpha_spec_root: $repo
program_alpha_home: $tmp/mc-home/alpha
program_alpha_duties: [alpha-duty]
program_alpha_budget: {host_load: 1000000}
EOF
  [ -z "${1:-}" ] || printf '%s\n' "$1" >>"$tracked"
}
write_tracked

now=$(date +%s)
reset_at=$((now + 3600))
week_at=$((now + 86400))
# write_mirror <session pct> <weekly pct>: the mirror, its mtime pinned to
# the fixture's clock.
write_mirror() {
  printf '{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}\n' \
    "$1" "$reset_at" "$2" "$week_at" >"$mirror"
  # shell-gnu-only-flag: the BSD date -r form follows as the fallback
  TZ=UTC touch -t "$(date -u -d "@$now" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$now" +%Y%m%d%H%M.%S)" "$mirror"
}
watch() { mc_run mc-usage.sh watch --program alpha --now "$1"; }
# pin_mtime <file> <epoch>: the file's mtime set to the fixture's clock.
pin_mtime() {
  # shell-gnu-only-flag: the BSD date -r form follows as the fallback
  TZ=UTC touch -t "$(date -u -d "@$2" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$2" +%Y%m%d%H%M.%S)" "$1"
}

# poll_for <file> <needle>: wait up to ten seconds for a detached worker to
# write what the case checks.
poll_for() {
  pf_i=0
  while [ "$pf_i" -lt 100 ]; do
    grep -q -- "$2" "$1" 2>/dev/null && return 0
    sleep 0.1
    pf_i=$((pf_i + 1))
  done
  return 1
}
