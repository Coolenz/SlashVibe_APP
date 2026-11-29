# Speech recognition plugins

SlashVibe hands dictation audio to a **speech recognition plugin**: a plugin folder whose
`manifest.json` says `"kind": "speech-recognition"` and whose entry is a speech adapter — a
program that talks to any recognition service (or runs a model locally) and sends the text back.
The adapter protocol is JSON Lines over stdin/stdout, one process per dictation:
[`docs/modules/VoiceInput/speech-adapter-protocol-v1.md`](../../docs/modules/VoiceInput/speech-adapter-protocol-v1.md).
Plugin package format: [`docs/modules/EmbeddedSystemIntegration/plugin-package-v1.md`](../../docs/modules/EmbeddedSystemIntegration/plugin-package-v1.md).
Setup walkthrough (Chinese): [`custom-speech-guide.md`](../../docs/modules/VoiceInput/custom-speech-guide.md).

| Plugin | Service | Settings |
|--------|---------|----------|
| `doubao/` | Doubao (Volcengine) streaming ASR; uses screen context as `dialog_ctx` | API key (X-Api-Key), route `standard` / `agent-plan`, optional endpoint |
| `openai-compatible/` | OpenAI-compatible `/v1/audio/transcriptions` (OpenAI, Groq, whisper.cpp server…) | API key (empty for local servers), model, API base URL |
| `whisper-cpp/` | local `whisper-cli`, offline | ggml model path, whisper-cli path |

## Install

1. **Plugins › Import plugin** and choose one of the folders above (the folder itself is
   copied; the source stays where it is). Or package it first and import the zip:

   ```bash
   ./Scripts/build/package_plugin.sh Examples/speech-plugins/doubao
   ```

2. Fill in its settings in **Plugins** or in **Settings › Voice** (same values either way).
3. Choose it under **Settings › Voice › Recognition service**.

All three use only the Python 3.9 standard library. The manifest declares
`"engine": {"type": "python", "version": "3.9"}`, so SlashVibe runs the adapter with a Python it
finds on your Mac (your login-shell `PATH`, then common install locations, then
`/usr/bin/python3`, which needs the Xcode Command Line Tools: `xcode-select --install`).
SlashVibe also gives the adapter your login-shell `PATH`, so tools installed by Homebrew are found.

## Offline tests

Each adapter runs as a real process against a local fake of its service; each manifest is
checked against the rules SlashVibe applies on import:

```bash
/usr/bin/python3 -m unittest discover -s Examples/speech-plugins/tests -v
```
