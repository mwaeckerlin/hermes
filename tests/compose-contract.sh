#!/usr/bin/env bash
# Compose contract: the deployment wiring the stack promises.
#
#   - the compose file renders
#   - only mwaeckerlin images are deployed (base-image policy; the foreign
#     root-daemon docker:dind was replaced by rootless dockindock)
#   - the dind service is mwaeckerlin/dockindock, its TCP port matches the
#     sandbox's DOCKER_HOST, and storage sits on the real data path
#   - exactly the dind service is privileged, nothing else
#   - every published port takes its host address from BIND_ADDRESS: the
#     loopback address 127.0.0.1 while BIND_ADDRESS is unset or empty, that
#     one address when it is set, `[::1]` and `0.0.0.0` included
#   - gateway, dashboard and sandbox run with no-new-privileges, the sandbox
#     with a limit of 256 processes
#
# Usage: tests/compose-contract.sh

set -uo pipefail
cd "$(dirname "$0")/.."

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

echo "==> Compose contract: hermes stack wiring"

if ! CONFIG=$(docker compose config 2>/dev/null); then
    _fail "compose_renders" "docker compose config failed"
else
    _pass "compose_renders"

    FOREIGN=$(echo "${CONFIG}" | grep -E '^\s+image: ' | grep -v 'mwaeckerlin/')
    if [[ -z "${FOREIGN}" ]]; then
        _pass "only_mwaeckerlin_images"
    else
        _fail "only_mwaeckerlin_images" "foreign deployment images: ${FOREIGN}"
    fi

    # a here-string, never `echo | grep -q`: grep -q ends at the first match,
    # echo dies on the closed pipe, and pipefail turns the match into a failure
    if grep -q 'image: mwaeckerlin/dockindock' <<< "${CONFIG}"; then
        _pass "dind_is_rootless_dockindock"
    else
        _fail "dind_is_rootless_dockindock" "dind service does not use mwaeckerlin/dockindock"
    fi

    if grep -q 'DOCKER_HOST: tcp://hermes-dind:2375' <<< "${CONFIG}" \
        && grep -q 'DOCKER_TCP_PORT: "2375"' <<< "${CONFIG}"; then
        _pass "docker_host_port_wired"
    else
        _fail "docker_host_port_wired" "sandbox DOCKER_HOST and dind DOCKER_TCP_PORT do not match"
    fi

    if grep -q 'target: /docker-data' <<< "${CONFIG}"; then
        _pass "dind_volume_on_data_root"
    else
        _fail "dind_volume_on_data_root" "dind volume not mounted on /docker-data"
    fi

    PRIV=$(echo "${CONFIG}" | grep -c 'privileged: true')
    if [[ "${PRIV}" == "1" ]]; then
        _pass "only_dind_privileged"
    else
        _fail "only_dind_privileged" "expected exactly 1 privileged service, found ${PRIV}"
    fi

    if grep -q 'FROM mwaeckerlin/sandbox-base' Dockerfile.sandbox; then
        _pass "sandbox_from_shared_base"
    else
        _fail "sandbox_from_shared_base" "Dockerfile.sandbox does not build on mwaeckerlin/sandbox-base"
    fi

    if grep -q 'COPY --from=mcp_github_skills' Dockerfile.sandbox \
        && grep -q 'ADD files/SKILL.md' Dockerfile.sandbox; then
        _pass "skills_copied"
    else
        _fail "skills_copied" "skills not installed into the sandbox"
    fi

    # OpenCode in the sandbox reaches its gateway, which alone holds the keys
    OPENCODE=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
