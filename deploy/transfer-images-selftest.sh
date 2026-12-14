#!/usr/bin/env bash
# Self-test for transfer-images.sh (riftal-infra#1429). Uses a fake container
# runtime that keeps each daemon as a directory and starts no container, so it
# needs no daemon. save writes the archive, the record of exactly three lines
# and the meta file, and refuses a latest, untagged or differently tagged ref,
# an image missing any org.riftal.* label it needs, a pair whose ids or commits
# disagree, and a directory that is not empty, writing nothing. load refuses a
# tampered archive before anything is loaded, a record that is missing, short,
# repeated or carries another line, a daemon whose image store differs, an id
# that is not the recorded one, and every pair or label fault in an archive
# made without save's checks. It checks the MySQL digest when MYSQL_IMAGE is set.
# TRANSFER_IMAGES names another copy of the script to test.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${TRANSFER_IMAGES:-$DIR/transfer-images.sh}"
. "$SCRIPT"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=81
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# The labels ADR 045 and spec 025 name, spelled out here so a label dropped from
# the script's own lists fails a case instead of shrinking the loops below.
SPEC_R_LABELS=(
  org.riftal.core-image org.riftal.phars org.riftal.script-plugins
  org.riftal.resource-packs org.riftal.game-commit org.riftal.infra-commit
  org.riftal.grants-sha256 org.riftal.world-index-sha256 org.riftal.levels
  org.riftal.feedback-worker org.riftal.backup-image
)
SPEC_B_LABELS=(
  org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256
  org.riftal.migrations-sha256 org.riftal.ops-sha256
)
SPEC_PAIR_LABELS=(org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Each daemon is a directory: images/<ref>/id, labels/<key> and an optional
# repodigests, beside driver and status for the image store.
cat >"$work/runtime" <<'EOF'
#!/usr/bin/env bash
d="${FAKE_DAEMON:?}"
imgdir() { printf '%s/images/%s' "$d" "${1//[\/:@]/_}"; }
case "$1" in
  info)
    case "$3" in
      '{{.Driver}}') cat "$d/driver" ;;
      '{{.DriverStatus}}') cat "$d/status" ;;
      *) exit 3 ;;
    esac ;;
  image)
    fmt="$4"
    i="$(imgdir "$5")"
    [ -d "$i" ] || exit 1
    case "$fmt" in
      '{{.Id}}') cat "$i/id" ;;
      '{{index .Config.Labels "'*'"}}')
        key="${fmt#*\"}"
        key="${key%\"*}"
        if [ -f "$i/labels/$key" ]; then cat "$i/labels/$key"; else echo; fi ;;
      *RepoDigests*) if [ -f "$i/repodigests" ]; then cat "$i/repodigests"; fi ;;
      *) exit 3 ;;
    esac ;;
  save)
    out="$3"
    shift 3
    names=()
    for ref in "$@"; do
      [ -d "$(imgdir "$ref")" ] || exit 1
      names+=("${ref//[\/:@]/_}")
    done
    tar -cf "$out" -C "$d/images" "${names[@]}" ;;
  load)
    mkdir -p "$d/images"
    tar -xf "$3" -C "$d/images" ;;
  *) exit 3 ;;
esac
EOF
chmod +x "$work/runtime"
export CONTAINER_RUNTIME="$work/runtime"
read -r -a RUNTIME <<<"$CONTAINER_RUNTIME"

hexid() { printf "$1%.0s" {1..64}; }
ID_R="$(hexid a)"
ID_B="$(hexid b)"
INFRA="$(hexid 1 | cut -c1-40)"
GAME="$(hexid 2 | cut -c1-40)"
GRANTS="$(hexid 3)"
tag="2026-12-01-core1234567-game2222222-infra1111111"
R="riftal_smoke_transfer/pocketmine-mp:$tag"
B="riftal_smoke_transfer/backup:$tag"
MYSQL_DIGEST="$(hexid 4)"
MYSQL="mysql@sha256:$MYSQL_DIGEST"

