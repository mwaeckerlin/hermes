#!/usr/bin/env bash
# Base path end to end (tests/base-path/docker-compose.yml): the built
# dashboard image without internet access, once below HERMES_BASE_PATH=/hermes
# behind Traefik with PathPrefix(`/hermes`) and without StripPrefix, once at
# the root; Chromium and Firefox sign in and work in both, and every request of the page
# below the base path stays below it. A wrong HERMES_BASE_PATH stops the start.
# The banner of LITELLM_SUBSCRIPTION_LOGIN_URL stands in both, a third
# dashboard without the variable shows none, and a malformed value stops the
# start.
#
# Usage: tests/run-base-path.sh   (after `npm run build:check`)

set -uo pipefail
source "$(dirname "$0")/stack.sh"
stack_use hermes-base-path
# the pictures of test_banner_design.py, in the ignored build/ of the project
SCREENSHOTS="${HERMES_ROOT}/build/base-path-screenshots"
cd "$(dirname "$0")/base-path"

# the dashboard's login, handed to it as Docker secrets for this run only
export BASE_PATH_DASHBOARD_PASSWORD="base-path-dashboard-password-$$"
export BASE_PATH_DASHBOARD_SECRET="base-path-dashboard-session-secret-$$"
COMPOSE=(docker compose -f docker-compose.yml)
FAIL=0

# a container of the stack, which its removal takes along
BROWSER_RUN="${COMPOSE_PROJECT_NAME}-browser-run"
stack_down > /dev/null || exit 1
trap 'stack_exit $?' EXIT

echo "==> Dashboard below a base path"
"${COMPOSE[@]}" build proxy browser || exit 1
"${COMPOSE[@]}" up -d dashboard dashboard-root dashboard-without-login-url proxy || exit 1

# the whole log first: grep -q stops at the first line, the logs command then
# dies on a closed pipe, and pipefail would count the match as a failure
STARTED=""
for _ in $(seq 1 150); do
    LOG=$("${COMPOSE[@]}" logs dashboard 2>&1)
    if grep -q "hermes-dashboard: serving below /hermes/" <<< "${LOG}"; then
        STARTED=yes
        break
    fi
    sleep 2
done
if [[ -n "${STARTED}" ]]; then
    echo "  PASS  serves_below_the_base_path"
else
    echo "  FAIL  serves_below_the_base_path: the start did not report the base path"
    FAIL=1
fi

# inside the container, the dashboard answers at the root as before, for its
# own self-test and every client there, and below the base path as well
for path in /login /hermes/login; do
    STATUS=""
    for _ in $(seq 1 60); do
        STATUS=$("${COMPOSE[@]}" exec -T dashboard /opt/hermes/.venv/bin/python3 -c \
            "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:9119${path}', timeout=5).status)" 2>&1)
        [[ "${STATUS}" == "200" ]] && break
        sleep 2
    done
    if [[ "${STATUS}" == "200" ]]; then
        echo "  PASS  served_inside_the_container_at_${path}"
    else
        echo "  FAIL  served_inside_the_container_at_${path}: ${STATUS}"
        FAIL=1
    fi
done

"${COMPOSE[@]}" run --name "${BROWSER_RUN}" -e SCREENSHOT_DIR=/tmp/screenshots browser \
    pytest -v --tb=short -W error -p no:cacheprovider --browser chromium --browser firefox \
    test_base_path.py test_root.py test_subscription_login.py test_banner_design.py || FAIL=1
rm -rf "${SCREENSHOTS}"
mkdir -p "$(dirname "${SCREENSHOTS}")"
docker cp "${BROWSER_RUN}:/tmp/screenshots" "${SCREENSHOTS}" > /dev/null 2>&1 \
    && echo "==> pictures of the banner: ${SCREENSHOTS}"
docker rm -f "${BROWSER_RUN}" > /dev/null 2>&1

# a wrong value stops the start with a message that names the variable
for value in "hermes" "/a b" "/x/../y"; do
    OUTPUT=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps -e "HERMES_BASE_PATH=${value}" dashboard-root 2>&1)
    CODE=$?
    if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] && grep -q "configuration error: HERMES_BASE_PATH is" <<< "${OUTPUT}"; then
        echo "  PASS  wrong_base_path_stops_the_start: '${value}'"
    else
        echo "  FAIL  wrong_base_path_stops_the_start: '${value}' ended with code ${CODE}:"
        tail -n 40 <<< "${OUTPUT}"
        FAIL=1
    fi
done

# a malformed login URL stops the start with a message that names the variable
for value in "litellm.example.org/mysubs" "ftp://litellm.example.org/mysubs" "https://admin:secret@litellm.example.org/"; do
    OUTPUT=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps -e "LITELLM_SUBSCRIPTION_LOGIN_URL=${value}" dashboard-root 2>&1)
    CODE=$?
    if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] && grep -q "configuration error: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; " <<< "${OUTPUT}"; then
        echo "  PASS  wrong_login_url_stops_the_start: '${value}'"
    else
        echo "  FAIL  wrong_login_url_stops_the_start: '${value}' ended with code ${CODE}:"
        tail -n 40 <<< "${OUTPUT}"
        FAIL=1
    fi
done

# a refused login address stops the start of the real dashboard and shows no
# part of itself: synthetic markers in the user name, the password, the port,
# the query and the fragment, in addresses that parse and in one that does not
MARKERS=(hermes-user-marker-7f3a hermes-password-marker-7f3a hermes-port-marker-7f3a hermes-query-marker-7f3a hermes-fragment-marker-7f3a)
while IFS='|' read -r reason value; do
    OUTPUT=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps -e "LITELLM_SUBSCRIPTION_LOGIN_URL=${value}" dashboard-root 2>&1 < /dev/null)
    CODE=$?
    SHOWN=""
    for marker in "${MARKERS[@]}"; do
        grep -qF "${marker}" <<< "${OUTPUT}" && SHOWN="${SHOWN} ${marker}"
    done
    if [[ ${CODE} -ne 0 && ${CODE} -ne 124 && -z "${SHOWN}" ]] \
        && grep -qF "configuration error: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; ${reason}" <<< "${OUTPUT}"; then
        echo "  PASS  refused_login_url_shows_no_part_of_itself: ${reason}"
    else
        echo "  FAIL  refused_login_url_shows_no_part_of_itself: ${reason}: code ${CODE}, markers shown:${SHOWN:- none}:"
        tail -n 40 <<< "${OUTPUT}"
        FAIL=1
    fi
done << 'VALUES'
it carries a user name or password|https://hermes-user-marker-7f3a:hermes-password-marker-7f3a@litellm.example.org/mysubs?key=hermes-query-marker-7f3a#hermes-fragment-marker-7f3a
the address cannot be read as a URL|http://hermes-user-marker-7f3a:hermes-password-marker-7f3a@[bad/path?key=hermes-query-marker-7f3a
the port is not a number from 1 to 65535|https://litellm.example.org:hermes-port-marker-7f3a/mysubs?key=hermes-query-marker-7f3a#hermes-fragment-marker-7f3a
VALUES

if [[ ${FAIL} -ne 0 ]]; then
    "${COMPOSE[@]}" logs --tail 120 dashboard dashboard-root dashboard-without-login-url proxy
    exit 1
fi
echo "==> Dashboard below a base path: green"
