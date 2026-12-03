#!/usr/bin/env bash
# Swarm: HERMES_API_SERVER_ALIAS names an alias of the gateway on the overlay
# network dashboard; the gateway stands on a second one, grafana, as well. In a
# Swarm an alias resolves to the virtual address of the service (endpoint_mode
# vip) or to the addresses of its tasks (dnsrr). For each mode the script
# starts the gateway, prints what the alias resolves to, the addresses of the
# task and the address the gateway logs for its API server, and asks 8642
# from a container on each network: it answers on dashboard through the alias
# and refuses on grafana.
#
# Usage: tests/run-swarm.sh   (after `npm run build:check`; not part of `npm test`
# until the runtime of tests/swarm/docker-compose.yml is decided and exists)
set -uo pipefail
source "$(dirname "$0")/stack.sh"
cd "${HERMES_ROOT}/tests/swarm"

stack_use hermes-swarm
COMPOSE=(docker compose -f docker-compose.yml)
IMAGE="${HERMES_GATEWAY_IMAGE}"
PYTHON=/opt/hermes/.venv/bin/python3
PASS=0
FAIL=0
declare -a FAILED_NAMES
_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

stack_down || exit 1
trap 'stack_exit $?' EXIT

# the docker command of the daemon of this stack
inner() {
    "${COMPOSE[@]}" exec -T dind docker "$@"
}

echo "==> hermes gateway in a Swarm"
if ! "${COMPOSE[@]}" up -d --wait --wait-timeout 180 dind; then
    _fail "swarm_daemon_ready" "the daemon of the stack did not answer"
    "${COMPOSE[@]}" logs --tail 40 dind
    exit 1
fi
# the image goes from the daemon of the host to the one of the stack, so no
# registry is asked
if ! docker save "${IMAGE}" | "${COMPOSE[@]}" exec -T dind docker load > /dev/null; then
    _fail "swarm_image_loaded" "${IMAGE} did not reach the daemon of the stack"
    exit 1
fi
inner swarm init > /dev/null || { _fail "swarm_init" "docker swarm init failed"; exit 1; }
for network in dashboard grafana; do
    inner network create --driver overlay --attachable "${network}" > /dev/null \
        || { _fail "swarm_network_${network}" "the overlay network ${network} was not created"; exit 1; }
done

# one gateway per endpoint mode, with its alias on dashboard and a name of
# its own on grafana
for mode in vip dnsrr; do
    inner service create --detach --name "gateway-${mode}" --endpoint-mode "${mode}" \
        --network "name=dashboard,alias=api-${mode}" \
        --network "name=grafana,alias=other-${mode}" \
        --env HERMES_SANDBOX_SSH_PRIVATE_KEY=not-a-real-key \
        --env LITELLM_BASE_URL=http://litellm:4000/v1 \
        --env HERMES_API_SERVER_ALIAS="api-${mode}" \
        "${IMAGE}" > /dev/null || _fail "swarm_${mode}_service_created" "docker service create failed"
done

# the id of the running container of a service
task() {
    inner ps --filter "label=com.docker.swarm.service.name=$1" --format '{{.ID}}' | head -n 1
}
# the health check of the image waits 120s before it counts and asks every
# 30s; a task that stops on a wrong address is started again and never gets
# healthy, so the wait ends after 900s, a bound for a loaded machine
healthy() {
    for _ in $(seq 1 180); do
        inner ps --filter "label=com.docker.swarm.service.name=$1" --format '{{.Status}}' | grep -q "(healthy)" && return 0
        sleep 5
    done
    return 1
}
# answers <network> <host> <port>: the HTTP status of /health from a container
# on that network alone, or the error
answers() {
    inner run --rm --network "$1" --entrypoint "${PYTHON}" "${IMAGE}" -c \
        "import urllib.request
try:
    print(urllib.request.urlopen('http://$2:$3/health', timeout=10).status)
except Exception as error:
    print(type(error).__name__, error)" 2>&1 | tail -n 1
}

for mode in vip dnsrr; do
    service="gateway-${mode}"
    if healthy "${service}"; then
        _pass "swarm_${mode}_gateway_healthy"
    else
        _fail "swarm_${mode}_gateway_healthy" "$(inner service ps --no-trunc --format '{{.CurrentState}} {{.Error}}' "${service}" | head -n 5)"
    fi
    id=$(task "${service}")
    if [[ -n "${id}" ]]; then
        echo "==> ${mode}: api-${mode} resolves to: $(inner exec "${id}" getent ahostsv4 "api-${mode}" | awk '{print $1}' | sort -u | tr '\n' ' ')"
        echo "==> ${mode}: addresses of the task: $(inner inspect --format '{{range $name, $net := .NetworkSettings.Networks}}{{$name}}={{$net.IPAddress}} {{end}}' "${id}")"
    fi
    LOG=$(inner service logs --raw "${service}" 2>&1)
    grep -E "API server: |ERROR: HERMES_" <<< "${LOG}" | sort -u | tail -n 4
    if grep -q "API server: 10\.[0-9.]*:8642, the address of HERMES_API_SERVER_ALIAS" <<< "${LOG}"; then
        _pass "swarm_${mode}_api_server_on_its_task_address"
    else
        _fail "swarm_${mode}_api_server_on_its_task_address" "$(grep -E 'API server: |ERROR' <<< "${LOG}" | tail -n 4)"
    fi
    API=$(answers dashboard "api-${mode}" 8642)
    API_THERE=$(answers grafana "other-${mode}" 8642)
    echo "==> ${mode}: dashboard 8642 ${API}, grafana 8642 ${API_THERE}"
    if [[ "${API}" == "200" && "${API_THERE}" != "200" ]]; then
        _pass "swarm_${mode}_api_server_on_its_network_alone"
    else
        _fail "swarm_${mode}_api_server_on_its_network_alone" "dashboard 8642 ${API}, grafana 8642 ${API_THERE}"
    fi
done

echo ""
echo "==> hermes gateway in a Swarm: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed: ${FAILED_NAMES[*]}"
    exit 1
fi
