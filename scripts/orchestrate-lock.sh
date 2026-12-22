#!/bin/sh
# planwright-core-shim: orchestrate-lock
libexec=$(CDPATH='' cd -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" orchestrate-lock "$@"
