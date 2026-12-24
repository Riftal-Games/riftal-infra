#!/usr/bin/env bash
# Scheduling wrapper around backup.sh: run once, then every
# BACKUP_INTERVAL_SECONDS, forever. A loop inside the container rather than
# host cron, because CLAUDE.md's containers-everywhere rule leaves no host to
# put a crontab on.
#
# A failed run is logged and the loop keeps going rather than exiting, so one
# bad run does not turn into no backups at all until someone notices the
# container died. A failure is usually a database that is not answering yet, so
# the next try comes after BACKUP_RETRY_SECONDS, at most BACKUP_RETRY_MAX times
# in a row, and then the loop waits its interval again. A run that succeeds
# resets the count.
set -euo pipefail

INTERVAL="${BACKUP_INTERVAL_SECONDS:-21600}"
RETRY_SECONDS="${BACKUP_RETRY_SECONDS:-300}"
RETRY_MAX="${BACKUP_RETRY_MAX:-3}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

retries=0
while true; do
  wait_seconds="$INTERVAL"
  if bash "$SCRIPT_DIR/backup.sh"; then
    retries=0
  else
    echo "backup-loop: run at $(date -u +%Y-%m-%dT%H:%M:%SZ) failed, see the error above" >&2
    if [ "$retries" -lt "$RETRY_MAX" ]; then
      retries=$((retries + 1))
      wait_seconds="$RETRY_SECONDS"
      echo "backup-loop: retry $retries of $RETRY_MAX in ${RETRY_SECONDS}s" >&2
    else
      retries=0
    fi
  fi
  sleep "$wait_seconds"
done
