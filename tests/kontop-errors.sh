#!/usr/bin/env bash
# Checks that startup errors carry no control characters from outside (issue
# #20). The engine and inspect cases need a real terminal (script(1)).
source "$(dirname "$0")/helpers.sh"
w=$TMP
tr -d '\r' < "$here/kontop" > "$w/kontop"
# no byte outside printable ASCII apart from newline
clean() { if LC_ALL=C grep -q $'[^\x20-\x7e]' <<< "$(tr -d '\n' < "$1")"; then echo dirty; else echo clean; fi; }

KONTOP_SORT=$'\e]0;X\a\e[31m\xc2\x9b1m' "$BASH" "$w/kontop" < /dev/null > /dev/null 2> "$w/e1"; code=$?
check sort-exit 1 "$code"
check sort-clean clean "$(clean "$w/e1")"
check sort-text "Error: invalid KONTOP_SORT=']0;X[31m1m' (allowed values: name, cpu, mem)." "$(cat "$w/e1")"

CONTAINER_ENGINE=$'nope\e[2J' "$BASH" "$w/kontop" < /dev/null > /dev/null 2> "$w/e2"
check engine-clean clean "$(clean "$w/e2")"
check engine-text "Error: 'nope[2J' not found in PATH." "$(cat "$w/e2")"

KONTOP_SORT=bogus "$BASH" "$w/kontop" < /dev/null > /dev/null 2> "$w/e4"
check sort-plain "Error: invalid KONTOP_SORT='bogus' (allowed values: name, cpu, mem)." "$(cat "$w/e4")"

KONTOP_INFRA=bogus "$BASH" "$w/kontop" < /dev/null > /dev/null 2> "$w/e5"; code=$?
check infra-env-exit 1 "$code"
check infra-env-text "Error: invalid KONTOP_INFRA='bogus' (allowed values: show, hide)." "$(cat "$w/e5")"
KONTOP_INFRA=$'x\e]0;X\a\e[2J' "$BASH" "$w/kontop" < /dev/null > /dev/null 2> "$w/e6"
check infra-env-clean clean "$(clean "$w/e6")"

if ! have_pty; then
  echo "SKIP ps-error-*, inspect-*: no script(1) to make a terminal"
  finish
fi

mkdir "$w/bin"
printf '#!/bin/sh\nprintf "first line\nboom\033[2J\n" >&2\nexit 1\n' > "$w/bin/fakeeng"; chmod +x "$w/bin/fakeeng"
PATH="$w/bin:$PATH" CONTAINER_ENGINE=fakeeng in_pty "$(q "$BASH" "$w/kontop") 2> $(q "$w/e3")" < /dev/null > /dev/null 2>&1
check ps-error-clean clean "$(clean "$w/e3")"
check ps-error-text "Error: 'fakeeng ps' is not responding: boom[2J" "$(tr -d '\r' < "$w/e3")"

# inspect without less: the engine output goes through the filter (C1 too)
cat > "$w/inspect.sh" <<'IN'
source "$1"
fakeins() { printf '[{"Env":["A=x\302\233" , "B=\033[2J"]}]\n'; }
sel_container() { SEL_ID=abc; SEL_NAME=web; return 0; }
ENGINE=fakeins; HAS_LESS=0; TERM_UTF8=1
term_save; action_inspect
term_restore
IN
printf x | in_pty "$(q "$BASH" "$w/inspect.sh" "$KONTOP_LIB")" > "$w/ins.out" 2>&1
if LC_ALL=C grep -q $'\302\233' "$w/ins.out"; then check inspect-no-c1 none found; else check inspect-no-c1 ok ok; fi
if LC_ALL=C grep -q '"A=x' "$w/ins.out"; then check inspect-shown ok ok; else check inspect-shown shown missing; fi

finish
