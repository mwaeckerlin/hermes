"""Patches the sign-in plugins of the dashboard and checks the result.

Run by Dockerfile.dashboard with the virtualenv's python:

    install.py <hermes directory> <module directory>

1. The upstream code the patches replace: each text must stand exactly once,
   so a changed upstream stops the build and names the file and the text.
2. The patches (hermes_dashboard_oidc.py): self_hosted asks
   require_valid_setting() first and admits_http() before it refuses an http
   address, and checks a revocation address of the discovery document as the
   other addresses; basic asks basic_login_off() first.
3. hermes-dashboard-oidc.pth in the site-packages of the virtualenv puts the
   module directory on the path of every python of the virtualenv.
4. A fresh python of the virtualenv, in the hermes directory, imports the
   patched plugins and checks them against synthetic settings and a synthetic
   discovery document.
"""
import json
import os
import subprocess
import sys
import sysconfig
import tempfile
from pathlib import Path

PTH = "hermes-dashboard-oidc.pth"

SELF_HOSTED = "plugins/dashboard_auth/self_hosted/__init__.py"
SELF_HOSTED_TEXT = '''def _require_https_or_loopback(url: str, *, field: str) -> str:
    """Reject non-HTTPS endpoint URLs (loopback http allowed) so a misconfigured
    issuer can't ship auth codes / refresh tokens in cleartext."""
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme == "https" or (parsed.scheme == "http" and (parsed.hostname or "") in ("localhost", "127.0.0.1", "::1")):
        return url
    raise ProviderError(f"OIDC {field} must be https:// (or http on localhost), got {url!r}")
'''
SELF_HOSTED_FIRST_LINE = '    parsed = urllib.parse.urlparse(url)\n'
SELF_HOSTED_FIRST = '''    from hermes_dashboard_oidc import admits_http, require_valid_setting  # mwaeckerlin/hermes
    require_valid_setting()  # HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER is true, false or empty
'''
SELF_HOSTED_INSERT_BEFORE = '    raise ProviderError(f"OIDC {field} must be https:// (or http on localhost), got {url!r}")\n'
SELF_HOSTED_INSERT = '''    if admits_http(url, field):  # mwaeckerlin/hermes: HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER
        return url
'''
# upstream sends the refresh token and the client secret to the revocation
# address at logout, and checks the other addresses of the discovery document only
REVOCATION_TEXT = '''        for key, url in endpoints.items():
            _require_https_or_loopback(url, field=key)
'''
REVOCATION_INSERT = '''        if field("revocation_endpoint"):  # mwaeckerlin/hermes: checked as the addresses above
            _require_https_or_loopback(field("revocation_endpoint"), field="revocation_endpoint")
'''

BASIC = "plugins/dashboard_auth/basic/__init__.py"
BASIC_TEXT = '''def _settings() -> dict:
    """Resolve BasicAuthProvider kwargs from env/config; raises ``SkipRegistration``."""
'''
BASIC_INSERT = '''    from hermes_dashboard_oidc import BASIC_OFF_REASON, basic_login_off  # mwaeckerlin/hermes
    if basic_login_off():
        raise SkipRegistration(BASIC_OFF_REASON, level="info")
'''

# file below the hermes directory, the upstream text, the text that replaces it;
# the patches of one file apply one after the other
PATCHES = [
    (SELF_HOSTED, SELF_HOSTED_TEXT,
     SELF_HOSTED_TEXT.replace(SELF_HOSTED_FIRST_LINE, SELF_HOSTED_FIRST + SELF_HOSTED_FIRST_LINE)
     .replace(SELF_HOSTED_INSERT_BEFORE, SELF_HOSTED_INSERT + SELF_HOSTED_INSERT_BEFORE)),
    (SELF_HOSTED, REVOCATION_TEXT, REVOCATION_TEXT + REVOCATION_INSERT),
    (BASIC, BASIC_TEXT, BASIC_TEXT + BASIC_INSERT),
]

