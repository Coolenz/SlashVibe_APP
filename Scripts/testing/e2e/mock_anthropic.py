#!/usr/bin/env python3
"""Mock of the Anthropic Messages API for the end-to-end run.

It speaks what the `claude` CLI speaks to api.anthropic.com — `POST /v1/messages`, the answer as server-sent
events — so the CLI runs a complete turn against it and nothing leaves the machine. One scenario, the tracer
bullet of Agent Monitor (docs/modules/AgentMonitoring/end-to-end-testing.md): the model asks a choice question
through `AskUserQuestion`, and the turn ends once the answer came back as the tool result.

Every request body is recorded in order. That record is the proof of what the agent sent, the answer included.

Standalone, for a manual look:  python3 mock_anthropic.py [port] [request-log.jsonl]
"""

from __future__ import annotations

import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

QUESTION = "Choose Alpha or Beta:"
OPTIONS = (
    {"label": "Alpha", "description": "The first option"},
    {"label": "Beta", "description": "The second option"},
)
TOOL_USE_ID = "toolu_e2e_choice"
TOOL_INPUT = {"questions": [{"question": QUESTION, "header": "Choice", "multiSelect": False, "options": list(OPTIONS)}]}
FINAL_TEXT = "Noted: Beta it is."


def _sse(wfile, events) -> None:
    for event, data in events:
        wfile.write(f"event: {event}\ndata: {json.dumps(data)}\n\n".encode())
        wfile.flush()


def _start(wfile, model: str) -> None:
    _sse(wfile, [("message_start", {"type": "message_start", "message": {
        "id": "msg_e2e_choice", "type": "message", "role": "assistant", "model": model,
        "content": [], "stop_reason": None, "stop_sequence": None,
        "usage": {"input_tokens": 25, "output_tokens": 1}}})])


def _end(wfile, stop_reason: str) -> None:
    _sse(wfile, [
        ("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop_reason, "stop_sequence": None},
                           "usage": {"output_tokens": 40}}),
        ("message_stop", {"type": "message_stop"}),
    ])


def _block(wfile, index: int, start: dict, deltas: list[dict]) -> None:
    _sse(wfile, [("content_block_start", {"type": "content_block_start", "index": index, "content_block": start})]
         + [("content_block_delta", {"type": "content_block_delta", "index": index, "delta": delta}) for delta in deltas]
         + [("content_block_stop", {"type": "content_block_stop", "index": index})])


def tool_results(body: dict) -> list[str]:
    """The content of every tool result in what the agent sent back, in order."""
    found = []
    for message in body.get("messages") or []:
        if isinstance(message.get("content"), list):
            for block in message["content"]:
                if block.get("type") == "tool_result":
                    found.append(json.dumps(block.get("content")))
    return found


def _ask(wfile, model: str) -> None:
    _start(wfile, model)
    _block(wfile, 0, {"type": "tool_use", "id": TOOL_USE_ID, "name": "AskUserQuestion", "input": {}},
           [{"type": "input_json_delta", "partial_json": json.dumps(TOOL_INPUT)}])
    _end(wfile, "tool_use")


def _finish(wfile, model: str) -> None:
    _start(wfile, model)
    _block(wfile, 0, {"type": "text", "text": ""}, [{"type": "text_delta", "text": FINAL_TEXT}])
    _end(wfile, "end_turn")


class MockAnthropic:
    """The service on 127.0.0.1, and the record of what the agent sent."""

    def __init__(self, port: int = 0) -> None:
        self.requests: list[dict] = []
        self._lock = threading.Lock()
        mock = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args) -> None:
                pass

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                try:
                    body = json.loads(self.rfile.read(length) or b"{}")
                except ValueError:
                    self.send_error(400, "body is not JSON")
                    return
                with mock._lock:
                    mock.requests.append(body)
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                # The first turn asks; a turn that carries a tool result, or an agent without the question tool, ends.
                names = [tool.get("name") for tool in body.get("tools") or []]
                if tool_results(body) or "AskUserQuestion" not in names:
                    _finish(self.wfile, body.get("model", "mock-model"))
                else:
                    _ask(self.wfile, body.get("model", "mock-model"))

        self._server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self._server.server_address[1]}"

    def start(self) -> "MockAnthropic":
        self._thread.start()
        return self

    def stop(self) -> None:
        self._server.shutdown()
        self._server.server_close()

    def tool_results(self) -> list[str]:
        """The content of every tool result the agent sent back so far, in order."""
        with self._lock:
            return [content for body in self.requests for content in tool_results(body)]


def main(argv: list[str]) -> int:
    mock = MockAnthropic(int(argv[0]) if argv else 0).start()
    print(f"mock Anthropic Messages API on {mock.base_url}  (Ctrl-C to stop)", flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        mock.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
