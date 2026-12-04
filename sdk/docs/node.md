# The Node library

`slashvibe` is the official client for plugins written in JavaScript or
TypeScript. It speaks PluginLink v1 to the app and takes the timing rules off
your hands, so a plugin is two functions: `activate` and `deactivate`.

| Property | Value |
|---|---|
| Module | CommonJS: `require('slashvibe')` |
| Runtime | Node.js 22.4 or later. It uses the `WebSocket` that Node ships with. |
| Dependencies | None. The package is a directory you copy in. |
| TypeScript | Type declarations included |

- **Authority.** The wire contract is [protocol.md](protocol.md). This page
  describes the library, whose source is `sdk/node/src`.
- **Related pages.** [quick-start.md](quick-start.md) to start from the
  `node-widget` template, [swift.md](swift.md) for the Swift edition.

## 1. Use it

The app runs your entry file with Node. Keep the entry to two lines and put the
feature in its own module:

```js
// main.js
'use strict';
require('slashvibe').run(require('./plugin'));
```

```js
// plugin.js
'use strict';
const sv = require('slashvibe');

module.exports = {
  activate(context) {
    sv.device.onKey((click) => sv.log(`key ${click.key}`));
    sv.device.render({ type: 'text', text: 'Hello', style: 'title' });
  },

  async deactivate() {
    // Stop timers, close files, end child processes.
  },
};
```

Requiring the library outside the app throws: there is no app to connect to.

## 2. What it does for you

Each row is a rule that would cost you the connection if you got it wrong by
hand.

| It | So that |
|---|---|
| Sends `hello` first and `ready` once `activate` has returned | The handshake passes, and the app shows the plugin as running only when it is |
| Queues what you send before `ready`, up to 256 messages | Code in `activate` can post right away |
| Answers every `ping` | The heartbeat never times out |
| Asks again for the screen after a denial, with backoff | You get the screen when it frees up, without a busy loop |
| Asks at once when `displayAvailable` arrives | You do not wait out the backoff |
| Resends your component tree once per second | The device never drops the picture |
| Sends nothing display-related outside a session | No protocol violation |
| Ends the session at once on `stop()`, and hands back a grant that arrives late | The screen is never held by a plugin that stopped asking |
| Reconnects after an unexpected disconnect and repeats the handshake | The process survives an app restart of the connection |
| Treats `shutdown`, `SIGTERM` and `SIGINT` the same: `deactivate`, then exit 0 | Cleanup runs however the app stops you |
| Flushes stdout and stderr before exiting | Your last lines reach the **Output** tab |
| Checks `capabilities` before asking, and warns once when something is missing | An older app produces a clear message, not a rejected request |
| Drops frames over `maxFrameBytes` before they are sent | No `tooLarge` rejections |
| Refuses to send a call that lacks its tree or data | A programming mistake is reported on stderr, not turned into a disconnect |

Numbers you may need to know:

| Behavior | Value |
|---|---|
| Retry after `displayStartDenied`, `displayStopped`, `micSubscribeDenied` or `micStopped` | 2 s, then 4 s, 8 s, … up to 30 s. `displayStopped` with `pluginRequested`, `hostStopping`, or `switched` does not retry (`switched` waits for `displayAvailable` when the user selects your plugin again) |
| Reconnect after an unexpected disconnect | 1 s, then 2 s, 4 s, … up to 30 s; reset once `ready` succeeds |
| Component tree keep-alive | every 1 s |
| Time `deactivate` gets before the process exits without it | 4 s (the app kills at 5 s) |
| Consecutive `invalidMessage` disconnects before the process exits with 1 | 3. The app then restarts the plugin with growing delays, which the user can see. |
| Config file polling | every 1 s |

After `unauthorized` or `unsupportedVersion` the process exits with 1 at once:
reconnecting cannot help, only a relaunch with a fresh token can.

## 3. Reference

Handlers are never the only thing keeping the process alive. A handler that
throws is reported on stderr and does not break the connection.

### `run(extension)`

Connects to the app. Call it once, at the end of your entry file.

