#!/bin/sh
# ci-alpine-go.sh — the Alpine install smoke's Go setup, so the workflow step
# holds no logic of its own: install Alpine's go, which builds the core the
# step shims exec, and let the smoke user's go fetch the version core/go.mod
# names when Alpine's is older (Alpine's go defaults to GOTOOLCHAIN=local; a
# fetched toolchain is checked against the Go checksum database).
#
# Usage: ci-alpine-go.sh <smoke user>   (run as root, after the user exists)
# Exit codes: the failing command's own; 2 usage.
set -eu
if [ "$#" -ne 1 ]; then
  echo "usage: ci-alpine-go.sh <smoke user>" >&2
  exit 2
fi
apk add --no-cache go
su "$1" -c 'go env -w GOTOOLCHAIN=auto'
