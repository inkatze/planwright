# shellcheck shell=sh
# shellcheck disable=SC2034 # read by the scripts that source this
# registry-row-lib.sh: what a row of the worker registry is (sourced, never
# executed).

# ROW_KIND: the awk function kind(), what a worker's last row is: `absent`,
# `live`, `closed`, or `torn` for one with no time or scope or of a width the
# store never wrote. A torn row says neither that the worker runs nor that it
# is retired.
# shellcheck disable=SC2016 # an awk program: the $ names are awk's
ROW_KIND='
  function kind() {
    if (NF == 0) return "absent"
    if ($1 !~ /^[0-9]+$/ || length($1) > 18) return "torn"
    if ($3 !~ /^[A-Za-z0-9._=@:-]+$/ || $3 == "." || $3 == ".." || length($3) > 128) return "torn"
    if (NF == 8 && $8 == "closed") return "closed"
    return (NF == 3 || NF == 7 || NF == 9) ? "live" : "torn"
  }'
