#!/usr/bin/env bash
# Alert webhook and subscription login end to end (test/docker-compose.yml,
# services alert-*), on a network without internet access:
#  1. the gateway's start stops with a message that names the setting on a
#     malformed LITELLM_SUBSCRIPTION_LOGIN_URL, HERMES_WEBHOOK_DELIVER or
#     HERMES_WEBHOOK_ROUTE, and on a webhook without its secret
#  2. a real ntfy server is the chat platform, tests/alert/litellm_sim.py the
#     LiteLLM whose subscription models fail; the gateway takes its webhook
#     secret as the Docker secret webhook_secret, a second gateway's model is
#     no subscription model; tests/alert signs Grafana alerts and talks on the
#     chat
#  3. the secret stands nowhere in the gateway's config.yaml; from a container
#     that shares only the alert sender's network with the gateway, the
#     webhook is the only port of the gateway that answers (tests/alert_network);
#     from a container that shares only the dashboard's network with it, the
#     health check of its API server answers (tests/dashboard_network), and the
#     gateway turns healthy with its API server on that network
#  4. a gateway that takes its LiteLLM key, the operator's hint and the SSH
#     key as Docker secret files sends the key without the line break that
#     ends its file, the hint with its inner line break, and writes the SSH
#     key file exactly as the secret holds it (tests/alert/test_docker_secrets.py)
#  5. a third gateway renders its message template with a field of the alert,
#     a field the alert lacks and {__raw__}, and answers 413 and 429
#     (tests/alert/test_webhook_template.py); the hermes process of the first
#     gateway runs without HERMES_INTERACTIVE and with local code execution
#     off; with the chat server stopped last, an alert answers 502
#     (tests/alert_undeliverable)
# The stack is removed in every case.
#
# Usage: tests/run-alert.sh   (after `npm run build:check`)
set -uo pipefail
cd "$(dirname "$0")/.."

source tests/stack.sh
stack_use hermes-test
COMPOSE=(docker compose -f test/docker-compose.yml)
stack_down || exit 1
# the webhook secret, for this run only
export ALERT_WEBHOOK_SECRET="alert-webhook-secret-$$-$RANDOM"
# the admin password of the test's Grafana, for this run only
export ALERT_GRAFANA_PASSWORD="alert-grafana-$$-$RANDOM"
FAIL=0
trap 'stack_exit $?' EXIT

# hermes-test, the test image built from the gateway image with tests/, comes
# from `npm run build:test`, once per regression

# a wrong setting stops the start with a message that names it; the check runs
# before hermes starts, the timeout bounds a start that went past it
_refused() {
    local name="$1" expected="$2" service="$3"
    shift 3
    local output code
    output=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps "$@" "${service}" 2>&1)
    code=$?
    if [[ ${code} -ne 0 && ${code} -ne 124 ]] && grep -qF "${expected}" <<< "${output}"; then
        echo "PASS  ${name}"
    else
        echo "FAIL  ${name}: ended with code ${code}:"
        tail -n 30 <<< "${output}"
        FAIL=1
    fi
}
_refused malformed_login_url_stops_the_start "ERROR: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; it must start with http:// or https://" \
    alert-gateway -e LITELLM_SUBSCRIPTION_LOGIN_URL=litellm.example.org/mysubs

# a refused login address stops the start of the real gateway and shows no part
# of itself: synthetic markers in the user name, the password, the port, the
# query and the fragment, in addresses that parse and in one that does not
MARKERS=(hermes-user-marker-7f3a hermes-password-marker-7f3a hermes-port-marker-7f3a hermes-query-marker-7f3a hermes-fragment-marker-7f3a)
_refused_without_markers() {
    local name="$1" expected="$2" value="$3" output code marker shown=""
    output=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps -e "LITELLM_SUBSCRIPTION_LOGIN_URL=${value}" alert-gateway 2>&1)
    code=$?
    for marker in "${MARKERS[@]}"; do
        grep -qF "${marker}" <<< "${output}" && shown="${shown} ${marker}"
    done
    if [[ ${code} -ne 0 && ${code} -ne 124 && -z "${shown}" ]] && grep -qF "${expected}" <<< "${output}"; then
        echo "PASS  ${name}"
    else
        echo "FAIL  ${name}: ended with code ${code}, markers shown:${shown:- none}:"
        tail -n 30 <<< "${output}"
        FAIL=1
    fi
}
_refused_without_markers login_url_with_credentials_shows_none_of_them \
    "ERROR: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; it carries a user name or password" \
    "https://hermes-user-marker-7f3a:hermes-password-marker-7f3a@litellm.example.org/mysubs?key=hermes-query-marker-7f3a#hermes-fragment-marker-7f3a"
