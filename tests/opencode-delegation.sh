#!/usr/bin/env bash
# OpenCode delegation contract: the agent's sandbox hands a development task to
# a central OpenCode server and gets the result back, headless.
#
#   - the sandbox image carries the OpenCode client, opencode-delegate and the
#     skill opencode-delegation
#   - the sandbox entrypoint hands HERMES_OPENCODE_URL to the SSH sessions of
#     the agent (/etc/environment)
#   - `opencode-delegate` from a sandbox reaches an OpenCode server through the
#     front that adds the server's password, the task reaches OpenCode's model,
#     and the answer comes back on stdout together with the session id; a
#     follow-up in the same session is answered too
#   - the central server as production pulls it, mwaeckerlin/opencode:sandbox,
#     answers the delegation as well, with the OpenCode release that image
#     carries
#   - a server with a password refuses the sandbox, which holds no password,
#     with a clear message, while it answers a client that has it
#   - an unreachable or stalled server ends the command with its message, and
#     the whole command ends at HERMES_OPENCODE_TIMEOUT, also when a wait
#     starts just before it; a malformed or overlong HERMES_OPENCODE_TIMEOUT
#     is named
#   - the real server keeps the id a client gives its prompt, lists the
#     messages in the order it stored them, and keeps a run with tool steps or
#     a subagent between its prompt and its idle message, which the command
#     builds on
#   - on the real server, the command answers with the answer to its own
#     prompt: in a continued session that still runs an earlier prompt, with
#     the wait route and without it, when another client prompts right before
#     or right after it, when the run gets the result of a child session as a
#     synthetic message and goes on, when the server retries a failed request
#     to the model, and when the answer lies beyond the first page of the
#     message list; it answers within one wait of the end of the run and does
#     not wait for the run of a later prompt; a run that fails ends the command
#     with what OpenCode reported; a server that names its version late still
#     gets the API of OpenCode 2, and an answer of GET /api/info that names no
#     generation ends the command with its status
#
# The OpenCode server runs from the sandbox image (the same OpenCode release).
# Its model is the scripted model of tests/scripted-model, which answers
# from templates, so no real model is tested; it stands behind the proxy of
# tests/model-proxy.cjs, which forwards every request and sets by the marks of
# a prompt only when, and whether, its first request reaches the model. The
# front of tests/opencode-front.cjs adds
# the password and, in a front of its own per case, stages what a proxy or an
# older server does on the way. Needs the sandbox image of this checkout
# (`npm run build:check`, HERMES_SANDBOX_IMAGE of tests/stack.sh).
# Usage: tests/opencode-delegation.sh [<sandbox image>]

set -uo pipefail
cd "$(dirname "$0")/.."
source tests/stack.sh

IMAGE="${1:-${HERMES_SANDBOX_IMAGE}}"
NETWORK="hermes-opencode-test-$$"
# the scripted model of tests/scripted-model, and the proxy of
# tests/model-proxy.cjs before it, which sets when a request reaches the model
SCRIPTED="hermes-opencode-scripted-$$"
MODEL="hermes-opencode-model-$$"
SERVER="hermes-opencode-server-$$"
# OpenCode 2 always asks for a password; the sandbox reaches SERVER through
# FRONT, which adds it (tests/opencode-front.cjs)
FRONT="hermes-opencode-front-$$"
PRODUCTION="hermes-opencode-production-$$"
LOCKED="hermes-opencode-locked-$$"
SANDBOX="hermes-opencode-sandbox-$$"
SILENT="hermes-opencode-silent-$$"
# the front of one case before SERVER, with the settings of the case
CASE_FRONT="hermes-opencode-case-front-$$"
CLIENT="hermes-opencode-client-$$"
# the second client of a session, tests/opencode-client.cjs
SECOND="hermes-opencode-second-$$"
PASSWORD="opencode-test-password"
LABEL="claude.machine-run=${PACTA_LOCK_HOLDER_MACHINE:-}"
PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

cleanup() {
    docker rm -f "${SCRIPTED}" "${MODEL}" "${SERVER}" "${FRONT}" "${PRODUCTION}" "${LOCKED}" "${SANDBOX}" \
        "${SILENT}" "${SILENT}-client" "${CASE_FRONT}" "${CLIENT}" "${SECOND}" >/dev/null 2>&1
    docker network rm "${NETWORK}" >/dev/null 2>&1
}
trap cleanup EXIT

# OpenCode's model: delegation-model of the scripted model through the proxy,
# as an OpenAI-compatible provider
OPENCODE_CONFIG=$(printf '{"$schema":"https://opencode.ai/config.json","model":"scripted/delegation-model","small_model":"scripted/delegation-model","provider":{"scripted":{"npm":"@ai-sdk/openai-compatible","name":"scripted","options":{"baseURL":"http://%s:4000/v1","apiKey":"scripted"},"models":{"delegation-model":{"name":"delegation-model","limit":{"context":32768,"output":4096}}}}}}' "${MODEL}")

