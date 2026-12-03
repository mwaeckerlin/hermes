"""A Docker secret reaches hermes as the file holds it: the line break at the
end of the file falls away, as with $(cat file), and a line break inside the
value stays a line break. tests/run-alert.sh ran the gateway secrets-gateway
once with `-z ping` before this suite; its LiteLLM key and the operator's hint
came as Docker secret files, and LiteLLM recorded what hermes sent."""
import os

import httpx

from conftest import LITELLM_URL

KEY_FILE = os.environ["SECRETS_LITELLM_API_KEY"]
HINT_FILE = os.environ["SECRETS_ENVIRONMENT_HINT"]


def chat_requests():
    requests = httpx.get(f"{LITELLM_URL}/requests", timeout=30).json()
    return [r for r in requests if r["body"].get("model") == "working/model"]


def texts(message):
    content = message.get("content")
    if isinstance(content, str):
        return [content]
    return [part.get("text", "") for part in content or [] if isinstance(part, dict)]


def test_the_files_carry_the_line_breaks_under_test():
    assert KEY_FILE.endswith("\n") and "\n" not in KEY_FILE.rstrip("\n")
    assert HINT_FILE.endswith("\n") and "\n" in HINT_FILE.rstrip("\n")


def test_key_from_a_secret_file_ends_at_its_last_character():
    sent = chat_requests()
    assert sent, "the gateway sent no chat request with the model working/model"
    assert {r["authorization"] for r in sent} == {f"Bearer {KEY_FILE.rstrip(chr(10))}"}


def test_line_break_inside_a_secret_stays_a_line_break():
    hint = HINT_FILE.rstrip("\n")
    system = [text for r in chat_requests() for m in r["body"].get("messages", []) if m.get("role") == "system"
              for text in texts(m)]
    assert system, "the chat requests carried no system prompt"
    assert any(hint in text for text in system), f"the hint {hint!r} is not in the system prompt as written"
    assert not any(hint.replace("\n", "\\n") in text for text in system)
