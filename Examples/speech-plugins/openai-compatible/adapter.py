#!/usr/bin/python3
"""SlashVibe speech recognition plugin for OpenAI-compatible /audio/transcriptions services
(OpenAI, Groq, a local whisper.cpp server, ...).

Protocol: docs/modules/VoiceInput/speech-adapter-protocol-v1.md (JSON Lines on stdin/stdout).
These services transcribe whole files, so audio is collected and sent one segment at a time:
at every `pause` hint and at `finish`.

Plugin settings (manifest.json):
  apiKey    service key, may be empty for a local server (SLASHVIBE_API_KEY)
  model     model name, empty = DEFAULT_MODEL below (start.model)
  endpoint  API base URL, empty = DEFAULT_BASE_URL below (start.endpoint)

Python 3.9 standard library only; SlashVibe runs it with the Python the manifest's `engine` resolves.
"""

import base64
import json
import os
import queue
import socket
import struct
import sys
import threading
import urllib.error
import urllib.request
import uuid

DEFAULT_BASE_URL = "https://api.openai.com/v1"
DEFAULT_MODEL = "whisper-1"
REQUEST_TIMEOUT_SECONDS = 60
# Whisper-style models invent text ("Thank you.") for near-empty audio; skip tiny segments.
MIN_SEGMENT_SECONDS = 0.3
# The previous text sent as `prompt` keeps names and punctuation consistent across segments.
PROMPT_TAIL_CHARS = 120

_stdout_lock = threading.Lock()


def emit(message):
    with _stdout_lock:
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def fail(code, message):
    emit({"type": "error", "code": code, "message": message})
    os._exit(1)


def wav(pcm, sample_rate):
    header = b"RIFF" + struct.pack("<I", 36 + len(pcm)) + b"WAVEfmt "
    header += struct.pack("<IHHIIHH", 16, 1, 1, sample_rate, sample_rate * 2, 2, 16)
    return header + b"data" + struct.pack("<I", len(pcm)) + pcm


def multipart(fields, audio):
    boundary = "SlashVibe-" + uuid.uuid4().hex
    body = b""
    for name, value in fields.items():
        body += ("--%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n" % (boundary, name, value)).encode()
    body += ("--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n"
             "Content-Type: audio/wav\r\n\r\n" % boundary).encode() + audio + b"\r\n"
    body += ("--%s--\r\n" % boundary).encode()
    return body, "multipart/form-data; boundary=" + boundary


def transcribe(pcm, start, previous):
    fields = {"model": start.get("model") or DEFAULT_MODEL, "response_format": "json"}
    if start.get("language"):
        fields["language"] = start["language"]
    prompt = " ".join(start.get("hotwords") or []) + " " + previous[-PROMPT_TAIL_CHARS:]
    if prompt.strip():
        fields["prompt"] = prompt.strip()
    body, content_type = multipart(fields, wav(pcm, start["sampleRate"]))
    base_url = start.get("endpoint") or DEFAULT_BASE_URL
    request = urllib.request.Request(base_url.rstrip("/") + "/audio/transcriptions", data=body, method="POST")
    request.add_header("Content-Type", content_type)
    api_key = os.environ.get("SLASHVIBE_API_KEY", "")
    if api_key:
        request.add_header("Authorization", "Bearer " + api_key)
    try:
        with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            return json.loads(response.read()).get("text", "").strip()
    except urllib.error.HTTPError as error:
        code = {401: "unauthorized", 403: "unauthorized", 402: "quota", 429: "quota"}.get(error.code, "failed")
        fail(code, "HTTP %d" % error.code)
    except urllib.error.URLError as error:
        if isinstance(error.reason, socket.gaierror):
            fail("network", "dns: %s" % error.reason)
        fail("unreachable", "%s" % error.reason)
    except (socket.timeout, ValueError) as error:
        fail("failed", "%s" % error)


def worker(start, segments):
    previous = ""
    while True:
        pcm = segments.get()
        if pcm is None:
            emit({"type": "done"})
            os._exit(0)
        if len(pcm) < MIN_SEGMENT_SECONDS * start["sampleRate"] * 2:
            continue
        text = transcribe(pcm, start, previous)
        if text:
            previous += text
            emit({"type": "final", "text": text})


def main():
    start = json.loads(sys.stdin.readline())
    if start.get("type") != "start" or start.get("version") != 1:
        fail("not-configured", "unsupported start message")
    segments = queue.Queue()
    threading.Thread(target=worker, args=(start, segments), daemon=True).start()
    emit({"type": "ready"})

    current = bytearray()
    for line in sys.stdin:
        message = json.loads(line)
        kind = message.get("type")
        if kind == "audio":
            current += base64.b64decode(message["data"])
        elif kind in ("pause", "finish"):
            segments.put(bytes(current))
            current = bytearray()
            if kind == "finish":
                segments.put(None)
                break
        elif kind == "cancel":
            os._exit(0)
    else:
        os._exit(0)  # stdin closed without finish: the App gave up on this session
    threading.Event().wait()


if __name__ == "__main__":
    main()
