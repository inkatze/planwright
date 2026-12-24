# group-speeds.awk: how fast each shard's runner was, shared by
# check-test-time.sh and refresh-test-group-speeds.sh so both measure alike.
# Input: version 2 timing reports, one per shard. ENVIRON["GS_DURATIONS"] is
# the duration table. A shard's speed is the median, over its files, of the
# measured time over the table's, so a few slower files do not move it. Files
# the table puts under a second are left out: their ratio is mostly noise.
# Prints per report: its position, its files, how many of them could be timed,
# how many the table does time, their summed seconds, and the speed or `-`.

function flush(  i, j, x, m) {
  for (i = 2; i <= timed; i++) {
    x = v[i]
    for (j = i - 1; j >= 1 && v[j] > x; j--) v[j + 1] = v[j]
    v[j + 1] = x
  }
  m = "-"
  if (timed) m = sprintf("%.6f", timed % 2 ? v[(timed + 1) / 2] : (v[timed / 2] + v[timed / 2 + 1]) / 2)
  printf "%d\t%d\t%d\t%d\t%.3f\t%s\n", k, files, wanted, timed, seconds, m
}

BEGIN {
  FS = "\t"
  table = ENVIRON["GS_DURATIONS"]
  while ((getline line < table) > 0) {
    if (line ~ /^#/ || split(line, f, "\t") != 2) continue
    if (f[2] ~ /^[0-9]+(\.[0-9]+)?$/) usual[f[1]] = f[2] + 0
  }
  close(table)
}
FNR == 1 {
  if (k) flush()
  k++
  files = wanted = timed = seconds = 0
}
$1 == "file" {
  files++
  seconds += $3
  if (($2 in usual) && usual[$2] < 1) next
  wanted++
  if ($2 in usual) v[++timed] = $3 / usual[$2]
}
END { if (k) flush() }
