"""Installs hermes_subscription_login_url into the hermes virtualenv.

Run by Dockerfile.gateway and Dockerfile.dashboard with the virtualenv's python:

    install.py <module directory> [--start-check]

1. hermes-subscription-login.pth in the site-packages of the virtualenv puts
   the module directory on the path of every python of the virtualenv, so the
   dashboard plugin `subscriptions` and the gateway plugin
   `subscription-login` import the same parser.
2. --start-check (dashboard): the .pth also calls install(), and a fresh
   python of the virtualenv proves that a malformed
   LITELLM_SUBSCRIPTION_LOGIN_URL stops uvicorn's Config.load with the
   message, and that a valid or unset one does not.
"""
import os
import subprocess
import sys
import sysconfig
from pathlib import Path

PTH = "hermes-subscription-login.pth"
VARIABLE = "LITELLM_SUBSCRIPTION_LOGIN_URL"

CHECK = """
import uvicorn.config
async def app(scope, receive, send):
    pass
config = uvicorn.config.Config(app)
config.load()
print("loaded")
"""


class InstallError(Exception):
    pass


def write_pth(directory, start_check):
    site = Path(sysconfig.get_paths()["purelib"])
    lines = [str(directory)]
    if start_check:
        lines.append("import hermes_subscription_login_url; hermes_subscription_login_url.install()")
    (site / PTH).write_text("\n".join(lines) + "\n", encoding="utf-8")
    return site / PTH


def start(value):
    environ = {key: item for key, item in os.environ.items() if key != VARIABLE}
    if value is not None:
        environ[VARIABLE] = value
    return subprocess.run([sys.executable, "-c", CHECK], env=environ, capture_output=True, text=True)


def main(argv):
    if len(argv) not in (2, 3) or (len(argv) == 3 and argv[2] != "--start-check"):
        raise InstallError("usage: install.py <module directory> [--start-check]")
    directory, start_check = Path(argv[1]), len(argv) == 3
    pth = write_pth(directory, start_check)
    imported = subprocess.run([sys.executable, "-c", "import hermes_subscription_login_url"], capture_output=True, text=True)
    if imported.returncode != 0:
        raise InstallError(f"{pth} is installed, but a fresh python cannot import hermes_subscription_login_url:\n{imported.stderr}")
    print(f"install.py: {pth} puts {directory} on the path")
    if not start_check:
        return
    for value in (None, "https://litellm.example.org/mysubs"):
        result = start(value)
        if result.returncode != 0 or result.stdout.strip() != "loaded":
            raise InstallError(f"uvicorn does not start with {VARIABLE}={value!r}:\n{result.stderr}")
    result = start("litellm.example.org/mysubs")
    if result.returncode == 0 or f"configuration error: {VARIABLE} is" not in result.stderr:
        raise InstallError(f"uvicorn starts with a malformed {VARIABLE}:\n{result.stdout}{result.stderr}")
    print(f"install.py: {pth} stops the dashboard on a malformed {VARIABLE}")


if __name__ == "__main__":
    try:
        main(sys.argv)
    except InstallError as error:
        sys.exit(f"install.py: {error}")
