# Implementing PluginLink without the official SDK

Use this page if you are writing a plugin in a language the official libraries do
not cover, or if you would rather own every line of the client. It is written
for developers and for coding agents working from this repository.

If you only need a working plugin, stop here and use a template instead:
`sdk/templates/node-widget` or `sdk/templates/swift-pixel`. They are built on
the official library and carry an `AGENTS.md` for your agent.

## 1. Read in this order

1. [protocol.md](protocol.md): every message, the sequencing rules, and tested
   examples. Take field names, closed sets and limits from its tables, never
   from memory.
2. [process.md](process.md): how the app launches, feeds and stops your process.
3. This page.
4. `sdk/schemas/protocol.schema.json` and `sdk/schemas/view.schema.json`: load
   them into your test suite to validate what you send.
5. [manifest.md](manifest.md) when you write your `manifest.json`.

The official clients are complete reference implementations of everything
below: `sdk/node/src/index.ts` (TypeScript) and `sdk/swift/PluginLinkClient.swift`
(Swift).

## 2. What a client is responsible for

```
┌──────────────────────────────── your process ────────────────────────────────┐
│                                                                              │
│  connection loop ── connect, send hello, wait for helloAck, reconnect        │
│        │                                                                     │
│  lifecycle ──────── ready after activate(); pong for every ping;             │
│        │            shutdown and SIGTERM → deactivate() → exit 0             │
│        │                                                                     │
│  message router ─── text frame → one JSON object, dispatch on `op`           │
│        │            binary frame → dispatch on the first byte                │
│        │                                                                     │
│  display session ── track active / inactive; gate frames, trees, displayStop │
│        │            keep-alive timer; backoff after denied; displayAvailable │
│        │                                                                     │
│  mic subscription  track subscribed / not; gate nothing, frames just arrive  │
│        │                                                                     │
│  your plugin ────── activate(), deactivate(), the feature itself             │
│                                                                              │
└──────────────────────────────────────────────────────────────────────────────┘
```

Keep these concerns apart. Most broken clients come from doing the handshake,
the session state and the feature in one callback.

## 3. Step by step

### 3.1 Read the access point

Read `SLASHVIBE_PLUGIN_WS_URL` and `SLASHVIBE_PLUGIN_TOKEN` from the
environment. If either is missing, the app did not launch you: print the
problem and exit. Do not guess a port and do not look for a config file that
names one.

### 3.2 Connect and say hello

1. Open a WebSocket to the URL. No TLS, no subprotocol, no extra headers.
2. Send `hello` as the first frame, within 5 seconds.
3. Accept exactly one reply:
   - `helloAck`: store `capabilities`; continue.
   - `error`: log `code` and `message`. The app is about to close the socket.
     For `unauthorized` and `unsupportedVersion`, exit; the app relaunches you
     with a fresh token if it still wants you.

### 3.3 Become ready

Run your initialization, then send `ready`. Nothing else may be sent before it.
Queue anything your code produces during initialization and flush the queue
after `ready` has been written to the socket.

### 3.4 Answer the heartbeat

For every `ping`, send `pong` promptly. Track whether a `ping` is outstanding
so that you never send more `pong` frames than `ping` frames, and so your
reconnect logic can detect a dead connection: if no `ping` arrives for about
15 seconds after you are ready, consider the connection lost.

Run blocking or CPU-heavy work off the thread that reads the socket.

### 3.5 Route incoming frames

- Text frame: parse exactly one JSON object; read `op`; dispatch. Unknown `op`
  values are the host talking to a newer client: ignore them.
- Binary frame: read the first byte. `0x02` is microphone audio. Anything else
  from the host is unexpected; ignore it without closing the connection.

### 3.6 Track the display session

Keep one variable with three states: `inactive`, `requesting`, `active`.

