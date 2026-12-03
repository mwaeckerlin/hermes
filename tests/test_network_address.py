"""files/network-address.py, as the gateway image runs it: a malformed name
and a name that leads to the loopback address, out of every network of the
container, stop with a message that names the setting."""
import subprocess
import sys
from pathlib import Path

SCRIPT = Path("/network-address.py")


def run(*args):
    return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, timeout=120)


def test_malformed_name_names_the_setting():
    result = run("HERMES_API_SERVER_ALIAS", "a/b")
    assert result.returncode == 1, result
    assert "ERROR: HERMES_API_SERVER_ALIAS is 'a/b'; it must be a host name" in result.stderr, result.stderr


def test_name_of_the_loopback_address_is_refused():
    result = run("HERMES_API_SERVER_ALIAS", "localhost")
    assert result.returncode == 1, result
    assert "ERROR: HERMES_API_SERVER_ALIAS is 'localhost', which resolves to 127.0.0.1" in result.stderr, result.stderr
    assert result.stdout == "", result.stdout
