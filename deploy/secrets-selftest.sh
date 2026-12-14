#!/usr/bin/env bash
# Self-test for secrets-check.sh. It runs the check on fixture composes and
# examples, and on a fake docker that refuses a missing secret, accepts it, or
# refuses without a name, so the check is known to go red on each. It starts no
# container and needs no docker. SECRETS_CHECK names another copy of the script
# to test.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${SECRETS_CHECK:-$SCRIPT_DIR/secrets-check.sh}"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
mkdir -p "$DIR/bin"

cat >"$DIR/compose.yaml" <<'EOF'
# A comment naming ${COMMENTED:?COMMENTED is not set} is not a secret.
services:
  db:
    environment:
      DB_ROOT_PASSWORD: ${DB_ROOT_PASSWORD:?DB_ROOT_PASSWORD is not set}
      DB_NAME: riftal
      KNOB: ${KNOB:-3}
  app:
    environment:
      APP_TOKEN: "${APP_TOKEN:?APP_TOKEN is not set}"
EOF
printf '# note\n\nDB_ROOT_PASSWORD=\nAPP_TOKEN=\n' >"$DIR/example"

cat >"$DIR/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_NO_COMPOSE:-}" != 1 ] || exit 1
[ "$1" = compose ] || exit 3
shift
[ "$1" != version ] || exit 0
while [ "$#" -gt 0 ]; do
  [ "$1" != -f ] || { file="$2"; break; }
  shift
done
[ "${FAKE_MODE:-good}" != lax ] || exit 0
for name in $(grep -v -E '^[[:space:]]*#' "$file" | grep -o -E '\$\{[A-Z_]+:\?' | sed -E 's/^\$\{(.*):\?$/\1/'); do
  if [ -z "${!name:-}" ]; then
    if [ "${FAKE_MODE:-good}" = unnamed ]; then
      echo 'a required variable is missing a value'
    else
      echo "required variable $name is missing a value"
    fi
    exit 1
  fi
done
EOF
chmod +x "$DIR/bin/docker"

failures=0
# expect <rc> <pattern or -> <label> <env assignments...> -- <check args...>
expect() {
  local want="$1" pattern="$2" label="$3" rc=0 out envs=()
  shift 3
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  out="$(env ${envs[@]+"${envs[@]}"} bash "$CHECK" "$@" 2>&1)" || rc=$?
  if [ "$rc" != "$want" ] || { [ "$pattern" != - ] && ! printf '%s' "$out" | grep -q -F -- "$pattern"; }; then
    printf 'FAIL: %s: want rc %s with "%s", got rc %s:\n%s\n' "$label" "$want" "$pattern" "$rc" "$out" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s\n' "$label"
  fi
}

nodocker=SECRETS_CHECK_DOCKER=/nonexistent/docker
fakedocker=SECRETS_CHECK_DOCKER="$DIR/bin/docker"

expect 0 SKIP "agreeing files, no docker, skips the render" "$nodocker" -- "$DIR/compose.yaml" "$DIR/example"

printf 'DB_ROOT_PASSWORD=\n' >"$DIR/missing"
expect 1 "does not name APP_TOKEN" "an example missing a secret" "$nodocker" -- "$DIR/compose.yaml" "$DIR/missing"

printf 'DB_ROOT_PASSWORD=\nAPP_TOKEN=\nSPARE=\n' >"$DIR/extra"
expect 1 "names SPARE" "an example naming a secret the compose does not read" "$nodocker" -- "$DIR/compose.yaml" "$DIR/extra"

printf 'DB_ROOT_PASSWORD=local-dev\nAPP_TOKEN=\n' >"$DIR/valued"
expect 1 "gives DB_ROOT_PASSWORD a value" "an example with a local value" "$nodocker" -- "$DIR/compose.yaml" "$DIR/valued"

printf 'DB_ROOT_PASSWORD=""\nAPP_TOKEN=\n' >"$DIR/quoted"
expect 1 "gives DB_ROOT_PASSWORD a value" "an example with quotes after the equals sign" "$nodocker" -- "$DIR/compose.yaml" "$DIR/quoted"

