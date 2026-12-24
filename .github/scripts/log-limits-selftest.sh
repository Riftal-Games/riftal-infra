#!/usr/bin/env bash
# Proves the production compose lint refuses a service whose log is not capped
# (riftal-infra#1888). It starts from the good fixture tree, which carries a
# logging: block on every service, and damages one block at a time. It needs
# PyYAML, as the lint does, and no container.
set -uo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixtures="$dir/../ci-fixtures/good/production"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PYTHONDONTWRITEBYTECODE=1
PY="${PYTHON:-python3}"
failures=0
ran=0
expected=10

# $1 label, $2 the lint's finding code or none, $3 the file, $4 a python edit of
# the text s of the file, passed as an argument.
case_() {
  local label="$1" code="$2" file="$3" edit="$4" tree out status
  ran=$((ran + 1))
  tree="$work/$ran"
  mkdir -p "$tree"
  cp -R "$fixtures/." "$tree/"
  "$PY" - "$tree/deploy/production/$file" "$edit" <<'EOF'
import re, sys
path, edit = sys.argv[1], sys.argv[2]
s = open(path).read()
env = {"s": s, "re": re}
exec(edit, env)
open(path, "w").write(env["s"])
EOF
  out="$("$PY" "$dir/check_production_compose.py" --root "$tree" "$tree/deploy/production/$file" 2>&1)"
  status=$?
  if [ "$code" = none ]; then
    if [ "$status" = 0 ]; then printf 'ok    %s\n' "$label"; else printf 'FAIL  %s: refused\n%s\n' "$label" "$out"; failures=$((failures + 1)); fi
  elif [ "$status" = 1 ] && grep -q "$code" <<<"$out"; then
    printf 'ok    %s\n' "$label"
  else
    printf 'FAIL  %s: expected %s, exit %s\n%s\n' "$label" "$code" "$status" "$out"
    failures=$((failures + 1))
  fi
}

drop='s = re.sub(r"    logging:\n(?:      .*\n)+", "", s, count=1)'
for svc in mysql instance backup migrate; do
  case_ "$svc without logging is refused" "PRODUCTION_LOG_LIMITS: services.$svc" compose.yaml \
    "s = re.sub(r'(  $svc:\n(?:(?!  [a-z]+:\n).*\n)*?)    logging:\n(?:      .*\n)+', r'\1', s, count=1)"
done
case_ "the feedback worker without logging is refused" FEEDBACK_LOG_LIMITS feedback.compose.yaml "$drop"
case_ "a driver that keeps no files is refused" PRODUCTION_LOG_LIMITS compose.yaml 's = s.replace("driver: json-file", "driver: none", 1)'
case_ "no max-size is refused" PRODUCTION_LOG_LIMITS compose.yaml 's = s.replace("        max-size: \"20m\"\n", "", 1)'
case_ "no max-file is refused" PRODUCTION_LOG_LIMITS compose.yaml 's = s.replace("        max-file: \"5\"\n", "", 1)'
case_ "a max-size from a variable is refused" PRODUCTION_LOG_LIMITS compose.yaml 's = s.replace("\"20m\"", "\"${LOG_SIZE:-20m}\"", 1)'
case_ "the good tree is clean" none compose.yaml 'pass'

printf '%s of %s cases run\n' "$ran" "$expected"
[ "$ran" = "$expected" ] || failures=$((failures + 1))
if [ "$failures" = 0 ]; then printf 'log limit lint self-test passed\n'; else printf '%s failed\n' "$failures"; exit 1; fi