# serve: <name> <env…> — an OpenCode server on the test network
serve() {
    local name="$1"
    shift
    docker run -d --label "${LABEL}" --name "${name}" --network "${NETWORK}" --entrypoint opencode \
        -e "OPENCODE_CONFIG_CONTENT=${OPENCODE_CONFIG}" "$@" \
        "${IMAGE}" serve --hostname 0.0.0.0 --port 4096 >/dev/null || return 1
    reachable "${name}"
}

# reachable: <name> — port 4096 of the container answers within 180s
reachable() {
    for _ in $(seq 1 90); do
        docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -m 10 -o /dev/null "http://$1:4096/" && return 0
        sleep 2
    done
    return 1
}

# stalls <host>: the host takes a connection on port 4096 and sends no answer
# within 1s (curl exit 28); a refused connection (exit 7) is asked again, for
# at most 60s
stalls() {
    local code
    for _ in $(seq 1 30); do
        docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -m 1 -o /dev/null "http://$1:4096/"
        code=$?
        [[ ${code} -eq 28 ]] && return 0
        sleep 1
    done
    return 1
}

# delegate: <server> <opencode-delegate arguments…> — one task from a sandbox,
# with the settings of DELEGATE_ENV; the outer limit keeps a hanging server
# from blocking the suite, and the cleanup removes a client it cut off
DELEGATE_ENV=()
delegate() {
    local server="$1"
    shift
    docker rm -f "${CLIENT}" >/dev/null 2>&1
    timeout 600 docker run --rm --label "${LABEL}" --name "${CLIENT}" --network "${NETWORK}" \
        -e "HERMES_OPENCODE_URL=http://${server}:4096" "${DELEGATE_ENV[@]}" \
        --entrypoint opencode-delegate "${IMAGE}" "$@" 2>&1
}

echo "==> OpenCode delegation contract: ${IMAGE}"

VERSION=$(docker run --rm --label "${LABEL}" --network none --entrypoint opencode "${IMAGE}" --version 2>&1)
VERSION_STATUS=$?
# OpenCode 1 prints the bare version, OpenCode 2 `opencode v2.5.1`
if [[ ${VERSION_STATUS} -eq 0 && "${VERSION}" =~ ^(opencode\ )?v?[0-9]+\.[0-9]+ ]] \
    && docker run --rm --label "${LABEL}" --network none --entrypoint sh "${IMAGE}" -c 'test -x /usr/local/bin/opencode-delegate && grep -q "^name: opencode-delegation$" /opt/hermes/skills/opencode-delegation/SKILL.md' >/dev/null 2>&1; then
    _pass "sandbox_has_opencode_client"
    echo "        OpenCode in the sandbox: ${VERSION}"
else
    _fail "sandbox_has_opencode_client" "exit ${VERSION_STATUS}: ${VERSION}"
fi

docker network create --label "${LABEL}" "${NETWORK}" >/dev/null

# the real entrypoint: the URL must reach the SSH sessions of the agent, and
# the skill must land where hermes looks for it
docker run -d --label "${LABEL}" --name "${SANDBOX}" --network "${NETWORK}" \
    -e "HERMES_SANDBOX_SSH_PUBLIC_KEY=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHermesOpenCodeContractTestKeyOnly0000000 test" \
    -e "HERMES_OPENCODE_URL=http://opencode-test:4096" -e "HERMES_OPENCODE_TIMEOUT=600" "${IMAGE}" >/dev/null
_session_env_complete() {
    grep -qx "HERMES_OPENCODE_URL=http://opencode-test:4096" <<<"${SESSION_ENV}" \
        && grep -qx "HERMES_OPENCODE_TIMEOUT=600" <<<"${SESSION_ENV}" && [[ "${SESSION_ENV}" == *SKILL_INSTALLED* ]]
}
# the entrypoint copies the skills before it writes the URL, so the wait ends
# on the complete state, which sshd starts after (regression: the wait ended on
# the skill alone and read /etc/environment before the URL stood there)
SESSION_ENV=""
for _ in $(seq 1 30); do
    SESSION_ENV=$(docker exec "${SANDBOX}" sh -c 'cat /etc/environment; test -f "${RUN_HOME:-/home/somebody}"/.hermes/skills/opencode-delegation/SKILL.md && echo SKILL_INSTALLED' 2>/dev/null)
    _session_env_complete && break
    sleep 1
done
if _session_env_complete; then
    _pass "url_and_skill_reach_the_agent"
else
    _fail "url_and_skill_reach_the_agent" "${SESSION_ENV}; sandbox log: $(docker logs --tail 15 "${SANDBOX}" 2>&1)"
fi

# the scripted model of tests/scripted-model, whose directory docker cp copies
# into its container before it starts, and the proxy before it
MODEL_UP=false
if docker create --label "${LABEL}" --name "${SCRIPTED}" --network "${NETWORK}" --user 65534:65534 --entrypoint node \
        "${IMAGE}" /tmp/scripted-model/scripted-model.cjs >/dev/null \
    && docker cp tests/scripted-model "${SCRIPTED}:/tmp/" >/dev/null \
    && docker start "${SCRIPTED}" >/dev/null \
    && docker run -d --label "${LABEL}" --name "${MODEL}" --network "${NETWORK}" --entrypoint node \
        -e "MODEL_PROXY_UPSTREAM=http://${SCRIPTED}:8000" "${IMAGE}" -e "$(cat tests/model-proxy.cjs)" >/dev/null; then
    for _ in $(seq 1 90); do
        # through the proxy, so the check covers both
        if docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -sf -m 10 -o /dev/null "http://${MODEL}:4000/v1/models"; then
            MODEL_UP=true
            break
        fi
        sleep 2
    done
