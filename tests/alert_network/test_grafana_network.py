"""The network of the alert sender: from a container that shares only that
network with the gateway, every TCP port of the gateway is tried, and the
webhook on port 8644 is the only one that accepts a connection.

tests/run-alert.sh runs this in the service alert-grafana-probe, which stands
on the network alert-grafana alone, as Grafana stands on grafana-gateway.
"""
import os
import socket
from concurrent.futures import ThreadPoolExecutor

import httpx

GATEWAY = os.environ["GATEWAY_HOST"]
WEBHOOK_PORT = 8644


def accepts(port):
    # a closed port of a container on the same bridge refuses at once; the
    # bound covers a loaded machine and keeps a port that drops packets from
    # stalling the scan
    try:
        with socket.create_connection((GATEWAY, port), timeout=2):
            return True
    except OSError:
        return False


def test_only_the_webhook_accepts_a_connection():
    ports = range(1, 65536)
    with ThreadPoolExecutor(max_workers=256) as pool:
        answering = [port for port, ok in zip(ports, pool.map(accepts, ports)) if ok]
    assert answering == [WEBHOOK_PORT], f"ports of the gateway that answer on the alert network: {answering}"


def test_the_port_that_answers_is_the_webhook():
    response = httpx.get(f"http://{GATEWAY}:{WEBHOOK_PORT}/health", timeout=30)
    assert response.status_code == 200, response.text
    assert response.json()["platform"] == "webhook"
