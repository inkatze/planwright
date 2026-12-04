#!/bin/sh
# signed-commit-file.sh — commit one file to a branch through GitHub's API, so
# GitHub signs the commit. A commit pushed over git from a workflow is
# unsigned, which main's required-signatures rule refuses on a release PR.
#
# Usage: signed-commit-file.sh --repo <owner/name> --branch <branch>
#          --expect <oid> --file <path> --message <headline>
#   --expect  the branch head the commit goes on top of; the API refuses the
#             commit when the branch has moved off it
#   --file    a repo-relative path, read from the working directory and
#             committed under that same path
# Prints the new commit's oid on stdout. Needs gh with a token that writes
# contents (GH_TOKEN).
# Exit codes: 0 committed; 1 the API refused or failed; 2 usage; 3 the branch
# moved off --expect.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=signed-commit-file

usage() {
  printf '%s\n' "usage: $me --repo <owner/name> --branch <branch> --expect <oid> --file <path> --message <headline>" >&2
  exit 2
}

repo='' branch='' expect='' file='' message=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --repo) repo=$2 ;;
    --branch) branch=$2 ;;
    --expect) expect=$2 ;;
    --file) file=$2 ;;
    --message) message=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$repo" ] && [ -n "$branch" ] && [ -n "$expect" ] && [ -n "$file" ] && [ -n "$message" ] || usage
[ -f "$file" ] || {
  printf '%s\n' "$me: $file is not a file" >&2
  exit 2
}
case $expect in
  *[!0-9a-f]* | '') usage ;;
esac

scratch=$(mktemp -d "${TMPDIR:-/tmp}/signed-commit-file.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# shellcheck disable=SC2016 # $input is a GraphQL variable, not a shell one
query='mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid } }
}'
contents=$(base64 <"$file" | tr -d '\n') || exit 1
jq -n --arg query "$query" --arg repo "$repo" --arg branch "$branch" \
  --arg expect "$expect" --arg path "$file" --arg contents "$contents" \
  --arg message "$message" \
  '{query: $query, variables: {input: {
      branch: {repositoryNameWithOwner: $repo, branchName: $branch},
      expectedHeadOid: $expect,
      message: {headline: $message},
      fileChanges: {additions: [{path: $path, contents: $contents}]}}}}' \
  >"$scratch/request" || exit 1

if gh api graphql --input "$scratch/request" >"$scratch/response" 2>"$scratch/err"; then
  oid=$(jq -r '.data.createCommitOnBranch.commit.oid // empty' "$scratch/response") || oid=''
  case $oid in
    *[!0-9a-f]* | '') ;;
    *)
      printf '%s\n' "$oid"
      exit 0
      ;;
  esac
fi

cat "$scratch/err" >&2
jq -r '.errors[]?.message' "$scratch/response" >&2 || :
# A refused commit is read as the branch moving only when its head is no longer
# the one the commit was made on top of; any other refusal is a failure.
head=$(gh api "repos/$repo/git/ref/heads/$branch" --jq '.object.sha') || head=''
if [ -n "$head" ] && [ "$head" != "$expect" ]; then
  printf '%s\n' "$me: $branch moved off $expect to $head" >&2
  exit 3
fi
printf '%s\n' "$me: the commit to $branch was refused though the branch did not move" >&2
exit 1
