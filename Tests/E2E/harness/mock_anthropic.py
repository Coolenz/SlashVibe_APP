#!/usr/bin/env python3
"""Mock of the Anthropic Messages API (`POST /v1/messages`, SSE) for E2E runs.

Each instance serves a scripted sequence of `Turn`s (`ToolCall` or `TextReply`) and records every request body
in order so scenarios can assert what the real agent sent back.

Standalone, for a manual look:  python3 Tests/E2E/harness/mock_anthropic.py [port]
"""

from __future__ import annotations

import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Sequence

from harness.mock_llm import TextReply, ToolCall, Turn

DEFAULT_TURNS: tuple[Turn, ...] = (
    ToolCall(
        id="toolu_e2e_choice",
        name="AskUserQuestion",
        input={
            "questions": [{
                "question": "Choose Alpha or Beta:",
                "header": "Choice",
                "multiSelect": False,
                "options": [
                    {"label": "Alpha", "description": "The first option"},
                    {"label": "Beta", "description": "The second option"},
                ],
            }]
        },
    ),
    TextReply(text="Noted: Beta it is."),
)


def _sse(wfile, events) -> None:
    for event, data in events:
        wfile.write(f"event: {event}\ndata: {json.dumps(data)}\n\n".encode())
        wfile.flush()


def _start(wfile, model: str, message_id: str) -> None:
    _sse(wfile, [("message_start", {"type": "message_start", "message": {
        "id": message_id, "type": "message", "role": "assistant", "model": model,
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


def _send_turn(wfile, model: str, turn: Turn, index: int) -> None:
    _start(wfile, model, f"msg_e2e_{index}")
    if isinstance(turn, ToolCall):
        _block(wfile, 0, {"type": "tool_use", "id": turn.id, "name": turn.name, "input": {}},
               [{"type": "input_json_delta", "partial_json": json.dumps(turn.input)}])
        _end(wfile, "tool_use")
    else:
        _block(wfile, 0, {"type": "text", "text": ""}, [{"type": "text_delta", "text": turn.text}])
        _end(wfile, "end_turn")


class MockAnthropic:
    """Local HTTP server speaking Anthropic Messages SSE and recording every request."""

    def __init__(self, turns: Sequence[Turn] = DEFAULT_TURNS, port: int = 0) -> None:
        if not turns:
            raise ValueError("MockAnthropic requires at least one scripted turn")
        self.turns = tuple(turns)
        self.requests: list[dict] = []
        self._lock = threading.Lock()
        self._cursor = 0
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
                    turn = mock._next_turn(body)
                    turn_index = len(mock.requests)
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                _send_turn(self.wfile, body.get("model", "mock-model"), turn, turn_index)

        self._server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    def _next_turn(self, body: dict) -> Turn:
        """Advance through scripted turns; skip a ToolCall if the agent did not advertise that tool."""
        advertised = {tool.get("name") for tool in body.get("tools") or []}
        while self._cursor < len(self.turns) - 1:
            candidate = self.turns[self._cursor]
            self._cursor += 1
            if isinstance(candidate, ToolCall) and advertised and candidate.name not in advertised:
                continue
            return candidate
        return self.turns[-1]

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
    mock = MockAnthropic(port=int(argv[0]) if argv else 0).start()
    print(f"mock Anthropic Messages API on {mock.base_url}  (Ctrl-C to stop)", flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        mock.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
