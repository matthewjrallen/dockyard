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
    shift 2
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
    codesign --force --sign - "$stage/Dockyard.app"
    ditto -c -k --sequesterRsrc --keepParent "$stage/Dockyard.app" "$stage/feed/Dockyard-$version.zip"
    echo "Dockyard test release notes for $version." > "$stage/feed/Dockyard-$version.md"
    .deps/sparkle/bin/generate_appcast --ed-key-file "$stage/test-key" --versions "$build" \
        --maximum-versions 0 --maximum-deltas 0 --download-url-prefix "https://updates.example.invalid/v$version/" \
        --embed-release-notes "$@" "$stage/feed"
}
make_update 1.0.0 1
cp "$stage/feed/appcast.xml" "$stage/prior.xml"
rm "$stage/feed/Dockyard-1.0.0.zip" "$stage/feed/Dockyard-1.0.0.md"
python3 scripts/appcast.py prior "$stage/prior.xml" 1.0.1 2
make_update 1.0.1 2 --channel beta
archive="$stage/feed/Dockyard-1.0.1.zip"
signature=$(python3 scripts/appcast.py verify "$stage/feed/appcast.xml" "$stage/prior.xml" 1.0.1 2 "$archive" \
    "https://updates.example.invalid/v1.0.1/Dockyard-1.0.1.zip" beta)
.deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" --verify "$stage/feed/appcast.xml"
sed 's/Dockyard test release notes/Dockyard fake release notes/' "$stage/feed/appcast.xml" > "$stage/tampered.xml"
if .deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" --verify "$stage/tampered.xml" >/dev/null 2>&1; then exit 1; fi
xcrun swiftc -module-cache-path "$PWD/.build/sparkle-tests/ModuleCache" scripts/verify-update.swift -o "$stage/verify-update"
public=$(cat "$stage/public")
"$stage/verify-update" "$archive" "$public" "$signature"
cp "$archive" "$stage/corrupt.zip"
printf 'changed' >> "$stage/corrupt.zip"
if "$stage/verify-update" "$stage/corrupt.zip" "$public" "$signature" >/dev/null 2>&1; then exit 1; fi
cp "$stage/feed/appcast.xml" "$stage/mixed.xml"
rm "$stage/feed/Dockyard-1.0.1.zip" "$stage/feed/Dockyard-1.0.1.md"
make_update 1.0.2 3 --channel beta
python3 scripts/appcast.py verify "$stage/feed/appcast.xml" "$stage/mixed.xml" 1.0.2 3 "$stage/feed/Dockyard-1.0.2.zip" \
    "https://updates.example.invalid/v1.0.2/Dockyard-1.0.2.zip" beta >/dev/null
cp "$stage/feed/appcast.xml" "$stage/final-mixed.xml"
cat > "$stage/statuses" <<'JSON'
{"tag_name":"v1.0.0","draft":false,"prerelease":false}
{"tag_name":"v1.0.1","draft":false,"prerelease":true}
{"tag_name":"v1.0.2","draft":false,"prerelease":false}
JSON
python3 scripts/appcast.py reconcile "$stage/feed/appcast.xml" "$stage/statuses" "$stage/promoted.xml" v1.0.2 stable
.deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" "$stage/promoted.xml"
.deps/sparkle/bin/sign_update --ed-key-file "$stage/test-key" --verify "$stage/promoted.xml"

cp "$stage/promoted.xml" "$stage/feed/appcast.xml"
rm "$stage/feed/Dockyard-1.0.2.zip" "$stage/feed/Dockyard-1.0.2.md"
make_update 1.0.3 4
python3 scripts/appcast.py verify "$stage/feed/appcast.xml" "$stage/promoted.xml" 1.0.3 4 "$stage/feed/Dockyard-1.0.3.zip" \
    "https://updates.example.invalid/v1.0.3/Dockyard-1.0.3.zip" stable >/dev/null
cp "$stage/feed/appcast.xml" "$stage/direct-stable.xml"
rm "$stage/feed/Dockyard-1.0.3.zip" "$stage/feed/Dockyard-1.0.3.md"
make_update 1.0.4 5 --channel beta

echo "Sparkle signing, retained entries, direct stable and beta appcast metadata, promotion and tampering checks passed."


# Exercise Sparkle's real channel selection over a loopback feed. The probing
# driver checks eligibility without downloading or installing any of the builds.
mkdir -p "$stage/Probe.app/Contents/"{MacOS,Frameworks} "$stage/http"
ln -s "$PWD/.deps/sparkle/Sparkle.framework" "$stage/Probe.app/Contents/Frameworks/Sparkle.framework"
xcrun swiftc -module-cache-path "$PWD/.build/sparkle-tests/ModuleCache" -parse-as-library -F "$PWD/.deps/sparkle" \
    -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Tests/Integration/SparkleChannels.swift -o "$stage/Probe.app/Contents/MacOS/Probe"
cp "$stage/final-mixed.xml" "$stage/http/mixed.xml"
cp "$stage/feed/appcast.xml" "$stage/http/future-beta.xml"
cp "$stage/direct-stable.xml" "$stage/http/direct-stable.xml"
cp "$stage/promoted.xml" "$stage/http/promoted.xml"
cp "$stage/tampered.xml" "$stage/http/tampered.xml"
python3 - "$stage/http" "$stage/port" <<'PYTHON' &
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys

with ThreadingHTTPServer(("127.0.0.1", 0), partial(SimpleHTTPRequestHandler, directory=sys.argv[1])) as server:
    Path(sys.argv[2]).write_text(str(server.server_port))
    server.serve_forever()
PYTHON
server=$!
cleanup_server() {
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
    rm -rf "$stage"
}
trap cleanup_server EXIT
for attempt in {1..50}; do
    if [[ -s "$stage/port" ]]; then break; fi
    sleep 0.1
done
[[ -s "$stage/port" ]] || { echo "Could not start the Sparkle loopback fixture server." >&2; exit 1; }
port=$(cat "$stage/port")

probe() {
    local build=$1 file=$2
    shift 2
    python3 - "$stage/Probe.app/Contents/Info.plist" "$build" "$port" "$file" "$public" <<'PYTHON'
import plistlib
import sys
path, build, port, filename, key = sys.argv[1:]
with open(path, "wb") as output:
    plistlib.dump(dict(
        CFBundleExecutable="Probe", CFBundleIdentifier="io.github.matthewjrallen.dockyard.tests." + build,
        CFBundleName="Dockyard Sparkle Test", CFBundlePackageType="APPL",
        CFBundleShortVersionString="1.0.0", CFBundleVersion=build,
        SUFeedURL=f"http://localhost:{port}/{filename}.xml",
        SUPublicEDKey=key, SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True,
        SUEnableAutomaticChecks=False, SUSignedFeedFailureExpirationInterval=0,
        NSAppTransportSecurity={"NSAllowsLocalNetworking": True},
    ), output)
PYTHON
    codesign --force --sign - "$stage/Probe.app"
    "$stage/Probe.app/Contents/MacOS/Probe" "$@"
}
probe 0 mixed stable 1 3
probe 1 mixed beta 3 none
probe 2 mixed beta 3
probe 2 promoted stable 3
probe 3 direct-stable stable 4
probe 3 direct-stable beta 4
probe 3 future-beta stable 4
probe 3 future-beta beta 5
probe 2 tampered beta error
echo "Sparkle selected candidates for both channels, excluded older builds, switched channels, accepted promotion and rejected a tampered feed."
