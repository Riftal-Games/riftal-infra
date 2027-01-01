#!/usr/bin/env bash
# Self-test for the CI checks.
#
# A check never observed printing anything is decoration. Each rule below gets
# input it must reject and input it must accept, driven through scan.sh itself
# rather than a second copy of its hadolint and `docker compose` calls, and
# part of this file drives scan.sh with no root or prune argument at all, the
# exact way ci.yml invokes it.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURES="$REPO_ROOT/.github/ci-fixtures"
LIST="$REPO_ROOT/.github/scripts/list_compose.sh"
SCAN="$REPO_ROOT/.github/scripts/scan.sh"
# In CI, HADOLINT comes from install-hadolint.sh, and falling back to PATH
# would lint with a binary this job never checked.
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  : "${HADOLINT:?HADOLINT is unset, install-hadolint.sh did not reach this step}"
fi
export HADOLINT="${HADOLINT:-hadolint}"
FAILURES=0
PASSES=0
# Every assertion below must run. A harness that quietly runs fewer and still
# prints its closing line is the exact failure it exists to catch.
EXPECTED_ASSERTIONS=560

rel() { printf '%s' "${1#"$REPO_ROOT"/}"; }
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
section() { printf '\n== %s\n' "$1"; }

# Both of these run the fixture through scan.sh itself, root set to the
# fixture file, so hadolint or `docker compose config` is reached through the
# real check_dockerfiles/check_compose and the real loop, not a second copy
# of the call living only in this file. A file as root works: find(1) tests a
# file argument directly against the same predicates it would apply inside a
# directory.
expect_scan_ok() {
  local kind="$1" file="$2" out status
  out="$(bash "$SCAN" "$kind" "$file" 2>&1)"
  status=$?
  if [ "$status" -eq 0 ] && grep -qF "checking $file" <<<"$out"; then
    pass "$(rel "$file") checks clean through scan.sh $kind"
  else
    fail "expected $(rel "$file") to check clean through scan.sh $kind, exit $status"
    printf '%s\n' "$out"
  fi
}

# The needle is the fixture's own defect. Reject-because-the-tool-is-missing
# is caught by the expect_scan_ok sites above, which go red in that case too.
expect_scan_bad() {
  local kind="$1" file="$2" needle="$3" out status
  out="$(bash "$SCAN" "$kind" "$file" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] && grep -qi "$needle" <<<"$out"; then
    pass "$(rel "$file") rejected through scan.sh $kind, naming $needle"
  else
    fail "expected $(rel "$file") to be rejected through scan.sh $kind naming $needle, exit $status"
    printf '%s\n' "$out"
  fi
}

# ci.yml calls scan.sh with a kind and nothing else: no root, no prune
# argument, both left to scan.sh's own defaults. Every assertion above passes
# an explicit root, so none of them would notice a broken default. This plants
# a file outside .github/ci-fixtures, runs scan.sh exactly the way ci.yml
# does, and checks both properties a wrong root or a wrong prune would break:
# the planted file is discovered, and the fixtures tree, which is bad enough
# to fail every check, is not.
PLANTED_DIR="$REPO_ROOT/.ci-realscan-planted"

expect_real_scan() {
  local kind="$1" fixture="$2" name out status
  name="$(basename "$fixture")"
  mkdir -p "$PLANTED_DIR"
  cp "$fixture" "$PLANTED_DIR/$name"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" "$kind" 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF "checking ./.ci-realscan-planted/$name" <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real $kind invocation finds a planted file and excludes ci-fixtures"
  else
    fail "expected the real $kind invocation (no root, no prune argument) to find the planted file and exclude ci-fixtures, exit $status"
    printf '%s\n' "$out"
  fi
}

# Discovery is a check in its own right. A compose file nothing looks at is
# validated by nothing and reported as success, which reads exactly like clean.
expect_listed() {
  local out
  out="$(bash "$LIST" "$1")"
  if grep -q "/$2\$" <<<"$out"; then
    pass "discovery lists $2"
  else
    fail "expected $2 in the compose list of $(rel "$1")"
    printf '%s\n' "$out"
  fi
}

expect_not_listed() {
  local out
  out="$(bash "$LIST" "$1")"
  if grep -q "/$2\$" <<<"$out"; then
    fail "$2 is not compose and must not be handed to docker compose"
    printf '%s\n' "$out"
  else
    pass "discovery skips $2"
  fi
}

# Dockerfile discovery is by name, so a widened pattern hands hadolint files
# that are not Dockerfiles. HADOLINT=true keeps this case free of hadolint:
# what decides it is the found count and the absence of a checking line, never
# the lint result.
expect_dockerfile_skipped() {
  local dir out status
  dir="$(mktemp -d)"
  printf 'FROM ubuntu:24.04\n' > "$dir/$1"
  out="$(HADOLINT=true bash "$SCAN" dockerfiles "$dir" 2>&1)"
  status=$?
  rm -rf "$dir"
  if [ "$status" -eq 0 ] \
    && grep -qF 'found 0 ' <<<"$out" \
    && ! grep -qF "checking" <<<"$out"; then
    pass "Dockerfile discovery skips $1"
  else
    fail "$1 is not a Dockerfile or Containerfile name and must not be handed to hadolint, exit $status"
    printf '%s\n' "$out"
  fi
}

# Each dotted name form is its own -iname alternative in scan.sh, so each needs
# its own case: dropping one alternative leaves the bare names and every other
# form still found. Each form also needs a spelling only a case-insensitive
# match finds, or narrowing one alternative to -name leaves every case green.
expect_dockerfile_found() {
  local dir out status
  dir="$(mktemp -d)"
  printf 'FROM ubuntu:24.04\n' > "$dir/$1"
  out="$(HADOLINT=true bash "$SCAN" dockerfiles "$dir" 2>&1)"
  status=$?
  rm -rf "$dir"
  if [ "$status" -eq 0 ] \
    && grep -qF 'found 1 ' <<<"$out" \
    && grep -qF "checking $dir/$1" <<<"$out"; then
    pass "Dockerfile discovery finds $1"
  else
    fail "$1 is a Dockerfile or Containerfile name and must be handed to hadolint, exit $status"
    printf '%s\n' "$out"
  fi
}

# Created neither in C order nor its reverse, so neither a filesystem that
# lists by creation time nor one that lists newest first hands find(1) the
# expected order. The expected list is written out rather than computed with
# sort, and it differs from a locale-aware collation: uppercase before
# underscore before lowercase, space before dot, and b.Dockerfile before
# b/Dockerfile.
#
# The scan runs under COLLATING_LOCALE with FAKE_SORT loaded through BASH_ENV,
# so a bare sort in scan.sh folds case and only scan.sh pinning its own
# LC_ALL=C gives the expected list, whichever sort and locales the host has.
# The first check runs the stub the same way the scan does and proves it
# orders the names differently from C, so a stub that stops loading turns the
# order check red instead of letting it pass for the reason C order would.
COLLATING_LOCALE=en_US.UTF-8
FAKE_SORT="$FIXTURES/fake-locale-sort.bash"

expect_dockerfiles_sorted() {
  local dir name out status got want collated sort_err
  dir="$(mktemp -d)"
  sort_err="$(mktemp)"
  mkdir "$dir/b"
  for name in a.Dockerfile b/Dockerfile Dockerfile _.Containerfile dockerfile.dev \
    Z.Dockerfile 'a b.Dockerfile' Containerfile b.Dockerfile; do
    printf 'FROM ubuntu:24.04\n' > "$dir/$name"
  done
  # Bash warns on stderr that it cannot set a locale the host lacks, so stderr
  # is kept apart and shown only if the stub printed nothing.
  collated="$(find "$dir" -type f -print0 \
    | BASH_ENV="$FAKE_SORT" LC_ALL="$COLLATING_LOCALE" bash -c 'sort -z' 2>"$sort_err" \
    | tr '\0' '\n' | sed "s#^$dir/##")"
  out="$(HADOLINT=true BASH_ENV="$FAKE_SORT" LC_ALL="$COLLATING_LOCALE" \
    bash "$SCAN" dockerfiles "$dir" 2>&1)"
  status=$?
  rm -rf "$dir"
  got="$(printf '%s\n' "$out" | sed -n "s#^checking $dir/##p")"
  want="$(printf '%s\n' Containerfile Dockerfile Z.Dockerfile _.Containerfile \
    'a b.Dockerfile' a.Dockerfile b.Dockerfile b/Dockerfile dockerfile.dev)"
  if [ -z "$collated" ]; then
    fail "a bare sort with $(rel "$FAKE_SORT") under $COLLATING_LOCALE printed nothing, so the order check below cannot tell a bare sort from LC_ALL=C sort"
    cat "$sort_err"
  elif [ "$collated" = "$want" ]; then
    fail "a bare sort with $(rel "$FAKE_SORT") under $COLLATING_LOCALE orders the fixture names as C does, so the order check below cannot tell a bare sort from LC_ALL=C sort"
    printf '%s\n' "$collated"
  else
    pass "a bare sort with $(rel "$FAKE_SORT") under $COLLATING_LOCALE orders the fixture names differently from C"
  fi
  rm -f "$sort_err"
  if [ "$status" -eq 0 ] && grep -qF 'found 9 ' <<<"$out" && [ "$got" = "$want" ]; then
    pass "Dockerfile discovery checks files in LC_ALL=C order"
  else
    fail "expected Dockerfile discovery to check its 9 files in LC_ALL=C order, exit $status"
    printf '%s\n' "$out"
  fi
}

