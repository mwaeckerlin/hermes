"""A sign-in at Authentik outlasts a restart of the dashboard.

tests/run-oidc.sh runs the two tests one after the other against the dashboard
with the sign-in at Authentik alone, with no basic-auth user, password or
secret, and recreates its container in between. The first signs in and keeps
the browser state in the volume /state; the second opens the dashboard with
that state in a new browser context.
"""
import json
from pathlib import Path
from urllib.parse import urlparse

from playwright.sync_api import Browser, Page, expect

from conftest import APP_ORIGIN, APP_URL, AT_AUTHENTIK, PAGE_TIMEOUT_MS, PREFIX, USERNAME, mounted, sign_in_at_authentik

SESSION_COOKIE = "hermes_session_at"
STATE = Path("/state")


def state_file(browser_name: str) -> Path:
    return STATE / f"{browser_name}.json"


def session_cookie(page: Page) -> str:
    cookies = {cookie["name"]: cookie["value"] for cookie in page.context.cookies(APP_URL + "/")}
    assert SESSION_COOKIE in cookies, sorted(cookies)
    return cookies[SESSION_COOKIE]


def test_sign_in_before_the_restart(browser_page: Page, browser_name: str):
    page = browser_page
    page.goto(APP_URL + "/")
    sign_in_at_authentik(page)
    mounted(page)
    me = page.request.get(APP_URL + "/api/auth/me")
    assert me.status == 200, me.text()
    assert me.json()["user_id"] == USERNAME, me.json()
    session_cookie(page)
    page.context.storage_state(path=str(state_file(browser_name)))


def test_session_survives_the_restart(browser: Browser, browser_name: str):
    saved = json.loads(state_file(browser_name).read_text())
    before = [cookie["value"] for cookie in saved["cookies"] if cookie["name"] == SESSION_COOKIE]
    assert len(before) == 1, [cookie["name"] for cookie in saved["cookies"]]
    context = browser.new_context(storage_state=saved)
    try:
        page = context.new_page()
        page.set_default_timeout(PAGE_TIMEOUT_MS)
        expect.set_options(timeout=PAGE_TIMEOUT_MS)
        requested = []
        page.on("request", lambda request: requested.append(request.url))
        page.goto(APP_URL + "/")
        mounted(page)
        # the new container accepts the session as it stands: no trip to
        # Authentik, no sign-in page, no new session
        assert not [url for url in requested if AT_AUTHENTIK.match(url)], requested
        paths = [urlparse(url).path for url in requested if urlparse(url).netloc == APP_ORIGIN]
        assert not [path for path in paths if path.startswith((PREFIX + "/login", PREFIX + "/auth/"))], paths
        me = page.request.get(APP_URL + "/api/auth/me")
        assert me.status == 200, me.text()
        assert me.json()["user_id"] == USERNAME, me.json()
        assert session_cookie(page) == before[0]
    finally:
        context.close()
