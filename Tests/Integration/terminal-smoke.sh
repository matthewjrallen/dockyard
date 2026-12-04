#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scripts/terminal-dependencies.sh
sdk=${DOCKYARD_MACOS_SDK:-}
if [[ -z "$sdk" ]]; then
    sdk=$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null || xcrun --sdk macosx --show-sdk-path)
fi
mkdir -p .build/terminal-smoke
out="$PWD/.build/terminal-smoke"
stage=$(mktemp -d "$out/run.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/TerminalSmoke.app"
mkdir -p "$app/Contents/"{MacOS,Resources} "$stage/Project with spaces" "$stage/modules"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.matthewjrallen.dockyard.terminal-smoke</string>
<key>CFBundleName</key><string>Dockyard Terminal Smoke Test</string>
<key>CFBundleExecutable</key><string>TerminalSmoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
flags=(-sdk "$sdk" -target "$(uname -m)-apple-macos15.0" -module-cache-path "$out/ModuleCache" -Onone)
scripts/build-terminal.sh "$stage/modules" "${flags[@]}"
ghostty="$PWD/.deps/terminal/GhosttyKit.xcframework/macos-arm64_x86_64"
xcrun swiftc "${flags[@]}" -parse-as-library -I "$stage/modules" -L "$stage/modules" -I "$ghostty/Headers/libghostty" \
    -lGhosttyTerminal -lGhosttyKit -lMSDisplayLink "$ghostty/libghostty.a" -lc++ -framework Carbon \
    -framework Metal -framework MetalKit -framework QuartzCore Tests/Integration/TerminalSmoke.swift -o "$app/Contents/MacOS/TerminalSmoke"
ditto .deps/terminal/libghostty-spm-1.5.2/Sources/GhosttyTerminal/Resources "$app/Contents/Resources"
codesign --force --sign - "$app"
DOCKYARD_TEST_TERMINAL_DIR="$stage/Project with spaces" "$app/Contents/MacOS/TerminalSmoke"
