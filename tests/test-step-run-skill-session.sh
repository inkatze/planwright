#!/bin/sh
# Tests for scripts/step-run.sh's in-session skill steps: a skill step whose
# row is in-session is timed by `begin` and recorded by `end --outcome`, so
# `/polish --nested` writes its own record and no worker sets a record's times
# by hand. The record carries the outcome the step reported, never one its
# head contradicts, and a `begin` start source that step-record.sh checks
# against the begin end claimed; each begin yields at most one record.
#
# Runs standalone under /bin/sh (the bash 3.2 / dash floor).
# shellcheck disable=SC2319 # each verdict judges the condition just before it
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
RUN="$repo_root/scripts/step-run.sh"
SR="$repo_root/scripts/step-record.sh"
SP="$repo_root/scripts/step-pool.sh"
TAB=$(printf '\t')

# shellcheck source=tests/lib/step-run-fixture.sh
. "$here/lib/step-run-fixture.sh"
for s in tidy deep; do
  mkdir -p "$tmp/claude/skills/$s"
  printf -- '---\nname: %s\ndescription: a fixture skill step\n---\n' "$s" >"$tmp/claude/skills/$s/SKILL.md"
done

# backdate <run> <point> <step>: move the pending begin's start two minutes
# and seven seconds back, so a fixture run clears the skill window floor
# without sleeping through it.
backdate() {
  _pf="$wt/.claude/steps/$1/runner-pending-$2-$3"
  _old=$(awk -F '\t' '$1 == "start" { print $2 }' "$_pf")
  _new=$(awk -v s="$_old" 'BEGIN {
    y = substr(s, 1, 4); mo = substr(s, 6, 2); d = substr(s, 9, 2)
    h = substr(s, 12, 2); mi = substr(s, 15, 2); se = substr(s, 18, 2)
    t = ((h * 60) + mi) * 60 + se - 127
    if (t < 0) { print "x"; exit }
    printf "%s-%s-%sT%02d:%02d:%02dZ\n", y, mo, d, int(t / 3600), int(t / 60) % 60, t % 60 }')
  [ "$_new" != x ] || return 1
  awk -F '\t' -v OFS='\t' -v n="$_new" '$1 == "start" { $2 = n } { print }' "$_pf" >"$_pf.new" && mv "$_pf.new" "$_pf"
}

commit_one() {
  printf '%s\n' "$1" >>"$wt/src/a.txt"
  git -C "$wt" commit -q -am "fix: $1"
}

step_recs() { # <run> <point>: the step records' paths
  recs "$1" "$2" | awk -F '\t' '$1 == "record" && $2 ~ /-step-/ { print $2 }'
}

field() { # <record path relative to wt> <key>
  awk -F '\t' -v k="$2" '$1 == k { print $2; exit }' "$wt/$1"
}

# --- an in-session skill step that changed the branch records applied ----------
fresh
catalog "tidy|kind: skill|target: tidy|hosting: in-session|args: --nested"
config 'steps_convergence: [tidy]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >"$tmp/rows" 2>"$tmp/err"
grep -q "^run${TAB}tidy${TAB}" "$tmp/rows"
verdict $? "the fixture skill step resolves in-session" "rows: $(cat "$tmp/rows" "$tmp/err")"
h0=$(head_of)
srun begin --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 0 ] && grep -q "^begun${TAB}[0-9T:-]*Z${TAB}in-session${TAB}-$" "$tmp/out" \
  && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "begin times an in-session skill step with no owner and keeps it pending" \
  "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
