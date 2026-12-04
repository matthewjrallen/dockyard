#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.10.1
checksum=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
if [[ -f .deps/sparkle/.dockyard-version && "$(cat .deps/sparkle/.dockyard-version)" == "$version" &&
      -f .deps/sparkle/Sparkle.framework/Sparkle && -x .deps/sparkle/bin/generate_appcast ]]; then
    exit 0
fi
mkdir -p .deps
stage=$(mktemp -d "$PWD/.deps/sparkle-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
archive="$stage/Sparkle.tar.xz"
if [[ -n "${DOCKYARD_SPARKLE_ARCHIVE:-}" ]]; then
    cp "$DOCKYARD_SPARKLE_ARCHIVE" "$archive"
else
    curl --fail --show-error --silent --location --retry 2 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive"
fi
printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
mkdir "$stage/framework"
tar -xf "$archive" -C "$stage/framework"
printf '%s\n' "$version" > "$stage/framework/.dockyard-version"
if [[ -e .deps/sparkle ]]; then
    mv .deps/sparkle "$stage/previous"
fi
mv "$stage/framework" .deps/sparkle
