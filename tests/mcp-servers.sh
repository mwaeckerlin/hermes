#!/usr/bin/env bash
# MCP servers of the agent (tests/mcp-servers.yml): the sandbox, started
# through its real entrypoint, hands MCP_GITHUB_URL, MCP_GITEA_URL and
# MCP_GITLAB_URL to the SSH sessions of the agent (/etc/environment) each only
# when it is set, and from such a session every server that is set answers its
# health check, the MCP handshake and the list of its tools, while a server
# that is unset or empty stands nowhere in the session. Through MCP_GITEA_URL
# the session reaches a real Gitea, whose token stays in mcp-gitea; the GitLab
# token stays in mcp-gitlab.
#
# Needs the sandbox image of this checkout (`npm run build:check`) and mwaeckerlin/mcp-gitea,
# built in its own project.
# Usage: tests/mcp-servers.sh

set -uo pipefail
cd "$(dirname "$0")"
source stack.sh
source mcp-token-checks.sh
stack_use hermes-mcp-servers

WORK="$(mktemp -d)"
COMPOSE=(docker compose -f mcp-servers.yml)
PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

cleanup() {
    local status=$?
    rm -rf "${WORK}"
    stack_exit "${status}"
}
trap cleanup EXIT
stack_down > /dev/null || exit 1

# the key of this run, as the gateway holds one
ssh-keygen -q -t ed25519 -N "" -C mcp-servers-test -f "${WORK}/key"
HERMES_MCP_TEST_PUBLIC_KEY="$(cat "${WORK}/key.pub")"
export HERMES_MCP_TEST_PUBLIC_KEY
# the GitLab token of this run, held by mcp-gitlab as Docker secret
export MCP_GITLAB_TEST_TOKEN="glpat-hermes-mcp-test-$$-${RANDOM}"

# the entrypoint writes /etc/environment before it starts sshd, and says so
started() {
    local id log
    id=$("${COMPOSE[@]}" ps -q "$1")
    for _ in $(seq 1 120); do
        log=$(docker logs "${id}" 2>&1)
        grep -q '==== Starting SSH Daemon ====' <<< "${log}" && return 0
        sleep 1
    done
    echo "${log}"
    return 1
}

# mcp <service> <variable> <method> <params>: one JSON-RPC request of the
# session to the server its variable names, as the skill of mcp-github sends
# it; prints the JSON of the SSE event of the answer. A server that does not
# listen yet refuses the connection, which curl repeats for at most 60s.
mcp() {
    local request="{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$3\",\"params\":$4}"
    as_agent "$1" "curl -sS --max-time 30 --retry 60 --retry-delay 1 --retry-connrefused \
        -H 'Accept: application/json, text/event-stream' -H 'Content-Type: application/json' \
        -d '${request}' \"\${$2}/\"" 2>&1 | sed -n 's/^data: //p'
}

INITIALIZE='{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"hermes-test","version":"1.0.0"}}'

echo "==> MCP servers of the agent"
"${COMPOSE[@]}" up -d --build --wait --wait-timeout 300 \
    mcp-github mcp-gitea mcp-gitlab sandbox-github-gitea sandbox-gitlab > "${WORK}/up.log" 2>&1 \
    || _fail "stack_starts" "$(tail -n 30 "${WORK}/up.log")"

for sandbox in sandbox-github-gitea sandbox-gitlab; do
    LOG=$(started "${sandbox}") || _fail "${sandbox}_started" "the entrypoint did not start sshd: $(tail -n 15 <<< "${LOG}")"
    docker exec -i "$("${COMPOSE[@]}" ps -q "${sandbox}")" sh -c 'cat > /root/agent-key && chmod 600 /root/agent-key' < "${WORK}/key"
done

ENV_A=$(as_agent sandbox-github-gitea env 2>&1)
ENV_B=$(as_agent sandbox-gitlab env 2>&1)
if grep -qx "MCP_GITHUB_URL=http://mcp-github:4000" <<< "${ENV_A}" \
    && grep -qx "MCP_GITEA_URL=http://mcp-gitea:${MCP_GITEA_TEST_PORT:-4000}" <<< "${ENV_A}" \
    && grep -qx "MCP_GITLAB_URL=http://mcp-gitlab:${MCP_GITLAB_TEST_PORT:-4000}" <<< "${ENV_B}"; then
    _pass "set_servers_reach_the_session"
else
    _fail "set_servers_reach_the_session" "github and gitea set: ${ENV_A}; gitlab set: ${ENV_B}"
fi

# empty (MCP_GITLAB_URL, MCP_GITHUB_URL) and unset (MCP_GITEA_URL) alike
if grep -q '^HOME=' <<< "${ENV_A}" && grep -q '^HOME=' <<< "${ENV_B}" \
    && ! grep -q '^MCP_GITLAB_URL=' <<< "${ENV_A}" \
    && ! grep -q '^MCP_GITHUB_URL=' <<< "${ENV_B}" \
    && ! grep -q '^MCP_GITEA_URL=' <<< "${ENV_B}"; then
    _pass "unset_servers_stand_nowhere"
