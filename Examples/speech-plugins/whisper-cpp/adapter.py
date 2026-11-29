#!/usr/bin/python3
"""SlashVibe speech recognition plugin for a local whisper.cpp build (fully offline).

Protocol: docs/modules/VoiceInput/speech-adapter-protocol-v1.md (JSON Lines on stdin/stdout).
whisper-cli transcribes whole files, so audio is collected and transcribed one segment at a
time: at every `pause` hint and at `finish`.

Plugin settings (manifest.json):
  model       path to a ggml model, empty = DEFAULT_MODEL_PATH below (start.model)
  whisperCli  path to whisper-cli, empty = DEFAULT_WHISPER_CLI below; read from the plugin
              config file SlashVibe passes in SLASHVIBE_PLUGIN_CONFIG

The defaults follow whisper.cpp's own build layout (~/whisper.cpp/build/bin, ~/whisper.cpp/models).

Python 3.9 standard library only; SlashVibe runs it with the Python the manifest's `engine` resolves.
"""

import base64
import json
import os
import queue
import struct
import subprocess
import sys
import tempfile
import threading

DEFAULT_WHISPER_CLI = "~/whisper.cpp/build/bin/whisper-cli"
DEFAULT_MODEL_PATH = "~/whisper.cpp/models/ggml-large-v3-turbo.bin"


def plugin_config():
    """Every setting the manifest declares, as SlashVibe saved it (missing file = defaults)."""
    path = os.environ.get("SLASHVIBE_PLUGIN_CONFIG")
    if not path:
        return {}
    try:
        with open(path) as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {}


WHISPER_CLI = os.path.expanduser(plugin_config().get("whisperCli") or DEFAULT_WHISPER_CLI)
SEGMENT_TIMEOUT_SECONDS = 100
# Whisper invents text ("Thank you.") for near-empty audio; skip tiny segments.
MIN_SEGMENT_SECONDS = 0.3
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


def transcribe(pcm, start, previous):
    model = os.path.expanduser(start.get("model") or DEFAULT_MODEL_PATH)
    with tempfile.NamedTemporaryFile(suffix=".wav") as audio:
        audio.write(wav(pcm, start["sampleRate"]))
        audio.flush()
        command = [WHISPER_CLI, "-m", model, "-l", start.get("language") or "auto", "-nt", "-np", "-f", audio.name]
        prompt = " ".join(start.get("hotwords") or []) + " " + previous[-PROMPT_TAIL_CHARS:]
        if prompt.strip():
            command += ["--prompt", prompt.strip()]
        try:
            result = subprocess.run(command, capture_output=True, timeout=SEGMENT_TIMEOUT_SECONDS)
        except FileNotFoundError:
            fail("not-configured", "whisper-cli not found at %s" % WHISPER_CLI)
        except subprocess.TimeoutExpired:
            fail("failed", "whisper-cli timed out")
    if result.returncode != 0:
        sys.stderr.write(result.stderr.decode(errors="replace")[-600:])
        fail("failed", "whisper-cli exit %d" % result.returncode)
    return result.stdout.decode(errors="replace").strip()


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
    if not os.access(WHISPER_CLI, os.X_OK):
        fail("not-configured", "whisper-cli not executable at %s" % WHISPER_CLI)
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
