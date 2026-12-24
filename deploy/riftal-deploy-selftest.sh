#!/usr/bin/env bash
# Self-test for riftal-deploy.sh (riftal-infra#1826). A fake docker keeps one
# instance as files and records an event for each step that changes it, so each
# case shows the order of the steps and what a refusal or a failure leaves
# behind. The waits are no-ops. RIFTAL_DEPLOY names another copy of the script.
# Commands for eval and bash -c are single-quoted on purpose.
# shellcheck disable=SC2016
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${RIFTAL_DEPLOY:-$DIR/riftal-deploy.sh}"
OLD=2026-01-02-corea1a1a1a-gameb2b2b2b-infrac3c3c3c
NEW=2026-01-03-corea1a1a1a-gamed4d4d4d-infrae5e5e5e
FAILURES=0
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir "$W/bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$W/bin/sleep"

cat >"$W/bin/docker" <<'EOF'
#!/usr/bin/env bash
D="${FAKE:?}"; C="$D/ctl"; I="$D/inst"
echo "$*" >>"$D/calls"
ev() { echo "$1" >>"$D/events"; }
ctl() { [ -e "$C/$1" ]; }
val() { cat "$C/$1" 2>/dev/null; }
tag() { cat "$I/tag"; }
pop() {
  [ -s "$C/$1" ] || return 1
  head -n 1 "$C/$1"
  [ "$(wc -l <"$C/$1")" -le 1 ] || sed -i 1d "$C/$1"
}
case "$1" in
  ps)
    case "$*" in
      *oneoff*) val oneoff || true ;;
      *) echo cid-inst ;;
    esac ;;
  inspect)
    case "$3" in
      '{{.Config.Image}}') echo "riftal/pocketmine-mp:$(tag)" ;;
      *working_dir*) cat "$I/wd" ;;
      '{{.State.Running}}') cat "$I/running" ;;
      '{{.State.Health.Status}}') pop "health-seq-$(tag)" || val "health-$(tag)" || echo healthy ;;
      '{{.RestartCount}}') val "restarts-$(tag)" || echo 0 ;;
      '{{json .NetworkSettings.Ports}}') val "ports-$(tag)" || echo '{"19132/udp":[{"HostIp":"198.51.100.7","HostPort":"19132"}]}' ;;
    esac ;;
  pull)
    ctl pull-fail && { echo "Error response from daemon: unauthorized at 192.0.2.9" >&2; exit 1; }
    h="${2##*:}"
    [ -d "$D/reg/$h" ] || { echo "not found" >&2; exit 1; }
    mkdir -p "$D/tags/$h"
    cp -R "$D/reg/$h/." "$D/tags/$h/" ;;
  tag) cat "$D/tags/${2##*:}/id" >"$D/local/${3//[\/:]/_}" ;;
  image)
    shift 2
    if [ "$1" = --format ] && [ "$2" = '{{.Id}}' ]; then
      [ ! -e "$D/local/${3//[\/:]/_}" ] || { cat "$D/local/${3//[\/:]/_}"; exit 0; }
      [ "${3#ghcr.io/}" != "$3" ] && [ -d "$D/tags/${3##*:}" ] || exit 1
      cat "$D/tags/${3##*:}/id"
      exit 0
    fi
    if [ "$1" = --format ] && [[ "$2" == *RepoDigests* ]]; then
      [ -d "$D/tags/${3##*:}" ] || exit 1
      if ctl wrong-digest; then echo "${3%@*}@sha256:$(printf 'f%.0s' {1..64})"; else echo "$3"; fi
      exit 0
    fi
    if [ "$1" = --format ]; then key="${2#*\"}"; key="${key%\"*}"; img="$3"; else key=""; img="$1"; fi
    [ -d "$D/tags/${img##*:}" ] || exit 1
    [ "${img%%:*}" != riftal/backup ] || ! ctl "no-ops-${img##*:}" || exit 1
    [ -z "$key" ] || cat "$D/tags/${img##*:}/$key" 2>/dev/null || true ;;
  logs) : >>"$C/extra-$(tag)"; cat "$I/log" "$C/extra-$(tag)" ;;
  exec)
    n="$(pop ping-seq || val ping)"
    [ -n "$n" ] || exit 1
    echo "MCPE;Riftal;800;1.26;$n;100;1;x" ;;
  attach)
    read -r line
    case "$line" in
      stop) ev console-stop ;;
      say*) ev say ;;
    esac ;;
  wait) ctl "deaf-$(tag)" && { echo 124; exit 0; }; cat "$I/exit" ;;
  run)
    case "$*" in
      *RiftalItems.phar*)
        t="$(grep -o 'riftal/pocketmine-mp:[^ ]*' <<<"$*" | head -n 1)"
        [ -s "$D/tags/${t##*:}/items.yml" ] || exit 1
        sha256sum <"$D/tags/${t##*:}/items.yml" | cut -d' ' -f1 | tr -d '\n' ;;
      *@name*)
        t="$(grep -o 'riftal/pocketmine-mp:[^ ]*' <<<"$*" | head -n 1)"
        case "$*" in *" /opt/riftal/plugins") cat "$D/tags/${t##*:}/plugins" ;; *) exit 1 ;; esac ;;
      *grants.sql*) echo grants ;;
      *loads-check*) cat >/dev/null; ctl loads-fail && { echo "LOADS FAIL: x"; exit 1; }; echo "LOADS PASS: ok" ;;
      *"bash -s"*) cat >/dev/null; ev custody; ctl custody-alert && { echo "CUSTODY ALERT: x"; exit 1; }; echo "CUSTODY OK: 3" ;;
      *"ls -1"*) s="${*: -1}"; bash -c "${s//\/backups/$D/sets}" ;;
      *manifest.txt*) ctl manifest-bad && echo "capture_mode.riftal-world: running" || printf 'capture_mode.riftal-world: stopped\ncapture_fence: 7\n' ;;
    esac ;;
  compose)
    shift
    while [ $# -gt 0 ]; do case "$1" in -p | --env-file | -f) shift 2 ;; *) break ;; esac; done
    verb="$1"; shift
    t="$(sed -n 's|^    image: riftal/pocketmine-mp:||p' "$PWD/deploy/production/compose.yaml" | head -n 1)"
    case "$verb" in
      config) ! ctl config-bad ;;
      ps) case "$*" in *instance*) echo cid-inst ;; *mysql*) echo cid-mysql ;; *feedback*) echo cid-fb ;; esac ;;
      stop)
        case "$*" in
          *feedback*) ev stop-worker ;;
          *backup*) ev stop-backup ;;
          *"-t 300 instance"*)
            echo false >"$I/running"
            if ctl "deaf-$(tag)"; then
              echo 137 >"$I/exit"
            else
              ev game-stop
              if ctl unclean; then echo 1 >"$I/exit"; else echo 0 >"$I/exit"; echo "Stopping other threads" >>"$I/log"; fi
            fi ;;
          *instance*) ev stop-parked; echo false >"$I/running" ;;
        esac ;;
      up)
        case "$*" in
          *--no-deps*) ev worker-up ;;
          *)
            ev "up:$t"
            echo "$t" >"$I/tag"; echo "$PWD/deploy/production" >"$I/wd"; echo true >"$I/running"
            { ctl "nodone-$t" || echo '[1] [Server thread/INFO]: Done (2s)!'
              ctl "nogate-$t" || echo '[1] [Server thread/INFO]: [RiftalCustody] Dev gate closed: operator item creation is off.'
              ! ctl "log-$t" || val "log-$t"
              ! ctl "refusal-$t" || echo 'start-release.sh: refused'; } >"$I/log" ;;
        esac ;;
      run)
        case "$*" in
          *migrate*)
            ev migrate
            ctl migrate-fail && { echo "migration 0061 failed at 192.0.2.3"; exit 1; }
            echo "binlog-check: PASS"
            ctl migrate-applies && echo "applied 1 pending migration(s)" || echo "nothing pending, 61 migration(s) already applied" ;;
          *backup*)
            ev set
            ctl set-fail && { echo "backup: failed"; exit 1; }
            echo "backup 20261216T010203123456789Z: complete at /backups/20261216T010203123456789Z" ;;
        esac ;;
      logs)
        case "$*" in
          *backup*) echo "dumping database x"; ctl backup-busy || echo "backup: complete at /backups/x" ;;
          *feedback*) ctl worker-bad || printf 'started\nkey read\nwebhook read\n' ;;
          *) cat "$I/log" "$C/extra-$(tag)" 2>/dev/null || true ;;
        esac ;;
    esac ;;
