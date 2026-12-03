"""Hermes' Hindsight memory end to end: the Hindsight plugin, installed into
HERMES_HOME the way the gateway entrypoint installs it (test/Dockerfile) and
loaded by hermes' own provider lookup, against a real Hindsight server behind a
proxy that adds the key (test/docker-compose.yml). The test container holds no
key.

Hermes drives the provider's automatic memory through its hooks: after each
answer it hands the turn to sync_turn (retain) and queues the recall for the
next turn (queue_prefetch), whose result it injects before that turn
(prefetch); the tools go through handle_tool_call.
"""

import json
import os
import socket
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
RENDER = ROOT / "files" / "render-config.py"
HINDSIGHT = ROOT / "files" / "hindsight-config.json.j2"
CONFIG = ROOT / "files" / "config.yaml.j2"
PROXY = os.environ["HINDSIGHT_TEST_PROXY_URL"]
TOOLS = {"hindsight_retain", "hindsight_recall", "hindsight_reflect"}


def render(template, target, env):
    subprocess.run([os.sys.executable, str(RENDER), str(template), str(target)],
                   check=True, cwd=ROOT, env=env, capture_output=True, text=True)


@pytest.fixture
def start_provider(monkeypatch):
    """start(**environment) renders hindsight/config.json from the environment
    the gateway would have, on a bank of its own, and initializes the provider"""
    started = []

    def start(**environment):
        bank = f"hermes-e2e-{uuid.uuid4().hex[:8]}"
        # the home the plugin was installed into: its dependencies live there
        home = Path(os.environ["HERMES_HOME"])
        (home / "hindsight").mkdir(parents=True, exist_ok=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith("HINDSIGHT_API_KEY")}
        env.update({"HINDSIGHT_API_URL": PROXY, "HINDSIGHT_BANK_ID": bank, "HINDSIGHT_RETAIN_TAGS": "e2e",
                    **environment})
        render(HINDSIGHT, home / "hindsight" / "config.json", env)
        monkeypatch.delenv("HINDSIGHT_API_KEY", raising=False)
        from plugins.memory import load_memory_provider
        memory = load_memory_provider("hindsight")
        assert memory is not None, "hermes does not find the hindsight memory provider"
        assert memory.is_available()
        memory.initialize(session_id=f"session-{bank}", hermes_home=str(home), platform="cli")
        started.append(memory)
        return memory, bank

    yield start
    for memory in started:
        memory.shutdown()


@pytest.fixture
def provider(start_provider):
    return start_provider()


def tool_recall(memory, query, expected):
    """the answer of hindsight_recall once it holds the expected text; the
    server extracts the facts of a retain in the background"""
    found = ""
    for _ in range(30):
        found = memory.handle_tool_call("hindsight_recall", {"query": query})
        if expected in found:
            break
        time.sleep(2)
    return found


def automatic_recall(memory, query, expected):
    """what the provider injects before a turn, once it holds the expected
    text: the recall queued after a turn, taken before the next one"""
    context = ""
    for _ in range(20):
        memory.queue_prefetch(query)
        # prefetch waits up to 3s for the queued recall; the recall first
        # waits up to 10s for the retains in flight
        for _ in range(10):
            context = memory.prefetch(query)
            if context:
                break
        if expected in context:
            break
        time.sleep(2)
    return context


def retain_operations(bank):
    """how many retain operations the server recorded for the bank; an
    asynchronous retain is recorded when the server accepts it"""
    with urllib.request.urlopen(f"{PROXY}/v1/default/banks/{bank}/operations?type=retain&limit=100",
                                timeout=30) as response:
        return json.loads(response.read())["total"]


def stored_documents(bank):
    """the documents of the bank with their metadata, as the server stores them"""
    def get(path):
        with urllib.request.urlopen(f"{PROXY}/v1/default/banks/{bank}/{path}", timeout=30) as response:
            return json.loads(response.read())
    return [get(f"documents/{urllib.parse.quote(item['id'], safe='')}") for item in get("documents")["items"]]


def retained_metadata(bank):
    """document_metadata of the bank's documents once the server lists one; a
    bank the server has not created yet answers 404"""
    for _ in range(30):
        try:
            documents = stored_documents(bank)
        except urllib.error.HTTPError as error:
            error.close()
            if error.code != 404:
                raise
            documents = []
        if documents:
            return [document.get("document_metadata") or {} for document in documents]
        time.sleep(2)
    return []


def test_container_holds_no_hindsight_key():
    assert not os.environ.get("HINDSIGHT_API_KEY")


def test_server_refuses_a_request_without_the_proxy():
    request = urllib.request.Request(os.environ["HINDSIGHT_TEST_DIRECT_URL"] + "/v1/default/banks")
    with pytest.raises(urllib.error.HTTPError) as refused:
        urllib.request.urlopen(request, timeout=30)
    refused.value.close()
    assert refused.value.code in (401, 403)


def test_retain_and_recall_through_the_proxy(provider):
    memory, bank = provider
    # hermes promises these three tools of the provider (FEATURES.md F10); the
    # plugin of the hermes catalog may offer more, such as its page tools
    tools = {schema["name"] for schema in memory.get_tool_schemas()}
    print(f"tools of the hindsight provider: {sorted(tools)}")
    assert TOOLS <= tools, sorted(tools)

    stored = json.loads(memory.handle_tool_call(
        "hindsight_retain", {"content": "Marc's build host is called saturn."}))
    assert "error" not in stored, stored

    found = tool_recall(memory, "What is the build host called?", "saturn")
    assert "saturn" in found, found