# The same accumulator the real "Lint PHP plugins" step runs, against a fixture
# directory instead of images/plugins/. Three implementation rounds on
# ci.yml's PHP lint step each swallowed a real syntax error by way of a
# different shell/CLI exit-status quirk (a bare for-loop with no set -e, an
# -exec {} + batching misdiagnosis, and find -exec {} \; discarding a match's
# own exit status). This runs the exact prescribed pattern so a future edit
# back toward any of those shapes turns this red on the same commit.
run_php_lint_batch() {
  docker run --rm -m 1g --cpus 1 -v "$1:/plugins:ro" php:8.3-cli-alpine sh -c '
    status=0
    for f in /plugins/*.php; do
      php -l "$f" || status=1
    done
    exit "$status"
  '
}

expect_php_lint_clean() {
  local out status
  out="$(run_php_lint_batch "$1" 2>&1)"
  status=$?
  if [ "$status" -eq 0 ]; then
    pass "$(rel "$1") lints clean"
  else
    fail "expected $(rel "$1") to lint clean, php -l batch exited $status"
    printf '%s\n' "$out"
  fi
}

# Two needles, not one: the broken file must be named as a failure, and a
# companion file elsewhere in the batch must still show its own clean result.
# A checker that stops at the first failure, or that only reports the last
# file it happened to run, passes the first needle and fails the second.
expect_php_lint_rejected() {
  local dir="$1" broken="$2" survivor="$3"
  local out status
  out="$(run_php_lint_batch "$dir" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] \
    && grep -q "Errors parsing /plugins/$broken" <<<"$out" \
    && grep -q "No syntax errors detected in /plugins/$survivor" <<<"$out"; then
    pass "$(rel "$dir") rejected at $broken, $survivor still checked"
  else
    fail "expected $(rel "$dir") to fail naming $broken with $survivor still checked, exit $status"
    printf '%s\n' "$out"
  fi
}

# A scan is only as good as its discovery. A discovery that dies must fail the
# scan: reported as an empty tree it goes green over files nothing looked at.
expect_scan_fails() {
  local out status
  out="$(LISTER="${3:-}" bash "$SCAN" "$1" "$2" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ]; then
    pass "scan $1 fails when discovery fails"
  else
    fail "expected scan $1 to fail when discovery fails, exit $status"
    printf '%s\n' "$out"
  fi
}

CLEANUP="$REPO_ROOT/.github/scripts/container-cleanup.sh"

# The needle includes the line number, so a fixture rejected for some other
# line than its one defect does not count.
expect_cleanup() {
  local file="$1" needle="$2" out status
  out="$(bash "$CLEANUP" "$file" 2>&1)"
  status=$?
  if [ -z "$needle" ] && [ "$status" -eq 0 ]; then
    pass "$(rel "$file") passes container-cleanup.sh"
  elif [ -n "$needle" ] && [ "$status" -ne 0 ] && grep -qF "$file:$needle" <<<"$out"; then
    pass "$(rel "$file") rejected by container-cleanup.sh at $needle"
  else
    fail "expected container-cleanup.sh on $(rel "$file") to give '${needle:-a pass}', exit $status"
    printf '%s\n' "$out"
  fi
}

# find(1) lists a directory in no fixed order, so each file opens with a run
# under the other's closing opt-out, and whichever is read second shows
# whether an opt-out carries into the next file.
expect_cleanup_carry() {
  local dir="$FIXTURES/bad/cleanup-optout-carry" out status
  out="$(bash "$CLEANUP" "$dir" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] \
    && grep -qF "$dir/a.sh:1: a container started without --rm" <<<"$out" \
    && grep -qF "$dir/b.sh:1: a container started without --rm" <<<"$out" \
    && grep -qF "$dir/a.sh:2: a container-cleanup opt-out with no container" <<<"$out" \
    && grep -qF "$dir/b.sh:2: a container-cleanup opt-out with no container" <<<"$out"; then
    pass "$(rel "$dir") keeps no opt-out across a file boundary"
  else
    fail "expected container-cleanup.sh on $(rel "$dir") to name both files' run and opt-out, exit $status"
    printf '%s\n' "$out"
  fi
}

# Each file ends on a continued run, so one is read before the other file
# starts and the other before the input ends, in whichever order find(1) gives.
expect_cleanup_eof_continued() {
  local dir="$FIXTURES/bad/cleanup-eof-continued" out status
  out="$(bash "$CLEANUP" "$dir" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] \
    && grep -qF "$dir/a.sh:4: a container started without --rm" <<<"$out" \
    && grep -qF "$dir/b.sh:4: a container started without --rm" <<<"$out"; then
    pass "$(rel "$dir") checks a run still continued when its file ends"
  else
    fail "expected container-cleanup.sh on $(rel "$dir") to name the continued run in both files, exit $status"
    printf '%s\n' "$out"
  fi
}

expect_real_cleanup() {
  local out status
  mkdir -p "$PLANTED_DIR"
  cp "$FIXTURES/bad/cleanup-rm.sh" "$PLANTED_DIR/cleanup-rm.sh"
  out="$(cd "$REPO_ROOT" && bash "$CLEANUP" 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF './.ci-realscan-planted/cleanup-rm.sh:5:' <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real container-cleanup.sh invocation finds a planted file and excludes ci-fixtures"
  else
    fail "expected the real container-cleanup.sh invocation to flag the planted file and skip ci-fixtures, exit $status"
    printf '%s\n' "$out"
  fi
}

INSTALL_HADOLINT="$REPO_ROOT/.github/scripts/install-hadolint.sh"

# A stub stands in for the release asset, served over file:// so no case
# touches the network. sha256sum -c names the file it checked, which is how
# each run's download directory is read back. Every run sees an install(1)
# that refuses a destination outside this scratch directory, so a target that
# drifts to a host-wide path such as /usr/local/bin goes red here instead of
# replacing the runner's own hadolint with the stub.
expect_install_hadolint() {
  local scratch stub good_sha bad_sha want out_a out_b out_c out_d out_e
  local status_c status_d status_e dir_a dir_b dir_c
  scratch="$(mktemp -d)"
  mkdir -p "$scratch/ab" "$scratch/c" "$scratch/d" "$scratch/shim"
  printf '#!/bin/sh\nfor dest; do :; done\ncase "$dest" in %s/*) exec %s "$@" ;; esac\necho "install outside this job: $dest" >&2\nexit 1\n' \
    "$scratch" "$(command -v install)" > "$scratch/shim/install"
  chmod +x "$scratch/shim/install"
  stub="$scratch/hadolint-stub"
  printf '#!/bin/sh\necho stub\n' > "$stub"
  good_sha="$(sha256sum "$stub" | cut -d' ' -f1)"
  bad_sha="0${good_sha#?}"
  [ "$bad_sha" = "$good_sha" ] && bad_sha="1${good_sha#?}"
  run_install() {
    PATH="$scratch/shim:$PATH" RUNNER_TEMP="$scratch/$2" GITHUB_ENV="$scratch/$2.env" RUNNER_TOOL_CACHE="$scratch/tools" \
      HADOLINT_URL="file://$stub" HADOLINT_SHA256="$1" \
      bash "$INSTALL_HADOLINT" 2>&1
  }
  checked_dir() { sed -n 's#^\(.*\)/hadolint: \(OK\|FAILED\)$#\1#;T;p;q' <<<"$1"; }

  out_a="$(run_install "$good_sha" ab)"
  out_b="$(run_install "$good_sha" ab)"
  out_c="$(run_install "$bad_sha" c)"
  status_c=$?
  out_d="$(env -u RUNNER_TEMP PATH="$scratch/shim:$PATH" GITHUB_ENV="$scratch/d.env" \
    HADOLINT_URL="file://$stub" HADOLINT_SHA256="$good_sha" bash "$INSTALL_HADOLINT" 2>&1)"
  status_d=$?
  out_e="$(env -u GITHUB_ENV PATH="$scratch/shim:$PATH" RUNNER_TEMP="$scratch/d" \
    HADOLINT_URL="file://$stub" HADOLINT_SHA256="$good_sha" bash "$INSTALL_HADOLINT" 2>&1)"
  status_e=$?
  dir_a="$(checked_dir "$out_a")"
  dir_b="$(checked_dir "$out_b")"
  dir_c="$(checked_dir "$out_c")"
  want="HADOLINT=$scratch/ab/bin/hadolint"

  if [ -n "$dir_a" ] && [ -n "$dir_b" ] && [ "$dir_a" != "$dir_b" ]; then
    pass "two hadolint installs download into two different directories"
  else
    fail "expected two hadolint installs to download into two different directories, got '$dir_a' and '$dir_b'"
    printf '%s\n%s\n' "$out_a" "$out_b"
  fi
  if [ "${dir_a#"$scratch/ab/hadolint."}" != "$dir_a" ] \
    && [ "${dir_b#"$scratch/ab/hadolint."}" != "$dir_b" ]; then
    pass "both hadolint downloads are in mktemp directories under RUNNER_TEMP"
  else
    fail "expected both hadolint download directories under RUNNER_TEMP, got '$dir_a' and '$dir_b'"
  fi

  if [ "$status_c" -ne 0 ] && [ -n "$dir_c" ]; then
    pass "a wrong hadolint hash fails the install at the checksum"
  else
    fail "expected a wrong hadolint hash to fail at the checksum, exit $status_c"
    printf '%s\n' "$out_c"
  fi
  if [ ! -e "$scratch/c/bin/hadolint" ] && [ ! -s "$scratch/c.env" ]; then
    pass "a wrong hadolint hash installs nothing and sets no HADOLINT"
  else
    fail "a wrong hadolint hash still installed $scratch/c/bin/hadolint or wrote $scratch/c.env"
  fi
  if cmp -s "$stub" "$scratch/ab/bin/hadolint" && [ -x "$scratch/ab/bin/hadolint" ]; then
    pass "a right hadolint hash installs the checked file, executable, at RUNNER_TEMP/bin/hadolint"
  else
    fail "expected a right hadolint hash to install the checked file, executable, at RUNNER_TEMP/bin/hadolint"
    printf '%s\n' "$out_a"
  fi
  if [ "$(grep -cxF "$want" "$scratch/ab.env" 2>/dev/null)" = 2 ] \
    && ! grep -vxF "$want" "$scratch/ab.env" >/dev/null 2>&1; then
    pass "each right-hash install points later steps at RUNNER_TEMP/bin/hadolint through GITHUB_ENV"
  else
    fail "expected GITHUB_ENV to hold exactly two '$want' lines, it holds: $(cat "$scratch/ab.env" 2>/dev/null)"
  fi
  if [ -z "$(find "$scratch/ab" "$scratch/c" -maxdepth 1 -name 'hadolint.*')" ] \
    && [ -n "$dir_a" ] && [ ! -e "$dir_a" ] && [ -n "$dir_c" ] && [ ! -e "$dir_c" ]; then
    pass "every hadolint install, right hash or wrong, removes its download directory"
  else
    fail "expected no hadolint download directory left behind: $(find "$scratch/ab" "$scratch/c" -maxdepth 1 -name 'hadolint.*')"
  fi

  if [ "$status_d" -ne 0 ] && grep -qF RUNNER_TEMP <<<"$out_d" && [ ! -e "$scratch/d.env" ]; then
    pass "with no RUNNER_TEMP, the install refuses instead of picking a shared path"
  else
    fail "expected the install to refuse with no RUNNER_TEMP, exit $status_d"
    printf '%s\n' "$out_d"
  fi
  if [ "$status_e" -ne 0 ] && grep -qF GITHUB_ENV <<<"$out_e" && [ ! -e "$scratch/d/bin" ]; then
    pass "with no GITHUB_ENV, the install refuses before installing a binary no scan would find"
  else
    fail "expected the install to refuse with no GITHUB_ENV before installing, exit $status_e"
    printf '%s\n' "$out_e"
  fi
  rm -rf "$scratch"
}

# A hadolint first on PATH that passes everything stands in for one in a
# directory any job can write. With HADOLINT unset the scan must refuse, not
# lint with it.
expect_scan_needs_hadolint() {
  local shim out status
  shim="$(mktemp -d)"
  printf '#!/bin/sh\necho PATH hadolint ran\n' > "$shim/hadolint"
  chmod +x "$shim/hadolint"
  out="$(env -u HADOLINT PATH="$shim:$PATH" bash "$SCAN" dockerfiles "$FIXTURES/bad/Dockerfile" 2>&1)"
  status=$?
  rm -rf "$shim"
  if [ "$status" -ne 0 ] && grep -qF HADOLINT <<<"$out" \
    && ! grep -qF 'PATH hadolint ran' <<<"$out"; then
    pass "scan.sh dockerfiles with no HADOLINT refuses rather than run hadolint from PATH"
  else
    fail "expected scan.sh dockerfiles with no HADOLINT to refuse without a PATH lookup, exit $status"
    printf '%s\n' "$out"
  fi
}

# Every other dockerfiles case passes the same with a working hadolint on PATH
# as with HADOLINT, so only this one tells the two apart: each prints its own
# marker, and the lint must come from HADOLINT.
expect_scan_runs_hadolint() {
  local scratch out status
  scratch="$(mktemp -d)"
  mkdir -p "$scratch/shim"
  printf '#!/bin/sh\necho PATH hadolint ran\n' > "$scratch/shim/hadolint"
  printf '#!/bin/sh\necho HADOLINT binary ran\n' > "$scratch/checked-hadolint"
  chmod +x "$scratch/shim/hadolint" "$scratch/checked-hadolint"
  out="$(HADOLINT="$scratch/checked-hadolint" PATH="$scratch/shim:$PATH" \
    bash "$SCAN" dockerfiles "$FIXTURES/good/Dockerfile" 2>&1)"
  status=$?
  rm -rf "$scratch"
  if [ "$status" -eq 0 ] && grep -qF 'HADOLINT binary ran' <<<"$out" \
    && ! grep -qF 'PATH hadolint ran' <<<"$out"; then
    pass "scan.sh dockerfiles lints with the HADOLINT binary, not a hadolint on PATH"
  else
    fail "expected scan.sh dockerfiles to run HADOLINT and never the hadolint on PATH, exit $status"
    printf '%s\n' "$out"
  fi
}

section "hadolint install, per-job, gated on the hash, found by the scans through HADOLINT"
expect_install_hadolint
expect_scan_needs_hadolint
expect_scan_runs_hadolint

section "container cleanup takes the anonymous volumes with every container"
expect_cleanup "$FIXTURES/good/cleanup.sh" ""
expect_cleanup "$FIXTURES/bad/cleanup-rm.sh" "5: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-run.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-create.sh" "4: a container created without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-container-create.sh" "4: a container created without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-dollar.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-dollar-quoted.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-dollar-twice.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-brace.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-brace-quoted.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-semicolon.sh" "4: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-and.sh" "4: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-or.sh" "4: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-pipe.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-background.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-nosep.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-eol.sh" "4: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-quoted-comment.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-argcount.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-reason.sh" "4: a container-cleanup line that is not keep <reason>"
expect_cleanup "$FIXTURES/bad/cleanup-optout-keepword.sh" "4: a container-cleanup line that is not keep <reason>"
expect_cleanup "$FIXTURES/bad/cleanup-optout-notkeep.sh" "4: a container-cleanup line that is not keep <reason>"
expect_cleanup "$FIXTURES/bad/cleanup-optout-nospace.sh" "4: a container-cleanup line that is not keep <reason>"
expect_cleanup "$FIXTURES/bad/cleanup-optout-eof.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-twice.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-comment.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-comment.sh" "6: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-command.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-command.sh" "6: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-sameline.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-sameline.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-two-commands.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-rm.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-rm.sh" "5: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-optout-after-rm.sh" "4: a container-cleanup opt-out with no container under it to keep"
expect_cleanup "$FIXTURES/bad/cleanup-optout-after-rm.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-inline.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-optout-unspaced.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-continued-hash.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment-tab.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment-unspaced.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment-rm.sh" "4: a container removed without -v"
expect_cleanup "$FIXTURES/bad/cleanup-comment-paren.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment-twice.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-comment-continued.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-continued-comment.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-length.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-strip.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-single.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-escaped.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-blank.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-subshell.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-multiline.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-continued.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-heredoc.sh" "7: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-apostrophe.sh" "7: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-apostrophe-quoted.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-dquote-in-single.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-url.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-dquote.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-ansi.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-in-flag.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-comment-run.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-in-word.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-in-word.sh" "6: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-hash-in-word.sh" "7: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-image-rm.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "6: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "7: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "8: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "9: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "10: a container created without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-after-image.sh" "11: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "4: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "5: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "6: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "7: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "8: a container started without --rm"
expect_cleanup "$FIXTURES/bad/cleanup-rm-quoted-value.sh" "9: a container started without --rm"
expect_cleanup_carry
expect_cleanup_eof_continued
expect_real_cleanup

section "hadolint, through scan.sh's own check_dockerfiles"
expect_scan_ok dockerfiles "$FIXTURES/good/Dockerfile"
expect_scan_bad dockerfiles "$FIXTURES/bad/Dockerfile" DL3007

section "hadolint reaches Containerfile, not only Dockerfile"
expect_scan_ok dockerfiles "$FIXTURES/good/Containerfile"
expect_scan_bad dockerfiles "$FIXTURES/bad/Containerfile" DL3007

section "hadolint reaches a name in any case"
expect_scan_bad dockerfiles "$FIXTURES/bad/lowercase/dockerfile" DL3007
expect_scan_bad dockerfiles "$FIXTURES/bad/lowercase/containerfile" DL3007

section "Dockerfile discovery, every dotted name form found, near misses skipped"
expect_dockerfile_found Dockerfile.dev
expect_dockerfile_found app.Dockerfile
expect_dockerfile_found Containerfile.dev
expect_dockerfile_found app.Containerfile
expect_dockerfile_found dockerfile.dev
expect_dockerfile_found app.dockerfile
expect_dockerfile_found containerfile.dev
expect_dockerfile_found app.CONTAINERFILE
expect_dockerfile_found dockerfile
expect_dockerfile_skipped MyDockerfile
expect_dockerfile_skipped Dockerfile_old
expect_dockerfile_found containerfile
expect_dockerfile_skipped AppContainerfile
expect_dockerfile_skipped Containerfile_old

section "Dockerfile discovery reports in LC_ALL=C order, as compose discovery does"
expect_dockerfiles_sorted

section "compose discovery, by content and not by filename"
expect_listed "$FIXTURES/good" compose.yaml
expect_listed "$FIXTURES/good" stack.yaml
expect_not_listed "$FIXTURES/good" rollout.yml
expect_listed "$FIXTURES/good" uppercase-extension.YAML
expect_listed "$FIXTURES/good" uppercase-extension.YML

section "compose validation, through scan.sh's own check_compose"
expect_scan_ok compose "$FIXTURES/good/compose.yaml"
expect_scan_ok compose "$FIXTURES/good/stack.yaml"
expect_scan_ok compose "$FIXTURES/good/uppercase-extension.YAML"
expect_scan_bad compose "$FIXTURES/bad/schema.compose.yaml" ports
expect_scan_bad compose "$FIXTURES/bad/unparseable.compose.yml" yaml

# Exactly count findings, every one of them code. A fixture that also trips a
# second rule stays red with its own rule deleted, so it would pin nothing.
expect_ports_bad() {
  local file="$1" code="$2" count="$3" out status
  out="$(bash "$SCAN" ports "$file" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] \
    && [ "$(printf '%s\n' "$out" | grep -c ": $code: ")" = "$count" ] \
    && grep -qxF "$count finding(s) in $file" <<<"$out"; then
    pass "$(rel "$file") rejected through scan.sh ports with $count $code and nothing else"
  else
    fail "expected scan.sh ports to reject $(rel "$file") with exactly $count $code, exit $status"
    printf '%s\n' "$out"
  fi
}

# A clean tree passes too, so this cannot fail on a rule. It pins the
# no-argument invocation ci.yml uses: a planted file found, ci-fixtures left
# out, and the real compose files clean under the policy.
expect_real_ports_clean() {
  local out status
  mkdir -p "$PLANTED_DIR"
  cp "$FIXTURES/good/ports.compose.yaml" "$PLANTED_DIR/ports.compose.yaml"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" ports 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -eq 0 ] \
    && grep -qF 'checking ./.ci-realscan-planted/ports.compose.yaml' <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real ports invocation finds a planted file, excludes ci-fixtures and passes the real tree"
  else
    fail "expected the real ports invocation to pass, find the planted file and exclude ci-fixtures, exit $status"
    printf '%s\n' "$out"
  fi
}

section "port policy, through scan.sh's own check_ports"
expect_scan_ok ports "$FIXTURES/good/ports.compose.yaml"
expect_ports_bad "$FIXTURES/bad/ports-tcp.compose.yaml" BEDROCK_TCP_PUBLISH 1
expect_ports_bad "$FIXTURES/bad/ports-wide-bind.compose.yaml" LOOPBACK_BIND_REQUIRED 2
expect_ports_bad "$FIXTURES/bad/ports-network-mode.compose.yaml" HOST_NETWORK_MODE 1
expect_real_ports_clean

# Exactly count findings per code, and exactly total in all. A fixture that
# also trips a second rule stays red with its own rule deleted.
expect_limits_bad() {
  local file="$1" code="$2" count="$3" total="$4" out status
  out="$(bash "$SCAN" limits "$file" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ]     && [ "$(printf '%s
' "$out" | grep -c ": $code: ")" = "$count" ]     && printf '%s
' "$out" | grep -qxF "$total finding(s) in $file"; then
    pass "$(rel "$file") rejected through scan.sh limits with $count $code, $total finding(s) in all"
  else
    fail "expected scan.sh limits to reject $(rel "$file") with $count $code and $total finding(s), exit $status"
    printf '%s
' "$out"
  fi
}

# The invocation ci.yml uses, root and all. images/compose.yaml is the file the
# check exists for, so the scan must reach it and find it clean.
expect_real_limits_clean() {
  local out status
  out="$(cd "$REPO_ROOT" && bash "$SCAN" limits images 2>&1)"
  status=$?
  if [ "$status" -eq 0 ]     && printf '%s' "$out" | grep -qxF 'checking images/compose.yaml'     && printf '%s' "$out" | grep -qxF '0 finding(s) in images/compose.yaml'; then
    pass "the real limits invocation reaches images/compose.yaml and finds every long-running service bounded"
  else
    fail "expected the real limits invocation to check images/compose.yaml clean, exit $status"
    printf '%s
' "$out"
  fi
}

section "resource limits, through scan.sh's own check_limits"
expect_scan_ok limits "$FIXTURES/good/limits.compose.yaml"
expect_limits_bad "$FIXTURES/bad/limits-no-memory.compose.yaml" MEMORY_LIMIT_MISSING 1 1
expect_limits_bad "$FIXTURES/bad/limits-no-cpus.compose.yaml" CPU_LIMIT_MISSING 1 1
expect_limits_bad "$FIXTURES/bad/limits-profile.compose.yaml" MEMORY_LIMIT_MISSING 1 2
expect_limits_bad "$FIXTURES/bad/limits-zero.compose.yaml" CPU_LIMIT_MISSING 1 2
expect_real_limits_clean

# One alpha tree, good/alpha, is the whole fixture set for the alpha rules. A
# case copies it, runs one mutation inside the copy and expects exactly the
# finding codes it names, one finding each, from both tools scan.sh ports runs
# on a file under deploy/alpha/. Codes in a case that names several are a
# mutation that trips each of them and nothing else. A case that names none
# expects a clean pass.
#
# A mutation that changes nothing is a failed case, because it would pass for
# the wrong reason.
ALPHA_GOOD="$FIXTURES/good/alpha"
ALPHA_COMPOSE=deploy/alpha/compose.yaml

# add_after <file> <service> <anchor> <text> puts text after the first line of
# the service's block that matches anchor, \n for a line break. An empty service
# reads the whole file. It fails when no line matched.
add_after() {
  awk -v service="$2" -v anchor="$3" -v text="$4" '
    /^[^ ]/ { inside = (service == "") }
    /^  [^ ]/ { inside = (service == "" || $0 == "  " service ":") }
    { print }
    inside && !done && $0 ~ anchor { print text; done = 1 }
    END { if (!done) exit 3 }
  ' "$1" > "$1.new" && mv "$1.new" "$1"
}

# add_definition <id> <tag> writes a second instance definition.
add_definition() {
  mkdir -p "instances/$1"
  printf 'riftal/pocketmine-mp:%s\n' "$2" > "instances/$1/image"
  cp instances/mines/instance.env "instances/$1/instance.env"
}

# The state of a serial rollout: a second instance on N-1 beside the first on N.
add_second_instance() {
  add_definition mines-b 2026.11.11-z
  add_after "$ALPHA_COMPOSE" "" '^volumes:' '  riftal-world-b:\n    external: true'
  add_after "$ALPHA_COMPOSE" backup '^      - riftal-world:/worlds' \
    '      - riftal-world-b:/worlds/riftal-world-b:ro'
  cat >> "$ALPHA_COMPOSE" <<'SECOND'

  instance-b:
    image: riftal/pocketmine-mp:2026.11.11-z
    env_file:
      - ../../instances/mines-b/instance.env
    restart: on-failure
    volumes:
      - riftal-world-b:/data
      - riftal-capture:/capture:ro
SECOND
}

add_third_tag() {
  add_definition mines-b 2026.11.11-z
  add_definition mines-c 2026.11.10-y
}

add_unreferenced_unreadable_definition() {
  add_second_instance
  add_definition mines-c latest
}

# backup on the release image's repository, under the spelling given or the
# bare one, with the command and the mount that image's rules would have
# refused.
put_backup_on_release_image() {
  sed -i "/^  backup:/,/^  migrate:/s#riftal/backup:2026.11.12-a#${1:-riftal/pocketmine-mp:2026.11.12-a}#" "$ALPHA_COMPOSE"
  add_after "$ALPHA_COMPOSE" backup '^    image:' '    command: ["sleep", "infinity"]'
  add_after "$ALPHA_COMPOSE" backup '^      - riftal-backups' '      - /srv/boot:/opt/riftal:ro'
}

# set_mysql_image <image> replaces the mysql service's image: line.
set_mysql_image() {
  sed -i "/^  mysql:/,/^  instance:/s#^    image: .*#    image: $1#" "$ALPHA_COMPOSE"
}

# The release image spelled docker.io/riftal/pocketmine-mp in its definition and
# in the instance, which backup then names bare.
spell_release_image_with_registry() {
  sed -i 's#^riftal/#docker.io/riftal/#' instances/mines/image
  sed -i '/^  instance:/,/^  backup:/s#image: riftal/pocketmine-mp#image: docker.io/riftal/pocketmine-mp#' "$ALPHA_COMPOSE"
  put_backup_on_release_image
}

add_second_publisher() {
  add_second_instance
  add_after "$ALPHA_COMPOSE" instance-b '^    image:' \
    '    ports:\n      - "127.0.0.1:19132:19132/udp"\n      - "127.0.0.1:19132:19132/tcp"\n      - "127.0.0.1:19140-19160:19140-19160/udp"'
}

# An env_file that is no instances/<id>/instance.env.
point_at_stray_env() {
  cp instances/mines/instance.env deploy/alpha/stray.env
  sed -i 's#../../instances/mines/instance.env#stray.env#' "$ALPHA_COMPOSE"
}

# add_top_level <file> <text> appends a top-level block after services:.
add_top_level() {
  printf '\n%b\n' "$2" >> "$1"
}

add_include() {
  printf 'services:\n  extra:\n    image: riftal/pocketmine-mp:2026.11.12-a\n' > deploy/alpha/extra.yaml
  sed -i '1i include:\n  - extra.yaml\n' "$ALPHA_COMPOSE"
}

add_second_env_file() {
  printf 'EXTRA=1\n' > deploy/alpha/extra.env
  add_after "$ALPHA_COMPOSE" instance '^      - ../../instances/mines/instance.env' '      - extra.env'
}

list_environment() {
  sed -i '/^  instance:/,/^  backup:/s/^      \(RIFTAL_DB_PASSWORD_ACCOUNTS\): /      - \1=/' "$ALPHA_COMPOSE"
}

list_environment_with_zones() {
  list_environment
  add_after "$ALPHA_COMPOSE" instance '^    environment:' '      - RIFTAL_LEVEL_ZONES=mine_a'
}

add_config_target() {
  add_top_level "$ALPHA_COMPOSE" 'configs:\n  boot:\n    content: boot'
  add_after "$ALPHA_COMPOSE" instance '^    restart:' \
    "    configs:\n      - source: boot\n        target: $1"
}

add_secret_target() {
  add_top_level "$ALPHA_COMPOSE" 'secrets:\n  boot:\n    environment: BOOT_SECRET'
  add_after "$ALPHA_COMPOSE" instance '^    restart:' \
    "    secrets:\n      - source: boot\n        target: $1"
}

alpha_case() {
  local codes="$1"
  shift
  tree_case alpha "$ALPHA_GOOD" "$ALPHA_COMPOSE" "$codes" "$@"
}

# tree_case <label> <good tree> <compose path> <codes> <mutation...> is the case
# every tree of fixtures runs: copy the tree, mutate the copy, scan its compose.
tree_case() {
  local label="$1" good="$2" compose="$3" codes="$4" tree out status got want expected_status
  shift 4
  tree="$(mktemp -d)"
  cp -R "$good/." "$tree/"
  if ! (cd "$tree" && "$@") || diff -rq "$good" "$tree" > /dev/null; then
    fail "the mutation '$*' did not change the $label tree"
    rm -rf "$tree"
    return
  fi
  out="$(bash "$SCAN" ports "$tree/$compose" 2>&1)"
  status=$?
  got="$(printf '%s\n' "$out" \
    | sed -nE 's/^::error file=[^:]*::[^:]*: ([A-Z][A-Z0-9_]+): .*/\1/p' | sort | tr '\n' ' ')"
  want="$(printf '%s\n' $codes | sed '/^$/d' | sort | tr '\n' ' ')"
  rm -rf "$tree"
  if [ -n "$codes" ]; then
    [ "$status" -ne 0 ]
  else
    [ "$status" -eq 0 ]
  fi
  expected_status=$?
  if [ "$got" = "$want" ] && [ "$expected_status" -eq 0 ]; then
    pass "$label tree changed by '$*' gives ${want:-no finding}"
  else
    fail "expected $label tree changed by '$*' to give '${want:-no finding}', got '${got:-no finding}', exit $status"
    printf '%s\n' "$out"
  fi
}