esac
EOF
chmod +x "$W/bin/sleep" "$W/bin/docker"

# $1 a dir, $2 a tag.
mk_tree() {
  mkdir -p "$1/deploy/production" "$1/instances/alpha"
  cat >"$1/deploy/production/compose.yaml" <<EOT
services:
  mysql:
    image: mysql@sha256:$(printf '1%.0s' {1..64})
  instance:
    image: riftal/pocketmine-mp:$2
    environment:
      A: \${RIFTAL_A:?set}
EOT
  printf 'services:\n  feedback:\n    image: riftal/pocketmine-mp:%s\n' "$2" >"$1/deploy/production/feedback.compose.yaml"
  echo "riftal/pocketmine-mp:$2" >"$1/instances/alpha/image"
  echo INSTANCE_ID=alpha >"$1/instances/alpha/instance.env"
  printf '#!/usr/bin/env bash\necho grants >>"$FAKE/events"\n[ ! -e "$FAKE/ctl/grants-fail" ] || exit 1\n' >"$1/deploy/grants-revoke-check.sh"
}

# What the scan prints for a release image: every plugin a release holds, by file
# and declared name.
ROSTER="$(. "$DIR/release-image.sh" && for f in "${REQUIRED_PHARS[@]}" "${SHIPPED_PLUGINS[@]}" "$CAPTURE_SCRIPT"; do
  n="${f%.*}"
  printf '%s\t%s\n' "$f" "${n/#contracts/RiftalContracts}"
