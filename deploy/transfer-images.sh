#!/usr/bin/env bash
# Moves the release image (R) and the ops image (B) to a host with no registry
# (riftal-infra#1429, spec 016 criterion 7, ADR 045 item 1). Nothing is pushed
# anywhere, and MySQL is not in the archive: the compose runs it by digest from
# Docker Hub.
#
#   transfer-images.sh save <release dir> <R ref> <B ref>
#   transfer-images.sh load <release dir>
#
#   CONTAINER_RUNTIME   default docker; may carry arguments
#   MYSQL_IMAGE         load only, optional: the mysql@sha256:<digest> the
#                       compose runs. When set, the loaded daemon must hold
#                       that image with the digest in its RepoDigests.
#
# save runs on the daemon that built the images. <release dir> must be absent or
# empty, and receives three files at its top:
#   images-<tag>.tar   R and B in one docker save
#   record             exactly three KEY=VALUE lines, R_ID, B_ID and
#                      ARCHIVE_SHA256, each 64 hex digits (the file
#                      devtools/user-test/rehearsal-checks.js parses)
#   meta               R_REF, B_REF and SAVE_STORE, which load reads
# The record is written last, so a directory without it is an unfinished save.
# Both refs must be <name>:<tag> with the same tag, never latest. Both images
# must carry every org.riftal.* label their kind needs and pass the pair check
# below, or nothing is written.
#
# load runs on the target daemon, from the directory copied there. It checks the
# archive's sha256 against the record and the daemon's image store against the
# one save recorded, both before docker load, then loads, checks that each ref
# holds the recorded id, reads the labels back and runs the pair check. An image
# id depends on the store: a classic graphdriver reports the config digest and
# the containerd image store the manifest digest, so a pair of daemons that
# differ in store would disagree on every id.
#
# The pair check: R's org.riftal.backup-image is B's id, and B's infra-commit,
# game-commit and grants-sha256 equal R's.
#
# Sourcing this file sets errexit, nounset and pipefail in the caller and
# defines the functions below. It runs nothing.
set -euo pipefail

R_LABELS=(
  org.riftal.core-image org.riftal.phars org.riftal.script-plugins
  org.riftal.resource-packs org.riftal.game-commit org.riftal.infra-commit
  org.riftal.grants-sha256 org.riftal.world-index-sha256 org.riftal.levels
  org.riftal.feedback-worker org.riftal.backup-image
)
B_LABELS=(
  org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256
  org.riftal.migrations-sha256 org.riftal.ops-sha256
)
PAIR_LABELS=(org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256)

read -r -a RUNTIME <<<"${CONTAINER_RUNTIME:-docker}"

rt() { "${RUNTIME[@]}" "$@"; }

die() {
  printf '::error::%s\n' "$1" >&2
  return 1
}