printf 'DB_ROOT_PASSWORD=\nAPP_TOKEN=\nexport X\n' >"$DIR/junk"
expect 1 "is not a comment" "an example with a line that is not a name" "$nodocker" -- "$DIR/compose.yaml" "$DIR/junk"

printf 'DB_ROOT_PASSWORD=\nAPP_TOKEN=\nAPP_TOKEN=\n' >"$DIR/dup"
expect 1 "names twice" "an example naming one secret twice" "$nodocker" -- "$DIR/compose.yaml" "$DIR/dup"

sed 's/DB_ROOT_PASSWORD: .*/DB_ROOT_PASSWORD: hunter2/' "$DIR/compose.yaml" >"$DIR/literal.yaml"
expect 1 "credential key without a required" "a literal on a credential key" "$nodocker" -- "$DIR/literal.yaml" "$DIR/example"

sed 's/DB_ROOT_PASSWORD: .*/DB_ROOT_PASSWORD: ${DB_ROOT_PASSWORD:-hunter2}/' "$DIR/compose.yaml" >"$DIR/default.yaml"
expect 1 "credential key without a required" "a default on a credential key" "$nodocker" -- "$DIR/default.yaml" "$DIR/example"

# $1 a file name in $DIR, $2 a line appended to the app service's environment.
variant() {
  { cat "$DIR/compose.yaml"; printf '%s\n' "$2"; } >"$DIR/$1"
}
printf 'DB_ROOT_PASSWORD=\nAPP_TOKEN=\nALERT_WEBHOOK=\n' >"$DIR/with-webhook"

variant webhook-literal.yaml '      ALERT_WEBHOOK: placeholder'
expect 1 "credential key without a required" "a literal on a WEBHOOK name" "$nodocker" -- "$DIR/webhook-literal.yaml" "$DIR/example"

variant webhook-default.yaml '      ALERT_WEBHOOK: ${ALERT_WEBHOOK:-}'
expect 1 "credential key without a required" "a default on a WEBHOOK name" "$nodocker" -- "$DIR/webhook-default.yaml" "$DIR/example"

variant webhook-required.yaml '      ALERT_WEBHOOK: ${ALERT_WEBHOOK:?ALERT_WEBHOOK is not set}'
expect 0 SKIP "a required WEBHOOK name the example names" "$nodocker" -- "$DIR/webhook-required.yaml" "$DIR/with-webhook"
expect 1 "does not name ALERT_WEBHOOK" "a required WEBHOOK name the example does not name" "$nodocker" -- "$DIR/webhook-required.yaml" "$DIR/example"

variant custody-default.yaml '      RIFTAL_CUSTODY_WEBHOOK_URL: ${RIFTAL_CUSTODY_WEBHOOK_URL:-}'
expect 0 SKIP "the custody page's optional name, the one exception" "$nodocker" -- "$DIR/custody-default.yaml" "$DIR/example"

variant custody-other.yaml '      OTHER_CUSTODY_WEBHOOK_URL: ${OTHER_CUSTODY_WEBHOOK_URL:-}'
expect 1 "credential key without a required" "another name that holds WEBHOOK" "$nodocker" -- "$DIR/custody-other.yaml" "$DIR/example"

variant address-value.yaml '      RIFTAL_CUSTODY_WEBHOOK_URL: https://discord.com/api/webhooks/1/canary'
expect 1 "holds a webhook address" "a webhook address as a value, on the exempt name" "$nodocker" -- "$DIR/address-value.yaml" "$DIR/example"

variant address-comment.yaml '      # https://discord.com/api/webhooks/1/canary'
expect 1 "holds a webhook address" "a webhook address in a comment" "$nodocker" -- "$DIR/address-comment.yaml" "$DIR/example"

printf 'services: {}\n' >"$DIR/none.yaml"
expect 1 "reads no" "a compose with no secret at all" "$nodocker" -- "$DIR/none.yaml" "$DIR/example"

