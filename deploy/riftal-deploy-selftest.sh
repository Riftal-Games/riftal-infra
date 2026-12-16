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
  ps) echo cid-inst ;;
  inspect)
    case "$3" in
      '{{.Config.Image}}') echo "riftal/pocketmine-mp:$(tag)" ;;
      *working_dir*) cat "$I/wd" ;;
      '{{.State.Running}}') cat "$I/running" ;;
      '{{.State.Health.Status}}') pop "health-seq-$(tag)" || val "health-$(tag)" || echo healthy ;;
      '{{.RestartCount}}') val "restarts-$(tag)" || echo 0 ;;
      '{{json .NetworkSettings.Ports}}') val "ports-$(tag)" || echo '{"19132/udp":[{"HostIp":"198.51.100.7","HostPort":"19132"}]}' ;;
    esac ;;
  image)
    shift 2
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
      stop)
        ctl "deaf-$(tag)" && exit 0
        ev game-stop; echo false >"$I/running"
        if ctl unclean; then echo 1 >"$I/exit"; else echo 0 >"$I/exit"; echo "Stopping other threads" >>"$I/log"; fi ;;
      say*) ev say ;;
    esac ;;
  wait) ctl "deaf-$(tag)" && { echo 124; exit 0; }; cat "$I/exit" ;;
  run)
    case "$*" in
      *RiftalItems.phar*)
        t="$(grep -o 'riftal/pocketmine-mp:[^ ]*' <<<"$*" | head -n 1)"
        [ -s "$D/tags/${t##*:}/items.yml" ] || exit 1
        sha256sum <"$D/tags/${t##*:}/items.yml" | cut -d' ' -f1 | tr -d '\n' ;;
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

N=0
ALL="$W/all-output"
# A fresh fake: the old tag runs healthy with nobody on, the new tag is loaded
# and differs from it in the plugin build alone.
world() {
  local t
  N=$((N + 1))
  FAKE="$W/w$N"
  mkdir -p "$FAKE/ctl" "$FAKE/inst" "$FAKE/state" "$FAKE/tags/$OLD" "$FAKE/tags/$NEW" \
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
  bash -c 'grep -qE "^    cd [^ ]+ && docker compose .* up -d mysql backup instance feedback$" "$1"' _ "$FAKE/out"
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
check "no output line holds a secret or an address" bash -c '! grep -E "hunter2secret|198\.51\.100\.7|192\.0\.2\.3" "$1"' _ "$ALL"
check "no docker call kills, restarts, removes, brings down or sweeps orphans" \
  bash -c '! cat "$@" | grep -E "remove-orphans|^(kill|rm|restart|volume|system) |compose.* down( |$)"' _ "$W"/w*/calls

if [ "$FAILURES" -ne 0 ]; then
  printf '%d check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all riftal-deploy checks passed\n'
