#!/bin/sh
# check-auditable-tokens.sh — doctrine/security-posture.md's "Stay auditable"
# line, restated as language-neutral criteria, keeps every normative token
# the shell-era line carried: each verb together with the duty it attaches
# to, unsoftened. It also requires each language-neutral criterion, refuses a
# line that names a language again, and requires the line's docs page.
#
# The shell-era line is pinned below, and every modal verb found in it must
# have a token row, so a row missed from the table fails here rather than
# passing unchecked.
#
# Usage: check-auditable-tokens.sh [--root <dir>]   (default: this script's repo)
# Exit codes: 0 conforms (each token printed with its duty); 1 findings, on
#   stderr; 2 usage or a missing doctrine file.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-auditable-tokens
root=''
while [ $# -gt 0 ]; do
  case $1 in
    --root)
      [ $# -ge 2 ] && [ -n "$2" ] || {
        printf '%s\n' "$me: --root needs a directory" >&2
        exit 2
      }
      root=$2
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>]" >&2
      exit 2
      ;;
  esac
done
if [ -z "$root" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2
fi
doc=doctrine/security-posture.md
page=docs/core-rewrite/auditability.md
[ -f "$root/$doc" ] && [ -r "$root/$doc" ] || {
  printf '%s\n' "$me: cannot read $doc" >&2
  exit 2
}

findings=0
finding() {
  printf '%s\n' "$me: $*" >&2
  findings=$((findings + 1))
}

original="- **Stay auditable.** Scripts are plain portable shell, small enough to read before trusting, and gated by planwright's self-hosting quality guards (shell lint and secret scan, per the dogfooding decision D-32)."

# One row per normative token of the original: the verb as the original
# carries it, its duty, and the ERE the restated line must match to keep the
# verb attached to that duty.
tokens() {
  cat <<'EOF'
Stay|auditable|^- \*\*Stay auditable\.\*\*
are|small enough to read before trusting| are small enough to read before trusting
gated by|planwright's self-hosting quality guards|gated by planwright's self-hosting quality guards
shell lint and secret scan|lint and secret scan|lint and secret scan
per|the dogfooding decision D-32|per the dogfooding decision D-32([^0-9]|$)
EOF
}

# The language-neutral criteria (core-rewrite REQ-I1.5): label, then ERE.
criteria() {
  cat <<'EOF'
source in the repository|source (is )?in this repository
reproducible build|reproducible build
pinned checksum|pinned checksum
resolved literal absolute path|resolved literal absolute path
lint and secret scan for each language under the check aggregate|for each language under the .check. aggregate
EOF
}

# Words that soften a duty into a preference.
soft='should
may
might
could
can
ideally
preferably
optionally
generally
usually
typically
where feasible
where possible
if possible
when possible
where appropriate
try to
aim to
when practical
where practical
if practical
when feasible
if feasible
best effort'

# Language names, matched case-sensitively so the verb "go" is not one; the
# shell-era phrase comes first so its finding names it.
languages='portable shell
shell
Shell
POSIX
bash
Bash
Go
Golang
Python
TypeScript
JavaScript
Rust'

has_word() { # <text> <word>: <word> occurs with non-letters on both sides
  printf '%s\n' "$1" | grep -Eiq "(^|[^A-Za-z])$2([^A-Za-z]|\$)"
}

# Up to three words may sit between the negator and the phrase, so "does not
# have a reproducible build" is caught; a wider window starts reading
# unrelated clauses as denials.
negated() { # <text> <ERE>: a negator shortly precedes the phrase
  case $2 in ^*) return 1 ;; esac
  printf '%s\n' "$1" | grep -Eiq -- "(^|[^A-Za-z])(no|not|never|without|lacks?|lacking|neither|nor|cannot|nothing|[a-z]+n't)( [A-Za-z0-9'-]+){0,3} *($2)"
}

# A criterion counts whole: "unpinned checksum" or "non-reproducible build"
# does not carry "pinned checksum" or "reproducible build".
whole() { # <text> <ERE>
  printf '%s\n' "$1" | grep -Eq -- "(^|[^A-Za-z-])($2)"
}

# Every modal verb in the original has a token row.
verbs=$(tokens | cut -d'|' -f1)
for m in must shall should may will never always stay keep; do
  has_word "$original" "$m" || continue
  printf '%s\n' "$verbs" | grep -Fixq -- "$m" \
    || finding "the pinned original carries the modal verb '$m', which no token row checks"
done

line=$(awk '
  /^- \*\*Stay auditable\.\*\*/ { on = 1; line = $0; next }
  on && /^  [^ ]/ { sub(/^ +/, ""); line = line " " $0; next }
  on { exit }
  END { print line }
' "$root/$doc")

kept=''
if [ -z "$line" ]; then
  finding "Stay -> auditable: $doc has no '- **Stay auditable.**' line"
else
  while IFS='|' read -r verb duty re; do
    if printf '%s\n' "$line" | grep -Eq -- "$re" && ! negated "$line" "$re"; then
      kept="$kept$verb -> $duty: kept
"
    else
      finding "token lost: $verb -> $duty (the line must match: $re)"
    fi
  done <<EOF
$(tokens)
EOF
  while IFS='|' read -r label re; do
    if ! whole "$line" "$re" || negated "$line" "$re"; then
      finding "language-neutral criterion missing: $label"
    fi
  done <<EOF
$(criteria)
EOF
  old_ifs=$IFS
  IFS='
'
  for w in $soft; do
    has_word "$line" "$w" && finding "a duty is softened: the line says '$w'"
  done
  named=''
  for lang in $languages; do
    printf '%s\n' "$line" | grep -Eq "(^|[^A-Za-z])$lang([^A-Za-z]|\$)" || continue
    named=$lang
    break
  done
  IFS=$old_ifs
  [ -z "$named" ] || finding "the line names a language ('$named'); its criteria are language-neutral"
  # Doctrine may not relative-link docs/ (scripts/check-doc-links.sh), so the
  # page is named by its resolution path in backticks.
  case $line in
    *"../$page"*) finding "the line relative-links its docs page; name it as \`$page\`" ;;
    *"(\`$page\`)"*) ;;
    *) finding "the line does not name its docs page (\`$page\`)" ;;
  esac
fi
[ -f "$root/$page" ] && [ -r "$root/$page" ] && [ -s "$root/$page" ] \
  || finding "the docs page $page is missing, unreadable or empty"

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s)" >&2
  exit 1
fi
printf '%s' "$kept"
printf '%s\n' "$me: every normative token of the shell-era line keeps its duty"
