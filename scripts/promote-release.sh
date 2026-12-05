#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 1 && "$1" == v* ]] || { echo "Usage: scripts/promote-release.sh vVERSION" >&2; exit 2; }
exec scripts/release.sh "${1#v}" --promote
