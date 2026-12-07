#!/bin/sh
if [ $# -eq 0 ]; then
  echo "usage: core <word>..." >&2
  exit 2
fi
printf 'got %s\n' "$*"
while IFS= read -r l; do printf '%s\n' "$l"; done
