#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
usage() {
    echo "Usage: scripts/release.sh VERSION [--build NUMBER] [--notes FILE] [--stable] [--dry-run | --publish | --promote | --sync]"
}
die() { echo "$*" >&2; exit 1; }
version=${1:-}
if [[ -z "$version" || "$version" == "--help" ]]; then usage; exit 0; fi
shift
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "Use a semantic version such as 1.2.1."
build=${DOCKYARD_BUILD:-}
notes=
mode=prepare
requested_channel=beta
packaged_as_prerelease=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --build) [[ $# -ge 2 ]] || die "--build requires a number."; build=$2; shift ;;
        --notes) [[ $# -ge 2 ]] || die "--notes requires a file."; notes=$2; shift ;;
        --stable) requested_channel=stable; packaged_as_prerelease=0 ;;
        --dry-run|--publish|--promote|--sync)
            [[ "$mode" == prepare ]] || die "Choose one release action."
            mode=${1#--}
            ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
if [[ "$requested_channel" == stable && ( "$mode" == promote || "$mode" == sync ) ]]; then
    die "Use --stable only when preparing or publishing a release."
fi
committed_version=$(awk '$1 == "MARKETING_VERSION" {print $3}' Config/Release.xcconfig)
committed_build=$(awk '$1 == "CURRENT_PROJECT_VERSION" {print $3}' Config/Release.xcconfig)
if [[ "$mode" != promote && "$mode" != sync ]]; then
    if [[ -z "$build" && "$version" == "$committed_version" ]]; then build=$committed_build; fi
    if [[ -z "$build" && "$version" == 1.0.0 ]]; then build=1; fi
    [[ "$build" =~ ^[1-9][0-9]{0,14}$ ]] || die "Use a positive 1–15 digit build number."
fi
[[ -z "$notes" || -f "$notes" ]] || die "Release notes file does not exist."
tag="v$version"
name="Dockyard-$version"
destination="$PWD/dist/$name"
if [[ "$mode" == dry-run ]]; then
    printf 'Would test and package Dockyard %s (%s) and verify the signed %s appcast. No remote changes.\n' "$version" "$build" "$requested_channel"
    exit 0
fi

if [[ -f Config/Release.local.env ]]; then
    set -a
    source Config/Release.local.env
    set +a
fi
# Sparkle authenticates these releases with EdDSA. Use the ad hoc packaging defaults.
unset DOCKYARD_SIGN_IDENTITY DOCKYARD_NOTARY_PROFILE
production_repo=$(plutil -extract DockyardRepositoryURL raw Config/Info.plist)
production_repo=${production_repo#https://github.com/}
production_feed=$(plutil -extract SUFeedURL raw Config/Info.plist)
production_key=$(plutil -extract SUPublicEDKey raw Config/Info.plist)
repo=${DOCKYARD_GITHUB_REPO:-$production_repo}
feed=${DOCKYARD_FEED_URL:-$production_feed}
public=${DOCKYARD_PUBLIC_KEY:-$production_key}
account=${DOCKYARD_SPARKLE_ACCOUNT:-dockyard}
private=${DOCKYARD_SPARKLE_PRIVATE_KEY:-}
unset DOCKYARD_SPARKLE_PRIVATE_KEY
[[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9._-]+$ && "$feed" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]*appcast\.xml$ && -n "$public" ]] ||
    die "Set a GitHub repository, HTTPS appcast URL, and EdDSA public key."

sparkle() {
    local tool=$1
    shift
    if [[ -n "$private" ]]; then
        printf '%s\n' "$private" | ".deps/sparkle/bin/$tool" --ed-key-file - "$@"
    else
        ".deps/sparkle/bin/$tool" --account "$account" "$@"
    fi
}

sha=$(git rev-parse --verify HEAD)
if [[ "$mode" != prepare ]]; then
    [[ "$repo" == "$production_repo" && "$feed" == "$production_feed" && "$public" == "$production_key" ]] ||
        die "Publish using the repository, appcast URL and public key in Config/Info.plist."
    gh auth status --hostname github.com >/dev/null || die "Authenticate GitHub CLI with repository release and Pages permissions."
fi
if [[ "$mode" == publish ]]; then
    [[ "$version" == "$committed_version" && "$build" == "$committed_build" && "$build" -gt 2 ]] ||
        die "Commit the release version and build number in Config/Release.xcconfig. Use a build above 2."
    [[ -z "$(git status --porcelain)" ]] || die "Publish from a clean, committed checkout."
    [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" == "$sha" ]] || die "Check out the pushed release tag $tag."
    comparison=$(gh api "repos/$repo/compare/$sha...main" --jq .status)
    [[ "$comparison" == ahead || "$comparison" == identical ]] || die "The release commit must be on GitHub main."
fi

mkdir -p dist .build
stage=$(mktemp -d "$PWD/dist/.release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
scripts/dependencies.sh
xcrun swiftc -module-cache-path "$PWD/.build/dockyard/ModuleCache" scripts/verify-update.swift -o "$stage/verify-update"
echo "Verify Dockyard's Sparkle signing key" > "$stage/key-check"
signature=$(sparkle sign_update -p "$stage/key-check")
"$stage/verify-update" "$stage/key-check" "$public" "$signature"

https() {
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' "$@"
}
prefix="https://github.com/$repo/releases/download/$tag"
mkdir "$stage/appcast"
prior=
if [[ "$mode" != prepare ]]; then
    gh api "repos/$repo/contents/appcast.xml?ref=gh-pages" > "$stage/feed.json"
    feed_sha=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"])' < "$stage/feed.json")
    python3 -c 'import sys,json,base64; sys.stdout.buffer.write(base64.b64decode(json.load(sys.stdin)["content"]))' < "$stage/feed.json" > "$stage/prior.xml"
    prior="$stage/prior.xml"
elif [[ -n "${DOCKYARD_PREVIOUS_APPCAST:-}" ]]; then
    prior="$DOCKYARD_PREVIOUS_APPCAST"
fi
if [[ -n "$prior" ]]; then sparkle sign_update --verify "$prior"; fi

has_entry=false
if [[ -n "$prior" ]] && python3 scripts/appcast.py contains "$prior" "$version"; then
    has_entry=true
fi
if [[ "$mode" == promote || "$mode" == sync ]]; then
    if ! $has_entry; then
        [[ "$mode" == sync ]] && { echo "$tag does not have a managed Sparkle entry."; exit 0; }
        die "Publish and verify the pre-release appcast entry before promoting $tag."
    fi
elif ! $has_entry && [[ -n "$prior" ]]; then
    python3 scripts/appcast.py prior "$prior" "$version" "$build"
fi

asset_names=("$name.dmg" "$name.zip" "$name-checksums.txt")
signature_asset="$name-sparkle-signature.txt"
release_exists=false
release_draft=false
if [[ "$mode" != prepare ]]; then
    gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[] | {tag_name, prerelease, draft, id}' > "$stage/releases.ndjson"
    release_row=$(jq -cs --arg tag "$tag" '.[] | select(.tag_name == $tag)' "$stage/releases.ndjson")
    if [[ -n "$release_row" ]]; then
        release_exists=true
        release_draft=$(jq -r .draft <<< "$release_row")
        if [[ "$mode" == publish ]] && ! $release_draft && ! $has_entry; then
            expected_prerelease=false
            if [[ "$requested_channel" == beta ]]; then expected_prerelease=true; fi
            [[ "$(jq -r .prerelease <<< "$release_row")" == "$expected_prerelease" ]] ||
                die "Resume publication with the original release channel."
        fi
    fi
    if ! $has_entry; then
        python3 scripts/appcast.py guard-releases "$stage/releases.ndjson" "$tag" "$prior"
    fi
fi

verify_assets() {
    local path=$1 signature=$2
    python3 scripts/appcast.py checksums "$path/$name-checksums.txt" "$name"
    (cd "$path" && shasum -a 256 --check "$name-checksums.txt")
    "$stage/verify-update" "$path/$name.zip" "$public" "$signature"
}

verify_production_bundle() {
    local path=$1 extracted
    extracted=$(mktemp -d "$stage/bundle.XXXXXX")
    ditto -x -k "$path/$name.zip" "$extracted"
    local app="$extracted/Dockyard.app" plist="$extracted/Dockyard.app/Contents/Info.plist"
    [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" &&
       "$(plutil -extract DockyardSourceCommit raw "$plist")" == "$sha" &&
       "$(plutil -extract CFBundleVersion raw "$plist")" == "$build" &&
       "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$(plutil -extract CFBundleIdentifier raw Config/Info.plist)" &&
       "$(plutil -extract SUPublicEDKey raw "$plist")" == "$public" &&
       "$(plutil -extract SUFeedURL raw "$plist")" == "$feed" ]] ||
        die "The staged app does not match the release tag or production Sparkle configuration."
    local prerelease
    prerelease=$(plutil -extract DockyardPackagedAsPrerelease raw "$plist" 2>/dev/null || true)
    if [[ "$packaged_as_prerelease" == 1 ]]; then
        [[ "$prerelease" == true ]] || die "The staged app is missing its pre-release metadata."
    else
        [[ "$prerelease" != true ]] || die "Build a stable app before publishing a stable release."
    fi
    codesign --verify --deep --strict "$app"
    hdiutil verify "$path/$name.dmg"
    xcrun lipo "$app/Contents/MacOS/Dockyard" -verify_arch arm64
    xcrun lipo "$app/Contents/MacOS/Dockyard" -verify_arch x86_64
}

generate_appcast() {
    local archive_dir=$1 channel=$2
    local channel_args=()
    if [[ "$channel" == beta ]]; then channel_args=(--channel beta); fi
    if [[ -n "$prior" ]]; then cp "$prior" "$stage/appcast/appcast.xml"; fi
    ln "$archive_dir/$name.zip" "$stage/appcast/$name.zip"
    cp "$archive_dir/$name.md" "$stage/appcast/$name.md"
    sparkle generate_appcast --versions "$build" --maximum-versions 0 --maximum-deltas 0 \
        --download-url-prefix "$prefix/" --embed-release-notes --link "https://github.com/$repo" \
        ${channel_args[@]+"${channel_args[@]}"} "$stage/appcast" >&2
    sparkle sign_update --verify "$stage/appcast/appcast.xml" >&2
    python3 scripts/appcast.py verify "$stage/appcast/appcast.xml" "$prior" "$version" "$build" "$archive_dir/$name.zip" "$prefix/$name.zip" "$channel"
}

if [[ "$mode" == prepare ]] || { [[ "$mode" == publish ]] && { ! $release_exists || $release_draft; }; }; then
    ! $has_entry || die "An unpublished release cannot already be in the appcast."
    if [[ ! -d "$destination" ]]; then
        if [[ "$mode" == publish ]]; then
            if $release_draft; then
                count=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets | length')
                [[ "$count" == 0 ]] || die "Restore the original signed release files before resuming the partial draft."
            fi
        fi
        if [[ -n "$notes" ]]; then
            cp "$notes" "$stage/$name.md"
        else
            awk -v target="$version" '/^## / { if (started) exit; if ($2 == target || $2 == "[" target "]") started=1; next; } started' CHANGELOG.md > "$stage/$name.md"
        fi
        [[ -s "$stage/$name.md" ]] || die "Add a changelog section for $version or pass --notes FILE."
        scripts/test.sh
        scripts/test-release.sh
        export DOCKYARD_PACKAGED_AS_PRERELEASE="$packaged_as_prerelease" DOCKYARD_SOURCE_COMMIT="$sha"
        export DOCKYARD_VERSION="$version" DOCKYARD_BUILD="$build" DOCKYARD_GITHUB_REPO="$repo" DOCKYARD_FEED_URL="$feed" DOCKYARD_PUBLIC_KEY="$public"
        scripts/build.sh universal
        Tests/Integration/sparkle-appcast.sh
        Tests/Integration/terminal-smoke.sh
        scripts/package.sh .build/dockyard/Dockyard.app "$stage"
        signature=$(generate_appcast "$stage" "$requested_channel")
        printf '%s\n' "$signature" > "$stage/$signature_asset"
        verify_assets "$stage" "$signature"
        if [[ "$mode" == publish ]]; then verify_production_bundle "$stage"; fi
        mkdir "$destination"
        for asset in "${asset_names[@]}" "$signature_asset" "$name.md"; do ln "$stage/$asset" "$destination/"; done
        cp "$stage/appcast/appcast.xml" "$destination/appcast.xml"
    fi
    [[ "$mode" == publish ]] || { echo "$destination"; exit 0; }
    verify_assets "$destination" "$(cat "$destination/$signature_asset")"
    verify_production_bundle "$destination"
    sparkle sign_update --verify "$destination/appcast.xml"
    staged_signature=$(python3 scripts/appcast.py verify "$destination/appcast.xml" "$prior" "$version" "$build" \
        "$destination/$name.zip" "$prefix/$name.zip" "$requested_channel")
    [[ "$staged_signature" == "$(cat "$destination/$signature_asset")" ]] || die "The staged appcast does not match the archive signature."
    prerelease=true
    latest=false
    if [[ "$requested_channel" == stable ]]; then
        prerelease=false
        latest=true
    fi
    if ! $release_exists; then
        gh release create "$tag" --repo "$repo" --verify-tag --draft "--prerelease=$prerelease" --latest=false \
            --title "Dockyard $version" --notes-file "$destination/$name.md"
    fi
    mkdir "$stage/draft-assets"
    for asset in "${asset_names[@]}" "$signature_asset"; do
        uploaded=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name')
        if ! grep -Fxq "$asset" <<< "$uploaded"; then
            gh release upload "$tag" "$destination/$asset" --repo "$repo"
        fi
        gh release download "$tag" --repo "$repo" --pattern "$asset" --dir "$stage/draft-assets"
        cmp "$destination/$asset" "$stage/draft-assets/$asset"
    done
    gh release edit "$tag" --repo "$repo" --draft=false "--prerelease=$prerelease" "--latest=$latest"
fi

# Query the actual status after publication or a GitHub UI edit.
release=$(gh release view "$tag" --repo "$repo" --json isDraft,isPrerelease,body,publishedAt)
[[ "$(jq -r .isDraft <<< "$release")" == false ]] || die "The release is still a draft."
channel=stable
if [[ "$(jq -r .isPrerelease <<< "$release")" == true ]]; then channel=beta; fi
[[ "$mode" != publish || "$channel" == "$requested_channel" || $has_entry == true ]] ||
    die "The GitHub release channel does not match the requested channel."
mkdir "$stage/public"
for asset in "${asset_names[@]}"; do
    https --retry 4 --retry-all-errors "$prefix/$asset" -o "$stage/public/$asset"
done

if $has_entry; then
    signature=$(python3 scripts/appcast.py signature "$prior" "$version")
else
    https --retry 4 --retry-all-errors "$prefix/$signature_asset" -o "$stage/public/$signature_asset"
    signature=$(cat "$stage/public/$signature_asset")
fi
verify_assets "$stage/public" "$signature"
if [[ "$mode" == publish ]]; then verify_production_bundle "$stage/public"; fi

if $has_entry; then
    candidate="$prior"
else
    if [[ -f "$destination/$name.md" ]]; then
        cp "$destination/$name.md" "$stage/public/$name.md"
    else
        jq -r .body <<< "$release" > "$stage/public/$name.md"
    fi
    if [[ ! -f "$stage/appcast/appcast.xml" && -f "$destination/appcast.xml" ]]; then
        sparkle sign_update --verify "$destination/appcast.xml"
        cp "$destination/appcast.xml" "$stage/appcast/appcast.xml"
    fi
    if [[ ! -f "$stage/appcast/appcast.xml" ]]; then
        generated=$(generate_appcast "$stage/public" "$channel")
        [[ "$generated" == "$signature" ]] || die "Sparkle generated a different archive signature."
    else
        generated=$(python3 scripts/appcast.py verify "$stage/appcast/appcast.xml" "$prior" "$version" "$build" "$stage/public/$name.zip" "$prefix/$name.zip" "$channel")
        [[ "$generated" == "$signature" ]] || die "Sparkle generated a different archive signature."
    fi
    candidate="$stage/appcast/appcast.xml"
fi

if [[ "$mode" == promote ]]; then
    latest=$(gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[] | select(.prerelease == false and .draft == false) | .tag_name' |
        python3 -c 'import re, sys; target=tuple(map(int, sys.argv[1].split("."))); print(str(not any(tuple(map(int, line.strip()[1:].split("."))) > target for line in sys.stdin if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+\n?", line))).lower())' "$version")
    gh release edit "$tag" --repo "$repo" --prerelease=false "--latest=$latest"
    channel=stable
fi
gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[] | {tag_name, prerelease, draft}' > "$stage/statuses"
publication=
if ! $has_entry; then publication=$(jq -er .publishedAt <<< "$release"); fi
python3 scripts/appcast.py reconcile "$candidate" "$stage/statuses" "$stage/appcast.xml" "$tag" "$channel" "$publication"
if ! cmp -s "$candidate" "$stage/appcast.xml"; then sparkle sign_update "$stage/appcast.xml"; fi
sparkle sign_update --verify "$stage/appcast.xml"
if ! cmp -s "$prior" "$stage/appcast.xml"; then
    python3 - "$stage/appcast.xml" "$feed_sha" "$tag" > "$stage/upload.json" <<'PYTHON'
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
    gh api --method PUT "repos/$repo/contents/appcast.xml" --input "$stage/upload.json" >/dev/null
fi
verification=$(shasum -a 256 "$stage/appcast.xml" | cut -d ' ' -f1)
for attempt in {1..18}; do
    if https "$feed?dockyard=$verification" -o "$stage/deployed.xml" && cmp -s "$stage/appcast.xml" "$stage/deployed.xml"; then
        echo "Verified $tag ($channel), its public release assets and the deployed Sparkle appcast."
        exit 0
    fi
    sleep 10
done
die "Release assets verified. GitHub Pages has not yet served the signed appcast. Retry the workflow to verify deployment."
