#!/usr/bin/env bash
# Checks the bash frame: header and selected rows use black text without bold
# (Windows Terminal shows bold black as grey).
source "$(dirname "$0")/helpers.sh"
export LC_ALL=$UTF8_LOCALE
tput() { case "$1" in lines) echo 12 ;; cols) echo 100 ;; *) : ;; esac; }
source "$KONTOP_LIB"
need draw
T=$'\t'
docker() {
  case "$1" in
    ps) printf 'a1%sapi%srunning%sS:Up 2 hours%sapi:1%sP:%sL:shop\n' "$T" "$T" "$T" "$T" "$T" "$T" ;;
    stats) printf 'a1%s1.00%%%s1.00%%%s10MiB / 1GiB%s3%s1kB / 1kB%s0B / 0B\n' "$T" "$T" "$T" "$T" "$T" "$T" ;;
  esac
}
ENGINE=docker; CORES=4; MEM_TOTAL=1073741824
fetch_stats; SNAP=$(mktemp); emit_snapshot > "$SNAP"; update_stats
no_bold_black() { if [[ "$2" == *"${FG_BLACK}${BOLD}"* ]]; then check "$1" "no bold black" "bold black"; else check "$1" ok ok; fi; }
for sel in 0 1; do
  SELECTED=$sel; PREV_FRAME=(); draw > /dev/null
  hdr="" row=""
  for l in "${PREV_FRAME[@]}"; do
    [[ "$l" == "${BG_GREEN}"* ]] && hdr=$l
    [[ "$l" == "${BG_CYAN}"* ]] && row=$l
  done
  [[ -n "$hdr" && -n "$row" ]] || { check "rows found (selected=$sel)" found missing; continue; }
  no_bold_black "header (selected=$sel)" "$hdr"
  no_bold_black "selected row (selected=$sel)" "$row"
done
rm -f "$SNAP"

# the status line shows the engine name filtered once (ENGINE_LABEL), never ENGINE
saved_engine=$ENGINE; ENGINE=$'dock\e]0;X\aer'; ENGINE_LABEL=docker
PREV_FRAME=(); draw > /dev/null
frame=$(printf '%s\n' "${PREV_FRAME[@]}")
[[ "$frame" != *$'\e]0;X'* && "$frame" == *" docker   Containers:"* ]] && check status-engine-label ok ok || check status-engine-label "docker, no OSC" "$frame"
ENGINE=$saved_engine

# PgUp and PgDn move by the list rows on screen: 12 lines - 5
check page-rows-from-draw 7 "$PAGE_ROWS"
tput() { case "$1" in lines) echo 4 ;; cols) echo 100 ;; *) : ;; esac; }
SIZE_STALE=1; PREV_FRAME=(); draw > /dev/null
check page-rows-at-least-one 1 "$PAGE_ROWS"
tput() { case "$1" in lines) echo 12 ;; cols) echo 100 ;; *) : ;; esac; }; SIZE_STALE=1

