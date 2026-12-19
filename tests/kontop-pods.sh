#!/usr/bin/env bash
# Checks the groups by podman pod (issue #45): the ps variant each engine
# accepts, the group of every container (compose project first, then pod), the
# pod shown on a project row, the infra container (hidden unless I or
# KONTOP_INFRA=show) and the actions on a pod row.
source "$(dirname "$0")/helpers.sh"
export LC_ALL=$UTF8_LOCALE
tput() { case "$1" in lines) echo 30 ;; cols) echo "${FAKE_COLS:-120}" ;; *) : ;; esac; }
source "$KONTOP_LIB"
need ps_args emit_snapshot update_stats group_ids group_label
T=$'\t'
CALLS=$TMP/calls

# ps lines of a podman with: pod web (nginx, php, infra), pod pod_shop (shop-app
# and shop-db, with the compose label shop), a container with only the label
# blog, a container in no group, and a pod 'bare' with only its infra.
# Fields: ID Names State S:Status Image P:Ports L:label D:pod I:infra
podman_lines() {
  local pod=1
  [[ " $* " == *" --pod "* ]] || pod=0
  row() { local d=$6; (( pod )) || d=""; printf '%s\n' "$1${T}$2${T}$3${T}S:Up 1 hour${T}img${T}P:${T}L:$4${T}D:$d${T}I:$5"; }
  row n1 nginx running "" false web
  row p1 php running "" false web
  row w0 web-infra running "" true web
  row s1 shop-app running shop false pod_shop
  row s2 shop-db exited shop false pod_shop
  row b1 blog-app running blog false ""
  row a1 alone running "" false ""
  row x0 bare-infra running "" true bare
}
# A fake podman: rejects the docker template ({{.Label ...}}) like the real
# podman 4.9; without --pod the pod name is empty, as in podman.
fake_podman() {
  echo "$*" >> "$CALLS"
  case "$1" in
    ps) [[ "$*" == *'{{.Label '* ]] && { echo 'Error: template: ps: cannot evaluate field Label' >&2; return 125; }
        if [[ "$*" == *'IsInfra'* ]]; then podman_lines "$@"
        else podman_lines "$@" | cut -f1-6; fi ;;
    stats) return 0 ;;
  esac
}
# A fake docker: rejects --pod, index .Labels and IsInfra, like the real docker.
fake_docker() {
  echo "$*" >> "$CALLS"
  case "$1" in
    ps) [[ "$*" == *--pod* ]] && { echo 'unknown flag: --pod' >&2; return 125; }
        [[ "$*" == *IsInfra* || "$*" == *'index .Labels'* ]] && { echo 'template error' >&2; return 1; }
        if [[ "$*" == *'{{.Label '* ]]; then
          printf '%s\n' "s1${T}shop-app${T}running${T}S:Up${T}img${T}P:${T}L:shop" "a1${T}alone${T}running${T}S:Up${T}img${T}P:${T}L:"
        else
          printf '%s\n' "s1${T}shop-app${T}running${T}S:Up${T}img${T}P:" "a1${T}alone${T}running${T}S:Up${T}img${T}P:"
        fi ;;
    stats) return 0 ;;
  esac
}
# A fake engine that rejects every label: only the base variant works.
fake_old() {
  echo "$*" >> "$CALLS"
  case "$1" in
    ps) [[ "$*" == *L:* || "$*" == *--pod* ]] && return 1
        printf '%s\n' "a1${T}alone${T}running${T}S:Up${T}img${T}P:" ;;
  esac
}
snap() { : > "$CALLS"; STATS_OUT=""; emit_snapshot > "$TMP/snap"; }
# field N of the snapshot line of container NAME
field() { awk -F'\t' -v n="$1" -v f="$2" '$1 == n { print $f }' "$TMP/snap"; }
# group key and pod (the last two fields) and the infra flag of container NAME
gof() { awk -F'\t' -v n="$1" '$1 == n { print $15 " " $16 " " $17 }' "$TMP/snap"; }

