#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -f .deps/terminal/.dockyard-version && "$(cat .deps/terminal/.dockyard-version)" == "1.5.2" ]]; then exit 0; fi
mkdir -p .deps
stage=$(mktemp -d "$PWD/.deps/terminal-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
fetch() {
    local path=$1 url=$2 checksum=$3 mirror=$4
    if [[ -n "$mirror" ]]; then cp "$mirror" "$path"
    else curl --fail --silent --show-error --location --retry 2 "$url" -o "$path"; fi
    printf '%s  %s\n' "$checksum" "$path" | shasum -a 256 -c -
}
fetch "$stage/source.tgz" "https://codeload.github.com/Lakr233/libghostty-spm/tar.gz/refs/tags/1.5.2" \
    22086b7bfb558e363cdb20b24f841bebbe3a1ef9d36181dc162cb991b081335c "${DOCKYARD_GHOSTTY_SOURCE:-}"
fetch "$stage/binary.zip" "https://github.com/Lakr233/libghostty-spm/releases/download/upstream.1.3.1-3/GhosttyKit.xcframework.zip" \
    562887d8bdfce3d3cf824035eb10e5613e5fa2a1aa5894529f6be0d0e524c313 "${DOCKYARD_GHOSTTY_BINARY:-}"
fetch "$stage/displaylink.tgz" "https://codeload.github.com/Lakr233/MSDisplayLink/tar.gz/refs/tags/2.2.0" \
    7bce42fc6b7be323b2716a8850468ee3f07ee031a758d42e158b077bfec8bb5b "${DOCKYARD_DISPLAYLINK_SOURCE:-}"
mkdir "$stage/terminal"
tar -xf "$stage/source.tgz" -C "$stage/terminal"
tar -xf "$stage/displaylink.tgz" -C "$stage/terminal"
unzip -q "$stage/binary.zip" 'GhosttyKit.xcframework/macos-arm64_x86_64/*' -d "$stage/terminal"
printf '1.5.2\n' > "$stage/terminal/.dockyard-version"
if [[ -e .deps/terminal ]]; then mv .deps/terminal "$stage/previous"; fi
mv "$stage/terminal" .deps/terminal
