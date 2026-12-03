#!/usr/bin/env bash
# Hindsight memory end to end (test/docker-compose.yml):
#  1. the gateway image, started through its real entrypoint with
#     HERMES_MEMORY_PROVIDER=hindsight, reports the provider as installed and
#     available (`hermes memory status`)
#  1a. the entrypoint on a volume of its own (entrypoint-gateway): its start
#     log, OVERWRITE_CONFIG, the refusal of a configuration that hands
#     variables or files to the sandbox, and HERMES_PLUGIN_INSTALL_ATTEMPTS;
#     `hermes mcp test` of the shared bank with the Hindsight key from the
#     Docker secret hindsight_api_key, and without a key
#  2. the Hindsight server, the key-adding proxy and the hermes test container
#     run tests/e2e; the exit code of the test container is the result
#  3. the hermes test container holds the key itself (HINDSIGHT_API_KEY) and
#     runs tests/e2e_key against the server without the proxy
# The stack is removed in every case.
set -uo pipefail
cd "$(dirname "$0")/.."

source tests/stack.sh
stack_use hermes-test
COMPOSE=(docker compose -f test/docker-compose.yml)
# the dashboard login of the first-start stack, for this run only
export ISOLATION_DASHBOARD_PASSWORD="e2e-dashboard-password-$$"
export ISOLATION_DASHBOARD_SECRET="e2e-dashboard-secret-$$-$RANDOM"
# the Docker secret hindsight_api_key: the tenant key the test's Hindsight demands
export HINDSIGHT_SECRET_TEST_KEY="hermes-e2e-proxy-key"
# a failed check of the entrypoint and the shared bank lets the others run
FAIL=0
stack_down || exit 1
trap 'stack_exit $?' EXIT

# the memory provider without and with the plugin subscription-login, which
# the gateway enables in config.yaml when the login link is set
for service in gateway-memory-status gateway-memory-status-login; do
    name="${service//-/_}"
    echo "==> gateway entrypoint: hermes memory status (${service})"
    STATUS=$("${COMPOSE[@]}" run --rm "${service}" 2>&1)
    STATUS_CODE=$?
    echo "${STATUS}"
    # the output counts only after a successful exit
    if [[ ${STATUS_CODE} -ne 0 ]]; then
        echo "FAIL  ${name}: hermes memory status ended with code ${STATUS_CODE}"
        exit 1
    fi
    for expected in "Hindsight: local_external at http://hindsight-proxy:8888, bank hermes-start, mode hybrid" \
                    "Provider:  hindsight" "Plugin:    installed ✓" "Status:    available ✓"; do
        if ! grep -qF "${expected}" <<<"${STATUS}"; then
            echo "FAIL  ${name}: missing «${expected}»"
            exit 1
        fi
    done
    if grep -qi "warning" <<<"${STATUS}"; then
        echo "FAIL  ${name}: the gateway start printed a warning"
        exit 1
    fi
    echo "PASS  ${name}"
done

# the start log of the entrypoint shows every configured address without its
# user information, query and fragment, the summary of config.yaml included
echo "==> gateway entrypoint: addresses in the start log"
START_LOG=$("${COMPOSE[@]}" run --rm gateway-start-log 2>&1)
ENTRYPOINT_LOG=$(sed '/==== Starting Hermes Gateway ====/q' <<<"${START_LOG}")
MISSING=""
for expected in "==== Starting Hermes Gateway ====" "  - LiteLLM (http://litellm-proxy:4000/v1)" \
                "Subscription login: https://litellm.example.org/mysubs," "at http://hindsight-proxy:8888, bank" \
                "Hindsight shared bank as MCP server: http://hindsight-proxy:8888/mcp/shared/" \
                "  model.base_url: http://litellm-proxy:4000/v1"; do
    grep -qF "${expected}" <<<"${ENTRYPOINT_LOG}" || MISSING="${expected}"
done
if [[ -z "${MISSING}" ]] && ! grep -qF "synthetic-token" <<<"${ENTRYPOINT_LOG}"; then
    echo "PASS  start_log_shows_addresses_without_credentials"
