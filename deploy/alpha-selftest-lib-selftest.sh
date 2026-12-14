#!/usr/bin/env bash
# Self-test for alpha-selftest-lib.sh. It reads no daemon: each check of the
# alpha compose self-test runs on a fixture that passes and on one fixture per
# fault, so a check that accepts everything fails here. Needs jq.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/alpha-selftest-lib.sh"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=57
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# $1 name, then a check. Passes when it succeeds and prints nothing.
accepts() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)" && [ -z "$out" ]; then pass "$name"; else fail "$name: $out"; fi
}
# $1 name, $2 text the refusal must carry, then a check.
refuses() {
  local name="$1" text="$2" out
  shift 2
  if out="$("$@" 2>&1)"; then
    fail "$name: accepted"
  elif [[ "$out" != *"$text"* ]]; then
    fail "$name: refused without \"$text\": $out"
  else
    pass "$name"
  fi
}

hex() { printf "$1%.0s" {1..64}; }
A="$(hex a)"
B="$(hex b)"

printf '== ids\n'
accepts "an id equal to the record's" id_matches "R" "sha256:$A" "$A"
refuses "an id that differs from the record's" "record holds sha256:$B" id_matches "R" "sha256:$A" "$B"
refuses "an id that is not a sha256" "not a sha256 id" id_matches "R" "sha256:abc" "$A"
refuses "a record value that is not a sha256" "not a sha256 id" id_matches "B" "sha256:$A" "short"

printf '== MySQL digest\n'
ref="mysql@sha256:$A"
accepts "a RepoDigest carrying the compose's digest" mysql_digest_present "mysql@sha256:$A" "$ref"
accepts "one of two RepoDigests" mysql_digest_present "other@sha256:$B
mysql@sha256:$A" "$ref"
refuses "RepoDigests without it" "no RepoDigest sha256:$A" mysql_digest_present "mysql@sha256:$B" "$ref"
refuses "no RepoDigest at all" "none" mysql_digest_present "" "$ref"
refuses "a tag where a digest belongs" "not a mysql@sha256" mysql_digest_present "mysql@sha256:$A" "mysql:latest"

printf '== instance environment\n'
env_ok="PATH=/usr/bin
POCKETMINE_ARGS=--xbox-auth=true --auto-report.enabled=0 --anonymous-statistics.enabled=0 --enable-ipv6=0 --level-name=pit
RIFTAL_DB_HOST=mysql"
accepts "xbox-auth on, crash upload and usage report off, no dev path" instance_env_check "$env_ok"
refuses "xbox-auth off" "lacks --xbox-auth=true" instance_env_check "${env_ok/--xbox-auth=true/--xbox-auth=false}"
refuses "crash upload left on" "lacks --auto-report.enabled=0" instance_env_check "${env_ok/--auto-report.enabled=0/--auto-report.enabled=false}"
refuses "usage report left on" "lacks --anonymous-statistics.enabled=0" instance_env_check "${env_ok/--anonymous-statistics.enabled=0/--anonymous-statistics.enabled=false}"
refuses "dev bots on" "--riftal-dev-bots" instance_env_check "${env_ok/--level-name=pit/--level-name=pit --riftal-dev-bots=on}"
refuses "RIFTAL_DEV_ENV set" "RIFTAL_DEV_ENV" instance_env_check "$env_ok
RIFTAL_DEV_ENV=1"

printf '== published ports\n'
mkports() {
  local host="$1" extra="${2:-}" json p
  json='{"19132/tcp":[{"HostIp":"'"$host"'","HostPort":"19132"}],"19132/udp":[{"HostIp":"'"$host"'","HostPort":"19132"}]'
  for p in $(seq 19140 19160); do
    json+=',"'"$p"'/udp":[{"HostIp":"'"$host"'","HostPort":"'"$p"'"}]'
  done
  printf '%s%s}' "$json" "$extra"
}
accepts "the three publishes on 127.0.0.1" ports_check "$(mkports 127.0.0.1)"
refuses "a publish on every interface" "not on 127.0.0.1 alone" ports_check "$(mkports 0.0.0.0)"
refuses "a 7551 publish" "7551/udp" ports_check "$(mkports 127.0.0.1 ',"7551/udp":[{"HostIp":"127.0.0.1","HostPort":"7551"}]')"
refuses "a missing 19132/tcp" "19132/udp" ports_check "$(mkports 127.0.0.1 | sed 's|"19132/tcp":\[{"HostIp":"127.0.0.1","HostPort":"19132"}\],||')"
refuses "an ICE port published to another host port" "another host port" ports_check "$(mkports 127.0.0.1 | sed 's|"HostPort":"19140"|"HostPort":"29140"|')"
refuses "output that is not JSON" "cannot be read as JSON" ports_check "not json"

