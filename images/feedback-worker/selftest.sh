#!/usr/bin/env bash
# Runs the feedback worker's tests on the pinned core image's PHP, against
# riftal-game's real texts and numbers.
#   selftest.sh <riftal-game with feedback/>
#
# Composer runs in a container that can reach the internet, the tests in one
# with no network.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
texts="$1/feedback"
# shellcheck source-path=SCRIPTDIR source=../core-image.sh
. "$here/../core-image.sh"
core_image

COMPOSER_VERSION=2.8.12
COMPOSER_SHA256=f446ea719708bb85fcbf4ef18def5d0515f1f9b4d703f6d820c9c1656e10a2f2

# riftal-game is private, this log is public, and a failed assertion prints what
# it compared. So of PHPUnit's lines only these are shown: results, the failed
# test, where it failed, and the worker's own messages and log lines.
SHOWN='^(PHPUnit [0-9]|Runtime: |Time: |OK |Tests: |[.DEFINRSW]+( +[0-9]+ / |$)|[0-9]+\) riftal\\|/work/worker/|RuntimeException: |no [a-z0-9 -]+ in [0-9]+ s;|\{"at":")'

# Inside the checkout, so that CI's last step removes it after a cancelled run too.
work="$(mktemp -d -p "$(cd "$1" && pwd)")"
trap 'rm -rf "$work"' EXIT

mkdir "$work/worker"
cp -r "$here"/{composer.json,composer.lock,src,tests} "$work/worker/"
cp -r "$texts" "$work/feedback"
curl -fsSLo "$work/composer.phar" "https://getcomposer.org/download/$COMPOSER_VERSION/composer.phar"
printf '%s  %s\n' "$COMPOSER_SHA256" "$work/composer.phar" | sha256sum -c -

# As the runner's own user, which has to remove what this writes.
build() {
  docker run --rm -m 1g --cpus 2 --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$work:/work" -w /work/worker \
    --entrypoint php "$CORE_IMAGE" "$@"
}
build /work/composer.phar validate --strict
build /work/composer.phar install --no-interaction --no-progress --no-plugins --no-scripts
build -d phar.readonly=0 tests/phar.php /work/feedback /work/RiftalFeedback.phar
# The tests run as the image's user, the worker's own in production.
chmod -R a+rX "$work"

docker run --rm -m 1g --cpus 2 --network none -v "$work:/work:ro" -w /work/worker \
  -e GAME_PHAR=/work/RiftalFeedback.phar --entrypoint php "$CORE_IMAGE" \
  vendor/bin/phpunit --bootstrap vendor/autoload.php --do-not-cache-result --fail-on-all-issues --display-all-issues tests 2>&1 |
  grep -E "$SHOWN"
