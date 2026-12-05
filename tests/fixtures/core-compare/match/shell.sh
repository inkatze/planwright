#!/bin/sh
if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 2; fi
printf "got %s\n" "$*"
cat
