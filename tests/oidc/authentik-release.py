#!/usr/bin/env python3
"""Prints the version of the newest release of Authentik, such as 2026.8.7.

Authentik tags its server image with the version of each release and carries
no tag `latest`, so tests/run-oidc.sh builds its identity provider from the
image of the newest release that GitHub names. With GITHUB_TOKEN set and not
empty, as in a CI job, the request is authenticated; the token goes to the
https address of GitHub alone and to no address a redirect leads to.

Usage: tests/oidc/authentik-release.py
"""
import http.client
import json
import os
import sys
import urllib.parse
import urllib.request

RELEASES = "https://api.github.com/repos/goauthentik/authentik/releases/latest"


def release_request(url, token):
    """The request for the newest release at the https address url; the token,
    when set, as a header urllib does not carry over a redirect."""
    if urllib.parse.urlsplit(url).scheme != "https":
        raise ValueError(f"the release address {url} is no https address")
    request = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json",
                                                   "User-Agent": "authentik-release-check"})
    if token:
        request.add_unredirected_header("Authorization", f"Bearer {token}")
    return request


def main():
    request = release_request(RELEASES, os.environ.get("GITHUB_TOKEN", "").strip())
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            tag = json.load(response)["tag_name"]
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError) as error:
        sys.exit(f"GitHub does not name the newest release of Authentik at {RELEASES}: {error}")
    # the releases are tagged version/<version>
    version = tag.rpartition("/")[2] if isinstance(tag, str) else ""
    if not version[:1].isdigit():
        sys.exit(f"the newest release of Authentik carries the tag {tag}, which names no version")
    print(version)


if __name__ == "__main__":
    main()