fi
[[ "${MODEL_UP}" == true ]] || echo "        the model did not start: $(docker logs --tail 15 "${SCRIPTED}" 2>&1)"

SERVER_UP=false
if [[ "${MODEL_UP}" == true ]] && serve "${SERVER}" -e "OPENCODE_PASSWORD=${PASSWORD}" \
    && docker run -d --label "${LABEL}" --name "${FRONT}" --network "${NETWORK}" --entrypoint node \
        -e "OPENCODE_FRONT_UPSTREAM=http://${SERVER}:4096" -e "OPENCODE_FRONT_PASSWORD=${PASSWORD}" \
        "${IMAGE}" -e "$(cat tests/opencode-front.cjs)" >/dev/null \
    && reachable "${FRONT}"; then
    SERVER_UP=true
    # --dir names the directory of the new session on the server. The scripted
    # model answers both prompts with «pong»
    ANSWER=$(delegate "${FRONT}" --dir /tmp "Reply with exactly: pong")
    ANSWER_STATUS=$?
    SESSION=$(echo "${ANSWER}" | sed -n 's/^OpenCode session: //p')
    FOLLOW_UP=""
    FOLLOW_UP_STATUS=1
    if [[ -n "${SESSION}" ]]; then
        FOLLOW_UP=$(delegate "${FRONT}" --session "${SESSION}" "Reply again with exactly: pong")
        FOLLOW_UP_STATUS=$?
    fi
    # the logs are read whole before they are searched: under pipefail, a grep
    # that stops at its first hit fails the docker logs that still writes
    MODEL_LOG=$(docker logs "${MODEL}" 2>&1)
    SCRIPTED_LOG=$(docker logs "${SCRIPTED}" 2>&1)
    if [[ ${ANSWER_STATUS} -eq 0 && ${FOLLOW_UP_STATUS} -eq 0 ]] \
        && [[ "$(echo "${ANSWER}" | head -n 1)" == "pong" && -n "${SESSION}" && "$(echo "${FOLLOW_UP}" | head -n 1)" == "pong" \
        && "${MODEL_LOG}" == *"ANSWER 200 /v1/chat/completions"* ]] \
        && grep -q -E '^ANSWER 200 POST /v1/chat/completions text "pong"$' <<< "${SCRIPTED_LOG}"; then
        _pass "task_delegated_and_answered"
    else
        _fail "task_delegated_and_answered" "answer (exit ${ANSWER_STATUS}): ${ANSWER}; follow-up (exit ${FOLLOW_UP_STATUS}): ${FOLLOW_UP}; model proxy log: ${MODEL_LOG: -400}; server log: $(docker logs --tail 10 "${SERVER}" 2>&1)"
    fi
    # what the command builds on, on the real server with the scripted model
    # (tests/opencode-id-order.cjs): the prompt keeps the id of its client, the
    # message list keeps the order of storage, and a run with tool steps or a
    # subagent stays between its prompt and its idle message
    ORDER=$(timeout 1800 docker run --rm --label "${LABEL}" --name "${CLIENT}" --network "${NETWORK}" \
        -e "OPENCODE_URL=http://${FRONT}:4096" -e "OPENCODE_MODEL_URL=http://${MODEL}:4000" \
        --entrypoint node "${IMAGE}" -e "$(cat tests/opencode-id-order.cjs)" 2>&1)
    ORDER_STATUS=$?
    if [[ ${ORDER_STATUS} -eq 0 ]]; then
        _pass "server_keeps_the_prompt_id_and_the_storage_order"
    else
        _fail "server_keeps_the_prompt_id_and_the_storage_order" "exit ${ORDER_STATUS}: ${ORDER}"
    fi
else
    _fail "task_delegated_and_answered" "the model, the OpenCode server or its front did not start: server log: $(docker logs --tail 15 "${SERVER}" 2>&1); front log: $(docker logs --tail 15 "${FRONT}" 2>&1)"
    _fail "server_keeps_the_prompt_id_and_the_storage_order" "the model, the OpenCode server or its front did not start"
fi