# Outside deploy/alpha/ the alpha rules do not apply, and neither do the
# placeholders: spec 016's production compose, where only the instance publishes, is
# not judged by them, and a file that reads a secret it does not get fails
# `docker compose config`, on its missing secret.
expect_alpha_scope() {
  local tree out status
  tree="$(mktemp -d)"
  cp -R "$ALPHA_GOOD/." "$tree/"
  mkdir -p "$tree/deploy/other"
  mv "$tree/$ALPHA_COMPOSE" "$tree/deploy/other/compose.yaml"
  sed -i 's/--xbox-auth=true/--xbox-auth=false/' "$tree/instances/mines/instance.env"
  # 19132/tcp is the NetherNet signaling publish, which only the alpha and
  # production publishers may declare. Anywhere else it is BEDROCK_TCP_PUBLISH.
  sed -i '/:19132\/tcp"/d' "$tree/deploy/other/compose.yaml"
  out="$(bash "$SCAN" ports "$tree/deploy/other/compose.yaml" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] && grep -qF 'required variable' <<<"$out"; then
    pass "a compose outside deploy/alpha/ gets no secret placeholder"
  else
    fail "expected a compose outside deploy/alpha/ to fail on its missing secret, exit $status"
    printf '%s\n' "$out"
  fi
  out="$(MYSQL_ROOT_PASSWORD=x RIFTAL_DB_PASSWORD_ACCOUNTS=x RIFTAL_DB_PASSWORD_BACKUP=x \
    bash "$SCAN" ports "$tree/deploy/other/compose.yaml" 2>&1)"
  status=$?
  rm -rf "$tree"
  if [ "$status" -eq 0 ] && ! grep -qF ALPHA_ <<<"$out" \
    && grep -qxF "0 finding(s) in $tree/deploy/other/compose.yaml" <<<"$out"; then
    pass "a compose outside deploy/alpha/ is not judged by the alpha rules"
  else
    fail "expected a compose outside deploy/alpha/ to pass the port policy unjudged, exit $status"
    printf '%s\n' "$out"
  fi
}