done)"
N=0
ALL="$W/all-output"
# A fresh fake: the old tag runs healthy with nobody on, the new tag is loaded
# and differs from it in the plugin build alone.
world() {
  local t
  N=$((N + 1))
  FAKE="$W/w$N"
  mkdir -p "$FAKE/ctl" "$FAKE/inst" "$FAKE/state" "$FAKE/tags/$OLD" "$FAKE/tags/$NEW" "$FAKE/local" \
    "$FAKE/sets/20261215T192925440220446Z" "$FAKE/sets/20261216T000000000000000Z.partial"
  export FAKE
  : >"$FAKE/events"
  echo "$OLD" >"$FAKE/inst/tag"
  echo "$FAKE/old/deploy/production" >"$FAKE/inst/wd"
  echo true >"$FAKE/inst/running"
  echo '[1] [Server thread/INFO]: Done (2s)!' >"$FAKE/inst/log"
  echo 0 >"$FAKE/ctl/ping"
  for t in "$OLD" "$NEW"; do
    echo core1 >"$FAKE/tags/$t/org.riftal.core-image"
    echo "pit=abc:$(cksum <<<"$t" | cut -d' ' -f1)" >"$FAKE/tags/$t/org.riftal.levels"
    echo g1 >"$FAKE/tags/$t/org.riftal.grants-sha256"
    echo m1 >"$FAKE/tags/$t/org.riftal.migrations-sha256"
    echo "registry_version: 3" >"$FAKE/tags/$t/items.yml"
    printf '%s\n' "$ROSTER" >"$FAKE/tags/$t/plugins"
    echo "RiftalItems.phar=p$(cksum <<<"phar$t" | cut -d' ' -f1)" >"$FAKE/tags/$t/org.riftal.phars"
    echo "c$(cksum <<<"game$t" | cut -d' ' -f1)" >"$FAKE/tags/$t/org.riftal.game-commit"
    echo "c$(cksum <<<"infra$t" | cut -d' ' -f1)" >"$FAKE/tags/$t/org.riftal.infra-commit"
  done
  mk_tree "$FAKE/old" "$OLD"
  mk_tree "$FAKE/release-$NEW" "$NEW"
  printf 'INSTANCE_BIND=198.51.100.7\nRIFTAL_DB_PASSWORD_ACCOUNTS=hunter2secret\n' >"$FAKE/secrets.env"
  export RIFTAL_DEPLOY_STATE="$FAKE/state" RIFTAL_DEPLOY_SECRETS="$FAKE/secrets.env" RIFTAL_DEPLOY_RELEASES="$FAKE"
  export RIFTAL_DEPLOY_IDLE_SECONDS=10 RIFTAL_DEPLOY_GIVE_UP_SECONDS=20 RIFTAL_DEPLOY_WATCH_SECONDS=10
  export RIFTAL_DEPLOY_BACKUP_WAIT_SECONDS=10 RIFTAL_DEPLOY_HEALTH_SECONDS=10 RIFTAL_DEPLOY_NOW_GRACE_SECONDS=0
}

deploy() {
  PATH="$W/bin:$PATH" bash "$SCRIPT" "$@" >"$FAKE/out" 2>&1
  RC=$?
  cat "$FAKE/out" >>"$ALL"
}
events() { tr '\n' ' ' <"$FAKE/events" | sed 's/ $//'; }
# $1 a name, then the condition.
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
has() { grep -qzE "$1" "$FAKE/out"; }
# $1 a name, $2 the exit status, $3 a pattern the output holds, $4 the events.
outcome() { check "$1" bash -c '[ "$1" = "$2" ] && grep -qzE "$3" "$4" && [ "$5" = "$6" ]' _ "$RC" "$2" "$3" "$FAKE/out" "$(events)" "$4"; }
# $1 a command that changes the fake, $2 the command line. The words of $2 split.
# shellcheck disable=SC2086
case_() { world; eval "$1"; deploy $2; }

GO="custody stop-worker game-stop stop-backup set grants migrate up:$NEW worker-up"
UP="custody stop-worker game-stop stop-backup set grants migrate up:$NEW"
BACK_OLD="stop-worker stop-parked stop-backup up:$OLD"
T="tags/$NEW"
NT='$FAKE/release-$NEW/deploy/production/compose.yaml'
case_ : "plan $NEW"
outcome "plan: a green release is classed and changes nothing" 0 "class GREEN" ""
check "plan: GREEN although every phar digest, level hash and commit differs" bash -c \
  'for l in org.riftal.phars org.riftal.levels org.riftal.game-commit org.riftal.infra-commit; do ! cmp -s "$1/tags/$2/$l" "$1/tags/$3/$l" || exit 1; done' _ "$FAKE" "$OLD" "$NEW"
case_ : status
check "status: the current and previous tag, health, players and the last set" has "current $OLD, previous none.*healthy.*players on 0.*last saved set 20261215T192925440220446Z"
case_ : "go $NEW"
outcome "go: a green release runs every step in order" 0 "DONE $NEW, previous $OLD, set 20261216T010203123456789Z" "$GO"
check "go: records the previous tag, releases the lock, runs the new tag" bash -c \
  '[ "$(cut -d" " -f1 "$1/state/previous")" = "$2" ] && [ ! -e "$1/state/lock" ] && [ "$(cat "$1/inst/tag")" = "$3" ]' _ "$FAKE" "$OLD" "$NEW"
