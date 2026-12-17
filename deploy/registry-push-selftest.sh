#!/usr/bin/env bash
# Self-test for registry-push.sh (riftal-infra#1845). A fake docker keeps the
# images as files and records an event for each login, import and push, and a
# fake curl answers the visibility read from a sequence of answers per package,
# so each case shows what was sent and what a package that reads anything but
# private leaves behind. No daemon and no network are involved.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${REGISTRY_PUSH:-$DIR/registry-push.sh}"
FAILURES=0
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir "$W/bin"

TAG=2026-01-05-corea1a1a1a-gamed4d4d4d-infrae5e5e5e
RREF="riftal/pocketmine-mp:$TAG"
BREF="riftal/backup:$TAG"
RID="sha256:$(printf '%064d' 0 | tr 0 c)"
BID="sha256:$(printf '%064d' 0 | tr 0 d)"
RDIG="sha256:$(printf '%064d' 0 | tr 0 a)"
BDIG="sha256:$(printf '%064d' 0 | tr 0 b)"
RREMOTE="ghcr.io/riftal-games/riftal-release"
BREMOTE="ghcr.io/riftal-games/riftal-ops"
TOKEN=fake-registry-value-for-the-selftest-0123

cat >"$W/bin/docker" <<'EOF'
#!/usr/bin/env bash
D="${FAKE:?}"
echo "$*" >>"$D/calls"
ev() { echo "$1" >>"$D/events"; }
ctl() { [ -e "$D/ctl/$1" ]; }
safe() { echo "${1//[\/:@]/_}"; }
case "$1" in
  image)
    case "$2" in
      inspect) [ -f "$D/ids/$(safe "$5")" ] && cat "$D/ids/$(safe "$5")" || exit 1 ;;
      rm) ev "rm:$3" ;;
    esac ;;
  login)
    ctl login-fail && exit 1
    cat >"$D/login-stdin"
    echo "$DOCKER_CONFIG" >"$D/docker-config"
    [ -d "$DOCKER_CONFIG" ] && echo present >"$D/docker-config-state"
    ev login ;;
  tag) ;;
  import) cat >/dev/null; ev "import:$3" ;;
  push)
    ref="$2"
    case "$ref" in
      *riftal-release:probe | *riftal-ops:probe) hex=9 ;;
      *riftal-release:*) hex=a ;;
      *) hex=b ;;
    esac
    ev "push:$ref"
    pkg="${ref%:*}"; pkg="${pkg##*/}"
    ctl "push-fail-$pkg" && { echo "denied: permission_denied" >&2; exit 1; }
    echo "The push refers to repository [${ref%:*}]"
    ctl "no-digest-$pkg" || echo "${ref##*:}: digest: sha256:$(printf '%064d' 0 | tr 0 "$hex") size: 528" ;;
esac
EOF

cat >"$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
D="${FAKE:?}"
out="" url=""
cat >"$D/curl-config"
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -H | -K | -w) shift ;;
  esac
  url="$1"
  shift
done
echo "$url" >>"$D/urls"
pkg="${url##*/}"
[ ! -e "$D/ctl/curl-fail" ] || exit 7
seq="$D/vis/$pkg"
line="$(head -n 1 "$seq")"
[ "$(wc -l <"$seq")" -le 1 ] || sed -i 1d "$seq"
code="${line%% *}"
if [ "$code" = 200 ]; then printf '{\n  "name": "x",\n  "visibility": "%s",\n  "owner": {}\n}' "${line#* }" >"$out"; else printf '{"message":"x"}' >"$out"; fi
printf '%s' "$code"
EOF
chmod +x "$W/bin/docker" "$W/bin/curl"

