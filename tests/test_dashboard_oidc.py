"""HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER and the password login beside OIDC:
the module the patched upstream plugins call, and the build patch, also on the
sign-in plugins of the hermes-agent version in the image (files/dashboard-oidc)."""
import importlib.util
import shutil
from pathlib import Path

import pytest

HOOK = Path(__file__).resolve().parents[1] / "files" / "dashboard-oidc"
spec = importlib.util.spec_from_file_location("hermes_dashboard_oidc", HOOK / "hermes_dashboard_oidc.py")
oidc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oidc)
spec = importlib.util.spec_from_file_location("install_dashboard_oidc", HOOK / "install.py")
install = importlib.util.module_from_spec(spec)
spec.loader.exec_module(install)

UPSTREAM = Path("/opt/hermes")
ISSUER = "http://authentik.example:9000/application/o/hermes/"


@pytest.mark.parametrize("value, flag", [(None, False), ("", False), ("  ", False), ("false", False),
                                         ("FALSE", False), ("true", True), (" True ", True)])
def test_flag_is_true_or_false(value, flag):
    assert oidc.parse_flag(value) is flag


@pytest.mark.parametrize("value", ["yes", "1", "on", "maybe", "true false"])
def test_other_value_names_the_setting(value):
    with pytest.raises(oidc.ConfigurationError) as wrong:
        oidc.parse_flag(value)
    assert str(wrong.value) == f"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER is {value!r}; it must be true or false"


@pytest.mark.parametrize("url", [ISSUER, "http://authentik.example:9000/application/o/token/",
                                 "HTTP://Authentik.Example:9000/application/o/hermes/jwks/"])