# ---- ps variants ----
ENGINE=fake_docker; PS_VARIANT=""; snap
check docker-variant docker "$PS_VARIANT"
check docker-group "0 - stack:shop" "$(gof shop-app)"
check docker-no-group "0 - -" "$(gof alone)"
check docker-first-call-no-pod 0 "$(head -1 "$CALLS" | grep -c -- --pod)"
# with docker the ps command is the one of kontop 1.3.3
check docker-ps-unchanged "ps -a --format {{.ID}}${T}{{.Names}}${T}{{.State}}${T}S:{{.Status}}${T}{{.Image}}${T}P:{{.Ports}}${T}L:{{.Label \"com.docker.compose.project\"}}" "$(head -1 "$CALLS")"

ENGINE=fake_podman; PS_VARIANT=""; snap
check podman-variant podman "$PS_VARIANT"
check podman-project-wins "0 pod_shop stack:shop" "$(gof shop-app)"
check podman-pod-group "0 web pod:web" "$(gof nginx)"
check podman-label-only "0 - stack:blog" "$(gof blog-app)"
check podman-no-group "0 - -" "$(gof alone)"
check infra-flag "1 web pod:web" "$(gof web-infra)"
# an engine named podman... is asked with --pod first
cp_fn() { eval "$(declare -f "$1" | sed "1s/^$1/$2/")"; }
cp_fn fake_podman podman-test; ENGINE=podman-test; PS_VARIANT=""; snap
check podman-name-first 1 "$(head -1 "$CALLS" | grep -c -- --pod)"
ENGINE=fake_podman; PS_VARIANT=""; snap
check other-name-docker-first 0 "$(head -1 "$CALLS" | grep -c -- --pod)"

ENGINE=fake_old; PS_VARIANT=""; snap
check base-variant base "$PS_VARIANT"
check base-group "0 - -" "$(gof alone)"

# a failure of every variant keeps the variant found before
ENGINE=fake_podman; PS_VARIANT=""; snap
failing() { echo "$*" >> "$CALLS"; return 1; }
ENGINE=failing; snap
check variant-kept-on-failure podman "$PS_VARIANT"
ENGINE=fake_podman; snap
check variant-back podman "$PS_VARIANT"
check variant-back-one-call 1 "$(grep -c '^ps' "$CALLS")"

# a podman that fails once, while the base format would work: no downgrade
flaky() {
  echo "$*" >> "$CALLS"
  [[ "$*" == *--pod* ]] && return 1
  printf '%s\n' "a1${T}alone${T}running${T}S:Up${T}img${T}P:"
}
ENGINE=flaky; PS_VARIANT=podman; snap
check variant-not-downgraded podman "$PS_VARIANT"

# podman runs a template only on the rows: with no container it accepts the
# docker one too. The variant is kept only once ps lists something.
EMPTY=1
lazy_podman() {
  echo "$*" >> "$CALLS"
  (( EMPTY )) && return 0
  fake_podman "$@" > /dev/null; fake_podman "$@"
}
ENGINE=lazy_podman; PS_VARIANT=""; snap
check variant-not-fixed-on-empty "" "$PS_VARIANT"
EMPTY=0; snap
check variant-after-first-container podman "$PS_VARIANT"
check rows-after-first-container "0 web pod:web" "$(gof nginx)"

# The refresher is a background subshell: the main shell learns the variant
# from the file written next to the snapshot.
ENGINE=fake_podman; PS_VARIANT=""; SNAP=$TMP/vsnap; VARIANT_WRITTEN=""
( write_snapshot )
check variant-file podman "$(cat "$TMP/vsnap.variant")"
check variant-not-in-main-yet "" "$PS_VARIANT"
update_stats
check variant-read-by-main podman "$PS_VARIANT"
printf 'bogus\n' > "$TMP/vsnap.variant"; PS_VARIANT=""; update_stats
check variant-file-checked "" "$PS_VARIANT"

