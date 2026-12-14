#!/usr/bin/env bash
# Runs one scan over the real tree: `dockerfiles`, `compose`, `ports`, `limits`
# or `reserved`.
#
# The self-test drives this exact script, with no root or prune argument, the
# same way ci.yml calls it below, so discovery, dispatch, every check_
# function and the loop are all exercised by what gates a merge, not by a
# copy of them.
set -euo pipefail

kind="${1:?usage: scan.sh <dockerfiles|compose|ports|limits|reserved> [root] [prune-path]}"
root="${2:-.}"
prune="${3:-$root/.github/ci-fixtures}"
scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

check_dockerfiles() { "$HADOLINT" "$1"; }

# The tree that holds deploy/alpha/ for a compose file under it, and nothing for
# any other file. A relative path with no leading ./ would miss the match, which
# would leave the alpha rules off for that file, so it is given one.
alpha_root() {
  local file="$1"
  case "$file" in /* | ./*) ;; *) file="./$file" ;; esac
  case "$file" in
    */deploy/alpha/*) printf '%s' "${file%%/deploy/alpha/*}" ;;
  esac
}

# The same for deploy/production/.
production_root() {
  local file="$1"
  case "$file" in /* | ./*) ;; *) file="./$file" ;; esac
  case "$file" in
    */deploy/production/*) printf '%s' "${file%%/deploy/production/*}" ;;
  esac
}

# The alpha and production composes refuse a secret that is missing or empty
# with ${NAME:?...}, so config needs a value for each one they name. A
# placeholder, never a real value: nothing here reads a secret, and one in the
# environment is overridden. Every other file gets the caller's environment,
# unchanged.
docker_compose() {
  local file="$1" placeholders=()
  shift
  if [ -n "$(alpha_root "$file")$(production_root "$file")" ]; then
    mapfile -t placeholders < <(
      grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*:?\?' "$file" "${PLACEHOLDER_FILES[@]}" |
        sed -E 's/^[^$]*\$\{([A-Za-z0-9_]+).*/\1=placeholder-not-a-secret/' | sort -u
    )
  fi
  env ${placeholders[@]+"${placeholders[@]}"} docker compose "$@"
}
PLACEHOLDER_FILES=()

check_compose() { docker_compose "$1" -f "$1" config --quiet; }

# Every profile, because `config` drops a service behind a profile nobody
# asked for, and a publish nobody reads passes. A file under deploy/alpha/ also
# gets the alpha port policy and the alpha compose lint, both from this one
# step; the lint reads the file as written, so it runs even when config fails.
# A file under deploy/production/ gets the port policy's production rules and the
# production lint the same way.
check_ports() {
  local root status=0 base
  root="$(production_root "$1")"
  if [ -n "$root" ]; then
    docker_compose "$1" --profile '*' -f "$1" config --format json |
      python3 "$scripts/check_port_policy.py" --production "$1" || status=1
    python3 "$scripts/check_production_compose.py" --root "$root" "$1" || status=1
    # The overlay is always run with the compose.yaml beside it, so the port
    # policy and the limits judge the two as one model too.
    base="$(dirname "$1")/compose.yaml"
    if [ "$(basename "$1")" = feedback.compose.yaml ] && [ -f "$base" ]; then
      PLACEHOLDER_FILES=("$base")
      docker_compose "$1" --profile '*' -f "$base" -f "$1" config --format json |
        python3 "$scripts/check_port_policy.py" --production "$1" || status=1
      PLACEHOLDER_FILES=()
    fi
    return "$status"
  fi
  root="$(alpha_root "$1")"
  if [ -z "$root" ]; then
    docker_compose "$1" --profile '*' -f "$1" config --format json |
      python3 "$scripts/check_port_policy.py" "$1"
    return
  fi
  docker_compose "$1" --profile '*' -f "$1" config --format json |
    python3 "$scripts/check_port_policy.py" --alpha "$1" || status=1
  python3 "$scripts/check_alpha_compose.py" --alpha-root "$root" "$1" || status=1
  return "$status"
}

# Every profile for the same reason: a service behind one runs unbounded the day
# someone enables it.
check_limits() {
  docker_compose "$1" --profile '*' -f "$1" config --format json |
    python3 "$scripts/check_resource_limits.py" "$1"
}

# The dev stack's database name and wipe key (images/README.md, Reserved for the
# dev stack). The file is read as text, so every way of setting either one is
# caught, and only a whole-line comment may name them. A `-` before a name does
# not end the match, which catches ${NAME:-riftal_dev}; a `-` after riftal_dev
# makes it another database's name.
check_reserved() {
  awk '
    /^[ \t]*#/ { next }
    /(^|[^A-Za-z0-9_])(riftal_dev($|[^A-Za-z0-9_-])|RIFTAL_DEV_ENV($|[^A-Za-z0-9_]))/ {
      printf "::error::%s:%d: riftal_dev and RIFTAL_DEV_ENV belong to the dev stack\n", FILENAME, FNR
      bad = 1
    }
    END { exit bad }
  ' "$1"
}

# Drops the dev stacks, named relative to the scanned root, and blank lines.
outside_dev_stacks() {
  local file
  while IFS= read -r file; do
    case "${file#"$root"/}" in
      '' | images/* | designer/stack/*) ;;
      *) printf '%s\n' "$file" ;;
    esac
  done
}

# Command substitution puts discovery's exit status under `set -e`, so a
# discovery that dies stops the scan instead of reading as an empty tree.
# LISTER is how the self-test makes discovery fail on demand.
#
# Every kind lists in LC_ALL=C order, the order list_compose.sh uses, so a log
# from one machine diffs cleanly against a log from another. find(1) alone
# gives directory order, which differs between filesystems and between runs.
#
# HADOLINT has no default. A bare `hadolint` would be a PATH lookup, which on
# the self-hosted runner can find a binary in a directory every job can write,
# instead of the one install-hadolint.sh checked for this job.
case "$kind" in
  dockerfiles) label='Dockerfile(s)/Containerfile(s)'
    : "${HADOLINT:?HADOLINT must name the hadolint binary to run}"
    found="$(find "$root" -path "$root/.git" -prune -o -path "$prune" -prune -o \
      -type f \( -iname Dockerfile -o -iname 'Dockerfile.*' \
        -o -iname '*.Dockerfile' -o -iname Containerfile \
        -o -iname 'Containerfile.*' -o -iname '*.Containerfile' \) -print0 |
      LC_ALL=C sort -z | tr '\0' '\n')" ;;
  compose|ports|limits) label='compose file(s)'
    found="$(bash "${LISTER:-$scripts/list_compose.sh}" "$root" "$prune")" ;;
  reserved) label='compose and env file(s) of no dev stack'
    composes="$(bash "${LISTER:-$scripts/list_compose.sh}" "$root" "$prune")"
    envs="$(find "$root" -path "$root/.git" -prune -o -path "$prune" -prune -o \
      -type f \( -iname '*.env' -o -iname '*.env.*' \) -print)"
    found="$(printf '%s\n' "$composes" "$envs" | outside_dev_stacks | LC_ALL=C sort -u)" ;;
  *) printf 'unknown scan: %s\n' "$kind" >&2; exit 2 ;;
esac

mapfile -t files < <(printf '%s' "$found")
printf 'found %d %s outside the fixtures\n' "${#files[@]}" "$label"
if [ "${#files[@]}" -eq 0 ]; then
  printf 'nothing to check yet in this tree\n'
  exit 0
fi

status=0
for file in "${files[@]}"; do
  printf 'checking %s\n' "$file"
  "check_$kind" "$file" || status=1
done
exit "$status"
