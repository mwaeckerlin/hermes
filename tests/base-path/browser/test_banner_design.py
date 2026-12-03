"""The banner of the plugin subscriptions in each theme of the dashboard, at
the width of a desktop and of a phone: it stays inside the window, its label
and its link do not overlap, and it takes its colours from the theme's tokens.
Each state is captured to SCREENSHOT_DIR when the variable names a directory,
for the review of its design."""
import os

import pytest

from conftest import APP, mounted

LINK = "Sign in"
# default is the dark theme the dashboard starts with, nous-blue a light one
THEMES = ["default", "nous-blue"]
VIEWPORTS = {"desktop": {"width": 1280, "height": 800}, "phone": {"width": 400, "height": 800}}
SCREENSHOT_DIR = os.environ.get("SCREENSHOT_DIR", "")

# the computed colour of a CSS value, resolved by the browser the way the
# banner's own declarations are
RESOLVED = """value => {
    const probe = document.createElement('span');
    probe.style.color = value;
    document.body.appendChild(probe);
    const color = getComputedStyle(probe).color;
    probe.remove();
    return color;
}"""

GEOMETRY = """banner => {
    const box = element => element.getBoundingClientRect();
    const [label, link] = [banner.querySelector('span'), banner.querySelector('a')];
    const style = getComputedStyle(banner);
    return {
        banner: box(banner).toJSON(), label: box(label).toJSON(), link: box(link).toJSON(),
        scrollWidth: document.documentElement.scrollWidth, clientWidth: document.documentElement.clientWidth,
        color: style.color, border: style.borderBottomColor, linkColor: getComputedStyle(link).color,
    };
}"""


def overlap(a, b):
    return a["x"] < b["x"] + b["width"] and b["x"] < a["x"] + a["width"] and a["y"] < b["y"] + b["height"] and b["y"] < a["y"] + a["height"]


@pytest.fixture(scope="module")
def themed(signed_in_below_base_path):
    context, _ = signed_in_below_base_path
    yield context
    # the theme is a setting of the dashboard; the next test finds the default
    context.request.put(APP + "api/dashboard/theme", data={"name": "default"})


@pytest.mark.parametrize("viewport", list(VIEWPORTS))
@pytest.mark.parametrize("theme", THEMES)
def test_banner_fits_and_takes_the_theme_colours(themed, browser, theme, viewport):
    answer = themed.request.put(APP + "api/dashboard/theme", data={"name": theme})
    assert answer.ok, f"setting the theme {theme} answered {answer.status}"
    page = themed.new_page()
    page.set_viewport_size(VIEWPORTS[viewport])
    page.goto(APP)
    mounted(page)
    link = page.get_by_role("link", name=LINK, exact=True)
    link.wait_for(state="visible", timeout=30000)
    page.wait_for_load_state("networkidle")
    page.evaluate("document.fonts.ready")
    banner = page.locator(".hermes-subscriptions-banner")
    measured = banner.evaluate(GEOMETRY)
    if SCREENSHOT_DIR:
        name = f"{browser.browser_type.name}-{theme}-{viewport}"
        page.screenshot(path=os.path.join(SCREENSHOT_DIR, name + ".png"))
        banner.screenshot(path=os.path.join(SCREENSHOT_DIR, name + "-banner.png"))
    page_width = measured["clientWidth"]
    assert measured["scrollWidth"] <= page_width, f"the page scrolls sideways: {measured}"
    for part in ("banner", "label", "link"):
        box = measured[part]
        assert box["x"] >= 0 and box["x"] + box["width"] <= page_width + 0.5, f"{part} leaves the window: {measured}"
    assert not overlap(measured["label"], measured["link"]), f"label and link overlap: {measured}"
    assert measured["color"] == page.evaluate(RESOLVED, "var(--color-muted-foreground)"), measured
    assert measured["linkColor"] == page.evaluate(RESOLVED, "var(--color-primary)"), measured
    assert measured["border"] == page.evaluate(RESOLVED, "var(--color-border)"), measured
    page.close()
