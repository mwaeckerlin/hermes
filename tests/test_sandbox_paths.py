"""The gateway plugin sandbox-paths (files/sandbox-paths-plugin): which calls of
the file tools and of text_to_speech it refuses, which it passes unchanged, and
which path it hands to the tool. The paths of the sandbox are resolved by a
stand-in for hermes' resolution over SSH, which joins a relative path to the
home; the V4A headers, the shape of a patch and the '..' check are hermes' own,
and the plugin registers with hermes' own functions. tests/umask.sh runs the
plugin in the real gateway against the real sandbox."""
import importlib.util
import os
import posixpath
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "files" / "sandbox-paths-plugin" / "__init__.py"
HOME = "/home/somebody"
WORKDIR = "/srv/work"


def load():
    spec = importlib.util.spec_from_file_location("sandbox_paths_under_test", PLUGIN)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


plugin = load()


def resolve(raw, task_id):
    """hermes' resolution over SSH as far as the plugin relies on it."""
    if raw == "~unknown":
        return "~unknown"
    if raw == "~" or raw.startswith("~/"):
        raw = HOME + raw[1:]
    return posixpath.normpath(raw if posixpath.isabs(raw) else posixpath.join(HOME, raw))


def resolve_local(raw, task_id):
    """hermes' resolution on the gateway: a relative path starts in the task's folder."""
    return posixpath.normpath(posixpath.join(WORKDIR, os.path.expanduser(raw)))


def shape(args):
    from tools.builtin.files.v4a import patch_shape

    found = patch_shape(args)
    return found.value if found else None


def guard(backend="ssh", resolver=resolve, home_on_gateway=True):
    from tools.builtin.files.tool import _collect_v4a_header_paths
    from utils.path_safety import has_traversal_component

    return plugin.Guard(HOME, plugin.state_folders(ROOT / "files" / "agent-state-folders"), resolver,
                        _collect_v4a_header_paths, has_traversal_component, lambda task_id: backend, shape,
                        home_on_gateway)


def message(result):
    assert isinstance(result, dict) and result["action"] == "block", result
    assert result["message"].startswith("sandbox-paths: ")
    return result["message"]


def modified_path(result):
    assert isinstance(result, dict) and result["action"] == "modify", result
    assert list(result["args"]) == ["path"]
    return result["args"]["path"]


class Context:
    def __init__(self):
        self.hooks = []

    def register_hook(self, name, callback):
        self.hooks.append((name, callback))


@pytest.fixture
def marker(tmp_path, monkeypatch):
    path = tmp_path / "active"
    monkeypatch.setattr(plugin, "MARKER", str(path))
    return path


GATEWAY_RUN = ["/opt/hermes/.venv/bin/hermes", "gateway", "run"]


def test_register_in_gateway_run_holds_the_hook_and_writes_the_marker(monkeypatch, marker):
    monkeypatch.setenv("HERMES_SANDBOX_HOME", HOME)
    monkeypatch.setattr(sys, "argv", GATEWAY_RUN)
    ctx = Context()
    plugin.register(ctx)
    assert [name for name, _ in ctx.hooks] == ["pre_tool_call"]
    assert marker.read_text() == f"{os.getpid()}\n"


@pytest.mark.parametrize("argv", [
    ["/opt/hermes/.venv/bin/hermes", "status"],
    ["/opt/hermes/.venv/bin/hermes", "plugins", "list"],
    ["/opt/hermes/.venv/bin/hermes", "gateway", "status"],
    ["/check-sandbox-paths.py"],
])
def test_register_in_another_command_leaves_the_marker(monkeypatch, marker, argv):
    monkeypatch.setenv("HERMES_SANDBOX_HOME", HOME)
    monkeypatch.setattr(sys, "argv", argv)
    marker.write_text("4242\n")
    ctx = Context()
    plugin.register(ctx)
    assert [name for name, _ in ctx.hooks] == ["pre_tool_call"]
    assert marker.read_text() == "4242\n"


