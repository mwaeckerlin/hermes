"""Shared settings of the alert suite: addresses, the webhook secret, the ntfy
topics the gateways talk on, and how the suite reads and signs.

tests/run-alert.sh starts the suite once both gateways subscribed to their
ntfy topics and the webhook listens, so nothing here waits for a start.
"""
import hashlib
import hmac
import json
import os
import time
from pathlib import Path

import httpx

NTFY_URL = os.environ["NTFY_URL"].rstrip("/")
LITELLM_URL = os.environ["LITELLM_URL"].rstrip("/")
WEBHOOK_BASE_URL = os.environ["WEBHOOK_BASE_URL"].rstrip("/")
WEBHOOK_URL = WEBHOOK_BASE_URL + "/webhooks/grafana"
SECRET = os.environ["ALERT_WEBHOOK_SECRET"]
# the shared secret as Grafana and Alertmanager send it, in a header of its own
AUTH = {"X-Gitlab-Token": SECRET}
LOGIN_URL = os.environ["LOGIN_URL"]
GRAFANA_PAYLOAD = (Path(__file__).with_name("grafana-payload.json")).read_bytes()
# the plugin's sentence, as files/subscription-login-plugin/__init__.py writes it
LOGIN_NOTICE = "Its subscription may need a new login: " + LOGIN_URL


def sign(body, secret=SECRET):
    """X-Webhook-Signature as Grafana's HMAC sends it without a timestamp
    header: the hex HMAC-SHA256 of the body, which Hermes refuses"""
    return hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


def grafana_alert(title):
    """The Grafana payload of the fixture with its own title, as bytes."""
    payload = json.loads(GRAFANA_PAYLOAD)
    payload["title"] = title
    return json.dumps(payload).encode()


def post_alert(body, headers):
    return httpx.post(WEBHOOK_URL, content=body, headers={"Content-Type": "application/json", **headers}, timeout=60)


def publish(topic, text):
    """A user's message to the gateway on its ntfy topic."""
    response = httpx.post(f"{NTFY_URL}/{topic}", content=text.encode(), timeout=30)
    response.raise_for_status()


def read(topic, until, timeout=600):
    """Every message text of the ntfy topic, from the first cached one on and
    then as each arrives, until until(texts) holds; the topic's stream is the
    event, and the timeout bounds a gateway that never answers (the first
    turn of a fresh gateway takes up to a few minutes on a loaded machine)."""
    texts = []
    deadline = time.monotonic() + timeout
    try:
        with httpx.stream("GET", f"{NTFY_URL}/{topic}/json", params={"since": "all"},
                          timeout=httpx.Timeout(10, read=timeout)) as response:
            response.raise_for_status()
            for line in response.iter_lines():
                if line:
                    event = json.loads(line)
                    if event.get("event") == "message":
                        texts.append(event.get("message", ""))
                if until(texts) or time.monotonic() > deadline:
                    break
    except httpx.ReadTimeout:
        pass
    return texts


def requested_models():
    return httpx.get(f"{LITELLM_URL}/records", timeout=30).json()
