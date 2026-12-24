#!/usr/bin/env bash
# Runs the feedback worker's tests on the pinned core image's PHP, against
# riftal-game's real migrations, grants, texts and numbers.
#   selftest.sh <riftal-game with the migrations> <riftal-game with feedback/>
#
# Composer runs in a container that can reach the internet, unless CI has put
# its packages in RIFTAL_COMPOSER_CACHE. MySQL, the worker
# and its stand-in API share one network namespace that holds a loopback and
# nothing else, so no test can reach api.anthropic.com or Discord.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sql="$1/lib/resources/sql"
texts="$2/feedback"
# shellcheck source-path=SCRIPTDIR source=../core-image.sh
. "$here/../core-image.sh"
core_image

COMPOSER_VERSION=2.8.12
COMPOSER_SHA256=f446ea719708bb85fcbf4ef18def5d0515f1f9b4d703f6d820c9c1656e10a2f2
NAME="riftal_smoke_feedback_${GITHUB_RUN_ID:-0}_$$"
SCHEMA=riftal_smoke_feedback

# riftal-game is private, this log is public, and a failed assertion prints what
# it compared. So of PHPUnit's lines only these are shown: results, the failed
# test, where it failed, and the worker's own messages and log lines.
SHOWN='^(PHPUnit [0-9]|Runtime: |Time: |OK |Tests: |[.DEFINRSW]+( +[0-9]+ / |$)|[0-9]+\) riftal\\|/work/worker/|RuntimeException: |no [a-z0-9 -]+ in [0-9]+ s;|\{"at":")'

# Inside the checkout, so that CI's last step removes it after a cancelled run too.
work="$(mktemp -d -p "$(cd "$1" && pwd)")"
cleanup() {
  docker rm -f -v "$NAME" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

mkdir "$work/worker" "$work/cache"
cp -r "$here"/{composer.json,composer.lock,worker.php,src,tests} "$work/worker/"
cp -r "$texts" "$work/feedback"
curl -fsSLo "$work/composer.phar" "https://getcomposer.org/download/$COMPOSER_VERSION/composer.phar"
printf '%s  %s\n' "$COMPOSER_SHA256" "$work/composer.phar" | sha256sum -c -

# Set by .github/scripts/ci-composer-cache.sh, whose folder holds every package
# in composer.lock, so Composer then gets no network.
network=()
if [ -n "${RIFTAL_COMPOSER_CACHE:-}" ]; then
  cp -R "$RIFTAL_COMPOSER_CACHE/." "$work/cache/"
  network=(--network none)
fi

# As the runner's own user, which has to remove what this writes.
build() {
  docker run --rm "${network[@]}" -m 1g --cpus 2 -e COMPOSER_MAX_PARALLEL_HTTP=3 -e COMPOSER_CACHE_DIR=/work/cache --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$work:/work" -w /work/worker \
    --entrypoint php "$CORE_IMAGE" "$@"
}
build /work/composer.phar validate --strict
# A download from GitHub that times out is tried again. Composer deletes the
# downloads of a failed try, so a try fetches only the packages still missing
# through the cache in $work, which goes with it. A lasting failure ends the run.
for try in 1 2 3 4 5; do
  build /work/composer.phar install --no-interaction --no-progress --no-plugins --no-scripts && break
  [ "$try" -lt 5 ] || exit 1
  printf 'composer install failed, try %s of 5\n' "$try"
  sleep $((try * 10))
done
build -d phar.readonly=0 tests/phar.php /work/feedback /work/RiftalFeedback.phar
# The tests run as the image's user, the worker's own in production.
chmod -R a+rX "$work"

# The tests log in with these words. The container is throwaway and has no network.
docker run -d --rm -m 1g --cpus 1 --name "$NAME" --network none --tmpfs /var/lib/mysql \
  -e MYSQL_ROOT_PASSWORD=root -e MYSQL_DATABASE="$SCHEMA" mysql:8 >/dev/null
root() { docker exec -i -e MYSQL_PWD=root "$NAME" mysql -h127.0.0.1 -uroot "$SCHEMA" "$@"; }
ready=
for _ in $(seq 1 90); do
  root -e 'SELECT 1' >/dev/null 2>&1 && { ready=1; break; }
  sleep 1
done
[ -n "$ready" ] || { docker logs --tail 30 "$NAME"; printf '::error::MySQL did not answer within 90 s\n'; exit 1; }
for file in "$sql"/migrations/*.sql "$sql/grants.sql"; do
  # MySQL's message quotes the statement, so only its number and line are shown.
  root <"$file" >/dev/null 2>"$work/error" || {
    printf '::error::%s: %s\n' "${file##*/}" "$(grep -oE 'ERROR [0-9]+ \(\w+\) at line [0-9]+' "$work/error")"
    exit 1
  }
done
for login in feedback feedback_worker; do
  root -e "CREATE USER '$login'@'%' IDENTIFIED BY '$login'; GRANT riftal_role_$login TO '$login'@'%'; SET DEFAULT ROLE ALL TO '$login'@'%'"
done

docker run --rm -m 1g --cpus 2 --network "container:$NAME" -v "$work:/work:ro" -w /work/worker \
  -e GAME_PHAR=/work/RiftalFeedback.phar -e MYSQL_HOST=127.0.0.1 -e MYSQL_DATABASE="$SCHEMA" \
  -e RIFTAL_DB_PASSWORD_FEEDBACK_WORKER=feedback_worker --entrypoint php "$CORE_IMAGE" \
  vendor/bin/phpunit --bootstrap vendor/autoload.php --do-not-cache-result --fail-on-all-issues --display-all-issues tests 2>&1 |
  grep -E "$SHOWN"

bash "$here/report-selftest.sh" "$NAME" "$SCHEMA" "$here/../../deploy/feedback-report.sh"
