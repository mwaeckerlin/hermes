"""Sign-in at Authentik over plain http, below the base path /hermes.

The dashboard carries the issuer, HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true,
the client id and secret as Docker secrets, and the password login of a
basic-auth user, which OIDC turns off.
"""
from urllib.parse import urlparse

import requests
from playwright.sync_api import Page, expect

from conftest import (APP_ORIGIN, APP_URL, AT_AUTHENTIK, AUTHENTIK_URL, BASIC_PASSWORD, BASIC_USERNAME, PREFIX,
                      USERNAME, mounted, sign_in_at_authentik, start_login)

SESSION_COOKIE = "hermes_session_at"


def hermes_paths(urls):
    return [urlparse(url).path for url in urls if urlparse(url).netloc == APP_ORIGIN]


def test_dashboard_opens_through_authentik_without_a_form(browser_page: Page):
    page = browser_page
    requested = []
    page.on("request", lambda request: requested.append(request.url))
    page.goto(APP_URL + "/")
    # the gate sends the browser on to Authentik at once, with no page of its own
    expect(page).to_have_url(AT_AUTHENTIK)
    assert hermes_paths(requested) == [PREFIX + "/", PREFIX + "/auth/login"], requested
    assert any(url.startswith(AUTHENTIK_URL + "/application/o/authorize/") for url in requested), requested
    sign_in_at_authentik(page)
    mounted(page)
    paths = hermes_paths(requested)
    assert PREFIX + "/auth/callback" in paths, paths
    assert PREFIX + "/login" not in paths, paths
    assert PREFIX + "/auth/password-login" not in paths, paths
    expect(page.locator('input[type="password"]')).to_have_count(0)

    # the dashboard knows the user of Authentik
    me = page.request.get(APP_URL + "/api/auth/me")
    assert me.status == 200, me.text()
    identity = me.json()
    assert identity["provider"] == "self-hosted", identity
    assert identity["user_id"] == USERNAME, identity
    assert identity["display_name"] == "Hermes Operator", identity
    assert identity["email"] == "operator@example.org", identity

    # the session cookies work over http: no Secure flag, no __Host- or
    # __Secure- name, HttpOnly, below the base path
    cookies = {cookie["name"]: cookie for cookie in page.context.cookies(APP_URL + "/")}
    assert SESSION_COOKIE in cookies, sorted(cookies)
    session = cookies[SESSION_COOKIE]
    assert session["path"] == PREFIX, session
    assert session["httpOnly"] is True, session
    hermes_cookies = [cookie for name, cookie in cookies.items() if "hermes_" in name]
    assert all(cookie["secure"] is False for cookie in hermes_cookies), hermes_cookies
    assert not [name for name in cookies if name.startswith(("__Host-", "__Secure-"))], sorted(cookies)

    # a reload keeps the session and stays in the dashboard, which moves from
    # its root on to a page of its own, such as /hermes/sessions
    before_reload = len(requested)
    page.reload()
    mounted(page)
    path = urlparse(page.url).path
    assert path.startswith(PREFIX + "/") and not path.startswith(PREFIX + "/login"), page.url
    assert not [url for url in requested[before_reload:] if AT_AUTHENTIK.match(url)], requested[before_reload:]
    assert PREFIX + "/login" not in hermes_paths(requested[before_reload:]), requested[before_reload:]
    assert page.request.get(APP_URL + "/api/auth/me").status == 200


def test_no_password_provider_is_active():
    providers = requests.get(APP_URL + "/api/auth/providers", timeout=30)
    assert providers.status_code == 200, providers.text
    listed = providers.json()["providers"]
    assert [provider["name"] for provider in listed] == ["self-hosted"], listed
    assert not any(provider["supports_password"] for provider in listed), listed
    # the user and password of the basic-auth login the dashboard carries open nothing
    login = requests.post(APP_URL + "/auth/password-login", timeout=30,
                          json={"provider": "basic", "username": BASIC_USERNAME, "password": BASIC_PASSWORD})
    assert login.status_code == 404, f"{login.status_code}: {login.text[:300]}"
    assert SESSION_COOKIE not in login.cookies


def test_callback_with_a_wrong_state_is_refused():
    session, state = start_login()
    answer = session.get(APP_URL + "/auth/callback", params={"code": "unused", "state": state + "-wrong"},
                         allow_redirects=False, timeout=30)
    assert answer.status_code == 400, f"{answer.status_code}: {answer.text[:300]}"
    assert answer.json()["detail"] == "OAuth state mismatch (CSRF check failed)"
    assert SESSION_COOKIE not in answer.cookies
    assert session.get(APP_URL + "/api/auth/me", timeout=30).status_code == 401


def test_callback_without_the_state_cookie_is_refused():
    _, state = start_login()
    answer = requests.get(APP_URL + "/auth/callback", params={"code": "unused", "state": state},
                          allow_redirects=False, timeout=30)
    assert answer.status_code == 400, f"{answer.status_code}: {answer.text[:300]}"
    assert answer.json()["detail"] == "Missing PKCE state cookie"
    assert SESSION_COOKIE not in answer.cookies


def test_callback_with_a_code_authentik_did_not_issue_is_refused():
    session, state = start_login()
    answer = session.get(APP_URL + "/auth/callback", params={"code": "not-issued-by-authentik", "state": state},
                         allow_redirects=False, timeout=30)
    # Authentik's token endpoint refuses the code itself with invalid_grant, and
    # a refused client secret with invalid_client, so the test tells them apart
    assert answer.status_code == 400, f"{answer.status_code}: {answer.text[:300]}"
    detail = answer.json()["detail"]
    assert detail.startswith("Invalid code: ") and detail.endswith(": invalid_grant"), answer.text
    assert SESSION_COOKIE not in answer.cookies
    assert session.get(APP_URL + "/api/auth/me", timeout=30).status_code == 401
