"""The ``DesignBridge.phar`` build (ADR 042 items 5 and 6).

DesignBridge loads only as a phar pharynx built, so the one form the stack, ``build-level``, a rig
and riftal-game's CI all run is the same. The build runs in a ``--rm`` container on the core image,
from the riftal-game working tree and with no published port. Its pins are riftal-game's
``.github/workflows/ci.yml`` pharynx pin and the composer ``devtools/rig-build.js`` pins.
"""

from __future__ import annotations

import hashlib
import os
import re
import urllib.request
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from designer.config import PROJECT_ROOT

PHAR = "DesignBridge.phar"
TOOLS_CACHE = PROJECT_ROOT / ".cache" / "phar-tools"
FETCH_TIMEOUT = 120
TIMEOUT = 900
SMOKE_NAME = re.compile(r"riftal_smoke_[a-z0-9_-]+")


class PharError(Exception):
    """A tool failed its pin, or the build container's name or output is not what a build may use."""


@dataclass(frozen=True)
class Pin:
    file: str
    url: str
    sha256: str


PHARYNX = Pin("pharynx.phar", "https://github.com/SOF3/pharynx/releases/download/0.3.8/pharynx.phar", "de84964df51d595a9d521ee42df010cf6e817b1e5ceef17de6ef884c41b28133")
COMPOSER = Pin("composer.phar", "https://getcomposer.org/download/2.10.3/composer.phar", "7a2d379d5b8ffdaa028580ef26494c36d2feef4b178d3dd1473a4dbc5e17c8d6")

# Mirrors riftal-game's .github/scripts/packages.sh phar_one, on a copy of the tree: the source mount
# is read-only, and composer writes vendor/. composer.lock is left out because it is gitignored, so
# CI resolves from composer.json and a lock a working tree holds may be stale. Path repositories are
# copied rather than linked, so pharynx shades real source. pharynx reads a virion's require by name
# alone, so a package that replaces a required name is copied to that name, as packages.sh
# link_replaced does.
SCRIPT = r"""set -eu
export HOME=/tmp COMPOSER_HOME=/tmp/composer COMPOSER_MIRROR_PATH_REPOS=1
work=/tmp/work
mkdir -p "$work/out"
for folder in designbridge lib contracts; do
  [ -d "/src/$folder" ] || continue
  mkdir -p "$work/$folder"
  tar -C "/src/$folder" --exclude=./vendor --exclude=./composer.lock -cf - . | tar -C "$work/$folder" -xf -
done
cd "$work/designbridge"
php /tools/composer.phar install --prefer-dist --no-interaction --no-progress --no-dev --ignore-platform-req=ext-webrtc
links=$(php -r '
  $installed = json_decode(file_get_contents("vendor/composer/installed.json"), true, flags: JSON_THROW_ON_ERROR);
  $packages = $installed["packages"] ?? $installed;
  $required = [];
  foreach ($packages as $package) {
    if (isset($package["extra"]["virion"])) {
      $required += $package["require"] ?? [];
    }
  }
  foreach ($packages as $package) {
    foreach (array_keys($package["replace"] ?? []) as $replaced) {
      if (!isset($required[$replaced]) || file_exists("vendor/$replaced") || is_link("vendor/$replaced")) {
        continue;
      }
      foreach ([$replaced, $package["name"]] as $name) {
        if (preg_match("#^[a-z0-9_.-]+/[a-z0-9_.-]+$#", $name) !== 1) {
          fwrite(STDERR, "package name $name is not vendor/name\n");
          exit(1);
        }
      }
      echo "$replaced=", $package["name"], "\n";
    }
  }
')
for link in $links; do
  replaced=${link%%=*}
  by=${link#*=}
  mkdir -p "vendor/${replaced%/*}"
  cp -R "vendor/$by" "vendor/$replaced"
done
php -dphar.readonly=0 /tools/pharynx.phar -i . -c "-p=$work/out/DesignBridge.phar"
php -r 'foreach (new RecursiveIteratorIterator(new Phar($argv[1])) as $f) { if (basename((string) $f) === "plugin.yml") { exit(0); } } fwrite(STDERR, "no plugin.yml in $argv[1]\n"); exit(1);' "$work/out/DesignBridge.phar"
cp "$work/out/DesignBridge.phar" /out/DesignBridge.phar
"""


def _download(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=FETCH_TIMEOUT) as response:
        return response.read()


def fetch_tools(cache: Path = TOOLS_CACHE, download: Callable[[str], bytes] = _download) -> Path:
    """The folder holding pharynx and composer at their pins, each sha256-checked on every use.

    A cached file that fails its pin is fetched again; a fetched one that fails it refuses and is
    never written.
    """
    cache.mkdir(parents=True, exist_ok=True)
    for pin in (PHARYNX, COMPOSER):
        path = cache / pin.file
        if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == pin.sha256:
            continue
        body = download(pin.url)
        if (found := hashlib.sha256(body).hexdigest()) != pin.sha256:
            raise PharError(f"{pin.url} has sha256 {found}, not the pinned {pin.sha256}")
        path.write_bytes(body)
    return cache


def run_args(runtime: str, image: str, name: str, game: Path, tools: Path, out: Path, caps: list[str]) -> list[str]:
    """``run`` arguments, in ``wslc``'s spelling, of the container that builds ``out/DesignBridge.phar`` from ``game``'s tree.

    The game tree and the tools are read-only. Nothing is published. Under docker the container
    runs as the caller's uid, so a host folder it writes into needs no wider mode.
    """
    if not SMOKE_NAME.fullmatch(name):
        raise PharError(f"the build container is named {name!r}, which is not a riftal_smoke_ name")
    user = ["--user", f"{os.getuid()}:{os.getgid()}"] if runtime == "docker" and hasattr(os, "getuid") else []
    return [
        "run", "--rm", "--name", name, *caps, *user,
        "-v", f"{game.as_posix()}:/src:ro", "-v", f"{tools.as_posix()}:/tools:ro", "-v", f"{out.as_posix()}:/out",
        image, "bash", "-c", SCRIPT,
    ]
