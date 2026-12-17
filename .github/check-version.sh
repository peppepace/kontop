#!/usr/bin/env bash
# Checks that kontop and kontop.ps1 carry the same version, so a release cannot
# bump one and forget the other. Usage: check-version.sh [DIR] (default: the
# repository this script belongs to).
dir=${1:-$(cd "$(dirname "$0")/.." && pwd)}

# version_of FILE SED_SCRIPT: prints the one version found in FILE, or fails
# with a message if there is none or more than one.
version_of() {
  local found count
  # tr: kontop.ps1 has CRLF line endings in a Windows checkout
  found=$(tr -d '\r' < "$dir/$1" | sed -n "$2")
  count=$(printf '%s' "$found" | grep -c .)
  if [ "$count" -eq 0 ]; then
    echo "version not found in $1" >&2; return 1
  elif [ "$count" -gt 1 ]; then
    echo "version found $count times in $1, expected once" >&2; return 1
  fi
  printf '%s' "$found"
}

bash_v=$(version_of kontop 's/^KONTOP_VERSION="\([^"]*\)"$/\1/p') || exit 1
ps_v=$(version_of kontop.ps1 "s/^\$script:KontopVersion = '\([^']*\)'\$/\1/p") || exit 1

if [ "$bash_v" != "$ps_v" ]; then
  echo "kontop says $bash_v, kontop.ps1 says $ps_v: set the same version in both files." >&2; exit 1
fi
echo "kontop and kontop.ps1 are both at $bash_v"
