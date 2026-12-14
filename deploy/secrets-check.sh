#!/usr/bin/env bash
# Usage: secrets-check.sh [--named-message] <compose file> <secrets example>
#
# Holds a compose file and its secrets example to each other. Every secret the
# compose reads is a ${NAME:?...}, and the example names exactly those and
# carries no value, not even a local one. A secret-looking variable in the
# compose that is not a required interpolation is refused, since a literal
# there is a credential in the repository. A name holding WEBHOOK is a
# credential too, with one exception, RIFTAL_CUSTODY_WEBHOOK_URL, and a webhook
# address written out in the file is refused.
#
# With --named-message, the text after ":?" must be "NAME is not set", so a
# refusal names the variable in the compose file as well as in docker's own
# prefix. When docker compose is available the check also asks it to render
# the file, once with every secret set, then once per secret unset and once
# per secret empty, and requires each of those to be refused with the name.
# Without docker compose it says so and skips that half.
#
# SECRETS_CHECK_DOCKER names the docker binary and exists so the self-test can
# put a fake one in front.
set -euo pipefail

named_message=0
if [ "${1:-}" = "--named-message" ]; then
  named_message=1
  shift
fi
compose="${1:?usage: secrets-check.sh [--named-message] <compose file> <secrets example>}"
example="${2:?usage: secrets-check.sh [--named-message] <compose file> <secrets example>}"
docker_bin="${SECRETS_CHECK_DOCKER:-docker}"

status=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  status=1
}

[ -f "$compose" ] || { printf 'FAIL: no compose file %s\n' "$compose" >&2; exit 1; }
[ -f "$example" ] || { printf 'FAIL: no secrets example %s\n' "$example" >&2; exit 1; }

# Comment lines drop out first: the compose's own header names the syntax.
body="$(grep -v -E '^[[:space:]]*#' "$compose" || true)"

mapfile -t uses < <(printf '%s\n' "$body" | grep -o -E '\$\{[A-Za-z_][A-Za-z0-9_]*:\?[^}]*\}' | sort -u || true)
secrets=()
for use in ${uses[@]+"${uses[@]}"}; do
  if [[ $use =~ ^\$\{([A-Za-z_][A-Za-z0-9_]*):\?(.*)\}$ ]]; then
    name="${BASH_REMATCH[1]}"
    message="${BASH_REMATCH[2]}"
    secrets+=("$name")
    if [ "$named_message" = 1 ] && [ "$message" != "$name is not set" ]; then
      fail "$name in $compose is refused with \"$message\", not \"$name is not set\""
    fi
  fi
done
mapfile -t secrets < <(printf '%s\n' ${secrets[@]+"${secrets[@]}"} | sort -u)
if [ "${#secrets[@]}" -eq 0 ] || [ -z "${secrets[0]}" ]; then
  fail "$compose reads no \${NAME:?} secret, so there is nothing to hold the example to"
  secrets=()
fi

# A webhook address is a credential, wherever it is written, a comment included.
if grep -q -F -- '/api/webhooks/' "$compose"; then
  fail "$compose holds a webhook address"
fi

# A key that names a credential must take a required interpolation, never a
# literal and never a default. The one name exempt is the instance's optional
# custody page (ADR 055), which the operator sets and the file never carries.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  key="${line#"${line%%[![:space:]]*}"}"
  key="${key#- }"
  key="${key%%:*}"
  [ "$key" != RIFTAL_CUSTODY_WEBHOOK_URL ] || continue
  if ! [[ $line =~ :[[:space:]]*\"?\$\{[A-Za-z_][A-Za-z0-9_]*:\?[^}]*\}\"?[[:space:]]*$ ]]; then
    fail "$compose has a credential key without a required \${NAME:?} value: ${line%%:*}"
  fi
done < <(printf '%s\n' "$body" | grep -E '^[[:space:]]*(-[[:space:]]+)?[A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|API_KEY|PRIVATE_KEY|WEBHOOK)[A-Za-z0-9_]*[[:space:]]*:' || true)

named=()
lineno=0
while IFS= read -r line || [ -n "$line" ]; do
  lineno=$((lineno + 1))
  line="${line%$'\r'}"
  if [[ $line =~ ^[[:space:]]*(#.*)?$ ]]; then
    continue
  elif [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)=$ ]]; then
    named+=("${BASH_REMATCH[1]}")
  elif [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]]; then
    fail "$example:$lineno gives ${BASH_REMATCH[1]} a value; the example holds names only"
  else
    fail "$example:$lineno is not a comment, a blank line or NAME="
  fi
done <"$example"

for name in ${secrets[@]+"${secrets[@]}"}; do
  # grep -q exits at the first match, so a pipe into it fails under pipefail.
  grep -q -x -F -- "$name" <<<"$(printf '%s\n' ${named[@]+"${named[@]}"})" ||
    fail "$example does not name $name, which $compose reads"
done
for name in ${named[@]+"${named[@]}"}; do
  grep -q -x -F -- "$name" <<<"$(printf '%s\n' ${secrets[@]+"${secrets[@]}"})" ||
    fail "$example names $name, which $compose does not read as a required secret"
done
dups="$(printf '%s\n' ${named[@]+"${named[@]}"} | sort | uniq -d)"
[ -z "$dups" ] || fail "$example names twice: $(printf '%s' "$dups" | tr '\n' ' ')"

if [ "$status" -ne 0 ]; then
  exit "$status"
fi

if ! "$docker_bin" compose version >/dev/null 2>&1; then
  printf 'SKIP: docker compose is not available, so the refusal of a missing or empty secret is not exercised\n'
  printf 'secrets-check: %s and %s agree on %d secrets\n' "$compose" "$example" "${#secrets[@]}"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
: >"$work/empty.env"
render() {
  # $1 is the secret to leave unset or empty, "" for none; $2 is unset or empty.
  local target="$1" how="$2" name
  local unsets=() sets=()
  for name in "${secrets[@]}"; do
    if [ "$name" = "$target" ]; then
      if [ "$how" = unset ]; then unsets+=("-u" "$name"); else sets+=("$name="); fi
    else
      sets+=("$name=placeholder-not-a-secret")
    fi
  done
  env ${unsets[@]+"${unsets[@]}"} "${sets[@]}" "$docker_bin" compose --env-file "$work/empty.env" -f "$compose" --profile '*' config --quiet
}

if ! render "" unset >"$work/out" 2>&1; then
  printf 'FAIL: docker compose refuses %s with every secret set:\n' "$compose" >&2
  cat "$work/out" >&2
  exit 1
fi
for name in "${secrets[@]}"; do
  for how in unset empty; do
    if render "$name" "$how" >"$work/out" 2>&1; then
      fail "docker compose accepted $compose with $name $how"
    elif ! grep -q -F -- "$name" "$work/out"; then
      fail "docker compose refused $compose with $name $how but its output does not name $name"
    fi
  done
done

[ "$status" -eq 0 ] && printf 'secrets-check: %s and %s agree on %d secrets, and docker compose refuses each one unset or empty by name\n' "$compose" "$example" "${#secrets[@]}"
exit "$status"