else
    _fail "unset_servers_stand_nowhere" "github and gitea set: ${ENV_A}; gitlab set: ${ENV_B}"
fi

# answers <service> <variable> <server name> <tool>
answers() {
    local name="$3_answers" health init tools
    health=$(as_agent "$1" "curl -sS --max-time 30 --retry 60 --retry-delay 1 --retry-connrefused -o /dev/null -w '%{http_code}' \"\${$2}/healthz\"" 2>&1)
    init=$(mcp "$1" "$2" initialize "${INITIALIZE}")
    tools=$(mcp "$1" "$2" tools/list '{}')
    if [[ "${health}" == "200" ]] \
        && [[ "$(jq -r '.result.serverInfo.name' <<< "${init}" 2> /dev/null)" == "$3" ]] \
        && jq -e --arg tool "$4" '.result.tools | map(.name) | index($tool)' <<< "${tools}" > /dev/null 2>&1; then
        _pass "${name}"
    else
        _fail "${name}" "healthz ${health}; initialize: ${init:0:300}; tools/list: ${tools:0:300}"
    fi
}
answers sandbox-github-gitea MCP_GITHUB_URL mcp-github github_rest_list_operations
answers sandbox-github-gitea MCP_GITEA_URL mcp-gitea gitea_rest_list_operations
answers sandbox-gitlab MCP_GITLAB_URL mcp-gitlab get_mcp_server_version

# the MCP call of the agent reaches the real Gitea: the user the token of
# mcp-gitea belongs to
CALL='{"name":"gitea_users_rest","arguments":{"operationId":"userGetCurrent","parameters":{}}}'
LOGIN=$(mcp sandbox-github-gitea MCP_GITEA_URL tools/call "${CALL}" | jq -r '.result.content[0].text' 2> /dev/null | jq -r '.data.login' 2> /dev/null)
if [[ "${LOGIN}" == "agent" ]]; then
    _pass "gitea_reached_through_mcp_gitea_url"
else
    _fail "gitea_reached_through_mcp_gitea_url" "answer: ${LOGIN}; mcp-gitea: $("${COMPOSE[@]}" logs --tail 20 mcp-gitea 2>&1)"
fi

# _token_absent <name> <service> <token>: check_token_absent of
# tests/mcp-token-checks.sh, counted in the results of this run
_token_absent() {
    if check_token_absent "$@"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        FAILED_NAMES+=("$1")
    fi
}

# the token of Gitea, read where gitea-setup wrote it, stands nowhere in the
# sandbox that reaches mcp-gitea
if TOKEN=$("${COMPOSE[@]}" run --rm --no-deps --entrypoint cat gitea-setup /etc/gitea/gitea_token 2> /dev/null) \
        && TOKEN="${TOKEN//$'\n'/}" && [[ -n "${TOKEN}" ]]; then
    _token_absent no_gitea_token_in_sandbox sandbox-github-gitea "${TOKEN}"
else
    _fail "no_gitea_token_in_sandbox" "the token of the stack could not be read"
fi

# the token of GitLab stands in mcp-gitlab and nowhere in the sandbox that
# reaches mcp-gitlab
if HELD=$("${COMPOSE[@]}" exec -T mcp-gitlab /usr/bin/node -e \
        'process.stdout.write(require("fs").readFileSync("/run/secrets/gitlab_token", "utf8"))' 2> /dev/null) \
        && [[ "${HELD}" == "${MCP_GITLAB_TEST_TOKEN}" ]]; then
    _token_absent no_gitlab_token_in_sandbox sandbox-gitlab "${MCP_GITLAB_TEST_TOKEN}"
else
    _fail "no_gitlab_token_in_sandbox" "mcp-gitlab does not hold the token of the stack"
fi
unset HELD TOKEN

# an address with a user and a password would hand a credential to every
# shell of the agent: the sandbox refuses to start and names the variable,
# without printing the address
REFUSED=$(timeout 120 "${COMPOSE[@]}" run --rm --no-deps -e MCP_GITEA_URL=http://agent:mcp-test-credential@mcp-gitea:4000 sandbox-gitlab 2>&1)
CODE=$?
if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] && grep -qF "ERROR: MCP_GITEA_URL must be an http:// or https:// address without a user or a password" <<< "${REFUSED}" \
    && ! grep -qF "mcp-test-credential" <<< "${REFUSED}"; then
    _pass "address_with_credentials_refused"
else
    _fail "address_with_credentials_refused" "ended with code ${CODE}: $(tail -n 10 <<< "${REFUSED}")"
fi

echo ""
echo "==> MCP servers of the agent: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    "${COMPOSE[@]}" logs --tail 30
    exit 1
fi
