"""An alert the chat does not take: tests/run-alert.sh stopped the ntfy server
of the stack, so the gateway alert-gateway-other cannot deliver an alert that
carries the secret and answers 502 with a generic error.

tests/run-alert.sh runs this in the service alert-undeliverable-check, after
every test that needs the chat.
"""
import json
import os
import uuid

import httpx

WEBHOOK_URL = os.environ["WEBHOOK_URL"]
SECRET = os.environ["ALERT_WEBHOOK_SECRET"]


def test_undeliverable_alert_answers_502():
    body = json.dumps({"status": "firing", "commonLabels": {"alertname": f"Undeliverable{uuid.uuid4().hex[:8]}"},
                       "commonAnnotations": {"summary": "the chat server is stopped"}}).encode()
    response = httpx.post(WEBHOOK_URL, content=body, timeout=120,
                          headers={"Content-Type": "application/json", "X-Gitlab-Token": SECRET})
    assert response.status_code == 502, response.text
    answer = response.json()
    assert (answer["status"], answer["error"]) == ("error", "Delivery failed"), answer