| `extension` | Description |
|---|---|
| `activate(context)` | Runs once per process. Return a promise if you need to. `ready` waits for it. |
| `deactivate()` | Runs when the app wants the process to exit. Finish within 2 seconds. |

`activate` starts at launch, before the connection is up, so you can register
handlers and render a first screen there. Anything you send is queued until
`ready`.

| `context` | Description |
|---|---|
| `dataPath` | Absolute path of your data directory, or `null` |
| `state` | Persistent key-value storage, section 3.9 |

### 3.1 Connection

| Member | Description |
|---|---|
| `sv.ready` | `true` once `ready` was sent on the current connection |
| `sv.capabilities` | `Set` of the capabilities the app advertised. Empty until the handshake. |
| `sv.onReady(fn)` | Runs after each handshake: at startup and after every reconnect |
| `sv.onHostError(fn)` | `fn(error)` with `{ code, message }` when the app closes the connection. Log it: `message` names the rule that was broken. |
| `sv.log(message, level?)` | Writes a line to the **Output** tab. `level` is `'debug'`, `'info'` (default), `'warn'` or `'error'`. Objects are written as JSON. |

### 3.2 `sv.device`: the screen, keys, joystick and speaker

| Member | Description |
|---|---|
| `start(fps?)` | Ask for the screen to send your own JPEG frames. `fps` is 15, 30, 45 or 60; 30 by default. |
| `render(tree)` | Ask for the screen and describe it with a component tree. Resending is automatic. |
| `sendFrame(jpeg)` | Send one complete JPEG, as `Uint8Array` or `Buffer`. Only inside a session. |
| `sendSpeaker(pcm)` | Send speaker audio: 32 kHz mono 16-bit PCM, 20 ms at a time. |
| `stop()` | Release the screen. `onHidden` fires at once. |
| `parameters` | `{ width, height, logicalWidth, logicalHeight, format, maxFrameBytes, fps }` of the session, or `null`. Take sizes from here. |

