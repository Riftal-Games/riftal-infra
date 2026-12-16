#!/usr/bin/env bash
# Self-test for deploy-rehearsal.sh (riftal-infra#1829). A fake docker keeps
# images, containers, volumes and one instance as files, and a stand-in for
# riftal-deploy.sh prints what that script prints and changes the fake, so each
# case shows what the step does when the deployer answers GREEN, AMBER, RED or
# fails, and what is left for release-rehearsal.sh --reap. No daemon is needed.
# Commands for bash -c are single-quoted on purpose.
# shellcheck disable=SC2016
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/deploy-rehearsal.sh"
TN=2026-12-15-corecc65a7f-game0342eaa-infrae425234
TP=2026-12-15-corecc65a7f-game0566ef8-infrae425234
IMG=riftal_smoke_prev/pocketmine-mp
OPS=riftal_smoke_prev/backup
FAILURES=0
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir "$W/bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$W/bin/sleep"

cat >"$W/bin/docker" <<'EOF'
#!/usr/bin/env bash
D="${FAKE:?}"
echo "$*" >>"$D/calls"
ctl() { [ -e "$D/ctl/$1" ]; }
id_of() { awk -v r="$1" '$1 == r { print $2 }' "$D/images"; }
inst() { cat "$D/inst_image"; }
case "$1" in
  tag)
    id="$(id_of "$2")"; [ -n "$id" ] || exit 1
    sed -i "\|^$3 |d" "$D/images"; echo "$3 $id" >>"$D/images" ;;
  build)
    cat >"$D/dockerfile"; ctl build-fail && exit 1
    all="$*"; all="${all#*-t }"; echo "${all%% *} built-x" >>"$D/images" ;;
  image)
    case "$2" in
      inspect) id="$(id_of "${*: -1}")"; [ -n "$id" ] || exit 1; echo "sha256:$id" ;;
      ls) cut -d' ' -f1 "$D/images" ;;
      rm) shift 2; for r; do sed -i "\|^$r |d" "$D/images"; done ;;
    esac ;;
  volume)
    case "$2" in
      create) echo "$3" >>"$D/volumes" ;;
      ls) pat="${*: -1}"; grep -F -- "${pat#name=}" "$D/volumes" || true ;;
      rm) shift 2; for v; do sed -i "\|^$v\$|d" "$D/volumes"; done ;;
    esac ;;
  network)
    case "$2" in
      ls) pat="${*: -1}"; grep -F -- "${pat#name=}" "$D/networks" || true ;;
      rm) shift 2; for n; do sed -i "\|^$n\$|d" "$D/networks"; done ;;
    esac ;;
  ps)
    if [ "$2" = -aq ]; then
      shift 2; pats=()
      while [ $# -gt 0 ]; do pats+=("${2#name=}"); shift 2; done
      for p in "${pats[@]}"; do grep -F -- "$p" "$D/containers" || true; done | sort -u
    else cat "$D/containers"; fi ;;
  stop) shift; [ "$1" != -t ] || shift 2; echo "stop $*" >>"$D/events" ;;
  rm) shift 2; for c; do sed -i "\|^$c\$|d" "$D/containers"; done ;;
  inspect)
    case "$3" in
      '{{.Config.Image}} {{.State.Health.Status}}') echo "$(inst) $(cat "$D/health")" ;;
      '{{.Image}}') echo "sha256:$(id_of "$(inst)")" ;;
      '{{json .NetworkSettings.Ports}}') cat "$D/ports" ;;
    esac ;;
  run)
    case "$*" in
      *chown*) ! ctl chown-fail ;;
      *'umask 077'*)
        for a; do case "$a" in *:/f) dir="${a%:/f}" ;; esac; done
        ctl worker-files-skip && { cat >/dev/null; exit 0; }
        cat >"$dir/${*: -1}" ;;
      *'rm -rf /f'*) for a; do case "$a" in *:/f) rm -rf "${a%:/f}"/* ;; esac; done ;;
      *manifest.txt*) ctl manifest-bad && echo "capture_mode.riftal-world: running" || printf 'capture_mode.riftal-world: stopped\ncapture_fence: 7\n' ;;
    esac ;;
  compose)
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
        --project-name) project="$2"; shift 2 ;;
        --env-file) [ -e "$D/secrets.copy" ] || cp "$2" "$D/secrets.copy"; shift 2 ;;
        -f) shift 2 ;;
        *) break ;;
      esac
    done
    [ -e "$D/compose.env" ] || env | grep -E '^(PRODUCTION_|FEEDBACK_|INSTANCE_)' >"$D/compose.env"
    verb="$1"; shift
    case "$verb" in
      run)
        case "$*" in
          *backup.sh*) ctl set-by-hand-fail && { echo "backup: failed"; exit 1; }; touch "$D/hand-set"; echo "backup x: complete at /backups/x" ;;
          *) ctl migrate-fail && { echo "migrate failed"; exit 1; }; echo "binlog-check: PASS" ;;
        esac ;;
      up)
        for s in "$@"; do
          case "$s" in -d) continue ;; esac
          grep -qx "$project-$s-1" "$D/containers" || echo "$project-$s-1" >>"$D/containers"
          if [ "$s" = instance ]; then
            sed -n 's|^    image: \(riftal_smoke_prev/pocketmine-mp:.*\)$|\1|p' "$PWD/deploy/production/compose.yaml" | head -n 1 >"$D/inst_image"
            echo healthy >"$D/health"
          fi
          if [ "$s" = feedback ]; then
            if [ -s "$FEEDBACK_SECRETS_DIR/anthropic_api_key" ] && [ -s "$FEEDBACK_SECRETS_DIR/alert_webhook" ]; then
              printf 'started\nkey read\nwebhook read\n' >"$D/worker.log"
            else printf 'started\nno key\nno webhook\n' >"$D/worker.log"; fi
          fi
        done
        grep -qx "${project}_default" "$D/networks" || echo "${project}_default" >>"$D/networks"
        grep -qx "$PRODUCTION_CAPTURE_VOLUME" "$D/volumes" || echo "$PRODUCTION_CAPTURE_VOLUME" >>"$D/volumes" ;;
      ps) echo cid-instance ;;
      logs)
        case "$*" in
          *feedback*) cat "$D/worker.log" ;;
          *backup*)
            if ctl first-run-failed && [ ! -e "$D/hand-set" ]; then echo "backup-loop: run at 2026-12-16T00:00:00Z failed"
            else printf 'dumping database x\nbackup: complete at /backups/x\n'; fi ;;
          *) echo "instance log line from 192.0.2.9" ;;
        esac ;;
    esac ;;
esac
EOF

# The stand-in for riftal-deploy.sh. It prints the lines the real one prints for
# each outcome and moves the fake's instance the way the real one does.
cat >"$W/deploy-stub.sh" <<'EOF'
#!/usr/bin/env bash
D="${FAKE:?}"; S="$RIFTAL_DEPLOY_STATE"
echo "$*" >>"$D/deploy-calls"
env | grep '^RIFTAL_DEPLOY_' | cut -d= -f1 | sort >"$D/deploy-names"
env | grep -E '^RIFTAL_DEPLOY_(IMAGE|OPS_IMAGE|HEALTH_SECONDS)=' | sort >"$D/deploy-values"
ctl() { [ -e "$D/ctl/$1" ]; }
say() { printf '12:00:00Z %s\n' "$*"; }
tag() { sed 's|.*:||' "$D/inst_image"; }
class() { cat "$D/ctl/class" 2>/dev/null || echo GREEN; }
mkdir -p "$S"
case "$1" in
  status)
    say "current $(tag), previous $(cut -d' ' -f1 "$S/previous" 2>/dev/null || echo none)"
    say "instance $(cat "$D/health"), restarts 0, players on 0"
    say "last saved set 20261216T010203123456789Z" ;;
  plan)
    say "class $(class): $(tag) to $2"
    [ ! -s "$D/ctl/reasons" ] || while IFS= read -r r; do say "  $r"; done <"$D/ctl/reasons"
    if ctl plan-bad; then exit 1; fi ;;
  go)
    if [ "$(class)" != GREEN ]; then
      if ctl go-ok-on-amber; then exit 0; fi
      say "class $(class): $(tag) to $2"; say "go refuses this release"
      ctl go-changes && echo "riftal_smoke_prev/pocketmine-mp:$2" >"$D/inst_image"
      say "STOP: $(class) release, nothing changed"; exit 1
    fi
    old="$(tag)"
    ctl go-fail && { say "STOP: the custody check did not pass (exit 1), nothing changed"; exit 1; }
    case "$2" in
      *-unhealthy)
        say "class GREEN: $old to $2"
        say "the new tag is not healthy"; say "nobody has joined: going back once"
        if ctl no-return; then say "STOP: the new tag is not healthy; the way back did not finish, nothing more is tried"
        else
          ctl keep-previous || rm -f "$S/previous"
          say "STOP: the new tag is not healthy; the old tag is healthy again"
        fi
        ctl x-ok && exit 0
        exit 1 ;;
    esac
    say "class GREEN: $old to $2"
    say "players: none for 2s"; say "custody: ok"; say "worker and game stopped cleanly"
    say "set 20261216T010203123456789Z taken with everything stopped"
    ctl skip-grants || say "grants: ok"
    say "migrate: ok"; say "healthy on $2"; say "boot checks: ok"; say "worker: started"
    say "watched 8s: healthy, no restarts"
    ctl wrong-tag || echo "riftal_smoke_prev/pocketmine-mp:$2" >"$D/inst_image"
    printf '%s %s\n' "$old" /somewhere >"$S/previous"
    ctl no-done || say "DONE $2, previous $old, set 20261216T010203123456789Z"
    if ctl done-then-fail; then exit 1; fi ;;
  back)
    p="$(cut -d' ' -f1 "$S/previous")"; n="$(tag)"
    ctl back-stays || echo "riftal_smoke_prev/pocketmine-mp:$p" >"$D/inst_image"
    printf '%s %s\n' "$n" /somewhere >"$S/previous"
    if ! ctl back-silent; then say "back on $p, healthy"; fi ;;
esac
EOF
chmod +x "$W/bin/sleep" "$W/bin/docker" "$W/deploy-stub.sh"

N=0
ALL="$W/all-output"
# A fresh fake with both releases on the daemon, N under riftal/ and N-1 under
# riftal_smoke_prev/ as level-venue.sh leaves them.
world() {
  N=$((N + 1))
  FAKE="$W/w$N"
  mkdir -p "$FAKE/ctl"
  export FAKE
  : >"$FAKE/calls"; : >"$FAKE/containers"; : >"$FAKE/volumes"; : >"$FAKE/networks"
  printf '%s\n' "riftal/pocketmine-mp:$TN nn1" "riftal/backup:$TN nn2" "$IMG:$TP pp1" "$OPS:$TP pp2" >"$FAKE/images"
  printf 'N_R=riftal/pocketmine-mp:%s\nN_B=riftal/backup:%s\nP_R=%s:%s\nP_B=%s:%s\n' "$TN" "$TN" "$IMG" "$TP" "$OPS" "$TP" >"$FAKE/refs"
  echo '{"19132/udp":[{"HostIp":"127.0.0.1","HostPort":"19132"}]}' >"$FAKE/ports"
}
# $1 the copy of the script to run, default the one beside this file.
rehearse() {
  local script="${1:-$SCRIPT}"
  rm -rf "$FAKE/evid"
  PATH="$W/bin:$PATH" DEPLOY_SCRIPT="$W/deploy-stub.sh" INSTANCE_BIND=0.0.0.0 INSTANCE_ADVERTISE=198.51.100.7 \
    bash "$script" "$FAKE/refs" "$FAKE/evid" >"$FAKE/out" 2>&1
  RC=$?
  cat "$FAKE/out" >>"$ALL"
}
case_() { world; eval "$1"; rehearse; }
# $1 a name, then the condition.
check() {
  local name="$1"
  shift
  if "$@"; then
    printf 'PASS %s\n' "$name"
  else
    printf 'FAIL %s\n' "$name"
    sed 's/^/  | /' "$FAKE/out"
    FAILURES=$((FAILURES + 1))
  fi
}
# $1 a name, $2 the exit status, $3 a pattern the output holds.
outcome() { check "$1" bash -c '[ "$1" = "$2" ] && grep -qzE "$3" "$4"' _ "$RC" "$2" "$3" "$FAKE/out"; }
# $1 a name, $2 a ctl file or command that breaks the deployer's answer, $3 a pattern.
breaks() { case_ "$2" ; outcome "$1" 1 "$3"; }

case_ :
outcome "a GREEN release passes with go, back and the forced failure" 0 "DEPLOY REHEARSAL PASS: riftal-deploy.sh, $TP to $TN: GREEN, go DONE with set 20261216T010203123456789Z, back, and a go onto an unhealthy image went back once by itself"
check "the result line is the one printed" bash -c '[ "$(cat "$1/evid/result")" = "$(sed -n "s/^DEPLOY REHEARSAL PASS: //p" "$1/out")" ]' _ "$FAKE"
GREEN_FAKE="$FAKE"
check "the deployer is run in order: status, plan, go, back, go onto the unhealthy tag, status" bash -c \
  '[ "$(cut -d" " -f1,2 "$1/deploy-calls" | tr "\n" ";")" = "status;plan '"$TN"';go '"$TN"';back;go '"$TN"'-unhealthy;status;" ]' _ "$FAKE"
check "each of plan and go is given its own tree" bash -c \
  '[ "$(grep -c -- "--tree" "$1/deploy-calls")" = 3 ] && ! grep -q -- "--tree [^ ]*tree-previous" "$1/deploy-calls"' _ "$FAKE"
check "the deployer's names and its image names are set through RIFTAL_DEPLOY_*" bash -c \
  '[ "$(tr "\n" " " <"$1/deploy-names")" = "RIFTAL_DEPLOY_BACKUP_WAIT_SECONDS RIFTAL_DEPLOY_GIVE_UP_SECONDS RIFTAL_DEPLOY_HEALTH_SECONDS RIFTAL_DEPLOY_IDLE_SECONDS RIFTAL_DEPLOY_IMAGE RIFTAL_DEPLOY_OPS_IMAGE RIFTAL_DEPLOY_POLL RIFTAL_DEPLOY_PROJECT RIFTAL_DEPLOY_RELEASES RIFTAL_DEPLOY_SECRETS RIFTAL_DEPLOY_SETTLE_SECONDS RIFTAL_DEPLOY_STATE RIFTAL_DEPLOY_WATCH_SECONDS " ] \
    && grep -qx "RIFTAL_DEPLOY_IMAGE=riftal_smoke_prev/pocketmine-mp" "$1/deploy-values" && grep -qx "RIFTAL_DEPLOY_OPS_IMAGE=riftal_smoke_prev/backup" "$1/deploy-values"' _ "$FAKE"
check "the volumes are throwaway, the bind and advertise variables are unset" bash -c \
  '[ "$(grep -c "^PRODUCTION_.*_VOLUME=riftal_smoke_rb_dep_" "$1/compose.env")" = 4 ] && ! grep -qE "INSTANCE_(BIND|ADVERTISE)" "$1/compose.env"' _ "$FAKE"
check "N stays on the daemon under its own name" grep -qx "riftal/pocketmine-mp:$TN nn1" "$FAKE/images"
check "N is named a second time and the unhealthy image is built from it with a failing health check" bash -c \
  'grep -q "^'"$IMG:$TN"' nn1$" "$1/images" && grep -q "^FROM '"$IMG:$TN"'$" "$1/dockerfile" && grep -q "^HEALTHCHECK .*CMD \[\"false\"\]" "$1/dockerfile"' _ "$FAKE"
check "no output line holds a generated secret" bash -c \
  'cut -d= -f2 "$1/secrets.copy" | grep -v "^$" | while read -r v; do ! grep -qF "$v" "$1/out" || exit 1; done' _ "$FAKE"
check "the secrets file names every secret the compose files require, with 48-character values" bash -c \
  '[ "$(grep -cE "^[A-Z_]+=[0-9a-f]{48}$" "$1/secrets.copy")" = 16 ]' _ "$FAKE"
check "no docker call is privileged, uses a host namespace, a device, a capability or publishes a port" bash -c \
  '! grep -E -- "--privileged|--device|--cap-add|--network[= ]host|--pid[= ]host|--publish| -p " "$1/calls"' _ "$FAKE"
check "no docker call kills, restarts or brings the stack down" bash -c '! grep -E "^(kill|restart) | down( |$)" "$1/calls"' _ "$FAKE"
# The reap of release-rehearsal.sh, against the world the green case left.
check "the stack left containers, volumes, a network and N-1 and the new names for the reap to find" bash -c \
  '[ "$(grep -c "^riftal_smoke_rb_dep_" "$1/containers")" = 4 ] && [ "$(grep -c "^riftal_smoke_rb_dep_" "$1/volumes")" -ge 4 ] && grep -q "^riftal_smoke_rb_dep_" "$1/networks" && [ "$(grep -c "^riftal_smoke_prev/" "$1/images")" -ge 6 ]' _ "$GREEN_FAKE"
FAKE="$GREEN_FAKE" PATH="$W/bin:$PATH" bash "$DIR/release-rehearsal.sh" --reap >"$FAKE/out" 2>&1
check "the reap removes every container, volume, network and riftal_smoke_prev/ image the step made" bash -c \
  '! grep -q riftal_smoke "$1/containers" "$1/volumes" "$1/networks" && ! grep -q "^riftal_smoke_prev/" "$1/images"' _ "$GREEN_FAKE"
check "the reap leaves N" bash -c '[ "$(cat "$1/images")" = "riftal/pocketmine-mp:'"$TN"' nn1
riftal/backup:'"$TN"' nn2" ]' _ "$GREEN_FAKE"

breaks "a failing go fails the rehearsal and shows the stack" 'touch "$FAKE/ctl/go-fail"' "go on N did not end in DONE.*the stack after the failure.*instance log line from x\.x\.x\.x"
check "an address in a log is masked" bash -c '! grep -q "192\.0\.2\.9" "$1/out"' _ "$FAKE"
breaks "a go that exits 0 without DONE fails" 'touch "$FAKE/ctl/no-done"' "go on N did not end in DONE"
breaks "a go that prints DONE and exits 1 fails" 'touch "$FAKE/ctl/done-then-fail"' "go on N did not end in DONE"
breaks "a go that skips a step fails" 'touch "$FAKE/ctl/skip-grants"' "go on N did not end in DONE"
breaks "a go that leaves N-1 running fails" 'touch "$FAKE/ctl/wrong-tag"' "instance reads '$IMG:$TP healthy', not '$IMG:$TN healthy'"
breaks "a back that leaves N running fails" 'touch "$FAKE/ctl/back-stays"' "back did not return to N-1|instance reads"
breaks "a forced failure that does not come back fails" 'touch "$FAKE/ctl/no-return"' "did not go back once by itself"
breaks "a back that says nothing fails" 'touch "$FAKE/ctl/back-silent"' "back did not return to N-1"
breaks "a forced failure that leaves a previous tag fails" 'touch "$FAKE/ctl/keep-previous"' "left its lock or a previous tag"
breaks "a forced failure that exits 0 fails" 'touch "$FAKE/ctl/x-ok"' "go onto the unhealthy image did not fail"
breaks "a manifest the stack does not hold fails the go" 'touch "$FAKE/ctl/manifest-bad"' "go on N did not end in DONE"
breaks "a worker with no files logs no key and fails before the deployer runs" 'touch "$FAKE/ctl/worker-files-skip"' "did not log key read and webhook read"
breaks "an instance published beyond 127.0.0.1 fails" 'echo "{\"19132/udp\":[{\"HostIp\":\"0.0.0.0\"}]}" >"$FAKE/ports"' "publishes on .*0\.0\.0\.0.*not on 127\.0\.0\.1 alone"
breaks "a failed migrate on N-1 fails" 'touch "$FAKE/ctl/migrate-fail"' "migrate on N-1 failed"
breaks "a failed unhealthy-image build fails" 'touch "$FAKE/ctl/build-fail"' "the unhealthy image cannot be built"
case_ 'touch "$FAKE/ctl/first-run-failed"'
outcome "a first backup run that failed is replaced by one set taken by hand, and the rehearsal goes on" 0 "DEPLOY REHEARSAL PASS"
check "the loop is stopped before the set by hand, which is one run of the set script" bash -c \
  '[ "$(grep -c "deploy/backup.sh" "$1/calls")" = 1 ] && [ "$(grep -n " stop -t 10 " "$1/calls" | head -n 1 | cut -d: -f1)" -lt "$(grep -n "deploy/backup.sh" "$1/calls" | cut -d: -f1)" ]' _ "$FAKE"
check "a first run that took a set needs no set by hand" bash -c '! grep -q "deploy/backup.sh" "$1/calls"' _ "$GREEN_FAKE"
breaks "a first backup run that failed and a set by hand that fails fails" 'touch "$FAKE/ctl/first-run-failed" "$FAKE/ctl/set-by-hand-fail"' "the first set by hand failed"
breaks "a plan that fails fails" 'touch "$FAKE/ctl/plan-bad"' "plan failed"

# $1 a name, $2 the class, $3 the reasons, one a line.
refused_with() {
  world; echo "$2" >"$FAKE/ctl/class"; printf '%s\n' "$3" >"$FAKE/ctl/reasons"; rehearse
  outcome "$1" 0 "go refuses this release.*DEPLOY REHEARSAL PASS: riftal-deploy.sh, $TP to $TN: plan refused \($4\), go refused and changed nothing"
}
refused_with "an AMBER plan passes when go refuses and changes nothing" AMBER "amber: the migrations differ" "amber: the migrations differ"
check "an AMBER release runs no go onto the unhealthy image" bash -c '! grep -q unhealthy "$1/deploy-calls"' _ "$FAKE"
refused_with "an AMBER plan with three reasons passes" AMBER $'amber: the migrations differ\namber: the grants differ\namber: the item list differs' "amber: the migrations differ;amber: the grants differ;amber: the item list differs"
refused_with "a RED plan for a changed core passes" RED "red: the core image differs" "red: the core image differs"
breaks_red() { world; echo RED >"$FAKE/ctl/class"; printf '%s\n' "$2" >"$FAKE/ctl/reasons"; rehearse; outcome "$1" 1 "plan on a stack of N-1 and N"; }
breaks_red "a RED plan for an unreadable item list fails" "red: items.yml cannot be read from both release images"
breaks_red "a RED plan for compose files that differ beyond the tag fails" "red: compose files or instance definitions differ beyond the tag"
breaks_red "a RED plan for a compose that does not resolve fails" "red: the new compose files do not resolve against the secrets file"
breaks_red "a RED plan with a core reason and another reason fails" $'red: the core image differs\nred: the MySQL digest differs'
world; echo AMBER >"$FAKE/ctl/class"; echo "amber: the grants differ" >"$FAKE/ctl/reasons"; touch "$FAKE/ctl/go-changes"; rehearse
outcome "an AMBER go that changes the instance fails" 1 "instance reads '$IMG:$TN healthy'"
world; echo AMBER >"$FAKE/ctl/class"; echo "amber: the grants differ" >"$FAKE/ctl/reasons"; touch "$FAKE/ctl/go-ok-on-amber"; rehearse
outcome "an AMBER go that does not refuse fails" 1 "go did not refuse"
world; echo MAUVE >"$FAKE/ctl/class"; rehearse
outcome "a plan with no class fails" 1 "plan on a stack of N-1 and N"

# A checkout whose compose names an image this step does not rename.
mkdir -p "$W/co/deploy" "$W/co/instances"
cp -R "$DIR/production" "$DIR/grants-revoke-check.sh" "$DIR/deploy-rehearsal.sh" "$W/co/deploy/"
cp -R "$DIR/../instances/." "$W/co/instances/"
printf '  other:\n    image: riftal/other:1\n' >>"$W/co/deploy/production/compose.yaml"
world; rehearse "$W/co/deploy/deploy-rehearsal.sh"
outcome "a compose with an image the step does not rename fails" 1 "compose files name an image this step does not rename"

world; sed -i "s|^P_R=.*|P_R=riftal/pocketmine-mp:$TP|" "$FAKE/refs"; rehearse
outcome "an N-1 outside riftal_smoke_prev/ is refused" 1 "N-1 is riftal/pocketmine-mp"
world; sed -i "s|^P_R=.*|P_R=$IMG:$TN|; s|^P_B=.*|P_B=$OPS:$TN|" "$FAKE/refs"; rehearse
outcome "N and N-1 on one tag are refused" 1 "N and N-1 are both"
world; rm "$FAKE/refs"; rehearse
outcome "a missing refs file is refused" 1 "is missing"

. "$SCRIPT"
set +e
# $1 a function, $2 its argument, $3 what it prints.
prints() { [ "$("$1" "$2" 2>&1)" = "$3" ]; }
not() { ! "$@" >/dev/null 2>&1; }
in_order_works() { ! in_order $'one\ntwo' two one >/dev/null 2>&1 && in_order $'one\ntwo' one two; }
check "plan_class reads the class of the deployer's line" prints plan_class "12:00:00Z class AMBER: a to b" AMBER
check "judge_plan: GREEN is green" prints judge_plan "12:00:00Z class GREEN: a to b" green
check "judge_plan: AMBER is refused" prints judge_plan $'12:00:00Z class AMBER: a to b\n12:00:00Z   amber: the grants differ' refused
check "judge_plan: RED for the levels is refused" prints judge_plan $'12:00:00Z class RED: a to b\n12:00:00Z   red: the levels differ' refused
check "judge_plan: RED with no reason is no pass" not judge_plan "12:00:00Z class RED: a to b"
check "in_order wants the lines in the given order" in_order_works

if [ "$FAILURES" -ne 0 ]; then
  printf '%d check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all deploy-rehearsal checks passed\n'
