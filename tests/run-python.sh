#!/usr/bin/env bash
# The tests without a network (test/docker-compose.yml, service python-tests),
# in the stack hermes-test of this checkout (tests/stack.sh).
# Usage: tests/run-python.sh   (after `npm run build:test`)
set -uo pipefail
source "$(dirname "$0")/stack.sh"
cd "${HERMES_ROOT}"
stack_use hermes-test
docker compose -f test/docker-compose.yml run --rm python-tests
