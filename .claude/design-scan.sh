#!/usr/bin/env bash
# Renders the dashboard with the banner of the model subscriptions (F18) over
# every format of mwaeckerlin/webdesign-scanner: at the root and below
# /hermes, each in the light theme nous-blue and in the dark theme default.
# The stack is the one of tests/base-path, on its internal network; the login
# is a value of this run only.
#
# Usage, from the root of the project, through the machine queue of the AI:
#   bash .claude/design-scan.sh <target directory>   (after `npm run build`)
# Result: <target>/<place>-<theme>/ with the pictures of one scanner run each
set -uo pipefail

TARGET="${1:?usage: bash .claude/design-scan.sh <target directory>}"
export BASE_PATH_DASHBOARD_PASSWORD="design-scan-password-$$-${RANDOM}"
export BASE_PATH_DASHBOARD_SECRET="design-scan-session-secret-$$-${RANDOM}"
export SCAN_USERNAME=base-path-admin
COMPOSE=(docker compose -f tests/base-path/docker-compose.yml)
NETWORK=hermes-base-path_e2e
SCANNER=hermes-design-scanner
FAIL=0

cleanup() {
    docker rm -f "${SCANNER}" > /dev/null 2>&1
    "${COMPOSE[@]}" down -v --remove-orphans > /dev/null 2>&1
}
trap cleanup EXIT
cleanup
mkdir -p "${TARGET}"

"${COMPOSE[@]}" build proxy || exit 1
"${COMPOSE[@]}" up -d dashboard dashboard-root proxy || exit 1
docker build --tag "${SCANNER}:local" .claude/design || exit 1

# theme <base> <theme>: signs in as the login page does, sets the theme of the
# dashboard as its theme picker does, and prints the themes it then reports
theme() {
    docker run --rm --network "${NETWORK}" -e BASE="$1" -e THEME="$2" -e SCAN_USERNAME \
        -e PASSWORD="${BASE_PATH_DASHBOARD_PASSWORD}" curlimages/curl:8.10.1 sh -c '
        for _ in $(seq 1 150); do curl -fsS -o /dev/null "${BASE}/login" && break; sleep 2; done
        curl -fsS -c /tmp/jar -H "Content-Type: application/json" \
            -d "{\"provider\":\"basic\",\"username\":\"${SCAN_USERNAME}\",\"password\":\"${PASSWORD}\"}" \
            "${BASE}/auth/password-login" > /dev/null \
        && curl -fsS -b /tmp/jar -X PUT -H "Content-Type: application/json" -d "{\"name\":\"${THEME}\"}" \
            "${BASE}/api/dashboard/theme" > /dev/null \
        && curl -fsS -b /tmp/jar "${BASE}/api/dashboard/themes"'
}

for place in root hermes; do
    case "${place}" in
        root) base=http://dashboard-root:9119 ;;
        hermes) base=http://proxy:8080/hermes ;;
    esac
    # default first: it is the theme a fresh dashboard serves, so its pictures
    # come even when setting a theme fails
    for name in default nous-blue; do
        echo "[design] ${place}, theme ${name}"
        if ! themes=$(theme "${base}" "${name}" 2>&1); then
            echo "[design] the theme ${name} was not set at ${base}: ${themes:0:400}"
            FAIL=1
            [[ "${name}" == default ]] || continue
        fi
        echo "[design] the dashboard reports: ${themes:0:200}"
        docker run --name "${SCANNER}" --network "${NETWORK}" --init --shm-size 1g \
            -e TARGET_URL="${base}/" -e SCAN_USERNAME -e SCAN_PASSWORD="${BASE_PATH_DASHBOARD_PASSWORD}" \
            -e ON_EXISTING=overwrite "${SCANNER}:local" || FAIL=1
        rm -rf "${TARGET:?}/${place}-${name}"
        docker cp "${SCANNER}:/out" "${TARGET}/${place}-${name}" > /dev/null || FAIL=1
        docker rm -f "${SCANNER}" > /dev/null 2>&1
        echo "[design] ${place}-${name}: $(find "${TARGET}/${place}-${name}" -type f | wc -l) files"
    done
done
exit "${FAIL}"
