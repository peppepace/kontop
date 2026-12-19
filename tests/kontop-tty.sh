#!/usr/bin/env bash
# Checks that kontop gives the user's terminal settings back (issue #13).
# Needs a real terminal: it starts itself again under script(1).
source "$(dirname "$0")/helpers.sh"
if [[ "${KONTOP_TTY_INNER:-}" != 1 ]]; then
  need_pty
  KONTOP_TTY_INNER=1 in_pty "$(q "$BASH" "$0")" < /dev/null > "$TMP/log" 2>&1
  code=$?
  tr -d '\r' < "$TMP/log"
  # the inner run printed the checks and the summary. The summary is required
  # too: the exit status of script(1) may not be the inner one everywhere.
  FINISHED=1
  tr -d '\r' < "$TMP/log" | grep -qE '^[0-9]+ passed, 0 failed$' || exit 1
  exit $code
fi
tput() { :; }
source "$KONTOP_LIB"
need term_save term_raw term_restore
flag() { stty -a | tr ' ;' '\n\n' | grep -x -e "$1" -e "-$1"; }

# 1. personal settings survive term_raw + term_restore. erase ^H is one that
# 'stty sane' resets on GNU; -ixon is kept too (GNU sane leaves ixon alone)
erase_char() { stty -a | tr ';' '
' | sed -n 's/^[[:space:]]*erase = //p'; }
stty -ixon erase '^H'
term_save; term_raw; term_restore
check keeps-ixon -ixon "$(flag ixon)"
check keeps-erase '^H' "$(erase_char)"
check icanon-back icanon "$(flag icanon)"
check echo-back echo "$(flag echo)"
stty ixon erase '^?'

# 2. nothing saved (exit before term_raw): stty is not called
calls=0
stty() { calls=$((calls+1)); }
STTY_SAVED=""; term_restore
unset -f stty
check no-stty-without-state 0 "$calls"

# 3. at startup the state is saved before the terminal goes raw
order=$(tr -d '\r' < "$here/kontop" | grep -n -x -e 'term_save' -e 'term_raw' | cut -d: -f2 | tr '
' ' ')
check save-before-raw 'term_save term_raw ' "$order"

finish
