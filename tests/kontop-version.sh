#!/usr/bin/env bash
# Checks the bash version handling: --version, unknown options, help title.
source "$(dirname "$0")/helpers.sh"
V=$KONTOP_VERSION_UNDER_TEST
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "FAIL KONTOP_VERSION not found in kontop: <$V>"; exit 1; }
errf=$TMP/err
out=$("$BASH" "$here/kontop" --version 2>"$errf"); code=$?
check version-stdout-only "kontop $V" "$out"
check version-exit 0 "$code"
case "$(cat "$errf")" in
  "A newer version is available: "*|"This is the latest version."|"Could not check for a newer version."*) check version-check-line ok ok ;;
  *) check version-check-line "a check line" "$(cat "$errf")" ;;
esac

# --help and -h: usage on stdout, exit 0, with the launch name
expected_help() {
  printf '%s\n' "$1 $V - interactive container monitor for docker and podman" "" \
    "Usage: $1 [--version | --help]" \
    "  --version   print the version and check for a newer release" \
    "  --help, -h  show this help" "" \
    "Environment: CONTAINER_ENGINE=docker|podman  KONTOP_SORT=name|cpu|mem  KONTOP_INFRA=show|hide" \
    "Inside $1 press ? to see the keys."
}
out=$("$BASH" "$here/kontop" --help < /dev/null); code=$?
check help-text "$(expected_help kontop)" "$out"
check help-exit 0 "$code"
out=$("$BASH" "$here/kontop" -h < /dev/null); check h-text "$(expected_help kontop)" "$out"
"$BASH" "$here/kontop" --help x >/dev/null 2>&1; check help-extra-exit 2 "$?"
pdir=$TMP/p; mkdir "$pdir"; cp "$here/kontop" "$pdir/ptop"
out=$("$BASH" "$pdir/ptop" --help < /dev/null); check help-launch-name "$(expected_help ptop)" "$out"

# the check, without network: fetch_url is replaced
source "$KONTOP_LIB"
need update_message latest_release_tag
keep_real fetch_url
newer='A newer version is available: %s - https://github.com/peppepace/kontop/releases/latest'
um() { update_message "$1" "$2" "$3"; printf '%s' "$R_MSG"; }
check msg-newer "$(printf "$newer" 1.2.0)" "$(um 1.1.0 v1.2.0 ok)"
check msg-numeric "$(printf "$newer" 1.10.0)" "$(um 1.9.0 v1.10.0 ok)"
check msg-same 'This is the latest version.' "$(um 1.1.0 v1.1.0 ok)"
check msg-local-newer 'This is the latest version.' "$(um 1.2.0 v1.1.0 ok)"
for tag in '' 'v1.2' $'v1.2.0\e[31m' '<html>' '1.2.0'; do
  check "msg-odd <$tag>" 'Could not check for a newer version.' "$(um 1.1.0 "$tag" ok)"
done
check msg-missing 'Could not check for a newer version: curl or wget is needed.' "$(um 1.1.0 '' missing)"
fetch_url() { printf '{\n  "url": "x",\n  "tag_name": "v1.2.0",\n  "name": "kontop 1.2.0"\n}\n'; }
latest_release_tag; check tag-read "v1.2.0 ok" "$R_TAG $R_FETCH"
fetch_url() { printf '{"name": "x"}\n'; }
latest_release_tag; check tag-absent " ok" "$R_TAG $R_FETCH"
fetch_url() { return 1; }
latest_release_tag; check tag-failed " failed" "$R_TAG $R_FETCH"
fetch_url() { return 2; }
latest_release_tag; check tag-missing " missing" "$R_TAG $R_FETCH"
unset -f fetch_url
( PATH=/nonexistent; real_fetch_url https://example.invalid >/dev/null 2>&1; exit $? ); check no-tool-code 2 "$?"
# the limits passed to the tools: whole request 5 s, 1 MB, no wget retries
argsf=$TMP/args
curl() { printf '%s ' "$@" > "$argsf"; }
real_fetch_url https://x.invalid; a=$(cat "$argsf")
[[ "$a" == *"--max-time 5 "* && "$a" == *"--max-filesize 1000000 "* ]] && check curl-limits ok ok || check curl-limits "--max-time 5 --max-filesize 1000000" "$a"
unset -f curl
wget() { printf '%s ' "$@" > "$argsf"; }
( PATH=/nonexistent; real_fetch_url https://x.invalid ); a=$(cat "$argsf")
[[ "$a" == *"--timeout=5 "* && "$a" == *"--tries=1 "* ]] && check wget-limits ok ok || check wget-limits "--timeout=5 --tries=1" "$a"
unset -f wget
err=$("$BASH" "$here/kontop" --bogus 2>&1 >/dev/null); code=$?
check bogus-exit 2 "$code"
check bogus-text "Error: unknown option '--bogus'. Usage: kontop [--version | --help]" "$err"
err=$("$BASH" "$here/kontop" $'--x\e]0;X\a' 2>&1 >/dev/null)
check option-filtered "Error: unknown option '--x]0;X'. Usage: kontop [--version | --help]" "$err"
err=$("$BASH" "$here/kontop" --version more 2>&1 >/dev/null); code=$?
check extra-exit 2 "$code"
title=$(LC_ALL=$UTF8_LOCALE "$BASH" -c 'source "$1"; SELF=kontop; read_seq() { :; }; show_help < /dev/null' _ "$KONTOP_LIB" | plain | grep -m1 'keys')
check help-title " kontop $V — keys" "$title"
finish