# The no-argument invocation ci.yml uses reaches deploy/alpha/ under the root
# it scans, and judges what it finds there.
expect_real_alpha() {
  local out status
  mkdir -p "$PLANTED_DIR"
  cp -R "$ALPHA_GOOD/." "$PLANTED_DIR/"
  sed 's/--xbox-auth=true/--xbox-auth=false/' "$ALPHA_GOOD/instances/mines/instance.env" \
    > "$PLANTED_DIR/instances/mines/instance.env"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" ports 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF 'checking ./.ci-realscan-planted/deploy/alpha/compose.yaml' <<<"$out" \
    && grep -qF ': ALPHA_PUBLISH_XBOX_AUTH: ' <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real ports invocation judges a planted deploy/alpha/ compose"
  else
    fail "expected the real ports invocation to reject a planted deploy/alpha/ compose, exit $status"
    printf '%s\n' "$out"
  fi
}

section "alpha compose, the good tree and a serial rollout on N and N-1"
expect_scan_ok compose "$ALPHA_GOOD/$ALPHA_COMPOSE"
expect_scan_ok ports "$ALPHA_GOOD/$ALPHA_COMPOSE"
alpha_case "" add_second_instance
alpha_case "" list_environment
alpha_case "" sed -i '/^    env_file:$/{N;s#\n      - # #}' "$ALPHA_COMPOSE"
expect_alpha_scope
expect_real_alpha

# expect_real_alpha_file <name> <content> <needle> plants one file under
# deploy/alpha/ of the tree the no-argument scan reads, whatever it holds, and
# expects the scan to list it, check it and fail with the needle in its output.
expect_real_alpha_file() {
  local name="$1" content="$2" needle="$3" out status
  mkdir -p "$PLANTED_DIR/deploy/alpha"
  printf '%b' "$content" > "$PLANTED_DIR/deploy/alpha/$name"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" ports 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF "checking ./.ci-realscan-planted/deploy/alpha/$name" <<<"$out" \
    && grep -qF "$needle" <<<"$out"; then
    pass "the real ports invocation checks a planted deploy/alpha/$name and fails with '$needle'"
  else
    fail "expected the real ports invocation to check a planted deploy/alpha/$name and fail with '$needle', exit $status"
    printf '%s\n' "$out"
  fi
}

section "alpha port policy, a publishing service authenticates its own players"
alpha_case ALPHA_PUBLISH_XBOX_AUTH sed -i 's/--xbox-auth=true/--xbox-auth=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_XBOX_AUTH sed -i 's/ --xbox-auth=true//' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_XBOX_AUTH sed -i 's/--xbox-auth=true/--xbox-auth=true --xbox-auth=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_CRASH_UPLOAD sed -i 's/--auto-report.enabled=0/--auto-report.enabled=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_CRASH_UPLOAD sed -i 's/ --auto-report.enabled=0//' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_XBOX_AUTH sed -i 's/--xbox-auth=true/--xbox-auth=true --xbox-auth=true/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_CRASH_UPLOAD sed -i 's/--auto-report.enabled=0/--auto-report.enabled=0 --auto-report.enabled=0/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_USAGE_REPORT sed -i 's/--anonymous-statistics.enabled=0/--anonymous-statistics.enabled=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_USAGE_REPORT sed -i 's/ --anonymous-statistics.enabled=0//' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_USAGE_REPORT sed -i 's/--anonymous-statistics.enabled=0/--anonymous-statistics.enabled=0 --anonymous-statistics.enabled=0/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_IPV6 sed -i 's/--enable-ipv6=0/--enable-ipv6=0 --enable-ipv6=0/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=nethernet,raknet --transport.name=nethernet,raknet/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_IPV6 sed -i 's/ --enable-ipv6=0//' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_IPV6 sed -i 's/--enable-ipv6=0/--enable-ipv6=1/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/ --transport.name=nethernet,raknet//' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=raknet/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=nethernet/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=raknet,nethernet/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=nethernet,raknet,webrtc/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_VERIFY_XUID sed -i '/^POCKETMINE_ARGS=/s/$/ --player.verify-xuid=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_DEV_BOTS sed -i '/^POCKETMINE_ARGS=/s/$/ --riftal-dev-bots=on/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_ICE sed -i '/^RIFTAL_NETHERNET_ICE_PORTS=/d' instances/mines/instance.env
alpha_case "" sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/;s/ICE_UDP_MUX=true/ICE_UDP_MUX=false/;s/--max-players=30/--max-players=21/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_CAP sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/;s/ICE_UDP_MUX=true/ICE_UDP_MUX=false/' instances/mines/instance.env
alpha_case ALPHA_PUBLISH_ADVERTISE add_after instances/mines/instance.env "" '^POCKETMINE_ARGS=' 'RIFTAL_NETHERNET_ADVERTISE=203.0.113.10'
alpha_case "ALPHA_PUBLISH_DEV_BOTS ALPHA_RELEASE_COMMAND" add_after "$ALPHA_COMPOSE" instance '^    image:' '    command: ["--riftal-dev-bots=on"]'
alpha_case ALPHA_PUBLISH_DEV_ENV add_after "$ALPHA_COMPOSE" instance '^    environment:' '      RIFTAL_DEV_ENV: "1"'
alpha_case ALPHA_MULTIPLE_PUBLISHERS add_second_publisher
alpha_case LOOPBACK_BIND_REQUIRED sed -i '/:19132\/udp/s/ALPHA_BIND:-127.0.0.1/ALPHA_BIND:-0.0.0.0/' "$ALPHA_COMPOSE"
alpha_case LOOPBACK_BIND_REQUIRED sed -i '/:19132\/tcp/s/ALPHA_BIND:-127.0.0.1/ALPHA_BIND:-0.0.0.0/' "$ALPHA_COMPOSE"
alpha_case LOOPBACK_BIND_REQUIRED sed -i '/:19132\/tcp/s/\${ALPHA_BIND:-127.0.0.1}://' "$ALPHA_COMPOSE"
alpha_case "ALPHA_PUBLISH_PORT BEDROCK_TCP_PUBLISH" add_after "$ALPHA_COMPOSE" instance '19132:19132/tcp"' '      - "${ALPHA_BIND:-127.0.0.1}:19133:19132"'
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:7551:7551/udp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:19133:19133/udp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:19133:19132/udp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:7551:7551#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:19132-19133:19132-19133/udp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i '/:19132\/udp/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i '/:19132\/tcp/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i '/:19140-19160/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#19140-19160#19140-19159#g' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#19140-19160#19140-19161#g' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#19140-19160:19140-19160/udp#19140-19160:19140-19160/tcp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#19140-19160:19140-19160#19150-19170:19140-19160#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/tcp#:7551:7551/tcp#' "$ALPHA_COMPOSE"
alpha_case ALPHA_PUBLISH_PORT add_after "$ALPHA_COMPOSE" instance '19132:19132/tcp"' '      - "${ALPHA_BIND:-127.0.0.1}:7551:7551/udp"'
alpha_case ALPHA_PUBLISH_PORT add_after "$ALPHA_COMPOSE" instance '19132:19132/tcp"' '      - "${ALPHA_BIND:-127.0.0.1}:19134:19134/udp"'

