#!/bin/bash
set -euo pipefail
case "${1:-}" in
    --configuration-only|--disposable-engine) mode=$1 ;;
    *) echo "Usage: Tests/Integration/environment.sh --configuration-only | --disposable-engine" >&2; exit 2 ;;
esac
cd "$(dirname "$0")/../.."
if [[ -n "${DOCKER_CONTEXT:-}" || -z "${DOCKER_HOST:-}" ]]; then
    endpoint=$(docker context inspect "$(docker context show)" --format '{{.Endpoints.docker.Host}}')
else
    endpoint=$DOCKER_HOST
fi
[[ "$endpoint" == unix:///* ]] || { echo "A local Docker engine is required." >&2; exit 2; }
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_HOST="$endpoint"
if [[ "$mode" == --disposable-engine ]]; then
    [[ -z "$(docker ps -a --format '{{.Names}}')" ]] ||
        { echo "Run the runtime test on a Docker engine with no existing containers." >&2; exit 2; }
fi
fixture=$(mktemp -d "${DOCKYARD_FIXTURE_ROOT:-/private/tmp}"/dockyard-env-test.XXXXXX)
name="dy-env-$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)"
export DOCKYARD_ENVIRONMENT_PROJECT="$fixture/project"
export DDEV_XDG_CONFIG_HOME="$fixture/registry"
export DDEV_NO_INSTRUMENTATION=true DDEV_NONINTERACTIVE=true DDEV_NO_TUI=true
mkdir -p "$DOCKYARD_ENVIRONMENT_PROJECT/.ddev" "$DOCKYARD_ENVIRONMENT_PROJECT/public" "$DDEV_XDG_CONFIG_HOME"
cleanup() {
    if [[ "$mode" == --disposable-engine ]] && grep -qx "name: $name" "$DOCKYARD_ENVIRONMENT_PROJECT/.ddev/config.yaml"; then
        (cd "$DOCKYARD_ENVIRONMENT_PROJECT" && ddev --skip-hooks delete --clean-containers=false --omit-snapshot --yes) || {
            echo "Could not clean the disposable project. Its files remain at $fixture." >&2
            return
        }
    fi
    rm -rf "$fixture"
}
trap cleanup EXIT
cat > "$DOCKYARD_ENVIRONMENT_PROJECT/.ddev/config.yaml" <<YAML
# Keep this comment and the custom configuration untouched.
name: $name
type: php
docroot: ""
php_version: "8.3"
performance_mode: none
webserver_type: nginx-fpm
database:
  type: mariadb
  version: "10.11"
additional_hostnames:
  - original
xdebug_enabled: true
YAML
if [[ "$mode" == --disposable-engine ]]; then
    export DOCKYARD_ENVIRONMENT_RUNTIME=1
    scripts/test.sh --filter disposableEnvironmentRuntimeAndMigration
else
    scripts/test.sh --filter disposableEnvironmentConfiguration
fi
