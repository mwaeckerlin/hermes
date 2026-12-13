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
#   - the real server keeps the id a client gives its prompt and lists the
#     messages in the order it stored them, which the command builds on
#   - the command answers with the answer to its own prompt: in a continued
#     session that still runs an earlier prompt, when another client prompts
#     right before or right after it, when the run gets the result of a child
#     session as a synthetic message and goes on, when a step of the run fails
#     and a later step answers, when the run ends in the
#     millisecond of the prompt, and when the run fills more
#     than one page of the message list; it does not wait for the run of a
#     later prompt; a server that names its version late still gets the API
#     of OpenCode 2
#
# The OpenCode server runs from the sandbox image (the same OpenCode release);
# its model is the recording OpenAI-compatible endpoint of tests/openai-stub.cjs,
# which answers "pong". Needs the sandbox image of this checkout
# (`npm run build:check`, HERMES_SANDBOX_IMAGE of tests/stack.sh).
# Usage: tests/opencode-delegation.sh [<sandbox image>]

set -uo pipefail
cd "$(dirname "$0")/.."
source tests/stack.sh

IMAGE="${1:-${HERMES_SANDBOX_IMAGE}}"
NETWORK="hermes-opencode-test-$$"
STUB="hermes-opencode-stub-$$"
SERVER="hermes-opencode-server-$$"
# OpenCode 2 always asks for a password; the sandbox reaches SERVER through
# FRONT, which adds it (tests/opencode-front.cjs)
FRONT="hermes-opencode-front-$$"
PRODUCTION="hermes-opencode-production-$$"
LOCKED="hermes-opencode-locked-$$"
SANDBOX="hermes-opencode-sandbox-$$"
SILENT="hermes-opencode-silent-$$"
SLOW="hermes-opencode-slow-$$"
BUSY="hermes-opencode-busy-$$"
CLIENT="hermes-opencode-client-$$"
PASSWORD="opencode-test-password"
LABEL="claude.machine-run=${PACTA_LOCK_HOLDER_MACHINE:-}"
PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

cleanup() {
    docker rm -f "${STUB}" "${SERVER}" "${FRONT}" "${PRODUCTION}" "${LOCKED}" "${SANDBOX}" \
        "${SILENT}" "${SILENT}-client" "${SLOW}" "${SLOW}-client" "${BUSY}" "${CLIENT}" >/dev/null 2>&1
    docker network rm "${NETWORK}" >/dev/null 2>&1
}
trap cleanup EXIT

# OpenCode's model: the recording endpoint as an OpenAI-compatible provider
OPENCODE_CONFIG=$(printf '{"$schema":"https://opencode.ai/config.json","model":"stub/stub-model","small_model":"stub/stub-model","provider":{"stub":{"npm":"@ai-sdk/openai-compatible","name":"stub","options":{"baseURL":"http://%s:4000/v1","apiKey":"stub"},"models":{"stub-model":{"name":"stub-model"}}}}}' "${STUB}")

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
        docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -o /dev/null "http://$1:4096/" && return 0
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

docker run -d --label "${LABEL}" --name "${STUB}" --network "${NETWORK}" --entrypoint node "${IMAGE}" -e "$(cat tests/openai-stub.cjs)" >/dev/null

