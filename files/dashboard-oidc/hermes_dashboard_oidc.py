"""Sign-in at a self-hosted OpenID Connect identity provider, such as Authentik.

install.py patches two upstream plugins of the dashboard to call this module:

- plugins/dashboard_auth/self_hosted: _require_https_or_loopback() refuses
  every http address outside the loopback. It first calls
  require_valid_setting(), which stops the provider on a malformed
  HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER, and admits_http() lets it accept an
  http address on the origin of the configured issuer, and only while that
  setting is true. _fetch_discovery() applies it to a revocation address of
  the discovery document as well, as upstream does to the other addresses.
- plugins/dashboard_auth/basic: _settings() skips the password provider while
  self-hosted OIDC is configured, so the dashboard shows no password form and
  the gate sends the browser straight to the identity provider.

The issuer and the client id are those upstream reads: HERMES_DASHBOARD_OIDC_ISSUER
and HERMES_DASHBOARD_OIDC_CLIENT_ID, or dashboard.oauth.self_hosted in config.yaml.
"""
import logging
import os
import sys
from urllib.parse import urlsplit

ALLOW_HTTP_VARIABLE = "HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER"
ISSUER_VARIABLE = "HERMES_DASHBOARD_OIDC_ISSUER"
CLIENT_ID_VARIABLE = "HERMES_DASHBOARD_OIDC_CLIENT_ID"
CONFIG_PATH = ("dashboard", "oauth", "self_hosted")
BASIC_OFF_REASON = "self-hosted OIDC is configured, so the password login stays off"

_log = logging.getLogger(__name__)


class ConfigurationError(ValueError):
    pass


def parse_flag(value):
    """False for unset, empty and "false", True for "true", in any case."""
    word = (value or "").strip().lower()
    if word in ("", "false"):
        return False
    if word == "true":
        return True
    raise ConfigurationError(f"{ALLOW_HTTP_VARIABLE} is {value!r}; it must be true or false")


def origin(url):
    """(scheme, host, port) with the default port of http and https filled in."""
    parts = urlsplit(url)
    scheme = parts.scheme.lower()
    try:
        port = parts.port
    except ValueError:
        return (scheme, None, None)
    return (scheme, (parts.hostname or "").lower(), port or {"https": 443, "http": 80}.get(scheme))


def _config_section():
    from plugins.dashboard_auth._shared import load_config_section
    return load_config_section(_log, "hermes-dashboard-oidc", *CONFIG_PATH)


def _setting(environ, variable, key, section):
    value = environ.get(variable, "").strip()
    if value:
        return value
    if section is None:
        section = _config_section()
    return str(section.get(key) or "").strip()


def configured_issuer(environ=None, section=None):
    environ = os.environ if environ is None else environ
    return _setting(environ, ISSUER_VARIABLE, "issuer", section)


def oidc_configured(environ=None, section=None):
    """True when issuer and client id are set, the condition upstream registers
    the self-hosted provider on."""
    environ = os.environ if environ is None else environ
    if not environ.get(ISSUER_VARIABLE, "").strip() or not environ.get(CLIENT_ID_VARIABLE, "").strip():
        if section is None:
            section = _config_section()
    return bool(_setting(environ, ISSUER_VARIABLE, "issuer", section)
                and _setting(environ, CLIENT_ID_VARIABLE, "client_id", section))


def http_admitted(url, environ=None, issuer=None, section=None):
    """True for an http address on the origin of an http issuer while the
    setting is true; raises ConfigurationError on a value other than true or false."""
    environ = os.environ if environ is None else environ
    if not parse_flag(environ.get(ALLOW_HTTP_VARIABLE, "")):
        return False
    if issuer is None:
        issuer = configured_issuer(environ, section)
    if not issuer or urlsplit(url).scheme.lower() != "http":
        return False
    wanted = origin(issuer)
    return wanted[0] == "http" and bool(wanted[1]) and origin(url) == wanted


def require_valid_setting():
    """The check self_hosted calls first for every address, the issuer at the
    start among them: a value of the setting other than true or false makes the
    provider fail as a configuration error, also beside an https issuer."""
    from hermes_cli.dashboard_auth import ProviderError
    try:
        parse_flag(os.environ.get(ALLOW_HTTP_VARIABLE, ""))
    except ConfigurationError as error:
        print(f"hermes-dashboard: configuration error: {error}", file=sys.stderr, flush=True)
        raise ProviderError(str(error)) from error


def admits_http(url, field):
    """The check self_hosted calls before it refuses an http address, after
    require_valid_setting(). Prints the reason of a refusal, because upstream
    logs it to the log file alone."""
    require_valid_setting()
    admitted = http_admitted(url)
    if not admitted:
        print(f"hermes-dashboard: the OIDC {field} {url} is refused: http is admitted only on the origin "
              f"of an http issuer and only with {ALLOW_HTTP_VARIABLE}=true", file=sys.stderr, flush=True)
    return admitted


def basic_login_off():
    """The check basic calls first: True while self-hosted OIDC is configured."""
    if not oidc_configured():
        return False
    print(f"hermes-dashboard: {BASIC_OFF_REASON}", file=sys.stderr, flush=True)
    return True
