#!/usr/bin/env bash
# Checks that kontop and kontop.ps1 carry the same version, so a release cannot
# bump one and forget the other. Usage: check-version.sh [DIR] (default: the
# repository this script belongs to).
dir=${1:-$(cd "$(dirname "$0")/.." && pwd)}

# tr: kontop.ps1 has CRLF line endings in a Windows checkout
bash_v=$(tr -d '\r' < "$dir/kontop" | sed -n 's/^KONTOP_VERSION="\([^"]*\)"$/\1/p')
ps_v=$(tr -d '\r' < "$dir/kontop.ps1" | sed -n "s/^\$script:KontopVersion = '\([^']*\)'\$/\1/p")

if [ -z "$bash_v" ]; then
  echo "version not found in kontop" >&2; exit 1
fi
if [ -z "$ps_v" ]; then
  echo "version not found in kontop.ps1" >&2; exit 1
fi
if [ "$bash_v" != "$ps_v" ]; then
  echo "kontop says $bash_v, kontop.ps1 says $ps_v: set the same version in both files." >&2; exit 1
fi
echo "kontop and kontop.ps1 are both at $bash_v"
