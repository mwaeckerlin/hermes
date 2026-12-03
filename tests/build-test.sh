#!/usr/bin/env bash
# Builds the test image of test/docker-compose.yml under the tag of this
# checkout (tests/stack.sh); it touches no stack.
# Usage: tests/build-test.sh   (after `npm run build:check`)
set -uo pipefail
source "$(dirname "$0")/stack.sh"
cd "${HERMES_ROOT}"
docker compose -f test/docker-compose.yml build
