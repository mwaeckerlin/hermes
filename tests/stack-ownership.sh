#!/usr/bin/env bash
# Ownership contract of tests/stack.sh and the runners that use it, with a fake
# `docker` first in PATH: a stack is changed only when its containers were
# listed and carry this checkout's owner label, and only while the lock of the
# stack is free. The fake docker records its calls; no stack is started.
#
# Usage: tests/stack-ownership.sh

set -uo pipefail
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"
OWNER="$(printf '%s' "${ROOT}" | sha256sum | cut -c1-8)"

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# the real docker renders the compose files; every other call goes to the fake
REAL_DOCKER="$(command -v docker)"
WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
mkdir "${WORK}/bin"
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "$* [project=${COMPOSE_PROJECT_NAME:-}]" >> "${FAKE_DOCKER_LOG}"
if [[ "$1" == compose && " $* " == *" down "* ]]; then
    echo down >> "${FAKE_DOCKER_LOG}.downs"
    [[ "${FAKE_DOWN:-}" == fail ]] && exit 1
    [[ "${FAKE_DOWN:-}" == fail-after-first && $(wc -l < "${FAKE_DOCKER_LOG}.downs") -gt 1 ]] && exit 1
fi
if [[ "$1" == compose && " $* " == *" run "* && "$*" == *test-client* && "${FAKE_CLIENT:-}" == fail ]]; then
    exit 7
fi
# FAKE_MEMORY_STATUS: `hermes memory status` of run-e2e.sh prints every line
# the runner expects and then ends with 0 (ok) or 7 (fail)
if [[ "$1" == compose && " $* " == *" run "* && "$*" == *gateway-memory-status* && -n "${FAKE_MEMORY_STATUS:-}" ]]; then
    printf '%s\n' "Hindsight: local_external at http://hindsight-proxy:8888, bank hermes-start, mode hybrid" \
        "Provider:  hindsight" "Plugin:    installed ✓" "Status:    available ✓"
    [[ "${FAKE_MEMORY_STATUS}" == fail ]] && exit 7
    exit 0
fi
if [[ "$1" == compose && " $* " == *" rm "* && "${FAKE_RM:-}" == fail ]]; then
    exit 1
fi
if [[ ( "$1" == volume || "$1" == network ) && "$2" == ls ]]; then
    # FAKE_VOLUMES and FAKE_NETWORKS: <how the rows are found>-<what they carry>,
    # found by the project label or by the name prefix <project>_
    scenario=$([[ "$1" == volume ]] && echo "${FAKE_VOLUMES:-}" || echo "${FAKE_NETWORKS:-}")
    filter=$(sed -n 's/.*--filter \([^ ]*\).*/\1/p' <<< "$*")
    project="${COMPOSE_PROJECT_NAME}"
    case "${filter}" in label=*) by=label ;; *) by=name ;; esac
    case "${scenario}" in
        fail-${by}) exit 1 ;;
        ${by}-foreign) echo "${project}_x ffffffff" ;;
        ${by}-unlabelled) echo "${project}_x " ;;
        ${by}-mixed) printf '%s_a %s\n%s_b \n' "${project}" "${FAKE_OWNER}" "${project}" ;;
        owned) echo "${project}_x ${FAKE_OWNER}" ;;
        substring) [[ ${by} == name ]] && echo "other-${project}_x ffffffff" ;;
    esac
    exit 0
fi
if [[ "$1" == ps ]]; then
    case "${FAKE_PS}" in
        fail) exit 1 ;;
        own) echo "c0ffee000001 ${FAKE_OWNER}" ;;
        foreign) echo "c0ffee000001 ffffffff" ;;
        unlabelled) echo "c0ffee000001 " ;;
        own_then_unlabelled) printf 'c0ffee000001 %s\nc0ffee000002 \n' "${FAKE_OWNER}" ;;
    esac
