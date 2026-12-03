"""The real alert senders reach the chat: Grafana's contact point test, which
signs the body with the secret (X-Webhook-Signature), posts to the route of
alert-gateway, and Alertmanager, which sends the secret in X-Gitlab-Token
from the file of the Docker secret, posts to the route of
alert-gateway-other; a contact point with another secret is refused."""
import os
import time
import uuid

import httpx

from conftest import SECRET, read

GRAFANA_URL = os.environ["GRAFANA_URL"].rstrip("/")
GRAFANA_AUTH = ("admin", os.environ["ALERT_GRAFANA_PASSWORD"])
ALERTMANAGER_URL = os.environ["ALERTMANAGER_URL"].rstrip("/")
GATEWAY_ROUTE = "http://alert-gateway:8644/webhooks/grafana"
# the contact point test of Grafana, the call its own form makes: a webhook
# integration on the placeholder receiver "-" of organisation 1
GRAFANA_TEST_URL = GRAFANA_URL + "/apis/notifications.alerting.grafana.app/v1beta1/namespaces/default/receivers/-/test"


def wait_for(url, auth=None):
    """the server answers its health check; Grafana takes some seconds after its
    container starts, and a loaded machine more, so the check is repeated for
    at most 300 seconds"""
    deadline = time.monotonic() + 300
    while True:
        try:
            if httpx.get(url, auth=auth, timeout=10).status_code == 200:
                return
        except httpx.HTTPError:
            pass
        assert time.monotonic() < deadline, f"{url} did not answer within 300 seconds"
        time.sleep(2)


def grafana_test(secret, name):
    wait_for(GRAFANA_URL + "/api/health")
    return httpx.post(GRAFANA_TEST_URL, auth=GRAFANA_AUTH, timeout=60, json={
        "integration": {
            "type": "webhook",
            "settings": {"url": GATEWAY_ROUTE, "httpMethod": "POST",
                         "hmacConfig": {"secret": secret, "header": "X-Webhook-Signature", "timestampHeader": ""}},
            "disableResolveMessage": True,
        },
        "alert": {"labels": {"alertname": name}, "annotations": {"summary": "the real Grafana reached the chat"}},
    })


def test_grafana_contact_point_reaches_the_chat():
    name = "GrafanaReal" + uuid.uuid4().hex[:8]
    response = grafana_test(SECRET, name)
    assert response.status_code == 200, response.text
    assert response.json().get("status") == "success", response.text
    texts = read("hermes-out", lambda texts: any(name in text for text in texts))
    assert any(name in text for text in texts), texts[-5:]


def test_grafana_contact_point_with_another_secret_is_refused():
    response = grafana_test("another-secret", "GrafanaWrong" + uuid.uuid4().hex[:8])
    assert response.json().get("status") == "failure", (response.status_code, response.text)
    assert "401" in response.json().get("error", ""), response.text


def test_alertmanager_alert_reaches_the_chat():
    wait_for(ALERTMANAGER_URL + "/-/ready")
    name = "AlertmanagerReal" + uuid.uuid4().hex[:8]
    response = httpx.post(ALERTMANAGER_URL + "/api/v2/alerts", timeout=30, json=[{
        "labels": {"alertname": name, "severity": "warning"},
        "annotations": {"summary": "the real Alertmanager reached the chat"},
    }])
    assert response.status_code == 200, response.text
    expected = f"firing: {name} the real Alertmanager reached the chat"
    texts = read("other-out", lambda texts: expected in texts)
    assert expected in texts, texts[-5:]
