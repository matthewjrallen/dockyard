#!/bin/bash
set -euo pipefail
[[ "${1:-}" == "--disposable-engine" ]] || {
    echo "Usage: Tests/Integration/wordpress.sh --disposable-engine" >&2
    echo "Run this on a disposable Mac or VM with a separate local Docker engine." >&2
    exit 2
}
cd "$(dirname "$0")/../.."
repo="$PWD"
command -v ddev >/dev/null
command -v docker >/dev/null
context=$(docker context show)
if [[ -n "${DOCKER_CONTEXT:-}" || -z "${DOCKER_HOST:-}" ]]; then
    endpoint=$(docker context inspect "$context" --format '{{.Endpoints.docker.Host}}')
else
    endpoint=$DOCKER_HOST
fi
[[ "$endpoint" == unix:///* ]] || { echo "A local Unix-socket Docker engine is required." >&2; exit 2; }
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_HOST="$endpoint"
export DDEV_NO_INSTRUMENTATION=true
docker info --format '{{.ServerVersion}}'
stage=$(mktemp -d "${DOCKYARD_FIXTURE_ROOT:-/private/tmp}/dockyard-integration.XXXXXX")
export DDEV_XDG_CONFIG_HOME="$stage/ddev-config"
mkdir -p "$DDEV_XDG_CONFIG_HOME"
trap 'rm -rf "$stage"' EXIT
# Start only with an empty isolated registry and an engine with no DDEV project containers.
projects=$(docker ps -a --filter label=com.ddev.site-name --format '{{.Names}}|{{.Label "com.ddev.site-name"}}' | sed -e '/^ddev-router|$/d' -e '/^ddev-ssh-agent|$/d')
[[ -z "$projects" ]] || { echo "The Docker engine already contains DDEV project containers." >&2; exit 2; }
ddev list -j | python3 -c 'import json, sys; raw = [json.loads(line)["raw"] for line in sys.stdin if line.startswith("{") and "raw" in json.loads(line)]; sys.exit(0 if raw == [[]] else "Use a disposable configuration with no registered DDEV projects.")'
tag=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
source="$stage/source site"
target="$stage/target site"
mkdir -p "$source/public" "$target/public"
cleanup() {
    local directory
    for directory in "$source" "$target"; do
        if [[ -f "$directory/.ddev/config.yaml" ]]; then
            (cd "$directory" && ddev delete --clean-containers=false --omit-snapshot --yes) || true
        fi
    done
    rm -rf "$stage"
}
trap cleanup EXIT
for pair in "source:$source" "target:$target"; do
    mode=${pair%%:*}
    path=${pair#*:}
    (
        cd "$path"
        ddev config --project-name="dockyard-$mode-$tag" --project-type=wordpress --docroot="public" --database=mariadb:10.11 --performance-mode=none
        if ! ddev start --skip-confirmation; then ddev logs -s web || true; exit 1; fi
        if [[ "$mode" == source ]]; then
            ddev wp core download
        else
            ditto "$source/public" "$target/public"
        fi
        ddev wp config create --force --dbhost=db --dbname=db --dbuser=db --dbpass=db --dbprefix=yard_ --skip-check
    )
done
old='https://fixture.invalid'
new='https://production-example.invalid'
cp "$repo/Tests/Integration/fixture.php" "$source/public/dockyard-fixture.php"
sips -z 80 80 "$repo/Resources/Dockyard-Icon.png" --out "$source/public/fixture-icon.png" >/dev/null
sips -z 64 64 "$repo/Resources/Dockyard-Icon.png" --out "$source/public/fixture-touch.png" >/dev/null
(
    cd "$source"
    ddev wp core install --url="$old" --title="Dockyard integration" --admin_user=dockyard --admin_password="fixture-$tag" --admin_email=dockyard@example.invalid --skip-email
    ddev wp eval-file public/dockyard-fixture.php "$old"
    icon=$(ddev wp media import /var/www/html/public/fixture-icon.png --porcelain)
    ddev wp option update site_icon "$icon"
    ddev wp option update dockyard_backup_marker "$old/snapshot"
)
export DOCKYARD_INTEGRATION_SOURCE="$source" DOCKYARD_INTEGRATION_TARGET="$target" DOCKYARD_INTEGRATION_OUTPUT="$stage/transformed.sql.gz"
export DOCKYARD_INTEGRATION_OLD="$old" DOCKYARD_INTEGRATION_NEW="$new"
scripts/test.sh --filter disposableWordPressExport
check='global $wpdb; $o = get_option("dockyard_serialised"); $a = $wpdb->get_var("SELECT meta_value FROM {$wpdb->postmeta} WHERE meta_key = \"field_link\""); $p = $wpdb->get_var("SELECT content FROM dockyard_outside_prefix"); $g = $wpdb->get_var("SELECT guid FROM {$wpdb->posts} WHERE post_title = \"Dockyard integration\""); echo json_encode([$o, maybe_unserialize($a), $p, $g]);'
verify() {
    local path=$1 expected=$2
    (cd "$path" && ddev wp eval "$check") | python3 -c '
import json, sys
option, meta, untouched, guid = json.load(sys.stdin)
root, old = sys.argv[1:]
assert option == {"url": root + "/content", "nested": {"link": root + "/nested"}}, option
assert meta == {"url": root + "/acf", "title": "Fixture"}, meta
assert untouched == old + "/preserved", untouched
assert guid == old + "/guid", guid
' "$expected" "$old"
}
verify "$source" "$old"
verify "$target" "$new"
[[ "$(cd "$source" && ddev wp option get dockyard_backup_marker)" == "$old/live" ]]
[[ "$(cd "$target" && ddev wp option get dockyard_backup_marker)" == "$new/snapshot" ]]
echo "The independent target imported the transformed backup snapshot with serialised data intact and preserved GUIDs and excluded tables."
