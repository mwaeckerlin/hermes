#!/usr/bin/env bash
# Contract of tests/isolation-checks.sh with a fake `docker` first in PATH: a
# check passes only on an observation that succeeded. The sshd configuration
# of the sandbox and the environment of the dashboard container are read by
# the real functions; the fake docker answers as told and starts nothing.
#
# Usage: tests/isolation-checks-contract.sh

set -uo pipefail
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"

PASS=0
FAIL=0
declare -a FAILED_NAMES
_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
mkdir "${WORK}/bin"
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
if [[ "$1" == compose && " $* " == *" exec "* && " $* " == *" sshd -T "* ]]; then
    case "${FAKE_SSHD}" in
        ok) printf 'port 22\nacceptenv LANG LC_*\nacceptenv COLORTERM\n' ;;
        secret) printf 'acceptenv LANG GITHUB_TOKEN\n' ;;
        fail-empty) exit 1 ;;
        fail-misleading) printf 'acceptenv LANG\n'; exit 1 ;;
    esac
    exit 0
fi
if [[ "$1" == compose && " $* " == *" ps -q isolation-dashboard "* ]]; then
    case "${FAKE_PS}" in
        id) echo c0ffee0000000000000000000000000000000000000000000000000000000001 ;;
        fail) exit 1 ;;
        fail-with-id) echo c0ffee0000000000000000000000000000000000000000000000000000000001; exit 1 ;;
        no-id) echo "no such service" ;;
        two) printf 'c0ffee0000000000000000000000000000000000000000000000000000000001\nc0ffee0000000000000000000000000000000000000000000000000000000002\n' ;;
    esac
    exit 0
fi
if [[ "$1" == inspect ]]; then
    [[ "${@: -1}" == c0ffee0000000000000000000000000000000000000000000000000000000001 ]] || exit 1
    case "${FAKE_INSPECT}" in
        clean) echo '["HERMES_HOME=/opt/data"]' ;;
        secret) echo '["HERMES_HOME=/opt/data","PASSWORD=planted-password"]' ;;
        fail-benign) echo '["HERMES_HOME=/opt/data"]'; exit 1 ;;
    esac
    exit 0
fi
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"

# _check <expected PASS|FAIL> <name> <function> [arguments]: runs one real check
_check() {
    local expected="$1" name="$2" output status
    shift 2
    output=$(bash -c 'source "$1/tests/isolation-checks.sh"; COMPOSE=(docker compose -f x.yml); shift; "$@"' _ "${ROOT}" "$@" 2>&1)
    status=$?
    if [[ "${expected}" == PASS && ${status} -eq 0 && "${output}" == *"PASS  "* ]] \
        || [[ "${expected}" == FAIL && ${status} -ne 0 && "${output}" == *"FAIL  "* && "${output}" != *"PASS  "* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "exit ${status}: ${output}"
    fi
}

echo "==> Isolation checks contract: tests/isolation-checks.sh"

FAKE_SSHD=ok _check PASS sshd_with_locale_variables_only_passes check_sandbox_accepts_no_secret_variable
FAKE_SSHD=secret _check FAIL sshd_accepting_a_secret_variable_fails check_sandbox_accepts_no_secret_variable
FAKE_SSHD=fail-empty _check FAIL failed_sshd_observation_with_empty_output_fails check_sandbox_accepts_no_secret_variable
FAKE_SSHD=fail-misleading _check FAIL failed_sshd_observation_with_expected_text_fails check_sandbox_accepts_no_secret_variable

LOGIN=(planted-password planted-session-secret)
FAKE_PS=id FAKE_INSPECT=clean _check PASS dashboard_without_the_login_passes check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=id FAKE_INSPECT=secret _check FAIL dashboard_with_a_planted_login_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=fail FAKE_INSPECT=clean _check FAIL failed_container_discovery_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=fail-with-id FAKE_INSPECT=clean _check FAIL failed_container_discovery_with_an_id_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=no-id FAKE_INSPECT=clean _check FAIL discovery_without_an_id_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=two FAKE_INSPECT=clean _check FAIL discovery_of_two_containers_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"
FAKE_PS=id FAKE_INSPECT=fail-benign _check FAIL failed_inspect_with_benign_output_fails check_dashboard_login_not_in_environment "${LOGIN[@]}"

# the isolation run prepares its key and volumes without a root shell
if grep -q -E -- '--entrypoint /bin/sh|chown' "${ROOT}/tests/run-isolation.sh"; then
    _fail "isolation_run_uses_no_root_shell" "$(grep -n -E -- '--entrypoint /bin/sh|chown' "${ROOT}/tests/run-isolation.sh")"
else
    _pass "isolation_run_uses_no_root_shell"
fi

echo ""
echo "==> Isolation checks contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
