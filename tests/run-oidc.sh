#!/usr/bin/env bash
# OIDC sign-in end to end (tests/oidc/docker-compose.yml): Authentik over plain
# http as the identity provider, the built dashboard image below
# HERMES_BASE_PATH=/hermes behind Traefik, with
# HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true, the client id and secret as
# Docker secrets and the password login of a basic-auth user beside them.
# Chromium and Firefox open /hermes/, land at Authentik, sign in there and come
# back into the dashboard with no form of its own; the password login is off,
# and a callback with a wrong state, without the state cookie or with a code
# Authentik did not issue is refused. Without the setting, or with it false or
# malformed, the dashboard refuses the http issuer and does not start; a
# malformed setting stops the start beside an https issuer as well. With the
# sign-in at Authentik alone, without any basic-auth setting, a signed-in
# browser stays signed in after the dashboard container is recreated. With
# Authentik below /auth on the host of the dashboard, behind one Traefik that
# routes /auth and /hermes as production does, the sign-in goes to Authentik
# below /auth and reaches the dashboard. Authentik runs from the image of its
# newest release (tests/oidc/authentik-release.py).
#
# Usage: tests/run-oidc.sh [same-host]   (after `npm run build:check`)
#   same-host   only the case of Authentik on the host of the dashboard

set -uo pipefail
source "$(dirname "$0")/stack.sh"
stack_use hermes-oidc
cd "$(dirname "$0")/oidc"

# every secret of the stack, generated for this run only and handed to the
# containers as Docker secrets or blueprint variables; a failed generation
# stops the run before anything starts with an empty secret
for name in OIDC_AUTHENTIK_SECRET_KEY OIDC_AUTHENTIK_DB_PASSWORD AUTHENTIK_BOOTSTRAP_PASSWORD \
    OIDC_CLIENT_SECRET OIDC_USER_PASSWORD OIDC_BASIC_PASSWORD OIDC_BASIC_SECRET; do
    value=$(openssl rand -hex 32) && [[ -n "${value}" ]] || { echo "openssl could not generate ${name}" >&2; exit 1; }
    export "${name}=${value}"
done
unset value
export OIDC_CLIENT_ID="hermes"
COMPOSE=(docker compose -f docker-compose.yml)
LOGS=(logs --tail 120 dashboard dashboard-oidc-only dashboard-same-host proxy proxy-same-host authentik
    authentik-below-auth authentik-worker)
FAIL=0
ONLY="${1:-}"
if [[ -n "${ONLY}" && "${ONLY}" != same-host ]]; then
    echo "tests/run-oidc.sh: unknown case '${ONLY}'; the only one is same-host" >&2
    exit 2
fi

# the compose file requires the variable; the removal before the lookup builds nothing
export AUTHENTIK_VERSION=""
stack_down > /dev/null || exit 1
trap 'stack_exit $?' EXIT

# the image of the newest Authentik release, as the deployment takes it; the
# run stops when GitHub does not name it, or when ghcr.io does not carry the
# image of that release yet
AUTHENTIK_VERSION=$(python3 authentik-release.py) || exit 1
echo "==> Sign-in at Authentik ${AUTHENTIK_VERSION}"
if ! "${COMPOSE[@]}" build authentik; then
    echo "FAIL  ghcr.io/goauthentik/server:${AUTHENTIK_VERSION}, the image of the newest Authentik release, could not be built; right after a release GitHub can name it before ghcr.io carries it" >&2
    exit 1
fi
"${COMPOSE[@]}" build proxy proxy-same-host browser || exit 1

# the browser suite waits for Authentik's discovery and the dashboard itself
# (STARTUP_BOUND in tests/oidc/browser/conftest.py); timeout bounds a hang.
# pytest warns that pytest-playwright defines its session fixture base_url as
# a method of its plugin class; that warning concerns the plugin's own code
# and is ignored, and every other warning still fails the run
PYTEST=(pytest -v --tb=short -W error
    -W "ignore:Session-scoped fixtures defined as instance methods are deprecated:pytest.PytestRemovedIn10Warning"
    -p no:cacheprovider --browser chromium --browser firefox)