section "alpha lint, ADR 043 items 3 and 4 on the release-image service"
alpha_case ALPHA_RELEASE_COMMAND add_after "$ALPHA_COMPOSE" instance '^    image:' '    command: ["start"]'
alpha_case ALPHA_RELEASE_ENTRYPOINT add_after "$ALPHA_COMPOSE" instance '^    image:' '    entrypoint: ["start"]'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - /srv/boot:/opt/riftal/boot:ro'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - /srv/levels:/etc/riftal/levels:ro'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - /srv/opt:/opt:ro'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - type: bind\n        source: /srv/boot\n        target: /opt/riftal/boot/'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^    restart:' '    tmpfs:\n      - /opt/riftal/boot'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^    restart:' '    tmpfs: /opt'
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_config_target /etc/riftal/levels
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_secret_target /opt/riftal/boot
alpha_case ALPHA_RELEASE_MOUNT_RESERVED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - /srv/boot://opt/riftal:ro'
alpha_case ALPHA_BACKUP_MISSING_RO_MOUNT sed -i -e 's#riftal-world:/data#riftal-world://data#' -e '/riftal-world:\/worlds\/riftal-world:ro/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_RELEASE_VOLUMES_FROM add_after "$ALPHA_COMPOSE" instance '^    restart:' '    volumes_from:\n      - backup'
alpha_case ALPHA_RELEASE_ENV_FILE_EXTRA add_second_env_file
alpha_case ALPHA_RELEASE_ENV_ZONES add_after "$ALPHA_COMPOSE" instance '^    environment:' '      RIFTAL_LEVEL_ZONES: mine_a'
alpha_case ALPHA_RELEASE_ENV_ZONES list_environment_with_zones
alpha_case ALPHA_RELEASE_ENV_ARGS add_after "$ALPHA_COMPOSE" instance '^    environment:' '      POCKETMINE_ARGS: --level-name=mine_a --xbox-auth=true --auto-report.enabled=0 --anonymous-statistics.enabled=0 --enable-ipv6=0 --transport.name=nethernet,raknet'
alpha_case ALPHA_RELEASE_TAG_MISMATCH sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/pocketmine-mp:2026.11.12-b#' "$ALPHA_COMPOSE"
alpha_case ALPHA_RELEASE_NO_DEFINITION point_at_stray_env
alpha_case ALPHA_OPS_ON_RELEASE_IMAGE put_backup_on_release_image
alpha_case ALPHA_OPS_ON_RELEASE_IMAGE put_backup_on_release_image docker.io/riftal/pocketmine-mp:2026.11.12-a
alpha_case ALPHA_OPS_ON_RELEASE_IMAGE put_backup_on_release_image index.docker.io/riftal/pocketmine-mp:2026.11.12-a
alpha_case ALPHA_OPS_ON_RELEASE_IMAGE spell_release_image_with_registry
alpha_case ALPHA_OPS_ON_RELEASE_IMAGE set_mysql_image docker.io/riftal/pocketmine-mp@sha256:0000000000000000000000000000000000000000000000000000000000000000
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE set_mysql_image '${M:-riftal/pocketmine-mp:2026.11.12-a}'
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE set_mysql_image sha256:1111111111111111111111111111111111111111111111111111111111111111
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE set_mysql_image sha256:0123456789
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE sed -i '/^  mysql:/,/^  instance:/{/^    image:/d}' "$ALPHA_COMPOSE"
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE set_mysql_image mysql
alpha_case ALPHA_MYSQL_IMAGE_UNREADABLE set_mysql_image mysql:latest

section "alpha lint, ADR 045 item 4 on tags, capture, backup and volumes"
alpha_case ALPHA_BACKUP_MIGRATE_TAG_DIFFER sed -i '/^  backup:/,/^  migrate:/s#riftal/backup:2026.11.12-a#riftal/backup:2026.11.12-b#' "$ALPHA_COMPOSE"
alpha_case ALPHA_RELEASE_TAG_UNNAMED sed -i 's#riftal/backup:2026.11.12-a#riftal/backup:2026.11.12-b#' "$ALPHA_COMPOSE"
alpha_case ALPHA_TOO_MANY_TAGS add_third_tag
alpha_case ALPHA_CAPTURE_MISSING_RO sed -i '/riftal-capture:\/capture:ro/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_CAPTURE_RELEASE_RW sed -i 's#riftal-capture:/capture:ro#riftal-capture:/capture#' "$ALPHA_COMPOSE"
alpha_case ALPHA_CAPTURE_RW_NOT_BACKUP add_after "$ALPHA_COMPOSE" migrate '^    profiles:' '    volumes:\n      - riftal-capture:/capture'
alpha_case ALPHA_BACKUP_MISSING_RO_MOUNT sed -i '/riftal-world:\/worlds\/riftal-world:ro/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_BACKUP_MISSING_RO_MOUNT sed -i 's#\(/worlds/riftal-world\):ro#\1#' "$ALPHA_COMPOSE"
alpha_case ALPHA_BUILD_KEY add_after "$ALPHA_COMPOSE" backup '^    image:' '    build: ./backup'
alpha_case ALPHA_RELATIVE_BIND add_after "$ALPHA_COMPOSE" backup '^      - riftal-backups' '      - ../../deploy:/deploy:ro'
alpha_case ALPHA_RELATIVE_BIND add_after "$ALPHA_COMPOSE" backup '^      - riftal-backups' '      - type: bind\n        source: ./scripts\n        target: /scripts'
alpha_case ALPHA_DATA_VOLUME_NOT_EXTERNAL sed -i '/^  riftal-world:$/{n;s/.*/    driver: local/}' "$ALPHA_COMPOSE"

section "alpha lint, the three rules ADR 045 leaves to it"
alpha_case ALPHA_RESTART_NOT_ON_FAILURE sed -i 's/restart: on-failure/restart: always/' "$ALPHA_COMPOSE"
alpha_case ALPHA_RESTART_NOT_ON_FAILURE sed -i '/restart: on-failure/d' "$ALPHA_COMPOSE"
alpha_case ALPHA_RELEASE_HEALTHCHECK add_after "$ALPHA_COMPOSE" instance '^    restart:' '    healthcheck:\n      disable: true'
alpha_case ALPHA_RELEASE_BOOT_STARTS add_after "$ALPHA_COMPOSE" instance '^    environment:' '      RIFTAL_BOOT_STARTS: /tmp/starts'
alpha_case ALPHA_RELEASE_BOOT_STARTS add_after instances/mines/instance.env "" '^POCKETMINE_ARGS=' 'RIFTAL_BOOT_STARTS=/tmp/starts'

section "alpha lint, the names only a dev plugin reads"
for name in DESIGNBRIDGE_TOKEN RIFTAL_CLIENT_PILOT; do
  alpha_case ALPHA_DEV_NAME add_after "$ALPHA_COMPOSE" instance '^    environment:' "      $name: \"1\""
  alpha_case ALPHA_DEV_NAME add_after instances/mines/instance.env "" '^POCKETMINE_ARGS=' "$name=1"
done

section "alpha lint, what it cannot read it refuses"
alpha_case ALPHA_EXTENDS add_after "$ALPHA_COMPOSE" instance '^    restart:' '    extends:\n      service: backup'
alpha_case ALPHA_INCLUDE add_include
alpha_case ALPHA_SERVICE_MISSING sed -i '/^  migrate:/,$d' "$ALPHA_COMPOSE"
alpha_case ALPHA_IMAGE_TAG_UNREADABLE sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/pocketmine-mp:latest#' "$ALPHA_COMPOSE"
alpha_case "ALPHA_DEFINITION_IMAGE_UNREADABLE ALPHA_RELEASE_TAG_UNNAMED" sed -i 's#:.*#:latest#' instances/mines/image
alpha_case ALPHA_DEFINITION_IMAGE_UNREADABLE add_unreferenced_unreadable_definition
alpha_case ALPHA_MOUNT_INTERPOLATED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - riftal-data:${T:-/opt/riftal/boot}'
alpha_case ALPHA_MOUNT_INTERPOLATED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - ${S:-/srv}:/srv/boot:ro'
alpha_case ALPHA_MOUNT_INTERPOLATED add_after "$ALPHA_COMPOSE" instance '^      - riftal-capture' '      - type: bind\n        source: /srv/boot\n        target: ${T:-/etc/riftal}'
alpha_case ALPHA_MOUNT_INTERPOLATED add_after "$ALPHA_COMPOSE" instance '^    restart:' '    tmpfs: ${T:-/opt/riftal}'
alpha_case ALPHA_MOUNT_INTERPOLATED add_config_target '${T:-/etc/riftal}'
alpha_case ALPHA_MOUNT_INTERPOLATED add_secret_target '${T:-/opt/riftal/boot}'
alpha_case ALPHA_MOUNT_INTERPOLATED add_after "$ALPHA_COMPOSE" backup '^      - riftal-backups' '      - /srv/out:${T:-/opt/riftal}'
alpha_case ALPHA_MOUNT_INTERPOLATED sed -i 's#riftal-world:/data#riftal-world:${T:-/data}#' "$ALPHA_COMPOSE"
expect_real_alpha_file compose.yaml 'include:\n  - extra.yaml\n' ': ALPHA_INCLUDE: '
expect_real_alpha_file compose.override.yaml 'services:\n  instance:\n    restart: always\n' ': ALPHA_COMPOSE_OVERRIDE: '
expect_real_alpha_file notes.yaml '- not\n- a mapping\n' 'the compose file is not a mapping'
expect_real_alpha_file quoted.yaml '"services":\n  mysql:\n    image: mysql\n' ': ALPHA_SERVICE_MISSING: '

# good/production is the fixture tree for deploy/production/, which scan.sh ports
# judges with check_port_policy.py --production and check_production_compose.py.
PRODUCTION_GOOD="$FIXTURES/good/production"
PRODUCTION_COMPOSE=deploy/production/compose.yaml

production_case() {
  local codes="$1"
  shift
  tree_case production "$PRODUCTION_GOOD" "$PRODUCTION_COMPOSE" "$codes" "$@"
}

# publish_on_mysql <ports entry> gives mysql a ports: list.
publish_on_mysql() {
  add_after "$PRODUCTION_COMPOSE" mysql '^    image:' "    ports:\n      - \"$1\""
}

add_extra_service() {
  cat >> "$PRODUCTION_COMPOSE" <<'EXTRA'

  extra:
    image: riftal/pocketmine-mp:2026.11.12-a
EXTRA
}

add_published_extra_service() {
  add_extra_service
  add_after "$PRODUCTION_COMPOSE" extra '^    image:' '    ports:\n      - "127.0.0.1:19133:19132/udp"'
}

add_second_production_env_file() {
  printf 'EXTRA=1\n' > deploy/production/extra.env
  add_after "$PRODUCTION_COMPOSE" instance '^      - ../../instances/pit/instance.env' '      - extra.env'
}

point_production_at_stray_env() {
  cp instances/pit/instance.env deploy/production/stray.env
  sed -i 's#../../instances/pit/instance.env#stray.env#' "$PRODUCTION_COMPOSE"
}

# The no-argument invocation ci.yml uses reaches deploy/production/ under the
# root it scans, and judges what it finds there.
expect_real_production() {
  local out status
  mkdir -p "$PLANTED_DIR"
  cp -R "$PRODUCTION_GOOD/." "$PLANTED_DIR/"
  sed -i 's/--xbox-auth=true/--xbox-auth=false/' "$PLANTED_DIR/instances/pit/instance.env"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" ports 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF 'checking ./.ci-realscan-planted/deploy/production/compose.yaml' <<<"$out" \
    && grep -qF ': ALPHA_PUBLISH_XBOX_AUTH: ' <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real ports invocation judges a planted deploy/production/ compose"
  else
    fail "expected the real ports invocation to reject a planted deploy/production/ compose, exit $status"
    printf '%s\n' "$out"
  fi
}

