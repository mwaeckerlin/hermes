"""The banner of the plugin subscriptions in Chromium and Firefox: the link of
LITELLM_SUBSCRIPTION_LOGIN_URL below the base path /hermes and at the root,
the new tab it opens, and no banner without the variable."""
from urllib.parse import urlparse

import requests

from conftest import APP, LOGIN_URL, PREFIX, ROOT_URL, WITHOUT_LOGIN_URL, mounted

LINK = "Sign in"
API = "/api/plugins/subscriptions/login-url"


def banner_on(context, address, api_path):
    """Opens the address in the signed-in context and returns the page and the
    answer of the plugin API the banner asked."""
    page = context.new_page()
    with page.expect_response(lambda response: urlparse(response.url).path == api_path) as answer:
        page.goto(address)
    mounted(page)
    return page, answer.value


def check_link(context, page):
    link = page.get_by_role("link", name=LINK, exact=True)
    link.wait_for(state="visible", timeout=30000)
    assert link.count() == 1
    assert link.get_attribute("href") == LOGIN_URL
    assert link.get_attribute("target") == "_blank"
    assert link.get_attribute("rel") == "noopener noreferrer"
    # it looks like a link: the plugin's stylesheet underlines it
    assert link.evaluate("element => getComputedStyle(element).textDecorationLine") == "underline"
    with context.expect_page() as opened:
        link.click()
    tab = opened.value
    tab.wait_for_load_state()
    assert tab.url == LOGIN_URL, tab.url
    assert tab.evaluate("() => window.opener") is None
    tab.close()


def test_banner_links_to_the_login_below_the_base_path(signed_in_below_base_path):
    context, _ = signed_in_below_base_path
    page, answer = banner_on(context, APP, PREFIX + API)
    assert answer.status == 200 and answer.json() == {"url": LOGIN_URL}, answer.status
    check_link(context, page)
    page.close()


def test_banner_stands_on_every_page_below_the_base_path(signed_in_below_base_path):
    context, _ = signed_in_below_base_path
    page, _ = banner_on(context, APP + "todo", PREFIX + API)
    page.get_by_role("link", name=LINK, exact=True).wait_for(state="visible", timeout=30000)
    page.get_by_role("link", name="Pairing").first.click()
    page.wait_for_url(lambda url: urlparse(url).path != PREFIX + "/todo", timeout=30000)
    page.get_by_role("link", name=LINK, exact=True).wait_for(state="visible", timeout=30000)
    page.close()


def test_banner_links_to_the_login_at_the_root(signed_in_at_root):
    context, _ = signed_in_at_root
    page, answer = banner_on(context, ROOT_URL + "/", API)
    assert answer.status == 200 and answer.json() == {"url": LOGIN_URL}, answer.status
    check_link(context, page)
    page.close()


def test_no_banner_without_the_variable(signed_in_without_login_url):
    context, _ = signed_in_without_login_url
    page, answer = banner_on(context, WITHOUT_LOGIN_URL + "/", API)
    assert answer.status == 200 and answer.json() == {"url": ""}, answer.status
    page.wait_for_load_state("networkidle")
    assert page.get_by_role("link", name=LINK).count() == 0
    assert page.locator(".hermes-subscriptions-banner").count() == 0
    page.close()


def test_login_url_api_answers_behind_the_login(api_at_root, api_below_base_path, api_without_login_url):
    assert requests.get(ROOT_URL + API, timeout=10).status_code == 401
    assert api_at_root.get(ROOT_URL + API, timeout=10).json() == {"url": LOGIN_URL}
    assert api_below_base_path.get(APP + API.lstrip("/"), timeout=10).json() == {"url": LOGIN_URL}
    assert api_without_login_url.get(WITHOUT_LOGIN_URL + API, timeout=10).json() == {"url": ""}