@pytest.mark.parametrize("argv, expected", [
    (GATEWAY_RUN, True),
    (["/opt/hermes/.venv/bin/python3", "/opt/hermes/.venv/bin/hermes", "gateway", "run", ""], True),
    (["/opt/hermes/.venv/bin/hermes", "--profile", "work", "gateway", "run"], True),
    (["/opt/hermes/.venv/bin/hermes", "gateway"], True),
    (["/opt/hermes/.venv/bin/python3", "/opt/hermes/.venv/bin/hermes", "gateway", ""], True),
    (["/opt/hermes/.venv/bin/hermes", "gateway", "--verbose"], True),
    (["/opt/hermes/.venv/bin/hermes", "gateway", "run", "--replace"], True),
    (["/opt/hermes/.venv/bin/hermes", "gateway", "status"], False),
    (["/opt/hermes/.venv/bin/hermes", "gateway", "stop", "--all"], False),
    (["/opt/hermes/.venv/bin/hermes", "status"], False),
    (["gateway", "run"], False),
    ([], False),
])
def test_is_gateway_run_reads_the_arguments(argv, expected):
    assert plugin.is_gateway_run(argv) is expected


def test_register_without_the_folder_of_the_marker_fails(monkeypatch, tmp_path):
    monkeypatch.setenv("HERMES_SANDBOX_HOME", HOME)
    monkeypatch.setattr(sys, "argv", GATEWAY_RUN)
    monkeypatch.setattr(plugin, "MARKER", str(tmp_path / "missing" / "active"))
    with pytest.raises(OSError):
        plugin.register(Context())


@pytest.mark.parametrize("roots, expected", [
    ("/opt/data:/home/somebody", True),
    ("/opt/data:/home", True),
    ("/", True),
    ("/opt/data", False),
    ("/opt/data:/home/somebodyelse", False),
    ("", False),
])
def test_register_reads_whether_a_write_root_holds_the_home(monkeypatch, marker, roots, expected):
    monkeypatch.setenv("HERMES_SANDBOX_HOME", HOME)
    monkeypatch.setenv("HERMES_WRITE_SAFE_ROOT", roots)
    ctx = Context()
    plugin.register(ctx)
    assert ctx.hooks[0][1].home_on_gateway is expected


@pytest.mark.parametrize("home", ["", "relative/home", "/", "/home/somebody/", "/home/../etc"])
def test_register_refuses_a_home_that_is_no_clean_absolute_path(monkeypatch, marker, home):
    monkeypatch.setenv("HERMES_SANDBOX_HOME", home)
    monkeypatch.setattr(sys, "argv", GATEWAY_RUN)
    with pytest.raises(RuntimeError, match="HERMES_SANDBOX_HOME"):
        plugin.register(Context())
    assert not marker.exists()


def test_the_gateway_reads_the_list_of_the_sandbox():
    assert plugin.state_folders() == plugin.state_folders(ROOT / "files" / "agent-state-folders")
    assert {".ssh", ".hermes"} <= set(plugin.state_folders())


@pytest.mark.parametrize("path, resolved", [
    ("notes.txt", f"{HOME}/notes.txt"),
    ("~/work/report.md", f"{HOME}/work/report.md"),
    (f"{HOME}/work/data.csv", f"{HOME}/work/data.csv"),
    ("~/.sshkeys-notes.txt", f"{HOME}/.sshkeys-notes.txt"),
])
def test_write_in_the_home_writes_the_checked_path(path, resolved):
    assert modified_path(guard()(tool_name="write_file", args={"path": path, "content": "x"}, task_id="t")) == resolved


