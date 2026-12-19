# Shared by the bash suites. Load it first:  source "$(dirname "$0")/helpers.sh"
# The suites run on bash 3.2 (macOS) too: no source <(...), no bash 4 features.

here=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/kontop-test.XXXXXX")
fails=0 passes=0 FINISHED=0
# A suite that ends without finish (or skip_suite) fails: its checks were not counted.
on_exit() {
  local code=$?
  rm -rf "$TMP"
  if (( code == 0 && !FINISHED )); then
    echo "FAIL $(basename "$0") ended without finish"
    exit 1
  fi
}
trap on_exit EXIT

# The functions of kontop, without its main program. It must be sourced at the
# top level of the suite, not inside a function: a 'declare' run inside a
# function makes the variable local to it.
#   source "$KONTOP_LIB"; need draw
KONTOP_LIB=$TMP/lib.sh
sed -n '1,/^# ---------------- PREREQUISITES/p' "$here/kontop" | tr -d '\r' > "$KONTOP_LIB"

# need FN...: stops the suite if a function is missing (kontop not loaded, or renamed)
need() {
  local f
  for f in "$@"; do
    declare -F "$f" > /dev/null || { echo "FAIL $f is missing: kontop not loaded?"; exit 1; }
  done
}
# keep_real FN...: keeps FN as real_FN, before the suite replaces FN with a fake
keep_real() {
  local f
  for f in "$@"; do need "$f"; eval "real_$(declare -f "$f")"; done
}

# The version in kontop, for the checks that print it.
KONTOP_VERSION_UNDER_TEST=$(tr -d '\r' < "$here/kontop" | sed -n 's/^KONTOP_VERSION="\(.*\)"$/\1/p')

check() {
  if [[ "$2" == "$3" ]]; then echo "PASS $1"; passes=$((passes + 1))
  else echo "FAIL $1: expected <$2> got <$3>"; fails=$((fails + 1)); fi
}
# has NAME NEEDLE TEXT: TEXT contains NEEDLE
has() {
  if [[ "$3" == *"$2"* ]]; then echo "PASS $1"; passes=$((passes + 1))
  else echo "FAIL $1: <$2> not in the output"; fails=$((fails + 1)); fi
}

# The suite ends here: exit status 0 only if no check failed.
finish() {
  echo "$passes passed, $fails failed"
  FINISHED=1
  (( fails == 0 )) && exit 0
  exit 1
}

# The suite cannot run here (exit status 77, the usual "skipped" code).
skip_suite() {
  echo "SKIP $(basename "$0"): $1"
  exit 77
}

# Text without colours and other CSI sequences, from stdin.
plain() { sed "s/$(printf '\033')\[[0-9;?]*[A-Za-z]//g"; }

# A UTF-8 locale of this machine: C.UTF-8 is missing on older macOS. Where
# 'locale -a' does not exist (Alpine), C.UTF-8 is used as it is.
utf8_locale() {
  local all l
  all=$(locale -a 2> /dev/null) || { echo C.UTF-8; return; }
  [[ -z "$all" ]] && { echo C.UTF-8; return; }
  for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
    grep -qx "$l" <<< "$all" && { echo "$l"; return; }
  done
  grep -i -m1 'utf-*8$' <<< "$all"
}
UTF8_LOCALE=$(utf8_locale)

# have_pty: true if script(1) can make a real terminal here. Its options differ
# between Linux (util-linux) and macOS/BSD: PTY_STYLE says which.
have_pty() {
  if script -qec true /dev/null > /dev/null 2>&1; then PTY_STYLE=linux
  else
    case "$(uname -s)" in
      Darwin|*BSD) PTY_STYLE=bsd ;;
      *) return 1 ;;
    esac
  fi
}
# need_pty: the whole suite needs a real terminal; skipped without one.
need_pty() { have_pty || skip_suite "no script(1) to make a terminal"; }
# in_pty CMD: runs the shell command CMD on a new terminal; stdin goes to it.
# Quote the words of CMD with q: in_pty "$(q "$BASH" "$0")".
q() { printf '%q ' "$@"; }
in_pty() {
  if [[ "$PTY_STYLE" == linux ]]; then script -qec "$1" /dev/null
  else script -q /dev/null "$BASH" -c "$1"; fi
}
