#!/usr/bin/env bash
# Builds the gateway, dashboard and sandbox images of docker-compose.yml under
# the tags of this checkout (tests/stack.sh, tests/check-images.yml); every test
# stack runs these images. One build of a checkout runs at a time, under the
# lock of the stack hermes-images. The build for the publication stays
# `npm run build`.
#
# With HERMES_PRODUCT_IMAGES set to an image name such as mwaeckerlin/hermes,
# as the range scripts of package.json set it for the test jobs of the
# pipeline, nothing is built: the images <name>:gateway, <name>:dashboard and
# <name>:sandbox, which the pipeline's build job pushed and the test job
# pulled, get the pulled-tags of this checkout (tests/stack.sh), so every test
# runs the published images as they are. A missing image stops the run with
# its name.
# Usage: tests/build-check.sh
set -uo pipefail
source "$(dirname "$0")/stack.sh"
cd "${HERMES_ROOT}"
stack_use hermes-images
if [[ -z "${HERMES_PRODUCT_IMAGES:-}" ]]; then
    docker compose -f docker-compose.yml -f tests/check-images.yml build hermes-gateway hermes-dashboard hermes-sandbox
    exit
fi
for pair in "gateway=${HERMES_GATEWAY_IMAGE}" "dashboard=${HERMES_DASHBOARD_IMAGE}" "sandbox=${HERMES_SANDBOX_IMAGE}"; do
    source_image="${HERMES_PRODUCT_IMAGES}:${pair%%=*}"
    if ! docker image inspect "${source_image}" > /dev/null 2>&1; then
        echo "FAIL  the image ${source_image} is not on this machine; the test jobs of the pipeline pull it, and locally \`npm run build\` builds it" >&2
        exit 1
    fi
    docker tag "${source_image}" "${pair#*=}" || exit 1
    echo "  ${source_image} is tested as ${pair#*=}"
done