fi
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"
export FAKE_DOCKER_LOG="${WORK}/docker.log"
export FAKE_OWNER="${OWNER}"
export E2E_LOCK_DIR="${WORK}/locks"
# the range scripts of package.json set it for the whole regression; the
# build cases below set it themselves where they test it
unset HERMES_PRODUCT_IMAGES

# a command of the fake log that changes a stack
_changed() { grep -q -E '^compose .* (down|up|run|build|rm|kill|start|restart|exec)' "${FAKE_DOCKER_LOG}"; }

# _runner <listing> <runner>: runs a runner of tests/ with the fake listing
_runner() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="$1" bash "${ROOT}/tests/$2" 2>&1)
    STATUS=$?
}

echo "==> Ownership contract: tests/stack.sh"

# the helper itself: the own stack is removed under the project of the checkout
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash -c 'source "$1/tests/stack.sh"; stack_use hermes-test; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" 2>&1)
if [[ $? -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=hermes-test-${OWNER}\]" "${FAKE_DOCKER_LOG}"; then
    _pass "own_stack_is_removed_under_the_project_of_the_checkout"
else
    _fail "own_stack_is_removed_under_the_project_of_the_checkout" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
fi

# volumes and networks: the stack is removed only when every volume and network
# that its project label or its name prefix <project>_ finds carries this
# checkout; a name that merely contains the prefix belongs to something else
_resources() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_VOLUMES="$1" FAKE_NETWORKS="$2" bash -c 'source "$1/tests/stack.sh"; stack_use hermes-test; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" 2>&1)
    STATUS=$?
}
_removed() { grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=hermes-test-${OWNER}\]" "${FAKE_DOCKER_LOG}"; }
for kind in volume network; do
    for scenario in label-foreign label-unlabelled label-mixed fail-label name-foreign name-unlabelled name-mixed fail-name; do
        if [[ ${kind} == volume ]]; then _resources "${scenario}" ""; else _resources "" "${scenario}"; fi
        name="${kind}_${scenario//-/_}_keeps_the_stack"
        if [[ ${STATUS} -ne 0 ]] && ! _removed && [[ "${OUTPUT}" == *"${kind}s of the stack"*"could not be listed"* || "${OUTPUT}" == *"${kind} of another owner, or of none"* ]]; then
            _pass "${name}"
        else
            _fail "${name}" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
    for scenario in owned none substring; do
        if [[ ${kind} == volume ]]; then _resources "${scenario/none/}" ""; else _resources "" "${scenario/none/}"; fi
        name="${kind}_${scenario}_lets_the_own_stack_go"
        if [[ ${STATUS} -eq 0 ]] && _removed; then
            _pass "${name}"
        else
            _fail "${name}" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done

# every runner keeps a stack it cannot list, or one with a container of another owner
for runner in run-e2e.sh run-isolation.sh run-alert.sh run-base-path.sh run-oidc.sh mcp-servers.sh opencode-local.sh run-swarm.sh audit.sh umask.sh; do
    for listing in fail foreign unlabelled own_then_unlabelled; do
        _runner "${listing}" "${runner}"
        if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"could not be listed"* || "${OUTPUT}" == *"another owner, or of none"* ]]; then
            _pass "${runner%.sh}_keeps_the_stack_on_a_${listing}_listing"
        else
            _fail "${runner%.sh}_keeps_the_stack_on_a_${listing}_listing" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done

# a down that fails ends the runner, and nothing is built or started after it
for runner in run-e2e.sh run-isolation.sh run-alert.sh run-base-path.sh run-oidc.sh mcp-servers.sh opencode-local.sh run-swarm.sh audit.sh umask.sh; do
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/${runner}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"could not be removed"* ]] \
        && ! grep -q -E '^compose .* (up|run|build|rm|kill|start|restart|exec)' "${FAKE_DOCKER_LOG}"; then
        _pass "${runner%.sh}_ends_without_a_start_when_the_down_fails"
    else
        _fail "${runner%.sh}_ends_without_a_start_when_the_down_fails" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# the cleanup of the EXIT trap the runners set: a removal that fails turns a