_refused_without_markers unreadable_login_url_with_credentials_shows_none_of_them \
    "ERROR: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; the address cannot be read as a URL" \
    "http://hermes-user-marker-7f3a:hermes-password-marker-7f3a@[bad/path?key=hermes-query-marker-7f3a"
_refused_without_markers login_url_with_a_wrong_port_shows_none_of_it \
    "ERROR: LITELLM_SUBSCRIPTION_LOGIN_URL is not usable; the port is not a number from 1 to 65535" \
    "https://litellm.example.org:hermes-port-marker-7f3a/mysubs?key=hermes-query-marker-7f3a#hermes-fragment-marker-7f3a"
_refused deliver_to_log_stops_the_start "ERROR: HERMES_WEBHOOK_DELIVER is 'log'" \
    alert-gateway -e HERMES_WEBHOOK_DELIVER=log
_refused malformed_route_stops_the_start "ERROR: HERMES_WEBHOOK_ROUTE is 'a/b'" \
    alert-gateway -e HERMES_WEBHOOK_ROUTE=a/b
_refused webhook_without_secret_stops_the_start "the webhook has no secret: give the Docker secret webhook_secret or WEBHOOK_SECRET" \
    alert-gateway-other -e WEBHOOK_SECRET=
_refused webhook_without_authentication_stops_the_start "ERROR: WEBHOOK_SECRET is INSECURE_NO_AUTH" \
    alert-gateway-other -e WEBHOOK_SECRET=INSECURE_NO_AUTH

"${COMPOSE[@]}" up -d alert-ntfy alert-litellm alert-gateway alert-gateway-other alert-gateway-template \
    alert-grafana-server alert-alertmanager || exit 1

# the whole log of a gateway, its container output and the logs hermes writes
# into the data volume
_log() {
    "${COMPOSE[@]}" logs --no-color "$1" 2>&1
    "${COMPOSE[@]}" exec -T "$1" sh -c 'cat /opt/data/logs/*.log 2>/dev/null'
}

# waits until the gateway $1 logged every text that follows, or until its
# container exits or 1800 seconds pass (the first start of a fresh gateway
# takes minutes on a loaded machine and logs no event before)
_wait_logged() {
    local service="$1" deadline=$((SECONDS + 1800)) log missing state
    shift
    while [[ ${SECONDS} -lt ${deadline} ]]; do
        log=$(_log "${service}")
        missing=""
        for text in "$@"; do
            grep -qF "${text}" <<< "${log}" || missing="${text}"
        done
        if [[ -z "${missing}" ]]; then
            echo "PASS  ${service}_started"
            return 0
        fi
        state=$(docker inspect --format '{{.State.Status}}' "$("${COMPOSE[@]}" ps -aq "${service}")" 2>/dev/null)
        [[ "${state}" == "exited" ]] && break
        sleep 5
    done
    echo "FAIL  ${service}_started: «${missing}» not logged, container ${state:-unknown}"
    tail -n 60 <<< "${log}"
    return 1
}
# a gateway that did not start fails the tests that ask it, and the others run
_wait_logged alert-gateway "Hermes Gateway Starting" "subscribing to http://alert-ntfy:8080/hermes-in" "[webhook] Listening on" || FAIL=1
_wait_logged alert-gateway-other "Hermes Gateway Starting" "subscribing to http://alert-ntfy:8080/other-in" "[webhook] Listening on" || FAIL=1
_wait_logged alert-gateway-template "Hermes Gateway Starting" "subscribing to http://alert-ntfy:8080/template-in" "[webhook] Listening on" || FAIL=1

