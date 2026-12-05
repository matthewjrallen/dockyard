#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=${DOCKYARD_VERSION:-$(awk '$1 == "MARKETING_VERSION" {print $3}' Config/Release.xcconfig)}
build=${DOCKYARD_BUILD:-$(awk '$1 == "CURRENT_PROJECT_VERSION" {print $3}' Config/Release.xcconfig)}
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ && "$build" =~ ^[1-9][0-9]{0,14}$ ]] ||
    { echo "Invalid marketing version or build number." >&2; exit 1; }
case "${1:-universal}" in
    universal) archs=(arm64 x86_64) ;;
    native) archs=("$(uname -m)") ;;
    *) echo "Usage: scripts/build.sh [universal|native]" >&2; exit 2 ;;
esac
scripts/dependencies.sh
scripts/terminal-dependencies.sh
[[ -f Resources/Dockyard.icns ]] || scripts/icon.sh
mkdir -p .build/dockyard
output="$PWD/.build/dockyard"
temp=$(mktemp -d "$output/build.XXXXXX")
trap 'rm -rf "$temp"' EXIT
app="$temp/Dockyard.app"
if xcodebuild -version >/dev/null 2>&1 && [[ -z "${DOCKYARD_MACOS_SDK:-}" ]]; then
    xcodebuild -project Dockyard.xcodeproj -scheme Dockyard -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$output/Xcode" \
        "ARCHS=${archs[*]}" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
        MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" build
    ditto "$output/Xcode/Build/Products/Release/Dockyard.app" "$app"
else
    mkdir -p "$app/Contents/"{MacOS,Frameworks,Resources}
    if [[ -n "${DOCKYARD_MACOS_SDK:-}" ]]; then
        sdk="$DOCKYARD_MACOS_SDK"
    elif [[ "$(xcode-select -p)" == */CommandLineTools ]] && xcrun --sdk macosx26.5 --show-sdk-path >/dev/null 2>&1; then
        sdk=$(xcrun --sdk macosx26.5 --show-sdk-path)
    else
        sdk=$(xcrun --sdk macosx --show-sdk-path)
    fi
    ghostty="$PWD/.deps/terminal/GhosttyKit.xcframework/macos-arm64_x86_64"
    ghostty_source="$PWD/.deps/terminal/libghostty-spm-1.5.2"
    display_source="$PWD/.deps/terminal/DisplayLink-2.2.0"
    bins=()
    for arch in "${archs[@]}"; do
        destination="$temp/$arch"
        mkdir "$destination"
        flags=(-sdk "$sdk" -target "$arch-apple-macos15.0" -swift-version 5 -module-cache-path "$output/ModuleCache" -O)
        xcrun swiftc "${flags[@]}" -parse-as-library -emit-module -emit-library -static -module-name DockyardCore \
            Sources/DockyardCore/*.swift -emit-module-path "$destination/DockyardCore.swiftmodule" -o "$destination/libDockyardCore.a"
        scripts/build-terminal.sh "$destination" -sdk "$sdk" -target "$arch-apple-macos15.0" -module-cache-path "$output/ModuleCache" -O
        xcrun swiftc "${flags[@]}" -parse-as-library -module-name Dockyard -I "$destination" -L "$destination" -lDockyardCore \
            -I "$ghostty/Headers/libghostty" -lGhosttyTerminal -lGhosttyKit -lMSDisplayLink "$ghostty/libghostty.a" -lc++ -framework Carbon -framework Metal -framework MetalKit -framework QuartzCore \
            -F "$PWD/.deps/sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
            Sources/Dockyard/*.swift -o "$destination/Dockyard"
        bins+=("$destination/Dockyard")
    done
    if [[ "${#bins[@]}" == 1 ]]; then
        cp "${bins[0]}" "$app/Contents/MacOS/Dockyard"
    else
        xcrun lipo -create "${bins[@]}" -output "$app/Contents/MacOS/Dockyard"
    fi
    cp Resources/Dockyard-Icon.png Resources/Dockyard.icns "$app/Contents/Resources/"
    cp .deps/sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
    cp "$ghostty_source/LICENSE" "$app/Contents/Resources/GhosttyKit-LICENSE.txt"
    cp "$display_source/LICENSE" "$app/Contents/Resources/MSDisplayLink-LICENSE.txt"
    ditto "$ghostty_source/Sources/GhosttyTerminal/Resources" "$app/Contents/Resources"
    if [[ -f Resources/Ghostty-LICENSE.txt ]]; then cp Resources/Ghostty-LICENSE.txt "$app/Contents/Resources/"; fi
    cp Config/Info.plist "$app/Contents/Info.plist"
fi
if [[ ! -f "$app/Contents/Frameworks/Sparkle.framework/Sparkle" ]]; then
    ditto .deps/sparkle/Sparkle.framework "$app/Contents/Frameworks/Sparkle.framework"
fi
python3 - "$app" "$version" "$build" <<'PYTHON'
import base64
import os
import plistlib
import sys
from urllib.parse import urlsplit

app, version, build = sys.argv[1:]
with open(app + '/Contents/Info.plist', 'rb') as source:
    info = plistlib.load(source)
feed = os.environ.get('DOCKYARD_FEED_URL', info['SUFeedURL'])
key = os.environ.get('DOCKYARD_PUBLIC_KEY', info['SUPublicEDKey'])
repository = os.environ.get('DOCKYARD_GITHUB_REPO')
if feed or key:
    parsed = urlsplit(feed)
    if parsed.scheme != 'https' or not parsed.hostname or parsed.username or len(base64.b64decode(key, validate=True)) != 32:
        raise SystemExit('Supply a valid HTTPS appcast URL and Sparkle EdDSA public key together.')
    info.update(SUFeedURL=feed, SUPublicEDKey=key)
else:
    for field in ('SUFeedURL', 'SUPublicEDKey', 'SUVerifyUpdateBeforeExtraction',
                  'SURequireSignedFeed', 'SUSignedFeedFailureExpirationInterval'):
        del info[field]
if repository is not None:
    info['DockyardRepositoryURL'] = 'https://github.com/' + repository
if os.environ.get('DOCKYARD_PACKAGED_AS_PRERELEASE') == '1':
    info['DockyardPackagedAsPrerelease'] = True
if commit := os.environ.get('DOCKYARD_SOURCE_COMMIT'):
    info['DockyardSourceCommit'] = commit
info.update(CFBundleShortVersionString=version, CFBundleVersion=build)
with open(app + '/Contents/Info.plist', 'wb') as result:
    plistlib.dump(info, result)
PYTHON
sign=${DOCKYARD_SIGN_IDENTITY:--}
sign_flags=(--force --sign "$sign")
if [[ "$sign" != "-" ]]; then sign_flags+=(--options runtime --timestamp); fi
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
for item in "$sparkle"/XPCServices/*.xpc "$sparkle/Updater.app" "$sparkle/Autoupdate" "$app/Contents/Frameworks/Sparkle.framework" "$app"; do
    if [[ -e "$item" ]]; then codesign "${sign_flags[@]}" "$item"; fi
done
for arch in "${archs[@]}"; do
    xcrun lipo "$app/Contents/MacOS/Dockyard" -verify_arch "$arch"
    xcrun lipo "$app/Contents/Frameworks/Sparkle.framework/Sparkle" -verify_arch "$arch"
done
codesign --verify --deep --strict "$app"
if [[ -e "$output/Dockyard.app" ]]; then mv "$output/Dockyard.app" "$temp/Previous.app"; fi
mv "$app" "$output/Dockyard.app"
printf '%s\n' "$output/Dockyard.app"