section "production compose, the good tree and what only the instance may publish"
expect_scan_ok compose "$PRODUCTION_GOOD/$PRODUCTION_COMPOSE"
expect_scan_ok ports "$PRODUCTION_GOOD/$PRODUCTION_COMPOSE"
expect_scan_ok limits "$PRODUCTION_GOOD/$PRODUCTION_COMPOSE"
production_case PRODUCTION_PUBLISHER_NOT_INSTANCE publish_on_mysql '127.0.0.1:3306:3306'
production_case "PRODUCTION_PUBLISHER_NOT_INSTANCE LOOPBACK_BIND_REQUIRED" publish_on_mysql '3306:3306'
production_case "PRODUCTION_PUBLISHER_NOT_INSTANCE LOOPBACK_BIND_REQUIRED" publish_on_mysql '3306'
production_case "PRODUCTION_SERVICE_UNEXPECTED PRODUCTION_PUBLISHER_NOT_INSTANCE" add_published_extra_service
production_case LOOPBACK_BIND_REQUIRED sed -i '/:19132\/udp/s/INSTANCE_BIND:-127.0.0.1/INSTANCE_BIND:-0.0.0.0/' "$PRODUCTION_COMPOSE"
production_case LOOPBACK_BIND_REQUIRED sed -i '/:19132\/tcp/s/INSTANCE_BIND:-127.0.0.1/INSTANCE_BIND:-0.0.0.0/' "$PRODUCTION_COMPOSE"
production_case "PRODUCTION_PUBLISHER_NOT_INSTANCE BEDROCK_TCP_PUBLISH" publish_on_mysql '127.0.0.1:19132:19132'
production_case ALPHA_PUBLISH_PORT sed -i '/:19132\/tcp/d' "$PRODUCTION_COMPOSE"
production_case ALPHA_PUBLISH_PORT add_after "$PRODUCTION_COMPOSE" instance '^    ports:' '      - "${INSTANCE_BIND:-127.0.0.1}:3306:3306"'
production_case ALPHA_PUBLISH_PORT sed -i 's#:19132:19132/udp#:19133:19133/udp#' "$PRODUCTION_COMPOSE"
production_case ALPHA_PUBLISH_XBOX_AUTH sed -i 's/--xbox-auth=true/--xbox-auth=false/' instances/pit/instance.env
production_case ALPHA_PUBLISH_CRASH_UPLOAD sed -i 's/--auto-report.enabled=0/--auto-report.enabled=false/' instances/pit/instance.env
production_case ALPHA_PUBLISH_USAGE_REPORT sed -i 's/--anonymous-statistics.enabled=0/--anonymous-statistics.enabled=false/' instances/pit/instance.env
production_case ALPHA_PUBLISH_TRANSPORT sed -i 's/--transport.name=nethernet,raknet/--transport.name=raknet/' instances/pit/instance.env
production_case ALPHA_PUBLISH_VERIFY_XUID sed -i '/^POCKETMINE_ARGS=/s/$/ --player.verify-xuid=false/' instances/pit/instance.env
production_case "ALPHA_PUBLISH_DEV_BOTS PRODUCTION_DEV_PATH" sed -i '/^POCKETMINE_ARGS=/s/$/ --riftal-dev-bots=on/' instances/pit/instance.env
production_case "ALPHA_PUBLISH_DEV_ENV PRODUCTION_DEV_PATH" add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_DEV_ENV: "1"'
production_case PRODUCTION_DEV_PATH sed -i '1i # RIFTAL_DEV_ENV'  "$PRODUCTION_COMPOSE"
for name in DESIGNBRIDGE_TOKEN RIFTAL_CLIENT_PILOT; do
  production_case PRODUCTION_DEV_PATH add_after "$PRODUCTION_COMPOSE" instance '^    environment:' "      $name: \"1\""
  production_case PRODUCTION_DEV_PATH add_after instances/pit/instance.env "" '^POCKETMINE_ARGS=' "$name=1"
done
expect_real_production

section "production compose, the NetherNet ICE and advertise rules"
PIT_ENV=instances/pit/instance.env
production_case "" sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/;s/ICE_UDP_MUX=true/ICE_UDP_MUX=false/;s/--max-players=30/--max-players=21/' "$PIT_ENV"
production_case ALPHA_PUBLISH_CAP sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/;s/ICE_UDP_MUX=true/ICE_UDP_MUX=false/' "$PIT_ENV"
production_case ALPHA_PUBLISH_CAP sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/;s/ICE_UDP_MUX=true/ICE_UDP_MUX=false/;s/--max-players=30/--max-players=22/' "$PIT_ENV"
production_case ALPHA_PUBLISH_ICE sed -i '/^RIFTAL_NETHERNET_ICE_PORTS=/d' "$PIT_ENV"
production_case ALPHA_PUBLISH_ICE sed -i '/^RIFTAL_NETHERNET_ICE_UDP_MUX=/d' "$PIT_ENV"
production_case ALPHA_PUBLISH_ICE sed -i 's/ICE_UDP_MUX=true/ICE_UDP_MUX=false/' "$PIT_ENV"
production_case ALPHA_PUBLISH_ICE sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19160/' "$PIT_ENV"
production_case ALPHA_PUBLISH_ICE sed -i 's/ICE_PORTS=19140-19140/ICE_PORTS=19140-19170/' "$PIT_ENV"
production_case "ALPHA_PUBLISH_ADVERTISE PRODUCTION_ADVERTISE" sed -i 's/INSTANCE_ADVERTISE:-127.0.0.1/INSTANCE_ADVERTISE:-0.0.0.0/' "$PRODUCTION_COMPOSE"
production_case "ALPHA_PUBLISH_ADVERTISE PRODUCTION_ADVERTISE" sed -i 's/INSTANCE_ADVERTISE:-127.0.0.1/INSTANCE_ADVERTISE:-203.0.113.10/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_ADVERTISE sed -i 's/INSTANCE_ADVERTISE:-127.0.0.1/OTHER_ADDRESS:-127.0.0.1/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_ADVERTISE sed -i '/RIFTAL_NETHERNET_ADVERTISE:/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_ADVERTISE add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'RIFTAL_NETHERNET_ADVERTISE=127.0.0.1'
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_NETHERNET_ICE_PORTS: 19140-19140'
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_NETHERNET_ICE_UDP_MUX: "true"'
for setting in advertise-addresses=203.0.113.10 ice-servers=stun builtin-signaling.tls.certificate=c.pem \
  builtin-signaling.port=8443 builtin-signaling.reverse-proxy.enabled=1; do
  production_case ALPHA_PUBLISH_NETHERNET_SETTING sed -i "/^POCKETMINE_ARGS=/s/\$/ --transport.nethernet.$setting/" "$PIT_ENV"
done

section "production compose lint, images, volumes and what the release image owns"
production_case PRODUCTION_MYSQL_NOT_DIGEST sed -i 's#^    image: mysql@sha256:.*#    image: mysql:latest#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_NOT_DIGEST sed -i 's#^    image: mysql@sha256:.*#    image: mysql#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_NOT_DIGEST sed -i 's#^    image: mysql@sha256:.*#    image: mysql@sha256:0000#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_NOT_DIGEST sed -i 's#^    image: mysql@sha256:.*#    image: ${MYSQL_IMAGE:-mysql:latest}#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG sed -i '/--binlog-expire-logs-seconds=/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG sed -i 's/--binlog-expire-logs-seconds=2592000/--binlog-expire-logs-seconds=86400/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG sed -i '/--binlog-format=/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG sed -i 's/--binlog-row-image=FULL/--binlog-row-image=MINIMAL/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG sed -i 's/--binlog-expire-logs-auto-purge=ON/--binlog-expire-logs-auto-purge=OFF/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MYSQL_BINLOG add_after "$PRODUCTION_COMPOSE" mysql '^      - --binlog-format=ROW' '      - --skip-log-bin'
production_case PRODUCTION_MYSQL_BINLOG add_after "$PRODUCTION_COMPOSE" mysql '^      - --binlog-expire-logs-seconds=' '      - --binlog_expire_logs_seconds=86400'
production_case PRODUCTION_MYSQL_BINLOG add_after "$PRODUCTION_COMPOSE" mysql '^      - --binlog-format=ROW' '      - --skip_log_bin'
production_case PRODUCTION_MYSQL_BINLOG add_after "$PRODUCTION_COMPOSE" mysql '^      - --binlog-expire-logs-auto-purge=' '      - --skip-binlog-expire-logs-auto-purge'
production_case PRODUCTION_MYSQL_BINLOG add_after "$PRODUCTION_COMPOSE" mysql '^    image:' '    entrypoint: ["mysqld", "--skip-log-bin"]'
production_case PRODUCTION_INSTANCE_UNPINNED sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/pocketmine-mp:latest#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_UNPINNED sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/pocketmine-mp#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_TAG_MISMATCH sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/pocketmine-mp:2026.11.12-b#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_NO_DEFINITION point_production_at_stray_env
production_case PRODUCTION_INSTANCE_ENV_FILE_EXTRA add_second_production_env_file
production_case PRODUCTION_SERVICE_UNEXPECTED add_extra_service
production_case PRODUCTION_SERVICE_MISSING sed -i '/^  instance:/,$d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    image:' '    command: ["start"]'
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    restart:' '    healthcheck:\n      disable: true'
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_LEVEL_ZONES: pit'
production_case PRODUCTION_INSTANCE_OWNED_KEY add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      POCKETMINE_ARGS: --level-name=pit --xbox-auth=true --auto-report.enabled=0 --anonymous-statistics.enabled=0 --enable-ipv6=0 --transport.name=nethernet,raknet'
production_case PRODUCTION_BUILD_KEY add_after "$PRODUCTION_COMPOSE" mysql '^    image:' '    build: ./mysql'
production_case PRODUCTION_VOLUME_NOT_EXTERNAL sed -i '/^  riftal-world:$/{n;s/.*/    driver: local/}' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_VOLUME_NOT_EXTERNAL sed -i '/^  riftal-sets:$/{n;s/.*/    driver: local/}' "$PRODUCTION_COMPOSE"

section "production compose lint, the ops services and what they need of the instance"
production_case PRODUCTION_SERVICE_MISSING sed -i '/^  migrate:/,/^  instance:/{/^  instance:/!d}' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_OPS_TAG_MISMATCH sed -i '0,/riftal\/backup:2026.11.12-a/s//riftal\/backup:2026.11.12-b/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_OPS_TAG_MISMATCH sed -i '0,/riftal\/backup:/s//riftal\/pocketmine-mp:/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_MIGRATE_PROFILE sed -i '/^    profiles:/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_BACKUP_WIRING sed -i '/riftal-world:\/worlds\/riftal-world:ro/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_BACKUP_WIRING sed -i '/riftal-sets:\/backups/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_BACKUP_WIRING sed -i 's#riftal-capture:/capture:ro#riftal-capture:/capture#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_BACKUP_WIRING sed -i '/^  backup:/,/^  migrate:/{/^    restart: unless-stopped/d}' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_NO_STDIN sed -i '/^    stdin_open:/d' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_RESTART sed -i '/^  instance:/,/^  backup:/s/restart: unless-stopped/restart: on-failure/' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_INSTANCE_RESTART sed -i '/^  instance:/,/^  backup:/{/^    restart:/d}' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_SECRET_SCOPE add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD:?set it}'
production_case PRODUCTION_SECRET_SCOPE add_after "$PRODUCTION_COMPOSE" backup '^    environment:' '      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD:?set it}'
production_case PRODUCTION_SECRET_SCOPE add_after "$PRODUCTION_COMPOSE" mysql '^    environment:' '      OTHER: ${RIFTAL_DB_PASSWORD_BACKUP:?set it}'

add_production_top_level() {
  printf '\n%b\n' "$1" >> "$PRODUCTION_COMPOSE"
}

section "production compose lint, the feedback secrets folder, credential names and the worker's password"
FOLDER=/etc/riftal/production/feedback
for service in mysql instance backup; do
  production_case PRODUCTION_FEEDBACK_FOLDER add_after "$PRODUCTION_COMPOSE" "$service" '^    volumes:' "      - $FOLDER:/run/secrets/feedback:ro"