case_ 'mkdir "$FAKE/state/lock"' "go $NEW"
outcome "go: refuses while another run holds the lock, and leaves it" 1 "another run holds the lock" ""
check "go: the other run's lock is still there" test -d "$FAKE/state/lock"
# $1 a name, $2 a class, $3 a pattern, $4 a command that changes the fake.
refused() { case_ "$4" "go $NEW"; outcome "go refuses $2: $1" 1 "class $2.*$3" ""; }
refused "the core differs" RED "core image differs" "echo core2 >\"\$FAKE/$T/org.riftal.core-image\""
refused "the levels differ" RED "levels differ" "echo pit=zzz:1 >\"\$FAKE/$T/org.riftal.levels\""
refused "the MySQL digest differs" RED "MySQL digest" "sed -i '/mysql@/s/1111/2222/' \"$NT\""
refused "a secret name is added" RED "secret names" "echo '      B: \${RIFTAL_B:?x}' >>\"$NT\""
refused "a compose line differs" RED "beyond the tag" "echo '    cpus: 9' >>\"$NT\""
refused "an instance definition differs" RED "beyond the tag" "echo X=1 >>\"\$FAKE/release-\$NEW/instances/alpha/instance.env\""
refused "the new compose does not resolve" RED "do not resolve" "touch \"\$FAKE/ctl/config-bad\""
refused "the release image is not on the host" RED "not on this host" "rm -r \"\${FAKE:?}/$T\""
refused "the ops image is not on the host" RED "not on this host" "touch \"\$FAKE/ctl/no-ops-\$NEW\""
refused "the tree holds no compose file" RED "no deploy/production" "rm -r \"\$FAKE/release-\$NEW/deploy\""
refused "the migrations differ" AMBER "migrations differ" "echo m2 >\"\$FAKE/$T/org.riftal.migrations-sha256\""
refused "the grants differ" AMBER "grants differ" "echo g2 >\"\$FAKE/$T/org.riftal.grants-sha256\""
refused "the item list differs" AMBER "item list differs" "echo 'registry_version: 4' >\"\$FAKE/$T/items.yml\""
refused "the new image holds no readable item list" RED "items.yml cannot be read" "rm \"\$FAKE/$T/items.yml\""
PLUGINS="\"\$FAKE/$T/plugins\""
refused "the image holds DesignBridge.phar" RED "new release image holds a dev plugin: DesignBridge\.phar" "printf 'DesignBridge.phar\tDesignBridge\n' >>$PLUGINS"
refused "the image holds RiftalDevBots.php" RED "holds a dev plugin: RiftalDevBots\.php" "printf 'RiftalDevBots.php\tRiftalDevBots\n' >>$PLUGINS"
refused "a release plugin's file declares a dev plugin's name" RED "RiftalMines\.phar, which declares the name DesignBridge" "sed -i 's/\tRiftalMines\$/\tDesignBridge/' $PLUGINS"
refused "the image's plugins cannot be read" RED "plugins in the new release image cannot all be read" "rm $PLUGINS"
refused "the running image holds an empty item list" RED "items.yml cannot be read" ": >\"\$FAKE/tags/\$OLD/items.yml\""

for c in "$OLD:running tag already" "latest:not a plain tag" "2026-01-01-nothing:no tree"; do
  case_ : "go ${c%%:*}"
  outcome "go refuses a tag: ${c#*:}" 1 "${c#*:}" ""
done
case_ 'echo 1 >"$FAKE/ctl/ping"' "go $NEW"
outcome "go gives up on a server that stays occupied, and releases the lock" 1 "not empty within" ""
check "go: no lock is left" test ! -e "$FAKE/state/lock"
case_ 'echo "[1] x logged in with entity id 3" >"$FAKE/ctl/extra-$OLD"' "go $NEW"
outcome "go: the log says someone is on while the status answer says nobody" 1 "not empty within" ""
case_ 'rm "$FAKE/ctl/ping"' "go $NEW"
outcome "go: a status answer that never comes counts as someone on" 1 "not empty within" ""
case_ 'awk "BEGIN { for (i = 0; i < 12000; i++) print \"filler line of server log \" i }" >>"$FAKE/inst/log"' "go $NEW"
outcome "go: a log far past Done still gets the console stop" 0 DONE "$GO"
case_ 'printf "[1] a logged in with entity id 3\n[2] a left the game\n" >"$FAKE/ctl/extra-$OLD"' "go $NEW"
outcome "go: a join and its leave are nobody" 0 DONE "$GO"
case_ 'printf "1\n0\n1\n0\n0\n" >"$FAKE/ctl/ping-seq"; export RIFTAL_DEPLOY_GIVE_UP_SECONDS=40' "go $NEW"
outcome "go: waits for two zero polls in a row" 0 DONE "$GO"
case_ 'printf "0\n1\n0\n1\n0\n1\n0\n1\n" >"$FAKE/ctl/ping-seq"; export RIFTAL_DEPLOY_GIVE_UP_SECONDS=40' "go $NEW"
outcome "go: a player in between starts the wait again" 1 "not empty within" ""
case_ 'echo 2 >"$FAKE/ctl/ping"' "go $NEW --now"
outcome "go --now: says one line, waits and goes with players on" 0 DONE "say $GO"
# $1 a name, $2 a ctl file, $3 a pattern, $4 the events.
ctlfail() { case_ "touch \"\$FAKE/ctl/$2\"" "go $NEW"; outcome "go: $1" 1 "$3" "$4"; }
ctlfail "a custody alert stops before anything is stopped" custody-alert "custody check did not pass" custody
ctlfail "a running backup copy stops before anything is stopped" backup-busy "backup copy is running, nothing stopped" custody
ctlfail "a game that does not stop cleanly brings the old tag back, no set" unclean "did not stop cleanly.*old tag is healthy" "custody stop-worker game-stop up:$OLD"
ctlfail "no set brings the old tag back, no migrate" set-fail "no complete set.*old tag is healthy" "custody stop-worker game-stop stop-backup set up:$OLD"
ctlfail "a manifest without the stopped mode and fence brings the old tag back" manifest-bad "no complete set" "custody stop-worker game-stop stop-backup set up:$OLD"
ctlfail "the grants check after the set brings the old tag back, no migrate" grants-fail "grants check refuses.*old tag is healthy" "custody stop-worker game-stop stop-backup set grants up:$OLD"
ctlfail "a failed migration changes nothing more, restores nothing, masks addresses" migrate-fail "x\.x\.x\.x.*migrate failed.*Nothing more is done.*unless a migration itself failed.*Do not use back" "custody stop-worker game-stop stop-backup set grants migrate"
check "go: a failed migration prints the start command on a line of its own, with no full stop after it" \
  bash -c 'grep -qE "^    cd [^ ]+ && .* up -d mysql backup instance feedback$" "$1"' _ "$FAKE/out"
