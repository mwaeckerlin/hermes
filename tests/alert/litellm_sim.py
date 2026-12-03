"""A LiteLLM proxy whose subscription models fail, as LiteLLM answers a model
whose provider refuses the credential: HTTP 401 with the error body of
litellm-authentication-error.json, copied from LiteLLM's documentation
(docs.litellm.ai/docs/proxy/error_diagnosis, «Provider Error (from OpenAI)»).

Every model whose name starts with one of FAILING_PREFIXES fails this way,
every other model answers «pong». GET /records lists the models of every chat
request, so the test sees which model hermes asked for; GET /requests lists
every chat request with its Authorization header and its body, so the test
sees the key and the system prompt hermes sent.
"""

import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

FAILING_PREFIXES = tuple(os.environ.get("FAILING_PREFIXES", "mysubs/ broken/").split())
ERROR = (Path(__file__).with_name("litellm-authentication-error.json")).read_text()


class LiteLLM(BaseHTTPRequestHandler):
    models = []
    requests = []

    def log_message(self, *args):
        pass

    def _send(self, body, status=200, content_type="application/json"):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/records":
            self._send(json.dumps(LiteLLM.models))
            return
        if self.path == "/requests":
            self._send(json.dumps(LiteLLM.requests))
            return
        self._send(json.dumps({"object": "list", "data": [
            {"id": "mysubs/openai-codex/gpt-5.5", "object": "model"},
            {"id": "broken/model", "object": "model"},
            {"id": "working/model", "object": "model"}]}))

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if not self.path.endswith("/chat/completions"):
            self._send(json.dumps({}))
            return
        model = str(body.get("model", ""))
        LiteLLM.models.append(model)
        LiteLLM.requests.append({"authorization": self.headers.get("Authorization"), "body": body})
        if model.startswith(FAILING_PREFIXES):
            self._send(ERROR, status=401)
            return
        message = {"role": "assistant", "content": "pong"}
        if body.get("stream"):
            chunks = [{"id": "1", "object": "chat.completion.chunk", "model": model,
                       "choices": [{"index": 0, "delta": message, "finish_reason": None}]},
                      {"id": "1", "object": "chat.completion.chunk", "model": model,
                       "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}]
            self._send("".join(f"data: {json.dumps(c)}\n\n" for c in chunks) + "data: [DONE]\n\n",
                       content_type="text/event-stream")
        else:
            self._send(json.dumps({
                "id": "1", "object": "chat.completion", "model": model,
                "choices": [{"index": 0, "message": message, "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}}))


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 4000), LiteLLM).serve_forever()
