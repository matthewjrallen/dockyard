#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "Usage: scripts/release.sh VERSION [--build NUMBER] [--notes FILE] [--dry-run | --publish]"; }
die() { echo "$*" >&2; exit 1; }
version=${1:-}
if [[ -z "$version" || "$version" == "--help" ]]; then usage; exit 0; fi
shift
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "Use a stable semantic version such as 1.0.1."
build=${DOCKYARD_BUILD:-}
notes=
publish=false
dry=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --build) [[ $# -ge 2 ]] || die "--build requires a number."; build=$2; shift ;;
        --notes) [[ $# -ge 2 ]] || die "--notes requires a file."; notes=$2; shift ;;
        --publish) publish=true ;;
        --dry-run) dry=true ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
if $dry && $publish; then die "Choose --dry-run or --publish."; fi
if [[ -z "$build" ]]; then
    if [[ "$version" == 1.0.0 ]]; then build=1; else die "Supply an increasing --build number."; fi
fi
[[ "$build" =~ ^[1-9][0-9]{0,14}$ ]] || die "Use a positive 1–15 digit build number."
[[ -z "$notes" || -f "$notes" ]] || die "Release notes file does not exist."
tag="v$version"
name="Dockyard-$version"
destination="$PWD/dist/$name"
if $dry; then
    printf 'Would test and build Dockyard %s (%s), package a universal DMG and ZIP, and prepare a signed appcast when configured.\n' "$version" "$build"
    exit 0
fi
if [[ -f Config/Release.local.env ]]; then
    set -a
    source Config/Release.local.env
    set +a
fi
repo=${DOCKYARD_GITHUB_REPO:-}
feed=${DOCKYARD_FEED_URL:-}
public=${DOCKYARD_PUBLIC_KEY:-}
account=${DOCKYARD_SPARKLE_ACCOUNT:-dockyard}
private=${DOCKYARD_SPARKLE_PRIVATE_KEY:-}
configured=false
if [[ -n "$repo" || -n "$feed" || -n "$public" ]]; then
    [[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9._-]+$ && "$feed" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]*appcast\.xml$ && -n "$public" ]] ||
        die "Set all three release settings: GitHub repository, HTTPS appcast URL, and EdDSA public key."
    configured=true
fi
if $publish; then
    $configured || die "Publication requires full Sparkle and GitHub configuration."
    command -v gh >/dev/null || die "Install and authenticate GitHub CLI."
    [[ -z "$(git status --porcelain)" ]] || die "Publish from a clean, committed checkout."
    sha=$(git rev-parse --verify HEAD)
    if git show-ref --tags --verify --quiet "refs/tags/$tag"; then die "Tag $tag already exists locally."; fi
    remote_tags=$(git ls-remote --tags "https://github.com/$repo.git" "refs/tags/$tag")
    [[ -z "$remote_tags" ]] || die "Tag $tag already exists remotely."
    if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then die "Release $tag already exists."; fi