def test_http_on_the_origin_of_the_issuer_is_admitted_with_the_setting(url):
    environ = {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true", "HERMES_DASHBOARD_OIDC_ISSUER": ISSUER}
    assert oidc.http_admitted(url, environ, section={})


def test_default_port_counts_as_the_same_origin():
    environ = {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true"}
    assert oidc.http_admitted("http://swarm-01:80/auth/application/o/token/", environ,
                              issuer="http://swarm-01/auth/application/o/hermes/")


@pytest.mark.parametrize("url", ["http://other.example:9000/application/o/token/",
                                 "http://authentik.example/application/o/token/",
                                 "http://authentik.example:9001/application/o/token/",
                                 "https://authentik.example:9000/application/o/token/",
                                 "ftp://authentik.example:9000/application/o/token/",
                                 "http://authentik.example:bad/application/o/token/"])
def test_http_outside_the_origin_of_the_issuer_is_refused(url):
    environ = {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true", "HERMES_DASHBOARD_OIDC_ISSUER": ISSUER}
    assert not oidc.http_admitted(url, environ, section={})


@pytest.mark.parametrize("allow", [None, "", "false"])
def test_http_issuer_is_refused_without_the_setting(allow):
    environ = {"HERMES_DASHBOARD_OIDC_ISSUER": ISSUER}
    if allow is not None:
        environ["HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER"] = allow
    assert not oidc.http_admitted(ISSUER, environ, section={})


def test_https_issuer_admits_no_http_on_its_host():
    environ = {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true",
               "HERMES_DASHBOARD_OIDC_ISSUER": "https://authentik.example/application/o/hermes/"}
    assert not oidc.http_admitted("http://authentik.example/application/o/token/", environ, section={})


def test_without_an_issuer_nothing_is_admitted():
    assert not oidc.http_admitted(ISSUER, {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true"}, section={})


def test_issuer_of_config_yaml_counts_when_the_variable_is_unset():
    environ = {"HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER": "true"}
    assert oidc.http_admitted(ISSUER, environ, section={"issuer": ISSUER})


@pytest.mark.parametrize("environ, section, configured", [
    ({"HERMES_DASHBOARD_OIDC_ISSUER": ISSUER, "HERMES_DASHBOARD_OIDC_CLIENT_ID": "hermes"}, {}, True),
    ({"HERMES_DASHBOARD_OIDC_ISSUER": ISSUER}, {"client_id": "hermes"}, True),
    ({}, {"issuer": ISSUER, "client_id": "hermes"}, True),
    ({"HERMES_DASHBOARD_OIDC_ISSUER": ISSUER}, {}, False),
    ({"HERMES_DASHBOARD_OIDC_CLIENT_ID": "hermes"}, {}, False),
    ({"HERMES_DASHBOARD_OIDC_ISSUER": " ", "HERMES_DASHBOARD_OIDC_CLIENT_ID": "hermes"}, {}, False),
    ({}, {}, False),
])
def test_oidc_counts_as_configured_with_issuer_and_client_id(environ, section, configured):
    assert oidc.oidc_configured(environ, section) is configured


def upstream_tree(tmp_path, **changed):
    """The upstream texts the patches replace, those of one file one after the
    other, or changed."""
    files = {}
    for file, text, _ in install.PATCHES:
        files.setdefault(file, []).append(changed.get(file.split("/")[2], text))
    for file, texts in files.items():
        path = tmp_path / file
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("# before\n" + "".join(texts) + "# after\n", encoding="utf-8")
    return tmp_path


def test_patch_inserts_the_checks_into_the_counted_texts(tmp_path):
    tree = upstream_tree(tmp_path)
    patched = install.patch(tree)
    assert [path.relative_to(tree).as_posix() for path in patched] == [install.SELF_HOSTED, install.BASIC]
    self_hosted = (tree / install.SELF_HOSTED).read_text()
    assert self_hosted.count("    require_valid_setting()  # HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER is true, false or empty\n"
                             "    parsed = urllib.parse.urlparse(url)\n") == 1
    assert self_hosted.count("if admits_http(url, field):  # mwaeckerlin/hermes: HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER\n"
                             "        return url\n    raise ProviderError(") == 1
    assert self_hosted.count("            _require_https_or_loopback(url, field=key)\n"
                             '        if field("revocation_endpoint"):') == 1
    basic = (tree / install.BASIC).read_text()
    assert basic.startswith("# before\ndef _settings() -> dict:\n")
    assert basic.count("    if basic_login_off():\n        raise SkipRegistration(BASIC_OFF_REASON") == 1
    assert basic.endswith("# after\n")


@pytest.mark.parametrize("name, file", [("self_hosted", install.SELF_HOSTED), ("basic", install.BASIC)])
def test_changed_upstream_stops_the_build_and_changes_nothing(tmp_path, name, file):
    tree = upstream_tree(tmp_path, **{name: "def changed_upstream():\n    pass\n"})
    before = {path: path.read_text() for path in tree.rglob("*.py")}
    with pytest.raises(install.InstallError) as changed:
        install.patch(tree)
    assert f"{file} carries the upstream text that starts with" in str(changed.value)
    assert "0 times instead of 1" in str(changed.value)
    assert {path: path.read_text() for path in tree.rglob("*.py")} == before


def test_upstream_text_twice_stops_the_build(tmp_path):
    tree = upstream_tree(tmp_path, basic=install.BASIC_TEXT * 2)
    with pytest.raises(install.InstallError) as twice:
        install.patch(tree)
    assert "2 times instead of 1" in str(twice.value)


def test_missing_upstream_file_stops_the_build(tmp_path):
    with pytest.raises(install.InstallError) as missing:
        install.patch(tmp_path)
    assert str(missing.value).count("cannot be read") == len({file for file, _, _ in install.PATCHES})


def test_patch_and_check_on_the_sign_in_plugins_of_the_image(tmp_path, monkeypatch):
    """The plugins of the hermes-agent version in the image, patched in a copy:
    a fresh python admits the http issuer only with the setting, refuses every
    issuer on a malformed setting, refuses a revocation address of another
    http origin in the discovery document, and turns the password login off
    while OIDC is configured (install.CASES)."""
    plugins = tmp_path / "plugins"
    shutil.copytree(UPSTREAM / "plugins" / "dashboard_auth", plugins / "dashboard_auth")
    if (UPSTREAM / "plugins" / "__init__.py").exists():
        shutil.copy(UPSTREAM / "plugins" / "__init__.py", plugins / "__init__.py")
    install.patch(tmp_path)
    monkeypatch.setenv("PYTHONPATH", f"{HOOK}:{UPSTREAM}")
    home = tmp_path / "home"
    home.mkdir()
    install.check(tmp_path, str(home))
