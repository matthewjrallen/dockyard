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
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.0.1' "$plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 2' "$plist"
/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $(cat "$stage/public")" "$plist"
/usr/libexec/PlistBuddy -c 'Add :SUFeedURL string https://updates.example.invalid/appcast.xml' "$plist"
codesign --force --sign - "$stage/Dockyard.app"
ditto -c -k --sequesterRsrc --keepParent "$stage/Dockyard.app" "$stage/feed/Dockyard-1.0.1.zip"
cat > "$stage/prior.xml" <<'XML'
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<title>Dockyard test appcast</title>
<item><title>1.0.0</title><sparkle:shortVersionString>1.0.0</sparkle:shortVersionString><sparkle:version>1</sparkle:version>
<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
<enclosure length="1" type="application/octet-stream" url="https://updates.example.invalid/v1.0.0/Dockyard-1.0.0.zip"/></item>
</channel></rss>
XML
cp "$stage/prior.xml" "$stage/feed/appcast.xml"
echo 'Dockyard test release notes.' > "$stage/feed/Dockyard-1.0.1.md"
prefix="https://updates.example.invalid/v1.0.1/"
.deps/sparkle/bin/generate_appcast --ed-key-file "$stage/test-key" --versions 2 --maximum-versions 0 --maximum-deltas 0 \
    --download-url-prefix "$prefix" --embed-release-notes "$stage/feed"
archive="$stage/feed/Dockyard-1.0.1.zip"
signature=$(python3 scripts/appcast.py verify "$stage/feed/appcast.xml" "$stage/prior.xml" 1.0.1 2 "$archive" "${prefix}Dockyard-1.0.1.zip")
xcrun swiftc -module-cache-path "$PWD/.build/sparkle-tests/ModuleCache" scripts/verify-update.swift -o "$stage/verify-update"
public=$(cat "$stage/public")
"$stage/verify-update" "$archive" "$public" "$signature"
cp "$archive" "$stage/corrupt.zip"
printf 'changed' >> "$stage/corrupt.zip"
if "$stage/verify-update" "$stage/corrupt.zip" "$public" "$signature" >/dev/null 2>&1; then exit 1; fi
echo "Sparkle appcast generation, prior entry preservation, release notes, EdDSA verification and archive tampering checks passed."