# names from outside are filtered
weird() {
  case "$1" in
    ps) printf '%s\n' "z1${T}zed${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:a b$(printf '\033')[2J${T}I:false" ;;
  esac
}
ENGINE=weird; PS_VARIANT=podman; snap
check pod-name-filtered "0 a_b_2J pod:a_b_2J" "$(gof zed)"

# ---- groups and rows ----
ENGINE=fake_podman; PS_VARIANT=""; snap; SNAP=$TMP/snap
GROUP=1; SHOW_ALL=1; SORT=name; SORT_REV=0; FILTER=""; SHOW_INFRA=0
update_stats
groups() { local k; for k in "${KEYS[@]}"; do [[ "$k" == @G:* ]] && printf '%s ' "${k#@G:}"; done; }
rows_of() { printf '%s\n' "${DATA[@]}"; }
check group-order "stack:blog stack:shop pod:web - " "$(groups)"
[[ "$(rows_of)" != *web-infra* ]] && check infra-hidden ok ok || check infra-hidden hidden shown
[[ "$(groups)" != *pod:bare* ]] && check infra-only-pod-hidden ok ok || check infra-only-pod-hidden hidden "$(groups)"
grow() { local l; for l in "${DATA[@]}"; do [[ "$l" == "@G${T}$1${T}"* ]] && printf '%s' "$l"; done; }
check group-row-data-pod "@G${T}pod:web${T}2${T}2${T}" "$(grow pod:web)"
check group-row-data-stack-pod "@G${T}stack:shop${T}2${T}1${T}pod pod_shop" "$(grow stack:shop)"

SHOW_INFRA=1; update_stats
[[ "$(rows_of)" == *web-infra* ]] && check infra-shown-key ok ok || check infra-shown-key shown hidden
check infra-counted "@G${T}pod:web${T}3${T}3${T}" "$(grow pod:web)"
has infra-only-pod "pod:bare" "$(groups)"
SHOW_INFRA=0; update_stats

# the infra of a project's pod goes to the project, not to a pod group of its own
shopinfra() {
  case "$1" in
    ps) printf '%s\n' "s1${T}shop-app${T}running${T}S:Up${T}img${T}P:${T}L:shop${T}D:pod_shop${T}I:false" \
                      "s0${T}shop-infra${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:pod_shop${T}I:true" ;;
  esac
}
ENGINE=shopinfra; PS_VARIANT=podman; snap
check infra-in-project-group "1 pod_shop stack:shop" "$(gof shop-infra)"
# a pod whose containers are in two groups: the infra goes to the first by
# name, case ignored (as PowerShell sorts the groups)
mixinfra() {
  case "$1" in
    ps) printf '%s\n' "w1${T}w-app${T}running${T}S:Up${T}img${T}P:${T}L:Web${T}D:mix${T}I:false" \
                      "a1${T}a-app${T}running${T}S:Up${T}img${T}P:${T}L:api${T}D:mix${T}I:false" \
                      "m0${T}mix-infra${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:mix${T}I:true" ;;
  esac
}
ENGINE=mixinfra; PS_VARIANT=podman; snap
check infra-first-by-name "1 mix stack:api" "$(gof mix-infra)"
# the meters leave a hidden infra out, as PowerShell does
cpuinfra() {
  case "$1" in
    ps) printf '%s\n' "n1${T}nginx${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:web${T}I:false" \
                      "w0${T}web-infra${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:web${T}I:true" ;;
  esac
}
ENGINE=cpuinfra; PS_VARIANT=podman; STATS_OUT="${NL}n1${T}10.00%${T}1.00%${T}1MiB / 1GiB${T}1${T}-${T}-${NL}w0${T}40.00%${T}2.00%${T}1MiB / 1GiB${T}1${T}-${T}-${NL}"
emit_snapshot > "$TMP/snap"; CORES=1; MEM_TOTAL=0
SHOW_INFRA=0; update_stats; check cpu-without-hidden-infra 10.0 "$CPU_PCT"
SHOW_INFRA=1; update_stats; check cpu-with-shown-infra 50.0 "$CPU_PCT"
SHOW_INFRA=0; CORES=4
ENGINE=fake_podman; PS_VARIANT=""; snap