else
    echo "FAIL  start_log_shows_addresses_without_credentials: missing «${MISSING}», or a credential in:"
    grep -F -e "synthetic-token" -e "LiteLLM" -e "Hindsight" -e "base_url" <<<"${ENTRYPOINT_LOG}"
    exit 1
fi
# the order in which files/config.yaml.j2 selects the main model's provider
if grep -qxF "LLM selection priority: LiteLLM -> OpenRouter -> OpenAI -> Anthropic -> Google" <<<"${ENTRYPOINT_LOG}"; then
    echo "PASS  start_log_names_the_selection_order_of_the_template"
else
    echo "FAIL  start_log_names_the_selection_order_of_the_template: $(grep -F "selection priority" <<<"${ENTRYPOINT_LOG}")"
    FAIL=1
fi

# _entrypoint <compose run options…>: one run of entrypoint-gateway; its output
# in OUTPUT, its exit code in CODE, 124 when it ran past five minutes
_entrypoint() {
    OUTPUT=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps "$@" entrypoint-gateway 2>&1)
    CODE=$?
}
# _entrypoint_stops <name> <expected text> <compose run options…>: the
# entrypoint ends with an error that holds the text, before hermes starts
_entrypoint_stops() {
    local name="$1" expected="$2"
    shift 2
    _entrypoint "$@"
    if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] && grep -qF "${expected}" <<<"${OUTPUT}" \
            && ! grep -qF "Dropping root privileges" <<<"${OUTPUT}"; then
        echo "PASS  ${name}"
    else
        echo "FAIL  ${name}: ended with code ${CODE}:"
        tail -n 30 <<<"${OUTPUT}"
        FAIL=1
    fi
}
# _active_max_turns <file>: the line agent.max_turns of a file of the volume, read as hermes
_active_max_turns() {
    "${COMPOSE[@]}" run --rm --no-deps --user 10000:10000 --entrypoint grep entrypoint-gateway \
        -m 1 "max_turns:" "/opt/data/$1" 2> /dev/null
}

# OVERWRITE_CONFIG=false writes config.yaml on an empty volume and keeps the
# one it finds afterwards; unset, every start writes it anew
echo "==> gateway entrypoint: OVERWRITE_CONFIG"
_entrypoint -e OVERWRITE_CONFIG=false -e HERMES_MAX_TURNS=11
FIRST="${CODE} $(grep -cxF "config.yaml written" <<<"${OUTPUT}") $(_active_max_turns config.yaml)"
_entrypoint -e OVERWRITE_CONFIG=false -e HERMES_MAX_TURNS=22
KEPT="${CODE} $(grep -cxF "config.yaml preserved (OVERWRITE_CONFIG=false)" <<<"${OUTPUT}") $(_active_max_turns config.yaml) / $(_active_max_turns config.yaml.rendered)"
_entrypoint -e HERMES_MAX_TURNS=22
RENEWED="${CODE} $(grep -cxF "config.yaml written" <<<"${OUTPUT}") $(_active_max_turns config.yaml)"
if [[ "${FIRST}" == "0 1   max_turns: 11" && "${KEPT}" == "0 1   max_turns: 11 /   max_turns: 22" \
        && "${RENEWED}" == "0 1   max_turns: 22" ]]; then
    echo "PASS  overwrite_config_false_keeps_the_active_config"
else
    echo "FAIL  overwrite_config_false_keeps_the_active_config: first start «${FIRST}», kept «${KEPT}», renewed «${RENEWED}»"
    FAIL=1
fi

# a configuration that hands gateway variables or files to the sandbox, or
# runs an MCP server inside the gateway, stops the start
_entrypoint_stops env_passthrough_stops_the_entrypoint "ERROR: terminal.env_passthrough" \
    -e 'HERMES_TERMINAL_YAML={"backend":"ssh","env_passthrough":["LITELLM_API_KEY"]}'
_entrypoint_stops credential_files_stop_the_entrypoint "ERROR: terminal.credential_files" \
    -e 'HERMES_TERMINAL_YAML={"backend":"ssh","credential_files":["hindsight/config.json"]}'
