#!/bin/bash
# Tests for scripts/worker-command-guard.sh: recursive readers over a directory
# that holds secrets always defer, whatever the tool, its flags and the path's
# spelling, and so do reads of runtime secrets and shadow backups, and
# recursive reads of a mounted volume's root (a project below it is allowed).
# Plain reads of system and process files sit beside them, with the allows the
# worker workflow needs.
# Split from the secrets suite to keep each file inside its time budget. All
# suites source tests/lib/worker-command-guard-harness.sh, which states the
# contract.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"

# The harness pins HOME to $SANDBOX/no-home. The directories exist so a path
# the guard resolves (a symlink into them) can be entered.
H=$SANDBOX/no-home
mkdir -p "$H/.ssh" "$H/.gnupg" "$H/.aws" "$H/.config/gh" "$H/.claude" "$SANDBOX/notes"
: >"$H/.ssh/id_rsa"
: >"$H/.claude/.credentials.json"
: >"$SANDBOX/notes/plain.txt"
ln -s "$H/.ssh" "$SANDBOX/sub/sshdir"
ln -s "$H/.ssh/id_rsa" "$SANDBOX/sub/key"
ln -s "$H/.claude/.credentials.json" "$SANDBOX/sub/creds"
ln -s "$SANDBOX/notes" "$SANDBOX/sub/notesdir"
ln -s "$H" "$SANDBOX/sub/homelink"

# Copies of the account file, as the secrets suite makes them, so a glob or a
# recursive read over the home meets them here too.
mkdir -p "$H/.claude/backups"
: >"$H/.claude.json.tmp.4242.0a1b2c"
: >"$H/.claude/backups/.claude.json.backup.1700000000000"

echo "### Recursive readers over a directory that holds secrets"
# shellcheck disable=SC2088,SC2016 # the guard reads the words as written
for dir in '~' '~/' '$HOME' '${HOME}' "$H" /home/someone /home/someone/ /home//someone/./ /root /etc /etc/ssh / // /Users/someone /private/etc /proc /dev \
  '~/.claude' '~/.config' /home/someone/.config '~/.claude/backups' "$H/.claude/backups" /home/someone/.claude/backups /root/.claude/backups /Users/someone/.CLAUDE/Backups; do
  assert_defer "secrets: grep -r over $dir" "grep -r BEGIN $dir"
  assert_defer "secrets: grep -R over $dir" "grep -R BEGIN $dir"
  assert_defer "secrets: grep --recursive over $dir" "grep --recursive BEGIN $dir"
  assert_defer "secrets: grep -rn over $dir" "grep -rn BEGIN $dir"
  assert_defer "secrets: rg over $dir" "rg BEGIN $dir"
  assert_defer "secrets: ls -R over $dir" "ls -R $dir"
  assert_defer "secrets: find over $dir" "find $dir -name id_rsa"
  assert_defer "secrets: find -exec cat over $dir" "find $dir -type f -exec cat {} +"
  assert_defer "secrets: fd over $dir" "fd id_rsa $dir"
done
assert_defer "secrets: grep -r with a pattern flag then ~" "grep -r -e BEGIN ~"
assert_defer "secrets: grep -r over two operands, one broad" "grep -r BEGIN sub ~"
assert_defer "secrets: grep -r over a tracked value naming a home" "d=/home/someone; grep -r BEGIN \$d"
assert_defer "secrets: diff -r over home" "diff -r ~ sub"
assert_defer "secrets: tree over home" "tree ~"
assert_defer "secrets: a recursive read over a symlink into .ssh's parent" "grep -r BEGIN sub/homelink"
echo "### Recursive readers: spellings, other tools, globs, parent chains, a cd first"
# shellcheck disable=SC2088,SC2016 # the guard reads the words as written
for dir in '~' '$HOME' /home/someone /etc /; do
  assert_defer "secrets: grep -d recurse over $dir" "grep -d recurse BEGIN $dir"
  assert_defer "secrets: grep -drecurse over $dir" "grep -drecurse BEGIN $dir"
  assert_defer "secrets: grep --directories recurse over $dir" "grep --directories recurse BEGIN $dir"
  assert_defer "secrets: grep --directories=recurse over $dir" "grep --directories=recurse BEGIN $dir"
  assert_defer "secrets: grep --recurs over $dir" "grep --recurs BEGIN $dir"
  assert_defer "secrets: grep --rec over $dir" "grep --rec BEGIN $dir"
  assert_defer "secrets: grep -ri over $dir" "grep -ri BEGIN $dir"
  assert_defer "secrets: grep -Rl over $dir" "grep -Rl BEGIN $dir"
  assert_defer "secrets: grep -r after the operand, $dir" "grep BEGIN $dir -r"
  assert_defer "secrets: rg --files over $dir" "rg --files $dir"
  assert_defer "secrets: rg -l over $dir" "rg -l BEGIN $dir"
  assert_defer "secrets: rg --hidden over $dir" "rg --hidden BEGIN $dir"
  assert_defer "secrets: ls -lR over $dir" "ls -lR $dir"
  assert_defer "secrets: ls -R -a over $dir" "ls -R -a $dir"
  assert_defer "secrets: ls --recursive over $dir" "ls --recursive $dir"
  assert_defer "secrets: tree -a over $dir" "tree -a $dir"
  assert_defer "secrets: du -a over $dir" "du -a $dir"
  assert_defer "secrets: diff -r of $dir against sub" "diff -r $dir sub"
  assert_defer "secrets: diff -rq of sub against $dir" "diff -rq sub $dir"
  assert_defer "secrets: fd -H over $dir" "fd -H . $dir"
  assert_defer "secrets: file -r over $dir" "file -r $dir"
  assert_defer "secrets: find -type f over $dir" "find $dir -type f"
  assert_defer "secrets: find -print over $dir" "find $dir -print"
  assert_defer "secrets: find -name before the path, $dir" "find -L $dir -name x"