if serve "${SERVER}" -e "OPENCODE_PASSWORD=${PASSWORD}" \
    && docker run -d --label "${LABEL}" --name "${FRONT}" --network "${NETWORK}" --entrypoint node \
        -e "OPENCODE_FRONT_UPSTREAM=http://${SERVER}:4096" -e "OPENCODE_FRONT_PASSWORD=${PASSWORD}" \
        "${IMAGE}" -e "$(cat tests/opencode-front.cjs)" >/dev/null \
    && reachable "${FRONT}"; then
    # --dir names the directory of the new session on the server
    ANSWER=$(delegate "${FRONT}" --dir /tmp "Reply with exactly: pong")
    ANSWER_STATUS=$?
    SESSION=$(echo "${ANSWER}" | sed -n 's/^OpenCode session: //p')
    FOLLOW_UP=""
    FOLLOW_UP_STATUS=1
    if [[ -n "${SESSION}" ]]; then
        FOLLOW_UP=$(delegate "${FRONT}" --session "${SESSION}" "Reply again with exactly: pong")
        FOLLOW_UP_STATUS=$?
    fi
    # the log is read whole before it is searched: under pipefail, a grep
    # that stops at its first hit fails the docker logs that still writes
    STUB_LOG=$(docker logs "${STUB}" 2>&1)
    STUB_LOG_STATUS=$?
    if [[ ${ANSWER_STATUS} -eq 0 && ${FOLLOW_UP_STATUS} -eq 0 ]] \
        && [[ "$(echo "${ANSWER}" | head -n 1)" == "pong" && -n "${SESSION}" && "${FOLLOW_UP}" == pong* \
        && ${STUB_LOG_STATUS} -eq 0 && "${STUB_LOG}" == *"Reply again with exactly: pong"* ]]; then
        _pass "task_delegated_and_answered"
    else
        _fail "task_delegated_and_answered" "answer (exit ${ANSWER_STATUS}): ${ANSWER}; follow-up (exit ${FOLLOW_UP_STATUS}): ${FOLLOW_UP}; stub log read with exit ${STUB_LOG_STATUS}; server log: $(docker logs --tail 10 "${SERVER}" 2>&1)"
    fi
    # what the command builds on, on the real server (tests/opencode-id-order.cjs):
    # the prompt keeps the id of its client, and the message list keeps the
    # order of storage
    ORDER=$(timeout 300 docker run --rm --label "${LABEL}" --name "${CLIENT}" --network "${NETWORK}" \
        -e "OPENCODE_URL=http://${FRONT}:4096" --entrypoint node "${IMAGE}" -e "$(cat tests/opencode-id-order.cjs)" 2>&1)
    ORDER_STATUS=$?
    if [[ ${ORDER_STATUS} -eq 0 ]]; then
        _pass "server_keeps_the_prompt_id_and_the_storage_order"
    else
        _fail "server_keeps_the_prompt_id_and_the_storage_order" "exit ${ORDER_STATUS}: ${ORDER}"
    fi
else
    _fail "task_delegated_and_answered" "OpenCode server or its front did not start: server log: $(docker logs --tail 15 "${SERVER}" 2>&1); front log: $(docker logs --tail 15 "${FRONT}" 2>&1)"
    _fail "server_keeps_the_prompt_id_and_the_storage_order" "OpenCode server or its front did not start"
fi

# the central server as production pulls it, mwaeckerlin/opencode:sandbox
# without a pin: its front process serves OpenCode on port 4096, open to whoever
# reaches it, and the stub is its model. As long as that image carries OpenCode
# 1, this case runs the OpenCode 1 path of opencode-delegate
PRODUCTION_IMAGE="mwaeckerlin/opencode:sandbox"
if docker pull --quiet "${PRODUCTION_IMAGE}" >/dev/null \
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
    _fail "production_server_answers_the_delegation" "${PRODUCTION_IMAGE} could not be pulled or did not start: $(docker logs --tail 15 "${PRODUCTION}" 2>&1)"
fi

# OPENCODE_PASSWORD, the name OpenCode 2 reads
if serve "${LOCKED}" -e "OPENCODE_PASSWORD=${PASSWORD}"; then
    REFUSED=$(delegate "${LOCKED}" "Reply with exactly: pong")
    REFUSED_STATUS=$?
    # the session list of OpenCode 2, which the password guards
    OPEN_STATUS=$(docker run --rm --label "${LABEL}" --network "${NETWORK}" --entrypoint curl "${IMAGE}" -s -o /dev/null -w '%{http_code}' -u "opencode:${PASSWORD}" "http://${LOCKED}:4096/api/session")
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

# an OpenCode 2 server whose run never ends and whose wait route answers at
# once for 3s after the prompt and holds every later wait for 60s
# (tests/opencode-slow-wait.cjs): with HERMES_OPENCODE_TIMEOUT=6 the held
# wait starts 2 to 3s before the deadline, and the command still ends at the
# deadline instead of waiting the full 6s of its own for that answer
if ! docker run -d --label "${LABEL}" --name "${SLOW}" --network "${NETWORK}" --entrypoint node \
    -e OPENCODE_SLOW_WAIT_AFTER_MS=3000 "${IMAGE}" -e "$(cat tests/opencode-slow-wait.cjs)" >/dev/null; then
    _fail "whole_command_ends_at_its_timeout" "the server with the slow wait route was not created"
