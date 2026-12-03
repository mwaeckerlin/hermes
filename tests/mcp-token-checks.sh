# Sourced by tests/mcp-servers.sh and tests/mcp-token-checks-contract.sh: the
# SSH session of the agent and the check that a forge token stands nowhere in
# a sandbox. The check passes only on observations that succeeded; one that
# failed, or answered with something other than what was asked for, fails the
# check whatever text it printed. COMPOSE names the compose command of the
# stack. No message shows a token.

# as_agent <service> <command>: the command in an SSH session of the agent's
# user, logged in with the key of this run as the gateway logs in; sshd logs
# no line when it listens, so the login is tried again for at most thirty
# seconds, enough for a loaded machine
as_agent() {
    local id
    id=$("${COMPOSE[@]}" ps -q "$1")
    for _ in $(seq 1 30); do
        docker exec "${id}" ssh -i /root/agent-key -o BatchMode=yes -o StrictHostKeyChecking=no \
            -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR somebody@127.0.0.1 "$2" && return 0
        [[ $? -ne 255 ]] && return 1
        sleep 1
    done
    return 1
}

# check_token_absent <name> <service> <token>: the token stands nowhere in the
# sandbox <service>: not in the environment of its container, not in the
# agent's session, not in a file below /run /etc /home /tmp /root. grep answers
# 0 for a match, 1 for none and 2 or more for an error; the file search runs in
# the container and prints `SEARCH-DONE <status of grep>` as its last line, so
# a search that never ran has no marker
check_token_absent() {
    local name="$1" service="$2" token="$3" id step output found
    if ! id=$("${COMPOSE[@]}" ps -q "${service}") || [[ -z "${id}" ]]; then
        echo "FAIL  ${name}: the container of ${service} could not be listed"
        return 1
    fi
    for step in environment session; do
        if [[ ${step} == environment ]]; then
            output=$(docker exec "${id}" env 2> /dev/null)
        else
            output=$(as_agent "${service}" env 2> /dev/null)
        fi
        found=$?
        # an environment that was read carries HOME
        if [[ ${found} -ne 0 ]] || ! grep -q '^HOME=' <<< "${output}"; then
            echo "FAIL  ${name}: the ${step} of ${service} could not be read (exit ${found})"
            return 1
        fi
        grep -qF -e "${token}" <<< "${output}"
        found=$?
        case ${found} in
            0) echo "FAIL  ${name}: the token stands in the ${step} of ${service}"; return 1 ;;
            1) ;;
            *) echo "FAIL  ${name}: searching the ${step} of ${service} ended with ${found}"; return 1 ;;
        esac
    done
    if ! output=$(docker exec "${id}" sh -c \
            'grep -rqsF -e "$1" /run /etc /home /tmp /root; echo "SEARCH-DONE $?"' _ "${token}" 2> /dev/null); then
        echo "FAIL  ${name}: the file search in ${service} could not run"
        return 1
    fi
    case "${output##*$'\n'}" in
        "SEARCH-DONE 1") echo "PASS  ${name}" ;;
        "SEARCH-DONE 0") echo "FAIL  ${name}: the token stands in a file of ${service}"; return 1 ;;
        SEARCH-DONE\ [0-9]*) echo "FAIL  ${name}: searching the files of ${service} ended with ${output##*SEARCH-DONE }"; return 1 ;;
        *) echo "FAIL  ${name}: the file search in ${service} ended without its marker"; return 1 ;;
    esac
}