# the deployment with the sign-in at Authentik alone, with no basic-auth user,
# password or secret, takes the place of dashboard; a browser signs in, the
# container is recreated, and the same browser state still opens the dashboard
BROWSER_TEST=(timeout 900 "${COMPOSE[@]}" run --rm browser "${PYTEST[@]}")
restart_case() {
    local before after
    "${COMPOSE[@]}" stop dashboard || return 1
    "${COMPOSE[@]}" up -d dashboard-oidc-only || return 1
    before=$("${COMPOSE[@]}" ps -q dashboard-oidc-only) || return 1
    "${BROWSER_TEST[@]}" test_oidc_restart.py::test_sign_in_before_the_restart || return 1
    "${COMPOSE[@]}" up -d --force-recreate dashboard-oidc-only || return 1
    after=$("${COMPOSE[@]}" ps -q dashboard-oidc-only) || return 1
    if [[ -z "${before}" || -z "${after}" || "${before}" == "${after}" ]]; then
        echo "the dashboard container was not recreated: before '${before}', after '${after}'"
        return 1
    fi
    "${BROWSER_TEST[@]}" test_oidc_restart.py::test_session_survives_the_restart
}

if [[ -z "${ONLY}" ]]; then
    if ! "${COMPOSE[@]}" up -d authentik-db authentik authentik-worker dashboard proxy; then
        "${COMPOSE[@]}" "${LOGS[@]}"
        exit 1
    fi
    timeout 2400 "${COMPOSE[@]}" run --rm browser "${PYTEST[@]}" test_oidc.py || FAIL=1

    # without the setting the https-only default of upstream holds: the http
    # issuer is refused, the password login stays off, and with no sign-in left
    # the dashboard does not start; a malformed value stops the start as well,
    # also beside an https issuer, which the dashboard reaches before any request.
    # Each case requires the line that turns the password login off, so the start
    # stops because of the refused sign-in and not for a missing password
    while IFS='|' read -r name value issuer expected; do
        ARGS=()
        [[ -n "${value}" ]] && ARGS+=(-e "HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=${value}")
        [[ -n "${issuer}" ]] && ARGS+=(-e "HERMES_DASHBOARD_OIDC_ISSUER=${issuer}")
        OUTPUT=$(timeout 180 "${COMPOSE[@]}" run --rm --no-deps "${ARGS[@]}" dashboard-https-only 2>&1 < /dev/null)
        CODE=$?
        if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] \
            && grep -qF "${expected}" <<< "${OUTPUT}" \
            && grep -qF "hermes-dashboard: self-hosted OIDC is configured, so the password login stays off" <<< "${OUTPUT}" \
            && grep -qF "no auth providers are registered" <<< "${OUTPUT}"; then
            echo "  PASS  ${name}"
        else
            echo "  FAIL  ${name}: code ${CODE}:"
            tail -n 40 <<< "${OUTPUT}"
            FAIL=1
        fi
    done << 'VALUES'
http_issuer_is_refused_without_the_setting|||hermes-dashboard: the OIDC issuer http://authentik:9000/application/o/hermes is refused
http_issuer_is_refused_with_the_setting_false|false||hermes-dashboard: the OIDC issuer http://authentik:9000/application/o/hermes is refused
http_issuer_is_refused_with_a_malformed_setting|maybe||hermes-dashboard: configuration error: HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER is 'maybe'; it must be true or false
malformed_setting_stops_an_https_issuer|maybe|https://authentik.invalid/application/o/hermes/|hermes-dashboard: configuration error: HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER is 'maybe'; it must be true or false
VALUES

    if restart_case; then
        echo "  PASS  sign_in_outlasts_a_restart_without_a_basic_auth_secret"
    else
        echo "  FAIL  sign_in_outlasts_a_restart_without_a_basic_auth_secret"
        FAIL=1
    fi
    "${COMPOSE[@]}" stop dashboard-oidc-only > /dev/null 2>&1
fi

# production on one host: a second server of the same Authentik, on its
# database, below /auth, and a dashboard whose issuer lies below /auth on that
# host, both behind one Traefik; the worker applies the blueprint, also when
# this case runs alone
if "${COMPOSE[@]}" up -d authentik-db authentik-worker authentik-below-auth dashboard-same-host proxy-same-host; then
    timeout 1800 "${COMPOSE[@]}" run --rm browser-same-host "${PYTEST[@]}" test_oidc_same_host.py || FAIL=1
else
    echo "  FAIL  same_host_stack_starts"
    FAIL=1
fi

if [[ ${FAIL} -ne 0 ]]; then
    "${COMPOSE[@]}" "${LOGS[@]}"
    exit 1
fi
echo "==> Sign-in at Authentik: green"