elif reachable "${SLOW}"; then
    # timed inside the container, as above
    SLOW_RUN=$(timeout 60 docker run --rm --label "${LABEL}" --name "${SLOW}-client" --network "${NETWORK}" -e "HERMES_OPENCODE_URL=http://${SLOW}:4096" \
        -e HERMES_OPENCODE_TIMEOUT=6 --entrypoint sh "${IMAGE}" \
        -c 'start=$(date +%s); opencode-delegate "Reply with exactly: pong"; status=$?; echo "waited $(( $(date +%s) - start ))s"; exit ${status}' 2>&1)
    SLOW_STATUS=$?
    SLOW_SECONDS=$(sed -n 's/^waited \([0-9][0-9]*\)s$/\1/p' <<< "${SLOW_RUN}")
    # the server logs HOLD for each wait it held, so the run did start a wait
    # before the deadline; read whole, as the stub log above
    SLOW_LOG=$(docker logs "${SLOW}" 2>&1)
    SLOW_LOG_STATUS=$?
    # 6s and the start of the command's own node processes; a held wait with
    # the full 6s of its own would end it after 9s or more
    # the message names the session, whose run goes on on the server
    if [[ ${SLOW_STATUS} -eq 4 && "${SLOW_RUN}" == *"did not answer within 6s"* && "${SLOW_RUN}" == *"OpenCode session: slow"* \
        && -n "${SLOW_SECONDS}" && ${SLOW_SECONDS} -le 8 \
        && ${SLOW_LOG_STATUS} -eq 0 && "${SLOW_LOG}" == *HOLD* ]]; then
        _pass "whole_command_ends_at_its_timeout"
    else
        _fail "whole_command_ends_at_its_timeout" "exit ${SLOW_STATUS} after ${SLOW_SECONDS}s: ${SLOW_RUN}; server log read with exit ${SLOW_LOG_STATUS}: ${SLOW_LOG: -500}"
    fi
else
    _fail "whole_command_ends_at_its_timeout" "the server with the slow wait route did not answer: $(docker logs --tail 15 "${SLOW}" 2>&1)"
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

# busy_case <name> <seconds> <server settings…>: the OpenCode 2 server of
# tests/opencode-busy-server.cjs with the settings, and one delegation from a
# sandbox to its session «busy», continued with --session, with
# HERMES_OPENCODE_TIMEOUT=<seconds>; passes when the answer is «pong» with the
# session line, and leaves BUSY_LOG for further checks. The delegation is timed
# inside the container, as above, and its seconds stand in BUSY_SECONDS
busy_case() {
    local name="$1" seconds="$2"
    shift 2
    BUSY_LOG=""
    BUSY_SECONDS=""
    if ! docker run -d --label "${LABEL}" --name "${BUSY}" --network "${NETWORK}" --entrypoint node \
        "$@" "${IMAGE}" -e "$(cat tests/opencode-busy-server.cjs)" >/dev/null || ! reachable "${BUSY}"; then
        _fail "${name}" "the busy server did not start: $(docker logs --tail 15 "${BUSY}" 2>&1)"
        docker rm -f "${BUSY}" >/dev/null 2>&1
        return 1
    fi
    BUSY_ANSWER=$(timeout 600 docker run --rm --label "${LABEL}" --name "${CLIENT}" --network "${NETWORK}" \
        -e "HERMES_OPENCODE_URL=http://${BUSY}:4096" -e "HERMES_OPENCODE_TIMEOUT=${seconds}" --entrypoint sh "${IMAGE}" \
        -c 'start=$(date +%s); opencode-delegate --session busy "Reply with exactly: pong"; status=$?; echo "waited $(( $(date +%s) - start ))s"; exit ${status}' 2>&1)
    BUSY_STATUS=$?
    BUSY_SECONDS=$(sed -n 's/^waited \([0-9][0-9]*\)s$/\1/p' <<< "${BUSY_ANSWER}")
    # read whole, as the stub log above
    BUSY_LOG=$(docker logs "${BUSY}" 2>&1)
    docker rm -f "${BUSY}" >/dev/null 2>&1
    if [[ ${BUSY_STATUS} -eq 0 && "$(echo "${BUSY_ANSWER}" | head -n 1)" == "pong" && "${BUSY_ANSWER}" == *"OpenCode session: busy"* ]]; then
        return 0
    fi
    _fail "${name}" "exit ${BUSY_STATUS} after ${BUSY_SECONDS}s: ${BUSY_ANSWER}; server log: ${BUSY_LOG: -600}"
    return 1
}

# the session «busy» still runs an earlier prompt for 4s, which ends with
# «earlier answer»; the continued session answers with the answer to its own
# prompt, with the wait route and, polling the message list, without it
for variant in "continued_busy_session_answers_its_own_prompt|false" "continued_busy_session_without_the_wait_route|true"; do
    if busy_case "${variant%|*}" 600 -e OPENCODE_BUSY_MS=4000 -e "OPENCODE_BUSY_NO_WAIT=${variant#*|}"; then
        # the server logs NO WAIT ROUTE for each wait it answered with 404, and
        # the command asks for its prompt each second while the prompt waits
        # in the inbox for 4s
        if [[ "${variant#*|}" == false && "${BUSY_LOG}" != *"NO WAIT ROUTE"* ]] \
            || [[ "${variant#*|}" == true && "${BUSY_LOG}" == *"NO WAIT ROUTE"* \
                && $(grep -c "REQUEST GET /api/session/busy/message/msg_hermes" <<< "${BUSY_LOG}") -ge 2 ]]; then
            _pass "${variant%|*}"
        else
            _fail "${variant%|*}" "the wait route or the polling did not match the variant: ${BUSY_LOG: -600}"
        fi
    fi
