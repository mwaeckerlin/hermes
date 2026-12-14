"""The banner of the plugin subscriptions in Chromium and Firefox: the link of
LITELLM_SUBSCRIPTION_LOGIN_URL below the base path /hermes and at the root,
the new tab it opens, and no banner without the variable."""
from urllib.parse import urlparse

import requests

from conftest import APP, BANNER_LINK as LINK, LOGIN_URL, LOGIN_URL_API as API, PREFIX, ROOT_URL, WITHOUT_LOGIN_URL, click_tab, open_tabs


def banner_on(context, address, prefix):
    """Opens the address in the signed-in context and returns the page and
    what open_tabs() found: the tabs of the plugin list and the answer of the
    plugin API the banner asked."""
    page = context.new_page()
    return page, open_tabs(page, address, prefix)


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
    page, opened = banner_on(context, APP, PREFIX)
    answer = opened.banner
    assert answer.status == 200 and answer.json() == {"url": LOGIN_URL}, answer.status
    check_link(context, page)
    page.close()


def test_banner_stands_on_every_page_below_the_base_path(signed_in_below_base_path):
    context, _ = signed_in_below_base_path
    page, opened = banner_on(context, APP + "todo", PREFIX)
    click_tab(page, opened.tabs, "Pairing")
    page.wait_for_url(lambda url: urlparse(url).path != PREFIX + "/todo", timeout=30000)
    page.get_by_role("link", name=LINK, exact=True).wait_for(state="visible", timeout=30000)
    page.close()


def test_banner_links_to_the_login_at_the_root(signed_in_at_root):
    context, _ = signed_in_at_root
    page, opened = banner_on(context, ROOT_URL + "/", "")
    answer = opened.banner
    assert answer.status == 200 and answer.json() == {"url": LOGIN_URL}, answer.status
    check_link(context, page)
    page.close()


def test_no_banner_without_the_variable(signed_in_without_login_url):
    context, _ = signed_in_without_login_url
    page, opened = banner_on(context, WITHOUT_LOGIN_URL + "/", "")
    answer = opened.banner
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