def test_hybrid_mode_retains_and_recalls_automatically(provider):
    """the default mode: a turn the gateway hands over is retained, and the
    recall before a later turn injects it, without a tool call"""
    memory, bank = provider
    memory.sync_turn("Where does the nightly backup go?", "The nightly backup goes to the host called neptune.",
                     session_id=f"session-{bank}")

    context = automatic_recall(memory, "Which host receives the nightly backup?", "neptune")
    assert "neptune" in context, context


def test_context_mode_recalls_automatically_and_offers_no_tool(start_provider):
    memory, bank = start_provider(HINDSIGHT_MEMORY_MODE="context")
    assert memory.get_tool_schemas() == []

    memory.sync_turn("Where does the staging proxy run?", "The staging proxy runs on the host called mercury.",
                     session_id=f"session-{bank}")

    context = automatic_recall(memory, "On which host does the staging proxy run?", "mercury")
    assert "mercury" in context, context


def test_tools_mode_offers_the_tools_and_injects_nothing(start_provider):
    memory, bank = start_provider(HINDSIGHT_MEMORY_MODE="tools")
    assert TOOLS <= {schema["name"] for schema in memory.get_tool_schemas()}

    stored = json.loads(memory.handle_tool_call(
        "hindsight_retain", {"content": "The release archive lives on the host called venus."}))
    assert "error" not in stored, stored
    found = tool_recall(memory, "Where does the release archive live?", "venus")
    assert "venus" in found, found

    # the bank holds the memory the tool found; the automatic recall injects
    # none of it, however long the prefetch waits for a queued recall (3s each)
    memory.queue_prefetch("Where does the release archive live?")
    for _ in range(3):
        assert memory.prefetch("Where does the release archive live?") == ""

    # the tool's retain is a retain operation of the server; a turn the
    # gateway hands over adds none, once the writer has shipped its queue
    before = retain_operations(bank)
    assert before >= 1, before
    memory.sync_turn("Where does the build cache live?", "The build cache lives on the host called triton.",
                     session_id=f"session-{bank}")
    memory.shutdown()
    assert retain_operations(bank) == before


def test_retain_source_stands_on_every_retained_memory(start_provider):
    memory, bank = start_provider(HINDSIGHT_RETAIN_SOURCE="hermes-e2e-source")
    stored = json.loads(memory.handle_tool_call(
        "hindsight_retain", {"content": "The test fixtures live on the host called pluto."}))
    assert "error" not in stored, stored

    metadata = retained_metadata(bank)
    assert metadata, f"the server lists no document of the bank {bank}"
    assert [entry.get("source") for entry in metadata] == ["hermes-e2e-source"] * len(metadata), metadata


def test_no_retain_source_without_the_setting(provider):
    memory, bank = provider
    stored = json.loads(memory.handle_tool_call(
        "hindsight_retain", {"content": "The spare disks lie on the host called ceres."}))
    assert "error" not in stored, stored

    metadata = retained_metadata(bank)
    assert metadata, f"the server lists no document of the bank {bank}"
    assert not [entry for entry in metadata if "source" in entry], metadata


def test_hindsight_timeout_from_the_environment(start_provider, monkeypatch):
    """HINDSIGHT_TIMEOUT stays in the environment (hindsight/config.json has no
    timeout) and bounds every request of the provider; against a server that
    accepts the connection and never answers, a recall gives up after it
    instead of the plugin's default of 120 seconds"""
    monkeypatch.setenv("HINDSIGHT_TIMEOUT", "3")
    with socket.create_server(("127.0.0.1", 0)) as silent:
        memory, _ = start_provider(HINDSIGHT_API_URL=f"http://127.0.0.1:{silent.getsockname()[1]}")
        started = time.monotonic()
        answer = json.loads(memory.handle_tool_call("hindsight_recall", {"query": "anything"}))
        elapsed = time.monotonic() - started

    assert "error" in answer, answer
    assert 3 <= elapsed < 60, elapsed


def test_shared_bank_is_an_mcp_server_of_hermes(tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir()
    url = PROXY + "/mcp/shared/"
    env = dict(os.environ, HINDSIGHT_SHARED_MCP_URL=url, TERMINAL_SSH_KEY="/tmp/test-key",
               HERMES_DEFAULT_MODEL="test/model")
    render(CONFIG, home / "config.yaml", env)
    monkeypatch.setenv("HERMES_HOME", str(home))
    from tools.mcp_tool_config import _load_mcp_config
    servers = _load_mcp_config()

    assert servers["hindsight-shared"]["url"] == url
    # the endpoint answers the MCP handshake through the proxy
    request = urllib.request.Request(url, method="POST", data=json.dumps({
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2025-03-26", "capabilities": {},
                   "clientInfo": {"name": "hermes-e2e", "version": "1"}},
    }).encode(), headers={"Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
    with urllib.request.urlopen(request, timeout=60) as response:
        assert response.status == 200
        assert "serverInfo" in response.read().decode()
