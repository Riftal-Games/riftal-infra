#!/usr/bin/env bash
# Usage: history-credential-check.sh [repo dir]
#
# Searches every line ever added on every ref of a repository for a credential,
# not the working tree: a secret committed once and removed in the next commit
# is still in history, and this finds it. Needs the whole history, so a shallow
# clone is refused.
#
# Two kinds of rule. Signatures are a private key header, an AWS access key id,
# a GitHub token, a Slack token and a URL with a password in it; each is
# unmistakable and is never exempted. The assignment rule is a name that holds a
# credential (password, secret, token, api key) set to a literal of 16 or more
# characters. Test fixtures are full of those, so a value is exempt when it
# carries a throwaway marker (selftest, smoke, fake, fixture, sentinel,
# placeholder, example, an __UPPER__ template slot, or the word hunter2) or when
# the line holds a string listed in the allowlist, deploy/credential-history-allow.txt
# or the file CREDENTIAL_HISTORY_ALLOW names.
#
# A hit prints the rule, the commit and the file, never the line, so a CI log
# does not republish the credential it found.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${1:-.}"
allow="${CREDENTIAL_HISTORY_ALLOW:-$SCRIPT_DIR/credential-history-allow.txt}"

if [ "$(git -C "$repo" rev-parse --is-shallow-repository)" != false ]; then
  printf 'FAIL: %s is a shallow clone, so most of its history is not here to search\n' "$repo" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# One added line per row: commit, file, the line. -m shows a merge's diff
# against each parent, so a credential brought in by a merge is seen too, -a
# reads a file git takes for binary as text, and --root includes a root commit's
# diff. A file's "---" and "+++" lines are headers only until its first hunk, so
# an added line that itself starts with "++ " is still a line. A deleted file's
# name is "-" so a row never has an empty field.
git -C "$repo" log --all -m -a --root -p -U0 --no-color --no-ext-diff --format='@@commit %H' |
  awk -F '\n' '
    /^@@commit / { commit = substr($0, 10); file = "-"; inhdr = 0; next }
    /^diff --git / { inhdr = 1; file = "-"; next }
    /^@@ / { inhdr = 0; next }
    inhdr && /^\+\+\+ / { file = substr($0, 5); sub(/^b\//, "", file); if (file == "/dev/null") file = "-"; next }
    inhdr { next }
    /^\+/ { printf "%s\t%s\t%s\n", commit, file, substr($0, 2) }
  ' >"$work/added"

mapfile -t allowed < <(grep -v -E '^[[:space:]]*(#|$)' "$allow" 2>/dev/null || true)
: >"$work/allow"
for entry in ${allowed[@]+"${allowed[@]}"}; do printf '%s\n' "$entry" >>"$work/allow"; done

throwaway_word='selftest|smoke|fake|fixture|sentinel|placeholder|example|hunter2'
throwaway_slot='__[A-Z0-9_]+__'
assign='(password|passwd|secret|token|api[_-]?key|private[_-]?key)[A-Za-z0-9_]*["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9+/_=.-]{16,}'

found=0
report() {
  local rule="$1" hits="$2"
  [ -s "$hits" ] || return 0
  found=1
  printf 'FAIL: %s, in:\n' "$rule" >&2
  cut -f1,2 "$hits" | sort -u | sed 's/\t/  /; s/^/  /' >&2
}

signature() {
  grep -a -E -- "$2" "$work/added" >"$work/hits" || true
  report "$1" "$work/hits"
}

signature 'a private key' '-----BEGIN [A-Z ]*PRIVATE KEY-----'
signature 'an AWS access key id' '(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)'
signature 'a GitHub token' '(^|[^A-Za-z0-9])(gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})'
signature 'a Slack token' '(^|[^A-Za-z0-9])xox[baprs]-[A-Za-z0-9-]{10,}'
signature 'a URL with a password in it' '[a-z][a-z0-9+.-]*://[^/@[:space:]:$]+:[^/@[:space:]$<{]+@'

# An assignment is judged by its value alone, never by the rest of the row: a
# file named example or a "$host" elsewhere on the line says nothing about the
# value. The value runs from after the "=" to the next space or quote.
prefix='^(password|passwd|secret|token|api[_-]?key|private[_-]?key)[A-Za-z0-9_]*["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?'
interpolated='\$\{|\$[A-Za-z_(]|:\?'

# exempt <value>: a throwaway marker, or an interpolation.
exempt() {
  local v="$1" rc=1
  shopt -s nocasematch
  [[ $v =~ $throwaway_word ]] && rc=0
  shopt -u nocasematch
  [ "$rc" -eq 0 ] && return 0
  [[ $v =~ $throwaway_slot ]] && return 0
  [[ $v =~ $interpolated ]] && return 0
  return 1
}

: >"$work/hits"
while IFS=$'\t' read -r commit file line; do
  hit=0
  while IFS= read -r match; do
    shopt -s nocasematch
    [[ $match =~ $prefix ]] || { shopt -u nocasematch; continue; }
    shopt -u nocasematch
    exempt "${match:${#BASH_REMATCH[0]}}" || hit=1
  done < <(grep -o -E -i -- "$assign[^[:space:]\"']*" <<<"$line")
  [ "$hit" -eq 1 ] || continue
  if [ -s "$work/allow" ] && grep -q -F -f "$work/allow" <<<"$line"; then continue; fi
  printf '%s\t%s\t%s\n' "$commit" "$file" "$line" >>"$work/hits"
done < <(grep -a -E -i -- "$assign" "$work/added" || true)
report 'a credential name assigned a literal value' "$work/hits"

if [ "$found" -ne 0 ]; then
  printf 'A credential in history is rotated at its source first, then this repository decides what to do with the history.\n' >&2
  exit 1
fi
printf 'history-credential-check: %d added lines across every ref, no credential\n' "$(wc -l <"$work/added")"
