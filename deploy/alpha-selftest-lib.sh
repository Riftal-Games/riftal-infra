#!/usr/bin/env bash
# Sourced by alpha-selftest.sh and alpha-selftest-lib-selftest.sh, never run.
# The checks the alpha compose self-test makes on text it has read from the
# daemon, kept apart from the daemon so a fixture can show each of them fail
# (spec 025 criteria 1 to 4 and 8). Each prints one ::error:: line per fault and
# returns 1, or prints nothing and returns 0.

# $1 an id with or without its sha256: prefix. Prints its 64 hex digits.
bare_id() {
  local v="${1#sha256:}"
  [[ "$v" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$v"
}

# $1 what the id names, $2 the id the daemon reports, $3 the id the transfer
# record holds.
id_matches() {
  local got want
  got="$(bare_id "$2")" || {
    printf '::error::%s reports "%s", which is not a sha256 id\n' "$1" "$2"
    return 1
  }
  want="$(bare_id "$3")" || {
    printf '::error::the record holds "%s" for %s, which is not a sha256 id\n' "$3" "$1"
    return 1
  }
  if [ "$got" != "$want" ]; then
    printf '::error::%s is sha256:%s and the record holds sha256:%s\n' "$1" "$got" "$want"
    return 1
  fi
}

# $1 the RepoDigests of the MySQL image, one per line, $2 the mysql@sha256:<hex>
# the compose runs.
mysql_digest_present() {
  local want="${2#*@}"
  if ! [[ "$want" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    printf '::error::"%s" is not a mysql@sha256:<64 hex> reference\n' "$2"
    return 1
  fi
  if ! grep -qE "@${want}\$" <<<"$1"; then
    printf '::error::the MySQL image carries no RepoDigest %s: %s\n' "$want" "${1:-none}"
    return 1
  fi
}

# $1 the instance container's environment, one VAR=value per line. Spec 025
# criterion 2: online mode on, crash upload and usage report off, no dev path.
instance_env_check() {
  local args bad=0 token
  args="$(sed -n 's/^POCKETMINE_ARGS=//p' <<<"$1")"
  for token in --xbox-auth=true --auto-report.enabled=0 --anonymous-statistics.enabled=0; do
    if [[ " $args " != *" $token "* ]]; then
      printf '::error::POCKETMINE_ARGS "%s" lacks %s\n' "$args" "$token"
      bad=1
    fi
  done
  if [[ "$args" == *--riftal-dev-bots* ]]; then
    printf '::error::POCKETMINE_ARGS carries --riftal-dev-bots\n'
    bad=1
  fi
  if grep -q '^RIFTAL_DEV_ENV=' <<<"$1"; then
    printf '::error::the instance environment sets RIFTAL_DEV_ENV\n'
    bad=1
  fi
  return "$bad"
}

# $1 the JSON of the instance container's .NetworkSettings.Ports. Spec 025
# criterion 4 at the default bind: exactly 19132/udp, 19132/tcp and 19140 to
# 19160/udp, each published to the same number on 127.0.0.1 alone.
ports_check() {
  local hosts keys want mismatched bad=0
  if ! hosts="$(jq -r '[.[]? | arrays | .[] | .HostIp] | unique | join(" ")' <<<"$1")" \
    || ! keys="$(jq -r 'to_entries[] | select(.value | type == "array" and length > 0) | .key' <<<"$1" | sort)" \
    || ! mismatched="$(jq -r 'to_entries[] | .key as $k | (.value // [])[] | select(.HostPort != ($k | split("/")[0])) | $k' <<<"$1")"; then
    printf '::error::the published ports cannot be read as JSON: %s\n' "$1"
    return 1
  fi
  want="$( { printf '19132/tcp\n19132/udp\n'; seq 19140 19160 | sed 's|$|/udp|'; } | sort)"
  if [ "$hosts" != "127.0.0.1" ]; then
    printf '::error::the instance publishes on "%s", not on 127.0.0.1 alone\n' "$hosts"
    bad=1
  fi
  if [ "$keys" != "$want" ]; then
    printf '::error::the instance publishes %s, not 19132/tcp, 19132/udp and 19140 to 19160/udp\n' "$(tr '\n' ' ' <<<"$keys")"
    bad=1
  fi
  if [ -n "$mismatched" ]; then
    printf '::error::published to another host port than its own: %s\n' "$(tr '\n' ' ' <<<"$mismatched")"
    bad=1
  fi
  return "$bad"
}

# $1 a boot log, $2 R's org.riftal.phars, $3 its org.riftal.script-plugins. Every
# `roster <sha256>  <file>` line the start command printed is an entry of
# those labels, and at least one was printed.
roster_check() {
  local hash file n=0 bad=0 labels=",$2,$3,"
  while read -r hash file; do
    n=$((n + 1))
    if [[ "$labels" != *",$file=$hash,"* ]]; then
      printf '::error::the boot loaded %s at sha256 %s, which R'"'"'s labels do not name\n' "$file" "$hash"
      bad=1
    fi
  done < <(sed -n 's/^roster //p' "$1")
  if [ "$n" -eq 0 ]; then
    printf '::error::the boot log holds no roster line\n'
    bad=1
  fi
  return "$bad"
}

# $1 a first boot's log, $2 R's org.riftal.levels, then the zones of
# RIFTAL_LEVEL_ZONES. A release bakes every locked zone and a boot seeds only
# the listed ones, so each listed zone needs a seeded line with the hashes the
# label records for it. A label zone the instance does not list needs none.
seeded_check() {
  local log="$1" labels=",$2," zone hashes bad=0
  shift 2
  if [ "$#" -eq 0 ]; then
    printf '::error::no zone is listed to be seeded\n'
    return 1
  fi
  for zone in "$@"; do
    if [[ "$labels" != *",$zone="* ]]; then
      printf '::error::R'"'"'s org.riftal.levels names no %s\n' "$zone"
      bad=1
      continue
    fi
    hashes="${labels#*",$zone="}"
    hashes="${hashes%%,*}"
    if ! grep -qF "seed-levels: $zone seeded at /data/worlds/$zone content_sha256=${hashes%%:*} tree_sha256=${hashes##*:}" "$log"; then
      printf '::error::the first boot did not seed %s with the hashes of the tag\n' "$zone"
      bad=1
    fi
  done
  if grep -q 'LEVEL DIFFERS' "$log"; then
    printf '::error::the first boot logged LEVEL DIFFERS\n'
    bad=1
  fi
  return "$bad"
}

# $1 a boot log, then the plugin names the roster must enable and no others.
# Online mode must be reported enabled.
enabled_check() {
  local log="$1" got want bad=0
  shift
  got="$(sed -n 's/.*Enabling \([A-Za-z]*\) v[0-9.]*.*/\1/p' "$log" | sort | tr '\n' ' ')"
  want="$(printf '%s\n' "$@" | sort | tr '\n' ' ')"
  if [ "$got" != "$want" ]; then
    printf '::error::the boot enabled %sand the roster is %s\n' "$got" "$want"
    bad=1
  fi
  if ! grep -q 'Online mode is enabled' "$log" || grep -q 'Online mode is disabled' "$log"; then
    printf '::error::the boot did not report online mode enabled\n'
    bad=1
  fi
  return "$bad"
}

# $1 a /proc/<pid>/stat line. Prints when that process started, in kernel clock
# ticks since the host booted. Field 2 is the command name, which may hold spaces
# and parentheses, so the fields are counted from the last ") ".
start_ticks() {
  local -a fields
  [[ "$1" == *") "* ]] || return 1
  read -ra fields <<<"${1##*) }"
  [[ "${fields[19]-}" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "${fields[19]}"
}

# $1 the /proc/1/stat line of the container that must start first, $2 that of the
# one that must start after it. Compared in ticks since boot, which only rise:
# State.StartedAt is wall clock, and a step between the two starts reverses it.
start_order_check() {
  local first second
  first="$(start_ticks "$1")" && second="$(start_ticks "$2")" || {
    printf '::error::no start time can be read from "%s" and "%s"\n' "$1" "$2"
    return 1
  }
  if [ "$first" -ge "$second" ]; then
    printf '::error::the first process started at tick %s, not before the second at tick %s\n' "$first" "$second"
    return 1
  fi
}

# $1 a set's manifest.txt, $2 the volume name as backup.sh mounts it. Spec 025
# criterion 8: the volume's capture_mode is held and the set carries a
# capture_fence line, both for the one request.
manifest_check() {
  local held fence
  held="$(sed -n "s/^capture_mode\\.$2: held \\([A-Za-z0-9][A-Za-z0-9._-]*\\)\$/\\1/p" <<<"$1")"
  fence="$(sed -n 's/^capture_fence: \([A-Za-z0-9][A-Za-z0-9._-]*\)$/\1/p' <<<"$1")"
  if [ -z "$held" ]; then
    printf '::error::the manifest has no "capture_mode.%s: held <request>" line\n' "$2"
    return 1
  fi
  if [ -z "$fence" ]; then
    printf '::error::the manifest has no capture_fence line\n'
    return 1
  fi
  if [ "$held" != "$fence" ]; then
    printf '::error::the volume was held for request %s and the fence is request %s\n' "$held" "$fence"
    return 1
  fi
}

# $1 the JSON of `docker inspect` of the feedback worker's container, ADR 067
# proof 2: the one read-only bind of the secrets folder and two tmpfs and no
# volume, no published port, the image's healthcheck off, 1000:1000 with no
# privilege, no host network, a memory and a CPU limit, and an environment with
# no key or webhook name and no password but its own.
worker_check() {
  local json="$1" bad=0 got
  got="$(jq -r '.[0] | [.Mounts[] | "\(.Type) \(.Destination) \(.RW)"] | sort | join(", ")' <<<"$json")" || {
    printf '::error::the worker'"'"'s inspect output cannot be read as JSON\n'
    return 1
  }
  if [ "$got" != "bind /run/secrets/feedback false, tmpfs /data true, tmpfs /plugins true" ]; then
    printf '::error::the worker mounts "%s", not one read-only bind of the secrets folder and tmpfs at /data and /plugins\n' "$got"
    bad=1
  fi
  if ! jq -e '.[0] | (.HostConfig.PortBindings // {}) == {} and ((.NetworkSettings.Ports // {}) | map(select(. != null)) | length) == 0' <<<"$json" >/dev/null; then
    printf '::error::the worker publishes a port\n'
    bad=1
  fi
  if ! jq -e '.[0].Config.Healthcheck.Test == ["NONE"]' <<<"$json" >/dev/null; then
    printf '::error::the worker keeps the image'"'"'s healthcheck\n'
    bad=1
  fi
  if ! jq -e '.[0] | .Config.User == "1000:1000" and .HostConfig.Privileged == false and (.HostConfig.CapAdd // []) == [] and (.HostConfig.Devices // []) == [] and .HostConfig.NetworkMode != "host" and .HostConfig.RestartPolicy.Name == "unless-stopped" and .HostConfig.Memory > 0 and .HostConfig.NanoCpus > 0' <<<"$json" >/dev/null; then
    printf '::error::the worker is not 1000:1000, unprivileged, off the host network, restarted unless stopped and limited in memory and CPU\n'
    bad=1
  fi
  got="$(jq -r '.[0].Config.Env[] | split("=")[0] | select(test("API_KEY|WEBHOOK") or (test("^RIFTAL_DB_PASSWORD_") and . != "RIFTAL_DB_PASSWORD_FEEDBACK_WORKER"))' <<<"$json" | tr '\n' ' ')"
  if [ -n "$got" ]; then
    printf '::error::the worker'"'"'s environment names %s\n' "$got"
    bad=1
  fi
  return "$bad"
}
