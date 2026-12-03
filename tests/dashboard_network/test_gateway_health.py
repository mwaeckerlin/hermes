"""The network of the dashboard: from a container that shares only that
network with the gateway, as the dashboard shares dashboard-gateway, the
health check of the gateway's API server answers at GATEWAY_HEALTH_URL, the
address the dashboard asks for the state of the gateway.

The dashboard asks /health/detailed with the gateway's API_SERVER_KEY first
and falls back to the public /health (hermes_cli/web_server_gateway.py,
_probe_gateway_health); both paths answer here.

tests/run-alert.sh runs this in the service alert-dashboard-probe, which
stands on the network alert-dashboard alone, with the key of the gateway's
data volume in GATEWAY_API_SERVER_KEY.
"""
import os

import httpx

GATEWAY_HEALTH_URL = os.environ["GATEWAY_HEALTH_URL"].rstrip("/")
GATEWAY_API_SERVER_KEY = os.environ["GATEWAY_API_SERVER_KEY"]


def test_dashboard_reaches_the_gateway_health():
    response = httpx.get(f"{GATEWAY_HEALTH_URL}/health", timeout=30)
    assert response.status_code == 200, response.text
    assert response.json().get("status") == "ok", response.text


def test_detailed_health_answers_with_the_gateway_key():
    assert GATEWAY_API_SERVER_KEY, "tests/run-alert.sh found no API_SERVER_KEY in the gateway's data volume"
    response = httpx.get(f"{GATEWAY_HEALTH_URL}/health/detailed", timeout=30,
                         headers={"Authorization": f"Bearer {GATEWAY_API_SERVER_KEY}"})
    assert response.status_code == 200, response.text
    detailed = response.json()
    assert detailed.get("platform") == "hermes-agent", detailed
    assert "gateway_state" in detailed, detailed


def test_detailed_health_refuses_without_the_key():
    response = httpx.get(f"{GATEWAY_HEALTH_URL}/health/detailed", timeout=30)
    assert response.status_code == 401, response.text