ctlfail "a green release that applies migrations starts nothing" migrate-applies "green release applied migrations" "custody stop-worker game-stop stop-backup set grants migrate"
# $1 a name, $2 a command that breaks the new tag's start, $3 a pattern, $4 the events.
broken() { case_ "$2" "go $NEW"; outcome "go: $1" 1 "$3" "$4"; }
UNHEALTHY='echo unhealthy >"$FAKE/ctl/health-$NEW"'
broken "an unhealthy new tag nobody joined goes back once" "$UNHEALTHY" "nobody has joined.*Stopping other threads.*old tag is healthy" "$UP $BACK_OLD"
check "go: the old tag runs again and no previous is kept" bash -c '[ "$(cat "$1/inst/tag")" = "$2" ] && [ ! -e "$1/state/previous" ]' _ "$FAKE" "$OLD"
broken "a way back that fails is tried once" "$UNHEALTHY; echo unhealthy >\"\$FAKE/ctl/health-\$OLD\"" "nothing more is tried" "$UP $BACK_OLD"
broken "a parked new tag is stopped as a container, not by console" "$UNHEALTHY; touch \"\$FAKE/ctl/nodone-\$NEW\"" "old tag is healthy" "$UP stop-worker stop-parked stop-backup up:$OLD"
broken "after a join on the new tag nothing goes back by itself" "$UNHEALTHY; echo '[1] x logged in with entity id 4' >\"\$FAKE/ctl/extra-\$NEW\"" "a player has joined" "$UP"
broken "a new tag that logged Done and never hears stop comes back to the old tag" "$UNHEALTHY; touch \"\$FAKE/ctl/deaf-\$NEW\"" "old tag is healthy" "$UP $BACK_OLD"
broken "a game that fails during the watch goes back once" 'printf "healthy\nunhealthy\n" >"$FAKE/ctl/health-seq-$NEW"' "watch saw.*old tag is healthy" "$UP worker-up $BACK_OLD"
broken "boot check: LOADS fails" 'touch "$FAKE/ctl/loads-fail"' "does not pass LOADS.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: no closed dev gate line" 'touch "$FAKE/ctl/nogate-$NEW"' "dev gate line.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: a boot refusal line" 'touch "$FAKE/ctl/refusal-$NEW"' "logged a refusal.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: a dev plugin on the logged roster" 'printf "roster %064d  DesignBridge.phar\n" 0 >"$FAKE/ctl/log-$NEW"' "boot log names a dev plugin: DesignBridge\.phar.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: a dev plugin enabled in the log" 'echo "[1] [Server thread/INFO]: Enabling RiftalDevBots v0.1.0" >"$FAKE/ctl/log-$NEW"' "boot log names a dev plugin: RiftalDevBots.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: a restart" 'echo 1 >"$FAKE/ctl/restarts-$NEW"' "instance restarted.*old tag is healthy" "$UP $BACK_OLD"
broken "boot check: a publish off the bound address" 'echo "{\"19132/udp\":[{\"HostIp\":\"0.0.0.0\"}]}" >"$FAKE/ctl/ports-$NEW"' "bound address.*old tag is healthy" "$UP $BACK_OLD"
broken "a worker that does not start leaves the healthy game running" 'touch "$FAKE/ctl/worker-bad"' "worker did not start.*left running" "$UP worker-up"
case_ : "go $NEW"; : >"$FAKE/events"; deploy back
outcome "back: returns to the previous tag by a tag swap" 0 "back on $OLD, healthy" "$BACK_OLD"
check "back: the tag it left is now the previous one" bash -c '[ "$(cut -d" " -f1 "$1")" = "$2" ]' _ "$FAKE/state/previous" "$NEW"
case_ : back
outcome "back: refuses with no previous tag" 1 "no previous tag" ""
case_ : "go $NEW"; : >"$FAKE/events"; echo core2 >"$FAKE/tags/$OLD/org.riftal.core-image"; deploy back
outcome "back: refuses a release that is not green" 1 "not a green release" ""
# The registry: the two images sit in $FAKE/reg by hex digest and a pull copies
# one in. A tag the host holds is a file under $FAKE/local named for the reference
# with / and : as _.
FTAG=2026-01-04-corea1a1a1a-gamef6f6f6f-infra0a0a0a0
RREG=ghcr.io/riftal-games/riftal-release
OREG=ghcr.io/riftal-games/riftal-ops
RHEX="$(printf '%064d' 0 | tr 0 a)"
OHEX="$(printf '%064d' 0 | tr 0 b)"
RDIG="sha256:$RHEX"
ODIG="sha256:$OHEX"
RID="sha256:$(printf '%064d' 0 | tr 0 c)"
OID="sha256:$(printf '%064d' 0 | tr 0 d)"
# $1 a command that changes the fake once the registry holds both images.
registry() {
  local k
  world
  mkdir -p "$FAKE/reg/$RHEX" "$FAKE/reg/$OHEX"
  echo "$RID" >"$FAKE/reg/$RHEX/id"
  echo "$OID" >"$FAKE/reg/$OHEX/id"
  echo "$OID" >"$FAKE/reg/$RHEX/org.riftal.backup-image"
  for k in org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256; do
    echo "v-$k" | tee "$FAKE/reg/$RHEX/$k" >"$FAKE/reg/$OHEX/$k"
  done
  eval "$1"
}
# $1 a name, $2 a command, $3 a pattern, then the arguments of fetch.
refused_fetch() {
  local name="$1" change="$2" pattern="$3"
  shift 3
  registry "$change"
  deploy fetch "$@"
  outcome "fetch refuses $name" 1 "$pattern" ""
  check "fetch refuses $name, so no tag is written" bash -c '[ -z "$(ls "$1/local")" ] || [ -n "$2" ]' _ "$FAKE" "${KEEP_LOCAL:-}"
}
registry :
deploy fetch "$FTAG" "$RDIG" "$ODIG"
outcome "fetch: pulls both by digest and gives them their local names" 0 "fetched $FTAG: release $RDIG, ops $ODIG" ""
check "fetch: the pulls name the digests and the local tags hold the pulled ids" bash -c \
  'grep -qxF "pull $2@$4" "$1/calls" && grep -qxF "pull $3@$5" "$1/calls" && [ "$(cat "$1/local/riftal_pocketmine-mp_$6")" = "$7" ] && [ "$(cat "$1/local/riftal_backup_$6")" = "$8" ]' \
  _ "$FAKE" "$RREG" "$OREG" "$RDIG" "$ODIG" "$FTAG" "$RID" "$OID"