# m sorts by used bytes, not by MEM%; the arrow goes on MEM USAGE
docker() {
  case "$1" in
    ps) printf '%s\n' "w1${T}wrk${T}running${T}S:Up 1 hour${T}w:1${T}P:${T}L:p" \
                      "d1${T}db${T}running${T}S:Up 1 hour${T}d:1${T}P:${T}L:p" \
                      "i1${T}idle${T}exited${T}S:Exited (0) 1 hour ago${T}i:1${T}P:${T}L:p" ;;
    stats) printf '%s\n' "w1${T}1.00%${T}74.90%${T}767MiB / 1GiB${T}3${T}1kB / 1kB${T}0B / 0B" \
                         "d1${T}1.00%${T}12.75%${T}1.012GiB / 7.751GiB${T}3${T}1kB / 1kB${T}0B / 0B" ;;
  esac
}
fetch_stats; SNAP=$(mktemp); emit_snapshot > "$SNAP"
GROUP=0; SHOW_ALL=1; SORT=mem; SORT_REV=0; update_stats
check "mem sorts by bytes" "d1 w1 i1" "${KEYS[*]}"
SORT_REV=1; update_stats
check "mem reversed" "i1 w1 d1" "${KEYS[*]}"
SORT_REV=0; update_stats; PREV_FRAME=(); draw > /dev/null
hdr=""; for l in "${PREV_FRAME[@]}"; do [[ "$l" == "${BG_GREEN}"* ]] && hdr=$(printf '%s' "$l" | plain); done
[[ "$hdr" == *"MEM USAGE▼"* && "$hdr" != *"MEM%▼"* ]] && check "arrow on MEM USAGE" ok ok || check "arrow on MEM USAGE" "MEM USAGE▼" "$hdr"
header_text() { PREV_FRAME=(); draw > /dev/null; local l; for l in "${PREV_FRAME[@]}"; do [[ "$l" == "${BG_GREEN}"* ]] && printf '%s' "$l" | plain; done; }
SORT=cpu; update_stats; hdr=$(header_text)
[[ "$hdr" == *"CPU%▼"* ]] && check "arrow on CPU%" ok ok || check "arrow on CPU%" "CPU%▼" "$hdr"
SORT=name; update_stats; hdr=$(header_text)
[[ "$hdr" == *"NAME▲"* ]] && check "arrow on NAME" ok ok || check "arrow on NAME" "NAME▲" "$hdr"
# the filter footer leaves the last column free
shopt -s extglob
visible() { local t=$1; t=${t//${ESC}\[*([0-9;])m/}; printf '%s' "$t"; }
FILTER_EDIT=1; FILTER=$(printf 'x%.0s' {1..60})
footer 80; f=$(visible "$R_FOOT"); check filter-footer-80 79 "${#f}"
footer 40; f=$(visible "$R_FOOT"); check filter-footer-40 39 "${#f}"
FILTER_EDIT=0; FILTER=""
rm -f "$SNAP"

# rows that reach the window carry no CLR_EOL: it would erase their last character
LONG=$(printf 'x%.0s' {1..40})
docker() {
  case "$1" in
    ps) printf 'a1%sweb%srunning%sS:Up 2 hours%sapi:1%sP:%sL:shop
' "$T" "$T" "$T" "$T" "$T" "$T"
        printf 'a2%s%s%srunning%sS:Up 2 hours%sapi:1%sP:%sL:shop
' "$T" "$LONG" "$T" "$T" "$T" "$T" "$T" ;;
    stats) printf 'a1%s1.00%%%s1.00%%%s10MiB / 1GiB%s3%s1kB / 1kB%s0B / 0B
' "$T" "$T" "$T" "$T" "$T" "$T"
           printf 'a2%s1.00%%%s1.00%%%s10MiB / 1GiB%s3%s1kB / 1kB%s0B / 0B
' "$T" "$T" "$T" "$T" "$T" "$T" ;;
  esac
}
COLS=100
tput() { case "$1" in lines) echo 20 ;; cols) echo "$COLS" ;; *) : ;; esac; }
fetch_stats; SNAP=$(mktemp); emit_snapshot > "$SNAP"
GROUP=0; SHOW_ALL=1; SORT=name; SORT_REV=0; FILTER=""; SELECTED=0; OFFSET=0; MSG=""
update_stats
frame_at() { COLS=$1; SIZE_STALE=1; PREV_FRAME=(); draw > /dev/null; }
long_row() { local l; for l in "${PREV_FRAME[@]}"; do [[ "$l" == *"$LONG"* ]] && { printf '%s' "$l"; return; }; done; }
ends_clear() { [[ "$1" == *"${CLR_EOL}" ]] && echo cleared || echo kept; }
frame_at 75; check "long row wider than the window (75)" cleared "$(ends_clear "$(long_row)")"
frame_at 78; check "long row as wide as the window (78)" kept "$(ends_clear "$(long_row)")"
frame_at 79; check "long row shorter than the window (79)" cleared "$(ends_clear "$(long_row)")"
status_row() { local l; for l in "${PREV_FRAME[@]}"; do [[ "$l" == *"Containers:"* ]] && { printf '%s' "$l"; return; }; done; }
# under 40 columns the frame is composed 40 wide: status line 39, footer R_FOOT_VIS
frame_at 30
check "status line wider than the window (30)" cleared "$(ends_clear "$(status_row)")"
check "footer wider than the window (30)" cleared "$(ends_clear "${PREV_FRAME[${#PREV_FRAME[@]}-1]}")"
foot_vis=$R_FOOT_VIS
frame_at 39; check "status line as wide as the window (39)" kept "$(ends_clear "$(status_row)")"
frame_at "$foot_vis"; check "footer as wide as the window ($foot_vis)" kept "$(ends_clear "${PREV_FRAME[${#PREV_FRAME[@]}-1]}")"
frame_at 100
empty=0; for l in "${PREV_FRAME[@]}"; do [[ "$l" == "$CLR_EOL" ]] && empty=$(( empty + 1 )); done
(( empty > 0 )) && check "empty rows under the list: cleared" ok ok || check "empty rows under the list: cleared" "some" "none"
frame_at 100
check "footer shorter than the window" cleared "$(ends_clear "${PREV_FRAME[${#PREV_FRAME[@]}-1]}")"
# a message longer than the window is cut at cols - 1: shorter than the window, cleared
MSG=$(printf 'm%.0s' {1..120}); epoch now; MSG_TS=$now
frame_at 80
msgrow=""; for l in "${PREV_FRAME[@]}"; do [[ "$l" == *mmmmmmmmmm* ]] && msgrow=$l; done
check "long message cut shorter than the window" cleared "$(ends_clear "$msgrow")"
msg_row() { local l; for l in "${PREV_FRAME[@]}"; do [[ "$l" == *mmmmmmmmmm* ]] && { printf '%s' "$l"; return; }; done; }
frame_at 39; check "message as wide as the window (39)" kept "$(ends_clear "$(msg_row)")"
frame_at 30; check "message wider than the window (30)" cleared "$(ends_clear "$(msg_row)")"
MSG=""
# the footer while the filter is typed: measured without errors, cleared when shorter
FILTER_EDIT=1; FILTER=$(printf 'f%.0s' {1..60})
errf=$(mktemp); COLS=100; SIZE_STALE=1; PREV_FRAME=(); draw 2>"$errf" >/dev/null; err=$(<"$errf"); rm -f "$errf"
check "filter footer: no error" "" "$err"
check "filter footer shorter than the window" cleared "$(ends_clear "${PREV_FRAME[${#PREV_FRAME[@]}-1]}")"
FILTER_EDIT=0; FILTER=""
rm -f "$SNAP"
finish