sandbox, gateway = services["hermes-sandbox"], services.get("hermes-opencode-gateway", {})
shared = set(sandbox.get("networks") or {}) & set(gateway.get("networks") or {})
keys = [k for k in (sandbox.get("environment") or {}) if "KEY" in k and "SSH" not in k]
print(sandbox["environment"].get("OPENCODE_GATEWAY_URL"), gateway.get("image"), ",".join(sorted(shared)), ",".join(keys) or "-")')
    if [[ "${OPENCODE}" == "http://hermes-opencode-gateway:8080 mwaeckerlin/opencode:gateway sandbox-opencode-gateway -" ]]; then
        _pass "local_opencode_through_its_gateway"
    else
        _fail "local_opencode_through_its_gateway" "gateway URL, gateway image, shared network, keys in the sandbox: ${OPENCODE}"
    fi

    if ! grep -q 'mwaeckerlin/opencode:sandbox' Dockerfile.sandbox; then
        _pass "opencode_from_sandbox_base"
    else
        _fail "opencode_from_sandbox_base" "Dockerfile.sandbox still takes OpenCode from mwaeckerlin/opencode:sandbox"
    fi

    if grep -q 'mwaeckerlin/allow-write-access' <<< "${CONFIG}"; then
        _pass "ownership_bootstrap_present"
    else
        _fail "ownership_bootstrap_present" "allow-write-access service missing"
    fi

    # mwaeckerlin/allow-write-access reads RUN_USER and RUN_GROUP and nothing else
    OWNER_ENV=$(docker compose config --format json | python3 -c '
import json, sys
env = json.load(sys.stdin)["services"]["allow-write-access"].get("environment") or {}
print(" ".join(f"{k}={v}" for k, v in sorted(env.items())))')
    if [[ "${OWNER_ENV}" == "RUN_GROUP=somebody RUN_USER=somebody" ]]; then
        _pass "ownership_bootstrap_user_read"
    else
        _fail "ownership_bootstrap_user_read" "allow-write-access environment is '${OWNER_ENV}', expected RUN_USER and RUN_GROUP only"
    fi

    BASE_PATH=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join(sorted(n for n, s in services.items() if "HERMES_BASE_PATH" in (s.get("environment") or {}))))')
    if [[ "${BASE_PATH}" == "hermes-dashboard" ]]; then
        _pass "dashboard_base_path_passed"
    else
        _fail "dashboard_base_path_passed" "HERMES_BASE_PATH reaches '${BASE_PATH}', expected the dashboard alone"
    fi

    # the sign-in at an OpenID Connect identity provider: every setting reaches
    # the dashboard alone, and the client secret reaches no environment, where
    # docker inspect would show it: it comes as a Docker secret
    OIDC=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