_entrypoint_stops local_mcp_server_stops_the_entrypoint "ERROR: mcp_servers.time runs \`uvx\` inside the gateway" \
    -e 'HERMES_MCP_SERVERS_YAML={"time":{"command":"uvx","args":["mcp-server-time"]}}'

# HERMES_PLUGIN_INSTALL_ATTEMPTS is a number of 1 or more
_entrypoint_stops plugin_install_attempts_zero_refused "invalid HERMES_PLUGIN_INSTALL_ATTEMPTS: '0'" \
    -e HERMES_PLUGIN_INSTALL_ATTEMPTS=0
_entrypoint_stops plugin_install_attempts_word_refused "invalid HERMES_PLUGIN_INSTALL_ATTEMPTS: 'two'" \
    -e HERMES_PLUGIN_INSTALL_ATTEMPTS=two
# without a network the install of the Hindsight plugin fails every time: the
# entrypoint tries exactly HERMES_PLUGIN_INSTALL_ATTEMPTS times and stops
_entrypoint_stops plugin_install_gives_up_after_its_attempts \
    "ERROR: the Hindsight memory provider could not be installed in 2 attempts" \
    -e HERMES_MEMORY_PROVIDER=hindsight -e HERMES_PLUGIN_INSTALL_ATTEMPTS=2
TRIED=$(grep -c "^==== Installing the Hindsight memory provider, attempt [0-9]* of 2 ====$" <<<"${OUTPUT}")
if [[ "${TRIED}" == "2" ]]; then
    echo "PASS  plugin_install_tried_as_often_as_configured"
else
    echo "FAIL  plugin_install_tried_as_often_as_configured: ${TRIED} attempts:"
    grep -F "Installing the Hindsight memory provider" <<<"${OUTPUT}"
    FAIL=1
fi

# the shared bank as MCP server of hermes: with the Hindsight key from the
# Docker secret hindsight_api_key, `hermes mcp test` connects and lists the
# bank's tools; without it, the server refuses the connect
echo "==> Hindsight key from the Docker secret hindsight_api_key"
SECRET_RUN=$("${COMPOSE[@]}" run --rm hindsight-secret-gateway 2>&1)
SECRET_CODE=$?
if [[ ${SECRET_CODE} -eq 0 ]] && grep -qxF "HINDSIGHT_API_KEY from secret" <<<"${SECRET_RUN}" \
        && grep -qF "Connected (" <<<"${SECRET_RUN}" && grep -qE "Tools discovered: [1-9]" <<<"${SECRET_RUN}" \
        && ! grep -qF "${HINDSIGHT_SECRET_TEST_KEY}" <<<"${SECRET_RUN}"; then
    echo "PASS  shared_bank_mcp_with_the_key_from_the_secret"
else
    echo "FAIL  shared_bank_mcp_with_the_key_from_the_secret: ended with code ${SECRET_CODE}:"
    grep -v -F "${HINDSIGHT_SECRET_TEST_KEY}" <<<"${SECRET_RUN}" | tail -n 30
    FAIL=1
fi
KEYLESS_RUN=$("${COMPOSE[@]}" run --rm hindsight-keyless-gateway 2>&1)
KEYLESS_CODE=$?
if [[ ${KEYLESS_CODE} -ne 0 ]] && grep -qF "Connection failed" <<<"${KEYLESS_RUN}"; then
    echo "PASS  shared_bank_mcp_without_the_key_refused"
else
    echo "FAIL  shared_bank_mcp_without_the_key_refused: ended with code ${KEYLESS_CODE}:"
    tail -n 30 <<<"${KEYLESS_RUN}"
    FAIL=1
fi

# waits until the gateway service $1 prints its start banner, exits, or the
# deadline in seconds ($2) passes; prints why it stopped waiting
_wait_gateway_start() {
    local service="$1" deadline=$((SECONDS + $2)) id state
    while [[ ${SECONDS} -lt ${deadline} ]]; do
        # the whole log first: grep -q stops at the match, the logs command then
        # dies on a closed pipe, and pipefail would count the match as a miss
        if grep -qF "Hermes Gateway Starting" <<< "$("${COMPOSE[@]}" logs --no-color "${service}" 2>&1)"; then
            echo "started"
            return 0
        fi
        id=$("${COMPOSE[@]}" ps -aq "${service}")
        state=$(docker inspect --format '{{.State.Status}}' "${id}" 2>/dev/null)
        if [[ "${state}" == "exited" ]]; then
            echo "exited"
            return 1
        fi
        sleep 5
    done
    echo "deadline"
    return 1
}