# $1 an image ref. Succeeds for <name>:<tag> where the tag is not latest.
tagged_ref() {
  local ref="$1" name tag
  if [[ "$ref" != *:* ]] || [[ "$ref" == *@* ]]; then
    die "$ref is not <name>:<tag>; an untagged or digest-only image is refused"
    return 1
  fi
  name="${ref%:*}"
  tag="${ref##*:}"
  if ! [[ "$name" =~ ^[a-z0-9][a-z0-9._/-]*$ ]] || ! [[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
    die "$ref is not a plain <name>:<tag>"
    return 1
  fi
  if [ "$tag" = latest ]; then
    die "$ref is tagged latest; a release image is never moved under a moving tag"
    return 1
  fi
}

# $1 a value. Prints it as 64 lowercase hex digits with any sha256: prefix
# dropped, or returns 1.
hex64() {
  local bare="${1#sha256:}"
  [[ "$bare" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$bare"
}

# Prints the daemon's image store: graphdriver-<driver> or containerd-<driver>.
image_store() {
  local driver status
  driver="$(rt info --format '{{.Driver}}')" || return 1
  status="$(rt info --format '{{.DriverStatus}}')" || return 1
  if [ -z "$driver" ]; then
    die "the daemon reports no storage driver, so its image store cannot be named"
    return 1
  fi
  if [[ "$status" == *io.containerd.snapshotter.v1* ]]; then
    printf 'containerd-%s' "$driver"
  else
    printf 'graphdriver-%s' "$driver"
  fi
}

# $1 an image ref, $2 a label. Prints the label's value, empty when absent.
image_label() {
  rt image inspect --format "{{index .Config.Labels \"$2\"}}" "$1"
}

# $1 an image ref. Prints its id as 64 hex digits.
image_id() {
  local id
  id="$(rt image inspect --format '{{.Id}}' "$1")" || {
    die "$1 is not on this daemon"
    return 1
  }
  hex64 "$id" || die "$1 reports id \"$id\", which is not a sha256 id"
}

# $1 an image ref, $2 R or B, then the labels it needs. Fails naming each
# missing one.
need_labels() {
  local ref="$1" kind="$2" label bad=0
  shift 2
  for label in "$@"; do
    if [ -z "$(image_label "$ref" "$label")" ]; then
      die "$kind image $ref has no $label label"
      bad=1
    fi
  done
  return "$bad"
}

# $1 R's ref, $2 B's ref. Both are on this daemon with their labels read.
pair_check() {
  local r="$1" b="$2" bid want label rv bv bad=0
  need_labels "$r" R "${R_LABELS[@]}" || bad=1
  need_labels "$b" B "${B_LABELS[@]}" || bad=1
  [ "$bad" -eq 0 ] || return 1
  bid="$(image_id "$b")" || return 1
  want="$(image_label "$r" org.riftal.backup-image)"
  if [ "$(hex64 "$want" || printf '%s' "$want")" != "$bid" ]; then
    die "$r names ops image $want in org.riftal.backup-image, and $b is sha256:$bid"
    bad=1
  fi
  for label in "${PAIR_LABELS[@]}"; do
    rv="$(image_label "$r" "$label")"
    bv="$(image_label "$b" "$label")"
    if [ "$rv" != "$bv" ]; then
      die "$label is $rv on $r and $bv on $b"
      bad=1
    fi
  done
  return "$bad"
}

# $1 a file of KEY=VALUE lines, then the keys it must hold, each once. Sets
# REC_<KEY> for each and refuses any other line, a repeat or a missing key.
read_keyed() {
  local file="$1" line key seen=" " want
  shift
  if [ ! -f "$file" ]; then
    die "$file is missing"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    key="${line%%=*}"
    if [[ "$line" != *=* ]] || ! [[ " $* " == *" $key "* ]]; then
      die "$file holds a line that is not one of $*: $line"
      return 1
    fi
    if [[ "$seen" == *" $key "* ]]; then
      die "$file gives $key twice"
      return 1
    fi
    seen+="$key "
    printf -v "REC_$key" '%s' "${line#*=}"
  done <"$file"
  for want in "$@"; do
    if [[ "$seen" != *" $want "* ]]; then
      die "$file has no $want"
      return 1
    fi
  done
}

# $1 a release dir. Prints the name of its one .tar, or returns 1.
archive_in() {
  local tars=() f
  for f in "$1"/*.tar; do
    [ -e "$f" ] && tars+=("${f##*/}")
  done
  if [ "${#tars[@]}" -ne 1 ]; then
    die "$1 holds ${#tars[@]} .tar files, not one"
    return 1
  fi
  printf '%s' "${tars[0]}"
}

# $1 mysql@sha256:<digest>. The daemon holds it and its RepoDigests carry the
# digest.
mysql_check() {
  local ref="$1" digest digests
  if ! [[ "$ref" =~ ^[a-z0-9][a-z0-9._/-]*@sha256:[0-9a-f]{64}$ ]]; then
    die "MYSQL_IMAGE $ref is not <name>@sha256:<64 hex>; the compose runs MySQL by digest"
    return 1
  fi
  digest="${ref#*@}"
  if ! digests="$(rt image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$ref" 2>/dev/null)"; then
    die "$ref is not on this daemon; pull it by that digest first"
    return 1
  fi
  if ! grep -qE "@${digest}\$" <<<"$digests"; then
    die "$ref is on this daemon with RepoDigests that do not carry $digest"
    return 1
  fi
}

save() {
  local dir="${1:?usage: transfer-images.sh save <release dir> <R ref> <B ref>}"
  local r="${2:?missing R ref}" b="${3:?missing B ref}"
  local tag rid bid store archive sha

  tagged_ref "$r" || return 1
  tagged_ref "$b" || return 1
  tag="${r##*:}"
  if [ "${b##*:}" != "$tag" ]; then
    die "$r and $b carry different tags; the ops image takes the release tag"
    return 1
  fi
  if [ -e "$dir" ] && { [ ! -d "$dir" ] || [ -n "$(ls -A "$dir")" ]; }; then
    die "$dir exists and is not an empty directory; a release directory is written once"
    return 1
  fi
  rid="$(image_id "$r")" || return 1
  bid="$(image_id "$b")" || return 1
  pair_check "$r" "$b" || return 1
  store="$(image_store)" || return 1

  mkdir -p "$dir" || return 1
  archive="images-$tag.tar"
  if ! rt save -o "$dir/$archive" "$r" "$b"; then
    die "docker save failed"
    return 1
  fi
  if [ ! -s "$dir/$archive" ]; then
    die "$dir/$archive is empty"
    return 1
  fi
  sha="$(sha256sum "$dir/$archive" | cut -d' ' -f1)" || return 1
  printf 'R_REF=%s\nB_REF=%s\nSAVE_STORE=%s\n' "$r" "$b" "$store" >"$dir/meta" || return 1
  printf 'R_ID=%s\nB_ID=%s\nARCHIVE_SHA256=%s\n' "$rid" "$bid" "$sha" >"$dir/record.part" || return 1
  mv "$dir/record.part" "$dir/record" || return 1
  printf 'saved %s (%s)\n' "$r" "$rid"
  printf 'saved %s (%s)\n' "$b" "$bid"
  printf 'image store %s\n' "$store"
  printf 'archive %s sha256 %s\n' "$dir/$archive" "$sha"
}

load() {
  local dir="${1:?usage: transfer-images.sh load <release dir>}"
  local archive got want store label

  read_keyed "$dir/record" R_ID B_ID ARCHIVE_SHA256 || return 1
  local rid bid sha
  rid="$(hex64 "$REC_R_ID")" || { die "record R_ID is not 64 hex digits"; return 1; }
  bid="$(hex64 "$REC_B_ID")" || { die "record B_ID is not 64 hex digits"; return 1; }
  sha="$(hex64 "$REC_ARCHIVE_SHA256")" || { die "record ARCHIVE_SHA256 is not 64 hex digits"; return 1; }
  read_keyed "$dir/meta" R_REF B_REF SAVE_STORE || return 1
  local r="$REC_R_REF" b="$REC_B_REF" saved_store="$REC_SAVE_STORE"
  tagged_ref "$r" || return 1
  tagged_ref "$b" || return 1
  if [ "${r##*:}" != "${b##*:}" ]; then
    die "$r and $b carry different tags"
    return 1
  fi
  archive="$(archive_in "$dir")" || return 1

  got="$(sha256sum "$dir/$archive" | cut -d' ' -f1)" || return 1
  if [ "$got" != "$sha" ]; then
    die "$archive is sha256 $got and the record holds $sha; not loaded"
    return 1
  fi

  store="$(image_store)" || return 1
  if [ "$store" != "$saved_store" ]; then
    die "this daemon's image store is $store and the images were saved from $saved_store; their ids differ across stores, not loaded"
    return 1
  fi

  rt load -i "$dir/$archive" >/dev/null || { die "docker load failed"; return 1; }

  got="$(image_id "$r")" || return 1
  if [ "$got" != "$rid" ]; then
    die "$r loaded as sha256:$got and the record holds sha256:$rid"
    return 1
  fi
  got="$(image_id "$b")" || return 1
  if [ "$got" != "$bid" ]; then
    die "$b loaded as sha256:$got and the record holds sha256:$bid"
    return 1
  fi
  pair_check "$r" "$b" || return 1

  if [ -n "${MYSQL_IMAGE:-}" ]; then
    mysql_check "$MYSQL_IMAGE" || return 1
    want="mysql ${MYSQL_IMAGE#*@}"
  else
    want="mysql not checked, MYSQL_IMAGE is not set"
  fi

  printf 'archive %s sha256 %s ok\n' "$archive" "$sha"
  printf 'image store %s\n' "$store"
  printf 'loaded %s sha256:%s\n' "$r" "$rid"
  for label in "${R_LABELS[@]}"; do
    printf '  %s=%s\n' "$label" "$(image_label "$r" "$label")"
  done
  printf 'loaded %s sha256:%s\n' "$b" "$bid"
  for label in "${B_LABELS[@]}"; do
    printf '  %s=%s\n' "$label" "$(image_label "$b" "$label")"
  done
  printf 'pair check ok\n'
  printf '%s\n' "$want"
}

main() {
  local mode="${1:-}"
  [ "$#" -eq 0 ] || shift
  case "$mode" in
    save) save "$@" ;;
    load) load "$@" ;;
    *)
      printf 'usage: transfer-images.sh save <release dir> <R ref> <B ref> | load <release dir>\n' >&2
      return 2
      ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