check "fetch: nothing that runs is asked for, stopped, started or recreated" bash -c '! grep -vE "^(pull|tag|image) " "$1/calls" && [ ! -s "$1/events" ] && [ "$(cat "$1/inst/tag")" = "$2" ] && [ "$(cat "$1/inst/running")" = true ]' _ "$FAKE" "$OLD"
check "fetch: leaves no lock" test ! -e "$FAKE/state/lock"
registry 'echo "$RID" >"$FAKE/local/riftal_pocketmine-mp_$FTAG"'
deploy fetch "$FTAG" "$RDIG" "$ODIG"
outcome "fetch: a local tag that already holds the same image is kept" 0 "fetched" ""
KEEP_LOCAL=1 refused_fetch "a local tag that holds another image, which is never moved" 'echo sha256:eee >"$FAKE/local/riftal_pocketmine-mp_$FTAG"' "never moved" "$FTAG" "$RDIG" "$ODIG"
check "fetch: the other image's tag is as it was and the ops tag was not written" bash -c '[ "$(cat "$1/local/riftal_pocketmine-mp_$2")" = sha256:eee ] && [ ! -e "$1/local/riftal_backup_$2" ]' _ "$FAKE" "$FTAG"
refused_fetch "a pull the registry denies" 'touch "$FAKE/ctl/pull-fail"' "cannot pull.*docker login.*nothing tagged" "$FTAG" "$RDIG" "$ODIG"
check "fetch: a refused pull masks the address in its output" bash -c '! grep -q "192.0.2.9" "$1" && grep -q "x.x.x.x" "$1"' _ "$FAKE/out"
refused_fetch "a digest the registry does not hold" ':' "cannot pull" "$FTAG" "sha256:$(printf '%064d' 0 | tr 0 9)" "$ODIG"
refused_fetch "an image that does not report the digest it was pulled by" 'touch "$FAKE/ctl/wrong-digest"' "not held under that digest" "$FTAG" "$RDIG" "$ODIG"
refused_fetch "two images from different builds" 'echo other >"$FAKE/reg/$OHEX/org.riftal.game-commit"' "one build.*game-commit" "$FTAG" "$RDIG" "$ODIG"
refused_fetch "images with no build labels" 'rm "$FAKE/reg/$RHEX/org.riftal.infra-commit" "$FAKE/reg/$OHEX/org.riftal.infra-commit"' "one build.*infra-commit" "$FTAG" "$RDIG" "$ODIG"
refused_fetch "a release image that names another ops image" 'echo sha256:eee >"$FAKE/reg/$RHEX/org.riftal.backup-image"' "names ops image" "$FTAG" "$RDIG" "$ODIG"
refused_fetch "while another run holds the lock" 'mkdir "$FAKE/state/lock"' "another run holds the lock" "$FTAG" "$RDIG" "$ODIG"
check "fetch: a refusal for the lock pulls nothing" bash -c '! grep -q "^pull" "$1/calls"' _ "$FAKE"
refused_fetch "the tag latest" ':' "not a plain tag" latest "$RDIG" "$ODIG"
refused_fetch "a tag that is a path" ':' "not a plain tag" ../x "$RDIG" "$ODIG"
refused_fetch "a digest with no sha256 prefix" ':' "is not sha256" "$FTAG" "$RHEX" "$ODIG"
refused_fetch "an upper case digest" ':' "is not sha256" "$FTAG" "sha256:${RHEX^^}" "$ODIG"
registry :
deploy fetch "$FTAG" "$RDIG"
check "fetch: a missing digest prints the usage and exits 2" bash -c '[ "$1" = 2 ] && grep -q "usage:.*fetch" "$2"' _ "$RC" "$FAKE/out"
check "no output line holds a secret or an address" bash -c '! grep -E "hunter2secret|198\.51\.100\.7|192\.0\.2\.[39]" "$1"' _ "$ALL"
check "no docker call kills, restarts, removes, brings down or sweeps orphans" \
  bash -c '! cat "$@" | grep -E "remove-orphans|^(kill|rm|restart|volume|system) |compose.* down( |$)"' _ "$W"/w*/calls

case_ : "go $NEW"
check "go: the game is stopped as a container with a long wait, never by its console" bash -c \
  'grep -q "stop -t 300 instance" "$1/calls" && ! grep -q "^attach" "$1/calls" && ! grep -q console-stop "$1/events"' _ "$FAKE"

