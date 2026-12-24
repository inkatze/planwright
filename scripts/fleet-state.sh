#!/bin/sh
# planwright-core-shim: fleet-state
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" fleet-state "$@"
