#!/usr/bin/env bash
# Builds the gateway, dashboard and sandbox images of docker-compose.yml under
# the tags of this checkout (tests/stack.sh, tests/check-images.yml); every test
# stack runs these images. One build of a checkout runs at a time, under the
# lock of the stack hermes-images. The build for the publication stays
# `npm run build`.
# Usage: tests/build-check.sh
set -uo pipefail
source "$(dirname "$0")/stack.sh"
cd "${HERMES_ROOT}"
stack_use hermes-images
docker compose -f docker-compose.yml -f tests/check-images.yml build hermes-gateway hermes-dashboard hermes-sandbox