@pytest.mark.parametrize("path, reason", [
    ("~/.ssh/authorized_keys", "where the agent keeps its state"),
    ("~/.ssh/rc", "where the agent keeps its state"),
    ("~/.hermes/skills/x/SKILL.md", "where the agent keeps its state"),
    (f"{HOME}/.config/gh/hosts.yml", "where the agent keeps its state"),
    ("/etc/x", "outside the agent's home"),
    ("/home/somebodyelse/x", "outside the agent's home"),
    ("../outside", "contains '..'"),
    (f"{HOME}/work/../../other", "contains '..'"),
    ("~unknown", "cannot be resolved"),
])
def test_write_is_refused(path, reason):
    assert reason in message(guard()(tool_name="write_file", args={"path": path, "content": "x"}, task_id="t"))


def test_patch_by_path_is_refused_in_a_state_folder():
    assert "keeps its state" in message(guard()(tool_name="patch", args={
        "path": "~/.docker/config.json", "old_string": "a", "new_string": "b"}, task_id="t"))


def test_patch_by_path_in_the_home_writes_the_checked_path():
    assert modified_path(guard()(tool_name="patch", args={
        "path": "notes.txt", "old_string": "a", "new_string": "b"}, task_id="t")) == f"{HOME}/notes.txt"


def test_patch_by_path_with_an_empty_patch_field_writes_the_checked_path():
    # models that fill every field send the V4A body as ""
    assert modified_path(guard()(tool_name="patch", args={
        "path": "notes.txt", "old_string": "a", "new_string": "b", "patch": ""}, task_id="t")) == f"{HOME}/notes.txt"


def test_v4a_patch_is_refused_for_any_of_its_files():
    patch = "*** Begin Patch\n*** Update File: notes.txt\n@@\n-a\n+b\n*** Add File: ~/.hermes/planted.txt\n+x\n*** End Patch"
    assert ".hermes" in message(guard()(tool_name="patch", args={"patch": patch}, task_id="t"))


def test_v4a_move_is_refused_into_a_state_folder():
    patch = "*** Begin Patch\n*** Move File: notes.txt -> ~/.ssh/rc\n*** End Patch"
    result = guard()(tool_name="patch", args={"patch": patch}, task_id="t")
    assert ".ssh" in message(result)


def test_v4a_patch_in_the_home_is_unchanged():
    patch = "*** Begin Patch\n*** Update File: notes.txt\n@@\n-a\n+b\n*** End Patch"
    assert guard()(tool_name="patch", args={"patch": patch}, task_id="t") is None


def test_v4a_header_with_dots_is_refused():
    patch = "*** Begin Patch\n*** Add File: ../outside.txt\n+x\n*** End Patch"
    assert "'..'" in message(guard()(tool_name="patch", args={"patch": patch}, task_id="t"))


@pytest.mark.parametrize("path", ["~/.ssh/authorized_keys", f"{HOME}/notes.txt", "/etc/x", "../outside"])
def test_backend_other_than_ssh_passes_to_hermes_unchanged(path):
    # the gateway did not append the home to the write roots, so hermes' own guards decide
    local = guard(backend="local", resolver=resolve_local, home_on_gateway=False)
    assert local(tool_name="write_file", args={"path": path, "content": "x"}, task_id="t") is None
    assert local(tool_name="patch", args={"path": path, "old_string": "a", "new_string": "b"}, task_id="t") is None


def test_backend_other_than_ssh_is_refused_under_the_home_while_a_root_holds_it():
    local = guard(backend="local", resolver=resolve_local, home_on_gateway=True)
    assert "gateway's own disk" in message(local(tool_name="write_file", args={"path": f"{HOME}/x", "content": "x"}, task_id="t"))
    patch = f"*** Begin Patch\n*** Add File: {HOME}/planted.txt\n+x\n*** End Patch"
    assert "gateway's own disk" in message(local(tool_name="patch", args={"patch": patch}, task_id="t"))
    assert local(tool_name="write_file", args={"path": "notes.txt", "content": "x"}, task_id="t") is None


