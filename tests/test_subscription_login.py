"""LITELLM_SUBSCRIPTION_LOGIN_URL: the parser both images ship, the start
check of the dashboard, the gateway's check, the dashboard plugin API and the
gateway plugin that posts the link (files/subscription-login,
files/subscriptions-plugin, files/subscription-login-plugin)."""
import importlib.util
import os
import subprocess
import sys
import textwrap
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
MODULE_DIR = ROOT / "files" / "subscription-login"
MODULE = MODULE_DIR / "hermes_subscription_login_url.py"
API = ROOT / "files" / "subscriptions-plugin" / "api.py"
PLUGIN = ROOT / "files" / "subscription-login-plugin" / "__init__.py"
VARIABLE = "LITELLM_SUBSCRIPTION_LOGIN_URL"
LOGIN = "https://litellm.example.org/mysubs"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


login = load("hermes_subscription_login_url_under_test", MODULE)


@pytest.mark.parametrize("value", [None, "", "  "])
def test_unset_or_blank_means_no_link(value):
    assert login.parse_login_url(value) == ""


@pytest.mark.parametrize("value, url", [
    (LOGIN, LOGIN), (f" {LOGIN} ", LOGIN), ("http://litellm:4000/mysubs/", "http://litellm:4000/mysubs/"),
    ("https://swarm-01/litellm/mysubs?next=%2F#openai", "https://swarm-01/litellm/mysubs?next=%2F#openai"),
    ("http://[::1]:4000/mysubs", "http://[::1]:4000/mysubs"),
])
def test_http_and_https_urls_are_taken(value, url):
    assert login.parse_login_url(value) == url


@pytest.mark.parametrize("value, problem", [
    ("litellm.example.org/mysubs", "it must start with http:// or https://"),
    ("ftp://litellm.example.org/mysubs", "it must start with http:// or https://"),
    ("javascript:alert(1)", "it must start with http:// or https://"),
    ("https:///mysubs", "it names no host"),
    ("http://", "it names no host"),
    ("https://admin:secret@litellm.example.org/mysubs", "it carries a user name or password"),
    ("https://litellm.example.org/my subs", "it contains a space or a control character"),
    ("https://litellm.example.org/\nmysubs", "it contains a space or a control character"),
    ("https://litellm.example.org:99999/mysubs", "the port is not a number from 1 to 65535"),
    ("https://litellm.example.org:abc/mysubs", "the port is not a number from 1 to 65535"),
    ("https://litellm.example.org:0/mysubs", "its port is 0"),
    ("http://[::1/mysubs", "the address cannot be read as a URL"),
])
def test_malformed_url_names_the_variable(value, problem):
    with pytest.raises(login.ConfigurationError) as wrong:
        login.parse_login_url(value)
    message = str(wrong.value)
    assert message.startswith(f"{VARIABLE} is not usable; {problem}")
    assert message.endswith("such as https://litellm.example.org/mysubs")
    assert repr(value) not in message and repr(value.strip()) not in message


# synthetic markers in every part of an address that can carry a credential:
# no message, of the parser, the dashboard's start or the gateway's check,
# may show one of them, whether the address parses or not
USER, PASSWORD = "hermes-user-marker-7f3a", "hermes-password-marker-7f3a"
PORT, QUERY, FRAGMENT = "hermes-port-marker-7f3a", "hermes-query-marker-7f3a", "hermes-fragment-marker-7f3a"
MARKERS = (USER, PASSWORD, PORT, QUERY, FRAGMENT)
MARKED = [
    (f"https://{USER}:{PASSWORD}@litellm.example.org/mysubs?key={QUERY}#{FRAGMENT}",
     "it carries a user name or password"),
    (f"http://{USER}:{PASSWORD}@[bad/path?key={QUERY}", "the address cannot be read as a URL"),
    (f"https://litellm.example.org:{PORT}/mysubs?key={QUERY}#{FRAGMENT}", "the port is not a number from 1 to 65535"),
    (f"https://{USER}:{PASSWORD}@litellm.example.org/my subs?key={QUERY}", "it contains a space or a control character"),
]


