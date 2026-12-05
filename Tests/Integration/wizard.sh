#!/bin/bash
set -euo pipefail
[[ "${1:-}" == --disposable-engine ]] || { echo "Usage: Tests/Integration/wizard.sh --disposable-engine" >&2; exit 2; }
cd "$(dirname "$0")/../.."
if [[ -n "${DOCKER_CONTEXT:-}" || -z "${DOCKER_HOST:-}" ]]; then
    endpoint=$(docker context inspect "$(docker context show)" --format '{{.Endpoints.docker.Host}}')
else
    endpoint=$DOCKER_HOST
fi
[[ "$endpoint" == unix:///* ]] || exit 2
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_HOST="$endpoint"
export DDEV_NO_INSTRUMENTATION=true
projects=$(docker ps -a --filter label=com.ddev.site-name --format '{{.Names}}|{{.Label "com.ddev.site-name"}}' | sed -e '/^ddev-router|$/d' -e '/^ddev-ssh-agent|$/d')
[[ -z "$projects" ]] || { echo "Use an engine without existing DDEV containers." >&2; exit 2; }
fixture=$(mktemp -d "${DOCKYARD_FIXTURE_ROOT:-/private/tmp}"/dockyard-wizard.XXXXXX)
export DDEV_XDG_CONFIG_HOME="$fixture/ddev-registry"
export DDEV_NO_TUI=true
export DOCKYARD_WIZARD_FIXTURE="$fixture"
export DOCKYARD_WIZARD_TAG
DOCKYARD_WIZARD_TAG=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
mkdir -p "$DDEV_XDG_CONFIG_HOME"
ddev config global --performance-mode=none >/dev/null
cleanup() {
    for kind in php static existing wordpress publicwp; do
        project="$fixture/$kind with spaces"
        if [[ -f "$project/.ddev/config.yaml" ]] && grep -qx "name: dy-$kind-$DOCKYARD_WIZARD_TAG" "$project/.ddev/config.yaml"; then
            (cd "$project" && ddev delete --clean-containers=false --omit-snapshot --yes) || return
        fi
    done
    rm -rf "$fixture"
}
trap cleanup EXIT
scripts/test.sh --filter disposableWizardCreatesPHPStaticExistingAndWordPress
