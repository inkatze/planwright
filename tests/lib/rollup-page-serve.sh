#!/bin/sh
# rollup-page-serve.sh <dir> <gh argv...>: answer one of
# scripts/read-check-rollup.sh's page reads from the pages
# tests/lib/rollup-pages.sh wrote in <dir>, as a gh stub's `api graphql`
# branch. No `after` cursor reads page 1; cursor c<n> reads page n+1. A
# rollup-page-<n>.fail marker, or a page that is not there, fails the read as
# gh does.
dir=$1
shift
n=1
for a in "$@"; do
  case $a in
    after=c*) n=$((${a#after=c} + 1)) ;;
  esac
done
if [ -e "$dir/rollup-page-$n.fail" ] || [ ! -f "$dir/rollup-page-$n.json" ]; then
  echo 'HTTP 502: Bad Gateway' >&2
  exit 1
fi
cat "$dir/rollup-page-$n.json"