# $1 the daemon directory, $2 its driver, $3 its DriverStatus.
mkdaemon() {
  mkdir -p "$1/images"
  printf '%s\n' "$2" >"$1/driver"
  printf '%s\n' "$3" >"$1/status"
}
# $1 daemon, $2 ref, $3 id, then label=value pairs.
mkimage() {
  local d="$1" ref="$2" id="$3" kv i
  shift 3
  i="$d/images/${ref//[\/:@]/_}"
  mkdir -p "$i/labels"
  printf 'sha256:%s\n' "$id" >"$i/id"
  for kv in "$@"; do printf '%s\n' "${kv#*=}" >"$i/labels/${kv%%=*}"; done
}
# $1 daemon. Lays out a consistent R and B on it.
mkpair() {
  local d="$1"
  mkimage "$d" "$R" "$ID_R" \
    org.riftal.core-image=core:x org.riftal.phars=a=1 org.riftal.script-plugins=b=2 \
    org.riftal.resource-packs=c=3 org.riftal.game-commit="$GAME" org.riftal.infra-commit="$INFRA" \
    org.riftal.grants-sha256="$GRANTS" org.riftal.world-index-sha256="$(hexid 5)" \
    org.riftal.levels=pit=aa:bb org.riftal.feedback-worker="$(hexid 8)" org.riftal.backup-image="sha256:$ID_B"
  mkimage "$d" "$B" "$ID_B" \
    org.riftal.infra-commit="$INFRA" org.riftal.game-commit="$GAME" org.riftal.grants-sha256="$GRANTS" \
    org.riftal.migrations-sha256="$(hexid 6)" org.riftal.ops-sha256="$(hexid 7)"
}
# $1 daemon, $2 ref, $3 label. Removes the label.
droplabel() { rm -f "$1/images/${2//[\/:@]/_}/labels/$3"; }
# $1 daemon, $2 ref, $3 label, $4 value.
setlabel() { printf '%s\n' "$4" >"$1/images/${2//[\/:@]/_}/labels/$3"; }

OVERLAY='[[Backing Filesystem extfs] [Supports d_type true]]'
CONTAINERD='[[driver-type io.containerd.snapshotter.v1]]'

# $1 name, $2 the text the output must hold, then a command. Passes when the
# command fails and prints the text.
refused() {
  local name="$1" text="$2" out
  shift 2
  if out="$("$@" 2>&1)"; then
    fail "$name: succeeded, expected a refusal"
  elif [[ "$out" != *"$text"* ]]; then
    fail "$name: refused without \"$text\": $out"
  else
    pass "$name"
  fi
}
# $1 name, then a command. Passes when it succeeds.
accepted() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)"; then pass "$name"; else fail "$name: $out"; fi
}
# $1 name, $2 expected, $3 actual.
equal() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected \"$2\", got \"$3\""; fi
}

# $1 the daemon, then the script's arguments.
on() {
  local d="$1"
  shift
  FAKE_DAEMON="$d" bash "$SCRIPT" "$@"
}

# $1 the daemon holding the images, $2 an empty directory, $3 the R id, $4 the
# B id. Writes an archive and a record as save would, without save's checks.
craft() {
  local sha
  mkdir -p "$2"
  FAKE_DAEMON="$1" "${RUNTIME[@]}" save -o "$2/images-$tag.tar" "$R" "$B"
  sha="$(sha256sum "$2/images-$tag.tar" | cut -d' ' -f1)"
  printf 'R_REF=%s\nB_REF=%s\nSAVE_STORE=graphdriver-overlay2\n' "$R" "$B" >"$2/meta"
  printf 'R_ID=%s\nB_ID=%s\nARCHIVE_SHA256=%s\n' "$3" "$4" "$sha" >"$2/record"
}
fresh() {
  local d
  d="$(mktemp -d -p "$work")"
  mkdaemon "$d" overlay2 "$OVERLAY"
  printf '%s' "$d"
}

