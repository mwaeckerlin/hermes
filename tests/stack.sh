# Sourced by the runners of tests/: every compose stack of a runner belongs to
# the checkout. Its project name carries the hash of the path of the checkout,
# each of its containers carries that hash as the label hermes.e2e-owner and the
# run of the machine queue as claude.machine-run, one command of a stack runs at
# a time under its flock in build/, and a stack is removed only after its
# containers, volumes and networks were listed and all carry this checkout; a
# listing that fails keeps the stack.

HERMES_ROOT="$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")"
E2E_OWNER="$(printf '%s' "${HERMES_ROOT}" | sha256sum | cut -c1-8)"
export E2E_OWNER
# the product images under test, built by `npm run build:check` under the tags
# of this checkout, so a build of another checkout cannot replace them; the
# images of HERMES_PRODUCT_IMAGES (tests/build-check.sh) and the test image on
# them get tags of their own, so the range scripts never replace the images
# `npm test` built
_hermes_kind=$([[ -n "${HERMES_PRODUCT_IMAGES:-}" ]] && echo pulled || echo check)
# the test image of test/docker-compose.yml, one per checkout
export HERMES_TEST_IMAGE="hermes-test:$([[ ${_hermes_kind} == pulled ]] && echo pulled-)${E2E_OWNER}"
export HERMES_GATEWAY_IMAGE="mwaeckerlin/hermes:gateway-${_hermes_kind}-${E2E_OWNER}"
export HERMES_DASHBOARD_IMAGE="mwaeckerlin/hermes:dashboard-${_hermes_kind}-${E2E_OWNER}"
export HERMES_SANDBOX_IMAGE="mwaeckerlin/hermes:sandbox-${_hermes_kind}-${E2E_OWNER}"
unset _hermes_kind

# stack_use <name>: the project of the stack <name> of this checkout, under its lock
stack_use() {
    export COMPOSE_PROJECT_NAME="$1-${E2E_OWNER}"
    local lock="${E2E_LOCK_DIR:-${HERMES_ROOT}/build}/e2e-$1.lock"
    mkdir -p "$(dirname "${lock}")"
    exec 9> "${lock}"
    if ! flock -n 9; then
        echo "FAIL  another command of the stack $1 of this checkout runs"
        exit 1
    fi
}

# stack_owned: every container, volume and network of the stack carries this
# checkout as owner label; one without the label is no proof. Volumes and
# networks are listed by the project label and by the name prefix
# <project>_, which `compose down --volumes` removes as well; a name that only
# contains the prefix belongs to something else
stack_owned() {
    local listing id owner kind filter
    if ! listing=$(docker ps -a --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" --format '{{.ID}} {{.Label "hermes.e2e-owner"}}'); then
        echo "the containers of the stack ${COMPOSE_PROJECT_NAME} could not be listed, so the stack stays" >&2
        return 1
    fi
    while read -r id owner; do
        [[ -z "${id}" ]] && continue
        if [[ "${owner}" != "${E2E_OWNER}" ]]; then
            echo "the stack ${COMPOSE_PROJECT_NAME} holds a container of another owner, or of none, and stays" >&2
            return 1
        fi
    done <<< "${listing}"
    for kind in volume network; do
        for filter in "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" "name=${COMPOSE_PROJECT_NAME}_"; do
            if ! listing=$(docker "${kind}" ls --filter "${filter}" --format '{{.Name}} {{.Label "hermes.e2e-owner"}}'); then
                echo "the ${kind}s of the stack ${COMPOSE_PROJECT_NAME} could not be listed, so the stack stays" >&2
                return 1
            fi
            while read -r id owner; do
                [[ -z "${id}" ]] && continue
                [[ "${filter}" == name=* && "${id}" != "${COMPOSE_PROJECT_NAME}_"* ]] && continue
                if [[ "${owner}" != "${E2E_OWNER}" ]]; then
                    echo "the stack ${COMPOSE_PROJECT_NAME} holds a ${kind} of another owner, or of none, and stays" >&2
                    return 1
                fi
            done <<< "${listing}"
        done
    done
}

# stack_exit <status>: the cleanup of the EXIT trap; a removal that fails turns
# a green run red, and a red run keeps its own status
stack_exit() {
    if ! stack_down > /dev/null && [[ "$1" -eq 0 ]]; then
        echo "FAIL  the stack ${COMPOSE_PROJECT_NAME} could not be removed after the run" >&2
        exit 1
    fi
}

# stack_down: removes the stack of COMPOSE with its volumes, when it is this checkout's
stack_down() {
    stack_owned || return 1
    if ! "${COMPOSE[@]}" down --volumes --remove-orphans; then
        echo "the stack ${COMPOSE_PROJECT_NAME} could not be removed" >&2
        return 1
    fi
}
