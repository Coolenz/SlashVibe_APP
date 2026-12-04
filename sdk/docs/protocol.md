# PluginLink v1: protocol reference

This is the complete reference for talking to the SlashVibe app over its local
WebSocket. Read it if you are writing a plugin without the official libraries, or
if you are maintaining one of those libraries. A coding agent can implement a
client from this page alone.

- **Authority.** The wire contract is owned by the host. The authoritative
  specification is `docs/modules/Plugins/plugin-link-v1.md`
  (written for the host team, with host-side design and verification
  notes). This page is the reference for plugin authors. If the two
  disagree, that specification wins and this page has a bug.
- **Examples are tested.** Every JSON example on this page is decoded by the
  host's real codec and validated against `sdk/schemas/protocol.schema.json` on
  every test run. Copy them freely.
- **Machine-readable form.** `sdk/schemas/protocol.schema.json` describes every
  text-frame message. `sdk/schemas/view.schema.json` describes the component
  tree. Both reject unknown fields, which the host itself ignores, so a
  misspelled field fails in your tests instead of being silently dropped.
- **Related pages.** [process.md](process.md) covers how the app launches and
  stops your process. [implementing.md](implementing.md) is a step-by-step guide
  plus a conformance checklist for hand-written clients.

Throughout this page, **plugin → host** means sent by your process, and
**host → plugin** means sent by the app.

## 1. Transport

| Property | Value |
|---|---|
| Server | The app listens on `127.0.0.1`. The port is assigned by the system at app launch. |
| URL | `ws://<host>:<port>/`, delivered in the `SLASHVIBE_PLUGIN_WS_URL` environment variable |
| Authentication | A per-launch token in the `SLASHVIBE_PLUGIN_TOKEN` environment variable, sent inside `hello` |
| TLS, subprotocols, custom headers | None. Nothing goes in the URL query string or HTTP headers. |
| Connections | One active connection per plugin. A new connection with the same token replaces the old one; the app closes the old connection without telling you. |
| Ordering | Frames arrive in the order they were sent, per direction. |
| Keep-alive | Application-level `ping` / `pong` only (section 2.3). The app sends no WebSocket protocol-level ping frames. |

### 1.1 Frame types

| WebSocket frame | Carries | Rule |
|---|---|---|
| Text | Exactly one JSON object, UTF-8 | The top-level `op` field names the message. Payload fields sit next to `op`, not nested. |
| Binary | One op byte followed by the raw payload | See section 5. There is no other header. |

A text frame that is not valid JSON, or a message whose `op` is unknown, is a
protocol violation: the app sends `error` with code `invalidMessage` and closes
the connection.

### 1.2 Field conventions

- Field names are case-sensitive.
- Optional fields that are absent and fields that are `null` mean the same thing
  to the app. Leave them out rather than sending `null`.
- Unknown fields in a message are ignored. Adding a field is therefore a
  compatible change; a new `op` is a protocol change.
- Integers are JSON numbers without a fraction.

## 2. Connection lifecycle

```
connect
  │  first frame, within 5 s
  ▼
hello ──────────────▶ helloAck ──▶ (your activate() returns) ──▶ ready ──▶ business messages
  │                        │                                              │
  │ unauthorized           │ protocolVersion not supported                │ ping every 5 s
  │ or unsupportedVersion  │                                              │ must be answered by pong
  ▼                        ▼                                              ▼
error + close         error + close                              timeout: the app kills your process

shutdown ──▶ (your deactivate() returns) ──▶ exit 0
```

### 2.1 Handshake

1. Connect to the URL from `SLASHVIBE_PLUGIN_WS_URL`.
2. Send `hello` as the very first frame. You have 5 seconds from connection.
3. Wait for `helloAck`. Do not send anything else before it.
4. Run your initialization, then send `ready`.

The app answers `hello` in one of three ways:

| Reply | Meaning | What to do |
|---|---|---|
| `helloAck` | Accepted. `capabilities` lists what this host supports. | Continue. |
| `error` with `code: "unauthorized"` | The token is not valid in this app run. | The app closes the connection. Do not retry with the same token: exit and let the app relaunch you. |
| `error` with `code: "unsupportedVersion"` | The app does not speak your `protocolVersion`. | The app closes the connection. Exit. |

Tokens are minted when the app launches your process. A token is valid until
the app relaunches, uninstalls or replaces your plugin. Reconnecting within one
process lifetime reuses the same token.

### 2.2 Ready

`ready` tells the app that your initialization finished. The app shows your
plugin as **Running** only after it arrives; until then the status reads
**Running · connecting…**.

- Send it exactly once per connection, after `helloAck`.
- Send it only after your initialization has completed.
- Send no business message before it. A business message that arrives first is a
  protocol violation and the connection is closed.
- In the shipping app, readiness must arrive within 15 seconds of launch
  (`readyTimeoutSeconds: 15`); otherwise the app stops the process and marks it
  **Can’t start · not responding**.
