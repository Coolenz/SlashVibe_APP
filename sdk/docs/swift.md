# The Swift library

`PluginLinkClient.swift` is the official client for plugins written in Swift.
It is one file with no dependencies. Compile it together with your code and you
have a self-contained program.

| Property | Value |
|---|---|
| Files | One: `PluginLinkClient.swift`. Copy it into your plugin directory. |
| Dependencies | None beyond Foundation and the system |
| To build | The Swift toolchain: Xcode, or `xcode-select --install` |
| To run | Nothing but macOS. The built program is self-contained. |
| Language mode | Swift 5, which is what `swiftc` uses unless you pass `-swift-version` |

- **Authority.** The wire contract is [protocol.md](protocol.md). This page
  describes the library, whose source is `sdk/swift/PluginLinkClient.swift`.
- **Related pages.** [quick-start.md](quick-start.md) to start from the
  `swift-pixel` template, [node.md](node.md) for the Node edition.

## 1. Use it

Put the library next to your code and compile both:

```sh
swiftc -O PluginLinkClient.swift main.swift -o my-plugin
```

`my-plugin` is what `entry` in `manifest.json` names. A Swift plugin declares
no `engine`: the app runs the program itself.

```swift
// main.swift
import Foundation

final class HelloPlugin: SlashVibeExtension {
    func activate(_ context: SlashVibeContext) {
        SlashVibe.Device.onKey { key in SlashVibe.log("key \(key.rawValue)") }
        SlashVibe.Device.render(.text("Hello", style: .title))
    }

    func deactivate() {
        // Stop timers, close files, terminate child processes.
    }
}

SlashVibe.run(HelloPlugin())
```

`SlashVibe.run` is the last line of your program. It connects to the app and
never returns. Outside the app it ends the process at once with status 1 and an
explanation on stderr: there is no app to connect to.

## 2. One thread: the main thread

Everything happens on the main thread: the app's messages, the timers, and your
`activate` and `deactivate`. Nothing in the library needs a lock and nothing in
your plugin needs one either, as long as you keep to these rules:

- **Do not block the main thread for more than a few seconds.** The answer to
  the app's `ping` is sent from it. A long task gets the process killed.
- **Do heavy work elsewhere and come back.**
  `DispatchQueue.global().async { … DispatchQueue.main.async { … } }`.
- **`Timer` works as usual.** The main run loop is what `run` keeps turning.

## 3. What it does for you

