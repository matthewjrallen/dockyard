#!/bin/bash
set -euo pipefail
[[ "${1:-}" == --disposable-engine ]] || { echo "Usage: Tests/Integration/companion.sh --disposable-engine" >&2; exit 2; }
cd "$(dirname "$0")/../.."
if [[ -n "${DOCKER_CONTEXT:-}" || -z "${DOCKER_HOST:-}" ]]; then
    endpoint=$(docker context inspect "$(docker context show)" --format '{{.Endpoints.docker.Host}}')
else
    endpoint=$DOCKER_HOST
fi
[[ "$endpoint" == unix:///* ]] || { echo "A local Docker engine is required." >&2; exit 2; }
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_HOST="$endpoint"
projects=$(docker ps -a --filter label=com.ddev.site-name --format '{{.Names}}|{{.Label "com.ddev.site-name"}}' |
    sed -e '/^ddev-router|$/d' -e '/^ddev-ssh-agent|$/d')
[[ -z "$projects" ]] || { echo "Use a disposable Docker engine without existing DDEV projects." >&2; exit 2; }

fixture=$(mktemp -d "${DOCKYARD_FIXTURE_ROOT:-/private/tmp}"/dockyard-companion-test.XXXXXX)
name="dy-companion-$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)"
export DOCKYARD_COMPANION_PROJECT="$fixture/project"
export DDEV_XDG_CONFIG_HOME="$fixture/registry"
export DDEV_NO_INSTRUMENTATION=true DDEV_NONINTERACTIVE=true DDEV_NO_TUI=true
mkdir -p "$DOCKYARD_COMPANION_PROJECT/.ddev" "$DOCKYARD_COMPANION_PROJECT/public" "$DDEV_XDG_CONFIG_HOME"
cleanup() {
    if grep -qx "name: $name" "$DOCKYARD_COMPANION_PROJECT/.ddev/config.yaml"; then
        (cd "$DOCKYARD_COMPANION_PROJECT" && ddev delete --clean-containers=false --omit-snapshot --yes) || {
            echo "Could not clean the disposable project. Its files remain at $fixture." >&2
            return
        }
    fi
    rm -rf "$fixture"
}
trap cleanup EXIT
cat > "$DOCKYARD_COMPANION_PROJECT/.ddev/config.yaml" <<YAML
name: $name
type: php
docroot: public
php_version: "8.3"
performance_mode: none
database:
  type: mariadb
  version: "10.11"
YAML
printf '%s\n' '<?php echo "Dockyard fixture";' > "$DOCKYARD_COMPANION_PROJECT/public/index.php"
scripts/test.sh --filter disposableCompanionLifecycleAndBackups
