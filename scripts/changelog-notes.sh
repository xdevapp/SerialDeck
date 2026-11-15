#!/bin/bash
# Prints the body of the "## [X.Y.Z]" section of CHANGELOG.md; exits 1 if there is none.
set -euo pipefail
cd "$(dirname "$0")/.."
notes=$(awk -v h="## [${1#v}]" 'index($0, h) == 1 { on = 1; next } /^## \[/ { on = 0 } on' CHANGELOG.md)
[[ -n "${notes//[[:space:]]/}" ]] || { echo "no CHANGELOG.md section for ${1#v}" >&2; exit 1; }
printf '%s\n' "$notes"
