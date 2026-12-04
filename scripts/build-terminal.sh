#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination=$1
shift
flags=("$@")
source="$PWD/.deps/terminal/libghostty-spm-1.5.2"
display="$PWD/.deps/terminal/DisplayLink-2.2.0"
framework="$PWD/.deps/terminal/GhosttyKit.xcframework/macos-arm64_x86_64"
export MACOSX_DEPLOYMENT_TARGET=15.0
cat > "$destination/GhosttyBundle.swift" <<'SWIFT'
import Foundation

extension Bundle {
    static var module: Bundle { .main }
}
SWIFT
build_static() {
    local module=$1
    shift
    xcrun swiftc "${flags[@]}" -swift-version 6 -parse-as-library -emit-module -emit-library -static -module-name "$module" \
        -I "$destination" -I "$framework/Headers/libghostty" "$@" \
        -emit-module-path "$destination/$module.swiftmodule" -o "$destination/lib$module.a"
}
display_sources=()
while IFS= read -r -d '' file; do display_sources+=("$file"); done < <(find "$display/Sources/MSDisplayLink" -name '*.swift' -print0)
build_static MSDisplayLink "${display_sources[@]}"
build_static GhosttyKit "$source"/Sources/GhosttyKit/*.swift
terminal_sources=()
while IFS= read -r -d '' file; do terminal_sources+=("$file"); done < <(find "$source/Sources/GhosttyTerminal" -name '*.swift' -print0)
build_static GhosttyTerminal "${terminal_sources[@]}" "$destination/GhosttyBundle.swift"