backdate "$r" convergence tidy || fail "the fixture could not backdate the begin"
commit_one applied-change
printf 'converged after one iteration\n' >"$tmp/handoff"
srun end --run "$r" --point convergence --step tidy --outcome applied --output "$tmp/handoff" >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 0 ] && grep -q "^applied${TAB}" "$tmp/out"
verdict $? "end --outcome applied records the step and exits 0" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
step_recs "$r" convergence >"$tmp/l"
[ "$(wc -l <"$tmp/l" | tr -d ' ')" -eq 1 ]
verdict $? "exactly one step record lands for the convergence point" "records: $(cat "$tmp/l")"
rp=$(sed -n 1p "$tmp/l")
[ "$(field "$rp" run)" = "$r" ] && [ "$(field "$rp" kind)" = skill ] && [ "$(field "$rp" outcome)" = applied ] \
  && [ "$(field "$rp" hosting)" = in-session ] && [ "$(field "$rp" backend)" = in-session ] \
  && [ "$(field "$rp" start-source)" = begin ] && [ "$(field "$rp" head)" = "$h0" ] \
  && [ "$(field "$rp" end-head)" = "$(head_of)" ] && [ "$(field "$rp" target)" = tidy ]
verdict $? "the record is the run's applied in-session skill record, timed by begin" "record: $(cat "$wt/$rp")"
[ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "end clears the pending begin" "pending left"
[ ! -e "$wt/.claude/steps/$r/runner-claimed-convergence-tidy" ]
verdict $? "and leaves no claim behind" "claim left"
srun end --run "$r" --point convergence --step tidy --outcome applied >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ "$(step_recs "$r" convergence | wc -l | tr -d ' ')" -eq 1 ]
verdict $? "a second end of the same begin is refused and stores nothing" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
[ -z "$(sr untrue)" ]
verdict $? "the stored record passes the step-record truth check" "untrue: $(sr untrue)"
grep -q 'converged after one iteration' "$wt/$rp"
verdict $? "the record's excerpt carries the step's handoff" "record: $(cat "$wt/$rp")"
point_done "$r" convergence
[ "$(recs "$r" convergence | awk -F '\t' '$1 == "record" && $2 ~ /-done-/' | wc -l | tr -d ' ')" -eq 1 ]
verdict $? "the point's completion follows its one step record" "records: $(recs "$r" convergence)"

# --- a halted run records halted, whatever moved, and exits 1 ------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
commit_one capped-change
srun end --run "$r" --point convergence --step tidy --outcome halted >"$tmp/out" 2>"$tmp/err"
rc=$?
rp=$(step_recs "$r" convergence)
[ "$rc" -eq 1 ] && grep -q "^halted${TAB}" "$tmp/out" && [ "$(field "$rp" outcome)" = halted ]
verdict $? "a run halted on a queued spec fork records halted and exits 1" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- a failed run records failed ----------------------------------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
rp=$(step_recs "$r" convergence)
[ "$rc" -eq 1 ] && [ "$(field "$rp" outcome)" = failed ]
verdict $? "a safety stop records failed and exits 1" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- an outcome the head contradicts is refused, and the begin is spent ---------
spent() { # <run>: neither a pending begin nor a claim of tidy is left
  [ ! -e "$wt/.claude/steps/$1/runner-pending-convergence-tidy" ] \
    && [ ! -e "$wt/.claude/steps/$1/runner-claimed-convergence-tidy" ]
}
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
backdate "$r" convergence tidy || fail "the fixture could not backdate the begin"
commit_one moved
srun end --run "$r" --point convergence --step tidy --outcome passed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ] && spent "$r"
verdict $? "passed over a moved head is refused with exit 2 and spends the begin" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --outcome applied >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ]
verdict $? "so no retry with another outcome follows it" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- a run that never reached the floor cannot pass -----------------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step tidy --outcome passed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ] && spent "$r"
verdict $? "a skill step ended at once is refused by the window floor" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- the verbs keep to their kinds -------------------------------------------
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "a second begin before end is refused" "out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --exit 0 >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ] \
  && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "end --exit is refused for a skill step before it spends the begin" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 1 ] && [ "$(field "$(step_recs "$r" convergence)" outcome)" = failed ] && spent "$r"
