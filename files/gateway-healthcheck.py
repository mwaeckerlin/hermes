#!/usr/bin/env python3
"""The HEALTHCHECK of the gateway image.

The gateway is healthy when three things hold:

- the plugin sandbox-paths registered in hermes of `gateway run` since this
  start: in that process alone it writes the process id to its MARKER, and
  files/gateway-entrypoint.sh removes MARKER before hermes starts. The id must
  name a running process of `gateway run`, so a MARKER of another process does
  not count. hermes can load its plugins from a config.yaml that the dashboard
  rewrote after the entrypoint checked it; then hermes runs without the plugin,
  and Swarm replaces the unhealthy task.
- config.yaml still enables the plugin, so a reload of the plugins keeps it.
- the API server answers /health at the address the entrypoint wrote.
"""
import importlib.util
import os
import pathlib
import sys
import urllib.request

from ruamel.yaml import YAML

PLUGIN_FILE = "/opt/hermes/plugins/sandbox-paths/__init__.py"
API_SERVER_HOST = pathlib.Path("/run/hermes-api-server-host")


def load_plugin():
    """The module of the plugin, for its MARKER and its reading of `gateway run`."""
    spec = importlib.util.spec_from_file_location("sandbox_paths_healthcheck", PLUGIN_FILE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def plugin_problem(plugin):
    """Why the plugin does not guard the file tools of this gateway, or None."""
    marker = pathlib.Path(plugin.MARKER)
    if not marker.exists():
        return (f"the plugin {plugin.NAME} has not registered in hermes since the start ({marker} is missing); "
                f"hermes runs without it, and its file tools can write in the folders of the agent's state")
    pid = marker.read_text().strip()
    argv = []
    if pid.isdigit():
        try:
            argv = [arg.decode(errors="replace") for arg in pathlib.Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")]
        except OSError:
            pass
    if not plugin.is_gateway_run(argv):
        return (f"{marker} names process {pid!r}, which is no running `hermes gateway run`; the plugin "
                f"{plugin.NAME} has not registered in hermes of the gateway since the start")
    config = pathlib.Path(os.environ.get("HERMES_HOME", "/opt/data"), "config.yaml")
    try:
        with config.open() as stream:
            data = YAML(typ="safe").load(stream) or {}
    except Exception as error:
        return f"{config} cannot be read: {error}"
    plugins = data.get("plugins") if isinstance(data, dict) else None
    plugins = plugins if isinstance(plugins, dict) else {}
    if plugin.NAME not in (plugins.get("enabled") or []) or plugin.NAME in (plugins.get("disabled") or []):
        return (f"{config} does not enable the plugin {plugin.NAME} in plugins.enabled; "
                f"the next reload of the plugins drops it")
    return None


problem = plugin_problem(load_plugin())
if problem:
    print(problem)
    sys.exit(1)
host = API_SERVER_HOST.read_text().strip() if API_SERVER_HOST.exists() else ""
host = "127.0.0.1" if host in ("", "0.0.0.0", "::") else f"[{host}]" if ":" in host else host
try:
    print(urllib.request.urlopen(f"http://{host}:8642/health", timeout=5).read().decode()[:200])
except Exception as error:
    print(f"gateway API server on {host}:8642 not answering /health: {error}")
    sys.exit(1)
