#!/usr/bin/env bash
# Checks the bash live-log filter: it stops for real when killed (issue #12),
# ends with the stream, and still filters as before.
source "$(dirname "$0")/helpers.sh"
export LC_ALL=$UTF8_LOCALE
tput() { :; }
source "$KONTOP_LIB"
need log_filter
TERM_UTF8=1
# the unbuffered-sed option of this machine (-u, or -l on older macOS), chosen
# by the same lines as kontop
unbuf=$(tr -d '\r' < "$here/kontop" | sed -n '/^if printf .. | sed -u/,/^fi$/p')
[[ -n "$unbuf" ]] || { echo "FAIL the sed -u lines of kontop not found"; exit 1; }
eval "$unbuf"
w=$TMP
# only the sed processes started by this test count: other sed processes of the
# user (another kontop with live logs, for example) are left alone.
# ps -A -o is POSIX (Linux, macOS); Cygwin and Git Bash only have ps -e.
sed_pids() {
  { ps -A -o pid= -o comm= 2>/dev/null || ps -e | awk 'NR > 1 {print $1, $NF}'; } |
    awk '$2 ~ /(^|\/)sed(\.exe)?$/ {print $1}' | sort
}
before=$(sed_pids)
# the count must see a live sed, or "no sed left" would pass on any machine
mkfifo "$w/f0"
sed -n p < "$w/f0" > /dev/null & sp=$!
exec 3> "$w/f0"
sleep 0.3
check sees-a-live-sed 1 "$(comm -13 <(printf '%s\n' "$before") <(sed_pids) | grep -c .)"
exec 3>&-; wait "$sp"
new_seds() { comm -13 <(printf '%s
' "$before") <(sed_pids) | grep -c .; }

# 1. killed while lines are still arriving: no sed left, no output after
mkfifo "$w/f1"
log_filter < "$w/f1" > "$w/out1" &
fp=$!
# an endless writer: a sed that survives the kill keeps printing, on any machine
( while :; do echo "line"; done > "$w/f1" ) 2>/dev/null &
wp=$!
sleep 1
# only the filter is stopped, the writer goes on: a sed that survives keeps
# reading and printing, so the result does not depend on timing
kill "$fp" 2>/dev/null; wait "$fp" 2>/dev/null
sleep 0.3
check no-sed-left 0 "$(new_seds)"
a=$(wc -l < "$w/out1"); sleep 1; b=$(wc -l < "$w/out1")
check no-output-after-kill "$a" "$b"
kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null
comm -13 <(printf '%s
' "$before") <(sed_pids) | while read -r p; do kill "$p" 2>/dev/null; done

# 2. the stream ends on its own: the filter ends too, with every line
mkfifo "$w/f2"
log_filter < "$w/f2" > "$w/out2" &
fp=$!
printf 'one\ntwo\nthree\nfour\nfive\n' > "$w/f2"
wait "$fp"
check ends-with-stream 5 "$(wc -l < "$w/out2" | tr -d ' ')"

# 3. the filter still filters: colour kept, other sequences removed
out=$(printf 'a\033[31mred\033[0m \033]0;title\007 x \033[2J y\n' | log_filter)
check filters $'a\033[31mred\033[0m ]0;title x [2J y' "$out"

finish