verdict $? "a begin left open is closed at once with end --outcome failed" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step tidy --owner "$(owner)" >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && spent "$r"
verdict $? "a skill begin refuses a slot owner" "out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --outcome skipped >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "end --outcome takes only passed, applied, halted or failed" "out=$(cat "$tmp/out" "$tmp/err")"
srun command --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "command still refuses a skill step" "out=$(cat "$tmp/out" "$tmp/err")"
catalog "tidy|kind: skill|target: tidy|hosting: in-session|args: --nested" \
  "lint|kind: command|target: $bin/check.sh|hosting: in-session"
config 'steps_convergence: [tidy, lint]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step lint --owner "$(owner)" >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step lint --outcome passed >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "end --outcome is refused for a command step" "out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step tidy --owner "$(owner)" --backend runner >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "a skill begin refuses a backend: an in-session step runs none" "out=$(cat "$tmp/out" "$tmp/err")"

# --- a claim another end holds, or a killed one left, blocks begin and end ------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
cl="$wt/.claude/steps/$r/runner-claimed-convergence-tidy"
printf 'held\n' >"$cl"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ] && grep -q 'is claimed' "$tmp/err" \
  && grep -qF "$cl" "$tmp/err" && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ] && [ "$(cat "$cl")" = held ]
verdict $? "end refuses a begin another end has claimed, spending and storing nothing" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy"
srun begin --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ] && grep -q 'is claimed' "$tmp/err" \
  && grep -qF "$cl" "$tmp/err"
verdict $? "begin refuses while a leftover claim would block its end" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$cl"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
mkdir "$tmp/claimdir"
ln -s "$tmp/claimdir" "$cl"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(ls "$tmp/claimdir")" ] && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ] \
  && grep -q 'is claimed' "$tmp/err" && grep -qF "$cl" "$tmp/err"
# The check before the link refuses this; `ln -n` covers only a symlink
# planted between that check and the link, which no test reaches.
verdict $? "a symlink at the claim refuses end before anything is linked into it" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$cl" "$wt/.claude/steps/$r/runner-pending-convergence-tidy"
ln -s "$tmp/no-such-claim" "$cl"
srun begin --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ] && grep -q 'is claimed' "$tmp/err" \
  && grep -qF "$cl" "$tmp/err"
verdict $? "begin refuses a dangling symlink at the claim" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$cl"
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
pf="$wt/.claude/steps/$r/runner-pending-convergence-tidy"
printf 'state\tnone\nkind\tprompt\n' >"$pf"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 4 ] && grep -qF "remove $pf" "$tmp/err" && [ -f "$pf" ] && [ -z "$(step_recs "$r" convergence)" ] \
  && [ ! -e "$wt/.claude/steps/$r/runner-claimed-convergence-tidy" ]
verdict $? "a pending begin of a kind end does not record names itself for removal by hand" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$pf"

# --- a refusal naming a claim or pending path prints no control bytes ----------
esc=$(printf '\033')
fresh
mv "$wt" "$tmp/wt-esc${esc}[31m"
wt="$tmp/wt-esc${esc}[31m"
catalog "tidy|kind: skill|target: tidy|hosting: in-session|args: --nested"
config 'steps_convergence: [tidy]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
printf 'held\n' >"$wt/.claude/steps/$r/runner-claimed-convergence-tidy"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && grep -q 'is claimed' "$tmp/err" && ! grep -q "$esc" "$tmp/err" \
  && grep -qF "wt-esc[31m/.claude/steps/$r/runner-claimed-convergence-tidy" "$tmp/err"
verdict $? "a claim refusal strips control bytes from the claim's path" "rc=$rc err=$(od -c "$tmp/err" | head -5)"
rm -f "$wt/.claude/steps/$r/runner-claimed-convergence-tidy"
printf 'state\tnone\nkind\tprompt\n' >"$wt/.claude/steps/$r/runner-pending-convergence-tidy"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 4 ] && ! grep -q "$esc" "$tmp/err" && grep -qF "wt-esc[31m/.claude/steps/$r/runner-pending-convergence-tidy" "$tmp/err"
verdict $? "so does the refusal naming a pending begin of an unrecorded kind" "rc=$rc err=$(od -c "$tmp/err" | head -5)"
# An rm that cannot remove the pending begin, or then the claim, prints its
# own error naming the raw path, as a real one does.
rm -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy"
mkdir -p "$tmp/rmstub"
real_rm=$(command -v rm)
rm_stub() { # <file-name pattern the stub refuses to remove>
  cat >"$tmp/rmstub/rm" <<STUB
#!/bin/sh
for a in "\$@"; do
  case \$a in *$1*) printf "rm: cannot remove '%s': Operation not permitted\\n" "\$a" >&2; exit 1 ;; esac