printf '== boot log\n'
printf 'roster %s  RiftalCustody.phar\nroster %s  RiftalCapture.php\n' "$A" "$B" >"$work/ok.log"
accepts "every roster line named by the labels" roster_check "$work/ok.log" "RiftalCustody.phar=$A" "RiftalCapture.php=$B"
refuses "a roster file whose hash differs" "which R's labels do not name" roster_check "$work/ok.log" "RiftalCustody.phar=$B" "RiftalCapture.php=$B"
: >"$work/none.log"
refuses "a log with no roster line" "no roster line" roster_check "$work/none.log" "RiftalCustody.phar=$A" ""

printf '[12:00:00] [Server thread/INFO]: Online mode is enabled. The server will verify.\n[12:00:01] [Server thread/INFO]: Enabling RiftalCustody v1.0.0\n[12:00:01] [Server thread/INFO]: Enabling RiftalCapture v0.1.0\n' >"$work/enabled.log"
accepts "exactly the roster enabled, online mode on" enabled_check "$work/enabled.log" RiftalCapture RiftalCustody
refuses "a plugin beyond the roster" "boot enabled" enabled_check "$work/enabled.log" RiftalCustody
refuses "a roster plugin never enabled" "boot enabled" enabled_check "$work/enabled.log" RiftalCapture RiftalCustody RiftalMines
printf 'Online mode is disabled.\nEnabling RiftalCustody v1.0.0\n' >"$work/offline.log"
refuses "online mode reported disabled" "online mode enabled" enabled_check "$work/offline.log" RiftalCustody

printf '== seeded zones\n'
# $1 the zone, $2 content_sha256, $3 tree_sha256. A line of seed-levels.sh.
seed_line() { printf 'seed-levels: %s seeded at /data/worlds/%s content_sha256=%s tree_sha256=%s\n' "$1" "$1" "$2" "$3"; }
{ seed_line pit "$A" "$B"; seed_line farm "$B" "$A"; } >"$work/seeded.log"
seed_label="farm=$B:$A,mine_a=$A:$A,pit=$A:$B"
accepts "every listed zone seeded, a further label zone not" seeded_check "$work/seeded.log" "$seed_label" pit farm
refuses "a listed zone not seeded" "did not seed mine_a" seeded_check "$work/seeded.log" "$seed_label" pit farm mine_a
refuses "a seeded hash the label does not record" "did not seed farm" seeded_check "$work/seeded.log" "farm=$B:$B,pit=$A:$B" pit farm
refuses "a listed zone the label lacks" "names no farm" seeded_check "$work/seeded.log" "pit=$A:$B" pit farm
refuses "no zone listed" "no zone is listed" seeded_check "$work/seeded.log" "$seed_label"
{ cat "$work/seeded.log"; printf 'LEVEL DIFFERS pit seeded=%s tag=%s\n' "$A" "$B"; } >"$work/differs.log"
refuses "a log with LEVEL DIFFERS" "logged LEVEL DIFFERS" seeded_check "$work/differs.log" "$seed_label" pit farm

printf '== start order\n'
# $1 the command name, $2 the start tick. A /proc/<pid>/stat line.
statline() { printf '1 (%s) S 0 1 1 0 -1 4194560 100 0 0 0 1 1 0 0 20 0 1 0 %s 4096 100 0' "$1" "$2"; }
accepts "a first process that started earlier" start_order_check "$(statline bash 900)" "$(statline tini 1000)"
accepts "a command name holding spaces and parentheses" start_order_check "$(statline 'a ) b (c) 9' 900)" "$(statline tini 1000)"
refuses "a first process that started later" "not before the second at tick 900" start_order_check "$(statline bash 1000)" "$(statline tini 900)"
refuses "both started on one tick" "not before the second" start_order_check "$(statline bash 900)" "$(statline tini 900)"
refuses "an empty first stat line" "no start time" start_order_check "" "$(statline tini 900)"
refuses "a truncated second stat line" "no start time" start_order_check "$(statline bash 900)" "1 (tini) S 0 1"