printf '== save\n'
A="$work/build"
mkdaemon "$A" overlay2 "$OVERLAY"
mkpair "$A"
rel="$work/release"
accepted "save writes the release dir" on "$A" save "$rel" "$R" "$B"
equal "the dir holds the archive, the record and the meta file" "images-$tag.tar meta record" "$(ls "$rel" | tr '\n' ' ' | sed 's/ $//')"
equal "the record has three lines" 3 "$(wc -l <"$rel/record" | tr -d ' ')"
equal "every record line is a key and 64 hex digits" 3 "$(grep -cE '^(R_ID|B_ID|ARCHIVE_SHA256)=[0-9a-f]{64}$' "$rel/record")"
equal "R_ID is R's id" "R_ID=$ID_R" "$(grep '^R_ID=' "$rel/record")"
equal "B_ID is B's id" "B_ID=$ID_B" "$(grep '^B_ID=' "$rel/record")"
equal "ARCHIVE_SHA256 is the archive's" "ARCHIVE_SHA256=$(sha256sum "$rel/images-$tag.tar" | cut -d' ' -f1)" "$(grep '^ARCHIVE_SHA256=' "$rel/record")"
equal "the meta file names the building daemon's store" "SAVE_STORE=graphdriver-overlay2" "$(grep '^SAVE_STORE=' "$rel/meta")"
equal "the archive holds R and B and no other image" "$(printf '%s\n%s' "${B//[\/:@]/_}" "${R//[\/:@]/_}" | sort | tr '\n' ' ')" \
  "$(tar -tf "$rel/images-$tag.tar" | grep -E '^[^/]+/$' | sed 's|/$||' | sort | tr '\n' ' ')"
refused "save into a directory that holds files" "not an empty directory" on "$A" save "$rel" "$R" "$B"

nothing_written() {
  if [ -e "$1" ]; then fail "$2: $1 exists"; else pass "$2"; fi
}
refused "save refuses R tagged latest" "latest" on "$A" save "$work/o1" "riftal_smoke_transfer/pocketmine-mp:latest" "$B"
nothing_written "$work/o1" "a latest ref writes nothing"
refused "save refuses B tagged latest" "latest" on "$A" save "$work/o2" "$R" "riftal_smoke_transfer/backup:latest"
refused "save refuses an untagged R" "not <name>:<tag>" on "$A" save "$work/o3" "riftal_smoke_transfer/pocketmine-mp" "$B"
refused "save refuses a digest ref" "not <name>:<tag>" on "$A" save "$work/o4" "riftal_smoke_transfer/pocketmine-mp@sha256:$ID_R" "$B"
refused "save refuses two different tags" "different tags" on "$A" save "$work/o5" "$R" "riftal_smoke_transfer/backup:other"
refused "save refuses an image the daemon lacks" "is not on this daemon" on "$A" save "$work/o6" "riftal_smoke_transfer/pocketmine-mp:$tag-x" "riftal_smoke_transfer/backup:$tag-x"
nothing_written "$work/o6" "a missing image writes nothing"

for label in "${SPEC_R_LABELS[@]}"; do
  c="$(fresh)"
  mkpair "$c"
  droplabel "$c" "$R" "$label"
  refused "save refuses R without $label" "R image $R has no $label" on "$c" save "$work/r-$label" "$R" "$B"
done
for label in "${SPEC_B_LABELS[@]}"; do
  c="$(fresh)"
  mkpair "$c"
  droplabel "$c" "$B" "$label"
  refused "save refuses B without $label" "B image $B has no $label" on "$c" save "$work/b-$label" "$R" "$B"
done
nothing_written "$work/r-org.riftal.levels" "a label fault writes nothing"

c="$(fresh)"
mkpair "$c"
setlabel "$c" "$R" org.riftal.backup-image "sha256:$(hexid c)"
refused "save refuses R naming another ops image" "org.riftal.backup-image" on "$c" save "$work/p1" "$R" "$B"
for label in "${SPEC_PAIR_LABELS[@]}"; do
  c="$(fresh)"
  mkpair "$c"
  setlabel "$c" "$B" "$label" "$(hexid d)"
  refused "save refuses a B whose $label differs" "$label is" on "$c" save "$work/p-$label" "$R" "$B"
done

printf '== load\n'
T="$(fresh)"
out="$(on "$T" load "$rel" 2>&1)" && pass "load into a daemon that held neither" || fail "load: $out"
equal "R is on the target under the recorded id" "sha256:$ID_R" "$(cat "$T/images/${R//[\/:@]/_}/id")"
equal "B is on the target under the recorded id" "sha256:$ID_B" "$(cat "$T/images/${B//[\/:@]/_}/id")"
for text in "image store graphdriver-overlay2" "pair check ok" "org.riftal.levels=pit=aa:bb" "org.riftal.ops-sha256=$(hexid 7)" "mysql not checked"; do
  [[ "$out" == *"$text"* ]] && pass "load prints: $text" || fail "load did not print \"$text\": $out"
done

# $1 a new directory name under work. Copies the release dir.
copy_rel() {
  mkdir -p "$work/$1"
  cp "$rel"/* "$work/$1/"
}
none_loaded() {
  if [ -z "$(ls -A "$1/images")" ]; then pass "$2"; else fail "$2: $(ls "$1/images" | tr '\n' ' ')"; fi
}

copy_rel tampered
printf 'x' >>"$work/tampered/images-$tag.tar"
T="$(fresh)"
refused "load refuses an archive that differs from the record" "not loaded" on "$T" load "$work/tampered"
none_loaded "$T" "a tampered archive is refused before docker load"

copy_rel norecord
rm "$work/norecord/record"
refused "load refuses a missing record" "record is missing" on "$(fresh)" load "$work/norecord"
copy_rel nometa
rm "$work/nometa/meta"
refused "load refuses a missing meta file" "meta is missing" on "$(fresh)" load "$work/nometa"

copy_rel extra
printf 'EXTRA=1\n' >>"$work/extra/record"
refused "load refuses a fourth record line" "not one of" on "$(fresh)" load "$work/extra"
copy_rel twice
printf 'R_ID=%s\n' "$ID_R" >>"$work/twice/record"
refused "load refuses a repeated key" "twice" on "$(fresh)" load "$work/twice"
copy_rel missing
sed -i '/^B_ID=/d' "$work/missing/record"
refused "load refuses a missing key" "has no B_ID" on "$(fresh)" load "$work/missing"
copy_rel short
sed -i 's/^R_ID=.*/R_ID=abc/' "$work/short/record"
refused "load refuses a short id" "not 64 hex" on "$(fresh)" load "$work/short"
copy_rel upper
sed -i "s/^R_ID=.*/R_ID=$(hexid A)/" "$work/upper/record"
refused "load refuses an upper-case id" "not 64 hex" on "$(fresh)" load "$work/upper"
copy_rel prefixed
sed -i "s/^R_ID=.*/R_ID=sha256:$ID_R/" "$work/prefixed/record"
accepted "load takes a sha256: prefix on an id" on "$(fresh)" load "$work/prefixed"

copy_rel twotars
cp "$work/twotars/images-$tag.tar" "$work/twotars/other.tar"
refused "load refuses two archives" "2 .tar files" on "$(fresh)" load "$work/twotars"
copy_rel notar
rm "$work/notar/images-$tag.tar"
refused "load refuses no archive" "0 .tar files" on "$(fresh)" load "$work/notar"

copy_rel latest
sed -i "s|^R_REF=.*|R_REF=riftal_smoke_transfer/pocketmine-mp:latest|" "$work/latest/meta"
refused "load refuses a latest ref in the meta file" "latest" on "$(fresh)" load "$work/latest"

C="$(fresh)"
mkdaemon "$C" overlayfs "$CONTAINERD"
refused "load refuses a daemon with another image store" "image store is containerd-overlayfs" on "$C" load "$rel"
none_loaded "$C" "a differing store is refused before docker load"
equal "the store names the driver and the backend" "containerd-overlayfs" "$(FAKE_DAEMON="$C" bash -c '. "'"$SCRIPT"'"; image_store')"

copy_rel wrongr
sed -i "s/^R_ID=.*/R_ID=$(hexid e)/" "$work/wrongr/record"
refused "load refuses an R id that is not the recorded one" "record holds" on "$(fresh)" load "$work/wrongr"
copy_rel wrongb
sed -i "s/^B_ID=.*/B_ID=$(hexid e)/" "$work/wrongb/record"
refused "load refuses a B id that is not the recorded one" "record holds" on "$(fresh)" load "$work/wrongb"

c="$(fresh)"
mkpair "$c"
setlabel "$c" "$R" org.riftal.backup-image "sha256:$(hexid c)"
craft "$c" "$work/x-backup" "$ID_R" "$ID_B"
refused "load refuses a B whose id is not R's org.riftal.backup-image" "org.riftal.backup-image" on "$(fresh)" load "$work/x-backup"
for label in "${SPEC_PAIR_LABELS[@]}"; do
  c="$(fresh)"
  mkpair "$c"
  setlabel "$c" "$B" "$label" "$(hexid d)"
  craft "$c" "$work/x-$label" "$ID_R" "$ID_B"
  refused "load refuses a B whose $label differs from R's" "$label is" on "$(fresh)" load "$work/x-$label"
done
for label in org.riftal.levels org.riftal.world-index-sha256 org.riftal.feedback-worker org.riftal.backup-image; do
  c="$(fresh)"
  mkpair "$c"
  droplabel "$c" "$R" "$label"
  craft "$c" "$work/xr-$label" "$ID_R" "$ID_B"
  refused "load refuses R without $label" "has no $label" on "$(fresh)" load "$work/xr-$label"
done
c="$(fresh)"
mkpair "$c"
droplabel "$c" "$B" org.riftal.ops-sha256
craft "$c" "$work/xb" "$ID_R" "$ID_B"
refused "load refuses B without org.riftal.ops-sha256" "has no org.riftal.ops-sha256" on "$(fresh)" load "$work/xb"

printf '== MySQL digest\n'
T="$(fresh)"
mkimage "$T" "$MYSQL" "$(hexid 8)"
printf 'mysql@sha256:%s\n' "$MYSQL_DIGEST" >"$T/images/${MYSQL//[\/:@]/_}/repodigests"
out="$(MYSQL_IMAGE="$MYSQL" on "$T" load "$rel" 2>&1)" && pass "load checks the pinned MySQL digest" || fail "mysql: $out"
[[ "$out" == *"mysql sha256:$MYSQL_DIGEST"* ]] && pass "load prints the MySQL digest it matched" || fail "mysql digest not printed: $out"
refused "load refuses a MySQL that is not on the daemon" "is not on this daemon" env MYSQL_IMAGE="$MYSQL" FAKE_DAEMON="$(fresh)" bash "$SCRIPT" load "$rel"
printf 'mysql@sha256:%s\n' "$(hexid 9)" >"$T/images/${MYSQL//[\/:@]/_}/repodigests"
refused "load refuses a MySQL whose RepoDigests lack the digest" "do not carry" env MYSQL_IMAGE="$MYSQL" FAKE_DAEMON="$T" bash "$SCRIPT" load "$rel"
refused "load refuses a MySQL named by tag" "not <name>@sha256" env MYSQL_IMAGE="mysql:8" FAKE_DAEMON="$T" bash "$SCRIPT" load "$rel"

printf '== usage\n'
refused "no mode is refused" "usage" bash "$SCRIPT"
refused "an unknown mode is refused" "usage" bash "$SCRIPT" push

printf '\n%s passed, %s failed\n' "$PASSES" "$FAILURES"
if [ "$FAILURES" -ne 0 ]; then exit 1; fi
if [ "$PASSES" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '::error::%s assertions ran and %s were expected; a case did not run\n' "$PASSES" "$EXPECTED_ASSERTIONS"
  exit 1
fi
