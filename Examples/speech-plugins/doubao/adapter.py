#!/usr/bin/python3
"""SlashVibe speech recognition plugin for Doubao (Volcengine) streaming ASR.

Protocol: docs/modules/VoiceInput/speech-adapter-protocol-v1.md (JSON Lines on stdin/stdout).
Doubao wire format: Volcengine docs "Large Model Streaming Speech Recognition API" (binary frames, gzip payloads).

Plugin settings (manifest.json):
  apiKey    your Volcengine X-Api-Key (SLASHVIBE_API_KEY)
  model     route: "standard" (default) or "agent-plan" (start.model)
  endpoint  optional WebSocket URL overriding the route's endpoint (start.endpoint)

Python 3.9 standard library only; SlashVibe runs it with the Python the manifest's `engine` resolves.
"""

import base64
import gzip
import json
import os
import re
import select
import socket
import ssl
import struct
import sys
import threading
import time
import uuid
from urllib.parse import urlparse

ENDPOINTS = {
    "standard": "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
    "agent-plan": "wss://openspeech.bytedance.com/api/v3/plan/sauc/bigmodel_async",
}
RESOURCE_ID = "volc.seedasr.sauc.duration"
# Doubao only reads context from the first frame: hold it until the `context` message arrives
# (sent as soon as SlashVibe has screen text) or this long after start. Screen-text OCR is the
# slow source, usually ready within about a second; audio is buffered meanwhile, never dropped.
CONTEXT_WAIT_SECONDS = 1.5
# Doubao keeps at most 20 dialog_ctx items.
MAX_CONTEXT_ITEMS = 20
SAMPLE_RATE = 16000
PACKET_BYTES = SAMPLE_RATE * 2 // 10  # 100 ms of s16le mono

_stdout_lock = threading.Lock()


def emit(message):
    with _stdout_lock:
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def fail(code, message):
    emit({"type": "error", "code": code, "message": message})
    sys.stdout.flush()
    os._exit(1)


def log(message):
    sys.stderr.write("doubao: " + message + "\n")
    sys.stderr.flush()


# --- stdin: line reader that can wait with a timeout -------------------------


class LineReader:
    def __init__(self, fd):
        self.fd = fd
        self.buffer = b""

    def readline(self, timeout=None):
        """Returns a decoded message, None on timeout, or raises EOFError."""
        deadline = None if timeout is None else time.monotonic() + timeout
        while b"\n" not in self.buffer:
            remaining = None if deadline is None else max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([self.fd], [], [], remaining)
            if not ready:
                return None
            chunk = os.read(self.fd, 65536)
            if not chunk:
                raise EOFError
            self.buffer += chunk
        line, self.buffer = self.buffer.split(b"\n", 1)
        return json.loads(line) if line.strip() else self.readline(timeout)


# --- minimal WebSocket client (RFC 6455, client side) --------------------------


class HandshakeError(Exception):
    def __init__(self, status):
        super().__init__("HTTP %d" % status)
        self.status = status