# unlock. REAL_SLEEP is the sleep the fake directory does not shadow.
REAL_SLEEP="$(command -v sleep)"
START_FN='sed -e "s/^.*) //" "/proc/$1/stat" | awk "{print \$20}"'
proc_start_of() { bash -c "$START_FN" _ "$1"; }
BOOT_NOW="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)"
LIVE=
# $1 a pid, $2 its start time or empty, $3 its boot or empty, $4 the command, $5 the step.
lock_with() {
  local l="$FAKE/state/lock"
  mkdir -p "$l"
  [ -z "$1" ] || echo "$1" >"$l/pid"
  [ -z "$2" ] || echo "$2" >"$l/start"
  [ -z "$3" ] || echo "$3" >"$l/boot"
  [ -z "$4" ] || echo "$4" >"$l/cmd"
  [ -z "$5" ] || echo "$5" >"$l/step"
  echo "$OLD $FAKE/old" >"$l/from"
  echo "$NEW $FAKE/release-$NEW" >"$l/to"
}
start_live() { "$REAL_SLEEP" 300 & LIVE=$!; }
stop_live() { [ -z "$LIVE" ] || kill "$LIVE" 2>/dev/null; LIVE=; }
dead_pid() { bash -c 'echo $$'; }
# $1 a name, $2 a pattern, $3 whether the lock is left (kept) or removed (gone).
unlocked() {
  local want="$3"
  outcome "unlock: $1" "$([ "$want" = kept ] && echo 1 || echo 0)" "$2" ""
  if [ "$want" = kept ]; then check "unlock: $1, the lock stays" test -d "$FAKE/state/lock"; else check "unlock: $1, the lock is removed" test ! -e "$FAKE/state/lock"; fi
}
case_ : unlock
outcome "unlock: with no lock there is nothing to do" 0 "nothing to unlock" ""
case_ 'start_live; lock_with "$LIVE" "$(proc_start_of "$LIVE")" "$BOOT_NOW" go stop' unlock
unlocked "a live holder is refused" "is still running" kept
stop_live
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go wait' unlock
unlocked "a dead holder is released" "cut off in its step wait" gone
case_ 'start_live; lock_with "$LIVE" 1 "$BOOT_NOW" go wait' unlock
unlocked "a live pid with another start time is a reused pid and is released" "cut off in its step wait" gone
stop_live
case_ 'start_live; lock_with "$LIVE" "$(proc_start_of "$LIVE")" other-boot go wait' unlock
unlocked "a live pid recorded in another boot is a reused pid and is released" "cut off in its step wait" gone
stop_live
case_ 'start_live; lock_with "$LIVE" "" "" go wait' unlock
unlocked "a lock that holds only a live pid is refused" "no start time" kept
stop_live
case_ 'lock_with "$(dead_pid)" "" "" go wait' unlock
unlocked "a lock that holds only a dead pid is released" "cut off in its step wait" gone
case_ 'lock_with "" "" "" go wait' unlock
unlocked "a lock with no pid, just made, is refused" "no pid and is under a minute old" kept
case_ 'lock_with "" "" "" go wait; touch -d "10 minutes ago" "$FAKE/state/lock"' unlock
unlocked "a lock with no pid, minutes old, is released" "cut off in its step wait" gone
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go set; echo "riftal-migrate-run-1 (riftal/backup:x)" >"$FAKE/ctl/oneoff"' unlock
unlocked "a one-off container of the project is named and refuses" "one-off container.*riftal-migrate-run-1" kept
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go wait' unlock
check "unlock: a game that was never stopped needs nothing" has "next: nothing\. The game was never stopped"
UP_LINE='cd [^ ]+/old && docker compose .*up -d mysql backup instance feedback'
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go stop; echo false >"$FAKE/inst/running"' unlock
check "unlock: cut off while stopping, the line that starts the old tag from its own tree" has "this starts $OLD as it was:.*    $UP_LINE"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go migrate; echo false >"$FAKE/inst/running"; echo 20261216T010203123456789Z >"$FAKE/state/lock/set"' unlock
check "unlock: cut off in migrate keeps the migrate advice and forbids back" has "the set is 20261216T010203123456789Z\. $OLD can be started again, unless a migration itself failed.*    $UP_LINE.*Do not use back"
NEW_ON='echo "$NEW" >"$FAKE/inst/tag"; echo "$FAKE/release-$NEW/deploy/production" >"$FAKE/inst/wd"'
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" go start; $NEW_ON; echo unhealthy >\"\$FAKE/ctl/health-\$NEW\"" unlock
check "unlock: the new tag started and is not healthy, back is the command" has "holds $NEW, running true, health unhealthy.*next: back\."
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" go start; $NEW_ON" unlock
check "unlock: the new tag started and is healthy, the line that starts the worker from the new tree" has "this starts the worker.*    cd [^ ]+/release-$NEW && docker compose"
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" go watch; $NEW_ON" unlock
check "unlock: cut off in the watch with a healthy new tag needs nothing" has "next: nothing\. The new tag runs healthy"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go start' unlock
check "unlock: cut off in start with the old tag still there does not suggest back" bash -c '! grep -q "next: back" "$1" && grep -q "never replaced $2" "$1"' _ "$FAKE/out" "$OLD"
NO_NEW_TREE='! grep -q "release-$2" "$1"'
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" back begin' unlock
check "unlock: back cut off before it swapped anything needs nothing and names no start" bash -c "grep -qz 'next: nothing\. back had stopped nothing' \"\$1\" && ! grep -q 'docker compose' \"\$1\"" _ "$FAKE/out"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" back begin; echo false >"$FAKE/inst/running"' unlock
check "unlock: back cut off before it swapped, game down, starts the tag it was running" has "back had stopped nothing, so read the instance log; this starts $OLD as it was:.*    $UP_LINE"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" back swap' unlock
check "unlock: back cut off in the swap with the tag it was leaving still healthy says nothing was swapped" has "The game was not swapped: $OLD, the tag back was leaving, runs healthy\. back can be run again"
check "unlock: back cut off in the swap with the tag it was leaving healthy never names the other tree" bash -c "$NO_NEW_TREE" _ "$FAKE/out" "$NEW"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" back swap; echo unhealthy >"$FAKE/ctl/health-$OLD"' unlock
check "unlock: back cut off in the swap with the tag it was leaving unhealthy waits and reads the log" has "not healthy: it may be in its own shutdown.*Stopping other threads"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" back swap; echo false >"$FAKE/inst/running"' unlock
check "unlock: back cut off in the swap with the game stopped says back, with no start of the other tree" has "the run stopped the game and $NEW never started.*next: back, which finishes the way back.*    $UP_LINE"
check "unlock: back cut off in the swap with the game stopped never names the other tree" bash -c "$NO_NEW_TREE" _ "$FAKE/out" "$NEW"
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" back swap; $NEW_ON" unlock
check "unlock: back cut off after the tag it returns to is healthy needs nothing" has "next: nothing\. $NEW, the tag back returns to, runs healthy"
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" back swap; $NEW_ON; echo \"$NEW \$FAKE/release-$NEW\" >\"\$FAKE/state/previous\"" unlock
check "unlock: a previous-tag record that names the tag now running is reset before back runs again" has "record still names $NEW, which now runs.*printf '%s %s\\\\n' $OLD [^ ]+/old >[^ ]+/previous"
case_ "lock_with \"\$(dead_pid)\" 1 \"\$BOOT_NOW\" back swap; $NEW_ON; echo false >\"\$FAKE/inst/running\"" unlock
check "unlock: back cut off while the tag it returns to is down starts it" has "$NEW was created and is not running; this starts it:.*    cd [^ ]+/release-$NEW && docker compose"
case_ 'lock_with "$(dead_pid)" 1 "$BOOT_NOW" go wait' unlock
check "unlock: a real go after an unlock takes the lock again" bash -c 'PATH="$1/bin:$PATH" RIFTAL_DEPLOY_STATE="$2/state" bash "$3" plan "$4" >/dev/null 2>&1' _ "$W" "$FAKE" "$SCRIPT" "$NEW"
case_ 'mkdir "$FAKE/state/lock"; echo 1 >"$FAKE/state/lock/pid"; start_live; echo "$LIVE" >"$FAKE/state/lock/pid"' "go $NEW"
check "go: a refusal for the lock names unlock" has "riftal-deploy\.sh unlock"
stop_live

