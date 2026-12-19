#!/usr/bin/env bash
# Checks that kontop goes back to the alternate screen after less, inspect and
# the shell (issue #24). Needs a real terminal and less: each case runs under
# script(1) with the keys it needs on stdin.
source "$(dirname "$0")/helpers.sh"
if [[ -n "${KONTOP_CASE:-}" ]]; then
  # a LESS=-X in the environment would stop less from switching screens
  unset LESS LESSOPEN
  source "$KONTOP_LIB"
  # exec -it stands for a container shell that ran a full-screen program (vim)
  fake_engine() {
    case "$1 $2" in
      'exec -it') printf '\033[?1049hfull screen\033[?1049l' ;;
      exec*) return 0 ;;
      *) printf 'one log line\n' ;;
    esac
  }
  sel_container() { SEL_ID=abc; SEL_NAME=web; SEL_STATE=running; return 0; }
  ENGINE=fake_engine; SELF=kontop
  read -r alt has_less action <<< "$KONTOP_CASE"
  ALT_SCREEN=$alt; HAS_LESS=$has_less
  (( ALT_SCREEN )) && tput smcup
  term_save; term_raw
  printf 'BEGIN'
  "$action"
  printf 'END'
  term_restore
  FINISHED=1; exit 0
fi
need_pty
command -v less > /dev/null || skip_suite "no less"
# last alternate-screen switch emitted between BEGIN and END: h = alternate, l = normal, none
last_switch() {
  printf '%s' "$1" | KONTOP_CASE="$2" TERM=xterm-256color in_pty "$(q "$BASH" "$0")" 2>&1 \
    | tr -d '\r\n' | sed -n 's/.*BEGIN\(.*\)END.*/\1/p' | grep -o $'\e\[?1049[hl]' | tail -1 | tr -d $'\e[?1049' || true
}
r=$(last_switch q '1 1 action_logs_less'); check L-back-to-alternate h "${r:-none}"
r=$(last_switch q '1 1 action_inspect');   check i-back-to-alternate h "${r:-none}"
r=$(last_switch q '0 1 action_logs_less'); check no-alternate-no-smcup l "${r:-none}"
r=$(last_switch x '1 0 action_inspect');   check inspect-without-less h "${r:-none}"
r=$(last_switch '' '1 1 action_shell');    check shell-back-to-alternate h "${r:-none}"
finish