# green run red, a red run keeps its own status, and a clean removal keeps green
_exit_trap() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN="$1" bash -c 'source "$1/tests/stack.sh"; stack_use hermes-test; COMPOSE=(docker compose -f x.yml); trap "stack_exit \$?" EXIT; exit "$2"' _ "${ROOT}" "$2" 2>&1)
    STATUS=$?
}
_exit_trap fail 0
if [[ ${STATUS} -eq 1 && "${OUTPUT}" == *"could not be removed after the run"* ]]; then
    _pass "failed_removal_turns_a_green_run_red"
else
    _fail "failed_removal_turns_a_green_run_red" "exit ${STATUS}: ${OUTPUT}"
fi
_exit_trap fail 5
if [[ ${STATUS} -eq 5 ]]; then
    _pass "red_run_keeps_its_status_after_a_failed_removal"
else
    _fail "red_run_keeps_its_status_after_a_failed_removal" "exit ${STATUS}: ${OUTPUT}"
fi
_exit_trap ok 0
if [[ ${STATUS} -eq 0 ]] && grep -q "down --volumes" "${FAKE_DOCKER_LOG}"; then
    _pass "clean_removal_keeps_a_green_run_green"
else
    _fail "clean_removal_keeps_a_green_run_green" "exit ${STATUS}: ${OUTPUT}"
fi
# every runner of a compose stack removes it through stack_exit
for runner in run-e2e.sh run-isolation.sh run-alert.sh run-base-path.sh run-oidc.sh mcp-servers.sh opencode-local.sh run-swarm.sh audit.sh umask.sh; do
    if grep -q "stack_exit" "${ROOT}/tests/${runner}"; then
        _pass "${runner%.sh}_removes_its_stack_through_stack_exit"
    else
        _fail "${runner%.sh}_removes_its_stack_through_stack_exit" "no stack_exit in tests/${runner}"
    fi
done

# the images under test are this checkout's: `npm run build:check` builds the
# three product images under the tags of the checkout, the test image builds on
# them, and no test stack or runner names a product tag
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(bash "${ROOT}/tests/build-check.sh" 2>&1)
if [[ $? -eq 0 ]] && grep -q "^compose -f docker-compose.yml -f tests/check-images.yml build hermes-gateway hermes-dashboard hermes-sandbox \[project=hermes-images-${OWNER}\]" "${FAKE_DOCKER_LOG}"; then
    _pass "build_check_builds_the_three_images_with_the_override_of_the_checkout"
else
    _fail "build_check_builds_the_three_images_with_the_override_of_the_checkout" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
fi
# with HERMES_PRODUCT_IMAGES, as in the test jobs of the pipeline, the pulled
# images get tags of the checkout of their own, apart from the images of
# `npm test`, and nothing is built
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(HERMES_PRODUCT_IMAGES=registry.invalid/hermes bash "${ROOT}/tests/build-check.sh" 2>&1)
if [[ $? -eq 0 ]] && ! grep -q " build " "${FAKE_DOCKER_LOG}" \
    && grep -q "^tag registry.invalid/hermes:gateway mwaeckerlin/hermes:gateway-pulled-${OWNER} " "${FAKE_DOCKER_LOG}" \
    && grep -q "^tag registry.invalid/hermes:dashboard mwaeckerlin/hermes:dashboard-pulled-${OWNER} " "${FAKE_DOCKER_LOG}" \
    && grep -q "^tag registry.invalid/hermes:sandbox mwaeckerlin/hermes:sandbox-pulled-${OWNER} " "${FAKE_DOCKER_LOG}"; then
    _pass "build_check_tags_the_pulled_images_and_builds_nothing"
else
    _fail "build_check_tags_the_pulled_images_and_builds_nothing" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