# a project and a pod with the same name stay two groups
same() {
  case "$1" in
    ps) printf '%s\n' "a1${T}one${T}running${T}S:Up${T}img${T}P:${T}L:web${T}D:${T}I:false" \
                      "b1${T}two${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:web${T}I:false" ;;
  esac
}
ENGINE=same; PS_VARIANT=podman; snap; update_stats
check same-name-two-groups "stack:web pod:web " "$(groups)"
# the container names do not decide the order: the stack still comes first
same2() {
  case "$1" in
    ps) printf '%s\n' "a1${T}two${T}running${T}S:Up${T}img${T}P:${T}L:web${T}D:${T}I:false" \
                      "b1${T}one${T}running${T}S:Up${T}img${T}P:${T}L:${T}D:web${T}I:false" ;;
  esac
}
ENGINE=same2; PS_VARIANT=podman; snap; update_stats
check same-name-stack-first "stack:web pod:web " "$(groups)"
# the filter matches the group name, not its kind
FILTER=sta; update_stats; check filter-not-kind "" "$(groups)"
FILTER=web; update_stats; check filter-group-name "stack:web pod:web " "$(groups)"
FILTER=""
ENGINE=fake_podman; PS_VARIANT=""; snap; update_stats

# a project with containers in two pods, and one partly outside any pod
twopods() {
  case "$1" in
    ps) printf '%s\n' "a1${T}b-one${T}running${T}S:Up${T}img${T}P:${T}L:blog${T}D:p1${T}I:false" \
                      "a2${T}b-two${T}running${T}S:Up${T}img${T}P:${T}L:blog${T}D:p2${T}I:false" \
                      "c1${T}c-one${T}running${T}S:Up${T}img${T}P:${T}L:cms${T}D:pod_cms${T}I:false" \
                      "c2${T}c-two${T}running${T}S:Up${T}img${T}P:${T}L:cms${T}D:${T}I:false" ;;
  esac
}
ENGINE=twopods; PS_VARIANT=podman; snap; update_stats
check group-row-stack-pods "@G${T}stack:blog${T}2${T}2${T}2 pods" "$(grow stack:blog)"
check group-row-stack-partial "@G${T}stack:cms${T}2${T}2${T}pod pod_cms" "$(grow stack:cms)"
ENGINE=fake_podman; PS_VARIANT=""; snap; update_stats

# ---- the drawn group rows ----
frame_rows() { PREV_FRAME=(); SIZE_STALE=1; draw > /dev/null; printf '%s\n' "${PREV_FRAME[@]}" | plain; }
f=$(frame_rows)
has group-row-pod " ${SYM_GROUP} pod web  (2/2 active)" "$f"
has group-row-stack-pod " ${SYM_GROUP} shop  pod pod_shop  (1/2 active)" "$f"
has group-row-stack " ${SYM_GROUP} blog  (1/1 active)" "$f"
# a narrow window: the pod name is cut first, the count stays
longpod() {
  case "$1" in
    ps) printf '%s\n' "a1${T}app${T}running${T}S:Up${T}img${T}P:${T}L:shop${T}D:pod_a_very_long_pod_name_for_a_narrow_window${T}I:false" ;;
  esac
}
ENGINE=longpod; PS_VARIANT=podman; snap; update_stats
FAKE_COLS=40; f=$(frame_rows); FAKE_COLS=120
grow_line=$(printf '%s\n' "$f" | grep "${SYM_GROUP} shop")
has group-row-cut-count "(1/1 active)" "$grow_line"
has group-row-cut-name " ${SYM_GROUP} shop  pod pod_a" "$grow_line"
ENGINE=fake_podman; PS_VARIANT=""; snap; update_stats

# ---- labels and actions ----
group_label stack:shop; check label-stack "stack 'shop' shop" "$R_GLABEL $R_GNAME"
group_label pod:web;    check label-pod "pod 'web' web" "$R_GLABEL $R_GNAME"

