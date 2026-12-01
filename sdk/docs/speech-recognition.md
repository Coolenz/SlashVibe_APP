# A speech recognition plugin

A `speech-recognition` plugin connects SlashVibe's voice input to a
recognition service of your choice: a cloud service such as Doubao, OpenAI,
Groq or Deepgram, or a model running on the user's Mac. SlashVibe records the
audio, hands it to your adapter, and types the text that comes back.

There is no library to copy and no WebSocket to speak. An adapter is any
program that reads JSON Lines from standard input and writes JSON Lines to
standard output. What `kind` is, and how the app treats the two kinds of
plugin, is in [manifest.md](manifest.md), section 2.3.

## 1. The folder and the manifest

```
my-asr/
  manifest.json
  adapter.py        the adapter, in any language
```

```json plugin-manifest
{
  "id": "com.example.my-asr",
  "kind": "speech-recognition",
  "displayName": "My recognition service",
  "entry": "adapter.py",
  "engine": { "type": "python", "version": "3.9" },
  "version": "1.0.0",
  "config": [
    { "key": "apiKey", "title": "API Key", "type": "secret" },
    { "key": "model", "title": "Model", "type": "choice", "options": ["fast", "accurate"] },
    { "key": "endpoint", "title": "Service address", "type": "string" }
  ]
}
```

- `kind` must be `speech-recognition`. A manifest without it is a `device`
  plugin, and the app starts it as one.
- A `speech-recognition` plugin cannot declare `page`.
- `engine` may be omitted. Then `entry` must be an executable file: a shebang
  on the first line and the execute bit set.
- Importing a package with an `id` that is already installed replaces that
  plugin and keeps its settings, so you can import again after every change.

### The three config keys the app reads itself

| `key` | Type the app requires | Where the app hands it to you |
|---|---|---|
| `apiKey` | `secret` | The environment variable `SLASHVIBE_API_KEY`. Unset when the user left it empty |
| `model` | `string` or `choice` | `start.model`. An empty string when unset |
| `endpoint` | `string` | `start.endpoint`. `null` when unset |

Declare only the ones you use. The app does not interpret `model` and
`endpoint`: `model` can be a model name, a route name or anything else your
service takes. A reserved key with another type is rejected at import.

