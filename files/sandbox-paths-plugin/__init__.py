"""Gateway plugin: the agent's file tools write only in its home in the
sandbox, and in none of the folders where it keeps its state.

With the terminal backend ssh, files/gateway-entrypoint.sh appends
HERMES_SANDBOX_HOME to HERMES_WRITE_SAFE_ROOT, so hermes' file tools may write
there. hermes' own credential guards (agent/file_safety.py) cover only the
homes of the gateway, never the home in the sandbox, so this plugin answers the
hook pre_tool_call:

- write_file and patch of a task on the backend ssh: every path the call names,
  the path argument and, for a V4A patch, each of its headers as hermes reads
  them (tools.builtin.files.tool._collect_v4a_header_paths), is resolved with the
  function the tool itself resolves it with before the write over SSH
  (terminal_backends.workspace_paths._resolve_path_for_task): `~` is the home
  the sandbox reported, a relative path starts at the session's directory
  there. A path with a `..` component, a path that does not resolve to an
  absolute path, a path outside HERMES_SANDBOX_HOME and a path in one of the
  folders of /usr/local/share/hermes/agent-state-folders is refused. An allowed
  write_file and an allowed find-and-replace patch get the resolved path as
  their argument, so the tool writes exactly the path this plugin checked.
- Every other call writes on the gateway's own disk: write_file and patch of a
  task on another backend, and text_to_speech with its output_path. While a
  root of HERMES_WRITE_SAFE_ROOT holds HERMES_SANDBOX_HOME, a path that lies
  there, as written or after its links on the gateway, is refused. Every other
  path, and every such call while no root holds the home, stays as hermes
  handles it.
- terminal, read_file, write_file, patch and search_files with an argument
  device other than "agent", "user" or none: hermes runs such a call on an SSH
  machine stored in the gateway, for every user of it, after this hook has
  checked the path against the home in the sandbox, so the call is refused.
  device "user" is the user's own computer, which he connects in his app; such
  a call passes unchanged, because its paths are paths of that computer.

A refusal becomes the result of the tool call, named "sandbox-paths:". An error
while checking refuses the call as well; hermes refuses a check that runs
longer than plugins.hook_callback_timeout itself.

When it registers in the process of `hermes gateway run`, the plugin writes the
id of that process to MARKER; a command such as `hermes status`, which loads
the plugins too, leaves it alone. The HEALTHCHECK of the gateway
(files/gateway-healthcheck.py) fails unless MARKER names a running process of
`gateway run`, and the entrypoint removes it before hermes starts.
"""
import json
import logging
import os
import posixpath
import sys
from pathlib import PurePosixPath

logger = logging.getLogger(__name__)

NAME = "sandbox-paths"
HOME_VARIABLE = "HERMES_SANDBOX_HOME"
FOLDERS_FILE = "/usr/local/share/hermes/agent-state-folders"
MARKER = "/run/sandbox-paths/active"
SANDBOX_TOOLS = ("write_file", "patch")
GATEWAY_TOOLS = {"text_to_speech": "output_path"}
# the tools whose argument device names where they run (DEVICE_TOOL_NAMES of
# tools/user_device/descriptor.py), and the values that keep them on the
# agent's own backend or on the user's own computer
DEVICE_TOOLS = ("terminal", "read_file", "write_file", "patch", "search_files")
ALLOWED_DEVICES = (None, "", "agent", "user")


class Refused(Exception):
    """The reason why a call is refused."""


def state_folders(path=FOLDERS_FILE):
    """The names of the folders of the agent's state, one per line of path."""
    with open(path, encoding="utf-8") as stream:
        names = [line.strip() for line in stream]
    return [name for name in names if name and not name.startswith("#")]


def sandbox_home(environ=None):
    """HERMES_SANDBOX_HOME, as the entrypoint validated it."""
    home = (os.environ if environ is None else environ).get(HOME_VARIABLE, "")
    if not posixpath.isabs(home) or posixpath.normpath(home) != home or home == "/":
        raise RuntimeError(f"{HOME_VARIABLE} is {home!r}; it must be the absolute path of the agent's home in the sandbox")
    return home


def below(path, home):
    """True when path is home or lies below it, compared as written."""
    return path == home or path.startswith(home + "/")


def home_is_write_root(home, roots):
    """True when one of the roots of HERMES_WRITE_SAFE_ROOT holds home."""
    return any(root == "/" or below(home, root) for root in roots)


def is_gateway_run(argv):
    """True when the arguments argv start the gateway: `hermes gateway run`, or
    `hermes gateway` without a subcommand, which hermes runs the same way
    (_GATEWAY_SUBCOMMANDS of hermes_cli/gateway.py). Options and the empty
    arguments of /proc/<pid>/cmdline do not count as a subcommand."""
    args = [arg for arg in argv[1:] if arg]
    for index, arg in enumerate(args):
        if arg == "gateway":
            rest = [word for word in args[index + 1:] if not word.startswith("-")]
            if not rest or rest[0] == "run":
                return True
    return False


def write_marker(path=None, argv=None):
    """Write the id of this process to the file the HEALTHCHECK asks for, when it
    is the process of `gateway run`; True when it wrote."""
    if not is_gateway_run(sys.argv if argv is None else argv):
        return False
    with open(path or MARKER, "w", encoding="utf-8") as stream:
        stream.write(f"{os.getpid()}\n")
    return True


def nonempty(value):
    return isinstance(value, str) and bool(value.strip())