def shown_markers(text):
    return [marker for marker in MARKERS if marker in text]


@pytest.mark.parametrize("value, problem", MARKED)
def test_refused_url_shows_no_part_of_itself(value, problem):
    with pytest.raises(login.ConfigurationError) as wrong:
        login.parse_login_url(value)
    message = str(wrong.value)
    assert f"; {problem}" in message, message
    assert not shown_markers(message), message


FAKE_UVICORN = {
    "uvicorn/__init__.py": "from uvicorn.config import Config\n",
    "uvicorn/config.py": textwrap.dedent("""
        class Config:
            def __init__(self, app):
                self.app = app
            def load(self):
                self.loaded_app = self.app
    """),
}

RUN_CHECK = textwrap.dedent("""
    import hermes_subscription_login_url
    hermes_subscription_login_url.install()
    import uvicorn
    config = uvicorn.Config(object())
    config.load()
    print("loaded")
""")


def run_start_check(tmp_path, value):
    for name, text in FAKE_UVICORN.items():
        (tmp_path / name).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / name).write_text(text)
    environ = {key: item for key, item in os.environ.items() if key != VARIABLE}
    environ["PYTHONPATH"] = os.pathsep.join([str(tmp_path), str(MODULE_DIR)])
    if value is not None:
        environ[VARIABLE] = value
    return subprocess.run([sys.executable, "-c", RUN_CHECK], env=environ, capture_output=True, text=True, timeout=60)


@pytest.mark.parametrize("value", [None, "", LOGIN])
def test_start_check_lets_the_dashboard_start(tmp_path, value):
    result = run_start_check(tmp_path, value)
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "loaded"


@pytest.mark.parametrize("value", ["litellm.example.org/mysubs", "ftp://x/y", "https://a b/"])
def test_start_check_stops_the_dashboard_on_a_malformed_url(tmp_path, value):
    result = run_start_check(tmp_path, value)
    assert result.returncode == 1
    assert result.stdout == ""
    assert f"hermes-dashboard: configuration error: {VARIABLE} is not usable; " in result.stderr
    assert repr(value) not in result.stderr


@pytest.mark.parametrize("value, problem", MARKED)
def test_start_check_shows_no_part_of_a_refused_url(tmp_path, value, problem):
    result = run_start_check(tmp_path, value)
    assert result.returncode == 1
    assert f"hermes-dashboard: configuration error: {VARIABLE} is not usable; {problem}" in result.stderr
    assert not shown_markers(result.stdout + result.stderr), result.stdout + result.stderr


def run_gateway_check(value):
    environ = {key: item for key, item in os.environ.items() if key != VARIABLE}
    if value is not None:
        environ[VARIABLE] = value
    return subprocess.run([sys.executable, str(MODULE)], env=environ, capture_output=True, text=True, timeout=60)


def test_gateway_check_passes_a_valid_or_unset_url():
    for value in (None, LOGIN):
        result = run_gateway_check(value)
        assert result.returncode == 0, result.stderr


def test_gateway_check_stops_on_a_malformed_url():
    result = run_gateway_check("litellm.example.org/mysubs")
    assert result.returncode == 1
    assert f"ERROR: {VARIABLE} is not usable; it must start with http:// or https://" in result.stderr
    assert "litellm.example.org/mysubs'" not in result.stderr


@pytest.mark.parametrize("value, problem", MARKED)
def test_gateway_check_shows_no_part_of_a_refused_url(value, problem):
    result = run_gateway_check(value)
    assert result.returncode == 1
    assert f"ERROR: {VARIABLE} is not usable; {problem}" in result.stderr
    assert not shown_markers(result.stdout + result.stderr), result.stdout + result.stderr


@pytest.fixture
def dashboard_api():
    api = load("subscriptions_api", API)
    app = FastAPI()
    app.include_router(api.router, prefix="/api/plugins/subscriptions")
    return TestClient(app)


def test_dashboard_api_answers_the_login_url(dashboard_api, monkeypatch):
    monkeypatch.setenv(VARIABLE, f" {LOGIN} ")
    assert dashboard_api.get("/api/plugins/subscriptions/login-url").json() == {"url": LOGIN}