| Event | Transition | Also do |
|---|---|---|
| You want the screen and state is `inactive` | `inactive` → `requesting` | Send `displayStart`. |
| `displayStarted` | `requesting` → `active` | Store `width`, `height`, `logicalWidth`, `logicalHeight`, `maxFrameBytes`, `fps`. Start the keep-alive timer. Reset the retry delay. |
| `displayStartDenied` | `requesting` → `inactive` | Schedule a retry with exponential backoff (2 s, 4 s, … up to 30 s). |
| `displayStopped` | any → `inactive` | Stop the keep-alive timer and all frame production. Schedule a retry unless the reason is `pluginRequested`, `switched` or `hostStopping`. |
| `displayAvailable` | keep | Cancel the pending retry and send `displayStart` now if state is `inactive`. |
| You no longer want the screen and state is `active` | `active` → `inactive` | Send `displayStop`. Stop producing at once; do not wait for the app's `displayStopped`. |
| You no longer want the screen and state is `requesting` | keep | Remember that you stopped asking. If `displayStarted` arrives anyway, send `displayStop` at once. |
| Connection lost | any → `inactive` | Stop timers and frame production. |

Rules the state machine enforces:

- Send pixel frames, `displayView` and `displayStop` only in `active`.
  Outside it, a frame gets your connection closed.
- In `active`, send something at least once per second even if nothing changed:
  a pixel frame or the current `displayView`. The device hides the picture
  after 2 seconds without a frame.
- Do not exceed the granted `fps`. The host silently drops stale frames.
- Speaker audio (`0x03`) is allowed only in `active`. Send 20 ms of audio every
  20 ms.

### 3.7 Track the microphone subscription

Keep a boolean and the source you asked for. Send `micSubscribe` with a `source`
to request audio: `deviceMic` for the device's own microphone, `systemMic` for
the Mac's current default input. Repeat it at any time, it is idempotent. You
hold one subscription, so sending it with the other source switches it. On
`micSubscribed` set the boolean; on `micStopped` or `micSubscribeDenied` clear
it and retry with backoff if you still want audio. After a reconnect, start from
"not subscribed".

If you unsubscribe while your request is still unanswered and `micSubscribed`
arrives anyway, send `micUnsubscribe` at once. Otherwise the microphone stays on
for your plugin until the connection ends. In the same way, answer a
`micSubscribed` for a source you no longer want with `micSubscribe` for the
source you want now.

Binary frames with first byte `0x02` are 640 bytes of 16 kHz mono 16-bit
little-endian PCM: 20 ms each, 50 per second. Process them as a live stream.

### 3.8 Reconnect

When the socket closes and you did not receive `shutdown`:

1. Mark session and subscription as gone (section 3.6, 3.7).
2. Wait with exponential backoff, starting around 1 s and capped at 30 s.
3. Start again at 3.2 with the same URL and token.

If `error` arrived before the close, log it first. Its `message` tells you
which rule you broke.

A client that breaks the same rule on every connection would flap forever,
because the backoff starts over each time `ready` succeeds. Count consecutive
`invalidMessage` errors and exit after a few (the official library uses three).
The app then restarts the plugin with growing delays and shows the restarts,
instead of a status that flickers between **Running** and **Running ·
connecting…**.

### 3.9 Stop cleanly

Handle `shutdown`, `SIGTERM` and `SIGINT` through one function:

1. Stop timers and frame production. Stop reading application messages.
2. Run your `deactivate`: terminate child processes you started, flush and
   close files, close sockets.
3. Flush stdout and stderr.
4. Exit with status 0.

You have 2 seconds before `SIGTERM` and 5 before `SIGKILL`. Make sure that
your exit path cannot hang on a stuck child: terminate children, then exit,
without waiting longer than the budget allows.

### 3.10 Read config, write state

- Read configuration from the JSON file named by `SLASHVIBE_PLUGIN_CONFIG`.
  Values for every key you declared are present.
- Write persistent state only under `SLASHVIBE_PLUGIN_DATA`.
- Never print secret values.

## 4. Pitfalls by runtime