N=0
# A fresh fake: both images on the daemon under their ids, both packages
# answering private every time.
fresh() {
  N=$((N + 1))
  FAKE="$W/w$N"
  mkdir -p "$FAKE/ctl" "$FAKE/ids" "$FAKE/vis"
  : >"$FAKE/events"
  : >"$FAKE/calls"
  export FAKE
  echo "$RID" >"$FAKE/ids/$(echo "${RREF//[\/:@]/_}")"
  echo "$BID" >"$FAKE/ids/$(echo "${BREF//[\/:@]/_}")"
  echo "200 private" >"$FAKE/vis/riftal-release"
  echo "200 private" >"$FAKE/vis/riftal-ops"
  printf 'N_R=%s\nN_B=%s\nP_R=x\nP_B=x\n' "$RREF" "$BREF" >"$FAKE/refs"
}
# $1 a package, then the answers its reads get, one per read, the last repeated.
answers() {
  local p="$1"
  shift
  printf '%s\n' "$@" >"$FAKE/vis/$p"
}
run() {
  PATH="$W/bin:$PATH" GITHUB_TOKEN="$TOKEN" GITHUB_ACTOR=ci-bot GITHUB_API_URL=https://api.example.test \
    GITHUB_STEP_SUMMARY="$FAKE/summary" bash "$SCRIPT" "$@" >"$FAKE/out" 2>&1
  RC=$?
  cat "$FAKE/out" >>"$W/all-output"
}
events() { tr '\n' ' ' <"$FAKE/events" | sed 's/ $//'; }
check() {
  local name="$1"
  shift
  if "$@"; then
    printf 'PASS %s\n' "$name"
  else
    printf 'FAIL %s\n' "$name"
    sed 's/^/  | /' "$FAKE/out"
    printf '  | events: %s\n' "$(events)"
    FAILURES=$((FAILURES + 1))
  fi
}
# $1 a name, $2 the exit status, $3 a pattern the output holds, $4 the events.
outcome() { check "$1" bash -c '[ "$1" = "$2" ] && grep -qzE "$3" "$4" && [ "$5" = "$6" ]' _ "$RC" "$2" "$3" "$FAKE/out" "$(events)" "$4"; }
push() { run push "$RREF" "$RID" "$BREF" "$BID"; }

RPUSH="push:$RREMOTE:$TAG"
BPUSH="push:$BREMOTE:$TAG"

fresh
run refs "$FAKE/refs"
check "refs: names both images and the ids this daemon holds for them" bash -c \
  '[ "$(cat "$1")" = "$(printf "RELEASE_REF=%s\nRELEASE_ID=%s\nOPS_REF=%s\nOPS_ID=%s" "$2" "$3" "$4" "$5")" ]' _ "$FAKE/out" "$RREF" "$RID" "$BREF" "$BID"
fresh
rm "$FAKE/ids/"*riftal_backup*
run refs "$FAKE/refs"
outcome "refs: an image that is not on the daemon is refused" 1 "is not on this daemon" ""

fresh
push
outcome "push: two private packages get the release and the ops image, in that order" 0 "REGISTRY RECORD $TAG" "login $RPUSH $BPUSH"
check "push: the record carries both digests and the host's fetch line" bash -c \
  'grep -q "^RELEASE_DIGEST=$2$" "$1" && grep -q "^OPS_DIGEST=$3$" "$1" && grep -q "^RELEASE_REF=$4@$2$" "$1" && grep -q "^OPS_REF=$5@$3$" "$1" && grep -q "riftal-deploy.sh fetch $6 $2 $3$" "$1"' \
  _ "$FAKE/out" "$RDIG" "$BDIG" "$RREMOTE" "$BREMOTE" "$TAG"
check "push: the record is in the step summary too" grep -q "^OPS_DIGEST=$BDIG$" "$FAKE/summary"
check "push: the visibility of each package is read before and after its push" bash -c \
  '[ "$(grep -c "/riftal-release$" "$1")" = 2 ] && [ "$(grep -c "/riftal-ops$" "$1")" = 2 ] && grep -q "^https://api.example.test/orgs/riftal-games/packages/container/" "$1"' _ "$FAKE/urls"
check "push: the token reaches docker and curl on stdin and is on no command line or in the log" bash -c \
  '[ "$(cat "$1/login-stdin")" = "$2" ] && grep -q "Bearer $2" "$1/curl-config" && ! grep -qF "$2" "$1/calls" "$1/urls" "$1/out" "$1/summary"' _ "$FAKE" "$TOKEN"
check "push: the login lives in a throwaway Docker config that is gone afterwards" bash -c \
  '[ "$(cat "$1/docker-config-state")" = present ] && [ ! -e "$(cat "$1/docker-config")" ] && [ "$(cat "$1/docker-config")" != "$HOME/.docker" ]' _ "$FAKE"
check "push: nothing is deleted from the registry and nothing is uploaded elsewhere" bash -c '! grep -E "^(rm|image rm|volume|system) |upload" "$1/calls"' _ "$FAKE"

fresh
answers riftal-release "404 x" "200 private"
answers riftal-ops "404 x" "200 private"
push
outcome "push: a package that does not exist yet is created by a probe image that reads private first" 0 "REGISTRY RECORD" \
  "login import:$RREMOTE:probe push:$RREMOTE:probe rm:$RREMOTE:probe import:$BREMOTE:probe push:$BREMOTE:probe rm:$BREMOTE:probe $RPUSH $BPUSH"

fresh
answers riftal-release "404 x" "200 public"
push
outcome "push: a probe that makes the package public stops before the release image" 1 "riftal-release reads public, not private" "login import:$RREMOTE:probe push:$RREMOTE:probe rm:$RREMOTE:probe"

fresh
answers riftal-release "200 public"
push
outcome "push: a package that reads public before the push is never pushed to" 1 "reads public, not private; nothing is pushed" "login"
check "push: that run printed no record" bash -c '! grep -q "REGISTRY RECORD" "$1"' _ "$FAKE/out"

fresh
answers riftal-ops "200 internal"
push
outcome "push: a package that reads internal is refused" 1 "riftal-ops reads internal" "login"

fresh
answers riftal-ops "200 private" "200 public"
push
outcome "push: a package that reads public after its push fails the run and prints no record" 1 "riftal-ops holds an ops image that is not private" "login $RPUSH $BPUSH"
check "push: the failure tells the reader not to pull it" grep -q "do not pull it" "$FAKE/out"
check "push: no record is printed after an exposed package" bash -c '! grep -q "REGISTRY RECORD" "$1" && [ ! -s "$2" ]' _ "$FAKE/out" "$FAKE/summary"

fresh
answers riftal-release "500 x"
push
outcome "push: a visibility read the API refuses reads as unreadable and nothing is pushed" 1 "reads unreadable, not private" "login"

fresh
touch "$FAKE/ctl/curl-fail"
push
outcome "push: a visibility call that fails outright is refused" 1 "reads unreadable, not private" "login"

fresh
touch "$FAKE/ctl/push-fail-riftal-release"
push
outcome "push: a push the registry refuses fails the run, and the ops image is not sent" 1 "denied.*docker push of .* failed" "login $RPUSH"

fresh
touch "$FAKE/ctl/no-digest-riftal-ops"
push
outcome "push: a push that prints no digest fails the run" 1 "printed no digest" "login $RPUSH $BPUSH"

fresh
touch "$FAKE/ctl/login-fail"
push
outcome "push: a failed login stops before any push" 1 "docker login to ghcr.io failed" ""

fresh
echo "sha256:$(printf '%064d' 0 | tr 0 e)" >"$FAKE/ids/$(echo "${RREF//[\/:@]/_}")"
push
outcome "push: an image that is not the one the build job named is not sent, before any login" 1 "is sha256:e+ here, not the $RID" ""

fresh
rm "$FAKE/ids/"*riftal_pocketmine*
push
outcome "push: a runner that does not hold the image says so" 1 "did not land on the runner that built it" ""

fresh
PATH="$W/bin:$PATH" GITHUB_ACTOR=ci-bot bash "$SCRIPT" push "$RREF" "$RID" "$BREF" "$BID" >"$FAKE/out" 2>&1
RC=$?
outcome "push: no token, no push" 1 "GITHUB_TOKEN and GITHUB_ACTOR are not set" ""

fresh
run push "riftal/pocketmine-mp:latest" "$RID" "riftal/backup:latest" "$BID"
outcome "push: the tag latest is refused" 1 "no plain release tag" ""
fresh
run push "$RREF" "$RID" "riftal/backup:other" "$BID"
outcome "push: two different tags are refused" 1 "carry different tags" ""
fresh
run push "$RREF" "$RID" "$BREF" "notanid"
outcome "push: an id that is not sha256:<64 hex> is refused" 1 "not sha256:<64 hex>" ""

fresh
check "the host's fetch pulls the packages this script pushes to" bash -c \
  '[ "$(sed -n "s/^REGISTRY_RELEASE=//p" "$1")" = "$(sed -n "s/^HOST=//p" "$2")/$(sed -n "s/^ORG=//p" "$2")/$(sed -n "s/^RELEASE_PACKAGE=//p" "$2")" ] && [ "$(sed -n "s/^REGISTRY_OPS=//p" "$1")" = "$(sed -n "s/^HOST=//p" "$2")/$(sed -n "s/^ORG=//p" "$2")/$(sed -n "s/^OPS_PACKAGE=//p" "$2")" ]' _ "$DIR/riftal-deploy.sh" "$SCRIPT"
check "no output line of any case holds the token" bash -c '! grep -qF "$2" "$1"' _ "$W/all-output" "$TOKEN"

if [ "$FAILURES" -ne 0 ]; then
  printf '%d check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all registry-push checks passed\n'