CHECK = """
import json, sys
import httpx
from hermes_cli.dashboard_auth import ProviderError
from plugins.dashboard_auth import basic, self_hosted
from plugins.dashboard_auth._shared import SkipRegistration
import hermes_dashboard_oidc

issuer, other_origin, https_issuer = sys.argv[1:4]

def admitted(url):
    try:
        self_hosted._require_https_or_loopback(url, field="issuer")
        return True
    except ProviderError:
        return False

def basic_off():
    try:
        basic._settings()
    except SkipRegistration as skip:
        return skip.reason == hermes_dashboard_oidc.BASIC_OFF_REASON
    return False

def discovery(revocation):
    # a discovery document served from the issuer, with every address on its
    # origin and the given revocation address: accepted or refused
    try:
        provider = self_hosted.SelfHostedOIDCProvider(issuer=issuer, client_id="build-check")
    except ProviderError:
        return "issuer refused"
    base = issuer.rstrip("/")
    document = {"issuer": base, "authorization_endpoint": base + "/authorize/", "token_endpoint": base + "/token/",
                "jwks_uri": base + "/jwks/", "revocation_endpoint": revocation}
    url = base + "/.well-known/openid-configuration"
    self_hosted.httpx.get = lambda *args, **kwargs: httpx.Response(200, json=document, request=httpx.Request("GET", url))
    try:
        provider._fetch_discovery()
        return "accepted"
    except ProviderError:
        return "refused"

print(json.dumps({"issuer": admitted(issuer), "other_origin": admitted(other_origin),
                  "https_issuer": admitted(https_issuer), "basic_off": basic_off(),
                  "own_revocation": discovery(issuer.rstrip("/") + "/revoke/"),
                  "other_revocation": discovery(other_origin)}))
"""
ISSUER = "http://idp.invalid/application/o/hermes/"
OTHER_ORIGIN = "http://other.invalid/application/o/token/"
HTTPS_ISSUER = "https://idp.invalid/application/o/hermes/"
# the setting, whether issuer and client id are set, and what the patched plugins must answer
CASES = [
    ("", True, {"issuer": False, "other_origin": False, "https_issuer": True, "basic_off": True,
                "own_revocation": "issuer refused", "other_revocation": "issuer refused"}),
    ("true", True, {"issuer": True, "other_origin": False, "https_issuer": True, "basic_off": True,
                    "own_revocation": "accepted", "other_revocation": "refused"}),
    ("true", False, {"issuer": False, "other_origin": False, "https_issuer": True, "basic_off": False,
                     "own_revocation": "issuer refused", "other_revocation": "issuer refused"}),
    ("maybe", True, {"issuer": False, "other_origin": False, "https_issuer": False, "basic_off": True,
                     "own_revocation": "issuer refused", "other_revocation": "issuer refused"}),
]
SETTINGS = ("HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER", "HERMES_DASHBOARD_OIDC_ISSUER", "HERMES_DASHBOARD_OIDC_CLIENT_ID",
            "HERMES_DASHBOARD_BASIC_AUTH_USERNAME", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD",
            "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH", "HERMES_HOME")


class InstallError(Exception):
    pass


def patch(hermes):
    """Checks every upstream text first and changes no file when one differs."""
    findings, sources = [], {}
    for file, text, patched in PATCHES:
        path = hermes / file
        if path not in sources:
            try:
                sources[path] = path.read_text(encoding="utf-8")
            except OSError as error:
                sources[path] = None
                findings.append(f"{path} cannot be read: {error.strerror}")
        if sources[path] is None:
            continue
        found = sources[path].count(text)
        if found != 1:
            first = text.splitlines()[0]
            findings.append(f"{path} carries the upstream text that starts with {first!r} {found} times instead of 1; "
                            "upstream changed the code the sign-in patch replaces, check whether it still applies")
            continue
        sources[path] = sources[path].replace(text, patched)
    if findings:
        raise InstallError("\n".join(findings))
    for path, source in sources.items():
        path.write_text(source, encoding="utf-8")
    return list(sources)


def write_pth(module):
    site = Path(sysconfig.get_paths()["purelib"])
    (site / PTH).write_text(f"{module}\n", encoding="utf-8")
    return site / PTH


def check(hermes, home):
    for allow, configured, expected in CASES:
        environ = {key: value for key, value in os.environ.items() if key not in SETTINGS}
        environ.update(HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=allow, HERMES_HOME=home,
                       HERMES_DASHBOARD_BASIC_AUTH_USERNAME="build-check", HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="build-check")
        if configured:
            environ.update(HERMES_DASHBOARD_OIDC_ISSUER=ISSUER, HERMES_DASHBOARD_OIDC_CLIENT_ID="build-check")
        result = subprocess.run([sys.executable, "-c", CHECK, ISSUER, OTHER_ORIGIN, HTTPS_ISSUER], cwd=hermes, env=environ,
                                capture_output=True, text=True)
        if result.returncode != 0:
            raise InstallError(f"the check of the patched plugins failed:\n{result.stderr}")
        answer = json.loads(result.stdout.strip().splitlines()[-1])
        if answer != expected:
            raise InstallError(f"with {SETTINGS[0]}={allow!r} and OIDC {'set' if configured else 'unset'} "
                               f"the patched plugins answer {answer} instead of {expected}")


def main(argv):
    if len(argv) != 3:
        raise InstallError("usage: install.py <hermes directory> <module directory>")
    hermes, module = Path(argv[1]), Path(argv[2])
    for path in patch(hermes):
        print(f"install: {path} patched")
    pth = write_pth(module)
    with tempfile.TemporaryDirectory() as home:
        check(hermes, home)
    print(f"install: {pth} admits an http issuer only with HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true, "
          "checks the revocation address as the other addresses, "
          "and turns the password login off while OIDC is configured")


if __name__ == "__main__":
    try:
        main(sys.argv)
    except InstallError as error:
        sys.exit(f"install: {error}")
