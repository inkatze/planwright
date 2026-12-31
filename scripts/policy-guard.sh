#!/usr/bin/env bash
# policy-guard.sh — the deny-emitting PreToolUse hook that enforces the
# human-gates policy knobs for the tier a session runs under
# (doctrine/human-gates.md states the list and each rule's kind).
#
# Usage, as the tier profiles wire it:
#   policy-guard.sh <tier> <surface>
# <tier> is `worker`, `tower` or `mission-control`, carried by the settings
# profile the session runs under; any other value, or none, is a session with
# no tier profile, which is outside this guard's jurisdiction, so it defers
# with no read.
# <surface> is `bash`, `mcp` or `file`: which matcher fired, so a payload on
# the MCP matcher that lost its tool_name, or names another tool, still
# denies. `file` (the Edit, Write, MultiEdit and NotebookEdit matcher) is the
# mission-control tier's alone and defers at the others. A payload that
# cannot be read denies at every surface.
#
# THE MISSION-CONTROL TIER is the tower tier with three differences, each
# denying with no knob read. It runs no git mutation: a git subcommand outside a
# read-only set (the inspection commands and the listing forms of branch, tag,
# stash, worktree, remote and config, an unknown option counting as a write),
# a read flag that writes a file or runs a program (any abbreviation git
# accepts), -c configuration, a GIT_* variable or a moved exec path, an alias
# or external subcommand, a wrapped git text outside the always-read set, a gh
# api branch write, and the gh commands that write a branch on the host or a
# repository locally (pr checkout and update-branch, the repo and release
# writes). It writes no posture file and no repository: a file-tool path that
# names a settings, MCP or planwright configuration file, CLAUDE.md or
# CLAUDE.local.md, or a shipped profile, lies under a .claude hooks, plugins,
# agents, skills, commands or planwright directory, or lies inside a work tree
# or bare repository denies; in Bash, a command naming a settings, MCP or
# planwright configuration file passes only as a plain read, as a message
# flag's quoted value, or inside a quoted-delimiter heredoc body a plain cat
# writes to a program home or a data place; an instruction file denies as a
# redirect target or a write verb's argument; and a write target that could
# expand into a posture file, or leads to one on disk (followed through links,
# dot-dots and directory changes, refused where it cannot be followed),
# denies (an installed planwright script runs from under .claude/plugins, so
# that prefix alone names nothing). So does a link maker pointing into a
# .claude or .mcp path, a write verb handed to a runner (a wrapper, xargs, a
# shell), and a writer in text the guard cannot parse. The file surface
# refuses any link; Bash follows one, so a link to a plain file stays writable
# there. The program homes come from scripts/mc-program.sh, the one read this
# screen makes; a failed read leaves no home and so no allowance. A Bash write
# target inside a work tree or bare repository denies in the same terms as the
# file surface, read as written and followed on disk: a redirect (>, >>, >|,
# &>), tee, dd's of=, truncate, the destination of cp and mv (-t included), sed
# -i or --in-place, perl or ruby -i, awk or gawk including or loading the
# inplace extension, and every file ed, ex or vi (under any of vim's names)
# edits or writes; Homebrew's g-prefixed names (gsed, gcp, gtee and the rest)
# are the same verbs. Each option value is read as its tool reads it, and a
# variable the command assigned a plain literal as that literal. An in-place
# editor behind xargs, find -exec, a shell's command string, eval or trap, in a
# here-document or here-string a shell reads, or in text the guard cannot
# parse denies too, and so does one named at any word after a runner whose
# command sits among its words (ionice, flock, ssh and the like,
# RE_MC_OPAQUE_NAMES), and one behind a wrapper option whose value the posture
# reading takes for the command (sudo --user root perl -pi), wherever its files
# are. A relative target counts from the directory the command starts in and
# every one it changes to, unless it opens with its only cd, joined to every
# later statement by &&. Not read, the accepted residual: rm,
# touch and mkdir; a copy's or move's source (an mv out of a repository
# removes the file there), rsync --remove-source-files and tar --remove-files;
# an unpack into a repository (tar -x ... -C <repository>, unzip -d
# <repository>); writes by install, rsync and ln and through the output
# options of sort, curl, wget, tar and unzip, which pass the posture screen
# alone; a program an interpreter runs; a script a shell reads from a pipe, a
# file or a substitution (echo '...' | sh, bash < script, bash < <(...), bash
# -c "$(...)"); a file an editor's own script writes (sed's w, ed's or vi's :w
# to another name); a file a tool writes under a default name in the working
# directory (wget, curl -O, an unpack with no -C or -d); writers the screen
# does not parse (find -fprint, patch, sponge and the like); a runner it does
# not list; an option spelled through an expansion the command does not
# assign a literal; env's own options spelled inside its -S string (env
# -S'-u X' perl -pi f); and, where the editor is read only as text (a shell's
# command string, eval, a substitution, find -exec, or a wrapper env's -S
# string names), a wrapper option's value before it (bash -c "sudo -u root
# perl -pi f", env -S timeout -s KILL 5 perl -pi f). The runner and here-string
# reading is a text reading that fails closed: it refuses an editor's name
# opening a here-string beside a shell or runner even where a script reads it
# as data, and awk text that names @include "inplace" anywhere after an awk,
# even in a later statement; it misses a here-string a shell reads from a
# later line (cat <<< '...' |, then bash), a compound closer that follows a
# word or carries no space before a redirect (echo a ) <<<, }2>&1 <<<), and a
# pipe between a closer and its here-string; a quoted span of one word in
# unparsed text is read as no command.
#
# The mission-control tier's flip, for a PR of the repository it runs in or of
# a program-listed one it names with --repo, follows ready_flip_policy:
# unit-owner defers to the ready-guard's currency check, human asks the
# operator; the MCP flip stays denied whole, as the tower's is.
#
# MODALITY. Like the ready-guard and unlike the allow-only command guards, this
# guard emits deny, so a missed deny defeats it and a false deny blocks work;
# its one ask is the mission-control flip under ready_flip_policy: human.
# Every refusal names its remedy.
#
# ORDER. The intercepted call is classified first, with no knob read: a call
# that performs none of the acts below defers with no read, and a call no
# value or protected set can change (a force or bulk push, the undo, the PR
# merge, the tower's refusals, a `gh api` act, a request the guard cannot
# read) denies before any read. Only then does the guard read what the matched
# act needs (its knob, the protected set) through
# scripts/resolve-policy-knob.sh, always from the primary checkout of the
# repository the act runs in (from git's common dir, so a worker's own
# worktree config governs nothing until it merges; no primary checkout
# denies), each read bounded by
# PLANWRIGHT_POLICY_GUARD_TIMEOUT seconds (default 10) and the upstream
# refresh by PLANWRIGHT_POLICY_GUARD_FETCH_TIMEOUT (default 20), each with a
# two-second kill grace, and all of them by a deadline for the whole call;
# any read failure denies. A reserved act after an earlier segment of the same
# command that changes git configuration (HOME or XDG_CONFIG_HOME set, dropped
# or bound included), the checked-out branch, or refs (or, for a rewrite,
# that pushes, fetches, or makes a commit) is refused, since every segment is
# checked against the state as it stands before the command runs; so is one
# that sets HOME or XDG_CONFIG_HOME on itself.
# A guard that crashes or is signalled under a tier denies rather than leaving
# the call undecided.
#
# ACTS.
#   flip        `gh pr ready <n>` and the MCP draft->ready transition.
#               tower: deny. worker: ready_flip_policy (unit-owner defers, so
#               the ready-guard's currency check runs next). mission-control:
#               unit-owner defers as a worker's does, and human asks the
#               operator, whose yes is the request to flip, the reason naming
#               the setting that settles it. A flip naming another repository
#               with one plain --repo owner/repo reads that repository's
#               policy, where exactly one checkout the programs list has that
#               github.com origin; a PR URL, GH_REPO, GH_HOST, a repository no
#               program lists and an ambiguous one deny.
#   undo        `gh pr ready --undo` and the MCP ready->draft transition: deny,
#               the corrective helper being the only sanctioned re-draft.
#               Running scripts/request-reviewer.sh performs no act here, so
#               it defers at every tier: its own re-draft runs below this
#               hook, only on a PR it read as a draft before its own request.
#   pr-merge    `gh pr merge`: deny; the merge helper is the only agent path.
#   merge-helper  running scripts/merge-admitted.sh: a command word, or a
#               shell's script argument, whose file name starts with the
#               `merge-ad` stem, matches merge-admitted.sh as a glob, or
#               carries an expansion or brace; or a shell whose script is a
#               bare expansion or stdin in a command naming the stem. tower:
#               deny. worker: merge_policy (policy-class defers; the helper
#               evaluates the class and re-reads the policy itself). Its own gh
#               calls run below this hook, so the invocation is what the guard
#               sees; a wrapper or an unanalyzable command naming the stem
#               denies. A name assembled by a command substitution or ANSI-C
#               quoting outside the stem, a renamed copy, or a link under
#               another name is the accepted residual. Running
#               scripts/ready-flip.sh with `--for-merge` (its flag for the
#               helper's own flip), or with a word that could expand into it
#               (a brace, or an expansion that is not the value of one of its
#               value-taking options), denies at every tier with no read, as
#               does the flag after a script name the guard cannot resolve; a
#               renamed copy of ready-flip.sh, and a flag carried only in an
#               expansion after a script name that is itself an expansion,
#               are the same residual.
#   base-merge  `git merge`, `git pull` in merge mode. tower: deny. worker:
#               worker_base_merge, then the current branch must be the session's
#               unit branch outside the protected set and every source the PR
#               base or the unit branch's own branch on the base remote; on
#               a stacked PR also its base branch, named by the launch-time
#               session record's stack_base, by ref or by its tip commit id. A
#               spec branch the launch names (the session record's, or a
#               kickoff scope's: spec_branch_checkout), checked out in the
#               session's own linked worktree, takes a plain merge of the PR
#               base, or a plain --ff-only merge of its own remote-tracking
#               ref alone, under the same knob; a spec's sign-off branch
#               (planwright/<spec>/spec) the session record names takes only
#               `git merge <base>`, bare or with --no-edit, as the command's
#               only act. When
#               an --ff-only spelling is refused at the tower tier or for
#               running off the unit branch, the reason also names
#               scripts/main-currency.sh ff-primary, the sanctioned way to
#               fast-forward a primary checkout's default branch.
#   rewrite     amend, `--squash`, `--fixup`, rebase, `git pull` in rebase
#               mode. tower: deny. worker: unpushed_rewrite, then the unit
#               branch rule, then the never-pushed check: the upstream tracking
#               ref is refreshed and no remote-tracking ref may contain a
#               rewritten commit. A rebase with -x/--exec denies: its
#               command runs below this hook. A commit with an expansion among
#               its options denies: it could spell an amend.
#   push       a force or bulk push denies, and so does one with any word
#               the shell expands (the remote, a refspec, an option or its
#               value); so does every push to a spec PR branch outside the
#               floor (planwright/<spec>/amendment-*,
#               planwright/<spec>/spec-rework*): an amendment-<n> branch's
#               content goes out through the kickoff push helper, anything
#               else through the operator; every other push reads the
#               protected set and denies a target inside it, a bare push's
#               targets including branch.<b>.merge however it is spelled. A
#               refspec naming a source with no destination denies where
#               remote.<remote>.push is configured, since git maps it there,
#               and under push.default=upstream (or tracking) also targets
#               branch.<source>.merge. --repo with no positional argument is
#               read as the remote it names. A worker's delete of a unit
#               branch denies, and so does a worker's or the tower's delete of
#               a spec's amendment or spec-rework branch. The exception
#               is the spec branch the session record names, a sign-off,
#               amendment-<n> or spec-rework branch, pushed by explicit
#               refspec as the command's only act from the worker's worktree
#               holding it: signoff_push_check decides it, a fast-forward of
#               nothing but clean merges of the base, read from the remote
#               itself, with worker_base_merge allow. A sign-off branch reads
#               no protected set for it; the other two read it whole.
#   gh api      classified by the act it performs, its names matched in any
#               field: the flip, undo, PR merge, base merge, and forced ref
#               update deny at every tier with no read; a ref, contents,
#               commit, or rename write to a named branch denies a spec PR
#               branch at every tier, record or not, then reads only the
#               protected set (a rename checks both names; a contents write
#               naming no branch denies, since it writes the default branch;
#               a ref DELETE refuses as the push row's delete does);
#               a request the guard cannot read (a field from a file or stdin,
#               an --input body, a non-literal endpoint, method, or query on a
#               write, a dot or empty segment, a trailing slash or a percent
#               escape in the path, a GraphQL branch write whose query holds a
#               string that does not close, a block string with an escaped
#               delimiter, more target keys than a branch write needs, or a
#               target key carrying anything but a plain string or naming a
#               node id, a rename with no literal new name, an unknown flag)
#               denies before any read; anything else defers. A
#               repositories/<id>/ path reads as repos/<owner>/<repo>/.
#   force-push helper  running scripts/tower-force-push.sh. worker: deny,
#               with no read. tower: defer, so it reaches the permission
#               prompt (the tower's command guard never approves it).
#   branch sync running scripts/worker-branch-sync.sh, the one route by which
#               a worker resets its unit branch's worktree hard to its own
#               remote branch, fast-forwards it to a commit, or publishes a
#               rewrite of its own draft branch (push, leased on the tip the
#               rewrite started from, where the launch record allows
#               draft_rewrite). tower and mission-control: deny. worker: only as
#               its own command or after one plain cd, by the installed copy,
#               with literal arguments in its grammar, on the unit branch in
#               the session's own checkout, outside the protected set, where
#               the session record names both; setting that record's variable
#               in a command denies. The helper checks the rest at run time.
#   ref-surgery tower only: `git filter-branch`, `git filter-repo`, a forced
#               `git branch` (-f, --force, and the -M and -C force shorthands)
#               outside delete mode, and `git update-ref` deny with no read.
#   branch-move tower only, in every checkout including the tower's own:
#               `git checkout`, `git switch`, and `git reset` in every form
#               (--hard, --soft, and path restores included); a `git branch`
#               rename or copy (-m, -c, --move, --copy; -M and -C deny as a
#               forced branch) outside delete mode; a `git symbolic-ref` write
#               (two names, or -d/--delete); a `git fetch` refspec whose
#               destination is a local branch (a bare name, heads/, or
#               refs/heads/) or a glob that can reach one, a non-literal
#               refspec, --stdin, and --refmap with a value; a `git fetch` or
#               `git remote` beside -c, a GIT_* variable, or a config or
#               remote change (an upstream-recording fetch or pull included)
#               in the same command; a `git remote add` fetching
#               into a fetch mirror; `gh pr checkout`, `gh pr co`, the
#               top-level `gh co`, and `gh repo sync`; and a gh or `git
#               remote` subcommand given through an expansion. All deny with
#               no read. Residual: a refspec already stored in
#               remote.<r>.fetch is not read, so a plain `git fetch <r>` or
#               `git remote update` follows whatever it maps.
#   stash-write tower only: every `git stash` form except `stash list` and
#               `stash show`, the stack being shared by every worktree of a
#               clone; deny with no read.
#   worktree    tower only: `git worktree add`, `remove`, or `move` with
#               --force, `add` with --detach, and `add -B` on any branch,
#               deny with no read; an `add`
#               whose new branch, or with none its commit-ish or (with
#               neither) its path's last component, names a branch reads the
#               protected set and denies a hit, a ref or remote-tracking form
#               read as the branch it names; that name or path given through an
#               expansion after `--` denies.
#   mcp-write   tower only: the GitHub MCP merge, update, branch-update,
#               create, push-files, create-or-update-file, and delete-file
#               tools deny whatever their arguments.
# At the tower tier a git alias expanding to one of the tower-only
# subcommands denies too, and so does any subcommand that is not a builtin
# where the guard cannot read the alias: in a command it cannot parse, or in
# a repository or directory it cannot follow; at every tier, so does any such
# subcommand after a directory change it cannot follow. An expansion among a
# tower act's options denies, since it could spell the refused option. In a
# command it cannot parse, the guard also refuses git whose subcommand is
# quoted, escaped, or expanded, or whose global options carry a quote or an
# escape, and a fetch or `git remote` beside -c, a GIT_* assignment, or a config or
# remote change. These acts
# cover every
# entry of config/tower-settings.json's deny list, which
# tests/fixtures/tower-deny-acts.tsv maps entry by entry, so the plugin-wired
# floor (scripts/tower-session.sh) holds in a tower launched without that
# profile.
# Every segment of a compound command is classified and the strictest verdict
# wins.
#
# THE UNIT BRANCH. A session owns the checkout at its project directory
# (CLAUDE_PROJECT_DIR, which Claude Code sets for every hook) and the branch it
# holds, when that is a task or flight branch; a session launched at a primary
# checkout holding some other branch (main, say) owns, for a base sync only,
# the linked worktree of that repository its shell is in, as the harness
# reported it (unit_branch_or_deny). Every act must run in the owned checkout
# itself.
# The PR base is the default branch of the unit branch's remote as recorded
# locally (`refs/remotes/<remote>/HEAD`, else `main`): the guard never queries
# the host for it, so a unit whose PR targets another branch syncs through
# scripts/converge-sync-main.sh.
#
# SECURITY. No model in the decision path. The payload is inert data: never
# evaluated, expanded, or executed. Identifiers reach git as argv after a
# grammar check. Untrusted text echoed into a reason is stripped of control
# bytes (scripts/echo-safety.sh) and the decision JSON is built by jq.
#
# Bash 3.2 floor, like the ready-guard: the tokenizer needs word arrays.
set -uf
unset CDPATH
LC_ALL=C
export LC_ALL

readonly MAX_PAYLOAD_BYTES=2000000
readonly MAX_CMD_LEN=16384
readonly MCP_TOOL='mcp__github__update_pull_request'
readonly REASON_PREFIX='planwright policy-guard: '

sanitize_printable() {
  _sp=$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237' 2>/dev/null) || _sp=''
  if [ -z "$_sp" ] && [ $# -ge 2 ]; then
    _sp=$2
  fi
  printf '%s' "$_sp"
}
GUARD_DIR=$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || GUARD_DIR=''
if [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/echo-safety.sh" ]; then
  # shellcheck source=scripts/echo-safety.sh
  . "$GUARD_DIR/echo-safety.sh"
fi

NL=$'\n'
TAB=$'\t'

# --------------------------------------------------------------------------
# Emitters. One decision object, written last; every exit is 0.

emit_deny() {
  local reason out
  reason="$REASON_PREFIX$(sanitize_printable "$1" 'refusing a reserved act it could not check')"
  # A reason that stops at the refusal gets the general remedy.
  case $reason in
    *'(fail closed).' | *'refusing.')
      reason="$reason Re-issue it as a plain, literal command from your own worktree, or leave the act to the operator."
      ;;
  esac
  out=$(jq -nc --arg r "$reason" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null) \
    || out=''
  [ -n "$out" ] || emit_deny_constant
  printf '%s\n' "$out"
  exit 0
}

# emit_ask <reason> — leave the call to the operator's own answer.
emit_ask() {
  local out
  out=$(jq -nc --arg r "$REASON_PREFIX$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}' 2>/dev/null) \
    || out=''
  [ -n "$out" ] || emit_deny_constant
  printf '%s\n' "$out"
  exit 0
}

emit_deny_constant() {
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"planwright policy-guard: jq is missing or not working, so this call, which looks like a reserved act, could not be checked against the policy - refusing (fail closed). Repair jq and retry."}}'
  exit 0
}

# --------------------------------------------------------------------------
# Raw evidence: used only where the precise parse is unavailable (no jq, an
# over-long command, a construct the tokenizer refuses, a wrapper). Crude and
# over-inclusive in the deny direction on purpose.

RE_GH_API='(^|[^[:alnum:]_.-])gh[^[:alnum:]_.-](.*[^[:alnum:]_-])?api([^[:alnum:]_-]|$)'
RE_GH_PR='(^|[^[:alnum:]_.-])gh[^[:alnum:]_.-](.*[^[:alnum:]_-])?pr[^[:alnum:]_-]+(ready|merge)([^[:alnum:]_-]|$)'
# git, its global options (each with at most one value), then the subcommand.
RE_GIT_HEAD='(^|[^[:alnum:]_.-])git([[:space:]]+-[^[:space:]]*([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+'
RE_GIT_ACT="${RE_GIT_HEAD}(merge|pull|rebase|push)([^[:alnum:]_-]|\$)"
RE_GIT_REWRITE="${RE_GIT_HEAD}commit([[:space:]].*)?[[:space:]]--(am|sq|fix)"
# A substitution after `git commit` could produce --amend at run time.
RE_GIT_COMMIT_SUBST="${RE_GIT_HEAD}"'commit([^[:alnum:]_-].*)?(\$\(|`)'
# The tower-only acts, as crudely: any words may stand between git and the
# act (a quoted option value holding a space defeats RE_GIT_HEAD's
# one-value-per-option reading), any short-option cluster carrying the letter
# counts, and any long option starting with it. No pattern carries a `.*`
# between two anchors: each check slices the text after the first match of
# its anchor (raw_after) and looks for the rest there, since a `.*` retried
# from every occurrence grows with the square of the text.
RE_TOWER_GIT_AT='(^|[^[:alnum:]_.-])git[[:space:]]'
RE_TOWER_SURGERY='[[:space:]](update-ref|filter-branch|filter-repo|reset|checkout|switch|symbolic-ref)([^[:alnum:]_-]|$)'
RE_TOWER_BRANCH_AT='[[:space:]]branch[[:space:]]'
RE_TOWER_BRANCH_OPT='[[:space:]](-[[:alnum:]]*[fMCmc]|--(f(o(r(ce?)?)?)?|m(o(ve?)?)?|c(o(py?)?)?)([^[:alnum:]_-]|$))'
RE_TOWER_WORKTREE='[[:space:]]worktree[[:space:]]+(add|remove|move)([^[:alnum:]_-]|$)'
RE_TOWER_FETCH_AT='[[:space:]]fetch([[:space:]]|:)'
RE_TOWER_FETCH_OPT='(:|[[:space:]]--(st|refm))'
RE_TOWER_REMOTE_AT='[[:space:]]remote[[:space:]]'
RE_TOWER_MIRROR='[[:space:]]--mi'
RE_TOWER_STASH='[[:space:]]stash([^[:alnum:]_-]|$)'
RE_TOWER_FETCHES='[[:space:]](fetch|remote)([^[:alnum:]_-]|$)'
RE_TOWER_CFG_CHANGE='[[:space:]](config[[:space:]]|remote[[:space:]]+(add|set-url|set-branches|rename|remove|rm)([^[:alnum:]_-]|$))'
RE_TOWER_GIT_CONFIG='[[:space:]](-c|--config-env)'
RE_TOWER_STASH_READ='[[:space:]]stash[[:blank:]]+(list|show)([^[:alnum:]_-]|$)'
RE_TOWER_GH='(^|[^[:alnum:]_.-])gh[^[:alnum:]_.-](.*[^[:alnum:]_-])?(pr[^[:alnum:]_-](.*[^[:alnum:]_-])?(checkout|co)|repo[^[:alnum:]_-](.*[^[:alnum:]_-])?sync|co)([^[:alnum:]_-]|$)'

# raw_after <text> <ERE> — set RS to the text from the last character of the
# ERE's first match on; 1 when it does not match.
raw_after() {
  local m pre
  [[ $1 =~ $2 ]] || return 1
  m=${BASH_REMATCH[0]}
  pre=${1%%"$m"*}
  RS=${1:$((${#pre} + ${#m} - 1))}
}

# raw_tower_acts <text> — 0 when the text names a tower-only act, or runs a
# fetch or git remote beside configuration that can set its refspec.
raw_tower_acts() {
  local RS RT
  if raw_after "$1" "$RE_TOWER_GIT_AT"; then
    RT=$RS
    if [[ $RT =~ $RE_TOWER_SURGERY ]] || [[ $RT =~ $RE_TOWER_WORKTREE ]] || raw_tower_stash "$RT"; then
      return 0
    fi
    if { raw_after "$RT" "$RE_TOWER_BRANCH_AT" && [[ $RS =~ $RE_TOWER_BRANCH_OPT ]]; } \
      || { raw_after "$RT" "$RE_TOWER_FETCH_AT" && [[ $RS =~ $RE_TOWER_FETCH_OPT ]]; } \
      || { raw_after "$RT" "$RE_TOWER_REMOTE_AT" && [[ $RS =~ $RE_TOWER_MIRROR ]]; }; then
      return 0
    fi
    if [[ $RT =~ $RE_TOWER_FETCHES ]] && { [[ $RT =~ $RE_TOWER_CFG_CHANGE ]] || raw_git_config_beside "$1"; }; then
      return 0
    fi
  fi
  [[ $1 =~ $RE_TOWER_GH ]]
}

# raw_git_config_beside <text> — 0 when the text carries -c configuration
# (its value attached or not) or a GIT_* assignment, either of which can set
# a fetch refspec. -c and -C differ, so this reads case-sensitively whatever
# the caller's nocasematch.
raw_git_config_beside() {
  local nc=0 rc=1
  shopt -q nocasematch && nc=1
  shopt -u nocasematch
  if [[ $1 =~ $RE_TOWER_GIT_CONFIG ]] || [[ $1 =~ $RE_MC_GIT_ENV ]]; then
    rc=0
  fi
  [ "$nc" = 0 ] || shopt -s nocasematch
  return "$rc"
}

# raw_tower_stash <text> — 0 when the text runs a git stash form other than
# `stash list` or `stash show`: each read form is removed first, so a write
# beside a read still counts.
raw_tower_stash() {
  local t=$1 n=0
  while [[ $t =~ $RE_TOWER_STASH_READ ]] && [ "$n" -lt 64 ]; do
    t=${t/"${BASH_REMATCH[0]}"/ }
    n=$((n + 1))
  done
  [ "$n" -lt 64 ] || return 0
  [[ $t =~ $RE_TOWER_STASH ]]
}
# The subcommand is capture group 4: RE_GIT_HEAD holds three groups, and a
# group added there moves it.
RE_GIT_SUB="${RE_GIT_HEAD}([A-Za-z][A-Za-z0-9_-]*)"
# git and its global options as git reads them: only the options that take a
# separate value consume the next word, so a value-less -P cannot swallow an
# alias as its value. The subcommand is capture group 5.
RE_GIT_ALIAS_HEAD='(^|[^[:alnum:]_.-])git([[:space:]]+(-[Cc]|--(git-dir|work-tree|namespace|super-prefix|attr-source|config-env|list-cmds))[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]*)*[[:space:]]+'
RE_GIT_ALIAS_SUB="${RE_GIT_ALIAS_HEAD}([A-Za-z][A-Za-z0-9_-]*)"
RE_GIT_ALIAS_EXP="${RE_GIT_ALIAS_HEAD}[\"'\$\`\\]"

# raw_tower_alias <text> — 0 when the text runs git with a subcommand that is
# not a builtin (an alias, which the raw fallback cannot expand, could reach
# any tower act), one given through a quote, an escape, or an expansion, or
# one whose global options carry a quote or an escape, which the head cannot
# split reliably. Builtins compare case-sensitively, as git compares them,
# whatever the caller's nocasematch. Bounded, so a long text cannot hold the
# hook.
raw_tower_alias() {
  local t=$1 n=0 m pre sub nc=0 rc=1
  [[ $t =~ $RE_GIT_ALIAS_EXP ]] && return 0
  shopt -q nocasematch && nc=1
  while [[ $t =~ $RE_GIT_ALIAS_SUB ]]; do
    m=${BASH_REMATCH[0]}
    sub=${BASH_REMATCH[5]}
    n=$((n + 1))
    case $m in *[\"\'\\]*) rc=0 ;; esac
    [ "$n" -le 64 ] || rc=0
    shopt -u nocasematch
    case " $GIT_BUILTINS " in *" $sub "*) ;; *) rc=0 ;; esac
    [ "$nc" = 0 ] || shopt -s nocasematch
    [ "$rc" = 1 ] || return 0
    pre=${t%%"$m"*}
    t=${t:$((${#pre} + ${#m}))}
  done
  return 1
}
# Read-form flags that write a file or run a program, any abbreviation git
# accepts included; a wrapped text is not parsed, so these refuse anywhere in
# it beside a git invocation.
RE_MC_GIT_ENV="(^|[[:space:];|&(\"'])GIT_[A-Za-z0-9_]*="
RE_MC_GIT_CONFIG='[[:space:]](-c|--config-env)([[:space:]=]|$)'
RE_MC_GIT_GREP_O='[[:space:]]grep[[:space:]](.*[[:space:]])?-[A-Za-z]*O'
# Prefixes that only these subcommands give an executing meaning: every
# abbreviation of --upload-pack in ls-remote, of --filters and --textconv in
# cat-file.
RE_MC_GIT_LSREMOTE_U='[[:space:]]ls-remote[[:space:]](.*[[:space:]])?--u'
RE_MC_GIT_CATFILE_FIL='[[:space:]]cat-file[[:space:]](.*[[:space:]])?--(fi|t)'
RE_MC_GIT_EXEC_FLAG='(^|[[:space:]])(--outp[^[:space:]]*|--ex?([^A-Za-z0-9_-]|$)|--ext[^[:space:]]*|--textc[^[:space:]]*|--op[^[:space:]]*|--exec[^[:space:]]*)'
RE_MERGE_HELPER='(^|[^[:alnum:]_.-])merge-ad'
RE_FOR_MERGE='(^|[^[:alnum:]_-])--for-merge([^[:alnum:]_-]|$)'

# raw_force_push_call <text> [<stem>] — 0 when the text runs the force-push
# helper (or the script whose file name starts with <stem>) as a command: a
# command's first word, or any word after a wrapper (a shell, sudo, env,
# xargs, an interpreter, ...), where a shell's -c text and eval's text start a
# command of their own. The name anywhere else (a grep pattern, a test file's
# name) runs nothing. Called with nocasematch on: a case-insensitive
# filesystem runs Tower-Force-Push.sh.
raw_force_push_call() {
  local t=$1 stem=${2:-tower-force-push} w cmd=1 wrapped=0 skip=0
  local -a words
  t=${t//$'\n'/ ; }
  t=${t//;/ ; }
  t=${t//&/ ; }
  t=${t//|/ ; }
  t=${t//(/ ; }
  t=${t//)/ ; }
  t=${t//\`/ ; }
  t=${t//[\"\']/ }
  t=${t//\\/}
  read -r -a words <<<"$t"
  for w in ${words[@]+"${words[@]}"}; do
    if [ "$w" = ';' ]; then
      cmd=1 wrapped=0 skip=0
      continue
    fi
    if [ "$skip" = 1 ]; then
      skip=0
      continue
    fi
    [ "$cmd" = 1 ] || [ "$wrapped" != 0 ] || continue
    [[ ${w##*/} != "$stem"* ]] || return 0
    case $w in
      '>' | '>>' | '<' | '<<' | [0-9]'>' | [0-9]'>>' | [0-9]'<')
        skip=1
        continue
        ;;
      [0-9]'>'* | '>'* | '<'*) continue ;;
    esac
    if [ "$wrapped" = 2 ] && [[ $w == -*c ]]; then
      cmd=1 wrapped=0
      continue
    fi
    if [[ ${w##*/} == eval ]]; then
      cmd=1 wrapped=0
      continue
    fi
    if [[ ${w##*/} =~ ^(bash|sh|zsh|dash|ksh|mksh|fish|busybox|su|runuser)$ ]]; then
      cmd=0 wrapped=2
    elif [[ ${w##*/} =~ ^(env|sudo|doas|xargs|nohup|nice|ionice|timeout|gtimeout|stdbuf|setsid|chronic|exec|command|builtin|time|watch|flock|unbuffer|caffeinate|strace|ltrace|chroot|unshare|systemd-run|fakeroot|parallel|find|script|ssh|tmux|screen|source|\.|make|python.*|perl|ruby|node|awk|gawk|mawk|nawk|trap|alias|(full-suite-run|fleet-dispatch-env|detached-run|bounded-run|compute-route)\.sh)$ ]]; then
      [ "$wrapped" = 2 ] || wrapped=1
      cmd=0
    elif [ "$cmd" = 1 ]; then
      case $w in
        -* | *=* | '{' | '}' | '!' | if | then | elif | else | do | while | until) ;;
        *) cmd=0 ;;
      esac
    fi
  done
  return 1
}

# mc_raw_git_mutation <text> — 0 when an unparsed text runs git with anything
# but an always-read subcommand, with -c configuration, or beside a GIT_*
# assignment. A wrapped text is not parsed, so the listing forms of commands
# that can also write count as writes here.
mc_raw_git_mutation() {
  local t=$1 m sub n=0 rc=1
  [[ $1 =~ $RE_GIT_SUB ]] || return 1
  # The caller holds nocasematch on; -c and -C differ, and so do the flags.
  shopt -u nocasematch
  if [[ $1 =~ $RE_MC_GIT_ENV ]] || [[ $1 =~ $RE_MC_GIT_EXEC_FLAG ]] || [[ $1 =~ $RE_MC_GIT_GREP_O ]] \
    || [[ $1 =~ $RE_MC_GIT_LSREMOTE_U ]] || [[ $1 =~ $RE_MC_GIT_CATFILE_FIL ]]; then
    rc=0
  fi
  shopt -s nocasematch
  [ "$rc" = 1 ] || return 0
  # Bounded, so a long text cannot hold the hook: past the bound it refuses.
  while [[ $t =~ $RE_GIT_SUB ]]; do
    m=${BASH_REMATCH[0]}
    sub=${BASH_REMATCH[4]}
    n=$((n + 1))
    [ "$n" -le 64 ] || return 0
    # Case-blind under the caller's nocasematch.
    case " $MC_GIT_READS " in *" $sub "*) ;; *) return 0 ;; esac
    # git's own options, between git and the subcommand: -c, never -C.
    shopt -u nocasematch
    [[ $m =~ $RE_MC_GIT_CONFIG ]] && rc=0
    shopt -s nocasematch
    [ "$rc" = 1 ] || return 0
    t=${t#*"$m"}
  done
  return 1
}

raw_evidence_one() {
  local t=$1 rc=1
  # Case-insensitive: a case-insensitive filesystem runs `git REBASE`.
  shopt -s nocasematch
  if [[ $t =~ $RE_GH_API ]] || [[ $t =~ $RE_GH_PR ]] || [[ $t =~ $RE_GIT_ACT ]] \
    || [[ $t =~ $RE_GIT_REWRITE ]] || [[ $t =~ $RE_GIT_COMMIT_SUBST ]] || [[ $t =~ $RE_MERGE_HELPER ]] \
    || [[ $t =~ $RE_FOR_MERGE ]]; then
    rc=0
  elif tower_floor && raw_tower_acts "$t"; then
    rc=0
  elif [ "${TIER:-}" = tower ] && raw_tower_alias "$t"; then
    rc=0
  elif [ "${TIER:-}" = mission-control ] && mc_raw_git_mutation "$t"; then
    rc=0
  fi
  # A worker's wrapped or substituted call of the force-push helper.
  [ "$TIER" != worker ] || [[ $t != *tower-force-push* ]] || ! raw_force_push_call "$t" || rc=0
  shopt -u nocasematch
  [ "$rc" = 1 ] || return 0
  case $t in *"$MCP_TOOL"*) return 0 ;; esac
  return 1
}

# raw_evidence <text> — the text as written, then with its quote and escape
# characters removed (so `me""rge` reads as `merge`) and its escaped newlines
# and tabs read as blanks.
raw_evidence() {
  local t=$1
  raw_evidence_one "$t" && return 0
  t=${t//\\n/ }
  t=${t//\\t/ }
  t=${t//[\"\'\\]/}
  raw_evidence_one "$t"
}

# heredoc_substitution_at <text> — 0 when <text> starts with
# `$(cat <<'DELIM' ... DELIM)` whose body expands nothing (a quoted
# delimiter, or an unquoted one over a body with no `$`, backtick, or
# backslash), setting HS_LEN to its length and HS_BODY to its body. That is
# the idiom a commit message or PR body arrives in; the tokenizer reads it,
# where bash would run it as a substitution, as one non-literal word instead
# of refusing the command (the body stays with its segment for the wrapper
# screens), so a gh api query carried this way still reads as unreadable.
# `<<-` is not folded: its delimiter matching differs.
HS_RE='^\$\([[:space:]]*cat[[:space:]]+<<[[:space:]]*(['"'"'"]?)([A-Za-z0-9_.][A-Za-z0-9_.-]*)(['"'"'"]?)[ '"$TAB"']*'"$NL"
heredoc_substitution_at() {
  local s=$1 m delim rest after body
  [[ $s =~ $HS_RE ]] || return 1
  [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[3]}" ] || return 1
  m=${BASH_REMATCH[0]}
  delim=${BASH_REMATCH[2]}
  rest=${s:${#m}}
  if [ "${rest#"$delim$NL"}" != "$rest" ]; then
    after=${rest#"$delim$NL"}
    body=''
  else
    case $rest in
      *"$NL$delim$NL"*)
        after=${rest#*"$NL$delim$NL"}
        body=${rest%%"$NL$delim$NL"*}
        ;;
      *) return 1 ;;
    esac
  fi
  if [ -z "${BASH_REMATCH[1]}" ]; then
    case $body in
      *'$'* | *'`'* | *\\*) return 1 ;;
    esac
  fi
  after=${after#"${after%%[![:space:]]*}"}
  case $after in
    ')'*) ;;
    *) return 1 ;;
  esac
  HS_LEN=$((${#s} - ${#after} + 1))
  HS_BODY=$body
}

# unparsed_evidence <text> — raw_evidence, or the kickoff push named in any
# spelling. Only the parse decides the kickoff push (kickoff_segment), so a
# command the guard cannot parse is refused when it names it. Every character
# outside the name is dropped before the match, so an empty expansion spliced
# into the name (`kic$()koff`) cannot hide it from the shell.
unparsed_evidence() {
  raw_evidence "$1" && return 0
  lc "$1"
  LC=${LC//[!a-z0-9.-]/}
  case $LC in *"$KICK_NAME"*) return 0 ;; esac
  return 1
}

deny_unanalyzable() {
  emit_deny "$1 and its text names a reserved act (a gh api request, a pull-request flip or merge, the merge helper, the kickoff push, or a git merge, pull, rebase, push, or history rewrite) - refusing (fail closed). Issue that command on its own as a plain simple command."
}

# --------------------------------------------------------------------------
# Tokenizer. Splits the command as written into segments on the unquoted
# control operators, honoring quotes, comments, redirects, and here-documents.
# Per word it records whether the word is literal: free of expansion, an
# escape or `$` outside single quotes, and an unquoted glob or brace (gh's
# `{owner}`, `{repo}`, and `{branch}` placeholders excepted). It refuses
# command and process substitution (bar the data-only heredoc idiom above),
# backticks, ANSI-C quoting, grouping, and a here-document whose end the
# guard cannot place ($-quoted or escaped delimiters, joined lines). An
# unquoted here-document whose body carries a substitution sets
# HEREDOC_SUBST, since bash runs it.
#
# Results: W[] words, WL[] literal flags, WU[] unquoted flags (no quote or
# escape anywhere in the word), WA[] flags for a word whose first `=` comes
# before any quote or escape, WR[] flags for a word after a redirect in its
# segment, WS[] flags for a word with an unquoted expansion, glob or brace,
# which the shell can make several words of, SEG_S[]/SEG_E[] word ranges,
# SEG_TERM[] terminators, SEG_DOC[] here-document bodies, SEG_RD[] flags for a
# segment with a redirect, and SEG_RT[] the raw text of the targets those
# redirects skip.

HEREDOC_SUBST=0
tokenize() {
  local s=$1
  local n=${#s} i=0 c nc ch cur='' have=0 lit=1 uqonly=1 digits_only=1 split=0 fold_doc='' redir=0
  local eq_seen=0 eq_uq=0
  local pending_delims=() pending_tabs=() pending_seg=() pending_quoted=()
  W=()
  WL=()
  WU=()
  WA=()
  WR=()
  WS=()
  SEG_S=()
  SEG_E=()
  SEG_TERM=()
  SEG_DOC=()
  SEG_RD=()
  SEG_RT=()
  local seg_start=0 redir_text='' rstart

  flush_word() {
    if [ "$have" = 1 ]; then
      if [ "$uqonly" = 1 ] && { [ "$cur" = '{' ] || [ "$cur" = '}' ]; }; then
        return 1
      fi
      # The test brackets are words, not globs.
      case "$uqonly:$cur" in
        '1:[' | '1:[[' | '1:]' | '1:]]') lit=1 ;;
      esac
      W[${#W[@]}]=$cur
      WL[${#WL[@]}]=$lit
      WU[${#WU[@]}]=$uqonly
      WA[${#WA[@]}]=$eq_uq
      WR[${#WR[@]}]=$redir
      WS[${#WS[@]}]=$split
    fi
    cur=''
    have=0
    eq_seen=0
    eq_uq=0
    lit=1
    uqonly=1
    digits_only=1
    split=0
    return 0
  }
  flush_seg() {
    flush_word || return 1
    # A command of redirects alone has no words but still runs, and its
    # terminator decides what runs after it, so it keeps a segment.
    if [ "${#W[@]}" -gt "$seg_start" ] || [ "$redir" = 1 ]; then
      SEG_S[${#SEG_S[@]}]=$seg_start
      SEG_E[${#SEG_E[@]}]=${#W[@]}
      SEG_TERM[${#SEG_TERM[@]}]=$1
      SEG_DOC[${#SEG_DOC[@]}]=$fold_doc
      SEG_RD[${#SEG_RD[@]}]=$redir
      SEG_RT[${#SEG_RT[@]}]=$redir_text
    fi
    redir_text=''
    redir=0
    fold_doc=''
    seg_start=${#W[@]}
    return 0
  }
  # read_heredocs — at a newline, consume the bodies of every pending
  # here-document, attaching each to the segment that opened it.
  read_heredocs() {
    local k line cand body
    for k in "${!pending_delims[@]}"; do
      body=''
      while :; do
        if [ "$i" -ge "$n" ]; then
          break
        fi
        line=${s:i}
        line=${line%%"$NL"*}
        i=$((i + ${#line} + 1))
        # bash joins a line ending in an unescaped backslash (an odd run of
        # them) to the next one in an unquoted body before matching the
        # delimiter.
        if [ "${pending_quoted[$k]}" = 0 ]; then
          cand=${line##*[!\\]}
          [ $((${#cand} % 2)) = 0 ] || return 1
        fi
        cand=$line
        [ "${pending_tabs[$k]}" = 0 ] || cand=${cand#"${cand%%[!"$TAB"]*}"}
        # bash tries the line as written before its tabs are stripped, which
        # matters for a delimiter that itself starts with a tab.
        [ "$line" != "${pending_delims[$k]}" ] && [ "$cand" != "${pending_delims[$k]}" ] || break
        body="$body$line$NL"
      done
      if [ "${pending_quoted[$k]}" = 0 ]; then
        # shellcheck disable=SC2016 # the literal `$(` is the pattern
        case $body in *'$('* | *'`'*) HEREDOC_SUBST=1 ;; esac
      fi
      local si=${pending_seg[$k]}
      if [ "$si" -lt "${#SEG_DOC[@]}" ]; then
        SEG_DOC[si]="${SEG_DOC[si]}$body"
      fi
    done
    pending_delims=()
    pending_tabs=()
    pending_seg=()
    pending_quoted=()
  }

  while [ "$i" -lt "$n" ]; do
    c=${s:i:1}
    case $c in
      "'")
        local j=$((i + 1))
        while [ "$j" -lt "$n" ] && [ "${s:j:1}" != "'" ]; do j=$((j + 1)); done
        [ "$j" -lt "$n" ] || return 1
        cur="$cur${s:i+1:j-i-1}"
        have=1
        uqonly=0
        digits_only=0
        i=$((j + 1))
        ;;
      '"')
        local j=$((i + 1)) ch
        while [ "$j" -lt "$n" ]; do
          ch=${s:j:1}
          [ "$ch" != '"' ] || break
          case $ch in
            "\\")
              lit=0
              case ${s:j+1:1} in
                '"' | "\\" | '$' | '`')
                  cur="$cur${s:j+1:1}"
                  j=$((j + 2))
                  continue
                  ;;
                "$NL")
                  # A line continuation: bash drops both characters here too.
                  j=$((j + 2))
                  continue
                  ;;
              esac
              cur="$cur\\"
              ;;
            '`') return 1 ;;
            '$')
              lit=0
              if [ "${s:j+1:1}" = '(' ]; then
                heredoc_substitution_at "${s:j}" || return 1
                cur="$cur\$__PG_HEREDOC__"
                fold_doc="$fold_doc$HS_BODY$NL"
                j=$((j + HS_LEN))
                continue
              fi
              cur="$cur$ch"
              ;;
            *) cur="$cur$ch" ;;
          esac
          j=$((j + 1))
        done
        [ "$j" -lt "$n" ] || return 1
        have=1
        uqonly=0
        digits_only=0
        i=$((j + 1))
        ;;
      "\\")
        nc=${s:i+1:1}
        [ -n "$nc" ] || return 1
        if [ "$nc" = "$NL" ]; then
          i=$((i + 2))
          continue
        fi
        cur="$cur$nc"
        have=1
        lit=0
        uqonly=0
        digits_only=0
        i=$((i + 2))
        ;;
      '`') return 1 ;;
      '$')
        case ${s:i+1:1} in
          "'") return 1 ;;
          '(')
            heredoc_substitution_at "${s:i}" || return 1
            cur="$cur\$__PG_HEREDOC__"
            fold_doc="$fold_doc$HS_BODY$NL"
            have=1
            lit=0
            split=1
            digits_only=0
            i=$((i + HS_LEN))
            continue
            ;;
        esac
        cur="$cur$c"
        have=1
        lit=0
        split=1
        digits_only=0
        i=$((i + 1))
        ;;
      '#')
        if [ "$have" = 0 ]; then
          while [ "$i" -lt "$n" ] && [ "${s:i:1}" != "$NL" ]; do i=$((i + 1)); done
        else
          cur="$cur$c"
          digits_only=0
          i=$((i + 1))
        fi
        ;;
      '<' | '>')
        nc=${s:i+1:1}
        [ "$nc" != '(' ] || return 1
        # An fd designator before the operator (`2>`, or bash's named `{fd}>`)
        # is not an argument, so it is not a word either.
        if [ "$have" = 1 ] && [ "$uqonly" = 1 ] \
          && { [ "$digits_only" = 1 ] || [[ $cur =~ ^\{[A-Za-z_][A-Za-z0-9_]*\}$ ]]; }; then
          cur=''
          have=0
        fi
        flush_word || return 1
        redir=1
        if [ "$c" = '<' ] && [ "$nc" = '<' ] && [ "${s:i+2:1}" != '<' ]; then
          # A here-document: record its delimiter; the body is read at the
          # next newline.
          i=$((i + 2))
          local tabs=0 delim='' quoted=0
          if [ "${s:i:1}" = '-' ]; then
            tabs=1
            i=$((i + 1))
          fi
          while [ "$i" -lt "$n" ] && { [ "${s:i:1}" = ' ' ] || [ "${s:i:1}" = "$TAB" ]; }; do i=$((i + 1)); done
          while [ "$i" -lt "$n" ]; do
            ch=${s:i:1}
            case $ch in
              ' ' | "$TAB" | "$NL" | ';' | '&' | '|' | '<' | '>' | '(' | ')') break ;;
              "'" | '"')
                local q=$ch
                quoted=1
                i=$((i + 1))
                while [ "$i" -lt "$n" ] && [ "${s:i:1}" != "$q" ]; do
                  # Inside double quotes a backslash may escape the next
                  # character, which the delimiter would then lose.
                  [ "$q" = "'" ] || [ "${s:i:1}" != "\\" ] || return 1
                  delim="$delim${s:i:1}"
                  i=$((i + 1))
                done
                [ "$i" -lt "$n" ] || return 1
                ;;
              "\\")
                quoted=1
                i=$((i + 1))
                # A backslash-newline joins the lines instead.
                [ "$i" -lt "$n" ] && [ "${s:i:1}" != "$NL" ] || return 1
                delim="$delim${s:i:1}"
                ;;
              # bash reads $'..' and $".." as quotes here, and drops the $.
              '$') return 1 ;;
              *) delim="$delim$ch" ;;
            esac
            i=$((i + 1))
          done
          [ -n "$delim" ] || return 1
          pending_delims[${#pending_delims[@]}]=$delim
          pending_quoted[${#pending_quoted[@]}]=$quoted
          pending_tabs[${#pending_tabs[@]}]=$tabs
          pending_seg[${#pending_seg[@]}]=${#SEG_S[@]}
          continue
        fi
        i=$((i + 1))
        case ${s:i:1} in
          '>' | '|' | '&' | '<') i=$((i + 1)) ;;
        esac
        while [ "$i" -lt "$n" ] && { [ "${s:i:1}" = ' ' ] || [ "${s:i:1}" = "$TAB" ]; }; do i=$((i + 1)); done
        rstart=$i
        while [ "$i" -lt "$n" ]; do
          case ${s:i:1} in
            ' ' | "$TAB" | "$NL" | ';' | '&' | '|' | '<' | '>') break ;;
            '(' | ')' | '`') return 1 ;;
            '$')
              case ${s:i+1:1} in '(' | "'") return 1 ;; esac
              ;;
            "'")
              i=$((i + 1))
              while [ "$i" -lt "$n" ] && [ "${s:i:1}" != "'" ]; do i=$((i + 1)); done
              [ "$i" -lt "$n" ] || return 1
              ;;
            '"')
              i=$((i + 1))
              while [ "$i" -lt "$n" ] && [ "${s:i:1}" != '"' ]; do
                case ${s:i:1} in
                  '`') return 1 ;;
                  '$') [ "${s:i+1:1}" != '(' ] || return 1 ;;
                  "\\") i=$((i + 1)) ;;
                esac
                i=$((i + 1))
              done
              [ "$i" -lt "$n" ] || return 1
              ;;
            "\\") i=$((i + 1)) ;;
          esac
          i=$((i + 1))
        done
        redir_text="$redir_text ${s:rstart:i-rstart}"
        ;;
      ';' | '&' | '|')
        nc=${s:i+1:1}
        if [ "$c" = '&' ] && [ "$nc" = '>' ]; then
          # `&>` and `&>>` redirect both streams; the target is skipped like
          # any other redirect's.
          flush_word || return 1
          redir=1
          i=$((i + 1))
          continue
        fi
        local term=$c
        i=$((i + 1))
        if [ "$nc" = "$c" ] || { [ "$c" = '|' ] && [ "$nc" = '&' ]; }; then
          term="$c$nc"
          i=$((i + 1))
        fi
        flush_seg "$term" || return 1
        ;;
      "$NL")
        flush_seg "$NL" || return 1
        i=$((i + 1))
        [ "${#pending_delims[@]}" = 0 ] || read_heredocs || return 1
        ;;
      ' ' | "$TAB")
        flush_word || return 1
        i=$((i + 1))
        ;;
      '(' | ')') return 1 ;;
      '{')
        local rest=${s:i}
        case $rest in
          '{owner}'* | '{repo}'*)
            local ph=${rest%%\}*}
            cur="$cur$ph}"
            i=$((i + ${#ph} + 1))
            ;;
          '{branch}'*)
            cur="$cur{branch}"
            i=$((i + 8))
            ;;
          *)
            cur="$cur$c"
            lit=0
            split=1
            i=$((i + 1))
            ;;
        esac
        have=1
        digits_only=0
        ;;
      '*' | '?' | '[' | '}')
        cur="$cur$c"
        have=1
        lit=0
        split=1
        digits_only=0
        i=$((i + 1))
        ;;
      '~')
        [ "$have" = 1 ] || lit=0
        cur="$cur$c"
        have=1
        digits_only=0
        i=$((i + 1))
        ;;
      *)
        if [ "$c" = '=' ] && [ "$eq_seen" = 0 ]; then
          eq_seen=1
          eq_uq=$uqonly
        fi
        cur="$cur$c"
        have=1
        case $c in [0-9]) ;; *) digits_only=0 ;; esac
        i=$((i + 1))
        ;;
    esac
  done
  flush_seg '' || return 1
  [ "${#pending_delims[@]}" = 0 ] || read_heredocs || return 1
  return 0
}

# --------------------------------------------------------------------------
# Small helpers.

# fold_lower <text> — set FOLD to the text with A-Z folded to a-z, all that
# tr's [:upper:] covers under this guard's LC_ALL=C. A tr that fails would fold
# every name to empty, so nothing would match and the call would defer. Short
# text folds by expansion. Long text, where the substitutions grow with the
# square of its matches, takes tr's output only when it ends in the sentinel
# at the input's length with no upper-case letter left, and folds by
# expansion otherwise. Under nocasematch a substitution also rewrites the
# lower-case letter, to itself.
FOLD_UP=ABCDEFGHIJKLMNOPQRSTUVWXYZ
FOLD_LOW=abcdefghijklmnopqrstuvwxyz
fold_lower() {
  local i=0 out
  FOLD=$1
  case $FOLD in *[A-Z]*) ;; *) return 0 ;; esac
  if [ "${#FOLD}" -gt 4096 ]; then
    out=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' && printf x) || out=''
    case $out in
      *[A-Z]*) ;;
      *x)
        if [ "${#out}" = "$((${#1} + 1))" ]; then
          FOLD=${out%x}
          return 0
        fi
        ;;
    esac
  fi
  while [ "$i" -lt 26 ]; do
    FOLD=${FOLD//${FOLD_UP:$i:1}/${FOLD_LOW:$i:1}}
    i=$((i + 1))
  done
}

lower() {
  fold_lower "${1:-}"
  printf '%s' "$FOLD"
}

# timeout_bin — the command that bounds a read: timeout or gtimeout, else the
# bundled runner (stock macOS ships neither), else nothing.
timeout_bin() {
  if command -v timeout >/dev/null 2>&1; then
    printf 'timeout'
  elif command -v gtimeout >/dev/null 2>&1; then
    printf 'gtimeout'
  elif [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/bounded-run.sh" ]; then
    printf 'bounded_run'
  fi
}

# Run through sh rather than its own mode bits, which a plugin copy may drop.
# shellcheck disable=SC2329 # called through the name timeout_bin prints
bounded_run() {
  /bin/sh "$GUARD_DIR/bounded-run.sh" "$@"
}

# bound_secs <env-value> <default> — a positive whole number of seconds.
bound_secs() {
  local v=${1:-$2}
  case $v in
    "" | *[!0-9]* | 0 | 0?*) v=$2 ;;
  esac
  [ "${#v}" -le 4 ] || v=$2
  printf '%s' "$v"
}

TB=''
# need_timeout — run before every bounded read: the bound must exist, and the
# call as a whole must still be inside its own deadline, so a compound command
# cannot stack reads past the point where the hook itself would be cut off.
readonly OVERALL_DEADLINE=40
need_timeout() {
  local remain=$((OVERALL_DEADLINE - SECONDS - 3))
  [ "$remain" -gt 0 ] \
    || emit_deny "the guard's reads for this command took over ${OVERALL_DEADLINE}s, so it stops here - refusing (fail closed). Split the command into shorter ones."
  # Each read is bounded by its own limit or the time left, whichever is less.
  KNOB_B=$KNOB_T
  [ "$KNOB_B" -le "$remain" ] || KNOB_B=$remain
  FETCH_B=$FETCH_T
  [ "$FETCH_B" -le "$remain" ] || FETCH_B=$remain
  [ -n "$TB" ] || TB=$(timeout_bin)
  [ -n "$TB" ] \
    || emit_deny 'no timeout (or gtimeout) binary is on PATH and the bundled bounded-run.sh is missing beside this guard, so the guard cannot bound its policy read - refusing (fail closed). Reinstall planwright.'
}

# A git revision as an argument: no leading dash, no shell or ref-breaking
# characters.
valid_rev() {
  case ${1:-} in
    "" | -* | *[!A-Za-z0-9._/~^@{}:+-]* | *..*) return 1 ;;
  esac
  [ "${#1}" -le 255 ]
}

# A branch name as git accepts it, narrowed.
valid_branch() {
  case ${1:-} in
    "" | -* | /* | */ | *//* | *..* | *[!A-Za-z0-9._/+@-]* | *.lock | *.lock/* | *.) return 1 ;;
    HEAD | @ | .* | */.*) return 1 ;;
  esac
  [ "${#1}" -le 255 ]
}

# A flight branch needs no trailing id here, unlike the launchers'
# scripts/flight-id.sh grammar: branches named before ids existed may still
# carry open pull requests, and the id buys uniqueness, not safety (the
# protected set and the ownership checks bound the act).
is_unit_branch() {
  local re_task='^planwright/[a-z0-9][a-z0-9-]*/task-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?(-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?)?$'
  local re_flight='^planwright/flight/[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
  case $1 in planwright/flight/task-*) return 1 ;; esac
  [[ $1 =~ $re_task ]] || [[ $1 =~ $re_flight ]]
}

# is_spec_family <branch> — 0 when the branch, in any case, is a spec's
# amendment branch (planwright/<spec>/amendment-<digits>) or its spec-rework
# branch: spec branches the protected set does not hold. It reads the shape
# kickoff_scope_names admits, more widely (case-blind, no length cap), which
# only refuses more. scripts/tower-force-push.sh's spec_family keeps the same
# rule; change both together.
is_spec_family() {
  local rest spec leaf
  fold_lower "$1"
  case $FOLD in planwright/?*/?*) ;; *) return 1 ;; esac
  rest=${FOLD#planwright/}
  spec=${rest%%/*}
  leaf=${rest#*/}
  case $spec in flight | -* | *[!a-z0-9-]*) return 1 ;; esac
  case $leaf in
    spec-rework) return 0 ;;
    amendment-?*)
      case ${leaf#amendment-} in *[!0-9]*) return 1 ;; esac
      return 0
      ;;
  esac
  return 1
}

# gitq <dir> <args...> — a local git read, stdout only. Local reads of refs and
# config take no lock and reach no remote, so they run unbounded; the bound
# is for the policy read and the upstream refresh, which can stall.
gitq() {
  local d=$1
  shift
  GIT_OPTIONAL_LOCKS=0 git -C "$d" "$@" 2>/dev/null </dev/null
}

# --------------------------------------------------------------------------
# Knob reads.

# policy_root <dir> — set POLICY_ROOT to the primary checkout of the
# repository <dir> belongs to (the main worktree, from git's common dir), or
# deny. Policy is read there, never from the command's own worktree, so a
# worker's edit to its own .claude/planwright*.yml governs nothing until it
# merges.
POLICY_ROOT_FOR='' POLICY_ROOT=''
policy_root() {
  local dir=$1 common
  [ "$dir" != "$POLICY_ROOT_FOR" ] || return 0
  common=$(gitq "$dir" rev-parse --path-format=absolute --git-common-dir) || common=''
  case $common in
    /*/.git) POLICY_ROOT=${common%/.git} ;;
    *) POLICY_ROOT='' ;;
  esac
  [ -n "$POLICY_ROOT" ] && [ -d "$POLICY_ROOT" ] \
    || emit_deny "the primary checkout of the repository this act runs in could not be found (a bare repository, or not a repository), and the policy is read only from there - refusing (fail closed). Run the command from a worktree of a non-bare clone."
  POLICY_ROOT_FOR=$dir
}

# read_knob <knob> <dir> <legal...> — the resolved value, or a deny. A knob
# read once for a directory is not read again within the call.
KNOB_CACHE=''
read_knob() {
  local knob=$1 dir=$2 v rc=0 ok=0 legal
  shift 2
  case $KNOB_CACHE in
    *"<$knob|$dir|"*)
      v=${KNOB_CACHE#*"<$knob|$dir|"}
      KNOB_VAL=${v%%>*}
      return 0
      ;;
  esac
  need_timeout
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/resolve-policy-knob.sh" ] \
    || emit_deny "the policy resolver is missing beside this guard, so $knob could not be read - refusing (fail closed). Reinstall planwright."
  [ -d "$dir" ] \
    || emit_deny "the directory this act runs in does not exist, so the policy knob $knob cannot be read for it - refusing (fail closed). Run the command from your worktree."
  policy_root "$dir"
  v=$(cd -- "$POLICY_ROOT" 2>/dev/null && PLANWRIGHT_REPO_ROOT=$POLICY_ROOT "$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/resolve-policy-knob.sh" "$knob" 2>/dev/null </dev/null) || rc=$?
  if [ "$rc" = 124 ] || [ "$rc" = 143 ]; then
    emit_deny "reading the policy knob $knob did not finish within ${KNOB_B}s - refusing (fail closed). This is a timeout, not a policy decision: retry, and report a resolver that stays slow."
  fi
  [ "$rc" = 0 ] \
    || emit_deny "the policy knob $knob could not be resolved (resolver exit $rc), so the act it governs is refused (fail closed). Repair the malformed value or install, then retry."
  for legal in "$@"; do
    [ "$v" != "$legal" ] || ok=1
  done
  [ "$ok" = 1 ] \
    || emit_deny "the policy knob $knob resolved to a value the guard does not recognize ($(sanitize_printable "$v" 'unprintable')) - refusing (fail closed). Set it to one of: $*."
  KNOB_VAL=$v
  KNOB_CACHE="$KNOB_CACHE<$knob|$dir|$v>"
}

# check_unprotected <dir> <what> <branch...> — deny when any branch is in the
# protected set (the core floor plus protected_branches), or the set cannot be
# read.
check_unprotected() {
  local dir=$1 what=$2 rc=0 err
  shift 2
  [ "$#" -gt 0 ] || return 0
  need_timeout
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/protected-branch.sh" ] \
    || emit_deny "the protected-set reader is missing beside this guard - refusing $what (fail closed). Reinstall planwright."
  [ -d "$dir" ] \
    || emit_deny "the directory $what runs in does not exist, so the protected set cannot be read for it - refusing (fail closed). Run the command from your worktree."
  policy_root "$dir"
  err=$(cd -- "$POLICY_ROOT" 2>/dev/null && PLANWRIGHT_REPO_ROOT=$POLICY_ROOT "$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/protected-branch.sh" "$@" 2>&1 >/dev/null </dev/null) || rc=$?
  case $rc in
    0) return 0 ;;
    1)
      emit_deny "$what targets a protected branch ($(sanitize_printable "${err#protected-branch: }" 'a protected branch')); main, master, spec branches, and the protected_branches additions are never written by an agent session at any tier. Work on your own unit branch."
      ;;
    2)
      emit_deny "$what names a branch the protected-set reader refuses as a branch name ($(sanitize_printable "${err#protected-branch: }" 'unprintable')) - refusing (fail closed). Name a valid branch."
      ;;
    124 | 143)
      emit_deny "reading the protected set did not finish within ${KNOB_B}s - refusing $what (fail closed). This is a timeout, not a policy decision: retry."
      ;;
    *)
      emit_deny "the protected set could not be read (exit $rc), so $what is refused (fail closed). Repair protected_branches, then retry."
      ;;
  esac
}

# spec_pr_branch_hit <branch...> — 0, with SPB_HIT set to the first, when a
# branch is a spec PR branch outside the protected floor: an amendment
# (planwright/<spec>/amendment-*) or rework (planwright/<spec>/spec-rework*)
# branch, `refs/heads/` stripped and case folded as the protected set is; the
# flight namespace names no spec. The floor leaves these branches off because
# the kickoff push helper publishes an amendment branch from below this hook.
# eval_push decides the record-named worker's merge push before this rule
# (signoff_push_check), so only the pushes it does not admit reach here.
SPB_HIT=''
spec_pr_branch_hit() {
  local b LC # local: lc sets it, and a caller may hold its own
  SPB_HIT=''
  for b in "$@"; do
    lc "$b"
    case ${LC#refs/heads/} in
      planwright/*/*/* | planwright/flight/*) ;;
      planwright/?*/amendment-* | planwright/?*/spec-rework*)
        SPB_HIT=$b
        return 0
        ;;
    esac
  done
  return 1
}

# spec_pr_branch_text <what> — the refusal for SPB_HIT. Only an exact
# planwright/<spec>/amendment-<digits>, <spec> in the spec-id grammar, is
# offered the kickoff push helper, since the helper refuses every other name.
spec_pr_branch_text() {
  local hit=${SPB_HIT#refs/heads/} n spec
  n=${hit##*/amendment-}
  spec=${hit#planwright/}
  spec=${spec%%/*}
  case $hit in
    planwright/?*/amendment-?*)
      case $n:$spec in
        *[!0-9]*:* | *:*[!a-z0-9-]* | *:-*) ;;
        *)
          printf '%s' "$1 targets $(sanitize_printable "$SPB_HIT" 'a spec PR branch'), a spec PR branch (an amendment branch), whose content only its kickoff session publishes, through $KICK_FORM run as its own command; the one other push is the worker its launch record names landing a clean merge of main, by explicit refspec from its own worktree holding the branch, as the command's only act. No other agent push or write reaches it at any tier - refusing. Work on your own unit branch."
          return 0
          ;;
      esac
      ;;
  esac
  printf '%s' "$1 targets $(sanitize_printable "$SPB_HIT" 'a spec PR branch'), a spec PR branch (a spec-rework branch, or an amendment branch the kickoff push helper does not take). The one agent push it takes is the worker its launch record names landing a clean merge of main on planwright/<spec>/spec-rework or planwright/<spec>/amendment-<n>, by explicit refspec from its own worktree holding the branch, as the command's only act; the operator publishes anything else - refusing. Work on your own unit branch."
}

# --------------------------------------------------------------------------
# Repository state.

# current_branch <dir> — the checked-out branch name, or empty.
current_branch() {
  gitq "$1" symbolic-ref --quiet --short HEAD || printf ''
}

# checkout_of <dir> — sets CO_TOP, CO_GD and CO_COMMON to the top, the git
# dir and the git common dir of the checkout <dir> lies in, and CO_LINKED to 1
# for a linked worktree, 0 for a primary checkout; returns 1, all four
# cleared, when git cannot read them.
CO_TOP='' CO_GD='' CO_COMMON='' CO_LINKED=0
checkout_of() {
  local out
  CO_TOP='' CO_GD='' CO_COMMON='' CO_LINKED=0
  [ -d "$1" ] || return 1
  out=$(gitq "$1" rev-parse --path-format=absolute --show-toplevel --git-dir --git-common-dir) || return 1
  case $out in *"$NL"*"$NL"*) ;; *) return 1 ;; esac
  CO_TOP=${out%%"$NL"*}
  out=${out#*"$NL"}
  CO_GD=${out%%"$NL"*}
  CO_COMMON=${out#*"$NL"}
  case $CO_COMMON in *"$NL"*) CO_COMMON='' ;; esac
  [ -n "$CO_TOP" ] && [ -n "$CO_GD" ] && [ -n "$CO_COMMON" ] || {
    CO_TOP='' CO_GD='' CO_COMMON=''
    return 1
  }
  [ "$CO_GD" = "$CO_COMMON" ] || CO_LINKED=1
}

# unit_branch_or_deny <what> <act> [<remedy>] — the session's unit branch and
# the checkout holding it, or a deny; <act> is base-sync for a merge or pull of
# the base or the branch's own remote branch, empty otherwise. <remedy>
# follows a refusal for running off the unit branch. A session
# launched into its unit worktree owns that checkout alone. A session
# launched at a repository's primary checkout holding a branch that is not a
# task or flight branch owns, for a base sync only, the linked worktree of
# that repository its shell is in: the payload cwd is the shell's directory as
# the harness reported it, so a `cd` or -C inside the command never moves it,
# and the shell's location is the only ownership evidence such a launch
# leaves.
UNIT_BRANCH='' UNIT_TOP='' UNIT_GD='' UNIT_DIR='' UNIT_VIA=''
# 1 only once the Bash payload itself carried a non-empty cwd; PAYLOAD_CWD
# falls back to the hook's own directory otherwise, which proves nothing.
CWD_REPORTED=0
unit_branch_or_deny() {
  local what=$1 act=$2 rem=${3:-} pdir=${CLAUDE_PROJECT_DIR:-} b common
  local only="$what is allowed only on the session's own unit branch (a planwright/<spec>/task-<id> or planwright/flight/<name> branch)"
  local rewrite="$what is refused: a session launched at the primary checkout never rewrites history; it only syncs the linked worktree its shell is in (a merge or pull of the PR base or its own remote branch). Leave the rewrite to a session launched into its own worktree."
  if [ -z "$UNIT_BRANCH" ]; then
    [ -n "$pdir" ] && [ -d "$pdir" ] \
      || emit_deny "$what needs the session's unit branch, and the hook received no project directory (CLAUDE_PROJECT_DIR) to read it from - refusing (fail closed)."
    b=$(current_branch "$pdir")
    if is_unit_branch "$b"; then
      checkout_of "$pdir" \
        || emit_deny "$what needs the checkout of the session's project directory, which git could not read - refusing (fail closed)."
      UNIT_BRANCH=$b UNIT_TOP=$CO_TOP UNIT_GD=$CO_GD UNIT_DIR=$pdir UNIT_VIA=project
    else
      [ -n "$b" ] \
        || emit_deny "$only, and this session's project directory has no branch checked out (a detached HEAD, or not a repository) - refusing.$rem"
      checkout_of "$pdir" \
        || emit_deny "$what needs the checkout of the session's project directory, which git could not read - refusing (fail closed)."
      [ "$CO_LINKED" = 0 ] \
        || emit_deny "$only, and this session's project directory, a linked worktree, has $(sanitize_printable "$b" 'another branch') checked out - refusing.$rem"
      [ "$act" = base-sync ] || emit_deny "$rewrite"
      common=$CO_COMMON
      [ "$CWD_REPORTED" = 1 ] \
        || emit_deny "$only; this session was launched at the primary checkout ($(sanitize_printable "$b" 'its branch') checked out), so it syncs only the linked worktree its shell is in, and the hook was told no shell directory - refusing (fail closed).$rem"
      checkout_of "$PAYLOAD_CWD" && [ "$CO_LINKED" = 1 ] && [ "$CO_COMMON" = "$common" ] \
        || emit_deny "$only; this session was launched at the primary checkout ($(sanitize_printable "$b" 'its branch') checked out), so it syncs only the linked worktree of this repository its shell is in, and the shell is in none - refusing. If the session works in its own linked worktree, cd into it as a command of its own first.$rem"
      b=$(current_branch "$PAYLOAD_CWD")
      is_unit_branch "$b" \
        || emit_deny "$only, and the worktree this session's shell is in has $(sanitize_printable "${b:-no branch}" 'an unreadable branch') checked out - refusing.$rem"
      UNIT_BRANCH=$b UNIT_TOP=$CO_TOP UNIT_GD=$CO_GD UNIT_DIR=$PAYLOAD_CWD UNIT_VIA=shell
    fi
  fi
  # Not redundant with the refusal above: that one names the rewrite before
  # the shell checks can deny it as something else; this one covers every
  # later act, which skips the resolution once the unit branch is cached.
  [ "$UNIT_VIA" != shell ] || [ "$act" = base-sync ] || emit_deny "$rewrite"
}

# on_unit_branch <dir> <what> [<act>] [<remedy>] — deny unless <dir> lies in
# the session's own checkout (its top and git dir both, so a same-named branch
# in another checkout, or one whose core.worktree points here, is refused) with
# the unit branch checked out, outside the protected set. Checked per act: a
# compound command's later acts get no pass from the first. <act> and <remedy>
# are unit_branch_or_deny's; <remedy> also follows a refusal for running on
# another branch.
on_unit_branch() {
  local dir=$1 what=$2 b
  unit_branch_or_deny "$what" "${3:-}" "${4:-}"
  b=$(current_branch "$dir")
  [ -n "$b" ] \
    || emit_deny "$what runs where no branch is checked out (a detached HEAD or an unreadable repository) - refusing (fail closed)."
  [ "$b" = "$UNIT_BRANCH" ] \
    || emit_deny "$what would run on $(sanitize_printable "$b" 'another branch'), which is not this session's unit branch ($(sanitize_printable "$UNIT_BRANCH" 'unreadable')) - refusing. Run it in your own worktree.${4:-}"
  if [ "$dir" != "$UNIT_DIR" ]; then
    checkout_of "$dir" \
      || emit_deny "$what runs where git could not read the checkout - refusing (fail closed). Run it in your own worktree."
    [ "$CO_TOP" = "$UNIT_TOP" ] \
      || emit_deny "$what targets a checkout other than this session's own ($(sanitize_printable "$UNIT_TOP" 'its worktree')), though it holds a branch of the same name - refusing. Run it in your own worktree, with no cd or -C into another checkout."
    [ "$CO_GD" = "$UNIT_GD" ] \
      || emit_deny "$what runs through another repository's git directory ($(sanitize_printable "$CO_GD" 'unprintable')) whose core.worktree points at this session's worktree - refusing. Run it in your own worktree."
  fi
  check_unprotected "$dir" "$what" "$b"
  CUR_BRANCH=$b
}

# upstream_of <dir> <branch> — sets UP_REMOTE and UP_BRANCH, empty when none.
upstream_of() {
  local m
  UP_REMOTE=$(gitq "$1" config --get "branch.$2.remote") || UP_REMOTE=''
  m=$(gitq "$1" config --get "branch.$2.merge") || m=''
  UP_BRANCH=${m#refs/heads/}
  [ "$UP_BRANCH" != "$m" ] || UP_BRANCH=''
}

# base_of <dir> — sets BASE_REMOTE and BASE_BRANCH: the unit branch's remote
# (origin when unset) and that remote's default branch as recorded locally;
# then STACK_BRANCH (stack_base_load), so CUR_BRANCH must be set first.
base_of() {
  local head
  BASE_REMOTE=$(gitq "$1" config --get "branch.$CUR_BRANCH.remote") || BASE_REMOTE=''
  case $BASE_REMOTE in "" | .) BASE_REMOTE=origin ;; esac
  head=$(gitq "$1" symbolic-ref --quiet --short "refs/remotes/$BASE_REMOTE/HEAD") || head=''
  BASE_BRANCH=${head#"$BASE_REMOTE"/}
  [ -n "$head" ] && [ "$BASE_BRANCH" != "$head" ] || BASE_BRANCH=main
  stack_base_load "$1"
}

# stack_base_load — sets STACK_BRANCH: the stacked PR's base branch on the
# base remote, from the launch-time session record (never live config, which
# the worker can change), or empty. The record must be one record_usable
# accepts for the unit's worktree, name this unit branch, and carry exactly
# one stack_base on the base remote in the branch grammar.
STACK_BRANCH=''
stack_base_load() { # <dir>
  local top sb
  STACK_BRANCH=''
  top=$(gitq "$1" rev-parse --show-toplevel) || top=''
  [ -n "$top" ] || return 0
  record_usable "$top" || return 0
  record_field unit_branch && [ "$RF" = "$CUR_BRANCH" ] || return 0
  record_field stack_base || return 0
  sb=$RF
  case $sb in "$BASE_REMOTE"/?*) ;; *) return 0 ;; esac
  sb=${sb#"$BASE_REMOTE"/}
  valid_branch "$sb" || return 0
  [ "$sb" != "$BASE_BRANCH" ] || return 0
  STACK_BRANCH=$sb
}

# is_stack_ref <dir> <name> — 0 when the merge source is the stacked base: its
# remote-tracking ref by name and by what git resolves the name to, or a full
# object id equal to that ref's current tip. An abbreviation or an old tip is
# not the base.
is_stack_ref() {
  local d=$1 r=$2 want oid
  [ -n "$STACK_BRANCH" ] || return 1
  want=$(gitq "$d" rev-parse --verify --quiet "refs/remotes/$BASE_REMOTE/$STACK_BRANCH^{commit}") || return 1
  [ -n "$want" ] || return 1
  case $r in
    "$BASE_REMOTE/$STACK_BRANCH" | "refs/remotes/$BASE_REMOTE/$STACK_BRANCH" | "remotes/$BASE_REMOTE/$STACK_BRANCH")
      oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 1
      [ "$oid" = "$want" ]
      return
      ;;
  esac
  case $r in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#r}" = "${#want}" ] && [ "$r" = "$want" ]
}

# is_base_ref <dir> <name> — 0 when the merge source is the PR base: by name,
# and by what git resolves the name to (a local branch or tag called
# origin/main would shadow the remote-tracking ref). A local base branch
# counts only while it holds nothing the remote base lacks; FETCH_HEAD only
# when it holds the base branch fetched from the base remote's own URL.
is_base_ref() {
  local d=$1 r=$2 fh line url base_oid oid
  base_oid=$(gitq "$d" rev-parse --verify --quiet "refs/remotes/$BASE_REMOTE/$BASE_BRANCH^{commit}") || return 1
  [ -n "$base_oid" ] || return 1
  case $r in
    "$BASE_REMOTE/$BASE_BRANCH" | "refs/remotes/$BASE_REMOTE/$BASE_BRANCH" | "remotes/$BASE_REMOTE/$BASE_BRANCH")
      oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 1
      [ "$oid" = "$base_oid" ]
      return
      ;;
    "$BASE_BRANCH" | "refs/heads/$BASE_BRANCH" | "heads/$BASE_BRANCH")
      oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 1
      [ "$oid" = "$(gitq "$d" rev-parse --verify --quiet "refs/heads/$BASE_BRANCH^{commit}")" ] || return 1
      gitq "$d" merge-base --is-ancestor "$oid" "$base_oid"
      return
      ;;
    FETCH_HEAD)
      url=$(gitq "$d" config --get "remote.$BASE_REMOTE.url") || return 1
      [ -n "$url" ] || return 1
      # git may write the URL with trailing slashes and `.git` trimmed.
      local short=${url%%/}
      short=${short%.git}
      short=${short%%/}
      fh=$(gitq "$d" rev-parse --git-path FETCH_HEAD) || return 1
      case $fh in /*) ;; *) fh="$d/$fh" ;; esac
      [ -r "$fh" ] || return 1
      local seen=0
      while IFS= read -r line; do
        case $line in
          *"${TAB}not-for-merge${TAB}"*) continue ;;
          *"${TAB}${TAB}branch '$BASE_BRANCH' of $url" | *"${TAB}${TAB}branch '$BASE_BRANCH' of $short") seen=1 ;;
          *) return 1 ;;
        esac
      done <"$fh"
      [ "$seen" = 1 ]
      return
      ;;
  esac
  return 1
}

# is_base_or_own_branch <remote> <branch> — 0 when a remote branch is the PR
# base or the unit branch's own branch on the base remote.
is_base_or_own_branch() {
  [ "$1" = "$BASE_REMOTE" ] || return 1
  [ "$2" = "$BASE_BRANCH" ] || [ "$2" = "$CUR_BRANCH" ] || { [ -n "$STACK_BRANCH" ] && [ "$2" = "$STACK_BRANCH" ]; }
}

# is_own_remote_ref <dir> <name> — 0 when the merge source is the unit
# branch's own remote-tracking branch on the base remote, by name and by what
# git resolves the name to; 2 when it is spelled as that branch but the ref is
# missing or a local branch or tag of that name points at another commit; 1
# otherwise. A shadow at the same commit is admitted: the merge takes that
# very commit, and the guard refuses a ref change earlier in the command.
is_own_remote_ref() {
  local d=$1 r=$2 want oid
  case $r in
    "$BASE_REMOTE/$CUR_BRANCH" | "refs/remotes/$BASE_REMOTE/$CUR_BRANCH" | "remotes/$BASE_REMOTE/$CUR_BRANCH") ;;
    *) return 1 ;;
  esac
  want=$(gitq "$d" rev-parse --verify --quiet "refs/remotes/$BASE_REMOTE/$CUR_BRANCH^{commit}") || return 2
  oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 2
  [ -n "$want" ] && [ "$oid" = "$want" ] || return 2
}

# refresh_and_check_unpushed <dir> <what> <range> — the never-pushed check:
# refresh the branch's upstream tracking ref, then require that no
# remote-tracking ref contains any commit of the range.
refresh_and_check_unpushed() {
  refresh_upstream "$1" "$2"
  check_unpushed "$@"
}

REFRESHED=''
refresh_upstream() {
  local d=$1 what=$2 rc=0
  upstream_of "$d" "$CUR_BRANCH"
  { [ -n "$UP_REMOTE" ] && [ "$UP_REMOTE" != . ] && [ -n "$UP_BRANCH" ]; } \
    || emit_deny "$what rewrites history, and $(sanitize_printable "$CUR_BRANCH" 'this branch') has no upstream on a remote, so the guard cannot prove the commits were never pushed - refusing. Push the branch with -u once (new commits only), then retry."
  valid_branch "$UP_BRANCH" && [[ $UP_REMOTE =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
    || emit_deny "$what: the branch's upstream is not a shape the guard will fetch - refusing (fail closed). Set a plain remote and branch as the upstream."
  case $REFRESHED in *"<$d|$UP_REMOTE|$UP_BRANCH>"*) return 0 ;; esac
  need_timeout
  # No background maintenance may outlive the hook, and a kill reaches git.
  GIT_TERMINAL_PROMPT=0 "$TB" -k 2 "$FETCH_B" git -C "$d" -c gc.auto=0 -c maintenance.auto=false \
    fetch --quiet --no-tags --no-write-fetch-head \
    --no-recurse-submodules "$UP_REMOTE" "+refs/heads/$UP_BRANCH:refs/remotes/$UP_REMOTE/$UP_BRANCH" \
    </dev/null >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] \
    || emit_deny "$what rewrites history, and refreshing the upstream $(sanitize_printable "$UP_REMOTE/$UP_BRANCH" 'tracking ref') failed (exit $rc), so a commit pushed from another clone could read as never-pushed - refusing (fail closed). Retry when the remote is reachable."
  REFRESHED="$REFRESHED<$d|$UP_REMOTE|$UP_BRANCH>"
}

# check_unpushed <dir> <what> <range> [<base>] — after refresh_upstream. The
# range's knob is unpushed_rewrite while no remote-tracking ref contains a
# commit of it, and draft_rewrite, read from the worktree's launch record,
# once one does. <base> is a rebase's upstream as
# written, or --root or --onto for those forms; empty for an amend, squash,
# or fixup. UNPUSHED_OK is unpushed_rewrite's value, set by the caller.
UNPUSHED_OK=0
check_unpushed() {
  local d=$1 what=$2 range=$3 base=${4:-} all mine
  all=$(gitq "$d" rev-list --count "$range") || all=''
  mine=$(gitq "$d" rev-list --count "$range" --not --remotes) || mine=''
  case "$all:$mine" in
    *[!0-9:]* | :* | *:) emit_deny "$what: the commits it would rewrite could not be listed - refusing (fail closed)." ;;
  esac
  if [ "$all" = "$mine" ]; then
    [ "$UNPUSHED_OK" = 1 ] \
      || emit_deny "unpushed_rewrite is deny, so $what is refused; history stays append-only. Add a new commit instead."
    return 0
  fi
  draft_record_ok "$d" \
    || emit_deny "$what would rewrite $((all - mine)) commit(s) a remote-tracking ref already contains; pushed history stays append-only - refusing. Add a new commit instead."
  draft_range_ok "$d" "$what" "$range" "$base" "$all" "$mine"
}

# draft_record_ok <dir> — 0 when the worktree's own launch record, at the path
# scripts/worker-session-record.sh path prints (never one the environment
# names), is this user's own file outside the worktree naming mission control
# as the launcher, draft_rewrite=allow, this checkout, and its branch; sets
# DR_REMOTE and DR_BASE from its pr_base. Read once per call; any doubt is a 1.
DR_STATE='' DR_REMOTE='' DR_BASE=''
draft_record_ok() {
  local d=$1 top b p pdir ptop size line k v seen=' ' lnch='' drw='' ub='' wr='' pb='' rtop
  case $DR_STATE in
    ok) return 0 ;;
    no) return 1 ;;
  esac
  DR_STATE=no
  [ "$TIER" = worker ] || return 1
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/worker-session-record.sh" ] || return 1
  checkout_of "$d" && [ "$CO_LINKED" = 1 ] || return 1
  top=$CO_TOP
  b=$(current_branch "$d")
  is_unit_branch "$b" || return 1
  need_timeout
  p=$("$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/worker-session-record.sh" path "$top" 2>/dev/null </dev/null) || return 1
  case $p in /?*) ;; *) return 1 ;; esac
  [ -f "$p" ] && [ ! -L "$p" ] && [ -r "$p" ] && [ -O "$p" ] || return 1
  [ -z "$(find "$p" -prune \( -perm -020 -o -perm -002 \) -print 2>/dev/null)" ] || return 1
  pdir=$(cd -P -- "${p%/*}/" 2>/dev/null && pwd) || return 1
  ptop=$(cd -P -- "$top" 2>/dev/null && pwd) || return 1
  case "${pdir%/}/" in "${ptop%/}"/*) return 1 ;; esac
  size=$(wc -c <"$p" 2>/dev/null) || return 1
  [ "${size// /}" -le 4096 ] 2>/dev/null || return 1
  # As strict as the helper's read: every line key=value, no key twice.
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^[a-z_]+= ]] || return 1
    k=${line%%=*}
    v=${line#*=}
    case $seen in *" $k "*) return 1 ;; esac
    seen="$seen$k "
    case $k in
      launcher | draft_rewrite | unit_branch | worktree_root | pr_base) ;;
      *) continue ;;
    esac
    case $k in
      launcher) lnch=$v ;;
      draft_rewrite) drw=$v ;;
      unit_branch) ub=$v ;;
      worktree_root) wr=$v ;;
      pr_base) pb=$v ;;
    esac
  done <"$p"
  [ "$lnch" = mission-control ] && [ "$drw" = allow ] && [ "$ub" = "$b" ] || return 1
  rtop=$(cd -P -- "$wr" 2>/dev/null && pwd) && [ "$rtop" = "$ptop" ] || return 1
  [[ ${pb%%/*} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && valid_branch "${pb#*/}" && [ "${pb#*/}" != "$pb" ] || return 1
  DR_REMOTE=${pb%%/*} DR_BASE=${pb#*/} DR_STATE=ok
}

# draft_range_ok <dir> <what> <range> <base> <all> <never-pushed> — the
# draft-branch rewrite's bounds on a range holding a pushed commit: the
# branch tracks, and was refreshed from, its own remote branch; no remote ref
# but that one contains a commit of the range; a never-pushed commit in it
# also needs unpushed_rewrite; and a rebase lands on the record's PR base or
# the branch's own remote branch. No host call.
draft_range_ok() {
  local d=$1 what=$2 range=$3 base=$4 all=$5 mine=$6 own="$DR_REMOTE/$CUR_BRANCH" rest
  [ "$UNPUSHED_OK" = 1 ] || [ "$mine" = 0 ] \
    || emit_deny "$what would rewrite $mine never-pushed commit(s) beside pushed ones, and unpushed_rewrite is deny: a mixed range needs it as well as draft_rewrite - refusing. Add a new commit instead."
  [ "$UP_REMOTE" = "$DR_REMOTE" ] && [ "$UP_BRANCH" = "$CUR_BRANCH" ] \
    || emit_deny "$what would rewrite pushed commits, and $(sanitize_printable "$CUR_BRANCH" 'this branch') does not track its own remote branch ($(sanitize_printable "$own" 'its remote branch')), so the refresh does not prove what that branch holds - refusing. Set it as the upstream first."
  rest=$(gitq "$d" rev-list --count "$range" --not --exclude="$own" --remotes) || rest=''
  case $rest in
    '' | *[!0-9]*) emit_deny "$what: the commits it would rewrite could not be listed - refusing (fail closed)." ;;
  esac
  [ "$rest" = "$all" ] \
    || emit_deny "$what would rewrite $((all - rest)) commit(s) a remote ref other than $(sanitize_printable "$own" 'the branch'\''s own') contains (the base's or another branch's); the draft-branch rewrite reshapes only the branch's own commits - refusing. Add a new commit instead."
  case $base in
    '') ;;
    --root | --onto)
      emit_deny "$what rebases pushed commits with $base, and the draft-branch rewrite rebases only onto the PR base ($(sanitize_printable "$DR_REMOTE/$DR_BASE" 'the base')) or the branch's own remote branch - refusing."
      ;;
    *)
      draft_base_ok "$d" "$base" \
        || emit_deny "$what rebases pushed commits onto $(sanitize_printable "$base" 'another revision'), which is neither the PR base ($(sanitize_printable "$DR_REMOTE/$DR_BASE" 'the base')) nor the branch's own remote branch ($(sanitize_printable "$own" 'its remote branch')) - refusing. Rebase onto one of those."
      ;;
  esac
}

# draft_base_ok <dir> <name> — 0 when a rebase upstream names the record's PR
# base or the branch's own remote-tracking ref, by name and by the commit git
# resolves the name to.
draft_base_ok() {
  local d=$1 r=$2 ref want oid
  for ref in "$DR_REMOTE/$DR_BASE" "$DR_REMOTE/$CUR_BRANCH"; do
    case $r in
      "$ref" | "refs/remotes/$ref" | "remotes/$ref") ;;
      *) continue ;;
    esac
    want=$(gitq "$d" rev-parse --verify --quiet "refs/remotes/$ref^{commit}") || return 1
    oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 1
    [ -n "$want" ] && [ "$oid" = "$want" ]
    return
  done
  return 1
}

# --------------------------------------------------------------------------
# Classification. Each segment yields CLS (none, deny, or an act needing
# reads) plus its arguments; deny verdicts land in DENY_NOW.

DENY_NOW=''
PENDING=()

# segment_words <seg> — set SW[], SWL[] and SWS[] to the segment's words and
# their literal and splitting flags, after the simple-command prefix
# (assignments, `command`, `exec`, reserved words).
segment_words() {
  local k=${SEG_S[$1]} e=${SEG_E[$1]} w
  SW=()
  SWL=()
  SWS=()
  SW_WRAPPED=0
  SW_GITENV=0
  SW_ASSIGN=0
  SW_CFGENV=0
  while [ "$k" -lt "$e" ]; do
    w=${W[$k]}
    case $w in
      '!' | if | then | else | elif | do | while | until | nocorrect | noglob | builtin | coproc)
        k=$((k + 1))
        continue
        ;;
      time)
        k=$((k + 1))
        while [ "$k" -lt "$e" ]; do
          case ${W[$k]} in
            -p | --) k=$((k + 1)) ;;
            *) break ;;
          esac
        done
        continue
        ;;
      command | exec)
        case ${W[$((k + 1))]:-} in
          -*) SW_WRAPPED=1 ;;
        esac
        k=$((k + 1))
        continue
        ;;
      [A-Za-z_]*=*)
        case ${w%%=*} in
          *[!A-Za-z0-9_+]*) ;;
          *)
            case ${w%%=*} in
              GIT_*) SW_GITENV=1 ;;
              # Where git reads its global configuration from, set or
              # appended to.
              HOME | HOME+ | XDG_CONFIG_HOME | XDG_CONFIG_HOME+) SW_CFGENV=1 ;;
            esac
            SW_ASSIGN=1
            k=$((k + 1))
            continue
            ;;
        esac
        ;;
    esac
    break
  done
  while [ "$k" -lt "$e" ]; do
    SW[${#SW[@]}]=${W[$k]}
    SWL[${#SWL[@]}]=${WL[$k]}
    SWS[${#SWS[@]}]=${WS[$k]}
    k=$((k + 1))
  done
}

# compound_shape <seg> — read the segment's leading reserved words: advance
# CS_DEPTH, the compound commands (if, while, until, for, select, case) open
# at it; set CS_NOFOLLOW when a cd in it may not run in this shell or may fail
# unseen (a `!`, a coproc, an exec, a zsh precommand modifier, a word
# segment_words skips as an assignment that bash runs as a command, or a
# reserved word made a plain command name by quoting or by an assignment,
# command or builtin before it); set CS_NOCD, kept for the rest of the
# command, where CS_DEPTH may be wrong from there so no later cd is followed:
# at a reserved word after a redirect or a zsh modifier, which bash and zsh
# read differently, at a coproc, whose NAME can hide a compound's opener, and
# at a zsh repeat, whose short form has no closing word to count; and set
# CS_LOST, also kept, at a function definition, whose body may change
# directory when called.
CS_DEPTH=0
CS_NOCD=0
CS_LOST=0
compound_shape() {
  local k=${SEG_S[$1]} e=${SEG_E[$1]} prefixed=0 name
  CS_NOFOLLOW=0
  while [ "$k" -lt "$e" ]; do
    case ${W[$k]} in
      '!' | if | then | else | elif | do | while | until | for | select | case | fi | done | 'esac' | \
        time | coproc | function | noglob | nocorrect | repeat)
        if [ "$prefixed" = 2 ] || [ "${WR[$k]}" = 1 ]; then
          CS_NOCD=1
          return 0
        fi
        if [ "${WU[$k]}" != 1 ]; then
          CS_NOFOLLOW=1
          return 0
        fi
        # After an assignment or command, a reserved word is a plain command
        # name, but zsh still reads a modifier as one.
        if [ "$prefixed" = 1 ]; then
          case ${W[$k]} in
            noglob | nocorrect) ;;
            *)
              CS_NOFOLLOW=1
              return 0
              ;;
          esac
        fi
        ;;
      command | builtin)
        prefixed=1
        k=$((k + 1))
        continue
        ;;
      exec)
        # exec never runs the cd builtin: it replaces the shell with a cd
        # program where one exists, and otherwise, under execfail, the shell
        # carries on in the old directory.
        CS_NOFOLLOW=1
        return 0
        ;;
      [A-Za-z_]*=*)
        name=${W[$k]%%=*}
        case $name in
          *[!A-Za-z0-9_+]*) return 0 ;;
        esac
        name=${name%+}
        case "${WA[$k]}:$name" in
          *+* | 0:*)
            CS_NOFOLLOW=1
            return 0
            ;;
        esac
        prefixed=1
        k=$((k + 1))
        continue
        ;;
    esac
    case ${W[$k]} in
      noglob | nocorrect)
        CS_NOFOLLOW=1
        prefixed=2
        ;;
      '!') CS_NOFOLLOW=1 ;;
      coproc)
        CS_NOFOLLOW=1
        CS_NOCD=1
        ;;
      repeat)
        CS_NOFOLLOW=1
        CS_NOCD=1
        return 0
        ;;
      if | while | until) CS_DEPTH=$((CS_DEPTH + 1)) ;;
      then | else | elif | do) ;;
      time)
        while [ "$((k + 1))" -lt "$e" ]; do
          case ${W[$((k + 1))]} in
            -p | --) k=$((k + 1)) ;;
            *) break ;;
          esac
        done
        ;;
      for | select | case)
        CS_DEPTH=$((CS_DEPTH + 1))
        return 0
        ;;
      fi | done | 'esac')
        [ "$CS_DEPTH" = 0 ] || CS_DEPTH=$((CS_DEPTH - 1))
        return 0
        ;;
      function)
        CS_LOST=1
        return 0
        ;;
      *) return 0 ;;
    esac
    k=$((k + 1))
  done
}

# segment_text <seg> — set SEG_TEXT to the segment's words and its
# here-document body (a variable, not output: this runs per segment).
segment_text() {
  local k=${SEG_S[$1]} e=${SEG_E[$1]}
  SEG_TEXT=''
  while [ "$k" -lt "$e" ]; do
    SEG_TEXT="$SEG_TEXT ${W[$k]}"
    k=$((k + 1))
  done
  SEG_TEXT="$SEG_TEXT$NL${SEG_DOC[$1]}"
}

deny_now() {
  [ -n "$DENY_NOW" ] || DENY_NOW=$1
}

# tower_floor — 0 at a tier that carries the tower's denials.
tower_floor() {
  case ${TIER:-} in
    tower | mission-control) return 0 ;;
  esac
  return 1
}

# Repository state an earlier segment of the same command changes before a
# later one runs; every segment is checked against the state as it is now, so
# a reserved act after such a change cannot be checked and is refused.
ST_CFG=0
# A segment that may have set a filter program, or moved where git reads its
# configuration: a git config naming a filter key, an include, an editor or a
# word the shell may still expand; a clone or init; an alias; a GIT_
# variable assigned or exported; or HOME or XDG_CONFIG_HOME set, dropped or
# bound, whether assigned in a segment of its own or by any spelling
# names_cfgenv reads. It, ST_REF, ST_CFG
# and ST_HEAD are also read once every segment is classified
# (kickoff_text_check).
ST_FILT=0
ST_REF=0
ST_FETCH=0
ST_FETCHSPEC=0
ST_PUSH=0
ST_HEAD=0
GIT_ENV_SET=0
# CFGENV_SET: an earlier segment may have set, dropped or bound HOME or
# XDG_CONFIG_HOME, where git reads its global configuration (names_cfgenv);
# G_CFGENV: that, or this git segment's own prefix.
CFGENV_SET=0
G_CFGENV=0

RESERVED_WORD_RE='^(merge|pull|rebase|push|commit|ready|api|--am.*|--sq.*|--fix.*)$'
# A command word that is one variable naming a directory, then a literal
# path: `"$ROOT/scripts/x.sh"`. Any other expanded command word could be git.
# shellcheck disable=SC2016 # a regex; `$` is literal
RE_ROOTED_SCRIPT='^\$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)/[^$`]+$'

# names_cfgenv <builtin> — 0 when the segment in SW[] may set or drop HOME or
# XDG_CONFIG_HOME: a name word naming one bare, subscripted (HOME[0] makes it
# an array, which is not exported), assigned, or attached to an option
# (printf -vHOME, read -aHOME); a name word the shell still expands (an
# expansion, a brace or an unquoted glob, which the tokenizer marks not
# literal), since it could build either; a name whose subscript is other
# than a plain number, which the shell evaluates as arithmetic even quoted
# (a[HOME=1]); or any nameref, which a later assignment can bind to either.
# Only name words are read: a for or select loop's names before its `in`
# (zsh takes several), printf's -v target before its format, getopts' name
# operand, and not the value a read or mapfile value option takes, attached
# or as the next word (-rp). A declaration's value is not split, so only its
# name need be literal, though a compound value it evaluates counts; any
# other builtin's non-literal word counts whole, since splitting could make
# it a name. A quoted name is what it spells, and a longer name sharing the
# prefix (HOMEBREW_*) is not it.
names_cfgenv() {
  local w wl cl pre iscl nm lhs sub vopts='' vbefore='' k=1 n=${#SW[@]} skipv=0 pos=0 decl=0 aopt=0
  case $1 in
    for | select)
      n=1
      while [ "$n" -lt "${#SW[@]}" ] && [ "${SW[$n]}" != in ]; do
        n=$((n + 1))
      done
      ;;
    export | declare | typeset | readonly | local) decl=1 ;;
    read)
      vopts=dinNptu
      vbefore=dinNptua
      ;;
    mapfile | readarray)
      vopts=dnOsuCc
      vbefore=$vopts
      ;;
  esac
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    wl=${SWL[$k]:-0}
    k=$((k + 1))
    if [ "$skipv" = 1 ]; then
      skipv=0
      continue
    fi
    case $1 in
      printf)
        case $w in
          -v)
            # A -v with nothing after it names nothing.
            [ "$k" -lt "$n" ] || return 1
            w=${SW[$k]}
            wl=${SWL[$k]:-0}
            k=$((k + 1))
            ;;
          -v?*) w=${w#-v} ;;
          *) return 1 ;;
        esac
        ;;
      getopts)
        # One leading -- is dropped before the optstring; k already points
        # past this word, so 2 is the first operand.
        [ "$k$w" != 2-- ] || continue
        pos=$((pos + 1))
        [ "$pos" = 2 ] || continue
        ;;
      readonly)
        case $w in -*[aA]*) aopt=1 ;; esac
        ;;
    esac
    # A read or mapfile value option (one of vopts) takes the next word when
    # it ends a cluster with no other value option, nor read's -a (which
    # takes the array's name), before it, and the rest of the word when it
    # does not, which is then a value, not a name. A word the shell expands
    # is a cluster only when nothing but plain letters stands before its
    # first value letter, so an expansion can be the value (-p"$PS") but
    # never build an option (-{,}p); otherwise it counts below, as any
    # non-literal word does.
    if [ -n "$vopts" ]; then
      case $w in
        -[!-]*)
          cl=${w#-}
          pre=${cl%%["$vopts"]*}
          iscl=1
          if [ "$wl" != 1 ]; then
            case $pre in "$cl" | *[!A-Za-z]*) iscl=0 ;; esac
          fi
          if [ "$iscl" = 1 ]; then
            case $cl in
              *["$vopts"])
                case ${cl%?} in *["$vbefore"]*) ;; *) skipv=1 ;; esac
                ;;
            esac
            case $pre in
              "$cl" | *a*) ;;
              *) continue ;;
            esac
          fi
          ;;
      esac
    fi
    # The name ends at its first [ or =. Its subscript is cut at the first ]:
    # a plain number holds no ], so a cut that leaves a plain number is that
    # number, and any other subscript counts, since the shell evaluates it as
    # arithmetic. Cuts here and below are suffix removals and offsets,
    # linear on a long word, where a prefix removal such as ${w#*\[} or
    # ${w#*=} would not be.
    nm=${w%%[=[]*}
    if [ "${w:${#nm}:1}" = '[' ]; then
      sub=${w:$((${#nm} + 1))}
      sub=${sub%%]*}
      case $sub in '' | *[!0-9]*) return 0 ;; esac
    fi
    case "$decl:$w" in
      1:*=*)
        # A quoted compound value ('([HOME=1]=x)', one that starts with (
        # and ends with )) is evaluated by declare, typeset and local, since
        # the name may already be an array, and by readonly given -a or -A;
        # export never evaluates it. The value sets a name only through a
        # subscript or an expansion, so it counts when it holds [ or $. Only
        # an unsubscripted name is read here, though under -a or -A bash also
        # evaluates the value given to a subscripted name.
        lhs=${w%%=*}
        case ${w:${#nm}:1}${w:$((${#lhs} + 1)):1}${w:$((${#w} - 1))}:$1:$aopt in
          '=()':declare:* | '=()':typeset:* | '=()':local:* | '=()':readonly:1)
            case ${w:$((${#lhs} + 1))} in *'['* | *'$'*) return 0 ;; esac
            ;;
        esac
        case $nm in *'$'* | *'`'* | *'{'* | *'*'* | *'?'*) [ "$wl" = 1 ] || return 0 ;; esac
        ;;
      *) [ "$wl" = 1 ] || return 0 ;;
    esac
    case $w in
      HOME | HOME=* | HOME+=* | 'HOME['* | XDG_CONFIG_HOME | XDG_CONFIG_HOME=* | XDG_CONFIG_HOME+=* | 'XDG_CONFIG_HOME['*) return 0 ;;
      -*[av]HOME | -*[av]'HOME['* | -*[av]XDG_CONFIG_HOME | -*[av]'XDG_CONFIG_HOME['*) return 0 ;;
      -*n*)
        case $1 in declare | typeset | local) return 0 ;; esac
        ;;
    esac
  done
  return 1
}

# lc <word> — set LC to the word in lower case, with no fork for a word of
# up to 4096 bytes (this runs per word on every guarded call).
lc() {
  fold_lower "$1"
  LC=$FOLD
}

# runs_force_push_helper <lowercased command name> — 0 when the segment runs
# the tower's force-push helper, directly or as a shell's script operand.
runs_force_push_helper() {
  local w
  [ "$1" = tower-force-push.sh ] && return 0
  case $1 in
    bash | sh | zsh | dash | ksh | mksh | busybox | env | nohup | nice | timeout | gtimeout | exec | command) ;;
    full-suite-run.sh | fleet-dispatch-env.sh | detached-run.sh | bounded-run.sh | compute-route.sh) ;;
    *) return 1 ;;
  esac
  for w in "${SW[@]:1}"; do
    lc "${w##*/}"
    [ "$LC" = tower-force-push.sh ] && return 0
  done
  return 1
}

# tower_wrapped_git_alias — 0 when a wrapped segment's words run git with a
# subcommand that is not a literal builtin. The joined text the raw fallback
# reads has lost the word boundaries, so a quoted global-option value holding
# a space could hide the alias there; the words still carry them.
tower_wrapped_git_alias() {
  local i=1 n=${#SW[@]} k
  while [ "$i" -lt "$n" ]; do
    if [ "${SW[$i]##*/}" = git ]; then
      k=$((i + 1))
      while [ "$k" -lt "$n" ]; do
        case ${SW[$k]} in
          -C | -c | --config-env | --git-dir | --work-tree | --namespace | --super-prefix | --attr-source | --list-cmds)
            k=$((k + 2))
            ;;
          -p | -P | --paginate | --no-pager | --no-replace-objects | --no-lazy-fetch | --no-optional-locks | \
            --no-advice | --literal-pathspecs | --glob-pathspecs | --noglob-pathspecs | --icase-pathspecs | --bare | \
            -C?* | -c?* | --*=*)
            k=$((k + 1))
            ;;
          -*) return 0 ;;
          *) break ;;
        esac
      done
      if [ "$k" -lt "$n" ]; then
        [ "${SWL[$k]}" = 1 ] || return 0
        case " $GIT_BUILTINS " in *" ${SW[$k]} "*) ;; *) return 0 ;; esac
      fi
    fi
    i=$((i + 1))
  done
  return 1
}

tower_wrapped_git_check() {
  [ "$TIER" != tower ] || ! tower_wrapped_git_alias \
    || deny_now "this command runs git through a wrapper where the guard cannot read its subcommand as a literal git builtin (an alias, an expansion, or one behind a global option the guard does not know) - refusing (fail closed). Issue the git command directly."
}

# --------------------------------------------------------------------------
# The kickoff sign-off push. scripts/kickoff-spec-push.sh pushes a spec's own
# sign-off branch, which the protected set (the spec branch) or the spec PR
# branch rule (an amendment branch) otherwise refuses to every agent session;
# eval_push's record-named merge push is the one other route there.
# Only a worker whose launch scope (PLANWRIGHT_WORKER_SCOPE in the
# hook's environment, which a command's inline assignment cannot change) names
# that spec's kickoff may run it: kickoff-<spec>, from the spec branch or any of
# its amendment branches (planwright/<spec>/amendment-<n>), or an amendment
# kickoff's kickoff-<spec>-a<n> (kickoff_amendment_scope), from
# planwright/<spec>/amendment-<n> alone. Any other session is refused: from the
# spec branch with the text a push to that branch gets, elsewhere as not the
# kickoff, naming the branch checked out (the one the helper pushes). A run
# the guard cannot read is refused. A mention that is no run (a read, a stage
# or a printed note) passes to the ordinary rules, and what a mention pipes
# into must itself only read or print it.

KICK_SEEN=0
KICK_PASSED=0
KICK_PIPED=0
KICK_VAR=0
KICK_DIR=''
KICK_DIR_OK=0
KICK_HEAD_MOVED=0
KICK_BESIDE=0
# KGR_FILT: the last git read kickoff_cmd_reads passed is one a filter program
# runs for; KGR_INC: and its repository has a conditional include (KFS_INC,
# from kick_filter_set); KGR_STEP: its subcommand. KICK_FILT_PASSED,
# KICK_INC_PASSED: a mention of the script passed as such; KICK_FILT_STEP: the
# subcommand of the first that did.
KGR_FILT=0
KGR_INC=0
KGR_STEP=''
KFS_INC=0
KICK_FILT_PASSED=0
KICK_INC_PASSED=0
KICK_FILT_STEP=''
# A directory change after such a mention: a loop can run the mention again
# in a repository the guard never read.
KICK_CD_AFTER=0
KICK_NAME=kickoff-spec-push
KICK_FILE=kickoff-spec-push.sh
KICK_FORM="<installed root>/scripts/kickoff-spec-push.sh <spec>"

# The script is matched as a run of it, never as any word that merely contains
# its name: a test file, a note, or a path that reads or stages it is not a run.
# A word is the script when its basename is exactly its name, and a mention of
# it passes only to a command known to read, stage or print its arguments.

# kickoff_named <word> — 0 when the word's basename is the kickoff push.
kickoff_named() {
  lc "${1##*/}"
  case $LC in "$KICK_NAME" | "$KICK_FILE") return 0 ;; esac
  return 1
}

# kick_tally <text> — set KT to how many times the script's name stands in
# <text> (case folded), not as the tail of a longer name such as
# test-kickoff-spec-push.sh nor the head of one such as kickoff-spec-push-x.sh,
# except a name glued to a single-dash option word (-Okickoff-spec-push.sh),
# which git takes as a command to run. The @ in the token's delimiters is the
# quote mark kick_count substitutes.
# What follows the name otherwise counts, so a glob or a wildcard on it is
# still a mention; so does a digit before it, where an empty positional
# parameter ($1) can sit.
kick_tally() {
  local s=$1 before after head tok
  lc "$s"
  s=$LC
  KT=0
  while [[ $s == *"$KICK_NAME"* ]]; do
    head=${s%%"$KICK_NAME"*}
    s=${s#*"$KICK_NAME"}
    before=${head: -1}
    after=${s:0:1}
    case $before in
      [A-Za-z]) # a name glued to a short option (-Okickoff-spec-push.sh) still counts
        tok=${head##*[[:space:]\;\|\&\(\)\<\>@]}
        case $tok in
          --* | -) continue ;;
          -?*) ;;
          *) continue ;;
        esac
        ;;
      [_.-]) continue ;;
    esac
    case $after in
      [A-Za-z0-9_-]) ;;
      *) KT=$((KT + 1)) ;;
    esac
  done
}

# kick_count <text> — set KC to the larger of the tally with quotes and
# backslashes dropped (a name spliced by them still runs) and the tally with
# each replaced by a mark (a quote after a variable, $S'kickoff-spec-push.sh',
# is no longer part of a longer name).
kick_count() {
  # A backslash-newline inside double quotes or unquoted is a line continuation
  # the shell removes, so it splices a name.
  local joined=${1//\\"$NL"/} dropped marked
  dropped=${joined//[\"\'\\]/}
  marked=${joined//[\"\'\\]/@}
  kick_tally "$dropped"
  KC=$KT
  kick_tally "$marked"
  [ "$KT" -le "$KC" ] || KC=$KT
}

# kickoff_verb_class <word> — set KV to how a bare command word treats its
# arguments: reader (reads, counts or stages the files it is given; find, sed
# and chmod only with arguments kickoff_args_safe accepts), text
# (prints them), git (decided by its subcommand), or empty for anything else.
kickoff_verb_class() {
  KV=''
  case $1 in
    */*) return 0 ;;
    grep | egrep | fgrep | rg | cat | head | tail | wc | ls | stat | file | diff | cmp | cut | tr | nl | od | \
      find | sed | chmod | sha256sum | sha1sum | md5sum | shasum | b2sum | shellcheck | shfmt | realpath | readlink | basename | dirname | test | '[')
      KV=reader
      ;;
    echo | printf) KV=text ;;
    git) KV=git ;;
  esac
}

# kick_cfg_has <moved> <key-regexp> — 0 when a configured key matches, or when
# the repository the command reads cannot be placed (<moved> is 1, or the
# directory is unknown) or its configuration cannot be read, or another
# segment or a HOME the command sets may have changed it, where one could be
# set.
kick_cfg_has() {
  [ "$1" = 0 ] && [ "$KICK_DIR_OK" = 1 ] || return 0
  # Whatever may set a filter program (ST_FILT, another global configuration)
  # may set a diff driver too.
  [ "$ST_FILT" = 0 ] && [ "${SW_CFGENV:-0}" = 0 ] || return 0
  kick_cfg_matches "$KICK_DIR" "$2"
}

# kick_filter_set <dir> <dir-ok> — 0 when a filter program
# (filter.<driver>.clean, smudge or process) may run in <dir>: one is
# configured, or the configuration cannot be read; an earlier segment may
# have set one (ST_FILT); git reads its global configuration from a HOME or
# XDG_CONFIG_HOME the command sets; or the directory cannot be placed. A
# missing directory runs nothing, since git stops on it, but only when the
# command is this one segment: any other segment, even one after it in a loop
# or beside it in the background, may make it, with any configuration. Sets
# KFS_INC when the configuration has a conditional include, which counts as a
# filter set once ST_REF, ST_CFG or ST_HEAD is.
kick_filter_set() {
  KFS_INC=0
  [ "$ST_FILT" = 0 ] && [ "${SW_CFGENV:-0}" = 0 ] && [ "$2" = 1 ] || return 0
  if [ ! -d "$1" ]; then
    [ "${#SEG_S[@]}" = 1 ] && return 1
    return 0
  fi
  local out rc=0
  out=$(gitq "$1" config --name-only --get-regexp '^(filter\..*\.(clean|smudge|process)|includeif\..*)$') || rc=$?
  [ "$rc" -le 1 ] || return 0
  case $NL$out in *"${NL}filter."*) return 0 ;; esac
  [ -n "$out" ] || return 1
  # A conditional include (onbranch, hasconfig:remote) can start to apply
  # once another segment changes the branch, the remotes or the commit: one
  # before this segment is read here, one after it (a loop or a background
  # job can run it first) at kickoff_text_check.
  KFS_INC=1
  [ "$ST_REF" = 1 ] || [ "$ST_CFG" = 1 ] || [ "$ST_HEAD" = 1 ]
}

# kick_cfg_matches <dir> <key-regexp> — 0 when a key in <dir>'s configuration
# matches, or when git cannot read that configuration (exit 1 is no match;
# a malformed or unreadable file proves nothing).
kick_cfg_matches() {
  local out rc=0
  out=$(gitq "$1" config --get-regexp "$2") || rc=$?
  [ "$rc" -le 1 ] || return 0
  [ -n "$out" ]
}

# kickoff_git_reads — 0 when the segment is a git read or stage of its
# arguments: no option but -C before the subcommand (a -c could set a pager or
# helper to the script), a subcommand that does not run its arguments, and no
# diff driver or filter program that may run on them.
kickoff_git_reads() {
  local k=1 j w moved=0 noext=0 notext=0 patchy=0 colon=0 bare=0 filt=0 fdir=$KICK_DIR fok=$KICK_DIR_OK
  while [ "$k" -lt "${#SW[@]}" ]; do
    case ${SW[$k]} in
      -C)
        moved=1
        k=$((k + 1))
        if [ "${SWL[$k]:-0}" != 1 ]; then
          fok=0
        else
          case ${SW[$k]} in
            /*) fdir=${SW[$k]} ;;
            *) fdir="$fdir/${SW[$k]}" ;;
          esac
        fi
        k=$((k + 1))
        ;;
      -*) return 1 ;;
      add | diff | show | log | status | blame | annotate | ls-files | ls-tree | grep | rm | restore | commit | \
        shortlog | diff-tree | cat-file | check-ignore | whatchanged)
        # git grep -O<command> (bundled, or the long form in any unambiguous
        # abbreviation) runs <command> on the files it matched, and --output
        # writes a copy of what it prints. --ext-diff (in any abbreviation)
        # runs the configured external diff program on the file.
        j=$((k + 1))
        while [ "$j" -lt "${#SW[@]}" ]; do
          case ${SW[$j]} in
            --)
              # A path after -- limits a commit's patch; a blob ignores it.
              [ $((j + 1)) -ge "${#SW[@]}" ] || bare=1
              break
              ;;
            # git cat-file takes any unambiguous prefix of --textconv, down to
            # --t, so git log's --text is refused beside the script too.
            --op* | --ou* | --e | --ex | --ext | --ext-* | --t | --te | --tex | --text | --textc*) return 1 ;;
            --no-ext-diff) noext=1 ;;
            --no-textconv) notext=1 ;;
            --patch* | --unified* | --binary | --remerge-diff | --dd | --cc | --stat* | --numstat | \
              --shortstat | --word-diff*)
              patchy=1
              ;;
            # git cat-file --filters (in any abbreviation) runs a configured
            # filter program on the blob it prints. A --filter spelling is
            # refused on every subcommand, which git rejects outside cat-file.
            --filter*) return 1 ;;
            --fi*) [ "${SW[$k]}" != cat-file ] || return 1 ;;
            --*) ;;
            -*O*) return 1 ;;
            # -L<range>:<file> prints a patch even beside a <rev>:<path>, and
            # -U<n> implies one.
            -*[pucGSLU]*) patchy=1 ;;
            # An option word never names a blob, so a colon in it is no <rev>:<path>.
            -*) ;;
            # A commit can be named with a colon in it (:/<text>, @{12:00},
            # ^{/<text>}), so such a word is never read as a <rev>:<path>.
            :/* | *\{*) bare=1 ;;
            *:*) colon=1 ;;
            *) bare=1 ;;
          esac
          j=$((j + 1))
        done
        # A commit shown by git show, and the history of git log -p, are
        # patches; git log alone and a blob (git show <rev>:<path>) are not.
        # The guard cannot tell an option's separate value (--author a:b) from
        # a <rev>:<path>, nor a bare rev from a path, so git show reads as a
        # blob only when every word but its options is a plain <rev>:<path>.
        [ "${SW[$k]}" != show ] || { [ "$colon" = 1 ] && [ "$bare" = 0 ]; } || patchy=1
        # The commands that format a file through a configured program: git diff
        # runs diff.external (or a diff.<driver>.command) on every file by
        # default, and --no-ext-diff is the only way to read it with one set; a
        # diff.<driver>.textconv filter runs for these too, which --no-textconv
        # stops (blame has no such option). A git config change earlier in the
        # same command may have set any of them, as may whatever may set a
        # filter program (kick_cfg_has), and where the repository cannot be
        # read (git -C, an unplaced directory) they count as set.
        case ${SW[$k]} in
          diff | log | show | blame | annotate | whatchanged)
            [ "$ST_CFG" = 0 ] || return 1
            if [ "${SW[$k]}" = diff ] && [ "$noext" = 0 ]; then
              kick_cfg_has "$moved" '^diff\.(external|.*\.command)$' && return 1
            fi
            case ${SW[$k]} in diff | blame | annotate) patchy=1 ;; esac
            [ "${SW[$k]}" != blame ] && [ "${SW[$k]}" != annotate ] || notext=0
            if [ "$patchy" = 1 ] && [ "$notext" = 0 ]; then
              kick_cfg_has "$moved" '^diff\..*\.textconv$' && return 1
            fi
            ;;
        esac
        # A filter program (filter.<driver>.clean, smudge or process) runs on
        # the file's content when one of these stages, commits, restores,
        # compares, removes or blames it, and git ls-files runs it to find
        # modified files. .gitattributes is not read: an attribute can come
        # from a file the guard does not read, or be written earlier in the
        # same command, so any configured filter counts.
        case ${SW[$k]} in
          add | status | diff | restore | rm | commit | blame | annotate) filt=1 ;;
          ls-files)
            for w in "${SW[@]:$((k + 1))}"; do
              case $w in --) break ;; --m*) filt=1 ;; --*) ;; -*m*) filt=1 ;; esac
            done
            ;;
        esac
        if [ "$filt" = 1 ]; then
          ! kick_filter_set "$fdir" "$fok" || return 1
          KGR_INC=$KFS_INC
        fi
        KGR_FILT=$filt
        KGR_STEP=${SW[$k]}
        return 0
        ;;
      *) return 1 ;;
    esac
  done
  return 1
}

# kickoff_mention_passes <mentions> <segment> — 0 when every one of the
# segment's <mentions> of the script is an argument its command only reads,
# stages or prints. A mention outside the command's words (an assignment before
# it, such as GIT_EXTERNAL_DIFF=..., or a here-document body), an option word
# that carries the name (--pre=..., -O...), and a printed word that is the
# script itself (which could be piped into a shell) all fail; git's --grep=
# carries a search pattern, so it alone may carry the name. The command itself
# must pass kickoff_cmd_reads.
kickoff_mention_passes() {
  local w seen=0
  kickoff_cmd_reads "$2" || return 1
  for w in "${SW[@]}"; do
    kick_count "$w"
    seen=$((seen + KC))
    if [ "$KC" -gt 0 ]; then
      # git log --grep=<name> searches messages for the text; it runs nothing.
      case $w in --grep=*) [ "$KV" = git ] || return 1 ;; -*) return 1 ;; esac
    fi
    [ "$KV" != text ] || ! kickoff_named "$w" || return 1
  done
  [ "$seen" = "$1" ]
}

# kickoff_args_safe — 0 when the segment's arguments cannot make find, sed or
# chmod run or write anything: find with no -exec, -ok, -fprint, -fls or
# -delete; sed only as -n with a line-print address; chmod only with a mode
# word and no option.
kickoff_args_safe() {
  local w k
  case ${SW[0]} in
    find)
      for w in "${SW[@]}"; do
        case $w in -exec* | -ok* | -fprint* | -fls | -delete) return 1 ;; esac
      done
      ;;
    sed)
      [ "${SW[1]:-}" = -n ] && [[ ${SW[2]:-} =~ ^[0-9]+(,[0-9$]+)?p$ ]] || return 1
      for ((k = 3; k < ${#SW[@]}; k++)); do
        case ${SW[$k]} in -*) return 1 ;; esac
      done
      ;;
    chmod)
      [[ ${SW[1]:-} =~ ^([0-7]{3,4}|[ugoa]*[-+=][rwxXst]+(,[ugoa]*[-+=][rwxXst]+)*)$ ]] || return 1
      for ((k = 2; k < ${#SW[@]}; k++)); do
        case ${SW[$k]} in -*) return 1 ;; esac
      done
      ;;
  esac
}

# kickoff_cmd_reads <segment> — 0 when the segment's command only reads,
# stages or prints its arguments, whatever they name: no redirect, no GIT_
# variable in effect, a command known to read, and arguments that cannot make
# it run one (a GIT_ variable can name a helper git runs on the file; a
# redirect could save a copy or wrapper of the script that a later command runs
# without its name; rg's --pre and --hostname-bin take the next word as a
# command to run on each file, so rg refuses them even when that word does not
# carry the name). Set KV to the command's class.
kickoff_cmd_reads() {
  local w
  KGR_FILT=0
  KGR_INC=0
  KGR_STEP=''
  [ "${SEG_RD[$1]:-0}" = 0 ] || return 1
  [ "$GIT_ENV_SET" = 0 ] && [ "$SW_GITENV" = 0 ] || return 1
  kickoff_verb_class "${SW[0]}"
  case $KV in
    reader) kickoff_args_safe || return 1 ;;
    text) ;;
    git) kickoff_git_reads || return 1 ;;
    *) return 1 ;;
  esac
  for w in "${SW[@]}"; do
    case $w in
      --pre* | --hostname-bin*) [ "${SW[0]}" != rg ] || return 1 ;;
      # An expansion can spell an option the checks above match literally
      # (-ex${Z}ec, ${Z}--pre), so a word that starts with one, or an option
      # word that holds one, is never read as an argument.
      '$'* | -*'$'* | *'`'*) return 1 ;;
    esac
  done
}

# installed_copy <path> — 0 when the absolute path, read physically, is a file
# in this guard's own install or in a root Claude Code installed planwright at.
# A link or a second hard link elsewhere names the same file but runs from
# another directory, whose sibling scripts it would run.
installed_copy() {
  local p=$1 d r want
  [ -f "$p" ] && [ ! -L "$p" ] || return 1
  d=$(cd -P -- "${p%/*}/" 2>/dev/null && pwd) || return 1
  [ -n "$GUARD_DIR" ] || return 1
  want=$(cd -P -- "$GUARD_DIR" 2>/dev/null && pwd) && [ "$d" = "$want" ] && return 0
  [ -r "$GUARD_DIR/resolve-installed-roots.sh" ] || return 1
  need_timeout
  while IFS= read -r r; do
    case $r in /?*) ;; *) continue ;; esac
    want=$(cd -P -- "$r/scripts" 2>/dev/null && pwd) || continue
    [ "$d" != "$want" ] || return 0
  done <<EOF
$("$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/resolve-installed-roots.sh" 2>/dev/null </dev/null)
EOF
  return 1
}

# RE_KICKOFF_SCRIPT: the planwright script itself, named through the plugin
# root variable. kickoff_script_at also takes the installed copy's literal
# absolute path (installed_copy), under its exact name. A relative path, or a
# literal one anywhere else, would run a copy of the script from the session's
# own checkout, which the guard cannot read.
RE_KICKOFF_SCRIPT='^\$\{?CLAUDE_PLUGIN_ROOT\}?/scripts/kickoff-spec-push\.sh$'

# kickoff_script_at <index> — 0 when the command word at <index> is the script.
kickoff_script_at() {
  local w=${SW[$1]}
  [[ $w =~ $RE_KICKOFF_SCRIPT ]] && return 0
  [ "${SWL[$1]:-0}" = 1 ] || return 1
  case $w in /*) ;; *) return 1 ;; esac
  [ "${w##*/}" = "$KICK_FILE" ] && installed_copy "$w"
}

# kickoff_filt_passed — after a mention passed kickoff_cmd_reads, carry its
# KGR_* results into KICK_FILT_PASSED, KICK_INC_PASSED and, for the first
# filter-capable step, KICK_FILT_STEP.
kickoff_filt_passed() {
  if [ "$KGR_FILT" = 1 ]; then
    KICK_FILT_PASSED=1
    [ -n "$KICK_FILT_STEP" ] || KICK_FILT_STEP=$KGR_STEP
  fi
  [ "$KGR_INC" = 0 ] || KICK_INC_PASSED=1
}

# kickoff_pipe_on <segment> — mark the next command as reading what this one
# prints, when this segment ends in a pipe.
kickoff_pipe_on() {
  case ${SEG_TERM[$1]:-} in '|' | '|&') KICK_PIPED=1 ;; esac
}

# kickoff_var_set — a printf -v that kept a mention passes as a mention, but it
# holds the text in a variable, so a later command that expands a variable and
# runs the result (eval "$x") could run it.
kickoff_var_set() {
  local w
  [ "${SW[0]}" = printf ] || return 0
  for w in "${SW[@]:1}"; do
    case $w in -v*) KICK_VAR=1 ;; esac
  done
}

# kickoff_var_run <segment> — once a mention has been held in a variable,
# refuse a later command that is not a known reader or printer and either
# expands anything (a word or a redirect target) or reads a pipe.
kickoff_var_run() {
  local w hit=0 p=''
  [ "$KICK_VAR" = 1 ] || return 0
  kickoff_verb_class "${SW[0]}"
  # find, sed, chmod, rg and git take a command (an -exec, a pager, a --pre) as
  # an argument, so an expansion in them is not a plain read.
  case ${SW[0]} in
    find | sed | chmod | rg | git) ;;
    *) [ -z "$KV" ] || return 0 ;;
  esac
  [ "$1" = 0 ] || p=${SEG_TERM[$(($1 - 1))]:-}
  case $p in '|' | '|&') hit=1 ;; esac
  for w in "${SW[@]}" "${SEG_RT[$1]:-}"; do
    case $w in *'$'* | *'`'*) hit=1 ;; esac
  done
  [ "$hit" = 0 ] \
    || deny_now 'this command could run text that an earlier printf -v filled with the name of scripts/kickoff-spec-push.sh - refusing (fail closed). Run it as '"$KICK_FORM"'.'
}

# kickoff_fuzzy_name <segment> — 0 when a word of the segment, or the target of
# one of its redirects (which the tokenizer keeps apart, in SEG_RT), could
# expand to the script's name through a glob or an expansion that sits inside
# it (scripts/kick*ff-spec-push.sh, scripts/kic${E}koff-spec-push.sh, and
# scripts/k*.sh), with at least one literal character besides the .sh or at
# least one ?, so that a name made of stars alone (scripts/*.sh, which also
# matches every other script) stays an ordinary glob. Expansions and brace
# groups (scripts/kick{off,x}-spec-push.sh) read as a wildcard.
kickoff_fuzzy_name() {
  local words=("${W[@]:${SEG_S[$1]}:$((SEG_E[$1] - SEG_S[$1]))}") p lit
  local rt=${SEG_RT[$1]//[\"\'\\]/} extra=()
  read -d '' -ra extra <<<"$rt" || :
  [ "${#extra[@]}" = 0 ] || words+=("${extra[@]}")
  for p in "${words[@]}"; do
    case $p in *[\*\?\[\$\{]*) ;; *) continue ;; esac
    while [[ $p =~ (\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9@*#?!-]|\{[^}]*\}) ]]; do
      p=${p/"${BASH_REMATCH[0]}"/\*}
    done
    lc "${p##*/}"
    p=$LC
    case $p in *[\*\?\[]*) ;; *) continue ;; esac
    lit=${p//[\*\?]/}
    lit=${lit%.sh}
    # Stars alone (scripts/*.sh) stay an ordinary glob; any ? beside them
    # (scripts/?*.sh) still narrows the name enough to be tested.
    [ "${#lit}" -ge 1 ] || [[ $p == *\?* ]] || continue
    # shellcheck disable=SC2053 # the glob is the point
    [[ $KICK_FILE == $p || $KICK_NAME == $p ]] && return 0
  done
  return 1
}

# kickoff_segment <dir> <dir-ok> <segment> <text> — 0 when a word of the
# segment is the kickoff push, which is then decided here; 1 when none is. A
# mention that is no run of it is tallied for kickoff_text_check, and what a
# mention pipes into must itself only read or print it.
kickoff_segment() {
  local dir=$1 dir_ok=$2 n=${#SW[@]} named=0 w spec='' b form=direct kick_ok piped=$KICK_PIPED scope_seen where
  KICK_PIPED=0
  KICK_DIR=$dir
  KICK_DIR_OK=$dir_ok
  kickoff_var_run "$3"
  if [ "$piped" = 1 ]; then
    # A condition head (if ls; then sh; fi) hands the pipe to a later segment
    # that no check here reads, so it is refused as a consumer outright.
    case ${W[${SEG_S[$3]}]:-} in
      if | while | until | elif)
        deny_now "this command pipes text that names scripts/kickoff-spec-push.sh into a compound command that could run it - refusing (fail closed). Run it as $KICK_FORM."
        ;;
    esac
    if kickoff_cmd_reads "$3"; then
      kickoff_pipe_on "$3"
    else
      deny_now "this command pipes text that names scripts/kickoff-spec-push.sh into a command that could run it - refusing (fail closed). Run it as $KICK_FORM."
    fi
  fi
  if kickoff_fuzzy_name "$3"; then
    if kickoff_cmd_reads "$3"; then
      kickoff_filt_passed
    else
      deny_now "this command names scripts/kickoff-spec-push.sh through a glob or an expansion the guard cannot read as a run of it - refusing (fail closed). Run it as $KICK_FORM."
    fi
  fi
  for w in "${SW[@]}"; do
    kickoff_named "$w" && named=1
  done
  kick_count "$4"
  local kc=$KC
  if { [ "$kc" -gt 0 ] || [ "$named" = 1 ]; } && kickoff_mention_passes "$kc" "$3"; then
    KICK_PASSED=$((KICK_PASSED + kc))
    kickoff_filt_passed
    kickoff_var_set
    kickoff_pipe_on "$3"
    return 1
  fi
  [ "$named" = 1 ] || return 1
  KICK_SEEN=$((KICK_SEEN + 1))
  [ "$SW_ASSIGN" = 0 ] || KICK_BESIDE=1
  [ "$GIT_ENV_SET" = 1 ] || [ "$SW_GITENV" = 1 ] \
    && deny_now 'this kickoff push runs with a GIT_ variable set, which could point it at another repository - refusing (fail closed). Run it with no GIT_ variable.' \
    && return 0
  lc "${SW[0]##*/}"
  case $LC in bash | sh | zsh | dash | ksh | mksh) form=shell ;; esac
  if [ "$form" = shell ] && [ "$n" = 3 ] && kickoff_script_at 1; then
    [ "${SWL[2]:-0}" = 1 ] && spec=${SW[2]}
  elif [ "$form" = direct ] && [ "$n" = 2 ] && kickoff_script_at 0; then
    [ "${SWL[1]:-0}" = 1 ] && spec=${SW[1]}
  else
    deny_now "this command names scripts/kickoff-spec-push.sh in a form the guard cannot check - refusing (fail closed). Run it as $KICK_FORM, with no other arguments."
    return 0
  fi
  case $spec in
    [a-z0-9]*)
      case $spec in *[!a-z0-9-]*) spec='' ;; esac
      ;;
    *) spec='' ;;
  esac
  [ "${#spec}" -le 64 ] || spec=''
  [ "$spec" != flight ] || spec='' # the reserved flight namespace, not a spec
  [ -n "$spec" ] \
    || deny_now "this command runs scripts/kickoff-spec-push.sh with an argument the guard cannot read as a spec name - refusing (fail closed). Run it as $KICK_FORM, naming the spec in lowercase letters, digits and hyphens."
  [ -n "$spec" ] || return 0
  # The branch is read before the command runs, so an earlier HEAD move makes
  # what the helper will push unknown.
  [ "$KICK_HEAD_MOVED" = 0 ] || dir_ok=0
  kickoff_amendment_scope "$spec"
  if [ "$TIER" = worker ] && { [ "${PLANWRIGHT_WORKER_SCOPE:-}" = "kickoff-$spec" ] || [ -n "$KAS_N" ]; }; then
    [ "$dir_ok" = 1 ] \
      || deny_now 'this kickoff push runs where the guard cannot place it (after a directory change it cannot follow, after a git command that may change the branch checked out, or in a directory that no longer exists), so it cannot read which branch it pushes from - refusing (fail closed). Run it on its own, from the spec or amendment branch checkout.'
    [ "$dir_ok" = 1 ] || return 0
    b=$(current_branch "$dir")
    if [ -n "$KAS_N" ]; then
      if [ "$b" = "planwright/$spec/amendment-$KAS_N" ]; then
        kickoff_scope_unshared "$spec" "$dir" && return 0
        deny_now "the launch scope ${PLANWRIGHT_WORKER_SCOPE} reads as amendment $KAS_N's kickoff for $spec, but $KSS_WHY - refusing (fail closed). $KSS_FIX"
        return 0
      fi
    else
      kick_ok=0
      case $b in
        "planwright/$spec/spec") kick_ok=1 ;;
        "planwright/$spec/amendment-"*)
          case ${b#"planwright/$spec/amendment-"} in
            '' | *[!0-9]*) ;;
            *) kick_ok=1 ;;
          esac
          ;;
      esac
      [ "$kick_ok" = 1 ] \
        || deny_now "the kickoff push runs only from the spec branch of its kickoff (planwright/$spec/spec) or one of its amendment branches (planwright/$spec/amendment-<n>), and this checkout has ${b:-no branch} checked out - refusing. Check out one of those in your worktree and run $KICK_FORM."
      return 0
    fi
  elif [ "$dir_ok" = 1 ]; then
    b=$(current_branch "$dir")
  else
    b=''
  fi
  # The helper pushes the branch checked out, so only that one is a target.
  if [ "$b" = "planwright/$spec/spec" ]; then
    check_unprotected "$dir" 'this git push' "planwright/$spec/spec"
    deny_now "this git push targets a protected branch (planwright/$spec/spec); the spec branch is never written by an agent session at any tier. Work on your own unit branch."
    return 0
  fi
  if [ "$TIER" = worker ] && [ -n "$KAS_N" ]; then
    deny_now "amendment $KAS_N's kickoff for $spec pushes only planwright/$spec/amendment-$KAS_N, and this checkout has ${b:-no branch} checked out - refusing. Check out planwright/$spec/amendment-$KAS_N in your worktree and run $KICK_FORM."
    return 0
  fi
  scope_seen=${PLANWRIGHT_WORKER_SCOPE:-}
  scope_seen=$(sanitize_printable "${scope_seen:0:128}" 'none')
  if [ "$dir_ok" = 1 ]; then
    where="this checkout has ${b:-no branch} checked out"
  else
    where='the guard cannot place where it runs, so cannot read which branch it would push'
  fi
  deny_now "this session is not the kickoff for $spec (tier $TIER, launch scope $scope_seen), so it may not run the kickoff push; $where - refusing. Only $spec's kickoff session runs it: a worker launched with scope kickoff-$spec, or kickoff-$spec-a<n> from planwright/$spec/amendment-<n>."
  return 0
}

# kickoff_amendment_scope <spec> — set KAS_N to <n> when the session's launch
# scope is an amendment kickoff's for <spec>: kickoff-<spec>-a<n>, then nothing,
# one lowercase letter, or -<word> of lowercase letters and digits. The
# launcher names a session after its scope, so a relaunched or relayed
# amendment kickoff takes a fresh scope in this form (a16-delta, a10b). Such a
# session pushes only planwright/<spec>/amendment-<n>.
KAS_N=''
kickoff_amendment_scope() {
  local s=${PLANWRIGHT_WORKER_SCOPE:-} rest n
  KAS_N=''
  case $s in "kickoff-$1-a"[0-9]*) ;; *) return 0 ;; esac
  rest=${s#"kickoff-$1-a"}
  n=${rest%%[!0-9]*}
  rest=${rest#"$n"}
  case $rest in
    '' | [a-z]) ;;
    -*)
      case ${rest#-} in '' | *[!a-z0-9]*) return 0 ;; esac
      ;;
    *) return 0 ;;
  esac
  KAS_N=$n
}

# kickoff_scope_unshared <spec> <dir> — 0 when no other spec's kickoff can share
# the amendment reading of the session's scope (KAS_N set for <spec>). 1, with
# KSS_WHY set, when it may: a bundle lies under the spec root, in the
# worktree's view or the primary checkout's, named for the scope's whole tail
# (that spec's own kickoff scope), for <spec>-a<n> or for a shorter spec <spec>
# extends with hyphens (when the scope also reads as one of that spec's
# amendment kickoffs); or a root cannot be resolved. KSS_FIX is the remedy.
KSS_WHY=''
KSS_FIX=''
kickoff_scope_unshared() {
  local spec=$1 dir=$2 root rc view n=$KAS_N tail=${PLANWRIGHT_WORKER_SCOPE#kickoff-} sub_n pre=$1 shorter='' p
  KSS_WHY=''
  KSS_FIX=''
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/resolve-root.sh" ] || {
    KSS_WHY='the spec-root resolver is missing beside this guard, so it cannot tell that scope from another spec'"'"'s kickoff'
    KSS_FIX='Reinstall planwright.'
    return 1
  }
  kickoff_amendment_scope "$spec-a$n"
  sub_n=$KAS_N
  while [ "${pre#*-}" != "$pre" ]; do
    pre=${pre%-*}
    kickoff_amendment_scope "$pre"
    [ -z "$KAS_N" ] || shorter="$shorter $pre:$KAS_N"
  done
  KAS_N=$n
  policy_root "$dir"
  for view in '' --primary; do
    need_timeout
    rc=0
    root=$(cd -- "$dir" 2>/dev/null && PLANWRIGHT_REPO_ROOT=$POLICY_ROOT "$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/resolve-root.sh" spec $view 2>/dev/null </dev/null) || rc=$?
    case $rc in
      124 | 143)
        KSS_WHY="reading the spec root did not finish within ${KNOB_B}s, so the guard cannot tell that scope from another spec's kickoff"
        KSS_FIX='This is a timeout, not a policy decision: retry.'
        return 1
        ;;
    esac
    case $root in
      /*) ;;
      *) [ "$rc" != 0 ] || rc=empty ;;
    esac
    if [ "$rc" != 0 ]; then
      KSS_WHY="the spec root could not be resolved (resolver exit $rc), so the guard cannot tell that scope from another spec's kickoff"
      KSS_FIX='Repair spec_root, then retry.'
      return 1
    fi
    KSS_FIX='Relaunch the kickoff with a scope no other spec'"'"'s kickoff can share.'
    if [ -d "$root/$tail" ]; then
      KSS_WHY="a spec named $tail exists, whose own kickoff that scope is"
      return 1
    fi
    if [ -n "$sub_n" ] && [ -d "$root/$spec-a$n" ]; then
      KSS_WHY="a spec named $spec-a$n exists, whose amendment $sub_n kickoff that scope is"
      return 1
    fi
    for p in $shorter; do
      if [ -d "$root/${p%%:*}" ]; then
        KSS_WHY="a spec named ${p%%:*} exists, whose amendment ${p#*:} kickoff that scope is"
        return 1
      fi
    done
  done
  return 0
}

# kickoff_head_moves — 0 when the segment runs git in a way that may change
# which branch is checked out (the subcommands below, an alias, or a word the
# guard cannot read). A later kickoff push in the same command then cannot be
# placed, since its branch is read before anything runs. A move this cannot
# see (a shell string, a script) is caught by the helper's own run-time check.
kickoff_head_moves() {
  local i=0 n=${#SW[@]} k sub
  while [ "$i" -lt "$n" ]; do
    case ${SW[$i]##*/} in [Gg][Ii][Tt]) sub=git ;; *) sub='' ;; esac
    if [ "$sub" = git ]; then
      k=$((i + 1))
      while [ "$k" -lt "$n" ]; do
        case ${SW[$k]} in
          -C | -c | --config-env | --git-dir | --work-tree | --namespace | --super-prefix | --attr-source | --list-cmds)
            k=$((k + 2))
            ;;
          -p | -P | --paginate | --no-pager | --no-replace-objects | --no-lazy-fetch | --no-optional-locks | \
            --no-advice | --literal-pathspecs | --glob-pathspecs | --noglob-pathspecs | --icase-pathspecs | --bare | \
            -C?* | -c?* | --*=*)
            k=$((k + 1))
            ;;
          # These print and exit before any subcommand, as classify_git reads them.
          --exec-path | --html-path | --man-path | --info-path | --version | --help | -v | -h) k=$n ;;
          -*) return 0 ;;
          *) break ;;
        esac
      done
      if [ "$k" -lt "$n" ]; then
        [ "${SWL[$k]}" = 1 ] || return 0
        lc "${SW[$k]}"
        sub=$LC
        case " $GIT_BUILTINS " in *" $sub "*) ;; *) return 0 ;; esac
        case $sub in
          switch | checkout | worktree | symbolic-ref | rebase | bisect) return 0 ;;
          update-ref | branch | stash)
            k=$((k + 1))
            while [ "$k" -lt "$n" ]; do
              [ "${SWL[$k]}" = 1 ] || return 0
              case $sub:${SW[$k]} in
                update-ref:HEAD | update-ref:--stdin | stash:branch | branch:-m* | branch:-M* | branch:--move | branch:-[!-]*[mM]*) return 0 ;;
              esac
              k=$((k + 1))
            done
            ;;
        esac
      fi
    fi
    i=$((i + 1))
  done
  return 1
}

# kickoff_text_check — every spelling of the kickoff push's name in the command
# must be a run, or a mention that only reads, stages or prints it, in the
# segments read above; a name in a redirect, a -c string or a quoted or
# spelled-out form is refused. A stage a filter program would run for is
# refused here when any segment, in any order, may set one, may make a
# conditional include apply, or changes directory after it, and in any case
# when it shares its line with another command.
kickoff_text_check() {
  kick_count "$P_CMD"
  [ "$KC" = "$((KICK_SEEN + KICK_PASSED))" ] \
    || deny_now "this command names scripts/kickoff-spec-push.sh in a spelling the guard cannot read as a run of it - refusing (fail closed). Run it as $KICK_FORM."
  [ "$KICK_SEEN" = 0 ] || [ "$KICK_BESIDE" = 0 ] \
    || deny_now "this kickoff push runs beside a command that is neither a cd nor a read, or with a variable assigned, which could change the branch it pushes or the launch scope the helper checks after the guard has read them - refusing (fail closed). Run the kickoff push on its own, or after cd only."
  # A filter set after the stage in the text can still run first: a loop runs
  # its body before its next condition, and a background job runs beside it.
  [ "$KICK_FILT_PASSED" = 0 ] || [ "$ST_FILT" = 0 ] \
    || deny_now "this command runs a git command that a filter program runs for (a stage, commit, status, diff, restore, rm, blame, annotate or ls-files -m) on scripts/kickoff-spec-push.sh, and also may change git configuration or where git reads it (a git config naming a filter key, an include, an editor or a word the guard cannot read; a clone, init or alias; or a GIT_ variable, HOME or XDG_CONFIG_HOME), which can set a filter program that runs on the script's content, even from a later segment in a loop or a background job - refusing (fail closed). Run that change as its own command."
  [ "$KICK_INC_PASSED" = 0 ] || { [ "$ST_REF" = 0 ] && [ "$ST_CFG" = 0 ] && [ "$ST_HEAD" = 0 ]; } \
    || deny_now "this command runs a git command that a filter program runs for (a stage, commit, status, diff, restore, rm, blame, annotate or ls-files -m) on scripts/kickoff-spec-push.sh in a repository with a conditional include, and also changes git configuration, the branch or the commit, which can make that include apply (with a filter program in it) before the stage runs - refusing (fail closed). Run the change as its own command."
  [ "$KICK_CD_AFTER" = 0 ] \
    || deny_now "this command runs a git command that a filter program runs for (a stage, commit, status, diff, restore, rm, blame, annotate or ls-files -m) on scripts/kickoff-spec-push.sh and changes directory after it, so a loop can run it again in a repository whose filter programs the guard never read - refusing (fail closed). Change directory first, or run it on its own."
  # Whatever else the line runs could set a filter program first in a way the
  # checks above cannot read, so such a step stands alone. The checks above
  # still run first, for their sharper reason, and the include one also
  # catches a lone commit.
  [ "$KICK_FILT_PASSED" = 0 ] || [ "${#SEG_S[@]}" = 1 ] \
    || deny_now "this command runs git $KICK_FILT_STEP on scripts/kickoff-spec-push.sh beside other commands, and a git step that can run a filter program on the script must be the only command in its line, since another command in it could set one first - refusing. Split the line into separate commands, with git $KICK_FILT_STEP on scripts/kickoff-spec-push.sh as a command of its own."
}

# kickoff_beside_ok <seg> — 0 when the segment may stand beside a kickoff
# push, with no variable assigned and no word holding $ or a backtick: a cd, a
# command kickoff_cmd_reads takes as only reading, staging or printing, or a
# git read mc_git_reads accepts. printf, test and [ never do: printf -v
# assigns, and test -v evaluates an expansion in a subscript.
kickoff_beside_ok() {
  local w
  [ "$SW_ASSIGN" = 0 ] || return 1
  for w in "${SW[@]}"; do
    case $w in *'$'* | *'`'*) return 1 ;; esac
  done
  [ "${SW[0]}" = cd ] && [ "${SWL[0]}" = 1 ] && return 0
  case ${SW[0]} in printf | test | '[') return 1 ;; esac
  kickoff_cmd_reads "$1" && return 0
  [ "${SW[0]}" = git ] && [ "${SWL[0]}" = 1 ] || return 1
  [ "$GIT_ENV_SET" = 0 ] && [ "$SW_GITENV" = 0 ] || return 1
  local k=1 n=${#SW[@]}
  while [ "$k" -lt "$n" ]; do
    case ${SW[$k]} in
      -C) k=$((k + 2)) ;;
      -P | --no-pager | --no-optional-locks) k=$((k + 1)) ;;
      --exec-path | --html-path | --man-path | --info-path | --version | --help | -v | -h) return 0 ;;
      *) break ;;
    esac
  done
  [ "$k" -lt "$n" ] && [ "${SWL[$k]}" = 1 ] || return 1
  lc "${SW[$k]}"
  case " $GIT_BUILTINS " in *" $LC "*) ;; *) return 1 ;; esac
  mc_git_reads "$LC" "$((k + 1))"
}

classify_segments() {
  local si=0 eff=$PAYLOAD_CWD eff_ok=1 verb base_verb prev_text='' cur_text w
  local pt cd_seen=0 cd_cond=0 list_plain=1 prev_cd=0 kick_text=${P_CMD//\\"$NL"/}
  kick_text=${kick_text//[\"\'\\]/}
  KICK_SEEN=0
  KICK_PASSED=0
  KICK_PIPED=0
  KICK_VAR=0
  KICK_HEAD_MOVED=0
  KICK_BESIDE=0
  KICK_FILT_PASSED=0
  KICK_INC_PASSED=0
  KICK_FILT_STEP=''
  KICK_CD_AFTER=0
  [ -d "$eff" ] || eff_ok=0
  CS_DEPTH=0
  CS_NOCD=0
  CS_LOST=0
  while [ "$si" -lt "${#SEG_S[@]}" ]; do
    segment_words "$si"
    segment_text "$si"
    cur_text=$SEG_TEXT
    compound_shape "$si"
    [ "$CS_LOST" = 0 ] || eff_ok=0
    # Where the shell may have skipped a followed cd, or run it in a
    # background subshell, the directory is unknown until an absolute cd sure
    # to run names it again (never, after a function definition): past the
    # end of an and-or list whose cd ran only after an earlier command
    # succeeded or carried a redirect, at a later || in that list, and past a
    # list with a followed cd sent to the background.
    pt=''
    [ "$si" = 0 ] || pt=${SEG_TERM[$((si - 1))]}
    case $pt in
      '' | ';' | "$NL" | '&')
        [ "$cd_cond" = 0 ] || eff_ok=0
        [ "$pt" != '&' ] || [ "$cd_seen" = 0 ] || eff_ok=0
        cd_seen=0
        cd_cond=0
        list_plain=1
        ;;
      '||') [ "$cd_cond" = 0 ] || eff_ok=0 ;;
    esac
    # list_plain: every earlier command in this list is a followed cd, so a
    # cd after them is no more conditional than they are.
    [ "$prev_cd" = 1 ] || [ "$si" = 0 ] || case $pt in
      '' | ';' | "$NL" | '&') ;;
      *) list_plain=0 ;;
    esac
    prev_cd=0
    if [ "${#SW[@]}" = 0 ]; then
      # A segment of assignments alone sets them for the rest of the command;
      # the shell runs a prompt or startup hook's value as a command.
      # A GIT_ variable can carry configuration (GIT_CONFIG_COUNT) or point
      # git at another repository.
      if [ "$SW_GITENV" = 1 ]; then
        GIT_ENV_SET=1
        ST_FILT=1
      fi
      if [ "$SW_CFGENV" = 1 ]; then
        ST_FILT=1
        CFGENV_SET=1
      fi
      KICK_BESIDE=1
      [ "$KICK_PIPED" = 0 ] || [ "${SEG_RD[si]}" = 0 ] \
        || deny_now "this command pipes text that names scripts/kickoff-spec-push.sh into a redirect, which could save a copy of it - refusing (fail closed). Run it as $KICK_FORM."
      KICK_PIPED=0
      case $cur_text in
        *PROMPT_COMMAND=* | *BASH_ENV=* | *' ENV='*)
          raw_evidence "$cur_text" \
            && deny_now "this command sets a shell hook variable whose value names a reserved act - refusing (fail closed). Run the command directly."
          ;;
      esac
      # zsh runs a command of redirects (and assignments) with no command
      # word as cat, so text piped into it still reaches a shell further down
      # the pipe.
      case "$pt:${SEG_RD[si]}" in
        '|:1' | '|&:1') prev_text="$prev_text$NL$cur_text" ;;
        *) prev_text=$cur_text ;;
      esac
      si=$((si + 1))
      continue
    fi
    verb=${SW[0]}
    # At the mission-control tier a command name that is a variable the command
    # assigned a plain literal is read as that literal.
    if [ "$TIER" = mission-control ] && [ "${SWL[0]}" != 1 ] && mc_resolve_word "$verb"; then
      verb=$MC_RW
      SW[0]=$verb
      SWL[0]=1
    fi
    lc "${verb##*/}"
    base_verb=$LC
    [ "$TIER" != worker ] || ! runs_force_push_helper "$base_verb" \
      || deny_now 'this command runs scripts/tower-force-push.sh; the force-push path is the tower'"'"'s, run on the operator'"'"'s request, never a worker'"'"'s. Name the reword or force-push in your handoff for the operator instead.'
    if kickoff_segment "$eff" "$eff_ok" "$si" "$cur_text"; then
      prev_text=$cur_text
      si=$((si + 1))
      continue
    fi
    [ "$KICK_BESIDE" = 1 ] || kickoff_beside_ok "$si" || KICK_BESIDE=1
    # A HEAD move matters only to a later kickoff push, so the scan is skipped
    # for a command that never names one and would otherwise refuse nothing,
    # read as kick_count reads it (quotes and line splices dropped).
    case $kick_text in
      *[Kk][Ii][Cc][Kk][Oo][Ff][Ff]*) ! kickoff_head_moves || KICK_HEAD_MOVED=1 ;;
    esac
    if [ "${SWL[0]}" != 1 ]; then
      # The command word is an expansion, so what runs cannot be read: only a
      # variable root followed by a literal script path is let through, and
      # even that not when a reserved subcommand follows.
      for_merge_check 0
      ! names_helper "$verb" || queue_merge_helper "$eff" "$eff_ok"
      [[ $verb =~ $RE_ROOTED_SCRIPT ]] \
        || deny_now "this command's name is an expansion the guard cannot read ($(sanitize_printable "$verb" 'unprintable')), so it could be git or gh - refusing (fail closed). Write the command name literally, or as \"\$ROOT/path/to/script\"."
      # A rooted git is git, and only a literal one is classified by subcommand.
      [ "$TIER" != mission-control ] || [ "$base_verb" != git ] \
        || deny_now "mission control runs no git mutation, and this git is named through an expansion whose subcommand the guard does not classify - refusing (fail closed). Call git by its plain name."
      for w in "${SW[@]}"; do
        lc "$w"
        if [[ $LC =~ $RESERVED_WORD_RE ]]; then
          deny_now "this command's name is an expansion the guard cannot read, and it is followed by a reserved subcommand ($(sanitize_printable "$w" 'one')) - refusing (fail closed). Write the command name literally."
          break
        fi
      done
    elif [ "$SW_WRAPPED" = 1 ]; then
      raw_evidence "$cur_text" \
        && deny_now "this command runs through a wrapper whose options the guard does not read, and its text names a reserved act - refusing (fail closed). Issue the command directly."
      tower_wrapped_git_check
    else
      local helper=0 a1 script_at=0 k opt_c=0 opt_s=0
      ! names_helper "$verb" || helper=1
      case $base_verb in
        bash | sh | zsh | dash | ksh | mksh)
          # A shell running the helper as its script, the plain form the
          # plugin-script convention allows. Its own options come first, up
          # to `--` or the first operand: -c hands a command string over (the
          # wrapper screen below reads it), and -s, or no operand, reads the
          # script from stdin, which counts as the helper when the command
          # names its stem; so does an operand that is a bare expansion.
          k=1
          while [ "$k" -lt "${#SW[@]}" ]; do
            case ${SW[$k]} in
              --)
                k=$((k + 1))
                break
                ;;
              -o | +o | -O | +O | --rcfile | --init-file) k=$((k + 2)) ;;
              --*) k=$((k + 1)) ;;
              [-+]*)
                case ${SW[$k]} in *c*) opt_c=1 ;; esac
                case ${SW[$k]} in *s*) opt_s=1 ;; esac
                # A cluster's o or O takes the next word as its value.
                a1=${SW[$k]//[!oO]/}
                k=$((k + 1 + ${#a1}))
                ;;
              *) break ;;
            esac
          done
          a1=${SW[$k]:-}
          if [ "$opt_c" = 0 ]; then
            script_at=$k
            if [ "$opt_s" = 0 ] && [ -n "$a1" ] && names_helper "$a1"; then
              helper=1
            elif [ "$opt_s" = 1 ] || [ -z "$a1" ] || [ "${SWL[$k]}" != 1 ]; then
              # Inferred from the command's text, not this segment's own
              # words, so the flag check below cannot be told apart from it:
              # the flag anywhere in the command refuses.
              lc "$P_CMD"
              if [[ $LC =~ $RE_MERGE_HELPER ]]; then
                helper=1
                [[ ! $LC =~ $RE_FOR_MERGE ]] \
                  || deny_now 'this shell runs a script the guard cannot name, in a command naming the merge helper and the --for-merge flag of scripts/ready-flip.sh - refusing (fail closed). Run the helper by its path on its own.'
              fi
            fi
          fi
          ;;
      esac
      for_merge_check "$script_at"
      if [ "$helper" = 1 ]; then
        queue_merge_helper "$eff" "$eff_ok"
        prev_text=$cur_text
        si=$((si + 1))
        continue
      fi
      case $base_verb in
        export | declare | typeset | readonly | local | let | printf)
          case " ${SW[*]} " in
            *" GIT_"*)
              GIT_ENV_SET=1
              ST_FILT=1
              ;;
          esac
          case " ${SW[*]} " in
            *" HOME"* | *" XDG_CONFIG_HOME"*) ST_FILT=1 ;;
          esac
          # A value the shell later runs (a startup or prompt hook, an
          # arithmetic subscript) is screened as a command; printf sets one
          # only with -v.
          case "$base_verb: ${SW[*]} " in
            printf:*" -v"*) raw_evidence "$cur_text" && deny_now "this printf -v sets a value naming a reserved act - refusing (fail closed). Run the command directly." ;;
            printf:*) ;;
            *)
              raw_evidence "$cur_text" \
                && deny_now "this command sets or evaluates a value naming a reserved act through $(sanitize_printable "$verb" 'a builtin') - refusing (fail closed). Run the command directly."
              ;;
          esac
          ;;
      esac
      case $base_verb in
        export | declare | typeset | readonly | local | let | printf | read | mapfile | readarray | getopts | unset | for | select)
          if names_cfgenv "$base_verb"; then
            CFGENV_SET=1
            ST_FILT=1
          fi
          ;;
      esac
      case $base_verb in
        xargs | parallel | find)
          local k=1 n=${#SW[@]}
          while [ "$k" -lt "$n" ]; do
            case $(lower "${SW[$k]##*/}") in
              git | gh)
                if [ "$((k + 1))" -ge "$n" ] || [[ $(lower "${SW[$((k + 1))]}") =~ $RESERVED_WORD_RE ]] \
                  || [[ ${SW[$((k + 1))]} == -* ]]; then
                  deny_now "this command hands git or gh arguments the guard cannot see to $(sanitize_printable "$verb" 'a wrapper') - refusing (fail closed). Run the git or gh command directly."
                fi
                ;;
            esac
            k=$((k + 1))
          done
          ;;
      esac
      case $base_verb in
        bash | sh | zsh | dash | ksh | mksh | fish | busybox | eval | source | . | xargs | parallel)
          # Fed by a pipe, the shell runs whatever the previous segment wrote.
          case $pt in
            '|' | '|&')
              [ "$si" = 0 ] || ! raw_evidence "$prev_text$NL$cur_text" \
                || deny_now "this command pipes text naming a reserved act into $(sanitize_printable "$verb" 'a shell') - refusing (fail closed). Run the command directly."
              ;;
          esac
          ;;
      esac
      case $base_verb in
        cd | pushd | popd)
          local term=${SEG_TERM[$si]}
          [ "$KICK_FILT_PASSED" = 0 ] || KICK_CD_AFTER=1
          # Followed only where its list is sure to run it in this shell
          # before the acts after it: not after a || or in a pipeline, a
          # compound body or condition, or under compound_shape's other marks.
          # A cd into a directory that exists and can be entered is taken to
          # succeed.
          if [ "$verb" = cd ] && [ "${#SW[@]}" = 2 ] && [ "${SWL[1]}" = 1 ] \
            && { [ "$term" = '&&' ] || [ "$term" = ';' ] || [ "$term" = "$NL" ]; } \
            && [ "$CS_DEPTH" = 0 ] && [ "$CS_NOFOLLOW" = 0 ] && [ "$CS_NOCD" = 0 ] \
            && [ "$pt" != '||' ] && [ "$pt" != '|' ] && [ "$pt" != '|&' ]; then
            cd_seen=1
            prev_cd=1
            [ "$pt" != '&&' ] || [ "$list_plain" = 1 ] || cd_cond=1
            # An absolute cd sure to run names the directory whatever came
            # before it, short of a function definition.
            case ${SW[1]} in
              /*)
                eff=${SW[1]}
                [ "$CS_LOST" = 1 ] || eff_ok=1
                ;;
              -*) eff_ok=0 ;;
              *) eff="$eff/${SW[1]}" ;;
            esac
            { [ -d "$eff" ] && [ -x "$eff" ]; } || eff_ok=0
            # A cd the guard cannot place may fail, skipping a cd chained after
            # it with &&, so that cd is no longer sure to run.
            [ "$eff_ok" = 1 ] || prev_cd=0
            # The shell skips a cd whose redirect fails, so the directory holds
            # only for the acts its && list runs after it.
            if [ "${SEG_RD[si]}" = 1 ]; then
              prev_cd=0
              cd_cond=1
            fi
          else
            eff_ok=0
          fi
          ;;
        git)
          GIT_ENV=0
          { [ "$SW_GITENV" = 0 ] && [ "$GIT_ENV_SET" = 0 ]; } || GIT_ENV=1
          G_CFGENV=0
          { [ "$SW_CFGENV" = 0 ] && [ "$CFGENV_SET" = 0 ]; } || G_CFGENV=1
          classify_git "$si" "$eff" "$eff_ok"
          ;;
        gh)
          if [ "$verb" != gh ]; then
            case " ${SW[*]} " in
              *" api "*) deny_now "this gh api call names gh by a path or another spelling, which the guard does not place as the gh verb, so the request cannot be read - refusing (fail closed). Call it as plain gh api with a literal request." ;;
              *) classify_gh "$si" "$eff" "$eff_ok" ;;
            esac
          else
            classify_gh "$si" "$eff" "$eff_ok"
          fi
          ;;
        env | sudo | doas | xargs | nohup | nice | ionice | timeout | gtimeout | stdbuf | setsid | \
          chronic | eval | bash | sh | zsh | dash | ksh | mksh | fish | busybox | script | watch | \
          parallel | find | flock | unbuffer | caffeinate | source | . | ssh | tmux | screen | time | \
          strace | ltrace | chroot | unshare | systemd-run | su | runuser | fakeroot | make | \
          python* | perl | ruby | node | awk | gawk | mawk | nawk | trap | alias | mapfile | readarray | \
          complete | bind | \
          full-suite-run.sh | fleet-dispatch-env.sh | detached-run.sh | bounded-run.sh | compute-route.sh)
          raw_evidence "$cur_text" \
            && deny_now "this command hands its work to $(sanitize_printable "$verb" 'a wrapper'), whose argument the guard cannot read as a command, and its text names a reserved act - refusing (fail closed). Issue the command directly."
          tower_wrapped_git_check
          ;;
      esac
    fi
    prev_text=$cur_text
    si=$((si + 1))
  done
  kickoff_text_check
}

# --------------------------------------------------------------------------
# gh.

classify_gh() {
  local si=$1 eff=$2 eff_ok=$3 k=1 n=${#SW[@]}
  while [ "$k" -lt "$n" ]; do
    case ${SW[$k]} in
      -R | --repo) k=$((k + 2)) ;;
      --repo=* | -R?*) k=$((k + 1)) ;;
      -*)
        case " ${SW[*]} " in
          *" api "* | *" pr "*) deny_now "this gh call carries a leading option the guard does not read, so it cannot tell which command runs - refusing (fail closed). Put the subcommand first." ;;
          *" repo "*) [ "$TIER" != tower ] || deny_now "this gh call carries a leading option the guard does not read, so it cannot tell which command runs - refusing (fail closed). Put the subcommand first." ;;
        esac
        return 0
        ;;
      *) break ;;
    esac
  done
  [ "$k" -lt "$n" ] || return 0
  if [ "$TIER" = mission-control ]; then
    local j=$((k + 1))
    while [ "$j" -lt "$n" ]; do
      case ${SW[$j]} in
        -R | --repo) j=$((j + 2)) ;;
        --repo=* | -R?*) j=$((j + 1)) ;;
        *) break ;;
      esac
    done
    case "${SW[$k]} ${SW[$j]:-}" in
      'pr checkout' | 'pr co' | 'pr update-branch' | 'repo sync' | 'repo clone' | 'repo create' | 'repo delete' | \
        'repo set-default' | \
        'repo fork' | 'repo rename' | 'repo edit' | 'repo archive' | 'release create' | 'release delete' | \
        'release edit' | 'release upload' | 'release delete-asset')
        deny_now "mission control writes no branch on the host and edits no repository, and gh $(sanitize_printable "${SW[$k]} ${SW[$j]:-}" 'this command') does one or the other - refusing. Dispatch the change to a session."
        return 0
        ;;
    esac
  fi
  if [ "$TIER" = tower ]; then
    [ "${SWL[$k]}" = 1 ] || {
      deny_now 'this gh command names its top-level command through an expansion the guard cannot read, and it could be pr checkout or repo sync - refusing (fail closed). Write the command literally.'
      return 0
    }
    local j=$((k + 1))
    while [ "$j" -lt "$n" ]; do
      case ${SW[$j]} in
        -R | --repo) j=$((j + 2)) ;;
        --repo=* | -R?*) j=$((j + 1)) ;;
        *) break ;;
      esac
    done
    if [ "${SW[$k]}" = repo ] && [ "${SWL[$j]:-1}" != 1 ]; then
      deny_now 'this gh repo subcommand is an expansion the guard cannot read, and it could be repo sync - refusing (fail closed). Write the subcommand literally.'
      return 0
    fi
    if [ "${SW[$k]}" = co ]; then
      # gh's default configuration aliases co to pr checkout.
      deny_now "gh co is denied to the tower in every checkout, its own included, under every policy value: gh runs it as gh pr checkout, which moves a local branch, and the tower never moves a branch. Read the PR with gh pr view, and leave checkouts to a dispatched session."
      return 0
    fi
    case "${SW[$k]} ${SW[$j]:-}" in
      'pr checkout' | 'pr co' | 'repo sync')
        deny_now "gh $(sanitize_printable "${SW[$k]} ${SW[$j]:-}" 'this command') is denied to the tower in every checkout, its own included, under every policy value: it moves a local branch or a checkout's HEAD, and the tower never moves a branch. Read the PR with gh pr view, and leave checkouts to a dispatched session."
        return 0
        ;;
    esac
  fi
  case ${SW[$k]} in
    api) classify_gh_api "$si" "$((k + 1))" "$eff" "$eff_ok" ;;
    pr)
      # gh reads the --repo pair wherever it sits, so it may come between
      # `pr` and the subcommand too.
      k=$((k + 1))
      while [ "$k" -lt "$n" ]; do
        case ${SW[$k]} in
          -R | --repo) k=$((k + 2)) ;;
          --repo=* | -R?*) k=$((k + 1)) ;;
          *) break ;;
        esac
      done
      [ "${SWL[$k]:-1}" = 1 ] \
        || {
          deny_now 'this gh pr subcommand is an expansion the guard cannot read - refusing (fail closed). Write the subcommand literally.'
          return 0
        }
      case ${SW[$k]:-} in
        ready) classify_gh_ready "$((k + 1))" "$eff" "$eff_ok" ;;
        merge)
          local a
          for a in "${SW[@]:$((k + 1))}"; do
            case $a in --help | -h) return 0 ;; esac
          done
          deny_now 'gh pr merge is denied to every agent session under every merge_policy value; under policy-class the merge helper is the only sanctioned agent path, and otherwise the operator merges (or enables auto-merge). Leave the PR for the operator.'
          ;;
      esac
      ;;
  esac
}

classify_gh_ready() {
  local k=$1 eff=$2 eff_ok=$3 a undo=0 skip=0
  for a in "${SW[@]:$k}"; do
    if [ "$skip" = 1 ]; then
      skip=0
      continue
    fi
    case $a in
      -R | --repo) skip=1 ;;
      --help | -h) return 0 ;;
      --undo) undo=1 ;;
      --undo=*)
        case $(lower "${a#--undo=}") in
          false | f | 0) ;;
          *) undo=1 ;;
        esac
        ;;
    esac
  done
  if [ "$undo" = 1 ]; then
    deny_now 'gh pr ready --undo is denied: re-drafting a pull request is reserved to the corrective helper that follows a reviewer request (scripts/request-reviewer.sh). Ask the operator if a PR needs to go back to draft.'
    return 0
  fi
  # The policy is read from the repository the flip targets: the one the
  # command runs in, or one named with a single plain --repo owner/repo that
  # eval_flip maps to a checkout a program lists. A PR URL, GH_REPO, GH_HOST
  # and every other spelling deny.
  if [ "$TIER" = mission-control ]; then
    local other=0 repo='' nrepo=0 i=0 n=${#SW[@]}
    while [ "$i" -lt "$n" ]; do
      a=${SW[$i]}
      case $a in
        -R | --repo)
          nrepo=$((nrepo + 1))
          i=$((i + 1))
          repo=${SW[$i]:-}
          [ "${SWL[$i]:-0}" = 1 ] || other=1
          ;;
        --repo=* | -R?*)
          nrepo=$((nrepo + 1))
          repo=${a#--repo=}
          [ "$repo" != "$a" ] || repo=${a#-R}
          [ "${SWL[$i]:-0}" = 1 ] || other=1
          ;;
        *://*) other=1 ;;
      esac
      i=$((i + 1))
    done
    case $P_CMD in *GH_REPO* | *GH_HOST*) other=1 ;; esac
    [ -z "${GH_REPO:-}" ] && [ -z "${GH_HOST:-}" ] || other=1
    [ "$nrepo" -le 1 ] || other=1
    if [ "$nrepo" = 1 ] && [ "$other" = 0 ]; then
      plain_owner_repo "$repo" || other=1
    fi
    if [ "$other" = 1 ]; then
      deny_now "$MC_FLIP_OTHER_REASON"
      return 0
    fi
    if [ "$nrepo" = 1 ]; then
      [ "$eff_ok" = 1 ] \
        || {
          deny_now 'this flip runs after a directory change the guard cannot follow, so it cannot tell which flip it gates - refusing (fail closed). Issue gh pr ready on its own.'
          return 0
        }
      queue_flip "$REPO_SENTINEL$repo" 1
      return 0
    fi
  fi
  queue_flip "$eff" "$eff_ok"
}

REPO_SENTINEL='@repo:'
MC_FLIP_OTHER_REASON='this flip names a repository the guard cannot read the ready_flip_policy of (a PR URL, GH_REPO, GH_HOST, a repository no mission-control program lists, or an ambiguous one) - refusing. Name it as gh pr ready <number> --repo <owner>/<repo> for a repository a program lists, or run it from that repository'"'"'s own checkout.'

# plain_owner_repo <value> — 0 for exactly owner/repo on github.com's charset,
# with no host, path, expansion or leading dash.
plain_owner_repo() {
  local o r
  case ${1:-} in
    */*/* | */ | /* | -* | "") return 1 ;;
    */*) ;;
    *) return 1 ;;
  esac
  o=${1%%/*}
  r=${1#*/}
  case $o in "" | *[!A-Za-z0-9-]* | -* | *-) return 1 ;; esac
  case $r in "" | *[!A-Za-z0-9._-]* | . | ..) return 1 ;; esac
  [ "${#o}" -le 39 ] && [ "${#r}" -le 100 ]
}

# origin_owner_repo <dir> — set ORIGIN_OR to the lowercased owner/repo the
# checkout's origin names on github.com, or '' when it names no such thing.
ORIGIN_OR=''
origin_owner_repo() {
  local u
  ORIGIN_OR=''
  u=$(gitq "$1" remote get-url origin) || return 0
  case $u in
    https://github.com/* | ssh://git@github.com/*) u=${u#*github.com/} ;;
    git@github.com:*) u=${u#git@github.com:} ;;
    *) return 0 ;;
  esac
  u=${u%/}
  u=${u%.git}
  plain_owner_repo "$u" || return 0
  lc "$u"
  ORIGIN_OR=$LC
}

# resolve_program_repo <owner/repo> — set REPO_DIR to the one checkout the
# mission-control programs list whose origin is that repository, or deny.
REPO_DIR=''
resolve_program_repo() {
  local want progs p paths path found='' rc=0
  lc "$1"
  want=$LC
  need_timeout
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/mc-program.sh" ] || emit_deny "$MC_FLIP_OTHER_REASON"
  progs=$(cd -- "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null && "$TB" -k 2 "$KNOB_B" /bin/bash "$GUARD_DIR/mc-program.sh" list 2>/dev/null </dev/null) || rc=$?
  [ "$rc" = 0 ] && [ -n "$progs" ] || emit_deny "$MC_FLIP_OTHER_REASON"
  for p in $progs; do
    need_timeout
    paths=$(cd -- "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null && "$TB" -k 2 "$KNOB_B" /bin/bash "$GUARD_DIR/mc-program.sh" get "$p" repositories 2>/dev/null </dev/null) || emit_deny "$MC_FLIP_OTHER_REASON"
    while IFS= read -r path; do
      case $path in /*) ;; *) continue ;; esac
      [ -d "$path" ] || continue
      origin_owner_repo "$path"
      [ "$ORIGIN_OR" = "$want" ] || continue
      if [ -z "$found" ]; then
        found=$path
      elif [ "$found" != "$path" ]; then
        emit_deny "$MC_FLIP_OTHER_REASON"
      fi
    done <<EOF
$paths
EOF
  done
  [ -n "$found" ] || emit_deny "$MC_FLIP_OTHER_REASON"
  REPO_DIR=$found
}

queue_flip() {
  if [ "$TIER" = tower ]; then
    deny_now 'the tower never flips a pull request ready, under every ready_flip_policy value; the skill that executed the unit flips its own PR.'
    return 0
  fi
  [ "$2" = 1 ] \
    || {
      deny_now 'this flip runs after a directory change the guard cannot follow, so it cannot read the policy for that repository - refusing (fail closed). Issue gh pr ready on its own.'
      return 0
    }
  PENDING[${#PENDING[@]}]="flip$TAB$1"
}

# names_helper <word> — 0 when the word, as a command or a shell's script,
# could name the merge helper: its file name starts with the stem, matches
# merge-admitted.sh as a glob, or carries an expansion or brace the guard
# cannot resolve (fail closed). A bare expansion with no file name of its own
# is left to the caller.
names_helper() {
  local b
  lc "${1##*/}"
  b=$LC
  case $b in merge-ad*) return 0 ;; esac
  # A bare expansion, with no path of its own, names nothing here.
  case $1 in
    */*) ;;
    \$* | \"\$*) return 1 ;;
  esac
  case $b in
    *'$'* | *'`'* | *'{'*) return 0 ;;
    *'*'* | *'?'* | *'['*)
      # shellcheck disable=SC2053 # the word is the pattern
      [[ merge-admitted.sh == $b ]]
      return
      ;;
  esac
  return 1
}

# for_merge_check <index> — deny an agent's own run of scripts/ready-flip.sh
# with --for-merge, the merge helper's flag: the word at <index> (the command
# word, 0, or a shell's script operand) names ready-flip.sh and a later word
# is the flag, or a word that could expand into it (an unquoted brace, an
# expansion that is not the value of one of its value-taking options).
for_merge_check() {
  local k=$(($1 + 1)) n=${#SW[@]} w script=${SW[$1]:-}
  lc "${script##*/}"
  case $LC in
    *'{'* | *'$'* | *'`'*)
      # A script name the guard cannot resolve could be ready-flip.sh: only
      # the flag itself refuses, so an ordinary run with expansions defers.
      while [ "$k" -lt "$n" ]; do
        lc "${SW[$k]}"
        case $LC in
          *for-merge*)
            deny_now 'this run'"'"'s script name is an expansion or brace the guard cannot resolve, and it carries the --for-merge flag of scripts/ready-flip.sh, the merge helper'"'"'s own flip - refusing (fail closed). Run scripts/merge-admitted.sh by its path, or leave the PR for the operator.'
            return 0
            ;;
        esac
        k=$((k + 1))
      done
      return 0
      ;;
    ready-flip.sh | *'*'* | *'?'* | *'['*)
      # shellcheck disable=SC2053 # the word is the pattern
      [[ ready-flip.sh == $LC ]] || return 0
      ;;
    *) return 0 ;;
  esac
  local prev=''
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    lc "$w"
    case $LC in
      --for-merge | --for-merge=*) ;;
      *)
        if [ "${SWL[$k]}" = 1 ]; then
          prev=$LC
          k=$((k + 1))
          continue
        fi
        case $LC in *'{'*) prev='' ;; esac
        case $prev in
          --spec | --task | --pr | --worktree | --out | --preconditions | --expect-head | --base | --reason)
            case $LC in
              -*) ;;
              *)
                prev=''
                k=$((k + 1))
                continue
                ;;
            esac
            ;;
        esac
        ;;
    esac
    deny_now 'the --for-merge flag of scripts/ready-flip.sh is the merge helper'"'"'s own flip of a PR its class admitted, and this run carries it or a word that could expand into it; no agent session issues it. Run scripts/merge-admitted.sh under merge_policy: policy-class, write ready-flip.sh'"'"'s options literally, or leave the PR for the operator.'
    return 0
  done
}

queue_merge_helper() {
  if [ "$TIER" = mission-control ]; then
    deny_now 'mission control never runs the merge helper (scripts/merge-admitted.sh), under every merge_policy value: it never merges.'
    return 0
  fi
  if [ "$TIER" = tower ]; then
    deny_now 'the tower never runs the merge helper (scripts/merge-admitted.sh), under every merge_policy value; the skill that owns the unit branch runs it.'
    return 0
  fi
  [ "$2" = 1 ] \
    || {
      deny_now 'this merge-helper run follows a directory change the guard cannot follow, so it cannot read merge_policy for that repository - refusing (fail closed). Run the helper on its own.'
      return 0
    }
  PENDING[${#PENDING[@]}]="merge-helper$TAB$1"
}

# gh api ------------------------------------------------------------------

ghapi_opaque() {
  deny_now "this gh api request cannot be read ($1), so the guard cannot rule out a reserved act - refusing (fail closed). Re-issue it with the endpoint, the method, and the query written inline as literal text: no variable, command substitution, @file or @- field, or --input body."
}

# norm_endpoint <endpoint> — the REST path with the scheme, host, /api/v3,
# leading slash, query string, and fragment removed.
norm_endpoint() {
  local e=$1
  case $e in
    http://* | https://*)
      e=${e#*://}
      case $e in */*) e=${e#*/} ;; *) e='' ;; esac
      ;;
  esac
  e=${e#/}
  case $e in api/v3/*) e=${e#api/v3/} ;; esac
  e=${e%%\#*}
  e=${e%%\?*}
  printf '%s' "$e"
}

# gql_mask <query> — set GQL_MASK to the query with each string literal's
# contents blanked, every offset kept, so a key is read only where GraphQL
# reads one, not inside a commit message. 1 when a string does not close, or a
# block string carries the escaped delimiter \""", whose misreading would
# swap what is string and what is query for the rest of it.
gql_mask() {
  local -a p=() mask=()
  local n i=1 j tl b last
  # One split on the quote, and only lengths kept for a string's body, so the
  # walk stays linear; the here-string's newline keeps a trailing empty piece
  # from being dropped.
  IFS='"' read -r -d '' -a p <<<"$1" || :
  n=${#p[@]}
  last=$((n - 1))
  p[last]=${p[last]%$'\n'}
  mask[0]=${p[0]}
  while [ "$i" -lt "$n" ]; do
    if [ "$((i + 2))" -lt "$n" ] && [ -z "${p[$i]}" ] && [ -z "${p[$((i + 1))]}" ]; then
      # A block string: its body runs to the next three quotes in a row.
      j=$((i + 2))
      tl=0
      while :; do
        [ "$((j + 3))" -lt "$n" ] || return 1
        if [ -z "${p[$((j + 1))]}" ] && [ -z "${p[$((j + 2))]}" ]; then
          case ${p[$j]} in *\\) return 1 ;; esac
          tl=$((tl + ${#p[$j]}))
          break
        fi
        tl=$((tl + ${#p[$j]} + 1))
        j=$((j + 1))
      done
      printf -v b '%*s' "$tl" ''
      mask[${#mask[@]}]='"""'$b'"""'
      i=$((j + 3))
    else
      # A plain string closes at the first quote after an even run of
      # backslashes; dropping each pair of them leaves the run's parity.
      j=$i
      tl=0
      while :; do
        [ "$((j + 1))" -lt "$n" ] || return 1
        tl=$((tl + ${#p[$j]}))
        case ${p[$j]//\\\\/} in
          *\\) tl=$((tl + 1)) ;;
          *) break ;;
        esac
        j=$((j + 1))
      done
      printf -v b '%*s' "$tl" ''
      mask[${#mask[@]}]='"'$b'"'
      i=$((j + 1))
    fi
    [ "$i" -ge "$n" ] || mask[${#mask[@]}]=${p[$i]}
    i=$((i + 1))
  done
  local IFS=''
  GQL_MASK="${mask[*]}"
}

classify_gh_api() {
  local si=$1 k=$2 eff=$3 eff_ok=$4 n=${#SW[@]} w wl name val endopts=0
  local method='' method_lit=1 nfields=0 endpoint='' endpoint_lit=1 npos=0 help=0
  local -a fields=() field_lit=()
  local query_lit=1 query_text=''

  take_value() { # sets VAL / VAL_LIT from the next word
    if [ "$((k + 1))" -ge "$n" ]; then
      return 1
    fi
    k=$((k + 1))
    VAL=${SW[$k]}
    VAL_LIT=${SWL[$k]}
  }
  add_field() { # <kind F|f> <text> <lit>
    local kind=$1 text=$2 l=$3 key=${2%%=*} v=${2#*=}
    fields[${#fields[@]}]=$text
    field_lit[${#field_lit[@]}]=$l
    nfields=$((nfields + 1))
    if [ "$kind" = F ]; then
      case $v in
        @*)
          ghapi_opaque "the field $(sanitize_printable "$key" 'a field') is read from a file or stdin"
          return 1
          ;;
      esac
    fi
    if [ "$key" = query ]; then
      [ "$l" = 1 ] || query_lit=0
      query_text="$query_text$v$NL"
    fi
    return 0
  }
  opt() { # <name> <value-or-empty> <has-value 0|1> <lit>
    local nm=$1 v=$2 hv=$3 l=$4
    case $nm in
      method | X)
        method=$v
        method_lit=$l
        ;;
      field | F) add_field F "$v" "$l" || return 1 ;;
      raw-field | f) add_field f "$v" "$l" || return 1 ;;
      input)
        ghapi_opaque 'it sends an --input body'
        return 1
        ;;
      header | H)
        case $(lower "$v") in
          x-http-method-override*)
            ghapi_opaque 'it overrides the method through a header'
            return 1
            ;;
        esac
        ;;
      cache | hostname | jq | q | preview | p | template | t) ;;
      *) return 2 ;;
    esac
    return 0
  }

  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    wl=${SWL[$k]}
    if [ "$endopts" = 1 ]; then
      npos=$((npos + 1))
      endpoint=$w
      endpoint_lit=$wl
      k=$((k + 1))
      continue
    fi
    case $w in
      --) endopts=1 ;;
      --*=*)
        name=${w%%=*}
        name=${name#--}
        val=${w#*=}
        case $name in
          include | paginate | silent | slurp | verbose | help)
            case $(lower "$val") in
              true | t | 1) [ "$name" != help ] || help=1 ;;
              # --help=false switches help off, so the request runs.
              false | f | 0) [ "$name" != help ] || help=0 ;;
              *)
                ghapi_opaque "the flag --$(sanitize_printable "$name" 'a flag') carries a value the guard does not parse"
                return 0
                ;;
            esac
            ;;
          *)
            opt "$name" "$val" 1 "$wl"
            case $? in
              1) return 0 ;;
              2)
                ghapi_opaque "it carries the flag --$(sanitize_printable "$name" 'an unknown flag'), which gh 2.96.0 does not define"
                return 0
                ;;
            esac
            ;;
        esac
        ;;
      --*)
        name=${w#--}
        case $name in
          include | paginate | silent | slurp | verbose) ;;
          help) help=1 ;;
          method | field | raw-field | input | header | cache | hostname | jq | preview | template)
            if ! take_value; then
              ghapi_opaque "the flag --$name has no value"
              return 0
            fi
            opt "$name" "$VAL" 1 "$VAL_LIT" || return 0
            ;;
          *)
            ghapi_opaque "it carries the flag --$(sanitize_printable "$name" 'an unknown flag'), which gh 2.96.0 does not define"
            return 0
            ;;
        esac
        ;;
      -)
        npos=$((npos + 1))
        endpoint=$w
        endpoint_lit=$wl
        ;;
      -*)
        # pflag bundles short flags; a value-taking one ends the bundle, its
        # value being the rest of the word (one leading `=` dropped) or the
        # next word.
        local b=${w#-} c rest
        while [ -n "$b" ]; do
          c=${b:0:1}
          rest=${b:1}
          case $c in
            i) b=$rest ;;
            h)
              help=1
              b=$rest
              ;;
            F | H | q | X | p | f | t)
              if [ -n "$rest" ]; then
                rest=${rest#=}
                opt "$c" "$rest" 1 "$wl" || return 0
              else
                if ! take_value; then
                  ghapi_opaque "the flag -$c has no value"
                  return 0
                fi
                opt "$c" "$VAL" 1 "$VAL_LIT" || return 0
              fi
              b=''
              ;;
            *)
              ghapi_opaque "it carries the flag -$(sanitize_printable "$c" '?'), which gh 2.96.0 does not define"
              return 0
              ;;
          esac
        done
        ;;
      *)
        npos=$((npos + 1))
        endpoint=$w
        endpoint_lit=$wl
        ;;
    esac
    k=$((k + 1))
  done

  [ "$help" = 0 ] || return 0
  if [ "$npos" != 1 ]; then
    ghapi_opaque "it names $npos endpoints where gh takes exactly one"
    return 0
  fi

  # The act's names, matched in the quote-removed text of every field,
  # whatever the endpoint and whatever the method.
  local all_fields='' f
  for f in ${fields[@]+"${fields[@]}"}; do
    all_fields="$all_fields$f$NL"
  done
  case $all_fields in
    *markPullRequestReadyForReview*)
      deny_now 'this gh api request marks a pull request ready; the gh api spelling is never the permitted path, because the ready-guard cannot check it. Use gh pr ready <number>, which the policy and the ready-guard both read.'
      return 0
      ;;
    *convertPullRequestToDraft*)
      deny_now 'this gh api request converts a pull request to draft; re-drafting is reserved to the corrective helper (scripts/request-reviewer.sh). Ask the operator if a PR needs to go back to draft.'
      return 0
      ;;
    *mergePullRequest* | *enablePullRequestAutoMerge* | *enqueuePullRequest*)
      deny_now 'this gh api request merges a pull request, enables auto-merge, or enqueues it; no agent merges through gh api under any merge_policy value. The operator merges or enables auto-merge (under policy-class, the merge helper is the only agent path).'
      return 0
      ;;
    *mergeBranch* | *updatePullRequestBranch*)
      deny_now 'this gh api request merges into a branch on the host; the gh api spelling of a base merge is never the permitted path. Merge the PR base locally, from a worker session in its own worktree: scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id), or git merge origin/main.'
      return 0
      ;;
    *updateRefs* | *updateRef* | *deleteRef*)
      deny_now 'this gh api request updates or deletes a ref through GraphQL, whose target and force flag the guard cannot read - refusing (fail closed). Push with git instead.'
      return 0
      ;;
  esac

  # The method: the last one given, else POST when a field is present (gh's
  # implied POST), else GET. graphql is a write whatever the method says
  # short of an explicit GET.
  local um is_write=1 ep
  if [ -n "$method" ]; then
    if [ "$method_lit" != 1 ]; then
      ghapi_opaque 'its method is not literal'
      return 0
    fi
    um=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
  elif [ "$nfields" -gt 0 ]; then
    um=POST
  else
    um=GET
  fi
  case $um in GET | HEAD) is_write=0 ;; esac
  [ "$is_write" = 1 ] || return 0

  [ "$endpoint_lit" = 1 ] || {
    ghapi_opaque 'it writes to an endpoint that is not literal'
    return 0
  }
  [ "$query_lit" = 1 ] || {
    ghapi_opaque 'its query field is not literal'
    return 0
  }
  case $query_text in
    *'{branch}'*)
      ghapi_opaque 'its query carries the {branch} placeholder'
      return 0
      ;;
  esac

  ep=$(norm_endpoint "$endpoint")
  case $ep in
    *%* | *..* | *//* | */ | . | ./* | */. | */./*)
      ghapi_opaque 'its path carries a percent escape, a dot segment, or an empty segment'
      return 0
      ;;
  esac

  # GraphQL writes that name a branch: the target must be a literal branch
  # name in the query, checked as any host ref write (queue_host_write).
  case $all_fields in
    *createCommitOnBranch* | *createRef* | *createLinkedBranch*)
      # A variable or a comment in the query can carry the real target while
      # a literal one decoys the read, so either refuses.
      case $query_text in
        *'$'* | *'#'*)
          ghapi_opaque 'it creates a commit or a ref through a query carrying a variable or a comment, so its target branch cannot be read'
          return 0
          ;;
      esac
      local targets='' re='(branchName|qualifiedName|name)[[:space:]]*:[[:space:]]*"([^"]*)"' t rest=$query_text
      while [[ $rest =~ $re ]]; do
        t=${BASH_REMATCH[2]}
        rest=${rest#*"${BASH_REMATCH[0]}"}
        t=${t#refs/heads/}
        case $t in refs/*) continue ;; esac
        # An empty literal is the opening of a block string ("""name"""),
        # whose content the pattern does not read.
        [ -n "$t" ] || {
          ghapi_opaque 'it creates a commit or a ref on a branch named in a form the guard does not read (an empty or block string)'
          return 0
        }
        targets="$targets $t"
      done
      # GraphQL ignores a comma and a byte-order mark as it ignores white
      # space, so a key can stand apart from its colon or its value by one,
      # and a block string, an escape or a node id hides the name. Every
      # occurrence of a key that can carry the target outside a string is
      # read wherever it stands, and one whose value is not a plain string
      # refuses, so a literal name elsewhere in the query cannot stand in for
      # it. The byte-order mark becomes three blanks, keeping each offset.
      local kre='(^|[^A-Za-z0-9_])(branchName|qualifiedName|name|id)[[:space:],]*:[[:space:],]*' key m pre off=0 qs nkeys=0
      qs=${query_text//$'\357\273\277'/   }
      gql_mask "$qs" || {
        ghapi_opaque 'its query carries a string that does not close, or a block string with an escaped delimiter'
        return 0
      }
      rest=$GQL_MASK
      while [[ $rest =~ $kre ]]; do
        # Each key costs a pass over the rest of the query; no branch write
        # needs this many.
        nkeys=$((nkeys + 1))
        if [ "$nkeys" -gt 64 ]; then
          ghapi_opaque 'its query carries more target keys than any branch write needs'
          return 0
        fi
        key=${BASH_REMATCH[2]}
        m=${BASH_REMATCH[0]}
        pre=${rest%%"$m"*}
        off=$((off + ${#pre} + ${#m}))
        rest=${GQL_MASK:$off}
        if [ "$key" = id ]; then
          ghapi_opaque 'it names a target by node id, which the guard cannot resolve to a branch name'
          return 0
        fi
        t=${qs:$off}
        case $t in
          '"""'*) t='' ;;
          '"'*'"'*)
            t=${t#\"}
            t=${t%%\"*}
            ;;
          *) t='' ;;
        esac
        case $t in
          *[![:space:]]*) ;;
          *) t='' ;;
        esac
        case $t in
          '' | *\\*)
            ghapi_opaque "its $key key is not followed by a plain, non-empty string, so its target branch cannot be read"
            return 0
            ;;
        esac
        t=${t#refs/heads/}
        case $t in
          refs/*) continue ;;
          heads/?*) targets="$targets ${t#heads/}" ;;
        esac
        targets="$targets $t"
      done
      # Each name once, and a list holding only blanks names nothing.
      local uniq='' u
      # shellcheck disable=SC2086 # the target list, split on purpose (noglob is on)
      for u in $targets; do
        case " $uniq " in *" $u "*) ;; *) uniq="$uniq $u" ;; esac
      done
      case "$uniq" in
        '' | *'{branch}'* | *'$'*)
          ghapi_opaque 'it creates a commit or a ref on a branch it does not name literally in the query'
          return 0
          ;;
      esac
      # shellcheck disable=SC2086 # the target list, split on purpose (noglob is on)
      queue_host_write "$eff" "$eff_ok" "this gh api commit or ref write" $uniq
      return 0
      ;;
  esac

  # REST paths, matched case-insensitively. repositories/<id>/ reaches the
  # same routes as repos/<owner>/<repo>/, so it is read as that prefix.
  local lp seg_count
  fold_lower "$ep"
  case $FOLD in repositories/*/*) ep="repos/-/${ep#*/}" ;; esac
  fold_lower "$ep"
  lp=$FOLD
  local IFS_save=$IFS
  IFS=/
  # shellcheck disable=SC2086 # split on / on purpose (noglob is on)
  set -- $lp
  IFS=$IFS_save
  seg_count=$#
  [ "${1:-}" = repos ] || return 0
  case "$seg_count:${4:-}:${6:-}" in
    6:pulls:merge)
      deny_now 'this gh api request merges a pull request; no agent merges through gh api under any merge_policy value. The operator merges or enables auto-merge.'
      return 0
      ;;
    6:pulls:update-branch)
      deny_now 'this gh api request updates a pull request branch from its base on the host; merge the PR base locally instead, from a worker session in its own worktree: scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id), or git merge origin/main.'
      return 0
      ;;
  esac
  case "$seg_count:${4:-}" in
    4:merges | 4:merge-upstream)
      deny_now 'this gh api request merges into a branch on the host; the gh api spelling of a base merge is never the permitted path. Merge the PR base locally, from a worker session in its own worktree: scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id), or git merge origin/main.'
      return 0
      ;;
  esac
  if [ "${4:-}" = git ] && [ "${5:-}" = refs ]; then
    local fv force='' ref_target=''
    local i2=0
    while [ "$i2" -lt "${#fields[@]}" ]; do
      fv=${fields[$i2]}
      case $fv in
        force=*)
          [ "${field_lit[$i2]}" = 1 ] || {
            ghapi_opaque 'its force field is not literal'
            return 0
          }
          force=$(lower "${fv#force=}")
          ;;
        ref=*)
          [ "${field_lit[$i2]}" = 1 ] || {
            ghapi_opaque 'its ref field is not literal'
            return 0
          }
          ref_target=${fv#ref=}
          ;;
      esac
      i2=$((i2 + 1))
    done
    case $force in
      '' | false | 0) ;;
      *)
        deny_now 'this gh api request force-updates a ref; a forced ref update is never permitted to an agent session through gh api. Push new commits with git instead.'
        return 0
        ;;
    esac
    # The target: the path after git/refs/, or the ref field on a create.
    local orig_rest=${lp#*/*/*/git/refs}
    orig_rest=${orig_rest#/}
    [ -n "$orig_rest" ] || orig_rest=$ref_target
    orig_rest=${orig_rest#refs/}
    case $orig_rest in
      '')
        return 0
        ;;
      *'{branch}'*)
        ghapi_opaque 'its ref target carries the {branch} placeholder'
        return 0
        ;;
      heads/*)
        if [ "$um" = DELETE ] && { { [ "$TIER" = worker ] && is_unit_branch "${orig_rest#heads/}"; } \
          || { [ "$TIER" != mission-control ] && is_spec_family "${orig_rest#heads/}"; }; }; then
          deny_now "$(remote_delete_deny "this gh api request" "${orig_rest#heads/}")"
          return 0
        fi
        queue_host_write "$eff" "$eff_ok" "this gh api ref write" "${orig_rest#heads/}"
        ;;
    esac
    return 0
  fi
  if [ "${4:-}" = branches ] && [ "$seg_count" -ge 6 ] && [ "${!seg_count}" = rename ]; then
    # A rename writes both branches: the one it moves away and the one it
    # creates. The name is cut by segment, not by spelling, since the route
    # is read whatever the case of branches/ and /rename.
    local renamed=${ep#*/*/*/*/}
    renamed=${renamed%/*}
    case $renamed in
      *'{branch}'*)
        ghapi_opaque 'its renamed branch is the {branch} placeholder'
        return 0
        ;;
    esac
    local fv new_name='' i2=0
    while [ "$i2" -lt "${#fields[@]}" ]; do
      fv=${fields[$i2]}
      case $fv in
        new_name=*)
          [ "${field_lit[$i2]}" = 1 ] || {
            ghapi_opaque 'its new_name field is not literal'
            return 0
          }
          new_name=${fv#new_name=}
          ;;
      esac
      i2=$((i2 + 1))
    done
    case $new_name in
      '' | *'{branch}'*)
        ghapi_opaque 'its new_name field is not a literal branch name'
        return 0
        ;;
    esac
    queue_host_write "$eff" "$eff_ok" "this gh api branch rename" "$renamed" "$new_name"
    return 0
  fi
  if [ "${4:-}" = contents ] && [ "$seg_count" -ge 5 ]; then
    local fv br='' have_br=0 i2=0
    while [ "$i2" -lt "${#fields[@]}" ]; do
      fv=${fields[$i2]}
      case $fv in
        branch=*)
          [ "${field_lit[$i2]}" = 1 ] || {
            ghapi_opaque 'its branch field is not literal'
            return 0
          }
          br=${fv#branch=}
          have_br=1
          ;;
      esac
      i2=$((i2 + 1))
    done
    if [ "$have_br" = 0 ]; then
      deny_now 'this gh api contents write names no branch, so it writes the repository default branch, which is protected - refusing. Name your own unit branch in a literal branch field.'
      return 0
    fi
    case $br in
      *'{branch}'* | '')
        ghapi_opaque 'its branch field is not a literal branch name'
        return 0
        ;;
    esac
    queue_host_write "$eff" "$eff_ok" "this gh api contents write" "${br#refs/heads/}"
  fi
  return 0
}

# queue_host_write <eff> <eff_ok> <what> <branch...> — a host ref write:
# denied at once when it names a spec PR branch, else queued for the
# protected-set read. A name the guard will not check, and the mission-control
# tier, keep queue_protected's own refusal, so no unchecked name reaches a
# reason.
queue_host_write() {
  local b
  if [ "$TIER" != mission-control ]; then
    for b in "${@:4}"; do
      valid_branch "$b" || {
        queue_protected "$@"
        return 0
      }
    done
    if spec_pr_branch_hit "${@:4}"; then
      deny_now "$(spec_pr_branch_text "$3")"
      return 0
    fi
  fi
  queue_protected "$@"
}

# remote_delete_deny <what> <branch> — the reason for deleting, on the remote,
# a unit branch (the worker tier's refusal) or a spec's amendment or
# spec-rework branch (the worker's and the tower's).
remote_delete_deny() {
  if is_spec_family "$2"; then
    printf '%s' "$1 deletes $(sanitize_printable "$2" 'a spec branch') on the remote, a spec PR branch (a spec's amendment or spec-rework branch) and so a spec branch; neither a worker nor the tower deletes one, since deleting and pushing it again would rewrite it with no lease - refusing. Leave it to the operator."
    return 0
  fi
  printf '%s' "$1 deletes $(sanitize_printable "$2" 'a unit branch') on the remote; a worker never deletes a unit branch, its own included, since deleting and pushing it again would publish a rewrite with no lease - refusing. Add new commits, or publish a rewrite of your own draft branch through scripts/worker-branch-sync.sh push."
}

# queue_protected <eff> <eff_ok> <what> <branch...>
queue_protected() {
  local eff=$1 eff_ok=$2 what=$3 b
  shift 3
  if [ "$TIER" = mission-control ]; then
    deny_now "mission control writes no branch on the host, and $what writes or deletes one; every change goes through a session it dispatches - refusing."
    return 0
  fi
  for b in "$@"; do
    valid_branch "$b" \
      || {
        deny_now "$what targets a ref name the guard will not check ($(sanitize_printable "$b" 'unprintable')) - refusing (fail closed)."
        return 0
      }
  done
  [ "$eff_ok" = 1 ] \
    || {
      deny_now "$what runs after a directory change the guard cannot follow, so it cannot read the protected set for that repository - refusing (fail closed). Issue it on its own."
      return 0
    }
  PENDING[${#PENDING[@]}]="protected$TAB$eff$TAB$what$TAB$*"
}

# --------------------------------------------------------------------------
# git.

GIT_BUILTINS=' add am annotate apply archive backfill bisect blame branch bugreport bundle cat-file check-attr check-ignore check-mailmap check-ref-format checkout checkout-index cherry cherry-pick citool clean clone column commit commit-graph commit-tree config count-objects credential describe diagnose diff diff-files diff-index diff-tree difftool fast-export fast-import fetch fetch-pack filter-branch for-each-ref for-each-repo format-patch fsck gc get-tar-commit-id grep gui hash-object help hook index-pack init instaweb interpret-trailers log ls-files ls-remote ls-tree mailinfo mailsplit maintenance merge merge-base merge-file merge-index merge-tree mergetool mktag mktree multi-pack-index mv name-rev notes pack-objects pack-redundant pack-refs patch-id prune prune-packed pull push range-diff read-tree rebase reflog refs remote repack replace replay repo request-pull rerere reset restore rev-list rev-parse revert rm send-email send-pack shortlog show show-branch show-index show-ref sparse-checkout stash status stripspace submodule switch symbolic-ref tag unpack-file unpack-objects update-index update-ref update-server-info var verify-commit verify-pack verify-tag version whatchanged worktree write-tree '

GIT_ENV=0

# The git subcommands that only read, whatever their arguments, once the
# writing and executing flags below are refused.
MC_GIT_READS=' status log show diff rev-parse ls-files ls-remote ls-tree cat-file for-each-ref merge-base describe blame annotate grep shortlog rev-list name-rev show-ref show-branch whatchanged var count-objects check-ignore check-attr check-mailmap check-ref-format diff-tree diff-files diff-index range-diff cherry version verify-commit verify-tag patch-id '

# mc_git_reads <subcommand> <first-arg-index> — 0 when the git segment in SW[]
# only reads: an inspection command with no flag that writes a file or runs a
# program, or the listing form of a command that can also write, whose read
# verb comes first. An option is skipped only when it is known: one the guard
# cannot place may take the next word as its value, so it counts as a write.
mc_git_reads() {
  local sub=$1 a first=${SW[$2]:-} pos=0 list=0 skip=0 after=0
  for a in "${SW[@]:$2}"; do
    [ "$a" != -- ] || break
    # git takes any unambiguous prefix of a long option, so the prefixes
    # refuse too.
    case $a in
      --outp* | --e | --ex | --ext* | --textc*) return 1 ;;
    esac
    case $sub:$a in
      grep:--op* | grep:-O* | grep:-[!-]*O* | ls-remote:--u* | ls-remote:--exec* | cat-file:--fi* | cat-file:--t*) return 1 ;;
    esac
  done
  case " $MC_GIT_READS " in *" $sub "*) return 0 ;; esac
  case $sub in
    stash | notes)
      case $first in list | show) return 0 ;; esac
      return 1
      ;;
    worktree) [ "$first" = list ] && return 0 || return 1 ;;
    reflog)
      case $first in '' | show | exists | -*) ;; *) return 1 ;; esac
      for a in "${SW[@]:$2}"; do
        case $a in expire | delete | drop) return 1 ;; esac
      done
      return 0
      ;;
    remote)
      case $first in show | get-url) return 0 ;; esac
      for a in "${SW[@]:$2}"; do
        case $a in -v | --verbose) ;; *) return 1 ;; esac
      done
      return 0
      ;;
  esac
  for a in "${SW[@]:$2}"; do
    if [ "$skip" = 1 ]; then
      skip=0
      continue
    fi
    if [ "$after" = 1 ]; then
      pos=$((pos + 1))
      continue
    fi
    case $sub:$a in
      *:--) after=1 ;;
      branch:-l | branch:--list | tag:-l | tag:--list) list=1 ;;
      branch:--contains | branch:--no-contains | branch:--merged | branch:--no-merged | branch:--points-at | \
        branch:--sort | branch:--format | tag:--contains | tag:--no-contains | tag:--merged | \
        tag:--no-merged | tag:--points-at | tag:--sort | tag:--format) skip=1 ;;
      branch:-a | branch:--all | branch:-r | branch:--remotes | branch:-v | branch:-vv | branch:--verbose | \
        branch:--show-current | branch:-i | branch:--ignore-case | branch:--omit-empty | \
        branch:--column | branch:--no-column | branch:--color | branch:--no-color | branch:--no-abbrev | \
        tag:-n | tag:-n[0-9]* | tag:-i | tag:--ignore-case | tag:--omit-empty | tag:--column | \
        tag:--no-column | tag:--color | branch:--abbrev=*) ;;
      branch:--contains=* | branch:--no-contains=* | branch:--merged=* | branch:--no-merged=* | \
        branch:--points-at=* | branch:--sort=* | branch:--format=* | branch:--column=* | branch:--color=* | \
        tag:--contains=* | tag:--no-contains=* | tag:--merged=* | tag:--no-merged=* | tag:--points-at=* | \
        tag:--sort=* | tag:--format=* | tag:--column=* | tag:--color=*) ;;
      config:--get | config:--get-all | config:--get-regexp | config:--get-urlmatch | config:--list | \
        config:-l | config:--get-colors | config:--get-color) list=1 ;;
      config:--global | config:--system | config:--local | config:--worktree | config:--show-origin | \
        config:--show-scope | config:--null | config:-z | config:--name-only | config:--includes | \
        config:--no-includes | config:--all | config:--regexp | config:--fixed-value | config:--bool | \
        config:--int | config:--path | config:--type=* | config:--default=* | config:--url=* | \
        config:--value=*) ;;
      symbolic-ref:-q | symbolic-ref:--quiet | symbolic-ref:--short | symbolic-ref:--no-recurse) ;;
      *:-*) return 1 ;;
      *) pos=$((pos + 1)) ;;
    esac
  done
  case $sub in
    branch | tag) [ "$pos" = 0 ] || [ "$list" = 1 ] ;;
    config)
      case $first in get | list) return 0 ;; esac
      [ "$list" = 1 ]
      ;;
    symbolic-ref) [ "$pos" = 1 ] ;;
    *) return 1 ;;
  esac
}

classify_git() {
  local si=$1 k=1 n=${#SW[@]} w key foreign=0 cflag=0 dir=$2 dir_ok=$3 sub='' a
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    case $w in
      -C)
        k=$((k + 1))
        [ "$k" -lt "$n" ] || return 0
        if [ "${SWL[$k]}" != 1 ]; then
          dir_ok=0
        else
          case ${SW[$k]} in
            /*) dir=${SW[$k]} ;;
            *) dir="$dir/${SW[$k]}" ;;
          esac
        fi
        ;;
      -C?*)
        case ${w#-C} in
          /*) dir=${w#-C} ;;
          *) dir="$dir/${w#-C}" ;;
        esac
        [ "${SWL[$k]}" = 1 ] || dir_ok=0
        ;;
      -c | --config-env)
        cflag=1
        k=$((k + 1))
        key=${SW[$k]:-}
        git_config_key_check "$key" || return 0
        ;;
      -c?* | --config-env=*)
        cflag=1
        key=${w#-c}
        key=${key#--config-env=}
        git_config_key_check "$key" || return 0
        ;;
      --git-dir | --work-tree | --namespace | --super-prefix | --attr-source | --list-cmds)
        foreign=1
        k=$((k + 1))
        ;;
      --git-dir=* | --work-tree=* | --namespace=* | --super-prefix=* | --attr-source=* | --bare | --exec-path=* | --list-cmds=*)
        foreign=1
        ;;
      -p | -P | --paginate | --no-pager | --no-replace-objects | --no-lazy-fetch | --no-optional-locks | \
        --no-advice | --literal-pathspecs | --glob-pathspecs | --noglob-pathspecs | --icase-pathspecs) ;;
      --exec-path | --html-path | --man-path | --info-path | --version | --help | -v | -h) return 0 ;;
      -*)
        # A global option the guard does not know: it cannot tell whether it
        # takes the next word, so it cannot find the subcommand.
        deny_now "this git command carries a global option the guard does not read ($(sanitize_printable "$w" 'unprintable')) - refusing (fail closed). Put the subcommand first."
        return 0
        ;;
      *)
        sub=$w
        break
        ;;
    esac
    k=$((k + 1))
  done
  [ -n "$sub" ] || return 0
  [ "${SWL[$k]}" = 1 ] || {
    deny_now 'this git command names its subcommand through an expansion the guard cannot read - refusing (fail closed). Write the subcommand literally.'
    return 0
  }
  [ -d "$dir" ] || dir_ok=0

  # A case-insensitive filesystem runs `git REBASE` as git-rebase.
  lc "$sub"
  case $LC in
    merge | pull | rebase | commit | push)
      [ "$sub" = "$LC" ] \
        || {
          deny_now "this git subcommand is a reserved one spelled in another case ($(sanitize_printable "$sub" 'unprintable')) - refusing. Spell it in lower case."
          return 0
        }
      ;;
  esac
  # git help is no read (--web and the configured man viewers run a
  # program), but it changes nothing either: the guard leaves it to the
  # operator's prompt.
  if [ "$TIER" = mission-control ] && [ "$LC" = help ]; then
    return 0
  fi
  if [ "$TIER" = mission-control ]; then
    # Configuration, environment and a moved exec path can make any read run
    # a program (an fsmonitor, an external diff, a pager, a remote helper).
    local gw
    for gw in "${SW[@]:1:$((k - 1))}"; do
      case $gw in --exec-path=*) cflag=1 ;; esac
    done
    if [ "$cflag" = 1 ] || [ "$GIT_ENV" = 1 ] || [ "$ST_CFG" = 1 ]; then
      deny_now "mission control runs no git mutation, and this git command carries -c configuration or a GIT_* variable, which can make even a read run a program - refusing (fail closed). Run it without them."
      return 0
    fi
    case " $GIT_BUILTINS " in
      *" $LC "*)
        mc_git_reads "$LC" "$((k + 1))" \
          || deny_now "mission control runs no git mutation (git $(sanitize_printable "$sub" 'this subcommand') in this form can change a repository); every change goes through a session it dispatches - refusing. Read with a listing or inspection form, or dispatch the change."
        ;;
      *) deny_now "mission control runs no git mutation, and git $(sanitize_printable "$sub" 'this subcommand') is an alias or an external command the guard does not follow - refusing (fail closed). Run the git subcommand directly." ;;
    esac
    return 0
  fi
  # git remote fetches too (remote update, remote add -f), from the same
  # configuration; its read forms (none, show, get-url) fetch nothing.
  local rsub=''
  if [ "$LC" = remote ]; then
    for a in "${SW[@]:$((k + 1))}"; do
      case $a in -*) ;; *)
        rsub=$a
        break
        ;;
      esac
    done
  fi
  if [ "$TIER" = tower ] && { [ "$LC" = fetch ] || { [ "$LC" = remote ] && [ -n "$rsub" ] && [ "$rsub" != show ] && [ "$rsub" != get-url ]; }; } \
    && { [ "$cflag" = 1 ] || [ "$GIT_ENV" = 1 ] || [ "$ST_CFG" = 1 ]; }; then
    deny_now "this git $LC runs with -c configuration, a GIT_* variable, or a git config or remote change (an upstream-recording fetch or pull included) in the same command, any of which can set a refspec writing a local branch, or record what a later fetch or pull reads, where the guard cannot read it - refusing (fail closed). Run it on its own, without them."
    return 0
  fi
  [ "$TIER" != tower ] || classify_tower_git "$LC" "$k" "$dir" "$dir_ok"

  case " $GIT_BUILTINS " in
    *" $sub "*) ;;
    *)
      # An alias or a git-<name> program may write any configuration,
      # a filter program included.
      ST_FILT=1
      if [ "$GIT_ENV" = 1 ] || [ "$ST_CFG" = 1 ]; then
        deny_now "this git $(sanitize_printable "$sub" 'subcommand') runs where git configuration is set in the same command or its environment (a GIT_* variable, git config, git remote, or an upstream-recording fetch or pull), so the guard cannot tell what it runs - refusing (fail closed). Run the configuration change and the command separately."
        return 0
      fi
      # git reads aliases from a repository the guard cannot place here.
      if [ "$dir_ok" = 0 ] || { [ "$TIER" = tower ] && [ "$foreign" = 1 ]; }; then
        deny_now "this git $(sanitize_printable "$sub" 'subcommand') may be an alias of a repository or directory the guard cannot follow (one named by a global option such as --git-dir, a cd it cannot follow, or a -C target it cannot read), so the guard cannot read what it expands to - refusing (fail closed). Run the git subcommand directly, from inside the repository's worktree."
        return 0
      fi
      git_alias_check "$sub" "$dir"
      return 0
      ;;
  esac

  G_FOREIGN=$foreign
  G_CFLAG=$cflag
  classify_git_act "$sub" "$k" "$dir" "$dir_ok"
  git_state_after "$sub" "$((k + 1))"
}

# act_gate <what> <kind> — refuse a reserved act whose repository, config, or
# state the guard cannot read: a foreign repository option, a GIT_* variable
# or -c setting, HOME or XDG_CONFIG_HOME on the act or before it, or a change
# an earlier segment of the same command makes.
# <kind> is merge, rewrite, or push. Returns 1 after queuing the refusal.
act_gate() {
  local what=$1 kind=$2
  if [ "$G_FOREIGN" = 1 ]; then
    deny_now "$what carries --git-dir, --work-tree, --namespace, --attr-source, or --bare, which the guard does not follow - refusing (fail closed). Run it from inside the worktree instead (cd into it as a command of its own, then plain git): the profiles deny git -C <dir> before push, commit and reset."
    return 1
  fi
  if [ "$GIT_ENV" = 1 ]; then
    deny_now "$what runs with a GIT_* environment variable set in the same command, which can redirect its repository or configuration where the guard cannot read it - refusing (fail closed). Run it without the variable."
    return 1
  fi
  if [ "$G_CFLAG" = 1 ]; then
    deny_now "$what carries -c configuration, which can change what it does (a pull into a rebase, a push into a mirror) where the guard cannot read it - refusing (fail closed). Run it without -c."
    return 1
  fi
  if [ "$G_CFGENV" = 1 ]; then
    deny_now "$what runs with, or after, HOME or XDG_CONFIG_HOME set, dropped or possibly bound (by an assignment, a builtin, a nameref, or a name the guard cannot read) in the same command, which can move the global configuration git reads away from the one the guard reads - refusing (fail closed). Run it without that setting, as its own command."
    return 1
  fi
  if [ "$ST_CFG" = 1 ] || [ "$ST_REF" = 1 ]; then
    deny_now "$what follows a git config, remote, branch, checkout, switch, reset, or ref change, or a fetch or pull that records an upstream, in the same command; the guard checks the state as it is before the command runs - refusing (fail closed). Run the change first, as its own command."
    return 1
  fi
  if [ "$kind" = rewrite ] && { [ "$ST_PUSH" = 1 ] || [ "$ST_FETCH" = 1 ] || [ "$ST_HEAD" = 1 ]; }; then
    deny_now "$what follows a push, a fetch, or a commit-making command (a merge, pull, commit, cherry-pick, am, revert, or rebase) in the same command, which moves what the rewrite would reach after the guard read it - refusing (fail closed). Run that command first, on its own."
    return 1
  fi
  if [ "$kind" = merge ] && [ "$ST_FETCHSPEC" = 1 ]; then
    deny_now "$what follows a fetch that writes a local ref in the same command - refusing (fail closed). Run the fetch first, as its own command."
    return 1
  fi
  return 0
}

# git_state_after <sub> <first-arg-index> — record what this git segment
# changes for the segments after it.
git_state_after() {
  local a pos=0 ro=0 rsub='' renaming
  for a in "${SW[@]:$2}"; do
    case $a in -*) ;; *) [ -n "$rsub" ] || rsub=$a ;; esac
    case $a in
      --get | --get-all | --get-regexp | --get-urlmatch | --list | -l | --show-current | -v | -vv | show | get-url | list) ro=1 ;;
      -*) ;;
      *) pos=$((pos + 1)) ;;
    esac
  done
  case $1 in
    config)
      # A config command reads only by a read option standing as an option
      # (before the first argument, not after --, not as a value option's
      # value) or by a leading list or get subcommand: a read word anywhere
      # else is a key, value, value-pattern or comment, and git writes the key
      # all the same. A removal, rename, replace, add or edit changes the
      # configuration, and a removal can uncover a value a lower layer or an
      # earlier include sets.
      local cro=0 cw=0 skip=0 args=0 cpos=0 x nm
      for a in "${SW[@]:$2}"; do
        # A value option's value counts toward the words, so a one-argument
        # form beside one reads as a write (fail closed).
        if [ "$skip" = 1 ]; then
          skip=0
          cpos=$((cpos + 1))
          continue
        fi
        case $a in
          --un* | --rem* | --ren* | --rep* | --add | --ed* | -e | -[!-]*e*) cw=1 ;;
        esac
        # From the first argument on, git reads every word as one.
        if [ "$args" = 1 ]; then
          cpos=$((cpos + 1))
          continue
        fi
        case $a in
          --) args=1 ;;
          --get | --get-all | --get-regexp | --get-urlmatch | --get-color | --get-colorbool | --list | -l) cro=1 ;;
          -[!-]*)
            # A short cluster takes the next word when its first value
            # option (f or t) ends it; -fof carries its value attached.
            nm=${a#-}
            case $nm in
              *[ft])
                case ${nm%?} in *[ft]*) ;; *) skip=1 ;; esac
                ;;
            esac
            ;;
          --?*)
            # A value option in any abbreviation git takes (--c, --comm)
            # takes the next word, whatever it spells.
            nm=${a#--}
            for x in comment file blob type default value; do
              case $x in "$nm"*) skip=1 ;; esac
            done
            ;;
          -*) ;;
          list | get)
            cro=1
            args=1
            ;;
          set | unset | rename-section | remove-section | edit)
            cw=1
            args=1
            ;;
          *)
            args=1
            cpos=$((cpos + 1))
            ;;
        esac
      done
      [ "$cw" = 0 ] || ST_CFG=1
      [ "$cro" = 1 ] || [ "$cpos" -lt 2 ] || ST_CFG=1
      # Every word is screened here whatever the read evidence says, since a
      # value or value-pattern can spell a read verb (git config
      # filter.y.clean sh list writes the key). Any filter key but required
      # may be a program, and a section renamed into filter.* brings its keys
      # along; an include, an editor or a word the shell may still expand (a
      # brace sequence spells fil{t..t}er) may set anything. The rename word
      # may follow the key, so it is looked for first.
      renaming=0
      for a in "${SW[@]:$2}"; do
        case $a in --ren* | rename-section) renaming=1 ;; esac
      done
      for a in "${SW[@]:$2}"; do
        lc "$a"
        case $LC in
          -e* | -[!-]*e* | --ed* | edit | include* | *'$'* | *'`'* | *'{'*) ST_FILT=1 ;;
          filter.*.required) [ "$renaming" = 0 ] || ST_FILT=1 ;;
          filter.*) ST_FILT=1 ;;
        esac
      done
      ;;
    # A clone or init writes configuration into a directory that may already
    # exist: from -c or --config, before the subcommand or after it, or from a
    # template that options, configuration or the environment can name.
    clone | init) ST_FILT=1 ;;
    # A remote's own name or URL may be a read word, so only the subcommand
    # decides.
    remote)
      case $rsub in '' | show | get-url) ;; *) ST_CFG=1 ;; esac
      ;;
    tag) [ "$ro" = 1 ] || [ "$pos" = 0 ] || ST_REF=1 ;;
    branch)
      # Only a list-mode option makes a branch name a pattern; beside -v, or
      # spelled list or show, it creates a branch, whose upstream git may
      # record. A move, copy, delete, force, upstream or description option,
      # in any abbreviation git takes, writes whatever stands beside it, and
      # an upstream set in one word leaves no positional. A value option's
      # value, spelled in full or abbreviated to two letters or more (--sor
      # -committerdate), is neither a name nor a cluster; after -- or
      # --end-of-options every word is a name.
      # List mode is kept in four groups: --list and its siblings (-l, -a,
      # -r), which --no-list clears; the --contains and --merged filters,
      # which git keeps in list mode whatever follows; --points-at, which
      # --no-points-at clears; and --show-current, which --no-show-current
      # clears; each negation in any abbreviation git takes. A later list
      # option sets its group again.
      local bl_l=0 bl_f=0 bl_p=0 bl_c=0 bpos=0 skip=0 ends=0 x nm
      for a in "${SW[@]:$2}"; do
        if [ "$skip" = 1 ]; then
          skip=0
          continue
        fi
        if [ "$ends" = 1 ]; then
          bpos=$((bpos + 1))
          continue
        fi
        case $a in
          --list | -l | -a | --all | -r | --remotes) bl_l=1 ;;
          --contains* | --no-contains* | --merged* | --no-merged*) bl_f=1 ;;
          --points-at*) bl_p=1 ;;
          --show-current) bl_c=1 ;;
        esac
        case $a in
          -- | --end-of-options) ends=1 ;;
          --*)
            nm=${a#--}
            nm=${nm%%=*}
            for x in move copy delete force track no-track set-upstream-to unset-upstream edit-description; do
              case $x in "$nm"*) ST_REF=1 ;; esac
            done
            if [ "${#nm}" -ge 3 ]; then
              x=no-list
              case $x in "$nm"*) bl_l=0 ;; esac
              x=no-points-at
              case $x in "$nm"*) bl_p=0 ;; esac
              x=no-show-current
              case $x in "$nm"*) bl_c=0 ;; esac
            fi
            case $a in
              *=*) ;;
              *)
                if [ "${#nm}" -ge 2 ]; then
                  for x in sort format contains no-contains merged no-merged points-at; do
                    case $x in "$nm"*) skip=1 ;; esac
                  done
                fi
                ;;
            esac
            ;;
          -?*)
            case $a in -*[mMcCdDfut]*) ST_REF=1 ;; esac
            ;;
          *) bpos=$((bpos + 1)) ;;
        esac
      done
      [ "$bl_l$bl_f$bl_p$bl_c" != 0000 ] || [ "$bpos" = 0 ] || ST_REF=1
      ;;
    switch | checkout | update-ref | symbolic-ref | reset | worktree | stash | replace | notes) ST_REF=1 ;;
    merge | pull | commit | cherry-pick | am | revert | rebase)
      ST_HEAD=1
      # pull --set-upstream, or any abbreviation down to --set, records
      # branch.<b>.merge.
      if [ "$1" = pull ]; then
        for a in "${SW[@]:$2}"; do
          case $a in --set*) ST_CFG=1 ;; esac
        done
      fi
      ;;
    push) ST_PUSH=1 ;;
    fetch)
      ST_FETCH=1
      for a in "${SW[@]:$2}"; do
        case $a in
          --set*) ST_CFG=1 ;;
          -*) ;;
          *:*) ST_FETCHSPEC=1 ;;
        esac
      done
      ;;
  esac
}

# classify_git_act <sub> <sub-index> <dir> <dir_ok>
classify_git_act() {
  local sub=$1 k=$2 dir=$3 dir_ok=$4 a
  case $sub in
    merge | pull | rebase | commit | push) ;;
    *) return 0 ;;
  esac
  # A push reads its own help flag, since one git takes as an option's value
  # (--repo -h) leaves the push to run.
  if [ "$sub" != push ]; then
    for a in "${SW[@]:$((k + 1))}"; do
      case $a in
        --) break ;;
        --help | -h) return 0 ;;
      esac
    done
  fi
  case $sub in
    merge) classify_git_merge "$((k + 1))" "$dir" "$dir_ok" ;;
    pull) classify_git_pull "$((k + 1))" "$dir" "$dir_ok" ;;
    rebase) classify_git_rebase "$((k + 1))" "$dir" "$dir_ok" ;;
    commit) classify_git_commit "$((k + 1))" "$dir" "$dir_ok" ;;
    push) classify_git_push "$((k + 1))" "$dir" "$dir_ok" ;;
  esac
}

git_config_key_check() {
  local key
  key=$(lower "${1%%=*}")
  case $key in
    alias.* | include.* | includeif.* | help.*)
      deny_now 'this git command sets an alias, an include, or autocorrection on the command line, so the guard cannot tell which subcommand will run - refusing (fail closed). Run the subcommand by its own name.'
      return 1
      ;;
  esac
  return 0
}

# git_alias_check — an unknown subcommand may be a configured alias, or
# autocorrected into a reserved one.
git_alias_check() {
  local sub=$1 dir=$2 v ac first
  case $sub in
    *[!A-Za-z0-9_.-]* | -*) return 0 ;;
  esac
  [ -d "$dir" ] || dir=/
  v=$(gitq "$dir" config --get "alias.$sub") || v=''
  if [ -n "$v" ]; then
    case $v in
      '!'*)
        # A shell alias can reach any act, through another alias or text it
        # builds, so it is refused whatever it names.
        deny_now "the git alias $(sanitize_printable "$sub" 'used here') runs a shell command, which the guard does not read - refusing (fail closed). Run the commands directly."
        ;;
      *)
        first=${v#"${v%%[![:space:]]*}"}
        first=${first%%[[:space:]]*}
        case $first in
          [A-Za-z]*)
            case " $GIT_BUILTINS " in
              *" $first "*)
                case $(lower "$first") in
                  merge | pull | rebase | commit | push)
                    deny_now "the git alias $(sanitize_printable "$sub" 'used here') expands to git $(sanitize_printable "$first" 'a reserved subcommand'), which the guard reads only by its own name - refusing. Run git $(sanitize_printable "$first" 'that subcommand') directly."
                    ;;
                  reset | branch | worktree | update-ref | filter-branch | checkout | switch | symbolic-ref | \
                    fetch | stash | remote)
                    [ "$TIER" != tower ] \
                      || deny_now "the git alias $(sanitize_printable "$sub" 'used here') expands to git $(sanitize_printable "$first" 'a subcommand the tower floor covers'), which the guard reads only by its own name - refusing. Run git $(sanitize_printable "$first" 'that subcommand') directly."
                    ;;
                esac
                ;;
              *)
                deny_now "the git alias $(sanitize_printable "$sub" 'used here') expands to another alias or an unknown command, which the guard does not follow - refusing (fail closed). Run the git subcommand directly."
                ;;
            esac
            ;;
          *)
            deny_now "the git alias $(sanitize_printable "$sub" 'used here') starts with an option or a quote, which the guard does not read - refusing (fail closed). Run the git subcommand directly."
            ;;
        esac
        ;;
    esac
    return 0
  fi
  # An external git-<sub> on PATH runs as itself; only an unknown name can be
  # autocorrected into a reserved one.
  command -v "git-$sub" >/dev/null 2>&1 && return 0
  ac=$(gitq "$dir" config --get help.autocorrect) || ac=''
  case $(lower "$ac") in
    '' | 0 | false | never | show | no | off) ;;
    *)
      deny_now "git is configured to autocorrect an unknown subcommand ($(sanitize_printable "$sub" 'this one')), so the guard cannot tell what will run - refusing (fail closed). Spell the subcommand correctly."
      ;;
  esac
}

# parse_git_opts <start> <value-longs> <value-shorts> <optval-shorts> — walk
# the words from <start>, setting GP_POS[] (positionals with GP_POSL[]),
# GP_LONG (space-joined long option names seen, values dropped), GP_SHORT
# (short flag chars seen), and GP_LITLONG and GP_LITSHORT, the same from
# literal words only; GP_VALUNLIT is 1 when a separate value word is not
# literal, since the shell may split it into further options. Returns 1 with
# GP_ERR when a flag cannot be read.
parse_git_opts() {
  local k=$1 vlong=" $2 " vshort=$3 ovshort=$4 n=${#SW[@]} w lit name endopts=0 b c
  GP_POS=()
  GP_POSL=()
  GP_LONG=' '
  GP_SHORT=''
  GP_LITLONG=' '
  GP_LITSHORT=''
  GP_VALUNLIT=0
  GP_VALS=()
  GP_ERR=''
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    lit=${SWL[$k]}
    if [ "$endopts" = 1 ]; then
      GP_POS[${#GP_POS[@]}]=$w
      GP_POSL[${#GP_POSL[@]}]=${SWL[$k]}
      k=$((k + 1))
      continue
    fi
    case $w in
      --)
        endopts=1
        ;;
      --*=*)
        name=${w%%=*}
        GP_LONG="$GP_LONG${name#--} "
        [ "$lit" != 1 ] || GP_LITLONG="$GP_LITLONG${name#--} "
        ;;
      --*)
        name=${w#--}
        case $vlong in
          *" $name "*)
            k=$((k + 1))
            [ "$k" -lt "$n" ] || {
              GP_ERR="--$name has no value"
              return 1
            }
            [ "${SWL[$k]}" = 1 ] || GP_VALUNLIT=1
            GP_LONG="$GP_LONG$name "
            [ "$lit" != 1 ] || GP_LITLONG="$GP_LITLONG$name "
            ;;
          *" $name"*)
            GP_ERR="--$name abbreviates an option that takes a value"
            return 1
            ;;
          *)
            GP_LONG="$GP_LONG$name "
            [ "$lit" != 1 ] || GP_LITLONG="$GP_LITLONG$name "
            ;;
        esac
        ;;
      -)
        GP_POS[${#GP_POS[@]}]=$w
        GP_POSL[${#GP_POSL[@]}]=${SWL[$k]}
        ;;
      -*)
        b=${w#-}
        while [ -n "$b" ]; do
          c=${b:0:1}
          b=${b:1}
          GP_SHORT="$GP_SHORT$c"
          [ "$lit" != 1 ] || GP_LITSHORT="$GP_LITSHORT$c"
          case $vshort in
            *"$c"*)
              if [ -z "$b" ]; then
                k=$((k + 1))
                [ "$k" -lt "$n" ] || {
                  GP_ERR="-$c has no value"
                  return 1
                }
                [ "${SWL[$k]}" = 1 ] || GP_VALUNLIT=1
                GP_VALS[${#GP_VALS[@]}]="$c=${SW[$k]}"
              else
                GP_VALS[${#GP_VALS[@]}]="$c=$b"
              fi
              b=''
              ;;
            *)
              case $ovshort in
                *"$c"*) b='' ;;
              esac
              ;;
          esac
        done
        ;;
      *)
        GP_POS[${#GP_POS[@]}]=$w
        GP_POSL[${#GP_POSL[@]}]=${SWL[$k]}
        ;;
    esac
    k=$((k + 1))
  done
  return 0
}

# long_prefix_seen <full-name> <min-length> [<names>] — 0 when <names>
# (default GP_LONG) carries an option git would read as <full-name>: the name
# itself or a prefix of it at least <min-length> long (git takes any unique
# prefix of a long option).
long_prefix_seen() {
  local t name
  for t in ${3-$GP_LONG}; do
    name=${t%%=*}
    [ "${#name}" -ge "$2" ] || continue
    [ "$name" != "${1:0:${#name}}" ] || return 0
  done
  return 1
}

all_literal() {
  local l
  for l in ${GP_POSL[@]+"${GP_POSL[@]}"}; do
    [ "$l" = 1 ] || return 1
  done
  return 0
}

need_dir() { # <dir_ok> <what>
  [ "$1" = 1 ] \
    || {
      deny_now "$2 runs after a directory change, or with a git -C target, that the guard cannot follow, so it cannot read that repository - refusing (fail closed). Issue it on its own from inside the worktree, after a cd into it as a command of its own."
      return 1
    }
}

tower_refuses() { # <what> [<remedy>]
  if [ "$TIER" = tower ]; then
    deny_now "$1 is denied to the tower under every policy value; the tower never merges into a branch or rewrites history.${2:-}"
    return 0
  fi
  return 1
}

# tower_opts_literal <start> <what> — 0 when every word before `--` is
# literal; otherwise queues the refusal, since an expansion could spell the
# option the tower is refused.
tower_opts_literal() {
  local k=$1 n=${#SW[@]}
  while [ "$k" -lt "$n" ] && [ "${SW[$k]}" != -- ]; do
    [ "${SWL[$k]}" = 1 ] \
      || {
        deny_now "$2 carries an expansion the guard cannot read, which could spell an option the tower is refused - refusing (fail closed). Write its options literally, and put expanded names after --."
        return 1
      }
    k=$((k + 1))
  done
  return 0
}

# classify_tower_git <lower-case sub> <sub-index> <dir> <dir_ok> — the acts
# the tower deny list blocks that no other act covers: moving a branch, a
# checkout's HEAD, or a ref, rewriting history by hand, writing the stash,
# and the dangerous git worktree forms.
classify_tower_git() {
  local sub=$1 k=$(($2 + 1)) dir=$3 dir_ok=$4
  case $sub in
    update-ref | filter-branch | filter-repo)
      deny_now "git $sub moves refs or rewrites history by hand; it is denied to the tower under every policy value, since the tower never moves a branch."
      return 0
      ;;
    reset | checkout | switch)
      # Every form, a path restore included, so the guard never has to tell
      # the forms apart.
      deny_now "git $sub is denied to the tower in every form and every checkout, its own included, under every policy value: it can move a branch or a checkout's HEAD, and the tower never moves a branch. Leave the change to a dispatched session in its own worktree."
      ;;
    symbolic-ref)
      tower_opts_literal "$k" 'this git symbolic-ref' || return 0
      parse_git_opts "$k" '' 'm' '' \
        || {
          deny_now "this git symbolic-ref carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
          return 0
        }
      if long_prefix_seen delete 1 || [[ $GP_SHORT == *d* ]] || [ "${#GP_POS[@]}" -ge 2 ]; then
        deny_now 'a git symbolic-ref write (a second name, or -d) is denied to the tower under every policy value: it repoints HEAD or another symbolic ref, and the tower never moves a branch. Read it with one name.'
      fi
      ;;
    fetch) classify_tower_fetch "$k" ;;
    remote) classify_tower_remote "$k" ;;
    stash)
      if [ "$k" -lt "${#SW[@]}" ] && [ "${SWL[$k]}" = 1 ]; then
        case ${SW[$k]} in list | show) return 0 ;; esac
      fi
      deny_now 'this git stash form is denied to the tower under every policy value: the stash stack is shared by every worktree of the clone, so only git stash list and git stash show are the tower'"'"'s.'
      ;;
    branch)
      parse_git_opts "$k" 'set-upstream-to sort format points-at' 'u' '' \
        || {
          deny_now "this git branch carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
          return 0
        }
      # Deletion stays the tower's, and in delete mode a force only deletes an
      # unmerged branch, so a parsed delete flag settles the call: the parse
      # keeps an option's value from reading as one. An expansion could spell
      # --no-delete, which cancels delete mode, so the words must be literal
      # first, and a --no-delete sends the call on to the checks below.
      tower_opts_literal "$k" 'this git branch' || return 0
      if ! long_prefix_seen no-delete 4; then
        case $GP_SHORT in *[dD]*) return 0 ;; esac
        long_prefix_seen delete 1 && return 0
      fi
      # -M and -C are git's --move --force and --copy --force.
      if long_prefix_seen force 1 || [[ $GP_SHORT == *[fMC]* ]]; then
        deny_now 'a forced git branch (-f, --force, -M, -C) is denied to the tower under every policy value: it repoints an existing branch, and the tower never moves a branch.'
      elif long_prefix_seen move 1 || long_prefix_seen copy 1 || [[ $GP_SHORT == *[mc]* ]]; then
        deny_now 'a git branch rename or copy (-m, -c, --move, --copy) is denied to the tower under every policy value: it moves or repoints a branch, and the tower never moves a branch. Create a new branch instead.'
      fi
      ;;
    worktree) classify_tower_worktree "$k" "$dir" "$dir_ok" ;;
  esac
  return 0
}

# classify_tower_fetch <first-arg-index> — a fetch that writes a local branch:
# a refspec destination outside refs/ or under refs/heads/ (git reads a bare
# or heads/ destination as a local branch), a glob destination that can reach
# refs/heads/, or a refspec the guard cannot see:
# any expansion, since an unquoted one can split into a refspec. The first
# positional is the repository, which may be a URL holding a colon.
classify_tower_fetch() {
  local k=$1 j i r dst w
  j=$k
  while [ "$j" -lt "${#SW[@]}" ]; do
    [ "${SWL[$j]}" = 1 ] || {
      deny_now 'this git fetch carries an expansion the guard cannot read, which could spell a refspec writing a local branch - refusing (fail closed). Write the fetch literally.'
      return 0
    }
    j=$((j + 1))
  done
  for w in "${SW[@]:$k}"; do
    [ "$w" != -- ] || break
    case $w in
      --refmap= | --refma= | --refm=) ;;
      --refm*)
        deny_now 'a git fetch with --refmap is denied to the tower under every policy value: the map can write a local branch. Fetch into the remote-tracking refs instead.'
        return 0
        ;;
    esac
  done
  parse_git_opts "$k" 'depth deepen shallow-since shallow-exclude jobs upload-pack refmap server-option negotiation-tip filter' 'jo' '' \
    || {
      deny_now "this git fetch carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  if long_prefix_seen stdin 2; then
    deny_now 'a git fetch reading refspecs from --stdin is denied to the tower under every policy value: the guard cannot see whether one writes a local branch.'
    return 0
  fi
  # --multiple reads every positional as a remote, but a later --no-multiple
  # turns refspecs back on, so the words holding a colon are read either way.
  i=1
  while [ "$i" -lt "${#GP_POS[@]}" ]; do
    r=${GP_POS[$i]}
    i=$((i + 1))
    case $r in *:*) ;; *) continue ;; esac
    # A case-insensitive filesystem stores refs/HEADS/x as refs/heads/x.
    lc "${r#*:}"
    dst=$LC
    # A glob destination writes wherever its pattern reaches: only one whose
    # literal part fixes a namespace other than heads stays clear of them.
    case $dst in
      *'*'*)
        case ${dst%%'*'*} in
          refs/heads/*) ;;
          refs/?*/*) continue ;;
        esac
        deny_now "a git fetch whose glob destination ($(sanitize_printable "$dst" 'its destination')) can reach the local branches is denied to the tower under every policy value, since the tower never moves a branch. Fetch into a namespace the glob fixes, such as refs/remotes/<remote>/*."
        return 0
        ;;
      '') continue ;;
      refs/heads/*) ;;
      refs/*) continue ;;
    esac
    deny_now "a git fetch into a local branch ($(sanitize_printable "$dst" 'its destination')) is denied to the tower under every policy value: it moves that branch, and the tower never moves a branch. Fetch into the remote-tracking refs (git fetch <remote>) instead."
    return 0
  done
}

# classify_tower_remote <first-arg-index> — a git remote add that fetches
# into a fetch mirror, whose refspec maps the remote's refs/ onto the local
# refs/, its branches included. A bare --mirror sets up both directions. The
# subcommand must be literal and follow only git remote's own verbosity
# options, so the add is never missed.
classify_tower_remote() {
  local k=$1 n=${#SW[@]} w name mirror=0 mirror_opt=--mirror v1=--verbose v0=--no-verbose
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    case $w in
      -v | -vv*) [[ $w =~ ^-v+$ ]] || break ;;
      --*)
        { [ "${#w}" -ge 3 ] && [ "$w" = "${v1:0:${#w}}" ]; } \
          || { [ "${#w}" -ge 6 ] && [ "$w" = "${v0:0:${#w}}" ]; } || break
        ;;
      *) break ;;
    esac
    k=$((k + 1))
  done
  [ "$k" -lt "$n" ] || return 0
  case ${SW[$k]} in
    -*)
      deny_now "this git remote carries an option the guard does not read before its subcommand ($(sanitize_printable "${SW[$k]}" 'unprintable')) - refusing (fail closed). Put the subcommand first."
      return 0
      ;;
  esac
  [ "${SWL[$k]}" = 1 ] || {
    deny_now 'this git remote subcommand is an expansion the guard cannot read, and it could add a fetch mirror writing the local branches - refusing (fail closed). Write the subcommand literally.'
    return 0
  }
  [ "${SW[$k]}" = add ] || return 0
  k=$((k + 1))
  tower_opts_literal "$k" 'this git remote add' || return 0
  parse_git_opts "$k" 'track master' 'tm' '' \
    || {
      deny_now "this git remote add carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  for w in "${SW[@]:$k}"; do
    [ "$w" != -- ] || break
    name=${w%%=*}
    # --m is ambiguous with --master, so --mi is the shortest --mirror.
    [ "${#name}" -ge 4 ] || continue
    [ "$name" = "${mirror_opt:0:${#name}}" ] || continue
    case $w in
      *=push) ;;
      *) mirror=1 ;;
    esac
  done
  if [ "$mirror" = 1 ] && { long_prefix_seen fetch 1 || [[ $GP_SHORT == *f* ]]; }; then
    deny_now 'a git remote add that fetches into a fetch mirror (-f with --mirror or --mirror=fetch) is denied to the tower under every policy value: the mirror writes the local branches, and the tower never moves a branch. Add the remote without --mirror.'
  fi
}

# classify_tower_worktree <verb-index> <dir> <dir_ok>
classify_tower_worktree() {
  local k=$1 dir=$2 dir_ok=$3 verb v x r
  local -a names=() cands=()
  [ "$k" -lt "${#SW[@]}" ] || return 0
  tower_opts_literal "$k" 'this git worktree command' || return 0
  lc "${SW[$k]}"
  verb=$LC
  case $verb in
    add | remove | move) ;;
    *) return 0 ;;
  esac
  parse_git_opts "$((k + 1))" 'reason' 'bB' '' \
    || {
      deny_now "this git worktree $verb carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  if long_prefix_seen force 1 || [[ $GP_SHORT == *f* ]]; then
    deny_now "git worktree $verb --force is denied to the tower under every policy value: it overrides git's own checks on a worktree that may hold work or a checked-out branch."
    return 0
  fi
  [ "$verb" = add ] || return 0
  if long_prefix_seen detach 1 || [[ $GP_SHORT == *d* ]]; then
    deny_now 'a detached worktree add (--detach) is denied to the tower under every policy value: dispatch a worktree through the planwright dispatch script instead.'
    return 0
  fi
  for v in ${GP_VALS[@]+"${GP_VALS[@]}"}; do
    case $v in
      B=*)
        deny_now 'creating a worktree with -B is denied to the tower under every policy value: it force-resets the branch it names when that branch exists, and the tower never moves a branch. Create a new branch with -b instead.'
        return 0
        ;;
      b=*) names[${#names[@]}]=${v#?=} ;;
    esac
  done
  if [ "${#names[@]}" = 0 ]; then
    # A name taken from a positional after `--` may be an expansion.
    if [ -n "${GP_POS[1]:-}" ]; then
      [ "${GP_POSL[1]}" = 1 ] || {
        deny_now "this git worktree $verb names its branch through an expansion the guard cannot read, which could name a protected branch - refusing (fail closed). Name the branch literally."
        return 0
      }
      names[0]=${GP_POS[1]}
    elif [ -n "${GP_POS[0]:-}" ]; then
      [ "${GP_POSL[0]}" = 1 ] || {
        deny_now "this git worktree $verb takes its branch from a path the guard cannot read (an expansion), which could name a protected branch - refusing (fail closed). Name the path or the branch literally."
        return 0
      }
      # With no branch and no commit-ish, git checks out (or creates) the
      # branch named after the path's last component.
      x=${GP_POS[0]%/}
      names[0]=${x##*/}
    fi
  fi
  for x in ${names[@]+"${names[@]}"}; do
    case $x in
      refs/heads/*) x=${x#refs/heads/} ;;
      heads/*) x=${x#heads/} ;;
      refs/remotes/*/* | remotes/*/*)
        x=${x#refs/}
        x=${x#remotes/}
        x=${x#*/}
        ;;
      */*)
        r=${x%%/*}
        case $r in
          *[!A-Za-z0-9._-]* | -* | .*) ;;
          *)
            [ "$dir_ok" != 1 ] || [ -z "$(gitq "$dir" config --get "remote.$r.url")" ] \
              || ! valid_branch "${x#*/}" || cands[${#cands[@]}]=${x#*/}
            ;;
        esac
        ;;
    esac
    ! valid_branch "$x" || cands[${#cands[@]}]=$x
  done
  [ "${#cands[@]}" = 0 ] || queue_protected "$dir" "$dir_ok" "this git worktree $verb" "${cands[@]}"
}

# Appended to a fast-forward-only merge or pull's tier or branch refusal; the
# refusal itself stands.
FF_REMEDY=" To bring a clean primary checkout's default branch up to its origin, run planwright's scripts/main-currency.sh ff-primary --checkout <primary checkout> instead: it fast-forwards only, refuses a dirty tree or any other branch, and records the act."

# ff_only_seen — 0 when the parsed long options leave git in --ff-only mode:
# --ff, --no-ff and --ff-only override each other, the last one winning, and
# git takes any unique prefix (--ff- is --ff-only, --no-f is --no-ff).
ff_only_seen() {
  local t name only=0 ffo=ff-only nff=no-ff
  for t in $GP_LONG; do
    name=${t%%=*}
    if [ "$name" = ff ]; then
      only=0
    elif [ "${#name}" -ge 3 ] && [ "$name" = "${ffo:0:${#name}}" ]; then
      only=1
    elif [ "${#name}" -ge 4 ] && [ "$name" = "${nff:0:${#name}}" ]; then
      only=0
    fi
  done
  [ "$only" = 1 ]
}

MERGE_VLONG='message file strategy strategy-option into-name cleanup'
# The options a spec branch's base merge may carry, by full name: each changes
# only the message, the output, signing, hooks, or whether git fast-forwards,
# never which tree or parents the merge commit gets.
MERGE_PLAIN_LONG=' message file no-edit edit quiet verbose stat no-stat summary no-summary log no-log signoff no-signoff gpg-sign no-gpg-sign ff no-ff ff-only commit verify no-verify progress no-progress cleanup into-name rerere-autoupdate no-rerere-autoupdate '
MERGE_PLAIN_SHORT='mFqvneS'

# merge_plain_seen — 0 when every option parse_git_opts read, and every value
# word it consumed, is literal, and each option is in the plain set above; an
# abbreviation counts as outside it.
merge_plain_seen() {
  local t c s
  [ "$GP_VALUNLIT" = 0 ] && [ "$GP_LONG" = "$GP_LITLONG" ] && [ "$GP_SHORT" = "$GP_LITSHORT" ] || return 1
  for t in $GP_LONG; do
    case $MERGE_PLAIN_LONG in *" $t "*) ;; *) return 1 ;; esac
  done
  s=$GP_SHORT
  while [ -n "$s" ]; do
    c=${s:0:1}
    s=${s:1}
    case $MERGE_PLAIN_SHORT in *"$c"*) ;; *) return 1 ;; esac
  done
  return 0
}

classify_git_merge() {
  local k=$1 dir=$2 dir_ok=$3 ff=0 remedy='' plain=0
  parse_git_opts "$k" "$MERGE_VLONG" 'mFsX' 'S' \
    || {
      tower_refuses 'git merge' || deny_now "this git merge carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  if long_prefix_seen abort 2 || long_prefix_seen continue 3 || long_prefix_seen quit 2; then
    return 0
  fi
  if ff_only_seen; then
    ff=1
    remedy=$FF_REMEDY
  fi
  tower_refuses 'git merge' "$remedy" && return 0
  act_gate 'this git merge' merge || return 0
  need_dir "$dir_ok" 'this git merge' || return 0
  all_literal || {
    deny_now 'this git merge names its source through an expansion the guard cannot read - refusing (fail closed). Name the PR base literally (origin/main).'
    return 0
  }
  ! merge_plain_seen || plain=1
  # bare: the command is this one merge, of one source, with no option but
  # --no-edit (the one form a sign-off spec branch takes, eval_merge).
  local bare=0
  if [ "${#SEG_S[@]}" = 1 ] && [ "${#GP_POS[@]}" = 1 ] && [ -z "$GP_SHORT" ] && [ "$GP_LONG" = "$GP_LITLONG" ]; then
    case $GP_LONG in ' ' | ' no-edit ') bare=1 ;; esac
  fi
  PENDING[${#PENDING[@]}]="merge$TAB$dir$TAB$ff$TAB$plain$TAB$bare$TAB${GP_POS[*]-}"
}

PULL_VLONG='strategy strategy-option depth deepen shallow-since shallow-exclude upload-pack server-option negotiation-tip jobs refmap cleanup'
classify_git_pull() {
  local k=$1 dir=$2 dir_ok=$3 mode='' ff=0 remedy=''
  parse_git_opts "$k" "$PULL_VLONG" 'sXoj' 'S' \
    || {
      tower_refuses 'git pull' || deny_now "this git pull carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  if ff_only_seen; then
    ff=1
    remedy=$FF_REMEDY
  fi
  tower_refuses 'git pull' "$remedy" && return 0
  act_gate 'this git pull' merge || return 0
  need_dir "$dir_ok" 'this git pull' || return 0
  all_literal || {
    deny_now 'this git pull names its source through an expansion the guard cannot read - refusing (fail closed). Name the PR base literally (git pull origin main).'
    return 0
  }
  # The rebase mode, in argument order with the last flag winning, as git
  # reads it; a prefix git would expand counts (--reb is --rebase).
  local w name rb=rebase nrb=no-rebase b c
  while [ "$k" -lt "${#SW[@]}" ]; do
    w=${SW[$k]}
    case $w in
      --) break ;;
      --*)
        name=${w#--}
        name=${name%%=*}
        if [ "${#name}" -ge 3 ] && [ "$name" = "${rb:0:${#name}}" ]; then
          case $w in
            *=*)
              case $(lower "${w#*=}") in
                false | no | off | 0) mode=merge ;;
                *) mode=rebase ;;
              esac
              ;;
            *) mode=rebase ;;
          esac
        elif [ "${#name}" -ge 5 ] && [ "$name" = "${nrb:0:${#name}}" ]; then
          mode=merge
        fi
        ;;
      -?*)
        b=${w#-}
        while [ -n "$b" ]; do
          c=${b:0:1}
          b=${b:1}
          case $c in
            r) mode=rebase ;;
            s | X | o | j | S) b='' ;;
          esac
        done
        ;;
    esac
    k=$((k + 1))
  done
  PENDING[${#PENDING[@]}]="pull$TAB$dir$TAB$mode$TAB$ff$TAB${GP_POS[*]-}"
}

REBASE_VLONG='onto strategy strategy-option exec whitespace empty'
classify_git_rebase() {
  local k=$1 dir=$2 dir_ok=$3
  parse_git_opts "$k" "$REBASE_VLONG" 'sXxC' 'S' \
    || {
      tower_refuses 'git rebase' || deny_now "this git rebase carries an option the guard cannot read ($GP_ERR) - refusing (fail closed). Spell its options in full."
      return 0
    }
  if long_prefix_seen continue 3 || long_prefix_seen abort 2 || long_prefix_seen skip 2 \
    || long_prefix_seen quit 2 || long_prefix_seen edit-todo 2 || long_prefix_seen show-current-patch 2; then
    return 0
  fi
  tower_refuses 'git rebase' && return 0
  # An exec line runs a shell command below this hook, unclassified.
  case $GP_SHORT in
    *x*)
      deny_now 'this git rebase runs a command through -x/--exec, which the guard cannot classify - refusing. Run the rebase without exec and the command on its own.'
      return 0
      ;;
  esac
  if long_prefix_seen exec 2; then
    deny_now 'this git rebase runs a command through -x/--exec, which the guard cannot classify - refusing. Run the rebase without exec and the command on its own.'
    return 0
  fi
  act_gate 'this git rebase' rewrite || return 0
  need_dir "$dir_ok" 'this git rebase' || return 0
  all_literal || {
    deny_now 'this git rebase names a revision through an expansion the guard cannot read - refusing (fail closed). Write it literally.'
    return 0
  }
  local root=0 ur=0 onto=0 t uref=update-refs nuref=no-update-refs
  long_prefix_seen root 2 && root=1
  long_prefix_seen onto 2 && onto=1
  # git takes the last of --update-refs and --no-update-refs.
  for t in $GP_LONG; do
    if [ "${#t}" -ge 2 ] && [ "$t" = "${uref:0:${#t}}" ]; then
      ur=1
    elif [ "${#t}" -ge 5 ] && [ "$t" = "${nuref:0:${#t}}" ]; then
      ur=-1
    fi
  done
  PENDING[${#PENDING[@]}]="rebase$TAB$dir$TAB$root$TAB$ur$TAB$onto$TAB${GP_POS[*]-}"
}

COMMIT_VLONG=' message file reuse-message reedit-message author date template cleanup trailer pathspec-from-file '
classify_git_commit() {
  local k=$1 dir=$2 dir_ok=$3 n=${#SW[@]} w name v amend=0 targets='' endopts=0 bad='' unread=0
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    if [ "$endopts" = 1 ]; then
      k=$((k + 1))
      continue
    fi
    case $w in
      --) endopts=1 ;;
      --*)
        name=${w#--}
        v=''
        local hv=0
        case $name in
          *=*)
            v=${name#*=}
            name=${name%%=*}
            hv=1
            ;;
        esac
        # An expansion in the option name could spell --amend, --squash, or --fixup.
        case $name in *[!a-z0-9-]*) [ "${SWL[$k]}" = 1 ] || unread=1 ;; esac
        # git reads any unique prefix of a long option: --am is --amend.
        local am=amend sq=squash fx=fixup
        if [ "${#name}" -ge 2 ] && [ "$name" = "${am:0:${#name}}" ]; then
          amend=1
        elif { [ "${#name}" -ge 2 ] && [ "$name" = "${sq:0:${#name}}" ]; } \
          || { [ "${#name}" -ge 3 ] && [ "$name" = "${fx:0:${#name}}" ]; }; then
          if [ "$hv" = 0 ]; then
            k=$((k + 1))
            [ "$k" -lt "$n" ] || {
              bad="--$name has no value"
              break
            }
            v=${SW[$k]}
            [ "${SWL[$k]}" = 1 ] || bad='its target is not literal'
          else
            [ "${SWL[$k]}" = 1 ] || bad='its target is not literal'
          fi
          case $v in amend:* | reword:*) v=${v#*:} ;; esac
          targets="$targets $v"
        else
          case $COMMIT_VLONG in
            *" $name "*)
              [ "$hv" = 1 ] || k=$((k + 1))
              ;;
            *" $name"*)
              [ "$hv" = 1 ] || bad="--$name abbreviates an option that takes a value"
              ;;
          esac
        fi
        ;;
      -?*)
        local b=${w#-} c
        while [ -n "$b" ]; do
          c=${b:0:1}
          b=${b:1}
          case $c in
            m | F | C | c | t)
              [ -n "$b" ] || k=$((k + 1))
              b=''
              ;;
            S | u) b='' ;;
            [!a-zA-Z0-9]) [ "${SWL[$k]}" = 1 ] || unread=1 ;;
          esac
        done
        ;;
      *) [ "${SWL[$k]}" = 1 ] || unread=1 ;;
    esac
    k=$((k + 1))
  done
  if [ "$unread" = 1 ]; then
    deny_now 'this git commit carries an expansion before -- that could spell --amend, --squash, or --fixup - refusing (fail closed). Write its options literally and put expanded paths after --.'
    return 0
  fi
  [ "$amend" = 1 ] || [ -n "$targets" ] || return 0
  tower_refuses 'amending, squashing, or fixing up a commit' && return 0
  if [ -n "$bad" ]; then
    deny_now "this git commit rewrites history and $bad - refusing (fail closed). Spell its options in full with literal values."
    return 0
  fi
  act_gate 'this history rewrite' rewrite || return 0
  need_dir "$dir_ok" 'this history rewrite' || return 0
  local t
  case "$amend:$targets" in
    0:*[![:space:]]*) ;;
    0:*)
      deny_now 'this git commit names an empty squash or fixup target - refusing (fail closed). Name the commit.'
      return 0
      ;;
  esac
  for t in $targets; do
    valid_rev "$t" \
      || {
        deny_now "this git commit names a target the guard will not read ($(sanitize_printable "$t" 'unprintable')) - refusing (fail closed)."
        return 0
      }
  done
  [ "$amend" = 0 ] || targets="HEAD $targets"
  PENDING[${#PENDING[@]}]="commit$TAB$dir$TAB$targets"
}

classify_git_push() {
  local k=$1 dir=$2 dir_ok=$3 n=${#SW[@]} w name endopts=0 b c force=0 bulk=0 del=0 repo_opt=0
  local is_repo repo_val='' j help=0
  local -a pos=()
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    if [ "$endopts" = 1 ]; then
      pos[${#pos[@]}]=$w
      k=$((k + 1))
      continue
    fi
    case $w in
      # git takes every word after -- or --end-of-options as a positional
      # (the remote, then refspecs).
      -- | --end-of-options) endopts=1 ;;
      -h | --help) help=1 ;;
      --no-*) ;;
      --*)
        name=${w#--}
        name=${name%%=*}
        local x
        for x in force force-with-lease force-if-includes; do
          case $x in "$name"*) force=1 ;; esac
        done
        for x in mirror all branches prune; do
          case $x in "$name"*) bulk=1 ;; esac
        done
        x=delete
        case $x in "$name"*) del=1 ;; esac
        # --repo, or any abbreviation git takes for it, names the remote.
        is_repo=0
        x=repo
        case $x in "$name"*) [ "${#name}" -lt 3 ] || is_repo=1 ;; esac
        case $w in
          *=*)
            if [ "$is_repo" = 1 ]; then
              repo_opt=1
              repo_val=${w#*=}
            fi
            ;;
          *)
            if [ "$is_repo" = 1 ]; then
              repo_opt=1
              k=$((k + 1))
              repo_val=${SW[$k]:-}
            else
              # An abbreviated value option takes the next word as its value
              # too, so it is never read as the remote.
              for x in push-option receive-pack exec recurse-submodules; do
                case $x in
                  "$name"*)
                    k=$((k + 1))
                    break
                    ;;
                esac
              done
            fi
            ;;
        esac
        ;;
      -)
        pos[${#pos[@]}]=$w
        ;;
      -*)
        b=${w#-}
        while [ -n "$b" ]; do
          c=${b:0:1}
          b=${b:1}
          case $c in
            f) force=1 ;;
            d) del=1 ;;
            o)
              [ -n "$b" ] || k=$((k + 1))
              b=''
              ;;
          esac
        done
        ;;
      *)
        pos[${#pos[@]}]=$w
        ;;
    esac
    k=$((k + 1))
  done
  # Every word counts, not only the remote and refspecs: the shell expands
  # --{delete,verbose} into options read above as none, and -{,v}o into
  # -o -vo, so the value the guard skipped is spent as a refspec. An
  # expansion could likewise turn a -h into an option's value, so this check
  # comes before the help flag is honoured.
  j=$1
  while [ "$j" -lt "$n" ]; do
    [ "${SWL[$j]}" = 1 ] \
      || {
        deny_now 'this git push spells a word through an expansion or pattern the guard cannot read, which could be an option or a target it refuses - refusing (fail closed). Write its options and branch literally (git push origin <branch>), or push HEAD.'
        return 0
      }
    j=$((j + 1))
  done
  # A -h or --help git reads as an option prints usage and pushes nothing.
  [ "$help" = 0 ] || return 0
  if [ "$force" = 1 ]; then
    deny_now 'this git push forces, and a raw force-push is refused at every tier. Push new commits instead; a worker whose launch record allows a draft-branch rewrite publishes it through scripts/worker-branch-sync.sh push, and any other force-push is the tower'"'"'s, on the operator'"'"'s explicit request.'
    return 0
  fi
  if [ "$bulk" = 1 ]; then
    deny_now 'this git push sends every branch (--all, --branches, --mirror) or prunes remote branches, which reaches main - refusing. Push your own branch by name.'
    return 0
  fi
  if [ "$repo_opt" = 1 ] && [ "${#pos[@]}" -gt 0 ]; then
    deny_now 'this git push combines --repo with positional arguments, which the guard does not read - refusing (fail closed). Name the remote as the first argument.'
    return 0
  fi
  # With no positional argument, the remote is the one --repo names, so it is
  # read as the remote a bare push goes to.
  if [ "$repo_opt" = 1 ]; then
    if [ -z "$repo_val" ]; then
      deny_now 'this git push gives --repo but names no remote with it - refusing (fail closed). Name the remote as the first argument.'
      return 0
    fi
    pos[0]=$repo_val
  fi
  local refs=() r i=1
  while [ "$i" -lt "${#pos[@]}" ]; do
    r=${pos[$i]}
    case $r in
      +*)
        deny_now 'this git push carries a +refspec, which forces - refusing. Push new commits instead.'
        return 0
        ;;
      *'*'*)
        deny_now 'this git push carries a wildcard refspec, which can reach main - refusing. Push your own branch by name.'
        return 0
        ;;
      :)
        deny_now 'this git push carries the matching refspec (:), which pushes every branch the remote shares, main included - refusing. Push your own branch by name.'
        return 0
        ;;
    esac
    refs[${#refs[@]}]=$r
    i=$((i + 1))
  done
  # Deleting a unit branch, or a spec's amendment or spec-rework branch, on the
  # remote and pushing it again would publish a rewrite with no lease: refused
  # to the worker tier whatever the branch's state, and the spec branches to
  # the tower too, which rewrites no spec branch.
  if [ "$TIER" != mission-control ]; then
    local t
    for r in ${refs[@]+"${refs[@]}"}; do
      t=''
      if [ "$del" = 1 ]; then
        t=$r
      else
        # An all-zero source is the null object id, which deletes too.
        case $r in
          :?*) t=${r#:} ;;
          0*:?*) case ${r%%:*} in *[!0]*) ;; *) t=${r#*:} ;; esac ;;
        esac
      fi
      t=${t#refs/heads/}
      t=${t#heads/}
      if [ -n "$t" ] && { { [ "$TIER" = worker ] && is_unit_branch "$t"; } || is_spec_family "$t"; }; then
        deny_now "$(remote_delete_deny "this git push" "$t")"
        return 0
      fi
    done
  fi
  act_gate 'this git push' push || return 0
  need_dir "$dir_ok" 'this git push' || return 0
  # The record is tab-separated, so a tab or newline in a field would split it.
  case "$dir ${pos[*]-}" in
    *"$TAB"* | *"$NL"*)
      deny_now 'this git push carries a tab or newline in its directory, remote or refspec, which the guard does not read - refusing (fail closed). Name them as plain words.'
      return 0
      ;;
  esac
  local alone=0
  [ "${#SEG_S[@]}" != 1 ] || alone=1
  PENDING[${#PENDING[@]}]="push$TAB$dir$TAB$del$TAB$alone$TAB${pos[0]:-}$TAB${refs[*]-}"
}

# --------------------------------------------------------------------------
# Evaluation of the queued acts (phase B: the reads).

eval_pending() {
  local p kind rest dir
  for p in ${PENDING[@]+"${PENDING[@]}"}; do
    kind=${p%%"$TAB"*}
    rest=${p#*"$TAB"}
    case $kind in
      flip) eval_flip "$rest" ;;
      protected)
        dir=${rest%%"$TAB"*}
        rest=${rest#*"$TAB"}
        local what=${rest%%"$TAB"*}
        # shellcheck disable=SC2086 # the branch list, split on purpose
        check_unprotected "$dir" "$what" ${rest#*"$TAB"}
        ;;
      merge) eval_merge "$rest" ;;
      merge-helper) eval_merge_helper "$rest" ;;
      pull) eval_pull "$rest" ;;
      rebase) eval_rebase "$rest" ;;
      commit) eval_commit "$rest" ;;
      push) eval_push "$rest" ;;
    esac
  done
  # Asked only once nothing else in the command was refused.
  [ "$MC_FLIP_ASK" = 0 ] || emit_ask "$MC_FLIP_ASK_REASON"
}

MC_FLIP_ASK=0
MC_FLIP_ASK_REASON='ready_flip_policy is human in this repository, so mission control flips this pull request only on your request: a yes to this prompt is your request to mark it ready. To settle it for good, set ready_flip_policy in the repository'"'"'s planwright config (planwright.yml in its project settings directory): unit-owner lets mission control flip its pull requests, and human with a Bash(gh pr ready:*) deny rule in the repository'"'"'s project settings file (settings.json in that directory) keeps mission control hands-off.'

eval_flip() {
  local dir=$1
  [ "$dir" != "$MCP_DIR_SENTINEL" ] || dir=$PAYLOAD_CWD
  case $dir in
    "$REPO_SENTINEL"*)
      resolve_program_repo "${dir#"$REPO_SENTINEL"}"
      dir=$REPO_DIR
      ;;
  esac
  read_knob ready_flip_policy "$dir" human unit-owner
  case $KNOB_VAL in
    unit-owner) return 0 ;;
    *)
      # Mission control acts for the operator, who answers the prompt.
      if [ "$TIER" = mission-control ]; then
        MC_FLIP_ASK=1
        return 0
      fi
      emit_deny 'ready_flip_policy is human, so only a person marks a task pull request ready; leave it a draft and name it in your handoff.'
      ;;
  esac
}

eval_merge_helper() {
  read_knob merge_policy "$1" human on-approval policy-class
  [ "$KNOB_VAL" = policy-class ] \
    || emit_deny "merge_policy is $KNOB_VAL, so no agent session runs the merge helper: the operator's approval act merges this PR. Leave it for the operator and name it in your handoff."
}

base_merge_allowed() { # <dir> <what> [<remedy for a branch refusal>]
  read_knob worker_base_merge "$1" allow deny
  [ "$KNOB_VAL" = allow ] \
    || emit_deny "worker_base_merge is deny, so $2 is refused; the operator syncs this branch with its base."
  need_timeout
  on_unit_branch "$1" "$2" base-sync "${3:-}"
  base_of "$1"
}

# record_usable <worktree top> — 0 when the worker's session record
# (PLANWRIGHT_WORKER_SESSION_RECORD, written by the launcher outside the
# worktree) is one the guard reads at all: this user's own regular file, no
# symlink, at most 4096 bytes, outside the worktree lexically and physically
# (as macOS's /var -> /private/var makes them differ).
record_usable() {
  local p=${PLANWRIGHT_WORKER_SESSION_RECORD:-} size top=$1 pdir ptop
  [ "$TIER" = worker ] || return 1
  case $p in /?*) ;; *) return 1 ;; esac
  [ -f "$p" ] && [ ! -L "$p" ] && [ -r "$p" ] && [ -O "$p" ] || return 1
  case $p in "$top"/*) return 1 ;; esac
  pdir=$(cd -P -- "${p%/*}/" 2>/dev/null && pwd) || return 1
  ptop=$(cd -P -- "$top" 2>/dev/null && pwd) || return 1
  case "${pdir%/}/" in "${ptop%/}"/*) return 1 ;; esac
  size=$(wc -c <"$p" 2>/dev/null) || return 1
  [ "${size// /}" -le 4096 ] 2>/dev/null
}

# record_field <key> — set RF to the value of the record's one <key>= line;
# 1, RF empty, when there is none or more than one.
record_field() {
  local line n=0
  RF=''
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      "$1="*)
        n=$((n + 1))
        RF=${line#"$1="}
        ;;
    esac
  done <"$PLANWRIGHT_WORKER_SESSION_RECORD"
  [ "$n" = 1 ] || {
    RF=''
    return 1
  }
}

# record_spec_branch <worktree top> — set SPEC_BRANCH to the spec PR branch the
# launch named, or empty. The only carrier is spec_branch= in the session
# record, never the command text. A record record_usable refuses, a field
# given twice, or a value outside planwright/<spec>/<name> (a task or flight
# branch, or a protected one) names nothing.
SPEC_BRANCH=''
record_spec_branch() {
  local v
  local re='^planwright/[a-z0-9][a-z0-9-]*/[a-z0-9][a-z0-9.-]*$'
  SPEC_BRANCH=''
  record_usable "${1:-$UNIT_TOP}" || return 0
  record_field spec_branch || return 0
  v=$RF
  [[ $v =~ $re ]] || return 0
  valid_branch "$v" || return 0
  is_unit_branch "$v" && return 0
  SPEC_BRANCH=$v
}

# is_spec_branch_ref <dir> <name> — 0 when the merge source is the launch's
# spec PR branch as the base remote's remote-tracking ref, by name and by what
# git resolves the name to (a local branch or tag of that name at another
# commit fails closed, as for the own remote branch).
is_spec_branch_ref() {
  spec_remote_ref "$1" "$2" "$SPEC_BRANCH" || return 1
  check_unprotected "$1" 'this git merge of the launch-named spec branch' "$SPEC_BRANCH"
}

# spec_remote_ref <dir> <name> <branch> — 0 when <name> spells <branch>'s
# remote-tracking ref on the base remote and resolves to that ref's commit.
spec_remote_ref() {
  local d=$1 r=$2 b=$3 want oid
  [ -n "$b" ] || return 1
  spec_ref_named "$r" "$b" || return 1
  want=$(gitq "$d" rev-parse --verify --quiet "refs/remotes/$BASE_REMOTE/$b^{commit}") || return 1
  oid=$(gitq "$d" rev-parse --verify --quiet --end-of-options "$r^{commit}") || return 1
  [ -n "$want" ] && [ "$oid" = "$want" ]
}

spec_ref_named() { # <name> <branch>
  [ -n "$2" ] || return 1
  case $1 in
    "$BASE_REMOTE/$2" | "refs/remotes/$BASE_REMOTE/$2" | "remotes/$BASE_REMOTE/$2") return 0 ;;
  esac
  return 1
}

# spec_route — the sync route of the spec branch spec_branch_checkout found,
# for a refusal's text.
spec_route() {
  printf '%s' "Reach its PR head with git merge --ff-only $(sanitize_printable "$BASE_REMOTE/$SBC_BRANCH" 'origin/<spec branch>'), then sync it with git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main')"
}

# kickoff_scope_names <branch> <dir> [<act, for a refusal>] — 0 when the
# session's launch scope is the kickoff of the spec whose spec PR branch
# <branch> is: kickoff-<spec> names planwright/<spec>/spec, planwright/<spec>/spec-rework and
# planwright/<spec>/amendment-<n>; an amendment kickoff's scope
# (kickoff_amendment_scope) names planwright/<spec>/amendment-<n> alone, and
# denies when another spec's kickoff could share that scope. 1 otherwise.
# KSN_NAME: the branch's last component, set when 0.
# scripts/worker-session-record.sh records a PR base for the same branch
# shapes; the two change together.
KSN_NAME=''
kickoff_scope_names() {
  local b=$1 rest spec name
  KSN_NAME=''
  case $b in planwright/?*/?*) ;; *) return 1 ;; esac
  rest=${b#planwright/}
  spec=${rest%%/*}
  name=${rest#*/}
  case $spec in [!a-z0-9]* | *[!a-z0-9-]*) return 1 ;; esac
  case $name in */*) return 1 ;; esac
  [ "${#spec}" -le 64 ] && [ "$spec" != flight ] || return 1
  if [ "${PLANWRIGHT_WORKER_SCOPE:-}" = "kickoff-$spec" ]; then
    case $name in
      spec | spec-rework) ;;
      amendment-[0-9]*)
        case ${name#amendment-} in *[!0-9]*) return 1 ;; esac
        ;;
      *) return 1 ;;
    esac
  else
    kickoff_amendment_scope "$spec"
    [ -n "$KAS_N" ] && [ "$name" = "amendment-$KAS_N" ] || return 1
    kickoff_scope_unshared "$spec" "$2" \
      || emit_deny "the launch scope $(sanitize_printable "${PLANWRIGHT_WORKER_SCOPE:0:128}" 'unprintable') reads as amendment $KAS_N's kickoff for $spec, but $KSS_WHY - refusing ${3:-this git merge} (fail closed). $KSS_FIX"
  fi
  KSN_NAME=$name
}

# spec_branch_checkout <dir> [<act, for a refusal>] — 0 when the session's
# project directory is a linked worktree with a spec branch its launch names
# checked out (the session record's spec_branch, or its kickoff scope's,
# kickoff_scope_names) and <dir> is that same checkout; sets SBC_BRANCH,
# SBC_SIGNOFF and SBC_RECORD (below). Any other state, a unit branch
# included, is 1 and leaves the ordinary rules to decide. A kickoff's own
# planwright/<spec>/spec is in the protected floor, which governs pushes; its
# kickoff's sign-off push reaches it through the kickoff push helper, which
# reads no protected set for it, so the local merge there skips the whole set
# read (protected_branches additions included), and every other branch reads
# it.
#
# SBC_SIGNOFF is 1 when the branch is a sign-off branch (planwright/<spec>/spec)
# named by the launch record rather than a kickoff scope. Its protected-set
# read exempts the floor's own entry alone (signoff_added_protection): the push
# from it is decided by signoff_push_check, and eval_merge admits it the one
# bare base merge.
#
# SBC_RECORD is 1 when the launch record, not a kickoff scope, names the
# branch, whatever its kind; signoff_push_check admits a push only then.
SBC_BRANCH=''
SBC_SIGNOFF=0
SBC_RECORD=0

# signoff_seg_match <pattern> <branch> — protected-branch.sh's matching, both
# names case-folded: segment by segment, `*` within one segment, the same
# number of segments.
signoff_seg_match() {
  local p=$1 n=$2 ph nh pm nm
  while :; do
    case $p in
      */*)
        ph=${p%%/*}
        p=${p#*/}
        pm=1
        ;;
      *)
        ph=$p
        pm=0
        ;;
    esac
    case $n in
      */*)
        nh=${n%%/*}
        n=${n#*/}
        nm=1
        ;;
      *)
        nh=$n
        nm=0
        ;;
    esac
    # shellcheck disable=SC2254 # the pattern is the protected-set entry
    case $nh in
      $ph) ;;
      *) return 1 ;;
    esac
    [ "$pm" = "$nm" ] || return 1
    [ "$pm" = 1 ] || return 0
  done
}

# signoff_added_protection <dir> <what> <branch> — the protected-set read for
# a sign-off branch the launch record names: deny when any entry but the
# floor's own planwright/*/spec matches it, so an operator's protected_branches
# addition still protects the branch from this route.
signoff_added_protection() {
  local dir=$1 what=$2 set rc=0 entry floor=1 lb
  need_timeout
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/resolve-policy-knob.sh" ] \
    || emit_deny "the policy resolver is missing beside this guard - refusing $what (fail closed). Reinstall planwright."
  policy_root "$dir"
  set=$(cd -- "$POLICY_ROOT" 2>/dev/null && PLANWRIGHT_REPO_ROOT=$POLICY_ROOT "$TB" -k 2 "$KNOB_B" /bin/sh "$GUARD_DIR/resolve-policy-knob.sh" protected_branches 2>/dev/null </dev/null) || rc=$?
  case $rc in
    0) ;;
    124 | 143) emit_deny "reading the protected set did not finish within ${KNOB_B}s - refusing $what (fail closed). This is a timeout, not a policy decision: retry." ;;
    *) emit_deny "the protected set could not be read (exit $rc), so $what is refused (fail closed). Repair protected_branches, then retry." ;;
  esac
  lc "$3"
  lb=$LC
  for entry in $set; do
    lc "$entry"
    entry=${LC#refs/heads/}
    if [ "$floor" = 1 ] && [ "$entry" = 'planwright/*/spec' ]; then
      floor=0
      continue
    fi
    ! signoff_seg_match "$entry" "$lb" \
      || emit_deny "$what targets $(sanitize_printable "$3" 'a sign-off branch'), which the protected_branches entry $(sanitize_printable "$entry" 'unprintable') protects beyond the floor, so the sign-off sync route does not reach it - refusing. The operator syncs this branch."
  done
}

# is_signoff_branch <branch> — 0 for a spec's sign-off branch, given a name
# already in the planwright/<spec>/<name> shape (record_spec_branch, or the
# checkout spec_branch_checkout matched against it).
is_signoff_branch() {
  [ "${1##*/}" = spec ]
}

# is_merge_route_branch <branch> — 0 for an amendment branch
# (planwright/<spec>/amendment-<n>) or a spec-rework branch
# (planwright/<spec>/spec-rework), given a name in the same shape: the spec PR
# branches whose recorded worker pushes merges of main (signoff_push_check).
# Every other spelling the spec PR branch rule catches stays refused.
is_merge_route_branch() {
  case $1 in planwright/flight/*) return 1 ;; esac
  case ${1##*/} in
    spec-rework) return 0 ;;
    amendment-[0-9]*)
      case ${1##*/amendment-} in *[!0-9]*) return 1 ;; esac
      return 0
      ;;
  esac
  return 1
}

spec_branch_checkout() {
  local d=$1 what=${2:-this git merge} pdir=${CLAUDE_PROJECT_DIR:-} b top gd kick=0
  SBC_BRANCH=''
  SBC_SIGNOFF=0
  SBC_RECORD=0
  [ "$TIER" = worker ] && [ -n "$pdir" ] && [ -d "$pdir" ] || return 1
  b=$(current_branch "$pdir")
  [ -n "$b" ] && ! is_unit_branch "$b" || return 1
  checkout_of "$pdir" && [ "$CO_LINKED" = 1 ] || return 1
  top=$CO_TOP gd=$CO_GD
  record_spec_branch "$top"
  if [ -z "$SPEC_BRANCH" ] || [ "$b" != "$SPEC_BRANCH" ]; then
    kickoff_scope_names "$b" "$pdir" "$what" || return 1
    kick=1
  fi
  [ "$(current_branch "$d")" = "$b" ] || return 1
  checkout_of "$d" && [ "$CO_TOP" = "$top" ] && [ "$CO_GD" = "$gd" ] || return 1
  SBC_BRANCH=$b
  [ "$kick" = 1 ] || SBC_RECORD=1
  if [ "$kick" = 0 ] && is_signoff_branch "$b"; then
    signoff_added_protection "$d" "$what" "$b"
    SBC_SIGNOFF=1
    return 0
  fi
  [ "$kick" = 1 ] && [ "$KSN_NAME" = spec ] || check_unprotected "$d" "$what" "$b"
}

eval_merge() {
  local dir=${1%%"$TAB"*} rest=${1#*"$TAB"} remedy='' srcs s ff=0 plain bare
  [ "${rest%%"$TAB"*}" != 1 ] || { remedy=$FF_REMEDY ff=1; }
  rest=${rest#*"$TAB"}
  plain=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  bare=${rest%%"$TAB"*}
  srcs=${rest#*"$TAB"}
  if spec_branch_checkout "$dir"; then
    if [ "$SBC_SIGNOFF" = 1 ]; then
      # The sign-off branch a launch record names builds a forward-merge of
      # the PR base and nothing else; what it may push is checked at the push
      # (signoff_push_check).
      read_knob worker_base_merge "$dir" allow deny
      [ "$KNOB_VAL" = allow ] \
        || emit_deny "worker_base_merge is deny, so this git merge is refused; the operator syncs this branch with its base."
      need_timeout
      CUR_BRANCH=$SBC_BRANCH
      base_of "$dir"
      { [ "$bare" = 1 ] && [ "$srcs" = "$BASE_REMOTE/$BASE_BRANCH" ] && is_base_ref "$dir" "$srcs"; } \
        || emit_deny "$(sanitize_printable "$SBC_BRANCH" 'this spec branch') is a spec's sign-off branch, which a session launched on its pull request syncs only by git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main') (optionally with --no-edit), run as the command's only act - refusing. Run exactly that, on its own."
      return 0
    fi
    # A spec branch the launch names, checked out in the session's own linked
    # worktree, takes a plain merge of the PR base, or a plain fast-forward to
    # its own remote-tracking ref alone, and nothing else; nothing is cached,
    # so no later act of the command inherits the branch as a unit branch.
    read_knob worker_base_merge "$dir" allow deny
    [ "$KNOB_VAL" = allow ] \
      || emit_deny "worker_base_merge is deny, so this git merge is refused; the operator syncs this branch with its base."
    need_timeout
    CUR_BRANCH=$SBC_BRANCH
    base_of "$dir"
    [ "$plain" = 1 ] \
      || emit_deny "this git merge carries an option that can change the commit it makes (a squash, a strategy or strategy option, unrelated histories, no commit, an autostash, an abbreviated or expanded option, or an expanded option value), and the spec branch $(sanitize_printable "$SBC_BRANCH" 'this session syncs') takes only a plain merge - refusing. Spell options in full. $(spec_route)."
    [ -n "$srcs" ] || emit_deny "this git merge names no source, and the spec branch $(sanitize_printable "$SBC_BRANCH" 'this session syncs') takes only the PR base ($(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'the base')) or a fast-forward to its own PR head - refusing. Name the source. $(spec_route)."
    for s in $srcs; do
      is_base_ref "$dir" "$s" && continue
      [ "$ff" = 1 ] && [ "$srcs" = "$s" ] && spec_remote_ref "$dir" "$s" "$SBC_BRANCH" && continue
      emit_deny "this session's launch names $(sanitize_printable "$SBC_BRANCH" 'a spec branch') as the branch it syncs, which takes only the PR base ($(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'the base')) or, with --ff-only and as the single source, its own PR head ($(sanitize_printable "$BASE_REMOTE/$SBC_BRANCH" 'its remote-tracking ref'), which a local branch or tag of that name at another commit fails), and this merge names $(sanitize_printable "$s" 'another source') - refusing. $(spec_route)."
    done
    return 0
  fi
  base_merge_allowed "$dir" 'this git merge' "$remedy"
  if [ -z "$srcs" ]; then
    upstream_of "$dir" "$CUR_BRANCH"
    is_base_or_own_branch "$UP_REMOTE" "$UP_BRANCH" \
      || emit_deny "this git merge names no source, so git merges the branch's upstream, which is neither the PR base ($(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'the base')) nor the branch's own remote branch - refusing. Name the base: git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main')."
    return 0
  fi
  local rc
  record_spec_branch "$UNIT_TOP"
  for s in $srcs; do
    is_base_ref "$dir" "$s" && continue
    is_stack_ref "$dir" "$s" && continue
    if [ "$ff" = 1 ] && [ "$srcs" = "$s" ]; then
      ! is_spec_branch_ref "$dir" "$s" || continue
    fi
    # With --ff-only the refusal lies elsewhere (another source, a missing or
    # shadowed ref), so this route text would misdirect.
    [ "$ff" = 1 ] || ! spec_ref_named "$s" "$SPEC_BRANCH" \
      || emit_deny "this session's launch names $(sanitize_printable "$SPEC_BRANCH" 'a spec branch'), and merging it into $(sanitize_printable "$CUR_BRANCH" 'this branch') is admitted only with --ff-only, which git refuses once this branch holds a commit the spec branch lacks - refusing. Sync the spec branch in its own checkout: git switch $(sanitize_printable "$SPEC_BRANCH" '<spec branch>') in your own worktree, then git merge --ff-only $(sanitize_printable "$BASE_REMOTE/$SPEC_BRANCH" 'origin/<spec branch>') and git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main') there."
    rc=0
    is_own_remote_ref "$dir" "$s" || rc=$?
    [ "$rc" != 0 ] || continue
    [ "$rc" != 2 ] \
      || emit_deny "this git merge names the branch's own remote branch, but $(sanitize_printable "refs/remotes/$BASE_REMOTE/$CUR_BRANCH" 'its remote-tracking ref') is missing or a local branch or tag of that name points at another commit - refusing (fail closed). Push or fetch the branch first, and remove any local branch or tag of that name."
    emit_deny "a worker merges only the PR base ($(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'the base')) or its own remote branch into its own branch, and this merge names $(sanitize_printable "$s" 'another source') - refusing. Use git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main')$([ -z "$STACK_BRANCH" ] || printf %s " or git merge $(sanitize_printable "$BASE_REMOTE/$STACK_BRANCH" 'the stacked base') (this stacked PR's base, or its tip commit id)"), or scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id)."
  done
}

eval_pull() {
  local dir=${1%%"$TAB"*} rest=${1#*"$TAB"} mode ff remote='' ref='' a i=0 rwhat='this rebasing git pull' rhint=' git pull --no-rebase,'
  mode=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  ff=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  # shellcheck disable=SC2086 # the positionals, split on purpose
  set -- $rest
  remote=${1:-}
  [ "$#" -le 2 ] \
    || emit_deny 'this git pull names more than one refspec - refusing. Pull the PR base alone: git pull origin main.'
  ref=${2:-}
  need_timeout
  if spec_branch_checkout "$dir" 'this git pull'; then
    read_knob worker_base_merge "$dir" allow deny
    [ "$KNOB_VAL" = allow ] \
      || emit_deny "worker_base_merge is deny, so this git pull is refused; the operator syncs this branch with its base."
    CUR_BRANCH=$SBC_BRANCH
    base_of "$dir"
    [ "$SBC_SIGNOFF" = 0 ] \
      || emit_deny "this git pull runs on $(sanitize_printable "$SBC_BRANCH" 'a spec sign-off branch'), a spec's sign-off branch this session's launch names, which syncs only by git merge $(sanitize_printable "$BASE_REMOTE/$BASE_BRANCH" 'origin/main') (optionally with --no-edit), run as the command's only act, never a pull - refusing. Run exactly that, on its own."
    emit_deny "this git pull runs on $(sanitize_printable "$SBC_BRANCH" 'a spec branch'), a spec branch this session's launch names, which syncs only by a plain git merge, never a pull - refusing. $(spec_route)."
  fi
  if [ -z "$mode" ]; then
    # The branch key wins over pull.rebase when present, as in git (a
    # detached HEAD has none), read by git's own bool parser: a key with no
    # value is true, an empty one false (exit 1 means absent). A value it
    # rejects counts as a rebase: merges and interactive rebase, and any
    # other value (alone or among a multi-valued key's) makes git pull fail
    # or is refused here, never a merge the guard did not see.
    local cb rv rc=1
    cb=$(current_branch "$dir")
    if [ -n "$cb" ]; then
      rc=0
      rv=$(gitq "$dir" config --type=bool --get "branch.$cb.rebase") || rc=$?
    fi
    if [ "$rc" = 1 ]; then
      rc=0
      rv=$(gitq "$dir" config --type=bool --get pull.rebase) || rc=$?
    fi
    case $rc:$rv in
      0:false | 1:*) mode=merge ;;
      *)
        mode=rebase rhint=''
        rwhat='this git pull (rebasing under the pull.rebase or branch rebase configuration; git pull --no-rebase merges instead)'
        ;;
    esac
  fi
  if [ "$mode" = rebase ]; then
    read_knob unpushed_rewrite "$dir" allow deny
    UNPUSHED_OK=0
    [ "$KNOB_VAL" != allow ] || UNPUSHED_OK=1
    [ "$UNPUSHED_OK" = 1 ] || draft_record_ok "$dir" \
      || emit_deny "unpushed_rewrite is deny, so $rwhat is refused. Merge the PR base instead:$rhint git merge origin/main, or scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id)."
    on_unit_branch "$dir" "$rwhat"
    local upref
    if [ -z "$remote" ]; then
      upstream_of "$dir" "$CUR_BRANCH"
      upref="refs/remotes/$UP_REMOTE/$UP_BRANCH"
      [ -n "$UP_BRANCH" ] || emit_deny "$rwhat has no upstream to rebase onto - refusing (fail closed). Name the remote and branch, or push the branch with -u first."
    else
      [ -n "$ref" ] || emit_deny "$rwhat names a remote and no branch, which the guard does not resolve - refusing. Name the branch."
      upref="refs/remotes/$remote/${ref#refs/heads/}"
    fi
    valid_rev "${upref#refs/}" || emit_deny "$rwhat names a source the guard will not read - refusing (fail closed)."
    refresh_and_check_unpushed "$dir" "$rwhat" "$upref..HEAD" "${upref#refs/}"
    return 0
  fi
  local remedy=''
  [ "$ff" != 1 ] || remedy=$FF_REMEDY
  base_merge_allowed "$dir" 'this git pull' "$remedy"
  if [ -z "$remote" ]; then
    upstream_of "$dir" "$CUR_BRANCH"
    remote=$UP_REMOTE
    ref=$UP_BRANCH
  elif [ -z "$ref" ]; then
    upstream_of "$dir" "$CUR_BRANCH"
    [ "$remote" = "$UP_REMOTE" ] \
      || emit_deny 'this git pull names a remote and no branch, so git pulls whatever that remote is configured to fetch - refusing. Name the PR base: git pull origin main.'
    ref=$UP_BRANCH
  fi
  case $ref in *:*) emit_deny 'this git pull carries a src:dst refspec, which also writes a local ref - refusing. Pull the PR base alone.' ;; esac
  ref=${ref#refs/heads/}
  is_base_or_own_branch "$remote" "$ref" \
    || emit_deny "a worker pulls only the PR base ($(sanitize_printable "$BASE_REMOTE $BASE_BRANCH" 'the base')) or its own remote branch into its own branch, and this pull takes $(sanitize_printable "${remote:-no remote} ${ref:-no branch}" 'another source') - refusing. Use git pull $(sanitize_printable "$BASE_REMOTE $BASE_BRANCH" 'origin main')$([ -z "$STACK_BRANCH" ] || printf %s " or git pull $(sanitize_printable "$BASE_REMOTE $STACK_BRANCH" 'the stacked base')"), or scripts/converge-sync-main.sh (on a task branch or a flight branch carrying its id)."
}

# rewrite_allowed <dir> <what> — unpushed_rewrite, then the unit branch. Under
# deny the act goes on only where the worktree's launch record allows the
# draft-branch rewrite, whose range check (check_unpushed) still refuses a
# never-pushed commit.
rewrite_allowed() {
  read_knob unpushed_rewrite "$1" allow deny
  UNPUSHED_OK=0
  [ "$KNOB_VAL" != allow ] || UNPUSHED_OK=1
  [ "$UNPUSHED_OK" = 1 ] || draft_record_ok "$1" \
    || emit_deny "unpushed_rewrite is deny, so $2 is refused; history stays append-only. Add a new commit instead."
  need_timeout
  on_unit_branch "$1" "$2"
}

resolve_commit() { # <dir> <rev> — the full object id, or empty
  gitq "$1" rev-parse --verify --quiet --end-of-options "$2^{commit}" || printf ''
}

eval_rebase() {
  local dir=${1%%"$TAB"*} rest=${1#*"$TAB"} root ur onto up br
  root=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  ur=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  onto=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  rewrite_allowed "$dir" 'this git rebase'
  # shellcheck disable=SC2086 # the positionals, split on purpose
  set -- $rest
  up=${1:-}
  br=${2:-}
  [ "$#" -le 2 ] || emit_deny 'this git rebase names more arguments than the guard reads - refusing (fail closed).'
  if [ -n "$br" ] && [ "$br" != "$CUR_BRANCH" ]; then
    emit_deny "this git rebase would rewrite $(sanitize_printable "$br" 'another branch'), not this session's unit branch - refusing."
  fi
  if [ "$ur" = 0 ]; then
    case $(lower "$(gitq "$dir" config --get rebase.updateRefs || printf '')") in
      true | yes | on | 1) ur=1 ;;
    esac
  fi
  [ "$ur" != 1 ] \
    || emit_deny 'this git rebase updates other branches too (--update-refs or rebase.updateRefs) - refusing. Rebase with --no-update-refs.'
  if [ "$root" = 1 ]; then
    refresh_and_check_unpushed "$dir" 'this git rebase --root' HEAD --root
    return 0
  fi
  # Refresh first, so the upstream resolves to what the rebase will use.
  refresh_upstream "$dir" 'this git rebase'
  if [ -z "$up" ]; then
    up="refs/remotes/$UP_REMOTE/$UP_BRANCH"
  fi
  valid_rev "$up" || emit_deny "this git rebase names an upstream the guard will not read ($(sanitize_printable "$up" 'unprintable')) - refusing (fail closed). Name it as a plain revision."
  local oid
  oid=$(resolve_commit "$dir" "$up")
  [ -n "$oid" ] || emit_deny "this git rebase names an upstream that does not resolve to a commit ($(sanitize_printable "$up" 'unprintable')) - refusing (fail closed). Name an existing commit."
  [ "$onto" != 1 ] || up=--onto
  check_unpushed "$dir" 'this git rebase' "$oid..HEAD" "$up"
}

eval_commit() {
  local dir=${1%%"$TAB"*} targets=${1#*"$TAB"} t oid head
  rewrite_allowed "$dir" 'this history rewrite'
  head=$(resolve_commit "$dir" HEAD)
  [ -n "$head" ] || emit_deny 'this history rewrite runs where HEAD does not resolve - refusing (fail closed). Make a first commit instead.'
  local ranges=()
  for t in $targets; do
    oid=$(resolve_commit "$dir" "$t")
    [ -n "$oid" ] || emit_deny "this history rewrite names a commit that does not resolve ($(sanitize_printable "$t" 'unprintable')) - refusing (fail closed)."
    gitq "$dir" merge-base --is-ancestor "$oid" "$head" \
      || emit_deny "this history rewrite names a commit that is not on this branch ($(sanitize_printable "$t" 'unprintable')) - refusing. Name a commit of your own branch."
    # One commit alone: <oid>^! (a root commit has no parent to exclude, so
    # its range is the bare id with a count of one).
    if gitq "$dir" rev-parse --verify --quiet "$oid^" >/dev/null; then
      ranges[${#ranges[@]}]="$oid^!"
    else
      ranges[${#ranges[@]}]="-1 $oid"
    fi
  done
  refresh_upstream "$dir" 'this history rewrite'
  local r
  for r in "${ranges[@]}"; do
    case $r in
      '-1 '*) check_root_unpushed "$dir" "${r#-1 }" ;;
      *) check_unpushed "$dir" 'this history rewrite' "$r" ;;
    esac
  done
}

check_root_unpushed() {
  local hit
  hit=$(gitq "$1" for-each-ref --count=1 --format='%(refname)' --contains "$2" refs/remotes/) || hit='?'
  [ -z "$hit" ] \
    || emit_deny 'this history rewrite names a commit a remote-tracking ref already contains; pushed history stays append-only - refusing. Add a new commit instead.'
}

# merge_dst <dir> <branch> — set MD to the branch named by
# branch.<branch>.merge, where push.default=upstream sends <branch>: a
# refs/heads/ value is that branch, and a value outside refs/ is the branch it
# spells, heads/ dropped, since the remote resolves it so. Empty when unset or
# a ref outside refs/heads/. A bare push checks it whatever push.default says,
# so a stricter read never depends on that setting.
merge_dst() {
  local m
  MD=''
  m=$(gitq "$1" config --get "branch.$2.merge") || m=''
  case $m in
    '') return 0 ;;
    refs/heads/*) MD=${m#refs/heads/} ;;
    refs/*) return 0 ;;
    *) MD=${m#heads/} ;;
  esac
  valid_branch "$MD" \
    || emit_deny "this git push sends $(sanitize_printable "$2" 'a branch') to branch.<branch>.merge, which names a destination the guard will not check ($(sanitize_printable "$m" 'unprintable')) - refusing (fail closed). Name the destination: git push <remote> <branch>:<branch>."
}

# sgitq — gitq blind to replace objects, as pack-objects is when the push
# sends the real ones; every sign-off read goes through it.
sgitq() {
  GIT_NO_REPLACE_OBJECTS=1 gitq "$@"
}

# signoff_merge_clean <dir> <merge> <p1> <p2> <empty tree> — 0 when the merge
# commit's tree is exactly the clean merge of its parents, as git merge-tree
# computes it with no attributes the session could have set (so no merge
# driver or merge= attribute stands in for a hand resolution): no conflict
# resolved by hand and no edit inside the merge, in any file or mode.
signoff_merge_clean() {
  local d=$1 m=$2 clean tree
  need_timeout
  clean=$(GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 GIT_ATTR_NOSYSTEM=1 "$TB" -k 2 "$FETCH_B" \
    git --attr-source="$5" -c core.attributesFile=/dev/null -C "$d" \
    merge-tree --write-tree --no-messages "$3" "$4" </dev/null 2>/dev/null) || return 1
  tree=$(sgitq "$d" rev-parse --verify --quiet "$m^{tree}") || return 1
  [ -n "$clean" ] && [ "$clean" = "$tree" ]
}

# signoff_local_trusted <dir> — 0 when no local state the session controls can
# make the guard's reads of history or of a merge differ from what the push
# sends: no replace refs, no grafts, no shallow history, no configured merge
# driver, no repository-wide attributes file, and a git that can read
# attributes from an empty tree (--attr-source, git 2.40). Sets SPC_EMPTY to
# the empty tree. SPC_WHY says why not.
SPC_EMPTY=''
signoff_local_trusted() {
  local d=$1 p common
  SPC_EMPTY=$(sgitq "$d" hash-object -t tree /dev/null) || SPC_EMPTY=''
  { [ -n "$SPC_EMPTY" ] && sgitq "$d" --attr-source="$SPC_EMPTY" rev-parse --git-dir >/dev/null; } || {
    SPC_WHY="this git ($(sanitize_printable "$(git version 2>/dev/null)" 'unknown version')) cannot read attributes from an empty tree (--attr-source, git 2.40 or later), which the clean-merge check needs"
    return 1
  }
  [ -z "$(sgitq "$d" for-each-ref --count=1 --format='%(refname)' refs/replace/)" ] || {
    SPC_WHY='the repository has replace refs (refs/replace/), which make git read other objects than the push sends'
    return 1
  }
  [ "$(sgitq "$d" rev-parse --is-shallow-repository)" = false ] || {
    SPC_WHY='the repository is shallow, or its history could not be read, so the guard cannot see the whole history the push builds on'
    return 1
  }
  # A link or a special file can read as empty while git reads content
  # through it (a procfs file, a FIFO), so only an absent path or an empty
  # regular file passes. The path is built from the common directory, since
  # --git-path resolves a link in its last component away.
  common=$(sgitq "$d" rev-parse --path-format=absolute --git-common-dir) || common=''
  for p in info/grafts info/attributes; do
    if [ -n "$common" ] && [ ! -L "$common/info" ]; then
      p=$common/$p
    else
      p=''
    fi
    if [ -z "$p" ] || [ -L "$p" ] || { [ -e "$p" ] && { [ ! -f "$p" ] || [ -s "$p" ]; }; }; then
      SPC_WHY="the repository has $(sanitize_printable "${p:-a grafts or attributes file}" 'a grafts or attributes file') with content, as a link or special file, or it could not be located; that file changes what git reads of history or of a merge"
      return 1
    fi
  done
  [ -z "$(sgitq "$d" config --get-regexp '^merge\..*\.driver$')" ] || {
    SPC_WHY='a merge driver is configured (merge.<name>.driver), which can make a hand resolution read as a clean merge'
    return 1
  }
}

# signoff_transport_stock <dir> <remote> — 0 when the remote fetches and
# pushes through its one URL with nothing rewriting it or standing in for the
# programs on either end, so the refs the guard fetches are the ones the push
# meets. SPC_WHY says why not.
signoff_transport_stock() {
  local d=$1 rem=$2 urls k
  urls=$(gitq "$d" config --get-all "remote.$rem.url") || urls=''
  case $urls in
    '' | *"$NL"*)
      SPC_WHY="the remote $rem does not have exactly one URL"
      return 1
      ;;
    *::*)
      SPC_WHY="the remote $rem goes through a remote helper (a <transport>:: URL)"
      return 1
      ;;
  esac
  for k in "remote.$rem.pushurl" "remote.$rem.uploadpack" "remote.$rem.receivepack" "remote.$rem.vcs" "remote.$rem.proxy" core.sshcommand core.gitproxy; do
    [ -z "$(gitq "$d" config --get-all "$k")" ] || {
      SPC_WHY="$k is set, so the refs the guard fetches may not be the ones the push meets"
      return 1
    }
  done
  [ -z "$(gitq "$d" config --get-regexp '^url\..*\.(insteadof|pushinsteadof)$')" ] || {
    SPC_WHY='a url insteadOf or pushInsteadOf rewrite is configured, so the refs the guard fetches may not be the ones the push meets'
    return 1
  }
}

# signoff_push_check <dir> <del> <alone> <remote> <src> <branch> — 0 when a
# push to the spec branch the launch record names (a sign-off, amendment-<n>
# or spec-rework branch: is_signoff_branch, is_merge_route_branch; the name
# predates the latter two) is a forward-merge of main and nothing else: the
# command's only act, no delete, run in the worktree holding the branch
# (spec_branch_checkout), the branch's own
# remote over a stock transport, no local state that changes git's reads
# (signoff_local_trusted), a HEAD or local-branch source, and, against
# the PR head and the remote's default branch as the remote itself reports
# them, a fast-forward whose every new commit off that base lies on the
# first-parent line and is a two-parent merge of a base commit whose tree is
# the clean merge of its parents. SPC_WHY says why not. Its caller has
# already refused the push unless worker_base_merge is allow (eval_push).
SPC_WHY=''
signoff_push_check() {
  local d=$1 del=$2 alone=$3 rem=$4 src=$5 sb=$6 sig=0 want base hoid roid moid lroid lmoid all fp fpm c line ls lines oldest_p1='' n=0 rc=0
  local -a par
  SPC_WHY=''
  ! is_signoff_branch "$sb" || sig=1
  [ "$del" = 0 ] || {
    SPC_WHY='this push deletes'
    return 1
  }
  [ "$alone" = 1 ] || {
    SPC_WHY='this push is not the command'"'"'s only act, so what it pushes may change after the guard reads it; run it on its own'
    return 1
  }
  { spec_branch_checkout "$d" 'this git push' && [ "$SBC_RECORD" = 1 ] && [ "$SBC_SIGNOFF" = "$sig" ] && [ "$SBC_BRANCH" = "$sb" ]; } || {
    SPC_WHY="it runs outside the worktree holding $(sanitize_printable "$sb" 'the branch') (the session's own linked worktree, with that branch checked out); push from there"
    return 1
  }
  want=$(gitq "$d" config --get "branch.$sb.remote") || want=''
  [ -n "$want" ] || want=origin
  { [ "$rem" = "$want" ] && [[ $rem =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; } || {
    SPC_WHY="this push names a remote other than the branch's own ($(sanitize_printable "$want" 'origin'))"
    return 1
  }
  signoff_transport_stock "$d" "$rem" || return 1
  signoff_local_trusted "$d" || return 1
  case $src in
    HEAD | @) hoid=$(sgitq "$d" rev-parse --verify --quiet 'HEAD^{commit}') || hoid='' ;;
    *)
      src=${src#refs/heads/}
      if valid_branch "$src"; then
        hoid=$(sgitq "$d" rev-parse --verify --quiet "refs/heads/$src^{commit}") || hoid=''
      else
        hoid=''
      fi
      ;;
  esac
  [ -n "$hoid" ] || {
    SPC_WHY='its source is not HEAD or a local branch the guard can read'
    return 1
  }
  # The base and the PR head come from the remote itself: a local
  # remote-tracking ref, origin/HEAD included, is the session's to move.
  need_timeout
  ls=$(GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1 "$TB" -k 2 "$FETCH_B" git -C "$d" -c gc.auto=0 -c maintenance.auto=false \
    ls-remote --symref "$rem" HEAD "refs/heads/$sb" </dev/null 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] || {
    SPC_WHY="reading the pull request head and the default branch from $rem failed (exit $rc), so the guard cannot read what the push adds; retry when the remote is reachable"
    return 1
  }
  base='' roid='' moid=''
  while IFS= read -r line; do
    case $line in
      "ref: refs/heads/"*"${TAB}HEAD")
        base=${line#ref: refs/heads/}
        base=${base%"${TAB}HEAD"}
        ;;
      *"${TAB}HEAD") moid=${line%%"$TAB"*} ;;
      *"${TAB}refs/heads/$sb") roid=${line%%"$TAB"*} ;;
    esac
  done <<EOF
$ls
EOF
  { valid_branch "$base" && [ -n "$roid" ] && [ -n "$moid" ]; } || {
    SPC_WHY="the remote $rem did not report its default branch and the pull request head"
    return 1
  }
  need_timeout
  rc=0
  GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1 "$TB" -k 2 "$FETCH_B" git -C "$d" -c gc.auto=0 -c maintenance.auto=false \
    fetch --quiet --no-tags --no-write-fetch-head --no-recurse-submodules "$rem" \
    "+refs/heads/$sb:refs/remotes/$rem/$sb" "+refs/heads/$base:refs/remotes/$rem/$base" \
    </dev/null >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] || {
    SPC_WHY="refreshing the pull request head and $base from $rem failed (exit $rc: the remote may be unreachable, or another git holds a ref lock), so the guard cannot read what the push adds; retry"
    return 1
  }
  lroid=$(sgitq "$d" rev-parse --verify --quiet "refs/remotes/$rem/$sb^{commit}") || lroid=''
  lmoid=$(sgitq "$d" rev-parse --verify --quiet "refs/remotes/$rem/$base^{commit}") || lmoid=''
  { [ "$lroid" = "$roid" ] && [ "$lmoid" = "$moid" ]; } || {
    SPC_WHY='the remote moved while the guard read it; retry'
    return 1
  }
  sgitq "$d" merge-base --is-ancestor "$roid" "$hoid" || {
    SPC_WHY='the push would not fast-forward the pull request head as the remote holds it; merge the current head first'
    return 1
  }
  all=$(sgitq "$d" rev-list --count "$hoid" --not "$roid" "$moid") || all=''
  fp=$(sgitq "$d" rev-list --count --first-parent "$hoid" --not "$roid") || fp=''
  fpm=$(sgitq "$d" rev-list --count --first-parent "$hoid" --not "$roid" "$moid") || fpm=''
  case "$all:$fp:$fpm" in
    *[!0-9:]* | :* | *::* | *:)
      SPC_WHY='the commits it adds could not be listed'
      return 1
      ;;
  esac
  { [ "$all" = "$fp" ] && [ "$fp" = "$fpm" ]; } || {
    SPC_WHY="it adds commits that are not merges of $base onto the pull request head"
    return 1
  }
  lines=$(sgitq "$d" rev-list --parents --first-parent "$hoid" --not "$roid") || {
    SPC_WHY='the commits it adds could not be listed'
    return 1
  }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    read -r -a par <<<"$line"
    c=${par[0]}
    [ "${#par[@]}" = 3 ] || {
      SPC_WHY="it adds a commit that is not a two-parent merge of $base ($(sanitize_printable "${c:0:12}" 'a commit'))"
      return 1
    }
    sgitq "$d" merge-base --is-ancestor "${par[2]}" "$moid" || {
      SPC_WHY="it adds a merge of something other than $base ($(sanitize_printable "${c:0:12}" 'a commit'))"
      return 1
    }
    signoff_merge_clean "$d" "$c" "${par[1]}" "${par[2]}" "$SPC_EMPTY" || {
      SPC_WHY="it adds a merge whose result is not the clean merge of its parents, a conflict resolved by hand or an edit inside the merge ($(sanitize_printable "${c:0:12}" 'a commit'))"
      return 1
    }
    oldest_p1=${par[1]}
  done <<EOF
$lines
EOF
  [ "$n" = "$fp" ] || {
    SPC_WHY='the commits it adds could not be listed'
    return 1
  }
  # The line must start on the PR head itself, not on an older commit the
  # head descends from (the head then reached only through main).
  [ "$n" = 0 ] || [ "$oldest_p1" = "$roid" ] || {
    SPC_WHY="its oldest merge sits on $(sanitize_printable "${oldest_p1:0:12}" 'an older commit'), not on the pull request head, so it builds on an older commit rather than syncing the head"
    return 1
  }
  return 0
}

eval_push() {
  local dir=${1%%"$TAB"*} rest=${1#*"$TAB"} del alone remote refs r src dst targets=() cb recb=''
  del=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  alone=${rest%%"$TAB"*}
  rest=${rest#*"$TAB"}
  remote=${rest%%"$TAB"*}
  refs=${rest#*"$TAB"}
  need_timeout
  cb=$(current_branch "$dir")
  if [ -z "$refs" ]; then
    [ "$del" = 0 ] || emit_deny 'this git push deletes without naming a ref - refusing (fail closed).'
    [ -n "$cb" ] || emit_deny 'this git push names no branch and HEAD is detached, so the guard cannot tell what it pushes - refusing (fail closed). Name the branch.'
    local pd rp
    pd=$(gitq "$dir" config --get push.default) || pd=''
    [ "$(lower "$pd")" != matching ] \
      || emit_deny 'this git push names no branch and push.default is matching, which pushes every branch the remote shares, main included - refusing. Name the branch.'
    [ -n "$remote" ] || remote=$(gitq "$dir" config --get "branch.$cb.pushRemote" || gitq "$dir" config --get remote.pushDefault || gitq "$dir" config --get "branch.$cb.remote" || printf 'origin')
    case $remote in
      *[!A-Za-z0-9._-]*)
        emit_deny 'this git push names no branch and its remote is not a plain remote name the guard can read - refusing (fail closed). Name the remote and the branch.'
        ;;
      *)
        rp=$(gitq "$dir" config --get-all "remote.$remote.push") || rp=''
        [ -z "$rp" ] \
          || emit_deny 'this git push names no branch and the remote carries a configured push refspec, which the guard does not read - refusing (fail closed). Name the branch.'
        case $(lower "$(gitq "$dir" config --get "remote.$remote.mirror" || printf '')") in
          true | yes | on | 1)
            emit_deny 'this git push names no branch and the remote is configured as a mirror, so it pushes every ref, main included - refusing. Name the branch.'
            ;;
        esac
        ;;
    esac
    targets[${#targets[@]}]=$cb
    merge_dst "$dir" "$cb"
    [ -z "$MD" ] || targets[${#targets[@]}]=$MD
  else
    local named_src=0 rp pd recb_ok=0
    if [ "$TIER" = worker ] && checkout_of "$dir"; then
      record_spec_branch "$CO_TOP"
      if is_signoff_branch "$SPEC_BRANCH" || is_merge_route_branch "$SPEC_BRANCH"; then
        recb=$SPEC_BRANCH
      fi
    fi
    for r in $refs; do
      case $r in
        *:*)
          src=${r%%:*}
          dst=${r#*:}
          ;;
        HEAD | @)
          src=$r
          dst=$r
          ;;
        *)
          src=$r
          dst=$r
          named_src=1
          ;;
      esac
      [ -n "$dst" ] || emit_deny 'this git push carries a refspec with an empty destination, which the guard does not read - refusing (fail closed).'
      case $dst in
        HEAD | @)
          [ -n "$cb" ] || emit_deny 'this git push pushes HEAD while it is detached - refusing (fail closed). Name the branch.'
          dst=$cb
          ;;
        refs/heads/*) dst=${dst#refs/heads/} ;;
        refs/*) continue ;;
        heads/*) dst=${dst#heads/} ;;
      esac
      valid_branch "$dst" \
        || emit_deny "this git push names a destination the guard will not check ($(sanitize_printable "$dst" 'unprintable')) - refusing (fail closed)."
      if [ -n "$recb" ] && [ "$dst" = "$recb" ]; then
        read_knob worker_base_merge "$dir" allow deny
        [ "$KNOB_VAL" = allow ] \
          || emit_deny "this git push to $(sanitize_printable "$dst" 'a spec branch') is refused: worker_base_merge is deny, which refuses the push of a merge of main to the spec branch a launch record names as it refuses the merge. The operator syncs this branch with its base."
        if signoff_push_check "$dir" "$del" "$alone" "$remote" "$src" "$dst"; then
          recb_ok=1
          continue
        fi
        ! is_signoff_branch "$dst" \
          || emit_deny "this git push to $(sanitize_printable "$dst" 'a spec sign-off branch') is refused: $SPC_WHY. Only that spec's kickoff writes its sign-off branch; a session launched on its pull request pushes there only a fast-forward that adds nothing but clean merges of main, as the command's only act."
        emit_deny "this git push to $(sanitize_printable "$dst" 'a spec PR branch'), a spec PR branch, is refused: $SPC_WHY. The worker its launch record names pushes there only a fast-forward that adds nothing but clean merges of main, by explicit refspec from its own worktree holding the branch, as the command's only act; any other change goes through its kickoff session or the operator."
      fi
      targets[${#targets[@]}]=$dst
    done
    # git sends a named source with no :<dst> where remote.<remote>.push maps
    # it, forcing it when that refspec carries a +, else under
    # push.default=upstream (or tracking) to branch.<source>.merge; HEAD is
    # never mapped.
    if [ "$named_src" = 1 ]; then
      rp=$(gitq "$dir" config --get-all "remote.$remote.push") || rp=''
      [ -z "$rp" ] \
        || emit_deny "this git push names a refspec with no destination, and remote.$(sanitize_printable "$remote" '<remote>').push is configured, which git applies to it (another destination, or a + that forces it) and the guard does not read - refusing (fail closed). Name the destination: git push <remote> <branch>:<branch>."
      pd=$(gitq "$dir" config --get push.default) || pd=''
      case $(lower "$pd") in
        upstream | tracking)
          # A full refs/heads/ name is that branch; a shorter one may be the
          # branch it spells or, after heads/, the one git also tries, so
          # both are read.
          for r in $refs; do
            case $r in *:* | HEAD | @) continue ;; esac
            case $r in
              refs/heads/*) src=${r#refs/heads/} ;;
              heads/?*)
                src=${r#heads/}
                merge_dst "$dir" "$r"
                [ -z "$MD" ] || targets[${#targets[@]}]=$MD
                ;;
              *) src=$r ;;
            esac
            merge_dst "$dir" "$src"
            # The recorded spec branch mapped onto itself is the push its
            # check already admitted; any other mapped destination is read.
            if [ "$recb_ok" = 1 ] && [ "$src" = "$recb" ] && [ "$MD" = "$recb" ]; then
              continue
            fi
            [ -z "$MD" ] || targets[${#targets[@]}]=$MD
          done
          ;;
      esac
    fi
  fi
  [ "${#targets[@]}" != 0 ] || return 0
  if spec_pr_branch_hit "${targets[@]}"; then
    emit_deny "$(spec_pr_branch_text 'this git push')"
  fi
  check_unprotected "$dir" 'this git push' "${targets[@]}"
}

# --------------------------------------------------------------------------
# main

MCP_DIR_SENTINEL='<mcp>'

main() {
  TIER=${1:-}
  # The deadline counts from here, whatever SECONDS the environment carried.
  SECONDS=0
  local surface=${2:-infer} input read_ok=1 tool
  case $TIER in
    worker | tower | mission-control) ;;
    *)
      # A session with no tier profile: outside jurisdiction, no read at all.
      return 0
      ;;
  esac
  case $surface in
    bash | mcp) ;;
    file) [ "$TIER" = mission-control ] || return 0 ;;
    *) surface=infer ;;
  esac
  KNOB_T=$(bound_secs "${PLANWRIGHT_POLICY_GUARD_TIMEOUT:-}" 10)
  FETCH_T=$(bound_secs "${PLANWRIGHT_POLICY_GUARD_FETCH_TIMEOUT:-}" 20)

  input=$(head -c "$((MAX_PAYLOAD_BYTES + 1))" 2>/dev/null) || read_ok=0
  [ "$read_ok" = 1 ] \
    || emit_deny 'the PreToolUse payload could not be read - refusing (fail closed). This is a hook-contract violation; report it.'
  if [ "${#input}" -gt "$MAX_PAYLOAD_BYTES" ]; then
    emit_deny 'the PreToolUse payload is larger than this guard reads - refusing (fail closed). Issue the command on its own.'
  fi
  if ! command -v jq >/dev/null 2>&1; then
    { [ "$surface" = mcp ] || [ "$surface" = file ] || unparsed_evidence "$input" || mc_settings_named "$input"; } \
      && emit_deny_constant
    return 0
  fi
  if [ -z "$input" ]; then
    emit_deny 'the PreToolUse payload was empty - refusing (fail closed). This is a hook-contract violation; report it.'
  fi
  # The short fields in one jq call, NUL-separated; the command, which can be
  # long, through a command substitution (a NUL-delimited read takes it one
  # byte at a time). A NUL inside a value is dropped: no shell argument can
  # carry one.
  tool='' P_CMD_OK=0 P_CMD='' P_CWD_TYPE=absent P_CWD=''
  {
    IFS= read -r -d '' tool
    IFS= read -r -d '' P_CMD_OK
    IFS= read -r -d '' P_CWD_TYPE
    IFS= read -r -d '' P_CWD
  } < <(printf '%s' "$input" | jq -j '
    def clean: if type == "string" then gsub("\u0000"; "") else "" end;
    [ (.tool_name | clean),
      (if (.tool_input.command | type) == "string" then "1" else "0" end),
      (if has("cwd") and .cwd != null then (.cwd | type) else "absent" end),
      (.cwd | clean)
    ] | map(. + "\u0000") | add' 2>/dev/null)
  if [ "$tool" = Bash ] && [ "$P_CMD_OK" = 1 ]; then
    P_CMD=$(printf '%s' "$input" | jq -j '.tool_input.command | gsub("\u0000"; "")' 2>/dev/null) || P_CMD=''
  fi
  if [ "$surface" = file ]; then
    handle_file "$input"
    return 0
  fi
  if [ -z "$tool" ]; then
    [ "$surface" != mcp ] \
      || emit_deny 'this update_pull_request payload could not be parsed, so the guard cannot tell whether it flips or re-drafts a PR - refusing (fail closed). Use gh pr ready <number> for a flip.'
    unparsed_evidence "$input" \
      && emit_deny 'the PreToolUse payload could not be parsed and its raw content names a reserved act - refusing (fail closed).'
    mc_settings_named "$input" \
      && emit_deny 'the PreToolUse payload could not be parsed and its raw content names a settings file - refusing (fail closed).'
    return 0
  fi
  if tower_floor; then
    case $tool in
      mcp__github__merge_pull_request | "$MCP_TOOL" | mcp__github__update_pull_request_branch | \
        mcp__github__create_pull_request | mcp__github__push_files | mcp__github__create_or_update_file | \
        mcp__github__delete_file)
        [ "$TIER" = tower ] \
          || emit_deny "$tool is denied to mission control whatever its arguments: it never merges, edits or opens a pull request, updates its branch, or writes a branch through the GitHub MCP server. A flip inside ready_flip_policy is gh pr ready <number>."
        emit_deny "$tool is denied to the tower whatever its arguments: the tower never merges, edits or opens a pull request, updates its branch, or writes a branch through the GitHub MCP server. Read PR state with gh, and leave writes to a flight."
        ;;
    esac
  fi
  [ "$surface" != mcp ] || [ "$tool" = "$MCP_TOOL" ] \
    || emit_deny "the MCP-surface payload names $(sanitize_printable "$tool" 'an unprintable tool'), not $MCP_TOOL, so the guard cannot tell whether it flips or re-drafts a PR - refusing (fail closed). This is a hook-contract violation; report it."
  case $tool in
    Bash) handle_bash "$input" ;;
    "$MCP_TOOL") handle_mcp "$input" ;;
  esac
  return 0
}

handle_mcp() {
  local shape
  shape=$(printf '%s' "$1" | jq -r '
    if (.tool_input | type) != "object" then "malformed"
    elif (.tool_input | has("draft") | not) then "no-draft"
    elif (.tool_input.draft | type) != "boolean" then "malformed"
    elif .tool_input.draft then "to-draft"
    else "to-ready" end' 2>/dev/null) || shape=malformed
  PAYLOAD_CWD=$P_CWD
  [ -n "$PAYLOAD_CWD" ] || PAYLOAD_CWD=$PWD
  case $shape in
    no-draft) return 0 ;;
    to-draft) emit_deny 'this update_pull_request call re-drafts a pull request; re-drafting is reserved to the corrective helper (scripts/request-reviewer.sh). Ask the operator.' ;;
    to-ready)
      queue_flip "$MCP_DIR_SENTINEL" 1
      [ -z "$DENY_NOW" ] || emit_deny "$DENY_NOW"
      eval_pending
      ;;
    *) emit_deny 'this update_pull_request payload is malformed, so the guard cannot tell whether it flips or re-drafts a PR - refusing (fail closed). Use gh pr ready <number> for a flip.' ;;
  esac
}

# --------------------------------------------------------------------------
# The mission-control tier's settings and repository writes.

# A file that sets a session's posture, by name: a settings file
# (settings.json, settings.local.json, managed-settings.json, a shipped
# <kind>-settings.json profile, the user-level .claude.json), an MCP server
# list (.mcp.json), or a planwright configuration layer (planwright.yml,
# planwright.local.yml, where ready_flip_policy lives). The bracketed letter
# keeps the static no-model-client check from reading the name as a client.
RE_MC_POSTURE_NAME='(^|[^[:alnum:]_.])(((managed-)?settings(\.local)?|\.c[l]aude|\.mcp)\.json|planwright(\.local)?\.yml)([^[:alnum:]_-]|$)'
# An instruction file, project or user: it loads as posture, so a write to it is refused
# (a read of it is no write).
RE_MC_INSTRUCTIONS_NAME='(^|/)CLAUDE(\.local)?\.md/?$'
# Directories whose files load as posture, the planwright fleet home among
# them (a recorded launch profile lives there). The file surface alone checks
# them: an installed planwright script runs from under .claude/plugins.
RE_MC_POSTURE_DIR='/\.c[l]aude/(hooks|plugins|agents|skills|commands|planwright)/'
# Posture directories as a relative or absolute path, and the data places an
# expanding write target may still sit in: the harness scratch and task
# directories, and the session's project memory folder.
RE_MC_POSTURE_REL_DIR='(^|/)\.c[l]aude/(hooks|plugins|agents|skills|commands|planwright)(/|$)'
# shellcheck disable=SC2016 # regexes; `$` is literal
RE_MC_DATA_SCRATCH='^(/tmp/claude-[^/]+/|/tmp/planwright-[^/]+/|\$TMPDIR/|\$\{TMPDIR\}/)'
# A variable followed by a plain literal file name; mc_scratch_var vets the variable.
# shellcheck disable=SC2016 # a regex
RE_MC_DATA_SCRATCHVAR='^\$(\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))/[^$`*?[{/][^$`*?[{]*$'
# shellcheck disable=SC2016 # a regex
RE_MC_DATA_MEMORY='^(~|\$HOME|\$\{HOME\}|/[^$`*?[{]*)/\.c[l]aude/(projects/[^/$`*?[{]+/memory|tasks)/'
# A word that runs the text it is handed, so quoted text stays in view.
RE_MC_INTERPRETER='(^|[^[:alnum:]_.-])(sh|bash|zsh|dash|ksh|fish|eval|source|python3?|perl|ruby|node|xargs|ssh)([^[:alnum:]_-]|$)'
# A cluster that may end in env's -S, loosely, where a match only decides how a
# command is read: the screen's opening tests and its quoted-redirect test.
RE_MC_SPLIT_S='-[A-Za-z]*S'
# env, past its options and the values -u, -C, -a and BSD's -P, -L and -U take
# (and --unset, --chdir and --argv0 in any prefix), at its first cluster
# reaching -S before another value letter, or at --split-string= in any prefix,
# with the string glued on (env -Scp, env -iS'tee f', env --split-string=vi):
# the string runs as a command (mc_env_split). The bracket before that S is
# any letter or digit but env's value letters, uCSaPLU; keep them in step with
# mc_env_glued_s and mc_wrap_opt_value's env row.
RE_MC_ENV_SPLIT='(^|[^[:alnum:]_.-])[Ee][Nn][Vv](([[:space:]]+(-[^uCSaPLU[:space:]-]*[uCaPLU][[:space:]]+[^[:space:];&|]+|--(u|c|a)[a-z0-9-]*[[:space:]]+[^[:space:];&|]+|-[^uCSaPLU[:space:]-]*([uCaPLU][^[:space:]]*)?|--[^s[:space:]][^[:space:]]*|--s[^=[:space:]]*))*)[[:space:]]+(-[ABD-KMNOQRTV-Zb-tv-z0-9]*S|--s(p(l(i(t(-(s(t(r(i(ng?)?)?)?)?)?)?)?)?)?)?=)[^[:space:]]'
# A write verb in unparsed text; sed counts only with an in-place flag.
RE_MC_WRITE_VERB='(^|[^[:alnum:]_.-])((g?(cp|mv|install|ln|tee|dd|rsync|truncate)([^[:alnum:]_-]|$))|(g?sed[^;&|]*[[:space:]]-([A-Za-z]*i|-in-place)))'
# A construct that can rebind a variable the screen is trusting.
RE_MC_REBIND='(^|[^[:alnum:]_])(eval|printf[[:space:]]+-v|declare|typeset|local|read|mapfile|readarray|unset|source|export[[:space:]]+-n)([^[:alnum:]_]|$)|\$\{!'
MC_SETTINGS_DENY='mission control writes no settings or configuration file, and this command names one, or could through an expansion, in a form that is not a plain read - refusing. Read it with a plain reader such as cat, grep or jq, and hand a settings change to the operator ready to apply.'
MC_LINK_DENY='mission control writes no settings or configuration file, and this command writes to a path that leads to one on disk (through a link, a dot-dot step, a directory change, or a copy, move or link the same command makes), copies a tree into one already there, or writes where the guard cannot follow - refusing (fail closed). Write to a plain, fully spelled path outside every settings directory, in a command of its own, and hand a settings change to the operator ready to apply.'
MC_LINKMAKE_DENY='mission control writes no settings or configuration file, and this command makes a link into a settings directory or to an MCP server list, or to a path the guard cannot follow - refusing (fail closed): a write through that link would land there under a plain name. Read posture files where they are, and hand a settings change to the operator ready to apply.'
# One command's on-disk follows; past the bound the screen refuses rather
# than run past the hook's own time limit.
readonly MC_FOLLOW_MAX=1024
MC_BASES=()
MC_BASES_OK=0
MC_REFUSAL=$MC_SETTINGS_DENY
MC_FOLLOWS=0
MC_PD_KEY=''
MC_PD_VAL=''
MC_PHYS=''
MC_PHYS_MISSING=0
MC_COPYISH=0
MC_MISS=()
MC_DESTS=()
MC_SEG=-1
MC_NODOC=''
MC_HOME_REBOUND=0
MC_TMP_REBOUND=0
# Verbs that copy, move, link or unpack: in their command, a path that does
# not exist yet may become a link before a write lands on it.
RE_MC_COPYISH='(^|[^[:alnum:]_.-])(g?(cp|mv|ln|link|rsync|tar)|bsdtar|unzip|cpio|pax)([^[:alnum:]_-]|$)'
# Command words that run the next word as the command, whose options
# mc_unwrap can skip.
RE_MC_WRAPPER='^(env|nice|nohup|setsid|timeout|stdbuf|time|command|builtin|exec|sudo|doas|busybox|xargs)$'
# Command words that run other text as a command, however they spell it: the
# shells, eval and the builtins that store a command, and wrappers. Keep
# RE_MC_WRAPPER a subset of it.
RE_MC_RUNNER='^(env|sudo|doas|xargs|nohup|nice|ionice|timeout|gtimeout|stdbuf|setsid|chronic|exec|command|builtin|time|watch|flock|unbuffer|caffeinate|strace|ltrace|chroot|unshare|systemd-run|fakeroot|parallel|find|script|ssh|tmux|screen|source|\.|make|python.*|perl|ruby|node|awk|gawk|mawk|nawk|taskset|chrt|bash|sh|zsh|dash|ksh|mksh|fish|busybox|su|runuser|eval|trap|alias|mapfile|readarray|complete|bind|setpriv|nsenter|bwrap|sg|entr|rlwrap|pkexec|at|batch)$'
# A runner opening a statement, past assignments, loop or condition keywords
# and a directory prefix.
RE_MC_RUNNER_CMD=${RE_MC_RUNNER#^}
RE_MC_RUNNER_CMD='(^|[;&|(){}!]|'$'\n'')[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|then|do|else|elif|if|while|until|!)[[:space:]]+)*([^[:space:];&|()]*/)?'${RE_MC_RUNNER_CMD%$}'([[:space:]]|$)'
# A write verb as a word. Keep it in step with mc_settings_screen's verb
# dispatch: a verb missing here is screened bare but not behind a runner. The
# in-place editors (mc_inplace_targets) have their own text form,
# RE_MC_INPLACE_*, kept in step with that parser's verbs.
RE_MC_WRITE_WORDS='(^|[^[:alnum:]_.-])(g?(cp|mv|install|ln|link|tee|dd|rsync|truncate|sed|tar)|sort|c[u]rl|w[g]et|unzip)([^[:alnum:]_-]|$)'
# The same verbs glued to a cluster that may end in env's -S, for the opening
# test alone; keep the list in step with RE_MC_WRITE_WORDS.
RE_MC_SPLIT_WORDS=$RE_MC_SPLIT_S'(g?(cp|mv|install|ln|link|tee|dd|rsync|truncate|sed|tar)|sort|c[u]rl|w[g]et|unzip)'
# The same verbs as whole words among a runner's text: a script or file named
# after a verb (install.sh, sort.py) is no verb.
# shellcheck disable=SC2016 # a regex; the backquote is literal
RE_MC_RUNNER_WORDS='(^|[[:space:];&|(`{=/])(g?(cp|mv|install|ln|link|tee|dd|rsync|truncate|sed|tar)|sort|c[u]rl|w[g]et|unzip)([[:space:];&|)`}]|$)'
MC_UNPARSED_DENY='mission control writes no settings or configuration file, and this command runs a write verb or writer in text the guard cannot parse (a command substitution, say), so it cannot read the target - refusing (fail closed). Run the write in a command of its own, with no substitution.'
MC_WRAPPED_DENY='mission control writes no settings or configuration file, and this command hands a write verb to another command (behind a wrapper, xargs, a shell or find) whose targets the guard cannot read - refusing (fail closed). Run the write verb on its own with its target spelled out.'
MC_REPO_DENY='mission control edits no repository, and this command writes a path that lies inside one (read as written and followed on disk, from every directory the command may run in); every change goes through a session it dispatches.'
MC_REPO_WRAPPED_DENY='mission control edits no repository, and this command runs an in-place editor (perl -i, ruby -i, awk with the inplace extension, ed, ex or vi) behind another command (xargs, find, a shell, eval, or a runner such as flock or ssh), in a here-document or here-string a shell reads, or in text the guard cannot parse, so it cannot read the files it rewrites - refusing (fail closed). Run the editor as its own command with its files spelled out; every repository change goes through a session it dispatches.'
# An in-place editor run in text: its name opening a statement (past
# assignments, keywords, a wrapper and its options, and a directory prefix),
# so a word that is only an argument (grep ex, find -name vi) is none. perl or
# ruby with a switch cluster reaching i past flag letters only (and ruby's -K
# with its one code character), awk or gawk
# including the inplace extension, and the line editors and vi, whose every
# file operand is opened for writing. The name is matched in any letter case,
# perl's and ruby's i in their own (it is no I). A closing parenthesis or
# backquote opens no statement, so the word after one is an argument, save in
# text holding a case statement (mc_inplace_text). An opaque runner opening a
# statement puts the tool at any of its later words (RE_MC_INPLACE_OPAQUE).
# shellcheck disable=SC2016 # a regex; the backquote is literal
RE_MC_INPLACE_LEAD='(^|[;&|({]|'$'\n''|(^|[[:space:]=])`|[[:space:]]-(exec|execdir|ok|okdir)[[:space:]])[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|then|do|else|elif|if|while|until|!|eval|env|nice|nohup|timeout|stdbuf|setsid|sudo|doas|exec|command|builtin|time|xargs|busybox|-[^[:space:]]*|[0-9][^[:space:]]*)[[:space:]]+)*([^[:space:];&|()]*/)?'
# The tool as any word, for the words a runner may run as a command whose
# place among them the guard cannot tell (flock <lock> <command>, ssh <host>).
RE_MC_INPLACE_WORD_LEAD='(^|[[:space:]])([^[:space:]]*/)?'
# The words between a tool and its in-place switch, within one statement (a
# line break ends one).
RE_MC_INPLACE_SPAN='[[:blank:]]+([^;&|'$'\n'']*[[:blank:]])?'
# perl's and ruby's switches end at their first other word, so a run whose
# first word is no switch (perl script.pl -i) is no in-place run; past a first
# switch any words may stand before the i cluster, since a switch's value
# (-I lib, -e 1) is a word of its own (mc_ipt_perl parses the rest).
RE_MC_INPLACE_PERL_TOOL='([Pp][Ee][Rr][Ll]|[Rr][Uu][Bb][Yy])[0-9.]*[[:blank:]]+-([^;&|'$'\n'']*[[:blank:]]-)?([0-9acdfgnpsStTuUvwWXyhl]|K[^[:space:];&|])*i'
# gawk's flags that take no value, which a cluster may hold before -i, -l,
# -E, -f or -W (-bi inplace).
RE_MC_AWK_FLAGS='[bcCghIkMnNOPrsStV]*'
RE_MC_INPLACE_AWK_TOOL='(awk|gawk[0-9.-]*)'$RE_MC_INPLACE_SPAN'(-'$RE_MC_AWK_FLAGS'[ilE][[:space:]]*|(--|-'$RE_MC_AWK_FLAGS'W[[:space:]]*)(i|lo|e|fil)[a-z]*[=[:space:]][[:space:]]*|-'$RE_MC_AWK_FLAGS'f[[:space:]]*)([^[:space:];&|]*/)?inplace([.]awk|[.]so)?([[:space:];&|)]|$)'
# Program text including the extension, anywhere after the tool: the program's
# own semicolons and line breaks end no statement of the shell's, and its text
# may open a word (--source=, -e) rather than follow a blank.
RE_MC_INPLACE_AWK_INCLUDE='(awk|gawk[0-9.-]*)[[:blank:]].*@(include|load)[[:space:]]*([^[:space:];&|]*/)?inplace([.]awk|[.]so)?([^[:alnum:]_.-]|$)'
# vim's names: the g, r and e prefixes, the diff and x suffixes, and a
# distribution's vim.<build>. Keep in step with mc_inplace_targets.
RE_MC_VIM_NAMES='vi|vimx?|vim[.][a-z0-9]+|view|vimdiff|gvimx?|gvim[.][a-z0-9]+|gview|gvimdiff|rvim|rview|rgvim|rgview|evim|eview|nvim'
# shellcheck disable=SC2016 # a regex; the backquote is literal
RE_MC_INPLACE_EDITOR_TOOL='(r?ed|ex|'$RE_MC_VIM_NAMES')([[:space:];&|)`}]|$)'
# The same tools named anywhere, as a word: the screen's opening test, which
# only decides whether a command is parsed at all (a shell's command string
# runs a tool its own words never put in command position).
RE_MC_INPLACE_NAMES='(^|[^[:alnum:]_.-]|'$RE_MC_SPLIT_S')((perl|ruby)[0-9.]*|awk|gawk[0-9.-]*|g?sed|r?ed|ex|'$RE_MC_VIM_NAMES')([^[:alnum:]_-]|$)'
# Runners that run their later words as a command, past options and values the
# guard does not read (mc_unwrap reads RE_MC_WRAPPER's); the shells, the
# interpreters, find, xargs and eval are read their own ways. Every name here
# enters the runner check, RE_MC_RUNNER listing it or not.
# RE_MC_OWN_NAMES holds planwright's own (mc_launch_line reads one of them).
RE_MC_OWN_NAMES='(full-suite-run|fleet-dispatch-env|detached-run|bounded-run|compute-route)[.]sh'
RE_MC_OPAQUE_NAMES='ionice|gtimeout|chronic|watch|flock|unbuffer|caffeinate|strace|ltrace|chroot|unshare|systemd-run|fakeroot|parallel|script|ssh|tmux|screen|taskset|chrt|su|runuser|setpriv|nsenter|bwrap|sg|entr|rlwrap|pkexec|at|batch|numactl|prlimit|setarch|linux32|linux64|faketime|xvfb-run|dbus-run-session|firejail|cpulimit|cgexec|choom|runcon|sshpass|'$RE_MC_OWN_NAMES
RE_MC_OPAQUE_RUNNER='^('$RE_MC_OPAQUE_NAMES')$'
# An opaque runner opening a statement, past its words: the tool after it may
# be any of them.
RE_MC_INPLACE_OPAQUE='('$RE_MC_OPAQUE_NAMES')'$RE_MC_INPLACE_SPAN'([^[:space:]]*/)?'
# The hop bound for one link chain.
readonly MC_HOP_MAX=40

# mc_settings_named <text> — 0 at the mission-control tier when the text,
# with its quote and escape characters removed, names a posture file.
mc_settings_named() {
  [ "${TIER:-}" = mission-control ] || return 1
  local t=${1//[\"\'\\]/} rc=1
  shopt -s nocasematch
  [[ $t =~ $RE_MC_POSTURE_NAME ]] && rc=0
  shopt -u nocasematch
  return "$rc"
}

# mc_posture_word <word> — 0 when the word names a posture file or lies under
# a posture directory, or reaches one through a dot-dot component.
mc_posture_word() {
  local t=${1//[\"\'\\]/} rc=1
  shopt -s nocasematch
  if [[ $t =~ $RE_MC_POSTURE_NAME ]] || [[ $t =~ $RE_MC_POSTURE_REL_DIR ]] || [[ $t =~ $RE_MC_INSTRUCTIONS_NAME ]]; then
    rc=0
  elif [[ $t == *.c[l]aude* && ($t == *'/../'* || $t == *'/..') ]]; then
    rc=0
  fi
  shopt -u nocasematch
  return "$rc"
}

# mc_expands <word> — 0 when the word carries a shell expansion, glob or brace.
mc_expands() {
  case $1 in
    *'$'* | *'`'* | *'*'* | *'?'* | *'['* | *'{'* | *'@('* | *'+('* | *'!('*) return 0 ;;
  esac
  return 1
}

# mc_scratch_var <name> — 0 when the command assigns the variable exactly once,
# before any use, from a fresh mktemp -d or a literal scratch path, and
# changes it no other way. What a variable held in an earlier call is out of a
# text screen's sight, so it earns no trust.
mc_scratch_var() {
  local n=$1 t=${MC_CMD//[\"\'\\]/} re_asg re_other re_plus re_use before rest val
  [[ $n =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  re_asg="(^|[^[:alnum:]_])$n="
  re_other="(read|for|local|declare|typeset|mapfile|readarray|unset|printf[[:space:]]+-v)[^;&|]*[^[:alnum:]_]$n([^[:alnum:]_]|\$)"
  re_plus="(^|[^[:alnum:]_])${n}[+]="
  [[ $t =~ $re_other || $t =~ $RE_MC_REBIND || $t =~ $re_plus ]] && return 1
  [[ $t =~ $re_asg ]] || return 1
  before=${t%%"${BASH_REMATCH[0]}"*}
  rest=${t#*"${BASH_REMATCH[0]}"}
  [[ $rest =~ $re_asg ]] && return 1
  # shellcheck disable=SC2016 # a regex
  re_use='(^|[^[:alnum:]_])\$(\{'$n'\}|'$n'([^[:alnum:]_]|$))'
  [[ $before =~ $re_use ]] && return 1
  # shellcheck disable=SC2016 # literal patterns
  case $rest in
    '$(mktemp -d)'* | '`mktemp -d`'*) return 0 ;;
  esac
  val=${rest%%[[:space:];&|)]*}
  case $val in *..* | *.c[l]aude* | *.mcp*) return 1 ;; esac
  [[ $val =~ ^(/tmp/claude-|/tmp/planwright-)[A-Za-z0-9._/-]*$ || $val =~ ^\$TMPDIR(/[A-Za-z0-9._/-]*)?$ ]]
}

# mc_installed_root_re — the installed root's path prefix, under the user's own
# home only: a look-alike path elsewhere (a scratch directory the session can
# write) is no installed script. Sets MC_ROOT_RE, 1 when HOME is unusable.
mc_installed_root_re() {
  local h=${HOME:-}
  case $h in /?*) ;; *) return 1 ;; esac
  MC_ROOT_RE=${h//[^A-Za-z0-9_\/-]/.}'/\.c[l]aude/plugins/cache/planwright/planwright/[0-9][A-Za-z0-9._+-]*/'
}

# mc_installed_script <path> — 0 when the path is a planwright script at the
# installed root: the session's own tooling, which a read of a configuration
# file may name.
mc_installed_script() {
  mc_installed_root_re || return 1
  [[ $1 =~ ^$MC_ROOT_RE'scripts/'[A-Za-z0-9._-]+\.sh$ ]]
}

# mc_one_word <index> — 0 when the shell hands on that word of SW as exactly
# one word.
mc_one_word() {
  [ "${SWS[$1]:-1}" = 0 ] || return 1
  case ${SW[$1]} in *'$'*[@\(=]*) return 1 ;; esac
}

# mc_launch_line <index> — 0 when the words of SW from <index> are
# fleet-dispatch-env.sh, its own options and claude, by name or by absolute
# path: what follows is claude's to read, a prompt or a profile, and no
# command. An option's value must be one word (mc_one_word).
mc_launch_line() {
  local k=$(($1 + 1)) n=${#SW[@]}
  [ "$1" -lt "$n" ] || return 1
  case ${SW[$1]##*/} in fleet-dispatch-env.sh) ;; *) return 1 ;; esac
  while [ "$k" -lt "$n" ]; do
    case ${SW[$k]} in
      --check | --emit-launch) k=$((k + 1)) ;;
      --launch-token | --root | --fleet-home | --spec-root | --session-record | --tmpdir | --inbound)
        mc_one_word $((k + 1)) || return 1
        k=$((k + 2))
        ;;
      --identity)
        mc_one_word $((k + 1)) && mc_one_word $((k + 2)) || return 1
        k=$((k + 3))
        ;;
      *) break ;;
    esac
  done
  mc_one_word "$k" && [[ ${SW[$k]} =~ ^(/(.*/)?)?claude$ ]]
}

# mc_shell_runs_own <index> — 0 when the file a shell runs or sources, the
# first word of SW from <index> on that is no option of the shell's or an
# option's value, is one of planwright's scripts that run what they are given,
# a claude launch aside.
mc_shell_runs_own() {
  local k=$1
  while [ "$k" -lt "${#SW[@]}" ]; do
    case ${SW[$k]} in
      --rcfile | --init-file | -[oO] | +[oO] | -[!-]*[oO] | +*[oO]) k=$((k + 2)) ;;
      -* | +*) k=$((k + 1)) ;;
      *) break ;;
    esac
  done
  [ "$k" -lt "${#SW[@]}" ] || return 1
  lc "${SW[$k]//[\"\'\\]/}"
  [[ ${LC##*/} =~ ^$RE_MC_OWN_NAMES$ ]] && ! mc_launch_line "$k"
}

# mc_literal_var <name> — 0, with the value in MC_VAR_VAL, when the command
# assigns the variable exactly once, as a plain literal that opens a statement
# of its own (after the start, a semicolon or a newline: never after && or in a
# group, where it may not run) and ends it, before any use, and changes it no
# other way. What a variable held in an earlier call is out of a text
# screen's sight, so it earns no trust.
mc_literal_var() {
  local n=$1 t=${MC_CMD//[\"\'\\]/} re_asg re_other re_plus re_use re_param before rest val tail
  MC_VAR_VAL=''
  [[ $n =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  re_asg="(^|[^[:alnum:]_])$n="
  re_other="(read|for|local|declare|typeset|mapfile|readarray|unset|printf[[:space:]]+-v)[^;&|]*[^[:alnum:]_]$n([^[:alnum:]_]|\$)"
  re_plus="(^|[^[:alnum:]_])${n}[+]="
  re_param="[\$][{]${n}[:]?[=]"
  [[ $t =~ $re_other || $t =~ $RE_MC_REBIND || $t =~ $re_plus || $t =~ $re_param ]] && return 1
  [[ $t =~ $re_asg ]] || return 1
  before=${t%%"${BASH_REMATCH[0]}"*}
  rest=${t#*"${BASH_REMATCH[0]}"}
  [[ $rest =~ $re_asg ]] && return 1
  # shellcheck disable=SC2016 # a regex
  re_use='(^|[^[:alnum:]_])\$(\{'$n'\}|'$n'([^[:alnum:]_]|$))'
  [[ $before =~ $re_use ]] && return 1
  case $before in
    '' | *';' | *$'\n') ;;
    *)
      # Allow the `export ` form and spaces after a separator.
      before=${before%"${before##*[![:blank:]]}"}
      case $before in '' | *';' | *$'\n' | *'; export' | *$'\n'export) ;; *) return 1 ;; esac
      ;;
  esac
  val=${rest%%[[:space:];&|)]*}
  tail=${rest#"$val"}
  tail=${tail#"${tail%%[![:blank:]]*}"}
  case $tail in ';'* | $'\n'* | '&&'*) ;; *) return 1 ;; esac
  [[ $val =~ ^[A-Za-z0-9_./+:@%,=-]+$ && $val != *..* ]] || return 1
  MC_VAR_VAL=$val
  return 0
}

# mc_resolve_word <word> — rewrites a word that starts with a variable the
# command assigned a plain literal into MC_RW, 0 when it did so. Any other
# word, or an unresolvable variable, leaves MC_RW the word itself, status 1.
mc_resolve_word() {
  MC_RW=$1
  [[ $1 =~ ^\$(\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))(/.*)?$ ]] || return 1
  local name=${BASH_REMATCH[2]}${BASH_REMATCH[3]} rest=${BASH_REMATCH[4]}
  mc_literal_var "$name" || return 1
  MC_RW=$MC_VAR_VAL$rest
  return 0
}

# mc_data_target <word> — 0 when an expanding write target still sits in a
# data place: the harness scratch (never reaching a .claude or .mcp name), or a
# project memory or task folder, with no dot-dot component.
mc_data_target() {
  local t=${1//[\"\'\\]/}
  case $t in *'..'*) return 1 ;; esac
  if [[ $t =~ $RE_MC_DATA_SCRATCH ]]; then
    case ${t#"${BASH_REMATCH[0]}"} in *.c[l]aude* | *.mcp*) return 1 ;; esac
    return 0
  fi
  if [[ $t =~ $RE_MC_DATA_SCRATCHVAR ]]; then
    case $t in *.c[l]aude* | *.mcp*) return 1 ;; esac
    mc_scratch_var "${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
    return
  fi
  [[ $t =~ $RE_MC_DATA_MEMORY ]]
}

# mc_phys_dir <existing directory> — its physical path, in MC_PD_VAL. The last
# answer is kept: most targets of one command share a directory, and each
# answer costs a process.
mc_phys_dir() {
  [ -z "$MC_PD_KEY" ] || [ "$1" != "$MC_PD_KEY" ] || return 0
  local v
  # The trailing x keeps a newline that ends the name.
  v=$(cd -P -- "$1" 2>/dev/null && pwd && printf x) || return 1
  v=${v%x}
  MC_PD_KEY=$1 MC_PD_VAL=${v%"$NL"}
}

# mc_resolve_path <absolute path> — the path as the kernel reaches it, in
# MC_PHYS: the existing directories resolved physically and a link at the end
# followed hop by hop, a missing remainder kept as written. Returns 1 when it
# cannot be followed: an unreadable or dangling middle link, a . or .. below a
# missing directory, a path through /proc or /dev/fd (which this process would
# answer for itself), a chain past MC_HOP_MAX, more follows than
# MC_FOLLOW_MAX, or the guard's deadline near. MC_PHYS_MISSING: 0 the path
# exists, 1 only its last component is missing, 2 a directory above it is
# missing too. The last path followed is kept: the posture and repository
# screens follow each target in turn, and the disk stands still between them.
MC_RP_KEY=''
MC_RP_PHYS=''
MC_RP_MISSING=0
mc_resolve_path() {
  if [ -n "$MC_RP_KEY" ] && [ "$1" = "$MC_RP_KEY" ]; then
    MC_PHYS=$MC_RP_PHYS MC_PHYS_MISSING=$MC_RP_MISSING
    return 0
  fi
  mc_resolve_path_walk "$1" || return 1
  MC_RP_KEY=$1 MC_RP_PHYS=$MC_PHYS MC_RP_MISSING=$MC_PHYS_MISSING
}

mc_resolve_path_walk() {
  local p=$1 n=0 dir leaf d rest phys tgt
  MC_PHYS_MISSING=0
  MC_FOLLOWS=$((MC_FOLLOWS + 1))
  [ "$MC_FOLLOWS" -le "$MC_FOLLOW_MAX" ] || return 1
  [ "$SECONDS" -lt $((OVERALL_DEADLINE - 10)) ] || return 1
  while [ "$n" -lt "$MC_HOP_MAX" ]; do
    n=$((n + 1))
    case $p in /*) ;; *) return 1 ;; esac
    while :; do
      case $p in
        *//*) p=${p//\/\//\/} ;;
        *) break ;;
      esac
    done
    case $p in /proc | /proc/* | /dev/fd | /dev/fd/*) return 1 ;; esac
    [ "$p" = / ] || p=${p%/}
    if [ "$p" = / ]; then
      MC_PHYS=/
      return 0
    fi
    leaf=${p##*/}
    dir=${p%/*}
    [ -n "$dir" ] || dir=/
    d=$dir
    while [ ! -d "$d" ]; do
      # A dangling link above the leaf names a directory the command could make.
      [ ! -L "$d" ] || return 1
      d=${d%/*}
      [ -n "$d" ] || d=/
    done
    mc_phys_dir "$d" || return 1
    phys=$MC_PD_VAL
    case $phys in /proc | /proc/* | /dev/fd | /dev/fd/*) return 1 ;; esac
    rest=''
    [ "$d" = "$dir" ] || rest=${dir#"${d%/}"}
    if [ -n "$rest" ]; then
      case "$rest/$leaf/" in */./* | */../*) return 1 ;; esac
      MC_PHYS=${phys%/}$rest/$leaf
      MC_PHYS_MISSING=2
      return 0
    fi
    case $leaf in
      . | ..)
        mc_phys_dir "${phys%/}/$leaf" || return 1
        MC_PHYS=$MC_PD_VAL
        return 0
        ;;
    esac
    if [ -L "${phys%/}/$leaf" ]; then
      tgt=$(readlink "${phys%/}/$leaf" 2>/dev/null && printf x) || return 1
      tgt=${tgt%x}
      tgt=${tgt%"$NL"}
      [ -n "$tgt" ] || return 1
      case $tgt in /*) p=$tgt ;; *) p=${phys%/}/$tgt ;; esac
      continue
    fi
    [ -e "${phys%/}/$leaf" ] || MC_PHYS_MISSING=1
    MC_PHYS=${phys%/}/$leaf
    return 0
  done
  return 1
}

# mc_phys_posture <absolute path> — 0 when the path, followed on disk, is a
# posture file, lies under a posture directory, is a .claude directory itself,
# or cannot be followed.
mc_phys_posture() {
  local rc=1
  mc_resolve_path "$1" || return 0
  mc_posture_word "$MC_PHYS" && return 0
  shopt -s nocasematch
  [[ $MC_PHYS == */.c[l]aude ]] && rc=0
  shopt -u nocasematch
  return "$rc"
}

# mc_target_posture <absolute path> <role> — mc_phys_posture, recording for
# mc_copy_hazard. <role> is 1 for a write that opens the path (a redirect,
# tee), 0 for the destination of a copy verb that can make a link (kept in
# MC_DESTS with MC_SEG), 3 for a copy verb's plain destination, 2 for a copy
# verb's source, which it only reads. Kept in MC_MISS: an opened path whose
# last component is missing, and any path but a source with a missing
# directory above it.
mc_target_posture() {
  mc_phys_posture "$1" && return 0
  [ "$2" != 0 ] || MC_DESTS[${#MC_DESTS[@]}]=$MC_SEG$TAB$MC_PHYS
  if { [ "$MC_PHYS_MISSING" = 2 ] && [ "$2" != 2 ]; } || { [ "$MC_PHYS_MISSING" = 1 ] && [ "$2" = 1 ]; }; then
    MC_MISS[${#MC_MISS[@]}]=$MC_SEG$TAB$MC_PHYS
  fi
  return 1
}

# mc_copy_hazard <parsed> — refuse a write to a path not there yet that a copy,
# move, link or unpack elsewhere in the command lands at or above: that verb
# could make it a link first. Unparsed (<parsed> 0), the destinations are
# unknown, so any such write in a command with one of those verbs refuses.
mc_copy_hazard() {
  local i=0 j m d
  [ "${#MC_MISS[@]}" -gt 0 ] || return 0
  if [ "$1" = 0 ]; then
    [ "$MC_COPYISH" = 0 ] || emit_deny "$MC_LINK_DENY"
    return 0
  fi
  while [ "$i" -lt "${#MC_MISS[@]}" ]; do
    m=${MC_MISS[$i]}
    i=$((i + 1))
    j=0
    while [ "$j" -lt "${#MC_DESTS[@]}" ]; do
      d=${MC_DESTS[$j]}
      j=$((j + 1))
      [ "${m%%"$TAB"*}" != "${d%%"$TAB"*}" ] || continue
      case ${m#*"$TAB"} in
        "${d#*"$TAB"}" | "${d#*"$TAB"}"/*) emit_deny "$MC_LINK_DENY" ;;
      esac
    done
  done
  return 0
}

# mc_tilde <word> — the word with a leading ~ or ~/ made the home directory, in
# MC_TW; 1 for a ~user, ~+ or ~- form, a home the guard cannot place, or one
# the command reassigns.
mc_tilde() {
  MC_TW=$1
  # shellcheck disable=SC2088 # a literal ~ is the pattern
  case $1 in
    '~' | '~/'*)
      [ "$MC_HOME_REBOUND" = 0 ] || return 1
      case ${HOME:-} in /?*) ;; *) return 1 ;; esac
      MC_TW=$HOME${1#'~'}
      ;;
    '~'*) return 1 ;;
  esac
  return 0
}

# mc_word_cut <word> — 0 when the word ends inside a quote or on an escape, so
# a scan stopped it short of what the shell opens.
mc_word_cut() {
  local w=$1 i=0 n=${#1} c q=''
  while [ "$i" -lt "$n" ]; do
    c=${w:$i:1}
    i=$((i + 1))
    if [ "$q" = '"' ]; then
      case $c in
        \\) i=$((i + 1)) ;;
        '"') q='' ;;
      esac
      continue
    fi
    if [ "$q" = "'" ]; then
      [ "$c" != "'" ] || q=''
      continue
    fi
    case $c in
      \\)
        [ "$i" -lt "$n" ] || return 0
        i=$((i + 1))
        ;;
      '"' | "'") q=$c ;;
    esac
  done
  [ -n "$q" ]
}

# mc_reaches_posture <literal word> <role> — 0 when the write target,
# followed on disk from every directory the command may run it in
# (mc_rel_bases), reaches posture (mc_target_posture) or cannot be followed.
mc_reaches_posture() {
  local w=${1//[\"\'\\]/} b
  case $w in /dev/null | /dev/stdout | /dev/stderr | /dev/tty) return 1 ;; esac
  mc_tilde "$w" || return 0
  w=$MC_TW
  case $w in
    /*)
      mc_target_posture "$w" "$2"
      return
      ;;
  esac
  [ "$MC_BASES_OK" = 1 ] || return 0
  for b in ${MC_BASES[@]+"${MC_BASES[@]}"}; do
    mc_target_posture "${b%/}/$w" "$2" && return 0
  done
  return 1
}

# mc_repo_ancestor <absolute directory> — 0 when the directory or an ancestor
# is a git work tree (it holds a .git entry) or a bare repository (HEAD,
# objects and refs), or the path is not absolute.
mc_repo_ancestor() {
  local d=$1
  case $d in /*) ;; *) return 0 ;; esac
  while :; do
    if [ -e "$d/.git" ] || { [ -f "$d/HEAD" ] && [ -d "$d/objects" ] && [ -d "$d/refs" ]; }; then
      return 0
    fi
    [ "$d" != / ] || return 1
    d=${d%/*}
    [ -n "$d" ] || d=/
  done
}

# mc_repo_path <absolute path> — 0 when a write to the path lands inside a
# repository: the path as written or as followed on disk (mc_resolve_path) is
# one, or lies in one, or it cannot be followed. A directory is the place a
# copy lands in, so the walk starts at it; a file's starts at its parent.
mc_repo_path() {
  local d=$1
  case $d in /*) ;; *) return 0 ;; esac
  [ -d "$d" ] || d=${d%/*}
  mc_repo_ancestor "${d:-/}" && return 0
  mc_resolve_path "$1" || return 0
  d=$MC_PHYS
  [ -d "$d" ] || d=${d%/*}
  mc_repo_ancestor "${d:-/}"
}

# mc_reaches_repo <literal word> — mc_repo_path for a write target, from every
# directory the command may write it from (MC_REPO_BASES).
mc_reaches_repo() {
  local w=${1//[\"\'\\]/} b
  case $w in /dev/null | /dev/stdout | /dev/stderr | /dev/tty) return 1 ;; esac
  mc_tilde "$w" || return 0
  w=$MC_TW
  case $w in
    /*)
      mc_repo_path "$w"
      return
      ;;
  esac
  [ "$MC_BASES_OK" = 1 ] || return 0
  for b in ${MC_REPO_BASES[@]+"${MC_REPO_BASES[@]}"}; do
    mc_repo_path "${b%/}/$w" && return 0
  done
  return 1
}

# mc_runnable_text <text> — the text with what the shell only hands on as data
# blanked, in MC_RT: a single-quoted span, and a double-quoted span bar the
# command substitutions inside it, which run. For text no shell or runner is
# handed (mc_inplace_unparsed), so quoted prose is no command.
mc_runnable_text() {
  local s=$1 out='' c i=0 n=${#1} q='' depth=0 seg
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    i=$((i + 1))
    if [ "$depth" -gt 0 ]; then
      out+=$c
      case $c in
        '(') depth=$((depth + 1)) ;;
        ')') depth=$((depth - 1)) ;;
      esac
      continue
    fi
    if [ "$q" = "'" ]; then
      [ "$c" != "'" ] || q=''
      out+=' '
      continue
    fi
    if [ "$q" = '"' ]; then
      case $c in
        '"') q='' ;;
        \\) i=$((i + 1)) ;;
        '$')
          if [ "${s:$i:1}" = '(' ]; then
            # shellcheck disable=SC2016 # the literal $( is the text kept
            out+='$('
            i=$((i + 1))
            depth=1
            continue
          fi
          ;;
        '`')
          # A backquoted substitution runs too, up to its closing backquote.
          seg=${s:$i}
          seg=${seg%%\`*}
          out+="\`$seg\`"
          i=$((i + ${#seg} + 1))
          continue
          ;;
      esac
      out+=' '
      continue
    fi
    case $c in
      "'" | '"')
        q=$c
        out+=' '
        ;;
      \\)
        out+=$c${s:$i:1}
        i=$((i + 1))
        ;;
      *) out+=$c ;;
    esac
  done
  MC_RT=$out
}

# mc_quote_scan <text> — carry MC_QS, the quote open at the end of the text
# read so far (', " or empty), across the text.
mc_quote_scan() {
  local s=$1 c i=0 n=${#1}
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    i=$((i + 1))
    if [ "$MC_QS" = "'" ]; then
      [ "$c" != "'" ] || MC_QS=''
    elif [ "$MC_QS" = '"' ]; then
      case $c in
        \\) i=$((i + 1)) ;;
        '"') MC_QS='' ;;
      esac
    else
      case $c in
        \\) i=$((i + 1)) ;;
        "'" | '"') MC_QS=$c ;;
      esac
    fi
  done
}

# mc_inplace_unparsed <text> — mc_inplace_text for a whole command text: read
# whole, quotes dropped, where a shell or runner could run quoted text, else
# only the text the shell itself runs (mc_runnable_text).
mc_inplace_unparsed() {
  local rc=1
  # No tool's name anywhere: nothing to read (and no character scan).
  shopt -s nocasematch
  [[ ${1//[\"\'\\]/} =~ $RE_MC_INPLACE_NAMES ]] && rc=0
  shopt -u nocasematch
  [ "$rc" = 0 ] || return 1
  mc_runnable_text "$1"
  # A shell or runner the shell itself runs may run the quoted text too: the
  # whole text is read, and so is each quoted span of more than one word as a
  # command of its own (sh -c 'ed file'). The match is copied out first, since
  # mc_inplace_text's own tests overwrite BASH_REMATCH.
  if [[ $MC_RT =~ $RE_MC_INTERPRETER || $MC_RT =~ $RE_MC_RUNNER_CMD ]]; then
    mc_inplace_text "$1" && return 0
    local s=$1 re="'([^']*)'|\"([^\"]*)\"" m span
    while [[ $s =~ $re ]]; do
      m=${BASH_REMATCH[0]}
      span=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
      s=${s#*"$m"}
      case $span in *[[:space:]]*) ! mc_inplace_text "$span" || return 0 ;; esac
    done
    return 1
  fi
  mc_inplace_text "$MC_RT"
}

# mc_env_split <text> — in MC_ES, the text with each env -S or --split-string=
# string glued on parted off as a statement of its own (RE_MC_ENV_SPLIT); a
# string opening with an option is read as env's again, so a later -S in it is
# found. Callers whose patterns span words read the text as given too, apart:
# a match in quoted data must not cut a write that follows it out of a scan.
# The runner-word scans read the split text alone, as the split only adds
# word boundaries. Run it outside nocasematch: a lowercase s is no -S, and a
# word env does not open is no string of its (git log -Scp). Each match is
# consumed, so the text is scanned once per match; past the bound the screen
# refuses (fail closed).
mc_env_split() {
  local t=$1 out='' m pre n=0
  case $t in *[Ee][Nn][Vv]*[S=]*) ;; *)
    MC_ES=$t
    return 0
    ;;
  esac
  while [[ $t =~ $RE_MC_ENV_SPLIT ]]; do
    n=$((n + 1))
    [ "$n" -le 64 ] || emit_deny "$MC_WRAPPED_DENY"
    m=${BASH_REMATCH[0]}
    pre=${t%%"$m"*}
    out+=$pre${m%?}' ; '
    t=${t:$((${#pre} + ${#m} - 1))}
    case $t in -*) t="env $t" ;; esac
  done
  MC_ES=$out$t
}

# mc_inplace_text <text> [word] — 0 when the text, its quotes and escapes
# dropped, runs an in-place editor (RE_MC_INPLACE_*_TOOL, and
# RE_MC_INPLACE_AWK_INCLUDE for awk program text): in command position
# (RE_MC_INPLACE_LEAD), or with `word` as any word (RE_MC_INPLACE_WORD_LEAD).
# In text holding a case statement a ) can end a pattern before a command, so
# there it opens one.
mc_inplace_text() {
  local t=${1//[\"\'\\]/} rc=1 lead=$RE_MC_INPLACE_LEAD re u
  if [ "${2:-}" = word ]; then
    lead=$RE_MC_INPLACE_WORD_LEAD
  else
    lead="$lead($RE_MC_INPLACE_OPAQUE)?"
  fi
  re='(^|[;&|(){}[:space:]])case[[:space:]]'
  [[ $t =~ $re ]] && t=${t//[)]/;}
  # The text is read as given and, apart, with env's -S strings parted off.
  mc_env_split "$t"
  for u in "$t" "$MC_ES"; do
    re=$lead$RE_MC_INPLACE_PERL_TOOL
    [[ $u =~ $re ]] && return 0
    shopt -s nocasematch
    re=$lead$RE_MC_INPLACE_AWK_TOOL
    [[ $u =~ $re ]] && rc=0
    re=$lead$RE_MC_INPLACE_AWK_INCLUDE
    [[ $u =~ $re ]] && rc=0
    re=$lead$RE_MC_INPLACE_EDITOR_TOOL
    [[ $u =~ $re ]] && rc=0
    shopt -u nocasematch
    [ "$rc" = 1 ] || return 0
  done
  return 1
}

# mc_env_rebound <name> — 0 when the command could rebind the variable, so its
# value here is not the command's: an assignment, a declaring or reading verb
# naming it as a bare word, a ${name:=} default, a nameref declaration (which
# can alias any variable), or an eval or source.
mc_env_rebound() {
  local t=${MC_CMD//[\"\'\\]/} n=$1 re
  re="(^|[^[:alnum:]_])${n}[+]?=|(read|for|declare|typeset|local|export|unset|mapfile|readarray|getopts|printf[[:space:]]+-v)([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+${n}([[:space:]=;&|)]|\$)|[\$][{]${n}[:]?[=]|(^|[;&|(){}]|$NL)[[:space:]]*(eval|source|\.)[[:space:]]|(declare|typeset|local)[[:space:]]+-[A-Za-z]*n"
  [[ $t =~ $re ]]
}

# mc_rel_bases <text> — the directories a relative write target may be opened
# from, in MC_BASES: the payload's cwd and every directory a cd or pushd in
# the text names, the word cd matched anywhere (fail closed). MC_BASES_OK=0
# when one cannot be placed: a missing or malformed cwd, a popd, cd -, an env
# -C, --chdir or -execdir, a statement whose command word is an expansion or
# substitution ($HOME/... aside), a cd whose target is relative,
# expands, carries a . or .. step (bash's cd is logical, this lookup
# physical), sits past a redirect or a line break, or more directories than
# the bound. MC_REPO_BASES is the same list but where a relative write can
# only run after the one cd the command opens with (mc_cd_first).
mc_rel_bases() {
  local t=${1//[\"\'\\]/} cwd re seg w tgt b verb after ncd=0
  MC_BASES=()
  MC_REPO_BASES=()
  MC_BASES_OK=1
  cwd=''
  [ "$P_CWD_TYPE" != string ] || cwd=$P_CWD
  case $cwd in
    /*) MC_BASES[${#MC_BASES[@]}]=$cwd ;;
    *) MC_BASES_OK=0 ;;
  esac
  case $t in *--chdir* | *-execdir*) MC_BASES_OK=0 ;; esac
  [[ $t =~ (^|[^[:alnum:]_.-])env[[:space:]][^\;\&\|]*-[A-Za-z]*C ]] && MC_BASES_OK=0
  # A command word spelled through an expansion, a substitution or $'...'
  # could be a cd; $HOME/... (the guard's own HOME, not one the command
  # rebinds) names a file, never the builtin, but another variable could hold
  # "cd ".
  w=${1//[\"]/}
  if [ "$MC_HOME_REBOUND" = 0 ]; then
    re='(^|[;&|(){}!]|'$NL')([[:space:]]*)\$\{?HOME\}?/'
    while [[ $w =~ $re ]]; do w=${w/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[1]}${BASH_REMATCH[2]}P/"}; done
  fi
  re='(^|[;&|(){}!]|'$NL')[[:space:]]*[$`]'
  [[ $w =~ $re ]] && MC_BASES_OK=0
  re='(^|[^[:alnum:]_./~-])(cd|pushd|popd)([[:space:];&|()<>]|$)'
  while [[ $t =~ $re ]]; do
    verb=${BASH_REMATCH[2]} after=${BASH_REMATCH[3]}
    t=${t#*"${BASH_REMATCH[0]}"}
    ncd=$((ncd + 1))
    if [ "$verb" = popd ]; then
      MC_BASES_OK=0
      continue
    fi
    # A cd ending its line (or its statement) goes home; one before a
    # redirect is not read.
    case $after in
      [[:space:]])
        seg=''
        [ "$after" = "$NL" ] || seg=${t%%[;&|()"$NL"]*}
        ;;
      '<' | '>')
        MC_BASES_OK=0
        continue
        ;;
      *) seg='' ;;
    esac
    case $seg in
      *'<'* | *'>'*)
        MC_BASES_OK=0
        continue
        ;;
    esac
    tgt=''
    for w in $seg; do
      case $w in
        -L | -P | -e | -@ | --) ;;
        *)
          tgt=$w
          break
          ;;
      esac
    done
    [ -n "$tgt" ] || tgt='~'
    if [ "$tgt" = - ] || mc_expands "$tgt" || ! mc_tilde "$tgt"; then
      MC_BASES_OK=0
      continue
    fi
    case "$MC_TW/" in
      /*/./* | /*/../* | /./* | /../*) MC_BASES_OK=0 ;;
      /*)
        for b in ${MC_BASES[@]+"${MC_BASES[@]}"}; do
          [ "$b" != "$MC_TW" ] || continue 2
        done
        MC_BASES[${#MC_BASES[@]}]=$MC_TW
        ;;
      *) MC_BASES_OK=0 ;;
    esac
  done
  [ "${#MC_BASES[@]}" -le 8 ] || MC_BASES_OK=0
  MC_REPO_BASES=(${MC_BASES[@]+"${MC_BASES[@]}"})
  if [ "$MC_BASES_OK" = 1 ] && [ "$ncd" = 1 ] && [ "${#MC_BASES[@]}" = 2 ] && mc_cd_first "$1"; then
    MC_REPO_BASES=("${MC_BASES[1]}")
  fi
  return 0
}

# mc_cd_first <text> — 0 when the command opens with a cd joined to the rest by
# &&, and every later statement is joined the same way (a pipe within one
# aside): nothing after the cd runs unless it moved the shell, so the working
# directory the command started in is no place a relative write lands. Quoted
# text is blanked first; quoted text a scan cannot blank (a quote left open, an
# escape, a # beside quotes) is not read, so the cwd stays a base. The cd and
# its && share a line: a bare cd ending its line is a statement of its own.
mc_cd_first() {
  local b after re
  mc_blank_quotes "$1" all
  b=$MC_BLANKED
  if [ "$b" = "$1" ]; then
    case $1 in *[\"\'\\]*) return 1 ;; esac
  fi
  re='^[[:space:]]*cd[[:blank:]][^;&|<>()`{}'$NL']*&&'
  [[ $b =~ $re ]] || return 1
  after=${b#"${BASH_REMATCH[0]}"}
  # A here-document body dropped before this leaves its closing line break.
  after=${after%"${after##*[![:space:]]}"}
  re='[;()`{}'$NL']|\|\||(^|[^&>])&([^&>]|$)|\$\('
  ! [[ $after =~ $re ]]
}

# mc_data_literal <word> — an expanding data-place target made literal, in
# MC_DL: $TMPDIR from this environment (unset or empty, the shell's empty
# word), a scratch variable from the literal the command assigned it. Returns
# 2 for a scratch variable assigned a fresh mktemp -d (nothing exists under it
# yet), 1 when the target cannot be made literal: it still expands, TMPDIR is
# relative, or the command rebinds TMPDIR (which mktemp reads too).
mc_data_literal() {
  local t=${1//[\"\'\\]/} n re
  # shellcheck disable=SC2016 # literal patterns
  case $t in
    '$TMPDIR/'* | '${TMPDIR}/'*)
      [ "$MC_TMP_REBOUND" = 0 ] || return 1
      case ${TMPDIR-} in '' | /*) ;; *) return 1 ;; esac
      t=${TMPDIR-}/${t#*/}
      ;;
    '$'*)
      [[ $t =~ $RE_MC_DATA_SCRATCHVAR ]] || return 1
      n=${BASH_REMATCH[2]}${BASH_REMATCH[3]}
      if ! mc_literal_var "$n"; then
        [ "$MC_TMP_REBOUND" = 0 ] || return 1
        # shellcheck disable=SC2016 # a regex
        re='(^|[^[:alnum:]_])'$n'=(\$\(mktemp -d\)|`mktemp -d`)'
        [[ ${MC_CMD//[\"\'\\]/} =~ $re ]] && return 2
        return 1
      fi
      t=$MC_VAR_VAL/${t#*/}
      ;;
  esac
  mc_expands "$t" && return 1
  MC_DL=$t
  return 0
}

# --------------------------------------------------------------------------
# Mission control's own stores. A program home (resolved the way
# scripts/mc-program.sh resolves it: the home root, and each program's own
# home) holds the session's knowledge base, logs and handover notes. They are
# data, not posture: a literal path under one is no settings file, and a
# heredoc into one is data for cat alone. The roots come from the program
# reader, read on first need; anything that cannot be read leaves no root, so
# no allowance (fail closed).
MC_STORE_ROOTS=()
MC_STORE_LOADED=0
# The path below a store root, each component with no leading dot, so no
# dot-dot and no .claude or .mcp name.
RE_MC_STORE_TAIL='(/[A-Za-z0-9@%+,=_-][A-Za-z0-9._@%+,=-]*)*/?'

mc_store_add_root() {
  local r=$1
  case $r in /?*) ;; *) return 0 ;; esac
  while [ "$r" != / ] && [ "${r%/}" != "$r" ]; do r=${r%/}; done
  [[ $r =~ ^(/[A-Za-z0-9@%+,=_.-]+)+$ ]] || return 0
  case /$r/ in */../* | */./*) return 0 ;; esac
  mc_posture_word "$r/x" && return 0
  MC_STORE_ROOTS[${#MC_STORE_ROOTS[@]}]=$r
}

mc_store_load() {
  [ "$MC_STORE_LOADED" = 0 ] || return 0
  MC_STORE_LOADED=1
  local out p h rc=0
  [ -n "$GUARD_DIR" ] && [ -r "$GUARD_DIR/mc-program.sh" ] || return 0
  need_timeout
  out=$(cd -- "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null && "$TB" -k 2 "$KNOB_B" /bin/bash "$GUARD_DIR/mc-program.sh" default home 2>/dev/null </dev/null) || return 0
  mc_store_add_root "$out"
  need_timeout
  out=$(cd -- "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null && "$TB" -k 2 "$KNOB_B" /bin/bash "$GUARD_DIR/mc-program.sh" list 2>/dev/null </dev/null) || rc=$?
  [ "$rc" = 0 ] || return 0
  for p in $out; do
    need_timeout
    h=$(cd -- "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null && "$TB" -k 2 "$KNOB_B" /bin/bash "$GUARD_DIR/mc-program.sh" get "$p" home 2>/dev/null </dev/null) || continue
    mc_store_add_root "$h"
  done
  return 0
}

# mc_physical_dir <path> — the deepest existing directory of the path, resolved
# physically, in MC_PHYS_DIR, with the missing remainder in MC_PHYS_REST.
mc_physical_dir() {
  local d=${1%/}
  [ -n "$d" ] || d=/
  while [ ! -d "$d" ]; do
    d=${d%/*}
    [ -n "$d" ] || d=/
  done
  MC_PHYS_DIR=$(cd -P -- "$d" 2>/dev/null && pwd) || return 1
  MC_PHYS_REST=${1#"$d"}
  return 0
}

# mc_store_path <word> — 0 when the word is a plain absolute path inside a
# program home that no link leads out of; 2 when it starts at a home but is
# not that (an expansion, a dot component, a link or a posture name); 1 when it
# is no home path.
mc_store_path() {
  local w=${1//[\"\'\\]/} r rest phys
  case $w in /*) ;; *) return 1 ;; esac
  mc_store_load
  for r in ${MC_STORE_ROOTS[@]+"${MC_STORE_ROOTS[@]}"}; do
    case $w in "$r" | "$r"/*) ;; *) continue ;; esac
    rest=${w#"$r"}
    mc_posture_word "$w" && return 2
    [[ $rest =~ ^$RE_MC_STORE_TAIL$ ]] || return 2
    phys=$(cd -P -- "$r" 2>/dev/null && pwd) || return 2
    [ ! -L "${w%/}" ] || return 2
    mc_physical_dir "$w" || return 2
    case $MC_PHYS_DIR in "$phys" | "$phys"/*) ;; *) return 2 ;; esac
    mc_posture_word "${MC_PHYS_DIR%/}$MC_PHYS_REST" && return 2
    return 0
  done
  return 1
}

# mc_write_via_link <word> — 0 when a plain absolute write target is a link, or
# sits behind one, that leads to a posture file or directory.
mc_write_via_link() {
  local w=${1//[\"\'\\]/}
  case $w in /*) ;; *) return 1 ;; esac
  mc_expands "$w" && return 1
  case $w in *//* | */./* | */../*) return 1 ;; esac
  mc_physical_dir "$w" || return 1
  [ "$MC_PHYS_DIR${MC_PHYS_REST}" != "$w" ] || [ -L "${w%/}" ] || return 1
  if [ -L "${w%/}" ]; then
    # Follow the link chain by hand: readlink -f is not portable.
    local l=$w n=0 tgt
    while [ -L "$l" ] && [ "$n" -lt 20 ]; do
      tgt=$(readlink "$l") || return 0
      case $tgt in /*) l=$tgt ;; *) l=${l%/*}/$tgt ;; esac
      n=$((n + 1))
    done
    [ "$n" -lt 20 ] || return 0
    mc_posture_word "$l" && return 0
    mc_physical_dir "$l" || return 0
    mc_posture_word "${MC_PHYS_DIR%/}$MC_PHYS_REST"
    return
  fi
  mc_posture_word "${MC_PHYS_DIR%/}$MC_PHYS_REST"
}

# mc_doc_quotes_close <text> — 0 when every quote the text opens closes within
# it and no # stands outside one, so a line scan reads its quoting as bash does.
mc_doc_quotes_close() {
  local s=$1 c
  while [ -n "$s" ]; do
    s=${s#"${s%%[\"\'#]*}"}
    c=${s:0:1}
    case $c in
      '') return 0 ;;
      '#') return 1 ;;
    esac
    s=${s:1}
    case $s in *"$c"*) s=${s#*"$c"} ;; *) return 1 ;; esac
  done
  return 0
}

# mc_store_doc_strip <command> — a command whose here-document bodies are data
# for cat alone: each is a quoted-delimiter document handed to a plain cat, and
# every output redirect of the rest of the text lands in a program home or a
# data place (mc_data_target). Sets MC_DOC_T to the command with those
# bodies dropped and returns 0; anything else (a shell run, an unquoted
# delimiter, a redirect elsewhere) returns 1 and the whole text is screened.
mc_store_doc_strip() {
  local t=$1 line out='' chk='' delim='' tabs=0 any=0 d m w q hdr
  local re_open="(^|[^[:alnum:]_.-])cat([[:space:]][^<;&|()\`\$]*)?<<(-?)[[:space:]]*(['\"])([A-Za-z_][A-Za-z0-9_]*)['\"]"
  case $t in *'<<'*) ;; *) return 1 ;; esac
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$delim" ]; then
      m=$line
      [ "$tabs" = 0 ] || m=${m#"${m%%[!"$TAB"]*}"}
      if [ "$m" = "$delim" ]; then
        delim=''
        out+="$line$NL"
      fi
      continue
    fi
    out+="$line$NL"
    # The closing quote must be the opening one: ERE has no back-reference.
    if [[ $line =~ $re_open ]] && [ "${BASH_REMATCH[0]: -1}" = "${BASH_REMATCH[4]}" ]; then
      # The line's only document operator, outside any quote or comment, and
      # a delimiter word that ends at its closing quote; bash reads anything
      # else differently, so the body would not be the one dropped.
      q=${line#*<<}
      case $q in *'<<'*) return 1 ;; esac
      mc_doc_quotes_close "${line%%<<*}" || return 1
      q=${line#*"${BASH_REMATCH[0]}"}
      case ${q:0:1} in '' | ' ' | "$TAB" | ';' | '|' | '&' | '<' | '>' | ')') ;; *) return 1 ;; esac
      mc_doc_quotes_close "$q" || return 1
      delim=${BASH_REMATCH[5]}
      tabs=0
      [ -z "${BASH_REMATCH[3]}" ] || tabs=1
      any=1
      # The line without its document operator, for the command check.
      hdr=${line#*<<}
      hdr=${hdr#*"$delim"}
      chk+="${line%%<<*}${hdr#?}$NL"
    elif [[ $line == *'<<'* ]]; then
      return 1
    else
      mc_doc_quotes_close "$line" || return 1
      chk+="$line$NL"
    fi
  done <<XEOF2
$t
XEOF2
  [ "$any" = 1 ] && [ -z "$delim" ] || return 1
  d=${out%"$NL"}
  [[ $d =~ $RE_MC_INTERPRETER || $d == *\\* ]] && return 1
  d=${d//&>\/dev\/null/}
  d=${d//[0-9]>\/dev\/null/}
  d=${d//>\/dev\/null/}
  d=${d//[0-9]>&[0-9]/}
  d=${d//>|/>}
  mc_doc_rest_safe "$chk" || return 1
  # mc_data_target reads the scratch variable's assignment from MC_CMD.
  MC_CMD=$t
  while [[ $d =~ \>+[[:space:]]*([^[:space:]\;\|\&\<\>]+) ]]; do
    m=${BASH_REMATCH[0]}
    w=${BASH_REMATCH[1]}
    if ! mc_data_target "$w"; then
      mc_store_path "$w" || return 1
    fi
    d=${d#*"$m"}
  done
  MC_DOC_T=${out%"$NL"}
  return 0
}

# mc_doc_rest_safe <text> — 0 when every command of the text, apart from the
# dropped document bodies, is a plain reader or printer, so nothing can run
# what a body wrote: no shell, no source, no substitution (bar the scratch
# directory's mktemp -d), no pipe into anything but a reader. A word the check
# cannot place counts as unsafe.
mc_doc_rest_safe() {
  # shellcheck disable=SC2016 # literal patterns
  local t=${1//'$(mktemp -d)'/MKTEMPD} piece w first rest sep='[;&|(){}]'
  # shellcheck disable=SC2016 # literal patterns
  case $t in *'$('* | *'`'* | *'<('* | *'>('*) return 1 ;; esac
  t=${t//$sep/$NL}
  while IFS= read -r piece || [ -n "$piece" ]; do
    piece=${piece#"${piece%%[![:space:]]*}"}
    # Leading redirects (a group's target) belong to no command of their own.
    while [[ $piece =~ ^[0-9]*\>+[[:space:]]*[^[:space:]]+[[:space:]]*(.*)$ ]]; do
      piece=${BASH_REMATCH[1]}
    done
    [ -n "$piece" ] || continue
    first=${piece%%[[:space:]]*}
    rest=${piece#"$first"}
    # A plain assignment, never of a name a shell or loader reads.
    if [[ $first =~ ^([A-Za-z_][A-Za-z0-9_]*)=([A-Za-z0-9_./+:@%,=-]*)$ ]]; then
      case ${BASH_REMATCH[1]} in
        BASH_ENV | ENV | PATH | IFS | CDPATH | SHELLOPTS | BASHOPTS | PROMPT_COMMAND | PS[0-9] | FPATH | LD_* | DYLD_* | HOME | TMPDIR) return 1 ;;
      esac
      [ -z "${rest//[[:space:]]/}" ] || return 1
      continue
    fi
    lc "${first##*/}"
    [ "$first" = "$LC" ] || return 1
    case $LC in
      cat | head | tail | grep | egrep | fgrep | wc | ls | stat | diff | cmp | cut | tr | nl | tac | rev | echo | printf | true | ':') ;;
      sed)
        # Only printing line ranges; sed reads an option anywhere, and any
        # but -n could hand it a script (a stored body) or a write.
        [[ $rest =~ ^[[:space:]]+-n[[:space:]]+[0-9,\$]+p([[:space:]]|$) ]] || return 1
        for w in $rest; do
          case $w in -n) ;; -*) return 1 ;; esac
        done
        ;;
      *) return 1 ;;
    esac
    for w in $rest; do
      case $w in -e | -f | --expression | --file | -i | --in-place) return 1 ;; esac
    done
  done <<XEOF3
$t
XEOF3
  return 0
}

# mc_strip_safe_fragments <text> — MC_STRIPPED is the text with its plain
# read-only paths removed: a literal path inside a program home, a path under
# the fleet data directory, and a path under a .claude/worktrees directory. A
# write to any of them is screened apart, by the redirect and write-verb rules.
mc_strip_safe_fragments() {
  local nr=$1 re m pre post r h pfx
  h=${HOME:-}
  # Under a worktrees directory: a repository checkout, not posture.
  re='(^|[^[:alnum:]_.@%+,=/*~$-])[A-Za-z0-9._@%+,=*/~-]*/\.c[l]aude/worktrees(/[A-Za-z0-9@%+,=_*-][A-Za-z0-9._@%+,=*-]*)*/?($|[[:space:]"'"'"';&|)<>])'
  while [[ $nr =~ $re ]]; do
    m=${BASH_REMATCH[0]}
    pre=${BASH_REMATCH[1]}
    post=${BASH_REMATCH[3]}
    nr=${nr/"$m"/"$pre$post"}
  done
  # The fleet data directory, which holds worker records and no overlay.
  case $h in
    /?*)
      pfx=${h//[^A-Za-z0-9_\/-]/.}'/\.c[l]aude/plugins/data/[A-Za-z0-9._@-]+/fleet'
      re='(^|[^[:alnum:]_.@%+,=/*~$-])('$pfx$RE_MC_STORE_TAIL')($|[[:space:]"'"'"';&|)<>])'
      while [[ $nr =~ $re ]]; do
        m=${BASH_REMATCH[0]}
        pre=${BASH_REMATCH[1]}
        post=${BASH_REMATCH[4]}
        nr=${nr/"$m"/"$pre$post"}
      done
      ;;
  esac
  mc_store_load
  for r in ${MC_STORE_ROOTS[@]+"${MC_STORE_ROOTS[@]}"}; do
    re='(^|[^[:alnum:]_.@%+,=/*~$-])('"${r//[^A-Za-z0-9_\/-]/.}"$RE_MC_STORE_TAIL')($|[[:space:]"'"'"';&|)<>])'
    while [[ $nr =~ $re ]]; do
      m=${BASH_REMATCH[0]}
      pre=${BASH_REMATCH[1]}
      post=${BASH_REMATCH[4]}
      mc_store_path "${BASH_REMATCH[2]}" || break
      nr=${nr/"$m"/"$pre$post"}
    done
  done
  MC_STRIPPED=$nr
}

# mc_under_store_root <word> — 0 when the word is a program home or starts
# inside one.
mc_under_store_root() {
  local w=${1//[\"\'\\]/} r
  case $w in /*) ;; *) return 1 ;; esac
  mc_store_load
  for r in ${MC_STORE_ROOTS[@]+"${MC_STORE_ROOTS[@]}"}; do
    case $w in "$r" | "$r"/*) return 0 ;; esac
  done
  return 1
}

# mc_write_word_refused <word> [role] [repo: 0|1|only|dd] — 0 when a word in a
# write position names a posture file or directory, could expand into one,
# leads to one on disk, or cannot be followed there, or, with <repo> 1, lands
# inside a repository (mc_reaches_repo). <role> (default 1, a path the write
# opens) is mc_target_posture's; <repo> defaults to 1 for every role but a copy
# source (2), which is only read. <repo> `only` is the repository reading
# alone, for a word an earlier call already passed through the posture screen:
# it skips that screen's two on-disk follows (mc_write_via_link,
# mc_reaches_posture). <repo> `dd` is the default for dd's operand, whose file
# is named past of=; any other of= word is read both past the prefix and as the
# path it spells. MC_REFUSAL is the reason to give.
mc_write_word_refused() {
  local w=${1#of=} rc repo=${3:-} lit=''
  if [ "$repo" = dd ]; then
    repo=''
  else
    case $1 in of=*) lit=./$1 ;; esac
  fi
  if [ -z "$repo" ]; then
    repo=1
    [ "${2:-1}" != 2 ] || repo=0
  fi
  # The path an of= word spells is read as well, posture first and the
  # repository last, so a settings write keeps its own reason; both calls set
  # their own MC_REFUSAL, the one exception to the rule below.
  if [ -n "$lit" ] && [ "$repo" != only ]; then
    ! mc_write_word_refused "$lit" "${2:-1}" 0 || return 0
  fi
  # Each return 0 below gives the reason set last before it: keep a new check
  # beside the assignment that names its reason.
  MC_REFUSAL=$MC_SETTINGS_DENY
  mc_posture_word "$w" && return 0
  MC_REFUSAL=$MC_LINK_DENY
  mc_word_cut "$w" && return 0
  MC_REFUSAL=$MC_SETTINGS_DENY
  # A variable the command assigned a plain literal is that literal.
  if mc_resolve_word "$w"; then
    w=$MC_RW
    mc_posture_word "$w" && return 0
  fi
  MC_REFUSAL=$MC_LINK_DENY
  [ "$repo" = only ] || ! mc_write_via_link "$w" || return 0
  MC_REFUSAL=$MC_SETTINGS_DENY
  if mc_expands "$w"; then
    # An expansion under a program home could assemble a link or a dot-dot
    # step, whatever data place the home sits in.
    mc_under_store_root "$w" && return 0
    mc_data_target "$w" || return 0
    MC_REFUSAL=$MC_LINK_DENY
    rc=0
    mc_data_literal "$w" || rc=$?
    case $rc in
      0) w=$MC_DL ;;
      2)
        # A fresh mktemp -d directory sits in TMPDIR, or in /tmp with none set.
        [ "$repo" != 0 ] || return 1
        MC_REFUSAL=$MC_REPO_DENY
        mc_repo_path "${TMPDIR:-/tmp}"
        return
        ;;
      *) return 0 ;;
    esac
  fi
  MC_REFUSAL=$MC_LINK_DENY
  if [ "$repo" != only ]; then
    mc_reaches_posture "$w" "${2:-1}" && return 0
  fi
  [ "$repo" != 0 ] || return 1
  if [ -n "$lit" ]; then
    ! mc_write_word_refused "$lit" "${2:-1}" only || return 0
  fi
  MC_REFUSAL=$MC_REPO_DENY
  mc_reaches_repo "$w"
}

# mc_link_operand_refused <operand> <operands...> — 0 when an operand of a
# link maker (ln, link, cp -s or -l) names a .claude or .mcp path, expands, or
# leads into one on disk from the command's directories or, for a relative
# link source, from the directory the link would sit in: a later write
# through that link would land in posture under a plain name. A checkout under
# a repository's .claude/worktrees is no .claude path.
mc_link_operand_refused() {
  local w=${1//[\"\'\\]/} o b rc=1 wt
  shift
  MC_REFUSAL=$MC_LINKMAKE_DENY
  # A repository's .claude/worktrees holds checkouts, not posture.
  wt=/$w
  wt=${wt/\/.c[l]aude\/worktrees\///}
  shopt -s nocasematch
  [[ $wt == *.c[l]aude* || $wt == *.mcp* ]] && rc=0
  shopt -u nocasematch
  [ "$rc" = 1 ] || return 0
  mc_expands "$w" && return 0
  mc_tilde "$w" || return 0
  w=$MC_TW
  case $w in
    /*)
      mc_leads_to_claude "$w"
      return
      ;;
  esac
  [ "$MC_BASES_OK" = 1 ] || return 0
  for b in ${MC_BASES[@]+"${MC_BASES[@]}"}; do
    mc_leads_to_claude "${b%/}/$w" && return 0
    for o in "$@"; do
      o=${o//[\"\'\\]/}
      [ "$o" != "$w" ] || continue
      mc_tilde "$o" || return 0
      o=$MC_TW
      case $o in /*) ;; *) o=${b%/}/$o ;; esac
      if [ -d "$o" ]; then
        mc_leads_to_claude "${o%/}/$w" && return 0
      fi
      mc_leads_to_claude "${o%/*}/$w" && return 0
    done
  done
  return 1
}

# mc_leads_to_claude <absolute path> — 0 when the path, followed on disk, has a
# .claude or .mcp component (a .claude/worktrees checkout aside) or is posture,
# or cannot be followed.
mc_leads_to_claude() {
  local rc=1 p
  mc_phys_posture "$1" && return 0
  # A checkout under a repository's .claude/worktrees is no posture path.
  p=${MC_PHYS/\/.c[l]aude\/worktrees\///}
  shopt -s nocasematch
  [[ $p == */.c[l]aude/* || $p == */.mcp* ]] && rc=0
  shopt -u nocasematch
  return "$rc"
}

# mc_named_outside_messages — 0 when the tokenized words, apart from the value
# of a message flag, name a posture file.
mc_named_outside_messages() {
  local k=0 skip=0 acc='' w
  while [ "$k" -lt "${#W[@]}" ]; do
    w=${W[$k]}
    k=$((k + 1))
    if [ "$skip" = 1 ]; then
      skip=0
      continue
    fi
    case $w in
      --text | --act | --message | --body | --note | --reason | --title) skip=1 ;;
      --text=* | --act=* | --message=* | --body=* | --note=* | --reason=* | --title=*) ;;
      *) acc="$acc $w" ;;
    esac
  done
  mc_settings_named "$acc"
}

# mc_reader_segment <sed|find|gh> — 0 when the segment (SW) only reads: sed
# printing line ranges with -n, find with no action that runs or writes, and a
# gh view, list, diff or checks subcommand.
mc_reader_segment() {
  local w n=0 script=0 sub
  case $1 in
    sed)
      # The first plain word is the script; the words after it are files read.
      for w in "${SW[@]:1}"; do
        case $w in
          -n) n=1 ;;
          -*) return 1 ;;
          *)
            [ "$script" = 0 ] || continue
            script=1
            case $w in *[!0-9,\$pq]*) return 1 ;; esac
            ;;
        esac
      done
      [ "$n" = 1 ] && [ "$script" = 1 ]
      ;;
    find)
      for w in "${SW[@]:1}"; do
        case $w in
          -exec* | -ok* | -delete | -fprint* | -fls) return 1 ;;
        esac
      done
      ;;
    gh)
      sub=${SW[1]:-}
      case $sub in pr | issue | repo) ;; *) return 1 ;; esac
      for w in "${SW[@]:2}"; do
        case $w in -*) continue ;; esac
        case $w in view | list | diff | checks | status) return 0 ;; *) return 1 ;; esac
      done
      return 1
      ;;
  esac
}

# mc_drop_doc_bodies <text> — the text without its here-document bodies, in
# MC_NODOC, for reading where the command's own statements change directory.
# Anything it cannot read as a plain here-document keeps the whole text: text
# a shell is handed to run, a document a runner or . takes, a << after an
# open quote, a comment, an arithmetic opener or an escape, a delimiter quoted
# in a way it does not parse, or a body that never ends.
mc_drop_doc_bodies() {
  local line out='' m before pre op dlm tab sq dqt pend=() pendtab=() cur='' curtab=0
  local re='<<(-?)[[:space:]]*(["'\'']?)([A-Za-z0-9_.-]+)(["'\'']?)([[:space:];&|<>)]|$)'
  local rrun='(^|[^[:alnum:]_.-])'${RE_MC_RUNNER#^}
  rrun=${rrun%$}'([[:space:]]|$)'
  MC_NODOC=$1
  case $1 in *'<<'*) ;; *) return 0 ;; esac
  [[ $1 =~ $RE_MC_INTERPRETER ]] && return 0
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$cur" ]; then
      m=$line
      [ "$curtab" = 0 ] || m=${m#"${m%%[!"$TAB"]*}"}
      if [ "$m" = "$cur" ]; then
        cur=''
        if [ "${#pend[@]}" -gt 0 ]; then
          cur=${pend[0]} curtab=${pendtab[0]}
          pend=("${pend[@]:1}")
          pendtab=("${pendtab[@]:1}")
        fi
      fi
      continue
    fi
    out=$out$line$NL
    before=''
    m=${line//<<</}
    while [[ $m == *'<<'* ]]; do
      pre=$before${m%%'<<'*}
      [[ $m =~ $re ]] || return 0
      [ "${m%%"${BASH_REMATCH[0]}"*}" = "${m%%'<<'*}" ] || return 0
      [ "${BASH_REMATCH[2]}" = "${BASH_REMATCH[4]}" ] || return 0
      op=${BASH_REMATCH[0]} dlm=${BASH_REMATCH[3]} tab=0
      [ -z "${BASH_REMATCH[1]}" ] || tab=1
      # A document opened inside "$( (a PR body's "$(cat <<'EOF') is outside
      # that quote's text.
      dqt=${pre//\"\$(/}
      sq=${pre//[!\']/} dqt=${dqt//[!\"]/}
      [ $((${#sq} % 2)) = 0 ] && [ $((${#dqt} % 2)) = 0 ] || return 0
      # A comment or arithmetic before the << makes it no opener; an escape
      # (\<<) is no opener either, and a runner or . taking the document runs
      # its body.
      case $pre in *'#'* | *'(('* | *'$['* | *\\*) return 0 ;; esac
      [[ $pre =~ $rrun ]] && return 0
      before=$pre$op
      m=${m#*"$op"}
      if [ -z "$cur" ]; then
        cur=$dlm curtab=$tab
      else
        pend[${#pend[@]}]=$dlm
        pendtab[${#pendtab[@]}]=$tab
      fi
    done
  done <<XEOF_DOC
$1
XEOF_DOC
  [ -z "$cur" ] || return 0
  MC_NODOC=$out
}

# mc_env_glued_s <option word> — 0 when env's option word carries its -S
# string: a short cluster reaching S before any other letter that takes a
# value, with the string glued on, or --split-string= in any prefix.
# mc_env_sep_s <option word> — 0 when its short cluster ends at that S, or it
# is --split-string, with the string in the next word. Keep the value
# letters, uCSaPLU, in step with RE_MC_ENV_SPLIT and mc_wrap_opt_value's env
# row.
mc_env_glued_s() {
  local c=${1#-} pre
  case $1 in
    --*=*)
      mc_long_is "${1%%=*}" 3 --split-string
      return
      ;;
    --*) return 1 ;;
  esac
  pre=${c%%[uCSaPLU]*}
  [ "${c:${#pre}:1}" = S ] && [ -n "${c:$((${#pre} + 1))}" ]
}
mc_env_sep_s() {
  local c=${1#-} pre
  case $1 in
    --*=*) return 1 ;;
    --*)
      mc_long_is "$1" 3 --split-string
      return
      ;;
  esac
  pre=${c%%[uCSaPLU]*}
  [ "${c:${#pre}}" = S ]
}

# mc_env_string_runs <word> <sep: 0|1> — 0 when env's -S string in the word
# (the whole word with sep 1, else past its S or =) names a command: a word
# that is neither an option nor an assignment. env parts the string at any
# blank or line break, and at \_.
mc_env_string_runs() {
  local s=$1 w ws=()
  if [ "$2" = 0 ]; then
    case $s in --*=*) s=${s#*=} ;; *) s=${s#*S} ;; esac
  fi
  s=${s//\\_/ }
  s=${s//[\"\'\\]/}
  s=${s//[$'\t\n\r\v\f']/ }
  read -r -a ws <<<"$s"
  for w in ${ws[@]+"${ws[@]}"}; do
    case $w in
      -*) ;;
      *=*) [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || return 0 ;;
      *) return 0 ;;
    esac
  done
  return 1
}

# mc_wrap_opt_value <wrapper> <option word> — 0 when the wrapper's option
# takes the next word as its value: a long one with no = (in any prefix
# getopt_long takes), or a short cluster whose first value letter ends it.
# mc_unwrap's own option table is the posture reading's: keep every option it
# names here too; this table may name more.
mc_wrap_opt_value() {
  local c vl pre
  case $2 in
    *=*) return 1 ;;
    --?*)
      c=$2
      case $1 in
        sudo)
          mc_long_is "$c" 3 --user --group --type --other-user \
            || mc_long_is "$c" 4 --host --close-from --role --command-timeout \
            || mc_long_is "$c" 5 --prompt --chdir --chroot \
            || mc_long_is "$c" 8 --login-class
          ;;
        env) mc_long_is "$c" 3 --unset --chdir --split-string --argv0 ;;
        timeout) mc_long_is "$c" 3 --signal --kill-after ;;
        nice) mc_long_is "$c" 3 --adjustment ;;
        stdbuf) mc_long_is "$c" 3 --input --output --error ;;
        time) mc_long_is "$c" 3 --format --output ;;
        xargs)
          mc_long_is "$c" 3 --arg-file --delimiter --process-slot-var \
            || mc_long_is "$c" 7 --max-args --max-procs --max-chars
          ;;
        *) return 1 ;;
      esac
      ;;
    -?*)
      case $1 in
        # BSD's -P (and FreeBSD's -L and -U) take a value too.
        env) vl=uCSaPLU ;;
        nice) vl=n ;;
        timeout) vl=sk ;;
        stdbuf) vl=ioe ;;
        exec) vl=a ;;
        sudo) vl=ugCpUhrtDRTc ;;
        # BSD's -J, -R and -S take a value too.
        xargs) vl=ILnPdEasJRS ;;
        doas) vl=uCa ;;
        time) vl=fo ;;
        *) return 1 ;;
      esac
      c=${2#-}
      # shellcheck disable=SC2295 # the bracket is a pattern of letters
      pre=${c%%[$vl]*}
      [ "$((${#pre} + 1))" = "${#c}" ]
      ;;
    *) return 1 ;;
  esac
}

# mc_unwrap — in MC_VI, the index in SW of the command a segment runs, past
# any wrapper words (RE_MC_WRAPPER) with their options, option values, env
# assignments and timeout's duration, and past the options segment_words
# leaves when it drops a leading command or exec. MC_XARGS=1 when xargs is
# among the wrappers. With `exact`, each wrapper option is read as getopt
# reads it (a cluster's value letter, a long option's value in the next
# word), and env's -S string ends the reading at the word holding it, its
# index also in MC_ENV_SI (-1 for none): the option word itself when the string
# is glued on (-Scp, --split-string=cp), MC_ENV_SEP 0, or the next word after
# -S or --split-string, MC_ENV_SEP 1. A string of options and assignments
# alone (mc_env_string_runs) names no command: it is stepped over and the
# reading goes on. Without it, options are read as the posture screen always
# has, whose refusals rest on that reading.
mc_unwrap() {
  local i=0 n=${#SW[@]} wrap exact=${1:-}
  MC_XARGS=0
  MC_ENV_SI=-1
  MC_ENV_SEP=0
  while [ "$i" -lt "$n" ]; do
    # exec's -a takes a name; after a dropped time, GNU time's -f and -o take
    # a format and a file.
    case ${SW[$i]} in
      -a | -f | -o) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  while [ "$i" -lt "$n" ]; do
    lc "${SW[$i]##*/}"
    [[ $LC =~ $RE_MC_WRAPPER ]] || break
    wrap=$LC
    [ "$wrap" != xargs ] || MC_XARGS=1
    i=$((i + 1))
    while [ "$i" -lt "$n" ]; do
      if [ "$exact" = exact ]; then
        case ${SW[$i]} in
          -?*)
            # env's -S string, glued on or the next word, is the command it
            # runs.
            # A string of options and assignments alone names no command: env
            # reads it as its own words and reads on.
            if [ "$wrap" = env ]; then
              if mc_env_glued_s "${SW[$i]}"; then
                if mc_env_string_runs "${SW[$i]}" 0; then
                  MC_ENV_SI=$i MC_ENV_SEP=0 MC_VI=$i
                  return 0
                fi
                i=$((i + 1))
                continue
              fi
              if mc_env_sep_s "${SW[$i]}" && [ $((i + 1)) -lt "$n" ]; then
                if mc_env_string_runs "${SW[$((i + 1))]}" 1; then
                  MC_ENV_SI=$((i + 1)) MC_ENV_SEP=1 MC_VI=$((i + 1))
                  return 0
                fi
                i=$((i + 2))
                continue
              fi
            fi
            ! mc_wrap_opt_value "$wrap" "${SW[$i]}" || i=$((i + 1))
            i=$((i + 1))
            continue
            ;;
        esac
      fi
      # The posture reading's table; mc_wrap_opt_value holds all of it.
      case $wrap:${SW[$i]} in
        env:-u | env:-C | env:-S | env:--unset | env:--chdir | env:--split-string) i=$((i + 2)) ;;
        nice:-n | timeout:-s | timeout:-k | stdbuf:-[ioe] | exec:-a) i=$((i + 2)) ;;
        sudo:-[ugCpUhrt] | xargs:-[ILnPdEas] | doas:-[uC] | time:-[fo]) i=$((i + 2)) ;;
        *:-* | env:*=* | sudo:*=*) i=$((i + 1)) ;;
        *) break ;;
      esac
    done
    if [ "$wrap" = timeout ] && [ "$i" -lt "$n" ]; then i=$((i + 1)); fi
  done
  MC_VI=$i
}

# mc_outflag_screen <verb> <spec> <first index> — vet the value of each output
# option in SW from <first index> on, for a writer whose other operands are
# inputs or addresses. <spec> is the option's short letters, then its long
# names (a trailing = marks one that takes its value only after =). A short
# letter counts anywhere in a cluster (-sSo, -xzC), its value the rest of the
# cluster or the next word, as getopt reads it; a long name counts in any
# abbreviation getopt_long accepts. An unpack directory can come to hold links
# (role 0); curl's --output-dir also takes each relative -o under it; a
# dashless tar cluster naming C or f is not read, so it refuses.
mc_outflag_screen() {
  local verb=$1 short=${2%% *} k=$3 n=${#SW[@]} w key val have c j l role outdir='' outvals=() longs=()
  read -r -a longs <<<"${2#* }"
  while [ "$k" -lt "$n" ]; do
    w=${SW[$k]}
    k=$((k + 1))
    have=0 key='' val=''
    case $w in
      --?*)
        # A real option that is a prefix of an output one is itself.
        case $verb:${w%%=*} in c[u]rl:--cookie) continue ;; esac
        for l in ${longs[@]+"${longs[@]}"}; do
          # shellcheck disable=SC2295 # the word is a literal prefix
          case ${l%=} in "${w%%=*}"*) ;; *) continue ;; esac
          key=${l%=}
          case $w in
            *=*) val=${w#*=} have=1 ;;
            *)
              case $l in *=) ;; *)
                if [ "$k" -lt "$n" ]; then
                  val=${SW[$k]} have=1
                  k=$((k + 1))
                fi
                ;;
              esac
              ;;
          esac
          break
        done
        ;;
      -?*)
        c=${w#-} j=0
        while [ "$j" -lt "${#c}" ]; do
          case $short in
            *"${c:$j:1}"*)
              key=-${c:$j:1}
              j=$((j + 1))
              if [ "$j" -lt "${#c}" ]; then
                val=${c:$j} have=1
              elif [ "$k" -lt "$n" ]; then
                val=${SW[$k]} have=1
                k=$((k + 1))
              fi
              break
              ;;
          esac
          j=$((j + 1))
        done
        ;;
      *)
        if [ "$verb" = tar ] && [ "$k" = "$(($3 + 1))" ]; then
          case $w in *[Cf]*) emit_deny "$MC_LINK_DENY" ;; esac
        fi
        ;;
    esac
    [ "$have" = 1 ] || continue
    role=1
    case $verb:$key in
      tar:-C | tar:--directory | tar:--one-top-level | unzip:-d) role=0 ;;
      *:--output-dir)
        role=3
        outdir=$val
        ;;
    esac
    # These writers' targets pass the posture screen alone: the repository
    # screen covers the redirect, tee, dd, truncate, cp and mv destinations
    # and the in-place editors.
    ! mc_write_word_refused "$val" "$role" 0 || emit_deny "$MC_REFUSAL"
    case $verb:$key in *:-o | *:--output) outvals[${#outvals[@]}]=$val ;; esac
  done
  [ -n "$outdir" ] || return 0
  for w in ${outvals[@]+"${outvals[@]}"}; do
    case $w in
      /* | '~'*) ;;
      *) ! mc_write_word_refused "${outdir%/}/$w" 1 0 || emit_deny "$MC_REFUSAL" ;;
    esac
  done
  return 0
}

# The in-place editors' operand parsers. Each reads the words of SW from
# <first index> the way the tool's own option parser does, and on an in-place
# run returns 0 with the files the tool rewrites in MC_IPT; 1 when the run
# rewrites nothing. A word an option takes as its value is no file; a word the
# parser cannot place counts as a file.

# mc_ipt_word <index> — SW's word at the index, in MC_IW: a variable the
# command assigned a plain literal (F=-i; sed $F) is read as that literal.
mc_ipt_word() {
  MC_IW=${SW[$1]}
  [ "${SWL[$1]:-1}" = 1 ] || ! mc_resolve_word "$MC_IW" || MC_IW=$MC_RW
}

# mc_long_is <name> <shortest> <option>... — 0 when <name>, an option word up
# to any =, is one of the options or a prefix of one at least <shortest>
# characters long: getopt_long takes an unambiguous prefix as the option.
mc_long_is() {
  local c=$1 min=$2 o
  shift 2
  [ "${#c}" -ge "$min" ] || return 1
  for o in "$@"; do
    # shellcheck disable=SC2295 # the word is a literal prefix
    case $o in "$c"*) return 0 ;; esac
  done
  return 1
}

# mc_ipt_add <word> — append a file operand to MC_IPT; - (standard input) and
# an empty word (BSD sed's -i '', no backup suffix) are no file.
mc_ipt_add() {
  case $1 in '' | -) return 0 ;; esac
  MC_IPT[${#MC_IPT[@]}]=$1
}

# mc_ipt_files <script given> <positional words...> — MC_IPT from a tool's
# positional words: with no script given by an option, the first is the
# script and the rest are files.
mc_ipt_files() {
  local given=$1 w
  shift
  [ "$given" = 1 ] || [ "$#" = 0 ] || shift
  for w in "$@"; do mc_ipt_add "$w"; done
}

# mc_ipt_sed <first> — GNU sed, whose parser permutes: -i, -iSUFFIX or
# --in-place anywhere makes the run in-place; -e and -f (or --expression and
# --file) give the script, so no positional word is; -l takes a value.
mc_ipt_sed() {
  local k=$1 n=${#SW[@]} w c ch j ip=0 given=0 val=0 ends=0 pos=()
  while [ "$k" -lt "$n" ]; do
    mc_ipt_word "$k"
    w=$MC_IW
    k=$((k + 1))
    if [ "$val" = 1 ]; then
      val=0
      continue
    fi
    if [ "$ends" = 1 ]; then
      pos[${#pos[@]}]=$w
      continue
    fi
    case $w in
      --) ends=1 ;;
      --?*)
        c=${w%%=*}
        ! mc_long_is "$c" 3 --in-place || ip=1
        # --f alone is ambiguous with --follow-symlinks, which sed refuses.
        if mc_long_is "$c" 3 --expression || mc_long_is "$c" 4 --file; then
          given=1
          [ "$c" != "$w" ] || val=1
        elif mc_long_is "$c" 3 --line-length; then
          [ "$c" != "$w" ] || val=1
        fi
        ;;
      -?*)
        c=${w#-} j=0
        while [ "$j" -lt "${#c}" ]; do
          ch=${c:$j:1}
          j=$((j + 1))
          case $ch in
            i)
              ip=1
              break
              ;;
            e | f | l)
              [ "$ch" = l ] || given=1
              [ "$j" -lt "${#c}" ] || val=1
              break
              ;;
          esac
        done
        ;;
      *) pos[${#pos[@]}]=$w ;;
    esac
  done
  [ "$ip" = 1 ] || return 1
  mc_ipt_files "$given" ${pos[@]+"${pos[@]}"}
  return 0
}

# mc_ipt_chdir <dir> — apply one directory change to the calling mc_ipt_perl's
# cdir (bash's dynamic scope): an absolute one replaces it, a relative one goes
# under it.
mc_ipt_chdir() {
  case $1 in
    /* | '~'*) cdir=$1 ;;
    *) cdir=${cdir:+${cdir%/}/}$1 ;;
  esac
}

# mc_ipt_perl <first> <perl|ruby> — perl or ruby, whose switches end at the
# first word that is not one: a cluster's i makes the run in-place (the rest of
# the cluster its backup suffix); e (and perl's E) gives the program, I (and
# ruby's r and E) takes a value, 0 takes its octal or 0x hex digits and the
# cluster goes on, and the switches that take the rest of their cluster end it.
# ruby's -C, -X and -x<dir> (and perl's -x<dir>) change directory first, each
# a relative one under the last, so a relative file is read under where they
# lead. val is what the next word is: skip (a switch's value) or chdir.
mc_ipt_perl() {
  local k=$1 tool=$2 n=${#SW[@]} w c ch j ip=0 given=0 val='' stop=0 pos=() cdir='' f
  while [ "$k" -lt "$n" ]; do
    mc_ipt_word "$k"
    w=$MC_IW
    k=$((k + 1))
    if [ "$val" = skip ]; then
      val=''
      continue
    fi
    if [ "$val" = chdir ]; then
      val=''
      mc_ipt_chdir "$w"
      continue
    fi
    if [ "$stop" = 1 ]; then
      pos[${#pos[@]}]=$w
      continue
    fi
    case $w in
      --) stop=1 ;;
      -)
        # The program comes from standard input.
        stop=1
        given=1
        ;;
      --?*)
        # ruby's long options; the ones below take the next word when they
        # carry no =.
        case $tool:$w in
          ruby:--encoding | ruby:--external-encoding | ruby:--internal-encoding | ruby:--enable | ruby:--disable | ruby:--dump | ruby:--backtrace-limit | ruby:--crash-report | ruby:--parser) val=skip ;;
        esac
        ;;
      -?*)
        c=${w#-} j=0
        while [ "$j" -lt "${#c}" ]; do
          ch=${c:$j:1}
          j=$((j + 1))
          case $tool:$ch in
            *:i)
              ip=1
              break
              ;;
            *:0)
              case ${c:$j:1} in
                x | X)
                  j=$((j + 1))
                  while [ "$j" -lt "${#c}" ]; do
                    case ${c:$j:1} in [0-9A-Fa-f]) j=$((j + 1)) ;; *) break ;; esac
                  done
                  ;;
                *)
                  while [ "$j" -lt "${#c}" ]; do
                    case ${c:$j:1} in [0-7]) j=$((j + 1)) ;; *) break ;; esac
                  done
                  ;;
              esac
              ;;
            ruby:C | ruby:X)
              if [ "$j" -lt "${#c}" ]; then mc_ipt_chdir "${c:$j}"; else val=chdir; fi
              break
              ;;
            perl:x | ruby:x)
              [ "$j" -ge "${#c}" ] || mc_ipt_chdir "${c:$j}"
              break
              ;;
            *:e | perl:E | *:I | ruby:r | ruby:E)
              case $tool:$ch in *:e | perl:E) given=1 ;; esac
              [ "$j" -lt "${#c}" ] || val=skip
              break
              ;;
            perl:d)
              # -d[t] reads on through the cluster; :module or =module ends it.
              [ "${c:$j:1}" != t ] || j=$((j + 1))
              case ${c:$j:1} in : | =) break ;; esac
              ;;
            # ruby's -K takes one character, its code, and reads on.
            ruby:K) j=$((j + 1)) ;;
            *:D | *:F | *:x | perl:C | perl:m | perl:M | perl:V) break ;;
          esac
        done
        ;;
      *)
        stop=1
        pos[${#pos[@]}]=$w
        ;;
    esac
  done
  [ "$ip" = 1 ] || return 1
  mc_ipt_files "$given" ${pos[@]+"${pos[@]}"}
  if [ -n "$cdir" ]; then
    j=0
    while [ "$j" -lt "${#MC_IPT[@]}" ]; do
      f=${MC_IPT[$j]}
      case $f in /* | '~'*) ;; *) MC_IPT[j]=${cdir%/}/$f ;; esac
      j=$((j + 1))
    done
  fi
  return 0
}

# mc_ipt_inplace_lib <word> — 0 when an awk include or load names the inplace
# extension (inplace, inplace.awk or inplace.so, by any path), or expands, so
# could.
mc_ipt_inplace_lib() {
  mc_expands "$1" && return 0
  lc "${1##*/}"
  case $LC in inplace | inplace.awk | inplace.so) return 0 ;; esac
  return 1
}

# mc_ipt_awk_includes <program text> — 0 when awk program text includes or
# loads the inplace extension.
mc_ipt_awk_includes() {
  local re='@(include|load)[[:space:]]*"([^"]*/)?inplace(\.awk|\.so)?"'
  [[ $1 =~ $re ]]
}

# mc_ipt_awk_opt <letter> <value> — one awk option with its value, applied to
# the calling mc_ipt_awk's ip, given, stop and val (bash's dynamic scope): -i
# includes and -l loads a library, and -W spells a long option; -f, -e and -E
# give the program, -E ending the options;
# the program file named inplace.awk, or program text including it, is the
# extension itself.
mc_ipt_awk_opt() {
  case $1 in
    i | l) ! mc_ipt_inplace_lib "$2" || ip=1 ;;
    W)
      # -W name is --name, its value after = or in the next word.
      mc_ipt_awk_long "--$2"
      [ -n "$MC_AL" ] || return 0
      case $2 in
        *=*) mc_ipt_awk_opt "$MC_AL" "${2#*=}" ;;
        *) val=$MC_AL ;;
      esac
      ;;
    f | E)
      given=1
      [ "$1" != E ] || stop=1
      lc "${2##*/}"
      case $LC in inplace | inplace.awk) ip=1 ;; esac
      ;;
    e)
      given=1
      ! mc_ipt_awk_includes "$2" || ip=1
      ;;
  esac
}

# mc_ipt_awk_long <--name[=value]> — in MC_AL the short option a long one
# spells, or nothing for one whose value the reading does not need.
mc_ipt_awk_long() {
  local c=${1%%=*}
  MC_AL=''
  if mc_long_is "$c" 3 --include; then
    MC_AL=i
  elif mc_long_is "$c" 3 --exec; then
    MC_AL=E
  elif mc_long_is "$c" 4 --file; then
    MC_AL=f
  elif mc_long_is "$c" 4 --source; then
    MC_AL=e
  elif mc_long_is "$c" 4 --load; then
    MC_AL=l
  elif mc_long_is "$c" 4 --assign --field-separator; then
    MC_AL=v
  fi
}

# mc_ipt_awk <first> — awk and gawk, whose options end at the program text:
# including the inplace extension (mc_ipt_awk_opt, or the program text) makes
# the run in-place; -f, -e and -E (or --file, --source, --exec) give the
# program, so no positional word is; -v, -F, -l and -W take a value. A
# var=value operand is an assignment, no file.
mc_ipt_awk() {
  local k=$1 n=${#SW[@]} w c ch j ip=0 given=0 val='' stop=0 pos=()
  while [ "$k" -lt "$n" ]; do
    mc_ipt_word "$k"
    w=$MC_IW
    k=$((k + 1))
    if [ -n "$val" ]; then
      # Cleared first: -W's value can name an option that takes one more.
      ch=$val
      val=''
      mc_ipt_awk_opt "$ch" "$w"
      continue
    fi
    if [ "$stop" = 1 ]; then
      pos[${#pos[@]}]=$w
      continue
    fi
    case $w in
      --) stop=1 ;;
      # A long option reads as -W's spelling of it.
      --?*) mc_ipt_awk_opt W "${w#--}" ;;
      -?*)
        c=${w#-} j=0
        while [ "$j" -lt "${#c}" ]; do
          ch=${c:$j:1}
          j=$((j + 1))
          case $ch in
            f | e | E | i | v | F | l | W)
              if [ "$j" -lt "${#c}" ]; then
                mc_ipt_awk_opt "$ch" "${c:$j}"
              else
                val=$ch
              fi
              break
              ;;
          esac
        done
        ;;
      *)
        stop=1
        pos[${#pos[@]}]=$w
        ;;
    esac
  done
  if [ "$given" = 0 ] && [ "${#pos[@]}" -gt 0 ]; then
    ! mc_ipt_awk_includes "${pos[0]}" || ip=1
    pos=("${pos[@]:1}")
  fi
  [ "$ip" = 1 ] || return 1
  for w in ${pos[@]+"${pos[@]}"}; do
    [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || mc_ipt_add "$w"
  done
  return 0
}

# mc_ipt_ed <first> — ed, which writes the file it edits: every operand but a
# !command is one; -p (--prompt) takes a value.
mc_ipt_ed() {
  local k=$1 n=${#SW[@]} w c ch j val=0 ends=0
  while [ "$k" -lt "$n" ]; do
    mc_ipt_word "$k"
    w=$MC_IW
    k=$((k + 1))
    if [ "$val" = 1 ]; then
      val=0
      continue
    fi
    if [ "$ends" = 0 ]; then
      case $w in
        --)
          ends=1
          continue
          ;;
        --?*)
          ! mc_long_is "$w" 3 --prompt || val=1
          continue
          ;;
        -?*)
          c=${w#-} j=0
          while [ "$j" -lt "${#c}" ]; do
            ch=${c:$j:1}
            j=$((j + 1))
            if [ "$ch" = p ]; then
              [ "$j" -lt "${#c}" ] || val=1
              break
            fi
          done
          continue
          ;;
      esac
    fi
    case $w in '!'*) ;; *) mc_ipt_add "$w" ;; esac
  done
  return 0
}

# mc_ipt_vi <first> — ex, vi and vim under each of their names, which can
# write every file they edit: every operand is one, and so is each file an
# option writes (-w and -W's script, -i's viminfo unless NONE, -V's log after
# its level, --startuptime's and --log's); +cmd runs a command, and -c, -S, -u,
# -U, -T, -t and -q (and the long options that take one) take a value. val is
# what the next word is: skip (an option's value) or written (a file the option
# writes).
mc_ipt_vi() {
  local k=$1 n=${#SW[@]} w c ch j val='' ends=0
  while [ "$k" -lt "$n" ]; do
    mc_ipt_word "$k"
    w=$MC_IW
    k=$((k + 1))
    if [ -n "$val" ]; then
      [ "$val" != written ] || [ "$w" = NONE ] || mc_ipt_add "$w"
      val=''
      continue
    fi
    if [ "$ends" = 0 ]; then
      case $w in
        --)
          ends=1
          continue
          ;;
        --startuptime | --log)
          val=written
          continue
          ;;
        --cmd | --servername | --remote-expr | --remote-send | --listen)
          val=skip
          continue
          ;;
        --* | +*) continue ;;
        -?*)
          c=${w#-} j=0
          while [ "$j" -lt "${#c}" ]; do
            ch=${c:$j:1}
            j=$((j + 1))
            case $ch in
              c | S | u | U | i | T | t | q | w | W)
                if [ "$j" -lt "${#c}" ]; then
                  case $ch in w | W | i) [ "${c:$j}" = NONE ] || mc_ipt_add "${c:$j}" ;; esac
                else
                  val=skip
                  case $ch in w | W | i) val=written ;; esac
                fi
                break
                ;;
              V)
                # -V[level][file]: what follows the level digits is a log file.
                while [ "$j" -lt "${#c}" ]; do
                  case ${c:$j:1} in [0-9]) j=$((j + 1)) ;; *) break ;; esac
                done
                [ "$j" -ge "${#c}" ] || mc_ipt_add "${c:$j}"
                break
                ;;
            esac
          done
          continue
          ;;
      esac
    fi
    mc_ipt_add "$w"
  done
  return 0
}

# mc_inplace_targets <verb> <first> — the parser for the verb; 1 for a verb
# with none. Keep its verbs in step with RE_MC_INPLACE_*.
mc_inplace_targets() {
  MC_IPT=()
  case $1 in
    sed | gsed) mc_ipt_sed "$2" ;;
    perl | perl[0-9]*) mc_ipt_perl "$2" perl ;;
    ruby | ruby[0-9]*) mc_ipt_perl "$2" ruby ;;
    awk | gawk | gawk[0-9.-]*) mc_ipt_awk "$2" ;;
    ed | red) mc_ipt_ed "$2" ;;
    # vim under each of its names: the g, r and e prefixes, the diff and x
    # suffixes, and a distribution's vim.<build>.
    ex | nvim | vi | vim | view | vimdiff | vimx | vim.* | gvim | gvim.* | gview | gvimdiff | gvimx | rvim | rview | rgvim | rgview | evim | eview)
      mc_ipt_vi "$2"
      ;;
    *) return 1 ;;
  esac
}

# mc_blank_quotes <text> <all|messages> — MC_BLANKED is the text with quoted
# spans turned to Q: each span that is no redirect's target (all), or only the
# quoted value of a message flag (messages). Text whose quoting a scan cannot
# follow as bash does (a backslash, a # outside a quote, a quote left open)
# keeps every span, so a redirect a stray quote would pair away stays in view.
mc_blank_quotes() {
  local s=$1 out='' plain c span
  MC_BLANKED=$1
  case $s in *\\*) return 0 ;; esac
  while [ -n "$s" ]; do
    plain=${s%%[\"\'#]*}
    out+=$plain
    s=${s#"$plain"}
    c=${s:0:1}
    case $c in
      '') break ;;
      '#') return 0 ;;
    esac
    s=${s:1}
    case $s in *"$c"*) ;; *) return 0 ;; esac
    span=$c${s%%"$c"*}$c
    s=${s#*"$c"}
    if [ "$2" = messages ]; then
      [[ $out =~ (^|[[:space:]])--(text|act|message|body|note|reason|title)(=|[[:space:]]+)$ ]] && span=Q
    else
      [[ $out =~ \>[[:space:]]*$ ]] || span=Q
    fi
    out+=$span
  done
  MC_BLANKED=$out
}

# mc_settings_screen <command> — refuse a command that writes a posture file:
# one that names such a file in a form that is not a plain read (apart from a
# message flag's quoted value and a store heredoc body mc_store_doc_strip
# drops), redirects to a posture path or to a target the shell expands, or
# hands a posture path or an expanding word to a write verb
# (RE_MC_WRITE_WORDS; sed only with an in-place flag, and sort, curl, wget,
# tar and unzip only their output options' values), wrapped
# in env, nohup and the like or not. A runner (RE_MC_RUNNER: a wrapper, xargs,
# a shell, find) that carries a write verb's name among its other words
# refuses outright, bar the command a wrapper runs, which is vetted by its
# operands (xargs's is not, its operands come from its input). Unparsed text
# naming a write verb or such a writer refuses. A literal write target is also
# followed on disk, from the payload cwd and every cd in the command, through
# links and dot-dots, and a link maker may not point into a .claude or .mcp
# path (a .claude/worktrees checkout aside); a recursive copy into a tree
# already there, a here-document a runner reads that holds a write verb, and
# a target the guard cannot follow are refused. Quoted text is scanned whole
# where a runner or a substitution could run it. An expansion in a read
# position is no write, and one in a data place that is no program home only
# when it can be made literal and followed. Every write target, and every file
# an in-place editor rewrites, is also refused inside a repository
# (mc_write_word_refused). The disk is read as it stands now: what another
# process changes later is out of a text screen's sight.
mc_settings_screen() {
  local t=$1 r rs si=0 k named=0 w wg m c ci rmode rr rq rsh oend vl pre b dst dbases tmerge runner verb sedscript inplace makes_link ops opsr vi vx envsi envsep gt outflag through re tdir dest_may_link stripped=0 scan
  # A backslash-newline is no character to the shell.
  t=${t//\\$NL/}
  MC_DOC_T=''
  # The bound holds for the text as written: a strip must never bring an
  # over-length command under it.
  case $t in *'<<'*) [ "${#t}" -le "$MAX_CMD_LEN" ] || emit_deny "$MC_SETTINGS_DENY" ;; esac
  if mc_store_doc_strip "$t"; then
    t=$MC_DOC_T
    stripped=1
  fi
  MC_CMD=$t
  mc_settings_named "$t" && named=1
  # A verb spelled with quotes, escapes or capitals still runs as the verb.
  # shellcheck disable=SC2016 # literal patterns
  case $t in
    *'>'* | *'$('* | *'`'*) ;;
    *)
      if [ "$named" = 0 ]; then
        k=1
        # env's -S string reads \_ as a blank.
        gt=${t//\\_/ }
        gt=${gt//[\"\'\\]/}
        shopt -s nocasematch
        [[ $gt =~ $RE_MC_WRITE_WORDS || $gt =~ $RE_MC_SPLIT_WORDS || $gt =~ $RE_MC_INPLACE_NAMES ]] && k=0
        shopt -u nocasematch
        [ "$k" = 0 ] || return 0
        k=0
      fi
      ;;
  esac
  [ "${#t}" -le "$MAX_CMD_LEN" ] || emit_deny "$MC_SETTINGS_DENY"
  MC_FOLLOWS=0
  MC_HOME_REBOUND=0
  MC_TMP_REBOUND=0
  ! mc_env_rebound HOME || MC_HOME_REBOUND=1
  ! mc_env_rebound TMPDIR || MC_TMP_REBOUND=1
  # Descriptor duplications and /dev/null redirects are no file write; each is
  # dropped only as a whole word, so a target it is glued to stays whole.
  r=$t
  re='(^|[[:space:];&|()])([0-9]*>>?|&>>?|[0-9]*>\|)[[:space:]]*/dev/null([[:space:];&|()]|$)|(^|[[:space:];&|()])[0-9]*>&([0-9]+-?|-)([[:space:];&|()]|$)'
  while [[ $r =~ $re ]]; do
    r=${r/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[1]}${BASH_REMATCH[4]} ${BASH_REMATCH[3]}${BASH_REMATCH[6]}"}
  done
  rs=$r
  # Quoted text is no redirect unless a shell or a runner is handed it to run,
  # it carries a substitution (which runs inside double quotes), or the quote
  # is part of a redirect's target. A backslash, a comment, a here-document
  # body left in place (quote-free to bash), or a substitution inside double
  # quotes (whose own quotes nest) can desync the quote pairing, so such text
  # is scanned whole.
  scan=1
  re='(^|[[:space:];&|])#'
  # shellcheck disable=SC2016 # literal patterns
  [[ $r =~ $RE_MC_INTERPRETER || $r == *\\* || $r =~ $re || $r =~ $RE_MC_RUNNER_CMD || $r == *'"$('* || $r == *'"`'* ]] && scan=0
  case $r in *'<<'*) [ "$stripped" = 1 ] || scan=0 ;; esac
  # eval joins its words before it parses them, so a redirect sign quoted apart
  # from its target ('>' file) is read with the quotes gone as well.
  re='(^|[;&|(){}]|'$NL')[[:space:]]*eval[[:space:]]'
  [[ $r =~ $re ]] && r="$r$NL${r//[\"\']/}"
  MC_BLANKED=$r
  [ "$scan" = 0 ] || mc_blank_quotes "$r" messages
  # Text that names a posture file next to a redirect refuses, unless the only
  # redirect sign sits in a message flag's own quoted value.
  [ "$named" = 0 ] || case $MC_BLANKED in *'>'*) emit_deny "$MC_SETTINGS_DENY" ;; esac
  if [ "$scan" = 1 ]; then
    local q=$r out=''
    re='(>+[|&]?[[:space:]]*([^[:space:];|&<>"'\'']|"[^"]*"|'\''[^'\'']*'\'')+)|("[^"]*"|'\''[^'\'']*'\'')'
    while [[ $q =~ $re ]]; do
      m=${BASH_REMATCH[0]}
      out="$out${q%%"$m"*}"
      # shellcheck disable=SC2016 # literal patterns
      case $m in
        '"'*'$('* | '"'*'`'*) out="$out$m" ;;
        *) if [ -n "${BASH_REMATCH[1]}" ]; then out="$out$m"; else out="${out}Q"; fi ;;
      esac
      q=${q#*"$m"}
    done
    r=$out$q
  fi
  MC_COPYISH=0
  shopt -s nocasematch
  [[ ${t//[\"\'\\]/} =~ $RE_MC_COPYISH ]] && MC_COPYISH=1
  shopt -u nocasematch
  MC_MISS=()
  MC_DESTS=()
  MC_SEG=-1
  mc_drop_doc_bodies "$rs"
  mc_rel_bases "$MC_NODOC"
  # A here-document a shell or runner reads is run: a write verb in it refuses.
  case $t in
    *'<<'*)
      while IFS= read -r w; do
        case $w in *'<<'*) ;; *) continue ;; esac
        # A compound command's closer (}, ), done, fi, esac) opening a
        # statement hands the here-string on its line, past any redirects, to
        # a shell or runner the compound holds on an earlier line.
        re='(^|[;&|])[[:space:]]*([})]|done|fi|esac)([[:space:]&<>][^;|]*)?<<<'
        if [[ $w =~ $RE_MC_INTERPRETER || $w =~ $RE_MC_RUNNER_CMD ]]; then
          mc_env_split "${t//[\"\'\\]/}"
          shopt -s nocasematch
          k=1
          [[ $MC_ES =~ $RE_MC_RUNNER_WORDS ]] && k=0
          shopt -u nocasematch
          [ "$k" = 1 ] || emit_deny "$MC_WRAPPED_DENY"
          ! mc_inplace_text "$t" || emit_deny "$MC_REPO_WRAPPED_DENY"
        elif ! [[ $w =~ $re ]] || ! [[ $t =~ $RE_MC_INTERPRETER || $t =~ $RE_MC_RUNNER_CMD ]]; then
          continue
        fi
        # A here-string on such a line is read as a command too, whatever
        # reads it: telling a reader that runs it from one that only reads it
        # as data (a script operand, a wrapper, a valued option) needs a parse
        # this text screen does not make.
        ! mc_inplace_text "${w//<<</ ; }" || emit_deny "$MC_REPO_WRAPPED_DENY"
      done <<XEOF_RUN
$t
XEOF_RUN
      ;;
  esac
  # Every output redirect, >| and the >& and &> spellings included, its target
  # read as one shell word (quotes and escapes kept); a target in a subshell
  # carries the group's closing parenthesis, so the word without it is vetted
  # too.
  # A redirect sign inside quotes runs as one only where a shell or a runner
  # of command text is handed the quoted text; elsewhere (awk '$1 > 5',
  # python3 -c 'print(1 > 2)') it is program text, and the repository screen
  # leaves it to the posture screen. That reading needs quoting a plain scan
  # follows: text with a comment, a here-document, $'...', an escape or a
  # substitution (whose double quotes nest, and which runs) gets the
  # repository screen on every redirect.
  rsh=1
  case $t in
    *[\"\']*)
      # shellcheck disable=SC2016 # literal patterns
      case $t in *'#'* | *'<<'* | *"\$'"* | *\\* | *'`'* | *'$('*) ;; *) rsh=0 ;; esac
      ;;
  esac
  re='(^|[^[:alnum:]_.-])(bash|sh|zsh|dash|ksh|mksh|fish|eval|source|trap|su|runuser|ssh|script|watch|tmux|screen)([^[:alnum:]_-]|$)|split-string|(^|[[:space:]])'$RE_MC_SPLIT_S
  [ "$rsh" = 1 ] || ! [[ ${t//[\"\'\\]/} =~ $re ]] || rsh=1
  MC_QS=''
  re='>+([|&]?)[[:space:]]*(([^[:space:];|&<>"'\''\\]|\\.|"[^"]*"|'\''[^'\'']*'\'')+)'
  while [[ $r =~ $re ]]; do
    m=${BASH_REMATCH[0]}
    w=${BASH_REMATCH[2]}
    c=${BASH_REMATCH[1]}
    rq=''
    if [ "$rsh" = 0 ]; then
      mc_quote_scan "${r%%"$m"*}"
      [ -z "$MC_QS" ] || rq=0
      mc_quote_scan "$m"
    fi
    r=${r#*"$m"}
    wg=$w
    while [ "${wg%[)]}" != "$wg" ]; do wg=${wg%[)]}; done
    # >&2, >&- and >&2- duplicate or close a descriptor and open no file.
    if [ "$c" = '&' ] && [[ $wg =~ ^[0-9]*-?$ ]]; then
      continue
    fi
    # Both readings pass the posture screen before either the repository one,
    # so a settings write keeps its own reason.
    ! mc_write_word_refused "$w" 1 0 || emit_deny "$MC_REFUSAL"
    if [ -n "$wg" ] && [ "$wg" != "$w" ]; then
      ! mc_write_word_refused "$wg" 1 "$rq" || emit_deny "$MC_REFUSAL"
    fi
    [ "$rq" = 0 ] || ! mc_write_word_refused "$w" 1 only || emit_deny "$MC_REFUSAL"
  done
  if ! tokenize "$t"; then
    # Unparsed text (a command substitution, say) fails closed where it could
    # name a posture path or hand a write verb a target the screen cannot read;
    # its redirects were already vetted above.
    # The installed root sits under ~/.claude/plugins, and a run of planwright's
    # own scripts from it names no posture file by that prefix alone.
    local nr=$t
    if mc_installed_root_re; then
      while [[ $nr =~ $MC_ROOT_RE ]]; do nr=${nr/"${BASH_REMATCH[0]}"/}; done
    fi
    case $nr in
      *.c[l]aude* | *.mcp* | *settings* | *planwright.*)
        mc_strip_safe_fragments "$nr"
        case $MC_STRIPPED in
          *.c[l]aude* | *.mcp* | *settings* | *planwright.*) emit_deny "$MC_SETTINGS_DENY" ;;
        esac
        ;;
    esac
    mc_env_split "${t//[\"\'\\]/}"
    # Copied out: mc_inplace_unparsed below runs mc_env_split again. The text
    # is read as given and, apart, split.
    local es=$MC_ES
    [[ ${t//[\"\'\\]/} =~ $RE_MC_WRITE_VERB || $es =~ $RE_MC_WRITE_VERB ]] && emit_deny "$MC_SETTINGS_DENY"
    ! mc_inplace_unparsed "$t" || emit_deny "$MC_REPO_WRAPPED_DENY"
    # link(1) makes a hard link, to a link too; prose says "link", so only a
    # statement it opens counts.
    local re_link='(^|[;&|(){}'$'\n''])[[:space:]]*link[[:space:]]'
    [[ ${t//[\"\'\\]/} =~ $re_link ]] && emit_deny "$MC_LINKMAKE_DENY"
    # The writers whose names are common words count with their output option
    # (sort, curl, wget) or always (tar, unzip).
    re='(^|[^[:alnum:]_.-])((sort|c[u]rl)[^;&|]*[[:space:]](-[A-Za-z]*o|--output)|w[g]et[^;&|]*[[:space:]](-[A-Za-z]*[OP]|--output-document|--directory-prefix)|(g?tar|unzip)([^[:alnum:]_-]|$))'
    shopt -s nocasematch
    k=1
    [[ ${t//[\"\'\\]/} =~ $re || $es =~ $re ]] && k=0
    shopt -u nocasematch
    [ "$k" = 1 ] || emit_deny "$MC_UNPARSED_DENY"
    mc_copy_hazard 0
    return 0
  fi
  if [ "$named" = 1 ]; then
    # A heredoc body can be run, so its text keeps the whole-text verdict.
    if [ "${#SEG_DOC[@]}" -gt 0 ] && [ -n "${SEG_DOC[*]}" ]; then :; else
      mc_named_outside_messages || named=0
    fi
  fi
  # A write verb inside a substitution runs, though no segment names it.
  for k in "${!W[@]}"; do
    [ "${WL[$k]}" != 1 ] || continue
    # shellcheck disable=SC2016 # literal patterns
    case ${W[$k]} in
      *'$('* | *'`'*)
        mc_env_split "${W[$k]//[\"\'\\]/}"
        [[ ${W[$k]//[\"\'\\]/} =~ $RE_MC_WRITE_VERB || $MC_ES =~ $RE_MC_WRITE_VERB ]] && emit_deny "$MC_SETTINGS_DENY"
        ! mc_inplace_text "${W[$k]}" || emit_deny "$MC_REPO_WRAPPED_DENY"
        ;;
    esac
  done
  while [ "$si" -lt "${#SEG_S[@]}" ]; do
    segment_words "$si"
    MC_SEG=$si
    si=$((si + 1))
    [ "${#SW[@]}" -gt 0 ] || continue
    if [ "$named" = 1 ]; then
      # A loop or condition keyword opens a segment; the command after it is
      # the segment's own, and a loop's word list must hold no substitution,
      # which would run.
      case ${SW[0]} in
        for | done | fi | 'esac')
          for w in "${SW[@]}"; do
            # shellcheck disable=SC2016 # literal patterns
            case $w in *'$('* | *'`'*) emit_deny "$MC_SETTINGS_DENY" ;; esac
          done
          continue
          ;;
        do | then | else | elif | if | while | until | '!')
          SW=("${SW[@]:1}")
          SWL=("${SWL[@]:1}")
          SWS=("${SWS[@]:1}")
          [ "${#SW[@]}" -gt 0 ] || continue
          ;;
      esac
      if [ "${SWL[0]}" != 1 ]; then
        mc_resolve_word "${SW[0]}" || emit_deny "$MC_SETTINGS_DENY"
        SW[0]=$MC_RW
      fi
      # One of planwright's own scripts at the installed root reads what it is
      # handed, apart from the two that write configuration and those that run
      # it (a claude launch aside).
      if mc_installed_script "${SW[0]}"; then
        case ${SW[0]##*/} in install.sh | mc-config.sh) emit_deny "$MC_SETTINGS_DENY" ;; esac
        lc "${SW[0]##*/}"
        [[ $LC =~ ^$RE_MC_OWN_NAMES$ ]] && ! mc_launch_line 0 && emit_deny "$MC_SETTINGS_DENY"
        continue
      fi
      case ${SW[0]} in
        */*)
          case ${SW[0]} in
            /bin/[!/]* | /usr/bin/[!/]*) ;;
            *) emit_deny "$MC_SETTINGS_DENY" ;;
          esac
          ;;
      esac
      lc "${SW[0]##*/}"
      case $LC in
        cat | head | tail | jq | grep | egrep | fgrep | wc | ls | stat | diff | cmp | cut | tr | nl | tac | rev | column) ;;
        sed | find | gh) mc_reader_segment "$LC" || emit_deny "$MC_SETTINGS_DENY" ;;
        gsed) mc_reader_segment sed || emit_deny "$MC_SETTINGS_DENY" ;;
        *) emit_deny "$MC_SETTINGS_DENY" ;;
      esac
      continue
    fi
    mc_unwrap exact
    vx=$MC_VI
    envsi=$MC_ENV_SI envsep=$MC_ENV_SEP
    mc_unwrap
    vi=$MC_VI
    # A runner (a wrapper, xargs, a shell, find and the like) hands text to
    # another command: a write verb anywhere among its words refuses, bar the
    # command mc_unwrap found, whose operands are vetted below. xargs feeds
    # that command operands the guard never sees, so it refuses too.
    lc "${SW[0]//[\"\'\\]/}"
    runner=${LC##*/}
    if [ "$vi" -gt 0 ] || [[ $runner =~ $RE_MC_RUNNER ]] || { [[ $runner =~ $RE_MC_OPAQUE_RUNNER ]] && ! mc_launch_line 0; }; then
      k=0
      c=''
      ci=''
      for w in "${SW[@]}"; do
        # env's -S string opens a command of its own, its \_ a blank there.
        if [ "$k" = "$envsi" ]; then
          w=${w//\\_/ }
          w=${w//[\"\'\\]/}
          case $envsep:$w in
            1:*) w=" ; $w" ;;
            0:--*=*) w="${w%%=*}= ; ${w#*=}" ;;
            *) w="${w%%S*}S ; ${w#*S}" ;;
          esac
        else
          w=${w//[\"\'\\]/}
        fi
        # The command found is vetted by its operands below; xargs's is not,
        # nor a word at or past env's -S string, whose command the string
        # names.
        if [ "$k" != 0 ] && [ "$k" = "$vi" ] && [ "$MC_XARGS" = 0 ] && [ "$envsi" -lt 0 ]; then
          lc "$w"
          [[ " ${LC##*/} " =~ $RE_MC_RUNNER_WORDS ]] && w=CMD
        fi
        # An in-place editor found here is vetted the same way, the runner
        # itself among them (perl and awk run text too). xargs's command and
        # the command after a find -exec open a statement; a word holding a
        # command string (a shell's -c text) is read as one of its own. So
        # does the command an exact reading of the wrapper options finds where
        # it is not mc_unwrap's (a value read as the command). At or past
        # env's -S string, mc_unwrap's word is the string itself or an
        # argument of its command, save xargs's, which still opens a statement.
        if [ "$k" = "$vi" ] && [ "$MC_XARGS" = 0 ] && [ "$envsi" -lt 0 ]; then
          ci="$ci CMD "
        elif { [ "$k" = "$vi" ] && { [ "$envsi" -lt 0 ] || [ "$MC_XARGS" = 1 ]; }; } || [ "$k" = "$vx" ]; then
          ci="$ci ; $w "
        else
          ci="$ci $w "
        fi
        case $w in -exec | -execdir | -ok | -okdir) ci="$ci ; " ;; esac
        case $w in
          *[[:space:]\;\&\|\(\)\`]*)
            ! mc_inplace_text "$w" || emit_deny "$MC_REPO_WRAPPED_DENY"
            # An option's or a setting's command string: env -S<string> and
            # --split-string=<string>, ssh's ProxyCommand=<string>.
            case $w in *=*) ! mc_inplace_text "${w#*=}" || emit_deny "$MC_REPO_WRAPPED_DENY" ;; esac
            case $w in
              -S* | -[!-]*S*)
                ! mc_inplace_text "${w#*S}" || emit_deny "$MC_REPO_WRAPPED_DENY"
                # A string glued to any runner's -S cluster counts too.
                shopt -s nocasematch
                [[ " ${w#*S} " =~ $RE_MC_RUNNER_WORDS ]] && emit_deny "$MC_WRAPPED_DENY"
                shopt -u nocasematch
                ;;
            esac
            ;;
        esac
        k=$((k + 1))
        c="$c $w "
      done
      # A package manager's or make's install subcommand is no install(1)
      # (SUBCMD stands in for it); under find, xargs or parallel a manager's
      # name may be an argument, so it counts there only as itself.
      re='(^|[[:space:];&|(])((make|npm|pnpm|yarn|pip|pip3|pipx|uv|gem|cargo|go|brew|apt|apt-get|dnf|yum|mise|bundle|poetry|composer)([[:space:]]+-[^[:space:]]*)*)[[:space:]]+install([[:space:];&|)]|$)'
      case $runner in find | xargs | parallel) ;; *)
        while [[ $c =~ $re ]]; do
          c=${c/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[1]}${BASH_REMATCH[2]} SUBCMD${BASH_REMATCH[5]}"}
        done
        ;;
      esac
      m=1
      mc_env_split "$c"
      c=$MC_ES
      shopt -s nocasematch
      [[ $c =~ $RE_MC_RUNNER_WORDS ]] && m=0
      shopt -u nocasematch
      [ "$m" = 1 ] || emit_deny "$MC_WRAPPED_DENY"
      ! mc_inplace_text "$ci" || emit_deny "$MC_REPO_WRAPPED_DENY"
      if [ "$vi" -lt "${#SW[@]}" ]; then
        lc "${SW[$vi]//[\"\'\\]/}"
        rmode=''
        # eval's words are one command; an opaque runner's command sits
        # somewhere among its words.
        if [ "${LC##*/}" = eval ]; then
          rmode=lead
        elif [[ ${LC##*/} =~ $RE_MC_OPAQUE_RUNNER ]]; then
          mc_launch_line "$vi" || rmode=word
        elif [[ ${LC##*/} =~ ^((ba|z|da|k|mk|fi)?sh|source|\.)$ ]] && mc_shell_runs_own $((vi + 1)); then
          # A shell given one of planwright's own by path runs or sources it.
          rmode=word
        fi
        if [ -n "$rmode" ]; then
          c=''
          for w in "${SW[@]:$((vi + 1))}"; do c="$c${w//[\"\'\\]/} "; done
          ! mc_inplace_text "$c" "$rmode" || emit_deny "$MC_REPO_WRAPPED_DENY"
        fi
      fi
    fi
    [ "$vi" -lt "${#SW[@]}" ] || continue
    w=${SW[$vi]}
    if mc_expands "$w"; then
      # A command word the command assigned a literal is that literal.
      mc_resolve_word "$w" || continue
      w=$MC_RW
    fi
    lc "${w//[\"\'\\]/}"
    verb=${LC##*/}
    # A g-prefixed name (Homebrew's GNU tools: gsed, gcp, gtar and the like)
    # is the same verb.
    case $verb in gcp | gmv | ginstall | gln | glink | gtee | gdd | grsync | gtruncate | gsed | gtar) verb=${verb#g} ;; esac
    inplace=0
    makes_link=0
    dest_may_link=0
    through=1
    outflag=''
    case $verb in
      ln | link)
        makes_link=1
        dest_may_link=1
        through=0
        ;;
      cp)
        through=0
        for w in "${SW[@]:$((vi + 1))}"; do
          case $w in
            -t*) ;;
            --symbolic-link | --link)
              makes_link=1
              dest_may_link=1
              ;;
            --archive | --no-dereference | --recursive | --preserve=*links*) dest_may_link=1 ;;
            -[!-]*)
              case $w in *[sl]*) makes_link=1 ;; esac
              case $w in *[sladPRr]*) dest_may_link=1 ;; esac
              ;;
          esac
        done
        ;;
      rsync)
        through=0
        for w in "${SW[@]:$((vi + 1))}"; do
          case $w in
            --archive | --links) dest_may_link=1 ;;
            -[!-]*) case $w in *[al]*) dest_may_link=1 ;; esac ;;
          esac
        done
        ;;
      mv)
        # mv carries over what each source is; a link, a directory or a
        # source the guard cannot place could make the destination a link.
        through=0
        for w in "${SW[@]:$((vi + 1))}"; do
          case $w in -*) continue ;; esac
          w=${w//[\"\'\\]/}
          if mc_expands "$w" || ! mc_tilde "$w"; then
            dest_may_link=1
            continue
          fi
          w=$MC_TW
          case $w in /*) ;; *) w=${MC_BASES[0]:-.}/$w ;; esac
          if [ -L "$w" ] || [ -d "$w" ] || [ ! -e "$w" ]; then dest_may_link=1; fi
        done
        ;;
      install) through=0 ;;
      tee | dd | truncate) ;;
      # Each output option: its short letters, then its long names. The
      # bracketed letters keep the static no-network-client check from reading
      # these names as a client the guard runs.
      sort) outflag='o --output' ;;
      c[u]rl) outflag='oDc --output --output-dir --dump-header --cookie-jar --trace --trace-ascii --stderr --libcurl --etag-save --alt-svc --hsts' ;;
      w[g]et) outflag='OPoa --output-document --directory-prefix --output-file --append-output --save-cookies --rejected-log' ;;
      tar) outflag='Cfg --directory --file --one-top-level= --listed-incremental --index-file --volno-file' ;;
      unzip) outflag='d' ;;
      sed)
        # The files an in-place run rewrites, read as sed's own parser reads
        # them; the operand scan below stays the posture screen's.
        if mc_inplace_targets sed "$((vi + 1))"; then
          for w in ${MC_IPT[@]+"${MC_IPT[@]}"}; do
            ! mc_write_word_refused "$w" 1 || emit_deny "$MC_REFUSAL"
          done
        fi
        for w in "${SW[@]:$((vi + 1))}"; do
          case $w in -i* | -[!-]*i* | --in-place*) inplace=1 ;; esac
        done
        [ "$inplace" = 1 ] || continue
        ;;
      *)
        # An in-place editor's files; any other verb writes nothing here.
        mc_inplace_targets "$verb" "$((vi + 1))" || continue
        for w in ${MC_IPT[@]+"${MC_IPT[@]}"}; do
          ! mc_write_word_refused "$w" 1 || emit_deny "$MC_REFUSAL"
        done
        continue
        ;;
    esac
    if [ -n "$outflag" ]; then
      mc_outflag_screen "$verb" "$outflag" "$((vi + 1))"
      continue
    fi
    # sed's first plain word is its script, which is no path.
    sedscript=0
    if [ "$verb" = sed ]; then
      sedscript=1
      for w in "${SW[@]:$((vi + 1))}"; do
        case $w in -e | -f | --expression | --file) sedscript=0 ;; esac
      done
    fi
    # opsr: per operand, the <repo> argument mc_write_word_refused takes; empty
    # leaves it to the operand's role, and dd marks dd's own of= operand. The
    # repository screen reads tee's and truncate's files, dd's of= file, and
    # cp's and mv's destinations; the other verbs here (rsync, install, ln)
    # pass the posture screen alone.
    rr=0
    case $verb in cp | mv | tee | dd | truncate) rr='' ;; esac
    ops=()
    opsr=()
    tdir=''
    k=0
    oend=0
    for w in "${SW[@]:$((vi + 1))}"; do
      # k: 1 when this word is the target directory, 2 when it is a file the
      # verb writes beside its operands, 3 when it is an option's value kept
      # among the operands, which the verb opens for no write, 4 when it is an
      # option's value the verb only reads and is no operand (a copy verb's
      # backup suffix, install's mode, owner and group).
      if [ "$k" = 1 ]; then
        k=0
        tdir=$w
        continue
      fi
      if [ "$k" = 2 ]; then
        k=0
        ! mc_write_word_refused "$w" 1 0 || emit_deny "$MC_REFUSAL"
        continue
      fi
      if [ "$k" = 3 ]; then
        k=0
        ops[${#ops[@]}]=$w
        opsr[${#opsr[@]}]=0
        continue
      fi
      # A copy verb's value-only option (a backup suffix, install's mode,
      # owner or group) is never an operand: GNU's parser permutes, so a
      # suffix after the destination (cp a dest -S .bak) would otherwise read
      # as the destination. It passes the posture screen as a word the verb
      # only reads.
      if [ "$k" = 4 ]; then
        k=0
        ! mc_write_word_refused "$w" 2 || emit_deny "$MC_REFUSAL"
        continue
      fi
      # After --, every word is an operand, an option's spelling included.
      if [ "$oend" = 0 ] && [ "$w" = -- ]; then
        oend=1
        continue
      fi
      if [ "$oend" = 1 ]; then
        if [ "$sedscript" = 1 ]; then
          sedscript=0
          continue
        fi
      else
        # truncate's size and reference file are values.
        case $verb:$w in
          truncate:--?*) ! mc_long_is "$w" 3 --size --reference || k=3 ;;
          truncate:-[!-]*)
            c=${w#-}
            case $c in *[rs]*) [ -n "${c#*[rs]}" ] || k=3 ;; esac
            ;;
          cp:--?* | mv:--?* | install:--?*) ! mc_long_is "$w" 4 --suffix || k=4 ;;
          cp:-[!-]* | mv:-[!-]* | install:-[!-]*)
            # The first letter of the cluster that takes a value takes the
            # rest of it, or the next word when it ends the cluster: t the
            # target directory (below), S a backup suffix and install's m, o
            # and g their values (read, k=4).
            c=${w#-}
            case $verb in install) vl='Smog' ;; *) vl='S' ;; esac
            # shellcheck disable=SC2295 # the bracket is a pattern of letters
            pre=${c%%[t$vl]*}
            if [ "${#pre}" -lt "${#c}" ] && [ "${c:${#pre}:1}" != t ]; then
              [ -n "${c:$((${#pre} + 1))}" ] || k=4
              continue
            fi
            ;;
        esac
        case $w in
          -e | -f | --expression | --file)
            # sed's script options; for any other verb these are plain flags.
            [ "$verb" != sed ] || sedscript=1
            continue
            ;;
          --?*)
            # rsync's log and batch files are written as well.
            case $verb:${w%%=*} in
              rsync:--log-file | rsync:--write-batch | rsync:--only-write-batch | rsync:--backup-dir | rsync:--partial-dir | rsync:--temp-dir)
                case $w in
                  *=*) ! mc_write_word_refused "${w#*=}" 1 0 || emit_deny "$MC_REFUSAL" ;;
                  *) k=2 ;;
                esac
                continue
                ;;
            esac
            # --target-directory in any abbreviation getopt_long accepts.
            case $verb in cp | mv | install | ln) ;; *) continue ;; esac
            c=--target-directory
            # shellcheck disable=SC2295 # the word is a literal prefix
            case $c in "${w%%=*}"*) ;; *) continue ;; esac
            case $w in *=*) tdir=${w#*=} ;; *) k=1 ;; esac
            continue
            ;;
          -[!-]*)
            # A t in a short cluster (-rt, -st) takes the rest of the cluster
            # or the next word as the target directory.
            case $verb in cp | mv | install | ln) ;; *) continue ;; esac
            c=${w#-}
            case $c in *t*) ;; *) continue ;; esac
            c=${c#*t}
            if [ -n "$c" ]; then tdir=$c; else k=1; fi
            continue
            ;;
          -*) continue ;;
          *)
            if [ "$sedscript" = 1 ]; then
              sedscript=0
              continue
            fi
            ;;
        esac
      fi
      # sed's in-place files were read by its own parser above; dd writes only
      # its of= file, named past that prefix.
      case $verb:$w in
        dd:of=*)
          ops[${#ops[@]}]=$w
          opsr[${#opsr[@]}]='dd'
          ;;
        dd:*)
          ops[${#ops[@]}]=$w
          opsr[${#opsr[@]}]=0
          ;;
        *)
          ops[${#ops[@]}]=$w
          opsr[${#opsr[@]}]=$rr
          ;;
      esac
    done
    # A copy verb's destination is its target directory or its last operand;
    # the rest it only reads. cp and rsync write each source into a
    # destination directory under the source's own name, through any link
    # already there.
    if [ -n "$tdir" ]; then
      ops[${#ops[@]}]=$tdir
      opsr[${#opsr[@]}]=$rr
    fi
    k=0
    for w in ${ops[@]+"${ops[@]}"}; do
      k=$((k + 1))
      if [ "$through" = 1 ]; then
        m=1
      elif [ "$k" != "${#ops[@]}" ]; then
        m=2
      elif [ "$dest_may_link" = 1 ]; then
        m=0
      else
        m=3
      fi
      ! mc_write_word_refused "$w" "$m" "${opsr[$((k - 1))]}" || emit_deny "$MC_REFUSAL"
    done
    case $verb in
      cp | rsync)
        # A recursive copy into a directory that already holds the tree (or a
        # copy of a directory's contents, src/. or rsync's src/ written in
        # place) writes through every link already there, which the guard
        # cannot list: refused when that directory exists, looked up from every
        # directory the command may run in. cp -T merges into the destination
        # itself.
        c=0 tmerge=0
        for w in "${SW[@]:$((vi + 1))}"; do
          case $verb:$w in
            cp:--recursive | cp:--archive | rsync:--inplace | rsync:--append*) c=1 ;;
            cp:--no-target-directory) tmerge=1 ;;
            cp:-[!-]*)
              case $w in *[raR]*) c=1 ;; esac
              case $w in *T*) tmerge=1 ;; esac
              ;;
          esac
        done
        dst=''
        [ "${#ops[@]}" -lt 2 ] || dst=${ops[$((${#ops[@]} - 1))]}
        dbases=()
        m=${dst//[\"\'\\]/}
        if [ "$c" = 1 ] && [ -n "$m" ] && ! mc_expands "$m"; then
          mc_tilde "$m" || emit_deny "$MC_LINK_DENY"
          case $MC_TW in
            /*) dbases[0]=$MC_TW ;;
            *)
              [ "$MC_BASES_OK" = 1 ] || emit_deny "$MC_LINK_DENY"
              for b in ${MC_BASES[@]+"${MC_BASES[@]}"}; do dbases[${#dbases[@]}]=${b%/}/$MC_TW; done
              ;;
          esac
        fi
        k=0
        for w in ${ops[@]+"${ops[@]}"}; do
          k=$((k + 1))
          [ "$k" -lt "${#ops[@]}" ] || break
          for m in ${dbases[@]+"${dbases[@]}"}; do
            case $verb:$tmerge:$w in
              *:*:*/. | *:*:. | *:*:*/.. | *:*:.. | rsync:*:*/ | cp:1:*) [ ! -d "$m" ] || emit_deny "$MC_LINK_DENY" ;;
              cp:*) [ ! -d "${m%/}/${w##*/}" ] || emit_deny "$MC_LINK_DENY" ;;
            esac
          done
          w=${w%/}
          ! mc_write_word_refused "${dst%/}/${w##*/}" 1 "$rr" || emit_deny "$MC_REFUSAL"
        done
        ;;
    esac
    # A link made here could put a plain name on posture for a later write.
    if [ "$makes_link" = 1 ]; then
      for w in ${ops[@]+"${ops[@]}"}; do
        ! mc_link_operand_refused "$w" "${ops[@]}" || emit_deny "$MC_REFUSAL"
      done
    fi
  done
  mc_copy_hazard 1
  return 0
}

# mc_repo_walk <dir> <how> — refuse when <dir> or an ancestor is a git work
# tree (it holds a .git entry) or a bare repository (HEAD, objects and refs).
mc_repo_walk() {
  ! mc_repo_ancestor "$1" \
    || emit_deny "mission control edits no repository, and this path $2 inside one; every change goes through a session it dispatches."
}

# mc_posture_path <path> <verb> — refuse a path naming a posture file or
# lying under a posture directory; <verb> completes the refusal's "this path
# <verb> one".
mc_posture_path() {
  local rc=1
  shopt -s nocasematch
  [[ $1 =~ $RE_MC_POSTURE_DIR ]] && rc=0
  [[ $1 =~ $RE_MC_INSTRUCTIONS_NAME ]] && rc=0
  shopt -u nocasematch
  if [ "$rc" = 0 ] || mc_settings_named "${1##*/}"; then
    emit_deny "mission control never writes a settings or configuration file, nor widens its own posture; this path $2 one. A settings change is handed to the operator ready to apply."
  fi
}

# mc_file_path <path> — one file-tool path: refuse a posture file, a path
# inside a repository (read lexically and, from its deepest existing
# directory, physically with the missing remainder kept), a symbolic link,
# and any path the guard cannot read.
mc_file_path() {
  local path=$1 d phys rest
  case $path in
    /*) ;;
    *) emit_deny 'this file-tool path is not absolute, so the guard cannot place it - refusing (fail closed). Name the file by its absolute path.' ;;
  esac
  while :; do
    case $path in
      *//*) path=${path//\/\//\/} ;;
      *) break ;;
    esac
  done
  case "$path/" in
    */./* | */../*) emit_deny 'this file-tool path carries a . or .. component, which the guard does not resolve - refusing (fail closed). Name the file by its plain absolute path.' ;;
  esac
  mc_posture_path "$path" is
  [ ! -L "$path" ] \
    || emit_deny 'this file-tool path is a symbolic link, which could reach a repository or a settings file - refusing (fail closed).'
  d=${path%/*}
  [ -n "$d" ] || d=/
  mc_repo_walk "$d" lies
  while [ ! -d "$d" ]; do
    d=${d%/*}
    [ -n "$d" ] || d=/
  done
  phys=$(cd -P -- "$d" 2>/dev/null && pwd) \
    || emit_deny 'the guard cannot resolve this file-tool path - refusing (fail closed).'
  [ "$phys" = "$d" ] && return 0
  rest=${path#"$d"}
  mc_repo_walk "$phys" resolves
  mc_posture_path "${phys%/}$rest" "resolves to"
}

# handle_file <payload> — an Edit, Write, MultiEdit or NotebookEdit call at the
# mission-control tier: every path field it carries passes mc_file_path.
handle_file() {
  local paths p n=0
  paths=$(printf '%s' "$1" | jq -r '.tool_input
    | if type == "object" then [.file_path, .notebook_path] else [] end
    | .[] | select(. != null)
    | if type == "string" and (test("[\u0000\n]") | not) then . else "unreadable" end' 2>/dev/null) || paths=''
  # A value that is not a plain one-line string comes through as a relative
  # word, which mc_file_path refuses.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    n=$((n + 1))
    mc_file_path "$p"
  done <<EOF
$paths
EOF
  [ "$n" -gt 0 ] \
    || emit_deny 'this file-tool payload names no file path the guard can read, so it cannot tell whether it writes a repository or a settings file - refusing (fail closed).'
  return 0
}

# mc_unparsed_command_names <command> — refuses, in text the guard cannot
# parse, a statement whose command name is a bare variable that is not a plain
# literal the command assigned: it could be git or gh.
mc_unparsed_command_names() {
  # shellcheck disable=SC2016 # a regex; `$` is literal
  local rest=$1 word re='(^|[;&|]|'$'\n'')[[:space:]]*(\$([{][A-Za-z_][A-Za-z0-9_]*[}]|[A-Za-z_][A-Za-z0-9_]*))([[:space:];&|]|$)'
  MC_CMD=$1
  while [[ $rest =~ $re ]]; do
    word=${BASH_REMATCH[2]}
    rest=${rest#*"${BASH_REMATCH[0]}"}
    mc_resolve_word "$word" \
      || emit_deny "this command's name is an expansion the guard cannot read ($(sanitize_printable "$word" 'unprintable')), in text it cannot parse, so it could be git or gh - refusing (fail closed). Write the command name literally."
  done
  return 0
}

# --------------------------------------------------------------------------
# The worker's own branch sync. scripts/worker-branch-sync.sh runs the two
# worktree acts the worker profile's deny floor keeps from raw git (git reset
# --hard to the branch's own remote-tracking ref, and a fast-forward to a
# descendant commit); it writes no remote. The floor stays as it is and this
# arm admits only the helper: at the worker tier, run as its own command or
# after cd only, by the installed copy's path (or $CLAUDE_PLUGIN_ROOT's), with
# literal arguments in its own grammar, in the session's own checkout on its
# unit branch outside the protected set, where the launch-written session
# record names that checkout and branch. The helper repeats these checks and
# adds the ones only the moment of the act can answer (a shared branch, a
# clean tree, unpushed_rewrite before a reset drops a local commit). Any other
# run is refused; a mention that runs nothing (a read, a stage, a test of it)
# passes to the ordinary rules.

SYNC_FILE=worker-branch-sync.sh
SYNC_FORM="<installed root>/scripts/worker-branch-sync.sh reset origin/<branch>, ff <full sha>, or push --force-with-lease=<branch>:<full sha> --force-if-includes"
RE_SYNC_SCRIPT='^\$\{?CLAUDE_PLUGIN_ROOT\}?/scripts/worker-branch-sync\.sh$'

# branch_sync_run <text> — 0 when the text runs the helper as a command. A
# command the tokenizer reads is judged by its segments: a command word naming
# the helper, a wrapper or shell with a word naming it, or a shell or runner
# reading its script from stdin. Any other text falls back to the raw reading,
# with line splices, quotes and backslashes dropped first.
SYNC_WRAPPERS=' bash sh zsh dash ksh mksh fish busybox env sudo doas xargs nohup nice ionice taskset chrt prlimit numactl timeout gtimeout stdbuf setsid chronic watch flock unbuffer caffeinate strace ltrace chroot unshare systemd-run fakeroot parallel find script ssh tmux screen source . make python perl ruby node awk gawk mawk nawk eval su runuser trap alias full-suite-run.sh fleet-dispatch-env.sh detached-run.sh bounded-run.sh compute-route.sh '
SYNC_STDIN=' bash sh zsh dash ksh mksh fish busybox eval source . xargs parallel '
branch_sync_run() {
  local t=${1//\\"$NL"/} si=0 w b rc=1
  t=${t//[\"\'\\]/}
  case $t in *[Ww][Oo][Rr][Kk][Ee][Rr]-[Bb][Rr][Aa][Nn][Cc][Hh]-[Ss][Yy][Nn][Cc]*) ;; *) return 1 ;; esac
  if ! tokenize "$1"; then
    shopt -s nocasematch
    ! raw_force_push_call "$t" worker-branch-sync || rc=0
    shopt -u nocasematch
    return "$rc"
  fi
  while [ "$si" -lt "${#SEG_S[@]}" ]; do
    segment_words "$si"
    si=$((si + 1))
    [ "${#SW[@]}" -gt 0 ] || continue
    lc "${SW[0]##*/}"
    b=$LC
    case $b in worker-branch-sync*) return 0 ;; esac
    case $SYNC_WRAPPERS in *" ${b%%[0-9.]*} "* | *" $b "*) ;; *) continue ;; esac
    sync_wrapped_run "$b" && return 0
  done
  return 1
}

# sync_wrapped_run <wrapper> — 0 when the wrapper segment in SW may run the
# helper. Any command string naming it counts, read as text. A shell runs its
# script operand (with -n nothing, with none its stdin); find runs only its
# -exec family's commands; an interpreter reads its operand as a program; eval,
# source, trap and alias run their first operand. Any other wrapper fails
# closed: a later word naming the helper counts, whatever option values stand
# between, until a word names what it wraps: a shell, find, an interpreter or
# eval-like word is then read as that kind, and a read-only tool
# (SYNC_READERS), whose arguments are only files, runs nothing.
SYNC_READERS=' shellcheck shfmt wc cat grep egrep fgrep rg head tail sed less ls stat file diff cmp git md5sum sha1sum sha256sum shasum b2sum nl od cut tr realpath readlink basename dirname '
sync_kind() { # <word> — set SK to the kind sync_wrapped_run reads it as
  case $1 in
    bash | sh | zsh | dash | ksh | mksh | fish) SK=shell ;;
    find) SK='find' ;;
    awk | gawk | mawk | nawk | perl | ruby | node | python | make) SK=interp ;;
    eval | source | . | trap | alias) SK=first ;;
    *) SK=wrap ;;
  esac
}
sync_wrapped_run() {
  local b=$1 k=1 n=${#SW[@]} w kind first='' noexec=0 opt_c=0 skip=0 rc=1 SK infind=0
  sync_kind "$b"
  kind=$SK
  while [ "$k" -lt "$n" ]; do
    lc "${SW[$k]}"
    w=$LC
    k=$((k + 1))
    if [ "$skip" = 1 ]; then
      skip=0
      continue
    fi
    # A find action's command ends at its ; or +, where find's own words resume.
    if [ "$infind" = 1 ]; then
      case $w in
        ';' | '\;' | '+')
          kind='find'
          first=''
          continue
          ;;
      esac
    fi
    case $w in
      *[[:space:]\;\&\|\(\)\`]*)
        shopt -s nocasematch
        ! raw_force_push_call "${w//[\"\'\\]/}" worker-branch-sync || rc=0
        shopt -u nocasematch
        [ "$rc" = 1 ] || return 0
        continue
        ;;
    esac
    case $kind in
      reader) ;;
      shell)
        [ -z "$first" ] || continue
        case $w in
          -o | +o | -O | +O | --rcfile | --init-file) skip=1 ;;
          --*) ;;
          [-+]*)
            case $w in *n*) noexec=1 ;; esac
            case $w in *c*) opt_c=1 ;; esac
            case $w in *o | *O) skip=1 ;; esac
            ;;
          *)
            first=$w
            case ${w##*/} in worker-branch-sync*) [ "$noexec" = 1 ] || return 0 ;; esac
            # A script that is itself a wrapper runs what follows it.
            case $noexec:$SYNC_WRAPPERS in 0:*" ${w##*/} "*) kind=wrap first='' ;; esac
            ;;
        esac
        ;;
      find)
        # An -exec family action's command is wrapped like any other.
        case $w in -exec | -execdir | -ok | -okdir)
          kind=wrap
          infind=1
          ;;
        esac
        ;;
      interp) ;;
      first)
        [ -z "$first" ] || continue
        case $w in -*) continue ;; esac
        first=$w
        case ${w##*/} in worker-branch-sync*) return 0 ;; esac
        ;;
      *)
        case $w in -* | [A-Za-z_]*=*) continue ;; esac
        case ${w##*/} in worker-branch-sync*) return 0 ;; esac
        case $SYNC_READERS in
          *" ${w##*/} "*)
            [ "$infind" = 1 ] || return 1
            kind=reader
            continue
            ;;
        esac
        sync_kind "${w##*/}"
        [ "$SK" = wrap ] || kind=$SK
        ;;
    esac
  done
  [ "$kind" = shell ] && [ -z "$first" ] && [ "$opt_c" = 0 ] && [ "$noexec" = 0 ] && return 0
  return 1
}

# sync_installed <path> — 0 when the absolute path is the installed helper
# (installed_copy): a copy elsewhere would run that directory's
# protected-branch.sh.
sync_installed() {
  lc "${1##*/}"
  [ "$LC" = "$SYNC_FILE" ] && installed_copy "$1"
}

# sync_record_set <text> — 0 when a worker's command sets, exports, reads into
# or clears the session-record variable: the record is the launcher's, and this
# guard's unit and sync checks read the one the session started with.
SYNC_REC=PLANWRIGHT_WORKER_SESSION_RECORD
SYNC_SETTERS=' export declare typeset readonly local read unset readarray mapfile getopts env printf '
sync_record_set() {
  local t=${1//[\"\'\\]/} si=0 k e w b
  case $t in *"$SYNC_REC"*) ;; *) return 1 ;; esac
  if ! tokenize "$1"; then
    [[ $t =~ $SYNC_REC\+?= ]] && return 0
    [[ $t =~ (^|[^A-Za-z0-9_])(export|declare|typeset|readonly|local|read|unset|readarray|mapfile|getopts|-v)[[:space:]][^\;\&\|]*$SYNC_REC ]]
    return
  fi
  while [ "$si" -lt "${#SEG_S[@]}" ]; do
    k=${SEG_S[$si]} e=${SEG_E[$si]}
    while [ "$k" -lt "$e" ]; do
      case ${W[$k]} in
        "$SYNC_REC="* | "$SYNC_REC+="*) return 0 ;;
        [A-Za-z_]*=*) k=$((k + 1)) ;;
        *) break ;;
      esac
    done
    segment_words "$si"
    si=$((si + 1))
    [ "${#SW[@]}" -gt 0 ] || continue
    b=${SW[0]##*/}
    case $SYNC_SETTERS in
      *" $b "*)
        for w in "${SW[@]:1}"; do
          case $w in "$SYNC_REC" | "$SYNC_REC="* | "$SYNC_REC+="*) return 0 ;; esac
        done
        ;;
    esac
    case $SYNC_STDIN in *" $b "*) [ "${#SW[@]}" -gt 1 ] || return 0 ;; esac
  done
  return 1
}

sync_refuse() {
  emit_deny "$1 Run it as $SYNC_FORM, as its own command or after cd only."
}

# branch_sync_check <command> — deny every run of the helper but the admitted
# one, which returns with no decision.
branch_sync_check() {
  local cmd=$1 si=0 eff=$PAYLOAD_CWD w a rtop
  [ "$TIER" = worker ] \
    || emit_deny "scripts/worker-branch-sync.sh syncs a dispatched worker's own unit branch and runs under the worker profile only; it is refused at this tier. Another pushed branch is rewritten by the tower, through scripts/tower-force-push.sh, on the operator's request, unless it is main, a protected branch, or a spec branch (a sign-off, amendment or spec-rework branch), which no tier rewrites."
  need_timeout
  tokenize "$cmd" || sync_refuse "this command runs scripts/worker-branch-sync.sh in a form the guard will not parse - refusing (fail closed)."
  [ "$HEREDOC_SUBST" = 0 ] || sync_refuse "this command runs scripts/worker-branch-sync.sh beside a here-document - refusing."
  case ${#SEG_S[@]} in
    1) ;;
    2)
      segment_words 0
      [ "${SEG_TERM[0]}" = '&&' ] && [ "${SEG_RD[0]}" = 0 ] && [ -z "${SEG_DOC[0]:-}" ] && [ "$SW_ASSIGN" = 0 ] \
        && [ "${#SW[@]}" = 2 ] && [ "${W[${SEG_S[0]}]}" = cd ] && [ "${SW[0]}" = cd ] && [ "${SWL[1]}" = 1 ] \
        || sync_refuse "this command runs scripts/worker-branch-sync.sh after something other than one plain cd joined by && - refusing."
      case ${SW[1]} in
        /*) eff=${SW[1]} ;;
        -*) sync_refuse "this command runs scripts/worker-branch-sync.sh after a cd the guard cannot place - refusing." ;;
        *) eff="$PAYLOAD_CWD/${SW[1]}" ;;
      esac
      [ -d "$eff" ] && [ -x "$eff" ] \
        || sync_refuse "this command runs scripts/worker-branch-sync.sh after a cd into a directory that cannot be entered - refusing."
      si=1
      ;;
    *) sync_refuse "this command runs scripts/worker-branch-sync.sh beside other commands - refusing." ;;
  esac
  segment_words "$si"
  [ "${#SW[@]}" -gt 0 ] && [ "${W[${SEG_S[$si]}]}" = "${SW[0]}" ] && [ "$SW_ASSIGN" = 0 ] && [ "$SW_WRAPPED" = 0 ] \
    && [ "${SEG_RD[$si]}" = 0 ] && [ -z "${SEG_DOC[$si]:-}" ] && [ -z "${SEG_TERM[$si]}" ] \
    || sync_refuse "this command runs scripts/worker-branch-sync.sh through a prefix, an assignment, a redirect or a wrapper - refusing."
  w=${SW[0]}
  if [ "${SWL[0]}" = 1 ]; then
    case $w in
      /*) ;;
      *) sync_refuse "this command names scripts/worker-branch-sync.sh by a relative path, which could be a worktree copy - refusing." ;;
    esac
    lc "${w##*/}"
    if [ "$LC" != "$SYNC_FILE" ] || ! sync_installed "$w"; then
      sync_refuse "this command runs a $(sanitize_printable "${w##*/}" 'script') that is not the installed scripts/worker-branch-sync.sh (a copy in a worktree or elsewhere carries none of its checks) - refusing."
    fi
  else
    [[ $w =~ $RE_SYNC_SCRIPT ]] \
      || sync_refuse "this command names scripts/worker-branch-sync.sh through an expansion other than \$CLAUDE_PLUGIN_ROOT - refusing (fail closed)."
  fi
  for a in "${SWL[@]:1}"; do
    [ "$a" = 1 ] || sync_refuse "this command passes scripts/worker-branch-sync.sh an argument that is not a plain literal - refusing (fail closed)."
  done
  # Its usage text acts on nothing.
  case "${SW[1]:-}:${#SW[@]}" in
    --help:2 | -h:2) return 0 ;;
  esac

  on_unit_branch "$eff" 'this run of scripts/worker-branch-sync.sh'
  record_usable "$UNIT_TOP" \
    || emit_deny "scripts/worker-branch-sync.sh runs only for a dispatched worker whose launch-written session record (the one PLANWRIGHT_WORKER_SESSION_RECORD names to this guard, this user's own file outside the worktree) names its worktree and unit branch, and this session has no usable one - refusing. Leave the sync to the operator and name it in your handoff."
  record_field unit_branch && [ "$RF" = "$UNIT_BRANCH" ] \
    || emit_deny "this session's record does not name $(sanitize_printable "$UNIT_BRANCH" 'the unit branch') as its one unit branch, so scripts/worker-branch-sync.sh is refused here."
  record_field worktree_root \
    && rtop=$(cd -P -- "$RF" 2>/dev/null && pwd) && [ "$rtop" = "$(cd -P -- "$UNIT_TOP" 2>/dev/null && pwd)" ] \
    || emit_deny "this session's record does not name this checkout ($(sanitize_printable "$UNIT_TOP" 'the worktree')) as its one worktree, so scripts/worker-branch-sync.sh is refused here."

  case ${SW[1]:-} in
    reset)
      [ "${#SW[@]}" = 3 ] && [ "${SW[2]}" = "origin/$UNIT_BRANCH" ] \
        || sync_refuse "reset takes origin/$(sanitize_printable "$UNIT_BRANCH" '<branch>'), this branch's own remote-tracking ref, and nothing else - refusing."
      ;;
    ff)
      a=${SW[2]:-}
      case $a in *[!0-9a-f]*) a='' ;; esac
      if [ "${#SW[@]}" != 3 ] || { [ "${#a}" != 40 ] && [ "${#a}" != 64 ]; }; then
        sync_refuse "ff takes the full SHA of a commit descending from HEAD, and nothing else - refusing."
      fi
      ;;
    push)
      # The literal grammar alone: the helper itself re-reads the launch
      # record, the lease, the authors and the PR before it pushes.
      a=${SW[2]:-}
      a=${a#--force-with-lease=}
      local lb=${a%:*} ls=${a##*:}
      case $ls in *[!0-9a-f]*) ls='' ;; esac
      if [ "${#SW[@]}" != 4 ] || [ "${SW[2]}" = "$a" ] || [ "${SW[3]}" != --force-if-includes ] \
        || [ "$lb" != "$UNIT_BRANCH" ] || { [ "${#ls}" != 40 ] && [ "${#ls}" != 64 ]; }; then
        sync_refuse "push takes --force-with-lease=$(sanitize_printable "$UNIT_BRANCH" '<branch>'):<the full SHA of the tip the rewrite started from> then --force-if-includes, and nothing else (no remote, refspec, + form, or other option) - refusing."
      fi
      ;;
    *) sync_refuse "scripts/worker-branch-sync.sh has the verbs push, reset and ff only - refusing." ;;
  esac
}

handle_bash() {
  local cmd=$P_CMD
  if [ "$P_CMD_OK" != 1 ] || [ -z "$cmd" ]; then
    unparsed_evidence "$1" && emit_deny 'this Bash payload carries no readable command string and its raw content names a reserved act - refusing (fail closed).'
    mc_settings_named "$1" && emit_deny "$MC_SETTINGS_DENY"
    return 0
  fi
  [ "$TIER" != mission-control ] || mc_settings_screen "$cmd"
  # No git, no gh, no merge-helper, force-push-helper, or glob spelling
  # anywhere, even with quotes and escapes removed, and no expansion beside
  # a reserved subcommand: nothing this guard classifies, so no parse and no
  # read.
  # A line splice joins the words on either side, so it goes before the quotes.
  local bare=${cmd//\\"$NL"/} hit=0
  bare=${bare//[\"\'\\]/}
  shopt -s nocasematch
  case $bare in
    # The last two are the branch-sync screens' (sync_record_set, branch_sync_run).
    *git* | *gh* | *merge-ad* | *--for-merge* | *tower-force-push* | *kickoff-spec* | *worker-branch-sync* | *_session_record*) hit=1 ;;
    # A glob or brace word could still name the merge helper.
    *admitted* | *'*'* | *'?'* | *'['* | *'{'*) hit=1 ;;
    *'$'* | *'`'*)
      case $bare in
        *merge* | *pull* | *rebase* | *push* | *commit* | *ready* | *api*) hit=1 ;;
      esac
      ;;
  esac
  shopt -u nocasematch
  # Any expansion can assemble a command word, so its command is parsed.
  case $cmd in *'$'* | *'`'*) hit=1 ;; esac
  [ "$hit" = 1 ] || return 0
  case $P_CWD_TYPE in
    absent) PAYLOAD_CWD=$PWD ;;
    string)
      if [ -n "$P_CWD" ]; then
        PAYLOAD_CWD=$P_CWD CWD_REPORTED=1
      else
        PAYLOAD_CWD=$PWD
      fi
      ;;
    *)
      unparsed_evidence "$cmd" && emit_deny 'this Bash payload carries a malformed cwd and its command names a reserved act - refusing (fail closed).'
      return 0
      ;;
  esac
  # Neither screen below tokenizes a command past the length bound.
  if [ "${#cmd}" -gt "$MAX_CMD_LEN" ]; then
    case $bare in
      *[Ww][Oo][Rr][Kk][Ee][Rr]-[Bb][Rr][Aa][Nn][Cc][Hh]-[Ss][Yy][Nn][Cc]* | *"$SYNC_REC"*)
        sync_refuse 'this command is too long for the guard to analyze, and it names scripts/worker-branch-sync.sh or its session-record variable - refusing.'
        ;;
    esac
  else
    [ "$TIER" != worker ] || ! sync_record_set "$cmd" \
      || emit_deny 'this command sets or clears PLANWRIGHT_WORKER_SESSION_RECORD, the session record the launcher wrote, which this guard reads its unit and sync checks from - refusing. Run commands under the record the session started with.'
  fi
  if [ "${#cmd}" -le "$MAX_CMD_LEN" ] && branch_sync_run "$cmd"; then
    branch_sync_check "$cmd"
    return 0
  fi
  # Where the parse is unavailable the whole text is screened, here-document
  # bodies included: only the parse can tell a body bash runs from one it
  # hands to a command as data.
  if [ "${#cmd}" -gt "$MAX_CMD_LEN" ]; then
    unparsed_evidence "$cmd" && deny_unanalyzable 'this command is too long for the guard to analyze'
    return 0
  fi
  if ! tokenize "$cmd"; then
    [ "$TIER" != mission-control ] || mc_unparsed_command_names "$cmd"
    unparsed_evidence "$cmd" \
      && deny_unanalyzable 'this command uses a construct the guard will not analyze (command or process substitution, backticks, ANSI-C quoting, grouping, or a here-document whose end the guard cannot place)'
    return 0
  fi
  if [ "$HEREDOC_SUBST" = 1 ]; then
    raw_evidence "$cmd" \
      && deny_unanalyzable 'this command carries an unquoted here-document whose body runs a substitution'
  fi
  # A word that carries substitution text is inert as a word, but an
  # arithmetic context (let, declare -i, a [[ ]] numeric test) evaluates it
  # again and runs it.
  local w subst=0 arith=0
  for w in "${W[@]}"; do
    # shellcheck disable=SC2016 # the literal `$(` is the pattern
    case $w in
      *'$('* | *'`'*) subst=1 ;;
    esac
    case $w in
      let | '[[' | -eq | -ne | -lt | -le | -gt | -ge | -i | -[!-]*i*) arith=1 ;;
    esac
  done
  if [ "$subst" = 1 ] && [ "$arith" = 1 ]; then
    raw_evidence "$cmd" \
      && deny_unanalyzable 'this command evaluates text carrying a substitution in an arithmetic context'
  fi
  classify_segments
  [ -z "$DENY_NOW" ] || emit_deny "$DENY_NOW"
  [ "${#PENDING[@]}" = 0 ] && return 0
  need_timeout
  eval_pending
}

emit_deny_internal() {
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"planwright policy-guard: the guard stopped before it reached a decision (an internal error or a signal), so this call could not be checked against the policy - refusing (fail closed). Retry; report a guard that keeps failing on the same command."}}'
  exit 0
}

# A signal mid-evaluation, or a crash (a non-zero exit with no decision),
# refuses rather than leaving the call undecided, which Claude Code would let
# through. main runs in a subshell so a crash returns here.
trap 'emit_deny_internal' HUP INT TERM
trap 'exit 0' PIPE

PG_OUT=$(main "$@")
PG_RC=$?
if [ -n "$PG_OUT" ]; then
  printf '%s\n' "$PG_OUT"
elif [ "$PG_RC" != 0 ]; then
  case ${1:-} in
    worker | tower | mission-control) emit_deny_internal ;;
  esac
fi
exit 0