fi
[[ ! -e "$destination" ]] || die "Release output already exists: $destination"
mkdir -p dist .build
stage=$(mktemp -d "$PWD/dist/.release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
if [[ -n "$notes" ]]; then
    cp "$notes" "$stage/$name.md"
else
    awk -v target="$version" '/^## / { if (started) exit; if ($2 == target || $2 == "[" target "]") started=1; next; } started' CHANGELOG.md > "$stage/$name.md"
fi
[[ -s "$stage/$name.md" ]] || die "Add a changelog section for $version or pass --notes FILE."
prior=
if $configured; then
    mkdir "$stage/appcast"
    if $publish; then
        metadata=$(gh api "repos/$repo/contents/appcast.xml?ref=gh-pages")
        feed_sha=$(printf '%s' "$metadata" | python3 -c 'import sys,json; print(json.load(sys.stdin)["sha"])')
        printf '%s' "$metadata" | python3 -c 'import sys,json,base64; sys.stdout.buffer.write(base64.b64decode(json.load(sys.stdin)["content"]))' > "$stage/prior.xml"
        prior="$stage/prior.xml"
    elif [[ -n "${DOCKYARD_PREVIOUS_APPCAST:-}" ]]; then
        prior="$DOCKYARD_PREVIOUS_APPCAST"
    fi
    if [[ -n "$prior" ]]; then
        python3 scripts/appcast.py prior "$prior" "$version" "$build"
        cp "$prior" "$stage/appcast/appcast.xml"
    fi
fi
scripts/test.sh
scripts/test-release.sh
export DOCKYARD_VERSION="$version" DOCKYARD_BUILD="$build" DOCKYARD_GITHUB_REPO="$repo" DOCKYARD_FEED_URL="$feed" DOCKYARD_PUBLIC_KEY="$public"
scripts/build.sh universal
scripts/package.sh .build/dockyard/Dockyard.app "$stage"
if $configured; then
    ln "$stage/$name.zip" "$stage/appcast/$name.zip"
    cp "$stage/$name.md" "$stage/appcast/$name.md"
    prefix="https://github.com/$repo/releases/download/$tag"
    args=(--account "$account" --versions "$build" --maximum-versions 0 --maximum-deltas 0 --download-url-prefix "$prefix/"
          --embed-release-notes --link "https://github.com/$repo" "$stage/appcast")
    if [[ -n "$private" ]]; then
        printf '%s' "$private" | .deps/sparkle/bin/generate_appcast --ed-key-file - "${args[@]}"
    else
        .deps/sparkle/bin/generate_appcast "${args[@]}"
    fi
    unset private DOCKYARD_SPARKLE_PRIVATE_KEY
    cp "$stage/appcast/appcast.xml" "$stage/appcast.xml"
    signature=$(python3 scripts/appcast.py verify "$stage/appcast.xml" "$prior" "$version" "$build" "$stage/$name.zip" "$prefix/$name.zip")
    xcrun swiftc scripts/verify-update.swift -o "$stage/verify-update"
    "$stage/verify-update" "$stage/$name.zip" "$public" "$signature"
fi
mkdir "$destination"
for artifact in "$stage/$name".{dmg,zip,md} "$stage/$name-checksums.txt"; do ln "$artifact" "$destination/"; done
if $configured; then ln "$stage/appcast.xml" "$destination/"; fi
if $publish; then
    gh release create "$tag" --repo "$repo" --target "$sha" --draft --title "Dockyard $version" --notes-file "$stage/$name.md" \
        "$stage/$name.dmg" "$stage/$name.zip" "$stage/$name-checksums.txt"
    gh release edit "$tag" --repo "$repo" --draft=false
    for asset in "$name.dmg" "$name.zip" "$name-checksums.txt"; do
        curl --fail --silent --show-error --location --retry 5 "$prefix/$asset" -o "$stage/public-$asset"
        cmp "$stage/$asset" "$stage/public-$asset"
    done
    python3 - "$stage/appcast.xml" "$feed_sha" "$tag" > "$stage/feed-upload.json" <<'PYTHON'
from pathlib import Path
import base64
import json
import sys

print(json.dumps(dict(
    message=f"Publish Dockyard appcast for {sys.argv[3]}",
    content=base64.b64encode(Path(sys.argv[1]).read_bytes()).decode(),
    sha=sys.argv[2], branch="gh-pages",
)))
PYTHON
    gh api --method PUT "repos/$repo/contents/appcast.xml" --input "$stage/feed-upload.json" >/dev/null
    for attempt in {1..12}; do
        if curl --fail --silent --show-error --location "$feed?dockyard=$tag" -o "$stage/public-appcast.xml" &&
           cmp -s "$stage/appcast.xml" "$stage/public-appcast.xml"; then
            echo "Published and verified the $tag release and appcast."
            exit 0
        fi
        sleep 10
    done
    die "Release assets verified. GitHub Pages has not served the new appcast yet. Inspect the Pages deployment."
fi
if ! $configured; then echo "Local artifacts prepared without an EdDSA update signature or appcast."; fi
echo "$destination"
