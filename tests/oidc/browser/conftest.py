"""Shared settings of the OIDC suite: addresses, readiness, the sign-in at Authentik.

The browser reaches the dashboard through Traefik as APP_URL and Authentik by
its service name, the issuer the dashboard discovers, so the browser and the
dashboard see the same addresses.
"""
import os
import re
import time
from urllib.parse import parse_qs, urlparse

import pytest
import requests
from playwright.sync_api import Page, expect

APP_URL = os.environ["APP_URL"].rstrip("/")
PREFIX = urlparse(APP_URL).path
APP_ORIGIN = urlparse(APP_URL).netloc
AUTHENTIK_URL = os.environ["AUTHENTIK_URL"].rstrip("/")
ISSUER = os.environ["ISSUER"]
USERNAME = os.environ["OIDC_USERNAME"]
PASSWORD = os.environ["OIDC_USER_PASSWORD"]
BASIC_USERNAME = os.environ["BASIC_USERNAME"]
BASIC_PASSWORD = os.environ["OIDC_BASIC_PASSWORD"]

# Authentik migrates its database at the first start, and its worker applies
# the blueprint after that
STARTUP_BOUND = 900
# an Authentik page renders its flow with several API calls
PAGE_TIMEOUT_MS = 60_000

AT_AUTHENTIK = re.compile("^" + re.escape(AUTHENTIK_URL) + "/")


def _wait(url, deadline):
    last = None
    while time.time() < deadline:
        try:
            response = requests.get(url, timeout=10)
            if response.status_code == 200:
                return
            last = f"status {response.status_code}: {response.text[:200]}"
        except requests.RequestException as error:
            last = error
        time.sleep(2)
    raise TimeoutError(f"{url} did not answer 200 within {STARTUP_BOUND}s: {last}")


@pytest.fixture(scope="session", autouse=True)
def stack_ready():
    deadline = time.time() + STARTUP_BOUND
    _wait(ISSUER + ".well-known/openid-configuration", deadline)
    _wait(APP_URL + "/api/auth/providers", deadline)


@pytest.fixture
def browser_page(page: Page):
    page.set_default_timeout(PAGE_TIMEOUT_MS)
    expect.set_options(timeout=PAGE_TIMEOUT_MS)
    return page


def sign_in_at_authentik(page: Page) -> None:
    """The page stands at Authentik: user name, password, and back to the dashboard."""
    expect(page).to_have_url(AT_AUTHENTIK)
    uid = page.locator('input[name="uidField"]')
    uid.fill(USERNAME)
    uid.press("Enter")
    password = page.locator('ak-stage-password input[type="password"]')
    password.fill(PASSWORD)
    password.press("Enter")
    page.wait_for_url(lambda url: url.startswith(APP_URL + "/") and urlparse(url).path == PREFIX + "/")


def mounted(page: Page) -> None:
    page.wait_for_function("document.getElementById('root') && document.getElementById('root').children.length > 0")


def start_login():
    """A client that starts the sign-in at the dashboard: the session with the
    state cookie the dashboard set, and the state it sent to Authentik."""
    session = requests.Session()
    response = session.get(APP_URL + "/auth/login", params={"provider": "self-hosted"}, allow_redirects=False, timeout=30)
    assert response.status_code == 302, f"{response.status_code}: {response.text[:300]}"
    location = response.headers["location"]
    assert location.startswith(AUTHENTIK_URL + "/application/o/authorize/"), location
    query = parse_qs(urlparse(location).query)
    assert query["redirect_uri"] == [APP_URL + "/auth/callback"], query
    assert query["code_challenge_method"] == ["S256"], query
    return session, query["state"][0]