sed 's/APP_TOKEN is not set/set it/' "$DIR/compose.yaml" >"$DIR/unnamed.yaml"
expect 0 SKIP "an unnamed message without --named-message" "$nodocker" -- "$DIR/unnamed.yaml" "$DIR/example"
expect 1 'not "APP_TOKEN is not set"' "an unnamed message with --named-message" "$nodocker" -- --named-message "$DIR/unnamed.yaml" "$DIR/example"
expect 0 SKIP "a named message with --named-message" "$nodocker" -- --named-message "$DIR/compose.yaml" "$DIR/example"

expect 1 "no secrets example" "a missing example" "$nodocker" -- "$DIR/compose.yaml" "$DIR/absent"

expect 0 "refuses each one unset or empty by name" "docker refusing each secret by name" "$fakedocker" -- "$DIR/compose.yaml" "$DIR/example"
expect 1 "accepted" "docker accepting a missing secret" "$fakedocker" FAKE_MODE=lax -- "$DIR/compose.yaml" "$DIR/example"
expect 1 "does not name" "docker refusing without the name" "$fakedocker" FAKE_MODE=unnamed -- "$DIR/compose.yaml" "$DIR/example"
expect 0 SKIP "docker without the compose plugin" "$fakedocker" FAKE_NO_COMPOSE=1 -- "$DIR/compose.yaml" "$DIR/example"

# The step of GO-LIVE.md that adds the two feedback passwords to a secrets file
# already placed. GO_LIVE names another copy of the runbook to test.
GO_LIVE="${GO_LIVE:-$SCRIPT_DIR/GO-LIVE.md}"
step="$(awk 'index($0, "test -s \"$SECRETS\" && for name in RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_FEEDBACK_WORKER; do") == 1 {p=1} p{print} p&&/^done$/{exit}' "$GO_LIVE")"
value_re='^[A-Za-z0-9]{32}$'

# step_case <label> <file content before>: the old bytes stay, each missing name
# gets one 32-character value, nothing is printed and a second run changes nothing.
step_case() {
  local label="$1" before="$2" f="$DIR/step.env" out size problems=""
  printf '%s' "$before" >"$f"
  cp "$f" "$DIR/step.before"
  size="$(wc -c <"$f")"
  out="$(SECRETS="$f" bash -c "$step" 2>&1)" || problems="$problems the step failed;"
  [ -z "$out" ] || problems="$problems it printed output;"
  head -c "$size" "$f" | cmp -s - "$DIR/step.before" || problems="$problems an old byte changed;"
  for name in RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_FEEDBACK_WORKER; do
    [ "$(grep -c "^$name=" "$f")" = 1 ] || problems="$problems $name is not there once;"
    [[ "$(grep "^$name=" "$f" | cut -d= -f2-)" =~ $value_re ]] || [[ "$before" == *"$name=OLDVALUE"* ]] \
      || problems="$problems $name has no 32-character value;"
  done
  cp "$f" "$DIR/step.once"
  SECRETS="$f" bash -c "$step" >/dev/null 2>&1 || true
  cmp -s "$f" "$DIR/step.once" || problems="$problems a second run changed the file;"
  if [ -n "$problems" ]; then
    printf 'FAIL: %s:%s\n' "$label" "$problems" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s\n' "$label"
  fi
}

step_case "the step adds both names to a file that lacks them" $'MYSQL_ROOT_PASSWORD=OLDVALUE\nRIFTAL_DB_PASSWORD_MINES=OLDVALUE\n'
step_case "the step adds both names after a last line with no newline" $'MYSQL_ROOT_PASSWORD=OLDVALUE'
step_case "the step adds only the missing name and keeps the one there" $'MYSQL_ROOT_PASSWORD=OLDVALUE\nRIFTAL_DB_PASSWORD_FEEDBACK=OLDVALUE\n'
step_case "the step changes nothing when both are there" $'RIFTAL_DB_PASSWORD_FEEDBACK=OLDVALUE\nRIFTAL_DB_PASSWORD_FEEDBACK_WORKER=OLDVALUE\n'

if [ "$failures" -ne 0 ]; then
  printf '%d self-test case(s) failed\n' "$failures" >&2
  exit 1
fi
printf 'secrets-selftest: every case behaved\n'