The same as the Node library, under the same names: handshake, `ready` after
`activate`, the heartbeat, queued messages before `ready`, retries with backoff
for the screen and the microphone, the component-tree keep-alive, reconnects,
`shutdown` and signals, and flushing your output before it exits. The rules and
the numbers are listed in [node.md](node.md#2-what-it-does-for-you). One test
suite drives both libraries, so they stay in step.

## 4. Reference

A handler that cannot be written as valid Swift does not exist here: the
arguments are typed, so a call that lacks its tree or its data does not compile.

### `SlashVibeExtension`

| Member | Description |
|---|---|
| `activate(_ context: SlashVibeContext)` | Runs once per process, on the main thread, after the handshake. `ready` waits for it to return. |
| `deactivate()` | Runs when the app wants the process to exit. Finish within 2 seconds. |

| `SlashVibeContext` | Description |
|---|---|
| `dataPath: String?` | Absolute path of your data directory |
| `state: SlashVibeState` | Persistent key-value storage, section 4.9 |

An `activate` that fails cannot throw: it crashes, and the app restarts the
plugin with growing delays.

### 4.1 Connection

| Member | Description |
|---|---|
| `SlashVibe.ready` | `true` once `ready` was sent on the current connection |
| `SlashVibe.capabilities` | `Set<String>` of the capabilities the app advertised |
| `SlashVibe.onReady { … }` | Runs after each handshake: at startup and after every reconnect |
| `SlashVibe.onHostError { error in … }` | `error.code` and `error.message` when the app closes the connection. Log it. |
| `SlashVibe.log(_ message: String, level: .info)` | Writes a line to the **Output** tab. Levels: `.debug`, `.info`, `.warning`, `.error`. Interpolate objects yourself. |

### 4.2 `SlashVibe.Device`: the screen, keys, joystick and speaker

| Member | Description |
|---|---|
| `start(fps: Int? = nil)` | Ask for the screen to send your own JPEG frames. `fps` is 15, 30, 45 or 60 (defaults to the host's 30 fps when omitted). |
| `render(_ tree: SlashVibeViewNode)` | Ask for the screen and describe it with a component tree. Resending is automatic. |
| `sendFrame(jpeg: Data)` | Send one complete JPEG. Only inside a session. |
| `sendSpeaker(pcm: Data)` | Send speaker audio: 32 kHz mono 16-bit PCM, 20 ms at a time. |
| `stop()` | Release the screen. `onHidden` fires at once. |
| `parameters` | `SlashVibeDisplayParameters?` of the session. Take sizes from here. |

| Event | Handler receives |
|---|---|
| `onKey { key in … }` | A `SlashVibeKey`: `.key1`, `.key2`, `.key3`, `.up`, `.down`, `.left`, `.right` |
| `onKeyEvent { event in … }` | `SlashVibeKeyEvent` for every press and release of KEY1 to KEY3 |
| `onJoystick { event in … }` | `SlashVibeJoystickEvent`: `direction` and `reset`, exactly one of them set |
| `onVisible { … }` | A session just started: send frames from here |
| `onHidden { … }` | The session just ended: stop sending |
| `onSelect { index in … }` | The joystick moved the selection of the first list in your tree |
| `onDenied { reason in … }` | `busy` or `deviceUnavailable`. The library retries. |
| `onStopped { reason in … }` | `pluginRequested`, `deviceUnavailable`, `switched` or `hostStopping` |
| `onFrameRejected { reason in … }` | The app dropped a frame or tree. See [display.md](display.md#41-what-the-app-accepts). |

Register as many handlers as you like. Keys and selection behave as in the Node
library: [node.md](node.md#32-svdevice-the-screen-keys-joystick-and-speaker).

### 4.3 `SlashVibe.Mic`: the microphone

The two sources and the reasons are the same as in the Node library:
[node.md](node.md#33-svmic-the-microphone). The source type is
`SlashVibeMicOrigin`, with `.deviceMic` and `.systemMic`.

| Member | Description |
|---|---|
| `subscribe(_ origin: SlashVibeMicOrigin)`, `unsubscribe()` | Ask for a source, or stop. Idempotent. Subscribing to the other source switches the subscription. |
| `subscribed` | `true` once the app confirmed the subscription |
| `origin` | `SlashVibeMicOrigin?`: the source of the active subscription |
| `format` | `SlashVibeMicFormat?`: `sampleRate`, `channels`, `encoding` |
| `onSubscribed { format in … }` | The subscription started |
| `onFrame { pcm, format in … }` | About 50 times per second. `pcm` is `Data` of 20 ms: 640 bytes at 16 kHz mono. Process it now. |
| `onDenied { reason in … }`, `onStopped { reason in … }` | The subscription was refused or ended |

### 4.4 `SlashVibe.Page`: the web page

| Member | Description |
|---|---|
| `post(_ data: SlashVibeJSON)` | Send JSON to the page. Dropped when no page is open. |
| `post(_ value: some Encodable) throws` | Send any `Codable` type as JSON |
| `onMessage { data in … }` | `data` is a `SlashVibeJSON` |
| `onMessage(as: State.self) { state in … }` | Decodes the message as one of your types. A message that does not decode is reported on stderr. |

Have the page ask for its state when it loads: [page.md](page.md#4-startup-the-page-asks-for-its-state).

### 4.5 `SlashVibe.Sidebar`

| Member | Description |
|---|---|
| `setBadge(_ text: String?)` | A few characters next to the plugin in the app's sidebar. `nil` or `""` clears it. The app keeps the first 8 characters. |

### 4.6 `SlashVibe.Config`: the user's settings

| Member | Description |
|---|---|
| `get(_ key: String) -> SlashVibeJSON?` | The value of a key declared in `manifest.json` |
| `onChange { change in … }` | `change.key`, `change.value` (`nil` when the key was removed). `get` already returns the new value inside the handler. |

### 4.7 `SlashVibe.Env`

| Member | Description |
|---|---|
| `language` | `SlashVibeLanguage`: `.english` or `.simplifiedChinese` |
| `onLanguageChange { language in … }` | The user switched the app's language. Only for plugins with a page. |
| `configPath`, `dataPath` | `String?` |

### 4.8 `SlashVibe.Link`: the raw protocol

| Member | Description |
|---|---|
| `onMessage { message in … }` | `message.op` and `message.fields` of every message the app sends |
| `send(op: String, fields: [String: SlashVibeJSON])` | Send a control message. You are responsible for when it is valid. |

### 4.9 `context.state`: persistent state

| Member | Description |
|---|---|
| `get(_ key: String) -> SlashVibeJSON?` | The stored value |
| `set(_ key: String, _ value: SlashVibeJSON)` | Store a value. Written at once, atomically, to `state.json` in the data directory. |

It survives restarts and upgrades.

## 5. Values: `SlashVibeJSON`

Config values, state and page messages are all `SlashVibeJSON`. It is an enum
with a case per JSON type, and it accepts literals:

```swift
let message: SlashVibeJSON = ["type": "state", "count": 5, "pinned": true, "tags": ["a", "b"]]
let count = message["count"]?.intValue        // Optional<Int>
let type = message["type"]?.stringValue       // Optional<String>
```

| Property or initializer | Gives |
|---|---|
| `stringValue`, `intValue`, `doubleValue`, `boolValue` | The value as that type, or `nil` |
| `arrayValue`, `objectValue` | The elements as `[SlashVibeJSON]` or `[String: SlashVibeJSON]` |
| `subscript(key)` | The value for a key, when this is an object |
| `SlashVibeJSON(encoding: value)` | Any `Encodable` value as JSON |
| `json.decode(as: Type.self)` | The value decoded as one of your types |

`intValue` is `nil` for numbers that are not whole.

## 6. Component trees: `SlashVibeViewNode`

The components of [display.md](display.md#3-component-tree), as an enum. Fields
you leave out take the default shown.

```swift
let tree: SlashVibeViewNode = .stack(spacing: 24, children: [
    .text("Today", style: .caption),
    .stat(value: .int(4), label: "to do"),
    .list(items: [
        .init(title: "macOS app", caption: "passed", tone: .accent),
        .init(title: "Firmware", caption: "running", tone: .warning),
    ], selected: 1),
    .progress(0.69, style: .ring),
    .timer(until: Date().addingTimeInterval(300), large: true),
    .icon("mic"),
    .image(path: "assets/photo.png"),
    .hints([.init(key: "KEY1", label: "Add"), .init(key: "KEY2", label: "Done")]),
])
SlashVibe.Device.render(tree)
```

| Case | Arguments and defaults |
|---|---|
| `.stack` | `axis: .vertical`, `spacing: Double? = nil`, `children: [SlashVibeViewNode] = []` |
| `.text` | the text, `style: .body`, `tone: .normal` |
| `.list` | `items: [ListItem] = []`, `selected: Int? = nil` |
| `.stat` | `value: StatValue` (`.int`, `.string`, `.double`), `label: String? = nil` |
| `.progress` | the fraction, `style: .bar` or `.ring` |
| `.timer` | `until: Date? = nil`, `since: Date? = nil`, `large: Bool = false` |
| `.icon` | the icon name |
| `.image` | `path:` |
| `.hints` | `[KeyHint]` of `key` and `label` |

## 7. Differences from the Node library

| Node | Swift |
|---|---|
| Plain objects for trees and messages | `SlashVibeViewNode` and `SlashVibeJSON`: checked by the compiler |
| `activate` may throw; the process exits with 1 | `activate` cannot throw |
| `sv.log(message)` stringifies anything | `SlashVibe.log` takes a `String` |
| Level `'warn'` | Level `.warning` |
| `pcm` is a `Buffer` | `pcm` is `Data` |
| `page.post(data)` sends any JSON value | `post` takes `SlashVibeJSON`, or any `Encodable` |
| `page.onMessage(fn)` only | Also `onMessage(as:)` for your own types |
| Every `on…` returns `{ dispose() }` | `on…` returns `Void` |
| `activate` starts immediately in `run()`, before connecting | `activate` runs after `helloAck` |

Everything else has the same name and the same meaning.

## 8. Pitfalls

| Pitfall | Do instead |
|---|---|
| Blocking the main thread: `Thread.sleep`, a busy loop, a synchronous network call | Dispatch the work to a global queue and return to the main queue to use the API. |
| A `Timer` you forget to invalidate | Stop it in `deactivate`, and in `onHidden` if it produces frames. |
| Building without `-O` | A debug build is slower at rendering. Build with `-O` before you package. |
| Calling the API from a background queue | The library asserts that it is on the main thread and stops the process. |
| Storing state next to the executable | It is replaced on upgrade. Use `context.state` or `dataPath`. |
| `swiftc` not found | Install Xcode or run `xcode-select --install`. Your users do not need it: only the build does. |
