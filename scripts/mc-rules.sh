#!/bin/sh
# planwright-core-shim: mc-rules
libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
exec "$libexec/planwright" mc-rules "$@"