names = ("ISSUER", "CLIENT_ID", "CLIENT_SECRET", "SCOPES", "ALLOW_HTTP_ISSUER")
for name in names:
    reached = sorted(n for n, s in services.items() if "HERMES_DASHBOARD_OIDC_" + name in (s.get("environment") or {}))
    print(name + "=" + ",".join(reached))')
    EXPECTED_OIDC=$(printf '%s\n' ISSUER=hermes-dashboard CLIENT_ID=hermes-dashboard CLIENT_SECRET= SCOPES=hermes-dashboard ALLOW_HTTP_ISSUER=hermes-dashboard)
    if [[ "${OIDC}" == "${EXPECTED_OIDC}" ]]; then
        _pass "dashboard_oidc_settings_passed"
    else
        _fail "dashboard_oidc_settings_passed" "the OIDC settings reach '${OIDC//$'\n'/ }', expected the dashboard alone and the client secret nowhere"
    fi

    LOGIN_URL=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join(sorted(n for n, s in services.items() if "LITELLM_SUBSCRIPTION_LOGIN_URL" in (s.get("environment") or {}))))')
    if [[ "${LOGIN_URL}" == "hermes-dashboard hermes-gateway" ]]; then
        _pass "subscription_login_url_passed"
    else
        _fail "subscription_login_url_passed" "LITELLM_SUBSCRIPTION_LOGIN_URL reaches '${LOGIN_URL}', expected the dashboard and the gateway"
    fi

    # the alert webhook: its settings and its secret reach the gateway alone,
    # the network of the alert sender joins the gateway alone, port 8644 is
    # published nowhere
    WEBHOOK=$(docker compose config --format json | python3 -c '
import json, sys
config = json.load(sys.stdin)
services = config["services"]
settings = sorted(n for n, s in services.items()
                  if any(k.startswith("HERMES_WEBHOOK_") or k == "WEBHOOK_SECRET" for k in (s.get("environment") or {})))
members = sorted(n for n, s in services.items() if "grafana-gateway" in (s.get("networks") or {}))
published = sorted(n for n, s in services.items() for p in (s.get("ports") or []) if str(p.get("target")) == "8644")
print(",".join(settings), ",".join(members), ",".join(published) or "-")')
    if [[ "${WEBHOOK}" == "hermes-gateway hermes-gateway -" ]]; then
        _pass "alert_webhook_on_its_own_network"
    else
        _fail "alert_webhook_on_its_own_network" "settings on, network members, 8644 published by: ${WEBHOOK}"
    fi

    # the API server listens on the address of HERMES_API_SERVER_ALIAS, a name
    # the gateway carries on dashboard-gateway and on no other network, and
    # the dashboard asks the gateway there
    API_SERVER=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
gateway = services["hermes-gateway"]
alias = (gateway.get("environment") or {}).get("HERMES_API_SERVER_ALIAS") or "-"
carried = sorted(network for network, settings in (gateway.get("networks") or {}).items()
                 if alias in ((settings or {}).get("aliases") or []))
health = (services["hermes-dashboard"].get("environment") or {}).get("GATEWAY_HEALTH_URL") or "-"
print(alias, ",".join(carried) or "-", health)')
    if [[ "${API_SERVER}" == "hermes-gateway-api dashboard-gateway http://hermes-gateway:8642" ]]; then
        _pass "api_server_on_the_dashboard_network"
    else
        _fail "api_server_on_the_dashboard_network" "alias, its networks, the dashboard's GATEWAY_HEALTH_URL: ${API_SERVER}"
    fi

    # gateway, dashboard and sandbox gain no privilege through a setuid binary,
    # and the sandbox runs at most 256 processes
    HARDENING=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join(sorted(n for n in ("hermes-gateway", "hermes-dashboard", "hermes-sandbox")
                      if "no-new-privileges:true" in (services[n].get("security_opt") or []))),
      services["hermes-sandbox"].get("pids_limit"))')
    if [[ "${HARDENING}" == "hermes-dashboard hermes-gateway hermes-sandbox 256" ]]; then
        _pass "no_new_privileges_and_sandbox_pids_limit"
    else
        _fail "no_new_privileges_and_sandbox_pids_limit" "services with no-new-privileges, pids_limit of the sandbox: ${HARDENING}"
    fi

    if grep -q '9119' <<< "${CONFIG}"; then
        _pass "dashboard_port_published"
    else
        _fail "dashboard_port_published" "dashboard port 9119 not published"
    fi

    # the shared workflow publishes what `npm run deploy` pushes: every
    # service that builds an image must be named there, and nothing else
    BUILT=$(docker compose config --format json | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
print(" ".join(sorted(n for n, s in services.items() if "build" in s and s.get("image"))))')
    DEPLOYED=$(python3 -c '
import json
words = json.load(open("package.json"))["scripts"].get("deploy", "").split()
print(" ".join(sorted(words[words.index("push") + 1:])) if words[:3] == ["docker", "compose", "push"] else "")')
    if [[ -n "${BUILT}" && "${BUILT}" == "${DEPLOYED}" ]]; then
        _pass "deploy_pushes_every_built_image"
    else
        _fail "deploy_pushes_every_built_image" "built: '${BUILT}', deploy pushes: '${DEPLOYED}'"
    fi

    if grep -q 'uses: mwaeckerlin/scratch/.github/workflows/docker-image.yml@master' .github/workflows/docker.yml \
        && grep -q 'secrets: inherit' .github/workflows/docker.yml; then
        _pass "workflow_calls_shared_build"
    else
        _fail "workflow_calls_shared_build" ".github/workflows/docker.yml does not call the shared docker-image workflow"
    fi
fi

# prints the entries of every `ports:` list of the YAML text on stdin
_ports() {
    awk '
        /^[[:space:]]*ports:[[:space:]]*$/ { match($0, /^[[:space:]]*/); indent = RLENGTH; inside = 1; next }
        inside && /^[[:space:]]*#/ { next }
        inside && /^[[:space:]]*-/ { match($0, /^[[:space:]]*/); if (RLENGTH > indent) { sub(/^[[:space:]]*-[[:space:]]*/, ""); print; next } }
        inside && /^[[:space:]]*$/ { next }
        { inside = 0 }
    '
}

FORM='${BIND_ADDRESS:-127.0.0.1}:'
COMPOSE=docker-compose.yml

# prints the entries that do not start with the form, quotes removed
_other_form() {
    local entry
    while IFS= read -r entry; do
        entry="${entry#[\"\']}"
        [[ "${entry}" == "${FORM}"* ]] || echo "${entry}"
    done
}

PORTS=$(_ports < "${COMPOSE}")
OPEN=$(_other_form <<< "${PORTS}")
if [[ -z "${PORTS}" ]]; then
    _fail "docker-compose_ports_bind_address" "no published port found in ${COMPOSE}"
elif [[ -n "${OPEN}" ]]; then
    _fail "docker-compose_ports_bind_address" "published without ${FORM}: $(echo ${OPEN})"
else
    _pass "docker-compose_ports_bind_address"
fi

# _rendered <host address> <command…>: counts the published ports, the host
# addresses, and the host addresses equal to <host address> that `docker
# compose config` renders; the rendered text is never printed, and the empty
# env file keeps a .env of the repository out of it
EMPTY_ENV=$(mktemp)
trap 'rm -f "${EMPTY_ENV}"' EXIT
_rendered() {
    local address="${1//./\\.}" rendered
    shift
    if ! rendered=$("$@" docker compose --env-file "${EMPTY_ENV}" -f "${COMPOSE}" config --format json 2> /dev/null); then
        echo "render-failed"
        return
    fi
    echo "$(grep -o '"published"' <<< "${rendered}" | wc -l) $(grep -o '"host_ip"' <<< "${rendered}" | wc -l) $(grep -o "\"host_ip\": *\"${address}\"" <<< "${rendered}" | wc -l)"
}

# unset and empty alike: every port on the loopback address of the host
read -r published host_ips loopback <<< "$(_rendered 127.0.0.1 env -u BIND_ADDRESS)"
read -r published_empty host_ips_empty loopback_empty <<< "$(_rendered 127.0.0.1 env BIND_ADDRESS=)"
if [[ "${published}" == render-failed || "${published_empty}" == render-failed ]]; then
    _fail "docker-compose_rendered_loopback_by_default" "docker compose config failed on ${COMPOSE}"
elif [[ "${published}" -gt 0 && "${host_ips}" -eq "${published}" && "${loopback}" -eq "${published}" \
        && "${published_empty}" -eq "${published}" && "${loopback_empty}" -eq "${published}" ]]; then
    _pass "docker-compose_rendered_loopback_by_default"
else
    _fail "docker-compose_rendered_loopback_by_default" "unset: ${published} ports, ${loopback} on 127.0.0.1; empty: ${published_empty} ports, ${loopback_empty} on 127.0.0.1"
fi

# an IPv4 address, the IPv6 loopback in the brackets of a port mapping, which
# compose renders without them, and every IPv4 address of the host
for entry in "192.0.2.10 192.0.2.10 bind_address" "[::1] ::1 bind_address_ipv6_loopback" "0.0.0.0 0.0.0.0 bind_address_every_ipv4"; do
    read -r address host_ip name <<< "${entry}"
    read -r published_set host_ips_set matching <<< "$(_rendered "${host_ip}" env "BIND_ADDRESS=${address}")"
    if [[ "${published_set}" == render-failed ]]; then
        _fail "docker-compose_rendered_${name}" "docker compose config failed on ${COMPOSE}"
    elif [[ "${published_set}" -gt 0 && "${host_ips_set}" -eq "${published_set}" && "${matching}" -eq "${published_set}" ]]; then
        _pass "docker-compose_rendered_${name}"
    else
        _fail "docker-compose_rendered_${name}" "${published_set} ports, ${matching} of them on ${host_ip}"
    fi
done

# compose warns about every variable it substitutes without a value, and a
# warning is a failure; the port form gives BIND_ADDRESS a default
WARNINGS=$(env -u BIND_ADDRESS docker compose --env-file "${EMPTY_ENV}" -f "${COMPOSE}" config --format json 2>&1 > /dev/null)
if [[ -z "${WARNINGS}" ]]; then
    _pass "docker-compose_renders_without_warning"
else
    _fail "docker-compose_renders_without_warning" "${WARNINGS}"
fi

# the detection itself: a bare entry and an entry that publishes on every
# address while BIND_ADDRESS is unset must both be found, the form passes
if [[ "$(printf 'services:\n  x:\n    ports:\n      - 8080:8080\n      - "${BIND_ADDRESS:-127.0.0.1}:8443:8443"\n      - "${BIND_ADDRESS:+${BIND_ADDRESS:-}:}80:8080"\n' | _ports | _other_form | wc -l)" -eq 2 ]]; then
    _pass "selftest_fixed_address_detected"
else
    _fail "selftest_fixed_address_detected" "an entry without ${FORM} was not found, or the form itself was"
fi

echo ""
echo "==> Compose contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