# the environment of the running hermes process of alert-gateway, read as its
# user hermes: HERMES_INTERACTIVE, which the service sets, is gone, so hermes
# prompts for no skill credential, and HERMES_CODE_EXECUTION_ENABLED, which the
# service sets to true, is false; the pattern gatewa[y] keeps the shell of this
# command from matching itself
PROCESS_ENV=$("${COMPOSE[@]}" exec -T -u hermes alert-gateway sh -c \
    'for p in /proc/[0-9]*; do
         if tr "\0" " " < "$p/cmdline" 2>/dev/null | grep -q "python[0-9.]* .* gatewa[y] run"; then
             tr "\0" "\n" < "$p/environ"
             exit 0
         fi
     done
     exit 1')
PROCESS_CODE=$?
INTERACTIVE=$(grep -c "^HERMES_INTERACTIVE=" <<< "${PROCESS_ENV}")
if [[ ${PROCESS_CODE} -eq 0 ]] && grep -q "^HOME=" <<< "${PROCESS_ENV}" && [[ "${INTERACTIVE}" == "0" ]]; then
    echo "PASS  gateway_process_is_not_interactive"
else
    echo "FAIL  gateway_process_is_not_interactive: process found: ${PROCESS_CODE}, HERMES_INTERACTIVE lines: ${INTERACTIVE}"
    FAIL=1
fi
if [[ ${PROCESS_CODE} -eq 0 ]] && grep -qx "HERMES_CODE_EXECUTION_ENABLED=false" <<< "${PROCESS_ENV}" \
        && [[ $(grep -c "^HERMES_CODE_EXECUTION_ENABLED=" <<< "${PROCESS_ENV}") == "1" ]]; then
    echo "PASS  code_execution_forced_off"
else
    echo "FAIL  code_execution_forced_off: process found: ${PROCESS_CODE}; $(grep "^HERMES_CODE_EXECUTION_ENABLED=" <<< "${PROCESS_ENV}")"
    FAIL=1
fi
unset PROCESS_ENV

# the secret files of secrets-gateway, each ending with a line break as an
# editor or `echo` leaves one; the hint and the SSH key carry inner ones
KEYS=$("${COMPOSE[@]}" run --rm --no-deps --entrypoint /bin/sh alert-gateway -c \
    'ssh-keygen -q -t ed25519 -N "" -C secrets-test -f /tmp/k && cat /tmp/k') || exit 1
export SECRETS_SSH_PRIVATE_KEY="${KEYS}"$'\n'
export SECRETS_LITELLM_API_KEY="alert-secret-key-$$"$'\n'
export SECRETS_ENVIRONMENT_HINT=$'first line of the operator hint\nsecond line of the operator hint\n'
"${COMPOSE[@]}" run --rm secrets-gateway -z ping || echo "==> secrets-gateway ended with code $?"

"${COMPOSE[@]}" run --rm alert-check || FAIL=1

# the plugin of the gateway whose failing model is no subscription model
# posted nothing in the whole run, measured at the plugin's own log line,
# whatever order the messages took on the chat; the failed turn happened
OTHER_LOG=$(_log alert-gateway-other)
if grep -qF "model=broken/model" <<< "${OTHER_LOG}" && ! grep -qF "subscription-login: login link posted" <<< "${OTHER_LOG}"; then
    echo "PASS  other_gateway_posted_no_login_link"
else
    echo "FAIL  other_gateway_posted_no_login_link: $(grep -F -e 'subscription-login' -e 'model=broken/model' <<< "${OTHER_LOG}" | tail -n 5)"
    FAIL=1
fi

# the gateway whose model is a subscription model posted the link once for
# the one turn of the suite, however often hermes tried the model in it
# the container output and the log file can carry the same line, with the
# prefix of compose in front of the first
POSTED=$(_log alert-gateway | grep -F "subscription-login: login link posted" | sed 's/^[^|]*| //' | sort -u | wc -l)
if [[ "${POSTED}" == "1" ]]; then
    echo "PASS  login_link_posted_once_per_turn"
else
    echo "FAIL  login_link_posted_once_per_turn: posted ${POSTED} times"
    FAIL=1
fi

# in the place of the alert sender, on its network alone: every TCP port of
# the gateway, 1 to 65535
"${COMPOSE[@]}" run --rm alert-grafana-probe || FAIL=1

# in the place of the dashboard, on its network alone: the health check of the
# gateway's API server at GATEWAY_HEALTH_URL (tests/dashboard_network), with
# the gateway's API_SERVER_KEY from the .env of its data volume, where the
# dashboard of docker-compose.yml finds it
GATEWAY_API_SERVER_KEY=$("${COMPOSE[@]}" exec -T -u hermes alert-gateway sed -n 's/^API_SERVER_KEY=//p' /opt/data/.env)
export GATEWAY_API_SERVER_KEY
"${COMPOSE[@]}" run --rm alert-dashboard-probe || FAIL=1

# the HEALTHCHECK of the image asks the API server where it listens, here on
# the address of HERMES_API_SERVER_ALIAS; the image checks every 30 seconds
# after a start period of 120, and a loaded machine needs some rounds more
HEALTH=""
for _ in $(seq 1 120); do
    HEALTH=$(docker inspect --format '{{.State.Health.Status}}' "$("${COMPOSE[@]}" ps -q alert-gateway)" 2>&1)
    [[ "${HEALTH}" == "healthy" || "${HEALTH}" == "unhealthy" ]] && break
    sleep 5
done
if [[ "${HEALTH}" == "healthy" ]]; then
    echo "PASS  gateway_healthy_with_the_api_server_on_its_network"
else
    echo "FAIL  gateway_healthy_with_the_api_server_on_its_network: «${HEALTH}», last check: $(docker inspect --format '{{range .State.Health.Log}}{{.Output}}{{end}}' "$("${COMPOSE[@]}" ps -q alert-gateway)" 2>&1 | tail -n 3)"
    FAIL=1
fi

# the SSH key file the entrypoint writes from the secret is the secret's file,
# byte for byte, and a key ssh-keygen reads
"${COMPOSE[@]}" up -d secrets-gateway || exit 1
WRITTEN=""
for _ in $(seq 1 60); do
    WRITTEN=$("${COMPOSE[@]}" exec -T secrets-gateway sha256sum /run/hermes-ssh/hermes-sandbox 2>/dev/null | cut -d' ' -f1)
    [[ -n "${WRITTEN}" ]] && break
    sleep 2
done
EXPECTED=$(printf '%s' "${SECRETS_SSH_PRIVATE_KEY}" | sha256sum | cut -d' ' -f1)
if [[ "${WRITTEN}" == "${EXPECTED}" ]] \
        && "${COMPOSE[@]}" exec -T secrets-gateway ssh-keygen -y -f /run/hermes-ssh/hermes-sandbox > /dev/null; then
    echo "PASS  ssh_key_from_secret_written_as_it_is"
else
    echo "FAIL  ssh_key_from_secret_written_as_it_is: written ${WRITTEN:-nothing}, the secret ${EXPECTED}"
    FAIL=1
fi
"${COMPOSE[@]}" rm -sf secrets-gateway > /dev/null 2>&1

# hermes reads the secret from the environment; config.yaml on the volume
# never holds it
if "${COMPOSE[@]}" exec -T alert-gateway sh -c \
        'grep -q "webhooks\|grafana" /opt/data/config.yaml && ! grep -qF "$1" /opt/data/config.yaml' _ "${ALERT_WEBHOOK_SECRET}"; then
    echo "PASS  webhook_secret_not_in_config"
else
    echo "FAIL  webhook_secret_not_in_config: config.yaml carries the secret, or holds no webhook route"
    FAIL=1
fi

# the chat server stops last: an alert the gateway cannot deliver answers 502
# (tests/alert_undeliverable)
"${COMPOSE[@]}" stop alert-ntfy > /dev/null 2>&1 || FAIL=1
"${COMPOSE[@]}" run --rm --no-deps alert-undeliverable-check || FAIL=1

if [[ ${FAIL} -ne 0 ]]; then
    "${COMPOSE[@]}" logs --no-color --tail 80 alert-gateway alert-gateway-other alert-gateway-template alert-litellm
    exit 1
fi
echo "==> Alert webhook and subscription login: green"