done
exec "$real_rm" "\$@"
STUB
  chmod +x "$tmp/rmstub/rm"
}
# stubbed_end <stub dir>: end the step with the stub dir first in PATH, in a
# subshell so the PATH assignment cannot outlive the call.
stubbed_end() {
  (PATH="$1:$PATH" srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err")
}
for pat in runner-pending- runner-claimed- runner-; do
  rm_stub "$pat"
  srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
  stubbed_end "$tmp/rmstub"
  rc=$?
  [ "$rc" -eq 4 ] && ! grep -q "$esc" "$tmp/err" && grep -qF "wt-esc[31m/.claude/steps/$r/$pat" "$tmp/err" \
    && grep -q 'Operation not permitted' "$tmp/err"
  verdict $? "an rm refusing the $pat file prints its error with no control bytes" "rc=$rc err=$(od -c "$tmp/err" | head -8)"
  case $pat in
    runner-)
      grep -q 'cannot spend the pending begin' "$tmp/err" \
        && grep -qF "warning: the claim $tmp/wt-esc[31m/.claude/steps/$r/runner-claimed-convergence-tidy could not be removed" "$tmp/err"
      verdict $? "and the claim left behind at exit is a warning with no control bytes" "err=$(cat "$tmp/err")"
      ;;
  esac
  "$real_rm" -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" "$wt/.claude/steps/$r/runner-claimed-convergence-tidy"
  r=$(sr new-run)
  srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
done
# An ln that cannot take the claim: its error joins the refusal, stripped.
mkdir -p "$tmp/lnstub"
cat >"$tmp/lnstub/ln" <<'STUB'
#!/bin/sh
for a in "$@"; do last=$a; done
printf "ln: failed to create hard link '%s': Operation not permitted\n" "$last" >&2
exit 1
STUB
chmod +x "$tmp/lnstub/ln"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
stubbed_end "$tmp/lnstub"
rc=$?
[ "$rc" -eq 2 ] && grep -q 'could not be claimed' "$tmp/err" && grep -q 'Operation not permitted' "$tmp/err" \
  && ! grep -q "$esc" "$tmp/err" && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "a claim ln refuses is a refusal carrying ln's error with no control bytes, the begin kept" "rc=$rc err=$(od -c "$tmp/err" | head -8)"
"$real_rm" -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy"

# --- only an in-session skill row takes begin and end --------------------------
fresh
catalog "deep|kind: skill|target: deep|hosting: isolated|args: --nested" \
  "ask|kind: prompt|target: summarise the branch|hosting: in-session"
config 'steps_convergence: [deep, ask]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step deep >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-deep" ]
verdict $? "begin refuses an isolated skill step: its own session records it" "out=$(cat "$tmp/out" "$tmp/err")"
grep -q 'step-record.sh begin before the launch' "$tmp/err"
verdict $? "that refusal sends its caller to the recorder's own begin" "out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step deep --degraded stream-json-persistent >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-deep" ]
verdict $? "begin takes no --degraded: a degraded run is recorded through step-record.sh" "out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step ask >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-ask" ]
verdict $? "begin refuses a prompt step, which no window floor or events audit covers" "out=$(cat "$tmp/out" "$tmp/err")"
grep -q 'step-record.sh begin before it runs' "$tmp/err"
verdict $? "the prompt step's refusal does too" "out=$(cat "$tmp/out" "$tmp/err")"

