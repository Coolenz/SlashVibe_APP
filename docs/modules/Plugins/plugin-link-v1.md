---
kind: reference
---

# PluginLink v1

The local wire contract between the host App and third-party plugin processes. For the carrier and boundaries see [ADR 0007](../../adr/0007-third-party-integration-sdk.md); the implementation is in `Sources/SlashVibeDeviceProtocols/DevicePlugins/` (DTOs and codec) and `Sources/SlashVibeInfrastructure/DevicePlugins/` (server).

> The author-facing English reference is in [`sdk/docs/protocol.md`](../../../sdk/docs/protocol.md): per-op field tables and examples, and end-to-end flows; the examples are decoded in tests with this file's codec. This file remains the authority; when the two disagree, this file prevails.

A host-internal contract, with authority in this repo (this file). Change discipline follows the Protocols process: change this spec first, then the Swift implementation, and the test pins are updated in sync.

## Connection and handshake

- Carrier: a WebSocket server (NWListener) opened by the host on 127.0.0.1, with a system-assigned port; the plugin process is launched by the host, and the access point is injected via environment variables (see "Access point delivery").
- The first frame after connecting must be `hello`; if the token check passes, `helloAck` is returned; no other message is accepted before authentication, and the connection is closed if no valid hello completes within 5 s.
- A `protocolVersion` mismatch returns `unsupportedVersion` and closes; a token mismatch returns `unauthorized` and closes.
- Tokens are minted per host run, issued per plugin, and not persisted: issued when the host launches the plugin process and revoked when the plugin is removed; unmanaged access (user-started) is out of the current scope, and a distribution channel will be added when it opens up in future (ADR 0007 decision 5).
- A new connection from the same plugin supersedes the old one: the host keeps only one live connection per plugin, and closing the old connection produces no closed event.
- Disconnects are reported immediately by process exit events and TCP disconnects, with a reconnect of the same plugin handled as a supersede fallback; a hung process is detected by the application-layer heartbeat (see "Lifecycle messages"), and the protocol layer sets no WS ping control frames.
- The connection layer only records "which plugin has a connection right now" and holds no display occupancy or microphone subscription; these two kinds of state belong to the host's device services ([SDK architecture plan](third-party-sdk-architecture.md) "Module division").
- The host stops plugins via the wire first: when the connection is alive it sends `shutdown` first, and the plugin cleans up and exits on its own; on timeout it escalates to SIGTERM then SIGKILL, and the host does the same for all plugins on exit ([plugin-process-lifecycle](plugin-process-lifecycle.md) "stop semantics"). Reconnecting after a disconnect is a normal path within the protocol, and a plugin treats only `shutdown` as the exit signal. When the host exits, the display session's terminal state `hostStopping` is delivered before the process stops; microphone subscriptions have no exit notification and end with the process.
- After the handshake completes the plugin sends `ready` first; once ready, the plugin → host business messages are `displayStart` / `displayStop` / `displayView` / `micSubscribe` / `micUnsubscribe` / `pagePost` / `badge` and binary pixel frames and speaker PCM, and any other message disconnects with `invalidMessage`. Device input events go downstream from the host via the "Input event channel", and the audio stream via the "Audio channel".

## Channel model

The four data channels (pixel frame / input event / audio / speaker) share one lifecycle vocabulary (start / active / stopped), but their admission models and state machines are independent; this chapter lists only the common skeleton, and each channel chapter writes its own specializations. Do not merge the four admissions into one unified session type — exclusive transition, shared subscription and display-attached are three different contracts.

| Channel | Direction | Admission model | Payload semantics |
|---|---|---|---|
| Pixel frame (display) | plugin → device | Exclusive transition | Snapshot, latest-wins |
| Input event (input) | device → plugin | Attached to display | Change facts, ordered and lossless |
| Audio (mic) | device → plugin | Shared subscription | Real-time stream, stale is dropped |
| Speaker (speaker) | plugin → device | Attached to display | Sequential stream, new blocks dropped when the buffer is full |

### Three admission classes

- **Exclusive transition** (display): the occupancy surface is unique and `start` is a state transition — duplicate and out-of-order requests mean the client state machine is broken, and timing violations disconnect with `invalidMessage`; denied is a business rejection and the connection is kept.
- **Shared subscription** (mic): an idempotent access declaration, with multiple subscribers coexisting, no preemption and no busy rejection, and no timing disconnect.
- **Attached** (input / speaker): the same occupancy surface as display (a device fact), with no independent lifecycle and no request or unsubscribe. Input is a device → plugin downstream of facts; speaker is the plugin → device PCM upstream, which the host sends to the device's speaker.

### Four-stage lifecycle

Exclusive and subscription channels share `start → started/denied → active → stopped(reason)`; the termination notice is sent only when the recipient's connection exists, and a disconnect wraps up silently. Attached channels follow the display lifecycle.

### Termination reason catalog

`reason` is unified across channels, with each channel using a subset; adding values outside the catalog is a protocol increment:

| reason | Semantics | Channels used |
|---|---|---|
| `pluginRequested` | Authoritative terminal receipt for a plugin's voluntary stop | display |
| `deviceUnavailable` | A dependency failed: device disconnected, maintenance, host disabling the device runtime (sign-out), audio capability unavailable, or the host reclaiming the device slot when the Mac display sleeps | display / mic |
| `switched` | The host switched the display source away: the user pressed KEY4 to switch to another source, and the device is still available | display |
| `hostStopping` | The host is exiting, delivered before the plugin process stops | display |
| `inputUnavailable` | A dependency failed: the Mac has no default input device, or capture on the default input failed to start or ended midway | mic |
| `permissionDenied` | The host has no microphone authorization: the user turned off SlashVibe's microphone access in System Settings | mic |
| `interrupted` | Capture was interrupted by a macOS audio configuration change (default input device changed, capture device removed); re-subscribing recovers | mic |

### Common principles

- **Field naming boundary**: `code` is used only for protocol-level errors (the `error` op); business-level reasons (denied / stopped / rejected) always use `reason`.
- **A repeated start is answered again by current facts**: no new session is produced. Display re-authorizes by current device facts (refreshing parameters, or denied and terminating the original session); mic resends one ack (idempotent).
- **A supersede keeps the session**: when a new connection of the same plugin supersedes the old one, closing the old connection does not end the session or subscription; the new connection continues with a repeated start / subscribe. A real disconnect (no new connection takes over) ends the exclusive session and removes subscriptions.
- **Carrier facets**: control and state go over JSON text; payload bytes go over WS binary frames (for the binary op catalog see "Message catalog").

## Message catalog

