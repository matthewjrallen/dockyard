#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/clang-cache}"
args=(--disable-sandbox)
developer_dir=$(xcode-select -p)
testing_plugins="$developer_dir/usr/lib/swift/host/plugins/testing"
if [[ -d "$testing_plugins" ]]; then
    args+=(-Xswiftc -plugin-path -Xswiftc "$testing_plugins")
fi
exec swift test "${args[@]}" "$@"
