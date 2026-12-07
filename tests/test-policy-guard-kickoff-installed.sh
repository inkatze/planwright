#!/bin/bash
# Adversarial suite for scripts/policy-guard.sh: the kickoff sign-off push
# named by its installed literal path, the form doctrine/plugin-script-invocation.md
# fixes. The installed copy (the guard's own install, or a root Claude Code
# installed planwright at) is admitted wherever the plugin-root variable form
# is; a copy, a link or a path anywhere else stays refused.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
# shellcheck disable=SC2016 # the unexpanded $ forms are the inputs under test
unset CDPATH
unset PLANWRIGHT_WORKER_SCOPE PLANWRIGHT_WORKER_SESSION_RECORD
# shellcheck source=tests/lib/policy-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/policy-guard-harness.sh"
# shellcheck source=tests/lib/policy-guard-clones.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/policy-guard-clones.sh"

cp "$REAL_SCRIPTS/kickoff-spec-push.sh" "$S/"
K="$S/kickoff-spec-push.sh"
# A second root, as Claude Code's install record names one.
INST="$SANDBOX/inst"
mkdir -p "$INST/scripts"
cp "$REAL_SCRIPTS/kickoff-spec-push.sh" "$INST/scripts/"
cat >"$S/resolve-installed-roots.sh" <<EOF
#!/bin/sh
printf '%s\n' "$INST"
EOF

# kk <scope> <command> [cwd] [project dir] — a worker launched with <scope>.
kk() { PLANWRIGHT_WORKER_SCOPE=$1 pg worker "$2" "${3:-$SPEC}" "${4:-${3:-$SPEC}}"; }

echo "# the installed literal path is admitted where the variable form is"
kk kickoff-demo "$K demo"
expect defer "[worker, kickoff-demo] the kickoff push by its installed literal path defers to the script"
reads none "[worker, kickoff-demo] the literal-path kickoff push reads no knob"
kk kickoff-demo "\"$K\" demo"
expect defer "[worker, kickoff-demo] the quoted installed literal path defers"
kk kickoff-demo "sh $K demo"
expect defer "[worker, kickoff-demo] the shell-run installed literal path defers"
kk kickoff-demo "cd \"$SPEC\" && $K demo" "$UNIT"
expect defer "[worker, kickoff-demo] the installed literal path after a cd sure to run defers"
kk kickoff-demo "$INST/scripts/kickoff-spec-push.sh demo"
expect defer "[worker, kickoff-demo] the copy in a root Claude Code installed planwright at defers"
kk kickoff-demo '"$CLAUDE_PLUGIN_ROOT"/scripts/kickoff-spec-push.sh demo'
expect defer "[worker, kickoff-demo] the plugin-root variable form still defers"

echo "# the same refusals as the variable form"
kk kickoff-demo "$K demo" "$UNIT"
expect deny "[worker, kickoff-demo] the literal-path push on another branch denies"
kk kickoff-demo "$K other"
expect deny "[worker, kickoff-demo] the literal-path push naming another spec denies"
kk kickoff-demo "$K demo --force"
expect deny "[worker, kickoff-demo] the literal-path push with an extra argument denies"
kk kickoff-demo "$K"
expect deny "[worker, kickoff-demo] the literal-path push with no spec denies"
kk task-1 "$K demo"
expect deny "[worker, task-1] the literal-path push from a session that is not the kickoff denies"
PLANWRIGHT_WORKER_SCOPE=kickoff-demo pg tower "$K demo" "$SPEC" "$SPEC"
expect deny "[tower, kickoff-demo] the literal-path push at another tier denies"
kk kickoff-demo "$K demo && git status"
expect defer "[worker, kickoff-demo] the literal-path push chained with a read defers, as the variable form does"
kk kickoff-demo "$K demo && make test"
expect deny "[worker, kickoff-demo] the literal-path push beside a command that is no read denies"
kk kickoff-demo "$K demo && git push origin main"
expect deny "[worker, kickoff-demo] a chained push to main beside the literal-path push denies"
kk kickoff-demo "X=1 $K demo"
expect deny "[worker, kickoff-demo] the literal-path push with a variable assigned denies"
kk kickoff-demo "env $K demo"
expect deny "[worker, kickoff-demo] the literal-path push through a wrapper denies"
kk kickoff-demo "false && cd \"$SPEC\"; $K demo" "$UNIT"
expect deny "[worker, kickoff-demo] the literal-path push after a cd the shell may skip denies"