# the central server as production pulls it, mwaeckerlin/opencode:sandbox
# without a pin: its front process serves OpenCode on port 4096, open to whoever
# reaches it, and the scripted model is its model. As long as that image carries
# OpenCode 1, this case runs the OpenCode 1 path of opencode-delegate
PRODUCTION_IMAGE="mwaeckerlin/opencode:sandbox"
if [[ "${MODEL_UP}" == true ]] && docker pull --quiet "${PRODUCTION_IMAGE}" >/dev/null \
    && PRODUCTION_VERSION=$(docker run --rm --label "${LABEL}" --network none --entrypoint opencode "${PRODUCTION_IMAGE}" --version 2>&1) \
    && docker run -d --label "${LABEL}" --name "${PRODUCTION}" --network "${NETWORK}" \
        -e "OPENCODE_CONFIG_CONTENT=${OPENCODE_CONFIG}" "${PRODUCTION_IMAGE}" >/dev/null \
    && reachable "${PRODUCTION}"; then
    echo "        OpenCode of ${PRODUCTION_IMAGE}: ${PRODUCTION_VERSION}"
    if [[ ! "${PRODUCTION_VERSION}" =~ ^(opencode\ )?v?1\. ]]; then
        echo "        NOTE  ${PRODUCTION_IMAGE} carries no OpenCode 1 any more, so no case runs the OpenCode 1 path of opencode-delegate"
    fi
    PRODUCTION_ANSWER=$(delegate "${PRODUCTION}" "Reply with exactly: pong")
    PRODUCTION_STATUS=$?
    PRODUCTION_SESSION=$(echo "${PRODUCTION_ANSWER}" | sed -n 's/^OpenCode session: //p')
    if [[ ${PRODUCTION_STATUS} -eq 0 && "$(echo "${PRODUCTION_ANSWER}" | head -n 1)" == "pong" && -n "${PRODUCTION_SESSION}" ]]; then
        _pass "production_server_answers_the_delegation"
    else
        _fail "production_server_answers_the_delegation" "OpenCode ${PRODUCTION_VERSION}: answer (exit ${PRODUCTION_STATUS}): ${PRODUCTION_ANSWER}; server log: $(docker logs --tail 15 "${PRODUCTION}" 2>&1)"
    fi
else
    _fail "production_server_answers_the_delegation" "the model did not start, or ${PRODUCTION_IMAGE} could not be pulled or did not start: $(docker logs --tail 15 "${PRODUCTION}" 2>&1)"
fi

# OPENCODE_PASSWORD, the name OpenCode 2 reads
if serve "${LOCKED}" -e "OPENCODE_PASSWORD=${PASSWORD}"; then
    REFUSED=$(delegate "${LOCKED}" "Reply with exactly: pong")
    REFUSED_STATUS=$?
    # the session list of OpenCode 2, which the password guards
    OPEN_STATUS=$(docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -m 10 -o /dev/null -w '%{http_code}' -u "opencode:${PASSWORD}" "http://${LOCKED}:4096/api/session")
    OPEN_EXIT=$?
    if [[ ${REFUSED_STATUS} -eq 5 && "${REFUSED}" == *"HTTP 401"* && "${REFUSED}" == *"must name a proxy that adds it"* \
        && "${REFUSED}" != *SyntaxError* && ${OPEN_EXIT} -eq 0 && "${OPEN_STATUS}" == "200" ]]; then
        _pass "password_server_refuses_sandbox"
    else
        _fail "password_server_refuses_sandbox" "sandbox without password: exit ${REFUSED_STATUS}, ${REFUSED}; client with password: HTTP ${OPEN_STATUS}, curl ended with ${OPEN_EXIT}"
    fi
else
    _fail "password_server_refuses_sandbox" "OpenCode server with password did not start: $(docker logs --tail 15 "${LOCKED}" 2>&1)"
fi

# an address nobody answers on: the command ends at once with its message
UNREACHABLE=$(delegate "nobody-here-$$" "Reply with exactly: pong")
UNREACHABLE_STATUS=$?
if [[ ${UNREACHABLE_STATUS} -eq 4 && "${UNREACHABLE}" == *"is not reachable"* && "${UNREACHABLE}" != *SyntaxError* ]]; then
    _pass "unreachable_server_reported"
else
    _fail "unreachable_server_reported" "exit ${UNREACHABLE_STATUS}: ${UNREACHABLE}"
fi

# a server that takes the connection and never answers: the wait ends after
# HERMES_OPENCODE_TIMEOUT with a message that says so, and not before it, as a
# refused connection would end it
if ! docker run -d --label "${LABEL}" --name "${SILENT}" --network "${NETWORK}" --entrypoint node "${IMAGE}" \
    -e "require('http').createServer(() => {}).listen(4096)" >/dev/null; then
    _fail "stalled_server_ends_the_wait" "the server that never answers was not created"
elif ! stalls "${SILENT}"; then
    _fail "stalled_server_ends_the_wait" "the server took no connection within 60s: $(docker logs --tail 15 "${SILENT}" 2>&1)"
    docker rm -f "${SILENT}" >/dev/null 2>&1
