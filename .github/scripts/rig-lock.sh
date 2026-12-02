#!/usr/bin/env bash
# This runner's own rig lock, which the bot-proofs job shares with devtools/rig.js
# (riftal-infra#1358). It excludes only jobs of the runner container whose /tmp
# holds the lock file, which run one at a time anyway, so it bounds nothing
# across runners; each runner's sidecar has a daemon of its own (ADR 052 item 5).
# A wait on it means a holder outlived its job in a persisting runner
# container. The lock is flock(1) on one file; the kernel frees it when its
# holder exits, so no crash leaves it stale.
#
# A flock lasts only as long as the process holding it, and each Actions step is
# its own shell. The holder is therefore a detached process that the take verb
# starts and the release verb ends, so one lock spans every step between them.
# It also ends by itself after RIG_LOCK_HOLD_SEC, so a runner that dies between
# the two cannot hold the lock for good.
#
#   bash rig-lock.sh take | rig-up-check | release

RIG_LOCK=/tmp/riftal-rig.lock
# devtools/rig-lock.js waits the same 4680 s: rig.js bounds one scenario at
# 2040 s, so a run of two takes up to 4080 s plus boot, and 4680 s is two bounds
# and 600 s of boot slack.
RIG_LOCK_WAIT_SEC=4680
# Above the bot-proofs job's 119 minute timeout (7140 s), so the lock outlasts
# every step between take and release; only a runner that dies in between
# leaves the holder to run this out. rig_lock_job.py holds the two together.
RIG_LOCK_HOLD_SEC=7200
RIG_LOCK_BUSY=75

rig_lock_state_dir() {
  printf '%s\n' "${RUNNER_TEMP:?}/riftal-rig-lock"
}

# Sets seconds, the caller's local, so a refusal prints on the step's own stdout.
rig_lock_wait_sec() {
  local raw="${RIFTAL_RIG_LOCK_WAIT_SEC-}"
  if [ -z "$raw" ]; then
    seconds="$RIG_LOCK_WAIT_SEC"
  elif [[ "$raw" =~ ^[1-9][0-9]*$ ]]; then
    seconds="$raw"
  else
    printf '::error::RIFTAL_RIG_LOCK_WAIT_SEC must be a whole number of seconds above 0, not "%s"\n' "$raw"
    return 1
  fi
}

# Takes the lock, waits for it up to rig_lock_wait_sec seconds, and writes the
# line a waiting rig.js prints. The holder's streams go to files: a background
# process left holding the step's own pipes would keep the step from ending.
take_rig_lock() {
  local dir seconds line pid code=0
  dir="$(rig_lock_state_dir)"
  rig_lock_wait_sec || return 1
  rm -rf "$dir"
  mkdir -p "$dir"
  line="bot-proofs run ${GITHUB_RUN_ID:?} since $(date -u +%FT%TZ)"
  if [ -e "$RIG_LOCK" ] && ! flock -n "$RIG_LOCK" true 2>/dev/null; then
    printf 'rig lock %s is held by %s; waiting up to %ss for it\n' "$RIG_LOCK" "$(head -n 1 "$RIG_LOCK" 2>/dev/null)" "$seconds"
  fi
  setsid flock -w "$seconds" -E "$RIG_LOCK_BUSY" "$RIG_LOCK" \
    sh -c 'printf "%s\n" "$1" > "$2"; echo held; exec sleep "$3"' sh "$line" "$RIG_LOCK" "$RIG_LOCK_HOLD_SEC" \
    </dev/null >"$dir/out" 2>"$dir/err" &
  pid=$!
  printf '%s\n' "$pid" >"$dir/pid"
  while ! grep -qx held "$dir/out" 2>/dev/null; do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || code=$?
      rm -f "$dir/pid"
      if [ "$code" -eq "$RIG_LOCK_BUSY" ]; then
        printf '::error::the rig lock %s stayed held by %s for %ss, so bot-proofs did not start; a holder outlived its job in the runner container\n' \
          "$RIG_LOCK" "$(head -n 1 "$RIG_LOCK" 2>/dev/null)" "$seconds"
      else
        printf '::error::taking the rig lock %s failed: flock exited %s: %s\n' "$RIG_LOCK" "$code" "$(cat "$dir/err")"
      fi
      return 1
    fi
    sleep 1
  done
  printf 'holding %s: %s\n' "$RIG_LOCK" "$line"
}

# Refuses while a rig other than this job's has running containers on the
# runner's sidecar daemon. A rig left by `rig.js up` holds no lock, so the lock
# alone does not exclude it. The same names rig.js checks.
no_rig_up() {
  local out line rig
  if ! out="$(timeout 30 docker ps --filter name=riftal_smoke_ --format '{{.Names}}')"; then
    printf '::error::listing the running rigs on docker failed, so bot-proofs does not start\n'
    return 1
  fi
  while IFS= read -r line; do
    if [[ "$line" =~ ^riftal_smoke_([a-z0-9][a-z0-9-]*)(_mysql)?$ ]]; then
      rig="${BASH_REMATCH[1]}"
      printf '::error::rig %s is up on this daemon, so bot-proofs did not start; run `node devtools/rig.js down %s --engine docker` to clear it\n' "$rig" "$rig"
      return 1
    fi
  done <<<"$out"
  printf 'no rig is up on docker\n'
}

# Ends the holder and its sleep together. Whether the lock is free afterwards is
# not asked of the file: a rig.js that was waiting may already hold it again.
release_rig_lock() {
  local dir pid i
  dir="$(rig_lock_state_dir)"
  if [ ! -f "$dir/pid" ]; then
    printf 'this job holds no rig lock\n'
    return 0
  fi
  pid="$(cat "$dir/pid")"
  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$dir/pid"
    printf '::error::the rig lock holder %s was gone before the release, so this job did not hold the lock throughout\n' "$pid"
    return 1
  fi
  kill -TERM -- "-$pid" 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  kill -KILL -- "-$pid" 2>/dev/null || true
  rm -f "$dir/pid"
  if kill -0 "$pid" 2>/dev/null; then
    printf '::error::the rig lock holder %s is still running after the release\n' "$pid"
    return 1
  fi
  printf 'released %s\n' "$RIG_LOCK"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1-}" in
    take) take_rig_lock ;;
    rig-up-check) no_rig_up ;;
    release) release_rig_lock ;;
    *)
      printf 'usage: rig-lock.sh take | rig-up-check | release\n' >&2
      exit 2
      ;;
  esac
fi