class WebSocket:
    def __init__(self, url, headers, timeout=10):
        parsed = urlparse(url)
        secure = parsed.scheme == "wss"
        port = parsed.port or (443 if secure else 80)
        raw = socket.create_connection((parsed.hostname, port), timeout=timeout)
        self.sock = ssl.create_default_context().wrap_socket(raw, server_hostname=parsed.hostname) if secure else raw
        key = base64.b64encode(os.urandom(16)).decode()
        lines = [
            "GET %s HTTP/1.1" % (parsed.path or "/"),
            "Host: %s" % parsed.netloc,
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: " + key,
            "Sec-WebSocket-Version: 13",
        ] + ["%s: %s" % item for item in headers.items()]
        self.sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("closed during handshake")
            response += chunk
        head, self.pending = response.split(b"\r\n\r\n", 1)
        status = int(head.split(b" ", 2)[1])
        if status != 101:
            raise HandshakeError(status)
        self.sock.settimeout(None)
        self.send_lock = threading.Lock()

    def send_binary(self, payload):
        header = bytearray([0x82])
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header += struct.pack(">H", length)
        else:
            header.append(0x80 | 127)
            header += struct.pack(">Q", length)
        mask = os.urandom(4)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        with self.send_lock:
            self.sock.sendall(bytes(header) + mask + masked)

    def _read(self, count):
        while len(self.pending) < count:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("connection closed")
            self.pending += chunk
        data, self.pending = self.pending[:count], self.pending[count:]
        return data

    def receive(self):
        """Returns the next complete binary/text message, or None when the server closes."""
        message = b""
        while True:
            first, second = self._read(2)
            opcode = first & 0x0F
            length = second & 0x7F
            if length == 126:
                length = struct.unpack(">H", self._read(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self._read(8))[0]
            mask = self._read(4) if second & 0x80 else None
            payload = self._read(length)
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            if opcode == 0x8:
                return None
            if opcode == 0x9:  # ping -> pong
                with self.send_lock:
                    self.sock.sendall(bytes([0x8A, 0x80 | len(payload)]) + b"\0\0\0\0" + payload)
                continue
            if opcode == 0xA:
                continue
            message += payload
            if first & 0x80:
                return message

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


# --- Doubao binary frames --------------------------------------------------------


def encode_frame(payload, sequence, audio, final):
    kind = 2 if audio else 1
    flags = 3 if final else 1
    serialization = 0 if audio else 1
    header = bytes([0x11, (kind << 4) | flags, (serialization << 4) | 1, 0])
    body = gzip.compress(payload)
    return header + struct.pack(">i", -abs(sequence) if final else sequence) + struct.pack(">I", len(body)) + body


def decode_frame(frame):
    """Returns (text, is_final); raises RuntimeError for error frames."""
    header_size = (frame[0] & 0x0F) * 4
    kind, flags = frame[1] >> 4, frame[1] & 0x0F
    compression = frame[2] & 0x0F
    offset = header_size
    sequence = 0
    if kind == 15:
        code = struct.unpack(">I", frame[offset:offset + 4])[0]
        raise RuntimeError("doubao rejected the request (code %d)" % code)
    if flags & 1:
        sequence = struct.unpack(">i", frame[offset:offset + 4])[0]
        offset += 4
    size = struct.unpack(">I", frame[offset:offset + 4])[0]
    payload = frame[offset + 4:offset + 4 + size]
    if compression == 1:
        payload = gzip.decompress(payload)
    result = json.loads(payload or b"{}").get("result") or {}
    return result.get("text", ""), bool(flags & 2) or sequence < 0


def request_payload(hotwords, context_lines):
    request = {
        "model_name": "bigmodel", "enable_itn": True, "enable_punc": True,
        "enable_ddc": True, "enable_nonstream": True, "show_utterances": True, "result_type": "full",
    }
    context = {}
    if hotwords:
        context["hotwords"] = [{"word": word} for word in hotwords]
    lines = [line.strip() for line in context_lines if line.strip()][:MAX_CONTEXT_ITEMS]
    if lines:
        context["context_type"] = "dialog_ctx"
        context["context_data"] = [{"text": line} for line in lines]
    if context:
        request["corpus"] = {"context": json.dumps(context, ensure_ascii=False)}
    return json.dumps({
        "user": {"uid": "slashvibe-adapter"},
        "audio": {"format": "pcm", "codec": "raw", "rate": SAMPLE_RATE, "bits": 16, "channel": 1},
        "request": request,
    }, ensure_ascii=False).encode()


_HAN = "\u3400-\u4dbf\u4e00-\u9fff"  # CJK Unified Ideographs Ext. A + main block


def format_text(text):
    """Doubao puts spaces between Chinese characters in some results; drop them."""
    text = re.sub("(?<=[%s])[ \u00a0\u3000]+(?=[%s])" % (_HAN, _HAN), "", text)
    return re.sub("(?<=[%s])[ \u00a0\u3000]+(?=[\uff0c\u3002\uff01\uff1f\uff1b\uff1a\u3001])" % _HAN, "", text)


# --- adapter -----------------------------------------------------------------------


def connect(model, endpoint, api_key):
    url = endpoint or ENDPOINTS.get(model or "standard")
    if url is None:
        fail("not-configured", "unknown route %r (use standard or agent-plan)" % model)
    if not api_key:
        fail("not-configured", "API key is empty")
    request_id = str(uuid.uuid4())
    headers = {
        "X-Api-Key": api_key,
        "X-Api-Resource-Id": RESOURCE_ID,
        "X-Api-Request-Id": request_id,
        "X-Api-Connect-Id": request_id,
    }
    try:
        return WebSocket(url, headers)
    except HandshakeError as error:
        code = {401: "unauthorized", 403: "unauthorized", 429: "quota"}.get(error.status, "failed")
        fail(code, "handshake %s" % error)
    except socket.gaierror as error:
        fail("network", "dns: %s" % error)
    except (OSError, ConnectionError) as error:
        fail("unreachable", "connect: %s" % error)


def receive_loop(ws):
    try:
        while True:
            message = ws.receive()
            if message is None:
                fail("failed", "doubao closed the connection before the final result")
            text, is_final = decode_frame(message)
            if not is_final:
                if text:
                    emit({"type": "partial", "text": format_text(text)})
                continue
            if text:
                emit({"type": "final", "text": format_text(text)})
            emit({"type": "done"})
            os._exit(0)
    except RuntimeError as error:
        fail("failed", str(error))
    except (OSError, ConnectionError, ValueError) as error:
        fail("failed", "receive: %s" % error)


def main():
    reader = LineReader(sys.stdin.fileno())
    start = reader.readline()
    if start is None or start.get("type") != "start":
        fail("failed", "first message must be start")
    if start.get("version") != 1:
        fail("not-configured", "unsupported protocol version %r" % start.get("version"))
    if start.get("sampleRate") != SAMPLE_RATE:
        fail("not-configured", "doubao needs 16 kHz audio, got %r" % start.get("sampleRate"))
    started_at = time.monotonic()

    ws = connect(start.get("model", ""), start.get("endpoint"), os.environ.get("SLASHVIBE_API_KEY", ""))
    emit({"type": "ready"})
    threading.Thread(target=receive_loop, args=(ws,), daemon=True).start()

    # Hold audio until the first frame (with context) is out.
    queued = bytearray()
    context_lines = []
    finished = False
    wait_for_context = bool(start.get("contextPlanned"))
    while wait_for_context:
        remaining = CONTEXT_WAIT_SECONDS - (time.monotonic() - started_at)
        if remaining <= 0:
            break
        try:
            message = reader.readline(remaining)
        except EOFError:
            os._exit(0)
        if message is None:
            break
        kind = message.get("type")
        if kind == "audio":
            queued += base64.b64decode(message["data"])
        elif kind == "context":
            context_lines = message.get("lines") or []
            break
        elif kind == "finish":
            finished = True
            break
        elif kind == "cancel":
            os._exit(0)
    log("first frame after %d ms, context lines=%d" % ((time.monotonic() - started_at) * 1000, len(context_lines)))

    sequence = 1
    ws.send_binary(encode_frame(request_payload(start.get("hotwords") or [], context_lines), sequence, audio=False, final=False))
    sequence += 1

    # Always keep one packet back so the end-of-audio flag lands on real audio.
    pending = queued
    while not finished:
        while len(pending) >= PACKET_BYTES * 2:
            ws.send_binary(encode_frame(bytes(pending[:PACKET_BYTES]), sequence, audio=True, final=False))
            del pending[:PACKET_BYTES]
            sequence += 1
        try:
            message = reader.readline()
        except EOFError:
            os._exit(0)
        kind = message.get("type")
        if kind == "audio":
            pending += base64.b64decode(message["data"])
        elif kind == "finish":
            finished = True
        elif kind == "cancel":
            os._exit(0)

    packets = [bytes(pending[i:i + PACKET_BYTES]) for i in range(0, len(pending), PACKET_BYTES)] or [b""]
    for index, packet in enumerate(packets):
        ws.send_binary(encode_frame(packet, sequence, audio=True, final=index == len(packets) - 1))
        sequence += 1

    # The receive thread emits final + done and exits; wait for it (the App enforces its own deadline).
    while True:
        time.sleep(1)


if __name__ == "__main__":
    main()