else
    # the outer limit keeps a command without its own limit from blocking the
    # suite; the cleanup removes a client it cut off. The wait is timed inside
    # the container: the machine queue can pause this script, never the
    # container, so a clock here would count the pause
    STALLED=$(timeout 60 docker run --rm --label "${LABEL}" --name "${SILENT}-client" --network "${NETWORK}" -e "HERMES_OPENCODE_URL=http://${SILENT}:4096" \
        -e HERMES_OPENCODE_TIMEOUT=3 --entrypoint sh "${IMAGE}" \
        -c 'start=$(date +%s); opencode-delegate "Reply with exactly: pong"; status=$?; echo "waited $(( $(date +%s) - start ))s"; exit ${status}' 2>&1)
    STALLED_STATUS=$?
    STALLED_SECONDS=$(sed -n 's/^waited \([0-9][0-9]*\)s$/\1/p' <<< "${STALLED}")
    docker rm -f "${SILENT}" >/dev/null 2>&1
    if [[ ${STALLED_STATUS} -eq 4 && "${STALLED}" == *"did not answer within 3s"* && -n "${STALLED_SECONDS}" \
        && ${STALLED_SECONDS} -ge 3 && ${STALLED_SECONDS} -lt 30 ]]; then
        _pass "stalled_server_ends_the_wait"
    else
        _fail "stalled_server_ends_the_wait" "exit ${STALLED_STATUS} after ${STALLED_SECONDS}s: ${STALLED}"
    fi
fi

# a setting that is no whole number of seconds, or one with more digits than
# the arithmetic of bash holds: the command names it and ends with exit code 3
# before it calls the server
for malformed in "malformed_timeout_named|600s" "overlong_timeout_named|99999999999999999999"; do
    DELEGATE_ENV=(-e "HERMES_OPENCODE_TIMEOUT=${malformed#*|}")
    MALFORMED=$(delegate "nobody-here-$$" "Reply with exactly: pong")
    MALFORMED_STATUS=$?
    DELEGATE_ENV=()
    if [[ ${MALFORMED_STATUS} -eq 3 && "${MALFORMED}" == *"HERMES_OPENCODE_TIMEOUT is '${malformed#*|}'"* ]]; then
        _pass "${malformed%|*}"
    else
        _fail "${malformed%|*}" "exit ${MALFORMED_STATUS}: ${MALFORMED}"
    fi
done

# The cases below run against the real server SERVER and its scripted model,
# each through a front of its own (CASE_FRONT), so the log of the front holds
# the requests of that case alone. The answer of each run comes from the
# model; the marks of a prompt, such as [hold], set when its first request
# reaches the model (tests/model-proxy.cjs). The scripted model answers «Reply
# with exactly: pong» with «pong».

# case_front <settings…>: CASE_FRONT before SERVER, with the settings of
# tests/opencode-front.cjs
case_front() {
    docker rm -f "${CASE_FRONT}" >/dev/null 2>&1
    docker run -d --label "${LABEL}" --name "${CASE_FRONT}" --network "${NETWORK}" --entrypoint node \
        -e "OPENCODE_FRONT_UPSTREAM=http://${SERVER}:4096" -e "OPENCODE_FRONT_PASSWORD=${PASSWORD}" "$@" \
        "${IMAGE}" -e "$(cat tests/opencode-front.cjs)" >/dev/null && reachable "${CASE_FRONT}"
}

# client <command> [<session>] [<text>]: one command of tests/opencode-client.cjs
# through CASE_FRONT, the second client of the session beside opencode-delegate
client() {
    docker rm -f "${SECOND}" >/dev/null 2>&1
    timeout 900 docker run --rm --label "${LABEL}" --name "${SECOND}" --network "${NETWORK}" -e "OPENCODE_URL=http://${CASE_FRONT}:4096" \
        --entrypoint node "${IMAGE}" -e "$(cat tests/opencode-client.cjs)" "$@"
}

