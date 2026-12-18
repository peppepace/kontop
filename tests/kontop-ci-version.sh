#!/usr/bin/env bash
# Checks .github/check-version.sh with fake files.
source "$(dirname "$0")/helpers.sh"
script="$here/.github/check-version.sh"

# run NAME BASHLINE PSLINE: fake kontop and kontop.ps1 (CRLF), sets OUT ERR CODE
run() {
  local d; d=$(mktemp -d)
  printf '#!/usr/bin/env bash\n# Same version\n%s\nX=1\n' "$1" > "$d/kontop"
  printf '# comment\r\n%s\r\n$x = 1\r\n' "$2" > "$d/kontop.ps1"
  OUT=$("$BASH" "$script" "$d" 2>"$d/err"); CODE=$?
  ERR=$(cat "$d/err"); rm -rf "$d"
}

run 'KONTOP_VERSION="1.3.1"' "\$script:KontopVersion = '1.3.1'"
check same-code 0 "$CODE"
check same-out 'kontop and kontop.ps1 are both at 1.3.1' "$OUT"
check same-err '' "$ERR"

run 'KONTOP_VERSION="1.4.0"' "\$script:KontopVersion = '1.3.1'"
check differ-code 1 "$CODE"
check differ-err 'kontop says 1.4.0, kontop.ps1 says 1.3.1: set the same version in both files.' "$ERR"
check differ-out '' "$OUT"

run 'KONTOP_VER="1.3.1"' "\$script:KontopVersion = '1.3.1'"
check missing-bash-code 1 "$CODE"
check missing-bash-err 'version not found in kontop' "$ERR"

run 'KONTOP_VERSION="1.3.1"' "\$script:Version = '1.3.1'"
check missing-ps-code 1 "$CODE"
check missing-ps-err 'version not found in kontop.ps1' "$ERR"

run 'KONTOP_VERSION=""' "\$script:KontopVersion = ''"
check empty-code 1 "$CODE"
check empty-err 'version not found in kontop' "$ERR"

run 'KONTOP_VERSION="1.3.1"'$'\n''KONTOP_VERSION="1.3.1"' "\$script:KontopVersion = '1.3.1'"
check twice-bash-code 1 "$CODE"
check twice-bash-err 'version found 2 times in kontop, expected once' "$ERR"

run 'KONTOP_VERSION="1.3.1"' "\$script:KontopVersion = '1.3.1'"$'\r\n'"\$script:KontopVersion = '1.3.1'"
check twice-ps-code 1 "$CODE"
check twice-ps-err 'version found 2 times in kontop.ps1, expected once' "$ERR"

out=$("$BASH" "$script" 2>&1); code=$?
check real-code 0 "$code"
check real-out "kontop and kontop.ps1 are both at $(sed -n 's/^KONTOP_VERSION="\(.*\)"$/\1/p' "$here/kontop")" "$out"

finish
