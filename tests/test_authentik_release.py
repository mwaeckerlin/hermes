"""The release lookup of the OIDC test stack (tests/oidc/authentik-release.py):
the GitHub token goes to the https address of GitHub alone, and a redirect to
another host carries no token, through urllib's own redirect handling."""
import email.message
import importlib.util
import io
from pathlib import Path

import pytest

spec = importlib.util.spec_from_file_location(
    "authentik_release", Path(__file__).resolve().parent / "oidc" / "authentik-release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

TOKEN = "synthetic-release-token"


def redirected(request, location):
    """The request urllib's redirect handler makes from request for a 302 to location."""
    headers = email.message.Message()
    headers["Location"] = location
    return release.urllib.request.HTTPRedirectHandler().redirect_request(
        request, io.BytesIO(), 302, "Found", headers, location)


def test_token_goes_to_github():
    request = release.release_request(release.RELEASES, TOKEN)
    assert request.get_header("Authorization") == f"Bearer {TOKEN}"


def test_redirect_to_another_host_gets_no_token():
    request = release.release_request(release.RELEASES, TOKEN)
    follow = redirected(request, "https://elsewhere.invalid/releases/latest")
    assert follow.full_url == "https://elsewhere.invalid/releases/latest"
    assert follow.get_header("Authorization") is None
    assert TOKEN not in repr(follow.header_items())


def test_without_a_token_no_authorization_is_sent():
    assert release.release_request(release.RELEASES, "").get_header("Authorization") is None


@pytest.mark.parametrize("url", ["http://api.github.com/repos/goauthentik/authentik/releases/latest",
                                 "file:///etc/hostname"])
def test_address_other_than_https_is_refused(url):
    with pytest.raises(ValueError) as refused:
        release.release_request(url, TOKEN)
    assert url in str(refused.value)
