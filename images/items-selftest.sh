#!/usr/bin/env bash
# Self-test for RiftalItems on every instance (riftal-pm spec 036, criterion
# 4): plugins/require-items.sh and the compose wiring that runs it. Starts no
# container and needs no built RiftalItems.phar.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE="$DIR/compose.yaml"
command -v jq >/dev/null || { printf '::error::jq is required\n'; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf 'MYSQL_ROOT_PASSWORD=x\nINSTANCE_ID=a\nINSTANCE_B_ID=b\n' > "$work/env"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=5
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

printf '\n== require-items.sh stops a boot without RiftalItems.phar\n'
# Runs a copy with /plugins moved under a scratch root. $1 is what to put at
# RiftalItems.phar: "built", "empty" or "none".
require() {
  local root="$work/require"
  rm -rf "$root"
  mkdir -p "$root/plugins"
  case "$1" in
    built) printf 'phar' > "$root/plugins/RiftalItems.phar" ;;
    empty) : > "$root/plugins/RiftalItems.phar" ;;
  esac
  sed "s#/plugins#$root/plugins#g" "$DIR/plugins/require-items.sh" > "$root/require.sh"
  bash "$root/require.sh" printf '%s|' a "b c" > "$root/out" 2>&1
}
r="$work/require/out"
check "with the phar built, the start command runs with its arguments intact" \
  'require built && [ "$(cat "$r")" = "a|b c|" ]'
check "without the phar, the boot stops before the start command, naming the path" \
  '! require none && ! grep -q "a|" "$r" && grep -q "plugins/RiftalItems.phar is not built" "$r"'
check "an empty phar is refused" '! require empty && ! grep -q "a|" "$r"'

printf '\n== every instance in compose.yaml runs require-items.sh first\n'
model() { docker compose -f "$1" --env-file "$work/env" config --format json; }
# PocketMine services whose command does not hand over to require-items.sh
# ahead of the script that starts PocketMine.
unguarded() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select((.value.command | index(["bash", "/plugins/require-items.sh"])) as $at
      | $at == null or $at + 2 >= (.value.command | length))
    | .key' <<<"$1"
}
real="$(model "$COMPOSE")"
check "instance and instance-b both run it before their start script" \
  '[ -z "$(unguarded "$real")" ] &&
    [ "$(jq -r ".services | to_entries[] | select(.value.image | test(\"pocketmine\")) | .key" <<<"$real" | sort | tr "\n" " ")" = "instance instance-b " ]'
sed 's#"bash", "/plugins/require-items.sh", ##' "$COMPOSE" > "$work/compose.yaml"
check "an instance that skips it is caught" '[ "$(unguarded "$(model "$work/compose.yaml")")" = instance-b ]'

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed\n' "$PASSES"
