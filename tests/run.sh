#!/usr/bin/env bash
# Runs every bash suite with this same bash, so that  /bin/bash tests/run.sh
# tests bash 3.2 on macOS. Exit status 1 if a suite fails.
#   --strict   a skipped suite counts as a failure (CI, where all must run)
# KONTOP_TESTS_DIR runs the suites of another folder (used to test this script).
strict=0
[[ "${1:-}" == --strict ]] && strict=1
dir=${KONTOP_TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}
echo "bash $BASH_VERSION"
total=0 failed=0
for suite in "$dir"/kontop-*.sh; do
  [[ -e "$suite" ]] || continue
  total=$((total + 1))
  name=$(basename "$suite")
  out=$("$BASH" "$suite" 2>&1); code=$?
  if (( code == 0 )); then
    echo "ok   $name"
    # checks the suite skipped on this machine, so that they are not missed
    printf '%s\n' "$out" | grep '^SKIP ' | sed 's/^/     /'
  elif (( code == 77 && !strict )); then echo "SKIP $name: ${out#SKIP "$name": }"
  else
    echo "FAIL $name (exit $code)"
    printf '%s\n' "$out" | sed 's/^/     /'
    failed=$((failed + 1))
  fi
done
echo "$total suites, $failed failed"
(( total > 0 && failed == 0 ))