done
production_case "PRODUCTION_FEEDBACK_FOLDER PRODUCTION_KEY_UNLISTED" add_after "$PRODUCTION_COMPOSE" migrate '^    profiles:' "    volumes:\n      - $FOLDER:/run/secrets/feedback:ro"
for path in /etc/riftal/production /etc/riftal /etc / "$FOLDER/anthropic_api_key" "$FOLDER/../feedback/"; do
  production_case PRODUCTION_FEEDBACK_FOLDER add_after "$PRODUCTION_COMPOSE" instance '^    volumes:' "      - $path:/x:ro"
done
production_case PRODUCTION_FEEDBACK_FOLDER add_after "$PRODUCTION_COMPOSE" instance '^    volumes:' "      - type: bind\n        source: $FOLDER\n        target: /run/secrets/feedback"
for path in /etc/riftal/production/other '~/../../etc/riftal/production/feedback' ./feedback; do
  production_case PRODUCTION_MOUNT_BIND add_after "$PRODUCTION_COMPOSE" instance '^    volumes:' "      - $path:/x:ro"
done
production_case PRODUCTION_MOUNT_BIND add_after "$PRODUCTION_COMPOSE" mysql '^    volumes:' '      - type: bind\n        source: ./data\n        target: /x'
production_case PRODUCTION_MOUNT_INTERPOLATED add_after "$PRODUCTION_COMPOSE" instance '^    volumes:' '      - ${S:-/srv}:/srv/boot:ro'
production_case PRODUCTION_MOUNT_INTERPOLATED add_after "$PRODUCTION_COMPOSE" backup '^    volumes:' '      - type: bind\n        source: ${S:-/srv}\n        target: /srv/boot'
production_case PRODUCTION_MOUNT_INTERPOLATED add_after "$PRODUCTION_COMPOSE" mysql '^    volumes:' '      - ${FEEDBACK_SECRETS_DIR:-/etc/riftal/production/feedback}:/x:ro'
for service in mysql instance backup migrate; do
  production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" "$service" '^    environment:' '      ANTHROPIC_API_KEY: ${ANTHROPIC_API_KEY:-}'
done
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      ALERT_WEBHOOK: ${ALERT_WEBHOOK:-}'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      KEY: ${ANTHROPIC_API_KEY:-}'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" migrate '^    environment:' '      RIFTAL_CUSTODY_WEBHOOK_URL: ${RIFTAL_CUSTODY_WEBHOOK_URL:-}'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_CUSTODY_WEBHOOK_URL_B: ${RIFTAL_CUSTODY_WEBHOOK_URL_B:-}'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'ANTHROPIC_API_KEY=x'
production_case "" add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_CUSTODY_WEBHOOK_URL: ${RIFTAL_CUSTODY_WEBHOOK_URL:-}'
production_case "" add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'RIFTAL_CUSTODY_WEBHOOK_URL=x'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      KEY: $ANTHROPIC_API_KEY'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'X=${ANTHROPIC_API_KEY}'
production_case PRODUCTION_CREDENTIAL_NAME add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'ALERT_WEBHOOK'
production_case PRODUCTION_WORKER_PASSWORD add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'X=${RIFTAL_DB_PASSWORD_FEEDBACK_WORKER}'
production_case PRODUCTION_WORKER_PASSWORD add_after "$PIT_ENV" "" '^POCKETMINE_ARGS=' 'RIFTAL_DB_PASSWORD_FEEDBACK_WORKER'
production_case PRODUCTION_WORKER_PASSWORD add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER: ${RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:?set it}'
production_case PRODUCTION_WORKER_PASSWORD add_after "$PRODUCTION_COMPOSE" instance '^    environment:' '      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER: literal'
production_case "PRODUCTION_SECRET_SCOPE PRODUCTION_WORKER_PASSWORD" add_after "$PRODUCTION_COMPOSE" backup '^    environment:' '      OTHER: ${RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:?set it}'
for service in mysql backup; do
  production_case PRODUCTION_WORKER_PASSWORD add_after "$PRODUCTION_COMPOSE" "$service" '^    environment:' '      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:'
done
production_case PRODUCTION_WORKER_PASSWORD add_after "$PRODUCTION_COMPOSE" mysql '^      - --binlog-format=ROW' '      - RIFTAL_DB_PASSWORD_FEEDBACK_WORKER'
production_case PRODUCTION_WORKER_PASSWORD add_after "$PRODUCTION_COMPOSE" mysql '^    image:' '    healthcheck:\n      test: ["CMD", "RIFTAL_DB_PASSWORD_FEEDBACK_WORKER"]'
production_case PRODUCTION_MOUNT_BIND add_after "$PRODUCTION_COMPOSE" instance '^    volumes:' '      - type: bind\n        source: feedback\n        target: /x'
for key in 'extends:\n      file: feedback.compose.yaml\n      service: feedback' 'secrets: [key]' 'configs: [key]'; do
  production_case PRODUCTION_KEY_UNLISTED add_after "$PRODUCTION_COMPOSE" instance '^    image:' "    $key"
done
for service in mysql backup migrate; do
  production_case PRODUCTION_KEY_UNLISTED add_after "$PRODUCTION_COMPOSE" "$service" '^    image:' '    volumes_from: [instance]'
done
for key in 'secrets:\n  key:\n    file: /etc/riftal/production/feedback/anthropic_api_key' \
  'configs:\n  key:\n    file: /etc/riftal/production/feedback/alert_webhook' 'include:\n  - feedback.compose.yaml' 'networks:\n  other: {}'; do
  production_case PRODUCTION_TOP_LEVEL add_production_top_level "$key"
done
production_case PRODUCTION_VOLUME_DRIVER sed -i 's#^  riftal-capture: {}#  riftal-capture:\n    driver_opts:\n      o: bind\n      device: /etc/riftal/production/feedback#' "$PRODUCTION_COMPOSE"
production_case PRODUCTION_VOLUME_DRIVER sed -i 's#^  riftal-capture: {}#  riftal-capture:\n    driver: other#' "$PRODUCTION_COMPOSE"

# The overlay is one more file of the tree, judged alone by its own closed rule
# and, with compose.yaml beside it, by the port policy.
OVERLAY=deploy/production/feedback.compose.yaml
overlay_case() {
  local codes="$1"
  shift
  tree_case overlay "$PRODUCTION_GOOD" "$OVERLAY" "$codes" "$@"
}
add_extra_overlay_service() {
  printf '\n  extra:\n    image: riftal/pocketmine-mp:2026.11.12-a\n' >> "$OVERLAY"
}
add_overlay_top_level() {
  printf '\n%b\n' "$1" >> "$OVERLAY"
}

section "production overlay, the good file and what its closed rule refuses"
expect_scan_ok ports "$PRODUCTION_GOOD/$OVERLAY"
expect_scan_ok limits "$PRODUCTION_GOOD/$OVERLAY"
overlay_case FEEDBACK_TOP_LEVEL add_overlay_top_level 'volumes:\n  scratch: {}'
overlay_case FEEDBACK_TOP_LEVEL add_overlay_top_level 'name: other'
overlay_case FEEDBACK_SERVICES add_extra_overlay_service
overlay_case FEEDBACK_SERVICES sed -i 's/^  feedback:/  worker:/' "$OVERLAY"
for key in 'entrypoint: ["sh"]' 'env_file:\n      - ../../instances/pit/instance.env' 'extends:\n      service: backup' \
  'depends_on:\n      - mysql' 'network_mode: bridge' 'privileged: true' 'cap_add: [NET_ADMIN]' \
  'devices: ["/dev/null:/dev/null"]' 'secrets: [key]' 'configs: [key]' 'labels: {a: b}'; do
  overlay_case FEEDBACK_KEY add_after "$OVERLAY" feedback '^    image:' "    $key"
done
overlay_case "FEEDBACK_KEY PRODUCTION_PUBLISHER_NOT_INSTANCE PRODUCTION_PUBLISHER_NOT_INSTANCE" \
  add_after "$OVERLAY" feedback '^    image:' '    ports:\n      - "127.0.0.1:19133:19132/udp"'
overlay_case FEEDBACK_IMAGE sed -i 's#pocketmine-mp:2026.11.12-a#pocketmine-mp:latest#' "$OVERLAY"
overlay_case FEEDBACK_IMAGE sed -i 's#pocketmine-mp:2026.11.12-a#pocketmine-mp:2026.11.12-b#' "$OVERLAY"
overlay_case FEEDBACK_IMAGE sed -i 's#riftal/pocketmine-mp:2026.11.12-a#riftal/backup:2026.11.12-a#' "$OVERLAY"
overlay_case FEEDBACK_IMAGE sed -i 's#image: .*#image: ${WORKER_IMAGE:-riftal/pocketmine-mp:2026.11.12-a}#' "$OVERLAY"
overlay_case FEEDBACK_COMMAND sed -i 's#"php", #"sh", #' "$OVERLAY"
overlay_case FEEDBACK_COMMAND sed -i '/^    command:/d' "$OVERLAY"
overlay_case FEEDBACK_USER sed -i 's#user: "1000:1000"#user: "0:0"#' "$OVERLAY"
overlay_case FEEDBACK_USER sed -i '/^    user:/d' "$OVERLAY"
overlay_case FEEDBACK_RESTART sed -i 's#restart: unless-stopped#restart: always#' "$OVERLAY"
overlay_case FEEDBACK_STOP_GRACE sed -i '/^    stop_grace_period:/d' "$OVERLAY"
overlay_case FEEDBACK_STOP_GRACE sed -i 's#stop_grace_period: 30s#stop_grace_period: 10s#' "$OVERLAY"
overlay_case FEEDBACK_STOP_GRACE sed -i 's#stop_grace_period: 30s#stop_grace_period: 60s#' "$OVERLAY"
overlay_case FEEDBACK_STOP_GRACE sed -i 's#stop_grace_period: 30s#stop_grace_period: ${WORKER_GRACE:-30s}#' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i '/^      FEEDBACK_STOP_GRACE_SECONDS:/d' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#FEEDBACK_STOP_GRACE_SECONDS: "30"#FEEDBACK_STOP_GRACE_SECONDS: "10"#' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#FEEDBACK_STOP_GRACE_SECONDS: "30"#FEEDBACK_STOP_GRACE_SECONDS: "60"#' "$OVERLAY"
overlay_case FEEDBACK_LIMITS sed -i '/^    mem_limit:/d' "$OVERLAY"
overlay_case FEEDBACK_LIMITS sed -i '/^    cpus:/d' "$OVERLAY"
overlay_case FEEDBACK_LIMITS sed -i 's#cpus: 1#cpus: ${WORKER_CPUS:-1}#' "$OVERLAY"
overlay_case FEEDBACK_HEALTHCHECK sed -i '/^    healthcheck:/,/^      disable: true/d' "$OVERLAY"
overlay_case FEEDBACK_HEALTHCHECK sed -i 's#disable: true#disable: false#' "$OVERLAY"
for name in 'ANTHROPIC_BASE_URL: http://example.invalid' 'ANTHROPIC_LOG: debug' 'ANTHROPIC_API_KEY: ${ANTHROPIC_API_KEY:?set it}' \
  'ALERT_WEBHOOK: ${ALERT_WEBHOOK:?set it}' 'RIFTAL_DB_PASSWORD_ACCOUNTS: ${RIFTAL_DB_PASSWORD_ACCOUNTS:?set it}' \
  'DESIGNBRIDGE_TOKEN: "1"' 'RIFTAL_CLIENT_PILOT: "1"'; do
  overlay_case FEEDBACK_ENVIRONMENT add_after "$OVERLAY" feedback '^    environment:' "      $name"
done
overlay_case FEEDBACK_ENVIRONMENT sed -i '/^      MYSQL_USER:/d' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#MYSQL_HOST: mysql#MYSQL_HOST: elsewhere#' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#^\(      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:\).*#\1 literal#' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#^\(      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:\).*#\1 ${RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:-}#' "$OVERLAY"
overlay_case FEEDBACK_ENVIRONMENT sed -i 's#^\(      RIFTAL_DB_PASSWORD_FEEDBACK_WORKER:\).*#\1 ${RIFTAL_DB_PASSWORD_FEEDBACK:?set it}#' "$OVERLAY"
for entry in '- riftal-world:/data' '- /var/run/docker.sock:/var/run/docker.sock' '- /etc/riftal/production:/x:ro' \
  '- ${S:-/srv}:/x:ro' '- type: volume\n        source: riftal-world\n        target: /data' '- type: tmpfs\n        target: /tmp'; do
  overlay_case FEEDBACK_VOLUMES add_after "$OVERLAY" feedback '^    volumes:' "      $entry"
