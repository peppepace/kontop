#!/usr/bin/env bash
# Checks run.sh and the end of a suite (finish, skip_suite, the exit trap of
# helpers.sh) with fake suites: a failing suite must never look like a pass.
source "$(dirname "$0")/helpers.sh"
# a copy of the repository layout, so that the fake suites load helpers.sh as
# the real ones do
r=$TMP/repo; mkdir -p "$r/tests"
cp "$here/kontop" "$r/kontop"; cp "$here/tests/helpers.sh" "$r/tests/helpers.sh"
suite() { printf 'source "$(dirname "$0")/helpers.sh"\n%s\n' "$1" > "$r/tests/kontop-x.sh"; }
# runs run.sh on the fake suites: CODE and OUT
runner() {
  OUT=$(KONTOP_TESTS_DIR=$r/tests "$BASH" "$here/tests/run.sh" "$@" 2>&1); CODE=$?
}

suite 'check a 1 2; finish'; runner
check failing-check-code 1 "$CODE"
has failing-check-shown "FAIL a: expected <1> got <2>" "$OUT"

suite 'check a 1 1; finish'; runner
check passing-code 0 "$CODE"
has passing-shown "ok   kontop-x.sh" "$OUT"

suite 'skip_suite "no tty: here"'; runner
check skip-code 0 "$CODE"
has skip-reason-whole "SKIP kontop-x.sh: no tty: here" "$OUT"
runner --strict
check skip-strict-code 1 "$CODE"

suite 'echo "SKIP part: why"; check a 1 1; finish'; runner
has partial-skip-shown "     SKIP part: why" "$OUT"

suite 'check a 1 2'; runner
check no-finish-code 1 "$CODE"
has no-finish-shown "ended without finish" "$OUT"

suite 'check a 1 1; exit 0'; runner
check exit-0-without-finish 1 "$CODE"

suite '( exit 0 ); check a 1 1; finish'; runner
check subshell-exit-ignored 0 "$CODE"

suite 'exit 3'; runner
check crash-code 1 "$CODE"

suite 'if then'; runner
check syntax-error-code 1 "$CODE"

rm "$r/tests/kontop-x.sh"; runner
check no-suites-code 1 "$CODE"

finish
