# Sourced by harness.sh and await-selftest.sh. Reads the caller's $log.
# shellcheck shell=bash

# $1 a literal string; $2 how many times it must appear; $3 seconds to wait.
# True only once a count of at least $2 has been read. The server's log is made
# by a background job, so it can be missing when this starts, and a log that
# cannot be read counts zero.
await() {
  local deadline=$(($(date +%s) + $3)) count
  while :; do
    count="$(grep -cF -- "$1" "$log" 2>/dev/null)" || true
    if [ "${count:-0}" -ge "$2" ]; then return 0; fi
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 0.2
  done
}
