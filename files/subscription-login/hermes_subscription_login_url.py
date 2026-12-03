"""LITELLM_SUBSCRIPTION_LOGIN_URL: the address where the operator signs in to
the model subscriptions that LiteLLM serves, such as its page /mysubs.

The dashboard shows it as a banner (plugin `subscriptions`), the gateway posts
it into a conversation whose subscription model failed (plugin
`subscription-login`). Both read it through parse_login_url(), so both accept
and refuse the same values.

In the dashboard image, hermes-subscription-login.pth calls install() at the
start of every Python process of the hermes virtualenv. With a malformed value
it stops the start of the dashboard's server with a message that names the
variable, the way HERMES_BASE_PATH does (files/base-path).
"""
import importlib.abc
import importlib.util
import os
import sys
from urllib.parse import urlsplit

VARIABLE = "LITELLM_SUBSCRIPTION_LOGIN_URL"


class ConfigurationError(Exception):
    pass


def _problem(raw):
    """Why the address cannot serve, as a fixed text: the message never carries
    the value or the text of a parser exception, which can quote a part of it,
    a password or a token among them."""
    if any(character.isspace() or ord(character) < 32 or ord(character) == 127 for character in raw):
        return "it contains a space or a control character"
    try:
        parts = urlsplit(raw)
    except ValueError:
        return "the address cannot be read as a URL"
    if parts.scheme not in ("http", "https"):
        return "it must start with http:// or https://"
    if not parts.hostname:
        return "it names no host"
    if parts.username is not None or parts.password is not None:
        return "it carries a user name or password, which every dashboard user would see"
    try:
        port = parts.port
    except ValueError:
        return "the port is not a number from 1 to 65535"
    if port == 0:
        return "its port is 0"
    return None


def parse_login_url(value):
    """"" when unset or blank, otherwise the URL with surrounding spaces dropped."""
    raw = (value or "").strip()
    if not raw:
        return ""
    problem = _problem(raw)
    if problem:
        raise ConfigurationError(f"{VARIABLE} is not usable; {problem}, such as https://litellm.example.org/mysubs")
    return raw


def login_url(environ=None):
    environ = os.environ if environ is None else environ
    return parse_login_url(environ.get(VARIABLE, ""))


def _stop_on_load(config_class, error):
    if getattr(config_class.load, "hermes_subscription_login_url", False):
        return
    load = config_class.load

    def load_or_stop(self, *args, **kwargs):
        raise SystemExit(f"hermes-dashboard: configuration error: {error}")

    load_or_stop.hermes_subscription_login_url = True
    load_or_stop.wrapped = load
    config_class.load = load_or_stop


class _UvicornConfigHook(importlib.abc.MetaPathFinder):
    """Stops uvicorn's Config.load once the dashboard imports uvicorn.config."""

    def __init__(self, error):
        self.error = error

    def find_spec(self, name, path=None, target=None):
        if name != "uvicorn.config":
            return None
        sys.meta_path.remove(self)
        spec = importlib.util.find_spec(name)
        if spec is None or spec.loader is None:
            return spec
        exec_module = spec.loader.exec_module
        error = self.error

        def exec_and_wrap(module):
            exec_module(module)
            _stop_on_load(module.Config, error)

        spec.loader.exec_module = exec_and_wrap
        return spec


def install(environ=None):
    """Nothing happens with a valid or unset value; a malformed one stops the
    start of the server, never an import or a command such as hash_password."""
    try:
        login_url(environ)
        return
    except ConfigurationError as wrong:
        error = wrong
    config = sys.modules.get("uvicorn.config")
    if config is not None:
        _stop_on_load(config.Config, error)
    elif not any(isinstance(finder, _UvicornConfigHook) for finder in sys.meta_path):
        sys.meta_path.insert(0, _UvicornConfigHook(error))


if __name__ == "__main__":
    # the gateway entrypoint: exit code 1 and the message on a malformed value
    try:
        login_url()
    except ConfigurationError as wrong:
        sys.exit(f"ERROR: {wrong}")