def test_a_resolution_that_fails_refuses_the_call():
    def broken(raw, task_id):
        raise OSError("connection refused")
    assert "connection refused" in message(guard(resolver=broken)(tool_name="write_file", args={"path": "notes.txt"}, task_id="t"))


def test_an_error_in_the_check_refuses_the_call():
    def broken(task_id):
        raise RuntimeError("no terminal configuration")
    callback = plugin.Guard(HOME, [".ssh"], resolve, lambda patch: ([], [], []), lambda raw: False, broken,
                            shape, True)
    assert "check of the path failed" in message(callback(tool_name="write_file", args={"path": "x"}, task_id="t"))


@pytest.mark.parametrize("path", [f"{HOME}/speech.mp3", f"{HOME}/audio/../speech.mp3"])
def test_text_to_speech_into_the_home_is_refused(path):
    assert "gateway's own disk" in message(guard()(tool_name="text_to_speech", args={"text": "hi", "output_path": path}, task_id="t"))


def test_text_to_speech_through_a_link_into_the_home_is_refused(tmp_path):
    link = tmp_path / "audio"
    link.symlink_to(HOME)
    assert "gateway's own disk" in message(guard()(tool_name="text_to_speech", args={
        "text": "hi", "output_path": str(link / "speech.mp3")}, task_id="t"))


@pytest.mark.parametrize("path", ["/opt/data/audio/speech.mp3", "speech.mp3", "/home/somebodyelse/speech.mp3"])
def test_text_to_speech_elsewhere_is_unchanged(path):
    assert guard()(tool_name="text_to_speech", args={"text": "hi", "output_path": path}, task_id="t") is None
    assert guard()(tool_name="text_to_speech", args={"text": "hi"}, task_id="t") is None


def test_text_to_speech_is_unchanged_while_no_root_holds_the_home():
    assert guard(home_on_gateway=False)(tool_name="text_to_speech", args={
        "text": "hi", "output_path": f"{HOME}/speech.mp3"}, task_id="t") is None


@pytest.mark.parametrize("tool_name, args", [
    ("write_file", {"path": f"{HOME}/notes.txt", "content": "x"}),
    ("patch", {"path": f"{HOME}/notes.txt", "old_string": "a", "new_string": "b"}),
    ("read_file", {"path": f"{HOME}/notes.txt"}),
    ("search_files", {"pattern": "x", "path": HOME}),
    ("terminal", {"command": "ls"}),
])
def test_a_stored_ssh_machine_as_device_is_refused(tool_name, args):
    # hermes runs the call on that machine after this hook checked the path in the sandbox
    assert "SSH machine stored in the gateway" in message(
        guard()(tool_name=tool_name, args={**args, "device": "server-01"}, task_id="t"))


@pytest.mark.parametrize("device", [None, "", "agent"])
def test_the_own_backend_as_device_is_checked_as_before(device):
    assert modified_path(guard()(tool_name="write_file", args={
        "path": "notes.txt", "content": "x", "device": device}, task_id="t")) == f"{HOME}/notes.txt"
    assert guard()(tool_name="terminal", args={"command": "ls", "device": device}, task_id="t") is None


@pytest.mark.parametrize("tool_name, args", [
    ("write_file", {"path": "notes.txt", "content": "x"}),
    ("write_file", {"path": "/Users/somebody/x", "content": "x"}),
    ("patch", {"path": "notes.txt", "old_string": "a", "new_string": "b"}),
    ("terminal", {"command": "ls"}),
])
def test_the_users_own_computer_as_device_passes_unchanged(tool_name, args):
    # the paths are paths of the user's computer, which he connects in his app
    assert guard()(tool_name=tool_name, args={**args, "device": "user"}, task_id="t") is None


def test_other_tools_pass():
    assert guard()(tool_name="read_file", args={"path": "~/.ssh/authorized_keys"}, task_id="t") is None
    assert guard()(tool_name="terminal", args={"command": "ls ~/.ssh"}, task_id="t") is None