# backup-loop.sh from the deploy directory runs against a backup.sh that fails on
# demand, and a sleep that logs its argument and ends the loop after eight naps.
BL="$W/loop"
mkdir -p "$BL/bin"
cp "$DIR/backup-loop.sh" "$BL/backup-loop.sh"
cat >"$BL/backup.sh" <<'EOF'
#!/usr/bin/env bash
n="$(wc -l <"$BL_DIR/runs")"
echo run >>"$BL_DIR/runs"
[ "$(sed -n "$((n + 1))p" "$BL_DIR/outcomes")" = ok ]
EOF
cat >"$BL/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo "$1" >>"$BL_DIR/naps"
[ "$(wc -l <"$BL_DIR/naps")" -lt 8 ] || kill -9 "$PPID"
EOF
chmod +x "$BL/backup.sh" "$BL/bin/sleep"
# $1 outcomes of the runs, one word each, ok or fail; the rest fail.
loop_naps() {
  : >"$BL/runs"; : >"$BL/naps"
  printf '%s\n' "$@" >"$BL/outcomes"
  BL_DIR="$BL" BACKUP_INTERVAL_SECONDS=600 BACKUP_RETRY_SECONDS=7 PATH="$BL/bin:$PATH" bash "$BL/backup-loop.sh" >"$BL/out" 2>&1
  tr '\n' ' ' <"$BL/naps" | sed 's/ $//'
}
FAILING="$(loop_naps fail)"
check "backup-loop: after a failed run it retries early three times, then waits the interval" test "$FAILING" = "7 7 7 600 7 7 7 600"
check "backup-loop: the failed line riftal-deploy.sh reads is unchanged" grep -qE '^backup-loop: run at [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z failed, see the error above$' "$BL/out"
check "backup-loop: riftal-deploy.sh's idle check reads that line as the end of a run" bash -c \
  '! printf "dumping database x\n%s\n" "$(grep "failed" "$1" | head -n 1)" | awk "/dumping database/{b=1} /complete at|run at .* failed/{b=0} END{exit !b}"' _ "$BL/out"
check "backup-loop: a run that succeeds waits the interval and resets the count" test "$(loop_naps fail fail ok fail)" = "7 7 600 7 7 7 600 7"
check "backup-loop: with no failure it waits the interval only" test "$(loop_naps ok ok ok ok ok ok ok ok ok)" = "600 600 600 600 600 600 600 600"
check "backup-loop: BACKUP_RETRY_MAX=0 never retries early" bash -c '
  : >"$1/runs"; : >"$1/naps"; echo fail >"$1/outcomes"
  BL_DIR="$1" BACKUP_INTERVAL_SECONDS=600 BACKUP_RETRY_MAX=0 PATH="$1/bin:$PATH" bash "$1/backup-loop.sh" >/dev/null 2>&1
  [ "$(sort -u "$1/naps")" = 600 ]' _ "$BL"

mkdir "$W/deaf-bin"
cat >"$W/deaf-bin/docker" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
while :; do sleep 1; done
EOF
chmod +x "$W/deaf-bin/docker"
# console is read out of the script, which cannot be sourced. The outer KILL
# keeps a console that never returns from hanging this test.
CONSOLE_FN="$(grep -E '^console\(\)' "$SCRIPT")"
check "console: a docker attach that ignores TERM is cut off within its time limit" bash -c '
  start=$SECONDS
  PATH="$2:$PATH" timeout -s KILL 15 bash -c "$1; console cid-inst stop 2"
  [ $((SECONDS - start)) -le 8 ]' _ "$CONSOLE_FN" "$W/deaf-bin"

if [ "$FAILURES" -ne 0 ]; then
  printf '%d check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all riftal-deploy checks passed\n'