# the first start on an empty volume with the dashboard on the same volume
# reaches the start banner and keeps running (regression: «Plugin 'hindsight'
# was not published: Plugin enablement changed while preparing the update;
# retry.» stopped the gateway, because the dashboard's init rewrote
# config.yaml during the install)
echo "==> first start on an empty volume shared with the dashboard"
"${COMPOSE[@]}" up -d first-start-gateway first-start-dashboard first-start-config-rewriter || exit 1
RESULT=$(_wait_gateway_start first-start-gateway 1800)
sleep 30
STATE=$(docker inspect --format '{{.State.Status}}' "$("${COMPOSE[@]}" ps -aq first-start-gateway)" 2>/dev/null)
REWRITTEN=$("${COMPOSE[@]}" logs --no-color first-start-config-rewriter 2>&1)
if [[ "${REWRITTEN}" != *"config.yaml rewritten while the dependency lock is held"* ]]; then
    echo "FAIL  first_start_with_dashboard_on_the_volume: config.yaml was not rewritten during the install: ${REWRITTEN}"
    exit 1
fi
if [[ "${RESULT}" == "started" && "${STATE}" == "running" ]]; then
    echo "PASS  first_start_with_dashboard_on_the_volume"
else
    echo "FAIL  first_start_with_dashboard_on_the_volume: ${RESULT}, ${STATE}"
    "${COMPOSE[@]}" logs --no-color --tail 40 first-start-gateway first-start-dashboard
    # hermes writes why the gateway stopped after its banner into the volume only
    "${COMPOSE[@]}" run --rm --no-deps --entrypoint cat first-start-config-rewriter /opt/data/logs/errors.log
    exit 1
fi
# the running gateway turns healthy from the HEALTHCHECK of the image, which
# Swarm acts on (regression: Swarm stopped the gateway again and again with
# «dockerexec: unhealthy container»)
GATEWAY_ID=$("${COMPOSE[@]}" ps -aq first-start-gateway)
HEALTH=""
DEADLINE=$((SECONDS + 400))
while [[ ${SECONDS} -lt ${DEADLINE} ]]; do
    HEALTH=$(docker inspect --format '{{.State.Health.Status}}' "${GATEWAY_ID}" 2>/dev/null)
    [[ "${HEALTH}" == "healthy" ]] && break
    sleep 10
done
if [[ "${HEALTH}" == "healthy" ]]; then
    echo "PASS  gateway_turns_healthy"
else
    echo "FAIL  gateway_turns_healthy: «${HEALTH}», last check: $(docker inspect --format '{{range .State.Health.Log}}{{.Output}}{{end}}' "${GATEWAY_ID}" 2>&1 | tail -n 3)"
    exit 1
fi

# the shared bank answers the MCP connect with the gateway's key: the startup
# discovery of hermes registers the bank's tools (regression: the MCP entry
# went out without the bearer, Hindsight answered 401, and hermes fell back to
# SSE, which Hindsight does not speak there)
REGISTERED=""
DEADLINE=$((SECONDS + 300))
while [[ ${SECONDS} -lt ${DEADLINE} ]]; do
    REGISTERED=$("${COMPOSE[@]}" exec -T -u hermes first-start-gateway grep -h -E -m 1 \
        "MCP server 'hindsight-shared' \(HTTP\): registered [1-9][0-9]* tool" /opt/data/logs/agent.log 2>/dev/null)
    [[ -n "${REGISTERED}" ]] && break
    sleep 5
done
GATEWAY_LOG=$("${COMPOSE[@]}" logs --no-color first-start-gateway 2>&1)
if [[ -n "${REGISTERED}" && "${GATEWAY_LOG}" != *"hindsight-shared"*"HTTP 401"* && "${GATEWAY_LOG}" != *"SSEError"* ]]; then
    echo "PASS  shared_bank_mcp_with_the_key"
