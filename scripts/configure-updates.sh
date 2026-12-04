#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=${1:-}
feed=${2:-}
[[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9._-]+$ && "$feed" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]*appcast\.xml$ ]] ||
    { echo "Usage: scripts/configure-updates.sh OWNER/REPOSITORY HTTPS_APPCAST_URL" >&2; exit 2; }
target=Config/Release.local.env
[[ ! -e "$target" ]] || { echo "Update existing configuration in $target." >&2; exit 1; }
scripts/dependencies.sh
account=${DOCKYARD_SPARKLE_ACCOUNT:-dockyard}
if ! key=$(.deps/sparkle/bin/generate_keys --account "$account" -p 2>/dev/null) || [[ -z "$key" ]]; then
    .deps/sparkle/bin/generate_keys --account "$account" >/dev/null
    key=$(.deps/sparkle/bin/generate_keys --account "$account" -p)
fi
(
    umask 077
    set -o noclobber
    printf 'DOCKYARD_GITHUB_REPO=%q\nDOCKYARD_FEED_URL=%q\nDOCKYARD_PUBLIC_KEY=%q\nDOCKYARD_SPARKLE_ACCOUNT=%q\n' \
        "$repo" "$feed" "$key" "$account" > "$target"
)
echo "Saved public release settings to $target. The private key stays in Keychain."
