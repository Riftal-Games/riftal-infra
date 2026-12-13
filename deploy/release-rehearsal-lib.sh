#!/usr/bin/env bash
# Sourced by alpha-selftest.sh, release-rehearsal.sh and
# release-rehearsal-selftest.sh, never run. The reads of GO-LIVE.md's real-image
# steps and the verdicts on them, kept apart from a daemon so the self-test can
# show each one fail. Each *_check prints one ::error:: line per fault and
# returns 1.

GATE_CLOSED='Dev gate closed: operator item creation is off. Removed commands: give, enchant, xp, defaultgamemode.'
GATE_OPEN='Dev gate open: operator item creation is on.'
GATE_CREATIVE='The server default game mode is creative, which no instance with the dev gate closed may run.'
REFUSED_NAME=RiftalRefused

# The keys of /data/pocketmine.yml that GO-LIVE reads, one key=<JSON> a line.
YML_READ='$c = yaml_parse_file("/data/pocketmine.yml");
if (!is_array($c)) { exit(1); }
$n = $c["transport"]["nethernet"] ?? [];
foreach (["verify-xuid" => $c["player"]["verify-xuid"] ?? null, "ice-udp-mux" => $n["ice-udp-mux"] ?? null,
  "port-range" => $n["port-range"] ?? null, "advertise-addresses" => $n["advertise-addresses"] ?? null] as $k => $v) {
  echo $k, "=", json_encode($v), "\n";
}'

# GO-LIVE.md step 3's read of the notice out of the image's RiftalWelcome.phar,
# whose intro form is where a new player reads it. php-cli prints a warning on
# stdout, so the read is silenced and the output is exactly one line.
NOTICE_READ='$t = @file_get_contents("phar:///opt/riftal/plugins/RiftalWelcome.phar/src/RiftalGames/Welcome/IntroForm.php");
echo is_string($t) && str_contains($t, "Closed alpha: progress may be wiped.") ? "NOTICE PRESENT\n" : "NOTICE MISSING\n";'

# $1 a boot log. GO-LIVE.md step 2: custody says once that the gate is closed,
# and neither says it is open nor refuses a creative default.
gate_check() {
  local n bad=0
  n="$(awk -v t="$GATE_CLOSED" '
    { sub(/\r$/, "") }
    index($0, "[RiftalCustody]") && length($0) >= length(t) && substr($0, length($0) - length(t) + 1) == t { n++ }
    END { print n + 0 }' "$1")"
  if [ "$n" != 1 ]; then
    printf '::error::the boot log carries the closed gate line %s time(s), not once\n' "$n"
    bad=1
  fi
  if grep -qF "$GATE_OPEN" "$1"; then
    printf '::error::the boot log says the dev gate is open\n'
    bad=1
  fi
  if grep -qF "$GATE_CREATIVE" "$1"; then
    printf '::error::the boot log refuses a creative default game mode\n'
    bad=1
  fi
  return "$bad"
}

# $1 the output of YML_READ, $2 a key, $3 the JSON it must read.
yml_is() {
  local got
  got="$(sed -n "s/^$2=//p" <<<"$1")"
  if [ "$got" != "$3" ]; then
    printf '::error::/data/pocketmine.yml reads %s as "%s", not %s\n' "$2" "$got" "$3"
    return 1
  fi
}

# $1 the instance's environment, $2 the output of YML_READ. Spec 016 criterion 2
# beyond instance_env_check: no argument overrides online mode or verify-xuid,
# and verify-xuid is at core's default.
settings_check() {
  local args token bad=0
  args="$(sed -n 's/^POCKETMINE_ARGS=//p' <<<"$1")"
  for token in $args; do
    case "$token" in
      --xbox-auth=true) ;;
      *xbox-auth* | *verify-xuid*)
        printf '::error::POCKETMINE_ARGS carries %s\n' "$token"
        bad=1
        ;;
    esac
  done
  [[ " $args " == *" --xbox-auth=true "* ]] || {
    printf '::error::POCKETMINE_ARGS lacks --xbox-auth=true\n'
    bad=1
  }
  yml_is "$2" verify-xuid true || bad=1
  return "$bad"
}

# $1 the output of YML_READ. GO-LIVE.md step 7 with INSTANCE_ADVERTISE unset.
nethernet_check() {
  local bad=0
  yml_is "$1" advertise-addresses '["127.0.0.1"]' || bad=1
  yml_is "$1" ice-udp-mux false || bad=1
  yml_is "$1" port-range '[19140,19160]' || bad=1
  return "$bad"
}