Each control message is one JSON per WS text frame, discriminated by the top-level `op`, with payload fields flat alongside `op`; pixel bytes go over WS binary frames (the first byte is the binary op, see below):

| Direction | op | Fields |
|---|---|---|
| plugin → host | `hello` | `protocolVersion`: Int (currently 1), `token`: String |
| host → plugin | `helloAck` | `protocolVersion`: Int, `capabilities`: [String] (closed set of host capabilities, currently `display` / `input` / `mic` / `speaker` / `page` / `view`) |
| host → plugin | `error` | `code`: String, `message`: String |
| plugin → host | `ready` | — (initialization complete, see "Lifecycle messages") |
| host → plugin | `shutdown` | — (stop and exit on its own) |
| host → plugin | `ping` | — |
| plugin → host | `pong` | — |
| plugin → host | `displayStart` | `fps`: Int (optional, closed set 15/30/45/60) |
| host → plugin | `displayStartDenied` | `reason`: String (`busy` / `deviceUnavailable`) |
| host → plugin | `displayStarted` | `width` / `height`: Int (frame size), `logicalWidth` / `logicalHeight`: Int, `format`: String (currently `jpeg`), `maxFrameBytes`: Int, `fps`: Int (actual level) |
| plugin → host | `displayStop` | — |
| host → plugin | `displayStopped` | `reason`: String (`pluginRequested` / `deviceUnavailable` / `switched` / `hostStopping`) |
| host → plugin | `displayAvailable` | — (the display surface goes from unavailable to available, see "Pixel frame channel › Activation and lifecycle") |
| host → plugin | `displayFrameRejected` | `reason`: String (`tooLarge` / `malformed` / `progressive` / `sizeMismatch` / `invalidView`) |
| host → plugin | `joystickState` | `direction`: String? (`center` / `left` / `right` / `up` / `down`), `reset`: Bool?, `sequence`: Int, `eventTimeMs`: Int, `generation`: Int (see "Input event channel") |
| host → plugin | `keyState` | `key`: Int (1–3), `pressed`: Bool (true = pressed / false = released), `sequence`: Int, `eventTimeMs`: Int, `generation`: Int (see "Input event channel") |
| plugin → host | `micSubscribe` | `source`: String (`deviceMic` / `systemMic`, see "Audio channel") |
| plugin → host | `micUnsubscribe` | — |
| host → plugin | `micSubscribed` | `sampleRate`: Int (currently 16000), `channels`: Int (currently 1), `encoding`: String (currently `linear16`), `source`: String (echoes the subscribed source) (see "Audio channel") |
| host → plugin | `micSubscribeDenied` | `reason`: String (`deviceUnavailable` / `inputUnavailable` / `permissionDenied`) |
| host → plugin | `micStopped` | `reason`: String (`deviceUnavailable` / `inputUnavailable` / `interrupted`) |
| plugin → host | `pagePost` | `data`: any JSON (sent to the plugin's own in-App page, see "In-App page") |
| host → plugin | `pageMessage` | `data`: any JSON (a message sent by the plugin page) |
| plugin → host | `badge` | `text`: String? (sidebar badge; null or empty string clears it, and the host truncates to 8 characters) |
| plugin → host | `displayView` | `tree`: component tree (see "Component-tree device UI") |
| host → plugin | `languageChanged` | `language`: String (`en` / `zh-Hans`); sent only to plugins whose manifest declares `page` |

- error code closed set: `unauthorized` / `unsupportedVersion` / `invalidMessage`; the host closes the connection right after sending error.
- Unknown op, missing fields and type mismatches are uniformly `invalidMessage`; a text frame with non-JSON bytes throws at the decode entry and likewise disconnects with `invalidMessage`. A decode error is a protocol-level error, and no recovery is attempted.
- The first byte of a WS binary frame is the binary op: `0x01` = pixel frame (plugin → host, the payload is a whole JPEG, valid only within an active session, see "Pixel frame channel"), `0x02` = audio frame (host → plugin, the payload is linear16 PCM, see "Audio channel"), `0x03` = speaker PCM (plugin → host, the payload is arbitrary-length chunks of linear16 PCM (32 kHz, mono), valid only within an active display session, see "Speaker channel"); other op values disconnect with `invalidMessage`.
- A close control frame actively closed by the client (including the plugin process exit path) only wraps up the session, and is not a protocol violation and sends no error.
- Unknown fields are ignored — adding fields is a compatible increment, and adding an op is a protocol increment (this spec must be changed first).

## Lifecycle messages

Half of process management is in the plugin: the host launches and ends the process, and the plugin reports readiness, responds to stop, and answers heartbeats (for process-side rules see [plugin-process-lifecycle](plugin-process-lifecycle.md)). All four messages are control messages with no business payload; the SDK handles these four messages, and plugin authors implement the two functions `activate` and `deactivate`.

- **Ready `ready`** (plugin → host): exactly once per connection, after `helloAck` and before any business message; the SDK sends it after `activate()` returns. Sending a business message before ready disconnects with `invalidMessage`; a repeated `ready` on the same connection is ignored. A new connection after reconnecting re-handshakes and re-sends `ready`. If the plugin does not send `ready` within the host's readiness timeout (15 s in production, `readyTimeoutSeconds`), the host stops the process and lands it in `launchFailed`.
- **Stop `shutdown`** (host → plugin): sent when the host stops the plugin; the SDK calls `deactivate()` on receipt and exits the process after it returns. The host treats process exit as completion of the stop and escalates signals on timeout; after sending, the host discards the plugin's later messages on this connection and stops counting its heartbeat — plugin cleanup exceeding one heartbeat period is not a hang.
- **Heartbeat `ping` / `pong`** (host → plugin / plugin → host): once the connection is ready the host sends a `ping` every 5 s, and the plugin must reply `pong` within 5 s; on timeout the host ends the process and restarts it with crash backoff; both durations are configured by the host. At most one `ping` awaits an answer at a time, and `pong` is used only to answer it; a `pong` received while none is awaited is ignored and does not disconnect. A business message cannot substitute for `pong`; a plugin must not block the event loop continuously beyond the heartbeat timeout. After a timeout the host no longer handles any message on this connection, and the connection closes when the process ends.

> [!NOTE]
> **Why an application-layer heartbeat and not the WS protocol-layer ping control frame**: who answers control frames depends on the WebSocket library — some reply automatically inside the library, and reply even when the plugin's event loop is stuck. An application-layer `pong` must be handled by the plugin's event loop, and only failing to come back lets us judge it hung.

## In-App page

Capability bit `page`. A plugin whose manifest declares `page` (see [plugin-package-v1](plugin-package-v1.md)) has a page under the "Plugins" group of the App sidebar: the host loads `page.entry` in the plugin directory with an embedded web container, grants read-only permission to the plugin directory, and hands external links to the system browser.

- Web → plugin: the web page calls `window.slashvibe.post(data)`, and the host relays it to the plugin as `pageMessage`; it is dropped when the plugin is not connected (once the plugin is ready the web page receives `{type:'host.pluginReady'}` and requests data again itself).
- Plugin → web: the plugin sends `pagePost`, and the host relays it to the web page's `window.slashvibe.onMessage` callback. The host does not interpret `data`.
- The host injects color variables (`--tx` etc.), fonts and `--sv-inset-*` insets into the web page, and a page written to these variables matches the App.
- The badge `badge` enters the plugin snapshot and is shown in the sidebar; it is usable without a page.
- When the plugin is not running the page shows a launch entry (a disabled plugin goes through enable, one that failed to launch goes through restart) and does not load the web page.
- The official SDK (repo `sdk/`: Node `sdk/node`, Swift `sdk/swift`) wraps this section and "Component-tree device UI" into interfaces such as `sv.page` / `sv.device` (`SlashVibe.Page` / `SlashVibe.Device` in Swift); for the interfaces see `sdk/docs/node.md` and `sdk/docs/swift.md`.
- The author-facing English reference for the page interface, the full style-variable table (24 variables × light and dark, compared cell by cell against injected values by `PluginPageThemeTests`) and insets is in `sdk/docs/page.md`.

## Component-tree device UI

Capability bit `view`. A plugin can send `displayView` instead of drawing pixels itself: the host draws it in a unified style on an 800×480 logical canvas, pre-rotates it to the frame size of `displayStarted`, encodes a baseline JPEG, and goes through exactly the same admission, validation and forwarding as binary `0x01` (only the display session holder can send, sending outside a session disconnects with `invalidMessage`, in-flight frame grace is the same as "Pixel frame channel › Activation and lifecycle"; a badly drawn frame returns `displayFrameRejected`). It can be mixed with self-drawn frames in the same session, latest-wins. The host renders at most once per 100 ms, and component trees arriving in the interval draw only the latest one.

Component catalog (a node is a JSON object with `type`). If the component tree content is non-compliant — unknown `type`, image path out of bounds, exceeding the limits below — the whole tree is rejected with `displayFrameRejected`{reason: `invalidView`}, and the connection and display session are kept (same as a bad pixel frame, a payload-level error does not disconnect). A message-structure error such as `tree` not being a JSON object still disconnects with `invalidMessage`.

Limits: at most 200 nodes in the whole tree; `list.items` and `hints.items` at most 50 each; any string field at most 500 characters; `spacing` outside 0…200 is clamped to the boundary. Numeric fields beyond the integer range do not error: when `list.selected` is not an integer it is treated as unselected, and when `stat.value` is not an integer it is displayed as is as a decimal.

| type | Fields |
|---|---|
| `stack` | `axis` (`vertical` / `horizontal`, default vertical), `spacing` (default 12), `children` |
| `text` | `text`, `style` (`title` / `body` / `caption`), `tone` (`normal` / `accent` / `warning` / `error`) |
| `list` | `items: [{title, caption?, tone?}]`, `selected` (index, optional) |
| `stat` | `value` (string or number), `label` |
| `progress` | `value` (0…1), `style` (`ring` is circular) |
| `timer` | `until` / `since` (ISO 8601), `style` (`large`); the host draws once only when it receives a component tree, so a plugin that needs seconds ticking must resend every second |
| `icon` | `name` (built-in icon name) |
| `image` | `path` (relative path inside the plugin directory) |
| `hints` | `items: [{key, label}]` (key hint bar) |

Up/down selection in lists is handled on the plugin side (the official Node client library moves `selected` and resends on joystick up/down), and the host does not keep the component tree's interaction state.

## Access point delivery

When the host launches the plugin process it merges the following injection on top of the parent environment (ADR 0007 decision 5: the access point is delivered by the host, no discovery; the token does not go in the URL or command-line arguments):

| Environment variable | Value |
|---|---|
| `SLASHVIBE_PLUGIN_WS_URL` | `ws://127.0.0.1:<port>/` |
| `SLASHVIBE_PLUGIN_TOKEN` | The token issued to this plugin in this host run |
| `SLASHVIBE_PLUGIN_CONFIG` | Absolute path of the config file (see next section) |
| `SLASHVIBE_PLUGIN_LANGUAGE` | App UI language (`en` / `zh-Hans`); later changes are delivered via `languageChanged` |
| `SLASHVIBE_PLUGIN_DATA` | Plugin private data directory `~/.slashvibe/plugin-data/<plugin-id>/` (0700, created by the host; contents are the plugin's own business) |

## Config injection and effect

The config surface follows ADR 0007 decisions 3/4: the schema is declared statically with the manifest (the `config` array: `key` / `title` / `type` / `defaultValue`, with the closed set of types `string` / `secret` / `number` / `boolean` / `choice`), the source of truth belongs to the host, and it is injected as a config file.

- The file content is a JSON object: key = the key declared in manifest config, value = the effective value (user value and default merged); a plugin that declares no config also gets a file containing only an empty object — the path is always injected, so the plugin-side contract is uniform.
- The file is materialized by the host before launch; after that every field change atomically rewrites the file once without restarting the process. Directory 0700, file 0600. Secrets share the file and injection path with ordinary config; config values do not go into logs, environment variables or the command line — the environment variable delivers only the path.
- When the managed file cannot be read the host keeps the original file and does not overwrite it with defaults — the same file holds secrets, and overwriting means silently losing data. The form is then presented with defaults and a read-failure notice, and rewritten at the next write.
- The effect timing is decided by the plugin: read once at process start, or watch the config file and follow changes — every rewrite is an atomic replacement, so a watcher only sees a complete new file. The "Plugin Management" page has no save button and does not hint at restarting to take effect; the page offers only a "Restart plugin" entry, and a manual restart does not count toward crash backoff.
- Lifecycle: enabled plugins stay resident. New installs are enabled by default, the host launches all enabled plugins at startup, users enable or disable them on the main UI's "Plugin Management" page, and crash backoff restart applies to enabled plugins. For the full process rules see [plugin-process-lifecycle](plugin-process-lifecycle.md).
- Manifest upgrade convergence: new fields are filled in by materializing defaults; removed fields are dropped at the next write; a default change does not apply retroactively to values already written (stored values are all treated as user values).

## Pixel frame channel

External sources deliver only pixel frames and render content themselves (ADR 0008 decision 3): the plugin compresses the image into a whole JPEG and hands it to the host, and the host only validates, throttles and forwards, without rendering or transcoding.

### Delivery principles

Four delivery principles, consistent with the upstream device channel and mainstream display streams:

- **Stateless full-frame JPEG**: each frame is an independently, fully decodable whole JPEG — baseline (SOF0, 8-bit, three components, YUV 444/422/420), with progressive, multi-image stitching and trailing data forbidden. Any frame drop or reconnect does not break decode state, and neither host nor device needs to maintain inter-frame state.
- **latest-wins**: a frame is a one-off snapshot of the current image, not data that must be delivered. Any segment of the pipeline keeps at most 1 frame in flight + 1 latest candidate, and stale ones are dropped; the plugin's response to a drop is to send a newer frame, and there is no retransmission in the protocol.
- **Frame rate tiers + host dropping**: the frame rate is fixed to a tier at activation (closed set 15/30/45/60, echoed unchanged by the host), and the plugin self-throttles; the host drops stale frames at the forwarding admission point, with no per-frame feedback on the normal path (the device side likewise sends no per-frame receipt; rejection notices for bad frames are an error path and not bound by this, see "Host admission validation").
- **Pixel bytes go over WS binary frames**: control and notifications stay JSON text; for the binary payload format see "Message catalog".

> [!NOTE]
> **Why not differential or video encoding**: inter-frame differencing (VNC-style dirty rects) requires the receiver to maintain "known image" state and do a full refresh on divergence, and firmware would need a new compositor; video encoding (H.264 etc.) depends on hardware decoding, and the P4 has only a JPEG codec. At the current scale (logical 800×480, ≤60 fps) whole-frame JPEG already covers it: prototype measurement shows a whole USB frame write in 16–36 ms, sustaining 34–39 frames/s.

### Activation and lifecycle

State machine: inactive → active (started) → terminal (stopped).

- Only when the connection is ready and `helloAck.capabilities` contains `display` can the plugin send `displayStart`; a missing `fps` takes the host default tier 30 (anchor: whole-frame write 16–36 ms measured, sustaining 34–39 frames/s, with 30 leaving headroom for host forwarding).
- The host replies `displayStarted` or `displayStartDenied`: `busy` = the corresponding display slot already has another holder (the device slot or the inspection surface, see below), or the display source selected by the user is not this plugin (see "Display source switching"); `deviceUnavailable` = the device is unavailable and the host has not provided an inspection surface to this plugin (see below); while the Mac display sleeps the device screen is off, and requests in this period also get it, and retrying after the Mac wakes is enough. denied is a business rejection: the connection is kept and the plugin may retry itself.
- **Inspection surface (logical display surface)**: the host can authorize `displayStart` for an inspected object without occupying the device slot. The host provides it in only one case: the user is viewing that plugin's details on the "Plugin Management" page (provided on demand, open to all users). When the device slot is idle, a request lands on the device as before; when the device slot is held by another plugin, the inspected object's request falls to the inspection surface — a non-destructive preview, with the real-device image unaffected (ADR 0008 decision 10). The `displayStarted` parameters are the same as for a real device (480×800 physical / 800×480 logical, default 30 fps); frames are validated as usual but sent to no device, entering only the read-only in-host preview; no input events are produced (see "Input event channel"), and speaker PCM is silently dropped (see "Speaker channel"). The inspection slot is unique, first come, first served; the device slot and the inspection surface can coexist with sessions held by two different plugins, and one plugin holds at most one session. The inspection session is sticky: the plugin does not retry requests while the session is active. When the device slot is vacated and the device endpoint is ready, the host lets the inspection holder move up — the triggers are the holder's connection closing, the device ready edge, and throttled probes driven by the inspection holder's frame flow (a first authorization hitting a transient device-surface failure produces no ready edge, and frame flow is the only continuing live signal): the session ends with `displayStopped`{reason: `deviceUnavailable`}, then `displayAvailable` is sent right away, and the plugin's re-request lands on the device. When the device endpoint is not ready the host does not probe. The inspection surface is the host's internal display surface and is not withdrawn when the device is lost.
- `displayAvailable` (host → plugin): the rising edge of the display surface going from unavailable to available — a real device connecting, the host starting to provide a logical display surface for that plugin, the user selecting that plugin as the display source, or the selected source being restored when the Mac wakes and the device returns to ready. Sent once only on the rising edge, not resent; it does not guarantee that a subsequent request succeeds (it may still be `busy` / `deviceUnavailable`). A plugin without a display session should resend `displayStart` immediately; a plugin with a session or no display intent ignores it. An old plugin that does not recognize this op treats it as an unknown op and naturally ignores it.
- `displayStarted` parameters: `width` / `height` = the JPEG frame size the plugin must deliver (physical orientation, currently 480×800); `logicalWidth` / `logicalHeight` = the logical canvas (content-semantic orientation, currently 800×480); `maxFrameBytes` = the per-frame cap (currently 327680, i.e. the JPEG length cap of the device Vendor stream header); `fps` = the session tier the host echoes with the authorization (currently = the requested tier or the default 30). The physical frame is the logical canvas rotated 90° clockwise: the logical point (x, y) lands at (480 − y, x) in the physical frame, and the rotation is done by the plugin before encoding.
- The plugin sends `displayStop` to yield actively, and the host replies `displayStopped`{reason: `pluginRequested`} as the authoritative terminal state.
- Host-side terminal states: `deviceUnavailable` = the device disconnected, maintenance, or the host disabled the device runtime (sign-out); `hostStopping` = the host exiting.
- Display channel (ADR 0008 decision 2): the device has only two display channels, built-in and plugin. When a display session opens the host switches the device to the plugin channel, and switches back to the built-in channel when it ends; the plugin has no corresponding notification, and the session does not follow channel changes. The device has only one plugin display slot, and what it shows is the session of the display service's holder. Maintenance is a system-level event, higher than the occupancy surface, and ends the session with `displayStopped`{reason: `deviceUnavailable`}. The display service publishes only one "source shown on the device screen": when the endpoint's display surface reports a channel it takes the device-confirmed value, and when it does not (the simulated device, whose screen is drawn by the host itself) it takes the host's decided value. If a scenario needing the plugin to perceive a pause or interruption appears in future, an op will be added as a protocol increment and not reserved in the v1 catalog.
- A holder re-sending `displayStart` is a re-authorization: `displayStarted` is resent by current device facts (refreshing parameters and tier) or `startDenied` (the original session terminates together with the rejection). A supersede connection swap produces no closed event and an active session persists across connections, with the new connection continuing precisely by re-authorization — this is why it is allowed and not a timing violation.
- Timing violations (sending frames while inactive, `displayStop` while inactive, etc.) disconnect with `invalidMessage`; the exception is the **in-flight frame grace**: within 500 ms after the host itself ends a session, the former holder's frames and component trees are silently dropped and not treated as violations — `displayStopped` and the plugin's next timed frame may interleave on the wire, and this is not the plugin's fault. A connection that never held a session sending frames, or sending frames outside the grace period, still disconnects with `invalidMessage`.

### Display source switching (host rules)

The device screen has only one source: the built-in source (firmware dashboard) or a plugin. The host cycles among them with KEY4 on the device: built-in source → plugin 1 → plugin 2 → … → built-in source. The candidates are plugins whose enablement state is enabled, sorted by display name on the plugin management page; KEY4 is consumed by the host and is neither forwarded to plugins nor entered into the host's key mapping. Until the user has pressed KEY4, first come, first served applies, and the gate below does not take effect.

- **Selected-source gate**: after the user has pressed KEY4, only the selected source can occupy the device slot. A requester that is not the selected source gets `busy` (likewise when the built-in source is selected), and it can still fall to the inspection surface. When the selected plugin requests display and the device slot is held by another plugin or the name screen, a handoff occurs: if the original occupant is a live session it receives the `switched` terminal state, and the device session is kept — the device does not switch display mode, and the new holder sets up its session directly. When the selected plugin leaves the candidates (disabled or uninstalled), the host returns the selection to the built-in source.
- **Name screen**: if the selected plugin has not started displaying within 300 ms, the host shows on the device screen a full-screen image carrying the plugin name (drawn by the host, not via the plugin channel); when the plugin later starts displaying it directly replaces this image. Within 300 ms after the name screen is shown, frames the selected plugin sends keep only the latest one, and are sent to the device and preview at the deadline. During the name screen device key presses are dropped, speaker PCM is dropped, and no display notification is produced.
- **The selected plugin holds the inspection surface**: the inspection session is sticky, and a plugin does not respond to `displayAvailable` while a session is active. The host first ends its inspection session with `deviceUnavailable`, then sends `displayAvailable`, and its re-request lands on the device slot (handled as a handoff when the device slot is held). While it is displaying on the inspection surface the host does not show its name screen: the name screen is only for selected plugins with no session.
- **Selected source leaves**: when the selected live plugin voluntarily `displayStop`s or disconnects and is still in the candidates, the host replaces it in place with its name screen, and the device session is kept.
- **Entering and leaving cutover**: switching the device to the plugin channel (entering streaming) and back to the built-in source (leaving streaming) are both driven only by the host via `display.mode.set`, and the device does not switch lanes unilaterally; if the real device reports a return to the built-in source while the host has a display on the device slot, the session ends as a dependency failure (`deviceUnavailable`). On entering streaming the device resets the input generation: the host's display session is established only after `displayStarted` is delivered, input events arriving before that are queued by the host and replayed in order after it is established (starting with `reset`, event numbers contiguous); a plugin-to-plugin handoff does not rebuild the device session, and input within the handoff window is dropped — those changes belong to the old session that has yielded. On leaving streaming the host immediately stops routing input, speaker and frames, and accepts no new session until the device confirms return to the built-in source; during this time the plugin's display requests get `deviceUnavailable`, and after settling `displayAvailable` is resent according to the selection at that time.
- **Mac screen off**: when the Mac display sleeps the host ends the device slot's session (a live session receives `deviceUnavailable`) and the plugin image goes dark with it; during sleep the real-device slot opens no session and requests get `deviceUnavailable`. When the Mac wakes or the device returns to ready, the host sends `displayAvailable` to the selected source, and the plugin recovers by re-requesting.

### Admission and throttling

- From host to device there is at most 1 frame in flight + 1 latest candidate, and a new frame displaces the old one in the candidate slot. When a plugin exceeds its tier or the device backs up, the host absorbs it by dropping, and the plugin is unaware.
- The two kinds of drops are reported differently: a stale drop (a good frame arriving slowly) is silent — the throttling path; a structural rejection (a bad frame) returns `displayFrameRejected` frame by frame — the error path, see "Host admission validation".
- Drops (stale and rejected) are counted into the host diagnostic log (unified logging); frame content does not go into the log.
- A static image need not be resent: the device keeps the last fully received frame, and a new frame is sent when the image content changes.

### Host admission validation

The device does not validate frame content: a JPEG that cannot be decoded is dropped and counted, and the screen stays on the previous frame. The host blocks bad frames before forwarding, so the device's count reflects only transport problems:

- Payload of 1..`maxFrameBytes` bytes; starting with `FFD8` (SOI) and ending with `FFD9` (EOI), with no trailing bytes after EOI;
- Contains SOF0, no SOF2 (non-progressive), 8-bit, three components;
- The SOF frame size matches `displayStarted`'s `width` / `height`.

A validation failure returns `displayFrameRejected`{reason} (`tooLarge` over limit / `malformed` SOI·EOI·SOF0·trailing bytes / `progressive` / `sizeMismatch`; component trees additionally have `invalidView`, see "Component-tree device UI"), corresponding in order to the most recently delivered frame; the connection and active session are kept, and the next qualified frame is forwarded normally — frames are stateless, and a dropped bad frame leaves no trace. The error is reported to the party that can fix it: a frame-content error comes from the plugin encoder, so the plugin is told; only protocol structure errors (unknown op, non-JSON, timing violations) disconnect, because the session itself is no longer trustworthy.

### Device channel and boundaries

- Host → device goes over USB streaming display, with the Mac side implemented in `USBDisplayModeControl` and `USBDisplayStreamFrame`. When a display session opens the host switches the device to `streaming` via `display.mode.set` on address 2, and switches back to `agent_monitor` when it ends; a `busy` or not-ready rejection is retried with backoff and a new request number, and an unanswered, `timeout` or `outcome_unknown` reply is resolved by reading the mode back first — already the target counts as switched. Each frame is a 16-byte header plus a whole JPEG, written from Vendor Bulk OUT, with no per-frame receipt from the device. The plugin is unaware of the device wire.
- A mid-write failure leaves a half frame on the device that re-entering the same display mode cannot clear: the host first switches back to `agent_monitor` and re-enters, continuing from a new frame. The per-frame cap of 327680 bytes is the JPEG length cap of the Vendor header.
- Occupancy arbitration lives in the display service's two display slots (the device slot and the inspection surface each hold one holder, and a new request is rejected when the same slot already has another holder; for the module see [SDK architecture plan](third-party-sdk-architecture.md) "Module division"), and `displayStart` / `displayStopped` are its external expression; the display channel switches with the opening and ending of the device slot session, and switching between plugins happens only within this holder arbitration. When the user presses KEY4 to switch source, only the device slot's holder changes and the device session is not rebuilt (see "Display source switching"). Input events are routed with the device slot session (see "Input event channel"); microphone subscriptions and display sessions are not coupled to each other (see "Audio channel").
- Device endpoint: the device's screen and input belong to one endpoint at any moment — the real device, or the "simulated device" opened by the developer (developer mode only). When both are ready the real device takes over. When the endpoint changes the host first ends the device slot session with `displayStopped`{reason: `deviceUnavailable`}, and after the new endpoint is ready the selected source returns to unselected and first come, first served resumes. When the simulated device takes over, the rules for display sessions and source switching are the same as for the real device; its keys and joystick are dispatched by the same rule — during dashboard pages they go into the host's inbound events, and during streaming they go as input events to the plugin on the slot — `deviceMic` takes the microphone selected on the simulated device, and `systemMic` is unaffected (ADR 0008 decision 11).

## Input event channel

Display and input share the same occupancy surface (ADR 0008 decision 1): while a plugin holds the display session of the device slot it also receives device input events. The logical display surface has no device and produces no input events (see "Pixel frame channel › Activation and lifecycle"). The v1 scope is joystick direction and KEY1–3 key presses (press / release); KEY4 is the host's display source switching key (see "Display source switching") and is not forwarded to plugins. The device reports the full key and joystick state in its address 1 input state; while the device shows a plugin image the host turns key edges and joystick direction changes into input events for the holder, and the plugin is unaware of the device wire. Input events come from the current device endpoint (real device or simulated device), with the same dispatch rules for both endpoints. During this time the device's keys and joystick do not enter the host's own key mapping.

### Delivery principles

Five delivery principles, in contrast to the "Pixel frame channel" — frames are snapshots, input is change facts:

- **Change facts, not raw samples**: each input event (`joystickState` / `keyState`) is one input change judged by the device — a direction change (including return to center), a key press / release, or an input generation reset; a state that persists is not resent (the device already deduplicates by state). The host does no orientation mapping — a direction is the device's logical direction.
- **Ordered and lossless — the opposite of latest-wins**: a lost frame is fixed by sending a new frame, but a lost input fact distorts the state machine (a press without a return to center). The host → plugin segment is ordered, not merged, not throttled, with no "in flight + candidate" admission; discrete input rates are naturally bounded, and there is no fps negotiation.
- **One-way push, no event-level receipt**: the plugin does not acknowledge events. Contrast `displayFrameRejected` — a bad frame comes from the plugin encoder and is worth reporting frame by frame; the event payload is constructed by the host from the device's input state, and there is no bad event the plugin could fix. The error surface is session-level only: disconnect and `displayStopped`.
- **Routing follows the display surface**: the display session holder of the device slot is the recipient, and switching hands over wholesale; there is no `inputStart` / `inputStop`, and plugins neither request nor unsubscribe. The host does not turn device input into the system's keyboard/mouse input (ADR 0007 decision 6).
- **Prior state is voided with an explicit fence**: `generation` is the host's input generation. On entering a plugin image the host first sends `reset`; when the device reports the input source invalid (such as recovering after USB suspend) it sends `reset` again and increments the generation. The plugin voids the input state it holds on a `reset` and a `generation` jump. Input produced within the entering-streaming window is replayed in order after `reset`, so the order the plugin sees matches the order the device produced it (see "Display source switching › Entering and leaving cutover"). The stop criterion for a continuous action is in the plugin — it must not run indefinitely based only on the last direction.

> [!NOTE]
> **Why "change facts" and not periodic sampling**: the device reports the full key and joystick state only when the state changes (including return to center), and does not report again while held; the host computes the difference between two adjacent states into key edges and direction changes, and gives them to the plugin together with a monotonic event number and input generation. An interaction of "effective while held" is implemented by the plugin from the most recent direction fact, together with the `reset` fence and a stop-on-disconnect judgment.

### Events and lifecycle

- One `joystickState` carries exactly one fact: `direction` (a direction change, `center` = return to center) or `reset` (input generation reset, with the direction field omitted). The V6 joystick has only direction and return to center, with no distinguishable press source, so the protocol has no press event.
- One `keyState` carries the state edge of one of KEY1–3: `key` (1–3) and `pressed` (true = pressed, false = released); both press and release are reported, and pairing is judged in the plugin. `sequence` / `eventTimeMs` / `generation` have the same semantics as in `joystickState`.
- `sequence` = a monotonically increasing event number within one device connection generation, `eventTimeMs` = the device sampling time, `generation` = the input generation, for the plugin's ordering and voiding decisions.
- Input has no independent state machine: events are produced only while the device's display mode is the plugin image, and are delivered only during an active display session (from `displayStarted` until `displayStopped` or connection close).
- The carrier is JSON text; the input rate is low, and no binary op is set.

## Audio channel

The microphone is a subscription service and not an occupancy surface (ADR 0008 decisions 1/4): multiple subscribers coexist, with no preemption and no busy rejection; subscriptions and display sessions are not coupled, and end only with the subscriber's own exit and dependency failure. Official dictation and plugin listening run in parallel.

### Delivery principles

The microphone has two sources, and a plugin picks one of them with `source` when subscribing. Each source has only one capture within the host, captured via CoreAudio and resampled to 16 kHz mono linear16; both have the same format, so decoding is unchanged when a plugin switches sources.

| `source` | What is captured | Availability condition |
|---|---|---|
| `deviceMic` | The device's UAC2 microphone; while the simulated device takes over, the input device the user selected in the simulated device window, which is a different source from the Mac default input (ADR 0008 decision 11) | The device is in the loop and audio capability is available; when the simulated device takes over, an input device has been selected and is still present |
| `systemMic` | The Mac's current default input device | The Mac has a default input device |

`systemMic` follows macOS's default input: after the user changes the default input device, new capture takes audio from the new device.

`deviceMic` on the simulated device follows no default device: when the user has not selected an input device in the simulated device window it returns `deviceUnavailable` and does not fall back to the Mac default input.

- **One plugin subscribes to one source at a time**: a repeated subscription to the same source only resends the ack; a repeated subscription carrying another source is a switch, and the host rewrites that plugin's subscription and resends `micSubscribed`.
- **The same stream is copied for distribution**: each source sends one copy to each of its subscribers; subscribers do not affect each other, and adding/removing a subscriber does not change the other subscribers' streams.
- **Real-time stream, stale is dropped**: an audio frame is a sample of the present, not data that must be delivered — it has the same latest-wins semantics as pixel frames; no retransmission, no frame-level receipt. The plugin's response to an interruption is to keep consuming subsequent frames.
- **No parameter negotiation**: `micSubscribed` echoes the fixed format (16 kHz / 1 ch / linear16) and the source, the fields exist on the wire, and a format change is a protocol increment; the plugin does not request a format.
- **One frame per 20 ms**: downstream audio frames are fixed at 20 ms (640 B at 16 kHz), the host accumulates upstream frames into whole frames before sending, and the plugin receives 50 frames per second. The remainder does not cross subscription generations: when a source's subscriber list empties, a remainder shorter than one frame is dropped, and a new subscriber never receives audio from before it subscribed.
- **Carrier facets**: control (subscribe/unsubscribe/notifications) goes over JSON text; audio bytes go over WS binary frames (`0x02` + PCM).

### Subscription and lifecycle

A subscription is an idempotent access declaration and not an exclusive session transition — repeated subscription costs nothing, and the wire does no display-style timing disconnect (display's `displayStart` is an exclusive transition, where a repeated/out-of-order request means the client state machine is broken; a subscription has no such property, the Domain source-of-truth layer's `subscribe` / `unsubscribe` is idempotent anyway, and the wire layer aligns):

- Only when the connection is ready and `helloAck.capabilities` contains `mic` can the plugin send `micSubscribe` (`source` is required); the host replies `micSubscribed` (carrying format and source). A repeated `micSubscribe` resends one `micSubscribed` and the list does not get a duplicate entry — a retry after a lost ack is therefore harmless.
- The plugin sends `micUnsubscribe` to unsubscribe voluntarily: the host silently removes it and sends no ack. `micUnsubscribe` when not subscribed is likewise a no-op (including the case of sending an unsubscribe after `micStopped` was already received).
- A WS disconnect = the subscriber exits: the host silently removes the subscription and does not send `micStopped` (the recipient no longer exists). When a supersede swaps the connection the subscription persists with the plugin identity, and the new connection continues by re-`micSubscribe`.
- Subscriptions and display sessions do not reference each other: one can subscribe without a display session, and unsubscribing from display with a display session does not affect the subscription; the "Microphone listening" row on the plugin page is based on the subscriber list and marks the source each subscriber chose, regardless of the display channel.

An admission failure returns `micSubscribeDenied`. denied is a business rejection and the connection is kept:

| reason | Trigger condition |
|---|---|
| `permissionDenied` | The host has no microphone authorization; both sources require authorization |
| `deviceUnavailable` | `deviceMic`: the device is not connected or the audio capability is unavailable |
| `inputUnavailable` | `systemMic`: the Mac has no default input device |

When the host ends a subscription it sends `micStopped`, which is the only involuntary termination. After termination the plugin re-subscribes and goes through `micSubscribed` / `micSubscribeDenied` again according to availability at that time:

| reason | Trigger condition |
|---|---|
| `deviceUnavailable` | The device is unavailable (disconnect, maintenance): all `deviceMic` subscriptions end, and `systemMic` subscriptions are kept |
| `deviceUnavailable` / `inputUnavailable` | Capture on that source failed to start or ended while it still had subscribers; the reason takes the "unavailable" value of that source |
| `interrupted` | Capture was interrupted by a macOS audio configuration change: the default input device changed or the capture device was removed. It can also happen while the device is still in the loop, and re-subscribing continues from the current device |

### Device channel and boundaries

- The data source is the host's CoreAudio capture: `deviceMic` takes the V6 UAC2 microphone (32 kHz mono S16LE), and `systemMic` takes the Mac default input device. This channel adds no device wire; the microphone uplink and pixel downlink on USB are each independent.
- Capture starts and stops with each source's subscriber list: the first subscriber starts that source's capture and the last unsubscribe stops it. Official dictation and plugin listening each open the device microphone, and macOS's audio service lets the same device be shared, so neither cuts the other off. Re-subscribing by the plugin reopens capture.
- Distribution is isolated per subscriber: the distribution pump submits frames to the connection service subscriber by subscriber, with at most 1 frame in flight + 1 latest candidate per connection, and the connection write completing is the in-flight end signal — when a plugin reads slowly new frames only displace the candidate and do not pile up in the connection, dropping only its own stale frames and not slowing the pump or other subscribers; memory is bounded (per connection in flight 1 + candidate 1), and displacement counts go into the host diagnostic log. The pump's entry is a coalescing cell that keeps only the latest frame: the upstream subscription is drained at full speed, and stale frames accumulated while the pump is held up by submission are not replayed.
- Upper bound on freshness: the in-flight signal comes from the socket write completing. The kernel and the network framework first buffer hundreds of KB for a connection that is not reading (over ten seconds at the microphone bitrate) before the host feels backpressure — this gate guarantees bounded memory, not millisecond-level freshness. A tighter bound needs the peer to acknowledge consumption progress (a protocol increment), which v1 does not do.

## Speaker channel

The speaker is not an independent session, but the upstream PCM of the display session holder of the device slot — the other half, symmetric with the input event channel (display's attached downstream): the device has only one speaker, the holder is unique, and so the sound source is unique. No request, no exclusive arbitration, no collisions.

### Delivery principles

- **Attached to display, just send**: only when the connection is ready and `helloAck.capabilities` contains `speaker` can the plugin send binary `0x03`, valid when sent during an active display session. The whole lifecycle of the channel is the display session lifecycle — valid from `displayStarted` until `displayStopped` or connection close, with no independent start / ack / stopped. The channel uses mono 32 kHz signed 16-bit little-endian PCM.
- **Send at real-time rate**: 20 ms of audio (1280 B) sent every 20 ms is enough, and chunk length is unrestricted. The host has a cap (10 seconds) on audio scheduled but not yet played; beyond it, newly arrived chunks are dropped and counted into the host diagnostic log; the cost of sending faster than playback is that your own audio is cut off, and the connection is unaffected.
- **Silently dropped when unplayable**: when the display session ends the host drops audio not yet played; when the device's speaker is unavailable PCM is dropped and the connection is kept. The inspection surface has no device to play on, and the inspection holder's PCM is likewise silently dropped (see "Pixel frame channel › Activation and lifecycle"). PCM from non-display-session holders is likewise silently dropped.
- **Simulated device speaker**: while the simulated device takes over, PCM goes to the output device the user selected in the simulated device window (ADR 0008 decision 11); when none is selected it is dropped and does not fall back to the system default output.
- **Carrier facets**: PCM goes over WS binary (`0x03`); no control messages.

### Host output

- The host sends PCM to the device's speaker via CoreAudio (V6's UAC2 output): the output device is found by SlashVibe's USB identity and does not change the system default output. The device's microphone and speaker are one CoreAudio device that the system manages under the microphone permission, so speaker output also requires the App to hold microphone authorization.
- Output starts only on the first PCM chunk; when no new PCM arrives within 1 second after the queue drains, the output is released, and the device then resumes playing local cue sounds.
- The user controls one speaker volume for all plugins. When the matching Screen applies speaker gain, Mac sends PCM at its original amplitude and Screen applies the same gain to playback and cues. Legacy endpoints, an uninitialized volume record, and the simulator use the host slider’s square-law gain (default position 25%). Mac drops plugin PCM until it can resolve the output and gain owner. A plugin can scale its own samples before sending.
- Core Audio's mixer adapts the plugin PCM to the current output format. See the [Screen UAC2 specification](https://github.com/SlashVibeTeam/SlashVibe_Screen/blob/main/docs/development/cross_device_protocol.md#uac2) for the firmware's speaker and microphone formats.

## Verification

- Codec pins: `Tests/SlashVibeLogicTests/DevicePlugins/PluginLinkMessageTests.swift` (round trip, field names, error catalog, access point variable names, display ops (including `displayAvailable`) and capabilities, binary op values, `joystickState` / `keyState` ops and the `input` capability bit, mic ops and the `mic` capability bit, lifecycle ops `ready` / `shutdown` / `ping` / `pong`).
- Audio channel: `DevicePluginLinkServerTests` (subscription ack, idempotent repeated subscription, binary audio frame delivery, unsubscribe no-op when not subscribed, `micStopped` delivery), `Tests/SlashVibeLogicTests/DeviceAudio/DeviceMicStreamFanoutTests.swift` (capture opens only when a subscriber appears, termination stops capture and sending, wrap-up when the capture stream ends early, accumulating into 20 ms frames, remainder not crossing subscription generations, only the latest frame replayed when submission is held up); the per-connection admission of 1 frame in flight + 1 latest candidate is in `Tests/SlashVibeLogicTests/DevicePlugins/PluginLinkMicAdmissionTests.swift`.
- Speaker channel: `DevicePluginDisplayCoordinatorTests` (PCM routes only to the device slot holder, the inspection holder's is not forwarded, output stops when the session ends), `DevicePluginLinkServerTests` (`0x03` enters the speaker event stream), `Tests/SlashVibeLogicTests/Device/Audio/UACSpeakerOutputTests.swift` (starts only on the first chunk, remainder carries across submissions, new chunks dropped when the buffer is full, idle release only after draining, queue cleared on stop, volume scales amplitude and only affects subsequent submissions).
- Input events: `DevicePluginDisplayCoordinatorTests` (holder arbitration — forwarded within a session, dropped with no session, stopped when the session ends, direction → `joystickState`, KEY1–3 → `keyState`), `DevicePluginLinkServerTests` (`joystickState` / `keyState` downstream delivery); the derivation of device input state → input events is in `Tests/SlashVibeLogicTests/Device/PluginDisplay/DevicePluginDisplayInputEventTests.swift`, and during streaming input reaching only the plugin and not the host is in `whileStreamingDeviceInputReachesThePluginInsteadOfTheHost` in `Tests/SlashVibeLogicTests/Device/Display/CDCTransportTests.swift`.
- Pixel frames: `DevicePluginDisplayFrameValidatorTests` (marker-level structure validation positive and negative cases: progressive, size mismatch, trailing bytes, stitching, over limit), `DevicePluginLinkServerTests` (real loopback binary entry and notice delivery), `DevicePluginCoordinatorTests` (lifecycle and closed set, re-authorization (including denied release), connection kept after rejection, holder release path); the 1 in flight + 1 candidate admission of latest-wins is pinned in `Tests/SlashVibeLogicTests/Device/PluginDisplay/DeviceRuntimeIPCPluginDisplaySinkTests.swift`; the frame fixture is in `Tests/SlashVibeTests/Support/DevicePluginDisplayFrameFixture.swift`.
- Logical display surface and in-flight frame grace: `Tests/SlashVibeLogicTests/DevicePlugins/DevicePluginDisplayCoordinatorTests.swift` (`logicalSurfaceAdmitsOnlyThePreviewedPlugin`, `previewRequestAnnouncesDisplayAvailableAndReleaseEndsLogicalSession`, `previewedPluginInspectsViaLogicalSurfaceWhileDeviceSlotHeld`, `busyDenialStandsForNonPreviewedPluginEvenWithInspectionSurface`, `logicalHolderPromotesToDeviceSlotWhenItFrees`, `logicalSessionSurvivesDeviceLoss`, `deviceInputRoutesToPhysicalHolderWhileInspectedPluginHoldsLogicalSurface`, `lateFrameAfterHostEndedSessionIsDroppedWithoutDisconnect`, `componentTreeRenderReachesSinkAndPreviewStream`); a real device taking over a logical session is pinned in `deviceArrivalReplacesLogicalSessionWithPhysical` in `Tests/SlashVibeLogicTests/DevicePlugins/DeviceServiceAvailabilityObserverTests.swift`, and device endpoint mutual exclusion and change ordering are pinned in `physicalDeviceWinsOverSimulator` and `endpointChangeReleasesOnTheOldSurfaceBeforeReadyOnTheNewOne` in the same file.
- Config surface: `DevicePluginManifestTests` (schema validation and Reader error mapping), `DevicePluginConfigStoreTests` (roundtrip, 0600/0700 permissions, bad-file errors), `DevicePluginAssetCoordinatorTests` (materialization, original file kept on read failure, save and read model).
- Real loopback: `DevicePluginLinkServerTests` (NWListener server × URLSession client: authentication passes, error codes, supersede, disconnect events, business messages sent before ready disconnect with `invalidMessage`, repeated `ready` and a `pong` not awaited are ignored, heartbeat answer and timeout, incoming messages discarded after `shutdown` is delivered).
- Process lifecycle: `DevicePluginCoordinatorTests` (autostart at host startup, enable/disable, manual restart, full stop on host exit), `DevicePluginProcessCoordinatorTests` (crash backoff ladder, transition table for stop and restart) and `DevicePluginProcessHostTests` (exit events of real processes, terminating a specified process, full stop); for the pin list see [plugin-process-lifecycle](plugin-process-lifecycle.md) "Verification".