echo "# a path outside the installed root stays refused"
mkdir -p "$SPEC/scripts" "$SANDBOX/elsewhere/scripts" "$SANDBOX/linked/scripts"
cp "$K" "$SPEC/scripts/"
cp "$K" "$SANDBOX/elsewhere/scripts/"
kk kickoff-demo "$SPEC/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a copy inside the worktree, by its absolute path, denies"
reason_has 'installed' "[worker, kickoff-demo] the worktree-copy refusal names the installed path"
kk kickoff-demo 'scripts/kickoff-spec-push.sh demo'
expect deny "[worker, kickoff-demo] a relative path to the worktree copy denies"
kk kickoff-demo './scripts/kickoff-spec-push.sh demo'
expect deny "[worker, kickoff-demo] a dot-relative path to the worktree copy denies"
kk kickoff-demo "$SANDBOX/elsewhere/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a copy outside every installed root denies"
kk kickoff-demo '/opt/planwright/scripts/kickoff-spec-push.sh demo'
expect deny "[worker, kickoff-demo] a path that names no file denies"
kk kickoff-demo "sh $SANDBOX/elsewhere/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a shell-run copy outside every installed root denies"
ln -s "$K" "$SANDBOX/linked/scripts/kickoff-spec-push.sh"
kk kickoff-demo "$SANDBOX/linked/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a symbolic link to the installed script denies"
rm -f "$SANDBOX/linked/scripts/kickoff-spec-push.sh"
ln "$K" "$SANDBOX/linked/scripts/kickoff-spec-push.sh"
kk kickoff-demo "$SANDBOX/linked/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a second hard link to the installed script, in another directory, denies"
ln -s "$SANDBOX/elsewhere/scripts" "$S/linked-dir"
kk kickoff-demo "$S/linked-dir/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a path under the installed root that a linked directory takes to another copy denies"
rm -f "$S/linked-dir"
# A real file under that name, so the name itself is what refuses it. A
# case-insensitive filesystem already resolves the name to the script: copying
# over it, or removing it after, would take the script away.
upper="${K%/*}/KICKOFF-SPEC-PUSH.SH" made_upper=''
[ -e "$upper" ] || { cp "$K" "$upper" && made_upper=1; }
kk kickoff-demo "$upper demo"
expect deny "[worker, kickoff-demo] a file in the installed root under the script's name in another case denies"
[ -z "$made_upper" ] || rm -f "$upper"
kk kickoff-demo '"$ROOT"/scripts/kickoff-spec-push.sh demo'
expect deny "[worker, kickoff-demo] another variable root denies"
kk kickoff-demo "$S/\$X/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] an expansion inside the installed path denies"
kk kickoff-demo "$S/kickoff-spec-push.s? demo"
expect deny "[worker, kickoff-demo] a glob on the installed path denies"
rm -rf "${SPEC:?}/scripts" "$SANDBOX/elsewhere" "$SANDBOX/linked"

echo "# a root the install record cannot name admits nothing"
printf '#!/bin/sh\nexit 1\n' >"$S/resolve-installed-roots.sh"
kk kickoff-demo "$INST/scripts/kickoff-spec-push.sh demo"
expect deny "[worker, kickoff-demo] a root no install record names denies"
kk kickoff-demo "$K demo"
expect defer "[worker, kickoff-demo] the guard's own install still defers with no install record"

echo "# the refusal teaches the literal form"
kk kickoff-demo 'bash scripts/kickoff-spec-push.sh demo'
expect deny "[worker, kickoff-demo] a relative shell run denies"
reason_has '<installed root>/scripts/kickoff-spec-push[.]sh <spec>' "[worker, kickoff-demo] the unreadable-form refusal names the installed literal path"

no_gh_calls
finish