else
    echo "FAIL  shared_bank_mcp_with_the_key: registered «${REGISTERED}»; $(grep -i "hindsight-shared\|SSEError" <<<"${GATEWAY_LOG}" | tail -n 3)"
    exit 1
fi
"${COMPOSE[@]}" rm -sf first-start-gateway first-start-dashboard first-start-config-rewriter > /dev/null 2>&1

# a gateway stopped in the middle of its first install and started again on
# the half-written volume gets through, as a restart by Swarm must; the volume
# carries the links into /tmp that the images up to 1.0.8 made of gateway.pid
# and gateway.lock (regression: hermes refused the linked lock with «Too many
# levels of symbolic links» and the gateway exited with code 1 after its banner)
echo "==> restart in the middle of the first install, on a volume of 1.0.8"
"${COMPOSE[@]}" run --rm --no-deps --entrypoint /bin/sh restart-gateway -c \
    'ln -s /tmp/gateway.pid /opt/data/gateway.pid && ln -s /tmp/gateway.lock /opt/data/gateway.lock' || exit 1
"${COMPOSE[@]}" up -d restart-gateway || exit 1
DEADLINE=$((SECONDS + 600))
until grep -qF "Installing the Hindsight memory provider" <<< "$("${COMPOSE[@]}" logs --no-color restart-gateway 2>&1)" \
        || [[ ${SECONDS} -ge ${DEADLINE} ]]; do
    sleep 2
done
sleep 20
"${COMPOSE[@]}" kill restart-gateway > /dev/null 2>&1
"${COMPOSE[@]}" start restart-gateway > /dev/null 2>&1
RESULT=$(_wait_gateway_start restart-gateway 1800)
if [[ "${RESULT}" == "started" ]]; then
    echo "PASS  restart_during_first_install"
else
    echo "FAIL  restart_during_first_install: ${RESULT}"
    "${COMPOSE[@]}" logs --no-color --tail 40 restart-gateway
    exit 1
fi
# without a dashboard on the volume, whose init would write API_SERVER_KEY,
# the gateway creates the key of its API server itself and turns healthy
GATEWAY_ID=$("${COMPOSE[@]}" ps -aq restart-gateway)
HEALTH=""
DEADLINE=$((SECONDS + 400))
while [[ ${SECONDS} -lt ${DEADLINE} ]]; do
    HEALTH=$(docker inspect --format '{{.State.Health.Status}}' "${GATEWAY_ID}" 2>/dev/null)
    [[ "${HEALTH}" == "healthy" ]] && break
    sleep 10
done
if [[ "${HEALTH}" == "healthy" ]]; then
    echo "PASS  gateway_healthy_without_dashboard"
else
    echo "FAIL  gateway_healthy_without_dashboard: «${HEALTH}», last check: $(docker inspect --format '{{range .State.Health.Log}}{{.Output}}{{end}}' "${GATEWAY_ID}" 2>&1 | tail -n 3)"
    "${COMPOSE[@]}" logs --no-color --tail 40 restart-gateway
    exit 1
fi
# the running gateway holds its lock in a file of the volume, no longer in a
# link into /tmp
if "${COMPOSE[@]}" exec -T restart-gateway sh -c \
        'test ! -L /opt/data/gateway.lock && test ! -L /opt/data/gateway.pid && test -f /opt/data/gateway.lock'; then
    echo "PASS  links_of_1.0.8_replaced"
else
    echo "FAIL  links_of_1.0.8_replaced: $("${COMPOSE[@]}" exec -T restart-gateway ls -l /opt/data/gateway.lock /opt/data/gateway.pid 2>&1)"
    exit 1
fi
"${COMPOSE[@]}" rm -sf restart-gateway > /dev/null 2>&1

"${COMPOSE[@]}" up --abort-on-container-exit --exit-code-from hindsight-e2e \
    hindsight-e2e hindsight-proxy hindsight || exit 1

echo "==> Hindsight key held by the gateway"
"${COMPOSE[@]}" up -d hindsight || exit 1
"${COMPOSE[@]}" run --rm hindsight-e2e-key || exit 1
exit "${FAIL}"
