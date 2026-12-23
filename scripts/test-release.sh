#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
expect_failure() {
    if scripts/release.sh "$@" >/dev/null 2>&1; then
        echo "Expected version/options to fail" >&2
        exit 1
    fi
}
scripts/release.sh 1.0.0 --dry-run >/dev/null
scripts/release.sh 1.4.2 --build 42 --dry-run | grep -q 'signed beta appcast'
scripts/release.sh 1.4.2 --build 42 --stable --dry-run | grep -q 'signed stable appcast'
expect_failure 1.1
expect_failure v1.1.0
expect_failure 1.1.0-beta --dry-run
expect_failure 01.1.0 --dry-run
expect_failure 1.1.0 --dry-run
expect_failure 1.1.0 --build 0 --dry-run
expect_failure 1.1.0 --build 7 --dry-run --publish
expect_failure 1.1.0 --stable --promote
expect_failure 1.1.0 --stable --sync
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cat > "$stage/appcast.xml" <<'XML'
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<item><sparkle:shortVersionString>1.1.0</sparkle:shortVersionString><sparkle:version>5</sparkle:version>
<pubDate>Thu, 03 Dec 2026 08:00:00 +0000</pubDate><description>Stable test release.</description>
<enclosure url="https://example.com/v1.1.0/Dockyard-1.1.0.zip" length="42"
sparkle:edSignature="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="/></item>
</channel></rss>
XML
python3 scripts/appcast.py prior "$stage/appcast.xml" 1.2.0 6
if python3 scripts/appcast.py prior "$stage/appcast.xml" 1.2.0 5 >/dev/null 2>&1; then exit 1; fi
if python3 scripts/appcast.py prior "$stage/appcast.xml" 1.0.1 6 >/dev/null 2>&1; then exit 1; fi
sed 's/<item>/<item><sparkle:channel>preview<\/sparkle:channel>/' "$stage/appcast.xml" > "$stage/preview.xml"
if python3 scripts/appcast.py prior "$stage/preview.xml" 1.2.0 6 >/dev/null 2>&1; then exit 1; fi
echo "Release argument and appcast version checks passed."
cat > "$stage/releases.ndjson" <<'JSON'
{"tag_name":"v1.2.1","draft":false,"prerelease":true}
{"tag_name":"v1.3.0","draft":false,"prerelease":true}
JSON
python3 scripts/appcast.py guard-releases "$stage/releases.ndjson" v1.3.1 "$stage/appcast.xml"
printf '%s\n' '{"tag_name":"v1.3.1","draft":false,"prerelease":true}' >> "$stage/releases.ndjson"
if python3 scripts/appcast.py guard-releases "$stage/releases.ndjson" v1.3.2 "$stage/appcast.xml" >/dev/null 2>&1; then exit 1; fi
echo "Historical downloads and incomplete Sparkle releases checked."
