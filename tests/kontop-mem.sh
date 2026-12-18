#!/usr/bin/env bash
# Checks the bash memory helpers of kontop against the same values as the PowerShell tests.
source "$(dirname "$0")/helpers.sh"
for f in mem_bytes fmt_bytes fmt_memu detect_engine_info; do
  src=$(sed -n "/^${f}() {/,/^}/p" "$here/kontop")
  [[ -z "$src" ]] && { echo "FAIL missing function $f"; exit 1; }
  eval "$src"
done
b() { mem_bytes "$1"; printf '%s' "$R_BYTES"; }
h() { fmt_bytes "$1"; printf '%s' "$R_HUMAN"; }
u() { fmt_memu "$1"; printf '%s' "$R_MEMU"; }
check MiB 199229440 "$(b 190MiB)"
check GiB 1610612736 "$(b 1.5GiB)"
check comma 1610612736 "$(b 1,5GiB)"
check B 512 "$(b 512B)"
check kB 800000 "$(b 800kB)"
check GB 1200000000 "$(b 1.2GB)"
check text -1 "$(b abc)"
check empty -1 "$(b '')"
check unknown -1 "$(b 12XB)"
check leading-zero 8388608 "$(b 08MiB)"
check zero 0K "$(h 0)"
check K 512K "$(h 524288)"
check M 190M "$(h 199229440)"
check no-1024M 1023M "$(h 1073636966)"
check one-GiB 1.0G "$(h 1073741824)"
check host 15.6G "$(h 16706711552)"
check one-TiB 1.0T "$(h 1099511627776)"
check two-TiB 2.0T "$(h 2199023255552)"
check just-under-TiB 1023.9G "$(h 1099404253593)"
check memu-TiB '100.0G / 2.0T' "$(u '100GiB / 2TiB')"
check docker '190M / 15.5G' "$(u '190MiB / 15.53GiB')"
check dash - "$(u -)"
check weird weird "$(u weird)"
check one-part '190MiB / --' "$(u '190MiB / --')"
# fake engines for detect_engine_info: it must set CORES and MEM_TOTAL with one info call
# info runs inside $(...): calls are counted in a file, not in a variable
callfile=$TMP/calls
docker_ok() { echo x >> "$callfile"; [[ "$3" == '{{.NCPU}} {{.MemTotal}}' ]] && echo '8 16706711552'; }
podman_ok() { echo x >> "$callfile"; [[ "$3" == '{{.Host.CPUs}} {{.Host.MemTotal}}' ]] || return 1; echo '4 8000000000'; }
broken() { return 1; }
ENGINE=docker_ok; detect_engine_info
check docker-cores 8 "$CORES"; check docker-mem 16706711552 "$MEM_TOTAL"; check one-call 1 "$(wc -l < "$callfile" | tr -d ' ')"
ENGINE=podman_ok; detect_engine_info
check podman-cores 4 "$CORES"; check podman-mem 8000000000 "$MEM_TOTAL"
ENGINE=broken; detect_engine_info
check fallback-mem 0 "$MEM_TOTAL"; [[ "$CORES" =~ ^[1-9][0-9]*$ ]] && check fallback-cores ok ok || check fallback-cores ok "$CORES"
finish