fi
IMAGES=$(cd "${ROOT}" && bash -c 'source tests/stack.sh; "$1" compose --env-file /dev/null -f docker-compose.yml -f tests/check-images.yml config --images' _ "${REAL_DOCKER}" 2>&1)
IMAGES_STATUS=$?
# _check_images <output> <status>: a successful `config --images` that lists the
# three tags of the checkout and no product tag; the tags of a producer that
# failed count for nothing
_check_images() {
    local output="$1" status="$2" variant
    [[ "${status}" -eq 0 ]] || return 1
    for variant in gateway dashboard sandbox; do
        grep -q -x "mwaeckerlin/hermes:${variant}-check-${OWNER}" <<< "${output}" || return 1
    done
    ! grep -q -E '^mwaeckerlin/hermes:(gateway|dashboard|sandbox)$' <<< "${output}"
}
if _check_images "${IMAGES}" "${IMAGES_STATUS}"; then
    _pass "check_images_carry_the_tags_of_the_checkout"
else
    _fail "check_images_carry_the_tags_of_the_checkout" "exit ${IMAGES_STATUS}: ${IMAGES}"
fi
if ! _check_images "${IMAGES}" 1; then
    _pass "check_images_from_a_failed_producer_count_for_nothing"
else
    _fail "check_images_from_a_failed_producer_count_for_nothing" "the expected tags of a producer with exit 1 passed"
fi
RENDERED=$(cd "${ROOT}" && bash -c 'source tests/stack.sh; "$1" compose --env-file /dev/null -f test/docker-compose.yml config' _ "${REAL_DOCKER}" 2>&1)
if [[ $? -eq 0 ]] && [[ $(grep -c -E "GATEWAY_IMAGE: mwaeckerlin/hermes:gateway-check-${OWNER}$" <<< "${RENDERED}") -eq 2 ]] \
    && [[ $(grep -c -E "DASHBOARD_IMAGE: mwaeckerlin/hermes:dashboard-check-${OWNER}$" <<< "${RENDERED}") -eq 2 ]] \
    && ! grep -q -E 'image: mwaeckerlin/hermes:(gateway|dashboard|sandbox)$' <<< "${RENDERED}"; then
    _pass "test_stack_builds_and_runs_the_images_of_the_checkout"
else
    _fail "test_stack_builds_and_runs_the_images_of_the_checkout" "${RENDERED: -600}"
