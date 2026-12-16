"""Sign-in at an Authentik on the host of the dashboard, as production runs it:
one Traefik routes /auth to Authentik, which serves below /auth, and /hermes to
the dashboard below HERMES_BASE_PATH=/hermes.

Regression: the dashboard put /hermes in front of the address of Authentik, so
the browser went to /hermes/auth/application/o/authorize/ instead of
/auth/application/o/authorize/ and came back to /hermes/login.
"""
from urllib.parse import urlparse

from playwright.sync_api import Page, expect

from conftest import APP_URL, AT_AUTHENTIK, AUTHENTIK_URL, PREFIX, USERNAME, mounted, sign_in_at_authentik, start_login


def test_sign_in_starts_at_authentik_below_auth():
    # start_login requires the redirect to AUTHENTIK_URL/application/o/authorize/
    # with the callback of the dashboard below /hermes
    start_login()


def test_sign_in_through_authentik_on_the_same_host_reaches_the_dashboard(browser_page: Page):
    page = browser_page
    requested = []
    page.on("request", lambda request: requested.append(request.url))
    page.goto(APP_URL + "/")
    expect(page).to_have_url(AT_AUTHENTIK)
    assert any(url.startswith(AUTHENTIK_URL + "/application/o/authorize/") for url in requested), requested
    assert not [url for url in requested if urlparse(url).path.startswith(PREFIX + "/auth/application/")], requested
    sign_in_at_authentik(page)
    mounted(page)
    assert PREFIX + "/login" not in [urlparse(url).path for url in requested], requested
    me = page.request.get(APP_URL + "/api/auth/me")
    assert me.status == 200, me.text()
    assert me.json()["user_id"] == USERNAME, me.json()

    # the logout of the dashboard redirects to its own login page below
    # /hermes, never to Authentik, and ends the session
    origin = f"{urlparse(APP_URL).scheme}://{urlparse(APP_URL).netloc}"
    logout = page.request.post(APP_URL + "/auth/logout", headers={"Origin": origin}, max_redirects=0)
    assert logout.status == 302, f"{logout.status}: {logout.text()[:300]}"
    assert logout.headers["location"] == PREFIX + "/login", logout.headers
    assert page.request.get(APP_URL + "/api/auth/me").status == 401
