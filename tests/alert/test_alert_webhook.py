"""The alert webhook of the gateway: a Grafana alert that carries the shared
secret in the header X-Gitlab-Token, as Grafana's contact point sends it as an
extra header, reaches the chat as the rendered template, without the agent.
Every request without the secret is refused and delivers nothing; Hermes
answers it as it answers an unknown route, so a wrong secret does not reveal
the route. The body-only HMAC of X-Webhook-Signature, which Grafana sends
without a timestamp header, is refused as well: Hermes rejects it as
replayable."""
import time
import uuid

import httpx

from conftest import (AUTH, GRAFANA_PAYLOAD, LOGIN_URL, SECRET, WEBHOOK_BASE_URL, grafana_alert, post_alert, read,
                      sign)

TOPIC = "hermes-out"


def test_webhook_listens_on_its_port():
    response = httpx.get(WEBHOOK_BASE_URL + "/health", timeout=30)
    assert response.status_code == 200, response.text
    assert response.json()["platform"] == "webhook"


def test_grafana_alert_with_the_secret_reaches_the_chat():
    response = post_alert(GRAFANA_PAYLOAD, AUTH)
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
        "no secret": {},
        "wrong secret": {"X-Gitlab-Token": "another-secret"},
        "body-only HMAC with the secret": {"X-Webhook-Signature": sign(body)},
        "body-only HMAC with another secret": {"X-Webhook-Signature": sign(body, "another-secret")},
        "Grafana's signature over timestamp:body": {
            "X-Webhook-Signature": sign(timestamp.encode() + b":" + body), "X-Webhook-Timestamp": timestamp},
    }
    for name, headers in attempts.items():
        response = post_alert(body, headers)
        assert response.status_code == 404, f"{name}: {response.status_code} {response.text}"
        assert response.json() == {"error": "Unknown route: grafana"}, f"{name}: {response.text}"
    # a valid alert after the refused ones: the chat receives in the order of
    # the requests, so once it is there, a refused one would be there before it
    after = f"after-{uuid.uuid4().hex}"
    assert post_alert(grafana_alert(after), AUTH).status_code == 200
    texts = read(TOPIC, lambda texts: any(after in text for text in texts))
    assert any(after in text for text in texts), texts
    assert not [text for text in texts if refused in text]


def test_unknown_route_is_not_found():
    response = httpx.post(WEBHOOK_BASE_URL + "/webhooks/elsewhere", content=GRAFANA_PAYLOAD,
                          headers={"Content-Type": "application/json", **AUTH}, timeout=60)
    assert response.status_code == 404, response.text