printf '== manifest\n'
vol=riftal-alpha-data
good="timestamp: 1
capture_mode.$vol: held req-1
capture_fence: req-1"
accepts "a held volume and a fence for one request" manifest_check "$good" "$vol"
refuses "a stopped volume" "capture_mode.$vol: held" manifest_check "${good/held req-1/stopped}" "$vol"
refuses "a set with no fence line" "no capture_fence line" manifest_check "$(grep -v '^capture_fence' <<<"$good")" "$vol"
refuses "a fence of another request" "fence is request req-2" manifest_check "${good/capture_fence: req-1/capture_fence: req-2}" "$vol"

printf '== feedback worker\n'
worker_json='[{"Config":{"User":"1000:1000","Healthcheck":{"Test":["NONE"]},"Env":["PATH=/usr/bin","MYSQL_HOST=mysql","RIFTAL_DB_PASSWORD_FEEDBACK_WORKER=x"]},"HostConfig":{"Privileged":false,"NetworkMode":"p_default","PortBindings":{},"RestartPolicy":{"Name":"unless-stopped"},"Memory":536870912,"NanoCpus":1000000000},"NetworkSettings":{"Ports":{}},"Mounts":[{"Type":"bind","Destination":"/run/secrets/feedback","RW":false},{"Type":"tmpfs","Destination":"/data","RW":true},{"Type":"tmpfs","Destination":"/plugins","RW":true}]}]'
# $1 a jq filter applied to the good inspect output.
worker_with() { jq -c "$1" <<<"$worker_json"; }
accepts "one read-only bind, two tmpfs, 1000:1000, no port, no healthcheck, no foreign name" worker_check "$worker_json"
refuses "a writable secrets bind" "mounts" worker_check "$(worker_with '.[0].Mounts[0].RW = true')"
refuses "a second bind, the stand-in phar a test mounts" "mounts" worker_check "$(worker_with '.[0].Mounts += [{"Type":"bind","Destination":"/opt/riftal/plugins/RiftalFeedback.phar","RW":false}]')"
refuses "a volume at /data" "mounts" worker_check "$(worker_with '.[0].Mounts += [{"Type":"volume","Destination":"/data","RW":true}]')"
refuses "a published port" "publishes a port" worker_check "$(worker_with '.[0].HostConfig.PortBindings = {"19132/udp":[{"HostPort":"19132"}]}')"
refuses "the image's healthcheck" "keeps the image's healthcheck" worker_check "$(worker_with 'del(.[0].Config.Healthcheck)')"
refuses "root" "not 1000:1000" worker_check "$(worker_with '.[0].Config.User = "0:0"')"
refuses "a privileged container" "not 1000:1000" worker_check "$(worker_with '.[0].HostConfig.Privileged = true')"
refuses "no memory limit" "limited in memory" worker_check "$(worker_with '.[0].HostConfig.Memory = 0')"
refuses "an API key name" "names ANTHROPIC_API_KEY" worker_check "$(worker_with '.[0].Config.Env += ["ANTHROPIC_API_KEY=x"]')"
refuses "a webhook name" "names ALERT_WEBHOOK" worker_check "$(worker_with '.[0].Config.Env += ["ALERT_WEBHOOK=x"]')"
refuses "another login's password" "names RIFTAL_DB_PASSWORD_ACCOUNTS" worker_check "$(worker_with '.[0].Config.Env += ["RIFTAL_DB_PASSWORD_ACCOUNTS=x"]')"
refuses "output that is not JSON" "cannot be read as JSON" worker_check "not json"

printf '\n%s passed, %s failed\n' "$PASSES" "$FAILURES"
if [ "$FAILURES" -ne 0 ]; then exit 1; fi
if [ "$PASSES" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '::error::%s assertions ran and %s were expected; a case did not run\n' "$PASSES" "$EXPECTED_ASSERTIONS"
  exit 1
fi