# $1 refused-login.js's output, $2 the instance's log after it. Spec 016
# criterion 2: the unsigned client is told it is not authenticated and never
# joins.
refusal_check() {
  local bad=0 session
  if ! grep -qE '^CLIENT disconnect (You need to authenticate to Xbox Live\.|disconnectionScreen\.notAuthenticated)'$'\r''?$' "$1"; then
    printf '::error::the client was not disconnected as unauthenticated\n'
    bad=1
  fi
  if grep -qE '^CLIENT (join|play_status|resource_packs_info|start_game|spawn)' "$1"; then
    printf '::error::the client got past the login\n'
    bad=1
  fi
  session="$(grep -F "$REFUSED_NAME" "$2" || true)"
  if ! grep -F "NetworkSession: $REFUSED_NAME" <<<"$session" | grep -qF 'Session closed: Not authenticated'; then
    printf '::error::the server logged no "Not authenticated" close for %s\n' "$REFUSED_NAME"
    bad=1
  fi
  if grep -qE 'logged in with entity id|joined the game' <<<"$session"; then
    printf '::error::the server logged %s as joined\n' "$REFUSED_NAME"
    bad=1
  fi
  return "$bad"
}

# $1 the output of NOTICE_READ.
notice_check() {
  if [ "$1" != 'NOTICE PRESENT' ]; then
    printf '::error::the wipe notice read printed "%s", not NOTICE PRESENT\n' "$1"
    return 1
  fi
}

# $1 rollback-check.sh's exit status, $2 its report.txt. Prints which of the two
# rollbacks GO-LIVE.md step 5 has for these tags. A refusal counts only when it
# names grants.sql or the migrations as differing.
rollback_outcome() {
  if [ "$1" = 0 ] && grep -q '^ROLLBACK CHECK PASS: ' "$2" 2>/dev/null; then
    printf 'step 5 rollback: TAG SWAP, %s\n' "$(grep '^ROLLBACK CHECK PASS: ' "$2")"
    return 0
  fi
  if [ "$1" = 2 ] && grep -qE '^ROLLBACK CHECK REFUSED: .* differ in:( grants\.sql| migrations)+\. ' "$2" 2>/dev/null; then
    printf 'step 5 rollback: RESTORE PATH, no tag swap was rehearsed; the step 6 restore on these images stands for it. %s\n' \
      "$(grep '^ROLLBACK CHECK REFUSED: ' "$2")"
    return 0
  fi
  printf '::error::rollback-check.sh exited %s with neither a pass nor a coupled-release refusal\n' "$1"
  return 1
}

# $1 the instance container, $2 its boot log, $3 a scratch directory. Needs
# check, die, section and env_of of alpha-selftest.sh, and DEVTOOLS_IMAGE.
golive_reads() {
  local instance="$1" log="$2" scratch="$3" yml token
  local client="riftal_smoke_rehearse_${GITHUB_RUN_ID:-$$}_client"

  section "GO-LIVE step 2: the operator gate"
  check "step 2: custody closed the operator gate on this boot" gate_check "$log"
  grep -F "$GATE_CLOSED" "$log" | sed 's/^/        /'

  section "GO-LIVE step 7 and criterion 2: the running instance's settings"
  yml="$(docker exec "$instance" php -r "$YML_READ")" || die "/data/pocketmine.yml cannot be read in the instance"
  sed 's/^/        /' <<<"$yml"
  check "criterion 2: xbox-auth is true and verify-xuid is at its default" settings_check "$(env_of "$instance")" "$yml"
  check "criterion 2: no dev bots option and no RIFTAL_DEV_ENV" instance_env_check "$(env_of "$instance")"
  check "step 7: the start command wrote the NetherNet settings, advertising 127.0.0.1" nethernet_check "$yml"

  section "criterion 2: one offline-mode login"
  token="$(sed -n 's/.*Starting Minecraft: Bedrock Edition server version \([^ ]*\).*/\1/p' "$log" | tail -n 1 | tr -d '\r')"
  [ -n "$token" ] || die "the boot log names no Bedrock version"
  # The instance's own network namespace, so the client's socket and its peer
  # are both loopback and nothing is published for it.
  docker run --rm --name "$client" --network "container:$instance" -m 1g --cpus 1 \
    -v "$DIR/refused-login.js:/refused-login.js:ro" --entrypoint /devtools/node-runtime/bin/node \
    "$DEVTOOLS_IMAGE" /refused-login.js "$token" "$REFUSED_NAME" >"$scratch/client.log" 2>&1 \
    || die "the login client failed: $(tail -10 "$scratch/client.log")"
  sed 's/^/        /' "$scratch/client.log"
  for _ in $(seq 1 10); do
    docker logs "$instance" >"$scratch/refused.log" 2>&1 || true
    grep -qF 'Session closed: Not authenticated' "$scratch/refused.log" && break
    sleep 1
  done
  grep -F "$REFUSED_NAME" "$scratch/refused.log" | sed 's/^/        /' || true
  check "criterion 2: the unsigned client is refused as not authenticated and never joins" \
    refusal_check "$scratch/client.log" "$scratch/refused.log"
}
