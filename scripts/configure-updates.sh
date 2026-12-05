#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stable_repo=$(plutil -extract DockyardRepositoryURL raw Config/Info.plist)
stable_repo=${stable_repo#https://github.com/}
stable_feed=$(plutil -extract SUFeedURL raw Config/Info.plist)
repo=${1:-$stable_repo}
feed=${2:-$stable_feed}
[[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9._-]+$ && "$feed" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]*appcast\.xml$ ]] ||
    { echo "Usage: scripts/configure-updates.sh [OWNER/REPOSITORY HTTPS_APPCAST_URL]" >&2; exit 2; }
target=Config/Release.local.env
[[ ! -e "$target" ]] || { echo "Update existing configuration in $target." >&2; exit 1; }
scripts/dependencies.sh
account=${DOCKYARD_SPARKLE_ACCOUNT:-dockyard}
if [[ "$feed" == "$stable_feed" || "$account" == dockyard ]]; then
    [[ "$repo" == "$stable_repo" && "$feed" == "$stable_feed" && "$account" == dockyard ]] ||
        { echo "Use a separate feed and Keychain account to stage updates." >&2; exit 1; }
    key=$(.deps/sparkle/bin/generate_keys --account "$account" -p) ||
        { echo "Restore Dockyard’s existing signing key from backup." >&2; exit 1; }
    [[ "$key" == "$(plutil -extract SUPublicEDKey raw Config/Info.plist)" ]] ||
        { echo "The Dockyard signing key differs from the embedded public key." >&2; exit 1; }
else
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