| Runtime | Watch out for |
|---|---|
| Node.js, Deno, Bun | A synchronous task longer than a few seconds starves `ping`. Use a worker thread or a child process. Do not call `process.exit()` from feature code: pending stdout may be lost and `deactivate` is skipped. |
| Python | stdout is block-buffered when piped, so `print` output reaches the **Output** tab late or never. Use `print(..., flush=True)`, `sys.stdout.reconfigure(line_buffering=True)` or `python -u`. CPU-bound work holds the GIL and delays the event loop: use a process, not a thread. Register signal handlers before you start long waits. |
| Go, Rust | Signal handling and concurrency are cheap here; the common mistake is exiting from a goroutine or task without running cleanup. |
| Swift | Drive the socket from a run loop or async task on the main actor and never block the main thread with `sleep` or a busy loop. Install `signal` handlers before starting the socket. |
| JVM, .NET | Default signal handling exits without running your cleanup. Register a shutdown hook or `Console.CancelKeyPress` handler. |
| Shell scripts | Not suitable. The heartbeat, the reconnect loop and binary framing need a real event loop. Write the feature in a real language and keep the script as a one-line launcher if you must. |

## 5. Test the client

**Against the schemas.** In your unit tests, validate every outgoing message
with `protocol.schema.json` and every tree with `view.schema.json`. They reject
unknown fields, so a misspelled field fails in your test instead of being
ignored by the host.

**Against the real host.** Inside the SlashVibe repository, the test suite
launches the templates (and any plugin passed via
`TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE` or placed under `plugins/`) against the
app's real connection server and checks that it connects, becomes ready, answers
the heartbeat and exits on `shutdown`:

```sh
./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
```

**By hand.** Import your plugin on **Manage plugins › Import Plugin** and work
through section 6.

## 6. Conformance checklist

Work through every row before you call the client done. For each one, write
down how you checked it.

| # | The client… | Check |
|---|---|---|
| 1 | sends `hello` as the first frame on every connection | Host log shows `pluginLink.session connected` and no `rejected`. |
| 2 | sends `ready` once per connection, after initialization, before any business message | Status reaches **Running**; no `invalidMessage` in the host log. |
| 3 | answers every `ping` within 5 s, also while busy | Start a 10-second CPU-heavy task; status stays **Running**. |
| 4 | exits with status 0 within 2 s of `shutdown` | Click **Restart Plugin**; the old PID is gone and no child process is left behind. |
| 5 | exits cleanly on `SIGTERM` | Run `kill -TERM <pid>`; the process exits promptly and the app restarts it. |
| 6 | sends frames, trees and `displayStop` only inside a session | Review the send paths; all go through the session gate. |
| 7 | keeps the picture alive | Show a static screen for 10 s; the device never shows its waiting screen. |
| 8 | retries with backoff after `displayStartDenied` | With a second plugin holding the screen, your retries are seconds apart, not milliseconds. |
| 9 | sends `displayStart` right after `displayAvailable` | While it is retrying, open the plugin's detail page: it requests the display at once and gets a preview session. |
| 10 | resends after a real disconnect and does not exit | Covered by the repository's conformance suite. Outside it, unit-test the reconnect path with a socket double. |
| 11 | frames binary correctly | Send a pixel frame; the host log shows no `unknown binary op` and no `display frame rejected`. |
| 12 | leaves optional fields out instead of sending `null` | Schema validation of your outgoing messages. |
| 13 | respects `capabilities` | Unit-test against a `helloAck` with `capabilities: []`: nothing is requested. |
| 14 | never logs secrets | Search your code for logging calls that include config values. |
| 15 | keeps state in the data directory | Uninstall and reinstall the plugin: state written under `SLASHVIBE_PLUGIN_DATA` survives. |

## 7. Report what was verified

When an agent implements a client, its final report should list:

- which checklist rows were verified, and how;
- which rows were not verified, and why;
- anything in the protocol that the implementation does not use.
