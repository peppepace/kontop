#!/usr/bin/env bash
# Checks the symbols with a locale that is UTF-8 and one that is not (issue #38):
# without UTF-8 every symbol is ASCII, so bash counts the widths right.
source "$(dirname "$0")/helpers.sh"
tput() { case "$1" in lines) echo 12 ;; cols) echo 100 ;; *) : ;; esac; }
source "$KONTOP_LIB"
# number of bytes outside ASCII
non_ascii() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\177' | wc -c | tr -d ' '; }

need set_charset

T=$'\t'
docker() {
  case "$1" in
    ps) printf 'a1%sapi%srunning%sS:Up 2 hours%sapi:1%sP:0.0.0.0:8080->80/tcp%sL:shop\n' "$T" "$T" "$T" "$T" "$T" "$T" ;;
    stats) printf 'a1%s1.00%%%s1.00%%%s10MiB / 1GiB%s3%s1kB / 1kB%s0B / 0B\n' "$T" "$T" "$T" "$T" "$T" "$T" ;;
    *) echo "Error: boom" >&2; return 3 ;;
  esac
}
ENGINE=docker; ENGINE_LABEL=docker; CORES=4; MEM_TOTAL=1073741824
SORT=name; SORT_REV=0; GROUP=1
status_line() { :; }
refresh_now() { :; }
frame() {
  fetch_stats; SNAP="$TMP/snap"; emit_snapshot > "$SNAP"; update_stats
  PREV_FRAME=(); draw > /dev/null
  printf '%s\n' "${PREV_FRAME[@]}"
}

# ---- locale not UTF-8 ----
export LC_ALL=C
set_charset ANSI_X3.4-1968
check ascii-flag 0 "$TERM_UTF8"
check ascii-symbols "... ^ v v -> - ^ v" "$ELL $SYM_UP $SYM_DOWN $SYM_GROUP $SYM_ARROW $SYM_DASH $SYM_KEYUP $SYM_KEYDOWN"
format_ports "0.0.0.0:8080->80/tcp"
check ascii-port "8080->80" "$R_PORTS"
fit cell 10 l "$R_PORTS"
check ascii-port-cell-width 10 "${#cell}"
f=$(frame)
check ascii-frame-only-ascii 0 "$(non_ascii "$f")"
has ascii-sort-arrow "NAME^" "$f"
has ascii-group-row " v shop" "$f"
has ascii-port-in-row "8080->80" "$f"
MSG=""; engine_action "stop web" stop id1
check ascii-failed-message "stop web: FAILED - Error: boom" "$MSG"
h=$(show_help < /dev/null 2>/dev/null)
check ascii-help-only-ascii 0 "$(non_ascii "$h")"
has ascii-help-keys "   ^ v  k j" "$h"

# ---- locale UTF-8: as before ----
export LC_ALL=$UTF8_LOCALE
set_charset UTF-8
check utf8-flag 1 "$TERM_UTF8"
check utf8-symbols "… ▲ ▼ ▾ → — ↑ ↓" "$ELL $SYM_UP $SYM_DOWN $SYM_GROUP $SYM_ARROW $SYM_DASH $SYM_KEYUP $SYM_KEYDOWN"
format_ports "0.0.0.0:8080->80/tcp"
check utf8-port "8080→80" "$R_PORTS"
f=$(frame)
has utf8-sort-arrow "NAME▲" "$f"
has utf8-group-row " ▾ shop" "$f"
MSG=""; engine_action "stop web" stop id1
check utf8-failed-message "stop web: FAILED — Error: boom" "$MSG"
h=$(show_help < /dev/null 2>/dev/null)
has utf8-help-keys "   ↑ ↓  k j" "$h"

# ---- no symbol is written by hand outside the definitions ----
left=$(LC_ALL=C grep -n $'[\x80-\xff]' "$here/kontop" | LC_ALL=C grep -v '^[0-9]*:[[:space:]]*#' | LC_ALL=C grep -v 'SYM_[A-Z]*="\|ELL="')
check no-symbols-by-hand "" "$left"

finish