fi
# every network and volume of the test stacks carries the owner of the checkout;
# _label_check <docker> renders each file with that docker and reads its labels,
# and counts the result only when both the rendering and the reading succeeded
_label_check() {
    local docker="$1" file json status found
    UNLABELLED=""
    LABEL_FAILURE=""
    for file in test/docker-compose.yml tests/mcp-servers.yml tests/opencode-local.yml tests/base-path/docker-compose.yml tests/oidc/docker-compose.yml tests/audit/docker-compose.yml tests/umask.yml; do
        # AUTHENTIK_VERSION: tests/oidc/docker-compose.yml requires it to be set, as tests/run-oidc.sh does
        json=$(cd "${ROOT}" && bash -c 'source tests/stack.sh; export AUTHENTIK_VERSION=; "$1" compose --env-file /dev/null -f "$2" config --format json' _ "${docker}" "${file}" 2>&1)
        status=$?
        if [[ ${status} -ne 0 ]]; then
            LABEL_FAILURE+=" ${file}: docker compose config ended with ${status}"
            continue
        fi
        found=$(python3 -c '
import json, sys
config, owner, file = json.loads(sys.argv[1]), sys.argv[2], sys.argv[3]
for kind in ("networks", "volumes"):
    for name, item in (config.get(kind) or {}).items():
        if (item or {}).get("labels", {}).get("hermes.e2e-owner") != owner:
            print(f" {file}:{kind}.{name}")
' "${json}" "${OWNER}" "${file}" 2>&1)
        status=$?
        if [[ ${status} -ne 0 ]]; then
            LABEL_FAILURE+=" ${file}: reading the rendered file ended with ${status}"
            continue
        fi
        UNLABELLED+="${found}"
    done
    [[ -z "${LABEL_FAILURE}" && -z "${UNLABELLED}" ]]
}
if _label_check "${REAL_DOCKER}"; then
    _pass "every_network_and_volume_of_the_test_stacks_carries_the_checkout"
else
    _fail "every_network_and_volume_of_the_test_stacks_carries_the_checkout" "${LABEL_FAILURE}${UNLABELLED}"
fi
# controls: a renderer that prints an empty configuration and fails, and one
# that succeeds with output that is no configuration, count as failures
printf '#!/usr/bin/env bash\necho "{}"\nexit 1\n' > "${WORK}/failing-docker"
printf '#!/usr/bin/env bash\necho "not json"\n' > "${WORK}/garbled-docker"
chmod +x "${WORK}/failing-docker" "${WORK}/garbled-docker"
if ! _label_check "${WORK}/failing-docker" && [[ "${LABEL_FAILURE}" == *"docker compose config ended with 1"* ]]; then
    _pass "label_check_counts_a_failed_rendering_as_a_failure"
else
    _fail "label_check_counts_a_failed_rendering_as_a_failure" "${LABEL_FAILURE}${UNLABELLED}"
fi
if ! _label_check "${WORK}/garbled-docker" && [[ "${LABEL_FAILURE}" == *"reading the rendered file ended with"* ]]; then
    _pass "label_check_counts_an_unreadable_rendering_as_a_failure"
else
    _fail "label_check_counts_an_unreadable_rendering_as_a_failure" "${LABEL_FAILURE}${UNLABELLED}"
fi
SWARM=$(cd "${ROOT}" && bash -c 'source tests/stack.sh; export COMPOSE_PROJECT_NAME="hermes-swarm-${E2E_OWNER}"; "$1" compose --env-file /dev/null -f tests/swarm/docker-compose.yml config' _ "${REAL_DOCKER}" 2>&1)
# the rendered file names the project, the network and the volume after the
# checkout; the owner label stands on the service, the network and the volume,
# and once more in the block x-labels that the three take it from
if [[ $? -eq 0 ]] && grep -q -x "name: hermes-swarm-${OWNER}" <<< "${SWARM}" \
    && grep -q -x "    name: hermes-swarm-${OWNER}_default" <<< "${SWARM}" \
    && grep -q -x "    name: hermes-swarm-${OWNER}_docker" <<< "${SWARM}" \
    && [[ $(grep -c -E "hermes.e2e-owner: \"?${OWNER}\"?$" <<< "${SWARM}") -eq 4 ]]; then
    _pass "swarm_stack_service_network_and_volume_carry_the_checkout"
else
    _fail "swarm_stack_service_network_and_volume_carry_the_checkout" "${SWARM: -600}"
fi
# every option of a docker or compose call in the runners stands apart from
# its value, such as `--name "${NAME}"`: a glued `--name"${NAME}"` reaches
# docker as one unknown argument, and the container does not start
# _scan_clean <name> <grep arguments…>: grep exit 1, no match, is the pass; a
# match fails with its lines, and an exit above 1, a scan that did not run
# through, fails with its status
_scan_clean() {
    local name="$1" found status
    shift
    found=$(grep "$@" 2>&1)
    status=$?
    case ${status} in
        1) _pass "${name}" ;;
        0) _fail "${name}" "${found}" ;;
        *) _fail "${name}" "the scan ended with ${status}: ${found}" ;;
    esac
}
# the scope is the shell scripts of tests/ and test/; a pattern without a file
# drops out, so a missing file is no failed scan
shopt -s nullglob
SCRIPTS=("${ROOT}"/tests/*.sh "${ROOT}"/test/*.sh)
shopt -u nullglob
_scan_clean no_option_is_glued_to_its_value -n -E -e '^[^#]*--[a-z][a-z-]*"[$]' "${SCRIPTS[@]}"
_scan_clean no_test_stack_names_a_product_tag -r -n -E '(image:|FROM|--from=|IMAGE=|:-)[[:space:]]*"?mwaeckerlin/hermes:(gateway|dashboard|sandbox)([^-[:alnum:]]|$)' \
    "${ROOT}/test" "${ROOT}/tests"
# a volume of a stack comes from its compose file, with the owner labels:
# `compose run -v <project>_<volume>:…` creates a missing one without them,
# and the stack is kept as foreign
_scan_clean no_runner_creates_a_volume_with_run_v -n -E -e '^[^#]*[[:space:]]run[[:space:]][^#]*-v[[:space:]]+"?\$\{?COMPOSE_PROJECT_NAME' "${SCRIPTS[@]}"
# control: a scan that cannot read its input is no clean result
CONTROL=$(PASS=0 FAIL=0 FAILED_NAMES=(); _scan_clean control -n -E -e 'x' "${WORK}/no-such-file"; echo "result ${FAIL}")
if [[ "${CONTROL}" == *"the scan ended with 2"* && "${CONTROL}" == *"result 1"* ]]; then
    _pass "failed_scan_counts_as_a_failure"
else
    _fail "failed_scan_counts_as_a_failure" "${CONTROL}"
fi

# run-e2e.sh counts the output of `hermes memory status` only after a
# successful exit: a producer that prints every expected line and fails is a
# failure, the same output with exit 0 passes
_memory_status() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_MEMORY_STATUS="$1" bash "${ROOT}/tests/run-e2e.sh" 2>&1)
    STATUS=$?
}
_memory_status fail
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  gateway_memory_status: hermes memory status ended with code 7"* \
        && "${OUTPUT}" != *"PASS  gateway_memory_status"* ]]; then
    _pass "run-e2e_failed_memory_status_with_expected_output_fails"
else
    _fail "run-e2e_failed_memory_status_with_expected_output_fails" "exit ${STATUS}: ${OUTPUT: -300}"
fi
_memory_status ok
if [[ "${OUTPUT}" == *"PASS  gateway_memory_status"* && "${OUTPUT}" == *"PASS  gateway_memory_status_login"* ]]; then
    _pass "run-e2e_successful_memory_status_passes"
else
    _fail "run-e2e_successful_memory_status_passes" "exit ${STATUS}: ${OUTPUT: -300}"
fi

# the lock of a stack is held: no runner of that stack touches it
mkdir -p "${E2E_LOCK_DIR}"
exec 8> "${E2E_LOCK_DIR}/e2e-hermes-test.lock"
flock -n 8
for runner in run-e2e.sh run-isolation.sh run-alert.sh run-python.sh; do
    _runner own "${runner}"
    if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack hermes-test"* ]]; then
        _pass "${runner%.sh}_changes_nothing_while_the_lock_is_held"
    else
        _fail "${runner%.sh}_changes_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done
exec 8>&-
exec 8> "${E2E_LOCK_DIR}/e2e-hermes-swarm.lock"
flock -n 8
_runner own run-swarm.sh
if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack hermes-swarm"* ]]; then
    _pass "run-swarm_changes_nothing_while_the_lock_is_held"
else
    _fail "run-swarm_changes_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
exec 8>&-
exec 8> "${E2E_LOCK_DIR}/e2e-hermes-images.lock"
flock -n 8
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(bash "${ROOT}/tests/build-check.sh" 2>&1)
if [[ $? -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack hermes-images"* ]]; then
    _pass "build_check_builds_nothing_while_the_lock_is_held"
else
    _fail "build_check_builds_nothing_while_the_lock_is_held" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
fi
exec 8>&-

echo ""
echo "==> Ownership contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