class Guard:
    """The callback of the hook pre_tool_call."""

    def __init__(self, home, folders, resolve, collect_v4a_paths, traversal, backend, shape, home_on_gateway):
        self.home, self.folders = home, frozenset(folders)
        self.resolve, self.collect_v4a_paths, self.traversal = resolve, collect_v4a_paths, traversal
        self.backend, self.shape, self.home_on_gateway = backend, shape, home_on_gateway

    def sandbox_path(self, raw, task_id):
        """The path raw resolves to in the sandbox; Refused when it may not be written."""
        if self.traversal(raw):
            raise Refused(f"the path {raw!r} contains '..'; give a path in {self.home} without it")
        try:
            resolved = str(self.resolve(raw, task_id))
        except Exception as error:
            raise Refused(f"the path {raw!r} cannot be resolved in the sandbox: {error}") from error
        if not posixpath.isabs(resolved):
            raise Refused(f"the path {raw!r} cannot be resolved in the sandbox: its home is not known")
        if not below(resolved, self.home):
            raise Refused(f"{resolved} lies outside the agent's home {self.home}; the file tools write only there")
        parts = PurePosixPath(resolved).relative_to(self.home).parts
        if parts and parts[0] in self.folders:
            raise Refused(f"{resolved} lies in {self.home}/{parts[0]}, where the agent keeps its state; "
                          f"the file tools do not write there")
        return resolved

    def gateway_path(self, path):
        """Refused when path on the gateway's disk lies under the home, as written or after its links."""
        expanded = os.path.expanduser(path)
        for candidate in (os.path.abspath(expanded), os.path.realpath(expanded)):
            if below(candidate, self.home):
                raise Refused(f"{candidate} lies under {self.home}, the agent's home in the sandbox; "
                              f"this call writes on the gateway's own disk, so choose another path")

    def paths(self, tool_name, args):
        """The paths a call of write_file or patch names, and whether the call is a V4A patch."""
        paths = [args["path"]] if nonempty(args.get("path")) else []
        v4a = tool_name == "patch" and self.shape(args) == "patch"
        if v4a:
            collected = self.collect_v4a_paths(args["patch"])
            if isinstance(collected, str):
                raise Refused(json.loads(collected).get("error", collected))
            paths += collected[0]
        return paths, v4a

    def local_paths(self, tool_name, args, task_id):
        """Refused when a write of another backend lands under the home on the gateway's disk."""
        try:
            paths, _ = self.paths(tool_name, args)
        except Refused:
            return  # hermes refuses the same patch with the same message
        for raw in paths:
            try:
                path = str(self.resolve(raw, task_id))
            except Exception:
                path = raw  # hermes writes the path as given when it cannot resolve it
            self.gateway_path(path)

    def check(self, tool_name, args, task_id):
        """The arguments to change, or None; Refused when the call may not run."""
        device = args.get("device")
        if tool_name in DEVICE_TOOLS and device not in ALLOWED_DEVICES:
            raise Refused(f"device {device!r} runs {tool_name} on an SSH machine stored in the gateway, outside "
                          f"the agent's sandbox and its home {self.home}; use device \"agent\"")
        if tool_name in DEVICE_TOOLS and device == "user":
            return None  # the user's own computer, where his consent in the app decides, not this home
        if tool_name in SANDBOX_TOOLS:
            if self.backend(task_id) != "ssh":
                if self.home_on_gateway:
                    self.local_paths(tool_name, args, task_id)
                return None
            paths, v4a = self.paths(tool_name, args)
            resolved = [self.sandbox_path(raw, task_id) for raw in paths]
            if nonempty(args.get("path")) and not v4a and (tool_name == "write_file" or self.shape(args) == "replace"):
                return {"path": resolved[0]}
        elif tool_name in GATEWAY_TOOLS and self.home_on_gateway:
            raw = args.get(GATEWAY_TOOLS[tool_name])
            if nonempty(raw):
                self.gateway_path(raw)
        return None

    def __call__(self, tool_name="", args=None, task_id="", **_):
        try:
            changed = self.check(tool_name, args if isinstance(args, dict) else {}, task_id or "default")
        except Refused as refusal:
            reason = str(refusal)
        except Exception as error:
            logger.exception("%s: the check of %s failed", NAME, tool_name)
            reason = f"the check of the path failed: {error}"
        else:
            return {"action": "modify", "args": changed} if changed else None
        logger.info("%s: refused %s: %s", NAME, tool_name, reason)
        return {"action": "block", "message": f"{NAME}: {reason}"}


def register(ctx):
    from agent.file_safety import get_safe_write_roots
    from terminal_backends.workspace_paths import _resolve_path_for_task, _terminal_env_type_for_task
    from tools.builtin.files.tool import _collect_v4a_header_paths
    from tools.builtin.files.v4a import patch_shape
    from utils.path_safety import has_traversal_component

    def shape(args):
        found = patch_shape(args)
        return found.value if found else None

    home = sandbox_home()
    folders = state_folders()
    home_on_gateway = home_is_write_root(home, get_safe_write_roots())
    ctx.register_hook("pre_tool_call", Guard(home, folders, _resolve_path_for_task, _collect_v4a_header_paths,
                                             has_traversal_component, _terminal_env_type_for_task, shape,
                                             home_on_gateway))
    if write_marker():
        logger.info("%s: process %d of gateway run marked in %s", NAME, os.getpid(), MARKER)
    logger.info("%s: active; the file tools write only in %s, outside %s", NAME, home, " ".join(folders))
