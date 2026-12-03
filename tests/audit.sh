#!/usr/bin/env bash
# Audit of the Python packages of the browser suite of tests/base-path with
# pip-audit in a throwaway container (tests/audit/docker-compose.yml):
# tests/base-path/browser/requirements.txt, as pip resolves it at the time of
# the audit. build/audit/ keeps the complete JSON report, the messages and the
# exit status. The stack is removed in every case.
# Usage: npm run test:audit
set -uo pipefail
cd "$(dirname "$0")/.."
source tests/stack.sh
stack_use hermes-audit
COMPOSE=(docker compose -f tests/audit/docker-compose.yml)
OUT=build/audit
stack_down || exit 1
trap 'stack_exit $?' EXIT

mkdir -p "${OUT}"
rm -f "${OUT}"/*.json "${OUT}"/*.log "${OUT}"/*.status
echo "==> Audit: pip-audit over tests/base-path/browser/requirements.txt"
if ! "${COMPOSE[@]}" build --quiet pip-audit > /dev/null; then
    echo "==> Audit results: the audit image could not be built"
    exit 1
fi
"${COMPOSE[@]}" run --rm --no-deps -T pip-audit > "${OUT}/browser.json" 2> "${OUT}/browser.log"
STATUS=$?
echo "${STATUS}" > "${OUT}/browser.status"
# pip-audit ends with 1 where it found a vulnerability; a report counts only when it is JSON
if ! jq -e '.dependencies | type == "array"' "${OUT}/browser.json" > /dev/null 2>&1; then
    echo "  FAIL  browser: no report, pip-audit ended with ${STATUS}: $(tail -c 400 "${OUT}/browser.log")"
    exit 1
elif [[ ${STATUS} -ne 0 ]]; then
    echo "  FAIL  browser: $(jq -r '[.dependencies[] | select(.vulns | length > 0) | "\(.name) \(.version): \([.vulns[].id] | join(","))"] | join("; ")' "${OUT}/browser.json")"
    exit 1
fi
# a package pip-audit skipped, such as one it could not find, was not audited
if ! SKIPPED=$(jq -r '[.dependencies[] | select(has("skip_reason")) | "\(.name): \(.skip_reason)"] | join("; ")' "${OUT}/browser.json"); then
    echo "  FAIL  browser: the report could not be read"
    exit 1
elif [[ -n "${SKIPPED}" ]]; then
    echo "  FAIL  browser: not audited: ${SKIPPED}"
    exit 1
fi
echo "  PASS  browser: $(jq '.dependencies | length' "${OUT}/browser.json") packages without a known vulnerability"
echo "==> Audit results in ${OUT}/"
