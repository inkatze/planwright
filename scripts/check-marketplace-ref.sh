#!/usr/bin/env bash
# check-marketplace-ref.sh — the marketplace entry for the repository's own
# plugin follows the release branch.
#
# A marketplace install takes whatever the entry's source names. A relative
# source, or a git source with no ref, delivers the default branch's latest
# commit under the released version number; an entry at the release branch
# (release-lib.sh's RL_RELEASE_BRANCH, which only scripts/release-publish.sh
# moves, and only to a tag it has pushed) delivers published releases alone.
#
# Reads .claude-plugin/plugin.json for the plugin's name and
# .claude-plugin/marketplace.json for its entries. Fails when the marketplace
# is not named for the plugin (the documented install is <plugin>@<plugin>,
# and the install smoke adds a scratch marketplace, not this one), when it
# has no entry for the plugin, or when any entry for it names no ref, a ref
# other than the release branch, or a commit pin (`sha`), which an install
# checks out in place of the ref.
#
# Usage: check-marketplace-ref.sh [<repo-dir>]
#   <repo-dir> defaults to the repository this script ships in.
#
# Exit codes: 0 clean; 1 a finding; 2 usage, or a manifest the check cannot
# read.
#
# Portable bash 3.2 / BSD tooling.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

prog=check-marketplace-ref
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh release-lib.sh; do
  if [ ! -r "$script_dir/$lib" ]; then
    printf '%s\n' "$prog: $lib is missing or unreadable (broken install)" >&2
    exit 2
  fi
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 2
# shellcheck source=scripts/release-lib.sh
. "$script_dir/release-lib.sh" || exit 2

die() {
  printf '%s\n' "$prog: $1" >&2
  exit 2
}

[ $# -le 1 ] || die "usage: check-marketplace-ref.sh [<repo-dir>]"
command -v jq >/dev/null 2>&1 || die "jq is required"
repo=${1:-$script_dir/..}
[ -d "$repo" ] || die "no such directory: $(sanitize_printable "$repo")"

plugin="$repo/.claude-plugin/plugin.json"
market="$repo/.claude-plugin/marketplace.json"
for f in "$plugin" "$market"; do
  [ -f "$f" ] && [ -r "$f" ] || die "missing or unreadable: $(sanitize_printable "$f")"
done
plugin_json=$(<"$plugin") || die "cannot read $(sanitize_printable "$plugin")"
market_json=$(<"$market") || die "cannot read $(sanitize_printable "$market")"

refs=$(rl_marketplace_own_refs "$plugin_json" "$market_json") \
  || die "cannot read the plugin's name and its marketplace entries from the manifests under $(sanitize_printable "$repo")/.claude-plugin"
name=$(jq -r '.name' <<<"$plugin_json")

findings=0
finding() {
  printf '%s\n' "$prog: $1" >&2
  findings=$((findings + 1))
}

market_name=$(jq -r '.name // "" | tostring' <<<"$market_json")
[ "$market_name" = "$name" ] \
  || finding "the marketplace is named '$(sanitize_printable "$market_name")', not '$(sanitize_printable "$name")', so the documented install '$(sanitize_printable "$name")@$(sanitize_printable "$name")' finds no marketplace"
[ -n "$refs" ] || finding "the marketplace has no entry for the plugin '$(sanitize_printable "$name")'"
while IFS=$'\t' read -r kind pin ref; do
  [ -n "$kind" ] || continue
  if [ "$pin" = pinned ]; then
    finding "the marketplace entry for '$(sanitize_printable "$name")' ($(sanitize_printable "$kind") source) pins a commit (\"sha\"), which an install checks out in place of its ref, so it never follows '$RL_RELEASE_BRANCH'; remove the \"sha\""
  elif [ "$kind" = relative ]; then
    finding "the marketplace entry for '$(sanitize_printable "$name")' (relative source) names no ref, so an install takes the tree the marketplace was added from; make its source a git source object (\"url\" or \"github\") with \"ref\": \"$RL_RELEASE_BRANCH\""
  elif [ -z "$ref" ]; then
    finding "the marketplace entry for '$(sanitize_printable "$name")' ($(sanitize_printable "$kind") source) names no ref, so an install takes the default branch's latest commit; give its source \"ref\": \"$RL_RELEASE_BRANCH\""
  elif [ "$ref" != "$RL_RELEASE_BRANCH" ]; then
    finding "the marketplace entry for '$(sanitize_printable "$name")' follows ref '$(sanitize_printable "$ref")', not '$RL_RELEASE_BRANCH', the one ref the release publish step moves"
  fi
done <<EOF
$refs
EOF

[ "$findings" -eq 0 ] || exit 1
printf '%s\n' "$prog: the marketplace entry for '$(sanitize_printable "$name")' follows '$RL_RELEASE_BRANCH'"
