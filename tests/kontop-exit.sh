#!/usr/bin/env bash
# Checks the bash exit reasons: exit code, OOM cache, STATE text and colour.
source "$(dirname "$0")/helpers.sh"
export LC_ALL=$UTF8_LOCALE
tput() { case "$1" in lines) echo 20 ;; cols) echo 120 ;; *) : ;; esac; }
source "$KONTOP_LIB"
T=$'\t'
eq() { check "$@"; }
need exit_code state_text update_oom_cache

ec() { exit_code "$1"; printf '%s' "$R_EXIT"; }
eq code-137 137 "$(ec 'Exited (137) 6 days ago')"
eq code-0 0 "$(ec 'Exited (0) 1 hour ago')"
for s in 'Exited (-1) 1 hour ago' 'Exited' 'Created' 'Up 5 minutes' 'Exited (300) x' ''; do eq "no-code <$s>" -1 "$(ec "$s")"; done

PS_LINES="k1${T}oom${T}exited${T}S:Exited (137) 1 hour ago${T}img${T}P:${T}L:
k2${T}killed${T}exited${T}S:Exited (137) 1 hour ago${T}img${T}P:${T}L:
k3${T}failed${T}exited${T}S:Exited (255) 1 hour ago${T}img${T}P:${T}L:
k4${T}done${T}exited${T}S:Exited (0) 1 hour ago${T}img${T}P:${T}L:
k5${T}odd${T}exited${T}S:Exited${T}img${T}P:${T}L:
k6${T}up${T}running${T}S:Up 5 minutes${T}img${T}P:${T}L:"

OOM_CACHE=" k1=1 k2=0 "
st() { state_text "$1" "$2" "$3"; printf '%s' "$R_STEXT"; }
eq text-oom oom-killed "$(st exited 'Exited (137) 1 hour ago' k1)"
eq text-killed 'exited 137' "$(st exited 'Exited (137) 1 hour ago' k2)"
eq text-255 'exited 255' "$(st exited 'Exited (255) 1 hour ago' k3)"
eq text-0 'exited 0' "$(st exited 'Exited (0) 1 hour ago' k4)"
eq text-nocode exited "$(st exited 'Exited' k5)"
eq text-running running "$(st running 'Up 5 minutes' k6)"
eq text-uncached 'exited 137' "$(st exited 'Exited (137) 1 hour ago' k9)"

# inspect runs inside $(...): calls are counted in a file
callfile=$TMP/calls
docker() { echo "$*" >> "$callfile"; [[ "$1" == inspect ]] && printf 'true\nfalse\n'; }
ENGINE=docker; OOM_CACHE=""
update_oom_cache "$PS_LINES"
eq one-call 1 "$(wc -l < "$callfile" | tr -d ' ')"
eq call-args 'inspect --format {{.State.OOMKilled}} k1 k2' "$(head -1 "$callfile")"
st exited 'Exited (137) 1 hour ago' k1 >/dev/null; eq cached-k1 oom-killed "$(st exited 'Exited (137) 1 hour ago' k1)"
eq cached-k2 'exited 137' "$(st exited 'Exited (137) 1 hour ago' k2)"
update_oom_cache "$PS_LINES"
eq no-new-call 1 "$(wc -l < "$callfile" | tr -d ' ')"
update_oom_cache "${PS_LINES/k1${T}oom${T}exited${T}S:Exited (137)/k1${T}oom${T}running${T}S:Up 1 second}"
[[ "$OOM_CACHE" == *" k1="* ]] && eq restarted-forgotten no yes || eq restarted-forgotten ok ok
docker() { echo fail >> "$callfile"; return 1; }
OOM_CACHE=""; update_oom_cache "$PS_LINES"
eq failure-caches-nothing "" "${OOM_CACHE// /}"
n=$(wc -l < "$callfile" | tr -d ' ')
update_oom_cache "$(printf '%s\n' "$PS_LINES" | sed -n '4p;6p')"
eq no-137-no-call "$n" "$(wc -l < "$callfile" | tr -d ' ')"

# full sequence: oom, restarted, killed again -> a new inspect answers false
docker() { echo "$*" >> "$callfile"; [[ "$1" == inspect ]] && printf 'true\nfalse\n'; }
OOM_CACHE=""; update_oom_cache "$PS_LINES"
update_oom_cache "${PS_LINES/k1${T}oom${T}exited${T}S:Exited (137)/k1${T}oom${T}running${T}S:Up 1 second}"
docker() { echo "$*" >> "$callfile"; [[ "$1" == inspect ]] && printf 'false\n'; }
update_oom_cache "$PS_LINES"
eq killed-again-not-oom 'exited 137' "$(st exited 'Exited (137) 1 hour ago' k1)"

# cache entries are never expanded as file names
globdir=$(mktemp -d); touch "$globdir/ab=1"
( cd "$globdir" && OOM_CACHE=" a*=1 "; docker() { return 1; }
  update_oom_cache "a*${T}x${T}exited${T}S:Exited (137) 1 hour ago${T}img${T}P:${T}L:"
  printf '%s' "$OOM_CACHE" > "$globdir/cache" )
[[ "$(cat "$globdir/cache")" == *"a*=1"* ]] && eq no-glob-expansion ok ok || eq no-glob-expansion "a*=1" "$(cat "$globdir/cache")"
rm -rf "$globdir"

# the frame: texts and colours
docker() {
  case "$1" in
    ps) printf '%s\n' "$PS_LINES" ;;
    inspect) printf 'true\nfalse\n' ;;
  esac
}
OOM_CACHE=""; STATS_OUT=""; SNAP=$(mktemp); emit_snapshot > "$SNAP"
GROUP=0; SHOW_ALL=1; SORT=name; SORT_REV=0; update_stats; SELECTED=5; PREV_FRAME=(); draw > /dev/null
frame=$(printf '%s\n' "${PREV_FRAME[@]}"); plain=$(printf '%s' "$frame" | plain)
[[ "$plain" == *oom-killed* ]] && eq frame-oom ok ok || eq frame-oom oom-killed missing
[[ "$plain" == *"exited 255"* ]] && eq frame-255 ok ok || eq frame-255 "exited 255" missing
[[ "$frame" == *"${DIM}exited 0"* ]] && eq exit0-dim ok ok || eq exit0-dim dim not-dim
[[ "$frame" == *"${FG_RED}exited 255"* ]] && eq exit255-red ok ok || eq exit255-red red not-red
rm -f "$SNAP"
finish
