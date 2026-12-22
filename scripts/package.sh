#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-.build/dockyard/Dockyard.app}
output=${2:-dist}
[[ -d "$app" ]] || { echo "Build Dockyard.app before packaging." >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || exit 1
mkdir -p "$output"
output=$(cd "$output" && pwd -P)
name="Dockyard-$version"
for ext in dmg zip; do
    [[ ! -e "$output/$name.$ext" ]] || { echo "Refusing to replace $output/$name.$ext" >&2; exit 1; }
done
stage=$(mktemp -d "$output/.Dockyard-package.XXXXXX")
mounted=
cleanup() {
    if [[ -n "$mounted" ]]; then hdiutil detach "$mounted" >/dev/null || return; fi
    rm -rf "$stage"
}
trap cleanup EXIT
mkdir "$stage/image"
ditto "$app" "$stage/image/Dockyard.app"
ln -s /Applications "$stage/image/Applications"
cp "$app/Contents/Resources/Dockyard.icns" "$stage/image/.VolumeIcon.icns"
codesign --verify --deep --strict "$stage/image/Dockyard.app"
if [[ -n "${DOCKYARD_NOTARY_PROFILE:-}" ]]; then
    [[ -n "${DOCKYARD_SIGN_IDENTITY:-}" ]] || { echo "Notarisation requires a Developer ID signature." >&2; exit 1; }
    ditto -c -k --sequesterRsrc --keepParent "$stage/image/Dockyard.app" "$stage/notary.zip"
    xcrun notarytool submit "$stage/notary.zip" --keychain-profile "$DOCKYARD_NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/image/Dockyard.app"
    xcrun stapler validate "$stage/image/Dockyard.app"
fi
ditto -c -k --sequesterRsrc --keepParent "$stage/image/Dockyard.app" "$stage/$name.zip"
hdiutil create -format UDRW -fs HFS+ -volname "Dockyard" -srcfolder "$stage/image" "$stage/volume.dmg"
mkdir "$stage/mount"
hdiutil attach -readwrite -nobrowse -mountpoint "$stage/mount" "$stage/volume.dmg"
mounted="$stage/mount"
xcrun SetFile -a C "$mounted"
hdiutil detach "$mounted"
mounted=
hdiutil convert "$stage/volume.dmg" -format UDZO -o "$stage/$name.dmg"
if [[ -n "${DOCKYARD_SIGN_IDENTITY:-}" ]]; then
    codesign --sign "$DOCKYARD_SIGN_IDENTITY" --timestamp "$stage/$name.dmg"
fi
if [[ -n "${DOCKYARD_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$stage/$name.dmg" --keychain-profile "$DOCKYARD_NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/$name.dmg"
    xcrun stapler validate "$stage/$name.dmg"
fi
hdiutil verify "$stage/$name.dmg"
(
    cd "$stage"
    shasum -a 256 "$name.dmg" "$name.zip" > "$name-checksums.txt"
)
for filename in "$name.dmg" "$name.zip" "$name-checksums.txt"; do
    ln "$stage/$filename" "$output/$filename"
done
printf 'Packaged %s/%s.dmg and %s.zip\n' "$output" "$name" "$name"
