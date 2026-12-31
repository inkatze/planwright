#!/bin/sh
# planwright-core-shim: step-record
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" step-record "$@"
