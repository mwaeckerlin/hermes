"""The message template and the limits of the alert webhook, on the gateway
alert-gateway-template, whose route no other test uses. Its template
`{title} | {labels.absent} | {__raw__}` takes a field of the alert, a field the
alert lacks, which stays as written, and the whole alert as JSON. A body above
1MB answers 413 before the signature is read; the 31st request of a minute
answers 429. The rate limit test spends the route's minute and stands last."""
import json
import os
import uuid

import httpx

from conftest import read, sign

TEMPLATE_WEBHOOK_URL = os.environ["TEMPLATE_WEBHOOK_URL"]
TOPIC = "template-out"
# hermes' limits of a webhook route (gateway/platforms/webhook.py)
MAX_BODY_BYTES = 1_048_576
RATE_LIMIT = 30


def post(body, headers=None):
    return httpx.post(TEMPLATE_WEBHOOK_URL, content=body, timeout=60,
                      headers={"Content-Type": "application/json", "X-Webhook-Signature": sign(body), **(headers or {})})


def test_template_takes_a_field_keeps_a_missing_one_and_the_raw_alert():
    title = f"template-{uuid.uuid4().hex}"
    alert = {"title": title, "status": "firing", "commonLabels": {"alertname": "TemplateCheck"}}
    response = post(json.dumps(alert).encode())
    assert response.status_code == 200, response.text
    assert response.json()["status"] == "delivered"
    texts = read(TOPIC, lambda texts: any(text.startswith(title) for text in texts))
    delivered = [text for text in texts if text.startswith(title)]
    assert delivered == [f"{title} | {{labels.absent}} | {json.dumps(alert, indent=2)}"], texts


def test_body_above_one_megabyte_is_refused():
    body = json.dumps({"title": f"too-large-{uuid.uuid4().hex}", "padding": "x" * MAX_BODY_BYTES}).encode()
    assert len(body) > MAX_BODY_BYTES
    response = post(body)
    assert response.status_code == 413, response.text


def test_requests_above_the_rate_limit_are_refused():
    """One delivery id for every request: the first reaches the chat, the
    others are duplicates that hermes still counts against the limit."""
    delivery = f"limit-{uuid.uuid4().hex}"
    body = json.dumps({"title": delivery, "status": "firing"}).encode()
    statuses = []
    for _ in range(RATE_LIMIT + 1):
        statuses.append(post(body, {"X-Request-ID": delivery}).status_code)
        if statuses[-1] == 429:
            break
    assert statuses[-1] == 429, statuses
    # the template test above spent one request of this route, within the
    # minute or before it
    assert len(statuses) - 1 in (RATE_LIMIT - 1, RATE_LIMIT), statuses
    assert set(statuses[:-1]) == {200}, statuses
