#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
app=${1:-.build/dockyard/Dockyard.app}
[[ -d "$app" ]] || { echo "Build Dockyard.app first." >&2; exit 1; }
scripts/dependencies.sh
mkdir -p .build/sparkle-tests
stage=$(mktemp -d "$PWD/.build/sparkle-tests/appcast.XXXXXX")
trap 'rm -rf "$stage"' EXIT
umask 077
cat > "$stage/key.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
try key.publicKey.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
SWIFT
xcrun swiftc -module-cache-path "$PWD/.build/sparkle-tests/ModuleCache" "$stage/key.swift" -o "$stage/key"
"$stage/key" "$stage/test-key" "$stage/public"
mkdir "$stage/feed"
ditto "$app" "$stage/Dockyard.app"
plist="$stage/Dockyard.app/Contents/Info.plist"
for field in SUPublicEDKey SUFeedURL SUVerifyUpdateBeforeExtraction SURequireSignedFeed; do
    /usr/libexec/PlistBuddy -c "Delete :$field" "$plist" >/dev/null 2>&1 || true
done
/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $(cat "$stage/public")" "$plist"
/usr/libexec/PlistBuddy -c 'Add :SUFeedURL string https://updates.example.invalid/appcast.xml' "$plist"
/usr/libexec/PlistBuddy -c 'Add :SUVerifyUpdateBeforeExtraction bool true' "$plist"
/usr/libexec/PlistBuddy -c 'Add :SURequireSignedFeed bool true' "$plist"

make_update() {
    local version=$1 build=$2
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
    codesign --force --sign - "$stage/Dockyard.app"
    ditto -c -k --sequesterRsrc --keepParent "$stage/Dockyard.app" "$stage/feed/Dockyard-$version.zip"
    echo "Dockyard test release notes for $version." > "$stage/feed/Dockyard-$version.md"
    .deps/sparkle/bin/generate_appcast --ed-key-file "$stage/test-key" --versions "$build" \
        --maximum-versions 0 --maximum-deltas 0 --download-url-prefix "https://updates.example.invalid/v$version/" \
        --embed-release-notes "$stage/feed"
}
make_update 1.0.0 1
cp "$stage/feed/appcast.xml" "$stage/prior.xml"
rm "$stage/feed/Dockyard-1.0.0.zip" "$stage/feed/Dockyard-1.0.0.md"
python3 scripts/appcast.py prior "$stage/prior.xml" 1.0.1 2
make_update 1.0.1 2
archive="$stage/feed/Dockyard-1.0.1.zip"
signature=$(python3 scripts/appcast.py verify "$stage/feed/appcast.xml" "$stage/prior.xml" 1.0.1 2 "$archive" \
    "https://updates.example.invalid/v1.0.1/Dockyard-1.0.1.zip")
.deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" --verify "$stage/feed/appcast.xml"
sed 's/Dockyard test release notes/Dockyard fake release notes/' "$stage/feed/appcast.xml" > "$stage/tampered.xml"
if .deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" --verify "$stage/tampered.xml" >/dev/null 2>&1; then exit 1; fi
xcrun swiftc -module-cache-path "$PWD/.build/sparkle-tests/ModuleCache" scripts/verify-update.swift -o "$stage/verify-update"
public=$(cat "$stage/public")
"$stage/verify-update" "$archive" "$public" "$signature"
cp "$archive" "$stage/corrupt.zip"
printf 'changed' >> "$stage/corrupt.zip"
if "$stage/verify-update" "$stage/corrupt.zip" "$public" "$signature" >/dev/null 2>&1; then exit 1; fi
echo "Sparkle appcast generation, prior entry preservation, release notes, EdDSA verification and feed and archive tampering checks passed."