prompt=""; args=""
confirm() { prompt=$1; return 0; }
engine_action() { shift; args="$*"; }
select_group() { local i; for (( i=0; i<COUNT; i++ )); do [[ "${KEYS[i]}" == "@G:$1" ]] && { SELECTED=$i; return; }; done; }
for infra in 0 1; do
  SHOW_INFRA=$infra; update_stats
  select_group pod:web; action_restart
  check "restart-pod-prompt (infra=$infra)" "Restart pod 'web' (2 containers)?" "$prompt"
  check "pod-actions-skip-infra restart (infra=$infra)" "restart n1 p1" "$args"
  select_group pod:web; action_startstop
  check "stop-pod-prompt (infra=$infra)" "Stop pod 'web' (2 active containers)?" "$prompt"
  check "pod-actions-skip-infra stop (infra=$infra)" "stop n1 p1" "$args"
done
SHOW_INFRA=0; update_stats
select_group stack:shop; action_restart
check restart-stack-prompt "Restart stack 'shop' (2 containers, 1 stopped)?" "$prompt"
# the infra of a project's pod, shown, is in the stack: S and r leave it out
ENGINE=shopinfra; PS_VARIANT=podman; snap; SHOW_INFRA=1; update_stats
select_group stack:shop; action_restart
check stack-actions-skip-infra "restart s1" "$args"
ENGINE=fake_podman; PS_VARIANT=""; snap; SHOW_INFRA=0; update_stats
select_group -; MSG=""; action_restart
check no-group-message "restart: these containers do not belong to a compose project or a pod" "$MSG"
select_group -; MSG=""; action_startstop
check no-group-message-ss "start/stop: these containers do not belong to a compose project or a pod" "$MSG"

# ---- key I and the status line ----
# the status line; a message would take its place, so none is pending
status_of() { MSG=""; PREV_FRAME=(); SIZE_STALE=1; draw > /dev/null; printf '%s\n' "${PREV_FRAME[@]}" | plain | grep "Containers:"; }
SHOW_INFRA=0; s=$(status_of); has status-line-found "Containers:" "$s"
[[ "$s" != *"[infra]"* ]] && check infra-status-off ok ok || check infra-status-off absent "$s"
toggle_infra; check infra-key-on 1 "$SHOW_INFRA"
s=$(status_of); has infra-status-on "[infra]" "$s"
toggle_infra; check infra-key-off 0 "$SHOW_INFRA"
# docker with KONTOP_INFRA=show: no [infra], the screen stays as before
PS_VARIANT=docker; SHOW_INFRA=1; s=$(status_of)
[[ "$s" != *"[infra]"* ]] && check infra-status-docker ok ok || check infra-status-docker absent "$s"
PS_VARIANT=podman; SHOW_INFRA=0
PS_VARIANT=docker; MSG=""; toggle_infra
check infra-key-docker "0 no infra containers: they exist only in podman pods" "$SHOW_INFRA $MSG"
h=$(show_help < /dev/null 2> /dev/null | plain)
has help-infra-key "   I               show / hide the infra containers of podman pods" "$h"
has help-infra-env "KONTOP_INFRA=show|hide" "$h"


# the footer shows "I Infra" after "t Groups", only with podman
FILTER_EDIT=0
foot() { PS_VARIANT=$1; footer "$2"; printf '%s' "$R_FOOT" | plain; }
has footer-infra-podman "t Groups  I Infra  a Stopped" "$(foot podman 200)"
for v in docker base ""; do
  f=$(foot "$v" 200)
  [[ "$f" != *"I Infra"* ]] && check "footer-no-infra-${v:-none}" ok ok || check "footer-no-infra-${v:-none}" absent "$f"
  has "footer-keeps-inspect-${v:-none}" "i Inspect" "$f"
done
check footer-120-unchanged "$(foot docker 120)" "$(foot podman 120)"
PS_VARIANT=podman

finish
