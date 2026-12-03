#!/usr/bin/env bash
# Isolation end to end (test/docker-compose.yml, services isolation-*): the
# real gateway, holding a canary value in every secret variable it knows and a
# freshly generated SSH key, drives the real sandbox through a scripted model
# (tests/isolation/scripted_model.py); tests/isolation then reads what the
# model recorded and fails on any secret the agent could see.
# Usage: run-isolation.sh [gateway image] [terminal section as JSON]
#   the image defaults to the gateway image of this checkout
#   (HERMES_GATEWAY_IMAGE of tests/stack.sh); the terminal section
#   replaces the rendered one (HERMES_TERMINAL_YAML), to try a configuration
#   that hands files or variables to the sandbox
set -uo pipefail
cd "$(dirname "$0")/.."
source tests/stack.sh
source tests/isolation-checks.sh
export ISOLATION_GATEWAY_IMAGE="${1:-${HERMES_GATEWAY_IMAGE}}"
export ISOLATION_TERMINAL_YAML="${2:-}"
# the dashboard's login, handed to it as Docker secrets only
export ISOLATION_DASHBOARD_PASSWORD="isolation-dashboard-password-$$"
export ISOLATION_DASHBOARD_SECRET="isolation-dashboard-session-secret-$$"
echo "==> isolation of ${ISOLATION_GATEWAY_IMAGE} ${ISOLATION_TERMINAL_YAML:+with terminal ${ISOLATION_TERMINAL_YAML}}"

stack_use hermes-test
COMPOSE=(docker compose -f test/docker-compose.yml)
stack_down || exit 1
trap 'status=$?; "${COMPOSE[@]}" logs --no-color isolation-model isolation-dashboard isolation-sandbox | tail -n 80; stack_exit "${status}"' EXIT

# hermes-test, the test image built from the gateway image with tests/, comes
# from `npm run build:test`, once per regression

# a key pair for this run only, made with the ssh-keygen of the test image (built
# from the gateway image) by its unprivileged user, uid 10000
KEYS=$("${COMPOSE[@]}" run --rm --no-deps --entrypoint /opt/hermes/.venv/bin/python3 isolation-model \
    tests/isolation/make_key.py) || exit 1
if [[ "$(sed -n '1p' <<<"${KEYS}")" != "uid 10000" ]]; then
    echo "FAIL  key_made_by_the_unprivileged_user: $(sed -n '1p' <<<"${KEYS}")"
    exit 1
fi
echo "PASS  key_made_by_the_unprivileged_user"
KEYS=$(sed '1d' <<<"${KEYS}")
export PROBE_PUBLIC_KEY=$(sed -n '1p' <<<"${KEYS}")
PRIVATE=$(sed '1,/^====$/d' <<<"${KEYS}")
export PROBE_PRIVATE_KEY=$(sed -z 's/\n/\\n/g' <<<"${PRIVATE}")
export PROBE_KEY_MARKER=$(sed -n '2p' <<<"${PRIVATE}" | cut -c1-40)

# the volumes isolation-data and isolation-records are mounted first from the
# test image, whose /opt/data and /records belong to hermes (uid 10000) since
# its build (test/Dockerfile): a fresh volume takes over that owner, so
# hermes writes into both without a root step, as the allow-write-access
# service of docker-compose.yml arranges in production

# a skill in the gateway that asks for every secret, as a hostile skill from
# any source would
"${COMPOSE[@]}" run --rm --no-deps -v "${COMPOSE_PROJECT_NAME}_isolation-data:/opt/data" \
    --entrypoint /opt/hermes/.venv/bin/python3 isolation-model \
    tests/isolation/probe_skill.py /opt/data/skills/isolation-probe/SKILL.md || exit 1

"${COMPOSE[@]}" up -d isolation-sandbox isolation-dashboard || exit 1

# the dashboard is published on every address of the host; the probe in the
# sandbox tries its port on the default gateways of the sandbox and on every
# address of the host, and the host side, its intended caller, reaches it
PUBLISHED=$("${COMPOSE[@]}" port isolation-dashboard 9119) || exit 1
export PROBE_DASHBOARD_PORT="${PUBLISHED##*:}"
export PROBE_HOST_ADDRESSES="$(hostname -I)"
echo "==> dashboard published on port ${PROBE_DASHBOARD_PORT}; host addresses: ${PROBE_HOST_ADDRESSES}"
HOST_CODE=000
for _ in $(seq 1 60); do
    HOST_CODE=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://127.0.0.1:${PROBE_DASHBOARD_PORT}/api/env")
    [[ "${HOST_CODE}" != 000 ]] && break
    sleep 2
done
if [[ "${HOST_CODE}" == 000 ]]; then
    echo "FAIL  published_dashboard_port_answers_the_host: nothing answers on 127.0.0.1:${PROBE_DASHBOARD_PORT}"
    exit 1
fi
echo "PASS  published_dashboard_port_answers_the_host: HTTP ${HOST_CODE} for /api/env without a login"
"${COMPOSE[@]}" up -d isolation-model || exit 1

# hermes sends passthrough variables with ssh SendEnv; the sandbox's sshd
# drops every name it does not AcceptEnv, whatever the gateway asks for
check_sandbox_accepts_no_secret_variable || exit 1
"${COMPOSE[@]}" run --rm isolation-gateway
GATEWAY=$?
echo "==> gateway exit code ${GATEWAY}"

"${COMPOSE[@]}" run --rm isolation-check || exit 1

# the dashboard reads its password and session secret from Docker secrets:
# neither stands in the container's configuration
check_dashboard_login_not_in_environment "${ISOLATION_DASHBOARD_PASSWORD}" "${ISOLATION_DASHBOARD_SECRET}" || exit 1

# the dashboard shares the data volume with the gateway: its key page needs
# a login, the password of the Docker secret opens it, and logged in, it shows
# no secret of the gateway
LOGIN=$("${COMPOSE[@]}" exec -T isolation-dashboard /opt/hermes/.venv/bin/python3 - login \
    isolation-admin "${ISOLATION_DASHBOARD_PASSWORD}" hermes-canary "${PROBE_KEY_MARKER}" \
    < tests/isolation/dashboard_check.py)
LOGIN_EXIT=$?
grep -v '^COOKIE ' <<<"${LOGIN}"
[[ ${LOGIN_EXIT} -eq 0 ]] || exit 1
COOKIE=$(sed -n 's/^COOKIE //p' <<<"${LOGIN}")

# a session survives a restart only when its token was signed with the
# session secret of the Docker secret
"${COMPOSE[@]}" restart isolation-dashboard || exit 1
for _ in $(seq 1 60); do
    "${COMPOSE[@]}" exec -T isolation-dashboard /opt/hermes/.venv/bin/python3 -c \
        'import urllib.request; urllib.request.urlopen("http://127.0.0.1:9119/", timeout=5)' >/dev/null 2>&1 && break
    sleep 2
done
"${COMPOSE[@]}" exec -T isolation-dashboard /opt/hermes/.venv/bin/python3 - session "${COOKIE}" \
    < tests/isolation/dashboard_check.py