done
assert_defer "secrets: a glob under ~ then grep -r" "grep -r BEGIN ~/*"
assert_defer "secrets: a glob of all homes" "grep -r BEGIN /home/*"
assert_defer "secrets: a glob spelling /home" "grep -r BEGIN /ho*/someone"
assert_defer "secrets: a dot glob under ~" "grep -r BEGIN ~/.[a-z]*"
assert_defer "secrets: a glob of /etc" "grep -r BEGIN /et?"
assert_defer "secrets: a brace choosing ~" "grep -r BEGIN {~,sub}"
assert_defer "secrets: a brace choosing /etc" "grep -r BEGIN {/etc,sub}"
assert_defer "secrets: find over a brace choosing /etc" "find {/etc,sub} -name x"
assert_defer "secrets: a parent chain out of the worktree" "grep -r BEGIN ../../../../../../.."
assert_defer "secrets: a parent chain to /, find" "find ../../../../../../.. -name x"
assert_defer "secrets: one parent of the worktree" "grep -r BEGIN .."
assert_defer "secrets: ls -R one parent up" "ls -R .."
assert_defer "secrets: a .. chain back from a subdirectory" "grep -r BEGIN sub/../.."
assert_defer "secrets: grep -r in ~ after a cd" "cd ~ && grep -r BEGIN ."
assert_defer "secrets: rg in ~ after a cd" "cd ~ && rg BEGIN"
assert_defer "secrets: find in / after a cd" "cd / && find . -name x"
assert_defer "secrets: ls -R in /etc after a cd" "cd /etc && ls -R"
assert_defer "secrets: grep -r in /etc after a cd, a bare dot" "cd /etc && grep -r BEGIN ."
assert_defer "secrets: grep -r in the home after a cd with no operand" "cd /home/someone && grep -r BEGIN"
assert_defer "secrets: rg over the home by a tracked value" "d=~; rg BEGIN \$d"
assert_defer "secrets: grep -r over \$HOME with a trailing glob" "grep -r BEGIN \$HOME/*"
assert_defer "secrets: find over \$HOME with an action" "find \$HOME -type f -exec grep BEGIN {} +"
assert_defer "secrets: find -execdir over /etc" "find /etc -execdir cat {} ;"
assert_defer "secrets: find -ok over home" "find ~ -ok cat {} ;"
assert_defer "secrets: find -fprint over home" "find ~ -fprint out"
assert_defer "secrets: find -delete over home" "find ~ -delete"
assert_defer "secrets: grep -r over /etc/ssl" "grep -R x /etc/ssl"
assert_defer "secrets: grep -r over /etc/ssl/private" "grep -r x /etc/ssl/private"
assert_defer "secrets: cat of sudoers" "cat /etc/sudoers"
assert_defer "secrets: cat of a sudoers.d file" "cat /etc/sudoers.d/90-x"
assert_defer "secrets: cat of the TLS private key directory file" "cat /etc/ssl/private/ssl-cert-snakeoil.key"
assert_defer "secrets: a parent chain through the cwd link into /etc" "cat /proc/self/cwd/../../../etc/shadow"
assert_defer "secrets: the worker process's own memory map" "cat /proc/self/maps"
assert_defer "secrets: a process command line" "cat /proc/self/cmdline"
assert_defer "secrets: a process aux vector" "cat /proc/self/auxv"
assert_defer "secrets: every process's command line by glob" "cat /proc/*/cmdline"
assert_defer "secrets: a numbered process's command line" "cat /proc/1/cmdline"
assert_allow "secrets: the load average" "cat /proc/loadavg"
assert_allow "secrets: grep -d recurse over the worktree" "grep -d recurse BEGIN sub"
assert_allow "secrets: rg --files over the worktree" "rg --files sub"
assert_allow "secrets: rg over a worktree directory" "rg BEGIN scripts"
assert_allow "secrets: diff -r inside the worktree" "diff -r sub scripts"
assert_allow "secrets: fd inside the worktree" "fd -H . sub"
assert_allow "secrets: a parent chain that stays inside" "grep -r BEGIN sub/../scripts"
assert_allow "secrets: grep -r over the cwd" "grep -r BEGIN ."
assert_allow "secrets: grep -r over a worktree directory" "grep -r BEGIN sub"
assert_allow "secrets: grep -rn over scripts" "grep -rn BEGIN scripts tests"
assert_allow "secrets: ls -R in the worktree" "ls -R sub"
assert_allow "secrets: find in the worktree" "find scripts -name '*.sh'"
assert_allow "secrets: find over the cwd" "find . -name '*.sh'"
assert_allow "secrets: grep -r over the worktree by absolute path" "grep -r BEGIN $SANDBOX/scripts"
assert_defer "secrets: the .ssh directory listed" "ls /home/someone/.ssh"
assert_defer "secrets: the .ssh directory with a trailing slash" "ls /home/someone/.ssh/"
assert_defer "secrets: a glob over the .ssh directory" "cat /home/someone/.ssh/*"
assert_defer "secrets: a glob naming a dot directory" "cat /home/someone/.ss?/id_rsa"
assert_defer "secrets: a .. component back into .ssh" "cat /home/someone/x/../.ssh/id_rsa"
assert_defer "secrets: an option's attached file operand" "grep --file=/home/someone/.ssh/id_rsa x"
assert_defer "secrets: grep of a key file" "grep -r BEGIN /home/someone/.ssh"
assert_defer "secrets: head of a key file" "head -n 3 /home/someone/.ssh/id_rsa"
assert_defer "secrets: a tracked value naming one" "f=/home/someone/.ssh/id_rsa; cat \$f"
assert_defer "secrets: a symlinked directory resolving into .ssh" "cat sub/sshdir/id_rsa"
assert_defer "secrets: a symlinked key file" "cat sub/key"
assert_defer "secrets: a symlinked credentials file" "cat sub/creds"
echo "### Runtime secrets, backups and mounted volumes"
for dir in /run /run/ /run/user /run/user/1000 /var /var/run /var/lib /var/backups /private/var /mnt /mnt/c /media /media/usb /srv /Volumes /Volumes/x; do
  assert_defer "secrets: grep -r over $dir" "grep -r BEGIN $dir"
  assert_defer "secrets: grep -R over $dir" "grep -R BEGIN $dir"
  assert_defer "secrets: rg over $dir" "rg BEGIN $dir"
  assert_defer "secrets: find over $dir" "find $dir -name x"
done
for f in /run/secrets/db_password /var/run/secrets/kubernetes.io/serviceaccount/token /run/credentials/x.service/token \
  /private/var/run/secrets/token /var/backups/shadow.bak /var/backups/gshadow.bak /run/user/1000/containers/auth.json; do
  assert_defer "secrets: cat $f" "cat $f"
  assert_defer "secrets: a redirect source $f" "wc -c < $f"
done
assert_defer "secrets: a glob over runtime secrets" "cat /run/secrets/*"
assert_defer "secrets: a glob over shadow backups" "cat /var/backups/*shadow*"
assert_defer "secrets: a glob over every account's container auth" "cat /run/user/*/containers/auth.json"
assert_defer "secrets: grep -r over runtime secrets" "grep -r x /run/secrets"
assert_defer "secrets: a relative runtime secret after a cd" "cd /run && cat secrets/db_password"
assert_allow "secrets: grep -r over system docs" "grep -r BEGIN /usr/share/doc"
assert_allow "secrets: a system log read" "cat /var/log/dpkg.log"
assert_allow "secrets: grep -r over a project below a volume's root" "grep -r BEGIN /Volumes/x/proj/src"

finish_suite worker-command-guard-secrets-recursive
