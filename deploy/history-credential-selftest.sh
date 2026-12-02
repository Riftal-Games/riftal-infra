#!/usr/bin/env bash
# Self-test for history-credential-check.sh. Each case builds a throwaway git
# repository in a temporary directory, plants one credential in a commit that
# the next commit removes, and requires the check to find it in history while
# the working tree is clean. The planted values are assembled here from parts,
# so this file holds no string the check would flag in this repository's own
# history. HISTORY_CREDENTIAL_CHECK names another copy of the script to test.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${HISTORY_CREDENTIAL_CHECK:-$SCRIPT_DIR/history-credential-check.sh}"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT

rep() { local out='' i; for ((i = 0; i < $2; i++)); do out+="$1"; done; printf '%s' "$out"; }
git_in() { git -C "$1" -c user.name=selftest -c user.email=selftest@example.invalid -c commit.gpgsign=false -c core.autocrlf=false "${@:2}"; }

# repo <name> <file content or -> [file]: a repository whose first commit is
# clean, the second adds the content to the file (config by default), the third
# removes it.
repo() {
  local name="$1" content="$2" file="${3:-config}" path="$DIR/$1"
  mkdir -p "$path"
  git -C "$path" init -q
  printf 'clean\n' >"$path/readme"
  git_in "$path" add readme
  git_in "$path" commit -q -m clean
  if [ "$content" != - ]; then
    mkdir -p "$(dirname "$path/$file")"
    printf '%s\n' "$content" >"$path/$file"
    git_in "$path" add "$file"
    git_in "$path" commit -q -m plant
    git_in "$path" rm -q "$file"
    git_in "$path" commit -q -m remove
  fi
}

failures=0
# expect <rc> <pattern or -> <label> <name> [allowlist file]
expect() {
  local want="$1" pattern="$2" label="$3" name="$4" allow="${5:-$DIR/no-allow}" rc=0 out
  out="$(CREDENTIAL_HISTORY_ALLOW="$allow" bash "$CHECK" "$DIR/$name" 2>&1)" || rc=$?
  if [ "$rc" != "$want" ] || { [ "$pattern" != - ] && ! printf '%s' "$out" | grep -q -F -- "$pattern"; }; then
    printf 'FAIL: %s: want rc %s with "%s", got rc %s:\n%s\n' "$label" "$want" "$pattern" "$rc" "$out" >&2
    failures=$((failures + 1))
  elif printf '%s' "$out" | grep -q -F -- "$leak"; then
    printf 'FAIL: %s: the output repeats the planted value\n' "$label" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s\n' "$label"
  fi
}

: >"$DIR/no-allow"
leak='never-appears-in-output'

repo clean -
expect 0 "no credential" "a repository with no credential" clean

leak="BEGIN RSA PRIVATE"
repo key "-----$(printf 'BEGIN RSA PRIVATE KEY')-----"
expect 1 "a private key" "a private key committed and removed" key

leak="AKIA$(rep Q 16)"
repo aws "aws_id = $leak"
expect 1 "an AWS access key id" "an AWS access key id committed and removed" aws

leak="gh$(printf 'p')_$(rep a 36)"
repo gh "value $leak"
expect 1 "a GitHub token" "a GitHub token committed and removed" gh

leak="xox$(printf 'b')-$(rep 1 12)"
repo slack "$leak"
expect 1 "a Slack token" "a Slack token committed and removed" slack

leak="s3cretValue$(rep z 8)"
repo url "dsn = mysql://root:${leak}@db.internal/riftal"
expect 1 "a URL with a password" "a URL with a password committed and removed" url

repo assign "MYSQL_ROOT_PASSWORD=${leak}"
expect 1 "assigned a literal" "a password assigned a literal committed and removed" assign

repo assign-quoted "api_key: \"$leak\""
expect 1 "assigned a literal" "a quoted api key committed and removed" assign-quoted

leak="never-appears-in-output"
repo empty "MYSQL_ROOT_PASSWORD="
expect 0 "no credential" "a name with no value" empty

repo ref 'MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD:?MYSQL_ROOT_PASSWORD is not set}'
expect 0 "no credential" "a required interpolation" ref

repo marker "MYSQL_PASSWORD=selftest$(rep 0 20)"
expect 0 "no credential" "a throwaway marker in the value" marker