done

# the run of the prompt ends at once: its answer and its idle message carry
# the millisecond of the prompt, and the command ends with the answer instead
# of waiting for its timeout of 30s
if busy_case idle_message_in_the_prompts_millisecond_ends_the_run 30 -e OPENCODE_BUSY_RUN_MS=0; then
    if [[ -n "${BUSY_SECONDS}" && ${BUSY_SECONDS} -le 20 ]]; then
        _pass "idle_message_in_the_prompts_millisecond_ends_the_run"
    else
        _fail "idle_message_in_the_prompts_millisecond_ends_the_run" "the answer took ${BUSY_SECONDS}s"
    fi
fi

# another client prompts the session right before this command does, and its
# run ends with «foreign answer» before this prompt is delivered: the command
# prints the answer to its own prompt
if busy_case foreign_prompt_before_ours_gets_its_own_answer 600 -e OPENCODE_BUSY_FOREIGN=true; then
    if [[ "${BUSY_ANSWER}" != *"foreign answer"* ]]; then
        _pass "foreign_prompt_before_ours_gets_its_own_answer"
    else
        _fail "foreign_prompt_before_ours_gets_its_own_answer" "${BUSY_ANSWER}"
    fi
fi

# another client's prompt follows the answer at once, with no idle message
# between, and its run ends with «foreign answer»: the command prints the
# answer to its own prompt
if busy_case prompt_after_ours_does_not_answer_for_it 600 -e OPENCODE_BUSY_FOLLOWER=true; then
    if [[ "${BUSY_ANSWER}" != *"foreign answer"* ]]; then
        _pass "prompt_after_ours_does_not_answer_for_it"
    else
        _fail "prompt_after_ours_does_not_answer_for_it" "${BUSY_ANSWER}"
    fi
fi

# the run answers «interim answer», then gets the result of a child session as
# a synthetic message and goes on to «pong», as OpenCode 2.5.1 stores it: the
# synthetic message belongs to the run, and the command prints «pong»
if busy_case background_result_inside_the_run_is_part_of_it 600 -e OPENCODE_BUSY_BACKGROUND=true; then
    if [[ "${BUSY_ANSWER}" != *"interim answer"* ]]; then
        _pass "background_result_inside_the_run_is_part_of_it"
    else
        _fail "background_result_inside_the_run_is_part_of_it" "${BUSY_ANSWER}"
    fi
fi

# a step of the run fails with an error, the next step answers «pong», and the
# idle message names the outcome succeeded: the command prints «pong» with
# exit 0
if busy_case failed_step_that_recovered_answers 600 -e OPENCODE_BUSY_RECOVERED=true; then
    _pass "failed_step_that_recovered_answers"
fi

# the run of the other client's prompt goes on for 120s, longer than the
# timeout of 60s, and the wait route holds until the session is idle: the
# command prints the answer to its own prompt within 20s
if busy_case answer_does_not_wait_for_a_later_prompt 60 -e OPENCODE_BUSY_FOLLOWER=true -e OPENCODE_BUSY_FOLLOWER_MS=120000; then
    if [[ "${BUSY_ANSWER}" != *"foreign answer"* && -n "${BUSY_SECONDS}" && ${BUSY_SECONDS} -le 20 ]]; then
        _pass "answer_does_not_wait_for_a_later_prompt"
    else
        _fail "answer_does_not_wait_for_a_later_prompt" "after ${BUSY_SECONDS}s: ${BUSY_ANSWER}"
    fi
fi

# the run of the prompt stores 150 assistant messages, more than one page of
# the message list holds: the command follows the cursor back to its prompt
if busy_case long_run_answer_is_found_across_pages 600 -e OPENCODE_BUSY_STEPS=150; then
    if [[ "${BUSY_LOG}" == *"cursor="* ]]; then
        _pass "long_run_answer_is_found_across_pages"
    else
        _fail "long_run_answer_is_found_across_pages" "no page was asked for by its cursor: ${BUSY_LOG: -600}"
    fi
fi

# the same server answering GET /api/info only after 12s: the command waits
# for the answer within its timeout and takes the API of OpenCode 2
if busy_case late_version_answer_is_waited_for 60 -e OPENCODE_BUSY_INFO_DELAY_MS=12000; then
    _pass "late_version_answer_is_waited_for"
fi

echo ""
echo "==> OpenCode delegation contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