# release_model: the proxy forwards the requests it holds; asked every second
# until it held one, for at most 120s
release_model() {
    local released
    for _ in $(seq 1 120); do
        released=$(docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -m 10 -X POST "http://${MODEL}:4000/release")
        [[ "${released}" =~ \"released\":[1-9] ]] && return 0
        sleep 1
    done
    STAGE_FAILURE="the model proxy held no request to release within 120s"
    return 1
}

# front_saw <count> <pattern>: the log of CASE_FRONT holds at least <count>
# lines that match the extended pattern, asked every second for at most 120s
front_saw() {
    local log
    for _ in $(seq 1 120); do
        log=$(docker logs "${CASE_FRONT}" 2>&1)
        [[ $(grep -c -E "$2" <<< "${log}") -ge $1 ]] && return 0
        sleep 1
    done
    STAGE_FAILURE="the front logged fewer than $1 lines matching «$2» within 120s"
    return 1
}

# stage_failed <name>: a case whose situation could not be built ends at once
# with the step that failed, and the command it started is removed, so the case
# never waits for the timeout of opencode-delegate
stage_failed() {
    docker rm -f "${CLIENT}" >/dev/null 2>&1
    _fail "$1" "the case could not build its situation: ${STAGE_FAILURE:-the test client or the start of the command failed}; front log: $(docker logs --tail 15 "${CASE_FRONT}" 2>&1); model proxy log: $(docker logs --tail 30 "${MODEL}" 2>&1)"
}

# start_delegation <seconds> <opencode-delegate arguments…>: the command from a
# sandbox through CASE_FRONT, in the background, with
# HERMES_OPENCODE_TIMEOUT=<seconds>, timed inside its container: the machine
# queue can pause this script, never the container
start_delegation() {
    local seconds="$1"
    shift
    docker rm -f "${CLIENT}" >/dev/null 2>&1
    docker run -d --label "${LABEL}" --name "${CLIENT}" --network "${NETWORK}" \
        -e "HERMES_OPENCODE_URL=http://${CASE_FRONT}:4096" -e "HERMES_OPENCODE_TIMEOUT=${seconds}" --entrypoint sh "${IMAGE}" \
        -c 'start=$(date +%s); opencode-delegate "$@"; status=$?; echo "waited $(( $(date +%s) - start ))s"; echo "ended $(date +%s)"; exit ${status}' sh "$@" >/dev/null
}

# finish_delegation: waits for the command, at most 900s, and leaves its
# output, exit code, seconds, end and session in CASE_ANSWER, CASE_STATUS,
# CASE_SECONDS, CASE_ENDED and CASE_SESSION, the answer it printed in
# CASE_TEXT, and the log of CASE_FRONT in CASE_LOG, read whole, as the logs above
finish_delegation() {
    CASE_STATUS=$(timeout 900 docker wait "${CLIENT}") || CASE_STATUS=124
    CASE_ANSWER=$(docker logs "${CLIENT}" 2>&1)
    docker rm -f "${CLIENT}" >/dev/null 2>&1
    CASE_SECONDS=$(sed -n 's/^waited \([0-9][0-9]*\)s$/\1/p' <<< "${CASE_ANSWER}")
    CASE_ENDED=$(sed -n 's/^ended \([0-9][0-9]*\)$/\1/p' <<< "${CASE_ANSWER}")
    CASE_SESSION=$(sed -n 's/^OpenCode session: //p' <<< "${CASE_ANSWER}")
    # the answer stands before the blank line and the line of the session
    CASE_TEXT=$(sed '/^OpenCode session: /,$d' <<< "${CASE_ANSWER}")
    CASE_LOG=$(docker logs "${CASE_FRONT}" 2>&1)
}

# answered: the command printed «pong» first and the line of its session
answered() {
    [[ "${CASE_STATUS}" == 0 && "$(head -n 1 <<< "${CASE_ANSWER}")" == "pong" && -n "${CASE_SESSION}" ]]
}

# real_case <name>: CASE_FRONT with the settings after the name has started,
# or the case fails with the reason
real_case() {
    local name="$1"
    shift
    STAGE_FAILURE=""
    if [[ "${SERVER_UP}" != true ]]; then
        _fail "${name}" "the model, the OpenCode server or its front did not start"
        return 1
    fi
    if ! case_front "$@"; then
        _fail "${name}" "the front of the case did not start: $(docker logs --tail 15 "${CASE_FRONT}" 2>&1)"
        return 1
    fi
    # a request an earlier case left held at the proxy must not be the one the
    # release of this case forwards
    if ! docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -sf -m 10 -o /dev/null -X POST "http://${MODEL}:4000/reset"; then
        _fail "${name}" "the model proxy did not reset: $(docker logs --tail 8 "${MODEL}" 2>&1)"
        return 1
    fi
}

# outcome <name> <condition result>: pass, or fail with what the case saw
outcome() {
    if [[ "$2" == 0 ]]; then
        _pass "$1"
    else
        # a run that ended well with another text than «pong» is a property of the
        # model, which the message names apart from a failure of the command
        local model=""
        [[ "${CASE_STATUS}" == 0 && -n "${CASE_SESSION}" && "$(head -n 1 <<< "${CASE_ANSWER}")" != "pong" ]] \
            && model="the model answered «$(head -n 1 <<< "${CASE_ANSWER}")» in place of «pong»; "
        _fail "$1" "${model}exit ${CASE_STATUS} after ${CASE_SECONDS}s: ${CASE_ANSWER}; front log: ${CASE_LOG: -600}; model proxy log: $(docker logs --tail 8 "${MODEL}" 2>&1)"
    fi
}

# a continued session still runs an earlier prompt of another client, whose
# request to the model waits until the command has asked twice for its own
# prompt, which waits in the inbox meanwhile; the earlier run ends with
# «earlier answer»: the command answers with the answer to its own prompt, with
# the wait route and, polling the message list, without it, when the front
# answers the wait route with 404
for variant in "continued_busy_session_answers_its_own_prompt|false" "continued_busy_session_without_the_wait_route|true"; do
    name="${variant%|*}"
    real_case "${name}" -e "OPENCODE_FRONT_NO_WAIT=${variant#*|}" || continue
    if ! { SESSION=$(client session) && client prompt "${SESSION}" "[hold] Reply with exactly: earlier answer" >/dev/null \
        && start_delegation 600 --session "${SESSION}" "Reply with exactly: pong" \
        && front_saw 2 "REQUEST GET /api/session/${SESSION}/message/msg_hermes" && release_model; }; then
        stage_failed "${name}"
        continue
    fi
    finish_delegation
    answered && [[ "${CASE_TEXT}" != *"earlier answer"* ]] \
        && { [[ "${variant#*|}" == false && "${CASE_LOG}" != *"NO WAIT ROUTE"* ]] \
            || [[ "${variant#*|}" == true && "${CASE_LOG}" == *"NO WAIT ROUTE"* ]]; }
    outcome "${name}" $?
done

# the command answers within one wait of the end of the run: its end follows
# the idle message of the run by at most 8s. The bound is built from the code of
# opencode-delegate and not from a clock: one wait lasts at most 5s (curl -m 5,
# files/opencode-delegate:260), the pause after a wait at most 1s (:273), and
# the 2s left cover reading the answer with node; a second wait after the idle
# message would add 5s and cross the bound. The case prints the distance it
# measured
if real_case answer_follows_the_end_of_the_run_within_one_wait; then
    start_delegation 600 "Reply with exactly: pong"
    finish_delegation
    IDLE_AT=$(client ended "${CASE_SESSION}")
    answered && [[ -n "${CASE_ENDED}" && "${IDLE_AT}" =~ ^[0-9]+$ && $(( CASE_ENDED - IDLE_AT )) -le 8 ]]
    outcome answer_follows_the_end_of_the_run_within_one_wait $?
    # the distance this run measured, beside the bound of 8s
    if [[ -n "${CASE_ENDED}" && "${IDLE_AT}" =~ ^[0-9]+$ ]]; then
        echo "        the command ended $(( CASE_ENDED - IDLE_AT ))s after the idle message of the run"
    else
        echo "        no distance measured: the command ended at «${CASE_ENDED}», the idle message at «${IDLE_AT}»"
    fi
fi

# another client prompts the session right before this command does, and the
# request of that run waits for the model until the command's prompt waits in
# the inbox; that run ends with «foreign answer»: the command prints the
# answer to its own prompt
if real_case foreign_prompt_before_ours_gets_its_own_answer; then
    if SESSION=$(client session) && client prompt "${SESSION}" "[hold] Reply with exactly: foreign answer" >/dev/null \
        && start_delegation 600 --session "${SESSION}" "Reply with exactly: pong" \
        && front_saw 1 "REQUEST GET /api/session/${SESSION}/message/msg_hermes" && release_model; then
        finish_delegation
        answered && [[ "${CASE_TEXT}" != *"foreign answer"* ]]
        outcome foreign_prompt_before_ours_gets_its_own_answer $?
    else
        stage_failed foreign_prompt_before_ours_gets_its_own_answer
    fi
fi

# another client prompts the session while the request of this command's run
# waits for the model; the server stores that prompt right after the answer,
# with no idle message between. Its run ends with «foreign answer», or, in the
# second case, its request to the model waits until the command has ended: the
# command prints the answer to its own prompt and does not wait for the later
# run, which would hold it up to its timeout of 300s
for variant in "prompt_after_ours_does_not_answer_for_it|" "answer_does_not_wait_for_a_later_prompt|[hold] "; do
    name="${variant%|*}"
    real_case "${name}" || continue
    if ! { SESSION=$(client session) && start_delegation 300 --session "${SESSION}" "[hold] Reply with exactly: pong" \
        && client after-ours "${SESSION}" "${variant#*|}Reply with exactly: foreign answer" >/dev/null && release_model; }; then
        stage_failed "${name}"
        continue
    fi
    finish_delegation
    # the held request of the later run goes on to the model
    [[ -z "${variant#*|}" ]] || release_model
    answered && [[ "${CASE_TEXT}" != *"foreign answer"* ]]
    outcome "${name}" $?
done

# the request of the run waits for the model while a child session of the
# session answers; the server hands the child's result to the run as a
# synthetic message after the run's first answer, and the run goes on to a
# second answer: the synthetic message belongs to the run, and the command
# prints the answer of the model after it. The prompt asks for «pong» first and
# «done» for every later message, so the two answers differ: a command that
# ended the run at the synthetic message would print the first one
if real_case background_result_inside_the_run_is_part_of_it; then
    if ! { SESSION=$(client session) && start_delegation 600 --session "${SESSION}" \
        "[hold] Reply with exactly: pong. Reply to every later message with exactly: done" \
        && client child "${SESSION}" "Reply with exactly: child answer" >/dev/null && release_model; }; then
        stage_failed background_result_inside_the_run_is_part_of_it
    else
        finish_delegation
        MESSAGES=$(client messages "${SESSION}")
        AROUND=$(client around "${SESSION}")
        BEFORE=$(sed -n 1p <<< "${AROUND}")
        AFTER=$(sed -n 2p <<< "${AROUND}")
        PRINTED=$(tr -s '[:space:]' ' ' <<< "${CASE_TEXT}" | sed 's/^ //; s/ $//')
        if [[ "${CASE_STATUS}" == 0 && -n "${CASE_SESSION}" && "${MESSAGES}" == *"assistant synthetic:subagent assistant"* \
            && -n "${AFTER}" && "${PRINTED}" == "${AFTER}" && "${AFTER}" != "${BEFORE}" ]]; then
            _pass background_result_inside_the_run_is_part_of_it
        elif [[ "${CASE_STATUS}" == 0 && -n "${AFTER}" && "${AFTER}" == "${BEFORE}" ]]; then
            _fail background_result_inside_the_run_is_part_of_it "the model answered «${BEFORE}» before and after the result of the subagent, so the case cannot tell which answer the command printed; printed «${PRINTED}»; the session stored: ${MESSAGES}"
        else
            outcome background_result_inside_the_run_is_part_of_it 1
        fi
        echo "        the session stored: ${MESSAGES}; answer before the result of the subagent «${BEFORE}», after it «${AFTER}»"
    fi
fi

# the first request of the run to the model fails with HTTP 500, which the
# server retries without storing the failure, and the model answers the
# retried request: the command prints «pong» with exit code 0
if real_case failed_model_request_that_the_server_retried_answers; then
    start_delegation 600 "[fail-once 500] Reply with exactly: pong"
    finish_delegation
    MODEL_LOG=$(docker logs "${MODEL}" 2>&1)
    answered && [[ "${MODEL_LOG}" == *"ANSWER 500 (fail-once)"* ]]
    outcome failed_model_request_that_the_server_retried_answers $?
fi

# the first request of the run to the model fails with HTTP 400, which the
# server stores as the error of the run: the command ends with exit code 6 and
# names what OpenCode reported
if real_case failed_run_is_reported; then
    start_delegation 600 "[fail-once 400] Reply with exactly: pong"
    finish_delegation
    # the text of the proxy's failure, which no number elsewhere in the output can match
    [[ "${CASE_STATUS}" == 6 && "${CASE_ANSWER}" == *"opencode-delegate: OpenCode reported: "* \
        && "${CASE_ANSWER}" == *"the model proxy fails the first request of this prompt"* ]]
    outcome failed_run_is_reported $?
fi

# the front asks the server for pages of one message, as a server does that
# caps the size of a page: the command follows the cursor back to its prompt
if real_case answer_is_found_across_pages -e OPENCODE_FRONT_PAGE_LIMIT=1; then
    start_delegation 600 "Reply with exactly: pong"
    finish_delegation
    answered && [[ "${CASE_LOG}" == *"cursor="* ]]
    outcome answer_is_found_across_pages $?
fi

# the front forwards GET /api/info only after 12s: the command waits for the
# answer within its timeout and takes the API of OpenCode 2
if real_case late_version_answer_is_waited_for -e OPENCODE_FRONT_INFO_DELAY_MS=12000; then
    start_delegation 600 "Reply with exactly: pong"
    finish_delegation
    answered
    outcome late_version_answer_is_waited_for $?
fi

# the front answers GET /api/info with 502, as a proxy does while its server
# is away: the command ends with exit code 5 naming the status, and sends the
# task to no route of either generation
if real_case failed_version_answer_is_named -e OPENCODE_FRONT_INFO_STATUS=502; then
    start_delegation 60 "Reply with exactly: pong"
    finish_delegation
    [[ "${CASE_STATUS}" == 5 && "${CASE_ANSWER}" == *"OpenCode answered HTTP 502 on GET /api/info"* \
        && "${CASE_LOG}" == *"REQUEST GET /api/info"* ]] && ! grep -q -E "REQUEST [A-Z]+ (/api)?/session" <<< "${CASE_LOG}"
    outcome failed_version_answer_is_named $?
fi

# the front answers GET /api/info as OpenCode 1 does, which has no such route:
# with 404, or with 200 and the HTML page of its web app. The command takes the
# API of OpenCode 1 and creates its session with POST /session, never with the
# route of OpenCode 2; the server behind the front is OpenCode 2, so the case
# measures the choice of the routes and not the answer
for variant in "missing_version_route_takes_opencode_1|OPENCODE_FRONT_INFO_STATUS=404" "html_version_answer_takes_opencode_1|OPENCODE_FRONT_INFO_HTML=true"; do
    name="${variant%|*}"
    real_case "${name}" -e "${variant#*|}" || continue
    start_delegation 60 "Reply with exactly: pong"
    finish_delegation
    grep -q -E "^REQUEST GET /api/info$" <<< "${CASE_LOG}" && grep -q -E "^REQUEST POST /session$" <<< "${CASE_LOG}" \
        && ! grep -q -E "^REQUEST [A-Z]+ /api/session" <<< "${CASE_LOG}"
    outcome "${name}" $?
done

# the request of the run reaches the model only after 600s, so the run does not
# end within the test; the front answers each wait at once for 3s after the
# prompt and holds every later wait for 60s: with HERMES_OPENCODE_TIMEOUT=6 the
# held wait starts 2 to 3s before the deadline, and the command still ends at
# the deadline instead of waiting the full 5s of a wait. 6s and the start of
# the command's own node processes come to 8s at most; the message names the
# session, whose run goes on on the server
if real_case whole_command_ends_at_its_timeout -e OPENCODE_FRONT_HOLD_WAIT_AFTER_MS=3000; then
    start_delegation 6 "[slow 600] Reply with exactly: pong"
    finish_delegation
    [[ "${CASE_STATUS}" == 4 && "${CASE_ANSWER}" == *"did not answer within 6s"* && -n "${CASE_SESSION}" \
        && -n "${CASE_SECONDS}" && ${CASE_SECONDS} -le 8 && "${CASE_LOG}" == *HOLD* ]]
    outcome whole_command_ends_at_its_timeout $?
fi

echo ""
echo "==> OpenCode delegation contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
