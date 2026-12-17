#!/usr/bin/env bash
# CI only (level-venue.yml, release mode, its push job). Sends the release image
# (R) and the ops image (B) to the organisation's private container registry,
# tagged with the release tag, and prints the digest the registry holds for each
# (riftal-infra#1845). The host pulls both by those digests with
# `riftal-deploy.sh fetch`.
#
#   registry-push.sh refs <refs file>
#       prints RELEASE_REF, RELEASE_ID, OPS_REF and OPS_ID for the file
#       level-venue.sh wrote, one KEY=VALUE per line
#   registry-push.sh push <R ref> <R id> <B ref> <B id>
#
#   GITHUB_TOKEN, GITHUB_ACTOR  push only, required: the job's own token, which
#                               holds packages: write on that job alone
#   GITHUB_API_URL              default https://api.github.com
#   GITHUB_STEP_SUMMARY         when set, the record is appended there as well
#
# push sends nothing unless both images on this daemon carry the ids given. Each
# package's visibility is read through the API before its push and again after
# it, and anything but private ends the run: before a push, nothing is sent;
# after one, no record is printed and the package is to be treated as exposed.
# A package that does not exist yet is first created by a one-file probe image
# under the tag probe, which has to read private before a release image follows.
# The login lives in a throwaway Docker config directory, the token reaches
# docker on stdin and curl through its config on stdin, and neither is ever on a
# command line or in the log.
#
# The package names below are the ones riftal-deploy.sh fetch pulls.
set -euo pipefail

HOST=ghcr.io
ORG=riftal-games
RELEASE_PACKAGE=riftal-release
OPS_PACKAGE=riftal-ops
API="${GITHUB_API_URL:-https://api.github.com}"
SCRATCH=""

die() {
  printf '::error::%s\n' "$1" >&2
  return 1
}

cleanup() {
  [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
}

# $1 a refs file, $2 a key. Prints its value.
ref_of() { sed -n "s/^$2=//p" "$1"; }

refs() {
  local file="${1:?usage: registry-push.sh refs <refs file>}" r b rid bid
  [ -f "$file" ] || { die "$file is missing"; return 1; }
  r="$(ref_of "$file" N_R)" b="$(ref_of "$file" N_B)"
  [ -n "$r" ] && [ -n "$b" ] || { die "$file does not name N_R and N_B"; return 1; }
  rid="$(docker image inspect --format '{{.Id}}' "$r")" || { die "$r is not on this daemon"; return 1; }
  bid="$(docker image inspect --format '{{.Id}}' "$b")" || { die "$b is not on this daemon"; return 1; }
  printf 'RELEASE_REF=%s\nRELEASE_ID=%s\nOPS_REF=%s\nOPS_ID=%s\n' "$r" "$rid" "$b" "$bid"
}

# $1 a package. Prints private, public, internal or absent, and returns 0. Any
# other answer, a refused or failed call included, prints unreadable and
# returns 1, so a caller that does not read private never goes on.
visibility() {
  local code value
  code="$(printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" \
    | curl -sS -K - -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      -o "$SCRATCH/visibility.json" -w '%{http_code}' "$API/orgs/$ORG/packages/container/$1" 2>/dev/null)" || code=000
  case "$code" in
    404) echo absent; return 0 ;;
    200)
      value="$(sed -n 's/.*"visibility": *"\([a-z]*\)".*/\1/p' "$SCRATCH/visibility.json" | head -n 1)"
      case "$value" in
        private | public | internal) echo "$value"; return 0 ;;
      esac ;;
  esac
  echo unreadable
  return 1
}

# $1 a package. Succeeds only when it reads private.
require_private() {
  local v
  v="$(visibility "$1")" || true
  [ "$v" = private ] || { die "package $ORG/$1 reads $v, not private"; return 1; }
}

# $1 a package. Creates it with a probe image when it does not exist, and
# succeeds only when it then reads private.
ready_package() {
  local v="" dir="$SCRATCH/probe" ref="$HOST/$ORG/$1:probe"
  v="$(visibility "$1")" || true
  case "$v" in
    private) return 0 ;;
    absent) ;;
    *) die "package $ORG/$1 reads $v, not private; nothing is pushed"; return 1 ;;
  esac
  mkdir -p "$dir"
  printf 'probe\n' >"$dir/probe"
  tar -C "$dir" -cf - probe | docker import - "$ref" >/dev/null || { die "the probe image for $1 cannot be made"; return 1; }
  docker push "$ref" >/dev/null || { die "the probe image for $1 cannot be pushed"; return 1; }
  docker image rm "$ref" >/dev/null 2>&1 || true
  require_private "$1"
}

