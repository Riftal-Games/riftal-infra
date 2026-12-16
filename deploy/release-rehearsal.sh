#!/usr/bin/env bash
# CI only (level-venue.yml, release mode). Rehearses GO-LIVE.md's real-image
# steps on the release tag N the job just built, with the rollback tag N-1.
#
#   release-rehearsal.sh <refs file>     the file level-venue.sh wrote
#   release-rehearsal.sh --reap          removes what a run can leave behind
#
# It prints N's transfer-images.sh save record, reads step 3's notice from N's
# image, runs alpha-selftest.sh --production on N (steps 2, 4, 6 and 7 and
# criterion 2) and rollback-check.sh from N to N-1 (step 5), then runs
# riftal-deploy.sh on a throwaway production stack of N-1 (deploy-rehearsal.sh).
# Nothing is pushed or uploaded, and the only pull is the compose's MySQL by
# digest. N stays on the daemon; N-1, under riftal_smoke_prev/, is removed with
# everything else.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
. "$DIR/release-rehearsal-lib.sh"
. "$ROOT/images/devtools-image.sh"

SELFTEST_SCRIPT="${SELFTEST_SCRIPT:-$DIR/alpha-selftest.sh}"
ROLLBACK_SCRIPT="${ROLLBACK_SCRIPT:-$DIR/rollback-check.sh}"
TRANSFER_SCRIPT="${TRANSFER_SCRIPT:-$DIR/transfer-images.sh}"
DEPLOY_REHEARSAL_SCRIPT="${DEPLOY_REHEARSAL_SCRIPT:-$DIR/deploy-rehearsal.sh}"
SCRATCH=""

die() {
  printf '::error::%s\n' "$1"
  exit 1
}
section() { printf '\n== %s\n' "$1"; }

# The runner takes one job at a time and this workflow one run at a time, so
# every riftal_smoke_rb_, _rehearse_ and _prev object here is this run's or a
# dead run's. A server gets SIGTERM, its own clean stop, before it is removed.
reap() {
  local found=()
  mapfile -t found < <(docker ps -aq --filter name=riftal_smoke_rb_ --filter name=riftal_smoke_rehearse_)
  if [ "${#found[@]}" -gt 0 ]; then
    docker stop -t 60 "${found[@]}" >/dev/null 2>&1 || true
    docker rm -v "${found[@]}" >/dev/null 2>&1 || true
  fi
  mapfile -t found < <(docker volume ls -q --filter name=riftal_smoke_rb_)
  [ "${#found[@]}" -eq 0 ] || docker volume rm "${found[@]}" >/dev/null 2>&1 || true
  mapfile -t found < <(docker network ls -q --filter name=riftal_smoke_rb_)
  [ "${#found[@]}" -eq 0 ] || docker network rm "${found[@]}" >/dev/null 2>&1 || true
  mapfile -t found < <(docker image ls --format '{{.Repository}}:{{.Tag}}' | grep '^riftal_smoke_prev/' || true)
  [ "${#found[@]}" -eq 0 ] || docker image rm "${found[@]}" >/dev/null 2>&1 || true
}

cleanup() {
  reap
  [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
}

# $1 the refs file, $2 a key. Prints its value.
ref_of() { sed -n "s/^$2=//p" "$1"; }

# $1 a release dir, $2 R's ref, $3 B's ref.
save_release() {
  bash "$TRANSFER_SCRIPT" save "$1" "$2" "$3" || die "transfer-images.sh save failed for $2"
  printf 'record of %s:\n' "${2##*:}"
  sed 's/^/        /' "$1/record"
}

main() {
  local refs="${1:?usage: release-rehearsal.sh <refs file> | --reap}"
  local n_r n_b p_r p_b mysql notice status=0 outcome
  [ -f "$refs" ] || die "$refs is missing; level-venue.sh writes it after both builds"
  n_r="$(ref_of "$refs" N_R)" n_b="$(ref_of "$refs" N_B)" p_r="$(ref_of "$refs" P_R)" p_b="$(ref_of "$refs" P_B)"
  [ -n "$n_r" ] && [ -n "$n_b" ] && [ -n "$p_r" ] && [ -n "$p_b" ] || die "$refs does not name N_R, N_B, P_R and P_B"
  [[ "$p_r" == riftal_smoke_prev/* && "$p_b" == riftal_smoke_prev/* ]] || die "N-1 is $p_r and $p_b, not under riftal_smoke_prev/"
  devtools_image || die "the offline-mode login needs the pinned devtools image"
  export DEVTOOLS_IMAGE
  printf 'devtools image %s (%s)\n' "$DEVTOOLS_IMAGE" "$(docker image inspect --format '{{.Id}}' "$DEVTOOLS_IMAGE")"
  mysql="$(sed -n 's/^    image: \(mysql@sha256:[0-9a-f]\{64\}\)$/\1/p' "$DIR/production/compose.yaml")"
  [ -n "$mysql" ] || die "the production compose names no MySQL digest"

  SCRATCH="$(mktemp -d)"
  trap cleanup EXIT

  section "the transfer record of N"
  save_release "$SCRATCH/n" "$n_r" "$n_b"

  section "GO-LIVE step 3: the wipe notice in the release image"
  notice="$(docker run --rm -m 1g --cpus 1 --network none --entrypoint php "$n_r" -r "$NOTICE_READ")" \
    || die "the wipe notice cannot be read from $n_r"
  printf '%s\n' "$notice"
  notice_check "$notice" || die "step 3 failed on $n_r"

  section "GO-LIVE steps 2, 4, 6 and 7 and criterion 2 on $n_r"
  REHEARSAL_RELEASE_DIR="$SCRATCH/n" bash "$SELFTEST_SCRIPT" --production \
    || die "the production compose pass list failed on $n_r"

  section "GO-LIVE step 5: rollback from N to N-1"
  docker pull -q "$mysql" >/dev/null || die "$mysql cannot be pulled"
  save_release "$SCRATCH/p" "$p_r" "$p_b"
  MYSQL_IMAGE="$mysql" bash "$ROLLBACK_SCRIPT" "$SCRATCH/n" "$SCRATCH/p" "$SCRATCH/evidence" || status=$?
  outcome="$(rollback_outcome "$status" "$SCRATCH/evidence/report.txt")" || die "step 5 failed: ${outcome#::error::}"
  printf '%s\n' "$outcome"

  section "riftal-deploy.sh on a throwaway production stack of N-1"
  bash "$DEPLOY_REHEARSAL_SCRIPT" "$refs" "$SCRATCH/deploy" || die "riftal-deploy.sh failed on the throwaway stack, read the log above"
  [ -s "$SCRATCH/deploy/result" ] || die "deploy-rehearsal.sh wrote no result line"

  printf '\nRELEASE REHEARSAL PASS: %s on runner %s\n' "$n_r" "${RUNNER_NAME:-unknown}"
  sed 's/^/  /' "$SCRATCH/n/record"
  printf '  %s\n' "$outcome"
  printf '  %s\n' "$(cat "$SCRATCH/deploy/result")"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  if [ "${1:-}" = --reap ]; then
    reap
  else
    main "$@"
  fi
fi