# --- a hand write cannot claim a begin it never had ---------------------------
r=$(sr new-run)
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
h=$(head_of)
bw() { # <kind>: a hand write naming a begin start source
  sr write --run "$r" --point convergence --step deep --kind "$1" --target deep --hosting in-session \
    --backend in-session --head "$h" --start "$now" --start-source begin --outcome failed >"$tmp/out" 2>"$tmp/err"
}
bw skill
[ "$?" -eq 2 ] && grep -q -- '--start-source' "$tmp/err"
verdict $? "step-record refuses a begin start source with no claimed begin" "out=$(cat "$tmp/out" "$tmp/err")"
mkdir -p "$wt/.claude/steps/$r"
printf 'state\tnone\nkind\tskill\nstart\t%s\nhead\t%s\n' "$now" "$h" >"$wt/.claude/steps/$r/runner-pending-convergence-deep"
bw skill
[ "$?" -eq 2 ] && grep -q -- '--start-source' "$tmp/err"
verdict $? "nor does a begin still pending count before an end claims it" "out=$(cat "$tmp/out" "$tmp/err")"
mv "$wt/.claude/steps/$r/runner-pending-convergence-deep" "$wt/.claude/steps/$r/runner-claimed-convergence-deep"
bw prompt
[ "$?" -eq 2 ] && grep -q "claimed begin's kind" "$tmp/err"
verdict $? "a claimed begin binds the record's kind" "out=$(cat "$tmp/out" "$tmp/err")"
printf 'state\tnone\nkind\tskill\nstart\t%s\nhead\t%s\n' "$now" 0000000000000000000000000000000000000000 \
  >"$wt/.claude/steps/$r/runner-claimed-convergence-deep"
bw skill
[ "$?" -eq 2 ] && grep -q "claimed begin's head" "$tmp/err"
verdict $? "and its head" "out=$(cat "$tmp/out" "$tmp/err")"
printf 'state\tnone\nkind\tskill\nstart\t%s\nhead\t%s\n' 2000-01-01T00:00:00Z "$h" \
  >"$wt/.claude/steps/$r/runner-claimed-convergence-deep"
bw skill
[ "$?" -eq 2 ] && grep -q "claimed begin's start" "$tmp/err"
verdict $? "and its start" "out=$(cat "$tmp/out" "$tmp/err")"
printf 'state\tnone\nkind\tskill\nstart\t%s\nhead\t%s\n' "$now" "$h" >"$tmp/claim-target"
rm -f "$wt/.claude/steps/$r/runner-claimed-convergence-deep"
ln -s "$tmp/claim-target" "$wt/.claude/steps/$r/runner-claimed-convergence-deep"
bw skill
[ "$?" -eq 2 ] && grep -q -- '--start-source' "$tmp/err"
verdict $? "a claimed begin that is a symlink counts as none" "out=$(cat "$tmp/out" "$tmp/err")"
rm -f "$wt/.claude/steps/$r/runner-claimed-convergence-deep"

# --- the skills say who records the in-session run ------------------------------
polish="$repo_root/skills/polish/SKILL.md"
grep -q 'scripts/step-run.sh begin --run <run>' "$polish" \
  && grep -q -- '--outcome <outcome>' "$polish" \
  && grep -q 'every other safety stop, the iteration cap or one the parent' "$polish" \
  && grep -q 'A refused .end. spends the begin' "$polish" \
  && ! grep -q -- '--degraded' "$polish" \
  && grep -q "The point's completion record" "$polish"
verdict $? "/polish --step-run records itself through begin and end, a capped run failed" "polish text"
grep -q '/polish --nested --step-run <run>` itself' "$repo_root/skills/execute-task/SKILL.md"
verdict $? "/execute-task hands /polish the run instead of writing its record by hand" "execute-task text"

[ "$failures" -eq 0 ] || {
  printf '%s failure(s)\n' "$failures" >&2
  exit 1
}
echo "all step-run skill-session tests passed"
