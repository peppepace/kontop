#!/usr/bin/env bash
# Checks that a normal redraw starts no process (issue #19): the window size is
# read with tput only when it may have changed, the meter percentages come with
# the data, the meters are built without a subshell.
source "$(dirname "$0")/helpers.sh"
tmp=$TMP

# Fake tput: counts its calls in a file, size from FAKE_ROWS and FAKE_COLS.
TPUT_LOG="$tmp/tput.log"; : > "$TPUT_LOG"
FAKE_ROWS=12 FAKE_COLS=100
tput() {
  case "$1" in
    lines) echo lines >> "$TPUT_LOG"; echo "$FAKE_ROWS" ;;
    cols)  echo cols  >> "$TPUT_LOG"; echo "$FAKE_COLS" ;;
    *) : ;;
  esac
}
tput_calls() { local n; n=$(wc -l < "$TPUT_LOG"); : > "$TPUT_LOG"; echo $((n)); }

T=$'\t'
CPU_A=30.00 CPU_B=20.50 MEM_A=40.00 MEM_B=70.00
docker() {
  case "$1" in
    ps) printf 'a1%sapi%srunning%sS:Up 2 hours%sapi:1%sP:0.0.0.0:8080->80/tcp%sL:shop\n' "$T" "$T" "$T" "$T" "$T" "$T"
        printf 'b2%sdb%srunning%sS:Up 3 hours%spostgres:16%sP:%sL:shop\n' "$T" "$T" "$T" "$T" "$T" "$T" ;;
    stats) printf 'a1%s%s%%%s%s%%%s300MiB / 1GiB%s3%s1kB / 1kB%s0B / 0B\n' "$T" "$CPU_A" "$T" "$MEM_A" "$T" "$T" "$T" "$T"
           printf 'b2%s%s%%%s%s%%%s500MiB / 1GiB%s9%s1kB / 1kB%s0B / 0B\n' "$T" "$CPU_B" "$T" "$MEM_B" "$T" "$T" "$T" "$T" ;;
    *) return 3 ;;
  esac
}
export LC_ALL=$UTF8_LOCALE
source "$KONTOP_LIB"
need draw draw_meter update_stats term_size
ENGINE=docker; ENGINE_LABEL=docker; CORES=4; MEM_TOTAL=4294967296
SORT=name; SORT_REV=0; GROUP=1; SNAP="$tmp/snap"
fetch_stats; emit_snapshot > "$SNAP"; update_stats

# ---- window size ----
draw > /dev/null;                  check size-first 2 "$(tput_calls)"
draw > /dev/null;                  check size-cached 0 "$(tput_calls)"
FAKE_ROWS=40; SIZE_STALE=1
draw > /dev/null;                  check size-winch 2 "$(tput_calls)"
check size-winch-rows "40 35" "$PREV_ROWS $PAGE_ROWS"
invalidate; draw > /dev/null;      check size-invalidate 2 "$(tput_calls)"
trapline=$(grep "^trap .* WINCH" "$here/kontop")
case "$trapline" in *SIZE_STALE=1*) check size-trap ok ok ;; *) check size-trap "SIZE_STALE=1 in <$trapline>" no ;; esac
out=$(status_line "" "hello")
check status-line-cached 0 "$(tput_calls)"
check status-line-row "${ESC}[40;1Hhello${RESET}${CLR_EOL}" "$out"

# ---- meter in R_METER, not on stdout ----
R_METER=""
out=$(draw_meter 'CPU ' 12.3 40)
check meter-no-stdout "" "$out"
draw_meter 'CPU ' 50.0 30
check meter-text "CPU [||||||||||||             50.0%]" "$(printf '%s' "$R_METER" | plain)"
draw_meter 'MEM ' 81.0 50 "800M/1.0G"
check meter-text-detail "MEM [|||||||||||||||||||||||||||        800M/1.0G 81.0%]" "$(printf '%s' "$R_METER" | plain)"

# ---- percentages with the data ----
check pct-cpu 12.6 "$CPU_PCT"                       # (30 + 20.5) / 4 = 12.625
check pct-mem-total 19.5 "$MEM_PCT"                 # 800 MiB of 4 GiB = 19.53
MEM_TOTAL=0; update_stats
check pct-mem-sum 100.0 "$MEM_PCT"                  # 40 + 70, capped
MEM_TOTAL=4294967296
: > "$SNAP"; update_stats
check pct-empty "0.0 0.0" "$CPU_PCT $MEM_PCT"
fetch_stats; emit_snapshot > "$SNAP"; update_stats
# sums that fall on a 5 in the second decimal are rounded to 4 decimals first,
# as kontop always did: 0.05 + 0.10 = 0.15000000000000002 shows 0.1, not 0.2.
# With MEM_TOTAL=0 MEM% is the sum of the containers, not divided by the cores.
MEM_TOTAL=0
pct_of() { CPU_A=$1 CPU_B=$2 MEM_A=$1 MEM_B=$2 CORES=$3; fetch_stats; emit_snapshot > "$SNAP"; update_stats; echo "$CPU_PCT $MEM_PCT"; }
check pct-round-0.05+0.10 "0.1 0.1" "$(pct_of 0.05 0.10 1)"
check pct-round-0.10+0.20 "0.1 0.3" "$(pct_of 0.10 0.20 2)"
check pct-round-1.05+0.10 "1.1 1.1" "$(pct_of 1.05 0.10 1)"
CPU_A=30.00 CPU_B=20.50 MEM_A=40.00 MEM_B=70.00 CORES=4 MEM_TOTAL=4294967296
fetch_stats; emit_snapshot > "$SNAP"; update_stats

# ---- draw starts no process ----
draw > /dev/null; : > "$TPUT_LOG"
PREV_FRAME=("x")                                   # not invalidate: the size stays read
errs=$( { PATH=/nonexistent; draw > /dev/null; } 2>&1 )
check draw-no-process "" "$errs"
if [[ -n "${BASHPID:-}" ]]; then
  draw_meter() { echo "$BASHPID" >> "$tmp/meter.pid"; R_METER="m"; }
  : > "$tmp/meter.pid"; draw > /dev/null
  check draw-no-subshell "$BASHPID $BASHPID" "$(tr '\n' ' ' < "$tmp/meter.pid" | sed 's/ $//')"
else
  echo "SKIP draw-no-subshell: no BASHPID on bash $BASH_VERSION"
fi

finish