# The exemptions look at the value, never at the file or the rest of the line.
leak="s3cretValue$(rep z 8)"
repo in-example "MYSQL_ROOT_PASSWORD=$leak" deploy/alpha/secrets.env.example
expect 1 "assigned a literal" "a literal in a secrets.env.example" in-example
repo in-selftest "MYSQL_ROOT_PASSWORD=$leak" scripts/foo-selftest.sh
expect 1 "assigned a literal" "a literal in a file named selftest" in-selftest
repo in-init "MYSQL_ROOT_PASSWORD=$leak" pkg/__init__.py
expect 1 "assigned a literal" "a literal in a file named __init__" in-init
repo with-var "MYSQL_PASSWORD=$leak"' client --host "$host"'
expect 1 "assigned a literal" "a literal beside a variable on the same line" with-var
repo plus-line "++ MYSQL_ROOT_PASSWORD=$leak"
expect 1 "assigned a literal" "an added line that starts with ++ " plus-line

repo binary -
printf 'MYSQL_ROOT_PASSWORD=%s\n\0\n' "$leak" >"$DIR/binary/blob"
git_in "$DIR/binary" add blob
git_in "$DIR/binary" commit -q -m blob
expect 1 "assigned a literal" "a literal in a file git takes for binary" binary

mkdir "$DIR/root-commit"
git -C "$DIR/root-commit" init -q
printf 'MYSQL_ROOT_PASSWORD=%s\n' "$leak" >"$DIR/root-commit/config"
git_in "$DIR/root-commit" add config
git_in "$DIR/root-commit" commit -q -m first
git_in "$DIR/root-commit" rm -q config
git_in "$DIR/root-commit" commit -q -m remove
expect 1 "assigned a literal" "a literal in the root commit" root-commit

leak="never-appears-in-output"
repo marker-var "MYSQL_PASSWORD=selftest$(rep 0 20)"' client --host "$host"'
expect 0 "no credential" "a throwaway value beside a variable" marker-var
repo marker-example "MYSQL_PASSWORD=selftest$(rep 0 20)" deploy/alpha/secrets.env.example
expect 0 "no credential" "a throwaway value in a secrets.env.example" marker-example
repo slot "API_TOKEN=__$(rep A 12)_SLOT__"
expect 0 "no credential" "an upper case template slot as the value" slot
repo slot-lower "API_TOKEN=__$(rep a 12)_slot__"
expect 1 "assigned a literal" "a lower case dunder value is not a template slot" slot-lower
repo interp "MYSQL_PASSWORD=$(rep a 20)"'${SUFFIX}'
expect 0 "no credential" "a literal prefix followed by an interpolation" interp

# A branch that is not checked out is history too.
repo branch -
git_in "$DIR/branch" checkout -q -b side
printf 'MYSQL_ROOT_PASSWORD=%s\n' "branchOnly$(rep y 12)" >"$DIR/branch/config"
git_in "$DIR/branch" add config
git_in "$DIR/branch" commit -q -m plant
git_in "$DIR/branch" checkout -q -
expect 1 "assigned a literal" "a credential only on another branch" branch

# The allowlist exempts the assignment rule for a listed string and nothing else.
leak="never-appears-in-output"
repo listed "MYSQL_ROOT_PASSWORD=listedValue$(rep q 12)"
printf '# a reason\nlistedValue\n' >"$DIR/allow"
expect 0 "no credential" "an assignment holding an allowlisted string" listed "$DIR/allow"
expect 1 "assigned a literal" "the same assignment with an allowlist that does not list it" listed "$DIR/no-allow"

repo listed-key "-----$(printf 'BEGIN RSA PRIVATE KEY')----- listedValue"
expect 1 "a private key" "a private key is not exempted by the allowlist" listed-key "$DIR/allow"

# A comment-only allowlist holds no entry; an empty entry would exempt every line.
printf '# nothing\n\n' >"$DIR/allow-empty"
expect 1 "assigned a literal" "an allowlist with only comments and blank lines" listed "$DIR/allow-empty"

git clone -q --depth 1 "file://$DIR/key" "$DIR/shallow" 2>/dev/null || git clone -q --depth 1 "$DIR/key" "$DIR/shallow"
expect 1 "shallow" "a shallow clone" shallow

if [ "$failures" -ne 0 ]; then
  printf '%d self-test case(s) failed\n' "$failures" >&2
  exit 1
fi
printf 'history-credential-selftest: every case behaved\n'
