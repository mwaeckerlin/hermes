"""The alert webhook route and the subscription-login plugin, rendered from the
environment with the renderer and the template the gateway image ships."""

import os
import subprocess
from pathlib import Path

import pytest
from ruamel.yaml import YAML

yaml = YAML(typ="safe")
ROOT = Path(__file__).resolve().parents[1]
RENDER = ROOT / "files" / "render-config.py"
CONFIG = ROOT / "files" / "config.yaml.j2"
CHECK = ROOT / "files" / "check-isolation.py"
LOGIN = "https://litellm.example.org/mysubs"
SECRET = "webhook-secret-of-the-test"


def render(tmp_path, **extra_env):
    output = tmp_path / "config.yaml"
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("HERMES_", "LITELLM_", "HINDSIGHT_", "WEBHOOK_"))}
    env.update({"TERMINAL_SSH_KEY": "/tmp/test-key", "HERMES_DEFAULT_MODEL": "test/model"})
    env.update(extra_env)
    subprocess.run([os.sys.executable, str(RENDER), str(CONFIG), str(output)],
                   check=True, cwd=ROOT, env=env, capture_output=True, text=True)
    return output, yaml.load(output.read_text())


def route(config, name="alert"):
    return config["platforms"]["webhook"]["extra"]["routes"][name]


def test_no_webhook_and_only_sandbox_paths_without_their_variables(tmp_path):
    _, config = render(tmp_path)
    assert "platforms" not in config
    assert config["plugins"] == {"enabled": ["sandbox-paths"]}


def test_alert_route_delivers_without_the_agent(tmp_path):
    _, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram")
    assert config["platforms"]["webhook"]["enabled"] is True
    assert list(config["platforms"]["webhook"]["extra"]["routes"]) == ["alert"]
    assert route(config) == {"deliver": "telegram", "deliver_only": True, "prompt": "{title}\n\n{message}"}


def test_alert_carries_the_login_link_when_it_is_set(tmp_path):
    _, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram", LITELLM_SUBSCRIPTION_LOGIN_URL=f" {LOGIN} ")
    assert route(config)["prompt"] == f"{{title}}\n\n{{message}}\n\nSubscription login: {LOGIN}"


def test_route_chat_and_template_from_the_environment(tmp_path):
    _, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="discord", HERMES_WEBHOOK_ROUTE="grafana",
                       HERMES_WEBHOOK_CHAT_ID="-1001234567890", HERMES_WEBHOOK_PROMPT="{status}: {commonLabels.alertname}",
                       LITELLM_SUBSCRIPTION_LOGIN_URL=LOGIN)
    assert route(config, "grafana") == {"deliver": "discord", "deliver_only": True,
                                        "prompt": "{status}: {commonLabels.alertname}",
                                        "deliver_extra": {"chat_id": "-1001234567890"}}


def test_the_secret_never_stands_in_the_configuration(tmp_path):
    output, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram", WEBHOOK_SECRET=SECRET)
    assert SECRET not in output.read_text()
    assert "secret" not in config["platforms"]["webhook"]["extra"]
    assert "secret" not in route(config)


def test_template_values_cannot_inject_keys(tmp_path):
    hostile = 'x"\n          deliver: "log'
    _, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram", HERMES_WEBHOOK_PROMPT=hostile,
                       HERMES_WEBHOOK_CHAT_ID=hostile)
    assert route(config) == {"deliver": "telegram", "deliver_only": True, "prompt": hostile,
                             "deliver_extra": {"chat_id": hostile}}


@pytest.mark.parametrize("value", [LOGIN, f"  {LOGIN}  "])
def test_login_url_enables_the_plugin(tmp_path, value):
    _, config = render(tmp_path, LITELLM_SUBSCRIPTION_LOGIN_URL=value)
    assert config["plugins"] == {"enabled": ["sandbox-paths", "subscription-login"]}


def test_sections_replaced_from_the_environment(tmp_path):
    _, config = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram", LITELLM_SUBSCRIPTION_LOGIN_URL=LOGIN,
                       HERMES_PLATFORMS_YAML='{"webhook":{"enabled":false}}',
                       HERMES_PLUGINS_YAML='{"enabled":["subscription-login","disk-cleanup"]}')
    assert config["platforms"] == {"webhook": {"enabled": False}}
    assert config["plugins"] == {"enabled": ["subscription-login", "disk-cleanup"]}


def test_isolation_check_passes_the_webhook_and_the_plugin(tmp_path):
    output, _ = render(tmp_path, HERMES_WEBHOOK_DELIVER="telegram", LITELLM_SUBSCRIPTION_LOGIN_URL=LOGIN)
    result = subprocess.run([os.sys.executable, str(CHECK), str(output)], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