done
overlay_case FEEDBACK_VOLUMES sed -i '/^        read_only: true/d' "$OVERLAY"
overlay_case FEEDBACK_VOLUMES sed -i 's#create_host_path: false#create_host_path: true#' "$OVERLAY"
overlay_case FEEDBACK_VOLUMES sed -i 's#/etc/riftal/production/feedback}#/etc/riftal/production}#' "$OVERLAY"
overlay_case FEEDBACK_VOLUMES sed -i 's#target: /run/secrets/feedback#target: /run/secrets#' "$OVERLAY"
overlay_case FEEDBACK_VOLUMES sed -i '/^      - type: tmpfs$/{N;/\/plugins/d}' "$OVERLAY"

section "php lint, broken file at each position in a multi-file batch"
expect_php_lint_clean "$FIXTURES/good/php-plugins"
expect_php_lint_rejected "$FIXTURES/bad/php-plugins-first" a_broken.php z_valid.php
expect_php_lint_rejected "$FIXTURES/bad/php-plugins-middle" m_broken.php z_valid.php
expect_php_lint_rejected "$FIXTURES/bad/php-plugins-last" z_broken.php a_valid.php

section "a failed discovery fails the scan, it does not read as an empty tree"
expect_scan_fails dockerfiles "$REPO_ROOT/no-such-tree"
expect_scan_fails compose "$FIXTURES/good" "$REPO_ROOT/no-such-lister.sh"

section "the exact invocation ci.yml uses: a kind, no root, no prune argument"
expect_real_scan dockerfiles "$FIXTURES/bad/Dockerfile"
expect_real_scan compose "$FIXTURES/bad/schema.compose.yaml"

# $1 the file's path in a throwaway tree, the rest its lines. Written at run
# time because .gitignore keeps env files out of the repository. Sets
# RESERVED_OUT and RESERVED_STATUS.
reserved_scan() {
  local dir path="$1"
  shift
  dir="$(mktemp -d)"
  mkdir -p "$(dirname "$dir/$path")"
  printf '%s\n' "$@" > "$dir/$path"
  RESERVED_OUT="$(bash "$SCAN" reserved "$dir" 2>&1)"
  RESERVED_STATUS=$?
  rm -rf "$dir"
}

# $2 is the line the rejection must name, so another line failing does not count.
expect_reserved_bad() {
  local path="$1" line="$2"
  shift 2
  reserved_scan "$path" "$@"
  if [ "$RESERVED_STATUS" -ne 0 ] && grep -qF "/$path:$line: riftal_dev and RIFTAL_DEV_ENV" <<<"$RESERVED_OUT"; then
    pass "$path rejected through scan.sh reserved: ${!line}"
  else
    fail "expected $path to be rejected through scan.sh reserved at line $line: ${!line}, exit $RESERVED_STATUS"
    printf '%s\n' "$RESERVED_OUT"
  fi
}

# $2 is how many files the scan must find: 1 for a file it reads and accepts, 0
# for a dev stack's file.
expect_reserved_ok() {
  local path="$1" count="$2"
  shift 2
  reserved_scan "$path" "$@"
  if [ "$RESERVED_STATUS" -eq 0 ] && grep -qF "found $count " <<<"$RESERVED_OUT"; then
    pass "scan.sh reserved passes $path, finding $count"
  else
    fail "expected scan.sh reserved to pass $path finding $count, exit $RESERVED_STATUS"
    printf '%s\n' "$RESERVED_OUT"
  fi
}

# Exactly one error, the planted one, so the real tree itself is clean, and no
# dev stack file is read.
expect_real_reserved() {
  local out status
  mkdir -p "$PLANTED_DIR"
  printf 'MYSQL_DATABASE=riftal_dev\n' > "$PLANTED_DIR/planted.env"
  out="$(cd "$REPO_ROOT" && bash "$SCAN" reserved 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF '::error::./.ci-realscan-planted/planted.env:1: ' <<<"$out" \
    && [ "$(grep -c '^::error::' <<<"$out")" = 1 ] \
    && grep -qxF 'checking ./instances/alpha/instance.env' <<<"$out" \
    && ! grep -qE '^checking \./(images|designer/stack|\.github/ci-fixtures)/' <<<"$out"; then
    pass "the real reserved invocation rejects a planted env file and nothing else"
  else
    fail "expected the real reserved invocation to reject the planted env file alone, exit $status"
    printf '%s\n' "$out"
  fi
}

section "only the dev stacks use riftal_dev or RIFTAL_DEV_ENV"
ENV_HEAD=('services:' '  instance:' '    environment:')
STACK=deploy/other/compose.yaml
expect_reserved_bad "$STACK" 4 "${ENV_HEAD[@]}" '      MYSQL_DATABASE: riftal_dev'
expect_reserved_bad "$STACK" 4 "${ENV_HEAD[@]}" '      - "MYSQL_DATABASE=riftal_dev"'
expect_reserved_bad "$STACK" 4 "${ENV_HEAD[@]}" '      MYSQL_DATABASE: ${MYSQL_DATABASE:-riftal_dev}'
expect_reserved_bad "$STACK" 4 "${ENV_HEAD[@]}" '      RIFTAL_DEV_ENV: "1"'
expect_reserved_bad "$STACK" 4 "${ENV_HEAD[@]}" '      - RIFTAL_DEV_ENV'
expect_reserved_bad "$STACK" 3 'services:' '  wipe:' '    command: ["run", "-e", "RIFTAL_DEV_ENV=1"]'
expect_reserved_bad "$STACK" 3 'services:' '  db:' '    command: mysql riftal_dev'
expect_reserved_bad instances/pit/instance.env 2 '# pit' 'MYSQL_DATABASE=riftal_dev'
expect_reserved_bad deploy/other/secrets.env.example 1 'MYSQL_DATABASE="riftal_dev"'
expect_reserved_bad .env 1 "export MYSQL_DATABASE='riftal_dev'"
expect_reserved_bad .env.example 1 'export RIFTAL_DEV_ENV=1'
expect_reserved_bad designer/.env 1 'RIFTAL_DEV_ENV=1'
expect_reserved_bad deploy/images/compose.yaml 4 "${ENV_HEAD[@]}" '      MYSQL_DATABASE: riftal_dev'
expect_reserved_ok instances/pit/instance.env 1 '# MYSQL_DATABASE=riftal_dev' '  # RIFTAL_DEV_ENV=1' \
  'MYSQL_DATABASE=riftal_dev_copy' 'RIFTAL_DEV_ENVIRONMENT=1' 'ARGS=--riftal-dev-bots=off'
expect_reserved_ok "$STACK" 1 "${ENV_HEAD[@]}" '      # never riftal_dev or RIFTAL_DEV_ENV' \
  '      MYSQL_DATABASE: riftal_dev-copy' '      OTHER_DATABASE: riftal'
expect_reserved_ok images/compose.yaml 0 "${ENV_HEAD[@]}" '      MYSQL_DATABASE: riftal_dev'
expect_reserved_ok images/.env.example 0 'RIFTAL_DEV_ENV=1'
expect_reserved_ok designer/stack/compose.yaml 0 "${ENV_HEAD[@]}" '      RIFTAL_DEV_ENV: "1"'
expect_reserved_ok designer/stack/.env 0 'MYSQL_DATABASE=riftal_dev'
expect_scan_fails reserved "$FIXTURES/good" "$REPO_ROOT/no-such-lister.sh"
expect_real_reserved

PINS="$REPO_ROOT/.github/scripts/action-pins.sh"
PIN_WORKFLOWS="$FIXTURES/bad/action-pins/.github/workflows"

# The checked count is asserted because a good file passes just as well when
# the check stops recognising a uses: line at all.
expect_pins_clean() {
  local file="$1" count="$2" out status
  out="$(bash "$PINS" "$file" 2>&1)"
  status=$?
  if [ "$status" -eq 0 ] && grep -qF 'found 1 ' <<<"$out" \
    && grep -qxF "checked $count uses: line(s)" <<<"$out"; then
    pass "$(rel "$file") passes action-pins.sh with $count uses: lines checked"
  else
    fail "expected $(rel "$file") to pass action-pins.sh with $count uses: lines checked, exit $status"
    printf '%s\n' "$out"
  fi
}

# Exactly one line reported, and it is the fixture's one defect.
expect_pins_bad() {
  local file="$1" line="$2" out status
  out="$(bash "$PINS" "$file" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ] && grep -qF "$file:$line: " <<<"$out" \
    && [ "$(printf '%s\n' "$out" | grep -c ': an action not pinned')" = 1 ]; then
    pass "$(rel "$file") rejected by action-pins.sh at line $line only"
  else
    fail "expected action-pins.sh to reject $(rel "$file") at line $line and nowhere else, exit $status"
    printf '%s\n' "$out"
  fi
}

expect_real_pins() {
  local planted="$PLANTED_DIR/.github/workflows" out status
  mkdir -p "$planted"
  cp "$PIN_WORKFLOWS/tag.yml" "$planted/tag.yml"
  out="$(cd "$REPO_ROOT" && bash "$PINS" 2>&1)"
  status=$?
  rm -rf "$PLANTED_DIR"
  if [ "$status" -ne 0 ] \
    && grep -qF './.ci-realscan-planted/.github/workflows/tag.yml:8: ' <<<"$out" \
    && ! grep -q 'ci-fixtures' <<<"$out"; then
    pass "the real action-pins.sh invocation finds a planted workflow and excludes ci-fixtures"
  else
    fail "expected the real action-pins.sh invocation to flag the planted workflow and skip ci-fixtures, exit $status"
    printf '%s\n' "$out"
  fi
}

section "every uses: names a commit sha, a local path or an image digest"
expect_pins_clean "$FIXTURES/good/action-pins/.github/workflows/pinned.yml" 11
expect_pins_bad "$PIN_WORKFLOWS/tag.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/short-sha.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/long-sha.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/uppercase-sha.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/double-quoted-tag.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/single-quoted-tag.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/sha-in-comment.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/trailing-word.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/url.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/no-ref.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/docker-tag.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/spaced-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/reusable-branch.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-mapping.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-mapping-line-start.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/double-quoted-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/single-quoted-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-sequence.yml" 7
expect_pins_bad "$PIN_WORKFLOWS/flow-quoted-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/explicit-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/tagged-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/anchored-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/escaped-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/nested-sequence.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/alias-key.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-tagged-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/tagged-quoted-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-explicit-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-alias-key.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-anchored-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-tagged-anchored-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-sequence-explicit-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/comma-explicit-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/tagged-single-quoted-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-sequence-alias-key.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/comma-alias-key.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/alias-key-value-next-line.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-key.yml" 8
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-alias-key.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-key-value-next-line.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-key-comment.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-escaped-key-value-next-line.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-unspaced-explicit-alias-key-value-next-line.yml" 11
expect_pins_bad "$PIN_WORKFLOWS/column-zero-alias-key.yml" 7
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-value-next-line.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-brace.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-bracket.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-trailing-space.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-tagged-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-anchored-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-double-quoted-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-single-quoted-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-indented-key.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-blank.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-comment.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-double-quoted-hash.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-single-quoted-hash.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-quoted-hash-comment.yml" 9
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-multiline-quoted-hash.yml" 10
expect_pins_bad "$PIN_WORKFLOWS/flow-continuation-unspaced-explicit-key-after-three-hash-cuts.yml" 9
expect_pins_bad "$FIXTURES/bad/action-pins/composite/action.yml" 8
expect_real_pins

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed. A check has stopped discriminating.\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed, both sides for hadolint, discovery, compose, port policy, resource limits, alpha and production compose lint, reserved dev names, php lint, container cleanup and action pins.\n' "$PASSES"
printf 'scan.sh itself is exercised end to end: discovery, every check function, the loop, and the exact no-argument invocation ci.yml uses.\n'
