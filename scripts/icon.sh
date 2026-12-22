#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/icon.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Dockyard.iconset"
xcrun swift -module-cache-path "$PWD/.build/clang-cache" scripts/draw-icon.swift Resources/Dockyard-Icon.png
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=
        if [[ $scale == 2 ]]; then suffix=@2x; fi
        name="icon_${size}x${size}${suffix}.png"
        pixels=$((size * scale))
        sips --resampleHeightWidth "$pixels" "$pixels" Resources/Dockyard-Icon.png --out "$stage/Dockyard.iconset/$name" >/dev/null
    done
done
python3 - "$stage/Dockyard.iconset" <<'PYTHON'
from pathlib import Path
from struct import pack, unpack
from sys import argv

types = {
    "icp4": (16, 1), "ic11": (16, 2), "icp5": (32, 1), "ic12": (32, 2),
    "ic07": (128, 1), "ic13": (128, 2), "ic08": (256, 1), "ic14": (256, 2),
    "ic09": (512, 1), "ic10": (512, 2),
}
entries = []
for kind, (size, scale) in types.items():
    suffix = "@2x" if scale == 2 else ""
    png = (Path(argv[1]) / f"icon_{size}x{size}{suffix}.png").read_bytes()
    assert unpack(">II", png[16:24]) == (size * scale, size * scale)
    entries.append(pack(">4sI", kind.encode(), len(png) + 8) + png)
data = b"".join(entries)
Path("Resources/Dockyard.icns").write_bytes(pack(">4sI", b"icns", len(data) + 8) + data)
PYTHON
