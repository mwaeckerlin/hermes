#!/usr/bin/env bash
# Contract of tests/mcp-token-checks.sh with a fake `docker` first in PATH:
# check_token_absent passes only when the environment, the session and the
# file search of the sandbox each ran and found no token. The fake docker
# answers as told and starts nothing; the token is synthetic.
#
# Usage: tests/mcp-token-checks-contract.sh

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
# FAKE_ENV, FAKE_SESSION: ok, leak (the token among the variables) or fail;
# FAKE_SEARCH: none, match, error (the marker of each grep status), exec-fail
# (the exec fails without output) or no-marker (the exec ends with 0 and prints nothing)
if [[ "$1" == compose && " $* " == *" ps -q "* ]]; then
    echo c0ffee0000000000000000000000000000000000000000000000000000000001
    exit 0
fi
[[ "$1" == exec ]] || exit 0
case "$3" in
    env) mode="${FAKE_ENV}" ;;
    ssh) mode="${FAKE_SESSION}" ;;
    sh)
        case "${FAKE_SEARCH}" in
            none) echo "SEARCH-DONE 1" ;;
            match) echo "SEARCH-DONE 0" ;;
            error) echo "SEARCH-DONE 2" ;;
            exec-fail) exit 1 ;;
            no-marker) ;;
        esac
        exit 0 ;;
    *) exit 0 ;;
esac
case "${mode}" in
    ok) printf 'HOME=/home/somebody\nPATH=/usr/bin\n' ;;
    leak) printf 'HOME=/home/somebody\nFORGE_TOKEN=%s\n' "${FAKE_TOKEN}" ;;
    fail) exit 1 ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"
export FAKE_TOKEN="glpat-synthetic-contract-token"

# _check <expected PASS|FAIL> <name>: runs the real check against the fake;
# a FAIL also must not show the token
_check() {
    local expected="$1" name="$2" output status
    output=$(bash -c 'source "$1/tests/mcp-token-checks.sh"; COMPOSE=(docker compose -f x.yml); check_token_absent token_check sandbox "$2"' \
        _ "${ROOT}" "${FAKE_TOKEN}" 2>&1)
    status=$?
    if [[ "${output}" == *"${FAKE_TOKEN}"* ]]; then
        _fail "${name}" "the output shows the token"
    elif [[ "${expected}" == PASS && ${status} -eq 0 && "${output}" == *"PASS  token_check"* ]] \
        || [[ "${expected}" == FAIL && ${status} -ne 0 && "${output}" == *"FAIL  token_check"* && "${output}" != *"PASS  "* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "exit ${status}: ${output}"
    fi
}

echo "==> Token checks contract: tests/mcp-token-checks.sh"

FAKE_ENV=ok FAKE_SESSION=ok FAKE_SEARCH=none _check PASS search_without_a_match_passes
FAKE_ENV=ok FAKE_SESSION=ok FAKE_SEARCH=match _check FAIL token_in_a_file_fails
FAKE_ENV=ok FAKE_SESSION=ok FAKE_SEARCH=error _check FAIL failed_grep_in_the_search_fails
FAKE_ENV=ok FAKE_SESSION=ok FAKE_SEARCH=exec-fail _check FAIL search_exec_failing_without_output_fails
FAKE_ENV=ok FAKE_SESSION=ok FAKE_SEARCH=no-marker _check FAIL search_without_its_marker_fails
FAKE_ENV=fail FAKE_SESSION=ok FAKE_SEARCH=none _check FAIL environment_read_failure_fails
FAKE_ENV=leak FAKE_SESSION=ok FAKE_SEARCH=none _check FAIL token_in_the_environment_fails
FAKE_ENV=ok FAKE_SESSION=fail FAKE_SEARCH=none _check FAIL session_read_failure_fails
FAKE_ENV=ok FAKE_SESSION=leak FAKE_SEARCH=none _check FAIL token_in_the_session_fails

echo ""
echo "==> Token checks contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
