#!/usr/bin/env bash
# Checks the bash escape-sequence keys: read_seq and apply_seq (issue #14).
source "$(dirname "$0")/helpers.sh"
tput() { :; }
source "$KONTOP_LIB"
need read_seq apply_seq
E=$'\033'

# read_seq, bash 4 path: the whole sequence is read, the next key (X) is left.
# It reads with fractional timeouts, which bash 3 does not have: kontop takes
# this path only on bash 4+ (FRAC=1).
if (( BASH_VERSINFO[0] >= 4 )); then
  FRAC=1
  # the input is ready before read_seq starts (a here-string, not a pipe): with a
  # loaded machine a pipe may not have written yet within read_seq's 0.02 s
  rs() { { read_seq; rest=$(cat); printf '%s|%s' "$seq" "$rest"; } <<< "$1"; }
  check frac-home-1 '[1~|X' "$(rs '[1~X')"
  check frac-end-4 '[4~|X' "$(rs '[4~X')"
  check frac-home-7 '[7~|X' "$(rs '[7~X')"
  check frac-ctrl-arrow '[1;5A|X' "$(rs '[1;5AX')"
  check frac-pgup '[5~|X' "$(rs '[5~X')"
  check frac-up '[A|X' "$(rs '[AX')"
  check frac-lone-esc '|' "$(rs '')"
  # every ESC[ followed by a digit, not only Home/End and PgUp/PgDn: Delete,
  # Insert, F5-F12, Ctrl+Delete, bracketed paste start
  check frac-delete '[3~|X' "$(rs '[3~X')"
  check frac-insert '[2~|X' "$(rs '[2~X')"
  check frac-f12 '[24~|X' "$(rs '[24~X')"
  check frac-ctrl-delete '[3;5~|X' "$(rs '[3;5~X')"
  check frac-paste-start '[200~|X' "$(rs '[200~X')"
else
  echo "SKIP frac-*: no fractional read timeouts on bash $BASH_VERSION"
fi
# bash 3 path: every byte available is read
FRAC=0
check bash3-home '[1~' "$(printf '[1~' | { read_seq; printf '%s' "$seq"; })"

# apply_seq: what each sequence does
calls=""
move() { calls+="move $1;"; }
move_to() { calls+="move_to $1;"; }
COUNT=10
as() { calls=""; seq=$1; apply_seq; printf '%s' "$calls"; }
check home-1 'move_to 0;' "$(as '[1~')"
check home-7 'move_to 0;' "$(as '[7~')"
check end-4 'move_to 9;' "$(as '[4~')"
check end-8 'move_to 9;' "$(as '[8~')"
check ctrl-arrow-nothing '' "$(as '[1;5A')"
check home-H 'move_to 0;' "$(as '[H')"
check end-OF 'move_to 9;' "$(as 'OF')"
check pgup-before-first-frame 'move -10;' "$(as '[5~')"
PAGE_ROWS=25
check pgup-page 'move -25;' "$(as '[5~')"
check pgdn-page 'move 25;' "$(as '[6~')"
PAGE_ROWS=3
check pgdn-short 'move 3;' "$(as '[6~')"
check down 'move 1;' "$(as '[B')"
check queued 'move_to 0;move 1;' "$(as "[1~${E}[B")"

finish
