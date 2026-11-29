"""Offline checks for the example speech recognition plugins: each adapter runs as a real
process against a local fake of its service and is driven over the adapter protocol; each
manifest declares the plugin kind and the reserved settings with the types SlashVibe requires.

    /usr/bin/python3 -m unittest discover -s Examples/speech-plugins/tests -v

Not part of the App test suite: the examples are samples, not App contracts.
"""

import ast
import base64
import gzip
import hashlib
import http.server
import json
import math
import os
import socket
import socketserver
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGINS = os.path.dirname(HERE)
PLUGIN_FOLDERS = ["doubao", "openai-compatible", "whisper-cpp"]
SAMPLE_RATE = 16000


def pcm(seconds):
    samples = (int(8000 * math.sin(2 * math.pi * 220 * i / SAMPLE_RATE)) for i in range(int(seconds * SAMPLE_RATE)))
    return b"".join(struct.pack("<h", s) for s in samples)


def run_adapter(plugin, start, audio, env, pauses_after=(), context=None):
    """Drives the plugin's adapter like the App does (engine + entry path) and returns its stdout messages."""
    process = subprocess.Popen(
        # -I -S: no site-packages, no user environment, so only the standard library imports.
        [sys.executable, "-I", "-S", os.path.join(PLUGINS, plugin, "adapter.py")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=dict(os.environ, SLASHVIBE_ADAPTER_PROTOCOL="1", **env))
    lines = [dict({"type": "start", "version": 1, "sampleRate": SAMPLE_RATE, "encoding": "pcm_s16le", "channels": 1,
                   "language": "zh", "hotwords": ["\u659c\u6760"], "model": "", "contextPlanned": context is not None}, **start)]  # Chinese test data, escaped
    if context is not None:
        lines.append({"type": "context", "lines": context})
    packet = SAMPLE_RATE * 2 // 10
    for index, offset in enumerate(range(0, len(audio), packet)):
        lines.append({"type": "audio", "data": base64.b64encode(audio[offset:offset + packet]).decode()})
        if index in pauses_after:
            lines.append({"type": "pause"})
    lines.append({"type": "finish"})
    payload = "".join(json.dumps(line, ensure_ascii=False) + "\n" for line in lines).encode()
    stdout, stderr = process.communicate(payload, timeout=30)
    return [json.loads(line) for line in stdout.decode().splitlines() if line.strip()], stderr.decode()


# --- fake Doubao -------------------------------------------------------------------


class FakeDoubao(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, reply_text="\u4f60\u597d \u4e16\u754c", status=101):  # Chinese test data, escaped
        super().__init__(("127.0.0.1", 0), FakeDoubaoHandler)
        self.reply_text = reply_text
        self.status = status
        self.config = None
        self.headers = {}
        self.audio_bytes = 0
        self.final_sequence = None


class FakeDoubaoHandler(socketserver.BaseRequestHandler):
    def read(self, count):
        data = b""
        while len(data) < count:
            chunk = self.request.recv(count - len(data))
            if not chunk:
                raise ConnectionError
            data += chunk
        return data

    def read_frame(self):
        first, second = self.read(2)
        length = second & 0x7F
        if length == 126:
            length = struct.unpack(">H", self.read(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self.read(8))[0]
        mask = self.read(4)
        return bytes(b ^ mask[i % 4] for i, b in enumerate(self.read(length)))

    def send_frame(self, payload):
        header = bytes([0x82]) + (bytes([len(payload)]) if len(payload) < 126 else bytes([126]) + struct.pack(">H", len(payload)))
        self.request.sendall(header + payload)

    def handle(self):
        server = self.server
        request = b""
        while b"\r\n\r\n" not in request:
            request += self.request.recv(4096)
        head = request.split(b"\r\n\r\n")[0].decode().split("\r\n")
        server.headers = dict(line.split(": ", 1) for line in head[1:])
        if server.status != 101:
            self.request.sendall(("HTTP/1.1 %d Nope\r\nContent-Length: 0\r\n\r\n" % server.status).encode())
            return
        accept = base64.b64encode(hashlib.sha1((server.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        self.request.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                              "Sec-WebSocket-Accept: %s\r\n\r\n" % accept).encode())
        while True:
            frame = self.read_frame()
            kind = frame[1] >> 4
            sequence, size = struct.unpack(">iI", frame[4:12])
            body = gzip.decompress(frame[12:12 + size])
            if kind == 1:
                server.config = json.loads(body)
                continue
            server.audio_bytes += len(body)
            if sequence < 0:
                server.final_sequence = sequence
                result = gzip.compress(json.dumps({"result": {"text": server.reply_text}}, ensure_ascii=False).encode())
                self.send_frame(bytes([0x11, 0x93, 0x11, 0]) + struct.pack(">iI", sequence, len(result)) + result)
                return


class DoubaoAdapterTests(unittest.TestCase):
    def serve(self, **kwargs):
        server = FakeDoubao(**kwargs)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.endpoint = {"endpoint": "ws://127.0.0.1:%d/api/v3/sauc/bigmodel_async" % server.server_address[1]}
        return server, {"SLASHVIBE_API_KEY": "test-key"}

    def test_streams_audio_with_context_and_returns_formatted_final(self):
        server, env = self.serve()
        audio = pcm(1.0)
        messages, _ = run_adapter("doubao", self.endpoint, audio, env, context=["\u5c4f\u5e55\u7b2c\u4e00\u884c", "\u7b2c\u4e8c\u884c"])  # Chinese test data, escaped

        self.assertEqual(messages[0], {"type": "ready"})
        self.assertEqual(messages[-2:], [{"type": "final", "text": "\u4f60\u597d\u4e16\u754c"}, {"type": "done"}])  # Chinese test data, escaped
        self.assertEqual(server.headers["X-Api-Key"], "test-key")
        self.assertEqual(server.headers["X-Api-Resource-Id"], "volc.seedasr.sauc.duration")
        corpus = json.loads(server.config["request"]["corpus"]["context"])
        self.assertEqual(corpus["hotwords"], [{"word": "\u659c\u6760"}])  # Chinese test data, escaped
        self.assertEqual(corpus["context_data"], [{"text": "\u5c4f\u5e55\u7b2c\u4e00\u884c"}, {"text": "\u7b2c\u4e8c\u884c"}])  # Chinese test data, escaped
        self.assertEqual(server.audio_bytes, len(audio))
        self.assertLess(server.final_sequence, 0)

    def test_rejected_key_is_unauthorized(self):
        _, env = self.serve(status=401)
        messages, _ = run_adapter("doubao", self.endpoint, pcm(0.3), env)
        self.assertEqual(messages[-1]["type"], "error")
        self.assertEqual(messages[-1]["code"], "unauthorized")

    def test_unknown_route_is_not_configured(self):
        messages, _ = run_adapter("doubao", {"model": "nowhere"}, pcm(0.3), {"SLASHVIBE_API_KEY": "k"})
        self.assertEqual(messages[-1]["code"], "not-configured")


# --- fake OpenAI-compatible service ----------------------------------------------------


class OpenAIAdapterTests(unittest.TestCase):
    def test_transcribes_each_segment_and_passes_previous_text_as_prompt(self):
        received = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                received.append((self.path, self.headers.get("Authorization"), body))
                reply = json.dumps({"text": "\u6bb5%d" % len(received)}, ensure_ascii=False).encode()  # Chinese test data, escaped
                self.send_response(200)
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                self.wfile.write(reply)

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        endpoint = "http://127.0.0.1:%d/v1" % server.server_address[1]
        env = {"SLASHVIBE_API_KEY": "sk-test"}

        messages, _ = run_adapter("openai-compatible", {"model": "whisper-test", "endpoint": endpoint}, pcm(2.0), env, pauses_after={9})

        self.assertEqual([m for m in messages if m["type"] == "final"], [{"type": "final", "text": "\u6bb51"}, {"type": "final", "text": "\u6bb52"}])  # Chinese test data, escaped
        self.assertEqual(messages[-1], {"type": "done"})
        self.assertEqual(received[0][0], "/v1/audio/transcriptions")
        self.assertEqual(received[0][1], "Bearer sk-test")
        self.assertIn("whisper-test".encode(), received[0][2])
        self.assertIn("\u6bb51".encode(), received[1][2])  # previous text as prompt

    def test_http_401_is_unauthorized(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                self.send_response(401)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        messages, _ = run_adapter("openai-compatible", {"endpoint": "http://127.0.0.1:%d/v1" % server.server_address[1]},
                                  pcm(1.0), {})
        self.assertEqual(messages[-1]["code"], "unauthorized")


# --- fake whisper-cli --------------------------------------------------------------


class WhisperCppAdapterTests(unittest.TestCase):
    def test_runs_whisper_cli_per_segment(self):
        directory = tempfile.mkdtemp()
        cli = os.path.join(directory, "whisper-cli")
        with open(cli, "w") as handle:
            handle.write('#!/bin/sh\nprintf "heard %s bytes" "$(wc -c < "$8" | tr -d " ")"\n')
        os.chmod(cli, os.stat(cli).st_mode | stat.S_IEXEC)

        config = os.path.join(directory, "config.json")
        with open(config, "w") as handle:
            json.dump({"model": "", "whisperCli": cli}, handle)

        messages, _ = run_adapter("whisper-cpp", {"language": "en"}, pcm(1.0), {"SLASHVIBE_PLUGIN_CONFIG": config})

        self.assertEqual(messages[-2:], [{"type": "final", "text": "heard %d bytes" % (44 + len(pcm(1.0)))}, {"type": "done"}])


class ManifestTests(unittest.TestCase):
    """The same rules the App checks on import (plugin-package-v1 "Plugin types")."""

    RESERVED_TYPES = {"apiKey": {"secret"}, "model": {"string", "choice"}, "endpoint": {"string"}}

    def test_manifests_declare_speech_recognition_plugins(self):
        ids = set()
        for folder in PLUGIN_FOLDERS:
            with open(os.path.join(PLUGINS, folder, "manifest.json")) as handle:
                manifest = json.load(handle)
            with self.subTest(folder=folder):
                for field in ("id", "displayName", "entry", "version"):
                    self.assertTrue(manifest.get(field), field)
                self.assertEqual(manifest["kind"], "speech-recognition")
                self.assertNotIn("page", manifest)
                self.assertTrue(os.path.isfile(os.path.join(PLUGINS, folder, manifest["entry"])))
                self.assertEqual(manifest["engine"]["type"], "python")
                self.assertEqual(manifest["engine"]["version"], "3.9")
                with open(os.path.join(PLUGINS, folder, manifest["entry"])) as source:
                    ast.parse(source.read(), feature_version=(3, 9))
                for item in manifest.get("config", []):
                    if item["key"] in self.RESERVED_TYPES:
                        self.assertIn(item["type"], self.RESERVED_TYPES[item["key"]], item["key"])
                ids.add(manifest["id"])
        self.assertEqual(len(ids), len(PLUGIN_FOLDERS))


if __name__ == "__main__":
    unittest.main()
