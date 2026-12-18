#!/usr/bin/env bash
# Checks the confirmation of r on a group: it says how many containers are
# stopped (issue #16).
source "$(dirname "$0")/helpers.sh"
tput() { :; }
source "$KONTOP_LIB"
need engine_action confirm action_restart
# the real engine_action, before the fake below replaces it
eval "real_$(declare -f engine_action)"
eval "real_$(declare -f confirm)"
T=$'\t'
# snapshot line: name id state health cpu mem memu pids net blk ports image uptime stext project
row() { printf '%s' "$1${T}$2${T}$3${T}-${T}-${T}-${T}-${T}-${T}-${T}-${T}-${T}img${T}-${T}$3${T}$4"; }
RAW=("$(row blog-app id4 running blog)" "$(row blog-db id5 exited blog)"
     "$(row shop-app id6 exited shop)" "$(row shop-db id7 exited shop)"
     "$(row live-app l1 running live)" "$(row live-cache l2 paused live)" "$(row live-job l3 restarting live)")
prompt=""; args=""
confirm() { prompt=$1; return 1; }
engine_action() { args="$*"; }
COUNT=${#RAW[@]}
restart_prompt() { SEL_GROUP=$1; load_selected() { :; }; prompt=""; action_restart; printf '%s' "$prompt"; }
check one-stopped "Restart stack 'blog' (2 containers, 1 stopped)?" "$(restart_prompt blog)"
check all-stopped "Restart stack 'shop' (2 containers, 2 stopped)?" "$(restart_prompt shop)"
check none-stopped "Restart stack 'live' (3 containers)?" "$(restart_prompt live)"
# created, dead and removing count as stopped; a filter and "active only" do not change k
RAW+=("$(row odd-new o1 created odd)" "$(row odd-gone o2 dead odd)" "$(row odd-rm o3 removing odd)" "$(row odd-up o4 running odd)")
FILTER=odd-up; SHOW_ALL=0
check other-stopped-states "Restart stack 'odd' (4 containers, 3 stopped)?" "$(restart_prompt odd)"
FILTER=""; SHOW_ALL=1
# the engine still gets every container of the project
confirm() { prompt=$1; return 0; }
SEL_GROUP=blog; load_selected() { :; }; action_restart
check all-restarted "restart stack blog restart id4 id5" "$args"
# the confirmation line fits the window: the quoted name is shortened first
declare -F fit_confirm >/dev/null || { echo "FAIL fit_confirm is missing"; exit 1; }
export LC_ALL=$UTF8_LOCALE
TERM_UTF8=1; ELL="…"
fc() { fit_confirm "$1" "$2"; printf '%s' "$R_FIT"; }
check fits " Kill 'web'? [y/N] " "$(fc "Kill 'web'?" 80)"
long="Restart stack 'customer-onboarding-integration-tests-2025' (6 containers, 1 stopped)?"
r=$(fc "$long" 80)
check long-name " Restart stack 'customer-onboarding-integra…' (6 containers, 1 stopped)? [y/N] " "$r"
check long-name-width 79 "${#r}"
r=$(fc "'abcdefghij' is active: force removal (kill + rm)?" 40)
check narrow-width 39 "${#r}"
[[ "$r" == " 'a…' is active"* ]] && check narrow-name ok ok || check narrow-name " 'a…' is active..." "$r"
check exactly-width-1 " Kill 'web'? [y/N] " "$(fc "Kill 'web'?" 20)"
check short-name-kept " Kill 'xy'? [y/N]" "$(fc "Kill 'xy'?" 18)"
TERM_UTF8=0; ELL="..."
check ascii-ellipsis " Restart stack 'customer-onboarding-integ...' (6 containers, 1 stopped)? [y/N] " "$(fc "$long" 80)"
# with "..." a 3-letter name would only get longer: kept whole, the end is cut
check ascii-short-name-kept " Kill 'xyz'? " "$(fc "Kill 'xyz'?" 14)"

# every line on the last row takes at most cols - 1 columns: it never wraps
declare -F status_line >/dev/null || { echo "FAIL status_line is missing"; exit 1; }
COLS=20; SIZE_STALE=1
tput() { case $1 in lines) echo 5 ;; cols) echo "$COLS" ;; esac; }
check status-fits "${ESC}[5;1HX abc ${RESET}${CLR_EOL}" "$(status_line X " abc ")"
COLS=5; SIZE_STALE=1
check status-exactly-cols-1 "${ESC}[5;1HX abc${RESET}${CLR_EOL}" "$(status_line X " abc")"
COLS=3; SIZE_STALE=1
check status-cut "${ESC}[5;1HX a${RESET}${CLR_EOL}" "$(status_line X " abcdef")"
COLS=1; SIZE_STALE=1
check status-one-column "${ESC}[5;1HX ${RESET}${CLR_EOL}" "$(status_line X " abc")"
# the progress line of a real engine_action
ENGINE=true; refresh_now() { :; }
TERM_UTF8=1; ELL="…"; COLS=50; SIZE_STALE=1
progress=$(real_engine_action "restart customer-onboarding-integration-tests-2025-db-1" restart id1)
check progress-cut "${ESC}[5;1H${BG_CYAN}${FG_BLACK} restart customer-onboarding-integration-tests-20${RESET}${CLR_EOL}" "$progress"
TERM_UTF8=0; ELL="..."; COLS=80; SIZE_STALE=1
progress=$(real_engine_action "restart web" restart id1)
check progress-ascii "${ESC}[5;1H${BG_CYAN}${FG_BLACK} restart web: in progress... ${RESET}${CLR_EOL}" "$progress"

