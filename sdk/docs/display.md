# Display: the device screen, keys, joystick and audio

A display session gives your plugin the device screen, its three keys, its
joystick and its speaker. This page is about what you can show and send inside
one. When you may send is specified in [protocol.md](protocol.md#42-display-session).

- **Authority.** The authoritative specification is
  `docs/modules/Plugins/plugin-link-v1.md` (written
  for the host team). If the two disagree, that document wins and this page has
  a bug. How components are drawn comes from the host's renderer,
  `Sources/SlashVibeApp/Features/Plugins/PluginDeviceScreen.swift`.
- **Related pages.** [protocol.md](protocol.md) for the messages,
  [node.md](node.md) and [swift.md](swift.md) for the libraries that send them.

## 1. Two ways to show something

| | Component tree | Pixel frames |
|---|---|---|
| Message | `displayView` | binary frames, op byte `0x01` |
| Who draws | The app, in the device's own style | Your plugin, as JPEG |
| Best for | Text, lists, numbers, progress, timers | Anything visual: charts, games, maps, video |
| Effort | Describe the screen as JSON | Render 480×800 frames yourself |
| Needs capability | `view` | `display` |

You can mix both in one session. Each replaces the whole picture, so the newest
of either wins. Both need a session, and both are dropped when you have none.

## 2. The screen

| Property | Value |
|---|---|
| Frame | 480×800 pixels, portrait. This is what the device shows. |
| Logical picture | 800×480, landscape. This is what you design. |
| Rotation | The frame is the logical picture rotated 90° counter-clockwise. |
| Frame rate | 15, 30, 45 or 60 per second; 30 unless you ask for another |

**Rotation.** Draw the logical picture as a normal image with its origin at the
top-left, then rotate it: the picture's top edge becomes the frame's left edge
and its left edge becomes the frame's bottom edge. The user turns the device 90°
clockwise to see the picture upright.

In CoreGraphics, these five lines let you draw in logical picture coordinates
(they are what the `swift-pixel` template uses):

```swift
let bitmap = CGContext(
    data: nil, width: frameWidth, height: frameHeight, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// From here on: origin at the top-left, x to the right, y down, in logical pixels.
bitmap.translateBy(x: CGFloat(frameWidth), y: 0)
bitmap.rotate(by: .pi / 2)
bitmap.translateBy(x: 0, y: CGFloat(logicalHeight))
bitmap.scaleBy(x: 1, y: -1)
```

**Take sizes from `displayStarted`.** The values above are the current ones. The
message carries `width`, `height`, `logicalWidth`, `logicalHeight`, `format`,
`maxFrameBytes` and `fps`; a frame that does not match them is rejected.

**Preview and simulated device.** With no real device attached, the app can
still grant a session in two different ways:

- **Detail-page preview.** While the user is on your plugin's detail page under
  **Manage plugins**, the app grants a preview (inspection) session: same frame
  parameters, picture shown inside the app, no input arrives and speaker audio
  is dropped.
- **Simulated device (Developer Mode).** When the simulated device window is
  open, it acts as a full device endpoint: it holds the device slot and delivers
  KEY1–KEY3, joystick, `deviceMic`, and speaker audio.

**Channel switch.** Pressing KEY4 on the device cycles between the built-in
screen and enabled plugins. Switching away from your plugin ends your display
session with `displayStopped` (`reason: "switched"`); switching back invites
you again with `displayAvailable`.

## 3. Component tree

Send a tree with `displayView`. The app draws it in the device's native style:
black background, dark rounded cards, Space Grotesk type, a green accent.

### 3.1 Rules

- The tree is one root node. Components nest through `stack`.
- Limits, for the whole tree: 200 nodes, 50 items in a list or in hints, 500
  characters per string. Past a limit the app rejects the whole tree with
  `displayFrameRejected` (`invalidView`) and keeps the previous picture.
- Unknown component types reject the tree; unknown or misspelled fields are
  ignored by the host (validate with `sdk/schemas/view.schema.json` in tests to
  catch them). A field you leave out takes its default.
- Resend the tree at least once per second while your session lasts. The device
  drops the picture after 2 seconds without a frame. The libraries do this for
  you.
- The app draws at most one tree per 100 ms. Send changes; a faster stream is
  dropped without telling you.
- A `timer` is drawn once, at the moment the tree arrives. Resend every second
  to make it tick.

### 3.2 Components

| Component | Fields | How it is drawn |
|---|---|---|
| `stack` | `axis`: `vertical` (default) or `horizontal`; `spacing`: default 12, clamped to 0…200; `children` | Vertical stacks align children to the left, horizontal ones center them. |
| `text` | `text`; `style`: `title` (44 pt), `body` (28 pt, default) or `caption` (22 pt); `tone` | Up to two lines. A caption in the normal tone is gray. |
| `list` | `items`: `{ title, caption, tone }`; `selected`: index of the selected row | One card per row, 80 px tall, rounded corners, 18 px apart. A row with a `caption` gets a status zone on its left: a glowing dot and the caption in uppercase, both in the row's tone. The selected row is bold and outlined. One line per title. |
| `stat` | `value`: a string or a number; `label` | The value at 72 pt, the label at 24 pt in gray, on one baseline. |
| `progress` | `value`: 0…1; `style`: `ring` for a ring, anything else for a bar | A green bar 14 px tall, or a green ring 140 px across. |
| `timer` | `until` for a countdown, `since` for a count-up, ISO 8601; `style`: `large` | `MM:SS` at 56 pt, or 120 pt when large. Minutes are not capped at 59. |
| `icon` | `name` | 48×48, white. |
| `image` | `path`: a file inside the plugin directory | Scaled to fit 728×300. A path that leaves the plugin directory rejects the tree. |
| `hints` | `items`: `{ key, label }` | A row at the bottom of the screen: each key on a green key cap, its label beside it. |

The content area is the picture minus a 30 px margin on every side.

### 3.3 Tones

`tone` colors text, list rows and captions.

| Tone | Color | Use for |
|---|---|---|
| `normal` | `#FCFCFB` (gray `#8E8E8E` for captions and list captions) | default |
| `accent` | `#72FF47` | the thing to look at |
| `warning` | `#FEE62A` | needs attention |
| `error` | `#FF5473` | went wrong |

A tone the app does not know is drawn as `normal`.

### 3.4 Icon names

`name` is looked up in the app's icon set as `V2` followed by the name with its
first letter capitalized: `mic` loads `V2Mic`. Write it in lower camel case. An
unknown name shows a dashed square with a question mark.

These names exist today: `alert`, `battery`, `book`, `bot`, `chevronDown`,
`chevronLeft`, `chip`, `close`, `dictionary`, `download`, `edit`, `folder`,
`gamepad`, `grid`, `help`, `home`, `info`, `keyJoystick`, `keyRotate`, `link`,
`logout`, `mail`, `meeting`, `mic`, `monitor`, `moon`, `plus`, `receipt`,
`records`, `settings`, `sliders`, `todo`, `trash`, `user`.

The set belongs to the app and can change between versions. An icon that
disappears degrades to the question mark; it never rejects the tree.

### 3.5 Examples

A dashboard:

```json plugin-view
{
  "type": "stack",
  "axis": "vertical",
  "spacing": 24,
  "children": [
    { "type": "text", "text": "Today", "style": "caption" },
    { "type": "stack", "axis": "horizontal", "spacing": 40, "children": [
      { "type": "stat", "value": 4, "label": "to do" },
      { "type": "stat", "value": 9, "label": "done" }
    ] },
    { "type": "progress", "value": 0.69, "style": "ring" },
    { "type": "timer", "until": "2026-11-25T09:30:00Z", "style": "large" },
    { "type": "hints", "items": [
      { "key": "KEY1", "label": "Add" },
      { "key": "KEY2", "label": "Done" }
    ] }
  ]
}
```

A list with status captions and a selected row:

```json plugin-view
{
  "type": "stack",
  "axis": "vertical",
  "spacing": 16,
  "children": [
    { "type": "text", "text": "Builds", "style": "title" },
    { "type": "list", "selected": 1, "items": [
      { "title": "macOS app", "caption": "passed", "tone": "accent" },
      { "title": "Firmware", "caption": "running", "tone": "warning" },
      { "title": "Installer", "caption": "failed", "tone": "error" },
      { "title": "Docs", "caption": "queued" }
    ] }
  ]
}
```

A single line of large text, the smallest useful tree:

```json plugin-view
{ "type": "text", "text": "Meeting in 5", "style": "title", "tone": "warning" }
```

## 4. Pixel frames

Send binary frames: one op byte `0x01`, then one complete JPEG. Nothing else.

### 4.1 What the app accepts

Each frame is checked before it reaches the device. A frame that fails is dropped
and you get `displayFrameRejected` with the reason; the session stays.

| Rule | Rejected with |
|---|---|
| 1 byte to `maxFrameBytes` | `tooLarge` |
| Starts with `FFD8`, ends with `FFD9`, nothing after it | `malformed` |
| Baseline (a `SOF0` marker), 8-bit, three components. No progressive JPEG (`SOF2`) | `progressive`, `malformed` |
| Exactly `width × height` from `displayStarted` | `sizeMismatch` |

The check reads the JPEG markers only. A file that passes them but does not
decode is dropped by the device, without telling you.

### 4.2 Encoding with ImageIO

`CGImageDestination` writes baseline JPEG with three components when you give it
a bitmap without alpha. This is how the `swift-pixel` template encodes a frame:

```swift
let data = NSMutableData()
let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
CGImageDestinationAddImage(
    destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
CGImageDestinationFinalize(destination)
```

A 480×800 frame at this quality is tens of kilobytes, far below the 320 KB (327,680-byte) limit.

### 4.3 Pacing

- Keep the frame rate you were granted (`fps` in `displayStarted`). The app keeps
  at most one frame in flight and one waiting; anything older is dropped.
- Send at least one frame every 2 seconds, even for a still picture.
- Frames are snapshots: always send the newest picture you have, never a queue.

## 5. Keys and joystick

Input reaches you only in a session **on the device**. A preview surface has no
keys and no joystick. There is nothing to subscribe to and nothing to
acknowledge.

| Event | Message | Facts |
|---|---|---|
| KEY1 to KEY3 | `keyState` | Both the press and the release arrive, with `key`, `pressed`, `sequence`, `eventTimeMs`, `generation`. |
| Joystick | `joystickState` | Each message carries exactly one change: a `direction` (`center` means the stick returned) or a `reset`. The stick has no press. |

- A direction is a fact, not a command to keep moving. Decide yourself when a
  held direction stops meaning "move".
- `reset` voids everything you tracked about the input. Start clean.
- When `generation` jumps, earlier input state is void.

### 5.1 What the libraries add

Both libraries turn these into something closer to what a plugin wants:

- `device.onKey` delivers **clicks**: `KEY1`, `KEY2`, `KEY3` on release, and
  `UP`, `DOWN`, `LEFT`, `RIGHT` when the stick moves that way. A repeated
  direction is not repeated to you.
- Joystick **up and down move the selection** of the first `list` in your tree,
  and `device.onSelect` tells you the new row. The library resends the tree with
  the new `selected`. This never produces `UP` or `DOWN` clicks while a list is
  on the screen.
- To move the selection yourself, render a tree with a different `selected`.
- `device.onKeyEvent` and `device.onJoystick` give you the raw events.

## 6. Microphone

The microphone is a subscription, independent of the display session. Several
plugins and the app's own dictation can listen at the same time.

There are two sources, and you hold one subscription at a time. Pick the source
when you subscribe:

| `source` | What is captured |
|---|---|
| `deviceMic` | the device's own microphone |
| `systemMic` | the Mac's current default input |

| Property | Value |
|---|---|
| Format | 16 kHz, mono, 16-bit signed little-endian PCM (`linear16`), the same for both sources. There is no negotiation: read `micSubscribed`. |
| Delivery | Binary frames, op byte `0x02`, 640 bytes of audio each: 20 ms, 50 per second |
| Lifetime | Until you unsubscribe, switch to the other source, the source goes away, macOS changes its audio configuration, or your connection truly closes |

- The frames are live. Process them as they arrive; do not buffer.
- A slow reader loses its own old frames and never gets audio from before it
  subscribed.
- The app asks you to try again by `micSubscribeDenied` or `micStopped`. The
  libraries retry for you. `permissionDenied` needs the user: microphone access
  for the app is off in System Settings.
- `systemMic` follows the macOS default input. When the user changes it, your
  subscription ends with `micStopped` and the reason `interrupted`; after you
  resubscribe, the frames come from the new device.
- On the simulated device, `deviceMic` is the input device the user picked
  from the microphone menu in its window. Until they pick one, the
  subscription is denied with `deviceUnavailable`.
- The app holds the microphone permission, so macOS shows the app, not your
  plugin, as the one using the microphone. The plugin page in the app lists every
  plugin that listens and which source it uses.

## 7. Speaker

Send speaker audio in binary frames: op byte `0x03`, then PCM.

| Property | Value |
|---|---|
| Format | 32 kHz, mono, 16-bit signed little-endian PCM |
| Pace | 20 ms of audio (1280 bytes) every 20 ms, in real time |

The app re-chunks and paces your samples for the device. Sending faster than
playback only makes it drop the excess. When KEY4 switches to another source,
your display session ends (`switched`) and speaker playback stops; while the
device shows its own local menu, your audio is dropped and resumes afterwards.
Audio is accepted only in a session on the device: in a preview it is dropped,
never a violation.
