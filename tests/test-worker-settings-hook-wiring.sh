#!/bin/bash
# Tests for wiring the deterministic auto-approve hook into the worker-settings
# profile (worker-permission-ergonomics Task 2; REQ-C1.1, REQ-C1.2, REQ-C1.3,
# REQ-A1.3). Task 1 shipped scripts/worker-command-guard.sh (the PreToolUse hook
# that auto-approves an enumerated known-safe Bash command set and defers
# everything else); Task 2 wires it into config/worker-settings.json — the
# existing human-reviewed worker-permissions fragment — without touching the
# deny block or the plugin-global hooks/hooks.json.
#
# This is the JSON-shape assertion Task 2's Done-when calls for: it confirms the
# hook is present and correctly shaped in worker-settings.json and ABSENT from
# the plugin-global hooks/hooks.json (worker-scoped only, REQ-C1.2), that
# defaultMode stays `default` and the deny block matches its pinned list
# (REQ-C1.1, REQ-A1.3), and that _about documents the hook and its posture
# (REQ-C1.3). It also pins the policy guard's wiring and the deny block's floor.
#
# Runs standalone: ./tests/test-worker-settings-hook-wiring.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
worker_settings="$REPO_ROOT/config/worker-settings.json"
plugin_hooks="$REPO_ROOT/hooks/hooks.json"
hook_script="$REPO_ROOT/scripts/worker-command-guard.sh"

# The hook script's repo-relative path, as it appears in the wiring reference.
HOOK_REL="scripts/worker-command-guard.sh"

failures=0

fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() {
  echo "ok: $1"
}

if ! command -v jq >/dev/null 2>&1; then
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
fi

for f in "$worker_settings" "$plugin_hooks"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: required file missing: $f" >&2
    exit 1
  fi
done

# --- REQ-C1.1: the fragment is valid Claude Code settings JSON --------------
if jq -e . "$worker_settings" >/dev/null 2>&1; then
  ok "config/worker-settings.json is valid JSON (REQ-C1.1)"
else
  fail "config/worker-settings.json is not valid JSON (REQ-C1.1)"
  # Nothing below can be trusted if the file does not parse.
  echo "$failures failure(s)" >&2
  exit 1
fi