- After a reconnect, send `ready` again on the new connection.

### 2.3 Heartbeat

Once you are ready, the app sends `ping` every 5 seconds. You must answer each
one with `pong` within 5 seconds.

- Answer from your event loop. Business traffic does not count as an answer.
- Never block your event loop for more than a few seconds. CPU-heavy or blocking
  work belongs on a worker thread or in a child process.
- At most one `ping` is outstanding at a time. A `pong` with no `ping` waiting
  for it is ignored.
- If a `pong` is late, the app sends `SIGKILL` to your process and restarts it
  with backoff (see [process.md](process.md#restart-behaviour)).

### 2.4 Disconnect and reconnect

The connection can drop without a `shutdown`: the app restarted, the network
stack hiccuped, or the app closed you for a protocol violation.

- Reconnect with backoff and start again from `hello`. Never exit just because
  the socket closed.
- Before closing for a protocol violation, the app sends an `error` frame. Log
  its `message`: it names the rule you broke.
- A real disconnect ends your display session and removes your microphone
  subscription. Request both again after the new connection is ready.
- A new connection that replaces an old one (same token) keeps the session and
  subscription; repeat `displayStart` or `micSubscribe` on the new connection to
  resume.

### 2.5 Shutdown and exit

The app sends `shutdown` when it wants your process to go away: the user
disabled, restarted, uninstalled or upgraded the plugin, or the app is quitting.

1. Stop sending business messages.
2. Run your cleanup. Reap child processes, close files and network connections.
3. Exit with status 0.

The app waits 2 seconds after `shutdown`, then sends `SIGTERM`; 5 seconds after
the stop began, it sends `SIGKILL`. If your connection is already gone when the
stop begins, `SIGTERM` is sent straight away. Handle `SIGTERM` and `SIGINT` the
same way as `shutdown`. The app kills only the process it launched: child
processes you started are yours to clean up.

`shutdown` is the only reason to exit on your own.

## 3. Timeouts and limits

| What | Value | If exceeded |
|---|---|---|
| `hello` after connecting | 5 s | Connection closed |
| `ready` after process launch | 15 s (shipping app) | Process stopped and marked **Can’t start · not responding** |
| `pong` after `ping` | 5 s | Process killed and restarted |
| Exit after `shutdown` | 2 s, then `SIGTERM`; 5 s in total, then `SIGKILL` | Forced exit |
| Frames without a valid display frame | 2 s | Device shows its waiting screen; the session stays |
| Component trees | Host renders at most one per 100 ms | Later trees are dropped silently |
| Late frames after the host ended your session | 500 ms grace | Dropped; after that, a frame without a session is a protocol violation |
| Badge text | First 8 characters kept | Rest is cut |
| Component tree | 200 nodes; 50 list or hint items; 500 characters per string | Whole tree rejected with `invalidView` |
| Pixel frame | `maxFrameBytes` from `displayStarted` | Frame rejected with `tooLarge` |

## 4. Messages

Each message below lists its direction, when it is valid, its fields, and an
example. "Protocol violation" always means: the app sends `error` with code
`invalidMessage` and closes the connection.

### 4.1 Handshake and lifecycle

#### `hello`

| | |
|---|---|
| Direction | plugin → host |
| Valid | First frame on every connection, within 5 s |
| Reply | `helloAck`, or `error` then close |

| Field | Type | Required | Description |
|---|---|---|---|
| `protocolVersion` | integer | yes | `1` for this version of the protocol |
| `token` | string | yes | Value of `SLASHVIBE_PLUGIN_TOKEN` |

```json plugin-link:hello
{ "op": "hello", "protocolVersion": 1, "token": "3f9c0e12ab34cd56ef7809a1b2c3d4e5" }
```

#### `helloAck`

| | |
|---|---|
| Direction | host → plugin |
| Sent | In reply to a valid `hello` |

| Field | Type | Required | Description |
|---|---|---|---|
| `protocolVersion` | integer | yes | Protocol version the host speaks |
| `capabilities` | array of string | no | Capabilities the host supports; see section 4.1.1 |

```json plugin-link:helloAck
{
  "op": "helloAck",
  "protocolVersion": 1,
  "capabilities": ["display", "input", "mic", "speaker", "page", "view"]
}
```

##### 4.1.1 Capabilities

Send a request only if the matching capability is present. An older host may
omit the field entirely; treat that as an empty list.

| Capability | Lets you |
|---|---|
| `display` | send `displayStart`, `displayStop` and binary `0x01` frames; receive display notices |
| `view` | send `displayView` |
| `input` | receive `joystickState` and `keyState` during a session on the device |
| `mic` | send `micSubscribe` / `micUnsubscribe`; receive microphone notices and binary `0x02` frames. Covers both sources, `deviceMic` and `systemMic` |
| `speaker` | send binary `0x03` frames |
| `page` | send `pagePost` and `badge`; receive `pageMessage` |

`languageChanged` is sent only to plugins whose manifest declares a `page`.

#### `ready`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `helloAck`, after initialization, before any business message |
| If misused | Sent early: protocol violation. Sent twice on one connection: the repeat is ignored. |

No fields.

```json plugin-link:ready
{ "op": "ready" }
```

#### `ping`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Every 5 s once you are ready; at most one outstanding |
| Required reply | `pong` within 5 s, or your process is killed |

No fields.

```json plugin-link:ping
{ "op": "ping" }
```

#### `pong`

| | |
|---|---|
| Direction | plugin → host |
| Valid | Only to answer a `ping` you received and have not answered yet |

No fields.

```json plugin-link:pong
{ "op": "pong" }
```

#### `shutdown`

| | |
|---|---|
| Direction | host → plugin |
| Sent | When the app wants your process to exit |
| Required reply | Clean up, then exit 0 within 2 s |

No fields. After sending it, the app ignores everything else you send and stops
the heartbeat.

```json plugin-link:shutdown
{ "op": "shutdown" }
```

#### `error`

| | |
|---|---|
| Direction | host → plugin |
| Sent | As the last frame before the app closes your connection |

| Field | Type | Required | Description |
|---|---|---|---|
| `code` | string | yes | One of `unauthorized`, `unsupportedVersion`, `invalidMessage` |
| `message` | string | yes | Human-readable explanation; log it |

```json plugin-link:error
{ "op": "error", "code": "invalidMessage", "message": "business message before ready" }
```

| `code` | Meaning |
|---|---|
| `unauthorized` | The token in `hello` is not valid in this app run. |
| `unsupportedVersion` | The host does not speak the `protocolVersion` you sent. |
| `invalidMessage` | Anything else that breaks the protocol: non-JSON text frame, unknown `op`, missing or mistyped required field, unknown binary op byte, business message before `ready`, or a sequencing violation listed in this page. |

### 4.2 Display session

A display session gives your plugin the device screen, its keys and joystick,
and its speaker. One plugin holds the device slot at a time. The screen itself
has one source — the built-in board or one plugin — and the user switches
between them with `KEY4` on the device. When your plugin is not the selected
source, `displayStart` answers `busy` and holding a session ends with
`switched`; `displayAvailable` fires when the user selects your plugin again.

#### `displayStart`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready`, when `capabilities` contains `display` |
| Reply | `displayStarted` or `displayStartDenied` |
| If misused | `fps` outside 15 / 30 / 45 / 60 is a protocol violation |

| Field | Type | Required | Description |
|---|---|---|---|
| `fps` | integer | no | Requested frame rate: one of `15`, `30`, `45`, `60`. Default `30`. |

Sending it again while you hold a session re-authorizes: the app answers with a
fresh `displayStarted` (parameters may have changed) or with
`displayStartDenied`, which also ends your current session.

```json plugin-link:displayStart
{ "op": "displayStart", "fps": 30 }
```

```json plugin-link:displayStart
{ "op": "displayStart" }
```

#### `displayStartDenied`

| | |
|---|---|
| Direction | host → plugin |
| Sent | The app refused a `displayStart` |
| Effect | None on the connection. You may retry later. |

| Field | Type | Required | Description |
|---|---|---|---|
| `reason` | string | yes | `busy` or `deviceUnavailable` |

| `reason` | Meaning | What to do |
|---|---|---|
| `busy` | Another plugin holds the display, or the user has selected another display source with `KEY4`. | Wait and retry with backoff. Watch for `displayAvailable`. |
| `deviceUnavailable` | No device is connected, and the app is not giving you a preview surface. | Retry with backoff. Watch for `displayAvailable`. |

```json plugin-link:displayStartDenied
{ "op": "displayStartDenied", "reason": "busy" }
```

#### `displayStarted`

| | |
|---|---|
| Direction | host → plugin |
| Sent | A display session is now active |

| Field | Type | Required | Description |
|---|---|---|---|
| `width` | integer | yes | Width in pixels of each frame you must send (currently `480`) |
| `height` | integer | yes | Height in pixels of each frame you must send (currently `800`) |
| `logicalWidth` | integer | yes | Width of the logical canvas your content is designed for (currently `800`) |
| `logicalHeight` | integer | yes | Height of the logical canvas (currently `480`) |
| `format` | string | yes | Frame encoding (currently `jpeg`) |
| `maxFrameBytes` | integer | yes | Maximum size of one frame in bytes (currently `327680`) |
| `fps` | integer | yes | Frame rate tier the session was granted: your request or the default `30` |

Take these values from the message; do not hard-code the current ones.

The logical canvas is landscape (`800×480`); the frame is portrait (`480×800`).
**The frame is the logical picture rotated 90° counter-clockwise.** Draw the
logical picture as a normal image with its origin at the top-left, then rotate
it: the picture's top edge becomes the frame's left edge and its left edge
becomes the frame's bottom edge. The user turns the device 90° clockwise to see
the picture upright. In a coordinate system whose origin is the bottom-left and
whose `y` points up, the same rule reads: logical `(x, y)` maps to frame
`(width − y, x)`.

```json plugin-link:displayStarted
{
  "op": "displayStarted",
  "width": 480,
  "height": 800,
  "logicalWidth": 800,
  "logicalHeight": 480,
  "format": "jpeg",
  "maxFrameBytes": 327680,
  "fps": 30
}
```

#### `displayStop`

| | |
|---|---|
| Direction | plugin → host |
| Valid | Only while you hold a session |
| Reply | `displayStopped` with reason `pluginRequested` |
| If misused | Without a session: protocol violation |

No fields.

```json plugin-link:displayStop
{ "op": "displayStop" }
```

#### `displayStopped`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Exactly once when your session ends |

| Field | Type | Required | Description |
|---|---|---|---|
| `reason` | string | yes | `pluginRequested`, `deviceUnavailable`, `switched` or `hostStopping` |

| `reason` | Meaning | What to do |
|---|---|---|
| `pluginRequested` | Confirms your own `displayStop`. | Nothing. |
| `deviceUnavailable` | The device went away, or the app moved you off a preview surface. | Stop sending frames. Retry `displayStart` with backoff; `displayAvailable` may arrive right after. |
| `switched` | The user selected another display source with `KEY4`. The device is still there. | Stop sending frames. Do not retry: it would only earn `busy`. `displayAvailable` fires when the user selects your plugin again. |
| `hostStopping` | The app is quitting. | Stop sending frames. `shutdown` follows. |

```json plugin-link:displayStopped
{ "op": "displayStopped", "reason": "deviceUnavailable" }
```

#### `displayAvailable`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Once each time a display surface becomes available to you |

The app sends it in these situations:

- The user opened your plugin's detail page, so you can have a preview session.
- The simulated device was switched on, or switched to the plugin channel.
- The user selected your plugin as the display source with `KEY4`.
- The Mac woke up (or the device became ready again) and your plugin is the
  selected source.
- Your preview session just ended because the device became free
  (`displayStopped` with `deviceUnavailable` arrives first).

The app does not announce it when another plugin releases the device. Keep
retrying with backoff while you are waiting for the screen.

Send `displayStart` immediately if you want the display and have no session.
The message does not guarantee success: the answer can still be
`displayStartDenied`.

No fields.

```json plugin-link:displayAvailable
{ "op": "displayAvailable" }
```

#### `displayFrameRejected`

| | |
|---|---|
| Direction | host → plugin |
| Sent | One per bad frame or component tree |
| Effect | The frame is dropped. Session and connection stay. The next good frame is accepted. |

| Field | Type | Required | Description |
|---|---|---|---|
| `reason` | string | yes | `tooLarge`, `malformed`, `progressive`, `sizeMismatch` or `invalidView` |

| `reason` | Meaning |
|---|---|
| `tooLarge` | Frame is larger than `maxFrameBytes`. |
| `malformed` | Empty payload; SOI or EOI missing; data after EOI or more than one image; no baseline frame header (SOF0) or no scan data; not 8-bit or not three components. |
| `progressive` | Progressive JPEG (contains a SOF2 marker). Send baseline JPEG. |
| `sizeMismatch` | Frame dimensions differ from `displayStarted`. |
| `invalidView` | Component tree is invalid; see [display.md](display.md#3-component-tree). |

```json plugin-link:displayFrameRejected
{ "op": "displayFrameRejected", "reason": "sizeMismatch" }
```

#### `displayView`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready`, when `capabilities` contains `view`, while you hold a session |
| If misused | Without a session: protocol violation (same 500 ms grace as frames) |

Send a component tree and the app draws it for you in the device's native style.
It is an alternative to sending your own JPEG frames; you can mix both in one
session. See [display.md](display.md#3-component-tree) for the component catalogue.

| Field | Type | Required | Description |
|---|---|---|---|
| `tree` | object | yes | One root component node |

Resend the current tree at least once per second while visible: the device
drops the picture after 2 seconds without a frame. The host renders at most one
tree per 100 ms; send changes, not a stream faster than that.

```json plugin-link:displayView
{
  "op": "displayView",
  "tree": {
    "type": "stack",
    "axis": "vertical",
    "spacing": 16,
    "children": [
      { "type": "text", "text": "Today", "style": "title" },
      { "type": "list", "selected": 0, "items": [ { "title": "Write the report", "caption": "due 17:00" } ] }
    ]
  }
}
```

### 4.3 Input

Input events reach you only during a session on the device. A preview surface
has no keys and no joystick. There is no message to subscribe or unsubscribe,
and you never acknowledge an event.

#### `joystickState`

| | |
|---|---|
| Direction | host → plugin |
| Sent | While you hold a device session, whenever the joystick state changes |

| Field | Type | Required | Description |
|---|---|---|---|
| `direction` | string | no | `center`, `left`, `right`, `up` or `down`. Present for a direction change. `center` means the stick returned to rest. The stick has no press: a direction is the only joystick fact besides `reset`. |
| `reset` | boolean | no | Always `true`. Present when input state was reset; drop everything you tracked. |
| `sequence` | integer | yes | Event number, increasing within the device session |
| `eventTimeMs` | integer | yes | When the device sampled the event, in milliseconds |
| `generation` | integer | yes | Input generation. When it jumps, earlier input state is void. |

Exactly one of `direction` and `reset` is present in each
message. Each message is one change of state; the same state is not repeated.
A direction is a fact, not a command to keep moving: decide yourself when a
held direction stops meaning "move".

```json plugin-link:joystickState
{ "op": "joystickState", "direction": "down", "sequence": 12, "eventTimeMs": 48021, "generation": 3 }
```

```json plugin-link:joystickState
{ "op": "joystickState", "reset": true, "sequence": 14, "eventTimeMs": 48100, "generation": 4 }
```

#### `keyState`

| | |
|---|---|
| Direction | host → plugin |
| Sent | While you hold a device session, for each press and each release of KEY1 to KEY3 |

| Field | Type | Required | Description |
|---|---|---|---|
| `key` | integer | yes | `1`, `2` or `3` |
| `pressed` | boolean | yes | `true` on press, `false` on release |
| `sequence` | integer | yes | Same meaning as in `joystickState` |
| `eventTimeMs` | integer | yes | Same meaning as in `joystickState` |
| `generation` | integer | yes | Same meaning as in `joystickState` |

Both edges are delivered. Pairing press and release is up to you.

```json plugin-link:keyState
{ "op": "keyState", "key": 2, "pressed": true, "sequence": 21, "eventTimeMs": 60311, "generation": 3 }
```

### 4.4 Microphone

The microphone is a subscription: several plugins and the app's own dictation
can listen at the same time. It is independent of the display session.

There are two sources. You pick one when you subscribe, and you hold one
subscription at a time.

| `source` | What is captured | Available when |
|---|---|---|
| `deviceMic` | the device's own microphone | the device is connected and can stream audio; on the simulated device, the user has picked an input device for it |
| `systemMic` | the Mac's current default input | the Mac has a default input device |

Both arrive in the same format, so switching from one to the other changes
nothing in your decoder. `systemMic` follows the macOS default input: when the
user changes it, the next capture reads from the new device.

On the simulated device, `deviceMic` is the input device the user picked from
the microphone menu in its window. Until they pick one, `deviceMic` is denied
with `deviceUnavailable`; it never falls back to the Mac's default input,
which is `systemMic`.

#### `micSubscribe`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready`, when `capabilities` contains `mic` |
| Reply | `micSubscribed` or `micSubscribeDenied` |

| Field | Type | Required | Description |
|---|---|---|---|
| `source` | string | yes | `deviceMic` or `systemMic` |

Subscribing is idempotent. Sending it again with the same `source` produces
another `micSubscribed` and changes nothing else, which makes it safe to retry.
Sending it with the other `source` switches your subscription: the host answers
with a `micSubscribed` for the new source, and the frames that follow come from
it.

```json plugin-link:micSubscribe
{ "op": "micSubscribe", "source": "deviceMic" }
```

#### `micUnsubscribe`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready` |
| Reply | None |

Unsubscribing is silent. Sending it when you are not subscribed does nothing.

No fields.

```json plugin-link:micUnsubscribe
{ "op": "micUnsubscribe" }
```

#### `micSubscribed`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Your subscription is active; audio frames follow |

| Field | Type | Required | Description |
|---|---|---|---|
| `sampleRate` | integer | yes | Samples per second (currently `16000`) |
| `channels` | integer | yes | Channel count (currently `1`) |
| `encoding` | string | yes | Sample encoding (currently `linear16`) |
| `source` | string | yes | The source you are subscribed to: `deviceMic` or `systemMic` |

There is no negotiation. Read the format from this message.

```json plugin-link:micSubscribed
{ "op": "micSubscribed", "sampleRate": 16000, "channels": 1, "encoding": "linear16", "source": "deviceMic" }
```

#### `micSubscribeDenied`

| | |
|---|---|
| Direction | host → plugin |
| Sent | The subscription was refused |
| Effect | None on the connection. What to do depends on the reason. |

| Field | Type | Required | Description |
|---|---|---|---|
| `reason` | string | yes | One of the reasons below |

| Reason | Meaning | What you can do |
|---|---|---|
| `permissionDenied` | The app has no permission to use the microphone. Both sources need it. | Ask the user to allow microphone access for the app in System Settings |
| `deviceUnavailable` | `deviceMic`: no device, or the device cannot stream audio | Retry later |
| `inputUnavailable` | `systemMic`: the Mac has no default input device | Retry later |

```json plugin-link:micSubscribeDenied
{ "op": "micSubscribeDenied", "reason": "deviceUnavailable" }
```

#### `micStopped`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Your subscription ended for a reason other than your own `micUnsubscribe` |

| Field | Type | Required | Description |
|---|---|---|---|
| `reason` | string | yes | One of the reasons below |

Subscribe again to find out whether audio is back.

| Reason | Meaning |
|---|---|
| `deviceUnavailable` | The device is gone (unplugged, maintenance): every `deviceMic` subscription ended. Or the `deviceMic` capture failed to start, or ended, while you were subscribed. |
| `inputUnavailable` | The `systemMic` capture failed to start, or ended, while you were subscribed. |
| `interrupted` | macOS changed its audio configuration: the default input device changed, or the device being captured was removed. This also happens while the device is still connected. Subscribe again to continue from the current device. |

```json plugin-link:micStopped
{ "op": "micStopped", "reason": "deviceUnavailable" }
```

### 4.5 App page and sidebar

These messages connect your process to the web page you ship with the plugin
(manifest `page`) and to the plugin's entry in the app sidebar. See
[page.md](page.md) for the page side of the bridge.

#### `pagePost`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready` |
| Effect | `data` is handed to your page's `window.slashvibe.onMessage` listeners |

The host does not look at `data`. If the page is not open, the message is
dropped; the page asks for fresh state when it loads.

| Field | Type | Required | Description |
|---|---|---|---|
| `data` | any JSON | yes | Your own message |

```json plugin-link:pagePost
{ "op": "pagePost", "data": { "type": "counts", "todo": 4, "done": 9 } }
```

#### `pageMessage`

| | |
|---|---|
| Direction | host → plugin |
| Sent | Your page called `window.slashvibe.post(msg)` |

| Field | Type | Required | Description |
|---|---|---|---|
| `data` | any JSON | yes | Whatever the page posted |

```json plugin-link:pageMessage
{ "op": "pageMessage", "data": { "type": "add", "title": "Book flights" } }
```

#### `badge`

| | |
|---|---|
| Direction | plugin → host |
| Valid | After `ready` |
| Effect | Sets the badge text next to your plugin in the app sidebar |

| Field | Type | Required | Description |
|---|---|---|---|
| `text` | string | no | Badge text. Omit it, send `null` or send an empty string to clear the badge. The host keeps the first 8 characters. |

```json plugin-link:badge
{ "op": "badge", "text": "3" }
```

```json plugin-link:badge
{ "op": "badge", "text": null }
```

#### `languageChanged`

| | |
|---|---|
| Direction | host → plugin |
| Sent | When the app's interface language changes; only to plugins whose manifest declares a `page` |

| Field | Type | Required | Description |
|---|---|---|---|
| `language` | string | yes | `en` or `zh-Hans` |

The initial language arrives in the `SLASHVIBE_PLUGIN_LANGUAGE` environment
variable.

```json plugin-link:languageChanged
{ "op": "languageChanged", "language": "zh-Hans" }
```

## 5. Binary frames

The first byte of a binary frame is the op. The rest is payload with no
header, length prefix or checksum.

| Op byte | Direction | Payload | Valid when | Otherwise |
|---|---|---|---|---|
| `0x01` | plugin → host | One complete baseline JPEG, SOI through EOI | You hold a display session | Protocol violation (with the 500 ms grace after the host ends a session) |
| `0x02` | host → plugin | linear16 PCM: 16 kHz, mono, 16-bit signed little-endian; 640 bytes per frame (20 ms) | Your microphone subscription is active | Never sent |
| `0x03` | plugin → host | linear16 PCM: 32 kHz, mono, 16-bit signed little-endian; any number of bytes per frame | You hold a session on the device | Dropped silently; never a violation |

Any other first byte, `0x00` included, and an empty binary frame are protocol
violations.

```text plugin-link-binary:01
01 FF D8 FF E0 00 10 4A 46 49 46 ... JPEG bytes ... FF D9
```

```text plugin-link-binary:02
02 00 00 0C 80 F3 BF ... 640 bytes of PCM ...
```

```text plugin-link-binary:03
03 12 34 AB CD ... PCM bytes ...
```

### 5.1 Pixel frames (`0x01`)

The host checks each frame before forwarding it to the device and rejects bad
ones with `displayFrameRejected`:

- 1 byte to `maxFrameBytes`.
- Starts with `FFD8` (SOI) and ends with `FFD9` (EOI), with nothing after EOI.
- Baseline (has SOF0), 8-bit, three components. No progressive JPEG (SOF2).
- Dimensions exactly `width × height` from `displayStarted`.

Frames are snapshots: send the newest one you have and let old ones go. The
host keeps at most one frame in flight and one waiting; anything older is
dropped without telling you. Keep the agreed `fps` yourself. Send at least one
frame every 2 seconds even if the picture is static.

### 5.2 Microphone audio (`0x02`)

Frames arrive at 50 per second while you are subscribed. They are live samples:
drop stale ones rather than buffering. A slow reader loses only its own old
frames and is never sent audio from before it subscribed.

### 5.3 Speaker audio (`0x03`)

Send 20 ms of audio (1280 bytes) every 20 ms. The host re-chunks, numbers and
paces your samples for the device, so send in real time: sending faster than
playback only makes the host drop the excess. When KEY4 switches to another
source, your display session ends (`switched`) and speaker playback stops; while
the device shows its local menu, the host drops your audio and resumes later.

The host plays your samples as sent, scaled only by one global volume that the
user sets in the app, the same for every plugin. To make your audio louder or
quieter than other plugins', scale the sample amplitudes yourself before
sending.

## 6. Session and subscription rules

### 6.1 Display session

```
                 displayStart
 none ─────────────────────────────▶ pending
   ▲                                 │
   │ displayStopped                  ├── displayStarted ──────────────▶ active
   │ (host ended it,                │
   │  or replied to displayStop)    └── displayStartDenied(reason) ───▶ none
                                                                        connection kept
 active ── displayStop ─────────────▶ host replies displayStopped(pluginRequested) ──▶ none
 active ── displayStart ────────────▶ re-authorization: displayStarted again, or denied and none
```

- While active you may send pixel frames, component trees and speaker audio,
  and you receive key and joystick events if the session is on the device.
- The host may end the session at any time with `displayStopped`. Reasons:
  the device disconnected or entered maintenance, the app moved you between the
  preview surface and the device, the user switched the preview to another
  plugin, a re-authorization was denied, or the app is quitting.
- The host ends your session without a message if your connection truly closes.
- A session belongs to the plugin, not to the connection. If a new connection
  replaces the old one, send `displayStart` again to resume.

**Preview surface and simulated device.** With no real device attached, the app
can grant a session in two ways:

- **Detail-page preview.** When the user is looking at your plugin's detail page
  on **Manage plugins**, `displayStarted` carries the same parameters, your
  frames are previewed inside the app only, no input events arrive and speaker
  audio is dropped. When the device becomes free, the app ends the preview
  session with `displayStopped` (`deviceUnavailable`), sends `displayAvailable`,
  and your next `displayStart` lands on the device.
- **Simulated device (Developer Mode).** When the simulated device window is
  open, it acts as a full device endpoint (holding the device slot with keys,
  joystick, `deviceMic`, and speaker audio).

**Channel switch.** Pressing KEY4 on the device cycles between the app's
built-in content and enabled plugins. Switching away from your plugin ends your
display session with `displayStopped` (`reason: "switched"`); switching back
sends `displayAvailable` so your plugin can request the display again (see §4.2).

### 6.2 Microphone subscription

```
 none ── micSubscribe(source) ──▶ micSubscribed(format, source) ─▶ subscribed
                               └──▶ micSubscribeDenied(reason) ──▶ none
 subscribed ── micSubscribe(other source) ─▶ micSubscribed(new source) ─▶ subscribed
 subscribed ── micUnsubscribe ──────────────────────────────────▶ none (silent)
 subscribed ── source lost or capture interrupted ─▶ micStopped(reason) ▶ none
```

- The subscription survives channel switches and has no link to the display
  session.
- A real disconnect removes it silently. Subscribe again after reconnecting.

## 7. End-to-end flows

`->` is plugin → host. `<-` is host → plugin. Lines starting with `#` are
commentary. Tokens and identifiers are examples.

### 7.1 Start, show a component tree, handle a key, stop

```text plugin-link-flow
-> { "op": "hello", "protocolVersion": 1, "token": "3f9c0e12ab34cd56ef7809a1b2c3d4e5" }
<- { "op": "helloAck", "protocolVersion": 1, "capabilities": ["display", "input", "mic", "speaker", "page", "view"] }
-> { "op": "ready" }
-> { "op": "displayStart", "fps": 30 }
<- { "op": "displayStarted", "width": 480, "height": 800, "logicalWidth": 800, "logicalHeight": 480, "format": "jpeg", "maxFrameBytes": 327680, "fps": 30 }
-> { "op": "displayView", "tree": { "type": "text", "text": "Hello", "style": "title" } }
# ... resend the tree once per second while visible ...
<- { "op": "keyState", "key": 1, "pressed": true, "sequence": 7, "eventTimeMs": 120034, "generation": 2 }
<- { "op": "keyState", "key": 1, "pressed": false, "sequence": 8, "eventTimeMs": 120090, "generation": 2 }
<- { "op": "ping" }
-> { "op": "pong" }
<- { "op": "shutdown" }
# run deactivate(), then exit 0
```

### 7.2 Display busy, then it becomes available

```text plugin-link-flow
-> { "op": "displayStart" }
<- { "op": "displayStartDenied", "reason": "busy" }
# another plugin holds the display; wait with backoff, do not retry in a tight loop
# later the user opens this plugin's detail page, which grants a preview surface
<- { "op": "displayAvailable" }
-> { "op": "displayStart" }
<- { "op": "displayStarted", "width": 480, "height": 800, "logicalWidth": 800, "logicalHeight": 480, "format": "jpeg", "maxFrameBytes": 327680, "fps": 30 }
```

### 7.3 Preview surface promoted to the device

```text plugin-link-flow
<- { "op": "displayStarted", "width": 480, "height": 800, "logicalWidth": 800, "logicalHeight": 480, "format": "jpeg", "maxFrameBytes": 327680, "fps": 30 }
# this session is a preview inside the app; frames are shown but no input arrives
<- { "op": "displayStopped", "reason": "deviceUnavailable" }
<- { "op": "displayAvailable" }
-> { "op": "displayStart", "fps": 30 }
<- { "op": "displayStarted", "width": 480, "height": 800, "logicalWidth": 800, "logicalHeight": 480, "format": "jpeg", "maxFrameBytes": 327680, "fps": 30 }
# now on the device
```

### 7.4 Microphone: lose the device, switch to the Mac, survive a configuration change

```text plugin-link-flow
-> { "op": "micSubscribe", "source": "deviceMic" }
<- { "op": "micSubscribed", "sampleRate": 16000, "channels": 1, "encoding": "linear16", "source": "deviceMic" }
# a binary frame (op byte 0x02) with 640 bytes of PCM arrives every 20 ms
<- { "op": "micStopped", "reason": "deviceUnavailable" }
-> { "op": "micSubscribe", "source": "deviceMic" }
<- { "op": "micSubscribeDenied", "reason": "deviceUnavailable" }
# retry later, or when the device is back
-> { "op": "micSubscribe", "source": "systemMic" }
<- { "op": "micSubscribed", "sampleRate": 16000, "channels": 1, "encoding": "linear16", "source": "systemMic" }
# the user plugs a headset: macOS changes its default input and the capture is interrupted
<- { "op": "micStopped", "reason": "interrupted" }
-> { "op": "micSubscribe", "source": "systemMic" }
<- { "op": "micSubscribed", "sampleRate": 16000, "channels": 1, "encoding": "linear16", "source": "systemMic" }
# the frames now carry the new default input
-> { "op": "micUnsubscribe" }
```

### 7.5 Reconnect after an unexpected disconnect

```text plugin-link-flow
# connection 1
-> { "op": "hello", "protocolVersion": 1, "token": "3f9c0e12ab34cd56ef7809a1b2c3d4e5" }
<- { "op": "helloAck", "protocolVersion": 1, "capabilities": ["display", "input", "mic", "speaker", "page", "view"] }
-> { "op": "ready" }
# the socket closes without a shutdown; stay alive and wait with backoff
# connection 2, same token
-> { "op": "hello", "protocolVersion": 1, "token": "3f9c0e12ab34cd56ef7809a1b2c3d4e5" }
<- { "op": "helloAck", "protocolVersion": 1, "capabilities": ["display", "input", "mic", "speaker", "page", "view"] }
-> { "op": "ready" }
# the old session and subscription are gone: request them again
-> { "op": "displayStart" }
```

### 7.6 Protocol violation: business message before ready

```text plugin-link-flow
-> { "op": "hello", "protocolVersion": 1, "token": "3f9c0e12ab34cd56ef7809a1b2c3d4e5" }
<- { "op": "helloAck", "protocolVersion": 1, "capabilities": ["display", "input", "mic", "speaker", "page", "view"] }
-> { "op": "displayStart" }
<- { "op": "error", "code": "invalidMessage", "message": "business message before ready" }
# the app closes the connection; reconnect and start again from hello
```

### 7.7 Bad token

```text plugin-link-flow
-> { "op": "hello", "protocolVersion": 1, "token": "stale-token-from-a-previous-launch" }
<- { "op": "error", "code": "unauthorized", "message": "token is not valid for this host run" }
# the app closes the connection; exit instead of retrying
```

## 8. Rules a client must follow

A short list for implementers and coding agents. [implementing.md](implementing.md)
expands each one.

1. `hello` is the first frame on every connection. Send nothing else before `helloAck`.
2. Send `ready` once per connection, after initialization, before any business message.
3. Answer every `ping` with `pong` from the event loop, within 5 seconds. Never block the loop.
4. Exit only on `shutdown`, `SIGTERM` or `SIGINT`. Reconnect on any other disconnect.
5. Send frames, component trees and `displayStop` only between `displayStarted` and `displayStopped`.
6. Request only the capabilities listed in `helloAck.capabilities`.
7. Binary frames start with exactly one op byte. Text frames carry exactly one JSON object.
8. Leave optional fields out instead of sending `null`.
9. Take the access point from the environment variables and configuration from the config file. Never put secrets in logs, arguments or URLs.
10. Keep state in the data directory. The install directory is replaced on upgrade.
