"""The alert webhook of the gateway: a Grafana alert, signed the way Grafana
signs without a timestamp header (X-Webhook-Signature, the hex HMAC-SHA256 of
the body), reaches the chat as the rendered template, without the agent; every
request that does not carry the secret is refused and delivers nothing."""
import time
import uuid

import httpx

from conftest import (GRAFANA_PAYLOAD, LOGIN_URL, SECRET, WEBHOOK_BASE_URL, grafana_alert, post_alert, read,
                      sign)

TOPIC = "hermes-out"


def test_webhook_listens_on_its_port():
    response = httpx.get(WEBHOOK_BASE_URL + "/health", timeout=30)
    assert response.status_code == 200, response.text
    assert response.json()["platform"] == "webhook"


def test_signed_grafana_alert_reaches_the_chat():
    response = post_alert(GRAFANA_PAYLOAD, {"X-Webhook-Signature": sign(GRAFANA_PAYLOAD)})
    assert response.status_code == 200, response.text
    assert response.json()["status"] == "delivered"
    texts = read(TOPIC, lambda texts: any("[FIRING:2]  (blue)" in text for text in texts))
    delivered = [text for text in texts if "[FIRING:2]  (blue)" in text]
    assert delivered, f"the alert did not reach the chat: {texts}"
    assert delivered[0].startswith("[FIRING:2]  (blue)\n\n**Firing**\n\nLabels:\n - alertname = T2")
    assert delivered[0].endswith(f"\n\nSubscription login: {LOGIN_URL}")


def test_plain_secret_header_is_accepted():
    """Alertmanager signs nothing; it sends the secret in a header of its own,
    X-Gitlab-Token, which hermes compares with the secret."""
    title = f"token-{uuid.uuid4().hex}"
    body = grafana_alert(title)
    response = post_alert(body, {"X-Gitlab-Token": SECRET})
    assert response.status_code == 200, response.text
    texts = read(TOPIC, lambda texts: any(title in text for text in texts))
    assert any(title in text for text in texts), texts


def test_requests_without_the_secret_are_refused_and_deliver_nothing():
    refused = f"refused-{uuid.uuid4().hex}"
    body = grafana_alert(refused)
    timestamp = str(int(time.time()))
    attempts = {
        "no signature": {},
        "signature with another secret": {"X-Webhook-Signature": sign(body, "another-secret")},
        "signature of another body": {"X-Webhook-Signature": sign(GRAFANA_PAYLOAD)},
        "Grafana's signature over timestamp:body": {
            "X-Webhook-Signature": sign(timestamp.encode() + b":" + body), "X-Webhook-Timestamp": timestamp},
        "wrong plain secret": {"X-Gitlab-Token": "another-secret"},
    }
    for name, headers in attempts.items():
        response = post_alert(body, headers)
        assert response.status_code == 401, f"{name}: {response.status_code} {response.text}"
    # a valid alert after the refused ones: the chat receives in the order of
    # the requests, so once it is there, a refused one would be there before it
    after = f"after-{uuid.uuid4().hex}"
    after_body = grafana_alert(after)
    assert post_alert(after_body, {"X-Webhook-Signature": sign(after_body)}).status_code == 200
    texts = read(TOPIC, lambda texts: any(after in text for text in texts))
    assert any(after in text for text in texts), texts
    assert not [text for text in texts if refused in text]


def test_unknown_route_is_not_found():
    response = httpx.post(WEBHOOK_BASE_URL + "/webhooks/elsewhere", content=GRAFANA_PAYLOAD,
                          headers={"X-Webhook-Signature": sign(GRAFANA_PAYLOAD)}, timeout=60)
    assert response.status_code == 404, response.text