# ELL is chosen at startup from the terminal's character set (set_charset, issue #38)
startup=$(grep '^set_charset "$(locale charmap' "$here/kontop" | tr -d '\r')
[[ -n "$startup" ]] || { echo "FAIL charset startup line not found"; exit 1; }
ell_for() { LC_ALL=$1 "$BASH" -c "$(declare -f set_charset); ELL=unset; $startup"'; printf "%s" "$ELL"'; }
check ell-utf8 "…" "$(ell_for "$UTF8_LOCALE")"
check ell-ascii "..." "$(ell_for C)"

# a resize while the confirmation waits: the monitor is drawn again, then the prompt
declare -F real_confirm >/dev/null || { echo "FAIL real confirm not saved"; exit 1; }
out_file=$TMP/out
# fake read: times out until wait number KEY_AT, then gives KEY (EOF if KEY is empty);
# at wait number RESIZE_AT the window becomes 50x20 and WINCH sets RESIZED.
# A timeout exits with 142 on bash 4+ (FRAC=1) and with 1 on bash 3 (FRAC=0).
read() {
  (( ++WAITS ))
  (( WAITS > 50 )) && { echo "the key was never read" >&2; return 0; }
  (( WAITS == RESIZE_AT )) && { COLS=50; ROWS=20; RESIZED=1; SIZE_STALE=1; }
  if (( WAITS < KEY_AT )); then (( FRAC )) && return 142; return 1; fi
  [[ -z "$KEY" ]] && return 1
  eval "${@: -1}=\$KEY"
}
# tput runs in $(...): the calls are counted in a file, a variable would stay in the subshell
tput_log=$TMP/tput.log
tput() { echo >> "$tput_log"; case $1 in lines) echo "$ROWS" ;; cols) echo "$COLS" ;; esac; }
invalidate() { (( ++INVALIDATES )); SIZE_STALE=1; }
draw() { (( ++DRAWS )); }
run_confirm() {   # prompt resize_at key_at key -> sets RC
  COLS=80; ROWS=24; SIZE_STALE=1; WAITS=0; DRAWS=0; INVALIDATES=0; NEED_REDRAW=0; RESIZED=0; : > "$tput_log"
  RESIZE_AT=$2; KEY_AT=$3; KEY=$4
  real_confirm "$1" > "$out_file"; RC=$?
  TPUTS=$(wc -l < "$tput_log"); TPUTS=$(( TPUTS ))
}
TERM_UTF8=1; ELL="…"
p="Restart stack 'customer-onboarding-integration-tests-2025' (6 containers, 1 stopped)?"
run_confirm "$p" 2 4 y
check resize-answer 0 "$RC"
check resize-draws "1 1" "$DRAWS $INVALIDATES"
out=$(<"$out_file")
fit_confirm "$p" 80; old=$R_FIT; fit_confirm "$p" 50; new=$R_FIT
[[ "$out" == *"${ESC}[24;1H${BG_RED}${FG_WHITE}${BOLD}${old}"*"${ESC}[20;1H${BG_RED}${FG_WHITE}${BOLD}${new}"* ]]   && check resize-prompt-again ok ok || check resize-prompt-again "prompt at 24 then at 20" "$out"
run_confirm "$p" 99 3 n
check no-resize-answer 1 "$RC"
check no-resize-draws 0 "$DRAWS"
check redraw-needed-after-answer 1 "$NEED_REDRAW"
# no process is started while waiting: a longer wait makes no more tput calls
run_confirm "$p" 99 2 n; short=$TPUTS
run_confirm "$p" 99 10 n
check no-tput-while-waiting "$short" "$TPUTS"
# a resize that came just before the confirmation, not drawn yet: drawn at the first tick
COLS=80; ROWS=24; SIZE_STALE=1; WAITS=0; DRAWS=0; INVALIDATES=0; NEED_REDRAW=1; RESIZED=1; RESIZE_AT=99; KEY_AT=3; KEY=n
real_confirm "$p" > "$out_file"
check pending-resize-redrawn "1 0" "$DRAWS $RESIZED"
# bash 3: a timeout exits with 1, like the end of input; the wait goes on
FRAC=0
run_confirm "$p" 99 4 y
check bash3-timeout-keeps-waiting "0 4" "$RC $WAITS"
run_confirm "$p" 2 4 y
check bash3-resize "0 1" "$RC $DRAWS"
FRAC=1
run_confirm "$p" 99 2 ""
check eof-declines 1 "$RC"
check eof-waits 2 "$WAITS"
# the actions set NEED_REDRAW before asking: it is not a resize, and after the
# answer the main loop must still redraw the last row
COLS=80; ROWS=24; SIZE_STALE=1; WAITS=0; DRAWS=0; INVALIDATES=0; NEED_REDRAW=1; RESIZE_AT=99; KEY_AT=3; KEY=n
real_confirm "$p" > "$out_file"
check pending-redraw-not-a-resize 0 "$DRAWS"
check pending-redraw-kept 1 "$NEED_REDRAW"
COLS=80; ROWS=24; SIZE_STALE=1; WAITS=0; DRAWS=0; INVALIDATES=0; NEED_REDRAW=1; RESIZE_AT=2; KEY_AT=4; KEY=y
real_confirm "$p" > "$out_file"
check resize-then-redraw-still-needed "1 1" "$DRAWS $NEED_REDRAW"
unset -f read
finish