| Event | Handler receives |
|---|---|
| `onKey(fn)` | A click: `{ key, action: 'click' }` with `key` one of `KEY1`, `KEY2`, `KEY3`, `UP`, `DOWN`, `LEFT`, `RIGHT` |
| `onKeyEvent(fn)` | `{ key, pressed, sequence, eventTimeMs, generation }` for every press and release of KEY1 to KEY3 |
| `onJoystick(fn)` | `{ sequence, eventTimeMs, generation }` plus exactly one of `direction`, `reset` |
| `onVisible(fn)` | A session just started: send frames from here |
| `onHidden(fn)` | The session just ended: stop sending |
| `onSelect(fn)` | `(index)`: the joystick moved the selection of the first list in your tree |
| `onDenied(fn)` | `(reason)` for `busy` or `deviceUnavailable`. The library retries. |
| `onStopped(fn)` | `(reason)`: `pluginRequested`, `deviceUnavailable`, `switched` or `hostStopping` |
| `onFrameRejected(fn)` | `(reason)`: the app dropped a frame or tree. See [display.md](display.md#41-what-the-app-accepts). |

Every `on…` returns `{ dispose() }`.

**Keys.** KEY1 to KEY3 click on release.
`UP`, `DOWN`, `LEFT`, `RIGHT` fire when the stick moves that way, once per move.

**Selection.** With a `list` in your tree, joystick up and down move its
`selected` row: you get `onSelect`, and the library resends the tree with the
new row. `UP` and `DOWN` clicks are not produced while a list is on the screen.
To move the selection yourself, render a tree with a different `selected`.

### 3.3 `sv.mic`: the microphone

There are two sources, and you hold one subscription at a time: `'deviceMic'`
is the device's own microphone, `'systemMic'` is the Mac's current default
input. The sources and the reasons are specified in
[protocol.md](protocol.md#44-microphone).

| Member | Description |
|---|---|
| `subscribe(origin)` | Ask for `'deviceMic'` or `'systemMic'`. Idempotent. The library asks again while the source is unavailable. Subscribing to the other source switches the subscription. |
| `unsubscribe()` | Stop. |
| `subscribed` | `true` once the app confirmed the subscription |
| `origin` | `'deviceMic'` or `'systemMic'`: the source of the active subscription. `null` when not subscribed |
| `format` | `{ sampleRate, channels, encoding }`, or `null` when not subscribed |
| `onSubscribed(fn)` | `fn(format)` when the subscription starts |
| `onFrame(fn)` | `fn(pcm, format)` about 50 times per second. `pcm` is a `Buffer` of 20 ms: 640 bytes at 16 kHz mono. Process it now; do not buffer it. |
| `onDenied(fn)` | `(reason)` |
| `onStopped(fn)` | `(reason)` |

The subscription is independent of the display session.

### 3.4 `sv.page`: the web page

| Member | Description |
|---|---|
| `post(data)` | Send JSON to the page. Dropped when no page is open. |
| `onMessage(fn)` | `fn(data)` with what the page posted |

Have the page ask for its state when it loads: [page.md](page.md#4-startup-the-page-asks-for-its-state).

### 3.5 `sv.sidebar`

| Member | Description |
|---|---|
| `setBadge(text)` | A few characters next to the plugin in the app's sidebar. `null` or `''` clears it. The app keeps the first 8 characters. |

### 3.6 `sv.config`: the user's settings

| Member | Description |
|---|---|
| `get(key)` | The value of a key declared in `manifest.json`, or `undefined` |
| `onChange(fn)` | `fn({ key, value })` for each key whose value changed. `value` is `undefined` when the key was removed. `get` already returns the new value inside the handler. |

The app never restarts you because a setting changed. React here.

### 3.7 `sv.env`

| Member | Description |
|---|---|
| `language` | `'en'` or `'zh-Hans'` |
| `onLanguageChange(fn)` | `fn(language)` when the user switches the app's language. Only for plugins with a page. |
| `configPath` | Path of the config file, or `null` |
| `dataPath` | Path of the data directory, or `null` |

### 3.8 `sv.link`: the raw protocol

For something the rest of the API does not cover.

| Member | Description |
|---|---|
| `onMessage(fn)` | `fn(message)` with every message the app sends, including ops this library does not know |
| `send(op, fields)` | Send a control message. Queued until `ready`. You are responsible for when it is valid. |

Never send `hello`, `ready` or `pong` through it: the library already does.

### 3.9 `context.state`: persistent state

| Member | Description |
|---|---|
| `get(key)` | The stored value, or `undefined` |
| `set(key, value)` | Store a JSON-serializable value. Written at once, atomically, to `state.json` in the data directory. |

It survives restarts and upgrades. Use it for anything the user would miss.

### 3.10 `sv.device.render(tree)`

Components and their fields are in [display.md](display.md#3-component-tree).
The same shapes are typed for you:

```ts
import slashvibe = require('slashvibe');
import type { ViewNode, ListNode } from 'slashvibe/protocol';
import type { Extension, DeviceKeyClick } from 'slashvibe/types';

const list: ListNode = { type: 'list', selected: 0, items: [{ title: 'One' }] };
const tree: ViewNode = { type: 'stack', children: [{ type: 'text', text: 'Tasks' }, list] };

const extension: Extension = {
  activate() {
    slashvibe.device.onKey((click: DeviceKeyClick) => { /* … */ });
    slashvibe.device.render(tree);
  },
  deactivate() {},
};
```

## 4. Pitfalls

| Pitfall | Do instead |
|---|---|
| A synchronous task longer than a few seconds | The event loop cannot answer `ping`; the app kills the process. Use a worker thread or a child process. |
| `process.exit()` in feature code | It skips `deactivate` and can cut off output that is still in the pipes. Return from `deactivate` and let the library exit. |
| Blocking in `deactivate` | You have 2 seconds before `SIGTERM`. Terminate children, then return. |
| Writing to the install directory | It is replaced on upgrade. Write to `context.dataPath`. |
| Logging a config value | Config files hold secrets. Log keys, never values. |
| Depending on a package that needs `npm install` on the user's machine | The app runs no package manager. Ship dependencies inside the plugin directory, and build before you package. |
| `require('slashvibe')` failing with "must be started by the SlashVibe app" | That is by design. Run the plugin by importing it into the app. |
