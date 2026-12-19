#!/usr/bin/env python3
"""Refuse the start when the plugin sandbox-paths does not load.

Usage: check-sandbox-paths.py, as the user hermes, with the environment and
config.yaml of the gateway.

With the terminal backend ssh, HERMES_WRITE_SAFE_ROOT lets hermes' file tools
write in the agent's home in the sandbox; only the plugin keeps them out of the
folders of the agent's state and keeps the writers on the gateway's own disk out
of that home. hermes starts without a plugin it cannot load, so this check
discovers the plugins the way hermes does at its start and stops the start
unless sandbox-paths is enabled, loaded without an error and holds its hook.
The file the plugin writes when it registers stays behind; the entrypoint
removes it before hermes starts.
"""
import sys

from hermes_cli.plugins import get_plugin_manager

NAME = "sandbox-paths"

manager = get_plugin_manager()
manager.discover_and_load()
found = {plugin["name"]: plugin for plugin in manager.list_plugins()}.get(NAME)
if found is None:
    problem = f"the plugin {NAME} is not installed in /opt/hermes/plugins/{NAME}"
elif not found["enabled"]:
    problem = (f"the plugin {NAME} is not enabled; plugins.enabled of config.yaml must name it, "
               "also in HERMES_PLUGINS_YAML and in a config.yaml kept with OVERWRITE_CONFIG=false")
elif found["error"]:
    problem = f"the plugin {NAME} did not load: {found['error']}"
elif found["hooks"] < 1:
    problem = f"the plugin {NAME} registered no hook"
else:
    problem = ""
if problem:
    print(f"ERROR: {problem}; without it the file tools could write in the folders of the agent's state, "
          "so the gateway does not start", file=sys.stderr)
    sys.exit(1)
print(f"Plugin {NAME}: active")