# $1 a local ref, $2 a package, $3 the tag. Prints the digest the registry
# reports for the push.
push_one() {
  local out digest remote="$HOST/$ORG/$2:$3"
  docker tag "$1" "$remote" || { die "cannot tag $1 as $remote"; return 1; }
  out="$(docker push "$remote" 2>&1)" || { tail -n 3 <<<"$out" >&2; die "docker push of $remote failed"; return 1; }
  digest="$(sed -n 's/.*digest: \(sha256:[0-9a-f]\{64\}\).*/\1/p' <<<"$out" | tail -n 1)"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { die "the push of $remote printed no digest"; return 1; }
  printf '%s' "$digest"
}

# $1 R ref, $2 R id, $3 B ref, $4 B id.
push() {
  local r="${1:?usage: registry-push.sh push <R ref> <R id> <B ref> <B id>}" rid="${2:?missing R id}"
  local b="${3:?missing B ref}" bid="${4:?missing B id}" tag got rd bd record
  [ -n "${GITHUB_TOKEN:-}" ] && [ -n "${GITHUB_ACTOR:-}" ] || { die "GITHUB_TOKEN and GITHUB_ACTOR are not set"; return 1; }
  tag="${r##*:}"
  [[ "$r" == *:* && "$b" == *:* ]] || { die "$r and $b are not <name>:<tag>"; return 1; }
  [[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] && [ "$tag" != latest ] || { die "$r carries no plain release tag"; return 1; }
  [ "${b##*:}" = "$tag" ] || { die "$r and $b carry different tags"; return 1; }
  [[ "$rid" =~ ^sha256:[0-9a-f]{64}$ && "$bid" =~ ^sha256:[0-9a-f]{64}$ ]] || { die "an image id is not sha256:<64 hex>"; return 1; }
  got="$(docker image inspect --format '{{.Id}}' "$r")" || { die "$r is not on this daemon; the push job did not land on the runner that built it"; return 1; }
  [ "$got" = "$rid" ] || { die "$r is $got here, not the $rid the build job named"; return 1; }
  got="$(docker image inspect --format '{{.Id}}' "$b")" || { die "$b is not on this daemon"; return 1; }
  [ "$got" = "$bid" ] || { die "$b is $got here, not the $bid the build job named"; return 1; }

  SCRATCH="$(mktemp -d)"
  trap cleanup EXIT
  export DOCKER_CONFIG="$SCRATCH/docker"
  mkdir -p "$DOCKER_CONFIG"
  printf '%s' "$GITHUB_TOKEN" | docker login "$HOST" -u "$GITHUB_ACTOR" --password-stdin >/dev/null \
    || { die "docker login to $HOST failed"; return 1; }

  ready_package "$RELEASE_PACKAGE" || return 1
  ready_package "$OPS_PACKAGE" || return 1
  rd="$(push_one "$r" "$RELEASE_PACKAGE" "$tag")" || return 1
  bd="$(push_one "$b" "$OPS_PACKAGE" "$tag")" || return 1
  require_private "$RELEASE_PACKAGE" || { die "$HOST/$ORG/$RELEASE_PACKAGE holds a release image that is not private: do not pull it, and remove the package"; return 1; }
  require_private "$OPS_PACKAGE" || { die "$HOST/$ORG/$OPS_PACKAGE holds an ops image that is not private: do not pull it, and remove the package"; return 1; }

  record="$(printf 'REGISTRY RECORD %s\nRELEASE_REF=%s/%s/%s@%s\nOPS_REF=%s/%s/%s@%s\nRELEASE_DIGEST=%s\nOPS_DIGEST=%s\non the host: riftal-deploy.sh fetch %s %s %s\n' \
    "$tag" "$HOST" "$ORG" "$RELEASE_PACKAGE" "$rd" "$HOST" "$ORG" "$OPS_PACKAGE" "$bd" "$rd" "$bd" "$tag" "$rd" "$bd")"
  printf '%s\n' "$record"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || printf '```\n%s\n```\n' "$record" >>"$GITHUB_STEP_SUMMARY"
}

main() {
  local mode="${1:-}"
  [ "$#" -eq 0 ] || shift
  case "$mode" in
    refs) refs "$@" ;;
    push) push "$@" ;;
    *)
      printf 'usage: registry-push.sh refs <refs file> | push <R ref> <R id> <B ref> <B id>\n' >&2
      return 2
      ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
