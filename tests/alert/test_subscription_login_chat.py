"""The plugin subscription-login in the real gateway: a user writes on the
chat, the agent's model is a subscription model that LiteLLM refuses with 401,
and the conversation receives the login link; a gateway whose failing model
is no subscription model posts no link."""
import uuid

from conftest import LOGIN_NOTICE, publish, read, requested_models

SUBSCRIPTION_MODEL = "mysubs/openai-codex/gpt-5.5"


def test_failing_subscription_model_posts_the_login_link():
    publish("hermes-in", f"hello {uuid.uuid4().hex}")
    texts = read("hermes-out", lambda texts: any(LOGIN_NOTICE in text for text in texts))
    notices = [text for text in texts if LOGIN_NOTICE in text]
    assert notices, f"no login link in the conversation: {texts}"
    assert notices[0] == f"The model {SUBSCRIPTION_MODEL} failed with HTTP 401. {LOGIN_NOTICE}"
    assert SUBSCRIPTION_MODEL in requested_models()


def test_failing_model_without_the_prefix_posts_no_login_link():
    publish("other-in", f"hello {uuid.uuid4().hex}")
    # the alerts of Alertmanager land on the same topic (test_real_senders);
    # every message up to the gateway's answer to the turn is read, and
    # tests/run-alert.sh checks in the gateway's log that the plugin posted
    # nothing at all (other_gateway_posted_no_login_link)
    answers = lambda texts: [text for text in texts if not text.startswith("firing: ")]
    texts = read("other-out", lambda texts: len(answers(texts)) > 0)
    assert answers(texts), f"the gateway answered nothing: {texts}"
    assert "broken/model" in requested_models()
    assert not [text for text in texts if LOGIN_NOTICE in text], texts
