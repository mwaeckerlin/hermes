# Sourced by tests/run-isolation.sh and tests/isolation-checks-contract.sh: the
# two checks of the isolation run that read a state from Docker. Each passes
# only on an observation that succeeded; a command that failed, or answered
# with something other than what was asked for, fails the check, whatever text
# it printed. COMPOSE names the compose command of the stack.

# check_sandbox_accepts_no_secret_variable: the sshd of the sandbox drops every
# variable it does not AcceptEnv, whatever the gateway sends with SendEnv; only
# names of locale and terminal settings may stand there
check_sandbox_accepts_no_secret_variable() {
    local config accepted name
    if ! config=$("${COMPOSE[@]}" exec -T isolation-sandbox sshd -T 2>&1); then
        echo "FAIL  sandbox_accepts_no_secret_variable: sshd -T in the sandbox failed, so its AcceptEnv is unknown"
        return 1
    fi
    accepted=$(grep -i '^acceptenv ' <<< "${config}" | cut -d' ' -f2- | tr '\n' ' ')
    echo "==> sandbox sshd AcceptEnv: ${accepted:-(none)}"
    for name in ${accepted}; do
        case "${name}" in
            LANG|LC_\*|LANGUAGE|COLORTERM|NO_COLOR) ;;
            *) echo "FAIL  sandbox_accepts_no_secret_variable: sshd accepts ${name}"; return 1 ;;
        esac
    done
    echo "PASS  sandbox_accepts_no_secret_variable"
}

# check_dashboard_login_not_in_environment <password> <secret>: the dashboard
# reads its password and session secret from Docker secrets, so neither stands
# in the configuration of its one container
check_dashboard_login_not_in_environment() {
    local password="$1" secret="$2" id environment
    if ! id=$("${COMPOSE[@]}" ps -q isolation-dashboard 2>&1) || ! [[ "${id}" =~ ^[0-9a-f]{64}$ ]]; then
        echo "FAIL  dashboard_login_not_in_environment: the container of isolation-dashboard was not found as one id"
        return 1
    fi
    if ! environment=$(docker inspect --format '{{json .Config.Env}}' "${id}" 2>&1); then
        echo "FAIL  dashboard_login_not_in_environment: docker inspect of the dashboard container failed"
        return 1
    fi
    if [[ "${environment}" == *"${password}"* || "${environment}" == *"${secret}"* ]]; then
        echo "FAIL  dashboard_login_not_in_environment: the container configuration carries the login"
        return 1
    fi
    echo "PASS  dashboard_login_not_in_environment"
}