Every other `config` entry is yours alone. Read it from the JSON file whose
path is in `SLASHVIBE_PLUGIN_CONFIG` ([process.md](process.md#31-config-file)).

You also get three switches for free, with nothing to declare: **Screen
context**, **OCR** and **Hot words**. They are shown in **Manage plugins** and
in Settings › Voice, next to your other settings. When one is off, the app
collects and sends nothing for it, and your adapter needs no code for that.

## 2. One dictation, one process

```
the app                               your adapter
 │ start the process ───────────────▶ │
 │ start ───────────────────────────▶ │  connect, or load the model
 │ audio, audio, … ─────────────────▶ │
 │ ◀─────────────────────────── ready │  within 10 s of the start
 │ audio … pause … audio ───────────▶ │
 │ ◀──────────────────── final, final │
 │ finish ──────────────────────────▶ │  the key was released
 │ ◀──────────────────────────── done │  within 120 s of finish
 │                       the process exits
```

- The process is started when the dictation key is pressed and exits after
  `done` or `error`. Nothing of it stays running in between.
- Audio starts flowing right after `start`, before you have replied `ready`.
  Buffer it, and send it to your service once you are connected.
- `cancel` can arrive at any moment. Exit as soon as you can; no reply is
  needed.
- A retry from a saved record runs a new process and replays the recording
  faster than real time. Do not assume that audio arrives at real-time speed.
- One dictation is at most 10 minutes long.

## 3. Messages

One message per line, UTF-8, each with a `type` field.

The app writes to your standard input:

| `type` | Fields | When |
|---|---|---|
| `start` | `version` (1), `sampleRate`, `encoding` (`pcm_s16le`), `channels` (1), `language` (a two-letter code such as `zh`, or `null`), `hotwords` (array of strings), `model`, `endpoint`, `contextPlanned` (boolean) | First, once |
| `audio` | `data`: base64-encoded 16-bit mono PCM, about 100 ms per message | While the key is held |
| `context` | `lines`: text from the screen | At most once, and only when `contextPlanned` is `true` |
| `pause` | none | The app detected a clear pause in the speech. A hint: cut a segment here if your service works that way, or ignore it |
| `finish` | none | The key was released; no more audio follows |
| `cancel` | none | The user cancelled |

You write to standard output:

| `type` | Fields | Rule |
|---|---|---|
| `ready` | none | Within 10 seconds of the start |
| `partial` | `text` | Optional. The app does not display it |
| `final` | `text` | A piece of finished text, zero or more times. The app joins the pieces in order, with a space only where the last character of the piece before and the first of the next are both ASCII |
| `done` | none | After `finish`, once every `final` is sent. Then exit |
| `error` | `code`, `message` | A fatal error. Then exit |

Only additions are made within version 1: new optional fields, new message
types, new error codes. Ignore what you do not recognize. When `start.version`
is a version you do not support, reply `error` with the code `not-configured`
and exit.

## 4. Deadlines, errors and exit

| What happens | What the app does |
|---|---|
| No `ready` within 10 seconds of the start | Treated as unreachable; the process is ended |
| No `done` within 120 seconds of `finish` | Treated as a failed recognition; the process is ended |
| The process exits before `done` | Treated as a failed recognition |
| A line of standard output that is not valid JSON | Treated as a failed recognition. A valid line with an unknown `type` is ignored |
| A `ready` that arrives after its deadline | Ignored |

To end your process the app closes standard input, sends `SIGTERM` if the
process is still alive 2 seconds later, and `SIGKILL` 2 seconds after that.

| `error.code` | Use it when | The user is told |
|---|---|---|
| `unauthorized` | The service rejected the API Key | The recognition service rejected the API Key; check Settings |
| `quota` | The quota is used up or the request was rate-limited | The service quota is exhausted or rate-limited |
| `unreachable` | You cannot reach the service | Cannot reach the recognition service (recording saved) |
| `network` | This Mac is offline | Network unavailable (recording saved) |
| `not-configured` | A setting is missing or wrong | The recognition service is not configured yet; check Settings |
| `failed` | Anything else | The recognition plugin failed to recognize (recording saved) |

- `message` goes to the log, not to the user. Never put the API Key in it.
- Whatever the failure, the recording is saved when any sound was captured,
  and the user can retry it from the record.

## 5. What the process receives

| Environment variable | Content |
|---|---|
| `SLASHVIBE_API_KEY` | The `apiKey` setting. Unset when empty |
| `SLASHVIBE_PLUGIN_CONFIG` | Path of the JSON file with every config value |
| `SLASHVIBE_PLUGIN_DATA` | Your plugin's data directory. It survives an uninstall |
| `SLASHVIBE_PLUGIN_LANGUAGE` | The app's UI language |
| `SLASHVIBE_ADAPTER_PROTOCOL` | The protocol version: `1` |
| `PATH` | The user's login-shell `PATH`, so tools installed by Homebrew are found by name |

Your adapter runs as the current user, with the same access as a program in
Terminal. The working directory is not fixed: use absolute paths.

## 6. A minimal adapter

It replies with fixed text, which is enough to confirm that the pipe works:

```python
import json, sys

def emit(message):
    print(json.dumps(message), flush=True)

emit({"type": "ready"})
for line in sys.stdin:
    kind = json.loads(line)["type"]
    if kind == "finish":
        emit({"type": "final", "text": "The adapter works"})
        emit({"type": "done"})
        break
    if kind == "cancel":
        break
```

## 7. Try it

1. Import the folder under **Manage plugins**.
2. Select the plugin under **Settings › Voice › Recognition service** and fill
   in its settings.
3. Hold the dictation key and say a sentence.

When something goes wrong, the reason is in this plugin's **Output** and
**Logs** under **Manage plugins**: the error, and the last 600 bytes of what
the adapter wrote to standard error.

## Related

In the repository, the complete protocol is
`docs/modules/Plugins/speech-adapter-protocol-v1.md`, and
three ready-made adapters (Doubao, an OpenAI-compatible service, a local
whisper.cpp) are under `Examples/speech-plugins/`.