def test_dashboard_api_answers_an_empty_url_without_the_variable(dashboard_api, monkeypatch):
    monkeypatch.delenv(VARIABLE, raising=False)
    assert dashboard_api.get("/api/plugins/subscriptions/login-url").json() == {"url": ""}


class Handle:
    def __init__(self, ok=True, error=None):
        self.ok, self.error = ok, error


class Context:
    """The part of hermes' PluginContext the plugin uses."""

    def __init__(self):
        self.hooks, self.posted = {}, []

    def register_hook(self, name, callback):
        self.hooks[name] = callback

    def post_message(self, text):
        self.posted.append(text)
        return Handle()


@pytest.fixture
def plugin(monkeypatch):
    monkeypatch.setenv(VARIABLE, LOGIN)
    monkeypatch.delenv("HERMES_SUBSCRIPTION_MODEL_PREFIX", raising=False)
    ctx = Context()
    load("subscription_login_plugin", PLUGIN).register(ctx)
    return ctx


def failed(ctx, model, turn="turn-1", session="session-1", status=401, request="", retry=0, task="task"):
    ctx.hooks["api_request_error"](
        task_id=task, turn_id=turn, api_request_id=request or f"{turn}-request", session_id=session, platform="telegram",
        model=model, provider="custom", base_url="http://litellm:4000/v1", api_mode="chat_completions",
        api_call_count=1, api_duration=0.1, started_at=0.0, ended_at=0.1, status_code=status, retry_count=retry,
        max_retries=3, retryable=False, reason="auth",
        error={"type": "AuthenticationError", "message": "litellm.AuthenticationError"}, request={})


def test_one_post_per_turn_when_hermes_gives_no_turn_id(plugin):
    # regression: without turn_id every retry carries its own request id, and
    # each one posted the link again
    for retry in range(3):
        failed(plugin, "mysubs/openai-codex/gpt-5.5", turn="", request=f"request-{retry}", retry=retry)
    # the task of the turn decides, in another session as well
    failed(plugin, "mysubs/openai-codex/gpt-5.5", turn="", request="request-0", session="session-2")
    failed(plugin, "mysubs/openai-codex/gpt-5.5", turn="", request="request-next", task="task-2")
    assert len(plugin.posted) == 3


def test_failed_subscription_model_posts_the_login_link(plugin):
    failed(plugin, "mysubs/openai-codex/gpt-5.5")
    assert plugin.posted == [f"The model mysubs/openai-codex/gpt-5.5 failed with HTTP 401. "
                             f"Its subscription may need a new login: {LOGIN}"]


def test_one_post_per_turn_however_often_hermes_retries(plugin):
    for _ in range(3):
        failed(plugin, "mysubs/openai-codex/gpt-5.5")
    failed(plugin, "mysubs/openai-codex/gpt-5.5", turn="turn-2")
    failed(plugin, "mysubs/openai-codex/gpt-5.5", session="session-2")
    assert len(plugin.posted) == 3


def test_failed_model_without_the_prefix_gets_no_link(plugin):
    failed(plugin, "openai/gpt-5.5")
    failed(plugin, "gpt-mysubs/x")
    assert plugin.posted == []


def test_prefix_from_the_environment(monkeypatch):
    monkeypatch.setenv(VARIABLE, LOGIN)
    monkeypatch.setenv("HERMES_SUBSCRIPTION_MODEL_PREFIX", "chatgpt/")
    ctx = Context()
    load("subscription_login_plugin_prefix", PLUGIN).register(ctx)
    failed(ctx, "mysubs/openai-codex/gpt-5.5")
    failed(ctx, "chatgpt/gpt-5.5", status=None)
    assert ctx.posted == [f"The model chatgpt/gpt-5.5 failed. Its subscription may need a new login: {LOGIN}"]


def test_without_the_url_the_plugin_registers_no_hook(monkeypatch):
    monkeypatch.delenv(VARIABLE, raising=False)
    ctx = Context()
    load("subscription_login_plugin_unset", PLUGIN).register(ctx)
    assert ctx.hooks == {}