# --- REQ-C1.1: a PreToolUse (Bash) hook references the script via
#     $CLAUDE_PLUGIN_ROOT -----------------------------------------------------
# The hook must live under a Bash matcher (it only analyzes Bash commands,
# REQ-A1.7) and reference the plugin script through $CLAUDE_PLUGIN_ROOT, so it
# resolves under a marketplace install. The quoting is required, not incidental:
# the command is shell-evaluated, so an unquoted path word-splits on a root
# containing a space and the hook silently never runs. Anchor the substrings into
# ONE contiguous pattern rather than testing each independently: two separate
# `test()`s could pass a malformed command that merely mentions both tokens in
# unrelated positions, which would not pin the exact wiring REQ-C1.1 requires.
#
# The BARE spelling is required and the braced one is refused. Claude Code
# consumes the literal `${CLAUDE_PLUGIN_ROOT}` token as a plugin-context
# substitution; this fragment reaches a worker through `--settings`, which
# carries no plugin context, so the braced form substitutes EMPTY and the hook
# silently never runs — every dispatched worker then prompts on every routine
# command. hooks/hooks.json keeps the braced form legitimately: that one IS
# delivered in plugin context. tests/test-settings-fragment-hook-expansion.sh
# pins the CLI behaviour this rule depends on.
if jq -e '
  (.hooks.PreToolUse // [])
  | map(select(.matcher == "Bash"))
  | map(.hooks[]? | select(.type == "command") | .command)
  | any(test("\"\\$CLAUDE_PLUGIN_ROOT\"/scripts/worker-command-guard\\.sh"))
' "$worker_settings" >/dev/null 2>&1; then
  ok "worker-settings carries a PreToolUse(Bash) hook referencing the script via \$CLAUDE_PLUGIN_ROOT (REQ-C1.1)"
else
  fail "worker-settings has no PreToolUse(Bash) command hook referencing \$CLAUDE_PLUGIN_ROOT/$HOOK_REL (REQ-C1.1)"
fi

# The braced spelling must not come back: it is the exact regression that made
# the auto-approve hook inert under --settings.
if jq -e '
  (.hooks.PreToolUse // [])
  | map(.hooks[]? | select(.type == "command") | .command)
  | any(test("\\$\\{CLAUDE_PLUGIN_ROOT\\}"))
' "$worker_settings" >/dev/null 2>&1; then
  fail "worker-settings uses the braced \${CLAUDE_PLUGIN_ROOT} spelling, which substitutes empty under --settings (REQ-C1.1)"
else
  ok "worker-settings avoids the braced spelling that substitutes empty under --settings"
fi

# The wiring must point at a hook script that actually exists (Task 1 shipped it).
if [ -f "$hook_script" ]; then
  ok "the referenced hook script $HOOK_REL exists (REQ-C1.1)"
else
  fail "the wired hook script $HOOK_REL does not exist (REQ-C1.1)"
fi

# --- human-gates REQ-G1.5: the policy guard, wired with the worker tier -----
# The deny-emitting policy guard learns its tier from this argument, so the
# tier word is part of the wiring: under the Bash matcher and under the MCP
# flip tool, in the same unbraced spelling as the command guard.
for pg_wire in 'Bash|worker bash' 'mcp__github__update_pull_request|worker mcp'; do
  pg_matcher=${pg_wire%%|*}
  pg_args=${pg_wire#*|}
  if jq -e --arg m "$pg_matcher" --arg a "$pg_args" '
    (.hooks.PreToolUse // [])
    | map(select(.matcher == $m))
    | map(.hooks[]? | select(.type == "command") | .command)
    | any(. == ("\"$CLAUDE_PLUGIN_ROOT\"/scripts/policy-guard.sh " + $a))
  ' "$worker_settings" >/dev/null 2>&1; then
    ok "worker-settings wires the policy guard on $pg_matcher as '$pg_args' (human-gates REQ-G1.5)"
  else
    fail "worker-settings does not wire \"\$CLAUDE_PLUGIN_ROOT\"/scripts/policy-guard.sh $pg_args on $pg_matcher (human-gates REQ-G1.5)"
  fi
done
# --- worker-permission-ergonomics REQ-F1.7: the hooks-directory file-tool hook
if jq -e '
  (.hooks.PreToolUse // [])
  | map(select(.matcher == "Edit|Write|MultiEdit|NotebookEdit"))
  | map(.hooks[]? | select(.type == "command") | .command)
  | any(. == "\"$CLAUDE_PLUGIN_ROOT\"/scripts/worker-hooks-edit-guard.sh")
' "$worker_settings" >/dev/null 2>&1; then
  ok "worker-settings wires worker-hooks-edit-guard.sh on the file-tool matcher (REQ-F1.7)"
else
  fail "worker-settings does not wire \"\$CLAUDE_PLUGIN_ROOT\"/scripts/worker-hooks-edit-guard.sh on Edit|Write|MultiEdit|NotebookEdit (REQ-F1.7)"
fi
if [ -x "$REPO_ROOT/scripts/worker-hooks-edit-guard.sh" ]; then
  ok "the wired hooks-directory guard exists and is executable"
else
  fail "the wired scripts/worker-hooks-edit-guard.sh is missing or not executable"
fi
if [ -x "$REPO_ROOT/scripts/policy-guard.sh" ]; then
  ok "the wired policy guard exists and is executable"
else
  fail "the wired scripts/policy-guard.sh is missing or not executable"
fi

# --- REQ-C1.1: defaultMode stays `default` ----------------------------------
mode="$(jq -r '.permissions.defaultMode // empty' "$worker_settings")"
if [ "$mode" = "default" ]; then
  ok "permissions.defaultMode is 'default' (REQ-C1.1)"
else
  fail "permissions.defaultMode is '$mode', expected 'default' (REQ-C1.1)"
fi

# --- REQ-C1.1 / REQ-A1.3: the deny block matches its pinned list -------------
# The deny block encodes planwright's floor (no PR merge, no force-push, no
# write to main, master, or a spec branch); the base merge and the never-pushed
# rewrites are left to the policy guard. This
# pins the deny array against the reviewed baseline with an order-sensitive
# compact string compare: `jq -cS` normalizes whitespace (and object-key
# order), but does NOT reorder array elements, so reordering the deny list
# fails here too. A LEGITIMATE future change to the deny block updates this
# pinned list in the same commit; an accidental Task-2 perturbation fails here.
# This is a SHAPE pin, not a semantic one: what each rule actually matches is
# asserted by tests/test-permission-matcher.sh's fixture table against the
# documented matcher model (guard-coverage Task 1, D-4, REQ-A1.1). Updating this
# baseline without a matching fixture row is what that test's dead-rule pass
# catches.
expected_deny='["Bash(gh pr merge:*)","Bash(gh pr ready --undo:*)","Bash(gh pr ready * --undo*)","Bash(git reset --hard:*)","Bash(git filter-branch:*)","Bash(git filter-repo:*)","Bash(git push --force:*)","Bash(git push --force*)","Bash(git push --force-with-lease:*)","Bash(git push -f:*)","Bash(git push * --force*)","Bash(git push * -f*)","Bash(git push * +*)","Bash(git push *:main)","Bash(git push *:main *)","Bash(git push * main)","Bash(git push * main *)","Bash(git push *refs/heads/main)","Bash(git push *refs/heads/main *)","Bash(git push *heads/main)","Bash(git push *heads/main *)","Bash(git push *:master)","Bash(git push *:master *)","Bash(git push * master)","Bash(git push * master *)","Bash(git push *heads/master)","Bash(git push *heads/master *)","Bash(git push *:planwright/*/spec)","Bash(git push *:planwright/*/spec *)","Bash(git push * planwright/*/spec)","Bash(git push * planwright/*/spec *)","Bash(git push *heads/planwright/*/spec)","Bash(git push *heads/planwright/*/spec *)","Bash(git push --mirror:*)","Bash(git push * --mirror*)","Bash(git push --all:*)","Bash(git push * --all*)","Bash(git push --mi*)","Bash(git push * --mi*)","Bash(git push --al*)","Bash(git push * --al*)","Bash(git push --b*)","Bash(git push * --b*)","Bash(git push * : *)","Bash(git * --no-verify*)","Bash(git * --no-veri*)","Bash(git commit -n*)","Bash(git commit * -n*)","Bash(git -c core.hooksPath*)","Bash(git -c core.hookspath*)","Bash(git * -c core.hooksPath*)","Bash(git * -c core.hookspath*)","Bash(git config core.hooksPath*)","Bash(git config core.hookspath*)","Bash(git config * core.hooksPath*)","Bash(git config * core.hookspath*)","Bash(git --config-env*)","Bash(git * --config-env*)","Bash(git * --hooks-path*)","Bash(git -* push*)","Bash(git -* commit*)","Bash(git -* reset*)","Bash(git -* filter-branch*)","Bash(git -* filter-repo*)","mcp__github__merge_pull_request","mcp__github__push_files","mcp__github__create_or_update_file","mcp__github__delete_file","mcp__*__merge_pull_request","mcp__*__send_message","mcp__*__*_send_message","mcp__*__reply","mcp__*__forward","Bash(git push --de*)","Bash(git push * --de*)","Bash(git push -d *)","Bash(git push * -d *)"]'
# The only entries the deny block gained since that baseline are the Read and
# Edit path rules for execution-bearing paths, the guard's session record and
# overlays, other processes' environments (REQ-F1.6, REQ-G1.8, REQ-E1.6), the
# user-level and system git config, the local-only backups folder, and the
# home's credential stores, then the session's own settings files, which the
# floor holds as a self-edit (core-rewrite REQ-D1.3), and the core's store,
# decision log, step records and installed plugin (core-rewrite REQ-C1.5). The
# worktree's .claude/ is otherwise closed by its named file kinds and folders.
expected_path_deny='["Edit(//**/.git)","Edit(//**/.git/**)","Edit(githooks/**/*)","Edit(.githooks/**/*)","Edit(.claude/*.json)","Edit(.claude/*.yml)","Edit(.claude/*.yaml)","Edit(.claude/*.md)","Edit(.claude/catalogs/**)","Edit(.claude/worktrees/**)","Edit(.claude/commands/**)","Edit(.claude/agents/**)","Edit(.claude/skills/**)","Edit(.claude/hooks/**)","Edit(.claude/workflows/**)","Edit(.claude/*.sh)","Edit(.claude/*.local/**)","Edit(.claude/allocation-petition*)","Edit(.claude/plugins/**)","Edit(.claude/planwright/**)","Edit(.claude/rules/**)","Edit(.claude/classifiers/**)","Edit(.claude/output-styles/**)","Edit(.claude/doctrine/**)","Edit(.claude/cards/**)","Edit(.claude/walkthroughs/**)","Edit(.claude/review-handoff*/**)","Edit(.claude/relay/**)","Edit(//**/.envrc)","Edit(//**/.tool-versions)","Edit(//**/.config/**)","Edit(//**/.mise/**)","Edit(//**/mise/config*.toml)","Edit(//**/mise/miserc*.toml)","Edit(//**/mise/conf.d/**)","Edit(//**/mise/tasks/**)","Edit(//**/mise.toml)","Edit(//**/.mise.toml)","Edit(//**/mise.*.toml)","Edit(//**/.mise.*.toml)","Edit(//**/.miserc*.toml)","Edit(//**/mise-tasks/**)","Edit(//**/.mise-tasks/**)","Edit(//**/mise*.lock)","Edit(//**/.local/share/mise/**)","Edit(//**/.local/state/mise/**)","Edit(//**/.cache/mise/**)","Edit(//**/Library/Caches/mise/**)","Edit(//usr/local/share/mise/**)","Edit(//tmp/**/mise/**)","Edit(//var/folders/**/mise/**)","Edit(//private/tmp/**/mise/**)","Edit(//private/var/folders/**/mise/**)","Edit(//**/lefthook/**)","Edit(//**/lefthook.*)","Edit(//**/lefthook-local.*)","Edit(//**/.lefthook/**)","Edit(//**/.lefthook.*)","Edit(//**/.lefthook-local/**)","Edit(//**/.lefthook-local.*)","Edit(//**/session-records/*.record)","Edit(~/.claude/plugins/data/*/core/**)","Edit(~/.claude/planwright/*/core/**)","Edit(//**/store/core.db*)","Edit(//**/store/decisions.jsonl)","Edit(//**/.claude/steps/**)","Edit(~/.claude/plugins/cache/**)","Edit(//**/planwright-opt-in.*)","Edit(//**/streamjson/**)","Edit(//**/planwright.yml)","Edit(//**/planwright.local.yml)","Edit(~/.gitconfig*)","Edit(~/.gitconfig*/**)","Edit(//**/etc/gitconfig)","Read(//proc/*/environ)","Read(//proc/*/task/*/environ)","Read(//**/.claude/backups.local)","Read(//**/.claude/backups.local/**)","Read(~/.ssh)","Read(~/.ssh/**)","Read(~/.gnupg)","Read(~/.gnupg/**)","Read(~/.aws)","Read(~/.aws/**)","Read(~/.kube)","Read(~/.kube/**)","Read(~/.azure)","Read(~/.azure/**)","Read(~/.password-store)","Read(~/.password-store/**)","Read(~/.docker)","Read(~/.docker/**)","Read(~/.oci)","Read(~/.oci/**)","Read(~/.local/share/keyrings)","Read(~/.local/share/keyrings/**)","Read(~/Library/Keychains)","Read(~/Library/Keychains/**)","Read(~/.config/gh)","Read(~/.config/gh/**)","Read(~/.config/hub)","Read(~/.config/hub/**)","Read(~/.config/op)","Read(~/.config/op/**)","Read(~/.config/gcloud)","Read(~/.config/gcloud/**)","Read(~/.config/rclone)","Read(~/.config/rclone/**)","Read(~/.config/doctl)","Read(~/.config/doctl/**)","Read(~/.config/glab-cli)","Read(~/.config/glab-cli/**)","Read(~/.config/github-copilot)","Read(~/.config/github-copilot/**)","Read(~/.netrc)","Read(~/.npmrc)","Read(~/.pypirc)","Read(~/.git-credentials)","Read(~/.dockercfg)","Read(~/.pgpass)","Read(~/.my.cnf)","Read(~/.s3cfg)","Read(~/.boto)","Read(~/.m2/settings*.xml)","Read(~/.composer/auth.json)","Read(~/.config/composer/auth.json)","Read(~/.config/containers/auth.json)","Read(~/.config/git/credentials)","Read(~/.cargo/credentials*)","Read(~/.gem/credentials)","Read(~/.terraform.d/credentials*)","Read(~/.vault-token)","Read(~/.claude/.credentials*)","Read(~/.claude.json*)","Read(~/.claude/backups)","Read(~/.claude/backups/.claude.json*)","Edit(~/.claude/settings*.json)"]'
path_rule_re='^(Read|Edit|Write|NotebookEdit)\('
actual_deny="$(jq -cS --arg re "$path_rule_re" '[.permissions.deny[] | select(test($re) | not)]' "$worker_settings")"
if [ "$actual_deny" = "$(printf '%s' "$expected_deny" | jq -cS .)" ]; then
  ok "the deny block's command and tool rules match their pinned list (REQ-C1.1, REQ-A1.3)"
else
  fail "the deny block's command and tool rules differ from their pinned list (REQ-C1.1, REQ-A1.3)"
  echo "  expected: $(printf '%s' "$expected_deny" | jq -cS .)" >&2
  echo "  actual:   $actual_deny" >&2
fi
actual_path_deny="$(jq -cS --arg re "$path_rule_re" '[.permissions.deny[] | select(test($re))]' "$worker_settings")"
if [ "$actual_path_deny" = "$(printf '%s' "$expected_path_deny" | jq -cS .)" ]; then
  ok "the deny block's path rules are exactly the pinned additions (REQ-F1.6, REQ-G1.8, REQ-E1.6)"
else
  fail "the deny block's path rules differ from the pinned additions (REQ-F1.6, REQ-G1.8, REQ-E1.6)"
  echo "  expected: $(printf '%s' "$expected_path_deny" | jq -cS .)" >&2
  echo "  actual:   $actual_path_deny" >&2
fi
# Mission control reads the backups folder for company-free research, so the
# deny stays in the worker profile alone.
for other in tower mission-control; do
  if jq -e '[.permissions.deny[]? | select(contains("backups.local"))] | length == 0' \
    "$REPO_ROOT/config/$other-settings.json" >/dev/null; then
    ok "the $other profile carries no backups.local deny"
  else
    fail "the $other profile denies the backups folder, which mission control reads"
  fi
done

# --- human-gates REQ-G1.2, REQ-G1.3: the floor stays, the grantable acts go --
# By meaning rather than by the pinned list above: every floor entry a profile
# can express is present, and no entry denies an act a policy value can grant
# a worker (the base merge and the never-pushed rewrites), since a profile
# deny would override the value.
for floor in 'Bash(gh pr merge:*)' 'Bash(gh pr ready --undo:*)' 'Bash(git push --force:*)' 'Bash(git push * +*)' \
  'Bash(git push * main)' 'Bash(git push * master)' 'Bash(git push * planwright/*/spec)' 'Bash(git push --mirror:*)' \
  mcp__github__merge_pull_request mcp__github__push_files mcp__github__create_or_update_file mcp__github__delete_file; do
  if jq -e --arg e "$floor" '.permissions.deny | index($e) != null' "$worker_settings" >/dev/null 2>&1; then
    ok "the floor entry $floor stays in the worker deny block (human-gates REQ-G1.3)"
  else
    fail "the worker deny block lost the floor entry $floor (human-gates REQ-G1.3)"
  fi
done
# Through the matcher model, so a rule of any shape that would refuse these
# spellings is caught, not only the shapes the profile carried before.
# shellcheck source=tests/lib/permission-matcher.sh
. "$REPO_ROOT/tests/lib/permission-matcher.sh"
if pm_load_rules "$(jq -r '.permissions.deny[]' "$worker_settings")" '' "$(jq -r '.permissions.allow[]' "$worker_settings")"; then
  for grantable in 'git merge origin/main' 'git pull origin main' 'git -C . merge origin/main' 'git rebase -i HEAD~3' \
    'git commit --amend --no-edit' 'git commit -m wip --amend' 'git commit --squash HEAD~1' 'git commit --fixup=HEAD~1'; do
    case $(pm_decide "$grantable") in
      allow | prompt) ok "the worker profile leaves '$grantable' to the policy guard (human-gates REQ-G1.2)" ;;
      deny) fail "the worker profile still denies '$grantable', an act a policy value can grant (human-gates REQ-G1.2)" ;;
      ask) fail "the worker profile asks on '$grantable', which would stall a headless worker the policy permits" ;;
      *) fail "the matcher model gave no decision for '$grantable'" ;;
    esac
  done
else
  fail "the worker deny and allow rules did not load into the matcher model"
fi

# --- human-gates REQ-C1.8, REQ-G1.5: the re-draft corrective helper ----------
# shellcheck source=tests/lib/redraft-helper-wiring.sh
. "$REPO_ROOT/tests/lib/redraft-helper-wiring.sh"
rh_wiring worker "$worker_settings" "$hook_script"

# --- REQ-C1.2: worker-scoped only — NOT in the plugin-global hooks.json ------
if jq -e . "$plugin_hooks" >/dev/null 2>&1; then
  plugin_hooks_valid=1
  ok "hooks/hooks.json is valid JSON (REQ-C1.2)"
else
  plugin_hooks_valid=0
  fail "hooks/hooks.json is not valid JSON (REQ-C1.2)"
fi
# The auto-approve hook must never be registered plugin-globally: that would
# load it into tower and human interactive sessions, the blast radius D-5/R7
# rejects. Assert the script is referenced nowhere in hooks/hooks.json.
if grep -q "worker-command-guard" "$plugin_hooks"; then
  fail "the auto-approve hook is registered in the plugin-global hooks/hooks.json (REQ-C1.2)"
else
  ok "the auto-approve hook is absent from the plugin-global hooks/hooks.json (REQ-C1.2)"
fi
# Structural belt-and-suspenders: no PreToolUse command entry in the
# plugin-global hooks references the guard script. Scoped to the guard script
# (not "no PreToolUse hook at all") so an unrelated future plugin-global
# PreToolUse hook does not falsely trip this — REQ-C1.2 forbids only the
# auto-approve hook plugin-globally, not every PreToolUse hook.
# Gate on plugin_hooks_valid: a non-zero `jq -e` exit on an INVALID JSON file
# is a parse error, not a passing structural assertion, so without this guard
# the `else` below would print a misleading `ok` on a corrupt hooks.json (the
# validity check above already fails the suite in that case).
if [ "$plugin_hooks_valid" -ne 1 ]; then
  : # skipped: hooks.json did not parse; the validity check above already failed
elif jq -e '
  (.hooks.PreToolUse // [])
  | map(.hooks[]? | .command // empty)
  | any(test("worker-command-guard"))
' "$plugin_hooks" >/dev/null 2>&1; then
  fail "a plugin-global PreToolUse entry references the auto-approve hook — worker-scoping breached (REQ-C1.2)"
else
  ok "no plugin-global PreToolUse entry references the auto-approve hook (REQ-C1.2)"
fi

# --- MCP allow entries: exact tool names only, never a wildcard -------------
# The shipped read-only MCP allow list is empty; an adopter adds exact names
# (docs/worker-mcp-reads.md), so a name pattern alone never approves a tool.
mcp_wild_filter='[.permissions.allow[]? | select(startswith("mcp__") and contains("*"))] | length == 0'
if jq -e "$mcp_wild_filter" "$worker_settings" >/dev/null 2>&1; then
  ok "no mcp__ allow entry carries a wildcard"
else
  fail "an mcp__ allow entry carries a wildcard"
fi
# The filter must catch a wildcard entry (a check that never fails measures nothing).
if printf '%s' '{"permissions":{"allow":["mcp__github__*"]}}' | jq -e "$mcp_wild_filter" >/dev/null 2>&1; then
  fail "the mcp__ wildcard filter missed a wildcard entry"
else
  ok "the mcp__ wildcard filter catches a wildcard entry"
fi

# --- REQ-C1.3: _about documents the hook and its posture --------------------
# Assert on distinctive LITERAL phrases (grep -F) rather than `.*`-bridged
# patterns: _about is a single long line, so an unbounded `.*` alternation
# silently matches across unrelated clauses. Each assertion below pins a fixed
# substring the rewrite must carry.
about="$(jq -r '._about // empty' "$worker_settings")"
require_phrase() {
  # require_phrase "<label> (REQ)" "<literal substring>"
  if printf '%s' "$about" | grep -qiF "$2"; then
    ok "$1"
  else
    fail "$1 — missing phrase: \"$2\""
  fi
}
if [ -z "$about" ]; then
  fail "worker-settings has no _about field (REQ-C1.3)"
else
  # The hook itself is named (REQ-C1.3).
  require_phrase "_about names the worker-command-guard hook (REQ-C1.3)" \
    "worker-command-guard.sh"
  # The three named properties the deliverable requires: no-LLM, allow-only,
  # deny-precedence (REQ-C1.3, task Done-when).
  require_phrase "_about documents the no-LLM property (REQ-C1.3)" "no-LLM"
  require_phrase "_about documents the allow-only property (REQ-C1.3)" "allow-only"
  require_phrase "_about documents the deny-precedence property (REQ-C1.3)" \
    "deny-precedence"
  # Human-sign-off posture (REQ-C1.3) — carried over from the pre-edit fragment.
  require_phrase "_about documents the human-sign-off posture (REQ-C1.3)" \
    "sign-off"
  # R7 mis-merge warning: do not merge the auto-approve stanza into a general
  # (tower/human) settings.json; worker-scoping is enforced only by where the
  # hook is wired (REQ-C1.2; brief §7 R7).
  require_phrase "_about warns against mis-merging the hook into a non-worker settings file (REQ-C1.2, R7)" \
    "worker-scoping is enforced only by where"
fi

# human-gates REQ-G1.14: the draft-branch rewrite's push never opens a
# profile's force-push deny. Every profile keeps its raw force and + refspec
# denies, and none allows or exempts the branch-sync helper by name (the worker
# reaches it through the command guard's installed-root approval alone).
for prof in worker tower mission-control; do
  pf="$REPO_ROOT/config/$prof-settings.json"
  denies=$(jq -r '.permissions.deny[]?' "$pf")
  for rule in 'Bash(git push --force:*)' 'Bash(git push --force-with-lease:*)' 'Bash(git push -f:*)' \
    'Bash(git push * --force*)' 'Bash(git push * -f*)'; do
    if printf '%s\n' "$denies" | grep -qxF -- "$rule"; then
      ok "$prof profile keeps the force-push deny $rule (REQ-G1.14)"
    else
      fail "$prof profile lost the force-push deny $rule (REQ-G1.14)"
    fi
  done
  if printf '%s\n' "$denies" | grep -qxF -e 'Bash(git push * +*)' -e 'Bash(git push *+*)'; then
    ok "$prof profile keeps the + refspec deny (REQ-G1.14)"
  else
    fail "$prof profile lost the + refspec deny (REQ-G1.14)"
  fi
  if jq -r '.permissions.allow[]?, .permissions.ask[]?' "$pf" | grep -qF 'worker-branch-sync'; then
    fail "$prof profile names worker-branch-sync in an allow or ask rule (REQ-G1.14)"
  else
    ok "$prof profile opens no rule for worker-branch-sync (REQ-G1.14)"
  fi
done

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all worker-settings hook-wiring tests passed"
