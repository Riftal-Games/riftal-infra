#!/usr/bin/env bash
# Compares the steps of the split job `checks` in a base ci.yml with the steps
# of its split jobs in another, and fails unless every base step is present
# exactly once. The five scaffolding steps below are the exception: each split
# job carries its own, so they must be present at least once and never twice in
# one job. A step the base lacks, a job whose steps differ from the base's, and
# a job added or removed outside the split all fail.
#
# Usage: ci-steps-compare.sh <base ci.yml or git ref> [<ci.yml>]
# A first argument that is not a readable file is read as a git ref, and the
# base is `git show <ref>:.github/workflows/ci.yml`. The second argument
# defaults to .github/workflows/ci.yml. SPLIT_JOBS names the jobs the base job
# `checks` is split into, in the second file.
set -euo pipefail

base_arg="${1:?usage: ci-steps-compare.sh <base ci.yml or git ref> [<ci.yml>]}"
pr_file="${2:-.github/workflows/ci.yml}"
split_from=checks
split_jobs="${SPLIT_JOBS:-checks designer}"
scaffold="$(printf '%s\n' 'actions/checkout' "Label this job's containers" 'Install uv' 'Pull mysql:8' "Remove this job's containers")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ -r "$base_arg" ]; then
  base_file="$base_arg"
else
  base_file="$work/base.yml"
  git show "$base_arg:.github/workflows/ci.yml" >"$base_file"
fi
[ -r "$pr_file" ] || { printf '::error::cannot read %s\n' "$pr_file" >&2; exit 1; }

# One line per step: job, then the step's name, or `actions/checkout` for the
# checkout, which has none. A step starts at a dash indented six spaces under
# its job's steps: key. A name: key under the step's first line replaces what
# the first line gave.
steps_of() {
  awk '
    /^jobs:[ \t]*(#.*)?\r?$/ { injobs = 1; next }
    injobs && /^[^ #]/ { injobs = 0 }
    !injobs { next }
    { sub(/\r$/, "") }
    /^  [^ #]/ { job = $1; sub(/:.*/, "", job); insteps = 0; next }
    /^    steps:[ \t]*(#.*)?$/ { insteps = 1; next }
    /^    [^ #]/ { insteps = 0 }
    insteps && /^      - / {
      line = $0
      sub(/^      - /, "", line)
      if (line ~ /^name:/) { sub(/^name:[ \t]*/, "", line); name = line }
      else if (line ~ /^uses:/) { sub(/^uses:[ \t]*/, "", line); sub(/@.*/, "", line); name = line }
      else name = "?"
      print job "\t" name
      next
    }
    insteps && /^        name:/ { line = $0; sub(/^        name:[ \t]*/, "", line); print job "\t" line "\tRENAME" }
  ' "$1" | awk -F'\t' '
    $3 == "RENAME" { last[n] = $1 "\t" $2; next }
    { n++; last[n] = $0 }
    END { for (i = 1; i <= n; i++) print last[i] }'
}

steps_of "$base_file" >"$work/base.tsv"
steps_of "$pr_file" >"$work/pr.tsv"

bad=0
fail() {
  printf '::error::%s\n' "$1" >&2
  bad=1
}

# Jobs outside the split must keep their steps, in order.
other_jobs="$(cut -f1 "$work/base.tsv" | awk '!seen[$0]++' | grep -vx "$split_from" || true)"
while IFS= read -r job; do
  [ -n "$job" ] || continue
  if ! cmp -s <(awk -F'\t' -v j="$job" '$1 == j' "$work/base.tsv") <(awk -F'\t' -v j="$job" '$1 == j' "$work/pr.tsv"); then
    fail "job $job has different steps from the base"
  fi
done <<<"$other_jobs"
for job in $(cut -f1 "$work/pr.tsv" | awk '!seen[$0]++'); do
  case " $split_jobs " in *" $job "*) continue ;; esac
  grep -qx "$job" <<<"$other_jobs" || fail "job $job is not in the base and is not one of the split jobs"
done

awk -F'\t' -v j="$split_from" '$1 == j { print $2 }' "$work/base.tsv" >"$work/base-names"
: >"$work/pr-names"
for job in $split_jobs; do
  awk -F'\t' -v j="$job" '$1 == j { print $2 }' "$work/pr.tsv" >"$work/pr-$job"
  if [ ! -s "$work/pr-$job" ]; then
    fail "split job $job has no steps"
  fi
  # Within one split job a step name appears once.
  dup="$(sort "$work/pr-$job" | uniq -d || true)"
  [ -z "$dup" ] || fail "job $job repeats a step: $(tr '\n' ';' <<<"$dup")"
  cat "$work/pr-$job" >>"$work/pr-names"
done

printf '%-4s %-72s %s\n' '#' 'step of base job checks' 'present in'
n=0
while IFS= read -r name; do
  n=$((n + 1))
  where=""
  count=0
  for job in $split_jobs; do
    if grep -qxF -- "$name" "$work/pr-$job"; then
      where="$where $job"
      count=$((count + 1))
    fi
  done
  if grep -qxF -- "$name" <<<"$scaffold"; then
    verdict=ok
    [ "$count" -ge 1 ] || { verdict=MISSING; fail "scaffolding step '$name' is in no split job"; }
  else
    verdict=ok
    if [ "$count" -eq 0 ]; then
      verdict=MISSING
      fail "step '$name' is in no split job"
    elif [ "$count" -gt 1 ]; then
      verdict=REPEATED
      fail "step '$name' is in $count split jobs:$where"
    fi
  fi
  printf '%-4s %-72s%s  %s\n' "$n" "${name:0:72}" "$where" "$verdict"
done <"$work/base-names"

# A step the base's job lacks, other than a copy of a scaffolding step.
while IFS= read -r name; do
  grep -qxF -- "$name" "$work/base-names" || fail "step '$name' is in a split job and not in the base job $split_from"
done < <(awk '!seen[$0]++' "$work/pr-names")

# Every non-scaffolding step of the base appears once, so the totals must agree
# once the scaffolding copies are taken out.
base_plain="$(grep -vxF -f <(printf '%s\n' "$scaffold") "$work/base-names" | wc -l)"
pr_plain="$(grep -vxF -f <(printf '%s\n' "$scaffold") "$work/pr-names" | wc -l)"
[ "$base_plain" -eq "$pr_plain" ] || fail "base job $split_from has $base_plain steps besides scaffolding, the split jobs $pr_plain"

per_job=""
for job in $split_jobs; do
  per_job="$per_job $job=$(wc -l <"$work/pr-$job" | tr -d ' ')"
done
if [ "$bad" -ne 0 ]; then
  printf 'FAIL: the steps of %s are not each present exactly once\n' "$split_from"
  exit 1
fi
printf 'OK: all %d steps of base job %s are present exactly once (scaffolding once per job); steps per job:%s; %d other job(s) unchanged\n' \
  "$n" "$split_from" "$per_job" "$(grep -c . <<<"$other_jobs")"
